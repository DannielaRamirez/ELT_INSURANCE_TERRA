-- =============================================================================
-- 04__create_warehouse_database.sql
-- Warehouse, database and medallion schemas for the platform.
-- Runs as the project owner role (svc_<% env %>_<% project_code %>_owner).
--
-- Run order (bootstrap):
--   dev : 01 -> 02 -> 04 -> 05 -> 06 -> 08 -> 09
--   pro : 01 -> 02 -> 03 -> 04 -> 05 -> 07 -> 08 -> 09
-- Re-running is safe: every statement uses IF NOT EXISTS.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env     dev | qa | pro
--   project insurance
-- Each environment gets its own warehouse and database:
--   dev  -> dev_insurance_wh  / dev_insurance_db
--   pro  -> pro_insurance_wh  / pro_insurance_db
--
-- Optional hardening (not applied): append WITH MANAGED ACCESS to the CREATE
-- SCHEMA statements so that only the schema owner can grant privileges on the
-- objects inside. It does NOT remove the need for 09__create_future_grants.sql.
-- =============================================================================

-- Project owner role: avoids assigning warehouse, database and schema
-- ownership directly to SYSADMIN.
USE ROLE <% env %>_<% project_code %>_owner_role;

-- X-Small warehouse per environment. It suspends after 60 seconds of
-- inactivity and resumes on demand, so idle time does not consume credits.
CREATE WAREHOUSE IF NOT EXISTS <% env %>_<% project %>_wh
  WAREHOUSE_SIZE      = 'X-SMALL'
  AUTO_SUSPEND        = 60
  AUTO_RESUME         = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT             = 'X-Small warehouse for the <% project %> platform (<% env %> environment)';

-- One database per environment for the three medallion layers.
CREATE DATABASE IF NOT EXISTS <% env %>_<% project %>_db
  COMMENT = '<% project %> platform (<% env %>): Bronze, Silver and Gold layers';

-- Bronze: raw data exactly as it arrives from S3.
CREATE SCHEMA IF NOT EXISTS <% env %>_<% project %>_db.bronze
  COMMENT = 'Raw data loaded from the data lake (no transformations)';

-- Silver: cleaned and conformed data, built by dbt.
CREATE SCHEMA IF NOT EXISTS <% env %>_<% project %>_db.silver
  COMMENT = 'Cleaned and conformed data (dbt)';

-- Gold: business-ready models for analytics and BI, built by dbt.
CREATE SCHEMA IF NOT EXISTS <% env %>_<% project %>_db.gold
  COMMENT = 'Business-ready models for analytics (dbt)';

-- Deployment audit trail: schemachange stores its CHANGE_HISTORY table here.
CREATE SCHEMA IF NOT EXISTS <% env %>_<% project %>_db.schemachange
  COMMENT = 'schemachange change history (deployment audit trail)';
