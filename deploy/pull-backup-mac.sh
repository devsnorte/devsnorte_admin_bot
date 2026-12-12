#!/bin/bash
set -euo pipefail
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
dest="$HOME/Backups/DevsNorte"
key="$HOME/.config/devsnorte/backup.agekey"
host=${OAK_SSH_HOST:?Set OAK_SSH_HOST to the SSH destination for the backup}
dir=/var/lib/oak/backups/devsnorte-encrypted
mkdir -p "$dest"
cd "$dest"
remote() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$host" "$@"; }
name=$(remote "cd '$dir' && ls -1 *.tar.zst.age | sort | tail -1")
[[ "$name" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{6}Z\.tar\.zst\.age$ ]]
stamp=$(date -j -u -f '%Y-%m-%dT%H%M%SZ' "${name%%.*}" +%s)
if (( $(date +%s) - stamp > 129600 )); then
  echo "Backup remoto atrasado" >&2
  exit 1
fi
if [[ -f "$name" ]]; then
  age -d -i "$key" "$name" >/dev/null
else
  tmp=$(mktemp .incoming.XXXXXX)
  trap 'rm -f "$tmp"' EXIT
  remote "cat '$dir/$name'" > "$tmp"
  age -d -i "$key" "$tmp" >/dev/null
  mv "$tmp" "$name"
fi
echo "Backup autenticado $name"
