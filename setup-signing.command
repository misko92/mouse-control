#!/bin/bash
# One-time: create a private code-signing certificate in your login keychain so every
# rebuild of Mouse Control has the same identity and keeps its Accessibility permission.
cd "$(dirname "$0")"
exec > >(tee setup.log) 2>&1
NAME="MouseControl Local Signing"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "Certificate already exists."
else
  TMP=$(mktemp -d)
  cat > "$TMP/cfg" <<CFG
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CFG
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
      -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cfg" || { echo "STEP=cert FAILED"; exit 1; }
  /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" \
      -passout pass:mctemp -macalg sha1 -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES || { echo "STEP=p12 FAILED"; exit 1; }
  security import "$TMP/id.p12" -k "$KC" -P mctemp -T /usr/bin/codesign || { echo "STEP=import FAILED"; exit 1; }
  echo ">>> macOS will now ask for your password to trust this certificate for code signing."
  security add-trusted-cert -r trustAsRoot -p codeSign -k "$KC" "$TMP/cert.pem" || { echo "STEP=trust FAILED"; exit 1; }
  rm -rf "$TMP"
  echo "Certificate created."
fi

security find-identity -p codesigning | grep "$NAME"

echo "--- Rebuilding with the new signature"
pkill -x MouseControl 2>/dev/null
./build.sh || { echo "STEP=build FAILED"; exit 1; }
codesign -dr - build/MouseControl.app 2>&1 | tail -1

echo "--- Clearing old permission entries (last time you'll need this)"
for svc in Accessibility ListenEvent PostEvent; do tccutil reset $svc com.lewis.MouseControl; done
sleep 1
open build/MouseControl.app
echo "DONE"
