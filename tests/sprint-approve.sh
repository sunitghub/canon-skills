#!/usr/bin/env bash
# sprint-approve — `sprint approve` pins ## Approach and the close plan gate refuses on drift (t-0865).
# Protects the sprint-close plan gate (_gate_plan_signoff).

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

project="$(make_project)"
trap 'rm -rf "$project"' EXIT
cd "$project"

id="$("$SPRINT" start "Pin approval" | awk '/Sprint started:/ { print $3 }')"
plan=".tickets/$id/plan.md"
cat > "$plan" <<'PLAN'
# Plan

## Sign-off
Tier: normal | Risk: low

- [ ] Plan approved — proceed to implementation

## Approach
Do the thing.

## Files
- tools/sprint
PLAN
spec_verdict ".tickets/$id"   # t-2bfe: approve waits for the spec check; its refusal is tested below

# The gate is called directly: a full `sprint complete` needs reviewer/evaluator reports.
# eval, not source <(...): macOS's bash 3.2 sources nothing from a process substitution.
gate() { ( eval "$(sed -n '/^_acceptance_section()/,/^}/p;/^_gate_plan_signoff()/,/^}/p;/^_approach_digest()/,/^}/p' "$SPRINT")"; _gate_plan_signoff "$id" "$plan" 2>&1 ); }

# 1. approve ticks the box and writes the pin under it
out="$("$SPRINT" approve "$id")"
assert_contains "$out" "pinned ## Approach"
assert_grep '^- \[x\] Plan approved' "$plan"
assert_grep '^Approved: sha256:[0-9a-f]{64} [0-9TZ:-]+$' "$plan"
first="$(grep -c '^Approved:' "$plan")"; assert_eq "1" "$first"
# t-2db7: approve writes plan.approved (the kind had no writer) and the main checkout's HANDOFF.md Recent activity shows it
assert_contains "$(event_line plan.approved "$id")" '"tier":"normal"'
assert_grep "· $id · plan approved \(normal\)$" HANDOFF.md
assert_contains "$("$SPRINT" recent)" "· $id · plan approved (normal)"

# 1b. t-1386: approve prints the pinned Approach and the graded Criteria back verbatim (comment lines dropped), then the re-approve line,
# so a commitment only the chat brief carried shows as missing before the build
acc=".tickets/$id/acceptance.md"; savedplan="$(cat "$plan")"
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\n<!-- template hint -->\n- Formula guard: prefix = + - @ with '"'"'\n\n## Files\n- x\n' > "$plan"
printf '# Acceptance\n\n## Criteria\n<!-- crit hint -->\n- [ ] When export runs, a cell starting with = gets a leading quote\n\n## Test Plan\n- [ ] t\n' > "$acc"
out="$("$SPRINT" approve "$id")"
assert_contains "$out" "You approved this ## Approach (the build follows it; the close checks it is unchanged):"$'\n'"- Formula guard: prefix = + - @ with '"
assert_contains "$out" "...and these ## Criteria (what the evaluator grades):"$'\n'"- [ ] When export runs, a cell starting with = gets a leading quote"
assert_contains "$out" "Anything your brief promised that is not above lives only in chat: add it to plan.md or acceptance.md, then run sprint approve $id again."
[[ "$out" != *"hint -->"* ]] || fail "a comment line was echoed: $out"
[[ "$out" != *"- [ ] t"* ]] || fail "the Test Plan was echoed as Criteria: $out"
# an empty Approach, empty Criteria, then no acceptance.md: (empty) / (none), exit 0, the pin written
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\n<!-- only a hint -->\n\n## Files\n- x\n' > "$plan"
printf '# Acceptance\n\n## Criteria\n<!-- hint -->\n\n## Test Plan\n- [ ] t\n' > "$acc"
out="$("$SPRINT" approve "$id")" || fail "approve failed on an empty Approach"
assert_contains "$out" "unchanged):"$'\n'"(empty)"; assert_contains "$out" "grades):"$'\n'"(none)"; assert_grep '^Approved: sha256:' "$plan"
rm -f "$acc"; sed -i.bak '/^Approved:/d; s/^- \[x\] Plan approved/- [ ] Plan approved/' "$plan"; rm -f "$plan.bak"
out="$("$SPRINT" approve "$id")" || fail "approve failed with no acceptance.md"
assert_contains "$out" "grades):"$'\n'"(none)"; assert_grep '^Approved: sha256:' "$plan"
printf '%s\n' "$savedplan" > "$plan"; "$SPRINT" approve "$id" >/dev/null

# 1c. t-def0: a labelled criterion no Test Plan line names gets one note; approval is never blocked. The cases call the function itself
# (stderr included, so an awk error fails them); two approvals prove the wiring.
eval "$(sed -n '/^_unnamed_labels()/,/^}/p' "$SPRINT")"; source "$ROOT/tools/ticket-root.sh"
said() { _unnamed_labels "$acc" 2>&1; }
note() { printf '# Acceptance\n\n## Criteria\n%b\n## Test Plan\n%b\n' "$1" "$2" > "$acc"; }
note '- [ ] C1. a\n- [ ] C2. b\n- [ ] C3. c\n- [ ] C4. d\n' '- [ ] C1 and C3: t\n'
out="$("$SPRINT" approve "$id" 2>&1)" || fail "approve failed with a gap: $out"; assert_contains "$out" $'\nNote: no Test Plan line names C2, C4\n'
for label in 'C2b.' '**C2b.**' 'C2b:' 'A12'; do
  note "- [ ] C1. a\n- [ ] $label b\n" '- [ ] C1: t\n'; bare="${label//[*.:]/}"; assert_eq "Note: no Test Plan line names $bare" "$(said)"
done
note '- [ ] C1. a\n- [ ] C2. b\n' '- [ ] C1: t\n- [ ] C2: u\n'                               # every label named
out="$("$SPRINT" approve "$id" 2>&1)" || fail "approve failed: $out"; [[ "$out" != *"Note: no Test Plan"* ]] || fail "a note with every label named: $out"
assert_eq "" "$(said)"
note '- [ ] a\n- [ ] b\n' '- [ ] C1: t\n'; assert_eq "" "$(said)"                        # no criterion labelled
note '- [ ] C1. a\n- [ ] C2. b\n' '- [ ] a test\n'; assert_eq "" "$(said)"               # the plan names none
for label in 'C2.' 'C2:' 'C2' '**C2.**'; do                                             # only a [manual] one unnamed
  note "- [ ] C1. a\n- [ ] $label [manual] b\n" '- [ ] C1: t\n'; assert_eq "" "$(said)"
done
note '- [ ] C1. a\n- [ ] C2. b\n- [ ] C2. again\n' '- [ ] C1: t\n'; assert_eq "Note: no Test Plan line names C2" "$(said)"   # a repeated label once
note '- [ ] C1. a\n- [ ] C1234. b\n- [ ] C2bc. c\n' '- [ ] C1: t\n'; assert_eq "" "$(said)"   # not labels: four digits, two letters
# ranges run over the labels in the order the criteria declare them
six='- [ ] C1. a\n- [ ] C2. b\n- [ ] C3. c\n- [ ] C6. d\n- [ ] C6b. e\n- [ ] C7. f\n'
for range in 'C1-C6b' 'C1–C6b' 'C1 to C6b' 'C1 - C6b'; do
  note "$six" "- [ ] $range: t\n"; assert_eq "Note: no Test Plan line names C7" "$(said)"
done
note "$six" '- [ ] C1, C6b: t\n'; assert_eq "Note: no Test Plan line names C2, C3, C6, C7" "$(said)"   # a list is not a range
# labels inside a fence are not read, on either side
note '- [ ] C1. a\n```\n- [ ] C9. fenced\n```\n- [ ] C2. b\n' '- [ ] C1: t\n```\nC2\n```\n'
assert_eq "Note: no Test Plan line names C2" "$(said)"
note '- [ ] C1. a\n- [ ] C2. b\n' '- [ ] C1: t\n\n## QA\n- [ ] C2\n'; assert_eq "Note: no Test Plan line names C2" "$(said)"   # only the Test Plan counts
note '- [ ] C1. a\n- [ ] C2. b\n- [ ] C3. c\n' '- [ ] C3: the pre-C3 case\n'; assert_eq "Note: no Test Plan line names C1, C2" "$(said)"   # a range needs two labels
note '- [x] C1. a\n* [X] C2. b\n  - [ ] C3. c\n' '- [ ] **C1**\n'; assert_eq "Note: no Test Plan line names C2, C3" "$(said)"   # ticked, * and indented boxes; a bold label
note '- [ ] C1. a\n  ```\n- [ ] C9. fenced\n  ```\n' '- [ ] C1\n'; assert_eq "" "$(said)"   # an indented fence
note '- [ ] C1. a\n- [ ] xC2. b\n- [ ] C3x-ray c\n' '- [ ] C1\n'; assert_eq "Note: no Test Plan line names C3x" "$(said)"   # a label starts the item
# headings: trailing space is fine, a longer title is another section
printf '## Criteria \n- [ ] C1. a\n- [ ] C2. b\n## Test Plan \n- [ ] C1\n' > "$acc"; assert_eq "Note: no Test Plan line names C2" "$(said)"
printf '## Criteria\n- [ ] C1. a\n- [ ] C2. b\n## Criteria notes\n- [ ] C9. x\n## Test Plan\n- [ ] C1\n## Test Plan later\n- [ ] C2\n' > "$acc"
assert_eq "Note: no Test Plan line names C2" "$(said)"
# 1d. t-def0 malformed input: silent or a note, never an error
rm -f "$acc"; assert_eq "" "$(said)"
: > "$acc"; assert_eq "" "$(said)"
printf '# Acceptance\r\n\r\n## Criteria\r\n- [ ] C1. a\r\n- [ ] C2. b\r\n- [ ] C3. [manual] c\r\n\r\n## Test Plan\r\n- [ ] C1\r\n' > "$acc"
assert_eq "Note: no Test Plan line names C2" "$(said)"
printf '## Criteria\n- [ ] C1. a\0b\n- [ ] C2. \377\376\n## Test Plan\n- [ ] C1 \0\n' > "$acc"; assert_eq "Note: no Test Plan line names C2" "$(said)"
{ printf '## Criteria\n- [ ] C1. a\n## Test Plan\n- [ ] C1\n'; head -c 1048576 /dev/zero | tr '\0' 'x'; } > "$acc"; assert_eq "" "$(said)"
# an acceptance.md that cannot be read never stops the approval
note '- [ ] C1. a\n' '- [ ] C1\n'; chmod 000 "$acc"
out="$("$SPRINT" approve "$id" 2>&1)" || { chmod 644 "$acc"; fail "an unreadable acceptance.md stopped the approval: $out"; }; chmod 644 "$acc"
printf '%s\n' "$savedplan" > "$plan"; "$SPRINT" approve "$id" >/dev/null

# 2. unchanged Approach passes
gate >/dev/null || fail "unchanged Approach must pass the plan gate"

# 3. Files-only (and Decisions) change passes
printf '\n- tests/sprint-approve.sh\n' >> "$plan"
gate >/dev/null || fail "a change only in ## Files must pass the plan gate"

# 4. changed Approach refuses and names sprint approve
sed -i.bak 's/Do the thing\./Do another thing./' "$plan"; rm -f "$plan.bak"
if out="$(gate)"; then fail "changed Approach must refuse"; fi
assert_contains "$out" "Approach changed after approval"
assert_contains "$out" "sprint approve $id"

# 5. re-approve updates the single Approved line and the gate passes again
"$SPRINT" approve "$id" >/dev/null
assert_eq "1" "$(grep -c '^Approved:' "$plan")"
gate >/dev/null || fail "re-approve must make the plan gate pass"

# 6. t-2bfe: a ticked box with no Approved: pin is not approved (it used to pass with a warning, t-0865)
sed -i.bak '/^Approved:/d' "$plan"; rm -f "$plan.bak"
if out="$(gate)"; then fail "a ticked box with no pin must refuse the close"; fi
assert_contains "$out" "Sprint $id cannot close: plan.md has no 'Approved: sha256:' pin; run sprint approve $id."
# ...and sprint start on a written plan with that ticked box (no pin) asks for approval, not "already approved" (sprint start's step 3)
p2="$(make_project)"; unpinned="$(sed '/^Approved:/d' "$plan")"
out="$(cd "$p2" && sid="$("$TKT" create "Ticked, not pinned" -t task -p 2)" && mkdir -p ".tickets/$sid" \
  && printf '%s\n' "$unpinned" > ".tickets/$sid/plan.md" && "$SPRINT" start "$sid")"
rm -rf "$p2"
assert_contains "$out" "3. Fill in plan.md — write the approach, then wait for explicit approval before coding."
[[ "$out" != *"already approved"* ]] || fail "a ticked box with no pin must not read as approved at sprint start: $out"

# 7. approve refuses a missing id, a missing plan, and a plan with no approval box
out="$(run_fail "$SPRINT" approve)"; assert_contains "$out" "Usage: sprint approve"
out="$(run_fail "$SPRINT" approve t-nope)"; assert_contains "$out" "no plan.md"
printf '# Plan\n\n## Sign-off\nTier: normal\n\n## Approach\nx\n\n## Files\n- [ ] Plan approved\n' > "$plan"   # box outside ## Sign-off
out="$(run_fail "$SPRINT" approve "$id")"; assert_contains "$out" "no '- [ ] Plan approved' box"
[[ "$out" != *"You approved"* ]] || fail "a refused approve echoed the plan: $out"

# 7b. t-9285: --ready answers what approve would (0 ready, 1 refused, 2 cannot check) and writes nothing. Protects tkt send-issue --dry-run.
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\nx\n' > "$plan"
ready() { local b; b="$(cd ".tickets/$id" && find . -type f -exec cksum {} + | sort)"; rc=0; out="$("$SPRINT" approve "$id" --ready 2>&1)" || rc=$?
  assert_eq "$b" "$(cd ".tickets/$id" && find . -type f -exec cksum {} + | sort)"; }
ready; assert_eq 0 "$rc"
mv ".tickets/$id/spec-review.md" "$project/keep.md"; ready; assert_eq 1 "$rc"; assert_contains "$out" "missed: spec-check "; mv "$project/keep.md" ".tickets/$id/spec-review.md"
rc=0; out="$(SPRINT_CHECK_BIN="$project/no-such-board" "$SPRINT" approve "$id" --ready 2>&1)" || rc=$?; assert_eq 2 "$rc"
sed -i.bak '/Plan approved/d' "$plan"; rm -f "$plan.bak"; ready; assert_eq 1 "$rc"; assert_contains "$out" "no '- [ ] Plan approved' box"

# 7c. t-836a (C7): control characters in plan.md or acceptance.md refuse approve and --ready, through approve-plan's verifies list
for bad in "$plan" ".tickets/$id/acceptance.md"; do
  cp "$bad" "$project/keep.md"; printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\nAdd \a x\n' > "$bad"
  ready; assert_eq 1 "$rc"; assert_contains "$out" "sprint approve: $id's planning files hold control characters"
  out="$(run_fail "$SPRINT" approve "$id")"; assert_contains "$out" "hold control characters"; assert_contains "$out" "sprint repair-escapes $id"
  mv "$project/keep.md" "$bad"
done

# 8. trailing spaces on Approach lines do not change the pin
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\nstep one\n' > "$plan"
"$SPRINT" approve "$id" >/dev/null
sed -i.bak 's/step one/step one   /' "$plan"; rm -f "$plan.bak"
gate >/dev/null || fail "trailing spaces in Approach must not trip the plan gate"

# 9. t-cc88: a capped file plan.md ## Files names prints one headroom line when under 10% is left (HANDOFF.md: 80 block-lines,
# tools/caps.tsv); exactly 10%, no row, an absent capped file and an older board print nothing; a failed read says so.
handoff() { { echo '<!-- canon:handoff:BEGIN -->'; for ((i = 0; i < $1; i++)); do echo "line $i"; done; echo '<!-- canon:handoff:END -->'; } > HANDOFF.md; }
approve_with() { printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\nstep one\n\n## Files\n%s\n' "$1" > "$plan"; "$SPRINT" approve "$id"; }
caplines() { awk '/^You approved this ## Approach/ { e = 1 } !e; /^Anything your brief promised/ { e = 0 }' <<< "$1" | grep -v '^Approved \|Build model\|^Models (\|^callers:\|^  ' || true; }   # t-1386: the echo is checked in 1b   # t-3425: the Build model line is checked below; t-2a21: the Models line in sprint-models-line.sh
echo notes > notes.md
handoff 75; out="$(approve_with '`HANDOFF.md`, `notes.md` (new)')"
assert_eq "HANDOFF.md: 75 of 80 lines, 5 left: make room first" "$(caplines "$out")"
assert_grep '^Approved: sha256:' "$plan"
# t-c990: the line also writes budget.warned with the row name, never the path; over the cap, budget.exceeded
assert_eq '"data":{"cap":"handoff","limit":"80","stage":"plan","ticket":"'"$id"'","unit":"lines","used":"75"}}' "$(sed -n 's/.*\("data":.*\)/\1/p' <<< "$(event_line budget.warned "$id")")"
handoff 82; out="$(approve_with '- HANDOFF.md.')"   # a bare bullet, a sentence's full stop
assert_eq "HANDOFF.md: 82 of 80 lines, over by 2: make room first" "$(caplines "$out")"
assert_contains "$(event_line budget.exceeded "$id")" '"cap":"handoff","limit":"80","stage":"plan"'
handoff 72; out="$(approve_with '`HANDOFF.md`')"; assert_eq "" "$(caplines "$out")"   # 8 left of 80: exactly 10%
warned() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"budget.warned"' | grep -cF "\"ticket\":\"$id\"" || true; }
assert_eq 1 "$(warned)"   # within the cap: no event
out="$(approve_with '`notes.md`, `LEARNINGS.md`')"; assert_eq "" "$(caplines "$out")"   # no row; a row whose file is absent
echo 'no markers' > HANDOFF.md; out="$(approve_with '`HANDOFF.md`')"
[[ "$(caplines "$out")" == "HANDOFF.md: cap not measured: caps: handoff: no <!-- canon:handoff:BEGIN -->"* ]] || fail "unmeasured cap: $out"
# an older board (no `caps` in --help) is never asked: it would take the word for a port and serve
stub="$(mktemp -d)"; trap 'rm -rf "$project" "$stub"' EXIT
printf '#!/usr/bin/env bash\n[[ "$1" == --help ]] && { echo "usage: sprint-check [port]"; exit 0; }\ntouch "%s/called"; sleep 30\n' "$stub" > "$stub/board"; chmod +x "$stub/board"
# t-2bfe: an older board has no walk either, so approve refuses before any caps call, naming canon update, nothing written
handoff 75; set +e; out="$(SPRINT_CHECK_BIN="$stub/board" approve_with '`HANDOFF.md`' 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "has no walk (run canon update)"; [[ ! -e "$stub/called" ]] || fail "an older board was called"
assert_grep '^- \[ \] Plan approved' "$plan"
# no board binary at all: the same refusal (the --help call fails under set -e)
set +e; out="$(SPRINT_CHECK_BIN="$stub/missing" approve_with '`HANDOFF.md`' 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "has no walk (run canon update)"; assert_grep '^- \[ \] Plan approved' "$plan"
# a CRLF plan.md still names its files
printf '# Plan\r\n\r\n## Sign-off\r\n- [ ] Plan approved\r\n\r\n## Approach\r\nstep one\r\n\r\n## Files\r\n- HANDOFF.md\r\n' > "$plan"
assert_eq "HANDOFF.md: 75 of 80 lines, 5 left: make room first" "$(caplines "$("$SPRINT" approve "$id")")"

# t-3425: approve names the Build model: the ticket's line first, else Admin's Build pick for the agent ($CANON_HOME's registry, read by
# canon-go stage-model); in the Cockpit it says the switch comes when the turn ends, elsewhere it gives the /model line; Pi gets none.
signoff() { printf '# Plan\n\n## Sign-off\n%s\n\n- [ ] Plan approved\n\n## Approach\nstep one\n' "$1" > "$plan"; }
buildline() { grep 'Build model' <<< "$1" || true; }
mkdir -p "$CANON_HOME/cockpit"
printf '%s' '{"defaults":{"build":{"claude":"claude-sonnet-5-5","copilot":"gpt-6"}},"models":{"anthropic":[{"id":"claude-sonnet-5-5","alias":"sonnet"}]}}' > "$CANON_HOME/cockpit/model-tiers.json"
signoff "Tier: normal | Build model: haiku"
assert_eq "Build model (the ticket's Build model line): haiku: switch with /model haiku" "$(buildline "$(COCKPIT_TICKET='' "$SPRINT" approve "$id")")"
signoff "Tier: normal"
assert_eq "This session switches to the Build model (sonnet, from Admin > Model tiers) when this turn ends: end your turn now." "$(buildline "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")")"
signoff "Tier: normal"
assert_eq "This session switches to the Build model (gpt-6, from Admin > Model tiers) when this turn ends: end your turn now." "$(buildline "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=copilot "$SPRINT" approve "$id")")"
# t-d48e: a Build model equal to the Plan model needs no switch and no stop (Economy picks one model for both); a different Plan model
# (Balanced: opus plans, sonnet builds) or no Plan pick still stops. Protects sprint approve's model line (canon-go stage-switch).
reg() { printf '{"defaults":{"plan":{"claude":"%s"},"build":{"claude":"claude-sonnet-5-5"}},"models":{"anthropic":[{"id":"claude-sonnet-5-5","alias":"sonnet"},{"id":"claude-opus-5-5","alias":"opus"}]}}' "$1" > "$CANON_HOME/cockpit/model-tiers.json"; }
signoff "Tier: normal"
reg claude-sonnet-5-5
out="$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")"
assert_eq "Build model: sonnet (from Admin > Model tiers), the same as the Plan model: keep building, do not end your turn." "$(buildline "$out")"
[[ "$out" != *"end your turn now"* ]] || fail "plan = build still says end your turn now: $out"
reg claude-opus-5-5
assert_eq "This session switches to the Build model (sonnet, from Admin > Model tiers) when this turn ends: end your turn now." "$(buildline "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")")"
signoff "Tier: normal | Plan model: haiku | Build model: haiku"
assert_eq "Build model: haiku (from the ticket's Build model line), the same as the Plan model: keep building, do not end your turn." "$(buildline "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")")"
signoff "Tier: normal | Plan model: claude-sonnet-5-5 | Build model: sonnet"   # an id and its alias are one model
assert_contains "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")" "keep building, do not end your turn."
reg claude-sonnet-5-5
signoff "Tier: normal"
assert_eq "Build model (Admin > Model tiers): sonnet: switch with /model sonnet" "$(buildline "$(COCKPIT_TICKET='' "$SPRINT" approve "$id")")"   # outside the Cockpit nothing applied the Plan model
stub="$(mktemp -d)"   # an older canon-go without stage-switch: the stop line, as before
printf '#!/bin/sh\ncase "$1" in --help) "%s" --help | grep -v stage-switch;; *) exec "%s" "$@";; esac\n' "$SPRINT_CHECK_BIN" "$SPRINT_CHECK_BIN" > "$stub/board"; chmod +x "$stub/board"
signoff "Tier: normal"
assert_eq "This session switches to the Build model (sonnet, from Admin > Model tiers) when this turn ends: end your turn now." "$(buildline "$(SPRINT_CHECK_BIN="$stub/board" COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")")"
rm -rf "$stub"
signoff "Tier: normal | Build model: haiku"
assert_eq "Build model: Pi has no /model, so this session keeps its model." "$(buildline "$(COCKPIT_TICKET="$id" COCKPIT_AGENT=pi "$SPRINT" approve "$id")")"
# outside the Cockpit a pi run gets no line, and approve still succeeds
signoff "Tier: normal | Build model: haiku"
out="$(COCKPIT_TICKET='' COCKPIT_AGENT=pi "$SPRINT" approve "$id")" || fail "approve failed for pi"
assert_eq "" "$(buildline "$out")"
# t-4025: once the close began (close.started after this sprint's start) the session already runs the Close model, so approve prints
# no Build line and no "end your turn now"; before the close it still prints the Build line. Protects sprint approve's model line.
signoff "Tier: normal | Build model: haiku"
out="$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")"
assert_contains "$out" "switches to the Build model (haiku, from the ticket's Build model line) when this turn ends: end your turn now."
"$SPRINT_CHECK_BIN" event close.started --source sprint --project "$PWD" "ticket=$id" </dev/null >/dev/null
out="$(COCKPIT_TICKET="$id" COCKPIT_AGENT=claude "$SPRINT" approve "$id")"
[[ "$out" != *"Build model"* && "$out" != *"end your turn now"* ]] || fail "approve after close.started printed a Build line: $out"
assert_contains "$out" "Approved $id"
# a leading-dash value is never offered as a model; with no Admin pick there is no line at all
printf '{}' > "$CANON_HOME/cockpit/model-tiers.json"
signoff "Tier: normal | Build model: --dangerously-skip-permissions"
assert_eq "" "$(buildline "$(COCKPIT_TICKET='' "$SPRINT" approve "$id")")"
assert_grep '^- \[x\] Plan approved' "$plan"

# t-2bfe: approve refuses while the spec check has not run (it was t-d826's warning, read past twice on Windows Copilot): exit 1,
# the missed line naming the fix, plan.md byte for byte as it was. Only when the pipeline runs it for this ticket:
# t-1a01: normal and trivial skip it (t-f38f: Lite is gone) (the plan's Tier decides); high-risk runs it, a project's off: does not lift that floor.
try() { set +e; err="$("$@" approve "$id" 2>&1)"; code=$?; set -e; }
refused() { assert_eq 1 "$code"; assert_eq "$before" "$(cksum < "$plan")"; assert_contains "$err" "$1"; [[ "$err" != *"You approved"* ]] || fail "a refused approve echoed the plan: $err"; }
printf '{}' > "$CANON_HOME/cockpit/model-tiers.json"
signoff "Tier: high-risk"; rm -f ".tickets/$id/spec-review.md"; before="$(cksum < "$plan")"
try "$SPRINT"; refused "sprint approve: $id is not approved: a step before approval has not run (nothing written)"
assert_contains "$err" "missed: spec-check — the spec check has not run: dispatch canon-spec-checker with sprint gate-prompt $id speccheck"
[[ "$err" != *relay-report* ]] || fail "the refusal names the Copilot relay outside Copilot: $err"
COPILOT_CLI=1 try "$SPRINT"; refused "sprint approve: under Copilot, when it returns: sprint relay-report $id speccheck"
printf '# Spec check: %s\n\n## Verdict\nREADY | GAPS — <one sentence>\n' "$id" > ".tickets/$id/spec-review.md"   # the unfilled template
try "$SPRINT"; refused "missed: spec-check"
spec_verdict ".tickets/$id"; try "$SPRINT"; assert_eq 0 "$code"; assert_grep '^Approved: sha256:' "$plan"
rm -f ".tickets/$id/spec-review.md"
# t-f38f: Lite is gone: a leftover demo: true skips nothing, so a high-risk plan is still refused without its spec check
awk 'NR==1 { print; print "demo: true"; next } 1' ".tickets/$id/ticket.md" > ".tickets/$id/ticket.tmp" && mv ".tickets/$id/ticket.tmp" ".tickets/$id/ticket.md"
signoff "Tier: high-risk"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "missed: spec-check"
awk '$0 != "demo: true"' ".tickets/$id/ticket.md" > ".tickets/$id/ticket.tmp" && mv ".tickets/$id/ticket.tmp" ".tickets/$id/ticket.md"
signoff "Tier: normal"; try "$SPRINT"; assert_eq 0 "$code"; rm -f ".tickets/$id/spec-review.md"   # t-1a01: normal tier skips the spec check
signoff "Tier: normal | Risk: x"; try "$SPRINT"; assert_eq 0 "$code"
signoff "Tier: high-risk"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "missed: spec-check"   # high-risk runs it (no verdict yet)
awk 'NR == 1 || !d && /^---$/ { if (NR > 1) { print "manual: true"; d = 1 } } { print }' ".tickets/$id/ticket.md" > "$plan.tk" && mv "$plan.tk" ".tickets/$id/ticket.md"
signoff "Tier: high-risk"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "missed: spec-check"   # high-risk runs it under the default
sed -i.bak '/^manual: true$/d' ".tickets/$id/ticket.md" && rm -f ".tickets/$id/ticket.md.bak"
mkdir -p canon-config; printf 'extends: canon-default\noff: [spec-check]\n' > canon-config/pipeline.yaml
signoff "Tier: normal"; try "$SPRINT"; assert_eq 0 "$code"   # the project's pipeline turns it off (normal tier: skipped anyway)
signoff "Tier: high-risk"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "missed: spec-check"   # the high-risk floor: off does not lift it
printf 'extends: canon-default\non: [spec-check]\n' > canon-config/pipeline.yaml
signoff "Tier: normal"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "missed: spec-check"   # on: runs it on every tier
printf 'not: [a, valid\n' > canon-config/pipeline.yaml   # a pipeline the reader refuses: never read as "nothing to check"
signoff "Tier: normal"; before="$(cksum < "$plan")"; try "$SPRINT"; refused "sprint approve: "
rm -rf canon-config
# an install with no tools/pipeline.sh cannot check: refused, never a guess
nopipe="$(mktemp -d)"; copy_canon_tree "$nopipe"; rm -f "$nopipe/tools/pipeline.sh"
signoff "Tier: normal"; before="$(cksum < "$plan")"; try "$nopipe/tools/sprint"; rm -rf "$nopipe"
refused "cannot check the steps before approval"

# t-4e09: --check is read-only: 0 while the pin matches ## Approach, 1 once the Approach changed, 2 with no pin; plan.md never changes.
# Prod path: tkt send-issue (carries the spec check only for an unchanged approved plan).
ck() { set +e; "$SPRINT" approve "$id" --check >/dev/null 2>&1; code=$?; set -e; }
spec_verdict ".tickets/$id"; signoff "Tier: normal"; try "$SPRINT"; assert_eq 0 "$code"; assert_grep '^Approved: sha256:' "$plan"
snap="$(cksum < "$plan")"; ck; assert_eq 0 "$code"; assert_eq "$snap" "$(cksum < "$plan")"
printf 'One more step.\n' >> "$plan"; snap="$(cksum < "$plan")"; ck; assert_eq 1 "$code"; assert_eq "$snap" "$(cksum < "$plan")"
grep -v '^Approved: sha256:' "$plan" > "$plan.tmp"; cat "$plan.tmp" > "$plan"; rm -f "$plan.tmp"
snap="$(cksum < "$plan")"; ck; assert_eq 2 "$code"; assert_eq "$snap" "$(cksum < "$plan")"
set +e; "$SPRINT" approve "$id" --chek >/dev/null 2>&1; code=$?; set -e; assert_eq 1 "$code"   # only --check is a second word

# t-7f89 C6: approve lists what uses the names ## Approach puts in backticks, says so when there are none, and a failing scan never stops it
printf 'zzcaller();\n' > zz.js; git add zz.js
# t-ec73: the result of the newest callers.listed event of one `when`
cl_result() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"callers.listed"' | grep -F "\"when\":\"$1\"" | tail -n 1 | sed -n 's/.*"result":"\([a-z]*\)".*/\1/p'; }
plan_with() { printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\n%s\n\n## Files\n- x\n' "$1" > "$plan"; }
plan_with 'Change `zzcaller` behind `--names`.'
out="$("$SPRINT" approve "$id")" || fail "approve failed: $out"; assert_contains "$out" "zz.js: zzcaller:1"; assert_eq listed "$(cl_result plan)"
plan_with 'Change `tools/x.sh`.'
out="$("$SPRINT" approve "$id")" || fail "approve failed: $out"; assert_contains "$out" "callers: the plan names no function, id or route"; assert_eq none "$(cl_result plan)"
nc="$(mktemp -d)"; cp -R "$TOOLS_DIR" "$nc/tools"; cp -R "$ROOT/skills" "$nc/skills"; rm "$nc/tools/callers.sh"
plan_with 'Change `zzcaller`.'
out="$("$nc/tools/sprint" approve "$id" 2>&1)" || fail "a missing callers.sh stopped the approval: $out"; assert_contains "$out" "callers: the list is missing"; assert_eq failed "$(cl_result plan)"
assert_grep '^Approved: sha256:' "$plan"; rm -rf "$nc"
echo "sprint-approve: ok"
