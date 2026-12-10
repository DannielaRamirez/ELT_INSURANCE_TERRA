#!/usr/bin/env python3
"""
Stage 11 (all environments): reconcile Snowflake Bronze against the PostgreSQL source.

Row counts only prove that the load ran. This script compares each Bronze table with its source
table in PostgreSQL, so a silent problem (a column loaded as NULL because of MATCH_BY_COLUMN_NAME,
duplicated rows after --force, missing rows, truncated text) is found.

Steps (each prints "Starting step NN ..." / "Finished step NN ..."):
    01 Pre-flight: Snowflake and PostgreSQL connections, table lists on both sides
    02 Reconcile each table (a failed table does NOT stop the run: all tables are reported)
    03 Report: CSV file + summary

Levels (--level):
    counts   row count + primary key uniqueness
    columns  counts + schema comparison + non-null count per column            (default)
    full     columns + SUM/MIN/MAX of numeric columns, MIN/MAX of date columns,
             SUM of text length, count of TRUE in boolean columns

Naming assumption: Bronze table = PostgreSQL table = Airbyte folder name (case-insensitive).
Airbyte metadata columns (prefixes _airbyte and _ab_cdc) are ignored when they exist only in Bronze.

Empty source tables: Airbyte writes no files for a table with 0 rows, so no Bronze table is created
for it. Such a table is reported as SKIP (not FAIL). As soon as it has rows in PostgreSQL and is still
missing in Bronze, it is reported as FAIL again.

Expected table count: by default it is calculated (source tables minus empty ones without a Bronze
table), and a difference is only a warning because each missing table is reported on its own.
Pass --expected-tables N to require an exact count that stops the run on a mismatch.

Credentials:
    Snowflake  -> connections.toml profile (same as 0.2__load_bronze.py).
    PostgreSQL -> standard libpq variables PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD
                  (or ~/.pgpass), or the --pg-* options. The password is never a command-line option.
                  The session is opened read-only.

Exit code: 0 = all OK (warnings and skips allowed), 1 = at least one FAIL (with --strict, also on WARN).

Examples:
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev --level full
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev --tables policies claims --level full
    python 02_ingest_bronze/0.3__reconcile_bronze.py --env dev --row-tolerance 5

Result file for the cleanup gate: 02_ingest_bronze/logs/reconcile_result_<env>.json
(counts per status, level, partial = --tables was used, completed = no connection/pre-flight error).
"""

import argparse
import csv
import os
import sys
from datetime import datetime
from decimal import Decimal
from pathlib import Path

from common import (
    IDENT_RE, add_common_args, bronze_tables, connect, ident, log, resolve_names, run, step,
    write_reconcile_result,
)

STAGE_DIR = Path(__file__).resolve().parent

INT_TYPES = {"smallint", "integer", "bigint"}
NUM_TYPES = {"numeric", "real", "double precision"}
DATE_TYPES = {"date", "timestamp without time zone", "timestamp with time zone"}
TEXT_TYPES = {"text", "character varying"}


# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
def qpg(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


qsf = qpg  # same quoting rule in Snowflake


def category(pg_type: str) -> str:
    if pg_type in INT_TYPES:
        return "int"
    if pg_type in NUM_TYPES:
        return "num"
    if pg_type in DATE_TYPES:
        return "date"
    if pg_type in TEXT_TYPES:
        return "text"
    if pg_type == "boolean":
        return "bool"
    return "other"


def connect_pg(args):
    try:
        import psycopg as pg  # psycopg 3
    except ImportError:
        try:
            import psycopg2 as pg
        except ImportError:
            sys.exit("PostgreSQL driver missing. Run: pip install \"psycopg[binary]\"  (or psycopg2-binary)")
    kw = {"options": "-c default_transaction_read_only=on"}  # reconcile never writes to the source
    kw["host"] = args.pg_host or os.environ.get("PGHOST") or "localhost"
    for key, value in (("port", args.pg_port), ("dbname", args.pg_database), ("user", args.pg_user)):
        if value:
            kw[key] = value
    conn = pg.connect(**kw)
    conn.autocommit = True
    return conn


def load_pg_metadata(pg, schema: str):
    """Return (tables, columns, primary keys) of the source schema. All names lowercase."""
    tables = {
        str(r[0]).lower()
        for r in run(pg, f"SELECT table_name FROM information_schema.tables "
                         f"WHERE table_schema = '{schema}' AND table_type = 'BASE TABLE'")
        if IDENT_RE.match(str(r[0]))
    }
    columns: dict[str, list[tuple[str, str]]] = {}
    for t, c, d in run(pg, f"SELECT table_name, column_name, data_type FROM information_schema.columns "
                           f"WHERE table_schema = '{schema}' ORDER BY table_name, ordinal_position"):
        columns.setdefault(str(t).lower(), []).append((str(c).lower(), str(d)))
    pks: dict[str, list[str]] = {}
    for t, c in run(pg, f"""
        SELECT c.relname, a.attname
        FROM pg_index i
        JOIN pg_class c ON c.oid = i.indrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum = ANY(i.indkey)
        WHERE i.indisprimary AND n.nspname = '{schema}'
        ORDER BY c.relname, array_position(i.indkey::int2[], a.attnum)"""):
        pks.setdefault(str(t).lower(), []).append(str(c).lower())
    return tables, columns, pks


def pg_has_rows(pg, schema: str, table: str) -> bool:
    """True if the source table has at least one row (stops at the first row found)."""
    return bool(run(pg, f"SELECT EXISTS (SELECT 1 FROM {qpg(schema)}.{qpg(table)})")[0][0])


def load_sf_columns(sf, args) -> dict[str, dict[str, str]]:
    """Return {table_lower: {column_lower: actual_column_name}} for the Bronze schema."""
    out: dict[str, dict[str, str]] = {}
    for t, c in run(sf, f"SELECT table_name, column_name FROM {args.database}.information_schema.columns "
                        f"WHERE table_schema = '{args.schema.upper()}'"):
        out.setdefault(str(t).lower(), {})[str(c).lower()] = str(c)
    return out


def build_metrics(level: str, common_cols, pk, sf_cols):
    """List of (key, postgres expression, snowflake expression, kind, is_aggregate)."""
    m = [("rows", "COUNT(*)", "COUNT(*)", "count", False)]
    if pk and all(c in sf_cols for c in pk):
        pg_pk = ", ".join(qpg(c) for c in pk)
        sf_pk = ", ".join(qsf(sf_cols[c]) for c in pk)
        pg_expr = f"COUNT(DISTINCT ({pg_pk}))" if len(pk) > 1 else f"COUNT(DISTINCT {pg_pk})"
        m.append(("pk_distinct", pg_expr, f"COUNT(DISTINCT {sf_pk})", "count", False))
    if level == "counts":
        return m
    for col, pg_type in common_cols:
        c, s = qpg(col), qsf(sf_cols[col])
        m.append((f"nonnull:{col}", f"COUNT({c})", f"COUNT({s})", "count", False))
        if level != "full":
            continue
        cat = category(pg_type)
        if cat in ("int", "num"):
            for fn in ("SUM", "MIN", "MAX"):
                m.append((f"{fn.lower()}:{col}", f"{fn}({c})", f"{fn}({s})", cat, True))
        elif cat == "date":
            for fn in ("MIN", "MAX"):
                m.append((f"{fn.lower()}:{col}", f"{fn}({c})::date", f"{fn}({s})::date", "date", True))
        elif cat == "text":
            m.append((f"sumlen:{col}", f"SUM(LENGTH({c}))", f"SUM(LENGTH({s}))", "int", True))
        elif cat == "bool":
            m.append((f"true:{col}", f"SUM({c}::int)", f"SUM({s}::int)", "int", True))
    return m


def _as_date(x):
    return x.date() if isinstance(x, datetime) else x


def same(kind: str, a, b, row_tol: int, float_tol: Decimal) -> bool:
    if a is None or b is None:
        return a is None and b is None
    if kind == "count":
        return abs(int(a) - int(b)) <= row_tol
    if kind == "int":
        return int(a) == int(b)
    if kind == "date":
        return _as_date(a) == _as_date(b)
    da, db = Decimal(str(a)), Decimal(str(b))
    return abs(da - db) <= max(Decimal("1e-6"), float_tol * max(abs(da), abs(db)))


# --------------------------------------------------------------------------
def reconcile_table(pg, sf, args, table, pg_cols, pk, sf_cols, add) -> None:
    ignore = tuple(p.lower() for p in args.ignore_prefix)
    pg_names = [c for c, _ in pg_cols]
    missing = [c for c in pg_names if c not in sf_cols]
    extra = [c for c in sf_cols if c not in set(pg_names) and not c.startswith(ignore)]
    note = "; ".join(filter(None, (
        f"missing in Bronze: {', '.join(missing)}" if missing else "",
        f"extra in Bronze: {', '.join(extra)}" if extra else "",
    )))
    add(table, "column_names", len(pg_names), len([c for c in sf_cols if not c.startswith(ignore)]),
        "FAIL" if missing else ("WARN" if extra else "OK"), note)

    common = [(c, t) for c, t in pg_cols if c in sf_cols]
    metrics = build_metrics(args.level, common, pk, sf_cols)
    if not pk:
        add(table, "pk_distinct", "-", "-", "WARN", "no primary key in source: uniqueness not checked")

    pg_fq = f"{qpg(args.pg_schema)}.{qpg(table)}"
    sf_fq = f"{args.bronze_fq}.{qsf(table.upper())}"
    pg_vals = run(pg, f"SELECT {', '.join(m[1] for m in metrics)} FROM {pg_fq}")[0]
    sf_vals = run(sf, f"SELECT {', '.join(m[2] for m in metrics)} FROM {sf_fq}")[0]

    float_tol = Decimal(str(args.float_tolerance))
    rows_equal = pg_vals[0] == sf_vals[0]
    skipped_agg = False
    values = {}
    for (key, _, _, kind, is_agg), a, b in zip(metrics, pg_vals, sf_vals):
        values[key] = (a, b)
        if is_agg and not rows_equal:
            skipped_agg = True
            continue
        ok = same(kind, a, b, args.row_tolerance, float_tol)
        status = "OK" if ok else ("WARN" if kind == "date" else "FAIL")
        add(table, key, a, b, status)
    if skipped_agg:
        add(table, "aggregates", "-", "-", "SKIP", "row counts differ: sums/min/max not compared")
    if "pk_distinct" in values:
        dups = int(values["rows"][1]) - int(values["pk_distinct"][1])
        add(table, "bronze_pk_duplicates", 0, dups, "OK" if dups == 0 else "FAIL",
            "" if dups == 0 else "Bronze has repeated primary keys (reload with --truncate?)")


def worst(statuses) -> str:
    for s in ("FAIL", "WARN", "SKIP"):
        if s in statuses:
            return s
    return "OK"


# --------------------------------------------------------------------------
def main() -> int:
    ap = argparse.ArgumentParser(description="Reconcile Snowflake Bronze against PostgreSQL.")
    add_common_args(ap, default_env="dev")
    ap.add_argument("--expected-tables", type=int, default=None,
                    help="Exact number of Bronze tables; a mismatch stops the run (0 skips the check). "
                         "Default: automatic = source tables minus empty ones without a Bronze table; "
                         "a mismatch is only a warning, and each missing table is reported.")
    ap.add_argument("--level", choices=("counts", "columns", "full"), default="columns")
    ap.add_argument("--pg-schema", default="insurance_core", help="Source schema in PostgreSQL.")
    ap.add_argument("--pg-host", default=None, help="Default: PGHOST or localhost.")
    ap.add_argument("--pg-port", default=None, help="Default: PGPORT or 5432.")
    ap.add_argument("--pg-database", default=None, help="Default: PGDATABASE.")
    ap.add_argument("--pg-user", default=None, help="Default: PGUSER. Password: PGPASSWORD or ~/.pgpass.")
    ap.add_argument("--row-tolerance", type=int, default=0,
                    help="Allowed absolute difference in counts (source still changing). Default: 0.")
    ap.add_argument("--float-tolerance", type=float, default=1e-9,
                    help="Relative tolerance for numeric/float sums. Default: 1e-9.")
    ap.add_argument("--ignore-prefix", nargs="*", default=["_airbyte", "_ab_cdc"],
                    help="Bronze-only columns with these prefixes are not reported. "
                         "Default: _airbyte _ab_cdc.")
    ap.add_argument("--report-dir", default=None, help="Folder for the CSV report. Default: 02_ingest_bronze/logs.")
    ap.add_argument("--strict", action="store_true", help="Warnings also make the run fail.")
    args = ap.parse_args()
    resolve_names(args)
    ident(args.pg_schema, "pg_schema")

    results: list[dict] = []

    def add(table, check, pg_val, sf_val, status, note=""):
        results.append(dict(table=table.upper(), check=check, postgres=pg_val, snowflake=sf_val,
                            status=status, note=note))

    failed = False
    sf_conn = connect(args)
    sf = sf_conn.cursor()
    pg_conn = pg = None
    try:
        # ------------------------------------------------------------ 01 pre-flight
        with step("01", "Pre-flight check"):
            role, wh, db = run(sf, "SELECT CURRENT_ROLE(), CURRENT_WAREHOUSE(), CURRENT_DATABASE()")[0]
            log(f"  Snowflake: env={args.env} role={role} warehouse={wh} database={db}")
            if not wh:
                raise RuntimeError("No active warehouse. Set one in the profile or with --warehouse.")
            pg_conn = connect_pg(args)
            pg = pg_conn.cursor()
            pdb, puser = run(pg, "SELECT current_database(), current_user")[0]
            log(f"  PostgreSQL: database={pdb} user={puser} schema={args.pg_schema} (read-only)")

            sf_names = {t.lower() for t in bronze_tables(sf, args)}
            if not sf_names:
                raise RuntimeError("0 Bronze tables visible to the loader role.")
            pg_tables, pg_columns, pg_pks = load_pg_metadata(pg, args.pg_schema)
            log(f"  Source tables in {args.pg_schema}: {len(pg_tables)}")
            if not pg_tables:
                raise RuntimeError(f"No tables in PostgreSQL schema {args.pg_schema!r}. Check --pg-schema.")

            # Empty source tables have no files, so no Bronze table is expected for them.
            empty_missing = {t for t in pg_tables - sf_names if not pg_has_rows(pg, args.pg_schema, t)}
            if empty_missing:
                log(f"  Empty source tables without a Bronze table: {', '.join(sorted(empty_missing))}")

            if args.expected_tables is None:  # automatic: report every table, never stop here
                expected = len(pg_tables) - len(empty_missing)
                log(f"  Bronze tables: {len(sf_names)} (expected {expected}, automatic)")
                if len(sf_names) != expected:
                    log("  WARNING: Bronze table count differs. See the table_exists checks in the summary.")
            else:  # exact number given on the command line: a mismatch stops the run
                log(f"  Bronze tables: {len(sf_names)}" +
                    (f" (expected {args.expected_tables})" if args.expected_tables else ""))
                if args.expected_tables and len(sf_names) != args.expected_tables:
                    raise RuntimeError(f"Expected {args.expected_tables} Bronze tables, found {len(sf_names)}.")
            sf_columns = load_sf_columns(sf, args)

            both = sorted(t for t in (sf_names & pg_tables) if not args.wanted or t in args.wanted)
            if not args.wanted:
                for t in sorted(pg_tables - sf_names):
                    if t in empty_missing:
                        add(t, "table_exists", "yes", "no", "SKIP",
                            "source table is empty: no files to load, Bronze table not created")
                    else:
                        add(t, "table_exists", "yes", "no", "FAIL", "source table has no Bronze table")
                for t in sorted(sf_names - pg_tables):
                    add(t, "table_exists", "no", "yes", "FAIL", "Bronze table has no source table")
            log(f"  Tables to reconcile: {len(both)}   level={args.level}")

        # ------------------------------------------------------------ 02 reconcile
        with step("02", "Reconcile tables"):
            for table in both:
                start = len(results)
                try:
                    reconcile_table(pg, sf, args, table, pg_columns[table], pg_pks.get(table, []),
                                    sf_columns[table], add)
                except Exception as exc:  # report the table and go on with the next one
                    add(table, "error", "-", "-", "FAIL", str(exc).replace("\n", " ")[:200])
                mine = results[start:]
                bad = [r["check"] for r in mine if r["status"] == "FAIL"]
                status = worst({r["status"] for r in mine})
                log(f"  {table.upper():<40} {status:<5}" + (f" {', '.join(bad[:3])}" if bad else ""))

        # ------------------------------------------------------------ 03 report
        with step("03", "Write the report"):
            out_dir = Path(args.report_dir) if args.report_dir else STAGE_DIR / "logs"
            out_dir.mkdir(parents=True, exist_ok=True)
            report = out_dir / f"reconcile_{args.env}_{datetime.now():%Y%m%d_%H%M%S}.csv"
            with open(report, "w", newline="", encoding="utf-8") as fh:
                w = csv.DictWriter(fh, fieldnames=["table", "check", "postgres", "snowflake", "status", "note"])
                w.writeheader()
                w.writerows(results)
            log(f"  {len(results)} check(s) written to {report.resolve()}")
    except Exception:
        failed = True
    finally:
        if pg is not None:
            pg.close()
        if pg_conn is not None:
            pg_conn.close()
        sf.close()
        sf_conn.close()

    log("\n--- Summary ---")
    by_table: dict[str, list[dict]] = {}
    for r in results:
        by_table.setdefault(r["table"], []).append(r)
    counts = {"OK": 0, "WARN": 0, "FAIL": 0, "SKIP": 0}
    for table in sorted(by_table):
        rows = by_table[table]
        status = worst({r["status"] for r in rows})
        counts[status] = counts.get(status, 0) + 1
        problems = [r for r in rows if r["status"] in ("FAIL", "WARN", "SKIP")]
        log(f"{table:<40} {status:<5} {len(rows)} check(s)")
        for r in problems[:5]:
            log(f"    {r['status']}: {r['check']}  postgres={r['postgres']}  snowflake={r['snowflake']}  {r['note']}")
        if len(problems) > 5:
            log(f"    ... {len(problems) - 5} more in the CSV report")
    log(f"\nTables: {counts['OK']} OK, {counts['WARN']} WARN, {counts['FAIL']} FAIL, {counts['SKIP']} SKIP")
    # Gate for 0.4__cleanup_dev_stage.py. Written on EVERY run (also failed or partial ones), so an
    # older clean result can never be mistaken for the current one.
    write_reconcile_result(args.env, counts, level=args.level, partial=bool(args.wanted), completed=not failed)
    if failed:
        log("\nStopped before finishing (connection or pre-flight error). See the message above.")
        return 1
    if counts["FAIL"] or (args.strict and counts["WARN"]):
        log("\nReconciliation FAILED. Do not run the cleanup or continue to stage 12 until it is explained.")
        return 1
    log("\nReconciliation passed." + (" Next: cleanup, then stage 12 (dbt Silver / Gold)." if args.env == "dev" else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
