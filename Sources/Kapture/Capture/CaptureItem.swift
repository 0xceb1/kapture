import AppKit

/// One screenshot moving through the app (thumbnail → editor → pin …).
@MainActor
final class CaptureItem: Identifiable {
    let id = UUID()
    var image: CGImage
    let pps: CGFloat
    let date = Date()
    /// Where it was saved (if auto-save is on or the user saved it).
    var fileURL: URL?
    /// Where on screen it came from, in AppKit global coords (used to pin it in place).
    var originRect: NSRect?
    private var tempURL: URL?

    /// Scratch files for drag & drop and sharing; cleared at launch and quit.
    static let tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("Kapture", isDirectory: true)

    static func removeTempFiles() { try? FileManager.default.removeItem(at: tempDirectory) }

    init(image: CGImage, pps: CGFloat, originRect: NSRect? = nil) {
        self.image = image
        self.pps = pps
        self.originRect = originRect
    }

    var nsImage: NSImage { ImageUtils.nsImage(image, pps: pps) }
    var pointSize: CGSize { CGSize(width: CGFloat(image.width) / pps, height: CGFloat(image.height) / pps) }

    /// A file URL suitable for drag & drop.
    func dragURL() -> URL? {
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) { return fileURL }
        if let tempURL { return tempURL }
        let url = Self.tempDirectory.appendingPathComponent(ImageUtils.fileName(for: date) + ".png")
        do {
            try ImageUtils.save(image, pps: pps, to: url, format: .png)
            tempURL = url
            return url
        } catch {
            return nil
        }
    }

    func saveToDefaultFolder() throws -> URL {
        let url = try ImageUtils.saveToDefaultFolder(image, pps: pps, date: date)
        fileURL = url
        return url
    }

    /// Replaces the image (after editing) and rewrites the saved file if one exists.
    func update(image newImage: CGImage) {
        image = newImage
        tempURL = nil
        if let fileURL {
            _ = try? ImageUtils.save(newImage, pps: pps, to: fileURL)
        }
    }
}
