#!/usr/bin/env bash
# Runs `LedsUITests --uitest` then `--selftest`: the app's real dropdown and
# Settings scenes, operated through their accessibility tree. Needs a
# logged-in GUI session. Exits 1 if any step of either run failed.
#
# Default: against FakeSystem (`--fake-system`): simulated helper and fans,
# recorded AppleScript, in-memory login items, scratch settings and a seeded
# scratch cleanup root. Nothing on the Mac changes; only windows appear.
#
# --real: against this Mac (installed helper, real fans, your login item and
# settings, which the runs restore). Quit the running Leds first. Cleanup
# still targets the scratch root, never your real caches.
#
# Usage: scripts/uitest.sh [--real] [path/to/LedsUITests]   (default: debug build)
set -euo pipefail
cd "$(dirname "$0")/.."
mode=(--fake-system)
if [[ ${1:-} == --real ]]; then mode=(); shift; fi
swift build --target LedsUITests
app=${1:-"$(swift build --show-bin-path)/LedsUITests"}
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
seed() { mkdir -p "$root/$1" && head -c 100000 /dev/zero > "$root/$1/blob"; }
seed Library/Caches/demo
seed Library/Logs/demo
seed Library/Developer/Xcode/DerivedData/demo
seed .npm/_cacache/demo
export LEDS_CLEANUP_ROOT="$root"
status=0
"$app" ${mode[@]+"${mode[@]}"} --uitest || status=1
seed Library/Caches/demo
"$app" ${mode[@]+"${mode[@]}"} --selftest || status=1
exit $status
