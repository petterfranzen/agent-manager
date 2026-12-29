# Capacity

> **Retired with Section 9 on 29 December 2026** (docs/DECISIONS.md). OpenRouter
> gets no more credit and Petter's Claude plan is now Max, so the budgets and pacing
> rules below no longer apply. Kept in case the agents are brought back.

Petter's rule (4 Nov): spend the Major's Claude Pro week wisely but fully at every
weekly reset; use the full Hostinger capacity without tripping the throttle; use the
OpenRouter budget fully each month. Metrics come first, forecasts and any
request for more budget come after, backed by this data.

## Claude Pro (the Major)

What goes to Pro: review, merge, planning, the judgement calls. What goes to the
agents: research, builds, QA, anything that can wait overnight. Under pace, the
Major can take on more review and planning work; over pace, it hands more to
second reviewers and agents.

Rule of thumb: a week is 14.3% a day, so a Thursday reading should be around 57%.
Over 60% by Thursday: move small-PR QA and mechanical reviews to a non-author agent.
Under 40% by Thursday: batch the week's reviews, plans and briefs into Pro rather
than spreading them thin. Keep roughly 25-35% of the week for the end-of-week merges
and surprises.

The Major can't read its own usage. `tools/pro-usage` posts readings to the
"Pro usage" issue in section9-hq when Petter runs it (last one 4 Nov).

## Hostinger VPS

The ceiling is Hostinger's CPU credit budget: keep to about 4 busy hours a day,
never more than 5 in any 24 h, at the compose caps (0.70 vCPU together). The
guidance in code is 8,100 credits a day. Hostinger's actual balance isn't visible
from the VPS; check the hourly **CPU credits** issue and the panel.

## The run ledger

`vps/dispatch.py` appends one JSON line per admitted run to
`/var/lib/section9/runs.jsonl` (outside the repo; `--ledger` overrides it). A failed
write never stops or fails a run: the dispatcher logs `ledger: not written` and goes
on. Single lane makes the deltas attributable to one run; with two lanes, read the
record as the pair's cost. The file is created `0640` in a `0750` directory (it holds
every run's cost and CPU draw, so it is not world-readable), and building the record is
inside the same guard as the write, so neither can stop a run.

| field | meaning |
|---|---|
| `issue`, `agent`, `role`, `type` | what ran; `type` comes from the title prefix (`QA:`, `Research:`, `Design:` …) |
| `model`, `model_requested` | `model` is the model that answered (the reply's `runtime.model`, else the reply's `model`); `model_requested` is the id the dispatcher sent (#101). They differ only after a fallback switch |
| `start`, `end`, `seconds` | UTC ISO times and wall-clock length |
| `outcome` | `ok`, `timeout`, `blocked`, `no-output` |
| `lane` | `0` or `1`: the dispatcher lane that ran it; a row from before the switch is lane 0 |
| `queue_before`, `held_low_priority` | todo issues seen at start; how many the pace rule held |
| `usage_before`, `usage_after` | OpenRouter `/key`: `usage_monthly`, `usage_daily`, `limit`, `limit_remaining`; each read waits up to 10 s, and one run makes two of them (before it starts and after it ends) |
| `cost_usd` | the `usage_monthly` delta; `null` when the counter did not move or could not be read |
| `tokens` | Hermes's `usage` object, when the reply carries one |
| `cpu`, `cpu_before`, `cpu_after` | `wall_seconds`, `steal_pct`, `core_seconds`, `credits`, plus the raw snapshots |

## The per-agent budget (#101)

`[spend]` in the same root-only file is a per-agent USD ceiling for the UTC month:

```toml
[spend]
Ishikawa = 8.0
Tachikoma = 5.0
```

Before it claims a task the dispatcher sums that agent's ledger rows for the
current month — the measured `/key` delta when the counter moved, else a token
estimate at the model's price (`PRICES` in `vps/dispatcher/ledger.py`; an unknown model is
priced at the dearest allowed rate, so the guard over-counts, never under-counts)
— and, when it is at or over the ceiling, blocks the task with a comment naming
the figure. An agent with no `[spend]` entry has no guard. The month is UTC, the
same clock as the Spend issue.

## The pacing rule

The dispatcher keeps the existing fail-closed spend check and the $1 reserve. Pacing
is **on by default** in `vps/dispatch.py` (#205 item 4) -- no root edit is needed
to turn it on; the root-only `/etc/section9/limits.toml` only tunes it:

```toml
lanes = 1             # 1: one lane. 2: a second dispatcher lane may run beside it (#79)

[pacing]
enabled = true        # the code default; `false` is the one way to opt out
slack_days = 0.0      # how far ahead of the line is still "on pace" (code default 0)
steal_pct = 10.0      # above this, Hostinger's limit is on; the second lane stands down too
sample_seconds = 1.0  # CPU sample before an admitted run
quiet_hours = 3.0     # safe readings before the second lane comes back
```

1. `linear pace = ($cap - $1) / days_in_month x days_elapsed`; the report also shows
   `remaining pace = ($cap - spend - $1) / days_left`, which re-baselines after a cap
   change.
2. Under the line and steal at or below 10%: admit normal work and `priority:low` work.
3. Over the line by more than `slack_days`, or steal above the threshold: hold only
   `priority:low` issues; ordinary work still runs. If the CPU figures cannot be read,
   hold low-priority work (fail closed, but the spend check still runs first).
4. Nothing is admitted when the spend check or the cap fails, exactly as today.

## The second lane (#79)

`lanes = 2` in the same root-only file turns on `section9-dispatch-lane1.service`/`.timer`
(`dispatch.py --lane 1`, the same 30-second cadence as lane 0). `lanes = 1`, no file, or anything
but 2 is the old one-lane behaviour, and lane 1 does not even take a CPU sample then.

Lane 1 picks the oldest task it may run *beside* lane 0: a different agent, and a repo no open
`status:working` issue is in. The repo is the `repo:<name>` label, else a known repo name in the
title or body (agent-manager, section9-hq, ghost-in-the-machine, flight-tracker, nvim-trainer,
dinner-planner, portfolio); a task with neither is unknown and only lane 0 takes it, because two
unknowns could be the same repo. Both lanes sweep and pick under `dispatch.pick.lock`, so they
never claim or sweep the same issue twice; each lane has its own run lock, and a lane that finds
the other choosing skips the tick and its timer refires.

Lane 1 stands down when a 1-second `/proc/stat` sample shows steal over
`[pacing] steal_pct` (10% by default — Hostinger's limit shows as steal, the same signal the
hourly **CPU credits** issue reads), or when the runs of the last 24 h drew over
`SAFE_CREDITS_DAY` (8,100) credits. The second is a sum of **per-run** figures, so with two lanes
each run's window can include the other's draw: it over-counts, which fails safe. The reason is
logged (`lanes: down to one lane: ...`) and latched in `/var/lib/section9/lanes.json`, and the
lane returns only after `[pacing] quiet_hours` (3 h by default) of safe readings, so one spike
cannot flap it. A low-priority hold applies to both lanes.

What the two lanes cost: the per-run CPU and cost figures are the pair's, not one run's, so read
the ledger's `lane` field and the Capacity issue's per-lane line together. Two lanes are safe
only while the 7-day credits/day stay under 8,100; the fallback above is what enforces it, and
`lanes = 1` is the switch if the panel says otherwise.

## The Capacity issue

`section9-capacity.timer` runs `dispatch.py capacity` once a day and rewrites one
open **Capacity** issue in `section9-hq` (pinned like **Spend**): last 7 days and
month to date, runs, busy hours, $ and $/hour by agent, by task type and by agent
and model, timeouts and the
hours they wasted, queue idle (an upper bound: the ledger only sees runs), CPU credits
against the daily guidance, the runs and busy hours per lane with the hours two ran at once, and
both pace lines with today's spend against them. It guesses nothing: a run whose cost delta was
unreadable is reported as `—`, and the issue says how many such runs there are.

The hourly **Spend** issue carries the same ledger as an ownership check: "Booked to agents" (the
month's ledger total, per agent), "Hermes background" (key usage minus that total, never below
$0.00; a ledger above the key is flagged as two-lane overlap) and "Owned total".

## Forecast and the budget request (the Major's procedure)

Do this after **14 days or 50 runs**, whichever is later; before that the sample is
too small to forecast.

1. Read the Capacity issue's 7-day table. For each task type: median cost per run,
   median busy hours per run, and $/busy hour.
2. `affordable hours/day = (cap - spend - $1) / days_left / blended $/hour`.
3. `affordable runs/day` per type = `affordable hours/day / median hours` for that type.
4. Forecast next month: for each planned task type, `runs x median $/run`, summed;
   compare with the cap. State the sample size and the range, not one number.
5. If the forecast is above the cap, ask for the difference with this note:

```
Budget request, <month>
Measured on <N> runs over <D> days (ledger, VPS).
Blended cost: $<x.xx>/busy hour; median run <h> h.
At $<cap>/month we can afford <H> busy hours/day, i.e. <R> runs/day of the
current mix. The plan for <month> needs <H'> hours/day (<R'> runs): $<F>.
Request: raise the cap to $<F + 1 reserve>, or drop <K> low-priority runs.
CPU: <C> credits/day, <P>% of the 8,100/day guidance.
```
