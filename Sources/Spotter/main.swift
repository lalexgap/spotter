import AppKit
import ServiceManagement

/// Something the menu and a shortcut both start. The shortcut is saved between launches.
private final class Command {
    let title: String
    let item = NSMenuItem()
    let hotKey: HotKey
    private let savedAs: String
    private let standard: Shortcut

    init(_ title: String, savedAs: String, standard: Shortcut, action: @escaping () -> Void) {
        self.title = title
        self.savedAs = savedAs
        self.standard = standard
        hotKey = HotKey(action: action)
    }

    /// Nil when the user turned it off, which is saved as empty data to tell it from never having chosen.
    var shortcut: Shortcut? {
        get {
            let saved = UserDefaults.standard.data(forKey: savedAs)
            if saved?.isEmpty == true { return nil }
            return saved.flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? standard
        }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: savedAs) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var find = Command("Find a Window", savedAs: "shortcut", standard: .find) { [weak self] in self?.findWindow() }
    private lazy var switching = Command("Switch Windows", savedAs: "switchShortcut", standard: .switchWindows) { [weak self] in
        self?.stepSwitcher(1)
    }
    /// The switching shortcut with Shift added, which steps backward.
    private lazy var back = HotKey { [weak self] in self?.stepSwitcher(-1) }
    private let switcher = Switcher()
    private let setup = Setup()
    private let atLogin = NSMenuItem(title: "Open at Login", action: #selector(toggleAtLogin), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.image = NSImage(systemSymbolName: "dot.viewfinder", accessibilityDescription: "Spotter")
        let menu = NSMenu()
        find.item.action = #selector(findWindow)
        switching.item.action = #selector(switchWindows)
        let change = NSMenuItem(title: "Change Shortcut", action: nil, keyEquivalent: "")
        change.submenu = NSMenu()
        for command in [find, switching] {
            command.item.target = self
            menu.addItem(command.item)
            let item = change.submenu!.addItem(withTitle: "\(command.title)…", action: #selector(changeShortcut), keyEquivalent: "")
            item.target = self
            item.representedObject = command
            use(command.shortcut, for: command)
        }
        menu.addItem(change)
        atLogin.target = self
        menu.addItem(atLogin)
        menu.addItem(withTitle: "Set Up…", action: #selector(showSetup), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Spotter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.delegate = self
        statusItem.menu = menu

        // Windows can only be read while their desktop is showing, so read them on each visit.
        _ = WindowList.current()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in _ = WindowList.current() }

        if !Setup.wasSeen { showSetup() }
    }

    /// Opening the app again also opens the switcher.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        findWindow()
        return false
    }

    /// With no key held, the switcher stays open to type in until a window is chosen.
    @objc func findWindow() {
        switcher.toggle()
        setup.shortcutTried()
    }

    @objc private func switchWindows() {
        switcher.step(1)
        setup.shortcutTried()
    }

    private func stepSwitcher(_ by: Int) {
        switcher.step(by, holding: switching.shortcut?.flags.intersection([.control, .option, .command]) ?? [])
        setup.shortcutTried()
    }

    @objc func showSetup() { setup.show() }

    /// Another app may have let go of a shortcut since it was last asked for.
    func menuWillOpen(_ menu: NSMenu) {
        for command in [find, switching] { use(command.shortcut, for: command) }
        // Read each time, because it can also be turned off in System Settings.
        atLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleAtLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: break
            default: try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            _ = alert.runTakingKeys()
        }
        // Once the user stops the app from running in the background in System Settings, only they can allow it again there.
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func changeFindShortcut() { change(find) }

    @objc private func changeShortcut(_ sender: NSMenuItem) {
        if let command = sender.representedObject as? Command { change(command) }
    }

    private func change(_ command: Command) {
        // All released while asking, so pressing one types it instead of running it.
        for each in [find, switching] { each.hotKey.unregister() }
        back.unregister()
        let previous = command.shortcut
        // Only the one for stepping can be turned off. The one for finding is what setup teaches.
        let answer = ShortcutPrompt.run(current: previous, canTurnOff: command === switching)
        // The others first, so choosing one of theirs counts as taken.
        for other in [find, switching] where other !== command { use(other.shortcut, for: other) }
        guard let chosen = answer else {
            use(previous, for: command)
            return
        }
        if use(chosen, for: command) {
            command.shortcut = chosen
        } else {
            use(previous, for: command)
            let alert = NSAlert()
            alert.messageText = "\(chosen?.label ?? "") is taken"
            alert.informativeText = "Something else is using it. Your shortcut is still \(previous?.label ?? "off")."
            _ = alert.runTakingKeys()
        }
    }

    @discardableResult
    private func use(_ shortcut: Shortcut?, for command: Command) -> Bool {
        // Let go of first, so the backward shortcut never stands in the way of one the user chose.
        back.unregister()
        var registered = true
        if let shortcut { registered = command.hotKey.register(shortcut) } else { command.hotKey.unregister() }
        command.item.title = command.title + (shortcut.map { " (\($0.label)\(registered ? "" : " is taken"))" } ?? "")
        if command === find, let shortcut { setup.shortcut = (shortcut.label, !registered) }
        // Setup teaches the one for stepping only while pressing it works.
        if command === switching { setup.stepShortcut = registered ? shortcut?.label : nil }

        let (finding, stepping) = command === find ? (shortcut, switching.shortcut) : (find.shortcut, shortcut)
        guard let stepping else { return registered }
        let backward = Shortcut(keyCode: stepping.keyCode, modifiers: stepping.modifiers | NSEvent.ModifierFlags.shift.rawValue,
                                key: stepping.key)
        // No backward shortcut when Shift is already part of the switching one, or when the one for finding is that combination.
        if backward.modifiers != stepping.modifiers,
           finding?.keyCode != backward.keyCode || finding?.modifiers != backward.modifiers {
            back.register(backward)
        }
        return registered
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
