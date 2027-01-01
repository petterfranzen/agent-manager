# Design

## What this is for

Claude, in Claude Code sessions on Petter's Max plan, does the work on Petter's
projects. One coordination session plans, reviews, merges and reports; each repo
has its own session. Tasks are issues in the private repo `section9-hq`.

```mermaid
flowchart LR
  P[Petter] --> C[Coordination session]
  C -->|tasks| R[One session per repo]
  R -->|PR| Q[Independent Claude QA]
  Q -->|QA: pass| C
  C -->|review + merge| G[main]
```

## Section 9 (retired 29 December 2026)

Until 29 December a small fleet of AI agents on a Hostinger VPS did much of the
work, on cheap models through OpenRouter. It gets no more work or credit
([DECISIONS.md](DECISIONS.md)). Its containers are stopped; what is off, what still
runs and how to bring it back is in [RUNBOOK.md](RUNBOOK.md), "Section 9 is
mothballed". This section, "Architecture" and "Models" describe that system.

- **Tachikoma:** board tasks on the games Switchyard and Sunhouse.
- **Batou:** coder, Dinner planner first, then game code.
- **Ishikawa:** research, plans, code review and read-only ops.
- **Togusa:** QA and UI/UX review, and backup coordinator.
- **The Major** (Claude) does flight-tracker, agent-manager and portfolio itself,
  and helps wherever an agent clearly can't.

Names come from Section 9 in *Ghost in the Shell* (Petter is the Chief); see
[agents/README.md](../agents/README.md).

## Architecture (Section 9)

```mermaid
flowchart TD
  P[Petter] -->|Claude app| C[Claude: coordinator<br/>daily check-in 08:00]
  C -->|issues| B[section9-hq<br/>private repo: the task board]
  B -->|polled every 30 s| D[dispatch.py<br/>on the VPS]
  D -->|spend check| OR[OpenRouter<br/>ZDR only, no xAI]
  D -->|one run at a time| H[Hermes gateway<br/>holds the OpenRouter key]
  H -->|model calls| OR
  H -->|SSH: commands, no provider keys| S[Sandbox container<br/>git, toolchains, browser]
  S -->|comments, status| B
  S -->|branches + PRs| G[GitHub repos]
  C -->|review + merge| G
```

| Container (`vps/compose.yaml`) | Caps | Notes |
|---|---|---|
| `hermes` | 1 GB, 0.3 vCPU | Gateway API on `127.0.0.1:8642`. Its web dashboard is off since 15 Dec. |
| `sandbox` | 2 GB (+1 GB swap), 0.4 vCPU | Where agent commands run, over SSH. Holds the GitHub token, never the OpenRouter key. Node, headless Chromium (`shoot`, `visual-qa`), the Ponytail, Impeccable and frontend-visual-qa skills read-only under `/opt/skills`. |
| `hq` | 64 MB | Caddy serving the crew page and the waits board on loopback. |

A second dispatcher lane exists and is off unless the server's root-only config
turns it on (docs/CAPACITY.md).

## Claude's scheduled tasks

| Task | When (Stockholm) |
|---|---|
| Daily check-in ([check-in.md](check-in.md)) | every day, 08:00 |
| Monthly code-health check-in | 1st, 10:37 |
| Monthly documentation check | 5th, 10:37 |

All three fire into the coordination session, which has the repos and tools they need. A
new coordination session recreates them and turns the old ones off.

## Deploys

Both servers pull their code; nothing deploys to them from outside. The VPS applies agent-manager `main`
(`vps/sync.sh`); the Hetzner VM pulls the portfolio, the games and Vim Quest (`deploy/vm-sync.sh`).
For the games and Vim Quest it follows the package tag `live`, which each repo's own CI moves
when its checks are green; the server doesn't read those repos, so they can be private.
Details in [RUNBOOK.md](RUNBOOK.md). flight-tracker deploys from its own repo.

## Backups

Once set up, the Hetzner VM sends a nightly encrypted copy of flight-tracker's accounts
and lists and of dinner-planner to the VPS, with a key that can only add a file
(`backup/`, [RUNBOOK.md](RUNBOOK.md#backups-of-the-apps)).

## Models (Section 9: OpenRouter, ZDR endpoints only)

| Use | Model |
|---|---|
| Default, every agent and the side-calls | `deepseek/deepseek-v4.1-flash` |
| Fallbacks, in order | `z-ai/glm-5.3-flash`, `minimax/minimax-m3`, `anthropic/claude-haiku-5.5` |

`hermes/config.yaml` holds the routing: `data_collection: deny`, `x-ai` ignored,
and the default model limited to three named providers. **No xAI models**
(Petter's choice). The key has a monthly cap; the figure is in the Spend issue.

**Per-agent models.** The dispatcher sends a `model` from `agents/roster.toml`
(none is set today) or from the root-only `/etc/section9/limits.toml`, and only
ids on that file's `[models].allow` list (RUNBOOK).

**Hermes side-calls** (`auxiliary:` in `hermes/config.yaml`): compression and
smart approvals run on the default model and providers, since aux calls don't
inherit `provider_routing`; the post-turn background review and model-written
session titles are off.

## Review and QA

```mermaid
flowchart LR
  A[Repo session opens PR<br/>with screenshots] --> T[Independent QA: build, use it<br/>on desktop and phone]
  T -->|QA: changes needed| A
  T -->|QA: pass| M[The Major reviews<br/>CI green]
  M -->|squash-merge| G[main]
```

The merge rules, including who may give a `QA: pass`, are in
[../CLAUDE.md](../CLAUDE.md). What QA checks is still Togusa's old brief
([agents/backup-coordinator.md](../agents/backup-coordinator.md)). Screenshots
live on per-PR `shots/...` branches, because GitHub's API can't attach images.

## Rules

- **Server agents never merge.**
- **Section 9's token reaches**, until it is revoked, `ghost-in-the-machine`, `nvim-trainer`, `portfolio`,
  `dinner-planner`, `flight-tracker` and issues in `section9-hq`, not
  agent-manager: it holds their own guardrails.
- **Secrets never land in git.** The sandbox has no model keys; a pre-push hook
  and CI run gitleaks.
- **Patch rule (Petter's):** a release is installed once it's 24 h old; a major
  CVE fix (CVSS 7+ or CISA KEV) within 72 h. Images are pinned by digest.

## Addresses today

| Address | What |
|---|---|
| `marblehouse.tech`, `www.marblehouse.tech` | portfolio, Hetzner VM |
| `flight.marblehouse.tech` | flight-tracker, same VM |
| `dinner.marblehouse.tech` | Dinner planner, same VM; installs new releases from `main` by itself every 5 minutes |
| `games.marblehouse.tech` | the games (ghost-in-the-machine), same VM, once set up |
| `vim.marblehouse.tech` | Vim Quest (nvim-trainer), same VM, once set up |
| `hq.sectionnine.dev` | the VPS, behind Cloudflare Access |

Of the old names, `pastabake.cloud` and `www.pastabake.cloud` redirect to
`marblehouse.tech`, and `flight.pastabake.cloud` still answers side by side.
`pastabake.cloud` expires 16 Feb 2027 (section9-hq #371).
