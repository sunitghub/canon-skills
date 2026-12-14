#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

project="$(make_project)"
trap 'rm -rf "$project"' EXIT
cd "$project"

id="$("$TKT" create "Write tests" -t task -p 1 -d "Cover the ticket lifecycle")"

[[ "$id" =~ ^t-[a-f0-9]{4}$ ]] || fail "expected ticket ID to be four hex chars, got: $id"
assert_dir_exists ".tickets/$id"
assert_file_exists ".tickets/$id/ticket.md"
assert_grep "^id: $id$" ".tickets/$id/ticket.md"
assert_grep "^status: open$" ".tickets/$id/ticket.md"
assert_grep "^type: task$" ".tickets/$id/ticket.md"
assert_grep "^priority: 1$" ".tickets/$id/ticket.md"
assert_grep "^# Write tests$" ".tickets/$id/ticket.md"

# t-354b: --skills writes an allowlisted, order-preserving, deduped skills line.
sid="$("$TKT" create "maint" -t chore --skills "context-check, dead-code-cleanup ,bogus,context-check")"
assert_grep "^skills: context-check,dead-code-cleanup$" ".tickets/$sid/ticket.md"
grep -q "bogus" ".tickets/$sid/ticket.md" && fail "tkt --skills leaked a non-allowlisted skill" || true
# ...and no --skills → no skills line.
nsid="$("$TKT" create "plain" -t task)"
grep -q "^skills:" ".tickets/$nsid/ticket.md" && fail "tkt create without --skills wrote a skills line" || true

# t-2f53: ensure_tickets_dir seeds a .tickets/.gitignore for canon's own
# per-machine runtime files (so a project that tracks .tickets/ never commits
# them). The first `tkt create` above already ensured the dir.
assert_file_exists ".tickets/.gitignore"
assert_grep "^\.cockpit-\*$" ".tickets/.gitignore"
assert_grep "^ACTIVE$" ".tickets/.gitignore"
# t-41ff: import backups never ride in a commit; a block canon seeded earlier gains the line once, the rest untouched.
assert_grep "^\.before-import/$" ".tickets/.gitignore"
mkdir -p .tickets/t-bi/.before-import && : > .tickets/t-bi/.before-import/plan.md
git check-ignore -q .tickets/t-bi/.before-import/plan.md || fail "git does not ignore a ticket's .before-import/ file"
rm -rf .tickets/t-bi
printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\nACTIVE\nACTIVE.beat\n' > .tickets/.gitignore
"$TKT" create "Gains before-import" >/dev/null
assert_eq "$(printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\nACTIVE\nACTIVE.beat\n.before-import/\n*/gate-snapshot.txt\n*/gate-snapshot.txt.scope')" "$(cat .tickets/.gitignore)"
"$TKT" create "Gains it once" >/dev/null
assert_eq 1 "$(grep -cxF '.before-import/' .tickets/.gitignore)"; assert_eq 1 "$(grep -cxF '*/gate-snapshot.txt' .tickets/.gitignore)"   # t-b775: a tracked .tickets/ never commits a gate snapshot
# t-d8af: a canon-seeded block whose last line has no newline (or ends in NUL bytes) gets each new entry on its own line
printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\nACTIVE' > .tickets/.gitignore
"$TKT" create "No final newline" >/dev/null
assert_eq "$(printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\nACTIVE\nACTIVE.beat\n.before-import/\n*/gate-snapshot.txt\n*/gate-snapshot.txt.scope')" "$(cat .tickets/.gitignore)"

# ...and it must never clobber a user's existing .tickets/.gitignore.
preserve_project="$(make_project)"
mkdir -p "$preserve_project/.tickets"
printf 'custom-user-rule\n' > "$preserve_project/.tickets/.gitignore"
( cd "$preserve_project" && "$TKT" create "Preserve gitignore" >/dev/null )
assert_eq "custom-user-rule" "$(cat "$preserve_project/.tickets/.gitignore")"
rm -rf "$preserve_project"

start_output="$("$TKT" start "$id")"
assert_contains "$start_output" "$id: in_progress"
assert_eq "$id" "$(tr -d '[:space:]' < .tickets/ACTIVE)"
assert_grep "^status: in_progress$" ".tickets/$id/ticket.md"

current_output="$("$TKT" current)"
assert_contains "$current_output" "$id  in_progress  Write tests"

second_id="$("$TKT" create "Second ticket")"
"$TKT" start "$second_id" >/dev/null
assert_eq "$second_id" "$(tr -d '[:space:]' < .tickets/ACTIVE)"
assert_grep "^status: in_progress$" ".tickets/$second_id/ticket.md"

no_flag_output="$(run_fail "$TKT" close "$second_id")"
assert_contains "$no_flag_output" "has no sprint docs"
assert_contains "$no_flag_output" "--no-sprint"
assert_grep "^status: in_progress$" ".tickets/$second_id/ticket.md"

close_output="$("$TKT" close "$second_id" --no-sprint)"
assert_contains "$close_output" "$second_id: closed"
[[ ! -f .tickets/ACTIVE ]] || fail "expected ACTIVE to be cleared after closing active ticket"
assert_grep "^status: closed$" ".tickets/$second_id/ticket.md"

# t-dec8: a CLI close writes a `closed:` marker (the pre-commit hook keys off a co-added
# `closed:` line to tell a legit CLI close from a hand-edited status), and reopen removes it.
assert_grep "^closed: " ".tickets/$second_id/ticket.md"
"$TKT" reopen "$second_id" >/dev/null
assert_grep "^status: open$" ".tickets/$second_id/ticket.md"
grep -qE "^closed: " ".tickets/$second_id/ticket.md" && fail "expected reopen to remove the closed: marker" || true

# A ticket with sprint docs refuses close without --no-sprint, pointing to sprint complete
sprint_id="$("$TKT" create "Ticket with sprint docs")"
mkdir -p ".tickets/$sprint_id"
: > ".tickets/$sprint_id/acceptance.md"
: > ".tickets/$sprint_id/plan.md"
sprint_docs_output="$(run_fail "$TKT" close "$sprint_id")"
assert_contains "$sprint_docs_output" "has sprint docs"
assert_contains "$sprint_docs_output" "sprint complete"
assert_grep "^status: open$" ".tickets/$sprint_id/ticket.md"

force_close_output="$("$TKT" close "$sprint_id" --no-sprint)"
assert_contains "$force_close_output" "$sprint_id: closed"
assert_grep "^status: closed$" ".tickets/$sprint_id/ticket.md"

"$TKT" start "$id" >/dev/null
assert_eq "$id" "$(tr -d '[:space:]' < .tickets/ACTIVE)"
reopen_output="$("$TKT" reopen "$id")"
assert_contains "$reopen_output" "$id: open"
[[ ! -f .tickets/ACTIVE ]] || fail "expected ACTIVE to be cleared after reopening the active ticket"
assert_grep "^status: open$" ".tickets/$id/ticket.md"

missing_output="$(run_fail "$TKT" show does-not-exist)"
assert_contains "$missing_output" "Error: no ticket matching 'does-not-exist'"

# t-4481: find_ticket reads every id in one awk; the lookup rules stay get_field's: the id is the first "id: " in the frontmatter
# (CR stripped), not the folder name; a flat .tickets/<name>.md ticket counts; a partial id matches; two matches are ambiguous.
mkdir -p .tickets/zz-folder .tickets/zz-crlf
printf -- '---\nid: q-lookup1\nstatus: open\n---\n# by its id, not its folder\nid: q-body-only\n' > .tickets/zz-folder/ticket.md
printf -- '---\r\nid: q-lookup2\r\nstatus: open\r\n---\r\n# crlf\r\n' > .tickets/zz-crlf/ticket.md
printf -- '---\nid: q-flat3\nstatus: open\n---\n# flat\n' > .tickets/zz-flat.md
mkdir -p .tickets/zz-pre; printf -- 'id: q-pre-fm\n---\nid: q-in-fm\n---\n# an id line before the frontmatter is not the id\n' > .tickets/zz-pre/ticket.md
assert_contains "$("$TKT" show q-lookup1)" "q-lookup1"
assert_contains "$("$TKT" show lookup2)" "q-lookup2"
assert_contains "$("$TKT" show q-flat3)" "q-flat3"
assert_contains "$(run_fail "$TKT" show zz-folder)" "no ticket matching 'zz-folder'"
assert_contains "$(run_fail "$TKT" show q-body-only)" "no ticket matching 'q-body-only'"
assert_contains "$(run_fail "$TKT" show q-lookup)" "ambiguous ID 'q-lookup' — 2 matches"
assert_contains "$(run_fail "$TKT" show q-pre-fm)" "no ticket matching 'q-pre-fm'"
assert_contains "$("$TKT" show q-in-fm)" "q-in-fm"
mkdir -p .tickets/zz-second; printf -- '---\nstatus: open\nid: q-second-line\n---\n# the id line is not the first frontmatter line\n' > .tickets/zz-second/ticket.md
assert_contains "$("$TKT" show q-second-line)" "q-second-line"
rm -rf .tickets/zz-folder .tickets/zz-crlf .tickets/zz-flat.md .tickets/zz-pre .tickets/zz-second
# t-54c9: an exact id in its own folder is answered without the scan (send-issue's lookup on Windows). It wins over a longer id containing it
# and over another ticket sharing its id; a linked folder is never taken (the scan's find -type f does not take one either).
mkdir -p .tickets/q-exact .tickets/q-exact2 .tickets/zz-dup outside-tickets
printf -- '---\r\nid: q-exact\r\nstatus: open\r\n---\r\n# exact\r\n' > .tickets/q-exact/ticket.md
printf -- '---\nid: q-exact2\nstatus: open\n---\n# longer\n' > .tickets/q-exact2/ticket.md
printf -- '---\nid: q-exact\nstatus: open\n---\n# same id, other folder\n' > .tickets/zz-dup/ticket.md
printf -- '---\nid: q-link\nstatus: open\n---\n# behind a link\n' > outside-tickets/ticket.md
ln -s "$PWD/outside-tickets" .tickets/q-link
assert_contains "$("$TKT" show q-exact)" "Title:    q-exact"   # its own folder (a CRLF heading falls back to the folder name), not zz-dup
assert_contains "$(run_fail "$TKT" show q-exac)" "ambiguous ID 'q-exac' — 3 matches"
assert_contains "$(run_fail "$TKT" show q-link)" "no ticket matching 'q-link'"
mkdir -p .tickets/q-filelink; ln -s "$PWD/outside-tickets/ticket.md" .tickets/q-filelink/ticket.md
sed 's/^id: q-link$/id: q-filelink/' outside-tickets/ticket.md > outside-tickets/t && mv outside-tickets/t outside-tickets/ticket.md
assert_contains "$(run_fail "$TKT" show q-filelink)" "no ticket matching 'q-filelink'"
rm -rf .tickets/q-exact .tickets/q-exact2 .tickets/zz-dup .tickets/q-link .tickets/q-filelink outside-tickets

mkdir -p nested/deeper
(
  cd nested/deeper
  nested_id="$("$TKT" create "Nested ticket")"
  [[ -f "../../.tickets/$nested_id/ticket.md" ]] || fail "expected nested create to use project .tickets"
)

# ── tkt gate (t-4e57): eval sets the line, full removes it, no-arg prints, bad errors ─
gate_id="$("$TKT" create "Gate mode ticket")"
assert_contains "$("$TKT" gate "$gate_id")" "$gate_id: gate=full"
assert_contains "$("$TKT" gate "$gate_id" eval)" "$gate_id: gate=eval"
assert_grep "^gate: eval$" ".tickets/$gate_id/ticket.md"
assert_contains "$("$TKT" gate "$gate_id")" "$gate_id: gate=eval"
"$TKT" gate "$gate_id" full >/dev/null
grep -q "^gate:" ".tickets/$gate_id/ticket.md" && fail "expected 'gate:' line removed after 'gate full'" || true
assert_contains "$("$TKT" gate "$gate_id")" "$gate_id: gate=full"
bad_gate_output="$(run_fail "$TKT" gate "$gate_id" bogus)"
assert_contains "$bad_gate_output" "must be 'eval' or 'full'"

# ── tkt demo (t-dfaa): on sets demo: true, off removes it, no-arg prints, bad errors ─
demo_id="$("$TKT" create "Demo mode ticket")"
grep -q "^demo:" ".tickets/$demo_id/ticket.md" && fail "expected no 'demo:' line on a fresh ticket" || true
assert_contains "$("$TKT" demo "$demo_id")" "$demo_id: demo=false"
assert_contains "$("$TKT" demo "$demo_id" on)" "$demo_id: demo=true"
assert_grep "^demo: true$" ".tickets/$demo_id/ticket.md"
assert_contains "$("$TKT" demo "$demo_id")" "$demo_id: demo=true"
"$TKT" demo "$demo_id" off >/dev/null
grep -q "^demo:" ".tickets/$demo_id/ticket.md" && fail "expected 'demo:' line removed after 'demo off'" || true
assert_contains "$("$TKT" demo "$demo_id")" "$demo_id: demo=false"
bad_demo_output="$(run_fail "$TKT" demo "$demo_id" bogus)"
assert_contains "$bad_demo_output" "must be 'on' or 'off'"
demo_usage_output="$(run_fail "$TKT" demo)"
assert_contains "$demo_usage_output" "Usage: tkt demo <id> [on|off]"

# ── tkt manual (t-51c6): on sets manual: true, off removes it, no-arg prints, bad errors, JSON carries it, a high-risk plan warns ─
man_id="$("$TKT" create "Manual mode ticket")"
grep -q "^manual:" ".tickets/$man_id/ticket.md" && fail "expected no 'manual:' line on a fresh ticket" || true
assert_contains "$("$TKT" manual "$man_id")" "$man_id: manual=false"
assert_contains "$("$TKT" manual "$man_id" on)" "$man_id: manual=true"
assert_grep "^manual: true$" ".tickets/$man_id/ticket.md"
assert_contains "$("$TKT" manual "$man_id")" "$man_id: manual=true"
printf '# Plan\n\n## Sign-off\nTier: high-risk | Risk: x\n' > ".tickets/$man_id/plan.md"
assert_contains "$("$TKT" manual "$man_id" on 2>&1)" "high-risk sprint: Manual mode is refused"
"$TKT" manual "$man_id" off >/dev/null
grep -q "^manual:" ".tickets/$man_id/ticket.md" && fail "expected 'manual:' line removed after 'manual off'" || true
assert_contains "$(run_fail "$TKT" manual "$man_id" bogus)" "must be 'on' or 'off'"
assert_contains "$(run_fail "$TKT" manual)" "Usage: tkt manual <id> [on|off]"
assert_contains "$(run_fail "$TKT" manual t-zzzz on)" "no ticket matching"   # an unknown id writes nothing

# ── tkt learn (t-0232): distill close artifacts into an UNPROMOTED candidate ──

# 1. Deviations present → an UNPROMOTED candidate with the non-delivered rows + findings.
learn_id="$("$TKT" create "Learn distill ticket")"
cat > ".tickets/$learn_id/summary.md" <<'EOF'
# Summary

| Acceptance item | Status | Notes |
|---|---|---|
| Core behavior works | delivered | ok |
| Extra polish | waived | out of scope this sprint |
| Migration path | deferred | tracked in a follow-up |
EOF
cat > ".tickets/$learn_id/eval-report.md" <<'EOF'
evaluator-run-id: test-123
# Eval Report
## Findings
1. The guard only covers case A; case B is unverified.
## Verdict
fail: one partial
EOF
learn_out="$("$TKT" learn "$learn_id")"
assert_contains "$learn_out" "wrote UNPROMOTED learnings candidate"
assert_file_exists ".tickets/$learn_id/learnings.md"
assert_grep "^status: UNPROMOTED$" ".tickets/$learn_id/learnings.md"
cand="$(cat ".tickets/$learn_id/learnings.md")"
assert_contains "$cand" "Extra polish"
assert_contains "$cand" "Migration path"
assert_contains "$cand" "case A"
# a delivered row must NOT appear as a deviation
if [[ "$cand" == *"Core behavior works"* ]]; then fail "tkt learn: delivered row leaked into the candidate"; fi
# must never write to a durable store — only the ticket folder
[[ -f critique/canon-learnings.md ]] && fail "tkt learn must not create critique/canon-learnings.md" || true

# 2. Re-run refuses to clobber; --force regenerates.
reclobber="$(run_fail "$TKT" learn "$learn_id")"
assert_contains "$reclobber" "already exists"
force_out="$("$TKT" learn "$learn_id" --force)"
assert_contains "$force_out" "wrote UNPROMOTED learnings candidate"

# 3. Clean sprint (all delivered, no findings) → writes nothing, says so.
clean_id="$("$TKT" create "Clean sprint ticket")"
cat > ".tickets/$clean_id/summary.md" <<'EOF'
# Summary

| Acceptance item | Status | Notes |
|---|---|---|
| Everything shipped | delivered | ok |
EOF
cat > ".tickets/$clean_id/eval-report.md" <<'EOF'
evaluator-run-id: test-456
# Eval Report
## Findings
No findings.
## Verdict
pass: all good
EOF
clean_out="$("$TKT" learn "$clean_id")"
assert_contains "$clean_out" "nothing to distill"
[[ -f ".tickets/$clean_id/learnings.md" ]] && fail "tkt learn wrote a candidate for a clean sprint" || true

# 3b. (t-de16) A review-notes.md in the per-concern shape whose five lines are all
#     "none — checked …" is a clean pass: nothing to distill, the none lines are not findings.
shape_id="$("$TKT" create "Per-concern all none")"
cat > ".tickets/$shape_id/summary.md" <<'EOF'
# Summary

| Acceptance item | Status | Notes |
|---|---|---|
| Everything shipped | delivered | ok |
EOF
cat > ".tickets/$shape_id/eval-report.md" <<'EOF'
evaluator-run-id: test-de16
# Eval Report
## Findings
No findings.
## Verdict
pass: all good
EOF
cat > ".tickets/$shape_id/review-notes.md" <<'EOF'
# Review Notes
Model: test-model
Changed files: tools/tkt, tests/tkt.sh
## Findings
Scope creep: none — checked plan.md Files vs diff, plan.md:20
Visual regression: none — checked no UI files changed, tools/tkt:1
Dead code: none — checked no orphaned code, tools/tkt:730
Unnecessary complexity: none — checked one added rule, tools/tkt:731
Standards violations: none — checked efficiency.md, tools/tkt:731
## Verdict
YES
EOF
shape_out="$("$TKT" learn "$shape_id")"
assert_contains "$shape_out" "nothing to distill"
[[ -f ".tickets/$shape_id/learnings.md" ]] && fail "tkt learn treated per-concern 'none — checked' lines as findings" || true

# 3c. (t-de16) One real finding among four none lines: the candidate quotes only the finding.
shape2_id="$("$TKT" create "Per-concern one finding")"
cp ".tickets/$shape_id/summary.md" ".tickets/$shape2_id/summary.md"
cp ".tickets/$shape_id/eval-report.md" ".tickets/$shape2_id/eval-report.md"
sed 's|^Dead code: none.*|Dead code: tools/tkt:730 — orphaned awk variable [severity: low · confidence: med]|; s|^YES$|NO|' ".tickets/$shape_id/review-notes.md" > ".tickets/$shape2_id/review-notes.md"
"$TKT" learn "$shape2_id" >/dev/null
shape2_cand="$(cat ".tickets/$shape2_id/learnings.md")"
assert_contains "$shape2_cand" "orphaned awk variable"
if [[ "$shape2_cand" == *"none — checked"* ]]; then fail "tkt learn: a 'none — checked' line leaked into the candidate"; fi

# 4. Usage error with no id.
learn_usage="$(run_fail "$TKT" learn)"
assert_contains "$learn_usage" "Usage: tkt learn <id> [--force]"

# 5. (t-13b3) Reviewer-only findings: clean summary + evaluator pass, but the advisory reviewer
#    caught a defect → a candidate is still written and quotes it.
rev_id="$("$TKT" create "Reviewer only findings")"
cat > ".tickets/$rev_id/summary.md" <<'EOF'
# Summary

| Acceptance item | Status | Notes |
|---|---|---|
| Everything shipped | delivered | ok |
EOF
cat > ".tickets/$rev_id/eval-report.md" <<'EOF'
evaluator-run-id: test-789
# Eval Report
## Findings
No findings.
## Verdict
pass: all good
EOF
cat > ".tickets/$rev_id/review-notes.md" <<'EOF'
# Review Notes

## Findings

- `app.html:2807` — esc() does not escape a double quote, so title="..." is injectable. [severity: med · confidence: high]
- `spec.js:6432` — the hostile-name test never tries attribute breakout. [severity: low · confidence: high]

## Verdict

NO
EOF
rev_out="$("$TKT" learn "$rev_id")"
assert_contains "$rev_out" "wrote UNPROMOTED learnings candidate"
rev_cand="$(cat ".tickets/$rev_id/learnings.md")"
assert_contains "$rev_cand" "## Reviewer findings"
assert_contains "$rev_cand" "esc() does not escape a double quote"
assert_contains "$rev_cand" "never tries attribute breakout"
assert_contains "$rev_cand" "Advisory reviewer verdict: NO"
assert_contains "$rev_cand" "Lesson from the reviewer findings above"

# 6. Reviewer "No findings." + otherwise clean sprint → still writes nothing.
revclean_id="$("$TKT" create "Reviewer clean")"
cp ".tickets/$clean_id/summary.md" ".tickets/$revclean_id/summary.md"
cp ".tickets/$clean_id/eval-report.md" ".tickets/$revclean_id/eval-report.md"
printf '# Review Notes\n\n## Findings\n\nNo findings.\n\n## Verdict\n\nYES\n' > ".tickets/$revclean_id/review-notes.md"
revclean_out="$("$TKT" learn "$revclean_id")"
assert_contains "$revclean_out" "nothing to distill"
[[ -f ".tickets/$revclean_id/learnings.md" ]] && fail "tkt learn wrote a candidate for a reviewer-clean sprint" || true

# 6b. t-b360: NOTICED: lines and "not checked" items from the close reports are one list, `## Noticed and not checked`, and a sprint whose only
# findings are these still writes a candidate. A lower-case "noticed:", "checked" without "not", and a code line mentioning neither stay out.
nt_id="$("$TKT" create "Noticed lines")"
cp ".tickets/$clean_id/summary.md" ".tickets/$nt_id/summary.md"
cp ".tickets/$clean_id/eval-report.md" ".tickets/$nt_id/eval-report.md"
{
  printf '# Review Notes\n\n## Findings\n\nNo findings.\nDead code: none \xe2\x80\x94 checked tools/x:1\nnoticed: lower case is not the marker\n'
  printf 'NOTICED: tools/x:4 \xe2\x80\x94 a flake seen once\n- NOTICED: a bulleted one\n* Not Checked: the Windows VM\n'
  printf '```\nNOTICED: inside a code block\nnot checked in a block either\n```\n## Not checked\n'
  printf 'NOTICED: %s\n\n## Verdict\n\nYES\n' "$(head -c 500 /dev/zero | tr '\0' A)"
} > ".tickets/$nt_id/review-notes.md"
nt_out="$("$TKT" learn "$nt_id")"
[[ "$nt_out" != *"nothing to distill"* ]] || fail "a sprint with only NOTICED lines was called clean"
nt_f=".tickets/$nt_id/learnings.md"; assert_file_exists "$nt_f"
assert_grep "^## Noticed and not checked$" "$nt_f"
assert_grep "^- \[ \] NOTICED: tools/x:4 .* a flake seen once \\(review-notes.md\\)$" "$nt_f"
assert_grep "^- \[ \] NOTICED: a bulleted one \\(review-notes.md\\)$" "$nt_f"
assert_grep "^- \[ \] Not Checked: the Windows VM \\(review-notes.md\\)$" "$nt_f"
assert_eq 4 "$(grep -c '^- \[ \] .*(review-notes.md)$' "$nt_f")"
nt_sec="$(sed -n '/^## Noticed and not checked$/,/^## Candidate lessons$/p' "$nt_f")"   # no `| grep -q`: an early-exit reader SIGPIPEs its writer under pipefail
[[ "$nt_sec" != *"lower case is not the marker"* && "$nt_sec" != *"Dead code"* && "$nt_sec" != *"code block"* && "$nt_sec" != *"## Not checked"* ]] || fail "a line that is not NOTICED: or not checked reached the list"
long_line="$(grep '^- \[ \] NOTICED: AAA' "$nt_f")"
[[ "${#long_line}" -le 460 && "$long_line" == *"(see review-notes.md)"* ]] || fail "a 500-character line was not cut to 400"
assert_grep "^- \[ \] Lesson from the noticed lines above$" "$nt_f"
# the other two reports are read too, and more than 40 lines are cut
nt2_id="$("$TKT" create "Many noticed")"
cp ".tickets/$clean_id/summary.md" ".tickets/$nt2_id/summary.md"
{ printf 'evaluator-run-id: t-1\n## Findings\nNo findings.\n'; for i in $(seq 1 45); do printf 'NOTICED: item %s\n' "$i"; done; printf '## Verdict\npass: ok\n'; } > ".tickets/$nt2_id/eval-report.md"
printf '\n| Not checked: the macOS 27 path | delivered | ok |\n' >> ".tickets/$nt2_id/summary.md"
"$TKT" learn "$nt2_id" >/dev/null
assert_eq 40 "$(grep -c '^- \[ \] .*(eval-report.md)$' ".tickets/$nt2_id/learnings.md")"
# a sprint with a deviation and no such line gets no new section
nt3_id="$("$TKT" create "Deviation only")"
cp ".tickets/$clean_id/eval-report.md" ".tickets/$nt3_id/eval-report.md"
printf '# Summary\n\n| Item | Status | Notes |\n|---|---|---|\n| thing | deferred | later |\n' > ".tickets/$nt3_id/summary.md"
nt3_out="$("$TKT" learn "$nt3_id" 2>&1)"   # no review-notes.md here: reading a missing report must not print an error
[[ "$nt3_out" != *"No such file"* && "$nt3_out" != *"can't open"* && "$nt3_out" != *"cannot open"* ]] || fail "tkt learn complained about a missing report: $nt3_out"
assert_file_exists ".tickets/$nt3_id/learnings.md"
grep -q "Noticed and not checked" ".tickets/$nt3_id/learnings.md" && fail "a section appeared with no noticed line" || true
grep -q "Lesson from the noticed lines above" ".tickets/$nt3_id/learnings.md" && fail "a noticed lesson line appeared with no noticed line" || true
# each other source alone still writes a candidate (the clean-sprint exit needs all four to be empty)
nt4_id="$("$TKT" create "Evaluator finding only")"
cp ".tickets/$clean_id/summary.md" ".tickets/$nt4_id/summary.md"
printf 'evaluator-run-id: t-2\n## Findings\nFound a real problem at x:1.\n## Verdict\npass: ok\n' > ".tickets/$nt4_id/eval-report.md"
"$TKT" learn "$nt4_id" >/dev/null; assert_file_exists ".tickets/$nt4_id/learnings.md"
nt5_id="$("$TKT" create "Reviewer finding only")"
cp ".tickets/$clean_id/summary.md" ".tickets/$nt5_id/summary.md"; cp ".tickets/$clean_id/eval-report.md" ".tickets/$nt5_id/eval-report.md"
printf '# Review Notes\n\n## Findings\n\nA real defect at y:2 [severity: low]\n\n## Verdict\n\nNO\n' > ".tickets/$nt5_id/review-notes.md"
"$TKT" learn "$nt5_id" >/dev/null; assert_file_exists ".tickets/$nt5_id/learnings.md"

# 7. Malformed review-notes.md never errors or emits garbage: CRLF, empty, no bullets, a 5000-char line.
mal_id="$("$TKT" create "Malformed review notes")"
cp ".tickets/$rev_id/summary.md" ".tickets/$mal_id/summary.md"
cp ".tickets/$rev_id/eval-report.md" ".tickets/$mal_id/eval-report.md"
: > ".tickets/$mal_id/review-notes.md"
mal_out="$("$TKT" learn "$mal_id")"
assert_contains "$mal_out" "nothing to distill"
printf '# R\n\n## Findings\n\n\n## Verdict\n\nNO\n' > ".tickets/$mal_id/review-notes.md"
mal_out="$("$TKT" learn "$mal_id")"
assert_contains "$mal_out" "nothing to distill"
printf '# R\r\n\r\n## Findings\r\n\r\n- crlf finding one [severity: low]\r\n\r\n## Verdict\r\n\r\nNO\r\n' > ".tickets/$mal_id/review-notes.md"
"$TKT" learn "$mal_id" >/dev/null
mal_cand="$(cat ".tickets/$mal_id/learnings.md")"
assert_contains "$mal_cand" "crlf finding one [severity: low]"
assert_contains "$mal_cand" "Advisory reviewer verdict: NO."
if [[ "$mal_cand" == *$'\r'* ]]; then fail "tkt learn: CR leaked into the candidate"; fi
# 8. Real reviewer reports rarely use "- " bullets: review.md's template is one `file:line — issue` per line,
#    and headings carry suffixes. Every shape must still reach the candidate (t-13b3 reviewer finding).
for shape in bare numbered star; do
  shape_id="$("$TKT" create "Shape $shape")"
  cp ".tickets/$rev_id/summary.md" ".tickets/$shape_id/summary.md"
  cp ".tickets/$rev_id/eval-report.md" ".tickets/$shape_id/eval-report.md"
  case "$shape" in
    bare)     body='src/a.go:10 — first bare finding [severity: med]\n\nsrc/b.go:20 — second bare finding' ;;
    numbered) body='1. first numbered finding\n2. second numbered finding' ;;
    star)     body='* first star finding\n* second star finding' ;;
  esac
  printf '# R\n\n## Findings (advisory)\n\n%b\n\n## Verdict: NO — see above\n' "$body" > ".tickets/$shape_id/review-notes.md"
  "$TKT" learn "$shape_id" >/dev/null
  shape_cand="$(cat ".tickets/$shape_id/learnings.md")"
  assert_contains "$shape_cand" "first $shape finding"
  assert_contains "$shape_cand" "second $shape finding"
  assert_contains "$shape_cand" "Advisory reviewer verdict: NO — see above."
done

long_line="$(head -c 5000 /dev/zero | tr '\0' 'x')"
printf '## Findings\n\n- %s\n\n## Verdict\n\nNO\n' "$long_line" > ".tickets/$mal_id/review-notes.md"
"$TKT" learn "$mal_id" --force >/dev/null
assert_contains "$(cat ".tickets/$mal_id/learnings.md")" "(see review-notes.md)"
if grep -q "$(head -c 500 /dev/zero | tr '\0' 'x')" ".tickets/$mal_id/learnings.md"; then fail "tkt learn: an over-long reviewer line was not capped"; fi

# ── t-01a4: current_id() is per-worktree, not repo-wide ────────────────────

wt_project="$(make_project)"
(cd "$wt_project" && git commit -q --allow-empty -m init)

# Backward-compat baseline: single in_progress ticket, main checkout only —
# must resolve exactly as before this change (HIGH blast-radius mitigation).
(
  cd "$wt_project"
  solo_id="$("$TKT" create "Solo ticket" -t task)"
  "$TKT" start "$solo_id" >/dev/null
  cur_out="$("$TKT" current)"
  assert_contains "$cur_out" "$solo_id"
  "$TKT" close "$solo_id" --no-sprint >/dev/null
)

# Two real worktrees, one in_progress ticket bound to each (via .cockpit-cwd,
# same as the daemon/cmd_start would write) — tkt current from EACH worktree
# resolves to ITS OWN ticket independently, no "multiple in-progress" error.
(
  cd "$wt_project"
  wt_a_id="$("$TKT" create "Worktree A ticket" -t task)"
  "$TKT" start "$wt_a_id" >/dev/null
  printf '%s\n' "$(cd "$wt_project" && pwd -P)" > ".tickets/$wt_a_id/.cockpit-cwd"

  worktree_b="$wt_project-worktrees/feat-b"
  mkdir -p "$(dirname "$worktree_b")"
  git worktree add -q -b "sprint/feat-b" "$worktree_b" >/dev/null 2>&1

  wt_b_id="$("$TKT" create "Worktree B ticket" -t task)"
  "$TKT" start "$wt_b_id" >/dev/null
  printf '%s\n' "$(cd "$worktree_b" && pwd -P)" > ".tickets/$wt_b_id/.cockpit-cwd"

  # From the main checkout: resolves to A, not B, not an error.
  main_cur="$("$TKT" current)"
  assert_contains "$main_cur" "$wt_a_id"

  # From worktree B: resolves to B, not A, not an error — the whole point.
  wt_b_cur="$(cd "$worktree_b" && "$TKT" current)"
  assert_contains "$wt_b_cur" "$wt_b_id"

  git worktree remove -f "$worktree_b" >/dev/null 2>&1 || true
  "$TKT" close "$wt_a_id" --no-sprint >/dev/null
  "$TKT" close "$wt_b_id" --no-sprint >/dev/null
)

# Two tickets in_progress in the SAME worktree stays a genuine, hard error —
# never silently resolved to either one.
(
  cd "$wt_project"
  same_a="$("$TKT" create "Same-worktree A" -t task)"
  same_b="$("$TKT" create "Same-worktree B" -t task)"
  "$TKT" start "$same_a" >/dev/null
  here="$(pwd -P)"
  printf '%s\n' "$here" > ".tickets/$same_a/.cockpit-cwd"
  # Force B in_progress too, bypassing the gate (simulating the anomaly
  # directly, since the gate itself should normally prevent this).
  sed -i.bak 's/^status: open$/status: in_progress/' ".tickets/$same_b/ticket.md" && rm -f ".tickets/$same_b/ticket.md.bak"
  printf '%s\n' "$here" > ".tickets/$same_b/.cockpit-cwd"

  set +e
  err_out="$("$TKT" current 2>&1)"
  err_rc=$?
  set -e
  [[ "$err_rc" -eq 2 ]] || fail "expected rc 2 for same-worktree double in_progress, got $err_rc"
  assert_contains "$err_out" "multiple in-progress tickets bound to this worktree"
  # t-1cf5: names each competing id and a fix that works (tkt reopen), not tkt start
  assert_contains "$err_out" "$same_a"
  assert_contains "$err_out" "$same_b"
  assert_contains "$err_out" "run 'tkt reopen <id>' on all but the one you are working on"
)

rm -rf "$wt_project" "$wt_project-worktrees"

# ── t-01a4 (review finding): bare `tkt start` also binds a worktree ────────
# Distinct from the "two worktrees" case above, which starts BOTH tickets via
# tkt start too but never isolated this specific gap: a ticket started with
# no sprint/daemon involvement at all must still be visible to `tkt current`
# from its own worktree, not silently invisible there.

bare_project="$(make_project)"
(cd "$bare_project" && git commit -q --allow-empty -m init)
(
  cd "$bare_project"
  bare_wt="$bare_project-worktrees/bare"
  mkdir -p "$(dirname "$bare_wt")"
  git worktree add -q -b sprint/bare "$bare_wt" >/dev/null

  cd "$bare_wt"
  bare_id="$("$TKT" create "Bare start" -t task)"
  "$TKT" start "$bare_id" >/dev/null

  assert_file_exists "$bare_project/.tickets/$bare_id/.cockpit-cwd"
  assert_eq "$(pwd -P)" "$(cat "$bare_project/.tickets/$bare_id/.cockpit-cwd")"
  assert_contains "$("$TKT" current)" "$bare_id"

  # From the main checkout, this worktree-bound ticket must NOT show as active.
  main_cur_rc=0
  (cd "$bare_project" && "$TKT" current >/dev/null 2>&1) || main_cur_rc=$?
  [[ "$main_cur_rc" -eq 1 ]] || fail "expected main checkout to see no active ticket, got rc $main_cur_rc"

  "$TKT" close "$bare_id" --no-sprint >/dev/null
  cd "$bare_project"
  git worktree remove -f "$bare_wt" >/dev/null 2>&1 || true
)
rm -rf "$bare_project" "$bare_project-worktrees"

# t-262a: --json on ls/show. Parsed with node (never the escaper under test) and compared with what went in.
jq_node() { node -e 'const j=JSON.parse(require("fs").readFileSync(0,"utf8"));const r=(function(j){return eval(process.argv[1])})(j);process.stdout.write(typeof r==="string"?r:JSON.stringify(r))' "$1"; }
assert_json_eq() { # <expected> <js expr over j> <json>
  local actual; actual="$(printf '%s' "$3" | jq_node "$2")" || fail "output is not valid JSON: $3"
  assert_eq "$1" "$actual"
}
# t-51c6: the JSON carries manual next to demo
assert_json_eq "false" 'String(j.manual)' "$("$TKT" show "$man_id" --json)"
"$TKT" manual "$man_id" on >/dev/null
assert_json_eq "true|false" '[j.manual,j.demo].join("|")' "$("$TKT" show "$man_id" --json)"
"$TKT" manual "$man_id" off >/dev/null

json_project="$(make_project)"
(
  cd "$json_project"
  none_ls="$("$TKT" ls --json)"; assert_eq "[]" "$none_ls"
  none_status="$("$TKT" ls --status=open --json)"; assert_eq "[]" "$none_status"

  open_id="$("$TKT" create "Plain one" -t bug -p 1 -d "Body line")"
  done_id="$("$TKT" create "Done one" -t task -p 3)"
  "$TKT" close "$done_id" --no-sprint >/dev/null
  arch_id="$("$TKT" create "Archived one" -t chore)"
  "$TKT" archive "$arch_id" >/dev/null

  all="$("$TKT" ls --json)"
  assert_json_eq "2" "j.length" "$all"
  assert_json_eq "$open_id,bug,open,1,Plain one" 'j.filter(t=>t.id==="'"$open_id"'").map(t=>[t.id,t.type,t.status,t.priority,t.title].join(","))[0]' "$all"
  assert_json_eq "number" 'typeof j[0].priority' "$all"
  assert_eq "Archived one" "$("$TKT" ls --status=archived --json | jq_node 'j[0].title')"
  assert_json_eq "1" "j.length" "$("$TKT" ls --status=closed --json)"
  assert_json_eq "hidden" 'j.map(t=>t.title).includes("Archived one")?"shown":"hidden"' "$all"
  assert_json_eq "[]" "j" "$("$TKT" ls --status=in_progress --json)"
  # --json before the filter works too.
  assert_json_eq "1" "j.length" "$("$TKT" ls --json --status open)"

  shown="$("$TKT" show "$open_id" --json)"
  assert_json_eq "$open_id|open|bug|1|Plain one|Body line" '[j.id,j.status,j.type,j.priority,j.title,j.body].join("|")' "$shown"
  assert_json_eq "false|0|false" '[j.eval_override,j.eval_fail_count,j.demo].join("|")' "$shown"
  assert_json_eq "string" 'typeof j.created' "$shown"
  assert_eq "$(awk '/^created: /{print $2; exit}' ".tickets/$open_id/ticket.md")" "$(printf '%s' "$shown" | jq_node 'j.created')"
  # Gate fields are real types, read from the frontmatter when present.
  sed -i.bak 's/^eval_override: .*/eval_override: true/; s/^eval_fail_count: .*/eval_fail_count: 2/' ".tickets/$open_id/ticket.md"; rm -f ".tickets/$open_id/ticket.md.bak"
  "$TKT" demo "$open_id" on >/dev/null
  assert_json_eq "true|2|true" '[j.eval_override,j.eval_fail_count,j.demo].join("|")' "$("$TKT" show "$open_id" --json)"

  # Text mode is unchanged.
  text="$("$TKT" show "$open_id")"
  assert_contains "$text" "Title:    Plain one"
  [[ "$text" != *'{'* ]] || fail "text mode printed JSON"
  assert_eq "$(printf '%-10s  %-12s  %-8s  p%s  %s' "$open_id" open bug 1 "Plain one")" "$("$TKT" ls --status=open)"
  assert_contains "$("$TKT" ls)" "$(printf '%-10s  %-12s  %-8s  p%s  %s' "$done_id" closed task 3 "Done one")"

  # Hostile free text round-trips and cannot inject a key.
  h_title=$'quo"te back\\slash tab\there a","id":"x'
  h_body=$'line1\nline2 \x01 caf\xc3\xa9 \xe2\x9c\x93\n\nlast'
  hid="$("$TKT" create "$h_title" -d "$h_body")"
  hshown="$("$TKT" show "$hid" --json)"
  assert_json_eq "$hid" "j.id" "$hshown"
  assert_eq "$h_title" "$(printf '%s' "$hshown" | jq_node 'j.title')"
  assert_eq "$h_body" "$(printf '%s' "$hshown" | jq_node 'j.body')"
  assert_json_eq "1" 'j.filter(t=>t.id==="'"$hid"'").length' "$("$TKT" ls --json)"
  assert_eq "$h_title" "$("$TKT" ls --json | jq_node 'j.filter(t=>t.id==="'"$hid"'")[0].title')"

  # t-8543: only the title line is dropped; a `# ` comment in a code block and a `---` rule are content.
  c_body=$'Run:\n```\n# list files\nls\n```\n---\n# Later heading'
  cid="$("$TKT" create "Code one" -d "$c_body")"
  assert_eq "$c_body" "$("$TKT" show "$cid" --json | jq_node 'j.body')"
  ctext="$("$TKT" show "$cid")"
  assert_contains "$ctext" "$c_body"
  [[ "$(grep -c 'Code one' <<<"$ctext")" == 1 ]] || fail "the title line was printed in the body too: $ctext"

  # Every control character U+0001-U+001F (except newline, which the Description keeps as a line break) survives.
  ctl_title=""; for n in 1 2 3 4 5 6 7 8 11 12 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31; do ctl_title+="$(printf "\\x$(printf '%02x' "$n")")"; done
  cid="$("$TKT" create "c${ctl_title}d")"
  assert_eq "c${ctl_title}d" "$("$TKT" show "$cid" --json | jq_node 'j.title')"
  # A body past Windows' ~32 KB environment-variable cap round-trips: many lines, and one 100 KB line.
  big_lines="$(head -c 60000 /dev/urandom | base64 | fold -w 76)"$'\n'"$(printf 'q"\\%.0s' $(seq 1 3000))"
  bid="$("$TKT" create "big lines" -d "$big_lines")"
  assert_eq "$big_lines" "$("$TKT" show "$bid" --json | jq_node 'j.body')"
  big_one="$(head -c 75000 /dev/urandom | base64 | tr -d '\n')"
  oid="$("$TKT" create "one long line" -d "$big_one")"
  assert_eq "$big_one" "$("$TKT" show "$oid" --json | jq_node 'j.body')"
  # CRLF in a hand-edited ticket: no stray \r in id/status.
  printf -- '---\r\nid: t-cr01\r\nstatus: open\r\ntype: task\r\npriority: 2\r\ncreated: 2026-01-01T00:00:00Z\r\n---\r\n# Crlf\r\n' > .tickets/t-cr01.md
  assert_json_eq "t-cr01|open|2" '[j.id,j.status,j.priority].join("|")' "$("$TKT" show t-cr01 --json)"

  # A malformed ticket never turns a number field into a string: priority missing or non-numeric is null.
  printf -- '---\nid: t-np01\nstatus: open\ntype: task\ncreated: 2026-01-01T00:00:00Z\n---\n# No priority\n' > .tickets/t-np01.md
  printf -- '---\nid: t-np02\nstatus: open\ntype: task\npriority: high\ncreated: 2026-01-01T00:00:00Z\n---\n# Odd priority\n' > .tickets/t-np02.md
  for np in t-np01 t-np02; do
    assert_json_eq "null" 'j.priority' "$("$TKT" show "$np" --json)"
    assert_json_eq "null" 'j.filter(t=>t.id==="'"$np"'")[0].priority' "$("$TKT" ls --json)"
  done
  # Only the title line is dropped: a later "# " line is body, in JSON exactly as in text mode (t-8543).
  printf -- '---\nid: t-hd01\nstatus: open\ntype: task\npriority: 2\ncreated: 2026-01-01T00:00:00Z\n---\n# Title\n\nkept\n# kept heading\nalso kept\n' > .tickets/t-hd01.md
  assert_eq $'kept\n# kept heading\nalso kept' "$("$TKT" show t-hd01 --json | jq_node 'j.body')"
  hd_text="$("$TKT" show t-hd01)"
  assert_contains "$hd_text" $'kept\n# kept heading\nalso kept'
  [[ "$hd_text" != *"# Title"* ]] || fail "text mode printed the title line in the body"

  # Errors: usage message on stderr, nothing on stdout, exit 1.
  for bad in nosuch "t-"; do
    rc=0; out="$("$TKT" show "$bad" --json 2>/dev/null)" || rc=$?
    [[ "$rc" -eq 1 ]] || fail "show $bad --json: expected exit 1, got $rc"
    assert_eq "" "$out"
  done
  rc=0; out="$("$TKT" show --json 2>/dev/null)" || rc=$?
  [[ "$rc" -eq 1 && -z "$out" ]] || fail "show --json with no id must exit 1 with empty stdout"
)
rm -rf "$json_project"

# t-3abc: a ticket closed where it lives in a worktree's OWN copy (an adopted worktree, .tickets/ gitignored) is copied back to the main
# checkout's folder, so main is not left 'open' once the worktree goes. Where the ticket is main's (a plain worktree) or .tickets/ is tracked,
# nothing is copied. tkt close is what sprint complete calls for every worktree-bound sprint.
(
  cb="$(mktemp -d)"; trap 'rm -rf "$cb"' EXIT
  m="$cb/main"; mkdir -p "$m"; git -C "$m" init -q; cd "$m"
  git config user.name t; git config user.email t@e; printf '.tickets/\n' > .gitignore; git add .gitignore; git commit -qm base
  cid="$("$TKT" create "copy back" -t task)"; mf=".tickets/$cid/ticket.md"
  printf 'github: acme/app#9\n' > "$cb/gh"; awk -v l="$(cat "$cb/gh")" '/^---$/ && ++n == 2 { print l } { print }' "$mf" > "$cb/t" && mv "$cb/t" "$mf"
  echo "main-lock" > ".tickets/$cid/.cockpit-cwd"
  wt="$cb/wt"; git worktree add -q "$wt" -b feat/cb
  mkdir -p "$wt/.tickets"; cp -R ".tickets/$cid" "$wt/.tickets/$cid"   # what the adopt handler does
  # main's per-machine lines differ from the copy's: github is in both with another value (replaced in place), runs only in main (inserted)
  sed -i.bak 's/^github: .*/github: other\/repo#1/' "$wt/.tickets/$cid/ticket.md" && rm -f "$wt/.tickets/$cid/ticket.md.bak"
  awk '/^---$/ && ++n == 2 { print "runs: github" } { print }' "$mf" > "$cb/t" && mv "$cb/t" "$mf"
  mkdir -p "$wt/.tickets/$cid/notes"; echo n > "$wt/.tickets/$cid/notes/n.md"   # a file in a subfolder is copied too
  echo "wt-lock" > "$wt/.tickets/$cid/.cockpit-cwd"   # the worktree's own marker differs from main's
  (cd "$wt" && "$TKT" close "$cid" --no-sprint >/dev/null)
  echo "evidence" > "$wt/.tickets/$cid/summary.md"
  ln -s /etc/hosts "$wt/.tickets/$cid/link.md"
  # reopen-and-close again so the copy carries the new files (the first close ran before they existed)
  (cd "$wt" && "$TKT" reopen "$cid" >/dev/null 2>&1; out="$("$TKT" close "$cid" --no-sprint 2>&1)"; printf '%s' "$out" > "$cb/out")
  assert_contains "$(cat "$cb/out")" "copied $cid's closed folder back to"
  assert_grep "^status: closed$" "$mf"
  assert_file_exists ".tickets/$cid/summary.md"
  [[ ! -e ".tickets/$cid/link.md" ]] || fail "copy-back followed or copied a symlink"
  assert_eq "main-lock" "$(cat ".tickets/$cid/.cockpit-cwd")"   # main's lock marker is main's
  assert_grep "^github: acme/app#9$" "$mf"; assert_grep "^runs: github$" "$mf"   # main's per-machine lines survived the copy
  [[ "$(grep -c '^github:' "$mf")" == 1 && "$(grep -c '^runs:' "$mf")" == 1 ]] || fail "a per-machine line was duplicated"
  assert_file_exists ".tickets/$cid/notes/n.md"
  [[ -z "$(awk '/^---$/ { n++; next } n == 1 && NF == 0' "$mf")" ]] || fail "copy-back left a blank line in the frontmatter"   # an absent field is skipped, not written empty
  # no worktree copy: the close writes main's own folder and prints no copy-back line
  pid2="$("$TKT" create "plain wt" -t task)"; wt2="$cb/wt2"; git worktree add -q "$wt2" -b feat/cb2
  out="$(cd "$wt2" && "$TKT" close "$pid2" --no-sprint 2>&1)"
  [[ "$out" != *"copied"* ]] || fail "a worktree with no copy printed a copy-back line: $out"
  assert_grep "^status: closed$" ".tickets/$pid2/ticket.md"
  # t-cb0a: tkt copy-back (the board runs it after Done/Discard wrote the worktree's copy) copies without a status change of its own
  sed -i.bak 's/^status: .*/status: cancelled/' "$wt/.tickets/$cid/ticket.md" && rm -f "$wt/.tickets/$cid/ticket.md.bak"
  out="$(cd "$wt" && "$TKT" copy-back "$cid" 2>&1)"
  assert_contains "$out" "copied $cid's closed folder back to"; assert_grep "^status: cancelled$" "$mf"; assert_grep "^github: acme/app#9$" "$mf"
  out="$(cd "$wt2" && "$TKT" copy-back "$pid2" 2>&1)"; assert_eq "" "$out"   # no worktree copy: nothing to do, nothing said
  rc=0; out="$(cd "$wt" && "$TKT" copy-back 2>&1)" || rc=$?; [[ $rc -ne 0 && "$out" == *"Usage: tkt copy-back <id>"* ]] || fail "copy-back with no id: rc=$rc $out"
  assert_contains "$("$TKT" help)" "  copy-back <id>            Copy a worktree's own ticket folder back to main"   # t-ffa8: its own row, description at column 29
  # a ticket main has no folder for is not created there; an id that is not a plain ticket name is refused by the helper itself
  zid="t-zzz1"; mkdir -p "$wt/.tickets/$zid"; printf -- '---\nid: %s\nstatus: open\n---\n# only here\n' "$zid" > "$wt/.tickets/$zid/ticket.md"
  (cd "$wt" && "$TKT" close "$zid" --no-sprint >/dev/null 2>&1)
  [[ ! -e ".tickets/$zid" ]] || fail "copy-back created a folder in main for a ticket main never had"
  # ".." names a folder that exists under main's .tickets, so only the id check stops it copying a whole worktree root over main's
  out="$(source "$ROOT/tools/ticket-root.sh"; copy_ticket_back ".." "$wt/.tickets/$cid/ticket.md" 2>&1)"
  assert_eq "" "$out"
  # a project that is not a git repository: the close just closes
  np="$(mktemp -d)"; ( cd "$np"; nid="$("$TKT" create "no git" -t task)"; out="$("$TKT" close "$nid" --no-sprint 2>&1)"; assert_contains "$out" "$nid: closed"; [[ "$out" != *copied* ]] ); rm -rf "$np"
  # .tickets/ tracked in git: the merge carries the ticket, so nothing is copied back and main's copy is left as it is
  tm="$cb/tracked"; mkdir -p "$tm"; git -C "$tm" init -q; ( cd "$tm"; git config user.name t; git config user.email t@e
    tid="$("$TKT" create "tracked" -t task)"; git add -A; git commit -qm base; git worktree add -q "$cb/twt" -b feat/tr
    out="$(cd "$cb/twt" && "$TKT" close "$tid" --no-sprint 2>&1)"
    [[ "$out" != *"copied"* ]] || fail "a tracked .tickets/ printed a copy-back line: $out"
    assert_grep "^status: open$" ".tickets/$tid/ticket.md" )
  # a copy that cannot be made: a warning, and the close still succeeds
  uid="$("$TKT" create "unwritable" -t task)"; wt3="$cb/wt3"; git worktree add -q "$wt3" -b feat/cb3
  mkdir -p "$wt3/.tickets"; cp -R ".tickets/$uid" "$wt3/.tickets/$uid"; mkdir "$wt3/.tickets/$uid/sub"; echo x > "$wt3/.tickets/$uid/sub/eval-report.md"
  echo "a file where the copy needs a folder" > ".tickets/$uid/sub"   # the copy cannot be made, as root or not
  rc=0; out="$(cd "$wt3" && "$TKT" close "$uid" --no-sprint 2>&1)" || rc=$?
  assert_eq 0 "$rc"; assert_contains "$out" "warning: could not copy $uid back to"; assert_contains "$out" "(is the folder writable?)"
)
echo "tkt: close copies a worktree's own ticket copy back to main (t-3abc)"
