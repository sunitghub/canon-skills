---
name: ticket
description: Bundled minimal ticket system (tkt) for creating, tracking, and closing tasks. Used by sprint and sprint-check.
category: tools
tags: [project-management, tasks, cli, git]
hidden: true
---

# Ticket — Task Tracking

This project uses `tkt` for task management — a minimal ticket system bundled with canon.
New tickets are stored as `.tickets/<id>/ticket.md` with YAML frontmatter.
Legacy flat `.tickets/<id>.md` tickets remain readable.

## Key Commands

```bash
tkt create "title" [-t bug|feature|task|epic|chore] [-p 0-4] [-d "desc"]   # no -d: the body is the intent skeleton (Problem, Outcome, Constraints, Open questions; a bug adds Expected, Actual)
tkt ls                        # list all tickets
tkt ls --status=in_progress   # filter by status
tkt ls --json                 # machine-readable (see "Machine-readable output")
tkt start <id>                # mark in_progress
tkt current                   # show active ticket
tkt close <id> [--no-sprint]  # mark closed (refuses without --no-sprint — directs to sprint complete if sprint docs exist, or to sprint start/--no-sprint otherwise)
tkt archive <id>              # mark archived (hidden from board, searchable)
tkt reopen <id>               # reopen
tkt ci <id> [on|off]          # mark CI-eligible for headless grading (default on); reminds you to `git add -f` the ticket's docs where .tickets/ is gitignored
tkt gate <id> [eval|full]     # headless gate mode: eval-only vs full (needs ci on)
tkt manual <id> [on|off]      # user-tested close: your sign-off (sprint manual-qa) replaces re-testing; evaluator read-only; refused at the close for high-risk or gate-file work
tkt copy-back <id>            # copy a worktree's own ticket folder back to main (the board's Done/Discard runs it)
tkt why <file>                # tickets whose commits touched a file
tkt tags <id> [csv]           # print or replace a ticket's tags (tkt create --tags a,b); the board finds them with tag:x; lowercase letters, digits and dashes, at most 8; an empty list clears them
tkt show <id> [--json]        # show full ticket
tkt learn <id> [--force]      # distill a closed sprint's deviations/findings into an UNPROMOTED .tickets/<id>/learnings.md candidate (proposes, never promotes)
tkt compact [--older-than DAYS] [--dry-run]  # shrink old closed tickets' evidence/ (default 14 days); sprint complete runs it and commits its own deletions as `chore: tkt compact` (t-e07c)
tkt send-issue <id> [--dry-run] [--public] [--allow-unpushed] [--manual-after-merge] [--launch [--yes]] [--plan-draft]  # post the ticket as an issue on origin's GitHub repo for a Claude cloud session (a Manual ticket only with --manual-after-merge: the cloud copy leaves out its [manual] criteria and has Manual off, the local ticket stays Manual and open until you test the merged result, t-e790; refuses when commits are on no branch of origin: push first, or --allow-unpushed; --plan-draft sends a written, unapproved plan without approving it: the cloud session runs the spec check and waits for the approval, t-9285; an in-progress ticket with no live session can be sent and goes back to open); --launch also starts it with `claude --cloud` (on a ticket that was already sent it starts the session on its issue and creates nothing; a capped file the plan lists with under 10% left is named in the issue, t-cc88)
tkt import-issue <N> [--body-file F]  # in the cloud session: rebuild .tickets/<id>/ from that issue (sprint import-issue also starts it); read through gh (no --body-file) it also sets `runs: github` when a PR saying "Fixes #<N>" exists, so a ticket recovered after its folder was lost shows its cloud state on the board (t-4b34); refuses, writing nothing, an issue whose author is not OWNER, MEMBER or COLLABORATOR of the repo (t-fe22)
tkt export <id> [--public]          # at the cloud close: send .tickets/<id>/ back (with the PR, or to canon-results/<id>)
tkt import-results <id> [--pr N]    # on your machine: bring canon-results/<id> (or, for a tracked .tickets/, the PR head) back; local edits kept in .before-import/; a ticket with a `github:` line and no `runs:` gets `runs: github` (the results coming back are the evidence)
tkt sync-issues [--dry-run [--json]] [--only N[,N...]] # make a ticket of each open issue labelled canon that no ticket links to (labels: bug|feature|task|chore|epic, p0-p4); --json: the dry run as one object (Factory › GitHub's Intake); --only: make tickets for just those issue numbers (refuses, writing nothing, any that is not waiting); an issue whose author is not OWNER, MEMBER or COLLABORATOR is skipped with that reason (t-fe22)
tkt github-doctor [--json]          # read-only GitHub readiness: gh installed and signed in, then 2.1 repo on GitHub, 2.2 origin points at it, 2.3 first push (public/private shown), test command (optional); the cloud recipe (Cockpit: Factory › GitHub)
tkt cloud-env [--json]              # this project's Claude cloud environment recipe (domains, setup script) from tools/cloud-env.sh; Go projects get the Go part
tkt merge <id> [--test CMD] [--yes | --check]  # Check & merge any closed ticket: one sent to GitHub merges its PR (merge-pr, same options plus --pr N); any other merges its worktree branch into the project's default branch (origin/HEAD, else main or master) here, as one merge commit, after the same checks and its tests on that branch + the work branch; a main checkout on another branch stays there (the default branch moves by ref)
tkt merge-pr <id> [--pr N] [--test CMD] [--yes | --check]  # on your machine: check a cloud ticket's PR (evaluator passed on its head, own repo, mergeable, suite green on base + PR) and merge it after a y, then fast-forward the local base branch, or merge GitHub's into it when it has local commits (t-dde9) (when your own changes to a file stop that, fix them and run `tkt merge-pr <id>` again: on a ticket already merged it only retries the local update); --check reports readiness without running anything; progress shows while the tests run (CANON_PROGRESS_SECONDS without a terminal, default 30); a red run names the FAILED/FAIL lines and keeps the full log (path printed)
tkt merged <id> --pr N [--sha S]   # record a PR merged outside merge-pr (by hand): checks GitHub says MERGED and the PR head is on origin's base, then writes merged:, the github.md trail and the github.merged event (nothing is written when a check fails; a ticket with merged: is left alone). The board's GitHub poll does the same by itself (actor: system)
tkt github-status <id> [--json]      # where a ticket sent to GitHub stands: sent, branch (pushed, no PR), pr-open, results-ready, results-in or merged, plus the canon.mirror remotes (read-only apart from fetching a PR head past graded-head that is not local yet; what the board polls; a PR GitHub says is merged that the ticket has no merged: for is recorded once, as `tkt merged` does, or comes back as a `warning` when a check fails)
tkt open-pr <id>                     # open the PR a cloud session did not, from its pushed branch (a commit naming <id>), with "Fixes #N"
tkt push-main                        # push origin's default branch (what GitHub merged, never the local one) to each `git config canon.mirror` remote (opt-in, never forced; prints how to undo); in canon it refuses a commit whose binaries are not released (`scripts/check-binaries-released.sh --rev`)
tkt release-check <sha>              # exit 1 when <sha> ships binaries not yet released; canon's pre-push hook (scripts/install-hooks.sh) runs it for every push to a canon.mirror remote (t-4ea4)
tkt land <id> [--pr N] [--fix]   # continue an imported cloud ticket here: a worktree at the PR head with the ticket bound to it (--fix: even when the PR head's verdict passes, for a suite that fails here); after sprint complete there, `tkt land <id> --finish` removes it (never pushes or merges)
tkt finish <id> [--check | --push --yes | --reset --yes | --dismiss]  # after tkt merge: list or push the default branch to origin (never forced; when origin moved on, Push first merges origin's branch into it), then reset the ticket's worktree; --dismiss hides the board's Finish step
tkt worktree-reset [--yes | --dry-run]  # in a linked worktree whose PR merged: fetch, then reset its long-lived tracking branch to origin's default branch. Refuses (one line, with the fix) in the main checkout, on the default branch, on a detached HEAD, on uncommitted or untracked files (canon's .agents/skills and .claude/skills links aside), on commits on no remote, on skip-worktree/assume-unchanged files, mid merge/rebase/cherry-pick/revert, or when the fetch fails. Prints the commits and files it drops and the new tip; stash and other worktrees are a notice (shared, untouched). Asks once (--yes skips; no terminal refuses). Never pushes, deletes a branch or removes a worktree
tkt take-back <id> [--close-issue]   # bring a ticket sent to GitHub back to this machine (clears runs: github; --close-issue also closes the issue and clears github:)
tkt commit-push <id> [--dry-run] [--file <path>]... [--message <text>]  # commit exactly the named files in the ticket's checkout, then push its branch to origin (never forced; -u for a new branch; refused when origin is ahead, when an unpushed commit names another open or in-progress ticket, or, in tkt's own repository only, when it changes binaries canon has not released, t-9285, t-9087: no other project's script is ever run for this); --dry-run lists branch, files and what the unpushed commits are
tkt pr-ready <id> [--pr N]           # mark the ticket's own open, same-repo draft PR ready so merge-pr can merge it (the board's Mark ready); undo: gh pr ready --undo N
```

`tkt compact` touches only closed or cancelled tickets whose `ticket.md` is older than DAYS. It deletes the raw
board-spec JSON reports (`evidence/**/board-spec-*-run*.json`) and packs every other evidence file into
`evidence.tgz`, removing the loose files only after the archive lists them all. A file cited by path stays loose: in the
ticket's own docs, in an open or in-progress ticket's docs, or in a tracked repo file. Symlinks are never followed.
Restore one ticket with `tar -xzf .tickets/<id>/evidence.tgz -C .tickets/<id>`.

After `tkt learn <id>` writes a candidate, the `learnings-sweep` skill (not a `tkt` subcommand —
see `skills/learnings-sweep/SKILL.md`) upserts one row into root `LEARNINGS.md`, an always-current
index across tickets. The sprint close protocol has the agent run it in single-ticket mode (the
`sprint complete` CLI does not call it); run the skill in its `--full` mode by hand to backfill or
reconcile the whole repo.

## Machine-readable output

`--json` is on `tkt ls`, `tkt show` and `sprint status`. Pure bash and awk, no `jq` or Python. Text output is unchanged without the flag. On an error (unknown or ambiguous id) stdout stays empty and the message goes to stderr, exit 1.

| Command | Output |
|---|---|
| `tkt ls [--status=X] --json` | array of `{"id","status","type","priority","title"}`; `priority` is a number (`null` if the ticket has none); `[]` when none match |
| `tkt show <id> --json` | `{"id","status","type","priority","created","title","body","eval_override","eval_fail_count","manual"}`; `body` is the text below the title line without its leading blank line; as in text mode, every later line is kept, `# ` and `---` lines included; `eval_override` and `demo` are booleans, `eval_fail_count` a number, defaulting to `false`/`0` when the frontmatter line is absent |
| `sprint status --json` | `{"active":true,"ticket":<tkt show --json>,"files":{"ticket.md":bool,"acceptance.md":bool,"plan.md":bool}}`; with no active sprint `{"active":false}` and exit 1 |

Strings are JSON-escaped (`"`, `\`, and control characters as `\n`, `\t`, `\r`, `\b`, `\f` or `\u00XX`); UTF-8 passes through. `canon sessions --json` covers live sessions.

## Sprint Artifacts

Core sprint-ticket artifacts (see `standards/ticket-layout.md` for the authoritative full field contract and doc lifecycle):

| File | Written by | Purpose |
|---|---|---|
| `ticket.md` | `sprint start` / `tkt` | Frontmatter + description |
| `acceptance.md` | agent at sprint start | Done criteria + test plan + QA |
| `plan.md` | agent at sprint start | Approach + decisions |
| `research.md` | agent at sprint start | Objective truth: relevant files, system model, constraints |
| `review-notes.md` | agent at sprint complete (normal+) | Advisory reviewer findings + verdict |
| `eval-report.md` | agent at sprint complete (non-trivial: normal, high-risk, bugfix) | Adversarial per-criterion grades + verdict |
| `summary.md` | agent at sprint complete | Plan-vs-actual table + close prose |

`summary.md` appears as a **Summary** tab on the board — read-only once the
ticket is closed. It is the permanent record of what was delivered versus what
was planned.

## Closing Sprint Work

Use `sprint complete` for sprint work. It validates required sprint files and
acceptance checkboxes before closing the active ticket.

`tkt close <id>` on its own refuses to close: it directs you to `sprint complete`
if the ticket has sprint docs, or to `sprint start`/`--no-sprint` if it doesn't.
Genuinely doc-less/backlog tickets, or a sprint being deliberately abandoned
without completing it, close via the explicit `tkt close <id> --no-sprint`.

## Agent Workflow

- Before starting work: run `tkt ls` to understand open tasks.
- **When picking up a task: run `tkt start <id>` before writing any code.** This records `.tickets/ACTIVE` so agents agree on the current task, and (`tools/work-beat`) `.tickets/ACTIVE.beat`, the heartbeat that makes the board show Working instead of Resume while an agent is on it.
- Include the ticket ID in every commit body (e.g. `Closes: t-8ms5`) per `standards/efficiency.md`'s Git conventions — type-prefixed subject, not a bare ticket-ID prefix.
- **Do not run `tkt close <id>` for sprint work.** Use `sprint complete` so
  validation runs consistently.
- Don't create tickets for trivial 1-line fixes. Use judgment.
- Prefer updating an existing ticket over creating a duplicate.

## Notes

- Ticket IDs appear in git log via the commit body's `Closes: t-xxxx` line.
- Priority: 0 = highest, 4 = lowest. Default is 2.
- `tkt` is bundled with canon in `tools/tkt` — no external install needed.
- Legacy flat `.tickets/<id>.md` tickets are kept readable for compatibility with older canon projects and simple external tooling. New canon tickets use `.tickets/<id>/ticket.md`.
