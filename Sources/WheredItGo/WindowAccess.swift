import AppKit
import ApplicationServices

// Undocumented. The public API has no way to match an accessibility element to a window ID,
// or to bring forward a window that is on another desktop.
@_silgen_name("_AXUIElementGetWindow")
private func windowID(of element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
@_silgen_name("GetProcessForPID")
private func findProcess(_ pid: pid_t, _ process: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
private typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
private let setFrontProcess: SetFrontProcess? = {
    guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
          let symbol = dlsym(skyLight, "_SLPSSetFrontProcessWithOptions") else { return nil }
    return unsafeBitCast(symbol, to: SetFrontProcess.self)
}()

/// What the Accessibility permission adds: window titles and control of one exact window.
/// macOS 27.3 calls the permission System & App Protection Override.
enum WindowAccess {
    struct Entry {
        let element: AXUIElement
        let title: String?
    }

    static var isAllowed: Bool { AXIsProcessTrusted() }

    static func request() {
        // Asking lists the app in System Settings. macOS 27.3 shows no prompt, so open the page too.
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// An app's own list leaves out windows on other desktops, so keep the ones seen earlier.
    private static var known: [CGWindowID: AXUIElement] = [:]

    static func entries(for windows: [FoundWindow]) -> [CGWindowID: Entry] {
        guard isAllowed else { return [:] }
        let apps = Array(Dictionary(grouping: windows, by: \.app.processIdentifier))
        let remembered = known
        let lock = NSLock()
        var entries: [CGWindowID: Entry] = [:]
        // In parallel with a short timeout, so one frozen app can't hold up the finder.
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let (pid, windows) = apps[index]
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let listed = value(kAXWindowsAttribute, of: app) as? [AXUIElement] else { return }
            var elements: [CGWindowID: AXUIElement] = [:]
            for window in windows { elements[window.id] = remembered[window.id] }
            for element in listed {
                var id: CGWindowID = 0
                if windowID(of: element, &id) == .success { elements[id] = element }
            }
            for (id, element) in elements {
                let title = value(kAXTitleAttribute, of: element) as? String
                lock.withLock { entries[id] = Entry(element: element, title: title) }
            }
        }
        let open = Set(windows.map(\.id))
        known = known.filter { open.contains($0.key) }.merging(entries.mapValues(\.element)) { _, new in new }
        return entries
    }

    static func bringForward(_ window: FoundWindow) {
        if window.place == .hidden { window.app.unhide() }
        if let element = window.element, window.place == .minimized {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        var process = ProcessSerialNumber()
        let userGenerated: UInt32 = 0x200
        if findProcess(window.app.processIdentifier, &process) != noErr
            || setFrontProcess?(&process, window.id, userGenerated) != .success {
            window.app.activate()
        }
        if let element = window.element {
            AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value
    }
}
