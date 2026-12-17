#!/usr/bin/env bash
# a project whose evaluator report holds a run-id taken at run time (the transcript check's window is relative to it), and a Claude Code config
# dir with the evaluator's subagent transcript: it holds the ticket id, the protocol file and the verdict line, and (TRANSCRIPT_SHOWS_RUNID) the run-id
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main repo && cd repo
git config user.email t@t && git config user.name t
mkdir -p .tickets/t-abcd
printf -- '---\nid: t-abcd\nstatus: in_progress\n---\n# t\n' > .tickets/t-abcd/ticket.md
echo x > a.txt && git add a.txt && git commit -qm one
H="$(git rev-parse HEAD)"; RID="$(date +%s)-4242"
printf 'evaluator-run-id: %s\ngraded-head: %s\nModel: sonnet\n\n## Verdict\npass: all criteria met\n' "$RID" "$H" > .tickets/t-abcd/eval-report.md
D="$PWD/../claude/projects/p/s/subagents"; mkdir -p "$D"
printf '{"agentType":"canon-evaluator"}\n' > "$D/agent-x.meta.json"
printf '{"type":"user","message":{"role":"user","content":"Follow skills/sprint/reference/eval.md for t-abcd"}}\n' > "$D/agent-x.jsonl"
# t-dffa's shape: the run-id went into a shell variable and the report, and was never printed, so its value is not in the transcript
printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"R=$(sprint run-id); printf \\"evaluator-run-id: $R\\\\n\\" > .tickets/t-abcd/eval-report.md; echo pass: all criteria met >> .tickets/t-abcd/eval-report.md"}}]}}\n' >> "$D/agent-x.jsonl"
