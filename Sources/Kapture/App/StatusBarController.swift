import AppKit

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    override init() {
        super.init()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Kapture")
            button.image?.isTemplate = true
        }
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let hk = HotkeyManager.shared

        func item(_ title: String, _ action: HotkeyAction?, symbol: String, _ handler: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, handler: handler)
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if let action, let combo = hk.combo(for: action) {
                i.keyEquivalent = combo.key.count == 1 ? combo.key.lowercased() : ""
                i.keyEquivalentModifierMask = combo.cocoaModifiers
            }
            menu.addItem(i)
        }
        let c = CaptureCoordinator.shared

        item("Capture Area", .area, symbol: "crop") { c.startSelection(.capture) }
        item("Capture Window", .window, symbol: "macwindow") { c.startSelection(.capture, windowMode: true) }
        item("Capture Full Screen", .fullscreen, symbol: "display") { c.captureFullscreen() }
        item("Capture Previous Area", nil, symbol: "arrow.clockwise") { c.captureLastArea() }

        let delayed = NSMenuItem(title: "Timed Capture", action: nil, keyEquivalent: "")
        delayed.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let sub = NSMenu()
        for s in [3, 5, 10] {
            sub.addItem(ClosureMenuItem(title: "Area · in \(s) s") { c.startSelection(.capture, delay: TimeInterval(s)) })
        }
        sub.addItem(.separator())
        for s in [3, 5, 10] {
            sub.addItem(ClosureMenuItem(title: "Full Screen · in \(s) s") { c.captureFullscreen(delay: TimeInterval(s)) })
        }
        delayed.submenu = sub
        menu.addItem(delayed)

        menu.addItem(.separator())
        item("Scrolling Capture", .scroll, symbol: "arrow.down.to.line.compact") { c.startSelection(.scroll) }
        item("Capture Web Page from URL…", nil, symbol: "globe") { c.captureWebPage() }

        menu.addItem(.separator())
        item("Capture Text (OCR)", .ocr, symbol: "text.viewfinder") { c.startSelection(.ocr) }
        item("Capture & Pin to Screen", .pinArea, symbol: "pin") { c.startSelection(.pin) }
        item("Pin Image from Clipboard", nil, symbol: "doc.on.clipboard") { c.pinFromClipboard() }
        if PinController.count > 0 {
            item("Close All Pins (\(PinController.count))", nil, symbol: "pin.slash") { PinController.closeAll() }
        }

        menu.addItem(.separator())
        item("Open Image to Annotate…", nil, symbol: "pencil.tip.crop.circle") { c.openImageInEditor() }
        item("Annotate Clipboard Image", nil, symbol: "pencil.and.outline") { c.editClipboardImage() }

        let recent = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recent.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
        let rsub = NSMenu()
        if c.history.isEmpty {
            let empty = NSMenuItem(title: "None yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            rsub.addItem(empty)
        } else {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            for h in c.history {
                let i = ClosureMenuItem(title: "\(f.string(from: h.date))  ·  \(h.image.width)×\(h.image.height)") {
                    ThumbnailManager.shared.show(h)
                }
                let thumb = h.nsImage
                let s = min(48 / max(thumb.size.width, 1), 32 / max(thumb.size.height, 1))
                thumb.size = NSSize(width: thumb.size.width * s, height: thumb.size.height * s)
                i.image = thumb
                rsub.addItem(i)
            }
        }
        recent.submenu = rsub
        menu.addItem(recent)
        item("Open Screenshot Folder", nil, symbol: "folder") {
            let url = Prefs.saveFolderURL
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        }

        menu.addItem(.separator())
        if !Permissions.hasScreenCapture {
            item("⚠️ Grant Screen Recording Permission…", nil, symbol: "exclamationmark.triangle") { SettingsWindow.show(tab: 2) }
        }
        if SystemScreenshotShortcuts.systemShortcutsEnabled {
            item("Take Over ⌘⇧3 / ⌘⇧4…", nil, symbol: "keyboard") { SettingsWindow.show(tab: 1) }
        }
        let settings = ClosureMenuItem(title: "Settings…") { SettingsWindow.show() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        let quit = ClosureMenuItem(title: "Quit Kapture") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() {
        // Let the menu close before starting a capture so it isn't in the frozen screenshot.
        DispatchQueue.main.async { [handler] in handler() }
    }
}
