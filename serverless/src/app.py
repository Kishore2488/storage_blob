import json
import os
import time
import uuid

import boto3

REGION = os.environ.get("AWS_REGION", "ap-south-1")
BUCKET = os.environ["FILES_BUCKET"]
TABLE = boto3.resource("dynamodb", region_name=REGION).Table(os.environ["FILES_TABLE"])
S3 = boto3.client("s3", region_name=REGION)
URL_TTL = int(os.environ.get("PRESIGNED_URL_TTL", "300"))


def response(status, body):
    return {"statusCode": status, "headers": {"content-type": "application/json", "access-control-allow-origin": "*"}, "body": json.dumps(body, default=str)}


def body_of(event):
    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        import base64
        raw = base64.b64decode(raw).decode()
    try:
        return json.loads(raw)
    except (TypeError, ValueError):
        return {}


def user_id(event):
    return event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {}).get("sub")


def key(event):
    return (event.get("rawPath") or event.get("path") or "/").rstrip("/") or "/"


def handler(event, context):
    method = event.get("requestContext", {}).get("http", {}).get("method", event.get("httpMethod", "GET"))
    path = key(event)
    uid = user_id(event)
    if path == "/health" and method == "GET":
        return response(200, {"status": "ok"})
    if not uid:
        return response(401, {"error": "Unauthorized"})
    params = event.get("pathParameters") or {}
    data = body_of(event)

    if path == "/vault" and method == "GET":
        result = TABLE.query(KeyConditionExpression=boto3.dynamodb.conditions.Key("user_id").eq(uid))
        items = result.get("Items", [])
        folders = [x["name"] for x in items if x.get("record_type") == "folder"]
        files = [x for x in items if x.get("record_type") != "folder"]
        return response(200, {"folders": sorted(folders), "files": files})

    if path == "/folders" and method == "POST":
        name = str(data.get("name", "")).strip()
        if not name:
            return response(400, {"error": "Folder name required"})
        TABLE.put_item(Item={"user_id": uid, "file_id": "folder#" + name, "record_type": "folder", "name": name})
        return response(200, {"ok": True, "folder": name})

    if path.startswith("/folders/") and method == "DELETE":
        folder = path.split("/folders/", 1)[1]
        result = TABLE.query(KeyConditionExpression=boto3.dynamodb.conditions.Key("user_id").eq(uid))
        for item in result.get("Items", []):
            if item.get("record_type") == "folder" and item.get("name") == folder:
                TABLE.delete_item(Key={"user_id": uid, "file_id": item["file_id"]})
            elif item.get("record_type") != "folder" and item.get("folder") == folder:
                item["folder"] = ""
                TABLE.put_item(Item=item)
        return response(200, {"ok": True})
    if path == "/files/upload-url" and method == "POST":
        name = os.path.basename(str(data.get("name", "unnamed_file"))).strip()
        if not name:
            return response(400, {"error": "File name required"})
        file_id = str(uuid.uuid4())
        s3_key = f"users/{uid}/files/{file_id}/{name}"
        content_type = data.get("type") or "application/octet-stream"
        now = int(time.time() * 1000)
        item = {"user_id": uid, "file_id": file_id, "name": name, "s3_key": s3_key, "size": int(data.get("size", 0)), "type": content_type, "timestamp": now, "folder": data.get("folder", ""), "tags": data.get("tags", []), "starred": bool(data.get("starred", False)), "trashed": False, "encrypted": bool(data.get("encrypted", False)), "status": "pending", "record_type": "file"}
        TABLE.put_item(Item=item)
        url = S3.generate_presigned_url("put_object", Params={"Bucket": BUCKET, "Key": s3_key, "ContentType": content_type}, ExpiresIn=URL_TTL)
        return response(201, {"file": item, "upload_url": url, "expires_in": URL_TTL})

    if path == "/files/complete" and method == "POST":
        file_id = str(data.get("id", ""))
        if not file_id:
            return response(400, {"error": "File id required"})
        result = TABLE.get_item(Key={"user_id": uid, "file_id": file_id})
        item = result.get("Item")
        if not item:
            return response(404, {"error": "Not found"})
        item["status"] = "ready"
        TABLE.put_item(Item=item)
        return response(200, item)

    if path.startswith("/files/"):
        file_id = params.get("file_id") or path.split("/")[2]
        result = TABLE.get_item(Key={"user_id": uid, "file_id": file_id})
        item = result.get("Item")
        if not item:
            return response(404, {"error": "Not found"})
        if path.endswith("/download") and method == "GET":
            url = S3.generate_presigned_url("get_object", Params={"Bucket": BUCKET, "Key": item["s3_key"]}, ExpiresIn=URL_TTL)
            return response(200, {"url": url})
        if method == "PATCH":
            allowed = {"name", "folder", "tags", "starred", "trashed"}
            for field in allowed:
                if field in data:
                    item[field] = data[field]
            TABLE.put_item(Item=item)
            return response(200, item)
        if method == "DELETE":
            S3.delete_object(Bucket=BUCKET, Key=item["s3_key"])
            TABLE.delete_item(Key={"user_id": uid, "file_id": file_id})
            return response(200, {"ok": True})
    return response(404, {"error": "Route not found"})
