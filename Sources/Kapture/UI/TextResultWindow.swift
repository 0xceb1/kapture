import AppKit
import SwiftUI

/// Shows OCR output in an editable text box.
@MainActor
enum TextResultWindow {
    private static var windows: [NSWindow] = []

    static func show(text: String, codes: [String]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Recognized Text"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: TextResultView(text: text, codes: codes) { [weak window] in
            window?.close()
        })
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { n in
            Task { @MainActor in windows.removeAll { $0 === (n.object as? NSWindow) } }
        }
    }
}

struct TextResultView: View {
    @StateObject private var text: Box<String>
    let codes: [String]
    let onClose: () -> Void
    @StateObject private var copied = Box(false)

    init(text: String, codes: [String], onClose: @escaping () -> Void) {
        _text = StateObject(wrappedValue: Box(text))
        self.codes = codes
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !codes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("QR / Barcodes", systemImage: "qrcode").font(.headline)
                    ForEach(codes, id: \.self) { c in
                        HStack {
                            Text(c).textSelection(.enabled).lineLimit(2)
                            Spacer()
                            if let url = URL(string: c), url.scheme?.hasPrefix("http") == true {
                                Button("Open") { NSWorkspace.shared.open(url) }
                            }
                            Button("Copy") { ImageUtils.copyText(c) }
                        }
                    }
                }
                Divider()
            }
            TextEditor(text: $text.value)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            HStack {
                Text("\(text.value.filter { !$0.isWhitespace }.count) characters").foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button(copied.value ? "Copied ✓" : "Copy All") {
                    ImageUtils.copyText(text.value)
                    copied.value = true
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
        .frame(minWidth: 380, minHeight: 260)
    }
}
