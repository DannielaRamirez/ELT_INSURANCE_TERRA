-- =============================================================================
-- 02__resource_monitor.sql
-- FinOps guardrail: monthly credit budget for the whole account.
-- The resource monitor is an account-level object, so ACCOUNTADMIN creates it.
-- Re-running is safe.
--
-- Variables (client-side substitution, passed with snow sql -D):
--   env          dev | qa | pro
--   project_code ins
-- The monitor is shared across environments: <% project_code %>_resource_monitor.
-- =============================================================================
USE ROLE ACCOUNTADMIN;

-- Budget of 5 credits per month: notify at 80% and suspend the warehouses at 100%.
CREATE RESOURCE MONITOR IF NOT EXISTS <% project_code %>_resource_monitor
  WITH CREDIT_QUOTA     = 5
       FREQUENCY        = MONTHLY
       START_TIMESTAMP  = IMMEDIATELY
  TRIGGERS ON 80  PERCENT DO NOTIFY
           ON 100 PERCENT DO SUSPEND;

-- The monitor is attached at account level, so every warehouse is covered,
-- including the ones the owner role creates later in 04__create_warehouse_database.sql.
-- The owner role does not need any privilege on the monitor for this to work.
ALTER ACCOUNT SET RESOURCE_MONITOR = <% project_code %>_resource_monitor;
