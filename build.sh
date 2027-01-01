#!/bin/bash
# Builds build/Spotter.app, signed ad hoc: there is no Apple Developer ID behind it.
# --universal builds for Apple silicon and Intel, as the release download is. That needs Xcode, not only its Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
ARCHS=""
[ "${1:-}" = "--universal" ] && ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS
APP="build/Spotter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp AppIcon.icns "$APP/Contents/Resources/"
cp "$(swift build -c release $ARCHS --show-bin-path)/Spotter" "$APP/Contents/MacOS/"
codesign --force --sign - "$APP"
echo "$APP"
