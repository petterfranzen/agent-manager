#!/usr/bin/env bash
# Install the systemd units and the apt drop-in, enable the timers that keep the host
# patched and in step, and switch off Section 9's own (retired 29 Dec 2026). Run as
# root; safe to re-run. Called by install.sh, and by section9-sync when vps/systemd
# (or vps/apt) changes.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
unit_dir=${S9_UNIT_DIR:-/etc/systemd/system}

install -m 0644 "$here"/systemd/section9-* "$unit_dir"/
# Units removed from vps/systemd: the copy above never deletes, so stop and remove them here.
# section9-code-health: the CodeScene "Code Health effect" report, ended 27 Nov 2026.
for retired in section9-code-health.timer section9-code-health.service; do
  systemctl disable --now "$retired" 2>/dev/null || true
  rm -f "$unit_dir/$retired"
done
# Keep unattended-upgrades off the packages a patch-rule script owns, with the
# 24 h delay (docs/DECISIONS.md, Principles): vps/cloudflared-patch.sh owns
# cloudflared, vps/container-runtime-patch.sh owns the container runtime.
install -d -m 0755 /etc/apt/apt.conf.d
install -m 0644 "$here"/apt/52section9-* /etc/apt/apt.conf.d/
systemctl daemon-reload
systemctl enable --now section9-sync.timer section9-cloudflared.timer section9-container-runtime-patch.timer
# Section 9 is mothballed (docs/DECISIONS.md, 29 Dec 2026): its units stay installed but
# off. sca goes too: it only reports, with the agents' token. Bringing it back: docs/RUNBOOK.md.
systemctl disable --now section9-dispatch.timer section9-dispatch-lane1.timer section9-routines.timer \
  section9-health.timer section9-hq-status.timer section9-hq-crew.timer section9-spend.timer \
  section9-cpu.timer section9-capacity.timer section9-sca.timer
