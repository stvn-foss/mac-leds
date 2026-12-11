#!/usr/bin/env bash
# Runs `LedsUITests --uitest` and `LedsUITests --selftest` against the fake system
# (LEDS_FAKE_SYSTEM=1): simulated helper and fans, recorded AppleScript,
# in-memory login items, scratch settings and a seeded scratch cleanup
# root. Nothing on the Mac changes; only the windows appear on screen.
# LedsUITests hosts the app's scenes; it is not shipped in Mac Leds.app.
# Usage: scripts/uitest.sh [path/to/LedsUITests]   (default: debug build)
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product LedsUITests
app=${1:-"$(swift build --show-bin-path)/LedsUITests"}
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
seed() { mkdir -p "$root/$1" && head -c 100000 /dev/zero > "$root/$1/blob"; }
seed Library/Caches/demo
seed Library/Logs/demo
seed Library/Developer/Xcode/DerivedData/demo
seed .npm/_cacache/demo
export LEDS_FAKE_SYSTEM=1 LEDS_CLEANUP_ROOT="$root"
"$app" --uitest
seed Library/Caches/demo
"$app" --selftest
