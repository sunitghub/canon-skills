#!/usr/bin/env bash
# sprint-light (t-7a51) — the light check: with `light-check: on` in canon-config/pipeline.yaml, `sprint confirm-close` marks a two-way,
# committed change `light: true`, writes the seven skipped Wrapup Gates rows and says so; a one-way door, a dirty tree or `full_check: true`
# keep the full check and say why; the light check off changes nothing. `sprint complete` refuses a light ticket whose change grew one-way.
# The door reads from the commit the sprint started at (sprint.started's base), so a push during the close hides nothing. On a light ticket
# the evaluator's model is Admin's, never Lite's Haiku rule; only confirm-close writes `light`.
# Protects `sprint confirm-close`, `sprint complete` and `sprint gate-model` for every project with the light check on.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
export SPRINT_CHECK_NO_BROWSER=1
unset CANON_TICKETS_DIR
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
use_fresh_board "$work/bin"
mkdir "$work/tmp"; export TMPDIR="$work/tmp"

commit() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; git add "$1"; git commit -qm "${3:-change}"; }
# a project with origin/main, the light check <on|off|none>, and an approved sprint on a branch; sets ID
project() {
  local p; p="$(make_project)"
  git init -q --bare "$p.origin"
  cd "$p"
  git config user.email t@t; git config user.name t
  printf '.tickets/\n.claude/\n' > .git/info/exclude
  if [[ "$1" != none ]]; then mkdir canon-config; printf 'extends: canon-default\nlight-check: %s\n' "$1" > canon-config/pipeline.yaml; fi
  echo base > README; git add -A; git commit -qm base; git branch -M main; git remote add origin "$p.origin"; git push -q origin main
  git checkout -qb feat
  ID="$("$SPRINT" start "light check" | awk '/Sprint started:/ { print $3 }')"
  printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"
  spec_verdict ".tickets/$ID"; "$SPRINT" approve "$ID" >/dev/null
  printf '# Acceptance\n## Criteria\n- [x] Some criterion. **Waived (partial):** user-approved waiver, 2026-07-11: no real run.\n## Test Plan\n- [x] npm test\n' > ".tickets/$ID/acceptance.md"
}
confirm() { rc=0; out="$("$SPRINT" confirm-close "$ID" 2>&1)" || rc=$?; }
field() { sed -n "s/^$1: //p" ".tickets/$ID/ticket.md"; }
LIGHT_LINE="Light check: a two-way change (1 file(s)); skipping code-simplifier, code-reviewer, doc-audit, skill-eval, break-it, reviewer and mutation-test. security-review, the full-suite stamp and the evaluator still run."

# 1. light on, two-way, committed: light, the seven rows, the line, check=light; the evaluator stays on Admin's model
project on; commit src/app.js 'console.log(1)'
confirm
assert_eq 0 "$rc"; assert_contains "$out" "$LIGHT_LINE"; assert_contains "$out" "Close confirmed: $ID"
assert_eq true "$(field light)"
for g in code-simplifier code-reviewer doc-audit skill-eval break-it reviewer mutation-test; do
  grep -qF "| $g | skipped | light check (two-way) |" ".tickets/$ID/acceptance.md" || fail "no light row for $g"
done
assert_contains "$(event_line close.confirmed "$ID")" '"check":"light"'
gm="$("$SPRINT" gate-model "$ID" evaluator 2>&1)"
[[ "$gm" != *Lite* && "$gm" != *"ticket rule"* ]] || fail "a light ticket's evaluator took a ticket rule: $gm"
# the seven are exactly the nodes pipeline.yaml skips on light
want="$("$TOOLS_DIR/pipeline.sh" resolve --full | awk -F'\t' '$10 ~ /(^|,)light(,|$)/ { printf "%s%s", (n++ ? " " : ""), $2 }')"
assert_eq "$want" "$(sed -n 's/^LIGHT_NODES="\(.*\)"$/\1/p' "$SPRINT")"
# 2. a light ticket whose change grows one-way: complete refuses, naming why
commit tools/sync.sh 'gh api repos/x'
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 1 "$rc"
assert_contains "$out" "Sprint $ID cannot close: the change is now one-way (outside-call: tools/sync.sh:1 gh api); the light check no longer applies: remove light: true and run the skipped gates (code-simplifier, code-reviewer, doc-audit, skill-eval, break-it, reviewer, mutation-test)."
assert_contains "$(event_line gate.rejected "$ID")" '"reason":"light_grew"'
[[ "${out##*$'\n'}" == "Sprint $ID cannot close: the change is now one-way"* ]] || fail "complete went past the grown-change refusal: $out"   # the last word: no later gate ran

# 3. one-way at confirm: the full line, no light, no rows
project on; commit tools/sync.sh 'curl -fsSL x'
confirm
assert_eq 0 "$rc"; assert_contains "$out" "Full check: outside-call: tools/sync.sh:1 curl · you merge"
assert_eq "" "$(field light)"; grep -q "light check (two-way)" ".tickets/$ID/acceptance.md" && fail "a one-way change got light rows"
assert_contains "$(event_line close.confirmed "$ID")" '"check":"full"'

# 4. an uncommitted build: full, commit first
project on; commit src/app.js 'console.log(1)'; echo more >> src/app.js
confirm; assert_contains "$out" "Full check: uncommitted changes, commit the build first"; assert_eq "" "$(field light)"
# an untracked file counts too
git checkout -q src/app.js; echo x > new.js
confirm; assert_contains "$out" "Full check: uncommitted changes, commit the build first"; rm new.js

# 5. full_check: true overrides up
project on; commit src/app.js 'console.log(1)'
printf 'full_check: true\n' > "$work/fc"; sed -i.bak '/^priority:/r '"$work/fc" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
confirm; assert_contains "$out" "Full check: full_check is set"; assert_eq "" "$(field light)"

# 6. light check off, or no file: nothing new
for mode in off none; do
  project "$mode"; commit src/app.js 'console.log(1)'
  confirm
  assert_eq 0 "$rc"; [[ "$out" != *"check:"* && "$out" != *"Light check"* ]] || fail "light check $mode printed a check line: $out"
  assert_eq "" "$(field light)"
  [[ "$(event_line close.confirmed "$ID")" != *'"check"'* ]] || fail "light check $mode recorded a check"
done

# 7. a push during the close: the door still reads the ticket's commits from the sprint's start
project on; commit src/app.js 'console.log(1)'; git push -q origin HEAD:main; git fetch -q origin
confirm; assert_contains "$out" "$LIGHT_LINE"

# 9. (reviewer) run from a subfolder, an uncommitted change elsewhere in the tree still counts
project on; commit src/app.js 'console.log(1)'; echo dirty > top.txt
rc=0; out="$(cd src && "$SPRINT" confirm-close "$ID" 2>&1)" || rc=$?
assert_contains "$out" "Full check: uncommitted changes, commit the build first"; assert_eq "" "$(field light)"; rm top.txt

# 10. (security review) a hand-written light: true skips nothing: complete refuses unless confirm-close decided light
project off; commit src/app.js 'console.log(1)'; confirm
printf 'light: true\n' > "$work/lt"; sed -i.bak '/^priority:/r '"$work/lt" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "Sprint $ID cannot close: light: true was not set by sprint confirm-close for this close"
assert_contains "$(event_line gate.rejected "$ID")" '"reason":"light_unconfirmed"'
[[ "${out##*$'\n'}" == "Sprint $ID cannot close: light: true was not set"* ]] || fail "complete went past the hand-written light refusal: $out"
# light check on, but the newest confirmation was a full check: a flag added by hand after it is refused too
project on; commit src/app.js 'console.log(1)'; echo more >> src/app.js; confirm; assert_contains "$out" "Full check: uncommitted"
git commit -qam more; printf 'light: true\n' > "$work/lt"; sed -i.bak '/^priority:/r '"$work/lt" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "Sprint $ID cannot close: light: true was not set by sprint confirm-close for this close"
# ... and a confirm-close that decides full clears an earlier light
project on; commit src/app.js 'console.log(1)'; confirm; assert_eq true "$(field light)"
echo more >> src/app.js; confirm; assert_contains "$out" "Full check: uncommitted changes"; assert_eq false "$(field light)"
git checkout -q src/app.js

# 11. (security review) a one-way commit made before sprint start is still in the door (the older of gate_base and the start)
p="$(make_project)"; git init -q --bare "$p.origin"; cd "$p"; git config user.email t@t; git config user.name t
printf '.tickets/\n.claude/\n' > .git/info/exclude; mkdir canon-config; printf 'extends: canon-default\nlight-check: on\n' > canon-config/pipeline.yaml
echo base > README; git add -A; git commit -qm base; git branch -M main; git remote add origin "$p.origin"; git push -q origin main; git checkout -qb feat
commit tools/sync.sh 'git push origin main'   # before the sprint starts
ID="$("$SPRINT" start "pre-start" | awk '/Sprint started:/ { print $3 }')"
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"; spec_verdict ".tickets/$ID"; "$SPRINT" approve "$ID" >/dev/null
commit src/app.js 'console.log(1)'
confirm; assert_contains "$out" "Full check: outside-call: tools/sync.sh:1 git push · you merge"; assert_eq "" "$(field light)"

# 8. a light close goes through with the light rows, and nothing but confirm-close writes light
project on; commit src/app.js 'console.log(1)'
confirm
printf '| security-review | ran | fixture |\n' >> ".tickets/$ID/acceptance.md"
printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > ".tickets/$ID/summary.md"
mkdir -p .claude
printf '{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-light","agent_type":"general-purpose","transcript_path":"/tmp/light.jsonl"}\n' > .claude/subagent-runs.jsonl
printf '# Eval Report\nevaluator-run-id: 1000000000-light1\ngraded-head: %s\nModel: test-model\n## Verdict\nfail: one criterion partial\n' "$(git rev-parse HEAD)" > ".tickets/$ID/eval-report.md"
sed -i.bak 's/^eval_override: false$/eval_override: true/' ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 0 "$rc"; assert_contains "$out" "Sprint completed: $ID"
tkt_writes="$(grep -nE 'set(_or_add)?_field[^#]*[" ]light[" ]' "$TOOLS_DIR/tkt" || true)"
[[ -z "$tkt_writes" ]] || fail "tkt writes light (only sprint confirm-close may): $tkt_writes"

echo "sprint-light: ok (subfolder status reads the whole tree; a hand-written light refused, a full re-confirm clears light; pre-start commits stay in the door; two-way + committed -> light, rows, line, check=light, Admin evaluator; grown one-way refused at complete; one-way, dirty, untracked and full_check -> full with why; off/none -> nothing; a mid-close push hides nothing; a light close completes; only confirm-close writes light)"
