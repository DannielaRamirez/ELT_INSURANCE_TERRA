/* =============================================================================
   01__create_service_users.sql
   Location : 00_initial_setup/00_bootstrap
   Run mode : ONE-TIME, MANUAL, by the account's initial administrator
              (connection account_admin, role ACCOUNTADMIN).
   Purpose  : Create the identities, the project owner role, and the base
              functional roles, with the minimum account-level privileges
              needed to build the platform.

   Variables (client-side substitution, passed with snow sql -D):
     env          dev | qa | pro        (allowlisted by the launcher)
     project      insurance
     project_code ins

   Identities (dev shown):
     insurance_admin         - human admin (password + MFA), backup identity.
     svc_dev_ins_owner       - project owner service (key-pair). Creates and owns
                               the warehouse, database, schemas, stages and the
                               functional roles.
     svc_dev_ins_loader      - loading service (key-pair). COPY INTO Bronze only.

   Roles created here:
     <% env %>_<% project_code %>_owner_role       - owns the project objects. It holds only
                                                    three account privileges: CREATE
                                                    WAREHOUSE, CREATE DATABASE and CREATE ROLE.
     <% env %>_<% project_code %>_loader_role      - ingests files into bronze.
     <% env %>_<% project_code %>_transform_role   - builds silver and gold (dbt).
     <% env %>_<% project_code %>_analytics_role   - read-only access to gold.

   Ownership design:
     The functional roles are created BY the owner role, so the owner role OWNS
     them. That is what allows 08__grant_roles_to_users.sql to run as the owner,
     without SECURITYADMIN. The owner role does NOT hold MANAGE GRANTS; the
     FUTURE grants are issued once, under SECURITYADMIN, by 09__create_future_grants.sql.

   The admin password is read from ADMIN_PASSWORD (see the launcher).
   Keep the .p8 private keys OUT of the repository.
   ============================================================================= */

-- ---------------------------------------------------------------------------
-- 1. Create the users (USERADMIN)
-- ---------------------------------------------------------------------------
USE ROLE USERADMIN;

CREATE USER IF NOT EXISTS <% project %>_admin
  TYPE                 = PERSON
  DEFAULT_ROLE         = sysadmin
  PASSWORD             = '<% ctx.env.ADMIN_PASSWORD %>'
  MUST_CHANGE_PASSWORD = TRUE
  COMMENT              = 'Human admin for the <% project %> platform (password + MFA)';

CREATE USER IF NOT EXISTS svc_<% env %>_<% project_code %>_owner
  TYPE           = SERVICE
  DEFAULT_ROLE   = <% env %>_<% project_code %>_owner_role
  RSA_PUBLIC_KEY = 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA21NCABzX/5ltvl4mbShsR+AiQrML3t1tpSS01C26Oog+PAcJ5tG2CVfffvC7wPoTddL9W0dwMKsGr4GeTAkBFqYWfyBbrQPhtZxShW8/nmriQaE/S07xvC4kpFGiAWyjSJBI9l3OfJsq7TYGV+KV6/fPzsdplNkBasaV6/U9Rm1e3ZzqxA+4hC/HRcFrsG30jBj8i2eE2K0nJhgSg1MtSUMpVes9HsLxZOEerTdcBEyrK0XYXQ1+fSAzJl9gOOEHf/ANXgSc3gF1trgJQO1OhgYdFl9B3Tr12fNiji2Ah5QQTdtAWD5J2qtjAdoqzwSagSV30YwgtNk51vegNLScMwIDAQAB'
  COMMENT        = 'Project owner: creates and owns warehouse, database, schemas, stages and functional roles (key-pair only)';

CREATE USER IF NOT EXISTS svc_<% env %>_<% project_code %>_loader
  TYPE           = SERVICE
  DEFAULT_ROLE   = <% env %>_<% project_code %>_loader_role
  RSA_PUBLIC_KEY = 'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAtK9sgBVj7EZAiHsEM6hn/zCqSDQ/kGYdVWmXxjdEDF0+edDTi2dKmzsBjMNJLJimnjL3rSDMsMt9llo0Pl0ZDOGh/zStfMu8RsPyAmyo1ejyXBEFOwitkKSt7Og4k1hszzsa1SODf0Iux7Fj2lENrNUdNUCTIzr0uDZ5YKCfvjxzgC79nAiVtVxGvEKMgF5tRw7oommw6YJxZuSCpxWsxf9DrkHoG9Vn/6B9uoMtSGWyMkjE1Srw6WNawFnuN1aMkS19cXYQrgD+fgMS3E4eEnCvrQc/Kur/PQqS1q6+atP8iZqAcjKT/xxXdmq+6fcgkflrNsqeFWVBAI4PhateawIDAQAB'
  COMMENT        = 'Loader: COPY INTO from the stage into Bronze (key-pair only)';

-- ---------------------------------------------------------------------------
-- 2. Human admin: accountadmin for the manual one-time scripts (02, 03, 09)
-- ---------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;

GRANT ROLE accountadmin TO USER <% project %>_admin;

-- ---------------------------------------------------------------------------
-- 3. Project owner role and its three account-level privileges
--    (SECURITYADMIN manages roles and grants; the privileges are granted by
--    ACCOUNTADMIN because they are account-level)
-- ---------------------------------------------------------------------------
USE ROLE SECURITYADMIN;

CREATE ROLE IF NOT EXISTS <% env %>_<% project_code %>_owner_role
  COMMENT = 'Owns the <% env %> <% project %> project objects';

-- Account administrators can manage the project through role inheritance.
GRANT ROLE <% env %>_<% project_code %>_owner_role TO ROLE sysadmin;

USE ROLE ACCOUNTADMIN;

GRANT CREATE WAREHOUSE ON ACCOUNT TO ROLE <% env %>_<% project_code %>_owner_role;
GRANT CREATE DATABASE  ON ACCOUNT TO ROLE <% env %>_<% project_code %>_owner_role;
GRANT CREATE ROLE      ON ACCOUNT TO ROLE <% env %>_<% project_code %>_owner_role;

-- ---------------------------------------------------------------------------
-- 4. Assign the owner role to the owner service (and to the human admin as
--    backup). Functional roles are granted in 08__grant_roles_to_users.sql.
-- ---------------------------------------------------------------------------
USE ROLE SECURITYADMIN;

GRANT ROLE <% env %>_<% project_code %>_owner_role TO USER svc_<% env %>_<% project_code %>_owner;
GRANT ROLE <% env %>_<% project_code %>_owner_role TO USER <% project %>_admin;

-- accountadmin and sysadmin are deliberately NOT granted to the owner service.

-- ---------------------------------------------------------------------------
-- 5. Functional roles and hierarchy (created and OWNED by the owner role)
--    ACCOUNTADMIN can activate the owner role through the hierarchy
--    (accountadmin inherits sysadmin, which inherits the owner role).
-- ---------------------------------------------------------------------------
USE ROLE <% env %>_<% project_code %>_owner_role;

-- One role per function: ingest, transform, consume.
CREATE ROLE IF NOT EXISTS <% env %>_<% project_code %>_loader_role      COMMENT = 'Ingests files into bronze (<% env %>)';
CREATE ROLE IF NOT EXISTS <% env %>_<% project_code %>_transform_role COMMENT = 'Builds silver and gold (dbt, <% env %>)';
CREATE ROLE IF NOT EXISTS <% env %>_<% project_code %>_analytics_role   COMMENT = 'Read-only access to gold (<% env %>)';

-- Custom roles roll up to sysadmin so ownership stays centralized.
GRANT ROLE <% env %>_<% project_code %>_loader_role      TO ROLE sysadmin;
GRANT ROLE <% env %>_<% project_code %>_transform_role TO ROLE sysadmin;
GRANT ROLE <% env %>_<% project_code %>_analytics_role   TO ROLE sysadmin;

-- ---------------------------------------------------------------------------
-- 6. ONE-TIME MIGRATION (only if the functional roles already exist and are
--    owned by SECURITYADMIN, because an earlier version of this script created
--    them). CREATE ROLE IF NOT EXISTS above does not change an existing owner.
--    Uncomment, run once, comment again.
-- ---------------------------------------------------------------------------
 USE ROLE SECURITYADMIN;
 GRANT OWNERSHIP ON ROLE <% env %>_<% project_code %>_loader_role      TO ROLE <% env %>_<% project_code %>_owner_role COPY CURRENT GRANTS;
 GRANT OWNERSHIP ON ROLE <% env %>_<% project_code %>_transform_role TO ROLE <% env %>_<% project_code %>_owner_role COPY CURRENT GRANTS;
 GRANT OWNERSHIP ON ROLE <% env %>_<% project_code %>_analytics_role   TO ROLE <% env %>_<% project_code %>_owner_role COPY CURRENT GRANTS;


