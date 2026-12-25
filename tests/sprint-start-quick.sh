#!/usr/bin/env bash
# sprint-start-quick — t-e6b7: `sprint start <id|"title"> --quick --criterion .. --file .. --test .. --approach ..`, the cheap path.
# It seeds the ticket, acceptance.md and plan.md from the arguments, prints only a short block ending in one yes/no, and never records
# the approval (no Approved: pin; sprint approve stays the person's). Every refusal (light check off, a project switching the spec check
# on for every sprint, a one-way planned file, a malformed argument) exits 1 before the ticket is created or started.
# On a quick ticket in a Cockpit session sprint approve does not say "end your turn now" (the 4-turn budget has no turn for it).
# Protects `sprint start` and `sprint approve` for every project with the light check on: the cheap path of t-e6b7.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
use_fresh_board "$work/bin"
export CANON_USER_TIER=balanced   # t-90c6: a project with no switch of its own runs the person's Model tier; pinned here, the tier cases below set their own
CANON_HOME="$work/home"; mkdir -p "$CANON_HOME"; export CANON_HOME   # the events count below must not move with another suite's run
TKT="$ROOT/tools/tkt"

project() {   # <light on|off> [extra pipeline line]
  local p; p="$(make_project)"; cd "$p"
  git config user.email t@t; git config user.name t
  printf '.tickets/\n.claude/\n' > .git/info/exclude
  mkdir canon-config; printf 'extends: canon-default\nlight-check: %s\n%s\n' "$1" "${2:-}" > canon-config/pipeline.yaml
  echo base > README; git add -A; git commit -qm base
}
run() { rc=0; out="$("$SPRINT" "$@" 2>&1)" || rc=$?; }
cockpit_approve() { rc=0; out="$(COCKPIT_TICKET="$1" "$SPRINT" approve "$1" 2>&1)" || rc=$?; }
tickets() { local n=0 f; for f in .tickets/*/ticket.md; do [[ -f "$f" ]] && n=$((n + 1)); done; echo "$n"; }
events() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | wc -l | tr -d ' ' || true; }
snapshot() { printf '%s|%s|%s' "$(tickets)" "$(events)" "$(git status --porcelain | wc -l | tr -d ' ')"; }
OK=(--criterion "A to-do with a due date shows it." --file src/app.js --test "npm test" --approach "Render the date in app.js.")
refused() {   # <reason fragment> <args...>: exit 1, the usage or reason, and nothing left behind
  local want="$1"; shift
  local before; before="$(snapshot)"
  run start "$@"
  assert_eq 1 "$rc" "refused: $*"; assert_contains "$out" "$want"
  assert_eq "$before" "$(snapshot)" "left something behind: $*"
}

# 1. C1/C2: a title seeds both files, the field and the event; no pin, no Start context, the yes/no is the last line
project on
run start "Show due dates" --quick "${OK[@]}"
assert_eq 0 "$rc" "quick start: $out"
id="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"; t=".tickets/$id"
assert_grep '^quick: true$' "$t/ticket.md"
assert_grep '^- \[ \] A to-do with a due date shows it\.$' "$t/acceptance.md"
assert_grep '^- \[ \] npm test$' "$t/acceptance.md"
assert_grep '^Tier: normal | Risk: two-way cheap path' "$t/plan.md"
assert_grep '^- \[ \] Plan approved' "$t/plan.md"
assert_grep '^Render the date in app.js\.$' "$t/plan.md"
assert_grep '^- src/app.js$' "$t/plan.md"
! grep -q 'Approved: sha256' "$t/plan.md" || fail "the quick start recorded an approval"
[[ "$out" != *"Start context"* && "$out" != *"Related decisions"* && "$out" != *"HANDOFF"* ]] || fail "the quick start printed the long start output: $out"
assert_eq "Ask the person this one yes/no, quoting the criteria; on a yes run sprint approve $id, then build: Approve these criteria and plan?" "$(tail -1 <<< "$out")"
assert_contains "$(event_line sprint.started "$id")" '"kind":"sprint.started"'

pin_build_model() { sed -i.bak '/^Tier: /s/$/ | Build model: sonnet/' ".tickets/$1/plan.md"; rm -f ".tickets/$1/plan.md.bak"; }   # the Admin registry is the user's, so the test names its own Build model
pin_build_model "$id"

# 2. sprint approve records the pin (the person's yes, then the command); in Cockpit a quick ticket is told to keep building
run approve "$id"; assert_eq 0 "$rc" "approve: $out"
assert_grep 'Approved: sha256:' "$t/plan.md"
[[ "$out" != *"end your turn now"* ]] || fail "a Cockpit-less approve printed the stop line"
cockpit_approve "$id"; assert_eq 0 "$rc" "cockpit approve: $out"
[[ "$out" != *"end your turn now"* ]] || fail "a quick ticket's Cockpit approve says end your turn now: $out"
assert_contains "$out" "keep building"

# 3. the same flag on a non-quick ticket whose Plan model differs (t-d48e: same-model stages stop for nothing) keeps today's line (approve prints it from the Cockpit env)
project on
run start "Plain ticket"; pid="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
printf '# Plan\n## Sign-off\nTier: normal | Risk: low | Plan model: opus | Build model: sonnet\n- [ ] Plan approved\n## Approach\ntest\n' > ".tickets/$pid/plan.md"
cockpit_approve "$pid"; assert_eq 0 "$rc" "cockpit approve: $out"
assert_contains "$out" "end your turn now"

# 4. C1: an existing ticket id works; one that already has planning files, or does not exist, is refused
project on
tid="$("$TKT" create "Existing" -t task -p 2)"
run start "$tid" --quick "${OK[@]}"; assert_eq 0 "$rc" "existing id: $out"
assert_grep '^quick: true$' ".tickets/$tid/ticket.md"
project on
tid="$("$TKT" create "Written" -t task -p 2)"; mkdir -p ".tickets/$tid"; printf '# Acceptance\n' > ".tickets/$tid/acceptance.md"
refused "already has planning files" "$tid" --quick "${OK[@]}"

# 5. C3: refusals leave nothing behind and name the normal start
project off
refused "the project's light check is off" "Off" --quick "${OK[@]}"
project on 'on: [spec-check]'
if [[ "$("$ROOT/tools/pipeline.sh" resolve --project . --full | awk -F'\t' '$2 == "spec-check" { print $4 }')" == all ]]; then
  refused "runs the spec check on every sprint" "Spec" --quick "${OK[@]}"
fi
project on
for f in db/migrations/001.sql schema.prisma .github/workflows/ci.yml src/auth/login.js lib/token.js; do
  refused "the planned files are one-way" "One way" --quick --criterion c --file "$f" --test t --approach a
done
refused "Use the normal sprint start" "One way" --quick --criterion c --file ok.js --file db/migrations/x.sql --test t --approach a

# 6. C4: malformed input, run before any gate: wrong shapes, empty, control characters, Unicode whitespace, half-typed ids and flags
project on
nb=$'\xc2\xa0'; ls2=$'\xe2\x80\xa8'
refused "all required" "Missing" --quick --criterion c --file f.js --test t
refused "all required" "Missing" --quick --criterion c --file f.js --approach a
refused "all required" "Missing" --quick
refused "unknown argument" "Both" --quick --lite "${OK[@]}"   # t-f38f: --lite is gone
refused "unknown argument" "Unknown" --quick --bogus x "${OK[@]}"
refused "needs a value" "Half" --quick --criterion
for bad in "" " " "$nb" "$nb$nb" $'a\nb' $'a\rb' $'a\tb' "a${ls2}b" "# heading" "x <!-- y" "x --> y"; do
  refused "is empty or unsafe" "Bad" --quick --criterion "$bad" --file f.js --test t --approach a
  refused "is empty or unsafe" "Bad" --quick --criterion c --file f.js --test "$bad" --approach a
  refused "unsafe" "Bad" --quick --criterion c --file f.js --test t --approach "$bad"
done
for badf in /abs/x.js ../x.js a/../b.js "a b.js" "a'b.js" 'a"b.js' 'a\b.js' $'a\nb.js' -x.js ""; do
  refused "plain relative path" "Badf" --quick --criterion c --file "$badf" --test t --approach a
done
refused "given twice" "Twice" --quick --criterion c --file f.js --test t --approach a --approach b
refused "no title or ticket id" "" --quick "${OK[@]}"
refused "first word must be a title" "-t" --quick "${OK[@]}"   # tkt create would read it as its own option
refused "no ticket t-" "t-" --quick "${OK[@]}"
refused "no ticket t-ab" "t-ab" --quick "${OK[@]}"

# 8. t-17be: a ticket marked Cheap path (quick: true, from the board) started the normal way (--quick refused it) loses the mark, and in
# a Cockpit session is told its session goes to the Plan model; outside Cockpit nothing is printed. A bare --quick is refused (the daemon's
# cheap prompt therefore tells the agent to give the four arguments). Protects the refusal path of the board's Cheap path option.
project on
tid="$("$TKT" create "Marked" -t task -p 2)"
sed -i.bak 's/^status: open$/status: open\nquick: true/' ".tickets/$tid/ticket.md"; rm -f ".tickets/$tid/ticket.md.bak"
refused "are all required" "$tid" --quick
mkdir -p ".tickets/$tid"; printf '# Plan\n## Sign-off\nTier: normal | Risk: low | Plan model: haiku\n- [ ] Plan approved\n## Approach\nx\n' > ".tickets/$tid/plan.md"
rc=0; out="$(COCKPIT_TICKET="$tid" "$SPRINT" start "$tid" 2>&1)" || rc=$?; assert_eq 0 "$rc" "normal start of a marked ticket: $out"
! grep -q '^quick:' ".tickets/$tid/ticket.md" || fail "the normal start left quick: on the ticket"
assert_contains "$out" "This session switches to the Plan model (haiku, from the ticket's Plan model line) when this turn ends: end your turn now."
# t-d48e: the same refusal when the ticket's Plan and Build models are one model: nothing to switch, so no stop line
project on
tid="$("$TKT" create "Marked same" -t task -p 2)"
sed -i.bak 's/^status: open$/status: open\nquick: true/' ".tickets/$tid/ticket.md"; rm -f ".tickets/$tid/ticket.md.bak"
mkdir -p ".tickets/$tid"; printf '# Plan\n## Sign-off\nTier: normal | Risk: low | Plan model: haiku | Build model: haiku\n- [ ] Plan approved\n## Approach\nx\n' > ".tickets/$tid/plan.md"
rc=0; out="$(COCKPIT_TICKET="$tid" "$SPRINT" start "$tid" 2>&1)" || rc=$?; assert_eq 0 "$rc" "normal start of a marked same-model ticket: $out"
assert_contains "$out" "Plan model: haiku (from the ticket's Plan model line), the same as the Build model: keep going, do not end your turn."
[[ "$out" != *"end your turn now"* ]] || fail "plan = build still says end your turn now: $out"
project on
tid="$("$TKT" create "Marked outside" -t task -p 2)"
sed -i.bak 's/^status: open$/status: open\nquick: true/' ".tickets/$tid/ticket.md"; rm -f ".tickets/$tid/ticket.md.bak"
run start "$tid"; assert_eq 0 "$rc" "normal start outside Cockpit: $out"
! grep -q '^quick:' ".tickets/$tid/ticket.md" || fail "the normal start left quick: on the ticket"
[[ "$out" != *"Plan model"* ]] || fail "a Cockpit-less start printed the Plan switch line: $out"

# 9. t-84b1: the tier in `extends:` decides it. Economy is on the cheap path with no light-check line (its default is on); Max has the light
# check off; Checker != builder runs the spec check on every sprint, so even with the light check on it is refused. Protects `sprint start
# --quick` for every project the board marks quick at create (internal/board cheapPathByTier uses the same two tests).
tier_project() {   # <pipeline.yaml text, printf %b> <the person's Model tier: t-90c6, a file of extends: alone runs it>
  export CANON_USER_TIER="$2"
  local p; p="$(make_project)"; cd "$p"
  git config user.email t@t; git config user.name t
  printf '.tickets/\n.claude/\n' > .git/info/exclude
  mkdir canon-config; printf '%b' "$1" > canon-config/pipeline.yaml
  echo base > README; git add -A; git commit -qm base
}
tier_project 'extends: economy\n' economy
run start "Economy cheap" --quick "${OK[@]}"
assert_eq 0 "$rc" "economy with no light-check line: $out"
assert_grep '^quick: true$' ".tickets/$(awk '/Sprint started:/ { print $3 }' <<< "$out")/ticket.md"
tier_project 'extends: economy\nlight-check: off\n' balanced
refused "the project's light check is off" "Economy light off" --quick "${OK[@]}"
tier_project 'extends: economy\non: [spec-check]\n' balanced
refused "runs the spec check on every sprint" "Economy spec" --quick "${OK[@]}"
tier_project 'extends: max\n' max
refused "the project's light check is off" "Max" --quick "${OK[@]}"
tier_project 'extends: checker-not-builder\nlight-check: on\n' balanced
refused "runs the spec check on every sprint" "Checker" --quick "${OK[@]}"
tier_project 'extends: balanced\n' balanced
refused "the project's light check is off" "Balanced" --quick "${OK[@]}"

# 8. t-9087: uncommitted tracked changes are named at start (normal and --quick) and nothing is committed or staged; untracked files,
# .tickets/, HANDOFF.md and canon's own setup lines are not named. Protects `sprint start`.
dirty_project() {
  local i; project on
  printf '# app\n' > AGENTS.md; mkdir -p .tickets; echo h > HANDOFF.md; echo t > .tickets/keep
  for i in 01 02 03 04 05 06 07 08 09 10 11 12; do echo a > "f$i"; done
  git add -f AGENTS.md HANDOFF.md .tickets/keep f??; git commit -qm files
  printf '<!-- AI-SKILLS:BEGIN -->\ncanon\n<!-- AI-SKILLS:END -->\n' >> AGENTS.md; echo x >> HANDOFF.md; echo x >> .tickets/keep; echo u > untracked
}
LINE="Uncommitted before this ticket: f01, f02, f03, f04, f05, f06, f07, f08, f09, f10, and 2 more. Ask the person whether to commit them on their own first."
state() { printf '%s|%s|%s' "$(git rev-parse HEAD)" "$(git diff --cached | cksum)" "$(git diff -- f?? canon-config | cksum)"; }
for mode in quick plain; do
  opts=(); [[ $mode == quick ]] && opts=(--quick "${OK[@]}")
  dirty_project; run start "Nothing of mine" ${opts[@]+"${opts[@]}"}; assert_eq 0 "$rc" "$mode: $out"
  [[ "$out" != *"Uncommitted before"* && "$out" != *"pipeline.yaml selects"* ]] || fail "t-9087 ($mode): canon's own or excluded files were named: $out"
  dirty_project; for f in f??; do echo b >> "$f"; done; before="$(state)"
  run start "Mine are dirty" ${opts[@]+"${opts[@]}"}; assert_eq 0 "$rc" "$mode: $out"
  [[ $'\n'"$out"$'\n' == *$'\n'"$LINE"$'\n'* ]] || fail "t-9087 ($mode): no exact line: $out"
  assert_eq "$before" "$(state)" "t-9087 ($mode): the start changed or staged a file"
  [[ $mode != quick ]] || assert_contains "$(tail -1 <<< "$out")" "Approve these criteria and plan?"
  wid="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
  run continue "$wid"; [[ "$out" != *"Uncommitted before"* && "$out" != *"pipeline.yaml selects"* ]] || fail "t-9087: sprint continue printed it: $out"
done
dirty_project; printf 'extends: economy\nlight-check: on\n' > canon-config/pipeline.yaml
run start "Template" --quick "${OK[@]}"; assert_eq 0 "$rc" "$out"
assert_contains "$out" "Uncommitted before this ticket: canon-config/pipeline.yaml."
assert_contains "$out" "canon-config/pipeline.yaml selects the economy template."
dirty_project; printf 'extends: ec\033\007onomy\nlight-check: on\n' > canon-config/pipeline.yaml
run start "Controls"; assert_contains "$out" "canon-config/pipeline.yaml selects the economy template."
[[ "$out" != *$'\033'* && "$out" != *$'\007'* ]] || fail "t-9087: a control character reached the output"
dirty_project; printf 'light-check: on\n' > canon-config/pipeline.yaml
run start "No extends"; assert_contains "$out" "canon-config/pipeline.yaml names no template (no extends: line)."
# a symlinked or deleted pipeline file is not read; C1 and bidi characters in a name print as ?; a failed git status says so
dirty_project; printf 'extends: economy\n' > elsewhere.yaml; rm canon-config/pipeline.yaml; ln -s ../elsewhere.yaml canon-config/pipeline.yaml
run start "Symlinked"; assert_contains "$out" "canon-config/pipeline.yaml names no template (missing or not a regular file)."
dirty_project; rm canon-config/pipeline.yaml
run start "Deleted"; assert_contains "$out" "canon-config/pipeline.yaml names no template (missing or not a regular file)."
dirty_project; odd=$'x\xc2\x9by\xe2\x80\xaez\xc3\xa9'; echo a > "$odd"; git add "$odd"
run start "Odd name"; assert_contains "$out" $'x?y?z\xc3\xa9'
dirty_project; echo junk > .git/index
run start "Broken index"; assert_contains "$out" "Uncommitted changes could not be read (git status failed)."
mkdir "$work/nogit"; cd "$work/nogit"; run start "No git"; assert_eq 0 "$rc" "$out"; [[ "$out" != *"Uncommitted"* ]] || fail "t-9087: a folder without git got an uncommitted line: $out"

# 7. C6: without --quick the normal usage line names no option (t-f38f: --lite is gone), and --lite is refused
run start x --fast; assert_eq 1 "$rc"; assert_contains "$out" 'sprint start <ticket-id>'; [[ "$out" != *--lite* ]] || fail "the usage line still names --lite: $out"
run start x --lite; assert_eq 1 "$rc"
echo "sprint-start-quick: ok"
