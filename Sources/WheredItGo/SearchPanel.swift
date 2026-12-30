import AppKit

/// Takes typing without making Where'd It Go the active app.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class SearchPanel: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let field = NSTextField()
    private let table = NSTableView()
    private let map = MapView()
    private let empty = NSTextField(labelWithString: "No open window matches")
    private let allow = NSButton(title: "", target: nil, action: nil)
    private var allowHeight: NSLayoutConstraint!
    private let beacon = Beacon()
    private var windows: [FoundWindow] = []
    private var matches: [FoundWindow] = []
    private var snapshots: [CGWindowID: CGImage] = [:]
    private var snapshotTask: Task<Void, Never>?

    override init() {
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 16)
        panel.contentView = background

        field.placeholderString = "Find a window"
        field.font = .systemFont(ofSize: 24)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self

        table.addTableColumn(NSTableColumn(identifier: .init("window")))
        table.headerView = nil
        table.rowHeight = 44
        table.style = .inset
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true

        empty.textColor = .secondaryLabelColor
        empty.isHidden = true

        allow.isBordered = false
        allow.contentTintColor = .controlAccentColor
        allow.target = self
        allow.action = #selector(allowAccess)
        allowHeight = allow.heightAnchor.constraint(equalToConstant: 0)

        for view in [field, map, scroll, empty, allow] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 18),
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 22),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -22),
            map.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 14),
            map.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 22),
            map.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -22),
            map.heightAnchor.constraint(equalToConstant: 120),
            scroll.topAnchor.constraint(equalTo: map.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: allow.topAnchor),
            allow.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            allow.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -8),
            allowHeight,
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    func toggle() {
        panel.isVisible ? close() : open()
    }

    private func open() {
        windows = WindowList.current()
        field.stringValue = ""
        allow.title = WindowAccess.isAllowed
            ? "Allow Screen Recording to show the selected window on top…"
            : "Allow access to search titles and jump to the exact window…"
        allow.isHidden = WindowAccess.isAllowed && Snapshot.isAllowed
        allowHeight.constant = allow.isHidden ? 0 : 32
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.midY - panel.frame.height / 2))
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        update()
    }

    private func close() {
        snapshotTask?.cancel()
        snapshots = [:]
        beacon.hide()
        panel.orderOut(nil)
    }

    private func update() {
        matches = WindowList.search(field.stringValue, in: windows)
        table.reloadData()
        empty.isHidden = !matches.isEmpty
        fitHeight()
        if !matches.isEmpty { select(0) }
        light()
    }

    /// Shows up to five rows, keeping the top edge still, so the panel covers as little as possible.
    private func fitHeight() {
        let rows = CGFloat(min(max(matches.count, 1), 5))
        let height = 212 + allowHeight.constant + rows * (table.rowHeight + table.intercellSpacing.height)
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    private func select(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private var selected: FoundWindow? {
        matches.indices.contains(table.selectedRow) ? matches[table.selectedRow] : nil
    }

    /// With nothing typed, only the selected window lights up.
    private func light() {
        let selected = selected
        let isSearching = !field.stringValue.isEmpty
        // A window lights up once, however many of its tabs match: for the selected row, or else its best match.
        var lit: [(number: Int, window: FoundWindow)] = []
        for (row, match) in matches.enumerated() where isSearching || row == table.selectedRow {
            if let same = lit.firstIndex(where: { $0.window.id == match.id }) {
                if row == table.selectedRow { lit[same] = (row + 1, match) }
            } else {
                lit.append((row + 1, match))
            }
        }
        map.show(windows, matches: isSearching ? matches : [], selected: selected)
        beacon.show(lit, selected: selected, snapshot: selected.flatMap { snapshots[$0.id] })

        snapshotTask?.cancel()
        guard let selected, snapshots[selected.id] == nil, Snapshot.isAllowed else { return }
        snapshotTask = Task { @MainActor [weak self] in
            guard let image = await Snapshot.take(selected), !Task.isCancelled, let self, self.panel.isVisible else { return }
            self.snapshots[selected.id] = image
            self.light()
        }
    }

    private func bringForward(_ window: FoundWindow) {
        close()
        if WindowAccess.isAllowed {
            WindowAccess.bringForward(window)
        } else if window.place != .visible, let url = window.app.bundleURL {
            // Reopening is what a Dock click does: it restores a minimized window or switches desktop.
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else {
            window.app.activate(options: .activateAllWindows)
        }
    }

    @objc private func allowAccess() {
        close()
        (NSApp.delegate as? AppDelegate)?.showSetup()
    }

    @objc private func rowClicked() {
        if matches.indices.contains(table.clickedRow) { bringForward(matches[table.clickedRow]) }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            if !matches.isEmpty { select((table.selectedRow + 1) % matches.count) }
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
            if !matches.isEmpty { select((table.selectedRow - 1 + matches.count) % matches.count) }
        case #selector(NSResponder.insertNewline(_:)):
            if let selected { bringForward(selected) }
        case #selector(NSResponder.cancelOperation(_:)):
            close()
        default:
            return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableViewSelectionDidChange(_ notification: Notification) { light() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let window = matches[row]
        let icon = NSImageView(image: window.app.icon ?? NSImage())
        let name = NSTextField(labelWithString: "\(row + 1)  \(window.title.map { "\(window.appName): \($0)" } ?? window.appName)")
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let place = NSTextField(labelWithString: Self.describe(window))
        place.textColor = .secondaryLabelColor
        place.alignment = .right
        let stack = NSStackView(views: [icon, name, NSView(), place])
        stack.spacing = 10
        icon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return stack
    }

    private static func describe(_ window: FoundWindow) -> String {
        window.tab == nil ? place(of: window) : "Tab · \(place(of: window))"
    }

    private static func place(of window: FoundWindow) -> String {
        switch window.place {
        case .visible:
            let screen = window.screen.localizedName
            return window.coveredBy.map { "\(screen), behind \($0)" } ?? screen
        case .minimized: return "Minimized"
        case .hidden: return "Hidden app"
        case .otherDesktop: return "\(window.screen.localizedName), another desktop"
        }
    }
}

/// The monitors as they are arranged, with each visible window in place.
private final class MapView: NSView {
    private var windows: [FoundWindow] = []
    private var matchIDs: Set<CGWindowID> = []
    private var selectedID: CGWindowID?

    func show(_ windows: [FoundWindow], matches: [FoundWindow], selected: FoundWindow?) {
        self.windows = windows.filter { $0.place == .visible }
        matchIDs = Set(matches.map(\.id))
        selectedID = selected?.id
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let desk = NSScreen.screens.map(\.frame).reduce(NSRect.null) { $0.union($1) }
        guard desk.width > 0, desk.height > 0 else { return }
        let scale = min(bounds.width / desk.width, bounds.height / desk.height)
        let left = (bounds.width - desk.width * scale) / 2
        let bottom = (bounds.height - desk.height * scale) / 2
        func place(_ rect: NSRect) -> NSRect {
            NSRect(x: left + (rect.minX - desk.minX) * scale, y: bottom + (rect.minY - desk.minY) * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }

        for screen in NSScreen.screens {
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: place(screen.frame).insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        func rank(_ window: FoundWindow) -> Int { window.id == selectedID ? 2 : matchIDs.contains(window.id) ? 1 : 0 }
        for level in 0...2 {
            for window in windows.reversed() where rank(window) == level {
                let path = NSBezierPath(roundedRect: place(window.frame), xRadius: 2, yRadius: 2)
                let color: NSColor = level == 0 ? .labelColor : .systemYellow
                color.withAlphaComponent([0.12, 0.45, 0.95][level]).setFill()
                path.fill()
                NSColor.labelColor.withAlphaComponent(0.3).setStroke()
                path.stroke()
            }
        }
    }
}
