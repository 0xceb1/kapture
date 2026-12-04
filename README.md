# Kapture — an all-in-one screenshot tool for macOS

A native Swift menu-bar app (AppKit + ScreenCaptureKit + Vision + WebKit) that replaces macOS's built-in
⌘⇧3 / ⌘⇧4 and puts **capture → annotate → extract text → pin → scrolling capture** into a single flow.

## 1. Market research

| Tool | Price | Strengths | Weaknesses |
|---|---|---|---|
| **CleanShot X** | $29 one-time / Setapp | Most complete: floating bottom-right preview, annotation, OCR, scrolling capture, pinning, recording/GIF, cloud links, capture history | Paid; scrolling capture occasionally misaligns |
| **Shottr** | Free / $8–12 | Fast and light; magnifier + color picker, pixel ruler, OCR, scrolling capture, pinning | No screen recording; plain UI |
| **Snipaste / PixPin** | Free (paid Pro) | Pioneered "pin to screen" (F3); auto window/element detection; PixPin adds scrolling capture + OCR | Mac versions lag behind Windows |
| **iShot / Xnip / Longshot** | Free + IAP | Popular in China; scrolling capture (iShot can auto-scroll), pinning, annotation, OCR | Free tiers add watermarks or limits |
| **Snagit** | Subscription | Documentation workflows, templates, video | Heavy and expensive |
| **Xnapper** | Paid | One-click background beautification, auto-redaction | No OCR, no scrolling capture |
| **macOS built-in** | Free | ⌘⇧3/4/5, bottom-right thumbnail, Markup | Thumbnail only stays ~5 s; no scrolling capture; no pinning; basic annotation |

**What an all-in-one screenshot tool needs:**

1. Capture modes: area (with magnifier / color / size), window (shadow, transparent corners), full screen, previous area, timed capture
2. After capture: a floating preview that stays long enough (configurable, never disappears while hovered), drag-and-drop into other apps, one-click copy / save / annotate / pin / OCR
3. Annotation: arrow, line, rectangle, ellipse, pen, highlighter, text, numbered counters, pixelate, blur, crop; undo/redo; color and size
4. Text extraction: OCR (mixed Chinese/English), QR code detection
5. Pinning: keep a capture floating above everything; zoom, opacity, move
6. Long screenshots: scrolling capture of any app (manual or auto-scroll) plus full web pages
7. System integration: customizable global shortcuts, taking over ⌘⇧3/⌘⇧4, launch at login, capture history

(Screen recording / GIF, cloud sharing and background beautification are on the roadmap.)

## 2. Features

| Feature | Details |
|---|---|
| **Capture Area** ⌘⇧4 | Freezes the screen first, then you drag a selection. 11×11-pixel loupe with a color/coordinate card, size badge while dragging, hint bar with key caps. **Space** switches to window mode, **↩** captures the full screen, **C** copies the color under the cursor, Esc / right-click cancels |
| **Capture Window** | Hover to highlight a window, click to capture. Captured on its own through ScreenCaptureKit (works even when partly covered; transparent rounded corners), optional shadow |
| **Capture Full Screen** ⌘⇧3 | Captures the display under the mouse |
| **Capture Previous Area**, **Timed Capture** (3/5/10 s) | From the menu bar |
| **Floating preview** | Stays **30 s** by default (10 s – 5 min, or until dismissed), never disappears while hovered, stacks multiple captures. Hover shows Copy / Save (Show) / Annotate / Save As / OCR / Pin / Close; click to open the editor; **drag it straight into** Slack, Mail, Finder, etc. |
| **Editor** | Arrow, line, rectangle, ellipse (optional fill), pen, highlighter, text, counters ①②③, pixelate, blur, crop. 8 colors + color picker, S/M/L sizes, Shift constrains to 45° / square. Select to move, nudge with arrow keys, recolor, Delete to remove. Unlimited undo/redo, pinch to zoom. Done (⌘↩) = copy + write back to the file |
| **Capture Text (OCR)** ⌘⇧2 | Vision text recognition (Simplified/Traditional Chinese + English, laid out line by line). Copied automatically and shown in an editable window; QR codes / barcodes are detected too |
| **Pin to screen** | Capture & Pin (assignable shortcut), or pin from the preview / editor / clipboard. Drag to move, scroll or pinch to zoom, double-click / Esc to close, right-click for Copy / Save / Annotate / OCR / Opacity |
| **Scrolling Capture** ⌘⇧6 | Select an area (or Space to pick a window) and scroll inside it. Kapture grabs a frame every ~0.1 s and stitches by matching row hashes; sticky headers / footers are detected and kept once. Optional **Auto-scroll** (needs Accessibility) stops at the end of the page. Enter to finish, Esc to cancel |
| **Capture Web Page from URL** | Renders the entire page off-screen in WebKit (scrolls through it first to trigger lazy loading) and outputs one seamless tall image. Desktop / Wide / Tablet / Phone widths |
| **Output** | Copies to the clipboard and saves to **`~/Desktop`** by default (PNG/JPG with Retina DPI), named like `Kapture 2026-12-04 at 13.22.10.png` |
| **Other** | Last 12 captures in the menu bar, open an image to annotate, annotate the clipboard image, launch at login, shortcut recorder, one-click turn-off/restore of the system screenshot shortcuts, crosshair style (Hairline / Short cross / Accent color / None) |

## 3. Build & install

Requires macOS 15+ and Swift 6. Full Xcode or just the Command Line Tools both work: if Xcode is selected but
its license hasn't been accepted, `build-app.sh` falls back to the Command Line Tools automatically.

```bash
cd ~/Projects/kapture
./scripts/make-signing-cert.sh      # optional, once: local signing identity so permissions survive rebuilds
./scripts/build-app.sh --install    # build → package build/Kapture.app → install to /Applications and launch
```

First launch:

1. Grant **System Settings → Privacy & Security → Screen & System Audio Recording → Kapture**, then click
   **Restart Kapture** on the Permissions tab in Settings.
2. Settings → **Shortcuts** → **Turn Off System Shortcuts** so Kapture can take over ⌘⇧3 / ⌘⇧4 (the ⌘⇧5
   recording toolbar is kept). You can restore them with one click at any time.
3. (Optional) **Auto-scroll** in Scrolling Capture needs **Accessibility** permission.

### Default shortcuts

| Action | Shortcut |
|---|---|
| Capture area (Space: window) | ⌘⇧4 |
| Capture full screen | ⌘⇧3 |
| Capture text (OCR) | ⌘⇧2 |
| Scrolling capture | ⌘⇧6 |
| Capture window / Capture & pin | Not set (record one in Settings) |

In the editor: V select, A arrow, L line, R rectangle, O ellipse, P pen, H highlighter, T text, N counter,
X pixelate, B blur, C crop; ⌘Z / ⇧⌘Z undo/redo, ⌘C copy, ⌘S save, ⇧⌘S save as, ⌘↩ done.

## 4. Self-tests

```bash
swift build
.build/debug/Kapture --selftest-stitch            # synthetic scrolling frames (sticky header/footer); checks the stitch is pixel-exact
.build/debug/Kapture --selftest-ocr               # Chinese + English OCR
.build/debug/Kapture --selftest-render out.png    # renders every annotation type
.build/debug/Kapture --selftest-web URL out.png   # full-page web capture
.build/debug/Kapture --selftest-overlay-render DIR  # renders the selection overlay + crosshair styles off-screen (no real screen content)
.build/debug/Kapture --selftest-capture DIR       # real ScreenCaptureKit screen/window capture (needs Screen Recording permission)
.build/debug/Kapture --selftest-ui                # opens a preview, an editor and a pin window
```

## 5. Code layout

```
Sources/Kapture/
  App/       main, AppDelegate, menu bar, global hotkeys (Carbon), preferences, permissions & system-shortcut takeover, self-tests
  Capture/   ScreenCaptureKit wrapper, frozen-screen selection overlay (loupe / window detection), capture flow, CaptureItem
  UI/        floating preview, pin windows, toast, OCR result window, settings
  Editor/    annotation model & renderer, canvas (NSView), editor window (SwiftUI toolbar)
  Scroll/    row-hash Stitcher, scrolling-capture session (HUD / auto-scroll)
  Web/       off-screen WebKit full-page capture
  Util/      image encoding / clipboard, OCR (Vision), Box (observable value holder)
```

SwiftUI views use a small `Box<T>: ObservableObject` with `@StateObject` instead of `@State`, because `@State`
is a compiler macro whose plugin ships only with full Xcode; this keeps the project buildable with the
Command Line Tools alone.

## 6. Known limitations & roadmap

- Scrolling capture can skip frames on content that changes while scrolling (video, carousels, parallax);
  horizontal scrolling isn't supported yet.
- macOS overlay scrollbars may appear along the right edge of a scrolling capture (that strip is ignored for
  matching, but its pixels are kept).
- URL capture uses its own WebKit session without your browser's login state — use Scrolling Capture for
  pages that require signing in.
- Roadmap: screen recording / GIF, background beautification (Xnapper-style), automatic redaction of sensitive
  info, persistent capture history, iCloud/S3 share links, on-screen ruler.
