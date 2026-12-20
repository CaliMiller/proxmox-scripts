#!/usr/bin/env bash
_CS_DEFAULT_URL="https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
_cs_source_func "shared/rad.func"

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://github.com/CaliMiller/lighthouse-beacon

APP="Lighthouse Beacon"
var_tags="${var_tags:-signage;news}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

_CS_FALLBACK_HEADER=$(
  cat <<'BANNER'
    __    _       __    __  __                             ____
   / /   (_)___ _/ /_  / /_/ /_  ____  __  __________     / __ )___  ____ __________  ____
  / /   / / __ `/ __ \/ __/ __ \/ __ \/ / / / ___/ _ \   / __  / _ \/ __ `/ ___/ __ \/ __ \
 / /___/ / /_/ / / / / /_/ / / / /_/ / /_/ (__  )  __/  / /_/ /  __/ /_/ / /__/ /_/ / / / /
/_____/_/\__, /_/ /_/\__/_/ /_/\____/\__,_/____/\___/  /_____/\___/\__,_/\___/\____/_/ /_/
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

  # Same layout as the older installer: code in /root/lighthouse-beacon-src, app in
  # /opt/lighthouse-beacon, data and settings in /var/lib and /etc/default.
  local src=/root/lighthouse-beacon-src
  if [[ ! -d /opt/lighthouse-beacon ]]; then
    msg_error "No ${APP} Installation Found!"
    exit 1
  fi

  msg_info "Downloading ${APP}"
  if [[ -d "$src/.git" ]]; then
    rad_git_pull "$src" || exit 1
  else
    [[ ! -e "$src" ]] || mv "$src" "$src.old-$(date +%Y%m%d-%H%M%S)"
    $STD git clone --depth 1 https://github.com/CaliMiller/lighthouse-beacon.git "$src"
  fi
  msg_ok "Downloaded ${APP}"

  # Beacon's own installer keeps the settings and data, and restarts the service.
  msg_info "Updating ${APP}"
  $STD bash "$src/install/install.sh"
  msg_ok "Updated ${APP}"

  msg_ok "Updated successfully!"
  exit
}

start

# Beacon's own settings. Asked in Advanced Install; every other mode uses the
# defaults, or whatever was set beforehand (var_beacon_port=9000 bash ct/...).
var_beacon_port="${var_beacon_port:-8080}"
var_beacon_password="${var_beacon_password:-}"

if [[ "${METHOD:-}" == "advanced" ]]; then
  var_beacon_port=$(rad_port "WEB PORT" "Port for the Beacon dashboard" "$var_beacon_port")
  if whiptail --backtitle "Proxmox VE Helper Scripts [${APP}]" --title "PASSWORD" --defaultno \
    --yesno "\nRequire a password to open the dashboard?\n\nWithout one, anyone on your network can open it and publish to your sign." 12 68; then
    var_beacon_password=""
    while [[ -z "$var_beacon_password" ]]; do
      _answer=$(rad_password "PASSWORD" "Password for the dashboard (at least 8 characters)") || break
      if ((${#_answer} < 8)); then
        whiptail --msgbox "Use at least 8 characters." 8 58
      elif [[ "$(rad_password "PASSWORD" "Type it once more")" == "$_answer" ]]; then
        var_beacon_password="$_answer"
      else
        whiptail --msgbox "The passwords do not match. Please try again." 8 58
      fi
    done
    [[ -n "$var_beacon_password" ]] || msg_warn "No password set, so the dashboard will not ask for one"
  fi
  unset _answer
fi

# The install script inside the container reads these.
export var_beacon_port var_beacon_password

build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:${var_beacon_port}${CL}"
