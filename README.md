# agent-manager

How Claude (Claude Code, on Petter's plan) runs the work on Petter's projects: the
coordinator's rules, the scheduled tasks and the servers. The Hetzner VM runs flight-tracker, the dinner
planner, the portfolio, the games and Vim Quest; its sync timer for the last three comes from here.

- **Tasks** are issues in the private repo `section9-hq` (labels `agent:<name>`,
  `status:*`, `waits:*`). Claude sessions do them, one session per repo.
- **Section 9**, the self-hosted agents on a VPS (Hermes Agent on cheap OpenRouter
  models), was retired on 29 December 2026. Its code stays in `vps/`, `hermes/`,
  `sandbox/` and `agents/`.

[docs/DESIGN.md](docs/DESIGN.md) is how it works, [docs/RUNBOOK.md](docs/RUNBOOK.md)
is the servers, [docs/DECISIONS.md](docs/DECISIONS.md) is what was decided and why.
