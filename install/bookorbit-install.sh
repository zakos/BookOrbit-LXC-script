#!/usr/bin/env bash

# Copyright (c) 2021-2026 community-scripts ORG
# Author: zakos
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://github.com/bookorbit/bookorbit

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
# poppler-utils: PDF covers (pdftoppm) | fonts-liberation: without it, PDF text in
# non-embedded fonts renders blank | djvulibre-bin: DjVu reader (ddjvu, djvused)
$STD apt install -y \
  build-essential \
  python3 \
  python3-venv \
  ffmpeg \
  poppler-utils \
  fonts-liberation \
  djvulibre-bin
msg_ok "Installed Dependencies"

PG_VERSION="18" PG_MODULES="pgvector" setup_postgresql
# "vector" is not a trusted extension, so it must exist before the (non-superuser)
# app runs its migrations. The others are created up front for the same reason.
PG_DB_NAME="bookorbit" PG_DB_USER="bookorbit" PG_DB_EXTENSIONS="uuid-ossp,pg_trgm,unaccent,vector" setup_postgresql_db
NODE_VERSION="26" NODE_MODULE="corepack" setup_nodejs

fetch_and_deploy_gh_release "bookorbit" "bookorbit/bookorbit" "tarball" "latest" "/opt/bookorbit-src"

msg_info "Building BookOrbit (this can take a while)"
# Mirrors the official Dockerfile: build the client and the server, then let
# `pnpm deploy` produce a production-only bundle with the official image layout.
cd /opt/bookorbit-src || exit 1
export CI=true COREPACK_ENABLE_DOWNLOAD_PROMPT=0
PNPM_VERSION=$(jq -r '.packageManager | ltrimstr("pnpm@") | split("+")[0]' package.json)
$STD corepack prepare "pnpm@${PNPM_VERSION}" --activate
# The read-aloud worker is a separate optional service; leaving it out of the
# workspace skips its large speech-model dependencies, as the official image does.
rm -rf workers
$STD pnpm install --frozen-lockfile --filter "client..." --filter "server..."
PNPM=(pnpm --config.verify-deps-before-run=false)
$STD "${PNPM[@]}" --filter @bookorbit/types run build
# vite's bundler (rolldown) crashes at random on some builds, rolldown#10860.
for attempt in 1 2 3; do
  $STD "${PNPM[@]}" --filter client run build-only && break
  [[ $attempt -eq 3 ]] && {
    msg_error "Client build failed three times"
    exit 1
  }
  msg_warn "Client build failed (attempt $attempt), retrying"
done
$STD "${PNPM[@]}" --filter server run build
rm -rf /opt/bookorbit
$STD "${PNPM[@]}" --config.allow-unused-patches=true --filter server deploy --prod --legacy /opt/bookorbit
rm -rf /opt/bookorbit/dist
cp -r server/dist /opt/bookorbit/dist
mkdir -p /opt/bookorbit/migrations /opt/bookorbit/koreader-plugin
cp -r server/src/db/migrations/. /opt/bookorbit/migrations/
cp -r client/dist /opt/bookorbit/public
cp -r client/src/locales /opt/bookorbit/locales
cp -r koreader-plugin/bookorbit.koplugin /opt/bookorbit/koreader-plugin/
cp LICENSE NOTICE ADDITIONAL_TERMS.md /opt/bookorbit/
chmod +x /opt/bookorbit/bin/kepubify/*
msg_ok "Built BookOrbit"

msg_info "Setting up Kobo Python Runtime"
$STD python3 -m venv /opt/bookorbit-python
$STD /opt/bookorbit-python/bin/pip install --no-cache-dir -r /opt/bookorbit-src/server/requirements/kobo-cloudscraper.txt
msg_ok "Set up Kobo Python Runtime"

msg_info "Cleaning up Build Files"
PNPM_STORE=$(pnpm store path 2>/dev/null || true)
cd /opt/bookorbit || exit 1
rm -rf /opt/bookorbit-src ${PNPM_STORE:+"$PNPM_STORE"}
msg_ok "Cleaned up Build Files"

msg_info "Configuring BookOrbit"
useradd --system --user-group --home-dir /opt/bookorbit-data --no-create-home --shell /usr/sbin/nologin bookorbit
mkdir -p /opt/bookorbit-data/{covers,book-bucket,book-dock} /opt/bookorbit-books /etc/bookorbit
chown -R bookorbit:bookorbit /opt/bookorbit-data /opt/bookorbit-books
SETUP_BOOTSTRAP_TOKEN=$(openssl rand -hex 16)
cat <<EOF >/etc/bookorbit/bookorbit.env
NODE_ENV=production
HOST=0.0.0.0
PORT=3000
APP_URL=http://${LOCAL_IP}:3000
APP_VERSION=v$(cat ~/.bookorbit)
DATABASE_URL=postgres://${PG_DB_USER}:${PG_DB_PASS}@127.0.0.1:5432/${PG_DB_NAME}
JWT_SECRET=$(openssl rand -hex 32)
SETUP_BOOTSTRAP_TOKEN=${SETUP_BOOTSTRAP_TOKEN}
EMAIL_ENCRYPTION_KEY=$(openssl rand -hex 32)
MIGRATION_ENCRYPTION_KEY=$(openssl rand -hex 32)
BOOK_REQUEST_ENCRYPTION_KEY=$(openssl rand -hex 32)
AI_ENCRYPTION_KEY=$(openssl rand -hex 32)
APP_DATA_PATH=/opt/bookorbit-data
KOBO_CLOUDSCRAPER_PYTHON=/opt/bookorbit-python/bin/python
KOREADER_PLUGIN_PATH=/opt/bookorbit/koreader-plugin/bookorbit.koplugin
# Node.js heap limit in MB. Raise for very large libraries (250K+ books).
NODE_MAX_OLD_SPACE_SIZE=2048
# Uncomment to limit the library folder picker to the books folder.
# LIBRARY_BROWSE_ROOT=/opt/bookorbit-books
EOF
chmod 600 /etc/bookorbit/bookorbit.env
{
  echo ""
  echo "BookOrbit Setup Token: ${SETUP_BOOTSTRAP_TOKEN}"
} >>~/bookorbit.creds
msg_ok "Configured BookOrbit"

msg_info "Creating Service"
cat <<EOF >/etc/systemd/system/bookorbit.service
[Unit]
Description=BookOrbit
After=network-online.target postgresql.service
Wants=network-online.target
Requires=postgresql.service

[Service]
Type=simple
User=bookorbit
Group=bookorbit
WorkingDirectory=/opt/bookorbit
EnvironmentFile=/etc/bookorbit/bookorbit.env
# Database migrations can take long after an upgrade.
TimeoutStartSec=infinity
ExecStartPre=/usr/bin/node dist/scripts/migrate.js
ExecStart=/usr/bin/node --max-old-space-size=\${NODE_MAX_OLD_SPACE_SIZE} dist/main.js
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now bookorbit
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc
