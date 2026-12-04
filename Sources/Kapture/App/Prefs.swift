import Foundation

enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpg
    var id: String { rawValue }
    var fileExtension: String { rawValue }
}

/// UserDefaults-backed preferences. SwiftUI views use @AppStorage with the same keys.
enum CrosshairStyle: String, CaseIterable, Identifiable {
    case none, invert, short, accent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "None"
        case .invert: return "Hairline (inverts)"
        case .short: return "Short cross"
        case .accent: return "Accent color line"
        }
    }
}

enum Prefs {
    enum Key {
        static let copyToClipboard = "copyToClipboard"
        static let saveToFile = "saveToFile"
        static let saveFolder = "saveFolder"
        static let imageFormat = "imageFormat"
        static let showThumbnail = "showThumbnail"
        static let thumbnailDuration = "thumbnailDuration"
        static let playSound = "playSound"
        static let windowShadow = "windowShadow"
        static let ocrShowWindow = "ocrShowWindow"
        static let webCaptureWidth = "webCaptureWidth"
        static let didOnboard = "didOnboard"
        static let crosshairStyle = "crosshairStyle"
    }

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.copyToClipboard: true,
            Key.saveToFile: true,
            Key.saveFolder: defaultFolder.path,
            Key.imageFormat: ImageFormat.png.rawValue,
            Key.showThumbnail: true,
            Key.thumbnailDuration: 30.0,
            Key.playSound: true,
            Key.windowShadow: true,
            Key.ocrShowWindow: true,
            Key.webCaptureWidth: 1280.0,
            Key.didOnboard: false,
            Key.crosshairStyle: CrosshairStyle.invert.rawValue,
        ])
    }

    private static var d: UserDefaults { .standard }

    static var copyToClipboard: Bool { d.bool(forKey: Key.copyToClipboard) }
    static var saveToFile: Bool { d.bool(forKey: Key.saveToFile) }
    static var saveFolderURL: URL {
        let raw = d.string(forKey: Key.saveFolder) ?? defaultFolder.path
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
    }
    static var imageFormat: ImageFormat { ImageFormat(rawValue: d.string(forKey: Key.imageFormat) ?? "png") ?? .png }
    static var showThumbnail: Bool { d.bool(forKey: Key.showThumbnail) }
    /// Seconds the bottom-right preview stays. 0 = until dismissed.
    static var thumbnailDuration: Double { d.double(forKey: Key.thumbnailDuration) }
    static var playSound: Bool { d.bool(forKey: Key.playSound) }
    static var windowShadow: Bool { d.bool(forKey: Key.windowShadow) }
    static var ocrShowWindow: Bool { d.bool(forKey: Key.ocrShowWindow) }
    static var crosshairStyle: CrosshairStyle {
        CrosshairStyle(rawValue: d.string(forKey: Key.crosshairStyle) ?? "") ?? .invert
    }
    static var webCaptureWidth: Double { d.double(forKey: Key.webCaptureWidth) }
}
