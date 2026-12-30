#!/usr/bin/env bash
# The backup server (Hostinger), as root:
#   receiver.sh install 'SENDER-KEY'   a user that can only hand in backups
#   receiver.sh remove                 undo it; the copies stay until you delete them
# Changes no SSH setting of the server and starts nothing.
set -euo pipefail
umask 022
home=/srv/app-backups
user=appbackup
die() { echo "receiver: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run it with sudo"
cd "$(dirname "$(readlink -f "$0")")"

case "${1:-}" in
  install)
    [ $# -eq 2 ] || die "usage: receiver.sh install 'SENDER-KEY'"
    [[ "$2" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || die "that is not the key sender.sh printed (it starts with ssh-ed25519)"
    # No password ('*'); a shell is needed only because sshd starts the command with it.
    id "$user" >/dev/null 2>&1 ||
      useradd --system --user-group --home-dir "$home" --no-create-home --shell /bin/sh --password '*' "$user"
    # Everything but files/ belongs to root, so the user cannot change its own limits.
    install -d -m 0755 "$home" "$home/.ssh"
    install -d -m 0700 -o "$user" -g "$user" "$home/files" "$home/files/flight-tracker" "$home/files/dinner-planner"
    install -m 0755 receive.sh /usr/local/sbin/backup-receive
    echo "restrict,command=\"/usr/local/sbin/backup-receive\" $2" >"$home/.ssh/authorized_keys"
    chmod 0644 "$home/.ssh/authorized_keys"

    if sshd="$(sshd -T 2>/dev/null)" && grep -qiE '^(allowusers|allowgroups) ' <<<"$sshd"; then
      echo "NOTE: this server's SSH settings list who may sign in, so $user may be refused. Show Claude this:" >&2
      grep -iE '^(allowusers|allowgroups) ' <<<"$sshd" >&2
    fi
    address="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' || true)"
    printf '\nReady. Now run this on the Hetzner server:\n\n'
    printf "sudo %s/sender.sh connect %s '%s'\n" "$PWD" "${address:-ADDRESS}" "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"
    ;;
  remove)
    rm -rf "$home/.ssh" /usr/local/sbin/backup-receive
    # systemd keeps a process of the user for a moment after a sign-in; userdel refuses then.
    for _ in {1..10}; do
      id "$user" >/dev/null 2>&1 || break
      pkill -KILL -u "$user" || true
      userdel "$user" 2>/dev/null || sleep 1
    done
    if id "$user" >/dev/null 2>&1; then die "could not remove the user $user; run this again"; fi
    echo "Removed. The copies are still in $home/files. To delete them too: sudo rm -r $home"
    ;;
  *) die "usage: receiver.sh install|remove" ;;
esac
