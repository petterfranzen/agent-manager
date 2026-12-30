#!/usr/bin/env bash
# The apps' server (Hetzner), as root:
#   sender.sh prepare AGE-PUBLIC-KEY      install, and make this server's SSH key
#   sender.sh connect ADDRESS 'HOST-KEY'  trust the backup server, back up, start the timer
#   sender.sh remove                      undo both (copies already sent stay)
# prepare and receiver.sh each print the command to run next, filled in.
set -euo pipefail
umask 077
conf=/etc/offsite-backup
die() { echo "sender: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run it with sudo"
cd "$(dirname "$(readlink -f "$0")")"

case "${1:-}" in
  prepare)
    [ $# -eq 2 ] || die "usage: sender.sh prepare AGE-PUBLIC-KEY"
    [[ "$2" =~ ^age1[a-z0-9]{58}$ ]] || die "that is not an age public key (it starts with age1)"
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends age sqlite3 openssh-client >/dev/null
    age -r "$2" </dev/null >/dev/null || die "age does not accept that key"
    install -d -m 0700 "$conf"
    echo "AGE_RECIPIENT=$2" >"$conf/env"
    [ -f "$conf/ssh_key" ] || ssh-keygen -q -t ed25519 -N '' -C offsite-backup -f "$conf/ssh_key"
    install -m 0755 offsite-backup.sh /usr/local/sbin/offsite-backup.sh
    install -m 0644 offsite-backup.service offsite-backup.timer /etc/systemd/system/
    systemctl daemon-reload
    printf '\nReady. Now run this on the Hostinger server:\n\n'
    printf "sudo %s/receiver.sh install '%s'\n" "$PWD" "$(cut -d' ' -f1,2 "$conf/ssh_key.pub")"
    ;;
  connect)
    [ $# -eq 3 ] || die "usage: sender.sh connect ADDRESS 'HOST-KEY'"
    [ -f "$conf/env" ] || die "run prepare first"
    [[ "$2" =~ ^[A-Za-z0-9.:-]+$ && "$2" != -* ]] || die "that is not an address"
    [[ "$3" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || die "that is not a host key (it starts with ssh-ed25519)"
    echo "$2 $3" >"$conf/known_hosts"
    sed -i '/^TARGET=/d' "$conf/env"
    echo "TARGET=appbackup@$2" >>"$conf/env"
    if ! systemctl start offsite-backup.service; then
      journalctl -u offsite-backup -n 20 --no-pager >&2 || true
      die "the first backup failed; the timer is not on"
    fi
    systemctl enable --now offsite-backup.timer
    /usr/local/sbin/offsite-backup.sh status
    ;;
  remove)
    systemctl disable --now offsite-backup.timer || true
    systemctl stop offsite-backup.service || true
    rm -rf "$conf" /var/lib/offsite-backup /usr/local/sbin/offsite-backup.sh \
      /etc/systemd/system/offsite-backup.service /etc/systemd/system/offsite-backup.timer
    systemctl daemon-reload
    echo "Removed. The apps are untouched."
    ;;
  *) die "usage: sender.sh prepare|connect|remove" ;;
esac
