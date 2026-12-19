#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP_DIR="${1:-$ROOT_DIR/build/PreiPad.app}"
# Anything after the bundle path is passed to the app (e.g. -PreiPadFixture sample).
APP_ARGS=("${@:2}")
if [ ! -d "$APP_DIR" ]; then
    echo "error: iPad simulator app bundle not found at $APP_DIR (run scripts/build-ipad-sim.sh first)" >&2
    exit 1
fi

BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_DIR/Info.plist")"
PREFERRED_DEVICE="${PRE_IPAD_SIM_DEVICE:-iPad Pro 13-inch}"

resolve_udid() {
    xcrun simctl list devices available -j | python3 -c '
import json, sys

preferred = sys.argv[1]
data = json.load(sys.stdin)
ipads = []
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for d in devices:
        if d.get("isAvailable") and "iPad" in d.get("name", ""):
            ipads.append((runtime, d))

# 1. Exact UDID or name match for PRE_IPAD_SIM_DEVICE
for _, d in ipads:
    if d["udid"] == preferred or d["name"] == preferred:
        print(d["udid"], d["name"], d["state"])
        sys.exit(0)

# 2. Already-booted iPad
for _, d in ipads:
    if d.get("state") == "Booted":
        print(d["udid"], d["name"], d["state"])
        sys.exit(0)

# 3. Prefix match for preferred device (e.g. "iPad Pro 13-inch" -> "iPad Pro 13-inch (M5)")
for _, d in ipads:
    if d["name"].startswith(preferred):
        print(d["udid"], d["name"], d["state"])
        sys.exit(0)

# 4. First available iPad
if ipads:
    d = ipads[0][1]
    print(d["udid"], d["name"], d["state"])
    sys.exit(0)

sys.exit(1)
' "$PREFERRED_DEVICE"
}

RESOLVED="$(resolve_udid)" || { echo "error: no available iPad simulator found" >&2; exit 1; }
UDID="$(awk '{print $1}' <<<"$RESOLVED")"
echo "Using iPad simulator: $RESOLVED"

xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl install "$UDID" "$APP_DIR"
LAUNCH_OUT="$(xcrun simctl launch "$UDID" "$BUNDLE_ID" ${APP_ARGS[@]+"${APP_ARGS[@]}"})"
echo "Launched: $LAUNCH_OUT"
echo "UDID=$UDID"
