#!/usr/bin/env bash
# sprint-gate-done — t-2756: everything after a gate returns runs as one command (`sprint gate-done`): gate-snapshot post, the
# evaluator's run-id skew check before anything is logged, subagent-log, check-review-notes or eval-verdict, and the Wrapup Gates row
# from the report's Model and Verdict lines; the first failure stops the rest. Also `sprint wrapup-row` with several rows. Protects the
# close (complete-checklist steps 2-3) and every close's Wrapup Gates rows.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
export CANON_GATE_SCOPE_DIR="$W/registry" CANON_HOME="$W/canon-home"
project="$(make_project)"; project="$(cd "$project" && pwd -P)"
cleanup() {
  local f d
  for f in "$CANON_GATE_SCOPE_DIR"/*; do
    [[ -f "$f" ]] || continue
    d="$(sed -n 's/^dir=//p' "$f")"; [[ "$d" == /*/* ]] && rm -rf "$d"
  done
  rm -rf "$W" "$project"
}
trap cleanup EXIT
unset COCKPIT_AGENT COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR
cd "$project"
git commit -q --allow-empty -m init
id="$("$SPRINT" start "Gate done" | awk '/Sprint started:/ { print $3 }')"
t=".tickets/$id"
printf '# Plan\n\n## Sign-off\nTier: high-risk | Risk: x\n\n- [x] Plan approved\n\n## Approach\nx\n' > "$t/plan.md"; pin_plan "$t/plan.md"
close_ready "$t"
git add -A >/dev/null 2>&1 || true; git commit -q -m "sprint files" || true

gd() { set +e; out="$("$SPRINT" gate-done "$id" "$@" 2>"$W/err")"; code=$?; err="$(cat "$W/err")"; set -e; }
gp() { "$SPRINT" gate-prompt "$id" "$@" >/dev/null 2>&1 || fail "gate-prompt $* failed: $("$SPRINT" gate-prompt "$id" "$@" 2>&1 | tail -3)"; }
runs() { grep -c . .claude/subagent-runs.jsonl 2>/dev/null || echo 0; }
row() { awk -v g="$1" '/^## Wrapup Gates/ { on = 1; next } /^## / { on = 0 } on && index($0, "| " g " |") == 1' "$t/acceptance.md"; }
review() {   # a report check-review-notes accepts; $1 = the line under ## Verdict after YES
  cat > "$t/review-notes.md" <<EOF
# Review Notes
Model: sonnet (Admin Reviewer default, claude)
Changed files: plan.md
## Findings
Scope creep: none — checked plan.md Files vs diff, plan.md:1
Visual regression: none — checked no UI files changed, plan.md:1
Dead code: none — checked no code orphaned, plan.md:1
Unnecessary complexity: none — checked one function, plan.md:1
Standards violations: none — checked efficiency.md, plan.md:1
## Triage
Act On: none
Consider: none
Noted: none
Dismissed: none
## Verdict
YES
$1
EOF
}
TOK=(--tokens 1200 --tool-uses 7 --minutes 3)

# 1. usage: the role and the three numbers from the usage notice are required
gd reviewer; assert_eq 1 "$code"; assert_contains "$err" "whole numbers from the gate's final usage notice"
gd bogus "${TOK[@]}"; assert_eq 1 "$code"; assert_contains "$err" "Usage: sprint gate-done"
gd evaluator2 "${TOK[@]}"; assert_eq 1 "$code"   # the second evaluator keeps its own steps

# 2. reviewer: post, subagent-log, check-review-notes, the row; the last line names the verdict
gp reviewer; review "All criteria met."
r0="$(runs)"
gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "reviewer: $err"
assert_eq "gate-done: reviewer YES" "$(tail -1 <<< "$out")"
assert_eq "$((r0 + 1))" "$(runs)"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" "\"reviewer-$id\""
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" '"outcome":"pass"' 
assert_eq "| reviewer | ran | verdict: YES — All criteria met. (model: sonnet — Admin Reviewer default, claude) |" "$(row reviewer)"

# 3. a snapshot difference stops it before anything is logged or written
gp reviewer; review "Second pass."; echo stray > stray.txt
r0="$(runs)"; before="$(row reviewer)"
gd reviewer "${TOK[@]}"; assert_eq 1 "$code"
assert_eq "$r0" "$(runs)"; assert_eq "$before" "$(row reviewer)"
rm -f stray.txt

# 4. a malformed review-notes.md stops at check-review-notes: no row
gp reviewer; review "Third pass."; grep -v '^Dead code:' "$t/review-notes.md" > "$W/rn"; cat "$W/rn" > "$t/review-notes.md"
before="$(row reviewer)"
gd reviewer "${TOK[@]}"; [[ "$code" != 0 ]] || fail "gate-done: a malformed review-notes.md passed"
assert_contains "$out$err" 'no line for the "Dead code" concern'
assert_eq "$before" "$(row reviewer)"

# 5. evaluator: a stale run-id (over 300 s) refuses before subagent-log; a fresh one logs under the run-id and writes the eval row
eval_report() {   # $1 = the run-id epoch
  printf 'evaluator-run-id: %s-123\ngraded-head: %s\nModel: sonnet (Admin Evaluator default, claude)\n\n# Eval Report\n\n## Verdict\npass: every criterion met\n' \
    "$1" "$(git rev-parse HEAD)" > "$t/eval-report.md"
}
gp evaluator; eval_report "$(( $(date +%s) - 400 ))"
r0="$(runs)"
gd evaluator "${TOK[@]}"; assert_eq 1 "$code"
assert_contains "$err" "s old (over 300 s): do not log or trust this report; re-dispatch the evaluator"
assert_eq "$r0" "$(runs)"; assert_eq "" "$(row eval | grep -F 'every criterion met' || true)"
gp evaluator; now="$(date +%s)"; eval_report "$now"
gd evaluator "${TOK[@]}"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl 2>/dev/null)" "\"$now-123\""
assert_eq 0 "$code"
assert_eq "gate-done: evaluator pass" "$(tail -1 <<< "$out")"
assert_eq "| eval | ran | verdict: pass — every criterion met (model: sonnet — Admin Evaluator default, claude; 3m) |" "$(row eval)"

# 6. speccheck: post and subagent-log only, no Wrapup Gates row
gp speccheck --again
printf '# Spec check: %s\nModel: sonnet (Admin Spec check default, claude)\n\n## Verdict\nREADY — fine\n' "$id" > "$t/spec-review.md"
gd speccheck "${TOK[@]}"; assert_eq 0 "$code" "speccheck: $err"
assert_eq "gate-done: speccheck READY" "$(tail -1 <<< "$out")"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" "\"speccheck-$id\""
assert_eq "" "$(row speccheck)"

# 7. wrapup-row takes several rows; one bad triple writes none
"$SPRINT" wrapup-row "$id" skill-eval skipped "no skill changed" break-it skipped "normal tier" doc-audit ran "clean" >/dev/null
assert_eq "| skill-eval | skipped | no skill changed |" "$(row skill-eval)"
assert_eq "| break-it | skipped | normal tier |" "$(row break-it)"
assert_eq "| doc-audit | ran | clean |" "$(row doc-audit)"
set +e; out="$("$SPRINT" wrapup-row "$id" skill-eval ran "again" break-it maybe "bad" 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "the status is ran or skipped, not 'maybe'"
assert_eq "| skill-eval | skipped | no skill changed |" "$(row skill-eval)"
set +e; out="$("$SPRINT" wrapup-row "$id" skill-eval ran "two words" extra 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "Usage: sprint wrapup-row"

# 7b. (t-2756 mutation sweep) each wrapup-row refusal writes nothing; a written row emits its event
before="$(cat "$t/acceptance.md")"
set +e; out="$("$SPRINT" wrapup-row "$id" doc-audit ran "ok" Bad_Gate ran "x" 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "'Bad_Gate' is not a gate name"
set +e; out="$("$SPRINT" wrapup-row "$id" doc-audit ran "ok" x-gate ran $'two\nlines' 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "the notes are one line"
set +e; out="$("$SPRINT" wrapup-row t-none doc-audit ran "ok" 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "no acceptance.md for t-none"
assert_eq "$before" "$(cat "$t/acceptance.md")"
"$SPRINT" wrapup-row "$id" ev-gate ran "evented" >/dev/null
evs="$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"wrapup.gate_finished"' | grep -F "\"ticket\":\"$id\"" | grep -F '"gate":"ev-gate"' || true)"
[[ "$evs" == *'"result":"ran"'* ]] || fail "wrapup-row wrote no wrapup.gate_finished event with ticket, gate and result"

# 7c. (t-2756 mutation sweep) gate-done's own refusals, each before anything is logged
r0="$(runs)"
gd reviewer --tokens 12k --tool-uses 7 --minutes 3; assert_eq 1 "$code"; assert_contains "$err" "whole numbers"
gd reviewer --tokens 1200 --tool-uses x --minutes 3; assert_eq 1 "$code"; assert_contains "$err" "whole numbers"
gd reviewer --tokens 1200 --tool-uses 7 --minutes 3m; assert_eq 1 "$code"; assert_contains "$err" "whole numbers"
gd reviewer --tokens 1200 --tool-uses 7 --minutes 3 --extra 1; assert_eq 1 "$code"; assert_contains "$err" "Usage: sprint gate-done"
mv "$t/review-notes.md" "$W/rn.keep"
gd reviewer "${TOK[@]}"; assert_eq 1 "$code"; assert_contains "$err" "gate-done: no review-notes.md for $id"
mv "$W/rn.keep" "$t/review-notes.md"
gp evaluator; printf 'graded-head: x\nModel: sonnet\n\n## Verdict\npass: x\n' > "$t/eval-report.md"
gd evaluator "${TOK[@]}"; assert_eq 1 "$code"; assert_contains "$err" "eval-report.md line 1 has no evaluator-run-id"
assert_eq "$r0" "$(runs)"
# eval-verdict runs: a verdict in the wrong shape stops gate-done before the eval row
before="$(row eval)"
gp evaluator; printf 'evaluator-run-id: %s-7\ngraded-head: %s\nModel: sonnet\n\n## Verdict\n**Verdict: pass** — x\n' "$(date +%s)" "$(git rev-parse HEAD)" > "$t/eval-report.md"
gd evaluator "${TOK[@]}"; [[ "$code" != 0 ]] || fail "gate-done passed an eval report eval-verdict refuses"
assert_contains "$err" "verdict line in the wrong shape"; assert_eq "$before" "$(row eval)"

# 7d. a NO review logs outcome fail and keeps the reason; a Model line with no (source) writes none; a verdict word on the reason line is dropped
gp reviewer; review "x"
awk '/^## Verdict/ { print; print "NO — the guard is untested"; exit } { print }' "$t/review-notes.md" > "$W/rn"; cat "$W/rn" > "$t/review-notes.md"
sed -i.bak -e 's/^Model: .*/Model: opus/' -e 's/^Act On: none$/Act On: the guard is untested, plan.md:1/' "$t/review-notes.md"; rm -f "$t/review-notes.md.bak"
gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "NO review: $err"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" '"outcome":"fail"'
assert_eq "| reviewer | ran | verdict: NO — the guard is untested (model: opus) |" "$(row reviewer)"

# 8. the close checklist names the folded commands, so a session runs two calls a gate, not six (t-2756)
cl="$ROOT/skills/sprint/reference/complete-checklist.md"
assert_grep 'sprint gate-done <id> reviewer --tokens N --tool-uses K --minutes M' "$cl"
assert_grep 'sprint gate-done <id> evaluator --tokens N --tool-uses K --minutes M' "$cl"
! grep -q -- '--role reviewer\|--role evaluator\|check-review-notes <id>\|eval-verdict <id>' "$cl" || fail "complete-checklist still names a step gate-done runs: $(grep -n -- '--role reviewer\|--role evaluator\|check-review-notes <id>\|eval-verdict <id>' "$cl")"
assert_grep 'sprint gate-done <id> speccheck' "$ROOT/skills/sprint/reference/start-checklist.md"

echo "sprint-gate-done: ok (usage, reviewer row, snapshot stop, malformed notes stop, evaluator skew before logging, speccheck, multi-row wrapup-row)"
