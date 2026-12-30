import AppKit
import Carbon.HIToolbox

/// The key combination that opens the finder, saved between launches.
struct Shortcut: Codable {
    let keyCode: UInt16
    let modifiers: UInt
    /// The key as shown to the user, such as "W" or "Space".
    let key: String

    static let standard = Shortcut(keyCode: UInt16(kVK_ANSI_W),
                                   modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "W")

    static var saved: Shortcut {
        get {
            UserDefaults.standard.data(forKey: "shortcut")
                .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? standard
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var label: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { flags.contains($0.0) }.map(\.1).joined() + key
    }
}

extension Shortcut {
    /// Nil unless the combination includes Control, Option or Command, so it can't block normal typing.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.isDisjoint(with: [.control, .option, .command]) else { return nil }
        let named = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
                     kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        guard let key = named[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased(),
              !key.isEmpty else { return nil }
        self.init(keyCode: event.keyCode, modifiers: flags.rawValue, key: key)
    }
}

/// Registers the shortcut with macOS. Carbon hot keys need no permission.
final class HotKey {
    private var reference: EventHotKeyRef?

    init() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            (NSApp.delegate as? AppDelegate)?.findWindow()
            return noErr
        }, 1, &event, nil, nil)
    }

    /// False when macOS refuses the combination.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        unregister()
        let carbon: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        let modifiers = carbon.filter { shortcut.flags.contains($0.0) }.reduce(0) { $0 | $1.1 }
        return RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(modifiers), EventHotKeyID(signature: 0x5749_474F, id: 1),
                                   GetApplicationEventTarget(), 0, &reference) == noErr
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
}

/// Asks for a new shortcut and returns the one pressed, or nil if the user cancels.
enum ShortcutPrompt {
    static func run(current: Shortcut) -> Shortcut? {
        let alert = NSAlert()
        alert.messageText = "Press a new shortcut"
        alert.informativeText = "Include Control, Option or Command. If nothing happens when you press it, another app is using it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let shown = NSTextField(labelWithString: current.label)
        shown.font = .systemFont(ofSize: 28, weight: .medium)
        shown.alignment = .center
        shown.frame = NSRect(x: 0, y: 0, width: 230, height: 40)
        alert.accessoryView = shown

        var chosen = current
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let shortcut = Shortcut(event) else { return event }
            chosen = shortcut
            shown.stringValue = shortcut.label
            return nil
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        return alert.runTakingKeys() == .alertFirstButtonReturn ? chosen : nil
    }
}

extension NSAlert {
    /// macOS often refuses to make a menu bar app active, and an ordinary alert then never gets key presses.
    func runTakingKeys() -> NSApplication.ModalResponse {
        window.styleMask.insert(.nonactivatingPanel)
        return runModal()
    }
}
