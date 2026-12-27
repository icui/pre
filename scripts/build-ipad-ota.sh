#!/usr/bin/env bash
# Builds, Ad Hoc signs, and packages PreiPad into an OTA-installable .ipa (plus manifest.plist and
# index.html) for physical iPads over Tailscale Serve or any HTTPS host.
#
# Usage:
#   scripts/build-ipad-ota.sh
#
# Environment overrides:
#   PRE_IPAD_PROFILE          Path to Ad Hoc .mobileprovision
#                             (default: ~/.config/pre/PreiPad-AdHoc.mobileprovision)
#   PRE_IPAD_SIGN_IDENTITY    Codesigning identity name or SHA-1
#                             (default: first valid "Apple Distribution:" identity in Keychain)
#   PRE_IPAD_BUNDLE_ID        Override bundle ID (default: derived from the provisioning profile)
#   PRE_IPAD_CONFIGURATION    SwiftPM build configuration: release or debug (default: release)
#   PRE_IPAD_OTA_DIR          Output folder for PreiPad.ipa, manifest.plist, index.html
#                             (default: ~/pre-ota)
#   PRE_IPAD_OTA_HOST         HTTPS host serving PRE_IPAD_OTA_DIR
#                             (default: auto-detected from `tailscale serve status`)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Process-scoped Xcode developer directory: keeps the system toolchain selection
# and standalone Command Line Tools Mac builds untouched.
export DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [ ! -d "$DEVELOPER_DIR" ]; then
    echo "error: Xcode developer directory not found at $DEVELOPER_DIR" >&2
    exit 1
fi

PROFILE_PATH="${PRE_IPAD_PROFILE:-$HOME/.config/pre/PreiPad-AdHoc.mobileprovision}"
if [ ! -f "$PROFILE_PATH" ]; then
    echo "error: provisioning profile not found at $PROFILE_PATH" >&2
    echo "Download your Ad Hoc .mobileprovision from the Apple Developer Portal and save it there," >&2
    echo "or set PRE_IPAD_PROFILE=/path/to/profile.mobileprovision." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pre-ipad-ota.XXXXXX")"
SIGN_JOB="gui/$(id -u)/dev.ccui.pre.ipad-sign.$$"
SIGN_JOB_LOADED=0
cleanup() {
    if [ "$SIGN_JOB_LOADED" = 1 ]; then launchctl bootout "$SIGN_JOB" 2>/dev/null || true; fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# Over SSH (including Pre's remote tasks) the login keychain is locked and codesign fails with
# errSecInternalComponent, so signing runs in this account's desktop session instead.
SIGN_IN_GUI=0
if [ "$(launchctl managername)" != "Aqua" ]; then
    SIGN_IN_GUI=1
    if ! launchctl print "gui/$(id -u)" >/dev/null 2>&1; then
        echo "error: signing needs the login keychain; log in to this Mac's desktop as $(id -un) first." >&2
        exit 1
    fi
fi

run_codesign() {
    if [ "$SIGN_IN_GUI" = 0 ]; then
        codesign "$@"
        return
    fi
    local job="$TMP_DIR/sign.plist" log="$TMP_DIR/sign.log" status="$TMP_DIR/sign.status"
    {
        printf '/usr/bin/codesign'
        printf ' %q' "$@"
        printf '\necho $? > %q\n' "$status"
    } > "$TMP_DIR/sign.sh"
    plutil -create xml1 "$job"
    plutil -insert Label -string "${SIGN_JOB##*/}" "$job"
    plutil -insert ProgramArguments -json '["/bin/bash"]' "$job"
    plutil -insert ProgramArguments.1 -string "$TMP_DIR/sign.sh" "$job"
    plutil -insert RunAtLoad -bool true "$job"
    plutil -insert StandardOutPath -string "$log" "$job"
    plutil -insert StandardErrorPath -string "$log" "$job"
    launchctl bootstrap "${SIGN_JOB%/*}" "$job"
    SIGN_JOB_LOADED=1
    local deadline=$((SECONDS + 120))
    while [ ! -s "$status" ]; do
        if [ "$SECONDS" -ge "$deadline" ]; then
            cat "$log" >&2 2>/dev/null || true
            echo "error: signing timed out; check this Mac's screen for a keychain prompt." >&2
            return 1
        fi
        sleep 0.2
    done
    cat "$log" >&2
    return "$(cat "$status")"
}

PROFILE_PLIST="$TMP_DIR/profile.plist"
ENTITLEMENTS_PLIST="$TMP_DIR/entitlements.plist"
security cms -D -i "$PROFILE_PATH" > "$PROFILE_PLIST" 2>/dev/null
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$PROFILE_PLIST" > "$ENTITLEMENTS_PLIST"

APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' "$PROFILE_PLIST")"
PROFILE_BUNDLE_ID="${APP_ID#*.}"
BUNDLE_ID="${PRE_IPAD_BUNDLE_ID:-$PROFILE_BUNDLE_ID}"

SIGN_IDENTITY="${PRE_IPAD_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    DIST_IDENTITIES="$(security find-identity -v -p codesigning | grep 'Apple Distribution:' || true)"
    DIST_COUNT="$(printf '%s\n' "$DIST_IDENTITIES" | grep -c 'Apple Distribution:' || true)"
    if [ "$DIST_COUNT" -eq 0 ]; then
        echo "error: no valid 'Apple Distribution' signing identity found in Keychain." >&2
        echo "Check 'security find-identity -v -p codesigning' or set PRE_IPAD_SIGN_IDENTITY." >&2
        exit 1
    elif [ "$DIST_COUNT" -gt 1 ]; then
        echo "error: multiple 'Apple Distribution' signing identities found in Keychain:" >&2
        printf '%s\n' "$DIST_IDENTITIES" >&2
        echo "Revoke the redundant one or set PRE_IPAD_SIGN_IDENTITY to the SHA-1 hash you want." >&2
        exit 1
    fi
    SIGN_IDENTITY="$(printf '%s\n' "$DIST_IDENTITIES" | awk '{print $2}')"
    SIGN_LABEL="$(printf '%s\n' "$DIST_IDENTITIES" | sed -n 's/.*"\(.*\)".*/\1/p')"
else
    SIGN_LABEL="$SIGN_IDENTITY"
fi

INFO_PLIST="$ROOT_DIR/Resources/iPad/Info.plist"
MINIMUM_IOS="$(plutil -extract MinimumOSVersion raw "$INFO_PLIST")"
EXECUTABLE_NAME="$(plutil -extract CFBundleExecutable raw "$INFO_PLIST")"
SHORT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
IOS_SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
CONFIGURATION="${PRE_IPAD_CONFIGURATION:-release}"
TRIPLE="arm64-apple-ios${MINIMUM_IOS}"
SCRATCH_DIR="$ROOT_DIR/.build/ipad-device"

# Embedded Git (libgit2) for local repositories; Package.swift adds PreGit only with this set.
"$ROOT_DIR/scripts/build-libgit2.sh"
export PRE_EMBEDDED_GIT=1

echo "Building $EXECUTABLE_NAME ($CONFIGURATION, $TRIPLE, SDK $IOS_SDK_VERSION)..."
BUILD_ARGS=(
    -c "$CONFIGURATION"
    --product "$EXECUTABLE_NAME"
    --scratch-path "$SCRATCH_DIR"
    --triple "$TRIPLE"
    --sdk "$IOS_SDK_PATH"
)
if [ "${PRE_SWIFTPM_DISABLE_SANDBOX:-0}" = "1" ]; then
    BUILD_ARGS+=(--disable-sandbox)
fi

swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

OUT_BASE="$ROOT_DIR/build/ipad-device"
APP_DIR="$OUT_BASE/$EXECUTABLE_NAME.app"
rm -rf "$OUT_BASE"
mkdir -p "$APP_DIR"

cp "$BIN_DIR/$EXECUTABLE_NAME" "$APP_DIR/$EXECUTABLE_NAME"
cp "$INFO_PLIST" "$APP_DIR/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP_DIR/Info.plist"
plutil -replace CFBundleSupportedPlatforms -json '["iPhoneOS"]' "$APP_DIR/Info.plist"
ICON_PARTIAL_PLIST="$TMP_DIR/icon-partial.plist"
xcrun actool "$ROOT_DIR/Resources/iPad/Assets.xcassets" \
    --compile "$APP_DIR" \
    --platform iphoneos \
    --minimum-deployment-target "$MINIMUM_IOS" \
    --target-device ipad \
    --app-icon AppIcon \
    --output-partial-info-plist "$ICON_PARTIAL_PLIST" \
    --errors >/dev/null
/usr/libexec/PlistBuddy -c "Merge \"$ICON_PARTIAL_PLIST\"" "$APP_DIR/Info.plist"

# The same help topics and packaged servers as the Mac and simulator apps.
cp -R "$ROOT_DIR/docs/help" "$APP_DIR/Help"
# And the same skills, such as `plan`.
cp -R "$ROOT_DIR/docs/skills" "$APP_DIR/Skills"
env -u DEVELOPER_DIR "$ROOT_DIR/scripts/package-server.sh"
cp -R "$ROOT_DIR/build/server" "$APP_DIR/Server"

cp "$PROFILE_PATH" "$APP_DIR/embedded.mobileprovision"
chmod +x "$APP_DIR/$EXECUTABLE_NAME"

echo "Signing $APP_DIR ($BUNDLE_ID) with $SIGN_LABEL..."
SIGN_APP="$APP_DIR"
if [ "$SIGN_IN_GUI" = 1 ]; then
    # The desktop job has no privacy access to folders such as ~/Documents, so sign a copy in the
    # temporary folder and let this process, which has access, move it back.
    SIGN_APP="$TMP_DIR/$EXECUTABLE_NAME.app"
    cp -R "$APP_DIR" "$SIGN_APP"
fi
run_codesign --force \
    --sign "$SIGN_IDENTITY" \
    --entitlements "$ENTITLEMENTS_PLIST" \
    --identifier "$BUNDLE_ID" \
    "$SIGN_APP"
if [ "$SIGN_IN_GUI" = 1 ]; then
    rm -rf "$APP_DIR"
    mv "$SIGN_APP" "$APP_DIR"
fi
codesign --verify --strict "$APP_DIR"

OTA_DIR="${PRE_IPAD_OTA_DIR:-$HOME/pre-ota}"
mkdir -p "$OTA_DIR"

IPA_STAGE="$OUT_BASE/ipa"
mkdir -p "$IPA_STAGE/Payload"
cp -R "$APP_DIR" "$IPA_STAGE/Payload/"
rm -f "$OTA_DIR/$EXECUTABLE_NAME.ipa"
(cd "$IPA_STAGE" && zip -qr "$OTA_DIR/$EXECUTABLE_NAME.ipa" Payload)

OTA_HOST="${PRE_IPAD_OTA_HOST:-}"
if [ -z "$OTA_HOST" ]; then
    TS_BIN="$(command -v tailscale || true)"
    if [ -z "$TS_BIN" ] && [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then
        TS_BIN=/Applications/Tailscale.app/Contents/MacOS/Tailscale
    fi
    if [ -n "$TS_BIN" ]; then
        OTA_HOST="$("$TS_BIN" serve status 2>/dev/null | sed -n 's|^https://\([^/[:space:]]*\).*|\1|p' | head -n 1 || true)"
    fi
fi

if [ -n "$OTA_HOST" ]; then
    BUILT_AT="$(date '+%Y-%m-%d %H:%M %Z')"
    cat > "$OTA_DIR/manifest.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>items</key>
    <array>
        <dict>
            <key>assets</key>
            <array>
                <dict>
                    <key>kind</key>
                    <string>software-package</string>
                    <key>url</key>
                    <string>https://${OTA_HOST}/${EXECUTABLE_NAME}.ipa</string>
                </dict>
            </array>
            <key>metadata</key>
            <dict>
                <key>bundle-identifier</key>
                <string>${BUNDLE_ID}</string>
                <key>bundle-version</key>
                <string>${SHORT_VERSION}</string>
                <key>kind</key>
                <string>software</string>
                <key>title</key>
                <string>Pre</string>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF
    cat > "$OTA_DIR/index.html" <<EOF
<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Install Pre</title>
<body style="font-family:-apple-system,sans-serif;display:grid;place-items:center;min-height:100vh;margin:0;text-align:center">
  <div>
    <a href="itms-services://?action=download-manifest&amp;url=https://${OTA_HOST}/manifest.plist"
       style="display:inline-block;font-size:22px;font-weight:600;padding:16px 28px;background:#007aff;color:#fff;border-radius:12px;text-decoration:none">
      Install Pre
    </a>
    <p style="color:#666;font-size:14px;margin-top:16px">${BUNDLE_ID} &middot; ${SHORT_VERSION} (${CONFIGURATION})<br>Built ${BUILT_AT}</p>
  </div>
</body>
EOF
    echo "Published OTA bundle to $OTA_DIR"
    echo "Open in Safari on iPad: https://${OTA_HOST}/"
else
    echo "Built $OTA_DIR/$EXECUTABLE_NAME.ipa"
    echo "note: could not detect Tailscale Serve host; set PRE_IPAD_OTA_HOST=<host> to generate manifest.plist and index.html." >&2
fi
