# Runbook: the two servers

| Server | Runs | Updated by |
|---|---|---|
| Hostinger VPS | Section 9: Hermes, the sandbox, the `hq` pages (`vps/compose.yaml`), and the `section9-*` timers; once set up, it keeps the apps' backups | `section9-sync`, from this repo's `main` |
| Hetzner VM | flight-tracker and the dinner planner (own repos and deploys), the portfolio, the games and Vim Quest | `agent-manager-sync` for the last three |

Secrets live in root-only files on the servers and in Petter's password manager.
Nothing here is typed into chat.

## Section 9 is mothballed

Retired on 29 December 2026 (docs/DECISIONS.md). The VPS sections below describe the
full setup, for bringing it back.

- **Stopped on 29 December:** the containers `hermes`, `sandbox` and `hq`, with a stop
  of the `section9` Docker project from Hostinger's side. Docker leaves them off after a
  restart. `hq.sectionnine.dev` no longer answers.
- **Off once `vps/install-units.sh` is accepted on the VPS** (`sudo
  /opt/agent-manager/vps/sync.sh --accept`; the sync applies it at its next run after
  the soak): the timers `dispatch`, `dispatch-lane1`, `routines`, `health`, `hq-status`,
  `hq-crew`, `spend`, `cpu`, `capacity` and `sca`. Their issues in `section9-hq` then stop
  being updated. Until then `health` still starts a sandbox container every day at 05:00
  Stockholm, builds the five repos and removes it again.
- **Still running:** `sync`, and `cloudflared` and `container-runtime-patch`, which keep
  those packages patched; Ubuntu's own updates cover the rest. None of them needs the
  agents' GitHub token.
- **The Sync issue** reports Hermes as down and the agent timers as stalled: expected.
  Once the agents' GitHub token is revoked it stops being updated; the sync itself goes on
  (`journalctl -u section9-sync`).
- **Kept:** the volumes, `/etc/section9` and the images.

**Two things start everything again. Don't do them by accident:**
- merging a change under `sandbox/` or `hermes/`, or to `vps/compose.yaml` (the sync runs
  `docker compose up`; Dependabot is off for them for the same reason);
- running `vps/install.sh`, also as the "by hand" update below.

**To bring it back:**
1. Put credit on OpenRouter. If the keys were revoked, put new ones in
   `/etc/section9/hermes.env` and `sandbox.env` ("VPS step 1").
   Set `daily_cap_usd` in `/etc/section9/limits.toml` to what may be spent a day: it was
   left at 6.00, December's temporary value.
2. Revert the PR that switched the timers off (#177): that restores the timers, their test
   and Dependabot. In the same PR, update the pinned images, which got no updates meanwhile.
3. When it is merged and CI is green, read the diff, then on the VPS:
   `sudo git -C /opt/agent-manager pull --ff-only && sudo /opt/agent-manager/vps/install.sh`.
   It builds and starts the containers, turns the timers on and pins the files.
   It also removes every Traefik container on the server: if something new uses Traefik by
   then, change that step of `install.sh` first.
4. Check as in "VPS step 4".

## Setting up the VPS

**VPS step 1: packages and secrets.** As root (`install.sh` stops without Docker):
```bash
apt-get update && apt-get install -y docker.io docker-compose-v2 git openssl openssh-client
systemctl enable --now docker
```
In `/etc/section9/` (root, `0700`):

| File | Holds | Owner, mode |
|---|---|---|
| `hermes.env` | `OPENROUTER_API_KEY`, `API_SERVER_KEY` (the dashboard login is added by `install.sh`) | root `0600` |
| `sandbox.env` | `GH_TOKEN`: the agents' fine-grained token | root `0600` |
| `hermes_ssh_key` | Hermes's key into the sandbox | uid 10000 `0400` |
| `sandbox_authorized_keys` | its public half | root `0644` |

`GH_TOKEN` is a fine-grained token for the repos in CLAUDE.md ("Safety") plus
Issues read and write on `section9-hq`. Permissions: Contents, Pull requests and
Issues read and write; Actions and Commit statuses read. **Never Workflows or
Administration**, so agents can't change CI or repository settings. To make the
files anew:
```bash
( umask 077; mkdir -p /etc/section9 && cd /etc/section9
  read -rsp 'OpenRouter key: ' K; echo
  printf 'OPENROUTER_API_KEY=%s\nAPI_SERVER_KEY=%s\n' "$K" "$(openssl rand -hex 32)" > hermes.env
  read -rsp 'GitHub token: ' K; echo
  printf 'GH_TOKEN=%s\n' "$K" > sandbox.env
  ssh-keygen -t ed25519 -N '' -C hermes -f hermes_ssh_key
  mv hermes_ssh_key.pub sandbox_authorized_keys
  chown 10000 hermes_ssh_key && chmod 400 hermes_ssh_key && chmod 644 sandbox_authorized_keys )
```

**VPS step 2: the board.** The private repo `section9-hq` with labels
`agent:<name>`, `status:todo|working|review|done|blocked` and
`waits:petter|major|qa|agent|task`.

**VPS step 3: install** (safe to re-run; it stops at the first problem and says why;
it starts the agents, so not while Section 9 is mothballed):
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
Then (only if Section 9 is brought back) open an issue labelled `agent:ishikawa`,
`status:todo`: it should get a
comment and a new status within a few minutes (`journalctl -u section9-dispatch`).

**VPS step 5: Cloudflare.** Install cloudflared as the tunnel's page in Zero Trust
shows (`cloudflared service install <token>`). First add an Access application for
`hq.sectionnine.dev` that admits Petter's email only; then point the hostname at
`http://localhost:9119` (the dashboard), with its path `^/board` at
`http://localhost:8090`. The dashboard can edit Hermes's `.env` and open a shell:
treat it like SSH, never widen the policy, and never publish the hostname without
Access.

The dashboard is off (`HERMES_DASHBOARD: "0"` in `vps/compose.yaml`, since
15 Dec), so only `/board` answers on that hostname. Its login, for when it is back
on: `sudo grep DASHBOARD /etc/section9/hermes.env`. To rotate it, delete the three
`HERMES_DASHBOARD_BASIC_AUTH_*` lines, run `vps/install.sh`, then
`docker compose -f /opt/agent-manager/vps/compose.yaml up -d hermes`. Keep
`dashboard.public_url` in `hermes/config.yaml` set: it makes the login mandatory.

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
a revert. Why it refused or failed, and updating by hand (not while Section 9 is
mothballed: `install.sh` starts the agents; it ends with
`--accept`, which pins the protected files, so read the diff first):
```bash
journalctl -u section9-sync -n 20
git -C /opt/agent-manager fetch && git -C /opt/agent-manager diff HEAD origin/main   # read it
git -C /opt/agent-manager pull --ff-only && /opt/agent-manager/vps/install.sh
```

**The Sync issue** in `section9-hq` is kept current by every tick: what was
applied or is waiting, the routines and dispatch timers (`STALLED` after 30 min
without firing), whether the Hermes gateway answers on 8642, and whether
`/etc/section9` is root-only.

Hermes owns `/opt/data/config.yaml`; the keys in `hermes/config.yaml` are merged
over it on every container start, and the sync restarts Hermes after a `hermes/`
change.

## Root-only limits

`/etc/section9/limits.toml` is optional and outside the repo, so a commit can't change it.
The Major can change `daily_cap_usd` through the Hostinger connector (docs/DECISIONS.md, 27 Dec).
It was left at 6.00 when Section 9 was retired; the normal value is 2.40.
```toml
# /etc/section9/limits.toml
preamble = """
You are read-only outside your task's repository: no change to /opt/agent-manager,
/etc/section9 or /var/lib/section9, and none to your own brief.
"""                           # guardrail put in front of every run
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
- To send a task back: comment on the board issue, beginning with
  "Review of", then set `status:todo`. The agent sees the newest such comment above
  the task text; it sees no other comments.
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

- `/board` and its `board.json` show **real titles, links, "Waits on" notes and
  money, `private` issues included**. Their only protection is the Access
  application on the hostname: never route either port without one.
- `status.json` on 8090 is redacted (a `private` label or a term in
  `/etc/section9/crew-deny.txt` shows "On a private task"; without that file,
  "On a task") and has no public route.
- `board.sectionnine.dev` has no DNS record yet (checked 22 Dec). To add it:
  Access application first, then the public hostname to `localhost:8091`, then
  delete the `^/board` route.
- The board page is a copy from ghost-in-the-machine: see
  [`vps/board/README.md`](../vps/board/README.md).

```bash
curl -s localhost:8090/status.json | head
curl -s localhost:8091/board.json | head
ssh -L 8090:localhost:8090 <vps>     # from your computer: view the crew page
```

## Troubleshooting

- **Hermes unreachable** (ECONNREFUSED 8642): nothing restarts it by itself. Read
  the Sync issue's Hermes line, then
  `cd /opt/agent-manager/vps && docker compose logs --tail 100 hermes && docker compose restart hermes`.
  Check: `curl -s http://127.0.0.1:8642/v1/models` (any answer, even 401, is up).
- **A task keeps blocking with no output:** the run after a block uses a fresh
  Hermes session; if it still fails, open a new issue for the same task.
- **Hermes can't SSH to the sandbox:** check `/opt/data/ssh/` in the `hermes`
  container (owner 10000, `0400`) and `docker compose logs sandbox`. After deleting
  the `sandbox-hostkeys` volume: `docker compose exec hermes ssh-keygen -R sandbox`.
- **Slow builds:** the CPU caps are deliberate (Hostinger's credit budget). Change
  them in `vps/compose.yaml` and `SANDBOX_CORES`/`HERMES_CORES`
  (`vps/dispatcher/cpu.py`) together.
- **A run's process was lost:** `journalctl -k --since '<time>' | grep -iE 'oom|killed process'`
  and `docker inspect -f '{{.Name}} oom={{.State.OOMKilled}} restarts={{.RestartCount}}' $(docker ps -aq)`.
- **A browser hangs:** `shoot` kills its own after 90 s; else
  `docker compose exec -u agent sandbox pkill -x chrome-headless`.
- **Memory or disk tight:** `docker stats --no-stream`, `docker system df`.
- **Stop everything:**
  `systemctl disable --now section9-dispatch.timer section9-dispatch-lane1.timer section9-routines.timer`.

## Backups of the apps

Scripts in `backup/`; Petter's steps are on the private board (section9-hq #647). Not
set up yet (30 December 2026).

- **What:** every night the Hetzner VM copies flight-tracker's accounts, favourites and
  watched flights, and all of dinner-planner. It checks each copy, encrypts it with age
  and sends it over SSH to the VPS, which keeps the newest 14 per app.
- **Who can do what:** the VM's key can only hand in a file, at most one per app per UTC
  day (`receive.sh`, a forced command). It cannot list, read or delete. The VPS has
  no way in to the VM. The private key is only in Petter's password manager.
- **Set up:** `sender.sh prepare` on the VM, then the command it prints on the VPS
  (`receiver.sh install`), then the one that prints on the VM (`sender.sh connect`).
- **Undo:** `sender.sh remove` and `receiver.sh remove`; the copies stay.
- **After a change in `backup/`:** the syncs only update the checkout. Run
  `sudo /opt/agent-manager/backup/sender.sh prepare` on the VM, or
  `sudo /opt/agent-manager/backup/receiver.sh install` on the VPS, without a key, to put
  the new version in use. Nothing is sent; run `status` the morning after.
- **Open one:** `restore.sh`, on Petter's computer. Its header says how to put a copy back.
  For flight-tracker that is `putback-flight-tracker.sh`: it replaces the accounts and
  lists in the running app's database in one transaction, signs everybody out, and saves
  what was there first in `/root/flight-before-<time>.sqlite3`, which goes back the same way.
- **Nobody is told yet when backups stop.** flight-tracker's health answer must first show
  `/var/lib/offsite-backup/status.json`, and the daily check-in must flag over 36 hours.
  Until then, only `status` shows it.

```bash
sudo offsite-backup.sh status                 # on the VM: age of each last backup, fails over 36 h
sudo journalctl -u offsite-backup -n 30       # on the VM: what went wrong
sudo ls -lR /srv/app-backups/files            # on the VPS: the copies
```

If the VPS is retired, the backups end with it: set up another place first.

## What the Hetzner VM runs now

flight-tracker (see its `deploy/hetzner/README.md`) and the portfolio: one nginx
container on `127.0.0.1:8081`, behind the VM's cloudflared tunnel. Also the dinner planner
(8083, its own repo), and, once set up (below), two more static sites:

| Site | Package (tag `live`) | Port | Address |
|---|---|---|---|
| games | `ghcr.io/petterfranzen/ghost-in-the-machine` | 8082 | `games.marblehouse.tech` |
| vim-quest | `ghcr.io/petterfranzen/nvim-trainer` | 8085 | `vim.marblehouse.tech` |

`agent-manager-sync.timer` (every 5 min, `deploy/vm-sync.sh`) applies this repo's
`main` once CI is green, and on every tick pulls the portfolio: the image of
portfolio `main`'s commit, once its CI is green, pinned by digest.
Anyone who can merge to either `main` can change what runs there, so both need a
PR.

For the games and Vim Quest it asks the package registry which image the tag `live`
points at. A new one first runs beside the site on a spare port. When it is healthy it
replaces the running one, by digest; if it then fails, the previous one goes back. A
missing tag, a private package or a broken image leaves the running site alone.

**The gate for these two is their own CI.** The server doesn't check GitHub: it runs
whatever `live` points at. CI must move the tag only from `main` and only after all
checks are green. Anyone who can push to the package, or change the workflow that does,
decides what runs there, so keep that workflow to `main`, and package write access to that
repo alone. The container has no volumes or secrets, few rights, 64 MB of memory and
half a CPU core, but it can reach the internet and write to the server's disk, and a bad image could show visitors anything under that address.

### Put the games and Vim Quest online (Petter, once)

Do this after both repos have published their first image. The order doesn't matter.

1. **Make the two packages public.** On GitHub: your profile, **Packages**,
   `ghost-in-the-machine`, **Package settings**, **Change visibility**, **Public**. The same
   for `nvim-trainer`. The repos can stay private; the packages hold only the finished
   sites. *You see* the label "Public" on each package. Within about five minutes the
   server starts the site. **This can't be undone**: GitHub can't make a public package
   private again, only delete it.
2. **Add two routes to the tunnel.** In Cloudflare Zero Trust: **Networks**, **Tunnels**, the
   tunnel that already has `marblehouse.tech`, **Public hostnames**, **Add**:
   - `games.marblehouse.tech`, type HTTP, `localhost:8082`
   - `vim.marblehouse.tech`, type HTTP, `localhost:8085`

   *You see* both in the list, and the sites on `https://games.marblehouse.tech` and
   `https://vim.marblehouse.tech`. "502 Bad Gateway" means that the site hasn't started on
   the server yet: check step 1 and wait five minutes. **Undo:** delete the two routes; the
   addresses stop working and nothing else changes.

### Rebuild it from nothing

1. Set up the server, flight-tracker and cloudflared from flight-tracker's
   `deploy/hetzner/README.md`.
2. As root:
   ```bash
   apt-get update && apt-get install -y docker.io docker-compose-v2 git curl python3
   systemctl enable --now docker
   git clone https://github.com/petterfranzen/agent-manager /opt/agent-manager
   # Required on a new VM: the sync's old clean-up step fails without the retired
   # compose stack and stops it before the portfolio. Mark that step done.
   install -d -m 0700 /var/lib/agent-manager /var/lib/agent-manager/decommission
   touch /var/lib/agent-manager/decommission/compose-down.done
   bash /opt/agent-manager/deploy/install-sync.sh
   ```
3. The GHCR package `portfolio` must be public (the VM pulls without a token).
4. In Zero Trust, on the VM's tunnel: public hostnames `marblehouse.tech` and
   `www.marblehouse.tech` to `http://localhost:8081`
   (`deploy/cloudflared/portfolio-ingress.yaml`). Until 16 Feb 2027,
   a Cloudflare redirect rule on the `pastabake.cloud` zone sends that name and
   `www.pastabake.cloud` to `https://marblehouse.tech` (302, path and query
   kept). Match only those two names, never `*.pastabake.cloud`.

### Day to day
```bash
journalctl -u agent-manager-sync -n 50
cat /var/lib/agent-manager/sync-state.json
systemctl start agent-manager-sync                  # run now
systemctl disable --now agent-manager-sync.timer    # pause; enable --now resumes
curl -fsS http://127.0.0.1:8081/healthz             # 8082 games, 8085 vim-quest
docker compose --project-name portfolio -f /opt/agent-manager/deploy/portfolio/compose.yaml \
  --env-file /var/lib/agent-manager/portfolio.env ps
```
- **The installed sync is stale or broken:**
  `git -C /opt/agent-manager pull --ff-only && bash /opt/agent-manager/deploy/install-sync.sh`.
- **The portfolio gave up after 3 tries:** fix the cause, then
  `rm /var/lib/agent-manager/portfolio-failed`.
- **The games or Vim Quest don't update:** the log says why. "cannot read ...:live" is logged
  once and then asked again on every run, for ever. A broken image is tried three times, then
  about once an hour; to try at once, `rm /var/lib/agent-manager/games-failed` (or `vim-quest-failed`).
  To go back to an older release, move the tag `live` back to it.
- **Disk:** `docker system df`. Of the games and Vim Quest only the running image stays, plus a new
  one while it is being tried; a rejected one stays until the next release. An image that
  declares a `VOLUME` is refused.
