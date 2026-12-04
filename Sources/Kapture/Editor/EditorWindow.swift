import AppKit
import Combine
import SwiftUI

@MainActor
final class EditorState: ObservableObject {
    @Published var tool: Tool = .arrow
    @Published var color: NSColor = .systemRed
    @Published var sizeLevel: Int = 1
    @Published var filled = false
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var zoomText = "100%"
    @Published var imageInfo = ""

    static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue,
                                     .systemPurple, .black, .white]

    var strokeWidthPoints: CGFloat { [2, 4, 7][sizeLevel] }
    var fontSizePoints: CGFloat { [14, 20, 30][sizeLevel] }
}

final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return r }
        let f = doc.frame
        if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
        if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
        return r
    }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [EditorWindowController] = []

    let item: CaptureItem
    let doc: EditorDocument
    let state = EditorState()
    let canvas: EditorCanvas
    let scrollView: NSScrollView
    private var bag: Set<AnyCancellable> = []

    static func open(item: CaptureItem) {
        let c = EditorWindowController(item: item)
        open.append(c)
        c.present()
    }

    private init(item: CaptureItem) {
        self.item = item
        doc = EditorDocument(image: item.image, pps: item.pps)
        canvas = EditorCanvas(doc: doc, state: state)
        scrollView = NSScrollView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Kapture Editor"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 1080, height: 420)
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self

        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 8
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(white: 0.18, alpha: 1)
        canvas.controller = self

        window.contentView = NSHostingView(rootView: EditorRootView(state: state, controller: self))

        NotificationCenter.default.publisher(for: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
            .sink { [weak self] _ in self?.updateZoomText() }
            .store(in: &bag)
        state.$color.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.applyStyleToSelection() } }
            .store(in: &bag)
        state.$sizeLevel.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.applyStyleToSelection() } }
            .store(in: &bag)
        state.$filled.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.applyStyleToSelection() } }
            .store(in: &bag)
        state.$tool.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.commitText() } }
            .store(in: &bag)
        documentChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func present() {
        guard let window else { return }
        let screen = NSScreen.underMouse.visibleFrame
        let img = item.pointSize
        let chrome = CGSize(width: 40, height: 110)
        let w = min(max(img.width + chrome.width, 1080), max(screen.width * 0.92, 1080))
        let h = min(max(img.height + chrome.height, 520), screen.height * 0.9)
        window.setFrame(NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h), display: false)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            self.fitZoom()
            window.makeFirstResponder(self.canvas)
        }
    }

    // MARK: Zoom

    func fitZoom() {
        scrollView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView.bounds.size
        let clipSize = CGSize(width: clip.width * scrollView.magnification, height: clip.height * scrollView.magnification)
        let doc = canvas.frame.size
        guard doc.width > 0, doc.height > 0 else { return }
        var mag = min((clipSize.width - 24) / doc.width, (clipSize.height - 24) / doc.height, 1)
        if doc.height > doc.width * 2.5 {  // long screenshot: fit width and start at the top
            mag = min((clipSize.width - 24) / doc.width, 1)
        }
        scrollView.magnification = max(mag, scrollView.minMagnification)
        canvas.scroll(.zero)
        updateZoomText()
    }

    func zoom(by factor: CGFloat) {
        scrollView.setMagnification(scrollView.magnification * factor, centeredAt: NSPoint(x: canvas.visibleRect.midX, y: canvas.visibleRect.midY))
        updateZoomText()
    }

    func actualSize() {
        scrollView.magnification = 1
        updateZoomText()
    }

    private func updateZoomText() { state.zoomText = "\(Int((scrollView.magnification * 100).rounded()))%" }

    func documentChanged() {
        state.canUndo = doc.canUndo
        state.canRedo = doc.canRedo
        state.imageInfo = "\(doc.base.width) × \(doc.base.height)"
    }

    func undo() { canvas.undo(nil) }
    func redo() { canvas.redo(nil) }

    // MARK: Output

    private func rendered() -> CGImage {
        canvas.clearTransientState()
        return doc.export()
    }

    func copyImage() {
        ImageUtils.copyToPasteboard(rendered(), pps: doc.pps)
        Toast.show("Copied to clipboard")
    }

    func save() {
        let img = rendered()
        item.update(image: img)
        do {
            if item.fileURL == nil { _ = try item.saveToDefaultFolder() }
            doc.markClean()
            Toast.show("Saved \(item.fileURL?.lastPathComponent ?? "")")
        } catch {
            Toast.show("Save failed: \(error.localizedDescription)")
        }
    }

    func saveAs() {
        guard let window else { return }
        let img = rendered()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (item.fileURL?.deletingPathExtension().lastPathComponent ?? ImageUtils.fileName(for: item.date)) + ".png"
        panel.allowedContentTypes = [.png, .jpeg]
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            do {
                try ImageUtils.save(img, pps: self.doc.pps, to: url)
                self.doc.markClean()
                Toast.show("Saved \(url.lastPathComponent)")
            } catch {
                Toast.show("Save failed: \(error.localizedDescription)")
            }
        }
    }

    func pin() {
        PinController.pin(image: rendered(), pps: doc.pps, frame: nil)
    }

    func ocr() {
        let img = rendered(), pps = doc.pps
        Task { await CaptureCoordinator.shared.runOCR(image: img, pps: pps) }
    }

    func share(from view: NSView) {
        let img = rendered()
        let tmp = CaptureItem(image: img, pps: doc.pps)
        guard let url = tmp.dragURL() else { return }
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Copy (and save if auto-save is on) then close.
    func done() {
        let img = rendered()
        item.update(image: img)
        ImageUtils.copyToPasteboard(img, pps: doc.pps)
        if Prefs.saveToFile, item.fileURL == nil { _ = try? item.saveToDefaultFolder() }
        CaptureCoordinator.shared.addToHistory(item)
        doc.markClean()
        Toast.show(item.fileURL != nil ? "Copied and saved" : "Copied to clipboard")
        window?.close()
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.clearTransientState()
        guard doc.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Keep your annotations?"
        alert.informativeText = "Save copies the image to the clipboard and writes it back to the screenshot file."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            done()
            return false  // done() closes the window
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        EditorWindowController.open.removeAll { $0 === self }
    }
}

// MARK: - SwiftUI chrome

struct ScrollContainer: NSViewRepresentable {
    let view: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { view }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

/// Anchor view for the share picker.
struct ShareButton: NSViewRepresentable {
    let controller: EditorWindowController
    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")!,
                         target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        b.bezelStyle = .texturedRounded
        b.toolTip = "Share"
        return b
    }
    func updateNSView(_ nsView: NSButton, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }
    @MainActor final class Coordinator: NSObject {
        let controller: EditorWindowController
        init(controller: EditorWindowController) { self.controller = controller }
        @objc func tap(_ sender: NSButton) { controller.share(from: sender) }
    }
}

struct EditorRootView: View {
    @ObservedObject var state: EditorState
    let controller: EditorWindowController

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollContainer(view: controller.scrollView)
            statusBar
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 1) {
                ForEach(Tool.allCases) { t in
                    Button { state.tool = t } label: {
                        Image(systemName: t.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(state.tool == t ? Color.accentColor.opacity(0.85) : Color.clear))
                            .foregroundStyle(state.tool == t ? Color.white : Color.primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(t.title)
                }
            }

            Divider().frame(height: 22)

            HStack(spacing: 3) {
                ForEach(Array(EditorState.palette.enumerated()), id: \.offset) { _, c in
                    Button { state.color = c } label: {
                        Circle()
                            .fill(Color(nsColor: c))
                            .frame(width: 15, height: 15)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: isSelected(c) ? 2.5 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                }
                ColorPicker("", selection: Binding(get: { Color(nsColor: state.color) },
                                                   set: { state.color = NSColor($0) }), supportsOpacity: true)
                    .labelsHidden()
                    .frame(width: 30)
            }

            Picker("", selection: $state.sizeLevel) {
                Text("S").tag(0)
                Text("M").tag(1)
                Text("L").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 88)
            .help("Line width / font size")

            Toggle(isOn: $state.filled) { Image(systemName: "square.fill") }
                .toggleStyle(.button)
                .help("Fill rectangles / ellipses")

            Divider().frame(height: 22)

            Button { controller.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!state.canUndo).help("Undo ⌘Z")
            Button { controller.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!state.canRedo).help("Redo ⇧⌘Z")

            Spacer(minLength: 4)

            Button { controller.ocr() } label: { Image(systemName: "text.viewfinder") }.help("Recognize text")
            Button { controller.pin() } label: { Image(systemName: "pin") }.help("Pin to screen")
            ShareButton(controller: controller).frame(width: 30, height: 24)
            Button { controller.saveAs() } label: { Image(systemName: "square.and.arrow.down") }.help("Save As… ⇧⌘S")
            Button { controller.copyImage() } label: { Image(systemName: "doc.on.doc") }.help("Copy ⌘C")
            Button("Done") { controller.done() }
                .keyboardShortcut(.return, modifiers: [.command])
                .buttonStyle(.borderedProminent)
                .help("Copy & save, then close ⌘↩")
        }
        .controlSize(.regular)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Text(state.imageInfo).monospacedDigit()
            Text("·")
            Text("Shift: constrain angle/ratio · ⌘-drag: move · Double-click text to edit · Delete: remove")
            Spacer()
            Button { controller.zoom(by: 1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(.plain)
            Button(state.zoomText) { controller.fitZoom() }.buttonStyle(.plain).monospacedDigit().help("Fit to window")
            Button { controller.zoom(by: 1.25) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(.plain)
            Button("1:1") { controller.actualSize() }.buttonStyle(.plain)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private func isSelected(_ c: NSColor) -> Bool {
        guard let a = c.usingColorSpace(.sRGB), let b = state.color.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
    }
}
