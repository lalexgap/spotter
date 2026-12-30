import AppKit

/// Dims every monitor and lights up the matching windows. Clicks pass through.
final class Beacon {
    private var overlays: [NSWindow] = []

    func show(_ matches: [(number: Int, window: FoundWindow)], selected: FoundWindow?, snapshot: CGImage?) {
        let screens = NSScreen.screens
        if overlays.map(\.frame) != screens.map(\.frame) {
            hide()
            overlays = screens.map(makeOverlay)
        }
        for overlay in overlays {
            let view = overlay.contentView as! BeaconView
            view.matches = matches.filter {
                $0.window.place == .visible || (snapshot != nil && $0.window.id == selected?.id)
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
    var matches: [(number: Int, window: FoundWindow)] = []
    var selectedID: CGWindowID?
    /// A picture of the selected window, drawn over whatever covers it.
    var snapshot: CGImage?

    override func draw(_ dirtyRect: NSRect) {
        guard let origin = window?.frame.origin else { return }
        NSColor.black.withAlphaComponent(0.55).setFill()
        bounds.fill()

        // The selected window is drawn last so its outline and label stay on top.
        let ordered = matches.filter { $0.window.id != selectedID } + matches.filter { $0.window.id == selectedID }
        NSGraphicsContext.current?.compositingOperation = .clear
        for (_, found) in ordered where found.coveredBy == nil {
            NSBezierPath(roundedRect: found.frame.offsetBy(dx: -origin.x, dy: -origin.y), xRadius: 12, yRadius: 12).fill()
        }
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        for (_, found) in ordered {
            let isSelected = found.id == selectedID
            let rect = found.frame.offsetBy(dx: -origin.x, dy: -origin.y)
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 13, yRadius: 13)
            outline.lineWidth = isSelected ? 6 : 3
            if isSelected, let snapshot {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
                NSImage(cgImage: snapshot, size: rect.size).draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            } else if found.coveredBy != nil {
                // Something else is showing here, so tint the spot instead of lighting it up.
                NSColor.systemYellow.withAlphaComponent(isSelected ? 0.3 : 0.12).setFill()
                outline.fill()
                outline.setLineDash([14, 8], count: 2, phase: 0)
            }
            NSColor.systemYellow.withAlphaComponent(isSelected ? 1 : 0.6).setStroke()
            outline.stroke()
        }
        for (number, found) in ordered {
            let isSelected = found.id == selectedID
            if snapshot != nil, !isSelected, let selected = ordered.last?.window, selected.frame.intersects(found.frame) { continue }
            let rect = found.frame.offsetBy(dx: -origin.x, dy: -origin.y)
            drawLabel(for: found, number: number, isSelected: isSelected, in: rect.intersection(bounds))
        }
    }

    private func drawLabel(for found: FoundWindow, number: Int, isSelected: Bool, in rect: NSRect) {
        guard !rect.isEmpty else { return }
        var text = "\(number)  \(found.title ?? found.appName)"
        if let cover = found.coveredBy, !(isSelected && snapshot != nil) { text += "  ·  behind \(cover)" }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: isSelected ? 20 : 15, weight: .semibold),
            .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
        ])
        let size = label.size()
        let width = min(ceil(size.width) + 28, max(rect.width - 24, 60))
        let pill = NSRect(x: rect.minX + 12, y: rect.maxY - size.height - 26, width: width, height: size.height + 14)
        NSColor.systemYellow.withAlphaComponent(isSelected ? 1 : 0.85).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        label.draw(in: pill.insetBy(dx: 14, dy: 7))
    }
}
