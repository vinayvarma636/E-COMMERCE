import json, random, time, uuid, datetime
import boto3

QUEUE_NAME = "retailpulse-events-queue"
TOTAL_EVENTS = 600
sqs = boto3.client("sqs", region_name="us-east-1")
queue_url = sqs.get_queue_url(QueueName=QUEUE_NAME)["QueueUrl"]
types = ["view", "view", "view", "add_to_cart", "purchase"]

sent = 0
while sent < TOTAL_EVENTS:
    entries = []
    for i in range(10):
        event = {
            "event_id": str(uuid.uuid4()),
            "user_id": random.randint(1, 5000),
            "event_type": random.choice(types),
            "product_id": random.randint(1, 200),
            "event_time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        }
        if random.random() < 0.02:
            del event["user_id"]  # deliberately broken event
        entries.append({"Id": str(i), "MessageBody": json.dumps(event)})
    sqs.send_message_batch(QueueUrl=queue_url, Entries=entries)
    sent += 10
    print(f"sent {sent} events")
    time.sleep(1)
print("done")