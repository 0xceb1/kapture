# Kapture

An all-in-one screenshot tool for macOS. Kapture lives in the menu bar, takes over ⌘⇧3 / ⌘⇧4, and puts
**capture → annotate → extract text → pin → scrolling capture** into one flow. Native Swift (AppKit,
SwiftUI, ScreenCaptureKit, Vision, WebKit); no account, no cloud, OCR runs on-device.

## Features

**Capture**
- **Area** (⌘⇧4): the screen freezes, then you drag a selection. A pixel loupe shows the color and
  coordinates under the cursor. Press **Space** for window mode, **↩** for the full screen, **C** to copy the
  color, **Esc** to cancel.
- **Window**: hover to highlight, click to capture. Works even when the window is partly covered; keeps
  transparent rounded corners, with an optional shadow.
- **Full screen** (⌘⇧3), **previous area**, and **timed capture** (3 / 5 / 10 s).
- **Scrolling capture** (⌘⇧6): select an area and scroll; Kapture stitches the frames into one tall image
  and keeps sticky headers and footers once. Optional auto-scroll stops at the end of the page.
- **Web page from URL**: renders a whole page off-screen into one seamless image, at desktop, tablet or
  phone width.

**After capture**
- A **floating preview** stays in the corner (30 s by default, configurable, never while hovered) with
  Copy, Save, Save As, Annotate, Recognize Text and Pin.
- Drag the preview straight into Slack, Mail, Finder and so on.
- Like macOS, auto-save waits until the preview goes away: **copying it or dragging it out doesn't leave a
  file behind**.
- Screenshots are copied to the clipboard and saved to `~/Desktop` as PNG by default (JPG optional), named
  like `Kapture 2026-12-04 at 13.22.10.png`.

**Annotate**
- Arrow, line, rectangle, ellipse, pen, highlighter, text, numbered counters, pixelate, blur.
- A floating tool bar, and a settings bar that only shows what the current tool uses (color, size, fill).
- **Crop** with handles and aspect ratios (Free, Original, 1:1, 4:3, 16:9, portrait or landscape).
- Move, nudge, restyle or delete any annotation; unlimited undo; pinch or ⌘= / ⌘− to zoom.
- **Done** (⌘↩) copies the result and writes it back to the saved file.
- Press **?** in the editor for every shortcut.

**Text & pinning**
- **Capture Text** (⌘⇧2): on-device OCR for English and Chinese (Simplified and Traditional), copied
  automatically and shown in an editable window. QR codes and barcodes are detected too.
- **Pin to screen**: keep any capture floating above everything. Drag to move, scroll to zoom, change the
  opacity, or double-click to close.

**Also:** the last 12 captures in the menu bar, annotate the clipboard or any image file, launch at login, and
custom shortcuts for every action.

## Install

Requires macOS 15 or later and Swift 6 (Xcode or just the Command Line Tools).

```bash
git clone git@github.com:0xceb1/kapture.git && cd kapture
./scripts/make-signing-cert.sh      # optional, once: keeps permissions across rebuilds
./scripts/build-app.sh --install    # builds Kapture.app, installs it to /Applications and launches it
```

Re-run `./scripts/build-app.sh --install` to update. It quits the running copy first, so nothing pending is lost.

### First launch

1. Allow Kapture in **System Settings → Privacy & Security → Screen & System Audio Recording**, then click
   **Restart Kapture** on the Permissions tab of Kapture's settings.
2. To let Kapture take over ⌘⇧3 / ⌘⇧4, open **Settings → Shortcuts → Turn Off System Shortcuts**. The
   ⌘⇧5 recording toolbar is kept, and you can restore the system shortcuts with one click.
3. Optional: auto-scroll in Scrolling Capture needs **Accessibility** permission.

Without `make-signing-cert.sh`, the app is ad-hoc signed and macOS may ask for Screen Recording permission
again after each rebuild.

## Shortcuts

| Action | Default |
|---|---|
| Capture area (Space for window) | ⌘⇧4 |
| Capture full screen | ⌘⇧3 |
| Capture text | ⌘⇧2 |
| Scrolling capture | ⌘⇧6 |
| Capture window, Capture & pin | not set |

All of them can be changed in Settings → Shortcuts. Editor shortcuts are listed in the editor itself (**?**).

## Known limitations

- Scrolling capture can skip frames when content changes while scrolling (video, carousels, parallax), and
  doesn't support horizontal scrolling yet.
- macOS overlay scrollbars may show along the right edge of a scrolling capture.
- URL capture doesn't use your browser's login; use Scrolling Capture for pages that need you signed in.

## Roadmap

Screen recording and GIF, background beautification, automatic redaction of sensitive info, persistent
capture history, share links, and an on-screen ruler.
