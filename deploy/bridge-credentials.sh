#!/usr/bin/env bash
# Supply a new directory outside the checkout. Never print private material.
set -euo pipefail
umask 077
mkdir "${1:?private output directory required}"
cd "$1"
openssl req -x509 -newkey rsa:3072 -nodes -keyout ca.key -out ca.pem -days 1825 \
  -subj '/CN=Devs Norte Internal' -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign 2>/dev/null
{
  echo "BRIDGE_COMMAND_KEY=$(openssl rand -hex 32)"
  echo "BRIDGE_INGEST_KEY=$(openssl rand -hex 32)"
  echo "BRIDGE_CA=$(openssl base64 -A -in ca.pem)"
} > shared.env
issue() {
  local name=$1 host=$2 prefix=$3
  openssl genrsa -traditional -out "$name.key" 2048
  openssl req -new -key "$name.key" -subj "/CN=$host" -out "$name.csr"
  printf 'basicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:%s,DNS:%s\n' "$host" "$name" > "$name.ext"
  openssl x509 -req -in "$name.csr" -CA ca.pem -CAkey ca.key -CAcreateserial -days 365 -extfile "$name.ext" -out "$name.pem"
  openssl verify -CAfile ca.pem -verify_hostname "$host" "$name.pem"
  {
    echo "${prefix}_CERT=$(openssl base64 -A -in "$name.pem")"
    echo "${prefix}_KEY=$(openssl base64 -A -in "$name.key")"
  } > "$name.env"
}
issue app devsnorte-admin-bot.internal PHOENIX_INTERNAL
issue bridge devsnorte-wa.internal BRIDGE
