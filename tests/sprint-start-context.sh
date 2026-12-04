#!/usr/bin/env bash
# sprint-start-context — t-209e: `sprint start` and `sprint continue` end with one "Start context" block (ticket body, planning-file states,
# active skills, HANDOFF's Current Focus and In Progress), so start-checklist steps 1, 2 and 4 read it instead of opening those files.
# Caps: 60 body lines, 25 HANDOFF lines. A part it cannot read prints `(unavailable)` and the start still exits 0.
# Protects `sprint start` and `sprint continue` (every sprint) and the start checklist that relies on the block.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

project="$(make_project)"
trap 'rm -rf "$project"' EXIT
cd "$project"
git -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m init
run() { set +e; out="$("$SPRINT" "$@" 2>&1)"; code=$?; set -e; }
resume() { set +e; out="$("$SPRINT" continue "$1" 2>&1)"; code=$?; set -e; }
block() { sed -n '/^Start context (read this instead of opening the files):$/,$p' <<< "$out"; }
# set_body <ticket.md> <body file>: keep the frontmatter, replace the rest
set_body() { awk 'NR == 1 { print; next } { print } /^---$/ { exit }' "$1" > "$1.tmp"; cat "$2" >> "$1.tmp"; mv "$1.tmp" "$1"; }
T_BODY="$project/.body"

cat > AGENTS.md <<'EOF'
# Agents

## Active canon skills
> Managed by `skills.sh`.

| Skill | Category | Source |
|-------|----------|--------|
| sprint | dev | skills/sprint/SKILL.md |
| bulk-read | dev | skills/bulk-read/SKILL.md |
<!-- AI-SKILLS:END -->

## Other
| not | a skill |
EOF
cat > HANDOFF.md <<'EOF'
# Handoff

<!-- canon:handoff:BEGIN -->
## Current Focus

Shipping the start context.

## In Progress

- t-aaaa: half done
- t-bbbb: tests left

## Discoveries

- never printed

<!-- canon:handoff:END -->
EOF
pin="$(printf 'a%.0s' $(seq 64))"

# 1. a full ticket: start prints each part exactly, and continue prints the same block
id="$("$TKT" create "Context one" -t task -p 2)"; t=".tickets/$id"
printf '\n# Context one\n\nThe body line.\n' > "$T_BODY"   # the leading blank line is dropped
set_body "$t/ticket.md" "$T_BODY"
printf '# Acceptance\n\n## Criteria\n<!-- c -->\n\n- [ ] When x, y happens.\n\n## Test Plan\n\n- [ ]\n' > "$t/acceptance.md"
printf '# Plan\n\n## Sign-off\nTier: normal | Risk: low\n\n- [x] Plan approved\nApproved: sha256:%s 2026-12-04T00:00:00Z\n\n## Approach\nBuild it.\n' "$pin" > "$t/plan.md"
printf 'one\ntwo\nthree\n' > "$t/research.md"
run start "$id"; assert_eq 0 "$code" "start: $out"
assert_contains "$out" "3. The plan in plan.md is already approved"
assert_contains "$out" "1. Read the Start context at the end of this output"
expected="Start context (read this instead of opening the files):
ticket.md:
# Context one

The body line.
acceptance.md: written
plan.md: approved
research.md: 3 lines
skills: sprint, bulk-read
HANDOFF.md:
## Current Focus
Shipping the start context.
## In Progress
- t-aaaa: half done
- t-bbbb: tests left"
assert_eq "$expected" "$(block)" "start block"
resume "$id"; assert_eq 0 "$code" "continue: $out"
assert_contains "$out" "1. Read the Start context at the end of this output"
assert_eq "$expected" "$(block)" "continue block"

# 2. the other states: template acceptance and plan, written plan, no research.md, no AGENTS.md table, an empty In Progress
printf '# Acceptance\n\n## Criteria\n\n- [ ]\n\n## QA\n\n- [ ] Tested locally\n' > "$t/acceptance.md"   # an item outside Criteria is not written
printf '# Plan\n\n## Sign-off\n\n- [ ] Plan approved\n\n## Approach\n<!-- Describe -->\n\n## Files\nx\n' > "$t/plan.md"
rm "$t/research.md"
mv AGENTS.md AGENTS.keep; printf '# Agents\n' > AGENTS.md
cp HANDOFF.md HANDOFF.keep
printf '# Handoff\n\n## Current Focus\n\nFocus.\n\n## In Progress\n\n## Next Steps\n' > HANDOFF.md
resume "$id"; assert_eq 0 "$code"
b="$(block)"
for want in "acceptance.md: template" "plan.md: template" "research.md: none" "skills: none" "## In Progress
(empty)"; do
  assert_contains "$b" "$want"
done
printf '# Plan\n\n## Sign-off\n\n## Approach\nDo it.\n' > "$t/plan.md"
resume "$id"; assert_contains "$(block)" "plan.md: written"
rm AGENTS.md; resume "$id"; assert_contains "$(block)" "skills: none"

# 3. caps: a 70-line body prints 60 lines and the cut line; a long HANDOFF prints 25 lines and its cut line
seq 1 70 | sed 's/^/body /' > "$T_BODY"; set_body "$t/ticket.md" "$T_BODY"
{ printf '## Current Focus\n'; seq 1 30 | sed 's/^/focus /'; printf '## In Progress\n- x\n'; } > HANDOFF.md
resume "$id"; b="$(block)"
body="$(sed -n '/^ticket.md:$/,/^acceptance.md:/p' <<< "$b" | sed '1d;$d')"
assert_eq 61 "$(wc -l <<< "$body" | tr -d ' ')" "body lines"
assert_eq "body 60" "$(sed -n 60p <<< "$body")"
assert_eq "(cut: read ticket.md for the rest)" "$(sed -n 61p <<< "$body")"
hand="$(sed -n '/^HANDOFF.md:$/,$p' <<< "$b" | sed '1d')"
assert_eq 26 "$(wc -l <<< "$hand" | tr -d ' ')" "HANDOFF lines"
assert_eq "(cut: read HANDOFF.md)" "$(tail -1 <<< "$hand")"
mv HANDOFF.keep HANDOFF.md; mv AGENTS.keep AGENTS.md

# 4. an unreadable part: research.md made a directory prints (unavailable), and the start exits 0 with the ticket in progress
"$TKT" close "$id" --no-sprint >/dev/null 2>&1 || fail "could not close $id"
id2="$("$TKT" create "Context two" -t task -p 2)"
mkdir -p ".tickets/$id2/research.md"
run start "$id2"; assert_eq 0 "$code" "start with an unreadable research.md: $out"
assert_contains "$(block)" "research.md: (unavailable)"
assert_contains "$(block)" "HANDOFF.md:"
assert_eq in_progress "$("$TKT" show "$id2" | awk '/^Status:/ { print $2 }')"

# 5. the checklist reads the block: steps 1, 2 and 4 name Start context, and no step sends the session to skills.sh list or HANDOFF.md first
SCL="$ROOT/skills/sprint/reference/start-checklist.md"
for n in 1 2 4; do
  step="$(awk -v n="$n" '$0 ~ "^" n "\\. " { on = 1; print; next } /^[0-9]+\. |^## / { on = 0 } on' "$SCL")"
  [[ "$step" == *"Start context"* ]] || fail "start-checklist.md step $n does not name Start context"
done
! grep -qF 'tools/skills.sh list' "$SCL" || fail "start-checklist.md still runs tools/skills.sh list"
# shellcheck disable=SC2016  # the backticks are literal
! grep -qE '`HANDOFF\.md`;' "$SCL" || fail "start-checklist.md still reads HANDOFF.md in step 4"

echo "sprint-start-context: ok (start and continue print the block, every state, both caps, an unreadable part, the checklist reads it)"
