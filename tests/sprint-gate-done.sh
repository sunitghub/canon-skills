#!/usr/bin/env bash
# sprint-gate-done — t-2756: everything after a gate returns runs as one command (`sprint gate-done`): gate-snapshot post, the
# evaluator's run-id time checks (t-e201) before anything is logged, subagent-log, check-review-notes or eval-verdict, and the Wrapup Gates row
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

# 1. usage flags are optional (t-2f0b: read from the gate's transcript); one that is not a whole number is refused, and so is an unknown role
gd reviewer --tokens abc; assert_eq 1 "$code"; assert_contains "$err" "take whole numbers"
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

# 5. evaluator (t-e201): E, the run-id's epoch, is compared with M, the report's own time, and S, the dispatch's (gate-snapshot.txt while it says
# role=evaluator), never with now: a consistent report logs however late gate-done runs; every refusal comes before subagent-log
at() { touch -t "$(date -r "$2" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$2" +%Y%m%d%H%M.%S)" "$1"; }   # macOS and Linux
eval_report() {   # $1 = the run-id epoch
  printf 'evaluator-run-id: %s-123\ngraded-head: %s\nModel: sonnet (Admin Evaluator default, claude)\n\n# Eval Report\n\n## Verdict\npass: every criterion met\n' \
    "$1" "$(git rev-parse HEAD)" > "$t/eval-report.md"
}
ems() { eval_report "$1"; at "$t/eval-report.md" "$2"; [[ -z "${3:-}" ]] || at "$t/gate-snapshot.txt" "$3"; }   # <E> <M> [<S>]
no_log() {   # $1 = text the refusal holds: exit 1, no new log row, the eval row as it was
  gd evaluator "${TOK[@]}"; [[ "$code" == 1 ]] || fail "gate-done accepted a report it must refuse (wanted: $1): $out"
  assert_contains "$err" "$1"; assert_eq "$r0" "$(runs)"; assert_eq "$before" "$(row eval)"
}
gp evaluator; now="$(date +%s)"; r0="$(runs)"; before="$(row eval)"
# 5a. (C3) E and M more than 400 s apart, either way, S before both: refused with the difference
ems "$(( now - 500 ))" "$(( now - 99 ))" "$(( now - 600 ))"; no_log "differ by 401 s (over 400 s): do not log or trust this report; re-dispatch the evaluator"
ems "$(( now + 63072000 ))" "$now" "$(( now - 600 ))"; no_log "differ by 63072000 s"   # t-7ec6: two years ahead
ems "$(( now - 100 ))" "$(( now - 501 ))" "$(( now - 600 ))"; no_log "differ by 401 s"
# 5b. (C4) a report from an earlier round agrees with its own time, and is older than this dispatch
ems "$(( now - 100 ))" "$(( now - 80 ))" "$(( now - 99 ))"; no_log "is older than this dispatch"
# 5c. (C6) a time that cannot be read refuses and names the file: a stat that fails for one file, the real one for every other
mkdir -p "$W/statbin"; realstat="$(command -v stat)"
printf '#!/usr/bin/env bash\nfor a in "$@"; do [[ "${a##*/}" != "$STAT_FAIL" ]] || exit 1; done\nexec "%s" "$@"\n' "$realstat" > "$W/statbin/stat"
chmod +x "$W/statbin/stat"
ems "$(( now - 100 ))" "$(( now - 80 ))" "$(( now - 200 ))"; opath="$PATH"
for f in eval-report.md gate-snapshot.txt; do
  export STAT_FAIL="$f" PATH="$W/statbin:$opath"; no_log "cannot read the modification time of "; assert_contains "$err" "/$f: nothing logged"
  export PATH="$opath"; unset STAT_FAIL
done
# 5d. (C5) no S (the snapshot is a later evaluator2 dispatch's): a consistent report is refused for its age, a disagreeing one for that
sed -i.bak 's/^role=evaluator$/role=evaluator2/' "$t/gate-snapshot.txt"; rm -f "$t/gate-snapshot.txt.bak"
grep -qx role=evaluator2 "$t/gate-snapshot.txt" || fail "no evaluator2 snapshot planted"
ems "$(( now - 500 ))" "$(( now - 480 ))"; no_log "s old (over 400 s) and no evaluator dispatch time is recorded"
ems "$(( now + 63072000 ))" "$now"; no_log "differ by 63072000 s"
ems "$(( now - 200 ))" "$(( now - 180 ))"   # older than that snapshot, which is not this evaluator's dispatch: logs
gd evaluator "${TOK[@]}"; assert_eq 0 "$code" "evaluator2 snapshot: $err"; assert_eq "$(( r0 + 1 ))" "$(runs)"
# 5e. (C1, C2) 4054 s late (t-e7b9) and consistent: logs, with a note; one new row and the eval row. E = S and E 400 s before M are inside the limits
late_note() { sed -nE "s/.*logged ([0-9]+) s after the evaluator's run-id.*/\1/p" <<< "$out"; }
gp evaluator; now="$(date +%s)"; r0="$(runs)"; ems "$(( now - 4054 ))" "$(( now - 4034 ))" "$(( now - 4654 ))"
gd evaluator "${TOK[@]}"; assert_eq 0 "$code" "late: $err"
n="$(late_note)"; [[ -n "$n" ]] && (( n >= 4054 && n < 4154 )) || fail "no late note, or a wrong one: $out"
assert_eq "$(( r0 + 1 ))" "$(runs)"; assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" "\"$(( now - 4054 ))-123\""
assert_contains "$(row eval)" "pass — every criterion met"
gp evaluator; now="$(date +%s)"; ems "$(( now - 900 ))" "$(( now - 500 ))" "$(( now - 900 ))"; gd evaluator "${TOK[@]}"; assert_eq 0 "$code" "E = S, 400 s before M: $err"
gp evaluator; now="$(date +%s)"; ems "$(( now - 380 ))" "$(( now - 360 ))" "$(( now - 600 ))"; old_eval="$(( now - 380 ))-123"
gd evaluator "${TOK[@]}"; assert_eq "" "$(late_note)"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl 2>/dev/null)" "\"$old_eval\""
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
# 6b. t-88d6: a second spec check of the ticket has the same agent id (speccheck-<id>): its finish is logged too, or the Sprint progress card
# shows it running and never asks for the plan approval. gate-done again for the same run (a correction) logs no second one.
kinds() { cat "$CANON_HOME"/events/*.jsonl | grep -F "\"ticket\":\"$id\"" | grep -F '"role":"speccheck"' | sed -nE 's/.*"kind":"gate\.(started|finished)".*/\1/p' | paste -sd' ' -; }
assert_eq "started finished" "$(kinds)"
gd speccheck "${TOK[@]}"; assert_eq 0 "$code" "speccheck corrected: $err"
assert_eq "started finished" "$(kinds)"
gp speccheck --again; assert_eq "started finished started" "$(kinds)"
gd speccheck "${TOK[@]}"; assert_eq 0 "$code" "second speccheck: $err"
assert_eq "started finished started finished" "$(kinds)"
# another role's start, another ticket's, and a refusal are not a start of this check: a correction still logs nothing
log="$(ls "$CANON_HOME"/events/2*.jsonl | tail -1)"; start="$(event_line gate.started "$id")"; before="$(cat "$log")"
assert_contains "$start" '"role":"speccheck"'
for other in "${start/\"role\":\"speccheck\"/\"role\":\"reviewer\"}" "${start/\"ticket\":\"$id\"/\"ticket\":\"t-0000\"}"; do
  [[ "$other" != "$start" ]] || fail "the planted start is this check's own"
  printf '%s\n' "$other" >> "$log"
  gd speccheck "${TOK[@]}"; assert_eq 0 "$code" "speccheck after $other: $err"
  assert_eq "started finished started finished" "$(kinds)"
done
# a refusal between the start and the finish does not hide the start
printf '%s\n%s\n' "$start" "${start/gate.started/gate.rejected}" >> "$log"
gd speccheck "${TOK[@]}"; assert_eq "started finished started finished started finished" "$(kinds)"
printf '%s\n' "$before" > "$log"
# an evaluator has its own run-id: correcting an earlier run while a newer evaluator is running does not log that one's finish
evals() { cat "$CANON_HOME"/events/*.jsonl | grep -F "\"ticket\":\"$id\"" | grep -F '"role":"evaluator"' | grep -cF '"kind":"gate.finished"' || true; }
n="$(evals)"; [[ "$n" -ge 1 ]] || fail "no evaluator finish logged in section 5"
grep -qF "\"agent_id\":\"$old_eval\"" .claude/subagent-runs.jsonl || fail "the earlier evaluator run is not in the log"
printf '%s\n' "${start/\"role\":\"speccheck\"/\"role\":\"evaluator\"}" >> "$log"
"$SPRINT" subagent-log --agent-id "$old_eval" --agent-type evaluator --ticket "$id" "${TOK[@]}" >/dev/null || fail "correcting the earlier evaluator run failed"
assert_eq "$n" "$(evals)"
printf '%s\n' "$before" > "$log"
# no activity log (a new CANON_HOME): a correction is not a new run
export CANON_HOME="$W/no-log"; gd speccheck "${TOK[@]}"; assert_eq 0 "$code" "speccheck with no log: $err"
assert_eq "" "$(event_line gate.finished "$id")"; export CANON_HOME="$W/canon-home"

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
sed -i.bak -e 's/^Model: .*/Model: sonnet/' -e 's/^Act On: none$/Act On: the guard is untested, plan.md:1/' "$t/review-notes.md"; rm -f "$t/review-notes.md.bak"
gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "NO review: $err"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" '"outcome":"fail"'
assert_eq "| reviewer | ran | verdict: NO — the guard is untested (model: sonnet) |" "$(row reviewer)"

# 8. the close checklist leaves the gates' steps to sprint close (t-ca5c; t-2756 folded them into gate-done, which close runs)
cl="$ROOT/skills/sprint/reference/complete-checklist.md"
assert_grep 'sprint close <id>' "$cl"
! grep -q -- 'gate-done <id> \(reviewer\|evaluator\)`' "$cl" || fail "complete-checklist tells the agent to run gate-done, which sprint close runs"
! grep -q -- 'gate-done <id> [a-z]* --tokens' "$cl" || fail "complete-checklist tells the agent to type the usage flags"
! grep -q -- '--role reviewer\|--role evaluator\|check-review-notes <id>\|eval-verdict <id>' "$cl" || fail "complete-checklist still names a step gate-done runs: $(grep -n -- '--role reviewer\|--role evaluator\|check-review-notes <id>\|eval-verdict <id>' "$cl")"
assert_grep 'sprint gate-done <id> speccheck' "$ROOT/skills/sprint/reference/start-checklist.md"

# 9. t-2f0b: usage is read from the gate's own transcript (a fixture tree under a pinned CLAUDE_CONFIG_DIR, never the real ~/.claude)
CFG="$W/claude"; TXD="$CFG/projects/p/s/subagents"; mkdir -p "$TXD"
tx() {   # $1 = agent type, $2 = protocol file, $3 = text the transcript must hold (a run-id), $4 = file stem, $5 = more text it holds (a verdict line): 1052 tokens, 1 tool use, 90 s
  printf '{"agentType":"%s"}\n' "$1" > "$TXD/$4.meta.json"
  {
    printf '{"type":"attachment","timestamp":"2026-12-16T08:00:00.000Z"}\n'
    printf '{"type":"user","timestamp":"2026-12-16T10:00:00.000Z","message":{"role":"user","content":"Follow %s for %s %s %s"}}\n' "$2" "$id" "$3" "${5:-}"
    printf '{"type":"assistant","timestamp":"2026-12-16T10:00:30.000Z","message":{"id":"m1","content":[{"type":"tool_use","id":"u1","name":"Bash"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":0,"output_tokens":5}}}\n'
    printf '{"type":"assistant","timestamp":"2026-12-16T10:01:30.000Z","message":{"id":"m2","content":[{"type":"tool_use","id":"u2","name":"SubagentHandback"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":900,"output_tokens":50}}}\n'
  } > "$TXD/$4.jsonl"
}
last() { tail -1 .claude/subagent-runs.jsonl; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "unexpected '$2' in: $1"; }
cc_on() { export CLAUDECODE=1 CLAUDE_CONFIG_DIR="$CFG"; }; cc_off() { unset CLAUDECODE CLAUDE_CONFIG_DIR; }

# 9a. no flags: the row carries the transcript's figures, source transcript; the transcript is named
tx canon-reviewer reference/review.md "" agent-r1
gp reviewer; review "Derived."
cc_on; gd reviewer; cc_off; assert_eq 0 "$code" "derived: $err"
assert_contains "$out" "usage from $TXD/agent-r1.jsonl: 1052 tokens, 1 tool uses, 1.5 min"
assert_contains "$(last)" '"tokens":1052,"minutes":1.5,"tool_uses":1,'; assert_contains "$(last)" '"source":"transcript"'

# 9b. flags override figure by figure: logged typed, a warning for each figure that differs; a subset leaves the rest derived;
# running gate-done again corrects the row without comparing the snapshot a second time and keeps the outcome and model
cc_on; gd reviewer --tokens 60000 --tool-uses 25 --minutes 5; cc_off; assert_eq 0 "$code" "typed: $err"
assert_contains "$out" "post already passed"
assert_contains "$out" "--tokens 60000 differs from the transcript's 1052"; assert_contains "$out" "--tool-uses 25 differs from the transcript's 1"
assert_contains "$out" "--minutes 5 differs from the transcript's 1.5"
assert_contains "$(last)" '"tokens":60000,"minutes":5,"tool_uses":25,'; assert_contains "$(last)" '"outcome":"pass","model":"sonnet","source":"typed"'
cc_on; gd reviewer --tokens 1052; cc_off; assert_eq 0 "$code"
assert_not_contains "$out" "differs"
assert_contains "$(last)" '"tokens":1052,"minutes":1.5,"tool_uses":1,'; assert_contains "$(last)" '"source":"typed"'
assert_eq 1 "$(grep -c "\"agent_id\":\"reviewer-$id\"" .claude/subagent-runs.jsonl)"   # one row per gate: corrected in place
cc_on; gd reviewer --minutes 2; cc_off; assert_not_contains "$out" "differs"   # 1.5 and 2 are within a minute

# 9c. a gate's own write to the log after a NEW snapshot is still refused (the re-run skip never carries over)
gp reviewer; review "Fresh snapshot."; echo '{"agent_id":"stray"}' >> .claude/subagent-runs.jsonl
r0="$(runs)"; cc_on; gd reviewer; cc_off; assert_eq 1 "$code"; assert_contains "$err$out" "subagent-runs.jsonl"
assert_eq "$r0" "$(runs)"

# 9d. no transcript and no flags: the row has no figures, the reason is said, nothing refuses
rm -f "$TXD"/*; gp reviewer; review "No record."
cc_on; gd reviewer; cc_off; assert_eq 0 "$code" "no record: $err"
assert_contains "$out" "no usage logged for the reviewer: no reviewer transcript for $id"
assert_not_contains "$(last)" '"tokens"'; assert_not_contains "$(last)" '"source"'
cc_off; gp reviewer; review "Not Claude Code."; gd reviewer; assert_eq 0 "$code"; assert_contains "$out" "no usage logged for the reviewer: not running under Claude Code"

# 9e. evaluator: the transcript is the one holding the run-id; no figures leaves the row note without minutes; a re-run whose run-id and file time disagree refuses
# t-9588: the graded commit is one behind HEAD (only a ticket file since), so gate.finding's head can only come from graded-head
graded="$(git rev-parse HEAD)"; git commit -q --allow-empty -m "late ticket doc"
gp evaluator; now="$(date +%s)"; rid="$now-777"
tx canon-evaluator reference/eval.md "evaluator-run-id: 1-1" agent-other
tx canon-evaluator reference/eval.md "evaluator-run-id: $rid" agent-e1 "pass: derived"
# t-9cc4: the full model ids that run used; Claude Code's own `<synthetic>` line is not one
printf '{"type":"assistant","message":{"id":"m3","model":"claude-sonnet-5-6"}}\n{"type":"assistant","message":{"id":"m4","model":"<synthetic>"}}\n' >> "$TXD/agent-e1.jsonl"
printf 'evaluator-run-id: %s\ngraded-head: %s\nModel: sonnet (Admin Evaluator default, claude)\n\n## Findings\n1. a gap [class: missing-test]\n\n## Verdict\npass: derived\n' "$rid" "$graded" > "$t/eval-report.md"
# t-87bd (C8), t-9f75: gate-done hands subagent-log the transcript it found, and the stored gate.finished event names that run's agent type and
# carries the usage source and tokens; the board drops an event whose field its schema lacks, so the stored event is what is read, plus emit-errors.log
mkdir -p "$CANON_HOME/events"; cc_on; gd evaluator; cc_off; assert_eq 0 "$code" "evaluator derived: $err"
assert_contains "$out" "usage from $TXD/agent-e1.jsonl"; assert_contains "$(row eval)" "; 1.5m)"
assert_contains "$(event_line gate.finding "$id")" "\"head\":\"$graded\""
ev="$(event_line gate.finished "$id")"; assert_contains "$ev" '"agent":"canon-evaluator"'; assert_contains "$ev" '"usage":"transcript"'; assert_contains "$ev" '"tokens"'
assert_contains "$ev" '"model":"sonnet","model_id":"claude-sonnet-5-6"'
rev="$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"gate.finished"' | grep -F '"role":"reviewer"' | tail -1)"
[[ -n "$rev" ]] || fail "t-9cc4: no reviewer gate.finished to read"; assert_not_contains "$rev" model_id   # its run had no transcript
assert_not_contains "$(cat "$CANON_HOME/events/emit-errors.log" 2>/dev/null)" 'gate.finished'
r0="$(runs)"; printf 'evaluator-run-id: %s-777\ngraded-head: %s\nModel: sonnet\n\n## Verdict\npass: derived\n' "$(( now - 500 ))" "$(git rev-parse HEAD)" > "$t/eval-report.md"
cc_on; gd evaluator; cc_off; assert_eq 1 "$code"; assert_contains "$err" "over 400 s"; assert_eq "$r0" "$(runs)"
# t-e201 (C1): handed back over an hour ago, its transcript last written then: gate-done logs it, transcript check and usage included
gp evaluator; now="$(date +%s)"; r0="$(runs)"; tx canon-evaluator reference/eval.md "evaluator-run-id: $(( now - 4054 ))-123" agent-late "pass: every criterion met"
ems "$(( now - 4054 ))" "$(( now - 4034 ))" "$(( now - 4654 ))"; at "$TXD/agent-late.jsonl" "$(( now - 4034 ))"
cc_on; gd evaluator; cc_off; assert_eq 0 "$code" "late under Claude Code: $out$err"; assert_eq "$(( r0 + 1 ))" "$(runs)"
[[ -n "$(late_note)" ]] || fail "no late note: $out"; assert_contains "$out" "usage from $TXD/agent-late.jsonl"; assert_contains "$(row eval)" "pass — every criterion met"
# t-87bd: no transcript at all backs the report: refused at hand-back, with the cause and the next step, before anything is logged
rm -f "$TXD"/*; gp evaluator; now="$(date +%s)"
printf 'evaluator-run-id: %s-8\ngraded-head: %s\nModel: sonnet (Admin Evaluator default, claude)\n\n## Verdict\npass: no record\n' "$now" "$(git rev-parse HEAD)" > "$t/eval-report.md"
r0="$(runs)"; before="$(row eval)"
cc_on; gd evaluator; cc_off; assert_eq 1 "$code" "a report no transcript backs was accepted"
assert_contains "$out" "no canon-evaluator transcript backs evaluator-run-id '$now-8'"
assert_contains "$out" "Likely cause: no evaluator run for $id"; assert_contains "$out" "Next: sprint gate-prompt $id evaluator"
assert_eq "$r0" "$(runs)"; assert_eq "$before" "$(row eval)"

# 9f. (c) a short, ambiguous or missing graded-head is refused at hand-back with the close's message, before anything is logged
head="$(git rev-parse HEAD)"; r0="$(runs)"; before="$(row eval)"
for gh in "graded-head: ${head:0:7}" "graded-head: ${head:0:8}" "graded-head: $head"$'\n'"graded-head: ${head:0:39}$([[ "${head:39:1}" == 0 ]] && echo 1 || echo 0)" ""; do   # a second value that differs from the real one (a hash ending in 0 made it equal: 1 run in 16)
  gp evaluator; now="$(date +%s)"
  printf 'evaluator-run-id: %s-9\n%s\nModel: sonnet\n\n## Verdict\npass: x\n' "$now" "$gh" > "$t/eval-report.md"
  gd evaluator "${TOK[@]}"; assert_eq 1 "$code" "graded-head '$gh' was accepted"
  assert_contains "$out" "cannot close: eval-report.md"
  assert_eq "$r0" "$(runs)"; assert_eq "$before" "$(row eval)"
done

# 9g. t-87bd (C4, C5): the close's transcript check at hand-back: a report is backed by a run holding its run-id, the ticket id and every verdict
# line. Each cause names itself and the one next step; nothing is logged or written on a refusal; `sprint eval-report check` runs the same checks.
er() { set +e; out="$("$SPRINT" eval-report "$@" 2>"$W/err")"; code=$?; err="$(cat "$W/err")"; set -e; }
hand() {   # $1 = run-id epoch, $2 = graded-head line; a report whose verdict is `pass: derived`
  printf 'evaluator-run-id: %s-5\n%s\nModel: sonnet (Admin Evaluator default, claude)\n\n## Verdict\npass: derived\n' "$1" "$2" > "$t/eval-report.md"
}
refused() {   # $1 = text the refusal must hold; nothing logged, no row
  cc_on; gd evaluator; cc_off; assert_eq 1 "$code" "gate-done accepted: $out$err"
  assert_contains "$out$err" "$1"; assert_eq "$r0" "$(runs)"; assert_eq "$before" "$(row eval)"
}
head="$(git rev-parse HEAD)"; r0="$(runs)"; before="$(row eval)"
rm -f "$TXD"/*; gp evaluator; now="$(date +%s)"; hand "$now" "graded-head: $head"
tx canon-evaluator reference/eval.md "evaluator-run-id: 1-1" agent-g1 "pass: derived"   # (b) a run for this ticket, its run-id never printed
refused "Likely cause: an evaluator ran for $id, but the run-id never appears"; assert_contains "$out" "Next: sprint gate-prompt $id evaluator"
cc_on; er check "$id"; cc_off; assert_eq 1 "$code"; assert_contains "$out" "Likely cause: an evaluator ran for $id"
tx canon-evaluator reference/eval.md "evaluator-run-id: $now-5" agent-g1 "pass: something else"   # (c) the run-id, not the verdict line
refused "Likely cause: the evaluator's run holds the run-id but not every verdict line"
tx canon-evaluator reference/eval.md "evaluator-run-id: $now-5" agent-g1 "pass: derived"   # backed: passes, logs
cc_on; er check "$id"; cc_off; assert_eq 0 "$code" "$out$err"; assert_eq "eval-report check: ok" "$out"
cc_on; gd evaluator; cc_off; assert_eq 0 "$code" "$out$err"; assert_eq "$(( r0 + 1 ))" "$(runs)"
# the order: the run-id time checks first, the transcript check before the graded-head check
rm -f "$TXD"/*; r0="$(runs)"; before="$(row eval)"; gp evaluator
hand "$(( now - 410 ))" "graded-head: $head"; refused "over 400 s"; assert_not_contains "$out$err" "Likely cause"
hand "$(date +%s)" "graded-head: ${head:0:7}"; refused "Likely cause: no evaluator run for $id"; assert_not_contains "$out$err" "graded-head"
# Copilot's relay copies the report from the session record, so gate-done keeps only the graded-head check there
rm -f "$TXD"/*; hand "$(date +%s)" "graded-head: ${head:0:7}"; gp evaluator; hand "$(date +%s)" "graded-head: ${head:0:7}"
export COPILOT_CLI=1; gd evaluator; unset COPILOT_CLI; assert_eq 1 "$code"; assert_contains "$out$err" "is not a full commit hash"

# 9h. t-87bd (C2): `sprint eval-report show` prints the report and names what the close would not parse; it writes nothing
good() { printf 'evaluator-run-id: 1765000000-5\ngraded-head: %s\nModel: sonnet\n\n## Verdict\npass: ok\n' "$head" > "$t/eval-report.md"; }
listing="$(ls -A "$t")"
good; sum="$(cksum < "$t/eval-report.md")"; er show "$id"; assert_eq 0 "$code" "$err"; assert_eq "$(cat "$t/eval-report.md")" "$out"
assert_eq "$sum" "$(cksum < "$t/eval-report.md")"; assert_eq "$listing" "$(ls -A "$t")"
good; sed -i.bak '2s/.*/graded-head: abc1234/' "$t/eval-report.md"; rm -f "$t/eval-report.md.bak"
er show "$id"; assert_eq 1 "$code"; assert_contains "$out" "graded-head: abc1234"; assert_contains "$err" "graded-head 'abc1234' is not a full 40-character"
good; { echo; cat "$t/eval-report.md"; } > "$W/x" && mv "$W/x" "$t/eval-report.md"; er show "$id"; assert_eq 1 "$code"; assert_contains "$err" "line 1 must be"
good; grep -v '^Model:' "$t/eval-report.md" > "$W/x" && mv "$W/x" "$t/eval-report.md"; er show "$id"; assert_eq 1 "$code"; assert_contains "$err" "no Model: line"
good; printf 'fail: also\n' >> "$t/eval-report.md"; er show "$id"; assert_eq 1 "$code"; assert_contains "$err" "2 verdict lines"
good; printf 'evaluator-run-id: 1765000000-5\ngraded-head: %s\nModel: m\n\n## Verdict\npass: second\n' "$head" > "$t/eval-report-2.md"
er show "$id" --second; assert_eq 0 "$code" "$err"; assert_contains "$out" "pass: second"
rm -f "$t/eval-report-2.md"; er show "$id" --second; assert_eq 1 "$code"; assert_contains "$err" "eval-report: no "; assert_contains "$err" "/$t/eval-report-2.md"
er show "$id" --bogus; assert_eq 1 "$code"; assert_contains "$err" "Usage: sprint eval-report"
assert_eq "$listing" "$(ls -A "$t")"

# 9i. t-836a (C3): a report's Model line must name what gate-prompt dispatched; a refusal logs the role's reason and writes nothing
rejected() { cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"gate.rejected"' | grep -F "\"ticket\":\"$id\"" | grep -cF "\"reason\":\"$1\"" || true; }
state() { cat .claude/subagent-runs.jsonl "$t/acceptance.md"; ls "$t"/gate-done.* 2>/dev/null || true; }
rn() { review "ok"; printf '%s\n' "$1" > "$W/m"; awk -v f="$W/m" 'BEGIN { getline m < f } /^Model:/ { print m; next } { print }' "$t/review-notes.md" > "$W/rn"; cat "$W/rn" > "$t/review-notes.md"; }
spec() { printf '# Spec check: %s\n%s\n\n## Verdict\nREADY — fine\n' "$id" "$1" > "$t/spec-review.md"; }
ev() { printf 'evaluator-run-id: %s-11\ngraded-head: %s\n%s\n\n## Verdict\npass: m\n' "$(date +%s)" "$(git rev-parse HEAD)" "$1" > "$t/eval-report.md"; }
rm -f "$TXD"/*
rm -f "$t/gate-model.reviewer"; "$SPRINT" gate-prompt "$id" reviewer --check >/dev/null 2>&1 || true
[[ ! -e "$t/gate-model.reviewer" ]] || fail "gate-prompt --check recorded a model"
gp reviewer; assert_grep '^sonnet' "$t/gate-model.reviewer"
for role in reviewer evaluator speccheck; do
  case "$role" in reviewer) w=rn reason=review_model; gp reviewer ;; evaluator) w=ev reason=report_model; gp evaluator ;; speccheck) w=spec reason=report_model; "$SPRINT" gate-prompt "$id" speccheck --again >/dev/null 2>&1 || fail "gate-prompt speccheck" ;; esac
  for bad in 'Model: haiku (x)' 'Model:' 'Model:   ' 'No such line' "Model: sonnet$(printf '\302\240')x" "Model: %s$(printf '\033')[31m$(head -c 10000 /dev/zero | tr '\0' a)"; do
    "$w" "$bad"; before="$(state)"; n="$(rejected "$reason")"
    gd "$role" "${TOK[@]}"; assert_eq 1 "$code" "$role accepted Model line '${bad:0:40}': $out"
    assert_contains "$err" "cannot accept the $role's report"; assert_contains "$err" "Next: sprint gate-prompt $id $role"
    assert_eq "$before" "$(state)" "$role: a refused gate-done wrote something"
    assert_eq "$(( n + 1 ))" "$(rejected "$reason")" "$role: no gate.rejected $reason"
    [[ "$err" != *$'\033'* && ${#err} -lt 1000 ]] || fail "$role: report text reached the terminal uncleaned"
  done
  want="$(awk '{ print $1; exit }' "$t/gate-model.$role")"
  "$w" "Model: $want"$'\r'; gd "$role" "${TOK[@]}"; assert_eq 0 "$code" "$role with the dispatched model (CRLF): $err"
done
# a pick changed after the dispatch does not refuse; no record is said and goes on
gp reviewer; sed -i.bak 's/^Tier: high-risk.*/& | Gate model: haiku/' "$t/plan.md"; rm -f "$t/plan.md.bak"
rn 'Model: sonnet'; gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "a changed pick refused the dispatched model: $err"
sed -i.bak 's/ | Gate model: haiku//' "$t/plan.md"; rm -f "$t/plan.md.bak"
gp reviewer; rm -f "$t/gate-model.reviewer"; rn 'Model: anything'
gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "$err"; assert_contains "$out" "Model line is not checked"
# Gate model: session takes any model id, never the placeholder
sed -i.bak 's/^Tier: high-risk.*/& | Gate model: session/' "$t/plan.md"; rm -f "$t/plan.md.bak"
gp reviewer; assert_grep '^<your' "$t/gate-model.reviewer"
rn 'Model: <your model id> (Gate model override — session)'; gd reviewer "${TOK[@]}"; assert_eq 1 "$code" "the placeholder was accepted"
rn 'Model: claude-x-1 (Gate model override — session)'; gd reviewer "${TOK[@]}"; assert_eq 0 "$code" "$err"
sed -i.bak 's/ | Gate model: session//' "$t/plan.md"; rm -f "$t/plan.md.bak"
# a refusal leaves another ticket's files as they were
mkdir -p .tickets/t-zzzz; echo '# other' > .tickets/t-zzzz/acceptance.md; other="$(find .tickets/t-zzzz -type f -exec cksum {} +)"
gp reviewer; rn 'Model: nope'; gd reviewer "${TOK[@]}"; assert_eq 1 "$code"
assert_eq "$other" "$(find .tickets/t-zzzz -type f -exec cksum {} +)"; rm -rf .tickets/t-zzzz
# a rule id nothing checks refuses and names it, never a pass
bogus="$W/bogus"; copy_canon_tree "$bogus"
sed -i.bak 's/^    verifies: report.model$/    verifies: report.model,no.such/' "$bogus/skills/sprint/pipeline.yaml"
gp reviewer; review "ok"; sed -i.bak "s/^Model: .*/Model: $(awk '{ print $1; exit }' "$t/gate-model.reviewer")/" "$t/review-notes.md"; rm -f "$t/review-notes.md.bak"
before="$(state)"; set +e; out="$("$bogus/tools/sprint" gate-done "$id" reviewer "${TOK[@]}" 2>&1)"; code=$?; set -e
assert_eq 1 "$code" "an unchecked rule id passed: $out"; assert_contains "$out" "names the rule 'no.such', which nothing checks"; assert_eq "$before" "$(state)"
rm -rf "$bogus"
# eval-report check does not run the rule
gp evaluator; ev 'Model: haiku'; er check "$id"; assert_eq 0 "$code" "eval-report check compared the model: $out$err"

# 9j. t-836a (C4): a graded commit that is not HEAD or an ancestor is refused at hand-back, also when its tree is the same
side="$(git commit-tree 'HEAD^{tree}' -p HEAD -m side)"
gp evaluator; now="$(date +%s)"; printf 'evaluator-run-id: %s-12\ngraded-head: %s\nModel: sonnet\n\n## Verdict\npass: x\n' "$now" "$side" > "$t/eval-report.md"
before="$(state)"; n="$(rejected graded_head_stale)"
gd evaluator "${TOK[@]}"; assert_eq 1 "$code" "a sibling commit was accepted"
assert_contains "$out$err" "graded-head ${side:0:7} is not HEAD or an ancestor"; assert_contains "$out$err" "Next: sprint gate-prompt $id evaluator"
assert_eq "$before" "$(state)"; assert_eq "$(( n + 1 ))" "$(rejected graded_head_stale)"
er check "$id"; assert_eq 1 "$code"; assert_contains "$out$err" "is not HEAD or an ancestor"

# an ancestor of HEAD passes: a commit that changes nothing came after the grading
graded="$(git rev-parse HEAD)"; git commit -q --allow-empty -m after
gp evaluator; printf 'evaluator-run-id: %s-13\ngraded-head: %s\nModel: sonnet\n\n## Verdict\npass: x\n' "$(date +%s)" "$graded" > "$t/eval-report.md"
er check "$id"; assert_eq 0 "$code" "an ancestor of HEAD was refused: $out$err"

# 9k. t-836a (C5): a row with no reason is not written, alone or beside a good one, whatever the gate's name
before="$(cat "$t/acceptance.md")"; n="$(cat "$CANON_HOME"/events/*.jsonl | grep -cF '"kind":"wrapup.gate_finished"')"
for bad in "" "   " "$(printf '\302\240')" "-" "—" " - " "$(printf '\342\200\203')" "$(printf '\343\200\200')" "$(printf '\342\200\213')" "$(printf '\302\205')" "$(printf '\341\232\200')" "$(printf '\342\200\250')" "$(printf '\342\200\215')" "$(printf '\357\273\277')"; do
  for st in ran skipped; do
    for g in doc-audit reviewer eval; do
      set +e; out="$("$SPRINT" wrapup-row "$id" skill-eval ran "fine" "$g" "$st" "$bad" 2>&1)"; code=$?; set -e
      assert_eq 1 "$code" "empty reason '$bad' was written for $g"
      assert_contains "$out" "the $g row needs a reason"; assert_contains "$out" "sprint wrapup-row $id $g $st \"<reason>\""
    done
  done
done
set +e; out="$("$SPRINT" wrapup-row "$id" doc-audit ran "-" 2>&1)"; code=$?; set -e; assert_eq 1 "$code" "one empty row alone was written"
# the same under a C locale, where [[:space:]] knows ASCII only
for bad in "$(printf '\342\200\203')" "$(printf '\342\200\257')" "—"; do
  set +e; out="$(LC_ALL=C "$SPRINT" wrapup-row "$id" doc-audit ran "$bad" 2>&1)"; code=$?; set -e
  assert_eq 1 "$code" "blank reason '$bad' was written under LC_ALL=C"
done
assert_eq "$before" "$(cat "$t/acceptance.md")"; assert_eq "$n" "$(cat "$CANON_HOME"/events/*.jsonl | grep -cF '"kind":"wrapup.gate_finished"')"

# 10. t-e201 (C5): a folder without git records no snapshot, so the age rule holds beside the E-to-M check
nogit="$W/nogit"; mkdir "$nogit"; cd "$nogit"
id="$("$SPRINT" start "No git" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$id"
eval_report() { printf 'evaluator-run-id: %s-123\ngraded-head: none\nModel: sonnet\n\n## Verdict\npass: every criterion met\n' "$1" > "$t/eval-report.md"; }
now="$(date +%s)"; r0="$(runs)"; before="$(row eval)"
ems "$(( now - 500 ))" "$(( now - 480 ))"; no_log "s old (over 400 s) and no evaluator dispatch time is recorded"
ems "$(( now + 63072000 ))" "$now"; no_log "differ by 63072000 s"
ems "$(( now - 200 ))" "$(( now - 180 ))"; gd evaluator "${TOK[@]}"; assert_eq 0 "$code" "no git, 200 s old: $err"
assert_contains "$(tail -1 .claude/subagent-runs.jsonl)" "\"$(( now - 200 ))-123\""
[[ ! -e "$t/gate-snapshot.txt" ]] || fail "a snapshot without git"
cd "$project"

echo "sprint-gate-done: ok (usage, reviewer row, snapshot stop, malformed notes stop, evaluator run-id times before logging, speccheck, multi-row wrapup-row, usage from the transcript, graded-head at hand-back, transcript check at hand-back, eval-report show)"
