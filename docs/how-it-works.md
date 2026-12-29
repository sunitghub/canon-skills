# How canon Works

canon is a local-first agent workflow harness. No SaaS, no cloud state — everything lives in your repo.

## The CLI/Agent Split

canon separates what a CLI can do deterministically from what an agent must judge:

| Layer | Owner | Does |
|---|---|---|
| State | CLI (`sprint`, `tkt`) | Creates tickets, tracks active sprint, enforces close gates |
| Judgment | Agent | Plans work, interprets acceptance criteria, decides what passes |
| Visibility | Board (`sprint-check`) | Reads `.tickets/` and `git log`, surfaces everything locally |

Gates enforce structure; agents enforce meaning. Neither can substitute for the other.

## Live References, Not Copies

Skills are symlinked from `~/.canon/current/skills/` into each project's `.claude/skills/` (Claude Code) and `.agents/skills/` (Codex/Pi). Update the canon repo once — every project picks it up on the next session. No copies, no drift.

Standards (`standards/efficiency.md`, etc.) are injected via `@`-imports in `AGENTS.md`, and also listed as a row in its `AI-SKILLS` table so a table-only reader still sees them. Same live-reference model.

## Tiered Planning

Simple work stays light. canon chooses the lightest tier that still protects the work:

| Tier | When | What runs |
|---|---|---|
| **Trivial** | Single line, question, mechanical change (never a new file, test/build wiring, hook/pipeline edit, or coordinated multi-file intent) | Work directly |
| **Bugfix** | Single logic file plus its covering test, none of the not-trivial triggers — a *complete-time downgrade* decided from the actual diff | Eval-only: keeps the binding evaluator + a lighter wrapup; skips the advisory reviewer |
| **Normal** | Focused, reversible change | ticket + acceptance + plan + brief research → build → wrapup + evaluator (spec check and reviewer on high-risk, or when the project switches them on) |
| **High-risk** | Security, irreversible ops, broad blast radius | Full pipeline: orient (parallel) + grill + impact analysis + required mitigation tests |

## Generator-Evaluator Separation

The agent that wrote the code is the worst possible reviewer of that code. canon enforces separation structurally:

1. `sprint complete` spawns a **fresh subagent** — Read and Bash only, no implementation history — to grade each acceptance criterion against the actual code.
2. The evaluator writes a machine-generated `evaluator-run-id` before grading; the orchestrating agent logs a matching entry to `.claude/subagent-runs.jsonl` via `subagent-log.sh` right after the subagent completes, and the close gate correlates the report to that run by the entry whose `agent_id` is exactly that run-id, at any time distance, or else by a ±60-minute timestamp window. The run-id is a correlation handle, not a security token. Under Claude Code the gate also requires the harness's own transcript of that subagent (which an agent cannot write) to contain the run-id, the ticket id and every verdict line, so a hand-written report is refused (t-0231); it fails open, with a note, where it cannot check (Copilot CLI, pi, Codex).
3. The CLI blocks close if the field is absent, the verdict isn't `pass` (any `partial` or `not-run` criterion forces the verdict to `fail` — there's no separate non-blocking `partial`/`not-run` verdict), any acceptance or test-plan box is unchecked, `summary.md` is missing, the `## Wrapup Gates` record is absent, a referenced visual mockup was never embedded or its file never copied into the ticket's `visuals/`, or `plan.md`'s Approach or Sign-off is empty or unapproved.

Same-context review reintroduces self-evaluation bias. The protocol fails closed when fresh-context evaluation is unavailable.

## Evals vs Tests

These get conflated because both are "checks," but they sit at different layers and mean different things when they pass. The evaluator does **not** "run the tests" — tests run; the evaluator *judges*.

| | **Tests** | **Evals** |
|---|---|---|
| **Subject** | Code behaviour — given input X, does the function return Y? | Non-deterministic / agentic output — is a skill's output, or the completed work, actually correct? |
| **Runner** | Deterministic test runner (pytest, etc.), no judgment | A **fresh-context agent** with no implementation history, precisely so it can't rubber-stamp its own work |
| **What "pass" proves** | An assertion held | An independent grader re-derived the claim and agreed, with `file:line` evidence |
| **Catches** | Broken logic, regressions | What a test structurally can't: a test that can *never fail*, defensive branches nobody ran, "evidence" that quietly went stale, plausible-but-wrong output |

"Eval" covers two related things in canon:

1. **Skill evals** (`skill-eval`, cases in `skills/<name>/evals/evals.json`) — verify a *skill* produces correct output for a known set of prompts. Because the thing under test is an agent behaviour, not a pure function, they run via an **executor + grader subagent pair in fresh context** (≥3 cases: a control plus boundary / over-caution / compliance types).
2. **The evaluator gate** at `sprint complete` (`skills/sprint/reference/eval.md`) — a fresh-context adversarial agent that grades each acceptance criterion against the delivered code and writes `eval-report.md`. This is a *review gate*, not a test suite.

Both are distinct from **tests**, which are the deterministic checks that ship with the code and are exercised by a runner. The evaluator may *inspect* the tests as evidence (e.g. confirming a test can actually fail) — but grading criteria is not the same as executing a test suite.

Rule of thumb: **tests keep the code honest; evals keep the agent honest.**

## Session Continuity

`HANDOFF.md`, the active ticket, and recent closed tickets are read explicitly by `sprint start`'s context step — canon installs zero Claude Code hooks. `HANDOFF.md`'s **Recent activity** block (between `<!-- canon:recent:BEGIN -->` and its END marker, above the narrative) is written by canon from the activity log at `sprint approve`, `sprint complete` and the merge (`tkt merge-pr`, `tkt land --finish`): the last ten stage events (plan approved, gate verdicts, closed, sent, imported, merged), newest first. Only the project's main checkout gets it, also when the command runs in a worktree, so no branch carries it and merges never conflict on it; `tkt merge-pr` sets a block-only difference aside and writes it again after main moves. `sprint recent` prints the same list in any checkout; if a `git pull` or merge you run by hand refuses because of the block, `sprint recent --strip-handoff` takes it out. The narrative sections stay the agent's (the wrapup step). A context reset or fresh session never loses the thread — the plan, decisions, and acceptance bar are in `.tickets/<id>/`, not the chat history.

## The Close Path

```
sprint complete
  └── Wrapup: simplify → code-review → security → doc-audit
  └── Reviewer (fresh subagent, normal+ tier — runs on the Admin > Model Tiers Reviewer default, or any model the user names via plan.md's Gate model: field)
  └── Evaluator (fresh subagent, non-trivial tiers — bugfix/normal/high-risk) — adversarial, blocks on fail (same model rule)
  └── Acceptance check — CLI blocks on unchecked items
  └── summary.md — plan-vs-actual table, one row per criterion
  └── tkt close
```

The one documented way past a `fail` evaluator verdict is a human-only escape hatch: a person hand-edits `eval_override: true` in the ticket's `ticket.md` frontmatter and records a dated waiver in `acceptance.md`. No `tkt` command sets it and no agent may write it — agents must refuse even if asked — so a close override always has a human in the loop (see `standards/ticket-layout.md`; the CI equivalent is in `docs/headless-ci.md`).

The one documented ticket option that *reduces* the close gates by user choice (rather than by structural risk) is **Manual** (`manual: true`): you test by hand, the gates re-test nothing, and the evaluator audits your record. It never drops below the binding evaluator. Headless/CI ignores it. It is the one flag-driven exception to canon's "only structural risk reduces gates" invariant — see `AGENTS.md`'s north-star exception.

Gates don't make agents smarter. They make certain failures impossible — and turn the ones that remain into data.

## Known Upstream Issue: Opus 5 Delegation Gate

Claude Code 2.1.219+ injects a default-on system-prompt section, gated by the `opus_5_prompt_bundle` model capability (Opus 5 only, no Sonnet/Fable/Haiku), reading *"Do not call the AgentTool unless the user requested it"* / *"Do not use workflows or deep-research unless the user requested it"* — no `settings.json` key or CLI flag disables it ([anthropics/claude-code#80988](https://github.com/anthropics/claude-code/issues/80988)).

canon's skills lean on **standing** delegation triggers written into `SKILL.md`/`CLAUDE.md` rather than a literal per-turn ask (`sprint`, `wrapup`, `mutation-test`, `repo-workflow-audit`, `skill-eval`, and the `Explore`-agent guidance all fork subagents this way). Named/specific triggers still register as "requested"; fuzzy standing triggers — the shape most of the above use — can be silently suppressed on Opus 5, with no error surfaced. A run with delegation quietly disabled looks identical to a normal one.

Check exposure: `claude --version` (only Opus 5 sessions are affected) and, if run on Opus, watch whether a task that should clearly hand off to a subagent actually dispatches one.

canon installs zero Claude Code hooks by design (see Session Continuity above); the standing fix for this — a `UserPromptSubmit` hook that injects a delegation "request" every turn, satisfying the tool's own escape clause — is an opt-in per-user mitigation via the `update-config` skill, not something canon wires in automatically. Tracked in `t-643c`.

## The Two Commands

**`sprint start "<what>"`** — Make your agent plan before it codes.

Creates a ticket, defines acceptance criteria, and writes the plan before touching source. Normal changes stay light; a `bugfix` tier (a single logic file plus its covering test) runs eval-only — it keeps the binding evaluator but skips the advisory reviewer and heavier wrapup; high-risk changes add parallel subsystem mapping (one agent per independent subsystem, run concurrently), gray-area resolution, five-dimension impact analysis, any required human checkpoint, and adversarial review. The plan lives in `.tickets/<id>/` and survives context resets.

**`sprint complete`** — Block close until every box is checked.

Runs the close path: simplify → code-review → security → repo/doc audit → **reviewer** (fresh subagent, advisory; high-risk, or normal when switched on) → **evaluator** (fresh subagent, binding) → acceptance check → close. The evaluator — Read and Bash tools only, no implementation history — grades each acceptance criterion against the actual code. It writes a machine-generated `evaluator-run-id` before grading; the CLI blocks close if the field is absent or the verdict isn't `pass`. Any `partial` or `not-run` criterion forces the verdict to `fail` — there's no separate non-blocking `partial`/`not-run` verdict — and either blocks close the same way.

When the sprint closes, the agent writes `summary.md` — a plan-vs-actual table, one row per acceptance criterion, showing whether each was delivered, waived, deferred, or partial. Deviations must appear in the table; the agent can't bury them in prose. The **Summary** tab on the ticket board makes this permanent and queryable: find out whether the spec was fully met without scrolling through chat history.

Each sprint produces up to eight docs:

| Doc | Written | Contains |
|---|---|---|
| `acceptance.md` | sprint start | Done criteria · test plan · QA sign-off |
| `plan.md` | sprint start | Approach · decisions made along the way |
| `research.md` | sprint start | Objective truth: relevant files, system model, constraints, unknowns — brief for normal tier, full orient protocol for high-risk/brownfield |
| `review-notes.md` | sprint complete (high-risk, or normal when the reviewer is switched on) | Advisory reviewer findings — code quality, scope, standards — with a YES/NO verdict |
| `eval-report.md` | sprint complete (normal+, incl. bugfix) | Adversarial criterion grades · pass/fail with file:line evidence |
| `mutation-report.md` | sprint complete, before the evaluator, when logic files changed | Non-binding: surviving mutants and their triage (the final sweep is stamped in `evidence/`) — never close-gated |
| `learnings.md` | sprint complete (optional, via `tkt learn`) | UNPROMOTED lessons candidate — the sprint's deviations + evaluator and reviewer findings + `NOTICED:` and "not checked" lines, for a non-builder to promote |
| `summary.md` | sprint complete | Plan-vs-actual table · close prose |

Root `LEARNINGS.md` keeps a capped, always-current index of every open `learnings.md` candidate —
the `learnings-sweep` skill upserts one row per ticket close (the sprint agent runs it right after
`tkt learn`, per the close protocol), and its `--full` mode backfills/reconciles by hand; it is a
skill, not a shell command. It's read alongside `HANDOFF.md` at
every `sprint start`, and never promotes anything itself — see `skills/learnings-sweep/SKILL.md`.

All are plain markdown in `.tickets/<id>/` and are read into the agent's context by `sprint start` — so a context reset or a fresh session never loses the thread. Projects can track that workflow state in git or keep it local; canon itself keeps its working tickets ignored.

**Gated, not vibes.** The CLI owns state; the agent and evaluator judge whether the work behind the gates is true. The board surfaces the same checks early — cards flag `incomplete` in red well before close-time.

**[What each wrapup gate checks — and doesn't →](wrapup-gates.md)** — the checks/skips reference for every close-path gate, and the install-time/runtime security it deliberately leaves out of scope.

Layering is intentional: `sprint complete` is CLI-enforced; planning, audits,
test judgment, and clean-context evaluation are agent-required; `sprint-check`
is board-surfaced visibility while the work is still in progress.

### Two ways to grade headless — `sprint-headless` vs `sprint-headless-eval`

Both grade a diff that **already exists** and both **run only against a base ref** — you never let
them write code. The difference is ceremony: the full pipeline runs three gates against an
approved ticket; the eval-only command runs one gate against anything with checklist criteria.

| | `sprint-headless` | `sprint-headless-eval` |
|---|---|---|
| Gates | reviewer + evaluator + security-review (`bugfix` tier: evaluator + security-review) | evaluator only |
| Input | ticket id + committed, approved `plan.md`/`acceptance.md` | a ticket id (grades its `acceptance.md`) **or** any markdown file with `- [ ]` criteria |
| Requires | `tkt ci <id> on`, `- [x] Plan approved`, ticket committed | just the ticket/spec + a git repo |
| Writes | `review-notes.md` + `eval-report.md` in `.tickets/<id>/` | `eval-report.md` in the ticket folder, or next to the spec file |
| Cost | ~100k+ tokens (three subagents) | ~30–40k tokens (one subagent) |
| Verdict | `HEADLESS_VERDICT: PASS`/`FAIL` → exit 0/1; any gate fail → FAIL | same; any `partial` or `not-run` forces `fail:` |

**Neither headless command runs your code.** Both dispatch through `claude -p --permission-mode
dontAsk` with Bash whitelisted to `git diff/log/show/status` plus read-only tools — so they grade
by *reading the diff and citing `file:line`*, never by executing a test suite or rendering a
browser. That means an acceptance item phrased as "run `npm test …`" or "render and assert the
DOM" can't be *executed* here; it will be graded statically (or land `not-run → fail`). Execution
lives at the **interactive `sprint complete`** close, whose evaluator gets full Bash and *does*
run your tests / a headless browser and grades by exit code. Rule of thumb: write headless
criteria to be verifiable by reading the diff; reserve run-it-and-watch-it-fail checks for the
interactive close.

**Cache an unchanged diff (opt-in).** Re-grading a diff you haven't touched costs tokens for a
verdict you already have. Pass `--cache` (or set `CANON_GATE_CACHE=1`) and either headless command
reuses the prior verdict — keyed on the exact diff content — without re-dispatching `claude -p`,
announcing loudly that it did. Off by default (canon never *silently* reduces gate assurance);
`--no-cache` always wins. Both PASS and FAIL are cached; edit the code to force a fresh grade. See
**[Headless CI grading → Verdict Caching](headless-ci.md)**.

> **No remote?** The base ref defaults to origin's default branch (`sprint base-ref`: origin/HEAD, else
> `origin/main` or `origin/master`), then the local default branch. If none resolves (e.g. there's no
> remote and no `main` or `master`), it silently falls back to diffing against the repo's
> **root commit** — which makes the whole tree look "changed." Tag a real baseline
> (`git tag seed <commit>`) and pass `--base-ref seed` so the diff means "what this sprint
> changed." Verified end-to-end on Windows-on-ARM (Git Bash `MINGW64_NT…ARM64`), where the
> fetched x64 helper exe ran under emulation and no `ANTHROPIC_API_KEY` is
> needed if `claude` is already logged in.

**[Headless CI grading →](headless-ci.md)** — full prerequisites, the spec-file format, model/cost control, waivers, and consumer-project CI wiring.

### Which model runs the close gates

The close gates stay mandatory regardless of model — this only decides *which* model runs the
reviewer and the binding evaluator. First match wins:

| # | Condition | Set by | Model used | Scope |
|---|---|---|---|---|
| 1 | `Gate model:` is a model id (`haiku`/`sonnet`/`opus`) | User only — live instruction or manual edit in `plan.md` | that model | Both gates; overrides everything below, any risk tier |
| 2 | `Gate model: session` | User only | current session model | Forces full session-model review; skips the rows below |
| 3 | Admin Reviewer and Evaluator defaults (`defaults.reviewer.<agent>` and `defaults.evaluator.<agent>`, `<agent>` = `claude` or `copilot`, in `$CANON_HOME/cockpit/model-tiers.json`, else the seed `tools/sprint-check-app/model-tiers.json`; a file saved before t-8f6d has one `defaults.eval.anthropic` for both) | Admin > Model Tiers, applied to **every** interactive close regardless of diff risk; each gate its own; the evaluator is never a Haiku model | Claude Code: the registry model's alias (e.g. `sonnet`); Copilot CLI: Copilot's own model id, as is (t-aba6) | Read directly from disk; interactive `sprint complete` only — headless is unchanged |
| 4 | Fallback — registry missing/unreadable, or the default has no matching alias | Automatic | the gate definition's floor, `claude-sonnet-5` (`agents/canon-*.md`); the session model only if the gate fell back to `Plan` | Never silently inherits an expensive session model |

**Agent template (t-1583).** Every `agents/*.md` (the Codex `agents/codex/*.toml` mirrors have their own parity test) declares the same frontmatter fields: `purpose`, `model`, `effort`, `tools`, `writes` (the files it may write), `shell` (`none`, `read-only` or `pinned-env`) and `graded-by` (the reference doc or acceptance source). The fields are declared, not enforced: `shell` and `writes` document what the prompt allows, and the `tools` list is what limits the agent. Prompt text stays in the body. A new agent adds all of them; `tests/agent-template.sh` fails on a missing field or an unknown `shell`.

The gates run as canon's own agent definitions, `canon-reviewer` and `canon-evaluator` in `agents/`. `skills.sh add sprint`
and `refresh` link or copy them into `.claude/agents/`. The definitions fix what a dispatch can't: **effort `high`** and
a read-only tool set (Read, Grep, Glob, plus a shell: `Bash` for Claude Code, `execute` for Copilot CLI). The table above still picks the model, and a dispatched `model` overrides
the definition's `claude-sonnet-5` floor. A project that hasn't been refreshed falls back to the built-in `Plan` type,
recorded as `(fallback: Plan)` on the gate's row. On Windows, write agent/skill files from a shell or a code editor:
Notepad's Markdown mode saves the frontmatter's `---` as `\---`, which silently drops it. Also open the project by its
path's real case (`ToDo`, not `todo`), because Claude Code keys workspace trust by the exact path string. `add`/`refresh` also
offer deny rules for system-wide installers (`brew`/`apt`/`choco`/`winget install`) in `.claude/settings.json`, after asking;
the board's register flow applies them without a prompt, like the subagent-log permission. Gates read canon's docs (a link outside the project) with Read, `grep -n` or `awk`, which never ask for permission. If an unattended run still stops on a permission prompt for a regex `sed` there, list canon's `skills` folder in `.claude/settings.local.json` `permissions.additionalDirectories` yourself; it also lets agents in that project edit canon's skills, so `add` no longer offers it, and `remove` offers to take out an entry an earlier version added. Codex mirrors ship in
`agents/codex/*.toml` (unverified live); copy them into `.codex/agents/` yourself.

The gates run on whatever you set in Admin > Model Tiers (row 3), unless a ticket's own `Gate model:`
(rows 1–2) says otherwise — a human's setting, never the agent's own judgment of
its own work. Note this applies to code changes too, not just docs-only diffs: pick a weak model there
and every close uses it unless overridden. The chosen model and its source are recorded on the `eval`
row as `(model: <id> — <source>)` for audit. (Applying the Admin default is confirmed only under Claude Code.) Full logic:
[`skills/sprint/reference/complete.md`](../skills/sprint/reference/complete.md) → "Model tier for gates."

**Spec check (t-9b13).** On a high-risk sprint (or a normal one the project switches on), before you approve a plan, a fresh read-only agent (`canon-spec-checker`, following
`skills/sprint/reference/spec-check.md`) grades `acceptance.md` and `plan.md`: is each criterion testable and covered by a Test Plan
line, does any clause rest on something nothing enforces, does each decision in the ticket show up in a criterion, can the plan deliver
them, does each criterion have a limit (a closed list, not "no claim it does not make"). It writes `spec-review.md` (READY or GAPS) and its findings go in the brief; it never blocks, and you decide at approval. It is the
`spec-check` node of the pipeline (a project can switch it off) and runs on Admin's Spec check pick (a ticket's `Gate model:`
first). It runs before approval, so it is left out of the pipeline `sprint approve` pins.

**Presets (t-f5fa).** Admin > Model tiers opens with a Preset dropdown: Balanced, Economy, Max quality and Checker ≠ builder, then any
you saved. A preset names a level per step (top, mid, cheap), filled with the newest model of its family (Opus, Sonnet, Haiku) for each
agent Admin lists; a confirm box shows every change and every adjustment (a missing family, the evaluators never on Haiku) before anything
is saved. "Save current as preset" keeps your exact picks.

**The Model tier also names the checks (t-84b1).** Economy is the default for a new project and a new install: Sonnet plans, builds and closes (Haiku for light work), the light check is on, code-simplifier is off, and the spec check and reviewer run on high-risk sprints only. Balanced is today's defaults, every optional check switchable. Max quality locks every check on (the spec check and reviewer on every sprint). Checker ≠ builder locks the spec check and reviewer on and leaves the rest switchable. A project you have not changed on Factory > Pipeline (no `canon-config/pipeline.yaml`, or a file of `extends:` alone, the old `canon-default` included) runs the checks of your Admin Model tier (Economy when none is known); the first switch you make writes `extends: <your tier>` plus that switch, and from then on the file names the tier, so the same checks run on every machine and in CI. A file with a switch keeps its own tier when your Model tier changes: Factory > Pipeline says which one decides the checks and offers "Use <your tier> for this project" (it keeps the switches that tier allows). To pin a tier for everyone, switch at least one check; `extends:` alone follows each person. A high-risk sprint keeps the spec check and reviewer, and every tier keeps the binding evaluator. Factory > Pipeline shows which tier each row follows.

**Second evaluator (t-864c, opt-in).** Admin > Model tiers has a Second eval step, Off until you pick a model (never the Evaluator's). With
a pick, a high-risk close (or any ticket whose Sign-off says `| Second eval: on`; `off` skips it) runs `canon-evaluator` once more on that
model after the binding one passes, writing `eval-report-2.md`; `sprint eval-compare <id>` lists each criterion the two graded differently.
You decide each difference; it never fails a close, and the binding gate still reads only `eval-report.md`.

**Plan, Build and Close (t-3425, t-3e06).** A Cockpit session runs on Admin's Plan pick until the plan is approved, then on its Build
pick: when the turn that ran `sprint approve` ends, the Cockpit types `/model <build>` and a line that continues the build. When the close
begins (the first `sprint pre-gate-check` records `close.started`), the turn ends and the session moves to the Close pick the same way, so
the close's judgment work (wrapup, security-review, relays, records) never runs on a cheap build model; the gates keep their own models.
A ticket's own `| Plan model:`, `| Build model:` or `| Close model:` on the Sign-off line wins over Admin; `Gate model:` sets only the
gates. Admin notes a Reviewer or Evaluator picked the same as Build (the check would run on the builder's model) and never blocks it.
While a switch is pending the Sprint progress card ends its setup line with a small pulsing tag, `→ <Model>` (its tooltip says "Switching to
<Model> for Build…" or "for the close…"), until the switch starts or fails; a failed switch, or a pending one that needs you, is a red status line. Claude Code saves a typed `/model` as your default for new sessions, so the Cockpit puts your previous `model` back
in `settings.json` right after (a `model.default` event; it touches nothing when the file is not one plain JSON object, or when the
saved value is no longer the one it typed, such as your own `/model` in another session). A sprint that has already completed when the
session comes to rest gets no switch (`build.switch` `skipped`).
Outside the Cockpit, `sprint approve` and `sprint pre-gate-check` print the `/model` line to type. Pi has no `/model`, so a Pi session
keeps its model.

## What It Actually Caught

Claims about process are cheap. Here is what the gates found across two sprints on a real project —
an agentic app whose code *and tests* were largely AI-written.

**They never found a wrong number.** Every figure reproduced exactly when the evaluator recomputed it
independently. What they found instead were things a test suite structurally cannot reach.

**A test that could not fail.** The suite checked that a button was disabled when a flag was set:

```python
assert button.disabled == live_only     # both sides read the same list
```

Change the code and the expected answer changes with it — the check agrees with itself, always. It
passed every run until someone broke the code on purpose. The fix is to state the expectation
independently:

```python
offline_safe = {"question A", "question B"}          # written by hand, not derived
assert button.disabled == (q not in offline_safe)
```

**How you find those: break the code on purpose.** If no test complains, the test was decoration.

```
$ # deliberately flip a flag the suite claims to guard
$ run the suite
  all checks passed              ← the bug: it cannot fail

$ # after stating the expectation independently
  FAILED — disabled=False contradicts the offline-safe list      ✓
```

**Safety code nobody had ever run.** Three defects sat in branches written specifically to be
defensive — including a guard that fell back to a call raising the same error it existed to avoid.
All three passed the suite. The reviewer found them by *executing the failure case*, not by reading
the branch, which looked correct.

**Evidence that had quietly gone stale.** Screenshots proving a feature still worked were timestamped
13 minutes *before* the commit that replaced it. Nothing in a test suite checks whether your evidence
still describes your code. The evaluator compared file times against commit times and said so.

**And it doesn't take the fix on trust either.** On the next pass it re-checked every finding it had
raised, and one row is still `partial`.

**The part that makes it trustworthy is that it also declines to over-reach.** Here it found one of my
totals was corroborated for only 11 of its 17 members, and that a label I had cited as evidence was
*"an unfalsifiable handle"*. It considered grading the item `partial`, decided that would mean
penalising outside the stated criteria — and recorded the gap anyway:

> *"Recorded here so the total is not mistaken for verified evidence."*

That sentence is the whole design in one line. A gate that only ever fails things is noise; a gate
that only ever passes things is theatre. This one refused to certify a number **and** refused to fail
the work over a criterion nobody had set.

> The transferable lesson: **"the tests pass" is a claim, and it needs its own evidence.**
