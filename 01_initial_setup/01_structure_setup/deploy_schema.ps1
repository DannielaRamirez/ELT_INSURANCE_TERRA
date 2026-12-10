# =============================================================================
# deploy_schema.ps1
# Deploys the versioned migrations in this folder (V1.0.1__*.sql, V1.0.2__*.sql ...)
# to Snowflake with schemachange. Applied versions are recorded in
# <DATABASE>.SCHEMACHANGE.CHANGE_HISTORY, so only new files run.
#
# Location : 01_initial_setup\01_structure_setup\deploy_schema.ps1
# Run from : the project root, with the .venv active (schemachange installed).
#
# Prerequisites:
#   - The bootstrap has already run (warehouse, database, SCHEMACHANGE schema, roles).
#   - SNOWFLAKE_ACCOUNT is set (ORG-ACCOUNT format), for example:
#       $env:SNOWFLAKE_ACCOUNT = "KOEKYAU-ES78919"
#   - The private key of the deployment identity exists outside the repository.
#     The keys are generated unencrypted (-nocrypt), so no passphrase is needed. If you
#     ever use an encrypted key, set $env:SNOWFLAKE_PRIVATE_KEY_PASSPHRASE.
#     The default path points to the owner key: svc_<env>_<project_code>_owner_key.p8
#
# Usage:
#   .\01_initial_setup\01_structure_setup\deploy_schema.ps1 -DryRun   # preview only
#   .\01_initial_setup\01_structure_setup\deploy_schema.ps1           # apply
#   .\01_initial_setup\01_structure_setup\deploy_schema.ps1 -Env pro # production
#
# Variables: -Env (allowlist: dev, qa, pro), -Project, -ProjectCode (both
# validated as lowercase snake_case). They derive the owner user
# (svc_<env>_<project_code>_owner), the owner role
# (<env>_<project_code>_owner_role), the warehouse
# (<env>_<project>_wh) and the database (<env>_<project>_db), and are passed
# to schemachange for client-side substitution in the migration files.
#
# Before connecting, a schema guard checks that every CREATE TABLE in the migrations
# is qualified with an allowed schema (-AllowedSchemas, BRONZE by default).
#
# The same migration files are promoted unchanged to production. Environment-specific
# user, key, role, warehouse and database parameters are derived from the script parameters.
# =============================================================================

param(
    [ValidateSet('dev','qa','pro')][string]$Env = 'dev',
    [ValidatePattern('^[a-z][a-z0-9_]{0,20}$')][string]$Project = 'insurance',
    [ValidatePattern('^[a-z][a-z0-9_]{0,10}$')][string]$ProjectCode = 'ins',
    [string]$Account   = $env:SNOWFLAKE_ACCOUNT,
    [string]$User = "svc_${Env}_${ProjectCode}_owner",
    [string]$KeyPath   = "D:\SECRETS\SECRETS_INSURANCE\svc_${Env}_${ProjectCode}_owner_key.p8",
    [string]$Role = "${Env}_${ProjectCode}_owner_role",
    [string]$Warehouse = "${Env}_${Project}_wh",
    [string]$Database  = "${Env}_${Project}_db",
    [string]$Folder    = $PSScriptRoot,
    [string[]]$AllowedSchemas = @("bronze"),
    [switch]$DryRun
)

# Allowlist validation (defense in depth, in case the script is dot-sourced
# with parameters that bypass the Validate* attributes).
$allowedEnvs = @('dev','qa','pro')
if ($allowedEnvs -notcontains $Env) { throw "Env must be one of: $($allowedEnvs -join ', ')" }
if ($Project -notmatch '^[a-z][a-z0-9_]*$') { throw "Project must be lowercase snake_case: $Project" }
if ($ProjectCode -notmatch '^[a-z][a-z0-9_]*$') { throw "ProjectCode must be lowercase snake_case: $ProjectCode" }

$ErrorActionPreference = "Stop"

# 1. Fail fast with a clear message when something is missing.
if (-not $Account) { throw "SNOWFLAKE_ACCOUNT is not set. Use: `$env:SNOWFLAKE_ACCOUNT = 'ORG-ACCOUNT'" }
if (-not (Test-Path $KeyPath)) { throw "Private key not found: $KeyPath" }
if (-not (Get-Command schemachange -ErrorAction SilentlyContinue)) {
    throw "schemachange is not installed in the active environment. Run: python -m pip install schemachange"
}

# 2. Schema guard. The schema is decided by the migration files, not by this script, so
#    check that every CREATE TABLE is qualified with an allowed schema (BRONZE by default).
#    An unqualified name would silently land in the default schema (PUBLIC).
$migrations = Get-ChildItem -Path $Folder -File | Where-Object { $_.Name -match '^[VRA].*\.sql$' }
$createPattern = '(?im)^\s*CREATE\s+(?:OR\s+REPLACE\s+)?(?:TRANSIENT\s+)?TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([\w\.]+)'
foreach ($file in $migrations) {
    foreach ($m in [regex]::Matches((Get-Content $file.FullName -Raw), $createPattern)) {
        $table = $m.Groups[1].Value
        $parts = $table.Split('.')
        if ($parts.Count -lt 2) {
            throw "$($file.Name): table '$table' has no schema. Qualify it, for example BRONZE.$table"
        }
        $schema = $parts[$parts.Count - 2].ToUpper()
        if ($AllowedSchemas -notcontains $schema) {
            throw "$($file.Name): table '$table' targets schema $schema. Allowed: $($AllowedSchemas -join ', ')"
        }
    }
}
Write-Host "Schema guard passed: $($migrations.Count) migration file(s), tables only in $($AllowedSchemas -join ', ')."

# 3. schemachange 4.x requires the 'deploy' subcommand; 3.x does not.
$versionText = (python -m pip show schemachange 2>&1 | Out-String)
$major = 3
if ($versionText -match '(\d+)\.\d+\.\d+') { $major = [int]$Matches[1] }

# 4. Key-pair authentication: schemachange reads the key path from this variable.
$env:SNOWFLAKE_PRIVATE_KEY_PATH = $KeyPath

# 5. Build the command. The deployment role is the environment/project owner role,
#    so every object created by a migration is owned by <env>_<project_code>_owner_role.
$varsJson = @{ env = $Env; project = $Project; project_code = $ProjectCode } |
            ConvertTo-Json -Compress
if ($PSVersionTable.PSVersion -lt [version]'7.3') {
    $varsJson = $varsJson -replace '"', '\"'
}
if (-not $varsJson) { throw "varsJson is empty" }

$sc = @()
if ($major -ge 4) { $sc += "deploy" }
$sc += @(
    "--root-folder",             $Folder,
    "--snowflake-account",       $Account,
    "--snowflake-user",          $User,
    "--snowflake-role",          $Role,
    "--snowflake-warehouse",     $Warehouse,
    "--snowflake-database",      $Database,
    "--change-history-table",    "$Database.SCHEMACHANGE.CHANGE_HISTORY",
    "--create-change-history-table",
    "--vars",                    $varsJson
)
if ($DryRun) { $sc += "--dry-run" }

Write-Host "  vars=$varsJson"
Write-Host "Deploying migrations from $Folder"
Write-Host "  env=$Env project=$Project project_code=$ProjectCode"
Write-Host "  account=$Account user=$User role=$Role database=$Database dry-run=$DryRun"

& schemachange @sc
if ($LASTEXITCODE -ne 0) { throw "schemachange failed with exit code $LASTEXITCODE" }

Write-Host 'Done. Verify with:'
Write-Host "  snow sql -c admin_account -q `"SELECT version, script, status FROM $Database.SCHEMACHANGE.CHANGE_HISTORY ORDER BY installed_on`""
Write-Host "  snow sql -c admin_account -q `"SELECT table_schema, COUNT(*) AS tables FROM $Database.INFORMATION_SCHEMA.TABLES WHERE table_type = 'BASE TABLE' GROUP BY table_schema ORDER BY 1`""
