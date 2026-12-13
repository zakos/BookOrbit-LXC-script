#!/usr/bin/env bash
# The install script (install/bookorbit-install.sh) and the in-container `update`
# command are fetched from this repository, not from community-scripts/ProxmoxVE.
# Override COMMUNITY_SCRIPTS_URL to point at a fork or another branch.
export COMMUNITY_SCRIPTS_URL="${COMMUNITY_SCRIPTS_URL:-https://raw.githubusercontent.com/zakos/BookOrbit-LXC-script/main}"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
# Copyright (c) 2021-2026 community-scripts ORG
# Author: zakos
# License: MIT | https://github.com/community-scripts/ProxmoxVE/raw/main/LICENSE
# Source: https://github.com/bookorbit/bookorbit

APP="BookOrbit"
var_tags="${var_tags:-books;library;reading}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-4096}"
var_disk="${var_disk:-10}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-no}"
var_unprivileged="${var_unprivileged:-1}"

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/bookorbit || ! -f /etc/systemd/system/bookorbit.service ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "bookorbit" "bookorbit/bookorbit"; then
    NODE_VERSION="26" NODE_MODULE="corepack" setup_nodejs

    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "bookorbit" "bookorbit/bookorbit" "tarball" "latest" "/opt/bookorbit-src"

    # Built next to the running version, which keeps serving until the swap.
    msg_info "Building BookOrbit (this can take a while)"
    cd /opt/bookorbit-src || exit 1
    export CI=true COREPACK_ENABLE_DOWNLOAD_PROMPT=0
    PNPM_VERSION=$(jq -r '.packageManager | ltrimstr("pnpm@") | split("+")[0]' package.json)
    $STD corepack prepare "pnpm@${PNPM_VERSION}" --activate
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
    rm -rf /opt/bookorbit.new
    $STD "${PNPM[@]}" --config.allow-unused-patches=true --filter server deploy --prod --legacy /opt/bookorbit.new
    rm -rf /opt/bookorbit.new/dist
    cp -r server/dist /opt/bookorbit.new/dist
    mkdir -p /opt/bookorbit.new/migrations /opt/bookorbit.new/koreader-plugin
    cp -r server/src/db/migrations/. /opt/bookorbit.new/migrations/
    cp -r client/dist /opt/bookorbit.new/public
    cp -r client/src/locales /opt/bookorbit.new/locales
    cp -r koreader-plugin/bookorbit.koplugin /opt/bookorbit.new/koreader-plugin/
    cp LICENSE NOTICE ADDITIONAL_TERMS.md /opt/bookorbit.new/
    chmod +x /opt/bookorbit.new/bin/kepubify/*
    msg_ok "Built BookOrbit"

    msg_info "Updating Kobo Python Runtime"
    $STD /opt/bookorbit-python/bin/pip install --no-cache-dir -r /opt/bookorbit-src/server/requirements/kobo-cloudscraper.txt
    msg_ok "Updated Kobo Python Runtime"

    msg_info "Stopping Service"
    systemctl stop bookorbit
    msg_ok "Stopped Service"

    msg_info "Replacing Application"
    rm -rf /opt/bookorbit.old
    mv /opt/bookorbit /opt/bookorbit.old
    mv /opt/bookorbit.new /opt/bookorbit
    sed -i "s/^APP_VERSION=.*/APP_VERSION=v$(cat ~/.bookorbit)/" /etc/bookorbit/bookorbit.env
    msg_ok "Replaced Application"

    msg_info "Starting Service"
    systemctl start bookorbit
    msg_ok "Started Service"

    msg_info "Cleaning up"
    PNPM_STORE=$(pnpm store path 2>/dev/null || true)
    cd /opt/bookorbit || exit 1
    rm -rf /opt/bookorbit.old /opt/bookorbit-src ${PNPM_STORE:+"$PNPM_STORE"}
    msg_ok "Cleaned up"
    msg_ok "Updated successfully!"
  fi
  exit
}

start
build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:3000${CL}"
echo -e "${INFO}${YW}The one-time setup token is stored in ~/bookorbit.creds inside the container.${CL}"
