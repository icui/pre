#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST="${1:-${PRE_LINUX_HOST:-nuc}}"
ARCH="${PRE_LINUX_ARCH:-x86_64}"
PRODUCT="${PRE_LINUX_PRODUCT:-pre-host-probe}"

if [ "${PRE_LINUX_SKIP_BUILD:-0}" != "1" ]; then
    "$ROOT_DIR/scripts/build-linux.sh"
fi

LOCAL_BIN="$ROOT_DIR/build/linux-${ARCH}/${PRODUCT}"
if [ ! -f "$LOCAL_BIN" ]; then
    echo "error: binary not found at $LOCAL_BIN" >&2
    exit 1
fi

LOCAL_SHA="$(shasum -a 256 "$LOCAL_BIN" | awk '{print $1}')"
REMOTE_DIR="$(ssh -o BatchMode=yes "$HOST" "mktemp -d /tmp/pre-host-probe.XXXXXX")"
trap 'ssh -o BatchMode=yes "$HOST" "rm -rf \"$REMOTE_DIR\"" >/dev/null 2>&1 || true' EXIT

echo "Transferring $PRODUCT ($LOCAL_SHA) to $HOST:$REMOTE_DIR..."
scp -q -o BatchMode=yes "$LOCAL_BIN" "$HOST:$REMOTE_DIR/$PRODUCT.tmp"

ssh -o BatchMode=yes "$HOST" "set -euo pipefail
mv '$REMOTE_DIR/$PRODUCT.tmp' '$REMOTE_DIR/$PRODUCT'
chmod 0755 '$REMOTE_DIR/$PRODUCT'
REMOTE_SHA=\$(sha256sum '$REMOTE_DIR/$PRODUCT' | awk '{print \$1}')
if [ \"\$REMOTE_SHA\" != '$LOCAL_SHA' ]; then
    echo \"error: sha256 mismatch (local=$LOCAL_SHA remote=\$REMOTE_SHA)\" >&2
    exit 1
fi
echo \"Verified sha256: \$REMOTE_SHA\"
echo \"=== Host ===\"
uname -a
echo \"=== Binary linkage ===\"
ldd '$REMOTE_DIR/$PRODUCT' 2>&1 || true
echo \"=== Probe output ===\"
'$REMOTE_DIR/$PRODUCT'
"
