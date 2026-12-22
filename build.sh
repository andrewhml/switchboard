#!/bin/bash
# Builds "Switchboard.app" into ~/Applications. Safe to run again.
# macOS ties its permission to control Rex to the app's signature. Set SIGN_IDENTITY to one of your
# code signing identities to keep that permission across rebuilds.
set -euo pipefail
cd "$(dirname "$0")"

app="${APP_DIR:-$HOME/Applications}/Switchboard.app"
swift build -c release --product switchboard
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp lua/*.lua "$app/Contents/Resources/"
# A running copy keeps its old file, because this swaps in a new one.
cp "$(swift build -c release --show-bin-path)/switchboard" "$app/Contents/MacOS/switchboard.new"
mv -f "$app/Contents/MacOS/switchboard.new" "$app/Contents/MacOS/switchboard"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $app"
