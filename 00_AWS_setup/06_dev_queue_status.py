"""06_dev_queue_status.py  (dev = local simulation of AWS)
Location: 00_AWS_setup

A minimal "console" for the local queues: shows how many messages are waiting,
in flight and in the DLQ, and optionally the content of the DLQ messages.

Usage:
    python 06_dev_queue_status.py              # counts for the main queue and the DLQ
    python 06_dev_queue_status.py --peek-dlq   # also print the messages in the DLQ

Peeking is only done on the DLQ on purpose. Every receive on the MAIN queue counts as
a delivery attempt, so peeking there would push messages to the DLQ after
maxReceiveCount attempts. The DLQ has no redrive policy, so reading it is safe.
"""
import json
import os
import sys

import boto3

ENDPOINT = os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566")

sqs = boto3.client(
    "sqs",
    endpoint_url=ENDPOINT,
    region_name=os.getenv("AWS_REGION", "us-east-1"),
    aws_access_key_id="test",
    aws_secret_access_key="test",
)


def counts(name: str) -> str:
    url = sqs.get_queue_url(QueueName=name)["QueueUrl"]
    a = sqs.get_queue_attributes(QueueUrl=url, AttributeNames=["All"])["Attributes"]
    return (
        f"{name:<26} waiting={a['ApproximateNumberOfMessages']:>4}  "
        f"in-flight={a['ApproximateNumberOfMessagesNotVisible']:>4}"
    )


print(counts("dev-landing-events"))
print(counts("dev-landing-events-dlq"))

if "--peek-dlq" in sys.argv:
    dlq_url = sqs.get_queue_url(QueueName="dev-landing-events-dlq")["QueueUrl"]
    resp = sqs.receive_message(
        QueueUrl=dlq_url, MaxNumberOfMessages=10, VisibilityTimeout=0, WaitTimeSeconds=1
    )
    messages = resp.get("Messages", [])
    print(f"\nDLQ messages shown: {len(messages)}")
    for m in messages:
        try:
            keys = [r["s3"]["object"]["key"] for r in json.loads(m["Body"])["Records"]]
        except (KeyError, ValueError):
            keys = [m["Body"][:80]]
        print("  -", ", ".join(keys))
