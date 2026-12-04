import AppKit
import Carbon.HIToolbox

/// A screenshot pinned on top of all windows (Snipaste-style). Drag to move, scroll/pinch to zoom,
/// double-click or Esc to close, right-click for more.
@MainActor
final class PinController: NSObject, NSWindowDelegate {
    private static var all: [PinController] = []

    let image: CGImage
    let pps: CGFloat
    let panel: KeyablePanel
    private let view: PinView
    private var zoom: CGFloat = 1

    static func pin(image: CGImage, pps: CGFloat, frame: NSRect?) {
        let c = PinController(image: image, pps: pps, frame: frame)
        all.append(c)
        c.panel.makeKeyAndOrderFront(nil)
        c.panel.orderFrontRegardless()
    }

    static func closeAll() { for c in all { c.panel.close() } }
    static var count: Int { all.count }

    private init(image: CGImage, pps: CGFloat, frame: NSRect?) {
        self.image = image
        self.pps = pps
        let natural = CGSize(width: CGFloat(image.width) / pps, height: CGFloat(image.height) / pps)
        let screen = NSScreen.underMouse
        var rect: NSRect
        if let frame {
            rect = frame
        } else {
            let vf = screen.visibleFrame
            let s = min(1, vf.width * 0.6 / natural.width, vf.height * 0.6 / natural.height)
            let size = CGSize(width: natural.width * s, height: natural.height * s)
            rect = NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
        }
        panel = KeyablePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        view = PinView(frame: NSRect(origin: .zero, size: rect.size), image: image)
        super.init()
        zoom = rect.width / natural.width
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentView = view
        view.controller = self
    }

    func windowWillClose(_ notification: Notification) {
        PinController.all.removeAll { $0 === self }
    }

    func close() { panel.close() }

    func setZoom(_ z: CGFloat, anchor: NSPoint? = nil) {
        let natural = CGSize(width: CGFloat(image.width) / pps, height: CGFloat(image.height) / pps)
        let newZoom = min(max(z, 0.1), 6)
        let old = panel.frame
        let size = CGSize(width: (natural.width * newZoom).rounded(), height: (natural.height * newZoom).rounded())
        guard size.width >= 24, size.height >= 24 else { return }
        let a = anchor ?? NSPoint(x: old.midX, y: old.midY)
        let fx = (a.x - old.minX) / old.width, fy = (a.y - old.minY) / old.height
        let frame = NSRect(x: a.x - size.width * fx, y: a.y - size.height * fy, width: size.width, height: size.height)
        zoom = newZoom
        panel.setFrame(frame, display: true)
        view.showZoomBadge("\(Int((newZoom * 100).rounded()))%")
    }

    var currentZoom: CGFloat { zoom }

    @objc func copyImage() {
        ImageUtils.copyToPasteboard(image, pps: pps)
        Toast.show("Copied to clipboard")
    }

    @objc func saveImage() {
        do {
            let url = try ImageUtils.saveToDefaultFolder(image, pps: pps)
            Toast.show("Saved \(url.lastPathComponent)")
        } catch {
            Toast.show("Save failed: \(error.localizedDescription)")
        }
    }

    @objc func editImage() {
        let item = CaptureItem(image: image, pps: pps, originRect: panel.frame)
        close()
        EditorWindowController.open(item: item)
    }

    @objc func ocrImage() {
        let img = image, p = pps
        Task { await CaptureCoordinator.shared.runOCR(image: img, pps: p) }
    }

    @objc func setOpacity(_ sender: NSMenuItem) { panel.alphaValue = CGFloat(sender.tag) / 100 }
    @objc func actualSize() { setZoom(1) }
    @objc func closeFromMenu() { close() }
    @objc func closeAllFromMenu() { PinController.closeAll() }

    func menu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ sel: Selector, _ key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.target = self
            m.addItem(i)
            return i
        }
        _ = add("Copy", #selector(copyImage), "c")
        _ = add("Save to Screenshot Folder", #selector(saveImage), "s")
        _ = add("Annotate…", #selector(editImage))
        _ = add("Recognize Text", #selector(ocrImage))
        m.addItem(.separator())
        _ = add("Actual Size (100%)", #selector(actualSize), "0")
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for v in [100, 80, 60, 40] {
            let i = NSMenuItem(title: "\(v)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            i.tag = v
            i.target = self
            i.state = Int((panel.alphaValue * 100).rounded()) == v ? .on : .off
            sub.addItem(i)
        }
        opacity.submenu = sub
        m.addItem(opacity)
        m.addItem(.separator())
        _ = add("Close", #selector(closeFromMenu), "w")
        if PinController.count > 1 { _ = add("Close All Pins", #selector(closeAllFromMenu)) }
        return m
    }
}

final class PinView: NSView {
    weak var controller: PinController?
    private let image: CGImage
    private var dragOffset: NSPoint?
    private var badge: String?
    private var badgeWork: DispatchWorkItem?

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: bounds)
        NSColor.white.withAlphaComponent(0.25).setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
        if let badge {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                        .foregroundColor: NSColor.white]
            let s = NSAttributedString(string: badge, attributes: attrs)
            let sz = s.size()
            let r = NSRect(x: bounds.midX - sz.width / 2 - 8, y: bounds.midY - sz.height / 2 - 4,
                           width: sz.width + 16, height: sz.height + 8)
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            s.draw(at: NSPoint(x: r.minX + 8, y: r.minY + 4))
        }
    }

    func showZoomBadge(_ text: String) {
        badge = text
        needsDisplay = true
        badgeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.badge = nil; self?.needsDisplay = true }
        badgeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 2 {
            controller?.close()
            return
        }
        guard let w = window else { return }
        let m = NSEvent.mouseLocation
        dragOffset = NSPoint(x: m.x - w.frame.minX, y: m.y - w.frame.minY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = window, let off = dragOffset else { return }
        let m = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: m.x - off.x, y: m.y - off.y))
    }

    override func mouseUp(with event: NSEvent) { dragOffset = nil }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = controller?.menu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let c = controller else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 300 : event.scrollingDeltaY / 20
        c.setZoom(c.currentZoom * (1 + delta), anchor: NSEvent.mouseLocation)
    }

    override func magnify(with event: NSEvent) {
        guard let c = controller else { return }
        c.setZoom(c.currentZoom * (1 + event.magnification), anchor: NSEvent.mouseLocation)
    }

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        switch Int(event.keyCode) {
        case kVK_Escape: controller?.close()
        case kVK_ANSI_C where cmd: controller?.copyImage()
        case kVK_ANSI_S where cmd: controller?.saveImage()
        case kVK_ANSI_W where cmd: controller?.close()
        case kVK_ANSI_0 where cmd: controller?.actualSize()
        case kVK_ANSI_Equal where cmd: if let c = controller { c.setZoom(c.currentZoom * 1.2) }
        case kVK_ANSI_Minus where cmd: if let c = controller { c.setZoom(c.currentZoom / 1.2) }
        default: super.keyDown(with: event)
        }
    }
}
