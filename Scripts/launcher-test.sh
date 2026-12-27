#!/bin/bash
# Drives the built Launcher with real key events: Scripts/launcher-test.sh OUTDIR "step|step". Uses its own support folder,
# never the real clipboard. The panel appears on screen, so it refuses to run while someone is using the Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$1"; rm -rf "$out/shots"; mkdir -p "$out/shots" "$out/s"
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ && !n++{print int($NF/1e9)}')
[ "${HUB_QUIET:-}" = 1 ] || [ "$idle" -ge 30 ] || { echo "The Mac is in use ($idle s idle). Not taking the keyboard."; exit 2; }
export HUB_SELFTEST="$out" HUB_STEPS="${2:-}" HUB_SUPPORT="$out/s" HUB_VAULT="${HUB_VAULT:-$HOME/Developer/HubData/TestVault}"
export HUB_START_HELPER=0
if [ "${HUB_NO_HELPER:-}" != 1 ]; then .build/release/hubd > "$out/hubd.txt" 2>&1 & helper=$!; trap 'kill $helper' EXIT; for _ in $(seq 100); do grep -q ready "$out/hubd.txt" && break; sleep 0.1; done; fi
if [ -n "${HUB_SEED:-}" ]; then while IFS= read -r line; do printf '%s\n' "$line" | nc -U -w 1 "$out/s/hubd.sock" > /dev/null; done < "$HUB_SEED"; fi
rm -f "$out/ready" "$out/report.txt"
"build/Build/Products/Release/Lantern Launcher.app/Contents/MacOS/Lantern Launcher" > "$out/log.txt" 2>&1 & pid=$!
while kill -0 $pid 2>/dev/null; do
  if [ -f "$out/ready" ]; then read -r name id < "$out/ready" || true; screencapture -x -o -l "$id" "$out/shots/$name.png" || echo "no picture of $name"; rm -f "$out/ready"; fi
  sleep 0.1
done
cat "$out/report.txt"
