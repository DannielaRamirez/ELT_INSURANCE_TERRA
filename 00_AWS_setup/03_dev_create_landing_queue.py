"""03_dev_create_landing_queue.py  (dev = local simulation of AWS)
Location: 00_AWS_setup

Create the landing-events queue and its dead-letter queue (DLQ) in LocalStack.
Production pair (future): 01_pro_create_stage_bucket.yml, the same queues in real AWS.

Safe to re-run: create_queue returns the existing queue when the attributes match.
The same code works against real AWS if you remove ENDPOINT and the fake keys.
"""
import json
import os

import boto3

ENDPOINT = os.getenv("AWS_ENDPOINT_URL", "http://localhost:4566")
REGION = os.getenv("AWS_REGION", "us-east-1")

MAIN_QUEUE = "dev-landing-events"
DLQ = "dev-landing-events-dlq"
MAX_RECEIVE_COUNT = 3  # failed processing attempts before a message goes to the DLQ

sqs = boto3.client(
    "sqs",
    endpoint_url=ENDPOINT,
    region_name=REGION,
    aws_access_key_id="test",       # LocalStack accepts any credentials
    aws_secret_access_key="test",
)

# 1. DLQ first, because the main queue needs its ARN. Keep failed messages 14 days.
dlq_url = sqs.create_queue(
    QueueName=DLQ,
    Attributes={"MessageRetentionPeriod": str(14 * 24 * 3600)},
)["QueueUrl"]
dlq_arn = sqs.get_queue_attributes(
    QueueUrl=dlq_url, AttributeNames=["QueueArn"]
)["Attributes"]["QueueArn"]

# 2. Main queue with a redrive policy that points to the DLQ.
main_url = sqs.create_queue(
    QueueName=MAIN_QUEUE,
    Attributes={
        "VisibilityTimeout": "30",  # seconds a consumer has to process a message
        "RedrivePolicy": json.dumps(
            {"deadLetterTargetArn": dlq_arn, "maxReceiveCount": str(MAX_RECEIVE_COUNT)}
        ),
    },
)["QueueUrl"]

print("Main queue:", main_url)
print("DLQ       :", dlq_url)
print(f"Redrive   : after {MAX_RECEIVE_COUNT} failed receives -> {DLQ}")
