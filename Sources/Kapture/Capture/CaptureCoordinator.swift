import AppKit
import UniformTypeIdentifiers

/// Orchestrates every capture flow and what happens afterwards.
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private var overlay: SelectionOverlayController?
    private var scrollSession: ScrollCaptureSession?
    private var webCapturer: WebPageCapturer?
    private(set) var history: [CaptureItem] = []
    private var lastArea: (rect: CGRect, displayID: CGDirectDisplayID)?

    var isBusy: Bool { overlay != nil || scrollSession != nil }

    func perform(_ action: HotkeyAction) {
        switch action {
        case .area: startSelection(.capture)
        case .fullscreen: captureFullscreen()
        case .window: startSelection(.capture, windowMode: true)
        case .ocr: startSelection(.ocr)
        case .scroll: startSelection(.scroll)
        case .pinArea: startSelection(.pin)
        }
    }

    // MARK: Flows

    func startSelection(_ mode: SelectionMode, windowMode: Bool = false, delay: TimeInterval = 0) {
        guard !isBusy else { return }
        if delay > 0 {
            Toast.show("Capturing in \(Int(delay)) s…")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.startSelection(mode, windowMode: windowMode)
            }
            return
        }
        let ctrl = SelectionOverlayController(mode: mode, windowMode: windowMode)
        overlay = ctrl
        Task {
            let outcome = await ctrl.run()
            self.overlay = nil
            guard let outcome else { return }
            await self.handle(outcome, mode: mode)
        }
    }

    private func handle(_ outcome: SelectionOutcome, mode: SelectionMode) async {
        switch outcome {
        case let .area(image, pps, rect, screen):
            lastArea = (rect, screen.displayID)
            let origin = screen.appKitRect(fromLocal: rect)
            switch mode {
            case .capture: deliver(image: image, pps: pps, originRect: origin)
            case .ocr: await runOCR(image: image, pps: pps)
            case .pin: PinController.pin(image: image, pps: pps, frame: origin)
            case .scroll: startScroll(rect: rect, screen: screen)
            }
        case let .window(info, screen):
            if mode == .scroll {
                let local = info.cgFrame.offsetBy(dx: -screen.cgFrame.minX, dy: -screen.cgFrame.minY)
                    .intersection(CGRect(origin: .zero, size: screen.frame.size))
                startScroll(rect: local, screen: screen)
                return
            }
            // Give the previously active app a moment to become active again so the window looks focused.
            try? await Task.sleep(for: .milliseconds(150))
            do {
                let shadow = mode == .capture && Prefs.windowShadow
                let (image, pps) = try await ScreenCapturer.captureWindow(id: info.id, shadow: shadow)
                let local = info.cgFrame.offsetBy(dx: -screen.cgFrame.minX, dy: -screen.cgFrame.minY)
                let origin = screen.appKitRect(fromLocal: local)
                switch mode {
                case .capture: deliver(image: image, pps: pps, originRect: origin)
                case .ocr: await runOCR(image: image, pps: pps)
                case .pin: PinController.pin(image: image, pps: pps, frame: origin)
                case .scroll: break
                }
            } catch {
                Toast.show("Window capture failed: \(error.localizedDescription)")
            }
        }
    }

    func captureFullscreen(delay: TimeInterval = 0) {
        guard !isBusy else { return }
        if delay > 0 {
            Toast.show("Capturing full screen in \(Int(delay)) s…")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.captureFullscreen() }
            return
        }
        let screen = NSScreen.underMouse
        Task {
            do {
                let content = try await ScreenCapturer.content()
                let image = try await ScreenCapturer.capture(screen: screen, content: content)
                deliver(image: image, pps: screen.backingScaleFactor, originRect: screen.frame)
            } catch {
                Permissions.showScreenCaptureAlert(error)
            }
        }
    }

    func captureLastArea() {
        guard let last = lastArea, let screen = NSScreen.screens.first(where: { $0.displayID == last.displayID }) else {
            startSelection(.capture)
            return
        }
        Task {
            do {
                let content = try await ScreenCapturer.content()
                let image = try await ScreenCapturer.capture(screen: screen, content: content, rect: last.rect)
                deliver(image: image, pps: screen.backingScaleFactor, originRect: screen.appKitRect(fromLocal: last.rect))
            } catch {
                Permissions.showScreenCaptureAlert(error)
            }
        }
    }

    private func startScroll(rect: CGRect, screen: NSScreen) {
        guard rect.width > 20, rect.height > 20 else { return }
        let session = ScrollCaptureSession(rect: rect, screen: screen)
        scrollSession = session
        session.onFinish = { [weak self] image, pps in
            self?.scrollSession = nil
            if let image { self?.deliver(image: image, pps: pps, originRect: nil) }
        }
        session.start()
    }

    func captureWebPage() {
        guard webCapturer == nil else { return }
        guard let (url, width) = WebPageCapturer.promptForURL() else { return }
        let capturer = WebPageCapturer()
        webCapturer = capturer
        Toast.show("Loading page and rendering full-page screenshot…", duration: 2.5)
        Task {
            defer { self.webCapturer = nil }
            do {
                let (image, pps) = try await capturer.capture(url: url, width: width)
                deliver(image: image, pps: pps, originRect: nil)
            } catch {
                Toast.show("Web capture failed: \(error.localizedDescription)", duration: 3)
            }
        }
    }

    // MARK: After capture

    /// Standard post-capture pipeline: sound → clipboard → bottom-right preview → save.
    /// With the preview on, saving is deferred to it (like macOS) so copying or dragging it out skips the file.
    func deliver(image: CGImage, pps: CGFloat, originRect: NSRect?) {
        let item = CaptureItem(image: image, pps: pps, originRect: originRect)
        ImageUtils.playShutter()
        if Prefs.copyToClipboard { ImageUtils.copyToPasteboard(image, pps: pps) }
        addToHistory(item)
        if Prefs.showThumbnail {
            ThumbnailManager.shared.show(item, autoSave: Prefs.saveToFile)
            return
        }
        if Prefs.saveToFile {
            do { _ = try item.saveToDefaultFolder() } catch { Toast.show("Save failed: \(error.localizedDescription)") }
        }
        if Prefs.copyToClipboard { Toast.show("Screenshot copied to clipboard") }
    }

    func addToHistory(_ item: CaptureItem) {
        history.removeAll { $0 === item }
        history.insert(item, at: 0)
        if history.count > 12 { history.removeLast(history.count - 12) }
    }

    func runOCR(image: CGImage, pps: CGFloat) async {
        let result = await OCR.recognize(image)
        if result.isEmpty {
            Toast.show("No text found")
            return
        }
        ImageUtils.copyText(result.combined)
        let count = result.combined.filter { !$0.isWhitespace }.count
        Toast.show("Copied recognized text (\(count) characters)")
        if Prefs.ocrShowWindow {
            TextResultWindow.show(text: result.text, codes: result.codes)
        }
    }

    // MARK: Misc menu actions

    func pinFromClipboard() {
        let pb = NSPasteboard.general
        guard let ns = NSImage(pasteboard: pb), let (cg, pps) = ImageUtils.cgImage(from: ns) else {
            Toast.show("No image on the clipboard")
            return
        }
        PinController.pin(image: cg, pps: pps, frame: nil)
    }

    func openImageInEditor() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let (cg, pps) = ImageUtils.load(url: url) else { return }
        let item = CaptureItem(image: cg, pps: pps)
        item.fileURL = url
        EditorWindowController.open(item: item)
    }

    func editClipboardImage() {
        guard let ns = NSImage(pasteboard: NSPasteboard.general), let (cg, pps) = ImageUtils.cgImage(from: ns) else {
            Toast.show("No image on the clipboard")
            return
        }
        EditorWindowController.open(item: CaptureItem(image: cg, pps: pps))
    }
}
