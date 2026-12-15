#!/bin/sh
# Section 9: pull our managed settings into Hermes's own, writable config.
# Mounted as two cont-init scripts in vps/compose.yaml: 005 runs before Hermes's
# setup (so its schema migration sees our settings) and 016 after it (so our
# values win over anything the migration or a plugin install wrote). Hermes owns
# /opt/data/config.yaml otherwise. See hermes/section9_config.py.
set -u
OURS=/opt/section9/config.yaml
LIVE=/opt/data/config.yaml

# Hermes's own interpreter has its YAML module; find it from the CLI's shebang.
py=""
for cli in "$(command -v hermes 2>/dev/null)" /opt/hermes/bin/hermes /usr/local/bin/hermes /usr/bin/hermes; do
  [ -n "$cli" ] && [ -f "$cli" ] || continue
  cand=$(head -n 1 "$cli" | sed -n 's/^#! *//p' | awk '{print $1}')
  [ -n "$cand" ] && [ -x "$cand" ] && "$cand" -c 'import yaml' 2>/dev/null && { py=$cand; break; }
done
if [ -z "$py" ]; then
  for cand in /opt/hermes/.venv/bin/python3 /opt/hermes/venv/bin/python3 /opt/hermes/tools/python-*/bin/python3 python3; do
    command -v "$cand" >/dev/null 2>&1 || [ -x "$cand" ] || continue
    "$cand" -c 'import yaml' 2>/dev/null && { py=$cand; break; }
  done
fi

if [ -n "$py" ] && "$py" /opt/section9/section9_config.py "$OURS" "$LIVE"; then
  exit 0
fi

# Fail safe: never let Hermes start without our settings (ZDR routing above all).
# A verbatim copy loses Hermes's own additions until the next good merge.
echo "section9-config: merge unavailable (python: ${py:-none}); copying ours verbatim" >&2
owner=$(stat -c %u:%g /opt/data)
cp "$OURS" "$LIVE.section9-tmp" && chown "$owner" "$LIVE.section9-tmp" && chmod 600 "$LIVE.section9-tmp" \
  && mv -f "$LIVE.section9-tmp" "$LIVE"
