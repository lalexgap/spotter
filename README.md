# Spotter

See every open window on your Mac, and where it is.

![The switcher on a laptop, and the selected window lit up on a second monitor](docs/spotter.jpg)

Spotter is a free Mac menu bar app for when a window has gone missing. Press a shortcut for a picture of every open window, type a few letters of an app's name, a window's title or a browser tab's title, and the window you want lights up on whichever monitor it is on. Return brings it forward.

It also steps through windows the way Command-Tab steps through apps, including minimized windows and windows on other desktops.

## Install

Spotter is built on your own Mac from this repository. Run this in Terminal:

```sh
git clone https://github.com/lalexgap/spotter && cd spotter && ./install.sh
```

The script builds the app, puts it in Applications and opens it. Setup then walks you through the two permissions. Look for the viewfinder in the menu bar.

You need macOS 14 or later and Xcode's Command Line Tools. If the tools are missing, run `xcode-select --install` first.

### Or download the built app

Without the tools, this fetches the app from the [latest release](https://github.com/lalexgap/spotter/releases/latest), puts it in Applications and opens it:

```sh
D=$(mktemp -d) && curl -fsSL https://github.com/lalexgap/spotter/releases/latest/download/Spotter.zip -o "$D/Spotter.zip" && ditto -x -k "$D/Spotter.zip" "$D" && mv "$D/Spotter.app" /Applications/ && open /Applications/Spotter.app
```

It needs an administrator account, and it stops with an error from `mv` if an app named Spotter is already in Applications.

Spotter isn't signed with an Apple Developer ID. If you download the zip in a browser instead, unzip it and move Spotter to Applications. macOS then refuses to open it the first time. Click Done on the warning, open System Settings, choose Privacy & Security, scroll to Security, click Open Anyway, and enter your Mac password. The Terminal command skips all that.

## Use it

| Press | To |
| --- | --- |
| Option-Tab, held | Step through windows, most recently used first. Let go to switch |
| Option-Tab, tapped | Go straight back to the window you used last, even on another desktop |
| Option-Shift-Tab | Step backward |
| Control-Option-W | Open the switcher and type to find a window or a browser tab |
| Arrow keys | Move around the grid |
| Return, or a click | Switch to the selected window or tab |
| Escape | Close without switching |

You can also start typing while you hold Option. The switcher then stays open until you choose a window or press Escape.

![Typing "swift" finds a Chrome window and one of its tabs, and lights the window up](docs/search.jpg)

To use other shortcuts, choose Change Shortcut from the menu bar icon. Option-Tab can be turned off there, which leaves it to other apps. To have Spotter running whenever you use your Mac, choose Open at Login from the same menu.

## Permissions

Spotter works without any permission, but only just: it finds windows by app name and brings the whole app forward. Two permissions make it useful. Setup opens on first launch and shows the clicks for each, and Set Up in the menu reopens it.

| Permission | What it adds |
| --- | --- |
| Accessibility, which macOS 27.3 calls System & App Protection Override | Search by window title, switching to one exact window, and browser tabs in Chrome, Firefox and Safari |
| Screen Recording | A picture of each window in place of its app's icon, the selected window shown on top of whatever covers it, and search by window title, including on desktops you haven't visited |

Firefox only describes its tabs to assistive apps, so Spotter asks it to turn that support on.

## Privacy

Spotter makes no network connections. The pictures of your windows are held in memory while Spotter runs, so the next opening is quick, and are never written to disk. The only things it saves are your shortcuts and whether setup has been shown.

## Update and uninstall

To update, run `git pull && ./install.sh` in the folder you cloned. macOS ties a permission to one exact build, so each install clears both permissions and setup asks for them again.

If you installed the download, quit Spotter from its menu and run these, which clear the old permissions and make setup open again:

```sh
tccutil reset All com.lalexgap.spotter
defaults delete com.lalexgap.spotter setupSeen
```

Then delete Spotter from Applications and run the download command again.

To uninstall, turn off Open at Login, quit Spotter from its menu, and run these to clear its permissions and what it saved:

```sh
tccutil reset All com.lalexgap.spotter
defaults delete com.lalexgap.spotter
```

Then delete Spotter from Applications, and the folder you cloned.

## Limits

- It is built and tested on macOS 27.3 on Apple silicon, and its main features were checked on macOS 26.7 and 15.8. macOS 14 and Intel Macs should work but are untried.
- It uses undocumented macOS calls to recognize, picture and switch to minimized windows and windows on other desktops. A macOS update could break it, and it can't ship on the Mac App Store.
- Windows of apps that live only in the menu bar, and very small windows, are not listed.
- Windows merged into native macOS tabs, as in Finder or Terminal, are found only by the tab that is showing.
- Without Screen Recording, titles on another desktop become searchable once you have visited that desktop while Spotter is running.
- Browser tabs are read in Chrome, Firefox and Safari. Brave, Edge and Chromium should work but are untried. Arc's tabs are not read, though its windows are still found.

## Build from source

`./build.sh` makes `build/Spotter.app` without installing it, and `./build.sh --universal` makes the release download, which runs on Apple silicon and Intel and needs Xcode to build. GitHub Actions builds each release's `Spotter.zip` from its tag. It is a Swift package with no dependencies and no Xcode project. The icon is drawn by `make-icon.swift`; run `swift make-icon.swift` to rewrite `AppIcon.icns` after changing it.

## License

MIT. See [LICENSE](LICENSE). Credit for code that came from elsewhere is in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
