import AppKit
import Combine
import SwiftUI

@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(tab: Int = 0) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Kapture Settings"
            w.isReleasedWhenClosed = false
            window = w
        }
        window?.contentView = NSHostingView(rootView: SettingsView(initialTab: tab))
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @StateObject private var tab: Box<Int>

    init(initialTab: Int) { _tab = StateObject(wrappedValue: Box(initialTab)) }

    var body: some View {
        TabView(selection: $tab.value) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(0)
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "keyboard") }.tag(1)
            PermissionSettings().tabItem { Label("Permissions", systemImage: "lock.shield") }.tag(2)
        }
        .padding(16)
        .frame(width: 560, height: 520)
    }
}

struct GeneralSettings: View {
    @AppStorage(Prefs.Key.copyToClipboard) private var copyToClipboard = true
    @AppStorage(Prefs.Key.saveToFile) private var saveToFile = true
    @AppStorage(Prefs.Key.saveFolder) private var saveFolder = Prefs.defaultFolder.path
    @AppStorage(Prefs.Key.imageFormat) private var imageFormat = ImageFormat.png.rawValue
    @AppStorage(Prefs.Key.showThumbnail) private var showThumbnail = true
    @AppStorage(Prefs.Key.thumbnailDuration) private var thumbnailDuration = 30.0
    @AppStorage(Prefs.Key.playSound) private var playSound = true
    @AppStorage(Prefs.Key.windowShadow) private var windowShadow = true
    @AppStorage(Prefs.Key.ocrShowWindow) private var ocrShowWindow = true
    @AppStorage(Prefs.Key.crosshairStyle) private var crosshairStyle = CrosshairStyle.invert.rawValue
    @StateObject private var launchAtLogin = Box(Permissions.launchAtLogin)

    var body: some View {
        Form {
            Section("After Capture") {
                Toggle("Copy to clipboard", isOn: $copyToClipboard)
                Toggle("Save to folder automatically", isOn: $saveToFile)
                HStack {
                    Text(saveFolder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                    Button("Open") { openFolder() }
                }
                Picker("Format", selection: $imageFormat) {
                    Text("PNG").tag("png")
                    Text("JPG").tag("jpg")
                }
                Toggle("Show floating preview in the bottom-right corner", isOn: $showThumbnail)
                Picker("Preview stays for", selection: $thumbnailDuration) {
                    Text("10 seconds").tag(10.0)
                    Text("20 seconds").tag(20.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                    Text("2 minutes").tag(120.0)
                    Text("5 minutes").tag(300.0)
                    Text("Until dismissed").tag(0.0)
                }
                .disabled(!showThumbnail)
            }
            Section("Other") {
                Picker("Crosshair guide lines", selection: $crosshairStyle) {
                    ForEach(CrosshairStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Play shutter sound", isOn: $playSound)
                Toggle("Include shadow in window captures", isOn: $windowShadow)
                Toggle("Show result window after OCR (text is always copied)", isOn: $ocrShowWindow)
                Toggle("Launch at login", isOn: $launchAtLogin.value)
                    .onChange(of: launchAtLogin.value) { _, v in Permissions.launchAtLogin = v }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: saveFolder)
        if p.runModal() == .OK, let url = p.url { saveFolder = url.path }
    }

    private func openFolder() {
        let url = URL(fileURLWithPath: saveFolder)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}

struct ShortcutSettings: View {
    @StateObject private var systemEnabled = Box(SystemScreenshotShortcuts.systemShortcutsEnabled)
    @StateObject private var message = Box("")

    var body: some View {
        Form {
            Section("Global Shortcuts") {
                ForEach(HotkeyAction.allCases) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        ShortcutRecorder(action: action)
                    }
                }
            }
            Section("Replace macOS Screenshot Shortcuts") {
                Text("macOS's built-in ⌘⇧3 / ⌘⇧4 take priority over other apps. To let Kapture handle them, turn off the system screenshot shortcuts (the ⌘⇧5 recording toolbar is kept).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Label(systemEnabled.value ? "System screenshot shortcuts: enabled" : "System screenshot shortcuts: off (handled by Kapture)",
                          systemImage: systemEnabled.value ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(systemEnabled.value ? Color.orange : Color.green)
                    Spacer()
                }
                HStack {
                    Button(systemEnabled.value ? "Turn Off System Shortcuts" : "Restore System Shortcuts") {
                        let ok = SystemScreenshotShortcuts.setSystemShortcutsEnabled(!systemEnabled.value)
                        systemEnabled.value = SystemScreenshotShortcuts.systemShortcutsEnabled
                        HotkeyManager.shared.registerAll()
                        message.value = ok ? "Updated. If it doesn't take effect, log out and back in." : "Failed. Please change it manually in System Settings."
                    }
                    Button("Open Keyboard Shortcut Settings") { Permissions.openKeyboardShortcutSettings() }
                }
                if !message.value.isEmpty { Text(message.value).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutRecorder: View {
    let action: HotkeyAction
    @StateObject private var combo = Box<HotkeyCombo?>(nil)
    @StateObject private var recording = Box(false)
    @StateObject private var monitor = Box<Any?>(nil)

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording.value ? stop() : start()
            } label: {
                Text(recording.value ? "Press shortcut…" : (combo.value?.display ?? "None"))
                    .frame(minWidth: 110)
                    .foregroundStyle(recording.value ? Color.accentColor : (combo.value == nil ? Color.secondary : Color.primary))
            }
            Button {
                HotkeyManager.shared.setCombo(nil, for: action)
                reload()
            } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .help("Clear")
                .disabled(combo.value == nil)
            Button {
                HotkeyManager.shared.resetToDefault(action)
                reload()
            } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .help("Reset to default")
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .hotkeysChanged)) { _ in reload() }
        .onDisappear { if recording.value { stop() } }
    }

    private func reload() {
        combo.value = HotkeyManager.shared.combo(for: action)
        if !recording.value { HotkeyManager.shared.registerAll() }
    }

    private func start() {
        recording.value = true
        HotkeyManager.shared.unregisterAll()
        monitor.value = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {  // Esc cancels
                stop()
                return nil
            }
            if let c = HotkeyCombo.from(event: event) {
                HotkeyManager.shared.setCombo(c, for: action)
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        recording.value = false
        if let m = monitor.value { NSEvent.removeMonitor(m) }
        monitor.value = nil
        reload()
    }
}

struct PermissionSettings: View {
    @StateObject private var screen = Box(Permissions.hasScreenCapture)
    @StateObject private var ax = Box(Permissions.hasAccessibility)
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                row(title: "Screen & System Audio Recording", detail: "Required for capturing", ok: screen.value) {
                    Permissions.requestScreenCapture()
                    Permissions.openScreenCaptureSettings()
                }
                row(title: "Accessibility", detail: "Only needed for Scrolling Capture → Auto-scroll", ok: ax.value) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            } footer: {
                Text("After granting screen recording, Kapture usually needs a restart.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Restart Kapture") { relaunch() }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in
            screen.value = Permissions.hasScreenCapture
            ax.value = Permissions.hasAccessibility
        }
    }

    private func row(title: String, detail: String, ok: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(ok ? .green : .red)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok { Button("Grant…", action: action) }
        }
    }

    private func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; open \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}
