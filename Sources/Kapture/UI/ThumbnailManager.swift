import AppKit
import SwiftUI

/// The floating previews stacked in the bottom-right corner after each capture.
@MainActor
final class ThumbnailManager {
    static let shared = ThumbnailManager()
    private var entries: [ThumbnailEntry] = []
    private let maxVisible = 5
    private let margin: CGFloat = 18
    private let spacing: CGFloat = 12

    func show(_ item: CaptureItem, autoSave: Bool = false) {
        let entry = ThumbnailEntry(item: item, manager: self)
        entry.pendingSave = autoSave
        entries.insert(entry, at: 0)
        while entries.count > maxVisible {
            let old = entries.removeLast()
            old.cancelTimer()
            old.savePendingIfNeeded()
            old.panel.orderOut(nil)
        }
        let screen = NSScreen.underMouse
        let vf = screen.visibleFrame
        // start just outside the right edge, then slide in
        entry.panel.setFrame(NSRect(x: vf.maxX + 10, y: vf.minY + margin, width: entry.size.width,
                                    height: entry.size.height), display: false)
        entry.panel.orderFrontRegardless()
        layout(on: screen)
        entry.scheduleDismiss()
    }

    func remove(_ entry: ThumbnailEntry, animated: Bool = true) {
        entry.cancelTimer()
        guard let idx = entries.firstIndex(where: { $0 === entry }) else { return }
        entries.remove(at: idx)
        let p = entry.panel
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                p.animator().alphaValue = 0
                p.animator().setFrame(p.frame.offsetBy(dx: p.frame.width / 2, dy: 0), display: true)
            }) { p.orderOut(nil) }
        } else {
            p.orderOut(nil)
        }
        layout(on: nil)
    }

    func removeAll() {
        for e in entries { e.cancelTimer(); e.savePendingIfNeeded(); e.panel.orderOut(nil) }
        entries.removeAll()
    }

    private func layout(on screen: NSScreen?) {
        let s = screen ?? entries.first?.panel.screen ?? NSScreen.underMouse
        let vf = s.visibleFrame
        var y = vf.minY + margin
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for e in entries {
                let f = NSRect(x: vf.maxX - e.size.width - margin, y: y, width: e.size.width, height: e.size.height)
                e.panel.animator().setFrame(f, display: true)
                e.panel.animator().alphaValue = 1
                y += e.size.height + spacing
            }
        }
    }
}

@MainActor
final class ThumbnailEntry {
    let item: CaptureItem
    let panel: NSPanel
    let size: CGSize
    private weak var manager: ThumbnailManager?
    private var timer: Timer?
    private var hovering = false
    private var dragging = false
    let hover = Box(false)
    /// Auto-save deferred until the preview goes away, like macOS: timing out, Save, Pin and OCR write the
    /// file; Copy, dragging it into another app, Save As and Annotate (the editor saves on Done) don't.
    var pendingSave = false

    init(item: CaptureItem, manager: ThumbnailManager) {
        self.item = item
        self.manager = manager
        let ps = item.pointSize
        let maxW: CGFloat = 260, maxH: CGFloat = 180
        let scale = min(maxW / max(ps.width, 1), maxH / max(ps.height, 1), 1)
        size = CGSize(width: max(150, (ps.width * scale).rounded()), height: max(96, (ps.height * scale).rounded()))

        panel = KeyablePanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.alphaValue = 0
        let host = ThumbnailHostingView(rootView: ThumbnailView(image: item.nsImage, entry: self, hover: hover))
        host.entry = self
        let container = HoverTrackingView(frame: NSRect(origin: .zero, size: size))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        container.onHover = { [weak self] inside in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.12)) { self.hover.value = inside }
            self.hoverChanged(inside)
        }
        panel.contentView = container
    }

    func scheduleDismiss() {
        cancelTimer()
        let d = Prefs.thumbnailDuration
        guard d > 0, !hovering, !dragging else { return }
        timer = Timer.scheduledTimer(withTimeInterval: d, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    func cancelTimer() {
        timer?.invalidate()
        timer = nil
    }

    func hoverChanged(_ inside: Bool) {
        guard !dragging else { return }
        hovering = inside
        if inside { cancelTimer() } else { scheduleDismiss() }
    }

    // MARK: Actions

    func close(save: Bool = true) {
        if save { savePendingIfNeeded() }
        pendingSave = false
        manager?.remove(self)
    }

    func savePendingIfNeeded() {
        guard pendingSave, item.fileURL == nil else { return }
        pendingSave = false
        do { _ = try item.saveToDefaultFolder() } catch { Toast.show("Save failed: \(error.localizedDescription)") }
    }

    func copy() {
        ImageUtils.copyToPasteboard(item.image, pps: item.pps)
        Toast.show("Copied to clipboard")
        close(save: false)
    }

    func save() {
        if let url = item.fileURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            do {
                let url = try item.saveToDefaultFolder()
                Toast.show("Saved to \(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)")
            } catch {
                Toast.show("Save failed: \(error.localizedDescription)")
            }
        }
        close(save: false)
    }

    func saveAs() {
        cancelTimer()
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ImageUtils.fileName(for: item.date) + ".png"
        panel.allowedContentTypes = [.png, .jpeg]
        guard panel.runModal() == .OK, let url = panel.url else {
            scheduleDismiss()  // cancelled: keep the preview
            return
        }
        do {
            try ImageUtils.save(item.image, pps: item.pps, to: url)
            item.fileURL = url
            close(save: false)
        } catch {
            Toast.show("Save failed: \(error.localizedDescription)")
            scheduleDismiss()
        }
    }

    func edit() {
        close(save: false)
        EditorWindowController.open(item: item)
    }

    func ocr() {
        close()
        let item = item
        Task { await CaptureCoordinator.shared.runOCR(image: item.image, pps: item.pps) }
    }

    func pin() {
        close()
        PinController.pin(image: item.image, pps: item.pps, frame: item.originRect)
    }

    // MARK: Drag & drop

    /// Like macOS's own thumbnail: hide while dragging, close if the drop is accepted, come back otherwise.
    func dragBegan() {
        dragging = true
        cancelTimer()
        hover.value = false
        panel.alphaValue = 0
    }

    func dragEnded(accepted: Bool) {
        dragging = false
        hovering = false
        if accepted {
            close(save: false)
        } else {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
            scheduleDismiss()
        }
    }
}

/// Hosts the SwiftUI thumbnail and starts an AppKit drag session (which, unlike SwiftUI's `.onDrag`,
/// reports whether the drop was accepted).
final class ThumbnailHostingView<Content: View>: NSHostingView<Content> {
    weak var entry: ThumbnailEntry? {
        didSet { dragSource.entry = entry }
    }
    private let dragSource = ThumbnailDragSource()
    private var mouseDownPoint: NSPoint?
    private var dragStarted = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
        dragStarted = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragStarted, let start = mouseDownPoint, let entry else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        guard let url = entry.item.dragURL() else { return }
        dragStarted = true
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: entry.item.nsImage)
        let session = beginDraggingSession(with: [item], event: event, source: dragSource)
        session.animatesToStartingPositionsOnCancelOrFail = false
        entry.dragBegan()
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        if dragStarted { dragStarted = false; return }
        super.mouseUp(with: event)
    }
}

/// Separate object because NSHostingView's own NSDraggingSource methods can't be overridden.
final class ThumbnailDragSource: NSObject, NSDraggingSource {
    weak var entry: ThumbnailEntry?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let accepted = operation != []
        MainActor.assumeIsolated { entry?.dragEnded(accepted: accepted) }
    }
}

struct ThumbnailView: View {
    let image: NSImage
    let entry: ThumbnailEntry
    @ObservedObject var hover: Box<Bool>

    var body: some View {
        ZStack {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture { entry.edit() }

            if hover.value {
                Color.black.opacity(0.38).allowsHitTesting(false)
                VStack(spacing: 0) {
                    HStack {
                        circleButton("xmark", help: "Close") { entry.close() }
                        Spacer()
                        circleButton("pin.fill", help: "Pin to screen") { entry.pin() }
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        pillButton("Copy") { entry.copy() }
                        pillButton(entry.item.fileURL == nil ? "Save" : "Show") { entry.save() }
                    }
                    Spacer()
                    HStack {
                        circleButton("pencil.tip.crop.circle", help: "Annotate") { entry.edit() }
                        Spacer()
                        circleButton("square.and.arrow.down", help: "Save As…") { entry.saveAs() }
                        Spacer()
                        circleButton("text.viewfinder", help: "Recognize text") { entry.ocr() }
                    }
                }
                .padding(8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
    }

    private func circleButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func pillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.92)))
        }
        .buttonStyle(.plain)
    }
}

/// Reports mouse enter/exit even while Kapture is not the active app.
final class HoverTrackingView: NSView {
    var onHover: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}
