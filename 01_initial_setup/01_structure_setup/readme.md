# 01_structure_setup: Bronze tables

Creates the Bronze tables in Snowflake. The table structure is generated from the Parquet files that Airbyte wrote to SeaweedFS, validated against PostgreSQL, and deployed with schemachange as a versioned migration.

All commands are for **PowerShell**, run with the `.venv` active. Every step ends with a **Check**. If a check fails, do not move to the next step.

Prerequisite: [`../01_bootstrap/README.md`](../01_bootstrap/README.md) is finished. The warehouse, the database `dev_insurance_db` and the schemas `bronze` and `schemachange` must exist.

## 1. Contents

| File | Purpose |
|---|---|
| `0.1_generate_bronze_ddl.py` | Reads the Parquet schemas from SeaweedFS and writes the `CREATE TABLE` statements |
| `0.2_validate_bronze_vs_postgres.py` | Compares the generated SQL with PostgreSQL (columns, types, row counts) |
| `v1.0.1__create_bronze_tables.sql` | Generated migration with 57 tables in `bronze` |
| `deploy_schema.ps1` | Deploys the migrations with schemachange |

## 2. Graph

```mermaid
flowchart TD
    A["Step 1<br/>0.1 generate DDL<br/>from the Parquet files in SeaweedFS"] --> B["Step 2<br/>0.2 validate against PostgreSQL"]
    B -->|errors = 0| C["Step 3<br/>deploy_schema.ps1 -DryRun"]
    B -->|errors > 0| A
    C -->|clean| D["Step 4<br/>deploy_schema.ps1<br/>schemachange applies v1.0.1"]
    C -->|errors| C
    D --> E["Check: v1.0.1 = Success<br/>57 tables in bronze"]

    classDef ins fill:#e8f1fd,stroke:#2e6fbd,color:#000
    classDef check fill:#e8f8ee,stroke:#27ae60,color:#000
    class A,B,C,D ins
    class E check
```

## 3. Before you start

- SeaweedFS is running (`docker start seaweedfs`) and contains the Airbyte files in `insurance-lake/raw/`.
- PostgreSQL is running.
- Packages in the `.venv`:

```powershell
python -m pip install boto3 pyarrow psycopg2-binary schemachange
```

- The private key of the service user is stored outside the repository (for example in `D:\SECRETS\`).

## 4. Step 1: generate the DDL

```powershell
cd D:\ELT_INSURANCE\01_initial_setup\01_structure_setup
$env:S3_ENDPOINT   = "http://localhost:8333"
$env:S3_BUCKET     = "insurance-lake"
$env:S3_PREFIX     = "raw/"
$env:S3_ACCESS_KEY = "any"
$env:S3_SECRET_KEY = "any"
python .\0.1_generate_bronze_ddl.py
```

**Check:** the script reports `57 tables written` to `v1.0.1__create_bronze_tables.sql`.

## 5. Step 2: validate against PostgreSQL

```powershell
$env:PGHOST="localhost"; $env:PGPORT="5432"; $env:PGDATABASE="<database>"
$env:PGUSER="<user>"; $env:PGPASSWORD="<password>"
python .\0.2_validate_bronze_vs_postgres.py --sql .\v1.0.1__create_bronze_tables.sql --schema insurance_core
```

**Check:** `Tables checked: 57 | errors: 0 | warnings: 0`.

- Fix every `[ERROR]` and generate the DDL again.
- A row-count warning is normal if PostgreSQL changed after the Airbyte sync. Run the sync again and compare.
- Clear the database password when you finish: `Remove-Item Env:PGPASSWORD`.

## 6. Step 3: dry run

Validate first, then deploy. After a migration is applied, **never edit** its file: schemachange stores a checksum and fails if the file changes. For a change, create `V1.0.2__...sql`.

```powershell
cd D:\ELT_INSURANCE
$env:SNOWFLAKE_ACCOUNT = "ORG-ACCOUNT"
$env:SNOWFLAKE_PRIVATE_KEY_PASSPHRASE = "<passphrase>"     # only if the key has a passphrase
.\01_initial_setup\01_structure_setup\deploy_schema.ps1 -DryRun            # dev (default)
.\01_initial_setup\01_structure_setup\deploy_schema.ps1 -Env pro -DryRun   # production preview
```

`-Env` (dev, qa, pro), `-Project` and `-ProjectCode` are validated (allowlist + snake_case) and derive the owner user `svc_<env>_<project_code>_owner`, the owner role `<env>_<project_code>_owner_role`, the warehouse `<env>_<project>_wh` and the database `<env>_<project>_db`.

**Check:** the output shows `Skipping execution` and `scripts_applied=1`, and there are no red errors.

## 7. Step 4: real deployment

```powershell
.\01_initial_setup\01_structure_setup\deploy_schema.ps1
Remove-Item Env:SNOWFLAKE_PRIVATE_KEY_PASSPHRASE
```

**Check:**

```powershell
snow sql -c account_admin -q "SELECT version, script, status FROM dev_insurance_db.schemachange.CHANGE_HISTORY ORDER BY installed_on"
snow sql -c account_admin -q "SELECT table_schema, COUNT(*) AS tables FROM dev_insurance_db.INFORMATION_SCHEMA.TABLES WHERE table_type = 'BASE TABLE' GROUP BY table_schema ORDER BY 1"
```

Expected: `v1.0.1` with status `Success`, and 57 tables in `bronze`.

## 8. Next

Load the data: `PUT` the Parquet files to the internal stage, `COPY INTO` the staging tables, then `MERGE` into Bronze.

## 9. Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `ModuleNotFoundError: No module named 'pyarrow'` (or `psycopg2`) | Package missing in the `.venv` | `pip install pyarrow` / `pip install psycopg2-binary` |
| `... is not digitally signed` | PowerShell execution policy | `Set-ExecutionPolicy -Scope Process Bypass` in the same window |
| `schemachange --version` shows a usage error | This schemachange version has no `--version` flag | Use `pip show schemachange` |
| Dry run finds no migration files | `deploy_schema.ps1` points to the wrong folder | Check the folder name in the `-f` argument |
| Connection or key error in the real run | Wrong account, user, key path or passphrase | Check `SNOWFLAKE_ACCOUNT`, the key file and the passphrase |
| `'*' is not recognized` at the end of the script | Wrong quotes in the `Write-Host` hint lines | Use double quotes with `` `" `` for the inner quotes |

## 10. Security rules

- Never commit passwords, passphrases or `.p8` keys. Use environment variables and clear them after use.
- Do not share screenshots that show passwords.

