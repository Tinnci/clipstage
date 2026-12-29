#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/dist/FreeClipSpatial.app"

cd "$ROOT"
swift build -c release --product FreeClipSpatial

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT/.build/release/FreeClipSpatial" "$APP_DIR/Contents/MacOS/FreeClipSpatial"
chmod +x "$APP_DIR/Contents/MacOS/FreeClipSpatial"
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
    cp "$ROOT/assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat << 'PLIST' > "$APP_DIR/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>FreeClipSpatial</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.tinnci.freeclip-spatial</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>FreeClipSpatial</string>
    <key>CFBundleDisplayName</key>
    <string>FreeClip Spatial</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAudioCaptureUsageDescription</key>
    <string>FreeClip Spatial captures system audio via CoreAudio Process Tap to render head-tracked Apple Spatial Audio for HUAWEI FreeClip.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>FreeClip Spatial communicates with HUAWEI FreeClip over Bluetooth SPP to read battery, wear state, and 32 Hz IMU head-tracking quaternions.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
echo "Built and ad-hoc signed: $APP_DIR"
