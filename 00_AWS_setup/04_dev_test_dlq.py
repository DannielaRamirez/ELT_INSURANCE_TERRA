"""04_dev_test_dlq.py  (dev = local simulation of AWS)
Location: 00_AWS_setup

Prove that the DLQ works: a message that is never deleted ends up in the DLQ.
Run it after 03_dev_create_landing_queue.py.

1. Send one message to the main queue.
2. Receive it several times WITHOUT deleting it (simulates a consumer that fails).
3. Check that the message arrives in the DLQ after maxReceiveCount failed receives.
"""
import os
import time

import boto3

ENDPOINT = os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.getenv("AWS_REGION", "us-east-1")

sqs = boto3.client(
    "sqs",
    endpoint_url=ENDPOINT,
    region_name=REGION,
    aws_access_key_id="test",
    aws_secret_access_key="test",
)

main_url = sqs.get_queue_url(QueueName="dev-landing-events")["QueueUrl"]
dlq_url = sqs.get_queue_url(QueueName="dev-landing-events-dlq")["QueueUrl"]

# S3-style event body, the same structure real S3 notifications use.
body = (
    '{"Records":[{"eventSource":"aws:s3","eventName":"ObjectCreated:Put",'
    '"s3":{"bucket":{"name":"insurance-lake"},'
    '"object":{"key":"raw/policies/test.parquet"}}}]}'
)
sqs.send_message(QueueUrl=main_url, MessageBody=body)
print("Message sent. Simulating a consumer that always fails...")

for attempt in range(1, 6):
    # VisibilityTimeout=1 makes the message visible again quickly (lab speed-up).
    resp = sqs.receive_message(
        QueueUrl=main_url, MaxNumberOfMessages=1, VisibilityTimeout=1, WaitTimeSeconds=2
    )
    got = "received (not deleted)" if resp.get("Messages") else "nothing to receive"
    print(f"  attempt {attempt}: {got}")
    time.sleep(2)

for _ in range(10):  # wait up to ~20 seconds for the move to the DLQ
    resp = sqs.receive_message(QueueUrl=dlq_url, MaxNumberOfMessages=1, WaitTimeSeconds=2)
    if resp.get("Messages"):
        print("OK: the message is in the DLQ ->", resp["Messages"][0]["Body"][:80], "...")
        break
else:
    print("The message is not in the DLQ yet. Check maxReceiveCount and retry.")
