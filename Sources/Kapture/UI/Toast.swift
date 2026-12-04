import AppKit
import SwiftUI

/// NSHostingView that reacts to the first click even when Kapture isn't the active app.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Panel that can take key status (for keyboard shortcuts) without activating the app.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Small HUD message near the bottom of the screen under the mouse.
@MainActor
enum Toast {
    private static var panel: NSPanel?
    private static var work: DispatchWorkItem?

    static func show(_ message: String, duration: TimeInterval = 1.6) {
        work?.cancel()
        panel?.orderOut(nil)

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        let size = label.intrinsicContentSize
        let w = min(max(size.width + 36, 140), 560), h: CGFloat = 38

        let screen = NSScreen.underMouse
        let frame = NSRect(x: screen.frame.midX - w / 2, y: screen.visibleFrame.minY + 90, width: w, height: h)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = h / 2
        bg.layer?.masksToBounds = true
        label.frame = NSRect(x: 18, y: (h - size.height) / 2, width: w - 36, height: size.height)
        bg.addSubview(label)
        p.contentView = bg
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p

        let item = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
                p.orderOut(nil)
            }
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }
}
