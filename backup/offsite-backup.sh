#!/usr/bin/env bash
#
# Copy what people saved in flight-tracker and dinner-planner off this server.
#
#   offsite-backup.sh             back up both apps (skips one that succeeded in the last 20 h)
#   offsite-backup.sh one APP     back up one app now: flight-tracker or dinner-planner
#   offsite-backup.sh status      how old the last backups are; fails if one is over 36 h
#
# Each backup is one complete file: a copy that was opened and checked, then
# compressed and encrypted, then sent over SSH to the backup server. This server
# holds only the public half of the encryption key, so it cannot read its own
# backups, and an SSH key that can add a file there and nothing else. The backup
# server names the files and removes old ones (receive.sh).
#
# The time of each app's last good backup is in $STATE_DIR/status.json (world
# readable, no personal data). Exits non-zero if either app failed.
#
# Settings come from /etc/offsite-backup/env, which sender.sh writes:
#   AGE_RECIPIENT  the public half of the encryption key
#   TARGET         appbackup@<address of the backup server>

set -euo pipefail
umask 077

CONF_DIR=/etc/offsite-backup
STATE_DIR=/var/lib/offsite-backup
FLIGHT_DB="${FLIGHT_DB:-/var/lib/flight-tracker/flighttracker.db}"
FLIGHT_USER="${FLIGHT_USER:-flighttracker}"
DINNER_BACKUP="${DINNER_BACKUP:-/srv/dinner-planner/deploy/backup.sh}"
MIN_FREE_MB="${MIN_FREE_MB:-2048}" # leave this much for the apps themselves
APPS=(flight-tracker dinner-planner)

# What people saved. Everything else in this database is fetched again, except
# the landing-model training rows, which hold nothing personal and are too big.
# Sign-ins (profile_session) are left out: people sign in again after a restore.
FLIGHT_TABLES=(profile favorite watched_flight)

die() { echo "offsite-backup: $*" >&2; exit 1; }

# A consistent copy of the tables above. .dump reads them in one transaction, so
# the app can keep writing. Run as the app's user, so that no file next to the
# live database ends up owned by root.
copy_flight_tracker() {
  local out="$1" dump="$WORK/dump.sql" table
  runuser -u "$FLIGHT_USER" -- sqlite3 -readonly -bail -cmd '.timeout 10000' \
    "$FLIGHT_DB" ".dump ${FLIGHT_TABLES[*]}" >"$dump"
  # .dump reports a damaged database in its last line, not in its exit code.
  [ "$(tail -n 1 "$dump")" = "COMMIT;" ] || die "the flight-tracker copy is incomplete"
  # The app sets auto_vacuum only on a database it makes itself.
  sqlite3 -bail "$out" "PRAGMA auto_vacuum=INCREMENTAL;" ".read '$dump'"
  for table in "${FLIGHT_TABLES[@]}"; do
    [ "$(sqlite3 "$out" "SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='$table'")" = 1 ] ||
      die "flight-tracker has no table $table"
  done
}

# The app's own script makes and checks the copy. Its own directory, so the daily
# copies on the server are not touched. The time limit is there because SQLite
# starts its copy over whenever the app writes to the database.
copy_dinner_planner() {
  local made
  made="$(BACKUP_DIR="$WORK/dinner" KEEP=1 timeout 15m "$DINNER_BACKUP" </dev/null | tail -n 1)"
  [ -f "$made" ] || die "dinner-planner's backup.sh made no file"
  mv "$made" "$1"
}

# Send file $1 as app $2. The answer comes only once the other side has the whole
# file and its checksum is right. Sending the same file again is harmless.
send() {
  local file="$1" app="$2" sum reply try
  sum="$(sha256sum <"$file" | cut -d' ' -f1)"
  for try in 1 2 3; do
    [ "$try" = 1 ] || sleep "${RETRY_SLEEP:-20}"
    reply="$(timeout 20m ssh -F none -T -a -x -i "$CONF_DIR/ssh_key" \
      -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
      -o UserKnownHostsFile="$CONF_DIR/known_hosts" -o GlobalKnownHostsFile=/dev/null \
      -o ConnectTimeout=30 -o ServerAliveInterval=30 \
      "$TARGET" "put $app $sum" <"$file")" || continue
    [ "$reply" = "stored $sum" ] && return 0
  done
  return 1
}

write_status() {
  local app sep="" tmp="$STATE_DIR/.status.$$"
  {
    printf '{'
    for app in "${APPS[@]}"; do
      [ -s "$STATE_DIR/$app.last" ] || continue
      printf '%s"%s":"%s"' "$sep" "$app" "$(cat "$STATE_DIR/$app.last")"
      sep=","
    done
    printf '}\n'
  } >"$tmp"
  chmod 0644 "$tmp"
  mv "$tmp" "$STATE_DIR/status.json"
}

backup_one() {
  local app="$1" free
  # shellcheck source=/dev/null
  . "$CONF_DIR/env"
  : "${AGE_RECIPIENT:?not set}" "${TARGET:?not set}"
  WORK="$STATE_DIR/work-$app"
  rm -rf "$WORK" # left by a run that was killed
  trap 'rm -rf "$WORK"' EXIT
  mkdir -p "$WORK"

  free="$(df --output=avail -m "$WORK" | tail -n 1)"
  [ "$free" -ge "$MIN_FREE_MB" ] || die "$app: only ${free// /} MB free on the disk, wanted $MIN_FREE_MB"

  case "$app" in
    flight-tracker) copy_flight_tracker "$WORK/copy.sqlite3" ;;
    dinner-planner) copy_dinner_planner "$WORK/copy.sqlite3" ;;
    *) die "unknown app: $app" ;;
  esac
  [ "$(sqlite3 -readonly "$WORK/copy.sqlite3" 'PRAGMA integrity_check')" = ok ] || die "$app: the copy is damaged"

  gzip -c "$WORK/copy.sqlite3" >"$WORK/copy.gz"
  gzip -dc "$WORK/copy.gz" | cmp -s - "$WORK/copy.sqlite3" || die "$app: the compressed copy is damaged"
  age -r "$AGE_RECIPIENT" -o "$WORK/upload" "$WORK/copy.gz"

  send "$WORK/upload" "$app" || die "$app: not sent"

  date -u +%Y-%m-%dT%H:%M:%SZ >"$STATE_DIR/$app.last"
  write_status
  echo "offsite-backup: $app: sent ($(stat -c %s "$WORK/upload") bytes)"
}

backup_all() {
  local app failed=0
  for app in "${APPS[@]}"; do
    if [ -n "$(find "$STATE_DIR/$app.last" -mmin -1200 2>/dev/null)" ]; then
      echo "offsite-backup: $app: already done, skipping"
    # A process of its own, so that one app failing does not stop the other.
    elif ! "$0" one "$app"; then
      echo "offsite-backup: $app: FAILED" >&2
      failed=1
    fi
  done
  return "$failed"
}

status() {
  local app last hours bad=0
  for app in "${APPS[@]}"; do
    if ! last="$(cat "$STATE_DIR/$app.last" 2>/dev/null)"; then
      echo "$app: never backed up"; bad=1; continue
    fi
    hours=$((($(date +%s) - $(date -d "$last" +%s)) / 3600))
    if [ "$hours" -ge 36 ]; then echo "$app: TOO OLD, $hours hours ($last)"; bad=1
    else echo "$app: ok, $hours hours old ($last)"; fi
  done
  return "$bad"
}

case "${1:-all}" in
  all) backup_all ;;
  one) [ $# -eq 2 ] || die "usage: offsite-backup.sh one APP"; backup_one "$2" ;;
  status) status ;;
  *) die "usage: offsite-backup.sh [one APP | status]" ;;
esac
