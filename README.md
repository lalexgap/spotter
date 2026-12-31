# Spotted

A Mac menu bar app that finds a lost window. Press Control-Option-W and type an app's name or a window's title. The window lights up on whichever monitor it is on, and Return brings it forward.

To install it, run this in Terminal. It builds the app on your Mac, puts it in Applications and opens it, and setup walks you through the two permissions.

```sh
git clone https://github.com/lalexgap/whered-it-go && cd whered-it-go && ./install.sh
```

It needs macOS 14 or later and Xcode's Command Line Tools. To update, run `git pull && ./install.sh` in that folder. macOS ties a permission to one exact build, so each install clears both and setup asks for them again.

It also switches windows the way Command-Tab switches apps. Hold Option and press Tab to step through your windows, most recently used first, then let go to switch. With more windows open than fit on the screen, it shows the most recent. Shift goes backward, the arrow keys move around, and Escape cancels. Start typing to narrow it to the windows and browser tabs that match; the switcher then stays open until you press Return. A quick Option-Tab goes straight back to the window you used last, even on another desktop.

To use other shortcuts, choose Change Shortcut from the menu bar icon. The switcher's shortcut can also be turned off there, which leaves Option-Tab to other apps.

To have it running whenever you use your Mac, choose Open at Login from the same menu.

Two permissions make it better. Setup opens on first launch and walks through turning each one on, and Set Up in the menu bar icon reopens it:

- Accessibility, which macOS 27.3 calls System & App Protection Override, adds title search and jumps to one exact window. Without it, the app searches by app name and brings the whole app forward. It also finds browser tabs by title in Chrome, Firefox and Safari, and Return switches to the tab. Firefox only describes its tabs to assistive apps, so Spotted asks it to turn that support on.
- Screen Recording shows the selected window on top of everything while you choose, without moving it. It also makes titles on desktops you haven't visited searchable, and gives the switcher a picture of each window in place of its app's icon.

To build it without installing, run `./build.sh`, which makes `build/Spotted.app`. The icon is drawn by `make-icon.swift`; run `swift make-icon.swift` to rewrite `AppIcon.icns` after changing it.

The app uses undocumented macOS calls to recognize, picture and switch to minimized windows and windows on other desktops, so it can't ship on the Mac App Store.
