---
name: sprint-check
description: Local kanban dashboard for the current project — reads .tickets/, HANDOFF.md, and git log. Zero install beyond the canon repo.
category: tools
tags: [project-management, kanban, dashboard, gui]
hidden: true
---

# sprint-check — Local Kanban Dashboard

A browser-based kanban board that reads the current project's tickets, HANDOFF.md, and git history. No cloud, no login, no install beyond canon.

![sprint-check board](../meta/screenshots/board-light.png)

## Getting Started

**Step 1 — Register sprint** (adds `canon/tools` to your PATH if needed):
```bash
skills.sh add sprint /path/to/your/project
```

`sprint-check` is a bundled tool used by the sprint workflow; it does not need separate registration in normal projects.

**Step 2 — Launch from your project:**
```bash
sprint-check
```

`sprint-check` opens your project's tab inside the shared **Canon Cockpit**
window (`http://127.0.0.1:<port>/cockpit`) rather than starting a private
server of its own — every project you run it from lands in that same window.
If no Cockpit instance is running yet, this invocation starts one and blocks
in this terminal (`Ctrl+C` to stop it); if one is already running, this
command just opens the tab and returns immediately.

## Board

Four columns map directly to `tkt` statuses. New tickets use the canonical
`.tickets/<id>/ticket.md` folder layout; legacy `.tickets/<id>.md` files remain
readable.

| Column | tkt status |
|--------|-----------|
| Open | `open` |
| In Progress | `in_progress` |
| Done | `closed` |
| Discarded | `cancelled` |

**Cards** show ticket ID, type badge, title, priority dots, age, and a readiness indicator:
- `● ready` (green) — Acceptance and Plan both present and complete, with `plan.md ## Sign-off` checked
- `● incomplete` (red) — acceptance.md exists but is missing checklist items under ## Criteria or ## Test Plan; `sprint complete` will block
- `● plan incomplete` (red) — plan.md exists but ## Approach is empty or still placeholder text
- `● needs acc` / `● needs plan` / `● needs signoff` (amber) — the next sprint doc or approval item to add

Click or hover the readiness indicator for a checklist popover. Click anywhere else on the card to open the full ticket.

**Search** above the columns filters tickets by title, id, status, type, priority,
description, sprint doc names, and readiness labels such as `plan incomplete`.
Matches stay in their original columns. Press `Esc` or clear the field to show
the full board again.

Switch the mode from `Search` to `Why` to enter a project-relative file path and
show the tickets and Plan decisions behind that file's git history. The shortcut
syntax `why:path/to/file` switches modes from the keyboard.

**Moving tickets:**
- Drag and drop between columns
- Open ticket modals use `Esc` to close; status changes happen by dragging cards
  between columns.

**Column count badge** is hidden when a column is empty.

## Sidebar

- **Now Working On** — `in_progress` tickets highlighted in accent color; click to open, or hit `copy` to copy the commit prefix (`t-xxxx: `) to clipboard
- **Git** — current branch + modified file count
- **Current Focus** — `## Current Focus` section from HANDOFF.md
- **Recent Commits** — last 5 commits (click any to see full message, changed files, and related tickets)
- **Tickets** — count summary by status

Collapse/expand the sidebar with the `‹` toggle. Width is remembered across sessions.

## Ticket Modal

Click any card to open its detail view:

- **Meta row** — Status, Type, Priority, Age, Ready indicator
- **Tabs** — Description tab appears only when companion docs exist; otherwise body is shown directly
- **Docs** — Acceptance and Plan as tabs; click `+ New doc` only while one of those docs is missing
- **Edit** — inline edit for the ticket body or any doc; Save / Cancel
- **Resize** — drag the bottom-right handle when long Description, Acceptance, or Plan content needs more room
- **Footer** — `Discard ticket ×`; keyboard hint bottom-right shows `Esc`

Closed and discarded tickets are read-only in the modal.

## Sprint Docs

After `sprint start`, the ticket appears In Progress and not ready because only
`ticket.md` exists. Use `+ New doc` to add sprint docs in this order:

| Doc | Use it to |
|-----|-----------|
| Acceptance | Define binary done criteria and the test plan |
| Plan | Capture the approach and decisions before source edits |

Templates include comments for the lines and headings users should keep
unchanged. In edit mode, the toolbar inserts common Markdown at the cursor:
checkboxes, checked items, bullets, numbered items, headings, inline code, and
toggle blocks.

Once both Acceptance and Plan exist, `+ New doc` is hidden. Canon's sprint flow
does not use extra board-created sprint docs.

`orient` and `impact-analysis` are reference docs, `capture` is a skill, and wrapup checks are
gates — all run by the agent during the sprint lifecycle. They are not `+ New doc` types. When they
produce useful context, the agent records it in the sprint docs, `HANDOFF.md`, or
`DECISIONS.md`.

Use `Discard ticket` only when the work is abandoned or no longer needed. It
moves the ticket to the Discarded column instead of Done and asks for
confirmation first.

## New Ticket

Click `+ New` in the header. As you type the title, the type (Feature / Task / Bug / etc.) is detected automatically. Select type and priority, write a description, and submit — the ticket lands in Open using the canonical folder layout.

## Agent Workflow

- Use sprint-check to get your bearings at session start: "open sprint-check and tell me what's in progress"
- Agents read sprint-check for context; status changes happen via `tkt` commands
- The **Now Working On** strip + `copy` button makes it easy to prefix commits with the active ticket ID
- A green readiness dot signals a ticket has acceptance criteria, a plan, and checked plan sign-off for the agent to act on without asking for clarification

## Notes

- Refreshes automatically every 8 seconds
- Dark/light mode toggle in the header — preference persisted in localStorage
- `sprint-check` runs the Go board on macOS, Linux and WSL (`tools/canon-go-bin/canon-go board`, the one program that is also the Cockpit daemon (t-bdb0); fetched or built from source; no Python)
- `sprint-check-win` runs the same Go board for Windows/Git Bash users
- Cockpit port defaults to 8899 (`CANON_COCKPIT_PORT` to change it) — shared across every project, not per-project

## Gate failure clusters

`sprint-check gate-clusters [--days N] [--json]` (default 30 days) groups repeated close-gate failures by cause: evaluator `fail`/`partial`/`not-run`/`budget` runs in `.claude/subagent-runs.jsonl` (with the first failing criterion of the ticket's latest `eval-report.md`, read once per ticket, not the report of the failing run), `gate.rejected` events in `$CANON_HOME/events` (not `tier_off`: a spec check the tier has off), and reviewer `NO` in `review-notes.md` (open or closed tickets). A run is one `agent_id` (the log can hold two lines for it). A cause in at least 2 runs is a cluster; one seen once is listed apart. It reads this machine's files only (no network, no model call), writes nothing, and shows bad log lines as `N unreadable lines`. It never creates a ticket or changes `tkt learn`. The field names it reads sit in one table, `gcKeys`, in `internal/board/gateclusters.go`.

`canon-go gate-corpus [--json]` (t-a05d) counts what the tickets' own gate reports say (every `.tickets/t-*` folder), from their fixed shapes only: tickets with a `review-notes.md` and an `eval-report.md`; the reviewer's verdicts; its triage buckets (Act On, Consider, Noted, Dismissed: the lines that are not `none`, and how many reviews have a triage section and an Act On line); the concern labels (the current seven and the five before t-0ca2, in a `## Findings` section); the evaluator's verdicts and criteria-table statuses; each cut by the report's `Model:` line (normalised to opus, sonnet, haiku, other or unknown) and by month. It reads at most 256 KB per file, counts a symlink or an oversized file as unreadable and goes on (an unreadable `.tickets/` itself exits 1, never an empty report), prints no finding text (a model is one of five words, a month is digits), and writes nothing. It does not read a concern out of a finding's free text: that is a judgement, kept in the analysts' labelled corpus in the ticket's folder.

`canon-go promoted-report [--json] [--since YYYY-MM-DD]` (t-1219, slice 1; the Size table t-3620) lists every placed line tagged `(t-xxxx[, t-yyyy]; class: slug[; id: P-007])` under `standards/`, `skills/`, `tools/sprint-check-app/CLAUDE.md`, `docs/releasing.md`, `PROMOTED.md` and `critique/canon-learnings.md` (outside code fences), the day the line last changed (`git blame`, skipping the commits in `.git-blame-ignore-revs` that only added ids; a reworded line restarts its clock; a file git does not track reads `No date`), and how many LATER tickets (created after that day, the promoting tickets excluded) hold the exact class, or cite the line's `P-nnn` id as a whole token (the reviewer and evaluator are told to name it, t-f74e), in their `review-notes.md`, `eval-report.md` or `learnings.md` (`class N`, which drives the verdict: 0 Not mentioned, 1 Mentioned once, 2 or more Failing again) or only a promoting ticket id (`ref M`: a reference, not a recurrence). Read-only, no model call, 256 KB per file, symlinks refused, no file text printed. Known false hit: a report that quotes an id as an example counts as a citation (t-f74e's own review quotes ten ids, so ten entries read `class 1` from it; ignore those in the Tower card slice). Limit: a class appears in a report only if someone wrote it, so 0 means never written down, not never recurred; the P-id citations of a later slice are what make it count.

`canon-go finding-classes [--last N] [--json] [--start] [--table <file>]` (t-70f2) counts how often each finding class repeats across tickets. A gate ends each finding with `class: <slug>` (slugs: `tools/finding-classes.tsv`, the one owner, listed in `review.md` and pinned by `tests/doc-mirror-parity.sh`): the reviewer last in its `[severity · confidence · class: x]` bracket, the evaluator as a trailing `[class: x]`. It reads finding lines under `## Findings` of `review-notes.md` and `eval-report.md` in the newest `N` tickets with a report (default 10; counts start where tags start, old reports are not back-filled), counts a class once per ticket, and prints the ladder: a class in 2 tickets proposes a rule, in 3 a mechanical check (a ticket stub, never auto-filed). A promoted rule that later tickets named again (promoted-report's count) is listed under the classes. A tag not in the table counts as `unknown` and its text is never printed. `--start` prints only the ladder lines, which `sprint start` shows (silent when none, when canon-go predates the command, or on any error). Read-only, no model call, advisory; exit 0 (2 for a bad argument or table).
After the entries it prints a **Size** table (`sizes` in `--json`), one row per file that holds a promoted line, and first the always-on files (`standards/efficiency.md`, `AGENTS.md`, `CLAUDE.md`, `PROMOTED.md`: read every session, so every line there is paid every session): lines (as `wc -l`), words (the cap meter's rule, so `canon-go caps` agrees), tokens (words x 1.3, an estimate, no tokenizer), the promoted lines and their words, and the file's cap when `tools/caps.tsv` has one. `--since` adds the words of promoted lines last changed on or after that day (a reworded line counts whole). A file that is absent reads `not in this project`; one that cannot be read says why (over 256 KB, a symlink), never as zero. In an end user's project the entries of `PROMOTED.md` carry no `class:` tag, so the report finds no tagged line there: its row counts the managed block's `- ` entries against the 60-line advisory cap (`PROMOTED.md` is not in `tools/caps.tsv`, which gates a close) and recurrence reads `n/a`, never 0.

`GET /api/v1/...` (t-0b89, slice 1) is canon's read-only, versioned API on the board's loopback port, with no token: `sessions`, `sessions/<id>`, `sessions/<id>/state` (the daemon's answer; the `X-Cockpit-Daemon` header says whether it answered), `tickets` and `tickets/<id>` (id, title, status, type, priority, created, closed, tags, agent, the ticket's `run_agent` (t-ac13), working (t-e7b9: the work beat's label as `{at, here}` only, never its host or pid; present while an agent outside canon holds the in-progress ticket), and, on an in-progress ticket, `plan_tier` (the plan's Sign-off `Tier:`) and, before its approval stamp, `spec_check` (`on`/`off`: whether `sprint approve` needs the spec check, walk.Active; t-fdab), only; ticket bodies, plans and acceptance text are never served), and `sprint/<ticket>` (the latest valid event of each of sprint.started, plan.approved, build.switch, close.started, gate.started, gate.finished, gate.rejected, manual_qa.recorded, close.confirmed, close.asked, close.declined (t-fdab), evidence.started, evidence.stamped and evidence.refused (one of each per stamp name), complete.started and complete.refused (t-9cc4) and sprint.completed (t-985c); the folded step view belongs to the progress card, t-5ef8), and `pipeline` (t-5ef8: the project's resolved sprint pipeline in run order, each node only `id`, `kind`, `order`, `on`, `skip_on`, `only`, `group` and `tier_gated` (a step the plan's Tier decides; its `on` is then true only when the project runs it on every tier), from the same reader as Factory › Pipeline's `/api/pipeline`; the Cockpit rail's Sprint progress card draws its rows from it), and `week` (t-ac13: the desktop status bar's line over the activity log, every project, the last 7 days: `days`, `closed` = distinct tickets with a `sprint.completed`, `evaluated` = tickets with an evaluator verdict, `first_pass` = those whose first verdict in the window was pass; only the window's day files are read; it shares the two-scan gate, 503 `busy`). Every response is `{"schema":1, ...}`; `?project=<id>` picks a registered project. Only GET works (405 otherwise), the Host check applies (403 for a non-loopback Host) and no response carries an `Access-Control-*` header, so a web page cannot read it: a browser client needs the token path (t-e2c4). Event text is data from the log, never markup. `canon-go api schema [--json]` prints the event kinds and fields (from the events table) and each route's response keys: the same lists the handlers use. Slice 2 (t-8d45) adds the activity log: `events[?limit=N]` is the newest N (default 100, 1 to 500, else 400 `bad limit`) valid events of the project and its live worktrees, oldest first, with the envelope keys only (no host) and a `cursor` that is the end of the log; `events/stream` is server-sent events from a cursor (the `Last-Event-ID` header, else `?cursor=`, else the end of the log): each frame is `id: <cursor after the event>` and `data: <the event, one JSON line>`, so a client that drops and resumes from its last id receives every event it missed once, in order, across a day change, past lines that fail the events schema and without another project's events. The cursor is `YYYY-MM-DD:offset` into that day's file and is client input: it is parsed, then checked against the readable plain day files and their size before anything is read, so no request text becomes a path; a bad, unknown, past-the-end or gzipped-day cursor is a 400 `bad cursor: ...` (take a snapshot again). At most 4 streams at once (a 5th is 503 with `Retry-After`), the log is polled every 500 ms, an idle stream sends `: keep-alive` every 15 s and every stream ends after 15 minutes (resume from the last id); a snapshot scan shares the sprint snapshot's two-scan gate (503 `busy`). The CLI parity and the Cockpit's move onto these routes are slice 3.

`/desktop` (t-ac13) is the desktop app's window: the same Cockpit shell as `/cockpit`, which `static/desktop-shell.js` lays out as the app's mockup (title bar with the project's name, then the frame strip (the project's Board, then its open session tabs as folder tabs, a scratch session's with the pencil and a Terminal's with its icon, each with an x inside, which closes a finished tab at once and asks first (the End dialog, or the Terminal's confirm) for a live session; t-6f1d, t-af32, t-01e9: `Ctrl+.` then `n`/`b`/`f`/`l` move between them, where the browser Cockpit's `n`/`b` move between projects), a sidebar of projects and their tickets with `+` Add a project and the shell's resize divider, a status bar); the sidebar lists up to five tickets per project: a live session (with the scratch sessions and Terminals, the latest started first), a ticket closed and not yet opened, paused, tagged `now`, then the project's other open tickets by priority, newest first (t-e4e8), and the selected row follows the frame in view; a row whose session is done while its sprint waits on you (approve the plan, confirm the close: the Sprint progress card's rule) reads **Needs you** (t-fdab); t-df0a: `Ctrl+.` `t` opens a Terminal tab in the project on screen, `Ctrl+.` `d` opens that project's `⋯` menu (shown at rest on the current project), and right-clicking a strip tab opens canon's own menu (Open, Close, Copy id) with no web-view menu anywhere on the window's chrome; `static/desktop-settings.js` is its Settings (canon: Core process, then Admin's Model tiers, Logging and Integrity; Project: Factory's GitHub, Pipeline and Agentic factory, Skills, Deregister; the Cockpit panels are moved in, not copied, t-4bbd) and `static/desktop-compose.js` its `+ New task` composer (Ticket, through `POST /api/tickets`, or Scratch); its boards load with `?desktop=1` and lay the ticket cockpit out as the ticket page. The desktop app opens it with `?app=<its version>`; the browser keeps `/cockpit`.

The board, the Cockpit and the `canon` command read the live sessions only through `/api/v1/sessions` (the UI by way of one helper, `static/sessions-api.js`, t-ad6f; a test fails if a UI file fetches the route itself). The private `/api/cockpit-sessions` is gone (t-5b80): it answers 404. `?root=<path>` on `/api/v1/sessions` and `/api/v1/sessions/{id}[/state]` keeps one project's rows. `canon sessions --json` prints the v1 body; the table is `canon-go sessions-table` reading that body. `canon events [--limit N]` and `canon sprint <id>` print the body of `/api/v1/events` and `/api/v1/sprint/<id>` unchanged (one JSON line; `--json` is accepted and changes nothing); with no board they exit 2.

`canon-go gate-insights [--days N] [--json]` (default 30 days; t-9113) answers whether the close gates earn their cost, from the activity log alone: per project and per machine (never blended) the runs, minutes and tokens of each gate role and model; the evaluator's first-pass rate (tickets whose first recorded verdict was `pass`) and retries; the reviewer's YES/NO counts and `act_on` items (`not recorded` when no reviewer event carries it, never 0); evidence stamps, reruns (the same ticket and name again), failures and seconds; `gate.rejected` by reason; and `budget.exceeded` once per file per day (`check-evidence` writes one per run). It also says how many days it read and whether each is sealed and intact (a seals file that cannot be read or is damaged is named, and no day then has a verdict). It reads only the days the log keeps (30 by default, Admin > Logging), so a longer `--days` still covers only those. It is read-only and local, and every number is a count or sum of recorded events: a line anyone can append to the folder is shown as recorded, never verified, with control characters dropped and values capped.

`canon-go rule-audit` (t-8bf0; run it as `sprint rule-audit [--last N | --ticket <id>]`) checks the bulk-read rule in Claude Code's transcripts per closed sprint: a whole `Read` of a file at or over `skills/bulk-read/SKILL.md`'s threshold, never edited in the sprint, is a deviation (a haiku subagent, bulk-read's own path, is excused; reads of Claude Code's `tool-results/` spill files are counted apart). A Bash `cat`/`head`/`tail`/`sed`/`awk`/`nl`/`less`/`more` of one file whose output entered context at or over the threshold is the second rule, `bulk-read-bash`, with the same edit and haiku excuses; a Bash read of a spill file is not counted (t-8b11). `sprint complete` records each as a `rule.deviation` event (`docs/plugins.md`).

`canon-go test-stats [--days N] [--json]` (default 30 days; t-fe6e) reads the `test.run` and `test.suite` events `tools/evidence.sh` writes for the current project (the git toplevel of the working directory) and prints, per `VERSION`: the full runs (`scope=full`) and their median minutes, the 10 slowest suites by median seconds, and flake %: the share of (tree, suite) pairs run twice or more on one clean tree that both failed and passed (`n/a` with no such pair). A run with no tree (an in-place hook run beside unstaged or untracked changes) never pairs. It is read-only and local.

`sprint decisions related|archive|mark` (t-79bf) keeps `DECISIONS.md` readable at any size: `related <path|t-xxxx>...` lists the table rows that name those files or tickets (id, date, the rule; at most 12, `--all` lifts it), `archive <row-id> --by <t-xxxx>` moves one whole row byte for byte to `DECISIONS-archive.md`, and `mark <row-id> <date> "<fragment>"` appends `superseded-by:` to one row. `sprint start` prints the related rows (at most 8) for the paths and tickets `ticket.md` names, and `sprint complete` prints a line for a row of the closing ticket over 600 characters; neither blocks. Section entries (`## date`) are not rows and are left alone; matching is by text, so a decision that never names its file is not listed.

`tools/gate-cases.sh add|run|ls` (t-2178) keeps the gate eval set: every time a close gate misses something, the miss becomes a case in `tests/gate-cases/<slug>/` so it cannot return unseen. A case is `case.md` (frontmatter: `gate` guard, reviewer or evaluator; `kind`; `miss`, one line; `source`, the ticket) and an optional `state/` folder. A guard case is `run`: `cmd` runs in a scratch copy of `state/` (a `state/setup.sh` first) in a clean environment (`env -i`: `PATH`, `HOME`, `CANON_HOME`, `TMPDIR` and `XDG_CONFIG_HOME` pinned inside the scratch folder, `$CANON_ROOT` set to the repo, no git config), so a caller's `CANON_TICKETS_DIR` or `GIT_DIR` cannot reach it, and passes when `expect_exit` and `expect_text` both match; `needs: <word> ...` skips the case where a tool, or (a word with `/`) a file under the install, is missing (`add --needs`; t-199c), reported as skipped and never failed. A case should not need the network; nothing enforces that. A reviewer or evaluator miss, and a guard miss no guard catches yet, is `recorded`: a model's answer differs from run to run, so the case keeps what the gate should have said as data and is never run. `add --gate guard --slug <name> --miss "<text>" --cmd "<command>" --expect-exit N --expect-text "<text>" [--state <dir>] [--source t-xxxx]` writes one from a finding (`--expect "<text>"` instead of `--cmd` records it). `run [--json]` prints `gate cases: N of N pass, M recorded` and exits 1 when a case fails or a case file is malformed. `tools/pre-gate-check.sh` runs the set before any gate when the project has `tests/gate-cases/`, adds `gate cases N/N` to its stamped line, and is non-zero when a case fails, so a guard that stops catching its recorded miss stops the close.

`gate-cases.sh replay <case>… --config split|folded [--runs N] [--model m] [--out f] --yes` (t-b809) re-runs today's reviewer and evaluator on a past commit, to measure a gate change before making it. A `kind: replay` case adds `ref` (the commit the gate graded), `base`, `ticket`, `fix` (the commit that fixed the finding), `catch` (a regex for the finding; empty only with `expect_verdict: pass`, a clean control) and `state/ticket/` (acceptance.md and plan.md as graded). Each call is `claude -p --agent canon-reviewer|canon-evaluator` in a separate `git clone --shared` (no remote) under a live gate scope, with `CANON_HOME`, `TMPDIR` and `XDG_CONFIG_HOME` in scratch, Bash allowed and Write/Edit refused, using the prompts in `tools/gate-replay.md` (one section per gate plus the rules they share) (`folded` = one evaluator that also does the reviewer's work, advisory). It appends one JSONL row per call (verdict, caught, leak, tokens, duration, cost) and stops when the real checkout's HEAD, branch, status, `.git/config` or hooks changed. A catch is the regex in the reviewer's Act On/Consider, folded's advisory Act On/Consider, or a `fail` whose Findings or `fail:` line names it. It spends money: without `--yes` it prints the call count and exits 2, and `run` only lists replay cases. `replay --summary <jsonl>` prints catches, the control's verdict, and tokens and minutes per close. The first trial's verdict: `DECISIONS.md` 2026-11-17.

`sprint-check caps [--json] [--table <file>] <name|path> [path]` (t-19bb) measures one capped file against `tools/caps.tsv`, the one table of caps the gates enforce (the two checklists in words, HANDOFF.md and LEARNINGS.md in lines between their markers, the release zip in KB of file bytes and in files): `<name>: <used> of <limit> <unit>, <N> left` exits 0, `over by <M>` exits 1, a bad table, file or block exits 2; a name or path with no row prints `not capped`, a row whose file is absent prints `not present`. `caps --list` prints every row. Read-only: it never edits a file or raises a cap. `sprint approve` and `tkt send-issue` ask it about each file plan.md `## Files` names and print `<file>: <used> of <limit> <unit>, <N> left: make room first` (or `over by`) when under 10% is left (t-cc88; the issue carries it at the top of "Working on this").
