# canon: Project-Local Instructions

Canon-specific guidance that applies only in this repo. Global instructions are in `~/.claude/CLAUDE.md`.

## Agent Design

- One skill, one job. A skill that does two things is two skills waiting to be separated.
- Compose agents from tools + context + prompts — not inheritance hierarchies.
- Request only the tools the current task needs. Bloated tool schemas degrade reasoning.
- Prefer reversible actions. Confirm before irreversible ones (send, delete, publish, deploy).
- Fail loudly — surface ambiguity rather than guessing silently.
- Solve with one agent before building a multi-agent pipeline. Complexity compounds failure.
- Requirements define intent; code defines reality. The gap between them is where hallucination lives.

## Worktrees (Parallel Agents)

When running multiple Claude Code instances in parallel worktrees:
- Each worktree uses a long-lived tracking branch (e.g., `claude-code-1/main-1`)
- After a PR merges, reset the tracking branch from inside the worktree: `tkt worktree-reset` (fetches first, refuses on uncommitted, untracked or unpushed work, shows what goes and asks; `--dry-run` only prints)
- The worktree keeps its identity across sprints — only the work branch changes

## Running tests and commits from a Cockpit session

A Cockpit or desktop session exports `CANON_BOARD_WAIT_SECS`, `CANON_NO_BROWSER` and `COCKPIT_*` (`STATE_DIR`, `PROJECT_ROOT`, `TICKET`, `AGENT`, `SESSION`). They leak into `scripts/test.sh` and the pre-commit hook's covering suites: `work-beat`, `canon` (board browser-open) and `sprint-check-delegate` fail with no real regression (t-d889: the release commit and a full-suite stamp both failed). Run `sprint evidence stamp ... -- scripts/test.sh` and any commit that touches `VERSION` or `CHANGELOG.md` as `env -u CANON_BOARD_WAIT_SECS -u CANON_NO_BROWSER -u COCKPIT_STATE_DIR -u COCKPIT_PROJECT_ROOT -u COCKPIT_TICKET -u COCKPIT_AGENT -u COCKPIT_SESSION -u COCKPIT_BOARD_PORT <command>`. Unset every `COCKPIT_*` variable the session exports (`env | grep '^COCKPIT_'`), not only this list (t-84b1; class: env-unset-list-incomplete; id: P-149).

## Releases

Before saying whether a change needs a release or a new `canon-go` build, run `scripts/check-binaries-released.sh` and read `docs/releasing.md`: a `_test.go` edit under `tools/canon-go` moves the build key too, so the diff is not the test. Order, commands and the site steps live in that doc only.

@AGENTS.md
