-- =============================================================================
-- 08__grant_roles_to_users.sql
-- Assigns the functional roles to the users.
-- Runs as the project owner role: the owner role OWNS the functional roles
-- (created in 01), and the owner of a role can grant it to a user.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env          dev | qa | pro
--   project      insurance
--   project_code ins
--
-- Prerequisites:
--   * 01__create_service_users.sql (the users and functional roles exist, and the
--     functional roles are owned by the owner role).
--   * 05__create_security_roles.sql (object privileges on DB/schemas/WH are set).
-- Re-running is safe: GRANT is idempotent.
-- =============================================================================

USE ROLE <% env %>_<% project_code %>_owner_role;

-- Loading identity: ingestion only (COPY INTO Bronze). One role per service identity.
GRANT ROLE <% env %>_<% project_code %>_loader_role TO USER svc_<% env %>_<% project_code %>_loader;

-- The transformer role (dbt) and the analytics role (BI) are assigned here once
-- their users exist in 01__create_service_users.sql.
