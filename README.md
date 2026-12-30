# Where'd It Go

A Mac menu bar app that finds a lost window. Press Control-Option-W and type an app's name or a window's title. The window lights up on whichever monitor it is on, and Return brings it forward. To use another shortcut, choose Change Shortcut from the menu bar icon.

Searching titles and jumping to one exact window need the Accessibility permission, which macOS 27.3 calls System & App Protection Override. Without it, the app searches by app name and brings the whole app forward. Titles on another desktop become searchable once you have visited that desktop while the app is running.

Run `./build.sh` to build `build/Where'd It Go.app`. It needs macOS 14 or later and Xcode's command line tools.

The app uses undocumented macOS calls to recognize minimized windows and windows on other desktops, so it can't ship on the Mac App Store.
