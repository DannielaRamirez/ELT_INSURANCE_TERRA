-- =============================================================================
-- 07__pro_create_external_stage.sql
-- PRODUCTION environment only: external stage on S3.
-- Dev environment uses 06__dev_create_internal_stage.sql instead.
-- Runs as the project owner role, so the owner role owns the stage.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env          pro
--   project      insurance
--   project_code ins
-- Object names:
--   database : pro_insurance_db
--   stage    : pro_ins_bronze_external_stage
--
-- Prerequisites:
--   * 01__create_service_users.sql (pro_insurance_loader_role exists).
--   * 03__pro_create_storage_integration.sql ran once, and the owner role
--     has USAGE on the storage integration (granted in that script).
--   * 04__create_warehouse_database.sql (pro_insurance_db.bronze exists).
--   * 05__create_security_roles.sql (object privileges configured).
--
-- Additional variables (passed by deploy_pro_bootstrap.bat with -D):
--   s3_url               S3 location of the landing files, e.g. s3://<bucket>/<prefix>/
--   storage_integration  Name of the storage integration that grants access
--                        (kept explicit in the launcher: pro_ins_s3_storage_integration)
-- Re-running is safe, but CREATE ... IF NOT EXISTS does not update an existing stage.
-- =============================================================================

USE ROLE <% env %>_<% project_code %>_owner_role;

-- The storage integration delegates authentication to an AWS IAM role, so no
-- AWS keys are stored in Snowflake.
CREATE STAGE IF NOT EXISTS <% env %>_<% project %>_db.bronze.<% env %>_<% project_code %>_bronze_external_stage
  URL                 = '<% s3_url %>'
  STORAGE_INTEGRATION = <% storage_integration %>
  FILE_FORMAT         = (TYPE = 'PARQUET')
  COMMENT             = 'pro environment: Parquet files in S3';

-- USAGE lets COPY INTO read the files from the stage.
GRANT USAGE ON STAGE <% env %>_<% project %>_db.bronze.<% env %>_<% project_code %>_bronze_external_stage TO ROLE <% env %>_<% project_code %>_loader_role;
