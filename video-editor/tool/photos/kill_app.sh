#!/usr/bin/env bash
# Stops the REAL app by force while it saves marks, several times, and
# checks each time that the last good save opens and that the photos are
# the same, byte for byte and in their changed time. (Linux; the same saving
# code is stopped by force on Windows and Macs in photo_safety_test.dart.)
#
#   tool/photos/kill_app.sh [times]
set -euo pipefail
cd "$(dirname "$0")/../.."
times=${1:-5}
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export CLIPFORGE_SRC="$PWD" PHOTOS_KILL="$root" LIBGL_ALWAYS_SOFTWARE=1
flutter build linux --debug --no-pub -t integration_test/photos_kill_test.dart >/dev/null
app=build/linux/x64/debug/bundle/clipforge
seal() { (cd "$root/shoot" && find . -type f -printf '%p %s %T@ ' -exec sha256sum {} \; | sort); }
before=""
run() { xvfb-run -a -s "-screen 0 1280x800x24" "$app" >"$root/log.txt" 2>&1; }
for i in $(seq 1 "$times"); do
  rm -f "$root/ready.txt"
  run & holder=$!
  for _ in $(seq 1 300); do [ -s "$root/ready.txt" ] && break; sleep 0.1; done
  [ -s "$root/ready.txt" ] || { echo "the app did not get ready"; cat "$root/log.txt"; exit 1; }
  [ -n "$before" ] || before=$(seal)
  sleep "$((RANDOM % 3 + 1)).$((RANDOM % 1000))"
  kill -9 "$(cat "$root/ready.txt")"
  wait "$holder" 2>/dev/null || true
  grep PHOTOS: "$root/log.txt" || true
done
rm -f "$root/ready.txt"
PHOTOS_KILL_CHECK=1 run & holder=$!
for _ in $(seq 1 300); do [ -s "$root/ready.txt" ] && break; sleep 0.1; done
grep PHOTOS: "$root/log.txt"
grep -q 'EXCEPTION\|TestFailure' "$root/log.txt" && { cat "$root/log.txt"; exit 1; }
kill "$(cat "$root/ready.txt")" || true
wait "$holder" 2>/dev/null || true
[ "$before" = "$(seal)" ] || { echo "PHOTOS CHANGED"; exit 1; }
echo "stopped by force $times times: every save opened, the photos are the same"
