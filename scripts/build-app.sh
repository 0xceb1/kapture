#!/bin/bash
# Builds Kapture.app into ./build. Usage: scripts/build-app.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release
APP=build/Kapture.app
VERSION=0.1.0

# If full Xcode is selected but its license hasn't been accepted yet, build with the Command Line Tools.
if [ -z "${DEVELOPER_DIR:-}" ] && ! xcrun --find swift >/dev/null 2>&1 && [ -d /Library/Developer/CommandLineTools ]; then
  echo "Xcode license not accepted — building with Command Line Tools instead."
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Kapture"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Kapture"

if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Kapture</string>
  <key>CFBundleDisplayName</key><string>Kapture</string>
  <key>CFBundleIdentifier</key><string>app.kapture.Kapture</string>
  <key>CFBundleExecutable</key><string>Kapture</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSScreenCaptureUsageDescription</key><string>Kapture needs screen recording access to take screenshots.</string>
  <key>NSAppleEventsUsageDescription</key><string>Kapture uses this to drive scrolling capture.</string>
</dict>
</plist>
PLIST

# Prefer a stable signing identity so macOS keeps the Screen Recording permission across rebuilds.
IDENTITY="${KAPTURE_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && security find-identity -p codesigning 2>/dev/null | grep -q "Kapture Local Signing"; then
  IDENTITY="Kapture Local Signing"
fi
if [ -n "$IDENTITY" ]; then
  codesign --force --deep --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --deep --sign - "$APP"
  echo "Ad-hoc signed (screen-recording permission may need re-granting after each rebuild;"
  echo "run scripts/make-signing-cert.sh once to avoid that)."
fi

echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  # Quit normally first so pending saves (e.g. a floating preview still on screen) are written.
  if pgrep -x Kapture >/dev/null; then
    osascript -e 'quit app "Kapture"' 2>/dev/null || true
    for _ in {1..20}; do pgrep -x Kapture >/dev/null || break; sleep 0.25; done
    pkill -x Kapture 2>/dev/null || true
  fi
  rm -rf /Applications/Kapture.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Kapture.app"
  open /Applications/Kapture.app
fi
