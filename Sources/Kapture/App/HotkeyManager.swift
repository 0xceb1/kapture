import AppKit
import Carbon.HIToolbox

enum HotkeyAction: String, CaseIterable, Identifiable {
    case area, fullscreen, window, ocr, scroll, pinArea

    var id: String { rawValue }

    var title: String {
        switch self {
        case .area: return "Capture area (Space: window)"
        case .fullscreen: return "Capture full screen"
        case .window: return "Capture window"
        case .ocr: return "Capture text (OCR)"
        case .scroll: return "Scrolling capture"
        case .pinArea: return "Capture & pin to screen"
        }
    }

    var defaultCombo: HotkeyCombo? {
        let cs = UInt32(cmdKey | shiftKey)
        switch self {
        case .area: return HotkeyCombo(keyCode: UInt32(kVK_ANSI_4), modifiers: cs, key: "4")
        case .fullscreen: return HotkeyCombo(keyCode: UInt32(kVK_ANSI_3), modifiers: cs, key: "3")
        case .ocr: return HotkeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: cs, key: "2")
        case .scroll: return HotkeyCombo(keyCode: UInt32(kVK_ANSI_6), modifiers: cs, key: "6")
        case .window, .pinArea: return nil
        }
    }
}

struct HotkeyCombo: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey)
    var modifiers: UInt32
    /// Display name of the key, e.g. "4", "A", "F1"
    var key: String

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + key
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { f.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { f.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { f.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { f.insert(.command) }
        return f
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        return m
    }

    static let specialKeys: [UInt16: String] = [
        UInt16(kVK_Space): "Space", UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥",
        UInt16(kVK_Delete): "⌫", UInt16(kVK_Escape): "⎋", UInt16(kVK_LeftArrow): "←",
        UInt16(kVK_RightArrow): "→", UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
        UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
        UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
    ]

    static func from(event: NSEvent) -> HotkeyCombo? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let name: String
        if let special = specialKeys[event.keyCode] {
            name = special
        } else if let chars = event.characters(byApplyingModifiers: [])?.uppercased(), !chars.isEmpty {
            // (charactersIgnoringModifiers still applies Shift, which would turn ⇧4 into "$")
            name = chars
        } else {
            return nil
        }
        let isFunctionKey = name.hasPrefix("F") && name.count >= 2
        if mods.isEmpty && !isFunctionKey { return nil }
        return HotkeyCombo(keyCode: UInt32(event.keyCode), modifiers: carbonModifiers(mods), key: name)
    }
}

/// Global hotkeys via Carbon RegisterEventHotKey (does not need Accessibility permission).
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onTrigger: ((HotkeyAction) -> Void)?

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actionsByID: [UInt32: HotkeyAction] = [:]
    private var temporary: [UInt32: () -> Void] = [:]
    private var nextTempID: UInt32 = 1000
    private var installed = false
    private let signature: OSType = 0x4B41_5054  // 'KAPT'

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if status == noErr {
                let id = hk.id
                Task { @MainActor in HotkeyManager.shared.fire(id) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private func fire(_ id: UInt32) {
        if let action = actionsByID[id] {
            onTrigger?(action)
        } else if let handler = temporary[id] {
            handler()
        }
    }

    private func defaultsKey(_ a: HotkeyAction) -> String { "hotkey.\(a.rawValue)" }

    func combo(for action: HotkeyAction) -> HotkeyCombo? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey(action)) else { return action.defaultCombo }
        if data.isEmpty { return nil }  // explicitly cleared
        return try? JSONDecoder().decode(HotkeyCombo.self, from: data)
    }

    func setCombo(_ combo: HotkeyCombo?, for action: HotkeyAction) {
        if let combo {
            // Remove the same combo from any other action.
            for other in HotkeyAction.allCases where other != action && self.combo(for: other) == combo {
                UserDefaults.standard.set(Data(), forKey: defaultsKey(other))
            }
            UserDefaults.standard.set(try? JSONEncoder().encode(combo), forKey: defaultsKey(action))
        } else {
            UserDefaults.standard.set(Data(), forKey: defaultsKey(action))
        }
        NotificationCenter.default.post(name: .hotkeysChanged, object: nil)
    }

    func resetToDefault(_ action: HotkeyAction) {
        UserDefaults.standard.removeObject(forKey: defaultsKey(action))
        NotificationCenter.default.post(name: .hotkeysChanged, object: nil)
    }

    func registerAll() {
        installHandler()
        unregisterAll()
        for (i, action) in HotkeyAction.allCases.enumerated() {
            guard let combo = combo(for: action) else { continue }
            let id = UInt32(i + 1)
            if let ref = register(combo, id: id) {
                refs[id] = ref
                actionsByID[id] = action
            }
        }
    }

    func unregisterAll() {
        for (id, ref) in refs where actionsByID[id] != nil {
            UnregisterEventHotKey(ref)
            refs[id] = nil
        }
        actionsByID.removeAll()
    }

    private func register(_ combo: HotkeyCombo, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { NSLog("Kapture: failed to register hotkey \(combo.display): \(status)") }
        return status == noErr ? ref : nil
    }

    /// Registers a short-lived global hotkey (e.g. Esc / Return during scroll capture).
    func registerTemporary(keyCode: Int, modifiers: UInt32 = 0, handler: @escaping () -> Void) -> UInt32? {
        installHandler()
        let id = nextTempID
        nextTempID += 1
        guard let ref = register(HotkeyCombo(keyCode: UInt32(keyCode), modifiers: modifiers, key: ""), id: id) else {
            return nil
        }
        refs[id] = ref
        temporary[id] = handler
        return id
    }

    func unregisterTemporary(_ id: UInt32) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        temporary[id] = nil
    }
}

extension Notification.Name {
    static let hotkeysChanged = Notification.Name("KaptureHotkeysChanged")
}
