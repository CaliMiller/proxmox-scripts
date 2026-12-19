#!/usr/bin/env bash
_CS_DEFAULT_URL="https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
_cs_source_func "shared/rad.func"

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://sillytavern.app/ | Github: https://github.com/SillyTavern/SillyTavern

APP="SillyTavern"
var_tags="${var_tags:-ai;interface}"
var_cpu="${var_cpu:-2}"
var_ram="${var_ram:-2048}"
var_disk="${var_disk:-8}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

_CS_FALLBACK_HEADER=$(
  cat <<'BANNER'
   _____ _ ____     ______
  / ___/(_) / /_  _/_  __/___ __   _____  _________
  \__ \/ / / / / / // / / __ `/ | / / _ \/ ___/ __ \
 ___/ / / / / /_/ // / / /_/ /| |/ /  __/ /  / / / /
/____/_/_/_/\__, //_/  \__,_/ |___/\___/_/  /_/ /_/
           /____/
BANNER
)

declare -f rad_default_ctid >/dev/null 2>&1 && rad_default_ctid

header_info "$APP"
variables
color
catch_errors

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -d /opt/sillytavern ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  if check_for_gh_release "sillytavern" "SillyTavern/SillyTavern"; then
    msg_info "Stopping SillyTavern"
    systemctl stop sillytavern
    msg_ok "Stopped SillyTavern"

    # Chats, characters, settings and config.yaml live in /opt/sillytavern_data,
    # outside the app folder. Only add-ons installed for all users are in here.
    create_backup \
      /opt/sillytavern/plugins \
      /opt/sillytavern/public/scripts/extensions/third-party

    NODE_VERSION="24" setup_nodejs
    CLEAN_INSTALL=1 fetch_and_deploy_gh_release "sillytavern" "SillyTavern/SillyTavern" "tarball"

    msg_info "Updating SillyTavern"
    cd /opt/sillytavern
    $STD npm ci --omit=dev --no-audit --no-fund --ignore-scripts
    msg_ok "Updated SillyTavern"

    restore_backup

    msg_info "Starting SillyTavern"
    systemctl start sillytavern
    msg_ok "Started SillyTavern"
    msg_ok "Updated successfully!"
  fi
  exit
}

start

# SillyTavern's own settings. Asked in Advanced Install; every other mode uses
# the defaults, or whatever was set beforehand (var_st_port=8080 bash ct/...).
var_st_port="${var_st_port:-8000}"
var_st_allow="${var_st_allow:-}"
var_st_user="${var_st_user:-}"
var_st_password="${var_st_password:-}"

if [[ "${METHOD:-}" == "advanced" ]]; then
  while true; do
    _answer=$(rad_input "WEB PORT" "Port for the SillyTavern web page (1024-65535)" "$var_st_port") || break
    if [[ "$_answer" =~ ^[1-9][0-9]{3,4}$ ]] && ((_answer >= 1024 && _answer <= 65535)); then
      var_st_port="$_answer"
      break
    fi
    whiptail --msgbox "Port must be a number from 1024 to 65535." 8 58
  done

  while true; do
    _answer=$(rad_input "ALLOWED DEVICES" "Your home network is always allowed. Add other addresses or ranges, separated by commas, or leave blank.\n\nExample for Tailscale: 100.64.0.0/10" "$var_st_allow") || break
    _answer="${_answer// /}"
    if [[ -z "$_answer" || "$_answer" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?(,[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?)*$ ]]; then
      var_st_allow="$_answer"
      break
    fi
    whiptail --msgbox "Use addresses like 192.168.1.50 or ranges like 100.64.0.0/10, separated by commas." 9 58
  done

  if whiptail --backtitle "Proxmox VE Helper Scripts [${APP}]" --title "LOGIN" --defaultno \
    --yesno "\nRequire a user name and password to open SillyTavern?\n\nWithout one, anyone on your home network can open it." 12 68; then
    var_st_user="${var_st_user:-user}"
    var_st_password=""
    _answer=$(rad_input "USER NAME" "User name for SillyTavern" "$var_st_user") && var_st_user="${_answer:-user}"
    var_st_user="${var_st_user//:/}"
    while [[ -z "$var_st_password" ]]; do
      _answer=$(rad_password "PASSWORD" "Password for SillyTavern (at least 8 characters)") || break
      if ((${#_answer} < 8)); then
        whiptail --msgbox "Use at least 8 characters." 8 58
      elif [[ "$(rad_password "PASSWORD" "Type it once more")" == "$_answer" ]]; then
        var_st_password="$_answer"
      else
        whiptail --msgbox "The passwords do not match. Please try again." 8 58
      fi
    done
    [[ -n "$var_st_password" ]] || msg_warn "No password set, so SillyTavern will not ask for a login"
  fi
  unset _answer
fi

# The install script inside the container reads these.
export var_st_port var_st_allow var_st_user var_st_password

build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:${var_st_port}${CL}"
