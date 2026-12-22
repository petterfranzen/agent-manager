# agent-manager

Section 9: self-hosted AI agents on a VPS, with Claude (Claude Code, on Petter's
plan) as coordinator. The Hetzner VM runs flight-tracker and the portfolio; its
sync timer for the portfolio comes from here.

- **Tasks** are issues in the private repo `section9-hq` (labels `agent:<name>`,
  `status:*`, `waits:*`). `vps/dispatch.py` runs one `status:todo` task at a time.
- **Hermes Agent** does the work, on cheap models through OpenRouter (zero data
  retention, no xAI).
- A **sandbox** container is where agents run commands; it never holds model keys.

[docs/DESIGN.md](docs/DESIGN.md) is how it works, [docs/RUNBOOK.md](docs/RUNBOOK.md)
is the servers, [docs/DECISIONS.md](docs/DECISIONS.md) is what was decided and why.
