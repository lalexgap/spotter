#!/bin/bash
# Builds build/Spotted.app, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Spotted.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/Spotted "$APP/Contents/MacOS/"
codesign --force --sign - "$APP"
echo "$APP"
