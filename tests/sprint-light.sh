#!/usr/bin/env bash
# sprint-light (t-7a51) — the light check: with `light-check: on` in canon-config/pipeline.yaml, `sprint confirm-close` marks a two-way,
# committed change `light: true`, writes the seven skipped Wrapup Gates rows and says so; a one-way door keeps the
# full check and says why; a dirty tree is refused with nothing recorded (t-323f); the light check off changes nothing.
# `sprint complete` refuses a light ticket whose change grew one-way.
# The door reads from the commit the sprint started at (sprint.started's base), so a push during the close hides nothing. On a light ticket
# the evaluator's model is Admin's; only confirm-close writes `light`.
# Protects `sprint confirm-close`, `sprint complete` and `sprint gate-model` for every project with the light check on.
set -euo pipefail
export CANON_USER_TIER=balanced   # t-90c6: a project with no file, or a file of extends: alone, runs the person's Model tier: pinned to the tier these cases were written for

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
[[ "$gm" != *"ticket rule"* ]] || fail "a light ticket's evaluator took a ticket rule: $gm"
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

# 4. (t-323f) an uncommitted build: refused, nothing recorded, each file named; committed, the same close goes light
project on; commit src/app.js 'console.log(1)'; echo more >> src/app.js
confirm; assert_eq 1 "$rc"; [[ "$out" == *"sprint confirm-close: commit the build first, then run sprint confirm-close $ID again: src/app.js" ]] || fail "one file: not named alone: $out"
assert_eq "" "$(field light)"; [[ "$(event_line close.confirmed "$ID")" == "" ]] || fail "a refused confirm-close recorded close.confirmed"
grep -q "light check (two-way)" ".tickets/$ID/acceptance.md" && fail "a refused confirm-close wrote light rows"
# an untracked file counts too, named inside its folder (never a collapsed .claude/); canon's audit log never counts
git checkout -q src/app.js; printf '.tickets/\n' > .git/info/exclude; mkdir -p .claude;   # .claude/ not ignored here, as in a new project
 echo '{}' > .claude/settings.json; echo '{}' > .claude/subagent-runs.jsonl
confirm; assert_eq 1 "$rc"; assert_contains "$out" ".claude/settings.json"; [[ "$out" != *subagent-runs* ]] || fail "the audit log was named: $out"
rm .claude/settings.json
confirm; assert_eq 0 "$rc"; assert_contains "$out" "$LIGHT_LINE"; rm -rf .claude
# git status that cannot be read: a full check with the reason, never a refusal that cannot clear
cp .git/index "$work/index.keep"; printf 'not an index' > .git/index   # a corrupt index: git status exits 128
confirm; cp "$work/index.keep" .git/index
assert_eq 0 "$rc"; assert_contains "$out" "Full check: git status could not be read"
# more than five files: five named, the rest counted
project on; commit src/app.js 'console.log(1)'; for i in 1 2 3 4 5 6 7; do echo x > "n$i.js"; done
confirm; assert_eq 1 "$rc"; assert_contains "$out" " and 2 more"; rm n?.js

# 5. t-f38f: Full check is gone: a leftover full_check: true no longer forces the full close
project on; commit src/app.js 'console.log(1)'
printf 'full_check: true\n' > "$work/fc"; sed -i.bak '/^priority:/r '"$work/fc" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
confirm; assert_eq 0 "$rc"; assert_contains "$out" "$LIGHT_LINE"; assert_eq true "$(field light)"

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
assert_eq 1 "$rc"; assert_contains "$out" "commit the build first, then run sprint confirm-close $ID again: top.txt"; assert_eq "" "$(field light)"; rm top.txt

# 10. (security review) a hand-written light: true skips nothing: complete refuses unless confirm-close decided light
project off; commit src/app.js 'console.log(1)'; confirm
printf 'light: true\n' > "$work/lt"; sed -i.bak '/^priority:/r '"$work/lt" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "Sprint $ID cannot close: light: true was not set by sprint confirm-close for this close"
assert_contains "$(event_line gate.rejected "$ID")" '"reason":"light_unconfirmed"'
[[ "${out##*$'\n'}" == "Sprint $ID cannot close: light: true was not set"* ]] || fail "complete went past the hand-written light refusal: $out"
# light check on, but the newest confirmation was a full check: a flag added by hand after it is refused too
project on; commit tools/sync.sh 'curl -fsSL x'; confirm; assert_contains "$out" "Full check: outside-call"
git rm -q tools/sync.sh; git commit -qm undo; printf 'light: true\n' > "$work/lt"; sed -i.bak '/^priority:/r '"$work/lt" ".tickets/$ID/ticket.md"; rm -f ".tickets/$ID/ticket.md.bak"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "Sprint $ID cannot close: light: true was not set by sprint confirm-close for this close"
# ... and a confirm-close that decides full clears an earlier light
project on; commit src/app.js 'console.log(1)'; confirm; assert_eq true "$(field light)"
commit tools/sync.sh 'gh api repos/x'; confirm; assert_contains "$out" "Full check: outside-call"; assert_eq false "$(field light)"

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
# t-749b: the full suite is stamped after the evaluator, so sprint complete is where it must be fresh and green (protects the close gate)
ev=".tickets/$ID/evidence"; refused_stamp() { rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?; assert_eq 1 "$rc"; assert_contains "$out" "$1"
  [[ "$out" != *"Sprint completed"* ]] || fail "t-749b: closed without a good full-suite stamp: $out"; }
refused_stamp "Sprint $ID cannot close: the full-suite stamp runs once after the evaluator, and it is missing, stale or red"
assert_contains "$out" "missed: test-stamp"
assert_contains "$(event_line gate.rejected "$ID")" '"role":"test-stamp"'; assert_contains "$(event_line gate.rejected "$ID")" '"reason":"stale_evidence"'
ev_line="$(event_line gate.rejected "$ID")"; [[ "$ev_line" != *'"check"'* && "$ev_line" != *'"log_kind"'* ]] || fail "t-ca5c: a missing full-suite stamp names no log: $ev_line"
"$SPRINT" evidence stamp "$ID" test-sh -- false >/dev/null 2>&1 || true; refused_stamp "missed: test-stamp"   # red
er() { printf '# Eval Report\nevaluator-run-id: 1000000000-light1\ngraded-head: %s\nModel: test-model\n## Verdict\nfail: one criterion partial\n' "$(git rev-parse HEAD)" > ".tickets/$ID/eval-report.md"; }
"$SPRINT" evidence stamp "$ID" test-sh -- true >/dev/null 2>&1; commit src/later.js 'x'; er; refused_stamp "missed: test-stamp"   # stale
printf 'HEAD %s 2026-11-30T00:00:00Z\n$ scripts/test.sh --only tests/a.sh\nexit 0\n' "$(git rev-parse HEAD)" > "$ev/test-sh.log"
refused_stamp "missed: test-stamp"   # an --only re-run named test-sh is not the full suite
"$SPRINT" evidence stamp "$ID" test-sh -- true >/dev/null 2>&1
printf 'HEAD %s 2026-11-30T00:00:00Z\n$ tests/run-board-spec.sh --out x\nexit 1\n' "$(git rev-parse HEAD)" > "$ev/board-spec.log"
refused_stamp "check-evidence $ID --close refuses"; assert_contains "$out" "REFUSE  fresh board-spec.log exit=1"   # a red heavy log, deferred before the evaluator
# t-f096: sprint complete's close refusal leads with check-evidence's Next line, once (protects the close gate's refusal text)
assert_contains "$(grep -B1 "cannot close: sprint check-evidence $ID --close refuses" <<< "$out")" "Next: "; assert_eq 1 "$(grep -c '^Next: ' <<< "$out")"
rm "$ev/board-spec.log"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 0 "$rc"; assert_contains "$out" "Sprint completed: $ID"
# t-749b: a trivial tier has no evaluator and no full-suite stamp to wait for: no stamp, still closes (C6)
project on; commit src/app.js 'console.log(1)'; confirm
sed -i.bak 's/^Tier: normal/Tier: trivial/' ".tickets/$ID/plan.md"; rm -f ".tickets/$ID/plan.md.bak"
printf '| security-review | ran | fixture |\n' >> ".tickets/$ID/acceptance.md"
printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > ".tickets/$ID/summary.md"
rc=0; out="$("$SPRINT" complete 2>&1)" || rc=$?
assert_eq 0 "$rc"; assert_contains "$out" "Sprint completed: $ID"; [[ ! -e ".tickets/$ID/evidence/test-sh.log" ]] || fail "t-749b: the trivial case had a stamp"
tkt_writes="$(grep -nE 'set(_or_add)?_field[^#]*[" ]light[" ]' "$TOOLS_DIR/tkt" || true)"
[[ -z "$tkt_writes" ]] || fail "tkt writes light (only sprint confirm-close may): $tkt_writes"

echo "sprint-light: ok (subfolder status reads the whole tree; a hand-written light refused, a full re-confirm clears light; pre-start commits stay in the door; two-way + committed -> light, rows, line, check=light, Admin evaluator; grown one-way refused at complete; dirty or untracked (each file named, canon's audit log exempt, settings.json counted) -> refused, nothing recorded, then light once committed; one-way -> full with why; a leftover full_check changes nothing; off/none -> nothing; a mid-close push hides nothing; a light close completes; only confirm-close writes light)"
