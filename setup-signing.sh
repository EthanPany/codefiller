#!/bin/bash
# Optional, run once. Creates a self-signed "CodeFiller Local Signing"
# certificate in your login keychain. build.sh signs with it when it exists,
# so macOS keeps CodeFiller's permissions when you rebuild.
set -euo pipefail

NAME="CodeFiller Local Signing"
if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "Already set up."; exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cs.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cs.cnf" 2>/dev/null
PW=$(/usr/bin/openssl rand -hex 12)
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/id.p12" -passout "pass:$PW" -name "$NAME"
security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PW" -T /usr/bin/codesign
echo "Created \"$NAME\". Run build.sh again."
