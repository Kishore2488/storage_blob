#!/usr/bin/env bash
# Idempotent EC2 deployment/provisioning script for File Vault Pro.
# It repairs common deployment prerequisites, but deliberately fails on invalid
# secrets, missing IAM permissions, or application errors rather than hiding them.
set -Eeuo pipefail

APP_DIR="${APP_DIR:-$HOME/storage_blob}"
VENV_DIR="$APP_DIR/venv"
SERVICE_NAME="file-vault-pro"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
APP_PORT="${APP_PORT:-5000}"
HEALTH_URL="http://127.0.0.1:${APP_PORT}/api/health"
DEPLOY_USER="$(id -un)"
DEPLOY_GROUP="$(id -gn)"

log() { printf '[deploy] %s\n' "$*"; }
fail() { printf '[deploy][ERROR] %s\n' "$*" >&2; exit 1; }
trap 'rc=$?; echo "[deploy][ERROR] Failed at line $LINENO (exit $rc)." >&2; if command -v systemctl >/dev/null 2>&1; then sudo journalctl -u "$SERVICE_NAME" -n 60 --no-pager 2>/dev/null || true; fi; exit "$rc"' ERR

[[ -d "$APP_DIR" ]] || fail "Application directory not found: $APP_DIR"
[[ -f "$APP_DIR/app.py" ]] || fail "app.py is missing from $APP_DIR"
[[ -f "$APP_DIR/requirements.txt" ]] || fail "requirements.txt is missing"
[[ -f "$APP_DIR/static/index.html" ]] || fail "static/index.html is missing"

# Repair/create .env only when absent. GitHub Actions provisions it from secrets
# before invoking this script. Never generate fake credentials.
if [[ ! -f "$APP_DIR/.env" ]]; then
  fail ".env is missing. Configure GitHub secrets S3_BUCKET_NAME and VAULT_API_KEY, then rerun deployment."
fi
chmod 600 "$APP_DIR/.env"

# Validate required keys without sourcing the file (prevents executing shell content).
for key in AWS_REGION S3_BUCKET_NAME VAULT_API_KEY; do
  if ! grep -Eq "^[[:space:]]*${key}=" "$APP_DIR/.env"; then
    fail "Required setting $key is missing from .env"
  fi
done
grep -Eq '^[[:space:]]*S3_BUCKET_NAME=[[:space:]]*[^[:space:]]' "$APP_DIR/.env" ||
  fail "S3_BUCKET_NAME is empty in .env"
grep -Eq '^[[:space:]]*VAULT_API_KEY=[[:space:]]*[^[:space:]]' "$APP_DIR/.env" ||
  fail "VAULT_API_KEY is empty in .env"

# Install OS prerequisites when absent.
if command -v apt-get >/dev/null 2>&1; then
  if ! command -v python3 >/dev/null 2>&1 || ! python3 -m venv --help >/dev/null 2>&1; then
    log "Installing Python runtime packages with apt."
    sudo apt-get update
    sudo apt-get install -y python3 python3-venv python3-pip curl
  fi
  command -v curl >/dev/null 2>&1 || fail "curl is unavailable after package installation"
elif command -v dnf >/dev/null 2>&1; then
  # Amazon Linux 2023 ships curl-minimal by default. Do not install the
  # mutually-conflicting full curl package; use the existing curl binary.
  sudo dnf install -y python3 python3-pip
  command -v curl >/dev/null 2>&1 || fail "curl is unavailable after package installation"
elif command -v yum >/dev/null 2>&1; then
  sudo yum install -y python3 python3-pip
  command -v curl >/dev/null 2>&1 || fail "curl is unavailable after package installation"
else
  fail "Unsupported Linux distribution; expected apt-get, dnf, or yum."
fi

# Recreate a broken virtualenv; otherwise reuse it.
if [[ ! -x "$VENV_DIR/bin/python" ]]; then
  log "Creating Python virtual environment."
  rm -rf "$VENV_DIR"
  python3 -m venv "$VENV_DIR"
fi

log "Installing/updating Python dependencies."
"$VENV_DIR/bin/python" -m pip install --upgrade pip
"$VENV_DIR/bin/pip" install --no-cache-dir -r "$APP_DIR/requirements.txt" gunicorn

# Write/update systemd unit idempotently.
log "Configuring systemd service."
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

# Wait for service startup and verify actual HTTP health endpoint.
log "Waiting for application health check."
healthy=0
for attempt in $(seq 1 30); do
  if curl --fail --silent --show-error "$HEALTH_URL" >/dev/null 2>&1; then
    healthy=1
    break
  fi
  sleep 2
done

if [[ "$healthy" -ne 1 ]]; then
  sudo systemctl --no-pager --full status "$SERVICE_NAME" || true
  sudo journalctl -u "$SERVICE_NAME" -n 80 --no-pager || true
  fail "Health check failed at $HEALTH_URL. See service logs above."
fi

log "Deployment successful."
curl --fail --silent "$HEALTH_URL"
echo
sudo systemctl is-active "$SERVICE_NAME"
