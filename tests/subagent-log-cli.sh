#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
SUBAGENT_LOG="$ROOT/tools/subagent-log.sh"

project="$(make_project)"
trap 'rm -rf "$project"' EXIT

# ── CLI-arg mode writes to the calling project's own root, not canon's ──────
(cd "$project" && "$SUBAGENT_LOG" --agent-id abc123 --agent-type evaluator)
log="$project/.claude/subagent-runs.jsonl"
assert_file_exists "$log"
assert_count 1 '"agent_id":"abc123"' "$log"
assert_count 1 '"agent_type":"evaluator"' "$log"

# Confirm it did NOT write into canon's own log.
canon_log="$ROOT/.claude/subagent-runs.jsonl"
if [[ -f "$canon_log" ]]; then
  assert_count 0 '"agent_id":"abc123"' "$canon_log"
fi

# ── Second call appends, does not overwrite ─────────────────────────────────
(cd "$project" && "$SUBAGENT_LOG" --agent-id def456 --agent-type reviewer)
assert_count 1 '"agent_id":"abc123"' "$log"
assert_count 1 '"agent_id":"def456"' "$log"

# ── t-d0f9: a row carries neither session_id nor transcript_path; both flags are refused ─
assert_count 0 'session_id' "$log"
assert_count 0 'transcript_path' "$log"
for bad in "--session-id x" "--transcript-path /tmp/x"; do
  set +e
  # shellcheck disable=SC2086
  (cd "$project" && "$SUBAGENT_LOG" --agent-id gone1 $bad 2>"$project/bad-err"); rc=$?
  set -e
  assert_eq 1 "$rc"
  assert_count 1 'unrecognized argument' "$project/bad-err"
done
assert_count 0 '"agent_id":"gone1"' "$log"
# No arguments is a usage error (the stdin hook-payload mode is gone).
set +e
(cd "$project" && echo '{"agent_id":"stdin1"}' | "$SUBAGENT_LOG" 2>"$project/bad-err"); rc=$?
set -e
assert_eq 1 "$rc"
assert_count 0 '"agent_id":"stdin1"' "$log"

# ── t-5ef3: cost flags land on the row; tier comes from the ticket's plan.md ─
mkdir -p "$project/.tickets/t-cost"
printf '## Sign-off\nTier: **Normal** | Risk: low\n' > "$project/.tickets/t-cost/plan.md"
(cd "$project" && "$SUBAGENT_LOG" --agent-id cost1 --agent-type evaluator --tokens 0099000 --minutes 12.5 --tool-uses 40 --ticket t-cost --outcome budget)
assert_count 1 '"agent_id":"cost1","agent_type":"evaluator","tokens":99000,"minutes":12.5,"tool_uses":40,"ticket":"t-cost","tier":"normal","outcome":"budget"}' "$log"
# An explicit --tier wins over plan.md's, lowercased like it so gate-cost groups them together.
(cd "$project" && "$SUBAGENT_LOG" --agent-id cost2 --tokens 1 --ticket t-cost --tier Bugfix)
assert_count 1 '"agent_id":"cost2","agent_type":"","tokens":1,"ticket":"t-cost","tier":"bugfix"}' "$log"
# Without the flags the row keeps its old shape exactly.
(cd "$project" && "$SUBAGENT_LOG" --agent-id plain1 --agent-type reviewer)
assert_grep '"agent_id":"plain1","agent_type":"reviewer"}$' "$log"

# ── t-3a14: --model lands last; without it the row is byte-identical to the same flags' row ─
(cd "$project" && "$SUBAGENT_LOG" --agent-id mod1 --agent-type evaluator --tokens 5 --ticket t-cost --outcome pass --model claude-sonnet-5)
assert_count 1 '"agent_id":"mod1","agent_type":"evaluator","tokens":5,"ticket":"t-cost","tier":"normal","outcome":"pass","model":"claude-sonnet-5"}' "$log"
(cd "$project" && "$SUBAGENT_LOG" --agent-id mod2 --model openai:gpt-5.1)
assert_grep '"agent_id":"mod2","agent_type":"","model":"openai:gpt-5.1"}$' "$log"
(cd "$project" && "$SUBAGENT_LOG" --agent-id same1 --agent-type evaluator --tokens 5 --ticket t-cost --outcome pass)
assert_grep '"agent_id":"same1","agent_type":"evaluator","tokens":5,"ticket":"t-cost","tier":"normal","outcome":"pass"}$' "$log"

# ── t-2f0b: --source lands after --model; a correction (same agent id) keeps the first row's outcome and model unless it gives them ─
(cd "$project" && "$SUBAGENT_LOG" --agent-id src1 --agent-type evaluator --tokens 7 --ticket t-cost --outcome pass --model claude-sonnet-5 --source typed)
assert_count 1 '"agent_id":"src1","agent_type":"evaluator","tokens":7,"ticket":"t-cost","tier":"normal","outcome":"pass","model":"claude-sonnet-5","source":"typed"}' "$log"
(cd "$project" && "$SUBAGENT_LOG" --agent-id src1 --agent-type evaluator --tokens 8 --ticket t-cost --source transcript)
assert_count 1 '"agent_id":"src1","agent_type":"evaluator","tokens":8,"ticket":"t-cost","tier":"normal","outcome":"pass","model":"claude-sonnet-5","source":"transcript"}' "$log"
assert_eq 1 "$(grep -c '"agent_id":"src1"' "$log")"
(cd "$project" && "$SUBAGENT_LOG" --agent-id src1 --agent-type evaluator --tokens 9 --ticket t-cost --outcome fail --model claude-opus-5)
assert_count 1 '"tokens":9,"ticket":"t-cost","tier":"normal","outcome":"fail","model":"claude-opus-5"}' "$log"
(cd "$project" && "$SUBAGENT_LOG" --agent-id src2 --source guess >/dev/null 2>&1) && fail "--source guess was accepted"
assert_eq 0 "$(grep -c '"agent_id":"src2"' "$log")"

# ── A bad cost value fails loudly and writes nothing ─────────────────────────
rows_before="$(wc -l < "$log" | tr -d " ")"
# shellcheck disable=SC2089  # the quoted case is passed literally, on purpose
for bad in "--tokens 12k" "--tool-uses -1" "--minutes 1e3" "--minutes 01.5" "--outcome partial" "--tier a\"b" "--ticket .." "--ticket ../x" "--tokens" "--outcome"; do
  set +e
  # shellcheck disable=SC2086,SC2090  # split on purpose: flag and value
  (cd "$project" && "$SUBAGENT_LOG" --agent-id bad1 $bad 2>"$project/bad-err"); rc=$?
  set -e
  assert_eq 1 "$rc"
done
assert_eq "$rows_before" "$(wc -l < "$log" | tr -d " ")"

# ── t-3a14: a hostile or empty --model is refused and appends nothing ────────
long_model="$(printf 'm%.0s' $(seq 81))"
for bad in 'a"b' 'a b' $'a\nb' 'a,b' 'a{b' 'a}b' '' "$long_model"; do
  set +e
  (cd "$project" && "$SUBAGENT_LOG" --agent-id bad2 --model "$bad" 2>"$project/bad-err"); rc=$?
  set -e
  assert_eq 1 "$rc"
  assert_count 1 'model takes a model id' "$project/bad-err"
done
set +e
(cd "$project" && "$SUBAGENT_LOG" --agent-id bad2 --model 2>"$project/bad-err"); rc=$?
set -e
assert_eq 1 "$rc"
assert_count 1 'subagent-log.sh: --model needs a value' "$project/bad-err"
(cd "$project" && "$SUBAGENT_LOG" --agent-id max80 --model "${long_model:1}")
assert_eq "$((rows_before + 1))" "$(wc -l < "$log" | tr -d " ")"
assert_count 0 '"agent_id":"bad2"' "$log"

err_file="$project/subagent-log-err"
help_file="$project/subagent-log-help"

# ── Unrecognized arg fails loudly with usage, does not silently exit 0 ──────
set +e
(cd "$project" && "$SUBAGENT_LOG" - 2>"$err_file"); rc=$?
set -e
assert_eq 1 "$rc"
assert_count 1 'unrecognized argument' "$err_file"

# ── Missing --agent-id fails loudly with usage, does not silently exit 0 ───
set +e
(cd "$project" && "$SUBAGENT_LOG" --agent-type reviewer 2>"$err_file"); rc=$?
set -e
assert_eq 1 "$rc"
assert_count 1 'agent-id is required' "$err_file"

# ── t-0b61: a Claude Code gate row with no --tokens warns on stderr; the row is still written, exit 0 ──
warn_err="$(mktemp)"; trap 'rm -rf "$project" "$warn_err"' EXIT
set +e
(cd "$project" && CLAUDECODE=1 "$SUBAGENT_LOG" --agent-id warn1 --agent-type reviewer 2>"$warn_err"); rc=$?
set -e
assert_eq 0 "$rc"
assert_count 1 "no --tokens: 'sprint gate-done' reads a gate's totals from its transcript" "$warn_err"
assert_eq 1 "$(wc -l < "$warn_err" | tr -d ' ')"
assert_count 1 '"agent_id":"warn1"' "$log"
(cd "$project" && CLAUDECODE=1 "$SUBAGENT_LOG" --agent-id warn6 --agent-type evaluator 2>"$warn_err")
assert_count 1 'no --tokens: ' "$warn_err"
(cd "$project" && CLAUDECODE=1 "$SUBAGENT_LOG" --agent-id warn2 --agent-type evaluator --tokens 5 2>"$warn_err")
assert_eq 0 "$(wc -c < "$warn_err" | tr -d ' ')"
for tk in "" "--tokens 5"; do
  # shellcheck disable=SC2086
  (cd "$project" && env -u CLAUDECODE "$SUBAGENT_LOG" --agent-id warn3 --agent-type evaluator $tk 2>"$warn_err")
  assert_eq 0 "$(wc -c < "$warn_err" | tr -d ' ')"
done
(cd "$project" && CLAUDECODE=1 "$SUBAGENT_LOG" --agent-id warn4 2>"$warn_err")
assert_eq 0 "$(wc -c < "$warn_err" | tr -d ' ')"

# ── -h/--help prints usage and exits 0 ──────────────────────────────────────
set +e
(cd "$project" && "$SUBAGENT_LOG" -h >"$help_file" 2>&1); rc=$?
set -e
assert_eq 0 "$rc"
assert_count 1 'Usage:' "$help_file"
assert_count 1 '[--model <id>]' "$help_file"   # t-3a14: the usage text names the flag

# ── t-e151: from a linked worktree the row lands in the main checkout, where `sprint complete` reads it ──
wt="$project-wt"
git -C "$project" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$project" worktree add -q -b e151 "$wt"
(cd "$wt" && "$SUBAGENT_LOG" --agent-id wt0001 --agent-type evaluator)
assert_count 1 '"agent_id":"wt0001"' "$log"
[[ ! -e "$wt/.claude/subagent-runs.jsonl" ]] || fail "worktree got its own subagent-runs.jsonl"
rm -rf "$wt"

# ── t-9e7a: break-it, dispatched beside the reviewer, gets a cost row like a gate (its runtime was never recorded) ──
(cd "$project" && "$SUBAGENT_LOG" --agent-id break-it-t-abcd --agent-type break-it --ticket t-abcd --tokens 51234 --minutes 7)
assert_count 1 '"agent_id":"break-it-t-abcd","agent_type":"break-it"' "$log"
row="$(grep -F '"agent_id":"break-it-t-abcd"' "$log")"
assert_contains "$row" '"tokens":51234'; assert_contains "$row" '"minutes":7'; assert_contains "$row" '"ticket":"t-abcd"'

printf 'subagent-log-cli: ok\n'
