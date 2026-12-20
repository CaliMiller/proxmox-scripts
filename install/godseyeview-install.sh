#!/usr/bin/env bash

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://godseyeview.ai/ | Github: https://github.com/bilawalsidhu/gods-eye-view

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y git curl ca-certificates
msg_ok "Installed Dependencies"

NODE_VERSION="24" setup_nodejs

msg_info "Installing Gods Eye View (Patience)"
useradd --system --create-home --home-dir /home/gev --shell /usr/sbin/nologin gev
$STD git clone --depth 1 https://github.com/bilawalsidhu/gods-eye-view.git /opt/gods-eye-view
chown -R gev:gev /opt/gods-eye-view
cd /opt/gods-eye-view
# Skips Puppeteer's browser, which only the project's own tests use.
$STD runuser -u gev -- env HOME=/home/gev PUPPETEER_SKIP_DOWNLOAD=1 npm ci --no-audit --no-fund
msg_ok "Installed Gods Eye View"

msg_info "Configuring Gods Eye View"
install -o gev -g gev -m 600 .env.example .env
mkdir -p /etc/gods-eye-view
{
  echo "HOST=0.0.0.0"
  echo "PORT=${var_gev_port:-4173}"
  echo "PUPPETEER_SKIP_DOWNLOAD=1"
  [[ -z "${var_gev_hosts:-}" ]] || echo "GEV_ALLOWED_HOSTS=${var_gev_hosts}"
  if [[ -n "${var_gev_peers:-}" ]]; then
    echo "GEV_KEY_SETUP_TRUSTED_PEERS=${var_gev_peers}"
    echo "GEV_KEY_SETUP_TRUSTED_HOSTS=${var_gev_hosts:+${var_gev_hosts},}$(hostname -I | awk '{print $1}')"
  fi
} >/etc/gods-eye-view/service.env
chgrp gev /etc/gods-eye-view/service.env
chmod 640 /etc/gods-eye-view/service.env
msg_ok "Configured Gods Eye View"

msg_info "Creating Service"
cat <<EOF >/etc/systemd/system/gods-eye-view.service
[Unit]
Description=God's Eye View
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=gev
Group=gev
WorkingDirectory=/opt/gods-eye-view
Environment=HOME=/home/gev
EnvironmentFile=/etc/gods-eye-view/service.env
ExecStart=/usr/bin/npm run dev -- --host 0.0.0.0 --port ${var_gev_port:-4173} --strictPort
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=read-only
ReadWritePaths=/opt/gods-eye-view /home/gev

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now gods-eye-view
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc
