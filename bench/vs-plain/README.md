# canon vs plain Claude Code (t-e85f)

What canon's sprint adds, in money and minutes, over a plain `claude -p` session doing the same work, scored by tests neither one sees.

## The work

Three requests that build on each other: `step-1.md` (a Node to-do CLI), `step-2.md` (due dates and filters, on the arm's own step 1 code), `step-3.md` (a bug report). Step 3 starts both arms from `baseline-3/`, a reference app with the bug planted, so the fix is compared on equal code.

## The arms

- **plain:** an empty git repo; no canon folder on PATH.
- **canon:** the sprint skill from a scratch clone of this repo at HEAD (`CANON_HOME`), every model tier pinned to Sonnet 5.5, told to run `sprint start` through `sprint complete` and every check canon asks for (until t-e590 it was told to run the spec check, which a normal Economy sprint does not), with the plan approval and close confirmation given in the prompt.
- **canon-quick** (t-e6b7): the canon arm told to start with `sprint start --quick` (the cheap path: criteria taken from the request, one yes/no), with that yes and the close confirmation given in the prompt. It needs the light check on, which a new bench project has.
- **canon-lean** (t-8882): the canon arm with the tools in `lean-tools.txt` (beside this file) denied in the session settings (`permissions.deny`); everything else is the same, so the gap is those tools' schemas.

Two options turn one canon commit into the before/after arms of t-e9df (per-door gates):
- `--pipeline <file>` (canon arms) replaces the `canon-config/pipeline.yaml` that `skills.sh add` seeds in a new project (since t-7a51 it turns the light check on) before the project's start commit. The arm files beside this README:

  | file | close |
  |---|---|
  | (none) | the seeded light check: two-way changes close light |
  | `pipeline-light-off.yaml` | every change closes full: the close before per-door gates |
  | `pipeline-lean-close.yaml` | Lean close (no reviewer), light check on |
  | `pipeline-lean-close-light-off.yaml` | Lean close, light check off |
- `--label <name>` names the row's arm (it starts with the arm's own name: `canon+light`, `plain@head`).

Each row's `close` column says which close ran (`light` when the closed ticket has `light: true`, else `full`; `n/a` for plain or no closed ticket), so a row is read by what ran, not by its label. A results file whose header is not run.sh's current one (an older run.sh's `results.tsv`) is refused: pass a new `--results` file.

Economy is what the canon arms run: a new project is seeded `extends: economy`, and since t-84b1 that preset plans, builds, closes and checks on Sonnet, the model every session here is pinned to. So `canon` and `canon-quick` are the same tier and differ only in how the sprint starts. One difference from a real Economy project: its light work runs on Haiku, here on Sonnet.

Not measurable here: a preset that changes model between planning and building (Balanced, Checker ≠ builder). Under `claude -p` the session model is fixed, and the Build tier only prints a `/model` line.

Both arms run `claude -p --model claude-sonnet-5-5 --setting-sources project,local`, so your own `~/.claude/CLAUDE.md` and settings stay out of both. Each session is capped at `BENCH_MAX_USD` (default 5).

## Running it

```bash
bench/vs-plain/run.sh plain 1 --steps 1     # one session: a dry run of step 1
bench/vs-plain/run.sh canon 1 --steps 1
bench/vs-plain/run.sh plain 2               # all three steps
bench/vs-plain/run.sh canon-quick 1 --model claude-sonnet-5-6            # sessions and every canon tier on that Sonnet
bench/vs-plain/run.sh canon-quick 1 --steps 1 --no-git --model claude-sonnet-5-6   # a project folder without git
bench/vs-plain/report.sh                    # the Markdown table from results/results.tsv
```

`--model` takes a `claude-sonnet-...` id the model registry holds. It gives that model the `sonnet` alias, because canon dispatches its gates by alias, and a canon row is `contaminated` when a gate's transcript shows another model, `incomplete` when no gate transcript can be read. `--no-git` (canon arms) starts the session in a folder without git; the row's arm ends `-nogit`.

`run.sh` appends one row per step to `results/results.tsv` (gitignored) and prints where its scratch folder is. It spends real money: a full run is 3 steps × 3 runs × 2 arms = 18 sessions.

## What a row means

- `passed` / `total`: the hidden tests (`hidden/`) for steps 1..N, run from outside the project after the session. `total` comes from the reference app, so an app that does not load scores 0 of the real count.
- `status`:
  - `ok`;
  - `failed`: the session errored, exited non-zero or gave unreadable output (no cost is recorded);
  - `incomplete`: canon only, no sprint was closed;
  - `contaminated`: the session's transcript reads `vs-plain/hidden`, your canon project list or Cockpit files changed during the session, or (canon) the session changed a tracked file of its canon clone.
  `report.sh` averages only `ok` rows and lists the others.
- `report.sh` (t-e9df), per arm, step and close: `x plain $` and `x plain min` (the mean over the mean of the ok `plain…` rows at that step), `gate share` (gates over planning + implementation + gates), and `≤2x`: `yes` only when both ratios are at most 2 and the mean passed is at least plain's (the within-2x-of-plain line).
- `report.sh` also gives `cache hit` (the sum of cache reads over the sum of input, cache reads and cache writes, over kept rows), the mean `cache read` and the mean `turns` (t-fe6e): canon's cost is the volume it re-reads, not a low hit ratio. `turns` is `claude -p`'s own `num_turns`, which reads far too low on canon rows (t-e590: 5-7 where the transcripts hold 26-30 model messages), so do not compare arms by it. Every row also has `first_edit_turn` (t-e6b7): the assistant messages in the session's transcript (distinct message ids, subagent lines left out) before the one that makes the first `Edit`, `Write` or `NotebookEdit` of the project's own files (since t-e590 canon's planning files under `.tickets/` do not count; a file written through Bash is not seen) (`n/a` with no transcript or no edit); `report.sh` shows its mean as `turns to edit`, the number t-e6b7 targets (at most 4).
- canon only: `planning`, `implementation` and `gates` come from `sprint token-spend` (tokens, not $). `gate_runs` lists each canon gate run's tokens (input + cache write + output, the run's total) and minutes from the `gate.cost` events `sprint complete` records, `n/a` when there are none (t-7b20). Rows made before t-7b20 read the session's subagent log, whose token figure was the last call's context and which a headless session filled incompletely (t-e9df): do not compare the two. A value with no data reads `n/a`, never 0.
- Minutes (t-e590, `minutes.js`; `report.sh`'s second table). `min_session` is the transcript's first to last line, a little under `minutes`, which times the whole `claude -p` command. Two splits each sum to it:
  - by stage, from canon's events (canon only): `min_plan` (`sprint.started` to the first `plan.approved`), `min_build` (to the first sign of the close: `close.started`, `close.confirmed` or the first gate that is not the spec check), `min_close` (to `sprint.completed`), `min_outside` (before the start and after the close);
  - by activity, overlaps counted once in this order: `min_gates` (canon's spec checker, reviewer and evaluator, each from its first to its last message), `min_tests` (Bash calls that run `node --test`, `npm test`, `scripts/test.sh`, `sprint evidence stamp` or `sprint fast-evidence`; the forms seen are listed below), `min_tools` (every other tool call and subagent), `min_model` (the rest: the model's own turns).
  - A test command is seen at the start of a command (by any path, quoted or not), after variable assignments, after `if`, `elif`, `while`, `until`, `then`, `else`, `do` or `!`, after `exec`, `command` or `nohup`, after `time`, `env`, `bash`, `sh` or `zsh` and their one-word flags (and `env -u NAME`), after `timeout N` (and its `-k N`, `-s SIG` and one-word flags), and inside `bash -c` (`sh`, `zsh` too), backticks and `$(...)` (within double quotes, only when it holds no other parentheses). A test run any other way (`sudo`, `xargs`, `eval`, a heredoc fed to a shell, an alias, a script of its own) counts as another tool.
  - `gate_minutes` lists each gate run (`evaluator=3.10`; a subagent that is no canon gate reads `other`).
  A missing boundary or transcript reads `n/a`.
- `raw/<label>-run<n>-step<n>-<session>/`, beside the results file (gitignored in `results/`), keeps what the split was read from: the transcript, its subagents, canon's events and the ticket folder. `node minutes.js <raw>/transcript.jsonl <raw>/subagents <raw>/events <ticket id>` gives the numbers again.

## Safety

Each session runs unattended as you, so it never gets bypass mode:
- **Bash:** it runs in Claude Code's sandbox, with no unsandboxed retry.
- **Writes:** the sandbox may write only the step's fresh project, the session folder (the canon clone used as `CANON_HOME`, and its temp folder, which canon's `mktemp` stays inside since 0.73.1).
- **Edits:** they stay in the project.

The host folder (`/tmp/canon-bench-host.*`, which also holds each step's project, outside canon's repo so no canon CLAUDE.md is above it) is one no session can write. It holds the clean canon clone that `run.sh`'s own `skills.sh add` and `token-spend` come from, the setup `HOME`, the session output, the logs and the scoring folder.
- Git that `run.sh` runs in a session's repo has fsmonitor and hooks forced off.
- The session's app is scored under `sandbox-exec`, which refuses every write but its scoring folder's and all network access.
- Claude Code's own transcripts still go to `~/.claude/projects` (`token-spend` reads them).

`tests/bench-vs-plain.sh` proves each of these against a stub `claude`.
