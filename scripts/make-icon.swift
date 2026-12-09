// Draws the app icon and writes Resources/AppIcon.icns. Usage: swift scripts/make-icon.swift
// Every size is rendered from the vector drawing (no downscaling), on Apple's 1024 grid:
// an 824 pt squircle with a drop shadow, viewfinder brackets and a lens.
import AppKit

func drawIcon(_ ctx: CGContext, size: Int) {
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)

    // Superellipse (n = 5), close to the macOS icon shape.
    let tile = CGMutablePath()
    let (c, r, n) = (CGFloat(512), CGFloat(412), 5.0)
    for i in 0..<720 {
        let t = Double(i) / 720 * 2 * .pi
        let (ct, st) = (cos(t), sin(t))
        let x = c + r * CGFloat(copysign(pow(abs(ct), 2 / n), ct))
        let y = c + r * CGFloat(copysign(pow(abs(st), 2 / n), st))
        i == 0 ? tile.move(to: CGPoint(x: x, y: y)) : tile.addLine(to: CGPoint(x: x, y: y))
    }
    tile.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 20 * s, color: CGColor(gray: 0, alpha: 0.3))
    ctx.addPath(tile)
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
        CGColor(srgbRed: 0.33, green: 0.52, blue: 1.00, alpha: 1),
        CGColor(srgbRed: 0.20, green: 0.18, blue: 0.80, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    ctx.setShadow(offset: CGSize(width: 0, height: -6 * s), blur: 16 * s, color: CGColor(gray: 0, alpha: 0.25))
    ctx.setStrokeColor(.white)
    ctx.setFillColor(.white)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)  // one shadow for all glyphs

    // Viewfinder corner brackets.
    let (lo, hi, arm) = (CGFloat(262), CGFloat(762), CGFloat(130))
    ctx.setLineWidth(58)
    for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1, 1), (lo, hi, 1, -1), (hi, hi, -1, -1)] {
        ctx.move(to: CGPoint(x: x, y: y + arm * dy))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x + arm * dx, y: y))
    }
    ctx.strokePath()

    // Lens: ring and pupil.
    ctx.setLineWidth(46)
    ctx.strokeEllipse(in: CGRect(x: 512 - 118, y: 512 - 118, width: 236, height: 236))
    ctx.fillEllipse(in: CGRect(x: 512 - 46, y: 512 - 46, width: 92, height: 92))

    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    drawIcon(ctx, size: size)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let out = root.appendingPathComponent("Resources/AppIcon.icns")
try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(out.path)")
