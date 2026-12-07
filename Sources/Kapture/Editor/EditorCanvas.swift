import AppKit
import Carbon.HIToolbox

@MainActor
final class EditorDocument {
    private(set) var base: CGImage
    let pps: CGFloat
    var annotations: [Annotation] = []
    private var undoStack: [(CGImage, [Annotation])] = []
    private var redoStack: [(CGImage, [Annotation])] = []
    private var cachedEffects: EffectLayers?
    private(set) var dirty = false

    init(image: CGImage, pps: CGFloat) {
        base = image
        self.pps = pps
    }

    var imageSize: CGSize { CGSize(width: base.width, height: base.height) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Effect layers are expensive on huge (scrolling) captures, so build them on demand only.
    var effects: EffectLayers {
        let needed = annotations.contains { $0.tool == .pixelate || $0.tool == .blur }
        guard needed else { return cachedEffects ?? EffectLayers(pixelated: nil, blurred: nil) }
        if let e = cachedEffects { return e }
        let e = EffectLayers.make(for: base)
        cachedEffects = e
        return e
    }

    func effectsForDrawing(including extra: Annotation?) -> EffectLayers {
        if let extra, extra.tool == .pixelate || extra.tool == .blur, cachedEffects == nil {
            cachedEffects = EffectLayers.make(for: base)
        }
        return cachedEffects ?? effects
    }

    func snapshot() {
        undoStack.append((base, annotations))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        dirty = true
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((base, annotations))
        restore(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((base, annotations))
        restore(next)
    }

    private func restore(_ s: (CGImage, [Annotation])) {
        if s.0 !== base { cachedEffects = nil }
        base = s.0
        annotations = s.1
        dirty = true
    }

    func crop(to rect: CGRect) {
        let r = rect.integral.intersection(CGRect(origin: .zero, size: imageSize))
        guard r.width >= 4, r.height >= 4, let cropped = base.cropping(to: r) else { return }
        snapshot()
        base = cropped
        cachedEffects = nil
        for i in annotations.indices { annotations[i].offset(dx: -r.minX, dy: -r.minY) }
    }

    var nextCounter: Int { (annotations.filter { $0.tool == .counter }.map(\.number).max() ?? 0) + 1 }

    func export() -> CGImage {
        if annotations.isEmpty { return base }
        return AnnotationRenderer.render(base: base, annotations: annotations, effects: effects) ?? base
    }

    func markClean() { dirty = false }
}

/// The drawing surface. Its frame is the image size in points; geometry is converted to image pixels.
final class EditorCanvas: NSView, NSTextFieldDelegate {
    let doc: EditorDocument
    let state: EditorState
    weak var controller: EditorWindowController?

    private var current: Annotation?
    private(set) var selectedID: UUID? {
        didSet { state.selectedTool = selectedID.flatMap { id in doc.annotations.first { $0.id == id }?.tool } }
    }
    private var dragLast: CGPoint?
    private var didSnapshotForDrag = false
    private var cropStart: CGPoint?
    private var cropRect: CGRect?
    private var textField: NSTextField?
    private var editingTextID: UUID?
    private var textOrigin: CGPoint = .zero

    init(doc: EditorDocument, state: EditorState) {
        self.doc = doc
        self.state = state
        super.init(frame: .zero)
        clipsToBounds = true
        updateFrameSize()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateFrameSize() {
        setFrameSize(NSSize(width: CGFloat(doc.base.width) / doc.pps, height: CGFloat(doc.base.height) / doc.pps))
    }

    private var magnification: CGFloat { enclosingScrollView?.magnification ?? 1 }

    /// Converts a stroke width in screen points to image pixels.
    private func px(_ points: CGFloat) -> CGFloat { points * doc.pps }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let v = convert(event.locationInWindow, from: nil)
        return CGPoint(x: v.x * doc.pps, y: v.y * doc.pps)
    }

    func changed() {
        needsDisplay = true
        controller?.documentChanged()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawCheckerboard(dirtyRect)
        ctx.saveGState()
        ctx.scaleBy(x: 1 / doc.pps, y: 1 / doc.pps)
        let size = doc.imageSize
        ctx.interpolationQuality = magnification * doc.pps >= 2 ? .none : .high
        AnnotationRenderer.drawImage(doc.base, in: CGRect(origin: .zero, size: size), ctx: ctx)
        ctx.interpolationQuality = .high
        let effects = doc.effectsForDrawing(including: current)
        for a in doc.annotations where a.id != editingTextID {
            AnnotationRenderer.draw(a, ctx: ctx, imageSize: size, effects: effects)
        }
        if let c = current { AnnotationRenderer.draw(c, ctx: ctx, imageSize: size, effects: effects) }

        let hair = doc.pps / magnification
        if let id = selectedID, let a = doc.annotations.first(where: { $0.id == id }) {
            let r = a.bounds.insetBy(dx: -4 * hair, dy: -4 * hair)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5 * hair)
            ctx.setLineDash(phase: 0, lengths: [5 * hair, 3 * hair])
            ctx.stroke(r)
            ctx.setLineDash(phase: 0, lengths: [])
        }
        if let crop = cropRect {
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
            ctx.addRect(CGRect(origin: .zero, size: size))
            ctx.addRect(crop)
            ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(.white)
            ctx.setLineWidth(1.5 * hair)
            ctx.stroke(crop)
            let label = "\(Int(crop.width)) × \(Int(crop.height))"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12 * hair, weight: .medium),
                                                        .foregroundColor: NSColor.white,
                                                        .backgroundColor: NSColor.black.withAlphaComponent(0.6)]
            NSAttributedString(string: " \(label) ", attributes: attrs).draw(at: CGPoint(x: crop.minX, y: crop.maxY + 4 * hair))
        }
        ctx.restoreGState()
    }

    private func drawCheckerboard(_ dirty: NSRect) {
        let rect = dirty.intersection(bounds)  // dirty rects can extend past bounds (e.g. while the view has a shadow)
        NSColor(white: 0.96, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.88, alpha: 1).setFill()
        let s: CGFloat = 8
        let x0 = Int(rect.minX / s), x1 = Int(rect.maxX / s) + 1
        let y0 = Int(rect.minY / s), y1 = Int(rect.maxY / s) + 1
        for y in y0..<y1 { for x in x0..<x1 where (x + y) % 2 == 0 { CGRect(x: CGFloat(x) * s, y: CGFloat(y) * s, width: s, height: s).fill() } }
    }

    // MARK: Mouse

    private func hit(_ p: CGPoint) -> Annotation? {
        let tol = 4 * doc.pps / magnification
        return doc.annotations.last { $0.hitTest(p, tolerance: tol) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = imagePoint(event)
        if textField != nil {
            commitText()
            if state.tool == .text { return }
        }
        let strokeW = px(state.strokeWidthPoints)

        // In any tool, ⌘-click or clicking a selected annotation drags it.
        if state.tool == .select || event.modifierFlags.contains(.command) {
            if let a = hit(p) {
                if event.clickCount == 2, a.tool == .text { beginText(at: a.p1, editing: a); return }
                selectedID = a.id
                dragLast = p
                didSnapshotForDrag = false
            } else {
                selectedID = nil
            }
            needsDisplay = true
            return
        }

        selectedID = nil
        switch state.tool {
        case .text:
            if let a = hit(p), a.tool == .text {
                beginText(at: a.p1, editing: a)
            } else {
                beginText(at: p, editing: nil)
            }
        case .counter:
            doc.snapshot()
            doc.annotations.append(Annotation(tool: .counter, p1: p, p2: p, color: state.color,
                                              width: strokeW, fontSize: px(state.fontSizePoints), number: doc.nextCounter))
            changed()
        case .pen, .highlighter:
            current = Annotation(tool: state.tool, p1: p, p2: p, points: [p], color: state.color, width: strokeW)
        case .crop:
            cropStart = p
            cropRect = nil
        default:
            current = Annotation(tool: state.tool, p1: p, p2: p, color: state.color, width: strokeW, filled: state.filled)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var p = imagePoint(event)
        let size = doc.imageSize
        if let last = dragLast, let id = selectedID, let idx = doc.annotations.firstIndex(where: { $0.id == id }) {
            if !didSnapshotForDrag { doc.snapshot(); didSnapshotForDrag = true }
            doc.annotations[idx].offset(dx: p.x - last.x, dy: p.y - last.y)
            dragLast = p
            changed()
            return
        }
        if let start = cropStart {
            p.x = min(max(p.x, 0), size.width)
            p.y = min(max(p.y, 0), size.height)
            cropRect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(start.x - p.x), height: abs(start.y - p.y)).integral
            needsDisplay = true
            return
        }
        guard var c = current else { return }
        if c.tool == .pen || c.tool == .highlighter {
            if event.modifierFlags.contains(.shift), let first = c.points.first {
                c.points = [first, p]  // straight stroke
            } else {
                c.points.append(p)
            }
        } else {
            if event.modifierFlags.contains(.shift) { p = constrain(from: c.p1, to: p, tool: c.tool) }
            c.p2 = p
        }
        current = c
        autoscroll(with: event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragLast = nil; didSnapshotForDrag = false }
        if cropStart != nil {
            cropStart = nil
            if let r = cropRect, r.width >= 8, r.height >= 8 {
                doc.crop(to: r)
                cropRect = nil
                updateFrameSize()
                controller?.fitZoom()
                state.tool = .arrow
            }
            cropRect = nil
            changed()
            return
        }
        guard let c = current else { return }
        current = nil
        let minSize = 3 * doc.pps
        let valid: Bool
        switch c.tool {
        case .pen, .highlighter: valid = !c.points.isEmpty
        case .arrow, .line: valid = hypot(c.p2.x - c.p1.x, c.p2.y - c.p1.y) >= minSize
        default: valid = c.rect.width >= minSize && c.rect.height >= minSize
        }
        if valid {
            doc.snapshot()
            doc.annotations.append(c)
        }
        changed()
    }

    private func constrain(from a: CGPoint, to b: CGPoint, tool: Tool) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        switch tool {
        case .arrow, .line:
            let angle = atan2(dy, dx)
            let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
            let len = hypot(dx, dy)
            return CGPoint(x: a.x + cos(snapped) * len, y: a.y + sin(snapped) * len)
        default:
            let s = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -s : s), y: a.y + (dy < 0 ? -s : s))
        }
    }

    // MARK: Text

    private func beginText(at p: CGPoint, editing existing: Annotation?) {
        let fontSize = existing?.fontSize ?? px(state.fontSizePoints)
        let color = existing?.color ?? state.color
        let field = NSTextField(string: existing?.text ?? "")
        field.font = .systemFont(ofSize: fontSize / doc.pps, weight: .semibold)
        field.textColor = color
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .exterior
        field.delegate = self
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.placeholderString = "Type text"
        let origin = CGPoint(x: p.x / doc.pps - 2, y: p.y / doc.pps)
        field.frame = NSRect(origin: origin, size: NSSize(width: 120, height: fontSize / doc.pps * 1.3 + 4))
        addSubview(field)
        textField = field
        textOrigin = p
        editingTextID = existing?.id
        fitTextField()
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func fitTextField() {
        guard let f = textField else { return }
        let s = NSAttributedString(string: f.stringValue.isEmpty ? "Type text" : f.stringValue,
                                   attributes: [.font: f.font as Any]).size()
        f.setFrameSize(NSSize(width: max(80, s.width + 24), height: s.height + 6))
    }

    func controlTextDidChange(_ obj: Notification) { fitTextField() }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelText()
            return true
        }
        return false
    }

    private func cancelText() {
        guard let f = textField else { return }
        textField = nil
        f.removeFromSuperview()
        editingTextID = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func commitText() {
        guard let f = textField else { return }
        textField = nil
        let s = f.stringValue
        f.removeFromSuperview()
        if let id = editingTextID, let idx = doc.annotations.firstIndex(where: { $0.id == id }) {
            if s != doc.annotations[idx].text {
                doc.snapshot()
                if s.isEmpty { doc.annotations.remove(at: idx) } else { doc.annotations[idx].text = s }
            }
        } else if !s.trimmingCharacters(in: .whitespaces).isEmpty {
            doc.snapshot()
            doc.annotations.append(Annotation(tool: .text, p1: textOrigin, p2: textOrigin, color: state.color,
                                              width: px(state.strokeWidthPoints), text: s, fontSize: px(state.fontSizePoints)))
        }
        editingTextID = nil
        window?.makeFirstResponder(self)
        changed()
    }

    // MARK: Styling the selection

    func applyStyleToSelection() {
        guard let id = selectedID, let idx = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
        doc.snapshot()
        var a = doc.annotations[idx]
        a.color = state.color
        a.filled = state.filled
        if a.tool == .text || a.tool == .counter { a.fontSize = px(state.fontSizePoints) } else { a.width = px(state.strokeWidthPoints) }
        doc.annotations[idx] = a
        changed()
    }

    func deleteSelection() {
        guard let id = selectedID, let idx = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
        doc.snapshot()
        doc.annotations.remove(at: idx)
        selectedID = nil
        changed()
    }

    func clearTransientState() {
        commitText()
        current = nil
        cropRect = nil
        cropStart = nil
        needsDisplay = true
    }

    // MARK: Keyboard & responder actions

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelection()
            return
        case kVK_Escape:
            if cropRect != nil || cropStart != nil { cropRect = nil; cropStart = nil; needsDisplay = true; return }
            selectedID = nil
            needsDisplay = true
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard let id = selectedID, let idx = doc.annotations.firstIndex(where: { $0.id == id }) else { break }
            let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * doc.pps
            let k = Int(event.keyCode)
            let dx: CGFloat = k == kVK_LeftArrow ? -step : (k == kVK_RightArrow ? step : 0)
            let dy: CGFloat = k == kVK_UpArrow ? -step : (k == kVK_DownArrow ? step : 0)
            doc.snapshot()
            doc.annotations[idx].offset(dx: dx, dy: dy)
            changed()
            return
        default:
            break
        }
        if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = Tool.allCases.first(where: { $0.shortcut == ch }) {
            state.tool = tool
            return
        }
        super.keyDown(with: event)
    }

    @objc func undo(_ sender: Any?) {
        clearTransientState()
        doc.undo()
        selectedID = nil
        updateFrameSize()
        changed()
    }

    @objc func redo(_ sender: Any?) {
        clearTransientState()
        doc.redo()
        updateFrameSize()
        changed()
    }

    @objc func copy(_ sender: Any?) { controller?.copyImage() }
    @objc func delete(_ sender: Any?) { deleteSelection() }
    @objc func saveImage(_ sender: Any?) { controller?.save() }
    @objc func saveImageAs(_ sender: Any?) { controller?.saveAs() }
    @objc func finishEditing(_ sender: Any?) { controller?.done() }
}
