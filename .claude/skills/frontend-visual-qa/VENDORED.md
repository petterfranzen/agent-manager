# Vendored: frontend-visual-qa

- **Source:** https://github.com/daymade/claude-code-skills, folder `frontend-visual-qa/`
- **Pinned commit:** `2a10ed03cc923d7a1fb1249fdc2ffbedb6b1092b` (6 Dec 2026, more than 24 h old when vendored)
- **Licence:** MIT (copy in `LICENSE`)
- **Copied:** `SKILL.md`, `scripts/`, `references/`. The upstream `assets/`, `tests/` and `evals/` are left out.
- **Reviewed 7 Dec 2026, before use:** the scripts import only Node built-ins and the project's own Playwright. They make no child-process or shell calls and fetch only the URLs they are asked to audit. They write only their own report and screenshots, and read environment variables only to find a browser (`CHROME_PATH` and the usual install paths) and for a header that is named explicitly. The URLs they fetch are the audited site's, its sitemap and a delivery manifest's. The upstream listing shows a failed Snyk audit, so re-review any update before bumping the pin.

## Why we use it (Petter, 7 Dec)

On the Switchyard night, QA and night-a11y passed a first-run tour card that stretched across the whole desktop and covered the play area. A blind pilot of this skill on that build reported both problems first, unprompted, along with eight other real issues.

The skill's **mechanical sweep alone did not catch them**: it gave the same result on the broken and fixed builds. Its value is the screenshot review it requires. A run that skips opening the screenshots is not a visual pass.

## How Section 9 uses it

- **Every UI change** (night games, portfolio, nvim-trainer, dinner-planner, flight-tracker frontend) gets a visual QA with this skill as part of its `QA:` verdict.
- **Sizes:** run at 390x844 and 1280x800.
- **Game states to capture:** first load (fresh profile), each walkthrough or dialog step, mid-play, and any panel.
- **Running the sweep:** `CHROME_PATH=/opt/pw-browsers/chromium node .claude/skills/frontend-visual-qa/scripts/visual_layout_audit.mjs --url <served dist> --page-type game|app --out <new dir>`. Run it from a directory where `require('playwright')` resolves.
- **Opening screenshots:** the reviewer opens every screenshot and lists defects by severity, each with the screenshot that shows it. A major layout defect (a stretched or oversized control, a dialog covering the play area, clipped text, a broken first screen) means `QA: changes needed`.
- **Portfolio strips:** use a post-tour or mid-play screenshot, never one with an overlay open.

## On the VPS agents (Petter, 7 Dec: "give the skill to section9 agents as well")

The sandbox image (`sandbox/Dockerfile`) fetches the same commit into
`/opt/skills/frontend-visual-qa`, read-only, and adds `visual-qa <url-or-folder> <out-dir>`,
which runs the layout sweep at both sizes under the browser lock. Togusa uses it on every UI
PR; Batou and Tachikoma self-check with it. Bump `FVQA_COMMIT` there together with this copy.
