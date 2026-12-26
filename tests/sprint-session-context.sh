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

rm -rf "$W"
echo "sprint-session-context: ok (a fresh session is asked for at the limit, once per stage, and only when the Cockpit allows it; start and pre-gate-check print the size and the cheaper path over 350000 from the last assistant usage record; nothing at or under it, without a usage record or transcript, or outside Claude Code; pre-gate's exit and stamped log unchanged; continue names the close checklist)"
