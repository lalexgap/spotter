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
        /// False for the odd windows apps keep, such as Chrome's preview of a tab.
        let isStandard: Bool
        let tabs: [FoundWindow.Tab]
    }

    /// Tab strips are read only in these apps, matched by the start of the bundle ID, to keep opening the switcher fast.
    private static let browsers = chromiums + ["com.apple.Safari"] + firefoxes
    private static let chromiums = ["com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac"]
    private static let firefoxes = ["org.mozilla.firefox", "org.mozilla.nightly"]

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
        // Set on the system-wide element, the timeout holds for every element of every app,
        // so a slow app costs the switcher this long at most per question.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        let apps = Array(Dictionary(grouping: windows, by: \.app.processIdentifier))
        let remembered = known
        let lock = NSLock()
        var entries: [CGWindowID: Entry] = [:]
        var answered: Set<pid_t> = []
        // In parallel with a short timeout, so one frozen app can't hold up the switcher.
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let (pid, windows) = apps[index]
            let app = AXUIElementCreateApplication(pid)
            let bundleID = windows.first?.app.bundleIdentifier ?? ""
            let isBrowser = browsers.contains { bundleID.hasPrefix($0) }
            guard let listed = value(kAXWindowsAttribute, of: app) as? [AXUIElement] else { return }
            _ = lock.withLock { answered.insert(pid) }
            if firefoxes.contains(where: bundleID.hasPrefix) {
                // Firefox describes its tabs only once something asks for its role. Asked each time, because Firefox
                // stops again when a window manager turns AXEnhancedUserInterface off. From Firefox 162 this leaves
                // that flag alone; older ones turn it on themselves, and ESR 115 doesn't answer to this at all.
                _ = value(kAXRoleAttribute, of: app)
            }
            var elements = mainWindow(of: app)
            for window in windows where elements[window.id] == nil { elements[window.id] = remembered[window.id] }
            for element in listed {
                var id: CGWindowID = 0
                if windowID(of: element, &id) == .success { elements[id] = element }
            }
            // A browser that answers slowly, though within its patience, still can't hold the switcher up for long.
            let deadline = Date().addingTimeInterval(0.5)
            for (id, element) in elements {
                let found = values([kAXTitleAttribute, kAXMinimizedAttribute, kAXSubroleAttribute], of: element)
                let (title, isMinimized) = (found[0] as? String, found[1] as? Bool)
                let isStandard = found[2] as? String == kAXStandardWindowSubrole
                let tabs = isBrowser ? backgroundTabs(of: element, until: deadline,
                                                      namedWithState: chromiums.contains(where: bundleID.hasPrefix)) : []
                lock.withLock {
                    entries[id] = Entry(element: element, title: title, isMinimized: isMinimized, isStandard: isStandard, tabs: tabs)
                }
            }
        }
        let open = Set(windows.map(\.id))
        known = known.filter { open.contains($0.key) }.merging(entries.mapValues(\.element)) { _, new in new }
        return (entries, answered)
    }

    /// The wait for a window to get an element, which a later choice calls off.
    private static var retry: DispatchWorkItem?

    /// For when the user has moved on from the window they last chose.
    static func stopRetrying() { retry?.cancel() }

    static func bringForward(_ window: FoundWindow) {
        stopRetrying()
        guard isAllowed else {
            if window.place != .visible, let url = window.app.bundleURL {
                // Reopening is what a Dock click does: it restores a minimized window or switches desktop.
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                window.app.activate(options: .activateAllWindows)
            }
            return
        }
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
    /// An app that was too slow to list its windows may list this one by now, which is how a minimized one is found.
    private static func raiseOnceMain(_ window: FoundWindow, tries: Int) {
        let retry = DispatchWorkItem {
            let app = AXUIElementCreateApplication(window.app.processIdentifier)
            let listed = { (value(kAXWindowsAttribute, of: app) as? [AXUIElement] ?? []).first { element in
                var id: CGWindowID = 0
                return windowID(of: element, &id) == .success && id == window.id
            } }
            if let element = mainWindow(of: app)[window.id] ?? listed() {
                if window.place == .minimized {
                    AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                raise(element)
            } else if tries > 1 {
                raiseOnceMain(window, tries: tries - 1)
            } else if window.place != .visible, let url = window.app.bundleURL {
                // What a Dock click does: goes to the app, if not to this exact window.
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
        self.retry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: retry)
    }

    private static func raise(_ element: AXUIElement) {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    /// Tab buttons sit a few levels into a window, at a depth and under a parent that differ by browser.
    /// This finds the first one, then takes every button in the same strip: its outermost tab group,
    /// or its parent where there is no tab group. One strip only, because a full-screen Chrome window holds its
    /// strip more than once. Web pages are skipped: they are large and hold no browser tabs.
    private static func backgroundTabs(of window: AXUIElement, until deadline: Date, namedWithState: Bool) -> [FoundWindow.Tab] {
        var level = [(element: window, strip: 0, inTabGroup: false)]
        var buttons: [AXUIElement] = []
        var chosen: Int?
        var count = 0
        // Chrome's side tab strip puts tabs up to 13 levels down.
        for _ in 0...15 where !level.isEmpty {
            var next: [(element: AXUIElement, strip: Int, inTabGroup: Bool)] = []
            for (element, strip, inTabGroup) in level where chosen == nil || strip == chosen {
                guard Date() < deadline else { return [] }
                let found = values([kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute], of: element)
                let role = found[0] as? String
                if found[1] as? String == "AXTabButton" {
                    chosen = chosen ?? strip
                    if strip == chosen { buttons.append(element) }
                } else if role != "AXWebArea" {
                    count += 1
                    let below = inTabGroup ? strip : count
                    next += (found[2] as? [AXUIElement] ?? []).map { ($0, below, inTabGroup || role == kAXTabGroupRole) }
                }
            }
            level = next
        }
        return buttons.compactMap { button in
            guard Date() < deadline else { return nil }
            let found = values([kAXTitleAttribute, kAXValueAttribute], of: button)
            // The selected tab is what the window shows, so the window's own row covers it.
            guard var title = found[0] as? String, found[1] as? Bool != true else { return nil }
            if namedWithState {
                title = title.replacingOccurrences(of: "( - (\(chromeTabStates)))+$", with: "", options: .regularExpression)
            }
            return title.isEmpty ? nil : FoundWindow.Tab(title: title, element: button)
        }
    }

    /// What Chrome adds to a tab's name to describe its state. These are its English endings,
    /// from the `IDS_TAB_AX_` strings in Chromium's source.
    private static let chromeTabStates = [
        "Pinned", "Part of unnamed group", "Part of group [^-]*", #"(High m|M)emory usage - \d[^-]*"#,
        "Inactive tab", #"\d[^-]* freed up"#, "Audio (playing|muted)", "(Camera|Microphone|Camera and microphone) recording",
        "(Tab|Desktop) content shared", "Video playing in picture-in-picture mode",
        "(Bluetooth|USB|HID) device connected", "Bluetooth scan active", "Serial port connected",
        "Network error", "Crashed", "VR presenting to headset", "(Left|Right|Top|Bottom) view",
        "Permission requested, press [^-]* to respond", "Agent (is working on this tab|needs your input|finished working on this tab)",
        "You're sharing this tab with AI Mode",
    ].joined(separator: "|")

    private static func mainWindow(of app: AXUIElement) -> [CGWindowID: AXUIElement] {
        var id: CGWindowID = 0
        guard let main = value(kAXMainWindowAttribute, of: app), CFGetTypeID(main) == AXUIElementGetTypeID(),
              windowID(of: main as! AXUIElement, &id) == .success else { return [:] }
        return [id: main as! AXUIElement]
    }

    /// Sends the window the press and release that macOS sends when it is clicked into focus.
    /// The event's layout is the one yabai found (MIT, Copyright (c) 2019 Åsmund Vikane; see THIRD_PARTY_NOTICES.md).
    private static func makeKey(_ id: CGWindowID, in process: inout ProcessSerialNumber) {
        // The event declares 0xf8 bytes, but macOS has been seen reading the 8 after them as an object (crashes
        // reported on 14.2.1 and 14.7.4), so the buffer is longer and they stay zero.
        var event = [UInt8](repeating: 0, count: 0x100)
        event[0x04] = 0xf8
        event[0x3a] = 0x10
        withUnsafeBytes(of: id) { event.replaceSubrange(0x3c..<0x40, with: $0) }
        // Where the press lands: on the screen at 0x10, in the window at 0x20. It has to be a real place far from
        // any window. With no place given, a full-screen window took the press at its top left corner and clicked
        // whatever control sits there.
        withUnsafeBytes(of: CGPoint(x: 300_000, y: 300_000)) {
            event.replaceSubrange(0x10..<0x20, with: $0)
            event.replaceSubrange(0x20..<0x30, with: $0)
        }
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
