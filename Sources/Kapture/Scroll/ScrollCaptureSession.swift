import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

@MainActor
final class ScrollHUDModel: ObservableObject {
    @Published var height = 0
    @Published var width = 0
    @Published var status = "Scroll down slowly inside the frame, or click Auto-scroll"
    @Published var autoScrolling = false
    @Published var warning = false
    @Published var preview: NSImage?
}

/// Scrolling (long) screenshot of an arbitrary region: the user scrolls (or Kapture auto-scrolls)
/// while frames are captured and stitched.
@MainActor
final class ScrollCaptureSession {
    var onFinish: ((CGImage?, CGFloat) -> Void)?

    private let rect: CGRect  // screen-local, top-left points
    private let screen: NSScreen
    private let pps: CGFloat
    private let model = ScrollHUDModel()
    private let stitcher: Stitcher
    private var borderPanel: NSPanel?
    private var hudPanel: NSPanel?
    private var hotkeys: [UInt32] = []
    private var running = false
    private var finished = false

    init(rect: CGRect, screen: NSScreen) {
        self.rect = rect.integral
        self.screen = screen
        pps = screen.backingScaleFactor
        stitcher = Stitcher(pixelsPerPoint: pps)
    }

    func start() {
        running = true
        showChrome()
        if let id = HotkeyManager.shared.registerTemporary(keyCode: kVK_Escape, handler: { [weak self] in self?.finish(save: false) }) {
            hotkeys.append(id)
        }
        if let id = HotkeyManager.shared.registerTemporary(keyCode: kVK_Return, handler: { [weak self] in self?.finish(save: true) }) {
            hotkeys.append(id)
        }
        Task { await loop() }
    }

    private var globalRectCG: CGRect { rect.offsetBy(dx: screen.cgFrame.minX, dy: screen.cgFrame.minY) }

    private func loop() async {
        // Fetch content after our panels exist so they get excluded together with the app.
        try? await Task.sleep(for: .milliseconds(120))
        guard let content = try? await ScreenCapturer.content() else {
            finish(save: false)
            Permissions.showScreenCaptureAlert()
            return
        }
        let stitcher = self.stitcher
        var lastPreviewHeight = 0
        while running {
            let frame: CGImage
            do {
                frame = try await ScreenCapturer.capture(screen: screen, content: content, rect: rect)
            } catch {
                try? await Task.sleep(for: .milliseconds(200))
                continue
            }
            let result = await Task.detached(priority: .userInitiated) { stitcher.add(frame) }.value
            guard running else { break }
            model.height = stitcher.totalHeight
            model.width = stitcher.frameWidth
            switch result {
            case .first, .appended:
                model.warning = false
                model.status = model.autoScrolling ? "Auto-scrolling… Enter to finish, Esc to cancel" : "Keep scrolling… Enter to finish, Esc to cancel"
            case .noMatch:
                model.warning = true
                model.status = "Scrolled too fast or content changed — frame skipped (slow down)"
            case .noMovement:
                break
            case .limitReached:
                model.status = "Maximum height reached"
                finish(save: true)
                return
            }
            if stitcher.totalHeight - lastPreviewHeight > 200 || result == .first {
                lastPreviewHeight = stitcher.totalHeight
                model.preview = ImageUtils.nsImage(frame, pps: pps)
            }
            if model.autoScrolling {
                if stitcher.stallCount >= 4 {
                    finish(save: true)  // reached the end of the page
                    return
                }
                postScroll()
                try? await Task.sleep(for: .milliseconds(380))
            } else {
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    func toggleAutoScroll() {
        if !Permissions.hasAccessibility {
            Permissions.requestAccessibility()
            model.status = "Auto-scroll needs Accessibility permission — grant it, then click again"
            model.warning = true
            return
        }
        model.autoScrolling.toggle()
        if model.autoScrolling {
            CGWarpMouseCursorPosition(CGPoint(x: globalRectCG.midX, y: globalRectCG.midY))
        }
    }

    private func postScroll() {
        let step = Int32(max(40, rect.height * 0.45))
        let g = globalRectCG
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -step, wheel2: 0, wheel3: 0)
        else { return }
        ev.location = CGPoint(x: g.midX, y: g.midY)
        ev.post(tap: .cghidEventTap)
    }

    func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        running = false
        for id in hotkeys { HotkeyManager.shared.unregisterTemporary(id) }
        hotkeys.removeAll()
        borderPanel?.orderOut(nil)
        hudPanel?.orderOut(nil)
        borderPanel = nil
        hudPanel = nil
        guard save, stitcher.hasContent else {
            onFinish?(nil, pps)
            return
        }
        let s = stitcher, p = pps
        Task {
            let img = await Task.detached(priority: .userInitiated) { s.compose() }.value
            onFinish?(img, p)
        }
    }

    // MARK: Chrome

    private func showChrome() {
        let ns = screen.appKitRect(fromLocal: rect)

        let border = NSPanel(contentRect: ns.insetBy(dx: -3, dy: -3), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        border.level = .statusBar
        border.isOpaque = false
        border.backgroundColor = .clear
        border.ignoresMouseEvents = true
        border.hasShadow = false
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        border.contentView = BorderView(frame: NSRect(origin: .zero, size: border.frame.size))
        border.orderFrontRegardless()
        borderPanel = border

        let hudSize = NSSize(width: 460, height: 96)
        let vf = screen.visibleFrame
        var origin = NSPoint(x: ns.midX - hudSize.width / 2, y: ns.minY - hudSize.height - 14)
        if origin.y < vf.minY + 4 { origin.y = ns.maxY + 14 }
        if origin.y + hudSize.height > vf.maxY { origin.y = ns.minY + 14 }
        origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - hudSize.width - 8)
        let hud = KeyablePanel(contentRect: NSRect(origin: origin, size: hudSize),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hud.level = .statusBar
        hud.isOpaque = false
        hud.backgroundColor = .clear
        hud.hasShadow = true
        hud.isMovableByWindowBackground = true
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hud.contentView = FirstMouseHostingView(rootView: ScrollHUDView(model: model, session: self))
        hud.orderFrontRegardless()
        hudPanel = hud
    }
}

private final class BorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        p.lineWidth = 3
        p.setLineDash([10, 6], count: 2, phase: 0)
        NSColor.systemRed.setStroke()
        p.stroke()
    }
}

struct ScrollHUDView: View {
    @ObservedObject var model: ScrollHUDModel
    let session: ScrollCaptureSession

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let img = model.preview {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 52, height: 76, alignment: .bottom).clipped()
                } else {
                    Image(systemName: "arrow.down.doc").font(.system(size: 26)).frame(width: 52, height: 76)
                }
            }
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.2)))
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 6) {
                Text("Scrolling Capture · \(model.width) × \(model.height) px")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                Text(model.status)
                    .font(.system(size: 11))
                    .foregroundStyle(model.warning ? Color.orange : Color.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Button(model.autoScrolling ? "Pause Auto-scroll" : "Auto-scroll") { session.toggleAutoScroll() }
                    Button("Done ↩") { session.finish(save: true) }.buttonStyle(.borderedProminent)
                    Button("Cancel") { session.finish(save: false) }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 460, height: 96)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
