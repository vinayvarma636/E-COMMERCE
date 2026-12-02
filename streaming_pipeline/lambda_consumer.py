import json, os, uuid, datetime
import boto3

s3 = boto3.client("s3")
BUCKET = os.environ["BUCKET"]
VALID_TYPES = {"view", "add_to_cart", "purchase"}
REQUIRED = ("event_id", "user_id", "event_type", "product_id", "event_time")


def handler(event, context):
    good, bad = [], []
    for rec in event["Records"]:
        body = rec["body"]
        try:
            item = json.loads(body)
            if not all(k in item for k in REQUIRED) or item["event_type"] not in VALID_TYPES:
                raise ValueError("invalid event")
            item["processed_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
            good.append(json.dumps(item))
        except Exception:
            bad.append(body)

    now = datetime.datetime.now(datetime.timezone.utc)
    name = uuid.uuid4().hex
    if good:
        key = f"stream/orders/year={now:%Y}/month={now:%m}/day={now:%d}/hour={now:%H}/batch-{name}.json"
        s3.put_object(Bucket=BUCKET, Key=key, Body=("\n".join(good) + "\n").encode("utf-8"))
    if bad:
        key = f"stream/errors/{now:%Y/%m/%d}/batch-{name}.json"
        s3.put_object(Bucket=BUCKET, Key=key, Body=("\n".join(bad) + "\n").encode("utf-8"))

    return {"good": len(good), "bad": len(bad)}