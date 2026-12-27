#!/bin/bash
# Section 8 measurements on the generated test vault, release build.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product HubBench 2>&1 | tail -1
HUB_VAULT="${HUB_VAULT:-$HOME/Developer/HubData/TestVault}" .build/release/HubBench "$@"
