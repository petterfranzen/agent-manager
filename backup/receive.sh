#!/usr/bin/env bash
# On the backup server: the only thing the apps' server can do here. sshd runs it
# whatever the caller asks for (see receiver.sh). It takes one request,
#   put APP SHA256        with the file on stdin
# stores the file under a name it chooses itself, and keeps the newest 14 per app.
#
# It cannot list, read, change or delete. At most one file per app every 20 hours,
# so a hacked apps' server needs about two weeks to push the good copies out.
set -euo pipefail
umask 077
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
KEEP=14
MAX_MB=512       # per file; the largest expected is about 250
MIN_FREE_MB=4096 # leave this much of the disk alone
die() { echo "backup-receive: $*" >&2; exit 1; }

read -r verb app sum extra <<<"${SSH_ORIGINAL_COMMAND:-}" || true
[[ "$verb" = put && "$app" =~ ^(flight-tracker|dinner-planner)$ && "$sum" =~ ^[0-9a-f]{64}$ && -z "$extra" ]] ||
  die "only backups are accepted here"
cd "/srv/app-backups/files/$app"
exec 9>.lock
flock -w 60 9 || die "another backup is being received"
rm -f .partial # left by a transfer that was cut off

shopt -s nullglob
copies=([0-9]*Z.sqlite3.gz.age) # oldest first
if [ ${#copies[@]} -gt 0 ]; then
  newest="${copies[-1]}"
  # Sent again because our answer got lost: say yes again.
  if [ "$(sha256sum <"$newest" | cut -d' ' -f1)" = "$sum" ]; then echo "stored $sum"; exit 0; fi
  [ -z "$(find "$newest" -mmin -1200)" ] || die "$app: there is already a copy from the last 20 hours"
fi
free="$(df --output=avail -m . | tail -n 1)"
[ "$free" -ge "$((MIN_FREE_MB + MAX_MB))" ] || die "the disk is almost full"

trap 'rm -f .partial' EXIT
timeout 20m head -c "$((MAX_MB * 1048576 + 1))" >.partial || die "$app: the transfer was cut off"
[ "$(stat -c %s .partial)" -le "$((MAX_MB * 1048576))" ] || die "$app: larger than $MAX_MB MB"
[ "$(sha256sum <.partial | cut -d' ' -f1)" = "$sum" ] || die "$app: what arrived is not what was sent"
[ "$(head -c 21 .partial | tr -d '\0')" = age-encryption.org/v1 ] || die "$app: not an encrypted file"
sync .partial
name="$(date -u +%Y-%m-%dT%H%M%SZ).sqlite3.gz.age"
mv -n .partial "$name"

copies=([0-9]*Z.sqlite3.gz.age)
for ((i = 0; i < ${#copies[@]} - KEEP; i++)); do rm -f "${copies[i]}"; done
echo "stored $sum"
