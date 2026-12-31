#!/bin/bash
# Builds Spotted, puts it in Applications and opens it. Run it again after `git pull` to update.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
ID="com.lalexgap.spotted"
pkill -x Spotted || true
# macOS ties each permission to one exact build, and a build made here is a new one every time.
# An old grant would still show as on in System Settings without working, so start clean and let setup ask again.
tccutil reset Accessibility "$ID" >/dev/null || true
tccutil reset ScreenCapture "$ID" >/dev/null || true
defaults delete "$ID" setupSeen 2>/dev/null || true
rm -rf /Applications/Spotted.app
cp -R build/Spotted.app /Applications/
open /Applications/Spotted.app
echo "Spotted is in Applications and running. Look for the viewfinder in the menu bar."
