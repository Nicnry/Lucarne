#!/bin/zsh
# Signe une app avec un certificat local, créé une fois : ./sign.sh <app>
# macOS reconnaît l'app à son certificat, pas à l'empreinte du build : l'ouverture de session et l'autorisation
# Accessibilité survivent aux mises à jour. Ne pas supprimer ce dossier : une nouvelle clé serait une autre app.
set -euo pipefail
dir="$HOME/Library/Application Support/Lucarne Signing" name="Lucarne (signature locale)"
keychain="$dir/signing.keychain-db"
umask 077
if [[ ! -f "$dir/ready" ]]; then
  mkdir -p "$dir"
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  cat > "$tmp/c.cnf" <<C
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
C
  pass=$(/usr/bin/openssl rand -hex 24)
  print -rn -- "$pass" > "$dir/password"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 7300 -config "$tmp/c.cnf" -keyout "$tmp/k.pem" -out "$tmp/c.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/k.pem" -in "$tmp/c.pem" -name "$name" -out "$tmp/c.p12" -passout "pass:$pass"
  rm -f "$keychain"
  security create-keychain -p "$pass" "$keychain"
  security set-keychain-settings "$keychain"
  security import "$tmp/c.p12" -k "$keychain" -P "$pass" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$keychain" >/dev/null 2>&1
  touch "$dir/ready"
fi
security unlock-keychain -p "$(<"$dir/password")" "$keychain"
hash=$(security find-identity -p codesigning "$keychain" | awk '/[0-9A-F]{40}/{print $2; exit}')
codesign --force --keychain "$keychain" --sign "$hash" "$1"
codesign --verify --strict "$1"
