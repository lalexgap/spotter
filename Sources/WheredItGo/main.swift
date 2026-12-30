import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let hotKey = HotKey()
    private let findItem = NSMenuItem(title: "Find a Window", action: #selector(findWindow), keyEquivalent: "")
    private lazy var search = SearchPanel()
    private let setup = Setup()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "Where'd It Go")
        let menu = NSMenu()
        findItem.target = self
        menu.addItem(findItem)
        menu.addItem(withTitle: "Change Shortcut…", action: #selector(changeShortcut), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Set Up…", action: #selector(showSetup), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Where'd It Go", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.delegate = self
        statusItem.menu = menu
        useShortcut(.saved)

        // Windows can only be read while their desktop is showing, so read them on each visit.
        _ = WindowList.current()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in _ = WindowList.current() }

        if !Setup.wasSeen { showSetup() }
    }

    /// Opening the app again also opens the finder.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        findWindow()
        return false
    }

    @objc func findWindow() {
        search.toggle()
        setup.finderOpened()
    }

    @objc func showSetup() { setup.show() }

    /// Another app may have let go of the shortcut since it was last asked for.
    func menuWillOpen(_ menu: NSMenu) { useShortcut(.saved) }

    @objc func changeShortcut() {
        // Released while asking, so pressing the current shortcut doesn't open the finder.
        hotKey.unregister()
        let previous = Shortcut.saved
        guard let chosen = ShortcutPrompt.run(current: previous) else {
            useShortcut(previous)
            return
        }
        if useShortcut(chosen) {
            Shortcut.saved = chosen
        } else {
            useShortcut(previous)
            let alert = NSAlert()
            alert.messageText = "\(chosen.label) is taken"
            alert.informativeText = "Another app or macOS is using it. Your shortcut is still \(previous.label)."
            _ = alert.runTakingKeys()
        }
    }

    @discardableResult
    private func useShortcut(_ shortcut: Shortcut) -> Bool {
        let registered = hotKey.register(shortcut)
        findItem.title = "Find a Window (\(shortcut.label)\(registered ? "" : " is taken"))"
        setup.shortcut = (shortcut.label, !registered)
        return registered
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
