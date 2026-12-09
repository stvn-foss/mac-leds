#!/usr/bin/env bash
# Runs LedsChecks with coverage instrumentation and reports LedsCore coverage.
# Command Line Tools ship no XCTest, so `swift test --enable-code-coverage` is unavailable.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
swift build --product LedsChecks -Xswiftc -profile-generate -Xswiftc -profile-coverage-mapping
bin=$(swift build --show-bin-path)
LLVM_PROFILE_FILE="$out/checks.profraw" "$bin/LedsChecks"
xcrun llvm-profdata merge -o "$out/checks.profdata" "$out/checks.profraw"
xcrun llvm-cov report "$bin/LedsChecks" -instr-profile="$out/checks.profdata" Sources/LedsCore
