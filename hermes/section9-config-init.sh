#!/bin/sh
# Section 9: pull our managed settings into Hermes's own, writable config.
# Mounted as two cont-init scripts in vps/compose.yaml: 005 runs before Hermes's
# setup (so its schema migration sees our settings) and 016 after it (so our
# values win over anything the migration or a plugin install wrote). Hermes owns
# /opt/data/config.yaml otherwise. See hermes/section9_config.py.
set -u
OURS=/opt/section9/config.yaml
LIVE=/opt/data/config.yaml

# Hermes's own interpreter has a YAML module, but at cont-init time neither the
# CLI nor its packages are on PATH/sys.path (15 Dec: "python: none"). Try every
# Python we can find, alone and with each site-packages dir that holds yaml or
# ruamel, and keep the first pair that imports one.
yaml_ok='import importlib.util as u, sys; sys.exit(0 if u.find_spec("yaml") or u.find_spec("ruamel") and u.find_spec("ruamel.yaml") else 1)'
pys=""
for cli in "$(command -v hermes 2>/dev/null)" /opt/hermes/bin/hermes /opt/hermes/.venv/bin/hermes /usr/local/bin/hermes; do
  [ -n "$cli" ] && [ -f "$cli" ] || continue
  pys="$pys $(head -n 1 "$cli" | sed -n 's/^#! *//p' | awk '{print $1}')"
done
for cand in /opt/hermes/.venv/bin/python3 /opt/hermes/venv/bin/python3 /opt/hermes/tools/python-*/bin/python3 /usr/local/bin/python3 /usr/bin/python3; do
  pys="$pys $cand"
done
sites=$(find /opt/hermes /opt/data /usr/local/lib /usr/lib -maxdepth 7 -type d \( -name yaml -o -name ruamel \) \
          -path '*-packages/*' 2>/dev/null | sed 's#/[^/]*$##' | sort -u)
py=""; pypath=""
for cand in $pys; do
  [ -x "$cand" ] || continue
  if "$cand" -c "$yaml_ok" 2>/dev/null; then py=$cand; break; fi
  for site in $sites; do
    if PYTHONPATH="$site" "$cand" -c "$yaml_ok" 2>/dev/null; then py=$cand; pypath=$site; break 2; fi
  done
done
[ -n "$py" ] && echo "section9-config: using $py${pypath:+ with $pypath}"

# One-time cleanup (16 Dec): the dependency journal left by the 11 Dec install
# that failed against the old read-only mount. Hermes refuses to replay it now
# that it owns its config ("preserve it for manual recovery"); set it aside once.
if [ ! -e /opt/data/.section9-journal-cleared ]; then
  for j in /opt/data/installs/*/publication.json; do
    [ -f "$j" ] || continue
    mkdir -p /opt/data/section9-stuck-journals
    if mv "$j" "/opt/data/section9-stuck-journals/$(basename "$(dirname "$j")").publication.json"; then
      echo "section9-config: set aside stale dependency journal $j"
    else
      echo "section9-config: could not set aside $j; retrying next start" >&2; moved_all=no
    fi
  done
  [ "${moved_all:-yes}" = yes ] && touch /opt/data/.section9-journal-cleared
fi

if [ -n "$py" ] && PYTHONPATH="$pypath" "$py" /opt/section9/section9_config.py "$OURS" "$LIVE"; then
  exit 0
fi

# Fail safe: never let Hermes start without our settings (ZDR routing above all).
# A verbatim copy loses Hermes's own additions until the next good merge.
echo "section9-config: merge unavailable (python: ${py:-none}); copying ours verbatim" >&2
owner=$(stat -c %u:%g /opt/data)
cp "$OURS" "$LIVE.section9-tmp" && chown "$owner" "$LIVE.section9-tmp" && chmod 600 "$LIVE.section9-tmp" \
  && mv -f "$LIVE.section9-tmp" "$LIVE"
