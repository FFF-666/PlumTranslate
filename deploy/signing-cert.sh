#!/bin/zsh
# Create a self-signed code-signing identity "Plum Translate Local Signing" in the login keychain.
# app/build.sh signs with it when it exists. Why: macOS ties the 「辅助功能」 (Accessibility) grant to
# the app's signature; an ad-hoc signature changes with every build, so the grant would be lost each
# time. With a fixed certificate it survives rebuilds. The certificate is only used on this Mac and
# is not trusted for anything else (no admin password, no change to system trust settings).
#   ./deploy/signing-cert.sh
set -e
NAME="Plum Translate Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "已有签名证书：$NAME"; exit 0
fi
W=$(mktemp -d); trap 'rm -rf $W' EXIT
cat > $W/cs.cnf <<EOF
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
EOF
openssl req -x509 -newkey rsa:2048 -nodes -keyout $W/key.pem -out $W/cert.pem -days 3650 -config $W/cs.cnf 2>/dev/null
P=$(openssl rand -hex 12)
# -legacy: macOS's `security import` cannot read the newer PKCS#12 encryption of OpenSSL 3/4+
LEGACY=$(openssl pkcs12 -help 2>&1 | grep -q -- '-legacy' && echo -legacy || true)
openssl pkcs12 -export $LEGACY -inkey $W/key.pem -in $W/cert.pem -name "$NAME" -out $W/cs.p12 -passout pass:$P
security import $W/cs.p12 -k ~/Library/Keychains/login.keychain-db -P $P -T /usr/bin/codesign
echo "已建好签名证书：$NAME。重新运行 app/build.sh，然后在「辅助功能」里重新打开一次梅花转译，以后就不用再开了。"
