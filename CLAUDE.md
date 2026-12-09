# Kapture — notes for agents

macOS 15+ menu-bar screenshot app. Swift 6 toolchain, Swift 5 language mode, SwiftPM only (no Xcode project).
User-facing docs live in README.md; keep them in sync when behavior changes.

## Build, run, install

```bash
swift build                              # debug build → .build/debug/Kapture
./scripts/build-app.sh                   # release .app → build/Kapture.app
./scripts/build-app.sh --install         # + quit running copy gracefully, replace /Applications/Kapture.app, launch
swift scripts/make-icon.swift            # redraw Resources/AppIcon.icns (vector, edit the script to change it)
```

- **Must stay buildable with the Command Line Tools alone** (build-app.sh falls back to CLT if the Xcode
  license isn't accepted). Under CLT, SwiftUI macros don't exist: no `@State`, `@Observable`, `#Preview`.
  Use `Box<T>: ObservableObject` + `@StateObject` (Util/Box.swift). `@Namespace` is fine. Check with:
  `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build --scratch-path /tmp/kapture-clt`
- Don't `pkill` the app to reinstall: it skips `applicationWillTerminate`, which writes deferred saves.

## Self-tests (no test target; flags on the binary)

```bash
.build/debug/Kapture --selftest-stitch              # synthetic scrolling frames, checks the stitch is pixel-exact
.build/debug/Kapture --selftest-ocr                 # Chinese + English OCR
.build/debug/Kapture --selftest-render out.png      # every annotation type
.build/debug/Kapture --selftest-web URL out.png     # full-page web capture
.build/debug/Kapture --selftest-overlay-render DIR  # selection overlay + crosshair styles, off-screen
.build/debug/Kapture --selftest-capture DIR         # real ScreenCaptureKit capture (needs Screen Recording)
.build/debug/Kapture --selftest-ui                  # opens a preview, an editor and a pin; prints window numbers
```

**Checking UI changes:** run `--selftest-ui` in the background, take the editor's window number from its
output, `screencapture -o -l <id> out.png`, then kill it. To exercise interactions, temporarily add code in
`EditorWindowController.present()` that sets state or sends synthetic `NSEvent.mouseEvent`s to the canvas,
and log with `FileHandle.standardError` (stdout is buffered and lost on kill). Remove it afterwards.
The self-test window is never key, so active-window styling and real hover/clicks can't be verified this way.

## Layout

```
Sources/Kapture/
  App/      main, AppDelegate (main menu = editor key equivalents), status bar, Carbon hotkeys, Prefs, permissions, SelfTest
  Capture/  ScreenCaptureKit wrapper, frozen-screen selection overlay, CaptureCoordinator (capture → deliver), CaptureItem
  UI/       floating preview (ThumbnailManager), pin windows, toast, OCR result window, settings
  Editor/   Annotation model + renderer, EditorCanvas (NSView: drawing, mouse, crop), EditorWindow (controller + SwiftUI chrome)
  Scroll/   row-hash Stitcher, scrolling-capture session
  Web/      off-screen WebKit full-page capture
  Util/     image encoding / clipboard, OCR (Vision), Box
```

## Behavior worth knowing

- **Deferred auto-save** (`CaptureCoordinator.deliver`, `ThumbnailEntry.pendingSave`): with the preview on,
  the file is written when the preview goes away (timeout, eviction, Save, Pin, OCR, quit). Copy, an accepted
  drag-out, Save As and Annotate skip it; the editor's Done saves if auto-save is on. Mirrors macOS.
- **Editor coordinates:** annotation geometry and `cropRect` are in image pixels, top-left origin. The
  canvas is flipped and sized in points (`pixels / pps`); `hair = pps / magnification` is image pixels per
  screen point, for zoom-independent line widths. CG shadow blur is in device space (don't scale by `hair`).
- **Editor chrome:** the window uses `.fullSizeContentView` with a unified `NSToolbar` (undo/redo, Share menu,
  Done). The bottom bars are SwiftUI overlays; `scrollView.contentInsets` reserve space for them and
  `CenteringClipView` centers the image in the uncovered area. Liquid Glass (`glassEffect`) is behind
  `if #available(macOS 26, *)` with a material fallback.
- **Keyboard shortcuts** belong in the main menu (AppDelegate) and route through the responder chain to
  `EditorCanvas`. Don't put key equivalents in the toolbar Share menu: they would take ⌘C from text fields.
- **Temp files** (`CaptureItem.tempDirectory`): drag and share files; the folder is cleared at launch and quit.

## Conventions

- English for code, comments and commits. Keep it simple; match the surrounding style.
- Verify AppKit / SwiftUI API names against the SDK before relying on them, e.g.
  `rg <name> $(xcrun --show-sdk-path)/System/Library/Frameworks/AppKit.framework/Headers`.
