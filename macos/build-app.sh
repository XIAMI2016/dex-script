#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="DexBar"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
INSTALL=0

for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
  esac
done

echo "Building $APP_NAME (release)..."
cd "$SCRIPT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [ ! -x "$BIN_PATH" ]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Packaging $APP_BUNDLE..."
ICNS_PATH="$SCRIPT_DIR/Resources/AppIcon.icns"
if [ ! -f "$ICNS_PATH" ] && [ -f "$SCRIPT_DIR/generate-icon.swift" ]; then
  echo "Generating AppIcon.icns..."
  swift "$SCRIPT_DIR/generate-icon.swift"
fi

PROXY_BIN="$SCRIPT_DIR/Resources/dexbar-proxy-arm64"
if [ -f "$SCRIPT_DIR/proxy/build-proxy.sh" ] && command -v go >/dev/null 2>&1; then
  if [ ! -f "$PROXY_BIN" ] || [ "$SCRIPT_DIR/proxy/main.go" -nt "$PROXY_BIN" ]; then
    echo "Building dexbar-proxy-arm64..."
    "$SCRIPT_DIR/proxy/build-proxy.sh"
  fi
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
if [ -f "$ICNS_PATH" ]; then
  cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [ -f "$PROXY_BIN" ]; then
  cp "$PROXY_BIN" "$APP_BUNDLE/Contents/Resources/dexbar-proxy-arm64"
  chmod +x "$APP_BUNDLE/Contents/Resources/dexbar-proxy-arm64"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>DexBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.dexscript.dexbar</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DexBar</string>
    <key>CFBundleDisplayName</key>
    <string>DexBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "✓ Built $APP_BUNDLE"

if [ "$INSTALL" = 1 ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  cp -R "$APP_BUNDLE" "$HOME/Applications/$APP_NAME.app"
  rm -rf "$APP_BUNDLE"
  echo "✓ Installed to $HOME/Applications/$APP_NAME.app (removed duplicate build copy)"
fi
