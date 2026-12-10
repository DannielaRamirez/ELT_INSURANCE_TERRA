"""0.3 end to end with fake connections: it must leave the result file that 0.4 uses as its gate."""
import importlib.util
import sys
from pathlib import Path

import pytest

STAGE_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(STAGE_DIR))


class FakeConn:
    def cursor(self):
        return self

    def close(self):
        pass


@pytest.fixture()
def reconcile(monkeypatch, tmp_path):
    spec = importlib.util.spec_from_file_location('reconcile_under_test', STAGE_DIR / '0.3__reconcile_bronze.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)

    def fake_run(cur, sql):
        if 'CURRENT_ROLE' in sql:
            return [('LOADER', 'WH', 'DB')]
        return [('pgdb', 'pguser')]

    monkeypatch.setattr(mod, 'connect', lambda args: FakeConn())
    monkeypatch.setattr(mod, 'connect_pg', lambda args: FakeConn())
    monkeypatch.setattr(mod, 'run', fake_run)
    monkeypatch.setattr(mod, 'bronze_tables', lambda cur, args: {'A', 'B'})
    monkeypatch.setattr(mod, 'load_pg_metadata', lambda pg, schema: ({'a', 'b', 'c'}, {'a': [], 'b': []}, {}))
    monkeypatch.setattr(mod, 'pg_has_rows', lambda pg, schema, table: False)  # 'c' is an empty source table
    monkeypatch.setattr(mod, 'load_sf_columns', lambda sf, args: {'a': {}, 'b': {}})
    saved = []
    monkeypatch.setattr(mod, 'write_reconcile_result', lambda env, counts, **meta: saved.append((env, dict(counts), meta)))
    mod.saved = saved
    mod.tmp_path = tmp_path
    return mod


def run_main(mod, monkeypatch, *extra):
    monkeypatch.setattr(sys, 'argv', ['0.3', '--env', 'dev', '--report-dir', str(mod.tmp_path), *extra])
    return mod.main()


def test_clean_run_writes_result_with_full_flags(reconcile, monkeypatch):
    monkeypatch.setattr(reconcile, 'reconcile_table', lambda pg, sf, args, t, *a: a[-1](t, 'rows', 1, 1, 'OK'))
    assert run_main(reconcile, monkeypatch) == 0
    env, counts, meta = reconcile.saved[-1]
    assert env == 'dev'
    assert counts == {'OK': 2, 'WARN': 0, 'FAIL': 0, 'SKIP': 1}
    assert meta == {'level': 'columns', 'partial': False, 'completed': True}


def test_failed_table_is_recorded_and_run_returns_1(reconcile, monkeypatch):
    monkeypatch.setattr(
        reconcile, 'reconcile_table',
        lambda pg, sf, args, t, *a: a[-1](t, 'rows', 1, 2 if t == 'b' else 1, 'FAIL' if t == 'b' else 'OK'),
    )
    assert run_main(reconcile, monkeypatch) == 1
    counts = reconcile.saved[-1][1]
    assert counts['FAIL'] == 1 and counts['OK'] == 1


def test_tables_option_marks_the_result_as_partial(reconcile, monkeypatch):
    monkeypatch.setattr(reconcile, 'reconcile_table', lambda pg, sf, args, t, *a: a[-1](t, 'rows', 1, 1, 'OK'))
    run_main(reconcile, monkeypatch, '--tables', 'a')
    assert reconcile.saved[-1][2]['partial'] is True


def test_preflight_failure_is_recorded_as_not_completed(reconcile, monkeypatch):
    def boom(cur, args):
        raise RuntimeError('0 Bronze tables')

    monkeypatch.setattr(reconcile, 'bronze_tables', boom)
    assert run_main(reconcile, monkeypatch) == 1
    assert reconcile.saved[-1][2]['completed'] is False
