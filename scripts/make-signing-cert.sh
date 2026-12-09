#!/bin/bash
# One-time: create a local self-signed code-signing identity "Kapture Local Signing".
# With a stable identity, macOS keeps Kapture's Screen Recording / Accessibility permissions
# across rebuilds (ad-hoc signatures change every build, so permissions get reset).
# The certificate must be trusted system-wide (admin domain): Screen Recording is checked by a root
# daemon that ignores per-user trust, and then pins the exact build instead of the certificate.
set -euo pipefail
NAME="Kapture Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

trust_system_wide() {
  echo "Trusting the certificate for code signing system-wide (sudo will ask for your password)…"
  sudo security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$1"
}

if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "Identity '$NAME' already exists."
  if ! security dump-trust-settings -d 2>/dev/null | grep -q "$NAME"; then
    security find-certificate -c "$NAME" -p > "$TMP/cert.pem"
    trust_system_wide "$TMP/cert.pem"
  fi
  exit 0
fi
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
trust_system_wide "$TMP/cert.pem"
echo "Done. Rebuild with scripts/build-app.sh — it will pick up '$NAME' automatically."
