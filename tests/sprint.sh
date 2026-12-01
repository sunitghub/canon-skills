#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # t-f182: sprint complete's event goes through the board binary
last_rejected() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"gate.rejected"' | tail -1 || true; }   # t-8854

# t-b2a9: every message about a missing or unverifiable gate report says a fresh subagent writes it and the file is never hand-made.
assert_gate_notice() { # <output> <file> <evaluator|reviewer>
  assert_contains "$1" "Never create or edit $2 yourself"
  assert_contains "$1" "subagent_type \"canon-$3\""
  # t-0231: the step number is part of the notice (3 = evaluator, 2 = reviewer), so a wrong pointer is a test failure
  assert_contains "$1" "complete.md step $([[ "$3" == reviewer ]] && echo 2 || echo 3))"
}
# ...and the skill says it once up front, where a model that never opens complete.md still reads it.
grep -q 'Gate reports are never hand-written' "$ROOT/skills/sprint/SKILL.md" || fail "skills/sprint/SKILL.md must say gate reports are never hand-written"

# t-96f1: the close docs name `sprint <tool>` (PowerShell opens a bare .sh by file association; sprint.cmd starts Git Bash). Prod path:
# every pre-gate, gate snapshot, evidence stamp and gate log a close runs. Same output and exit code as the script, outside a project too.
# /etc: a folder the project check refuses (a mktemp folder never is), so running that check first fails here (t-96f1 evaluator).
outside="$(mktemp -d)"
( cd /etc && "$SPRINT" status >/dev/null 2>&1 ) && fail "t-96f1: setup: sprint must refuse /etc as a project"
for dir in "$outside" /etc; do
  for n in gate-snapshot evidence subagent-log pre-gate-check; do
    for args in "--bogus" ""; do
      want="$(cd "$dir" && bash "$ROOT/tools/$n.sh" $args 2>&1)" && wc=0 || wc=$?
      got="$(cd "$dir" && "$SPRINT" "$n" $args 2>&1)" && gc=0 || gc=$?
      assert_eq "$want" "$got"; assert_eq "$wc" "$gc"
    done
  done
done
want="$(cd "$ROOT" && bash tools/evidence.sh neutral)"; [[ -n "$want" ]] || fail "t-96f1: evidence.sh neutral printed nothing"
assert_eq "$want" "$(cd "$ROOT" && "$SPRINT" evidence neutral)"   # a success path
rm -rf "$outside"
help="$("$SPRINT" help)"
for c in gate-snapshot evidence subagent-log pre-gate-check; do assert_contains "$help" "  $c <args>"; done   # t-ffa8: one row each
for f in "$ROOT/tools/sprint" "$ROOT/tools/evidence.sh" "$ROOT/tools/gate-snapshot.sh"; do   # hints the agent acts on name the sprint form
  ! grep -nE "(log (it|them) with|run '|never writes|re-stamp at HEAD \(|overwrites it\): )(tools/)?(subagent-log|evidence|gate-snapshot)\.sh" "$f" \
    || fail "t-96f1: $f still tells the agent to run a .sh tool bare"
done

project="$(make_project)"
trap 'rm -rf "$project"' EXIT
cd "$project"

start_output="$("$SPRINT" start "Add workflow tests")"
assert_contains "$start_output" "Sprint started:"
id="$(printf '%s\n' "$start_output" | awk '/Sprint started:/ { print $3 }')"

assert_file_exists ".tickets/$id/ticket.md"
assert_file_exists "DECISIONS.md"
assert_file_exists "HANDOFF.md"
# t-11e6: the seed ends in a bare "## Next Steps": a "1." with nothing after it showed as an empty item in the Cockpit rail
assert_grep '^## Next Steps$' HANDOFF.md
! grep -qxE '[0-9]+\.' HANDOFF.md || fail "the HANDOFF seed must not carry an empty numbered Next Steps item: $(grep -nxE '[0-9]+\.' HANDOFF.md)"
assert_eq "$id" "$(tr -d '[:space:]' < .tickets/ACTIVE)"

# sprint start now scaffolds both docs with required headings
assert_file_exists ".tickets/$id/acceptance.md"
assert_file_exists ".tickets/$id/plan.md"
assert_grep "## Sign-off" ".tickets/$id/plan.md"
assert_grep "## Approach" ".tickets/$id/plan.md"
assert_grep "## Criteria" ".tickets/$id/acceptance.md"
assert_grep "## Test Plan" ".tickets/$id/acceptance.md"
# t-77e0: `sprint start` seeds the When/Then style as a comment, never as an item (the close gates count every "- [ ]" line)
seed_when_line="$(grep -F 'Optional style for behavior: When <trigger>, <system> <does response>.' ".tickets/$id/acceptance.md" || true)"
[[ -n "$seed_when_line" && "$seed_when_line" == "<!--"* ]] || fail "sprint start did not seed the When/Then style as a comment line in acceptance.md"

second_start_output="$(run_fail "$SPRINT" start "Another sprint")"
assert_contains "$second_start_output" "Active sprint already exists:"
# t-e151: a refused start exits non-zero and a plan with content is untouched
printf 'real plan\n' >> ".tickets/$id/plan.md"
plan_before="$(cat ".tickets/$id/plan.md")"
run_fail "$SPRINT" start "Another sprint" >/dev/null
assert_eq "$plan_before" "$(cat ".tickets/$id/plan.md")"

# t-577e: sprint continue resumes an in_progress ticket read-only; start refuses it.
before_continue="$(cat ".tickets/$id/ticket.md" ".tickets/$id/plan.md" ".tickets/ACTIVE")"
continue_output="$("$SPRINT" continue "$id")"
assert_contains "$continue_output" "Continuing sprint: $id"
assert_contains "$continue_output" "Status: in_progress"
assert_contains "$continue_output" "Agent next steps:"
assert_contains "$continue_output" "HANDOFF.md"
assert_eq "$before_continue" "$(cat ".tickets/$id/ticket.md" ".tickets/$id/plan.md" ".tickets/ACTIVE")"
assert_contains "$(run_fail "$SPRINT" continue t-nope)" "No ticket"
open_id="$("$TKT" create "Not started yet" -t task -p 2)"
assert_contains "$(run_fail "$SPRINT" continue "$open_id")" "sprint start $open_id"
# a closed or archived ticket is not resumable either
done_id="$("$TKT" create "Already closed" -t task -p 2)"
"$TKT" close "$done_id" --no-sprint >/dev/null
assert_contains "$(run_fail "$SPRINT" continue "$done_id")" "closed"
archived_id="$("$TKT" create "Shelved" -t task -p 2)"
"$TKT" archive "$archived_id" >/dev/null
assert_contains "$(run_fail "$SPRINT" continue "$archived_id")" "archived"
assert_contains "$(run_fail "$SPRINT" continue)" "Usage: sprint continue"

# summary.md gate — must block before any other check
missing_summary_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_summary_output" "Missing required sprint file"
assert_contains "$missing_summary_output" "summary.md"

cat > ".tickets/$id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF

# Overwrite with content missing required sections — section-aware gate should block
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

- [ ] Item with no section headers.
EOF
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan
EOF

missing_sections_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_sections_output" "acceptance.md ## Criteria has no checklist items"
assert_contains "$missing_sections_output" "acceptance.md ## Test Plan has no checklist items"

# Bare checked placeholders do not count as meaningful checklist items
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x]

## Test Plan
- [x]
EOF

bare_placeholder_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$bare_placeholder_output" "acceptance.md ## Criteria has no checklist items"
assert_contains "$bare_placeholder_output" "acceptance.md ## Test Plan has no checklist items"

# Acceptance has proper sections but items are unchecked — existing unchecked gate
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [ ] Required item remains.
  - [ ] Indented item remains.
* [ ] Asterisk item remains.

## Test Plan
- [ ] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-reviewer | ran | reviewed gate logic |
| code-simplifier | skipped | test-only change |
EOF

unchecked_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$unchecked_output" "Unchecked acceptance/test items remain:"
assert_contains "$unchecked_output" "- [ ] Required item remains."
assert_contains "$unchecked_output" "  - [ ] Indented item remains."
assert_contains "$unchecked_output" "* [ ] Asterisk item remains."

# All items checked but no Wrapup Gates section — new gate should block
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test
EOF

missing_wrapup_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_wrapup_output" "missing ## Wrapup Gates section"

# t-77e0: the seeded comment alone is no criterion; a "- [x] When <trigger>, <system> <does response>." item is one
printf '# Acceptance\n\n## Criteria\n%s\n\n## Test Plan\n- [x] npm test\n' "$seed_when_line" > ".tickets/$id/acceptance.md"
comment_only_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$comment_only_output" "acceptance.md ## Criteria has no checklist items"
printf '# Acceptance\n\n## Criteria\n%s\n- [x] When tkt gets an unknown id, it exits 1 and names the id.\n\n## Test Plan\n- [x] npm test\n' "$seed_when_line" > ".tickets/$id/acceptance.md"
when_then_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$when_then_output" "missing ## Wrapup Gates section"
[[ "$when_then_output" != *"has no checklist items"* && "$when_then_output" != *"Unchecked acceptance/test items remain"* ]] || fail "a When/Then criterion tripped an acceptance gate: $when_then_output"

# Wrapup Gates section exists but table has no data rows (header/separator only)
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
EOF

empty_table_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$empty_table_output" "no data rows"

# Wrapup Gates table has a row with empty reason
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-reviewer | ran |  |
EOF

empty_reason_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$empty_reason_output" "empty or placeholder reason"

# Wrapup Gates table has em-dash placeholder reason
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-reviewer | ran | — |
EOF

emdash_reason_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$emdash_reason_output" "empty or placeholder reason"

# Wrapup Gates table has all-skipped rows (no ran) — t-7a9a
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-simplifier | skipped | docs-only change |
| security-review | skipped | no auth patterns |
EOF

all_skipped_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$all_skipped_output" "no 'ran' rows"

# Plan content gate — placeholder Approach should block even when acceptance is satisfied
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-reviewer | ran | reviewed tools/sprint gate logic |
| code-simplifier | skipped | no code touched |
EOF

# plan.md still has no Approach content from earlier override
placeholder_plan_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$placeholder_plan_output" "plan.md ## Approach has no content"

# Add real Approach content without Sign-off — sign-off gate should block
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan

## Approach
Add _gate_plan_signoff to tools/sprint.

## Files
- tools/sprint
EOF

missing_signoff_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_signoff_output" "plan.md is missing ## Sign-off section"

# Sign-off section present but unchecked — gate should block
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan

## Sign-off

- [ ] Plan approved — proceed to implementation

## Approach
Add _gate_plan_signoff to tools/sprint.

## Files
- tools/sprint
EOF

unchecked_signoff_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$unchecked_signoff_output" "## Sign-off has unchecked items"

# "tier: trivial" mentioned in ## Approach prose (not ## Sign-off) must not
# trigger the trivial-tier skip — regression for a bug where the gate
# grepped the whole plan.md instead of scoping to ## Sign-off.
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan

## Sign-off

- [ ] Plan approved — proceed to implementation

## Approach
We considered tier: trivial but rejected it — this touches multiple files
with coordinated intent.

## Files
- tools/sprint
EOF

stray_trivial_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$stray_trivial_output" "## Sign-off has unchecked items"

# "tier: trivial" mentioned in ## Sign-off's own free-text Risk field (not
# the Tier: field's value) must not trigger the skip either — regression for
# a narrower bug where the fix above only scoped to the section, but the
# regex still matched anywhere within it instead of the Tier: field itself.
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan

## Sign-off

Tier: normal | Risk: this is not tier: trivial since it touches multiple files

- [ ] Plan approved — proceed to implementation

## Approach
Add _gate_plan_signoff to tools/sprint.

## Files
- tools/sprint
EOF

risk_field_trivial_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$risk_field_trivial_output" "## Sign-off has unchecked items"

# Sign-off checked — gate passes, eval gate fires next
cat > ".tickets/$id/plan.md" <<'EOF'
# Plan

## Sign-off

- [x] Plan approved — proceed to implementation

## Approach
Add _gate_plan_signoff to tools/sprint and tests.

## Files
- tools/sprint
- tests/sprint.sh
EOF
pin_plan ".tickets/$id/plan.md"   # t-2bfe: approval is the pin

# Visual-embed gate — a bare/backticked visual filename with no real image
# embed anywhere in plan.md must block close, naming the offending path —
# regression for t-f149 (rendered as plain text on the board, not caught
# until a real workshop-prep ticket shipped it).
cat >> ".tickets/$id/plan.md" <<'EOF'

## Decisions
- Option A (`visuals/option-a.png`): some text, no real embed anywhere.
EOF

bad_visual_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$bad_visual_output" "has a broken visual reference"
assert_contains "$bad_visual_output" "option-a.png"
assert_contains "$bad_visual_output" "never embedded as a real image"

# t-215f — a bare filename mention with no "visuals/" prefix at all (reported live
# from a Windows workshop: a manually-created ticket referenced two visuals by bare
# filename, and the original visuals/-prefix-only regex never caught it).
sed -i.bak 's/`visuals\/option-a\.png`/`Mockup-1.jpg`/' ".tickets/$id/plan.md" && rm -f ".tickets/$id/plan.md.bak"
bare_visual_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$bare_visual_output" "has a broken visual reference"
assert_contains "$bare_visual_output" "Mockup-1.jpg"
assert_contains "$bare_visual_output" "never embedded as a real image"

# Add a real embed for the bare mention, but do NOT create the file on disk —
# t-215f's second gap: a syntactically-correct embed whose target was never actually
# copied to visuals/ must also block, with a distinct message, not silently pass.
cat >> ".tickets/$id/plan.md" <<'EOF'

![Mockup 1](visuals/Mockup-1.jpg)
EOF
missing_file_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_file_output" "has a broken visual reference"
assert_contains "$missing_file_output" "doesn't exist on disk"

# Actually copy the file to visuals/ — gate passes, eval gate fires next
mkdir -p ".tickets/$id/visuals"
printf '\x89PNG\r\n\x1a\n' > ".tickets/$id/visuals/Mockup-1.jpg"

# All gates satisfied — sprint complete should succeed
cat > ".tickets/$id/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Required item remains.
  - [x] Indented item remains.
* [x] Asterisk item remains.

## Test Plan
- [x] npm test

## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| code-reviewer | ran | reviewed tools/sprint gate logic |
| code-simplifier | skipped | test-only change |
EOF

# eval-report.md gate — missing report should block
missing_eval_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_eval_output" "eval-report.md is missing"
assert_contains "$(event_line gate.rejected "$id")" '"reason":"missing_report"'   # t-8854: each refusal is a gate.rejected event
assert_gate_notice "$missing_eval_output" eval-report.md evaluator
assert_contains "$missing_eval_output" "Tier: trivial"
assert_contains "$missing_eval_output" "four not-trivial triggers"

# eval-report.md with non-pass verdict should block — give it a matching
# jsonl entry first so this test exercises the verdict check, not the
# (now-mandatory) jsonl-authenticity check exercised separately below.
mkdir -p .claude
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T01:46:40Z","session_id":"s1","agent_id":"agent-prelim","agent_type":"general-purpose","transcript_path":"/tmp/prelim.jsonl"}
EOF
cat > ".tickets/$id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-12345
## Verdict
fail: criterion 1 not met
EOF
fail_eval_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$fail_eval_output" "eval-report.md verdict is not pass"
assert_contains "$(event_line gate.rejected "$id")" '"reason":"verdict_not_pass"'
assert_gate_notice "$fail_eval_output" eval-report.md evaluator   # t-0231: the message that invites flipping fail: to pass: by hand

# eval-report.md missing evaluator-run-id should block
cat > ".tickets/$id/eval-report.md" <<'EOF'
# Eval Report
## Verdict
pass: all criteria met
EOF
missing_runid_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_runid_output" "missing evaluator-run-id"
assert_gate_notice "$missing_runid_output" eval-report.md evaluator

# JSONL present, no matching entry within ±60 min → should block
# run-id epoch = 1000000000 (2001-09-09T01:46:40Z); entry is 2h before = out of window
mkdir -p .claude
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-08T23:46:40Z","session_id":"s1","agent_id":"agent-old","agent_type":"general-purpose","transcript_path":"/tmp/old.jsonl"}
EOF
cat > ".tickets/$id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-99999
Model: test-model
## Criteria
| Criterion | Status | Evidence |
|---|---|---|
| Required item remains | pass | acceptance.md:4 |
## Verdict
pass: all criteria met
EOF
jsonl_nomatch_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$jsonl_nomatch_output" "no matching subagent entry"
assert_contains "$(last_rejected)" '"reason":"unverified_run"'
assert_gate_notice "$jsonl_nomatch_output" eval-report.md evaluator
# t-c94f: a well-formed but out-of-window entry gets the plain message — no malformed-entry hint.
[[ "$jsonl_nomatch_output" == *"no ISO"* ]] && fail "out-of-window ISO entry must not trigger the malformed hint: $jsonl_nomatch_output"

# t-b2a9: a run-id without a timestamp prefix is the other message a model could "fix" by editing the report.
cat > ".tickets/$id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: abc-1
Model: test-model
## Verdict
pass: all criteria met
EOF
badprefix_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$badprefix_output" "no valid timestamp prefix"
assert_gate_notice "$badprefix_output" eval-report.md evaluator
cat > ".tickets/$id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-99999
Model: test-model
## Criteria
| Criterion | Status | Evidence |
|---|---|---|
| Required item remains | pass | acceptance.md:4 |
## Verdict
pass: all criteria met
EOF

# t-c94f: an entry with an integer "timestamp" and no ISO "ts" is still rejected (a hand-written
# record must not satisfy the audit trail) — but the message now names why and how to fix it.
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"timestamp":1000000100,"agent_id":"hand-written","agent_type":"evaluator"}
EOF
int_ts_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$int_ts_output" "no matching subagent entry"
assert_contains "$int_ts_output" "1 entry in .claude/subagent-runs.jsonl has no ISO"
# t-0231: this line used to read "Log the evaluator with: subagent-log.sh --agent-id <the report's run-id>", which on its own invites
# logging a fake run to satisfy the window match. It now says the log records a run that happened, and no longer hands over a ready-made command.
assert_contains "$int_ts_output" "it records a run that happened"
[[ "$int_ts_output" != *"Log the evaluator with"* ]] || fail "the malformed-entry note must not hand over a ready-made subagent-log.sh command"
[[ "$int_ts_output" != *"--agent-id 1000000000-99999"* ]] || fail "the malformed-entry note must not echo the report's run-id into a subagent-log.sh command"
assert_contains "$int_ts_output" "do not hand-edit"

# t-c94f: untrusted log input never crashes or matches — empty, garbage, CRLF, a 100 KB line, and a
# "ts" holding an injected newline all fail cleanly (plural wording covers >1 malformed line).
printf '' > ".claude/subagent-runs.jsonl"
empty_log_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$empty_log_output" "no matching subagent entry"
[[ "$empty_log_output" == *"no ISO"* ]] && fail "an empty log has nothing malformed to report: $empty_log_output"
{
  printf 'not json at all\n'
  printf '{"ts":"2001-09-09T01:46:40Z\\n","agent_id":"nl"}\r\n'
  printf '{"timestamp":1000000100,"pad":"%s"}\n' "$(head -c 100000 /dev/zero | tr '\0' 'x')"
} > ".claude/subagent-runs.jsonl"
garbage_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$garbage_output" "no matching subagent entry"
assert_contains "$garbage_output" "3 entries in .claude/subagent-runs.jsonl have no ISO"

# JSONL present, matching entry within ±60 min → should pass
# entry ts 30 min after run epoch (2001-09-09T02:16:40Z) = within window. A malformed line ahead of it
# (t-c94f) must not stop the valid one from matching — the accept decision is unchanged.
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"timestamp":1000000100,"agent_id":"hand-written","agent_type":"evaluator"}
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-real","agent_type":"general-purpose","transcript_path":"/tmp/eval.jsonl"}
EOF
match_output="$(confirm_active; "$SPRINT" complete 2>&1 || true)"
[[ "$match_output" == *"no matching subagent entry"* ]] && fail "matching JSONL entry should not block close: $match_output"
# Sprint closed — start a fresh one to test the JSONL-absent fail-closed path

fresh_start_output="$("$SPRINT" start "JSONL absent path test")"
fresh_id="$(printf '%s\n' "$fresh_start_output" | awk '/Sprint started:/ { print $3 }')"
# t-c9fb: the close needs the person's yes (a close.confirmed newer than the ticket's newest sprint.started), checked first
cc_count() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"close.confirmed"' | grep -cF "\"ticket\":\"$1\"" || true; }
rc=0; cf_out="$("$SPRINT" complete 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "t-c9fb: an unconfirmed close exited $rc: $cf_out"
assert_contains "$cf_out" "no close confirmation since this sprint started"
assert_contains "$cf_out" "Ready to close sprint \`$fresh_id\`?"
assert_contains "$cf_out" "sprint confirm-close $fresh_id"
assert_contains "$(event_line gate.rejected "$fresh_id")" '"reason":"close_confirm"'
assert_grep "^status: in_progress$" ".tickets/$fresh_id/ticket.md"
cf_ev() { printf '{"schema":1,"id":"x","ts":"2026-01-01T00:00:0%s.000Z","kind":"%s","source":"t","project":"/p","data":{"ticket":"%s"}}\n' "$1" "$2" "$3"; }
cf_home() { local h; h="$(mktemp -d)"; mkdir -p "$h/events"; cat > "$h/events/2026-01-01.jsonl"; printf '%s' "$h"; }
cf_gate() { CANON_HOME="$1" "$SPRINT" complete 2>&1 || true; }
cf_h="$(cf_ev 1 close.confirmed "$fresh_id"; cf_ev 2 sprint.started "$fresh_id")" ; cf_h="$(cf_home <<< "$cf_h")"
assert_contains "$(cf_gate "$cf_h")" "no close confirmation since this sprint started"   # a yes from before a re-start is stale
rm -rf "$cf_h"
cf_h="$(cf_ev 1 sprint.started "$fresh_id"; cf_ev 2 close.confirmed t-zz99)" ; cf_h="$(cf_home <<< "$cf_h")"
assert_contains "$(cf_gate "$cf_h")" "no close confirmation since this sprint started"   # another ticket's yes
rm -rf "$cf_h"
cf_h="$(cf_ev 1 sprint.started "$fresh_id"; cf_ev 2 close.confirmed "$fresh_id")" ; cf_h="$(cf_home <<< "$cf_h")"
[[ "$(cf_gate "$cf_h")" != *"no close confirmation"* ]] || fail "t-c9fb: a fresh yes in the same setup was refused (the two cases above prove nothing)"
rm -rf "$cf_h"
cf_all() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -cF '"kind":"close.confirmed"' || true; }
cf_n="$(cf_all)"; W_NOBIN="$(mktemp -d)"
rc=0; cf_out="$("$SPRINT" confirm-close bogus 2>&1)" || rc=$?; [[ "$rc" != 0 ]] || fail "confirm-close bogus exited 0"
rc=0; cf_out="$("$SPRINT" confirm-close "$id" 2>&1)" || rc=$?; [[ "$rc" != 0 ]] || fail "confirm-close of a non-active ticket exited 0"
assert_contains "$cf_out" "$id is not the active sprint ($fresh_id is; nothing recorded)"
[[ "$(cf_all)" == "$cf_n" ]] || fail "a refused confirm-close wrote close.confirmed"
rc=0; cf_out="$(SPRINT_CHECK_BIN="$W_NOBIN/none" "$SPRINT" confirm-close "$fresh_id" 2>&1)" || rc=$?   # reviewer: a lost write is not a yes
[[ "$rc" == 1 ]] || fail "t-c9fb: confirm-close with no board binary exited $rc: $cf_out"; assert_contains "$cf_out" "the yes was not recorded"
[[ "$(cf_all)" == "$cf_n" ]] || fail "confirm-close with no board binary wrote close.confirmed"; rm -rf "$W_NOBIN"
assert_contains "$("$SPRINT" confirm-close "$fresh_id")" "Close confirmed: $fresh_id. Next: sprint complete"
[[ "$(cc_count "$fresh_id")" == 1 ]] || fail "confirm-close did not write exactly one close.confirmed"
cat > ".tickets/$fresh_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".tickets/$fresh_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] item
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | pass |
EOF
cat > ".tickets/$fresh_id/plan.md" <<'EOF'
# Plan
## Sign-off
Tier: Normal | Risk: low
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$fresh_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$fresh_id/eval-report.md" <<'EOF'
evaluator-run-id: 1000000000-absent-test
Model: test-model
## Verdict
pass: all criteria met
EOF
# JSONL absent entirely → must fail closed, not silently skip verification
rm -f .claude/subagent-runs.jsonl
jsonl_absent_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$jsonl_absent_output" "subagent-runs.jsonl not found"
assert_gate_notice "$jsonl_absent_output" eval-report.md evaluator

# Provide a matching entry — now it can close
# entry ts 30 min after run epoch (2001-09-09T02:16:40Z) = within window. A malformed line ahead of it
# (t-c94f) must not stop the valid one from matching — the accept decision is unchanged. The matching row
# carries the cost fields and a model (t-3a14), as subagent-log.sh writes them; the match ignores them.
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"timestamp":1000000100,"agent_id":"hand-written","agent_type":"evaluator"}
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-real2","agent_type":"general-purpose","transcript_path":"/tmp/eval2.jsonl","tokens":5,"outcome":"pass","model":"claude-sonnet-5"}
EOF
[[ -z "$(event_line sprint.completed "$fresh_id")" ]] || fail "a refused close wrote sprint.completed"   # t-4c09: every refusal above left no close record
# t-7e26: a Claude Code transcript turn inside the sprint's window makes the close write one sprint.cost event and print the cost line;
# without one (every other close in this file) it writes and prints neither.
cc_cfg="$(mktemp -d)"; cc_root="$(pwd -P)"; mkdir -p "$cc_cfg/projects/$(printf '%s' "$cc_root" | sed 's/[^A-Za-z0-9]/-/g')"
cc_start="$(event_line sprint.started "$fresh_id" | sed 's/.*"ts":"\([^"]*\)".*/\1/')"
printf '{"type":"assistant","message":{"model":"claude-opus-5-5","id":"msg_cost1","usage":{"input_tokens":40,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10}},"timestamp":"%s","cwd":"%s"}\n' "$cc_start" "$cc_root" \
  > "$cc_cfg/projects/$(printf '%s' "$cc_root" | sed 's/[^A-Za-z0-9]/-/g')/s.jsonl"
# t-bc1e: a close that re-stamped a log prints the close hint after the cost line (the real `sprint complete` call, not only `close-hint`)
sleep 1   # close.started is whole seconds and the turn carries ms: in the same second the turn would sort after it and count as close
ch_ts="$(date -u +%Y-%m-%dT%H:%M:%S).000Z"; ch_ev="$CANON_HOME/events/$(date -u +%Y-%m-%d).jsonl"; mkdir -p "$CANON_HOME/events"
for ch_kind in close.started evidence.stamped evidence.stamped; do
  printf '{"schema":1,"id":"x","ts":"%s","kind":"%s","source":"t","project":"%s","data":{"ticket":"%s","name":"suite","exit":"0"}}\n' "$ch_ts" "$ch_kind" "$cc_root" "$fresh_id" >> "$ch_ev"
done
sleep 1
confirm_active; cf_n="$(cc_count "$fresh_id")"
complete_output="$(CLAUDE_CONFIG_DIR="$cc_cfg" "$SPRINT" complete)"
[[ "$(cc_count "$fresh_id")" == "$cf_n" ]] || fail "t-c9fb: the close wrote its own close.confirmed (the yes is the person's, recorded before)"
assert_contains "$complete_output" "Sprint completed: $fresh_id"
assert_contains "$complete_output" "close: suite stamped 2x"
assert_contains "$complete_output" "cost: 50 tokens (close 0, 0% — gate agents 0), cache reads 0, 0 gate runs"
assert_contains "$(event_line sprint.cost "$fresh_id")" '"implementation":"50"'
rm -rf "$cc_cfg"
cc="$(event_line close.confirmed "$fresh_id")"   # t-4c09/t-c9fb: confirm-close's line: the plan's tier, no actor (a command cannot know)
assert_contains "$cc" '"source":"sprint"'; assert_contains "$cc" '"tier":"normal"'; [[ "$cc" != *'"actor"'* ]] || fail "a CLI close claimed an actor: $cc"
assert_contains "$(event_line sprint.completed "$fresh_id")" '"source":"sprint"'   # t-f182: after the close, never before
assert_grep "· $fresh_id · sprint completed$" HANDOFF.md   # t-2db7: the close refreshes the main checkout's Recent activity
assert_grep "^status: closed$" ".tickets/$fresh_id/ticket.md"
assert_grep "^status: closed$" ".tickets/$id/ticket.md"
[[ ! -f .tickets/ACTIVE ]] || fail "expected ACTIVE to be cleared after sprint complete"
rc=0; cf_out="$("$SPRINT" confirm-close "$fresh_id" 2>&1)" || rc=$?   # t-c9fb: no active sprint: refused, nothing recorded
[[ "$rc" != 0 ]] || fail "confirm-close with no active sprint exited 0"; assert_contains "$cf_out" "no active sprint (nothing recorded)"

# t-bdfb: a MILLISECOND run-id (13-digit, JS Date.now() style) must normalize to
# seconds (÷1000) and still match a real subagent entry within the ±60 min
# window — some evaluators emit Date.now() instead of `date +%s`.
ms_start_output="$("$SPRINT" start "millisecond run-id tolerance test")"
ms_id="$(printf '%s\n' "$ms_start_output" | awk '/Sprint started:/ { print $3 }')"
cat > ".tickets/$ms_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".tickets/$ms_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] item
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | pass |
EOF
cat > ".tickets/$ms_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$ms_id/plan.md"   # t-2bfe: approval is the pin
# 1000000000000 ms ÷ 1000 = 1000000000 s (2001-09-09T01:46:40Z)
cat > ".tickets/$ms_id/eval-report.md" <<'EOF'
evaluator-run-id: 1000000000000-mstest
Model: test-model
## Verdict
pass: all criteria met
EOF
# matching seconds entry 30 min after the normalized epoch (within ±60 min)
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-ms","agent_type":"general-purpose","transcript_path":"/tmp/evalms.jsonl"}
EOF
ms_complete_output="$(confirm_active; "$SPRINT" complete 2>&1 || true)"
[[ "$ms_complete_output" == *"no matching subagent entry"* ]] && fail "millisecond run-id should normalize to seconds and match: $ms_complete_output"
assert_contains "$ms_complete_output" "Sprint completed: $ms_id"

# ── t-072d: HARD RULE — the report-body `Model:` line is mandatory ───────────
model_start_output="$("$SPRINT" start "Model line HARD RULE test")"
model_id="$(printf '%s\n' "$model_start_output" | awk '/Sprint started:/ { print $3 }')"
cat > ".tickets/$model_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$model_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$model_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] item
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | pass |
EOF
cat > ".tickets/$model_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-model","agent_type":"general-purpose","transcript_path":"/tmp/model.jsonl"}
EOF
# eval-report has run-id + matching jsonl + pass verdict, but NO Model line → blocked
cat > ".tickets/$model_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-modeltest
## Verdict
pass: all criteria met
EOF
model_missing_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$model_missing_output" "eval-report.md is missing the 'Model:' line"
assert_contains "$(event_line gate.rejected "$model_id")" '"reason":"report_model"'
assert_gate_notice "$model_missing_output" eval-report.md evaluator

# add the Model line → eval-report gate satisfied (no review-notes.md yet → its gate is a no-op)
cat > ".tickets/$model_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-modeltest
Model: test-model
## Verdict
pass: all criteria met
EOF
# a review-notes.md that EXISTS but has no Model line must also block
cat > ".tickets/$model_id/review-notes.md" <<'EOF'
# Review Notes
## Verdict
YES
EOF
review_missing_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$review_missing_output" "review-notes.md is missing the 'Model:' line"
assert_contains "$(last_rejected)" '"reason":"review_model","role":"reviewer"'
assert_gate_notice "$review_missing_output" review-notes.md reviewer

# t-de16: the reviewer's passes must be SHOWN. A bare "No findings. / YES" report — the
# t-294b live defect, two runs with the same 111 bytes, one over an empty diff — is rejected.
cat > ".tickets/$model_id/review-notes.md" <<'EOF'
# Review Notes
Model: test-model
## Findings
No findings.
## Verdict
YES
EOF
bare_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$bare_output" "does not show the reviewer's passes"
assert_gate_notice "$bare_output" review-notes.md reviewer
assert_contains "$bare_output" 'no `Changed files:` line'
assert_contains "$bare_output" 'no line for the "Correctness" concern'

good_review() {
  # $1 = Changed files value, $2 = Scope creep line value (the rest are well-formed)
  cat > ".tickets/$model_id/review-notes.md" <<EOF
# Review Notes
Model: test-model
Changed files: $1
## Findings
Scope creep: $2
Visual regression: none — checked no UI files changed, tools/sprint:1
Dead code: none — checked no code orphaned by the gate, tools/sprint:470
Unnecessary complexity: none — checked one function, tools/sprint:463
Standards violations: none — checked efficiency.md, tools/sprint:470
## Triage
Act On: none
Consider: $2
Noted: none
Dismissed: none
## Verdict
YES
EOF
}
# an empty diff lists no path
good_review "none (empty diff)" "none — checked plan.md Files vs diff, plan.md:20"
empty_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$empty_output" 'lists no path'
# a `none` with no what-was-checked / file:line
good_review "tools/sprint, tests/sprint.sh" "none"
uncited_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$uncited_output" 'the "Scope creep" `none` line must say what was checked'
# each half of the `none` requirement is enforced alone: a citation with no `checked`, and `checked` with no citation
good_review "tools/sprint, tests/sprint.sh" "none, tools/sprint:12"
nocheck_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$nocheck_output" 'the "Scope creep" `none` line must say what was checked'
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff"
nocite_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$nocite_output" 'the "Scope creep" `none` line must say what was checked'
# a missing concern line names the concern
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
grep -v '^Dead code:' ".tickets/$model_id/review-notes.md" > ".tickets/$model_id/rn.tmp" && mv ".tickets/$model_id/rn.tmp" ".tickets/$model_id/review-notes.md"
missing_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$missing_output" 'no line for the "Dead code" concern'

# t-c38e: `sprint check-review-notes <id>` runs the same rule on demand — the reviewer before returning, the orchestrator
# right after the dispatch — so a malformed report is rewritten at once, not refused at close. The two shapes refused live
# on 2026-10-11 (t-1543, t-9f20): a `none` line with path:line citations but no word `checked`, and a bare label with bullets.
good_review "tools/sprint, tests/sprint.sh" "none — re-ran the measurement, tools/sprint:12 and tools/sprint:20"
rn=".tickets/$model_id/review-notes.md"; before_sum="$(cksum < "$rn")"
check_out="$(run_fail "$SPRINT" check-review-notes "$model_id")"
assert_contains "$check_out" 'shape refused'
assert_contains "$check_out" 'the "Scope creep" `none` line must say what was checked'
assert_eq "$before_sum" "$(cksum < "$rn")"   # read-only
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
awk '/^Standards violations:/ { print "Standards violations:"; print "- tools/sprint:470 uses an old helper"; next } { print }' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
check_out="$(run_fail "$SPRINT" check-review-notes "$model_id")"
assert_contains "$check_out" 'no line for the "Standards violations" concern'
good_review "none (empty diff)" "none — checked plan.md Files vs diff, plan.md:20"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'lists no path'
# one owner: the command names exactly the problems `sprint complete` names for the same report
good_review "tools/sprint, tests/sprint.sh" "none"
grep -v '^Dead code:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
gate_lines="$(confirm_active; run_fail "$SPRINT" complete | grep -E '^  - ' || true)"
check_lines="$(run_fail "$SPRINT" check-review-notes "$model_id" | grep -E '^  - ' || true)"
[ "$(printf '%s\n' "$gate_lines" | grep -c .)" -eq 2 ] || fail "expected 2 problem lines from sprint complete, got: $gate_lines"
assert_eq "$gate_lines" "$check_lines"
# t-0ca2: the current seven-concern shape passes, an uncited `none` and a missing label are named in it, and a mixed report
# is judged by the current list; the five-concern reports above are the old shape and still pass (closed tickets keep theirs)
new_review() {
  # $1 = Correctness line value (the rest are well-formed)
  cat > "$rn" <<EOF
# Review Notes
Model: test-model
Changed files: tools/sprint, tests/sprint.sh
## Findings
Correctness: $1
Guards that cannot fail: none — checked the new assertions fail on the reverted line, tests/sprint.sh:700
Security and trust boundaries: none — checked no untrusted input, tools/sprint:1010
Error handling: none — checked every read reports, tools/sprint:1012
Visual regression: none — checked no UI files changed, tools/sprint:1
Portability: none — checked bash 3.2 forms only, tools/sprint:1008
Hygiene: none — checked scope against plan.md, plan.md:20
## Triage
Act On: none
Consider: none
Noted: none
Dismissed: none
## Verdict
YES
EOF
}
new_review "none — checked the shape check against both lists, tools/sprint:1020"
assert_contains "$("$SPRINT" check-review-notes "$model_id")" 'shape ok'
# t-70f2: a finding ending in the class tag passes the same shape check (the tag is read by canon-go finding-classes, never by this rule)
new_review "tools/sprint:12 — an oversized helper [severity: low · confidence: high · class: bloat]"
assert_contains "$("$SPRINT" check-review-notes "$model_id")" 'shape ok'
new_review "none"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'the "Correctness" `none` line must say what was checked'
new_review "none — checked the shape check against both lists, tools/sprint:1020"
grep -v '^Portability:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'no line for the "Portability" concern'
# a report that has one current-only label and is missing another is judged by the current list, not passed as old
new_review "none — checked the shape check against both lists, tools/sprint:1020"
grep -v '^Hygiene:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
mixed_out="$(run_fail "$SPRINT" check-review-notes "$model_id")"
assert_contains "$mixed_out" 'no line for the "Hygiene" concern'
# a report with an old-only label AND a current-only label is still judged by the current list; one with only the label both lists share is too
new_review "none — checked the shape check against both lists, tools/sprint:1020"
grep -v '^Hygiene:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
printf 'Scope creep: none — checked plan.md, plan.md:2\n' >> "$rn"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'no line for the "Hygiene" concern'
printf '# Review Notes\nModel: test-model\nChanged files: tools/sprint, tests/sprint.sh\n## Findings\nVisual regression: none — checked no UI files changed, tools/sprint:1\n' > "$rn"
shared_out="$(run_fail "$SPRINT" check-review-notes "$model_id")"
assert_contains "$shared_out" 'no line for the "Correctness" concern'
case "$shared_out" in *'"Scope creep"'*) fail "a report with only the shared label was judged by the old list" ;; esac
# t-f13a: every triage bucket needs a line, and the verdict must match Act On (YES exactly when `Act On: none`)
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
grep -v '^Noted:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'no line for the "Noted" triage bucket'
assert_contains "$(confirm_active; run_fail "$SPRINT" complete)" 'no line for the "Noted" triage bucket'
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
grep -v '^Act On:' "$rn" > "$rn.tmp" && mv "$rn.tmp" "$rn"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'no line for the "Act On" triage bucket'
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
sed -i.bak 's/^Act On: none$/Act On: tools\/sprint:12 — none of the callers check the exit code [severity: high · confidence: high]/' "$rn" && rm -f "$rn.bak"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'the verdict is YES but `Act On:` lists a finding'
sed -i.bak 's/^YES$/**YES**/' "$rn" && rm -f "$rn.bak"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'the verdict is YES but `Act On:` lists a finding'
sed -i.bak 's/^\*\*YES\*\*$/YES/' "$rn" && rm -f "$rn.bak"
sed -i.bak 's/^YES$/NO/' "$rn" && rm -f "$rn.bak"
assert_contains "$("$SPRINT" check-review-notes "$model_id")" 'shape ok'
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
sed -i.bak 's/^YES$/NO/' "$rn" && rm -f "$rn.bak"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'the verdict is NO but `Act On: none`'
# a well-formed report passes; a missing one is refused
good_review "tools/sprint, tests/sprint.sh" "none — checked plan.md Files vs diff, plan.md:20"
assert_contains "$("$SPRINT" check-review-notes "$model_id")" 'shape ok'
mv "$rn" "$rn.aside"
assert_contains "$(run_fail "$SPRINT" check-review-notes "$model_id")" 'not found'
mv "$rn.aside" "$rn"

# a fully-formed report — one real finding, the rest checked-none — satisfies both gates → closes.
# The paths merely START with n/na/empty (native/, empty-state.js) and the finding starts with
# "none" as a prefix (nonexistent…): neither may be read as an empty diff or an uncited none.
good_review "native/foo.c, empty-state.js" "nonexistent helper referenced, tools/sprint:12 [severity: low · confidence: med]"
model_complete_output="$(confirm_active; "$SPRINT" complete)"
assert_contains "$model_complete_output" "Sprint completed: $model_id"
mc="$(event_line close.confirmed "$model_id")"; [[ -n "$mc" ]] || fail "a real close left no close.confirmed"   # t-4c09: a plan with no Tier line: the event has no tier key, not an empty one
[[ "$mc" != *'"tier"'* ]] || fail "a plan without a tier wrote one: $mc"
assert_grep "^status: closed$" ".tickets/$model_id/ticket.md"


# ── eval_override (t-c0e6, t-7cd5): human-hand-edit-only, deliberately coarse
# tkt create seeds every new ticket with "eval_override: false" (t-7cd5) so the
# field is discoverable — but no tkt/sprint command ever WRITES "true"; flipping
# it to true still requires a human hand-editing ticket.md directly. The CLI
# check is intentionally coarse (flag + at least one dated waiver present) —
# per-item waiver correctness is verified by a human at complete.md's steps
# 4-5, not re-derived mechanically here. A mechanical per-item check
# (text-matching, then position-based correlation) was built and abandoned as
# fundamentally unsound across five rounds of adversarial review (see
# DECISIONS.md) — every version shipped failed open.

# Freshly created ticket seeds eval_override: false (t-7cd5)
override_start_output="$("$SPRINT" start "eval_override coverage")"
override_id="$(printf '%s\n' "$override_start_output" | awk '/Sprint started:/ { print $3 }')"
assert_grep "^eval_override: false$" ".tickets/$override_id/ticket.md"

# eval_override: false (the seeded default) → unchanged fail-closed behavior
cat > ".tickets/$override_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$override_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$override_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] Some criterion. **Waived (partial):** live-API-only claim, user-approved waiver, 2026-07-11: cannot re-verify without real cost per run.
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | verdict: fail |
EOF
cat > ".tickets/$override_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
mkdir -p .claude
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-override","agent_type":"general-purpose","transcript_path":"/tmp/override.jsonl"}
EOF
cat > ".tickets/$override_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-override1
Model: test-model
## Verdict
fail: one criterion partial
EOF
no_override_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$no_override_output" "eval-report.md verdict is not pass"
assert_gate_notice "$no_override_output" eval-report.md evaluator

# eval_override: true, acceptance.md has a dated waiver → allowed (coarse check)
# ticket.md already has "eval_override: false" seeded by tkt create — replace it,
# don't insert a second line (a duplicate would let the first-match reader see
# "false" and silently defeat this test).
sed -i.bak 's/^eval_override: false$/eval_override: true/' ".tickets/$override_id/ticket.md"
rm -f ".tickets/$override_id/ticket.md.bak"
override_pass_output="$(confirm_active; "$SPRINT" complete)"
assert_contains "$override_pass_output" "Sprint completed: $override_id"
assert_grep "^status: closed$" ".tickets/$override_id/ticket.md"

# eval_override: true, but acceptance.md has NO waiver at all → still blocked
unwaived_start_output="$("$SPRINT" start "eval_override no waiver")"
unwaived_id="$(printf '%s\n' "$unwaived_start_output" | awk '/Sprint started:/ { print $3 }')"
sed -i.bak 's/^eval_override: false$/eval_override: true/' ".tickets/$unwaived_id/ticket.md"
rm -f ".tickets/$unwaived_id/ticket.md.bak"
cat > ".tickets/$unwaived_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$unwaived_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$unwaived_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] Some criterion with no waiver annotation at all.
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | verdict: fail |
EOF
cat > ".tickets/$unwaived_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".tickets/$unwaived_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-unwaived1
## Verdict
fail: one criterion not met, no waiver
EOF
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-unwaived","agent_type":"general-purpose","transcript_path":"/tmp/unwaived.jsonl"}
EOF
unwaived_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$unwaived_output" "no dated waiver on record"
[[ -f .tickets/ACTIVE ]] && "$TKT" close "$unwaived_id" --no-sprint >/dev/null

# eval_override: true, acceptance.md mentions "waiver" but never "waived" → still blocked
wrongword_start_output="$("$SPRINT" start "eval_override wrong word")"
wrongword_id="$(printf '%s\n' "$wrongword_start_output" | awk '/Sprint started:/ { print $3 }')"
sed -i.bak 's/^eval_override: false$/eval_override: true/' ".tickets/$wrongword_id/ticket.md"
rm -f ".tickets/$wrongword_id/ticket.md.bak"
cat > ".tickets/$wrongword_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$wrongword_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$wrongword_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] Some criterion mentions a waiver process but records no waiver decision, dated 2026-07-11.
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | verdict: fail |
EOF
cat > ".tickets/$wrongword_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".tickets/$wrongword_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-wrongword1
## Verdict
fail: one criterion not met
EOF
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-wrongword","agent_type":"general-purpose","transcript_path":"/tmp/wrongword.jsonl"}
EOF
wrongword_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$wrongword_output" "no dated waiver on record"
[[ -f .tickets/ACTIVE ]] && "$TKT" close "$wrongword_id" --no-sprint >/dev/null

# tools/tkt may only ever seed eval_override as the fixed "false" scaffolding
# string — it must never contain a code path that writes "true" (t-7cd5).
grep -qE 'eval_override' "$TKT" || fail "tools/tkt should seed eval_override: false on ticket creation, but the string is missing entirely"
# inline count, not `| grep -q … && fail`: under pipefail grep -q exits at the first match, SIGPIPEs the writer, and the guard can never fire
[ "$(grep -E 'eval_override' "$TKT" | grep -ci 'true')" -eq 0 ] || fail "tools/tkt must never write eval_override: true — that stays hand-edit-only by design"
mkdir -p nested/deeper
(
  cd nested/deeper
  nested_start_output="$("$SPRINT" start "Nested sprint")"
  nested_id="$(printf '%s\n' "$nested_start_output" | awk '/Sprint started:/ { print $3 }')"
  [[ -f "../../.tickets/$nested_id/ticket.md" ]] || fail "expected nested sprint to use project .tickets"
)
# Clean up ACTIVE left by the nested sprint (it wasn't completed in the subshell)
[[ -f .tickets/ACTIVE ]] && "$TKT" close "$(cat .tickets/ACTIVE)" --no-sprint >/dev/null

# sprint start <existing-id> works the existing ticket directly — no child created
existing_id="$("$TKT" create "pre-existing backlog ticket" -t task -p 3)"
ticket_count_before="$(find .tickets -name "ticket.md" | wc -l | tr -d ' ')"
resume_output="$("$SPRINT" start "$existing_id")"
ticket_count_after="$(find .tickets -name "ticket.md" | wc -l | tr -d ' ')"
assert_contains "$resume_output" "Sprint started: $existing_id"
assert_file_exists ".tickets/$existing_id/plan.md"
assert_file_exists ".tickets/$existing_id/acceptance.md"
[[ "$ticket_count_after" -eq "$ticket_count_before" ]] || fail "sprint start <id> must not create a new ticket (before: $ticket_count_before, after: $ticket_count_after)"
assert_grep "^status: in_progress$" ".tickets/$existing_id/ticket.md"
"$TKT" close "$existing_id" --no-sprint >/dev/null   # clear ACTIVE without needing acceptance sign-off

# partial ID resolution
partial_ticket_id="$("$TKT" create "partial id test ticket" -t task -p 3)"
# tkt matches ids by substring, so 3 chars of a random id can hit another ticket: widen until unique (t-11de)
partial_len=3
until "$TKT" show "${partial_ticket_id:2:$partial_len}" >/dev/null 2>&1; do
  (( partial_len < ${#partial_ticket_id} - 2 )) || fail "tkt show cannot resolve $partial_ticket_id even by its full hex"
  partial_len=$((partial_len + 1))
done
partial="${partial_ticket_id:2:$partial_len}"
partial_output="$("$SPRINT" start "$partial")"
assert_contains "$partial_output" "Sprint started: $partial_ticket_id"
"$TKT" close "$partial_ticket_id" --no-sprint >/dev/null

# sprint eval-verdict: increments eval_fail_count on fail, keeps it on pass (t-ecf8: lifetime count), warns on a fail at 3+
eval_id="$("$TKT" create "eval-verdict state machine test" -t task -p 3)"
assert_grep "^eval_fail_count: 0$" ".tickets/$eval_id/ticket.md"

echo "fail: first attempt" > ".tickets/$eval_id/eval-report.md"
v1="$("$SPRINT" eval-verdict "$eval_id")"
assert_contains "$v1" "eval_fail_count=1"
assert_grep "^eval_fail_count: 1$" ".tickets/$eval_id/ticket.md"

v2="$("$SPRINT" eval-verdict "$eval_id")"
assert_contains "$v2" "eval_fail_count=2"

echo "pass: fixed it" > ".tickets/$eval_id/eval-report.md"
v3="$("$SPRINT" eval-verdict "$eval_id" 2>&1)"
assert_eq "$eval_id: eval_fail_count=2" "$v3"
assert_grep "^eval_fail_count: 2$" ".tickets/$eval_id/ticket.md"

echo "fail: regressed" > ".tickets/$eval_id/eval-report.md"
v4="$("$SPRINT" eval-verdict "$eval_id" 2>&1)"
assert_contains "$v4" "eval_fail_count=3"
assert_contains "$v4" "failed 3 times on this ticket — retry budget exhausted"
assert_grep "^eval_fail_count: 3$" ".tickets/$eval_id/ticket.md"

echo "pass: fixed again" > ".tickets/$eval_id/eval-report.md"
v4b="$("$SPRINT" eval-verdict "$eval_id" 2>&1)"
assert_eq "$eval_id: eval_fail_count=3" "$v4b"                 # a pass at 3 keeps the count and prints no notice
assert_grep "^eval_fail_count: 3$" ".tickets/$eval_id/ticket.md"

# backward compat: a ticket.md predating this field gets it appended, not rejected
sed -i.bak '/^eval_fail_count: /d' ".tickets/$eval_id/ticket.md" && rm -f ".tickets/$eval_id/ticket.md.bak"
grep -q '^eval_fail_count:' ".tickets/$eval_id/ticket.md" && fail "expected eval_fail_count line removed for backward-compat test"
echo "fail: legacy ticket" > ".tickets/$eval_id/eval-report.md"
v5="$("$SPRINT" eval-verdict "$eval_id")"
assert_contains "$v5" "eval_fail_count=1"
assert_grep "^eval_fail_count: 1$" ".tickets/$eval_id/ticket.md"
"$TKT" close "$eval_id" --no-sprint >/dev/null

# --- Bugfix tier (t-4b2a): eval-only — must NOT be exempt from the evaluator gate ---
# Contrast with trivial: trivial skips the eval-report gate; bugfix must not, because
# bugfix keeps the binding evaluator (only the advisory reviewer is skipped agent-side).
bugfix_id="$("$SPRINT" start "bugfix tier keeps the evaluator" | awk '/Sprint started:/ { print $3 }')"

cat > ".tickets/$bugfix_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| fix | delivered |
EOF
cat > ".tickets/$bugfix_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] Bug fixed; independent invariant holds.
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| security-review | ran | no trust boundary touched |
| code-reviewer | ran | single-file fix |
EOF
cat > ".tickets/$bugfix_id/plan.md" <<'EOF'
# Plan
## Sign-off
Tier: bugfix | Risk: single logic file + covering test
- [x] Plan approved — proceed to implementation
## Approach
Fix the off-by-one in the split calc; the covering test asserts the independent invariant.
EOF
pin_plan ".tickets/$bugfix_id/plan.md"   # t-2bfe: approval is the pin

# Tier: bugfix + no eval-report → must be BLOCKED (bugfix keeps the binding evaluator)
bugfix_no_eval="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$bugfix_no_eval" "eval-report.md is missing"

# Flip the identical setup to Tier: trivial → the eval gate is now skipped and it closes,
# proving the contrast: trivial skips the evaluator, bugfix does not.
sed -i.bak 's/^Tier: bugfix .*/Tier: trivial | Risk: genuinely a one-liner/' ".tickets/$bugfix_id/plan.md" && rm -f ".tickets/$bugfix_id/plan.md.bak"
trivial_close="$(confirm_active; "$SPRINT" complete 2>&1 || true)"
assert_contains "$trivial_close" "closed"

# --- Wrapup Gates without a repo-check row, and an old table that still has one (t-0a7c): the gate is gone, neither form is an error ---
for gates_form in without with; do
  rc_id="$("$SPRINT" start "wrapup gates $gates_form repo-check row" | awk '/Sprint started:/ { print $3 }')"
  [[ "$rc_id" =~ ^t-[0-9a-f]{4}$ ]] || fail "sprint start gave no ticket id for the $gates_form repo-check case"
  printf '# Summary\n| Item | Status |\n|---|---|\n| x | delivered |\n' > ".tickets/$rc_id/summary.md"
  cat > ".tickets/$rc_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] Done.
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| security-review | ran | no trust boundary touched |
EOF
  [[ "$gates_form" == with ]] && printf '| repo-check | ran | written before the gate was removed |\n' >> ".tickets/$rc_id/acceptance.md"
  printf '# Plan\n## Sign-off\nTier: trivial | Risk: one-liner\n- [x] Plan approved — proceed to implementation\n## Approach\nNone needed.\n' > ".tickets/$rc_id/plan.md"
  git -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m fixture   # evidence.sh check needs a HEAD
  rc_evidence="$(CANON_TICKETS_DIR="$PWD/.tickets" "$SPRINT" check-evidence "$rc_id" 2>&1)" || fail "sprint check-evidence refused a Wrapup Gates table $gates_form a repo-check row: $rc_evidence"
  assert_contains "$rc_evidence" "check-evidence:"
  rc_close="$(confirm_active; "$SPRINT" complete 2>&1 || true)"
  assert_contains "$rc_close" "closed"
  [[ "$rc_close" != *"Wrapup Gates"* ]] || fail "sprint complete objected to a Wrapup Gates table $gates_form a repo-check row: $rc_close"
done
git update-ref -d "$(git symbolic-ref HEAD)"   # back to the fixture's no-commit state for the cases below

# --- sprint suggest-tier (t-b6a3): propose-only structural bugfix-tier classifier ---
# Isolated git fixtures (make_project's shared repo has no origin/main baseline).
# Asserts run in the MAIN shell, never inside a subshell, so `fail` exits the suite;
# only the `cd` is scoped inside command substitution.
st_git_init() {  # st_git_init <dir>
  git -C "$1" init -q
  git -C "$1" config user.email t@example.com
  git -C "$1" config user.name test
}

# Case 1: one modified logic file + a covering test → bugfix; and it writes nothing.
st_d1="$(mktemp -d)"
st_git_init "$st_d1"
mkdir -p "$st_d1/src" "$st_d1/tests"
echo 'a' > "$st_d1/src/foo.js"
git -C "$st_d1" add -A >/dev/null && git -C "$st_d1" commit -qm base
git -C "$st_d1" update-ref refs/remotes/origin/main HEAD
echo 'b' >> "$st_d1/src/foo.js"
echo 'covering test' > "$st_d1/tests/foo_test.sh"
git -C "$st_d1" add -A >/dev/null && git -C "$st_d1" commit -qm fix
st_bugfix="$(cd "$st_d1" && "$SPRINT" suggest-tier)"
assert_contains "$st_bugfix" "suggested tier: bugfix"
assert_contains "$st_bugfix" "covering test"
assert_contains "$st_bugfix" "propose-only"
assert_contains "$st_bugfix" "independent invariant"
# propose-only: the run must not create/modify any file (no Tier: written anywhere)
st_clean="$(cd "$st_d1" && git status --porcelain)"
assert_eq "" "$st_clean"
rm -rf "$st_d1"

# Case 2: an added non-test logic file → normal (new file beyond the test)
st_d2="$(mktemp -d)"
st_git_init "$st_d2"
mkdir -p "$st_d2/src"
echo 'a' > "$st_d2/src/foo.js"
git -C "$st_d2" add -A >/dev/null && git -C "$st_d2" commit -qm base
git -C "$st_d2" update-ref refs/remotes/origin/main HEAD
echo 'x' > "$st_d2/src/newmod.js"
git -C "$st_d2" add -A >/dev/null && git -C "$st_d2" commit -qm add
st_newfile="$(cd "$st_d2" && "$SPRINT" suggest-tier)"
assert_contains "$st_newfile" "suggested tier: normal"
assert_contains "$st_newfile" "new file beyond the test"
rm -rf "$st_d2"

# Case 3: two modified non-test logic files → normal (coordinated multi-file intent)
st_d3="$(mktemp -d)"
st_git_init "$st_d3"
mkdir -p "$st_d3/src"
echo 'a' > "$st_d3/src/foo.js"
echo 'a' > "$st_d3/src/bar.js"
git -C "$st_d3" add -A >/dev/null && git -C "$st_d3" commit -qm base
git -C "$st_d3" update-ref refs/remotes/origin/main HEAD
echo 'b' >> "$st_d3/src/foo.js"
echo 'b' >> "$st_d3/src/bar.js"
git -C "$st_d3" add -A >/dev/null && git -C "$st_d3" commit -qm two
st_multi="$(cd "$st_d3" && "$SPRINT" suggest-tier)"
assert_contains "$st_multi" "suggested tier: normal"
assert_contains "$st_multi" "coordinated multi-file intent"
rm -rf "$st_d3"

# Case 4: a build/test-infrastructure file in the diff → normal (infrastructure wiring)
st_d4="$(mktemp -d)"
st_git_init "$st_d4"
mkdir -p "$st_d4/src"
echo 'a' > "$st_d4/src/foo.js"
git -C "$st_d4" add -A >/dev/null && git -C "$st_d4" commit -qm base
git -C "$st_d4" update-ref refs/remotes/origin/main HEAD
echo 'b' >> "$st_d4/src/foo.js"
echo '{}' > "$st_d4/package.json"
git -C "$st_d4" add -A >/dev/null && git -C "$st_d4" commit -qm infra
st_infra="$(cd "$st_d4" && "$SPRINT" suggest-tier)"
assert_contains "$st_infra" "suggested tier: normal"
assert_contains "$st_infra" "test/build-infrastructure wiring"
rm -rf "$st_d4"

# Case 5: a hook/pipeline file in the diff → normal (hook/pipeline change)
st_d5="$(mktemp -d)"
st_git_init "$st_d5"
mkdir -p "$st_d5/src" "$st_d5/.github/workflows"
echo 'a' > "$st_d5/src/foo.js"
git -C "$st_d5" add -A >/dev/null && git -C "$st_d5" commit -qm base
git -C "$st_d5" update-ref refs/remotes/origin/main HEAD
echo 'b' >> "$st_d5/src/foo.js"
echo 'ci' > "$st_d5/.github/workflows/ci.yml"
git -C "$st_d5" add -A >/dev/null && git -C "$st_d5" commit -qm ci
st_hook="$(cd "$st_d5" && "$SPRINT" suggest-tier)"
assert_contains "$st_hook" "suggested tier: normal"
assert_contains "$st_hook" "hook/pipeline/post-commit change"
rm -rf "$st_d5"

# Case 6: no origin/main baseline → normal, exit 0 (decided by merge-base exit status)
st_d6="$(mktemp -d)"
st_git_init "$st_d6"
mkdir -p "$st_d6/src"
echo 'a' > "$st_d6/src/foo.js"
git -C "$st_d6" add -A >/dev/null && git -C "$st_d6" commit -qm base
if st_nobase="$(cd "$st_d6" && "$SPRINT" suggest-tier)"; then st_rc=0; else st_rc=$?; fi
assert_eq "0" "$st_rc"
assert_contains "$st_nobase" "suggested tier: normal"
assert_contains "$st_nobase" "no git baseline"
rm -rf "$st_d6"

# ── t-eabb: not-run is a first-class, non-coercible verdict ──────────────────
# _gate_eval_report_consistency: a `pass:` verdict contradicted by the report's
# own `not-run`/`partial` status row must block close. Structural self-consistency
# check (report's verdict token vs its own status tokens), not a semantic re-derive.
consist_start_output="$("$SPRINT" start "not-run consistency gate test")"
consist_id="$(printf '%s\n' "$consist_start_output" | awk '/Sprint started:/ { print $3 }')"
cat > ".tickets/$consist_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$consist_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$consist_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] item
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | pass |
EOF
cat > ".tickets/$consist_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".claude/subagent-runs.jsonl" <<'EOF'
{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-consist","agent_type":"general-purpose","transcript_path":"/tmp/consist.jsonl"}
EOF

# T1: pass: verdict + a `not-run` status row → blocked (naming the contradiction)
cat > ".tickets/$consist_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-consist1
Model: test-model
## Test Plan
| Item | Status | Notes |
|---|---|---|
| render the DOM and assert | not-run | no browser in eval env |
## Verdict
pass: all criteria met
EOF
notrun_verdict_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$notrun_verdict_output" "verdict is 'pass:' but a status row is graded 'not-run' or 'partial'"
assert_contains "$(last_rejected)" '"reason":"report_inconsistent"'
assert_gate_notice "$notrun_verdict_output" eval-report.md evaluator   # t-0231: invites editing the rows or the verdict

# T2: pass: verdict + a `partial` status row → blocked
cat > ".tickets/$consist_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-consist2
Model: test-model
## Criteria
| Criterion | Status | Evidence |
|---|---|---|
| feature works end to end | partial | only the happy path is wired |
## Verdict
pass: all criteria met
EOF
partial_verdict_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$partial_verdict_output" "verdict is 'pass:' but a status row is graded 'not-run' or 'partial'"
assert_gate_notice "$partial_verdict_output" eval-report.md evaluator

# T7: CRLF eval-report (Windows Git Bash) with pass: + not-run → still blocked
printf '# Eval Report\r\nevaluator-run-id: 1000000000-consist3\r\nModel: test-model\r\n## Test Plan\r\n| Item | Status | Notes |\r\n|---|---|---|\r\n| run the suite | not-run | interpreter missing |\r\n## Verdict\r\npass: all criteria met\r\n' > ".tickets/$consist_id/eval-report.md"
crlf_verdict_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$crlf_verdict_output" "verdict is 'pass:' but a status row is graded 'not-run' or 'partial'"

# Final close: a `pass:` report whose status tables contain ONLY real tokens
# closes — and a `pass / fail / partial` TEMPLATE placeholder row must NOT trip the
# gate (only a bare whitespace-bounded token counts). This one successful close
# proves both T3 (a pass report with status tables closes) and the false-positive guard.
cat > ".tickets/$consist_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-consist5
Model: test-model
## Criteria
| Criterion | Status | Evidence |
|---|---|---|
| example row | pass / fail / partial | placeholder text, must not trip |
| real row | pass | acceptance.md:3 |
## Test Plan
| Item | Status | Notes |
|---|---|---|
| npm test | pass | ran green |
## Verdict
pass: all criteria met
EOF
consist_complete_output="$(confirm_active; "$SPRINT" complete)"
assert_contains "$consist_complete_output" "Sprint completed: $consist_id"
[[ "$consist_complete_output" == *"status row is graded"* ]] && fail "template placeholder 'pass / fail / partial' must not trip the not-run consistency gate: $consist_complete_output"
assert_grep "^status: closed$" ".tickets/$consist_id/ticket.md"

# T4: a fail: verdict WITH a not-run row is unchanged — _gate_eval_report_verdict
# blocks it first (no pass:), and the consistency gate is a no-op on the non-pass path.
consist2_start_output="$("$SPRINT" start "not-run fail-path unchanged test")"
consist2_id="$(printf '%s\n' "$consist2_start_output" | awk '/Sprint started:/ { print $3 }')"
cat > ".tickets/$consist2_id/plan.md" <<'EOF'
# Plan
## Sign-off
- [x] Plan approved
## Approach
test
EOF
pin_plan ".tickets/$consist2_id/plan.md"   # t-2bfe: approval is the pin
cat > ".tickets/$consist2_id/acceptance.md" <<'EOF'
# Acceptance
## Criteria
- [x] item
## Test Plan
- [x] npm test
## Wrapup Gates
| Gate | Status | Reason |
|------|--------|--------|
| eval | ran | fail |
EOF
cat > ".tickets/$consist2_id/summary.md" <<'EOF'
# Summary
| Item | Status |
|---|---|
| done | delivered |
EOF
cat > ".tickets/$consist2_id/eval-report.md" <<'EOF'
# Eval Report
evaluator-run-id: 1000000000-consist6
Model: test-model
## Test Plan
| Item | Status | Notes |
|---|---|---|
| render check | not-run | no browser |
## Verdict
fail: one item could not run
EOF
consist2_output="$(confirm_active; run_fail "$SPRINT" complete)"
assert_contains "$consist2_output" "eval-report.md verdict is not pass"
[[ -f .tickets/ACTIVE ]] && "$TKT" close "$consist2_id" --no-sprint >/dev/null

# ── t-01a4: sprint start's gate is per-worktree, not repo-wide ─────────────

sp_project="$(make_project)"
(cd "$sp_project" && git commit -q --allow-empty -m init)

(
  cd "$sp_project"
  main_out="$("$SPRINT" start "Main checkout ticket")"
  main_id="$(printf '%s\n' "$main_out" | awk '/Sprint started:/ { print $3 }')"

  # cmd_start writes .cockpit-cwd on a fresh start, matching worktree_root().
  assert_file_exists ".tickets/$main_id/.cockpit-cwd"
  assert_eq "$(pwd -P)" "$(cat ".tickets/$main_id/.cockpit-cwd")"

  # Same worktree (main checkout): a second sprint start is still blocked —
  # unchanged behavior for the dominant, common case.
  same_wt_blocked="$(run_fail "$SPRINT" start "Second in main checkout")"
  assert_contains "$same_wt_blocked" "Active sprint already exists:"

  # A different worktree: NOT blocked — the actual point of this ticket.
  sp_wt="$sp_project-worktrees/feat-x"
  mkdir -p "$(dirname "$sp_wt")"
  git worktree add -q -b sprint/feat-x "$sp_wt"
  wt_out="$(cd "$sp_wt" && "$SPRINT" start "Worktree ticket")"
  assert_contains "$wt_out" "Sprint started:"
  wt_id="$(printf '%s\n' "$wt_out" | awk '/Sprint started:/ { print $3 }')"
  assert_eq "$(cd "$sp_wt" && pwd -P)" "$(cat ".tickets/$wt_id/.cockpit-cwd")"

  # tkt current from EACH worktree resolves independently — the CLI-facing
  # proof that current_id()'s worktree-awareness and cmd_start's own binding
  # write interoperate correctly end to end.
  assert_contains "$("$TKT" current)" "$main_id"
  assert_contains "$(cd "$sp_wt" && "$TKT" current)" "$wt_id"

  git worktree remove -f "$sp_wt" >/dev/null 2>&1 || true
  "$TKT" close "$main_id" --no-sprint >/dev/null
  "$TKT" close "$wt_id" --no-sprint >/dev/null
)

rm -rf "$sp_project" "$sp_project-worktrees"

# ── t-0231: eval-report.md must be backed by a real canon-evaluator transcript ──────────────────────────────
# Claude Code keeps every subagent's transcript (agent-<id>.jsonl) and meta (agent-<id>.meta.json) under
# <config>/projects/<slug>/<session>/subagents/. An agent cannot write those, so a hand-written report, however well formed
# and however it was logged, has nothing behind it. Fixture config root; CLAUDECODE=1 turns the check on.
tx_project="$(make_project)"
tx_cfg="$(mktemp -d)"
(
  cd "$tx_project"
  mkdir -p .claude
  export CLAUDECODE=1 CLAUDE_CONFIG_DIR="$tx_cfg"
  now="$(date +%s)"
  stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  gate_ticket() { # starts a sprint with every doc valid except the report; sets gid
    local out; out="$("$SPRINT" start "transcript gate $1")"
    gid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
    printf '# Plan\n## Sign-off\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$gid/plan.md"; pin_plan ".tickets/$gid/plan.md"
    printf '# Acceptance\n## Criteria\n- [x] item\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > ".tickets/$gid/acceptance.md"
    printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > ".tickets/$gid/summary.md"
    printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$stamp" > .claude/subagent-runs.jsonl
  }
  stamp_for() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
  touch_at() { touch -t "$(date -r "$2" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$2" +%Y%m%d%H%M.%S)" "$1"; }
  report() { # <run-id> <verdict line>
    printf '# Eval Report\nevaluator-run-id: %s\nModel: test-model\n## Verdict\n%s\n' "$1" "$2" > ".tickets/$gid/eval-report.md"
  }
  transcript() { # <name> <agentType> <text...>: a harness transcript + meta
    local d="$tx_cfg/projects/-proj/sess1/subagents"; mkdir -p "$d"
    printf '{"agentType": "%s", "description": "t"}\n' "$2" > "$d/agent-$1.meta.json"
    printf '%s\n' "${@:3}" > "$d/agent-$1.jsonl"
  }
  rid="$now-4242"

  gate_ticket blocked
  # (a) Claude Code is recognised (a subagents dir exists) and a genuine transcript exists, but the report's run-id was made up.
  transcript real canon-evaluator "evaluator-run-id: $now-9999" "$gid" "pass: all criteria met"
  report "$rid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"
  assert_contains "$out" "no canon-evaluator transcript"
  assert_contains "$(last_rejected)" '"reason":"missing_transcript"'
  assert_contains "$out" "$rid"
  assert_gate_notice "$out" eval-report.md evaluator
  # (b) the run-id is real but belongs to another ticket's run: the ticket id is not in the transcript.
  transcript real canon-evaluator "evaluator-run-id: $rid" "t-zzzz" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  # (c) the right text, but the dispatch was not a canon-evaluator.
  transcript real canon-reviewer "evaluator-run-id: $rid" "$gid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  transcript real general-purpose "evaluator-run-id: $rid" "$gid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  # (d) a genuine run said fail:, and the report was hand-flipped to pass:.
  transcript real canon-evaluator "evaluator-run-id: $rid" "$gid" "fail: criterion 2 not met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  # (e) the transcript is too old for the run-id (3 hours before it).
  transcript real canon-evaluator "evaluator-run-id: $rid" "$gid" "pass: all criteria met"
  touch -t "$(date -v-3H +%Y%m%d%H%M.%S 2>/dev/null || date -d '3 hours ago' +%Y%m%d%H%M.%S)" "$tx_cfg/projects/-proj/sess1/subagents/agent-real.jsonl"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  # (f) Claude Code is recognised but no evaluator transcript exists at all.
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"

  # (g) a genuine dispatch: the transcript carries the run-id, the ticket id and the verdict -> the close goes through
  transcript real canon-evaluator "evaluator-run-id: $rid" "cd .tickets/$gid" "pass: all criteria met"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"
  # ...even in a later session: transcripts of every session in the window count
  gate_ticket resumed
  rid2="$now-5151"; report "$rid2" "pass: all criteria met"
  mkdir -p "$tx_cfg/projects/-other/sess9/subagents"
  printf '{"agentType": "canon-evaluator"}\n' > "$tx_cfg/projects/-other/sess9/subagents/agent-old.meta.json"
  printf 'evaluator-run-id: %s\n%s\npass: all criteria met\n' "$rid2" "$gid" > "$tx_cfg/projects/-other/sess9/subagents/agent-old.jsonl"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"

  # (i) the documented fallback dispatches the evaluator as `Plan` when canon's agent files are not installed (complete.md step 3):
  # it counts only when its transcript shows the evaluator protocol; a Plan agent doing something else, or a reviewer, does not.
  gate_ticket planfallback; rid3="$now-3333"; report "$rid3" "pass: all criteria met"
  transcript real Plan "evaluator-run-id: $rid3" "$gid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  transcript real Plan "Read skills/sprint/reference/eval.md" "evaluator-run-id: $rid3" "$gid" "pass: all criteria met"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"
  # (i2) t-ff14: a read-only Plan fallback cannot write its report, and the main session must not type one: `sprint
  # relay-report` copies it byte for byte from the harness transcript (its SubagentHandback message), and the close then
  # verifies it as usual. A general-purpose transcript, or a Plan one that never read eval.md, is never relayed.
  gate_ticket relay; rid6="$now-6666"; rm -f ".tickets/$gid/eval-report.md" "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  jtranscript() { # <name> <agentType> <tool-input text>: Claude Code's real shape, the report in a SubagentHandback call
    local d="$tx_cfg/projects/-proj/sess1/subagents" body; mkdir -p "$d"
    printf '{"agentType": "%s"}\n' "$2" > "$d/agent-$1.meta.json"
    body="$(printf '%s' "$3" | awk '{ gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); printf "%s%s", (NR > 1 ? "\\n" : ""), $0 }')"
    { printf '{"type":"user","message":{"content":"Read skills/sprint/reference/eval.md for %s"}}\n' "$gid"
      printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Here is the report."}]}}\n'
      printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"SubagentHandback","input":{"message":"Notes first.\\n%s"}}]}}\n' "$body"
    } > "$d/agent-$1.jsonl"
  }
  rel="$(printf 'evaluator-run-id: %s\nModel: test-model\n## Verdict\npass: all criteria met' "$rid6")"
  jtranscript gp general-purpose "$rel"
  out="$(run_fail "$SPRINT" relay-report "$gid")"; assert_contains "$out" "no evaluator transcript for $gid"
  [[ ! -f ".tickets/$gid/eval-report.md" ]] || fail "relay-report wrote a report from a general-purpose transcript"
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  # a Plan agent that never read the evaluator protocol is not an evaluator
  jtranscript np Plan "$rel"; sed -i.bak 's#reference/eval.md#reference/other.md#' "$tx_cfg/projects/-proj/sess1/subagents/agent-np.jsonl"
  out="$(run_fail "$SPRINT" relay-report "$gid")"; assert_contains "$out" "no evaluator transcript for $gid"
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  # a Plan transcript that never names this ticket is another ticket's gate; one older than 3 hours is not the dispatch just finished
  jtranscript nt Plan "$rel"; sed -i.bak "s#$gid#t-other#g" "$tx_cfg/projects/-proj/sess1/subagents/agent-nt.jsonl"
  out="$(run_fail "$SPRINT" relay-report "$gid")"; assert_contains "$out" "no evaluator transcript for $gid"
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  jtranscript old Plan "$rel"; touch -t 200001010000 "$tx_cfg/projects/-proj/sess1/subagents/agent-old.jsonl"
  out="$(run_fail "$SPRINT" relay-report "$gid")"; assert_contains "$out" "no evaluator transcript for $gid"
  [[ ! -f ".tickets/$gid/eval-report.md" ]] || fail "relay-report wrote a report from a transcript older than 3 hours"
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  # an older board binary takes an unknown first word for a port and would start serving: relay asks --help first and refuses
  old_board="$(mktemp -d)/sprint-check"; printf '#!/bin/sh\n[ "$1" = --help ] && { echo "usage: sprint-check <port>"; exit 0; }\nsleep 30\n' > "$old_board"; chmod +x "$old_board"
  jtranscript pl Plan "$rel"
  t0=$SECONDS; out="$(SPRINT_CHECK_BIN="$old_board" run_fail "$SPRINT" relay-report "$gid")"
  assert_contains "$out" "predates relay-report"; (( SECONDS - t0 < 10 )) || fail "relay-report ran an old board instead of refusing"
  [[ ! -f ".tickets/$gid/eval-report.md" ]] || fail "relay-report wrote a report through an old board"
  out="$("$SPRINT" relay-report "$gid")"; assert_contains "$out" "relay-report: wrote"; assert_contains "$out" "(Plan)"
  assert_eq "$rel" "$(cat ".tickets/$gid/eval-report.md")"   # byte for byte, from the run-id line on
  [[ -z "$(event_line gate.finished "$gid")" ]] || fail "Claude Code's relay logged a gate.finished (t-e371: subagent-log owns it there)"
  # t-864c: a newer second-evaluator transcript (its dispatch names .tickets/<id>/eval-report-2.md) is never relayed as the binding report,
  # and `relay-report <id> evaluator2` relays only that one, into eval-report-2.md
  rel2="$(printf 'evaluator-run-id: %s\nModel: other-model\n## Verdict\nfail: criterion 2' "$rid6")"
  jtranscript s2 Plan "$rel2"; sed -i.bak "s#for $gid#for $gid; your report file is .tickets/$gid/eval-report-2.md#" "$tx_cfg/projects/-proj/sess1/subagents/agent-s2.jsonl"
  touch "$tx_cfg/projects/-proj/sess1/subagents/agent-s2.jsonl"   # the newest
  "$SPRINT" relay-report "$gid" >/dev/null
  assert_eq "$rel" "$(cat ".tickets/$gid/eval-report.md")"   # still the binding evaluator's
  "$SPRINT" relay-report "$gid" evaluator2 >/dev/null
  assert_eq "$rel2" "$(cat ".tickets/$gid/eval-report-2.md")"
  rm -f ".tickets/$gid/eval-report-2.md" "$tx_cfg/projects/-proj/sess1/subagents/agent-s2".*
  # a reviewer's report relays the same way, from its own heading (its last text message here, no hand-back call)
  d="$tx_cfg/projects/-proj/sess1/subagents"; printf '{"agentType": "Plan"}\n' > "$d/agent-rv.meta.json"
  printf '{"type":"user","message":{"content":"Read skills/sprint/reference/review.md for %s"}}\n{"type":"assistant","message":{"content":[{"type":"text","text":"# Review Notes\\n\\nTicket: `%s`\\n\\n## Verdict\\nYES"}]}}\n' "$gid" "$gid" > "$d/agent-rv.jsonl"
  "$SPRINT" relay-report "$gid" reviewer >/dev/null
  assert_eq "# Review Notes" "$(head -1 ".tickets/$gid/review-notes.md")"
  rm -f ".tickets/$gid/review-notes.md"   # this fixture's notes lack the close's required shape; the relay is what is tested
  # t-63c6: the spec check's review relays from its own transcript into spec-review.md; the reviewer's transcript is never taken for it
  out="$(run_fail "$SPRINT" relay-report "$gid" speccheck)"; assert_contains "$out" "no speccheck transcript for $gid"
  printf '{"agentType": "canon-spec-checker"}\n' > "$d/agent-sc.meta.json"
  printf '{"type":"user","message":{"content":"Read skills/sprint/reference/spec-check.md for %s"}}\n{"type":"assistant","message":{"content":[{"type":"text","text":"# Spec check: %s\\n\\n## Verdict\\nREADY"}]}}\n' "$gid" "$gid" > "$d/agent-sc.jsonl"
  "$SPRINT" relay-report "$gid" speccheck >/dev/null
  assert_eq "# Spec check: $gid" "$(head -1 ".tickets/$gid/spec-review.md")"
  rm -f ".tickets/$gid/spec-review.md"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"
  rm -f "$tx_cfg"/projects/-proj/sess1/subagents/agent-*
  # (j) a symlinked projects dir is searched as well as recognised
  gate_ticket symlinked; rid4="$now-4444"; report "$rid4" "pass: all criteria met"
  sym_real="$(mktemp -d)"; sym_cfg="$(mktemp -d)"; ln -s "$sym_real" "$sym_cfg/projects"
  mkdir -p "$sym_real/-p/s1/subagents"
  printf '{"agentType": "canon-evaluator"}\n' > "$sym_real/-p/s1/subagents/agent-x.meta.json"
  printf 'evaluator-run-id: %s\n%s\npass: all criteria met\n' "$rid4" "$gid" > "$sym_real/-p/s1/subagents/agent-x.jsonl"
  assert_contains "$(confirm_active; CLAUDE_CONFIG_DIR="$sym_cfg" "$SPRINT" complete 2>&1)" "Sprint completed"
  rm -rf "$sym_real" "$sym_cfg"
  # (k) a verdict line too short to verify: bare `pass:` is a substring of every evaluator transcript
  gate_ticket shortverdict; rid5="$now-5555"; report "$rid5" "pass:"
  transcript real canon-evaluator "evaluator-run-id: $rid5" "$gid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"
  assert_contains "$out" "too short to verify"
  assert_gate_notice "$out" eval-report.md evaluator
  "$TKT" close "$gid" --no-sprint >/dev/null   # a blocked scenario leaves its sprint active; the next one starts a new sprint
  # (l) the window's END edge: a transcript written more than an hour after the run-id does not count; one 5 minutes after does
  gate_ticket lateedge; old=$((now - 7200)); rid6="$old-6666"; report "$rid6" "pass: all criteria met"
  printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$(stamp_for "$old")" > .claude/subagent-runs.jsonl
  transcript real canon-evaluator "evaluator-run-id: $rid6" "$gid" "pass: all criteria met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"   # its mtime is now: 2 hours after the run-id
  touch_at "$tx_cfg/projects/-proj/sess1/subagents/agent-real.jsonl" $((old + 300))
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"
  # (m) a millisecond run-id (13 digits, eval.md says never, but t-bdfb tolerates it) is normalised for the window too
  gate_ticket millis; rid7="${now}000-7777"; report "$rid7" "pass: all criteria met"
  transcript real canon-evaluator "evaluator-run-id: $rid7" "$gid" "pass: all criteria met"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"

  # (n) EVERY verdict line must be backed: the verdict gate accepts any `^pass:` line, so a `pass:` appended under a genuine `fail:`
  # must not ride on the transcript's `fail:` (the check once looked only at the first verdict line).
  gate_ticket appended; rid8="$now-8888"
  printf '# Eval Report\nevaluator-run-id: %s\nModel: test-model\n## Verdict\nfail: criterion 2 not met\npass: all criteria met\n' "$rid8" > ".tickets/$gid/eval-report.md"
  transcript real canon-evaluator "evaluator-run-id: $rid8" "$gid" "fail: criterion 2 not met"
  out="$(confirm_active; run_fail "$SPRINT" complete)"; assert_contains "$out" "no canon-evaluator transcript"
  "$TKT" close "$gid" --no-sprint >/dev/null
  # (o) a terse but real verdict (eval.md asks for a sentence, real evaluators have written `pass: true`) still verifies; only a
  # line too short to be distinctive (bare `pass:`, case (k)) is refused
  gate_ticket terse; rid9="$now-9999"; report "$rid9" "pass: true"
  transcript real canon-evaluator "evaluator-run-id: $rid9" "$gid" "pass: true"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"

  # (p) a short `fail:` line cannot pass the verdict gate on its own, so the length rule skips it instead of blocking: a real evaluator
  # that wrote a terse `fail: x` next to a verified `pass:` line is not refused for the short one.
  gate_ticket shortfail; rid10="$now-1010"
  printf '# Eval Report\nevaluator-run-id: %s\nModel: test-model\n## Verdict\npass: all criteria met\nfail: x\n' "$rid10" > ".tickets/$gid/eval-report.md"
  transcript real canon-evaluator "evaluator-run-id: $rid10" "$gid" "pass: all criteria met"
  assert_contains "$(confirm_active; "$SPRINT" complete 2>&1)" "Sprint completed"

  # (h) fail open: not Claude Code (no CLAUDECODE), or Claude Code with a layout never seen (no subagents dir anywhere).
  gate_ticket noclaude; report "$now-1111" "pass: all criteria met"
  assert_contains "$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" "transcript check skipped"
  gate_ticket nolayout; report "$now-2222" "pass: all criteria met"
  empty_cfg="$(mktemp -d)"
  assert_contains "$(confirm_active; CLAUDE_CONFIG_DIR="$empty_cfg" "$SPRINT" complete 2>&1)" "transcript check skipped"
  rm -rf "$empty_cfg"
)
rm -rf "$tx_project" "$tx_cfg"

# t-1b74: a stale evaluator report. The report records the commit it graded (graded-head:), and `sprint complete` refuses when a
# tracked file outside the late-doc/artifact allow-list differs from that commit; honest path easy, a forgotten re-grade loud.
fr_project="$(make_project)"
(
  cd "$fr_project"
  git config user.email t@example.com; git config user.name test
  mkdir -p .claude src dist tools
  echo 'a' > src/app.js; echo '# L' > LEARNINGS.md; echo 'z' > dist/a.zip; echo 'x' > tools/cockpit-daemon-win.exe
  git add -A >/dev/null && git commit -qm base
  now="$(date +%s)"; stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fr_ticket() { # starts a sprint with every doc valid except the report; sets fid
    local out; out="$("$SPRINT" start "stale eval $1")"
    fid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
    printf '# Plan\n## Sign-off\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$fid/plan.md"; pin_plan ".tickets/$fid/plan.md"
    printf '# Acceptance\n## Criteria\n- [x] item\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > ".tickets/$fid/acceptance.md"
    printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > ".tickets/$fid/summary.md"
    printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$stamp" > .claude/subagent-runs.jsonl
  }
  fr_report() { # <graded-head value>...: a passing report that records each value as a graded-head line
    { printf '# Eval Report\nevaluator-run-id: %s\n' "$now-7000"; local g; for g in "$@"; do printf 'graded-head: %s\n' "$g"; done
      printf 'Model: test-model\n## Verdict\npass: all criteria met\n'; } > ".tickets/$fid/eval-report.md"
  }
  fr_complete() { confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1; }   # not Claude Code: the transcript check fails open, the rest still runs
  head0="$(git rev-parse HEAD)"

  fr_ticket missing; fr_report
  # a report without the line, two different values, and a value that is not a commit are each refused
  sed -i.bak '/^graded-head:/d' ".tickets/$fid/eval-report.md" && rm -f ".tickets/$fid/eval-report.md.bak"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "missing graded-head"; assert_gate_notice "$out" eval-report.md evaluator
  fr_report "$head0" "0000000000000000000000000000000000000001"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "more than one graded-head"; assert_gate_notice "$out" eval-report.md evaluator
  fr_report "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "is not a commit"; assert_gate_notice "$out" eval-report.md evaluator

  # a code commit after grading is stale, and eval_override does not bypass it
  fr_report "$head0"
  echo 'b' >> src/app.js; git add src/app.js; git commit -qm "code after grading"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"
  assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "src/app.js"; assert_contains "$out" "re-dispatch a fresh evaluator"
  assert_contains "$(event_line gate.rejected "$fid")" '"reason":"graded_head_stale"'
  assert_gate_notice "$out" eval-report.md evaluator
  sed -i.bak 's/^eval_override: false/eval_override: true/' ".tickets/$fid/ticket.md" && rm -f ".tickets/$fid/ticket.md.bak"
  printf '\nwaived 2026-01-01 test\n' >> ".tickets/$fid/acceptance.md"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"
  head1="$(git rev-parse HEAD)"

  # re-graded at the new HEAD: only late docs, hook-built artifacts and untracked files differ afterwards, which is allowed
  "$TKT" close "$fid" --no-sprint >/dev/null
  fr_ticket late; fr_report "$head1"
  echo '| row |' >> LEARNINGS.md; git add LEARNINGS.md; git commit -qm "learnings"
  echo 'narrative' > HANDOFF.md; echo '| d |' > DECISIONS.md; echo '| a |' > DECISIONS-archive.md   # t-2a95: the close's own docs (MERGE_SAFE_CLOSE_ALT)
  git add -f HANDOFF.md DECISIONS.md DECISIONS-archive.md; git commit -qm "close docs"
  mkdir -p docs; echo n > docs/HANDOFF.md; git add docs/HANDOFF.md; git commit -qm "a nested HANDOFF.md"   # not the close's doc: refused
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "docs/HANDOFF.md"
  git reset -q --hard HEAD~1
  echo 'zz' > dist/a.zip; git add dist; git commit -qm "hook artifacts"
  echo 'scratch' > untracked-scratch.txt
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # a tracked exe changed after grading is stale now: no hook commits those any more (t-9383)
  fr_ticket exe; fr_report "$(git rev-parse HEAD)"
  echo 'changed' > tools/cockpit-daemon-win.exe; git add tools; git commit -qm "exe changed"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tools/cockpit-daemon-win.exe"
  git reset -q --hard HEAD~1
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # an uncommitted edit to a tracked code file is stale too
  fr_ticket dirty; fr_report "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git checkout -q src/app.js
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # t-8d28: the advisory skill-eval gate appends a TRACKED skills/<name>/evals/history.jsonl line, so it must run and be committed before
  # the evaluator grades (complete.md step 1): a line committed after grading is stale; one committed before it is not.
  mkdir -p skills/alpha/evals; echo '{"evals":[]}' > skills/alpha/evals/evals.json; : > skills/alpha/evals/history.jsonl
  git add skills >/dev/null; git commit -qm "skill with evals"
  fr_ticket hist; fr_report "$(git rev-parse HEAD)"
  echo '{"date":"2026-10-09","model":"m","pass":1,"total":2}' >> skills/alpha/evals/history.jsonl; git add skills; git commit -qm "history after grading"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"
  assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "skills/alpha/evals/history.jsonl"
  fr_report "$(git rev-parse HEAD)"   # graded after the line was committed
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # t-7301: on Windows `git rev-parse --show-toplevel` spells the repo "C:/..." while the shell's `pwd -P` says "/tmp/...". The
  # gate compared the two, never matched, built a bogus pathspec and passed every stale edit (failed open). A git stub that
  # rewrites only the `git -C <project> rev-parse --show-toplevel` answer (the compared one; a C:/ root would not exist off Windows) reproduces the mismatch on any OS; the refusal must hold under it.
  wgit="$(mktemp -d)"; REAL_GIT="$(command -v git)"; export REAL_GIT
  cat > "$wgit/git" <<'STUB'
#!/bin/sh
for a in "$@"; do
  if [ "$1" = -C ] && [ "$a" = --show-toplevel ]; then printf 'C:%s\n' "$("$REAL_GIT" "$@")"; exit 0; fi
done
exec "$REAL_GIT" "$@"
STUB
  chmod +x "$wgit/git"
  fr_ticket winpath; fr_report "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js
  out="$(confirm_active; run_fail env -u CLAUDECODE PATH="$wgit:$PATH" "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git checkout -q src/app.js
  assert_contains "$(PATH="$wgit:$PATH" fr_complete)" "Sprint completed: $fid"
  rm -rf "$wgit"; unset REAL_GIT

  # graded-head must be a full hex commit sha: an abbreviation or a ref name is refused (HEAD would hide committed changes)
  # t-2dc4: and says so, never "not a commit" (a short hash resolves in git; ToDo-Demo t-6x4z reran the evaluator on that message)
  fr_ticket refs; fr_report "$(git rev-parse --short HEAD)"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "is not a full commit hash: record the 40-character output of \`git rev-parse HEAD\`"
  [[ "$out" != *"is not a commit in this repository"* ]] || fail "a short graded-head must not read as 'not a commit in this repository': $out"
  fr_report "HEAD"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "graded-head 'HEAD' is not a full commit hash"

  # a tracked .tickets/ (consumer projects), AGENTS.md and any CLAUDE.md are written after grading by complete.md steps 6-7: allowed
  fr_report "$(git rev-parse HEAD)"
  mkdir -p docs; echo 'c' > AGENTS.md; echo 'c' > CLAUDE.md; echo 'c' > docs/CLAUDE.md
  git add -f -A .tickets AGENTS.md CLAUDE.md docs/CLAUDE.md; git commit -qm "ticket docs and convention files"
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # a rename counts through its old path; a non-ASCII code path is named verbatim; a long change list still gets the full message
  fr_ticket rename; fr_report "$(git rev-parse HEAD)"
  git mv src/app.js dist/app.js; git commit -qm "move code into dist"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git mv dist/app.js src/app.js; git commit -qm "move it back"
  fr_report "$(git rev-parse HEAD)"; printf 'q\n' > "é.js"; git add "é.js"; git commit -qm "non-ascii code"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "é.js"
  fr_report "$(git rev-parse HEAD)"; mkdir -p many
  for i in $(seq 1 500); do : > "many/file-$(printf '%0150d' "$i").js"; done
  git add many; git commit -qm "many files"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "500 file(s)"
)
rm -rf "$fr_project"

# t-1b74, t-9383: the post-commit hook commits no artifacts any more, so the allow-list must not exempt any (a change to a tracked exe after grading is stale)
grep -q 'ARTIFACT_PATHS' "$ROOT/scripts/install-hooks.sh" && fail "scripts/install-hooks.sh must not list hook artifacts any more (t-9383)"
[ "$(sed 's/\\//g' "$ROOT/tools/sprint" | grep -cE 'win\.exe')" -eq 0 ] || fail "tools/sprint's late-path list still exempts a Windows exe, which no hook commits any more"

# t-1b74: shared fixture for the repository-shape cases below
fr_gate_docs() { # <ticket dir> <jsonl file> <run-id> <graded-head>
  local t="$1"
  printf '# Plan\n## Sign-off\n- [x] Plan approved\n## Approach\ntest\n' > "$t/plan.md"; pin_plan "$t/plan.md"
  printf '# Acceptance\n## Criteria\n- [x] item\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > ""$t/acceptance.md""
  printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > "$t/summary.md"
  printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$2"
  printf '# Eval Report\nevaluator-run-id: %s\ngraded-head: %s\nModel: test-model\n## Verdict\npass: all criteria met\n' "$3" "$4" > "$t/eval-report.md"
}

# t-1b74: a sprint run from a linked worktree is graded against the worktree's own commits, not the main checkout's working tree
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b wtb "$wt_dir"
  cd "$wt_dir"; echo 'b' >> src/app.js; git add src/app.js; git commit -qm "work done in the worktree"
  out="$("$SPRINT" start "worktree stale eval")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs "$wt_main/.tickets/$wid" "$wt_main/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  # t-8f48, t-2906: a close in a linked worktree names the next step, Check & merge.
  assert_contains "$out" "Next: Check & merge on the board's card (or tkt merge $wid)"
  # t-ba62: the record lives in the main checkout here (no .tickets/ in the worktree), so nothing in this worktree is flagged
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "warned about the main checkout's files: $out"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-8f48: a tkt land worktree (branch land/<id>) ends with `tkt land --finish`, so its close does not name worktree-reset
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b land/t-0000 "$wt_dir"
  cd "$wt_dir"; echo 'b' >> src/app.js; git add src/app.js; git commit -qm "work done in the land worktree"
  out="$("$SPRINT" start "land worktree close")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs "$wt_main/.tickets/$wid" "$wt_main/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  [[ "$out" != *"tkt worktree-reset"* ]] || fail "a close in a land/ worktree named tkt worktree-reset"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-ba62: a project that tracks .tickets/ (the t-1bd9 rehearsal's shape): sprint start in the worktree makes DECISIONS.md and HANDOFF.md
# there, untracked, and the close names each one (prod path: sprint complete in a worktree, whose untracked record made
# tkt worktree-reset refuse); a tracked or ignored one is not named, and the close still succeeds.
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude .tickets; echo 'a' > src/app.js; : > .tickets/.keep; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b wtt "$wt_dir"
  cd "$wt_dir"; mkdir -p .claude
  out="$("$SPRINT" start "tracked tickets worktree")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  [[ -f "$wt_dir/DECISIONS.md" && -f "$wt_dir/HANDOFF.md" ]] || fail "fixture: sprint start did not make the record in the worktree"
  echo 'b' >> src/app.js; git add src/app.js ".tickets/$wid"; git commit -qm "work done in the worktree"
  fr_gate_docs "$wt_dir/.tickets/$wid" "$wt_dir/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  assert_contains "$out" "warning: DECISIONS.md is untracked in this worktree"
  assert_contains "$out" "warning: HANDOFF.md is untracked in this worktree"
  [[ "$out" != *"LEARNINGS.md is untracked"* ]] || fail "warned about a LEARNINGS.md that does not exist"
  # tracked and ignored: no warning
  out="$("$SPRINT" start "tracked tickets worktree 2")"; wid2="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  git add DECISIONS.md HANDOFF.md ".tickets/$wid" ".tickets/$wid2"; git commit -qm "the record"
  echo 'x' > LEARNINGS.md; echo 'LEARNINGS.md' >> "$(git rev-parse --git-common-dir)/info/exclude"
  fr_gate_docs "$wt_dir/.tickets/$wid2" "$wt_dir/.claude/subagent-runs.jsonl" "$(date +%s)-7001" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid2"
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "warned about a tracked or ignored record: $out"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-1b74: a project that is a subdirectory of a larger repository is graded on its own subtree only
sub_top="$(make_project)"
(
  cd "$sub_top"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/src other proj/.tickets proj/.claude; echo 'a' > proj/src/app.js; echo 'a' > other/x.js; git add -A >/dev/null && git commit -qm base
  cd proj
  out="$("$SPRINT" start "subtree stale eval")"; sid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  echo 'b' >> ../other/x.js; git add ../other/x.js; git commit -qm "outside the project"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $sid"
  [[ "$out" != *"tkt worktree-reset"* ]] || fail "a close in the main checkout named tkt worktree-reset"   # t-8f48
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "the main checkout's close warned about an untracked record"   # t-ba62
  out="$("$SPRINT" start "subtree stale eval 2")"; sid2="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid2" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js; git add src/app.js; git commit -qm "inside the project"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "src/app.js"
)
rm -rf "$sub_top"

# t-1b74: a folder without git has nothing to compare, so the gate is skipped and a report without graded-head closes
ng_dir="$(mktemp -d)"
(
  cd "$ng_dir"; mkdir -p .claude
  out="$("$SPRINT" start "no git stale eval")"; nid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$nid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "ignored"
  sed -i.bak '/^graded-head:/d' ".tickets/$nid/eval-report.md" && rm -f ".tickets/$nid/eval-report.md.bak"
  assert_contains "$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" "Sprint completed: $nid"
)
rm -rf "$ng_dir"

# t-52f0: registering skills edits the project's tracked .gitignore (and .gitattributes) and leaves it uncommitted, so a fresh project's
# first close was refused as stale. Exactly canon's own setup lines may differ from graded-head; anything else in those files still refuses.
# The canon edits come from the real writers (tools/skills/project.sh, prompts.sh), never from a copied list.
canon_setup() { # <project dir> [mirror|worktree]: what skills registration (default), a project with its own .claude/agents (mirror),
  # or a new Cockpit worktree (worktree, the real link_worktree) does to the project's .gitignore and .gitattributes
  ( SKILLS_ROOT="$ROOT"; source "$ROOT/tools/skills/lib.sh"; source "$ROOT/tools/skills/project.sh"; source "$ROOT/tools/skills/prompts.sh"
    case "${2:-}" in
      mirror) _ensure_mirror_gitignored "$1" ;;
      worktree) link_worktree "$1" ;;
      *) _ensure_mirror_gitignored "$1"; _ensure_agents_link_gitignored "$1"; ensure_gitattributes "$1" ;;
    esac ) >/dev/null
}
cg_project="$(make_project)"
(
  cd "$cg_project"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; printf 'node_modules/\n' > .gitignore; printf '*.png binary\n' > .gitattributes
  git add -A >/dev/null && git commit -qm base
  cg_start() { # <title>: a sprint whose report grades the current HEAD; sets cid
    cid="$("$SPRINT" start "canon setup $1" | awk '/Sprint started:/ { print $3 }')"
    fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  }
  cg_refuses() { # <file> <case>: the close is refused and names <file>
    local out rc=0; out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"tracked files changed after the evaluator graded"*"$1"* ]] || fail "t-52f0 case '$2' was not refused naming $1: $out"
  }
  cg_refused() { cg_refuses "$@"; git checkout -q -- "$1"; }   # ... and the edit is then undone
  cg_closes() { # <case>
    local out; out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true
    [[ "$out" == *"Sprint completed: $cid"* ]] || fail "t-52f0 case '$1' did not close: $out"
  }

  # canon's lines, uncommitted: the reported case. The replay's scratch repo is gone afterwards, refused or not (TMPDIR pinned and empty)
  cg_tmp="$(mktemp -d)"
  cg_start uncommitted; canon_setup "$PWD"
  [[ "$(git status --porcelain -- .gitignore .gitattributes)" == *" M .gitattributes"*" M .gitignore"* ]] || fail "fixture: registration should leave both files modified: $(git status --porcelain)"
  echo 'secret.js' >> .gitignore; TMPDIR="$cg_tmp" cg_refuses .gitignore "canon lines plus another line, TMPDIR pinned"
  [ -z "$(ls -A "$cg_tmp")" ] || fail "t-52f0: a refused close left its scratch repo in TMPDIR: $(ls -A "$cg_tmp")"
  sed -i.bak '/^secret\.js$/d' .gitignore && rm -f .gitignore.bak
  TMPDIR="$cg_tmp" cg_closes "canon lines, uncommitted"
  [ -z "$(ls -A "$cg_tmp")" ] || fail "t-52f0: a passing close left its scratch repo in TMPDIR: $(ls -A "$cg_tmp")"
  rm -rf "$cg_tmp"
  # committed after grading, the same
  git add .gitignore .gitattributes; git commit -qm "canon setup"; git reset -q --hard HEAD~1
  cg_start committed; canon_setup "$PWD"; git add .gitignore .gitattributes; git commit -qm "canon setup"
  cg_closes "canon lines, committed after grading"
  git reset -q --hard HEAD~1

  # t-ae3b: Windows git (core.autocrlf=true) with a project .gitignore that is LF-only: the replayed old file comes back CRLF, canon's own
  # lines must still pass, and a real extra line must still refuse with the reason printed
  git config core.autocrlf true
  cg_start autocrlf-lf; canon_setup "$PWD"
  cg_closes "autocrlf=true, LF-only .gitignore, canon lines uncommitted"
  git reset -q --hard HEAD; git checkout -q -- . ; git config core.autocrlf true
  cg_start autocrlf-extra; canon_setup "$PWD"; echo 'secret.js' >> .gitignore
  cg_refuses .gitignore "autocrlf=true plus another line"
  [[ "$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" == *"differs from canon's own setup edit"*"secret.js"* ]] || fail "t-ae3b: a refused .gitignore did not say how it differs"
  git checkout -q -- .gitignore .gitattributes; cg_closes "autocrlf extra line undone"
  # a carriage return inside a line is not a line ending: it still refuses (the guard strips only a trailing one)
  cg_start autocrlf-midcr; canon_setup "$PWD"; sed -i.bak 's#^/\.agents/skills$#/.agents/sk\rills#' .gitignore && rm -f .gitignore.bak
  cg_refuses .gitignore "a carriage return inside a canon line"
  git checkout -q -- .gitignore .gitattributes; cg_closes "mid-line carriage return undone"; git config --unset core.autocrlf

  # any other line beside canon's, or instead of them, is refused, in either file
  cg_start refusals
  canon_setup "$PWD"; echo 'secret.js' >> .gitignore; cg_refused .gitignore "canon lines plus another line"; git checkout -q -- .gitattributes
  echo 'secret.js' >> .gitignore; cg_refused .gitignore "another line only"
  sed -i.bak '/node_modules/d' .gitignore && rm -f .gitignore.bak; cg_refused .gitignore "a user line removed"
  printf '/.claude/skills\nnode_modules/\nnode_modules/\n' > .gitignore; cg_refused .gitignore "a user line repeated"   # a user line repeated is not canon's
  git rm -q .gitignore; cg_refuses .gitignore "file deleted"; git reset -q HEAD .gitignore; git checkout -q -- .gitignore
  canon_setup "$PWD"; echo '*.js -diff' >> .gitattributes; cg_refused .gitattributes "attributes block plus another line"; git checkout -q -- .gitignore
  # only one line may come back verbatim (the newline fix): lines moved around are a change
  printf 'node_modules/\na\nb\nc\nd\n' > .gitignore; git add .gitignore; git commit -qm "more ignores"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf 'node_modules/\nb\na\nd\nc\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "lines moved twice"
  # a graded copy git cannot give (cat-file fails, or answers nothing) refuses rather than passing canon's lines unread
  cg_git="$(mktemp -d)"; REAL_GIT="$(command -v git)"; export REAL_GIT
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = --filters ] && { "$REAL_GIT" "$@"; exit 1; }; done\nexec "$REAL_GIT" "$@"\n' > "$cg_git/git"; chmod +x "$cg_git/git"
  canon_setup "$PWD"; PATH="$cg_git:$PATH" cg_refuses .gitignore "git cat-file fails"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = --filters ] && exit 0; done\nexec "$REAL_GIT" "$@"\n' > "$cg_git/git"
  PATH="$cg_git:$PATH" cg_refuses .gitignore "git cat-file answers nothing"
  git checkout -q -- .gitignore .gitattributes; rm -rf "$cg_git"; unset REAL_GIT
  if [[ "$(git config core.filemode)" == true ]]; then   # Git for Windows sets it false and sees no mode change at all
    chmod +x .gitignore; cg_refuses .gitignore "mode change"; chmod -x .gitignore
  fi
  # a nested .gitignore is not the project's own: canon never writes one, so its lines there are a change
  mkdir -p sub; printf 'x\n' > sub/.gitignore; git add sub; git commit -qm "nested ignore"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '/.claude/skills\n' >> sub/.gitignore; cg_refused sub/.gitignore "nested .gitignore"
  cg_closes "nested .gitignore committed before grading"

  # the older directory-only lines replaced in place, a last line without a newline, and a CRLF .gitattributes
  printf 'node_modules/\n/.claude/skills/\n/.agents/skills/\n' > .gitignore; printf 'dist' > .gitattributes
  git add .gitignore .gitattributes; git commit -qm "old canon lines, no final newline"
  cg_start oldlines; canon_setup "$PWD"
  [[ "$(cat .gitignore)" == *$'/.claude/skills\n'* && "$(cat .gitignore)" != *'skills/'* ]] || fail "fixture: the old lines should be replaced: $(cat .gitignore)"
  cg_closes "old slash lines replaced, attributes without final newline"
  printf 'dist' > .gitignore; printf '*.png binary\r\n' > .gitattributes; git add .gitignore .gitattributes; git commit -qm "crlf attributes"
  cg_start crlf; canon_setup "$PWD"
  grep -q $'eol=lf\r$' .gitattributes || fail "fixture: the canon block should follow the file's CRLF"
  cg_closes "ignore without final newline, CRLF attributes"

  # break-it (t-52f0): order decides both files, so one moved line is a change; the newline fix pairs only the last line
  printf '*.log\n!important.log\n' > .gitignore; printf '*.png binary\n*.png diff\n' > .gitattributes
  git add .gitignore .gitattributes; git commit -qm "order matters"
  cg_start breakit
  printf '!important.log\n*.log\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "one line moved, beside a canon line"
  printf '*.png diff\n*.png binary\n' > .gitattributes; cg_refused .gitattributes "attributes line moved"
  # the old directory line may go only when its replacement is there
  printf '*.log\n!important.log\n/.claude/skills/\n' > .gitignore; git add .gitignore; git commit -qm "old canon line"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '*.log\n!important.log\n' > .gitignore; cg_refused .gitignore "old canon line dropped, nothing in its place"
  # canon writes its block whole, and never over a *.sh rule the project already has
  printf '*.png binary\n*.png diff\n*.sh text eol=lf\n' > .gitattributes; cg_refused .gitattributes "a lone canon rule line"
  printf '*.sh binary\n' > .gitattributes; git add .gitattributes; git commit -qm "own sh rule"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '*.sh binary\n# canon:gitattributes:BEGIN\n# Shell scripts stay LF: bash can'"'"'t run CRLF, and Git for Windows checks out CRLF by default.\n*.sh text eol=lf\n# canon:gitattributes:END\n' > .gitattributes
  cg_refused .gitattributes "canon block over the project's own *.sh rule"
  cg_closes "break-it refusals restored"
  # canon's edit still passes under diff.interHunkContext, and on an attributes file that ends in a bare CR
  printf '/.claude/skills/\nnode_modules\n' > .gitignore; git add .gitignore; git commit -qm "old line"; git config diff.interHunkContext 1
  cg_start hunkctx; canon_setup "$PWD"; git checkout -q -- .gitattributes
  cg_closes "canon edit with diff.interHunkContext set"
  git config --unset diff.interHunkContext; git add .gitignore; git commit -qm "canon lines"
  printf '*.txt text\r' > .gitattributes; git add .gitattributes; git commit -qm "bare CR"
  cg_start barecr; canon_setup "$PWD"
  cg_closes "canon block on attributes ending in a bare CR"

  # break-it pass 2: canon's edit is replayed, so where a line goes and every CR count
  printf 'a\n/.claude/skills\n!/.claude/skills\n' > .gitignore
  printf '* -text\n' > .gitattributes; git add .gitignore .gitattributes; git commit -qm "negated mirror, own text rule"
  cg_start pass2
  printf 'a\n/.claude/skills\n!/.claude/skills\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "canon line re-added after its negation"
  printf '# canon:gitattributes:BEGIN\n# Shell scripts stay LF: bash can'"'"'t run CRLF, and Git for Windows checks out CRLF by default.\n*.sh text eol=lf\n# canon:gitattributes:END\n* -text\n' > .gitattributes
  cg_refused .gitattributes "canon block inserted above the project's rules"
  printf 'a\nfoo' > .gitignore; git add .gitignore; git commit -qm "no final newline"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  canon_setup "$PWD"; git checkout -q -- .gitattributes; perl -pi -e 's/^foo$/foo\r\r/' .gitignore   # canon's edit, plus two CRs
  [[ "$(od -c .gitignore)" == *'f   o   o  \r  \r  \n'* ]] || fail "fixture: expected foo<CR><CR> in .gitignore: $(od -c .gitignore)"
  cg_refused .gitignore "extra CRs on a line beside canon's edit"
  canon_setup "$PWD"; git checkout -q -- .gitattributes; mv .gitignore sneaky; ln -s sneaky .gitignore   # canon's exact bytes, behind a link
  cg_refuses .gitignore "symlinked .gitignore"; rm .gitignore sneaky; git checkout -q -- .gitignore
  cg_closes "pass 2 refusals restored"
  # the writers' own CR handling, an attributes rule that makes the diff binary, and a CRLF checkout (core.autocrlf, Git for Windows)
  printf '*.sh\r\r\n.gitignore -diff\n' > .gitattributes; git add .gitattributes; git commit -qm "odd attributes"
  cg_start oddattr; canon_setup "$PWD"
  cg_closes "canon edit beside a '*.sh<CR><CR>' line and a binary-diff .gitignore"
  git add .gitignore .gitattributes; git commit -qm "canon lines"
  printf 'node_modules/\n' > .gitignore; git add .gitignore; git commit -qm "plain ignore"
  git config core.autocrlf true; rm .gitignore; git checkout -q -- .gitignore
  [[ "$(od -c .gitignore)" == *'\r'* ]] || fail "fixture: core.autocrlf should check .gitignore out CRLF"
  cg_start autocrlf; canon_setup "$PWD"
  cg_closes "canon lines appended to a CRLF checkout"
  git config --unset core.autocrlf; rm .gitignore; git checkout -q -- .gitignore   # back to the LF checkout
  # a project with its own .claude/agents folder gets only the mirror lines; a new worktree gets the agents line first
  cg_start mirroronly; canon_setup "$PWD" mirror
  cg_closes "mirror lines only"
  git checkout -q -- .gitignore
  cg_start wtorder; canon_setup "$PWD" worktree
  [[ "$(cat .gitignore)" == *$'/.claude/agents\n/.claude/skills'* ]] || fail "fixture: link_worktree should add the agents line before the mirror lines: $(cat .gitignore)"
  cg_closes "worktree order (agents, then mirror)"
  git checkout -q -- .gitignore
)
rm -rf "$cg_project"

# t-52f0: a project inside a larger repository: its own .gitignore (proj/.gitignore from the repository root) is allowed the same lines
cs_top="$(make_project)"
(
  cd "$cs_top"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/src proj/.claude proj/.tickets; echo 'a' > proj/src/app.js; printf 'x\n' > proj/.gitignore; printf 'y\n' > .gitignore
  git add -A >/dev/null && git commit -qm base
  cd proj
  sid="$("$SPRINT" start "subtree canon setup" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  canon_setup "$PWD"
  # t-749b: the graded-head gate allows proj/.gitignore's canon lines; the full-suite stamp cannot be taken beside them (evidence.sh
  # exempts only the repo root's setup edits), so this close stops at the stamp gate, past the graded-head one
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true
  [[ "$out" != *"tracked files changed after the evaluator graded"* ]] || fail "t-52f0 case 'subtree project' refused the canon lines: $out"
  assert_contains "$out" "missed: test-stamp"
)
rm -rf "$cs_top"

# t-52f0 end to end, the user's path: a fresh project with a tracked .gitignore, registered through the real skills.sh add, closes its first sprint
e2e_dir="$(mktemp -d)"
(
  mkdir -p "$e2e_dir/home" "$e2e_dir/tmp" "$e2e_dir/proj"; touch "$e2e_dir/home/.zshrc"
  export HOME="$e2e_dir/home" CANON_HOME="$e2e_dir/home/.canon" XDG_CONFIG_HOME="$e2e_dir/home/.config" TMPDIR="$e2e_dir/tmp" SHELL=/bin/zsh SKILLS_SH_NO_TTY=1
  cd "$e2e_dir/proj"; git init -q; git config user.email t@example.com; git config user.name test
  printf 'node_modules/\n' > .gitignore; echo 'a' > app.js; git add .gitignore app.js; git commit -qm base
  "$SKILLS" add sprint "$e2e_dir/proj" >/dev/null 2>&1 || fail "skills.sh add sprint failed in the fixture"
  [[ "$(git status --porcelain -- .gitignore)" == " M .gitignore" ]] || fail "fixture: skills.sh add should leave .gitignore modified: $(git status --porcelain)"
  # t-323f: the seed turns the light check on, and with it confirm-close refuses an uncommitted tree (tests/sprint-light.sh); this case
  # is t-52f0's (canon's own .gitignore edit, uncommitted, never blocks the close), so it runs with the light check off
  sed -i.bak 's/^light-check: on$/light-check: off/' canon-config/pipeline.yaml && rm -f canon-config/pipeline.yaml.bak
  eid="$("$SPRINT" start "first close after setup" | awk '/Sprint started:/ { print $3 }')"
  mkdir -p .claude; fr_gate_docs ".tickets/$eid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true; [[ "$out" == *"Sprint completed: $eid"* ]] || fail "t-52f0 case 'real skills.sh add' did not close: $out"
)
rm -rf "$e2e_dir"

# t-262a: sprint status --json (same ticket object as `tkt show --json`).
jp_node() { node -e 'const j=JSON.parse(require("fs").readFileSync(0,"utf8"));const r=(function(j){return eval(process.argv[1])})(j);process.stdout.write(typeof r==="string"?r:JSON.stringify(r))' "$1"; }
js_project="$(make_project)"
(
  cd "$js_project"
  rc=0; out="$("$SPRINT" status --json 2>/dev/null)" || rc=$?
  [[ "$rc" -eq 1 ]] || fail "status --json with no active sprint: expected exit 1, got $rc"
  assert_eq '{"active":false}' "$out"
  rc=0; out="$("$SPRINT" status 2>/dev/null)" || rc=$?
  [[ "$rc" -eq 1 ]] || fail "status (text) with no active sprint: expected exit 1, got $rc"
  assert_eq "No active sprint." "$out"

  sid="$("$SPRINT" start 'Status "json" \ test' | awk '/Sprint started:/ { print $3 }')"
  out="$("$SPRINT" status --json)"
  assert_eq "true|$sid|in_progress|Status \"json\" \\ test|true,true,true" "$(printf '%s' "$out" | jp_node '[j.active,j.ticket.id,j.ticket.status,j.ticket.title,Object.values(j.files).join()].join("|")')"
  assert_eq "ticket.md,acceptance.md,plan.md" "$(printf '%s' "$out" | jp_node 'Object.keys(j.files).join()')"
  assert_eq "$("$TKT" show "$sid" --json)" "$(printf '%s' "$out" | jp_node 'j.ticket')" # same object (key order and all)
  rm -f ".tickets/$sid/plan.md"
  assert_eq "true,true,false" "$("$SPRINT" status --json | jp_node 'Object.values(j.files).join()')"
  text="$("$SPRINT" status)"
  assert_contains "$text" "Sprint files:"
  assert_contains "$text" "  [missing] "
  [[ "$text" != *'{'* ]] || fail "sprint status text mode printed JSON"
)
rm -rf "$js_project"
