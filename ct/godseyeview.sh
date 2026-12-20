#!/usr/bin/env bash
_CS_DEFAULT_URL="https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
_cs_source_func "shared/rad.func"

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://godseyeview.ai/ | Github: https://github.com/bilawalsidhu/gods-eye-view

APP="Gods Eye View"
var_tags="${var_tags:-map;osint}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-10}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-no}"
var_unprivileged="${var_unprivileged:-1}"

_CS_FALLBACK_HEADER=$(
  cat <<'BANNER'
   ______          __        ______              _    ___
  / ____/___  ____/ /____   / ____/_  _____     | |  / (_)__ _      __
 / / __/ __ \/ __  / ___/  / __/ / / / / _ \    | | / / / _ \ | /| / /
/ /_/ / /_/ / /_/ (__  )  / /___/ /_/ /  __/    | |/ / /  __/ |/ |/ /
\____/\____/\__,_/____/  /_____/\__, /\___/     |___/_/\___/|__/|__/
                               /____/
BANNER
)

rad_default_ctid
rad_accept_debian 12 # containers made by the older installer

rad_banner
header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  # Same layout as the older installer: app, .env keys and cache in
  # /opt/gods-eye-view, service settings in /etc/gods-eye-view.
  local dir=/opt/gods-eye-view
  if [[ ! -d "$dir/.git" ]]; then
    msg_error "No ${APP} Installation Found!"
    exit 1
  fi

  msg_info "Stopping ${APP}"
  systemctl stop gods-eye-view
  msg_ok "Stopped ${APP}"

  msg_info "Downloading ${APP}"
  if ! rad_git_pull "$dir"; then
    systemctl start gods-eye-view
    exit 1
  fi
  msg_ok "Downloaded ${APP}"

  NODE_VERSION="24" setup_nodejs

  msg_info "Updating ${APP} (Patience)"
  cd "$dir"
  $STD runuser -u gev -- env HOME=/home/gev PUPPETEER_SKIP_DOWNLOAD=1 npm ci --no-audit --no-fund
  rm -rf "$dir/node_modules/.vite"
  msg_ok "Updated ${APP}"

  msg_info "Starting ${APP}"
  systemctl start gods-eye-view
  msg_ok "Started ${APP}"

  msg_ok "Updated successfully!"
  exit
}

start

# The app's own settings. Asked in Advanced Install; every other mode uses the
# defaults, or whatever was set beforehand (var_gev_port=8080 bash ct/...).
var_gev_port="${var_gev_port:-4173}"
var_gev_hosts="${var_gev_hosts:-}"
var_gev_peers="${var_gev_peers:-}"

if [[ "${METHOD:-}" == "advanced" ]]; then
  var_gev_port=$(rad_port "WEB PORT" "Port for the globe" "$var_gev_port")

  while true; do
    _answer=$(rad_input "HOST NAMES" "Names you will open it by, separated by commas, or leave blank. Its IP address always works.\n\nExample: globe.lan" "$var_gev_hosts") || break
    _answer="${_answer// /}"
    if [[ "$_answer" =~ ^([A-Za-z0-9.-]+(,[A-Za-z0-9.-]+)*)?$ ]]; then
      var_gev_hosts="$_answer"
      break
    fi
    whiptail --msgbox "Use plain names like globe.lan, separated by commas. No http:// and no port." 9 58
  done

  while true; do
    _answer=$(rad_input "YOUR DEVICES" "IP addresses of your own devices that may change the API keys (POWER UP), separated by commas, or leave blank.\n\nExample: 192.168.1.50" "$var_gev_peers") || break
    _answer="${_answer// /}"
    if [[ "$_answer" =~ ^([0-9]{1,3}(\.[0-9]{1,3}){3}(,[0-9]{1,3}(\.[0-9]{1,3}){3})*)?$ ]]; then
      var_gev_peers="$_answer"
      break
    fi
    whiptail --msgbox "Use exact addresses like 192.168.1.50, separated by commas. Ranges do not work." 9 58
  done
  unset _answer
fi

# The install script inside the container reads these.
export var_gev_port var_gev_hosts var_gev_peers

build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:${var_gev_port}${CL}"
echo -e "${INFO}${YW}Anyone who can open it can use your API keys. Keep it on a network you trust.${CL}"
