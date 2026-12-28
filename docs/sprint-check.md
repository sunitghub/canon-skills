# Sprint-Check — Feature Tour

`sprint-check` opens a local kanban board from your project's `.tickets/` folder and `git log` — no hosted server, no account, no SaaS. Run it from your project root:

```bash
sprint-check
```

See the [README](../README.md) for the overview. This page walks through each feature with a screenshot.

## Dark Mode

![sprint-check board — dark mode](../meta/screenshots/board-dark.png)

Toggle between light and dark with the button in the top-right corner. In the Cockpit, **◐ Theme** at the bottom of the sidebar sets it for the shell and every open board: Mode (System, Light or Dark; System follows your computer's setting) and the theme for that mode, with one pick for light and one for dark under System. Besides Canon Dark and Canon Light it offers Catppuccin Mocha and Latte, Tokyo Night, Nord, Dracula and Gruvbox Dark, each built only from its project's own palette and readable at WCAG AA (credits and licences: [`THEMES.md`](../THEMES.md)). Hovering a theme previews it on the shell and every open board without saving; a click keeps it. Hover the button to see the theme in use. The choice is remembered, applied before the page first draws, and does not change the standalone board's own setting, which keeps Canon Dark and Canon Light. You can add your own themes as files in `~/.canon/themes/`: **Create a sample theme** at the bottom of the menu creates the folder with an example and opens it (afterwards a **Show themes folder** link), a refused file is listed under **Your own** with the reason, and a theme below the contrast floor is marked **Low contrast** ([`custom-themes.md`](custom-themes.md)).

## Ticket Detail

![Ticket detail modal](../meta/screenshots/ticket-detail.png)

Click any ticket to see its status, type, priority, readiness, description, and attached docs in one place.

Drag the bottom-right corner of the ticket detail modal to resize it when long Description, Acceptance, or Plan content needs more room. Press `Esc` to close the modal.

Closed and discarded tickets open read-only. Their sprint docs remain inspectable, but edit controls are hidden until the work is reopened or a new ticket is created.

**Status that differs on another branch.** The board always shows the checkout it was started from — with one exception: a ticket whose sprint runs in a worktree (its Cockpit lock, or its in-progress copy there) shows that worktree's **live** sprint docs (plan, acceptance, …) on its card and in the modal, labelled "Live from <branch> · edits save to its copy" (`t-e78b`). You can edit those docs from the board (`t-26f9`): the editor, the checkboxes, `+ New doc` (acceptance, plan and research only) and the Sign-off controls all save to **that worktree's copy**, never to this checkout's. Every save carries the version of the file it read, so a change the agent made in between is never overwritten silently: a checkbox or Sign-off change re-reads and re-applies once, and the editor keeps your text and offers **Reload theirs** or **Overwrite with mine**. While the ticket's agent session is `working` a note says your edit may collide; it never blocks the edit. Two limits remain: an agent that rewrites a whole file from stale text can still drop a board edit made in between (the guard protects the board's writes, not the agent's), and in the instant between the board's path checks and its write the agent could swap the ticket folder for a link, which can at worst create one temp file and replace one of the three docs there. The ticket's own fields follow the worktree too (`t-8be2`): its status (so the card sits in the lane the sprint is really in), its title, its Description and its options all come from, and save to, **that worktree's `ticket.md`**; this checkout's copy is not touched (one exception, `t-cb0a`: **Done** or **Discard** on a ticket whose worktree keeps its own copy in a gitignored `.tickets/` also copies that ticket's folder back here, as `tkt close` does, so this checkout does not keep saying `open` once the worktree is gone; if the copy fails, the status is still saved and a message says why), and moving the card to *In progress* or back updates the worktree's `ACTIVE` the way `tkt start` / `tkt close` would. A Description save carries the version of the file it read and is refused if `ticket.md` changed since (your text is kept, with the same **Reload theirs** / **Overwrite with mine** choice); a status or option change edits one field of the file as it is at that moment. The board only writes a worktree that git lists for this project, never through a link, and refuses an unknown status; it also **reads** only through plain folders, so a link an agent put at `ticket.md` or `.tickets` shows this checkout's copy instead of whatever it points at. Closing from the board adds `tkt`'s `closed:` time line (and reopening removes it), because the pre-commit hook refuses a closed ticket without it. What binds a ticket to a worktree is its Cockpit lock (the board's **+ New** worktree writes it, or put the worktree's path in `.tickets/<id>/.cockpit-cwd` by hand) or, as a fallback, the in-progress copy found by the scan below. If your project tracks `.tickets/` in git and a live worktree (or an unmerged local branch) has itself *changed* a ticket's status — e.g. `sprint complete` closed it on `sprint/t-91mc` but that branch isn't merged yet — the card gets an amber line (`closed on sprint/t-91mc`) and the ticket's footer explains it (not for a ticket already bound to that worktree, whose card shows the worktree's status): "Showing this checkout's copy (open) — closed on sprint/t-91mc, not merged." Cards that match everywhere are unchanged. It is read-only, checks at most 8 unmerged branches, and is cached for 10 seconds (`SPRINT_CHECK_DIVERGENCE_TTL` seconds to change, `0` to disable). Where `.tickets/` is gitignored, worktrees can't see tickets at all, so nothing appears.

## Edit Sprint Docs in Place

![Edit sprint docs in ticket detail](../meta/screenshots/ticket-doc-editor.png)

Open a ticket to read or edit its Description, Acceptance, and Plan without leaving the board. Docs with two or more `##` sections show a sticky jump bar at the top — click any heading to scroll straight to it.

## Ticket Search

![sprint-check board — searchable local kanban](../meta/screenshots/sprint-check-board-dark.png)

Use the search box above the columns to find tickets by title, id, status, type, priority, description, doc names, readiness labels such as `plan incomplete`, or tags (`tag:github`, see Tags below). Several ticket ids at once: type two to four characters of each id, without `t-`, separated by spaces or commas (`69f6 1ae4 f066`, or just `9f 1ae`), and every ticket whose id contains any of them shows, together with whatever the ordinary search finds for the same words. A file name or path (`settings.json`, `tools/tkt`) or a "quoted phrase" matches the text exactly as typed, case aside (`t-3942`): `settings.json` no longer finds every ticket that has the words `settings` and `json` somewhere. Plain words match as before. `title:<text>` looks only in the title and `desc:<text>` only in the description (any case, spaces after the colon allowed); exact terms work inside them, and a search with several terms needs every one. While a search is on, a ticket whose title matches sits above the others in its lane. Matching tickets stay in their original lanes so status context is preserved. Press `Esc` or clear the field to restore the full board.

Switch the segmented control from `Search` to `Why` to ask why a file exists or
changed. Enter a project-relative file path and sprint-check scans git history,
matches tickets, and shows Plan decision excerpts above the board. You can also
type `why:path/to/file` as a shortcut.

## Commit Intelligence

![Commit detail with related ticket](../meta/screenshots/commit-detail.png)

Click any commit in the sidebar to see what changed and which ticket it likely belongs to — matched by ticket ID in the commit message or by keyword when no ID is present.

## Project settings

A project keeps its own settings in two small JSON files under `.canon/`, in the project's main folder:

- `.canon/settings.json` is yours to edit and commit, so everyone who clones the project gets the same display preferences. Only keys marked shareable are read from it, so a cloned repo cannot configure anything but display; no secrets belong in it.
- `.canon/settings.local.json` is personal. It is the only file the board writes, and the board keeps it out of git for you (it adds the file to the enclosing repository's own `.git/info/exclude`, using its path from the repository's top, so no tracked file changes and `git status` stays clean; if that cannot be done the board says so when you save).

A setting's value is the local file's, else the shared file's, else the built-in default. Keys the board does not know keep their values when it writes (the file is rewritten with its keys sorted and indented). A file that is not valid JSON (or is larger than 64 KB, nested deeper than 8 levels, or is a symlink) is reported by name and never overwritten, and a change that would push it past 64 KB is refused: fix it by hand.

The first key is `terminal.paging`: `"auto"` (long output pauses at the screen's height), `"off"` (never pauses) or a whole number of lines from 5 to 500. The Terminal tab's rail card has a **Paging** control that saves it, and the setting applies to the next Terminal; typing `paging off`, `paging auto` (`paging on` means the same) or `paging 20` in a Terminal changes that one only.

The second key is `claude.remote_control` (`t-9c10`): `true` starts the project's Claude sessions that canon starts or resumes (sprint and scratch, from the Cockpit or the desktop app) with `claude --remote-control <ticket id>`, so the Claude Code app lists them by ticket id and you can reach them away from the computer without typing `/rc`. It is off by default, applies to the next session, and affects only Claude (pi, Copilot and Codex keep their own arguments). Turn it on in the desktop app's **Settings › Project › Config**; a project with it on shows a remote icon with pulsing signal waves next to its name in the sidebar (still under reduced-motion settings), so it is evident at a glance; each change writes a `setting.changed` event, and each session that starts with it writes a `session.remote_control` event. It is an exposure switch, so a repo's own files do not turn it on: a value in the shared `.canon/settings.json` is ignored with a warning, and so is a `.canon/settings.local.json` that git tracks, or that cannot be verified because `.canon` is a symlink or git would not answer (the daemon says so on stderr and the event's state is `refused-tracked` or `refused-unknown`). A folder that is not a git repository has nothing to track and is honored. A folder Claude does not trust yet stops at Claude's trust prompt before Remote Control starts, and it needs a Claude Code version and plan that have Remote Control. The `on` event means canon passed the flag, not that Claude accepted it: canon reads Claude's own transcript, writes `accepted` or `not-accepted` (once per session), shows a notice on a refused session and turns the sidebar icon amber (`t-94ca`; a Team or Enterprise organization can disable Remote Control).

The fresh-session keys (`t-1a63`) cut the cost of a long sprint: every call re-reads the whole conversation, and a close or a build does not need the earlier steps' history. They are on the same Config page, for each project, and affect only Claude Code sessions started by the Cockpit or the desktop app:

| Key | Default | On the page |
|---|---|---|
| `claude.fresh_close` | `true` | Start large closes in a fresh Claude session |
| `claude.fresh_build` | `false` | Start large builds in a fresh Claude session |
| `claude.fresh_min_tokens` | `150000` | Start fresh when the session holds at least (150000, 250000, 350000 or 600000) |

When the close begins (`sprint pre-gate-check`) or the plan is first approved (`sprint approve`) in a session holding at least that many tokens, `sprint` tells the agent to record its unwritten decisions in `plan.md` and end its turn. At the next rest the Cockpit types `/clear`, the stage's `/model`, then `sprint continue <id>`, so the work goes on from the ticket files; it adds about a minute. With both switches off nothing is cleared, whatever the limit says. It does not clear while a background task runs, or once a prompt was sent (a background task's notice is not one) or the ticket has moved on; a plain-text question asked in that same turn is not detected. If Claude Code does not answer `/clear` within 10 seconds the session turns Needs you. A change applies to the next session, a value in the shared `.canon/settings.json` is ignored with a warning, and each outcome is a `session.fresh` event. After any `/clear`, typed by you or by the Cockpit, a later resume opens the new conversation.

If the agent keeps going instead of ending its turn, `sprint` (Claude Code in the Cockpit only) refuses the commands that move the sprint on, such as `close`, `gate-prompt`, `wrapup-start`, `evidence` and `complete`, and says to end the turn; the other commands, `sprint continue` and the read-only ones among them, still run. The refusal ends at the next typed prompt, which includes the one the Cockpit types, or once the sprint has moved past the ask; a background task's notice does not end it. `sprint` also warns, once per case, when Build or Close runs on another model than the one picked, and blocks nothing. `sprint rules` lists both rules, `sprint rules <ticket-id>` shows their state and when each last fired, and both show on the Sprint progress card and in `sprint recent`. Scripts run directly, such as `tools/evidence.sh`, are not checked.

## Admin › Logging — the activity log

The Cockpit's **Admin › Logging** tab (`t-1bd5`) is where you check and control the activity log canon keeps in `~/.canon/events` (see [plugins.md](plugins.md) for its format). The log is always on: Factory's "Last synced" and the sprint progress card read it. It never records terminal content or prompts, is stored only on this computer, and is never sent anywhere. The tab shows the real folder and what is in it, and offers:

- **Keep for** (`log.retention_days`): 30 days (the default), 90 days or 1 year. Choosing a shorter time than the log already holds asks first and says how many days will go; Cancel changes nothing. Nothing is removed at that moment: the next maintenance (the first event of a day, or the hourly run while the daemon is up) does it. Each change writes a `setting.changed` event and is saved to `~/.canon/settings.json`.
- **Compress files older than 7 days** (`log.compress`): on by default; sealed old days become `.jsonl.gz`. Verify and Export read them either way.
- **Show in folder**, **Export** (one `.jsonl` file: every day, oldest first, up to 256 MB; a project path under your home folder is written with `~` for that folder, and the files on disk stay exact. Each event also names the computer that wrote it (its hostname, which often contains your account name), and Export keeps that name: read an export before you share it) and **Verify**, which checks each closed day against its seal (the same as `canon log verify`). A seal shows a day was not changed after it was sealed; it does not show who wrote it.
- **Delete…**, after a confirm: removes every day, the seal file and `emit-errors.log` from this computer, and the new log starts with a `log.deleted` note. It cannot be undone.

The routes are `GET /api/admin/logging` (and `/verify`, `/export`) and `POST /api/admin/logging` (and `/delete`, `/reveal`). Every write needs a loopback `Origin` header, so a script without one is refused. The history itself (who did what, by project and ticket) gets its own viewer with the Tower page (`t-7c6c`).

## Tags

A ticket can carry up to eight **tags** (`t-37e8`), stored as one frontmatter line, `tags: security,nodejs`. Pick them from the **Tags** dropdown in the New Ticket dialog, or from the **Tags** item in the ticket window's header (a closed ticket shows them read-only); `tkt create --tags a,b` and `tkt tags <id> [a,b]` do the same from the terminal. The dropdown, sorted A to Z, starts with Enterprise, GitHub, Security, NodeJs, Go, Logging, Events, Tracing, Board, Cockpit, CLI, Windows, Installer, Docs, Tests, Release, Performance, Cloud, Skills, CI and Now (the tag the board's NOW lane reads); **Add tag…** saves a new one to the project's own list, `.tickets/tags.json`. A tag is lowercase letters, digits and dashes (up to 24 characters); what you type is trimmed, lowercased and its inner spaces become dashes, and it is shown in Title Case. Cards show three chips and `+n` for the rest. In the search box, `tag:github` (any case) finds the tickets with that tag; from three characters on the text only has to be part of a tag, so `tag:git` finds `github` (shorter text must be the whole tag, so `tag:go` does not find `golang`). A plain word such as `github` also matches a ticket's tags. A tag that is not valid is refused, never rewritten. The routes are `GET`/`POST /api/tags` and `POST /api/ticket/<id>/tags`. A board started before tags existed says so in the dropdown: restart it (`canon`).

## Logbook — a project's Handoff, Learnings, Promoted rules and Decisions

The **Logbook** button (a notepad icon, right after **+ New** in the board header) opens a read-only window over the project's own `HANDOFF.md`, `LEARNINGS.md`, `PROMOTED.md` and `DECISIONS.md`; the Projects card has a **Logbook** row that opens the same window in that project's tab. **Handoff** shows the sections of `HANDOFF.md` between its markers as cards (Current Focus first), and, above them, **Recent activity** (`t-eecb`): the lines canon itself writes from the activity log at plan approval, sprint close and merge, read-only, shown only when there are some. An empty section reads *Empty.*; the board's left rail shows *No HANDOFF.md Current Focus found.* for an empty Current Focus. `sprint complete` prints one non-blocking line when Current Focus is empty, or when the narrative is byte-for-byte what it was when the plan was approved (`sprint approve` records a checksum), naming the wrapup step that refreshes it. **Learnings** lists only the rows still waiting for review (UNPROMOTED), with their count as a badge; a ticket id opens that ticket, and promoted or dismissed rows are hidden (they stay in `LEARNINGS.md` and its archive). **Promoted** shows the entries between the `canon:promoted` markers of `PROMOTED.md` (the rules every session loads), each with its linked ticket id, and "N of 60 lines" against the advisory cap (amber over 60); a project with no `PROMOTED.md` (canon itself) lists the `LEARNINGS.md` and `LEARNINGS-archive.md` rows marked `promoted → <file>`, each with its file. **Decisions** shows `DECISIONS.md` as markdown, newest first, whether it is a table of dated rows, dated `## ` sections, or both (sections added after a table); a long file shows its newest 150 and says how many it has in all ("Showing the newest 150 of N decisions"). The files stay the source: nothing here edits them, runs a skill or starts an agent. Their text is shown as text (an image reference in them is not loaded), and a missing, unreadable, symlinked or over-4 MB file says so. The window moves by its title bar and resizes from either top-left or bottom-right corner, like the ticket dialog, and opens at its default place and size each time. In a git worktree it reads that worktree's copy. The window reads `GET /api/logbook`. The **Learnings** tab carries an amber count of the rows still to review, and the **Promoted** tab a neutral count of what it lists (the entries of `PROMOTED.md`, else the promoted rows with a destination in `LEARNINGS.md` and its archive); each is hidden at 0, while the Logbook loads and when it cannot be read.

## Create Tickets from the Board

![New ticket modal](../meta/screenshots/new-ticket.png)

`+ New` (or the prefix `ctrl+.` then `T` in the Cockpit; in the desktop app it opens New task, whose unsent draft stays a `New task` tab in its project's frame strip until Start or the tab's ×) opens a form pre-filled with the intent skeleton: `## Problem`, `## Outcome`, `## Constraints` and `## Open questions` (a bug also gets `## Expected` and `## Actual`), each followed by a one-line `<!-- … -->` hint: the form's text box shows the hints as prompts, and once the ticket is saved the board's Description view hides them; `tkt create` without `-d` writes the same, and at sprint start the plan answers or carries forward each open question (t-b0c9). The screenshot above predates it. The title suggests a type automatically — feature, task, bug, chore, or epic — while leaving type, priority, and description editable before `Create`. The ticket lands in `.tickets/<id>/ticket.md`, immediately visible to your agent.

A ticket can also carry maintenance skills via `tkt create --skills a,b` (or by hand-setting `skills: <csv>` in `ticket.md`'s frontmatter); `sprint start` on that ticket runs each selected skill as the sprint's work. The close tier follows what actually changed — a run whose output is only reports/`.md` takes the light close, while a `dead-code-cleanup` that deletes code is a normal-tier close with the binding evaluator; the "maintenance" label never skips the evaluator. For a quick, ticket-free check, run the skill yourself in an interactive session (`/context-check`, `/context-doctor`, `/dead-code-cleanup`, `/promote-learnings`). The board no longer runs these headlessly (Upkeep was removed in t-0e8b; see that release's security note on https://github.com/sunitghub/canon-skills/releases).

## Ticket Completeness

![Ticket completeness checker](../meta/screenshots/ticket-completeness.png)

Every card shows a readiness indicator:

- **● ready** (green) — Acceptance and Plan both present; Acceptance has real items under `## Criteria` and `## Test Plan` with no unchecked box anywhere in `acceptance.md` (including `## QA`'s "Tested locally"), Plan has real notes under `## Approach`, and `plan.md ## Sign-off` has a checked approval item.
- **● unchecked items** (red) — Acceptance has real items under `## Criteria`/`## Test Plan`, but at least one box anywhere in the doc (including `## QA`) is still unchecked. This mirrors the CLI's `_gate_no_unchecked` close gate exactly.
- **● incomplete** (red) — Acceptance doc exists but the `## Criteria` or `## Test Plan` section has no checklist items. This mirrors a CLI-enforced `sprint complete` close gate. Opening the Acceptance tab shows an inline warning naming the empty sections.
- **● plan incomplete** (red) — Plan exists but `## Approach` is empty or still contains the template placeholder. This is board-surfaced early warning; the CLI also blocks close if `## Approach` has no real content. A short real approach is enough; Decisions can stay empty for simple work.
- **● needs acc / needs plan / needs signoff** (amber) — the next doc or approval item to add.

Click or hover the indicator for a checklist popover. Acceptance and Sign-off readiness mirror CLI close gates; Plan readiness is an early board signal so untouched templates show up while you're working. The board never judges whether a checked item is true — that remains agent-required verification and evaluator review.

## Drag to Update Status

![Drag and drop ticket](../meta/screenshots/drag-drop.png)

Drag any ticket card between columns to update its status. The board enforces two gates: dragging to **Done** is blocked if any acceptance criteria checkbox is unchecked (a toast explains why); dragging to **In Progress** without an acceptance doc shows an amber warning but allows the move. All other drags apply immediately.

## NOW lane and hiding lanes

Tag a ticket `now` (the card's **Tags** menu, or `tkt tags <id> now`) and a **NOW** lane appears first on the board (`t-0447`); with no open `now` ticket there is no NOW lane. NOW is the up-next lane (`t-f8a8`): it holds only open `now` tickets, newest first, in no other lane. Once one is started it shows in **In Progress**, once closed in **Done**, and a cancelled one in **Discarded**, like any ticket; a ticket out on GitHub or running in a worktree counts as started. Canon never adds or clears the `now` tag, so the tag stays on the ticket. Cards keep their actions; dragging a NOW card onto In Progress, Done or Discarded changes its status as usual (the Done gate included) and moves it there.

Each lane header has an eye button (**Hide Open**, ...). It folds the lane to a thin vertical strip with its name and count; click the strip (**Show Open**) to bring it back. Every hidden lane folds into one thin lane at the right end of the board, its strips stacked top to bottom, so it stays at the board's right edge however few lanes show. The choice is kept per project in this browser (hiding a lane in one project's board leaves the others alone), like the theme, and never changes a ticket. At least one lane always stays shown, so the last one's eye is disabled. `GET /api/tickets` carries `tags`.

## Attach Docs to a Ticket

![New doc dialog](../meta/screenshots/new-doc.png)

Click `+ New doc` on any ticket to attach a structured document. Two docs cover the full sprint:

| Doc | Add when | Use it to |
|---|---|---|
| **Acceptance** | First | `## Criteria` and `## Test Plan` sections both need checklist items — `sprint complete` blocks without them |
| **Plan** | After acceptance | Capture the approach and record decisions as you build — readable by future agents |

Sprint docs land in `.tickets/<id>/` as markdown files and are read automatically by your agent after sprint start. Templates include comments that mark which headings and ticket ID lines should stay unchanged, and the editor toolbar inserts common Markdown such as checkboxes, bullets, numbered items, headings, inline code, and toggle blocks at the cursor.

Once both Acceptance and Plan exist, `+ New doc` is hidden. Other workflow outputs are handled by the agent or by repo-local context files; they are not extra sprint docs to create from the board.

## How Sprint Works

One workflow command drives the lifecycle. The CLI handles deterministic state; the agent chooses the lightest tier that protects the work — trivial changes skip sprint, a `bugfix` (single logic file plus its covering test) runs eval-only (binding evaluator kept, advisory reviewer skipped), normal changes get a brief ticket/acceptance/plan path, and high-risk changes run the full planning pipeline. The [flowchart on the README](../README.md#how-a-sprint-works) shows the lifecycle, and [The Two Commands](how-it-works.md#the-two-commands) describes the start and complete flows.

Enforcement layers:

- **CLI-enforced:** ticket state, one active sprint, required sprint files, required checklist items, unchecked boxes, `summary.md`, `## Wrapup Gates`, plan Approach content, plan `## Sign-off` (present and approved), the visual-embed check (any mockup/visual filename referenced in `plan.md`/`acceptance.md` must resolve to a real embed whose target file was copied into the ticket's `visuals/`), the evaluator run-id field being present, and the eval verdict being `pass` (not just present — the verdict line must be `pass:`, and any criterion graded `partial` or `not-run` forces that line to `fail:`, so a non-`pass:` verdict blocks; there is no separate `partial:`/`not-run:` verdict line).
- **Agent-required:** tier classification, orientation, gray-area resolution, impact analysis, wrapup review/audit steps, test judgment, acceptance judgment, and invoking clean-context eval.
- **Board-surfaced:** readiness indicators, inline warnings, ticket docs, commit/ticket context, and early visibility before the close gate runs.

Recommended order: create `acceptance.md` first to define Done, then `plan.md` to capture the approach and decisions. `sprint-check` suggests that order in `+ New doc`.

Only those markdown files are sprint docs the user or agent creates. The double-bordered steps in the diagrams are reference docs and skills used when the tier calls for them: `orient` reads the codebase and feeds findings into the Plan, `impact-analysis` rates risk and feeds the test plan (detailed below), and `capture` (a real skill) writes notable discoveries to `HANDOFF.md` when they appear mid-build. On `sprint complete`, `code-simplifier`, `code-reviewer`, `security-review`, and `doc-audit` are considered in order, using skip rules for steps that do not apply. Then the `reviewer` (fresh subagent, advisory) and `eval` (fresh subagent, binding) gates run — both with no implementation history — and `eval` grades each acceptance criterion against the actual code from a clean context window; any `partial` or `not-run` criterion forces the verdict to `fail` (there's no separate non-blocking `partial`/`not-run` verdict), and either blocks close. These all run as part of the `sprint` workflow; they are not separate docs to create and not commands the user has to invoke.

### Impact Analysis — five dimensions

For high-risk work, `sprint start` rates the change across five risk dimensions and writes the result to the Plan:

| Dimension | Asks |
|---|---|
| **Audience** | Who and how many does this reach — one user, a tenant, everyone, or external systems? |
| **Reversibility** | Can it be undone, or does it delete, send, or write money permanently? |
| **Blast radius** | If it fails, is the damage contained or does it corrupt shared state? |
| **Trigger paths** | How many UI paths, API callers, or jobs reach the same handler? |
| **Cascade risk** | What downstream consumers — queues, tables, external APIs — react to the change? |

Each dimension is rated HIGH, MEDIUM, or LOW. The ratings aren't advisory: **every HIGH adds required mitigation to the acceptance plan** — a rollback test for permanent operations, a handler-binding grep and server-side auth check for multiple trigger paths, a per-consumer test for cascade risk, an audit-log requirement for broad audience — and the `sprint complete` gate refuses to close while any of those items is still unchecked in `acceptance.md`. The gate checks box state, not the work behind it — the agent verifies each mitigation actually holds before checking it. Normal-tier changes record that no high-risk trigger was found and proceed with a shorter plan.

**Regression carryover.** `sprint start` also scans `.tickets/` for closed tickets that touched the same files this sprint will modify, and adds one regression test per match. Past work that passed stays passing — the test obligation rides along automatically, so a later change can't silently break behavior an earlier ticket established.

## Cockpit — start & drive an agent in the browser

Every card on the board shows **▶ Start** (OPEN) or **▶ Resume** (IN_PROGRESS) —
click it to switch the board itself into cockpit mode and launch or resume a
sprint agent without leaving the browser — no second terminal.

**Done cards (`t-f477`).** A closed card with nothing left to merge shows **View ▸** instead (a branch still to merge keeps **Check & merge**): it opens the ticket's Cockpit tab read-only, with the finished
Sprint progress card, the worktree it ran in (preselected, nothing to pick or create: "Closed: read-only."), and the agent it last
ran on in a disabled picker. Start is disabled ("Closed: read-only. Reopen the ticket to work on it."), and the daemon refuses a new
session for a closed or cancelled ticket (409); a session still running one can be reattached. The ticket's docs, Sign-off and tags
were already read-only. To work on it again, move it out of Done. The picker's "Last used" agent is read from the ticket's own
project, so a ticket from another project shows the agent it really ran on.

**Working (`t-187e`).** When you start an agent by hand in a plain terminal (`sprint start` there), the Cockpit knows nothing about it, and Resume would start a second agent on the same ticket. So the commands an agent runs (`sprint start` / `continue`, `tkt start`, `evidence.sh stamp`, `gate-snapshot.sh`, `subagent-log.sh`) write a small heartbeat, `.tickets/ACTIVE.beat` (the ticket, the time, this machine and the agent's process id when it can be found; `tkt close` and `sprint complete` remove it). While `.tickets/ACTIVE` names the ticket and the heartbeat is fresh, its card shows a **● Working** pill instead of Resume. Fresh means: the agent's process is still alive and the last command was under 4 hours ago, or, when no process could be checked (another machine, Windows, an agent canon does not recognise), the last command was under 10 minutes ago. When the agent stops, or the machine restarts, the pill goes back to Resume within a few seconds with nothing to clean up. A Cockpit session's heartbeat also names its session (`COCKPIT_SESSION`), and ending that session (End, Save & End, Kill, or the agent exiting) removes exactly that heartbeat, so the card shows Resume at once, on Windows too (t-25f1); another agent's heartbeat is never touched. Click the pill for how long ago and where; **Resume anyway** starts the Cockpit session as Resume does. A live Cockpit session still shows Open / Answer. It is a label only: it never blocks anything, and only the ticket this checkout's `ACTIVE` names can show it (an agent in another worktree keeps its own `ACTIVE`).

- **What it does:** a background daemon (`canon-go daemon`, the same program as the board, t-bdb0) owns a real
  **PTY** running an interactive `claude` session on the ticket, and serves an
  embedded terminal (xterm.js). Click **Run sprint** (or **Resume**) → the
  agent runs in-page; you type to it there. The agent keeps running if you
  close the tab and reattaches (scrollback replayed) when you reopen;
  **End session** saves and ends it, and **End without saving** in its dialog (**Just end** for a scratch session) stops it with no orphaned
  process (the board's pane has no Kill button; the standalone page keeps one, `t-1917`). The pane
  is a rounded card whose header has two rows: the agent picker, **Run sprint** (**Run agent** for a
  scratch session), the session's **Model** and stage (plan, then build after the switch), **Cache**, **LLM calls**,
  **Tool calls**, **Subagents** and the font size; then the session's folder on its own line (`t-45b1`); the top bar keeps Back,
  the id or SCRATCH tag, the tab pills and **End session**, and shows a **Needs you**
  chip only when the agent is waiting on you. The state itself is in the Agents list. A reopened tab only
  reattaches once you press **Run sprint** again; until then **End session**
  can't reach the still-running agent, so it says so (and leaves the tab open)
  instead of closing as if it had ended it.
- **It is a real agent, with this project's own permissions.** The daemon execs
  `claude` with the ticket as a single prompt argument (`sprint start <id>`) —
  the same thing you would type at a terminal — so it can write files and run
  commands, and it prompts you in the embedded terminal exactly as it would in a
  real one. The daemon **never** overrides permission behavior: no
  `--permission-mode`, no bypass flag. Whatever that project is already
  configured to auto-approve, it auto-approves here too. The session starts on
  its stage's model (t-3425): the Plan model until `sprint approve` writes its
  `Approved:` line, then the Build model. Each is the ticket's own `Plan model:` /
  `Build model:` on the Sign-off line, else Admin > Model tiers' pick for that
  step and agent, passed as `--model` (Claude Code gets the registry alias; Pi gets
  none). When a session that started on the Plan model reaches the prompt after
  approval (no menu open, not waiting on you), the daemon types `/model <build>`
  once, then a line that continues the build, and records `implement.started` only once
  the session took that line (Claude Code: its `UserPromptSubmit` hook, or your own typing;
  otherwise new output). Every end of the switch is a `build.switch` event (`canon events`)
  naming the outcome and why; a line the session never took turns it Needs you (t-d2ab).
  `Gate model:` sets only the close gates. The *parse* is shared with
  `sprint-headless` (`tools/gate-model.sh`, pinned across the two runtimes by
  `tests/gate-model-parity.sh`), but the disposition on a malformed value differs
  on purpose: the daemon warns on stderr and starts on the default model, because
  a human is sitting in front of the terminal, whereas headless CI hard-fails the
  run. `session` and `default` both mean "no override".
- **"Needs you" status.** Because the agent inherits the project's permissions,
  it can end up blocked on a prompt while you're looking at another tab. The
  status dot turns red and pulses (**needs you**) as soon as that happens, and a
  tab attaching later is told the pending status too — so a reattach can't show
  green over an unanswered prompt. Typing clears it. When the agent has finished
  and sits at its prompt, the status reads **done · waiting for your next
  prompt** instead (`t-824e`): questions (`permission_prompt`, `elicitation_*`,
  `agent_needs_input`) mean needs you, `idle_prompt`/`agent_completed` mean done,
  and other notifications change nothing. A Claude session reads done from the moment its turn ends (`t-bdba`): Claude
  Code's `Stop` hook tells the daemon at once, where `idle_prompt` comes about a minute later and the row read working,
  then idle, until then. The state stays done, counted from that end, until the next prompt or your next input, or until
  output keeps coming for 3 s (another `Stop` hook made Claude go on; not judged while a background agent runs, whose
  row Claude animates). The hook
  also says how many background shells and other background tasks still run (only the counts are kept): the desktop
  sidebar shows them, and Save & End, adopt and the model switch ignore them. A turn you end with Esc sends no `Stop`
  and reads working, then idle, as before. Copilot, Pi and a Terminal are unchanged. A session started before the daemon
  was updated keeps the old timing. The daemon's `/sessions` turns this
  into one state per session — needs you, working (output or input in the last
  15 s), idle, or done — shown in the shell's Agents sidebar (one line per agent: a mark (the Claude mark in its orange for a Claude session, its agent's mark with a small pencil badge for a scratch session (the pencil alone until an agent has started, `t-f183`), the Terminal's own icon for a Terminal, canon's `>C` mark on a violet tile for Copilot CLI (`t-4358`, `t-3e06`; not GitHub's mascot, which needs GitHub's approval to use), a lettered tile for another agent such as Pi), the ticket id, the agent type, the age and a state glyph: a ring while working, a solid dot when done, a hollow dot when idle, an orange **Needs you** pill; the tooltip is the ticket's title, `t-d0ed`. As the rail narrows the description goes first, then the agent type: the default rail reads mark, id, age and state, with the description from a rail of about 280 px and the agent type from about 350 px, `t-10ac`). **Cloud (`t-761b`):** under a project's local rows a `Cloud <n>` heading lists each ticket out on GitHub, from the send until Check & merge lands it (an archived or cancelled ticket is not listed): the bare GitHub mark, the id, the age and a glyph: a hollow ring when only sent, a spinning ring while the cloud session works (a branch or an open PR), an accent **Results ready** pill (Import results is next) or **Merge ready** pill (Check & merge is next); a dim ring when GitHub could not be checked. A project with cloud rows and no local agent still shows them. A click goes to that project's board, scrolls the ticket's card into view and pulses it (twice, ended by your first click, a static outline under reduced motion); it opens no session view and starts or writes nothing, and a ticket the board does not show is named in a toast (`t-4456`). A local agent's row still opens its session. The project heading has no `+`: a scratch session starts from the Projects grid or the board's Scratch button. The rows come from the board server's read-only `GET /api/remote-agents` (its cost is in the Polling budget below); the card keeps its own stage mapping), the "N needs you"
  pill, a tab dot, the Projects cards, Admin's session table, the
  ticket cockpit's state chip and the board's cards (`t-28ec`: a state strip,
  **Answer ▸** / **Open ▸**, waiting cards first in In Progress). Colours follow
  Herdr's palette: needs you pink-red, working yellow, done teal, idle a hollow
  green ring. Copilot's needs you comes from its approval
  menu; Pi has no question signal (working/idle only). Claude Code's
  folder-trust prompt sends no notification, so it shows as idle. The signal is
  Claude Code's own `Notification` hook, handed to the session via `claude --settings <file>`
  from the daemon's state dir: **the daemon writes nothing into your project**,
  which keeps `DECISIONS.md`'s 2026-07-02 "zero Claude Code hooks in a project's
  settings" intact. The hook's callback credential lives in a `0600` curl `-K`
  config file, so it never appears in `ps`.
- **The desktop sidebar between turns (`t-bdba`):** a row with a live session shows its sprint's stage beside the id
  (Plan, Spec check, Approve plan, Build, Confirm close, Closing: the Sprint progress card's own words) whatever the
  session is doing, or a **Session open** icon when it has no open sprint or is a scratch session. Its marker is **Needs
  you**, a spinner while working (also after the turn's end while a background shell or task runs: the tooltip says how
  many), a solid dot when done, nothing when idle. The age says what it counts: "done 1m", "idle 5m", "1 shell 2m"; there
  is none while working or beside Needs you.
- **Test runs under Build in the Sprint progress card (`t-bdba`):** a test run stamped while the sprint builds
  (`sprint evidence stamp`: the board spec, the full suite, or a named run) shows under **Build** with its start time and
  a pulsing dot, then as passed, **failed** or **not finished** (stopped or refused) with the time it ended. A run stamped
  in the close shows in the close's own rows. A test run started without a stamp records nothing, so it does not show.
- **Evidence in the ticket viewer (`t-bdba`):** a ticket with files in `.tickets/<id>/evidence/` has an **Evidence** entry
  beside Machines, read only. Each test log says **Current**, **Code changed since**, **Failed** or **Not stamped**, as
  `tools/evidence.sh check` judges it (against the ticket's worktree when it has one); a check that could not run reads
  **Not checked**, with the reason. On a ticket that is done, a log whose code has changed since shows no label for that. Screenshots from every subfolder open full size, a log opens as text (the last 256 KB),
  and earlier runs (`history/`) and cloud logs (`cloud/`) are folded, with no verdict. Other files are only counted. The
  two routes, `GET /api/ticket-evidence` and `GET /api/ticket-evidence-file`, follow no link and serve only `.png`, `.gif`,
  `.jpg`, `.jpeg`, `.webp` and `.log`.
- **A deleted folder, a skill problem, and git first (`t-3ba0`):** `GET /api/projects` marks a registered project whose
  folder no longer exists (`missing`, a stat on every read, never saved). Its card shows a ! beside the path and, under it,
  *This folder no longer exists. Restore it, or deregister the project (✕).*; it reads no stats, skills or Factory for it, the
  open button (›) and Scratch are disabled, the ✕ still deregisters, and no window opens for it from any entry point
  (the card, Logbook, Factory, Skill Eval, the rail rows) or when the Cockpit restores last session's tabs. When the folder
  comes back the next load shows the card as normal. A skill problem that Refresh can fix (for example *missing link
  .claude/skills*) disables › until the card re-reads clean; a check that could not run never does, and Scratch stays
  enabled. Pressing **+ sprint**, or explicitly opening a project that is not a git repository, first asks *Turn on version
  history?* (once per session per project), because the sprint skill installs its git pre-commit hook only in a git
  repository; **Not now** goes on (a project without git is first-class) and the Register dialog says the hook is skipped.
- **Git icon on each project card (`t-8d72`):** a git icon beside the project name shows whether the folder keeps a
  version history. Hover it for the state: *Git enabled — this project keeps a version history*; *Git not enabled —
  click to turn on version history*; or *Version history needs Git, which isn't installed on this computer*, where the
  icon is disabled. Only the "not enabled" icon is clickable: it asks you to confirm, then runs `git init` with one
  commit holding only a default `.gitignore` (`POST /api/track-changes`, `t-d538`). In a project with the `sprint`, `sprint-check` or
  `ticket` skill it first runs `skills.sh git-setup` (`t-a88d`): canon's pre-commit hook goes in, so later commits get the secret scan
  and the sprint checks, and for `sprint` a `.gitattributes` joins that commit. A pre-commit hook of your own is left as it is, and
  when canon's hook is not in place a dialog says why and what to do. Nothing is uploaded and your files stay
  uncommitted until you save a first snapshot: right after Turn on, a second dialog ("Save a first snapshot of ...?") shows the file
  count, size, top folders and any file over 5 MB, then (`GET`/`POST /api/first-snapshot`, `t-a854`) runs the secret scan
  (`tools/secret-scan.sh --staged`) on the staged files. A finding saves nothing, names `path:line (rule)` and offers to add those files to
  `.gitignore`; with none, one commit `chore: first snapshot of this folder` is made. Nothing is pushed. The default `.gitignore`
  also ignores `.env`, `.env.*`, `*.pem`, `id_rsa`, `id_ed25519` and `.claude/settings.local.json`. A folder that is already a repo, or sits inside one, is refused, and a folder inside iCloud Drive,
  Dropbox, OneDrive or Google Drive gets a sync warning first. The icon is optional: a folder without git is a
  first-class project (`t-5a4b`). An agent starts there with no git step; canon records what changed from a snapshot kept
  under `~/.canon/cockpit/changes/` (never inside the project), the End dialog says how many files the session changed,
  and the ticket's **Changes** panel lists them. **Restore original** puts back only files canon holds a copy of and never
  deletes a file the agent added. Several scratch sessions can share such a folder, with a warning, because copies cannot be
  merged back.
- **Scratch sessions (`t-47f1`):** **Scratch** on a Projects card (or the **+** on
  an Agents group) starts the plain agent in that project with no
  ticket, no sprint and no gates, marked with a scribble-and-pencil icon. Its per-session state lives in the
  daemon's state dir, never in `.tickets/`. Several per project (`t-e162`): the first
  runs in the main checkout; while that is busy (any live session there), the daemon
  gives the next one its own worktree on branch `scratch/<n>` at
  `<repo>/../<name>-worktrees/scratch-<n>`, and removes worktree and branch when the
  session ends only if nothing was done in it (no uncommitted changes, no new commits).
  **Terminal** (`t-57ab`, a `>_` icon; keyboard: the prefix `ctrl+.` then `m` opens one as a pane below the tab you are on (the Board, or an open session tab; `M` puts it beside), then `x` closes the open session tab (a live Terminal asks first: Enter yes, `c` cancel; a live agent opens its End dialog; a finished tab closes at once, `t-01e9`); the `×` on a Terminal's tab and the **End Session** button ask the same question (`t-2aed`), because a Terminal starts as soon as it opens and has no agent to end first, while an agent tab's chip `×` still only hides the tab), beside Scratch on the path bar, opens a scratch-style tab that runs a restricted prompt
  instead of an agent, straight to the prompt with no Start button; when it ends (`exit` or Kill) the board closes its tab. It opens with a welcome (**Canon Console**) that lists what you can run and what needs `su`; `help` (or a lone `?`) shows it
  again, `clear` or `cls` wipes the screen and `pwd` prints the project folder. `ls` (always the long form, folders blue) and `cat` work inside the project; `ls`, `cat` and `tkt` page a screenful at a time (Enter or space for more, `q` or Ctrl-C to stop; Ctrl-C stops only the command, never the Terminal); code is coloured; `.env*` and `.git/` in any letter case, symlinks that leave the
  project, binary files and files over 1 MB are refused; control characters in a file or in `tkt`'s output are shown as symbols), read-only
  `tkt` (`current`, `ls`, `show`, `why`, `github-doctor`, `github-status`) and the nine `tkt` commands for the cloud workflow, which change a ticket or post to GitHub the way the board's own buttons do (`create`, `start`, `close`, `reopen`, `archive`, `send-issue`, `import-issue`, `open-pr`, `import-results`; each is logged as a `terminal.tkt` event naming the subcommand only), `su` and `exit`. `tkt merge-pr` (it runs the PR's code on your machine), every other `tkt` subcommand and the flags `--test` and `--body-file` still need `su`. Tab completes commands, read-only `tkt` subcommands and project paths (never `.git`, `.env*` or anything outside the project), Up and Down walk the history, and Ctrl-U and Ctrl-W edit the line. There is no shell: no pipes,
  redirects or globs. `su` asks the OS for your account password: `dscl -authonly` on macOS, `su` to your own account on Linux (both ask whatever `sudo` is set to, so a passwordless sudo is no way round it, and canon never sees the password), or, on Windows 11 24H2+ with sudo switched on in Settings, the UAC prompt (`sudo`). When the machine has no such prompt, `su` says it is unavailable and starts nothing (no typed-word fallback). Signed in as root on Linux, `su` asks root for nothing, so there it is unavailable too. The third
  failure in all closes the terminal (open it again to start over). A pass prints `Full shell on: 10:00 left, type exit to leave.` and runs your login shell for 10 minutes; the Terminal's row in the Agents list shows `su · m:ss` underneath, counting down (amber in the last 30 s, gone when the shell ends; `t-a4f8`). The banner ("Approve the OS prompt") appears only when a prompt will really appear: with sudo off, no prompt available, or an Administrator window you get just the refusal. A warning comes at 9:30,
  the shell is hung up at 10:00 and everything it started in the terminal is ended, then the restricted prompt returns; type
  `su` again for another 10 minutes. Leaving the shell with `exit` ends what it started too. `tkt send-issue <id> --launch` needs no `su` on macOS or Linux: the prompt hands it your real terminal, which `claude --cloud` requires. On Windows it is built to run with the Terminal's own console attached too, but only the `su` route is proven there, so the board's To Claude Cloud button copies the line, opens the Terminal with `su` typed and lists the steps: press Enter, approve, paste it, `exit`, close the Terminal (`t-df13`). A board button can type only a few fixed lines there (`su`, `tkt github-doctor`, `tkt send-issue <id>` with `--launch` or `--allow-unpushed`) and never presses Enter. `su`, its denials
  and its end are logged as `terminal.su_*` events (see `docs/plugins.md`). It is a convenience boundary, not a sandbox: a
  program that starts a session of its own (`setsid`, a daemon) survives the end of `su`, and a full shell can edit any file you can. Ending the Terminal tab while `su` is live can leave the shell's background jobs running, and a Terminal row reopened from the saved list comes back without its Terminal mode (open a new one).
  On Windows `su` starts Git's `bash.exe -l -i` (found the way `tkt.cmd` finds it) in the same terminal after the UAC prompt of `sudo` (the dialog may be named `sudo` or `Windows Command Processor`; **No** is the default button, so click **Yes**); it needs Windows 11 24H2+ with sudo switched on, Git for Windows installed, and canon started from a normal (not Administrator) window, because Windows sudo asks an elevated caller for nothing, so `su` refuses there (a UAC policy set to elevate without prompting makes sudo pass silently too: that is Windows' setting, not canon's to detect, so keep the default). The ten minutes end the shell and everything it started. Only the page that started a session holds its key, so no other process of yours can type into a live session through the daemon: a Windows `su` shell can't be driven from outside (`t-d5a8`). The same browser's reloads, lane switches and second windows reuse the stored key; another browser or a private window says "This session is open in another browser" and offers **End it here**. This only reduces, and does not close, the risk of an agent typing to its own prompt: any process of yours can still read the daemon's start key from its page, end a session and start a new, unelevated one it can drive (an agent allowed to run that could run `claude` itself anyway), and a process that reads your browser profile can read the stored keys. The board's path bar has a **Scratch** too. An open scratch tab shows on the Agents
  rail as *not started* until its agent runs (`t-f553`). Click the scratch title to name it
  (`t-f553`); the rail, Admin and notifications show that name. **Promote to ticket**
  asks the agent to run `tkt create` with a summary of the session (you approve the
  command) and print `CANON_TICKET: <id>`; **Continue as <id>** then hands the
  conversation, agent and directory to that ticket (a scratch worktree carries over), ends
  the scratch session and opens the ticket, whose Start resumes the same Claude
  conversation with `sprint start <id>` (Copilot/Pi keep the directory but start fresh).
  Adopt takes only a new ticket (status open, no saved session), so a wrong id in the
  agent's output can't take over another ticket. When the scratch agent runs `sprint start <id>`
  itself (`t-5eb5`), the tab offers the same **Continue as <id>** within a few seconds: `sprint start`
  records the scratch session on its `sprint.started` event, and only a ticket this session started
  (in this project, after the session began, with no saved conversation and no other live session) is
  taken. Continue waits for the agent's turn to end ("The agent is still working"), since it ends the
  scratch session; the ticket then resumes the same conversation with nothing typed, the sprint already
  running. The resume needs a saved transcript: a
  daemon launched from inside a Claude Code session inherits `CLAUDECODE`/`CLAUDE_CODE_*`,
  which stops the spawned `claude` from saving one — start the board from a plain shell.
  End asks **Save this session as a ticket?** — Save runs the same promote and ends
  without opening the ticket; **Just end** ends it. End guard (`t-86fe`): when the session
  has changed files (or worktree commits), End lists them and offers **Save as ticket, then
  end**, **Keep changes, end**, or **Discard changes, end** (a second click confirms; it
  stops the agent, then undoes tracked edits and deletes untracked files — ignored files
  stay; offered only if the checkout was clean when the session started). Whatever a
  scratch session leaves behind — on End, Save & End or Kill, even with changes — is noted
  in the main checkout's `HANDOFF.md` under `## Scratch` (after canon's managed block;
  nothing else in the file changes). Ending never discards or commits.
- **Sessions interrupted by a daemon restart (`t-d9e6`):** the daemon keeps a small
  `sessions.json` of its live sessions in its state dir (0600; id, project, directory,
  agent — no tokens, no terminal content). A session that ends on purpose (Save & End,
  Kill, End, idle end) or whose agent exits leaves it; a daemon stop (Admin Stop/Restart,
  the stale-daemon replace) or crash doesn't. On the next start those become
  `interrupted.json` (7-day expiry), and the Canon Cockpit shell shows a banner — "N
  sessions were running when the daemon stopped" — with **Resume** / **Dismiss** each and
  **Resume all**. Resume opens that project's tab on the ticket, ready to resume the same
  conversation and directory with one click; nothing starts by itself. A ticket that is
  gone or closed, a directory that is gone, or a scratch session shows why it can't be
  resumed. The board reads and dismisses these via `/api/cockpit-interrupted*` — files
  only, never the daemon token. `canon wait` (the ticket's Part 2) is `t-180d`.
- **Why a daemon:** the `sprint-check` board server is ephemeral and stdlib-only,
  and Go's stdlib has no PTY/WebSocket. The daemon is an isolated Go module
  (canon's one third-party-dep binary — see `DECISIONS.md` 2026-08-23); the board
  server stays pure stdlib.
- **Security:** binds **127.0.0.1 only**; every request checks loopback Host/Origin;
  on Linux the board and the daemon also refuse any connection another OS user opened
  (owner looked up in `/proc/net/tcp`, failing closed; not yet on macOS/Windows, t-68ae);
  the state folder (`$XDG_RUNTIME_DIR/canon-cockpit`, else the user cache dir) must be
  yours with mode 0700, or the cockpit refuses to start;
  a boot token gates session start and `/end-session` (Save & End / Kill, sent only by
  the daemon's own `/relay` page) and a per-session token gates stream/input/kill;
  ticket ids are validated `^t-[a-z0-9]{4}$` and exec'd as an argv slice (never a
  shell); tokens travel via a `0600` state file, never argv. Transport is stdlib
  **SSE (output) + POST (input)** — no WebSocket.
- **Restricted GitHub access (`t-393e`, opt-in, macOS, Claude sessions):** by default a
  Cockpit agent has your whole GitHub account, through your saved `gh` login, your git
  credential helpers (Keychain, or a plain-text `~/.git-credentials` from `store`) and
  your SSH key. `canon github on` (in the project, or `canon github on <dir>`; in a worktree it
  records the main checkout) adds the project to `github.restricted_projects` in
  `~/.canon/settings.json`. That file is install-wide, so a cloned repo cannot switch it on or off.
  A new Claude session in that project then gets:
  - an empty `GH_CONFIG_DIR` and a `GH_TOKEN` that is always set (the project's token, or the
    placeholder `canon-no-token`): an empty config folder alone does not stop `gh`, which still
    finds a Keychain login;
  - no inherited `GH_TOKEN`/`GITHUB_TOKEN`, `SSH_AUTH_SOCK`, askpass or command-line git config;
  - an empty `credential.helper`, `core.askPass` and `http.extraheader` (plus its
    `https://github.com/` form) in the session's git config, which drops the system, global
    and repo helpers. Your `~/.gitconfig` is still read, so `user.name` works;
  - SSH refused with a `canon:` message;
  - as the one way in, the project's own token from Keychain (service `canon-github`,
    account the project folder), used by `gh` as `GH_TOKEN` and by git for `https://github.com`.
  The daemon picks the token by the project folder, never by `origin`, so editing the remote
  cannot select another project's token. The session's first line says
  `[canon] GitHub: …` (token in use, none stored, or why the lookup failed), and the activity
  log gets a `session.github` event with that state, never the token. With no token the
  session still starts, with GitHub refused. If `settings.json` cannot be read, every Claude
  session is restricted until you fix it. `canon github status` shows on or off, whether a token
  is stored, and the line that stores one (`security add-generic-password -U -s canon-github -a
  '<project>' -w`, which prompts for the token). Use one fine-grained token that covers every
  repository the project pushes to (canon's own `origin` and `public` are two repositories).
  `canon github off` restores the old behavior for new sessions; restart a running one.
  **What it does not do:** this is not containment. An agent with Bash runs as you, so it can
  still unset these variables, read `~/.git-credentials` or query Keychain. Removing what you
  saved is yours to do, and canon never changes it:
  `git config --unset credential.helper` in each repo that uses `store`;
  delete `~/.git-credentials`; `gh auth logout`; and a passphrase on `~/.ssh/id_*`.
  A credential written into git config itself is not reset either: a token inside a
  `url.<base>.insteadOf` URL, or an `http.<url>.extraheader` scoped to a path under
  `https://github.com/`, or a `github.com` entry in `~/.netrc` (git's HTTP layer reads it). Remove those yourself.
  pi, Copilot and the Terminal sessions, Windows (Credential Manager) and a board switch are not covered yet.
  A moved project folder no longer matches, so it shows `off` until you run `on` again.
- **Platforms:** macOS/Linux and Windows (ConPTY). Runtime-verified on macOS,
  and with interactive `claude` on a Windows 11 VM (2026-09-24). ConPTY keeps
  the output pipe open after the agent exits, so the daemon closes the PTY
  itself once the process has exited (after up to 2s for the last output to
  drain); without that an exited agent stayed "running" (`t-b999`).
- **Prerequisite:** `claude` must be on `PATH`. If it isn't, Start fails with the
  exec error surfaced in the terminal rather than hanging.
- **Cockpit mode:** the kanban lanes collapse to a left ticket rail and an
  embedded terminal takes the center. The board never owns
  a PTY — it discovers a running daemon via `daemon.json`, or
  launches one on demand (itself, as `canon-go daemon -addr 127.0.0.1:0`) (`/api/cockpit` in `tools/canon-go/internal/board/main.go`),
  with no secret ever passed via argv. **Esc / "← Board"** returns to the
  kanban view; only one sprint may be active at a time, so Start is disabled
  on other cards while a session is live. The rail can collapse to a 44px icon
  strip to maximize the terminal; the app-under-test preview slot is present
  but collapsed (richness is follow-up work, `t-b19b`).
- **Rail accordion:** the ticket rail shows **Acceptance** and **Test
  Plan** as independent, collapsible accordion sections (both start collapsed).
  Both are **view-only** — no click-to-toggle, no write path to
  `acceptance.md` — so a human watching the agent work can't inadvertently
  check a box that isn't actually verified. The rail **polls** every 5s while
  the cockpit is open, so edits the running agent (or anyone else) makes to
  `acceptance.md` show up without closing/reopening the cockpit.
- **Sprint progress (`t-5ef8`):** under **WORKTREE**, the rail's **SPRINT PROGRESS** card shows where the ticket's sprint is: the
  steps of the project's pipeline (Start, Plan, Spec check, Approve plan, Build, the gates, Move to Done), each with its Step, Gate, Agent or
  You tag. Plan turns green once the plan is written, and Spec check stays current until the check finishes when `sprint approve` needs it
  (`t-fdab`). Under one **Closing** parent (`t-7163`) sit **Confirm close** (the card's own row: current from `sprint ask-close` until your
  answer), then the gates in two groups, in the pipeline's order (`t-e7f6`): **Wrapup gates** (the ones before the Reviewer) and
  **Final checks** (the Reviewer to the full-suite stamp; a full board spec stamped in the close adds a **Board spec** row), and last
  **Move to Done**, which runs while `sprint complete` does. From your yes until Done, Closing itself is active: its dot pulses while the session works between steps and is steady when it is not working (`t-9cc4`). Each group shows *n of m* done, its worst step's state and its start–end
  time. The card's first line names the run's Model tiers preset and pipeline template, e.g. *Economy · canon's default* (a pipeline that matches no template, or one changed since the sprint started, reads *Custom pipeline*). Steps already passed have a green dot; the current step's dot pulses in its colour and its
  name is bold, with no box (`t-985c`); hover it for the status ("Reviewer: Running · attempt 2 · started 10:30 AM", "Waiting on
  you: record your manual check"). Its colour says what is happening: blue while you or the agent work in the session, amber while
  a gate agent runs, red when it waits on you (the plan to approve, the close to confirm, a refused close, your manual check, a Build switch whose
  "continue" line did not land, a session that needs you; red pulses more slowly), green once closed, grey before the sprint
  starts; no pulse when your system asks for reduced motion. Each step that has started shows its start time on the right, with the
  date in front when it was another day (*11/25 6:48 PM*; hover for the full date). A gate shows the model it runs on from its
  start by its plain name (*Opus*) and, once finished, the version its transcript names (*Opus 5.5*); Move to Done shows the session's
  (*Session: Sonnet 5.5*). A row never borrows a version from another row (`t-9cc4`). A Manual
  ticket strikes through the steps its option skips. The card moves to the close when `sprint pre-gate-check` first runs.
  A closing gate reads running from `sprint wrapup-start <id> <gate>`; two at once both do (t-bdba).
  A step is ticked only by its own finishing event (t-bcc1; inline gates by `sprint wrapup-row`); it may read *skipped*, *not run*
  or *run N*. A step the plan's Tier decides (Spec check, Reviewer) reads *Off* on a sprint that is not high-risk, unless the project runs it
  on every sprint, and *high-risk only* before the plan has a Tier (*Skipped* when the ticket's own option already skips it); a step the pipeline has switched off but the ticket ran anyway is not drawn Off. While the sprint is open,
  **fast-evidence** and **test-stamp** are green only when `tools/evidence.sh check` accepts their log now. A log that is not current
  (stamped before the last change, or not a run that step accepts) leaves the row empty, and a check that gave
  no answer does too; hover the row for which. A full-suite run made for another step says so under the row: *served by fast
  evidence*, *served by test stamp* or *served by an earlier stamp*. The card asks for the check when the ticket's events change and
  about once a minute, so an edit that logs nothing shows within a minute. The card is read-only: its steps come only from the public API (`/api/v1/pipeline`,
  `/api/v1/sprint/<id>`, `/api/v1/events`), so another tool can draw the same card (the stamp rows' verdicts come from the board's
  own `/api/ticket-evidence`, and the first line's names from `/api/admin/model-tiers/options` and `/api/pipeline`, left out when either
  cannot be read), and when one of them cannot be read it says
  *Sprint progress unavailable*. It replaced the rail's STATUS box (the HANDOFF.md text): that text is in **Logbook › Handoff**.
- **The activity log over HTTP:** `GET /api/v1/events?limit=N` (1 to 500, default 100) gives the project's newest events, oldest
  first, and a `cursor` to subscribe from. With `ticket=<id>` it gives that ticket's newest sprint run instead, from its newest
  `sprint.started` on (all its events when no start is found) and without `test.*`, so other tickets and test runs never push its events out; `limit` then keeps the newest N
  of those. `run_start` says what was found: `served` (the start is in the reply), `cut` (the limit was reached without it), `none`
  (every readable day was read and there is no start), `unreadable` (an older day could not be read; the newer events are still
  served), `""` when no `ticket` was given. `log_from` is the date of the oldest day in the log (`""` with no log), so a run older
  than that is not recorded. A malformed `ticket` is 400 `bad ticket id`. On every `/api/v1` route a query that cannot be parsed
  (a bad `%` escape, a `;`) is 400 `bad query`, never answered as if that part was not given. When the log folder exists but cannot
  be listed, the events, sprint and week routes answer 500 `cannot read the event log`. A `.gz` day over 256 MiB counts as unreadable
  to the events routes: `/events` is 500 when it reaches one (with `ticket`, an older one gives `unreadable`) and a stream ends
  there. `/api/v1/sprint` and `/api/v1/week` still count what they read of an over-cap or corrupt day.
- **Several sessions, several agents:** one project can run more than one session at a time, and each session picks its
  own agent (Claude Code, Pi or Copilot CLI) — for example Claude Code on one ticket while Pi takes another. The Agents
  rail groups them by project and shows each one's state and agent. Give each ticket its own worktree (next bullet)
  so two sessions don't edit the same checkout.
- **Worktree picker (`t-cd06`):** the rail's **WORKTREE** accordion lets a
  sprint start inside a fresh or existing git worktree instead of always the
  main checkout — rows for **Main checkout (current)**, every real entry from
  `git worktree list --porcelain` (no cockpit-owned registry), and **+ New**
  (creates a sibling `<repo>-worktrees/<branch>` checkout via `git worktree
  add`, nebula's own convention). When there's a real choice, a fresh OPEN start
  gates the terminal — the daemon's own Start control — behind an explicit row pick.
  Main is preselected instead when it's the only worktree; a
  project that isn't a git repo has no WORKTREE section and no gate (`t-19d1`). An
  open ticket already in progress in a worktree shows in **IN PROGRESS** with
  **Resume**, which preselects that worktree. A ticket closing in its `land/<id>` worktree (Continue here) opens in it
  the same way, unless a saved worktree or a pick of yours says otherwise (`t-8be9`). The worktree
  choice is made here, not in **New Ticket** (`t-fe82`): nothing is created until you click
  **+ New** (which asks to confirm); the default `sprint/<id>` suggestion stays inert
  until you do. A ticket file that still carries an old `worktree_preference` line is
  loaded as before and the line is ignored. Resume doesn't
  need to re-ask, since the daemon persists the resolved cwd per ticket
  (`.tickets/<id>/.cockpit-cwd`) and reuses it automatically (falling back to
  re-resolving if that worktree was since deleted). A `.worktreeinclude`
  file at the project root (same convention as Claude Code's/Codex's own) copies
  matching gitignored files (e.g. `.env`) into a freshly created worktree. A git
  worktree only carries **committed** files, so when the ticket's own docs aren't
  committed yet (projects that track `.tickets/`), the rail says so under **+ New**,
  and **+ New** offers to commit them first (`t-d254`). The dialog lists the files
  by group: the ticket's docs are required, `.tickets/.gitignore` is recommended,
  session logs like `cockpit-sessions.md` are optional, and any other uncommitted
  files are listed but never included. It commits only the checked paths on the
  main checkout with a fixed `chore: add ticket <id>` message; anything you had
  staged stays staged. Undo with `git reset --soft HEAD~1`. The picker only offers worktrees this ticket can use (`t-2241`): Main, its own, and
  free ones. Any other worktree is collapsed under "N worktrees unavailable" with its
  reason: *in progress* (bound to an active ticket),
  *uncommitted changes*, *branch not merged*, or *folder missing* (run `git worktree prune`). Once the
  ticket's own worktree is selected, the rail shows just that row plus **Change worktree**.
  The card/modal divergence note says "uncommitted changes in worktree" rather than
  "branch merged" when the worktree has unsaved work. No timer ends a session (`t-deff`):
  an idle one, in a worktree or the main checkout, keeps running until you end it (End,
  Save & End or Kill), so one waiting on its own long command is never cut off.
- **Check & merge for a worktree ticket (`t-2906`):** once a sprint run in a worktree closes, its card shows the
  same **Check & merge** a ticket out on GitHub gets, with the same dialog: the checks that run none of the branch's
  code, then **Run tests & merge** (or **Merge (no tests)** when the project has no `scripts/test.sh`), progress with
  **Stop**, then **Merged** or **Not merged** and why. It runs `tkt merge <id>`, which refuses, changing nothing, when the
  evaluator did not pass on the branch's head (late docs after it are allowed: the ticket's folder, LEARNINGS.md and, since
  0.60.2 (`t-2a95`), the HANDOFF.md and DECISIONS.md the close itself writes, committed or not; a merge from GitHub still
  takes only the first two, plus DECISIONS.md rows that only add lines naming the ticket, `t-7d84`), the worktree has other uncommitted changes, the
  branch is already in main, or the merge conflicts (the files are named, and the way out: merge main into the branch in
  the worktree, reopen, close again). Since 0.45.0 (`t-e1a2`) the branch merges into the project's **default branch**
  (origin/HEAD, else `main` or `master`), whatever branch the main checkout is on: the report says `merge: into main`, and
  with the checkout on another branch `merging into main by ref, the checkout stays on <other>`, so nothing is switched
  or stashed; a default branch checked out in another worktree is refused. The dialog's title and button name the target
  (**Run tests & merge into main**). After **Merged**, **Finish…** walks two steps, each its own dialog and button:
  **Push main** (the dialog first reads origin's branch, so the commits it lists are what a push would really send, and a push origin already had says so; a normal push, never forced, only that branch; when origin's branch has commits main lacks, such as a cloud PR merged meanwhile, the dialog lists them and the push first merges origin's into main, under the conflict rules below) and **Reset the worktree**
  (`tkt worktree-reset`, run in the worktree's folder; it refuses uncommitted work). Until both are done the card shows
  **Finish** (and a small **dismiss** if you push and reset yourself). The same steps are `tkt finish <id> --check`,
  `--push --yes`, `--reset --yes` and `--dismiss` in a terminal. The tests run on main + branch in a scratch copy, never in
  your checkouts; the merge is then one `Merge branch '<branch>'` commit holding exactly the tested files, and main moves to it under the same rules
  as a PR's update of local main: canon's own files are set aside, any other file you edited that the merge changes stops
  it with nothing changed (a merge by ref touches no file of the checkout). Then push and reset with `tkt finish`.
  The ticket gets `merged: <sha>`, the activity log a `branch.merged` event, and `HANDOFF.md` a Recent activity line. Two tickets closed in different checkouts always collide in `LEARNINGS.md` (each close appends a row and rewrites the `last run`
  line), and in `HANDOFF.md`'s Recent activity block and `## Scratch` entries: when those are the only conflicts (t-dde9: a person's `HANDOFF.md` text that both sides changed still refuses), the merge resolves it in the scratch copy (both sides' rows, newest first, an identical row once, the newest stamp), runs the tests on the
  resolved files and lands exactly that tree, saying so; a conflict in any other file still stops it with the files named and nothing changed (`t-27bc`).
  That record is left uncommitted in the main checkout, so **Push** first commits exactly canon's own files for the ticket (`ticket.md`, `cockpit-sessions.md`, and `HANDOFF.md` only when its whole change is the generated Recent activity block)
  as `chore: record merge of <id>`, then pushes; any file you edited stays as it is and is named. A closed ticket's session tab says it can be closed once no session is running, and an End on a tab whose session is already gone finishes at once instead of waiting out the 90 s fallback.
- **Save & End / Kill (`t-3c9a`; `t-deff` renamed Reap now):** end a session you aren't attached to. Right-click an
  Agents row (or Shift+F10 on it) for **Open / Save & End / Kill…**, or press the prefix
  then **t** for the menu of the active tab's agent; Admin's session rows have the same
  two buttons next to Open. With **Save & End**
  a ticket session is asked to save, then ends; a scratch session's leftovers are noted
  in `HANDOFF.md` `## Scratch`, then it ends. It is offered only for an idle or done
  session, never one that needs you, is working, or shows a Copilot menu. **Kill** ends
  at once without saving; a scratch session's leftovers are still noted and kept. Both
  ask first (Kill opens on Cancel), and the shell checks the session again before it
  acts. The boards still hold no daemon token: the shell frames the daemon's `/relay`
  page, which alone sends the boot token to `POST /end-session`; the daemon re-checks
  that the session is the one you chose (id, ticket, project) and its state.
- **Preview pane (`t-b19b`, `t-533f`):** asks the agent for the ticket's
  deliverable and shows a static HTML file in a sandboxed iframe
  (`sandbox="allow-scripts"` only), so the untrusted page can't reach the
  daemon. The sandbox blocks forms and storage, so the pane says so and
  offers **Copy file link** — a `file:///` URL to paste into a real browser to
  use the app. It never opens the served preview URL itself: top-level, that
  page would share the daemon's origin. A deliverable that needs a dev server
  gets the command to run yourself instead.
- **Scope:** the board integration above, the rail accordion, the worktree
  picker, and the preview pane are done. Further visual polish is follow-up
  work — see `Future/Terminal-In-Board/` and tickets `t-8a63`/`t-ddc8`/`t-96a8`.

## Polling budget

Everything the board and the Cockpit poll, and what one request costs. A poll is paid on every tick for every open tab, so a
process started per request, or a full reply when nothing changed, adds up. Measured on canon's own tree (1,379 tickets) on
2026-11-03 (t-c21a) with `tests/sprint-check-poll-budget.sh --measure <root>`, which counts the `git`, `gh` and `tkt`
processes each request starts. In the test suite, the same script fails when a poll on a tree with no bound ticket starts
any process, when `/api/git` starts more than one, or when an unchanged poll gets more than an empty 304.

Before → after are the same script's runs on the same tree: 6fb90b9f (v0.41.0) and t-c21a's branch.

| Poll | Who, how often | Median / p95, before → after | Processes per request, before → after | Reply | Unchanged poll, before → after |
|---|---|---|---|---|---|
| `GET /api/tickets?all=1` | board, 8 s per shown tab | 63 / 64 ms → 65 / 68 ms | 2 git → 0; still 2 while an open or in-progress ticket is bound to a worktree (its live docs; the case on canon's tree when measured) | 2.46 MB | 2.46 MB → 0 B (304) |
| `GET /api/handoff` | board, 8 s per shown tab | <1 / <1 ms → <1 / 1 ms | 0 → 0 | 32.7 KB | 32.7 KB → 0 B (304) |
| `GET /api/git` | board, 8 s per shown tab | 51 / 53 ms → 13 / 13 ms | 5 git → 1 (`status --porcelain=v2 --branch`; the log and count are read once per HEAD) | 676 B | 676 B → 0 B (304) |
| branch divergence scan (inside `/api/tickets`) | at most every 10 s (`SPRINT_CHECK_DIVERGENCE_TTL`) | — | 2 git, more per linked worktree and unmerged branch when `.tickets/` is tracked (unchanged) | — | — |
| `GET /api/v1/sessions` (the UI since t-ad6f and `canon` since t-5b80; `?root=` narrows it to one project, as it does `/api/v1/events`, its stream and `/api/v1/sprint/<id>` since t-9f86) | board render, 8 s; Cockpit, 5 s | <1 / 1 ms → <1 / <1 ms | 0 (the daemon's `/sessions`) | 27 B with no session | full reply (unchanged) |
| daemon meter (inside `/sessions`, per Claude session) | 5 s | — | 0 | — | the whole transcript (8 MB for a long session) → only the bytes added since the last poll; 0 B when unchanged |
| `GET /api/v1/sprint/<id>` (the desktop sidebar's stage and its waiting-on-you pill, `t-fdab`, `t-bdba`) | desktop window, at most every 10 s per ticket with a live session (before `t-bdba`: only while that session was done) | not measured | 0 | the ticket's events | full reply |
| `GET /api/cockpit` | Cockpit rail, 5 s while a session tab is open | <1 / 1 ms (unchanged) | 0 | 319 B | full reply (unchanged) |
| `GET /api/cockpit-interrupted` | Cockpit, 15 s | <1 / <1 ms (unchanged) | 0 | 2 B with none | full reply (unchanged) |
| `GET /api/project-stats` | Projects page only, 30 s | 31 / 32 ms → 31 / 31 ms | 1 git (`log -1`, unchanged) | 60 B | full reply (unchanged) |
| `GET /api/remote-agents` (the Agents list's Cloud group; the desktop sidebar's cloud rows, `t-73da`) | Cockpit shell, 60 s per open project (the desktop window: per registered project); 5 s (at most 12 times) while a status is still loading; none from a hidden page; at once when a project tab opens (desktop: when a project is registered) | 38 / 38 ms (warm), 0.25 s for the first request after the board starts (the ticket scan); the first version, which waited for GitHub, took 11 s | 0 with nothing out on GitHub; with tickets out on GitHub, one `tkt github-status` per ticket per 30 s, started in the background: the request never waits for GitHub (0.1 per request measured over 15 requests, on canon's tree with one ticket out) | 162 B for one ticket | 0 B (304), also with rows |
| GitHub status per card out on GitHub | board, 120 s per shown tab | — | `gh`, cached 30 s by the board (unchanged) | — | — |

- **The Cloud poll never waits on GitHub (`t-761b`).** `tkt github-status` asks GitHub and took about 10 s per ticket on canon's own tree; a first version of the route that waited for it answered the first poll in 11 s. It now answers at once from the status cache (a ticket not checked yet is a pending `unknown` row, and the shell asks again after 5 s), and refreshes a missing or stale entry once in the background: an entry is stale after 30 s, or after 5 minutes for a ticket waiting on you (results ready, imported), since only you change that. A row carries the newest activity as a time (`since`), not an age, so a poll with nothing new is an empty 304 even with rows; the shell turns it into an age. `tests/sprint-check-poll-budget.sh` fails when a poll with nothing out on GitHub starts a process, when the first poll with tickets out starts anything but one `tkt` each, when a poll inside the cache starts any process, or when an unchanged poll is more than an empty 304.
- **Cloud rows that are not working (`t-1148`).** A ticket closed here whose only trace on GitHub is a branch or a send reads **closed here** (dim, no spinner; `tkt take-back <id>` clears it) on its row and card, and the card offers no Create PR. A send or a branch with no activity for 7 days reads **stalled** (dim); an open PR waiting on review never does. Once a cloud ticket's results are imported and the ticket is still open with its PR open, it reads **unfinished** (dim, no spinner; the card chip says *imported, sprint did not finish* and Continue here is offered) instead of spinning as if the session were still working (`t-b99b`). An open PR with nothing back yet is still working while the newer of its launch and its last push is under an hour old: the card says *cloud working · last push N min ago* and offers only PR ↗ (a message to a closing session interrupts it); past the hour its row reads **quiet** (dim) and the card offers Close here. A PR carrying the ticket's eval-report.md reads **results ready** even when the cloud copy is not closed, so the card offers Import results (`t-cd57`). A closed ticket with a passing evaluator whose graded commit is already on `origin/<base>` is recorded as merged by `tkt github-status` itself (once, as the system, in the `github.md` trail; no `github.merged` event, which carries a PR number), so its row leaves. The check reads the local `origin/<base>` ref only: no fetch and no extra GitHub call in the poll (up to three local git calls, about 25 ms in all measured, once per such ticket).
- **A hidden board does not poll.** A Cockpit tab that is not on screen, or a hidden page, skips the 8 s poll and the
  GitHub poll, and loads as soon as it is shown again.
- **Unchanged polls are free on the page too.** Each of the three board replies carries an ETag (a hash of the reply);
  the board sends it back, and when all three answer 304 it does not redraw the cards (a full redraw still happens at
  least once a minute).
- **Not cached, on purpose:** `git status` (an unstaged edit changes nothing git exposes more cheaply), and the full
  `/api/tickets` reply (most of it is the bodies of done tickets; taking those out of the poll is t-7ed9).
- In total, per shown tab every 8 s: 7 git processes and 2.5 MB before, whether or not anything changed and from hidden
  tabs too; after, 1 git process (3 while a ticket is bound to a worktree) and 0 B when nothing changed, and none from hidden tabs.
