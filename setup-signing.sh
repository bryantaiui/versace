#!/bin/zsh
# One-time setup: create a local self-signed code-signing identity named "versace-dev" in your login keychain.
#
# Why: ad-hoc signed builds get a new code identity on every rebuild, so macOS forgets Desktop/Downloads
# permissions and the Keychain asks again for Supabase session items. Signing every build with the same
# certificate keeps the app's designated requirement stable across rebuilds.
#
# What it touches: your login keychain only (one certificate + private key, usable by /usr/bin/codesign).
# It never uses sudo and never touches the System keychain. Remove it any time with:  ./setup-signing.sh --remove
set -euo pipefail

NAME="versace-dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl   # LibreSSL: writes PKCS#12 files that `security import` accepts (Homebrew OpenSSL 3 does not by default)

if [[ "${1:-}" == "--remove" ]]; then
    security delete-identity -c "$NAME" "$KEYCHAIN" 2>/dev/null && echo "Removed identity '$NAME'." || echo "No identity '$NAME' found."
    security delete-certificate -c "$NAME" "$KEYCHAIN" 2>/dev/null || true
    exit 0
fi

have_identity()  { security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; }
have_valid()     { security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; }

if have_valid; then
    echo "✓ '$NAME' already exists and is trusted for code signing. Nothing to do."
    exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

if ! have_identity; then
    echo "Creating self-signed code-signing certificate '$NAME' (valid 10 years)…"
    cat > "$WORK/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
    "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/openssl.cnf" 2>/dev/null
    PASS=$(uuidgen)
    "$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
        -name "$NAME" -out "$WORK/id.p12" -passout "pass:$PASS" 2>/dev/null
    # -T lets codesign use the key; macOS may still ask once ("Always Allow") the first time you build.
    security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
    echo "✓ Imported into the login keychain."
else
    security find-certificate -c "$NAME" -p "$KEYCHAIN" > "$WORK/cert.pem"
fi

echo "Marking the certificate as trusted for code signing (macOS will ask for your login password)…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

if have_valid; then
    echo "✓ '$NAME' is ready. Run ./build.sh — it will sign with it automatically."
    echo "  First build: if a dialog asks whether codesign may use the key, choose “Always Allow”."
else
    echo "✗ '$NAME' exists but is not yet trusted. Re-run this script and approve the password prompt." >&2
    exit 1
fi
