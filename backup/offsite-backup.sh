#!/usr/bin/env bash
#
# Copy what people saved in flight-tracker and dinner-planner off this server.
#
#   offsite-backup.sh             back up both apps. One already sent today (UTC) is not
#                                 sent again, but the backup server must confirm it has it
#   offsite-backup.sh reach       can the backup server be reached? Sends nothing
#   offsite-backup.sh status      how old the last backups are; fails if one is over 36 h
#
# Each backup is one complete file: a copy that was opened and checked, then
# compressed and encrypted, then sent over SSH to the backup server. This server
# holds only the public half of the encryption key, so it cannot read its own
# backups, and an SSH key that can add a file there and nothing else. The backup
# server names the files and removes old ones (receive.sh).
#
# The time of each app's last good backup is in $STATE_DIR/status.json (world
# readable, no personal data): written only once the backup server has said that it
# has the whole file. Exits non-zero if either app failed. Run it as root.
#
# Settings come from /etc/offsite-backup/env, which sender.sh writes:
#   AGE_RECIPIENT  the public half of the encryption key
#   TARGET         appbackup@<address of the backup server>

set -euo pipefail
umask 077

CONF_DIR="${CONF_DIR:-/etc/offsite-backup}" # sender.sh tries new settings this way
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
# live database ends up owned by root. As root, only sqlite3's safe mode touches
# what the app wrote.
copy_flight_tracker() {
  local out="$1" dump="$WORK/dump.sql" table
  runuser -u "$FLIGHT_USER" -- sqlite3 -readonly -bail -cmd '.timeout 10000' \
    "$FLIGHT_DB" ".dump ${FLIGHT_TABLES[*]}" >"$dump"
  # .dump reports a damaged database in its last line, not in its exit code.
  [ "$(tail -n 1 "$dump")" = "COMMIT;" ] || die "the flight-tracker copy is incomplete"
  # The app sets auto_vacuum only on a database it makes itself.
  sqlite3 -batch -bail -safe -cmd "PRAGMA auto_vacuum=INCREMENTAL;" "$out" <"$dump"
  for table in "${FLIGHT_TABLES[@]}"; do
    [ "$(sqlite3 -safe -readonly "$out" "SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='$table'")" = 1 ] ||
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

load_settings() {
  [ -f "$CONF_DIR/env" ] || die "not set up: run sender.sh prepare first"
  # shellcheck source=/dev/null
  . "$CONF_DIR/env"
  [ -n "${AGE_RECIPIENT:-}" ] || die "not set up: run sender.sh prepare first"
  [ -n "${TARGET:-}" ] || die "not connected to a backup server yet: run sender.sh connect"
}

# One request to the backup server (receive.sh); prints its answer.
ask() {
  timeout 12m ssh -F none -T -a -x -i "$CONF_DIR/ssh_key" \
    -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile="$CONF_DIR/known_hosts" -o GlobalKnownHostsFile=/dev/null \
    -o ConnectTimeout=30 -o ServerAliveInterval=30 "$TARGET" "$1"
}

# Is the file with checksum $2 the newest one of app $1 there? 0 yes, 1 no, 2 no answer.
there() {
  local reply
  reply="$(ask "have $1 $2" </dev/null)" || return 2
  case "$reply" in
    "stored $2") return 0 ;;
    none) return 1 ;;
    *) return 2 ;;
  esac
}

reach() {
  local app answer
  for app in "${APPS[@]}"; do
    answer=0
    there "$app" "$(printf '0%.0s' {1..64})" || answer=$?
    [ "$answer" -le 1 ] || die "no proper answer from $TARGET"
  done
}

# Send file $1 as app $2 with checksum $3. The answer comes only once the other side
# has the whole file and its checksum is right. Sending the same file again is
# harmless. 0 it is there, 3 there is another file from today already, 1 failed.
send() {
  local reply try
  for try in 1 2 3; do
    [ "$try" = 1 ] || sleep "${RETRY_SLEEP:-20}"
    reply="$(ask "put $2 $3" <"$1")" || continue
    [ "$reply" != "stored $3" ] || return 0
    [ "$reply" != today ] || return 3
  done
  return 1
}

write_status() {
  local app sep="" tmp="$STATE_DIR/.status.$$"
  {
    printf '{'
    for app in "${APPS[@]}"; do
      [ -s "$STATE_DIR/$app.last" ] || continue
      printf '%s"%s":"%s"' "$sep" "$app" "$(cut -d' ' -f1 "$STATE_DIR/$app.last")"
      sep=","
    done
    printf '}\n'
  } >"$tmp"
  chmod 0644 "$tmp"
  mv "$tmp" "$STATE_DIR/status.json"
}

backup_one() {
  local app="$1" free sum sent=0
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
  [ "$(sqlite3 -safe -readonly "$WORK/copy.sqlite3" 'PRAGMA integrity_check')" = ok ] || die "$app: the copy is damaged"

  gzip -c "$WORK/copy.sqlite3" >"$WORK/copy.gz"
  gzip -dc "$WORK/copy.gz" | cmp -s - "$WORK/copy.sqlite3" || die "$app: the compressed copy is damaged"
  age -r "$AGE_RECIPIENT" -o "$WORK/upload" "$WORK/copy.gz"

  sum="$(sha256sum <"$WORK/upload" | cut -d' ' -f1)"
  send "$WORK/upload" "$app" "$sum" || sent=$?
  if [ "$sent" = 3 ]; then
    echo "offsite-backup: $app: NOT sent: the backup server already has a file from today that this server has no record of. The next one can go tomorrow (UTC)"
    return
  fi
  [ "$sent" = 0 ] || die "$app: not sent"

  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $sum" >"$STATE_DIR/$app.new"
  mv "$STATE_DIR/$app.new" "$STATE_DIR/$app.last"
  write_status
  echo "offsite-backup: $app: sent, and the backup server has it ($(stat -c %s "$WORK/upload") bytes)"
}

backup_all() {
  local app last sum answer failed=0
  for app in "${APPS[@]}"; do
    last="" sum=""
    [ ! -s "$STATE_DIR/$app.last" ] || read -r last sum <"$STATE_DIR/$app.last"
    if [[ -n "$sum" && "$last" == "$(date -u +%Y-%m-%d)T"* ]]; then
      answer=0
      there "$app" "$sum" || answer=$?
      if [ "$answer" = 0 ]; then
        echo "offsite-backup: $app: nothing new sent; the backup server confirms today's file ($last)"
        continue
      elif [ "$answer" = 2 ]; then
        echo "offsite-backup: $app: FAILED, the backup server did not answer" >&2
        failed=1
        continue
      fi
      echo "offsite-backup: $app: the backup server no longer has today's file; making a new one"
      : >"$STATE_DIR/$app.last" # empty: no backup we can vouch for
      write_status
    fi
    # A process of its own, so that one app failing does not stop the other.
    if ! "$0" one "$app"; then
      echo "offsite-backup: $app: FAILED" >&2
      failed=1
    fi
  done
  return "$failed"
}

status() {
  local app last hours bad=0
  for app in "${APPS[@]}"; do
    last=""
    [ ! -s "$STATE_DIR/$app.last" ] || read -r last _ <"$STATE_DIR/$app.last"
    if [ -z "$last" ]; then
      echo "$app: NO BACKUP that the backup server has confirmed"; bad=1; continue
    fi
    hours=$((($(date +%s) - $(date -d "$last" +%s)) / 3600))
    if [ "$hours" -ge 36 ]; then echo "$app: TOO OLD, $hours hours ($last)"; bad=1
    else echo "$app: ok, $hours hours old ($last)"; fi
  done
  return "$bad"
}

[ "$(id -u)" = 0 ] || die "this needs sudo: sudo offsite-backup.sh ${1:-}"
case "${1:-all}" in
  all)
    load_settings
    exec 9>"$STATE_DIR/.lock" # one run at a time
    flock -n 9 || { echo "offsite-backup: waiting for the run that is going on"; flock -w 7200 9 || die "it did not end"; }
    backup_all
    ;;
  one) # only backup_all calls this
    [ $# -eq 2 ] || die "usage: offsite-backup.sh [reach | status]"
    load_settings
    backup_one "$2"
    ;;
  reach) load_settings; reach ;;
  status) status ;;
  *) die "usage: offsite-backup.sh [reach | status]" ;;
esac
