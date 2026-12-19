#!/usr/bin/env bash

# Author: Cali (CaliMiller)
# License: MIT
# Source: https://sillytavern.app/ | Github: https://github.com/SillyTavern/SillyTavern

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors
setting_up_container
network_check
update_os

msg_info "Installing Dependencies"
$STD apt install -y git
msg_ok "Installed Dependencies"

NODE_VERSION="24" setup_nodejs
fetch_and_deploy_gh_release "sillytavern" "SillyTavern/SillyTavern" "tarball"

msg_info "Installing SillyTavern (Patience)"
cd /opt/sillytavern
$STD npm ci --omit=dev --no-audit --no-fund --ignore-scripts
msg_ok "Installed SillyTavern"

msg_info "Configuring SillyTavern"
mkdir -p /opt/sillytavern_data/data
cp /opt/sillytavern/default/config.yaml /opt/sillytavern_data/config.yaml
chmod 700 /opt/sillytavern_data
chmod 600 /opt/sillytavern_data/config.yaml
# The container's own subnet (e.g. 192.168.1.0/24) may connect, plus anything
# added during setup. SillyTavern refuses everyone else.
ST_LAN="$(ip -4 route show scope link proto kernel | awk '$1 ~ /\// && $0 ~ / eth0 / {print $1; exit}')"
ST_LAN="${ST_LAN:-${LOCAL_IP:-127.0.0.1}/24}" node --input-type=module <<'EOF'
import fs from 'node:fs';
import { createRequire } from 'node:module';
const YAML = createRequire('/opt/sillytavern/package.json')('yaml');
const file = '/opt/sillytavern_data/config.yaml';
const env = process.env;
const doc = YAML.parseDocument(fs.readFileSync(file, 'utf8'));
const extra = (env.var_st_allow ?? '').split(',').filter(Boolean);
doc.set('dataRoot', '/opt/sillytavern_data/data');
doc.set('listen', true);
doc.set('port', Number(env.var_st_port || 8000));
doc.setIn(['browserLaunch', 'enabled'], false);
doc.set('whitelistMode', true);
doc.set('whitelist', ['::1', '127.0.0.1', env.ST_LAN, ...extra]);
if (env.var_st_password) {
  doc.set('basicAuthMode', true);
  doc.setIn(['basicAuthUser', 'username'], env.var_st_user || 'user');
  doc.setIn(['basicAuthUser', 'password'], env.var_st_password);
}
fs.writeFileSync(file, doc.toString({ lineWidth: 0 }));
EOF
msg_ok "Configured SillyTavern"

msg_info "Creating Service"
cat <<EOF >/etc/systemd/system/sillytavern.service
[Unit]
Description=SillyTavern
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Environment=NODE_ENV=production
WorkingDirectory=/opt/sillytavern
ExecStart=/usr/bin/node server.js --configPath /opt/sillytavern_data/config.yaml
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
systemctl enable -q --now sillytavern
msg_ok "Created Service"

motd_ssh
customize
cleanup_lxc
