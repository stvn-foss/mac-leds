#!/bin/bash
# Builds Mac Leds.app (release) into ./dist. Works with Command Line Tools only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
# Single source of the release version: bump the VERSION file, not this script.
VERSION="${VERSION:-$(tr -d "[:space:]" < "$ROOT/VERSION")}"
APP="$ROOT/dist/Mac Leds.app"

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
    <key>CFBundleName</key><string>Mac Leds</string>
    <key>CFBundleDisplayName</key><string>Mac Leds</string>
    <key>CFBundleExecutable</key><string>Leds</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 SupremeTech</string>
    <key>NSAppleEventsUsageDescription</key><string>Mac Leds asks Finder to empty the Trash when you include it in a disk cleanup.</string>
</dict>
</plist>
PLIST

# SIGN_ID unset: ad-hoc signature (local use; still required on Apple Silicon and for SMAppService).
# SIGN_ID="Developer ID Application: Name (TEAMID)": Hardened Runtime + secure timestamp.
# NOTARY_PROFILE=<notarytool keychain profile>: also notarize and staple (needs SIGN_ID).
SIGN_ID="${SIGN_ID:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
ENTITLEMENTS="$ROOT/Resources/Leds.entitlements"

if [ "$SIGN_ID" = "-" ]; then
    [ -n "$NOTARY_PROFILE" ] && { echo "NOTARY_PROFILE needs SIGN_ID (a Developer ID identity)" >&2; exit 1; }
    codesign --force --sign - -i stvn.foss.leds.helper "$APP/Contents/MacOS/LedsHelper"
    codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP"
else
    # Inside-out, no --deep: the helper keeps its own identifier.
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
        -i stvn.foss.leds.helper "$APP/Contents/MacOS/LedsHelper"
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
        --entitlements "$ENTITLEMENTS" "$APP"
fi
codesign --verify --strict --deep "$APP"

if [ -n "$NOTARY_PROFILE" ]; then
    ZIP="$ROOT/dist/Mac-Leds-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    # Re-zip so the shipped archive carries the stapled ticket (works offline).
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    spctl --assess --type exec -vv "$APP"
    echo "Notarized $ZIP"
fi
echo "Built $APP"
