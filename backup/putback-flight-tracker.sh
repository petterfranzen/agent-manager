#!/usr/bin/env bash
# On the apps' server, as root: put a copy that restore.sh checked back into
# flight-tracker.
#   putback-flight-tracker.sh copy.sqlite3
# The database in use moves to /root/flight-old. While that folder exists this does
# nothing, so a second run cannot replace what was saved there. It deletes nothing.
# FLIGHTTRACKER_SUBJECT_PEPPER must be the old one, or nobody finds their account.
# shellcheck disable=SC2015 # "A && B || die": die always exits
set -euo pipefail
umask 077
shopt -s nullglob
die() { echo "putback: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run it with sudo"
[ $# -eq 1 ] && [ -f "$1" ] || die "usage: putback-flight-tracker.sh copy.sqlite3"
[ -d /var/lib/flight-tracker ] || die "nothing done: this is not the apps' server (Hetzner)"
new="$(readlink -f -- "$1")"
mkdir -m 0700 /root/flight-old 2>/dev/null ||
  die "nothing done: /root/flight-old exists, so a copy was put back before. The database from before that is in there. Move that folder away first if you want to do this again"
mkdir /root/flight-old/failed

undo() {
  trap - EXIT
  systemctl stop flight-tracker || true
  saved=(/root/flight-old/flighttracker.db*)
  if [ ${#saved[@]} -gt 0 ]; then
    now=(/var/lib/flight-tracker/flighttracker.db*)
    [ ${#now[@]} -eq 0 ] || mv -- "${now[@]}" /root/flight-old/failed/
    mv -- "${saved[@]}" /var/lib/flight-tracker/
  fi
  systemctl start flight-tracker || true
  mv /root/flight-old "/root/flight-failed-$(date -u +%Y%m%dT%H%M%S)-$$"
  die "it failed; the database from before is back in place"
}
trap undo EXIT
systemctl stop flight-tracker
files=(/var/lib/flight-tracker/flighttracker.db*)
[ ${#files[@]} -eq 0 ] || mv -- "${files[@]}" /root/flight-old/
install -o flighttracker -g flighttracker -m 0640 "$new" /var/lib/flight-tracker/flighttracker.db
systemctl start flight-tracker
trap - EXIT
rmdir /root/flight-old/failed
echo "Put back. flight-tracker makes its other tables and fetches aircraft again."
echo "The database from before is in /root/flight-old. Delete it when all is well."
