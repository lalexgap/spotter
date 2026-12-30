// Draws the app icon and writes AppIcon.icns beside this file. Run `swift make-icon.swift` after changing it.
import AppKit

/// The icon on a 1024-point canvas, as macOS expects it: an 824-point body with room around it for the shadow.
func draw(in context: CGContext) {
    let dark = CGColor(gray: 0.085, alpha: 1)
    // A square with continuously curved corners.
    let body = CGMutablePath()
    for step in 0..<360 {
        let angle = CGFloat(step) * .pi / 180
        func reach(_ value: CGFloat) -> CGFloat { 412 * (value < 0 ? -1 : 1) * pow(abs(value), 0.4) }
        let point = CGPoint(x: 512 + reach(cos(angle)), y: 512 + reach(sin(angle)))
        step == 0 ? body.move(to: point) : body.addLine(to: point)
    }
    body.closeSubpath()

    context.saveGState()
    // A shadow is measured in pixels whatever the canvas is scaled by, so scale it by hand.
    let scale = context.ctm.a
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: CGColor(gray: 0, alpha: 0.28))
    context.addPath(body)
    context.setFillColor(CGColor(red: 1, green: 0.84, blue: 0.1, alpha: 1))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(body)
    context.clip()
    let yellows = [CGColor(red: 1, green: 0.91, blue: 0.24, alpha: 1), CGColor(red: 1, green: 0.79, blue: 0.04, alpha: 1)]
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: yellows as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.restoreGState()

    // The viewfinder: four corner brackets around a dot.
    let near: CGFloat = 282, far: CGFloat = 742, arm: CGFloat = 112, radius: CGFloat = 44
    for (x, y, across, up) in [(near, near, 1, 1), (far, near, -1, 1), (near, far, 1, -1), (far, far, -1, -1)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        context.move(to: CGPoint(x: x + across * arm, y: y))
        context.addLine(to: CGPoint(x: x + across * radius, y: y))
        context.addQuadCurve(to: CGPoint(x: x, y: y + up * radius), control: CGPoint(x: x, y: y))
        context.addLine(to: CGPoint(x: x, y: y + up * arm))
    }
    context.setStrokeColor(dark)
    context.setLineWidth(60)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
    context.setFillColor(dark)
    context.fillEllipse(in: CGRect(x: 512 - 108, y: 512 - 108, width: 216, height: 216))
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(in: context)
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", folder.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
