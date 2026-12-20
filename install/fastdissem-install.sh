#!/usr/bin/env bash

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://github.com/CaliMiller/FastDissem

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

# Fast Dissem's own installer does the work, so a fresh install and an update always match.
msg_info "Installing Fast Dissem (Patience)"
$STD git clone --branch "${var_fd_branch:-main}" https://github.com/CaliMiller/FastDissem.git /opt/fast_dissem
$STD env PORT="${var_fd_port:-8787}" BRANCH="${var_fd_branch:-main}" bash /opt/fast_dissem/deploy/install.sh
msg_ok "Installed Fast Dissem"

motd_ssh
customize
cleanup_lxc
