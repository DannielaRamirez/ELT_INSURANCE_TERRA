"""generate_bronze_ddl.py
Location: 02_structure_setup

Reads the schema of ONE Parquet file per table from the S3 landing area (SeaweedFS)
and writes a schemachange migration with one CREATE TABLE per table. It needs no
Snowflake connection, so it can run while the account is unavailable.

The output is a DRAFT: review the types before you run the migration. Parquet files
carry names and types, so nothing is guessed from the data itself.

Usage (from the project root, with the .venv active):
    python -m pip install boto3 pyarrow
    python 00_initial_setup\\01_structure_setup\\0.1_generate_bronze_ddl.py
    python 00_initial_setup\\01_structure_setup\\0.1_generate_bronze_ddl.py --schema staging --output stg.sql

Settings (environment variables, all optional): S3_ENDPOINT, S3_BUCKET, S3_PREFIX,
S3_ACCESS_KEY, S3_SECRET_KEY (same defaults as 05_dev_s3_event_notifier.py).

Identifiers are emitted in lowercase snake_case.
"""
import argparse
import io
import json
import os
import re
from datetime import datetime

import boto3
import pyarrow as pa
import pyarrow.parquet as pq
from botocore.config import Config


S3_ENDPOINT = os.getenv("S3_ENDPOINT", "http://localhost:8333")
S3_BUCKET = os.getenv("S3_BUCKET", "insurance-lake")
S3_PREFIX = os.getenv("S3_PREFIX", "raw/")

s3 = boto3.client(
    "s3",
    endpoint_url=S3_ENDPOINT,
    region_name="us-east-1",
    aws_access_key_id=os.getenv("S3_ACCESS_KEY", "any"),
    aws_secret_access_key=os.getenv("S3_SECRET_KEY", "any"),
    config=Config(s3={"addressing_style": "path"}),  # SeaweedFS expects path-style URLs
)


def snowflake_type(t: pa.DataType) -> str:
    """Map an Arrow (Parquet) type to a Snowflake type. Nested types become VARIANT."""
    if pa.types.is_dictionary(t):
        return snowflake_type(t.value_type)
    if pa.types.is_boolean(t):
        return "BOOLEAN"
    if pa.types.is_integer(t):
        return "NUMBER(38,0)"
    if pa.types.is_floating(t):
        return "FLOAT"
    if pa.types.is_decimal(t):
        return f"NUMBER({t.precision},{t.scale})"
    if pa.types.is_string(t) or pa.types.is_large_string(t):
        return "VARCHAR"
    if pa.types.is_date(t):
        return "DATE"
    if pa.types.is_timestamp(t):
        return "TIMESTAMP_TZ" if t.tz else "TIMESTAMP_NTZ"
    if pa.types.is_time(t):
        return "TIME"
    if (pa.types.is_binary(t) or pa.types.is_large_binary(t)
            or pa.types.is_fixed_size_binary(t)):
        return "BINARY"
    return "VARIANT"  # list, struct, map and anything unexpected


def identifier(name: str) -> str:
    """Unquoted, lower-case snake_case Snowflake identifier."""
    clean = re.sub(r"\W", "_", name).lower()
    return f"c_{clean}" if clean[0].isdigit() else clean


def table_folders() -> list[str]:
    """Table names = sub-folders directly under the landing prefix."""
    names = []
    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=S3_BUCKET, Prefix=S3_PREFIX, Delimiter="/"):
        for cp in page.get("CommonPrefixes", []):
            names.append(cp["Prefix"][len(S3_PREFIX):].strip("/"))
    return sorted(names)


def newest_parquet(table: str):
    """The most recent Parquet file of a table, or None."""
    newest = None
    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=S3_BUCKET, Prefix=f"{S3_PREFIX}{table}/"):
        for obj in page.get("Contents", []):
            if obj["Key"].endswith(".parquet") and (
                newest is None or obj["LastModified"] > newest["LastModified"]
            ):
                newest = obj
    return newest


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--schema", default="bronze", help="target schema (default bronze)")
    parser.add_argument(
        "--output",
        default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                             "v1.0.1__create_bronze_tables.sql"),
    )
    parser.add_argument("--manifest-out", default="manifest.json",
                        help="JSON file with the list of tables (default: manifest.json)")
    args = parser.parse_args()

    blocks, summary = [], []
    for table in table_folders():
        obj = newest_parquet(table)
        if obj is None:
            print(f"  skipped (no Parquet file): {table}")
            continue
        body = s3.get_object(Bucket=S3_BUCKET, Key=obj["Key"])["Body"].read()
        pf = pq.ParquetFile(io.BytesIO(body))
        schema, rows = pf.schema_arrow, pf.metadata.num_rows
        cols = ",\n".join(
            f"    {identifier(f.name):<32}{snowflake_type(f.type)}" for f in schema
        )
        blocks.append(
            f"-- {table}: {len(schema)} columns, {rows} rows in {obj['Key']}\n"
            f"CREATE TABLE IF NOT EXISTS {args.schema}.{identifier(table)} (\n{cols}\n);\n"
        )
        summary.append((table, len(schema), rows))
        print(f"  {table:<28} columns={len(schema):>3}  rows={rows}")

    header = (
        f"-- Generated by 0.1_generate_bronze_ddl.py on {datetime.now():%Y-%m-%d %H:%M}\n"
        f"-- Source: s3://{S3_BUCKET}/{S3_PREFIX} (schema read from one Parquet file per table)\n"
        "-- DRAFT: review every type before running. All columns are nullable on purpose\n"
        "-- (raw layer). Load with COPY INTO ... MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE.\n\n"
    )
    with open(args.output, "w", encoding="utf-8") as f:
        f.write(header + "\n".join(blocks))

    with open(args.manifest_out, "w", encoding="utf-8") as f:
        json.dump(
            {"schema": args.schema, "tables": [identifier(t) for t, _, _ in summary]},
            f, indent=2,
        )

    print(f"\n{len(summary)} tables written to {args.output}")
    print(f"Manifest written to {args.manifest_out}")

if __name__ == "__main__":
    main()
