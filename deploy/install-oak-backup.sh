#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ "$1" =~ ^age1[a-z0-9]+$ ]]
cd /var/lib/oak
for f in devsnorte-admin-bot-data.img devsnorte-wa-session.img; do
  chmod 0600 "volumes/$f"
  find backups -type f -name "$f" -exec chmod 0600 {} +
done
printf '%s\n' "$1" > /etc/oak/devsnorte-recipient
echo "$2" | base64 -d > /usr/local/bin/devsnorte-backup
chmod 0700 /usr/local/bin/devsnorte-backup
# Keep the Oak job for other projects. Use an independent timer for this project.
file=/usr/local/bin/oak-backup.sh
if ! grep -q 'exclude=/devsnorte-admin-bot-data.img' "$file"; then
  grep -q '^rsync -a --sparse ' "$file"
  cp -p "$file" /etc/oak/backup.before-devsnorte
  sed -i 's|^rsync -a --sparse |rsync -a --sparse --exclude=/devsnorte-admin-bot-data.img --exclude=/devsnorte-wa-session.img |' "$file"
fi
bash -n "$file"
cat >/etc/systemd/system/devsnorte-backup.service <<'UNIT'
[Unit]
Description=Encrypted Devs Norte volume backup
[Service]
Type=oneshot
ExecStart=/usr/local/bin/devsnorte-backup
UNIT
cat >/etc/systemd/system/devsnorte-backup.timer <<'UNIT'
[Unit]
Description=Daily Devs Norte backup
[Timer]
OnCalendar=*-*-* 03:30:00 UTC
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now devsnorte-backup.timer
systemctl start devsnorte-backup.service
