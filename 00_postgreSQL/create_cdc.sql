-- =====================================================
-- CDC SETUP FOR insurance_core  (run AFTER insurance_core_postgres_v2.sql)
-- Run as the same role that owns the tables.
--
-- Naming convention (snake_case, one identity per tool):
--   CDC user        : airbyte_cdc_user
--   Publication     : airbyte_insurance_pub
--   Replication slot: airbyte_insurance_slot
-- =====================================================

-- 0. PRE-CHECKS (read-only)
SHOW wal_level;               -- must be: logical
SHOW max_replication_slots;   -- at least 1
SHOW max_wal_senders;         -- at least 1

-- 1. CDC USER (idempotent; the role survived the schema drop)
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'airbyte_cdc_user') THEN
    CREATE ROLE airbyte_cdc_user LOGIN REPLICATION NOSUPERUSER NOCREATEDB NOCREATEROLE;
  ELSE
    ALTER ROLE airbyte_cdc_user LOGIN REPLICATION NOSUPERUSER NOCREATEDB NOCREATEROLE;
  END IF;
END $$;
-- Set the password interactively, outside the script:
-- \password airbyte_cdc_user

-- 2. READ-ONLY ACCESS (the old grants disappeared with the schema)
GRANT CONNECT ON DATABASE insurance_business TO airbyte_cdc_user;
GRANT USAGE ON SCHEMA insurance_core TO airbyte_cdc_user;
GRANT SELECT ON ALL TABLES IN SCHEMA insurance_core TO airbyte_cdc_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA insurance_core GRANT SELECT ON TABLES TO airbyte_cdc_user;

-- 3. PUBLICATION: rebuilt from the real table list, excluding the answer key
--    (legacy publication names are dropped on the way)
DROP PUBLICATION IF EXISTS airbyte_ins_pub;
DROP PUBLICATION IF EXISTS airbyte_pub;

DO $$
DECLARE tbls text;
BEGIN
  SELECT string_agg(format('%I.%I', schemaname, tablename), ', ' ORDER BY tablename)
  INTO tbls
  FROM pg_tables
  WHERE schemaname = 'insurance_core'
    AND tablename <> 'ai_eval_label';          -- keep the answer key out of Bronze

  EXECUTE 'CREATE PUBLICATION airbyte_insurance_pub FOR TABLE ' || tbls;
  RAISE NOTICE 'airbyte_insurance_pub created with: %', tbls;
END $$;

-- 4. REPLICATION SLOT (created only if missing)
SELECT pg_create_logical_replication_slot('airbyte_insurance_slot', 'pgoutput')
WHERE NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = 'airbyte_insurance_slot');

-- 5. VERIFICATION
SELECT rolname, rolsuper, rolreplication FROM pg_roles WHERE rolname = 'airbyte_cdc_user';
-- Expect: rolsuper = false, rolreplication = true

SELECT count(*) AS published_tables,
       bool_or(tablename = 'ai_eval_label') AS answer_key_published     -- expect false
FROM pg_publication_tables WHERE pubname = 'airbyte_insurance_pub';

SELECT count(*) AS tables_in_schema FROM pg_tables WHERE schemaname = 'insurance_core';
-- Expect: published_tables = tables_in_schema - 1

SELECT slot_name, plugin, slot_type, active,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained_wal
FROM pg_replication_slots;

-- 6. TEST: no-op update that still writes WAL
UPDATE insurance_core.customer SET updated_at = updated_at WHERE customer_id = 1;
SELECT slot_name, confirmed_flush_lsn, pg_current_wal_lsn() AS current_lsn
FROM pg_replication_slots;

-- 7. GRANTS CHECK (the grants must exist on the NEW tables, the schema was recreated)
SELECT count(*) FROM information_schema.role_table_grants
WHERE grantee = 'airbyte_cdc_user' AND table_schema = 'insurance_core';
-- Expect: one row per table in the schema (about 55)

-- 8. In CDC mode, the sync tool only shows tables that have a primary key
SELECT c.relname
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'insurance_core' AND c.relkind = 'r'
  AND NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conrelid = c.oid AND k.contype = 'p');
-- Expect: 0 rows

-- 9. The answer key must stay out of the CDC stream
REVOKE SELECT ON insurance_core.ai_eval_label FROM airbyte_cdc_user;

