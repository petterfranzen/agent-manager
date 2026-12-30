#!/usr/bin/env bash
#
# Fetch a backup, decrypt it and check it. Run it on your own computer; needs age,
# gzip and sqlite3. The private key never goes to a server.
#
#   restore.sh root@BACKUP-SERVER:APP KEYFILE NEW-FOLDER   the newest copy of APP
#   restore.sh BACKUP.sqlite3.gz.age  KEYFILE NEW-FOLDER   a file you already have
#
# APP is flight-tracker or dinner-planner. The database ends up as
# NEW-FOLDER/copy.sqlite3. The folder must not exist yet; nothing is ever written
# outside it or over anything.
#
# Then copy copy.sqlite3 to the apps' server (scp) and put it in place there:
#   dinner-planner:  sudo /srv/dinner-planner/deploy/backup.sh restore copy.sqlite3
#   flight-tracker:  sudo /opt/agent-manager/backup/putback-flight-tracker.sh copy.sqlite3
# Accounts deleted after the backup was made come back; delete them again.

# A backup comes from a server that may have been broken into, so this treats it as
# hostile: names inside it are never used unless they are plain, sqlite3 runs
# read-only in its safe mode (no other files, programs or extensions), and size and
# time are limited.

set -euo pipefail
umask 077
export LC_ALL=C
MAX_MB=2048 # unpacked
die() { echo "restore: $*" >&2; exit 1; }
[ $# -eq 3 ] || { sed -n '3,17p' "$0" >&2; exit 2; }
source="$1" key="$2" folder="$3"
[ -f "$key" ] || die "no key file: $key"
key="$(readlink -f -- "$key")"
# age-keygen makes it private; an editor does not.
[ $((8#$(stat -c %a -- "$key") & 8#77)) -eq 0 ] ||
  die "nothing done: others on this computer can read the key file. Run this, then try again: chmod 600 $(printf %q "$key")"

app=""
if [[ "$source" =~ ^([A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*):(flight-tracker|dinner-planner)$ ]]; then
  server="${BASH_REMATCH[1]}" app="${BASH_REMATCH[2]}"
elif [ -f "$source" ]; then
  source="$(readlink -f -- "$source")"
else
  die "not a file, and not root@BACKUP-SERVER:flight-tracker or :dinner-planner: $source"
fi

mkdir -- "$folder" 2>/dev/null || die "cannot make $folder (does it exist already?). Nothing was done"
cd -- "$folder"
folder="$PWD"
# Until all is well, take back exactly what was made here.
undo() { rm -f ./backup.age ./copy.sqlite3 ./copy.sqlite3-wal ./copy.sqlite3-shm; rmdir -- "$folder" || true; }
trap undo EXIT

if [ -n "$app" ]; then
  # shellcheck disable=SC2029 # $app is one of two fixed words
  ssh -n "$server" "cat \$(ls /srv/app-backups/files/$app/*.age | tail -n 1)" | head -c "$((MAX_MB * 1048576))" >./backup.age ||
    die "could not fetch the backup"
  source=./backup.age
fi
age -d -i "$key" <"$source" | gzip -dc | head -c "$((MAX_MB * 1048576 + 1))" >./copy.sqlite3 ||
  die "could not decrypt and unpack it"
[ "$(stat -c %s ./copy.sqlite3)" -le "$((MAX_MB * 1048576))" ] || die "larger than $MAX_MB MB unpacked"

# Its messages can quote the file, so they are not shown.
sql() { timeout 5m sqlite3 -init /dev/null -batch -safe -readonly -cmd 'PRAGMA trusted_schema=OFF' ./copy.sqlite3 "$1" 2>/dev/null; }

tables="$(sql "SELECT count(*) FROM sqlite_schema WHERE type='table'")" || die "not a database, or damaged"
[ "$tables" -gt 0 ] || die "the database is empty"
# Neither app has views or virtual tables, and every name in them is plain.
odd="$(sql "SELECT count(*) FROM sqlite_schema WHERE type NOT IN ('table','index','trigger') OR (type='table' AND rootpage=0)
  OR name GLOB '*[^a-z0-9_]*'")" || die "damaged"
[ "$odd" = 0 ] || die "it holds things neither app makes. Do not use it; it may be an attack"
[ "$(sql 'PRAGMA integrity_check')" = ok ] || die "the database is damaged"

counts="$(
  sql "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*' ORDER BY name" |
    while read -r t; do
      [[ "$t" =~ ^[a-z0-9_]+$ ]] || exit 1
      n="$(sql "SELECT count(*) FROM \"$t\"")" || exit 1
      printf '  %-24s %s rows\n' "$t" "$n"
    done
)" || die "the database is damaged"
triggers="$(sql "SELECT count(*) FROM sqlite_schema WHERE type='trigger'")"
rm -f ./backup.age
trap - EXIT
echo "restore: $folder/copy.sqlite3 is intact:"
echo "$counts"
[ "$triggers" = 0 ] || echo "  and $triggers triggers (dinner-planner has some of its own, flight-tracker has none)"
