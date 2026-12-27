# Building on canon: the event stream

canon records what happens to tickets, sprints, close gates and Cockpit sessions as events, one JSON object per line, so a plugin, a status-bar
widget or a script can follow along without polling the board. This page is the contract for **schema v1**
(`t-f182`, `t-8854`). A read API (`t-0b89`) comes next. v1 only ever gains fields or kinds: nothing listed here is
renamed or removed.

## Where events are

- `$CANON_HOME/events/YYYY-MM-DD.jsonl`, one file per **UTC** day. `CANON_HOME` defaults to `~/.canon`.
- The files hold paths as written. **Export** (Admin > Logging, one `.jsonl` file) writes the user's home folder as `~` in the `project` field only (`~/work/app`, `~\work\app` on Windows); no other field and no file on disk is changed, and a line that is not JSON is exported as it is.
- Read the files in name order, then each file's lines in order. That is append order, which is not always strict
  `ts` order: two writers can finish a few milliseconds apart. Use `id` to drop a line you have already seen.
- To resume where you left off, keep the file name and the byte offset you had read up to. A day's file only grows,
  and a new day starts a new file, so you never miss an event at midnight.
- **Retention** (`log.retention_days` in `$CANON_HOME/settings.json`: `{"log":{"retention_days":90}}`; only 30, 90 or 365; 30 when the file is missing or wrong). When the first event of a new day is written, and hourly while the daemon runs, canon seals closed days, gzips sealed days older than 7 days (`YYYY-MM-DD.jsonl.gz`, same lines: read it with `gunzip`; `{"log":{"compress":false}}` in the same file turns the gzip step off, and on is the default) and removes days older than the setting. A removal writes a `log.pruned` event. A change to either setting from Admin > Logging writes a `setting.changed` event (`name` is `log.retention_days` or `log.compress`). Nothing else in the folder is touched. `emit-errors.log` beside them notes events that could not be written.
- **Day seals** (`seals.jsonl`, same folder). One line per closed day: `day`, `lines`, `sha256` of the uncompressed file, and `prev`, the hash of the line before it. A day is sealed one hour after it ends; today's file is never sealed. `canon log verify` recomputes every day and the chain and prints `intact`, `broken`, `missing` or `unsealed` for each, and exits 1 when any day is broken or missing; `canon log seal` seals what is due. A line `{"pruned_through":"YYYY-MM-DD","prev":...}` records that retention removed the days up to there. **A seal shows that a day was not changed after it was sealed. Removing the newest seal lines, or the whole file, is not detected: the days are then shown `unsealed` and are sealed again as they are. It does not show who wrote a line, and someone who can rewrite `seals.jsonl` and every line after the change defeats it.**

## One event

```json
{"schema":1,"id":"9f2c41d07a3be815","ts":"2026-10-20T07:08:09.123Z","kind":"ticket.status_changed","source":"tkt","project":"/Users/me/code/app","data":{"from":"open","ticket":"t-ab12","to":"in_progress"}}
```

| Field | Meaning |
|---|---|
| `schema` | always `1` for this version |
| `id` | 16 hex characters, random; unique per event |
| `ts` | when it was written, RFC 3339 UTC with milliseconds |
| `kind` | one of the kinds below |
| `source` | the program that wrote it: `tkt`, `sprint`, `board`, `gate-snapshot`, `subagent-log`, `evidence` or `daemon` |
| `actor` | optional: who caused it: `user` (a person at the board or the command line), `agent` (an agent in a session) or `system` (canon itself: a timer, a retention job). Different from `source`, which is the program that wrote the line. Absent from every event written before it existed and from any emitter that does not know it: treat absent as unknown. The set is closed in v1: a line with any other value is not a v1 event |
| `host` | optional: the hostname of the machine that wrote it (t-c542), as the OS reports it. Absent from every event written before it existed. It stays in this log: Admin > Logging's **Export** includes it, and nothing canon sends to GitHub carries it |
| `project` | the project's root folder, an absolute path (symlinks resolved) |
| `data` | only the fields listed for the kind; every value is a string |

## Kinds (v1)

| Kind | `data` | Written when |
|---|---|---|
| `ticket.created` | `ticket`, `title` (at most 200 characters), `type`, `priority` | `tkt create`, `tkt import-issue` and `sync-issues`, `sprint start "<title>"`, the board's **+ New** |
| `ticket.status_changed` | `ticket`, `from`, `to` | `tkt start`, `close`, `archive` and other status changes, a status move on the board, `tkt import-results` setting an in-progress ticket back to open |
| `ticket.closed` | `ticket` | together with the `status_changed` to `closed` |
| `sprint.started` | `ticket`, `gate_agents` (`ok`, or `missing` when canon's gate agents are not loaded in the Claude Code session; absent when it cannot tell, t-ff14), `run_preset` (the Admin preset id the run's picks match, `custom` for none; absent under Pi or when the registry cannot be read), `run_agent` (`claude`, `copilot` or `pi`), `run_pipeline` (`canon-default`, or the 12-hex digest of the project's resolved pipeline) (t-2a21) | `sprint start` |
| `complete.started` | `ticket` | `sprint complete`, once the close is confirmed and before its gates (t-9cc4) |
| `complete.refused` | `ticket` | that attempt ended with neither `sprint.completed` nor a `gate.rejected` (a gate with no event of its own, Ctrl-C, TERM) (t-9cc4) |
| `sprint.completed` | `ticket`, `door`, `door_why`, `pipeline_added`, `head` | `sprint complete`, after the ticket is closed. `door` is `one-way` or `two-way` from the diff, `door_why` its first one-way reason, `pipeline_added` the pipeline nodes canon added since approval; the manual-after-merge close writes none of the three. `head` is the full commit id of the checkout the sprint ran in (t-9588): absent with no git commit |
| `gate.started` | `ticket`, `role` (`reviewer`/`evaluator`, `speccheck` for the spec check at sprint start (t-9b13), `evaluator2` for the second evaluator (t-864c); empty if not given), `attempt` (the evaluator's failed attempts so far + 1), `docs` (12 hex: the hash of the ticket's acceptance.md and plan.md), `model` (the model the gate is dispatched with, as `sprint gate-model` resolves it; absent when a ticket rule or no pick decides, t-e7f6) | `gate-snapshot.sh pre … --role <role>`, right before a close gate runs |
| `gate.finding` | `ticket`, `role`, `class`, `file`, `line`, `listed` (`line`, `file`, `common`, `no`), `head` (the full id of the commit the gate read: the reviewer's from its snapshot, the evaluator's `graded-head`; absent when the snapshot is another role's or the id is not known, t-9588) | `sprint gate-done` read a reviewer or evaluator report: one per finding tagged `[class: …]` (a class not in `tools/finding-classes.tsv` is `unknown`). `listed` says whether the saved callers list had that place, and is absent when it could not tell. Never the finding's text (t-7f89) |
| `gate.finished` | `ticket`, `role`, `verdict` (`YES`/`NO` for the reviewer; `pass`/`fail`/`partial`/`not-run` for the evaluator and the second evaluator (from `eval-report-2.md`); `READY`/`GAPS` for the spec check; `unknown` if its report has none), `model`, `model_id` (the full id its transcript names, `claude-opus-5-5`; absent with no transcript, t-9cc4), `tokens`, `usage` (`transcript` or `typed`: where the figures came from; only with `tokens`, t-2f0b), `minutes`, `tier`, `agent` (the evaluator transcript's agent type: `canon-evaluator`, or `Plan` on the fallback; absent when none is found, t-ff14), `act_on` (reviewer only: the number of `Act On:` items in its review-notes.md, `none` being 0; absent when the report has no such line, t-9113) | `subagent-log.sh`, after a gate's run is logged; one per run: a second call for the same `--agent-id` replaces that run's log row but writes no second event (t-7c89), unless it is a repeated spec check or reviewer, whose runs share the id `<role>-<ticket>`: a `gate.started` since the last finish makes the call a new run with its own event (t-88d6) |
| `evidence.started` | `ticket`, `name`, `heavy` (as on `evidence.stamped`) | `tools/evidence.sh stamp`, just before the command runs; a reused log and a refusal before the run write none (t-9cc4) |
| `evidence.stamped` | `ticket`, `name`, `exit` (the command's own code), `seconds`, `heavy` (`board` for a full board spec or its guard, by its command; `suite` for the `test-sh` stamp; absent for any other, t-9cc4) | `tools/evidence.sh stamp`, once per written stamp: a refusal writes none, whether it came before the command ran or because the tree changed while it ran (nothing was stamped); a rerun is the same ticket and name again (t-9113) |
| `evidence.refused` | `ticket`, `name`, `heavy` | a stamp that started and wrote no log: the tree changed while it ran, or Ctrl-C or TERM ended it (t-9cc4) |
| `test.run` | `run_id` (16 hex, shared with its `test.suite` lines), `trigger` (`pre-commit` = the hook's clean-copy run, `pre-commit-in-place` = the hook's run in the checkout, a fallback or `--only` coverage, `stamp`, `manual`), `name` and `ticket` (a stamp's), `tree` (the git tree it tested: the staged tree for the hook, HEAD's for a stamp; empty for an in-place hook run beside unstaged or untracked changes), `version` (the project's `VERSION`), `scope` (`full` or `only`), `suites`, `failed` (how many suites failed), `exit`, `seconds` (the log's own total) | `tools/evidence.sh`, once per `scripts/test.sh` run it wraps whose log holds the `== suite times` block: the pre-commit hook (`precommit`, and `emit-run` after an in-place run) and a stamp that ran (a stamp that reuses the hook's run writes none); not written by a board binary that predates it, which evidence.sh says on stderr (t-fe6e) |
| `test.suite` | `run_id`, `label` (the suite's `scripts/test.sh` label), `seconds`, `failed` (`1` or `0`) | right after its `test.run`, one per line of the run's suite-times block; `canon-go test-stats` reads both (t-fe6e) |
| `rule.deviation` | `ticket`, `rule` (`bulk-read`, or `bulk-read-bash` for a Bash read, t-8b11), `file` (the path read), `lines` (its `wc -l` count; for `bulk-read-bash`, the output's lines), `tool_use` (the transcript's tool_use id) | `sprint complete`, once per bulk-read deviation `sprint rule-audit` finds in Claude Code's transcripts, never twice for a `tool_use`; no transcript text is kept (t-8bf0) |
| `gate.rejected` | `ticket`, `role`, `reason`, `check`, `log_kind` | a close refusal: `missing_report`, `unverified_run`, `missing_transcript`, `verdict_not_pass`, `report_inconsistent`, `report_model`, `graded_head_stale` (evaluator); `manual_qa`, `manual_refused` (a Manual ticket without a fresh record, or one Manual mode is refused for); `review_model`, `review_shape` (reviewer); `stale_evidence` (`sprint check-evidence`); `check_red` (reviewer: `pre-gate.log` missing, stale or red, or a red `test-sh*.log`; evaluator: a fresh red `pre-gate`, `test-sh*` or full board spec log), with `check` naming the log without `.log` (t-0517); `cap_exceeded` (`sprint check-evidence` and `sprint complete`, role `sprint`, t-c990); `step_missed` (`sprint gate-prompt`: an earlier step was not done, `check` names the first one, t-7f89); with `stale_evidence`, `check` names the first refused log and `log_kind` is `stale`, `unstamped` or `failed` (absent for a log name canon never writes, and for `sprint complete`'s missing full-suite stamp) (t-ca5c) |
| `session.needs_you` | `session`, `ticket`, `agent` | a Cockpit agent session starts waiting for you |
| `sprint.cost` | `ticket`, `planning`, `implementation`, `gates` (fresh input + output tokens per phase; `gates` is the close window), `cache_read`, `turns`, `gate_runs`, `models` (`model:tokens` pairs), `builder` (the model with the most implementation tokens; absent when unknown), `same_model` (`reviewer`, `evaluator` or both, when a gate's logged model is the builder's; absent otherwise), and the main session's own numbers per phase as `plan_`, `build_` and `close_` + `calls`, `input`, `cache_read`, `cache_write`, `output`, `peak` (peak = the largest single call's input + cache_read + cache_write; a phase with no calls has no fields) | `sprint complete`, once per ticket, read from Claude Code's transcripts and Copilot's session record; numbers, model ids and gate names only, no transcript text; none when no call falls inside the sprint (t-7e26, t-b6ad, t-0829) |
| `gate.cost` | `ticket`, `agent_id` (the subagent's id), `role` (`speccheck`, `reviewer`, `evaluator`, `other`, `unknown`), `agent_type`, `model`, `calls`, `input`, `cache_read`, `cache_write`, `output`, `peak`, and as on `step.cost`: `floor`, `growth`, `tool_calls`, `tools`, `cost_usd` or `unpriced`, `denied_tools`, with `minutes` from the run's first to last call (t-0abe) | `sprint complete`, once per subagent run with a call inside the sprint, before its `sprint.cost`; a run whose `agent_id` already has one is not written again; numbers, ids and model names only (t-0829) |
| `step.cost` | `ticket`, `step` (`plan`, `build`, `wrapup` = close.started to the first reviewer or evaluator dispatch, `security-review` = the reviewer's finish to its Wrapup Gates row, `close` = the rest of the close), the six numbers (`calls`, `input`, `cache_read`, `cache_write`, `output`, `peak`), `floor` (the context of the first call of the step's session file: system prompt, tool schemas, always-on files), `growth` (peak − floor), `tool_calls`, `tools` (`Name:count`, most used first), `user_turns`, `models` (`model:calls`), `minutes` (from the step's bounding events; absent when one is missing), `cost_usd` (estimated from Admin > Model tiers prices; absent, with `unpriced` naming the models, when one has no price), `denied_tools` (the tool names in Claude Code's `permissions.deny`, `none` when there are none, `unknown` when a settings file exists but cannot be read or parsed; never a pattern's argument). A field a source cannot supply is absent (Copilot has no tool or turn counts) | `sprint complete`, once per main-session step with calls, before the `gate.cost` events; a step already recorded for the ticket is not written again (t-0abe) |
| `session.exited` | `session`, `ticket`, `agent`, `reason` (`exited` on its own, or `killed` by the Cockpit), `models`, `peak_context_pct`, `tokens_new`, `turns` | a session ends |
| `session.saved` | `session`, `ticket`, `agent`, `by` (`marker` or `file-settle`) | Save & End saved the session's state |
| `session.github` | `session`, `ticket`, `agent`, `state` (`token`, `no-token`, `error` or `unsupported`; never the token) | a Claude session started in a project with restricted GitHub access (`canon github on`, t-393e) |
| `session.remote_control` | `session`, `ticket`, `agent`, `state` (`on`, `accepted`, `not-accepted`, `refused-tracked` or `refused-unknown`) | a Claude session started with `--remote-control <ticket id>` (`claude.remote_control` on in the project's `.canon/settings.local.json`, t-9c10), or the daemon refused that file because git tracks it or it could not be verified (`.canon` is a symlink, or git would not answer); not written when the switch is off. `on` means canon passed the flag, not that Claude accepted it: `accepted` or `not-accepted` follows once per session (t-94ca), from Claude's own transcript (a `bridge_status` line, or none after 30 s), and never carries the session URL or any id |
| `session.model` | `session`, `ticket`, `agent`, `stage` (`plan`, `build` or `close`), `model`, `line` (`spawn`: the launch model; `same`: the stage kept the previous stage's model, so no `implement.started` was written; `seen`: the full id the session's own transcript names, once per stage and model, t-9cc4) | a Cockpit session started, or a stage switch that needed no stop (`t-1d4a`); `seen`: a poll of a Cockpit Claude session's transcript found a message sent in that stage (t-9cc4). The Sprint progress card names Start, Plan, Build and Move to Done from it, `seen` first, until `step.cost` exists (Move to Done has none); it never moves a row |
| `budget.warned` | `ticket`, `cap` (the `tools/caps.tsv` row name, never a path), `used`, `limit`, `unit`, `stage` (`plan` or `send`) | a capped file the plan lists has under 10% left: `sprint approve` (`plan`), `tkt send-issue` (`send`) (t-c990) |
| `budget.exceeded` | the same fields; `stage` is `plan`, `send` or `close` | a capped file is over its cap: at those two commands, and at `sprint check-evidence` / `sprint complete` (`close`), which refuse when this branch changed that file (t-c990) |
| `machine.seen` | `host`, `os` (`darwin`, `linux`, `windows`), `os_name`, `os_version`, `kernel`, `arch` (`arm64 (canon runs as amd64, emulated)` when canon runs under x64 emulation or Rosetta, t-0317), `cpus` (logical cores), `ram_gb` (total, whole GB); a fact canon cannot read is `unknown` | the board starts and this machine's facts differ from the newest `machine.seen` for its host (t-c542); its `project` is empty |

Audit kinds (t-4c09; the schema is fixed here, each emitter is built by the ticket named):

| Kind | `data` | Written when |
|---|---|---|
| `plan.approved` | `ticket`, `tier` | `sprint approve` ticks the plan's Sign-off box (t-2db7) |
| `eval.compared` | `ticket`, `model` (the second report's `Model:` line), `disagreements` | `sprint eval-compare`: the binding and second evaluators' grades compared row by row (t-864c) |
| `implement.started` | `ticket`, `session`, `agent`, `model`, `tier` (the stage, `build`), `source` (`ticket Build model` or `Admin Build default`) | the Cockpit switched a live session to the Build model after approval (t-3425) |
| `build.switch` | `ticket`, `session`, `agent`, `line` (`model`, `continue` or `switch`), `outcome` (`started`, `not_taken`, `not_at_rest`, `write_error`; `line` `clear` with `not_taken`, t-1a63; `pending` and `skipped` with `line` `switch`, t-15e9: a stopping switch is about to type, or the sprint already completed so nothing is typed, `reason` `sprint_completed`), `reason` and `quiet_ms` (not_at_rest: `status:<s>`, `menu`, `exited`, `reaping`, `not_quiet`; ms since the last output or input), `attempts` (not_taken) | every end of the Build switch after approval, so a stall says why (t-d2ab) |
| `session.fresh` | `ticket`, `session`, `agent`, `stage` (`build` or `close`), `outcome` (`asked`, `started`, `skipped`, `not_taken`), `reason` (skipped: `prompt`, `moved_on`, `background`, `no_turn_end`, `no_hook`; not_taken: `clear`, `model`, `continue`), `tokens` (asked) | a large Claude Code session was asked to stop so the Cockpit can clear it as the build or close begins, and what came of it (t-1a63) |
| `session.stop_ignored` | `ticket`, `stage` (`build` or `close`), `command` (the refused `sprint` command) | a step was run after canon asked the agent to end its turn for a fresh session, and was refused (t-b098) |
| `session.model_mismatch` | `ticket`, `stage`, `model` (the stage's pick), `live` (what the session ran), `reason` (`same_turn`: nothing new arrived since the stage began; `after_prompt`) | the first `sprint` command that found Build or Close on another model; at most one per stage and reason (t-b098) |
| `model.default` | `ticket`, `session`, `agent`, `outcome` (`restored`, `restore_failed`), `reason` (restore_failed: `unreadable`, `not_regular`, `too_big`, `not_json_object`, `trailing_data`, `duplicate_key`, `not_saved`, `changed_elsewhere`, `write_failed`) | the Cockpit put back the `model` in Claude Code's `settings.json` after its stage `/model` saved it as the default (t-15e9) |
| `close.confirmed` | `ticket`, `tier` (one of `trivial`, `bugfix`, `normal`, `high-risk`, read from the `Tier:` line of the plan's Sign-off, absent when it names none; or `manual-merged` for the close of a Manual cloud ticket merged here, t-788f) | the person's yes to the close: `sprint confirm-close`, at the START of the close (t-c9fb); also when `sprint complete` closes the ticket |
| `close.asked` | `ticket` | the close question was put to the person: `sprint ask-close` (t-fdab); the Sprint progress card's Confirm close row waits on you from it |
| `close.declined` | `ticket` | the person said no to the close: `sprint ask-close --no` (t-fdab); it ends the wait and withdraws an earlier yes, so the close needs a new one (t-cc4e) |
| `github.sent` | `ticket`, `issue` (number) | `tkt send-issue` |
| `github.previewed` | `ticket`, `part` (`body` or `checks`), `ms` (the `tkt send-issue --dry-run` run, whole milliseconds), `ok`, `hint` (`true` when a cached visibility spared the `gh repo view` call) | the board's Send panel read the issue preview: `body` is the first paint without the network checks, `checks` the full preview (t-74e5); no repo name, URL or output text |
| `github.results_imported` | `ticket`, `pr` (number; absent when `--pr` was not a number) | `tkt import-results`, after a clean import |
| `github.merged` | `ticket`, `pr` (number), `sha` (the full id of the merge commit GitHub reports; absent when GitHub gives none, or a typed `--sha` is short or names another commit, t-9588) | `tkt merge-pr`; also `tkt merged` and the board's GitHub poll (`tkt github-status`) for a PR merged outside `merge-pr` (t-7c89; the poll's line carries `actor: system`) |
| `branch.merged` | `ticket`, `branch`, `sha` (the full id of the merge commit `tkt merge` wrote, t-9588) | `tkt merge` (the card's Check & merge for a worktree ticket): its branch merged into the main checkout's branch (t-2906) |
| `github.synced` | `count` (tickets made) | `tkt sync-issues` |
| `setting.changed` | `name`, `old`, `new` (non-secret settings only) | the Admin Model tiers page saves (`model-tiers.save`, `.reset`, `.apply`, `.retire`, `.remove`; a save or reset writes one line per changed default, named `model-tiers.save.<step>.<agent>` (or `.reset.<step>.<agent>`; steps `plan`, `build`, `reviewer`, `evaluator`, `light`, agents `claude`, `copilot`; since t-8f6d: before it the Review & Eval default was the bare `model-tiers.save` and others `model-tiers.save.<tier>.<provider>`), `old` and `new` being the model before and after; a save that changes only other registry text (a model card) writes one bare `model-tiers.save` line with the evaluator default (Claude Code) as both; a save that changes nothing writes none; `.apply`, `.retire` and `.remove` always write one line), Read Copilot's models (`copilot-models.read`, `old` and `new` the number of Copilot models before and after; t-aba6) or the Verbose session logging switch changes (`verbose-logging`, `on` or `off`) |
| `integrity.restored` | `item`, `count` | an Integrity restore |
| `context.threshold` | `session`, `ticket`, `agent`, `pct` | once, when a session passes 75% context |
| `log.pruned` | `from`, `to` (days), `files`, `last_seal` | the retention job removes day files; `actor: system`, `last_seal` is the hash of the last seal line before the removal |
| `log.deleted` | `from`, `to` (days), `files` | the user deleted the activity log from Admin > Logging; `actor: user`; the first line of the fresh log |

The commit ids `head` and `sha` are also absent from every event written before they existed, and when the installed canon-go does not take the field.

Which audit kinds are written today (t-4c09): `plan.approved` (t-2db7), `close.confirmed`, `github.sent`, `github.results_imported` (a clean import only), `github.merged`, `branch.merged` (t-2906), `github.synced`, `setting.changed`, `log.pruned` (by retention, see Retention above) and `log.deleted`. A command run from a terminal carries no `actor`, because it cannot tell a person from an agent. A Model tiers write from the Admin page carries `actor: user` only when the request has a loopback Origin (a click on the page); the Verbose session logging switch carries none, because that endpoint is open to any local process. Install-wide events such as `setting.changed` have `project` set to the empty string. Not written yet, each waiting on a feature that does not exist: `integrity.restored` (Admin > Integrity only checks, there is no restore), and `context.threshold` (there is no per-session context figure yet).

Terminal audit kinds (t-57ab; written by the Cockpit daemon's restricted terminal; `ticket` is the scratch id; never a password, a path or a command):

| Kind | `data` | Written when |
|---|---|---|
| `terminal.su_prompted` | `session`, `ticket` | `su` is typed and the word is shown |
| `terminal.su_granted` | `session`, `ticket`, `minutes` | the word is typed back and the full shell starts; if this cannot be written, no shell starts |
| `terminal.su_denied` | `session`, `ticket`, `reason` (`auth`, `unavailable`, `locked`) | `auth`: the OS password prompt failed or was cancelled; `unavailable`: the machine has no OS password prompt, so there is no full shell (never counted); `locked` is the third failed password, which closes the terminal |
| `terminal.su_expired` | `session`, `ticket`, `how` (`ended` at the time limit, `exited` when the shell ended first) | the full shell ends |
| `terminal.tkt` | `session`, `ticket`, `sub` (the subcommand name only, never an argument) | one of `create`, `start`, `close`, `reopen`, `archive`, `send-issue`, `import-issue`, `open-pr`, `import-results` is run in the Terminal without `su`; if this cannot be written, the command is not run |

Audit events carry ids, numbers and names only: never a PR or issue title, an imported result's text, a token, or a URL
with credentials.

Sprint progress kinds (t-5ef8; the Cockpit card reads these; "Build" begins at `implement.started` or a `build.switch` that started, else at `plan.approved`, and ends at `close.confirmed`, else `close.started`):

| Kind | `data` | Written when |
|---|---|---|
| `plan.written` | `ticket`, `tier` | the plan is drafted and waits for approval |
| `wrapup.gate_started` | `ticket`, `gate` (a Wrapup Gates row: `code-simplifier`, `code-reviewer`, `security-review`, `doc-audit`, ...) | a wrapup gate begins |
| `wrapup.gate_finished` | `ticket`, `gate`, `result` (`ran`, `skipped`, `not-applicable`) | a wrapup gate ends |
| `close.started` | `ticket` | the first `sprint pre-gate-check` of a sprint: the close began (a re-run records nothing) (t-985c) |
| `manual_qa.recorded` | `ticket`, `result` (`fail` if any step failed, `waived` when the person chose to skip the check, else `pass`), `by` (the name on the record, the person's, t-a238; it stays in this log, and **Export** keeps it as written) | `sprint manual-qa` recorded the person's check (t-985c) |

An event never carries a ticket's description, documents or session text. Each field has a length limit, and longer
values are cut.

## Samples

[`samples/events/tail-closes`](https://github.com/sunitghub/canon-skills/blob/main/samples/events/tail-closes/README.md) is a small reader that follows these files by the rules above (name order, resume by file name and offset, drop a seen `id`). It is a sample to copy; canon never runs it.

## Guarantees

- **Observer-only.** Writing an event never blocks, slows down or fails the change it describes. If the folder can't be
  written, the command behaves exactly as it would without events, and the failure is noted in `emit-errors.log`.
- **Whole lines.** Each event is one append of one line, so concurrent writers never interleave. The shell tools write
  through the board program (`sprint-check event …`) rather than appending themselves, because a shell `printf >>`
  can split a long line.
- **Written after the fact.** An event is written only once its change has been saved.
