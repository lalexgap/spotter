#!/bin/bash
# Builds Spotter, puts it in Applications and opens it. Run it again after `git pull` to update.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
ID="com.lalexgap.spotter"
APP="/Applications/Spotter.app"
# Copied in beside the installed app first, so a copy that fails leaves that one alone.
rm -rf "$APP.new"
cp -R build/Spotter.app "$APP.new"
pkill -x Spotter || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Spotter >/dev/null || break; sleep 0.3; done
pkill -9 -x Spotter || true
rm -rf "$APP"
# The app was called Spotted before it was released. This takes its place and keeps its shortcuts.
if [ -d /Applications/Spotted.app ]; then
    pkill -9 -x Spotted || true
    defaults read "$ID" >/dev/null 2>&1 || defaults export com.lalexgap.spotted - | defaults import "$ID" - || true
    defaults delete com.lalexgap.spotted 2>/dev/null || true
    tccutil reset All com.lalexgap.spotted >/dev/null 2>&1 || true
    rm -rf /Applications/Spotted.app
fi
mv "$APP.new" "$APP"
# macOS ties each permission to one exact build, and a build made here is a new one every time.
# An old grant would still show as on in System Settings without working, so start clean and let setup ask again.
# tccutil only clears an app macOS has on record, hence the registering first.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
for permission in Accessibility ScreenCapture; do
    tccutil reset "$permission" "$ID" >/dev/null 2>&1 ||
        echo "Couldn't clear an old permission. If Spotter shows as allowed in System Settings but setup says it isn't, remove it from that list and add it again."
done
defaults delete "$ID" setupSeen 2>/dev/null || true
open "$APP" || { sleep 2; open "$APP"; }
echo "Spotter is in Applications and running. Look for the viewfinder in the menu bar."
