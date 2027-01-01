#!/usr/bin/env bash
# pipeline (t-00e0) — tools/pipeline.sh, the one reader of the sprint pipeline, end to end on a real default file:
#   - canon's default (skills/sprint/pipeline.yaml) resolves to the 16 real nodes in order, no repo-check, the user-decided locked set,
#     and every node's prompt path exists;
#   - a project file (<dir>/canon-config/pipeline.yaml) switches off an open node and reorders only the wrapup group, and a CRLF file works;
#   - it refuses, exit 2 with one message naming the node or line, a locked node, an unknown node, a reorder outside the wrapup group, a
#     bad shape, a symlink, a binary file and an oversized one, and nothing in either file is ever executed;
#   - a malformed-input loop (fixed cases plus random mutations; `--fuzz` runs many more) never ends in a shell error, a hang or a write;
#   - t-90c6: a project with no file, or a file of `extends:` alone, runs the person's Model tier (CANON_USER_TIER, else the board's user-tier,
#     else economy); a file with any other line keeps its own tier; `tier --as <tier>` prints a tier's table with no project;
#   - drift: every gate name that complete.md's Wrapup Gates example, wrapup/SKILL.md, docs/wrapup-gates.md and docs/plugins.md list is a
#     node id of the file, so those lists cannot name a gate the pipeline lacks (repo-check was removed in t-0a7c).
# Protects the shipped command `tools/pipeline.sh resolve` that t-7e76 (sprint complete) and t-3a58 (Factory tab) read, and the gate lists
# in the docs `sprint complete` and wrapup read.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/tests/helpers.sh"
P="$ROOT/tools/pipeline.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
CASES=60; [[ "${1:-}" == "--fuzz" ]] && CASES=600
# t-90c6: a project with no file, or a file of `extends:` alone, runs the person's Model tier: every case below that reads one pins it, so a
# board binary on this machine never decides them (the cases that test the tier itself set their own, at the end)
export CANON_USER_TIER=balanced

# ── the default ──
expect="10 start step on locked
20 plan step on locked
30 approve-plan you on locked
40 build step on locked
50 code-simplifier gate on open
52 code-reviewer gate on open
54 doc-audit gate on open
60 skill-eval gate on open
62 break-it agent on open
70 reviewer agent on open
80 security-review gate on locked
90 mutation-test gate on open
95 fast-evidence step on open
100 eval agent on locked
105 test-stamp step on open
110 close step on locked"
assert_eq "$expect" "$("$P" resolve)"
[[ "$("$P" check)" == "pipeline: ok (16 nodes)" ]] || fail "pipeline: check on the default did not say ok (16 nodes)"
ids="$("$P" ids | tr '\n' ' ')"
[[ "$ids" != *repo-check* ]] || fail "pipeline: repo-check is a node again (removed in t-0a7c)"
mt="$("$P" resolve --full | grep -F "	mutation-test	")"; [[ "$mt" == *"needs python3 (skipped with a reason when it is missing)"* ]] || fail "pipeline: mutation-test does not say it needs python3: $mt"
# --full: eleven tab-separated fields, '-' for none; a locked node carries its reason; every prompt path exists in canon's folder
while IFS=$'\t' read -r _ id _ _ lk _ _ prompt reason _ only; do
  [[ -n "$only" ]] || fail "pipeline: --full line for $id has fewer than 11 fields"
  [[ "$lk" != locked || "$reason" != "-" ]] || fail "pipeline: locked node $id has no reason"
  [[ "$prompt" == "-" || -f "$ROOT/$prompt" ]] || fail "pipeline: node $id names a prompt that does not exist: $prompt"
done < <("$P" resolve --full)

# ── a project override ──
mkproj() { local d; d="$(mktemp -d "$T/proj.XXXXXX")"; mkdir "$d/canon-config"; printf '%b' "$1" > "$d/canon-config/pipeline.yaml"; printf '%s\n' "$d"; }
d="$(mkproj 'extends: canon-default\noff: [mutation-test, skill-eval]\nwrapup-order: [doc-audit, code-simplifier, code-reviewer]\n')"
got="$("$P" resolve --project "$d")"
assert_eq "50 doc-audit gate on open
52 code-simplifier gate on open
54 code-reviewer gate on open
60 skill-eval gate off open
90 mutation-test gate off open" "$(printf '%s\n' "$got" | grep -E ' (doc-audit|code-simplifier|code-reviewer|skill-eval|mutation-test) ')"
assert_eq "$(printf '%s\n' "$expect" | grep -vE ' (doc-audit|code-simplifier|code-reviewer|skill-eval|mutation-test) ')" "$(printf '%s\n' "$got" | grep -vE ' (doc-audit|code-simplifier|code-reviewer|skill-eval|mutation-test) ')"
# block lists, comments, a CRLF file and `extends` alone give the default
d="$(mkproj '# team policy\r\nextends: canon-default\r\noff:\r\n  - break-it\r\n  - reviewer\r\n')"
got="$("$P" resolve --project "$d")"
[[ "$got" == *"62 break-it agent off open"* && "$got" == *"70 reviewer agent off open"* ]] || fail "pipeline: a CRLF block-list override did not switch break-it and reviewer off"
d="$(mkproj 'extends: canon-default\n')"
assert_eq "$expect" "$("$P" resolve --project "$d")"
d="$(mkproj 'extends: canon-default\r\n')"   # t-0391: the fuzz's CRLF case 41 on bash 5, fixed here for every bash
assert_eq "$expect" "$("$P" resolve --project "$d")"
assert_eq "$expect" "$("$P" resolve --project "$T")"   # a folder with no canon-config: canon's default

# ── refusals: exit 2, one message naming the problem, nothing run ──
refuse() {   # refuse <expected text> <file content, printf %b>
  local d out rc=0
  d="$(mkproj "$2")"
  out="$("$P" resolve --project "$d" 2>&1 >/dev/null)" || rc=$?
  [[ "$rc" == 2 ]] || fail "pipeline: expected exit 2 for $(printf '%q' "$2"), got $rc: $out"
  [[ "$out" == *"$1"* ]] || fail "pipeline: refusal for $(printf '%q' "$2") did not say '$1': $out"
  [[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" == 1 ]] || fail "pipeline: refusal for $(printf '%q' "$2") is not one line: $out"
}
refuse "node 'eval' is locked: Always runs" 'extends: canon-default\noff: [eval]\n'
refuse "node 'security-review' is locked" 'extends: canon-default\noff:\n  - security-review\n'
refuse "unknown node 'repo-check'" 'extends: canon-default\noff: [repo-check]\n'
refuse "unsupported line" 'extends: canon-default\nproduces: spec.verdict\n'   # t-2bfe: an assertion comes from canon's default only
refuse "unsupported line" 'extends: canon-default\nwith: reviewer\n'   # t-a4e8: so does a batch (`with:`)
refuse "unsupported line" 'extends: canon-default\nnote: "skip it"\n'
refuse "wrapup-order must list exactly: code-simplifier, code-reviewer, doc-audit" 'extends: canon-default\nwrapup-order: [reviewer, doc-audit, code-reviewer]\n'
refuse "wrapup-order must list exactly" 'extends: canon-default\nwrapup-order: [doc-audit, code-reviewer]\n'
refuse "listed twice in off" 'extends: canon-default\noff: [break-it, break-it]\n'
refuse "listed twice in on" 'extends: canon-default\non: [reviewer, reviewer]\n'   # t-1a01: a duplicate on: entry
refuse "is not tier-gated" 'extends: canon-default\non: [eval]\n'   # t-1a01: on: only switches a tier-gated node
refuse "is in both on and off" 'extends: canon-default\non: [spec-check]\noff: [spec-check]\n'   # t-1a01: one switch, one side
refuse "missing 'extends: <tier>'" 'off: [break-it]\n'
refuse "extends must be balanced, economy, max or checker-not-builder" 'extends: something-else\n'
refuse "extends twice" 'extends: canon-default\nextends: canon-default\n'
refuse "off twice" 'extends: canon-default\noff: []\noff: []\n'
refuse "bad node id" 'extends: canon-default\noff: [Break_It]\n'
refuse "unsupported line" 'extends: canon-default\nnodes:\n  - id: x\n'
refuse "unsupported line" '\textends: canon-default\n'
refuse "must be [id, id]" 'extends: canon-default\noff: {a: 1}\n'
refuse "must be [id, id]" 'extends: canon-default\noff: 5\n'
refuse "must be [id, id]" 'extends: canon-default\nwrapup-order: "x"\n'
refuse "missing 'extends: <tier>'" ''
refuse "line over 400 characters" "extends: canon-default\\n# $(printf 'x%.0s' $(seq 1 450))\\n"
d="$(mkproj 'extends: canon-default\n')"
mkdir -p "$T/linkproj/canon-config"; ln -s "$d/canon-config/pipeline.yaml" "$T/linkproj/canon-config/pipeline.yaml"
out="$("$P" resolve --project "$T/linkproj" 2>&1)" && fail "pipeline: a symlinked project file was read" || [[ "$out" == *"refusing a symlink"* ]] || fail "pipeline: symlink refusal said: $out"
d="$(mkproj 'extends: canon-default\n')"; printf 'extends: canon-default\n\000\n' > "$d/canon-config/pipeline.yaml"
out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: a binary project file was read" || [[ "$out" == *"binary file"* ]] || fail "pipeline: binary refusal said: $out"
d="$(mkproj 'extends: canon-default\n')"; { printf 'extends: canon-default\n'; head -c 70000 /dev/zero | tr '\0' '#'; printf '\n'; } > "$d/canon-config/pipeline.yaml"
out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: an oversized project file was read" || [[ "$out" == *"over 65536 bytes"* ]] || fail "pipeline: size refusal said: $out"
out="$("$P" resolve --project "$T/nope" 2>&1)" && fail "pipeline: a missing project folder was accepted" || [[ "$out" == *"not a folder"* ]] || fail "pipeline: missing-folder refusal said: $out"
out="$("$P" resolve --bogus 2>&1)" && fail "pipeline: an unknown option was accepted" || [[ "$out" == *"unknown option"* ]] || fail "pipeline: unknown-option refusal said: $out"
d="$(mkproj 'extends: canon-default\n')"; for n in $(seq 1 2100); do printf '# c\n'; done >> "$d/canon-config/pipeline.yaml"
out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: a 2100-line project file was read" || [[ "$out" == *"more than 2000 lines"* ]] || fail "pipeline: line-count refusal said: $out"

# ── the default file is validated too (a bad edit to canon's own file is refused, never half-read) ──
mkdir -p "$T/fk/tools" "$T/fk/skills/sprint" "$T/cwd"; cp "$P" "$T/fk/tools/pipeline.sh"
fakedef() {   # fakedef <default file content, printf %b> <pipeline.sh args...>: sets FOUT (stdout+stderr) and FRC (exit code)
  printf '%b' "$1" > "$T/fk/skills/sprint/pipeline.yaml"; shift
  FRC=0; FOUT="$(cd "$T/cwd" && "$T/fk/tools/pipeline.sh" "$@" 2>&1)" || FRC=$?
}
refuse_default() {   # refuse_default <expected text> <default file content>
  fakedef "$2" resolve
  [[ "$FRC" == 2 && "$FOUT" == *"$1"* ]] || fail "pipeline: a bad default $(printf '%q' "$2") did not exit 2 saying '$1' (exit $FRC): $FOUT"
  [[ "$(printf '%s\n' "$FOUT" | wc -l | tr -d ' ')" == 1 ]] || fail "pipeline: the refusal for a bad default $(printf '%q' "$2") is not one line: $FOUT"
}
N1='nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: false\n'
refuse_default "expected 'nodes:' first" 'x: 1\n'
refuse_default "nodes: twice" 'nodes:\nnodes:\n'
refuse_default "no nodes" 'nodes:\n'
refuse_default "a field before any '- id:'" 'nodes:\n    kind: step\n'
refuse_default "unknown field 'color'" "${N1}    color: red\n"
refuse_default "field 'kind' twice in node 'a'" "${N1}    kind: step\n"
refuse_default "node 'a' listed twice" "${N1}  - id: a\n"
refuse_default "bad node id 'Bad'" 'nodes:\n  - id: Bad\n'
refuse_default "unsupported line" "${N1}garbage\n"
refuse_default "node 'a' needs kind" 'nodes:\n  - id: a\n    order: 1\n    locked: false\n'
refuse_default "node 'a' needs kind" 'nodes:\n  - id: a\n    kind: bogus\n    order: 1\n    locked: false\n'
refuse_default "node 'a' needs a numeric order" 'nodes:\n  - id: a\n    kind: step\n    locked: false\n'
refuse_default "node 'a' needs a numeric order" 'nodes:\n  - id: a\n    kind: step\n    order: x\n    locked: false\n'
refuse_default "nodes 'a' and 'b' share order 1" "${N1}  - id: b\n    kind: step\n    order: 1\n    locked: false\n"
refuse_default "node 'a' needs locked: true or false" 'nodes:\n  - id: a\n    kind: step\n    order: 1\n'
refuse_default "node 'a' needs locked: true or false" 'nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: maybe\n'
refuse_default "locked node 'a' needs a reason" 'nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: true\n'
refuse_default "node 'a': group must be wrapup" "${N1}    group: other\n"
refuse_default "must be one double-quoted string" "${N1}    when: it's\n"
refuse_default "must be one double-quoted string" "${N1}    when: a # b\n"
refuse_default "more than 200 nodes" "nodes:\n$(for n in $(seq 1 201); do printf '  - id: n%s\n    kind: step\n    order: %s\n    locked: false\n' "$(printf 'a%.0s' $(seq 1 "$((n % 9 + 1))"))x$n" "$n"; done | tr '\n' '~' | sed 's/~/\\n/g')"
fakedef "${N1}  - id: b\n    kind: step\n    order: 2\n    locked: false\n" resolve --full
[[ "$FRC" == 0 ]] || fail "pipeline: a valid two-node default was refused: $FOUT"
fakedef 'nodes:\n  - id: late\n    kind: gate\n    order: 20\n    locked: true\n    reason: "r"\n  - id: early\n    kind: "step"\n    order: 5\n    locked: false\n    group: wrapup\n    when: "w"\n    prompt: p.md\n' resolve --full
assert_eq "5	early	step	on	open	wrapup	w	p.md	-	-	-	-	-	-	-
20	late	gate	on	locked	-	-	-	r	-	-	-	-	-	-" "$FOUT"
# t-2bfe: produces/note are --full columns 12-13 (after the 11 that readers cut by position), and they never change the plain list,
# which is the approve-time Pipeline pin: canon's own default resolves the same with every produces/note line removed
fakedef "${N1}    produces: spec.verdict\n    note: \"run <id>\"\n" resolve --full
[[ "$FRC" == 0 && "$(cut -f12,13 <<< "$FOUT")" == "spec.verdict	run <id>" ]] || fail "pipeline: produces/note are not columns 12-13: $FOUT"
fakedef "${N1}    produces: Spec Verdict\n" resolve
[[ "$FRC" == 2 && "$FOUT" == *"produces must be an artifact rule id"* ]] || fail "pipeline: a malformed produces was not refused: $FOUT"
# t-a4e8: with is column 14 and names a later node; one naming an earlier or unknown node is refused
fakedef "${N1}    with: b\n  - id: b\n    kind: agent\n    order: 2\n    locked: false\n" resolve --full
[[ "$FRC" == 0 && "$(head -1 <<< "$FOUT" | cut -f14)" == b && "$(tail -1 <<< "$FOUT" | cut -f14)" == - ]] || fail "pipeline: with is not column 14: $FOUT"
fakedef "${N1}  - id: b\n    kind: agent\n    order: 2\n    locked: false\n    with: a\n" resolve
[[ "$FRC" == 2 && "$FOUT" == *"node 'b': with needs a node with a higher order"* ]] || fail "pipeline: a with naming an earlier node was not refused: $FOUT"
fakedef "${N1}    with: nope\n" resolve
[[ "$FRC" == 2 && "$FOUT" == *"node 'a': with names no node ('nope')"* ]] || fail "pipeline: a with naming no node was not refused: $FOUT"
grep -vE '^    (produces|note|with): ' "$ROOT/skills/sprint/pipeline.yaml" > "$T/fk/skills/sprint/pipeline.yaml"
assert_eq "$("$ROOT/tools/pipeline.sh" resolve)" "$(cd "$T/cwd" && "$T/fk/tools/pipeline.sh" resolve)"
assert_eq "$("$ROOT/tools/pipeline.sh" resolve --full | cut -f1-11)" "$(cd "$T/cwd" && "$T/fk/tools/pipeline.sh" resolve --full | cut -f1-11)"
# t-a4e8: the default's assertions, node by node (produces, with, and a note on each produced node); a typo in an id is
# walk_test.go's TestCanonDefaultParses (the rule list is canon-go's)
assert_eq "spec-check spec.verdict -
approve-plan plan.approved-stamp -
code-simplifier acceptance.wrapup-row -
code-reviewer acceptance.wrapup-row -
doc-audit acceptance.wrapup-row -
skill-eval acceptance.wrapup-row reviewer
break-it acceptance.wrapup-row reviewer
reviewer review.done -
security-review acceptance.wrapup-row -
mutation-test acceptance.wrapup-row -
fast-evidence evidence.fast -
eval eval.verdict -
test-stamp evidence.test-sh -" "$("$ROOT/tools/pipeline.sh" resolve --full | awk -F'\t' '$12 != "-" { print $2, $12, $14 }')"
[[ -z "$("$ROOT/tools/pipeline.sh" resolve --full | awk -F'\t' '$12 != "-" && ($13 == "-" || index($13, "<id>") == 0) { print $2 }')" ]] \
  || fail "pipeline: a produced node has no note naming <id>"
assert_eq "105	test-stamp	step	on	open	-	every close but Manual; a project with no test command switches it off	skills/sprint/reference/complete-checklist.md	-	manual	-	evidence.test-sh" \
  "$("$ROOT/tools/pipeline.sh" resolve --full | awk -F'\t' -v OFS='\t' '$2 == "test-stamp" { NF = 12; print }')"
rm "$T/fk/skills/sprint/pipeline.yaml"
FRC=0; FOUT="$("$T/fk/tools/pipeline.sh" resolve 2>&1)" || FRC=$?
[[ "$FRC" == 2 && "$FOUT" == *"default pipeline is missing"* ]] || fail "pipeline: a missing default said: $FOUT"
# the script run through a symlink finds canon's default the same way
ln -s "$P" "$T/linked-pipeline"
assert_eq "$expect" "$("$T/linked-pipeline" resolve)"

# ── command line ──
cli() {   # cli <expected text> <args...>: exit 2 and the text
  local want="$1" out rc=0; shift
  out="$("$P" "$@" 2>&1)" || rc=$?
  [[ "$rc" == 2 && "$out" == *"$want"* ]] || fail "pipeline: '$*' did not exit 2 saying '$want' (exit $rc): $out"
}
cli "--full is for resolve" check --full
cli "--project needs a folder" resolve --project
cli "ids takes no arguments" ids x
cli "pipeline.sh resolve" bogus
cli "pipeline.sh resolve"
out="$("$P" --help)"; [[ "$out" == *"the sprint pipeline's one reader"* && "$out" == *"pipeline.sh check"* ]] || fail "pipeline: --help did not print the usage header: $out"
out="$("$P" resolve --project "$T" --full | sed -n 4p)"; [[ "$(printf '%s' "$out" | tr -cd '\t' | wc -c | tr -d ' ')" == 14 ]] || fail "pipeline: resolve --full lines do not carry 15 tab-separated fields (t-1d4a: the last is about): $out"

# ── t-51c6: skip_on and only. The Pipeline tab and Sprint progress read what each ticket option skips from here (one list) ──
[[ "$("$P" resolve)" != *your-test* ]] || fail "pipeline: the Manual-only node is in the plain list, so every approve-time pin would change"
full="$("$P" resolve --full)"
yt="$(printf '%s\n' "$full" | awk -F'\t' '$2 == "your-test" { print $3 "|" $5 "|" $11 }')"; [[ "$yt" == "you|locked|manual" ]] || fail "pipeline: your-test is not a locked you node that is only for manual: $yt"
[[ "$(printf '%s\n' "$full" | cut -f10 | grep -c lite || true)" == 0 ]] || fail "pipeline: a node still names lite in skip_on (t-f38f: Lite is gone)"
refuse_default "node 'a': skip_on must be light, manual and/or normal (t-1a01), comma-joined" "${N1}    skip_on: lite\n"
man="$(printf '%s\n' "$full" | awk -F'\t' '$10 ~ /manual/ { printf "%s ", $2 }')"; [[ "$man" == "reviewer mutation-test fast-evidence test-stamp " ]] || fail "pipeline: Manual skips $man"
for locked in start plan approve-plan build your-test security-review eval close; do [[ "$(printf '%s\n' "$full" | awk -F'\t' -v n="$locked" '$2 == n { print $10 }')" == "-" ]] || fail "pipeline: locked node $locked is skipped by a ticket option"; done
refuse_default "node 'a': skip_on must be light, manual and/or normal (t-1a01), comma-joined" "${N1}    skip_on: bogus\n"
refuse_default "node 'a': only must be manual" "${N1}    only: lite\n"

# ── t-9b13: spec-check runs before approval, so it is left out of the approve-time pin; a node marked so must really run before it ──
sc="$(printf '%s\n' "$full" | awk -F'\t' '$2 == "spec-check" { print $1 "|" $3 "|" $4 "|" $5 "|" $8 "|" $10 }')"
[[ "$sc" == "25|agent|on|open|skills/sprint/reference/spec-check.md|normal" ]] || fail "pipeline: spec-check is not the open pre-approval agent node: $sc"
[[ "$("$P" resolve)" != *spec-check* ]] || fail "pipeline: spec-check is in the plain list, so every approved ticket's pin would change"
# the pinned list is the same as the default's without the node: adding it changes no project's pin (tools/sprint _pipeline_state hashes it)
fakedef "$(awk '/^  - id: spec-check$/ { skip = 1; next } skip && /^  - id: / { skip = 0 } !skip' "$ROOT/skills/sprint/pipeline.yaml")" resolve
[[ "$FRC" == 0 && "$FOUT" == "$("$P" resolve)" ]] || fail "pipeline: the plain list differs from the default without spec-check (exit $FRC): $FOUT"
d="$(mkproj 'extends: canon-default\noff: [spec-check]\n')"
[[ "$("$P" resolve --project "$d" --full | awk -F'\t' '$2 == "spec-check" { print $4 }')" == off ]] || fail "pipeline: a project cannot switch spec-check off"
[[ "$("$P" resolve --project "$d")" == "$("$P" resolve)" ]] || fail "pipeline: switching spec-check off changed the pinned list"
AP='  - id: approve-plan\n    kind: you\n    order: 30\n    locked: true\n    reason: "r"\n'
refuse_default "node 'a': before_approval must be true" "${N1}    before_approval: false\n${AP}"
refuse_default "node 'a': before_approval needs the approve-plan node" "${N1}    before_approval: true\n"
refuse_default "node 'a': before_approval needs an order below approve-plan's" "nodes:\n  - id: a\n    kind: gate\n    order: 90\n    locked: false\n    before_approval: true\n${AP}"
refuse_default "node 'a': before_approval needs an order below approve-plan's" "nodes:\n  - id: a\n    kind: gate\n    order: 31\n    locked: false\n    before_approval: true\n${AP}"   # just after it
fakedef "nodes:\n  - id: a\n    kind: agent\n    order: 29\n    locked: false\n    before_approval: true\n${AP}" resolve
[[ "$FRC" == 0 && "$FOUT" == "30 approve-plan you on locked" ]] || fail "pipeline: a node just before approve-plan was refused or pinned (exit $FRC): $FOUT"

# ── more project-file shapes ──
d="$(mkproj 'extends: canon-default\noff: [ ]\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n')"
got="$("$P" resolve --project "$d" --full | awk -F'\t' '$6 == "wrapup"' | cut -f1,2,6)"   # by group, not line number (t-9b13 added a node above)
assert_eq "50	doc-audit	wrapup
52	code-reviewer	wrapup
54	code-simplifier	wrapup" "$got"
refuse "unknown node 'nope'" 'extends: canon-default\nwrapup-order: [doc-audit, nope, code-reviewer]\n'
refuse "listed twice in wrapup-order" 'extends: canon-default\nwrapup-order: [doc-audit, doc-audit, code-reviewer]\n'
refuse "must be [id, id]" 'extends: canon-default\noff: [break-it\n'
refuse "must be [id, id]" 'extends: canon-default\noff: [a[b]\n'
refuse "unsupported line" 'extends: canon-default\n  - break-it\n'
refuse "unsupported line" 'extends: canon-default\noff:\n  - break-it\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n  - doc-audit\n'
refuse "bad node id" 'extends: canon-default\noff:\n  - Break It\n'
d="$(mkproj 'extends: canon-default\n')"; rm "$d/canon-config/pipeline.yaml"; mkdir "$d/canon-config/pipeline.yaml"
out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: a folder named pipeline.yaml was read" || [[ "$out" == *"not a regular file"* ]] || fail "pipeline: folder-as-file refusal said: $out"
if [[ "$(id -u)" != 0 ]]; then   # root reads anything (the cloud container), so the check cannot be shown there
  d="$(mkproj 'extends: canon-default\n')"; chmod 000 "$d/canon-config/pipeline.yaml"
  out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: an unreadable project file was read" || [[ "$out" == "pipeline: "*"not readable" ]] || fail "pipeline: unreadable refusal said: $out"
  chmod 600 "$d/canon-config/pipeline.yaml"
fi

# ── survivors of the mutation sweep: line numbers, exact messages, list shapes, blank lines, a relative symlink ──
refuse "line 2: bad node id 'Break_It'" 'extends: canon-default\noff: [Break_It]\n'
refuse "line 2: node 'break-it' listed twice in off" 'extends: canon-default\noff: [break-it, break-it]\n'
refuse "line 2: node 'doc-audit' listed twice in wrapup-order" 'extends: canon-default\nwrapup-order: [doc-audit, doc-audit]\n'
refuse "wrapup-order twice" 'extends: canon-default\nwrapup-order: []\nwrapup-order: []\n'
# t-7a51: the light check line
refuse "light-check twice" 'extends: canon-default\nlight-check: on\nlight-check: off\n'
refuse "light-check must be on or off" 'extends: canon-default\nlight-check: yes\n'
for v in on off; do d="$(mkproj "extends: canon-default\nlight-check: $v\n")"; [[ "$("$P" light --project "$d")" == "$v" ]] || fail "pipeline: light-check: $v read as $("$P" light --project "$d")"; "$P" check --project "$d" >/dev/null || fail "pipeline: light-check: $v refused"; done
d="$(mkproj 'extends: canon-default\n')"; [[ "$("$P" light --project "$d")" == off ]] || fail "pipeline: no light-check line is not off"
[[ "$("$P" light)" == off ]] || fail "pipeline: canon's default light check is not off"
refuse "line 3: bad node id 'Break It'" 'extends: canon-default\noff:\n  - Break It\n'
refuse "line 2: off must be [id, id]" 'extends: canon-default\noff: a]\n'
refuse "line 2: off must be [id, id]" 'extends: canon-default\noff: [a]b]\n'
refuse "line 3: unsupported line" 'extends: canon-default\noff:\nbreak-it\n'
d="$(mkproj 'extends: canon-default\n\n   \n# note\n\noff: [break-it]\n\t\n')"
got="$("$P" resolve --project "$d" 2>&1)" || fail "pipeline: blank or whitespace-only lines in a project file were refused: $got"
[[ "$got" == *"62 break-it agent off open"* ]] || fail "pipeline: blank or whitespace-only lines in a project file were refused: $got"
fakedef 'x: 1\n' resolve
[[ "$FOUT" == *"line 1: expected 'nodes:' first"* ]] || fail "pipeline: a bad default did not name its line: $FOUT"
fakedef 'nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: false\n    color: red\n' resolve
[[ "$FOUT" == *"line 6: unknown field 'color'"* ]] || fail "pipeline: a bad default field did not name line 6: $FOUT"
fakedef '\n\n# c\nnodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: false\n' resolve
[[ "$FRC" == 0 ]] || fail "pipeline: blank and comment lines in the default were refused: $FOUT"
usage_out="$("$P" --help)"
[[ "$usage_out" != "#"* && "$usage_out" != *$'\n#'* ]] || fail "pipeline: --help prints raw comment markers: $usage_out"
# run through a RELATIVE symlink (the readlink result is relative to the link's folder)
fakedef 'nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: false\n' resolve
ln -s tools/pipeline.sh "$T/fk/rel-link"
assert_eq "1 a step on open" "$(cd "$T/cwd" && "$T/fk/rel-link" resolve)"

# ── a refusal never echoes control bytes (a hostile id with an escape sequence must not reach the user's terminal) ──
for bad in $'\033[31mred' $'\033]8;;http://x\007link' $'a\x01b' $'tab\there' $'\xe2\x80\xaeevil'; do
  d="$(mkproj 'extends: canon-default\n')"; printf 'extends: canon-default\noff: [%s]\n' "$bad" > "$d/canon-config/pipeline.yaml"
  out="$("$P" resolve --project "$d" 2>&1)" && fail "pipeline: a hostile id was accepted: $(printf '%q' "$bad")"
  [[ "$out" == "pipeline: "* && -z "$(printf '%s' "$out" | LC_ALL=C tr -d '[:print:]')" ]] || fail "pipeline: a refusal echoed non-printable bytes for $(printf '%q' "$bad"): $(printf '%q' "$out")"
done

# ── nothing in a file is ever run (cwd is a scratch folder: a stray `touch` would land there) ──
mkdir -p "$T/cwd"
for body in 'extends: canon-default\noff: [$(touch PWNED)]\n' 'extends: canon-default\noff: [`touch PWNED`]\n' 'extends: canon-default\n# $(touch PWNED)\noff: [break-it]\n' 'extends: canon-default\noff: ["$(touch PWNED)"]\n'; do
  d="$(mkproj "$body")"; (cd "$T/cwd" && "$P" resolve --project "$d" >/dev/null 2>&1) || true
  [[ ! -e "$T/cwd/PWNED" ]] || fail "pipeline: a project file ran a command ($body)"
done

# ── the default file is read the same way: a hostile copy of it is refused, not run ──
mkdir -p "$T/fake/tools" "$T/fake/skills/sprint"; cp "$P" "$T/fake/tools/pipeline.sh"
printf 'nodes:\n  - id: a$(touch PWNED)\n    kind: step\n' > "$T/fake/skills/sprint/pipeline.yaml"
out="$(cd "$T/cwd" && "$T/fake/tools/pipeline.sh" resolve 2>&1)" && fail "pipeline: a default file with a hostile id was read" || [[ "$out" == *"bad node id"* && ! -e "$T/cwd/PWNED" ]] || fail "pipeline: hostile default id said: $out"

# ── malformed-input loop: wrong shapes, random mutations; exit 0 or 2, a one-line "pipeline:" message on 2, never a write ──
RANDOM=20261109
frags=('extends: canon-default' 'extends: canon-default' 'off: [break-it]' 'off: []' 'off:' '  - break-it' '  - eval' '  - nope' 'wrapup-order: [doc-audit, code-simplifier, code-reviewer]'
  'wrapup-order:' '  - doc-audit' 'nodes:' '  - id: x' '    kind: gate' '# comment' '' '   ' $'\t'"off: [a]" 'off: [$(touch PWNED)]' 'off: [`id`]' 'off: [a,,b]' 'off: [,]'
  'off: [../../etc/passwd]' 'off: null' 'off: ~' 'off: [[a]]' 'off: [a: b]' 'extends: "canon-default"' "extends: 'canon-default'" 'wrapup-order: [doc-audit, doc-audit, doc-audit]'
  '   deeply:    nested:      more' $'\xff\xfe' 'off: [ΩΩ]' 'off: [a'"$(printf 'b%.0s' $(seq 1 60))"']' '- - - -' '{' ']' '"' "'")
nf=${#frags[@]}
# t-0391: an accepted file resolves every default node (was a stale literal 14: bash 3.2's $RANDOM never drew an accepted case from this seed)
nodes="$(printf '%s\n' "$expect" | wc -l | tr -d ' ')"
for ((c = 1; c <= CASES; c++)); do
  lines=$((RANDOM % 7)); body=""
  for ((k = 0; k < lines; k++)); do body+="${frags[$((RANDOM % nf))]}"; (( RANDOM % 5 )) || body+=$'\r'; body+=$'\n'; done
  d="$(mktemp -d "$T/fz.XXXXXX")"; mkdir "$d/canon-config"; printf '%s' "$body" > "$d/canon-config/pipeline.yaml"
  rc=0; (cd "$T/cwd" && "$P" resolve --project "$d" >"$T/fz.out" 2>"$T/fz.err") || rc=$?
  [[ "$rc" == 0 || "$rc" == 2 ]] || fail "pipeline fuzz case $c: exit $rc for $(printf '%q' "$body"): $(head -c 300 "$T/fz.err")"
  if [[ "$rc" == 2 ]]; then
    [[ "$(wc -l < "$T/fz.err" | tr -d ' ')" == 1 && "$(head -c 10 "$T/fz.err")" == "pipeline: " ]] || fail "pipeline fuzz case $c: a refusal is not one 'pipeline:' line for $(printf '%q' "$body"): $(head -c 300 "$T/fz.err")"
  else
    [[ "$(wc -l < "$T/fz.out" | tr -d ' ')" == "$nodes" ]] || fail "pipeline fuzz case $c: accepted a file but printed other than $nodes nodes for $(printf '%q' "$body")"
  fi
  [[ -z "$(ls -A "$T/cwd")" ]] || fail "pipeline fuzz case $c: a file made the reader write ($(ls -A "$T/cwd"))"
  rm -rf "$d"
done

# ── drift: every gate name the docs list is a node id ──
nodeids="$("$P" ids)"
isnode() { grep -qxF -- "$1" <<<"$nodeids"; }
check_names() {   # check_names <where> <names...>
  local where="$1" n; shift
  [[ $# -gt 0 ]] || fail "pipeline drift: found no gate names in $where (the extraction is stale)"
  for n in "$@"; do isnode "$n" || fail "pipeline drift: $where names '$n', which is not a node of skills/sprint/pipeline.yaml (t-00e0; repo-check was removed in t-0a7c)"; done
}
# complete.md: the first column of the Wrapup Gates example rows
rows="$(awk '/^   ## Wrapup Gates/{f=1} f && /^   ```$/ {exit} f && /^   \| [a-z-]+ \| (ran|skipped|pending)/ { gsub(/^   \| /, ""); sub(/ \|.*/, ""); print }' "$ROOT/skills/sprint/reference/complete.md")"
# shellcheck disable=SC2086
check_names "complete.md's Wrapup Gates example" $rows
# wrapup/SKILL.md and docs/wrapup-gates.md: the pipeline line, `a → b → c → refresh docs`
wl="$(awk '/^## Pipeline/{f=1;next} f && /→/ {print; exit}' "$ROOT/skills/wrapup/SKILL.md" | sed 's/→/ /g; s/refresh docs//')"
# shellcheck disable=SC2086
check_names "skills/wrapup/SKILL.md's pipeline line" $wl
dl="$(grep -m1 'The wrapup pipeline itself is' "$ROOT/docs/wrapup-gates.md" | sed 's/^[^`]*`//; s/`.*$//; s/→/ /g; s/refresh docs//')"
# shellcheck disable=SC2086
check_names "docs/wrapup-gates.md's pipeline line" $dl
# docs/plugins.md: the backticked gate names in the wrapup.gate_started row
pl="$(grep -m1 '^| `wrapup.gate_started`' "$ROOT/docs/plugins.md" | sed 's/^[^(]*(//; s/).*$//' | grep -oE '`[a-z-]+`' | tr -d '`')"
# shellcheck disable=SC2086
check_names "docs/plugins.md's wrapup.gate_started gates" $pl
# t-749b: a project with no test command (test-stamp off) has no fast evidence either: fast-evidence goes off with it (protects the
# evaluator's gate-prompt, which would otherwise wait for a fast stamp that project cannot take); fast-evidence alone stays a choice
d="$(mkproj 'extends: canon-default\noff: [test-stamp]\n')"
assert_eq "95 fast-evidence step off open|105 test-stamp step off open" "$("$P" resolve --project "$d" | grep -E 'fast-evidence|test-stamp' | paste -sd'|' -)"
d="$(mkproj 'extends: canon-default\noff: [fast-evidence]\n')"
assert_eq "95 fast-evidence step off open|105 test-stamp step on open" "$("$P" resolve --project "$d" | grep -E 'fast-evidence|test-stamp' | paste -sd'|' -)"
d="$(mkproj 'extends: canon-default\noff: [test-stamp, fast-evidence]\n')"; "$P" resolve --project "$d" >/dev/null || fail "pipeline: listing both off was refused"
# ── t-84b1: the tier in `extends:`. The project's file names the tier; the tier table lives in the reader only ──
# legacy: `canon-default`, `balanced` and no file are one tier and one gate set (protects every existing project's approve pin and close)
legacy="$("$P" resolve --full --project "$T")"
for v in canon-default balanced; do
  d="$(mkproj "extends: $v\n")"
  assert_eq "$legacy" "$("$P" resolve --full --project "$d")"
  assert_eq "$expect" "$("$P" resolve --project "$d")"
  assert_eq "balanced" "$("$P" tier --project "$d")"
  assert_eq "off" "$("$P" light --project "$d")"
done
assert_eq "balanced" "$("$P" tier --project "$T")"
assert_eq "balanced" "$("$P" tier)"
tierrow() { "$P" resolve --full --project "$1" | awk -F'\t' -v id="$2" '$2 == id { print $4 "/" $10 }'; }
# economy: code-simplifier off, the light check on; every other node as canon's default
export CANON_USER_TIER=economy
d="$(mkproj 'extends: economy\n')"
assert_eq "economy" "$("$P" tier --project "$d")"; assert_eq "on" "$("$P" light --project "$d")"
assert_eq "off/light" "$(tierrow "$d" code-simplifier)"
assert_eq "on/normal" "$(tierrow "$d" spec-check)"; assert_eq "on/light,manual,normal" "$(tierrow "$d" reviewer)"
assert_eq "$(printf '%s\n' "$legacy" | grep -v "	code-simplifier	" | cut -f2,4 | paste -sd, -)" "$("$P" resolve --full --project "$d" | grep -v "	code-simplifier	" | cut -f2,4 | paste -sd, -)"
d="$(mkproj 'extends: economy\non: [code-simplifier, spec-check]\nlight-check: off\noff: [mutation-test]\n')"   # the user's switches on top
assert_eq "on/light" "$(tierrow "$d" code-simplifier)"; assert_eq "all/-" "$(tierrow "$d" spec-check)"; assert_eq "off/light,manual" "$(tierrow "$d" mutation-test)"
assert_eq "off" "$("$P" light --project "$d")"
# max: spec check and reviewer on every tier, light off, nothing switchable
export CANON_USER_TIER=max
d="$(mkproj 'extends: max\n')"
assert_eq "max" "$("$P" tier --project "$d")"; assert_eq "off" "$("$P" light --project "$d")"
assert_eq "all/-" "$(tierrow "$d" spec-check)"; assert_eq "all/light,manual" "$(tierrow "$d" reviewer)"; assert_eq "on/light" "$(tierrow "$d" code-simplifier)"
export CANON_USER_TIER=balanced
refuse "max: every check is locked" 'extends: max\noff: [mutation-test]\n'
refuse "line 2: max: every check is locked" 'extends: max\nlight-check: on\n'
refuse "max: every check is locked" 'extends: max\non: [reviewer]\n'
# checker-not-builder: the spec check and the reviewer on every tier and not switchable; the rest is the user's
d="$(mkproj 'extends: checker-not-builder\noff: [mutation-test]\n')"
assert_eq "all/-" "$(tierrow "$d" spec-check)"; assert_eq "all/light,manual" "$(tierrow "$d" reviewer)"
refuse "node 'reviewer' is set by the checker-not-builder tier and cannot be switched off" 'extends: checker-not-builder\noff: [reviewer]\n'
refuse "node 'spec-check' is set by the checker-not-builder tier" 'extends: checker-not-builder\noff: [mutation-test, spec-check]\n'
# the evaluator and the other locked nodes are never switchable, on any tier
for t in balanced economy checker-not-builder; do refuse "node 'eval' is locked" "extends: $t\\noff: [eval]\\n"; done
# on: switches a tier-gated node; code-simplifier only where the tier turned it off (economy)
refuse "node 'code-simplifier' is not tier-gated" 'extends: balanced\non: [code-simplifier]\n'
refuse "node 'code-simplifier' is not tier-gated" 'extends: checker-not-builder\non: [code-simplifier]\n'
# who fixes each node, for the board's Pipeline page: <id> <locked|tier|open> <on|off>
assert_eq "eval locked on" "$(CANON_USER_TIER=economy "$P" tier --project "$(mkproj 'extends: economy\n')" --nodes | awk -F'\t' '$1 == "eval" { print $1, $2, $3 }')"
assert_eq "code-simplifier open off" "$(CANON_USER_TIER=economy "$P" tier --project "$(mkproj 'extends: economy\n')" --nodes | awk -F'\t' '$1 == "code-simplifier" { print $1, $2, $3 }')"
assert_eq "spec-check tier on" "$(CANON_USER_TIER=max "$P" tier --project "$(mkproj 'extends: max\n')" --nodes | awk -F'\t' '$1 == "spec-check" { print $1, $2, $3 }')"
assert_eq "mutation-test tier on" "$(CANON_USER_TIER=max "$P" tier --project "$(mkproj 'extends: max\n')" --nodes | awk -F'\t' '$1 == "mutation-test" { print $1, $2, $3 }')"
assert_eq "reviewer tier on" "$(CANON_USER_TIER=checker-not-builder "$P" tier --project "$(mkproj 'extends: checker-not-builder\n')" --nodes | awk -F'\t' '$1 == "reviewer" { print $1, $2, $3 }')"
assert_eq "mutation-test open on" "$(CANON_USER_TIER=checker-not-builder "$P" tier --project "$(mkproj 'extends: checker-not-builder\n')" --nodes | awk -F'\t' '$1 == "mutation-test" { print $1, $2, $3 }')"
# ── t-90c6: an untouched project runs the person's Model tier; a project with a switch keeps its own ──
ut() { local t="$1"; shift; CANON_USER_TIER="$t" "$P" "$@"; }
for v in none canon-default economy max; do   # no file, and a file of extends: alone (blank lines and comments do not count)
  if [[ "$v" == none ]]; then d="$(mktemp -d "$T/proj.XXXXXX")"; else d="$(mkproj "# team\n\nextends: $v\n")"; fi
  assert_eq "economy" "$(ut economy tier --project "$d")"; assert_eq "on" "$(ut economy light --project "$d")"
  assert_eq "off/light" "$(CANON_USER_TIER=economy tierrow "$d" code-simplifier)"
  assert_eq "max" "$(ut max tier --project "$d")"; assert_eq "off" "$(ut max light --project "$d")"
  assert_eq "balanced" "$(ut balanced tier --project "$d")"
done
for sw in 'off: [mutation-test]' 'on: [reviewer]' 'light-check: on' 'wrapup-order: [doc-audit, code-simplifier, code-reviewer]'; do   # any other line: the file's own tier
  d="$(mkproj "extends: balanced\n$sw\n")"
  for u in economy max checker-not-builder; do assert_eq "balanced" "$(ut "$u" tier --project "$d")"; done
  assert_eq "$("$P" resolve --full --project "$d")" "$(ut economy resolve --full --project "$d")"
done
# the same without CANON_USER_TIER: a board that has user-tier answers; one that lacks it, one that prints nothing and one that prints junk are economy
stub() { printf '#!/usr/bin/env bash\nif [[ "${1:-}" == --help ]]; then echo "%s"; elif [[ "${1:-}" == user-tier ]]; then echo "%s"; echo user-tier >> "%s"; fi\n' "$1" "$2" "$T/stub-calls" > "$T/stub"; chmod +x "$T/stub"; : > "$T/stub-calls"; }
d="$(mkproj 'extends: balanced\n')"
stub "  user-tier <seed>   x" max;   assert_eq "max" "$(env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d")"
stub "  user-tier <seed>   x" "";    assert_eq "economy" "$(env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d")"
stub "  user-tier <seed>   x" nope;  assert_eq "economy" "$(env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d")"
stub "  model-summary <agent>" max;  assert_eq "economy" "$(env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d")"
assert_eq "economy" "$(CANON_USER_TIER=bogus SPRINT_CHECK_BIN="$T/none" "$P" tier --project "$d")"   # a value that is no tier is ignored, never read as one
# the binary is asked only for a project with no switch of its own (and never without --project)
stub "  user-tier <seed>   x" max
d2="$(mkproj 'extends: balanced\noff: [mutation-test]\n')"
env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d2" >/dev/null; env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" resolve >/dev/null
assert_eq "0" "$(wc -l < "$T/stub-calls" | tr -d ' ')"
env -u CANON_USER_TIER SPRINT_CHECK_BIN="$T/stub" "$P" tier --project "$d" >/dev/null
assert_eq "1" "$(wc -l < "$T/stub-calls" | tr -d ' ')"
# tier --as: that tier's table, no project; --as with --project is refused
assert_eq "code-simplifier open off" "$("$P" tier --as economy --nodes | awk -F'\t' '$1 == "code-simplifier" { print $1, $2, $3 }')"
assert_eq "reviewer tier on" "$("$P" tier --as max --nodes | awk -F'\t' '$1 == "reviewer" { print $1, $2, $3 }')"
"$P" tier --as bogus --nodes >/dev/null 2>&1 && fail "pipeline: tier --as bogus was accepted"
"$P" tier --as economy --project "$T" >/dev/null 2>&1 && fail "pipeline: tier --as with --project was accepted"
# ── t-525d: the tier ids are the seed's presets, so a fifth preset needs no edit here. Protects `pipeline.sh resolve` (every close, the Pipeline page)
# and the `extends:` and CANON_USER_TIER checks that used to hold their own list of ids ──
assert_eq "balanced economy max checker-not-builder" "$("$P" tiers | paste -sd' ' -)"; assert_eq "economy" "$("$P" tiers --default)"
sed 's/^  "presets": \[$/  "presets": [\n    { "id": "test5", "name": "Fifth" },/' "$ROOT/tools/sprint-check-app/model-tiers.json" > "$T/seed5.json"
export PIPELINE_SEED="$T/seed5.json"
assert_eq "test5 balanced economy max checker-not-builder" "$("$P" tiers | paste -sd' ' -)"; assert_eq "economy" "$("$P" tiers --default)"
d="$(mkproj 'extends: test5\n')"
assert_eq "test5" "$(ut test5 tier --project "$d")"                     # an untouched project follows the person's tier, the fifth one included
d="$(mkproj 'extends: test5\noff: [mutation-test]\n')"
assert_eq "test5" "$("$P" tier --project "$d")"                         # its own file: accepted as extends:
assert_eq "$("$P" resolve --project "$(mkproj 'extends: balanced\noff: [mutation-test]\n')")" "$("$P" resolve --project "$d")"   # no rule names it: Balanced's checks
assert_eq "test5" "$("$P" tier --as test5)"
unset PIPELINE_SEED
refuse "extends must be balanced, economy, max or checker-not-builder" 'extends: test5\n'          # without the seed's fifth preset, it is refused again
# ── t-1d4a: `resolve --as <tier>` is the table an untouched project gets on that tier (the Admin check list reads it, so it never holds its own copy
# of what a tier runs), and every check says what it does. Protects the Admin > Model tiers check list and Factory > Pipeline, which must agree ──
mkdir -p "$T/nofile"
for tier in $("$P" tiers); do
  assert_eq "$(CANON_USER_TIER="$tier" "$P" resolve --full --project "$T/nofile")" "$("$P" resolve --full --as "$tier")"                      # no file
  assert_eq "$(CANON_USER_TIER="$tier" "$P" resolve --full --project "$(mkproj 'extends: balanced\n')")" "$("$P" resolve --full --as "$tier")"  # extends: alone
done
col() { awk -F'\t' -v id="$1" -v c="$2" '$2 == id { print $c }'; }
assert_eq "off" "$("$P" resolve --full --as economy | col code-simplifier 4)"; assert_eq "on" "$("$P" resolve --full --as balanced | col code-simplifier 4)"
assert_eq "normal" "$("$P" resolve --full --as economy | col spec-check 10)"; assert_eq "all -" "$("$P" resolve --full --as max | col spec-check 4) $("$P" resolve --full --as max | col spec-check 10)"
rc=0; out="$("$P" resolve --as nope 2>&1)" || rc=$?; [[ $rc == 2 && "$out" == *"not a tier: nope"* ]] || fail "pipeline: resolve --as nope exited $rc: $out"
rc=0; out="$("$P" resolve --as economy --project "$T/nofile" 2>&1)" || rc=$?; [[ $rc == 2 && "$out" == *"--as takes no --project"* ]] || fail "pipeline: resolve --as with --project exited $rc: $out"
rc=0; out="$("$P" check --as economy 2>&1)" || rc=$?; [[ $rc == 2 ]] || fail "pipeline: check --as exited $rc: $out"
while IFS=$'\t' read -r _ id kind _ lk _ _ _ _ _ _ _ _ _ about; do                       # a check: not a You row, not a locked step
  [[ "$kind" == you || ( "$kind" == step && "$lk" == locked ) ]] && continue
  [[ -n "$about" && "$about" != "-" ]] || fail "pipeline: check $id has no about: line"
done < <("$P" resolve --full)
# t-e8fe: canon's own canon-config/pipeline.yaml is valid. Prod path: every `sprint` command in this repo reads it, and no other suite does.
"$P" check --project "$ROOT" >/dev/null || fail "pipeline: canon's own canon-config/pipeline.yaml is not valid"
# t-836a (C1, C2): `verifies` names what canon checks when a node's step ends, from canon's default only. Protects every `sprint`
# command that runs a node's rules.
want="spec-check report.model|approve-plan plan.clean-text|code-simplifier row.reason|code-reviewer row.reason|doc-audit row.reason|skill-eval row.reason|break-it row.reason|reviewer report.model|security-review row.reason|mutation-test row.reason|fast-evidence suites.optional|eval report.transcript,report.graded-head,report.model|"
assert_eq "$want" "$("$P" verifies | tr '\t\n' ' |')"
assert_eq "$(printf 'eval\treport.transcript,report.graded-head,report.model')" "$("$P" verifies eval)"
assert_eq "" "$("$P" verifies build)"
rc=0; out="$("$P" verifies nope 2>&1)" || rc=$?; [[ $rc == 2 && "$out" == *"unknown node 'nope'"* ]] || fail "pipeline: verifies nope exited $rc: $out"
rc=0; out="$("$P" check --project "$(mkproj 'extends: balanced\nverifies: report.model\n')" 2>&1)" || rc=$?
[[ $rc == 2 && "$out" == *"unsupported line"* ]] || fail "pipeline: a project verifies: was not refused ($rc): $out"
refuse_default "verifies must be node rule ids" "nodes:\n  - id: a\n    kind: step\n    order: 1\n    locked: false\n    verifies: Bad id\n"
# every id has a checker in tools/sprint or tools/evidence.sh, and only gate-done, eval-report check and approve run the node runner
for r in $("$P" verifies | cut -f2 | tr ',' ' '); do
  fn="_rule_${r//[.-]/_}"; grep -q "^$fn() {" "$ROOT/tools/sprint" "$ROOT/tools/evidence.sh" || fail "pipeline: no $fn() checks the rule $r"
done
# the runner's callers: approve, gate-done (the other gates) and the eval hand-back, which gate-done and eval-report check alone call
calls() { grep -v '^ *#' "$ROOT/tools/sprint" | grep -oE "$1" | LC_ALL=C sort | tr '\n' '|'; }
assert_eq '_verify_node "$(|_verify_node approve-plan|_verify_node eval|' "$(calls '_verify_node (eval|approve-plan|"\$\()')"
assert_eq '_eval_handback "$id" "$tdir" |_eval_handback "$id" "$tdir" "$name" report.model|' "$(calls '_eval_handback "\$id" "\$tdir"( "\$name" report\.model| )')"
echo "PASS: pipeline ($CASES fuzz cases)"
