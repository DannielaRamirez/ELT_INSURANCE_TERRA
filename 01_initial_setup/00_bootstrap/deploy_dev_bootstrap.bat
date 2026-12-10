@echo off
setlocal EnableExtensions
cd /d "%~dp0"

rem ============================================================
rem  deploy_dev_bootstrap.bat
rem  Usage:
rem    deploy_dev_bootstrap.bat          Phase 1 (01, 02 as account_admin)
rem                                      + Phase 2 (03, 04, 05, 06 as svc_dev_ins_owner)
rem                                      + Phase 3 (07 as account_admin).
rem    deploy_dev_bootstrap.bat phase2   Phase 2 + Phase 3.
rem    deploy_dev_bootstrap.bat phase3   Phase 3 only.
rem ============================================================

rem --- Configuration ---
set "ENV=dev"
set "PROJECT=insurance"
set "PROJECT_CODE=ins"
set "OWNER_USER=svc_%ENV%_%PROJECT_CODE%_owner"
set "ADMIN_USER=%PROJECT%_admin"
set "CONN_BOOT=account_admin"
set "CONN_OWNER=%OWNER_USER%"
set "PHASE=%~1"

rem --- Allowlist validation ---
if /i "%ENV%"=="dev" goto :env_ok
if /i "%ENV%"=="qa" goto :env_ok
if /i "%ENV%"=="pro" goto :env_ok
echo ERROR: env "%ENV%" is not allowed. Allowed values: dev, qa, pro.
goto :failed
:env_ok
if /i "%PROJECT%"=="insurance" goto :project_ok
echo ERROR: project "%PROJECT%" is not allowed. Allowed value: insurance.
goto :failed
:project_ok
if /i "%PROJECT_CODE%"=="ins" goto :code_ok
echo ERROR: project_code "%PROJECT_CODE%" is not allowed. Allowed value: ins.
goto :failed
:code_ok

rem --- Locate the Snowflake CLI ---
set "SNOW="
where snow >nul 2>&1 && set "SNOW=snow"
if not defined SNOW if exist "%CD%\..\..\.venv\Scripts\snow.exe" set "SNOW=%CD%\..\..\.venv\Scripts\snow.exe"
if defined SNOW goto :snow_ok
echo ERROR: Snowflake CLI not found. Activate the .venv and try again.
goto :failed
:snow_ok

set "VARS=-D "env=%ENV%" -D "project=%PROJECT%" -D "project_code=%PROJECT_CODE%""

echo ========================================
echo DEV bootstrap: starting... (env=%ENV%, project=%PROJECT%, code=%PROJECT_CODE%)
echo ========================================

if "%PHASE%"=="" goto :phase1
if /i "%PHASE%"=="phase2" goto :phase2_entry
if /i "%PHASE%"=="phase3" goto :phase3_entry
echo ERROR: unknown argument "%PHASE%". Use no argument, phase2 or phase3.
goto :failed

rem ============================================================
rem  PHASE 1: temporary connection (ACCOUNTADMIN) -> 01 and 02
rem ============================================================
:phase1
if defined ADMIN_PASSWORD goto :pw_ok
echo ERROR: ADMIN_PASSWORD is not set in this window.
echo        Set $env:ADMIN_PASSWORD before running the launcher.
goto :failed
:pw_ok

echo.
echo PHASE 1 of 3: running as %CONN_BOOT% (ACCOUNTADMIN, temporary)

echo [1/7] Starting 01 Create Service Users...
"%SNOW%" sql --connection %CONN_BOOT% %VARS% -f "01__create_service_users.sql"
if errorlevel 1 goto :failed
echo [1/7] Finished 01 Create Service Users

echo [2/7] Starting 02 Create Resource Monitor...
"%SNOW%" sql --connection %CONN_BOOT% %VARS% -f "02__resource_monitor.sql"
if errorlevel 1 goto :failed
echo [2/7] Finished 02 Create Resource Monitor

rem ============================================================
rem  PHASE 2: service owner connection (svc_dev_ins_owner) -> 04, 05, 06, 08
rem ============================================================
:phase2_entry
echo.
echo PHASE 2 of 3: verifying connection "%CONN_OWNER%"...
"%SNOW%" connection test --connection %CONN_OWNER% >nul 2>&1
if errorlevel 1 goto :owner_unavailable

echo PHASE 2 of 3: running as %CONN_OWNER%

echo [3/7] Starting 03 Create Warehouse and Database...
"%SNOW%" sql --connection %CONN_OWNER% %VARS% -f "04__create_warehouse_database.sql"
if errorlevel 1 goto :failed
echo [3/7] Finished 03 Create Warehouse and Database

echo [4/7] Starting 04 Grant Object Privileges to Roles...
"%SNOW%" sql --connection %CONN_OWNER% %VARS% -f "05__create_security_roles.sql"
if errorlevel 1 goto :failed
echo [4/7] Finished 04 Grant Object Privileges to Roles

echo [5/7] Starting 05 Create Internal Stage...
"%SNOW%" sql --connection %CONN_OWNER% %VARS% -f "06__dev_create_internal_stage.sql"
if errorlevel 1 goto :failed
echo [5/7] Finished 05 Create Internal Stage

echo [6/7] Starting 06 Assign Roles to Users...
"%SNOW%" sql --connection %CONN_OWNER% %VARS% -f "08__grant_roles_to_users.sql"
if errorlevel 1 goto :failed
echo [6/7] Finished 06 Assign Roles to Users

rem ============================================================
rem  PHASE 3: temporary connection (ACCOUNTADMIN) -> 09 (FUTURE grants)
rem ============================================================
:phase3_entry
echo.
echo PHASE 3 of 3: verifying connection "%CONN_BOOT%"...
"%SNOW%" connection test --connection %CONN_BOOT% >nul 2>&1
if errorlevel 1 goto :admin_unavailable

echo PHASE 3 of 3: running as %CONN_BOOT% (ACCOUNTADMIN, temporary)

echo [7/7] Starting 07 Grant Future Privileges (SECURITYADMIN)...
"%SNOW%" sql --connection %CONN_BOOT% %VARS% -f "09__create_future_grants.sql"
if errorlevel 1 goto :failed
echo [7/7] Finished 07 Grant Future Privileges (SECURITYADMIN)

echo.
echo ========================================
echo DEV bootstrap finished successfully.
echo ========================================
echo Cleanup reminders:
echo   1. Remove the temporary [%CONN_BOOT%] section from %USERPROFILE%\.snowflake\connections.toml.
echo   2. Clear the password in PowerShell: Remove-Item Env:ADMIN_PASSWORD
echo Next: continue with ..\..\01_structure_setup\README.md
exit /b 0

rem ============================================================
rem  STOP POINTS
rem ============================================================
:owner_unavailable
echo.
echo ERROR: the "%CONN_OWNER%" connection is missing or failed authentication.
echo        Add the [%CONN_OWNER%] profile (with its key-pair or credentials) in:
echo        %USERPROFILE%\.snowflake\connections.toml
echo        Then resume with: deploy_dev_bootstrap.bat phase2
exit /b 1

:admin_unavailable
echo.
echo ERROR: the "%CONN_BOOT%" connection is missing or failed authentication.
echo        Phase 3 needs the temporary admin profile in:
echo        %USERPROFILE%\.snowflake\connections.toml
echo        Then resume with: deploy_dev_bootstrap.bat phase3
exit /b 1

:failed
echo.
echo ========================================
echo DEV bootstrap FAILED. Fix the error above and run again.
echo ========================================
exit /b 1

