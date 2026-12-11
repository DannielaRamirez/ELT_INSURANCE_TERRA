import importlib.util
import json
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

STAGE_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(STAGE_DIR))

import common  # noqa: E402


def _load_script(filename: str, name: str):
    '''Scripts start with a digit (0.1__...), so a normal import cannot load them.'''
    spec = importlib.util.spec_from_file_location(name, STAGE_DIR / filename)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


_load = _load_script('0.2__load_bronze.py', 'load_bronze')
_put = _load_script('0.1__dev_put_stage.py', 'dev_put_stage')
build_copy_sql, load_manifest, summarize_copy = _load.build_copy_sql, _load.load_manifest, _load.summarize_copy


class FakeCursor:
    def __init__(self, rows):
        self.rows = rows
        self.sql = None

    def execute(self, sql):
        self.sql = sql

    def fetchall(self):
        return self.rows


def test_ident_accepts_plain_names():
    assert common.ident('dev_ins_wh', 'warehouse') == 'dev_ins_wh'


def test_ident_rejects_sql_injection():
    with pytest.raises(SystemExit):
        common.ident('a; drop table b', 'table')


def test_require_env_fails_when_missing(monkeypatch):
    monkeypatch.delenv('SOME_MISSING_SECRET', raising=False)
    with pytest.raises(SystemExit):
        common.require_env('SOME_MISSING_SECRET')


def test_guard_requires_yes():
    args = SimpleNamespace(yes=False, env='dev', confirm_env=None)
    with pytest.raises(SystemExit):
        common.guard_destructive(args, '--truncate')


def test_guard_pro_requires_confirm_env():
    args = SimpleNamespace(yes=True, env='pro', confirm_env=None)
    with pytest.raises(SystemExit):
        common.guard_destructive(args, '--truncate')


def test_guard_allows_confirmed_dev():
    args = SimpleNamespace(yes=True, env='dev', confirm_env=None)
    common.guard_destructive(args, '--truncate')


def test_list_stage_groups_files_by_table_folder():
    cur = FakeCursor([
        ('stage/insurance_core/policies/a.parquet', 100),
        ('stage/insurance_core/policies/b.parquet', 200),
        ('stage/insurance_core/claims/c.parquet', 300),
        ('stage/insurance_core/claims/readme.txt', 5),
    ])
    files = common.list_stage(cur, 'db.bronze.stage')
    assert files == {'policies': {'a.parquet': 100, 'b.parquet': 200}, 'claims': {'c.parquet': 300}}


def test_summarize_copy_counts_loaded_files_only():
    rows = [('f1.parquet', 'LOADED', 10, 10, 1, 0), ('f2.parquet', 'LOADED', 5, 5, 1, 0)]
    assert summarize_copy(rows) == (2, 15)


def test_summarize_copy_rerun_returns_zero():
    assert summarize_copy([('Copy executed with 0 files processed.',)]) == (0, 0)


def test_copy_sql_declares_format_and_never_forces_by_default():
    args = SimpleNamespace(bronze_fq='d.bronze', stage_fq='d.bronze.s', file_format_fq='d.bronze.ff', force=False)
    sql = build_copy_sql(args, 'POLICIES')
    assert 'FORMAT_NAME' in sql and 'FORCE' not in sql
    assert 'VALIDATION_MODE' not in sql  # Snowflake rejects it together with MATCH_BY_COLUMN_NAME


def test_manifest_roundtrip(tmp_path):
    f = tmp_path / 'manifest.json'
    f.write_text(json.dumps({'tables': ['policies', 'claims']}))
    assert load_manifest(str(f)) == {'POLICIES', 'CLAIMS'}
    assert load_manifest(None) is None


def test_digest_detects_same_size_content_change(tmp_path):
    a, b = tmp_path / 'a.parquet', tmp_path / 'b.parquet'
    a.write_bytes(b'abcd')
    b.write_bytes(b'abce')
    assert a.stat().st_size == b.stat().st_size
    assert _put.file_digest(a, 'sha256') != _put.file_digest(b, 'sha256')


def test_local_parquet_files_groups_by_folder_and_skips_invalid_names(tmp_path):
    (tmp_path / 'policies').mkdir()
    (tmp_path / 'policies' / 'a.parquet').write_bytes(b'x')
    (tmp_path / 'bad-name').mkdir()
    (tmp_path / 'bad-name' / 'b.parquet').write_bytes(b'x')
    found = _put.local_parquet_files(tmp_path, None)
    assert list(found) == ['policies']


def test_default_file_format_has_no_env_prefix():
    args = SimpleNamespace(
        project='insurance', project_code='ins', env='dev', connection=None, warehouse=None,
        database=None, schema='bronze', stage=None, file_format=None, role=None, tables=None,
    )
    common.resolve_names(args)
    assert args.file_format_fq == 'dev_insurance_db.bronze.parquet_ff'


def test_bronze_tables_returns_uppercase_names():
    args = SimpleNamespace(database='dev_insurance_db', schema='bronze')
    cur = FakeCursor([('policy',), ('CLAIM',)])
    assert common.bronze_tables(cur, args) == {'POLICY', 'CLAIM'}
    assert "table_schema = 'BRONZE'" in cur.sql


def test_expected_stage_sizes_accepts_plain_and_encrypted_size_only():
    assert _put.expected_stage_sizes(100) == {100, 112}
    assert _put.expected_stage_sizes(96) == {96, 112}
    assert 50 not in _put.expected_stage_sizes(100)  # a truncated upload fails the check


class ScriptedCursor:
    """Answers each SQL statement with the rows registered for a fragment of it."""

    def __init__(self, answers):
        self.answers, self.sql, self._last = answers, [], []

    def execute(self, sql):
        self.sql.append(sql)
        for fragment, rows in self.answers.items():
            if fragment in sql:
                self._last = rows
                return
        raise AssertionError(f'unexpected SQL: {sql}')

    def fetchall(self):
        return self._last


VALIDATE_ARGS = SimpleNamespace(
    database='dev_insurance_db', schema='bronze', stage_fq='dev_insurance_db.bronze.s',
    file_format_fq='dev_insurance_db.bronze.parquet_ff',
)


def _validation_cursor(file_columns, table_columns, n_rows=120):
    return ScriptedCursor({
        'COUNT(*)': [(n_rows,)],
        'INFER_SCHEMA': [(c,) for c in file_columns],
        'information_schema.columns': [(c,) for c in table_columns],
    })


def test_validate_table_returns_rows_found_in_the_files():
    cur = _validation_cursor(['id', 'name'], ['ID', 'NAME'])
    assert _load.validate_table(cur, VALIDATE_ARGS, 'POLICY') == 120
    assert "FILE_FORMAT => 'dev_insurance_db.bronze.parquet_ff'" in cur.sql[0]


def test_validate_table_reports_bronze_columns_missing_in_files():
    cur = _validation_cursor(['id'], ['ID', 'NAME'])
    with pytest.raises(RuntimeError, match='would load as NULL.*NAME'):
        _load.validate_table(cur, VALIDATE_ARGS, 'POLICY')


def test_validate_table_reports_file_columns_missing_in_bronze():
    cur = _validation_cursor(['id', 'extra_col'], ['ID'])
    with pytest.raises(RuntimeError, match='would be dropped.*EXTRA_COL'):
        _load.validate_table(cur, VALIDATE_ARGS, 'POLICY')


def test_validate_table_wraps_snowflake_errors():
    import snowflake.connector

    class Boom:
        def execute(self, sql):
            raise snowflake.connector.errors.ProgrammingError(msg='boom')

    with pytest.raises(RuntimeError, match='Validation query failed for POLICY'):
        _load.validate_table(Boom(), VALIDATE_ARGS, 'POLICY')
