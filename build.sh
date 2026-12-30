#!/bin/bash
# Builds build/Window Radar.app, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Window Radar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
cp .build/release/WindowRadar "$APP/Contents/MacOS/"
codesign --force --sign - "$APP"
echo "$APP"
