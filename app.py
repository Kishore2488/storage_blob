import json
import os
import time
import uuid
from functools import wraps

import boto3
from botocore.exceptions import ClientError
from dotenv import load_dotenv
from flask import Flask, jsonify, request, send_from_directory
from flask_cors import CORS
from werkzeug.utils import secure_filename

load_dotenv()

app = Flask(__name__, static_folder="static")
CORS(app)

BUCKET = os.environ.get("S3_BUCKET_NAME", "").strip()
REGION = os.environ.get("AWS_REGION", "ap-south-1").strip()
API_KEY = os.environ.get("VAULT_API_KEY", "").strip()
INDEX_KEY = "vault_index.json"


def create_s3_client():
    if not BUCKET:
        return None

    return boto3.client(
        "s3",
        region_name=REGION,
        aws_access_key_id=os.environ.get("AWS_ACCESS_KEY_ID") or None,
        aws_secret_access_key=os.environ.get("AWS_SECRET_ACCESS_KEY") or None,
    )


s3 = create_s3_client()


def require_auth(f):
    @wraps(f)
    def decorated(*args, **kwargs):
        if API_KEY and request.headers.get("X-Vault-Key") != API_KEY:
            return jsonify({"error": "Unauthorized"}), 401
        return f(*args, **kwargs)

    return decorated


def require_s3():
    if s3 is None:
        return jsonify({
            "error": "S3 is not configured",
            "details": "Set S3_BUCKET_NAME and AWS credentials in .env",
        }), 503
    return None


def load_index():
    try:
        obj = s3.get_object(Bucket=BUCKET, Key=INDEX_KEY)
        data = json.loads(obj["Body"].read().decode("utf-8"))
        data.setdefault("folders", [])
        data.setdefault("files", [])
        return data
    except ClientError as exc:
        code = exc.response.get("Error", {}).get("Code")
        if code in ("NoSuchKey", "404", "NotFound"):
            return {"folders": [], "files": []}
        raise


def save_index(data):
    s3.put_object(
        Bucket=BUCKET,
        Key=INDEX_KEY,
        Body=json.dumps(data, indent=2).encode("utf-8"),
        ContentType="application/json",
    )


@app.route("/")
def serve_frontend():
    return send_from_directory(app.static_folder, "index.html")


@app.route("/api/health", methods=["GET"])
def health():
    if s3 is None:
        return jsonify({"status": "not_configured", "bucket": None}), 503
    return jsonify({"status": "ok", "bucket": BUCKET})


@app.route("/api/vault", methods=["GET"])
@require_auth
def get_vault():
    unavailable = require_s3()
    if unavailable:
        return unavailable
    return jsonify(load_index())


@app.route("/api/folders", methods=["POST"])
@require_auth
def create_folder():
    unavailable = require_s3()
    if unavailable:
        return unavailable

    name = (request.get_json(silent=True) or {}).get("name", "").strip()
    if not name:
        return jsonify({"error": "Folder name required"}), 400

    data = load_index()
    if name not in data["folders"]:
        data["folders"].append(name)
        save_index(data)
    return jsonify({"folders": data["folders"]})


@app.route("/api/folders/<path:name>", methods=["DELETE"])
@require_auth
def delete_folder(name):
    unavailable = require_s3()
    if unavailable:
        return unavailable

    data = load_index()
    data["folders"] = [folder for folder in data["folders"] if folder != name]
    for item in data["files"]:
        if item.get("folder") == name:
            item["folder"] = ""
    save_index(data)
    return jsonify({"ok": True})


@app.route("/api/files", methods=["POST"])
@require_auth
def upload_file():
    unavailable = require_s3()
    if unavailable:
        return unavailable

    if "file" not in request.files:
        return jsonify({"error": "No file provided"}), 400

    uploaded = request.files["file"]
    safe_name = secure_filename(uploaded.filename or "unnamed_file")
    file_id = str(uuid.uuid4())
    s3_key = f"files/{file_id}/{safe_name}"
    content = uploaded.read()
    content_type = request.form.get("type") or uploaded.mimetype or "application/octet-stream"

    try:
        s3.put_object(
            Bucket=BUCKET,
            Key=s3_key,
            Body=content,
            ContentType=content_type,
        )
    except ClientError as exc:
        return jsonify({"error": "Could not upload file to S3", "details": str(exc)}), 502

    try:
        tags = json.loads(request.form.get("tags", "[]"))
    except json.JSONDecodeError:
        tags = []

    record = {
        "id": file_id,
        "name": safe_name,
        "size": len(content),
        "type": content_type,
        "timestamp": int(time.time() * 1000),
        "folder": request.form.get("folder", "").strip(),
        "tags": tags,
        "starred": request.form.get("starred") == "true",
        "trashed": False,
        "encrypted": request.form.get("encrypted") == "true",
        "salt": json.loads(request.form.get("salt", "null")) if request.form.get("salt") else None,
        "iv": json.loads(request.form.get("iv", "null")) if request.form.get("iv") else None,
        "s3_key": s3_key,
    }

    data = load_index()
    data["files"].append(record)
    save_index(data)
    return jsonify(record), 201


@app.route("/api/files/<file_id>/download", methods=["GET"])
@require_auth
def download_url(file_id):
    unavailable = require_s3()
    if unavailable:
        return unavailable

    data = load_index()
    record = next((item for item in data["files"] if item["id"] == file_id), None)
    if not record:
        return jsonify({"error": "Not found"}), 404

    url = s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": BUCKET, "Key": record["s3_key"]},
        ExpiresIn=300,
    )
    return jsonify({"url": url})


@app.route("/api/files/<file_id>", methods=["PATCH"])
@require_auth
def update_file(file_id):
    unavailable = require_s3()
    if unavailable:
        return unavailable

    updates = request.get_json(silent=True) or {}
    allowed = {"name", "folder", "tags", "starred", "trashed"}
    data = load_index()
    record = next((item for item in data["files"] if item["id"] == file_id), None)
    if not record:
        return jsonify({"error": "Not found"}), 404

    for key, value in updates.items():
        if key in allowed:
            record[key] = value

    save_index(data)
    return jsonify(record)


@app.route("/api/files/<file_id>", methods=["DELETE"])
@require_auth
def delete_file(file_id):
    unavailable = require_s3()
    if unavailable:
        return unavailable

    data = load_index()
    record = next((item for item in data["files"] if item["id"] == file_id), None)
    if not record:
        return jsonify({"error": "Not found"}), 404

    s3.delete_object(Bucket=BUCKET, Key=record["s3_key"])
    data["files"] = [item for item in data["files"] if item["id"] != file_id]
    save_index(data)
    return jsonify({"ok": True})


@app.errorhandler(ClientError)
def handle_s3_error(error):
    code = error.response.get("Error", {}).get("Code", "S3Error")
    message = error.response.get("Error", {}).get("Message", str(error))
    return jsonify({"error": "AWS S3 request failed", "code": code, "details": message}), 502


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=5000, debug=True)
