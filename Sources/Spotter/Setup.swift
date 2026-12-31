import AppKit

/// Walks a new user through the two permissions and the shortcut.
/// It floats without taking focus, so it stays readable beside System Settings while they work there.
final class Setup: NSObject, NSWindowDelegate {
    private enum Permission { case access, snapshot }

    private struct State: Equatable {
        var access = WindowAccess.isAllowed
        var snapshot = Snapshot.isAllowed
        /// The permission whose steps are showing.
        var active: Permission?
        var shortcut: String
        var shortcutIsTaken: Bool
        var stepShortcut: String?
        var stepShortcutIsTaken = false
        var tried: Bool
    }

    private static let width: CGFloat = 380, margin: CGFloat = 20, indent: CGFloat = 30
    private static let hasProtectionOverride = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Setup.width, height: 300),
                                styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: true)
    private var timer: Timer?
    private var shown: State?
    private var chosen: Permission?
    private var tried = false
    /// System Settings opens once macOS has had time to show its own alert and the alert is gone.
    private var opening: (settings: URL, after: Date)?
    private var followSettingsUntil = Date.distantPast
    private var askedAboutPicker = false

    var shortcut = (label: Shortcut.find.label, isTaken: false) { didSet { refresh() } }
    /// The shortcut for stepping through windows, unless it is turned off.
    var stepShortcut: (label: String, isTaken: Bool)? { didSet { refresh() } }

    /// True once the user closes setup. Until then it opens by itself at launch,
    /// which is how it comes back when macOS quits and reopens the app in the middle of it.
    static var wasSeen: Bool {
        get { UserDefaults.standard.bool(forKey: "setupSeen") }
        set { UserDefaults.standard.set(newValue, forKey: "setupSeen") }
    }

    override init() {
        super.init()
        panel.title = "Set Up Spotter"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
    }

    func show() {
        if !panel.isVisible {
            Self.wasSeen = false
            shown = nil
            refresh(evenIfHidden: true)
            panel.center()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        }
        panel.orderFrontRegardless()
    }

    /// Opening the switcher, by any route, completes the last step.
    func shortcutTried() {
        tried = true
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        opening = nil
        followSettingsUntil = .distantPast
        Self.wasSeen = true
    }

    private func tick() {
        refresh()
        if let alert = Self.window(of: "com.apple.accessibility.universalAccessAuthWarn") {
            // This panel floats above the alert, so it must not cover the alert's buttons.
            if alert.intersects(panel.frame) { move(beside: alert) }
        } else if let opening, Date() >= opening.after {
            self.opening = nil
            NSWorkspace.shared.open(opening.settings)
            followSettingsUntil = Date().addingTimeInterval(4)
        } else if Date() < followSettingsUntil, let settings = Self.window(of: "com.apple.systempreferences") {
            move(beside: settings)
        }
    }

    private func refresh(evenIfHidden: Bool = false) {
        guard panel.isVisible || evenIfHidden else { return }
        var state = State(shortcut: shortcut.label, shortcutIsTaken: shortcut.isTaken, stepShortcut: stepShortcut?.label,
                          stepShortcutIsTaken: stepShortcut?.isTaken ?? false, tried: tried)
        let missing = [state.access ? nil : Permission.access, state.snapshot ? nil : .snapshot].compactMap { $0 }
        state.active = missing.first { $0 == chosen } ?? missing.first
        if state.snapshot && !askedAboutPicker {
            // The first picture can make macOS ask once more. Better during setup than in the switcher, which it closes.
            askedAboutPicker = true
            if let window = WindowList.current().first(where: { $0.place == .visible }) {
                Task { _ = await Snapshot.take(window) }
            }
        }
        guard state != shown else { return }
        shown = state
        draw(state)
    }

    private func draw(_ state: State) {
        let done = state.access && state.snapshot
        let finish = NSButton(title: done ? "Done" : "Finish Later", target: panel, action: #selector(NSWindow.close))
        let accessButton = state.access ? nil : NSButton(title: "Open Settings", target: self, action: #selector(openAccess))
        let snapshotButton = state.snapshot ? nil : NSButton(title: "Open Settings", target: self, action: #selector(openSnapshot))
        // Return presses whichever comes next.
        ((state.active == .access ? accessButton : snapshotButton) ?? finish).keyEquivalent = "\r"
        let change = NSButton(title: "Change…", target: self, action: #selector(changeShortcut))
        let footer = NSStackView(views: [NSView(), finish])
        for button in [accessButton, snapshotButton, change, finish] { button?.refusesFirstResponder = true }
        footer.widthAnchor.constraint(equalToConstant: Self.width - 2 * Self.margin).isActive = true

        let stack = NSStackView(views: [
            text("Spotter already finds windows by app name. Two macOS permissions add the rest. Turn them on now or later.",
                 width: Self.width - 2 * Self.margin, color: .secondaryLabelColor),
            row(done: state.access, title: "Window titles",
                detail: "Search by a window's title and jump to that exact window, not just its app.",
                button: accessButton,
                steps: state.active == .access ? Self.accessSteps : [],
                note: state.active == .access && Self.hasProtectionOverride
                    ? "macOS warns about everything this permission could allow. Spotter uses it only to read window titles and bring windows forward."
                    : nil),
            row(done: state.snapshot, title: "Window on top",
                detail: "Show the selected window above everything while you choose, even when it's buried.",
                button: snapshotButton,
                steps: state.active == .snapshot ? Self.snapshotSteps : []),
            row(done: state.tried && !state.shortcutIsTaken, title: "Shortcut",
                detail: state.shortcutIsTaken
                    ? "Another app is using **\(state.shortcut)**. Choose a different shortcut."
                    : Self.shortcutHelp(state),
                button: change),
            footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 16, left: Self.margin, bottom: 16, right: Self.margin)

        let top = panel.frame.maxY
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        // Grows downward from a fixed top edge, unless that would push the bottom button off the screen.
        let floor = panel.screen?.visibleFrame.minY ?? -.infinity
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: max(top - panel.frame.height, floor)))
    }

    private static let accessSteps = hasProtectionOverride ? [
        "Click **+** under the list of apps.",
        "Choose **Spotter**.",
        "Click **Override System Protections**. The blue Choose Apps button is the wrong one.",
        "Click **OK** beside each of the five warnings, then **Allow System & App Protection Override**.",
        "Enter your Mac password.",
    ] : [
        "If macOS shows an alert, click **Open System Settings**.",
        "Turn on **Spotter** in the list.",
        "Enter your Mac password.",
    ]

    private static let snapshotSteps = [
        "If macOS shows an alert, click **Open System Settings**.",
        "Turn on **Spotter** in the list.",
        "Enter your Mac password.",
        "If macOS offers **Quit & Reopen**, choose it. Setup comes back by itself.",
        "If macOS then asks about its window picker, click **Allow**.",
    ]

    /// Teaches the stepping shortcut only while pressing it works.
    private static func shortcutHelp(_ state: State) -> String {
        let tryIt = state.tried ? "" : " Try it now."
        guard let step = state.stepShortcut else { return "Press **\(state.shortcut)** anywhere to find a window." + tryIt }
        if state.stepShortcutIsTaken {
            return "Press **\(state.shortcut)** anywhere to find a window.\(tryIt) **\(step)**, for stepping through windows, is taken by another app."
        }
        return "Hold **\(step)** to step through windows, or press **\(state.shortcut)** to find one by typing." + tryIt
    }

    private func row(done: Bool, title: String, detail: String, button: NSButton?, steps: [String] = [], note: String? = nil) -> NSView {
        let width = Self.width - 2 * Self.margin - Self.indent
        let icon = NSImageView(image: NSImage(systemSymbolName: done ? "checkmark.circle.fill" : "circle",
                                              accessibilityDescription: done ? "Done" : "Not done") ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        icon.contentTintColor = done ? .systemGreen : .tertiaryLabelColor

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let head = NSStackView(views: [heading, NSView()] + (button.map { [$0] } ?? []))
        head.widthAnchor.constraint(equalToConstant: width).isActive = true

        let numbered = steps.enumerated().map { index, step in
            let number = NSTextField(labelWithString: "\(index + 1).")
            number.textColor = .secondaryLabelColor
            number.alignment = .right
            number.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let line = NSStackView(views: [number, text(step, width: width - 22)])
            line.alignment = .firstBaseline
            line.spacing = 6
            return line
        }
        let body = NSStackView(views: [head, text(detail, width: width, color: .secondaryLabelColor)] + numbered
            + (note.map { [text($0, width: width, color: .secondaryLabelColor)] } ?? []))
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.setCustomSpacing(4, after: head)

        let row = NSView()
        for view in [icon, body] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            body.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: Self.indent),
            body.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            body.topAnchor.constraint(equalTo: row.topAnchor),
            body.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ])
        return row
    }

    /// A wrapping label. Text between pairs of asterisks is set in bold.
    private func text(_ string: String, width: CGFloat, color: NSColor = .labelColor) -> NSTextField {
        let styled = NSMutableAttributedString()
        for (index, part) in string.components(separatedBy: "**").enumerated() {
            let isBold = index % 2 == 1
            styled.append(NSAttributedString(string: part, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: isBold ? .semibold : .regular),
                .foregroundColor: isBold ? NSColor.labelColor : color,
            ]))
        }
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = styled
        label.isSelectable = false
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    @objc private func openAccess() { open(.access) }
    @objc private func openSnapshot() { open(.snapshot) }

    private func open(_ permission: Permission) {
        chosen = permission
        permission == .access ? WindowAccess.request() : Snapshot.request()
        opening = (permission == .access ? WindowAccess.settings : Snapshot.settings, Date().addingTimeInterval(0.6))
        refresh()
    }

    @objc private func changeShortcut() {
        (NSApp.delegate as? AppDelegate)?.changeFindShortcut()
    }

    /// The frame of an app's largest window on screen, in AppKit coordinates.
    private static func window(of bundleID: String) -> NSRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let frames: [NSRect] = windows.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == 0,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo) else { return nil }
            return NSRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
        }
        return frames.max { $0.width * $0.height < $1.width * $1.height }
    }

    /// Sits to the right of the window, or to its left when the screen has no room there.
    /// On a small screen that puts it over the sidebar of System Settings, which the steps don't use.
    private func move(beside window: NSRect) {
        guard let area = NSScreen.screens.first(where: { $0.frame.intersects(window) })?.visibleFrame else { return }
        let size = panel.frame.size, gap: CGFloat = 12
        let x = window.maxX + gap + size.width <= area.maxX ? window.maxX + gap
            : max(area.minX, window.minX - gap - size.width)
        let y = min(max(window.maxY - size.height, area.minY), area.maxY - size.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
