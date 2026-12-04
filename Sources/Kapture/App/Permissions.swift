import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
enum Permissions {
    static var hasScreenCapture: Bool { CGPreflightScreenCaptureAccess() }
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestScreenCapture() -> Bool { CGRequestScreenCaptureAccess() }

    static func requestAccessibility() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    static func openScreenCaptureSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    static func openKeyboardShortcutSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    static func showScreenCaptureAlert(_ error: Error? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Screen Recording permission required"
        alert.informativeText = """
        Kapture needs Screen Recording permission to take screenshots. Enable Kapture in System Settings → Privacy & Security → Screen & System Audio Recording, then restart Kapture.
        \(error.map { "\nError: \($0.localizedDescription)" } ?? "")
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            requestScreenCapture()
            openScreenCaptureSettings()
        }
    }

    // MARK: Launch at login

    static var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Kapture: launch at login change failed: \(error)")
            }
        }
    }
}

/// Toggles macOS's built-in screenshot shortcuts (⌘⇧3, ⌃⌘⇧3, ⌘⇧4, ⌃⌘⇧4) so Kapture can take them over.
enum SystemScreenshotShortcuts {
    private struct Entry { let id: Int; let ascii: Int; let keyCode: Int; let mods: Int }

    private static let entries: [Entry] = [
        Entry(id: 28, ascii: 51, keyCode: 20, mods: 1_179_648),  // ⌘⇧3  save screen
        Entry(id: 29, ascii: 51, keyCode: 20, mods: 1_441_792),  // ⌃⌘⇧3 copy screen
        Entry(id: 30, ascii: 52, keyCode: 21, mods: 1_179_648),  // ⌘⇧4  save area
        Entry(id: 31, ascii: 52, keyCode: 21, mods: 1_441_792),  // ⌃⌘⇧4 copy area
    ]

    /// true if macOS's own ⌘⇧4 is currently enabled
    static var systemShortcutsEnabled: Bool {
        guard let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys"),
            let entry = dict["30"] as? [String: Any] else { return true }
        if let b = entry["enabled"] as? Bool { return b }
        if let n = entry["enabled"] as? NSNumber { return n.boolValue }
        return true
    }

    @discardableResult
    static func setSystemShortcutsEnabled(_ enabled: Bool) -> Bool {
        var ok = true
        for e in entries {
            let plist = """
            <dict><key>enabled</key><\(enabled ? "true" : "false")/><key>value</key><dict><key>parameters</key>\
            <array><integer>\(e.ascii)</integer><integer>\(e.keyCode)</integer><integer>\(e.mods)</integer></array>\
            <key>type</key><string>standard</string></dict></dict>
            """
            ok = run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys",
                                           "-dict-add", "\(e.id)", plist]) && ok
        }
        let activate = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
        if FileManager.default.isExecutableFile(atPath: activate) {
            _ = run(activate, ["-u"])
        }
        return ok
    }

    private static func run(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
}
