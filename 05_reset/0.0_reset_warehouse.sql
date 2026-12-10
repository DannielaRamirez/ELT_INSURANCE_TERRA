-- 0.0_reset_warehouse.sql: solo para pruebas del lab (dev)
-- Object names follow env_project(_project_code) convention, so dev_* / pro_*
-- variants of the database, warehouse, roles and users are removed here.
USE ROLE sysadmin;
DROP DATABASE IF EXISTS dev_insurance_db;    -- incluye schemachange y los grants de esa base
DROP WAREHOUSE IF EXISTS dev_insurance_wh;
DROP DATABASE IF EXISTS pro_insurance_db;    -- por si la base de produccion existe en esta cuenta
DROP WAREHOUSE IF EXISTS pro_insurance_wh;
DROP DATABASE IF EXISTS qa_insurance_db;     -- idem qa
DROP WAREHOUSE IF EXISTS qa_insurance_wh;


--El resource monitor se reinicia con cada reset. Al recrearlo, el contador de créditos vuelve a cero, así que cada reset "regala" otros 5 créditos.
--USE ROLE accountadmin;
--DROP RESOURCE MONITOR IF EXISTS ins_resource_monitor;

USE ROLE useradmin;
DROP USER IF EXISTS svc_dev_ins_schemachange;
DROP USER IF EXISTS dev_analyst_one;
DROP USER IF EXISTS svc_dev_ins_deployer_bootstrap;
DROP USER IF EXISTS svc_dev_ins_deployer_loader;
DROP USER IF EXISTS svc_pro_ins_deployer_bootstrap;
DROP USER IF EXISTS svc_pro_ins_deployer_loader;


USE ROLE securityadmin;
DROP ROLE IF EXISTS dev_insurance_loader_role;
DROP ROLE IF EXISTS dev_insurance_transform_role;
DROP ROLE IF EXISTS dev_insurance_analytics_role;
DROP ROLE IF EXISTS pro_insurance_loader_role;
DROP ROLE IF EXISTS pro_insurance_transform_role;
DROP ROLE IF EXISTS pro_insurance_analytics_role;
DROP ROLE IF EXISTS qa_insurance_loader_role;
DROP ROLE IF EXISTS qa_insurance_transform_role;
DROP ROLE IF EXISTS qa_insurance_analytics_role;
DROP ROLE IF EXISTS ins_migration_role;

