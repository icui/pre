#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SWIFTLY_DEFAULT="${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/bin/swiftly"
SWIFTLY="$SWIFTLY_DEFAULT"
if [ ! -x "$SWIFTLY" ]; then
    SWIFTLY="$(command -v swiftly || true)"
fi
if [ -z "$SWIFTLY" ] || [ ! -x "$SWIFTLY" ]; then
    for candidate in /opt/homebrew/bin/swiftly /usr/local/bin/swiftly; do
        if [ -x "$candidate" ]; then
            SWIFTLY="$candidate"
            break
        fi
    done
fi
SWIFT_VERSION="${PRE_LINUX_SWIFT_VERSION:-6.4.4}"
ARCH="${PRE_LINUX_ARCH:-x86_64}"
CONFIGURATION="${PRE_LINUX_CONFIGURATION:-release}"
PRODUCT="${PRE_LINUX_PRODUCT:-pre-server}"
SDK="${ARCH}-swift-linux-musl"
SCRATCH_DIR="$ROOT_DIR/.build/linux-${ARCH}"

if [ -z "$SWIFTLY" ] || [ ! -x "$SWIFTLY" ]; then
    echo "error: swiftly not found (checked $SWIFTLY_DEFAULT, PATH, and Homebrew)" >&2
    echo "Install swiftly (e.g. brew install swiftly) and Swift $SWIFT_VERSION + Static Linux SDK (see .agents/skills/native-editor/references/toolchain-and-titlebar.md)." >&2
    exit 1
fi

echo "Building $PRODUCT ($CONFIGURATION, $SDK, Swift $SWIFT_VERSION)..."
BUILD_ARGS=(
    -c "$CONFIGURATION"
    --product "$PRODUCT"
    --scratch-path "$SCRATCH_DIR"
    --swift-sdk "$SDK"
)
# Release builds drop the symbol table (about a third of the static binary).
if [ "$CONFIGURATION" = release ]; then
    BUILD_ARGS+=(-Xlinker --strip-all)
fi
if [ "${PRE_SWIFTPM_DISABLE_SANDBOX:-0}" = "1" ]; then
    BUILD_ARGS+=(--disable-sandbox)
fi

"$SWIFTLY" run "+${SWIFT_VERSION}" swift build "${BUILD_ARGS[@]}"
BIN_DIR="$("$SWIFTLY" run "+${SWIFT_VERSION}" swift build "${BUILD_ARGS[@]}" --show-bin-path)"

OUT_DIR="$ROOT_DIR/build/linux-${ARCH}"
mkdir -p "$OUT_DIR"
cp "$BIN_DIR/$PRODUCT" "$OUT_DIR/$PRODUCT"
chmod +x "$OUT_DIR/$PRODUCT"

echo "Built $OUT_DIR/$PRODUCT"
shasum -a 256 "$OUT_DIR/$PRODUCT"
ls -lh "$OUT_DIR/$PRODUCT"
