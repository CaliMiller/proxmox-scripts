#!/usr/bin/env bash
# Author: Cali (CaliMiller)
# License: MIT
#
# Sets up automatic backups to a NAS for a whole Proxmox cluster:
#   1. a Proxmox backup job per node for every VM and container, new ones
#      included, with start times spread out so the NAS isn't hit all at once
#   2. a small archive of each node's own settings, which Proxmox doesn't back up
#
# Run it on one node:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/tools/nas-backup.sh)"

set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

JOB="rad-nas-backup"
PVE="${RAD_PVE_DIR:-/etc/pve}"
WORKER="/usr/local/bin/rad-host-backup"
CONF="/etc/rad-host-backup.conf"
UNIT="/etc/systemd/system/rad-host-backup"
TITLE="NAS Backup"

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
    echo "$(hostname -s) 1 127.0.0.1"
  fi
}

# One setting of one section of a Proxmox config file: cfg_get <file> <section id> <key>
cfg_get() {
  awk -v id="$2" -v key="$3" '
    /^[^[:space:]#]/ { on = ($2 == id); next }
    on && $1 == key { $1 = ""; sub(/^ /, ""); print; exit }' "$1" 2>/dev/null
}

# Every backup job made by this script. Older versions made one job for all nodes.
jobs() { awk -v j="$JOB" '$1 == "vzdump:" && ($2 == j || index($2, j "-") == 1) { print $2 }' "$PVE/jobs.cfg" 2>/dev/null; }
# A setting that is the same in all of them: job_get <key>
job_get() { cfg_get "$PVE/jobs.cfg" "$(jobs | head -1)" "$1"; }

# Start time for the Nth node: slot <weekly|daily> <day> <HH:MM> <minutes later>
slot() {
  local days=(mon tue wed thu fri sat sun) i h=${3%:*} m=${3#*:} mins
  mins=$((10#$h * 60 + 10#$m + $4))
  if [[ $1 == weekly ]]; then
    for i in "${!days[@]}"; do [[ ${days[i]} == "$2" ]] && break; done
    printf '%s ' "${days[(i + mins / 1440) % 7]}"
  fi
  printf '%02d:%02d\n' $((mins / 60 % 24)) $((mins % 60))
}

nas_storages() { awk '/^(cifs|nfs):/ { sub(":", "", $1); print $2, $1 }' "$PVE/storage.cfg"; }

storage_path() {
  local p
  p=$(cfg_get "$PVE/storage.cfg" "$1" path)
  echo "${p:-/mnt/pve/$1}"
}

# "vmid|node|kind|name|GiB|flags" for every guest. Snapshot sections are ignored.
guests() {
  local f kind node id
  for f in "$PVE"/nodes/*/qemu-server/*.conf "$PVE"/nodes/*/lxc/*.conf; do
    [[ -f "$f" ]] || continue
    id=$(basename "$f" .conf)
    node=$(basename "$(dirname "$(dirname "$f")")")
    [[ "$f" == */lxc/* ]] && kind=CT || kind=VM
    awk -v id="$id" -v node="$node" -v kind="$kind" '
      /^\[/ { exit }
      /^(name|hostname):/ { name = $2 }
      /^hostpci[0-9]+:/ { flags = flags "gpu," }
      kind == "VM" && /^(scsi|sata|ide|virtio)[0-9]+:/ && !/media=cdrom/ && !/backup=0/ {
        if ($2 ~ /^\/dev\//) flags = flags "disk,"
        add($0)
      }
      kind == "CT" && /^rootfs:/ { add($0) }
      kind == "CT" && /^mp[0-9]+:/ {
        if (/backup=1/) add($0); else if ($2 !~ /^\//) flags = flags "mp,"
      }
      function add(line,  n, u) {
        if (match(line, /size=[0-9.]+[KMGT]?/)) {
          n = substr(line, RSTART + 5, RLENGTH - 5); u = substr(n, length(n)); n += 0
          total += (u == "T" ? n * 1024 : u == "M" ? n / 1024 : u == "K" ? n / 1048576 : u == "G" ? n : n / 1073741824)
        }
      }
      END { printf "%s|%s|%s|%s|%d|%s\n", id, node, kind, (name == "" ? "unnamed" : name), total + 0.5, flags }' "$f"
  done | sort -n
}

# Run something on a node, the way Proxmox itself connects: on_node <name> <ip> <command>
on_node() {
  local name=$1 ip=$2 known="$PVE/nodes/$1/ssh_known_hosts" opts=()
  shift 2
  if [[ "$name" == "$(hostname -s)" ]]; then bash -c "$*"; return; fi
  [[ -f "$known" ]] && opts=(-o "UserKnownHostsFile=$known" -o GlobalKnownHostsFile=none)
  ssh -o BatchMode=yes -o ConnectTimeout=8 -o "HostKeyAlias=$name" "${opts[@]}" "root@$ip" "$*"
}

# ---------- the part that lives on every node ----------

write_node_files() {
  local root=$1 storage=$2 keep=$3 calendar=$4
  mkdir -p "$root/usr/local/bin" "$root/etc/systemd/system"
  printf 'STORAGE=%s\nKEEP=%s\n' "$storage" "$keep" >"$root$CONF"

  cat >"$root$WORKER" <<'WORKER_EOF'
#!/usr/bin/env bash
# Saves this Proxmox node's own settings to the NAS. Installed by nas-backup.sh.
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
. /etc/rad-host-backup.conf

fail() { echo "FAILED: $*" >&2; exit 1; }

# This also mounts the NAS if it isn't mounted yet
pvesm status --storage "$STORAGE" 2>/dev/null | awk -v s="$STORAGE" '$1 == s && $3 == "active" { f = 1 } END { exit !f }' ||
  fail "NAS storage '$STORAGE' is not available"
base=$(awk -v id="$STORAGE" '/^[^[:space:]#]/ { on = ($2 == id) } on && $1 == "path" { print $2; exit }' /etc/pve/storage.cfg)
base=${base:-/mnt/pve/$STORAGE}
# Never fill the node's own disk by writing to an empty mount folder
mountpoint -q "$base" || fail "$base is not mounted"

node=$(hostname -s)
dest="$base/host-backups/$node"
mkdir -p "$dest" || fail "can't create $dest"
tmp=$(mktemp -d /var/tmp/rad-host-backup.XXXXXX) || fail "can't make a temporary folder"
out="$dest/$node-$(date +%Y_%m_%d-%H_%M_%S).tar.gz"
trap 'rm -rf "$tmp"; rm -f "$out.partial"' EXIT

mkdir "$tmp/node-info"
{
  pveversion -v
  echo; ip address
  echo; cat /etc/network/interfaces
  echo; lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,SERIAL
  echo; pvesm status
  echo; pct list
  echo; qm list
} >"$tmp/node-info/summary.txt" 2>&1
apt-mark showmanual >"$tmp/node-info/packages.txt" 2>/dev/null
command -v sqlite3 >/dev/null && [ -f /var/lib/pve-cluster/config.db ] &&
  sqlite3 /var/lib/pve-cluster/config.db ".backup '$tmp/node-info/config.db'"

paths=()
for p in etc root usr/local var/spool/cron; do [ -e "/$p" ] && paths+=("$p"); done
tar -czf "$out.partial" --exclude='etc/pve/.*' --exclude='root/.cache' --exclude='*.iso' --exclude='*.img' --exclude='*.qcow2' \
  -C / "${paths[@]}" -C "$tmp" node-info 2>"$tmp/tar.log"
rc=$?
# 1 only means that a file changed while it was being read
[ "$rc" -le 1 ] || { tail -5 "$tmp/tar.log" >&2; fail "could not create the archive"; }
tar -tzf "$out.partial" >"$tmp/list" 2>/dev/null && grep -qx 'etc/pve/storage.cfg' "$tmp/list" ||
  fail "the finished archive could not be read back"
mv "$out.partial" "$out" || fail "could not save $out"

# File names sort by date, so everything but the newest few can go
find "$dest" -maxdepth 1 -name "$node-*.tar.gz" | sort | head -n "-$KEEP" | while IFS= read -r old; do rm -f "$old"; done
echo "Saved $out ($(du -h "$out" | cut -f1))"
WORKER_EOF
  chmod 755 "$root$WORKER"

  cat >"$root$UNIT.service" <<UNIT_EOF
[Unit]
Description=Back up this Proxmox node's settings to the NAS
Wants=network-online.target
After=network-online.target pve-cluster.service

[Service]
Type=oneshot
ExecStart=$WORKER
UNIT_EOF
  cat >"$root$UNIT.timer" <<UNIT_EOF
[Unit]
Description=Schedule for rad-host-backup

[Timer]
OnCalendar=$calendar
RandomizedDelaySec=5min
Persistent=true

[Install]
WantedBy=timers.target
UNIT_EOF
}

# ---------- menu actions ----------

setup() {
  local list=() id type storage content limited every day="" time gap calendar plan="" n=0 id_ keep monthly line skip_sel skip
  while read -r id type; do list+=("$id" "$type share"); done < <(nas_storages)
  ((${#list[@]})) || die "Proxmox has no NAS storage yet. Add it under Datacenter > Storage > Add > SMB/CIFS, then run this again."
  storage=$(wt --menu "Where should the backups go?" 14 60 5 "${list[@]}") || cancel

  every=$(wt --menu "How often?" 12 60 2 weekly "Once a week (recommended)" daily "Every day (uses much more space)") || cancel
  if [[ $every == weekly ]]; then
    day=$(wt --default-item sat --menu "Which day?" 16 60 7 \
      mon Monday tue Tuesday wed Wednesday thu Thursday fri Friday sat Saturday sun Sunday) || cancel
  fi
  while :; do
    time=$(wt --inputbox "What time? Use 24-hour time.\n\n20:00 on Saturday finishes before most Sunday maintenance." 12 60 "20:00") || cancel
    [[ $time =~ ^([01]?[0-9]|2[0-3]):[0-5][0-9]$ ]] && break
    wt --msgbox "That isn't a time like 20:00." 8 50 || true
  done
  calendar="$time"
  [[ $every == weekly ]] && calendar="$day $time"

  gap=$(wt --default-item 60 --menu "Take turns, so the nodes don't all use the NAS at once?\n\nEach node starts this long after the one before it:" 16 66 5 \
    30 "30 minutes" 60 "1 hour (recommended)" 120 "2 hours" 180 "3 hours" 0 "No, start all of them together") || cancel
  while read -r node _; do
    plan+="\n  $node: $(slot "$every" "$day" "$time" $((n * gap)))"
    n=$((n + 1))
  done < <(nodes)

  while :; do
    keep=$(wt --inputbox "How many recent backups of each one should be kept?" 10 60 "$([[ $every == weekly ]] && echo 4 || echo 7)") || cancel
    [[ $keep =~ ^[1-9][0-9]?$ ]] && break
  done
  while :; do
    monthly=$(wt --inputbox "And how many older monthly ones? (0 for none)" 10 60 "2") || cancel
    [[ $monthly =~ ^[0-9]$|^1[0-2]$ ]] && break
  done

  # Guests to leave out. A VM on a whole physical drive starts ticked, because all of the drive would be copied.
  local items=() vmid node kind name gib flags note total=0 mps="" old
  old=",$(job_get exclude),"
  while IFS='|' read -r vmid node kind name gib flags; do
    note=""
    [[ $flags == *gpu* ]] && note=" [GPU/PCI]"
    [[ $flags == *disk* ]] && note+=" [physical drive]"
    [[ $flags == *mp* ]] && mps+=" $vmid"
    local state=OFF
    if [[ $old != ",," ]]; then [[ $old == *",$vmid,"* ]] && state=ON; elif [[ $flags == *disk* ]]; then state=ON; fi
    items+=("$vmid" "$name on $node, ${gib}G$note" "$state")
  done < <(guests)
  ((${#items[@]})) || die "No VMs or containers found."
  skip_sel=$(wt --separate-output --checklist \
    "Everything gets backed up, including guests you add later.\nTick only what should be SKIPPED (space bar).\n\nVMs on a whole physical drive start ticked." 24 76 13 "${items[@]}") || cancel
  skip=$(echo "$skip_sel" | tr -d '"' | grep -E '^[0-9]+$' | paste -sd, -)

  while IFS='|' read -r vmid node kind name gib flags; do
    [[ ",$skip," == *",$vmid,"* ]] || total=$((total + gib))
  done < <(guests)
  line="Save to:  $storage\nWhen:     $every$plan\nKeep:     $keep recent"
  ((monthly)) && line+=" + $monthly monthly"
  line+="\nSkip:     ${skip:-nothing}\nDisks:    ${total}G in all (each backup is smaller: empty space is skipped and the rest compressed)"
  [[ -n $mps ]] && line+="\n\nExtra storage volumes in these containers are NOT included unless you tick Backup on the volume:$mps"
  content=$(cfg_get "$PVE/storage.cfg" "$storage" content)
  [[ ",$content," == *",backup,"* ]] || line+="\n\nThis will also allow backups on '$storage'."
  limited=$(cfg_get "$PVE/storage.cfg" "$storage" nodes)
  [[ -z $limited ]] || line+="\n\n'$storage' is limited to: $limited. This will open it to every node."
  wt --yesno "$line\n\nSet this up?" 24 76 || cancel

  if [[ ",$content," != *",backup,"* ]]; then
    pvesm set "$storage" --content "${content:+$content,}backup" || die "Couldn't allow backups on $storage."
  fi
  if [[ -n $limited ]]; then pvesm set "$storage" --delete nodes || die "Couldn't open $storage to every node."; fi

  local common=(--storage "$storage" --all 1 --mode snapshot --compress zstd --enabled 1
    --repeat-missed 1 --prune-backups "keep-last=$keep$( ((monthly)) && echo ",keep-monthly=$monthly")"
    --notes-template '{{guestname}} on {{node}}' --comment "Set up by nas-backup.sh")
  local args made=" "
  n=0
  while read -r node _ <&3; do
    id_="$JOB-$node"
    args=(--node "$node" --schedule "$(slot "$every" "$day" "$time" $((n * gap)))" "${common[@]}")
    [[ -n $skip ]] && args+=(--exclude "$skip")
    if jobs | grep -x "$id_" >/dev/null; then
      [[ -z $skip && -n $(cfg_get "$PVE/jobs.cfg" "$id_" exclude) ]] && args+=(--delete exclude)
      pvesh set "/cluster/backup/$id_" "${args[@]}" || die "Couldn't change the backup job for $node."
    else
      pvesh create /cluster/backup --id "$id_" "${args[@]}" || die "Couldn't create the backup job for $node."
    fi
    made+="$id_ "
    n=$((n + 1))
  done 3< <(nodes)
  # Only now that the new jobs exist: drop the old all-in-one job, and jobs for nodes that are gone
  for id_ in $(jobs); do
    [[ $made == *" $id_ "* ]] || pvesh delete "/cluster/backup/$id_" || die "Couldn't remove the old job $id_, so some guests may be backed up twice."
  done
  ok "Backup jobs saved. You can see them under Datacenter > Backup."

  local tmp online ip failed=""
  tmp=$(mktemp -d)
  write_node_files "$tmp" "$storage" "$keep" "$([[ $every == weekly ]] && echo "${day^} *-*-* $time:00" || echo "*-*-* $time:00")"
  while read -r node online ip <&3; do
    if [[ $online != 1 ]]; then failed+=" $node"; warn "$node is offline, so its settings backup wasn't installed."; continue; fi
    if tar -C "$tmp" -czf - usr etc | on_node "$node" "$ip" "tar -C / --no-same-owner --no-overwrite-dir -xzf - && systemctl daemon-reload && systemctl enable -q rad-host-backup.timer && systemctl restart rad-host-backup.timer"; then
      if on_node "$node" "$ip" "$WORKER" </dev/null; then ok "$node: settings backup installed and tested."
      else failed+=" $node"; warn "$node: installed, but its first backup failed. The reason is above."; fi
    else
      failed+=" $node"; warn "$node: couldn't install the settings backup."
    fi
  done 3< <(nodes)
  rm -rf "$tmp"
  [[ -z $failed ]] || warn "Run Set up again when these are ready:$failed"
  echo
  info "The first full backup starts at: $calendar. To start one now, choose run from this menu."
}

run_now() {
  local storage prune skip node online ip cmd=""
  storage=$(job_get storage)
  [[ -n $storage ]] || die "Set it up first."
  prune=$(job_get prune-backups)
  skip=$(job_get exclude)
  wt --yesno "Back up every VM and container now, one node at a time?\n\nThis can take hours. It keeps going if you close this window." 12 70 || cancel
  while read -r node online ip; do
    [[ $online == 1 ]] || { warn "$node is offline and will be missed."; continue; }
    cmd+="pvesh create /nodes/$node/vzdump --all 1 --storage $storage --mode snapshot --compress zstd${skip:+ --exclude $skip}${prune:+ --prune-backups $prune} --notes-template '{{guestname}} on {{node}}'; "
  done < <(nodes)
  systemctl reset-failed rad-backup-now 2>/dev/null
  systemd-run -q --unit=rad-backup-now bash -c "$cmd" || die "Couldn't start it. Is one already running?"
  ok "Started. Watch it under Tasks at the bottom of the Proxmox page. When it's done, choose status here."
}

# Newest file's age in days, from the date in its name. Empty if there is none.
age_days() {
  local newest stamp
  newest=$(cat)
  [[ -n $newest ]] || return 0
  stamp=$(grep -oE '[0-9]{4}_[0-9]{2}_[0-9]{2}' <<<"$newest" | sort | tail -1)
  echo $((($(date +%s) - $(date -d "${stamp//_/-}" +%s)) / 86400))
}

status() {
  local id storage base schedule skip limit bad=0 vmid node kind name gib flags type age online ip
  storage=$(job_get storage)
  [[ -n $storage ]] || die "Not set up yet."
  schedule=$(job_get schedule)
  skip=$(job_get exclude)
  base=$(storage_path "$storage")
  pvesm status --storage "$storage" >/dev/null 2>&1
  mountpoint -q "$base" || die "The NAS isn't mounted at $base, so backups can't run."
  [[ $schedule =~ ^[a-z]{3}\  ]] && limit=8 || limit=2
  echo; info "NAS: $storage, $(df -h --output=avail "$base" | tail -1 | tr -d ' ') free"
  for id in $(jobs); do
    node=$(cfg_get "$PVE/jobs.cfg" "$id" node)
    if [[ $(cfg_get "$PVE/jobs.cfg" "$id" enabled) == 0 ]]; then warn "The backup job for ${node:-every node} is turned OFF."; bad=1
    else info "${node:-every node}: $(cfg_get "$PVE/jobs.cfg" "$id" schedule)"; fi
  done
  while read -r node _; do
    jobs | grep -xE "$JOB(-$node)?" >/dev/null || { warn "$node has NO BACKUP JOB. Run Set up again."; bad=1; }
  done < <(nodes)
  echo
  while IFS='|' read -r vmid node kind name gib flags; do
    if [[ ",$skip," == *",$vmid,"* ]]; then echo "        $vmid $name: skipped on purpose"; continue; fi
    [[ $kind == CT ]] && type=lxc || type=qemu
    age=$(find "$base/dump" -maxdepth 1 -name "vzdump-$type-$vmid-*" \( -name '*.zst' -o -name '*.gz' -o -name '*.lzo' -o -name '*.vma' -o -name '*.tar' \) 2>/dev/null | age_days)
    if [[ -z $age ]]; then warn "$vmid $name: NO BACKUP"; bad=1
    elif ((age > limit)); then warn "$vmid $name: last backup was $age days ago"; bad=1
    else ok "$vmid $name: $age days ago"; fi
  done < <(guests)
  while read -r node online ip; do
    age=$(find "$base/host-backups/$node" -name "$node-*.tar.gz" 2>/dev/null | age_days)
    if [[ -z $age ]]; then warn "$node settings: NO BACKUP"; bad=1
    elif ((age > limit)); then warn "$node settings: last backup was $age days ago"; bad=1
    else ok "$node settings: $age days ago"; fi
  done < <(nodes)
  echo
  if ((bad)); then warn "Something above needs a look."; else ok "Everything is backed up."; fi
  return $bad
}

remove() {
  local id node online ip
  wt --yesno "Stop the automatic backups?\n\nBackups already on the NAS are kept." 10 60 || cancel
  for id in $(jobs); do pvesh delete "/cluster/backup/$id" || die "Couldn't remove the backup job $id."; done
  while read -r node online ip <&3; do
    [[ $online == 1 ]] || { warn "$node is offline, so it wasn't cleaned up."; continue; }
    on_node "$node" "$ip" "systemctl disable -q --now rad-host-backup.timer; rm -f $WORKER $CONF $UNIT.service $UNIT.timer; systemctl daemon-reload" </dev/null
  done 3< <(nodes)
  ok "Automatic backups removed. Files on the NAS were kept."
}

[[ $EUID -eq 0 ]] || die "Run this as root."
[[ -f $PVE/storage.cfg ]] && command -v pvesh >/dev/null || die "Run this in a Proxmox node's shell, not inside a container."

case "${1:-}" in
setup | run | status | remove) choice=$1 ;;
"") choice=$(wt --menu "Back up the whole cluster to the NAS" 15 66 4 \
  setup "Set up or change automatic backups" \
  run "Run a full backup now" \
  status "Check that everything is backed up" \
  remove "Stop automatic backups") || cancel ;;
*) die "Use: setup, run, status or remove" ;;
esac
case "$choice" in
setup) setup ;;
run) run_now ;;
status) status ;;
remove) remove ;;
esac
