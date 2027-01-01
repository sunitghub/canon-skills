#!/usr/bin/env bash
# sprint-close — t-ca5c: `sprint close <id>` runs every close step canon can and stops at the one a model or a person owns.
# Protects the shipped `sprint close` command (complete-checklist.md) and, through it, the close gate's rows and boxes: the
# calls a clean close takes, what it may skip or tick on its own, that a failed step records nothing, and that `sprint
# complete` still decides.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
export CANON_GATE_SCOPE_DIR="$W/registry" CANON_HOME="$W/canon-home"
cleanup() {
  local f d
  for f in "$CANON_GATE_SCOPE_DIR"/*; do
    [[ -f "$f" ]] || continue
    d="$(sed -n 's/^dir=//p' "$f")"; [[ "$d" == /*/* ]] && rm -rf "$d"
  done
  rm -rf "$W"
  [[ -n "$DONE" ]] || exit 1   # bash 3.2 can reach this trap with status 0 after a set -u crash
}
DONE=""
trap cleanup EXIT
unset COCKPIT_AGENT COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR

# new_project <name> — a committed project with an origin/main to diff against, its own test command and a clean shell file
new_project() {
  local p="$W/$1"
  mkdir -p "$p/scripts"; cd "$p"
  git init -q; git symbolic-ref HEAD refs/heads/main
  printf '.tickets/\n.claude/\nHANDOFF.md\n' > .gitignore
  printf '#!/usr/bin/env bash\nexit 0\n' > scripts/test.sh; chmod +x scripts/test.sh
  echo "# demo" > README.md
  git add -A; git commit -q -m init; git update-ref refs/remotes/origin/main HEAD
}

# new_ticket <tier> — an approved, confirmed sprint with a committed build (a shell file and a README line); sets id and t
new_ticket() {
  id="$("$SPRINT" start "Close $1 $RANDOM" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$id"
  printf '# Plan\n\n## Sign-off\nTier: %s | Risk: x\n\n- [ ] Plan approved\n\n## Approach\nx\n' "$1" > "$t/plan.md"; pin_plan "$t/plan.md"
  printf '# Acceptance\n\n## Criteria\n- [ ] C1. the thing works\n\n## Test Plan\n- [ ] C1: `bash scripts/test.sh` (protects the close)\n\n## QA\n- [ ] Tested locally\n' > "$t/acceptance.md"
  spec_verdict "$t"
  printf '#!/usr/bin/env bash\necho %s\n' "$id" > "app-$id.sh"; echo "line $id" >> README.md
  git add -A; git commit -q -m "build $id"
  "$SPRINT" confirm-close "$id" >/dev/null
}

cl() { set +e; out="$("$SPRINT" close "$id" "$@" 2>&1)"; code=$?; set -e; calls=$((calls + 1)); }
row() { grep -F "| $1 |" "$t/acceptance.md" || true; }
rows() { local g; ROWS=(); for g in "$@"; do ROWS+=(--row "$g" ran "checked by the fixture"); done; }
rows_listed() { local -a g; IFS=, read -r -a g <<< "$1"; rows "${g[@]}"; }
# the checks named by the last stop, from its `Then:` line
listed() { sed -n 's/^Then: sprint close [^ ]* //p' <<< "$out" | grep -oE -- '--row [a-z-]+' | awk '{print $2}' | paste -sd, -; }

eval_report() {   # <pass|fail> — the fixture evaluator: its report, after the dispatch's snapshot
  local v="$1" m=sonnet
  [[ ! -f "$t/gate-model.evaluator" ]] || m="$(awk '{ print $1; exit }' "$t/gate-model.evaluator")"   # a gate copies the dispatched Model line
  printf 'evaluator-run-id: %s-%s\ngraded-head: %s\nModel: %s (Admin Evaluator default, claude)\n\n# Eval Report\n\n## Criteria\n| Criterion | Status | Evidence |\n|---|---|---|\n| C1: the thing works | %s | x |\n\n## Test Plan\n| Item | Status | Notes |\n|---|---|---|\n| C1: `bash scripts/test.sh` (protects the close) | %s | x |\n\n## Verdict\n%s: fixture\n' \
    "$(date +%s)" "$RANDOM" "$(git rev-parse HEAD)" "$m" "$v" "$v" "$v" > "$t/eval-report.md"
}
review() {   # [YES|NO]
  local act=none; [[ "${1:-YES}" == YES ]] || act="README.md:1 is wrong"
  cat > "$t/review-notes.md" <<EOF
# Review Notes
Model: sonnet (Admin Reviewer default, claude)
Changed files: README.md
## Findings
Scope creep: none — checked plan.md vs diff, plan.md:1
Visual regression: none — checked no UI files changed, plan.md:1
Dead code: none — checked no code orphaned, plan.md:1
Unnecessary complexity: none — checked one file, plan.md:1
Standards violations: none — checked efficiency.md, plan.md:1
## Triage
Act On: $act
Consider: none
Noted: none
Dismissed: none
## Verdict
${1:-YES}
fine
EOF
}
finish_record() {   # what the summary stop asks of the model
  sed -i.bak 's/^Why: .*$/Why: as planned./' "$t/summary.md"
  sed -i.bak 's/^- \[ \] Tested locally$/- [x] Tested locally/' "$t/acceptance.md"
  rm -f "$t/summary.md.bak" "$t/acceptance.md.bak"
}

# 1. a normal-tier close with no findings: four calls, nothing run by hand
new_project normal; new_ticket normal; calls=0
cl; assert_eq 0 "$code" "call 1: $out"
assert_eq "code-simplifier,code-reviewer,doc-audit,break-it,security-review,mutation-test" "$(listed)" "the checks stop: $out"
assert_contains "$out" "tools/doc-check:"
assert_contains "$(row skill-eval)" "no skill or gate agent changed"
rows_listed "$(listed)"
cl "${ROWS[@]}"; assert_eq 0 "$code" "call 2: $out"
assert_contains "$out" "dispatch the evaluator"; assert_contains "$out" "You are canon's binding evaluator for ticket $id"
assert_contains "$out" "gate-prompt: dispatch canon-evaluator"
# 1b. not reported yet: the same prompt, no new snapshot, nothing written; a provisional report is not a report
snap="$(cksum < "$t/gate-snapshot.txt")"; before="$(find "$t" -type f | sort | xargs cksum)"
cl; assert_eq 0 "$code"; assert_contains "$out" "has not reported a verdict"; assert_contains "$out" "You are canon's binding evaluator for ticket $id"
assert_eq "$snap" "$(cksum < "$t/gate-snapshot.txt")"; assert_eq "$before" "$(find "$t" -type f | sort | xargs cksum)"
cl --row code-reviewer ran late; assert_eq 1 "$code"; assert_contains "$out" "no row written"; assert_eq "$before" "$(find "$t" -type f | sort | xargs cksum)"
echo "evaluator-run-id: $(date +%s)-1" > "$t/eval-report.md"; cl; assert_contains "$out" "has not reported a verdict"
rm "$t/eval-report.md"
calls=2
eval_report pass
cl; assert_eq 0 "$code" "call 3: $out"
assert_contains "$out" "finish the record"; assert_contains "$out" "replace the Why line"; assert_contains "$out" "Tested locally"
assert_contains "$(row eval)" "pass — fixture"
assert_grep '^- \[x\] C1\. the thing works$' "$t/acceptance.md"
assert_grep '^- \[x\] C1: ' "$t/acceptance.md"
assert_grep '^- \[ \] Tested locally$' "$t/acceptance.md"   # never ticked by canon
assert_contains "$(cat "$t/summary.md")" '| C1. the thing works | delivered |'
assert_grep "skill-eval skipped" "$t/summary.md"
# 1c. the summary stays a stop until both are done
cl; calls=$((calls - 1)); assert_contains "$out" "finish the record"
finish_record
# 1e. the lock is held through sprint complete: a second run started from inside it (when complete logs its start) is refused
cat > "$W/nest-board" <<EOF
#!/usr/bin/env bash
if [[ " \$* " == *complete.started* && ! -e "$W/nested.out" ]]; then SPRINT_CHECK_BIN="$SPRINT_CHECK_BIN" "$SPRINT" close "$id" > "$W/nested.out" 2>&1; echo "rc=\$?" >> "$W/nested.out"; fi
exec "$SPRINT_CHECK_BIN" "\$@"
EOF
chmod +x "$W/nest-board"
real="$SPRINT_CHECK_BIN"; export SPRINT_CHECK_BIN="$W/nest-board"; cl; export SPRINT_CHECK_BIN="$real"
assert_eq 0 "$code" "call 4: $out"; assert_contains "$out" "Sprint completed: $id"; assert_eq 4 "$calls" "a clean normal close"
assert_contains "$(cat "$W/nested.out")" "another sprint close is running"; assert_contains "$(cat "$W/nested.out")" "rc=1"
[[ ! -e "$t/.close-lock" ]] || fail "the lock stayed after the close"

# 1d. the full-suite stamp is close's own step: a failing and a killed run each stop with no exit-0 log, and the next call stamps
new_project stamp; printf '#!/usr/bin/env bash\ncase "${CLOSE_SUITE:-}" in fail) exit 1 ;; kill) kill -TERM $$ ;; esac\n' > scripts/test.sh; git commit -q -am suite
git update-ref refs/remotes/origin/main HEAD; new_ticket normal
cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the evaluator"
rm -rf "$t/evidence/test-sh.log" .git/canon; eval_report pass   # no kept green run either (evidence.sh would reuse it)
for how in fail kill; do
  export CLOSE_SUITE="$how"; cl; unset CLOSE_SUITE
  [[ "$code" != 0 ]] || fail "a $how suite run closed: $out"
  assert_contains "$out" "the full-suite stamp failed"
  ! grep -qx 'exit 0' "$t/evidence/test-sh.log" 2>/dev/null || fail "a $how run left an exit-0 log"
  [[ ! -f "$t/summary.md" ]] || fail "close went past a $how suite run"
done
cl; assert_eq 0 "$code" "after the suite is back: $out"; assert_contains "$out" "stamping the full suite"; assert_contains "$out" "finish the record"
"$TKT" close "$id" --no-sprint >/dev/null

# 2. high-risk: six calls, security-review and the sweep only after the reviewer
new_project high; new_ticket high-risk; calls=0
cl; assert_eq 0 "$code" "high 1: $out"; assert_eq "code-simplifier,code-reviewer,doc-audit,break-it" "$(listed)" "$out"
first="$(listed)"
cl --row security-review ran early; assert_eq 1 "$code"; assert_contains "$out" "comes after the reviewer"; assert_eq "" "$(row security-review)"; calls=$((calls - 1))
rows_listed "$first"; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the reviewer"
review
cl; assert_eq 0 "$code" "high 3: $out"; assert_eq "security-review,mutation-test" "$(listed)" "$out"
assert_contains "$(row reviewer)" "verdict: YES"
rows security-review mutation-test; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the evaluator"
eval_report pass; cl; assert_contains "$out" "finish the record"
finish_record; cl; assert_contains "$out" "Sprint completed: $id"; assert_eq 6 "$calls" "a clean high-risk close"

# 2b. a reviewer NO stops once, naming its findings; the next call goes on
new_ticket high-risk
cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the reviewer"
review NO
cl; assert_eq 0 "$code" "reviewer NO: $out"; assert_contains "$out" "the reviewer said NO"; assert_contains "$out" "review-notes.md"
[[ "$out" != *"your checks"* ]] || fail "a reviewer NO did not stop: $out"
cl; assert_eq "security-review,mutation-test" "$(listed)" "$out"
"$TKT" close "$id" --no-sprint >/dev/null

# 3. no confirmed close: exit 1 with the question, nothing else done
new_project noyes; new_ticket normal
"$SPRINT" ask-close "$id" --no >/dev/null
cl; assert_eq 1 "$code"; assert_contains "$out" "Ready to close sprint"; [[ ! -e "$t/evidence" ]] || fail "a close with no yes stamped evidence"

# 4. --row refuses a gate's verdict, an unknown gate and empty evidence, writing nothing
"$SPRINT" confirm-close "$id" >/dev/null
cl; before="$(cat "$t/acceptance.md")"
for bad in "reviewer ran x" "eval ran x" "no-such ran x" "code-reviewer maybe x"; do
  set -- $bad; cl --row code-simplifier ran ok --row "$1" "$2" "$3"; assert_eq 1 "$code" "--row $bad: $out"
  assert_eq "$before" "$(cat "$t/acceptance.md")" "--row $bad wrote a row"
done
cl --row code-simplifier ran "  "; assert_eq 1 "$code"; assert_contains "$out" "needs its evidence"
assert_eq "$before" "$(cat "$t/acceptance.md")"

# 5. one close at a time: a live lock is named, a dead one is taken over
mkdir "$t/.close-lock"; echo "$$" > "$t/.close-lock/pid"
cl; assert_eq 1 "$code"; assert_contains "$out" "PID $$"; assert_eq "$before" "$(cat "$t/acceptance.md")"
true & dead=$!; wait "$dead"; echo "$dead" > "$t/.close-lock/pid"
cl; assert_eq 0 "$code" "a dead lock: $out"; [[ ! -e "$t/.close-lock" ]] || fail "the taken-over lock stayed"

# 6. a failed step exits non-zero, records nothing as passed, leaves another ticket alone, and the next call starts there
other=".tickets/t-zz99"; mkdir -p "$other"; echo keep > "$other/ticket.md"; osum="$(cksum < "$other/ticket.md")"
printf '#!/usr/bin/env bash\nif [ $x = 1 ]; then echo $y; fi\ncd /nowhere\n' > broken.sh; git add broken.sh; git commit -q -m broken
cl; assert_eq 1 "$code" "a red pre-gate: $out"; assert_contains "$out" "pre-gate-check failed"
! grep -qx 'exit 0' "$t/evidence/pre-gate.log" || fail "a red pre-gate left an exit-0 log"
assert_eq "$osum" "$(cksum < "$other/ticket.md")"; assert_eq "keep" "$(cat "$other/ticket.md")"
git rm -q broken.sh; git commit -q -m fixed
cl; assert_eq 0 "$code" "resumed after the fix: $out"
rows code-simplifier code-reviewer doc-audit break-it security-review mutation-test
printf '#!/usr/bin/env bash\nkill -TERM $$\n' > scripts/test.sh; git commit -q -am "killed suite"
cl "${ROWS[@]}"; assert_eq 1 "$code" "a killed test command: $out"; assert_contains "$out" "fast-evidence failed"
! grep -qx 'exit 0' "$t/evidence/test-sh.log" 2>/dev/null || fail "a killed run left an exit-0 log"
[[ "$out" != *"dispatch the evaluator"* ]] || fail "the evaluator was dispatched over a failed run"
printf '#!/usr/bin/env bash\nexit 0\n' > scripts/test.sh; git commit -q -am "suite back"
# 7. a fail, a fix and a new dispatch; the same report is counted once; a third run needs the person's words
eval_report fail
"$SPRINT" eval-verdict "$id" >/dev/null   # as a gate-done killed after the count and before the row would have
cl; assert_eq 0 "$code" "after a fail: $out"; assert_contains "$out" "did not pass"
assert_grep '^eval_fail_count: 1$' "$t/ticket.md"
cl; assert_contains "$out" "did not pass"; assert_grep '^eval_fail_count: 1$' "$t/ticket.md"
"$SPRINT" evidence stamp "$id" test-sh-fast -- true >/dev/null 2>&1
echo fix >> README.md; git commit -q -am fix
"$SPRINT" evidence stamp "$id" test-sh --clean-copy -- scripts/test.sh >/dev/null 2>&1
cl; assert_eq 0 "$code" "a stale fast log beside a fresh full suite: $out"; assert_contains "$out" "dispatch the evaluator"
[[ ! -f "$t/evidence/test-sh-fast.log" ]] && compgen -G "$t/evidence/history/test-sh-fast-*.log" >/dev/null || fail "the stale fast log was not moved to history"
printf '\n## Notes\nan account locks after 2 fails\n' >> "$t/acceptance.md"
cl --answer "too early"; assert_eq 1 "$code"; assert_contains "$out" "after two evaluator fails"
sleep 1; eval_report fail; cl; assert_contains "$out" "did not pass"; assert_grep '^eval_fail_count: 2$' "$t/ticket.md"
echo fix2 >> README.md; git commit -q -am fix2
cl; assert_contains "$out" "ask the person"; [[ "$out" != *"dispatch the evaluator"* ]] || fail "a third run went out unasked"
cl --answer "the criterion is right, run it"; assert_eq 0 "$code" "answered: $out"; assert_contains "$out" "dispatch the evaluator"
assert_grep "after 2 fails, the person answered: the criterion is right, run it" "$t/acceptance.md"
before="$(cat "$t/acceptance.md")"; cl --answer "while it runs"; assert_eq 1 "$code" "an answer with the evaluator out: $out"
assert_eq "$before" "$(cat "$t/acceptance.md")" "--answer wrote while a gate was out"

# 8. an existing summary.md is left as it is; a refusal from sprint complete reaches the caller
printf '# Summary\nmine\n' > "$t/summary.md"; sum="$(cksum < "$t/summary.md")"
sleep 1; eval_report pass; cl; assert_contains "$out" "finish the record"; assert_eq "$sum" "$(cksum < "$t/summary.md")"
sed -i.bak 's/^- \[ \] Tested locally$/- [x] Tested locally/' "$t/acceptance.md"
sed -i.bak 's/^x$/changed after approval/' "$t/plan.md"; rm -f "$t/plan.md.bak" "$t/acceptance.md.bak"
cl; [[ "$code" != 0 ]] || fail "close passed a plan changed after approval: $out"
assert_contains "$out" "sprint complete refused"; assert_contains "$out" "after approval"

# 8b. a second dispatch of the same gate is still a running gate: the old, recorded report does not stand in for it
new_project again; new_ticket normal; cl; rows_listed "$(listed)"; cl "${ROWS[@]}"
eval_report fail; cl; assert_contains "$out" "did not pass"; echo fix >> README.md; git commit -q -am fix
sleep 1; cl; assert_contains "$out" "dispatch the evaluator"
before="$(find "$t" -type f | sort | xargs cksum)"
cl; assert_contains "$out" "has not reported a verdict"; assert_eq "$before" "$(find "$t" -type f | sort | xargs cksum)"
cl --row code-reviewer ran late; assert_contains "$out" "no row written"
# 8c. t-3208: a commit after the dispatch stops at the snapshot comparison: the person sees it first, the recovery record stays
eval_report pass; echo late >> README.md; git commit -q -am late
snap="$(cksum < "$t/gate-snapshot.txt")"
cl; assert_eq 1 "$code" "a changed tree: $out"; assert_contains "$out" "gate-done evaluator failed"
assert_contains "$out" "show this to the person, with the recovery hash; only after they say so remove $PWD/$t/eval-report.md and $PWD/$t/gate-snapshot.txt"
[[ "$out" != *"To dispatch the evaluator again instead"* ]] || fail "a changed tree still offers to remove the snapshot at once: $out"
assert_eq "$snap" "$(cksum < "$t/gate-snapshot.txt")"
rm "$t/eval-report.md" "$t/gate-snapshot.txt"
cl; assert_eq 0 "$code" "re-dispatch: $out"; assert_contains "$out" "dispatch the evaluator"
# 8d. a report refused after the comparison passed (a stale graded-head, tree unchanged) names the way to dispatch again
sleep 1; eval_report pass
sed -i.bak "s/^graded-head: .*/graded-head: $(git rev-parse HEAD~1)/" "$t/eval-report.md"; rm "$t/eval-report.md.bak"
cl; assert_eq 1 "$code" "a stale graded-head: $out"; assert_contains "$out" "To dispatch the evaluator again instead"
[[ "$out" != *"only after they say so"* ]] || fail "a passed comparison asks for the person: $out"
rm "$t/eval-report.md" "$t/gate-snapshot.txt"
cl; assert_eq 0 "$code" "re-dispatch: $out"; assert_contains "$out" "dispatch the evaluator"; [[ -f "$t/gate-snapshot.txt" ]] || fail "no new snapshot"
"$TKT" close "$id" --no-sprint >/dev/null

# 9. automatic skips: a docs-only change skips the simplifier; a failed scope command or an empty list records nothing
new_project skips; new_ticket normal
git update-ref refs/remotes/origin/main HEAD; echo more >> README.md; git commit -q -am docs
cl; assert_eq 0 "$code" "docs only: $out"
assert_contains "$(row code-simplifier)" "every changed file is *.md"; assert_contains "$(row mutation-test)" "no logic files changed"
assert_eq "code-reviewer,doc-audit,break-it,security-review" "$(listed)"
"$TKT" close "$id" --no-sprint >/dev/null
new_ticket normal; mkdir -p tools; printf '#!/usr/bin/env bash\nexit 3\n' > tools/skill-eval-scope.sh
git add tools; git commit -q -m scope
cl; assert_eq 1 "$code" "a failed scope command: $out"; assert_contains "$out" "skill-eval-scope.sh failed"; assert_eq "" "$(row skill-eval)"
git rm -q tools/skill-eval-scope.sh; git commit -q -m noscope; git update-ref refs/remotes/origin/main HEAD
cl; assert_eq 1 "$code" "an empty list: $out"; assert_contains "$out" "no file changed"; assert_eq "" "$(row code-simplifier)"

# 9b. code only: doc-audit is skipped and the simplifier is not; a node the project removed gets its row and summary line
new_project removed; mkdir -p canon-config; printf 'extends: balanced\noff: [break-it]\n' > canon-config/pipeline.yaml
git add canon-config; git commit -q -m pipeline; git update-ref refs/remotes/origin/main HEAD
new_ticket normal; git update-ref refs/remotes/origin/main HEAD; echo 'echo two' >> "app-$id.sh"; git commit -q -am code
cl; assert_eq 0 "$code" "code only: $out"
assert_contains "$(row doc-audit)" "no user-facing doc changed"; assert_contains "$(row break-it)" "removed in this project's pipeline"
assert_eq "code-simplifier,code-reviewer,security-review,mutation-test" "$(listed)" "$out"
rows_listed "$(listed)"; cl "${ROWS[@]}"; eval_report pass; cl; assert_contains "$out" "finish the record"
assert_grep '^Pipeline: removed break-it \(canon-config/pipeline.yaml\)$' "$t/summary.md"
finish_record; cl; assert_contains "$out" "Sprint completed: $id"

# 10. the ticks: by label, by whole text; no match, two matches, another grade, [manual] and QA are left
(
  eval "$(sed -n '/^_eval_rows()/,/^}/p' "$SPRINT")"
  wt_write_ok() { :; }; _docs_lock() { :; }; _docs_unlock() { :; }
  source "$TOOLS_DIR/close-lib.sh"
  CLOSE_TDIR="$W/tick"; mkdir -p "$CLOSE_TDIR"
  cat > "$CLOSE_TDIR/eval-report.md" <<'EOF'
## Criteria
| Criterion | Status |
|---|---|
| **C1**: shortened by the evaluator | pass |
| C2: two rows | pass |
| C2: two rows | pass |
| C3: graded partial | partial |
| C4: manual one | pass |
| Unlabelled criterion | pass |
| C6: on a phone | pass |
| S3 upload works | pass |
## Test Plan
| Item | Status |
|---|---|
| `a \| b` prints one line | pass |
| Tested locally | pass |
EOF
  cat > "$CLOSE_TDIR/acceptance.md" <<'EOF'
## Criteria
- [ ] C1. the full wording
- [ ] C2. two rows
- [ ] C3. partial
- [ ] C4. [manual] a person judges it
- [ ] C5. no row at all
- [ ] Unlabelled criterion
- [ ] C6. check on a phone [Manual]
- [ ] S3 bucket is encrypted
- [ ] C1.2 lockout
## Test Plan
- [ ] `a | b` prints one line
## QA
- [ ] Tested locally
EOF
  assert_eq 3 "$(_close_tick 0)"
  _close_tick 1 >/dev/null
  assert_eq '- [x] C1. the full wording
- [x] Unlabelled criterion
- [x] `a | b` prints one line' "$(grep '^- \[x\]' "$CLOSE_TDIR/acceptance.md")"
)

# 10b. the drafted summary keeps a criterion's pipe inside its cell; a project in a subfolder keeps doc-audit; .mjs is logic
# shellcheck disable=SC2034   # these set what the sourced functions read
(
  source "$TOOLS_DIR/close-lib.sh"
  wt_write_ok() { :; }; _close_events() { echo 0; }; _acceptance_section() { :; }
  CLOSE_ID="t-test"; CLOSE_TDIR="$W/sum"; mkdir -p "$CLOSE_TDIR"
  printf '## Criteria\n- [x] C1. ran|skipped is recorded\n' > "$CLOSE_TDIR/acceptance.md"
  _close_summary none >/dev/null
  assert_grep '^\| C1\. ran\\\|skipped is recorded \| delivered \|' "$CLOSE_TDIR/summary.md"
  git init -q "$W/nest"; mkdir -p "$W/nest/app"
  CLOSE_REPO="$W/nest"; CLOSE_ROOT="$W/nest/app"; SCRIPT_DIR="$TOOLS_DIR"; CLOSE_FACTS=()
  _close_changed() { printf 'app/README.md\napp/src/a.mjs\n'; }
  _close_kind_facts 1
  assert_contains "${CLOSE_FACTS[*]}" "user-docs=1"; assert_contains "${CLOSE_FACTS[*]}" "code=1"
)

# 11. Copilot CLI: the gate writes nothing; close copies its report from the session record (relay-report) and records it
new_project copilot; new_ticket normal
export COPILOT_CLI=1 COPILOT_HOME="$W/copilot-home"
cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the evaluator"
cl; assert_contains "$out" "has not reported a verdict"
mkdir -p "$COPILOT_HOME/session-state/s1"
eval_report pass; body="$(cat "$t/eval-report.md")"; rm "$t/eval-report.md"
node -e '
  const [f, id, prompt, result, at] = process.argv.slice(1); const ts = new Date(at * 1000).toISOString();
  require("fs").appendFileSync(f, [
    { type: "tool.execution_start", timestamp: ts, data: { toolCallId: "c1", toolName: "task", arguments: { agent_type: "canon-evaluator", prompt, name: "gate", mode: "sync" } } },
    { type: "subagent.started", timestamp: ts, agentId: "ag1", data: { toolCallId: "c1", agentName: "canon-evaluator", agentType: "canon-evaluator" } },
    { type: "tool.execution_complete", timestamp: ts, data: { toolCallId: "c1", success: true, result: { content: result } } },
  ].map(l => JSON.stringify(l)).join("\n") + "\n");' \
  "$COPILOT_HOME/session-state/s1/events.jsonl" "$id" "$(cat "$t/close-prompt-evaluator.txt")" "$body" "$(date +%s)"
cl; assert_eq 0 "$code" "copilot: $out"; assert_contains "$out" "finish the record"; assert_contains "$(row eval)" "pass — fixture"
unset COPILOT_CLI COPILOT_HOME

# 12. the other stops: uncommitted work, a model switch, a stale hand-made log, an unknown full-suite command, a second evaluator
new_project stops; new_ticket normal
echo dirty >> README.md; cl; assert_eq 0 "$code"; assert_contains "$out" "commit these first"; assert_contains "$out" "README.md"; git checkout -q README.md
sed -i.bak 's/^Tier: normal | Risk: x$/Tier: normal | Risk: x | Close model: haiku/' "$t/plan.md"; rm -f "$t/plan.md.bak"
export COCKPIT_TICKET="$id"; cl; unset COCKPIT_TICKET
assert_eq 0 "$code" "switch: $out"; assert_contains "$out" "end your turn now; then run sprint close $id"; assert_eq "" "$(row code-simplifier)"
"$SPRINT" evidence stamp "$id" mine -- true >/dev/null 2>&1; rm scripts/test.sh; git commit -q -am "no test command"
cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_eq 0 "$code" "no command: $out"; assert_contains "$out" "does not know this project's full test command"
"$SPRINT" evidence stamp "$id" test-sh --clean-copy -- true >/dev/null 2>&1
cl; assert_eq 1 "$code" "stale hand-made log: $out"; assert_contains "$out" "fix: sprint evidence stamp $id mine -- true"
printf 'HEAD %s 2026-11-30T00:00:00Z\n$ run --grep C1: x\nexit 0\n' "$(git rev-parse HEAD~1)" > "$t/evidence/other.log"
cl; assert_contains "$out" "fix: sprint evidence stamp $id other -- run --grep C1: x"; rm "$t/evidence/other.log"
"$SPRINT" evidence stamp "$id" mine -- true >/dev/null 2>&1
cl; assert_contains "$out" "dispatch the evaluator"; eval_report pass
mkdir -p "$CANON_HOME/cockpit"; printf '{"defaults":{"evaluator2":{"claude":"claude-opus-5-5"}},"models":{"anthropic":[{"id":"claude-opus-5-5"}]}}' > "$CANON_HOME/cockpit/model-tiers.json"
sed -i.bak 's/ | Close model: haiku$/ | Second eval: on/' "$t/plan.md"; rm -f "$t/plan.md.bak"
cl; assert_eq 0 "$code" "second: $out"; assert_contains "$out" "a second evaluator is due on claude-opus-5-5"
"$SPRINT" wrapup-row "$id" second-eval ran "opus; Disagreements: 0" >/dev/null
cl; assert_contains "$out" "finish the record"; rm "$CANON_HOME/cockpit/model-tiers.json"

# 13. what may be skipped and what may not: a `run` line keeps skill-eval, no run line skips it, a shebang is logic, no python3 skips the sweep
new_project near; new_ticket normal; mkdir -p tools; printf '#!/usr/bin/env bash\necho "run demo"\n' > tools/skill-eval-scope.sh; git add tools; git commit -q -m scope
cl; assert_contains "$(listed)" "skill-eval"
"$TKT" close "$id" --no-sprint >/dev/null; git update-ref refs/remotes/origin/main HEAD
new_ticket normal; printf '#!/usr/bin/env bash\necho "skip demo"\n' > tools/skill-eval-scope.sh; git commit -q -am noscope; git update-ref refs/remotes/origin/main HEAD
printf '#!/bin/sh\ntrue\n' > tool; git add tool; git commit -q -m tool
cl; assert_contains "$(row skill-eval)" "no skill or gate agent changed"; assert_contains "$(listed)" "mutation-test"
"$TKT" close "$id" --no-sprint >/dev/null; new_ticket normal
mkdir -p "$W/nopy"; printf '#!/bin/sh\nexit 1\n' > "$W/nopy/python3"; cp "$W/nopy/python3" "$W/nopy/python"; chmod +x "$W/nopy/python3" "$W/nopy/python"
opath="$PATH"; PATH="$W/nopy:$opath"; cl; PATH="$opath"
assert_contains "$(row mutation-test)" "no pyth""on3"

# 14. a killed pre-gate and a killed sprint close leave no exit-0 log, and the next call goes on
new_project killed; printf '#!/usr/bin/env bash\nif [[ "${CLOSE_SUITE:-}" == hang ]]; then : > "$CLOSE_MARK"; sleep 60; fi\n' > scripts/test.sh; git commit -q -am suite
git update-ref refs/remotes/origin/main HEAD; new_ticket normal
mkdir -p "$W/killbin"; printf '#!/bin/sh\nkill -TERM $PPID\nexit 143\n' > "$W/killbin/shellcheck"; chmod +x "$W/killbin/shellcheck"
PATH="$W/killbin:$opath"; cl; PATH="$opath"
assert_eq 1 "$code" "killed pre-gate: $out"; assert_contains "$out" "pre-gate-check failed"; ! grep -qx 'exit 0' "$t/evidence/pre-gate.log" 2>/dev/null || fail "a killed pre-gate left an exit-0 log"
cl; rows_listed "$(listed)"
export CLOSE_SUITE=hang CLOSE_MARK="$W/hanging"
set -m; "$SPRINT" close "$id" "${ROWS[@]}" >/dev/null 2>&1 & pid=$!; set +m
for _ in $(seq 1 600); do [[ -f "$CLOSE_MARK" ]] && break; sleep 0.1; done
[[ -f "$CLOSE_MARK" ]] || fail "the suite never started"
kill -KILL -- "-$pid"; wait "$pid" 2>/dev/null || true   # the group this test started
unset CLOSE_SUITE CLOSE_MARK
! grep -qx 'exit 0' "$t/evidence/test-sh.log" 2>/dev/null || fail "a killed close left an exit-0 log"
cl; assert_eq 0 "$code" "after the kill: $out"; assert_contains "$out" "dispatch the evaluator"

# 15. a project with no origin: no baseline, so nothing is skipped on canon's own, and the close still completes
new_project noorigin; git update-ref -d refs/remotes/origin/main; new_ticket normal
cl; assert_eq 0 "$code" "no origin: $out"; assert_contains "$out" "no git baseline"
assert_eq "code-simplifier,code-reviewer,doc-audit,skill-eval,break-it,security-review,mutation-test" "$(listed)" "$out"
assert_eq "" "$(row skill-eval)$(row code-simplifier)$(row mutation-test)"
rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_contains "$out" "dispatch the evaluator"; eval_report pass
cl; assert_contains "$out" "finish the record"; finish_record; cl; assert_contains "$out" "Sprint completed: $id"

# 16. a folder without git (a PM or designer's): nothing can be stamped or diffed, and the close still completes, fail and all
for suite in yes no; do
  mkdir -p "$W/plain-$suite/scripts"; cd "$W/plain-$suite"
  [[ "$suite" == no ]] || { printf '#!/usr/bin/env bash\nexit 0\n' > scripts/test.sh; chmod +x scripts/test.sh; }
  id="$("$SPRINT" start "No git $suite" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$id"
  printf '# Plan\n\n## Sign-off\nTier: normal | Risk: x\n\n- [ ] Plan approved\n\n## Approach\nx\n' > "$t/plan.md"; pin_plan "$t/plan.md"
  printf '# Acceptance\n\n## Criteria\n- [ ] C1. the thing works\n\n## Test Plan\n- [ ] C1: `bash scripts/test.sh` (protects the close)\n\n## QA\n- [ ] Tested locally\n' > "$t/acceptance.md"
  echo note > notes.md; "$SPRINT" confirm-close "$id" >/dev/null 2>&1
  cl; assert_eq 0 "$code" "no git $suite: $out"; assert_eq "code-simplifier,code-reviewer,doc-audit,skill-eval,break-it,security-review,mutation-test" "$(listed)" "$out"
  [[ "$out" != *"unbound variable"* ]] || fail "doc-check crashed: $out"
  rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_eq 0 "$code" "no git call 2: $out"; assert_contains "$out" "dispatch the evaluator"
  cl; assert_contains "$out" "has not reported a verdict"
  nogit_report() { sleep 1; printf 'evaluator-run-id: %s-%s\ngraded-head: none\nModel: sonnet (Admin Evaluator default, claude)\n\n## Criteria\n| Criterion | Status | Evidence |\n|---|---|---|\n| C1: it | %s | x |\n\n## Test Plan\n| Item | Status | Notes |\n|---|---|---|\n| C1: `bash scripts/test.sh` (protects the close) | %s | x |\n\n## Verdict\n%s: fixture\n' "$(date +%s)" "$RANDOM" "$1" "$1" "$1" > "$t/eval-report.md"; }
  nogit_report fail; cl; assert_eq 0 "$code" "no git fail: $out"; assert_contains "$out" "fix, then remove that report"
  rm "$t/eval-report.md"; cl; assert_contains "$out" "dispatch the evaluator"
  cl; assert_contains "$out" "has not reported a verdict"
  nogit_report pass; cl; assert_eq 0 "$code" "no git pass: $out"; assert_contains "$out" "finish the record"
  assert_contains "$(row eval)" "pass — fixture"
  finish_record; cl; assert_eq 0 "$code" "no git complete: $out"; assert_contains "$out" "Sprint completed: $id"
  [[ ! -d "$t/evidence" ]] || fail "a folder without git got an evidence log"
done

# 17. t-3208: a .git that git cannot read is never "no git": with no log left to fail on, gate-prompt, next and close refuse, naming the folder
new_project broken; new_ticket normal; cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; rm -rf "$t/evidence"
for m in dubious missing; do
  for c in "gate-prompt $id evaluator --check" "next $id" "close $id"; do
    set +e; out="$(git_broken $m "$W" "$SPRINT" $c 2>&1)"; code=$?; set -e
    [[ "$code" != 0 ]] || fail "sprint $c passed with git $m: $out"
    assert_contains "$out" "git cannot read the repository at $PWD" "sprint $c, git $m: $out"
  done
done

# 18. t-8717: git that answers only partly refuses the reviewer and the close; a repository with no commit does not
for s in orphan dangling index bare; do
  new_project "partial-$s"; new_ticket high-risk; cl; rows_listed "$(listed)"; cl "${ROWS[@]}"   # high-risk: the reviewer is on
  "$SPRINT" gate-prompt "$id" reviewer --check >/dev/null 2>&1 || fail "the healthy control refused the reviewer ($s): $("$SPRINT" gate-prompt "$id" reviewer --check 2>&1)"
  damage_repo "$s"
  set +e; out="$("$SPRINT" gate-prompt "$id" reviewer --check 2>&1)"; code=$?; set -e
  [[ "$code" != 0 ]] || fail "the reviewer was dispatched with a damaged repository ($s): $out"
  cl; [[ "$code" != 0 ]] || fail "sprint close passed ($s): $out"; assert_contains "$out" "sprint close: git cannot be read here"
done
mkdir -p "$W/new"; cd "$W/new"; git init -q
id="$("$SPRINT" start "No commit" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$id"
printf '# Plan\n\n## Sign-off\nTier: high-risk | Risk: x\n\n- [ ] Plan approved\n\n## Approach\nx\n' > "$t/plan.md"; pin_plan "$t/plan.md"; spec_verdict "$t"
printf '# Acceptance\n\n## Criteria\n- [ ] C1. it works\n\n## Test Plan\n- [ ] C1: `true` (protects the close)\n\n## QA\n- [ ] Tested locally\n' > "$t/acceptance.md"
"$SPRINT" confirm-close "$id" >/dev/null 2>&1
set +e; out="$("$SPRINT" gate-prompt "$id" reviewer --check 2>&1)"; set -e
[[ "$out" != *"git cannot"* ]] || fail "a new repository was refused at the reviewer: $out"
cl; [[ "$out" != *"git cannot"* ]] || fail "a new repository was refused at the close: $out"
assert_eq 0 "$code" "no commit: $out"

# t-e2cf: with the fast-evidence step already recorded, a missing or stale board-spec-listed.log still makes close run it before the
# evaluator (without that, the walk never runs it again); with fast-evidence off the log is only told and close asks for no run
new_project listed; mkdir -p tests
printf '#!/usr/bin/env bash\ncloseProbeFn() { echo 1; }\n' > lib.sh
printf "test('probe', async () => {\n  closeProbeFn();\n});\n" > tests/sprint-check-app.spec.js
cat > tests/run-board-spec.sh <<'SH'
#!/usr/bin/env bash
while (( $# )); do [[ "$1" != --listed ]] || base="$2"; shift; done
"$EVSH" listed --base "$base" | awk -F'\t' '$1 == "case" { print "run-board-spec: listed case " $2 " ran" }'
SH
chmod +x tests/run-board-spec.sh; git add -A; git commit -q -m spec; git update-ref refs/remotes/origin/main HEAD
export EVSH="$ROOT/tools/evidence.sh"
new_ticket normal
printf '#!/usr/bin/env bash\ncloseProbeFn() { echo 2; }\n' > lib.sh; git commit -q -am change
cl; assert_eq 0 "$code" "$out"; rows_listed "$(listed)"
cl "${ROWS[@]}"; assert_eq 0 "$code" "$out"; assert_contains "$out" "dispatch the evaluator"
log="$t/evidence/board-spec-listed.log"; [[ -f "$log" ]] || fail "the listed case was not stamped: $out"
again() { rm -f "$t"/gate-snapshot.txt*; cl; assert_eq 0 "$code" "$out"; assert_contains "$out" "dispatch the evaluator"; }
rm "$log"; again; [[ -f "$log" ]] || fail "close did not run fast-evidence for a missing board-spec-listed.log: $out"
printf 'HEAD %s 2026-01-01T00:00:00Z\n$ tests/run-board-spec.sh --listed x\nexit 0\n' "$(git rev-list --max-parents=0 HEAD)" > "$log"
again; assert_grep 'listed case .* ran' "$log"
mkdir canon-config; printf 'extends: canon-default\noff: [fast-evidence]\n' > canon-config/pipeline.yaml
rm "$log"; again; [[ ! -e "$log" ]] || fail "close ran fast-evidence although it is off: $out"
rm -rf canon-config

# 19. t-836a (C6): a touched optional suite that no run covered is stamped by close itself, and the close goes on to the evaluator
new_project optional
cat > scripts/test.sh <<'SH'
#!/usr/bin/env bash
tests=(
  "$ROOT/tests/a.sh"
)
OPTIONAL=(
  "$ROOT/tests/opt.sh"
)
[[ "${1:-}" != --list ]] || { echo tests/a.sh; exit 0; }
[[ "${1:-}" != --list-optional ]] || { echo tests/opt.sh; exit 0; }
exit 0
SH
mkdir -p tests; echo 'exit 0' > tests/a.sh; echo 'exit 0' > tests/opt.sh; printf 'README.md tests/opt.sh\n' > tests/suite-map.txt
git add -A; git commit -q -m suites; git update-ref refs/remotes/origin/main HEAD
new_ticket normal; cl; rows_listed "$(listed)"; cl "${ROWS[@]}"; assert_eq 0 "$code" "$out"
assert_contains "$out" "dispatch the evaluator"
assert_contains "$(sed -n 2p "$t/evidence/test-sh-optional.log")" "--only tests/opt.sh"

DONE=1
echo "sprint-close: ok"
