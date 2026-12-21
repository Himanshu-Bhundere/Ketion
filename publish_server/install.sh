#!/usr/bin/env bash
set -euo pipefail

DOMAIN="${DOMAIN:-ketion-pages.duckdns.org}"
DATA_DIR="${DATA_DIR:-/data/ketion-media}"
APP_DIR="/opt/ketion-publish"
ENV_FILE="/etc/ketion-publish.env"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> Installing Node.js 22 LTS and Caddy..."
sudo apt-get update -y
sudo apt-get install -y curl gnupg ca-certificates debian-keyring debian-archive-keyring apt-transport-https

if ! command -v node >/dev/null 2>&1 || [ "$(node -v | cut -d. -f1 | tr -d v)" -lt 22 ]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
  sudo apt-get install -y nodejs
fi

if ! command -v caddy >/dev/null 2>&1; then
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | sudo gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | sudo tee /etc/apt/sources.list.d/caddy-stable.list >/dev/null
  sudo apt-get update -y
  sudo apt-get install -y caddy
fi

echo "==> Copying server files to ${APP_DIR}..."
sudo mkdir -p "$APP_DIR" "$DATA_DIR"
sudo cp "$SCRIPT_DIR/server.mjs" "$SCRIPT_DIR/viewer.mjs" "$APP_DIR/"
sudo chown -R ubuntu:ubuntu "$APP_DIR" "$DATA_DIR"

if [ ! -f "$ENV_FILE" ]; then
  API_KEY="$(openssl rand -base64 32 | tr -d '\n/+=')"
  sudo tee "$ENV_FILE" >/dev/null <<EOF
PORT=8787
HOST=127.0.0.1
DATA_DIR=${DATA_DIR}
MEDIA_LIMIT_GB=90
PUBLIC_BASE_URL=https://${DOMAIN}
PUBLISH_API_KEY=${API_KEY}
# Optional: set this ONLY if you want Google Drive streaming proxy for >1GB / 85% full fallback files
GOOGLE_DRIVE_API_KEY=
EOF
  sudo chmod 600 "$ENV_FILE"
  sudo chown ubuntu:ubuntu "$ENV_FILE"
  echo "==> Generated new PUBLISH_API_KEY in ${ENV_FILE}"
else
  echo "==> Keeping existing ${ENV_FILE}"
fi

echo "==> Configuring systemd service..."
sudo tee /etc/systemd/system/ketion-publish.service >/dev/null <<EOF
[Unit]
Description=Ketion Publish Server
After=network-online.target local-fs.target
RequiresMountsFor=${DATA_DIR}

[Service]
Type=simple
User=ubuntu
Group=ubuntu
WorkingDirectory=${APP_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=/usr/bin/node --no-warnings ${APP_DIR}/server.mjs
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=${DATA_DIR}

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now ketion-publish.service

echo "==> Configuring Caddy for https://${DOMAIN}..."
sudo sed "s/ketion-pages.duckdns.org/${DOMAIN}/g" "$SCRIPT_DIR/Caddyfile" | sudo tee /etc/caddy/Caddyfile >/dev/null
sudo caddy validate --config /etc/caddy/Caddyfile
sudo systemctl enable --now caddy
sudo systemctl reload caddy

echo ""
echo "=============================================="
echo " Ketion Publish Server is LIVE!"
echo " URL:     https://${DOMAIN}"
echo " Health:  https://${DOMAIN}/healthz"
echo " Key:     $(grep '^PUBLISH_API_KEY=' "$ENV_FILE" | cut -d= -f2-)"
echo "=============================================="
echo "Paste the URL and Key into Ketion -> Settings -> Web Publishing."
