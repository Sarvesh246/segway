---
name: e3-phase-audit
description: Milestone gate to run before advancing to the next E3Cockpit phase. Use when a phase looks finished or the user asks to move on. Do NOT use for routine edits.
---

# E3 Phase Audit

Do every step and report the evidence. Any failure blocks the next phase.

1. Run `python scripts/preflight_check.py`; it must pass.
2. Verify XCTests pass: check the latest `build-ipa` GitHub Actions run for this commit.
   No run, or a run for an older commit, counts as not verified.
3. Check the single App ID: `project.yml` has exactly one `type: application` target and no
   app-extension targets.
4. Check the phase contract in `docs/contracts/` if one exists, item by item.
5. Summarize what changed, what is unverified, and what comes next into `PROJECT_STATE.md`
   (keep it to ~40 lines).
