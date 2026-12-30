#!/usr/bin/env bash
#
# Decrypt a backup fetched from the backup server and check it. Run it on your own
# computer; needs age, gzip and sqlite3. The private key never goes to a server.
#
#   restore.sh BACKUP.sqlite3.gz.age KEYFILE NEW.sqlite3
#
# Then copy NEW.sqlite3 to the server and put it in place:
#
#   dinner-planner:  sudo /srv/dinner-planner/deploy/backup.sh restore NEW.sqlite3
#
#   flight-tracker:  sudo systemctl stop flight-tracker
#                    sudo mkdir -m 700 /root/flight-old
#                    sudo sh -c 'mv /var/lib/flight-tracker/flighttracker.db* /root/flight-old/'
#                    sudo install -o flighttracker -g flighttracker -m 640 NEW.sqlite3 /var/lib/flight-tracker/flighttracker.db
#                    sudo systemctl start flight-tracker
#   The app makes the missing tables and fetches aircraft again. Its
#   FLIGHTTRACKER_SUBJECT_PEPPER must be the old one, or nobody finds their account.
#   Delete /root/flight-old when all is well.
#
# Accounts deleted after the backup was made come back; delete them again.

set -euo pipefail
umask 077
[ $# -eq 3 ] || { sed -n '3,9p' "$0" >&2; exit 2; }
[ ! -e "$3" ] || { echo "restore: $3 already exists" >&2; exit 1; }
part="$3.partial.$$"
trap 'rm -f "$part"' EXIT
age -d -i "$2" "$1" | gunzip >"$part"
[ "$(sqlite3 "$part" 'PRAGMA integrity_check')" = ok ] || { echo "restore: the database is damaged" >&2; exit 1; }
mv "$part" "$3"
echo "restore: $3 is intact:"
sqlite3 "$3" "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name" |
  while read -r t; do printf '  %-24s %s rows\n' "$t" "$(sqlite3 "$3" "SELECT count(*) FROM \"$t\"")"; done
