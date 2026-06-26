#!/bin/bash
# install hidpi-dummy: build .app bundle + optional login LaunchAgent. No sudo.
set -e
cd "$(dirname "$0")"

BIN=build/hidpi-dummy
APP="$HOME/Applications/HiDPIDummy.app"

echo "[1/4] build..."
./build.sh >/dev/null

echo "[2/4] bundle -> $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/HiDPIDummy"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>HiDPIDummy</string>
  <key>CFBundleIdentifier</key><string>local.hidpi-dummy</string>
  <key>CFBundleName</key><string>HiDPIDummy</string>
  <key>CFBundleDisplayName</key><string>HiDPI Dummy</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# ad-hoc sign (no dev account needed, makes Gatekeeper happy on local machine)
codesign -s - --force "$APP" >/dev/null 2>&1 || echo "  (codesign skipped)"

echo "[3/4] launchagent"
LABEL=local.hidpi-dummy
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
mkdir -p "$(dirname "$PLIST_PATH")"
cat > "$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${APP}/Contents/MacOS/HiDPIDummy</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>${HOME}/Library/Logs/hidpi-dummy.log</string>
  <key>StandardOutPath</key><string>${HOME}/Library/Logs/hidpi-dummy.log</string>
</dict>
</plist>
PLIST

echo "[4/4] load (start now)"
launchctl unload "$PLIST_PATH" 2>/dev/null || true
launchctl load "$PLIST_PATH"

echo
echo "DONE."
echo "  app:      $APP"
echo "  agent:    $PLIST_PATH"
echo "  log:      ~/Library/Logs/hidpi-dummy.log"
echo "  check:    $BIN --list"
echo "  stop:     launchctl unload $PLIST_PATH"
echo "  uninstall: rm -rf $APP $PLIST_PATH"
