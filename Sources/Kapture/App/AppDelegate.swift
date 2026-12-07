import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        CaptureItem.removeTempFiles()  // leftovers from a previous run (e.g. after a crash)
        setupMainMenu()

        if SelfTest.runIfRequested() { return }

        statusBar = StatusBarController()
        HotkeyManager.shared.onTrigger = { action in CaptureCoordinator.shared.perform(action) }
        HotkeyManager.shared.registerAll()

        if !UserDefaults.standard.bool(forKey: Prefs.Key.didOnboard) {
            UserDefaults.standard.set(true, forKey: Prefs.Key.didOnboard)
            if !Permissions.hasScreenCapture { Permissions.requestScreenCapture() }
            SettingsWindow.show(tab: Permissions.hasScreenCapture ? 1 : 2)
        } else if !Permissions.hasScreenCapture {
            Permissions.requestScreenCapture()
        }
    }

    /// Write any screenshots whose previews are still on screen.
    func applicationWillTerminate(_ notification: Notification) {
        ThumbnailManager.shared.removeAll()
        CaptureItem.removeTempFiles()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindow.show()
        return true
    }

    /// Accessory apps have no visible menu bar, but key equivalents (⌘C, ⌘Z, ⌘S…) still route through it.
    private func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Kapture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Save", action: #selector(EditorCanvas.saveImage(_:)), keyEquivalent: "s")
        let saveAs = fileMenu.addItem(withTitle: "Save As…", action: #selector(EditorCanvas.saveImageAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let done = fileMenu.addItem(withTitle: "Done", action: #selector(EditorCanvas.finishEditing(_:)), keyEquivalent: "\r")
        done.keyEquivalentModifierMask = [.command]
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Zoom In", action: #selector(EditorCanvas.zoomIn(_:)), keyEquivalent: "=")
        view.addItem(withTitle: "Zoom Out", action: #selector(EditorCanvas.zoomOut(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Actual Size", action: #selector(EditorCanvas.zoomToActualSize(_:)), keyEquivalent: "0")
        view.addItem(withTitle: "Zoom to Fit", action: #selector(EditorCanvas.zoomToFit(_:)), keyEquivalent: "9")
        view.addItem(.separator())
        view.addItem(withTitle: "Keyboard Shortcuts", action: #selector(EditorCanvas.toggleShortcuts(_:)), keyEquivalent: "/")
        viewItem.submenu = view
        main.addItem(viewItem)

        NSApp.mainMenu = main
    }

    @objc private func openSettings() { SettingsWindow.show() }
}
