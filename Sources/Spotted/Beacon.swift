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
            view.needsDisplay = true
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

private final class BeaconView: NSView {
    var matches: [FoundWindow] = []
    var selectedID: CGWindowID?
    /// A picture of the selected window, drawn over whatever covers it.
    var snapshot: CGImage?

    override func draw(_ dirtyRect: NSRect) {
        guard let origin = window?.frame.origin else { return }
        NSColor.black.withAlphaComponent(0.55).setFill()
        bounds.fill()

        // The selected window is drawn last so its light and label stay on top.
        let ordered = matches.filter { $0.id != selectedID } + matches.filter { $0.id == selectedID }
        func path(of found: FoundWindow) -> NSBezierPath {
            NSBezierPath(roundedRect: found.frame.offsetBy(dx: -origin.x, dy: -origin.y), xRadius: 12, yRadius: 12)
        }
        // The others found stay a little dimmed, so the selected window is the brightest thing on the
        // screen even when it lies over one of them and its white light would not show on a white page.
        for found in ordered where found.coveredBy == nil {
            NSGraphicsContext.current?.compositingOperation = .clear
            path(of: found).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            guard found.id != selectedID else { continue }
            NSColor.black.withAlphaComponent(0.25).setFill()
            path(of: found).fill()
        }
        for found in ordered {
            let isSelected = found.id == selectedID
            let rect = found.frame.offsetBy(dx: -origin.x, dy: -origin.y)
            // A window on another monitor lights that one only, or the light would say it is here.
            guard rect.intersects(bounds) else { continue }
            let shape = path(of: found)
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 13, yRadius: 13)
            outline.lineWidth = 2

            // Light spills from behind the window onto the dimmed screen: a shadow, in white, of a shape
            // that is itself clipped away. The selected window is lit brightly, the others found faintly.
            // It stays off the other windows that show through, or it would white out their edges. The
            // selected window, when it shows on top, still lights one it overlaps, or it would have no
            // light at all there.
            let onTop = isSelected && (found.coveredBy == nil || snapshot != nil)
            NSGraphicsContext.saveGraphicsState()
            for other in ordered where other.id == found.id
                || (other.coveredBy == nil && !(onTop && other.frame.intersects(found.frame))) {
                let around = NSBezierPath(rect: bounds)
                around.append(path(of: other))
                around.windingRule = .evenOdd
                around.addClip()
            }
            let glow = NSShadow()
            glow.shadowColor = NSColor.white.withAlphaComponent(isSelected ? 0.85 : 0.5)
            glow.shadowBlurRadius = isSelected ? 50 : 18
            glow.set()
            NSColor.white.setFill()
            for _ in 0..<(isSelected ? 2 : 1) { shape.fill() }
            NSGraphicsContext.restoreGraphicsState()

            if isSelected, let snapshot {
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                NSImage(cgImage: snapshot, size: rect.size).draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            } else if found.coveredBy != nil {
                // Something else is showing here, so mark the spot instead of lighting it up.
                NSColor.white.withAlphaComponent(isSelected ? 0.22 : 0.08).setFill()
                shape.fill()
                outline.setLineDash([14, 8], count: 2, phase: 0)
            }
            NSColor.white.withAlphaComponent(isSelected ? 0.85 : 0.5).setStroke()
            outline.stroke()
        }
        // The grid names the other windows found, and their labels would pile up where windows overlap.
        if let selected = ordered.last, selected.id == selectedID {
            drawLabel(for: selected, in: selected.frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds))
        }
    }

    private func drawLabel(for found: FoundWindow, in rect: NSRect) {
        guard !rect.isEmpty else { return }
        var text = found.title ?? found.appName
        if let cover = found.coveredBy, snapshot == nil { text += "  ·  behind \(cover)" }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
        ])
        let size = label.size()
        let width = min(ceil(size.width) + 28, max(rect.width - 24, 60))
        let pill = NSRect(x: rect.minX + 12, y: rect.maxY - size.height - 26, width: width, height: size.height + 14)
        NSGraphicsContext.saveGraphicsState()
        let lift = NSShadow()
        lift.shadowColor = NSColor.black.withAlphaComponent(0.35)
        lift.shadowBlurRadius = 10
        lift.shadowOffset = NSSize(width: 0, height: -2)
        lift.set()
        NSColor.white.withAlphaComponent(0.95).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        label.draw(in: pill.insetBy(dx: 14, dy: 7))
    }
}
