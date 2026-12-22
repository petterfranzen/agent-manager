# Runbook: the two servers

| Server | Runs | Updated by |
|---|---|---|
| Hostinger VPS | Section 9: Hermes, the sandbox, the `hq` pages (`vps/compose.yaml`), and the `section9-*` timers | `section9-sync`, from this repo's `main` |
| Hetzner VM | flight-tracker (its own repo and deploy) and the portfolio | `agent-manager-sync` for the portfolio |

Secrets live in root-only files on the servers and in Petter's password manager.
Nothing here is typed into chat.

## Setting up the VPS

**VPS step 1: secrets.** In `/etc/section9/` (root, `0700`):

| File | Holds | Owner, mode |
|---|---|---|
| `hermes.env` | `OPENROUTER_API_KEY`, `API_SERVER_KEY` (the dashboard login is added by `install.sh`) | root `0600` |
| `sandbox.env` | `GH_TOKEN`: the agents' fine-grained token | root `0600` |
| `hermes_ssh_key` | Hermes's key into the sandbox | uid 10000 `0400` |
| `sandbox_authorized_keys` | its public half | root `0644` |

**VPS step 2: the board.** The private repo `section9-hq` with labels
`agent:<name>` and `status:todo|working|review|done|blocked`; the agents' token
needs Issues read and write on it.

**VPS step 3: install** (safe to re-run; it stops at the first problem and says why):
```bash
git clone https://github.com/petterfranzen/agent-manager /opt/agent-manager
/opt/agent-manager/vps/install.sh
```
It adds 4 GB of swap, builds and starts the containers, installs the timers and
pins the protected files.

**VPS step 4: check.**
```bash
python3 -I /opt/agent-manager/vps/dispatch.py status   # queue, spend: ok, hermes: reachable
docker ps                                              # section9-hermes-1, -sandbox-1, -hq-1
ss -ltn | grep -E ':8642|:2222'                        # 127.0.0.1 only
systemctl list-timers 'section9-*'
```
Then open an issue labelled `agent:ishikawa`, `status:todo`: it should get a
comment and a new status within a few minutes (`journalctl -u section9-dispatch`).

**VPS step 5: Cloudflare.** `hq.sectionnine.dev` on the VPS tunnel points at
`http://localhost:9119` (the dashboard), with its path `^/board` at
`http://localhost:8090`, behind an Access application that admits Petter's email
only. The dashboard can edit Hermes's `.env` and open a shell: treat it like SSH,
never widen the policy, and never publish the hostname without Access.

**VPS step 6: updates and `--accept`.** `section9-sync.timer` (every 5 min)
applies the tip of `origin/main` when all of these hold:

1. it is a fast-forward from the commit last applied;
2. every check in `REQUIRED_CHECKS` (`vps/sync.sh`) succeeded on that SHA, run by GitHub Actions;
3. it has been on `main` for 30 minutes (the soak);
4. it changes no protected file, or each one it changes is pinned by sha256 in
   the root-only `/etc/section9/pins.toml`.

The protected set is `PROTECTED` at the top of `vps/sync.sh`: what runs as root,
the compose file, the CI workflows and anything named `sudoers`. A
`vps/compose.yaml` change that only moves image tags or digests needs no pin.
After reading a protected change:
```bash
sudo /opt/agent-manager/vps/sync.sh --accept
```
`/etc/section9/sync.toml` (optional, root-only) can add protected prefixes
(`protect = [...]`) and set `soak_minutes`. The sync refuses a dirty checkout and
stops retrying a commit after 3 failed applies. There is no auto-rollback: merge
a revert.

**The Sync issue** in `section9-hq` is kept current by every tick: what was
applied or is waiting, the routines and dispatch timers (`STALLED` after 30 min
without firing), whether the Hermes gateway answers on 8642, and whether
`/etc/section9` is root-only.

Hermes owns `/opt/data/config.yaml`; the keys in `hermes/config.yaml` are merged
over it on every container start, and the sync restarts Hermes after a `hermes/`
change.

## Root-only limits

`/etc/section9/limits.toml` is optional and outside the repo, so a commit can't change it.
```toml
# /etc/section9/limits.toml
preamble = "..."              # guardrail text put in front of every run
daily_cap_usd = 1.5           # no new run once today's OpenRouter usage reaches this (code default 1.50, 0 = off)
cash_multiplier = 1.266       # fees and VAT, shown beside usage in Spend and Capacity
lanes = 1                     # 2 turns on the second lane (docs/CAPACITY.md)

[timeout_sec]                 # ceilings; agents/roster.toml can only lower them
default = 3600
Tachikoma = 10800

[models]                      # the only non-default ids that may be sent at all
allow = ["deepseek/deepseek-v4.1-flash", "deepseek/deepseek-v4-pro", "anthropic/claude-sonnet-5.5"]
# Ishikawa = "..."            # pins one agent; the pin wins over the roster

[spend]                       # USD per agent per UTC month; the task is blocked at the ceiling
Ishikawa = 8.0
Tachikoma = 5.0
```
A model outside `allow`, and any xAI model, is refused and the default runs.
A new non-default model also needs its ZDR providers under
`provider_routing.models` in `hermes/config.yaml`.

`/etc/section9/briefs/<Name>.md`, if it exists, replaces that agent's brief.

## The dispatcher

- Picks `priority:high`, then unlabelled, then `priority:low`, oldest first. A
  task waiting 12 h moves up a level; a low one waiting 48 h goes to the top.
- `agent:any` goes to the least recently active agent that may take it. An
  unknown `agent:` label is blocked with a comment.
- A run that hits its timeout is left `status:blocked` with its partial output;
  set it back to `status:todo` to run again.
- Routines come from `agents/roster.toml` (all off today) and the root-only
  `/etc/section9/routines.private.toml` (`[[routines]]` with `agent`, `title`,
  `description`, `cron`, `timezone`).

## Timers

| Timer (`section9-`) | When | Does |
|---|---|---|
| `dispatch`, `dispatch-lane1` | every 30 s | run tasks |
| `routines` | every 2 min | open routine issues |
| `sync` | every 5 min | apply `main` |
| `hq-status`, `hq-crew` | 2 min, 10 min | the pages' `status.json`/`board.json`; crew page and dashboard themes from ghost-in-the-machine |
| `spend`, `cpu` | hourly | the **Spend** and **CPU credits** issues |
| `capacity` | daily | the **Capacity** issue (docs/CAPACITY.md) |
| `health` | 05:00 Stockholm | build five repos, the **Health run** issue (`scripts/health-run.sh`, `--dry-run` to try) |
| `sca` | Monday 05:30 UTC | CVSS 7+ and KEV advisories for pinned versions, the **Supply-chain** issue (`vps/sca-watch.py`, `--images` with trivy) |
| `cloudflared`, `container-runtime-patch` | every 6 h | install those packages once a release is 24 h old |

For a major CVE in cloudflared, install now (inside the 72 h rule):
```bash
sudo /opt/agent-manager/vps/cloudflared-patch.sh --status    # or --dry-run, then --now
```

## The hq pages

The `hq` container serves the crew page on `127.0.0.1:8090` (the waits board at
`/board`) and the board alone on `127.0.0.1:8091`, meant for its own hostname.
`board.sectionnine.dev` has no DNS record yet (checked 22 Dec); if it is added,
create its Access application first. Private tasks show as "On a private task":
issues labelled `private`, and titles matching a term in
`/etc/section9/crew-deny.txt`. The board page is a copy from
ghost-in-the-machine: see [`vps/board/README.md`](../vps/board/README.md).

## Troubleshooting

- **Hermes unreachable** (ECONNREFUSED 8642): nothing restarts it by itself. Read
  the Sync issue's Hermes line, then
  `cd /opt/agent-manager/vps && docker compose logs --tail 100 hermes && docker compose restart hermes`.
- **A task keeps blocking with no output:** the run after a block uses a fresh
  Hermes session; if it still fails, open a new issue for the same task.
- **Hermes can't SSH to the sandbox:** check `/opt/data/ssh/` in the `hermes`
  container (owner 10000, `0400`). After deleting the `sandbox-hostkeys` volume:
  `docker compose exec hermes ssh-keygen -R sandbox`.
- **Slow builds:** the CPU caps are deliberate (Hostinger's credit budget). Change
  them in `vps/compose.yaml` and `SANDBOX_CORES`/`HERMES_CORES`
  (`vps/dispatcher/cpu.py`) together.
- **Stop everything:**
  `systemctl disable --now section9-dispatch.timer section9-dispatch-lane1.timer section9-routines.timer`.

## What the Hetzner VM runs now

flight-tracker (see its `deploy/hetzner/README.md`) and the portfolio: one nginx
container on `127.0.0.1:8081`, behind the VM's cloudflared tunnel
(`deploy/cloudflared/portfolio-ingress.yaml` records the hostname rule).

`agent-manager-sync.timer` (every 5 min, `deploy/vm-sync.sh`) applies this repo's
`main` once CI is green, and on every tick pulls the portfolio: the image of
portfolio `main`'s commit, once its CI is green, pinned by digest.
Anyone who can merge to either `main` can change what runs there, so both need a
PR. Install once, as root: `bash /opt/agent-manager/deploy/install-sync.sh`.
```bash
journalctl -u agent-manager-sync -n 50
cat /var/lib/agent-manager/sync-state.json
curl -fsS http://127.0.0.1:8081/healthz
systemctl disable --now agent-manager-sync.timer    # pause
```
