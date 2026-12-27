#!/bin/bash
# Builds Lantern and puts it in /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/apps.sh
app=build/Build/Products/Release/Lantern.app to=/Applications/Lantern.app
if [ -e "$to" ] && [ "$(defaults read "$to/Contents/Info" CFBundleIdentifier)" != com.jordanabdel.hub ]; then echo "$to is a different app. Not replacing it."; exit 1; fi
if pgrep -qf "^$to/Contents/MacOS/Lantern"; then echo "Lantern is open. Quit it, then run this again."; exit 1; fi
rm -rf "$to.new"
ditto "$app" "$to.new"
codesign --verify --deep --strict "$to.new"
rm -rf "$to"; mv "$to.new" "$to"
# macOS would otherwise offer the copy in the build folder as well.
ls=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for a in build/Build/Products/Release/*.app "$app/Contents/Library/LoginItems/"*.app; do "$ls" -u "$PWD/$a" 2>/dev/null || true; done
"$ls" -f -R "$to"
echo "Installed $to"
