#!/bin/bash
# Builds "Whisper Bridge.app" (arm64) into mac-bluetooth/build/.
# Set SIGN_IDENTITY to a stable local signing identity to retain Bluetooth permission.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Whisper Bridge.app"
IDENTITY="${SIGN_IDENTITY:--}"

swift build -c release -j 2 --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/WhisperBridgeBluetooth"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/WhisperBridgeBluetooth"
ROOT="$APP/Contents/Resources"
mkdir -p "$ROOT"/{common,mac-server}
cp ../mac-server/server.py "$ROOT/mac-server/"
cp ../common/{__init__.py,bridge_server.py,mouse_helper.swift,qrcode.js} "$ROOT/common/"
ICONSET="build/WhisperBridge.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -Z "$size" ../branding/icon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" ../branding/icon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ROOT/WhisperBridge.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.whisperbridge.bluetooth</string>
  <key>CFBundleName</key><string>Whisper Bridge</string>
  <key>CFBundleDisplayName</key><string>Whisper Bridge</string>
  <key>CFBundleIconFile</key><string>WhisperBridge.icns</string>
  <key>CFBundleExecutable</key><string>WhisperBridgeBluetooth</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.3</string>
  <key>CFBundleVersion</key><string>5</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>Receive text and keyboard shortcuts from a paired phone without Wi-Fi.</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Receive text and trackpad gestures from paired phones on your network.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Whisper Bridge uses System Events to paste text and press keys at your cursor.</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

codesign --force --entitlements WhisperBridge.entitlements --options runtime --timestamp=none -s "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "Built: $PWD/$APP"
