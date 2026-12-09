#!/usr/bin/env bash
# Runs LedsChecks with coverage instrumentation and reports LedsCore coverage.
# Command Line Tools ship no XCTest, so `swift test --enable-code-coverage` is unavailable.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
# LedsChecks also runs the LedsHelper binary as a child process, so build both.
swift build -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping
bin=$(swift build --show-bin-path)
# %p gives each process (checks and every helper child) its own profile.
LLVM_PROFILE_FILE="$out/%p.profraw" "$bin/LedsChecks"
xcrun llvm-profdata merge -o "$out/all.profdata" "$out"/*.profraw
xcrun llvm-cov report "$bin/LedsChecks" -object "$bin/LedsHelper" -instr-profile="$out/all.profdata" "${@:-Sources/LedsCore}"
