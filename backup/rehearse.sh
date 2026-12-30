#!/usr/bin/env bash
# The whole route on made-up data, both servers played by one throwaway Ubuntu
# machine or container (it installs users, files and an SSH server). Never run it
# on a real server. As root: THROWAWAY=yes ./rehearse.sh
# Stand-ins: systemctl, and dinner-planner's backup.sh (the real one needs Docker).
# shellcheck disable=SC2015 # "A && B || bad": bad always exits
set -euo pipefail
[ "${THROWAWAY:-}" = yes ] || { echo "only on a throwaway machine: THROWAWAY=yes $0" >&2; exit 2; }
[ ! -e /etc/offsite-backup ] && [ ! -e /srv/app-backups ] && [ ! -e /var/lib/flight-tracker ] && [ ! -e /srv/dinner-planner ] ||
  { echo "something real or left over is here; not touching it" >&2; exit 2; }
cd "$(dirname "$(readlink -f "$0")")"
command -v sshd sqlite3 age >/dev/null
T="$(mktemp -d)"
export RETRY_SLEEP=0
files=/srv/app-backups/files
n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
bad() { echo "NOT OK - $1" >&2; exit 1; }
yes_() { local what="$1"; shift; if "$@" >"$T/out" 2>&1; then ok "$what"; else cat "$T/out" >&2; bad "$what"; fi; }
# Must fail, and for the reason given.
no_() {
  local what="$1" why="$2"; shift 2
  if "$@" >"$T/out" 2>&1 || ! grep -qE "$why" "$T/out"; then cat "$T/out" >&2; bad "$what"; else ok "$what"; fi
}
count() { find "$files/$1" -name '*.age' | wc -l; }
newest() { find "$files/$1" -name '*.age' | sort | tail -n 1; }
older() { find "$files" -name '*.age' -exec touch -d '21 hours ago' {} +; }
backup() { offsite-backup.sh one "$1"; }

# Made-up apps.
useradd --system flighttracker
install -d -o flighttracker /var/lib/flight-tracker
runuser -u flighttracker -- sqlite3 /var/lib/flight-tracker/flighttracker.db "PRAGMA journal_mode=WAL;
  CREATE TABLE profile(id TEXT PRIMARY KEY, provider TEXT NOT NULL, subject_hash TEXT NOT NULL, created_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL);
  CREATE UNIQUE INDEX uq_profile_identity ON profile(provider, subject_hash);
  CREATE TABLE favorite(profile_id TEXT NOT NULL, kind TEXT NOT NULL, item_key TEXT NOT NULL, data TEXT NOT NULL, updated_at INTEGER NOT NULL, PRIMARY KEY(profile_id, kind, item_key));
  CREATE TABLE watched_flight(profile_id TEXT NOT NULL, flight_number TEXT NOT NULL, flight_date TEXT NOT NULL, airport TEXT NOT NULL, label TEXT, updated_at INTEGER NOT NULL);
  CREATE TABLE profile_session(id_hash TEXT PRIMARY KEY);
  INSERT INTO profile VALUES('p1','google','h1',1,2),('p2','github','h2',1,2);
  INSERT INTO favorite VALUES('p1','route','ARN-LHR','{\"note\":\"åäö ''quoted''\"}',3);
  INSERT INTO watched_flight VALUES('p2','SK1','2027-01-01','ARN',NULL,4);
  INSERT INTO profile_session VALUES('secret');" >/dev/null
mkdir -p /srv/dinner-planner/deploy
sqlite3 "$T/dinner.db" "CREATE TABLE recipe(id INTEGER PRIMARY KEY, title TEXT, photo BLOB);
  WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<200) INSERT INTO recipe SELECT i,'Recipe '||i,randomblob(1000000) FROM c;"
cat >/srv/dinner-planner/deploy/backup.sh <<EOS
#!/bin/sh
mkdir -p "\$BACKUP_DIR" && cp "$T/dinner.db" "\$BACKUP_DIR/made.bak" && echo "\$BACKUP_DIR/made.bak"
EOS
chmod +x /srv/dinner-planner/deploy/backup.sh

mkdir "$T/bin"
cat >"$T/bin/systemctl" <<'EOS'
#!/bin/sh
[ "$*" != "start offsite-backup.service" ] || exec /usr/local/sbin/offsite-backup.sh
EOS
chmod +x "$T/bin/systemctl"
export PATH="$T/bin:$PATH"
mkdir -p /var/lib/offsite-backup /run/sshd
ssh-keygen -A >/dev/null
/usr/sbin/sshd -o PidFile="$T/sshd.pid"
trap 'kill "$(cat "$T/sshd.pid")"' EXIT

# The three steps, using the commands the scripts print.
age-keygen -o "$T/key" 2>/dev/null
yes_ "step 2, sender prepare" ./sender.sh prepare "$(age-keygen -y "$T/key")"
next="$(grep -o 'receiver.sh install .*' "$T/out")"
yes_ "step 3, receiver install" bash -c "./$next"
key="$(sed -n "s/.*connect [^ ]* '\(.*\)'/\1/p" "$T/out")"
yes_ "step 4, sender connect: first backup of both apps" ./sender.sh connect 127.0.0.1 "$key"
[ "$(count flight-tracker)$(count dinner-planner)" = 11 ] || bad "two files expected"
yes_ "status is ok" offsite-backup.sh status

# Restore.
yes_ "flight-tracker restores" ./restore.sh "$(newest flight-tracker)" "$T/key" "$T/f.db"
for t in profile favorite watched_flight; do
  cmp <(sqlite3 /var/lib/flight-tracker/flighttracker.db "SELECT * FROM $t ORDER BY 1") <(sqlite3 "$T/f.db" "SELECT * FROM $t ORDER BY 1") || bad "$t differs"
done
[ -z "$(sqlite3 "$T/f.db" "SELECT name FROM sqlite_schema WHERE name='profile_session'")" ] || bad "sign-ins were copied"
ok "every row is the same, sign-ins left out"
yes_ "dinner-planner (200 MB) restores" ./restore.sh "$(newest dinner-planner)" "$T/key" "$T/d.db"
yes_ "and is the same, byte for byte" cmp "$T/dinner.db" "$T/d.db"
age-keygen -o "$T/other" 2>/dev/null
no_ "another key does not open it" "no identity matched" ./restore.sh "$(newest flight-tracker)" "$T/other" "$T/x.db"
head -c 300 "$(newest flight-tracker)" >"$T/cut.age"
no_ "a cut-off file is refused" "unexpected|EOF|damaged|failed" ./restore.sh "$T/cut.age" "$T/key" "$T/x.db"
[ ! -e "$T/x.db" ] || bad "a failed restore left a file"

# What a hacked apps' server can do with its key.
as_sender() { ssh -F none -T -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts "$@"; }
before="$(find "$files" -name '*.age' -exec sha256sum {} + | sort)"
for c in "ls" "rm -rf $files" "put ../x $(printf '0%.0s' {1..64})" "put flight-tracker \$(id)" "sh"; do
  no_ "refused: ${c:0:40}" "only backups are accepted" as_sender appbackup@127.0.0.1 "$c" </dev/null
done
no_ "refused: a shell" "only backups are accepted" as_sender appbackup@127.0.0.1 </dev/null
no_ "refused: sftp" "only backups|message too long|closed" sftp -F none -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts appbackup@127.0.0.1:/etc/hostname "$T/x"
no_ "refused: port forwarding" "prohibited|open failed" timeout 10 ssh -F none -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts -W 127.0.0.1:22 appbackup@127.0.0.1 </dev/null
no_ "refused: a second file the same day" "already a copy" backup flight-tracker
older
s="$(printf junk | sha256sum | cut -d' ' -f1)"
no_ "refused: a file that is not encrypted" "not an encrypted file" as_sender appbackup@127.0.0.1 "put flight-tracker $s" < <(printf junk)
no_ "refused: a cut-off transfer" "not what was sent" as_sender appbackup@127.0.0.1 "put flight-tracker $(sha256sum <"$T/key" | cut -d' ' -f1)" < <(head -c 20 "$T/key")
[ "$before" = "$(find "$files" -name '*.age' -exec sha256sum {} + | sort)" ] || bad "the old copies changed"
ok "after all that the old copies are unchanged"
f="$(newest flight-tracker)"
yes_ "the same file sent twice counts once" as_sender appbackup@127.0.0.1 "put flight-tracker $(sha256sum <"$f" | cut -d' ' -f1)" <"$f"
no_ "the backup user cannot change its own limits" "[Pp]ermission denied|cannot create" runuser -u appbackup -- sh -c 'echo x >>/srv/app-backups/.ssh/authorized_keys'

# Fourteen are kept.
first="$(newest flight-tracker)"
for _ in {1..13}; do older; sleep 1; backup flight-tracker >/dev/null; done
[ "$(count flight-tracker)" = 14 ] && [ -e "$first" ] || bad "14 with the first expected"
older; sleep 1; backup flight-tracker >/dev/null
[ "$(count flight-tracker)" = 14 ] && [ ! -e "$first" ] || bad "14 without the first expected"
ok "the newest 14 are kept, the oldest goes"

# Bad nights: nothing is sent and the status goes stale.
older
last="$(newest dinner-planner)"
cp "$T/dinner.db" "$T/good.db"
printf 'garbage garbage' | dd of="$T/dinner.db" bs=1 seek=8192 conv=notrunc status=none
dd if=/dev/zero of="$T/dinner.db" bs=4096 seek=1 count=3 conv=notrunc status=none
no_ "a damaged database is not sent" "damaged|malformed" backup dinner-planner
[ "$(newest dinner-planner)" = "$last" ] || bad "a damaged copy arrived"
mv "$T/good.db" "$T/dinner.db"
date -u -d '37 hours ago' +%Y-%m-%dT%H:%M:%SZ >/var/lib/offsite-backup/dinner-planner.last
touch -d '37 hours ago' /var/lib/offsite-backup/dinner-planner.last
no_ "status fails at 37 hours" "TOO OLD, 37" offsite-backup.sh status
cp /etc/offsite-backup/known_hosts "$T/kh"
echo "127.0.0.1 $(ssh-keygen -q -t ed25519 -N '' -f "$T/fake" && cut -d' ' -f1,2 "$T/fake.pub")" >/etc/offsite-backup/known_hosts
no_ "a server with another host key gets nothing" "[Hh]ost key" backup dinner-planner
cp "$T/kh" /etc/offsite-backup/known_hosts
yes_ "the next run catches up" offsite-backup.sh
yes_ "and status is ok again" offsite-backup.sh status

# Undo.
yes_ "receiver remove" ./receiver.sh remove
[ "$(count flight-tracker)" = 14 ] && ! id appbackup >/dev/null 2>&1 || bad "remove"
yes_ "sender remove" ./sender.sh remove
[ ! -e /etc/offsite-backup ] && [ ! -e /usr/local/sbin/offsite-backup.sh ] || bad "remove"
echo "all $n passed"
