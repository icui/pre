#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

OUT="${1:-$ROOT_DIR/build/screenshots/ipad-sim.png}"
UDID="${2:-booted}"
mkdir -p "$(dirname "$OUT")"

xcrun simctl io "$UDID" screenshot "$OUT"
echo "$OUT"
