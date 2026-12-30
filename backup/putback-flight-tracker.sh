#!/usr/bin/env bash
# On the apps' server, as root: put a copy that restore.sh checked back into
# flight-tracker.
#   putback-flight-tracker.sh copy.sqlite3   put it in place, and check that the app works on it
#   putback-flight-tracker.sh undo           go back to the database from before
#   putback-flight-tracker.sh status         how the last one went, for after a lost connection
#
# Everything that can go wrong with the copy is tried on a copy of it first. The rest
# runs on its own, so a lost connection or Ctrl-C does not stop it. If the app does
# not work on the copy, it goes back by itself. Both ways everybody is signed out:
# otherwise a sign-in that somebody has ended since would work again.
#
# The database in use moves to /root/flight-old. KEEP that folder: backups hold only
# accounts, favourites and watched flights, so the landing model's training data is
# then only there, and it cannot be fetched again. This script deletes no database.
# FLIGHTTRACKER_SUBJECT_PEPPER must be the old one, or nobody finds their account.
# shellcheck disable=SC2015 # "A && B || die": die always exits
set -euo pipefail
umask 077
shopt -s nullglob
export LC_ALL=C
WAIT_S="${WAIT_S:-120}" # for the app to start
SETTLE_S="${SETTLE_S:-10}" # it must still be up this much later
jar=/opt/flight-tracker/app/current.jar
live=/var/lib/flight-tracker/flighttracker.db
old=/root/flight-old
work=/root/flight-putback.new
log=/root/flight-putback.log
self="$(readlink -f -- "$0")"
die() { echo "putback: $*" >&2; exit 1; }
sql() { local file="$1"; shift; sqlite3 -init /dev/null -batch -bail -safe -cmd '.timeout 10000' "$file" "$@"; }
move() { local to="$1"; shift; [ $# -eq 0 ] || mv -- "$@" "$to/"; }

sign_everybody_out() {
  sql "$1" "BEGIN IMMEDIATE; DELETE FROM profile_session; COMMIT;" &&
    [ "$(sql "$1" "SELECT count(*) FROM profile_session")" = 0 ]
}
columns() {
  sql "$1" "SELECT m.name, p.name, p.type, p.\"notnull\", p.pk FROM sqlite_schema m, pragma_table_info(m.name) p
    WHERE m.type='table' AND m.name NOT GLOB 'sqlite_*' ORDER BY 1, 2"
}
accounts="SELECT quote(id) FROM profile UNION ALL SELECT quote(profile_id)||quote(kind)||quote(item_key) FROM favorite ORDER BY 1"

# "systemctl start" succeeds even if the app stops a moment later, so ask the app itself.
is_up() { curl -fsS --max-time 3 http://127.0.0.1:8080/api/health 2>/dev/null | grep -q '"status":"UP"'; }
works() {
  local end=$((SECONDS + WAIT_S))
  until is_up; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
  sleep "$SETTLE_S"
  is_up
}
start() {
  local files=("$live"*)
  [ ${#files[@]} -eq 0 ] || { chown flighttracker:flighttracker "${files[@]}" && chmod 0640 "${files[@]}"; } || return 1
  systemctl start flight-tracker && works
}

# From here on nothing may depend on a terminal or stop at the first error.
put_back() {
  # First, so that undo can start the app again wherever this is cut off.
  mkdir "$old" || { echo "FAILED: could not make $old. Nothing was changed"; return 1; }
  systemctl stop flight-tracker || { systemctl start flight-tracker; rmdir "$old"; echo "FAILED: could not stop flight-tracker. Nothing was changed"; return 1; }
  # The side files (-wal, -shm) go along. "complete": all of them are there.
  move "$old" "$live"* && touch "$old/complete" && mv "$work/new.db" "$live" && start &&
    runuser -u flighttracker -- sqlite3 -safe -readonly -cmd '.timeout 10000' "$live" "$accounts" >"$work/live" &&
    [ -z "$(comm -23 "$work/accounts" "$work/live")" ] && {
    echo "Put back: flight-tracker is up, with every account and favourite from the copy. It fetches aircraft again."
    echo "Everybody is signed out. Accounts deleted after the copy was made are back: put a short notice on the site."
    echo "To go back: sudo $self undo"
    echo "KEEP $old. The landing model's training data is now only there, and it cannot be fetched again."
    return 0
  }
  echo "FAILED: flight-tracker does not work on the copy. Going back"
  go_back
  return 1
}
# Can be repeated from wherever it was cut off.
go_back() {
  local aside result=0
  aside="/root/flight-putback-$(date -u +%Y%m%dT%H%M%S)-$$"
  systemctl stop flight-tracker
  if [ -e "$old/complete" ]; then # else it was cut off while moving: what is in place is from before
    mkdir "$aside" && move "$aside" "$live"* && rm "$old/complete" || { echo "COULD NOT GO BACK. Show this to Claude"; return 1; }
    echo "What replaced the database from before is in $aside."
  fi
  move /var/lib/flight-tracker "$old"/flighttracker.db* || { echo "COULD NOT GO BACK. Show this to Claude"; return 1; }
  start || result=1
  rmdir "$old"
  if [ "$result" = 0 ]; then echo "The database from before is back in place, and flight-tracker works on it."; return 0; fi
  echo "The database from before is back in place, but flight-tracker does NOT say that it is up. Show Claude: sudo journalctl -u flight-tracker -n 50"
  return 1
}

[ "$(id -u)" = 0 ] || die "run it with sudo"
if [ "${1:-}" = --detached ]; then
  set +e
  "$2" && echo "END: done" || echo "END: FAILED, see above"
  rm -rf /root/flight-putback.new
  tail -n 1 "$log" | grep -q "END: done"
  exit
fi

[ $# -eq 1 ] || die "usage: putback-flight-tracker.sh copy.sqlite3 | undo | status"
[ -d /var/lib/flight-tracker ] && [ -f "$jar" ] || die "nothing done: this is not the apps' server (Hetzner)"
exec 9>/root/flight-putback.lock
running=0
flock -n 9 || running=1
if [ "$1" = status ]; then
  [ -f "$log" ] || die "nothing was put back here"
  cat "$log"
  [ "$running" = 0 ] || { echo "It is STILL RUNNING. Ask again in a few minutes."; exit 3; }
  tail -n 1 "$log" | grep -q '^END: ' || die "it was CUT OFF, perhaps by a restart of the server. Run: sudo $self undo"
  tail -n 1 "$log" | grep -q 'END: done'
  exit
fi
[ "$running" = 0 ] || die "nothing done: one is still running. See: sudo $self status"

# What status says if it ends before the detached run starts.
before_start() { printf 'It stopped before it changed anything.\nEND: FAILED, see above\n' >"$log"; }

if [ "$1" = undo ]; then
  task=go_back
  [ -d "$old" ] || die "nothing done: there is no $old, so there is nothing to go back to"
  before_start
  if [ -e "$old/complete" ] && [ -e "$old/flighttracker.db" ]; then
    sign_everybody_out "$old/flighttracker.db" || die "nothing done: could not sign everybody out in the database from before. Show this to Claude"
  fi
else
  task=put_back
  [ -f "$1" ] || die "nothing done: no such file: $1"
  [ ! -e "$old" ] ||
    die "nothing done: $old exists, so a copy was put back before. The database from before that is in there. How it went: sudo $self status. To go back to it: sudo $self undo. To put in another copy, first give that folder another name; do not delete it"
  before_start
  rm -rf /root/flight-putback.new
  trap 'rm -rf /root/flight-putback.new' EXIT
  mkdir "$work"
  cp -- "$1" "$work/new.db"
  # The app's own tables, from the version that runs here.
  python3 -I -c 'import sys, zipfile; sys.stdout.buffer.write(zipfile.ZipFile(sys.argv[1]).read("BOOT-INF/classes/schema.sql"))' "$jar" >"$work/schema.sql"
  sql "$work/app.db" <"$work/schema.sql"
  sql "$work/new.db" "$accounts" >"$work/accounts" || die "nothing done: that is not a flight-tracker backup"
  { sql "$work/new.db" <"$work/schema.sql" && diff <(columns "$work/app.db") <(columns "$work/new.db"); } >&2 ||
    die "nothing done: the copy's tables are not the ones this version of flight-tracker needs (above). Show this to Claude"
  sign_everybody_out "$work/new.db" || die "nothing done: could not sign everybody out in the copy"
  trap - EXIT
fi

echo "This takes up to five minutes and goes on if the connection is lost. Then ask: sudo $self status"
: >"$log"
(trap '' HUP INT TERM PIPE && exec setsid "$self" --detached "$task" </dev/null >>"$log" 2>&1) &
exec 9>&- # only the detached run holds the lock now
tail -n +1 -f -s 0.2 --pid=$! "$log" || true
wait $!
