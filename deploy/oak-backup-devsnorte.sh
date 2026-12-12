#!/usr/bin/env bash
# Run as root. The private key never belongs on the Oak server.
set -euo pipefail
umask 077
cd /var/lib/oak/volumes
images=(devsnorte-admin-bot-data.img devsnorte-wa-session.img)
chmod 600 -- "${images[@]}"
dest=/var/lib/oak/backups/devsnorte-encrypted
install -d -o root -g oak -m 0750 "$dest"
name=$(date -u +%Y-%m-%dT%H%M%SZ)
tmp=$(mktemp "$dest/.backup.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
tar --sparse -cf - "${images[@]}" | zstd -q -T1 | age -R /etc/oak/devsnorte-recipient > "$tmp"
test -s "$tmp"
chgrp oak "$tmp"
chmod 640 "$tmp"
mv "$tmp" "$dest/$name.tar.zst.age"
find "$dest" -type f -name '*.tar.zst.age' -mtime +7 -delete
