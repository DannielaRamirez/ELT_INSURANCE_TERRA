# 00_bootstrap: Snowflake account setup

One-time setup of the Snowflake account for the ELT_INSURANCE project: service users, resource monitor, warehouse, database, roles, grants and stages.

The document has two parts. **Part A is introduction only — no commands to run.** **Part B is where execution begins** (Step 1 onward). If you already have the CLI installed and a working `account_admin` connection, jump straight to [Part B, Step 3](#part-b--execution-commands).

When this folder is finished, continue with [`../02_ingest_bronze/README.md`](../02_ingest_bronze/README.md).

All commands are for **PowerShell**, run from `D:\ELT_INSURANCE` with the `.venv` active. Every step ends with a **Check**. If a check fails, do not move to the next step.

---

## Part A — Overview (introduction, no commands)

### A.1 What gets created

| File | Purpose | Environment |
|---|---|---|
| `01__create_service_users.sql` | Creates `insurance_admin` and the service users | dev and pro |
| `02__resource_monitor.sql` | Creates the resource monitor `ins_resource_monitor` | dev and pro |
| `03__pro_create_storage_integration.sql` | Storage integration with AWS S3 | pro only, **run once by hand** |
| `04__create_warehouse_database.sql` | Warehouse and database | dev and pro |
| `05__create_security_roles.sql` | Roles | dev and pro |
| `06__grant_roles_to_users.sql` | Grants roles to users | dev and pro |
| `07__dev_create_internal_stage.sql` | Internal stage (files are loaded with `PUT`) | dev only |
| `08__pro_create_external_stage.sql` | External stage on S3 | pro only |
| `deploy_dev_bootstrap.bat` | Launcher for the local environment | dev |
| `deploy_pro_bootstrap.bat` | Launcher for production | pro |

dev = local development, pro = production.

### A.2 Variable substitution

Every bootstrap script receives `env` (`dev`, `qa`, `pro`), `project` (`insurance`) and `project_code` (`ins`) with `-D`, validated against an allowlist by the launchers. They drive the object names: `dev_insurance_wh`, `dev_insurance_db`, `dev_insurance_loader_role`, `svc_dev_ins_deployer_bootstrap`, `ins_resource_monitor`. The AWS storage integration stays explicit (`pro_ins_s3_storage_integration`) because it is tied to the IAM trust policy.

### A.3 Flow

```mermaid
flowchart TD
    A["Step 1<br/>Install Snowflake CLI in .venv"] --> B["Step 2<br/>Connection account_admin<br/>role ACCOUNTADMIN"]
    B --> C["Step 3<br/>0.1 service users<br/>0.2 resource monitor<br/>(0.3 storage integration: pro only)"]
    C --> D["Step 4<br/>First login as INSURANCE_ADMIN<br/>new connection admin_account"]
    D --> E["Step 5<br/>0.4 warehouse and database<br/>0.5 roles, 0.6 grants<br/>0.7 internal stage (dev) or 0.8 external stage (pro)"]
    E --> F["Check: warehouse, database,<br/>BRONZE and SCHEMACHANGE schemas exist"]
    F --> G["Next: 02_ingest_bronze"]

    classDef admin fill:#fde8e8,stroke:#c0392b,color:#000
    classDef ins fill:#e8f1fd,stroke:#2e6fbd,color:#000
    classDef check fill:#e8f8ee,stroke:#27ae60,color:#000
    class B,C admin
    class D,E ins
    class F,G check
```

Red = `ACCOUNTADMIN` (one time). Blue = normal work with lower privileges. Green = final check.

### A.4 Prerequisites (before you start)

- Python 3.10 or higher (`python --version`).
- The account identifier in the format `ORG-ACCOUNT` (Snowsight: account menu, bottom left, View account details).
- The user name and password of the account's initial user.
- Your private keys (`.p8`) stored **outside the repository**, for example in `D:\SECRETS\`.

---

## Part B — Execution (commands start here)

> **Execution begins at Step 1 below.** Part A above is context only.

### Step 1: install the Snowflake CLI

```powershell
cd D:\ELT_INSURANCE
python -m venv .venv
.\.venv\Scripts\Activate.ps1      # if it fails: Set-ExecutionPolicy -Scope Process Bypass
python -m pip install snowflake-cli
snow --version
```

**Check:** `snow --version` prints a version number.

### Step 2: temporary `account_admin` connection

This connection is temporary. It is used only for the first setup.

```powershell
snow connection add
```

| Question | Answer |
|---|---|
| Connection name | `account_admin` |
| Account | `ORG-ACCOUNT` |
| User | the initial user's login name |
| Password | its password |
| Role | `ACCOUNTADMIN` |
| Warehouse | empty (it does not exist yet) |

```powershell
snow connection test -c account_admin
snow sql -c account_admin -q "select current_user(), current_role(), current_account()"
```

**Check:** both commands work and the role is `ACCOUNTADMIN`.

### Step 3: service users and resource monitor (one time)

Run `0.1` and `0.2` (and `0.3` in production) with the `account_admin` connection. The launcher reads the password for the new `INSURANCE_ADMIN` user from an environment variable and passes `env` / `project` / `project_code` to every script.

```powershell
cd D:\ELT_INSURANCE\01_initial_setup\00_bootstrap

$env:ADMIN_PASSWORD = "<new password for INSURANCE_ADMIN>"
.\deploy_dev_bootstrap.bat          # local; use deploy_pro_bootstrap.bat for production
Remove-Item Env:ADMIN_PASSWORD
```

Do not use single quotes or the characters `<` and `%` inside the password.

**Check:**

```powershell
snow sql -c account_admin -q "SHOW USERS"
snow sql -c account_admin -q "SHOW RESOURCE MONITORS"
```

You should see `INSURANCE_ADMIN` and the service users. The resource monitor `ins_resource_monitor` should appear with its quota.

> Important: `0.3` (storage integration, production only) must run **once, by hand**. Re-creating it with `CREATE OR REPLACE` changes the IAM user ARN and the external ID, and this breaks the AWS trust policy and the external stage.

### Step 4: switch to `INSURANCE_ADMIN`

1. Log in to Snowsight as `INSURANCE_ADMIN` with the password from Step 3.
2. Snowflake forces a password change. Do it, and enable MFA if requested. The CLI cannot complete this first change.
3. Create the permanent connection:

```powershell
snow connection add            # name: admin_account, user: INSURANCE_ADMIN, role: SYSADMIN
snow connection test -c admin_account
```

4. Remove the temporary connection: delete the `[account_admin]` block from `C:\Users\<you>\.snowflake\connections.toml`, or run `snow connection remove account_admin` if your version has that command.

**Check:** `snow sql -c admin_account -q "select current_user()"` returns `INSURANCE_ADMIN`.

Keep the initial user as an emergency account only: long password stored outside the repository, MFA enabled, and no daily use.

### Step 5: warehouse, database, roles and stage

Run `0.4` to `0.7` in local, or `0.4` to `0.6` and `0.8` in production, with the `admin_account` connection. Check the `CONN` value inside the launcher before you run it, so that it uses the connection from Step 4.

**Check:**

```powershell
snow sql -c admin_account -q "SHOW WAREHOUSES"
snow sql -c admin_account -q "SHOW DATABASES"
snow sql -c admin_account -q "SHOW SCHEMAS IN DATABASE DEV_INSURANCE_DB"
```

The warehouse, the database and the `BRONZE` and `SCHEMACHANGE` schemas must exist before you continue with `01_structure_setup`.

---

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `Connection ... is not configured` | The launcher uses a connection name that does not exist | Run `snow connection list` and use an existing name |
| `... is not digitally signed` | PowerShell execution policy | `Set-ExecutionPolicy -Scope Process Bypass` in the same window |
| `Encoding mismatch detected` | Warning from the CLI | Harmless; see `snow helpers detect-encoding` if the output has strange characters |
| `ADMIN_PASSWORD is not set` | The environment variable is missing in this window | Set `$env:ADMIN_PASSWORD` before you run the launcher |

## Security rules

- Never commit passwords, passphrases or `.p8` keys. Use environment variables and clear them after use.
- Do not share screenshots that show passwords.
- Use `ACCOUNTADMIN` only in Steps 2 and 3. Everything else runs with `INSURANCE_ADMIN` or the service users.

