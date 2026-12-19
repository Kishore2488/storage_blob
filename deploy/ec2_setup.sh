#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="$HOME/storage_blob"
VENV_DIR="$APP_DIR/venv"
SERVICE_NAME="file-vault-pro"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

if [[ ! -f "$APP_DIR/.env" ]]; then
  echo "Missing $APP_DIR/.env. Create it with AWS and vault configuration before deployment."
  exit 1
fi

if command -v apt-get >/dev/null 2>&1; then
  sudo apt-get update
  sudo apt-get install -y python3 python3-venv python3-pip
elif command -v dnf >/dev/null 2>&1; then
  sudo dnf install -y python3 python3-pip
elif command -v yum >/dev/null 2>&1; then
  sudo yum install -y python3 python3-pip
else
  echo "Unsupported Linux distribution: expected apt-get, dnf, or yum."
  exit 1
fi

python3 -m venv "$VENV_DIR"
"$VENV_DIR/bin/pip" install --upgrade pip
"$VENV_DIR/bin/pip" install -r "$APP_DIR/requirements.txt" gunicorn

sudo tee "$SERVICE_FILE" >/dev/null <<EOF
[Unit]
Description=File Vault Pro Flask API
After=network.target

[Service]
User=$USER
Group=$USER
WorkingDirectory=$APP_DIR
EnvironmentFile=$APP_DIR/.env
ExecStart=$VENV_DIR/bin/gunicorn --bind 0.0.0.0:5000 --workers 2 --threads 4 --timeout 120 app:app
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable "$SERVICE_NAME"
sudo systemctl restart "$SERVICE_NAME"
sudo systemctl --no-pager --full status "$SERVICE_NAME"
