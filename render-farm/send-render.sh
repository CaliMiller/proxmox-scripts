#!/bin/bash
# Send an After Effects project from a Mac to the render worker.  Author: Cali (CaliMiller)  License: MIT
#
#   ./send-render.sh "/path/to/Collected Folder" "Comp Name" [mp4|mov]
#
# The folder is what File > Dependencies > Collect Files makes: one .aep plus its footage.
# First run asks where the render-farm folder is mounted and remembers it.
set -euo pipefail

CONF="$HOME/.render-farm"
die() { echo "Error: $*" >&2; exit 1; }

[[ $# -ge 2 && $# -le 3 ]] || { sed -n '4,7p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
src="${1%/}"; comp="$2"; format="${3:-mp4}"
[[ -d "$src" ]] || die "no such folder: $src"
[[ "$format" == mp4 || "$format" == mov ]] || die "the format must be mp4 or mov"
case "$comp" in *\"* | *$'\n'*) die "rename the comp so it has no quote marks in it" ;; esac

projects=()
for f in "$src"/*.aep; do [[ -f "$f" ]] && projects+=("$f"); done
[[ ${#projects[@]} -eq 1 ]] || die "expected one .aep in that folder, found ${#projects[@]}"

root="${RENDER_ROOT:-}"
[[ -z "$root" && -f "$CONF" ]] && root="$(cat "$CONF")"
if [[ -z "$root" ]]; then
  read -r -p "Where is the render-farm folder? (for example /Volumes/share/render-farm) " root
  [[ -d "$root" ]] || die "no such folder: $root. Connect to the NAS in Finder first."
  echo "$root" >"$CONF"
fi
[[ -d "$root" ]] || die "$root isn't there. Is the NAS connected? (Delete $CONF to choose again.)"
mkdir -p "$root/incoming"

# Sorts in the order sent, and is safe as a Windows folder name.
project="$(basename "${projects[0]}")"
safe="$(printf '%s' "${project%.aep}-$comp" | LC_ALL=C tr -cs 'A-Za-z0-9_-' '-' | cut -c1-60)"
safe="${safe#-}"; safe="${safe%-}"
job="$(date +%Y%m%d-%H%M%S)-${safe:-render}"

# Copy under a hidden name and rename at the end, so the worker never sees half a project.
tmp="$root/incoming/.$job"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp"
echo "Copying to the NAS..."
cp -R "$src/." "$tmp/"
printf 'project=%s\ncomp=%s\nformat=%s\n' "$project" "$comp" "$format" >"$tmp/job.txt"
mv "$tmp" "$root/incoming/$job"
trap - EXIT

tell() { command -v osascript >/dev/null && osascript -e "display notification \"$job\" with title \"$1\"" || true; }
echo "Sent $job. Waiting for the render; Ctrl+C stops waiting, not the render."
while true; do
  if [[ -d "$root/done/$job" ]]; then
    echo "Done: $root/done/$job/$job.$format"; tell "Render finished"; exit 0
  elif [[ -d "$root/failed/$job" ]]; then
    tail -n 15 "$root/failed/$job/render-log.txt" 2>/dev/null || true
    echo "Failed. Full log: $root/failed/$job/render-log.txt" >&2; tell "Render failed"; exit 1
  fi
  sleep "${POLL_SECONDS:-5}"
done
