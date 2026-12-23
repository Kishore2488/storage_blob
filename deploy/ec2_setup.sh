#!/usr/bin/env bash
# Idempotent EC2 deployment/provisioning script for File Vault Pro.
# Installs the app, Nginx reverse proxy, and verifies authenticated S3 access.
set -Eeuo pipefail

APP_DIR="${APP_DIR:-$HOME/storage_blob}"
VENV_DIR="$APP_DIR/venv"
SERVICE_NAME="file-vault-pro"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
APP_PORT="${APP_PORT:-5000}"
HEALTH_URL="http://127.0.0.1:${APP_PORT}/api/health"
VAULT_URL="http://127.0.0.1:${APP_PORT}/api/vault"
DEPLOY_USER="$(id -un)"
DEPLOY_GROUP="$(id -gn)"

log() { printf '[deploy] %s\n' "$*"; }
fail() { printf '[deploy][ERROR] %s\n' "$*" >&2; exit 1; }
trap 'rc=$?; echo "[deploy][ERROR] Failed at line $LINENO (exit $rc)." >&2; if command -v systemctl >/dev/null 2>&1; then sudo journalctl -u "$SERVICE_NAME" -n 60 --no-pager 2>/dev/null || true; fi; exit "$rc"' ERR

[[ -d "$APP_DIR" ]] || fail "Application directory not found: $APP_DIR"
[[ -f "$APP_DIR/app.py" ]] || fail "app.py is missing from $APP_DIR"
[[ -f "$APP_DIR/requirements.txt" ]] || fail "requirements.txt is missing"
[[ -f "$APP_DIR/static/index.html" ]] || fail "static/index.html is missing"
[[ -f "$APP_DIR/deploy/nginx-file-vault.conf" ]] || fail "Nginx configuration is missing"

if [[ ! -f "$APP_DIR/.env" ]]; then
  fail ".env is missing. Configure GitHub secrets S3_BUCKET_NAME and VAULT_API_KEY, then rerun deployment."
fi
chmod 600 "$APP_DIR/.env"

for key in AWS_REGION S3_BUCKET_NAME VAULT_API_KEY; do
  grep -Eq "^[[:space:]]*${key}=" "$APP_DIR/.env" || fail "Required setting $key is missing from .env"
done
grep -Eq '^[[:space:]]*S3_BUCKET_NAME=[[:space:]]*[^[:space:]]' "$APP_DIR/.env" || fail "S3_BUCKET_NAME is empty in .env"
grep -Eq '^[[:space:]]*VAULT_API_KEY=[[:space:]]*[^[:space:]]' "$APP_DIR/.env" || fail "VAULT_API_KEY is empty in .env"

# Install OS prerequisites. Amazon Linux 2023 uses curl-minimal; do not replace it.
if command -v apt-get >/dev/null 2>&1; then
  sudo apt-get update
  sudo apt-get install -y python3 python3-venv python3-pip nginx curl
elif command -v dnf >/dev/null 2>&1; then
  sudo dnf install -y python3 python3-pip nginx
elif command -v yum >/dev/null 2>&1; then
  sudo yum install -y python3 python3-pip nginx
else
  fail "Unsupported Linux distribution; expected apt-get, dnf, or yum."
fi
command -v curl >/dev/null 2>&1 || fail "curl is unavailable"

if [[ ! -x "$VENV_DIR/bin/python" ]]; then
  log "Creating Python virtual environment."
  rm -rf "$VENV_DIR"
  python3 -m venv "$VENV_DIR"
fi

log "Installing/updating Python dependencies."
"$VENV_DIR/bin/python" -m pip install --upgrade pip
"$VENV_DIR/bin/pip" install --no-cache-dir -r "$APP_DIR/requirements.txt" gunicorn

log "Configuring systemd application service."
sudo tee "$SERVICE_FILE" >/dev/null <<UNIT
[Unit]
Description=File Vault Pro Flask API
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=$DEPLOY_USER
Group=$DEPLOY_GROUP
WorkingDirectory=$APP_DIR
EnvironmentFile=$APP_DIR/.env
Environment=PYTHONUNBUFFERED=1
ExecStart=$VENV_DIR/bin/gunicorn --bind 127.0.0.1:$APP_PORT --workers 2 --threads 4 --timeout 120 app:app
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable "$SERVICE_NAME"
sudo systemctl restart "$SERVICE_NAME"

log "Waiting for application health check."
healthy=0
for attempt in $(seq 1 30); do
  if curl --fail --silent "$HEALTH_URL" >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 2
done
if [[ "$healthy" -ne 1 ]]; then
  sudo systemctl --no-pager --full status "$SERVICE_NAME" || true
  sudo journalctl -u "$SERVICE_NAME" -n 80 --no-pager || true
  fail "Application health check failed at $HEALTH_URL."
fi

log "Configuring Nginx reverse proxy."
if [[ -d /etc/nginx/conf.d ]]; then
  sudo install -m 0644 "$APP_DIR/deploy/nginx-file-vault.conf" /etc/nginx/conf.d/file-vault.conf
elif [[ -d /etc/nginx/sites-available && -d /etc/nginx/sites-enabled ]]; then
  sudo install -m 0644 "$APP_DIR/deploy/nginx-file-vault.conf" /etc/nginx/sites-available/file-vault
  sudo ln -sfn /etc/nginx/sites-available/file-vault /etc/nginx/sites-enabled/file-vault
else
  fail "Unsupported Nginx configuration layout."
fi
sudo nginx -t
sudo systemctl enable nginx
sudo systemctl restart nginx

log "Checking Nginx reverse-proxy health endpoint."
curl --fail --silent --show-error http://127.0.0.1/api/health

log "Checking authenticated S3 vault access."
"$VENV_DIR/bin/python" - "$APP_DIR/.env" "$VAULT_URL" <<'PY'
import sys
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen
from dotenv import dotenv_values

env = dotenv_values(sys.argv[1])
key = env.get("VAULT_API_KEY")
if not key:
    raise SystemExit("[deploy][ERROR] VAULT_API_KEY is missing or empty.")
request = Request(sys.argv[2], headers={"X-Vault-Key": key})
try:
    with urlopen(request, timeout=20) as response:
        body = response.read().decode("utf-8", errors="replace")
        print(f"[deploy] Authenticated vault check: HTTP {response.status}")
        print(body)
except HTTPError as exc:
    body = exc.read().decode("utf-8", errors="replace")
    print(f"[deploy][ERROR] Authenticated vault check returned HTTP {exc.code}: {body}", file=sys.stderr)
    if exc.code in (401, 403, 502):
        print("[deploy][ERROR] Check VAULT_API_KEY and the EC2 IAM role S3 permissions, including s3:ListBucket.", file=sys.stderr)
    raise SystemExit(1)
except URLError as exc:
    raise SystemExit(f"[deploy][ERROR] Could not reach the vault API: {exc}")
PY

log "Deployment and automated checks successful."
sudo systemctl is-active "$SERVICE_NAME"
sudo systemctl is-active nginx
