#!/usr/bin/env bash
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

INFO_PLIST="$ROOT_DIR/Resources/iPad/Info.plist"
MINIMUM_IOS="$(plutil -extract MinimumOSVersion raw "$INFO_PLIST")"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$INFO_PLIST")"
EXECUTABLE_NAME="$(plutil -extract CFBundleExecutable raw "$INFO_PLIST")"
IOS_SIM_SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
IOS_SIM_SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version)"
CONFIGURATION="${PRE_IPAD_CONFIGURATION:-debug}"
TRIPLE="arm64-apple-ios${MINIMUM_IOS}-simulator"
SCRATCH_DIR="$ROOT_DIR/.build/ipad-sim"

# Embedded Git (libgit2) for local repositories; Package.swift adds PreGit only with this set.
"$ROOT_DIR/scripts/build-libgit2.sh"
export PRE_EMBEDDED_GIT=1

echo "Building $EXECUTABLE_NAME ($CONFIGURATION, $TRIPLE, SDK $IOS_SIM_SDK_VERSION)..."
BUILD_ARGS=(
    -c "$CONFIGURATION"
    --product "$EXECUTABLE_NAME"
    --scratch-path "$SCRATCH_DIR"
    --triple "$TRIPLE"
    --sdk "$IOS_SIM_SDK_PATH"
    # Simulated entitlements, as Xcode embeds them for the simulator: a Keychain access group,
    # without which every SecItem call fails with -34018. Signing them in kills the launch.
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements
    -Xlinker "$ROOT_DIR/Resources/iPad/Simulator.entitlements"
)
if [ "${PRE_SWIFTPM_DISABLE_SANDBOX:-0}" = "1" ]; then
    BUILD_ARGS+=(--disable-sandbox)
fi

swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

APP_DIR="$ROOT_DIR/build/$EXECUTABLE_NAME.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR"
cp "$BIN_DIR/$EXECUTABLE_NAME" "$APP_DIR/$EXECUTABLE_NAME"
cp "$INFO_PLIST" "$APP_DIR/Info.plist"
ICON_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pre-ipad-icon.XXXXXX")"
trap 'rm -rf "$ICON_TMP_DIR"' EXIT
ICON_PARTIAL_PLIST="$ICON_TMP_DIR/icon-partial.plist"
xcrun actool "$ROOT_DIR/Resources/iPad/Assets.xcassets" \
    --compile "$APP_DIR" \
    --platform iphonesimulator \
    --minimum-deployment-target "$MINIMUM_IOS" \
    --target-device ipad \
    --app-icon AppIcon \
    --output-partial-info-plist "$ICON_PARTIAL_PLIST" \
    --errors >/dev/null
/usr/libexec/PlistBuddy -c "Merge \"$ICON_PARTIAL_PLIST\"" "$APP_DIR/Info.plist"
# The same help topics as the Mac app (Help › Pre Help).
cp -R "$ROOT_DIR/docs/help" "$APP_DIR/Help"
# And the same skills, such as `plan`.
cp -R "$ROOT_DIR/docs/skills" "$APP_DIR/Skills"
# The same packaged servers as the Mac app, for installing on a host over SSH. Packaging builds
# for macOS with the Command Line Tools, so it runs outside this script's Xcode selection.
env -u DEVELOPER_DIR "$ROOT_DIR/scripts/package-server.sh"
cp -R "$ROOT_DIR/build/server" "$APP_DIR/Server"
chmod +x "$APP_DIR/$EXECUTABLE_NAME"

# Simulator apps need only an ad-hoc signature (independent of device signing).
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_DIR"
touch "$APP_DIR"
echo "Successfully built $APP_DIR"
