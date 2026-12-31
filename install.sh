#!/bin/bash
# Builds Spotter, puts it in Applications and opens it. Run it again after `git pull` to update.
set -euo pipefail
cd "$(dirname "$0")"
ID="com.lalexgap.spotter"
APP="/Applications/Spotter.app"
id_of() { defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null || true; }
# Another developer's app has this name too, and this script must not replace it.
if [ -d "$APP" ] && [ "$(id_of "$APP")" != "$ID" ]; then
    echo "A different app named Spotter is in Applications. Move or rename it, then run this again." >&2
    exit 1
fi
./build.sh
# Copied in beside the installed app first, so a copy that fails leaves that one alone.
rm -rf "$APP.new"
cp -R build/Spotter.app "$APP.new"
# Found by where it runs from, not by name, so that the other Spotter is left running.
HERE=$(printf '%s' "$PWD" | sed 's/[][\.*^$+?(){}|]/\\&/g')
RUNNING="^($APP|$HERE/build/Spotter.app)/"
pkill -f "$RUNNING" || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$RUNNING" >/dev/null || break; sleep 0.3; done
pkill -9 -f "$RUNNING" || true
rm -rf "$APP"
mv "$APP.new" "$APP"
# The app was called Spotted before it was released. This takes its place and keeps its shortcuts.
OLD_ID="com.lalexgap.spotted"
OLD_APP="/Applications/Spotted.app"
if [ "$(id_of "$OLD_APP")" = "$OLD_ID" ]; then
    pkill -9 -x Spotted || true
    if defaults read "$OLD_ID" >/dev/null 2>&1 && defaults export "$OLD_ID" - | defaults import "$ID" -; then
        defaults delete "$OLD_ID" 2>/dev/null || true
    fi
    tccutil reset All "$OLD_ID" >/dev/null 2>&1 || true
    rm -rf "$OLD_APP" || true
    echo "Spotter takes over from Spotted. If Spotted opened at login, choose Open at Login again from Spotter's menu."
fi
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
