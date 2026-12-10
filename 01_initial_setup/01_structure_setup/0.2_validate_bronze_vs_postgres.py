"""
validate_bronze_vs_postgres.py
Compares the generated Bronze DDL (v1.0.1__create_bronze_tables.sql) with PostgreSQL.

Checks per table in the DDL:
  1. The table exists in PostgreSQL.
  2. Every PostgreSQL column exists in the Snowflake DDL (missing = ERROR).
  3. Extra columns in the DDL that are not Airbyte metadata (_AIRBYTE_*, _AB_CDC_*) = ERROR.
  4. The Snowflake type is compatible with the PostgreSQL type (mismatch = WARN).
  5. Row count: PostgreSQL COUNT(*) vs rows in the Parquet file (read from the DDL comment).

Checks per table in PostgreSQL:
  6. Every PostgreSQL table has a CREATE TABLE in the DDL.
     - Missing and the table has rows = ERROR (no Parquet file in S3: check the Airbyte stream,
       the publication and the grants, then sync and generate the DDL again).
     - Missing and the table is empty = SKIP (Airbyte writes no file for an empty table,
       so the generator cannot read its columns).

Usage (PowerShell):
  $env:PGHOST="localhost"; $env:PGPORT="5432"; $env:PGDATABASE="<db>"
  $env:PGUSER="<user>"; $env:PGPASSWORD="<password>"
  python .\\0.2_validate_bronze_vs_postgres.py --sql .\\v1.0.1__create_bronze_tables.sql --schema insurance_core

Requires: pip install psycopg2-binary
"""
import argparse
import os
import re
import sys

import psycopg2

META_PREFIXES = ("_AIRBYTE_", "_AB_CDC_")

# PostgreSQL data_type -> acceptable Snowflake type prefixes
TYPE_MAP = {
    "smallint": ("NUMBER", "FLOAT"),
    "integer": ("NUMBER", "FLOAT"),
    "bigint": ("NUMBER", "FLOAT"),
    "numeric": ("NUMBER", "FLOAT"),
    "real": ("FLOAT",),
    "double precision": ("FLOAT",),
    "boolean": ("BOOLEAN",),
    "character varying": ("VARCHAR",),
    "character": ("VARCHAR",),
    "text": ("VARCHAR",),
    "uuid": ("VARCHAR",),
    "date": ("DATE", "VARCHAR", "TIMESTAMP"),
    "timestamp without time zone": ("TIMESTAMP", "VARCHAR"),
    "timestamp with time zone": ("TIMESTAMP", "VARCHAR"),
    "json": ("VARIANT", "VARCHAR"),
    "jsonb": ("VARIANT", "VARCHAR"),
}


def parse_ddl(path):
    text = open(path, encoding="utf-8").read()
    tables = {}
    pattern = re.compile(
        r"--\s*(\w+):\s*(\d+)\s*columns,\s*(\d+)\s*rows.*?\n"
        r"CREATE TABLE IF NOT EXISTS\s+\w+\.(\w+)\s*\((.*?)\n\);",
        re.S | re.I,
    )
    for m in pattern.finditer(text):
        _, _, rows, table, body = m.groups()
        cols = {}
        for line in body.strip().splitlines():
            line = line.strip().rstrip(",")
            if not line or line.startswith("--"):
                continue
            name, _, dtype = line.partition(" ")
            cols[name.strip().upper()] = dtype.strip().upper()
        tables[table.lower()] = {"rows": int(rows), "cols": cols}
    return tables


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sql", required=True)
    ap.add_argument("--schema", default="public")
    args = ap.parse_args()

    tables = parse_ddl(args.sql)
    if not tables:
        sys.exit("No tables found in the SQL file. Check the --sql path.")

    conn = psycopg2.connect()  # reads PG* environment variables
    cur = conn.cursor()
    errors = warns = skips = 0

    # ---------------------------------------------------------------- DDL -> PostgreSQL
    for table, info in sorted(tables.items()):
        cur.execute(
            "SELECT column_name, data_type FROM information_schema.columns "
            "WHERE table_schema=%s AND table_name=%s ORDER BY ordinal_position",
            (args.schema, table),
        )
        pg_cols = {c.upper(): t for c, t in cur.fetchall()}
        if not pg_cols:
            print(f"[ERROR] {table}: not found in PostgreSQL schema '{args.schema}'")
            errors += 1
            continue

        sf_cols = info["cols"]
        for col, pg_type in pg_cols.items():
            if col not in sf_cols:
                print(f"[ERROR] {table}.{col}: exists in PostgreSQL, missing in DDL")
                errors += 1
                continue
            ok = TYPE_MAP.get(pg_type)
            if ok and not sf_cols[col].startswith(ok):
                print(f"[WARN ] {table}.{col}: PostgreSQL {pg_type} vs Snowflake {sf_cols[col]}")
                warns += 1
        for col in sf_cols:
            if col not in pg_cols and not col.startswith(META_PREFIXES):
                print(f"[ERROR] {table}.{col}: in DDL but not in PostgreSQL")
                errors += 1

        cur.execute(f'SELECT COUNT(*) FROM "{args.schema}"."{table}"')
        pg_rows = cur.fetchone()[0]
        if pg_rows != info["rows"]:
            print(f"[WARN ] {table}: rows PostgreSQL={pg_rows} vs Parquet={info['rows']}")
            warns += 1

    # ---------------------------------------------------------------- PostgreSQL -> DDL
    cur.execute(
        "SELECT table_name FROM information_schema.tables "
        "WHERE table_schema=%s AND table_type='BASE TABLE' ORDER BY table_name",
        (args.schema,),
    )
    pg_tables = [r[0] for r in cur.fetchall()]
    for table in pg_tables:
        if table.lower() in tables:
            continue
        cur.execute(f'SELECT EXISTS (SELECT 1 FROM "{args.schema}"."{table}")')
        if cur.fetchone()[0]:
            print(f"[ERROR] {table}: exists in PostgreSQL with rows, missing in DDL "
                  f"(no Parquet file in S3: check the Airbyte stream, publication and grants)")
            errors += 1
        else:
            print(f"[SKIP ] {table}: exists in PostgreSQL but is empty, "
                  f"so Airbyte wrote no Parquet file and there is no DDL")
            skips += 1

    print(f"\nTables in DDL: {len(tables)} | tables in PostgreSQL: {len(pg_tables)} | "
          f"errors: {errors} | warnings: {warns} | skipped: {skips}")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
