#!/usr/bin/env bash
# On the apps' server, as root: put the accounts, favourites and watched flights from
# a copy that restore.sh checked back into flight-tracker.
#   putback-flight-tracker.sh copy.sqlite3
#
# It replaces those rows in the app's own database, in one transaction, while the app
# runs. So it happens completely or not at all, whenever it is cut off, and running it
# again is safe. Nothing else in the database changes: the landing model's training
# data, which no backup holds, stays where it is. Everybody is signed out.
#
# What was there first goes to /root/flight-before-<time>.sqlite3. To undo, put that
# file back the same way. FLIGHTTRACKER_SUBJECT_PEPPER must be the old one, or nobody
# finds their account.
set -euo pipefail
umask 077
export LC_ALL=C
live=/var/lib/flight-tracker/flighttracker.db
self="$(readlink -f -- "$0")"
told=0
die() { told=1; echo "putback: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run it with sudo"
if [ $# -ne 1 ] || [ ! -f "$1" ]; then die "usage: putback-flight-tracker.sh copy.sqlite3"; fi
id flighttracker >/dev/null 2>&1 || die "nothing done: this is not the apps' server (Hetzner)"
copy="$1"
work="$(mktemp -d)"
trap '[ $? = 0 ] || [ "$told" = 1 ] || echo "putback: it stopped because of the error above; nothing was changed" >&2; rm -rf -- "${work:?}"' EXIT

# The live one as the app's own user, so that no file next to it ends up owned by root.
in_live() { runuser -u flighttracker -- sqlite3 -init /dev/null -batch -bail -safe -cmd '.timeout 30000' "$live" "$@"; }
in_copy() { sqlite3 -init /dev/null -batch -bail -safe -readonly -cmd 'PRAGMA trusted_schema=OFF' "$copy" "$@"; }
# 0 intact, 1 damaged, 2 could not check (disk full, no access, locked). Damaged is only
# what sqlite names as a fault; no answer, or one we don't know, is 2. Kept in memory,
# because a full disk loses it.
report=""
check() {
  report="$("$1" 'PRAGMA integrity_check' 2>&1)" || true
  [ "$report" != ok ] || return 0
  [ -n "$report" ] || report="(sqlite gave no answer)"
  report="${report:0:300}"
  if [[ "$report" == *"error code="* ]]; then return 2; fi
  if [[ "$report" =~ malformed|"not a database"|^"*** in database"|"missing from index"|"wrong # of entries"|"non-unique entry" ]]; then return 1; fi
  return 2
}
columns() { # columns in_live|in_copy TABLE. Empty if there is no such table
  "$1" "SELECT group_concat(name) FROM (SELECT p.name FROM sqlite_schema m, pragma_table_info(m.name) p
    WHERE m.type='table' AND m.name='$2' ORDER BY p.name)"
}

check in_copy || die "nothing done: the copy is damaged or cannot be read: $report"
echo "Checking the database in use; this can take a few minutes."
[ -f "$live" ] || die "nothing done: there is no database in use. The app makes one when it starts: sudo systemctl restart flight-tracker. Then run this again"
result=0
check in_live || result=$?
[ "$result" != 2 ] || die "nothing done: could not check the database in use. That does not mean it is damaged; leave it where it is. Show this to Claude: $report"
if [ "$result" = 1 ]; then
  die "nothing done: the database in use is damaged. Let the app start a new one, then run this again. This keeps the damaged one, with the training data in it, so do not delete it:
sudo systemctl stop flight-tracker && sudo mv -T /var/lib/flight-tracker /var/lib/flight-tracker-damaged; sudo systemctl start flight-tracker"
fi

# The transaction. A condition that is not true ends it before COMMIT, so nothing happens.
{
  echo "CREATE TEMP TABLE must_be_true(x CHECK(x)); BEGIN IMMEDIATE; DELETE FROM profile_session;"
  for table in profile favorite watched_flight; do
    names="$(columns in_live "$table")"
    [[ "$names" =~ ^[a-z0-9_,]+$ ]] || die "nothing done: the database in use has no table $table yet. Is flight-tracker running?"
    [ "$(columns in_copy "$table")" = "$names" ] ||
      die "nothing done: the copy's table $table is missing or has other columns than this version of flight-tracker needs. Show this to Claude"
    echo "DELETE FROM $table;"
    in_copy "SELECT 'INSERT INTO $table($names) VALUES('||quote(${names//,/)||\',\'||quote(})||');' FROM $table"
    echo "INSERT INTO must_be_true SELECT count(*)=$(in_copy "SELECT count(*) FROM $table") FROM $table;"
  done
  echo "INSERT INTO must_be_true SELECT count(*)=0 FROM profile_session; COMMIT;"
} >"$work/put.sql"

before="/root/flight-before-$(date -u +%Y%m%dT%H%M%S)-$$.sqlite3"
in_live ".dump profile favorite watched_flight" >"$work/before.sql"
[ "$(tail -n 1 "$work/before.sql")" = "COMMIT;" ] || die "nothing done: could not save what is there now"
sqlite3 -batch -bail -safe "$work/before.sqlite3" <"$work/before.sql"
mv "$work/before.sqlite3" "$before"
# After a second run, what counts is what was there before the first one.
since="/root/flight-before-$(date -u -d '24 hours ago' +%Y%m%dT%H%M%S)"
first="$before"
for file in /root/flight-before-*.sqlite3; do # oldest first
  if [[ "$file" > "$since" ]]; then first="$file"; break; fi
done
[ "$first" != "$(readlink -f -- "$copy")" ] || first="$before" # this is the undo

in_live <"$work/put.sql" || die "nothing was changed: flight-tracker's database did not take it. Show this to Claude"
# It has happened: nothing may come before this line.
told=1
echo "Put back. To undo: sudo $self $first"
[ "$first" = "$before" ] || echo "(That is from before the first put-back of the last 24 hours. To go back only to just before this one: sudo $self $before)"
check in_live || die "put back, but the check of the database failed. Show this to Claude: $report"
health="$(curl -fsS --retry 10 --retry-delay 3 --retry-all-errors --max-time 5 http://127.0.0.1:8080/api/health 2>/dev/null)" || true
[[ "$health" == *'"status":"UP"'* ]] ||
  die "put back, but flight-tracker does not say that it is up. Show Claude: sudo journalctl -u flight-tracker -n 50"
echo "There are $(in_live "SELECT count(*) FROM profile") accounts. The database is intact, flight-tracker is up, and everybody is signed out."
echo "Accounts deleted after the copy was made are back: put a short notice on the site."
