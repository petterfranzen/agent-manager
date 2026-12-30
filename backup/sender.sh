#!/usr/bin/env bash
# The apps' server (Hetzner), as root:
#   sender.sh prepare AGE-PUBLIC-KEY      install, and make this server's SSH key
#   sender.sh connect ADDRESS 'HOST-KEY'  trust the backup server, back up, start the timer
#   sender.sh remove                      undo both (copies already sent stay)
# prepare and receiver.sh each print the command to run next, filled in.
# Both can be run again: prepare (then without the key) puts a new version of the
# scripts in use, and connect replaces a working connection only with one that answers.
# shellcheck disable=SC2015 # "A && B || die": die always exits
set -euo pipefail
umask 077
conf=/etc/offsite-backup
script=/usr/local/sbin/offsite-backup.sh
die() { echo "sender: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run it with sudo"
cd "$(dirname "$(readlink -f "$0")")"
setting() { [ ! -f "$conf/env" ] || sed -n "s/^$1=//p" "$conf/env"; }
here() {
  [ -d /var/lib/flight-tracker ] && [ -d /srv/dinner-planner ] ||
    die "nothing done: the apps are not on this server. This command is for the Hetzner server"
}

case "${1:-}" in
  prepare)
    here
    used="$(setting AGE_RECIPIENT)" target="$(setting TARGET)"
    key="${2:-$used}"
    [ $# -le 2 ] && [ -n "$key" ] || die "usage: sender.sh prepare AGE-PUBLIC-KEY"
    [[ "$key" != *AGE-SECRET-KEY* ]] ||
      die "nothing done: that is the PRIVATE key. It is now in this server's history, so make a new pair with age-keygen, and use the part that starts with age1"
    [[ "$key" =~ ^age1[a-z0-9]{58}$ ]] || die "nothing done: that is not an age public key (it starts with age1)"
    [ -z "$used" ] || [ "$used" = "$key" ] ||
      die "nothing done: this server already encrypts with another key, $used. To change it: sender.sh remove, then prepare and connect again. Keep the old private key as long as you keep copies made with it"
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends age sqlite3 openssh-client >/dev/null
    age -r "$key" </dev/null >/dev/null || die "nothing done: age does not accept that key"
    install -d -m 0700 "$conf"
    [ -n "$used" ] || echo "AGE_RECIPIENT=$key" >"$conf/env"
    [ -f "$conf/ssh_key" ] || ssh-keygen -q -t ed25519 -N '' -C offsite-backup -f "$conf/ssh_key"
    install -m 0755 offsite-backup.sh "$script"
    install -m 0644 offsite-backup.service offsite-backup.timer /etc/systemd/system/
    systemctl daemon-reload
    if [ -n "$target" ]; then
      echo "The scripts are up to date and still connected to ${target#*@}. Nothing was sent; the next nightly backup uses them."
      if systemctl is-enabled --quiet offsite-backup.timer; then echo "The nightly timer is on. There is nothing more to do."
      else echo "The nightly timer is OFF. Turn it on: sudo systemctl enable --now offsite-backup.timer"; fi
      printf '\nOnly if the Hostinger server was set up anew, run this there:\n\n'
    else
      printf '\nReady. Now run this on the Hostinger server:\n\n'
    fi
    printf "sudo %s/receiver.sh install '%s'\n" "$PWD" "$(cut -d' ' -f1,2 "$conf/ssh_key.pub")"
    ;;
  connect)
    here
    [ $# -eq 3 ] || die "usage: sender.sh connect ADDRESS 'HOST-KEY'"
    [ -n "$(setting AGE_RECIPIENT)" ] && [ -f "$conf/ssh_key" ] && [ -x "$script" ] || die "nothing done: run prepare first"
    [[ "$2" =~ ^[A-Za-z0-9.:-]+$ && "$2" != -* ]] || die "nothing done: that is not an address"
    [[ "$3" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || die "nothing done: that is not a host key (it starts with ssh-ed25519)"
    target="$(setting TARGET)"
    # Try the new settings beside the old ones.
    rm -rf /etc/offsite-backup/new
    trap 'rm -rf /etc/offsite-backup/new' EXIT
    mkdir "$conf/new"
    cp "$conf/ssh_key" "$conf/new/ssh_key"
    echo "$2 $3" >"$conf/new/known_hosts"
    printf 'AGE_RECIPIENT=%s\nTARGET=appbackup@%s\n' "$(setting AGE_RECIPIENT)" "$2" >"$conf/new/env"
    still="Not connected yet."
    [ -z "$target" ] || still="Still connected to ${target#*@}."
    CONF_DIR="$conf/new" "$script" reach || die "$2 did not answer as the backup server, so nothing was changed. $still"
    mv "$conf/new/known_hosts" "$conf/known_hosts"
    mv "$conf/new/env" "$conf/env"
    echo "Connected to $2. Backing up now; this can take a few minutes."
    systemctl enable --now offsite-backup.timer
    since="$(date '+%Y-%m-%d %H:%M:%S')" result=0
    systemctl start offsite-backup.service || result=1
    journalctl -u offsite-backup --since "$since" -o cat --no-pager 2>/dev/null | grep '^offsite-backup:' || true
    echo
    "$script" status || result=1
    [ "$result" = 0 ] || die "connected, and the nightly timer is on, but NOT every app has a good backup now: see above. Show it to Claude"
    echo "The nightly timer is on."
    ;;
  remove)
    systemctl disable --now offsite-backup.timer 2>/dev/null || true
    systemctl stop offsite-backup.service 2>/dev/null || true
    rm -rf /etc/offsite-backup /var/lib/offsite-backup
    rm -f /usr/local/sbin/offsite-backup.sh /etc/systemd/system/offsite-backup.service /etc/systemd/system/offsite-backup.timer
    systemctl daemon-reload
    echo "Removed: this server makes no more off-server backups. The apps and the copies already sent are untouched."
    ;;
  *) die "usage: sender.sh prepare|connect|remove" ;;
esac
