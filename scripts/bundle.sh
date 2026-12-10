#!/bin/bash
# Builds Leds.app (release) into ./dist. Works with Command Line Tools only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
VERSION="${VERSION:-1.0.0}"
APP="$ROOT/dist/Leds.app"

cd "$ROOT"
swift build -c "$CONFIG" --product Leds
swift build -c "$CONFIG" --product LedsHelper
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Leds" "$APP/Contents/MacOS/Leds"
cp "$BIN/LedsHelper" "$APP/Contents/MacOS/LedsHelper"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>stvn.foss.leds</string>
    <key>CFBundleName</key><string>Leds</string>
    <key>CFBundleDisplayName</key><string>Leds</string>
    <key>CFBundleExecutable</key><string>Leds</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 STVN FOSS</string>
    <key>NSAppleEventsUsageDescription</key><string>Leds asks Finder to empty the Trash when you include it in a disk cleanup.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: required on Apple Silicon and for SMAppService login items.
codesign --force --sign - "$APP/Contents/MacOS/LedsHelper"
codesign --force --sign - "$APP"
echo "Built $APP"
