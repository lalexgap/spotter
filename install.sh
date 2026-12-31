#!/bin/bash
# Builds Spotted, puts it in Applications and opens it. Run it again after `git pull` to update.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
ID="com.lalexgap.spotted"
APP="/Applications/Spotted.app"
# Copied in beside the installed app first, so a copy that fails leaves that one alone.
rm -rf "$APP.new"
cp -R build/Spotted.app "$APP.new"
pkill -x Spotted || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Spotted >/dev/null || break; sleep 0.3; done
pkill -9 -x Spotted || true
rm -rf "$APP"
mv "$APP.new" "$APP"
# macOS ties each permission to one exact build, and a build made here is a new one every time.
# An old grant would still show as on in System Settings without working, so start clean and let setup ask again.
# tccutil only clears an app macOS has on record, hence the registering first.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
for permission in Accessibility ScreenCapture; do
    tccutil reset "$permission" "$ID" >/dev/null 2>&1 ||
        echo "Couldn't clear an old permission. If Spotted shows as allowed in System Settings but setup says it isn't, remove it from that list and add it again."
done
defaults delete "$ID" setupSeen 2>/dev/null || true
open "$APP" || { sleep 2; open "$APP"; }
echo "Spotted is in Applications and running. Look for the viewfinder in the menu bar."
