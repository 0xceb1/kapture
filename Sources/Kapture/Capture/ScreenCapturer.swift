import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case noDisplay, noWindow

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "Display not found"
        case .noWindow: return "Window not found"
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// This screen's rect in global CoreGraphics coordinates (top-left origin of the primary display).
    var cgFrame: CGRect { CGDisplayBounds(displayID) }

    /// Converts a rect in this screen's top-left based local points into global AppKit coordinates.
    func appKitRect(fromLocal r: CGRect) -> NSRect {
        NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    static var underMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

@MainActor
enum ScreenCapturer {
    static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    private static func ownApps(_ content: SCShareableContent) -> [SCRunningApplication] {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.applications.filter { $0.processID == pid }
    }

    /// Captures a screen (or a sub rect of it, in local top-left points). Kapture's own windows are excluded.
    static func capture(screen: NSScreen, content: SCShareableContent, rect: CGRect? = nil) async throws -> CGImage {
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw CaptureError.noDisplay
        }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps(content), exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        let r = rect ?? CGRect(origin: .zero, size: screen.frame.size)
        config.sourceRect = r
        config.width = max(1, Int((r.width * scale).rounded()))
        config.height = max(1, Int((r.height * scale).rounded()))
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Captures a single window without the desktop behind it. Returns image + pixels-per-point.
    static func captureWindow(id: CGWindowID, shadow: Bool) async throws -> (CGImage, CGFloat) {
        let content = try await content()
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        if shadow, let shadowed = ImageUtils.addShadow(image, pps: scale) {
            return (shadowed, scale)
        }
        return (image, scale)
    }

    /// On-screen normal windows ordered front→back (CG global coords). Excludes Kapture's own windows.
    static func onScreenWindows() -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { d in
            guard let layer = d[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = d[kCGWindowOwnerPID as String] as? Int32, pid != myPID,
                  let num = d[kCGWindowNumber as String] as? UInt32,
                  let bounds = d[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            if (d[kCGWindowAlpha as String] as? Double ?? 1) < 0.05 { return nil }
            if rect.width < 30 || rect.height < 30 { return nil }
            let owner = d[kCGWindowOwnerName as String] as? String ?? ""
            let name = d[kCGWindowName as String] as? String ?? ""
            return WindowInfo(id: num, cgFrame: rect, title: name.isEmpty ? owner : "\(owner) — \(name)")
        }
    }
}

struct WindowInfo {
    let id: CGWindowID
    let cgFrame: CGRect
    let title: String
}
