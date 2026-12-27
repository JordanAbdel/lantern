#!/bin/bash
# Release build and tests.
set -euo pipefail
cd "$(dirname "$0")/.."
# Testable release builds let tests reach internal code.
swift test -c release -Xswiftc -enable-testing --scratch-path .build/tests
Scripts/apps.sh
