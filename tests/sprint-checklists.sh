#!/usr/bin/env bash
# sprint-checklists (t-b531) — the one-page start/close checklists stay one page and stay tied to the full protocol: every section
# and step their "Read the detail when" table names exists in start.md / complete.md, each is within its tools/caps.tsv cap (900 words), and SKILL.md sends
# a sprint to the checklist first.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
REF="$ROOT/skills/sprint/reference"
SKILL="$ROOT/skills/sprint/SKILL.md"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export SPRINT_CHECK_NO_BROWSER=1   # an older board would take `caps` for a port and start (t-269d)
BOARD="$(build_board "$T")"   # the 900-word caps live in tools/caps.tsv and are measured by the board's cap meter (t-19bb)

for phase in start complete; do
  list="$REF/$phase-checklist.md"; full="$REF/$phase.md"
  [[ -f "$list" ]] || fail "sprint-checklists: $list is missing"
  cap_check "$BOARD" "$phase-checklist" "$list"
  table="$(awk '/^## Read the detail when/{f=1; next} f && /^## /{exit} f' "$list")"
  [[ "$(printf '%s\n' "$table" | grep -c '^| ')" -ge 4 ]] || fail "sprint-checklists: $phase-checklist.md has no 'Read the detail when' table"
  n=0
  while IFS= read -r q; do   # each "quoted section name" must be text in the full file
    [[ -n "$q" ]] || continue
    grep -qF -- "$q" "$full" || fail "sprint-checklists: $phase-checklist.md names \"$q\", which $phase.md does not contain"
    n=$((n + 1))
  done < <(printf '%s\n' "$table" | grep -o '"[^"]*"' | tr -d '"')
  (( n >= 5 )) || fail "sprint-checklists: $phase-checklist.md's table names only $n sections"
  while IFS= read -r s; do   # each "step N" must be a numbered step of the full file
    grep -qE "^ *$s\. \*\*" "$full" || fail "sprint-checklists: $phase-checklist.md names step $s, which $phase.md does not have"
  done < <(printf '%s\n' "$table" | grep -oE 'step [0-9]+' | awk '{print $2}' | sort -u)
  grep -qF "skills/sprint/reference/$phase-checklist.md" "$SKILL" || fail "sprint-checklists: SKILL.md does not point to $phase-checklist.md"
  grep -qF "$phase-checklist.md" "$full" || fail "sprint-checklists: $phase.md does not name $phase-checklist.md"
done

# t-e75d — close step 10 never reports "pushed" for a commit that stayed local: both pages an agent executes at close carry
# the no-remote sentence and the "pushed only after a push that succeeded" rule.
for f in "$REF/complete-checklist.md" "$REF/complete.md"; do
  grep -qF -- 'No remote is configured: committed locally, nothing pushed' "$f" || fail "sprint-checklists: ${f#"$ROOT"/} lost the no-remote sentence from close step 10 (t-e75d)"
  grep -qF -- 'only after a push that succeeded' "$f" || fail "sprint-checklists: ${f#"$ROOT"/} lost the 'pushed only after a push that succeeded' rule from close step 10 (t-e75d)"
done

# t-52a1 — security-review runs last: on the final diff, after the Reviewer step and before the Evaluator dispatch, so no fix lands after it
# unreviewed. In the close checklist it is absent from step 1, present after step 2 (Reviewer) and ahead of the evaluator's dispatch line.
CC="$REF/complete-checklist.md"
step1="$(awk '/^1\. \*\*Wrapup/{f=1} /^2\. \*\*Reviewer/{f=0} f' "$CC")"
after2="$(awk '/^2\. \*\*Reviewer/{f=1;next} f' "$CC")"
[[ "$step1" != *security-review* ]] || fail "sprint-checklists: complete-checklist.md step 1 names security-review again; it runs after the Reviewer (t-52a1)"
sec_line="$(grep -n 'security-review' <<<"$after2" | cut -d: -f1 || true)"; sec_line="${sec_line%%$'\n'*}"
eval_line="$(grep -n 'canon-evaluator' <<<"$after2" | cut -d: -f1 || true)"; eval_line="${eval_line%%$'\n'*}"
[[ -n "$sec_line" && -n "$eval_line" && "$sec_line" -le "$eval_line" ]] || fail "sprint-checklists: complete-checklist.md must run security-review after the Reviewer and before the canon-evaluator dispatch (t-52a1)"

# t-4e27 — every wrapup gate is named with the file that holds its protocol, so a harness without a skill or plugin of that name
# (Copilot, Codex, pi) still runs it. The gates and their files come from pipeline.yaml's group: wrapup nodes and their prompt:.
WRAPUP="$ROOT/skills/wrapup/SKILL.md"
gates="$(awk '/^  - id: /{id=$3; g=""; next} id && /^    group: /{g=$2} id && g=="wrapup" && /^    prompt: /{print id, $2; id=""}' "$ROOT/skills/sprint/pipeline.yaml")"
[[ "$(printf '%s\n' "$gates" | grep -c .)" -ge 3 ]] || fail "sprint-checklists: pipeline.yaml lists fewer than 3 wrapup gates with a prompt: (t-4e27)"
mapping="$(grep -F 'Each gate is a file canon ships, not a skill or plugin:' "$WRAPUP" || true)"
[[ -n "$mapping" ]] || fail "sprint-checklists: wrapup/SKILL.md lost its 'Each gate is a file canon ships' paragraph (t-4e27)"
while read -r id prompt; do
  [[ -f "$ROOT/$prompt" ]] || fail "sprint-checklists: wrapup gate $id's prompt $prompt does not exist (t-4e27)"
  grep -qF -- "$id (\`$prompt\`" <<<"$step1" || fail "sprint-checklists: complete-checklist.md step 1 does not name $id with its file $prompt (t-4e27)"
  grep -qF -- "$id is \`$prompt\`" <<<"$mapping" || fail "sprint-checklists: wrapup/SKILL.md's gate-file paragraph does not name $id as $prompt (t-4e27)"
done <<<"$gates"
while IFS= read -r p; do   # every backticked path step 1 names exists
  [[ -e "$ROOT/$p" ]] || fail "sprint-checklists: complete-checklist.md step 1 names $p, which does not exist (t-4e27)"
done < <(grep -oE '`(skills|tools)/[^`]+`' <<<"$step1" | tr -d '`')
frag='"not loaded" is never a skip reason'
grep -qF -- "$frag" <<<"$mapping" || fail "sprint-checklists: wrapup/SKILL.md's gate-file paragraph lost '$frag' (t-4e27)"
skip="$(awk '/^## Skip Logic/{f=1; next} f && /^## /{exit} f' "$WRAPUP")"
grep -qF -- "$frag" <<<"$skip" || fail "sprint-checklists: wrapup/SKILL.md's Skip Logic lost '$frag' (t-4e27)"

# t-c9fb — sprint complete refuses without the person's recorded yes: both close docs name the command and say an up-front request counts
for doc in "$ROOT/skills/sprint/reference/complete-checklist.md" "$ROOT/skills/sprint/reference/complete.md"; do
  grep -qF 'sprint confirm-close <id>' "$doc" || fail "sprint-checklists: $(basename "$doc") does not name sprint confirm-close <id> (t-c9fb)"
  grep -qE 'request (naming|that names) the close[^.]*then sprint complete' <<<"$(tr '\n' ' ' < "$doc")" \
    || fail "sprint-checklists: $(basename "$doc") does not say a request naming the close up front is the yes (t-c9fb)"
done

# t-fdab — the close question is recorded for the Sprint progress card: complete-checklist's first line runs sprint ask-close before it asks
# and --no on a no, complete.md's Confirmation does the same; start-checklist step 7 writes the Tier into ## Sign-off with the plan (the
# board reads it before approval). Protects the close and start protocols the card's Confirm close and Spec check rows depend on.
first="$(awk '/^\*\*First\*\*/{f=1} f{print} f && /^$/{exit}' "$ROOT/skills/sprint/reference/complete-checklist.md")"
grep -qF 'run `sprint ask-close <id>`' <<<"$first" || fail "sprint-checklists: complete-checklist's first line does not run sprint ask-close <id> (t-fdab)"
grep -qF 'This will run wrapup and move the ticket to Done. Confirm to proceed.' <<<"$first" || fail "sprint-checklists: complete-checklist's first line lost the close question's wording (t-fdab skill eval)"
grep -qF '`sprint ask-close <id> --no`' <<<"$first" || fail "sprint-checklists: complete-checklist's first line does not record a no with sprint ask-close <id> --no (t-fdab)"
conf="$(grep -F '**Confirmation required.**' "$ROOT/skills/sprint/reference/complete.md")"
grep -qF 'run `sprint ask-close <id>`' <<<"$conf" || fail "sprint-checklists: complete.md's Confirmation does not run sprint ask-close <id> first (t-fdab)"
grep -qF '`sprint ask-close <id> --no`' "$ROOT/skills/sprint/reference/complete.md" || fail "sprint-checklists: complete.md does not record a no with sprint ask-close <id> --no (t-fdab)"
step7="$(awk '/^7\. \*\*plan\.md:\*\*/{f=1} f && /^8\. /{exit} f' "$ROOT/skills/sprint/reference/start-checklist.md")"
grep -qF 'Write the tier now as `Tier: <tier>` in `## Sign-off`' <<<"$step7" || fail "sprint-checklists: start-checklist step 7 does not write the Tier into ## Sign-off with the plan (t-fdab)"

# t-a238 — the manual record is the person's: the close docs say so where the close reads them, and a waiver is never a pass
CL="$ROOT/skills/sprint/reference/complete-checklist.md"; CM="$ROOT/skills/sprint/reference/complete.md"; EV="$ROOT/skills/sprint/reference/eval.md"
grep -qF "\`sprint manual-qa\`, the person's own words: ask; never a check you did not see" "$CL" || fail "sprint-checklists: complete-checklist step 3 lost the person's-words rule for [manual] (t-a238)"
grep -qE '^5\. \*\*Acceptance:\*\*.*Tested locally.*person.s words or automated evidence' "$CL" || fail "sprint-checklists: complete-checklist step 5 lost the Tested locally rule (t-a238)"
grep -qF 'the steps and the name come only from the person' "$CM" || fail "sprint-checklists: complete.md lost the person's-record rule (t-a238)"
grep -qF -- '--waived-by "<their name>" --reason "<their words>"' "$CM" || fail "sprint-checklists: complete.md lost the waiver command (t-a238)"
grep -qF 'says who wrote the steps and carries the evaluator' "$CM" || fail "sprint-checklists: complete.md lost the summary's who-wrote-the-steps rule (t-a238)"
grep -qF 'grade the `[manual]` criteria it covers `waived`' "$EV" || fail "sprint-checklists: eval.md lost the waived grade (t-a238)"

# t-6387 — a criterion states its limit, or the evaluator finds new misses on each run (t-d3c6: 9 runs, t-e590: 3). Protects sprint start's
# spec check, the evaluator's report and the close's retry rule. Each rule is read from the one line that states it, not from the whole file.
has() {   # has <file> <text that starts the rule's line> <fragment>...
  local f="$REF/$1" start="$2" line frag; shift 2
  line="$(awk -v s="$start" '{ x = $0; sub(/^[[:space:]]+/, "", x) } index(x, s) == 1 { n++; l = x } END { if (n == 1) print l }' "$f")"
  [[ -n "$line" ]] || fail "sprint-checklists: ${f##*/} does not have exactly one line starting '$start' (t-6387)"
  for frag in "$@"; do grep -qF -- "$frag" <<<"$line" || fail "sprint-checklists: ${f##*/}, line '$start': lost '$frag' (t-6387)"; done
}
has spec-check.md '7. **Bounded.**' '"every", "any", "never", "no X it does not Y"' 'a description with no list' '"a Bash call whose command runs X"' 'is a gap' \
  'a closed list, a file or command that yields the list, or a stated limit' 'propose the limit'
has spec-check.md '6. **Changed after approval.**'
has start.md '- **A criterion states its limit (t-6387).**' '"no claim it does not make"' '"each quoted string has a captured file"' 'a closed list, a file or command that yields the list, or a stated limit'
has start-checklist.md "State each criterion's limit" 'a closed list, a command yielding it, or a bound'
has eval.md '- **A criterion with no stated limit (t-6387).**' 'all the misses you found in one pass' '`Checked: <n> of <m> <what>`' '`sampled <n> of <m>`' \
  'propose a limit' 'is `NOTICED`, not a miss' 'The grade rules do not change: a miss the words cover is still `partial` or `fail`'
has complete.md '**After a fail (t-6387).**' 'settle the limit with the person before you fix instances' \
  'Add a dated line to `acceptance.md` `## Evaluator fails` naming the criteria that failed: the next run overwrites the report' \
  'Write their answer in the same section' 'When the two fails name different criteria, no answer is needed: say so there and go on' \
  'the same criterion failed twice, or you cannot tell' 'no third evaluator until the person has answered whether the criterion is wrong' \
  'with no answer there, dispatch no evaluator' 'sweep every changed line of that kind'
has complete-checklist.md '- `fail`, `partial` or `not-run`:' 'Same criterion failed twice, or unsure: ask the person before a third run.'

grep -qF -- "\`eval_fail_count\` below 3 (at 2: person's answer)" "$REF/complete-checklist.md" || fail "sprint-checklists: complete-checklist's pre-dispatch check lost the person's answer at a count of 2 (t-6387)"

echo "PASS: sprint-checklists"
