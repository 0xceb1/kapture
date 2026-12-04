import AppKit

/// Developer self-tests: `Kapture --selftest-stitch | --selftest-ocr | --selftest-render OUT | --selftest-web URL OUT | --selftest-ui`
@MainActor
enum SelfTest {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.first(where: { $0.hasPrefix("--selftest") }) else { return false }
        let rest = Array(args.drop { $0 != flag }.dropFirst())
        Task {
            var code: Int32 = 0
            switch flag {
            case "--selftest-stitch": code = stitch()
            case "--selftest-ocr": code = await ocr()
            case "--selftest-render": code = render(out: rest.first ?? "/tmp/kapture-render.png")
            case "--selftest-web": code = await web(url: rest.first ?? "https://example.com", out: rest.dropFirst().first ?? "/tmp/kapture-web.png")
            case "--selftest-ui":
                ui()
                return
            case "--selftest-overlay-render": code = overlayRender(dir: rest.first ?? "/tmp")
            case "--selftest-capture": code = await capture(dir: rest.first ?? "/tmp")
            case "--selftest-overlay":
                await overlay()
                return
            default:
                print("unknown self-test \(flag)")
                code = 2
            }
            exit(code)
        }
        return true
    }

    // MARK: helpers

    private static func makeContext(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: ImageUtils.sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Draws with a top-left origin.
    private static func fillTop(_ ctx: CGContext, h: Int, _ r: CGRect, _ c: CGColor) {
        ctx.setFillColor(c)
        ctx.fill(CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height))
    }

    private static func pixels(_ img: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: img.width * img.height * 4)
        data.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8,
                                bytesPerRow: img.width * 4, space: ImageUtils.sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        return data
    }

    // MARK: stitch

    static func stitch() -> Int32 {
        let W = 700, pageH = 5000, viewH = 900, header = 70, footer = 50
        var rng = SystemRandomNumberGenerator()
        // Page content: white with "text lines" of random colored blocks and big blank gaps.
        let page = makeContext(W, pageH)
        fillTop(page, h: pageH, CGRect(x: 0, y: 0, width: W, height: pageH), CGColor(gray: 1, alpha: 1))
        var y = 20
        while y < pageH - 30 {
            if Int.random(in: 0..<6, using: &rng) == 0 { y += Int.random(in: 40...160, using: &rng); continue }
            var x = 30
            let lineH = Int.random(in: 10...22, using: &rng)
            while x < W - 80 {
                let w = Int.random(in: 8...60, using: &rng)
                let c = CGColor(red: .random(in: 0...0.6), green: .random(in: 0...0.6), blue: .random(in: 0...0.6), alpha: 1)
                fillTop(page, h: pageH, CGRect(x: x, y: y, width: w, height: lineH), c)
                x += w + Int.random(in: 4...14, using: &rng)
            }
            y += lineH + Int.random(in: 6...14, using: &rng)
        }
        let pageImg = page.makeImage()!

        func frame(at offset: Int) -> CGImage {
            let ctx = makeContext(W, viewH)
            // page slice
            let slice = pageImg.cropping(to: CGRect(x: 0, y: offset, width: W, height: viewH))!
            ctx.draw(slice, in: CGRect(x: 0, y: 0, width: W, height: viewH))
            fillTop(ctx, h: viewH, CGRect(x: 0, y: 0, width: W, height: header), CGColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1))
            fillTop(ctx, h: viewH, CGRect(x: 20, y: 20, width: 200, height: 30), CGColor(gray: 1, alpha: 1))
            fillTop(ctx, h: viewH, CGRect(x: 0, y: viewH - footer, width: W, height: footer), CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1))
            fillTop(ctx, h: viewH, CGRect(x: 300, y: viewH - footer + 10, width: 100, height: 30), CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
            return ctx.makeImage()!
        }

        let s = Stitcher(pixelsPerPoint: 2)
        var offset = 0
        var offsets: [Int] = []
        let maxOffset = pageH - viewH
        while true {
            offsets.append(offset)
            if offset == maxOffset { break }
            offset = min(maxOffset, offset + Int.random(in: 60...420, using: &rng))
        }
        // duplicates (no movement) to exercise that path
        offsets.insert(offsets[2], at: 3)
        var appended = 0
        for o in offsets {
            let r = s.add(frame(at: o))
            if case .appended = r { appended += 1 }
            if case .noMatch = r { print("noMatch at offset \(o)") }
        }
        // a few frames at the end with no movement
        for _ in 0..<3 { _ = s.add(frame(at: maxOffset)) }
        guard let out = s.compose() else { print("compose failed"); return 1 }

        // Expected: header + page[header ..< pageH - footer] (as seen through viewport) + footer
        let expH = pageH  // full page height: content scrolls under header/footer
        print("frames=\(offsets.count) appended=\(appended) out=\(out.width)x\(out.height) expected=\(W)x\(expH)")
        guard out.height == expH else { print("FAIL height"); return 1 }
        // Build expected image
        let exp = makeContext(W, expH)
        exp.draw(pageImg, in: CGRect(x: 0, y: 0, width: W, height: pageH))
        let first = frame(at: 0), last = frame(at: maxOffset)
        exp.draw(first.cropping(to: CGRect(x: 0, y: 0, width: W, height: header))!,
                 in: CGRect(x: 0, y: expH - header, width: W, height: header))
        exp.draw(last.cropping(to: CGRect(x: 0, y: viewH - footer, width: W, height: footer))!,
                 in: CGRect(x: 0, y: 0, width: W, height: footer))
        let a = pixels(out), b = pixels(exp.makeImage()!)
        var diffRows = Set<Int>()
        for i in stride(from: 0, to: a.count, by: 4) where a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] {
            diffRows.insert(i / 4 / W)
        }
        print(diffRows.isEmpty ? "PASS stitch pixel-exact" : "FAIL \(diffRows.count) differing rows, first=\(diffRows.min()!)")
        return diffRows.isEmpty ? 0 : 1
    }

    // MARK: OCR

    static func ocr() async -> Int32 {
        let W = 900, H = 220
        let ctx = makeContext(W, H)
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]
        NSAttributedString(string: "Kapture 截图工具测试", attributes: attrs).draw(at: CGPoint(x: 30, y: 130))
        NSAttributedString(string: "Hello World 2026", attributes: attrs).draw(at: CGPoint(x: 30, y: 40))
        NSGraphicsContext.restoreGraphicsState()
        let r = await OCR.recognize(ctx.makeImage()!)
        print("OCR result:\n\(r.text)")
        let ok = r.text.contains("截图") && r.text.contains("Hello")
        print(ok ? "PASS ocr" : "FAIL ocr")
        return ok ? 0 : 1
    }

    // MARK: render

    static func sampleImage() -> CGImage {
        let W = 1200, H = 760
        let ctx = makeContext(W, H)
        let colors = [CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1), CGColor(red: 0.85, green: 0.9, blue: 1, alpha: 1)]
        ctx.setFillColor(colors[0])
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for i in 0..<12 {
            fillTop(ctx, h: H, CGRect(x: 60, y: 60 + i * 52, width: 300 + (i * 97) % 700, height: 28), colors[1])
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "Sensitive: 13800138000  password=hunter2",
                           attributes: [.font: NSFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: NSColor.black])
            .draw(at: CGPoint(x: 70, y: 120))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    static func render(out: String) -> Int32 {
        let base = sampleImage()
        let red = NSColor.systemRed
        let anns: [Annotation] = [
            Annotation(tool: .arrow, p1: CGPoint(x: 700, y: 120), p2: CGPoint(x: 420, y: 300), color: red, width: 8),
            Annotation(tool: .rect, p1: CGPoint(x: 60, y: 560), p2: CGPoint(x: 480, y: 700), color: .systemBlue, width: 6),
            Annotation(tool: .ellipse, p1: CGPoint(x: 820, y: 80), p2: CGPoint(x: 1120, y: 260), color: .systemGreen, width: 6),
            Annotation(tool: .line, p1: CGPoint(x: 600, y: 700), p2: CGPoint(x: 1100, y: 700), color: .systemOrange, width: 6),
            Annotation(tool: .highlighter, p1: .zero, p2: .zero,
                       points: stride(from: 60.0, through: 560.0, by: 20).map { CGPoint(x: $0, y: 222) }, color: .systemYellow, width: 8),
            Annotation(tool: .pen, p1: .zero, p2: .zero,
                       points: stride(from: 0.0, through: 6.28, by: 0.2).map { CGPoint(x: 900 + 80 * cos($0), y: 480 + 60 * sin($0)) },
                       color: .systemPurple, width: 5),
            Annotation(tool: .text, p1: CGPoint(x: 600, y: 360), p2: .zero, color: red, text: "这里有问题 ↓", fontSize: 44),
            Annotation(tool: .counter, p1: CGPoint(x: 560, y: 600), p2: .zero, color: red, fontSize: 44, number: 1),
            Annotation(tool: .counter, p1: CGPoint(x: 660, y: 600), p2: .zero, color: .systemBlue, fontSize: 44, number: 2),
            Annotation(tool: .pixelate, p1: CGPoint(x: 330, y: 590), p2: CGPoint(x: 600, y: 650)),
            Annotation(tool: .blur, p1: CGPoint(x: 800, y: 590), p2: CGPoint(x: 1150, y: 660)),
            Annotation(tool: .pixelate, p1: CGPoint(x: 500, y: 590), p2: CGPoint(x: 760, y: 660)),
        ]
        guard let img = AnnotationRenderer.render(base: base, annotations: anns, effects: EffectLayers.make(for: base)) else {
            print("FAIL render")
            return 1
        }
        do {
            try ImageUtils.save(img, pps: 2, to: URL(fileURLWithPath: out))
            print("PASS render → \(out) (\(img.width)x\(img.height))")
            return 0
        } catch {
            print("FAIL save \(error)")
            return 1
        }
    }

    // MARK: web

    static func web(url: String, out: String) async -> Int32 {
        let cap = WebPageCapturer()
        do {
            let (img, pps) = try await cap.capture(url: URL(string: url)!, width: 1280)
            try ImageUtils.save(img, pps: pps, to: URL(fileURLWithPath: out))
            print("PASS web → \(out) (\(img.width)x\(img.height) @\(pps)x)")
            return 0
        } catch {
            print("FAIL web \(error)")
            return 1
        }
    }

    // MARK: UI smoke test (no screen-recording permission needed)

    static func ui() {
        let item = CaptureItem(image: sampleImage(), pps: 2)
        ThumbnailManager.shared.show(item)
        EditorWindowController.open(item: CaptureItem(image: sampleImage(), pps: 2))
        PinController.pin(image: sampleImage(), pps: 4, frame: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            for w in NSApp.windows where w.isVisible { print("window \(w.windowNumber) \(type(of: w)) \(w.title) \(w.frame)") }
            fflush(stdout)
        }
    }

    /// Real ScreenCaptureKit capture of the screen and the frontmost window (needs permission).
    static func capture(dir: String) async -> Int32 {
        do {
            let content = try await ScreenCapturer.content()
            let screen = NSScreen.screens[0]
            let full = try await ScreenCapturer.capture(screen: screen, content: content)
            print("screen \(screen.frame.size) @\(screen.backingScaleFactor)x → \(full.width)x\(full.height)")
            let part = try await ScreenCapturer.capture(screen: screen, content: content, rect: CGRect(x: 100, y: 100, width: 300, height: 200))
            print("rect 300x200 → \(part.width)x\(part.height)")
            let wins = ScreenCapturer.onScreenWindows()
            print("windows: \(wins.count)")
            if let w = wins.first {
                let (img, pps) = try await ScreenCapturer.captureWindow(id: w.id, shadow: true)
                print("window \(w.cgFrame.size) → \(img.width)x\(img.height) @\(pps)")
                let small = ImageUtils.crop(img, toPixels: CGRect(x: 0, y: 0, width: min(img.width, 900), height: min(img.height, 300)))!
                try ImageUtils.save(small, pps: pps, to: URL(fileURLWithPath: dir + "/window-corner.png"))
            }
            print("PASS capture")
            return 0
        } catch {
            print("FAIL capture \(error)")
            return 1
        }
    }

    /// Renders the selection overlay over a synthetic image, off-screen.
    static func overlayRender(dir: String) -> Int32 {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let size = CGSize(width: 1440, height: 900)
        let ctx = makeContext(Int(size.width * 2), Int(size.height * 2))
        ctx.draw(sampleImage(), in: CGRect(x: 0, y: 0, width: size.width * 2, height: size.height * 2))
        ctx.setFillColor(CGColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1))
        ctx.fill(CGRect(x: size.width, y: 0, width: size.width, height: size.height))  // bottom-right quadrant dark
        let img = ctx.makeImage()!
        let ctrl = SelectionOverlayController(mode: .capture)
        func render(_ name: String, mode: SelectionMode, mouse: CGPoint, drag: CGPoint?) {
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), screen: screen, image: img, windows: [],
                                mode: mode, windowMode: false, controller: ctrl)
            v.forceHint = true
            v.debugSet(mouse: mouse, dragFrom: drag)
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/overlay-\(name).png"))
        }
        render("idle", mode: .capture, mouse: CGPoint(x: 720, y: 450), drag: nil)
        render("drag", mode: .capture, mouse: CGPoint(x: 900, y: 560), drag: CGPoint(x: 300, y: 200))
        render("edge-ocr", mode: .ocr, mouse: CGPoint(x: 1400, y: 820), drag: nil)
        // Crosshair style comparison sheet: each tile is a 360×240 pt crop around a cursor on the light/dark edge.
        let tileW = 360, tileH = 240, cols = 2
        let styles = CrosshairStyle.allCases
        let sheet = makeContext(tileW * 2 * cols, (tileH * 2 + 60) * ((styles.count + 1) / cols))
        sheet.setFillColor(.white)
        sheet.fill(CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height))
        for (i, style) in styles.enumerated() {
            let v = OverlayView(frame: NSRect(origin: .zero, size: size), screen: screen, image: img, windows: [],
                                mode: .capture, windowMode: false, controller: ctrl)
            v.crosshairStyle = style
            v.debugSet(mouse: CGPoint(x: 700, y: 460), dragFrom: nil)
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            let full = rep.cgImage!
            let crop = full.cropping(to: CGRect(x: (700 - 220) * 2, y: (460 - 130) * 2, width: tileW * 2, height: tileH * 2))!
            let col = i % cols, row = i / cols
            let rowsTotal = (styles.count + 1) / cols
            let ty = (rowsTotal - 1 - row) * (tileH * 2 + 60)
            sheet.draw(crop, in: CGRect(x: col * tileW * 2, y: ty, width: tileW * 2, height: tileH * 2))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: sheet, flipped: false)
            NSAttributedString(string: "\(["A", "B", "C", "D"][i])  \(style.title)",
                               attributes: [.font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: NSColor.black])
                .draw(at: CGPoint(x: col * tileW * 2 + 16, y: ty + tileH * 2 + 12))
            NSGraphicsContext.restoreGraphicsState()
        }
        try? ImageUtils.save(sheet.makeImage()!, pps: 2, to: URL(fileURLWithPath: "\(dir)/crosshair-options.png"))
        print("PASS overlay render → \(dir)")
        return 0
    }

    static func overlay() async {
        let ctrl = SelectionOverlayController(mode: .capture)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            for w in NSApp.windows where w.isVisible { print("window \(w.windowNumber) \(type(of: w)) \(w.frame)") }
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { ctrl.finish(nil) }
        _ = await ctrl.run()
        print("overlay closed")
        exit(0)
    }
}
