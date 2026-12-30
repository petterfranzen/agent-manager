#!/usr/bin/env bash
# On the apps' server, as root: put a copy that restore.sh checked back into
# flight-tracker.
#   putback-flight-tracker.sh copy.sqlite3   put it in place, and check that the app works on it
#   putback-flight-tracker.sh undo           go back to the database from before
# The database in use moves to /root/flight-old. While that folder exists nothing is
# put back, so a second run cannot replace what was saved there. This deletes nothing.
#
# KEEP /root/flight-old. Backups hold only accounts, favourites and watched flights.
# After this, the landing model's training data exists only in that folder, and it
# cannot be fetched again.
# FLIGHTTRACKER_SUBJECT_PEPPER must be the old one, or nobody finds their account.
# shellcheck disable=SC2015 # "A && B || die": die always exits
set -euo pipefail
umask 077
shopt -s nullglob
WAIT_S="${WAIT_S:-120}" # for the app to start
live=/var/lib/flight-tracker/flighttracker.db
die() { echo "putback: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run it with sudo"
[ $# -eq 1 ] || die "usage: putback-flight-tracker.sh copy.sqlite3 | undo"
[ -d /var/lib/flight-tracker ] || die "nothing done: this is not the apps' server (Hetzner)"
command -v sqlite3 curl >/dev/null || die "nothing done: this needs sqlite3 and curl"

# "systemctl start" succeeds even if the app stops a moment later, so ask the app
# itself, and once more ten seconds after it first says it is up.
is_up() { curl -fsS --max-time 3 http://127.0.0.1:8080/api/health 2>/dev/null | grep -q '"status":"UP"'; }
healthy() {
  local end=$((SECONDS + WAIT_S))
  until is_up; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 2
  done
  sleep "${SETTLE_S:-10}"
  is_up
}

accounts() { # accounts FILE [COMMAND...]: every account and favourite in it
  local file="$1"; shift
  "$@" sqlite3 -init /dev/null -batch -safe -readonly -cmd '.timeout 10000' "$file" \
    "SELECT quote(id) FROM profile UNION ALL SELECT quote(profile_id)||quote(kind)||quote(item_key) FROM favorite" | sort
}
# The app made its own tables in this file, and everyone from the copy is in it.
has_the_copy() {
  local tables
  tables="$(runuser -u flighttracker -- sqlite3 -safe -readonly "$live" "SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='aircraft'")" || return 1
  [ "$tables" = 1 ] || return 1
  accounts "$live" runuser -u flighttracker -- >"$work/live" || return 1
  [ -z "$(comm -23 "$work/copy" "$work/live")" ]
}

go_back() { # moves what is there now aside, and the database from before back
  local aside saved now
  aside="/root/flight-putback-$(date -u +%Y%m%dT%H%M%S)-$$"
  mkdir -m 0700 "$aside"
  systemctl stop flight-tracker || true
  saved=(/root/flight-old/flighttracker.db*)
  if [ ${#saved[@]} -gt 0 ]; then
    now=(/var/lib/flight-tracker/flighttracker.db*)
    [ ${#now[@]} -eq 0 ] || mv -- "${now[@]}" "$aside/"
    mv -- "${saved[@]}" /var/lib/flight-tracker/
  fi
  rmdir /root/flight-old
  systemctl start flight-tracker || true
  echo "putback: the database from before is back in place; what replaced it is in $aside" >&2
  if healthy; then echo "putback: flight-tracker works on it" >&2; return 0; fi
  echo "putback: but flight-tracker does NOT answer that it is up. Show Claude: sudo journalctl -u flight-tracker -n 50" >&2
  return 1
}

if [ "$1" = undo ]; then
  [ -d /root/flight-old ] || die "nothing done: there is no /root/flight-old, so there is nothing to go back to"
  go_back
  exit
fi

[ -f "$1" ] || die "nothing done: no such file: $1"
new="$(readlink -f -- "$1")"
work="$(mktemp -d /root/putback-check.XXXXXX)"
trap 'rm -rf /root/putback-check.*' EXIT
accounts "$new" >"$work/copy" || die "nothing done: that is not a flight-tracker backup"
mkdir -m 0700 /root/flight-old 2>/dev/null ||
  die "nothing done: /root/flight-old exists, so a copy was put back before. The database from before that is in there. To go back to it: sudo $0 undo. To put in another copy, first give that folder another name; do not delete it"

failed() {
  trap - EXIT
  rm -rf /root/putback-check.*
  echo "putback: FAILED: flight-tracker does not work on the copy" >&2
  go_back
  exit 1
}
trap failed EXIT
systemctl stop flight-tracker
files=(/var/lib/flight-tracker/flighttracker.db*)
[ ${#files[@]} -eq 0 ] || mv -- "${files[@]}" /root/flight-old/
install -o flighttracker -g flighttracker -m 0640 "$new" "$live"
systemctl start flight-tracker
echo "Waiting for flight-tracker to start; up to two minutes."
healthy
has_the_copy
trap 'rm -rf /root/putback-check.*' EXIT
echo "Put back: flight-tracker is up, with every account and favourite from the copy. It fetches aircraft again."
echo "To go back: sudo $0 undo"
echo "KEEP /root/flight-old. The landing model's training data is now only there, and it cannot be fetched again."
