#!/usr/bin/env bash
# sprint-pipeline (t-7e76) — `sprint approve` and `sprint complete` read the project's pipeline (canon-config/pipeline.yaml, resolved by
# tools/pipeline.sh). End to end in throwaway projects:
#   - approve pins the resolved pipeline (`Pipeline: sha256:<12> off=<ids|-> wrapup=<ids>`) and refuses, writing nothing, when the resolver refuses;
#   - a project with no override closes exactly as before: no pipeline output, no refusal, no wrapup.gate_finished event;
#   - a removed node needs its Wrapup Gates row and a summary.md line (each refusal says what to add), and leaves one event per node;
#   - a pipeline that differs from the pin refuses naming what changed; no pin (an older ticket) is a notice; a malformed pin or file refuses;
#   - a refused close leaves plan.md, acceptance.md, summary.md and the ticket byte-identical, and a hostile pin or file is never executed.
# Protects `sprint approve` and `sprint complete`, the two commands every sprint runs.
set -euo pipefail
export CANON_USER_TIER=balanced   # t-90c6: a project with no file, or a file of extends: alone, runs the person's Model tier: pinned to the tier these cases were written for

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # sprint complete's events go through the board binary
DIRS=()
cleanup() { local d; for d in ${DIRS[@]+"${DIRS[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT

SPRINT_REAL_ALL="$SPRINT"
ID=""
new_project() { local d; d="$(make_project)"; DIRS+=("$d"); cd "$d"; }
new_sprint() {   # start a sprint here with a plan that waits for `sprint approve`
  local out; out="$("$SPRINT" start "pipeline coverage")"
  ID="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"
  spec_verdict ".tickets/$ID"
}
override() { mkdir -p canon-config; printf '%b' "$1" > canon-config/pipeline.yaml; }
close_docs() {   # close_docs <extra Wrapup Gates rows, printf %b> <extra summary lines, printf %b>: everything a close needs but a gate report
  printf '# Acceptance\n## Criteria\n- [x] Some criterion. **Waived (partial):** user-approved waiver, 2026-07-11: no real run.\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | verdict: fail |\n%b' "$1" > ".tickets/$ID/acceptance.md"
  printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n%b' "$2" > ".tickets/$ID/summary.md"
  mkdir -p .claude
  printf '{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-pipe","agent_type":"general-purpose","transcript_path":"/tmp/pipe.jsonl"}\n' > .claude/subagent-runs.jsonl
  printf '# Eval Report\nevaluator-run-id: 1000000000-pipe1\nModel: test-model\n## Verdict\nfail: one criterion partial\n' > ".tickets/$ID/eval-report.md"
  sed -i.bak 's/^eval_override: false$/eval_override: true/' ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
}
fingerprint() { shasum -a 256 ".tickets/$ID/plan.md" ".tickets/$ID/acceptance.md" ".tickets/$ID/summary.md" ".tickets/$ID/ticket.md"; }
events_of() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"wrapup.gate_finished"' | grep -F "\"ticket\":\"$ID\"" || true; }
pin_of() { sed -n 's/^Pipeline: sha256:\(.*\)$/\1/p' ".tickets/$ID/plan.md"; }
DEFAULT_WRAPUP="code-simplifier,code-reviewer,doc-audit"
ROW_MT='| mutation-test | skipped | removed in this project'"'"'s pipeline |\n'
ROW_BI='| break-it | skipped | removed in this project'"'"'s pipeline |\n'

# ── no override: the pin is written, and the close is unchanged ──
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
assert_eq "$(printf '%s' "$(pin_of)" | cut -c14- | sed 's/ nodes=.*//')" "off=- wrapup=$DEFAULT_WRAPUP"
[[ "$(pin_of)" =~ ^[0-9a-f]{12}\ off=-\ wrapup=$DEFAULT_WRAPUP\ nodes=[a-z0-9,-]+\ tier=[a-z0-9-]+$ ]] || fail "sprint approve wrote a malformed Pipeline pin: $(pin_of)"
[[ "$(grep -c '^Pipeline: sha256:' ".tickets/$ID/plan.md")" == 1 ]] || fail "sprint approve wrote more than one Pipeline pin"
"$SPRINT" approve "$ID" >/dev/null   # approving again replaces the pin, never stacks one
[[ "$(grep -c '^Pipeline: sha256:' ".tickets/$ID/plan.md")" == 1 ]] || fail "a second sprint approve stacked a second Pipeline pin"
close_docs '' ''
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"
[[ "$out" != *"cost: "* ]] || fail "a close with no transcripts printed a cost line (t-7e26): $out"
[[ "$out" != *[Pp]ipeline* ]] || fail "a close with no override printed pipeline output: $out"
[[ -z "$(events_of)" ]] || fail "a close with no override wrote wrapup.gate_finished: $(events_of)"

# ── removed nodes: row, summary line, event; each refusal says what to add; a refusal writes nothing ──
new_project; override 'extends: canon-default\noff: [mutation-test, break-it]\n'; new_sprint
"$SPRINT" approve "$ID" >/dev/null
assert_eq "off=break-it,mutation-test wrapup=$DEFAULT_WRAPUP" "$(pin_of | cut -d' ' -f2- | sed 's/ nodes=.*//')"
close_docs '' ''
before="$(fingerprint)"
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "this project's pipeline removes break-it,mutation-test"
assert_contains "$out" "| break-it | skipped | removed in this project's pipeline |"
assert_contains "$out" "| mutation-test | skipped | removed in this project's pipeline |"
assert_contains "$out" "summary.md needs a line naming break-it: Pipeline: removed break-it,mutation-test (canon-config/pipeline.yaml)"
assert_eq "$before" "$(fingerprint)"
close_docs "$ROW_MT" ''
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "acceptance.md ## Wrapup Gates needs the row: | break-it |"
[[ "$out" != *"needs the row: | mutation-test"* ]] || fail "a present row was still demanded: $out"
close_docs "$ROW_MT$ROW_BI" ''
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "summary.md needs a line naming break-it"
assert_contains "$out" "summary.md needs a line naming mutation-test"
close_docs '| break-it | ran | removed in this project'"'"'s pipeline |\n| mutation-test | skipped | not needed |\n' 'Pipeline: removed break-it, mutation-test\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"   # the row for a removed node must be `skipped` with the phrase: `ran` or another reason does not count
assert_contains "$out" "needs the row: | break-it |"; assert_contains "$out" "needs the row: | mutation-test |"
[[ -z "$(events_of)" ]] || fail "a refused close wrote wrapup.gate_finished"
close_docs "$ROW_MT$ROW_BI" 'Pipeline: removed break-it, mutation-test (canon-config/pipeline.yaml)\n'
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"
ev="$(events_of)"
[[ "$(printf '%s\n' "$ev" | wc -l | tr -d ' ')" == 2 ]] || fail "expected two wrapup.gate_finished events, got: $ev"
assert_contains "$ev" '"gate":"break-it"'; assert_contains "$ev" '"gate":"mutation-test"'; assert_contains "$ev" '"result":"removed"'
[[ "$ev" != *'"gate":"doc-audit"'* ]] || fail "an event was written for a node that was not removed: $ev"

# ── t-1a01: a project that switches the reviewer off: on a normal plan it is the default (no row, summary line or event, and no
#    reviewer demand); on a high-risk plan the floor still runs it, so a close with no review-notes.md refuses, naming the dispatch ──
for tier in normal high-risk economy-normal economy-high-risk; do   # t-84b1: the economy tier keeps the same floor
  ext=canon-default; light=''
  if [[ "$tier" == economy-* ]]; then ext=economy; light='light-check: off\n'; tier="${tier#economy-}"; fi   # economy's light check is not the floor: off here, so the close reaches the reviewer demand
  new_project; override "extends: $ext\n${light}off: [reviewer]\n"; new_sprint
  sed -i.bak "s/^Tier: normal | Risk: low$/Tier: $tier | Risk: low/" ".tickets/$ID/plan.md"; rm -f ".tickets/$ID/plan.md.bak"
  "$SPRINT" approve "$ID" >/dev/null
  if [[ "$ext" == economy ]]; then close_docs '| code-simplifier | skipped | removed in this project'"'"'s pipeline |\n' 'Pipeline: removed code-simplifier (canon-config/pipeline.yaml)\n'   # the tier turns it off, and the close shows that like any removed node
  else close_docs '' ''; fi
  rc=0; out="$(confirm_active; "$SPRINT" complete 2>&1)" || rc=$?
  [[ "$out" != *"needs the row: | reviewer |"* ]] || fail "$tier plan: a switched-off reviewer demanded a removal row: $out"
  [[ "$out" != *"naming reviewer"* ]] || fail "$tier plan: a switched-off reviewer demanded a summary line: $out"
  [[ "$(events_of)" != *'"gate":"reviewer"'* ]] || fail "$tier plan: a switched-off reviewer wrote a removed event"
  if [[ "$tier" == high-risk ]]; then
    (( rc != 0 )) || fail "high-risk plan with off: [reviewer] and no review-notes.md closed: $out"
    assert_contains "$out" "the reviewer must run and left no review-notes.md"
    assert_contains "$out" "missed: reviewer"
  else
    [[ "$out" != *"reviewer must run"* ]] || fail "normal plan with the reviewer switched off demanded the reviewer: $out"
  fi
done

# ── drift after approval: refused naming what changed; fixed by restoring the file ──
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
override 'extends: canon-default\noff: [mutation-test]\n'
close_docs "$ROW_MT" 'Pipeline: removed mutation-test\n'
before="$(fingerprint)"
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "the pipeline changed after approval (mutation-test)"
assert_contains "$out" "sprint approve $ID"
assert_eq "$before" "$(fingerprint)"
override 'extends: canon-default\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n'
close_docs '' ''
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "the pipeline changed after approval (wrapup order)"
rm -r canon-config
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"

# ── approve again after a change: the new pipeline is the pin ──
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
override 'extends: canon-default\noff: [skill-eval]\n'
"$SPRINT" approve "$ID" >/dev/null
assert_eq "off=skill-eval wrapup=$DEFAULT_WRAPUP" "$(pin_of | cut -d' ' -f2- | sed 's/ nodes=.*//')"
close_docs '| skill-eval | skipped | removed in this project'"'"'s pipeline |\n' 'Pipeline: removed skill-eval\n'
assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed: $ID"

# ── a locked node or a malformed file: approve refuses and writes nothing; a later edit refuses the close ──
new_project; override 'extends: canon-default\noff: [eval]\n'; new_sprint
before="$(shasum -a 256 ".tickets/$ID/plan.md")"
out="$(run_fail "$SPRINT" approve "$ID")"
assert_contains "$out" "node 'eval' is locked"
assert_eq "$before" "$(shasum -a 256 ".tickets/$ID/plan.md")"
override 'extends: canon-default\nthis is not a pipeline\n'
out="$(run_fail "$SPRINT" approve "$ID")"
assert_contains "$out" "unsupported line"
assert_eq "$before" "$(shasum -a 256 ".tickets/$ID/plan.md")"
rm -r canon-config; "$SPRINT" approve "$ID" >/dev/null
close_docs '' ''
override 'extends: canon-default\noff: [security-review]\n'
before="$(fingerprint)"
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "cannot close"; assert_contains "$out" "node 'security-review' is locked"
assert_eq "$before" "$(fingerprint)"
override 'extends: canon-default\n$(touch EXECUTED)\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "unsupported line"
[[ ! -e EXECUTED ]] || fail "a project file ran a command during sprint complete"

# ── a ticket approved before the pin (no Pipeline: line): a notice, no drift check, still closes ──
new_project; new_sprint
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"   # t-2bfe: approval is the pin
close_docs '' ''
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "plan.md has no 'Pipeline:' pin"
assert_contains "$out" "Sprint completed: $ID"
# ...and a removed node on such a ticket still needs its row, summary line and event
new_project; override 'extends: canon-default\noff: [mutation-test]\n'; new_sprint
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"   # t-2bfe: approval is the pin
close_docs '' ''
out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "| mutation-test | skipped | removed in this project's pipeline |"
close_docs "$ROW_MT" 'Pipeline: removed mutation-test\n'
assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed: $ID"
[[ "$(events_of | wc -l | tr -d ' ')" == 1 ]] || fail "expected one wrapup.gate_finished for the old ticket's removed node"

# ── malformed-input run (before the gates): hostile and wrong-shaped pins end in a one-line refusal or a pass, never a shell error or a write ──
pins=('' 'x' 'zzzzzzzzzzzz off=- wrapup=a' '000000000000 off=$(touch EXECUTED) wrapup=a' '000000000000 off=- wrapup=a b' 'aaaaaaaaaaaa off=a,b,c wrapup=code-simplifier,code-reviewer,doc-audit'
  "$(printf 'a%.0s' $(seq 1 5000))" $'000000000000 off=-\r wrapup=x' '`touch EXECUTED`' '000000000000 off=- wrapup=-; touch EXECUTED'
  '000000000000 off=- wrapup=a nodes=$(touch EXECUTED)' '000000000000 off=- wrapup=a nodes=A,B' '000000000000 off=- wrapup=a nodes=a b'
  "000000000000 off=- wrapup=a nodes=$(printf 'a,%.0s' $(seq 1 2500))a")
for pin in "${pins[@]}"; do
  new_project; new_sprint
  printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\nPipeline: sha256:%s\n## Approach\ntest\n' "$pin" > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"   # t-2bfe: approval is the pin
  close_docs '' ''
  before="$(fingerprint)"; rc=0
  out="$(confirm_active; "$SPRINT" complete 2>&1)" || rc=$?
  if (( rc != 0 )); then
    assert_eq "$before" "$(fingerprint)"
    [[ "$out" == *"cannot close"* && "$out" != *"syntax error"* && "$out" != *"unbound variable"* ]] || fail "a bad pin ended in a shell error: $out"
    if [[ "$pin" =~ ^[0-9a-f]{12}\ off=[a-z0-9,-]+\ wrapup=[a-z0-9,-]+(\ nodes=[a-z0-9,-]+)?$ && ${#pin} -le 4096 ]]; then
      [[ "$out" == *"changed after approval"* ]] || fail "a well-shaped pin that differs did not say the pipeline changed: $out"
    else
      [[ "$out" == *"'Pipeline:' pin is malformed"* ]] || fail "a malformed pin did not say so: $pin -> $out"
    fi
  fi
  [[ ! -e EXECUTED ]] || fail "a pin line ran a command: $pin"
done

# ── a broken default (the resolver refuses): the close refuses with the resolver's own line and nothing else changes ──
new_project; new_sprint
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"   # t-2bfe: approval is the pin
close_docs '' ''
override 'off: [break-it]\n'   # no `extends: canon-default`
before="$(fingerprint)"
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "missing 'extends: <tier>'"
assert_eq "$before" "$(fingerprint)"

# ── survivors of the mutation sweep and the reviewer's CRLF finding ──
# CRLF: a Windows checkout ends every line with \r; the summary line, the table rows and the pin must still match
new_project; override 'extends: canon-default\noff: [mutation-test]\n'; new_sprint
"$SPRINT" approve "$ID" >/dev/null
sed -i.bak 's/$/\r/' ".tickets/$ID/plan.md"; rm -f ".tickets/$ID/plan.md.bak"
close_docs "$ROW_MT" 'Pipeline: removed mutation-test\n'   # the node is the last word on the line, where a trailing \r sticks to it
sed -i.bak 's/$/\r/' ".tickets/$ID/acceptance.md" ".tickets/$ID/summary.md"; rm -f ".tickets/$ID/acceptance.md.bak" ".tickets/$ID/summary.md.bak"
out="$(confirm_active; "$SPRINT" complete 2>&1)" || fail "a CRLF summary, table and pin refused a correct close: $out"
assert_contains "$out" "Sprint completed: $ID"
ev="$(events_of)"; assert_contains "$ev" "\"project\":\"$(pwd -P)\""
# every problem is on its own line, and a resolver refusal prints its fix line and stops there (nothing later in the gate runs)
new_project; override 'extends: canon-default\noff: [mutation-test, break-it]\n'; new_sprint
"$SPRINT" approve "$ID" >/dev/null
close_docs '' ''
out="$(confirm_active; run_fail "$SPRINT" complete)"
[[ "$(printf '%s\n' "$out" | grep -c 'needs')" == 4 ]] || fail "the four missing rows and lines are not four separate lines: $out"
# a summary line that names only one of two removed nodes, or one whose name merely starts with a removed node's, does not count
close_docs "$ROW_MT$ROW_BI" 'Pipeline: removed mutation-test\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "summary.md needs a line naming break-it"; [[ "$out" != *"naming mutation-test"* ]] || fail "a node the summary names was demanded again: $out"
close_docs "$ROW_MT$ROW_BI" 'Pipeline: removed mutation-testx, break-itx\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "summary.md needs a line naming break-it"; assert_contains "$out" "summary.md needs a line naming mutation-test"
# drift names exactly the nodes that were added or removed since the pin, once each
new_project; override 'extends: canon-default\noff: [mutation-test, break-it]\n'; new_sprint
"$SPRINT" approve "$ID" >/dev/null
override 'extends: canon-default\noff: [break-it, skill-eval]\n'
close_docs '| break-it | skipped | removed in this project'"'"'s pipeline |\n| skill-eval | skipped | removed in this project'"'"'s pipeline |\n' 'Pipeline: removed break-it, skill-eval\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "the pipeline changed after approval (mutation-test, skill-eval)."
# a resolver refusal prints its fix line and nothing from the later checks
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
close_docs '' ''
override 'extends: canon-default\noff: [eval]\n'
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "Fix canon-config/pipeline.yaml (or restore it); a locked node cannot be switched off."
[[ "$out" != *"changed after approval"* && "$out" != *"malformed"* && "$out" != *"needs the row"* ]] || fail "the gate went on after the resolver refused: $out"
# a malformed pin is refused outright (never only noticed), including one with junk in front of a well-shaped pin
for pin in 'x' 'junk 000000000000 off=- wrapup=code-simplifier,code-reviewer,doc-audit' '000000000000 off=- wrapup=a;'; do
  new_project; new_sprint
  printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\nPipeline: sha256:%s\n## Approach\ntest\n' "$pin" > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"   # t-2bfe: approval is the pin
  close_docs '' ''
  out="$(confirm_active; run_fail "$SPRINT" complete)"
  assert_contains "$out" "'Pipeline:' pin is malformed"
done
# canon's own default changed after approval (a canon update): the same refusal, naming the change; a copy of the install holds its own default
T3="$(mktemp -d)"; DIRS+=("$T3"); mkdir -p "$T3/tools" "$T3/skills/sprint"; cp "$ROOT"/tools/* "$T3/tools/" 2>/dev/null || true; cp "$ROOT/skills/sprint/pipeline.yaml" "$T3/skills/sprint/"; mkdir -p "$T3/tools/sprint-check-app"; cp "$ROOT/tools/sprint-check-app/model-tiers.json" "$T3/tools/sprint-check-app/"   # t-525d: the tier ids are the seed's
SPRINT="$T3/tools/sprint"
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
sed -i.bak 's/order: 90$/order: 91/' "$T3/skills/sprint/pipeline.yaml"; rm -f "$T3/skills/sprint/pipeline.yaml.bak"
close_docs '' ''
out="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$out" "the pipeline changed after approval (canon update changed a node's settings; run sprint approve $ID)"
SPRINT="$SPRINT_REAL_ALL"
# approve touches only the Sign-off: a Pipeline: line elsewhere in plan.md stays, and the pins sit right under the box
new_project; new_sprint
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\nPipeline: sha256:keep-me\ntest\n' > ".tickets/$ID/plan.md"
"$SPRINT" approve "$ID" >/dev/null
assert_grep '^Pipeline: sha256:keep-me$' ".tickets/$ID/plan.md"
assert_eq "- [x] Plan approved" "$(sed -n 4p ".tickets/$ID/plan.md")"
[[ "$(sed -n 5p ".tickets/$ID/plan.md")" == "Approved: sha256:"* && "$(sed -n 6p ".tickets/$ID/plan.md")" == "Pipeline: sha256:"* ]] || fail "the Approved and Pipeline pins are not right under the box: $(sed -n 3,7p ".tickets/$ID/plan.md")"

# the summary line the refusal suggests (ids joined by commas, no spaces) is accepted as printed
new_project; override 'extends: canon-default\noff: [mutation-test, break-it]\n'; new_sprint
"$SPRINT" approve "$ID" >/dev/null
close_docs "$ROW_MT$ROW_BI" 'Pipeline: removed break-it,mutation-test (canon-config/pipeline.yaml)\n'
assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed: $ID"
# approve ticks only the first approval box under Sign-off: a second box there, and a box in another section, stay as written
new_project; new_sprint
printf '# Plan\n## Notes\n- [ ] Plan approved (before)\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n- [ ] Plan approved (second box)\n## Approach\n- [ ] Plan approved (elsewhere)\ntest\n' > ".tickets/$ID/plan.md"
"$SPRINT" approve "$ID" >/dev/null
assert_grep '^- \[ \] Plan approved \(second box\)$' ".tickets/$ID/plan.md"
assert_grep '^- \[ \] Plan approved \(elsewhere\)$' ".tickets/$ID/plan.md"
assert_grep '^- \[ \] Plan approved \(before\)$' ".tickets/$ID/plan.md"
assert_eq "1" "$(grep -c '^- \[x\] Plan approved$' ".tickets/$ID/plan.md")"

# ── an install with no pipeline.sh (a damaged one): approve cannot walk, so it refuses and writes nothing (t-2bfe, fail-closed);
# a plan approved before the file went closes with the Pipeline gate skipped ──
T2="$(mktemp -d)"; DIRS+=("$T2"); cp "$ROOT"/tools/* "$T2/" 2>/dev/null || true; rm -f "$T2/pipeline.sh"
SPRINT_REAL="$SPRINT"; SPRINT="$T2/sprint"
new_project; override 'extends: canon-default\noff: [eval]\n'   # a file the resolver would refuse; without a resolver it is not read
new_sprint
before="$(shasum ".tickets/$ID/plan.md")"
out="$(run_fail "$SPRINT" approve "$ID")"
assert_contains "$out" "no tools/pipeline.sh (run canon update)"; assert_eq "$before" "$(shasum ".tickets/$ID/plan.md")"
pin_plan ".tickets/$ID/plan.md"
[[ -z "$(pin_of)" ]] || fail "a Pipeline pin with no pipeline.sh in the install: $(pin_of)"
close_docs '' ''
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"
SPRINT="$SPRINT_REAL"

# ── t-4025: canon's default gained nodes after approval: accepted with a notice and an audit field; every other change refuses by name ──
sprint_events() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F "\"ticket\":\"$ID\"" | grep -F "\"kind\":\"$1\"" || true; }
live_plain() { "$ROOT/tools/pipeline.sh" resolve --project "$PWD"; }
digest_minus() { live_plain | awk -v b="$1" 'BEGIN { n = split(b, B, ","); for (i = 1; i <= n; i++) d[B[i]] = 1 } !($2 in d)' | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12; }
nodes_minus() { live_plain | awk -v b="$1" 'BEGIN { n = split(b, B, ","); for (i = 1; i <= n; i++) d[B[i]] = 1 } !($2 in d) { printf "%s%s", (k++ ? "," : ""), $2 }'; }
write_pin() { printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [x] Plan approved\nPipeline: sha256:%s\n## Approach\ntest\n' "$1" > ".tickets/$ID/plan.md"; pin_plan ".tickets/$ID/plan.md"; }
new_project; new_sprint
"$SPRINT" approve "$ID" >/dev/null
pinned="$(pin_of)"; assert_eq "$(live_plain | awk '{ printf "%s%s", (n++ ? "," : ""), $2 }')" "$(sed 's/ tier=.*//' <<< "${pinned##* nodes=}")"   # approve pins every node id in run order (t-525d: the tier id follows them)
new_project; new_sprint; close_docs '' ''
write_pin "$(digest_minus fast-evidence) off=- wrapup=$DEFAULT_WRAPUP nodes=$(nodes_minus fast-evidence)"
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "[sprint] notice: canon update added fast-evidence since approval; they run in this close."
assert_contains "$out" "Sprint completed: $ID"
assert_contains "$(sprint_events sprint.completed)" '"pipeline_added":"fast-evidence"'
new_project; new_sprint; close_docs '' ''   # t-4d32: a pin from before nodes= recorded, two nodes canon added since
write_pin "$(digest_minus fast-evidence,test-stamp) off=- wrapup=$DEFAULT_WRAPUP"
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "canon update added fast-evidence,test-stamp since approval"
assert_contains "$(sprint_events sprint.completed)" '"pipeline_added":"fast-evidence,test-stamp"'
new_project; new_sprint; close_docs '' ''   # an old pin, one node canon added since
write_pin "$(digest_minus fast-evidence) off=- wrapup=$DEFAULT_WRAPUP"
out="$(confirm_active; "$SPRINT" complete 2>&1)"
assert_contains "$out" "canon update added fast-evidence since approval"
assert_contains "$(sprint_events sprint.completed)" '"pipeline_added":"fast-evidence"'
refuses() {   # refuses <what the refusal must say>: the close ends 1 and writes no sprint.completed
  local out; out="$(confirm_active; run_fail "$SPRINT" complete)"
  assert_contains "$out" "Sprint $ID cannot close: the pipeline changed after approval ($1"
  [[ -z "$(sprint_events sprint.completed)" ]] || fail "a refused pipeline wrote sprint.completed ($1)"
  [[ "$out" != *"a canon default or a node order changed"* ]] || fail "the vague refusal came back: $out"
}
full_nodes="$(live_plain | awk '{ printf "%s%s", (n++ ? "," : ""), $2 }')"
new_project; new_sprint; close_docs "$ROW_MT" 'Pipeline: removed mutation-test\n'
write_pin "$(digest_minus '') off=- wrapup=$DEFAULT_WRAPUP nodes=$full_nodes"; override 'extends: canon-default\noff: [mutation-test]\n'
refuses "mutation-test"                                                            # a project off: change
write_pin "$(digest_minus fast-evidence) off=- wrapup=$DEFAULT_WRAPUP nodes=$(nodes_minus fast-evidence)"
refuses "mutation-test, canon update added fast-evidence"                          # off: change together with an added node
rm -r canon-config
write_pin "$(digest_minus '') off=- wrapup=$DEFAULT_WRAPUP nodes=$full_nodes,gone-node"
refuses "canon update removed gone-node"
write_pin "$(digest_minus '') off=- wrapup=$DEFAULT_WRAPUP nodes=$(printf '%s' "$full_nodes" | sed 's/,mutation-test,fast-evidence,/,fast-evidence,mutation-test,/')"
refuses "order changed: "
write_pin "000000000000 off=- wrapup=$DEFAULT_WRAPUP nodes=$full_nodes"
refuses "canon update changed a node's settings; run sprint approve $ID"
write_pin "000000000000 off=- wrapup=$DEFAULT_WRAPUP nodes=$(nodes_minus fast-evidence)"
refuses "canon update changed a node's settings; run sprint approve $ID"   # an added node must not carry a changed existing node in with it
write_pin "000000000000 off=- wrapup=$DEFAULT_WRAPUP"
refuses "approved before canon recorded node lists; run sprint approve $ID"
[[ "$(grep -c 'a canon default or a node order changed' "$ROOT/tools/sprint")" == 0 ]] || fail "tools/sprint still has the vague refusal text"

# ── t-525d: the approve pin records the tier; the close keeps it, warns (never refuses) when the person's tier moved, and a tier's own default off is no removal ──
# Protects `sprint approve` (the pin) and `sprint complete` (the drift gate every close passes), reproduced in t-525d: Balanced approve + Economy close
# was refused, and an Economy project with no file was refused with a removed-node demand for a file that does not exist.
new_project; new_sprint
CANON_USER_TIER=balanced "$SPRINT" approve "$ID" >/dev/null
[[ "$(pin_of)" =~ \ tier=balanced$ ]] || fail "sprint approve did not end the pin with tier=balanced: $(pin_of)"
close_docs '' ''
out="$(confirm_active; CANON_USER_TIER=economy "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"
assert_contains "$out" "[sprint] notice: your checks tier changed since approval (balanced -> economy); this close keeps balanced's checks"
# economy throughout, no project file: no removed-node demand, no notice
new_project; new_sprint
CANON_USER_TIER=economy "$SPRINT" approve "$ID" >/dev/null
assert_contains "$(pin_of)" "off=code-simplifier "; [[ "$(pin_of)" =~ \ tier=economy$ ]] || fail "economy pin lost its tier=: $(pin_of)"
close_docs '' ''
out="$(confirm_active; CANON_USER_TIER=economy "$SPRINT" complete 2>&1)"
assert_contains "$out" "Sprint completed: $ID"
[[ "$out" != *"removed"* && "$out" != *"notice: your checks tier"* ]] || fail "an economy no-file close printed a removal or a tier notice: $out"
# a project's own off: under economy is still shown (mutation-test), the tier's code-simplifier is not
new_project; override 'extends: economy\noff: [mutation-test]\n'; git add canon-config; git -c user.name=t -c user.email=t@t commit -qm cfg   # Economy's light check refuses a close on a dirty tree
new_sprint
CANON_USER_TIER=economy "$SPRINT" approve "$ID" >/dev/null
close_docs '' ''
out="$(confirm_active; CANON_USER_TIER=economy run_fail "$SPRINT" complete 2>&1)"
assert_contains "$out" "this project's pipeline removes mutation-test"
[[ "$out" != *"code-simplifier"* ]] || fail "the tier's own code-simplifier off was demanded as a removal: $out"
# a pin whose tier= is no seed preset is malformed: refused, nothing executed
new_project; new_sprint
CANON_USER_TIER=balanced "$SPRINT" approve "$ID" >/dev/null
for bad in '../x' 'nope' 'a$(touch PWNED)'; do
  sed -i.bak "s#^\(Pipeline: sha256:.*\) tier=.*\$#\1 tier=$bad#" ".tickets/$ID/plan.md"; rm -f ".tickets/$ID/plan.md.bak"
  close_docs '' ''
  out="$(confirm_active; run_fail "$SPRINT" complete 2>&1)"
  assert_contains "$out" "'Pipeline:' pin is malformed"
  [[ ! -e PWNED ]] || fail "a hostile tier= ran a command"
done

# ── the docs say it ──
grep -qF -- 'Project pipeline (t-7e76)' "$ROOT/skills/sprint/reference/complete.md" || fail "complete.md lost its 'Project pipeline (t-7e76)' paragraph"
grep -qF -- "removed in this project's pipeline" "$ROOT/skills/sprint/reference/complete.md" || fail "complete.md does not name the removed-node row reason"

echo "PASS: sprint-pipeline"
