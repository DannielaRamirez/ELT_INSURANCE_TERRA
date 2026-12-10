"""05_dev_s3_event_notifier.py  (dev = local simulation of AWS)
Location: 00_AWS_setup

Simulates S3 Event Notifications. In real AWS, S3 publishes an "ObjectCreated" event
to SQS every time a file lands in the bucket. SeaweedFS does not publish S3-format
events to LocalStack, so this script does the same job: it lists the Parquet files
under the landing prefix and sends ONE S3-style event message per NEW file.

The message body has the same structure as a real S3 event, so the consumer code is
identical in production. Production pair (future): the bucket notification
configuration, which makes this script unnecessary.

Usage:
    python 05_dev_s3_event_notifier.py --once   # one pass, then exit
    python 05_dev_s3_event_notifier.py          # poll every POLL_SECONDS until Ctrl+C

Settings (environment variables, all optional):
    S3_ENDPOINT   default http://localhost:8333   (SeaweedFS S3 API)
    S3_BUCKET     default insurance-lake
    S3_PREFIX     default raw/
    S3_ACCESS_KEY / S3_SECRET_KEY   only if SeaweedFS S3 authentication is enabled
    SQS_ENDPOINT  default http://localhost:4566   (LocalStack)
    POLL_SECONDS  default 10
    NOTIFIER_STATE default .notifier_state.json   (remembers which files were announced)
"""
import json
import os
import sys
import time
from datetime import datetime, timezone
from urllib.parse import quote_plus

import boto3
from botocore.config import Config

S3_ENDPOINT = os.getenv("S3_ENDPOINT", "http://localhost:8333")
S3_BUCKET = os.getenv("S3_BUCKET", "insurance-lake")
S3_PREFIX = os.getenv("S3_PREFIX", "raw/")
SQS_ENDPOINT = os.getenv("SQS_ENDPOINT", "http://localhost:4566")
QUEUE_NAME = "dev-landing-events"
POLL_SECONDS = int(os.getenv("POLL_SECONDS", "10"))
STATE_FILE = os.getenv("NOTIFIER_STATE", ".notifier_state.json")
REGION = "us-east-1"

s3 = boto3.client(
    "s3",
    endpoint_url=S3_ENDPOINT,
    region_name=REGION,
    aws_access_key_id=os.getenv("S3_ACCESS_KEY", "any"),
    aws_secret_access_key=os.getenv("S3_SECRET_KEY", "any"),
    config=Config(s3={"addressing_style": "path"}),  # SeaweedFS expects path-style URLs
)
sqs = boto3.client(
    "sqs",
    endpoint_url=SQS_ENDPOINT,
    region_name=REGION,
    aws_access_key_id="test",
    aws_secret_access_key="test",
)
queue_url = sqs.get_queue_url(QueueName=QUEUE_NAME)["QueueUrl"]


def load_state() -> set:
    """Identifiers (key|etag) of files that were already announced."""
    try:
        with open(STATE_FILE, encoding="utf-8") as f:
            return set(json.load(f))
    except FileNotFoundError:
        return set()


def save_state(sent: set) -> None:
    with open(STATE_FILE, "w", encoding="utf-8") as f:
        json.dump(sorted(sent), f)


def build_event(obj: dict) -> dict:
    """S3-style event. Real S3 URL-encodes the key, so consumers must decode it."""
    return {
        "Records": [
            {
                "eventVersion": "2.1",
                "eventSource": "aws:s3",
                "awsRegion": REGION,
                "eventTime": datetime.now(timezone.utc).isoformat(),
                "eventName": "ObjectCreated:Put",
                "s3": {
                    "s3SchemaVersion": "1.0",
                    "bucket": {"name": S3_BUCKET, "arn": f"arn:aws:s3:::{S3_BUCKET}"},
                    "object": {
                        "key": quote_plus(obj["Key"], safe="/"),
                        "size": obj["Size"],
                        "eTag": obj["ETag"].strip('"'),
                    },
                },
            }
        ]
    }


def scan_once(sent: set) -> int:
    """Announce every new Parquet file. Returns how many events were published."""
    published = 0
    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=S3_BUCKET, Prefix=S3_PREFIX):
        for obj in page.get("Contents", []):
            if not obj["Key"].endswith(".parquet"):
                continue
            file_id = f"{obj['Key']}|{obj['ETag'].strip(chr(34))}"
            if file_id in sent:
                continue
            sqs.send_message(QueueUrl=queue_url, MessageBody=json.dumps(build_event(obj)))
            sent.add(file_id)  # mark only after SQS accepted the message
            published += 1
            print(f"  event sent: {obj['Key']} ({obj['Size']} bytes)")
    save_state(sent)
    return published


def main() -> None:
    once = "--once" in sys.argv
    sent = load_state()
    print(f"Watching s3://{S3_BUCKET}/{S3_PREFIX} via {S3_ENDPOINT} -> queue {QUEUE_NAME}")
    while True:
        count = scan_once(sent)
        waiting = sqs.get_queue_attributes(
            QueueUrl=queue_url, AttributeNames=["ApproximateNumberOfMessages"]
        )["Attributes"]["ApproximateNumberOfMessages"]
        print(f"Pass finished: {count} new event(s). Messages waiting in the queue: {waiting}")
        if once:
            break
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    main()
