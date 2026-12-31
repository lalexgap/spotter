import AppKit
import Carbon.HIToolbox

/// A key combination the user can choose.
struct Shortcut: Codable {
    let keyCode: UInt16
    let modifiers: UInt
    /// The key as shown to the user, such as "W" or "Space".
    let key: String

    static let find = Shortcut(keyCode: UInt16(kVK_ANSI_W),
                               modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue, key: "W")
    static let switchWindows = Shortcut(keyCode: UInt16(kVK_Tab), modifiers: NSEvent.ModifierFlags.option.rawValue, key: "Tab")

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
        let named = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "Tab", kVK_Delete: "⌫",
                     kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                     kVK_Escape: "⎋", kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
                     kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
                     kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
                     kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
        guard let key = named[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased(),
              !key.isEmpty else { return nil }
        self.init(keyCode: event.keyCode, modifiers: flags.rawValue, key: key)
    }
}

/// Registers a shortcut with macOS and runs an action when it is pressed. Carbon hot keys need no permission.
final class HotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static let handler: Void = {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            HotKey.actions[pressed.id]?()
            return noErr
        }, 1, &event, nil, nil)
    }()

    private let id: UInt32
    private var reference: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        Self.handler
        id = UInt32(Self.actions.count + 1)
        Self.actions[id] = action
    }

    /// False when macOS refuses the combination or another app holds it for itself alone.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        let carbon: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        let modifiers = carbon.filter { shortcut.flags.contains($0.0) }.reduce(0) { $0 | $1.1 }
        func request(_ options: Int) -> Bool {
            unregister()
            return RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(modifiers), EventHotKeyID(signature: 0x5350_4F54, id: id),
                                       GetApplicationEventTarget(), OptionBits(options), &reference) == noErr
        }
        // When another app holds the combination for itself alone, an ordinary request succeeds but the key
        // never arrives. Only a request to hold it alone fails, so ask that way first, then share it.
        return request(kEventHotKeyExclusive) && request(0)
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
    }
}

/// Asks for a new shortcut. The answer is nil if the user cancels, and holds nil if they want no shortcut.
enum ShortcutPrompt {
    static func run(for command: String, current: Shortcut?, canTurnOff: Bool) -> Shortcut?? {
        let alert = NSAlert()
        alert.messageText = "Press a new shortcut for \(command)"
        alert.informativeText = "Include Control, Option or Command. If nothing happens when you press it, another app is using it."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if canTurnOff, current != nil { alert.addButton(withTitle: "Turn Off Shortcut") }
        let shown = NSTextField(labelWithString: current?.label ?? "Off")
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
        switch alert.runTakingKeys() {
        case .alertFirstButtonReturn: return .some(chosen)
        case .alertThirdButtonReturn: return .some(nil)
        default: return nil
        }
    }
}

extension NSAlert {
    /// macOS often refuses to make a menu bar app active, and an ordinary alert then never gets key presses.
    func runTakingKeys() -> NSApplication.ModalResponse {
        window.styleMask.insert(.nonactivatingPanel)
        return runModal()
    }
}
