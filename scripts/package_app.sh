#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="HutongZip"
VERSION="$(cat VERSION)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid VERSION" >&2; exit 1; }
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-140}"
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || exit 1
DESTINATION="dist/$VERSION"
mkdir -p "$DESTINATION"
APP_BUNDLE="$DESTINATION/${APP_NAME}.app"
APP_TGZ="$DESTINATION/${APP_NAME}.app.tgz"
EMBEDDED_ENGINE_PATH="$APP_BUNDLE/Contents/MacOS/7zz"

resolve_archive_engine() {
  local candidates=(
    "${HUTONG_ZIP_PACKAGE_ENGINE:-}"
    "$ROOT_DIR/vendor/7zz"
    "$ROOT_DIR/vendor/7z"
    "$(command -v 7zz 2>/dev/null || true)"
    "$(command -v 7z 2>/dev/null || true)"
    "/opt/homebrew/bin/7zz"
    "/opt/homebrew/bin/7z"
    "/usr/local/bin/7zz"
    "/usr/local/bin/7z"
  )

  local candidate
  for candidate in "${candidates[@]}"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

resolve_engine_payload() {
  local engine_path="$1"
  if [[ ! -f "$engine_path" ]]; then
    return 1
  fi

  if file -L "$engine_path" | grep -q "shell script"; then
    local target
    target="$(sed -n 's/^"\(\/.*\)" "\$@"/\1/p' "$engine_path" | head -n1)"
    if [[ -n "$target" && -x "$target" ]]; then
      printf '%s\n' "$target"
      return 0
    fi
  fi

  if [[ -x "$engine_path" ]]; then
    printf '%s\n' "$engine_path"
    return 0
  fi

  return 1
}

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/hutong-zip-app" "$APP_BUNDLE/Contents/MacOS/HutongZip"
cp "$BIN_DIR/hutong-zip" "$APP_BUNDLE/Contents/MacOS/hutong-zip-cli"
cp "$BIN_DIR/hutong-zip-finder-action" "$APP_BUNDLE/Contents/MacOS/hutong-zip-finder-action"
cp "$ROOT_DIR/Resources/logo-1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"

if ENGINE_CANDIDATE="$(resolve_archive_engine)" && ENGINE_SOURCE="$(resolve_engine_payload "$ENGINE_CANDIDATE")"; then
  cp "$ENGINE_SOURCE" "$EMBEDDED_ENGINE_PATH"
  chmod 755 "$EMBEDDED_ENGINE_PATH"
  file "$EMBEDDED_ENGINE_PATH"
  if ! file "$EMBEDDED_ENGINE_PATH" | grep -q 'Mach-O'; then
    echo "Set HUTONG_ZIP_PACKAGE_ENGINE to the standalone Mach-O engine." >&2
    exit 1
  fi
  ENGINE_DIR="$(dirname "$ENGINE_SOURCE")"
  if [[ -f "$ENGINE_DIR/7z.so" ]]; then
    cp "$ENGINE_DIR/7z.so" "$APP_BUNDLE/Contents/MacOS/7z.so"
    chmod 755 "$APP_BUNDLE/Contents/MacOS/7z.so"
  fi
else
  echo "Missing 7zz/7z engine" >&2
  exit 1
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>HutongZip</string>
  <key>CFBundleDisplayName</key><string>HutongZip</string>
  <key>CFBundleIdentifier</key><string>com.hutong.zip</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>HutongZip</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon.png</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
"$EMBEDDED_ENGINE_PATH" i >/dev/null

tar -czf "$APP_TGZ" -C "$DESTINATION" "${APP_NAME}.app"

echo "Packaged: $APP_BUNDLE"
echo "Archive : $APP_TGZ"
if [[ -x "$EMBEDDED_ENGINE_PATH" ]]; then
  echo "Embedded archive engine: $EMBEDDED_ENGINE_PATH"
fi
