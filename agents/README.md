# Agents

Each file here is a Section 9 agent's instructions. `roster.toml` lists the
agents, their models, avatars and routines; `vps/dispatch.py` on the VPS reads
it and sends each brief to Hermes as the agent's instructions (see
docs/RUNBOOK.md).

The team is named after Section 9 in *Ghost in the Shell*. Petter is **the
Chief**, Claude (the coordinator) is **the Major** (avatar: `avatars/major.png`; the Major isn't a Paperclip agent), and the agents are:

| | Name | Role | Brief | Reports to | Monthly budget | Wakes on |
|---|---|---|---|---|---|---|
| <img src="avatars/tachikoma.png" width="48"> | **Tachikoma** | Nightly builder | [nightly-builder.md](nightly-builder.md) | The Major | $4 | Routine, 01:00 Stockholm (overnight only) |
| <img src="avatars/batou.png" width="48"> | **Batou** | Coder | [coder.md](coder.md) | The Major | $4 | Assigned tasks |
| <img src="avatars/ishikawa.png" width="48"> | **Ishikawa** | Researcher and read-only ops (Saito merged in, 14 Nov) | [researcher.md](researcher.md) | The Major | $8 | Routine, 06:30 Stockholm (ops report); assigned research, plans and reviews |
| <img src="avatars/togusa.png" width="48"> | **Togusa** | QA and UI/UX reviewer; backup coordinator | [backup-coordinator.md](backup-coordinator.md) | The Major | $3 | QA sweep 05:40 and 16:40 Stockholm; assigned PRs |

**Copying Tachikoma:**
- Hire another agent with the same brief and adapter settings, named
  `Tachikoma 2`, `Tachikoma 3` and so on, reporting to the Major.
- Give each copy its own routine, staggered (for example 01:00, 01:20 and 01:40
  Stockholm), and its own budget. The copies share the nightly builder's $4
  unless Petter raises the OpenRouter key's $20 cap.
- Copies are safe in parallel: separate run folders, separate branches, and the
  Major merges.

Each brief opens with a short personality. It sets the agent's voice in
comments and PRs, never its quality bar or rules.

**Avatars** are original drawings in `avatars/` (SVG sources made by
`make.py`, rendered to 512 px PNGs by `render.js`). The roster
script uploads them through Paperclip's API (runbook step 7).

The budgets add up to the company's $19, under the OpenRouter key's $20 cap.
Paperclip stops an agent at its budget, and the key stops everything at $20.

Each agent also has a daily run cap -- `runs_per_day` in `roster.toml`, code
default 2 (#205 item 6). Once an agent has run its cap in a UTC day the
dispatcher skips it and leaves its tasks for tomorrow. 0 means no cap: during the
efficiency trial Batou and Togusa have none, and the $1.50/day key cap
(`daily_cap_usd`) plus the per-agent `timeout_sec` keep a day's spend inside the budget.

Pacing, too, is a code default now (#205 item 4): `vps/dispatch.py` holds only
`priority:low` work when the month is ahead of the line, so the nightly build
and bugs still run. A root-only `[pacing] enabled = false` in
`/etc/section9/limits.toml` is the only way to opt out.

Everyone but Tachikoma works whenever a task arrives. Agent PRs merge only
after Togusa's `QA: pass` (docs/DESIGN.md, "Review and QA").

**Rules every agent follows (repeated in each brief):**
- Never merge. Open a PR and stop. The coordinator merges.
- Never commit secrets. The repo is public. The pre-push hook and push
  protection will block it, but don't rely on them.
- Work only in `petterfranzen/ghost-in-the-machine`. You have no access to
  anything else.
- Stop and report when blocked, out of budget or unsure. Don't guess around it.
