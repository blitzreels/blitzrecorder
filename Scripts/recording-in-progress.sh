#!/usr/bin/env bash
# Lists the recordings and exports a running BlitzRecorder is writing right now, one file per line.
# Exit 0 when something is being written, 1 when nothing is, 2 when it could not tell.
# Covers the installed app and the dev app, whichever version they are: it reads the files they hold open
# for writing.
set -uo pipefail

status=0
matches="$(pgrep -f '^/.*/BlitzRecorder[^/]*[.]app/Contents/MacOS/BlitzRecorder([[:space:]]|$)')" || status=$?
case "$status" in
  1) exit 1 ;;
  0) ;;
  *) exit 2 ;;
esac
pids=()
while IFS= read -r pid; do
  [[ -n "$pid" ]] && pids+=("$pid")
done <<<"$matches"
[[ ${#pids[@]} -gt 0 ]] || exit 2

listing="$(lsof -a -p "$(IFS=,; echo "${pids[*]}")" -Fpan 2>/dev/null)" || exit 2
for pid in "${pids[@]}"; do
  if kill -0 "$pid" 2>/dev/null && ! grep -qx "p$pid" <<<"$listing"; then
    echo "Could not read the open files of BlitzRecorder (pid $pid)." >&2
    exit 2
  fi
done

written="$(
  awk '
    /^a/ { access = substr($0, 2) }
    /^n/ {
      name = substr($0, 2)
      if (access ~ /[wu]/ && tolower(name) ~ /\.(mov|mp4|m4v|m4a|caf|wav|aac)$/) print name
    }
  ' <<<"$listing" | sort -u
)"
[[ -n "$written" ]] || exit 1
printf '%s\n' "$written"
