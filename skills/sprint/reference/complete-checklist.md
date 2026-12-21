---
name: complete-checklist
description: One-page sprint-close checklist for a normal or high-risk Claude Code sprint; points to complete.md for other cases
category: dev
tags: [workflow, close, gates, sprint]
hidden: true
---

# Sprint Complete — checklist

**First** ask "Ready to close sprint `<id>`? This will run wrapup and move the ticket to Done.
Confirm to proceed." On yes, or a request naming the close ("then sprint complete"): commit the build (specific paths), then `sprint confirm-close <id>`.
A broad "continue"/"finish" is not approval.

## Steps

`sprint next <id>` names the next step.

1. **Wrapup** (`skills/wrapup/SKILL.md`): code-simplifier (`skills/wrapup/gates/simplifier.md`), code-reviewer (`skills/wrapup/gates/reviewer.md`, inline), doc-audit (`skills/doc-audit/SKILL.md`, `tools/doc-check` first), docs.
   - **Pre-gate:** `sprint pre-gate-check <id>` first, again after fixes (reviewer refuses stale/red: `check_red`); non-zero: stop. A `switches to the Close model` line: end the turn. A `Session context:` line: write any unrecorded deviation into
     `plan.md`, stop, ask the user to `/clear`, then `sprint continue <id>`.
   - **Skill eval** if `tools/skill-eval-scope.sh` lists a changed skill or gate agent: per `run <skill>`
     follow `skills/skill-eval/SKILL.md`; advisory, batched in step 2.
   - `## Wrapup Gates` in `acceptance.md`: a row per gate (`ran`/`skipped` + evidence; inline gates: `sprint wrapup-row <id> <gate> ran|skipped "<evidence>"`, several triples in one call); `reviewer` and
     `code-reviewer` are separate.
   - Do not push `origin/main` until reviewer and evaluator both report.
2. **Reviewer** (advisory; high-risk always, normal if switched on). `sprint gate-prompt <id> reviewer`;
   `Agent` with `subagent_type: "canon-reviewer"`, batched with break-it, skill-eval executors; after all (before any fix or commit):
   `sprint gate-done <id> reviewer` (it reads tokens, tool uses and minutes from the gate's own transcript; never type them, t-2f0b): post, subagent-log,
   check-review-notes, the row. A stop names its step (snapshot differs: show PRE hash; `shape refused`: re-dispatch). NO: surfaced, not blocking.
3. **Evaluator** (binding). First `security-review` (inline) on the final diff. Then,
   after all fixes, one commit (touch nothing, `.tickets` included, while a stamp runs), once:
   - **Mutation sweep** (logic files): `skills/mutation-test/SKILL.md`
     (`mutant-sweep --check` first), triage survivors;
     `sprint evidence stamp <id> mutant-sweep -- mutant-sweep …`. Non-binding; not skippable without a reason: `mutation-test | skipped | <reason>`.
   - **Fast evidence**: `sprint fast-evidence <id>` (reuses a fresh exit-0 full `test-sh.log` instead of re-running the suite).
   `mutation-test` row filled; `sprint check-evidence <id>` ok (`[manual]`: `sprint manual-qa`, the person's own words: ask; never a check you did not see); `eval_fail_count` below 3;
   `sprint gate-prompt <id> evaluator` (records the snapshot); `Agent` with `subagent_type: "canon-evaluator"`; then, before fix commits,
   `sprint gate-done <id> evaluator`: post, the run-id skew check (over 300 s: discard,
   re-dispatch; nothing logged), the transcript and graded-head checks (refused, with the cause), subagent-log, eval-verdict, the row.
   - `fail`, `partial` or `not-run`: surface it, stop. A tracked change after grading needs a fresh
     evaluator (`graded-head:`), except the late docs (`.tickets/`, LEARNINGS, DECISIONS, HANDOFF).
   - `sprint second-eval <id>` names a model: complete.md "Second evaluator".
   - **Heavy stamps** (`test-stamp`) after the pass: `sprint evidence stamp <id> test-sh --clean-copy -- <project test command>`
     (canon: `scripts/test.sh`), full board spec. Red: fix, re-dispatch.
4. **Tests:** a Test Plan line per criterion; each ✓ with dated evidence. Re-run a claimed "pre-existing failure" in the real tree.
5. **Acceptance:** every criterion and QA "Tested locally" box met (person's words or automated evidence).
6. **DECISIONS.md:** one row (rule, falsifier, id); `sprint decisions related|archive|mark` routes the rest.
7. **Conventions:** propose a line; ask first.
8. **Summary:** `.tickets/<id>/summary.md`, one row per criterion (`delivered`/`waived`/`deferred`/`partial`;
   escape `|`), plus a paragraph naming gate models, any reviewer NO. `tkt learn <id>`;
   if it writes a file, `/learnings-sweep <id>`. Route each Noticed bullet: ticket `[t-xxxx]` or `[dismissed: why]`.
9. **Close:** `sprint complete <id>`. Refused: report, stop.
10. **Commit & push:** stage specific files plus DECISIONS/HANDOFF/LEARNINGS unless gitignored; `Closes: <id>` in the body; show; ask. "No remote is configured: committed locally, nothing pushed" if none; "pushed" only after a push that succeeded. Worktree: no PR;
    **Check & merge**, then `tkt worktree-reset`. Canon: `public` only via `tkt push-main`; a push is not a release.

## Gate dispatch inputs

- **Prompt and model:** `sprint gate-prompt <id> <reviewer|evaluator|evaluator2>` prints the whole prompt, or refuses
  (`missed:` lines) until the earlier steps are done; stderr names the `model` to pass
  (none: omit it). Pass the prompt verbatim; add no report shape, verdict line, run-id or changed-files list.
- `Plan` fallback, Copilot gates: `sprint relay-report <id> [reviewer]` writes the report (it takes no input);
  session never types one. Copilot's `task` call needs `name`.

## Read the detail when

| Case | Read in `complete.md` |
|---|---|
| `Tier: bugfix` or `Tier: trivial` in Sign-off | step 1 "Bugfix tier — lighter wrapup"; step 2 "Bugfix downgrade" |
| `light: true` | "Light check" |
| `Gate model: openai:<id>`, Copilot CLI, Codex or pi | "Gate dispatch mechanics" |
| no git, or no commit yet | step 1 "Folder without git"; mechanics rule 7 |
| gate wrote outside its report, or snapshot post differs | mechanics rule 7 |
| a subagent could not write its report | mechanics rule 6 |
| evaluator `fail`, retry budget at 3, or `eval_override` | step 3 "Retry budget", `fail` paragraph |
| close refuses the report | step 3 "Stale-eval guard", "backed by a real transcript" |
| high-risk or untrusted-input sprint (break-it) | step 3 "Break-it" |
| scenario-backed Test Plan lines | step 4 |
| a waived, deferred or partial item | step 8 |
| `manual: true` | step 1 "Manual mode" |
| a release | step 10 "Releases" |
| a land worktree | step 6 "Land worktree" |
