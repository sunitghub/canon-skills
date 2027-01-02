# Changelog

All notable changes to canon are listed here, newest first, in [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) form.

**Versioning.** The number in `VERSION` is [SemVer](https://semver.org): a patch for fixes, a minor for new features that keep working as before, a major for a change that breaks a tool's command line or the install layout. A release is a `VERSION` bump, a dated section below, and an annotated tag `vX.Y.Z` on the public repo, made by `scripts/release.sh` (see `docs/releasing.md`). Between releases each ticket's entry waits in its own file, `changelog.d/<id>.md`; `scripts/changelog-release.sh` moves them here in the release commit. To stay on a release, or go back to one: `canon update --to vX.Y.Z`.

## [Unreleased]

## [0.91.168] - 2027-01-02

- Added: a step's result is checked when it ends. `sprint gate-done` refuses a gate report whose `Model:` line names another model than the one dispatched, and an evaluator commit outside HEAD's history; `sprint wrapup-row` refuses a row with no reason; `sprint check-evidence` refuses when an optional test suite the change touches never ran (`sprint fast-evidence` runs it). Each refusal names the next command (t-836a).
- Added: `sprint rules` and a read-only Rules section on Factory > Pipeline list every rule and when it is checked (t-836a).

## [0.91.167] - 2027-01-01

- Fixed: `tests/run-board-spec.sh --no-guard` exits 1 when no test ran, instead of reading as green (t-1311).
- Changed: where the mutation-test row reads `revert-proved by hand (N)`, `sprint check-evidence` and the evaluator's prompt refuse while a changed condition has neither a proved revert row nor a reason in `evidence/reverts-triage.md`, or while `reverts.log` is out of date (t-6fa4). `mutant-sweep --reverts` lists unproven items per condition, each with its column.
- Fixed: `canon-go board` refuses a port outside 1-65535 with one line, instead of spinning forever or listening on a port it did not sign for (t-f4ea).

## [0.91.166] - 2026-12-31

- Before the evaluator runs, the tests that use the names your change touched must have run green: `sprint fast-evidence` now runs them too, board cases included, and `sprint check-evidence` refuses until they have (a `manual: true` ticket, or a pipeline with fast-evidence off, is only told). `sprint callers <id> --answer "..."` records what you did about the other listed places.

## [0.91.165] - 2026-12-31

- Desktop: the title bar names the project in front of its tabs, and a scratch session's tab carries the pencil (a Terminal's tab its own icon).
- Desktop: a project's running sessions in the sidebar (tickets, scratch sessions and Terminals) are one list, the latest started first.

## [0.91.164] - 2026-12-31

- Added: a sprint's first commit shows the callers list (what else uses the changed names), once, before the tests; every run is logged as a `callers.listed` event, and `gate.finding` records `seen` for findings on the list the builder had (t-ec73).
- Added: the callers list also finds quoted text and numbers a change removes (t-ec73).
- Changed: `tkt current` is much faster in a project with many tickets (t-ec73).
- The daemon changed: restart it after updating (Admin > Restart Daemon).

## [0.91.163] - 2026-12-30

- Fixed: `sprint gate-prompt <id> speccheck` refuses when the ticket's tier or the project's pipeline has the spec check off, before it records anything; `--anyway` runs it regardless. In canon's own log, 9 of 33 spec checks in 25 days were on normal-tier tickets. Restart the board after updating; the daemon is unchanged (t-3476).

## [0.91.162] - 2026-12-30

- Changed: the Sprint progress card shows a pending model switch as a small `→ <Model>` tag on the setup line instead of a large pulsing status line, and a failed switch now shows its red status line during Build too. Reload the board after updating; no restart is needed (t-7632).
- Added: `sprint eval-brief <id>` gives the evaluator its facts (the diff, the plan, the criteria and the evidence) in one read-only call, also in a folder without git. No check is dropped. On Sonnet 5.6 the evaluator took 8, 8 and 7 turns against 10, 10 and 8 before, one run each (t-a0ad).
- Fixed: the gates' scratch-copy recipe gives `mktemp` a template, so the copy lands under `TMPDIR` on macOS (t-a0ad).

## [0.91.161] - 2026-12-29

- Added: `sprint check-evidence` refuses a `revert-proved by hand (N)` row when `evidence/reverts.log` says a different number, or is missing or unusable, so a wrong count is caught before an evaluator run is spent on it. No restart is needed (t-5814).

## [0.91.160] - 2026-12-29

- Security: `scripts/release-daemon.sh` refuses to build or publish `canon-go` when govulncheck finds a vulnerability reachable from it on macOS, Linux or Windows, or could not check it (`CANON_RELEASE_SKIP_GO_CHECK=<reason>` goes on without the check). A new test fails if `npx canon-skills` would install another npm package or run an npm script on a user's machine (t-69d8).
- Fixed: `sprint complete`, `sprint close` and the gate snapshot no longer pass unchecked when git can only partly read a repository (an orphan branch, a damaged HEAD, index or ref, `core.bare`): they refuse and say why. A new repository and a folder without git still close (t-8717).

## [0.91.159] - 2026-12-29

- Added: `mutant-sweep --reverts` runs hand revert proofs, each in its own clone, requires the named failure text, and lists changed guard lines no proof touches. A close may skip the mutation sweep on hand proofs only with its stamped log, not a typed count, and the evaluator fails the close when a new check has neither a proof nor a written reason. The proofs need Python 3 and a committed tree. No restart is needed (t-713e).

## [0.91.158] - 2026-12-28

- Fixed: the read API no longer answers normally when it could not read the request or the activity log. A query it cannot parse is refused (400 `bad query`) instead of answered for the board's own project. A log folder it cannot list is an error on the events, sprint and week routes, and a `.gz` day over 256 MiB is unreadable to the events routes, instead of an empty or shortened log. A file not named for a real date is no longer read as a day, and an events scan stops when its client leaves (t-b259). After updating, restart the board, and the daemon with Admin's **Restart Daemon** button.

## [0.91.157] - 2026-12-28

- Fixed: the Sprint progress card no longer loses a long close's earlier steps, such as reading Run 2 for a third evaluator run, when test runs fill the log (t-eeb1). Restart the board after updating.

## [0.91.156] - 2026-12-28

- Fixed: the Sprint progress card no longer shows Off on a Spec check, Reviewer or other step that is running or ran (t-59b7).
- Fixed: the card's fast-evidence and test-stamp rows are green only on a test log the close would accept now, and say when another run served them (t-59b7).
- Restart the board after updating.

## [0.91.155] - 2026-12-28

- Fixed: the board uses much less CPU while a session runs in the main checkout: reading its plan or acceptance doc no longer loads every ticket (about 62 ms to under 1 ms of CPU per read, on a project with about 2,200 tickets). A ticket bound to a worktree, or with no session folder recorded, costs what it did before (t-26cc).

The board changed: after updating, restart it (`canon stop`, then `canon`; `canon stop` asks you to end running sessions first). The daemon did not change.

## [0.91.154] - 2026-12-28

- Fixed: the board no longer stays at about 140% CPU when two refreshes of the Projects cards overlap. Each card is now re-read once, instead of every card again and again (t-ff88). After updating, reload an open Cockpit or desktop window (Cmd+R or F5).

## [0.91.153] - 2026-12-28

- Added: `step.cost` and `gate.cost` record the effort each call ran at, the thinking tokens and the context the step or run started with (`effort`, `thinking`, `start`), so what a step added can be told from what the session already held; a step that crosses a fresh session or a compaction still reads low. The `sprint token-spend` table shows `start` and `added` in place of `growth` (t-7b20).

The daemon changed: after updating, restart it (Admin > **Restart Daemon**).

## [0.91.152] - 2026-12-27

- Fixed: when a gate's snapshot comparison finds a change, `sprint close` now asks you to look before `gate-snapshot.txt` is removed; it no longer tells the agent to delete the recovery hash (t-3208).
- Fixed: a repository git cannot read (another owner, git not on PATH) stops the gates and the close; it was treated as a folder without git, which skipped checks (t-3208).
- Fixed: a suggested `fix:` or `Next:` command repeats an evidence log's command only when it holds no shell characters (t-3208).

## [0.91.151] - 2026-12-27

- This release changes the desktop app: after `canon update`, an app that is already open keeps the old menu until you quit it and open it again. On a Mac press Cmd+Q in its window; your sessions keep running.
- Fixed: the desktop app no longer gets stuck on "Starting canon…" after Back or a reload in its window; tried on macOS, not on Windows (t-c7e2).
- Added: **Reload window** in the desktop app's menu-bar or tray menu replaces a frozen or blank window with a fresh one; no session ends (t-c7e2).

## [0.91.150] - 2026-12-27

- Restart the daemon after updating (Admin's **Restart Daemon** button): the Cockpit changed how it tells a typed prompt from a background task's notice.
- Added: in a Claude Code Cockpit session, a `sprint` step run after canon told the agent to end its turn for a fresh session is refused until the turn ends or a new prompt arrives, and `sprint` warns once when Build or Close runs on another model than the one picked. `sprint rules` lists both; the Sprint progress card and `sprint recent` show when one fired (t-b098).
- Fixed: a background task finishing could cancel the Cockpit's fresh-session clear, because its notice counted as a typed prompt (t-b098).
- Fixed: with the light check on, `sprint confirm-close` no longer cancels the fresh-session clear: skipped gate rows and late cost records do not count as the sprint moving on (t-b098).
- Fixed: Claude Code's automatic conversation summary does not count as a typed prompt, so it does not lift the refusal (t-b098).
- Changed: `sprint token-spend` no longer counts those summaries as prompts (t-b098).

## [0.91.149] - 2026-12-26

- Restart the daemon after updating (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.
- Added: the activity log records which commits a sprint shipped: `head` on `sprint.completed` and `gate.finding`, `sha` on `github.merged` and `branch.merged` (t-9588)
- Added: `sprint close <id>` runs every close step canon can and stops only for a check, a gate or a record that needs you; run it again after each stop. It also closes a sprint in a folder without git, where the evaluator prompt used to be refused. `gate.rejected` now names the refused evidence log and its kind (t-ca5c)

## [0.91.148] - 2026-12-26

- Restart the daemon after updating (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.
- Added: a list of what else uses the names you changed. `sprint callers <id>` prints it, `sprint approve`, `sprint pre-gate-check` and the reviewer and evaluator prompts carry it, and every tagged gate finding is now logged as a `gate.finding` event, with whether the list had it (t-7f89)

## [0.91.147] - 2026-12-25

- Restart the daemon after updating (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.
- Fixed: a criterion written `C2. [manual] …` is now treated as manual, so the evaluator waits for your check (t-def0).
- Added: `sprint approve` notes any labelled criterion that no Test Plan line names; it never blocks approval (t-def0).
- Fixed: canon no longer untracks or deletes a project's own skills committed under `.claude/skills` or `.agents/skills`. `skills.sh add` or `refresh` beside another uncommitted edit, and every new worktree, staged them as deleted; a merge of that worktree's branch then deleted them from the main folder. When the project also tracked `sprint/SKILL.md`, the worktree lost the whole folder at once. Only entries shown to be canon's own copies are untracked or replaced now, each named by path, and one that holds a file git does not track is kept (t-d816).
- Who is affected: projects that commit their own skills in those folders. To look for earlier losses, run `git log --diff-filter=D --name-only -- .claude/skills .agents/skills`; bring a file back with `git restore --source=<commit>^ -- <path>` (t-d816).
- Fixed: **Turn on git** on a project that got canon's skills before it had git now installs canon's pre-commit hook, so later commits get the secret scan and the sprint checks; until now they went without until the next `skills.sh refresh`. The `.gitattributes` rule for shell scripts goes into the first commit too. A pre-commit hook of your own is never changed, and when canon's hook could not go in, a dialog says so (t-a88d).

## [0.91.146] - 2026-12-25

- Restart the daemon after updating (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.
- Fixed: a valid evaluator report is no longer discarded because the session logged it late (for example, after waiting for your answer). `sprint gate-done` now compares the report's run-id with the time the report was written and the time the evaluator was dispatched, and `sprint complete` accepts the log entry that holds that exact run-id (t-e201).
- Changed: the GitHub panel fills its pane, and the issue preview takes the height left over. A Terminal opened below leaves the panel its own height until you drag the divider (t-9285).
- Added: the Send panel says whose unpushed commits are in the way and offers Send without them. Commit and push is held when it would push another ticket's unfinished work or unreleased canon binaries; `tkt commit-push` refuses too (t-9285).
- Added: when a plan cannot be approved yet, the Send panel says so before you press Create issue. Copy a prompt for the spec check, or send the plan as a draft (`tkt send-issue --plan-draft`) for the cloud session to check (t-9285).
- Fixed: To Claude Cloud opens its own Terminal below, also in a short window (a very short one gets a full tab, and the message says so) or with a Terminal already open; on Windows it types `su` for you (t-9285).
- Fixed: a closed ticket's test logs no longer read "Code changed since" (t-9285).
- Fixed: the Send panel reads a long ticket's whole preview, so the public-repository box and the hold no longer go missing over 16 KB (t-9285).
- Security: a Send or push preview, and `tkt commit-push`, no longer run a project's own `scripts/check-binaries-released.sh`. The unreleased-binaries hold now applies only in canon's own repository, judged by canon's own copy of the script (t-9087).
- Security: invisible characters nested inside each other no longer get through the issue text cleaner, so a quoted plan heading cannot approve a draft on import (t-9087).
- Added: `sprint start` names tracked files with uncommitted changes, so the agent can ask you to commit them on their own first (t-9087).

## [0.91.145] - 2026-12-24

- Changed: a `tests/suite-map.txt` pattern can exclude files, for example `src/!(*_test).go` (t-e8fe).

## [0.91.144] - 2026-12-24

The daemon changed: after updating, restart it (Admin > **Restart Daemon**).

- Added: a large sprint close in a Cockpit Claude Code session starts in a fresh conversation: the Cockpit types `/clear` and continues from the ticket files, so later steps do not re-read the build's history. On by default at 150k tokens; Project > Config turns it off, turns the same on for builds, and sets the limit (t-1a63).
- Changed: `sprint continue` on a close that is already confirmed names the next step and does not ask again (t-1a63).
- Fixed: after `/clear` in a Cockpit session, a later resume and the token meter follow the new conversation instead of the old one (t-1a63).
- Fixed: saying no to a close after an earlier yes now withdraws that yes: `sprint complete` refuses until you confirm again (t-cc4e).

## [0.91.143] - 2026-12-24

The daemon changed: after updating, restart it (Admin > **Restart Daemon**).

- Changed: a shipped model you adopt in Admin > Model Tiers (an alias, or a Claude Code step default) becomes a normal model: Refresh offers its successor and presets may pick it (t-4ab3).
- Fixed: Model Tiers Refresh says when Canon's shipped model list could not be read, and no longer saves an empty registry when there is nothing to read (t-4ab3).
- Fixed: Model Tiers Apply refuses a malformed request instead of ignoring the bad part, and an older open tab no longer adds a shipped model as a normal one (t-4ab3).
- Fixed: a cache-read rate hand-edited to text no longer blocks every Admin save; GPT-6.1 Sol cache reads are priced at 0.05x of input (t-4ab3).

## [0.91.142] - 2026-12-24

The daemon changed: after updating, restart it (Admin > **Restart Daemon**). Quit and reopen the desktop app to get the new build.

- Fixed: cost estimates price cache reads at each model's own rate (0.025x to 0.1x of input) instead of 0.1x for all (t-8cdd).
- Added: Claude Opus 5.6, Sonnet 5.6 and Fable 5.2 ship with their prices; your defaults and presets do not change (t-8cdd).
- Changed: Admin > Model Tiers Refresh offers price changes for models you have (unticked), says "no prices found" or "no models found" instead of "checked", and Edit has a cache-read rate field (t-8cdd).
- Changed: the desktop app is built on Wails 3.2.0, which stops macOS 26 and later from holding back painting while a page loads. It may fix the window that sometimes went blank after a Cockpit reload; that has not been reproduced (t-c7e2).

## [0.91.141] - 2026-12-23

- Fixed: on Linux with uutils tools, `sprint check-evidence` no longer loses a log's stamp, and `sprint skills list` keeps every wrapped line of a description (t-3c34).
- Fixed: a close gate is no longer refused because another session logged its own gate run in the same checkout. An overwrite of the audit log, or a change to this ticket's rows, still stops it (t-9527).
- Changed: `tkt export` leaves the gate snapshot file out of what it pushes (t-9527).

## [0.91.140] - 2026-12-23

- Changed: the pre-commit hook runs the suites your change needs in a clean copy of what you staged, and keeps the passing log. Trying the same commit again runs nothing (t-e84b).
- Changed: `sprint fast-evidence` and test stamps reuse a passing log of the same content instead of running the same suites again; they print `reused` (t-e84b).
- Note: a suite that needs an ignored build file fails in the clean copy. Commit with `CANON_PRECOMMIT_IN_PLACE=1` to run it in your folder as before. The new hook arrives with `canon update` (t-e84b).
- Changed: a passing `--clean-copy` run of the full suite is kept in the git folder, so another ticket's stamp and the pre-commit hook reuse it. A test log under `.tickets/` is never reused, because a commit can put one there (t-d729).
- Changed: the desktop sidebar's rows have three columns: the id, the info (the sprint's stage, Scratch or the open-session icon) and the time. The info starts at the same place on every row, and stages are in title case (t-ed67).
- Changed: a sidebar row shows the time alone, larger. Its tooltip says what it counts, such as "Idle for 5m" (t-ed67).
- Changed: a cloud row's line is shorter: "Checked GitHub 1m ago. Next in 3s" (t-ed67).

## [0.91.139] - 2026-12-22

- Changed: the spec check flags an acceptance criterion with no limit ("every", "any", or a description nobody can list) and proposes one (t-6387).
- Changed: for a criterion with no limit, the evaluator lists all the misses it found, how much it checked and a proposed limit. Grading is as strict as before (t-6387).
- Added: after a second evaluator fail, `sprint` reminds the agent to ask you whether the criterion is wrong before a third run (t-6387).

## [0.91.138] - 2026-12-22

- After updating, use Admin > **Restart Daemon** once no session you need is running. Claude sessions started after that get the new done timing (t-bdba).
- Added: the desktop sidebar shows each running ticket's sprint stage beside its id, whatever the session is doing, or an open icon when no sprint is running. The age says what it counts ("done 1m", "idle 5m", "1 shell 2m") (t-bdba).
- Added: a ticket with test evidence has a read-only **Evidence** entry in the ticket viewer: its test logs, each marked current, failed or out of date, and its screenshots (t-bdba).
- Added: the Sprint progress card shows a stamped test run under Build while it runs, then whether it passed, failed or did not finish (t-bdba).
- Added: the Sprint progress card shows each closing gate as running from its start (`sprint wrapup-start`), two at once when they run side by side (t-bdba).
- Fixed: a Claude session reads done the moment its turn ends. It used to read working for some seconds and then idle, for about a minute. Sessions started before the update keep the old timing (t-bdba).

## [0.91.137] - 2026-12-22

- Fixed: the Sprint progress card keeps **Spec check** pulsing until the check finishes. It used to go grey, and Approve plan asked for your approval, as soon as the checking agent saved its report, while the agent was still running (t-88d6).
- Fixed: a second spec check or reviewer run on the same ticket now records its own finish, so the card moves on instead of showing the check as still running (t-88d6).

## [0.91.136] - 2026-12-22

- Fixed: the Sprint progress card shows what is running during the close. Your yes ends Build and lights **Closing**, which pulses only while the session works; the step in progress (a check, the full test run, the board spec on its own row, `sprint complete`) is the current row until it ends or is refused, and one left open by a stopped session stops showing as running after its time limit. After updating, restart the Cockpit daemon (Admin > **Restart Daemon**) (t-9cc4).
- Changed: clearer names on the card and in Factory > Pipeline: *Close gates* is now **Final checks** and *Close* is **Move to Done**. Each row shows only the model version its own step ran on (*Opus 5.6*), never one borrowed from another row (t-9cc4).

## [0.91.135] - 2026-12-21

- Fixed: the Sprint progress card shows who the sprint waits on. Spec check is the current row until its verdict, then Approve plan turns red ("Waiting on you"). A new Confirm close row sits under a Closing parent from `sprint ask-close` until you answer (`sprint ask-close <id> --no` records a no). An alias model such as *opus* reads with the ticket's one version (*Opus 5.5*). The desktop sidebar shows **Needs you** for a finished session whose sprint waits on you (t-fdab). The board binary (`canon-go`) changed: restart the daemon after updating (Admin's **Restart Daemon**).
- Changed: `sprint gate-done <id> evaluator` accepts an evaluator report whose run-id is up to 400 s old (was 300 s), so a passing grade whose evaluator cleaned up after its final stamp is no longer discarded and re-run (t-95c1).

## [0.91.134] - 2026-12-21

- Fixed: running the test suite from a Cockpit or desktop session (the pre-commit hook, `sprint evidence stamp`, `sprint fast-evidence`) no longer fails `work-beat`, `canon`, `sprint-check-delegate` and `sprint-start-quick` with no real regression; `scripts/test.sh` now drops the session's `COCKPIT_*`, `CANON_BOARD_WAIT_SECS` and `CANON_NO_BROWSER` before any suite starts, so the manual `env -u` prefix is gone (t-f869).
- Fixed: `sprint fast-evidence` reuses a fresh, passing full-suite stamp (`test-sh.log`) instead of starting a second full run, so a cloud session (no pre-commit cache) no longer runs the suite twice at the close (t-4c25).

## [0.91.133] - 2026-12-21

- Fixed: a Cockpit session pane squeezed to almost no width no longer tells the agent's terminal it has 2 columns, which made Claude Code redraw its history one character per row; the pane and the daemon now refuse any size under 10 x 2, and window resizes wait 150 ms so a drag sends one size instead of many (each size change leaves another copy of the screen in the history, the reply seen twice). The font size buttons now resize the terminal too. Restart the daemon after updating (Admin > Restart Daemon) to get the daemon side (t-6dad).

## [0.91.132] - 2026-12-20

- Fixed: the door (`sprint door`, and the light check at close) now fails closed: it says two-way only when it has read every line of the diff, so a diff it cannot read (no `diff --git` line, a cut or forged hunk, an empty name, empty input) is one-way doubt instead of "no change". Security path rules now apply to test and doc files too (`tests/auth.sh`, `docs/auth.md`), a changed binary that is not an image is doubt, renames read the old path, and more outside calls and security paths are caught (fetch without `fetch(`, `window[...]` names, dev-server proxies, HTTP clients, sockets, `.env*`, `*.key`, `*.pem`, CI config folders, `password`). `class="truncate"` no longer reads as SQL. Restart the daemon after updating (Admin's **Restart Daemon**) (t-c390).

## [0.91.131] - 2026-12-20

- Fixed: the door no longer calls a change one-way because a path holds `session` (the Cockpit's terminal sessions, such as `cockpit-sessions.js`), so such a change keeps the light check at close; the other security words (auth, secret, token, credential, permission, crypto) still match anywhere in a path (t-6e70).

## [0.91.130] - 2026-12-20

- Fixed: the Sprint progress card shows a session switched back to the Plan model (a refused `sprint start --quick`) on the Plan row with the plan's status, not as Build, and no longer dates Build from it (t-beed).
- Fixed: in the desktop app, Pipeline's "change in Admin" link opens Settings > Model tiers; it did nothing there (t-beed).
- Changed: the Sprint progress card's Close row no longer shows the change's door (one-way / two-way); `sprint complete` still prints it and records it on the close event (t-beed).

## [0.91.129] - 2026-12-20

- Added: the Sprint progress card names the model on Start, Plan and Build (from the usage record once a ticket closes, from a new `session.model` event while it runs), and Admin > Model tiers lists what the chosen Checks tier runs, grouped like Factory > Pipeline (Wrapup gates and Close gates, each check tagged), with a link to the Pipeline page (in the desktop app it opens Settings > Pipeline); the Cockpit rail's labels and progress rows no longer select as one blue block (t-1d4a).
- Changed: the Cockpit daemon changed (it writes `session.model`): after `canon update`, restart it (Admin's **Restart Daemon** button) so a running ticket's card shows its models.

## [0.91.128] - 2026-12-19

- Fixed: the board spec's no-web-view-menu test (t-df0a) waits for each element to render before selecting it, so the WebKit run no longer fails once in a few runs on a strip tab it read too early (t-d4e3).

## [0.91.127] - 2026-12-19

- Fixed: the board spec's Why-mode test gives its fixture commits their own git config, so a host that signs commits no longer fails the Mac full-spec run (t-e69e).

## [0.91.126] - 2026-12-19

- Fixed: the Go test packages (board, daemon, common, door, settings) and `tests/board-spec-scope-unit.js` give every fixture commit their own git config, so a host that signs commits no longer fails them. Test-only: the new canon-go build has the same behavior, so nothing needs a daemon restart (t-a875).

## [0.91.125] - 2026-12-19

- Fixed: the test suites give every fixture commit its own git config, so a host that signs commits (a Claude cloud session) no longer fails `tests/git-precommit-hook.sh` and the suites that commit; the Go packages still inherit it (t-0304, t-a875).

## [0.91.124] - 2026-12-18

- Added: desktop New task: pasting an image into the Scratch box (or the Ticket description) saves it and writes its path into the text as a markdown image, so the agent can open it. The images are deleted when the session ends or the draft is closed, moved into the new ticket's `visuals/` when a Ticket is created or a scratch session is adopted as one, and anything older than a day that no session can resume is swept at daemon start. Only png, jpeg, gif and webp are kept (t-448b).
- Fixed: Cmd/Ctrl+A on a session page now selects the terminal's text instead of the whole board rail (t-448b).
- After updating, restart the daemon (Admin's Restart Daemon button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old one.

## [0.91.123] - 2026-12-18

- Added: desktop New task, Scratch: an Improve ask bulb beside the Scratch/Ticket switch. It lights when a request is missing two or more of Done when, Must not, Scope and Audience; a click adds the missing ones as `<!-- hint -->` lines (plus a Stop after default), a second click undoes it, Tab moves between the hints, and Cmd/Ctrl+Enter starts a request. What is sent has no hint text and names what you left unspecified, so the agent asks about it (t-b47f).

## [0.91.122] - 2026-12-18

- Fixed: the first commit after a release that edits a gate file no longer fails the pre-commit hook: with HEAD on the release tag the hook runs its covering suites in a clean copy of the staged tree, where the integrity gate no longer refuses them (t-a76d).

## [0.91.121] - 2026-12-17

- Fixed: a refused `sprint check-evidence`, `sprint gate-prompt` (evaluator or reviewer) and the `sprint complete` evidence check now lead with one `Next: <command>: <reason>` line, and print the generic hint rows only for causes the run has (t-f096).

## [0.91.120] - 2026-12-17

- Fixed: after the Cockpit's Build or Close model switch the session now shows as working (the sidebar read "done" for the whole turn), nothing is typed into a session whose sprint already completed, and the Sprint progress card says "Switching to <model> for Build…" (pulsing) from the turn's end until the switch starts (t-15e9).
- Changed: the Cockpit's `/model` switch no longer leaves Claude Code's saved default on the Build model: it puts your previous `model` back in `settings.json` right after, only when the file holds the model it typed, and records a `model.default` event (t-15e9).
- After updating, restart the daemon (Admin's Restart Daemon button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old one.

## [0.91.119] - 2026-12-17

- Changed: Admin › Model tiers now stores which checks run (a Checks control), so editing a model pick never changes the close's gates; the Preset list reads "Custom (Economy checks)", a saved preset is never named "Custom", and Reset to default restores the default preset's picks and checks. `sprint approve` records the tier in the pin and the close keeps it. Fixed: an Economy project with no pipeline file could not close (it demanded a "removed" row for code-simplifier) (t-525d).
- Fixed: a Cockpit Scratch session opening or closing during a gate no longer makes the close refuse the gate's result (the gate-snapshot ignores a `scratch/<n>` worktree at the Cockpit's own path) (t-525d).
- After updating, restart the daemon (Admin's Restart Daemon button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old one.

## [0.91.118] - 2026-12-17

- Fixed: the activity log now stores a `gate.finished` event that carries `usage=` (transcript or typed): the schema had no such field, so the board dropped every gate event with token figures and noted it only in `events/emit-errors.log` (t-9f75).

## [0.91.117] - 2026-12-17

- Changed: the evaluator's hand-back now runs the close's transcript and graded-head checks (`sprint gate-done`, or `sprint eval-report check <id>`), so a report the close would refuse is refused at hand-back, and the refusal names the likely cause and the next command. New `sprint eval-report show <id>` prints the report and checks its shape; it is the evaluator's last command. The evaluator's and reviewer's agent files and `complete.md` now say the protocol owns the run-id and report writing, over any dispatch text (t-87bd).

## [0.91.116] - 2026-12-17

- Changed: `sprint gate-done` reads a gate's tokens, tool uses and minutes from the gate's own transcript, so nothing is typed (`--tokens`, `--tool-uses` and `--minutes` are now an optional override, logged as typed with a warning where they differ and shown as "reported" in `sprint gate-cost`). It also refuses a short or ambiguous `graded-head` at the evaluator's hand-back, as the close does, and a second `gate-done` for the same gate corrects the row without tripping the snapshot check. `sprint subagent-log` keeps a corrected row's outcome and model (t-2f0b). `canon update` fetches the new `canon-go`; a running Cockpit daemon stays on the old one until you restart it (Admin > Restart Daemon).

## [0.91.115] - 2026-12-16

- Fixed: Factory > Pipeline's follow line says "Follows your Model tier" and "nothing is written until your first change" only for a project with no switch of its own. A file with its own switches that names your Model tier now reads "This project's file names X, the same as your Model tier." (t-114e).

## [0.91.114] - 2026-12-16

- Fixed: Factory > Pipeline now separates each agent's model with a clear `Claude Code: <model> · Copilot CLI: <model>` line, and a Spec check or Reviewer row that is switched off is no longer struck through but marked "high-risk only" (t-4cf5).

## [0.91.113] - 2026-12-16

- Changed: 54 lessons from past tickets are now written into the standards and skill docs they apply to (shell, tests, security checks, Go, Windows and the board spec), and the learnings queue is empty (t-spka).

## [0.91.112] - 2026-12-16

- Fixed: `sprint approve` and the close no longer tell the agent to end its turn when the next stage runs the same model (Economy: plan, build and close are one model; Balanced: build and close), so those turns are not spent on a switch that does nothing. One rule, `canon-go stage-switch`, decides for the CLI and the daemon: Restart core after `canon update` (t-d48e).

## [0.91.111] - 2026-12-16

- Fixed: Open on a Settings › Core process session row now leaves Settings and shows the session (it stayed hidden behind Settings when its project was already on screen); the desktop sidebar's Terminal row shows the `su · m:ss` line like the web Agents list, and the line is red on both, bold with a blinking dot in the last 30 s (t-bad2).

## [0.91.110] - 2026-12-16

- Fixed: each Cockpit session tab now keeps its own open/closed rail sections and its own rail width; a new tab opens with every section open at the width the rail has when it opens (t-ba90).

## [0.91.109] - 2026-12-16

- Changed: a project you have not changed on Factory > Pipeline (no file, or a file of `extends:` alone) now runs the checks of your Admin Model tier (Economy when none is known), so an old project no longer stays Balanced while Admin says Economy. The first switch you make writes `extends: <your tier>` plus that switch; a file with switches keeps its own tier, and Pipeline offers "Use <tier> for this project" (keeps the switches the tier allows). The Pipeline banner, the ticket header chip ("project checks: …") and Admin's Economy text now say which one decides. A team pins a tier for everyone by switching at least one check, not by `extends:` alone (t-90c6).

## [0.91.108] - 2026-12-16

- Removed: the per-ticket close options Lite (`demo: true`, `sprint start --lite`, `tkt demo`, the Lite evaluator row in Model tiers), Full check and the Cheap path switch. A ticket's close options are now Project's pipeline, Manual and CI (the ticket modal gets a CI switch); Economy still marks new tickets for the cheap path. A leftover `demo:` or `full_check:` line on an old ticket is ignored, and an old model-tiers file with a Lite evaluator pick still loads and saves. Factory > Pipeline's Preview a ticket shows Normal and Manual (t-f38f). After `canon update`, restart the daemon (Admin's **Restart Daemon**): the board and daemon changed.

## [0.91.107] - 2026-12-15

- Changed: the Model tier now names a project's pipeline. `canon-config/pipeline.yaml` takes `extends: economy | balanced | max | checker-not-builder` (the old `canon-default` stays Balanced); Economy is the default tier, plans and builds on Sonnet, turns code-simplifier off and the light check on, and a ticket made under it starts on the cheap path; Max and Checker ≠ builder lock the spec check and reviewer on. Factory > Pipeline follows the tier, and the ticket header shows a Model tier chip Needs `canon update` and a core restart (t-84b1).

## [0.91.106] - 2026-12-15

- Added: a ticket marked Cheap path (New task pick, or the switch in the ticket modal) starts its Cockpit session on the Build model, so the cheap path makes no model switch at Build; if `sprint start --quick` refuses it, the session switches to the Plan model and the normal start runs. Needs `canon update` and a core restart (t-17be).

## [0.91.105] - 2026-12-15

- Added: Factory > Pipeline previews the cheap path (a fifth "Two-way · cheap path" button while the light check is on: Start, Plan and Approve plan as one "Start · Agree on done" row, approval still locked and yours), and Admin > Model tiers notes on the Plan card that two-way cheap-path tickets fold that step into Start (t-62a2).

## [0.91.104] - 2026-12-15

- Added: `sprint start "<title>" --quick --criterion … --file … --test … --approach …`, the cheap path for easy two-way work (light check on): it seeds the ticket, acceptance.md and plan.md from the request, refuses (naming why, creating nothing) on a one-way planned file or a project that runs the spec check on every sprint, and asks one yes/no; approval stays a separate `sprint approve`. In a Cockpit session `sprint approve` on such a ticket no longer says to end the turn. `bench/vs-plain` gets a `canon-quick` arm and a `first_edit_turn` column (`turns to edit` in `report.sh`) (t-e6b7).

## [0.91.103] - 2026-12-14

- Fixed: after the Mac desktop app exits while canon keeps running (Cmd+Q, an update relaunch, a crash), reopening it and choosing Attach takes the session back instead of showing "This session is open in another browser". The board now keeps a copy of each session's token, because the app does not save a framed page's storage; the daemon still never re-sends a live token. Only the board that started canon's daemon receives a token, so another local page that frames the Cockpit gets none. The refusal line prints once, and End it here drops the copy. Restart core after `canon update` (t-03bd).

## [0.91.102] - 2026-12-14

- Fixed: `tkt sync-issues` and `tkt import-issue` now also remove the blank Hangul filler characters (U+3164, U+FFA0, U+115F-1160) and the combining grapheme joiner (U+034F) from issue titles and bodies, so a title made only of them is skipped (t-5a3a).

## [0.91.101] - 2026-12-14

- Fixed: `tkt sync-issues` and `tkt import-issue` now remove invisible characters that hide text from a reviewer while an agent still reads it (bidi controls, zero-width characters, the byte order mark, soft hyphen, tag characters and the variation selectors supplement, Mongolian selectors, interlinear annotation marks) from issue titles and bodies; joined emoji lose their joiner. `import-issue` stops with an error and writes no ticket if cleaning fails (t-fa80).

## [0.91.100] - 2026-12-14

- Fixed: `tkt send-issue --dry-run --body-only` (the Send panel's first paint) starts 18 programs instead of 27: the capped-file check runs canon-go only when the plan names a file that can match a caps.tsv row, an exact ticket id is found without scanning every ticket, and the folder guard returns at once in a folder with its own `.git` (t-54c9). An exact id now wins over a longer id that contains it.

## [0.91.99] - 2026-12-14

- Fixed: the Send panel asks for the issue text alone and starts the GitHub checks and the Commit and push list when it answers (or after 6 s), so on Windows, where three `tkt` runs at once slowed the text to ~12 s, it should paint in about 4 s. The checks finish up to the text's time later (t-515d). Reload the board after `canon update`.

## [0.91.98] - 2026-12-14

- Fixed: `tkt send-issue --dry-run --body-only` (the Send panel's first paint) starts 29 programs instead of 82 on a real ticket, by reading each file once instead of once per section: it was ~8 s on Windows, where a program start costs ~0.08 s (t-f1fc). A `## ` heading containing a backslash is now sent in the issue instead of dropped.

## [0.91.97] - 2026-12-13

- Changed: the Send to GitHub panel shows the issue text as soon as it is read from your files ("Checking GitHub…", Create issue off), then the GitHub checks; the repository's visibility is remembered until a send, and `tkt send-issue --dry-run` takes `--body-only` and `--visibility-hint` (t-74e5).
- Added: a `github.previewed` event per Send preview with its timing and no repo name (t-74e5).
- Restart core after `canon update` (Admin > Restart Daemon): the board changed, and a running core stays on the old build.

## [0.91.96] - 2026-12-13

- Changed: Import results and Check & merge run in one steps panel (a card per step with a status chip and a file list; a clean import carries on into the check; the one confirm comes after the read-only check, with Mark ready inside it for a draft PR); steps that do not apply are not drawn; `tkt import-results` prints a `files:` line (t-7329).
- Added: a switch at the top right of the Check & merge panel, off by default, that merges without the confirm when the check is clean, the PR is not a draft and the project has no test command; a draft, a refusal or a test command still asks (t-7329).

## [0.91.95] - 2026-12-13

- Fixed: the desktop app tray and window now follow core. When core stops (canon stop, canon update) the tray reads Start canon and the window says canon is not running; when core answers again the window returns to the Cockpit by itself. The status bar and Settings > Core process read "running · sessions idle" instead of "Stopped" while core answers and the session daemon has not started; the tray's Quit item is gone and a new `Close window` item (like the red button) hides the window, keeping the tray and every session, with Open canon bringing it back. Only Stop canon… ends the app (t-d280).

## [0.91.94] - 2026-12-13

- Fixed: when Claude Code does not accept Remote Control (organization policy, plan, version or sign-in), the desktop app now says so: a notice on the session, an amber sidebar icon, and a `session.remote_control` event `not-accepted` (or `accepted`); the Config help is shorter and notes that a Team or Enterprise organization can disable it (t-94ca). Restart core after updating.

## [0.91.93] - 2026-12-13

- Fixed: `canon update` no longer refuses with "has uncommitted changes ... ?? tools/canon-desktop/" on an install that already fetched the desktop app: that download folder is now ignored like `tools/canon-go-bin/` (t-039c). An install already blocked cannot pull this fix through `canon update`: remove `tools/canon-desktop/` from the install once (it is only a download cache) and update again.

## [0.91.92] - 2026-12-13

- Added: desktop Settings › Project › Config: a per-project switch (off by default, local file only) that starts the project's Claude sessions with Remote Control on (`claude --remote-control <ticket id>`), so no `/rc` each time; a project with it on shows a remote icon with pulsing signal waves next to its name in the sidebar. Each toggle and each session started with it is logged (`setting.changed`, `session.remote_control`); a cloned repo's own files do not turn it on (t-9c10). Restart core after updating.

## [0.91.91] - 2026-12-12

- Changed: desktop Settings › Core process: Stop core and Restart core now split the card width and are slightly larger; the Core row reads `canon-go <version>` without the build commit (Copy diagnostics still has it) (t-d889). Restart core after updating.

## [0.91.90] - 2026-12-12

- Changed: the Lite evaluator has its own Admin > Model tiers row (Lite evaluator, Sonnet 5.5 by default, any model); Simple / Light work now offers every model with Haiku 5.5 first and no longer sets the Lite evaluator (t-cd14). Restart core after updating.

## [0.91.89] - 2026-12-12

- Fixed: every gate dispatch prompt now lists the lines the close parses (the evaluator's full 40-character `graded-head:`, run-id, Model and verdict lines; the spec check's `## Verdict`), not only under Copilot, and the evaluator agent files state the graded-head rule, so a short hash no longer costs an evaluator re-run (t-dffa).

## [0.91.88] - 2026-12-12

- Fixed: the desktop app's tray line and Settings › Core process "Desktop app" now show the installed canon version (the one in the title bar), never an older build stamp; Copy diagnostics keeps the build as `(build x)`. A new canon-desktop (macOS and Windows) ships with this release (t-29e6).
- Fixed: the desktop Projects card footer is only ✕ and ›; a project whose folder is missing shows `—` with no Stopped or Skill Eval row; Settings pages stop at a readable width and Core process rows sit beside their labels (t-29e6).

## [0.91.87] - 2026-12-12

- Fixed: on Windows, `canon update` with the desktop app placed now ends with "Next: open canon from the Start menu". The placed-app check no longer hands Git Bash an inline script that PowerShell 5.1 strips the quotes from; it runs `tools/desktop-place.sh is-placed` with plain path arguments (t-1773).

## [0.91.86] - 2026-12-12

- Fixed: after an install or update that placed the desktop app, the last line says to open canon from the Start menu (Mac: `~/Applications/canon.app`), with the terminal as the second way; without the app it still says to run `canon` in a terminal (t-d250).
- Fixed: `sprint skills refresh` and `canon update` commit everything canon wrote, including `.claude/settings.json`, PROMOTED.md and canon-config/pipeline.yaml, so a refreshed project starts clean. Registration and refresh now share one list of canon-owned paths (t-d250).
- Fixed: the Projects card's Refresh (and Settings › Skills › Refresh skills) shows the `canon: not committed:` line when the refresh could not be committed, instead of a plain "Refreshed" toast (t-d250).
- Restart the daemon after updating (Admin's **Restart Daemon** button): this release carries a new `canon-go` build (a test-file change moved its source key); a running daemon stays on the old one until restarted.

## [0.91.85] - 2026-12-11

- Fixed: in the desktop app, a project whose folder was deleted or moved now shows an alert ("Folder not found") that opens Deregister, and a project without the sprint skill shows "Skills: sprint not set up". With no project board open, the app shows the Projects page (a card per project, with its alerts) instead of an empty area; "Projects" in the sidebar opens it. After Add a project, its board opens and offers to register the sprint skill. The card's and the board's Factory row open Settings › Project › GitHub, and the New task page no longer offers "Open in Deep (board)" (t-6a0f)
- Fixed: registering a skill (`sprint skills add`, the card's + sprint, Register sprint) commits the files it writes (AGENTS.md, CLAUDE.md, PROMOTED.md, canon-config/pipeline.yaml, .claude/settings.json, .gitignore) as `chore: canon: register <skill>` when the tree was clean, through your pre-commit hook, so the first sprint's close no longer stops on them. A commit your hook refuses leaves nothing staged (t-6a0f)

## [0.91.84] - 2026-12-11

- Added: the canon desktop app ships with every release. The installer and `canon update` put it in `~/Applications` on Apple Silicon Macs and in `%LOCALAPPDATA%\Programs\canon` on Windows (with a Start-menu entry), after checking it against the release's checksum; `canon uninstall` removes it, and `CANON_NO_DESKTOP=1` skips it. It is not signed yet, so the first open shows the system's warning (t-e37c)
- Security: canon's prebuilt program and the desktop app are built with Go 1.27.5, which fixes GO-2026-7038 (encoding/json) and GO-2026-7049, GO-2026-7051 and GO-2026-7052 (net/http). A release now refuses to ship the desktop app with a known vulnerability or an older Wails than the newest stable one (t-e37c)

## [0.91.83] - 2026-12-10

- Changed: Settings › Core process lists each session as the sidebar does, with its agent mark and an Open and a Kill button. Kill asks first, as it does in the Admin table, and Open focuses the session's tab (one double click opens it once) (t-05f7)

## [0.91.82] - 2026-12-10

- Changed: the spec check and the advisory reviewer run on high-risk sprints only, by default. A normal-tier sprint skips them unless the project switches them on (Factory › Pipeline, or `on: [spec-check, reviewer]` in `canon-config/pipeline.yaml`); the evaluator still runs on every non-trivial sprint. **After `canon update`, existing projects' normal-tier sprints stop running both gates** — to keep them, switch them on in Factory › Pipeline (t-1a01). canon's own repo keeps the reviewer on. `Lean close` left the Pipeline picker: `off: [reviewer]` now means the default. Restart core after updating.

## [0.91.81] - 2026-12-10

- Fixed: the integrity gate runs git with the caller's `GIT_*` variables removed, so `GIT_DIR=/nonexistent` (or `GIT_COMMON_DIR`, `GIT_OBJECT_DIRECTORY`) no longer turns a release install with an edited gate file into "not-from-release" that lets `sprint complete` close; a git install whose git fails now shows a new `git-error` state that blocks the close and names the fix (t-591b). Core change: Restart core after updating.

## [0.91.80] - 2026-12-10

- Fixed: the desktop sidebar showed Paused for a ticket an agent was working on from a terminal; it now shows the working mark, with the board card's "last active" line on hover, and sorts the ticket to the top with the running rows (t-e7b9).
- Added: `GET /api/v1/tickets` serves `working` as `{at, here}` while an agent outside canon holds an in-progress ticket (never the host or pid). Core change: Restart core after updating (t-e7b9).

## [0.91.79] - 2026-12-10

- Added: the desktop sidebar lists a ticket sent to GitHub as a cloud row under its project (GitHub mark, age, the Cockpit's state glyph, a hover line with the next check), and the status bar shows `GitHub N`; a click opens the project's Board with the card pulsed. Running rows now sit at the top of each project (t-73da).
- Added: the desktop New task draft stays as a `New task` tab in its project's frame strip, so leaving it and coming back keeps the text; its x ends the draft, asking when it has text. Ctrl+. `f` now opens the Board, and `l`/`n`/`b` include the New task tab (t-73da).
- Changed: the web Cockpit and the desktop share one cloud-ticket module (`cockpit-cloud.js`). No daemon change: no restart needed (t-73da).

## [0.91.78] - 2026-12-09

- Changed: the desktop New task composer opens on Scratch (listed first, Ticket second); the project name, kind toggle and pickers share one 12.5px size; the Ticket description gains the web editor's two Gherkin buttons, whose snippets now live in one shared module (t-d1e0)

## [0.91.77] - 2026-12-09

- Removed: the Models API source kind in Admin > Model tiers. Refresh reads docs pages only and no longer reads `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`; a saved file that still lists Models API sources is read without them (Sources says "Retired the Models API sources (docs pages only now)" until the next save), and saving one is refused with `kind api is retired: use a docs source`. Restart the core after updating (t-a324)

## [0.91.76] - 2026-12-09

- Desktop: `Ctrl+.` `t` opens a Terminal tab, `Ctrl+.` `d` opens the project menu (the `⋯` now shows on the current project), strip tabs get canon's own right-click menu, and the macOS web-view menu no longer appears over selected text on the window chrome (t-df0a).
- Desktop and web: the tab menu items now show a pressed state (t-df0a).

## [0.91.75] - 2026-12-09

- Changed: in the desktop app, `Ctrl+. 1`..`9` lands on the project's Board; the sidebar's selected row follows the tab you are on; the status-bar week line opens the Logbook of the project it names; each project lists up to five tickets (open ones fill by priority); the version label is larger and unselected tabs show a subtle border (t-e4e8)

## [0.91.74] - 2026-12-09

- Changed: in the desktop app, the x on a frame (and `Ctrl+. x`) asks first when its session is live (the End dialog, or the Terminal's own confirm) and closes a finished tab at once; `Ctrl+. x` on the Board or a page no longer closes the project; the strip buttons show hover, focus and pressed states (t-01e9)

## [0.91.73] - 2026-12-09

- Changed: in the desktop app `Ctrl+.` then `n`/`b`/`f`/`l` move between the project's frames (they used to step onto a hidden Projects view and leave a blank pane), the frame tabs are folder tabs with the x inside and the selected one outlined like a project tab, and Settings fills the pane (t-af32)

## [0.91.72] - 2026-12-09

- Changed: the desktop title bar shows a strip of the project's Board and its open session tabs in place of the Quick | Deep switch; a session tab's x closes the tab and leaves the agent running, and a ticket row always opens its session (t-6f1d)

## [0.91.71] - 2026-12-09

- Changed: the desktop app opens on the last project (else the first) instead of the Projects page, and each project's sidebar row marks its own last frame, kept across reloads; a running agent's row opens its session in Deep mode too, not the card (t-138a, t-d239)

## [0.91.70] - 2026-12-09

- Changed: Finish and Continue here run on a new shared steps runner (progress count, the step, tkt's output folded under Details; a failed run shows the failed step with its output open); the runner runs through by default and stops only on a failure, a step marked confirm (asked once up front), a pause step or Stop (t-acb7)

## [0.91.69] - 2026-12-08

- Fixed: a cloud session now has canon's sprint skills: the setup script links them into each cloned repo, so its evaluator no longer reports the gate unbound; Factory > GitHub warns when a project's skills are a local link only (copy the setup script again), and the Import dialog says an unbound gate "could not bind" instead of "failed" (t-783c)

## [0.91.68] - 2026-12-08

- Fixed: a ticket closed on this machine whose PR is not merged yet no longer reads `cloud working` on its card or `out on GitHub, take it back` in the rail; both say it is closed here and point at Finish, then Check & merge (t-1dfb)

## [0.91.67] - 2026-12-08

- Improved: the desktop sidebar shows a warning beside a project whose skills or GitHub setup has a problem (hover names it, click opens the page that fixes it); the board's Project panel gains Learnings and Factory rows and a red Skills row; the GitHub workflow stepper and the board's Current Focus are gone; Tab from a new task's title lands on the template's first hint; sidebar rows have a little more room.

## [0.91.66] - 2026-12-08

- Improved: the desktop window: Stop core and Restart core sit apart at their own width; the composer's Save ticket and Start are full size; project child rows are indented and spaced; the week line is centred in the footer; the core status reads what was fetched (running, stopped, not answering) and refreshes after Stop or Restart; "This week", its Logbook and + New task follow the project on screen; and a ticket opens with the Main checkout already selected.

## [0.91.65] - 2026-12-08

- Improved: the Send to GitHub panel shows its first step sooner when a ticket has uncommitted files: the Commit and push list is now asked for together with the issue preview instead of after it (about 1.9 s down to 1.1 s on a Mac; the Windows numbers are still to be measured).

## [0.91.64] - 2026-12-08

- Fixed: the board page could take 10 s or more to load (and never settle) once a few worktree tickets were merged: every refresh ran `tkt finish --check` for each, serially. The board now keeps each answer for a minute, and `tkt` looks up a ticket id in one pass, so `tkt <command> <id>` is about 3 s faster on a project with ~2,000 tickets. The board-spec triage also stops calling a failure that is the same on the base branch a regression.

## [0.91.63] - 2026-12-07

- Fixed: after a `canon update` that added a default pipeline node, `sprint complete` refused a plan approved earlier with a vague reason. A pin that differs only by nodes canon added now closes, and says which nodes it added; any other difference is refused by name (a removed node, a changed order, off or wrapup ids, changed settings). `sprint approve` no longer prints a Build model line once the close has started (t-4025)
- The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-4025)

## [0.91.62] - 2026-12-07

- Fixed: on the desktop window, Settings › Project › Pipeline snapped the project picker back to the old project (the chip showed the new one); a pick now holds across the select, the chip, the header and the pipeline shown. Picking a model preset in the New task composer no longer undoes model-tier edits made in Settings meanwhile: it re-reads the saved settings before it writes (t-6276)

## [0.91.61] - 2026-12-07

- Fixed: agents on Windows got "skills: command not found" in Git Bash (Claude Code's shell), and a clean Mac/Linux install has no bare `skills` either: agents now run `sprint skills …` and `sprint pipeline …`, one name in every shell (checked on Mac; Windows Git Bash and PowerShell on t-a01c). canon's messages and each project's AGENTS.md note say the same after `canon update`. `skills.sh` and `skills.cmd` still work (t-a844)

## [0.91.60] - 2026-12-07

- Fixed: agent and Terminal sessions show colour when the desktop app started canon's core: a session gets TERM=xterm-256color and COLORTERM=truecolor when core has none (a value core already has is kept) (t-b0e8)
- The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-b0e8)

## [0.91.59] - 2026-12-07

- Changed: in the desktop window a selected sidebar footer button (Settings, Theme, Keyboard, Help) is filled with the accent and a white icon, the same look as the Settings page's current item; the version beside the canon name sits on its baseline (t-4bbd)
- Fixed: in the desktop window the sidebar's marked project and Close split follow the keyboard prefix (first / last / next tab, close split) at once, not seconds later (t-4bbd)
- Added: in the desktop window the prefix then T opens New task (a quiet tip on the + New task button shows the keys); in the browser Cockpit it opens the board's New Ticket. Prefix then a opens Settings › Core process and p the sidebar's project list, where the window hides Admin and the Projects grid; a tab key with Settings or New task open shows the board (t-4bbd)
- Changed: the desktop status bar's week line is the project on screen's (This week canon: 40 closed · …), worktree sprints included; /api/v1/week takes ?project=<id> and echoes it; an older core's count is shown unnamed (t-4bbd)
- Changed: New task labels the box under the title Description (t-4bbd)
- Fixed: the desktop app zooms natively (Ctrl/Cmd + = or +, -, 0; Ctrl+scroll on Windows): boards fill their pane at any zoom, where the page's own CSS zoom left a white band to a board's right and below. A board whose tab was hidden during a zoom keeps its size too. Rebuild the desktop app to get it: an older app no longer zooms with this core. The level now lasts while the app runs, not across a quit (t-4bbd)
- Fixed: the browser Cockpit no longer reads or shows the desktop window's Project card in a board's rail, and a scratch session's chip keeps its old look there; both are desktop-only again (t-4bbd)
- The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-4bbd)

## [0.91.58] - 2026-12-06

- Fixed: Ctrl/Cmd + / - / 0 zoom the desktop window on Windows and macOS, from the sidebar or a board, and the level is kept (the app's webview blocks the browser's own zoom keys) (t-4bbd)
- Fixed: a theme from the picker (Gruvbox, Tokyo Night, …) now colours the desktop window's sidebar, title bar and status bar, which kept Canon's slate; the window's chrome uses the same panel colour as the browser Cockpit (t-4bbd)
- Changed: in the desktop window a scratch session's chip is its own accent colour with its id beside it; scratch leaves show the agent's mark without the pencil; the status bar text is larger (t-4bbd)

## [0.91.57] - 2026-12-06

- Changed: a project's menu in the desktop sidebar names the project at its top (t-4bbd)

## [0.91.56] - 2026-12-06

- Added: right-click a project in the desktop sidebar for its menu (the same as its ⋯) (t-4bbd)

## [0.91.55] - 2026-12-06

- Changed: each project row in the desktop sidebar shows its ticket count, lined up with the Projects count, and its description when you hover the name (t-4bbd)

## [0.91.54] - 2026-12-06

- Changed: the desktop Add a project page drops its "same as Projects › + Add Project" tag (t-4bbd)

## [0.91.53] - 2026-12-06

- Changed: the sidebar line under a project's rows names what it counts, "+1 open" or "+3 open · +1 in progress", instead of "+n on the board" (t-4bbd)

## [0.91.52] - 2026-12-06

- Changed: a scratch leaf in the desktop sidebar reads "Scratch s-xxxx" with the Agents list's icon (t-4bbd)
- Changed: "+n on the board" lines up with the Logbook leaf under its project (t-4bbd)

## [0.91.51] - 2026-12-06

- Changed: New task's Tags opens the same tag checklist as the board's New Ticket (pick from the project's tags, or add one); the desktop sidebar's numbers are larger (t-4bbd)
- Changed: the desktop ticket card shows only the ticket (the Agent / Build lines are gone: Sprint progress names each step's model); New task asks for the title line instead of taking text written under a heading as the title (t-4bbd)
- Changed: the desktop app zooms with Ctrl +/- and Ctrl+0 on Windows, as a browser does (needs the new canon-desktop app) (t-4bbd)

## [0.91.50] - 2026-12-06

- Changed: the desktop project menu is shorter: Terminal beside / below replace Terminal (they open the board first when needed), Open beside / below show only when another project is on screen, and dividers group Terminals, GitHub Sync / CI and Logbook; buttons in the desktop window share one size (t-4bbd)
- Changed: in a scratch session started from New task, ▶ Run agent sends your request once the agent is ready; Send to agent shows only when the request has not gone yet (t-4bbd)
- The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-4bbd)

## [0.91.49] - 2026-12-06

- Changed: the board rail's Project section shows the Total Tickets as the project card does (t-4bbd)

## [0.91.48] - 2026-12-06

- Changed: a project board's side rail opens with a Project section (description, Added, Updated, Skills), as the Cockpit's project card shows; the desktop's Stop core turns red on hover; Quick / Deep shows only while a ticket or session is on screen (t-4bbd)

## [0.91.47] - 2026-12-06

- Changed: the desktop window no longer shows the webview's own menu (Back, Refresh, Save as, Print, Inspect) on right-click; it stays in text fields and over selected text, for Copy and Paste (t-4bbd)

## [0.91.46] - 2026-12-06

- Changed: the desktop's Settings pages read at a desktop size (the Cockpit's panels scaled up in proportion); a page of rows (Core process, Logging, Integrity, Skills, Deregister) stops at a reading width while grid pages (Model tiers, Pipeline, GitHub) use the frame; in a narrow window the page list moves above the page; Agentic factory uses the Factory icon (t-4bbd)
- Changed: Model tiers no longer lists the Anthropic and OpenAI models APIs as sources (they need API keys canon does not use); a list saved before keeps them until you remove them with ✕ (t-4bbd)
- Fixed: the desktop app's Stop canon ends running sessions after it asks, instead of failing with "run canon stop --force" (needs the new canon-desktop app) (t-4bbd)
- Changed: the desktop window's title bar shows where you are (Board › New task › Settings) and goes back with one click, keeping the task you were writing; the sidebar marks the project on screen, its fold carets are larger, Logbook is back under each project's rows, Settings sits apart from Theme, Keyboard and Help in the footer, and the brand is the Cockpit's logo (t-4bbd)
- Changed: the desktop app's Stop canon shows "Stopping canon…" in the window and the tray while it runs (needs the new canon-desktop app) (t-4bbd)
- Changed: in the desktop sidebar every running Terminal and scratch session is a leaf under its project with its icon, and Logbook is each project's last leaf with its own icon (t-4bbd)
- Added: split view in the desktop window: a project's ⋯ menu opens it beside or below the project on screen (Close split in the title bar), and Terminal beside / below opens a Terminal pane next to what the project shows; right-clicking a running leaf opens its menu (Open, Save & End, Kill) (t-4bbd)
- The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-4bbd)

## [0.91.45] - 2026-12-06

- Changed: in the desktop window each project has a ⋯ menu (Project board, New task here, Scratch here, Terminal, GitHub Sync, Set up CI gate, Logbook, Project settings, Deregister); the board's header buttons and the sidebar's Logbook row moved into it (t-4bbd)
- Added: the desktop sidebar lists running scratch sessions under their project; New task's Models menu switches Admin's model preset; the Ticket box starts as the ticket skeleton to write under; Settings › Project › Skills offers Register sprint (t-4bbd)
- Added: text typed in New task › Scratch appears on the session page with a Send to agent button; nothing is sent until you click it. The Cockpit daemon changed: after `canon update`, restart it (Settings › Core process › **Restart core**, or Admin's **Restart Daemon**) (t-4bbd)
- Changed: the desktop's Settings, Add a project and New task pages use the window's width with padding that grows with it; the Pipeline page's Sprint progress card stays in view while scrolling; the brand is a size larger (t-4bbd)

## [0.91.44] - 2026-12-06

- Fixed: in the desktop window, `‹` (collapse sidebar) no longer blanks the whole window; Ctrl+R, Cmd+R and F5 reload it (t-4bbd)
- Added: the desktop window's `+ New task` opens a composer (Ticket with type, priority, tags and close option, Save ticket or Start; or Scratch), `+` beside Projects opens Add a project, the sidebar has its resize divider, and Settings gains the Project tab (GitHub, Pipeline, Agentic factory, Skills, Deregister) and Model tiers, Logging and Integrity, the Cockpit's own panels moved in; Stop core is back (t-4bbd)
- Fixed: a board opened on a ticket no longer says "not found" when its first ticket load takes longer than 5 s (a large project's board) (t-4bbd)

## [0.91.43] - 2026-12-06

- Added: `sprint rule-audit` also counts file reads through Bash (`cat`, `head`, `tail`, `sed`, `awk`, `nl`, `less`, `more` of one file with 300+ output lines): a `bash big` column, deviations naming their rule, and `rule.deviation` events with `rule` `bulk-read-bash` at close (t-8b11)

## [0.91.42] - 2026-12-05

- Added: the desktop app opens a new window layout (`/desktop`): a sidebar of your projects with their live, paused and `now` tickets (Working, Needs you, Done and paused marks, `+N on the board`, Logbook), **+ New task** for a quick scratch session, a **Quick | Deep** switch (Quick shows a ticket's page with its agent and Build model, Worktree, Sprint progress and the terminal; Deep shows the board), Settings › Core process (versions, address, uptime, Restart core, sessions across projects, Copy diagnostics) and a status bar with running agents and "This week: N closed · X% verified first try". The browser Cockpit is unchanged. `/api/v1/tickets` also serves `tags` and `agent`, and `/api/v1/week` serves the week's counts (t-ac13).

## [0.91.41] - 2026-12-05

- Changed: a Cockpit session ends only when you end it. The idle timer that saved and ended a session after 5 minutes in a worktree (30 in the main checkout) is gone, with Admin's "Idle sessions save & end after…" line and Reaper column, the "reaps in" countdown on the Agents list and cards, and "Auto save" in the session top bar; a Terminal stays open until you `exit` or Kill it (a full shell under `su` still ends after 10 minutes). **Reap now** is renamed **Save & End**. The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**); until then the old daemon still ends idle sessions (t-deff).

## [0.91.40] - 2026-12-05

- Fixed: Admin's chip beside "Canon Cockpit" shows the Cockpit's own state, `Running`, instead of "Not running" while the daemon has not started; a stale daemon reads `Daemon out of date`, Daemon Uptime reads `Not started`, and a failed status read shows `—` rather than "not started" (t-aa60)

## [0.91.39] - 2026-12-05

- Fixed: canon commits its own writes: `canon update` commits a refresh on a clean tree as `chore: canon <ver> install update` and prints the commit (or why not), the close commits compaction's changes as `chore: tkt compact`, and pre-gate no longer calls those files unplanned, so the next close does not stop on a dirty tree (t-e07c)

## [0.91.38] - 2026-12-04

- Changed: a Lite ticket's evaluator runs on Admin's Light work pick (Haiku 5.5 on Copilot, was 4.5), else Haiku (t-11b2)

## [0.91.37] - 2026-12-04

- Added: `sprint start` and `sprint continue` end with a "Start context" block (the ticket body, the acceptance/plan/research states, the active skills, HANDOFF's Current Focus and In Progress, capped), and start-checklist steps 1, 2 and 4 read it instead of opening those files: 7 fewer tool calls before research on a resumed ticket (t-209e)

## [0.91.36] - 2026-12-04

- Fixed: under Copilot CLI, `sprint complete` refused a passing evaluator in two ways seen on the Windows VM: when Copilot moved the evaluator to the background (its task call returns at the move, before the gate writes its run-id, so the pass looked outside the window), and when a later re-dispatch was cancelled. The close check now takes a gate's end from its own subagent.completed or subagent.failed event and skips a run that did not succeed; a newer run that returned a fail still decides (t-6d9f)

## [0.91.35] - 2026-12-04

- Added: `sprint start <id|"title"> --lite` starts a sprint as Lite from the first step, so the spec check never runs (1.6-2.3 min and its tokens saved per Lite run), and `sprint gate-prompt <id> speccheck` now refuses on a Lite ticket instead of running a check Lite skips. Lite is still the person's choice, never the agent's (t-667d)

## [0.91.34] - 2026-12-04

- Fixed: a ticket sent to the cloud with an approved plan carries its spec check (`spec-review.md`) in the issue, and `sprint import-issue` restores it, so the cloud session no longer runs the spec check a second time (about a minute and its tokens on every send). An unapproved plan is drafted again in the cloud and keeps its own spec check there (t-4e09)

## [0.91.33] - 2026-12-04

- Fixed: `tkt cloud-env`'s setup script fetches each checkout's default branch (unshallowing a shallow clone and setting `origin/HEAD`), so `sprint base-ref` resolves in a fresh cloud session; a failed fetch prints one `setup:` warning and the session still starts (t-0391)
- Fixed: the full suite is green on the Claude cloud image (Ubuntu, root): seven suites relied on the Mac's setup (a git identity, `init.defaultBranch=main`, BSD `stat` first, no `TEMP`/`TMP`) or on a stale node count, and `scripts/test.sh` now prints the box's shellcheck and `sprint base-ref` first in its log (t-0391)

## [0.91.32] - 2026-12-04

- Changed: a close gate takes two commands instead of six or seven: `sprint gate-prompt` now records every gate's snapshot, and the new `sprint gate-done <id> <speccheck|reviewer|evaluator> --tokens N --tool-uses K --minutes M` runs everything after a gate returns (snapshot post, the evaluator's run-id check before logging, subagent-log, the report check, the Wrapup Gates row). `sprint wrapup-row` takes several rows in one call, and the spec check runs once a sprint (`--again` for a plan that changed shape). `skills.sh add sprint` offers the `Bash(sprint gate-done:*)` permission rule beside subagent-log's (t-2756)

## [0.91.31] - 2026-12-04

- Fixed: a gate case whose `needs:` names a file the install does not ship is skipped with its reason instead of failing `sprint pre-gate-check`: `needs:` takes several words, a word with a `/` being a file under the install (`tests/board-spec-guard.js`, absent from the zip), so a cloud close of canon on a zip install no longer stops at pre-gate (t-199c)

## [0.91.30] - 2026-12-03

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).
- Added: `sprint rule-audit [--last N | --ticket <id>]` reads Claude Code's own transcripts and reports whether the bulk-read rule was kept: per closed sprint, the Read calls, reads of files at or over the threshold (from `skills/bulk-read/SKILL.md`), whole reads and their estimated tokens, whole reads of Claude Code's saved oversized tool outputs, and deviations (a whole read of a big file never edited in the sprint; a Haiku subagent, bulk-read's own path, is excused). `sprint complete` records each deviation as a `rule.deviation` event and prints one advice line when there are any; it never changes the close (t-8bf0)

## [0.91.29] - 2026-12-03

- Fixed: `tools/mutant-sweep` counts a pytest `FAILED <path>::<name>` line as an assertion kill (`KILLED`), not `KILLED(crash)`, so the mutation triage is right for Python projects (t-1816)
- Changed: a commit to a hub tool (`tools/sprint`, `tools/tkt`, `tools/skills.sh`) runs only the suites that call it at pre-commit, through a `HUB` row in `tests/suite-map.txt` and `tools/covering-suites.sh --precommit`; the close still stamps the full suite for it. Re-run `skills.sh add` (or `canon update`) to refresh an installed hook; an older hook keeps running the full suite (t-1941)
- Added: `tests/suite-map.txt` rows take `@named:<text>`, the suites whose source contains <text> (t-1941)
- Added: `scripts/test.sh --list-optional` and an `OPTIONAL` suite list no full run starts; `--only` runs one. `tests/bench-vs-plain.sh` is the first, selected when `bench/vs-plain/` changes (t-1941)
- Added: `GET /api/v1/hello` (in `canon api schema`) says who the board on a port is (version, commit, `protocol`, daemon key, pid, port) and, given a `challenge`, proves it is this user's canon with an HMAC under a per-user key kept in `$CANON_HOME/cockpit/board-key` (0600); the key is never sent (t-84b7)
- Fixed: the desktop app no longer loads whatever answers on its port: it checks the board's hello first and shows a page instead of the Cockpit when canon is older ("run canon update"), the app is older, or the board cannot prove it is your canon; Open canon checks again, and the app never stops core (t-84b7, t-913b)
- Changed: the `security-review` close gate now flags a deleted or loosened guard (and a new route with weaker auth than its siblings), credentials in test files, writes of outside text into files later loaded as instructions, and an agent that combines untrusted input, a secret and an outbound channel; findings redact secret values and say rotate (t-6d32)
- Changed: the Claude cloud setup script (`tkt cloud-env`) installs `shellcheck` when the image lacks it, so pre-gate-check runs its shell step in the cloud, and copies the `canon-spec-checker` agent beside the reviewer and evaluator; either failing only warns. Paste the new script into your cloud environment (t-f3d6)

## [0.91.28] - 2026-12-03

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: the advisory reviewer no longer starts while a deterministic check is red: `sprint gate-prompt <id> reviewer` and `gate-snapshot pre --role reviewer` refuse while `pre-gate.log` is missing, stale or red, or a `test-sh*.log` is red (fresh or stale), naming the log and the command to re-run (`sprint pre-gate-check <id>`, `sprint fast-evidence <id>`). A suite log that passed, stale or absent, never blocks it (t-0517)
- Changed: before the evaluator, a fresh red full-suite or full board spec log is refused instead of deferred (t-0517)
- Added: `gate.rejected` carries `check` (the red or stale log) with the new reason `check_red`; update the board binary with `canon update` (t-0517)

## [0.91.27] - 2026-12-02

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: `sprint wrapup-row` calls run in parallel (a close's wrapup gates) lost rows while each printed success: they now take a per-ticket lock (`.docs-lock`; waits 15 s, then exits 1 naming it; a lock older than 5 minutes is taken over), and each reads its row back before reporting success (t-dd77)
- Fixed: the manual-after-merge close ticks its [manual] boxes under the same lock (t-dd77)
- Fixed: a race-detector flake in the daemon's scratch-adopt test (a late READY reset the idle clock)

## [0.91.26] - 2026-12-02

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: every `scripts/test.sh` run the pre-commit hook or a stamp wraps is logged as a `test.run` event plus one `test.suite` per suite (seconds, failed), read from the log's own suite-times block; `scripts/test.sh` itself still writes no event (t-fe6e)
- Added: `canon-go test-stats [--days N] [--json]` prints, per release, the full-suite runs and median minutes, the 10 slowest suites and flake % (a suite that both failed and passed on one clean tree) (t-fe6e)
- Added: `bench/vs-plain/report.sh` shows `cache hit`, mean `cache read` and mean `turns` per arm, step and close (t-fe6e)

## [0.91.25] - 2026-12-02

- Fixed: the Sprint progress card showed Spec check idle (no model) while the spec check ran, because sessions following the start checklist never ran `gate-snapshot pre`; `sprint gate-prompt <id> speccheck` now records the start itself unless one is open, and a re-run after a verdict shows as running again (t-bb74)
- Fixed: `gate-snapshot pre` said "recorded" and logged the gate's start when it could not write its snapshot; it now exits 1 (t-bb74)
- Changed: the start checklist's spec-check step names the whole sequence (gate-prompt, dispatch, relay under Copilot, post, subagent-log), is never skipped for size, and the brief and approval come only after the verdict (t-bb74)

## [0.91.24] - 2026-12-02

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: a closed card shows **View ▸**, which opens its Cockpit tab read-only: the finished Sprint progress card, the worktree it ran in ("Closed: read-only.", no + New), the last agent in a disabled picker, Start disabled. The daemon refuses a new session for a closed or cancelled ticket (409) (t-f477)
- Fixed: the Cockpit picker's "Last used" agent came from the daemon's launch project, so a ticket from another project (a Copilot run) showed Claude Code; it is now read from the ticket's own project (t-f477)

## [0.91.23] - 2026-12-02

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: a scratch session whose agent runs `sprint start <id>` itself offers **Continue as <id>**: `sprint start` records the scratch session on `sprint.started` (`session`), and adopt takes an in-progress ticket only when this session started it, it has no saved conversation and no other session runs it, once the agent's turn ends; the ticket resumes the same conversation with nothing typed. Update `tools/sprint` and `canon-go` together (an older `canon-go` refuses the new event field) (t-5eb5)

## [0.91.22] - 2026-12-02

- Changed: the board's NOW lane holds only open `now` tickets; a started one shows in In Progress, a closed one in Done and a cancelled one in Discarded, keeping its tag (the 7-day Done group and the NOW status chip are gone) (t-f8a8)

## [0.91.21] - 2026-12-02

- Added: `canon` opens the Cockpit in the desktop app when it is installed (macOS `/Applications/canon.app` or `~/Applications/canon.app`, Windows `%LOCALAPPDATA%\Programs\canon\canon-desktop.exe`, or the path in `CANON_DESKTOP_APP`), on the board's port; with no app, or when the app does not start, it opens the browser as before. `canon --browser` keeps the browser tab. (t-af26)

## [0.91.20] - 2026-12-01

- Fixed: switching the project on Factory > Pipeline was slow on Windows (2-3 s), because each view ran the pipeline reader three times in series, and each run starts Git Bash. The runs now go at once, and the board caches canon's default resolve until the reader or its default file changes. While another project loads, the card shows a spinner with "Loading <name>…" and takes no input.

## [0.91.19] - 2026-12-01

- Added: `CANON_NO_BROWSER=1` makes `canon` print `Cockpit: <url>` instead of opening a browser. The desktop preview sets it, so it shows the Cockpit in its own window with no browser tab beside it.
- Added: `desktop/`, a preview desktop app (Wails v3, its own Go module, not in the release zip) that opens the Cockpit in a window: it attaches to a running board or starts it with the installed `canon`, and its tray or menu-bar menu has Open canon, Stop canon… and Quit. Unsigned local builds only (`desktop/build.sh`).

## [0.91.18] - 2026-12-01

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: a full-suite pre-commit run on a clean tree runs in a clean copy of the staged tree and is kept by tree (`.git/canon/full-suite/`, the newest 3). The ticket's `test-sh` stamp and `sprint fast-evidence` reuse it instead of running the suite again, and print `reused`. They do this when the run passed, its command is the same, and its commit differs from HEAD only in records such as LEARNINGS or `.tickets/`. A dirty tree, or `CANON_PRECOMMIT_IN_PLACE=1`, runs in place as before and says why (`not cached: …`).
- Changed: `evidence.sh check` counts a log as fresh when its commit has the same content as the graded head, even if it is not an ancestor (the reused pre-commit run names a temporary commit).
- Changed: the pre-commit hook always ends with `[pre-commit] exit <N>`, so a piped `git commit` cannot hide a refusal.
- Changed: `tests/board-spec-baseline.json`, `tools/cockpit-daemon.sha256` and `tools/covering-suites.sh` have their own `tests/suite-map.txt` rows: listing a board spec flake or committing a daemon manifest no longer runs the whole suite.
- Note: the pre-commit hook changed. Existing projects get it with `canon update` (or `skills.sh refresh`).

## [0.91.17] - 2026-12-01

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: the close runs the heavy stamps once, after the evaluator. The evaluator grades the fast evidence: `sprint fast-evidence <id>` (new) stamps `test-sh-fast` with exactly the suites `tests/suite-map.txt` selects for the ticket's change. When only the full suite will do, it stamps `scripts/test.sh` where the project has one; otherwise (a consumer project with no suite map, for one) it names the stamp to run with the project's own test command. That full-suite log then serves both steps. After the evaluator's pass, stamp the full suite and the full board spec once. Before the evaluator, a stale or red heavy log is shown as `defer` instead of blocking. `sprint complete` now refuses until the full-suite stamp and every evidence log are fresh and green (`sprint check-evidence <id> --close`). A fix after a red heavy run needs a fresh evaluator, as before. The Sprint progress card shows Fast evidence before the Evaluator and the full-suite stamp after it.
- Changed: `evidence.sh check` counts a full board spec as still fresh after a change to Go `*_test.go` files only. On `main`, a failing full-suite log can now be covered by `--only` re-runs: the ticket's own base (`canon-go ticket-base`) tells which suites it changed. A `test-sh.log` that is a `scripts/test.sh --only` re-run no longer counts as the full suite.
- Changed: `tests/sprint-check-app.spec.js` has its own `tests/suite-map.txt` row, so editing the board spec no longer runs the whole suite in pre-commit.
- Note: the default pipeline gains a step, so a ticket approved before this update is refused at `sprint complete` with "the pipeline changed after approval". Show the change, then run `sprint approve <id>` again. A project that switches `test-stamp` off (no test command) now has `fast-evidence` off too: its close needs that node's Wrapup Gates row and summary line, as for any node it removes.

## [0.91.16] - 2026-11-30

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: with the light check on, `sprint confirm-close` refuses while the build is uncommitted and names each file ("commit the build first, then run sprint confirm-close <id> again: …"); nothing is recorded until the build is committed, so the decision is made on the change that closes. The close checklist now commits the build before confirm-close. canon's own subagent log (`.claude/subagent-runs.jsonl`) never counts; `.claude/settings.json` does.
- Fixed: the Cockpit's Sprint progress card on a light close. The Reviewer row reads `skipped · light check` without a reload (it showed as run after the close), Build stays done once the session switches to the Close model, and a skipped row or an all-skipped group shows no time.
- Changed: Factory > Pipeline. The heading names the light check ("canon's default · light check on", never "no changes" beside it), a line asks you to commit `canon-config/pipeline.yaml` while it is uncommitted, and the steps and gates sit in a collapsed "Steps and gates" section with a one-line summary, so the choices and the file show without scrolling.
- Changed: `sprint token-spend` names a light close's window "close gates", prints a footnote only for a mark a row carries, and answers a bare ticket id with "use --ticket <id>" and the usage.

## [0.91.15] - 2026-11-30

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: Factory > Pipeline has a "Fewer checks for small changes that are easy to undo" checkbox under the template cards: it turns the project's light check on or off (`light-check` in `canon-config/pipeline.yaml`; a first tick asks before creating the file), and "How canon decides" says what it skips and what always runs. A ticket's new **Full check** option (New Ticket and the ticket's Options) runs every check at its close even for a small change (t-6027).

## [0.91.14] - 2026-11-30

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: the light check. A project with `light-check: on` in `canon-config/pipeline.yaml` (new projects get it from `skills.sh add sprint`; existing projects are unchanged) closes a small, easy-to-undo (two-way) change with fewer checks: `sprint confirm-close` reads the change's door and, for a two-way change with the build committed, skips code-simplifier, code-reviewer, doc-audit, skill-eval, break-it, the reviewer and mutation-test. security-review, the full-suite stamp and the evaluator (on your Admin model) always run, a one-way change gets every check, `sprint complete` refuses if the change grew one-way, and `full_check: true` on a ticket forces every check. The door now reads from the commit the sprint started at, so a push during the close hides nothing (t-7a51).

## [0.91.13] - 2026-11-30

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: `sprint door [<id>] [--base-ref <ref>] [--history <id>]` says whether a change is a one-way or two-way door from its diff alone: one-way when it writes data (migrations, SQL, deletes), calls an outside service (`curl`, `fetch(`, `gh api`, `git push`…) or touches security (auth, secrets, tokens, CI workflows), with the path and line that decided; anything it cannot read is one-way. `sprint complete` prints the door and records it on the close event, and the Sprint progress card's Close row says a one-way one (your close confirmation is the merge). It changes no gate yet (t-7932).

## [0.91.12] - 2026-11-30

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: Admin > Model tiers presets. After "Save current as preset" the Preset menu shows the preset you saved and the toast names the file it went to; the name field offers its own name (e.g. "Copilot-Economy") instead of the browser's old entry. Saving under a name you already have asks "Replace the preset …?" with what changes (saved → current), so one name is one preset; a file that already holds duplicates keeps the first of each on its next save and says so. Choosing a preset that already matches your picks selects it at once. A ticket's doc tabs now show Spec Review right after Plan (t-3a9c).

## [0.91.11] - 2026-11-30

- Fixed: on Windows, a plan written through a PowerShell double-quoted string (where `` `a `` becomes a BEL character) can no longer be pinned or closed: `sprint approve`, `sprint complete` and `sprint check-evidence` refuse a plan.md or acceptance.md holding control characters, name the file and line, and give the repair. New: `sprint repair-escapes <id>` puts the backticks back (all or nothing, byte-exact), so an agent never deletes and retypes a plan; then re-read the text and run `sprint approve` again (t-7d5a).

## [0.91.10] - 2026-11-29

- Fixed: the Sprint progress card no longer jumps to Close, or loses its current dot, when you say yes to the close (`sprint confirm-close`) or when an early `sprint complete` is refused: Build stays current ("Close confirmed", or red "Close refused: <reason>") until the close really starts. The Close row's time is now when the sprint completed, not when you said yes (t-37c7).

## [0.91.9] - 2026-11-29

- Changed: every save you start from a button or a confirm in the board and the Cockpit shows the standard busy spinner until it answers. A confirm that saves (a Pipeline template, Remove model, Restart or Stop daemon, Delete the activity log, Deregister, Skill-eval Run, Kill or Reap a session, turning on version history for a sprint) stays open with its OK button spinning, and Cancel, Escape and a click outside wait; buttons that saved with no sign (Model tiers, Set up CI gate, headless Run, Discard, Save, worktree Unlock, GitHub merge, take back and Commit and push, Add project, Resume, Dismiss, Skill-eval Use, the theme folder, the Pipeline switches, arrows and Reset) spin until the board answers. Selects, checkboxes and drag follow in t-7c38 (t-89b1).

## [0.91.8] - 2026-11-29

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: a Copilot CLI session or gate never runs on a model the account does not have. When Admin > Model tiers has read Copilot's models, a pick missing from that list is replaced by the newest one on the account in the same family (else Sonnet, Opus, Haiku; never a Haiku evaluator), and the Cockpit and the gate line say so (`claude-opus-5.5 is not on this Copilot account (Admin > Model tiers), so claude-sonnet-5.5`); saved picks are not changed. The seed's Copilot Plan default is now Claude Sonnet 5.5 and Opus left the fallback list, so a fresh install launches on every Copilot plan. If you saved an Opus pick before, click **Read Copilot's models** once. Restart the daemon after updating (t-ae76).

## [0.91.7] - 2026-11-29

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: `sprint manual-qa` records only the person's own check: `--by` now defaults to the project's git user.name (so an agent never types a name), a name that is an agent or model word (Claude, Copilot, GPT, Sonnet, agent, AI, …, with a version suffix such as Claude3 or GPT4o) is refused, an empty `--by ""` is refused rather than defaulted, and every refusal and `--help` says "Ask the person what they tested and saw; the steps and the name are theirs." The close docs say the steps come only from the person's message and the QA "Tested locally" box needs their words or automated evidence (VM t-sho6: an agent recorded steps the person never reported).
- New: `sprint manual-qa <id> --waived-by "<person>" --reason "<their words>"` records the person's choice to skip the manual check as a waiver, never a pass: Manual closes and `check-evidence` accept it, and `check-evidence`, the close line, the Sprint progress card ("Manual check waived by <person>"), the evaluator and `summary.md` say waived. The `manual_qa.recorded` event now carries `by`; restart the daemon after updating (t-a238).

## [0.91.6] - 2026-11-29

- Changed: `sprint complete` refuses until the person's yes to "Ready to close" is recorded for this sprint with the new `sprint confirm-close <id>`, and the refusal prints the question to ask (VM t-sho6: a Copilot session closed twice without asking). A request that names the close up front counts as the yes; a cloud issue's step 5 runs the command (the sent issue is the yes); the board's Test & close and the manual-after-merge close are unchanged. `close.confirmed` now marks that yes, not the close itself (`sprint.completed` does). A sprint mid-close when you update is refused once and names the command (t-c9fb).
- Changed: the `Session context:` advice (run /clear, then `sprint continue`) prints over 350k tokens, up from 150k (t-c9fb).

## [0.91.5] - 2026-11-29

- Fixed: the close checklist and wrapup name each wrapup gate's file (`skills/wrapup/gates/simplifier.md`, `skills/wrapup/gates/reviewer.md`, `skills/doc-audit/SKILL.md`), not just its id, so a harness without Claude Code's `code-simplifier` plugin (Copilot, Codex, pi) runs the gate instead of skipping it as a missing skill; "not loaded" is never a skip reason (t-4e27).

## [0.91.4] - 2026-11-29

- New: `sprint evidence stamp <id> test-sh --clean-copy -- <test command>` stamps the close's full suite in a clean copy of HEAD that canon makes and removes itself (the project's node_modules linked in, a junction on Windows), so no agent hand-builds the clone recipe; cleanup unlinks first and leaves the copy, printing its path, on any doubt. The checklist, `sprint next` and `check-evidence` name it. Changed: the install zip no longer carries CHANGELOG.md (no installed tool reads it; the release notes are on GitHub), 4604 → 4325 KB (t-0fd8).

## [0.91.3] - 2026-11-29

- Fixed: the full-suite stamp taken in a clean clone (`CANON_TICKETS_DIR=<project>/.tickets`) now logs its `evidence.stamped` event under the project, not the clone's temp folder, so the Sprint progress card's test-stamp row turns done and Close gates complete instead of sticking at 4 of 5; gate insights count those stamps too (t-e1c5).

## [0.91.2] - 2026-11-28

- Fixed: the Sprint progress card now reads Closed (green) after `sprint complete`, though the close logs `close.confirmed` after `sprint.completed`; a gate's rerun shows as running until its own finish instead of red or done from the earlier run; and `sprint gate-snapshot pre` refuses a reviewer or evaluator that `sprint gate-prompt` would refuse, before it writes the snapshot or `gate.started`, so a refused gate never shows as running. New: `sprint gate-prompt <id> <role> --check` (t-40a9).

## [0.91.1] - 2026-11-28

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: on Windows the Cockpit now switches a session to the Close model when the close begins, and a close resumed in a new session starts on the Close model. The daemon matched sprint's `close.started` project (`C:/Users/…`, Git Bash form) to its own root (`C:\Users\…`) by exact spelling, so the close never counted (t-60ca).

## [0.91.0] - 2026-11-28

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Changed: the Sprint progress card groups its gates into **Wrapup gates** and **Close gates**, each with *n of m* done, its worst step's state and a start–end time; a row from another day shows its date (*11/25 6:48 PM*, hover for the full date); a running gate shows its model, Close reads *Session: <model>*, and a first line names the run's Model tiers preset and pipeline template (t-e7f6). `gate.started` gains a `model` field.
- Changed: Factory › Pipeline's template cards are one short line each, with the reasons and figures behind *Why these three?*; *Using: …* sits on the heading row and Reset below it (t-e7f6, from t-7a51).

## [0.90.9] - 2026-11-28

- Fixed: under Copilot CLI, `sprint relay-report` now logs the gate's finish with its verdict, model and cost, so the Sprint progress card's Spec check, Reviewer and Evaluator rows show a finish instead of a start time only; `sprint subagent-log` after it writes no second finish (t-e371).

## [0.90.8] - 2026-11-28

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: the board no longer follows a link out of your project, or hangs on a FIFO, when it reads HANDOFF.md, AGENTS.md, .worktreeinclude, a ticket's ticket.md or .cockpit-cwd, the Logbook files or the gate corpus; a link inside the project (AGENTS.md -> CLAUDE.md) still reads. A gzipped event day over its size cap is now reported as too large instead of being read short (t-f172).

## [0.90.7] - 2026-11-27

- Tests: `tests/tkt-merge-pr.sh` now checks that Check & merge runs your tests in its scratch clone of main + the PR, never in your checkout, and its stand-in `gh pr list` refuses a call that does not search for the `Fixes #` line and print number, state and head, as real `gh` does. Six code changes the suite used to miss now fail it. The suite runs about 7 s faster (fixed waits replaced by waiting for the prompt to finish) (t-da4c).

## [0.90.6] - 2026-11-27

- Tests: `scripts/test.sh` now fails a run (exit 1, naming the count and the first line) if any suite wrote an event about its own test folder into your real `~/.canon/events` log, or into the log you pinned with `CANON_HOME`. It only reads the log. One test that did this is fixed, so gate insights and token metrics stop counting fake tickets from test runs. Events already in your log stay; cleaning them is t-94c5 (t-e042).

## [0.90.5] - 2026-11-27

- Standards: `standards/efficiency.md` now asks agents to end a reply that reports work with one line naming what was skipped or unchecked and any risk you must know, and says minimal code never cuts validation at trust boundaries, error handling that prevents data loss, security or accessibility. Projects get both lines through their existing import of the file (t-bd81).

## [0.90.4] - 2026-11-27

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Security (board, daemon): a file swapped for a FIFO between the check and the open is now refused everywhere, on Linux too. The ticket loader, the theme list, the Copilot session watcher and the event-log sealer used to check only that the opened file was the same one they first saw (device and inode); Linux hands a deleted file's inode straight to a new FIFO, so a theme read as "not valid JSON" instead of "not a regular file". They now share one check that also requires the opened file to be regular, and the Copilot watcher and the sealer no longer open blocking, so such a swap cannot hang them. canon-skills' go-checks run is green again (t-adcb).

## [0.90.3] - 2026-11-27

- Security (board): four reads no longer follow a link out of their folder or hang on a FIFO. A ticket doc, image or `.feature` file that is a FIFO now answers 404 instead of blocking the request, because every read through the tickets folder opens without blocking and reads regular files only. The Why tab no longer shows a decision from a `plan.md` linked outside `.tickets/`. The `.worktreeinclude` copy into a new worktree skips an ignored file linked outside the project, never writes through a linked folder in the new checkout, and now copies non-ASCII and leading-space names (`git ls-files -z`) with the source file's mode, which the umask no longer strips. The skill-eval `report.html` is read through canon's own root, so a run folder swapped for a link after the check answers 404 (t-fe8d).

## [0.90.2] - 2026-11-27

- Security (board): a doc, description or status save on a ticket not bound to a worktree now refuses a missing or non-text value (400 `bad_content`, it used to save the text `<nil>`) and any status outside open, in_progress, closed, cancelled and archived (400 `bad_status`; a newline in it could add a frontmatter line such as `eval_override: true`). Off-worktree docs and descriptions get the worktree path's 1 MiB limit (400 `too_large`), and every board POST stops reading at the largest visual's size plus 64 KiB (413) (t-5fd2).

## [0.90.1] - 2026-11-27

- Security: a GitHub issue becomes a canon ticket only when its author is the repo's owner, an org member or a collaborator (GitHub's `author_association`, read in the same call as the issue text). `tkt sync-issues` (and the board's GitHub Sync and Factory › GitHub Intake) skips anyone else with `skip  #<n>  author <login> is not an owner, member or collaborator (<association>)`; `tkt import-issue` / `sprint import-issue` refuse such an issue before writing anything. On a public repo anyone can open an issue, and agents later read tickets as instructions. To trust someone, make them a collaborator or create the ticket by hand. Factory's Intake line now reads "N skipped:" (t-fe22; cloud-session check: t-71eb).

## [0.90.0] - 2026-11-27

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Security: restricted GitHub access for Cockpit agent sessions, opt-in per project (`canon github on|off|status`, macOS, Claude sessions). An opted-in project's new sessions get no saved `gh` login, no git credential helper from any config level (Keychain or `store`), no SSH and no inherited GitHub token. The one way in is that project's own token from Keychain (`canon-github`), chosen by the project folder, never by `origin`. The session's first line and a `session.github` event say which state applies. This stops an agent using your account by default; it is not containment, since an agent running as you can still read your saved credentials, so `docs/sprint-check.md` lists the cleanup that is yours to do (t-393e).

## [0.89.11] - 2026-11-26

- Security: `sprint-headless` and `sprint-headless-eval` run `claude -p` with `--setting-sources user --strict-mcp-config`, so a graded PR's `.claude/settings.json` and `settings.local.json` (hooks, `apiKeyHelper`, `env`), `.mcp.json` servers and `.claude/agents` no longer load. A probe on the CI gate's pinned CLI showed four of them running a command with `ANTHROPIC_API_KEY` in its environment. This applies to local runs too: a project's own `.claude/settings.json` no longer shapes a headless gate run, while your `~/.claude` settings still do. An existing `canon-gate.yml` picks this up only when you delete it and run Set up CI gate again. `docs/ci-security.md` now says who can reach the gate's key and what is still open (t-4e5c; Read outside the project: t-5d68).

## [0.89.10] - 2026-11-26

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Fixed: the board opens every file it reads or writes under a root (ticket docs, images, `.feature` files, visual uploads, tags and Lite/Manual toggles, ACTIVE, screenshots, live worktree docs, cockpit docs, `/static/`, themes) through Go's `os.Root`, so a folder swapped for a link after the path check can no longer move the read or write outside the root; an absolute symlink inside `.tickets` is now refused too (a relative one still works) (t-2800).
- Fixed: `tools/go-checks.sh` refuses a `G112` line in `.gosec-excludes` (exit 2), and the pre-gate line says which linters ran: `go-checks ok (staticcheck + gosec)`, `(gosec only)` or `(staticcheck only)` (t-2800).

## [0.89.9] - 2026-11-26

- Fixed: `sprint evidence stamp` refuses a full-suite run (`scripts/test.sh`, optionally `--jobs N`) stamped under any name but `test-sh`, before it runs, and names the `test-sh` command; `sprint check-evidence` hints the same re-stamp for an already-written one. The close's test-stamp step reads only `test-sh.log`, so a `full-suite` stamp cost a second full run (t-b5a6).

## [0.89.8] - 2026-11-26

- Fixed: `sprint eval-verdict` no longer resets `eval_fail_count` to 0 on a pass, so the field keeps every evaluator fail a ticket had and the board's type-outcome badge stops counting reworked tickets as clean. The retry budget now stops at 3 fails on the ticket, not 3 in a row (t-ecf8).

## [0.89.7] - 2026-11-26

- Fixed: `sprint approve` prints the plan's `## Approach` and the acceptance `## Criteria` back after pinning them, then says how to fix a gap, so a commitment the brief made only in chat shows before the build instead of going unbuilt and ungraded. The start checklist now says a design guard named in the brief is a Criteria line (t-1386).

## [0.89.6] - 2026-11-26

- Changed: the release zip leaves out what an installed canon never reads: canon's own LEARNINGS files, `PRs/`, `samples/`, `.github/`, two repo dotfiles, two research notes and the maintainer's release and test scripts. A fresh zip install has 28 fewer files and 7 fewer top-level entries, and the size caps go down (4600 KB, 300 files). A Windows install that updates in place keeps its old copies of these (the update copies over the folder without removing files); a git-clone install keeps everything (t-8ce6).

## [0.89.5] - 2026-11-26

- Fixed: Admin > Model Tiers keeps the Defaults pickers current after Refresh > Apply and Remove/Retire: a newly added default shows at once and a retired model is no longer offered, with no page reload (t-9bc6).

## [0.89.4] - 2026-11-26

- Fixed: the dim text of third-party themes (Dracula, Catppuccin, Nord and the rest of the ◐ Theme menu) now reads at least 4.5:1 on the page, panel and border colours; it was 1.9 to 3.8:1. canon picks the dimmest shade that passes all three, and falls back to the theme's own muted colour when none does. Canon Dark and Light are unchanged (t-1f4a).

## [0.89.3] - 2026-11-26

- Fixed: in a `tkt land` worktree, `sprint next` and `sprint gate-prompt <id> evaluator` no longer report `missed: test-stamp` for a fresh full-suite stamp, so the evaluator runs on land closes again (broken since v0.89.0). The close walk reads evidence from the checkout you run it in, as `sprint check-evidence` does, and the gate prompt's `Repo:` line names that worktree and its branch, not the main checkout. The report still goes to the main checkout's `.tickets/<id>/` (t-f8e9).

## [0.89.2] - 2026-11-26

- Fixed: Admin > Model Tiers > Refresh no longer fails on Apply with "… is legacy; pick an active model" when one step retires a model onto one that another step replaces (GPT-6 Sol -> GPT-6.1 Sol while GPT-6.2 Sol replaces 6.1). Apply now sends each retired model straight to the last model of the chain, and it refuses a circular or conflicting batch without writing anything. Each new model replaces the newest older model of its line, including another new model, and "Already current" no longer lists a model the same proposal replaces. A Retire row names the model its alias and defaults will end on (t-f094).

## [0.89.1] - 2026-11-25

- Fixed: go-checks CI is green again: `TestAPIv1EventsStreamCutsAStalledClient` now runs the stream over a `net.Pipe`, so the write-deadline cut no longer depends on the OS's socket buffers. It had failed on every Linux run since v0.85.1. Test only, no behavior change (t-1775).

## [0.89.0] - 2026-11-25

- Added: `sprint next <id>` now walks the close too: it names the next close step (wrapup gates, reviewer, security-review, mutation sweep, the new `test-stamp` step, evaluator) and a `missed:` line for each earlier one not done. `sprint gate-prompt <id> reviewer|evaluator` refuses (exit 1, `missed:` lines, no prompt) while an earlier step's output is missing, so the evaluator cannot go out before security-review, the sweep and a fresh full-suite stamp. The default pipeline gained the `test-stamp` node, so a ticket approved before this update needs `sprint approve` again before its close. Needs this release's canon-go: run `canon update` (t-a4e8).

## [0.88.0] - 2026-11-25

- Added: `sprint next <id>` prints the one next step up to plan approval, and names any earlier step that was skipped; `sprint approve` now refuses while the spec check has not run (no `spec-review.md` verdict) on a pipeline that has it on, and leaves plan.md unchanged. Lite tickets and projects with `off: [spec-check]` approve as before. Approval is read only from the `Approved: sha256:` pin that `sprint approve` writes, never a hand-ticked box: in `sprint start`, the close, `sprint-headless`, the PR gate and `tkt send-issue` (which runs `sprint approve` on a ticked, unpinned plan and stops when it refuses). Needs this release's canon-go: run `canon update` (t-2bfe).

## [0.87.0] - 2026-11-25

- Added: after a late fix, `sprint check-evidence` accepts `scripts/test.sh --only` re-runs of just the suites `tests/suite-map.txt` selects for the changed files in place of a full-suite re-stamp, and prints the exact stamp as a `hint:` line under the stale log; a path the map sends to the full suite, an edit to the map itself or a graded head other than `HEAD` still needs the full run (t-ef9c).

## [0.86.0] - 2026-11-25

- Added: `sprint validate <id|path>` checks a ticket's artifacts (ticket.md, acceptance.md, plan.md, eval-report.md, review-notes.md) against one schema, strict on the lines canon parses and silent on prose, and prints `<path>:<line>: <rule>: <problem>; allowed: <shape>` per broken line (exit 0 ok, 1 findings, 2 unreadable). `sprint pre-gate-check` shows the same as an advisory `artifacts` field. The schema lives in canon-go (`internal/artifact`); the existing readers move onto it one by one (t-c2de).
- Added: fuzz targets for the schema, the board's ticket parser and the theme loader; `tools/go-checks.sh --fuzz <module> <seconds>` runs each one, and the go-checks CI job runs them for 10 s each (t-c2de).

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

## [0.85.1] - 2026-11-24

- Added: `TestInternalImportBoundary` (`tools/canon-go/cmd/canon-go/importboundary_test.go`) holds canon-go's allowed internal package graph in one table and fails on an import or a package it does not list, for darwin, linux and windows, test imports included. `standards/efficiency-notes.md` `## Go` gains the Go rules (error wrapping, log or return, goroutine exits, `os.Root`, crypto/rand and constant-time compares, `-race -count=3`, a table row per new package). The release-zip size cap is now 4800 KB. No daemon restart needed (t-ca0e).

## [0.85.0] - 2026-11-24

- Added: `go-checks` CI (`.github/workflows/go-checks.yml`): canon-go's race detector, staticcheck v0.8.2 and gosec v2.30.0, weekly, on a push that changes Go, and by hand (canon-skills only). `tools/go-checks.sh` owns both lint command lines; gosec rules are switched off only in `tools/canon-go/.gosec-excludes`, each with a reason (`docs/ci-security.md` lists them). Pre-gate runs it on a sprint's changed Go packages as an advisory `go-checks` field when either tool is installed (t-9a2b).
- Fixed: a data race in the daemon's session teardown: the Copilot turn watcher now joins the session's goroutine group (t-77ba). The board and daemon servers set `ReadHeaderTimeout`. Restart the daemon after updating (Admin › **Restart Daemon**) (t-9a2b).

## [0.84.2] - 2026-11-24

- Changed: a release commit runs only the suites that read `VERSION` (27 suites, about 90 s) instead of the full suite (about 400 s): `tests/suite-map.txt` maps it, and `tests/git-precommit-hook.sh` checks canon's own map keeps the release file set scoped (t-0fe6).

## [0.84.1] - 2026-11-24

- Changed: canon's own CI checks (`test-suite`, `govulncheck`) run their job on the public canon-skills repo only, where Actions minutes are free and every release lands; on the private repo they run only when started by hand (Actions › Run workflow), and `tests/ci-security-config.sh` keeps the guard line in both workflows (t-a18d).

## [0.84.0] - 2026-11-24

- Changed: the pre-commit hook runs only the suites that cover the staged files when the project has a `tests/suite-map.txt` (path patterns to `scripts/test.sh --list` labels, or `@named` for the suites that name the file), plus the `tests/pre-gate-suites.txt` pins; it prints each suite with the path that pulled it in, runs the full suite, naming the path, for any path the map selects no suite for, blocks a commit whose map names a suite that does not exist, and prints the run's seconds. A project without the map runs the full suite as before; the close's full-suite stamp is unchanged (t-2912).

## [0.83.0] - 2026-11-24

- Changed: `sprint` and `tkt` help (bare, `help`, `-h`, `--help`) lists commands in groups of related ones, each description at one column and one or two lines long; the text is one table per CLI (`tools/sprint-usage.tsv`, `tools/tkt-usage.tsv`) printed by one shared printer, and a test keeps each table and its dispatcher in step (`tkt pr-ready` was missing). Long explanations live in `tools/ticket.md` (t-ffa8).

## [0.82.2] - 2026-11-24

- Fixed: gates no longer poll a command the harness moved to the background. Claude Code moves a subagent's command after 180 s whatever `timeout` it passes, and the gate rule (run in the foreground and wait) left the gates polling; they now end their turn and are resumed with the result, in the shared protocol, the six gate agent files and the close's dispatch notes (t-47b3).

## [0.82.1] - 2026-11-24

- Fixed: `tests/sprint-gate-agents.sh` no longer fails at random in the parallel full suite (it blocked four commits, a release among them): it read the newest `sprint.started` from the event log every suite shares, so another suite's start could land first; it now keeps its own log (t-280d).

## [0.82.0] - 2026-11-23

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Feature: a Cockpit session moves to its own Close model when the close begins. Admin > Model tiers gains a Close step: Sonnet in Balanced, Economy and Checker≠builder, Opus in Max. A registry saved before this copies the Reviewer's picks. When the first `sprint pre-gate-check` records `close.started`, the turn ends, and the Cockpit types `/model <close>` and a line that continues the close, as it does for Build at approval. A ticket's `| Close model:` overrides Admin, and the gates keep their own models (t-3e06).
- The Sprint progress card names the model each row ran on, on a second muted line under the name: the agent rows from their gate event or report, Build and Close from the session switch, plus "Run N" from run 2. A row that has not run shows no model. The Cockpit pane header drops its Model field (t-3df9).
- Fix: the card no longer prints a raw event kind (a stray `wrapup.gate_finished` line). A gate whose report holds a verdict (relayed under Copilot with no event) reads done or failed, and a hand-typed Wrapup Gates row turns its inline gate green (t-e371).
- Under Copilot CLI, `sprint subagent-log` fills a gate's missing tokens and minutes from Copilot's session record. `sprint gate-usage <id> <role>` prints them (t-46df). The Copilot CLI mark now reads `>C` and fills its box like Claude's.

## [0.81.2] - 2026-11-23

- Fix: under Copilot CLI the gates no longer look for their protocol at canon's own repo path: the spec checker, reviewer and evaluator agent files follow the path `sprint gate-prompt` names (`.agents/skills/…` under Copilot), and say so in the report instead of searching the disk when it cannot be read. The Copilot gate prompt now lists the report lines the close parses (evaluator: run-id, `graded-head:` from `git rev-parse HEAD` run by the gate, Model, `pass:`/`fail:`; spec check: `## Verdict` READY|GAPS), so a gate that cannot read its protocol still returns a closeable report. A short `graded-head` is refused as "not a full commit hash" instead of "not a commit" (t-2dc4).

## [0.81.1] - 2026-11-23

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Security: the Cockpit daemon no longer hands a live session's token to a second `/session/start` for the same ticket (reattach), so no other process of yours can type into a running session's terminal through the daemon; on Windows that was an elevated shell while `su` is on. `daemon.json` no longer holds the daemon's token. A browser that did not start the session now shows "This session is open in another browser" with an End button; the same browser (reload, second window) still attaches. An agent typing to its own permission prompt is reduced, not closed: see `docs/sprint-check.md` (t-d5a8).

## [0.81.0] - 2026-11-23

- Added: Factory › Pipeline offers three pipeline templates under its heading: canon's default, Trimmed close (code-simplifier and skill-eval off) or Lean close (the reviewer off), each with a description of what it gives up from canon's own closed tickets. Picking one, or a first change that would create `canon-config/pipeline.yaml`, asks before it saves (the after-the-fact "Pipeline saved" dialog is gone), and `docs/wrapup-gates.md` compares them with Lite, the default and the bugfix tier (t-2087).
- Fixed: the pre-commit hook's test run no longer inherits git's author variables, and three suites no longer fail under load (a same-second cost fixture, a push's background gc during cleanup, and mutant-sweep killing a reused process id) (t-2087).

## [0.80.0] - 2026-11-22

The Cockpit daemon changed: after `canon update`, restart it (Admin's **Restart Daemon**).

- Added: `sprint complete` records a `step.cost` event for each Sprint progress step (plan, build, wrapup, security-review, close) with calls, tokens, tool calls by name, user turns, the step's context floor and growth, models, minutes, an estimated $ from Admin > Model tiers prices and the tools your Claude Code `permissions.deny` lists; `gate.cost` gains the same fields, and `sprint token-spend` prints a `Cost per step` table (t-0abe).
- Fixed: `sprint token-spend` ends planning at the first plan approval and starts the close at `close.started`, so a re-approval at close no longer reads implementation as 0 and the inline Wrapup gates count as close, not build: close shares read higher than in earlier releases (t-0abe).

## [0.79.0] - 2026-11-22

- Added: `sprint start` and `sprint pre-gate-check` (the close's first command) print `[sprint] Session context: <N>k tokens; every step re-reads it.` when the Claude Code session already holds over 150k tokens, with the cheaper path: `/clear`, then `sprint continue <id>`. `sprint continue` now points at the close checklist once the build is done (t-ec24).

## [0.78.0] - 2026-11-22

- Fixed: the Sprint progress card ticks a step only from its own finishing event, never because a later step started. A spec check that never ran reads "not run" (it was drawn green), a skipped wrapup gate reads "skipped", a gate run more than once reads "run N", and re-running the Reviewer after the Evaluator passed no longer greys out the Evaluator (t-bcc1).
- Added: `sprint wrapup-row <id> <gate> ran|skipped "<notes>"` writes one Wrapup Gates row in acceptance.md and emits `wrapup.gate_finished`, which the card reads; the close checklist uses it for the inline gates. `GET /api/v1/sprint/<id>` keeps the latest event per kind and per gate role or wrapup gate. The board binary changed: run `canon update` (t-bcc1).

## [0.77.0] - 2026-11-22

- Added: `sprint start` prints the run's preset and models in one line (`Models (<preset or Custom> · <agent>): Plan … · Second eval …`), the preset matched as Admin > Model tiers shows it (new `canon-go model-summary`); a ticket's own model lines show "(ticket)", and `sprint approve` prints it again. It records `run_preset`, `run_agent` and `run_pipeline` on the ticket and in `sprint.started` (`run_preset_build` at approve when the preset changed), so cost can be grouped by setup (t-2a21).
- Fixed: under Copilot CLI outside the Cockpit, `sprint approve`'s Build model line named Claude Code's pick. The board binary changed: run `canon update` (t-2a21).

## [0.76.0] - 2026-11-22

- Changed: under Copilot CLI, `sprint token-spend` and the close's cost line read only the Copilot sessions written since the oldest sprint they show or record, instead of every session since the oldest sprint in the whole activity log, so a close reads its own sprint's sessions. Gate runs keep their attribution by the usage record's `agentId`, and Copilot's per-message classifier events (`model.*`) are never counted. The board binary changed: run `canon update` (t-4fc7).
- Added: `sprint gate-prompt <id> <speccheck|reviewer|evaluator|evaluator2>` prints a gate's whole dispatch prompt (the protocol file for this harness, the `Model:` line, the report path or Copilot's write-no-file rule, the evaluator's check-evidence output, Manual mode), and on stderr the model to pass and the step after the gate. The checklists now say to pass it verbatim: on a Windows Copilot close, prompts the session wrote by hand lost the report heading, the verdict line and the Model line, and each loss cost a full gate run (t-63c6).
- Added: `sprint run-id` prints an evaluator run-id (`<epoch-seconds>-<number>`); eval.md and the close's skew check use it, since a shell's own `date +%s` fails in Copilot's PowerShell (t-63c6).
- Fixed: the spec check works under Copilot CLI. It returns its review as its final message and `sprint relay-report <id> speccheck` saves it into spec-review.md, as the reviewer and evaluator already did (t-63c6).
- Changed: `sprint approve` warns on stderr when the project's pipeline runs the spec check for the ticket and `.tickets/<id>/spec-review.md` is missing, naming `sprint gate-prompt <id> speccheck` (and the Copilot relay); approval still goes through, since the spec check is advisory. The start checklist gives the spec check its own numbered step. A Windows Copilot session had presented its brief with no spec check and said so only when asked (t-d826).

## [0.75.0] - 2026-11-22

- Changed: `sprint token-spend` and the close's cost record now run in the board binary, and say where the context goes. Each sprint reports, per phase (plan, build, close) for the main session and per subagent run (spec check, reviewer, evaluator), the calls, input, cache read, cache write, output and peak context, from Claude Code's transcripts and Copilot's session record. `sprint complete` writes them into the `sprint.cost` event (the old fields stay) and one new `gate.cost` event per run. The table's "gates" column is now "close", planning names its spec-check share, and the close prints `cost: <total> tokens (close <c>, <p>% — gate agents <g>), cache reads <r>, <n> gate runs`. The board binary changed: run `canon update` (t-0829, t-e200).
- Fixed: a Copilot CLI close on Windows can finish. `sprint relay-report` and the close's report check now match a gate dispatch whose prompt names the protocol with backslashes (`.agents\skills\sprint\reference\review.md`), and read a Git Bash Copilot home (`/c/Users/...`); token-spend's paths get the same conversion. A relayed reviewer report ends at its verdict line. When no dispatch matches, the refusal names the check that failed (for example "names t-x but not reference/review.md", or "finished at …, outside the window") instead of only "dispatch again", and a missing Copilot session record is told apart. The close docs say Copilot's `task` call needs `name`, `relay-report` takes no input, and the dispatch prompt itself says to write no file. The board binary and the Cockpit daemon changed: run `canon update`, then press Admin's **Restart Daemon** (t-2986).

## [0.74.0] - 2026-11-21

- Fixed: a sprint closes under Copilot CLI. Copilot gives canon's gate agents no file-write tool, so the evaluator and reviewer could not save their reports and every Copilot close stalled. The gates now return their report as their final message, `sprint relay-report` copies it byte for byte from Copilot's own session record, and `sprint complete` checks eval-report.md against that record, as it does against Claude Code's transcripts. The board binary changed: run `canon update` (t-4084).

## [0.73.1] - 2026-11-21

- Fixed: canon's commands work inside Claude Code's sandbox on macOS. `sprint approve`, the close's gate snapshots and other commands failed with `mktemp: mkstemp failed … Operation not permitted`, because macOS's `mktemp` writes to the per-user temp folder whatever TMPDIR says; with TMPDIR set, canon now makes its scratch files inside it, as it already does on Linux and Windows (t-7ab9).

## [0.73.0] - 2026-11-21

- Fixed: a cloud session (Send to GitHub) is no longer nagged by claude.ai's Stop hook about HANDOFF.md and .tickets/.gitignore: `sprint import-issue` hides canon's own edits to them from `git status` in the cloud clone (tracked files with skip-worktree, others with an info/exclude line); `tkt sync-issues` and a plain `tkt import-issue` on your machine hide nothing. The issue's instructions now match the project (no "commit the reports" lines when .tickets/ is not tracked), tell the session to fix and re-run the evaluator after a fail instead of pushing a failed grade, and never to add, commit or offer to commit those two files (t-b277).
- Fixed: `canon events` and `canon sprint <id>` show the project you run them in (its main checkout and live worktrees, from any subfolder or worktree) instead of the folder the Cockpit was launched from, which printed an empty list in any other project; `--project <folder>` names another, and a stderr line always says which project is shown and when it has no events yet. The board's read API takes `?root=<folder>` on `/api/v1/events`, its stream and `/api/v1/sprint/<id>`. The Cockpit daemon changed: restart it after updating (Admin's Restart Daemon) (t-9f86).

## [0.72.0] - 2026-11-21

- Added: `sprint pre-gate-check` runs a project's fast suites from `tests/pre-gate-suites.txt` in one `scripts/test.sh --only` call before any stamp (`pins N ok`, or `pins FAIL` and a non-zero exit). canon lists its six whole-repo pins (caps, release-zip size, pipefail lint, Python lint, doc parity, checklist caps), about 11 seconds together, which on 2026-11-20 cost four 7-minute full re-stamps when they failed late (t-91da).

## [0.71.0] - 2026-11-21

- Changed: at a sprint close the advisory gates run together: the reviewer, break-it and skill-eval's test cases are sent in one message inside the reviewer's snapshot window, so the wait is the longest of them, not their sum (t-2ce8's close waited about 10 minutes for them in turn). skill-eval records its history line after the reviewer returns; the binding evaluator still runs last and alone, and break-it's fixes still get security-review and the evaluator. break-it runs are now logged with `sprint subagent-log --agent-type break-it` so their cost is measured (t-9e7a).
- Added: `sprint complete` says why a slow close was slow, in one line from the activity log, when the close ran past its tier's target (high-risk 60 minutes, others 30) or re-ran something: `close: 48 min (high-risk target 60): test-sh stamped 3x (2 failed), evaluator refused 1x (stale_evidence), reviewer 1 run, evaluator 1 run`. `sprint close-hint <id>` prints it later. The old "most of this ticket's tokens went to the close gates" sentence is gone: it fired on nearly every close (t-bc1e).
- Fixed: a failing full-suite log is now `covered` by `scripts/test.sh --only` re-runs as 0.70.0 intended: the check took any suite's own `FAIL:` line for a run-level failure, so a real suite failure never qualified; it now refuses only the runner's own lines (a changed project registry, a leaked server, an `--only` suite that did not run) (t-bc1e).

## [0.70.0] - 2026-11-20

- Changed: a sprint close re-runs far less evidence. `sprint check-evidence` notes a stale mutation-sweep log instead of refusing it (the sweep is non-binding: re-sweeping after each fix was 20 of 39 hours of reruns in 30 days); a full-suite log stays usable after a test-only change or a failure in a suite the branch did not touch, once just those suites pass alone with the new `scripts/test.sh --only <suite>`; the close checklist stamps only after the reviewer's and security-review's fixes; a sweep can be skipped as `revert-proved by hand (N)`; and a board change confined to one panel runs that panel's spec cases, not the full spec (t-2ce8).

## [0.69.10] - 2026-11-20

- Changed: the Model Tiers block canon copies into every project's AGENTS.md is now three lines that point at Admin > Model Tiers, instead of per-step model rules that disagreed with Admin and cost context in every session; `canon update` replaces the old block and leaves the rest of the file as it was (t-21d8).
- Fixed: a cloud round trip from a folder that was copied and given a fresh git history (not cloned from GitHub) is now stopped at Send, with the clone step; the GitHub setup checklist shows it too, and Import results, Check & merge and `tkt merge` refuse a PR or branch that joins an unrelated history (t-eeb5).
- Fixed: Check & merge no longer leaves your local main behind over canon's own files: untracked copies of AGENTS.md, CLAUDE.md, HANDOFF.md and the like that the PR also carries are moved to `.git/canon-set-aside/`, a `.gitignore` changed only by canon keeps its lines, and what happened to local main is written to the ticket's GitHub tab on every run (t-eeb5).
- Changed: the Send panel holds Create issue for untracked files of yours, as it already did for changed ones: the cloud cannot see them and its PR would collide with them (t-eeb5).
- Changed: Check & merge's local update asks git a fixed handful of times instead of several per file; on the arm64 Windows VM it had sat for minutes on 35 files (t-eeb5).

## [0.69.9] - 2026-11-20

- Send panel: canon's own setup changes (its AGENTS.md block, .gitignore/.gitattributes lines, CLAUDE.md, PROMOTED/HANDOFF/LEARNINGS/DECISIONS.md, .claude/settings.json) no longer count as work the cloud will miss: the warning leaves them out, and Commit and push lists them in one collapsed, unticked "canon's setup files" group. Its button follows what is left: Commit and push, Push, or "Nothing to send — go to Create issue". The GitHub card reads "results ready · eval failed" when the cloud evaluator failed on the results waiting to be imported, and Import results asks first (t-a1f8 slice 1).
- Fixed: after Check & merge, a stalled local update no longer reads as "Not merged". The dialog says the PR is merged on GitHub and gives the two steps that finish it (`git pull origin`, then `tkt merge-pr <id>`, which now also records a merge that was never recorded). The local update prints what it is doing (reading origin, checking the files, fast-forwarding), and `CANON_TRACE=1` makes `tkt` write every command it runs to a trace file, to find a hang (t-f9b1).

## [0.69.8] - 2026-11-19

- Fixed (Windows): a ticket locked to a worktree now starts its Cockpit session in that worktree. `tkt land` and `tkt start` wrote the lock in Git Bash's form (`/c/Users/...`), which the daemon could not read, so the session started in the main checkout and the lock was overwritten. Locks are now written as `C:/Users/...`, the daemon reads an older `/c/...` lock too, and the Worktree panel names the worktree by its branch and no longer offers to "switch" to the worktree already in use. Daemon change: after `canon update`, press Admin's **Restart Daemon** (t-154c).

## [0.69.7] - 2026-11-19

- Fixed: a ticket sent to Claude's cloud comes back mergeable without manual nudges. The issue now tells the cloud session to give the reviewer and evaluator only the model family (Haiku, Sonnet or Opus), to commit both gate reports as written (with the repository owner's approval in advance if one still names a model identifier: claude.ai otherwise will not push it, and import found nothing to merge), and to commit nothing outside the ticket's folder after the evaluator except its DECISIONS row. Import and Check & merge accept a `.tickets/.gitignore` change made only of canon's own lines (a newer canon adds them), which before forced a local re-grade. The issue's checklist path is the one a project has (t-2f07).

## [0.69.6] - 2026-11-19

- Fixed: canon's own ignore lines no longer stop a close. When the only uncommitted change is the lines canon itself adds to your repo's `.gitignore` or `.gitattributes` (`skills add`, a worktree link), `sprint evidence stamp` and `sprint pre-gate-check` go ahead and say so (they are not part of the stamp; commit them on their own any time), and committing them later does not make your stamps or your manual-QA record stale. Any other change, even one extra line of yours, still stops the stamp (t-e9aa).

## [0.69.5] - 2026-11-19

- Changed: the Cockpit's **Sprint progress** card is quieter and truthful (t-985c). The current step has no box: its dot pulses in its colour (red too, more slowly, when it waits on you) and its status moves to the row's tooltip ("Reviewer: Running · attempt 2 · started 10:30 AM"). Each step that has started shows its start time on the right; the event list under the card is gone. The card now moves to the close when `sprint pre-gate-check` first runs (new `close.started` event), clears a "record your manual check" refusal once `sprint manual-qa` records it (new `manual_qa.recorded` event), and shows a Build switch whose "continue" line did not land in red on Build instead of "Implementing". Daemon change: after `canon update`, press Admin's **Restart Daemon**.

## [0.69.4] - 2026-11-19

- Fixed: the Cockpit's Build switch (after you approve a plan) now counts its "continue the build" line as taken only when Claude Code reports a submitted prompt (a new `UserPromptSubmit` hook in the session's settings) or you type, not on any screen output. On Windows a redraw had counted, so the card said Implementing while the line never reached Claude Code. Once `/model` went through, any later failure turns the session Needs you. Every end of the switch is a new `build.switch` event (`canon events`) with the outcome (`started`, `not_taken`, `not_at_rest`, `write_error`) and why (the session's status, a menu, output that never went quiet, attempts). Daemon change: after `canon update`, press Admin's **Restart Daemon** (t-d2ab).

## [0.69.3] - 2026-11-19

- Fixed: `canon update`, `skills add` and `canon uninstall` no longer stay blocked for two hours by a close gate (reviewer or evaluator) that a session left registered. A registration now names its ticket, and once that ticket is closed or its folder is gone (a finished land worktree) it no longer counts. For any other leftover, including ones made by older versions, the refusal names the way out: `canon gate-scope clear` lists each one and asks "End it? [y/N]" (t-b775).
- Changed: a GitHub issue sent with `tkt send-issue` now tells the cloud session to follow the close checklist and write `summary.md` before `sprint complete`, to commit nothing while a gate runs (claude.ai asks to commit everything; a commit then moves the graded commit), and never to add or edit HANDOFF.md, LEARNINGS.md, PROMOTED.md, AGENTS.md or CLAUDE.md. In a project that tracks `.tickets/`, `tkt import-issue` keeps canon's per-machine `.tickets/.gitignore` out of the clone's `git status`, and a gate's snapshot files are ignored (t-b775).
- Fixed: when Check & merge cannot update local main because of a file you do not track (the cloud added it), the message says to move it aside (`mv <file> <file>.local`) instead of `git checkout --`, which cannot work for an untracked file (t-b775).

## [0.69.2] - 2026-11-19

- Fixed: after you approve a plan, the Cockpit's Build switch checks that the session took each line it types (`/model <build>`, then "Plan approved: continue the build …"): output after the line's Enter within 5 s. A line that was dropped gets Enter alone, then one retype (never doubled); a session that still does not answer goes **Needs you** instead of the card saying Implementing while nothing runs, and `implement.started` is recorded only once the continue line was taken. Seen on Windows, where the continue line never reached Claude Code. Daemon change: after `canon update`, press Admin's **Restart Daemon** (t-9831).

## [0.69.1] - 2026-11-19

- Fixed: after a land or manual close, Check & merge (`tkt merge-pr`) no longer stops updating local main on the ticket's own newer close files (`acceptance.md`, `eval-report.md`, `summary.md` under `.tickets/<id>/`) and no longer suggests dropping them with `git checkout --`. When the ticket is closed on this machine, those files are set aside, main fast-forwards, the local copies are put back, and in a project that tracks `.tickets/` the `chore: record <id> merge of #N` commit records and pushes them. Any other changed file, a staged or symlinked one, or a ticket not closed here still stops it with nothing changed; `tkt merge` and Finish keep refusing (t-ab7e).

## [0.69.0] - 2026-11-19

- Added: the Cockpit rail's **Sprint progress** card replaces the STATUS box (t-5ef8). It shows the project's pipeline steps with the current one boxed and coloured (blue while you or the agent work, amber while a gate agent runs, red when it waits on you or a close is refused, green once closed), a status line such as "Reviewer running · attempt 2", and the ticket's last three events. The current dot pulses only on blue and amber, never under reduced motion; a Lite or Manual ticket strikes through the steps it skips. The card reads only the public API, including the new read-only `GET /api/v1/pipeline` (each node's id, kind, order, on, skip_on, only and group, listed in `canon-go api schema`), so another tool can draw the same card. The rail no longer polls HANDOFF.md or the worktree list every 5 s: HANDOFF.md's text is in Logbook › Handoff, and the Worktree panel already says where the session runs.

## [0.68.7] - 2026-11-19

- Changed: canon's own changelog entries are written one file per ticket, `changelog.d/<id>.md`, so two tickets (two cloud PRs above all) never conflict on CHANGELOG.md and need no merge of main that moves the PR off its graded commit. `scripts/changelog-release.sh X.Y.Z` builds the release commit: the dated section in the order the entries landed, the fragments removed, VERSION written, all staged; `scripts/release.sh` refuses while a fragment is left, and `sprint pre-gate-check` names a canon sprint that edits CHANGELOG.md (t-5ed4). Maintainers only: nothing changes for a project using canon.

## [0.68.6] - 2026-11-18

- Changed: **Create issue approves a written plan.** Sending is your review of it, so `tkt send-issue` runs `sprint approve` first (and puts the plan back if the send is declined or fails); the issue says the plan is approved and to build it, so the cloud session no longer stops to wait. The plan goes into the issue as written, so its approval still matches in the cloud (t-6555).
- Changed: the issue tells the cloud session to run every step to the end without asking, that a message sent mid-run interrupts it, and, on a Manual ticket, to tick QA "Tested locally" with its own test run (your by-hand test happens after the merge).
- Changed: the Send panel holds **Create issue** until the ticket has a plan and acceptance criteria, with buttons that open them; saving either re-reads the panel. `sprint start` / `sprint import-issue` say "the plan is already approved: build it" when it is.

## [0.68.5] - 2026-11-18

- Fixed: canon's pre-commit hook ran the project's whole test suite on a commit that only records a ticket, so **Check & merge**'s record commit was refused when the PR had added a test that cannot run on this machine. A commit that stages only records (`.tickets/`, and the root HANDOFF.md, LEARNINGS*.md, DECISIONS*.md) now skips the suite and says so; the secret scan and every other check still run, and any other path (a move of code into `.tickets/` included) still runs it. A refused record commit names the hook's reason instead of "test failed". Existing projects get the new hook with `canon update` (t-7db9).

## [0.68.4] - 2026-11-18

- Fixed: the GitHub card read a cloud session that was still closing as stopped and offered **Close here**, and never offered **Import results** when the PR already held the evaluator's pass but the cloud's close had stalled. A PR from this repository whose head carries the ticket's eval-report.md now reads *results ready* (until you import it); while the newer of the launch and the PR's last push is under an hour old the card says *cloud working · last push N min ago* and offers only PR ↗; after an hour with nothing back it offers Close here and the Agents sidebar's Cloud row turns dim **quiet** at the same moment. The Cloud row's age now counts the last push (t-cd57). Daemon release.

## [0.68.3] - 2026-11-18

- Fixed: **Import results** and **Check & merge** refused a cloud close whose DECISIONS.md row was written without bold (`| 2026-11-18 | t-xxxx: … | … |`), sending a correct ticket to a local close. Bold is now optional; the protections stay (rows only added, 1-3 of them, each naming the ticket, no control characters). A fresh project's first decision is accepted too, when the PR creates DECISIONS.md with exactly the header `sprint start` writes (t-00d3).

## [0.68.2] - 2026-11-18

- Fixed: in a project whose default branch is `master` (or anything but `main`), every close gate failed to find its diff base: the gates, `pre-gate-check`, `skill-eval-scope`, `mutant-sweep` and the headless tools all used `merge-base HEAD origin/main`, so a cloud session had to work around it on every close. New **`sprint base-ref`** owns the rule (the merge-base of HEAD and origin's default branch: origin/HEAD, else main or master locally, else on origin), every tool uses it, and the gate docs name it. A message that said "no origin/main" now names the branch it looked for (t-99d2).

## [0.68.1] - 2026-11-18

- Fixed: on Windows, **Continue here** (`tkt land`) gave the land worktree its own copy of the ticket in a project that commits `.tickets/`, so the close there read and wrote the cloud's copy. Git Bash had rewritten the sparse-checkout pattern `!/.tickets/` into `!C:/Program Files/Git/.tickets/`, which keeps nothing out. That call now runs without path conversion, the stored pattern is read back, and land refuses, leaving nothing behind, unless it is exactly right (t-edda).
- Changed: a land worktree made by an earlier version with that converted pattern is recognised: `sprint complete`, `sprint gate-snapshot post` and **Finish** stop and print the one-line PowerShell repair (`git -C <worktree> sparse-checkout set --no-cone "/*" "!/.tickets/"`) instead of closing the wrong copy (t-edda).

## [0.68.0] - 2026-11-18

- Fixed: after End, Save & End, the idle reaper, Kill, or the agent exiting on its own, the ticket's card showed **● Working** for up to 10 minutes (on Windows, where no process can be checked) instead of **▶ Resume**. The Cockpit now gives each agent its session id (`COCKPIT_SESSION`), the "agent is on this ticket" heartbeat records it, and ending that session removes exactly its own heartbeat, so the card shows Resume at once on every OS. A heartbeat from another agent, or one with no session id, is never touched (t-25f1). Daemon release.
- Fixed: Resume on a tab whose End was still in flight, after the daemon had already ended the session, reopened the old end screen ("Ending without saving…") with nothing running. Resume now opens a fresh tab in that case; a tab that is still saving, running or idle keeps the plain switch (t-25f1).
- Fixed: a session's "done · waiting" line stayed on its card after Save & End until the next poll; it now goes when the session ends (t-447a, with t-25f1).

## [0.67.4] - 2026-11-18

- Fixed: closing a cloud ticket here (**Continue here**) wrote the close's DECISIONS.md row, LEARNINGS.md row and HANDOFF.md notes inside the land worktree. In a project that commits those files **Finish** refused ("uncommitted work?"); in one that ignores DECISIONS.md, Finish deleted the decision row with the worktree, silently. The close now writes them in the main checkout: `sprint gate-snapshot pre` names the path, and `sprint complete` and **Finish** refuse a close doc left in the worktree, naming each file and where it goes, with nothing removed (t-8bd8).
- Changed: in a land worktree, the close's HANDOFF.md notices (empty Current Focus, unchanged narrative) read the main checkout's copy (t-8bd8).

## [0.67.3] - 2026-11-18

- Fixed: in a project that commits its `.tickets/` folder, main was left with uncommitted ticket changes after every cloud ticket (the merge record, the GitHub trail, the close). **Check & merge** and the Manual close after a merge (**Test & close**) now commit just that ticket's folder, plus `HANDOFF.md` when canon's Recent block is its only change, as `chore: record <id> merge of #N` or `chore: record <id> close`, and push it to origin, never forced. Your other staged or changed files are left as they were. On another branch, a main behind origin, or a refusing hook or push, nothing is committed and one line says what to do. A project that ignores `.tickets/` is unchanged (t-8990).
- Fixed: **Commit and push** refused when a ticked file had become clean again (its change undone or already committed). It now leaves that file out, names it in a line and in the board's toast, and commits and pushes the rest; with every ticked file left out it still pushes what is ahead, or says there is nothing to commit or push (t-5273).

## [0.67.2] - 2026-11-17

- Fixed: a cloud ticket that recorded a decision could not be merged without closing it again on this machine. The cloud close writes its DECISIONS.md row after its evaluator grades, so **Import results** and **Check & merge** refused the PR ("does NOT match graded-head … DECISIONS.md"). They now accept a DECISIONS.md change that only adds table rows naming the ticket (one to three rows, canon's row shape, no control characters) and print each row they accept; an edited or removed row, a row for another ticket, or any other change still needs the close here (t-7d84).
- Changed: the cloud session is told to only add its DECISIONS.md row (no archive or mark there), and its last reply and `tkt export` say to use **Continue here** if Import results asks for a re-grade (t-7d84).
- Changed: when a PR changed after its grade, Import results says "Imported; the PR changed after its grade" and names the files; a Manual ticket's close steps (Worktree ready, Import results) include "test the change yourself" before `sprint complete` (t-7d84).
- Changed: the Agents sidebar's Cloud row no longer shows a tooltip over its own status line (t-7d84).

## [0.67.1] - 2026-11-17

- Fixed: closing a cloud ticket here (**Continue here**, `tkt land`) in a project that commits its `.tickets/` folder. The PR brought the cloud's closed copy of the ticket into the land worktree, so the card showed Done, the Cockpit showed "out on GitHub", the close read the wrong ticket, and **Finish** refused. `tkt land` now keeps `.tickets/` out of that worktree (git sparse-checkout, that worktree only), so everything there uses the main checkout's ticket and **Finish** works with no manual step (t-597f).
- Fixed: a gate's report could land in the worktree instead of the ticket. `sprint gate-snapshot pre --role <gate>` now prints the absolute path the gate must write its report to; `sprint gate-snapshot post` and `sprint complete` stop, naming the files, if a gate wrote a stray `.tickets/` in a land worktree (t-597f).
- Fixed: **Check & merge** (`tkt merge-pr`) said "the ticket has no github: … line" when the ticket's repo name differed from the origin's only in case (`todo-demo` vs `ToDo-Demo`). GitHub ignores case, and now so does canon; a different repo still does not match (t-59ab).
- Note: the land worktree's sparse-checkout sets `extensions.worktreeConfig=true` in the project's git config; it is harmless and stays after **Finish**.

## [0.67.0] - 2026-11-17

- Fixed: on Windows, every close step that ran a canon `.sh` tool from PowerShell (Copilot CLI's shell) opened Windows' "Select an app" dialog instead of running it. The close now runs them as `sprint` subcommands, which start Git Bash through `sprint.cmd` on any shell: `sprint pre-gate-check`, `sprint gate-snapshot pre|post`, `sprint evidence stamp|check`, `sprint subagent-log`. Each takes the same arguments and prints the same output as its script. The skills and gate docs name only these forms (t-96f1).
- New: `mutant-sweep` and `doc-check` have Windows launchers (`tools/mutant-sweep.cmd`, `tools/doc-check.cmd`), so the mutation sweep and the doc audit run from PowerShell too (t-96f1).
- Changed: `skills add sprint` offers the permission rule `Bash(sprint subagent-log:*)` (was `Bash(subagent-log.sh:*)`), so Claude Code stops asking at each gate log. A project that already has the old rule keeps it; it no longer matches and can be removed (t-96f1).
- Changed: Admin › Model tiers shows where **Save current as preset** saves on its own line under the Preset row, no longer squeezed beside the name box (t-96f1).
- Known: `skills.sh list` and `pipeline.sh resolve`, which sprint start runs, still open the app picker from PowerShell; run sprint start from Git Bash on Windows until t-a844.

## [0.66.0] - 2026-11-17

- New: `tools/gate-cases.sh replay` re-runs today's reviewer and evaluator (`claude -p`) on past commits whose gates missed something, in a separate clone under a live gate scope, and scores each call: caught, leak, tokens, minutes, cost. `--config split|folded` compares the two gates against one evaluator doing both jobs; `--summary` prints the table. Six cases from canon's history are in `tests/gate-cases/`. It spends money, so it never runs without `--yes` and `run` only lists it (t-b809).
- New: `canon-go headless-usage` reads the tokens, duration and cost from a `claude -p --output-format json` reply (t-b809).
- Changed: Admin › Model tiers shows each step's tag (your session, fresh subagent, light work) on its own line under the step name, on every card (t-b809).
- Changed: the Preset list marks **Balanced (default)**, and a fresh install's defaults now equal it: Spec check, Reviewer and Evaluator start on Sonnet 5.5 (were Sonnet 5), for Claude Code and Copilot CLI. Saved picks are untouched (t-b809). Daemon release.
- New: while a preset waits for Apply, Model tiers' step cards show it: a step that changes is outlined with "→ <model> on Apply", the others say "No change"; nothing is disabled, and Cancel clears it (t-b809).
- Changed: Save current as preset names the file it saves to (your own Model tiers file, shared by every project) (t-b809).
- Measured: folding the reviewer into the evaluator used about 30% fewer tokens and half the minutes per close on canon's own code, but the trial was inconclusive (today's split gates caught none of the original misses), so the close is unchanged (t-b809).

## [0.65.1] - 2026-11-17

- New: a Copilot CLI row in the Agents sidebar (ticket and scratch) leads with its own mark, a `>_` prompt on a violet tile, instead of a lettered "C". It is canon's own drawing: GitHub's brand rules need its approval for any public use of the Copilot mascot. Pi and Terminal keep their tiles (t-4358).
- Changed: the Cockpit's agent picker reads Claude Code, Copilot CLI, Pi; Claude Code stays the default (t-4358). Daemon release.

## [0.65.0] - 2026-11-17

- New: the Cockpit pane header has two rows. Row 1 shows the session's **Model** by name and its stage (`Model Sonnet 5.5 · plan`, then `· build` once the Build switch happens), then **Cache**, **LLM calls**, **Tool calls** and **Subagents**, each labelled; the font size stays on the right. Row 2 is the session's folder (the worktree, for a worktree session) on its own line. A Pi session shows the counts only. On a narrow pane the fields wrap among themselves and nothing is cut (t-45b1).
- Changed: the Cockpit daemon's `/sessions` rows carry the session's `model` and `stage` (t-45b1). Daemon release.
- Changed: Factory › GitHub's **Back**, **Play** and **All steps** take the accent hover like other sub-actions, and **Play** moves one stage every 3 seconds (was 5) (t-45b1).

## [0.64.1] - 2026-11-17

- New: Factory › GitHub shows the GitHub workflow as a looping flowchart (Send → Work → Guard → Return → Merge, and back to Send). **Next step** and **Back** move one box at a time, **All steps** shows the list, and **Play** moves one stage every 5 seconds, counting down, until you press anything else (t-a811).
- Changed: after Send to GitHub, the panel's "Run it in the cloud" puts the three ways to start a session (To Claude Cloud, Copy command, Copy prompt) inside step 2, each with its own line, so they read as one choice, not more steps (t-a811).
- New: click a card's ticket id to copy it ("Copied" shows briefly); it does not open the card. The card menu's Copy ID stays (t-a811).
- New: Admin › Model tiers marks each step as running in **your session** (Plan, Build), a **fresh subagent** (Spec check, Reviewer, Evaluator, Second eval) or **light work** (t-a811).
- Fixed: `sprint check-evidence` no longer stops with "illegal byte sequence" on macOS when an acceptance criterion has a character such as `›`, `é` or `—` near its start (t-a811).

## [0.64.0] - 2026-11-16

- New: after **To Claude Cloud** (or `tkt send-issue <id> --launch`), the ticket's Cloud row in the Agents list shows **starting**, with the working spinner and "cloud session launched, waiting for its first push", and the card's chip says "starting". Before, the row kept a still ring until the session pushed its branch. A plain send, or a session started from claude.ai/code (Copy command, Copy prompt), still reads "sent" until the first push (t-a7e0).
- New: hovering or focusing a Cloud row shows when GitHub was last checked for it and when the board next looks, for example "Checked GitHub 40s ago · next look in 20s", counted each second, and "checking now…" during a check (t-a7e0).
- New: `tkt github-status --json` adds `launched`, the time of the newest launch in the ticket's GitHub trail (t-a7e0).
- The board and the Cockpit daemon changed: after `canon update`, restart the daemon (Admin > Restart Daemon).

## [0.63.1] - 2026-11-16

- Security: the CI gate workflow that **Set up CI gate** writes now pins Node **22.23.5**, a security release of Node 22 (it pinned 22.23.4). A project that already set up the CI gate keeps its own copy of the workflow: re-run **Set up CI gate**, or change `node-version: 22.23.4` to `22.23.5` in `.github/workflows/` yourself (t-d600).
- Changed: `scripts/release.sh` (maintainers) runs `scripts/check-vendored.sh` first and refuses when a pinned dependency has a security release waiting, or when that lookup cannot answer; `CANON_RELEASE_SKIP_VENDORED=<reason>` skips it (t-d600).

## [0.63.0] - 2026-11-16

- Fixed: a Manual ticket sent to GitHub with `--manual-after-merge` now reaches **Check & merge** on its card after Import results. Before, the card stopped at "results ready" and offered Continue here, because the check for "the graded commit plus close docs" ran only for a closed ticket (t-788f).
- New: after the merge, such a ticket's card offers **Test & close** instead of ▶ Start: a form for who tested it and each step with Pass or Fail. **Record and close** records the test (`sprint manual-qa`) and, when every step passed, closes the ticket. A failed step is recorded and the ticket stays open (t-788f).
- Fixed: `sprint complete <id>` closes that ticket on your recorded test. Before, it ignored the id and said "No active sprint". It closes only when the merge is in your checkout, the merged PR head is the graded commit plus close docs, the cloud's evaluator passed, nothing but `[manual]` criteria is unchecked and your test record is fresh with every step passing; it ticks the `[manual]` criteria, citing the record. Anything else is refused and changes nothing. `sprint complete <other id>` while another sprint is active now refuses instead of closing the active sprint (t-788f).
- The board and the Cockpit daemon changed: after `canon update`, restart the daemon (Admin > Restart Daemon).

## [0.62.1] - 2026-11-16

- Fixed: a Cockpit session in a worktree now switches to the Build model after `sprint approve`, and a session started or resumed after the approval starts on the Build model. In a project that tracks `.tickets/` in git, the worktree has its own copy of the ticket, and `sprint approve` pins the plan there; the daemon read the main checkout's copy, saw no approval and never typed `/model`. It now reads the ticket's `plan.md` and `ticket.md` from the worktree the ticket is bound to (a worktree git knows about, with no links), else from the main checkout (t-874a).
- Changed: the end-user zip's size cap is now 4480 KB (t-874a).
- The Cockpit daemon changed: after `canon update`, restart the daemon (Admin > Restart Daemon).

## [0.62.0] - 2026-11-16

- Fixed: a Copilot CLI session in the Cockpit now switches to the Build model after `sprint approve`. The daemon reads Copilot's own session log (`~/.copilot/session-state/<id>/events.jsonl`, read-only), sees when Copilot's turn ends, then types `/model <build>` and the continue line, as it already did for Claude Code. Before, the session stayed on the Plan model (t-c723).
- Fixed: the close gates run on Admin's model under Copilot CLI too. `gate-snapshot.sh pre` now prints the model to dispatch each gate (reviewer, evaluator, spec check) with, e.g. `gate-snapshot: dispatch canon-evaluator with model: claude-sonnet-5.5 (Admin Evaluator default, copilot)`, and the close checklist says to pass it. Before, Copilot ran the gates on the agent file's floor model (`claude-sonnet-5`). New: `sprint gate-model <id> <reviewer|evaluator|speccheck>` prints the same line (t-c723).
- Changed: `sprint eval-verdict` refuses an eval report whose verdict line has another shape (`verdict: pass`, `**pass:**`, a heading) and leaves the fail count alone; the evaluator agent is told to start that line with `pass:` or `fail:` (t-c723).
- The Cockpit daemon changed: after `canon update`, restart the daemon (Admin > Restart Daemon).

## [0.61.4] - 2026-11-16

- Changed: the `> Platforms:` line canon writes into each project's `AGENTS.md` now tells agents to run canon's commands (`sprint`, `tkt`, `skills`, `canon`) exactly as written, never piped into `head`, `Select-Object`, a pager or a filter, because their output is the next step. On Windows they run from any shell, PowerShell included, through their `.cmd` shims, which start Git Bash; `.sh` scripts still need Git Bash. The old "never PowerShell or cmd" wording is gone. Projects pick up the new line on their next `canon update` or `skills.sh refresh` (t-fcb1).
- Changed: the sprint close checklist says the close gates run one after another, never in parallel (t-fcb1).

## [0.61.3] - 2026-11-16

- Fixed: a project that got canon's skills before version history was turned on no longer saves canon's skill folders (`.claude/skills`, `.agents/skills`) in its first commit or first snapshot. Turn on git and Save a first snapshot now add canon's ignore lines when those folders exist, and the snapshot refuses, saying why, while one of them is still not ignored. A failed Turn on git puts your `.gitignore` back exactly as it was; a `.gitignore` that is a link, a FIFO or unreadable is never changed (t-d8af).
- Fixed: canon's lines added to `.gitignore`, `AGENTS.md`, `.gitattributes` and `.tickets/.gitignore` always start on a new line, also when the file ends without a newline or in NUL bytes (seen on Windows after a crash); before, the first line could be glued to the last one and ignored (t-d8af).
- The board and the Cockpit daemon changed: after `canon update`, restart the daemon (Admin > Restart Daemon).

## [0.61.2] - 2026-11-16

- Fixed: `context-doctor` prints no Summary table and no lean/trim/overloaded verdict for a repo with no agent context; before, it could report `lean` for a repo it never audited. Its evals now cover the `--model 4|5` modes, the model-agnostic checks (checkpoint/pause, progress-claim grounding) and the Claude 5 checks, including an Opus 5 target (t-7e8c).

## [0.61.1] - 2026-11-15

- Fixed: the `context-check` skill no longer reads `context-findings.md`, a file it stopped writing when it moved to `context-check-report.md`. Every run now reports every current issue, including ones an earlier run already reported; the report's `**Trend:**` line carries the history. A `context-findings.md` left in a project by an older version is ignored, and can be deleted. Its evals now cover the report table, the history file (first run, trend line, 20-entry cap) and canon-managed vs project-local skills (t-c02a).

## [0.61.0] - 2026-11-15

- Security: in a linked worktree (a Cockpit or `tkt land` one), canon's shell tools no longer write through a link the branch planted. `tkt`, `sprint`, `evidence.sh`, `subagent-log.sh`, `gate-snapshot.sh` and the heartbeat refuse, with one line, a write when `.tickets`, a ticket folder, `.claude` or the file itself is a link or junction there; nothing outside the project is written. A main checkout's own links keep working. On Windows, the PowerShell link checks no longer paste a folder path into the command (a ' in a name could run as PowerShell). The Cockpit board and daemon follow in their own releases (t-f7e6).

## [0.60.3] - 2026-11-15

- Fixed: `tkt land` now names what its worktree lacks for a test run (the `ln -s` for `node_modules`, `CANON_TICKETS_DIR` when the worktree has no `.tickets/`), and canon's own board-spec runner stops with that fix in one line instead of reporting about ten false failures there; it also copies `CANON_TICKETS_DIR`'s tickets when set. Test suites that pin TMPDIR now keep their temporary folders inside it on macOS too; the close checklist says to take the post-gate snapshot before committing fixes (t-fff4).

## [0.60.2] - 2026-11-15

- Fixed: **Check & merge** for a worktree ticket no longer refuses a close in a project that tracks HANDOFF.md or DECISIONS.md. The close writes both after the evaluator grades (the Handoff narrative and the decision row), and the merge now takes them with the ticket's close record, naming them before it merges. Any other change after grading is still refused, and a merge from GitHub (Import results, merge-pr) still takes neither. A committed delete of LEARNINGS.md, HANDOFF.md or DECISIONS.md after grading is now refused (t-2a95).

## [0.60.1] - 2026-11-15

- Fixed: closing or switching a Cockpit tab no longer leaves another ticket's GitHub panel on screen. The right side now always shows the active tab's own view: its terminal, or its own Send, Sent or out-on-GitHub panel, whichever way you switch (tab strip, the prefix keys, the Agents sidebar) and whichever tab comes next when one closes (t-3786).

## [0.60.0] - 2026-11-15

- Fixed: the Send panel's **Commit and push** no longer stops at "Run git pull first" when origin has commits your branch lacks: it brings them in first (a fast-forward, or one merge commit when both sides have new commits; the same rules as Finish > Push), shows that merge before you confirm, then commits and pushes, so the send can go on without a terminal. If origin moves again before you confirm, nothing happens and it asks you to look again. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon). A force-pushed origin or a conflict in your own file is still refused, with nothing changed (t-420c).

## [0.59.0] - 2026-11-15

- Added: **presets** in Admin > Model tiers. A Preset dropdown at the top of the panel fills every step in one go: Balanced, Economy, Max quality, Checker ≠ builder, then any you saved with "Save current as preset…". Each level (top, mid, cheap) becomes the newest Opus, Sonnet or Haiku model for each agent Admin lists; a confirm box shows every change and adjustment before anything is saved. The dropdown reads Custom when your picks match no preset. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-f5fa).

## [0.58.0] - 2026-11-15

- Added: an optional **second evaluator** on another model. Admin > Model tiers has a **Second eval** step, Off until you pick a model (never the Evaluator's, never a Haiku model). With a pick, a high-risk close (or a ticket whose Sign-off says `| Second eval: on`; `off` skips it) runs `canon-evaluator` once more after the binding one passes, writing `eval-report-2.md`; `sprint eval-compare <id>` lists each criterion the two graded differently, and you decide. It never fails a close by itself; the binding gate still reads only `eval-report.md`. New commands: `sprint second-eval`, `sprint eval-compare`. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-864c).
- Changed: Admin > Model tiers is one bordered panel; the cards are numbered in the order a sprint runs them (1. Plan … 6. Second eval) with their pickers aligned; Copilot CLI is listed only when it is installed (or you already saved a Copilot pick); Read Copilot's models is a standard button that turns green on hover; the daemon and sessions panels say less (t-864c).
- Changed (events API): `eval.compared` {ticket, model, disagreements}; `gate.started` / `gate.finished` carry role `evaluator2` (t-864c).

## [0.57.0] - 2026-11-14

- Added: a **Spec check** before you approve a plan. A fresh read-only agent (`canon-spec-checker`) grades `acceptance.md` and `plan.md`: is each criterion testable and covered by a Test Plan line, does any clause rest on something nothing enforces, does each decision in the ticket show up, can the plan deliver it. It writes `spec-review.md` (READY or GAPS) and its findings go in the brief; it never blocks. It is the `spec-check` node of the pipeline (Lite skips it; a project can switch it off), and tickets approved before this update still close. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-9b13).
- Added: Admin > Model tiers has a sixth step, **Spec check**, per agent; an older saved registry starts it on your Reviewer pick (t-9b13).
- Changed (events API): `gate.started` / `gate.finished` carry role `speccheck` with verdict `READY` or `GAPS` (t-9b13).

## [0.56.0] - 2026-11-14

- Added: a Cockpit session runs on the Plan model until its plan is approved, then on the Build model (Admin > Model tiers, or the ticket's own `| Plan model:` / `| Build model:` on the Sign-off line). When the turn that ran `sprint approve` ends, the Cockpit types `/model <build>` once and a line that continues the build, only once the session is quiet at the prompt; `sprint approve` says so, or prints the `/model` line outside the Cockpit. Pi has no `/model` and keeps its model. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-3425).
- Changed: `Gate model:` now sets only the close gates, no longer the session's model (t-3425).
- Changed: Admin > Model tiers drops the "Not used yet" badges on Plan and Build, and notes when a Reviewer or Evaluator pick is the same as Build (never blocks) (t-3425).
- Added (events API): `implement.started` {ticket, session, agent, model, tier, source} when a session moves to or starts on the Build model (t-3425).

## [0.55.22] - 2026-11-14

- Added: Admin > Model tiers > Agent: Copilot CLI reads Copilot's own model list on a click (**Read Copilot's models**; no model is called, and each read leaves one empty session in Copilot's history), keeps its Claude and GPT models with their premium-request multiplier, and lists them in every step's picker; a failed read says why and keeps the last list. A Copilot CLI pick is now Copilot's own id (e.g. `claude-sonnet-5.5`) and the close passes it as is; your saved Copilot picks are converted once. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-aba6).
- Changed (events API): a successful read writes one `setting.changed` line, `copilot-models.read` (t-aba6).

## [0.55.21] - 2026-11-14

- Changed: Admin > Model tiers keeps one model per step and per agent: Plan, Build, Reviewer (advisory), Evaluator (binding) and Simple / Light work, each for Claude Code and for Copilot CLI (an Agent dropdown picks which). The reviewer and the evaluator can now run on different models, e.g. an Opus reviewer and a Sonnet evaluator; a Copilot CLI pick may be an OpenAI model. The binding evaluator is never a Haiku model (a Lite ticket still runs it on Haiku). Plan and Build are recorded now and used from a later release. Your saved settings carry over: your Review & Eval pick becomes both gates for both agents, your Simple / Light pick stays. Update canon and restart the daemon together (Admin › Restart Daemon): an older board reading the new settings falls back to the default gate model (t-8f6d, t-2cc8).
- Changed (events API): the Model tiers audit lines are named `model-tiers.save.<step>.<agent>` (e.g. `model-tiers.save.evaluator.claude`); the bare `model-tiers.save` now marks only a save that changed no default (t-8f6d).

## [0.55.20] - 2026-11-14

- Changed: the board and the Cockpit daemon compare two folders one way, `common.PathKey` / `SamePath` (the same rule as the shell's `canon_same_folder`: the same file, else the same key; `C:\x`, `C:/x` and `/c/x` are one folder). No whole path is lower-cased any more, so two folders that differ only in case on Linux are no longer merged. A session start returns the folder's own spelling, so a worktree in use stays held on a case-insensitive volume. The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-9d04).
- Changed: the board's start guard and the shell guard read one table (`tests/fixtures/folder-guard.tsv`): the board now also refuses `C:\\Windows` written with a doubled separator, and a one-letter top-level folder (`/c`) as a drive root, as the shell guard does (t-9d04).

## [0.55.19] - 2026-11-14

- Changed: canon's shell code compares two folders one way, `canon_same_folder` in `tools/platform-lib.sh` (the same file, else the same key: `C:\x`, `C:/x` and `/c/x` are one folder). `canon update` on a Windows zip install now recognises `%USERPROFILE%\.canon` however it is spelled, and the uninstaller lists a project registered in two spellings once, even without `cygpath`. The folder guard also refuses `C:\\Windows` written with a doubled separator (t-c8c6).
- Changed: `sprint token-spend`'s "No completed sprints" message names the event projects that did not match, beside the path list (t-c8c6).
- Added: the pre-gate's advisory `path forms` field names a new shell line that writes its own drive-letter rule or compares a `cygpath -u` result; it never fails the gate (t-c8c6).

## [0.55.18] - 2026-11-14

- Added: send a Manual ticket to GitHub on purpose. The Send panel shows a notice and a box, **Send it. Will test after merged** (off; Create issue waits for it); `tkt send-issue <id> --manual-after-merge` is the same in a terminal. The cloud gets the ticket without its `[manual]` criteria and with Manual off; Import results keeps your ticket Manual and open with those criteria back, and Check & merge then tells you to test the merged result, record it (`sprint manual-qa`) and close it (`sprint complete`). The Cockpit daemon changed: restart it after updating (Admin › Restart Daemon) (t-e790).
- Fixed: Finish's dialog no longer says Push will merge origin's branch in when origin was force-pushed; it says Push will refuse (nothing merged or pushed), which is what Push does (t-67f5).

## [0.55.17] - 2026-11-13

- Fixed: when a cloud PR merged on GitHub while a worktree ticket was merged here, local `main` and origin's diverged and canon said "Update it by hand: git pull" (Check & merge) or refused the push (Finish > Push). canon now merges origin's branch into the local one itself (a merge commit, never a rebase or force), resolves the conflicts in its own docs (`HANDOFF.md`'s Recent block and Scratch entries, `LEARNINGS.md` rows) and sets aside a local copy of an imported cloud ticket; any other conflict changes nothing and names the files. Finish's dialog says so before you push. A force-pushed origin is never merged into, and a branch that is only behind is fast-forwarded. The end-user zip's size cap is now 4352 KB (t-dde9).

## [0.55.16] - 2026-11-13

- Fixed: Check & merge on a worktree ticket in a project that tracks `.tickets/` (does not gitignore it) no longer refuses "no passing evaluator verdict" and then the uncommitted `ticket.md`: it commits the ticket's close record (`chore: record <id> close`, only files under `.tickets/<id>/`) on the branch first, and its preview lists them (t-a01e).

## [0.55.15] - 2026-11-13

- Added: `canon_path_key` in `tools/platform-lib.sh`, one pure-string key for a folder however it is spelled (`C:\x`, `C:/x`, `/c/x`, case of the drive letter, doubled separators, a UNC share), with a 41-row corpus (`tests/fixtures/path-keys.tsv`) that runs on any OS. `sprint token-spend` now finds a sprint when git, the events and the transcript spell the worktree three ways, and its no-match message prints each source's raw spelling. Slices 2 and 3 (t-c8c6, t-9d04) move the other comparisons onto it.
- Changed: the installers no longer tell you to `git init` when you run them in a folder that is not a project (the Cockpit's Project page does it).
- Fixed: the end-user zip no longer ships the contributor research report (it had pushed the zip over its size cap).

## [0.55.14] - 2026-11-13

- Changed: the four tiles at the top of the Cockpit's Admin page (Registered projects, Running agents, Needs you, Active projects) are about a third shorter (58px instead of 85px): less padding, a 20px number and a tighter label. They keep their colours and stay on one row. Board only; no daemon restart needed.

## [0.55.13] - 2026-11-13

Run `canon update`, then restart the daemon (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version. Update both together: a `canon-go` older than this release refuses a `sprint.cost` event that carries the new fields, so the cost record for that close would be lost without a message.

- Added: when `sprint complete` records what a ticket cost, it also records the model that built the change (the one with the most implementation tokens in Claude Code's transcripts, `builder` on the `sprint.cost` event) and, when the reviewer or the evaluator ran on that same model, prints one advisory line, for example `note: the reviewer and the evaluator ran on claude-sonnet-5-5, the model that built this change, so neither is independent of it`, and records `same_model`. It never blocks a close. A builder that cannot be read (no transcripts, as under Copilot or Codex, or a model name that is not a plain id) gives no line and no field.

## [0.55.12] - 2026-11-13

Run `canon update`, then restart the daemon (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.

- Security: a web page open in your browser can no longer make the board or the Cockpit daemon do work. It could fire blind requests at `127.0.0.1` in a loop, and each one ran git or built the 2.5 MB tickets reply. The board now answers 403, before any work, to any `/api` request that the browser marks cross-site or that carries a foreign Origin, and the daemon does the same for its reads (`/sessions`, `/changes`). `curl`, the `canon` commands, the board's own pages and the Cockpit's tabs are unaffected, and so are previews of static deliverables. A client that sends its own non-loopback Origin (a VS Code webview, say) now gets 403 on `/api`.

## [0.55.11] - 2026-11-13

- Fixed: on a project with Git off, pressing + sprint, then Turn on, then Register now shows the spinner and "Adding sprint…" on the + sprint button until it finishes (the card was rebuilt after Turn on, so the spinner landed on a button that no longer existed). The Git icon of a project with Git off is now greyed, and lights up on hover. Board only; no daemon restart needed.

## [0.55.10] - 2026-11-13

- Added: Factory > Pipeline draws the Sprint progress card beside "Preview a ticket": for a Normal, Lite, Manual or Manual + Lite ticket it lists every step, with skipped rows struck through (`skipped · Lite`, `skipped · Manual`, `skipped · Lite + Manual`), Your test as `waiting for your test`, the Evaluator as `read-only audit` (or `Haiku` on Lite), a node the project switched off as `off in this project`, and on Manual the close line that your sign-off reads your record back. It sits to the right of the list on a wide page (sticky) and under the chips on a narrow one, and sends nothing. One function, `progressCardHtml`, draws it, so a ticket's live card (t-5ef8) can reuse it. Board JS and CSS only: no daemon release (t-2755).

## [0.55.9] - 2026-11-13

- Added: after Turn on for a project, a second dialog offers a first snapshot of its files: it shows the file count, size, top folders and any file over 5 MB before anything is staged, runs the secret scan on the staged files, and saves one commit (`chore: first snapshot of this folder`) only when it is clean. A finding saves nothing, lists `path:line (rule)` (never the value) and offers to ignore those files and save the rest. Not now saves nothing and nothing is pushed (the push offer is t-4d6a; offering the snapshot again later is t-63bb). New routes `GET`/`POST /api/first-snapshot`. The default `.gitignore` canon writes now also ignores `.env`, `.env.*`, `*.pem`, `id_rsa`, `id_ed25519` and `.claude/settings.local.json`. Go changed: daemon release (t-a854).

## [0.55.8] - 2026-11-13

- Added: `sprint complete` now records one `sprint.cost` event per closed ticket (planning, implementation and gate tokens, cache reads, turns, gate runs, models; numbers only, no text) from Claude Code's transcripts and prints one line: `cost: 576k tokens (gates 533k, 93%), 3 gate runs`, with a plain note when gates took more than half. It is silent when no transcript turn falls inside the sprint, and a repeat writes nothing. `sprint token-spend` shows a ticket's row from the event when its transcripts are gone (they are kept about 9 days). `sprint token-spend --ticket <id> --record` is the command behind it. Go changed (the new event kind): daemon release (t-7e26). Not yet: the Tower and Logbook reading it, and the gate-cost budget hint.

## [0.55.7] - 2026-11-13

- Added: Manual mode, a second user-set ticket option beside Lite. `tkt manual <id> on` (or the board's New Ticket **Manual** chip, the ticket modal's Manual switch; a MANUAL badge shows on the card) marks a ticket you test by hand: the advisory reviewer, the mutation sweep and the full-suite stamp are skipped, the wrapup gates still run unless Lite is also set, `security-review` always runs, and the evaluator stays but runs read-only, checking your recorded testing (`sprint manual-qa`) against the diff and the acceptance. `sprint check-evidence` waits for your test ("waiting for your test") and refuses Manual mode for a high-risk plan or a gate-file change; the close question reads your record back and your yes is the sign-off. `sprint complete` itself refuses a Manual ticket without a fresh record (a passing step) or for work Manual mode is refused for. `tkt send-issue` refuses a Manual ticket. Factory > Pipeline gets a "Preview a ticket" bar (Normal, Lite, Manual, Manual + Lite) that shows what each skips from the new `skip_on` and `only` fields in `skills/sprint/pipeline.yaml` (read by `tools/pipeline.sh` and `GET /api/pipeline`), with a locked Manual-only `your-test` row. Go changed: daemon release (t-51c6).

## [0.55.6] - 2026-11-12

- Added: the user's manual testing is now something the evaluator is guaranteed to see. `sprint manual-qa <id> --by "<who>" --step "<what>|pass|fail|n/a" ...` writes `.tickets/<id>/evidence/manual-qa.md` (HEAD, time, who, one row per step); `sprint check-evidence` lists it (fresh when its HEAD is the graded commit, like a log), refuses a stale, failing or malformed one, and refuses to clear the dispatch while a criterion tagged `[manual]` in `acceptance.md` has no fresh record, printing the question to ask and the command to record the answer. `eval.md` tells the evaluator to read every non-log file in `evidence/`, grade `[manual]` criteria from the record plus one spot check, and report `Manual QA: ...`; the dispatch checklist pastes the pre-flight output into the evaluator's prompt. On the user's ToDo-Demo ticket the evaluator ran three times (about 93% of its tokens) because the by-hand testing was visible to nobody (t-aa24). Shell and docs only: `canon update` is enough.

- Fixed: a project recreated at the same folder path inherited the old project's history in HANDOFF.md's "Recent activity" block and in `sprint recent`, because the activity log is keyed by project path (the user's new ToDo-Demo showed three tickets that were not in it). A line now needs its ticket's folder in the project's `.tickets/`; closed, archived and compacted tickets keep their folder and their lines. A ticket created in a worktree of a project that tracks `.tickets/` in git has its folder there until the branch merges, so a worktree's own `.tickets/` counts too. An event with no ticket (a PR merged outside canon) is shown as before; an unreadable `.tickets/` keeps the lines (t-154b). Go changed: daemon release.

- Fixed: the ticket's Machines tab listed one cloud machine twice, a "cloud" row and an "other machine" row with the same Linux line: the cloud session's logs sit in `evidence/cloud/` (`tkt import-results`) and in `evidence/` (the merged PR). A log in `evidence/` that names a cloud row's machine now joins that row (its count added), so the tab reads one row, "2 evidence logs". A log of a different machine still gets its own row (t-42ed).
- Fixed: `tkt import-results` named "this machine" in its trail through `uname`, which under Git Bash on an ARM64 Windows VM mixes `ARM64` and `x86_64`. It now uses the same machine line as the evidence headers (`canon-go machine`, e.g. `Windows 11 10.0.26200, arm64 (canon runs as amd64, emulated), 4 cores, 6 GB`), `uname` only when the board has no `machine` (t-42ed). Go changed: daemon release.

## [0.55.5] - 2026-11-12

Run `canon update`, then restart the daemon (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version. Five fixes, most of them found on the Windows VM.

- Fixed: `sprint token-spend` printed "No transcript turns inside these sprints" for every Windows sprint. The events' `project` was stored as `C:/Users/...` (Git Bash converts a `/c/...` argument when it starts the native `canon-go`), while the project path and the transcripts' `cwd` were compared as `/c/Users/...`, so no turn matched. One awk function, `canon_awk_pkey` in `tools/platform-lib.sh`, now joins `C:\\x`, `C:/x` and `/c/x` (and a trailing slash) before any comparison, and the message says how many turns were read and which folders were compared when none match (t-134b). Shell only: `canon update` is enough.
- Fixed: the three Windows launchers of the gate files (`tools/sprint.cmd`, `tools/sprint-headless.cmd`, `tools/sprint-headless-eval.cmd`) are gate files now: they show under Gate files with the gate badge and a changed or missing one blocks `sprint complete`, like `tools/sprint`. On Windows the close runs through `sprint.cmd`, so an edited launcher could run a different script while `tools/sprint` still matched. The other launchers stay flag-only; the total of files checked does not change. Takes effect with the release that carries the new list (t-ee92). Go changed: daemon release.
- Fixed: Admin > Integrity's "Put it back" command now fits the install. A flat Windows zip install was told `canon update --reinstall`, which only repairs the versioned layout and refused with "this install is a git checkout" (it is not one). A git checkout shows `git -C <root> checkout -- <file>`, a versioned package `canon update --reinstall`, a flat Windows install `canon update` (it re-runs the installer, puts every file back and moves to the latest release), and any other flat install the `install.sh` line. `canon update --reinstall` on a flat install now says what that install is and names that command (t-a582). Go changed: daemon release.
- Fixed: Admin > Integrity stayed green ("Verified · 93 of 94 files match") when a file differed, with the red group and its note far down the page. The strip now turns the warning colour, reads "Files differ" with the count of differing files, and a note right under it names the first three files and says whether `sprint complete` is blocked (a gate file or prompt) or the change is only flagged (a script or launcher). A clean install is unchanged (t-dccb). Go changed: the page script is embedded in the board, so this ships with the next daemon release.
- Fixed: `sprint eval-verdict` in a linked worktree that holds its own `.tickets/` copy now says so on stderr, naming both paths, when that copy's `eval-report.md` differs from the main checkout's. A stale failing report there used to count a failure main never had (the 2026-11-05 false failures); which copy is read is unchanged. The gate case `eval-verdict-worktree-copy` is now a run case (t-6be7). Shell only.

## [0.55.4] - 2026-11-12

Run `canon update`, then restart the daemon (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.

- Fixed: machine facts now report the machine's architecture, not the binary's: canon ships only an amd64 Windows program, so an ARM64 Windows VM showed as `amd64` and its timings sat beside real x86 PCs. When canon runs emulated (x64 emulation on Windows ARM64, Rosetta on a Mac) `arch` reads `arm64 (canon runs as amd64, emulated)` in `canon-go machine`, evidence headers, `machine.seen` and the By-machine tables; a VM's row corrects itself on the next board start. A native Windows ARM64 build is not part of this (t-0317). Go changed: daemon release.
- Fixed: `check-evidence` showed an emulated machine's OS line cut at 80 characters with its brackets as `?`; it now shows up to 100 characters and parentheses (t-0317).

## [0.55.3] - 2026-11-12

Run `canon update`, then restart the daemon (Admin's **Restart Daemon** button): `canon update` fetches the new `canon-go`, but a running daemon stays on the old version.

- Fixed: Admin > Integrity checked only the 13 gate files and prompts, so an edited `tools/sprint.cmd` (or any other launcher or script) still read "Matches". It now compares every script and launcher the release ships (`exec_files` in the release's integrity list: `.sh`, `.cmd`, `.ps1`, `.bat`, shebang or executable-bit files a zip install carries) on every platform and flags a changed or missing one in a "Scripts and launchers" group, naming the file. Only gate files and prompts still block `sprint complete` (t-16f5). A script added to an install is not detected yet. The Windows check of this is on t-f066.
- Changed: `scripts/test.sh` starts the 20 longest suites first, so the full suite's median wall went from 360 s to 317 s on this Mac (-11.9%, 3 runs each); `--jobs` stays 8 (t-045f).

## [0.55.2] - 2026-11-12

Run `canon update`. Shell only: no daemon restart is needed.

- Added: `tools/evidence.sh stamp` now says so on stderr when you stamp `mutant-sweep`, `test-sh` or `board-spec` before the reviewer has written `review-notes.md`: the reviewer's fixes make that log stale. Measured in four days: 39 of 81 sweeps and 18 of 32 suite runs were taken first, 6.2 of 18.8 hours of stamped time. Advisory; the stamp, its log and its exit code are unchanged (t-c923).

## [0.55.1] - 2026-11-12

Run `canon update`. Shell only: no daemon restart is needed.

- Added: `tools/pre-gate-check.sh` now names an edit to an always-on agent file (`CLAUDE.md`, `AGENTS.md`, `PROMOTED.md`, `standards/efficiency.md`) with its first added lines, so a deployment note written into an agent-private file is seen at the close. Advisory; the watched files are `agent-file` rows in `tools/size-caps.tsv` (t-dc18).

## [0.55.0] - 2026-11-11

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program gained the `finding-classes` report, and a running daemon stays on the old one until restarted.

- Added: a finding that keeps coming back is now counted. The reviewer and evaluator end each finding with `class: <slug>` (one table, `tools/finding-classes.tsv`), `canon-go finding-classes` counts each class across the last tickets, and `sprint start` prints a line when a class has repeated: twice proposes a rule, three times a mechanical check. Advisory; counts begin with the first tagged report. This changes the Go helper, so it ships as a daemon release (t-70f2).
- Added: `tools/pre-gate-check.sh` now prints a size field before every close: `planned N files, changed M, +A/-D`, with the files `plan.md` does not name, any file or diff over `tools/size-caps.tsv`, and a new file with no test in the diff. It is advisory and never fails the check (t-835f).

## [0.54.1] - 2026-11-11

Run `canon update`. The secret scan changed; no program did, so no daemon restart is needed.

- Fixed (security): the secret scan no longer refuses an ordinary assignment whose variable name holds `secret`, `token`, `password` or `api_key` and whose value is a path (`SECRET_SCAN="$CANON_ROOT/tools/secret-scan.sh"`, `TOKEN_FILE="$HOME/.token"`, `secret_path="/etc/app/secret.pem"`). A value that only resembles a variable or a path at its start (`$DB_PASS-realsecret9`, `$uperSecret99`, `$HOME/Zq8vN2mK9xLp4Rt7`, `/Zq8vN2mK9xLp4Rt7`) is still refused, and a `Bearer` token is never exempt as a path. Shell only: no daemon restart is needed.

## [0.54.0] - 2026-11-11

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program changed (the worktree ignore list), and a running daemon stays on the old one until restarted. `canon update` also refreshes the pre-commit hook in your registered projects, which is how they get the secret scan.

- Added (security): `tools/secret-scan.sh` refuses a commit or a push that adds a credential. The canon-managed pre-commit hook scans the staged change in every project (run `canon update` or `skills.sh refresh` to get it in an existing project), and canon's own pre-push hook scans every commit pushed to any remote, so a secret added and removed again inside the range is still found. It looks for AWS, GitHub, Slack, Anthropic, OpenAI and Google keys, private-key blocks, `user:password@` URLs, JWTs, `Bearer` tokens, quoted password/secret/token/api_key values, and files named `.env`, `.claude/settings.local.json`, `*.pem`, `*.p12`, `*.pfx`, `id_rsa`, `id_ecdsa`, `id_dsa`, `id_ed25519`, `.netrc`; it prints `path:line: rule`, never the value. A placeholder or `canon:allow-secret` passes; `git commit --no-verify` and `git push --no-verify` override on purpose; there is no environment switch. See `docs/ci-security.md`.
- Changed (security): `.claude/settings.local.json` (Claude Code saves the commands you approve there, with any password in them) is in canon's `.gitignore`, and `skills.sh add`/`refresh` adds `/.claude/settings.local.json` to a project's ignore file.
- Changed (gates): the `security-review` gate also looks for hard-coded credentials and saved approvals in the diff and names every new dependency with why existing tools were not enough.

## [0.53.2] - 2026-11-11

- Fixed (canon): with the Cockpit daemon down, `canon wait` no longer prints `exited` and `canon sessions` no longer prints "No sessions running." The board answers an empty list marked `X-Cockpit-Daemon: down` and `canon` ignored the mark. Now `canon wait` exits 2 and `canon sessions` (also `--json`) exits 1, each saying the daemon is not answering and that the sessions are unknown, not none; a `canon wait` that is polling when the daemon goes down stops at the next poll. A live daemon with no session still gives "No sessions running." and `exited`. Shell only: no daemon restart is needed.

## [0.53.1] - 2026-11-11

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program changed, and a running daemon stays on the old one until restarted.

- Fixed (security): canon-go is built with Go 1.27.4 (the pin in `tools/canon-go/go.mod`), which fixes GO-2026-6859 in `net/http` (an HTTP/1 server using `MaxBytesReader` could panic when a handler read the request body while the response header was written). The board reads one request body that way (`internal/board/pipeline.go:309`, read in full before any header is written, so it does not itself race), and govulncheck reported the function reachable and failed the check on the public repo. The Go program changed, so the release needs the daemon release.

## [0.53.0] - 2026-11-11

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program changed, and a running daemon stays on the old one until restarted.

- Removed (API): `GET /api/cockpit-sessions` (the board's private sessions route) now answers 404. Everything reads `GET /api/v1/sessions`, which also takes `?root=<project path>` (and so do `/api/v1/sessions/{id}` and `/api/v1/sessions/{id}/state`) to keep one project's rows. The Go program changed, so the release needs the daemon release.
- Changed (canon): `canon sessions` and `canon wait` read `/api/v1/sessions`. `canon sessions --json` now prints the v1 body, `{"schema":1,"sessions":[...]}`, not the bare list; `canon wait --json` prints the v1 session body (`{"schema":1,"session":{...}}`, or `{"schema":1,"id":…,"state":"exited"}` once it has exited). The table and the state word are as before. A board that does not filter by project makes `canon wait --project` exit 2 instead of answering for another project. New helper `canon-go sessions-table`.
- Fixed (canon): every probe of the board's `/api/version` (`canon uninstall`, the package update, the launcher's wait for the board) ignores a proxy named in the environment, as the `canon` commands do since 0.52.0; the probe helpers live in `tools/platform-lib.sh`.

## [0.52.0] - 2026-11-11

Run `canon update`. Board pages and the `canon` command changed; no daemon program did.

- Changed (board): the board and the Cockpit now read the live sessions from the public `/api/v1/sessions` through one helper instead of the private `/api/cockpit-sessions`; the rows, the polling and what you see are the same. A test fails if a page file fetches either route itself. The private route stays for the `canon` command until it moves to the public API.
- Changed (release): the size cap on the end-user zip is 4224 KB (it was 4096 KB, in `tools/caps.tsv`); the zip had reached it, and this release adds the `canon events` and `canon sprint` commands and the sessions helper.
- Fixed (canon): a `CANON_COCKPIT_PORT` that is not a port number (`8899/x`, `1@host`) is refused by every `canon` command that talks to the board, with exit 2, instead of being put into the URL.
- Added (canon): `canon events [--limit N]` prints the newest activity-log events from `/api/v1/events` and `canon sprint <id>` prints a ticket's sprint snapshot from `/api/v1/sprint/<id>`, each as the API's JSON (`--json` is accepted); both are in the shell completions.

## [0.51.1] - 2026-11-10

- Fixed (sprint): the start checklist said a sprint that edits a gate file cannot close until a release carries it. That holds only while the edit is uncommitted on top of the release commit; once committed the integrity check is a notice (`not-from-release`) and the close goes on. The rule now says to commit the edit first.
- Changed (sprint): `sprint check-evidence` no longer calls a board-spec log or a Go mutation-sweep log stale because a shell suite changed that the command cannot run (only `go -C tools/canon-go test` with plain arguments counts for a sweep; a deleted or mapped suite, or a source that builds a `tests/` path at run time, keeps the log stale; `evidence.sh scope-audit` checks the last). A change to `tests/<x>.sh` that none of the log's sources names, directly or through another suite, leaves the log fresh and the line names the files; every other change, the full-suite and pre-gate logs and any other command stay stale as before, and the evaluator is still re-dispatched on any change to the graded head. Measured in t-8d45: one rerun of the suite took 5 min 21 s and of the mutation sweep 12 min 43 s, and a board-spec run takes 25 to 35 minutes (t-3a12).
- Changed (gates): a gate agent now returns only when nothing it started is still running, so its first completion notice is the final one, and the close logs a gate's usage from the final notice. The owner is `shared-gate-protocol.md`; both agent definitions and their Codex copies carry the same sentence, pinned by `tests/doc-mirror-parity.sh`.

## [0.51.0] - 2026-11-10

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program changed, and a running daemon stays on the old one until restarted.

- Added (API): `GET /api/v1/events` (the newest events of the project) and `GET /api/v1/events/stream` (server-sent events). A client that drops the stream and resumes from its last event id receives every event it missed, once, in order. Read only and local like the rest of `/api/v1`: no token, no CORS, at most 4 streams, and a cursor is checked before any file is read. `canon-go api schema` lists both. The Go program changed, so the release needs the daemon release.

## [0.50.0] - 2026-11-10

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the `canon-go` program changed, and a running daemon stays on the old one until restarted.

- Added (reports): `canon-go promoted-report` now ends with a Size table: the lines, words and approximate tokens of each file that holds a promoted rule and of the files read in every session (`standards/efficiency.md`, `AGENTS.md`, `CLAUDE.md`, `PROMOTED.md`), the lines and words that are promoted rules, and each file's cap where `tools/caps.tsv` has one. `--since YYYY-MM-DD` adds the words promoted since that day. Read-only; in your own project it shows `PROMOTED.md` against its 60-line advisory cap. The Go program changed, so the release needs the daemon release.
- Fixed (standards): the start checklist's P-071 tag now reads as a promoted line in `promoted-report` (it was never counted).

## [0.49.3] - 2026-11-10

Run `canon update`. Sprint instructions and standards changed; no program did.

- Changed (sprint): the start checklist now says a new `tests/*.sh` is added to `scripts/test.sh` in the same commit, and that a sprint editing a gate file cannot close until a release carries it. The close checklist says to run the pre-gate check early on a touched file with old shellcheck warnings, and that a reviewer `YES` does not clear its `Consider` items.
- Changed (standards): `efficiency-notes.md` gains nine rules from recent sprints (reads of repo-controlled paths, a changed gate label list, macOS bash 3.2 heredocs and awk locale, `git blame` dates after a mass edit, sentinel defaults, awk `ENVIRON`, bounded float parsing, rewriting a gitignored file).

## [0.49.2] - 2026-11-10

Run `canon update`. Shell tests and one sprint checklist step changed; the board and Cockpit programs did not.

- Changed (sprint): the start checklist now says to read an existing `plan.md` and `acceptance.md` before writing either, and to write no planning file for a ticket whose `sprint start` was refused (non-zero exit). `sprint start` already refused without touching the files; the missing piece was telling the agent to stop.
- Tested: a refused `sprint start` exits non-zero and leaves a `plan.md` with content unchanged, and a gate-log row written from a linked worktree lands in the main checkout's `.claude/subagent-runs.jsonl`, where `sprint complete` reads it.

## [0.49.1] - 2026-11-10

Run `canon update`. The board and Cockpit programs changed, so the Cockpit restarts on the next `canon update`.

- Fixed (board): a ticket folder from a cloned repo could make the board misbehave. A `ticket.md` that was a symlink to a file outside the project was read (its first heading and `status:` lines were shown), and a FIFO named `ticket.md`, `acceptance.md` or `plan.md` made every ticket list request wait forever. The board now reads only a regular file of at most 4 MB from a ticket folder: a symlinked, non-regular or oversize `ticket.md` leaves the ticket out of the list, and such an `acceptance.md` or `plan.md` is treated as missing. Found by the break-it check of the new `/api/v1`.

## [0.49.0] - 2026-11-10

Run `canon update`. The board and Cockpit programs changed, so the Cockpit restarts on the next `canon update`.

- Added (read API, slice 1): the board serves a read-only, versioned API at `/api/v1` on its loopback port, with no token: `sessions`, `sessions/<id>`, `sessions/<id>/state`, `tickets`, `tickets/<id>` and `sprint/<ticket>` (the latest recorded event of each of sprint.started, plan.approved, gate.started, gate.finished, gate.rejected, close.confirmed and sprint.completed). Tickets show only id, title, status, type, priority, created and closed: never a ticket's body, plan or acceptance text. Only GET works, a non-loopback Host is refused, and no response carries a CORS header, so a web page cannot read it.
- Added (`canon-go api schema [--json]`): prints the event kinds and fields and each route's response keys, from the same lists the board uses.
- Not yet: the event stream (snapshot, subscribe, resume) and the Cockpit's move onto these routes come in the next slices.

## [0.48.1] - 2026-11-10

Run `canon update`.

- Fixed (Factory > Pipeline): the tab showed its earlier copy after you changed a model in Admin (Admin's Review & Eval default read "Claude Sonnet 5" after you had set Sonnet 5.5). The tab now reads again each time you open it or switch to it. No Refresh button is needed.

## [0.48.0] - 2026-11-10

Run `canon update`. The board and Cockpit programs changed, so the Cockpit restarts on the next `canon update`.

- Added (Factory > Pipeline): the Cockpit's Factory page has a Pipeline tab. It lists the project's sprint pipeline in run order, lets you switch an optional step off, move the three wrapup gates (code-simplifier, code-reviewer, doc-audit) with their arrows, and Reset to canon's default. A change is saved in `canon-config/pipeline.yaml` at the project root (created on the first change; a dialog says so once). Locked steps show why they cannot be switched off, and each agent step shows its model from Admin with a link to change it. The board writes the file only after a scratch-project check, refuses a symlinked folder or file, and does not accept requests from other sites (403).
- Added (pipeline file): `skills/sprint/pipeline.yaml` is the one list of the sprint's steps and gates, read by `tools/pipeline.sh` (a project override `canon-config/pipeline.yaml` holds only what differs: `extends: canon-default`, `off: [..]`, `wrapup-order: [..]`). `sprint approve` pins the project's pipeline in `plan.md`, and `sprint complete` refuses a close where a removed step lacks its skipped row, its `Pipeline: removed` summary line or its event, or where the pipeline drifted from the pin. A ticket approved before the pin only gets a notice.
- Added (Windows): `tools/pipeline.cmd` starts the reader through Git Bash. The Windows run of the Pipeline tab is not yet checked.
- Changed: the mutation-test step says it needs python3 and is skipped with a reason when it is missing.

## [0.47.28] - 2026-11-09

Run `canon update`.

- Added (acceptance criteria): a behavior criterion may now read `When <trigger>, <system> <does response>.` `sprint start` seeds the style as a comment in `acceptance.md` (and the board's New-doc template carries it), the start checklist says to ask about an ambiguous trigger instead of guessing it, and the evaluator grades such a criterion by performing the trigger and quoting both the trigger and the response. It is optional: docs and files stay free text and nothing rejects free text.

## [0.47.27] - 2026-11-09

Run `canon update`.

- Changed (sprint close order): `security-review` now runs last, after the advisory reviewer and its fixes, on the final diff, so a fix made after it no longer ships unreviewed. The close is wrapup (code-simplifier, code-reviewer, doc-audit), reviewer, `security-review`, one mutation sweep and one suite stamp, then the evaluator. Step numbers are unchanged; the Wrapup Gates example, `wrapup/SKILL.md` and `docs/wrapup-gates.md` follow the same order, and a test fails if `security-review` returns to step 1.

## [0.47.26] - 2026-11-09

Run `canon update`.

- Changed (promoted rules): the 58 placed lines tagged `(t-…; class: …)` now carry a unique `id: P-nnn` (oldest promotion first); `promote-learnings` says how a line is tagged and how the next id is found, and the reviewer and evaluator prompts tell the agent to name the id when a finding falls under that rule. `canon-go promoted-report` counts a later ticket that cites the id as naming the class, so a rule that keeps failing can show as Failing again (t-f74e). Ids are matched as whole tokens, and `.git-blame-ignore-revs` keeps the id commits from resetting a line's promotion date.

## [0.47.25] - 2026-11-09

Run `canon update`.

- Added (sprint close data): `canon-go promoted-report [--json]` lists each promoted line tagged `(t-…; class: …)`, the day it last changed (git blame) and how many later tickets name its class in their review, eval or learnings text (a promoting ticket id alone is shown as a reference, not a recurrence). Read-only, no model call, no finding text printed; 0 means never written down, not never recurred. First slice of the promoted-rules report (t-1219).

## [0.47.24] - 2026-11-09

Run `canon update`.

- Changed (reviewer gate): the reviewer asks about the concerns whose findings actually block: Correctness, Guards that cannot fail (an assertion that passes with the fix reverted, a surviving mutant, a branch no test reaches), Security and trust boundaries, Error handling, Visual regression and Portability. Scope creep, dead code, unnecessary complexity and standards fold into one Hygiene line, Noted by default and Act On only for a broken rule in `standards/`. `sprint check-review-notes` and the close accept a report in the new shape or the old five-line one, so closed tickets keep valid reports; `canon-go gate-corpus` counts both sets of labels (t-0ca2).

## [0.47.23] - 2026-11-09

Run `canon update`.

- Added (sprint close data): `canon-go gate-corpus [--json]` reads the project's tickets and counts, from the fixed shapes of their review-notes.md and eval-report.md, the reviewer's verdicts and triage buckets (Act On, Consider, Noted, Dismissed), the template concern labels, the evaluator's verdicts and criteria statuses, by gate model and by month. Read-only, no finding text printed, no model call. It is the first stage of mining our own history into rubrics and a labelled data set (t-a05d).

## [0.47.22] - 2026-11-08

Run `canon update`.

- Added (sprint start and close, any project): `DECISIONS.md` is read by what applies and pruned by commands. `sprint decisions related <path|t-xxxx>...` lists the rows that name those files or tickets; `sprint start` prints the related rows (at most 8) for what the ticket names instead of asking the agent to scan the whole file (canon's is 706 KB); `archive <row-id> --by <t-xxxx>` moves one whole row to `DECISIONS-archive.md` byte for byte and `mark <row-id> <date> "<fragment>"` marks a partly superseded row, so neither is a hand edit; `sprint complete` prints a line when the closing ticket's row is over 600 characters. Nothing blocks (t-79bf).

## [0.47.21] - 2026-11-08

Run `canon update`, then reload the board window (the Logbook changed).

- Added (Logbook): the Promoted tab has a count bubble beside its name, like Learnings does: the number of entries the tab lists (the entries of PROMOTED.md, else the promoted rows with a destination in LEARNINGS.md and its archive), in a neutral colour because it is a record, where the Learnings number is amber because it is work waiting. Hidden at 0. The tab bar now scrolls sideways in a phone-width window instead of clipping a tab (t-2178).

- Added (sprint close): a gate eval set. `tools/gate-cases.sh add` turns a gate's miss into a case in `tests/gate-cases/` (a guard case runs offline in a scratch copy with the environment pinned; a reviewer or evaluator miss is recorded as data), `run` reports `gate cases N of N pass`, and `tools/pre-gate-check.sh` runs the set before any gate and fails the close when a guard stops catching its recorded miss. Three cases to start: the board spec's 0-test run, a stale evidence stamp, and the reviewer's mirror-push false positive; a fourth, `sprint eval-verdict` counting a stale report in a worktree's own `.tickets/` copy, is recorded and filed as t-6be7 (t-2178).

## [0.47.20] - 2026-11-08

Run `canon update`.

- Added (sprint close and start, any project): every finding is recorded. `tkt learn` now also collects `NOTICED:` lines and "not checked" items from review-notes.md, eval-report.md and summary.md into a `## Noticed and not checked` list in the learnings candidate (a sprint whose only findings are these now writes one), and `sprint complete` prints how many were routed to a ticket (`[t-xxxx]`), dismissed (`[dismissed: why]`) or left as lessons. `sprint start` prints one line offering `/promote-learnings` when the project's `LEARNINGS.md` has 5 or more UNPROMOTED rows. Nothing blocks; the close and start are otherwise unchanged (t-b360).

## [0.47.19] - 2026-11-08

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the board changed.

- Added (activity log): `canon-go gate-insights [--days N] [--json]` reads the log and reports, per project and machine, gate runs, minutes and tokens, the evaluator's first-pass rate and retries, the reviewer's verdicts and Act On items, evidence stamps and reruns, rejections and over-cap files (once per file per day). Two things are now recorded for it: an `evidence.stamped` event on every evidence stamp, and `act_on` on a reviewer's `gate.finished`. Read-only; the Tower panel, the propose step and the weekly run come later (t-9113).

## [0.47.18] - 2026-11-08

Run `canon update`, then restart the daemon (Admin's **Restart Daemon**): the board changed.

- Fixed (Cloud rows): after Import results on a cloud ticket whose sprint did not finish, its Agents-list row and card no longer show a spinning "working" state. The row is dim and says "imported; the cloud sprint did not finish: Continue here", and the card chip reads "PR #N · imported, sprint did not finish", with Continue here as before. A PR with no import still shows as working (t-b99b).

## [0.47.17] - 2026-11-08

Run `canon update`.

- Fixed (sprint close): `tools/pre-gate-check.sh` no longer exits 1 after a correct stamp when it runs in a checkout with no `.tickets/` of its own (a Continue here worktree, or a plain clone with `CANON_TICKETS_DIR`); it reads the log from the path `evidence.sh` reports, so a clean change prints its one line and exits 0 (t-08ea).
- Added (sprint close): `tools/pre-gate-check.sh <id>` runs `shellcheck`, `node --check` and `go vet` on the sprint's changed files before any gate and stamps one line as `evidence/pre-gate.log`; a failing tool stops the close, a missing tool reads `skipped | no <tool>`. The same line lists unreferenced symbols in changed files and every changed file the dead-code scan cannot read (advisory). `dead-code-scan.sh --changed <file>` reads declarations from the named files and references from the whole tree (t-014f).

## [0.47.16] - 2026-11-07

Run `canon update`. Issues you send from now on carry the new instruction; a cloud session already running keeps the old one.

- Changed (cloud tickets): a Claude cloud session no longer commits a `LEARNINGS.md` row, so its PR stops conflicting with every release that lands first; `tkt import-results` (and the board's Import results) adds the row on your machine instead, at the top of the table, uncommitted, and tells you which row it added or why it did not (t-8a0d).

## [0.47.15] - 2026-11-07

Board page: run `canon update`, restart the board (`canon`) and reload.

- Fixed (Cockpit): opening another ticket's tab while a ticket's Worktree picker is still loading no longer writes that ticket's worktree choice and lock into the other tab (t-c505).

## [0.47.14] - 2026-11-07

Board page and daemon: run `canon update`, end your sessions, restart the board (`canon`) and reload.

- Fixed (Continue here): a ticket closing in its `land/<id>` worktree now opens its session there. The Worktree picker no longer lists that worktree as "unavailable (branch not merged)" with no owner, and a new tab for it starts in that worktree, not on the main checkout, even when its saved worktree (`.cockpit-cwd`) is missing; a saved worktree or a later pick of Main still wins (t-8be9).

## [0.47.13] - 2026-11-07

Board page and daemon: run `canon update`, end your sessions, restart the board (`canon`) and reload.

- Fixed (Check & merge, worktrees): a worktree ticket no longer conflicts on `LEARNINGS.md` every time. When that is the only conflicted file, `tkt merge` keeps both sides' rows (newest first) and the newest `last run` line, runs the tests on the resolved files and lands exactly that tree; any other conflict still stops with the files named. **Push** in the Finish step first commits canon's own merge record for the ticket (`chore: record merge of <id>`), so the main checkout is not left showing modified files; your own edits stay as they are. A closed ticket's session tab now says it can be closed, and ending a tab whose session is already gone finishes at once (it waited 90 s) (t-27bc).

## [0.47.12] - 2026-11-07

Board page: run `canon update`, restart the board (`canon`) and reload.

- Changed (board and shell): one spinner and one busy button everywhere. Every spinner now turns once per second (they ran at 0.7 to 0.9 s) and is one shared ring; a busy button (Check again in Factory, Refresh, + skill, Turn on history, and the board's commit and create-worktree steps) shows it through one helper that always puts the button back, even if the request fails. `.btn` is defined once instead of twice: a disabled board button is now 45 % opaque (was 30 %), the board's buttons get the same 2 px focus ring as the shell's, and the shell's buttons fade on hover over 0.1 s (t-ae96).

## [0.47.11] - 2026-11-07

Board page: run `canon update`, restart the board (`canon`) and reload.

- Changed (board): a scratch session in the Agents list, Admin's Sessions table and the stopped list shows its agent's mark (the Claude mark for Claude, a lettered tile for another agent) with a small pencil badge, so you can tell the agent and that there is no ticket. A Terminal keeps its icon, and a scratch with no agent yet keeps the plain pencil (t-f183).

## [0.47.10] - 2026-11-07

Daemon and board: run `canon update`, end your sessions, restart `canon`, and reload.

- Added (Terminal): `su` is visible. The shell says `Full shell on: 10:00 left, type exit to leave.` when it starts, the Terminal's row in the Agents list shows `su · m:ss` counting down while it is on (amber in the last 30 s), and the "Approve the OS prompt" banner prints only when a prompt will really appear (sudo off, no prompt available or an Administrator window now get just the refusal). The daemon sends `su_until` on a Terminal's session row, read from the `terminal.su_*` events the Terminal already writes (t-a4f8). Daemon change: restart `canon` after updating.

## [0.47.9] - 2026-11-07

Board page: run `canon update`, restart the board (`canon`) and reload.

- Fixed (board): with the Terminal open below or beside the Board, the Board now takes only its own share of the window. Before, a lane ran under the Terminal, so its lower cards were hidden and, when they all fitted the full height, it had no scrollbar to reach them. Each lane now ends above the Terminal (also beside it) and scrolls (t-15d0).

## [0.47.8] - 2026-11-07

Board page: run `canon update`, restart the board (`canon`) and reload.

### Changed
- Agents list: the `+` beside a project's name is gone (it started a scratch session and read as a second way to add to the Cloud group); scratch sessions start from the Projects grid or the board's Scratch button. A Cloud row now takes you to that project's board and pulses the ticket's card instead of opening a session view that does not apply to a ticket running in the cloud (t-4456).

## [0.47.7] - 2026-11-06

Board page: run `canon update` and reload the board.

### Changed
- The Sent panel's steps are numbered: a list of three on top (create the `canon` Cloud environment once, with Copy domains / Copy setup script or `tkt cloud-env`; start the session and type the prompt; Import results, then Check & merge) and, on Windows, five numbered steps after To Claude Cloud (`Ctrl+.` `m`, `su`, paste, `exit` and `Ctrl+.` `x`, close the panel) (t-e28c).

## [0.47.6] - 2026-11-06

Board and `tkt`: run `canon update`, then restart the board (`canon`) and reload.

### Fixed
- A ticket closed here that only has a branch or a send left on GitHub no longer reads "working on GitHub" (Agents Cloud row) or offers Create PR (card): both say **closed here** and name `tkt take-back <id>`. A row with no activity for 7 days reads **stalled**. When the graded commit is already on `origin/<base>`, `tkt github-status` records the ticket as merged by itself and the row leaves (t-1148).

## [0.47.5] - 2026-11-06

Daemon and `tkt`: run `canon update`, then restart the daemon and reload the board.

### Fixed
- Check & merge on Windows: after a cloud merge, a `## Scratch` entry canon wrote in `HANDOFF.md` no longer stops the local branch from updating; the entry is put back after. A line you wrote still stops it, and the message now says so in plain words: the PR is merged on GitHub, your local branch was not updated, which file, and the steps (`git diff`, commit or `git checkout --`, then `tkt merge-pr <id>`).
- `tkt merge-pr <id>` on a ticket already merged only retries the local update (nothing is merged, recorded or logged twice). It replaces the `git pull` the refusal used to name, which aborted on the PR's untracked ticket files and led people to move `github.md` aside by hand (t-e7fb).
- Terminal: a pasted command no longer starts with `^[[200~` (the bracketed-paste marker): the prompt ignores the markers and switches the mode off at start and after `su` (t-e7fb).

## [0.47.4] - 2026-11-06

Board page: run `canon update` and reload the board.

### Changed
- Windows To Claude Cloud: the message walks through the steps, one per line: open the Terminal (`Ctrl+.` then `m`), `su`, paste, `exit`, close it (`Ctrl+.` then `x`, then Enter). The "Terminal cannot start a cloud session" line is gone (t-df13).

## [0.47.3] - 2026-11-06

Terminal page (daemon): run `canon update`, then restart the daemon and reload the board.

### Fixed
- Windows: Ctrl+V (and Ctrl+Shift+V) pastes in the Terminal and the Git Bash tab. It used to send ^V and paste nothing; right-click Paste was the only way (t-e566).

### Changed
- Factory › GitHub shows a spinner in the "Checks · checking…" header and on Check again while the checks run; the rows stay in place.

## [0.47.2] - 2026-11-06

Board page and `tkt`: run `canon update` and reload the board.

### Changed
- **GitHub readiness, step 2, as ordered sub-steps (`t-d287`).** Factory › GitHub (and `tkt github-doctor`) now show **2.1** the repository on GitHub, **2.2** origin points at it and **2.3** the first push (only while the repository is empty), each with its own status, one command and its own Copy button; a done step shows no command after Check again. The commands no longer use `&&` (Windows PowerShell 5.1 rejects it), and a wrong origin is fixed with `git remote set-url` instead of remove-then-create. The header counts required checks and names the optional test command apart ("2 of 2 required ready · 1 optional"). The Sent panel's hint is one line per button and names `tkt send-issue <id> --launch`; its "Copied." result puts "Close this panel once you have run the command…" on its own line.

## [0.47.1] - 2026-11-06

Daemon page and the Terminal: run `canon update`, restart the daemon and open a new Terminal.

### Changed
- **The GitHub readiness check says where its command runs.** A check that hands you a command to paste (the Send dialog and `tkt github-doctor`) now adds "The command below needs to be run from the project root."

### Added
- **Windows: `su` gives Git Bash, and `tkt send-issue --launch` runs in the Terminal (`t-353a`).** After the OS prompt (Windows 11 24H2+ with sudo switched on), `su` starts Git's `bash.exe -l -i` in the project folder inside the same terminal, ends it and everything it started at the ten minutes, and `tkt send-issue <id> --launch` runs with the Terminal's console attached. `su` refuses when canon was started from an Administrator window (Windows sudo shows no prompt to an elevated caller, so nothing would check that you are there), and says so before the OS prompt when Git for Windows is missing. The board's To Claude Cloud button still copies the line on Windows.

## [0.47.0] - 2026-11-06

Board page, daemon page and the board server: run `canon update`, restart the daemon and reload the board.

### Added
- **Cloud group in the Agents list.** Under a project's local agents, a `Cloud <n>` heading lists each ticket out on GitHub from the send until Check & merge lands it: the bare GitHub mark, the id, the age and a state glyph (a hollow ring when only sent, a spinning ring while the cloud session works, an accent **Results ready** pill when Import results is next, **Merge ready** when Check & merge is next, a dim ring when GitHub cannot be checked). A project with only cloud rows still lists them; a click opens the ticket on its board and starts nothing. The rows come from the new read-only `GET /api/remote-agents`, which answers at once from the board's 30 s status cache and refreshes in the background (the poll is once a minute per open project, 5 s while a status loads, never from a hidden page; a ticket waiting on you is re-asked after 5 minutes, not 30 s; a repeat poll with nothing new is an empty 304); `tests/sprint-check-poll-budget.sh` guards its cost. The GitHub mark's Octicons licence (MIT) and the GitHub logo note are in `THIRD-PARTY-NOTICES.md`.

## [0.46.5] - 2026-11-06

Shell tooling only: run `canon update`; no daemon restart is needed.

### Fixed
- A cloud PR whose only change since grading is canon's own **Recent activity block** in `HANDOFF.md` (`sprint complete` writes it after the evaluator, so every cloud run had it) now imports and merges as graded: `import-results`, the card's stage and `merge-pr` accept it, with no `tkt land --fix` detour. `HANDOFF.md` must be identical outside the block (CRLF ignored), the install's board must be able to strip it, and every line of the head's block must be of canon's own shape (its header, its note, and `- MM-DD HH:MM · <ticket> · <known event>` lines; free text, links or an unknown phrase are refused); any other change to the file after grading is still refused. The refusal now says what changed ("does NOT match graded-head …; since then it changes: <files>") instead of "the evaluator graded other code".

## [0.46.4] - 2026-11-05

Board page, daemon page and `tkt`: run `canon update`, then restart the daemon (the pane button is on the daemon page) and reload the board.

### Changed
- The Send panel's Sent view: "The card moved to In progress" (was "is in In progress"), one line saying what To Claude Cloud, Copy command and Copy prompt each do, a hover on the plain buttons, and the copy message ends "Then close this panel: the card on the board follows the session."
- Factory > GitHub, step 2 (a project with no GitHub repo): the doctor now asks GitHub whether `<your login>/<folder name>` exists and gives the command that fits. Origin points elsewhere and the repo exists: `git remote set-url origin https://github.com/<login>/<folder>.git` (the old placeholder `git remote add` failed with "remote origin already exists"). Origin points elsewhere and the repo is not on GitHub yet: `git remote remove origin && gh repo create "<folder>" --private --source="<folder path>" --remote=origin --push`, one pasted line. No origin and the repo exists: `git remote add origin …`; no origin and no repo: the create command as before. Origin already set to a GitHub repo that is not there yet (the `set-url` run before the repo exists) no longer shows a green "Repository found, and private" (an anonymous 404 was read as private); it shows the same remove-and-create command. A repo owned by someone other than the signed-in login gets no create command (it may be private to them). If GitHub cannot be asked (network, signed out) or the folder name is not a valid repo name, it keeps the safe `set-url` with a placeholder and says so.
- The pane's start button reads **▶ Run sprint** for a ticket session and **▶ Run agent** for a scratch session (was "Start sprint" and "Start agent"): shorter, and the board's hint messages use the same words.
- The Finish dialog reads origin's branch before it lists the commits a push would send (offline, it says so and shows what was last fetched), says "origin already had master; nothing was sent" when git reports nothing to send, and no longer shows the raw `tkt finish …` line in the Merged dialog's log.
- `sprint complete` also prints one non-blocking line when `HANDOFF.md`'s narrative has not changed since the plan was approved (the Handoff said "plan not approved yet" after the sprint had merged); `sprint approve` records what it read then.
- The Agents list's default-width row now reads **mark, ticket id, age, state**: the age no longer disappears, and the description (which used to be cut mid-word) shows only when the rail is wide enough (from about 280 px), then the agent type (from about 350 px). The title and detail are still in the tooltip.
- A Claude session leads with the Claude mark in its orange instead of a letter tile; a scratch session keeps its pencil, and Copilot and the others keep a lettered tile.

## [0.46.3] - 2026-11-05

Board page: run `canon update` and reload the board; no daemon restart is needed.

### Fixed
- The board's left rail no longer shows "## In Progress" as the Current Focus when `HANDOFF.md`'s Current Focus is empty; it says "No HANDOFF.md Current Focus found."

### Added
- The Logbook's Handoff tab shows **Recent activity** first: the lines canon writes from the activity log at plan approval, sprint close and merge (for example "t-c662 · sprint completed"), read-only. It appears only when canon wrote some.
- `sprint complete` prints one non-blocking line when `HANDOFF.md`'s Current Focus is empty, naming the wrapup step that fills it. It never refuses a close.

## [0.46.2] - 2026-11-05

Board page: run `canon update` and reload the board; no daemon restart is needed.

### Fixed
- A registered project whose folder was deleted no longer opens an empty window. Its card on the Projects page shows a ! beside the path with *This folder no longer exists. Restore it, or deregister the project (✕).* under it, reads nothing for it (no more blank "could not check this project's skills"), and disables › and Scratch; ✕ still deregisters it. Nothing opens it from any other entry point, and a launch restores no tab for it. When the folder comes back the card is normal again.
- A project whose skills have a problem Refresh can fix (for example a missing `.claude/skills` link) has its open button disabled until the card re-reads clean. A skills check that could not run never locks a project.

### Changed
- **+ sprint**, and opening a project that is not a git repository, first ask *Turn on version history?* (once per session per project), because the sprint skill's git pre-commit hook needs git. **Not now** goes on, and the Register dialog says the hook is skipped.

## [0.46.1] - 2026-11-05

Shell only: run `canon update` (on Windows, run the installer once more to reorder your PATH); no board or daemon restart is needed.

### Fixed
- Windows: an older canon folder ahead of this install on your PATH no longer runs an older `tkt` or `sprint` (a 0.37.0 `tkt` answered "Unknown command: send-issue"). The installer now puts this install's `tools` folder first in your user PATH (moved, never duplicated), and names any folder with a `tkt` that was ahead of it; it removes nothing and says nothing on a re-run with ours already first. `canon update` ends with one warning naming both folders when the `tkt` that runs is not this install's.

## [0.46.0] - 2026-11-05

Board page: run `canon update` and reload the board; no daemon restart is needed.

### Added
- After Check & merge on a worktree ticket, **Finish…** in the Merged dialog walks two steps, each its own dialog and button: **Push main** (the commits it sends are listed; a normal push, never forced, only that branch) and **Reset the worktree** (run in the worktree's folder, so nothing is typed or `cd`ed). The ticket's card shows **Finish** until both are done, with a small **dismiss** for someone who pushes and resets by hand. The same four actions are `tkt finish <id> --check | --push --yes | --reset --yes | --dismiss`.

### Changed
- The Check & merge dialog for a worktree ticket names its target: `Check & merge feat/x into main`, `Run tests & merge into main`, and the card button says which branch it merges into. The button also stays until the default branch has the work, even when the main checkout sits on a branch that already holds it.

## [0.45.0] - 2026-11-05

Shell only: run `canon update`; no board or daemon restart is needed.

### Changed
- Check & merge for a worktree ticket merges into the project's default branch (origin/HEAD, else `main` or `master`), not into whichever branch the main checkout happens to be on. When the checkout is on another branch the default branch moves by ref: nothing is switched or stashed, and your local edits stay as they are. A default branch checked out in another worktree is refused with that worktree named, before any test runs.
- New `tkt finish <id>`: `--check` lists the commits a push sends, `--push --yes` pushes the default branch to origin (never forced), `--reset --yes` resets the worktree once that is done. The merge's Next line now prints both commands chained with `&&`.

## [0.44.2] - 2026-11-05

Board: run `canon update` and reload the board: the Machines node changed.

### Fixed
- The Machines node shows a cloud machine whose evidence log arrives in `evidence/` (a tracked `.tickets/`), not only one under `evidence/cloud/`: a log whose machine line differs from every host row is its own row, labelled "other machine"; one naming a host's own machine adds no row (t-fb18).
- `tkt merge-pr` now reads the linked GitHub issue after the merge and closes it (comment "Landed in PR #N (merge <sha>)") if GitHub left it open; it says "issue #N closed" or "was already closed", and a failed read or close is reported while the merge stays recorded. The merge is recorded once: `merge-pr` and the board's `github-status` poll take a lock in the ticket folder, so there is one `MERGED` entry and one event (t-9807).

## [0.44.1] - 2026-11-05

Board page and daemon page: run `canon update`, reload the board and restart the daemon (Admin's **Restart Daemon**): the pane header's folder text and button changed.

### Changed
- The Agents sidebar shows one line per agent: icon, name, the agent type (Claude, Copilot), its age and a state glyph (a ring while working, a solid dot when done, a hollow dot when idle or not started, an orange **Needs you** pill). A scratch session shows a pencil. The tooltip is the ticket's title alone; the detail is the row's accessible name.
- The session pane is tinted toward the accent whenever it is the session you are looking at, and stronger while you type in it. (0.44.0 promised the focus tint but it never showed across the terminal's frame; the board now sets it itself.)
- The folder shown in the pane header is never cut when it fits, and a long path is shortened from the left so the folder name stays. The folder is the brightest text in the bar, the cache meter beside it a step softer, and **Start agent** stays on one line.
- Hovering a tab's id in the top bar shows the ticket's title and status (a scratch session's own title, also after a rename).
- The "Sent as issue" panel keeps To Claude Cloud, Copy command and Copy prompt, prints only the prompt, shows the first-time note only while Factory > GitHub is not ready, and tells you to run the command in the project's root folder by its path. A card whose launch command was copied shows a quieter **Started?** and asks before copying it again.
- A card waiting for its cloud session's first push is checked every 30 seconds instead of every 2 minutes.
- A card that is out on GitHub no longer shows a worktree chip: an old local session's lock made it say "Main checkout".

## [0.44.0] - 2026-11-04

Board page and daemon page: run `canon update`, reload the board and restart the daemon (Admin's **Restart Daemon**): the session pane's page changed.

### Changed
- The session pane is a rounded card with a hairline border that tints toward the accent while it has focus. Its header keeps the agent picker, Start, the session's folder, the cache meter and the font size; Kill, the model text and the state text are gone from it (End session's dialog has "End without saving", or "Just end" for a scratch session, and the Agents list shows the state).
- The session top bar no longer repeats the ticket title, the model or the cache meter: it keeps Back, the id or SCRATCH tag, the tab pills, Auto save and End session, plus a "Needs you" chip only when the agent is waiting. Labels are sentence case (Needs you, Auto save, End session).

## [0.43.7] - 2026-11-04

Shell tooling only: run `canon update`; nothing to restart.

### Fixed
- A cloud session on a project that tracks `.tickets/` in git now reports its machine: the issue's step 6 told the session to run `tkt export` and "push nothing else", which is right only for an ignored `.tickets/` (export pushes a `canon-results` branch there). With a tracked `.tickets/` export only writes `evidence/cloud/machine.log`, so the log stayed uncommitted and the PR never carried the Linux machine. For a tracked project step 6 now says to commit `.tickets/<id>/` on the PR branch and push it; an ignored project's text is unchanged.

## [0.43.6] - 2026-11-04

Shell tooling only: run `canon update`; nothing to restart.

### Fixed
- Check & merge no longer refuses a worktree ticket in a project that tracks `.tickets/` in git ("t-xxxx is open, not closed" although the worktree had closed it). `tkt merge` now reads the ticket's status, merged line and evaluator report from the worktree's own copy, which is where the close happened; with an ignored `.tickets/` the two copies were already equal, so nothing changes there.

## [0.43.5] - 2026-11-04

Board page and board program: run `canon update`, then reload the board. The Cockpit daemon is unchanged, so there is nothing to restart.

### Changed
- New Ticket no longer has a Worktree row: Sprint Start's Worktree section is the one place that choice is made. The saved `worktree_preference` is gone from the card, the ticket dialog and the rail, and a worktree is no longer listed as "reserved" (an old ticket file that still has the line loads fine; it is ignored).
- A session's top bar shows its state only when it needs you; working, idle and done are in the Agents sidebar, which frees the room.

## [0.43.4] - 2026-11-04

Board page only: no new program, so there is no daemon to restart. Run `canon update`, then reload the board.

### Changed
- A folded board lane's strip shows its card count as a clear badge (it was small muted vertical text), above the lane name and readable in every theme; past 99 cards it reads "99+" and the tooltip keeps the exact number (t-0a80).
- The Cockpit rail no longer draws a "Next steps:" label over nothing when HANDOFF.md's `## Next Steps` holds only the end marker or an empty "1." (t-0a80); older HANDOFF files with a lone "1." are fixed too.

## [0.43.3] - 2026-11-04

Shell tooling only: no new program, so there is no daemon to restart. Run `canon update`.

### Changed
- A command refused during a close gate now says so in one line and one more, naming the gate's start time and project: "canon update: refused — a canon close gate (reviewer/evaluator) started at 14:02 in my-app is still registered. Run it again when it finishes; if no gate is running, it was interrupted and clears by 16:02." The scratch path, the HOME rule and the clearing how-to print only with `CANON_DEBUG=1` (t-11e6). Nothing about what is refused changed.
- `sprint start` seeds HANDOFF.md with a bare `## Next Steps`, not an empty "1." that showed in the Cockpit rail (t-11e6). Existing files keep theirs.
- Factory › GitHub (and `tkt github-doctor`) now gives a copy-and-paste `gh repo create` that names the project's absolute folder, so it works from any terminal and says which folder it publishes; on Windows the folder is in Windows form with a note to use a terminal opened after Git was installed, and the "no test command" text says `git update-index --chmod=+x` instead of `chmod +x` (t-11e6).

## [0.43.2] - 2026-11-04

Shell tooling only: no new program, so there is no daemon to restart. Run `canon update`.

### Fixed
- `skills.sh refresh` (and the Projects card's Refresh) repairs a project whose `.claude/skills`, `.agents/skills` or `.claude/agents` is a real folder where canon's link belongs (t-38ab). An empty one, or one holding only canon's own files (byte-identical copies, the kind Windows `ln` makes, or links into canon), becomes the link. A project-local skill or agent file keeps the folder, byte for byte, and each canon skill in it now serves its whole folder (`reference/`, `gates/`), not only SKILL.md. Refresh no longer prints "All up to date." over a problem `skills.sh status` reports: it prints `[needs attention]` with the folder to remove, and status says the same.

## [0.43.1] - 2026-11-03

Security fix for 0.43.0. The prebuilt `canon-go` program changed, both the board and the daemon part: after `canon update`, restart the daemon (Admin's **Restart Daemon**). If you use worktrees, update from 0.43.0 now.

### Security
- Linking a worktree no longer writes through a symlink or junction planted in it (t-f5e4). Found after 0.43.0: a branch or cloud PR whose worktree held `.claude/agents/canon-evaluator.md` (or `.claude`, `.agents`, `.gitignore`) as a link to a file outside the project could have that file overwritten with canon's agent text, created, or (a link where canon replaces a committed mirror) deleted. The daemon at a ticket's session start, the board's create-worktree and `tkt land` all link a worktree, so no user step was needed. Canon now refuses any write below a link or onto a non-regular file, says so in the link log ("is under a link" / "is not a regular file: left as is"), and the Go side opens files with `O_NOFOLLOW`. Both the Go and the bash (`skills.sh`) paths are fixed. Update from 0.43.0.

## [0.43.0] - 2026-11-03

The prebuilt `canon-go` program changed, both the board and the daemon part: after `canon update`, restart the daemon (Admin's **Restart Daemon**). A worktree made by an older canon is repaired at its next session start.

### Fixed
- Sprints in a worktree now close on canon's own reviewer and evaluator (t-74d8). A worktree created by the Cockpit, or by `tkt land` for a cloud close, had no `.claude/agents` link, so `sprint start` warned and the close fell back to general-purpose agents. The daemon now links a ticket's worktree to canon's skills and gate agents before it starts the agent, which also repairs a worktree made by an older canon at its next session start. The Cockpit links a new worktree, and `tkt land` links its worktree too. In a worktree, the ignore lines for these links now go to git's untracked `info/exclude`, never the tracked `.gitignore`, so linking leaves no change on the sprint's branch. A main checkout keeps `.gitignore`. When the gate agents are missing, `sprint start`'s warning now tells a worktree to run `skills.sh link-worktree <dir>`, not `skills.sh refresh`, which can rewrite tracked files there. The Go and bash sides of this rule are now held equal by `tests/worktree-links-parity.sh`.

### Added
- A Cockpit key for the Logbook (t-0d77): `Ctrl+.` then `k` opens the Logbook of the project on screen (in a split, the focused pane's), from the shell or from inside its board. With no project tab on screen (Projects, Factory, Admin) it says "Open a project tab first". It is in the key sheet (`?`).

## [0.42.0] - 2026-11-03

The prebuilt `canon-go` program changed, both the board and the daemon part (the Cockpit's session meter): `canon update` fetches it, then restart the daemon (Admin's **Restart Daemon**) so the meter change takes effect.

### Changed
- Polls cost less (t-c21a). `GET /api/tickets`, `/api/handoff` and `/api/git` send an ETag, and the board sends it back: an unchanged poll is an empty 304 (was 2.5 MB on canon's own tree), and the cards are not redrawn. A board in a Cockpit tab that is not on screen no longer polls; it loads as soon as it is shown. `/api/tickets` runs no git unless a ticket is bound to a worktree (was 2 git per request whenever the repository had a worktree), and `/api/git` runs one git process instead of five. The daemon's meter reads only the transcript lines added since the last poll instead of the whole transcript every 5 s. `/api/tickets`' `working` field now carries `at` (the agent's last beat, Unix seconds) instead of `age_s`, so the reply stays the same between beats. `docs/sprint-check.md` has the measured table (Polling budget), and `tests/sprint-check-poll-budget.sh` guards it.

### Fixed
- Logbook > Decisions opens canon's own DECISIONS.md (730 KB) instead of "larger than 512 KB" (t-40f8). The Logbook reads files up to 4 MB, and the tab shows the newest 150 decisions by date, from table rows and `##` sections alike (sections appended after a table included), with "Showing the newest 150 of N decisions" when it cuts. Two decisions on the same day now keep the order they were written in, for a table that is written newest first. The Projects card asks `/api/logbook` for `files=learnings` only, so its 30 s refresh reads LEARNINGS.md (30 KB) instead of every Logbook file (800 KB on canon).

## [0.41.0] - 2026-11-03

The prebuilt `canon-go` program changed (board only: the Logbook route and the board's Done/Discard): `canon update` fetches it; the daemon part is unchanged.

### Changed
- The board's Logbook has four tabs: Handoff, Learnings, Promoted and Decisions. Learnings lists only the rows still waiting for review (no filter chips, "Nothing waiting for review" when none); Promoted shows the `PROMOTED.md` rules with their ticket links and the line count against 60 (or, without a `PROMOTED.md`, the `LEARNINGS.md` rows marked promoted); Decisions shows `DECISIONS.md` newest first, as a table or as dated sections. The Learnings text names the right destination per project kind. `GET /api/logbook` also returns `promoted`, `decisions` and `learnings_archive`. Read-only (t-7f7c).

### Fixed
- Done or Discard on the board for a ticket in a worktree with its own `.tickets/` copy (gitignored) now copies the ticket's folder back to the main checkout, as `tkt close` does, so main no longer says `open` once the worktree is removed. If the copy cannot be made, the status is still saved and the board says why. The board runs it through the new `tkt copy-back <id>` (t-cb0a).

## [0.40.0] - 2026-11-02

### Fixed
- Closing a cloud ticket on this machine reads as steps. An import the cloud did not close now says so ("Imported; the cloud sprint did not close") and lists what to do: Continue here, open a session in the worktree, `sprint complete`, Finish, Check & merge. "Worktree ready" shows the same numbered steps with the worktree path on its own line, and tkt's output folded under Details. A conflicting PR adds a merge step first; Fix here adds a fix step (t-92f2).
- Until that close, the card shows **▶ Resume** and "closing in land/<id>" instead of an early Finish, and Resume opens a Cockpit session in the land worktree; Finish appears once the ticket is closed there (t-92f2).
- `tkt land --finish` deletes `land/<id>` when its head is already the PR's current head on origin (a conflict fix you pushed), and still keeps it, saying why, when it holds commits the PR does not or the PR cannot be read (t-92f2).
- The Cockpit starts a session in a worktree that has no `.tickets/` of its own (a gitignored `.tickets/` uses the main checkout's), and the rail no longer shows a false ".tickets/ is gitignored" block for it. A worktree whose own `.tickets/` lacks the ticket is still refused (t-6bae).

### Changed
- `/promote-learnings` writes its entries right the first time: every `PROMOTED.md` entry is one trigger and one action ("When <situation>, <do this>. (<ticket-id>)", one trigger per entry, never the ticket's story) and Apply writes the exact text the report showed; a row whose rule already exists is `dismissed (covered: <file>)`, never promoted; Apply carries out every decision, typed ones included, then re-reads `LEARNINGS.md` and `PROMOTED.md` and prints N promoted, M dismissed, K still waiting and the line count against 60. Four regression evals added (t-68dd).

## [0.39.0] - 2026-11-02

The prebuilt `canon-go` program changed (the board shows Check & merge for a worktree ticket): `canon update` fetches it; restart the daemon.

### Added
- A sprint run in a worktree ends with **Check & merge** on its card, the same button and dialog a ticket out on GitHub gets: the checks that run none of the branch's code, **Run tests & merge** (the tests on main + branch in a scratch copy), progress with **Stop**, then **Merged** or why not. Behind it, `tkt merge <id>` merges the worktree's branch into the main checkout's branch as one `Merge branch '<branch>'` commit holding exactly the tested files, after the evaluator's pass on the branch head; it refuses, changing nothing, on uncommitted changes in the worktree, a branch already in main, or a conflict (files named, with the way out). Main moves under the rules merge-pr already uses for local main, so a file you edited that the merge changes stops it. A ticket sent to GitHub still merges its PR (`tkt merge` runs `tkt merge-pr` for it). The worktree close now names this step, and the agent no longer opens a PR from a worktree.

## [0.38.0] - 2026-11-02

The prebuilt `canon-go` program changed (the board reads skill problems and runs Refresh, and writes the Recent activity block in `HANDOFF.md`): `canon update` fetches it; restart the daemon.

### Fixed
- Send to GitHub, from a Windows run: the Commit and push list no longer offers a ticket's own files unless the project tracks `.tickets/` in git (the issue carries them, and the cloud rebuilds the folder from it), and says so in one line; on Windows, To Claude Cloud's tooltip says it copies the command for PowerShell or Git Bash; a branch pushed within an hour of the launch reads "cloud session working" and offers no Create PR, which would race the session's own PR; Check & merge reads "Merge (no tests)" when there is no test command; the local main fast-forwards past a file git itself sees as identical (a CRLF copy under `core.autocrlf=true` left it behind); and `tkt export` records the cloud machine, so a cloud ticket's Machines node shows it (t-2560).
- A project's skill problems show on its Projects card, with a **Refresh** button that runs `skills.sh refresh` from the board (busy until it answers). `skills.sh status` now names every problem instead of one tag hiding another: a missing skill file, a row naming another copy, and a missing or wrong `.claude/skills` / `.agents/skills` link (a project copied from another folder had none, so agents could not load the sprint skill), plus the likely cause; `skills.sh status --json` is what the card reads. Admin > Logging's button reads **Export** (the row says it is one .jsonl file); the theme menu offers **Create a sample theme** until the themes folder exists, then a small **Show themes folder** link; the Machines node's header says "architecture" (t-6541).

### Added
- `HANDOFF.md` gets a **Recent activity** block written by canon from the activity log at `sprint approve`, `sprint complete` and the merge (`tkt merge-pr`, `tkt land --finish`): plan approved, each gate's verdict, closed, sent, imported and merged, newest first. Only the project's main checkout gets it, also when the command runs in a worktree, so merges never conflict on it; `tkt merge-pr` sets a block-only difference aside and writes it again. `sprint recent` prints the list anywhere; `sprint recent --strip-handoff` removes the block. `sprint approve` now records a `plan.approved` event, which nothing wrote before (t-2db7).

### Changed
- The Projects card's Logbook row is now **Learnings**: it says how many lessons wait for `/promote-learnings` and when the sweep last ran ("2 to promote · swept today"), "None to promote" when all are handled, and "Not needed yet" when the project has none; a click still opens the Logbook. The Branch row is gone (the branch is chosen per ticket). Admin's machine row is now **Host**: the hostname, with the OS, architecture, cores and RAM in its tooltip (t-8381).

## [0.37.0] - 2026-11-02

The prebuilt `canon-go` program changed (the board and the daemon both write the machine's host on each event): `canon update` fetches it; restart the daemon.

### Added
- Each ticket has a **Machines** node beside its docs: which computers worked on it, with the OS and version, architecture (arm64, amd64), cores and RAM. Every activity-log event now names the computer that wrote it (its hostname); the board records each computer's facts once in a new `machine.seen` event, when they change. Test-evidence logs name the OS, architecture, cores and RAM in their header (never the hostname), so a ticket worked in a Claude cloud session shows its Linux machine after `tkt import-results`. Admin shows **This Machine**, and `canon-go machine` prints the same line (t-c542).

### Changed
- Adding Sprint to a project (the Project tab, or `skills.sh add sprint`) no longer asks whether to list canon's skills folder in `.claude/settings.local.json`: from the board the question appeared in its launch terminal and stalled the add for 15 seconds, and the close gates no longer need it (they read canon's docs with Read, grep or awk). `skills.sh remove sprint` still offers to take out an entry an earlier version added (t-1ed8).

## [0.36.2] - 2026-11-02

### Changed
- A Lite ticket sent to GitHub now closes Lite in the Claude cloud session too: `tkt send-issue` marks it in the issue and `sprint import-issue` sets `demo: true`, so the session runs security-review and the evaluator (Haiku) and skips the reviewer. Before, the issue dropped the flag and the cloud always ran every gate. The mark counts only where `send-issue` writes it, so the same text in a ticket's notes or in an issue canon did not write (`tkt sync-issues`) never sets Lite (t-4d39).

## [0.36.1] - 2026-11-02

The prebuilt `canon-go` program changed (the daemon, the Terminal and the board): `canon update` fetches it.

### Changed
- The Start panel's worktree list stays short: Main, the ticket's own worktree, the selected one and its preferred branch stay in view; every other worktree folds under one "N other worktrees" line, like "N worktrees unavailable". A worktree whose work already landed in main says "merged · reset or remove" (t-c8f6).

### Fixed
- Cockpit claude sessions no longer offer Claude Code's greyed prompt suggestions: one Tab or Right arrow and Enter could send an agent-written line such as "push and open a PR". The daemon sets `promptSuggestionEnabled: false` in the session's own settings and `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false` in its environment; your Claude Code outside the Cockpit is unchanged (t-e115).
- Windows: in the Cockpit Terminal's prompt, Tab completes, Up and Down walk the history and Right at the end of a line no longer pastes part of the previous command: the prompt now reads each key itself, as on macOS and Linux (the console's own line editing is turned off while you type, and put back after each line). Any console that refuses the mode keeps the old line reading (t-c8ff).
- A ticket already sent to GitHub (from a terminal, or a board tab since closed) now has **To Claude Cloud** on its card, beside **Issue ↗**: it types `tkt send-issue <id> --launch` in a Terminal for you to send, as the Sent panel does. Before, only that panel offered it, so the board had no way to start the session for such a ticket (t-d7b7).
- In a worktree sprint, the Cockpit rail's **Ticket details** now opens the plan and acceptance live and editable, as the ticket's board card does (edits save into the worktree's copy, guarded against overwriting the agent's changes); it used to show them read-only (t-b3fc).
- The Logbook's **Learnings** table gives the Finding column the free width: a long "promoted → …" destination now wraps under its badge in a capped Status column instead of squeezing Finding to a few words a line, and a status that is not unpromoted, promoted or dismissed shows as **unknown** (the text is in its tooltip) (t-5036).
- In the Cockpit, a session's state (working, idle, needs you) now changes on the Agents list, its board card and the header chip together: all three read the Cockpit's one poll of the daemon instead of three polls ticking at different moments; the Save & End refusal names no agent (t-90f5).

## [0.36.0] - 2026-11-01

The prebuilt `canon-go` program changed (the board's settings helper; the daemon part is unchanged): `canon update` fetches it.

### Added
- `skills.sh add sprint` offers, opt-in and default no, to list canon's `skills` folder in the project's `.claude/settings.local.json` `permissions.additionalDirectories`, so a close gate that reads canon's docs with a regex `sed` never stops on a permission prompt. It also lets agents in that project edit canon's skills there, so neither `SKILLS_SH_ASSUME_YES`, the board's register flow nor a run without a terminal ever adds it; `skills.sh remove sprint` offers to take it out (t-5d4e).

### Fixed
- Close gates no longer stop on a permission prompt while reading canon's docs: a project's `.claude/skills` links outside the project, and Claude Code asks before a `sed` with a `/regex/` address there (a headless or cloud run denies it). The gates now read canon's docs with Read, `grep -n` or `awk`, which need no permission (t-5d4e).
- The Cockpit rail keeps its folded or unfolded state, and a width you dragged, when you press **← Board** and return to the session, or switch tabs. It used to unfold every time (t-0d2b).
- For maintainers: `scripts/release-daemon.sh --help` prints its usage; it used to publish a release, as did any argument other than `--dry-run`, which is now refused.

## [0.35.3] - 2026-11-01

The prebuilt `canon-go` program changed, the daemon included: after `canon update`, restart the daemon (Admin's **Restart Daemon** button) so a running one picks it up.

### Fixed
- A Cockpit session waiting at Claude Code's "trust this folder?" screen now shows **needs you**, not idle, and is never ended by the idle reaper or typed into by Save & End. Every new worktree is a new folder, so a worktree sprint's first start always stops there; Claude Code shows that screen before it loads canon's notification hook, so the daemon now reads it off the screen, as it already did for Copilot's menus (t-9874).
- A worktree sprint on a new project no longer leaves files behind that make `tkt worktree-reset` refuse: `skills.sh add` and `refresh` gitignore the close's run records (`.claude/subagent-runs.jsonl`, `.tickets/*/gate-snapshot.txt*`), the close commits `DECISIONS.md`, `HANDOFF.md` and `LEARNINGS.md` when the project does not ignore them, and `sprint complete` in a worktree warns about any of the three left untracked (t-ba62). Run `skills.sh refresh` (or `canon update`) to add the two lines to an existing project.

## [0.35.2] - 2026-10-31

The prebuilt `canon-go` program changed (the board part only): `canon update` fetches it; the daemon is unchanged, nothing to restart.

### Fixed
- The board no longer shows a closed ticket as In Progress because a stale worktree still has it in progress: a ticket whose session ran on the main checkout, or that is closed, cancelled or archived on main, is shown (card, plan and docs) from main; the card's divergence note still points at the stale copy (t-1aa7).
- `skills.sh add` never registers a project inside the system temp folder (`$TMPDIR`, macOS's `/var/folders/…/T` even with `TMPDIR` unset, Windows `%TEMP%`): such a folder is still set up, only not listed for `canon uninstall`, which edits every registered folder. Each change to the project list also drops folders that no longer exist and says how many (one on an unmounted drive counts as gone). `/tmp` and `/private/tmp` on macOS and Linux are still registered (t-acfa).
- For contributors: test runs no longer write your real project list (`~/.config/canon/projects`) or activity log (`~/.canon/events`); `scripts/test.sh` fails a run that changes the project list, and the board spec's own daemons use a scratch `CANON_HOME` (t-acfa).

### Removed
- The stale `ROADMAP.md`: what is planned lives in the tickets.


## [0.35.1] - 2026-10-31

The prebuilt `canon-go` program changed, the daemon included: after `canon update`, restart the daemon (Admin's **Restart Daemon** button) so a running one picks it up.

### Fixed
- The Cockpit session meter (new in 0.35.0) now shows: it read the transcript named after the daemon's own session id, but Claude Code names it after the conversation id the daemon passes as `--session-id` or `--resume`, so the meter never appeared in a real session (t-b1c8).

## [0.35.0] - 2026-10-31

The prebuilt `canon-go` program changed, the daemon included: after `canon update`, restart the daemon (Admin's **Restart Daemon** button) so a running one picks it up.

### Added
- Cockpit: an ambient per-session token meter (cache % of input, LLM calls, tool calls, sub-agents) in the session's top bar and the Agents sidebar tooltip, read from the claude transcripts token-spend already uses; nothing new is stored and there is no setting (t-d00c)

### Fixed
- The close never reports "pushed" for a commit that stayed local: it checks that a remote exists and the branch can be pushed, says when there is no remote (with the fix), needs `git push -u origin <branch>` for a branch with no upstream, and reports a detached HEAD as not pushed (t-e75d).
- The cloud setup script finds canon's reviewer and evaluator agents in either install layout and says on stderr when one could not be copied ("the close will run on fallback agents") instead of hiding it; `docs/setup.md` says how to check and to recreate an older environment (t-39a8).

## [0.34.0] - 2026-10-31

The prebuilt `canon-go` program changed, the daemon included: after `canon update`, restart the daemon (Admin's **Restart Daemon** button) so a running one picks it up.

### Added
- `sprint approve` and `tkt send-issue` name each capped file the plan's `## Files` lists that has under 10% left or is over its cap: `HANDOFF.md: 75 of 80 lines, 5 left: make room first`. The issue carries it at the top of "Working on this", so a cloud session sees it before editing. A file the meter cannot measure says so; an older board is skipped (t-cc88).
- The close checks every capped file before the evaluator (`sprint check-evidence`) and again at `sprint complete`: a file this branch changed that is over its cap refuses the close; one it did not change, a project with no `origin/main`, and `LEARNINGS.md` (learnings-sweep never blocks on it) only warn. In a linked worktree it measures that worktree (t-c990).
- Two activity-log kinds, `budget.warned` and `budget.exceeded` (the cap's name and numbers, never a path; stage `plan`, `send` or `close`), and a `cap_exceeded` reason on `gate.rejected` (t-c990).

## [0.33.0] - 2026-10-31

The prebuilt `canon-go` program changed (the board part only): `canon update` fetches it; the daemon is unchanged, nothing to restart.

### Added
- `canon-go caps` measures a capped file against one table, `tools/caps.tsv`: it prints `<name>: <used> of <limit> <unit>, <N> left` or `over by <M>` (exit 0 or 1; 2 for a bad table or file), with `--json` and `--list`. Units are words, lines between a marker pair, KB of file bytes and files, counted the same on every OS. canon's checklist and release-zip checks now read their caps through it, and a cap row that goes missing fails the check instead of dropping the cap (t-19bb).

## [0.32.1] - 2026-10-31

No change to the prebuilt `canon-go` program: nothing to restart.

### Added
- While a close gate (the reviewer or evaluator) runs, `canon update`, `skills.sh` and `canon uninstall` refuse your real home and canon home, so a gate's probe cannot re-link or rewrite your projects; they work again when the gate ends, or after two hours if it crashed. A scratch `HOME` and `CANON_HOME`, as every test pins, still go through. The comparison is by folder identity: a symlink, a `..`, a case or Unicode-form spelling, or a newline in a path cannot pass for another folder (t-b7df, t-9fb1). New since 0.32.0: strictly a minor change, released as a patch.

### Fixed
- The Send panel counts the same files as its warning (t-8ae5).
- A recovered ticket gets `runs: github` when a PR fixes its issue, and the PR lookup says when it read only the newest 100 (t-4b34).

### Changed
- For contributors: the release-zip size check counts file bytes (a 4096 KB cap; 3743 KB today) instead of disk blocks, so it reads the same on macOS and Linux. The block count made every cloud sprint close fail its stamp on Linux (t-0d96).

## [0.32.0] - 2026-10-30

The prebuilt `canon-go` program changed: after `canon update`, restart the daemon (Admin's **Restart Daemon** button) so a running one picks it up.

### Added
- `tkt merged <id> --pr N [--sha S]` records a PR merged outside `merge-pr`: it checks GitHub says MERGED and the head is on the base, then writes `merged:`, the `github.md` trail and the `github.merged` event. The board's GitHub poll (`tkt github-status`) does the same on its own, once, with `actor: system`; when a check fails nothing is written and the card shows a short warning. `sprint-check event` takes `--actor user|agent|system` (t-7c89).
- Check & merge says when this checkout's main has commits GitHub's main lacks ("Your local main has N commits that aren't on GitHub…"); `merge-pr --check` prints the count (t-7c89).
- `tkt close` run in a worktree that holds its own copy of the ticket (an adopted worktree, `.tickets/` gitignored) copies the closed ticket folder back to the main checkout's `.tickets/<id>/`, so main no longer stays `open` once the worktree is removed. Main's `.cockpit-*` files and its `github`, `runs`, `merged` and `cloud_status` lines are kept; a failed copy warns and never fails the close. Where `.tickets/` is tracked, or the ticket is main's already, nothing is copied (t-3abc).

### Fixed
- A second `subagent-log.sh` call with the same `--agent-id` replaces that run's row and writes no second `gate.finished`; `sprint gate-cost` counts each agent id once, the later measured row winning. The event keeps the numbers of the first call (t-7c89).

### Changed
- For contributors: the board spec's copy no longer carries this machine's git worktrees (`.git/worktrees`), and each run records the source's `git worktree list` in `machine-load.txt`, so a leftover worktree cannot fail a spec test that passes on the base copy (t-cab4).

## [0.31.0] - 2026-10-30

### Added
- `sprint token-spend [--last N] [--ticket <id>]`: where each closed sprint's tokens went (planning, implementation, gates) by model, with fresh input, cache reads and output kept apart. It reads Claude Code's own transcripts read-only and stores nothing; under other harnesses it says there is no data. First result over 40 sprints: the gates phase is 59% of fresh + output tokens (t-63a7).

### Changed
- `sprint gate-cost` groups rows logged under the old `high` / `highrisk` tier names as `high-risk` (t-63a7).
- For contributors: the board spec runs WebKit only on the 179 engine-sensitive tests tagged `@webkit` (Chromium still runs all 619), so a full run takes about 21 minutes instead of 36; the flaky list is empty and the guard refuses an untagged WebKit entry (t-23f6).

## [0.30.7] - 2026-10-29

### Changed
- The worktree picker's ".tickets/ is gitignored" note and Commit and push's agent-session note are easier to read: body text on the panel's own colour, red only on a left bar and the bold lead (t-3942).
- The Logbook's Handoff and Learnings tabs each start with one line saying what the file is and who writes it (t-3942).

### Fixed
- Board search: a file name or path (`settings.json`, `tools/tkt`) or a "quoted phrase" matches the text as typed instead of any ticket holding both words, `title:<text>` and `desc:<text>` search only the title or the description, and a title match sorts above the others in its lane while a search is on. Plain words search as before; the search tips show the forms (t-3942).

## [0.30.6] - 2026-10-29

### Added
- `sprint approve <id>` pins plan.md's `## Approach` by sha256 when the plan is approved, and `sprint complete` now refuses when the Approach changed after approval (a ticked box with no pin only warns) (t-0865).
- A `samples/` folder of canon's own samples, shipped in the release zip and never run by canon (t-4371): `samples/events/tail-closes` prints one line per `close.confirmed` and `github.merged` event, reading the activity log by the rules in `docs/plugins.md` (`tests/samples-events.sh` keeps it honest). `samples/plugins/` and `samples/executors/` hold their README until those APIs exist. `sample` is a starter tag in the Tags dropdown. `examples/` stays local-only.
- The Send panel's **Commit and push…** no longer ticks files an agent may still be writing (t-3741). With a live agent session in the project (a Cockpit session, or an agent working outside it on this ticket), a red note says so and every file starts unticked; a file written in the last 5 minutes starts unticked with a "changed 20s ago" label, session or not. Nothing else changes: untracked files stay unticked and an empty selection commits nothing. `tkt commit-push <id> --dry-run` adds a `mtime: <epoch seconds> <path>` line after each `file:` line (omitted for a file that is gone); the `file:` lines are unchanged. Documented in `docs/setup.md`.
- The worktree picker folds the tickets already out on GitHub into one collapsed "N tickets on GitHub" line, and a send with no PR and no issue activity for 3 days reads "no activity for N days" with a **Take back** button (the card's own dialog) (t-6f51). `tkt github-status --json` gains `issue_updated` (the issue's `updatedAt`, one `gh issue view` read, only while the stage is `sent`; `null` when unreadable). The Send panel numbers its steps when files are changed: a changed tracked file holds **Create issue** until Commit and push succeeds or "Send without these changes" is ticked; untracked files only get a note. `tkt send-issue` itself is unchanged (`docs/setup.md`).

### Fixed
- `skills.sh add`/`refresh` no longer leave stacked blank lines in AGENTS.md, and refresh removes pre-June `@<canon root>/skills/<name>.md` imports (t-351c).
- **Export .jsonl** writes your home folder as `~` in each event's `project` path (`~\work\app` on Windows), so a shared export does not carry your account name (t-71c8). The files on disk stay exact; no other field and no non-JSON line changes. Documented in `docs/sprint-check.md` and `docs/plugins.md`.
- A danger confirm in the Cockpit (Delete the activity log, Stop, ...) shows a red `!` instead of the green one (t-71c8).
- Delete's partial failure reads "1 file could not be removed: x" and "2 files could not be removed: x, y" (t-71c8).
- A Model tiers save writes one `setting.changed` line per changed default (`model-tiers.save.<tier>.<provider>` for any tier but Review & Eval), one for a change to other registry text, and none when nothing changed (t-71c8).
- `canon update` messages are plain sentences, not joined with em-dashes; exit codes are unchanged (t-71c8).
- The removal command `canon uninstall` prints for a shell rc file now matches the `<install>/current/tools` PATH line as well as `<install>/tools` (t-71c8).
- The folded lane stays at the board's right edge when few lanes show, and hidden lanes are remembered per project instead of once for the whole browser (t-0447, t-71c8). The old shared choice applies to a project until it saves its own.
- The worktree picker's new-issue row reads "A Cloud Agent works it" (t-71c8).

## [0.30.5] - 2026-10-29

Update with `canon update` (stop the Cockpit first), then restart the daemon (Admin's **Restart Daemon**): the board changed. Hidden lanes all fold into one thin lane at the end of the board, stacked top to bottom.

### Added
- The board has a **NOW** lane (t-0447): a ticket tagged `now` shows there, first, instead of in its status lane, with a status chip; In progress, then Open, then a muted Done group (a closed ticket stays 7 days after its `closed:` time, then shows in Done only). Canon never sets or clears the tag. Each lane header also has an eye button that folds the lane to a strip with its name and count; a click on the strip restores it, the choice is kept per browser, and one lane always stays shown. Board only (`docs/sprint-check.md`).

## [0.30.4] - 2026-10-29

Update with `canon update` (stop the Cockpit first). No daemon restart is needed.

### Fixed
- Check & merge on a PR that conflicts with its base now names the conflicting files and offers **Fix here** (t-ca00). `tkt merge-pr` (and `--check`) prints `conflicts in: <files>`, listed by `git merge-tree` from the fetched objects (git 2.38 or newer; nothing is checked out or run), and `next: tkt land <id> --pr N --fix`; the refusal and its exit code are unchanged. The board's dialog shows the files and the button, and `tkt land --fix` on such a PR says to `git merge origin/<base>` in the worktree and resolve those files before the gates. A draft keeps Mark ready; every other refusal keeps only Close.

## [0.30.3] - 2026-10-29

Update with `canon update` (stop the Cockpit first), then restart the daemon (Admin's **Restart Daemon**): the board changed.

### Added
- `canon update --reinstall [--to vX.Y.Z]` puts an installed release package back as published, so a changed gate file is restored (t-9df0). Admin > Integrity's restore hint for a release package is now this command.

### Changed
- `canon stop`, `canon restart`, the not-running messages and the "already running" line use one plain style, with no em-dash joins: "Stopped the Cockpit: the board and the daemon have exited.", "The Cockpit is not running on port 8899. Nothing to stop." / "Start it with: canon", "Stopped the daemon. The board had already exited.", "Restarted the daemon.". `canon wait`'s timeout line, `canon status`/`canon sessions` when the Cockpit is not running, and the "board does not support" line follow the same style. Exit codes are unchanged. The board's own start banner (`Canon Cockpit X listening on ...`) is left as is, since rewording it would need a new canon-go release (t-9a2d).

### Removed
- `subagent-log.sh` no longer writes the always-blank `session_id` and `transcript_path` keys, drops the `--session-id` and `--transcript-path` flags, and drops the unused stdin hook-payload mode. Old log rows that carry the keys still parse (t-d0f9).

### Fixed
- On Windows, `canon uninstall`, `canon stop` and the update guard now find the Cockpit daemon: it records itself in `%LOCALAPPDATA%\canon-cockpit`, a folder the scripts did not look in, so uninstall reported the daemon as an unknown `canon-go-win.exe` and refused (t-4872). Until you have this release, run `canon stop` before `canon uninstall`.
- A plain `canon update` on the current release says `canon is up to date (vX.Y.Z).` It no longer claims to have verified the package, which it never re-hashed (t-9df0).
- **A runtime folder in a single-tree install no longer makes `canon update` refuse** (t-c724). On a default install CANON_HOME is the git clone, so `cockpit/`, `events/`, `themes/`, `logs/` and the other data entries `pkg_is_data` names showed up as untracked changes. The update's clean-tree check now skips an untracked entry that `pkg_is_data` names; an edit to a tracked file or any other untracked file still refuses, changing nothing. Two tests keep it that way: every `pkg_is_data` name must be in `.gitignore`, and a board run in a scratch clone must leave `git status` empty.
  - A machine the old updater already blocks (it runs first, so it cannot read this fix): run `printf '/<folder>/\n' >> ~/.canon/.git/info/exclude` for each folder it lists, for example `printf '/events/\n/themes/\n' >> ~/.canon/.git/info/exclude`, then `canon update`.

## [0.30.2] - 2026-10-29

Update with `canon update` (stop the Cockpit first). **Restart the Cockpit daemon after updating** (Admin > **Restart Daemon**): the terminal's files are built into the daemon, so a daemon started before the update keeps the old terminal.

### Changed
- Close-gate reports, the Wrapup Gates rows and the gate-run log name the model with its id, e.g. `sonnet (claude-sonnet-5-5)`, not only the alias the dispatch passes, so a later remap of `sonnet` stays visible (t-7299).
- **The Cockpit terminal runs on xterm.js 6** (t-d689): `@xterm/xterm` 6.0.0 and `@xterm/addon-fit` 0.11.0 replace the deprecated `xterm` 5.3.0 and `xterm-addon-fit` 0.8.0, which get no more fixes. It brings upstream fixes for IME input, screen-reader selection, a memory leak and a new scrollbar. The keys send what they sent before: Option/Alt+Left/Right (word jump), Alt+Up/Down on Windows and Linux, and Ctrl+Backspace (DEL, not 6.0's ^H). The hand check on Windows (ConPTY, IME) and Linux is t-f04d; to go back, see `docs/ci-security.md` (Rolling back).

### Removed
- `tools/llm-call`, an unused single-shot LLM adapter (nothing in canon called it). The release zip also leaves out two developer-only files, `tools/vendored.tsv` and `tools/sprint-check-app/CLAUDE.md` (t-7299).

## [0.30.1] - 2026-10-29

Update with `canon update` (stop the Cockpit first), then restart the daemon (Admin's **Restart Daemon**): the board changed.

### Fixed
- **`canon uninstall --keep-data` in the versioned layout keeps all your data** (t-cb66): every data entry of the home (`cockpit/`, `events/`, `themes/`, `settings.json`, `integrity/`, `logs/`, `.canon-track`, `.canon-cache`), not only `cockpit/`; only `packages/`, `current`, the `tools` link and the lock files go. A plain `canon uninstall` still removes the whole home.
- `canon uninstall` in a home other than `~/.canon` with `CANON_HOME` unset now reads that home's data (its Cockpit registry, its `cockpit/`), not `~/.canon`'s.
- `canon uninstall` keeps the home, naming what it found, when `packages/` holds a `.tmp-migrate.*` folder (it may hold your files) or an entry canon did not put there, and takes the update lock, so it refuses while `canon update` runs.
- The integrity check (Admin > Integrity, and `sprint complete`'s gate) reads `.canon-track` from the home in the versioned layout, so `packages/main` shows as the main track instead of "not exactly at vX".

## [0.30.0] - 2026-10-29

**Restart the Cockpit daemon after updating** (Admin > **Restart Daemon**, or `canon stop` then `canon`): a daemon started before the update keeps running the old program, and the Cockpit shows it as out of date until it restarts.

### Changed
- **The board and the Cockpit daemon are one program, `canon-go`** (t-bdb0). Its first word picks the mode: `canon-go board [<port>]` (or no word) is the board, `canon-go daemon` the daemon, `canon-go --version` prints the build. It lives at `tools/canon-go-bin/canon-go` on macOS/Linux and `tools/canon-go-win.exe` on Windows, replacing `tools/cockpit-daemon/cockpit-daemon`, `tools/sprint-check-bin/sprint-check`, `tools/cockpit-daemon-win.exe` and `tools/sprint-check-win.exe`, which `canon update` removes once `canon-go` is in place. A Windows install is about 7 MB smaller, and each update fetches and verifies one file instead of two.
- The Cockpit's "out of date" banner now compares the daemon's source key, built into the program, instead of the file's time, so a board-only release no longer asks you to restart an unchanged daemon.
- Release assets are `canon-go-<os>-<arch>` (and `canon-go-windows-amd64.exe`) in one `canon-go-<key>` release; older installs keep fetching the `cockpit-daemon-*` and `sprint-check-*` assets their own manifest names.

### Known
- On Windows, stop the Cockpit before `canon update` (Admin > **Stop**, or `canon stop`): the one program is now both the board and the daemon, so while either runs Windows locks the file and the update keeps the old program (it says so).

## [0.29.0] - 2026-10-29

macOS and Linux only; Windows installs are unchanged (t-05c9). Update with `canon update`. No daemon restart is needed, but **stop the Cockpit first**: from this release `canon update` refuses while this install's Cockpit daemon or board runs, and never stops or restarts it for you (Admin > **Stop**, or `canon stop`).

### Changed
- **A release install is now a versioned package.** `~/.canon` holds `packages/<vX.Y.Z>/` (the release, no `.git`), a `current` link to the one in use, and your data beside them (`cockpit/`, `events/`, `themes/`, `settings.json`, `integrity/`). An update installs the new package, then switches `current` in one step, so a failed or interrupted update leaves the old version running. The two newest older releases are kept, and `canon update --to vX.Y.Z` of one of those switches back with no download. `canon update --to main` installs a clone in `packages/main`.
- **The first update of an older install moves it into this layout.** The clone becomes `packages/<tag or main>`, your data stays where it is, and `~/.canon/tools` stays as a link so existing PATH lines keep working. Project links, imports, git hooks, `~/.config/canon/install_path` and the PATH line are rewritten to name `current`, so later updates never touch them again. A migration that fails or is interrupted puts everything back.
- `canon uninstall` knows the new layout, and it keeps the home (and says so) when it holds files that are not canon's. A clone detached on a release tag no longer blocks it.

### Fixed
- A fresh install no longer fails when `CANON_HOME` is reached through a symlink (a dotfiles-managed `~/.canon`).

### Known
- Local, gitignored files inside an old clone (for example `.tickets/` of a developer checkout) move with it into `packages/`, and pruning an old release package deletes its folder. Keep your own files in the home, not in a package.
- An install that holds a `settings.json` cannot update with its old updater (it sees a changed tree and refuses). Move the file aside once, then put it back:
  `mv ~/.canon/settings.json ~/.canon/settings.json.bak && canon update && mv ~/.canon/settings.json.bak ~/.canon/settings.json`
- A kill (SIGKILL) in the middle of the migration can leave your files in `~/.canon/packages/.tmp-migrate.*`; they are not deleted, so move them back by hand.

## [0.28.2] - 2026-10-29

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the board's Integrity check lists one more gate file.

### Changed
- A normal sprint loads about 7k fewer tokens. The sprint skill and its close checklist drop a stale note and repeated wording, and the reviewer and evaluator gates no longer read the generic subagent-report guide or the browser-render detail unless a UI change is being rendered (that detail now lives in `reference/visual-verify.md`). Every rule a gate follows stays, and a fixed set of four known-verdict changes grades the same before and after.
- The close checklist no longer tells a user project to run canon's own `scripts/test.sh` or release steps.

### Added
- The sprint skill's evals cover the light close, the bugfix tier and skills-path lookup.

## [0.28.1] - 2026-10-28

Update with `canon update`. No daemon restart is needed.

### Fixed
- A cloud session that cannot finish its close now still comes back. The issue's steps tell it to run `tkt export <id>` anyway and to say in the PR which step failed and why. When nothing came back (an open PR, no results to import), the ticket's card offers **Close here**: it makes a worktree at the PR head (`tkt land`) after a confirm that says to use it only once the cloud session has stopped. `tkt import-results` names the same next step (`tkt land <id> --pr N`) when the PR carries no ticket.
- canon's own test suite can now pass in a Claude cloud session, which runs as root: the four terminal tests that need an OS password prompt skip there (canon correctly finds none for root), and the folder-guard test checks a system folder only where it exists (`/private/etc` is macOS-only).

### Changed
- `mutant-sweep` leaves out two kinds of low-value shell mutants: emptying a double-quoted string that is only variables (`"$root"`, `"$a/$b"`), and anything but line deletion on a line that only prints (`echo`/`printf`). The report says how many it left out (`skipped by rule: N`). On a large change of `tools/tkt` this cut the mutants from 343 to 241, so a close's sweep runs about 30% faster.

## [0.28.0] - 2026-10-28

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the board has new routes.

### Added
- **Commit and push…** in the Send to GitHub panel. When the send is refused for commits origin does not have, or warns about uncommitted files, the panel lists the changed files (new, untracked files unticked: one could be a secret), takes a commit message, and after a confirm that names the files and the branch commits exactly those files and pushes the branch to origin. Never forced; a branch origin does not have yet is pushed with `-u`; refused when origin has commits you lack (pull first). The send preview then runs again. From a terminal: `tkt commit-push <id> [--dry-run] [--file <path>]... [--message <text>]` (in the Cockpit Terminal it needs `su`, like `push-main`). New: `GET /api/ticket/<id>/github/commit-push-preview` and `POST /api/ticket/<id>/github/commit-push`, both refusing a cross-site Origin.

### Changed
- Factory › GitHub › Cloud environment starts with **Give Claude this repository** (install the Claude GitHub App on it: a private repository is invisible to cloud sessions without it) and ends with **Start a new session** after you change the setup script. The Checks count now reads "ready on this machine", since canon cannot see your cloud setup. The Sent panel names the same prerequisites, and `docs/setup.md` says both.

## [0.27.2] - 2026-10-28

Update with `canon update`. No daemon restart is needed.

### Fixed
- After **Check & merge** (or `tkt merge-pr`), your local main now catches up by itself in a project that commits `.tickets/`. Before, the files `tkt import-results` had written (the ticket's files, `.before-import/` copies, `.claude/subagent-runs.jsonl`) made every `git pull` fail with "would be overwritten by merge", and the Merged dialog did not say why. `merge-pr` now sets aside each file that is identical to the merged copy, the ticket's `ticket.md` when it differs only in canon's local fields (`github:`, `runs:`, `merged:`, `cloud_status:`, kept as they were), and the audit log (your local lines are appended after the merged ones), fast-forwards, and puts them back. Any other file that differs, or a staged one, leaves main where it was, and the output and the Merged dialog name each file and the `git pull` to run (in the Cockpit Terminal, type `su` first). It is still only ever a fast-forward. PR paths are untrusted: they are matched literally and never followed through a symlinked folder.
- `.tickets/<id>/.before-import/` (the copies `tkt import-results` keeps) is now in the `.tickets/.gitignore` canon creates (added to one canon created earlier; your own file is left alone), and `tkt export` never sends it.
- A cloud session's closing message now gives commands that run as written: `tkt import-results <id> --pr <N>`, then `tkt merge-pr <id>`.
- An import whose PR head is not the graded commit now shows on the ticket's GitHub tab as `import refused`, not `imported`.

## [0.27.1] - 2026-10-28

Update with `canon update`. No daemon restart is needed.

### Fixed
- A cloud sprint's run no longer needs a re-grade on the Mac for its audit log. A cloud session commits `.claude/subagent-runs.jsonl` after its evaluator graded, so `tkt merge-pr` and the card's Check & merge treated every clean cloud run as new code. `merge-pr`, `tkt import-results` and the card now accept lines **added** to that log (a changed, removed or binary log, a symlink, and every other file under `.claude/` still need a re-grade). `docs/setup.md` › Who grades what says why.
- When the cloud closed a ticket but its PR head differs from the graded head, the import dialog, `tkt import-results` and `tkt land` now name `tkt land <id> --pr N --fix`. Before, three messages sent you in a circle: the dialog said to use `land`, `land` refused a closed ticket and said to import first, and the import failed again.

## [0.27.0] - 2026-10-28

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the board has new routes.

### Added
- **Admin › Logging** (the Cockpit): what canon keeps and where (the real folder), **Keep for** (30 days by default, 90 days, 1 year; a shorter choice asks first and says how many days will go), **Compress files older than 7 days**, **Show in folder**, **Export .jsonl**, **Verify**, and **Delete…** (after a confirm; the new log starts with a `log.deleted` note). The log stays always on; Verbose session logging is on the same page. Settings are saved to `~/.canon/settings.json` and each change writes a `setting.changed` event. New: `GET /api/admin/logging` (with `/verify` and `/export`) and `POST /api/admin/logging` (with `/delete` and `/reveal`); every write needs a loopback `Origin`.
- `docs/setup.md` says what canon keeps on your computer and how to delete it.

### Changed
- Factory's Intake card says "none in the last 30 days" (the retention setting) instead of "never" when the log holds no sync.

## [0.26.0] - 2026-10-28

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the daemon now maintains the activity log.

### Added
- **Day seals and `canon log verify`.** The activity log (`~/.canon/events`) gets one seal per closed day in `seals.jsonl` (the day's line count and SHA-256, chained to the previous seal). `canon log verify` prints `intact`, `broken`, `missing` or `unsealed` for each day and exits 1 when a day was changed, deleted or reordered; `canon log seal` seals what is due. The daemon seals hourly, and so does the first event of each day. A seal shows a day was not changed after it was sealed; it does not show who wrote it.
- **Keep for is a setting.** `log.retention_days` in `~/.canon/settings.json` (30, 90 or 365). Sealed days older than 7 days are gzipped, and each removal writes a `log.pruned` event.

### Changed
- **The activity log is now kept for 30 days, not 90.** The first event written after you update, or the daemon at its next start, removes every day file older than 30 days (and records it). To keep more, set `{"log":{"retention_days":90}}` in `~/.canon/settings.json` before updating. Your first event files date from 2026-10-20, so nothing is that old until about 2026-11-19.

## [0.25.1] - 2026-10-28

Update with `canon update`. No daemon restart is needed.

### Fixed
- A project that commits `.tickets/` has no `canon-results/<id>` branch, so a ticket sent to a cloud session could not be brought back. `tkt import-results` now reads the closed ticket from the pull request's head, and `tkt github-status` reports it as results-ready. A pull request from a fork is refused, and a `gh` failure is reported with its reason instead of looking like "no results".
- The Claude cloud environment text says "Network access: Limited" with the domains added and Allow package managers ticked, and `cloud-env.sh` installs from `https://getcanon.dev/install.sh`.

## [0.25.0] - 2026-10-28

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the Terminal in the daemon changed.

### Added
- A project settings file: `.canon/settings.json` (shared with the team) and `.canon/settings.local.json` (yours; the board keeps it out of `git status` through the repository's own `.git/info/exclude`). The first key is `terminal.paging` (`auto`, `off`, or 5 to 500 lines). The file is read with size, depth and symlink limits, a bad file is reported by name and never overwritten, and the board writes only the local file, atomically, with mode 0600. See `docs/sprint-check.md` › Project settings.
- A **Paging** control on the Terminal's rail card, and a `paging` command in the Terminal (`paging off`, `paging auto`, `paging 20`) that changes the setting for that Terminal only. A Terminal reads the setting when it starts.
- `/api/settings` (GET, and POST for a loopback Origin) and a `setting.changed` event for each project setting saved.

### Fixed
- The source keys of the daemon and the board now list every package they are built from (`internal/term`, `internal/settings`), and `tests/src-key.sh` checks them against `go list -deps`, so a change to those packages re-keys the binary.

## [0.24.0] - 2026-10-27

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the daemon's event writer changed.

### Added
- The event log now records the actions that change things, as lines in `$CANON_HOME/events/YYYY-MM-DD.jsonl` (the file `docs/plugins.md` describes):
  - `close.confirmed` when `sprint complete` closes a ticket, with the plan's tier when its Sign-off names one;
  - `github.sent`, `github.results_imported` (a clean import) and `github.merged`, from `tkt send-issue`, `tkt import-results` and `tkt merge-pr`;
  - `setting.changed` when the Admin Model tiers page saves, applies, retires or removes (the Review & Eval default model before and after, never a source URL) and when the Verbose session logging switch changes.
  A command run from a terminal carries no `actor`, because it cannot tell a person from an agent; a Model tiers write from the Admin page carries `actor: user` only when it comes with a loopback Origin. Nothing in the app shows these lines yet: read them with any tool that reads JSON lines. `docs/plugins.md` also lists the kinds that are not written yet and why.

### Fixed
- A test of the board's Check & merge shutdown could fail under load; it now waits for the stub it signals instead of sleeping.

## [0.23.0] - 2026-10-27

Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the event writer in the daemon changed.

### Added
- A ticket you planned here (in progress, nothing working on it) can be sent to a Claude cloud session: the Cockpit's **GitHub · new issue** option now shows for it, and `tkt send-issue` accepts it. As it leaves it goes back to `open`, like any sent ticket.
- `tkt send-issue` (and its `--dry-run`, which the board's preview runs) now checks what GitHub can see, in the ticket's own worktree: commits that are on no branch of `origin` are refused, because the cloud session works from GitHub (push first, or add `--allow-unpushed` in a terminal), and uncommitted or untracked changes get a warning. Open tickets get the same checks.
- Events gain an optional `actor` field (`user`, `agent` or `system`: who caused the event, as opposed to `source`, the program that wrote it). Nothing sets it yet; older events simply lack it. `kind` and `source` are unchanged. See `docs/plugins.md`.

### Changed
- A full board-spec stamp now runs one pass per browser and repeats (up to 3) only for a browser whose first report the guard rejects: about 33 minutes instead of about 98. `--runs N` is still exactly N.

## [0.22.2] - 2026-10-27

Update with `canon update`. No daemon restart is needed: only a Cockpit board page changed.

### Fixed
- The board search with a list of ticket ids no longer shows nothing when one id does not exist. `t-43a2 t-1212` now shows `t-43a2`, and the count line says `1 of N · ignored t-1212`. This applies when every term is written as a full id (`t-` and four characters); bare terms and ordinary words such as `to do` search as before.

## [0.22.1] - 2026-10-27

Update with `canon update`. No daemon restart is needed: only the Cockpit pages and a gate doc changed.

### Changed
- In the Cockpit, `Ctrl+.` then `P` then `f` / `l` go to the first / last session tab of the project (they used to land on the Board), and the new `P h` goes Home to the project's Board. `P n` / `P b` are unchanged. The shortcuts sheet and key hint list them.
- The "More than one agent is working in this folder" banner stays dismissed once you close it: for that project, in that browser, also after the sharing restarts or the page reloads.

### Fixed
- A prefix action the Cockpit does not know no longer jumps to the last tab.
- Gate renders (the reviewer's and evaluator's headless Chrome check) no longer use your real Chrome profile or the macOS keychain, so they cannot raise a "Keychain Not Found" dialog on your desktop. The recipe is in `skills/sprint/reference/shared-gate-protocol.md`; projects get it with `canon update`.

## [0.22.0] - 2026-10-27

The Cockpit's Agents list keeps the order the agents were opened in, and a short bar in the theme colour marks the agent you are in. Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the daemon program changed, and a running one stays on the old order until restarted.

### Added
- A short vertical bar, in the theme's accent colour, at the left of the Agents row of the session you have open, including a scratch session that has not started yet. Admin, Factory, Projects and the Board alone show none.

### Fixed
- The Agents list no longer moves around. It follows the order the agents were opened; a project's group keeps its place while the page is open, and a failed refresh does not forget it.

## [0.21.4] - 2026-10-27

Shift+Enter inserts a newline in a Cockpit agent session. Update with `canon update`, then restart the daemon (Admin's **Restart Daemon**): the daemon program changed, and a running one stays on the old page until it restarts.

### Fixed
- **Shift+Enter inserts a newline in Claude, pi and copilot sessions** (`t-6aaf`): the terminal sent the same Enter for Shift+Enter, so an agent could not tell them apart and submitted. An unmodified Shift+Enter now sends ESC then Enter, the newline sequence agents accept. The restricted Terminal, Ctrl+Enter and the other keys are unchanged, and the Ctrl+. prefix keys work as before. Until you restart the daemon, use Ctrl+J, or a backslash then Enter.

## [0.21.3] - 2026-10-27

Check & merge can no longer be stopped by the terminal the board was started from, and quitting the board ends a running merge. Update with `canon update`, then restart the board (the board program changed; the daemon did not).

### Fixed
- **Check & merge no longer hangs on the board's own terminal** (`t-ada9`): the merge job inherited the terminal the board was started from, so any step under it that opened `/dev/tty` (git, ssh, sudo) could stop the whole run, as one did for 25 minutes. The job now runs in its own session with no terminal.
- **Quitting the board ends a running merge** (`t-ada9`): a Ctrl-C or SIGTERM to the board stops its merge jobs (the tests are ended and nothing is merged), waits up to 4 seconds, then exits.

## [0.21.2] - 2026-10-27

The board's agent-starting routes now refuse a request with no Origin header. Update with `canon update`, then restart the board (the board program changed; the daemon did not).

### Security
- The board routes that start an agent (`POST /api/skill-eval/run`, `POST /api/ticket/<id>/headless-run`) now refuse a request with no loopback `Origin` header, and the headless run needs `confirm: true` (t-d42a). The Cockpit daemon's `/session/start` (a session you start, gated by the boot token) is unchanged.

## [0.21.1] - 2026-10-27

Send to GitHub stays reachable next to a Terminal, and a Terminal placed beside a tab is no longer a short strip. Update with `canon update`, then reload the board (no daemon or board-program change).

### Fixed
- **Create issue is no longer hidden behind a split Terminal** (`t-3d04`): with the Terminal below or beside a ticket's Send to GitHub panel, the panel took the whole area and the Terminal covered its lower half and its scroll bar. It now takes only its own pane's share and follows the divider.
- **A Terminal placed beside a tab fills its half** (`t-3d04`): it was 150px tall, so its text and prompt were cut off.
- **To Claude Cloud copies its command on every OS** (`t-3d04`): the `tkt send-issue <id> --launch` line is copied as well as typed in the Terminal, and the status says when the copy was blocked.

## [0.21.0] - 2026-10-26

The board's tickets are soft cards, the Demo/UX badge is now Lite, and the board and the Cockpit shell share one palette file. Update with `canon update`, then restart the board (the board program changed; the daemon did not).

### Changed
- **Soft cards** (`t-be64`): a card is a hairline-bordered, rounded surface with no header band and no coloured left edge, and a soft hover. A column's short vertical bar is the only status colour. The per-column `+` is gone (`+ New` adds a ticket). An In progress card shows its branch on its own line, and an unchecked ticket reads `N to check` (the unchecked boxes of `acceptance.md` and `plan.md`) instead of `unchecked items`.
- **Lite** (`t-be64`): the badge, the Plan switch and the New-ticket option that said Demo/UX now say Lite, in warn-coloured text and outline instead of a solid orange fill. The ticket flag stays `demo: true` and `tkt demo` is unchanged.
- **One palette file** (`t-be64`): `static/tokens.css` defines Canon Dark and Light once for the board and the shell (they had drifted), plus the radius, font, spacing and shadow scales. The dark secondary text (the version next to Canon Cockpit) is now readable, and scrollbar thumbs are quiet until hovered.

### Fixed
- **An editor's lock file no longer shows as a doc tab** (`t-be64`): an Emacs `.#plan.md` or `#plan.md#` in a ticket folder is skipped.

## [0.20.7] - 2026-10-26

The Terminal tab's `×` and End Session end the Terminal, Check & merge understands draft PRs, and a GitHub route can no longer start a merge by accident. Update with `canon update`, then restart the board so it loads the new program.

### Fixed
- **A GitHub route action without a handler can no longer start a merge** (`t-bb1b`): in the board, an action added to the GitHub write routes without its own branch used to fall through to starting a merge run (which runs the PR's tests here and merges). `merge` is now explicit, anything else without a branch is a 404, and a test fails when one is added without its branch. Nothing reachable today changes.

### Added
- **Check & merge knows about drafts** (`t-a463`): a cloud PR is always opened as a draft and GitHub will not merge one, but the 3.5-minute test run came first and the refusal after it was a vague GraphQL error. `tkt merge-pr` and `--check` now stop in seconds with "PR #N is a draft; GitHub will not merge it" before running anything, the card's dialog shows that reason above the log with a **Mark ready** button (`tkt pr-ready <id>`: only the ticket's own open, same-repo draft PR, a `--pr` that is not the ticket's PR is refused, reversible with `gh pr ready --undo`), then checks again. A merge GitHub refuses after a passing suite now says the suite passed and what the PR reads like (draft, behind, blocked).

### Changed
- **A Terminal tab's `×` and End Session end the Terminal** (`t-2aed`): a Terminal starts as soon as it opens, so there is no agent to end; the `×` on its tab (and the End Session button, which was greyed out) now asks "Close this Terminal?" (Enter closes it, `c` cancels), the same as the prefix then `x`. An agent or Scratch tab's `×` is unchanged: it only hides the tab and never ends the session.
- **A cancelled "Close this Terminal?" dialog could answer a later Enter** (`t-2aed`, from `t-57ab`): after cancelling it with the mouse, its key listener stayed armed, so the Enter meant for an agent session's own End Session dialog was taken as "End without saving". The listener now acts only while it is still the Terminal's dialog.

## [0.20.6] - 2026-10-26

Canon starts in your home folder, and the Windows first-run text is right. Update with `canon update`, then restart the board so it loads the new program.

### Changed
- **`canon`, `tkt` and `sprint` start in your home folder** (`t-dec4`): the home folder is a project like any other, with its tickets in `~/.tickets` (macOS, Linux, Windows). A folder under home is its own project: the search stops at home, so home's `.tickets` or `.git` (a dotfiles repository) and anything above home cannot take over the folders beneath it. Drive roots and system folders are still refused.

### Fixed
- **Windows first-run text** (`t-dec4`): the board's start line said `Canon Cockpit dev` on a release install; it now names the installed version. The refusal for a drive root or a system folder showed Git Bash's `/c/Windows/System32` and `mkdir -p`, which PowerShell does not accept; on Windows it now shows `C:\Windows\System32` and `mkdir "C:\Users\you\projects\demo"` (works in PowerShell, cmd and Git Bash).

## [0.20.5] - 2026-10-26

A clean Windows first run works, and the Projects cards stay current. Update with `canon update`, then restart the board so it loads the new program.

### Fixed
- **A stray `~/.tickets` blocked every folder under home on a first run** (`t-5738`): `tkt`, `sprint`, `canon` and the board took the first `.tickets` going up, so a `.tickets` left in the home folder by an earlier install made every folder under home resolve to home, which canon then refused. A `.tickets` in a folder canon refuses as a project (home, a drive root, a system folder) is now skipped. The refusal names an example folder to make (`<home>/projects/demo`), and says how to move old tickets from home into a project (it never moves them). `install.sh` and `install.ps1` end with the same next step.
- **Project cards stayed at their first numbers** (`t-5738`): Total Tickets, Updated, Skills and Branch were read once when the Cockpit loaded, so tickets made while it stayed open showed only after a restart. The cards now refresh when you come back to Projects and every 30 seconds while it is on screen; a failed read keeps the number shown.

## [0.20.4] - 2026-10-26

Two Windows fixes: tickets with letters in their id, and canon's own `.gitignore` lines at close. Update with `canon update`, then restart the board so it loads the new program.

### Fixed
- **Ticket ids with letters past `f`** (`t-b266`): an id such as `t-3tc4` (older or hand-made; `tkt create` still makes hex) was refused by four commands that only took hex digits: `sprint check-evidence`, `evidence.sh stamp|check`, the working-card heartbeat (`work-beat`) and `sprint-check gate-clusters`. They now take `t-[a-z0-9]{4}` like the rest of canon. `gate-clusters` is in the board program, so it needs the next board release to reach an installed machine.
- **`sprint complete` refused canon's own `.gitignore` lines on Windows git** (`t-ae3b`): with `core.autocrlf=true` and an LF-only `.gitignore`, the three lines `skills add` writes were read as a change made after grading. The check now ignores a line-ending carriage return, and a refusal for `.gitignore` or `.gitattributes` prints how the file differs from canon's own edit. `skills add` also says to commit `.gitignore` before starting a sprint.

## [0.20.3] - 2026-10-26

Smaller Windows download. Update with `canon update`; nothing to restart.

### Changed
- **Smaller download for Windows installs** (`t-3954`): the release zip no longer carries canon's own tests, the README screenshots and GIFs (the board's tour keeps its seven images) or the Go source: 12.4 MB in 547 files becomes about 4.1 MB in 279 (the zip itself 6.7 MB to 1.8 MB). Nothing the install runs is removed; the one thing the zip no longer allows is building the programs from source (a failed download then says so and points to `canon update`, a reinstall or a clone). macOS and Linux git installs are unchanged. A fresh install gets the smaller tree; an existing one keeps its old files until it is reinstalled.

## [0.20.2] - 2026-10-26

Search several ticket ids at once. Update with `canon update`, then reload the board page (no restart needed: only the board's page code changed, not its programs).

### Added
- **Search several ticket ids at once** (`t-a5c9`): in the board's search box type two to four characters of each id, without `t-`, separated by spaces or commas (`69f6 1ae4 f066`, or `9f 1ae`), and every ticket whose id contains any of them shows. A query that is not a list of ids is the ordinary search, and nothing the ordinary search found before is hidden.

## [0.20.1] - 2026-10-26

A command that groups repeated gate failures. Update with `canon update`, then stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`). The daemon did not change, so Restart Daemon is not needed.

### Added
- `sprint-check gate-clusters [--days N] [--json]` groups repeated gate failures (evaluator fails, rejected closes, reviewer NOs) by cause from this machine's logs. It only prints (t-b874).

## [0.20.0] - 2026-10-26

A Terminal that opens beside what you are working on. Update with `canon update`, then run **Restart Daemon** in Admin (the daemon's terminal page and command list changed) and stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`).

### Added
- **A Terminal pane next to the tab you are on** (`t-ccf5`): `ctrl+.` then `m` opens the Terminal in a pane below the Board, or below the session tab you are in (`M`: beside), so the Board, or a ticket's GitHub panel, stays on screen. To Claude Cloud now opens its Terminal this way. A draggable handle (arrow keys, double-click to reset) sets the split, which is remembered per project; a window too small for two panes opens a full tab as before. `ctrl+.` then `P` then `n` / `b` / `f` / `l` moves to the next / previous / first / last tab of the current project (the Board and its Terminal pane count as one stop); lowercase `p` is still Projects. The shortcuts sheet lists the new keys. The Terminal's command list is shorter: `su` and `tkt send-issue` no longer wrap over the command column. The daemon's terminal page changed (the prefix handler), so Restart Daemon after updating.

## [0.19.0] - 2026-10-26

A check that canon's own gate files are the released ones. Update with `canon update`, then stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`). The daemon did not change, so Restart Daemon is not needed.

### Added
- **Admin > Integrity** (`t-2af0`): in an install that came from a release, canon compares the seven gate files and five gate prompts with the hashes published for that release, and `sprint complete` refuses to close while one differs (it names the file and the command that puts it back, and records a `gate.rejected` event). The page is read-only: a card for each gate agent (role, model, effort, tools, the prompt it runs), the file lists with a state pill, and what is not covered yet (`install.sh`, `install.ps1`, git hooks, skills, standards). Four states (verified, not a release install, not checked, list pending); only "verified" can block, so an install that follows main, a checkout that is not at a release tag, an offline machine with no saved list, or a release whose list is not published yet never blocks. A match proves a file is unchanged since the release, not that the release was safe; a process that can write to your canon folder or `CANON_HOME` can still change the gate (see `docs/setup.md`). The release now attaches `integrity-X.Y.Z.json` and prints a line for `getcanon.dev/integrity.txt` (`docs/releasing.md` step 5b). `sprint-check integrity [--json] [--gate] [--online]` prints the same check in a terminal.

## [0.18.12] - 2026-10-25

One click from the Sent panel to a Claude cloud session, and a Terminal that can run the cloud workflow. Update with `canon update`, then run Restart Daemon in Admin (the daemon changed) and stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`). A Terminal that is already open keeps the old prompt until you open a new one.

### Added
- **To Claude Cloud** on the Sent panel (`t-0aa7`): after Create issue, one click opens the board's Terminal with `tkt send-issue <id> --launch` already typed; you press Enter. On Windows it copies the line and says to paste it in PowerShell or Git Bash (the Terminal cannot start a cloud session there yet). `tkt send-issue <id> --launch` on a ticket that was already sent now starts the session on its existing issue instead of refusing, and creates nothing.

### Changed
- The Terminal runs ten `tkt` commands without `su`: `create`, `start`, `demo`, `close`, `reopen`, `archive`, `send-issue`, `import-issue`, `open-pr`, `import-results`, each logged as a `terminal.tkt` event (the subcommand name only). `merge-pr`, every other subcommand, and the flags `--test` and `--body-file` still need `su`. `send-issue --launch` runs on your real terminal, as `claude --cloud` requires.

## [0.18.11] - 2026-10-25

Tag lists are checked the same way by `tkt` and the board. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The daemon needs no restart.

### Fixed
- The board's tag check refuses non-ASCII lists like `tkt` does (`t-3472`): a no-break space or U+2028 at the edge of a list, or the Kelvin sign folding to `k`, no longer passes. A `tags.json` holding `null` is refused like any file that is not an array, and no longer read as empty and replaced by the next added tag.
- `tkt` tag lists refuse non-ASCII on every system (`t-3472`). The lower-casing step ran in the system's own locale, so on a UTF-8 Mac or Windows the Kelvin sign (U+212A) was folded to `k` and accepted, while the board refused it; it now runs in the C locale as the rest of the check does.

## [0.18.10] - 2026-10-25

`canon`, `tkt` and `sprint` now refuse to run in a system folder, a drive root or your home folder. Update with `canon update`, then run Restart Daemon in Admin (the daemon changed) and stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`).

### Changed
- `canon`, `tkt` and `sprint` refuse to run in a system folder, a drive root or your home folder (`t-b2ff`): an Administrator PowerShell opens in `C:\Windows\System32`, and canon there would serve a board for, and fill, a folder nobody keeps tickets in. They print why and exit 1, creating nothing; a git repository there (a dotfiles repository in `~`) still counts as a project, a `.tickets` folder alone does not, and plain folders with no git are unaffected. See docs/setup.md.

## [0.18.9] - 2026-10-25

Dialogs resize from the corner you drag. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. Only the board's web files changed: the daemon needs no restart.

### Fixed
- **Dialog resize** from the bottom-right corner keeps the top-left corner fixed (`t-4803`). It used to grow around the centre, so the top-left corner moved. A corner drag now also stops at the window edge, so no dialog leaves the viewport.

## [0.18.8] - 2026-10-25

The Terminal's `su` now asks for your account password. Update with `canon update`, then run Restart Daemon in Admin (the daemon changed) and stop and start the board (Ctrl+C in the terminal running `canon`, or close its window, then run `canon`). A Terminal already open keeps the old `su` until you open a new one.

- **Terminal `su` asks for your account password** (`t-4pb6`): the OS asks for it (`dscl -authonly` on macOS, `su` to your own account on Linux; on Windows 11 24H2+ with sudo switched on, its UAC prompt), whatever `sudo` is set to, so a passwordless sudo no longer skips it. The random word is gone: with no OS prompt on the machine, or an account that cannot pass it, there is no full shell. In a Terminal tab, End Session, Auto Save, the state chip and Kill are gone or disabled: close it with `Ctrl+.` then `x`.

## [0.18.7] - 2026-10-25

Cards say Working while an agent is on the ticket. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The board, `tkt` and `sprint` changed; the daemon needs no restart. The new heartbeat starts with the next `tkt start` or `sprint continue`, so a ticket already in progress shows Resume until its agent runs one.

### Added
- **Working** on the board's cards (`t-187e`). An agent you started by hand in a plain terminal used to leave the card saying Resume, and a click started a second agent on the same ticket. The commands an agent runs now keep a small heartbeat, `.tickets/ACTIVE.beat`, and while it is fresh the card shows **● Working**. Click it for how long ago and where; **Resume anyway** still starts the session. When the agent stops or the machine restarts the card goes back to Resume by itself. A live Cockpit session still shows Open / Answer. See docs/sprint-check.md.

## [0.18.6] - 2026-10-25

GitHub Sync now shows a long issue list. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. Only the board changed; the daemon needs no restart.

### Fixed
- **GitHub Sync** shows every waiting issue (`t-862e`). The board used to keep only the last 16 KB of the issue listing, so a repo with about 85 or more waiting issues failed to preview. The listing is now read whole, up to 4 MiB (about 10,000 issues); beyond that the dialog says the listing is too large to show instead of a broken preview.

## [0.18.5] - 2026-10-25

GitHub Sync lets you pick which issues become tickets, and every dialog can be resized from two corners. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The board and `tkt` changed; the daemon needs no restart.

### Changed
- **GitHub Sync** shows the issues in a table (`t-b045`): Idx, Issue, Reason and a checkbox per row. Issues it would create are ticked, others are disabled with the reason, and a skipped issue whose ticket is closed, cancelled or archived here says `close #N on GitHub`. **Create N selected** makes only the ticked ones. `tkt sync-issues --only 5,7` does the same from the shell (it refuses, writing nothing, a number that is not waiting). `tkt sync-issues --dry-run --json` skipped rows now carry `title`, `ticket` and `ticket_status`. The text route `/api/github/sync-preview` is gone (the dialog reads `/api/github/intake`). Its rows tint on hover (the Logbook's too), and every dialog now resizes from the top-left corner as well as the bottom-right, including this one and New Ticket.

## [0.18.4] - 2026-10-25

`canon update` no longer refuses on a machine where the board has run: the event log and custom themes sit in `~/.canon/events/` and `~/.canon/themes/`, which on a default install is the clone itself, and the update saw them as uncommitted changes. If your update is already refusing with `?? events/` and `?? themes/`, run this once (it only tells git to ignore those two folders; nothing is deleted), then `canon update`: `printf '/events/\n/themes/\n' >> ~/.canon/.git/info/exclude`.

### Fixed
- The repo's `.gitignore` ignores `/events/`, `/themes/` and `/logs/` (ready for Logging), as it did `/cockpit/` (`t-97b1`). `tests/canon-update.sh` now fails if any of the three runtime folders under `CANON_HOME` is not ignored.

## [0.18.3] - 2026-10-25

A small Logbook fix. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The daemon needs no restart.

### Fixed
- The Logbook's Learnings table keeps a row's status and its destination file (`PROMOTED.md`) on one line each instead of wrapping the file name, and the badge on the Learnings tab shows only when something is still unpromoted (it showed a 0).

## [0.18.2] - 2026-10-25

`canon stop` now stops the board as well as the daemon. Update with `canon update`; stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again.

### Changed
- `canon stop [--force]` stops the Cockpit daemon and then the board, using the same checked stop `canon uninstall` uses: only a board that belongs to this install is signalled, and any other listener on the port is named and left running. It used to stop only the daemon and tell you to press Ctrl+C in the terminal running `canon`. Sessions still make it refuse without `--force`.

## [0.18.1] - 2026-10-25

Admin's daemon panel now shows every version. Update with `canon update`. Only the board's web files changed: stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The daemon needs no restart.

### Changed
- Admin's panel, now titled **Canon Cockpit**, lists the same three versions as Help: **Canon**, **Board Build** and **Cockpit Daemon**, with one casing for every row and no `v` prefix on the version. It used to show a single "Current version" that was the board's build under a "Cockpit Daemon" title. Help's Versions block drops the `v` as well.

## [0.18.0] - 2026-10-25

Tickets get tags, the board gets a Logbook and a **Terminal** tab (a restricted prompt in your project: `ls`, `cat`, read-only `tkt`, Tab completion and paging, with `su` for a full shell for 10 minutes), the Cockpit gets a Factory page for the GitHub workflow, and Upkeep is removed. Update with `canon update`. Both the board and the daemon changed: press **Restart Daemon** in Admin (Save & End running agent sessions first: a restart ends them), then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again.

### Added
- A **Terminal** tab (`t-57ab`, `t-5157`): the **Terminal** button on the board (or `Ctrl+.` then `m`) opens a restricted prompt in your project straight away, with no Start button. It runs `ls` (always the long form, folders blue), `cat` (coloured code; never `.env*` or `.git`), `pwd`, `clear`, `help` (or `?`), read-only `tkt` (`current`, `ls`, `show`, `why`, `github-status`, `github-doctor`) and `su`, which asks for a typed word and then gives a full shell for 10 minutes (warning at 9:30; `exit` or the end of the time returns to the prompt). Tab completes commands, `tkt` subcommands and project paths, Up and Down walk the history, `ls`, `cat` and `tkt` output pages one screenful at a time (Enter or space for more, `q` or Ctrl-C to stop), and Ctrl-C stops only the running command. When the Terminal ends (`exit`, Kill or the idle reaper) its tab closes. It is a convenience boundary, not a sandbox (docs/sprint-check.md). Terminals show as Terminal, with a `>_` mark, in the Agents list and Admin, with "closes in" instead of auto-save, and Kill only.
- **Tags** (`t-37e8`): a ticket carries up to eight tags (`tags: security,nodejs` in its frontmatter), picked from a dropdown in the New Ticket dialog and in the ticket window, shown as chips on cards, and found with `tag:github` in the board search (any case; from three characters the text can be part of a tag, so `tag:git` works; a plain word also matches). The dropdown starts with 20 tags and lets you add your own (saved in the project's `.tickets/tags.json`); `tkt create --tags` and `tkt tags <id>` do the same from the terminal. A tag that is not a plain lowercase word is refused, so a typed tag can never add a line to the ticket file.
- A **Logbook** (`t-c6bb`): a notepad-icon button right after **+ New** in the board header, and a **Logbook** row on each Projects card, open a read-only window over the project's `HANDOFF.md` (its sections as cards) and `LEARNINGS.md` (unpromoted badge, status filter chips, a table where a ticket id opens that ticket). New route `GET /api/logbook`. The file text is shown as text and images in it are not loaded; a missing, symlinked or over-512 KB file says so. The window moves and resizes like the ticket dialog, through a new base dialog (`board-dialog.js`) that a new dialog gets those from; moving the four existing dialogs onto it is `t-cca5`. A board started before this route existed says it is older than the Logbook and to restart it. The review of the promote-learnings report is a follow-up (`t-1a9a`).
- `tkt worktree-reset [--yes | --dry-run]` resets a linked worktree's long-lived tracking branch to origin's default branch once its PR has merged (`t-8f48`), in place of a bare `git reset --hard origin/main`. It fetches first and refuses, with one line naming the fix, wherever the reset would lose work: the main checkout or the default branch, a detached HEAD, uncommitted or untracked files (canon's skill links aside), commits on no remote (a squash-merged branch whose commits are on its remote branch still resets), skip-worktree or assume-unchanged files, a merge, rebase, cherry-pick or revert in progress, or a failed fetch. It prints the commits and files it drops and the new tip, notes the stash and other worktrees (shared, untouched), asks once, and checks again after the answer. It never pushes, deletes a branch or removes a worktree. `sprint complete` run in a linked worktree names it.
- A ticket that went to GitHub gets a **GitHub** tab with its trail (`t-1dec`): `tkt send-issue`, `tkt import-results` and `tkt merge-pr` append a dated entry to `.tickets/<id>/github.md` (issue and PR links, graded head against PR head, evidence OS, merge commit or the refusal reason), so what the import and merge dialogs showed once is kept. Writing it never changes a command's output or exit code.
- A **Factory** page in the Cockpit sidebar, between Projects and Admin (`t-9641`). It is per project, with two tabs. **GitHub** holds the GitHub setup that used to be in Admin (the checks and the Cloud environment recipe), plus an **Intake** box: the `canon` label, the repo, when the project last synced and which labelled issues are waiting. **Agentic factory** says the line is planned and off. Each Projects card gains a Factory row (`GitHub ready · agentic off`, `GitHub needs setup`, or `Not set up`) that opens the page for that project.
- `tkt cloud-env` prints this project's Claude cloud environment recipe, ready to paste: the allowed domains, then the setup script (`t-9955`). A Go project, and canon itself, also gets the Go domains and toolchain step; other projects get only what canon needs. The recipe's one source is `tools/cloud-env.sh`, and Factory › GitHub's Copy buttons use it.
- `tkt import-results` for a cloud ticket that did not close now prints `next: tkt land <id>` and why a local evaluator is needed: the cloud's evaluator run record cannot travel (`t-b650`).
- `tkt land <id>` closes a cloud ticket whose PR the cloud could not grade (`t-c259`): it makes a worktree `<project>-worktrees/land-<id>` on `land/<id>` at the PR head and starts the ticket there; run the evaluator and `sprint complete` in it, then `tkt land <id> --finish` removes the worktree (and the branch, unless it holds commits not on the PR). It never pushes or merges; `tkt merge-pr` still does. The board card shows **Close here** for an imported, unclosed ticket (`github-status --json` gains `land`).
- The daemon's vendored xterm files are now tracked (`t-93ff`). `tools/vendored.tsv` lists each file in `web/vendor/` with its package, the package that now carries new releases, version, upstream, license, SHA-256 and why it is vendored. `tests/vendored-manifest.sh` fails if a file has no row, a row has no file, a file's hash differs from its row or `THIRD-PARTY-NOTICES.md` disagrees. `scripts/check-vendored.sh` prints a table of each package's latest npm version and the OSV advisories that affect the vendored version; it fails only on such an advisory or a failed lookup, and `--sha <file>` prints a row's hash. A weekly, on-demand **vendored-updates** workflow runs it (read-only, no secrets, report-only), and `tests/ci-security-config.sh` now checks every workflow file. See `docs/ci-security.md`.
- A weekly **govulncheck** GitHub Actions workflow for `tools/canon-go` (`t-b525`), also run on demand and on pushes and PRs that touch the Go module. A vulnerability the code can reach fails the job, standard library included, which Dependabot does not cover. It is read-only, uses no secrets and never uses `pull_request_target`, so it is safe on the public mirror. Actions are pinned by commit SHA and govulncheck by exact version, and no Dependabot config is added. `tests/ci-security-config.sh` guards all of this. See `docs/ci-security.md`.
- `tkt sync-issues --dry-run --json` prints the dry run as one JSON object (`repo`, `label`, `waiting`, `skipped`). A completed `tkt sync-issues` writes a `github.synced` event with the number of tickets it made.

### Changed
- Wrapup no longer has a `repo-check` gate (`t-0a7c`), and `doc-audit`'s mechanical checks run in a script. New `tools/doc-check` (no model) checks that relative links resolve, that every `sprint`/`tkt` subcommand in a code span or fence exists, and that every file path a doc names exists. `doc-audit` runs it first, then reads only for overstated claims, missing prerequisites and scope inflation, and skips both when no user-facing doc changed. The canon-only checks (skills lint, `CATALOG.md` drift, orphan scripts, board render) moved to `code-reviewer`. A `## Wrapup Gates` table with no `repo-check` row closes as before, and an older table that still has the row is still accepted.
- **Admin** has tabs: **Model tiers** (the default) and **Logging** (`t-d40b`). The daemon panel and the agent list stay above them on both. The **Desktop notifications** switch and the feature behind it are removed (`t-28ec`, `t-510e`): browser notifications for a session that needs you were never confirmed to fire, and the setting took space on the page.
- Admin > Model tiers keeps what you remove safe (`t-d40b`): Remove on a model that holds a Claude Code alias (`fable`, `opus`, `sonnet`, `haiku`) or a default asks which model takes it over; a replaced model can sit in a collapsed **Legacy** list and be restored; an alias no active model holds shows a banner with a one-click bind. A save that gives two active models one alias, or defaults to a Legacy model, is refused.
- Admin > Model tiers can look for new models (`t-d40b`): **Sources** lists the pages you saved (a docs page, or a provider's own Models API: `api.anthropic.com` or `api.openai.com`, read with your `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`), **Refresh** reads them and proposes what to add and what to retire, and **Apply** writes only the part you pick. Each source shows when it was last checked. A fetch is https only, never reaches a private or loopback address, follows at most 3 redirects, and reads at most 2 MB in 10 s; a key is sent only to the provider's own host and is never shown or saved. The saved registry gains `sources`, `legacy` and per-source check times; Refresh itself writes only those check times.
- `tools/subagent-log.sh` warns on stderr when a Claude Code reviewer or evaluator row is logged with no `--tokens`, naming the `<usage>` notice to wait for (`t-0b61`). The row is still written and the exit code stays 0; other harnesses and the legacy hook path stay quiet.
- Every session now knows the platform rule without being told (`t-5c4b`): the "Active canon skills" block `skills.sh` writes into `AGENTS.md` (loaded by Claude Code, Codex, pi and cloud sessions) carries one line, "on Windows canon's commands run in Git Bash, never PowerShell or cmd", pointing at `standards/efficiency-notes.md` › Platforms (Windows, macOS, Linux, the Claude cloud container). Existing projects get it on their next `skills.sh refresh` or `add`.
- `sprint start` and `sprint continue` warn when canon's gate agents are not loaded in the Claude Code session (it started in another folder, or before `skills.sh add` linked them) and say where to restart, instead of a new user finding out at their first close (`t-ff14`). On the read-only `Plan` fallback, `sprint relay-report <id>` copies the gate's report from the harness's own transcript into its file, so the main session never types a gate report (Claude Code's auto mode refuses that). Events: `sprint.started` gains `gate_agents`, `gate.finished` gains `agent`.
- The mutation sweep now runs before the evaluator on every sprint that changes shell, JS, Python or Go logic (`t-087c`). Kill or triage each survivor, record the final sweep with `evidence.sh stamp <id> mutant-sweep -- mutant-sweep …`, then dispatch the evaluator. It still never blocks `sprint complete`, but its Wrapup Gates row can only read `skipped` with a reason.
- The cockpit daemon's Go tests run in about a third of the time (`t-67a6`: 101 s to 36 s on Linux), so every close and merge waits less. The slow tests run in parallel, shorten the Copilot resume grace, exit drain and scratch reap wait through new per-daemon settings, and poll instead of sleeping. The daemon behaves the same: every default is unchanged, so no restart is needed.
- Factory › GitHub, for a project with no GitHub repo yet, offers `gh repo create <folder> --private --source=. --remote=origin --push` (`t-9955`). Intake also names labelled issues that are already tickets, and the Cloud environment box says to add your own stack's domains.
- The board card's GitHub buttons say what they do: **Issue ↗** and **PR ↗** open GitHub, and **Create PR** creates the PR a cloud session did not (they were all "Open …", `t-9955`).
- Buttons follow one rule on the board and in the Cockpit (`t-e523`): red means it stops or deletes something, neutral means it only closes. Close, Cancel and a tab's × share one hover; Stop, Kill, Discard, Deregister and Remove are neutral until hovered, then red border and text (they used three different reds, some solid). A main danger action (Stop Daemon, Deregister ✕, a danger confirm's button, the GitHub dialog's Stop) fills red on hover. Sub-actions beside a filled main action (Sync from GitHub, Upkeep, Scratch, CI, `+ efficiency`, Resume) show the accent on their border on hover; `+ efficiency` is no longer red. The colours live in one stylesheet, `static/buttons.css`.
- The board's GitHub dialog keeps its log to 16 lines with a scrollbar and follows new output unless you scroll up; `tkt merge-pr`'s repeated "running …" progress shows as one live line; the dialog moves by its title and resizes from its corner; Escape no longer closes it while a step runs (`t-e523`). A board tab no longer shows the project name as a tooltip over the whole board.
- The board's **GitHub Sync** button (it was **Sync from GitHub**) is greyed out until the GitHub checks pass (no GitHub origin included). Its tooltip points to Factory › GitHub. The worktree picker's "GitHub · set up first" row opens Factory › GitHub instead of Admin.
- **Keys** (`t-5157`): `Ctrl+.` then `x` closes the open session tab (a Scratch, a ticket) and lands on the project's board; with none open it closes the project tab, as before, and a live Terminal still asks first. `w` folds the open tab's side panel (the Workspace sidebar when no tab is open) and `c` always folds the Workspace sidebar. The Keyboard sheet tints a row on hover, and the open-tab strip lines up with the Search group.

### Security
- The weekly vendored-updates report also watches the CI gate template's pins (`t-2d0f`): the Node in `tools/canon-gate-template.yml` against the newest `"security": true` release of its major on nodejs.org (a newer one fails the job, naming the fixed-in version), and the Claude Code CLI against npm's latest and its OSV advisories. A failed lookup still exits 2, never 0. `tests/ci-security-config.sh` now also refuses a leading-zero or absurd `node-version`, a flow-style `env: {…}`, and a `strategy` matrix in the template.
- **The canon-gate workflow now installs its own patched Node** (`t-c4b4`). The generated `canon-gate.yml` ran the Claude Code CLI on whatever Node the GitHub runner image shipped (22.23.3 on the 2026-10-12 image, one patch below the fix for the Node HTTP-client Brotli CVE). It now sets up an exact, patched Node with `actions/setup-node` pinned to a commit SHA (22.23.4, CVE-2026-111497 fixed, the package-manager cache off) and installs the CLI on it, both before the PR is checked out so no file of the PR can steer them, and `tests/ci-security-config.sh` refuses a template that drops or reorders the step, floats the version, falls below the patched floor, adds another key, a second job, an `if:` or an environment override, or turns the cache on. Existing `canon-gate.yml` files are not rewritten: delete the file and run **Set up CI gate** again to adopt it.

### Removed
- **Security: Upkeep is removed** (`t-0e8b`). The board's Upkeep button, the Projects cards' "never run" counts, the `/api/upkeep/run`, `/status` and `/report` routes (they now answer 404), `tools/upkeep-run` and its `.cmd` shim, the skill-hash manifest and its updater are gone. Upkeep let one click start an unattended `claude -p` over a project root with Write allowed. Write cannot be scoped to a path, so "write only the report" was enforced only by the prompt, and the repo content the agent read was the prompt-injection input; the skill-hash pin only caught a `SKILL.md` that changed after clone, not a malicious committer or the other files in the repo. The four checks stay as plain skills you run in a fresh interactive session (`/context-check`, `/context-doctor`, `/dead-code-cleanup`, `/promote-learnings`), with `tools/dead-code-scan.sh` and `tkt create --skills`. Skill Eval moves to its own view, opened from a project's card (its **Skill Eval** row). An old `.reports/upkeepRuns.json` is ignored. A scheduled run, if one is ever wanted, comes back as a separately approved feature with the Write path scoped.

### Fixed
- `skills.sh add`/`init`/`remove`/`status` and `scripts/install-hooks.sh` find the git hooks folder in a linked worktree, where `.git` is a file (`t-80fc`): they asked for `<dir>/.git/hooks`, so in a worktree they skipped the pre-commit hook as "not a git repo". They now ask git for the common git dir (`tools/hooks-lib.sh` `_git_hooks_dir`); a plain folder without its own `.git` still skips. `tests/helpers.sh` gains `git_dir` / `git_common_dir`, and `tests/worktree-suites.sh` runs the hook installers from a worktree.
- The Go toolchain pin is raised to go1.27.3 (`t-8bcd`): govulncheck found GO-2026-6809 in `crypto/x509` of go1.27.2 (reported through `daemon.Run` → `fmt.Fprintf` → `x509.Certificate.Verify`; the daemon and board make no TLS calls, only plain `http://` to the daemon on loopback, so it is not reachable in practice). The released daemon and board binaries are rebuilt with 1.27.3; a machine whose `go` is older than the pin downloads the toolchain on first use, so `brew upgrade go` (or your package manager) keeps tests from downloading it into every scratch home.
- `tests/pipefail-early-exit.sh` scans the files git knows (tracked and new, not gitignored) instead of every file on disk, so a personal untracked script no longer fails the suite on one machine (`t-8bcd`).
- `tkt merge-pr` waits out GitHub's `mergeable: UNKNOWN` (up to 6 reads, 5 s apart, one progress line each) instead of refusing right after another PR merges; CONFLICTING, BLOCKED and other states still refuse at once (`t-fefb`).
- `sprint start`'s gate-agents warning names the right folder again (`t-21f7`). A session started outside the project was told to restart in that outside folder and run `skills.sh refresh` there; it now names the project. A session started in the project or one of its git worktrees is still told to restart there (`t-12f8`).
- Nothing reaches canon-skills before its binaries are released, whichever way it is pushed (`t-4ea4`). `scripts/install-hooks.sh` adds a pre-push hook: a push to a `canon.mirror` remote (`public`) runs the same check as `tkt push-main` (now one function, also `tkt release-check <sha>`), so a plain `git push public` of an unreleased commit is refused. The release steps (`docs/releasing.md`, the close checklist) now say `public` goes only through `tkt push-main`; they used to say `git push public main`.
- **Push main to public** (`tkt push-main`) no longer publishes a commit whose daemon or board binaries are not released yet (`t-b6b6`): it checks origin's commit with `scripts/check-binaries-released.sh --rev` and says to run `scripts/release-daemon.sh` first. Other projects push as before.
- `mutant-sweep` no longer lets a mutant write into your real home (`t-eb40`): each mutant's test now runs with `HOME` pinned inside its temp copy too, with the Go and Playwright caches passed through. After every sweep a canary scans the real `~/.canon` for the sweep's temp path; a hit prints `mutant-sweep: LEAK <file>` and exits 4. Found when a mutant wrote 11 fixture events into `~/.canon/events` (`t-f182`).

## [0.17.0] - 2026-10-20

The event log now covers close gates and Cockpit sessions too: when a gate starts, how it ends, why a close was refused, and when an agent session needs you, ends or is saved (docs/plugins.md). Update with `canon update`. Both the board and the daemon changed: press **Restart Daemon** in Admin (Save & End running agent sessions first: a restart ends them), then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again.

### Added
- The event stream records close gates and Cockpit sessions too (`t-8854`): `gate.started`, `gate.finished` (with the verdict, model and tokens), `gate.rejected` (with a reason code), `session.needs_you`, `session.exited` and `session.saved`. See [docs/plugins.md](docs/plugins.md). The close checklist passes `--role reviewer|evaluator` to `gate-snapshot.sh pre`. The cockpit daemon changed (it writes the session events): after `canon update`, press **Restart Daemon** in Admin, which ends running agent sessions (Save & End them first), or the old daemon keeps running without them.

## [0.16.0] - 2026-10-20

canon now keeps an event log: every ticket and sprint change becomes one line in `~/.canon/events/`, so plugins and scripts can follow along (docs/plugins.md). Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again. The daemon did not change: don't restart it, and agent sessions keep running. Claude cloud environments: copy the setup script from docs/setup.md again if yours still reads `tools/cockpit-daemon/go.mod`.

### Added
- An event stream (`t-f182`): `tkt`, `sprint` and the board record ticket and sprint changes as one JSON line each in `~/.canon/events/<UTC day>.jsonl`, so plugins and scripts can follow along without polling. Schema v1 (`ticket.created`, `ticket.status_changed`, `ticket.closed`, `sprint.started`, `sprint.completed`) is documented in [docs/plugins.md](docs/plugins.md). Writing an event never changes what a command does; files older than 90 days are deleted.

## [0.15.0] - 2026-10-20

canon no longer needs Python anywhere you use it: the board program does the JSON work that `python3` did, so a Mac or Linux machine without Python now gets the install deny rules, and headless runs need nothing beyond canon's own programs. Update with `canon update`, then stop the running board (Ctrl+C in the terminal running `canon`, or close its window) and run `canon` again to start the new one. The daemon did not change: don't restart it, and agent sessions keep running.

### Changed
- canon no longer runs Python anywhere you use it (`t-b62a`). The board binary gained helper commands (`headless-json`, `json-strings`, `settings`, `skill-check`) that replace the inline `python3` in `sprint-headless`, `sprint-headless-eval` and `skills.sh`, Windows' `settings-merge.ps1`, and the Python `tools/skill-check` (now `sprint-check skill-check`). `sprint-headless-json-win.exe` is retired; an old copy left in `tools/` is harmless.
- `sprint-headless` and `sprint-headless-eval` check the board binary before calling `claude -p`, so a missing one fails before a paid run, not after it.

### Fixed
- On macOS and Linux without `python3`, `skills.sh add sprint` skipped the install deny rules (close gates could then run `brew`/`apt install`). It now writes them on every OS, keeping the rest of `.claude/settings.json` as it was (key order and values); a symlinked settings file is refused.

## [0.14.0] - 2026-10-19

The board and the cockpit daemon now build from one Go module, `tools/canon-go`, and each is still released on its own, so a fix to one no longer re-releases the other. Update with `canon update`, then press **Restart Daemon** in Admin (both binaries changed since 0.13.0; a running daemon stays on the old version). Claude cloud environments: copy the setup script in again (see below).

### Changed
- The board and the cockpit daemon are one Go module, `tools/canon-go` (one `go.mod`, one pinned Go), still built as two programs with the same names and places. Each is released under its own key, so a board-only fix no longer re-releases the daemon (`t-8020`). **Claude cloud environments:** copy the setup script from `docs/setup.md` (or Admin › GitHub) into your environment again; it now reads the Go pin from `tools/canon-go/go.mod`.

### Fixed
- The board refuses a doc path with a `..` segment (`/api/doc/t-x/..%2Fplan.md`) with 400. Release builds had answered 200 and written `.tickets/plan.md`, inside the tickets folder but outside the ticket (`t-8020`).

## [0.13.0] - 2026-10-19

The board is one Go program on every OS: macOS and Linux no longer run a Python board, and `server.py` is gone. The board is now a checksummed download beside the daemon, like Windows already had. Also new: the board drives the GitHub workflow (send an issue, check and merge its PR), and gate runs log their model. Update with `canon update`, then press **Restart Daemon** in Admin (the daemon changed since 0.12.1; a running one stays on the old version).

### Removed
- `tools/sprint-check-app/server.py`, the Python board. Python is no longer needed to run the board on macOS or Linux (it stays optional for `sprint-headless` JSON and `skills.sh` settings merges) (`t-15d8`).

### Added
- `subagent-log.sh --model <id>` records the model a gate run was dispatched on (the one the orchestrator resolved, not one read from the transcript), and `sprint gate-cost` groups by gate, tier and model, showing `-` for a row without one. The id is checked (`[A-Za-z0-9._:/-]`, at most 80 characters) and a row without the flag is unchanged. The close recipes pass it (`t-3a14`).
- `mutant-sweep` also sweeps Python (`.py` or a python shebang, checked with `python3 -m py_compile`) and Go (`.go`, checked with `gofmt -e`) files, from the same operator table: and/or, not, is/is not, in/not in, None/True/False, comparison and off-by-one, return values and codes, `sorted()`/`set()`/`.sort()` removal, emptied strings and dropped anchors; Go adds `err != nil`, `!= nil` and `os.Exit` codes. Comments, docstrings, block comments and the inside of strings are never mutated, and a mutant that does not parse is `INVALID`, not a survivor. Shell and JS output and exit codes are unchanged (`t-a3ef`).
- `tkt github-status <id> [--json]` says where a ticket sent to GitHub stands: `sent`, `pr-open`, `results-ready` (its results branch is waiting: import it), `results-in` (imported; the evaluator passed on the PR's head) or `merged`. Read-only: one `gh` call and one `git ls-remote` (`t-d271`).
- `tkt take-back <id> [--close-issue]` brings a ticket sent to GitHub back to this machine (`t-d271`). It clears `runs: github` and keeps the `github:` link to the open issue; `--close-issue` closes the issue and clears the link too (`t-718b`).
- The board runs the GitHub workflow (`t-718b`). **▶ Start** offers GitHub as a place beside Main and the worktrees: picking it previews the issue and, on **Create issue**, sends it, with no terminal. A ticket out on GitHub sits in In progress with a `GitHub #N · <stage>` chip and one button for the next step: Open issue, Open PR, Import results, or **Check & merge**, which shows the checks and asks once before running the PR's code. Its status is polled every 2 minutes while the page is visible, and **take back** brings it home.
- The board's servers (Python and Go) run the GitHub workflow commands for the coming board UI: send-issue (preview and send), sync-issues (preview and create), import-results, merge-pr (`--check`, and `--yes` as a background job whose progress the page can follow), take-back and github-status (cached 30 s per ticket), each one `tkt` command in the project. On Windows the Go board runs `tkt` through `tools/tkt.cmd`. The merge job can be stopped, and stops itself after an hour (`t-d271`).

### Changed
- The board on macOS and Linux is the Go board, `tools/sprint-check-bin/sprint-check`, fetched from the release (`sprint-check-<key>`, darwin-arm64/amd64 and linux-amd64/arm64) and checked against `tools/cockpit-daemon.sha256` before it runs; `canon` checks it at every start and, on a checkout with Go, builds a committed but unreleased board from source. The daemon the board starts now runs in its own session (a Ctrl-C in the `canon` terminal no longer reaches it), and board git calls never wait on a credential prompt (`t-15d8`).
- `tkt send-issue` writes the issue's "Working on this" as six numbered steps (import first, plan, branch, build, gates, export) instead of one paragraph, so a cloud session cannot read past the pipeline (`t-67c5`). Issues already sent keep their wording.
- `scripts/test.sh` starts its seven slowest suites first (`LONGEST`, from a full run's `== slowest 10`), so the 188 s suite no longer starts a minute in: a full run took 215 s instead of 251 s (median of three clean-clone runs each). Output order, `--list`, the SERIAL suites and the exit code are unchanged (`t-b792`).
- `tkt send-issue` also writes `runs: github`, which is what marks a ticket out on GitHub; `github:` is only the issue link, which `sync-issues` and `import-issue` write too, so a synced issue stays an ordinary local ticket. `send-issue` refuses a ticket already linked to an issue rather than open a second one, and `--dry-run` previews a public repository (it creates nothing) (`t-718b`).
- `tkt send-issue`: the issue's "Working on this" block tells the cloud session to write the plan, stop and wait for approval before editing any file but the ticket's docs, to stop and tell the user if Acceptance or Plan read "(none yet)", and to work on a new branch, push that branch and open a PR, never pushing to main or force-pushing. `tkt export` warns (and still exports) when `acceptance.md` has no criteria or the plan's Sign-off box is unticked (`t-1cf4`).

## [0.12.1] - 2026-10-16

`tkt merge-pr` shows progress and can check without running, and cloud sessions are steered away from plan mode, with a documented way to finish one on your machine. Update with `canon update`. No daemon change: nothing to restart.

### Added
- `tkt merge-pr` shows progress while the tests run: one line rewritten in place on a terminal (elapsed time and the newest line of the test output), a plain line every 30 s otherwise (`CANON_PROGRESS_SECONDS`). Ctrl-C stops the whole test run. `tkt merge-pr <id> --check` runs only the checks that execute nothing, prints what it would do, and stops: the board's Check & merge dialog will use it (`t-bad4`).

### Changed
- Claude cloud sessions: the issue `tkt send-issue` writes asks the session to plan in `plan.md` rather than in Claude Code's plan mode, which was observed to stop the close gates. `docs/setup.md` says how to start and approve a cloud session and how to finish one on your machine when it cannot close there; `tkt merge-pr` then also deletes the leftover `canon-results/<id>` branch (`t-b2e5`).

## [0.12.0] - 2026-10-16

The GitHub workflow runs end to end from the command line: issues become tickets (`tkt sync-issues`) or tickets become issues (`tkt send-issue`), a Claude cloud session works them, `tkt import-results` brings the results back and `tkt merge-pr` checks and merges the PR. Update with `canon update`. No daemon change: nothing to restart.

### Changed
- `docs/setup.md` › Claude cloud sessions: the environment's setup script also installs the Go toolchain canon pins (read from the installed release; network hosts listed) and copies canon's reviewer and evaluator agents, so a cloud sprint can run its close gates and the full suite.

### Added
- `tkt sync-issues [--dry-run]`: each open issue on your `origin` GitHub repo labelled `canon` that no ticket links to becomes a ticket (type and priority from labels such as `bug` and `p1`; a body in the send-issue layout keeps its Acceptance and Plan). It only reads GitHub, and skips pull requests and issues `tkt send-issue` made. The label is what admits an issue, so keep it for issues you have read: anyone who can open issues may get it from an issue template, and an author can still edit the text after it is labelled. Run `--dry-run` first (`t-4cd8`).

- `tkt merge-pr <id> [--pr N] [--test CMD] [--yes]` finishes a cloud ticket on your machine: it finds the PR that says `Fixes #<issue>`, checks the evaluator passed on that PR's exact head and GitHub can merge it cleanly (a fork's PR is refused: the next step runs its code), asks once, since your tests are the PR's code (`--test`, else `scripts/test.sh`), then runs them on base + PR in a scratch clone and merges only if they pass with `--match-head-commit` and records `merged:` in the ticket. Your working tree and local branches are not touched (`t-4718`).

### Fixed
- `tkt import-results` stopped without a message when the imported ticket had no `eval-report.md` (`t-4718`).
- `tkt send-issue` lost every section of a ticket whose files have Windows (CRLF) line endings, and warned that it had no acceptance criteria (`t-c131`, fixed in a Claude cloud session from issue #19).

## [0.11.2] - 2026-10-16

Send to GitHub works end to end: the first send from a Mac, a Claude cloud session reading its issue, and canon's tools run through a symlink. Update with `canon update`. No daemon change: nothing to restart.

### Fixed
- `tkt send-issue`: the first send to a repo from a Mac failed with `labels[@]: unbound variable` and created no issue. GitHub's label search does not list a label created a second earlier, and macOS's bash 3.2 rejects the empty label list that followed. A label that was just created is now used directly, and a send with no label works on any bash (`t-1465`).
- `tkt send-issue`: GitHub hid `<this issue number>` in the issue's "Fixes #…" line as an HTML tag; it is now in a code span (`t-1465`).
- In a Claude cloud session, `sprint import-issue N` failed with a 403 and needed `--body-file`: the session's GitHub proxy refuses GraphQL, which `gh issue view` uses. It now reads the issue over REST (`gh api`), drops the CR characters an issue edited on github.com can carry, and `tkt export`'s public-repo check asks REST too (`t-35d2`).
- `sprint`, `tkt` and seven other tools (`evidence.sh`, `gate-snapshot.sh`, `subagent-log.sh`, `sprint-headless`, `sprint-headless-eval`, `upkeep-run`, `mutant-sweep`) failed when run through a symlink, such as one in `/usr/local/bin` or `~/bin`: they looked for their helper files beside the link. They now follow the link like `canon` does. The Claude cloud environment recipe in `docs/setup.md` uses wrapper scripts, which work on every release (`t-2785`).
- `scripts/release.sh` (maintainers): a CHANGELOG larger than a pipe buffer made the release refuse with "no dated section", because the lookup piped the file into an `awk` that stops early; `awk` now reads the file itself (`t-fef7`).

## [0.11.1] - 2026-10-16

Code blocks in tickets now survive `tkt show` and `tkt send-issue`. Update with `canon update`. No daemon change: nothing to restart.

### Fixed
- `tkt show` (and `show --json`'s `body`, which `sprint status --json` embeds) dropped every description line starting with `# ` or made of `---`, not just the title: a shell comment in a code block or a Markdown rule vanished. Only the title line is dropped now (`t-8543`).
- `tkt send-issue` dropped `<!--` lines inside a code block and split a section at a `## ` line inside one; code blocks now reach the issue as written (`t-8543`).

## [0.11.0] - 2026-10-15

Send to GitHub: hand a ticket to a Claude cloud session as a GitHub issue and bring its results back. Update with `canon update`. No daemon change: nothing to restart.

### Added
- The cloud round trip: in the session, `sprint import-issue N` rebuilds the ticket from a `tkt send-issue` issue and starts its sprint; at the close `tkt export <id>` sends the ticket back (inside the PR when `.tickets/` is committed, otherwise on a `canon-results/<id>` branch); `tkt import-results <id> --pr N` brings it back on your machine, keeping any local edit in `.before-import/` and checking the evaluator graded the PR's head. `tkt send-issue` now keeps `# ` lines inside a ticket's code blocks (`t-554c`).
- `tkt send-issue <id>` posts a ticket as an issue on your `origin` GitHub repo, laid out like the ticket on the board (Description, Acceptance, Plan and Research, each with every section the board lists), for a Claude cloud session to work on: type `Work on Issue#N` in a session on a "canon" environment. `--dry-run` previews it; a public repo needs `--public`; it records `github: owner/repo#N` in `ticket.md`. `docs/setup.md` › Claude cloud sessions has the one-time environment recipe (`t-a059`).

### Fixed
- `skills.sh add` no longer writes the canon install's absolute path into your project's `AGENTS.md` (the Active canon skills table and its note). Rows now name the skill relative to the install (`skills/sprint/SKILL.md`), so a clone on another machine, a teammate's or a Claude cloud session's, no longer comes out with `AGENTS.md` modified. Existing projects are rewritten once on the next `canon update` (`t-97e2`).

## [0.10.0] - 2026-10-15

Update with `canon update`. No daemon change: nothing to restart.

### Added
- `tkt compact [--older-than DAYS] [--dry-run]` shrinks `.tickets/`, which every board-spec run and scratch copy duplicates: for closed or cancelled tickets older than 14 days it deletes the raw board-spec JSON reports and packs the rest of `evidence/` into `evidence.tgz` (restore: `tar -xzf .tickets/<id>/evidence.tgz -C .tickets/<id>`). Evidence cited by path, folder or wildcard pattern stays loose. `sprint complete` runs it after every close; a compact failure only warns (`t-2fb6`).

### Changed
- `standards/efficiency.md`, loaded on every turn in every project with canon's standards, is cut from 2,444 to about 690 words: it keeps the rules nearly every session needs, and the domain rules (shell strict mode, tests and guards, security checks, destructive commands, renames, cross-backend parity, Windows / Git Bash, Go tests…) move verbatim to the on-demand `standards/efficiency-notes.md`, named by one index line. `standards/skill-setup-std.md` gains `## Where a lesson goes`, which `promote-learnings` follows (`t-8837`).
- `tests/run-board-spec.sh` records the machine's load at the start and end of every run (`$OUT/machine-load.txt`) and warns when another board spec or `test.sh` run is going or the load exceeds the CPU count: WebKit fails timing-sensitive tests under contention, so such failures are rerun before they are trusted (`t-5989`).
- `mutant-sweep` checks for a working Python 3 first (`python3`, else `python` when it is Python 3): with none (missing, Windows' Store alias, Python 2) it exits 3 with `skipped — no working python3` instead of a shebang error, and `sprint complete` records `mutation-test | skipped | no python3` without reading the skill. `mutant-sweep --check` runs just that probe (`t-a5f6`).
- Wrapup's `repo-check` gate runs only in a canon checkout: in your own project it is recorded `skipped | not a canon checkout` without being read, since it checks canon's own surface (skill graph, catalog, the board). Its two checks that apply anywhere moved: `doc-audit` now checks that every path, command and script a changed doc names still exists, and `code-reviewer` runs `bash -n` / `py_compile` on changed files (`t-b215`).

## [0.9.1] - 2026-10-15

Cockpit and board fixes for light themes and Safari, and faster, stricter sprint tooling for whoever builds canon: parallel test runs, generated mutant sweeps, and one-page sprint checklists.

No daemon change: after `canon update`, reload the board and Cockpit pages; no restart needed.

### Fixed
- Cockpit, light themes: dim labels (`--text-dim`) were unreadable (about 1.6-1.8:1 contrast); they now read as text (`t-38f1`).
- Board, light themes: the Upkeep button's text was unreadable on hover (`t-4064`).
- Cockpit, Add Project in Safari: the "Show hidden" checkbox rendered 0 px wide (`t-b5c7`).

### Added
- `tests/run-board-spec.sh --classify [--solo-runs N] [--base REF]`: reruns each failure that is not in the baseline alone, on the copy and on a copy of REF, and prints a paste-ready baseline entry only for a load timeout that passed every solo run on both (`t-b860`).
- `mutant-sweep` (`tools/mutant-sweep`): generates mutants over a sprint's changed shell and JS lines from one fixed operator table (comparison, boolean and off-by-one flips, negation, return/exit codes, sort/unique, dropped `&&`/`||` operand, dropped regex anchor, widened pattern, emptied string, line deletion), runs each mutant's covering test in a throwaway copy, and lists the survivors; a timeout or Ctrl-C stops the test's whole process group and removes every temp folder. The `mutation-test` skill now runs it at `sprint complete` step 1, before the reviewer and evaluator, and triages every survivor (`t-1fac`).
- `sprint check-evidence <id>`: before the evaluator is dispatched, it checks that every stamped evidence log is fresh at HEAD with exit 0, and names each one to re-stamp or fix, so a stale or failing log no longer costs a failed evaluator run (`t-a3d7`).

### Changed
- Sprint start and close read a one-page checklist first (`skills/sprint/reference/start-checklist.md`, `complete-checklist.md`) and open `start.md` / `complete.md` only for a case the checklist names (bugfix, demo, high-risk, Copilot/Codex/pi, a failed gate…): a normal sprint reads about 1,600 words instead of 14,000.
- `scripts/test.sh` prints each suite's time, the 10 slowest and the total, even when a suite fails; `--list` prints every suite it runs, and `scripts/test-hermetic.sh` now reads that list instead of parsing test.sh (`t-2633`).
- `tools/skill-eval-scope.sh` skips a skill whose only changes are docs outside its `SKILL.md` (reference/, gates/, the gate agents) that no eval case names, since an eval executor is given `SKILL.md` alone; a change to the skill's `evals/evals.json` now counts as a reason to run (`t-a1b1`).
- `scripts/test.sh` runs its suites in parallel (`--jobs N`, default the CPU count up to 8): a full run took 212-235 s instead of 802 s on a 10-CPU Mac, still runs every suite, keeps each suite's output under its header in list order, and exits with the first failing suite's code. `--jobs 1` runs them one at a time and stops at the first failure, as before; suites that share state with another run alone after the batch (`t-abb1`).
- `evidence.sh check` keeps a log fresh when only close-time docs changed since (`LEARNINGS`, `DECISIONS`, `HANDOFF.md`, `PROMOTED.md`, the subagent log), and counts a full board-spec run as `covered` when only the baseline changed and a stamped guard run re-judged the same reports (`t-a3d7`).
- `scripts/test.sh`'s leaked-server check fails only on a board server that run started and left running (it carries the run's `CANON_TEST_RUN`), so your own board or a board spec running alongside no longer fails a test run, and a leaked server whose parent is still running no longer passes it.
- The Themes page (`THEMES.md`) opens with the default themes and a screenshot of the ◐ Theme menu (`t-d695`).

## [0.9.0] - 2026-10-14

Themes for the Cockpit: a ◐ Theme switcher, six built-in themes, and your own themes from theme files.

### Changed
- Cockpit: **◐ Theme** replaces the sidebar's Dark/Light button. It opens a small panel with Mode (System, Light or Dark; System follows your computer) and the theme for that mode, one pick for light and one for dark under System; hover the button to see the theme in use. Canon Dark and Canon Light look as before (`t-2758`).
- Cockpit: six more themes, Catppuccin Mocha and Latte, Tokyo Night, Nord, Dracula and Gruvbox Dark, each from its project's own palette and readable at WCAG AA; hover a theme to preview it, click to keep it. The shell and every open board follow, from the first frame. Credits and licences are in `THEMES.md` (`t-4fa5`). The terminal stays dark for now (`t-2ba3`).
- Cockpit: your own themes. Drop a theme file (a name, a mode and 12 hex colours) in `~/.canon/themes/` and it appears in ◐ Theme under its mode; **Open themes folder** creates the folder with an example. Files are checked by the board and again in the page; a refused file is listed with the reason, and a hard-to-read theme is marked Low contrast. Format and rules: `docs/custom-themes.md` (`t-f889`).

### Fixed
- A light-theme user no longer sees a dark first frame when the Cockpit or a board loads (`t-3735`).
- A board in a Cockpit tab no longer overwrites the standalone board's own saved theme, and a board now accepts a theme change only from the Cockpit window that holds it (`t-2758`).
- A board that reloads, or is still loading when you change the theme, now shows the current theme, and a second Cockpit window follows a theme change instead of undoing it (`t-2758`).
- The sidebar footer buttons stop growing on a wide sidebar and stay centred, and the keyboard-shortcuts button is a little larger (`t-2758`).

## [0.8.0] - 2026-10-13

New tickets start from a short intent skeleton, and a development-version install no longer prints its notice twice.

### Fixed
- `install.sh` with `CANON_REF=main` printed the development-version notice twice (once from the `canon update` it runs, then its own copy); it now prints it once and ends with "Installed the development version (main)." (`t-bb84`).

### Changed
- A new ticket starts from an intent skeleton: `## Problem`, `## Outcome`, `## Constraints` and `## Open questions` (a bug also gets `## Expected` and `## Actual`), each followed by a one-line hint in an HTML comment: the New ticket form shows it as a prompt, and the board hides it once the ticket renders. The board's New ticket form, `tkt create` without `-d`, and a create request to either board with no body all give the same text; `-d` text and a body you cleared are kept as given. At sprint start the plan answers each open question or carries it forward by name, and the board's Plan template now matches the one `sprint start` writes (`t-b0c9`).
- `docs/releasing.md` now gives the push order for a Go change (release and verify the binaries before `public`), checks the branch before a bump, and refreshes getcanon.dev's version badge after a release; `docs/setup.md` explains the uncommitted `.gitignore` lines canon writes (`t-e6d2`).

## [0.7.0] - 2026-10-13

You can now end a Cockpit session you aren't attached to, a new project's first sprint closes without tripping over canon's own setup, and installs that follow `main` say so in plain words.

**After updating, restart the Cockpit daemon** (Admin > Restart) so Reap now and Kill are available: `canon update` fetches the new daemon, but a running one stays on the old version until it restarts.

### Added
- Cockpit: **Reap now** and **Kill** for a session you aren't attached to. Right-click its row under Agents (or Shift+F10, or Ctrl+. then `t` for the active tab's session); Admin's session rows have the same buttons. Reap now saves and ends, as the idle reaper would, and isn't offered while a session needs you, is working or shows a Copilot menu; Kill ends at once without saving. Both ask first, and Kill's dialog opens on Cancel. A scratch session's leftovers are noted in HANDOFF.md and its chip closes (`t-3c9a`).

### Fixed
- A new project's first `sprint complete` was refused because registering canon's skills edits the project's tracked `.gitignore` (and `.gitattributes`) and leaves the edit uncommitted. The close check now lets those two files through when they are exactly what canon's own setup makes of them, and still refuses any other change in them (`t-52f0`).

### Changed
- On the development version (main), the installers, `canon update` and `canon version` now say so in plain words — "You're on the development version (main): the newest changes, before they're released and without a release's verification." — and name the one command for the latest release, `canon update --to latest`. `canon version` reads `canon <version> (development version, following main)`; `canon --help` and `docs/setup.md` use the same words. The old wording ("not checksum-verified", "returns to verified releases") is gone (`t-d744`).
- `docs/agent-playbook.md`: approval binds to the exact proposal a human reviewed (re-checked before applying, end state verified), and a credential broker keeps tokens out of the agent's sandbox, with the existing hand-off rules as the fallback.

## [0.6.0] - 2026-10-12

The Cockpit's agent rows show which project each session is in and how long it has run; the Model Tiers seed adds the 5.5 models; an escaping hole that let a quote in a path or a skill's output break out of an HTML attribute is closed on every page. The Cockpit shell's code is split out of `cockpit.html` the way the board's was, with nothing changing on screen.

**If you edited Admin > Model Tiers:** your saved copy (`~/.canon/cockpit/model-tiers.json`) is read before the new seed, so the 5.5 models don't appear there. To get them, rename or delete that file (under `$CANON_HOME/cockpit/` if you set `CANON_HOME`) and reload the Cockpit; it falls back to the new seed. Then re-apply your own edits in Admin.

### Added
- Cockpit sidebar: each Agents row has a third line with the project and the time spent in the session so far (`ToDo · 32m in session`, or `ToDo · 1h 30m` when it would be cut off); the hover tip has everything, including the start time. Admin's session row ends with the same total (`t-aca6`).
- Admin > Model Tiers seeds Claude Sonnet 5.5, Claude Haiku 5.5 and gpt-6.1-sol; the Light tier now defaults to Haiku 5.5 (`t-99b2`).
- `sprint check-review-notes <id>` checks a reviewer's `review-notes.md` with the same rule `sprint complete` enforces; the reviewer runs it before returning and the orchestrator right after the dispatch, so a malformed report is rewritten at once instead of refused at close (`t-c38e`).

### Changed
- The Cockpit shell's CSS and script load from `tools/sprint-check-app/static/` (four `cockpit-*.css` files, and ten ES modules behind `static/cockpit-main.js`), and its inline `onclick` handlers are listeners. Nothing changes on screen (`t-783a`, `t-565f`).
- Sprint research asks what *reads* a changed file (every reader, sibling, test and fixture), not only what imports it (`t-e17d`).

### Fixed
- Cockpit sidebar: the version number sits next to "Canon Cockpit" instead of at the far edge of the row when the sidebar has spare width, as on Windows (`t-9f20`).
- Cockpit, light theme: the active tab reads as filled, like the dark theme — the light background deepens to `#e8e8f0`, so the tab still merges into the board below it; the Model Tiers tab underline keeps its contrast (`t-83c9`).
- Board: clicking a "why" alternative-path link runs the search instead of throwing `apply is not defined` (`t-10dc`).
- Board docs: an image whose file name contains `&` (or a quote) now loads (`t-d2e1`).

### Security
- Both pages' `esc()` now escape `"` and `'`, so a value with a quote can no longer close an HTML attribute and add an event handler. The exposed values included a skill run's output in the Upkeep tooltip, worktree paths and branch names. Four server values that reached the page with no escaping at all are escaped too: the Skill Eval status and case counts, the commit panel's in-progress ticket id, and the outcome counts on board cards (`t-d2e1`).

## [0.5.0] - 2026-10-11

The board's code is split out of `app.html` into `static/` (CSS files and ES modules behind one entry), with nothing changing on screen. A version bump no longer changes the release binaries, so the cockpit daemon reports the installed version. The test suite runs from a worktree and keeps git's hook environment out.

### Changed
- The board's CSS and the doc editor's key handling load from `tools/sprint-check-app/static/` (`GET /static/<name>`, both servers, no build step); `app.html` is 2,000 lines shorter (`t-9b2d`).
- The board's main script loads from eleven `static/board-*.js` files instead of one inline script in `app.html`, which is now markup only (615 lines, from 6,808). Nothing changes on screen; a page load makes 11 more same-origin requests (`t-c58e`).
- Those eleven files are now ES modules loaded by one entry, `static/board-main.js`, and the board no longer puts its functions on `window`. Nothing changes on screen. The board's Node tests need Node 22.12 or later (they `require()` the modules) (`t-1543`).
- docs/learnings.md walks through a worked example of the learnings flow in a consumer project (`t-fb09`).
- docs/setup.md explains how `canon update` works: the two tracks, what it does for each kind of install, and every refusal (`t-153f`).

### Fixed
- A version bump no longer changes the release binaries: they read `VERSION` from the install, so the cockpit daemon now reports the installed version (a 0.4.0 install showed 0.3.0), and `scripts/release-daemon.sh` writes its own manifest when an older release's asset differs from today's build instead of stopping (`t-0859`, `t-7f09`).
- `tools/sprint-headless-eval` finds its repository when canon is a linked worktree (`.git` is a file there), and the test suite runs from a worktree and from a checkout under a symlinked path such as macOS `/var`; `tests/skills-uninstall.sh` now works on a scratch copy and no longer overwrites a checkout's `.claude/settings.json` or deletes its pre-commit hook (`t-1cfc`, `t-80fc`).
- The pre-commit hook no longer hands git's own repository (`GIT_DIR`, `GIT_INDEX_FILE`, `GIT_WORK_TREE`, `GIT_PREFIX`) to your test suite; a suite that ran `git init` or `git config` in a temp directory could change the real repository (`t-ce0b`). Run `canon update` to refresh the installed hook.
- The review and evaluation gates are told never to run `canon update`, `skills.sh`, `install.sh`, an uninstall or the daemon without a pinned `HOME`, `CANON_HOME`, `TMPDIR` and `XDG_CONFIG_HOME` (`t-ce0b`).

## [0.4.0] - 2026-10-09

Updates are verified by default: `canon update` and the installers take the latest verified release (`main` is now the opt-in). The shipped binaries are built with a pinned Go 1.27.2, which clears the vulnerabilities found in Go 1.27.1. If you are on v0.3.0, run `canon update --to main` once (its older updater does not know `--to latest`); after that a plain `canon update` is enough.

### Added
- Releases are verified: `canon update --to vX.Y.Z` (git installs) and the Windows installer check the release against the published manifest at getcanon.dev/releases.txt, and refuse, changing nothing, if it is unreachable, missing, malformed or disagrees. The Windows zip is checked against its SHA-256 before extraction. `main` stays unverified and says so (`t-34f1`).
- `scripts/release-zip.sh` builds the release zip; `scripts/release.sh` attaches it to the GitHub release and prints the manifest line.
- Gate runtime: `tools/evidence.sh stamp` writes builder evidence that names the commit it tested, `check` says whether a log is still fresh, and the evaluator reuses a fresh log for repeats of the same command while still running its own floor (changed suites, mutants, a spot-check) under a 25-minute budget; the evaluator's minutes are now recorded in the Wrapup Gates `eval` row (`t-e3cd`).
- Skill evals on change: `sprint complete` runs the evals of any skill whose instructions (or a gate agent) the sprint edited, advisory only, and records the pass rate in `skills/<name>/evals/history.jsonl` (`tools/skill-eval-scope.sh`, `tools/skill-eval-history.sh`); a defect traced to a skill's own instructions can become an `evals.json` case (`t-8d28`).

### Changed
- `canon update` and the installers follow the latest verified release by default, like most software; `main` is the opt-in development track (`canon update --to main`, `CANON_REF=main`). The newest release is read from the same published manifest as `--to vX.Y.Z` (`tools/release-manifest.sh --latest`, numeric order, same checks, no fallback). An install made before this moves to the latest release on its next plain update, once, with a message (local commits or uncommitted changes refuse, changing nothing). A rollback with `--to vX.Y.Z` is not sticky (from v0.4.0: v0.3.0's older updater still refuses a plain update as pinned; run `canon update --to main` once). `canon version` says when the install follows main. A new install that cannot verify a release installs nothing (`t-65c9`).

### Security
- The prebuilt binaries are built with a pinned Go 1.27.2, not whatever Go is installed: `toolchain go1.27.2` in `tools/cockpit-daemon/go.mod`, and a `GO_TOOLCHAIN` file in `tools/sprint-check-go` and `tools/sprint-headless-json-go` that `scripts/release-daemon.sh` builds with. Go 1.27.1 had 6 net/http and HTTP/2 vulnerabilities the daemon's loopback server could reach and 9 in the Windows board exe; `govulncheck` now reports no reachable vulnerability in any of the three (the one advisory still listed at module level for the daemon, GO-2026-5932, is the unmaintained `x/crypto/openpgp` package, which has no fix and which the daemon does not link). `scripts/release-daemon.sh` sets each build's toolchain explicitly and checks every built binary with `go version -m` before publishing. `golang.org/x/crypto` is v0.58.0, which clears the 13 Dependabot alerts (the daemon never called that code). Because a pin lives in the source folder, the fix ships as new releases; v0.3.0's manifest keeps pointing at its own assets (`t-7efe`).

## [0.3.0] - 2026-10-08

The first tagged release. The highlights since canon became installable on Windows; earlier history is not itemised.

### Added
- `canon update --to <vX.Y.Z|main>` pins an install to a release, or returns it to main (`t-30fc`).
- `--json` on `tkt ls`, `tkt show` and `sprint status`, with the shapes in `tools/ticket.md` (`t-262a`).
- One-line Windows install and the same `canon` command in PowerShell, cmd and Git Bash (`t-8716`, `t-03a8`).
- `canon wait`, to block until a session needs you or is done (`t-d9e6`), and `canon uninstall` (`t-3897`).
- Cockpit: two projects side by side or stacked (`t-416c`), and a keyboard prefix (`ctrl+.` by default) with a `?` cheat sheet (`t-a198`).
- Projects that are not git repositories can be registered; canon keeps its own record of what the agent changed (`t-d538`).
- The cockpit daemon, the Windows board and the headless helper are checksum-verified release assets fetched on install and update, not committed binaries (`t-9383`).

### Changed
- `sprint complete` refuses a close when tracked files changed after the evaluator graded (`t-1b74`), and rejects a reviewer report that lists no per-concern line (`t-de16`).

### Fixed
- Windows: a worktree's tickets landed under the worktree instead of the project's `.tickets/`, and the stale-evaluation check never matched there (`t-7301`).
