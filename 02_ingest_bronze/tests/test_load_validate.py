"""0.2 --validate-only with fake connections: it must check EVERY table and report all failures."""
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
def load(monkeypatch):
    spec = importlib.util.spec_from_file_location('load_under_test', STAGE_DIR / '0.2__load_bronze.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    monkeypatch.setattr(mod, 'connect', lambda args: FakeConn())
    monkeypatch.setattr(mod, 'run', lambda cur, sql: [('LOADER', 'WH', 'DB')])
    monkeypatch.setattr(mod, 'check_file_format', lambda cur, args: None)
    monkeypatch.setattr(mod, 'bronze_tables', lambda cur, args: {'A', 'B', 'C'})
    monkeypatch.setattr(
        mod, 'list_stage',
        lambda cur, fq, table=None: {t: {'f.parquet': 10} for t in ('a', 'b', 'c')},
    )
    mod.audits = []
    monkeypatch.setattr(mod, 'write_audit', lambda path, records: mod.audits.append(records))
    return mod


def run_main(mod, monkeypatch, tmp_path, *extra):
    monkeypatch.setattr(sys, 'argv', ['0.2', '--env', 'dev', '--audit-file', str(tmp_path / 'a.jsonl'), *extra])
    return mod.main()


def test_validate_only_checks_every_table_and_returns_1_when_one_fails(load, monkeypatch, tmp_path):
    def fake_validate(cur, args, table):
        if table == 'B':
            raise RuntimeError('B: Bronze columns missing in the files')
        return 100

    monkeypatch.setattr(load, 'validate_table', fake_validate)
    assert run_main(load, monkeypatch, tmp_path, '--validate-only') == 1
    statuses = {r['table']: r['status'] for r in load.audits[0]}
    assert statuses == {'A': 'VALIDATED', 'B': 'FAILED', 'C': 'VALIDATED'}  # C was still checked after B failed


def test_validate_only_returns_0_when_all_tables_pass(load, monkeypatch, tmp_path):
    monkeypatch.setattr(load, 'validate_table', lambda cur, args, table: 100)
    assert run_main(load, monkeypatch, tmp_path, '--validate-only') == 0
    assert all(r['rows'] == 100 for r in load.audits[0])
