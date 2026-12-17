---
gate: guard
kind: run
miss: the pair of eval-report-unshown: a report whose run-id the evaluator showed (sprint eval-report show) is backed by its transcript and passes the hand-back check, so a green run proves the check ran (CLAUDECODE and the config dir are set by the case, never the caller's)
source: t-87bd
cmd: cd repo && CLAUDECODE=1 CLAUDE_CONFIG_DIR="$PWD/../claude" bash "$CANON_ROOT/tools/sprint" eval-report check t-abcd
expect_exit: 0
expect_text: eval-report check: ok
---
