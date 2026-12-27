#!/usr/bin/env bash
# Builds libgit2 as a static xcframework (iOS device arm64 + iOS simulator arm64 + macOS arm64) for
# the embedded Git backend evaluated in plan step 11. Output: build/libgit2/libgit2.xcframework,
# which Package.swift picks up when present. No command-line tools, tests or examples are built.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="1.9.8"
SHA256="392a850a06ae1810364c0bbdf0c7c25c969a0b9191455a44c256b8c65d4fa4ff"
MIN_IOS="$(plutil -extract MinimumOSVersion raw "$ROOT_DIR/Resources/iPad/Info.plist")"
MIN_MACOS="$(plutil -extract LSMinimumSystemVersion raw "$ROOT_DIR/Info.plist")"

XCODE_DEVELOPER_DIR="${PRE_XCODE_DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK_DIR="$ROOT_DIR/.build/libgit2"
OUT_DIR="$ROOT_DIR/build/libgit2"
XCFRAMEWORK="$OUT_DIR/libgit2.xcframework"

if [ -d "$XCFRAMEWORK/ios-arm64" ] && [ -d "$XCFRAMEWORK/ios-arm64-simulator" ] && [ -d "$XCFRAMEWORK/macos-arm64" ] && [ "${1:-}" != "--force" ]; then
    echo "libgit2 $VERSION already built at $XCFRAMEWORK (pass --force to rebuild)"
    exit 0
fi

mkdir -p "$WORK_DIR" "$OUT_DIR"
TARBALL="$WORK_DIR/libgit2-$VERSION.tar.gz"
if [ ! -f "$TARBALL" ]; then
    curl -fsSL -o "$TARBALL.part" "https://github.com/libgit2/libgit2/archive/refs/tags/v$VERSION.tar.gz"
    mv "$TARBALL.part" "$TARBALL"
fi
echo "$SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null
SRC_DIR="$WORK_DIR/libgit2-$VERSION"
rm -rf "$SRC_DIR"
tar xzf "$TARBALL" -C "$WORK_DIR"

# HTTPS through the system TLS stack (SecureTransport, system trust store); SHA-1 with collision
# detection like Git; SHA-256 through CommonCrypto; system zlib and iconv; bundled llhttp, PCRE2
# and xdiff. No SSH (libssh2 needs OpenSSL or mbedTLS), NTLM or GSSAPI.
COMMON_ARGS=(
    -G Ninja
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=OFF
    -DBUILD_TESTS=OFF
    -DBUILD_CLI=OFF
    -DBUILD_EXAMPLES=OFF
    -DBUILD_FUZZERS=OFF
    -DUSE_HTTPS=SecureTransport
    -DUSE_SHA1=CollisionDetection
    -DUSE_SHA256=CommonCrypto
    -DUSE_SSH=OFF
    -DUSE_NTLMCLIENT=OFF
    -DUSE_GSSAPI=OFF
    -DUSE_BUNDLED_ZLIB=OFF
    -DUSE_ICONV=ON
    -DUSE_HTTP_PARSER=builtin
    -DREGEX_BACKEND=builtin
    -DCMAKE_OSX_ARCHITECTURES=arm64
)

build_slice() {
    local name="$1"; shift
    local build="$WORK_DIR/build-$name"
    local prefix="$WORK_DIR/install-$name"
    rm -rf "$build" "$prefix"
    cmake -S "$SRC_DIR" -B "$build" "${COMMON_ARGS[@]}" -DCMAKE_INSTALL_PREFIX="$prefix" "$@" >"$WORK_DIR/cmake-$name.log" 2>&1
    cmake --build "$build" >"$WORK_DIR/build-$name.log"
    cmake --install "$build" >/dev/null
    # Swift imports the headers as module Clibgit2 and autolinks the system libraries it needs.
    cat >"$prefix/include/module.modulemap" <<'EOF'
module Clibgit2 {
    header "git2.h"
    export *
    link "z"
    link "iconv"
    link framework "CoreFoundation"
    link framework "Security"
}
EOF
}

echo "Building libgit2 $VERSION for iOS device..."
IOS_SDK="$(DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" xcrun --sdk iphoneos --show-sdk-path)"
DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" build_slice ios-device \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$IOS_SDK" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" \
    -DCMAKE_C_FLAGS="-target arm64-apple-ios$MIN_IOS"

echo "Building libgit2 $VERSION for the iOS simulator..."
IOS_SIM_SDK="$(DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" xcrun --sdk iphonesimulator --show-sdk-path)"
DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" build_slice ios-simulator \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$IOS_SIM_SDK" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS" \
    -DCMAKE_C_FLAGS="-target arm64-apple-ios$MIN_IOS-simulator"

echo "Building libgit2 $VERSION for macOS..."
# The Mac slice builds with the Command Line Tools, like the rest of the Mac build.
env -u DEVELOPER_DIR bash -c "$(declare -f build_slice); $(declare -p COMMON_ARGS WORK_DIR SRC_DIR); build_slice macos -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN_MACOS"

rm -rf "$XCFRAMEWORK"
DEVELOPER_DIR="$XCODE_DEVELOPER_DIR" xcodebuild -create-xcframework \
    -library "$WORK_DIR/install-ios-device/lib/libgit2.a" -headers "$WORK_DIR/install-ios-device/include" \
    -library "$WORK_DIR/install-ios-simulator/lib/libgit2.a" -headers "$WORK_DIR/install-ios-simulator/include" \
    -library "$WORK_DIR/install-macos/lib/libgit2.a" -headers "$WORK_DIR/install-macos/include" \
    -output "$XCFRAMEWORK" >/dev/null
cp "$SRC_DIR/COPYING" "$OUT_DIR/COPYING"
sed -n '/Enabled features/,/Disabled features/p' "$WORK_DIR/cmake-ios-simulator.log" | sed '$d'
echo "Built $XCFRAMEWORK"
