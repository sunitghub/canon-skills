---
name: start-checklist
description: One-page sprint-start checklist for a normal Claude Code sprint; points to start.md for high-risk and other cases
category: dev
tags: [workflow, planning, sprint]
hidden: true
---

# Sprint Start — checklist

The normal path. `start.md` holds each rule's full text: read only the section the last table names.

## Steps

1. **Start:** `sprint start <ticket-id>` with the real id (a title only when no ticket exists). Then read the
   ticket's `ticket.md`, `acceptance.md`, `plan.md` and `research.md`. A template-only description is not
   "unspecified" when acceptance.md or plan.md hold the contract. If the start is refused, write no planning file for that ticket and stop. Resuming an in_progress ticket:
   `sprint continue <id>`, then carry on from the first unchecked item.
2. **Skill check:** `tools/skills.sh list`; use a skill that covers the work.
3. **Tier:** normal or high-risk (`skills/sprint/SKILL.md` "Workflow tiers"). Never trivial or bugfix:
   those are close-time downgrades.
4. **Context:** `DECISIONS.md`: only the rows `sprint start` printed as related (more: `sprint decisions related <file or t-id>`),
   skipping `superseded-by:` fragments; `HANDOFF.md`; `LEARNINGS.md` (when `sprint start` says 5 or more rows are UNPROMOTED, tell the user and offer `/promote-learnings`); closed tickets that touched the files you will
   change.
5. **Research:** inspect the files and callers; confirm the ticket's premise in the code (the bug reproduces, the thing is missing); note bullets in `research.md`.
6. **acceptance.md:**
   - `## Criteria`: binary conditions naming the exact field, value or output. Never cite `summary.md` or
     `eval-report.md` (not yet written when graded). A gitignored file
     (`DECISIONS.md`) is named as such, with "read it directly".
     A behavior criterion may read `When <trigger>, <system> <does response>.`; a doc or file stays free text. Ask about an ambiguous trigger, never guess it.
     A design guard the brief names is a criterion, or no gate grades it (t-1386).
   - A criterion needing a machine the grader lacks (the Windows VM) fails as not-run: put it on a
     follow-up ticket.
   - A criterion only a person can judge starts with `[manual]` (`sprint manual-qa` records it). A fix changing a criterion amends it, same step.
   - `## Test Plan`: a command or check per criterion. Each line names the prod path it protects (a shipped command, a board or daemon route, the release, a close gate); a test with
     none, or repeating another, is not added. Each path, variant or theme a line names is graded alone.
     Evidence lives in `.tickets/<id>/evidence/`, written with
     `sprint evidence stamp <id> <name> -- <command>` on a clean tracked tree.
   - A new `tests/*.sh` is added to `scripts/test.sh` in the same commit (`scripts/test.sh --list` prints its label): an unregistered file never runs (P-071).
7. **plan.md:** `## Approach` (lean, re-read after every compaction), `## Files`, `## Decisions` (answer
   each ticket open question or write `carried forward: <question>`), and the tier with its reason.
   If the project registered efficiency, name the `standards/efficiency-notes.md` sections this ticket
   touches and read only those. Name the number it moves and its target, or say why there is none.
8. **Perspective check:** one question each as user, security and architect; concerns go in the brief.
9. **Spec check:** (only Lite skips it; never skipped for size or for needing a subagent) `sprint gate-prompt <id> speccheck`
   (records the start); dispatch it verbatim (Copilot: then `sprint relay-report <id> speccheck`); then
   `sprint gate-snapshot post .tickets/<id>/gate-snapshot.txt`; `sprint subagent-log --agent-type speccheck`.
10. **Brief,** only after the verdict, with its findings: goal; tier, reason; applicable DECISIONS
   entries, conflicts called out; files; impact or "normal tier — no high-risk triggers"; checkpoint;
   criteria, Test Plan verbatim; questions answered; blockers.
11. **Wait for explicit approval.** No code before it; an approval given before the verdict does not count. Fill `## Sign-off` (`Tier: <tier> | Risk: …`)
    then `sprint approve <id>` (ticks the box, pins `## Approach`); read its echo against the brief: a gap goes in the file, re-approved before building. User model picks: `| Gate model:` (gates), `| Build model:`; Cockpit: end the turn after.

## While building

- `plan.md` and `acceptance.md` are the source of truth; a scope change needs the user.
- Tick each box when its evidence exists, never in bulk.
- A changed or new criterion: update the Test Plan in the same pass (and `## Approach` if needed).

## Read the detail when

| Case | Read in `start.md` |
|---|---|
| high-risk sprint (security, irreversible, shared state, gray areas) | steps "Research high-risk work", "Grill high-risk work", "Impact analysis for high-risk work" |
| `type: bug` ticket or a refactor | step 4 "Job-type planning step"; step 5's bug-pattern note |
| docs, research or UX request (light close), or a `skills:` maintenance chore | step 3 "Docs/UX light-close recognition", "Maintenance-skills chore" |
| the change is user-visible (UI, CSS, theming) | step 4 "Visual acceptance criteria" |
| a new tool, endpoint or parser reads input it does not control | step 4 "Untrusted-input criterion" |
| Given/When/Then criteria | step 4 "Scenario-backed acceptance criteria" |
| a pasted image, mockup or design file | step 4 "Visual reference artifacts" |
| a full board spec or full-suite stamp | step 4 "Each item a `## Test Plan` line names" |
| a `tkt`/`sprint` command you do not know, or an unclear ticket field | step 1 (`tools/ticket.md`), step 4 (`standards/ticket-layout.md`) |
| a large file to understand, not edit | step 6 (`skills/bulk-read/SKILL.md`) |
| mid-sprint trivial downgrade | step 11 |
