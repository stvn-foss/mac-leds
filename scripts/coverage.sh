#!/usr/bin/env bash
# Runs the LedsCore tests with coverage instrumentation and reports coverage
# of LedsCore and the LedsHelper daemon the tests start as a child process.
# Usage: scripts/coverage.sh [paths…]   (default: Sources/LedsCore)
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
plugins="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing"
flags=(-Xswiftc -plugin-path -Xswiftc "$plugins" -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping)
# %p gives each process (the test runner and every helper child) its own profile.
LLVM_PROFILE_FILE="$out/%p.profraw" swift test "${flags[@]}" >/dev/null || echo "tests failed; coverage below is partial" >&2
bin=$(swift build --show-bin-path)
xcrun llvm-profdata merge -o "$out/all.profdata" "$out"/*.profraw
xcrun llvm-cov report "$bin/LedsCoreTests.xctest/Contents/MacOS/LedsCoreTests" -object "$bin/LedsHelper" \
    -instr-profile="$out/all.profdata" "${@:-Sources/LedsCore}"
