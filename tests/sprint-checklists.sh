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

echo "PASS: sprint-checklists"
