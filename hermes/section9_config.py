"""Merge Section 9's managed Hermes settings into Hermes's own config.

Hermes owns /opt/data/config.yaml: it migrates the schema, records plugins and
writes what it needs (Petter, 15 Dec: "let it change the config locally and then
pull in more settings at runtime"). Our hermes/config.yaml holds only the keys we
manage (model, ZDR provider routing, dashboard, ...). On every container start,
before and again after Hermes's own setup, this deep-merges ours over Hermes's:
for every key we set, our value wins; every key we don't set is Hermes's.

Usage: python3 section9_config.py <ours.yaml> <live config.yaml>
Exit 0 when the live file holds our values; 2 when YAML can't be read here (the
init script then copies ours verbatim, so Hermes never starts without them).
"""
import os
import sys
import tempfile


def merge(live, ours):
    """Our keys win, recursively for mappings; lists and scalars are replaced whole."""
    out = dict(live) if isinstance(live, dict) else {}
    for key, value in ours.items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = merge(out[key], value)
        else:
            out[key] = value
    return out


def drift(live, ours, path=""):
    """Dotted paths whose live value differs from ours (empty when ours all hold)."""
    found = []
    for key, value in ours.items():
        here = f"{path}.{key}" if path else str(key)
        have = live.get(key) if isinstance(live, dict) else None
        if isinstance(value, dict):
            found += drift(have if isinstance(have, dict) else {}, value, here)
        elif have != value:
            found.append(here)
    return found


def yaml_io():
    """(load, dump) from PyYAML, or ruamel.yaml if that is what Hermes ships."""
    try:
        import yaml
        return (yaml.safe_load,
                lambda d, f: yaml.safe_dump(d, f, sort_keys=False, allow_unicode=True))
    except ImportError:
        pass
    try:
        from ruamel.yaml import YAML
    except ImportError:
        return None
    y = YAML(typ="safe", pure=True)
    y.default_flow_style = False
    return y.load, y.dump


def main(argv):
    io = yaml_io()
    if io is None:
        print("section9-config: no YAML module in this interpreter", file=sys.stderr)
        return 2
    load, dump = io
    ours_path, live_path = argv[1], argv[2]
    with open(ours_path, encoding="utf-8") as f:
        ours = load(f) or {}
    live = {}
    if os.path.exists(live_path):
        with open(live_path, encoding="utf-8") as f:
            live = load(f) or {}
    changed = drift(live, ours)
    if not changed:
        print("section9-config: Hermes config already holds every managed key")
        return 0
    merged = merge(live, ours)
    d = os.path.dirname(live_path) or "."
    fd, tmp = tempfile.mkstemp(prefix=".section9-config-", dir=d)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("# Hermes's config. Keys from agent-manager hermes/config.yaml are\n"
                "# re-applied on every container start (hermes/section9_config.py).\n")
        dump(merged, f)
    st = os.stat(d)
    os.chown(tmp, st.st_uid, st.st_gid)
    os.chmod(tmp, 0o600)
    os.replace(tmp, live_path)
    shown = ", ".join(changed[:8]) + (f" (+{len(changed) - 8} more)" if len(changed) > 8 else "")
    print(f"section9-config: applied {len(changed)} managed keys: {shown}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
