import AppKit
import Combine
import SwiftUI

@MainActor
final class EditorState: ObservableObject {
    @Published var tool: Tool = .arrow {
        didSet { recentTools.removeAll { $0 == tool }; recentTools.insert(tool, at: 0) }
    }
    @Published var color: NSColor = .systemRed
    @Published var sizeLevel: Int = 1
    @Published var filled = false
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var zoomText = "100%"
    /// Tool of the selected annotation, if any (its style is what the inspector edits).
    @Published var selectedTool: Tool?
    @Published var cropAspect: CropAspect = .free
    @Published var cropPortrait = false
    @Published var showShortcuts = false
    private(set) var recentTools: [Tool] = [.arrow]

    /// The tool to return to after cropping.
    var previousTool: Tool { recentTools.first { $0 != .crop } ?? .arrow }

    func cropRatio(for size: CGSize) -> CGFloat? {
        guard let r = cropAspect.ratio(for: size) else { return nil }
        // Original follows the image; fixed ratios are landscape unless flipped.
        return cropAspect == .original || !cropPortrait ? r : 1 / r
    }

    static let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue,
                                     .systemPurple, .black, .white]

    var strokeWidthPoints: CGFloat { [2, 4, 7][sizeLevel] }
    var fontSizePoints: CGFloat { [14, 20, 30][sizeLevel] }

    /// The tool whose style the inspector shows, or nil when the current tool has no style options.
    var styledTool: Tool? {
        let t = selectedTool ?? tool
        return t.isStyled ? t : nil
    }

    /// The tool a grouped toolbar button stands for: the active one, else the group's most recently used.
    func representative(of group: [Tool]) -> Tool {
        recentTools.first(where: group.contains) ?? group[0]
    }
}

enum CropAspect: String, CaseIterable, Identifiable {
    case free, original, square, fourThree, sixteenNine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .square: "1:1"
        case .fourThree: "4:3"
        case .sixteenNine: "16:9"
        }
    }

    func ratio(for size: CGSize) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: size.width / max(size.height, 1)
        case .square: 1
        case .fourThree: 4 / 3
        case .sixteenNine: 16 / 9
        }
    }

    var canFlip: Bool { self == .fourThree || self == .sixteenNine }
}

/// Centers the canvas in the part of the scroll view not covered by the toolbar and floating bars.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView, let sv = enclosingScrollView else { return r }
        let f = doc.frame, ins = sv.contentInsets, m = sv.magnification
        let aw = r.width - (ins.left + ins.right) / m, ah = r.height - (ins.top + ins.bottom) / m
        if f.width < aw { r.origin.x = -ins.left / m - (aw - f.width) / 2 }
        if f.height < ah { r.origin.y = -ins.top / m - (ah - f.height) / 2 }  // flipped: y grows downward
        return r
    }
}

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private static var open: [EditorWindowController] = []
    /// Space reserved under the canvas for the floating tool palette and inspector.
    static let bottomChrome: CGFloat = 104

    let item: CaptureItem
    let doc: EditorDocument
    let state = EditorState()
    let canvas: EditorCanvas
    let scrollView: NSScrollView
    private var bag: Set<AnyCancellable> = []
    private var undoItem: NSToolbarItem?
    private var redoItem: NSToolbarItem?
    private var sharePicker: NSSharingServicePicker?
    /// One share file per editor (own folder, so the name matches the screenshot), overwritten on each use.
    private lazy var shareURL = CaptureItem.tempDirectory
        .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(ImageUtils.fileName(for: item.date) + ".png")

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
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Kapture Editor"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 420)
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "KaptureEditor")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 8
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.drawsBackground = false  // the SwiftUI dot grid shows through
        canvas.controller = self

        window.contentView = NSHostingView(rootView: EditorRootView(state: state, controller: self))

        NotificationCenter.default.publisher(for: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
            .sink { [weak self] _ in self?.updateZoomText() }
            .store(in: &bag)
        for p in [state.$color.map { _ in () }.eraseToAnyPublisher(),
                  state.$sizeLevel.map { _ in () }.eraseToAnyPublisher(),
                  state.$filled.map { _ in () }.eraseToAnyPublisher()] {
            p.dropFirst().sink { [weak self] in DispatchQueue.main.async { self?.canvas.applyStyleToSelection() } }
                .store(in: &bag)
        }
        state.$tool.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.toolDidChange() } }
            .store(in: &bag)
        state.$cropAspect.combineLatest(state.$cropPortrait).dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.canvas.applyCropAspect() } }
            .store(in: &bag)
        documentChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func present() {
        guard let window else { return }
        let screen = NSScreen.underMouse.visibleFrame
        let img = item.pointSize
        let chrome = CGSize(width: 80, height: 52 + Self.bottomChrome + 40)
        let w = min(max(img.width + chrome.width, 800), max(screen.width * 0.92, 800))
        let h = min(max(img.height + chrome.height, 520), screen.height * 0.9)
        window.setFrame(NSRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h), display: false)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        let toolbarHeight = window.frame.height - window.contentLayoutRect.height
        scrollView.contentInsets = NSEdgeInsets(top: toolbarHeight, left: 0, bottom: Self.bottomChrome, right: 0)
        DispatchQueue.main.async {
            self.fitZoom()
            window.makeFirstResponder(self.canvas)
        }
    }

    // MARK: Toolbar

    private enum ItemID {
        static let undo = NSToolbarItem.Identifier("undo")
        static let redo = NSToolbarItem.Identifier("redo")
        static let share = NSToolbarItem.Identifier("share")
        static let done = NSToolbarItem.Identifier("done")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ItemID.undo, ItemID.redo, .flexibleSpace, ItemID.share, ItemID.done]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func button(_ label: String, symbol: String, tip: String, action: Selector) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.label = label
            i.toolTip = tip
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i.isBordered = true
            i.target = self
            i.action = action
            i.autovalidates = false
            return i
        }
        switch id {
        case ItemID.undo:
            undoItem = button("Undo", symbol: "arrow.uturn.backward", tip: "Undo ⌘Z", action: #selector(undoAction))
            return undoItem
        case ItemID.redo:
            redoItem = button("Redo", symbol: "arrow.uturn.forward", tip: "Redo ⇧⌘Z", action: #selector(redoAction))
            return redoItem
        case ItemID.share:
            let i = NSMenuToolbarItem(itemIdentifier: id)
            i.label = "Share"
            i.toolTip = "Copy, save, pin, share…"
            i.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
            i.menu = shareMenu()
            return i
        case ItemID.done:
            let i = NSToolbarItem(itemIdentifier: id)
            i.label = "Done"
            i.title = "Done"
            i.toolTip = "Copy & save, then close ⌘↩"
            i.isBordered = true
            i.target = self
            i.action = #selector(doneAction)
            if #available(macOS 26, *) { i.style = .prominent }
            return i
        default:
            return nil
        }
    }

    @objc private func undoAction() { undo() }
    @objc private func redoAction() { redo() }
    @objc private func doneAction() { done() }

    /// The editor the shared color panel reports to (its target isn't retained, so it's cleared on close).
    private static weak var colorPanelOwner: EditorWindowController?

    func showColorPanel() {
        let p = NSColorPanel.shared
        p.showsAlpha = true
        p.color = state.color
        p.setTarget(self)
        Self.colorPanelOwner = self
        p.setAction(#selector(colorPanelChanged(_:)))
        p.orderFront(nil)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) { state.color = sender.color }

    /// No key equivalents here: a toolbar menu would steal ⌘C from text fields. The main menu owns the shortcuts.
    private func shareMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, handler: action)
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            m.addItem(i)
        }
        add("Copy", "doc.on.doc") { [weak self] in self?.copyImage() }
        add("Save As…", "square.and.arrow.down") { [weak self] in self?.saveAs() }
        add("Pin to Screen", "pin") { [weak self] in self?.pin() }
        add("Recognize Text", "text.viewfinder") { [weak self] in self?.ocr() }
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Share", action: nil, keyEquivalent: ""))  // replaced in menuNeedsUpdate
        return m
    }

    // MARK: Zoom

    func fitZoom() {
        scrollView.layoutSubtreeIfNeeded()
        let ins = scrollView.contentInsets
        let avail = CGSize(width: scrollView.bounds.width - ins.left - ins.right - 48,
                           height: scrollView.bounds.height - ins.top - ins.bottom - 32)
        let doc = canvas.frame.size
        guard doc.width > 0, doc.height > 0, avail.width > 0, avail.height > 0 else { return }
        var mag = min(avail.width / doc.width, avail.height / doc.height, 1)
        if doc.height > doc.width * 2.5 {  // long screenshot: fit width and start at the top
            mag = min(avail.width / doc.width, 1)
        }
        scrollView.magnification = max(mag, scrollView.minMagnification)
        let clip = scrollView.contentView
        let top = NSRect(origin: NSPoint(x: clip.bounds.minX, y: -ins.top / scrollView.magnification), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(top).origin)
        scrollView.reflectScrolledClipView(clip)
        updateZoomText()
    }

    func zoom(by factor: CGFloat) {
        zoom(to: scrollView.magnification * factor)
    }

    func zoom(to mag: CGFloat) {
        let m = min(max(mag, scrollView.minMagnification), scrollView.maxMagnification)
        let center = NSPoint(x: canvas.visibleRect.midX, y: canvas.visibleRect.midY)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            scrollView.animator().setMagnification(m, centeredAt: center)
        }
        setZoomText(m)
    }

    func actualSize() { zoom(to: 1) }

    private func updateZoomText() { setZoomText(scrollView.magnification) }
    private func setZoomText(_ m: CGFloat) { state.zoomText = "\(Int((m * 100).rounded()))%" }

    func documentChanged() {
        state.canUndo = doc.canUndo
        state.canRedo = doc.canRedo
        undoItem?.isEnabled = doc.canUndo
        redoItem?.isEnabled = doc.canRedo
        window?.subtitle = "\(doc.base.width) × \(doc.base.height)"
    }

    func undo() { canvas.undo(nil) }
    func redo() { canvas.redo(nil) }

    // MARK: Output

    /// The image as it would be saved, including a crop that hasn't been applied yet.
    private func rendered() -> CGImage {
        canvas.clearTransientState()
        let img = doc.export()
        guard canvas.hasPendingCrop, let r = canvas.cropRect, let cropped = img.cropping(to: r.integral) else { return img }
        return cropped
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
        guard doc.dirty || canvas.hasPendingCrop else { return true }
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
        if Self.colorPanelOwner === self { NSColorPanel.shared.setTarget(nil) }
        EditorWindowController.open.removeAll { $0 === self }
    }
}

extension EditorWindowController: NSMenuDelegate {
    /// Rebuilds the system Share submenu with the current rendering each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let url = try? ImageUtils.save(rendered(), pps: doc.pps, to: shareURL, format: .png) else { return }
        let picker = NSSharingServicePicker(items: [url])
        sharePicker = picker
        menu.removeItem(at: menu.numberOfItems - 1)
        menu.addItem(picker.standardShareMenuItem)
    }
}

// MARK: - SwiftUI chrome

struct ScrollContainer: NSViewRepresentable {
    let view: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { view }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

extension Tool {
    /// Tools with color / size options.
    var isStyled: Bool { [.arrow, .line, .rect, .ellipse, .pen, .highlighter, .text, .counter].contains(self) }
}

extension View {
    /// Liquid Glass on macOS 26+, a material with a soft shadow before that.
    @ViewBuilder func floatingGlass(_ shape: some Shape) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background {
                shape.fill(.regularMaterial)
                    .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
            }
        }
    }
}

extension View {
    /// A faint capsule behind the view while the pointer is over it.
    func hoverHighlight(_ enabled: Bool = true) -> some View { modifier(HoverHighlight(enabled: enabled)) }
}

struct HoverHighlight: ViewModifier {
    let enabled: Bool
    @StateObject private var hovering = Box(false)  // not @State: keeps the project buildable with CLT only

    func body(content: Content) -> some View {
        content
            .background(enabled && hovering.value ? Color.primary.opacity(0.08) : .clear, in: Capsule())
            .onHover { hovering.value = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering.value)
    }
}

/// Lets neighbouring glass shapes blend and morph into each other on macOS 26+.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 8) { content }
        } else {
            content
        }
    }
}

/// Neutral backdrop with a fixed-size dot grid (drawn behind the scroll view so it doesn't scale with zoom).
struct DotGrid: View {
    static let background = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.9, alpha: 1)
    }

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22, r: CGFloat = 1
            var dots = Path()
            for x in stride(from: step / 2, to: size.width, by: step) {
                for y in stride(from: step / 2, to: size.height, by: step) {
                    dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                }
            }
            ctx.fill(dots, with: .color(.primary.opacity(0.13)))
        }
        .background(Color(nsColor: Self.background))
    }
}

/// Pops up a menu at the mouse (used where a SwiftUI `Menu` can't be styled like the surrounding buttons).
@MainActor func popUpMenu(_ items: [NSMenuItem]) {
    let m = NSMenu()
    items.forEach(m.addItem)
    m.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
}

struct EditorRootView: View {
    @ObservedObject var state: EditorState
    let controller: EditorWindowController

    var body: some View {
        ZStack {
            DotGrid().ignoresSafeArea()
            ScrollContainer(view: controller.scrollView).ignoresSafeArea()
        }
            .overlay(alignment: .bottom) {
                GlassGroup {
                VStack(spacing: 8) {
                    Group {
                        if state.tool == .crop {
                            CropBar(state: state, canvas: controller.canvas)
                        } else if let tool = state.styledTool {
                            InspectorBar(state: state, tool: tool, onCustomColor: controller.showColorPanel)
                        }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    ToolPalette(state: state)
                }
                }
                .padding(.bottom, 14)
                .animation(.snappy(duration: 0.2), value: state.tool == .crop ? nil : state.styledTool)
            }
            .overlay(alignment: .bottomTrailing) {
                ZoomPill(state: state, controller: controller).padding(14)
            }
            .overlay(alignment: .bottomLeading) {
                Button { state.showShortcuts.toggle() } label: {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 34, height: 30)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .floatingGlass(Capsule())
                .help("Keyboard Shortcuts (?)")
                .padding(14)
            }
            .overlay {
                if state.showShortcuts {
                    ShortcutsOverlay { state.showShortcuts = false }
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(.snappy(duration: 0.2), value: state.showShortcuts)
    }
}

/// Cheat sheet for every editor shortcut. Esc, ? or a click outside closes it.
struct ShortcutsOverlay: View {
    let dismiss: () -> Void

    private typealias Section = (title: String, rows: [(keys: [String], label: String)])

    /// Width of the key column in each column of sections.
    private static let keyWidths: [CGFloat] = [24, 96, 74]

    private static let columns: [[Section]] = [
        [("Tools", Tool.allCases.map { ([$0.shortcut.uppercased()], $0.name) })],
        [("Editing", [(["⇧", "drag"], "Constrain angle / square"),
                      (["⌘", "drag"], "Move any annotation"),
                      (["⌫"], "Delete selection"),
                      (["←↑↓→"], "Nudge (⇧ for 10 pt)"),
                      (["double-click"], "Edit text"),
                      (["esc"], "Deselect"),
                      (["⌘", "Z"], "Undo"),
                      (["⇧", "⌘", "Z"], "Redo")]),
         ("Crop", [(["↩"], "Apply"),
                   (["esc"], "Cancel"),
                   (["⇧", "drag"], "Keep proportions")])],
        [("View", [(["⌘", "="], "Zoom in"),
                   (["⌘", "−"], "Zoom out"),
                   (["⌘", "0"], "Actual size"),
                   (["⌘", "9"], "Zoom to fit"),
                   (["pinch"], "Zoom")]),
         ("Output", [(["⌘", "C"], "Copy"),
                     (["⌘", "S"], "Save"),
                     (["⇧", "⌘", "S"], "Save as…"),
                     (["⌘", "↩"], "Copy, save & close"),
                     (["?"], "Show / hide this sheet")])],
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
            VStack(alignment: .leading, spacing: 14) {
                Text("Keyboard Shortcuts").font(.headline)
                HStack(alignment: .top, spacing: 28) {
                    ForEach(Self.columns.indices, id: \.self) { c in
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Self.columns[c].indices, id: \.self) { i in
                                section(Self.columns[c][i], keyWidth: Self.keyWidths[c])
                            }
                        }
                    }
                }
            }
            .padding(20)
            .fixedSize()
            .floatingGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func section(_ s: Section, keyWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            ForEach(s.rows.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        ForEach(s.rows[i].keys, id: \.self) { k in
                            Text(k)
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .padding(.horizontal, 5)
                                .frame(minWidth: 20, minHeight: 19)
                                .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    .frame(width: keyWidth, alignment: .leading)
                    Text(s.rows[i].label).font(.system(size: 12))
                }
            }
        }
    }
}

/// Floating tool palette. Related tools share a button: it shows the group's last-used tool, and clicking it
/// again while active (or right-clicking) lists the rest.
struct ToolPalette: View {
    @ObservedObject var state: EditorState
    @Namespace private var highlight

    private static let sections: [[[Tool]]] = [
        [[.select]],
        [[.arrow], [.rect, .ellipse, .line], [.pen], [.highlighter]],
        [[.text], [.counter]],
        [[.pixelate, .blur], [.crop]],
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.sections.indices, id: \.self) { i in
                if i > 0 { Divider().frame(height: 20) }
                HStack(spacing: 2) {
                    ForEach(Self.sections[i], id: \.self) { group in groupButton(group) }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .animation(.snappy(duration: 0.25), value: state.tool)
        .floatingGlass(Capsule())
    }

    private func groupButton(_ group: [Tool]) -> some View {
        let tool = state.representative(of: group)
        let active = group.contains(state.tool)
        return Button {
            if active, group.count > 1 { showMenu(group) } else { state.tool = tool }
        } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 30)
                .foregroundStyle(active ? Color.white : Color.primary)
                .background {
                    if active { Capsule().fill(Color.accentColor).matchedGeometryEffect(id: "selection", in: highlight) }
                }
                .hoverHighlight(!active)
                .overlay(alignment: .bottomTrailing) {
                    if group.count > 1 {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 6, weight: .heavy))
                            .foregroundStyle(active ? Color.white.opacity(0.85) : Color.secondary)
                            .padding(.trailing, 4).padding(.bottom, 3)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(group.count > 1 ? group.map(\.title).joined(separator: " · ") : tool.title)
        .contextMenu {
            if group.count > 1 {
                ForEach(group, id: \.self) { t in
                    Button { state.tool = t } label: { Label(t.title, systemImage: t.symbol) }
                }
            }
        }
    }

    private func showMenu(_ group: [Tool]) {
        popUpMenu(group.map { t in
            let i = ClosureMenuItem(title: t.title) { [state] in state.tool = t }
            i.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
            i.state = state.tool == t ? .on : .off
            return i
        })
    }
}

/// Style options for the current tool (or the selected annotation): color, size, fill.
struct InspectorBar: View {
    @ObservedObject var state: EditorState
    let tool: Tool
    let onCustomColor: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(Array(EditorState.palette.enumerated()), id: \.offset) { _, c in
                    Button { state.color = c } label: {
                        Circle()
                            .fill(Color(nsColor: c))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: isSelected(c) ? 2 : 0))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                customColorButton
            }

            Divider().frame(height: 18)

            HStack(spacing: 2) {
                ForEach(0..<3) { level in
                    chip(selected: state.sizeLevel == level) { state.sizeLevel = level } label: { sizeGlyph(level) }
                        .help(["Small", "Medium", "Large"][level])
                }
            }

            if tool == .rect || tool == .ellipse {
                Divider().frame(height: 18)
                HStack(spacing: 2) {
                    chip(selected: !state.filled) { state.filled = false } label: { Image(systemName: "square") }
                        .help("Outline")
                    chip(selected: state.filled) { state.filled = true } label: { Image(systemName: "square.fill") }
                        .help("Filled")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .floatingGlass(Capsule())
    }

    private var customColorButton: some View {
        let custom = !EditorState.palette.contains(where: isSelected)
        return Button(action: onCustomColor) {
            Circle()
                .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                .frame(width: 16, height: 16)
                .overlay { if custom { Circle().fill(Color(nsColor: state.color)).padding(3.5) } }
                .padding(3)
                .overlay(Circle().strokeBorder(Color.primary, lineWidth: custom ? 2 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Custom color…")
    }

    @ViewBuilder private func sizeGlyph(_ level: Int) -> some View {
        if tool == .text || tool == .counter {
            Text("A").font(.system(size: [10, 13, 17][level], weight: .semibold))
        } else {
            Capsule().frame(width: 16, height: [2, 3.5, 6][level])
        }
    }

    private func chip(selected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .frame(width: 30, height: 24)
                .background(selected ? Color.primary.opacity(0.14) : .clear, in: Capsule())
                .hoverHighlight(!selected)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func isSelected(_ c: NSColor) -> Bool {
        guard let a = c.usingColorSpace(.sRGB), let b = state.color.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
    }
}

/// Crop options: aspect ratio, orientation, cancel / apply (Esc / Return).
struct CropBar: View {
    @ObservedObject var state: EditorState
    let canvas: EditorCanvas

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(CropAspect.allCases) { a in
                    Button { state.cropAspect = a } label: {
                        Text(a.title)
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                            .background(state.cropAspect == a ? Color.primary.opacity(0.14) : .clear, in: Capsule())
                            .hoverHighlight(state.cropAspect != a)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            Button { state.cropPortrait.toggle() } label: {
                Image(systemName: state.cropPortrait ? "rectangle.portrait" : "rectangle")
                    .frame(width: 30, height: 24)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!state.cropAspect.canFlip)
            .opacity(state.cropAspect.canFlip ? 1 : 0.35)
            .help("Portrait / landscape")

            Divider().frame(height: 18)

            Button("Cancel") { canvas.cancelCrop() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 6)
                .help("Esc")
            Button { canvas.applyCrop() } label: {
                Text("Crop")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(Color.accentColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Return")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .floatingGlass(Capsule())
    }
}

/// Zoom out / level (click for presets) / zoom in.
struct ZoomPill: View {
    @ObservedObject var state: EditorState
    let controller: EditorWindowController

    var body: some View {
        HStack(spacing: 0) {
            button("minus", help: "Zoom out") { controller.zoom(by: 1 / 1.25) }
            Button(action: showPresets) {
                Text(state.zoomText).monospacedDigit().frame(minWidth: 44, minHeight: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Zoom presets")
            button("plus", help: "Zoom in") { controller.zoom(by: 1.25) }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 4)
        .floatingGlass(Capsule())
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 26, height: 26).contentShape(Rectangle()).hoverHighlight()
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func showPresets() {
        let c = controller
        popUpMenu([
            ClosureMenuItem(title: "Zoom to Fit") { c.fitZoom() },
            ClosureMenuItem(title: "Actual Size (100%)") { c.actualSize() },
            ClosureMenuItem(title: "200%") { c.zoom(to: 2) },
        ])
    }
}
