#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Builds PreiPad.app and installs and launches it on the iPad Simulator.
"$SCRIPT_DIR/build-ipad-sim.sh"
"$SCRIPT_DIR/launch-ipad-sim.sh" "$ROOT_DIR/build/PreiPad.app" "$@"
