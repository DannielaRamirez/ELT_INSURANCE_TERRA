#!/usr/bin/env python3
'''
COPY INTO Bronze + verification (dev, qa, pro). Initial load.

Rerun policy (explicit intent, never silent):
    empty table      -> loads
    non-empty table  -> STOPS, unless --resume (continue an interrupted load; files already
                        loaded are skipped) or --truncate (clean reload, destructive, needs --yes)
    --force          -> only together with --truncate

Modes:
    --plan           lists what would be loaded (stage files only, nothing is parsed)
    --validate-only  runs COPY with VALIDATION_MODE = RETURN_ERRORS (parses the files, loads nothing)

Examples:
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --plan
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --validate-only
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --manifest manifest.json
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --resume
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --truncate --yes
'''

import argparse
import json
import sys
import time
from pathlib import Path

import snowflake.connector

from common import (
    RUN_ID, add_common_args, bronze_tables, connect, guard_destructive, list_stage,
    log, resolve_names, run, step, write_audit,
)


STAGE_DIR = Path(__file__).resolve().parent


def load_manifest(path: str | None) -> set[str] | None:
    '''Tables expected in Bronze, emitted by the DDL generator (step 6).'''
    if not path:
        return None
    data = json.loads(Path(path).read_text(encoding='utf-8'))
    return {str(t).upper() for t in data['tables']}


def check_file_format(cur, args) -> None:
    '''The file format must exist and use Parquet logical types (dates, timestamps, decimals).'''
    props = {str(r[0]).upper(): str(r[2]).upper() for r in run(cur, f'DESC FILE FORMAT {args.file_format_fq}')}
    if props.get('TYPE') != 'PARQUET':
        raise RuntimeError(f'{args.file_format_fq} is not a PARQUET file format.')
    if props.get('USE_LOGICAL_TYPE') != 'TRUE':
        raise RuntimeError(f'{args.file_format_fq} must set USE_LOGICAL_TYPE = TRUE.')


def build_copy_sql(args, table: str, validate: bool = False) -> str:
    sql = (
        f'COPY INTO {args.bronze_fq}.{table} FROM @{args.stage_fq}/{table.lower()}/ '
        f"FILE_FORMAT = (FORMAT_NAME = '{args.file_format_fq}') "
        'MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE '
    )
    if validate:
        return sql + 'VALIDATION_MODE = RETURN_ERRORS'
    sql += 'ON_ERROR = ABORT_STATEMENT'
    if args.force:
        sql += ' FORCE = TRUE'
    return sql


def validate_table(cur, args, table: str) -> None:
    try:
        errors = run(cur, build_copy_sql(args, table, validate=True))
    except snowflake.connector.errors.ProgrammingError as exc:
        raise RuntimeError(
            f'VALIDATION_MODE was rejected for {table}: {exc}. Use --plan, or validate in a scratch table.'
        ) from exc
    if errors:
        raise RuntimeError(f'{len(errors)} validation error(s) in {table}; first: {errors[0]}')


def summarize_copy(rows: list) -> tuple[int, int]:
    '''Return (files loaded, rows loaded). A rerun returns one text row: 0 files processed.'''
    loaded = [r for r in rows if len(r) > 3 and str(r[1]).upper() == 'LOADED']
    return len(loaded), sum(int(r[3]) for r in loaded)


def count_rows(cur, args, table: str) -> int:
    safe = table.replace(chr(34), chr(34) * 2)
    return int(run(cur, f'SELECT COUNT(*) FROM {args.bronze_fq}."{safe}"')[0][0])


def main() -> int:
    ap = argparse.ArgumentParser(description='COPY INTO Bronze + verification (all environments).')
    add_common_args(ap, default_env='dev')
    ap.add_argument('--manifest', default=None, help='JSON file with a tables list, emitted by the DDL generator.')
    ap.add_argument('--audit-file', default=None, help='Default: 02_ingest_bronze/logs/load_audit_<env>.jsonl')
    ap.add_argument('--plan', action='store_true')
    ap.add_argument('--validate-only', action='store_true')
    ap.add_argument('--resume', action='store_true')
    ap.add_argument('--truncate', action='store_true')
    ap.add_argument('--force', action='store_true')
    args = ap.parse_args()
    resolve_names(args)
    if args.force and not args.truncate:
        sys.exit('--force is only allowed together with --truncate (otherwise it duplicates rows).')
    if args.truncate and args.resume:
        sys.exit('--truncate and --resume are mutually exclusive.')
    if args.truncate:
        guard_destructive(args, '--truncate')

    expected_tables = load_manifest(args.manifest)
    audit_path = Path(args.audit_file or STAGE_DIR / 'logs' / f'load_audit_{args.env}.jsonl')
    records: list[dict] = []
    expected_rows: dict[str, int] = {}
    failed = False

    conn = connect(args)
    cur = conn.cursor()
    try:
        with step('01', 'Pre-flight check'):
            role, wh, db = run(cur, 'SELECT CURRENT_ROLE(), CURRENT_WAREHOUSE(), CURRENT_DATABASE()')[0]
            log(f'env={args.env} role={role} warehouse={wh} database={db} run_id={RUN_ID}')
            if not wh:
                raise RuntimeError('No active warehouse. Set one in the profile or with --warehouse.')
            run(cur, f'DESC STAGE {args.stage_fq}')
            check_file_format(cur, args)

            bronze = bronze_tables(cur, args)
            log(f'Tables in {args.schema.upper()}: {len(bronze)}')
            if not bronze:
                raise RuntimeError('0 tables found: the schemachange deploy did not apply.')
            if expected_tables is None:
                log('WARNING: no --manifest given, so the table list was not checked.')
            elif expected_tables != bronze:
                raise RuntimeError(
                    f'Bronze differs from the manifest. Missing: {sorted(expected_tables - bronze)}. '
                    f'Unexpected: {sorted(bronze - expected_tables)}.'
                )

            staged = list_stage(cur, args.stage_fq)
            tables = sorted(t for t in staged if not args.wanted or t in args.wanted)
            if not tables:
                raise RuntimeError(f'No Parquet files in @{args.stage_fq}. Run 0.1__dev_put_stage.py first (dev).')
            unknown = [t for t in tables if t.upper() not in bronze]
            if unknown:
                raise RuntimeError(f'Stage folders without a Bronze table: {", ".join(unknown)}')
            log(f'Stage @{args.stage_fq}: {sum(len(staged[t]) for t in tables)} file(s) in {len(tables)} table folder(s)')

        title = 'Plan' if args.plan else 'Validation' if args.validate_only else 'COPY INTO Bronze'
        with step('02', title):
            for table in (t.upper() for t in tables):
                t0 = time.monotonic()
                rec = {'table': table, 'env': args.env}
                try:
                    if args.plan:
                        files = staged[table.lower()]
                        rec.update(status='PLANNED', files=len(files), mb=round(sum(files.values()) / 1_048_576, 2))
                    elif args.validate_only:
                        validate_table(cur, args, table)
                        rec.update(status='VALIDATED')
                    else:
                        before = count_rows(cur, args, table)
                        if before and not (args.truncate or args.resume):
                            raise RuntimeError(
                                f'{table} already has {before} row(s). Use --resume to continue an interrupted '
                                'load (loaded files are skipped) or --truncate --yes for a clean reload.'
                            )
                        if args.truncate:
                            run(cur, f'TRUNCATE TABLE {args.bronze_fq}.{table}')
                            before = 0
                        n_files, n_rows = summarize_copy(run(cur, build_copy_sql(args, table)))
                        expected_rows[table] = before + n_rows
                        rec.update(status='LOADED' if n_files else 'UP_TO_DATE', files=n_files, rows=n_rows)
                except Exception as exc:
                    rec.update(status='FAILED', error=str(exc)[:200])
                    raise
                finally:
                    rec['seconds'] = round(time.monotonic() - t0, 1)
                    records.append(rec)
                    log(f'{table}: {rec.get("status")} {rec.get("rows", "")} ({rec["seconds"]}s)')

        if not (args.plan or args.validate_only):
            with step('03', 'Verify the load'):
                zero, mismatched = [], []
                for table in sorted(bronze):
                    n = count_rows(cur, args, table)
                    log(f'{table:<40} {n:>12}')
                    if n == 0:
                        zero.append(table)
                    if table in expected_rows and n != expected_rows[table]:
                        mismatched.append((table, expected_rows[table], n))
                if zero:
                    log(f'Tables with 0 rows ({len(zero)}): {", ".join(zero)}. Check that the source really had no data.')
                if mismatched:
                    raise RuntimeError(f'Row count differs from what COPY reported (table, expected, found): {mismatched}')
                log('Row counts only prove the load ran. Correctness against PostgreSQL is the Reconcile stage.')
    except Exception:
        failed = True
    finally:
        cur.close()
        conn.close()
        write_audit(audit_path, records)

    log(f'--- Summary (audit: {audit_path}) ---')
    for rec in records:
        log(f'{rec["table"]:<40} {rec["status"]:<11} {rec.get("rows", "")}')
    if failed:
        log('Stopped at the first failure. Fix the cause and rerun with --resume.')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
