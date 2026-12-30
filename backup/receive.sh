#!/usr/bin/env bash
# On the backup server: the only thing the apps' server can do here. sshd runs it
# whatever the caller asks for (see receiver.sh). It takes two requests:
#   put APP SHA256     with the file on stdin. Stores it under a name it chooses
#                      itself, keeps the newest 14 and answers "stored SHA256", or
#                      "today" if there is another file from today already.
#   have APP SHA256    answers "stored SHA256" if the newest file is that one, else "none".
#
# It cannot list, read, change or delete. At most one file per app per UTC day, so
# a hacked apps' server needs two weeks to push the good copies out.
set -euo pipefail
umask 077
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
KEEP=14
MAX_MB=512       # per file; the largest expected is about 250
MIN_FREE_MB=4096 # leave this much of the disk alone
die() { echo "backup-receive: $*" >&2; exit 1; }

read -r verb app sum extra <<<"${SSH_ORIGINAL_COMMAND:-}" || true
[[ "$verb" =~ ^(put|have)$ && "$app" =~ ^(flight-tracker|dinner-planner)$ && "$sum" =~ ^[0-9a-f]{64}$ && -z "$extra" ]] ||
  die "only backups are accepted here"
cd "/srv/app-backups/files/$app"
exec 9>.lock
# Longer than a transfer may take, so one that hangs cannot shut out the next.
flock -w 330 9 || die "another backup is being received"

shopt -s nullglob
copies=([0-9]*Z.sqlite3.gz.age) # oldest first
newest=""
[ ${#copies[@]} -eq 0 ] || newest="${copies[-1]}"
if [ -n "$newest" ] && [ "$(sha256sum <"$newest" | cut -d' ' -f1)" = "$sum" ]; then echo "stored $sum"; exit 0; fi
if [ "$verb" = have ]; then echo none; exit 0; fi

today=("$(date -u +%Y-%m-%d)T"*Z.sqlite3.gz.age)
if [ ${#today[@]} -gt 0 ]; then echo today; exit 0; fi
free="$(df --output=avail -m . | tail -n 1)"
[ "$free" -ge "$((MIN_FREE_MB + MAX_MB))" ] || die "the disk is almost full"

rm -f ./.partial # left by a transfer that was cut off
trap 'rm -f ./.partial' EXIT
timeout 5m head -c "$((MAX_MB * 1048576 + 1))" >./.partial || die "$app: the transfer was cut off or too slow"
[ "$(stat -c %s ./.partial)" -le "$((MAX_MB * 1048576))" ] || die "$app: larger than $MAX_MB MB"
[ "$(sha256sum <./.partial | cut -d' ' -f1)" = "$sum" ] || die "$app: what arrived is not what was sent"
[ "$(head -c 21 ./.partial | tr -d '\0')" = age-encryption.org/v1 ] || die "$app: not an encrypted file"
sync ./.partial
mv -n ./.partial "./$(date -u +%Y-%m-%dT%H%M%SZ).sqlite3.gz.age"
[ ! -e ./.partial ] || die "$app: could not store it"

copies=(./[0-9]*Z.sqlite3.gz.age)
for ((i = 0; i < ${#copies[@]} - KEEP; i++)); do rm -f "./${copies[i]#./}"; done
echo "stored $sum"
