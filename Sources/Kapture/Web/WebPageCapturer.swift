import AppKit
import WebKit

/// Full-page screenshot of a URL rendered off-screen with WebKit (no scrolling, no seams,
/// sticky headers appear once). For logged-in pages use the scrolling capture instead.
@MainActor
final class WebPageCapturer: NSObject, WKNavigationDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private var loadContinuation: CheckedContinuation<Void, Error>?

    static let maxHeight: CGFloat = 30_000

    static func promptForURL() -> (URL, CGFloat)? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Capture Web Page"
        alert.informativeText = "Enter a URL. Kapture renders the whole page in the background and produces one tall image.\n(For pages that need you to be logged in, use Scrolling Capture.)"
        let field = NSTextField(frame: NSRect(x: 0, y: 30, width: 380, height: 24))
        field.placeholderString = "https://example.com"
        if let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           s.hasPrefix("http"), URL(string: s) != nil {
            field.stringValue = s
        }
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 24), pullsDown: false)
        let widths: [(String, CGFloat)] = [("Desktop 1280 pt", 1280), ("Wide 1440 pt", 1440), ("Tablet 834 pt", 834), ("Phone 390 pt", 390)]
        for (t, _) in widths { popup.addItem(withTitle: t) }
        let saved = Prefs.webCaptureWidth
        popup.selectItem(at: widths.firstIndex { $0.1 == saved } ?? 0)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 56))
        box.addSubview(field)
        box.addSubview(popup)
        alert.accessoryView = box
        alert.addButton(withTitle: "Capture")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        var text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) else { return nil }
        let width = widths[max(0, popup.indexOfSelectedItem)].1
        UserDefaults.standard.set(Double(width), forKey: Prefs.Key.webCaptureWidth)
        return (url, width)
    }

    func capture(url: URL, width: CGFloat) async throws -> (CGImage, CGFloat) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let initialHeight: CGFloat = 900
        let frame = NSRect(x: 0, y: 0, width: width, height: initialHeight)
        let wv = WKWebView(frame: frame, configuration: config)
        wv.navigationDelegate = self
        if width < 600 {
            wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        }
        // Off-screen window so WebKit actually renders.
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let win = NSWindow(contentRect: NSRect(x: screen.frame.minX - width - 5000, y: screen.frame.minY, width: width, height: initialHeight),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.ignoresMouseEvents = true
        win.contentView = wv
        win.orderBack(nil)
        window = win
        webView = wv
        defer {
            win.orderOut(nil)
            window = nil
            webView = nil
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            loadContinuation = cont
            wv.load(URLRequest(url: url, timeoutInterval: 30))
            DispatchQueue.main.asyncAfter(deadline: .now() + 35) { [weak self] in
                self?.resumeLoad(.failure(NSError(domain: "Kapture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Timed out loading the page"])))
            }
        }
        try await Task.sleep(for: .milliseconds(800))

        // Scroll through the page to trigger lazy-loaded images/content.
        for _ in 0..<80 {
            let r = try? await wv.evaluateJavaScript("""
                (function(){ window.scrollBy(0, window.innerHeight * 0.9);
                  var h = Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement.scrollHeight);
                  return (window.scrollY + window.innerHeight >= h - 2) ? 1 : 0; })()
                """)
            try await Task.sleep(for: .milliseconds(160))
            if (r as? Int) == 1 || (r as? NSNumber)?.intValue == 1 { break }
        }
        _ = try? await wv.evaluateJavaScript("window.scrollTo(0,0)")
        try await Task.sleep(for: .milliseconds(300))

        let h = try await pageHeight(wv)
        let fullHeight = min(max(h, initialHeight), Self.maxHeight)
        win.setContentSize(NSSize(width: width, height: fullHeight))
        wv.frame = NSRect(x: 0, y: 0, width: width, height: fullHeight)
        try await Task.sleep(for: .milliseconds(900))
        // Height can change after resizing (e.g. 100vh sections); re-measure once.
        let h2 = min(max(try await pageHeight(wv), initialHeight), Self.maxHeight)
        if abs(h2 - fullHeight) > 2 {
            win.setContentSize(NSSize(width: width, height: h2))
            wv.frame = NSRect(x: 0, y: 0, width: width, height: h2)
            try await Task.sleep(for: .milliseconds(600))
        }

        let snap = WKSnapshotConfiguration()
        snap.rect = wv.bounds
        snap.afterScreenUpdates = true
        let image = try await wv.takeSnapshot(configuration: snap)
        guard let (cg, pps) = ImageUtils.cgImage(from: image) else {
            throw NSError(domain: "Kapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create snapshot"])
        }
        return (cg, pps)
    }

    private func pageHeight(_ wv: WKWebView) async throws -> CGFloat {
        let v = try await wv.evaluateJavaScript("""
            Math.max(document.body ? document.body.scrollHeight : 0, document.documentElement.scrollHeight,
                     document.body ? document.body.offsetHeight : 0, document.documentElement.offsetHeight)
            """)
        return CGFloat((v as? NSNumber)?.doubleValue ?? 900)
    }

    private func resumeLoad(_ result: Result<Void, Error>) {
        guard let c = loadContinuation else { return }
        loadContinuation = nil
        c.resume(with: result)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.resumeLoad(.success(())) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.resumeLoad(.failure(error)) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.resumeLoad(.failure(error)) }
    }
}
