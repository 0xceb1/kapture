import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

enum SelectionMode {
    case capture, ocr, scroll, pin

}

enum SelectionOutcome {
    /// `rect` is in the screen's local top-left based points; `image` is the frozen crop.
    case area(image: CGImage, pps: CGFloat, rect: CGRect, screen: NSScreen)
    case window(info: WindowInfo, screen: NSScreen)
}

/// Freezes all screens, shows a full-screen overlay and lets the user pick an area or a window.
@MainActor
final class SelectionOverlayController {
    private let mode: SelectionMode
    private let startInWindowMode: Bool
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<SelectionOutcome?, Never>?
    private var previousApp: NSRunningApplication?

    init(mode: SelectionMode, windowMode: Bool = false) {
        self.mode = mode
        self.startInWindowMode = windowMode
    }

    func run() async -> SelectionOutcome? {
        let content: SCShareableContent
        do {
            content = try await ScreenCapturer.content()
        } catch {
            Permissions.showScreenCaptureAlert(error)
            return nil
        }
        let windowInfos = ScreenCapturer.onScreenWindows()
        var frozen: [(NSScreen, CGImage)] = []
        var lastError: Error?
        for screen in NSScreen.screens {
            do {
                frozen.append((screen, try await ScreenCapturer.capture(screen: screen, content: content)))
            } catch {
                lastError = error
            }
        }
        guard !frozen.isEmpty else {
            Permissions.showScreenCaptureAlert(lastError)
            return nil
        }

        previousApp = NSWorkspace.shared.frontmostApplication
        return await withCheckedContinuation { cont in
            self.continuation = cont
            for (screen, image) in frozen {
                let w = OverlayWindow(screen: screen, image: image, windows: windowInfos, mode: mode,
                                      windowMode: startInWindowMode, controller: self)
                windows.append(w)
                w.orderFrontRegardless()
            }
            NSApp.activate(ignoringOtherApps: true)
            let mouse = NSEvent.mouseLocation
            let keyWindow = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
            keyWindow?.makeKeyAndOrderFront(nil)
            keyWindow?.makeFirstResponder(keyWindow?.contentView)
        }
    }

    func setWindowModeEverywhere(_ on: Bool) {
        for w in windows { (w.contentView as? OverlayView)?.windowMode = on }
    }

    func finish(_ outcome: SelectionOutcome?) {
        guard let cont = continuation else { return }
        continuation = nil
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        if let prev = previousApp, prev != NSRunningApplication.current {
            prev.activate(options: [])
        }
        cont.resume(returning: outcome)
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen, image: CGImage, windows: [WindowInfo], mode: SelectionMode, windowMode: Bool,
         controller: SelectionOverlayController) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        setFrame(screen.frame, display: false)
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen, image: image,
                               windows: windows, mode: mode, windowMode: windowMode, controller: controller)
        contentView = view
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayView: NSView {
    private weak var controller: SelectionOverlayController?
    private let screen: NSScreen
    private let image: CGImage
    private let pps: CGFloat
    private let mode: SelectionMode
    /// Window rects converted into this view's (flipped) coordinates, front→back.
    private let windowRects: [(WindowInfo, CGRect)]

    var windowMode: Bool { didSet { updateHover(); needsDisplay = true } }
    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var mouse: CGPoint?
    private var hovered: (WindowInfo, CGRect)?
    private var flash: String?

    init(frame: NSRect, screen: NSScreen, image: CGImage, windows: [WindowInfo], mode: SelectionMode,
         windowMode: Bool, controller: SelectionOverlayController) {
        self.screen = screen
        self.image = image
        self.pps = CGFloat(image.width) / frame.width
        self.mode = mode
        self.windowMode = windowMode
        self.controller = controller
        let origin = screen.cgFrame.origin
        let local = CGRect(origin: .zero, size: frame.size)
        self.windowRects = windows.compactMap { info in
            let r = info.cgFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            return r.intersects(local) ? (info, r) : nil
        }
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let w = window {
            let p = w.mouseLocationOutsideOfEventStream
            if bounds.contains(convert(p, from: nil)) { mouse = convert(p, from: nil) }
            updateHover()
        }
    }

    private var selectionRect: CGRect? {
        guard let a = dragStart, let b = dragCurrent else { return nil }
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        // Snap to whole pixels.
        let px = CGRect(x: (r.minX * pps).rounded(), y: (r.minY * pps).rounded(),
                        width: (r.width * pps).rounded(), height: (r.height * pps).rounded())
        return CGRect(x: px.minX / pps, y: px.minY / pps, width: px.width / pps, height: px.height / pps)
    }

    private func updateHover() {
        guard windowMode, let m = mouse else { hovered = nil; return }
        hovered = windowRects.first { $0.1.contains(m) }
    }

    // MARK: Events

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        NSCursor.crosshair.set()
        updateHover()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        guard dragStart == nil else { return }
        mouse = nil
        hovered = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        dragStart = p
        dragCurrent = p
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var p = convert(event.locationInWindow, from: nil)
        p.x = min(max(p.x, 0), bounds.width)
        p.y = min(max(p.y, 0), bounds.height)
        mouse = p
        dragCurrent = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; dragCurrent = nil; needsDisplay = true }
        if let r = selectionRect, r.width >= 4, r.height >= 4 {
            finishArea(r)
        } else if windowMode, let h = hovered {
            controller?.finish(.window(info: h.0, screen: screen))
        }
    }

    override func rightMouseDown(with event: NSEvent) { controller?.finish(nil) }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            controller?.finish(nil)
        case kVK_Space:
            controller?.setWindowModeEverywhere(!windowMode)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            finishArea(bounds)
        case kVK_ANSI_C:
            copyColor()
        default:
            super.keyDown(with: event)
        }
    }

    private func finishArea(_ rect: CGRect) {
        let px = CGRect(x: rect.minX * pps, y: rect.minY * pps, width: rect.width * pps, height: rect.height * pps)
        guard let crop = ImageUtils.crop(image, toPixels: px) else { controller?.finish(nil); return }
        controller?.finish(.area(image: crop, pps: pps, rect: rect, screen: screen))
    }

    private func copyColor() {
        guard let m = mouse, let (hex, _) = ImageUtils.hexColor(of: image, x: Int(m.x * pps), y: Int(m.y * pps)) else { return }
        ImageUtils.copyText(hex)
        flash = "Copied \(hex)"
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.flash = nil
            self?.needsDisplay = true
        }
    }

    // MARK: Drawing

    private enum Style {
        static let panelFill = NSColor(calibratedWhite: 0.10, alpha: 0.88)
        static let panelBorder = NSColor(calibratedWhite: 1, alpha: 0.14)
        static let secondary = NSColor(calibratedWhite: 1, alpha: 0.62)
        static let keyFill = NSColor(calibratedWhite: 1, alpha: 0.14)
        static let keyBorder = NSColor(calibratedWhite: 1, alpha: 0.26)
    }

    /// Debug hook used by the self-test renderer.
    var forceHint = false
    func debugSet(mouse: CGPoint?, dragFrom: CGPoint? = nil) {
        self.mouse = mouse
        dragStart = dragFrom
        dragCurrent = dragFrom == nil ? nil : mouse
        updateHover()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawFlipped(image, in: bounds, ctx: ctx)

        let dim = NSColor.black.withAlphaComponent(0.32)
        if let sel = selectionRect, sel.width > 0 {
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: sel))
            path.windingRule = .evenOdd
            dim.setFill()
            path.fill()
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            drawSizePill(for: sel, ctx: ctx)
        } else if windowMode {
            dim.withAlphaComponent(0.15).setFill()
            bounds.fill()
            if let (info, r) = hovered {
                NSColor.systemBlue.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                NSColor.systemBlue.setStroke()
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
                p.lineWidth = 2
                p.stroke()
                let title = info.title.isEmpty ? "Window" : info.title
                drawPill(primary: title, secondary: "\(Int(r.width * pps)) × \(Int(r.height * pps))",
                         center: CGPoint(x: r.midX, y: max(r.minY, 0) + 30), ctx: ctx)
            }
        } else {
            dim.withAlphaComponent(0.12).setFill()
            bounds.fill()
        }

        if !windowMode, let m = mouse {
            if dragStart == nil { drawCrosshair(at: m, ctx: ctx) }
            drawLoupe(at: m, ctx: ctx)
        }

        drawHintBar(ctx: ctx)
        if let flash {
            drawPill(primary: flash, secondary: nil, center: CGPoint(x: bounds.midX, y: bounds.midY), ctx: ctx, big: true)
        }
    }

    private func drawFlipped(_ img: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Dark rounded panel with a soft shadow and hairline border.
    private func drawPanel(_ rect: CGRect, radius: CGFloat, ctx: CGContext) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 14, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        Style.panelFill.setFill()
        path.fill()
        ctx.restoreGState()
        Style.panelBorder.setStroke()
        let b = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        b.lineWidth = 1
        b.stroke()
    }

    private func text(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white,
                      mono: Bool = false) -> NSAttributedString {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    var crosshairStyle: CrosshairStyle = Prefs.crosshairStyle

    /// Guide lines through the cursor (style chosen in Settings).
    private func drawCrosshair(at p: CGPoint, ctx: CGContext) {
        guard crosshairStyle != .none else { return }
        // 1 pt line: on Retina it covers 2 whole pixels at a point boundary; on 1x it needs a half-point offset.
        let offset: CGFloat = pps >= 2 ? 0 : 0.5
        let x = p.x.rounded() + offset
        let y = p.y.rounded() + offset
        let gap: CGFloat = 10
        let arm: CGFloat = crosshairStyle == .short ? 26 : .greatestFiniteMagnitude
        let segments: [(CGPoint, CGPoint)] = [
            (CGPoint(x: max(0, x - gap - arm), y: y), CGPoint(x: x - gap, y: y)),
            (CGPoint(x: x + gap, y: y), CGPoint(x: min(bounds.width, x + gap + arm), y: y)),
            (CGPoint(x: x, y: max(0, y - gap - arm)), CGPoint(x: x, y: y - gap)),
            (CGPoint(x: x, y: y + gap), CGPoint(x: x, y: min(bounds.height, y + gap + arm))),
        ]
        ctx.saveGState()
        ctx.setLineCap(.butt)
        ctx.setLineWidth(1)
        for (a, b) in segments { ctx.move(to: a); ctx.addLine(to: b) }
        switch crosshairStyle {
        case .invert, .short:
            // Difference blend inverts whatever is underneath: dark on light content, light on dark.
            ctx.setBlendMode(.difference)
            ctx.setStrokeColor(NSColor.white.cgColor)
        case .accent:
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
        case .none:
            break
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: Loupe

    private func drawLoupe(at m: CGPoint, ctx: CGContext) {
        let n = 11  // pixels shown per side
        let cell: CGFloat = 12
        let size = CGFloat(n) * cell
        let cardH: CGFloat = 48, gap: CGFloat = 8
        let totalH = size + gap + cardH
        var origin = CGPoint(x: m.x + 26, y: m.y + 26)
        if origin.x + size > bounds.width - 8 { origin.x = m.x - 26 - size }
        if origin.y + totalH > bounds.height - 8 { origin.y = m.y - 26 - totalH }
        let rect = CGRect(origin: origin, size: CGSize(width: size, height: size))
        let radius: CGFloat = 14

        let cx = Int(m.x * pps), cy = Int(m.y * pps)
        let half = n / 2
        let src = CGRect(x: cx - half, y: cy - half, width: n, height: n)
        let clipped = src.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        // shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 16, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        ctx.restoreGState()

        // magnified pixels
        ctx.saveGState()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        if !clipped.isEmpty, let crop = image.cropping(to: clipped) {
            ctx.interpolationQuality = .none
            let dst = CGRect(x: rect.minX + (clipped.minX - src.minX) * cell,
                             y: rect.minY + (clipped.minY - src.minY) * cell,
                             width: clipped.width * cell, height: clipped.height * cell)
            drawFlipped(crop, in: dst, ctx: ctx)
        }
        NSColor.black.withAlphaComponent(0.07).setStroke()
        let grid = NSBezierPath()
        for i in 1..<n {
            let v = CGFloat(i) * cell
            grid.move(to: CGPoint(x: rect.minX + v, y: rect.minY)); grid.line(to: CGPoint(x: rect.minX + v, y: rect.maxY))
            grid.move(to: CGPoint(x: rect.minX, y: rect.minY + v)); grid.line(to: CGPoint(x: rect.maxX, y: rect.minY + v))
        }
        grid.lineWidth = 1
        grid.stroke()
        ctx.restoreGState()

        // center pixel marker (dark + light ring so it shows on any color)
        let center = CGRect(x: rect.minX + CGFloat(half) * cell, y: rect.minY + CGFloat(half) * cell, width: cell, height: cell)
        NSColor.black.withAlphaComponent(0.55).setStroke()
        let outer = NSBezierPath(rect: center.insetBy(dx: -1, dy: -1)); outer.lineWidth = 1; outer.stroke()
        NSColor.white.setStroke()
        let inner = NSBezierPath(rect: center); inner.lineWidth = 1.5; inner.stroke()

        NSColor.white.withAlphaComponent(0.92).setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1)
        border.lineWidth = 2
        border.stroke()

        // info card: color swatch + hex, then coordinates
        let card = CGRect(x: rect.minX, y: rect.maxY + gap, width: size, height: cardH)
        drawPanel(card, radius: 10, ctx: ctx)
        let color = ImageUtils.hexColor(of: image, x: cx, y: cy)
        let swatch = CGRect(x: card.minX + 10, y: card.minY + 9, width: 14, height: 14)
        (color?.1 ?? .clear).setFill()
        NSBezierPath(roundedRect: swatch, xRadius: 3.5, yRadius: 3.5).fill()
        NSColor.white.withAlphaComponent(0.5).setStroke()
        let sw = NSBezierPath(roundedRect: swatch.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3); sw.lineWidth = 1; sw.stroke()
        let hex = text(color?.0 ?? "—", size: 13, weight: .semibold, mono: true)
        hex.draw(at: CGPoint(x: swatch.maxX + 8, y: swatch.midY - hex.size().height / 2))
        let hint = text("C", size: 10, weight: .semibold, color: Style.secondary)
        let keyRect = CGRect(x: card.maxX - 10 - 16, y: swatch.midY - 8, width: 16, height: 16)
        drawKeycap(hint, in: keyRect)

        let coords = text("\(Int(m.x)), \(Int(m.y))", size: 11, weight: .medium, color: Style.secondary, mono: true)
        coords.draw(at: CGPoint(x: card.minX + 10, y: card.minY + 28))
    }

    private func drawKeycap(_ label: NSAttributedString, in r: CGRect) {
        Style.keyFill.setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        Style.keyBorder.setStroke()
        let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        b.lineWidth = 1
        b.stroke()
        let s = label.size()
        label.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
    }

    // MARK: Pills

    private func drawSizePill(for sel: CGRect, ctx: CGContext) {
        let w = Int((sel.width * pps).rounded()), h = Int((sel.height * pps).rounded())
        let str = text("\(w) × \(h)", size: 12, weight: .semibold, mono: true)
        let s = str.size()
        var r = CGRect(x: sel.maxX - s.width - 20, y: sel.maxY + 8, width: s.width + 20, height: 26)
        if r.maxY > bounds.height - 8 { r.origin.y = sel.maxY - r.height - 8 }
        r.origin.x = min(max(8, r.origin.x), bounds.width - r.width - 8)
        drawPanel(r, radius: 8, ctx: ctx)
        str.draw(at: CGPoint(x: r.minX + 10, y: r.midY - s.height / 2))
    }

    private func drawPill(primary: String, secondary: String?, center: CGPoint, ctx: CGContext, big: Bool = false) {
        let a = text(primary, size: big ? 15 : 12, weight: .semibold)
        let b = secondary.map { text($0, size: big ? 13 : 11, weight: .medium, color: Style.secondary, mono: true) }
        let gap: CGFloat = b == nil ? 0 : 10
        let maxPrimary = min(a.size().width, bounds.width * 0.5)
        let width = maxPrimary + gap + (b?.size().width ?? 0) + 24
        let height: CGFloat = big ? 38 : 28
        var r = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        r.origin.x = min(max(8, r.origin.x), bounds.width - r.width - 8)
        r.origin.y = min(max(8, r.origin.y), bounds.height - r.height - 8)
        drawPanel(r, radius: height / 2.6, ctx: ctx)
        let aRect = CGRect(x: r.minX + 12, y: r.midY - a.size().height / 2, width: maxPrimary, height: a.size().height)
        a.draw(with: aRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        b?.draw(at: CGPoint(x: aRect.maxX + gap, y: r.midY - (b?.size().height ?? 0) / 2))
    }

    // MARK: Hint bar

    private var hintContent: (symbol: String, title: String, keys: [(String, String)]) {
        if windowMode {
            let title: String
            switch mode {
            case .capture: title = "Click a window to capture it"
            case .ocr: title = "Click a window to read its text"
            case .scroll: title = "Click a window to scroll-capture"
            case .pin: title = "Click a window to pin it"
            }
            return ("macwindow", title, [("space", "Area"), ("esc", "Cancel")])
        }
        switch mode {
        case .capture:
            return ("crop", "Drag to capture an area", [("space", "Window"), ("↩", "Full screen"), ("C", "Copy color"), ("esc", "Cancel")])
        case .ocr:
            return ("text.viewfinder", "Drag over the text to recognize", [("space", "Window"), ("esc", "Cancel")])
        case .scroll:
            return ("arrow.down.to.line.compact", "Select the area to scroll-capture", [("space", "Window"), ("esc", "Cancel")])
        case .pin:
            return ("pin", "Drag to pin an area on screen", [("space", "Window"), ("↩", "Full screen"), ("esc", "Cancel")])
        }
    }

    private func drawHintBar(ctx: CGContext) {
        guard dragStart == nil else { return }
        guard forceHint || NSScreen.underMouse == screen else { return }
        let content = hintContent

        let title = text(content.title, size: 13, weight: .semibold)
        let keyCaps = content.keys.map { (text($0.0, size: 11, weight: .semibold), text($0.1, size: 12, color: Style.secondary)) }
        let pad: CGFloat = 16, iconSize: CGFloat = 16, height: CGFloat = 44
        let keyH: CGFloat = 22, keyGap: CGFloat = 7, itemGap: CGFloat = 18
        func keyWidth(_ k: NSAttributedString) -> CGFloat { max(keyH, k.size().width + 14) }

        var width = pad + iconSize + 10 + title.size().width + 18 + 1 + 18
        for (k, l) in keyCaps { width += keyWidth(k) + keyGap + l.size().width + itemGap }
        width += pad - itemGap

        var rect = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 48 - height, width: width, height: height)
        if let m = mouse, rect.insetBy(dx: -60, dy: -70).contains(m) {
            rect.origin.y = 48  // move out of the cursor's way
        }
        drawPanel(rect, radius: 12, ctx: ctx)

        var x = rect.minX + pad
        let midY = rect.midY
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let icon = NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            let s = icon.size
            let scale = iconSize / max(s.width, s.height)
            let r = CGRect(x: x + (iconSize - s.width * scale) / 2, y: midY - s.height * scale / 2,
                           width: s.width * scale, height: s.height * scale)
            icon.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        x += iconSize + 10
        title.draw(at: CGPoint(x: x, y: midY - title.size().height / 2))
        x += title.size().width + 18

        Style.panelBorder.setFill()
        CGRect(x: x, y: rect.minY + 11, width: 1, height: height - 22).fill()
        x += 1 + 18

        for (k, l) in keyCaps {
            let kw = keyWidth(k)
            drawKeycap(k, in: CGRect(x: x, y: midY - keyH / 2, width: kw, height: keyH))
            x += kw + keyGap
            l.draw(at: CGPoint(x: x, y: midY - l.size().height / 2))
            x += l.size().width + itemGap
        }
    }
}
