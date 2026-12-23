#!/usr/bin/env bash
# Logs a subagent run to .claude/subagent-runs.jsonl for the eval audit trail
# checked by `tools/sprint complete` (see _gate_eval_report).
#
# Primary usage — explicit CLI call, made by the orchestrating agent right after
# a reviewer/evaluator subagent completes (see skills/sprint/reference/complete.md):
#   tools/subagent-log.sh --agent-id <id> [--agent-type <a gate role: platform-lib.sh GATE_ROLES, or break-it (a cost row, no gate event)>]
#     [--tokens N --minutes M --tool-uses K] [--source transcript|typed] [--transcript <path>] [--ticket <id>] [--tier <tier>] [--outcome pass|fail|budget] [--model <id>]
# The cost fields (t-5ef3) come from the harness's hand-back for that run; each is written only when given,
# so a row without them keeps the old shape. `sprint gate-cost` summarizes the rows that carry them.
# A second call with the same --agent-id replaces that run's row (t-7c89): one row per agent id, and one gate.finished per run
# (t-88d6: a ticket's repeated spec checks and reviewers share an agent id; each run logs its own).
# --source (t-2f0b) says where the figures came from: `transcript` (read from the gate's own record by `sprint gate-done`) or `typed`
# (given by hand; `sprint gate-cost` counts these as "reported"). A row with none is an older one and counts as not typed.
# --transcript (t-87bd) is the gate's own transcript, found by `sprint gate-done`: an evaluator's gate.finished names the agent type from its
# .meta.json (a fallback shows as general-purpose); a call without it names none.
# --model (t-3a14) records the model the orchestrator resolved and dispatched, not one verified from the transcript;
# leave it out when the model is unknown.

set -euo pipefail

# Resolve symlinks so SCRIPT_DIR points to the real file location.
_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
source "$SCRIPT_DIR/ticket-root.sh"
source "$SCRIPT_DIR/platform-lib.sh"   # canon_event (t-8854)
"$SCRIPT_DIR/work-beat" touch || true   # t-187e

AGENT_ID=""
AGENT_TYPE=""
TOKENS=""
MINUTES=""
TOOL_USES=""
TICKET=""
TIER=""
OUTCOME=""
MODEL=""
SOURCE=""
TRANSCRIPT=""
MODEL_SET=0

usage() {
  cat >&2 <<'EOF'
Usage: subagent-log.sh --agent-id <id> [--agent-type <a gate role: platform-lib.sh GATE_ROLES, or break-it (a cost row, no gate event)>]
                       [--tokens N] [--minutes M] [--tool-uses K] [--source transcript|typed] [--transcript <path>] [--ticket <id>] [--tier <tier>] [--outcome pass|fail|budget]
                       [--model <id>]
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi
# A t-5ef3 flag with no value is an error, not "not given": the hand-back totals must land or fail.
_need() { [[ $1 -ge 2 ]] || { echo "subagent-log.sh: $2 needs a value" >&2; usage; exit 1; }; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent-id) AGENT_ID="${2:-}"; shift; shift 2>/dev/null || true ;;
    --agent-type) AGENT_TYPE="${2:-}"; shift; shift 2>/dev/null || true ;;
    --tokens) _need $# "$1"; TOKENS="$2"; shift 2 ;;
    --minutes) _need $# "$1"; MINUTES="$2"; shift 2 ;;
    --tool-uses) _need $# "$1"; TOOL_USES="$2"; shift 2 ;;
    --ticket) _need $# "$1"; TICKET="$2"; shift 2 ;;
    --tier) _need $# "$1"; TIER="$2"; shift 2 ;;
    --outcome) _need $# "$1"; OUTCOME="$2"; shift 2 ;;
    --model) _need $# "$1"; MODEL="$2"; MODEL_SET=1; shift 2 ;;
    --source) _need $# "$1"; SOURCE="$2"; shift 2 ;;
    --transcript) _need $# "$1"; TRANSCRIPT="$2"; shift 2 ;;
    *) echo "subagent-log.sh: unrecognized argument: $1" >&2; usage; exit 1 ;;
  esac
done
if [[ -z "$AGENT_ID" ]]; then
  echo "subagent-log.sh: --agent-id is required" >&2
  usage
  exit 1
fi
_bad() { echo "subagent-log.sh: $1" >&2; usage; exit 1; }
[[ -z "$TOKENS" || "$TOKENS" =~ ^[0-9]+$ ]] || _bad "--tokens must be a whole number, got '$TOKENS'"
[[ -z "$TOOL_USES" || "$TOOL_USES" =~ ^[0-9]+$ ]] || _bad "--tool-uses must be a whole number, got '$TOOL_USES'"
[[ -z "$MINUTES" || "$MINUTES" =~ ^(0|[1-9][0-9]*)(\.[0-9]+)?$ ]] || _bad "--minutes must be a number, got '$MINUTES'"
[[ -z "$OUTCOME" || "$OUTCOME" =~ ^(pass|fail|budget)$ ]] || _bad "--outcome must be pass, fail or budget, got '$OUTCOME'"
[[ -z "$TICKET" || "$TICKET" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || _bad "--ticket takes a ticket id, got '$TICKET'"
[[ -z "$TIER" || "$TIER" =~ ^[A-Za-z]+$ ]] || _bad "--tier takes one word, got '$TIER'"
[[ -z "$SOURCE" || "$SOURCE" =~ ^(transcript|typed)$ ]] || _bad "--source must be transcript or typed, got '$SOURCE'"
# Given means non-empty: the id goes into the JSON line, so it must not carry a quote, space or brace.
[[ $MODEL_SET -eq 0 || ( "$MODEL" =~ ^[A-Za-z0-9._:/-]+$ && ${#MODEL} -le 80 ) ]] || _bad "--model takes a model id ([A-Za-z0-9._:/-], at most 80 chars), got '$MODEL'"
# t-0b61: a gate row logged before Claude Code's <usage> notice arrives has no tokens. Warn, never refuse.
if [[ -z "$TOKENS" && -n "${CLAUDECODE:-}" ]] && gate_role_ok "$AGENT_TYPE"; then
  echo "subagent-log.sh: no --tokens: 'sprint gate-done' reads a gate's totals from its transcript; a direct call takes them from the background task's <usage> notice (never guess a number)" >&2
fi
# t-46df: under Copilot CLI the session cannot see a gate's tokens or minutes; take the missing ones from Copilot's session record (the
# relay's own task, `sprint gate-usage`). A flag given always wins; a record that cannot be read leaves them empty and says why.
if [[ ( -z "$TOKENS" || -z "$MINUTES" ) && "${COPILOT_CLI:-}" == 1 && -z "${CLAUDECODE:-}" && -n "$TICKET" ]] && gate_role_ok "$AGENT_TYPE"; then
  if _use="$("$SCRIPT_DIR/sprint" gate-usage "$TICKET" "$AGENT_TYPE" 2>&1)" && [[ "$_use" == *$'\t'* ]]; then
    _ut="${_use%%$'\t'*}" _um="${_use#*$'\t'}"
    [[ -n "$TOKENS" || ! "$_ut" =~ ^[0-9]+$ ]] || TOKENS="$_ut"
    [[ -n "$MINUTES" || ! "$_um" =~ ^[0-9]+$ ]] || MINUTES="$_um"
    echo "subagent-log.sh: tokens ${TOKENS:-unknown}, minutes ${MINUTES:-unknown} from Copilot's session record ($AGENT_TYPE)" >&2
  else
    echo "subagent-log.sh: no tokens or minutes from Copilot's session record: ${_use:-gate-usage gave nothing}" >&2
  fi
fi
REPO_ROOT="$(project_root)"
# Tier is recorded now, not read later: a ticket's dir goes away on export.
if [[ -z "$TIER" && -n "$TICKET" && -f "$REPO_ROOT/.tickets/$TICKET/plan.md" ]]; then
  TIER="$(sed 's/\*//g' "$REPO_ROOT/.tickets/$TICKET/plan.md" | sed -nE 's/^[[:space:]]*[Tt]ier[[:space:]]*:[[:space:]]*([A-Za-z]+).*/\1/p' | head -1)"
fi
TIER="$(printf '%s' "$TIER" | tr '[:upper:]' '[:lower:]')"   # one spelling per tier, so gate-cost groups them

[[ -z "$REPO_ROOT" ]] && exit 0
[[ -z "$AGENT_ID" ]] && exit 0

LOG="$REPO_ROOT/.claude/subagent-runs.jsonl"
wt_write_ok "$LOG" "${LOG}.tmp" || exit 1   # t-f7e6: a planted .claude or log link in a worktree
mkdir -p "$(dirname "$LOG")"

TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# t-2f0b: a correction (a second call for the run) keeps the first row's outcome and model unless the call gives them
if [[ -f "$LOG" ]] && _old="$(grep -F -e "\"agent_id\":\"$AGENT_ID\"" "$LOG" | tail -1)" && [[ -n "$_old" ]]; then
  [[ -n "$OUTCOME" ]] || OUTCOME="$(sed -nE 's/.*"outcome":"([a-z]+)".*/\1/p' <<<"$_old")"
  [[ -n "$MODEL" ]] || MODEL="$(sed -nE 's/.*"model":"([A-Za-z0-9._:\/-]+)".*/\1/p' <<<"$_old")"
fi
EXTRA=""
[[ -n "$TOKENS" ]] && EXTRA+=",\"tokens\":$((10#$TOKENS))"
[[ -n "$MINUTES" ]] && EXTRA+=",\"minutes\":$MINUTES"
[[ -n "$TOOL_USES" ]] && EXTRA+=",\"tool_uses\":$((10#$TOOL_USES))"
[[ -n "$TICKET" ]] && EXTRA+=",\"ticket\":\"$TICKET\""
[[ -n "$TIER" ]] && EXTRA+=",\"tier\":\"$TIER\""
[[ -n "$OUTCOME" ]] && EXTRA+=",\"outcome\":\"$OUTCOME\""
[[ -n "$MODEL" ]] && EXTRA+=",\"model\":\"$MODEL\""
[[ -n "$SOURCE" ]] && EXTRA+=",\"source\":\"$SOURCE\""
# t-7c89: one row per agent id. A second call for the same run (the totals arrive after the first log) replaces its row, so the later
# numbers win; the run's gate.finished is then already written (below) and is not written again. t-88d6: except gate-done's shared id for
# a ticket's spec checks and reviewers (<role>-<ticket>): a gate.started since the last finish makes this call a new run, with its own finish.
SEEN=0
if [[ -f "$LOG" ]] && grep -qF -e "\"agent_id\":\"$AGENT_ID\"" "$LOG"; then
  SEEN=1
  { grep -vF -e "\"agent_id\":\"$AGENT_ID\"" "$LOG" || true; } > "${LOG}.tmp" && mv "${LOG}.tmp" "$LOG"
fi
printf '{"ts":"%s","agent_id":"%s","agent_type":"%s"%s}\n' "$TS" "$AGENT_ID" "$AGENT_TYPE" "$EXTRA" >> "$LOG"

# Prune to the newest rows (~75KB cap)
if [[ "$(wc -l < "$LOG")" -gt "$AUDIT_LOG_CAP" ]]; then
  tail -n "$AUDIT_LOG_CAP" "$LOG" > "${LOG}.tmp" && mv "${LOG}.tmp" "$LOG"
fi

# t-8854: a close gate's run is also a gate.finished event, with the verdict its own report states (unknown if none yet).
# t-9b13: so is the spec check's at sprint start (spec-review.md, READY or GAPS). t-e371: not when Copilot's relay-report already logged
# this run (its gate.finished is the newest for the role).
# gate_open: the newest gate.started/gate.finished of this ticket and role is a start
gate_open() {
  local files=(); event_files || return 1
  T="\"ticket\":\"$TICKET\"" R="\"role\":\"$AGENT_TYPE\"" awk '
    index($0, ENVIRON["T"]) && index($0, ENVIRON["R"]) {
      if (index($0, "\"kind\":\"gate.started\"")) s = 1
      else if (index($0, "\"kind\":\"gate.finished\"")) s = 0
    } END { exit !s }' "${files[@]}"
}
if [[ -n "$TICKET" ]] && gate_role_ok "$AGENT_TYPE" && { [[ $SEEN -eq 0 ]] || { [[ "$AGENT_ID" == "$AGENT_TYPE-$TICKET" ]] && gate_open; }; } && ! gate_finished_relayed "$TICKET" "$AGENT_TYPE"; then
  # t-9cc4: the full model id the gate ran on, from its own transcript (never the dispatched --model); absent when it cannot be read
  MODEL_ID=""
  if [[ -n "$TRANSCRIPT" && -f "$TRANSCRIPT" ]] && B="$(board_has 'transcript-model')"; then MODEL_ID="$("$B" transcript-model "$TRANSCRIPT" 2>/dev/null)" || MODEL_ID=""; fi
  gate_finished_event subagent-log "$REPO_ROOT" "$TICKET" "$AGENT_TYPE" "$MODEL" "$TOKENS" "$MINUTES" "$TRANSCRIPT" "$SOURCE" "$MODEL_ID"
fi
