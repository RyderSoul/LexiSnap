#!/usr/bin/env bash
set -euo pipefail

# Creates a persistent self-signed macOS Code Signing certificate in the user's login keychain
# so rebuilding or updating LexiSnap locally preserves Accessibility & Screen Recording TCC grants.
# Private keys stay strictly in your local macOS Keychain and are NEVER committed to Git.

CERT_NAME="${1:-LexiSnap Local Sign}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$CERT_NAME\""; then
    echo "Signing identity '$CERT_NAME' is already installed and trusted:"
    security find-identity -v -p codesigning | grep "\"$CERT_NAME\""
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

CONF="$TMP_DIR/codesign.cnf"
KEY="$TMP_DIR/key.pem"
CRT="$TMP_DIR/cert.pem"
P12="$TMP_DIR/cert.p12"
PASS="$(openssl rand -hex 16)"

cat > "$CONF" <<EOF
[ req ]
distinguished_name = req_distinguished_name
prompt = no

[ req_distinguished_name ]
CN = $CERT_NAME

[ extensions ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

echo "==> [1/3] Generating 10-year self-signed Code Signing certificate ('$CERT_NAME')..."
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$KEY" -out "$CRT" -days 3650 \
    -config "$CONF" -extensions extensions >/dev/null 2>&1

openssl pkcs12 -export \
    -inkey "$KEY" -in "$CRT" -out "$P12" \
    -passout "pass:$PASS" \
    -legacy >/dev/null 2>&1 || \
openssl pkcs12 -export \
    -inkey "$KEY" -in "$CRT" -out "$P12" \
    -passout "pass:$PASS" >/dev/null 2>&1

echo "==> [2/3] Importing identity into login keychain..."
security import "$P12" -k "$LOGIN_KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null

echo "==> [3/3] Marking certificate trusted for Code Signing (macOS may prompt Touch ID / password)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$CRT"

echo ""
echo "==> Done! Verifying available signing identities:"
security find-identity -v -p codesigning | grep "\"$CERT_NAME\"" || true
echo ""
echo "Future runs of ./scripts/build_app.sh will automatically sign with '$CERT_NAME'."
echo "To use the same identity on a second Mac, export '$CERT_NAME' as a password-protected .p12 from Keychain Access and trust it for Code Signing on that Mac."
