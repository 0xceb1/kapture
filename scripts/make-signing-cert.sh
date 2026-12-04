#!/bin/bash
# One-time: create a local self-signed code-signing identity "Kapture Local Signing".
# With a stable identity, macOS keeps Kapture's Screen Recording / Accessibility permissions
# across rebuilds (ad-hoc signatures change every build, so permissions get reset).
set -euo pipefail
NAME="Kapture Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "Identity '$NAME' already exists."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

# Use macOS's LibreSSL: Homebrew OpenSSL 3/4 writes PKCS#12 files (AES + SHA-256 MAC)
# that `security import` rejects with "MAC verification failed".
OPENSSL=/usr/bin/openssl

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 3650 -config "$TMP/cfg" 2>/dev/null
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:kapture -name "$NAME" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES 2>/dev/null
security import "$TMP/id.p12" -k "$KEYCHAIN" -P kapture -T /usr/bin/codesign
echo "Trusting the certificate for code signing (macOS will ask for your password)…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"
echo "Done. Rebuild with scripts/build-app.sh — it will pick up '$NAME' automatically."
