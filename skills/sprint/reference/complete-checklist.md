---
name: complete-checklist
description: One-page sprint-close checklist for a normal or high-risk Claude Code sprint
category: dev
tags: [workflow, close, gates, sprint]
hidden: true
---

# Sprint Complete — checklist

**First** run `sprint ask-close <id>`, then ask "Ready to close sprint `<id>`? This will run wrapup and move the ticket to Done. Confirm to proceed."
On yes, or a request naming the close ("then sprint complete"): commit the build (specific paths), then `sprint confirm-close <id>`. On a no: `sprint ask-close <id> --no`.
A broad "continue"/"finish" is not approval.

## Run `sprint close <id>`

It runs every step canon can and stops at yours: do what it prints, then run it again (in the background when it stamps the full suite). It records rows, stamps, gate results, ticks, `summary.md`, `tkt learn` and `sprint complete`; never run those by hand. Report checks with `--row`; after two evaluator fails pass the person's words with `--answer`.

The steps below say how to do what it stops for.

## Steps

1. **Wrapup** (`skills/wrapup/SKILL.md`): code-simplifier (`skills/wrapup/gates/simplifier.md`), code-reviewer (`skills/wrapup/gates/reviewer.md`, inline), doc-audit (`skills/doc-audit/SKILL.md`, `tools/doc-check` first), docs.
   - `switches to the Close model` or `Fresh session:`: end the turn. `Session context:`: record deviations in `plan.md`, ask the user to `/clear`.
   - **Skill eval** if `tools/skill-eval-scope.sh` lists a changed skill or gate agent: per `run <skill>`
     follow `skills/skill-eval/SKILL.md`; advisory, batched in step 2.
   - `reviewer` ≠ `code-reviewer`.
   - No push to `origin/main` until reviewer and evaluator report.
2. **Reviewer** (advisory; high-risk always, normal if switched on): `Agent` with `subagent_type: "canon-reviewer"`, after break-it and skill-eval are reported; `sprint close` when it returns, before any fix or commit. A stop names its step (snapshot differs: show PRE hash; `shape refused`: re-dispatch). NO: surfaced, not blocking.
3. **Evaluator** (binding). First `security-review` (inline) on the final diff. Then,
   after all fixes, one commit (touch nothing, `.tickets` included, while a stamp runs), once:
   - **Mutation sweep** (logic files): `skills/mutation-test/SKILL.md`
     (`mutant-sweep --check` first), triage survivors;
     `sprint evidence stamp <id> mutant-sweep -- mutant-sweep …`. Non-binding; not skippable without a reason: `mutation-test | skipped | <reason>` (hand proofs: the skill's `--reverts`).
   `[manual]`: `sprint manual-qa`, the person's own words: ask; never a check you did not see. `eval_fail_count` below 3 (at 2: person's answer).
   Dispatch `Agent` with `subagent_type: "canon-evaluator"`; `sprint close` before fix commits.
   - `fail`, `partial` or `not-run`: surface it, stop. Same criterion failed twice, or unsure: ask the person before a third run.
     A tracked change after grading needs a fresh
     evaluator (`graded-head:`), except the late docs (`.tickets/`, LEARNINGS, DECISIONS, HANDOFF).
   - `sprint second-eval <id>` names a model: complete.md "Second evaluator".
   - **Heavy stamps** after the pass: `sprint close` runs `scripts/test.sh` if it exists, else prints the stamp to run; full board spec yours. Red: fix, re-dispatch.
4. **Tests:** a Test Plan line per criterion; each ✓ with dated evidence. Re-run a claimed "pre-existing failure" in the real tree.
5. **Acceptance:** every criterion and QA "Tested locally" box met (person's words or automated evidence).
6. **DECISIONS.md:** one row (rule, falsifier, id); `sprint decisions related|archive|mark` routes the rest.
7. **Conventions:** propose a line; ask first.
8. **Summary:** `sprint close` drafts `summary.md`; write its Why line and any `waived`/`deferred`/`partial` rows. `/learnings-sweep <id>` if it says so. Route each Noticed bullet: ticket `[t-xxxx]` or `[dismissed: why]`.
9. **Close:** `sprint close` runs `sprint complete`. Refused: report, stop.
10. **Commit & push:** stage specific files plus DECISIONS/HANDOFF/LEARNINGS unless gitignored; `Closes: <id>` in the body; show; ask. "No remote is configured: committed locally, nothing pushed" if none; "pushed" only after a push that succeeded. Worktree: no PR;
    **Check & merge**, then `tkt worktree-reset`. Canon: `public` only via `tkt push-main`; a push is not a release.

## Gate dispatch inputs

- **Prompt:** `sprint gate-prompt <id> <reviewer|evaluator|evaluator2>` prints the prompt, or refuses
  (`missed:` lines) until earlier steps are done; stderr names the `model` to pass
  (none: omit it). Pass the prompt verbatim; add no report shape, verdict line, run-id or changed-files list.
- `Plan` fallback, Copilot gates: `sprint relay-report <id> [reviewer]` writes the report (takes no input);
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
