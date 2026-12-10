-- =============================================================================
-- 05__create_security_roles.sql
-- Least-privilege grants on EXISTING objects of the environment database
-- (<% env %>_<% project %>_db) and warehouse (<% env %>_<% project %>_wh)
-- to the functional roles.
-- Runs as the project owner role (svc_<% env %>_<% project_code %>_owner).
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env     dev | qa | pro
--   project insurance
--
-- Prerequisites:
--   * 01__create_service_users.sql (functional roles exist, owned by the owner role).
--   * 04__create_warehouse_database.sql (database, schemas and warehouse exist).
-- Re-running is safe: GRANT is idempotent.
--
-- Design:
--   The owner role owns the database, schemas, warehouse and functional roles,
--   so it issues these grants with no account-level grant privilege.
--   FUTURE grants are NOT issued here: in standard schemas Snowflake requires the
--   global MANAGE GRANTS privilege for them, and the owner role intentionally
--   does not hold it. They live in 09__create_future_grants.sql (SECURITYADMIN).
--   Stage privileges are granted in 06__dev_create_internal_stage.sql (dev)
--   or 07__pro_create_external_stage.sql (pro).
-- =============================================================================

USE ROLE <% env %>_<% project_code %>_owner_role;

-- Loader role: ingests into bronze. It can insert, read and truncate (for
-- controlled reloads). No UPDATE, no DELETE and no DDL.
-- ALL TABLES covers existing tables; FUTURE TABLES are granted in 09.
GRANT USAGE ON DATABASE <% env %>_<% project %>_db                TO ROLE <% env %>_<% project_code %>_loader_role;
GRANT USAGE ON SCHEMA   <% env %>_<% project %>_db.bronze         TO ROLE <% env %>_<% project_code %>_loader_role;
GRANT INSERT, SELECT, TRUNCATE ON ALL TABLES IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_loader_role;
GRANT USAGE ON WAREHOUSE <% env %>_<% project %>_wh               TO ROLE <% env %>_<% project_code %>_loader_role;

-- Transformer role (dbt): reads bronze and builds objects in silver and gold.
GRANT USAGE ON DATABASE <% env %>_<% project %>_db                TO ROLE <% env %>_<% project_code %>_transform_role;
GRANT USAGE ON SCHEMA   <% env %>_<% project %>_db.bronze         TO ROLE <% env %>_<% project_code %>_transform_role;
GRANT SELECT ON ALL TABLES IN SCHEMA <% env %>_<% project %>_db.bronze TO ROLE <% env %>_<% project_code %>_transform_role;
-- The role owns what it creates, so no table or view grants are needed on
-- silver and gold.
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA <% env %>_<% project %>_db.silver TO ROLE <% env %>_<% project_code %>_transform_role;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA <% env %>_<% project %>_db.gold   TO ROLE <% env %>_<% project_code %>_transform_role;
GRANT USAGE ON WAREHOUSE <% env %>_<% project %>_wh               TO ROLE <% env %>_<% project_code %>_transform_role;

-- Analytics role: read-only on gold. Objects that dbt creates later are covered
-- by the FUTURE grants in 09__create_future_grants.sql.
GRANT USAGE ON DATABASE <% env %>_<% project %>_db                TO ROLE <% env %>_<% project_code %>_analytics_role;
GRANT USAGE ON SCHEMA   <% env %>_<% project %>_db.gold           TO ROLE <% env %>_<% project_code %>_analytics_role;
GRANT SELECT ON ALL TABLES IN SCHEMA <% env %>_<% project %>_db.gold TO ROLE <% env %>_<% project_code %>_analytics_role;
GRANT SELECT ON ALL VIEWS  IN SCHEMA <% env %>_<% project %>_db.gold TO ROLE <% env %>_<% project_code %>_analytics_role;
GRANT USAGE ON WAREHOUSE <% env %>_<% project %>_wh               TO ROLE <% env %>_<% project_code %>_analytics_role;
