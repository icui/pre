#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Agents build and test `build/Pre Dev.app` (its own bundle ID, process name, defaults and
# Application Support folder), so it runs beside the human's installed Pre without touching it.
# `PRE_APP_VARIANT=release` (used by scripts/install.sh) builds `build/Pre.app` instead.
if [ "${PRE_APP_VARIANT:-dev}" = release ]; then
    APP_NAME="Pre"
    BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw Info.plist)"
else
    APP_NAME="Pre Dev"
    BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw Info.plist).dev"
fi

echo "Building $APP_NAME (release configuration)..."
# Record the active SDK in the executable so macOS can select linked-SDK behavior.
MINIMUM_MACOS="$(plutil -extract LSMinimumSystemVersion raw Info.plist)"
MACOS_SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
# A separate scratch path: building with --sdk in the default .build breaks later
# `swift test` runs (the Swift Testing macro plugin is no longer passed to the compiler).
SCRATCH_DIR="$ROOT_DIR/.build/app"
swift build -c release --scratch-path "$SCRATCH_DIR" --sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -Xlinker -platform_version -Xlinker macos \
    -Xlinker "$MINIMUM_MACOS" -Xlinker "$MACOS_SDK_VERSION"

APP_DIR="$ROOT_DIR/build/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$SCRATCH_DIR/release/Pre" "$MACOS_DIR/$APP_NAME"
# The plan MCP server agents start (`pre-mcp`), signed before the app so the bundle seals it.
mkdir -p "$CONTENTS_DIR/Helpers"
cp "$SCRATCH_DIR/release/pre-mcp" "$CONTENTS_DIR/Helpers/pre-mcp"
# The execution server SSH starts on a host (`pre-server bridge`); Pre Dev uses it for localhost.
cp "$SCRATCH_DIR/release/pre-server" "$CONTENTS_DIR/Helpers/pre-server"
cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
for key in CFBundleExecutable CFBundleName CFBundleDisplayName; do
    plutil -replace "$key" -string "$APP_NAME" "$CONTENTS_DIR/Info.plist"
done
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/Pre.icns" "$RESOURCES_DIR/Pre.icns"
# The `pre` shell command (Settings › Environment › Shell Command links it onto the PATH).
cp "$ROOT_DIR/Resources/pre" "$RESOURCES_DIR/pre"
chmod +x "$RESOURCES_DIR/pre"
cp -R "$ROOT_DIR/docs/help" "$RESOURCES_DIR/Help"
cp -R "$ROOT_DIR/docs/skills" "$RESOURCES_DIR/Skills"
# KaTeX and the page that typesets chat display equations (see Vendor/KaTeX/README.md).
cp -R "$ROOT_DIR/Vendor/KaTeX" "$RESOURCES_DIR/KaTeX"
chmod +x "$MACOS_DIR/$APP_NAME"

# Sign with a stable identity so TCC folder-access grants survive rebuilds.
# Create it once with scripts/create-signing-cert.sh.
SIGN_IDENTITY="${PRE_SIGN_IDENTITY:-Pre Local Signing}"
if security find-certificate -c "$SIGN_IDENTITY" >/dev/null 2>&1; then
    echo "Signing with \"$SIGN_IDENTITY\"..."
    codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID.pre-mcp" "$CONTENTS_DIR/Helpers/pre-mcp"
    codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID.pre-server" "$CONTENTS_DIR/Helpers/pre-server"
    codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_DIR"
else
    echo "warning: signing identity \"$SIGN_IDENTITY\" not found; using ad-hoc signature." >&2
    echo "warning: folder-access permissions will be asked again after every rebuild." >&2
    echo "warning: run scripts/create-signing-cert.sh once to fix this." >&2
    codesign --force --sign - --identifier "$BUNDLE_ID.pre-mcp" "$CONTENTS_DIR/Helpers/pre-mcp"
    codesign --force --sign - --identifier "$BUNDLE_ID.pre-server" "$CONTENTS_DIR/Helpers/pre-server"
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_DIR"
fi

touch "$APP_DIR"
echo "Successfully built $APP_DIR"
