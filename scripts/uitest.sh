#!/usr/bin/env bash
# Runs `Leds --uitest safe` against a seeded scratch cleanup root.
# Safe mode skips the launch-at-login toggle, and Free up RAM when the helper
# is absent (it would show an admin prompt). With the helper installed the
# fan steps really force Boost/Max and then restore Auto.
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
LEDS_CLEANUP_ROOT="$root" "$app" --uitest safe
