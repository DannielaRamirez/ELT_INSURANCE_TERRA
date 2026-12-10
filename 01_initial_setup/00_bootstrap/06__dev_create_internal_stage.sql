-- =============================================================================
-- 06__dev_create_internal_stage.sql
-- DEV environment only: internal stage that receives the Parquet files
-- uploaded with PUT. Production uses 07__pro_create_external_stage.sql instead.
-- Runs as the project owner role, so the owner role owns the stage.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env          dev
--   project      insurance
--   project_code ins
-- Object names:
--   database : dev_insurance_db
--   stage    : dev_ins_bronze_internal_stage
--
-- Prerequisites:
--   * 01__create_service_users.sql (dev_insurance_loader_role exists).
--   * 04__create_warehouse_database.sql (dev_insurance_db.bronze exists).
--   * 05__create_security_roles.sql (object privileges configured).
-- Re-running is safe: CREATE ... IF NOT EXISTS and GRANT are idempotent.
-- =============================================================================

USE ROLE <% env %>_<% project_code %>_owner_role;

-- Named internal stage for dev testing. Files are Parquet.
CREATE STAGE IF NOT EXISTS <% env %>_<% project %>_db.bronze.<% env %>_<% project_code %>_bronze_internal_stage
  FILE_FORMAT = (TYPE = 'PARQUET')
  COMMENT     = 'dev environment: Parquet files uploaded with PUT';

-- WRITE lets the loader PUT files into the stage; READ lets COPY INTO read them.
GRANT READ, WRITE ON STAGE <% env %>_<% project %>_db.bronze.<% env %>_<% project_code %>_bronze_internal_stage TO ROLE <% env %>_<% project_code %>_loader_role;
