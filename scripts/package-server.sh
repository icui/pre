#!/usr/bin/env bash
set -euo pipefail

# Package pre-server for every supported host platform, with manifest.json (versions, digests),
# into build/server. Both clients bundle this folder: build-app.sh as Contents/Resources/Server,
# build-ipad-sim.sh as Server. Supported pairs are only those verified on a matching host.
#
#   scripts/package-server.sh
#
# Both clients get byte-identical artifacts: the macOS binary is always built here, by product,
# in its own scratch folder (an app build of the whole package links a slightly different one).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
OUT_DIR="$ROOT_DIR/build/server"
PROTOCOL_FILE="Sources/PreCore/PreProtocol/ServerProtocol.swift"
VERSION="$(sed -n 's/.*static let serverVersion = "\(.*\)".*/\1/p' "$PROTOCOL_FILE")"
PROTOCOL="$(sed -n 's/.*public static let version = \([0-9]*\).*/\1/p' "$PROTOCOL_FILE")"
[ -n "$VERSION" ] && [ -n "$PROTOCOL" ] || { echo "error: cannot read the server version" >&2; exit 1; }

SCRATCH_DIR="$ROOT_DIR/.build/server-darwin"
MINIMUM_MACOS="$(plutil -extract LSMinimumSystemVersion raw Info.plist)"
swift build -c release --product pre-server --scratch-path "$SCRATCH_DIR" \
    --sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -Xlinker -platform_version -Xlinker macos \
    -Xlinker "$MINIMUM_MACOS" -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
DARWIN_BIN="$SCRATCH_DIR/release/pre-server"
[ "$(lipo -archs "$DARWIN_BIN")" = arm64 ] || { echo "error: $DARWIN_BIN is not arm64-only" >&2; exit 1; }

PRE_LINUX_PRODUCT=pre-server PRE_LINUX_ARCH=x86_64 "$ROOT_DIR/scripts/build-linux.sh" >/dev/null
LINUX_BIN="$ROOT_DIR/build/linux-x86_64/pre-server"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
cp "$DARWIN_BIN" "$OUT_DIR/pre-server-Darwin-arm64"
# Ad-hoc: deterministic, so an unchanged build keeps its digest and its installation on hosts.
codesign --force --sign - --identifier dev.ccui.pre.server "$OUT_DIR/pre-server-Darwin-arm64"
cp "$LINUX_BIN" "$OUT_DIR/pre-server-Linux-x86_64"
chmod 755 "$OUT_DIR"/pre-server-*

entries=()
for pair in Darwin/arm64 Linux/x86_64; do
    os="${pair%/*}"; arch="${pair#*/}"
    file="pre-server-$os-$arch"
    sha="$(shasum -a 256 "$OUT_DIR/$file" | awk '{print $1}')"
    size="$(stat -f %z "$OUT_DIR/$file")"
    entries+=("    {\"file\": \"$file\", \"platform\": {\"arch\": \"$arch\", \"os\": \"$os\"}, \"release\": \"$VERSION-${sha:0:12}\", \"sha256\": \"$sha\", \"size\": $size}")
done
{
    printf '{\n  "artifacts": [\n'
    (IFS=$'\n'; printf '%s' "${entries[*]}" | sed '$!s/$/,/')
    printf '\n  ],\n  "protocolVersion": %s,\n  "version": "%s"\n}\n' "$PROTOCOL" "$VERSION"
} > "$OUT_DIR/manifest.json"

echo "Packaged pre-server $VERSION (protocol $PROTOCOL) in $OUT_DIR:"
ls -lh "$OUT_DIR"
