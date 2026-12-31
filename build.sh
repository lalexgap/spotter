#!/bin/bash
# Builds build/Spotter.app, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Spotter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/Spotter "$APP/Contents/MacOS/"
codesign --force --sign - "$APP"
echo "$APP"
