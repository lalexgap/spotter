import AppKit
import ApplicationServices

// Undocumented. The public API has no way to match an accessibility element to a window ID,
// or to bring forward a window that is on another desktop.
@_silgen_name("_AXUIElementGetWindow")
private func windowID(of element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
@_silgen_name("GetProcessForPID")
private func findProcess(_ pid: pid_t, _ process: UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
private typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
private typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
private let setFrontProcess = dlsym(skyLight, "_SLPSSetFrontProcessWithOptions").map { unsafeBitCast($0, to: SetFrontProcess.self) }
private let postEvent = dlsym(skyLight, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: PostEvent.self) }

/// What the Accessibility permission adds: window titles and control of one exact window.
/// macOS 27.3 calls the permission System & App Protection Override.
enum WindowAccess {
    struct Entry {
        let element: AXUIElement
        let title: String?
        /// Nil when the app didn't say.
        let isMinimized: Bool?
        let tabs: [FoundWindow.Tab]
    }

    /// Tab strips are read only in these apps, matched by the start of the bundle ID, to keep opening the finder fast.
    private static let browsers = ["com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
                                   "com.apple.Safari", "org.mozilla."]
    private static var askedForTabs: Set<pid_t> = []

    static var isAllowed: Bool { AXIsProcessTrusted() }

    static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Lists the app in System Settings. Before macOS 27.3 it also shows an alert, the first time.
    static func request() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }

    /// An app's own list leaves out windows on other desktops, except its main one, so keep any seen earlier.
    private static var known: [CGWindowID: AXUIElement] = [:]

    /// Also says which apps answered, because a frozen app's windows are still real.
    static func entries(for windows: [FoundWindow]) -> (entries: [CGWindowID: Entry], answered: Set<pid_t>) {
        guard isAllowed else { return ([:], []) }
        let apps = Array(Dictionary(grouping: windows, by: \.app.processIdentifier))
        let remembered = known
        let lock = NSLock()
        var entries: [CGWindowID: Entry] = [:]
        var answered: Set<pid_t> = []
        // In parallel with a short timeout, so one frozen app can't hold up the finder.
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let (pid, windows) = apps[index]
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            let bundleID = windows.first?.app.bundleIdentifier ?? ""
            if bundleID.hasPrefix("org.mozilla."), lock.withLock({ askedForTabs.insert(pid).inserted }) {
                // Firefox describes its tabs only once a screen reader shows up, which setting this announces.
                // It answers "not implemented" and has them ready a moment later.
                AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            let isBrowser = browsers.contains { bundleID.hasPrefix($0) }
            guard let listed = value(kAXWindowsAttribute, of: app) as? [AXUIElement] else { return }
            _ = lock.withLock { answered.insert(pid) }
            var elements = mainWindow(of: app)
            for window in windows where elements[window.id] == nil { elements[window.id] = remembered[window.id] }
            for element in listed {
                var id: CGWindowID = 0
                if windowID(of: element, &id) == .success { elements[id] = element }
            }
            for (id, element) in elements {
                let title = value(kAXTitleAttribute, of: element) as? String
                let isMinimized = value(kAXMinimizedAttribute, of: element) as? Bool
                let tabs = isBrowser ? backgroundTabs(of: element) : []
                lock.withLock { entries[id] = Entry(element: element, title: title, isMinimized: isMinimized, tabs: tabs) }
            }
        }
        let open = Set(windows.map(\.id))
        known = known.filter { open.contains($0.key) }.merging(entries.mapValues(\.element)) { _, new in new }
        return (entries, answered)
    }

    static func bringForward(_ window: FoundWindow) {
        if let tab = window.tab { AXUIElementPerformAction(tab, kAXPressAction as CFString) }
        if window.app.isHidden { window.app.unhide() }
        if let element = window.element, window.place == .minimized {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        var process = ProcessSerialNumber()
        let userGenerated: UInt32 = 0x200
        if findProcess(window.app.processIdentifier, &process) != noErr
            || setFrontProcess?(&process, window.id, userGenerated) != .success {
            window.app.activate()
        }
        makeKey(window.id, in: &process)
        if let element = window.element {
            raise(element)
        } else {
            raiseOnceMain(window, tries: 5)
        }
    }

    /// Focusing a window can make it the app's main window, which gives it an element. Apps take a moment to do that.
    private static func raiseOnceMain(_ window: FoundWindow, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let app = AXUIElementCreateApplication(window.app.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 0.3)
            if let element = mainWindow(of: app)[window.id] {
                raise(element)
            } else if tries > 1 {
                raiseOnceMain(window, tries: tries - 1)
            } else if window.place != .visible, let url = window.app.bundleURL {
                // What a Dock click does: goes to the app, if not to this exact window.
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    private static func raise(_ element: AXUIElement) {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    /// Tab buttons sit a few levels into a window, at a depth and under a parent that differ by browser,
    /// so this takes the first level that has any. Web pages are skipped: they are large and hold no browser tabs.
    private static func backgroundTabs(of window: AXUIElement) -> [FoundWindow.Tab] {
        var level = [(element: window, parent: 0)]
        for _ in 0...8 where !level.isEmpty && level.count <= 300 {
            var buttons: [(element: AXUIElement, parent: Int)] = [], next: [(element: AXUIElement, parent: Int)] = []
            for (index, (element, parent)) in level.enumerated() {
                let found = values([kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute], of: element)
                if found[1] as? String == "AXTabButton" {
                    buttons.append((element, parent))
                } else if found[0] as? String != "AXWebArea" {
                    next += (found[2] as? [AXUIElement] ?? []).map { ($0, index) }
                }
            }
            // A full-screen Chrome window holds its tab strip more than once, so keep one parent's buttons.
            if let strip = buttons.first?.parent {
                return buttons.filter { $0.parent == strip }.compactMap { button, _ in
                    let found = values([kAXTitleAttribute, kAXValueAttribute], of: button)
                    // The selected tab is what the window shows, so the window's own row covers it.
                    guard var title = found[0] as? String, found[1] as? Bool != true else { return nil }
                    // Chrome adds a tab's memory use to its name, in English at least.
                    title = title.replacingOccurrences(of: #" - (High m|M)emory usage - [^-]*$"#, with: "", options: .regularExpression)
                    return title.isEmpty ? nil : FoundWindow.Tab(title: title, element: button)
                }
            }
            level = next
        }
        return []
    }

    private static func mainWindow(of app: AXUIElement) -> [CGWindowID: AXUIElement] {
        var id: CGWindowID = 0
        guard let main = value(kAXMainWindowAttribute, of: app), CFGetTypeID(main) == AXUIElementGetTypeID(),
              windowID(of: main as! AXUIElement, &id) == .success else { return [:] }
        return [id: main as! AXUIElement]
    }

    /// Sends the window the press and release that macOS sends when it is clicked into focus.
    private static func makeKey(_ id: CGWindowID, in process: inout ProcessSerialNumber) {
        var event = [UInt8](repeating: 0, count: 0xf8)
        event[0x04] = 0xf8
        event[0x3a] = 0x10
        withUnsafeBytes(of: id) { event.replaceSubrange(0x3c..<0x40, with: $0) }
        event.replaceSubrange(0x20..<0x30, with: repeatElement(0xff, count: 0x10))
        for phase: UInt8 in [1, 2] {
            event[0x08] = phase
            _ = postEvent?(&process, &event)
        }
    }

    /// Several attributes in one round trip. A missing one comes back as something that is neither text nor a list.
    private static func values(_ attributes: [String], of element: AXUIElement) -> [AnyObject?] {
        var values: CFArray?
        AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
        return values as? [AnyObject] ?? attributes.map { _ in nil }
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value
    }
}
