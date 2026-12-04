# Design

> **31 Oct 2026: Paperclip and the agent stack are being removed from the Hetzner
> VM.** It keeps flight-tracker and `agent-manager-sync.timer` only; the agents
> move to a VPS. This document describes the stack as it was on Hetzner. See
> [migration-vps.md](migration-vps.md) and RUNBOOK.md, "What the VM runs now".

## What this is for

Petter runs a small fleet of AI agents on the same Hetzner VM as
flight-tracker. Claude, in Claude Code sessions on Petter's plan, coordinates
them: it writes briefs, reviews work, merges, and reports. Cheap models
on OpenRouter do the bulk of the work:

- **Tachikoma, nightly builder:** each night, picks a new game idea in a mainstream
  language (TypeScript by default), builds it in `ghost-in-the-machine`, and leaves a preview
  link for the morning. The goal is a game released (merged and live) every night.
- **Ishikawa, researcher and read-only ops:** research tasks and reports, plans
  for hard tasks, Ponytail review and audit, and a read-only watch over the stack
  (Saito's duties, merged in on 14 Nov).
- **Batou, coder:** small fixes and first drafts in `ghost-in-the-machine`.
- **Togusa, QA and UI/UX reviewer:** builds every agent PR, uses it in a
  headless browser on desktop and phone, and gives the verdict the merge
  waits for. Also the backup coordinator when Claude is unavailable.

Tachikoma works overnight only; everyone else works whenever a task arrives
(Petter, 30 Oct).

Names come from Section 9 in *Ghost in the Shell* (Claude is the Major, Petter
the Chief); see [agents/README.md](../agents/README.md) for avatars and personalities.

## Architecture

```mermaid
flowchart TD
  P[Petter] -->|Claude app| C[Claude: coordinator<br/>check-ins 07:47 · 11:47 · 18:47]
  C -->|Paperclip API via Cloudflare Access| PC[Paperclip<br/>org chart · tasks · budgets · routines]
  P -->|browser via Cloudflare Access| PC
  PC -->|hermes_gateway, localhost| H[Hermes gateway<br/>holds the OpenRouter key]
  H -->|model calls| OR[OpenRouter<br/>ZDR only, no xAI, $20/month key]
  H -->|SSH: commands, no provider keys| S[Sandbox container<br/>git, toolchains, workspace]
  S -->|branches + PRs| G[GitHub: ghost-in-the-machine]
  G -->|Pages| W[Morning preview]
  C -->|review + merge| G
```

| Container | Image | Memory cap | Notes |
|---|---|---|---|
| `postgres` | `postgres:17-alpine` (digest pinned) | 256 MB | Paperclip's database |
| `paperclip` | `ghcr.io/paperclipai/paperclip:2026.1023.0` (digest pinned) | 768 MB | UI and API on `127.0.0.1:3100`; cloudflared publishes it as `hq.sectionnine.dev` |
| `hermes` | `nousresearch/hermes-agent:v0.22.5` (digest pinned) | 512 MB | Gateway API on port 8642. It shares `paperclip`'s network namespace, so Paperclip reaches it on loopback, the only plain-HTTP target Paperclip allows. |
| `sandbox` | built from `sandbox/Dockerfile` | 1.5 GB (+0.5 GB swap), 1.5 CPU | Where agent commands run, reached over SSH. Holds the GitHub token, never the OpenRouter key. Has Node, Playwright with headless Chromium (`shoot`), and the pinned Ponytail and Impeccable skills. |

**Memory.** The VM has 3.8 GB of RAM and 4 GB of swap. Flight-tracker uses about
0.6–0.8 GB after #132, and the OS plus cloudflared about 0.4 GB. The caps add
up to 3 GB, but they are ceilings, not usage: idle, the stack should sit around
1–1.5 GB. Builds that spike use swap. `vm.swappiness=10` keeps flight-tracker in
RAM. Every container is capped, so a runaway build is OOM-killed inside its
container and can't take flight-tracker with it. The coordinator watches
`/api/ops/stats` and flags pressure.

**The browser.** The sandbox has Playwright's headless Chromium shell, one
browser at a time: `shoot` (and anything else, through
`flock /tmp/browser.lock`) waits for the one before. It runs headless with
`--no-sandbox --disable-dev-shm-usage`, a 90 s limit that kills the whole
process group, and `nice`. Measured: a `shoot` of a night's app peaks at about
0.25 GB for the whole container, well inside its 1.5 GB cap. Deploys showed
1.5 of 3.7 GB available with the stack idle, so a browser leaves about 1.2 GB.
The sandbox's swap is capped at 0.5 GB, so a runaway page is OOM-killed in
the sandbox instead of pushing flight-tracker out of RAM.

## Deploys

The VM pulls; nothing pushes to it. This keeps the Major off SSH and out of
the VM's secrets.

1. A PR merges to `main` and CI runs on the merge commit.
2. `agent-manager-sync.timer` starts `agent-manager-sync` every 5 minutes. It
   fetches `main` and exits unless there is a commit it hasn't applied.
3. It reads the commit's check runs from GitHub's public API and waits until the
   required ones all succeeded. It refuses a dirty working tree, a `main` that
   was force-pushed, and a commit that has already failed three times.
4. It fast-forwards `/opt/agent-manager`, runs `docker compose up -d --build`,
   restarts Hermes if Paperclip's container was replaced, waits for Paperclip's
   health check and runs `scripts/paperclip-apply.py`.
5. It records the result in `/var/lib/agent-manager/sync-state.json` and posts a
   comment on the `Deploys` issue in Paperclip: commit, result, duration and the
   roster changes (or the end of the error). There is no automatic rollback.

Anyone who can merge to `main` can run code as root on the VM, so `main` is
protected by a ruleset (PR required, green CI). Setup is in
[RUNBOOK.md](RUNBOOK.md), step 10.

The same script also pulls the **portfolio** (docs/DECISIONS.md, 2026-11-01).
On every tick, before the early exits above and independently of this repo's
`main`, `portfolio_sync` reads portfolio `main` with a `git ls-remote`, waits
for that commit's CI, pulls `ghcr.io/petterfranzen/portfolio:sha-<sha>`, reads
the digest back, writes it to `/var/lib/agent-manager/portfolio.env` and
recreates the one container in `deploy/portfolio/compose.yaml` on
`127.0.0.1:8081`. A portfolio failure is logged and retried on the next tick;
it never holds up agent-manager's own sync. The image is pinned by digest at
run time, so a moved tag cannot change what runs.

## Models (OpenRouter, ZDR endpoints only)

| Use | Model | $/M tokens in / out |
|---|---|---|
| Default for every agent | `deepseek/deepseek-v4.1-flash` | 0.05 / 0.19 |
| Batou, Ishikawa, Togusa (efficiency trial, 3 Dec; ZDR via Relace or DeepInfra) | `deepseek/deepseek-v4-pro` | 0.89 / 1.51 (Relace) to 1.95 / 3.90 (DeepInfra priority) |
| Fallback 1, backup coordinator | `z-ai/glm-5.3-flash` | 0.15 / 0.50 |
| Fallback 2 | `minimax/minimax-m3` | 0.30 / 1.20 |
| Fallback 3 (Claude via Bedrock/Vertex) | `anthropic/claude-haiku-5.5` | 0.10 / 0.50 |

These were chosen from OpenRouter's ZDR endpoint list on 2026-10-26.
Harness-Bench (arXiv 2605.27922) scored Hermes with DeepSeek-V4-Flash and
GLM-5.3-Flash at about 67, level with frontier models in other harnesses. The
best harness depends on the model, so the coder agent may move to OpenCode
later. Paperclip supports it, and the switch is per agent.

Account settings, done 2026-10-26:
- ZDR enforced for all providers. Google is "safety retention allowed", so Gemini stays available through Vertex.
- No training, no data sharing.
- The key has a $20 monthly budget.

**No xAI models.** That's Petter's choice: SpaceXAI ZDR is on, `provider_routing.ignore`
lists `x-ai`, and no config names an `x-ai/*` model.

### Per-agent models (section9-hq #101)

An agent may run on a model other than the default. The switch needs no second
gateway, no profile and no config rewrite: the dispatcher names the model per
request. `vps/dispatch.py` reads the agent's `model` from `agents/roster.toml`
and sends it on `/v1/chat/completions` as `{"model": "<id>", "provider":
"openrouter"}`. The gateway resolves that provider for the turn and runs the
named model for that turn only (Hermes: "per-request model selection"; a request
that sends an explicit `provider` is always honoured, so the bare-model opt-in
flag is not needed). Nothing about the running gateway changes.

Guardrails, all outside the repo where a commit cannot touch them:

- **The root-only allow-list.** `[models].allow` in `/etc/section9/limits.toml`
  is the set of ids the dispatcher may send at all. A `roster.toml` value not in
  it (an unknown id, a typo, an `x-ai/*` model) is refused and the run uses the
  default; `model_ok` also refuses any xAI id outright. A repo change therefore
  cannot pick an arbitrary or xAI model.
- **ZDR only, per model.** `provider_routing.models.<id>` in `hermes/config.yaml`
  pins each trial model to its ZDR endpoint list with `data_collection: deny`,
  `ignore: ["x-ai"]` and `sort: price`; the flat block still covers every other
  model.
- **Fallbacks fail to the cheapest model.** `fallback_providers` is ordered
  DeepSeek first, so an agent on a $2/$10 model falls to DeepSeek and never to a
  dearer model. An entry equal to the primary is skipped, so a DeepSeek agent
  falls through to GLM as before.
- **A per-agent monthly budget.** `[spend].<Name>` in the same root-only file is
  a USD ceiling; the dispatcher sums that agent's runs from the ledger for the
  UTC month (the measured `/key` delta, else a token estimate at the model's
  price) and blocks the agent's task, with a comment, when it is reached.
- **Rollback is one line.** `[models].<Name> = "deepseek/deepseek-v4.1-flash"`
  pins that agent back to the default; the roster is untouched.

The ledger records both the model that answered (`model`, from the reply's
`runtime.model` when the gateway reports one, else the reply's `model`) and the
model asked for (`model_requested`), and the Capacity issue rolls spend up by
agent *and* model.

### Hermes side-calls (section9-hq #316, #323)

Hermes makes model calls of its own besides the agent's turn. Read against
hermes-agent v0.23.3; settings in `hermes/config.yaml` under `auxiliary:`.

| Feature | When it calls | Here |
|---|---|---|
| Background review (memory/skill) | after the reply, once a run made 10 tool calls; up to 16 iterations | **off** (29 Nov): billed after the run's `/key` delta, writes gateway-wide memory no brief uses |
| Compression | in-run, at 120K tokens | on, DeepSeek on our three providers |
| Smart approvals | in-run, one 16-token verdict per flagged command | on, DeepSeek on our three providers |
| Session titles | once per session | no call (`model_upgrade_enabled: false`) |
| Delegation, fallback chain | in-run | pinned to DeepSeek first (above) |
| Prompt-cache keep-alive | only while one tool runs past 25 min | never fires (terminal timeout 600 s) |
| Curator | weekly when idle | prune only, no model (`consolidate` off) |
| Vision, MCP, goals, kanban, MoA, memory query rewrite | only when used | unused |

Aux calls do not inherit `provider_routing`, so each pinned task repeats the
DeepSeek allow-list in its own `extra_body.provider`; CI checks that any such
block keeps `data_collection: deny` and ignores `x-ai`.

## Images

`paperclip` runs a slim repackaging of the official Paperclip image, not the
official one. The official image is 3.4 GB compressed. About two thirds of that
is the global agent CLIs (claude-code, codex, opencode, gemini-cli, kimi-code)
and a provider pack for remote OpenCode/ACPX runs. Our agents use the
`hermes_gateway` adapter, so Paperclip never starts any of them, and the 83%
full VM disk can't spare the room. With them gone, nothing next to
`DATABASE_URL` can run an agent CLI.

`images/paperclip/Dockerfile` copies the application from the official image
(pinned by digest) onto the same Node base, with upstream's apt packages, user
setup, entrypoint, environment and default command. Only the CLIs and the
provider pack are left out. `.github/workflows/paperclip-image.yml` builds it
on every change, starts it against Postgres, checks that its config matches
upstream's and that the CLIs are gone, and on `main` pushes it to
`ghcr.io/petterfranzen/paperclip-slim`. Once it is published, `compose.yaml`
pins it by digest. To bump Paperclip, follow the comment at the top of the Dockerfile.

## Review and QA

```mermaid
flowchart LR
  A[Agent opens PR<br/>self-checks with shoot,<br/>attaches screenshots] -->|ready| T[Togusa: QA<br/>build, shoot desktop + phone,<br/>use it, Impeccable audit,<br/>house rules]
  A -.->|hard or risky code| SA[Ishikawa: Ponytail review]
  T -->|QA: changes needed| A
  T -->|QA: pass| M[The Major reviews<br/>CI green]
  SA -.-> M
  M -->|squash-merge| G[main → Pages]
```

1. The author self-checks with `shoot` on desktop and a 390 px phone, puts both
   screenshots in the PR and marks it ready.
2. Togusa's sweep (05:40 and 16:40 Stockholm, or a task from the Major) picks
   up ready agent PRs, builds each, opens it with `shoot`, taps through it,
   runs Impeccable's audit and critique, and checks the house rules: calm
   palette, no timers or scores, sound off until tapped, one-handed on a
   phone. He posts one comment with screenshots, findings ranked blocker /
   should-fix / nit, and `QA: pass` or `QA: changes needed`.
3. The Major merges only after `QA: pass` and green CI, unless Petter waives it.
4. Ishikawa reviews code with Ponytail when the Major asks (risky logic, larger
   changes) and audits one repo each Monday. His review is advice, not a gate.

Screenshots live on per-PR `shots/...` branches and are linked from the PR,
because GitHub's API can't attach images.

**Skills.** Ponytail (v5.3.3) and Impeccable (4.13.0, with its `impeccable`
CLI) are installed in the sandbox image under `/opt/skills`, read-only and
outside the `~/.hermes` tree Hermes's file sync owns, and the briefs tell
Ishikawa (Ponytail), Batou and Togusa (Impeccable) when to read them.
Neither is installed in Hermes itself: as Hermes plugins they would be
gateway-wide, so every agent would pay
Ponytail's per-turn rules and Impeccable's design hook would scan every
agent's writes (Ishikawa, SEC-19).

## Rules

- **Server agents never merge.** They push branches and open PRs, and the
  coordinator reviews and merges. `ghost-in-the-machine`'s `main` is protected
  by a ruleset with no bypass, so a push straight to `main` fails even with
  Petter's token.
- **Agents can reach one repo only.** A fine-grained token covers `ghost-in-the-machine`
  alone, with contents, PRs and issues read/write and Actions and statuses
  read. It has no Workflows or Administration rights, so agents can't change
  CI or settings. Flight-tracker stays with the coordinator, because a push to
  its `main` deploys to production.
- **Secrets never land in git.** The sandbox has no model keys. GitHub push
  protection is on, and a pre-push hook and CI run gitleaks. Every repo is
  public.
- **Patch rule (Petter's):** a major CVE (CVSS 7+ or CISA KEV) in anything
  running gets patched no sooner than 24 h and no later than 72 h after the fix
  is released. Images are pinned by digest, and updates come in through
  Dependabot PRs, merged only once the release is 24 h old.
- **Budgets:** the OpenRouter key stops at $20 a month. Paperclip budgets are set
  per agent (see `agents/README.md`), so one agent can't use up the month.
- **Ishikawa and Togusa change no one's code.** They plan, review and report;
  changes go through the authors, the coordinator and Petter.

## Nightly builder routine

At 01:00 Stockholm, a Paperclip routine creates a task for the nightly builder:

1. Run `python3 scripts/night-log.py` in `ghost-in-the-machine`, the history of past nights (language,
   idea, verdict, Petter's feedback, one `night.json` per night), and pick a new game idea in a
   mainstream language, TypeScript by default (see the brief). Calm games, no audio.
2. Sparse-clone: `git clone --filter=blob:none --sparse`, then
   `git sparse-checkout set <night-folder>`.
3. Build in `nights/YYYY-MM-DD-<slug>/` with a README (idea, language, how
   to run), a build script, and a static web build if the language allows it
   (WebAssembly, JS output), so it can be previewed on Pages.
4. Open a PR with a summary and desktop and phone screenshots from `shoot`.
   Togusa's 05:40 QA sweep reviews it; after `QA: pass` the coordinator
   reviews it, merges if it's sound, and sends Petter the preview link.
5. Write the night's `night.json` and stop. If it runs out of budget, it stops
   and says why.

Petter's feedback goes into the night's `night.json` verdict (wishes into `LOG.md`) and shapes the following nights.

## Coordinator interface

Claude reaches Paperclip at `https://hq.sectionnine.dev` through Cloudflare
Access, using the same `claude-ops-stats` service token as the flight-tracker
stats endpoint. Paperclip's board API key is stored in the Claude Code
environment's secrets as `PAPERCLIP_API_KEY`. The check-ins read open tasks,
results and budgets, and the coordinator writes tasks and comments. Rules for
Claude are in [`../CLAUDE.md`](../CLAUDE.md).

## Domains

`pastabake.cloud` is the public-facing domain: the portfolio on the Hetzner VM
at `www.pastabake.cloud`, with the bare domain 301-redirecting there, and
flight-tracker at `flight.pastabake.cloud` on the same VM. The homelab keeps
its own `pastabake.cloud` names (its tunnel, authentik). `sectionnine.dev` is
the agents' domain: `hq.sectionnine.dev` on the VPS, `ops.sectionnine.dev` for
its status page.

## Open items

- OpenCode as the coder's runtime, after a week of data.
- SSH from the CachyOS desktop (the laptop attempt failed).
