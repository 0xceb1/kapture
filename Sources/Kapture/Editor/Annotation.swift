import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum Tool: String, CaseIterable, Identifiable {
    case select, arrow, line, rect, ellipse, pen, highlighter, text, counter, pixelate, blur, crop

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "scribble"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .pixelate: return "checkerboard.rectangle"
        case .blur: return "drop.halffull"
        case .crop: return "crop"
        }
    }

    var name: String {
        switch self {
        case .select: return "Select / Move"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rect: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .text: return "Text"
        case .counter: return "Counter"
        case .pixelate: return "Pixelate"
        case .blur: return "Blur"
        case .crop: return "Crop"
        }
    }

    var title: String { "\(name) (\(shortcut.uppercased()))" }

    var shortcut: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rect: return "r"
        case .ellipse: return "o"
        case .pen: return "p"
        case .highlighter: return "h"
        case .text: return "t"
        case .counter: return "n"
        case .pixelate: return "x"
        case .blur: return "b"
        case .crop: return "c"
        }
    }

    var isShape: Bool { [.arrow, .line, .rect, .ellipse, .pixelate, .blur].contains(self) }
}

/// One annotation. All geometry is in image pixel coordinates with a top-left origin.
struct Annotation: Identifiable {
    var id = UUID()
    var tool: Tool
    var p1: CGPoint
    var p2: CGPoint
    var points: [CGPoint] = []
    var color: NSColor = .systemRed
    var width: CGFloat = 4
    var filled = false
    var text = ""
    var fontSize: CGFloat = 32
    var number = 0

    var rect: CGRect {
        CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p1.x - p2.x), height: abs(p1.y - p2.y))
    }

    var font: NSFont { .systemFont(ofSize: fontSize, weight: .semibold) }

    var textAttributes: [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = fontSize * 0.08
        shadow.shadowOffset = NSSize(width: 0, height: -fontSize * 0.03)
        return [.font: font, .foregroundColor: color, .shadow: shadow]
    }

    var counterRadius: CGFloat { max(fontSize * 0.62, 10) }

    /// Rough bounds used for hit testing and selection outlines.
    var bounds: CGRect {
        switch tool {
        case .pen, .highlighter:
            guard let f = points.first else { return .zero }
            var minX = f.x, minY = f.y, maxX = f.x, maxY = f.y
            for p in points { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
            let pad = (tool == .highlighter ? width * 4 : width) / 2
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        case .text:
            let size = NSAttributedString(string: text.isEmpty ? " " : text, attributes: textAttributes).size()
            return CGRect(origin: p1, size: size)
        case .counter:
            let r = counterRadius
            return CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)
        case .arrow, .line:
            return rect.insetBy(dx: -width * 2, dy: -width * 2)
        default:
            return rect
        }
    }

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch tool {
        case .arrow, .line:
            return distance(p, toSegment: p1, p2) <= max(width, 4) + tolerance
        case .rect, .ellipse:
            if filled { return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) }
            let outer = rect.insetBy(dx: -tolerance - width, dy: -tolerance - width)
            let inner = rect.insetBy(dx: tolerance + width, dy: tolerance + width)
            return outer.contains(p) && !(inner.width > 0 && inner.height > 0 && inner.contains(p))
        case .pen, .highlighter:
            let w = (tool == .highlighter ? width * 4 : width) / 2 + tolerance
            for i in 1..<max(points.count, 1) where distance(p, toSegment: points[i - 1], points[i]) <= w {
                return true
            }
            return points.count == 1 && hypot(points[0].x - p.x, points[0].y - p.y) <= w
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    mutating func offset(dx: CGFloat, dy: CGFloat) {
        p1.x += dx; p1.y += dy
        p2.x += dx; p2.y += dy
        points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
    }

    private func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Pre-computed effect layers so pixelate/blur can be drawn by clipping.
struct EffectLayers {
    let pixelated: CGImage?
    let blurred: CGImage?

    static func make(for base: CGImage) -> EffectLayers {
        let ci = CIImage(cgImage: base)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        let longSide = CGFloat(max(base.width, base.height))

        let pix = CIFilter.pixellate()
        pix.inputImage = ci.clampedToExtent()
        pix.scale = Float(max(8, min(longSide / 90, 28)))
        pix.center = .zero
        let pixOut = pix.outputImage.flatMap { context.createCGImage($0, from: ci.extent) }

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = ci.clampedToExtent()
        blur.radius = Float(max(10, longSide / 120))
        let blurOut = blur.outputImage.flatMap { context.createCGImage($0, from: ci.extent) }

        return EffectLayers(pixelated: pixOut, blurred: blurOut)
    }
}

enum AnnotationRenderer {
    /// Draws `img` into `rect` when the context has a top-left (flipped) coordinate system.
    static func drawImage(_ img: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Context must be flipped (top-left origin) in image pixel units, and be NSGraphicsContext.current.
    static func draw(_ a: Annotation, ctx: CGContext, imageSize: CGSize, effects: EffectLayers) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let cg = a.color.cgColor

        switch a.tool {
        case .arrow:
            drawArrow(from: a.p1, to: a.p2, width: a.width, color: cg, ctx: ctx)
        case .line:
            ctx.setStrokeColor(cg)
            ctx.setLineWidth(a.width)
            ctx.move(to: a.p1)
            ctx.addLine(to: a.p2)
            ctx.strokePath()
        case .rect:
            let r = a.rect
            let path = CGPath(roundedRect: r, cornerWidth: min(a.width, r.width / 2), cornerHeight: min(a.width, r.height / 2), transform: nil)
            ctx.addPath(path)
            if a.filled {
                ctx.setFillColor(cg)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(cg)
                ctx.setLineWidth(a.width)
                ctx.strokePath()
            }
        case .ellipse:
            ctx.addEllipse(in: a.rect)
            if a.filled {
                ctx.setFillColor(cg)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(cg)
                ctx.setLineWidth(a.width)
                ctx.strokePath()
            }
        case .pen, .highlighter:
            guard !a.points.isEmpty else { return }
            let path = smoothPath(a.points)
            if a.tool == .highlighter {
                ctx.setBlendMode(.multiply)
                ctx.setStrokeColor(a.color.withAlphaComponent(0.4).cgColor)
                ctx.setLineWidth(a.width * 4)
                ctx.setLineCap(.square)
            } else {
                ctx.setStrokeColor(cg)
                ctx.setLineWidth(a.width)
            }
            ctx.addPath(path)
            ctx.strokePath()
        case .text:
            NSAttributedString(string: a.text, attributes: a.textAttributes).draw(at: a.p1)
        case .counter:
            let r = a.counterRadius
            let circle = CGRect(x: a.p1.x - r, y: a.p1.y - r, width: r * 2, height: r * 2)
            ctx.setShadow(offset: CGSize(width: 0, height: r * 0.08), blur: r * 0.25, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setFillColor(cg)
            ctx.fillEllipse(in: circle)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(max(1.5, r * 0.12))
            ctx.strokeEllipse(in: circle.insetBy(dx: r * 0.06, dy: r * 0.06))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.15, weight: .bold),
                .foregroundColor: contrastingText(for: a.color),
            ]
            let s = NSAttributedString(string: "\(a.number)", attributes: attrs)
            let size = s.size()
            s.draw(at: CGPoint(x: a.p1.x - size.width / 2, y: a.p1.y - size.height / 2))
        case .pixelate, .blur:
            guard let layer = a.tool == .pixelate ? effects.pixelated : effects.blurred else { return }
            let r = a.rect.intersection(CGRect(origin: .zero, size: imageSize))
            guard !r.isEmpty else { return }
            ctx.clip(to: r)
            drawImage(layer, in: CGRect(origin: .zero, size: imageSize), ctx: ctx)
        case .select, .crop:
            break
        }
    }

    static func contrastingText(for color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .white }
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum > 0.7 ? .black : .white
    }

    static func drawArrow(from a: CGPoint, to b: CGPoint, width: CGFloat, color: CGColor, ctx: CGContext) {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 1 else { return }
        let ux = dx / len, uy = dy / len
        let head = min(max(width * 4, 14), len * 0.6)
        let halfW = head * 0.55
        let base = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
        let shaftEnd = CGPoint(x: b.x - ux * head * 0.7, y: b.y - uy * head * 0.7)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(width)
        ctx.move(to: a)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()
        ctx.move(to: b)
        ctx.addLine(to: CGPoint(x: base.x - uy * halfW, y: base.y + ux * halfW))
        ctx.addLine(to: CGPoint(x: base.x + uy * halfW, y: base.y - ux * halfW))
        ctx.closePath()
        ctx.fillPath()
    }

    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count < 3 {
            for p in pts.dropFirst() { path.addLine(to: p) }
            if pts.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
            return path
        }
        for i in 1..<pts.count - 1 {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i])
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }

    /// Flattens the base image + annotations into a new image of the same pixel size.
    static func render(base: CGImage, annotations: [Annotation], effects: EffectLayers) -> CGImage? {
        let w = base.width, h = base.height
        let space = (base.colorSpace?.model == .rgb ? base.colorSpace : nil) ?? ImageUtils.sRGB
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let size = CGSize(width: w, height: h)
        drawImage(base, in: CGRect(origin: .zero, size: size), ctx: ctx)
        for a in annotations { draw(a, ctx: ctx, imageSize: size, effects: effects) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
