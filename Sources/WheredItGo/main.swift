import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private lazy var search = SearchPanel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem.button?.image = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "Where'd It Go")
        let menu = NSMenu()
        let find = menu.addItem(withTitle: "Find a Window", action: #selector(findWindow), keyEquivalent: "f")
        find.keyEquivalentModifierMask = [.control, .option]
        find.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Where'd It Go", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        registerHotKey()

        // Windows can only be read while their desktop is showing, so read them on each visit.
        _ = WindowList.current()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in _ = WindowList.current() }
    }

    /// Opening the app again also opens the finder.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        findWindow()
        return false
    }

    @objc func findWindow() { search.toggle() }

    /// Control-Option-F. Carbon hot keys need no permission.
    private func registerHotKey() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            (NSApp.delegate as? AppDelegate)?.findWindow()
            return noErr
        }, 1, &event, nil, nil)
        var hotKey: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_F), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: 0x5749_474F, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Control-Option-F is taken by another app (\(status))") }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
