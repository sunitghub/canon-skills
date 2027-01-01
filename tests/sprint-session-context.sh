#!/usr/bin/env bash
# t-ec24: `sprint start` and `sprint pre-gate-check` (the close's first command) print the session's context size and the
# cheaper path (/clear, then sprint continue) when this Claude Code session's transcript already holds over 350000 tokens;
# `sprint continue` points at the close checklist. Prod paths: sprint start, sprint pre-gate-check, sprint continue (the
# Cockpit's resume prompt). A fixture Claude config holds this session's transcript.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # sprint.started goes through the board binary
unset CANON_TICKETS_DIR   # a stamp from a clone exports it (the real project's .tickets); these projects use their own

W="$(cd "$(mktemp -d)" && pwd -P)"
CFG="$W/cfg"; SID="11111111-2222-3333-4444-555555555555"
export CLAUDECODE=1 CLAUDE_CODE_SESSION_ID="$SID" CLAUDE_CONFIG_DIR="$CFG"
newp() { P="$(make_project)"; P="$(cd "$P" && pwd -P)"; }   # one active sprint per project, so a project per case
usage() { # <input> <cache read> <cache write>: one assistant record (Claude Code's shape, nested cache_creation included)
  printf '{"type":"assistant","message":{"usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation":{"ephemeral_1h_input_tokens":%s}}}}\n' "$1" "$3" "$2" "$3"
}
session() { # <records...>: this session's transcript; a big tool result's subagent usage on a user line must not count
  rm -rf "$CFG/projects"; mkdir -p "$CFG/projects/-p"
  { printf '{"type":"mode","sessionId":"%s"}\n' "$SID"; printf '%s\n' "$@"
    printf '{"type":"user","toolUseResult":{"usage":{"input_tokens":900000}}}\n'; } > "$CFG/projects/-p/$SID.jsonl"
}
start() { (cd "$P" && "$ROOT/tools/sprint" start "session context $1" 2>&1); }
LINE="[sprint] Session context:"

# 1. over the threshold: the last assistant record counts (an earlier, larger one does not); 449500 rounds to 450k
newp; session "$(usage 2 900000 1000)" "$(usage 2 400000 49498)"
out="$(start over)"
assert_contains "$out" "$LINE 450k tokens; every step re-reads it."
id="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
assert_contains "$out" "  Cheaper: run /clear, then sprint continue $id."
# 2. exactly 350000, and under: nothing
newp; session "$(usage 0 349000 1000)"; out="$(start at)"; [[ "$out" != *"$LINE"* ]] || fail "printed at 350000: $out"
newp; session "$(usage 2 60000 1500)"; out="$(start under)"; [[ "$out" != *"$LINE"* ]] || fail "printed under: $out"
# 350001 prints (the compare is strict, not off by a thousand)
newp; session "$(usage 1 349000 1000)"; out="$(start justover)"; assert_contains "$out" "$LINE 350k tokens"
# a record missing a field (no cache write) still counts, and sprint start does not die on the absent field under set -e
newp; session '{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":400000}}}'
out="$(start nofield)"; assert_contains "$out" "$LINE 400k tokens"; assert_contains "$out" "Sprint started:"
# 3. silent with no usage record, no transcript, or outside Claude Code
newp; session; out="$(start nousage)"; [[ "$out" != *"$LINE"* ]] || fail "printed with no assistant usage: $out"
session "$(usage 2 400000 50000)"
newp; out="$(CLAUDE_CODE_SESSION_ID=nope start notranscript)"; [[ "$out" != *"$LINE"* ]] || fail "printed with no transcript: $out"
newp; out="$(CLAUDECODE='' start notcc)"; [[ "$out" != *"$LINE"* ]] || fail "printed outside Claude Code: $out"

# 4. sprint continue points at the close checklist
newp; out="$(start cont)"; id="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
out="$(cd "$P" && "$ROOT/tools/sprint" continue "$id" 2>&1)"
assert_contains "$out" "skills/sprint/reference/complete-checklist.md"

# 5. pre-gate-check: the line and the close advice, the same exit code as outside Claude Code, and none of it in the stamped log
git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
pg() { local rc=0; (cd "$P" && PRE_GATE_BASE=HEAD "$ROOT/tools/sprint" pre-gate-check "$id" 2>&1) || rc=$?; echo "rc=$rc"; }
out="$(pg)"
assert_contains "$out" "$LINE 450k tokens; every step re-reads it."
assert_contains "$out" "  Cheaper: run /clear, then sprint continue $id, then sprint complete."
rc_in="$(tail -1 <<< "$out")"; out2="$(CLAUDECODE='' pg)"
[[ "$out2" != *"$LINE"* ]] || fail "pre-gate printed outside Claude Code: $out2"
[[ "$rc_in" == "$(tail -1 <<< "$out2")" ]] || fail "pre-gate exit changed by the line: $rc_in vs $(tail -1 <<< "$out2")"
log="$P/.tickets/$id/evidence/pre-gate.log"; [[ -f "$log" ]] || fail "no stamped pre-gate log: $out"
! grep -qF "Session context" "$log" || fail "the context line reached the stamped log: $log"

# 6. t-1a63: a fresh session is asked for when the Cockpit allows the stage and the session holds the limit. Protects sprint approve,
# sprint pre-gate-check and sprint continue. The board resolves the same model for every stage or none: the ask never depends on it.
FRESH="[sprint] Fresh session:"
asked() { grep -h '"kind":"session.fresh"' "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F "\"ticket\":\"$id\"" | grep -c '"outcome":"asked"' || true; }
fresh_start() { # <title>: a started sprint with a commit and an approvable plan
  newp; out="$(CLAUDECODE='' start "$1")"; id="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
  git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  printf '# Plan\n\n## Sign-off\nTier: normal\n\n- [ ] Plan approved\n\n## Approach\n1. do it\n\n## Decisions\n' > "$P/.tickets/$id/plan.md"
}
ck() { (export COCKPIT_TICKET="$id" COCKPIT_AGENT=claude COCKPIT_FRESH="${F-close,build}" COCKPIT_FRESH_MIN="${M-150000}"; "$@"); }   # a Cockpit session
appr() { local rc=0; (cd "$P" && "$ROOT/tools/sprint" approve "$id" 2>&1) || rc=$?; echo "rc=$rc"; }
norm() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z/TS/g; s/[0-9]+ ?m?s\b/N/g' | sort; }
no_ask() { [[ "$2" != *"$FRESH"* && "$(asked)" == 0 ]] || fail "fresh: asked ($1): $2"; }

session "$(usage 2 149000 998)"   # 150000, exactly the limit
fresh_start closeat; out="$(ck pg)"
assert_contains "$out" "$FRESH this one holds 150k tokens"; assert_contains "$out" "continues the close from the ticket files"
assert_contains "$out" ".tickets/$id/plan.md ## Decisions, finish or stop your background shells, then end your turn now."
[[ "$(asked)" == 1 ]] || fail "fresh: close ask not recorded once"
ev="$(event_line session.fresh "$id")"; assert_contains "$ev" '"stage":"close"'; assert_contains "$ev" '"tokens":"150000"'
assert_contains "$ev" "\"project\":\"$P\""   # the daemon answers only its own project's asks
! grep -qF "Fresh session" "$P/.tickets/$id/evidence/pre-gate.log" || fail "fresh: the ask reached the stamped log"
again="$(ck pg)"; [[ "$again" != *"$FRESH"* && "$(asked)" == 1 ]] || fail "fresh: a second pre-gate asked again"
rc_ask="$(tail -1 <<< "$out")"
# sprint close ends the turn on that ask: it never goes on to the checks in a session about to be cleared
fresh_start closecmd; git -C "$P" update-ref "refs/remotes/origin/$(git -C "$P" branch --show-current)" HEAD; echo x > "$P/x.txt"; git -C "$P" add x.txt; git -C "$P" -c user.email=t@t -c user.name=t commit -q -m x
(cd "$P" && "$ROOT/tools/sprint" confirm-close "$id" >/dev/null)
cout="$(cd "$P" && ck "$ROOT/tools/sprint" close "$id" 2>&1)" || fail "fresh: sprint close failed: $cout"
assert_contains "$cout" "end your turn now; then run sprint close $id"; [[ "$cout" != *"your checks"* ]] || fail "fresh: close went on: $cout"
fresh_start closeplain; out="$(F='' ck pg)"; no_ask "no stage allowed" "$out"
[[ "$rc_ask" == "$(tail -1 <<< "$out")" ]] || fail "fresh: the ask changed pre-gate's exit: $rc_ask"

session "$(usage 0 400000 0)"   # over the advice's 350000: the ask replaces the advice
fresh_start closebig; out="$(ck pg)"; assert_contains "$out" "$FRESH this one holds 400k"
[[ "$out" != *"$LINE"* ]] || fail "fresh: the /clear advice printed beside the ask: $out"
# the event cannot be written: today's lines, the advice included, and no ask
fresh_start closenoevent
real="$SPRINT_CHECK_BIN"; stub="$W/board"; printf '#!/bin/sh\n[ "$1 $2" = "event session.fresh" ] && exit 2\nexec "%s" "$@"\n' "$real" > "$stub"; chmod +x "$stub"
out="$(SPRINT_CHECK_BIN="$stub" ck pg)"; no_ask "event refused" "$out"; assert_contains "$out" "$LINE 400k tokens"

# an older ask is no proof that this one was written
fresh_start staleask; "$real" event session.fresh --source sprint --project "$P" "ticket=$id" stage=close outcome=asked tokens=1 >/dev/null
out="$(SPRINT_CHECK_BIN="$stub" ck pg)"; [[ "$out" != *"$FRESH"* && "$(asked)" == 1 ]] || fail "fresh: an older ask stood in for a refused one: $out"; assert_contains "$out" "$LINE 400k tokens"
# only the record's own usage counts: not a tool call's input, nor a number that is none (08 stopped the pre-gate, 20 digits wrapped)
own='"usage":{"input_tokens":5,"cache_read_input_tokens":1000,"cache_creation_input_tokens":10}'
session '{"type":"assistant","message":{"content":[{"type":"tool_use","input":{"input_tokens":900000}}],'"$own"'}}'
fresh_start toolinput; out="$(ck pg)"; no_ask "a tool call's input_tokens" "$out"; [[ "$out" != *"$LINE"* ]] || fail "a tool call's input was counted: $out"
for bad in 08 99999999999999999999; do
  session '{"type":"assistant","message":{"usage":{"input_tokens":'"$bad"'}}}'
  fresh_start "bad$bad"; out="$(ck pg)"; no_ask "input_tokens $bad" "$out"
  [[ "$out" == *"pre-gate |"* && "$out" != *"value too great"* && "$out" != *"$LINE"* ]] || fail "input_tokens $bad: $out"
done

session "$(usage 0 150000 0)"
fresh_start build; out="$(ck appr)"
assert_contains "$out" "$FRESH this one holds 150k tokens"; assert_contains "$out" "continues the build from the ticket files"
[[ "$out" != *"keep building"* && "$out" == *"rc=0" ]] || fail "fresh: approve said keep building, or failed: $out"
assert_contains "$(event_line session.fresh "$id")" '"stage":"build"'
out="$(ck appr)"; [[ "$out" != *"$FRESH"* && "$(asked)" == 1 ]] || fail "fresh: a repeated approve asked again: $out"

# nothing asked: each case, at approval and at the close, prints what the same session prints with neither variable set
quiet() { # <name>: in the current session/env (F, M)
  local a b
  fresh_start "$1a"; a="$(ck appr)"; no_ask "$1, approve" "$a"; b="$(ck pg)"; no_ask "$1, close" "$b"
  a="$(sed "s/$id/ID/g" <<< "$a")"; b="$(sed "s/$id/ID/g" <<< "$b")"
  local pa="$P"; fresh_start "$1a"   # the same title: the same lines
  local a2 b2; a2="$(unset COCKPIT_FRESH COCKPIT_FRESH_MIN; export COCKPIT_TICKET="$id" COCKPIT_AGENT=claude; appr)"; b2="$(unset COCKPIT_FRESH COCKPIT_FRESH_MIN; export COCKPIT_TICKET="$id" COCKPIT_AGENT=claude; pg)"
  assert_eq "$(sed "s/$id/ID/g; s#$P#ROOT#g" <<< "$a2" | norm)" "$(sed "s#$pa#ROOT#g" <<< "$a" | norm)"
  assert_eq "$(sed "s/$id/ID/g; s#$P#ROOT#g" <<< "$b2" | norm)" "$(sed "s#$pa#ROOT#g" <<< "$b" | norm)"
}
session "$(usage 0 149999 0)"; quiet under
session; quiet unreadable
session "$(usage 0 700000 0)"
F=''; quiet bothoff; unset F
M=''; quiet nolimit; M=15e4; quiet badlimit; unset M
fresh_start buildoff; out="$(F=close ck appr)"; no_ask "build off at 700k" "$out"
fresh_start closeoff; out="$(F=build ck pg)"; no_ask "close off at 700k" "$out"
fresh_start terminal; out="$(COCKPIT_FRESH=close,build COCKPIT_FRESH_MIN=150000 pg)"; no_ask "not this ticket's Cockpit session" "$out"
fresh_start cheap; sed -i.bak 's/^status:/quick: true\nstatus:/' "$P/.tickets/$id/ticket.md"; out="$(ck appr)"; no_ask "quick ticket" "$out"

# 7. sprint continue: the close step for a session with no history, only once the close is confirmed and begun
event() { "$SPRINT_CHECK_BIN" event "$1" --source sprint --project "$P" "ticket=$id" "${@:2}" >/dev/null; }
cont() { (cd "$P" && "$ROOT/tools/sprint" continue "$id" 2>&1); }
fresh_start resume; out="$(cont)"; [[ "$out" != *"close is under way"* ]] || fail "continue: a close before the yes"
event close.started; out="$(cont)"; [[ "$out" != *"close is under way"* ]] || fail "continue: begun but never confirmed"
fresh_start resume2; event close.confirmed; out="$(cont)"; [[ "$out" != *"close is under way"* ]] || fail "continue: confirmed but not begun"
event close.started; out="$(cont)"
assert_contains "$out" "the person confirmed it, so do not ask again."
assert_contains "$out" "Next close step: skills/sprint/reference/complete-checklist.md step 1, after its pre-gate"
event close.declined; out="$(cont)"   # t-cc4e: the person's no withdraws the yes
[[ "$out" != *"The close is under way"* && "$out" != *"Next close step:"* ]] || fail "continue: a no after the yes still reads as confirmed: $out"
event close.asked; [[ "$(cont)" != *"The close is under way"* ]] || fail "continue: asking again after a no reads as a yes"
event close.confirmed; assert_contains "$(cont)" "the person confirmed it, so do not ask again."
event close.asked; assert_contains "$(cont)" "the person confirmed it, so do not ask again."   # a question is no answer
mine="$id"; id=t-zzzz; event close.declined; id="$mine"; assert_contains "$(cont)" "the person confirmed it, so do not ask again."
mine="$id"; id=t-zzzz; event wrapup.gate_started gate=code-simplifier; id="$mine"   # another ticket's gate moves nothing
assert_contains "$(cont)" "Next close step: skills/sprint/reference/complete-checklist.md step 1, after its pre-gate"
event wrapup.gate_started gate=code-simplifier; out="$(cont)"
want="$(cd "$P" && "$ROOT/tools/sprint" next "$id")"
assert_contains "$out" "Next close step: $want"; [[ "$out" != *"checklist.md step 1, after"* ]] || fail "continue: sent a later close back to step 1"

# 8. t-b098: the two session rules. Protects every sprint step command in a Claude Code Cockpit session, and `sprint rules`.
prompt() { printf '{"type":"user","timestamp":"%s","message":{"content":"%s"}}\n' "$1" "${2:-go on}"; }
reply() { printf '{"type":"assistant","timestamp":"%s","isSidechain":%s,"message":{"id":"m","model":"%s","content":[]}}\n' "$1" "${3:-false}" "$2"; }
OLD=2000-01-01T00:00:00.000Z OLD2=2000-01-01T00:00:01.000Z NEW=2099-01-01T00:00:00.000Z NEW2=2099-01-01T00:00:01.000Z
turn() { session "$(prompt $OLD)" "$(reply $OLD2 claude-sonnet-5-5)" "$@"; }   # one turn before any event, plus what the case adds
ev_count() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F "\"ticket\":\"$id\"" | grep -cF "\"kind\":\"$1\"" || true; }
rules_start() { fresh_start "$1"; sed -i.bak 's/^Tier: normal$/Tier: normal | Plan model: sonnet | Build model: sonnet | Close model: sonnet/' "$P/.tickets/$id/plan.md"; }
spr() { local rc=0; (cd "$P" && ck "$ROOT/tools/sprint" "$@" 2>"$W/err" >"$W/out") || rc=$?; echo "$rc"; }   # exit code; stdout and stderr in $W
ask() { event session.fresh stage=close outcome=asked tokens=200000; }

rules_start refused; turn; ask
[[ "$(spr wrapup-start "$id" code-simplifier)" == 1 ]] || fail "rules: an ignored ask let wrapup-start run: $(cat "$W/err")"
[[ ! -s "$W/out" ]] || fail "rules: a refusal wrote to stdout: $(cat "$W/out")"
assert_contains "$(head -1 "$W/err")" "end your turn now"
[[ "$(ev_count session.stop_ignored)" == 1 && "$(ev_count wrapup.gate_started)" == 0 ]] || fail "rules: the refusal's events"
line="$(event_line session.stop_ignored "$id")"; assert_contains "$line" '"stage":"close"'; assert_contains "$line" '"command":"wrapup-start"'
for c in "close $id" "gate-prompt $id evaluator" "check-evidence $id" "check-review-notes $id" "evidence stamp $id x -- true" "complete $id" "manual-qa $id" "pre-gate-check $id" "complete $id --help" "close $id --answer -h" "pre-gate-check --help"; do
  # shellcheck disable=SC2086
  [[ "$(spr $c)" == 1 && "$(head -1 "$W/err")" == *"end your turn now"* ]] || fail "rules: $c was not refused: $(cat "$W/err")"
done
before="$(ev_count session.fresh)/$(ev_count wrapup.gate_started)/$(ev_count wrapup.gate_finished)/$(ev_count gate.started)/$(ev_count gate.rejected)/$(ev_count close.asked)"
for c in "continue $id" status current recent "next $id" "rules $id" "callers $id" "confirm-close $id" "suggest-tier $id" "approve $id --check" "repair-escapes $id" \
  "door $id" "gate-model $id evaluator" run-id "eval-brief $id" "validate $id" "close-hint $id" gate-cost "decisions related tools/sprint" help "close --help" "manual-qa -h" "evidence --help"; do
  # shellcheck disable=SC2086
  spr $c >/dev/null; ! grep -q "end your turn now" "$W/err" || fail "rules: $c was refused"
done
assert_eq "$before" "$(ev_count session.fresh)/$(ev_count wrapup.gate_started)/$(ev_count wrapup.gate_finished)/$(ev_count gate.started)/$(ev_count gate.rejected)/$(ev_count close.asked)"

# every command main() dispatches is in exactly one list
arms="$(sed -n '/^main() {/,/^}/p' "$ROOT/tools/sprint" | grep -oE '^    [a-z][a-z0-9|-]*\)' | tr -d ' )' | tr '|' '\n' | grep -v '^-' | sort -u)"
lists="$(sed -nE 's/^RULES_(REFUSED|ALLOWED)=" (.*) "$/\2/p' "$ROOT/tools/sprint" | tr ' ' '\n' | sort)"
[[ -n "$lists" && -z "$(uniq -d <<<"$lists")" ]] || fail "rules: a command is in both lists"
for c in $arms; do grep -qx -- "$c" <<<"$lists" || fail "rules: sprint $c is in neither RULES_REFUSED nor RULES_ALLOWED"; done
(( $(wc -w <<<"$arms") > 40 )) || fail "rules: only $(wc -w <<<"$arms") dispatch arms read"

# what lifts or never starts the refusal
runs() { local c; c="$(spr wrapup-start "$id" code-simplifier)"; [[ "$c" == 0 ]] || fail "rules: refused, $1: $(cat "$W/err")"; }
rules_start lifted1; turn "$(prompt $NEW)"; ask; runs "a prompt after the ask"
rules_start midturn; turn '{"type":"attachment","timestamp":"2099-01-01T00:00:00.000Z","attachment":{"type":"queued_command","commandMode":"prompt","origin":{"kind":"human"},"prompt":"go on"}}'; ask; runs "a message typed mid-turn"
rules_start notice; turn "$(prompt $NEW '<task-notification> done')"; ask
[[ "$(spr wrapup-start "$id" code-simplifier)" == 1 ]] || fail "rules: a task notice lifted the refusal"
rules_start lifted2; turn; ask; event session.fresh stage=close outcome=skipped reason=prompt; runs "an outcome"
rules_start lifted3; turn; ask; event close.asked; runs "a later close.asked"
rules_start lifted4; turn; ask; event sprint.started; runs "a newer sprint"
# t-836a (C8): `sprint rules` lists the session rules and every node rule, with and without a ticket. Protects `sprint rules`.
for out in "$(cd "$P" && "$ROOT/tools/sprint" rules)" "$(cd "$P" && "$ROOT/tools/sprint" rules "$id")"; do
  for r in stop-ignored stage-model plan.clean-text report.transcript report.graded-head report.model row.reason suites.optional spec.on suites.listed proofs.answered; do
    [[ "$out" == *"  $r "* ]] || fail "sprint rules does not list $r: $out"
  done
  assert_contains "$out" "step: spec-check, reviewer, eval"; assert_contains "$out" "checked: sprint wrapup-row, for any gate name"
done
[[ "$(cd "$P" && "$ROOT/tools/sprint" rules "$id")" == *"state: "* ]] || fail "sprint rules <id> lost the session rules' state lines"
rules_start lifted5; session; ask; runs "no assistant line in the transcript"
rules_start lifted6; rm -rf "$CFG/projects"; ask; runs "no transcript"
rules_start lifted7; turn; ask
(cd "$P" && COCKPIT_TICKET=t-zzzz COCKPIT_AGENT=claude "$ROOT/tools/sprint" wrapup-start "$id" code-simplifier >/dev/null 2>&1) || fail "rules: another ticket's session was refused"
rules_start lifted8; turn; ask
(cd "$P" && COCKPIT_TICKET="$id" COCKPIT_AGENT=copilot "$ROOT/tools/sprint" wrapup-start "$id" code-simplifier >/dev/null 2>&1) || fail "rules: a Copilot session was refused"
# an older canon-go without the command, and no extra process with COCKPIT_TICKET unset
rules_start older; turn; ask
rec="$W/calls"; printf '#!/bin/sh\necho "$1" >>%s\n[ "$1" = --help ] && { "%s" --help | grep -v session-rules; exit 0; }\nexec "%s" "$@"\n' "$rec" "$real" "$real" >"$stub"
SPRINT_CHECK_BIN="$stub" runs "a canon-go without session-rules"
grep -qx session-rules "$rec" && fail "rules: session-rules was run on a board that does not list it"
printf '#!/bin/sh\necho "$1" >>%s\nexec "%s" "$@"\n' "$rec" "$real" >"$stub"; : >"$rec"
(cd "$P" && unset COCKPIT_TICKET && SPRINT_CHECK_BIN="$stub" "$ROOT/tools/sprint" wrapup-start "$id" code-simplifier >/dev/null 2>&1) || fail "rules: a terminal run was refused"
grep -qx session-rules "$rec" && fail "rules: session-rules ran with COCKPIT_TICKET unset"

# stage-model. The pick is sonnet; a warning needs the transcript to say otherwise.
rules_start warn; turn; event plan.approved
session "$(prompt $OLD)" "$(reply $OLD2 claude-opus-5-5)"
[[ "$(spr status)" == 0 ]] || fail "rules: the warning changed status's exit"; cp "$W/out" "$W/warned"
assert_contains "$(cat "$W/err")" "end your turn now"; assert_contains "$(cat "$W/err")" "/model sonnet"
assert_contains "$(event_line session.model_mismatch "$id")" '"reason":"same_turn"'
spr status >/dev/null; ! grep -q "model" "$W/err" || fail "rules: the same-turn warning repeated"
assert_eq "$(cat "$W/warned")" "$(cat "$W/out")"
session "$(prompt $OLD)" "$(reply $OLD2 claude-opus-5-5)" "$(prompt $NEW)" "$(reply $NEW2 claude-opus-5-5)"
spr status >/dev/null; assert_contains "$(cat "$W/err")" "Build is running on claude-opus-5-5, not sonnet"; assert_contains "$(cat "$W/err")" "/model sonnet"
assert_contains "$(event_line session.model_mismatch "$id")" '"reason":"after_prompt"'
spr status >/dev/null; ! grep -q "model" "$W/err" || fail "rules: the after-prompt warning repeated"
[[ "$(ev_count session.model_mismatch)" == 2 ]] || fail "rules: warnings recorded: $(ev_count session.model_mismatch)"
quiet_model() { # <why> <records...>: no warning and no event
  local why="$1"; shift; rules_start "q$RANDOM"; event plan.approved; session "$@"; spr status >/dev/null
  ! grep -q "model" "$W/err" && [[ "$(ev_count session.model_mismatch)" == 0 ]] || fail "rules: a warning, $why: $(cat "$W/err")"
}
quiet_model "the alias's own id" "$(prompt $NEW)" "$(reply $NEW2 claude-sonnet-5-5)"
quiet_model "a newer version of the family" "$(prompt $NEW)" "$(reply $NEW2 claude-sonnet-5-6)"
quiet_model "no reply after the prompt" "$(prompt $OLD)" "$(reply $OLD2 claude-opus-5-5)" "$(prompt $NEW)"
quiet_model "only a sidechain differs" "$(prompt $NEW)" "$(reply $NEW2 claude-sonnet-5-5)" "$(reply $NEW2 claude-opus-5-5 true)"
quiet_model "no model this can name" "$(prompt $NEW)" "$(reply $NEW2 gpt-6-sol)"
rules_start quickq; sed -i.bak 's/^status:/quick: true\nstatus:/' "$P/.tickets/$id/ticket.md"; event plan.approved; session "$(prompt $OLD)" "$(reply $OLD2 claude-opus-5-5)"
spr status >/dev/null; ! grep -q "model" "$W/err" || fail "rules: a quick ticket got a same-turn warning"
# C1: a refused command runs no stage-model check
rules_start both; event plan.approved; session "$(prompt $OLD)" "$(reply $OLD2 claude-opus-5-5)"; ask
[[ "$(spr wrapup-start "$id" code-simplifier)" == 1 && "$(ev_count session.model_mismatch)" == 0 ]] || fail "rules: a refused command also judged the model"

# sprint rules and sprint recent
rules_start listed; turn "$(reply $OLD2 claude-opus-5-5)"; event plan.approved
out="$(cd "$P" && "$ROOT/tools/sprint" rules)"; assert_contains "$out" "stop-ignored"; assert_contains "$out" "stage-model"
all_events() { cat "$CANON_HOME"/events/*.jsonl | wc -l; }; n="$(all_events)"
spr rules "$id" >/dev/null; out="$(cat "$W/out")"; assert_contains "$out" "state: firing · last fired: never"; assert_contains "$out" "state: ok"
assert_eq "$n" "$(all_events)"
out="$(cd "$P" && "$ROOT/tools/sprint" rules "$id")"; assert_contains "$out" "state: not checked: not this ticket's Cockpit session"
rm -rf "$CFG/projects"; spr rules "$id" >/dev/null; assert_contains "$(cat "$W/out")" "not checked: no readable transcript"
ask; event session.stop_ignored stage=close command=wrapup-start; event session.model_mismatch stage=build model=sonnet live=claude-opus-5-5 reason=after_prompt
turn; spr rules "$id" >/dev/null; assert_contains "$(cat "$W/out")" "state: firing · last fired: 20"
spr recent >/dev/null; assert_contains "$(cat "$W/out")" 'ignored "end your turn": wrapup-start refused'; assert_contains "$(cat "$W/out")" "build on claude-opus-5-5, not sonnet"

# an open ask: another ticket's id as an argument is not this sprint's step, and nothing after `--` changes that
rules_start args; turn; ask
[[ "$(spr wrapup-start t-zzzz code-simplifier)" != 1 || "$(cat "$W/err")" != *"end your turn now"* ]] || fail "rules: another ticket's step was refused"
[[ "$(spr evidence stamp "$id" x -- echo t-zzzz)" == 1 && "$(cat "$W/err")" == *"end your turn now"* ]] || fail "rules: an id after -- skipped the check"
for c in "rules bad" "rules $id extra" "rules t-zzzz"; do
  # shellcheck disable=SC2086
  [[ "$(spr $c)" == 2 ]] || fail "sprint $c: expected exit 2: $(cat "$W/err")"
done
# the light check's confirm-close writes skipped rows: the ask stands and the next step is still refused (the real command)
rules_start light
git -C "$P" config user.email t@t; git -C "$P" config user.name t
printf '.tickets/\n.claude/\n' >>"$P/.git/info/exclude"
mkdir -p "$P/canon-config"; printf 'extends: canon-default\nlight-check: on\n' >"$P/canon-config/pipeline.yaml"
git -C "$P" add -A; git -C "$P" commit -qm cfg; git -C "$P" update-ref "refs/remotes/origin/$(git -C "$P" branch --show-current)" HEAD
echo x >"$P/x.txt"; git -C "$P" add x.txt; git -C "$P" commit -qm x
turn; ask
[[ "$(spr confirm-close "$id")" == 0 ]] || fail "rules: confirm-close failed: $(cat "$W/err")"
assert_contains "$(cat "$W/out")" "Light check:"; [[ "$(ev_count wrapup.gate_finished)" -gt 0 ]] || fail "rules: the light check wrote no rows"
[[ "$(spr wrapup-start "$id" code-simplifier)" == 1 && "$(cat "$W/err")" == *"end your turn now"* ]] || fail "rules: the light check's skipped rows lifted the refusal: $(cat "$W/err")"
rm -rf "$W"
# `sprint close` starts the card's rows in a child: a rule's one-time warning there still reaches the agent
out="$(bash -c 'set -euo pipefail; . "$1"; CLOSE_ID=t-ab12; _close_prompt_path() { :; }; _close_sprint() { echo "[sprint] warned" >&2; echo noise >&2; return 1; }; _close_stop_checks code-simplifier' _ "$ROOT/tools/close-lib.sh" 2>&1)"
assert_contains "$out" "[sprint] warned"; [[ "$out" != *noise* ]] || fail "rules: sprint close printed wrapup-start's other output"

echo "sprint-session-context: ok (a fresh session is asked for at the limit, once per stage, and only when the Cockpit allows it; start and pre-gate-check print the size and the cheaper path over 350000 from the last assistant usage record; nothing at or under it, without a usage record or transcript, or outside Claude Code; pre-gate's exit and stamped log unchanged; continue names the close checklist; an ignored ask is refused until a typed prompt or a stage event, a wrong model is warned of once per case, and sprint rules lists both)"
