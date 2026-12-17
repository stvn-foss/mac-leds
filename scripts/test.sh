#!/usr/bin/env bash
# Runs the LedsCore tests (Tests/LedsCoreTests) with Swift Testing.
# Needs only the Command Line Tools (Swift 6+); no Xcode.
# Extra arguments go to `swift test`, e.g. scripts/test.sh --filter helperDaemon
set -euo pipefail
cd "$(dirname "$0")/.."
# SwiftPM's default build system drops the TestingMacros plugin on
# incremental builds ("plugin for module 'TestingMacros' not found"); naming
# the active toolchain's plugin folder keeps every rebuild working.
plugins="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing"
swift test -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
