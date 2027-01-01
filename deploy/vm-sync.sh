#!/usr/bin/env bash
# agent-manager-sync: the VM pulls main and applies a commit once all of its
# CI checks have passed. Installed as /usr/local/sbin/agent-manager-sync by
# deploy/install-sync.sh and run as root by agent-manager-sync.timer.
# See docs/RUNBOOK.md, step 10.
#
# No inbound access and no new secrets: it only reads the public GitHub API
# and the repo, and reuses the board key the roster script already uses.
#
# Exit codes: 0 = nothing to do, waiting for CI, or applied; 1 = needs a look
# (dirty repo, force-pushed main, retry limit, or a failed apply).
set -euo pipefail

# The environment overrides are for tests; the timer sets none of them.
REPO_DIR=${AM_REPO_DIR:-/opt/agent-manager}
STATE_DIR=${AM_STATE_DIR:-/var/lib/agent-manager}
LOCK_FILE=${AM_LOCK_FILE:-/run/agent-manager-sync.lock}
SECRETS_DIR=${AM_SECRETS_DIR:-/etc/agent-manager}
GITHUB_API=${AM_GITHUB_API:-https://api.github.com}
PAPERCLIP_URL=${AM_PAPERCLIP_URL:-http://127.0.0.1:3100}
HEAL=${AM_HEAL:-/usr/local/sbin/agent-manager-heal-accounting}
SBIN_DIR=${AM_SBIN_DIR:-/usr/local/sbin}
UNIT_DIR=${AM_UNIT_DIR:-/etc/systemd/system}
BACKUP_DIR=${AM_BACKUP_DIR:-/var/backups/paperclip}
BACKUP_KEEP_DAYS=30
# The stack's secrets are moved here, not deleted: the VPS reuses them. Never pruned.
SECRETS_KEEP_DIR=${AM_SECRETS_KEEP_DIR:-/var/backups/agent-manager-secrets}
GH_REPO=petterfranzen/agent-manager
STATE_FILE=$STATE_DIR/sync-state.json

# The portfolio runs on this VM too (docs/DECISIONS.md, 2026-11-01): its own
# repo, its own CI, its own image. portfolio_sync() below resolves the image at
# run time and writes PORTFOLIO_ENV, which deploy/portfolio/compose.yaml reads.
PORTFOLIO_REPO=petterfranzen/portfolio
# Where portfolio's main is read from. An empty AM_PORTFOLIO_GIT_URL turns the step off
# (the tests do that; they point it at a local repo to exercise the step).
PORTFOLIO_GIT_URL=${AM_PORTFOLIO_GIT_URL-https://github.com/$PORTFOLIO_REPO}
PORTFOLIO_IMAGE=ghcr.io/petterfranzen/portfolio
PORTFOLIO_COMPOSE=$REPO_DIR/deploy/portfolio/compose.yaml
PORTFOLIO_APPLIED=$STATE_DIR/portfolio-applied
PORTFOLIO_FAILED=$STATE_DIR/portfolio-failed
PORTFOLIO_ENV=$STATE_DIR/portfolio.env
PORTFOLIO_MAX_ATTEMPTS=3

# More static sites: "<name> <GHCR package>". Their repos may be private, so nothing
# is read from GitHub: each repo's own CI moves the package's tag `live` once all its
# checks are green, and live_site_sync() follows that tag. The package is public. The
# port is in deploy/<name>/compose.yaml.
LIVE_SITES=(
  "games petterfranzen/ghost-in-the-machine"
  "vim-quest petterfranzen/nvim-trainer"
)
# An empty AM_REGISTRY turns these sites off (for the tests).
REGISTRY=${AM_REGISTRY-https://ghcr.io}

# Check runs that must be present and green on a commit before it is applied.
# These are the job names in .github/workflows/ci.yml: update this list when
# a CI job is added, renamed or removed, or the sync waits for ever.
REQUIRED_CHECKS=(
  "Secret scan"
  "Compose and config"
  "Sandbox image smoke test"
  "Roster script tests"
  "Deploy scripts"
)

# The portfolio's own check runs that must be green before its image is pulled.
# It is `publish` in portfolio's docker-publish.yml: the job that builds the
# site image (the Dockerfile runs the build, so a broken site fails it and no
# image is pushed). The gate is deliberately that job alone, not a name added
# later in portfolio's ci.yml, so this PR and the portfolio PR can land in
# either order without the sync waiting for a check that does not exist yet.
# Update this list when portfolio's workflows change, or the sync waits for ever.
PORTFOLIO_CHECKS=(
  "publish"
)

log() { echo "agent-manager-sync: $*"; }
err() { echo "agent-manager-sync: $*" >&2; }

# Keys never go to the journal or to Paperclip.
redact() { sed -E 's/(pcp_board_|sk-or-|github_pat_)[A-Za-z0-9_-]*/[redacted]/g'; }

state_get() { # state_get <key> <default>
  python3 -I - "$STATE_FILE" "$1" "$2" <<'EOF'
import json
import sys

path, key, default = sys.argv[1:4]
try:
    with open(path, encoding="utf-8") as f:
        value = json.load(f).get(key, default)
except (OSError, ValueError, AttributeError):
    value = default
print(value)
EOF
}

state_write() { # state_write <appliedSha> <lastAttemptSha> <attempts> <result> <failedStep>
  python3 -I - "$STATE_FILE" "$@" <<'EOF'
import json
import os
import sys
from datetime import datetime, timezone

path, applied, last, attempts, result, step = sys.argv[1:7]
state = {
    "appliedSha": applied,
    "lastAttemptSha": last,
    "attempts": int(attempts),
    "result": result,
    "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
}
if step:
    state["failedStep"] = step
tmp = path + ".tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(state, f, indent=2)
    f.write("\n")
os.replace(tmp, path)
EOF
}

# Prints why a commit is not ready and returns 1, or returns 0 when every
# required check run is completed with conclusion "success".
ci_verdict() { # ci_verdict <check-runs.json> <required check name>...
  python3 -I - "$@" <<'EOF'
import json
import sys

path, required = sys.argv[1], sys.argv[2:]
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    runs = data["check_runs"]
    total = data.get("total_count", len(runs))
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    print("unreadable check-runs reply")
    sys.exit(1)
if total > len(runs):
    print(f"{total} check runs, more than one page")
    sys.exit(1)
names = {r.get("name") for r in runs}
missing = [n for n in required if n not in names]
not_green = [
    f"{r.get('name')} ({r.get('conclusion') or r.get('status')})"
    for r in runs
    if r.get("status") != "completed" or r.get("conclusion") != "success"
]
problems = []
if missing:
    problems.append("missing: " + ", ".join(missing))
if not_green:
    problems.append("not green: " + ", ".join(not_green))
if problems:
    print("; ".join(problems))
    sys.exit(1)
EOF
}

wait_for_paperclip() {
  local deadline=$((SECONDS + 120))
  until curl -fsS --max-time 5 "$PAPERCLIP_URL/api/health" >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "Paperclip did not answer $PAPERCLIP_URL/api/health within 120 s"
      return 1
    fi
    sleep 2
  done
}

# Best effort: one comment per deploy on the open "Deploys" issue in Paperclip.
# Never prints the board key. A failure here is logged and ignored.
# <notes file> (optional) holds extra lines (disk report, self-update) for the
# comment; <warning> (optional) is prefixed to the Result line.
report() { # report <result> <failedStep> <seconds> <text file> [<notes file> [<warning>]]
  python3 -I - "$TARGET" "$SUBJECT" "$1" "$2" "$3" "$4" \
    "$SECRETS_DIR/paperclip-board.env" "$PAPERCLIP_URL" "${5:-}" "${6:-}" <<'EOF'
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

sha, subject, result, step, seconds, text_file, env_file, base, notes_file, warning = sys.argv[1:11]
COMPANY = "Section 9"
TITLE = "Deploys"
DESCRIPTION = "The VM posts one comment per deploy here."
OPEN = "backlog,todo,in_progress,in_review,blocked"
MAX_LINES = 40
KEYS = re.compile(r"(pcp_board_|sk-or-|github_pat_)[A-Za-z0-9_-]*")
secrets = []


def redact(text):
    for s in secrets:
        text = text.replace(s, "[redacted]")
    return KEYS.sub("[redacted]", text)


def read_env_value(path, name):
    """Last NAME=VALUE line in an env file; quotes stripped (as paperclip-apply.py)."""
    value = None
    with open(path, encoding="utf-8") as f:
        for line in f.read().splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[len("export "):].lstrip()
            key, sep, val = line.partition("=")
            if sep and key.strip() == name:
                val = val.strip()
                if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
                    val = val[1:-1]
                value = val
    if not value:
        raise RuntimeError(f"PAPERCLIP_BOARD_KEY is missing or empty in {path}")
    return value


def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base.rstrip("/") + path, data=data, method=method)
    req.add_header("Authorization", "Bearer " + key)
    req.add_header("Accept", "application/json")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as e:
        detail = redact(e.read().decode("utf-8", "replace"))[:300]
        raise RuntimeError(f"{method} {path} -> {e.code}: {detail}") from None
    except (urllib.error.URLError, OSError) as e:
        raise RuntimeError(f"{method} {path} -> no response: {redact(str(getattr(e, 'reason', e)))}") from None
    return json.loads(raw) if raw.strip() else None


def q(value):
    return urllib.parse.quote(str(value), safe="")


try:
    host = urllib.parse.urlsplit(base)
    if host.scheme != "http" or host.hostname not in ("127.0.0.1", "localhost", "::1"):
        raise RuntimeError("refusing to send the board key to a non-loopback host")
    key = read_env_value(env_file, "PAPERCLIP_BOARD_KEY")
    secrets.append(key)

    with open(text_file, encoding="utf-8", errors="replace") as f:
        lines = f.read().splitlines()
    ok = result == "success"
    if ok:
        lines = [ln for ln in lines if not ln.startswith("ok:") and ln.strip()]
        kept = lines[:MAX_LINES]
        more = len(lines) - len(kept)
    else:
        kept = lines[-MAX_LINES:]
        more = len(lines) - len(kept)
    kept = [redact(ln)[:300] for ln in kept]

    out = [f"Deploy `{sha[:7]}`: {redact(subject)}", ""]
    prefix = redact(warning) + ". " if warning else ""
    out.append(prefix + ("Result: success" if ok else f"Result: failure at step `{step}`"))
    out.append(f"Duration: {seconds} s")
    if notes_file:
        with open(notes_file, encoding="utf-8", errors="replace") as f:
            out.extend(redact(ln)[:300] for ln in f.read().splitlines() if ln.strip())
    out.append("")
    if ok:
        out.append("Paperclip changes:" if kept else "No Paperclip changes.")
    else:
        out.append("End of the error output:")
    if kept:
        out.append("```text")
        if more > 0 and ok:
            kept.append(f"... and {more} more line(s)")
        elif more > 0:
            kept.insert(0, f"... {more} earlier line(s) left out")
        out.extend(kept)
        out.append("```")

    companies = call("GET", "/api/companies") or []
    found = [c for c in companies if c.get("name") == COMPANY and c.get("status") != "archived"]
    if len(found) != 1:
        raise RuntimeError(f"expected one company named '{COMPANY}', found {len(found)}")
    cid = found[0]["id"]

    issues = call("GET", f"/api/companies/{q(cid)}/issues?status={q(OPEN)}") or []
    issue = next((i for i in issues if i.get("title") == TITLE), None)
    if issue is None:
        # allowDuplicate: otherwise a recent closed "Deploys" issue could be returned instead.
        issue = call("POST", f"/api/companies/{q(cid)}/issues", {
            "title": TITLE,
            "description": DESCRIPTION,
            "status": "backlog",
            "priority": "low",
            "allowDuplicate": True,
        })
    call("POST", f"/api/issues/{q(issue['id'])}/comments", {"body": "\n".join(out)})
except Exception as e:  # best effort by design
    print(f"report to Paperclip failed: {redact(str(e))}", file=sys.stderr)
    sys.exit(1)
EOF
}

# Best effort, after a successful apply: every rebuild of the sandbox image
# leaves the old one behind, and a switched image (e.g. to paperclip-slim) stays
# on disk. Removes every image no container uses (an image a container uses,
# running or stopped, is never removed; a rollback re-pulls by digest), and
# build cache older than a week. No age filter on images: `until` compares the
# image's build date, not when it was pulled, so a just-replaced image built
# days ago would stay. Writes the reclaimed-space lines to $NOTES_FILE. Never fails.
cleanup() {
  local out
  if out=$(docker image prune -a -f 2>&1); then
    echo "$out" | grep -E 'Total( reclaimed space)?:' | sed 's/^/Images: /' >>"$NOTES_FILE" || true
  else
    log "docker image prune failed (ignored): $(echo "$out" | tail -n 1 | redact)"
  fi
  if out=$(docker builder prune -f --filter until=168h 2>&1); then
    echo "$out" | grep -E 'Total( reclaimed space)?:' | sed 's/^/Build cache: /' >>"$NOTES_FILE" || true
  else
    log "docker builder prune failed (ignored): $(echo "$out" | tail -n 1 | redact)"
  fi
  return 0
}

# Free space on / after the cleanup: sets DISK_USED (percent) and DISK_FREE (GB).
measure_disk() {
  local line
  line=$(df -P / | awk 'NR == 2 { sub(/%/, "", $5); printf "%d %.1f", $5, $4 / 1048576 }') || return 1
  DISK_USED=${line% *}
  DISK_FREE=${line#* }
  [[ $DISK_USED =~ ^[0-9]+$ && $DISK_FREE =~ ^[0-9.]+$ ]]
}

# One line on the VM's memory, since the agent stack shares it with
# flight-tracker: available and total RAM, swap in use, and flight-tracker's
# MemoryLow (the page cache the kernel leaves it under VM-wide pressure).
# Prints nothing if /proc/meminfo can't be read.
measure_memory() {
  local mem low
  mem=$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} /^SwapTotal:/ {st=$2} /^SwapFree:/ {sf=$2}
    END { if (t) printf "%.1f of %.1f GB available, swap %.1f GB used", a/1048576, t/1048576, (st-sf)/1048576 }' /proc/meminfo 2>/dev/null) || return 0
  [ -n "$mem" ] || return 0
  low=$(systemctl show -p MemoryLow --value flight-tracker 2>/dev/null || true)
  case "$low" in
    ""|0) low="not set" ;;
    infinity) ;;
    *[!0-9]*) ;;
    *) low="$((low / 1048576))M" ;;
  esac
  echo "Memory: $mem; flight-tracker MemoryLow $low"
}

# The portfolio, pulled on every tick so it is independent of agent-manager's
# own main. Reading portfolio's main is a `git ls-remote`, not the REST API, so
# a quiet week costs no API calls; the check-runs call happens only when
# portfolio's main moves. Best effort: a failure is logged and retried on the
# next tick, at most PORTFOLIO_MAX_ATTEMPTS times per commit.
portfolio_sync() {
  local sha key applied tries short tag digest prev checks why
  [ -n "$PORTFOLIO_GIT_URL" ] || return 0
  sha=$(git ls-remote "$PORTFOLIO_GIT_URL" refs/heads/main 2>/dev/null | awk 'NR == 1 {print $1}') || return 0
  [ -n "$sha" ] || return 0
  # What is applied is portfolio's commit plus this repo's compose file, so a
  # change to either (a new site, or an edit to deploy/portfolio/compose.yaml)
  # rolls out on the next tick.
  key="$sha-$(sha256sum "$PORTFOLIO_COMPOSE" 2>/dev/null | cut -c1-12)"
  applied=$(cat "$PORTFOLIO_APPLIED" 2>/dev/null || true)
  [ "$key" != "$applied" ] || return 0

  tries=0
  if [ "$(cut -d' ' -f1 "$PORTFOLIO_FAILED" 2>/dev/null)" = "$key" ]; then
    tries=$(cut -d' ' -f2 "$PORTFOLIO_FAILED" 2>/dev/null || true)
  fi
  [[ $tries =~ ^[0-9]+$ ]] || tries=0
  if [ "$tries" -ge "$PORTFOLIO_MAX_ATTEMPTS" ]; then
    err "portfolio: giving up on ${sha:0:7} after $tries attempts; a new commit on portfolio's main resets this"
    return 1
  fi

  checks=$(mktemp)
  if ! curl -fsS --max-time 20 -H 'Accept: application/vnd.github+json' -H 'User-Agent: agent-manager-sync' \
    -o "$checks" "$GITHUB_API/repos/$PORTFOLIO_REPO/commits/$sha/check-runs?per_page=100"; then
    rm -f "$checks"
    log "portfolio: cannot read the check runs of ${sha:0:7}; retrying next tick"
    return 0
  fi
  if ! why=$(ci_verdict "$checks" "${PORTFOLIO_CHECKS[@]}"); then
    log "waiting for portfolio CI on ${sha:0:7}: $why"
    rm -f "$checks"
    return 0
  fi
  rm -f "$checks"

  short=$(printf '%s' "$sha" | cut -c1-7)
  tag="$PORTFOLIO_IMAGE:sha-$short"
  if ! docker pull "$tag" >/dev/null 2>&1; then
    echo "$key $((tries + 1))" >"$PORTFOLIO_FAILED"
    err "portfolio: cannot pull $tag (attempt $((tries + 1)) of $PORTFOLIO_MAX_ATTEMPTS)"
    return 1
  fi
  # Pin what was pulled by its digest, never by a tag that can move.
  digest=$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$tag" 2>/dev/null \
    | grep "^$PORTFOLIO_IMAGE@" | head -n 1 || true)
  if [ -z "$digest" ]; then
    echo "$key $((tries + 1))" >"$PORTFOLIO_FAILED"
    err "portfolio: pulled $tag but found no digest for it"
    return 1
  fi

  prev=$(sed -n 's/^PORTFOLIO_IMAGE=//p' "$PORTFOLIO_ENV" 2>/dev/null || true)
  if ! printf 'PORTFOLIO_IMAGE=%s\n' "$digest" | install -m 0600 /dev/stdin "$PORTFOLIO_ENV.new"; then
    err "portfolio: cannot write $PORTFOLIO_ENV"
    return 1
  fi
  mv -f "$PORTFOLIO_ENV.new" "$PORTFOLIO_ENV" || { err "portfolio: cannot replace $PORTFOLIO_ENV"; return 1; }

  if ! docker compose --project-name portfolio -f "$PORTFOLIO_COMPOSE" --env-file "$PORTFOLIO_ENV" up -d >/dev/null 2>&1; then
    echo "$key $((tries + 1))" >"$PORTFOLIO_FAILED"
    err "portfolio: compose up failed on ${sha:0:7} (attempt $((tries + 1)) of $PORTFOLIO_MAX_ATTEMPTS)"
    return 1
  fi
  # Drop the image this replaced; a rollback re-pulls by digest (as on 2026-10-28).
  if [ -n "$prev" ] && [ "$prev" != "$digest" ]; then docker image rm "$prev" >/dev/null 2>&1 || true; fi
  echo "$key" >"$PORTFOLIO_APPLIED"
  rm -f "$PORTFOLIO_FAILED"
  log "portfolio: applied ${sha:0:7} ($digest)"
}

# The digest a public package's tag `live` points at now. Fails when the package is
# missing or private, has no such tag, or the registry does not answer.
live_digest() { # live_digest <package>
  local token digest
  token=$(curl -fsS --max-time 20 "$REGISTRY/token?scope=repository:$1:pull" 2>/dev/null \
    | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["token"])' 2>/dev/null) || return 1
  digest=$(curl -fsSI --max-time 20 -H "Authorization: Bearer $token" \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
    -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "$REGISTRY/v2/$1/manifests/live" 2>/dev/null \
    | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" {print $2}') || return 1
  [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  echo "$digest"
}

# docker compose for a live site. Port 0 = any free port (the trial); "" = the site's own.
site_compose() { # site_compose <name> <project> <image@digest> <port> <compose args>...
  local file="$REPO_DIR/deploy/$1/compose.yaml" project=$2 ref=$3 port=$4
  shift 4
  SITE_IMAGE=$ref SITE_PORT=$port timeout 120 \
    docker compose --project-name "$project" -f "$file" "$@" >/dev/null 2>&1
}

# Removes every image of a package except the given ones. They are pulled by digest and
# have no tag (hence -a), so this frees the space. Docker refuses to remove one that is in use.
site_sweep() { # site_sweep <image> <image@digest to keep>...
  local image=$1 ref
  shift
  docker image ls -a "$image" --digests --format '{{.Repository}}@{{.Digest}}' 2>/dev/null | while read -r ref; do
    case " $* " in *" $ref "*) ;; *) docker image rm "$ref" >/dev/null 2>&1 || true ;; esac
  done || true
}

# One live site per call, on every tick. A new release first runs beside the site on a
# spare port; only when it is healthy does it replace the running one, and if it is not
# healthy there either, the previous digest goes back. So a missing tag or a broken
# image leaves the running site alone. State: <name>.env (the digest that runs),
# <name>-applied, <name>-failed ("<key> <ticks>"), <name>-waiting (already logged).
live_site_sync() { # live_site_sync <name> <package>
  local name=$1 image="ghcr.io/$2" state="$STATE_DIR/$1" digest ref key prev ticks=0
  [ -n "$REGISTRY" ] || return 0
  if ! digest=$(live_digest "$2"); then
    # Not an error, logged once: not published yet, still private, or no answer.
    [ -e "$state-waiting" ] || log "$name: cannot read $image:live (not published yet, private, or no answer); asking again every tick"
    : >"$state-waiting"
    return 0
  fi
  rm -f "$state-waiting"
  ref="$image@$digest"
  # As for the portfolio, an edit to the compose file also rolls out.
  key="$digest-$(sha256sum "$REPO_DIR/deploy/$name/compose.yaml" 2>/dev/null | cut -c1-12)"
  [ "$key" != "$(cat "$state-applied" 2>/dev/null || true)" ] || return 0

  # Three tries on consecutive ticks, then about one an hour; a new release starts again.
  if [ "$(cut -d' ' -f1 "$state-failed" 2>/dev/null)" = "$key" ]; then
    ticks=$(cut -d' ' -f2 "$state-failed" 2>/dev/null || true)
    [[ $ticks =~ ^[0-9]+$ ]] || ticks=0
  fi
  echo "$key $((ticks + 1))" >"$state-failed"
  if [ "$ticks" -ge 3 ] && [ $((ticks % 12)) -ne 0 ]; then return 0; fi

  # From here until success nothing counts as applied: if this run is cut off or fails,
  # moving `live` back to the old release must be acted on too. When that one still runs,
  # compose leaves its container as it is.
  rm -f "$state-applied"
  prev=$(sed -n 's/^SITE_IMAGE=//p' "$state.env" 2>/dev/null || true)
  site_sweep "$image" "$ref" "$prev"
  if ! timeout 180 docker pull "$ref" >/dev/null 2>&1; then
    err "$name: cannot pull $ref; the running site is left alone"
    return 1
  fi
  # Compose would carry a volume's old files over to the next release.
  if [ "$(docker image inspect --format '{{if .Config.Volumes}}volume{{else}}none{{end}}' "$ref" 2>/dev/null)" != none ]; then
    err "$name: $ref declares a VOLUME (or can't be inspected), which a static site must not; the running site is left alone"
    return 1
  fi
  if ! site_compose "$name" "$name-trial" "$ref" 0 up -d --wait --wait-timeout 90; then
    site_compose "$name" "$name-trial" "$ref" 0 down || true
    err "$name: $ref does not become healthy; the running site is left alone"
    return 1
  fi
  site_compose "$name" "$name-trial" "$ref" 0 down || true
  if ! site_compose "$name" "$name" "$ref" "" up -d --wait --wait-timeout 90; then
    if [ -z "$prev" ]; then
      site_compose "$name" "$name" "$ref" "" down || true
      err "$name: $ref did not start; there is no earlier release to go back to"
    elif site_compose "$name" "$name" "$prev" "" up -d --wait --wait-timeout 90; then
      err "$name: $ref did not start; went back to $prev"
    else
      err "$name: $ref did not start, and going back to $prev failed too"
    fi
    return 1
  fi
  if ! { (umask 077; printf 'SITE_IMAGE=%s\n' "$ref" >"$state.env.new") && mv -f "$state.env.new" "$state.env"; }; then
    err "$name: cannot write $state.env"
    return 1
  fi
  echo "$key" >"$state-applied"
  rm -f "$state-failed"
  site_sweep "$image" "$ref"
  log "$name: applied $ref"
}

# Best effort, after a successful apply: re-install the sync's own script and
# units when deploy/ changed (or the first state has no applied commit).
# Replacing the running script is safe: install writes a new inode and bash
# keeps reading the old one.
self_update() {
  local changed out
  if [ -n "$APPLIED" ]; then
    changed=$(git diff --name-only "$APPLIED" "$TARGET" -- deploy/ 2>/dev/null) || changed=deploy/
  else
    changed=deploy/
  fi
  [ -n "$changed" ] || return 0
  if out=$(bash deploy/install-sync.sh --from-sync 2>&1); then
    log "deploy/ changed: updated its own installed copy"
    echo "Updated its own copy (deploy/ changed)." >>"$NOTES_FILE"
  else
    log "could not update its own installed copy (ignored): $(echo "$out" | tail -n 3 | redact)"
  fi
  return 0
}


# ---------------------------------------------------------------------------
# Decommission (docs/migration-vps.md): once deploy/DECOMMISSIONED is in the
# checked-out tree, this VM runs flight-tracker only. The agent stack is
# removed here, in order, by the sync itself, and the sync timer stays.
# Journal only: the Deploys issue is gone with Paperclip.
#
# Each step leaves a marker in $STATE_DIR/decommission/, so a re-run skips what
# is done and a failed step stops the rest (the next tick retries it). The
# commands name only the agent stack's compose project, its volumes, images and
# units, and /etc/agent-manager files: never flight-tracker's unit, data or
# cloudflared (scripts/test_decommission.py checks that).
# ---------------------------------------------------------------------------
decommissioned() { [ -e "$REPO_DIR/deploy/DECOMMISSIONED" ]; }

dstep() { # dstep <name> <function>: run once, mark done, stop on failure
  local marker="$STATE_DIR/decommission/$1.done"
  if [ -e "$marker" ]; then return 0; fi
  log "decommission: $1"
  local out rc=0
  out=$("$2" 2>&1) || rc=$?
  if [ -n "$out" ]; then echo "$out" | redact | sed 's/^/agent-manager-sync:   /'; fi
  if [ "$rc" -ne 0 ]; then
    err "decommission: step '$1' failed (exit $rc); it is retried on the next run"
    return 1
  fi
  : >"$marker"
}

# shellcheck disable=SC2317,SC2329  # called indirectly through dstep
decom_backup() {
  local vol mount src dest
  install -d -m 0700 "$BACKUP_DIR"
  vol=$(docker volume ls -q --filter label=com.docker.compose.volume=paperclip-data) || return 1
  if [ -z "$vol" ]; then
    log "no paperclip-data volume; nothing to back up"
    return 0
  fi
  vol=$(echo "$vol" | head -n 1)
  mount=$(docker volume inspect -f '{{.Mountpoint}}' "$vol") || return 1
  src=$(find "$mount/instances/default/data/backups" -maxdepth 1 -name 'paperclip-*.sql.gz' 2>/dev/null | sort | tail -n 1 || true)
  if [ -z "$src" ]; then
    log "volume $vol has no database backup file"
  else
    dest=$BACKUP_DIR/$(basename "$src")
    cp -p "$src" "$dest" || return 1
    chmod 0600 "$dest"
    log "copied $(basename "$src") to $BACKUP_DIR"
  fi
  # Needed to read the secrets in the dump.
  if [ -f "$mount/instances/default/secrets/master.key" ]; then
    install -m 0600 "$mount/instances/default/secrets/master.key" "$BACKUP_DIR/master.key" || return 1
    log "copied master.key to $BACKUP_DIR"
  fi
}

# shellcheck disable=SC2317,SC2329  # called indirectly through dstep
decom_compose_down() {
  # The compose project is the agent stack: postgres, paperclip, hermes, sandbox.
  docker compose down --volumes --rmi all --remove-orphans
}

# shellcheck disable=SC2317,SC2329  # called indirectly through dstep
decom_units() {
  local u
  for u in agent-manager-spend.timer agent-manager-spend.service agent-manager-crew-status.service; do
    systemctl stop "$u" || true
    systemctl disable "$u" || true
    rm -f "$UNIT_DIR/$u"
  done
  # The heal step and the two report scripts the units ran.
  rm -f "$SBIN_DIR/agent-manager-heal-accounting" "$SBIN_DIR/agent-manager-spend" "$SBIN_DIR/agent-manager-crew-status"
  rm -f "$STATE_DIR/hermes-probe.json" "$STATE_DIR/spend-state.json"
  systemctl daemon-reload
  systemctl reset-failed || true
}

# Only the agent stack's own files, moved (not deleted) to $SECRETS_KEEP_DIR
# (0700, files 0600, root-only, no expiry) because the new VPS reuses these
# secrets and the providers can't show them again. Another *.env here is left
# alone and logged, because it may belong to something else on the VM. The
# sync needs none of them (it reads the public GitHub API without a token).
# shellcheck disable=SC2317,SC2329  # called indirectly through dstep
decom_secrets() {
  local f
  install -d -m 0700 "$SECRETS_KEEP_DIR" || return 1
  chmod 0700 "$SECRETS_KEEP_DIR" || return 1
  for f in postgres.env paperclip.env hermes.env sandbox.env paperclip-board.env \
           hermes_ssh_key sandbox_authorized_keys crew-deny.txt bridge-keys; do
    [ -e "$SECRETS_DIR/$f" ] || continue
    rm -rf "${SECRETS_KEEP_DIR:?}/$f"
    mv "$SECRETS_DIR/$f" "$SECRETS_KEEP_DIR/$f" || return 1
    log "moved $f to $SECRETS_KEEP_DIR"
  done
  chmod -R go-rwx "$SECRETS_KEEP_DIR" || return 1
  for f in "$SECRETS_DIR"/*.env; do
    [ -e "$f" ] || continue
    log "left in place: $f"
  done
}

# shellcheck disable=SC2317,SC2329  # called indirectly through dstep
decom_prune_backups() {
  find "$BACKUP_DIR" -maxdepth 1 -type f -mtime +"$BACKUP_KEEP_DAYS" -delete 2>/dev/null || true
}

decommission() {
  install -d -m 0700 "$STATE_DIR/decommission"
  dstep backup decom_backup || return 1
  dstep compose-down decom_compose_down || return 1
  dstep units decom_units || return 1
  dstep secrets decom_secrets || return 1
  decom_prune_backups
  if [ ! -e "$STATE_DIR/decommission/finished" ]; then
    : >"$STATE_DIR/decommission/finished"
    log "decommission finished: the agent stack is gone; the sync timer stays"
  fi
}

# Only one sync at a time (a deploy can outlast the 5 minute timer).
exec 9>"$LOCK_FILE"
flock -n 9 || exit 0

cd "$REPO_DIR"
if [ -n "$(git status --porcelain)" ]; then
  err "refusing to sync: $REPO_DIR has local changes (hand edits would be overwritten); commit or discard them"
  exit 1
fi

DECOM=0
if decommissioned; then
  DECOM=1
  decommission || exit 1
fi

# Every tick, deploy or not: close the accounting of runs that lost their usage
# receipt, resume the budgets they paused, and restart Hermes if its gateway
# stopped answering (deploy/heal-accounting.py). Not once decommissioned.
if [ "$DECOM" -eq 0 ] && [ -x "$HEAL" ]; then
  "$HEAL" --repo-dir "$REPO_DIR" --secrets-dir "$SECRETS_DIR" --paperclip-url "$PAPERCLIP_URL" --state-dir "$STATE_DIR" 2>&1 \
    | redact | sed 's/^/agent-manager-sync: heal: /' || true
fi

# Every tick, before the early exits below: the portfolio's CI and image have
# nothing to do with agent-manager's main, so a quiet week here must not stop
# it being updated. Non-fatal: a portfolio problem does not hold up the sync.
if ! portfolio_sync; then
  err "portfolio: the step failed; it is retried on the next tick"
fi

# The other sites, on every tick too. A problem with one holds up neither the next
# one nor the sync.
for SITE in "${LIVE_SITES[@]}"; do
  read -r SITE_NAME SITE_PACKAGE <<<"$SITE"
  if ! live_site_sync "$SITE_NAME" "$SITE_PACKAGE"; then
    err "$SITE_NAME: the step failed; it is retried later"
  fi
done

git fetch --quiet origin main || { err "git fetch failed"; exit 1; }
TARGET=$(git rev-parse origin/main)

APPLIED=$(state_get appliedSha "")
if [ "$TARGET" = "$APPLIED" ]; then
  exit 0
fi

LAST=$(state_get lastAttemptSha "")
ATTEMPTS=$(state_get attempts 0)
RESULT=$(state_get result "")
[[ $ATTEMPTS =~ ^[0-9]+$ ]] || ATTEMPTS=0
if [ "$LAST" = "$TARGET" ] && [ "$RESULT" = failure ] && [ "$ATTEMPTS" -ge 3 ]; then
  err "giving up on ${TARGET:0:7} after $ATTEMPTS failed attempts (step: $(state_get failedStep "?")); a new commit on main resets this"
  exit 1
fi

if ! git merge-base --is-ancestor HEAD "$TARGET"; then
  err "origin/main (${TARGET:0:7}) does not contain the deployed HEAD ($(git rev-parse --short HEAD)); was main force-pushed? Not applying"
  exit 1
fi

CHECKS_JSON=$(mktemp)
OUT=$(mktemp)
APPLY_OUT=$(mktemp)
NOTES_FILE=$(mktemp)
DISK_USED=""
DISK_FREE=""
DISK_WARN=""
DISK_WARN_AT=85
trap 'rm -f "$CHECKS_JSON" "$OUT" "$APPLY_OUT" "$NOTES_FILE"' EXIT

curl -fsS --max-time 20 -H 'Accept: application/vnd.github+json' -o "$CHECKS_JSON" \
  "$GITHUB_API/repos/$GH_REPO/commits/$TARGET/check-runs?per_page=100" \
  || { err "cannot read the check runs of ${TARGET:0:7}"; exit 1; }
if ! WHY=$(ci_verdict "$CHECKS_JSON" "${REQUIRED_CHECKS[@]}"); then
  log "waiting for CI on ${TARGET:0:7}: $WHY"
  exit 0
fi

SUBJECT=$(git log -1 --format=%s "$TARGET")
START=$SECONDS
# Tries on this commit, counting the one about to run.
if [ "$LAST" = "$TARGET" ]; then NEXT_ATTEMPT=$((ATTEMPTS + 1)); else NEXT_ATTEMPT=1; fi
STEP=""

# No rollback: a failed step stays as it is for a human to look at.
# Every step needs "|| return 1": set -e is off inside a function in an "if".
apply() {
  if [ "$DECOM" -eq 1 ]; then
    # No agent stack any more: only keep the checkout current.
    STEP="git merge"
    git merge --ff-only --quiet "$TARGET" || return 1
    STEP=""
    return 0
  fi
  STEP="snapshot"
  OLD_PAPERCLIP=$(docker compose ps -q paperclip) || return 1
  STEP="git merge"
  git merge --ff-only --quiet "$TARGET" || return 1
  STEP="compose up"
  docker compose up -d --build --remove-orphans || return 1
  STEP="restart hermes"
  NEW_PAPERCLIP=$(docker compose ps -q paperclip) || return 1
  if [ "$OLD_PAPERCLIP" != "$NEW_PAPERCLIP" ]; then
    # Hermes shares paperclip's network namespace, so it needs a restart
    # whenever paperclip's container was replaced.
    docker compose restart hermes || return 1
  fi
  STEP="paperclip health"
  wait_for_paperclip || return 1
  STEP="paperclip-apply"
  python3 scripts/paperclip-apply.py >"$APPLY_OUT" 2>&1 || return 1
  STEP=""
}

if apply >"$OUT" 2>&1; then
  if [ "$DECOM" -eq 1 ]; then
    self_update || true
    state_write "$TARGET" "$TARGET" "$NEXT_ATTEMPT" success ""
    log "applied ${TARGET:0:7} \"$SUBJECT\" (checkout only; decommissioned)"
    exit 0
  fi
  cleanup || true
  if measure_disk; then
    # First line of the file, so the comment reads "Disk:" then the reclaimed space.
    { echo "Disk: ${DISK_USED}% used, ${DISK_FREE} GB free"; measure_memory; cat "$NOTES_FILE"; } >"$NOTES_FILE.new" && mv "$NOTES_FILE.new" "$NOTES_FILE"
    log "disk after cleanup: ${DISK_USED}% used, ${DISK_FREE} GB free"
    if [ "$DISK_USED" -ge "$DISK_WARN_AT" ]; then
      DISK_WARN="WARNING: disk ${DISK_USED}% used"
      err "$DISK_WARN"
    fi
  else
    log "could not measure free disk (ignored)"
  fi
  self_update || true
  sed 's/^/agent-manager-sync:   /' "$NOTES_FILE" | redact || true
  DURATION=$((SECONDS - START))
  state_write "$TARGET" "$TARGET" "$NEXT_ATTEMPT" success ""
  log "applied ${TARGET:0:7} \"$SUBJECT\" in ${DURATION}s; paperclip-apply: $(tail -n 1 "$APPLY_OUT")"
  grep -v '^ok:' "$APPLY_OUT" | redact | sed 's/^/agent-manager-sync:   /' || true
  report success "" "$DURATION" "$APPLY_OUT" "$NOTES_FILE" "$DISK_WARN" || log "could not post to Paperclip (ignored)"
  exit 0
fi

DURATION=$((SECONDS - START))
FAILED_STEP=$STEP
state_write "$APPLIED" "$TARGET" "$NEXT_ATTEMPT" failure "$FAILED_STEP"
# The failing step's output: paperclip-apply has its own file, the rest share OUT.
TAIL_FILE=$OUT
if [ "$FAILED_STEP" = "paperclip-apply" ]; then
  TAIL_FILE=$APPLY_OUT
fi
tail -n 30 "$TAIL_FILE" | redact >"$TAIL_FILE.tail"
mv "$TAIL_FILE.tail" "$TAIL_FILE"
err "FAILED ${TARGET:0:7} \"$SUBJECT\" at step '$FAILED_STEP' after ${DURATION}s; nothing was rolled back"
sed 's/^/agent-manager-sync:   /' "$TAIL_FILE" >&2
if [ "$DECOM" -eq 0 ]; then
  report failure "$FAILED_STEP" "$DURATION" "$TAIL_FILE" || log "could not post to Paperclip (ignored)"
fi
exit 1
