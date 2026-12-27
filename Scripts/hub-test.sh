#!/bin/bash
# Drives the built Hub app with real key events: Scripts/hub-test.sh OUTDIR. Works on a throwaway clone of the test vault.
# The window opens behind everything else and never takes the keyboard.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$1"
if [ -e "$out" ] && [ ! -e "$out/.hub-test" ]; then echo "$out exists and wasn't made by this script. Pick another folder."; exit 2; fi
rm -rf "$out"; mkdir -p "$out/shots" "$out/s"; touch "$out/.hub-test"
cp -cR "${HUB_VAULT:-$HOME/Developer/HubData/TestVault}" "$out/v"
export HUB_SELFTEST="$out" HUB_SUPPORT="$out/s" HUB_VAULT="$out/v" HUB_START_HELPER=0
start() { .build/release/hubd > "$out/hubd.txt" 2>&1 & helper=$!; for _ in $(seq 150); do grep -q ready "$out/hubd.txt" && break; sleep 0.1; done; }
start; trap 'kill $helper' EXIT
build/Build/Products/Release/Lantern.app/Contents/MacOS/Lantern > "$out/log.txt" 2>&1 & pid=$!
for _ in $(seq 3000); do
  kill -0 $pid 2>/dev/null || break
  if [ -f "$out/ready" ]; then read -r name id < "$out/ready" || true; screencapture -x -o -l "$id" "$out/shots/$name.png" || echo "no picture of $name"; rm -f "$out/ready"; fi
  if [ -f "$out/helper" ]; then
    if [ "$(cat "$out/helper")" = stop ]; then kill $helper; wait $helper 2>/dev/null || true; else start; fi
    rm -f "$out/helper"
  fi
  sleep 0.1
done
if kill $pid 2>/dev/null; then echo "FAIL Hub was still open after 5 minutes" | tee -a "$out/report.txt"; fi
after() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fi >> "$out/report.txt"; }
echo >> "$out/report.txt"
after "Quitting saves the description" 'grep -q "Typed just before quitting" "$out/v/$(cat "$out/quit")"'
after "Quitting keeps an unposted comment as a draft" 'sqlite3 -readonly "$(find "$out/s" -name local.sqlite | head -1)" .dump | grep -q "Unposted words"'
cat "$out/report.txt"; ! grep -q FAIL "$out/report.txt"
