import AppKit

/// Dims every monitor and lights up the matching windows. Clicks pass through.
final class Beacon {
    private var overlays: [NSWindow] = []

    func show(_ matches: [FoundWindow], selected: FoundWindow?, snapshot: CGImage?) {
        let screens = NSScreen.screens
        if overlays.map(\.frame) != screens.map(\.frame) {
            hide()
            overlays = screens.map(makeOverlay)
        }
        for overlay in overlays {
            let view = overlay.contentView as! BeaconView
            view.matches = matches.filter {
                $0.place == .visible || (snapshot != nil && $0.id == selected?.id)
            }
            view.selectedID = selected?.id
            view.snapshot = snapshot
            view.update()
            overlay.orderFrontRegardless()
        }
    }

    func hide() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
    }

    private func makeOverlay(_ screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.backgroundColor = .clear
        window.isOpaque = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = BeaconView()
        window.setFrame(screen.frame, display: false)
        return window
    }
}

/// Built from layers, not drawn: blurring the light for a large window on a large monitor took the
/// processor over 100 ms each time the selection moved, and layers leave it to the window server.
private final class BeaconView: NSView {
    var matches: [FoundWindow] = []
    var selectedID: CGWindowID?
    /// A picture of the selected window, shown over whatever covers it.
    var snapshot: CGImage?
    private let label = LabelView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Rebuilds the layers for the windows found.
    func update() {
        guard let layer, let origin = window?.frame.origin else { return }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.sublayers?.filter { $0 !== label.layer }.forEach { $0.removeFromSuperlayer() }

        func rect(of found: FoundWindow) -> CGRect { found.frame.offsetBy(dx: -origin.x, dy: -origin.y) }
        func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
            let radius = min(radius, rect.width / 2, rect.height / 2)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        func shape(of found: FoundWindow) -> CGPath { rounded(rect(of: found), 12) }
        func add(_ sublayer: CALayer, to parent: CALayer? = nil) {
            sublayer.contentsScale = scale
            (parent ?? layer).insertSublayer(sublayer, below: parent == nil ? label.layer : nil)
        }
        func filled(_ path: CGPath, _ color: NSColor) -> CAShapeLayer {
            let filled = CAShapeLayer()
            filled.path = path
            filled.fillColor = color.cgColor
            return filled
        }
        /// A layer that shows its sublayers everywhere but inside `hole`.
        func group(outside hole: CGPath) -> CALayer {
            let group = CALayer()
            group.frame = bounds
            group.mask = filled(CGPath(rect: bounds, transform: nil).subtracting(hole), .black)
            group.mask?.contentsScale = scale
            add(group)
            return group
        }
        func union(_ windows: [FoundWindow]) -> CGPath {
            windows.reduce(CGMutablePath() as CGPath) { $0.union(shape(of: $1)) }
        }

        let selected = matches.first { $0.id == selectedID }
        let others = matches.filter { $0.id != selectedID }
        let showing = matches.filter { $0.coveredBy == nil }
        let showingThrough = union(showing)

        // The windows that show through are left clear. The others found stay a little dimmed, so the
        // selected window is the brightest thing on the screen even when it lies over one of them and its
        // white light would not show on a white page.
        add(filled(CGPath(rect: bounds, transform: nil).subtracting(showingThrough), NSColor.black.withAlphaComponent(0.55)))
        var dimmed = union(others.filter { $0.coveredBy == nil })
        if let selected, selected.coveredBy == nil { dimmed = dimmed.subtracting(shape(of: selected)) }
        add(filled(dimmed, NSColor.black.withAlphaComponent(0.25)))

        // Light spills from behind each window onto the dimmed screen: the shadow, in white, of a shape
        // that is itself masked away. The selected window is lit brightly, the others found faintly.
        // It stays off the other windows that show through, or it would white out their edges.
        func light(_ found: FoundWindow, in group: CALayer) {
            let isSelected = found.id == selectedID
            for _ in 0..<(isSelected ? 2 : 1) {
                let glow = CALayer()
                glow.frame = bounds
                glow.shadowPath = shape(of: found)
                glow.shadowColor = NSColor.white.cgColor
                glow.shadowOpacity = isSelected ? 0.85 : 0.5
                glow.shadowRadius = isSelected ? 25 : 9
                glow.shadowOffset = .zero
                add(glow, to: group)
            }
        }
        func mark(_ found: FoundWindow) {
            let isSelected = found.id == selectedID
            let outline = CAShapeLayer()
            outline.path = rounded(rect(of: found).insetBy(dx: -1, dy: -1), 13)
            outline.fillColor = nil
            outline.strokeColor = NSColor.white.withAlphaComponent(isSelected ? 0.85 : 0.5).cgColor
            outline.lineWidth = 2
            if isSelected, let snapshot {
                let picture = CALayer()
                picture.frame = rect(of: found)
                picture.contents = snapshot
                picture.cornerRadius = 12
                picture.masksToBounds = true
                add(picture)
            } else if found.coveredBy != nil {
                // Something else is showing here, so mark the spot instead of lighting it up.
                add(filled(shape(of: found), NSColor.white.withAlphaComponent(isSelected ? 0.22 : 0.08)))
                outline.lineDashPattern = [14, 8]
            }
            add(outline)
        }
        // A window on another monitor lights that one only, or the light would say it is here.
        let here = others.filter { rect(of: $0).intersects(bounds) }
        let lit = group(outside: showingThrough)
        for found in here where found.coveredBy == nil { light(found, in: lit) }
        for found in here where found.coveredBy != nil { light(found, in: group(outside: showingThrough.union(shape(of: found)))) }
        here.forEach(mark)

        // The selected window comes last so its light and label stay on top. When it shows on top, it
        // still lights a window it overlaps, or it would have no light at all there.
        label.isHidden = true
        guard let selected, rect(of: selected).intersects(bounds) else { return }
        let onTop = selected.coveredBy == nil || snapshot != nil
        let apart = onTop ? showing.filter { !$0.frame.intersects(selected.frame) } : showing
        light(selected, in: group(outside: union(apart).union(shape(of: selected))))
        mark(selected)
        // The grid names the other windows found, and their labels would pile up where windows overlap.
        var text = selected.title ?? selected.appName
        if let cover = selected.coveredBy, snapshot == nil { text += "  ·  behind \(cover)" }
        label.show(text, in: rect(of: selected).intersection(bounds))
    }
}

/// The selected window's name, on a white pill at its top left corner.
private final class LabelView: NSView {
    private var text = NSAttributedString()
    /// Room for the pill's shadow.
    private let margin: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ string: String, in rect: NSRect) {
        guard !rect.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        text = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
        ])
        let size = text.size()
        let width = min(ceil(size.width) + 28, max(rect.width - 24, 60))
        let pill = NSRect(x: rect.minX + 12, y: rect.maxY - size.height - 26, width: width, height: size.height + 14)
        frame = pill.insetBy(dx: -margin, dy: -margin)
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: margin, dy: margin)
        NSGraphicsContext.saveGraphicsState()
        let lift = NSShadow()
        lift.shadowColor = NSColor.black.withAlphaComponent(0.35)
        lift.shadowBlurRadius = 10
        lift.shadowOffset = NSSize(width: 0, height: -2)
        lift.set()
        NSColor.white.withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        text.draw(in: pill.insetBy(dx: 14, dy: 7))
    }
}
