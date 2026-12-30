# Where'd It Go

A Mac menu bar app that finds a lost window. Press Control-Option-F and type an app's name. Its window lights up on whichever monitor it is on, and Return brings it forward.

Run `./build.sh` to build `build/Where'd It Go.app`. It needs macOS 14 or later and Xcode's command line tools.

The app uses undocumented macOS calls to recognize minimized windows and windows on other desktops, so it can't ship on the Mac App Store.
