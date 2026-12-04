import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum ImageUtils {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func encode(_ image: CGImage, format: ImageFormat, pps: CGFloat) -> Data? {
        let data = NSMutableData()
        let type = (format == .png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72.0 * pps,
            kCGImagePropertyDPIHeight: 72.0 * pps,
        ]
        var img = image
        if format == .jpg {
            props[kCGImageDestinationLossyCompressionQuality] = 0.9
            img = flattened(image) ?? image
        }
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Composites onto white (used for JPEG which has no alpha).
    static func flattened(_ image: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: sRGB,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.fill(r)
        ctx.draw(image, in: r)
        return ctx.makeImage()
    }

    static func copyToPasteboard(_ image: CGImage, pps: CGFloat) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: CGFloat(image.width) / pps, height: CGFloat(image.height) / pps)
        if let png = encode(image, format: .png, pps: pps) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static func fileName(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Kapture \(f.string(from: date))"
    }

    static func uniqueURL(in folder: URL, base: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(i)).\(ext)")
            i += 1
        }
        return url
    }

    @discardableResult
    static func save(_ image: CGImage, pps: CGFloat, to url: URL, format: ImageFormat? = nil) throws -> URL {
        let fmt = format ?? (url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg" ? .jpg : .png)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = encode(image, format: fmt, pps: pps) else {
            throw NSError(domain: "Kapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode image"])
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    static func saveToDefaultFolder(_ image: CGImage, pps: CGFloat, date: Date = Date()) throws -> URL {
        let fmt = Prefs.imageFormat
        let url = uniqueURL(in: Prefs.saveFolderURL, base: fileName(for: date), ext: fmt.fileExtension)
        return try save(image, pps: pps, to: url, format: fmt)
    }

    static func nsImage(_ cg: CGImage, pps: CGFloat) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / pps, height: CGFloat(cg.height) / pps))
    }

    /// Returns the best CGImage and its pixels-per-point.
    static func cgImage(from ns: NSImage) -> (CGImage, CGFloat)? {
        var rect = CGRect(origin: .zero, size: ns.size)
        guard let cg = ns.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        // Prefer the largest bitmap representation
        if let best = ns.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }),
           let bcg = best.cgImage {
            let pps = ns.size.width > 0 ? CGFloat(bcg.width) / ns.size.width : 1
            return (bcg, max(1, pps.rounded()))
        }
        let pps = ns.size.width > 0 ? CGFloat(cg.width) / ns.size.width : 1
        return (cg, max(1, pps.rounded()))
    }

    static func load(url: URL) -> (CGImage, CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72
        return (img, max(1, CGFloat((dpi / 72).rounded())))
    }

    static func crop(_ image: CGImage, toPixels rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let r = rect.integral.intersection(bounds)
        guard !r.isEmpty else { return nil }
        return image.cropping(to: r)
    }

    /// Adds a soft drop shadow around a (window) image, like macOS's window screenshots.
    static func addShadow(_ image: CGImage, pps: CGFloat) -> CGImage? {
        let pad = Int(36 * pps)
        let w = image.width + pad * 2, h = image.height + pad * 2
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace ?? sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * pps), blur: 28 * pps,
                      color: CGColor(gray: 0, alpha: 0.45))
        ctx.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// sRGB hex of one pixel.
    static func hexColor(of image: CGImage, x: Int, y: Int) -> (String, NSColor)? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let px = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(px, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let hex = String(format: "#%02X%02X%02X", data[0], data[1], data[2])
        let color = NSColor(srgbRed: CGFloat(data[0]) / 255, green: CGFloat(data[1]) / 255,
                            blue: CGFloat(data[2]) / 255, alpha: 1)
        return (hex, color)
    }

    @MainActor static func playShutter() {
        guard Prefs.playSound else { return }
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if let s = NSSound(contentsOfFile: path, byReference: true) {
            s.play()
        } else {
            NSSound(named: "Tink")?.play()
        }
    }
}

extension CGImage {
    var size: CGSize { CGSize(width: width, height: height) }
}
