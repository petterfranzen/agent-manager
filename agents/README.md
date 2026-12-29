# Agents

> **Retired on 29 December 2026** (docs/DECISIONS.md): these agents get no more
> work. The briefs and the roster stay so they can be brought back.

Each file here is a Section 9 agent's instructions. `roster.toml` lists the
agents, their models, timeouts, run caps and routines; `vps/dispatch.py` on the
VPS reads it and sends each brief to Hermes (docs/RUNBOOK.md).

The team is named after Section 9 in *Ghost in the Shell*. Petter is **the
Chief**, Claude (the coordinator) is **the Major** (`avatars/major.png`), and the
agents are:

| | Name | Role | Brief | Runs per day | Timeout |
|---|---|---|---|---|---|
| <img src="avatars/tachikoma.png" width="48"> | **Tachikoma** | Game developer: Switchyard and Sunhouse | [nightly-builder.md](nightly-builder.md) | 8 | 3 h |
| <img src="avatars/batou.png" width="48"> | **Batou** | Coder: Dinner planner first, then game code | [coder.md](coder.md) | 12 | 40 min |
| <img src="avatars/ishikawa.png" width="48"> | **Ishikawa** | Researcher and read-only ops | [researcher.md](researcher.md) | 6 | 1 h |
| <img src="avatars/togusa.png" width="48"> | **Togusa** | QA and UI/UX reviewer; backup coordinator | [backup-coordinator.md](backup-coordinator.md) | 12 | 40 min |

- Runs per day are raised until 31 December 2026 (Petter, 27 Dec); 4, 4, 1 and 4 again from 1 January.
- All run on the default model (`deepseek/deepseek-v4.1-flash`) and take board
  tasks at any hour. All timed routines in the roster are off (`active = false`).
- Money limits: the OpenRouter key's monthly cap, and `daily_cap_usd` and `[spend]`
  in the root-only `limits.toml`. The roster's `budget_monthly_cents` is only displayed.
- `priority:low` work is held while the month's spend is ahead of the line
  (docs/CAPACITY.md).

Each brief opens with a short personality. It sets the agent's voice in
comments and PRs, never its quality bar or rules. **Avatars** are original
drawings: SVGs made by `avatars/make.py`, rendered to PNG by `avatars/render.js`.

**Rules every agent follows:**
- Never merge. Open a PR and stop. The coordinator merges.
- Never commit secrets.
- Work only where the agents' token reaches: `ghost-in-the-machine`,
  `nvim-trainer`, `portfolio`, `dinner-planner`, `flight-tracker`, and issues in
  `section9-hq`. Agent PRs merge only after a `QA: pass`
  (docs/DESIGN.md, "Review and QA").
- Stop and report when blocked, out of budget or unsure. Don't guess around it.
