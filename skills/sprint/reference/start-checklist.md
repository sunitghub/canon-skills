---
name: start-checklist
description: One-page sprint-start checklist for a normal Claude Code sprint; points to start.md for high-risk and other cases
category: dev
tags: [workflow, planning, sprint]
hidden: true
---

# Sprint Start — checklist

`start.md` has the full text: read only what the last table names.

## Steps

1. **Start:** `sprint start <ticket-id>` with the real id (a title only when no ticket exists); in_progress:
   `sprint continue <id>` and resume at the first unchecked item. Read its Start context; open a file only when
   its line says `cut` or `(unavailable)`, or to edit it. A template-only description is not "unspecified" when acceptance.md
   or plan.md hold the contract. A refused start: stop, write no planning file.
   Uncommitted tracked changes not this ticket's: show; ask whether to commit them on their own before
   planning, naming `canon-config/pipeline.yaml`'s template.
2. **Skill check:** use a Start context `skills:` skill covering the work.
3. **Tier:** normal or high-risk (`skills/sprint/SKILL.md` "Workflow tiers"). Never trivial or bugfix:
   those are close-time downgrades.
4. **Context:** `DECISIONS.md`: only the rows `sprint start` printed as related (more: `sprint decisions related <file or t-id>`),
   skipping `superseded-by:` fragments; Start context HANDOFF; if `sprint start` reports UNPROMOTED rows, offer `/promote-learnings`; closed tickets that touched your files.
5. **Research:** inspect files and callers; confirm the ticket's premise in code; bullets in `research.md`.
6. **acceptance.md:**
   - `## Criteria`: binary conditions naming the exact field, value or output.
     State each criterion's limit: a closed list, a command yielding it, or a bound (t-6387).
     Never cite `summary.md` or
     `eval-report.md` (not yet written when graded). A gitignored file
     (`DECISIONS.md`) is named as such, with "read it directly".
     A behavior criterion may read `When <trigger>, <system> <does response>.`; a doc or file stays free text. Ask about an ambiguous trigger, never guess it.
     A design guard the brief names is a criterion, or no gate grades it (t-1386).
   - A criterion needing a machine the grader lacks (the Windows VM) fails as not-run: put it on a
     follow-up ticket.
   - A criterion only a person can judge starts with `[manual]` (`sprint manual-qa` records it).
   - `## Test Plan`: a command or check per criterion. Each line names the prod path it protects (a shipped command, a board or daemon route, the release, a close gate); a test with
     none, or repeating another, is not added. Each path, variant or theme named is graded alone.
     A suite fast evidence runs cites `test-sh-fast.log`: no stamp of its own.
     Evidence: `.tickets/<id>/evidence/`, written with
     `sprint evidence stamp <id> <name> -- <command>` on a clean tracked tree.
   - A new `tests/*.sh` joins `scripts/test.sh` in the same commit, or never runs (P-071).
7. **plan.md:** `## Approach` (lean, re-read after compaction), `## Files`, `## Decisions` (answer
   each ticket open question or write `carried forward: <question>`), and the tier with its reason.
   Write the tier now as `Tier: <tier>` in `## Sign-off` (t-fdab).
   If the project registered efficiency, name the `standards/efficiency-notes.md` sections this ticket
   touches and read only those. Name the number it moves and its target, or say why there is none.
8. **Perspective check:** one question as user, security, architect; concerns go in the brief.
9. **Spec check:** high-risk runs it (never skipped for size); normal only if switched on. `sprint gate-prompt <id> speccheck` (records start; refused-if-off);
   dispatch it verbatim (Copilot: then `sprint relay-report <id> speccheck`); then
   `sprint gate-done <id> speccheck`; once.
10. **Brief,** only after the verdict, with its findings: goal; tier, reason; applicable DECISIONS
   entries, conflicts called out; files; impact or "normal tier — no high-risk triggers"; checkpoint;
   criteria, Test Plan verbatim; questions answered; blockers.
11. **Wait for explicit approval.** No code before it; an approval given before the verdict does not count. Complete `## Sign-off` (`Tier: <tier> | Risk: …`)
    then `sprint approve <id>` (ticks the box, pins `## Approach`); read its echo against the brief: a gap goes in the file, re-approved before building. User model picks: `| Gate model:` (gates), `| Build model:`; Cockpit: end the turn only when approve prints `end your turn now`.

## While building

- `plan.md` and `acceptance.md` are truth; a scope change needs the user.
- Check the callers list the first commit prints (`sprint callers <id>` reprints).
- Tick each box once evidenced, never in bulk.
- A fix changing a criterion amends it; update the Test Plan too.

## Read the detail when

| Case | Read in `start.md` |
|---|---|
| high-risk sprint (security, irreversible, shared state, gray areas) | steps "Research high-risk work", "Grill high-risk work", "Impact analysis for high-risk work" |
| `type: bug` ticket or a refactor | step 4 "Job-type planning step"; step 5's bug-pattern note |
| a `skills:` maintenance chore | step 3 "Maintenance-skills chore" |
| the change is user-visible (UI, CSS, theming) | step 4 "Visual acceptance criteria" |
| a new tool, endpoint or parser reads input it does not control | step 4 "Untrusted-input criterion" |
| Given/When/Then criteria | step 4 "Scenario-backed acceptance criteria" |
| a pasted image, mockup or design file | step 4 "Visual reference artifacts" |
| a full board spec or full-suite stamp | step 4 "Each item a `## Test Plan` line names" |
| a `tkt`/`sprint` command you do not know, or an unclear ticket field | step 1 (`tools/ticket.md`), step 4 (`standards/ticket-layout.md`) |
| a large file to understand, not edit | step 6 (`skills/bulk-read/SKILL.md`) |
| mid-sprint trivial downgrade | step 11 |
