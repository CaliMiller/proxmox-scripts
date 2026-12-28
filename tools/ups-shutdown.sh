#!/usr/bin/env bash
# Author: Cali (CaliMiller)
# License: MIT
#
# Shuts the cluster down safely when the power goes out, with Network UPS Tools (NUT):
#   1. the node with the UPS's USB cable reads the UPS and tells the others
#   2. when the power has been out too long, every node on the UPS shuts its
#      VMs and containers down, then itself
#   3. the node with the cable goes last, then switches the UPS off, so
#      everything starts again by itself when the power comes back
# A Synology NAS can listen in as well. See tools/ups-shutdown.md.
#
# Run it on one node:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/tools/ups-shutdown.sh)"

set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

PVE="${RAD_PVE_DIR:-/etc/pve}"
CONF="/etc/rad-ups.conf"
POWEROFF="/usr/local/sbin/rad-ups-poweroff"
SCHED="/usr/local/sbin/rad-ups-sched"
FSD="/usr/local/sbin/rad-ups-fsd"
LOG="/var/log/rad-ups.log"
FLAG="/run/rad-ups-drill"
CPS="0764" # CyberPower's USB vendor ID
# Only for testing without a real UPS: RAD_UPS_DRIVER=dummy-ups RAD_UPS_PORT=fake.dev
DRIVER="${RAD_UPS_DRIVER:-usbhid-ups}"
PORT="${RAD_UPS_PORT:-auto}"
TITLE="UPS Shutdown"

info() { echo -e " \e[36m[Info]\e[0m $*"; }
ok() { echo -e " \e[32m[OK]\e[0m $*"; }
warn() { echo -e " \e[33m[Check]\e[0m $*"; }
die() { echo -e " \e[31m[Error]\e[0m $*" >&2; exit 1; }

wt() { whiptail --backtitle "CaliMiller Proxmox Scripts" --title "$TITLE" "$@" 3>&1 1>&2 2>&3; }
cancel() { echo " Cancelled. Nothing was changed."; exit 0; }

# ---------- reading the cluster ----------

# "name online ip" for every node
nodes() {
  if grep -q '"nodelist"' "$PVE/.members" 2>/dev/null; then
    sed -nE 's/.*"([^"]+)": *\{ *"id".*"online": *([01])(.*"ip": *"([^"]+)")?.*/\1 \2 \4/p' "$PVE/.members"
  else
    echo "$(hostname -s) 1 $(hostname -I 2>/dev/null | awk '{print $1}')"
  fi
}

# Run something on a node, the way Proxmox itself connects: on_node <name> <ip> <command>
on_node() {
  local name=$1 ip=$2 known="$PVE/nodes/$1/ssh_known_hosts" opts=()
  shift 2
  if [[ "$name" == "$(hostname -s)" ]]; then bash -c "$*"; return; fi
  [[ -f "$known" ]] && opts=(-o "UserKnownHostsFile=$known" -o GlobalKnownHostsFile=none)
  ssh -o BatchMode=yes -o ConnectTimeout=8 -o "HostKeyAlias=$name" "${opts[@]}" "root@$ip" "$*"
}

# Does this node see a CyberPower UPS on USB?
has_ups() { on_node "$1" "$2" "lsusb -d $CPS: >/dev/null 2>&1 || grep -qsx $CPS /sys/bus/usb/devices/*/idVendor" </dev/null; }

load_conf() {
  [[ -r $CONF ]] || die "This node isn't set up for the UPS. Run this on a node you chose during Set up, or choose Set up."
  # shellcheck disable=SC1090
  . "$CONF"
}

# "name ip" for every node on the UPS, from the saved settings
ups_nodes() { local n; for n in $NODES; do echo "${n%%:*} ${n#*:}"; done; }

# A setting saved by the last Set up, or nothing: saved <name>
saved() {
  [[ -r $CONF ]] || return 0
  # shellcheck disable=SC1090
  (. "$CONF" && printf '%s' "${!1:-}")
}

password() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24; }

# ---------- the files every node gets ----------

# write_node_files <root folder> <primary|secondary>
# Uses the settings variables that setup() fills in.
write_node_files() {
  local root=$1 role=$2 head
  mkdir -p "$root/etc/nut" "$root/usr/local/sbin"
  head="# Written by ups-shutdown.sh (CaliMiller/proxmox-scripts). Run it again to change this."

  {
    echo "$head"
    echo "ROLE=$role"
    echo "UPS_NODE=$UPS_NODE"
    echo "SERVER_IP=$SERVER_IP"
    echo "NODES=\"$NODES\""
    echo "TRIGGER=$TRIGGER"
    echo "MINUTES=$MINUTES"
    echo "PERCENT=$PERCENT"
    echo "GUEST_TIMEOUT=$GUEST_TIMEOUT"
    echo "WAIT_MAX=$WAIT_MAX"
    echo "NAS=$NAS"
    echo "KILLPOWER=$KILLPOWER"
    echo "NODE_USER=radnodes"
    echo "NODE_PASS=$NODE_PASS"
    if [[ $role == primary ]]; then
      echo "PRIMARY_USER=radups"
      echo "PRIMARY_PASS=$PRIMARY_PASS"
    fi
  } >"$root$CONF"

  if [[ $role == primary ]]; then
    printf '%s\nMODE=netserver\n' "$head" >"$root/etc/nut/nut.conf"
    # If the UPS ignores the order to switch off (because the power came back in the
    # meantime), restart after 15 minutes instead of staying off for good
    [[ $KILLPOWER == yes ]] && echo 'POWEROFF_WAIT=15m' >>"$root/etc/nut/nut.conf"

    {
      echo "$head"
      echo "maxretry = 3"
      echo
      echo "# The name has to be \"ups\": Synology only looks for that one"
      echo "[ups]"
      echo "  driver = $DRIVER"
      echo "  port = $PORT"
      echo "  desc = \"Studio UPS\""
      if [[ $DRIVER == usbhid-ups ]]; then
        echo "  vendorid = $CPS"
        echo "  # Seconds before the UPS switches off when told to, and before it"
        echo "  # switches back on once the power has returned"
        echo "  offdelay = 60"
        echo "  ondelay = 120"
      fi
      if [[ $TRIGGER == percent ]]; then
        echo "  # Count the battery as low at $PERCENT%, not at the UPS's own setting"
        echo "  ignorelb"
        echo "  override.battery.charge.low = $PERCENT"
      fi
    } >"$root/etc/nut/ups.conf"

    printf '%s\nLISTEN 0.0.0.0 3493\n' "$head" >"$root/etc/nut/upsd.conf"

    {
      echo "$head"
      echo "[radups]"
      echo "  password = $PRIMARY_PASS"
      echo "  upsmon primary"
      echo
      echo "[radnodes]"
      echo "  password = $NODE_PASS"
      echo "  upsmon secondary"
      if [[ $NAS == yes ]]; then
        echo
        echo "# Synology NAS: it only works with this exact name and password"
        echo "[monuser]"
        echo "  password = secret"
        echo "  upsmon secondary"
      fi
    } >"$root/etc/nut/upsd.users"
  else
    printf '%s\nMODE=netclient\n' "$head" >"$root/etc/nut/nut.conf"
    printf '%s\n# Not used on this node: %s reads the UPS.\n' "$head" "$UPS_NODE" | tee "$root/etc/nut/ups.conf" "$root/etc/nut/upsd.conf" >"$root/etc/nut/upsd.users"
  fi

  {
    echo "$head"
    if [[ $role == primary ]]; then
      echo "MONITOR ups@localhost 1 radups $PRIMARY_PASS primary"
    else
      echo "MONITOR ups@$SERVER_IP 1 radnodes $NODE_PASS secondary"
    fi
    echo "MINSUPPLIES 1"
    echo "SHUTDOWNCMD \"$POWEROFF\""
    [[ $role == primary && $TRIGGER == timer ]] && echo "NOTIFYCMD /sbin/upssched"
    echo "POLLFREQ 5"
    echo "POLLFREQALERT 5"
    echo "HOSTSYNC 15"
    echo "DEADTIME 25"
    [[ $role == primary && $KILLPOWER == yes ]] && echo "POWERDOWNFLAG /etc/killpower"
    echo "RBWARNTIME 43200"
    echo "NOCOMMWARNTIME 300"
    echo "FINALDELAY 5"
    if [[ $role == primary && $TRIGGER == timer ]]; then
      echo "NOTIFYFLAG ONBATT SYSLOG+WALL+EXEC"
      echo "NOTIFYFLAG ONLINE SYSLOG+WALL+EXEC"
    else
      echo "NOTIFYFLAG ONBATT SYSLOG+WALL"
      echo "NOTIFYFLAG ONLINE SYSLOG+WALL"
    fi
    echo "NOTIFYFLAG LOWBATT SYSLOG+WALL"
    echo "NOTIFYFLAG FSD SYSLOG+WALL"
    echo "NOTIFYFLAG COMMBAD SYSLOG"
    echo "NOTIFYFLAG COMMOK SYSLOG"
    echo "NOTIFYFLAG NOCOMM SYSLOG"
    echo "NOTIFYFLAG REPLBATT SYSLOG+WALL"
  } >"$root/etc/nut/upsmon.conf"

  {
    echo "$head"
    if [[ $role == primary && $TRIGGER == timer ]]; then
      echo "CMDSCRIPT $SCHED"
      echo "PIPEFN /run/nut/upssched/upssched.pipe"
      echo "LOCKFN /run/nut/upssched/upssched.lock"
      echo "AT ONBATT * START-TIMER rad-shutdown $((MINUTES * 60))"
      echo "AT ONLINE * CANCEL-TIMER rad-shutdown"
    else
      echo "# Not used on this node."
    fi
  } >"$root/etc/nut/upssched.conf"

  # ----- what upsmon runs to shut this node down -----
  cat >"$root$POWEROFF" <<'POWEROFF_EOF'
#!/usr/bin/env bash
# Shuts this node down because the UPS is running out. upsmon runs it.
# Installed by ups-shutdown.sh (CaliMiller/proxmox-scripts).
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /etc/rad-ups.conf
LOG=/var/log/rad-ups.log
FLAG=/run/rad-ups-drill
say() { echo "$(date '+%F %T') $*" >>"$LOG"; logger -t rad-ups -- "$*"; }
start=$(date +%s)
me=$(hostname -s)

# A fire drill only counts if its flag is fresh, so an old one can never stop a real shutdown
drill=""
if [[ -r $FLAG ]]; then
  read -r expires id <"$FLAG" || true
  [[ ${expires:-0} =~ ^[0-9]+$ ]] && ((expires > start)) && drill="DRILL ${id:-}:"
fi

running=$({
  qm list 2>/dev/null | awk 'NR > 1 && $3 == "running" { printf "%s (%s), ", $2, $1 }'
  pct list 2>/dev/null | awk 'NR > 1 && $2 == "running" { printf "%s (%s), ", $NF, $1 }'
})
running=${running%, }

# "name ip" of the other nodes that answer right now
others=$(for n in $NODES; do
  name=${n%%:*} ip=${n#*:}
  [[ $name == "$me" ]] && continue
  ping -c 1 -W 1 "$ip" >/dev/null 2>&1 && echo "$name $ip"
done)

if [[ -n $drill ]]; then
  say "$drill the power is out (pretend). Nothing will really be turned off."
  if [[ -n $running ]]; then
    say "$drill would shut down, allowing ${GUEST_TIMEOUT}s each before forcing: $running"
  else
    say "$drill no VMs or containers are running here"
  fi
  if [[ $ROLE == primary ]]; then
    [[ -n $others ]] && say "$drill would wait up to $((WAIT_MAX / 60)) min for these to power off first: $(echo $others | awk '{ for (i = 1; i <= NF; i += 2) printf "%s%s", (i > 1 ? ", " : ""), $i }')"
    [[ $KILLPOWER == yes ]] && say "$drill would power off last, then switch the UPS off. It switches back on when the power returns."
    [[ $KILLPOWER == yes ]] || say "$drill would power off last"
    rm -f /etc/killpower
  else
    say "$drill would power off"
  fi
  say "$drill done"
  exit 0
fi

say "The UPS is running out: shutting down"
if [[ -n $running ]]; then
  say "Shutting down, allowing ${GUEST_TIMEOUT}s each before forcing: $running"
  pvenode stopall --timeout "$GUEST_TIMEOUT" --force-stop 1 >>"$LOG" 2>&1 ||
    pvenode stopall >>"$LOG" 2>&1 ||
    say "Stopping guests failed. Proxmox stops what's left as the node shuts down."
fi

if [[ $ROLE == primary ]]; then
  # The node with the USB cable switches the UPS off at the very end, so it waits
  # until every other node has gone quiet
  while read -r name ip; do
    [[ -n $name ]] || continue
    say "Waiting for $name to power off"
    misses=0
    while ((misses < 3 && $(date +%s) - start < WAIT_MAX)); do
      if ping -c 1 -W 2 "$ip" >/dev/null 2>&1; then misses=0; sleep 3; else misses=$((misses + 1)); fi
    done
    ((misses >= 3)) && say "$name is off" || say "$name is still on after $((WAIT_MAX / 60)) min. Going ahead."
  done <<<"$others"
  # A Synology NAS only goes into Safe Mode, so it gets a fixed time instead
  if [[ $NAS == yes ]]; then
    left=$((90 - ($(date +%s) - start)))
    ((left > 0)) && { say "Giving the NAS ${left}s more"; sleep "$left"; }
  fi
  [[ -n $others ]] && sleep 15
fi

say "Powering off this node"
systemctl poweroff || shutdown -h now
POWEROFF_EOF

  if [[ $role == primary ]]; then
    cat >"$root$FSD" <<'FSD_EOF'
#!/usr/bin/env bash
# Tells the NUT server to shut everything down now (forced shutdown).
# Installed by ups-shutdown.sh (CaliMiller/proxmox-scripts).
. /etc/rad-ups.conf
reply=$(
  exec 3<>/dev/tcp/127.0.0.1/3493 || exit 1
  printf 'USERNAME %s\nPASSWORD %s\nFSD ups\nLOGOUT\n' "$PRIMARY_USER" "$PRIMARY_PASS" >&3
  timeout 5 cat <&3
)
if grep -q 'OK FSD-SET' <<<"$reply"; then
  logger -t rad-ups -- "Forced shutdown started"
else
  logger -t rad-ups -- "Could not start the forced shutdown: ${reply:-no answer from upsd}"
  echo "Could not start the forced shutdown: ${reply:-no answer from upsd}" >&2
  exit 1
fi
FSD_EOF

    cat >"$root$SCHED" <<'SCHED_EOF'
#!/bin/sh
# upssched runs this when the power has been out for the time chosen in Set up.
# Installed by ups-shutdown.sh (CaliMiller/proxmox-scripts).
case "$1" in
rad-shutdown)
  logger -t rad-ups -- "The power has been out too long: shutting everything down"
  exec /usr/local/sbin/rad-ups-fsd
  ;;
*) logger -t rad-ups -- "Unknown upssched event: $1" ;;
esac
SCHED_EOF
  fi
}

# What each node runs after its files arrive: install_cmd <primary|secondary>
install_cmd() {
  cat <<EOF
set -u
for f in nut.conf ups.conf upsd.conf upsd.users upsmon.conf upssched.conf; do
  chown root:nut /etc/nut/\$f && chmod 640 /etc/nut/\$f
done
chown root:nut $CONF && chmod 640 $CONF
chmod 755 /usr/local/sbin/rad-ups-* && touch $LOG && chmod 640 $LOG
# NUT before 2.8 (Proxmox 7) uses the old words for these
if ! upsmon -h 2>&1 | grep -q 'primary'; then
  sed -i 's/ primary\$/ master/; s/ secondary\$/ slave/' /etc/nut/upsmon.conf /etc/nut/upsd.users
fi
systemctl daemon-reload
EOF
  if [[ $1 == primary ]]; then
    cat <<'EOF'
mkdir -p /run/nut/upssched && chown nut:nut /run/nut/upssched
systemctl restart nut-driver-enumerator.service 2>/dev/null
systemctl enable -q nut-server.service nut-monitor.service
systemctl enable -q nut-driver.target 2>/dev/null
upsdrvctl stop >/dev/null 2>&1
systemctl restart nut-driver.target 2>/dev/null || upsdrvctl start
systemctl restart nut-server.service && systemctl restart nut-monitor.service
EOF
  else
    cat <<'EOF'
systemctl disable -q --now nut-server.service nut-driver.target 2>/dev/null
upsdrvctl stop >/dev/null 2>&1
systemctl enable -q nut-monitor.service && systemctl restart nut-monitor.service
EOF
  fi
}

# Undo everything on one node: remove_cmd
remove_cmd() {
  cat <<EOF
systemctl disable -q --now nut-monitor.service nut-server.service nut-driver.target 2>/dev/null
upsdrvctl stop >/dev/null 2>&1
if [ -d /etc/nut/rad-original ]; then cp -a /etc/nut/rad-original/. /etc/nut/ && rm -rf /etc/nut/rad-original; fi
rm -f $CONF $POWEROFF $FSD $SCHED $FLAG /etc/killpower
systemctl daemon-reload
EOF
}

# Wait for a UPS reading from a node: ups_answers <name> <ip> <seconds>
ups_answers() {
  local i
  for ((i = 0; i < $3; i += 2)); do
    on_node "$1" "$2" "upsc ups@$SERVER_IP ups.status 2>/dev/null | grep -qwE 'OL|OB'" </dev/null && return 0
    sleep 2
  done
  return 1
}

# IPs connected to the NUT server
clients() { upsc -c "ups@$SERVER_IP" 2>/dev/null; }

# ---------- menu actions ----------

setup() {
  local list=() name online ip found="" def="" seen picked n role tmp failed="" line minutes_note old_nodes text
  local -A ipof

  old_nodes=$(saved NODES)
  info "Looking for the UPS on each node..."
  while read -r name online ip <&3; do
    ipof[$name]=$ip
    if [[ $online == 1 ]] && has_ups "$name" "$ip"; then found+=" $name"; fi
  done 3< <(nodes)
  found=${found# }

  # The node with the USB cable
  def=$(saved UPS_NODE)
  [[ -n $found ]] && def=${found%% *}
  [[ -n $def ]] || def=$(hostname -s)
  while read -r name online ip; do
    seen=""
    [[ " $found " == *" $name "* ]] && seen="  <- UPS found here"
    [[ $online == 1 ]] || seen="  (offline)"
    list+=("$name" "$ip$seen")
  done < <(nodes)
  text="Which node is the UPS's USB cable plugged into?\n\nThat node reads the UPS and tells the others, and it shuts down last."
  [[ -z $found ]] && text+="\n\nNo node sees a CyberPower UPS right now. Plug the cable in first if you can."
  UPS_NODE=$(wt --default-item "$def" --menu "$text" 18 72 6 "${list[@]}") || cancel
  SERVER_IP=${ipof[$UPS_NODE]}
  [[ -n $SERVER_IP ]] || die "Couldn't find the address of $UPS_NODE."
  if [[ -n $found && " $found " != *" $UPS_NODE "* ]]; then
    wt --yesno "$UPS_NODE doesn't see a CyberPower UPS, but $found does.\n\nUse $UPS_NODE anyway?" 12 66 || cancel
  fi
  if [[ ${UPS_NODE,,} == powerhouse ]]; then
    wt --yesno "Powerhouse sometimes starts Windows instead of Proxmox. While it does, nothing reads the UPS and no node gets a warning.\n\nUse Powerhouse anyway?" 12 66 || cancel
  fi

  # Which nodes run on the UPS
  list=()
  while read -r name online ip; do
    if [[ $online == 1 ]]; then list+=("$name" "$ip" ON); else list+=("$name" "$ip  (offline)" OFF); fi
  done < <(nodes)
  picked=$(wt --separate-output --checklist "Which nodes are plugged into this UPS?\n\nOnly these shut down when the power goes out." 18 66 6 "${list[@]}") || cancel
  picked=$(tr -d '"' <<<"$picked")
  grep -qx "$UPS_NODE" <<<"$picked" || picked+=$'\n'"$UPS_NODE"
  NODES=""
  while read -r name; do [[ -n $name ]] && NODES+="$name:${ipof[$name]} "; done <<<"$picked"
  NODES=${NODES% }

  # When to shut down
  TRIGGER=$(wt --default-item timer --menu "When should everything shut down?\n\nWhatever you pick, it also starts right away if the UPS says its battery is low." 16 74 3 \
    timer "After the power has been out for a set time (recommended)" \
    percent "When the battery drops to a level you pick" \
    low "Only when the UPS says its battery is low") || cancel
  MINUTES=$(saved MINUTES) PERCENT=$(saved PERCENT)
  MINUTES=${MINUTES:-3} PERCENT=${PERCENT:-50}
  if [[ $TRIGGER == timer ]]; then
    while :; do
      MINUTES=$(wt --inputbox "How many minutes on battery before shutting down?\n\nShort outages won't shut anything down. Status in this menu shows how many minutes the battery has left, so you can pick a time well inside that." 13 70 "$MINUTES") || cancel
      [[ $MINUTES =~ ^[1-9][0-9]?$ ]] && break
      wt --msgbox "Use a number of minutes from 1 to 99." 8 50 || true
    done
  elif [[ $TRIGGER == percent ]]; then
    while :; do
      PERCENT=$(wt --inputbox "Shut down when the battery drops to what percent?\n\nShutting down takes a few minutes of battery, so stay well above 20." 12 70 "$PERCENT") || cancel
      [[ $PERCENT =~ ^[0-9]+$ ]] && ((PERCENT >= 10 && PERCENT <= 90)) && break
      wt --msgbox "Use a percent from 10 to 90." 8 50 || true
    done
  fi

  GUEST_TIMEOUT=$(wt --default-item 120 --menu "How long may each VM or container take to shut down before it's forced off?\n\nWindows VMs and VMs without the guest agent are the slow ones." 16 74 4 \
    60 "1 minute" 120 "2 minutes (recommended)" 180 "3 minutes" 300 "5 minutes") || cancel
  # Up to 4 guests shut down at a time, so allow two rounds plus the node's own shutdown
  WAIT_MAX=$((GUEST_TIMEOUT * 2 + 180))

  NAS=no
  wt --yesno "Is a Synology NAS plugged into this UPS too?\n\nIf so, it can listen to $UPS_NODE and shut down safely with the rest. You turn that on in DSM afterwards (see tools/ups-shutdown.md).\n\nSynology only works with one fixed name and password. That login can only read the UPS, not change anything." 15 74 && NAS=yes

  KILLPOWER=yes
  wt --yesno "When everything is off, switch the UPS off too?\n\nThen everything starts again by itself when the power comes back. That needs each PC set to power on after a power loss (a BIOS setting, see tools/ups-shutdown.md).\n\nThe camera recorder on this UPS goes off at the same time, instead of when the battery runs out.\n\nYes is recommended." 18 74 || KILLPOWER=no

  # Reuse the passwords from last time, so the nodes keep working while this runs
  NODE_PASS=$(saved NODE_PASS) PRIMARY_PASS=$(saved PRIMARY_PASS)
  [[ -n $NODE_PASS ]] || NODE_PASS=$(password)
  [[ -n $PRIMARY_PASS ]] || PRIMARY_PASS=$(password)

  case $TRIGGER in
  timer) minutes_note="after $MINUTES minute$([[ $MINUTES == 1 ]] || echo s) on battery, or sooner if the battery runs low" ;;
  percent) minutes_note="when the battery drops to $PERCENT%" ;;
  low) minutes_note="when the UPS says its battery is low" ;;
  esac
  line="UPS cable:   $UPS_NODE ($SERVER_IP)\nOn the UPS:  $(for n in $NODES; do printf '%s ' "${n%%:*}"; done)\nShut down:   $minutes_note"
  line+="\nNAS:         $([[ $NAS == yes ]] && echo "listens in" || echo "no")"
  line+="\n\nWhat happens:\n 1. Every node shuts down its VMs and containers, allowing each $((GUEST_TIMEOUT / 60)) min before forcing it off, then powers off."
  line+="\n 2. $UPS_NODE waits for the others (up to $((WAIT_MAX / 60)) min), then powers off last."
  [[ $KILLPOWER == yes ]] && line+="\n 3. The UPS switches off a minute later, and back on 2 minutes after the power returns."
  line+="\n\nThis installs Network UPS Tools on these nodes. Set this up?"
  wt --yesno "$line" 22 78 || cancel

  # Install, one node at a time, the UPS node first
  local order
  order="$UPS_NODE ${ipof[$UPS_NODE]}"
  for n in $NODES; do [[ ${n%%:*} == "$UPS_NODE" ]] || order+=$'\n'"${n%%:*} ${n#*:}"; done
  while read -r name ip <&3; do
    [[ $name == "$UPS_NODE" ]] && role=primary || role=secondary
    info "$name: installing Network UPS Tools..."
    if ! on_node "$name" "$ip" "if ! dpkg -s nut-client >/dev/null 2>&1 $([[ $role == primary ]] && echo "|| ! dpkg -s nut-server >/dev/null 2>&1"); then
        apt-get update -qq >/dev/null 2>&1
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nut-client $([[ $role == primary ]] && echo nut-server) >/dev/null || exit 1
      fi
      if [ ! -d /etc/nut/rad-original ]; then mkdir -p /etc/nut/rad-original && cp -a /etc/nut/*.conf /etc/nut/*.users /etc/nut/rad-original/ 2>/dev/null; fi
      true" </dev/null; then
      failed+=" $name"; warn "$name: couldn't install Network UPS Tools. Try 'apt install nut' there to see why."
      [[ $role == primary ]] && die "Nothing works without $UPS_NODE, so I stopped here."
      continue
    fi
    tmp=$(mktemp -d)
    write_node_files "$tmp" "$role"
    if ! tar -C "$tmp" -czf - etc usr | on_node "$name" "$ip" "tar -C / --no-same-owner --no-overwrite-dir -xzf - && { $(install_cmd "$role"); }"; then
      rm -rf "$tmp"
      failed+=" $name"; warn "$name: couldn't save the settings or start the UPS service."
      [[ $role == primary ]] && die "Nothing works without $UPS_NODE, so I stopped here."
      continue
    fi
    rm -rf "$tmp"
    if [[ $role == primary ]]; then
      if ups_answers "$name" "$ip" 30; then
        ok "$name: reading the UPS"
      else
        warn "$name can't read the UPS. Its log:"
        on_node "$name" "$ip" "journalctl -u 'nut-driver*' -u nut-server -n 15 --no-pager" </dev/null
        die "Check the USB cable is in $UPS_NODE, then run Set up again."
      fi
    elif ups_answers "$name" "$ip" 20; then
      ok "$name: listening to $UPS_NODE"
    else
      failed+=" $name"; warn "$name can't reach $UPS_NODE on port 3493. If the Proxmox firewall is on, allow TCP 3493 to $UPS_NODE."
    fi
  done 3<<<"$order"

  # Nodes that were on the UPS before but aren't now
  for n in $old_nodes; do
    [[ " $NODES " == *" ${n%%:*}:"* ]] && continue
    if on_node "${n%%:*}" "${n#*:}" "$(remove_cmd)" </dev/null; then ok "${n%%:*}: removed, since it isn't on the UPS any more"
    else warn "${n%%:*}: couldn't remove the old UPS settings there."; fi
  done

  # Every node should now be connected to the UPS node
  sleep 6
  local connected
  connected=$(clients)
  for n in $NODES; do
    [[ ${n%%:*} == "$UPS_NODE" || " $failed " == *" ${n%%:*} "* ]] && continue
    grep -qx "${n#*:}" <<<"$connected" || { warn "${n%%:*} hasn't connected yet. Status in this menu checks again."; }
  done
  echo
  [[ -z $failed ]] || warn "Run Set up again when these are ready:$failed"
  [[ $NAS == yes ]] && info "Now turn on the NAS side in DSM: see tools/ups-shutdown.md."
  info "To try it without pulling the plug, choose Fire drill from this menu."
}

status() {
  load_conf
  local vars charge runtime load watts nominal st connected name ip bad=0 others
  vars=$(upsc "ups@$SERVER_IP" 2>/dev/null) || die "Can't reach the UPS through $UPS_NODE ($SERVER_IP). Is $UPS_NODE on?"
  get() { awk -v k="$1:" '$1 == k { $1 = ""; sub(/^ /, ""); print }' <<<"$vars"; }
  st=$(get ups.status) charge=$(get battery.charge) runtime=$(get battery.runtime) load=$(get ups.load) nominal=$(get ups.realpower.nominal)
  charge=${charge%.*} runtime=${runtime%.*} load=${load%.*} nominal=${nominal%.*}
  echo
  info "UPS: $(get device.mfr) $(get device.model), read by $UPS_NODE"
  [[ -n $load && -n $nominal ]] && watts=" (about $((load * nominal / 100)) W)" || watts=""
  local line="battery ${charge:-?}%, about $((${runtime:-0} / 60)) minutes left at ${load:-?}% load$watts"
  case " $st " in
  *" FSD "*) warn "Shutting down right now (status $st)"; bad=1 ;;
  *" OB "*) warn "ON BATTERY: $line"; bad=1 ;;
  *" OL "*) ok "On wall power: $line" ;;
  *) warn "Status $st: $line"; bad=1 ;;
  esac
  [[ " $st " == *" RB "* ]] && { warn "The UPS says its battery needs replacing."; bad=1; }
  [[ " $st " == *" LB "* ]] && { warn "The battery is LOW."; bad=1; }

  connected=$(clients)
  echo
  while read -r name ip; do
    if [[ $name == "$UPS_NODE" ]]; then
      if on_node "$name" "$ip" "systemctl is-active -q nut-monitor.service" </dev/null; then ok "$name: reads the UPS and goes last"
      else warn "$name: its shutdown service isn't running"; bad=1; fi
    elif grep -qx "$ip" <<<"$connected"; then ok "$name: listening"
    else warn "$name: NOT listening, so it won't shut down safely"; bad=1; fi
  done < <(ups_nodes)
  others=$(grep -vxE "127\.0\.0\.1|::1|$(ups_nodes | awk '{ printf "%s%s", (NR > 1 ? "|" : ""), $2 }' | sed 's/\./\\./g')" <<<"$connected")
  if [[ $NAS == yes && -z $others ]]; then warn "The NAS isn't listening yet. See tools/ups-shutdown.md."; bad=1; fi
  [[ -n $others ]] && info "Also listening: $(echo $others)$([[ $NAS == yes ]] && echo " (your NAS?)")"

  echo
  case $TRIGGER in
  timer) info "Shuts down after $MINUTES min on battery, or sooner if the battery runs low" ;;
  percent) info "Shuts down when the battery drops to $PERCENT%" ;;
  low) info "Shuts down when the UPS says its battery is low" ;;
  esac
  if [[ $TRIGGER == timer && -n $runtime ]] && ((MINUTES * 60 + WAIT_MAX > runtime)); then
    warn "The battery may run out before shutdown finishes: $MINUTES min + up to $((WAIT_MAX / 60)) min to shut down, but about $((runtime / 60)) min left. Choose a shorter time in Set up."
    bad=1
  fi
  [[ -s $LOG ]] && { echo; info "Last entries in $LOG:"; tail -5 "$LOG"; }
  echo
  ((bad)) && warn "Something above needs a look." || ok "Ready for a power cut."
  return $bad
}

drill() {
  load_conf
  local id expires name ip failed="" nas_ips="" connected text waited done_nodes out
  connected=$(clients) || die "Can't reach the UPS through $UPS_NODE ($SERVER_IP). Is $UPS_NODE on?"
  nas_ips=$(grep -vxE "127\.0\.0\.1|::1|$(ups_nodes | awk '{ printf "%s%s", (NR > 1 ? "|" : ""), $2 }' | sed 's/\./\\./g')" <<<"$connected" | paste -sd' ')

  text="Fire drill: the UPS node sends the real \"shut down now\" signal, but every node only writes down what it would do. Nothing is turned off.\n\nIt takes about a minute."
  text+="\n\nOther devices that listen, such as the NAS$([[ -n $nas_ips ]] && echo " ($nas_ips)"), can't be told it's a drill. They're cut off from the UPS for that minute, so they don't shut down for real."
  wt --yesno "$text\n\nStart the drill?" 16 74 || cancel

  expires=$(($(date +%s) + 600))
  id=$(date +%H%M%S)
  # Every node must be in drill mode before the signal goes out
  while read -r name ip <&3; do
    out=$(on_node "$name" "$ip" "echo '$expires $id' >$FLAG && cat $FLAG" </dev/null)
    [[ $out == "$expires $id" ]] || failed+=" $name"
  done 3< <(ups_nodes)
  if [[ -n $failed ]]; then
    while read -r name ip <&3; do
      [[ " $failed " == *" $name "* ]] || on_node "$name" "$ip" "rm -f $FLAG" </dev/null
    done 3< <(ups_nodes)
    die "These nodes couldn't be put in drill mode, so I stopped before sending anything:$failed"
  fi
  ok "Every node is in drill mode."

  # Only the nodes may reach the UPS node during the drill. The restart drops everyone else.
  local rules="iptables -I INPUT -p tcp --dport 3493 -m comment --comment rad-ups-drill -j REJECT"
  for ip in 127.0.0.1 $(ups_nodes | awk '{ print $2 }'); do
    rules+=" && iptables -I INPUT -p tcp -s $ip --dport 3493 -m comment --comment rad-ups-drill -j ACCEPT"
  done
  on_node "$UPS_NODE" "$SERVER_IP" "$rules && systemctl restart nut-server.service" </dev/null || {
    drill_cleanup
    die "Couldn't cut the other devices off, so I stopped before sending anything."
  }
  ok "Other devices are cut off from the UPS for now."
  sleep 6

  info "Sending the shut down signal..."
  on_node "$UPS_NODE" "$SERVER_IP" "$FSD" </dev/null || { drill_cleanup; die "The signal didn't go out."; }

  # Wait for every node to report
  done_nodes=""
  for ((waited = 0; waited < 90; waited += 5)); do
    sleep 5
    done_nodes=""
    while read -r name ip <&3; do
      on_node "$name" "$ip" "grep -q 'DRILL $id: done' $LOG" </dev/null && done_nodes+=" $name"
    done 3< <(ups_nodes)
    [[ $(wc -w <<<"$done_nodes") -eq $(ups_nodes | wc -l) ]] && break
  done

  echo
  while read -r name ip <&3; do
    if [[ " $done_nodes " == *" $name "* ]]; then
      ok "$name got the signal:"
      on_node "$name" "$ip" "grep 'DRILL $id:' $LOG | grep -v ': done' | sed -E 's/^[0-9-]+ ([0-9:]+) DRILL [0-9]+:/    \1/'" </dev/null
    else
      warn "$name never reacted. Check it with Status."
    fi
  done 3< <(ups_nodes)

  echo
  info "Putting everything back to normal..."
  drill_cleanup
  sleep 8
  if upsc "ups@$SERVER_IP" ups.status 2>/dev/null | grep -q FSD; then
    warn "The UPS node still shows the shut down signal. Restart nut-server on $UPS_NODE."
  else
    ok "Back to normal."
  fi
  echo
  status
}

# Clears drill mode everywhere
drill_cleanup() {
  local name ip unblock
  unblock="iptables -S INPUT | grep -- '--comment rad-ups-drill' | sed 's/^-A /-D /' | while read -r r; do iptables \$r; done"
  # The UPS node first: clears the signal and the order to switch the UPS off
  on_node "$UPS_NODE" "$SERVER_IP" "rm -f $FLAG /etc/killpower; $unblock; systemctl restart nut-server.service; systemctl restart nut-monitor.service" </dev/null ||
    warn "$UPS_NODE: couldn't clean up. Run 'rm -f $FLAG /etc/killpower; systemctl restart nut-server nut-monitor' there."
  while read -r name ip <&3; do
    [[ $name == "$UPS_NODE" ]] && continue
    on_node "$name" "$ip" "rm -f $FLAG; systemctl restart nut-monitor.service" </dev/null ||
      warn "$name: couldn't clean up. Run 'rm -f $FLAG; systemctl restart nut-monitor' there."
  done 3< <(ups_nodes)
}

remove() {
  load_conf
  local name ip
  wt --yesno "Stop the automatic shutdown on every node?\n\nNodes will no longer shut down safely when the power goes out. Network UPS Tools stays installed, with its original settings." 12 70 || cancel
  while read -r name ip <&3; do
    if on_node "$name" "$ip" "$(remove_cmd)" </dev/null; then ok "$name: removed"
    else warn "$name: couldn't remove it. Is it on?"; fi
  done 3< <(ups_nodes)
}

[[ $EUID -eq 0 ]] || die "Run this as root."
[[ -f $PVE/storage.cfg ]] && command -v pvesh >/dev/null || die "Run this in a Proxmox node's shell, not inside a container."

case "${1:-}" in
setup | status | drill | remove) choice=$1 ;;
"") choice=$(wt --menu "Shut the cluster down safely when the power goes out" 15 70 4 \
  setup "Set up or change the automatic shutdown" \
  status "Check the UPS and that every node is listening" \
  drill "Fire drill: practice a power cut, nothing turns off" \
  remove "Stop the automatic shutdown") || cancel ;;
*) die "Use: setup, status, drill or remove" ;;
esac
case "$choice" in
setup) setup ;;
status) status ;;
drill) drill ;;
remove) remove ;;
esac
