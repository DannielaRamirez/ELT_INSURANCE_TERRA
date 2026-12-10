import importlib.util
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

STAGE_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(STAGE_DIR))

import common  # noqa: E402

_spec = importlib.util.spec_from_file_location('cleanup', STAGE_DIR / '0.4__cleanup_dev_stage.py')
cleanup = importlib.util.module_from_spec(_spec)
sys.modules['cleanup'] = cleanup
_spec.loader.exec_module(cleanup)

NOW = datetime(2026, 12, 10, 12, 0, tzinfo=timezone.utc)


def make(env='dev', minutes_ago=5, level='columns', partial=False, completed=True, **counts):
    base = {'OK': 58, 'WARN': 0, 'FAIL': 0, 'SKIP': 0}
    base.update(counts)
    return {
        'env': env, 'finished_at': (NOW - timedelta(minutes=minutes_ago)).isoformat(), 'counts': base,
        'level': level, 'partial': partial, 'completed': completed,
    }


def gate(result, accept_skips=False, max_age=120, min_level='columns'):
    return cleanup.check_gate(result, 'dev', NOW, max_age, accept_skips, min_level)


def test_clean_recent_result_opens_the_gate():
    assert gate(make()) == []


def test_fail_blocks():
    assert any('FAIL' in r for r in gate(make(FAIL=1)))


def test_warn_blocks():
    assert any('WARN' in r for r in gate(make(WARN=2)))


def test_skip_blocks_unless_accepted():
    assert any('SKIP' in r for r in gate(make(SKIP=1)))
    assert gate(make(SKIP=1), accept_skips=True) == []


def test_other_environment_blocks():
    assert any('env' in r for r in gate(make(env='pro')))


def test_stale_result_blocks():
    assert any('old' in r for r in gate(make(minutes_ago=500)))


def test_empty_result_blocks():
    assert any('no tables' in r for r in gate(make(OK=0)))


def test_missing_timestamp_blocks():
    assert any('finished_at' in r for r in gate({'env': 'dev', 'counts': {'OK': 3}}))


def test_partial_run_blocks():
    assert any('full-table' in r for r in gate(make(partial=True)))


def test_incomplete_run_blocks():
    assert any('did not complete' in r for r in gate(make(completed=False)))


def test_old_result_without_new_flags_blocks():
    legacy = {'env': 'dev', 'finished_at': NOW.isoformat(), 'counts': {'OK': 58}}
    reasons = gate(legacy)
    assert any('completed' in r for r in reasons) and any('partial' in r for r in reasons)


def test_weak_level_blocks_unless_min_level_is_lowered():
    assert any('weaker' in r for r in gate(make(level='counts')))
    assert gate(make(level='counts'), min_level='counts') == []
    assert gate(make(level='full'), min_level='full') == []


def test_safe_landing_dir_accepts_project_landing(tmp_path):
    (tmp_path / 'data' / 'landing').mkdir(parents=True)
    assert cleanup.safe_landing_dir(tmp_path / 'data' / 'landing', tmp_path).name == 'landing'


def test_safe_landing_dir_rejects_other_names_and_outside_paths(tmp_path):
    (tmp_path / 'data').mkdir()
    with pytest.raises(SystemExit):
        cleanup.safe_landing_dir(tmp_path / 'data', tmp_path)
    with pytest.raises(SystemExit):
        cleanup.safe_landing_dir(Path('/tmp/landing'), tmp_path)


def test_result_written_by_common_passes_the_gate(tmp_path):
    out = tmp_path / 'r.json'
    common.write_reconcile_result('dev', {'OK': 58, 'SKIP': 0}, out, level='columns', partial=False, completed=True)
    result = cleanup.load_result(out)
    assert cleanup.check_gate(result, 'dev', datetime.now(timezone.utc), 120, False) == []
