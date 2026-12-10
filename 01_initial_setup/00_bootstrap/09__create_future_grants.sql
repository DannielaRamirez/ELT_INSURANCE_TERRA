-- =============================================================================
-- 09__create_future_grants.sql
-- FUTURE object privileges for the functional roles.
-- Runs in the short administrative phase (connection account_admin; the script
-- switches to SECURITYADMIN). It is the only elevated step after the owner phase.
--
-- Why a separate script:
--   In standard schemas Snowflake requires the global MANAGE GRANTS privilege to
--   grant on FUTURE objects. SECURITYADMIN holds it by default. The owner role
--   intentionally does not, so it cannot run these statements.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env     dev | qa | pro
--   project insurance
--
-- Prerequisites:
--   * 01__create_service_users.sql (functional roles exist).
--   * 04__create_warehouse_database.sql (the schemas exist).
-- Re-running is safe: GRANT is idempotent.
-- =============================================================================

USE ROLE SECURITYADMIN;

GRANT INSERT, SELECT, TRUNCATE ON FUTURE TABLES IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_loader_role;
GRANT USAGE ON FUTURE FILE FORMATS IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_loader_role;
GRANT USAGE ON ALL FILE FORMATS    IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_loader_role;

GRANT SELECT ON FUTURE TABLES IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_transform_role;
GRANT SELECT ON FUTURE TABLES IN SCHEMA <% env %>_<% project %>_db.gold   TO ROLE <% env %>_<% project_code %>_analytics_role;
GRANT SELECT ON FUTURE VIEWS  IN SCHEMA <% env %>_<% project %>_db.gold   TO ROLE <% env %>_<% project_code %>_analytics_role;
