# 02_ingest_bronze: PostgreSQL -> SeaweedFS/S3 -> Snowflake Bronze (initial load)

Python >= 3.11. Run every command from the project root (`D:\ELT_INSURANCE`).
Dependencies live in the root `requirements.txt` (needs snowflake-connector-python,
cryptography, boto3, psycopg[binary], pytest).

## Files (run order = number)
| File | Purpose |
|---|---|
| `0.1__dev_put_stage.py` | dev only: SeaweedFS -> disk -> PUT to the internal stage |
| `0.2__load_bronze.py` | COPY INTO Bronze + verification (dev, qa, pro) |
| `0.3__reconcile_bronze.py` | Bronze vs PostgreSQL reconciliation (dev, qa, pro); read-only on both sides |
| `0.4__cleanup_dev_stage.py` | dev only: REMOVE the staged files and delete `data/landing`, only after a clean full reconcile |
| `common.py` | shared helpers; the only importable module (no digit in its name) |
| `tests/` | unit tests: `test_common.py` (helpers, 0.1, 0.2), `test_cleanup.py` (0.4 gate), `test_reconcile.py` (0.3 result file, fake connections), `test_scripts_load.py` (every script loads: catches a name missing from `common.py`) |

## Run order (PowerShell)
    $env:AWS_ACCESS_KEY_ID = "..."          # from a secret manager, never from code
    $env:AWS_SECRET_ACCESS_KEY = "..."
    $env:PGDATABASE = "..."; $env:PGUSER = "..."   # PostgreSQL source (reconcile)
    $env:PGPASSWORD = "..."                 # never from code, never a command-line option

    python -m pytest 02_ingest_bronze/tests
    python 02_ingest_bronze/0.1__dev_put_stage.py --env dev
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --plan
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --validate-only
    python 02_ingest_bronze/0.2__load_bronze.py --env dev --manifest manifest.json
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev --level counts
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --dry-run
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --yes
  ## If the error is logic for example in this case one table contains no records in Postgres and for that don't create the ddl
    python 02_ingest_bronze/0.4__cleanup_dev_stage.py --env dev --yes --accept-skips

## Rerun policy
A non-empty table stops the load. Use `--resume` to continue an interrupted load, or
`--truncate --yes` for a clean reload (`--confirm-env pro` is also required in pro).

## Verify on your account first
- Snowflake rejects VALIDATION_MODE together with MATCH_BY_COLUMN_NAME (confirmed in dev: "does not support COPY with
  transform"). So `--validate-only` parses the staged files with `SELECT COUNT(*) FROM @stage/<table>/ (FILE_FORMAT => ...)`
  and compares their columns with the Bronze table using `INFER_SCHEMA`. It loads nothing and reports every failing table.
  Its first run on a live account confirms that INFER_SCHEMA works on the internal stage.
- check_file_format reads the USE_LOGICAL_TYPE property from DESC FILE FORMAT.
- The post-PUT check compares staged size with local size. A stage with the default encryption
  (SNOWFLAKE_FULL) reports the encrypted size, rounded up to a multiple of 16 bytes (1 to 16
  bytes more), and that is accepted; any other size fails the check.
- If SeaweedFS does not return MD5 ETags, run 0.1 with --skip-md5.
- MATCH_BY_COLUMN_NAME leaves unmatched columns NULL silently: Reconcile must profile nulls.

## Reconcile (0.3__reconcile_bronze.py)
Compares every Bronze table with its PostgreSQL table (schema `insurance_core` by default,
`--pg-schema` to change it). The PostgreSQL session is read-only; the password comes from
`PGPASSWORD` or `~/.pgpass`.

| `--level` | Checks |
|---|---|
| `counts` | row count + primary key uniqueness |
| `columns` (default) | counts + column names + non-null count per column (finds columns that `MATCH_BY_COLUMN_NAME` left NULL) |
| `full` | columns + SUM/MIN/MAX of numbers, MIN/MAX of dates, SUM of text length, TRUE count of booleans |

- A failed table does not stop the run: every table is reported. Exit code 1 if any check is FAIL
  (`--strict`: also on WARN).
- The CSV report goes to `02_ingest_bronze/logs/reconcile_<env>_<timestamp>.csv` (`--report-dir` to change it).
- If PostgreSQL still changes after the extract, allow a margin with `--row-tolerance N`.
- Do not run the stage cleanup or start stage 12 until the reconcile passes.

## Cleanup (0.4__cleanup_dev_stage.py)
Dev only. It reads `02_ingest_bronze/logs/reconcile_result_<env>.json`, which 0.3 writes at the end of
every run, and deletes only if all of this holds:

- same environment, and the result is not older than `--max-age-minutes` (default 120)
- the reconcile completed and covered all tables (not a `--tables` run)
- level at least `--min-level` (default `columns`)
- FAIL = 0 and WARN = 0; SKIP = 0 unless `--accept-skips` (review why a table was skipped first)

It then runs `REMOVE` on the internal stage (and checks that it is empty) and deletes the local
`data/landing` folder (it refuses any other folder). Logs and audit files are kept, and the Parquet
originals stay in SeaweedFS, so rerunning 0.1 restores everything. Use `--dry-run` first.
