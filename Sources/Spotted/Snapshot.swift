import AppKit
import ScreenCaptureKit

@_silgen_name("CGSHWCaptureWindowList")
private func CGSHWCaptureWindowList(_ connection: Int32, _ windows: UnsafePointer<CGWindowID>, _ count: Int32, _ options: UInt32) -> Unmanaged<CFArray>?

/// Pictures of windows, so a buried one can be shown on top without moving anything.
enum Snapshot {
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Lists the app in System Settings and, the first time, shows an alert.
    static func request() { CGRequestScreenCaptureAccess() }

    /// What can be pictured right now. Asking takes a moment, so ask once before taking several pictures.
    static func content() async -> SCShareableContent? {
        guard isAllowed else { return nil }
        return try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    /// `width`, in pixels, asks for a smaller picture than the window's full size.
    static func take(_ window: FoundWindow, from content: SCShareableContent? = nil, width: CGFloat? = nil) async -> CGImage? {
        var content = content
        if content == nil { content = await Self.content() }
        guard let target = content?.windows.first(where: { $0.windowID == window.id }) else { return nil }
        let full = window.screen.backingScaleFactor
        let scale = width.map { min($0 / window.frame.width, full) } ?? full
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        if let image = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration) { return image }
        // ScreenCaptureKit refuses full-screen windows on another desktop. This undocumented call takes them,
        // but it crops windows that hang off a screen, so it only fills in.
        let bestResolution: UInt32 = 1 << 8, ignoreClipShape: UInt32 = 1 << 11
        let images = CGSHWCaptureWindowList(CGSMainConnectionID(), [window.id], 1, bestResolution | ignoreClipShape)
        guard let image = (images?.takeRetainedValue() as? [CGImage])?.first else { return nil }
        // It always comes back full size, which is a lot to hold on to when a small picture was asked for.
        guard width != nil, image.width > configuration.width else { return image }
        let height = image.height * configuration.width / image.width
        let small = CGContext(data: nil, width: configuration.width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        small?.interpolationQuality = .high
        small?.draw(image, in: CGRect(x: 0, y: 0, width: configuration.width, height: height))
        return small?.makeImage() ?? image
    }
}
