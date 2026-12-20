#!/usr/bin/env bash
_CS_DEFAULT_URL="https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main"
_cs_boot="${COMMUNITY_SCRIPTS_CORE_DIR:-$(dirname "${BASH_SOURCE[0]}")/../../core}/core/build.func"
source "$_cs_boot" 2>/dev/null || source <(curl -fsSL "${COMMUNITY_SCRIPTS_CORE_URL:-https://raw.githubusercontent.com/community-scripts/core/main}/core/build.func")
_cs_source_func "shared/rad.func"

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://github.com/CaliMiller/FastDissem

APP="Fast Dissem"
var_tags="${var_tags:-social;weather}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

_CS_FALLBACK_HEADER=$(
  cat <<'BANNER'
    ______           __     ____  _
   / ____/___ ______/ /_   / __ \(_)____________  ____ ___
  / /_  / __ `/ ___/ __/  / / / / / ___/ ___/ _ \/ __ `__ \
 / __/ / /_/ (__  ) /_   / /_/ / (__  |__  )  __/ / / / / /
/_/    \__,_/____/\__/  /_____/_/____/____/\___/_/ /_/ /_/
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

  # Same layout as the older installer: code in /opt/fast_dissem, settings and
  # history in /opt/fast_dissem/data. The branch (main or beta) stays the same.
  local dir=/opt/fast_dissem branch
  if [[ ! -d "$dir/.git" ]]; then
    msg_error "No ${APP} Installation Found!"
    exit 1
  fi

  msg_info "Downloading ${APP}"
  rad_git_pull "$dir" || exit 1
  branch="$(git -C "$dir" branch --show-current)"
  msg_ok "Downloaded ${APP} (${branch})"

  # Fast Dissem's own installer keeps the settings, and restarts the service.
  msg_info "Updating ${APP}"
  $STD env BRANCH="$branch" bash "$dir/deploy/install.sh"
  msg_ok "Updated ${APP}"

  msg_ok "Updated successfully!"
  exit
}

start

# Fast Dissem's own settings. Asked in Advanced Install; every other mode uses the
# defaults, or whatever was set beforehand (var_fd_port=9000 bash ct/...).
var_fd_port="${var_fd_port:-8787}"
var_fd_branch="${var_fd_branch:-main}"

if [[ "${METHOD:-}" == "advanced" ]]; then
  var_fd_port=$(rad_port "WEB PORT" "Port for the Fast Dissem web page" "$var_fd_port")
  if whiptail --backtitle "Proxmox VE Helper Scripts [${APP}]" --title "VERSION" --defaultno \
    --yesno "\nInstall the beta version?\n\nChoose No for the normal version." 11 68; then
    var_fd_branch="beta"
  else
    var_fd_branch="main"
  fi
fi

# The install script inside the container reads these.
export var_fd_port var_fd_branch

build_container
description

msg_ok "Completed Successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW}Access it using the following URL:${CL}"
echo -e "${GATEWAY}${BGN}http://${IP}:${var_fd_port}${CL}"
_password=$(pct exec "$CTID" -- cat /root/fastdissem-web-password.txt 2>/dev/null || true)
[[ -z "$_password" ]] || echo -e "${INFO}${YW}Password:${CL} ${BGN}${_password}${CL}"
echo -e "${INFO}${YW}It starts in dry run: nothing is posted until you turn that off in Settings.${CL}"
