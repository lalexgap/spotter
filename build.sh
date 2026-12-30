#!/bin/bash
# Builds build/Where'd It Go.app, signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Where'd It Go.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
cp .build/release/WheredItGo "$APP/Contents/MacOS/"
codesign --force --sign - "$APP"
echo "$APP"
