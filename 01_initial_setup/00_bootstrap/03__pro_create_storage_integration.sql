-- =============================================================================
-- 03__pro_create_storage_integration.sql
-- PRODUCTION environment only: storage integration for the external stage on S3.
-- Dev environment uses 06__dev_create_internal_stage.sql instead.
-- Runs in the administrative phase (connection account_admin, ACCOUNTADMIN).
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env          pro
--   project      insurance
--   project_code ins
-- Object name: <% env %>_<% project_code %>_s3_storage_integration (pro_ins_s3_storage_integration)
--
-- Prerequisites:
--   * 01__create_service_users.sql (the owner role exists).
--
-- SECURITY-SENSITIVE, KEPT EXPLICIT (do not parameterize):
--   * the AWS IAM role ARN and the S3 allowed locations,
--   * the GRANT of USAGE on the integration.
-- Run once by hand: CREATE OR REPLACE changes the IAM user ARN and external ID.
--
-- The owner role creates the external stage (07__pro_create_external_stage.sql),
-- so it is the role that receives USAGE on the integration.
-- =============================================================================

USE ROLE ACCOUNTADMIN;

CREATE STORAGE INTEGRATION IF NOT EXISTS <% env %>_<% project_code %>_s3_storage_integration
  TYPE = EXTERNAL_STAGE
  STORAGE_PROVIDER = 'S3'
  ENABLED = TRUE
  STORAGE_AWS_ROLE_ARN = 'arn:aws:iam::503461439732:role/snowflake-insurance-stage-role'
  STORAGE_ALLOWED_LOCATIONS = ('s3://insurance-db-stage-s3/');

--STORAGE_AWS_ROLE_ARN = 'arn:aws:iam::<% aws_account_id %>:role/snowflake-insurance-stage-role'
GRANT USAGE ON INTEGRATION <% env %>_<% project_code %>_s3_storage_integration TO ROLE <% env %>_<% project_code %>_owner_role;

-- Returns STORAGE_AWS_IAM_USER_ARN and STORAGE_AWS_EXTERNAL_ID for the IAM trust policy.
DESC INTEGRATION <% env %>_<% project_code %>_s3_storage_integration;
