---
gate: guard
kind: run
miss: an evaluator report written with the run-id in a shell variable and never shown reached the close, which refused it (t-dffa): the transcript held no run-id, and nothing said why or at hand-back
source: t-87bd
cmd: cd repo && CLAUDECODE=1 CLAUDE_CONFIG_DIR="$PWD/../claude" bash "$CANON_ROOT/tools/sprint" eval-report check t-abcd
expect_exit: 1
expect_text: Likely cause: an evaluator ran for t-abcd, but the run-id never appears
---
