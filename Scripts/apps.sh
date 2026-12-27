#!/bin/bash
# Builds Lantern.app, without running the tests. It lands in build/Build/Products/Release.
set -euo pipefail
cd "$(dirname "$0")/.."
# Without Apps/signing.local (LANTERN_SIGN and LANTERN_TEAM) the app is signed for this Mac only.
[ ! -f Apps/signing.local ] || . Apps/signing.local
export LANTERN_SIGN="${LANTERN_SIGN:--}" LANTERN_TEAM="${LANTERN_TEAM:-}"
swift build -c release 2>&1 | tail -1
rm -rf Apps/Hub.xcodeproj
xcodegen generate --quiet --spec Apps/project.yml
mkdir -p build && touch build/.metadata_never_index
xcodebuild -quiet -project Apps/Lantern.xcodeproj -scheme Lantern -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
