#!/usr/bin/env bash
# Creates a self-signed code-signing identity in the login keychain so local
# builds keep a stable code signature. A stable signature lets macOS remember
# "Always Allow" for TCC permissions (folder access)
# across rebuilds instead of prompting after every compile.
set -euo pipefail

IDENTITY_NAME="${PRE_SIGN_IDENTITY:-Pre Local Signing}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
VALID_DAYS="${PRE_SIGN_DAYS:-3650}"

if security find-certificate -c "$IDENTITY_NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Signing certificate \"$IDENTITY_NAME\" already exists in the login keychain."
    exit 0
fi

# Prefer the system LibreSSL: its PKCS#12 output is importable by `security`
# without extra flags. Fall back to OpenSSL 3 with -legacy.
OPENSSL=/usr/bin/openssl
P12_FLAGS=()
if ! "$OPENSSL" version 2>/dev/null | grep -q LibreSSL; then
    OPENSSL="$(command -v openssl)"
    P12_FLAGS=(-legacy)
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

cat >"$WORK_DIR/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY_NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -sha256 \
    -days "$VALID_DAYS" \
    -keyout "$WORK_DIR/key.pem" -out "$WORK_DIR/cert.pem" \
    -config "$WORK_DIR/cert.cnf" >/dev/null 2>&1

P12_PASS="pre-$(uuidgen)"
"$OPENSSL" pkcs12 -export ${P12_FLAGS[@]+"${P12_FLAGS[@]}"} \
    -inkey "$WORK_DIR/key.pem" -in "$WORK_DIR/cert.pem" \
    -name "$IDENTITY_NAME" -out "$WORK_DIR/identity.p12" \
    -passout "pass:$P12_PASS"

# -T grants codesign access to the private key without a prompt per build.
security import "$WORK_DIR/identity.p12" -k "$KEYCHAIN" \
    -P "$P12_PASS" -T /usr/bin/codesign >/dev/null

echo "Created signing certificate \"$IDENTITY_NAME\" (valid $VALID_DAYS days)."
echo "Builds from scripts/build-app.sh will now be signed with it."
