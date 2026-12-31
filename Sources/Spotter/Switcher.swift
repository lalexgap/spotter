import AppKit
import Carbon.HIToolbox

/// Takes typing without making Spotter the active app.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// Spotter has no Edit menu to give a text field these.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let edits = ["v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:)),
                     "x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:))]
        // With Command held, `characters` is the Latin letter on every keyboard layout.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
           let edit = edits[event.characters?.lowercased() ?? ""], NSApp.sendAction(edit, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Steps through every window, most recently used first, the way Command-Tab steps through apps,
/// and lights up the selected one where it is.
final class Switcher: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let background = NSVisualEffectView()
    private let grid = GridView()
    /// Where the search is typed when no key is held. A real text field takes input methods, paste and
    /// characters that need Option, none of which can be read from keys pressed with the shortcut held.
    private let field = NSTextField()
    /// The windows in the grid: all of them, or the ones the typed text finds.
    private var windows: [FoundWindow] = []
    /// Every window, most recently used first.
    private var all: [FoundWindow] = []
    private var query = ""
    private var screen: NSScreen?
    private var isOpen = false
    /// The keys whose letting go switches, which typing must not mistake for a shortcut of its own.
    private var held: NSEvent.ModifierFlags = []
    private var release: Timer?
    private var reveal: DispatchWorkItem?
    private var pictures: [CGWindowID: CGImage] = [:]
    /// The windows whose picture was taken since the switcher opened.
    private var fresh: Set<CGWindowID> = []
    private var pictureTask: Task<Void, Never>?
    private let beacon = Beacon()
    /// Full-size pictures of the windows selected so far, which the beacon shows on top of whatever covers them.
    private var snapshots: [CGWindowID: CGImage] = [:]
    private var snapshotTask: Task<Void, Never>?
    /// Window IDs, most recently in front first. macOS only tells the order of the windows that are showing,
    /// so this remembers when the others were last in front.
    private var recent: [CGWindowID] = []

    override init() {
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        background.material = .menu
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 16)
        panel.contentView = background
        background.addSubview(grid)
        grid.onKey = { [weak self] in self?.key($0) }
        grid.onChoose = { [weak self] in self?.close(switching: true) }
        grid.onSelect = { [weak self] in self?.light() }
        field.placeholderString = "Find a window"
        field.font = .systemFont(ofSize: 20)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        background.addSubview(field)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.noteOrder() }
        }
        // Nothing announces a click on another window of the app in front, and by the next opening the windows may
        // be stacked as before. Watching for clicks takes no permission.
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in self?.noteOrderSoon() }
        noteOrder()

        Self.drawIconsAhead(of: NSWorkspace.shared.runningApplications)
        workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Self.drawIconsAhead(of: [app])
        }
    }

    /// Draws the apps' icons out of sight. macOS takes 7 to 20 ms to draw an app's icon the first time and
    /// keeps the result, so the first opening after several apps had started froze for a moment.
    private static func drawIconsAhead(of apps: [NSRunningApplication]) {
        let apps = apps.filter { $0.activationPolicy == .regular }
        DispatchQueue.global(qos: .utility).async {
            // macOS keeps one drawing for each size an icon comes in. These three are the ones the grid's
            // icons use: 16 points beside the title, and 50 to 96 points in place of a picture. Both scales,
            // because a monitor of the other kind may be plugged in later.
            for icon in apps.compactMap(\.icon) {
                for scale in [1, 2] as [CGFloat] {
                    for side in [16, 64, 128] as [CGFloat] {
                        guard let bitmap = NSBitmapImageRep(
                            bitmapDataPlanes: nil, pixelsWide: Int(side * scale), pixelsHigh: Int(side * scale), bitsPerSample: 8,
                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                            bitsPerPixel: 0) else { continue }
                        bitmap.size = NSSize(width: side, height: side)
                        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = context
                        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
            }
        }
    }

    static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    /// For a change of window that nothing announces: a click, or this app bringing forward another window
    /// of the app already in front. The window comes forward a moment later, so this looks twice:
    /// soon, before a second click can hide the first, and again for a window that is slow to appear.
    func noteOrderSoon() {
        for delay in [0.15, 1] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.noteOrder() }
        }
    }

    /// Opens to type in, or closes when already open.
    func toggle() {
        if isOpen { close(switching: false) } else { step(1) }
    }

    /// Opens on the window used before this one, or moves along when already open.
    /// Letting go of the `holding` keys switches. With none, the switcher waits for Return or a click,
    /// and shows where to type from the start.
    func step(_ by: Int, holding modifiers: NSEvent.ModifierFlags = []) {
        guard !isOpen else { return move(by) }
        let pressed = DispatchTime.now()
        WindowAccess.stopRetrying()
        noteOrder()
        let found = WindowList.current()
        recent.removeAll { id in !found.contains { $0.id == id } }
        let rank = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
        all = found.enumerated()
            .sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }
            .map(\.element)
        // With nothing to step through there is still something to say to someone who came to search.
        guard !all.isEmpty || modifiers.isEmpty, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.screens.first else { return }
        isOpen = true
        query = ""
        held = modifiers
        field.stringValue = ""
        field.isHidden = !modifiers.isEmpty
        fresh = []
        self.screen = screen
        layOut()
        grid.selected = by < 0 ? windows.count - 1 : previous
        takePictures()

        guard !modifiers.isEmpty else { return show() }
        // Asked for rather than listened for, so it works before the panel is showing and needs no permission.
        // The timer also shows a panel that is overdue, for keys let go and pressed again around the reveal.
        let release = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            if !NSEvent.modifierFlags.contains(modifiers) { self?.close(switching: true) }
            else if .now() >= pressed + 0.1 { self?.show() }
        }
        RunLoop.main.add(release, forMode: .common)
        self.release = release
        // A quick tap goes straight to the previous window, so nothing flashes up. The wait runs from when
        // the shortcut arrived, so reading the windows uses it up instead of adding to it. After a slow
        // read it is already over, before the timer has had a look at the keys, so this looks too. With
        // the keys up it leaves the closing to the timer, which comes after a Tab that is still waiting.
        let reveal = DispatchWorkItem { [weak self] in
            if NSEvent.modifierFlags.contains(modifiers) { self?.show() }
        }
        DispatchQueue.main.asyncAfter(deadline: pressed + 0.1, execute: reveal)
        self.reveal = reveal
    }

    /// Where the window used before this one is in the full grid.
    private var previous: Int {
        // The first window is the one in use, unless the app in front has no window showing.
        guard windows.count > 1 else { return 0 }
        return windows[0].place == .visible && windows[0].app == NSWorkspace.shared.frontmostApplication ? 1 : 0
    }

    /// Spaces alone find nothing in particular.
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Sizes the panel for every window. It keeps that size and place until it closes,
    /// so neither the grid nor the typing jumps about as a search narrows it.
    private func layOut() {
        guard let screen else { return }
        windows = all
        let area = screen.visibleFrame
        // A search adds a cell for each tab it finds, so someone who opened this to search gets room
        // for more than a few browser windows themselves. With a key held, stepping matters more than the empty room.
        let room = held.isEmpty ? max(all.count, min(8, all.count + all.map(\.tabs.count).reduce(0, +))) : all.count
        let size = grid.fit(windows, roomFor: room, typedInField: held.isEmpty,
                            within: NSSize(width: area.width * 0.9, height: area.height * 0.85))
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height),
                       display: true)
        grid.frame = background.bounds
        field.frame = grid.queryLine.offsetBy(dx: 0, dy: background.bounds.height - grid.queryLine.maxY - grid.queryLine.minY)
    }

    /// Typing narrows the grid to the windows and browser tabs it finds. From then on the switcher waits for Return
    /// or a click: typing with a key held down is awkward, and letting go of it would switch too soon.
    private func search(_ text: String) {
        query = text
        release?.invalidate()
        release = nil
        windows = WindowList.search(query, in: all)
        grid.show(windows, for: query)
        grid.selected = isSearching ? 0 : previous
        takePictures()
    }

    private func show() {
        guard isOpen, !panel.isVisible else { return }
        // The panel is on screen before the slower steps: taking the keyboard, and dimming every monitor.
        panel.orderFrontRegardless()
        CATransaction.flush()
        panel.makeKey()
        panel.makeFirstResponder(held.isEmpty ? field : grid)
        light()
        grid.announceSelection()
    }

    /// Dims the screens and lights up the selected window where it is. While searching, the other windows found light up too.
    private func light() {
        guard isOpen, panel.isVisible else { return }
        let selected = windows.indices.contains(grid.selected) ? windows[grid.selected] : nil
        // A window lights up once, however many of its tabs match.
        var lit = selected.map { [$0] } ?? []
        if isSearching {
            for window in windows where !lit.contains(where: { $0.id == window.id }) { lit.append(window) }
        }
        beacon.show(lit, selected: selected, snapshot: selected.flatMap { snapshots[$0.id] })

        snapshotTask?.cancel()
        guard let selected, snapshots[selected.id] == nil, Snapshot.isAllowed else { return }
        snapshotTask = Task { @MainActor [weak self] in
            guard let image = await Snapshot.take(selected), !Task.isCancelled, let self, self.isOpen else { return }
            self.snapshots[selected.id] = image
            self.light()
        }
    }

    private func close(switching: Bool) {
        guard isOpen else { return }
        isOpen = false
        release?.invalidate()
        release = nil
        reveal?.cancel()
        pictureTask?.cancel()
        snapshotTask?.cancel()
        snapshots = [:]
        beacon.hide()
        panel.orderOut(nil)
        guard switching, windows.indices.contains(grid.selected) else { return }
        WindowAccess.bringForward(windows[grid.selected])
        noteOrderSoon()
    }

    func windowDidResignKey(_ notification: Notification) { close(switching: false) }

    private func move(_ by: Int) {
        guard !windows.isEmpty else { return }
        grid.selected = (grid.selected + by + windows.count) % windows.count
    }

    private func moveRow(_ by: Int) {
        let (row, last) = (grid.selected / grid.columns, (windows.count - 1) / grid.columns)
        guard !windows.isEmpty, (0...last).contains(row + by) else { return }
        // The last row may be short, and it still has to be reachable from every column.
        grid.selected = min(grid.selected + by * grid.columns, windows.count - 1)
    }

    func controlTextDidChange(_ notification: Notification) { search(field.stringValue) }

    /// The field keeps the keys that edit text. Left and Right move around the grid, as they do with a key held.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.insertTab(_:)): move(1)
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.insertBacktab(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): moveRow(1)
        case #selector(NSResponder.moveUp(_:)): moveRow(-1)
        case #selector(NSResponder.insertNewline(_:)): if !windows.isEmpty { close(switching: true) }
        case #selector(NSResponder.cancelOperation(_:)): close(switching: false)
        default: return false
        }
        return true
    }

    private func key(_ event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: close(switching: false)
        case kVK_Return where !windows.isEmpty: close(switching: true)
        case kVK_Space where query.isEmpty: close(switching: true)
        case kVK_Delete where !query.isEmpty: search(String(query.dropLast()))
        case kVK_RightArrow: move(1)
        case kVK_LeftArrow: move(-1)
        case kVK_Tab: move(event.modifierFlags.contains(.shift) ? -1 : 1)
        case kVK_DownArrow: moveRow(1)
        case kVK_UpArrow: moveRow(-1)
        default:
            // Option is often still held, so the key is read as if it weren't. Arrow and function keys come as
            // characters too, from a range set aside for them.
            guard event.modifierFlags.intersection([.command, .control]).subtracting(held).isEmpty,
                  let typed = event.charactersIgnoringModifiers, typed.count == 1, let character = typed.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(character), !(0xF700...0xF8FF).contains(character.value) else { return }
            search(query + typed)
        }
    }

    /// Shows the pictures from last time at once, then replaces each with a fresh one, starting over
    /// with the windows now in the grid. A window with several tabs in the grid is taken once.
    private func takePictures() {
        pictureTask?.cancel()
        pictures = pictures.filter { picture in all.contains { $0.id == picture.key } }
        grid.pictures = pictures
        var taken = fresh
        let windows = windows.filter { taken.insert($0.id).inserted }
        let width = grid.pictureWidth * (screen?.backingScaleFactor ?? 2)
        pictureTask = Task { @MainActor [weak self] in
            guard let content = await Snapshot.content(), !Task.isCancelled else { return }
            // Four at a time. One by one, the last cells of a full grid waited on every picture before theirs,
            // and more than four at once was no faster.
            await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
                var waiting = windows.makeIterator()
                var taking = 0
                while true {
                    while taking < 4, let window = waiting.next() {
                        group.addTask { (window.id, await Snapshot.take(window, from: content, width: width)) }
                        taking += 1
                    }
                    guard let (id, image) = await group.next() else { break }
                    taking -= 1
                    guard !Task.isCancelled, let self else { return group.cancelAll() }
                    self.fresh.insert(id)
                    self.pictures[id] = image
                    self.grid.pictures = self.pictures
                }
            }
        }
    }

    private func noteOrder() {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var stacked: [(id: CGWindowID, app: pid_t, frame: NSRect)] = all.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap(CGRect.init(dictionaryRepresentation:)),
                  bounds.height >= 60 else { return nil }
            // Turned over, so the origin is at the bottom left as the dialog test expects.
            return (id, info[kCGWindowOwnerPID as String] as? pid_t ?? 0,
                    NSRect(x: bounds.minX, y: -bounds.maxY, width: bounds.width, height: bounds.height))
        }
        // A full-screen window's toolbar and anything attached to a window sit in front of the window in use.
        let parts = WindowList.toolbars(among: stacked)
            .union(WindowList.serverFacts(CGSMainConnectionID(), stacked.map(\.id)).attached)
        stacked.removeAll { parts.contains($0.id) }
        // A Save dialog is in front of its window, but the window is the one in use. The window list leaves dialogs out too.
        let showing = stacked.enumerated().filter { index, window in
            !(index + 1 < stacked.count && window.app == stacked[index + 1].app
                && WindowList.isDialog(window.frame, attachedTo: stacked[index + 1].frame))
        }.map(\.element)
        guard let front = showing.first?.id else { return }
        if recent.first != front {
            recent.removeAll { $0 == front }
            recent.insert(front, at: 0)
        }
        recent += showing.map(\.id).filter { !recent.contains($0) }
        // Among one app's windows, macOS's order is the truth: it knows about clicks that nothing announces.
        // Across apps it isn't, because switching to an app brings all its windows forward at once.
        for ids in Dictionary(grouping: showing, by: \.app).values.map({ $0.map(\.id) }) {
            let places = recent.indices.filter { ids.contains(recent[$0]) }
            for (place, id) in zip(places, ids) { recent[place] = id }
        }
        // A window left out as a dialog may be an ordinary one that only looks like it, such as Settings centered
        // over a larger window. Remembered second, it counts once it is no longer in front. A real dialog never
        // shows in the window list, so it drops out.
        if let first = stacked.first?.id, first != front {
            recent.removeAll { $0 == first }
            recent.insert(first, at: 1)
        }
        // Closed windows sink to the end and drop off.
        recent = Array(recent.prefix(500))
    }
}

/// The windows as a grid of small pictures, each with its app's icon, its title and where it is.
private final class GridView: NSView {
    private static let edge: CGFloat = 14, inset: CGFloat = 10, textHeight: CGFloat = 44, queryHeight: CGFloat = 36
    private static let footHeight: CGFloat = 18

    var onKey: ((NSEvent) -> Void)?
    var onChoose: (() -> Void)?
    var onSelect: (() -> Void)?
    var pictures: [CGWindowID: CGImage] = [:] { didSet { needsDisplay = true } }
    var selected = 0 {
        didSet {
            // Scrolls just far enough to show it.
            let row = selected / columns
            firstRow = min(max(firstRow, row - rows + 1), row)
            needsDisplay = true
            onSelect?()
            announceSelection()
        }
    }
    private(set) var columns = 1
    /// How many rows show at once, and which is at the top.
    private var rows = 1
    private var firstRow = 0 { didSet { needsDisplay = true } }
    private var scrolled: CGFloat = 0
    private var windows: [FoundWindow] = []
    /// What the user typed, shown above the windows it found.
    private var query = ""
    /// The switcher's text field shows the typing, so only room is left for it.
    private var typedInField = false
    /// Where the typing shows.
    var queryLine: NSRect {
        NSRect(x: Self.edge + Self.inset, y: Self.edge, width: bounds.width - 2 * (Self.edge + Self.inset), height: 26)
    }
    private var cell = NSSize.zero

    override var isFlipped: Bool { true }
    /// A click must not take the keyboard away from the text field.
    override var acceptsFirstResponder: Bool { !typedInField }

    /// How wide a window's picture is drawn, at most.
    var pictureWidth: CGFloat { cell.width - 2 * Self.inset }
    private var pictureHeight: CGFloat { pictureWidth * 0.62 }

    private var allRows: Int { (windows.count + columns - 1) / columns }
    /// The windows on the rows that show.
    private var showing: Range<Int> { min(firstRow * columns, windows.count)..<min((firstRow + rows) * columns, windows.count) }

    /// Lays out every window with room for `cells` of them, smaller when there are many, and returns the size
    /// the grid needs. When even the smallest layout has no room for them all, the rest scroll into view.
    func fit(_ windows: [FoundWindow], roomFor cells: Int, typedInField: Bool, within space: NSSize) -> NSSize {
        self.typedInField = typedInField
        self.windows = windows
        query = ""
        var width: CGFloat = 240, fitting = 1, needed = 1
        repeat {
            cell.width = width
            cell.height = pictureHeight + Self.textHeight + 2 * Self.inset
            columns = max(1, min(cells, Int((space.width - 2 * Self.edge) / cell.width)))
            needed = (cells + columns - 1) / columns
            fitting = max(1, Int((space.height - 2 * Self.edge - Self.queryHeight - Self.footHeight) / cell.height))
            width -= 20
        } while needed > fitting && width >= 120
        // When they all fit, the rows share them as evenly as the screen's width allows, so a wide screen
        // doesn't fill one row and leave a single window on the next.
        // The cells may include room kept for tabs, and that room must not push a window onto a row of its own either.
        if needed > 0, needed <= fitting {
            let filled = max(1, (windows.count + columns - 1) / columns)
            columns = max((cells + needed - 1) / needed, (windows.count + filled - 1) / filled)
        }
        rows = min(needed, fitting)
        firstRow = 0
        scrolled = 0
        needsDisplay = true
        // Wide enough to read the typing, and tall enough to say that no windows are open.
        // Room for the count of windows out of view is always left, because a search can find more tabs than fit.
        return NSSize(width: max(CGFloat(columns) * cell.width + 2 * Self.edge, 340),
                      height: CGFloat(rows) * cell.height + 2 * Self.edge + Self.queryHeight + (windows.isEmpty ? 44 : Self.footHeight))
    }

    /// Shows what a search found in the layout the grid already has.
    func show(_ windows: [FoundWindow], for query: String) {
        self.windows = windows
        self.query = query
        firstRow = 0
        scrolled = 0
        needsDisplay = true
    }

    private func frame(of index: Int) -> NSRect {
        // Centered, for when the panel is wider than its few windows.
        let left = (bounds.width - CGFloat(columns) * cell.width) / 2
        return NSRect(x: left + CGFloat(index % columns) * cell.width,
                      y: Self.edge + Self.queryHeight + CGFloat(index / columns - firstRow) * cell.height,
                      width: cell.width, height: cell.height)
    }

    /// Where a window is, as shown under its title.
    private func place(of window: FoundWindow) -> String {
        // Most windows sit behind another, so here that says nothing.
        let place = window.place == .visible ? window.screen.localizedName : window.whereabouts
        return window.tab == nil ? place : "Tab · \(place)"
    }

    private func spoken(_ window: FoundWindow) -> String {
        [window.appName, window.title, place(of: window)].compactMap { $0 }.joined(separator: ", ")
    }

    private var cells: [NSAccessibilityElement] = []

    /// The keyboard's focus stays where the typing goes, so VoiceOver has to be told which window is selected.
    /// Announcements are posted on the app, as Apple's header asks.
    func announceSelection() {
        guard windows.indices.contains(selected), window?.isVisible == true else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: spoken(windows[selected]), .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    // VoiceOver can't read a drawn grid, so each window showing is described to it.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Windows" }
    override func accessibilityChildren() -> [Any]? {
        // Kept, because nothing else holds on to them while VoiceOver reads them.
        cells = showing.map { index in
            let frame = window?.convertToScreen(convert(frame(of: index), to: nil)) ?? .zero
            let cell = NSAccessibilityElement.element(withRole: .staticText, frame: frame, label: spoken(windows[index]),
                                                      parent: self) as! NSAccessibilityElement
            cell.setAccessibilitySelected(index == selected)
            return cell
        }
        return cells
    }

    override func keyDown(with event: NSEvent) { onKey?(event) }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = showing.first(where: { frame(of: $0).contains(point) }) else { return }
        selected = index
        onChoose?()
    }

    override func scrollWheel(with event: NSEvent) {
        scrolled -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)
        let step = Int(scrolled / cell.height)
        guard step != 0 else { return }
        scrolled -= CGFloat(step) * cell.height
        firstRow = min(max(firstRow + step, 0), max(allRows - rows, 0))
    }

    override func draw(_ dirtyRect: NSRect) {
        // The panel's material lets a bright window behind it wash out the text, so steady it.
        NSColor.windowBackgroundColor.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        if !typedInField {
            // With a key held there is no text field, so this also says that typing works.
            (query.isEmpty ? "Type to find a window" : query).draw(in: queryLine, withAttributes: [
                .font: NSFont.systemFont(ofSize: 20), .paragraphStyle: paragraph,
                .foregroundColor: query.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ])
        }
        if windows.isEmpty {
            // With neither permission only app names are searched, which someone typing a title can't tell.
            // Set Up… is the menu item that turns them on.
            let searchesTitles = WindowAccess.isAllowed || Snapshot.isAllowed
            let text = query.trimmingCharacters(in: .whitespaces).isEmpty ? "No windows are open"
                : searchesTitles ? "No open window matches" : "No app matches. Titles need Set Up…"
            text.draw(in: queryLine.offsetBy(dx: 0, dy: Self.queryHeight + 6),
                      withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
        }
        if allRows > rows {
            let (above, below) = (showing.lowerBound, windows.count - showing.upperBound)
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            [above > 0 ? "\(above) above" : nil, below > 0 ? "\(below) more below" : nil].compactMap { $0 }.joined(separator: "  ·  ").draw(
                in: NSRect(x: 0, y: bounds.maxY - Self.edge - Self.footHeight + 6, width: bounds.width, height: 14),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                 .paragraphStyle: centered])
        }
        for index in showing {
            let window = windows[index]
            let frame = frame(of: index)
            if index == selected {
                // Lit, like the window itself on the screen: brighter than the panel, with light spilling around it.
                // The light alone is too faint to find at a glance, on a pale panel most of all, so a rim marks it too.
                let highlight = NSBezierPath(roundedRect: frame.insetBy(dx: 2, dy: 2), xRadius: 12, yRadius: 12)
                let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                NSGraphicsContext.saveGraphicsState()
                let around = NSBezierPath(rect: bounds)
                around.append(highlight)
                around.windingRule = .evenOdd
                around.addClip()
                let glow = NSShadow()
                glow.shadowColor = NSColor.white.withAlphaComponent(isDark ? 0.55 : 0.95)
                glow.shadowBlurRadius = 14
                glow.set()
                NSColor.white.setFill()
                highlight.fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.white.withAlphaComponent(isDark ? 0.12 : 0.85).setFill()
                highlight.fill()
                highlight.lineWidth = 2
                NSColor.labelColor.withAlphaComponent(0.5).setStroke()
                highlight.stroke()
            }
            let content = frame.insetBy(dx: Self.inset, dy: Self.inset)
            let area = NSRect(x: content.minX, y: content.minY, width: content.width, height: pictureHeight)
            let icon = window.app.icon ?? NSImage()
            if let picture = pictures[window.id] {
                let scale = min(area.width / CGFloat(picture.width), area.height / CGFloat(picture.height))
                let size = NSSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
                let rect = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
                let outline = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
                NSGraphicsContext.saveGraphicsState()
                outline.addClip()
                NSImage(cgImage: picture, size: size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                                                           respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
                NSColor.labelColor.withAlphaComponent(0.2).setStroke()
                outline.stroke()
            } else {
                // No picture without Screen Recording, or of a window macOS can't picture right now.
                let side = min(area.height * 0.8, 96)
                icon.draw(in: NSRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side), from: .zero,
                          operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }

            let text = NSRect(x: content.minX, y: area.maxY + 8, width: content.width, height: Self.textHeight - 8)
            icon.draw(in: NSRect(x: text.minX, y: text.minY, width: 16, height: 16), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            (window.title ?? window.appName).draw(
                in: NSRect(x: text.minX + 22, y: text.minY, width: text.width - 22, height: 17),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor,
                                 .paragraphStyle: paragraph])
            place(of: window).draw(
                in: NSRect(x: text.minX + 22, y: text.minY + 19, width: text.width - 22, height: 15),
                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                                 .paragraphStyle: paragraph])
        }
    }
}
