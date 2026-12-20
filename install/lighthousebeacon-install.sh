#!/usr/bin/env bash

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://github.com/CaliMiller/lighthouse-beacon

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y git curl
msg_ok "Installed Dependencies"

# Beacon's own installer does the work, so a fresh install and an update always match.
msg_info "Installing Lighthouse Beacon (Patience)"
$STD git clone --depth 1 https://github.com/CaliMiller/lighthouse-beacon.git /root/lighthouse-beacon-src
$STD env BEACON_PORT="${var_beacon_port:-8080}" bash /root/lighthouse-beacon-src/install/install.sh
msg_ok "Installed Lighthouse Beacon"

if [[ -n "${var_beacon_password:-}" ]]; then
  msg_info "Setting the Dashboard Password"
  escaped="${var_beacon_password//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"
  sed -i '/^BEACON_PASSWORD=/d' /etc/default/lighthouse-beacon
  printf 'BEACON_PASSWORD="%s"\n' "$escaped" >>/etc/default/lighthouse-beacon
  chmod 600 /etc/default/lighthouse-beacon
  systemctl restart lighthouse-beacon
  msg_ok "Set the Dashboard Password"
fi

motd_ssh
customize
cleanup_lxc
