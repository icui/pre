#!/usr/bin/env bash
# Runs `swift test` with the Swift Testing macro plugin passed explicitly. With the Command
# Line Tools (Swift 6.4.2), the default build system intermittently compiles test files
# without it, failing with "plugin for module 'TestingMacros' not found".
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
PLUGIN_DIR="$(dirname "$(xcrun --find swift)")/../lib/swift/host/plugins/testing"
exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGIN_DIR" "$@"
