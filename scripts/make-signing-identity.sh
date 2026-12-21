#!/bin/bash
# Creates a self-signed certificate for local builds, in a keychain of its own.
# It is not trusted by any Mac; it only gives every build the same identity.
set -euo pipefail
name="GradeLink Local Signing"
keychain="$HOME/Library/Keychains/gradelink-signing.keychain-db"
[ -f "$keychain" ] && { echo "Exists already: $keychain"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"
password=$(openssl rand -hex 24)
cat > "$work/c.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$name
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/c.cnf" -keyout "$work/k.pem" -out "$work/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$work/k.pem" -in "$work/c.pem" -name "$name" -passout "pass:$password" -out "$work/i.p12"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain"
security import "$work/i.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
security add-generic-password -U -s gradelink-signing -a "$USER" -w "$password"
# codesign only finds identities in keychains on the search list
security list-keychains -d user -s $(security list-keychains -d user | tr -d '"') "$keychain"
echo "Created: $name"
