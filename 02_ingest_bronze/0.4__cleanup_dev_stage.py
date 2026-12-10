#!/usr/bin/env python3
'''
Dev only: clean up after a successful reconciliation.

Removes the staged Parquet files from the internal stage and deletes the local landing folder.
It runs ONLY when the result file written by 0.3__reconcile_bronze.py says the reconciliation
is clean and recent. The originals stay in SeaweedFS, so a reload is always possible by
rerunning 0.1.

Gate (all must hold):
    - the result is for the same --env, and --env is dev
    - the result is not older than --max-age-minutes (default 120)
    - the reconcile run completed and covered ALL tables (no --tables)
    - its level is at least --min-level (default columns)
    - FAIL = 0 and WARN = 0
    - SKIP = 0, unless --accept-skips (a table that could not be compared is not proof)
    - at least one table was checked

Logs and audit files are never deleted.

Examples:
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --dry-run
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --yes
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --yes --accept-skips
'''

import argparse
import json
import shutil
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

from common import (
    RUN_ID, add_common_args, connect, guard_destructive, list_stage,
    log, resolve_names, run, step, write_audit,
)

STAGE_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = STAGE_DIR.parent
LEVELS = ('counts', 'columns', 'full')  # weakest to strongest, as in 0.3 --level


def result_path(env: str) -> Path:
    # Same convention as write_reconcile_result() in common.py.
    return STAGE_DIR / 'logs' / f'reconcile_result_{env}.json'


def load_result(path: Path) -> dict:
    if not path.is_file():
        raise RuntimeError(f'No reconciliation result at {path}. Run 0.3__reconcile_bronze.py first.')
    return json.loads(path.read_text(encoding='utf-8'))


def check_gate(
    result: dict, env: str, now: datetime, max_age_minutes: int, accept_skips: bool, min_level: str = 'columns'
) -> list[str]:
    '''Return the reasons that block the cleanup. An empty list means the gate is open.'''
    reasons = []
    if result.get('env') != env:
        reasons.append(f'result is for env {result.get("env")!r}, not {env!r}')
    try:
        finished = datetime.fromisoformat(result['finished_at'])
        if finished.tzinfo is None:
            finished = finished.replace(tzinfo=timezone.utc)
        age = now - finished
        if age > timedelta(minutes=max_age_minutes):
            reasons.append(f'result is {int(age.total_seconds() // 60)} min old (max {max_age_minutes}); rerun 0.3')
        elif age < timedelta(minutes=-5):
            reasons.append('result timestamp is in the future')
    except (KeyError, ValueError, TypeError):
        reasons.append('result has no valid finished_at')

    if result.get('completed') is not True:
        reasons.append('the reconcile run did not complete (or the result lacks the completed flag); rerun 0.3')
    if result.get('partial') is not False:
        reasons.append('the result is not a full-table run (or lacks the partial flag); rerun 0.3 without --tables')
    level = result.get('level')
    if level not in LEVELS:
        reasons.append('the result has no valid level; rerun 0.3')
    elif LEVELS.index(level) < LEVELS.index(min_level):
        reasons.append(f'reconcile level {level!r} is weaker than {min_level!r}; rerun 0.3 with --level {min_level}')

    counts = result.get('counts') or {}

    def n(key: str) -> int:
        return int(counts.get(key, 0))

    if sum(n(k) for k in ('OK', 'WARN', 'FAIL', 'SKIP')) == 0:
        reasons.append('no tables were checked')
    if n('FAIL'):
        reasons.append(f'{n("FAIL")} table(s) FAIL')
    if n('WARN'):
        reasons.append(f'{n("WARN")} table(s) WARN')
    if n('SKIP') and not accept_skips:
        reasons.append(
            f'{n("SKIP")} table(s) SKIP (could not be compared); '
            'use --accept-skips only after reviewing why'
        )
    return reasons


def safe_landing_dir(path: Path, project_root: Path) -> Path:
    '''Never delete anything except a folder named landing inside the project.'''
    resolved = path.resolve()
    if resolved.name != 'landing' or project_root.resolve() not in resolved.parents:
        sys.exit(f'Refusing to delete {resolved}: it must be a folder named landing inside {project_root}.')
    return resolved


def main() -> int:
    ap = argparse.ArgumentParser(description='Dev only: gated cleanup after a clean reconciliation.')
    add_common_args(ap, default_env='dev')
    ap.add_argument('--landing-dir', default=str(PROJECT_ROOT / 'data' / 'landing'))
    ap.add_argument('--result-file', default=None, help='Default: logs/reconcile_result_<env>.json')
    ap.add_argument('--max-age-minutes', type=int, default=120)
    ap.add_argument('--accept-skips', action='store_true')
    ap.add_argument('--min-level', choices=LEVELS, default='columns', help='Weakest reconcile level accepted.')
    ap.add_argument('--dry-run', action='store_true', help='Show what would be deleted; delete nothing.')
    args = ap.parse_args()
    if args.env != 'dev':
        sys.exit('This script is for dev only. In qa/pro the external stage is read-only.')
    if args.tables:
        sys.exit('--tables is not supported by cleanup: it clears the whole stage and landing folder.')
    resolve_names(args)
    if not args.dry_run:
        guard_destructive(args, 'cleanup')
    landing = safe_landing_dir(Path(args.landing_dir), PROJECT_ROOT)
    rpath = Path(args.result_file) if args.result_file else result_path(args.env)

    # Gate first, before any connection is opened.
    try:
        with step('01', 'Gate: reconciliation result'):
            reasons = check_gate(
                load_result(rpath), args.env, datetime.now(timezone.utc), args.max_age_minutes, args.accept_skips,
                args.min_level,
            )
            if reasons:
                raise RuntimeError('Cleanup blocked: ' + '; '.join(reasons))
            log('Reconciliation is clean and recent: cleanup allowed')
    except Exception:
        log('Nothing was deleted.')
        return 1

    record = {'step': 'cleanup', 'env': args.env, 'dry_run': args.dry_run}
    failed = False
    conn = connect(args)
    cur = conn.cursor()
    try:
        with step('02', 'Remove staged files'):
            staged = sum(len(v) for v in list_stage(cur, args.stage_fq).values())
            record['stage_files'] = staged
            if args.dry_run:
                log(f'DRY RUN: would remove {staged} file(s) from @{args.stage_fq}')
            else:
                run(cur, f'REMOVE @{args.stage_fq}')
                left = sum(len(v) for v in list_stage(cur, args.stage_fq).values())
                if left:
                    raise RuntimeError(f'{left} file(s) still in the stage after REMOVE')
                log(f'Removed {staged} file(s) from @{args.stage_fq}')

        with step('03', 'Delete the local landing folder'):
            local = sum(1 for p in landing.rglob('*') if p.is_file()) if landing.exists() else 0
            record['local_files'] = local
            if args.dry_run:
                log(f'DRY RUN: would delete {landing} ({local} file(s))')
            elif landing.exists():
                shutil.rmtree(landing)
                log(f'Deleted {landing} ({local} file(s))')
            else:
                log(f'{landing} does not exist: nothing to delete')
        record['status'] = 'DRY_RUN' if args.dry_run else 'CLEANED'
    except Exception:
        failed = True
        record['status'] = 'FAILED'
    finally:
        cur.close()
        conn.close()
        write_audit(STAGE_DIR / 'logs' / f'cleanup_audit_{args.env}.jsonl', [record])

    if failed:
        log('Cleanup stopped at the first failure. The Parquet originals are still in SeaweedFS.')
        return 1
    log('Next: stage 12 (dbt Silver / Gold).')
    return 0


if __name__ == '__main__':
    sys.exit(main())
