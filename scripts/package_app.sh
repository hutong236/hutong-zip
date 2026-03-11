#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="HutongZip"
APP_BUNDLE="dist/${APP_NAME}.app"
APP_TGZ="dist/${APP_NAME}.app.tgz"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/hutong-zip-app" "$APP_BUNDLE/Contents/MacOS/HutongZip"
cp "$BIN_DIR/hutong-zip" "$APP_BUNDLE/Contents/MacOS/hutong-zip-cli"
cp "$BIN_DIR/hutong-zip-finder-action" "$APP_BUNDLE/Contents/MacOS/hutong-zip-finder-action"
cp "$ROOT_DIR/Resources/logo-1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>HutongZip</string>
  <key>CFBundleDisplayName</key><string>HutongZip</string>
  <key>CFBundleIdentifier</key><string>com.hutong.zip</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleExecutable</key><string>HutongZip</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon.png</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE"

tar -czf "$APP_TGZ" -C dist "${APP_NAME}.app"

echo "Packaged: $APP_BUNDLE"
echo "Archive : $APP_TGZ"
