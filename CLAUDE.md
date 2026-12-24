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

## Releases

Before saying whether a change needs a release or a new `canon-go` build, run `scripts/check-binaries-released.sh` and read `docs/releasing.md`: a `_test.go` edit under `tools/canon-go` moves the build key too, so the diff is not the test. Order, commands and the site steps live in that doc only.

## Cost and Speed Figures

Before proposing, ranking or judging work on cost, close time or tests, read the figures in `~/Developer/canon-content/Reports/` (private repo): `canon-cost-performance.md` (weekly trend, findings; its script's `--closes N` gives the close baseline) and `test-map/` (slow suites, what they caught). Add new measurements to those scripts, never a second one in a ticket folder.

@AGENTS.md
