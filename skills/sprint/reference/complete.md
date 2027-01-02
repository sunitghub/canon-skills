---
name: complete
description: Full sprint-close protocol — wrapup pipeline, reviewer/evaluator gates, DECISIONS.md, summary, commit & push
category: dev
tags: [workflow, close, gates, sprint]
hidden: true
---

# Sprint Complete

The normal close is `complete-checklist.md` (one page); this file is the full protocol and its reasons.

**Trigger:** "sprint complete", "complete the sprint", "ship it"

**Confirmation required.** Before anything, run `sprint ask-close <id>` (t-fdab: it logs `close.asked`, so the Sprint progress card's Confirm close row and the desktop sidebar show the wait) and ask:

> "Ready to close sprint `<id>`? This will run wrapup and move the ticket to Done. Confirm to proceed."

Wait for explicit confirmation. Don't proceed on a broad instruction like "resume"/"continue"/"finish" without specific close approval. An unwanted close is costly; asking is free. On the yes, run `sprint confirm-close <id>`: `sprint complete` refuses until it is recorded for this sprint and prints the question (t-c9fb). On a no, run `sprint ask-close <id> --no` (`close.declined` ends the card's wait and withdraws an earlier yes, t-cc4e) and keep building. A request that names the close up front ("then sprint complete") is that yes; a cloud issue is the person's yes too (its step 5 runs the command).

## `sprint close <id>` (t-ca5c)

One command runs the deterministic steps below (pre-gate, rows for skips canon can prove, gate prompt, `gate-done`, fast evidence, the full-suite stamp, acceptance ticks, the `summary.md` draft, `tkt learn`, `sprint complete`) and stops where a model or a person is needed. canon-go `close-step` picks the next step from the ticket's files; `tools/close-lib.sh` runs it. A killed or failed step records nothing as passed: run it again. It records no yes, verdict or manual test. In a folder without git it skips the stamped steps and tracks a dispatched gate by its saved prompt; after an evaluator fail, fix, remove `eval-report.md` and run it again. The by-hand steps below stay for what it stops at, and for a second evaluator.

## Contents

Steps run in order (2-3 are the fresh-context gates; the rest run in the main session):
- 1. Wrapup (pipeline gates)
- 2. Reviewer gate (high-risk; normal when switched on)
- 3. Evaluator review (non-trivial tiers — normal, high-risk, bugfix) — advisory break-it runs in one batch with the reviewer (t-9e7a)
- 4. Test verification
- 5. Acceptance check
- 6. DECISIONS.md
- 7. Conventions
- 8. Summary
- 9. Close
- 10. Commit & Push

1. **Wrapup.** Read `skills/wrapup/SKILL.md`, run the wrapup pipeline (code-simplifier, code-reviewer, doc-audit, then refresh docs) over the sprint's changed files — scope varies by gate: wrapup's memory-scoped gates (code-simplifier, code-reviewer) only see "code touched this session", so a multi-session sprint won't get earlier-session files re-checked by those two; security-review (run last, below) derives scope from git instead. `reviewer`/`evaluator` (steps 2-3 below, not part of this pipeline) also diff against origin's default branch (`sprint base-ref`), so they cover the full sprint regardless of session boundaries.

   **Security review runs last (t-52a1).** `security-review` is not part of the step 1 pipeline: it runs inline (session model) at the start of step 3, after the reviewer (step 2) and every fix its findings or the pipeline caused, so it sees the final diff and no fix lands after it unreviewed. Commit its fixes, then run ONE mutation sweep and the fast evidence (`sprint fast-evidence <id>`) on that final commit, then dispatch the evaluator; the heavy stamps (`test-sh`, a full board spec) run once, after its pass (t-749b, "Heavy stamps after the evaluator" in step 3). A fix made after the sweep restamps once, never per gate. Bugfix and demo keep it before the evaluator in the same relative order.

   **Project pipeline (t-7e76).** A project may remove an optional node (`code-simplifier`, `code-reviewer`, `doc-audit`, `skill-eval`, `break-it`,
   `reviewer`, `mutation-test`) or reorder the three wrapup gates in `canon-config/pipeline.yaml`; `tools/pipeline.sh` reads it, and canon's own
   `skills/sprint/pipeline.yaml` is the default (locked, so never removable: start, plan, approve-plan, build, `security-review`, `eval`, close).
   `sprint approve` pins the resolved pipeline (a `Pipeline:` line under `Approved:`) and refuses a file the resolver refuses. `sprint complete`
   then refuses unless each removed node has its Wrapup Gates row `| <node> | skipped | removed in this project's pipeline |` and summary.md has a
   `Pipeline: removed <ids> (canon-config/pipeline.yaml)` line naming it, and refuses a pipeline that differs from the pin (restore the file, or
   show the user and run `sprint approve` again; the refusal names what changed). The one exception is a node canon's default added after approval (t-4025): the pin lists `nodes=`, and a close that differs only by added nodes goes on with a notice and `pipeline_added=` on `sprint.completed`. A ticket approved before the pin only gets a notice. A passing close writes one
   `wrapup.gate_finished` event with `result=removed` per removed node. A removed node is a user-elected reduction, the same class as
   `eval_override`: the evaluator floor stays, and headless/CI ignores the file. The refusals print the exact row or line to add.
   Factory › Pipeline's picker writes two named templates (t-2087): Trimmed close (`off: [code-simplifier, skill-eval]`); the reviewer and spec check are tier-gated (t-1a01: `on:` switches them on for every tier, and a high-risk sprint runs them regardless); each is an ordinary project pipeline here, and `docs/wrapup-gates.md` compares them with Lite, the default and the bugfix tier.

   **Bugfix tier — lighter wrapup.** For a `Tier: bugfix` sprint (eval-only), run a reduced
   wrapup: keep `security-review` (a fix can still touch a trust boundary) and
   the inline `code-reviewer` (the cheap in-context 8-dimension check — it runs, not skipped);
   `code-simplifier` and `doc-audit` may be skipped — a narrow single-file diff usually already
   meets `wrapup/SKILL.md`'s own existing per-gate criteria for those two ("docs, comments, or
   config only" / "no user-facing docs changed"), the same agent-judgment skip logic every tier
   uses, not a new bugfix-specific mechanical rule — record each skip and its reason in the
   Wrapup Gates table. Refresh-docs (the pipeline's last step) still runs. The advisory `reviewer`
   (step 2) is skipped for bugfix; the binding `evaluator` (step 3) always runs.

   **Manual mode — the user's testing is the evidence (t-51c6).** When `ticket.md` has `manual: true` (`tkt manual <id> on`, or the board's **Manual** chip), the user tests by hand and the gates re-test nothing. It only skips optional gates, and the close never drops below the binding evaluator: never `security-review`, never the evaluator, never a locked row of the pipeline. `sprint check-evidence` refuses it for a high-risk plan and, in canon's own checkout, for a diff that touches a gate file or gate prompt (`scripts/integrity-list.sh`'s lists), and prints why: those keep the full close (`tkt manual <id> off`).
   - **Skipped, rows read `skipped | Manual mode`:** the advisory reviewer (step 2), the mutation sweep and the clean-clone full-suite stamp (step 3). The wrapup gates (code-simplifier, code-reviewer, doc-audit, skill-eval) still run.
   - **Before the evaluator,** `sprint check-evidence <id>` must be ok, and `sprint complete` itself refuses a Manual ticket the same way (a fresh record with a passing step, work Manual mode is allowed for). It refuses with "waiting for your test" until a fresh `evidence/manual-qa.md` exists: ask the user what they tested and what they saw, record it with `sprint manual-qa`, and re-run it. Logs are not required (a stale one is a note).
   - **The evaluator is dispatched read-only.** Its prompt (`sprint gate-prompt`, which adds this for a Manual ticket) says it runs and creates no tests, no mutants and no command that writes, and pastes the pre-flight output; `eval.md`'s "Manual mode" is its rule. The model is the Admin Evaluator default; the stale-eval and run-id rules are unchanged.
   - **The close question reads the record back:** "Ready to close sprint `<id>`? You tested N steps (P pass) at `<sha7>`, by `<who>`. Your yes is the sign-off: this closes on your testing." Only the user's yes to that question closes it; a record an agent wrote never closes by itself. A waiver reads back as "You waived the manual check at `<sha7>` (`<reason>`)" (t-a238).
   - `summary.md` says "closed on manual sign-off by `<who>`". Headless/CI ignores `manual`, and `tkt send-issue` refuses a Manual ticket: a person cannot test in the cloud.
   - **Sent with `--manual-after-merge` (t-e790, t-788f):** the cloud copy runs the full close with Manual off; after Import results and Check & merge the ticket is open here, Manual, `cloud_status: closed`. `sprint complete <id>` (or the card's **Test & close**) closes it after one local gate, the user's fresh all-pass `sprint manual-qa` record, and only when the merge commit's PR head is the graded commit plus late docs, the report has a `pass:` line and nothing but `[manual]` criteria is unchecked; it ticks those criteria citing manual-qa.md and records `close.confirmed` with `tier=manual-merged`. Anything else is refused and changes nothing.


   **Pre-gate check (deterministic, binding on tool failure, t-014f).** Before the mutation sweep and any gate, on the clean
   interim commit, run `sprint pre-gate-check <id>`. It runs `shellcheck` on the changed `.sh`, `node --check` on the changed
   `.js` and `go vet` on the changed Go packages, stamped through `evidence.sh` as `evidence/pre-gate.log`, and prints one
   line. A failing tool exits non-zero: fix it and re-run before dispatching anything (`sprint check-evidence` refuses the
   non-zero log). A missing tool prints `<tool> skipped | no <tool>`, never a pass. The line also lists unreferenced symbols
   in the changed files and every changed file the dead-code scan cannot read ("not scanned"); both are advisory and never
   refuse. Re-stamp after any later tracked change. A project that lists fast suites in `tests/pre-gate-suites.txt` (one
   `scripts/test.sh --list` label per line, `#` comments) also gets them run in one `scripts/test.sh --only` call: `pins N ok`,
   or `pins FAIL` (an unknown label is named; a list with no `scripts/test.sh` fails) and a non-zero exit, so a branch's own cap,
   lint or doc-parity slip fails in seconds, not in the full stamp (t-91da: four 7-minute re-stamps on 2026-11-20).
   `shellcheck` scans each touched file whole, so old warnings in an old test file block the close: when you touch one, run the pre-gate check early and fix or scope (one `disable` per line, with the reason) its existing warnings in a separate commit (t-7e76, t-9113, t-b99b; class: touched-file-old-lint; id: P-061).

   **Mutation sweep (pre-evaluator, non-binding, normal+ tier, t-1fac, t-087c).** When the sprint changed shell, JS, Python
   or Go logic files, run the `mutation-test` skill after `security-review` and its fixes (step 3's opening), before the evaluator, so it grades a suite that
   already has teeth: evaluators failed sprints on guards no test could catch that a builder sweep finds in minutes
   (t-9641, t-b860). First run `mutant-sweep --check`: exit 3 means no working Python 3 on this machine (none, Windows'
   Store alias, Python 2), so record `mutation-test | skipped | no python3` and go on without reading the skill (t-a5f6).
   Otherwise read `skills/mutation-test/SKILL.md` and follow it. `mutant-sweep` mutates only the changed lines, in
   throwaway copies (the real tree is never written), and writes `.tickets/<id>/mutation-report.md`; kill or triage every
   survivor (fix a test, delete a redundant check, or mark it equivalent with a reason) and commit any test fix in the
   interim commit below. Then, on that clean commit, stamp the final sweep into `evidence/`:
   `sprint evidence stamp <id> mutant-sweep -- mutant-sweep --map <file>=<test> [--map …] --report .tickets/<id>/mutation-report.md`
   (re-stamp after any later tracked change; the re-run rewrites the report, so append the triage again). Survivors still exit 0; a canary leak (exit 4) or a failed merge-base (exit 2)
   leaves a non-zero log, which `sprint check-evidence` refuses before step 3, so fix it first. **Non-binding** — it never
   blocks `sprint complete` and does not replace the evaluator's own mutants — **but not skippable without a reason**:
   record it in the Wrapup Gates table before the evaluator is dispatched, as `ran | 92 mutants, 7 survived: 6
   equivalent, 1 test added`, or `mutation-test | skipped | <reason>` — `no logic files changed`, `no python3`,
   `only <language> logic changed (unsupported)`, or another stated reason. A bare `skipped` is not a reason.

   **Skill eval (advisory, normal+ tier).** When the sprint edited a skill's instructions or a gate agent, run
   that skill's own evals, so a prompt edit is graded by behaviour and not only by "the line is present". Run
   `tools/skill-eval-scope.sh` (it diffs against the same base the gates use and prints `run <skill>`,
   `skip <skill> (no evals/evals.json)`, or `skip <skill> (only docs outside SKILL.md changed; its evals read SKILL.md
   only)` per changed skill: an executor is given SKILL.md alone, so a reference/gates/agent doc reaches the evals only
   when a case names its path, t-a1b1; nothing printed means no skill changed). For each `run`
   line, follow `skills/skill-eval/SKILL.md` for that skill yourself, with the sprint-gate instructions there. Do not
   hand the whole skill to one subagent: a subagent cannot spawn the fresh executor and grader subagents each case
   needs (they are dispatched from this session, one pair per case). The run appends the pass rate to
   `skills/<skill>/evals/history.jsonl` through `tools/skill-eval-history.sh`, writes its report to
   `.tickets/<id>/skill-eval-<skill>.md`, and never starts the fallback evaluator. **Advisory only:** it never blocks close, and a failing case is triaged like any finding (fix
   the instruction, ticket it, or note it as noise) — never edit `evals.json` to make a case pass. Evals are noisy
   on small models, so read `was K/M` only against the same model (the history line records it). **Its executors run in
   the reviewer's batch (t-9e7a, step 2's advisory batch), never after the evaluator:** `history.jsonl` is a tracked file and
   `_gate_eval_report_fresh` (`tools/sprint`) fails any tracked change made after the evaluator graded, so
   `tools/skill-eval-history.sh` runs, and its line is committed, after the reviewer's `gate-snapshot post` and before
   security-review, and the evaluator grades the final tree. Record it in the Wrapup Gates table
   (`ran | sprint 9/10 (was 10/10), wrapup 7/7 (advisory)`, or `skipped | no skill or gate agent changed`, or
   `skipped | <skill> has no evals.json`, or `skipped | sprint: only docs outside SKILL.md changed`). **Canon only, and only in a git checkout:** where `tools/skill-eval-scope.sh`
   does not exist (a consumer project) or there is no git (the scope tool needs it), record `skipped | not a canon checkout` /
   `skipped | no git` and go on.

   **Folder without git:** there is nothing to commit — skip this step. The gates take the changed-file list from `.tickets/<id>/changes.json` (`shared-gate-protocol.md`, tier 0), which the cockpit wrote when the session ended; if it is missing, the gates fall back to the working-tree listing.
   **Interim commit required before reviewer/evaluator dispatch.** Both gates derive their changed-files list via `git diff --name-only $(sprint base-ref) HEAD` — a *committed-history* diff, not a working-tree one. If the sprint's implementation work is still entirely uncommitted, that diff is empty and the fresh-context subagent has nothing real to review or grade, regardless of how much has been built. Before steps 2-3, confirm at least one commit containing the sprint's substantive changes exists on the current branch (where the project gitignores `.tickets/`, those files don't need committing for this purpose; a project that tracks `.tickets/` in git may include them) — commit now if not, staging only the sprint's substantive files (never `git add -A`). The close confirmation at the top of this protocol authorizes this interim commit; it is not a separate prompt. This is separate from step 10's final Commit & Push, which happens after close and covers the closing docs (`summary.md`, ticket status).

   **Soft freeze on origin's default branch once gates are dispatched.** Both gates derive their base ref *live* via `sprint base-ref` (the merge-base of HEAD and origin's default branch) (see `shared-gate-protocol.md ## Base-ref derivation`), so do not push further commits to origin's default branch between dispatching a reviewer/evaluator (steps 2-3) and reading back its report — a mid-run push shifts that ref, and if the pushed commit is the sprint's own HEAD the diff goes empty and the gate grades nothing. Hold all pushes until both gates have reported (step 10).

   The "Wrapup Gates" table also records `reviewer`/`eval` — the two close-time gates outside the wrapup pipeline (steps 2-3). Run `sprint wrapup-start <id> <gate>` as an inline gate (or break-it) begins, so the progress card shows it running (t-bdba). After assessing each inline gate, record its row with `sprint wrapup-row <id> <gate> ran|skipped "<reason>"` (t-bcc1: it also emits the event the progress card draws that row from; a hand-written row shows not done). The section in `acceptance.md` (rows below follow the execution order: pipeline gates, `skill-eval`, `reviewer`, `security-review`, `mutation-test`, then `eval`):

   ```markdown
   ## Wrapup Gates
   | Gate | Status | Reason |
   |------|--------|--------|
   | code-simplifier | skipped | docs-only change |
   | code-reviewer | ran | no findings — reviewed the 8-dimension checklist in-context |
   | doc-audit | ran | README updated |
   | skill-eval | skipped | advisory — no skill or gate agent changed |
   | reviewer | ran | verdict: YES (model: sonnet (claude-sonnet-5-5) — Admin Reviewer default) |
   | security-review | skipped | no security-sensitive patterns |
   | mutation-test | skipped | no logic files changed |
   | eval | ran | verdict: pass — eval-report.md written (model: sonnet (claude-sonnet-5-5) — Admin Evaluator default; 12m) |
   | break-it | skipped | advisory — not high-risk, no untrusted-input surface |
   ```

   There is no `repo-check` row: the gate was removed (`t-0a7c`); its canon-only checks run in `code-reviewer`, its stale-reference check in `tools/doc-check`. A table written earlier that still has the row stays valid — `sprint complete` and `check-evidence` read no gate by name except that at least one row must be `ran`.

   `code-reviewer` and `reviewer` are distinct gates — `code-reviewer` is wrapup's in-context
   8-dimension check (`skills/wrapup/gates/reviewer.md`, inline, findings only, no verdict);
   `reviewer` is the fresh-subagent advisory gate below (`skills/sprint/reference/review.md`,
   YES/NO verdict). Separate rows — never collapse.

   The `eval` row, by contrast, is just a shorter name for the **evaluator** gate (step 3,
   `skills/sprint/reference/eval.md`) — `eval` and `evaluator` are the one binding
   fresh-subagent gate, not two things, unlike the reviewer/code-reviewer pair.

   For the `reviewer`/`eval` rows, always suffix the reason with `(model: <model> — <source>)` —
   the value and source applied by the model-tier check below: an explicit `Gate model:` value,
   the gate's Admin Reviewer or Evaluator default as `<alias> (<id>)` (e.g. `sonnet (claude-sonnet-5-5)`: the alias is what the dispatch
   passes, the id is the registry's, so a later remap of the alias stays visible), `claude-sonnet-5` (the `canon-*` definition floor) when both
   fall through, or the exact session model id (e.g. `claude-sonnet-5`) on the fallback;
   never a paraphrase. Records which tier ran and why. On the `eval` row, also put the evaluator's elapsed minutes after the source (`; 12m`, from the dispatch
   result's duration or the gap between dispatch and report), so evaluator runtime is no longer unrecorded (`t-e3cd`); the report's `Evidence reuse:` line says what was reused.

   Use `ran`/`skipped`, always with a reason — even for gates that ran, note the evidence
   checked. Avoid bare "ran"; use e.g. `reviewed tools/sprint:179-191 and tests/sprint.sh:56-69`
   or `npm test passed 2026-06-13`. **`sprint complete` blocks without this section.**

## Light check

(t-7a51) A project whose `canon-config/pipeline.yaml` holds `light-check: on` (new projects get it from `sprint skills add sprint`) closes a
**two-way** change on a lighter path. `sprint confirm-close` decides it once from the diff (`sprint door`, from the commit the sprint
started at): a two-way door and a clean tree (the build committed) marks the ticket `light: true`, writes the
`skipped | light check (two-way)` rows for code-simplifier, code-reviewer, doc-audit, skill-eval, break-it, reviewer and mutation-test,
and prints the `Light check:` line; an uncommitted build is refused (t-323f: exit 1, nothing recorded, the files named; canon's
`.claude/subagent-runs.jsonl` never counts): commit it and run `sprint confirm-close` again; a one-way door or an
unreadable `git status` prints a `Full check:` line saying why and changes nothing. Then run the close with the skipped rows
above written (the reviewer gate, the wrapup gates and the mutation sweep are not dispatched), the evaluator on the Admin model: security-review, the full-suite stamp and the
binding evaluator always run. `sprint complete` reads the door again and refuses if the change grew one-way: remove `light: true` and
run the skipped gates; it also refuses a `light: true` that confirm-close did not decide for this close. Nothing marks a one-way change light; to force the full close on a two-way change, turn the project's light check off (Factory › Pipeline).

## Gate dispatch mechanics (reviewer + evaluator)

Configures the step 2-3 fresh-context gates below — not the wrapup pipeline above.

**The dispatch is `sprint gate-prompt <id> <role>`'s output, passed verbatim, and never instructs the run-id, report writing or the final `sprint eval-report show`** (t-87bd): the gate's protocol (eval.md step 8, review.md's report template) owns those, and the gate agents' files say it wins over any dispatch instruction about them (a dispatch that told the evaluator to take the run-id last left it never shown, and the close refused the report: t-dffa).

**Model tier for gates.** Which model the two close-gate dispatches below run on (Admin > Model
Tiers owns the defaults; `AGENTS.md`'s `## Model Tiers` only points here).

- **Explicit Gate model override wins — check first.** Read `plan.md`'s `## Sign-off` line
  for a `| Gate model: <value>` segment. Valid `<value>`s (case-insensitive): a model id
  (`haiku`, `sonnet`, `opus`), literal `session` to force full session-model review, or
  `openai:<id>` (below) — no separate `auto`; omitting the field already means automatic. Set only by a live user
  instruction ("run review/eval on haiku") or manual edit — never inferred or asserted by
  the dispatching agent itself. If asked verbally and the field isn't in `plan.md` yet, write it
  immediately, before continuing — so a compaction between ask and dispatch doesn't lose
  it. If present, skip the checks below and jump to **Apply the result** with this
  value. If absent, fall through.
- **`Gate model: openai:<id>` — a per-ticket OpenAI pick, Copilot CLI only (`t-ef27`).** Set from the
  board's Plan tab (registry OpenAI entries) or by hand; the id follows the same charset rule as any
  model id. It runs the **close gates only** — the session itself stays on the harness default, and
  `sprint-headless`/the cockpit spawn treat it as no `--model` (with a notice). Apply it by harness:
  - **Copilot CLI** (the dispatch tool is Copilot's `task`, not Claude Code's `Agent`): dispatch both gates
    with `model: <id>` (Copilot's own id for it, e.g. `gpt-6-luna`), recording
    `(model: <id> — Gate model override, OpenAI)`. If Copilot rejects the id — or the id is absent from
    Copilot's own model list, since a dispatch that returns without an error is not proof the model ran
    (live-observed, `t-ef27`) — treat it as unavailable (below); never try another OpenAI model or version.
  - **Fallback — loud, never a stop or a dispatch error:** if Copilot rejects the id, or the close runs in
    Claude Code or pi (which can't dispatch a non-Anthropic model), run both gates on the normal chain
    below (Admin default → definition floor) and record
    `(model: <alias> — fallback: openai:<id> unavailable in Copilot)` or
    `(model: <alias> — fallback: openai:<id> needs Copilot CLI)`. This recorded switch is the one explicit
    exception to the Copilot note's "never silently switch families" — an OpenAI pick is a deliberate
    cross-family choice, so it is announced, not silent.
- **Admin Reviewer and Evaluator defaults (`t-4b5a`, per role and agent since `t-8f6d`) — applies unconditionally, no risk exception.**
  Read the registry **directly from disk** (not an HTTP fetch — the board/server isn't guaranteed
  running during an interactive close): the user's edits at `$CANON_HOME/cockpit/model-tiers.json`
  (`CANON_HOME` defaults to `~/.canon`) if that file exists and parses as a JSON object, else the read-only seed
  `tools/sprint-check-app/model-tiers.json` (`t-5df2`). The seed is a plain relative path
  inside canon's own repo; in a consumer project (`tools/` not symlinked in) find it via
  `command -v sprint`'s containing directory instead (`where sprint` on Windows) —
  `sprint-check-app/` sits beside `sprint` there. The registry belongs to the canon install, so
  one Admin setting governs every project using it. Each gate has its own default:
  `defaults.reviewer.<agent>` for the reviewer and `defaults.evaluator.<agent>` for the evaluator, where
  `<agent>` is `claude` under Claude Code and `copilot` under Copilot CLI (a model `id`, e.g.
  `claude-sonnet-5`). **A file saved before `t-8f6d`** has `defaults.eval.anthropic` instead (the board
  reads it migrated but writes the new shape only on its next Save): when `defaults.<role>` is absent, use
  `defaults.eval.anthropic` for both gates. Under Claude Code find the id's entry in `models.anthropic`
  and read its `alias` (e.g. `sonnet`) — the Agent tool's `model:` param takes the short alias, not the
  full id. Under Copilot CLI the pick is **Copilot's own model id** (`t-aba6`: e.g. `claude-sonnet-5.5`, `gpt-6-luna`, read
  from Copilot in Admin): pass it as `model` as is (no alias, no mapping); if Copilot rejects it, treat it as unavailable with the
  `openai:` bullet's loud fallback, and record `Admin Reviewer default (Copilot)` / `Admin Evaluator default (Copilot)`. Under
  Claude Code or pi a `copilot` pick is never read. This applies to **every** ticket regardless of diff risk — a deliberate user choice
  (2026-09-23) that trades the former "code changes get full-strength review by default"
  posture for one admin-configurable default; the per-ticket `Gate model:` override (checked
  first, above) remains the escape hatch. **Interactive close only** — `tools/sprint-headless`/CI
  keeps reading only an explicit `Gate model:` (unchanged, `DECISIONS.md` 2026-07-27); extending
  it there is a distinct, not-yet-scoped follow-up. This supersedes the former structural
  low-risk classification (git-diff-based allowlist check), now fully retired.
- **Fail-safe for the Admin default — never a silent downgrade, never a dispatch error.** Treat
  the Admin-default step as absent **for that gate** and fall through to the gate definition's model floor
  (`claude-sonnet-5` in `agents/canon-*.md`, `t-c774`/`t-bdce`; on the fallback, the session model) if **any** of: the file
  is missing or unreadable; the gate's default (and the old `defaults.eval.anthropic`) is absent; its `id` has no matching entry
  in the registry; the **evaluator's** pick is a Haiku model (alias `haiku` or an id naming haiku: the binding gate is never
  Haiku, and the board refuses to save one); or, under Claude Code, the entry's `alias` is not one the Agent tool's `model:` param
  accepts (`fable`, `opus`, `sonnet`, `haiku` — Admin lets a user add models with arbitrary
  aliases, and an unrecognized value would make the dispatch itself error).
- **Apply the result.** With an explicit `Gate model:` value: `session` → pass **your own
  session model's alias** explicitly as `model` (`fable`, `opus`, `sonnet` or `haiku`). Omitting
  `model` would apply the `canon-*` definition's `claude-sonnet-5` floor, not the session model
  (`t-c774`). Any other value → pass it verbatim as `model` on both reviewer
  and evaluator `Agent` calls. Without one: each gate's resolved Admin default → pass its alias as
  `model` on that gate's `Agent` call (the reviewer and the evaluator may differ); if a gate's step fell through (fail-safe), omit `model` on that gate so the definition's floor
  applies (`claude-sonnet-5`; the session model only on the fallback). A `Gate model:` value is one result both gates share; their verdicts (YES/NO, pass/fail) stay
  separate from this check. **Name the source, not just the value**, wherever this result is
  recorded (Wrapup Gates table, `summary.md`) — `Admin Reviewer default` / `Admin Evaluator default`, `Gate model
  override` (including `Gate model: session`, recorded as `Gate model override — session`, and
  `Gate model: openai:<id>` under Copilot, recorded as `Gate model override, OpenAI`; its fallback is
  recorded as `fallback: openai:<id> <reason>`), `definition floor` (the fail-safe fallthrough; `session` on the fallback) — so a later reader can tell an admin-wide setting from a
  per-ticket decision, the same loudness convention `Gate model:` already follows.
- **The dispatch stays mandatory at every tier** — this check only picks the model, never
  removes the reviewer/evaluator dispatch. Unlike the retired low-risk check, the Admin default
  **does** apply to high-risk sprints too (that is the accepted tradeoff above); an explicit
  `Gate model:` override is how a high-risk ticket opts into something stronger.
- **Cross-harness caveat.** Applying the Admin default is confirmed only under Claude
  Code. Codex's generic `spawn_agent` call has no
  `model` field, but a named custom subagent defined in a `~/.codex/agents/*.toml` file can
  set its own `model`, overriding `agents.default_subagent_model`. Don't assume the default
  takes effect under Codex without setting up and testing such an agent file live — an
  explicit `Gate model:` override or full-tier review is the safe default until then.
- **Copilot CLI dispatch (harness-scoped, `t-bdce`).** Copilot CLI loads canon's `.claude/agents` gate
  definitions, but it **rejects Claude Code's model aliases** (`sonnet`, `haiku`, …). Pass **Copilot's
  model id** for the resolved tier instead: `sonnet` → `claude-sonnet-5.5`, `haiku` →
  `claude-haiku-5.5`. This mapping is for a `Gate model:` alias only: an Admin Copilot CLI default is already
  Copilot's id (`t-aba6`) and is passed as is. Copilot's ids can differ from the Admin registry's Anthropic ids, so don't copy the
  registry id blindly. If Copilot still rejects the id, its error lists the available ids: pick the
  **same family and version**, never silently switch families (the one exception is a per-ticket
  `openai:<id>` pick, an explicit and recorded family switch — see above), and record the id actually used on the
  gate's Wrapup Gates row. The definitions' own `model: claude-sonnet-5` floor is valid in both harnesses,
  and their `tools:` list carries `execute` (Copilot's shell) next to `Bash` (Claude Code's). Verified
  live on Windows: with `Bash` alone, the Copilot evaluator had no shell and couldn't produce a real
  run id. Copilot's `task` call needs `name` (without it Copilot refuses the call: `"name": Required`). The dispatch prompt
  (`sprint gate-prompt <id> <role>`, t-63c6: pass it verbatim) itself says "under Copilot CLI write no file; your final message is the report, first line first, nothing after the verdict":
  the gate has a shell, and on the Windows VM a reviewer tried to write its report through it although review.md said not to
  (t-2986). `sprint relay-report` takes no input: it reads Copilot's own session record, so never pipe or type the report into it. Under Copilot it also logs the gate's finish (`gate.finished`, t-e371); `sprint subagent-log` after it adds the cost row only.
  When it refuses, its message names the check that failed; fix that before dispatching again.
- **pi dispatch (harness-scoped) — encode, don't reconstruct.** pi has **no built-in
  sub-agents** (by design), so dispatch each fresh-context gate as a `pi -p` subprocess from
  Bash:
  `pi -p --no-session --no-context-files --no-skills --no-prompt-templates --no-extensions --no-mcp --tools read,bash,grep,find,ls --model "<provider>/<current session model>" "<gate prompt>"`.
  **Prefix it with the scope env** `sprint gate-snapshot pre` wrote beside the snapshot (`env $(cat .tickets/<id>/gate-snapshot.txt.scope) pi -p …`: `CANON_HOME` and `TMPDIR` in the gate's scratch scope, t-b7df): a subprocess is the one dispatch whose environment the orchestrator can set. Leave `HOME` alone (pi's own config lives there); the guard still refuses `canon update` on a real `HOME`.
  `-p`/`--print` is fresh — it does not load prior session memory (verified: a bare `pi -p`
  reports `memory=no`) — and `--no-session` keeps it ephemeral. The **model MUST be passed
  explicitly and set to the current pi session model**: a bare `pi -p` runs on pi's
  *config-default* model (verified: it reported `claude-opus-4-6…` regardless of a `kimi-k3`
  interactive session), and pi exposes no `PI_MODEL`/`PI_PROVIDER` env to read it from — so the
  dispatching agent supplies its own current model, as `provider/model`: a bare name such as
  `kimi-k3` is refused when more than one authenticated provider offers it (t-294e, verified on Pi 1.4.0).
  `--tools read,bash,grep,find,ls` is an allowlist of built-in names (lowercase), the
  read-only-by-prompt + Bash profile the gate contract requires; `bash` can still write, so read-only stays a
  prompt rule, as for the Claude gates. An allowlist replaces the old `--exclude-tools edit,write`, which never
  removed a tool an extension adds or overrides (an extension can replace `read` or `bash` under the same
  name, as Pi's own `ssh.ts` example does). **`--no-extensions --no-mcp` are required, not optional:** without
  them every installed extension (e.g. `pi-subagents`, which starts full agents with their own tools) and, on Pi 1.0.4+,
  MCP and `codemode` load into the gate, so it is neither read-only nor hermetic. `--no-extensions` also drops
  `pi-cc-header` (a startup header, no tools, no auth); verified live that the model call still works without it
  (`github-copilot/claude-haiku-5.5`; the same `opencode-go` credential failure with and without extensions is a
  401 from upstream of Pi, not a flag effect; its cause was not diagnosed). If a provider ever needs an extension to authenticate, load only that one back
  with `-e <path from pi list>` after reading its `registerTool` calls to confirm it overrides no tool.
  **Minimum Pi 1.0.4** (`--no-mcp`): on an older Pi, or one that rejects a flag, the gate does not run: stop and
  report it; never fall back to the old flags. The **hardened flags `--no-context-files --no-skills --no-prompt-templates` keep the `pi -p` gate hermetic** — it must not auto-load the project's context files, skills, or prompt templates: a fresh gate that inherited the project's own skills (including this `sprint` skill) would let it *reconstruct* the intended behavior instead of independently grading what shipped, defeating the no-implementation-history / no-project-context contract (these three flags are the hardened form observed in kimi's live VM dispatch — re-verify live on the VM, there is no pi in the evaluator here). **Also pass an explicit `Base ref: <fork-point>` in the gate prompt's Inputs** (the empty-diff/drift hazard and the fork-point recovery are documented in `shared-gate-protocol.md ## Base-ref derivation`) rather than relying on the subagent's own `sprint base-ref` (the merge-base of HEAD and origin's default branch): a `pi -p` subprocess derives its base ref live, so an advance of origin's default branch mid-run can converge merge-base to HEAD and empty the diff (the t-3864 hazard) — an explicit fork-point base ref avoids it. Record that same model on the `eval`/`reviewer` row.
  **Never** run a pi session's gate by shelling out to the `claude` CLI or onto a different model.
  This rule is **harness-scoped**: for a pi session the close gates run on the **pi session
  model**, full stop — not the Admin defaults, and not any model named elsewhere. Left to the
  model this dispatch is non-deterministic (a strong Claude model reconstructs it; a weaker/
  non-Claude model may shell out to `claude`, switch to the config-default model, and fail) — so
  follow this recipe verbatim rather than deriving one.

**Shared gate mechanics (reviewer + evaluator).** Seven rules, stated once:

1. Close confirmation authorizes spawning either subagent — never ask separately.

2. Both derive their own changed-files list via `git merge-base` — never pass one in.

3. Free a gate subagent's slot only when it still holds one. Under Claude Code, a
   `task-notification` with status `completed` (or an Agent result already returned) means there
   is nothing to stop — do **not** call `TaskStop`; it always errors with
   `not running (status: completed)`. Call `TaskStop` only for an agent still running that you
   must abandon (e.g. a gate needs a rerun while the first is in flight). On harnesses whose
   completed handles keep occupying a slot (Codex: `close_agent`), close each handle right after
   reading its verdict — closing the reviewer's before step 3 avoids a thread-limit block if the
   evaluator needs a rerun. If a stop call errors with `not running (status: completed)`, that's
   expected — proceed, don't retry or treat it as fatal.

4. Each subagent records its model designation in its report — the exact value applied above
   (an explicit `Gate model:` value, the gate's Admin Reviewer or Evaluator default as `<alias> (<id>)`, or the exact
   session model id, e.g. `claude-sonnet-5`), never a paraphrase — same value as the Wrapup
   Gates table's `(model: <model> — <source>)` suffix. **Each gate's dispatch prompt
   states that model designation** (`sprint gate-prompt` prints it; pass the prompt verbatim, t-63c6), because the
   report-body `Model:` line is a HARD RULE the CLI enforces at close
   (`_gate_eval_report_model` on `eval-report.md` always; `_gate_review_notes_model` when
   `review-notes.md` exists) — t-072d.

5. **What to pass for `<id>` in `sprint subagent-log`:** for the evaluator, its own `evaluator-run-id`: the close
   matches that exact id at any time distance, and any other id only within ±60 minutes of it (t-e201). For the other
   gates no id is checked, so a harness-provided dispatch id is not required. Use
   whichever is available: (a) a trailing `agentId: <id>` token if the raw Agent-call result
   exposes one, (b) otherwise a stable synthetic id such as `reviewer-<ticket-id>`. Do not stall or switch dispatch modes hunting for a
   token — a `Plan`-type foreground `Agent` call may expose none (reproduced in canon
   `t-9a75` and a separate Windows project `t-6cd0`).
   **Also pass the run's cost** (t-5ef3): `--tokens N --minutes M --tool-uses K` from the
   harness's hand-back for that dispatch (its total tokens, tool uses and duration), plus
   `--ticket <id>` (the tier is read from plan.md) and `--outcome pass|fail|budget` (reviewer
   YES → pass, NO → fail; evaluator `pass` → pass, anything else → fail). A dispatch that dies
   on its budget is logged too, `--outcome budget`. Omit a number the hand-back does not give,
   never guess one. In Claude Code `sprint gate-done` reads the totals from the gate's own transcript, so there is nothing to wait for or type (t-2f0b); `--tokens`, `--tool-uses` and `--minutes` are an override for a figure you have from the notice, logged as `typed` (shown as "reported" in `sprint gate-cost`) with a warning where it differs from the transcript. A direct `sprint subagent-log` call still takes them from the background task's completion notice (`<usage>`), which can arrive after the agent's report (it warns when a Claude Code gate row has no `--tokens`). Under Copilot CLI the session never sees them: pass `--ticket <id>` and `sprint subagent-log` fills them from Copilot's session record (t-46df). Log from the notification that says the agent completed; one that says it "stopped with background work of its own still running" is interim and its figures are partial. A gate notice that says the agent "is waiting on its own background work" is not its report either: run no `gate-snapshot post`, report check or relay until the agent's completed notice (t-47b3). A row logged early is replaced by calling `sprint subagent-log` again with the same `--agent-id` (it keeps the first row's `outcome` and `model`), or by running `sprint gate-done` again (it does not compare the snapshot a second time).
   Pass `--model <id>` too (t-3a14): the model this dispatch resolved to and passed (the Admin
   default's registry id, e.g. `claude-sonnet-5-5`, never its alias; the ticket's `Gate model:`; or the agent's floor), not one read back from the report.
   Leave it out when the model is unknown; never write a guessed one.
   `sprint gate-cost` summarizes these rows.

6. **If a subagent's Bash file-writing is refused outright** (permission boundary, not
   heredoc failure), **or the expected report file is missing after dispatch** (the subagent
   returned without writing it): do not retry or re-dispatch with a broader-permission
   `subagent_type`. If the returned text is a full report, run `sprint relay-report <id>` (add
   `reviewer` for the reviewer): it copies the report byte for byte from the harness's own transcript
   of the dispatch (t-ff14), so the main session never types a gate report (Claude Code's auto mode
   refuses that as a bypassed gate). Copilot CLI gates have no write tool: relay every evaluator and reviewer report
   this way (`sprint relay-report` takes no input: never pipe or type the report into it); the close checks eval-report.md against Copilot's session record (t-4084). Never compose a report from a bare verdict. For the evaluator, never write or edit
   `evaluator-run-id` yourself (live-reproduced on Windows/Haiku: an orchestrator wrote its own
   report with `haiku-eval-2026-09-23`); if the returned text is only a verdict, or its line 1
   lacks a `sprint run-id`-style `<epoch>-<n>` run-id, discard it and re-dispatch a fresh evaluator
   with the same `subagent_type`.

   **A gate that reports plan mode** (it says plan mode stopped it from running or writing; observed in a Claude
   cloud session that had planned in plan mode, t-b2e5) has graded nothing: re-dispatching hits the same wall, a
   report you write is not a gate, and `eval_override` is not a way around it. Stop the close and take the Mac
   close path in `docs/setup.md` › Claude cloud sessions: `tkt export <id>` without closing, then on the user's
   machine import, evaluate the PR head, `sprint complete`, `tkt merge-pr`.

7. **Snapshot the repo before AND after every subagent dispatch** (t-2756: `sprint gate-prompt <id> <role>` records the pre, and
   `sprint gate-done <id> <role>` runs the post and every step after it in this order, one call; what follows is what they run) with `sprint gate-snapshot` (a `sprint` subcommand: PowerShell opens a bare `.sh` file by file association instead of running it, t-96f1) — a gate is
   read-only by contract (`shared-gate-protocol.md ## Tools`), so any change outside the ticket's own `.tickets/<id>/` files is out-of-scope by definition,
   and an after-only check misses a discard (see below). `sprint gate-prompt` runs this for you immediately **before** dispatching (by hand only when no gate-prompt is used): `sprint gate-snapshot pre .tickets/<id>/gate-snapshot.txt --role reviewer|evaluator` (a fixed path inside the ticket folder, so it survives separate Bash calls and the tool ignores it; `--role` names the gate for the `gate.started` event, t-8854; a reviewer or evaluator that `sprint gate-prompt` would refuse is refused by `pre` too, with the same reason, before the snapshot, the gate scope or `gate.started` is written, t-40a9; from a land worktree, which has no `.tickets/` of its own, the path is the main checkout's, t-597f). With `--role` it also prints `the gate writes its report to <absolute path>`: give the gate that path, never `.tickets/<id>/…`, which a gate resolves from its own folder and, in a land worktree, turns into a `.tickets/` that hides the ticket (`post` and `sprint complete` then stop and name the files). It records
   the branch, HEAD, every ref, every branch and tag with its sha (a branch checked out in another worktree keeps only its name: a commit there is that session's work, not the gate's), the
   porcelain lines (untracked files expanded), a digest of the uncommitted tracked content (`git diff HEAD`) and the project's
   `.claude/subagent-runs.jsonl`, digest and rows (only this project's own `.tickets/` and that audit log are excluded from the tree comparison), and prints a recovery hash (`git stash create` — non-destructive; "nothing to recover" means no uncommitted tracked changes).
   Immediately **after** the gate completes, before reading its report, run `sprint gate-snapshot post .tickets/<id>/gate-snapshot.txt`, and only then `sprint subagent-log` (its append to `.claude/subagent-runs.jsonl` is a change the tool flags; run the next `pre` after it). Exit 0 means nothing moved but other tickets' audit-log rows (below); exit 1 names each
   difference (`BRANCH changed`, `HEAD moved`, `refs changed`, `working-tree paths changed`, `uncommitted content … changed`, the audit log). On any difference:
   - **Stop and surface it to the user with the PRE recovery hash** — do not silently continue, and do not auto-apply the stash (its content may conflict with
     changes made since). Do not "repair" on your own beyond what the user asks: a rename or junk commits are undone by hand (`git branch -m` back, `git reset
     --mixed <PRE head>` so working-tree files are kept, delete the junk by exact name — never `git clean`, which also deletes the user's untracked files).
   - **A path written or changed by the gate** (corruption/unexpected write) — `t-1781` twice caught a fresh-context evaluator corrupting the real
     `tools/sprint-headless` script this way; restore it (`git checkout -- <path>`) only after surfacing it.
   - **Uncommitted work discarded** — `t-00e9` (live-reproduced): a dispatched evaluator ran `git checkout -- <path>` to make a pre-existing test failure
     disappear, wiping the user's own uncommitted work; an after-only check reads the tree as clean afterward and misses it. The PRE snapshot is what makes
     this detectable.
   - **Branch, commits, refs, files outside `.tickets/`, or the audit log changed** — `t-bb2d` (live-reproduced): an evaluator's probe script ran with the real
     checkout as its working directory and renamed the branch, committed junk, wrote files in and outside the repo and overwrote the audit log. Porcelain status
     alone showed none of the first three.

   **The audit log is shared (t-9527):** every session on the checkout appends to it, so for a snapshot at `.tickets/<id>/` `post` passes a change
   that other tickets' rows explain (an appended row, one replaced under the same `agent_id` and `ticket`, the oldest rows pruned at the
   500-row cap) and stops on an overwrite, a removed row, or an added row that names this ticket, no ticket or is not well formed. A snapshot
   elsewhere stops on any change. A log over the cap (rows merged in from another copy) stops one gate at its next prune; the gate after it passes. A stop from a row without `ticket` (a hand `subagent-log` without `--ticket`) is this rule, not tampering.

   With no `.git` at or above the folder, or a `git init` repository with no commit on any ref, the tool prints a "skipped" warning and exits 0 for both `pre` and `post` — log that no
   corruption/discard detection ran for that dispatch (the same no-baseline fallback shape as `shared-gate-protocol.md ## Base-ref derivation`). A repository git cannot read (another owner, git not on PATH, an orphan branch or damaged HEAD beside commits, a corrupt index or ref, `core.bare` beside a work tree, a `.git` git answers past), a git call that fails during the snapshot, or a commit `pre` recorded that `post` cannot read, stops the gate with exit 1 instead: commit, or fix what it names. **Known
   limits:** a gate's own row naming another ticket, or a same-`agent_id`, same-`ticket` rewrite of another ticket's row, passes (it looks like another session's); the content of untracked files and anything outside the repository are not compared (new untracked paths are), and the tool detects, it does
   not prevent: a sandbox or read-only checkout for the gate would.

**Cloud tickets and the Mac (t-278d).** A non-board, non-Go ticket is planned (user-approved),
built, tested, graded by a fresh evaluator and stamped in the cloud. The Mac runs `tkt import-results` then
`tkt merge-pr` and does not rebase or re-grade: `merge-pr` merges a MERGEABLE+CLEAN PR on a newer main after its own
`scripts/test.sh` run, and only the graded head. Re-grade on the Mac only for: a board change (the board, its spec or runner: full board spec), a Go
change that needs a release (the daemon, the Go board, the headless helper), a high-risk ticket, or a PR head that differs from the graded head.
`tkt import-results` prints which apply. The gates are unchanged; the evaluator stays binding.

**A criterion only the Mac can run (t-0391).** A cloud ticket whose criterion only the Mac can run grades not-run in the cloud: plan `tkt import-results` and `tkt land` for it when the ticket is sent, and run `sprint gate-done` at hand-back with the interim usage (t-0391, t-a844; class: cloud-mac-only-criterion; id: P-175).

2. **Reviewer gate (high-risk; normal when switched on).** Skip when the tier is `normal` and the project's `on:` does not switch
   the reviewer on (t-1a01). Also skip if `plan.md`'s `## Sign-off` section's `Tier:`
   field value itself is `trivial` **or** `bugfix` (anchored to that field, so the word appearing
   elsewhere in Sign-off's free text — e.g. a `Risk:` one-liner discussing the decision — never
   triggers the skip). `bugfix` is the **eval-only** tier: it skips *this advisory reviewer* but,
   unlike `trivial`, still runs the binding evaluator in step 3. A sprint always starts as normal or high-risk (`SKILL.md`'s tiers never let genuinely
   trivial work start a sprint), but can be *downgraded* to trivial mid-flight if grill or
   impact analysis reveals the real change is a one-liner with no coordinated multi-file intent
   — write `Tier: trivial` and a one-line reason in `## Sign-off` if that happens. **This
   downgrade can never apply to any of `SKILL.md`'s four categorical not-trivial triggers**
   (new file, test/build-infrastructure wiring, hook/pipeline/post-commit script change, or
   coordinated multi-file intent) — those stay normal/high-risk regardless of how small the
   diff looks, so `AGENTS.md`'s "eval is mandatory" for those cases can never be bypassed by
   this escape valve.

   **Bugfix downgrade (eval-only).** The same mid-flight downgrade also supports `Tier: bugfix`
   for a small, well-contained fix. At close, if the actual diff is a single logic file **plus
   its covering test** — the test asserting an *independent* invariant, not a re-derivation of the
   code (see `reference/root-why.md`) — and **none** of the four categorical not-trivial triggers
   above is present, write `Tier: bugfix` in `## Sign-off`. That skips this advisory reviewer and
   the heavier wrapup gates (step 1), but **keeps the binding evaluator (step 3) and every CLI
   gate**. Eligibility is structural (read from the diff), not the agent's judgment of its own
   work. It is strictly safer than the `trivial` valve, which skips the evaluator too — the four
   triggers exclude `bugfix` for the same reason they exclude `trivial`. Absent an explicit, in-bounds downgrade, this gate is mandatory when it applies. Then
   always spawn a freshly invoked Agent subagent for the
   reviewer. Same-context review is not acceptable.

   Reviewer has no implementation history. Invoke with a clean context, per the model-tier
   check and shared gate mechanics above. **Pass `subagent_type: "canon-reviewer"`** on the
   `Agent` call (`t-c774`). It's canon's own agent definition (`agents/canon-reviewer.md`,
   installed into `.claude/agents/` by `sprint skills add sprint`/`refresh`). It fixes the gate's
   tools (Read, Grep, Glob, and a shell: `Bash` in Claude Code, `execute` in Copilot CLI; no Edit, Write or Agent), its **effort** (`high`, which a
   dispatch can't set any other way), and a `claude-sonnet-5` model floor that replaces "inherit the
   session model". Still pass `model` from the model-tier check above. It overrides the
   definition's model, so `Gate model:` and the Admin default behave exactly as
   before. Bash stays available for git and for writing the report via `cat >>`; if a harness
   refuses file-modifying Bash, the subagent relays its report in-response per
   `shared-gate-protocol.md ## Report-writing safety`.
   **Fallback:** if the dispatch fails because the agent type isn't found (a project not yet refreshed,
   Codex/Pi, or a Claude Code session started outside the project or before `sprint skills add` linked
   `.claude/agents`: `sprint start` warns about those, t-ff14), re-dispatch once with
   `subagent_type: "Plan"`, which also excludes Edit, Write and Agent. It returns its report;
   `sprint relay-report <id>` (mechanics rule 6) writes it. Append `(fallback: Plan)` to that gate's
   Wrapup Gates reason, so the missing effort setting is visible, never silent. Prompt: `sprint gate-prompt <id> reviewer`'s
   output, verbatim (t-63c6); it instructs it to:
   - Read `skills/sprint/reference/review.md` and follow the review protocol
   - Record its model designation per the shared gate mechanics above
   - Write findings to `.tickets/<id>/review-notes.md` and return the verdict line

   **If the subagent's Bash refused to write the file:** see shared gate mechanics (6) above.
   Check whether `.tickets/<id>/review-notes.md` exists after dispatch; if not, save the
   returned report text yourself.

   Verdict is `YES` (nothing in Act On) or `NO` (an Act On finding). The reviewer verdict is **advisory, not
   blocking** — surface findings to the user, record them in `review-notes.md`, then continue. Only the
   report's *shape* is enforced at close (`_gate_review_notes_shape`, t-de16): a `Changed files:` line
   with a path and one line per `review.md` step-4 concern (a finding, or `none — checked <what>,
   <file:line>`), then a `## Triage` line per bucket (`Act On`, `Consider`, `Noted`, `Dismissed`, t-f13a) with a
   verdict that matches it (`YES` exactly when `Act On: none`), so a `NO` arrives already sorted; a bare "No findings." is rejected — re-dispatch the reviewer if so. Do not wait for close to find
   out: right after the reviewer returns, run `sprint check-review-notes <id>` (the same check, read-only, t-c38e); on
   `shape refused`, re-dispatch a fresh reviewer then, naming the problems it printed.
   The evaluator (step 3) owns the binding gate. Record the reviewer outcome in the Wrapup
   Gates table with the Reason prefixed `verdict:` (e.g. `verdict: YES` or `verdict: NO — <one-line summary>`).
   A `YES` does not clear its `Consider` items: reproduce each one, then fix it, ticket it or dismiss it with a reason (t-79bf; class: verdict-read-not-considers; id: P-066).
   A reviewer fix that changes behaviour a criterion states (a closed "exactly" list included) needs the user's yes and the criterion reworded in the same pass, or the evaluator grades the old wording (t-aba6, t-864c, t-27e5, t-9b13; class: fix-outruns-criterion; id: P-124).

   **Log the subagent run.** Immediately after the reviewer subagent completes (and after `sprint gate-snapshot post`, step 7), run
   `sprint subagent-log --agent-id <id> --agent-type reviewer <cost flags, (5)>`. This writes to the same `.claude/subagent-runs.jsonl` audit trail as the
   evaluator's own log call (step 3) — required now that no `SubagentStop` hook does this
   automatically. `_gate_eval_report` (step 3) matches the evaluator's run-id as `agent_id`, or else a timestamp
   within ±60 minutes, never `agent_type`, so this reviewer entry isn't what satisfies that specific gate — the evaluator's
   own log call is. Log it anyway: it's the complete audit trail of which subagents actually ran
   this sprint, not just the one the close gate happens to check.

   **What to pass for `<id>`:** see shared gate mechanics (5) above.

3. **Evaluator review (non-trivial tiers — normal, high-risk, bugfix).** Before dispatch, run `security-review`, its fixes, the mutation sweep and the fast evidence (step 1's "Security review runs last"). Skip only if `plan.md`'s `## Sign-off` `Tier:` field
   value is `trivial` (which can never apply to `SKILL.md`'s four categorical not-trivial
   triggers). **Unlike the reviewer gate, `Tier: bugfix` does NOT skip this gate** — bugfix is
   eval-only, so the binding evaluator always runs; that is exactly what makes the reviewer-skip
   safe. For normal, high-risk, **and bugfix** sprints, always spawn a freshly invoked Agent
   subagent for the evaluator review, per the shared gate mechanics above.

   Evaluator needs a fresh context, no implementation history, grading adversarially against
   `acceptance.md`. Same-context review, self-review, or "reviewed directly because delegation
   needs approval" is not acceptable for normal/high-risk sprints. If the runtime can't spawn
   the evaluator subagent, stop closeout and report the blocker.

   **Evidence pre-flight (t-a3d7).** Before dispatching, run `sprint check-evidence <id>` (bare, on PATH; read-only but for the events it writes). It also refuses a `revert-proved by hand (N)` row that `evidence/reverts.log` does not back (t-5814), that is not fresh with exit 0, or that leaves an `unproven:` condition without its own answer in `evidence/reverts-triage.md` (t-6fa4; the line's form is in `skills/mutation-test/SKILL.md`). It first runs the cap check (t-c990): a `tools/caps.tsv` file this branch changed that is over its cap refuses here and again at `sprint complete` (and writes `budget.exceeded` on each run); one the branch did not change, and `LEARNINGS.md` always, only warn. A cap's number is also pinned in `tests/caps.sh` and `docs/releasing.md`: grep the number before changing a cap (t-2ce8, t-21d8; class: cap-pinned-thrice; id: P-122). It runs
   `sprint evidence check` at HEAD and exits 1, naming each log and its fix, unless every top-level log in `.tickets/<id>/evidence/` is
   `fresh` with `exit=0` or `covered` (t-749b: a heavy log is `defer` here and refused only at `sprint complete`). On exit 1, do not dispatch: re-stamp or fix what it names, and move a log kept for history or
   produced off-tree (a probe commit, a deliberate mutant run) into a subfolder of `evidence/`, which `check` never scans. A stale
   or failing log otherwise costs a failed evaluator run and a point of `eval_fail_count` (t-f889).
   A log is stale after any non-neutral tracked change, with one exception (t-29ee): a shell suite `tests/<x>.sh` that the stamped command cannot run. For a
   board-spec log (`tests/run-board-spec.sh` with plain flags) and a mutation sweep whose `--map` tests are all `go -C tools/canon-go test` with plain arguments
   (package paths, `-v`, `-race`, `-short`, `-count`, `-timeout`, `-run NAME`), a suite that none of that command's sources names, directly or through
   another suite, leaves the log `fresh` (t-749b: so does a Go `*_test.go` file under `tools/` for a board-spec log: `go build` never compiles one into the board), and the line says which files were outside its scope. A deleted suite, a mapped file, a source that builds a
   `tests/` path at run time (`sprint evidence scope-audit` lists it) and any other argument keep the log stale. The full suite,
   pre-gate and every other command stay stale on any change, and the evaluator is still dispatched on every tracked change to the graded head.
   **Close-speed rules (t-2ce8; mutation-sweep reruns after a commit cost 20 h of 38.6 h of evidence reruns in 30 days).** Stamp nothing until the reviewer's and security-review's fixes are committed, and never edit a tracked file while a stamp runs (the stamp refuses and the run is lost). A stale exit-0 log whose stamped command is the `mutant-sweep` program itself (argv[0]: `mutant-sweep`, `tools/mutant-sweep`, a path ending `/tools/mutant-sweep`, or `python3 …/tools/mutant-sweep.py`; never a `bash -c`/`env` wrapper) prints `note` in `sprint check-evidence`, not `REFUSE`: the sweep is non-binding, so do not re-stamp it (except `reverts.log` under the `revert-proved by hand (N)` row below, which must be fresh, t-6fa4); a failing or unstamped sweep log still refuses, and the evaluator reuses only `fresh` logs. A `mutation-test | skipped | revert-proved by hand (N)` row is allowed only with a stamped `evidence/reverts.log` whose `PROVED` count is N (`mutant-sweep --reverts`, `skills/mutation-test/SKILL.md` "Hand revert proofs"): run it unstamped before the reviewer, stamp it after the last reviewer or security-review fix, and give each `unproven:` condition a row or its own answer line in `evidence/reverts-triage.md`. `sprint check-evidence` refuses the row on a count mismatch, a missing, unusable or out-of-date log, or an unanswered condition; the evaluator judges the reasons and any check the list cannot see (`eval.md`). A full-suite log (`scripts/test.sh`, optionally `--jobs N`) is `covered` instead of re-run when (a) the only changes since its stamp are registered suite files (`scripts/test.sh --list`) that no other tracked non-`.md` file in `tests/`, `scripts/`, `tools/` names (`tests/suite-map.txt` and `tests/pre-gate-suites.txt` only select suites, so they do not count), and/or (b) it failed only with `FAILED: <suite> (exit N)` lines (no run-level `FAIL:`) on suites whose paths the branch did not change (merge base with `main` or `origin/main`; graded on `main` itself, t-749b, the ticket's own base from `canon-go ticket-base`); and fresh exit-0 `sprint evidence stamp <id> <name> -- scripts/test.sh --only <suite> [--only <suite>]…` logs at the graded head re-ran every one of those suites. (c) t-ef9c: other changed paths count when `tools/covering-suites.sh` maps them to suites (no `ALL`; the map, its reader and `tests/pre-gate-suites.txt` unchanged; graded head = the clean `HEAD`) and `--only` logs re-ran those suites plus the pins: after a late fix, stamp the command the `hint:` line under the stale log prints, never the full suite again. Anything else (an unmapped helper, the runner, a suite the branch changed) needs the full re-stamp.
   **Heavy stamps after the evaluator (t-749b; t-3a9c's evaluator was refused 8 times for stale evidence, each a full suite or a 30-minute full board spec re-run after a late fix).** The evaluator grades the fast evidence: `sprint fast-evidence <id>` stamps `test-sh-fast` with exactly the suites `tests/suite-map.txt` selects for the ticket's change (`sprint evidence fast-labels <id>`, from the older of the merge base with `main` and the ticket's own base, as `sprint door`), plus the pins; when the map selects the full suite (a hub, an unmapped path, a consumer project with no map), it stamps the full suite as `test-sh` (or names the stamp for a project whose command is not `scripts/test.sh`), which then serves both steps; an optional suite (`scripts/test.sh --list-optional`) the change touches, which no full run starts, is stamped as `test-sh-optional` and refused until it has an ok log (t-836a); a `test-sh.log` that `sprint evidence check` reads `fresh` with exit 0 is reused, with no new run (t-4c25: the cloud has no pre-commit cache). `sprint evidence check` re-derives the labels at the graded head: a `test-sh-fast` log that misses one is `stale` with a `hint:`, and a `test-sh` log that is a `scripts/test.sh --only` re-run is never the full suite. Add the Test Plan's `--grep` board spec runs here too. Before the evaluator, `sprint check-evidence` prints a stale heavy log (`test-sh.log`, a full `tests/run-board-spec.sh` log, a guard over one) as `defer`, not `REFUSE`; every other log still refuses, and so does a heavy log that is fresh and red (t-0517: the evaluator would grade a tree whose suite fails at that commit; `gate.rejected` reason `check_red`, `check` naming the log). The reviewer has the same rule earlier (t-0517): `sprint gate-prompt <id> reviewer` and `gate-snapshot pre --role reviewer` refuse while `pre-gate.log` is missing or not fresh with exit 0, or any `test-sh*.log` is red, fresh or stale (`check_red`); a suite log that passed, stale or absent, never blocks it, since suite stamps come after the reviewer (t-c923). After the evaluator's `pass`, stamp the heavy evidence once: the full suite (`sprint evidence stamp <id> test-sh --clean-copy -- <project test command>`) and the full board spec the Test Plan names. `sprint complete` then refuses (`gate.rejected`, role `test-stamp`, reason `stale_evidence`) until the walk to the close holds (`test-stamp` is off for Manual and a project with no test command) and `sprint check-evidence <id> --close` is ok, the heavy logs included; a trivial tier is exempt. A red heavy run means a fix, and the graded-head rule then asks for a fresh evaluator: the binding evaluator still grades the commit the heavy logs passed at.

   **The listed tests run before the evaluator (t-e2cf).** The callers list (`sprint callers <id>`) names tests that use what the change touched. `sprint check-evidence` and `sprint gate-prompt <id> evaluator` refuse until the suites of the listed test files have an ok log at HEAD and, where the project has `tests/run-board-spec.sh`, `board-spec-listed.log` records every listed board case as run; `sprint fast-evidence <id>` does both, and `sprint close` runs it by itself. A failed scan refuses; a scan at its time limit requires what it found; no base or no `scripts/test.sh` is said, never refused, as are helpers, titles the scan cannot read and too-common names. A Manual ticket, or a pipeline with `fast-evidence` off, is told and never refused. The reviewer is never held for this, and neither the full suite nor the full board spec is replaced. For the listed places that are not tests, say what you did: `sprint callers <id> --answer "changed ..."` or `"checked, no change needed"`; the evaluator's prompt shows it, and nothing refuses for it.

   **One full run per tree (t-e398; t-749b's close ran the same tree twice, 432 s each), and one covering run (t-e84b).**
   - **The hook keeps its run.** On a clean tree (no unstaged or untracked file) pre-commit runs its suites in a clean copy of the staged tree and keeps the log, the newest 3 of each kind: a full run in `<git common dir>/canon/full-suite/<tree>.log`, a covering run (`--only`, from `tests/suite-map.txt`) in `canon/only-suites/<tree>.log`. Any other tree, a repo with submodules, or `CANON_PRECOMMIT_IN_PLACE=1`, runs in place and prints `not cached: <why>`. Use that variable for a suite that needs an ignored build file, which the copy does not have.
   - **A second try of the same tree runs nothing.** When a kept log of exactly that tree passed the same command (a covering run: every wanted suite), the hook prints `reused` and goes on.
   - **Stamps reuse it.** `sprint fast-evidence` and any `--only` stamp not named `test-sh` copy a kept covering log that ran every wanted suite. A `test-sh` stamp of `scripts/test.sh` copies a full run kept in `canon/full-suite/`: the hook's, or a passing `--clean-copy` stamp's, which is kept there too. It never copies a log under `.tickets/`, which a commit can write (t-d729). Both take `--clean-copy` or not, and print `reused`.
   - **When a reuse holds.** The log's exit is 0, its commit differs from HEAD only in the evidence-neutral paths, tracked files are clean, the stamp runs at the repo root, the repo has no submodules, and no symlink is on the way. Otherwise the suites run. `check` reads such a log `fresh` by content (`same tree as graded`).
   - **Batch the gate fixes into one commit.** Every hub commit (`tools/sprint`, `tests/helpers.sh`, `scripts/test.sh`) is a full run.
   - **Touch nothing while a heavy stamp runs.** That includes `tkt create` and `.tickets` edits: a tree change voids a full board spec (exit 2; t-749b).
   - **Never pipe `git commit`.** The hook's last line is `[pre-commit] exit <N>`, on stderr (`git commit … 2>&1 | tail -1`). The commit's own exit code is better.

   **Manual QA (t-aa24).** A user's by-hand testing is evidence the evaluator can only see if it is recorded: `.tickets/<id>/evidence/manual-qa.md`, written by `sprint manual-qa <id> [--by "<who>"] --step "<what>|pass" [--step "<what>|fail|n/a" ...]` (header: `HEAD <sha> <UTC time>`, `By: <who> on <machine>`, one table row per step; it refuses an empty record, a bad result, more than 60 steps, a symlink). **The record is the person's (t-a238):** the steps and the name come only from the person's own message. Ask what they tested and saw; never record a check you did not see, and never write a step yourself. `--by` defaults to the project's git user.name, so leave it out unless the person gave a name; a name that is an agent or model word (claude, copilot, codex, gpt, gemini, haiku, sonnet, opus, agent, assistant, model, ai, llm) is refused. When the person chooses to skip the check, record their waiver, never a pass: `sprint manual-qa <id> --waived-by "<their name>" --reason "<their words>"` (`Waived by: <who> on <machine>`, one `| <reason> | waived |` row). Offer it only when they ask to skip. Gates accept a fresh waiver like a pass; check-evidence, the card and `summary.md` say "waived by <who>". In `summary.md` a waived `[manual]` item is `waived`, naming the person, and the summary says who wrote the steps and carries the evaluator's caveat on `[manual]` items (what it could and could not check). `sprint check-evidence` lists it (fresh by `evidence.sh`'s own rule for logs, which ignores the evidence-neutral files, `sprint evidence neutral` lists them; stale, failing or malformed is refused) and refuses to clear the dispatch while a criterion tagged `[manual]` in `acceptance.md ## Criteria` has no fresh record, printing the criterion and the command: ask the user what they tested and what they saw, record it, and re-run the pre-flight. Paste the pre-flight's output into the evaluator's prompt so it never depends on memory that a record exists; the evaluator reads it as the user's own report (`eval.md` step 5b), grades the `[manual]` criteria it covers from it plus one cheap spot check, and says so in Findings. A criterion or a Test Plan line that a reviewer's fix changes is amended in `acceptance.md` in the same step: the evaluator grades what is written (t-154b: correct code failed on a criterion nobody updated, a second 6.7-minute run).

   **Retry budget.** Before dispatching, read `eval_fail_count` from `.tickets/<id>/ticket.md`
   (absent on tickets predating this field means 0). If it is already 3 or more, do not dispatch
   another evaluator subagent. Instead, stop here and tell the human explicitly:
   "Evaluator has failed 3 times on this ticket — retry budget exhausted. Either diagnose the root
   cause outside this automated loop, or set `eval_override: true` with a dated waiver (see
   acceptance.md) to close anyway." This is a soft, informational nudge against blind
   auto-retries on a stubborn finding — it does not change `_gate_eval_report_verdict`'s close
   gate mechanics or add a second enforcement layer on top of `eval_override`, which stays the
   sole, intentionally human-only escape hatch.
   **After a fail (t-6387).** Add a dated line to `acceptance.md` `## Evaluator fails` naming the criteria that failed: the next run overwrites the report. Then ask whether the failed criterion has a limit. If it has none (the evaluator found some of a set nobody can list), settle the limit with the person before you fix instances. If it has one, before re-dispatching after a fail that names N untested lines, sweep every changed line of that kind (`git diff -U0 <base> | grep echo`), not only the N (t-9a2d; class: fix-only-named-findings; id: P-003). After a second fail, when the same criterion failed twice, or you cannot tell: no third evaluator until the person has answered whether the criterion is wrong. Write their answer in the same section; in that case, at a count of 2 with no answer there, dispatch no evaluator. When the two fails name different criteria, no answer is needed: say so there and go on. `sprint eval-verdict` prints the reminder; nothing refuses the dispatch.

   Invoke a fresh Agent subagent with a clean context, per the model-tier check above. Pass
   `subagent_type: "canon-evaluator"` (`agents/canon-evaluator.md`), with the same `model`
   override, rationale and `(fallback: Plan)` rule as the reviewer gate above. Prompt:
   `sprint gate-prompt <id> evaluator`'s output, verbatim (t-63c6); it instructs it to:
   - Read `skills/sprint/reference/eval.md` and follow the eval protocol
   - Record its model designation per the shared gate mechanics above
   - Write its report to `.tickets/<id>/eval-report.md` and return the verdict line

   **If the subagent's Bash refused to write the file:** see shared gate mechanics (6) above.
   Check whether `.tickets/<id>/eval-report.md` exists after dispatch; if not, save the
   returned report text yourself.

   **Stale-eval guard (t-1b74).** The report's `graded-head:` line is the commit the evaluator graded. `sprint complete` blocks the close when it is
   missing, ambiguous or not a commit, or when any tracked file other than the late docs (`.tickets/`, LEARNINGS, DECISIONS, HANDOFF, PROMOTED, AGENTS.md, any CLAUDE.md, `.claude/subagent-runs.jsonl`) and
   `dist/` differs from that commit, committed or not, in the worktree the sprint ran in (a linked worktree is graded on its own commits); `eval_override` does not bypass it.
   The project's own `.gitignore` and `.gitattributes` may differ only by exactly the edit canon's skill setup makes there (the mirror and
   agents entries, the `canon:gitattributes` block; the gate replays the real writers and compares bytes), which registration leaves
   uncommitted (t-52f0); any other change in them still blocks. So **any change after grading, including
   fixes made after the advisory reviewer, needs a fresh evaluator dispatch** (re-run the step); never edit `graded-head:` to match. Untracked files
   are ignored.

   **Record the verdict.** Immediately after reading `.tickets/<id>/eval-report.md`'s verdict
   line, run `sprint eval-verdict <id>` (bare — it's on PATH, same as `sprint`/`tkt`). This
   writes the outcome into `ticket.md`'s `eval_fail_count` field — incrementing on `fail`,
   leaving it unchanged on `pass` — so the retry-budget check above sees real state on the *next*
   `sprint complete` invocation, regardless of whether this one goes on to reach step 9's CLI
   call. Run it on a `pass` too: the field is the ticket's lifetime fail count, which the board's
   type-outcome badge and audits read (t-ecf8). See
   `standards/ticket-layout.md`'s `eval_fail_count` field contract for the full mechanics. A verdict line in another shape
   (`verdict: pass —`, bold, a heading) is refused, exit 1, with the count unchanged: ask the same evaluator to fix only that line
   (t-c723).

   **Log the subagent run.** Immediately after the evaluator subagent completes (and after `sprint gate-snapshot post`, step 7), read the
   `evaluator-run-id:` field it wrote as the first line of `.tickets/<id>/eval-report.md`. **Before
   trusting it, verify it's genuine and of this dispatch:** `sprint gate-done` does so before it logs anything (t-e201). It compares
   the run-id's embedded epoch (the number before the `-`) with two file times, never with the time now:
   - **the report's own modification time**, at most 400 s apart in either direction. `eval.md` step 8 re-stamps the id immediately
     before writing the rest of the report (t-a29b), so a real one is seconds away, plus any cleanup after the last stamp (t-95c1). Further
     apart, the run-id is fabricated (a model composing a plausible number: `t-7ec6`, about 2 years off) or the subagent's clock is broken;
   - **the dispatch**, `gate-snapshot.txt`'s time while that file says `role=evaluator`: a run-id from before it is a report left from
     an earlier round.

   A refusal on either, or on a time it cannot read, logs nothing: do not log or trust the report; discard it and re-dispatch a fresh
   evaluator (a time it cannot read: fix that and run gate-done again). A late hand-back is no reason to discard: the harness delivers it only at a turn boundary, so
   its age says how long the turn waited (a person's answer), and gate-done logs it with the line `logged N s after the evaluator's run-id`.
   Only where no evaluator dispatch time is recorded (a folder without git, or a later `evaluator2` dispatch) is a run-id more than
   400 s old also refused for its age. Two limits: a report `sprint relay-report` copies carries the relay's time, so relay it within 400 s of the
   hand-back; and `sprint gate-prompt <id> evaluator` run again after the report landed records a new dispatch, which the report is then older than:
   run gate-done first. Once
   verified, run
   `sprint subagent-log --agent-id <evaluator-run-id> --agent-type evaluator <cost flags, (5)>`. `sprint complete`'s close gate (`_gate_eval_report`)
   hard-fails if `.claude/subagent-runs.jsonl` doesn't exist, or exists but has neither an entry whose `agent_id` is exactly that
   `evaluator-run-id` (at any time distance, t-e201) nor another within ±60 minutes of it — this CLI call is what satisfies that check now that
   no hook does it automatically. Skipping it risks a confusing close-time failure on an
   otherwise-passing sprint. This freshness check is scoped to the evaluator only — the
   reviewer's `review-notes.md` has no equivalent mechanical authenticity gate to protect.

   **What to pass for `<id>`:** see shared gate mechanics (5) above. For the evaluator
   specifically, reusing the `evaluator-run-id` (from the report's first line) is the
   recommended value — it ties the audit line to the exact run recorded in the report.

   Read `.tickets/<id>/eval-report.md` after the subagent completes and free its slot only if
   the harness needs it (shared gate mechanics rule 3). Surface any `fail` findings to the user before proceeding
   — this includes any report where individual criteria/test-plan items graded `partial`
   **or `not-run`**, since `eval.md` requires the verdict line to be `fail:` whenever a partial
   or not-run exists (there is no separate non-blocking `partial:`/`not-run:` verdict — `not-run`
   means a load-bearing check could not execute, distinct from `fail` but equally blocking, and
   `_gate_eval_report_consistency` mechanically rejects a `pass:` verdict contradicted by any
   such row). Do not advance to step 4 if the evaluator
   verdict is `fail` — **unless** `ticket.md` has `eval_override: true` set and
   `acceptance.md` records at least one dated waiver (the coarse check `_gate_eval_report`
   also enforces mechanically). Read this field; never write `true` to it — `tkt create` seeds
   every ticket with `eval_override: false`, but no `tkt` command ever sets it `true`, and an
   agent must not hand-edit `ticket.md` to flip it even if the user asks directly (see
   `standards/ticket-layout.md`'s field contract). **Activation path:** only a human may
   hand-edit `ticket.md` to set `eval_override: true`, outside of any agent session — this is
   intentionally high-friction and auditable. The override does NOT mean every failing
   item is automatically covered — steps 4-5 below still individually confirm, per item,
   which specific failures are genuinely waived versus real defects; a mechanical per-item
   check was tried and abandoned as unsound across five rounds of adversarial review (see
   `DECISIONS.md`, `t-c0e6`) — this human judgment is the actual verification, not a
   formality. If the override applies, record it explicitly in the Wrapup Gates table's
   Reason (e.g. `verdict: fail — closed under eval_override=true, see acceptance.md`) and in
   `summary.md`, so the reliance is greppable later — never silently proceed as if the
   verdict were `pass`. Record the eval outcome in the Wrapup Gates table with the Reason
   prefixed `verdict:` (e.g. `verdict: pass` or `verdict: fail — <one-line summary>`).

   **Advisory batch (t-9e7a).** When two or more of skill-eval, break-it and the reviewer run at a close, dispatch them in one message inside the reviewer's `gate-snapshot pre`/`post` window: the reviewer, break-it and every skill-eval executor together; each skill-eval grader as soon as its executor returns. None writes a tracked file while it runs (break-it works on a snapshot outside the repo; skill-eval's history line waits), so `post` stays truthful. After all return: `post`, then each `sprint subagent-log`, then `tools/skill-eval-history.sh` and its commit, then the fixes from all three, then security-review, the sweep and the evaluator, which stays last and alone. In the batch neither report is readable by the other gate: break-it's snapshot has no `.git`/`.tickets`, and the reviewer's prompt names no break-it output. The trade (user, 2026-11-20): a break-it fix no longer gets the advisory reviewer; it still gets inline security-review, which covers the same untrusted surface, and the binding evaluator. Wall time is the longest of the three, not their sum (t-2ce8: ~10 min sequential from close start to the reviewer's end). Label each result by the agent that returned it, never by arrival order, and hand each skill-eval grader its executor's report verbatim (t-9e7a; class: parallel-result-mislabel; id: P-121).

   **Break-it (advisory, high-risk or untrusted-input sprints).** Optionally dispatch, after the wrapup gates and
   in one message with the reviewer (the advisory batch above, t-9e7a; its fixes get security-review and the evaluator), an isolated
   hostile-input subagent on a history-free snapshot of the changed code — read
   `skills/sprint/reference/break-it.md` and follow it. It never blocks close; re-run every claim it
   makes yourself, triage each reproduced defect (fix with a regression test / ticket / accept with a
   reason), and record the outcome in the Wrapup Gates table (`ran | N of M claims reproduced, K fixed
   (advisory)` or `skipped | <reason>`). One pass; a second only if the first found a medium-or-higher
   defect you fixed.

   **Second evaluator (advisory, opt-in, t-864c).** After the binding evaluator passes (and its row is written), run `sprint second-eval
   <id>`. It prints `skip: <reason>` (no Second eval model in Admin > Model tiers for the agent: Off is the default; `Second eval: off` on
   the Sign-off line; not high-risk without `Second eval: on`), or the model to use: never the Evaluator's (Admin refuses that pick) and
   never the ticket's `Gate model:`. Skipped: nothing more, and no row is needed. Otherwise dispatch once more as the binding
   evaluator (`sprint gate-snapshot pre … --role evaluator2`, `canon-evaluator`, on that model) with `sprint gate-prompt <id> evaluator2`'s output
   verbatim: it names `.tickets/<id>/eval-report-2.md` as the report (eval.md: a named report file replaces `eval-report.md`
   everywhere, so the binding report and its run-id are never touched); then `sprint gate-snapshot post …` and `sprint subagent-log --agent-id
   <its run-id> --agent-type evaluator2` with the cost flags. Run `sprint eval-compare <id>`: it lists each Criteria or Test Plan row whose
   grade differs (or that only one report has) and ends `Disagreements: <n>`. Show every difference to the user, who decides (fix it, or
   keep the binding grade with a reason); a disagreement never fails the close by itself. Record `| second-eval | ran | <model>;
   Disagreements: <n>; <what the user decided> |`: when `eval-report-2.md` exists, `sprint complete` refuses without that row and its
   count. The binding gate reads only `eval-report.md`; a change you make for a disagreement is a tracked change after grading, so it
   needs a fresh binding evaluator.

   **The report must be backed by a real transcript (`t-0231`).** `.claude/subagent-runs.jsonl` cannot prove a dispatch:
   `subagent-log.sh` writes whatever `--agent-id` it is given, so an agent that hand-writes `eval-report.md` can also log a
   fake run. Under Claude Code, `sprint complete` therefore also requires the harness's own transcript of the dispatch
   (`<config>/projects/*/*/subagents/agent-*.jsonl`, from any session, modified from a minute before the run-id to an hour
   after it) to contain the report's `evaluator-run-id`, this ticket's id and every `pass:`/`fail:` line of the report (a `fail:` line under 8 characters is skipped). The transcript's
   `.meta.json` must name a `canon-evaluator`, or `Plan` (the fallback above) whose transcript shows `reference/eval.md`.
   A hand-written report, a run-id copied from another ticket, a dispatch of another agent type, a `fail:` hand-flipped to
   `pass:` (or a `pass:` line added under a real `fail:`), and a `pass:` line too short to verify (bare `pass:`, or one whose first 8 characters are not plain ASCII or contain a quote or backslash, e.g. `pass: ✓` or `pass: "all" met`) are each refused. It fails open, with a `Note:`, where it
   cannot check: outside Claude Code (Copilot CLI, pi, Codex) or where no subagent transcripts exist under the config root.
   It guards against a weak model re-creating the report, not against someone who unsets `CLAUDECODE`. If it refuses a
   report a real evaluator wrote (for instance one so old that Claude Code has since deleted the harness's transcripts),
   re-dispatch the evaluator; never edit the report.

4. **Test verification.** Review each item in `acceptance.md ## Test Plan`:
   - **Coverage check, before grading individual items.** Confirm every `acceptance.md ## Criteria`
     item has at least one `## Test Plan` line that actually exercises it — not just restates
     it. Treat missing coverage as a blocking gap: do not proceed until a real test-plan item
     is added and run.
   - ✓ passed | ✗ failed | ? not run (maps to `eval.md`'s `pass`/`fail`/`not-run` — same three
     states, different notation since this step is a human-facing recap, not the evaluator's
     own report format). A **scenario-backed** item — a Test Plan line naming a runner command
     (e.g. `node dsl_runner.js specs/x.feature`) — should show ✓/✗ from an actual run, not `?`:
     the evaluator runs it rather than reading it (`eval.md` steps 6–7).
   - If any ✗ or ?: report which tests did not pass. Do not close the ticket. Stop here.
   - An evaluator's "pre-existing failure" is a claim about its scratch copy (no `.git`, a different environment). Before accepting it or telling the user, re-run the named tests in the real tree, uncached (for example `go test -count=1`).
   - Include impact and regression tests.
   - Classify required evidence for each item. Load-bearing test/tool evidence must fail closed
     when unavailable; preferred evidence may degrade with disclosure; decorative evidence can
     be dropped. Cached evidence counts only when source, timestamp/version, freshness window,
     and why that freshness is acceptable are stated.
   - Confirm test results are documented in `acceptance.md` (pass/fail per item, date run, and
     the evidence checked).
   - Proceed only when all tests are ✓ or explicitly waived by the user with a documented
     reason.

5. **Acceptance check.** Review each item in `acceptance.md`, including `## QA`'s "Tested
   locally" checkbox — the evaluator does not grade QA (see `eval.md`'s Gotchas); this step is
   where a human confirms it reflects real verification, not just a checked box:
   - ✓ met | ✗ not met | ? uncertain
   - If any ✗: report what is missing. Do not close the ticket. Stop here.
   - Do not mark an item met from weak evidence: empty or stale output, no stated search scope,
     vague prose, uninspected generated output, or citations that do not point to changed or
     directly relevant files.
   - Proceed only when all criteria are ✓ or explicitly waived by the user.
   - `sprint complete` also refuses when plan.md's `## Approach` changed after `sprint approve <id>` pinned it (`Approved: sha256:…`): show the user the change, then re-run `sprint approve <id>`. A ticked box with no pin only warns.

6. **DECISIONS.md.** Append any durable decisions made during this sprint — non-obvious
   architectural choices, explicit tradeoffs, out-of-scope calls. One row per decision. Write
   the WHY, not the what, and keep the row short (t-79bf): the rule, its falsifier and the ticket id,
   about 400 characters; the reasoning stays in the ticket's plan.md and research.md. `sprint complete`
   prints a line for a row of this ticket over 600 characters. Skip if no new decisions were made.
   **Land worktree (t-8bd8).** Closing a cloud ticket here (**Continue here**, `tkt land`), write this row, the learnings-sweep
   row and any `HANDOFF.md` note in the main checkout (`sprint gate-snapshot pre` prints its path), never in the worktree:
   `sprint complete` and `tkt land --finish` refuse a close doc changed there, naming it.
   **Prune on write (t-79bf).** Before you add the row, run `sprint decisions related <the files and
   tickets this sprint changed>`: it lists the rows that name them, each with an 8-hex row id. Answer
   each one in `summary.md`: live (leave it), superseded (`sprint decisions archive <row-id> --by <this
   ticket>` moves the whole row, byte for byte, to `DECISIONS-archive.md`), or partly superseded
   (`sprint decisions mark <row-id> <YYYY-MM-DD> "<which fragment>"`). The move and the marker are
   commands, never a hand edit. The lookup matches the text of a row, so it is a floor: a decision that
   never names its file is not listed. Section entries (`## date`) are not rows and are left alone. Archive only an *entire* superseded entry and never split a multi-topic one; when this sprint retires just one fragment of a composite entry, `mark` it (its other topics stay live, and the marker tells `start.md`'s step 5 not to treat that fragment as a live constraint). The marker's exact shape is in `standards/ticket-layout.md`'s DECISIONS record contract.

7. **Conventions.** While context is fresh: did any convention-level learning emerge — pattern,
   naming norm, non-obvious file relationship, gotcha — worth a future agent knowing? Distinct
   from decisions: a decision is "we chose X"; a convention is "X always lives next to Y" or
   "never touch Z without also updating W."
   - Yes: propose the addition (one or two lines) and the target file (`AGENTS.md`,
     `CLAUDE.md`, or a subdirectory `CLAUDE.md` if one exists). Confirm with the user before
     writing.
   - No: skip silently.

8. **Summary.** Write `.tickets/<id>/summary.md` with the plan-vs-actual table and a
   one-paragraph summary. Also output both in chat.

   File format:
   ```markdown
   # Summary

   | Acceptance item | Status | Notes |
   |---|---|---|
   | <criterion verbatim> | delivered / waived / deferred / partial | reason if not delivered |

   <one paragraph: what shipped, test results, any waived/deferred items and why, follow-up recorded. For normal+ tier, name which model the reviewer/evaluator gates ran on (pulled from the Wrapup Gates table's `(model: <model> — <source>)` suffix) — e.g. "reviewer and evaluator ran on sonnet (claude-sonnet-5-5) (Admin Reviewer and Evaluator defaults).">
   ```

   **If the advisory reviewer's verdict was NO, this paragraph must say so explicitly** — name
   it alongside the model, not just the model. A binding evaluator `pass:` and an advisory
   reviewer `NO` can legitimately coexist (scope drift that doesn't contradict any acceptance
   criterion); surfacing the NO at dispatch time (step 2, above) is chat-transient, but
   `summary.md` is the durable artifact a later reader actually sees — a clean-looking summary
   must never let a passing eval imply every gate was clean.

   One row per acceptance criterion from `acceptance.md`. Deviations must appear in the table
   — do not bury them in prose. The file appears as a **Summary** tab on the ticket board
   alongside Acceptance and Plan. If a criterion contains a `|`, write it as `\|` — bare pipes
   break the board's table renderer.

   **Learnings candidate (automatic distill, manual promote — t-f6a6).** Now that `summary.md`
   exists, if its plan-vs-actual table has any non-`delivered` row (waived/deferred/partial) — or
   the evaluator recorded findings in step 3, or the advisory reviewer recorded findings in
   step 2 (`review-notes.md`; the evaluator can pass while the reviewer caught the lesson, t-13b3)
   — run `tkt learn <id>` yourself, right here in step 8,
   before step 9 Close. It distills those close artifacts into an **UNPROMOTED**
   `.tickets/<id>/learnings.md` candidate for a *non-builder* (fresh agent or human) to promote
   later into the durable store (canon: `critique/canon-learnings.md`, `standards/`, or — rarely,
   since it's always-loaded context on every session, so reserve it for something that must apply
   universally — `CLAUDE.md`/`AGENTS.md`; a consumer project: its own `PROMOTED.md`). It proposes, never promotes.
   A defect traced to a skill's own instructions can go to that skill's `evals/evals.json` as a regression case (one of `promote-learnings`' destinations); the next sprint that edits the skill then runs it (step 1, skill eval).

   **Route every finding (t-b360).** When the candidate has a `## Noticed and not checked` section (a `NOTICED:` or "not checked"
   line from the gate reports or summary.md), give each bullet a route before step 9: work gets `tkt create`, then `[t-xxxx]` in
   place of its `[ ]`; a lesson stays `[ ]`; anything else is `[dismissed: <why>]`. `sprint complete` then prints how many went
   where, and never refuses over it. `sprint start` prints one line offering `/promote-learnings` when 5 or more rows of the
   project's `LEARNINGS.md` are still UNPROMOTED.

   **Never silent.** State in the chat reply and in `summary.md`'s own paragraph that `tkt learn`
   ran and name the file it wrote (or, on a clean sprint, that it found nothing to distill —
   `tkt learn`'s own skip logic, unchanged, is what makes running it unattended safe). In a
   consumer project that tracks `.tickets/`, this is an untracked write the user did not
   individually ask for — surfacing it at close is not optional.

   Distinct from step 7's **Conventions** check above: that's live, same-session, builder-authored
   capture of a structural pattern noticed while context is fresh (no non-builder gate needed,
   since it's mechanical, not an evaluative judgment call). This step is for judgment calls —
   deviations and evaluator/reviewer findings — that specifically need someone with no stake in the sprint
   to decide are worth keeping. Running the *distillation* automatically does not collapse that
   distinction: `tkt learn` only compresses what already happened into a candidate file, the same
   mechanical, non-evaluative act whether triggered by a human or by this step. The judgment call —
   is a candidate durable, does it generalize — still belongs solely to the later non-builder
   reader (`promote-learnings`), never to this sprint's own agent.

   If `tkt learn <id>` confirms/writes `.tickets/<id>/learnings.md`, follow it immediately by
   running the `learnings-sweep` skill in single-ticket mode for that ticket id (the Skill tool in
   Claude Code; in other harnesses read `skills/learnings-sweep/SKILL.md` and do its single-ticket
   steps). It is a skill, not a shell command — typing it in a shell fails with "command not
   found". It upserts that one row into root `LEARNINGS.md` so the pending queue stays current
   without a repo-wide scan. This is pure aggregation, not promotion — it never changes a row's `Status` away from
   `UNPROMOTED`, so it does not violate the non-self-promote rule above. This `learnings-sweep`
   call was already yours to make before this ticket — the pre-existing text already had you
   follow the user's own `tkt learn` run with it; that mechanics is unchanged. What moved is only
   who triggers `tkt learn` itself: an agent action now, not a wait for the user. The actual
   promotion into the durable store is the one step that stays manual and fresh-context, exactly
   as before — `promote-learnings` runs with no memory of this sprint, per its own SKILL.md.

   **A cloud session cannot watch its own Actions run (t-7ef7).** A ticket that adds or changes a CI workflow is landed and graded where its run is visible (locally or on GitHub), not in the cloud session (t-7ef7; class: ci-graded-blind; id: P-136).

   **A cloud session does not run the sweep (t-8a0d).** When the issue that started the session (`tkt send-issue`'s body, close step 8) says to
   leave root `LEARNINGS.md` alone, the session still runs `tkt learn <id>`, so `.tickets/<id>/learnings.md` exists, but it does not run the `learnings-sweep`
   skill and commits no change to root `LEARNINGS.md`: that commit conflicts with every release that lands on main first.
   `tkt import-results` on the user's machine adds the row from the candidate instead. The signal is the issue's text, not a ticket field: the
   cloud's own `ticket.md` has no `runs: github` until a PR exists.

9. **Close.** Run `sprint complete` — never write `ticket.md` status directly. After the cost line it may print `close: <why it was slow>` (over the tier's target, re-stamps, gate rejections; t-bc1e): carry a recurring cause into the summary or a ticket. If it refuses
   because a required file is missing or checklist items remain unchecked, report the blockers
   and stop. After closing it runs `tkt compact` (`t-2fb6`), which shrinks `evidence/` of tickets
   closed more than 14 days ago and prints one total line; a compact warning never undoes the close. Its deletions and new `evidence.tgz` archives are committed on their own as `chore: tkt compact` (`t-e07c`, path-scoped: only the paths compaction changed that were clean before it, in the project whose tickets it compacted; the close's own dirty files stay uncommitted and unnamed; an untracked or ignored `.tickets/` gets no commit).

10. **Commit & Push.** Always run this at the end, once close succeeds — even if no code
    changed (docs and config still need committing). This step owns Commit & Push — wrapup's
    own pipeline (step 1) never commits, because `summary.md` (step 8) and this sprint's
    `DECISIONS.md`/convention updates (steps 6-7) are produced after the wrapup pipeline
    finishes; committing any earlier would miss them. (`HANDOFF.md` is refreshed inside
    wrapup's own refresh-docs step, so it is already current by the time this step commits.)
    - List all modified and untracked files (`git status`). Stage only the files relevant to
      this session's work — never `git add -A`. `DECISIONS.md`, `HANDOFF.md` and `LEARNINGS.md` are this session's
      work whenever the project does not gitignore them, even when this sprint created them (checklist step 10 owns the
      rule; t-ba62: left untracked in a worktree they exist nowhere else and `tkt worktree-reset` refuses).
    - Draft a commit message: imperative mood, type prefix, 50-char target / 72-char hard
      limit, no trailing period (plus `standards/efficiency.md`'s Git conventions if the
      project registered efficiency). Every sprint-backed commit includes `Closes: t-xxxx` in
      the body — this step always has the ticket ID in hand. Add more body for breaking
      changes or non-obvious reasoning.
    - Show the staged files and commit message. Ask: **"Commit and push? (y to proceed)"**
    - On yes: commit, then check before pushing that the repository has a remote and the branch can be pushed to one
      (`git remote` is not empty; the branch has an upstream or `origin` accepts it). With no remote, say plainly
      "No remote is configured: committed locally, nothing pushed", and give the fix: `git remote add origin <url>`, then
      `git push -u origin <branch>`. A remote but no upstream needs that same `git push -u origin <branch>` (a plain `git push` fails); a detached
      HEAD has no branch to push, so report "not pushed: detached HEAD" and name the commit. Report "pushed <ref>" only after a push that succeeded (the ref from the push's own
      output or `git rev-parse --abbrev-ref @{u}`); a skipped, refused or failed push is "not pushed" plus the reason, and
      "pushed" never describes a commit that stayed local. In canon, `public` is pushed only
      with `tkt push-main`, never `git push public` (it and the pre-push hook refuse unreleased binaries, t-4ea4).
    - If criticals from the review pipeline are unresolved: warn before asking — do not block,
      but make the risk explicit.
    - **Releases (t-30fc).** A push is not a release. When this sprint bumped `VERSION` (and added its dated `CHANGELOG.md`
      section), run `scripts/release.sh --dry-run` after the push to `public`, show the user its output, and run
      `scripts/release.sh` only on their explicit yes: it pushes a tag to the public repo. Then publish its two canon-site lines and the badge (`docs/releasing.md` step 5, on the user's yes) and run the `scripts/check-release-live.sh` command it printed last; the release is done when that passes (t-ea3a). Nothing mechanical refuses a push
      while the ticket is open (that would need a hook, `t-f01d`); step 9 already precedes this step. `docs/releasing.md`.
    - **Sprint docs name no future version (t-607a, t-e1a2).** Sprint work writes its changelog entry under `CHANGELOG.md`'s `[Unreleased]` and never writes the next version in docs ("Since 0.45.0"); the release commit adds the number and date. In canon (it has `scripts/changelog-release.sh`) the entry goes in its own file, `changelog.d/<id>.md` (the same `- Fixed: … (t-xxxx)` lines), and the sprint never edits `CHANGELOG.md`: two tickets then never conflict there (t-5ed4). Write the fragment with the code, before the evaluator: `changelog.d/` is not a late doc, so a fragment committed after the grade makes the report stale and moves to the release commit (t-ab7e; class: late-changelog-fragment; id: P-123).
    - **Worktree (t-8f48, t-2906).** A sprint run in a linked worktree commits on its branch and opens no PR: the user
      merges it into the main checkout's branch with the card's **Check & merge** (`tkt merge <id>`: the evaluator's
      graded head, a conflict check, the tests on main + branch, then one merge commit), the same dialog as a PR's. After
      that merge and a push of main, `tkt worktree-reset` (in that worktree) resets the branch to origin's default branch,
      not a bare `git reset --hard origin/main`. It fetches first and refuses on uncommitted, untracked or unpushed work.
