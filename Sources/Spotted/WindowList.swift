import AppKit

// Undocumented and read-only. Without them, minimized windows and windows on other
// desktops look the same as the invisible helper windows every app owns.
@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ connection: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ connection: Int32) -> Unmanaged<CFArray>?
private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
private func skyLightCall<T>(_ name: String, _ type: T.Type) -> T? { dlsym(skyLight, name).map { unsafeBitCast($0, to: type) } }
/// False for minimized windows and for ones an app keeps out of sight, even on another desktop.
private let isOrderedIn = skyLightCall("SLSWindowIsOrderedIn", (@convention(c) (Int32, CGWindowID, UnsafeMutablePointer<UInt8>) -> CGError).self)
private let queryWindows = skyLightCall("SLSWindowQueryWindows", (@convention(c) (Int32, CFArray, Int32) -> Unmanaged<AnyObject>?).self)
private let copyQueryResult = skyLightCall("SLSWindowQueryResultCopyWindows", (@convention(c) (AnyObject) -> Unmanaged<AnyObject>?).self)
private let advance = skyLightCall("SLSWindowIteratorAdvance", (@convention(c) (AnyObject) -> Bool).self)
private let iteratorWindow = skyLightCall("SLSWindowIteratorGetWindowID", (@convention(c) (AnyObject) -> CGWindowID).self)
private let iteratorTags = skyLightCall("SLSWindowIteratorGetTags", (@convention(c) (AnyObject) -> UInt64).self)
/// The window server sets this on minimized windows, on any desktop. Seen on macOS 27.3; where it is missing, nothing changes.
private let minimizedTag: UInt64 = 1 << 60

struct FoundWindow {
    enum Place { case visible, minimized, hidden, otherDesktop }

    let id: CGWindowID
    let app: NSRunningApplication
    let appName: String
    /// Nil until the user allows access.
    var title: String?
    var element: AXUIElement?
    /// In AppKit screen coordinates.
    let frame: NSRect
    var place: Place
    let screen: NSScreen
    /// The app whose window covers the middle of this one.
    var coveredBy: String?
    /// The browser tabs this window isn't showing.
    var tabs: [Tab] = []
    /// Set on a search result that stands for one of those tabs. Its title is then the tab's.
    var tab: AXUIElement?

    struct Tab {
        let title: String
        let element: AXUIElement
    }
}

extension FoundWindow {
    /// Where the window is, in a few words.
    var whereabouts: String {
        switch place {
        case .visible: return coveredBy.map { "\(screen.localizedName), behind \($0)" } ?? screen.localizedName
        case .minimized: return "Minimized"
        case .hidden: return "Hidden app"
        case .otherDesktop: return "\(screen.localizedName), another desktop"
        }
    }
}

enum WindowList {
    /// Every real window, front to back, with windows that are not showing last.
    static func current() -> [FoundWindow] {
        guard let primary = NSScreen.screens.first,
              let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }

        let connection = CGSMainConnectionID()
        let showingSpaces = currentSpaces(connection)
        let stacking = onScreen.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let depth = Dictionary(stacking.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })

        let tags = windowTags(connection, raw.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        var minimized: Set<CGWindowID> = []
        var windows: [FoundWindow] = raw.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width >= 60, bounds.height >= 60
            else { return nil }

            let spaces = Self.spaces(of: id, connection)
            let place: FoundWindow.Place
            if depth[id] != nil { place = .visible }
            else if spaces.isEmpty { return nil }
            else if (tags[id] ?? 0) & minimizedTag != 0 { place = .minimized; minimized.insert(id) }
            else if app.isHidden { place = .hidden }
            else if showingSpaces.isDisjoint(with: spaces) { place = .otherDesktop }
            else { place = .minimized }

            let frame = NSRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
            let title = info[kCGWindowName as String] as? String
            return FoundWindow(
                id: id, app: app,
                appName: app.localizedName ?? info[kCGWindowOwnerName as String] as? String ?? "Unknown",
                title: title?.isEmpty == false ? title : nil,
                element: nil, frame: frame, place: place, screen: screen(for: frame) ?? primary)
        }

        let (access, answered) = WindowAccess.entries(for: windows)
        for index in windows.indices {
            guard let entry = access[windows[index].id] else { continue }
            windows[index].element = entry.element
            if let title = entry.title, !title.isEmpty { windows[index].title = title }
            windows[index].tabs = entry.tabs
            if entry.isMinimized == true { windows[index].place = .minimized }
        }
        // Apps also keep invisible windows around, such as ones they closed but hold on to.
        // Only drop a window when its app answered and didn't account for it, and it isn't minimized.
        windows.removeAll { window in
            guard answered.contains(window.app.processIdentifier), !minimized.contains(window.id) else { return false }
            let entry = access[window.id]
            switch window.place {
            case .visible: return false
            case .minimized: return entry == nil || entry?.isMinimized == false
            case .hidden: return entry == nil && !showingSpaces.isDisjoint(with: spaces(of: window.id, connection))
            case .otherDesktop:
                var ordered: UInt8 = 1
                _ = isOrderedIn?(connection, window.id, &ordered)
                return ordered == 0
            }
        }

        let stacked = windows.filter { $0.place == .visible }.sorted { depth[$0.id]! < depth[$1.id]! }
        let visible = stacked.enumerated().filter { index, window in
            !(index + 1 < stacked.count && window.app == stacked[index + 1].app
                && isDialog(window.frame, attachedTo: stacked[index + 1].frame))
        }.map(\.element)
        let covered = visible.enumerated().map { index, window in
            var window = window
            let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
            window.coveredBy = visible[..<index].first { $0.frame.contains(center) }?.appName
            return window
        }
        return covered + windows.filter { $0.place != .visible }.sorted { $0.appName < $1.appName }
    }

    static func search(_ query: String, in windows: [FoundWindow]) -> [FoundWindow] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return windows }
        let rows = windows.flatMap { window in
            [window] + window.tabs.map { tab in
                var row = window
                row.title = tab.title
                row.tab = tab.element
                return row
            }
        }
        return rows.enumerated()
            .compactMap { index, window in score(query, window).map { (score: $0, index: index, window: window) } }
            .sorted { ($0.score, $0.index) < ($1.score, $1.index) }
            .map(\.window)
    }

    /// Lower is better. Nil means no match.
    private static func score(_ query: String, _ window: FoundWindow) -> Int? {
        func starts(_ text: String) -> Bool {
            text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
        // A tab is found by its own title only, or an app's name would list every tab it has open.
        if window.tab == nil {
            let words = window.appName.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if starts(window.appName) { return 0 }
            if words.contains(where: starts) || starts(String(words.compactMap(\.first))) { return 1 }
            if window.appName.localizedStandardContains(query) { return 2 }
        }
        if window.title?.localizedStandardContains(query) == true { return 3 }
        return nil
    }

    /// A dialog attached to a window of the same app sits directly in front of it, centered and inside its width.
    /// The frames have their origin at the bottom left.
    static func isDialog(_ frame: NSRect, attachedTo parent: NSRect) -> Bool {
        frame.width < parent.width
            && abs(frame.midX - parent.midX) <= 1
            && frame.maxY <= parent.maxY
            && frame.maxY > parent.minY
    }

    private static func screen(for frame: NSRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = screen.frame.intersection(frame)
            return shared.width * shared.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }
    }

    /// The window server's flags for each window. This call answers without any permission.
    private static func windowTags(_ connection: Int32, _ ids: [CGWindowID]) -> [CGWindowID: UInt64] {
        guard let queryWindows, let copyQueryResult, let advance, let iteratorWindow, let iteratorTags,
              let query = queryWindows(connection, ids as CFArray, Int32(ids.count))?.takeRetainedValue(),
              let iterator = copyQueryResult(query)?.takeRetainedValue() else { return [:] }
        var tags: [CGWindowID: UInt64] = [:]
        while advance(iterator) { tags[iteratorWindow(iterator)] = iteratorTags(iterator) }
        return tags
    }

    private static func spaces(of window: CGWindowID, _ connection: Int32) -> [Int] {
        CGSCopySpacesForWindows(connection, 7, [window] as CFArray)?.takeRetainedValue() as? [Int] ?? []
    }

    private static func currentSpaces(_ connection: Int32) -> Set<Int> {
        let displays = CGSCopyManagedDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
        return Set(displays.compactMap { ($0["Current Space"] as? [String: Any])?["id64"] as? Int })
    }
}
