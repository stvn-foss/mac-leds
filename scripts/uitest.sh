#!/usr/bin/env bash
# Runs `Leds --uitest` and `Leds --selftest` against the fake system
# (LEDS_FAKE_SYSTEM=1): simulated helper and fans, recorded AppleScript,
# in-memory login items, scratch settings and a seeded scratch cleanup
# root. Nothing on the Mac changes; only the windows appear on screen.
# Usage: scripts/uitest.sh [path/to/Leds]   (default: debug build)
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-"$(swift build --show-bin-path)/Leds"}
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
