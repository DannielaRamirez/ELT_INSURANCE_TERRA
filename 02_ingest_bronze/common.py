#!/usr/bin/env python3
"""Shared helpers for the Bronze load scripts (dev, qa, pro)."""

import argparse
import json
import logging
import os
import re
import sys
import time
import uuid
from datetime import datetime, timezone
from collections import defaultdict
from contextlib import contextmanager
from pathlib import Path

import snowflake.connector

IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_$]*$")
NAME_RE = re.compile(r"^[a-z][a-z0-9_]*$")
ENV_ALLOWED = ("dev", "qa", "pro")
RUN_ID = uuid.uuid4().hex[:12]

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
_logger = logging.getLogger("bronze")


def log(msg: str = "") -> None:
    _logger.info(msg)


@contextmanager
def step(num: str, name: str):
    """Log start/end and duration of a step; log the full traceback on failure and re-raise."""
    log(f"Starting step {num} {name}")
    t0 = time.monotonic()
    try:
        yield
    except Exception:
        _logger.error("FAILED step %s %s", num, name, exc_info=True)
        raise
    log(f"Finished step {num} {name} ({time.monotonic() - t0:.1f}s)")


def ident(value: str, what: str) -> str:
    """Names are interpolated into SQL, so allow plain identifiers only."""
    if not IDENT_RE.match(value):
        sys.exit(f"Invalid {what}: {value!r}")
    return value


def require_env(name: str) -> str:
    """Credentials come from the environment only. No defaults, ever."""
    value = os.environ.get(name)
    if not value:
        sys.exit(f"Missing required environment variable: {name}")
    return value


def add_common_args(ap: argparse.ArgumentParser, default_env: str = "dev") -> None:
    ap.add_argument("--env", default=default_env, choices=ENV_ALLOWED)
    ap.add_argument("--project", default="insurance")
    ap.add_argument("--project-code", default="ins")
    ap.add_argument("--connection", default=None)
    ap.add_argument("--role", default=None)
    ap.add_argument("--private-key-file", default=None)
    ap.add_argument("--warehouse", default=None)
    ap.add_argument("--database", default=None)
    ap.add_argument("--schema", default="bronze")
    ap.add_argument("--stage", default=None)
    ap.add_argument("--file-format", default=None, help="Default: parquet_ff.")
    ap.add_argument("--tables", nargs="*")
    ap.add_argument("--yes", action="store_true", help="Confirm destructive operations.")
    ap.add_argument("--confirm-env", default=None, help="Must equal --env to allow destructive ops in pro.")


def resolve_names(args) -> None:
    for value, what in ((args.project, "project"), (args.project_code, "project_code")):
        if not NAME_RE.match(value):
            sys.exit(f"Invalid {what}: {value!r} (lowercase snake_case expected)")
    kind = "internal" if args.env == "dev" else "external"
    args.connection = ident(args.connection or f"svc_{args.env}_{args.project_code}_loader", "connection")
    args.warehouse = ident(args.warehouse or f"{args.env}_{args.project}_wh", "warehouse")
    args.database = ident(args.database or f"{args.env}_{args.project}_db", "database")
    args.schema = ident(args.schema, "schema")
    args.stage = ident(args.stage or f"{args.env}_{args.project_code}_bronze_{kind}_stage", "stage")
    args.file_format = ident(args.file_format or "parquet_ff", "file_format")
    if args.role:
        ident(args.role, "role")
    args.bronze_fq = f"{args.database}.{args.schema}"
    args.stage_fq = f"{args.bronze_fq}.{args.stage}"
    args.file_format_fq = f"{args.bronze_fq}.{args.file_format}"
    args.wanted = {ident(t, "table").lower() for t in args.tables} if args.tables else None


def guard_destructive(args, action: str) -> None:
    """Block destructive operations unless explicitly confirmed; stricter in pro."""
    if not args.yes:
        sys.exit(f"{action} is destructive. Re-run with --yes to confirm.")
    if args.env == "pro" and args.confirm_env != "pro":
        sys.exit(f"{action} in pro also requires --confirm-env pro.")


def _read_profile(name: str) -> dict:
    import tomllib  # Python 3.11+

    homes = []
    if os.environ.get("SNOWFLAKE_HOME"):
        homes.append(Path(os.environ["SNOWFLAKE_HOME"]))
    homes.append(Path.home() / ".snowflake")
    for home in homes:
        for fname in ("connections.toml", "config.toml"):
            f = home / fname
            if not f.is_file():
                continue
            with open(f, "rb") as fh:
                data = tomllib.load(fh)
            prof = data.get(name) or data.get("connections", {}).get(name)
            if isinstance(prof, dict):
                return prof
    return {}


def _load_private_key(path: str, passphrase: str | None) -> bytes:
    from cryptography.hazmat.primitives import serialization

    pem = Path(path).expanduser().read_bytes()
    key = serialization.load_pem_private_key(pem, password=passphrase.encode() if passphrase else None)
    return key.private_bytes(
        encoding=serialization.Encoding.DER,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )


def connect(args):
    kwargs = dict(
        connection_name=args.connection,
        warehouse=args.warehouse,
        database=args.database,
        schema=args.schema,
        session_parameters={
            "QUERY_TAG": f"{args.project_code}_load:{args.env}:{RUN_ID}",
            "STATEMENT_TIMEOUT_IN_SECONDS": 3600,
        },
    )
    if args.role:
        kwargs["role"] = args.role

    profile = _read_profile(args.connection)
    key_path = (
        getattr(args, "private_key_file", None)
        or os.environ.get("SNOWFLAKE_PRIVATE_KEY_FILE")
        or profile.get("private_key_file")
        or profile.get("private_key_path")
    )
    if key_path:
        if not Path(key_path).expanduser().is_file():
            sys.exit(f"Private key file not found: {key_path} (profile '{args.connection}')")
        passphrase = (
            os.environ.get("SNOWFLAKE_PRIVATE_KEY_PASSPHRASE")
            or profile.get("private_key_file_pwd")
            or profile.get("private_key_passphrase")
        )
        kwargs["private_key"] = _load_private_key(key_path, passphrase)
        kwargs["authenticator"] = "SNOWFLAKE_JWT"
    return snowflake.connector.connect(**kwargs)


def run(cur, sql: str) -> list:
    try:
        cur.execute(sql)
        return cur.fetchall()
    except Exception:
        _logger.error("SQL failed: %s", sql, exc_info=True)
        raise


def list_stage(cur, stage_fq: str, table: str | None = None) -> dict[str, dict[str, int]]:
    """Return {table: {file_name: size}} from LIST. Table = parent folder of each Parquet file."""
    path = f"@{stage_fq}/{table}/" if table else f"@{stage_fq}"
    files: dict[str, dict[str, int]] = defaultdict(dict)
    for row in run(cur, f"LIST {path}"):
        parts = str(row[0]).split("/")
        if len(parts) < 2 or not parts[-1].lower().endswith(".parquet"):
            continue
        files[parts[-2].lower()][parts[-1]] = int(row[1])
    return files


def bronze_tables(cur, args) -> set[str]:
    """Names (uppercase) of the base tables in the Bronze schema, as seen by the connected role."""
    rows = run(
        cur,
        f"SELECT table_name FROM {args.database}.information_schema.tables "
        f"WHERE table_schema = '{args.schema.upper()}' AND table_type = 'BASE TABLE'",
    )
    return {str(r[0]).upper() for r in rows}


def write_audit(path: Path, records: list[dict]) -> None:
    """Persist one JSON line per table/step so every run leaves a trail."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as fh:
        for rec in records:
            fh.write(json.dumps({"run_id": RUN_ID, **rec}) + "\n")


def write_reconcile_result(env: str, counts: dict, path: Path | None = None, **meta) -> Path:
    """Called at the end of 0.3. 0.4 reads this file as its gate before deleting anything.

    meta (level, partial, completed) is stored next to the counts so the gate can judge how strong
    and how complete the reconciliation was.
    """
    path = path or Path(__file__).resolve().parent / "logs" / f"reconcile_result_{env}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        **meta,
        "run_id": RUN_ID,
        "env": env,
        "finished_at": datetime.now(timezone.utc).isoformat(),
        "counts": {k: int(counts.get(k, 0)) for k in ("OK", "WARN", "FAIL", "SKIP")},
    }
    tmp = path.with_name(path.name + ".part")
    tmp.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    os.replace(tmp, path)  # atomic: 0.4 never reads a half-written file
    return path
