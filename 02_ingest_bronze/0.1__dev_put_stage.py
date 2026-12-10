#!/usr/bin/env python3
'''
Dev only: SeaweedFS -> local disk -> PUT to the internal stage.

Steps:
    01 Pre-flight (connection, warehouse, stage exists)
    02 Download. Skip only when size AND ETag match what was recorded at download time.
       Simple-upload ETags are also verified as MD5 of the downloaded bytes.
    03 PUT. Skip only when the name is staged AND the local SHA-256 matches the manifest.
       After PUT, the staged size of every file is checked against the local size (an encrypted
       stage reports the size rounded up to a multiple of 16 bytes, which is accepted).

Examples:
    python 02_ingest_bronze/0.1__dev_put_stage.py --env dev
    python 02_ingest_bronze/0.1__dev_put_stage.py --env dev --skip-download --tables policies claims
    python 02_ingest_bronze/0.1__dev_put_stage.py --env dev --clear-stage --yes
'''

import argparse
import hashlib
import json
import os
import sys
from collections import defaultdict
from pathlib import Path

from common import (
    IDENT_RE, add_common_args, connect, guard_destructive, list_stage,
    log, require_env, resolve_names, run, step,
)

MANIFEST_NAME = '.put_manifest.json'
PROJECT_ROOT = Path(__file__).resolve().parents[1]


def file_digest(path: Path, algo: str) -> str:
    h = hashlib.new(algo)
    with open(path, 'rb') as fh:
        for chunk in iter(lambda: fh.read(8 * 1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def expected_stage_sizes(local_size: int) -> set[int]:
    '''Sizes that LIST may report for a file of local_size bytes.

    SNOWFLAKE_SSE (server-side encryption only): the same size.
    SNOWFLAKE_FULL (the default: client-side encryption, AES-CBC with padding): the encrypted size,
    rounded up to the next multiple of 16 bytes, so 1 to 16 bytes more than the original.
    A truncated or partial upload matches neither value.
    '''
    return {local_size, (local_size // 16 + 1) * 16}


def local_parquet_files(landing: Path, wanted) -> dict[str, list[Path]]:
    tables: dict[str, list[Path]] = defaultdict(list)
    for f in sorted(landing.rglob('*.parquet')):
        table = f.parent.name.lower()
        if not IDENT_RE.match(table):
            log(f'[skip] invalid table folder name: {f.parent.name}')
            continue
        if wanted and table not in wanted:
            continue
        tables[table].append(f)
    return tables


def load_manifest(landing: Path) -> dict[str, str]:
    f = landing / MANIFEST_NAME
    return json.loads(f.read_text(encoding='utf-8')) if f.is_file() else {}


def save_manifest(landing: Path, manifest: dict[str, str]) -> None:
    f = landing / MANIFEST_NAME
    tmp = f.with_name(f.name + '.part')
    tmp.write_text(json.dumps(manifest, indent=2, sort_keys=True), encoding='utf-8')
    os.replace(tmp, f)  # atomic


def download(args, landing: Path) -> None:
    try:
        import boto3
        from botocore.config import Config
    except ImportError:
        sys.exit('Step 02 needs boto3 (or use --skip-download).')

    s3 = boto3.client(
        's3',
        endpoint_url=args.s3_endpoint,
        aws_access_key_id=require_env('AWS_ACCESS_KEY_ID'),
        aws_secret_access_key=require_env('AWS_SECRET_ACCESS_KEY'),
        config=Config(retries={'max_attempts': 10, 'mode': 'standard'}),
    )
    prefix = args.s3_prefix.lstrip('/')
    new = skipped = 0
    for page in s3.get_paginator('list_objects_v2').paginate(Bucket=args.s3_bucket, Prefix=prefix):
        for obj in page.get('Contents', []):
            key, size, etag = obj['Key'], obj['Size'], obj['ETag'].strip('"')
            if not key.endswith('.parquet'):
                continue
            target = landing.joinpath(*key[len(prefix):].lstrip('/').split('/'))
            table = target.parent.name.lower()
            if args.wanted and table not in args.wanted:
                continue
            sidecar = target.with_name(target.name + '.etag')
            unchanged = (
                target.is_file() and target.stat().st_size == size
                and sidecar.is_file() and sidecar.read_text().strip() == etag
            )
            if unchanged and not args.redownload:
                skipped += 1
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            tmp = target.with_name(target.name + '.part')
            s3.download_file(args.s3_bucket, key, str(tmp))
            if tmp.stat().st_size != size:
                raise RuntimeError(f'Size mismatch after download: {key}')
            if '-' not in etag and not args.skip_md5 and file_digest(tmp, 'md5') != etag:
                raise RuntimeError(
                    f'MD5 mismatch after download: {key} (use --skip-md5 if the store does not return MD5 ETags)'
                )
            os.replace(tmp, target)
            sidecar.write_text(etag)
            new += 1
    log(f'{new} downloaded, {skipped} unchanged (size and ETag match)')


def put_missing(cur, args, landing: Path) -> None:
    local = local_parquet_files(landing, args.wanted)
    if not local:
        raise RuntimeError(f'No .parquet files under {landing}. Check --landing-dir.')
    manifest = load_manifest(landing)
    uploaded = skipped = 0
    for table, files in local.items():
        staged = list_stage(cur, args.stage_fq, table).get(table, {})
        digests = {f: file_digest(f, 'sha256') for f in files}
        key = lambda f: f.relative_to(landing).as_posix()
        todo = [
            f for f in files
            if args.reupload or f.name not in staged or manifest.get(key(f)) != digests[f]
        ]
        skipped += len(files) - len(todo)
        for f in todo:
            path = f.resolve().as_posix().replace(chr(39), chr(39) * 2)
            rows = run(cur, f"PUT 'file://{path}' @{args.stage_fq}/{table}/ AUTO_COMPRESS = FALSE OVERWRITE = TRUE")
            bad = [r for r in rows if r[6] not in ('UPLOADED', 'SKIPPED')]
            if bad:
                raise RuntimeError(f'PUT problem for {f.name}: {bad[:3]}')
            uploaded += 1
        # Verify what the stage really holds before trusting it.
        after = list_stage(cur, args.stage_fq, table).get(table, {})
        for f in files:
            size = f.stat().st_size
            if after.get(f.name) not in expected_stage_sizes(size):
                raise RuntimeError(
                    f'Stage check failed for {table}/{f.name}: stage={after.get(f.name)} local={size} '
                    f'(expected {sorted(expected_stage_sizes(size))})'
                )
            manifest[key(f)] = digests[f]
        save_manifest(landing, manifest)
        log(f'{table}: {len(todo)} uploaded, {len(files) - len(todo)} already staged and verified')
    log(f'Total: {uploaded} uploaded, {skipped} already staged')


def main() -> int:
    ap = argparse.ArgumentParser(description='Dev only: download from SeaweedFS and PUT to the internal stage.')
    add_common_args(ap, default_env='dev')
    ap.add_argument('--landing-dir', default=str(PROJECT_ROOT / 'data' / 'landing'))
    ap.add_argument('--s3-endpoint', default='http://localhost:8333')
    ap.add_argument('--s3-bucket', default='insurance-lake')
    ap.add_argument('--s3-prefix', default='raw/')
    ap.add_argument('--skip-download', action='store_true')
    ap.add_argument('--redownload', action='store_true')
    ap.add_argument('--reupload', action='store_true')
    ap.add_argument('--skip-md5', action='store_true', help='Do not verify MD5 ETags.')
    ap.add_argument('--clear-stage', action='store_true', help='REMOVE staged files first (destructive).')
    args = ap.parse_args()
    if args.env != 'dev':
        sys.exit('This script is for dev only. qa and pro read S3 through an external stage.')
    resolve_names(args)
    if args.clear_stage:
        guard_destructive(args, '--clear-stage')
    landing = Path(args.landing_dir)

    conn = connect(args)
    cur = conn.cursor()
    failed = False
    try:
        with step('01', 'Pre-flight check'):
            role, wh, db = run(cur, 'SELECT CURRENT_ROLE(), CURRENT_WAREHOUSE(), CURRENT_DATABASE()')[0]
            log(f'role={role} warehouse={wh} database={db}')
            if not wh:
                raise RuntimeError('No active warehouse. Set one in the profile or with --warehouse.')
            run(cur, f'DESC STAGE {args.stage_fq}')

        with step('02', 'Download from SeaweedFS'):
            if args.skip_download:
                log('skipped (--skip-download)')
            else:
                download(args, landing)

        with step('03', 'PUT to the internal stage'):
            if args.clear_stage:
                if args.wanted:
                    for t in sorted(args.wanted):
                        run(cur, f'REMOVE @{args.stage_fq}/{t}/')
                else:
                    run(cur, f'REMOVE @{args.stage_fq}')
                log('stage cleared (--clear-stage)')
            put_missing(cur, args, landing)
    except Exception:
        failed = True
    finally:
        cur.close()
        conn.close()

    if failed:
        log('Stopped at the first failure. Fix the cause and rerun: verified work is skipped.')
        return 1
    log('Next: python 02_ingest_bronze/0.2__load_bronze.py --env dev --plan')
    return 0


if __name__ == '__main__':
    sys.exit(main())
