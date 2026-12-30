#!/usr/bin/env bash
# The whole route on made-up data, both servers played by one throwaway Ubuntu
# machine or container (it installs users, files and an SSH server). Never run it
# on a real server. As root: THROWAWAY=yes ./rehearse.sh
# Stand-ins: systemctl, journalctl and the running flight-tracker (curl), dinner-planner's backup.sh (the real one
# needs Docker), and for one check the ssh that restore.sh calls.
# shellcheck disable=SC2015,SC2016 # "A && B || bad": bad always exits; the stand-ins expand $T themselves
set -euo pipefail
[ "${THROWAWAY:-}" = yes ] || { echo "only on a throwaway machine: THROWAWAY=yes $0" >&2; exit 2; }
[ ! -e /etc/offsite-backup ] && [ ! -e /srv/app-backups ] && [ ! -e /var/lib/flight-tracker ] && [ ! -e /srv/dinner-planner ] &&
  [ ! -e /var/lib/flight-tracker-damaged ] ||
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
# Everything so far happened a day earlier.
a_day_later() {
  local f d t
  for f in "$files"/*/*.age; do
    d="$(basename "$f")"; t="${d:10}"
    mv "$f" "$(dirname "$f")/$(date -u -d "${d:0:10} 1 day ago" +%Y-%m-%d)$t"
  done
  for f in /var/lib/offsite-backup/*.last; do
    [ -s "$f" ] || continue
    read -r d t <"$f"
    echo "$(date -u -d "$d 1 day ago" +%Y-%m-%dT%H:%M:%SZ) $t" >"$f"
  done
}
said() { if grep -qE -- "$1" "$T/out"; then ok "  it says so: ${2:-$1}"; else cat "$T/out" >&2; bad "should say: $1"; fi; }
sums() { find "$files" -name '*.age' -exec sha256sum {} + | sort; }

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
  WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM c WHERE i<50) INSERT INTO recipe SELECT i,'Recipe '||i,randomblob(1000000) FROM c;"
cat >/srv/dinner-planner/deploy/backup.sh <<EOS
#!/bin/sh
[ ! -e "$T/dinner-is-broken" ] && mkdir -p "\$BACKUP_DIR" && cp "$T/dinner.db" "\$BACKUP_DIR/made.bak" && echo "\$BACKUP_DIR/made.bak"
EOS
chmod +x /srv/dinner-planner/deploy/backup.sh

mkdir "$T/bin"
cat >"$T/bin/systemctl" <<'EOS'
#!/bin/sh
case "$*" in
  "start offsite-backup.service") mkdir -p /var/lib/offsite-backup # as StateDirectory= does
    exec /usr/local/sbin/offsite-backup.sh >"$T/journal" 2>&1 ;;
  "enable --now offsite-backup.timer") touch "$T/timer" ;;
  "disable --now offsite-backup.timer") rm -f "$T/timer" ;;
  "is-enabled --quiet offsite-backup.timer") [ -e "$T/timer" ] ;;
  "stop flight-tracker") rm -f "$T/app-up" ;;
  "start flight-tracker") # makes its folder and an empty database if there is none
    if [ ! -d /var/lib/flight-tracker ]; then
      install -d -o flighttracker /var/lib/flight-tracker
      runuser -u flighttracker -- sqlite3 /var/lib/flight-tracker/flighttracker.db <"$T/schema.sql"
    fi
    touch "$T/app-up" ;;
esac
EOS
printf '#!/bin/sh\ncat "$T/journal"\n' >"$T/bin/journalctl"
cat >"$T/bin/curl" <<'EOS'
#!/bin/sh
"$T/step" && [ -e "$T/app-up" ] && echo '{"status":"UP","db":"UP"}'
EOS
# For the put-back: before step number $T/cut, the connection goes or the script is killed.
cat >"$T/step" <<'EOS'
#!/bin/sh
[ -e "$T/cut" ] || exit 0
read -r left how <"$T/cut"
if [ "$left" -gt 1 ]; then echo "$((left - 1)) $how" >"$T/cut"; exit 0; fi
rm "$T/cut"
if [ "$how" = connection ]; then pkill -KILL -x script; sleep 0.1
else pkill -KILL -f 'putback-flight-tracker.sh'; exit 1; fi
EOS
for c in mktemp mv sqlite3 runuser tail; do
  printf '#!/bin/sh\n"$T/step" || exit 1\nexec %s "$@"\n' "$(command -v "$c")" >"$T/bin/$c"
done
chmod +x "$T/step" "$T/bin/"*
export T THROWAWAY
export PATH="$T/bin:$PATH"
mkdir -p /var/lib/offsite-backup /run/sshd
ssh-keygen -A >/dev/null
/usr/sbin/sshd -o PidFile="$T/sshd.pid"
trap 'kill "$(cat "$T/sshd.pid")"' EXIT

# The steps, using the commands the scripts print. Each is pasted twice.
age-keygen -o "$T/key" 2>/dev/null
age-keygen -o "$T/other" 2>/dev/null
public="$(age-keygen -y "$T/key")"
no_ "step 2 with the private key" "PRIVATE key.*make a new pair" ./sender.sh prepare "$(grep AGE-SECRET "$T/key")"
mv /srv/dinner-planner "$T/away"
no_ "step 2 on the wrong server" "nothing done.*for the Hetzner server" ./sender.sh prepare "$public"
mv "$T/away" /srv/dinner-planner
yes_ "step 2, sender prepare" ./sender.sh prepare "$public"
printf '#!/bin/sh\n' >"$T/bin/apt-get" && chmod +x "$T/bin/apt-get" # everything is installed now
yes_ "step 2 again" ./sender.sh prepare "$public"
no_ "a backup before step 4" "not connected" offsite-backup.sh
next="$(grep -o 'receiver.sh install .*' "$T/out" || ./sender.sh prepare | grep -o 'receiver.sh install .*')"
no_ "step 3 on the wrong server" "nothing done.*for the Hostinger server" env -u THROWAWAY bash -c "./$next"
yes_ "step 3, receiver install" bash -c "./$next"
yes_ "step 3 again" bash -c "./$next"
said "set up already"
key="$(sed -n "s/.*connect [^ ]* '\(.*\)'/\1/p" "$T/out")"
no_ "step 4 with a wrong address" "nothing was changed. Not connected yet" ./sender.sh connect nowhere.invalid "ssh-ed25519 AAAAwrong"
[ ! -e "$T/timer" ] || bad "the timer is on without a connection"
touch "$T/dinner-is-broken"
no_ "step 4 while one app cannot be copied" "timer is on, but NOT every app" ./sender.sh connect 127.0.0.1 "$key"
said "dinner-planner: NO BACKUP"
said "flight-tracker: ok"
[ -e "$T/timer" ] || bad "the timer should be on"
rm "$T/dinner-is-broken"
yes_ "step 4, sender connect: first backup of both apps" ./sender.sh connect 127.0.0.1 "$key"
said "dinner-planner: sent, and the backup server has it"
[ "$(count flight-tracker)$(count dinner-planner)" = 11 ] || bad "two files expected"
before="$(sums)"
yes_ "step 4 again" ./sender.sh connect 127.0.0.1 "$key"
said "flight-tracker: nothing new sent; the backup server confirms" "nothing new sent"

# Again later, or with the wrong thing.
yes_ "prepare again, without the key" ./sender.sh prepare
said "still connected to 127.0.0.1. Nothing was sent"
said "timer is on. There is nothing more to do"
yes_ "and the nightly backup still works" offsite-backup.sh
no_ "prepare with another key" "nothing done.*another key" ./sender.sh prepare "$(age-keygen -y "$T/other")"
no_ "connect to a wrong address" "nothing was changed. Still connected to 127.0.0.1" ./sender.sh connect nowhere.invalid "$key"
ssh-keygen -q -t ed25519 -N '' -f "$T/fake"
no_ "connect with a wrong host key" "nothing was changed. Still connected to 127.0.0.1" ./sender.sh connect 127.0.0.1 "$(cut -d' ' -f1,2 "$T/fake.pub")"
yes_ "and after those the backup still works" offsite-backup.sh
[ "$before" = "$(sums)" ] || bad "the copies changed"
ok "all of that left the copies as they were"
no_ "status without sudo" "needs sudo: sudo offsite-backup.sh status" runuser -u flighttracker -- offsite-backup.sh status
no_ "a backup without sudo" "needs sudo" runuser -u flighttracker -- offsite-backup.sh
mv "$(newest flight-tracker)" "$T/gone.age"
yes_ "today's file is gone at the other side" offsite-backup.sh
said "no longer has today's file; making a new one"
said "flight-tracker: sent"
yes_ "status is ok" offsite-backup.sh status

# Restore.
yes_ "flight-tracker restores" ./restore.sh "$(newest flight-tracker)" "$T/key" "$T/f"
for t in profile favorite watched_flight; do
  cmp <(sqlite3 /var/lib/flight-tracker/flighttracker.db "SELECT * FROM $t ORDER BY 1") <(sqlite3 "$T/f/copy.sqlite3" "SELECT * FROM $t ORDER BY 1") || bad "$t differs"
done
[ -z "$(sqlite3 "$T/f/copy.sqlite3" "SELECT name FROM sqlite_schema WHERE name='profile_session'")" ] || bad "sign-ins were copied"
ok "every row is the same, sign-ins left out"
sum="$(sha256sum "$T/f/copy.sqlite3")"
no_ "the same restore pasted twice" "does it exist already" ./restore.sh "$(newest flight-tracker)" "$T/key" "$T/f"
[ "$sum" = "$(sha256sum "$T/f/copy.sqlite3")" ] || bad "the restored copy changed"
yes_ "dinner-planner (50 MB) restores" ./restore.sh "$(newest dinner-planner)" "$T/key" "$T/d"
yes_ "and is the same, byte for byte" cmp "$T/dinner.db" "$T/d/copy.sqlite3"
no_ "another key does not open it" "no identity matched" ./restore.sh "$(newest flight-tracker)" "$T/other" "$T/x"
head -c 300 "$(newest flight-tracker)" >"$T/cut.age"
no_ "a cut-off file is refused" "could not decrypt" ./restore.sh "$T/cut.age" "$T/key" "$T/x"
cp "$T/key" "$T/typed key"; chmod 644 "$T/typed key"
no_ "a key file that others can read" "nothing done.*chmod 600 .*typed" ./restore.sh "$(newest flight-tracker)" "$T/typed key" "$T/x"
fix="$(sed -n 's/.*try again: \(chmod 600 .*\)/\1/p' "$T/out")"
yes_ "the command it prints" bash -c "$fix"
yes_ "and then it opens" ./restore.sh "$(newest flight-tracker)" "$T/typed key" "$T/typed"
mkdir "$T/sshbin"
printf '#!/bin/sh\n[ "$1 $2" = "-n root@backup.example" ] && exec sh -c "$3" </dev/null\n' >"$T/sshbin/ssh"
chmod +x "$T/sshbin/ssh"
PATH="$T/sshbin:$PATH" yes_ "fetching the newest from the backup server" ./restore.sh root@backup.example:flight-tracker "$T/key" "$T/s"
yes_ "gives the same database" cmp "$T/s/copy.sqlite3" "$T/f/copy.sqlite3"

# Large enough once; the rest goes faster with a small one.
sqlite3 "$T/dinner.db" "DELETE FROM recipe WHERE id > 3; VACUUM;"

# A backup made by an attacker. Each must be refused, and nothing may appear.
mkdir "$T/hostile"
hostile() { # hostile WHAT WHY SQL
  sqlite3 "$T/evil.db" "$3"
  gzip -c "$T/evil.db" | age -r "$public" -o "$T/evil.age"
  mv "$T/evil.db" "$T/evil.last.db"
  (cd "$T/hostile" && no_ "hostile: $1" "$2" "$here/restore.sh" "$T/evil.age" "$T/key" out)
  [ -z "$(ls -A "$T/hostile")" ] && [ ! -e "$T/PWNED" ] || bad "a hostile backup left something behind"
  n=$((n + 1))
}
here="$PWD"
hostile "a table name that attaches a new file" "may be an attack" \
  "CREATE TABLE profile(a); CREATE TABLE \"x\"\"; ATTACH '$T/PWNED' AS p; CREATE TABLE p.t(a); --\"(a);"
hostile "a table name with a path" "may be an attack" "CREATE TABLE \"../../PWNED\"(a);"
hostile "a table name with terminal codes" "may be an attack" "CREATE TABLE \"$(printf '\033]0;x\007')\"(a);"
hostile "a view that writes a file" "may be an attack" "CREATE TABLE profile(a); CREATE VIEW favorite AS SELECT writefile('$T/PWNED','x');"
hostile "a virtual table" "may be an attack" "CREATE TABLE profile(a); CREATE VIRTUAL TABLE favorite USING fts5(a);"
# This one is only a row count away from being fine; what matters is that it never runs.
sqlite3 -cmd ".dbconfig defensive off" "$T/evil.db" "PRAGMA writable_schema=ON; CREATE TABLE profile(a); INSERT INTO profile VALUES(1);
  UPDATE sqlite_schema SET sql='CREATE TABLE profile(a CHECK(edit(a,''touch $T/PWNED'')))';" >/dev/null
gzip -c "$T/evil.db" | age -r "$public" -o "$T/evil.age"
./restore.sh "$T/evil.age" "$T/key" "$T/hostile/out" >"$T/out" 2>&1 || true
[ ! -e "$T/PWNED" ] || bad "a program in the backup was run"
ok "hostile: a check that starts a program is never run"
sed 's/^MAX_MB=.*/MAX_MB=1/' restore.sh >"$T/restore-small.sh"
head -c 50000000 /dev/zero | gzip | age -r "$public" -o "$T/bomb.age"
no_ "hostile: a file that unpacks without end" "could not decrypt and unpack|larger than" bash "$T/restore-small.sh" "$T/bomb.age" "$T/key" "$T/x"
[ ! -e "$T/x" ] || bad "a failed restore left a folder"

# Back into flight-tracker, while it runs.
db=/var/lib/flight-tracker/flighttracker.db
as_app() { runuser -u flighttracker -- sqlite3 "$@"; }
as_app "$db" "CREATE TABLE track_end_feature(a); INSERT INTO track_end_feature VALUES('training');"
sqlite3 "$db" .schema >"$T/schema.sql"
copy="$T/f/copy.sqlite3"
lists() { for t in profile favorite watched_flight; do sqlite3 "$1" "SELECT '$t', * FROM $t ORDER BY 1,2,3,4"; done | sha256sum; }
rest() { sqlite3 "$db" "SELECT * FROM track_end_feature" | tr '\n' ' '; }
putback() { ./putback-flight-tracker.sh "$@"; }
# The app writes, and is stopped by a power cut: its -wal and -shm stay behind.
power_cut() {
  runuser -u flighttracker -- sh -c "{ echo \"PRAGMA wal_autocheckpoint=0; INSERT INTO track_end_feature VALUES('later');\"; sleep 1; } | sqlite3 $db & sleep 0.3; pkill -KILL -u flighttracker sqlite3; wait" >/dev/null 2>&1 || true
  [ -s "$db-wal" ] || bad "no -wal left behind to test with"
}
# Since the copy was made, somebody joined, somebody left, and one list changed.
as_app "$db" "DELETE FROM profile WHERE id='p2'; INSERT INTO profile VALUES('p3','google','h3',5,6);
  UPDATE favorite SET data='new'; INSERT OR IGNORE INTO profile_session VALUES('signed in');"
now="$(lists "$db")"; then="$(lists "$copy")"
[ "$now" != "$then" ] || bad "nothing to put back"
touch "$T/app-up"

no_ "put back something else" "nothing done: the copy's table profile is missing" putback "$T/dinner.db"
for flaw in "ALTER TABLE favorite DROP COLUMN data" "ALTER TABLE favorite ADD COLUMN more" "DROP TABLE watched_flight" "DROP TABLE profile" \
  "ALTER TABLE favorite RENAME TO f; CREATE VIEW favorite AS SELECT * FROM f"; do
  cp "$copy" "$T/old.db"; sqlite3 "$T/old.db" "$flaw"
  no_ "put back a copy after: $flaw" "nothing done: the copy's table [a-z_]* is missing or has other columns" putback "$T/old.db"
done
cp "$copy" "$T/old.db"; dd if=/dev/zero of="$T/old.db" bs=1024 seek=4 count=8 conv=notrunc status=none
no_ "put back a damaged copy" "nothing done: the copy is damaged" putback "$T/old.db"
as_app "$db" "CREATE TRIGGER stay AFTER DELETE ON profile_session BEGIN INSERT INTO profile_session VALUES('x'); END"
no_ "not everybody can be signed out" "nothing was changed" putback "$copy"
as_app "$db" "DROP TRIGGER stay"
[ "$now" = "$(lists "$db")" ] && [ "$(as_app "$db" "SELECT count(*) FROM profile_session")" = 2 ] || bad "something was changed"
ok "none of these changed anything"

rm "$T/app-up"
no_ "put back while the app is down: it says so" "put back, but flight-tracker does not say that it is up" putback "$copy"
said "To undo: sudo .*/root/flight-before-.*sqlite3$" "how to undo it"
touch "$T/app-up"
yes_ "put back, once more" putback "$copy"
said "2 accounts.*intact.*is up.*signed out"
undo="$(sed -n 's/.*To undo: sudo //p' "$T/out")"
[ "$then" = "$(lists "$db")" ] && [ "$(rest)" = "training " ] && [ "$(as_app "$db" "SELECT count(*) FROM profile_session")" = 0 ] || bad "not what was expected"
[ "$(stat -c %U "$db"* | sort -u)" = flighttracker ] || bad "a file is not the app's"
ok "the copy's rows, nobody signed in, training data untouched, files the app's"
first="${undo##* }"
as_app "$db" "INSERT INTO profile_session VALUES('signed in')"
yes_ "the undo that the second run prints" bash -c "$undo"
[ "$now" = "$(lists "$db")" ] && [ "$(as_app "$db" "SELECT count(*) FROM profile_session")" = 0 ] || bad "undo"
ok "everything is as it was, and nobody is signed in"

# Cut off before every single step, then the app writes and loses power, then again.
for how in connection kill; do
  for step in {1..60}; do
    putback "$first" >"$T/out" 2>&1 || { cat "$T/out" >&2; bad "start again"; }
    echo "$step $how" >"$T/cut"
    script -qec "./putback-flight-tracker.sh '$copy'" /dev/null </dev/null >/dev/null 2>&1 || true
    if [ -e "$T/cut" ]; then rm "$T/cut"; break; fi # it has no more steps
    while pgrep -f putback-flight-tracker.sh >/dev/null; do sleep 0.1; done
    is="$(lists "$db")"
    [ "$is" = "$now" ] || [ "$is" = "$then" ] || bad "$how at step $step: half done"
    power_cut
    putback "$copy" >"$T/out" 2>&1 || { cat "$T/out" >&2; bad "$how at step $step: putting back again failed"; }
    [ "$(lists "$db")" = "$then" ] && [[ "$(rest)" == "training later "* ]] && [ "$(as_app "$db" 'PRAGMA integrity_check')" = ok ] ||
      bad "$how at step $step: wrong after putting back again"
  done
  [ "$step" -gt 10 ] && [ "$step" -lt 60 ] || bad "only $step steps?"
  ok "$how lost at each of $((step - 1)) steps: all or nothing, and again works"
done
# Killed inside the transaction, with half of it written.
putback "$first" >/dev/null 2>&1
{ echo "BEGIN IMMEDIATE; DELETE FROM profile; PRAGMA cache_size=1;"; for i in {1..3000}; do echo "INSERT INTO profile VALUES('half$i','x','$i',1,1);"; done; sleep 2; } |
  runuser -u flighttracker -- sqlite3 "$db" >/dev/null 2>&1 &
sleep 1; pkill -KILL -u flighttracker sqlite3; wait $! 2>/dev/null || true
[ "$(lists "$db")" = "$now" ] && [ "$(as_app "$db" 'PRAGMA integrity_check')" = ok ] || bad "half a transaction is visible"
yes_ "killed inside the transaction: nothing of it is there, and again works" putback "$copy"

# Healthy, but it cannot be checked: never the advice to move it.
chown root "$db"; chmod 600 "$db"
no_ "the database in use has the wrong owner" "could not check the database in use. That does not mean it is damaged" putback "$copy"
if grep -q 'mv -T' "$T/out"; then bad "it says to move a healthy database"; fi
chown flighttracker "$db"
for error in "Error: database or disk is full (13)" "Error: database is locked (5)" ""; do
  mv "$T/bin/runuser" "$T/runuser"
  printf '#!/bin/sh\necho "%s" >&2\n[ -z "%s" ]\n' "$error" "$error" >"$T/bin/runuser"; chmod +x "$T/bin/runuser"
  no_ "sqlite says: ${error:-nothing at all, and that all is well}" "could not check the database in use.*" putback "$copy"
  mv "$T/runuser" "$T/bin/runuser"
  if grep -q 'mv -T' "$T/out"; then bad "it says to move a healthy database"; fi
done
yes_ "and then it works again" putback "$copy"
# A disk that is really full.
is="$(lists "$db")"
mkdir "$T/full" && mount -t tmpfs -o size=64k,mode=1777 tmpfs "$T/full"
head -c 1000000 /dev/zero >"$T/full/filler" 2>/dev/null || true
no_ "the disk is full" "nothing was changed|nothing done" env TMPDIR="$T/full" ./putback-flight-tracker.sh "$first"
umount "$T/full"
if grep -q 'mv -T\|is damaged' "$T/out"; then cat "$T/out" >&2; bad "it calls a healthy database damaged"; fi
[ "$is" = "$(lists "$db")" ] || bad "something was changed"
# Many saved files.
for i in {1..400}; do : >"/root/flight-before-$(date -u +%Y%m%dT%H%M%S)-many$i.sqlite3"; done
yes_ "put back with hundreds of saved files" putback "$copy"
said "To undo: sudo "
rm -f /root/flight-before-*-many*

# The database in use is damaged: the command it prints, twice, then again.
dd if=/dev/zero of="$db" bs=1024 seek=4 count=40 conv=notrunc status=none
no_ "the database in use is damaged" "nothing done: the database in use is damaged" putback "$copy"
sed -n 's/^sudo //; s/ sudo / /gp' "$T/out" | tail -n 1 >"$T/fresh.sh"
grep -q '^systemctl stop.*mv -T.*systemctl start flight-tracker$' "$T/fresh.sh" || bad "no command to start afresh"
yes_ "start afresh with the command it prints" bash "$T/fresh.sh"
yes_ "pasted twice" bash "$T/fresh.sh"
[ -e /var/lib/flight-tracker-damaged/flighttracker.db ] && [ ! -e /var/lib/flight-tracker/flight-tracker ] || bad "the damaged one was not kept"
yes_ "put back on the new database" putback "$copy"
[ "$(lists "$db")" = "$then" ] || bad "not the copy's rows"

# What a hacked apps' server can do with its key.
as_sender() { ssh -F none -T -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts "$@"; }
before="$(sums)"
zeros="$(printf '0%.0s' {1..64})"
for c in "ls" "rm -rf $files" "put ../x $zeros" "have ../x $zeros" "put flight-tracker \$(id)" "sh"; do
  no_ "refused: ${c:0:40}" "only backups are accepted" as_sender appbackup@127.0.0.1 "$c" </dev/null
done
no_ "refused: a shell" "only backups are accepted" as_sender appbackup@127.0.0.1 </dev/null
no_ "refused: sftp" "only backups|message too long|closed" sftp -F none -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts appbackup@127.0.0.1:/etc/hostname "$T/x"
no_ "refused: port forwarding" "prohibited|open failed" timeout 10 ssh -F none -i /etc/offsite-backup/ssh_key -o BatchMode=yes -o UserKnownHostsFile=/etc/offsite-backup/known_hosts -W 127.0.0.1:22 appbackup@127.0.0.1 </dev/null
yes_ "a second file the same day" as_sender appbackup@127.0.0.1 "put flight-tracker $(sha256sum <"$T/cut.age" | cut -d' ' -f1)" <"$T/cut.age"
said "^today$" "not stored, there is one from today"
f="$(newest flight-tracker)"
yes_ "the same file sent twice" as_sender appbackup@127.0.0.1 "put flight-tracker $(sha256sum <"$f" | cut -d' ' -f1)" <"$f"
said "^stored" "it is there"
[ "$before" = "$(sums)" ] || bad "the old copies changed"
a_day_later
before="$(sums)"
no_ "refused: a file that is not encrypted" "not an encrypted file" as_sender appbackup@127.0.0.1 "put flight-tracker $(printf junk | sha256sum | cut -d' ' -f1)" < <(printf junk)
no_ "refused: a cut-off transfer" "not what was sent" as_sender appbackup@127.0.0.1 "put flight-tracker $(sha256sum <"$T/key" | cut -d' ' -f1)" < <(head -c 20 "$T/key")
[ "$before" = "$(sums)" ] || bad "the old copies changed"
ok "after all that the old copies are unchanged"
no_ "the backup user cannot change its own limits" "[Pp]ermission denied|cannot create" runuser -u appbackup -- sh -c 'echo x >>/srv/app-backups/.ssh/authorized_keys'
# Shorter limit, so that the check does not take five minutes.
sed -i 's/timeout 5m head/timeout 5s head/' /usr/local/sbin/backup-receive
sleep 60 | as_sender appbackup@127.0.0.1 "put flight-tracker $zeros" >/dev/null 2>&1 &
sleep 1
yes_ "a transfer that hangs does not stop the real backup" offsite-backup.sh one flight-tracker
said "flight-tracker: sent"
yes_ "a new version on the backup server" ./receiver.sh install
grep -q 'timeout 5m head' /usr/local/sbin/backup-receive || bad "the new version is not in use"

# Fourteen are kept.
first="$(basename "$(newest flight-tracker)")"; first="${first:10}"
while [ "$(count flight-tracker)" -lt 14 ]; do a_day_later; sleep 1; offsite-backup.sh one flight-tracker >/dev/null; done
[ -n "$(find "$files/flight-tracker" -name "*$first")" ] || bad "14 with the first expected"
for _ in 1 2; do a_day_later; sleep 1; offsite-backup.sh one flight-tracker >/dev/null; done
[ "$(count flight-tracker)" = 14 ] || bad "14 expected"
[ -z "$(find "$files/flight-tracker" -name "*$first")" ] || bad "the first should be gone"
ok "the newest 14 are kept, the oldest goes"

# A backup that succeeded only yesterday evening does not make tonight's skip.
a_day_later
for f in /var/lib/offsite-backup/*.last; do sed -i "s/^\S*/$(date -u -d yesterday +%Y-%m-%d)T23:59:00Z/" "$f"; done
yes_ "after a late backup, the next night runs all the same" offsite-backup.sh
said "flight-tracker: sent"
said "dinner-planner: sent"

# Bad nights: nothing is sent and the status goes stale.
a_day_later
last="$(newest dinner-planner)"
cp "$T/dinner.db" "$T/good.db"
dd if=/dev/zero of="$T/dinner.db" bs=4096 seek=5 count=20 conv=notrunc status=none
no_ "a damaged database is not sent" "damaged|malformed" offsite-backup.sh
[ "$(newest dinner-planner)" = "$last" ] || bad "a damaged copy arrived"
mv "$T/good.db" "$T/dinner.db"
sed -i "s/^\S*/$(date -u -d '37 hours ago' +%Y-%m-%dT%H:%M:%SZ)/" /var/lib/offsite-backup/dinner-planner.last
no_ "status fails at 37 hours" "TOO OLD, 37" offsite-backup.sh status
cp /etc/offsite-backup/known_hosts "$T/kh"
echo "127.0.0.1 $(cut -d' ' -f1,2 "$T/fake.pub")" >/etc/offsite-backup/known_hosts
no_ "a server with another host key gets nothing" "[Hh]ost key" offsite-backup.sh
cp "$T/kh" /etc/offsite-backup/known_hosts
yes_ "the next run catches up" offsite-backup.sh
yes_ "and status is ok again" offsite-backup.sh status

# Undo, twice, and set up again the same day.
yes_ "sender remove" ./sender.sh remove
yes_ "sender remove again" ./sender.sh remove
[ ! -e /etc/offsite-backup ] && [ ! -e /usr/local/sbin/offsite-backup.sh ] && [ ! -e "$T/timer" ] || bad "remove"
yes_ "set up again: prepare" ./sender.sh prepare "$public"
next="$(grep -o 'receiver.sh install .*' "$T/out")"
no_ "set up again: the backup server still has the old key" "nothing done.*receiver.sh remove" bash -c "./$next"
before="$(sums)"
yes_ "receiver remove" ./receiver.sh remove
yes_ "receiver remove again" ./receiver.sh remove
[ "$before" = "$(sums)" ] && ! id appbackup >/dev/null 2>&1 || bad "remove"
useradd --system somebody-else # takes the user number that became free
yes_ "set up again: install" bash -c "./$next"
no_ "set up again the same day: connected, but it does not call that a good backup" "timer is on, but NOT every app" ./sender.sh connect 127.0.0.1 "$key"
said "flight-tracker: NOT sent: the backup server already has a file from today"
[ -e "$T/timer" ] || bad "the timer should be on"
a_day_later
yes_ "and the next night is a good one" offsite-backup.sh
yes_ "with status ok" offsite-backup.sh status
echo "all $n passed"
