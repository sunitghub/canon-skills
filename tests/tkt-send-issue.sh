#!/usr/bin/env bash
# tkt send-issue (t-a059): what it sends to GitHub, and every case it must refuse without touching ticket.md.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

project="$(make_project)"
stub="$(mktemp -d "${TMPDIR:-/tmp}/tkt-send-issue.XXXXXX")"
use_fresh_board "$stub/bin"   # t-4c09: the audit event goes through the board binary
trap 'rm -rf "$project" "$stub"' EXIT
cd "$project"
# t-43a7: this project ignores .tickets/ (the canon-results layout), so step 6 below is the ignored text; a tracked project is further down.
printf '.tickets/\n' >> .git/info/exclude   # not a .gitignore: an untracked file would count as a changed one below

# A stub gh that logs every call and plays a repo: STUB_VIS (PRIVATE or PUBLIC), STUB_FAIL=create fails issue create,
# STUB_FAIL=view fails repo view (signed out), STUB_FAIL=label fails label create, STUB_LABEL=empty lists no label
# (GitHub's label search lags a label created a second earlier). It saves the body it was given.
cat > "$stub/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
case "$1 $2" in
  "repo view")    [[ "${STUB_FAIL:-}" == view ]] && { echo "To get started with GitHub CLI, please run: gh auth login" >&2; exit 4; }; echo "${STUB_VIS:-PRIVATE}" ;;
  "label create") [[ "${STUB_FAIL:-}" == label ]] && { echo "HTTP 403" >&2; exit 1; }; exit 0 ;;
  "label list")   [[ "${STUB_LABEL:-}" == empty ]] || echo canon ;;
  "issue create") [[ "${STUB_FAIL:-}" == create ]] && { echo "HTTP 502: server error" >&2; exit 1; }
                  while [[ $# -gt 0 ]]; do [[ "$1" == --body-file ]] && cp "$2" "$STUB_BODY"; shift; done
                  echo "https://github.com/acme/app/issues/57" ;;
  *) echo "unexpected gh call: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$stub/gh"
export PATH="$stub:$PATH" STUB_LOG="$stub/log" STUB_BODY="$stub/body"
writes() { grep -cE '^(issue create|label create)' "$STUB_LOG" || true; }

git remote add origin https://github.com/acme/app.git
id="$("$TKT" create "Board burns a CPU core" -t task -p 1 -d "## Problem
The board uses a core while idle.

## Outcome
<!-- What is true when this is done? -->")"
d=".tickets/$id"
printf '# Acceptance\n\n## Criteria\nThe checklist of behavior that must be true before the sprint can close.\n<!-- Add items -->\n\n- [ ] Idle CPU under 5%%\n  over 60 s\n\n## Test Plan\n- [ ] Measure before and after\n\n## QA\nEdge cases and sign-off.\n- [ ] Tested locally\n\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n\n## Results\nAll criteria met on the first run.\n' > "$d/acceptance.md"
printf '# Plan\n\n## Sign-off\n- [x] Plan approved\nApproved: sha256:43d7c9469079310e0bfe31799a0170730f74a7137ad6882ac29f3d4849b2148e 2026-11-25T10:00:00Z\n\n## Approach\n1. Profile the idle board.\n2. Fix the hot loop.\n```\n<!-- kept: inside a fence -->\n## Files\n```\n<!-- dropped: outside a fence -->\n3. Measure again.\n\n## Files\n`server.py`\n\n## Decisions\n- none\n' > "$d/plan.md"
printf '# Research: x\n\n- The board polls every 8 s.\n' > "$d/research.md"
sig() { cksum < "$d/ticket.md"; }

# --dry-run: repo, visibility, title and body; no writing call.
: > "$STUB_LOG"
dry="$("$TKT" send-issue "$id" --dry-run 2>"$stub/dry.err")"
assert_contains "$dry" "repo: acme/app (PRIVATE)"
[[ ! -s "$stub/dry.err" ]] || fail "a ticket with criteria and an approach warned: $(cat "$stub/dry.err")"
assert_contains "$dry" "title: $id: Board burns a CPU core"
assert_contains "$dry" "dry run: nothing was created"
[[ "$(writes)" == 0 ]] || fail "--dry-run made a writing gh call: $(cat "$STUB_LOG")"
[[ ! -e ".tickets/$id/github.md" ]] || fail "--dry-run wrote the GitHub trail (t-1dec)"

# t-74e5. Protects the Send panel's first paint (GET .../github/send-body runs this): --body-only makes no gh call and no fetch, its body is
# the full dry run's body byte for byte, and the visibility is only ever taken from a hint on a dry run, never on a real send.
body_of() { sed -n '/^--- body ---$/,/^--- dry run: nothing was created ---$/p'; }
: > "$STUB_LOG"
bo="$("$TKT" send-issue "$id" --dry-run --body-only 2>"$stub/bo.err")"
[[ ! -s "$STUB_LOG" ]] || fail "--body-only made a gh call: $(cat "$STUB_LOG")"
assert_contains "$bo" "repo: acme/app (NOT CHECKED)"
[[ "$(printf '%s\n' "$bo" | body_of)" == "$(printf '%s\n' "$dry" | body_of)" ]] || fail "--body-only's body differs from --dry-run's"
: > "$STUB_LOG"
hd="$("$TKT" send-issue "$id" --dry-run --visibility-hint acme/app=PUBLIC 2>/dev/null)"
assert_contains "$hd" "repo: acme/app (PUBLIC)"
[[ ! -s "$STUB_LOG" ]] || fail "a matching --visibility-hint still called gh: $(cat "$STUB_LOG")"
hb="$("$TKT" send-issue "$id" --dry-run --body-only --visibility-hint acme/app=PRIVATE 2>/dev/null)"
assert_contains "$hb" "repo: acme/app (PRIVATE)"
: > "$STUB_LOG"
hm="$("$TKT" send-issue "$id" --dry-run --visibility-hint other/repo=PUBLIC 2>/dev/null)"   # another repo's hint is not believed
assert_contains "$hm" "repo: acme/app (PRIVATE)"
grep -q '^repo view' "$STUB_LOG" || fail "a hint for another repo skipped gh repo view"
for bad in "--body-only" "--visibility-hint acme/app=PUBLIC" "--dry-run --visibility-hint acme/app=SECRET" "--dry-run --visibility-hint acme/app" "--dry-run --visibility-hint"; do
  : > "$STUB_LOG"
  # shellcheck disable=SC2086
  if "$TKT" send-issue "$id" $bad >/dev/null 2>"$stub/bad.err"; then fail "send-issue $bad was accepted"; fi
  [[ "$(writes)" == 0 ]] || fail "send-issue $bad created something"
  assert_contains "$(cat "$stub/bad.err")" "send-issue: --"
done
[[ ! -e ".tickets/$id/github.md" ]] || fail "a refused flag wrote the GitHub trail"

# t-f1fc. Protects the Send panel's first paint on Windows (GET .../github/send-body runs this dry run, and a program start costs ~0.08 s
# there): the programs --body-only starts must not grow with the number of "## " sections of acceptance.md and plan.md (it was 2+ awk per
# section, 82 starts on a real ticket). PATH shims log each program's name, then run the real one.
spawn_count() {   # spawn_count <id>
  local c r; rm -rf "$stub/shim"; mkdir -p "$stub/shim"; : > "$stub/spawn.log"
  for c in awk sed grep tr dirname basename git head tail cat mktemp find sort uniq wc cut date rm cp mv stat uname readlink jq; do
    r="$(type -P "$c")" || continue
    printf '#!/bin/sh\necho %s >> "%s/spawn.log"\nexec %s "$@"\n' "$c" "$stub" "$r" > "$stub/shim/$c"; chmod +x "$stub/shim/$c"
  done
  PATH="$stub/shim:$PATH" "$TKT" send-issue "$1" --dry-run --body-only >/dev/null 2>&1
  wc -l < "$stub/spawn.log" | tr -d ' '
}
big="$("$TKT" create "Many sections" -t task -p 1 -d "## Problem
text")"
{ printf '# Acceptance\n\n## Criteria\n- [ ] c\n\n'; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf '## Section %s\nbody %s\n\n' "$i" "$i"; done; } > ".tickets/$big/acceptance.md"
{ printf '# Plan\n\n## Approach\nx\n\n'; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf '## Part %s\nbody %s\n\n' "$i" "$i"; done; } > ".tickets/$big/plan.md"
n_small="$(spawn_count "$id")"; n_big="$(spawn_count "$big")"
[[ "$n_small" == "$n_big" ]] || fail "--body-only starts $n_small programs for 4+4 sections and $n_big for 13+13: the count follows the sections again"
# t-54c9: 27 -> 18 (exact-id find_ticket, the folder guard's .git return, @title in get_fields, no cap probe for a plan naming no capped file)
(( n_small <= 18 )) || fail "--body-only starts $n_small programs (ceiling 18; was 27 before t-54c9, 82 on a real ticket before t-f1fc)"
grep -qxE 'find|sort|tr' "$stub/spawn.log" && fail "--body-only on an exact id still ran find/sort/tr: $(sort "$stub/spawn.log" | uniq -c | tr '\n' ' ')"

assert_contains "$("$TKT" send-issue "$big" --dry-run --body-only 2>/dev/null)" "## Part 12"

# t-54c9. Protects the plan's capped-file lines (sprint start, the send body): canon-go runs only for a token that can match a caps.tsv row.
# A stub board logs its argv, then runs the real one. server.py (present, no row) -> no call; HANDOFF.md (a row) -> a caps call; a link under
# another name, and the target of a linked row path, go to canon-go too (findCapRow owns whether a link matches: t-4faa).
real_board="$SPRINT_CHECK_BIN"
printf '#!/bin/sh\necho "$*" >> "%s/board.log"\nexec "%s" "$@"\n' "$stub" "$real_board" > "$stub/board-stub"; chmod +x "$stub/board-stub"
caps_calls() {   # caps_calls <plan Files line>: the caps calls send-issue makes for a plan naming it
  printf '# Plan\n\n## Approach\nx\n\n## Files\n%s\n' "$1" > ".tickets/$big/plan.md"; : > "$stub/board.log"
  SPRINT_CHECK_BIN="$stub/board-stub" "$TKT" send-issue "$big" --dry-run --body-only >/dev/null 2>&1
  grep -c '^caps --json' "$stub/board.log" || true
}
printf 'x\n' > server.py
: > "$stub/board.log"
SPRINT_CHECK_BIN="$stub/board-stub" "$TKT" send-issue "$id" --dry-run --body-only >/dev/null 2>&1
[[ ! -s "$stub/board.log" ]] || fail "a plan naming only server.py (present, no caps row) still called canon-go: $(cat "$stub/board.log")"
printf 'x\n' > HANDOFF.md
[[ "$(caps_calls '`HANDOFF.md`')" == 1 ]] || fail "a plan naming HANDOFF.md (a caps.tsv row) made no caps call: $(cat "$stub/board.log")"
ln -s server.py notes-link.md
[[ "$(caps_calls '`notes-link.md`')" == 1 ]] || fail "a plan naming a link under another name made no caps call: $(cat "$stub/board.log")"
rm HANDOFF.md; mkdir -p notes; printf 'x\n' > notes/real.md; ln -s notes/real.md HANDOFF.md
[[ "$(caps_calls '`notes/real.md`')" == 1 ]] || fail "a plan naming the target of a linked row path made no caps call: $(cat "$stub/board.log")"
rm -rf HANDOFF.md server.py notes-link.md notes

# Send: exact calls, body in the ticket's sections and order, github: recorded only after success.
: > "$STUB_LOG"
out="$("$TKT" send-issue "$id")"
assert_contains "$out" "Sent $id as https://github.com/acme/app/issues/57"
# t-093a: the printed start line names the issue and the ticket, points at "Working on this" and keeps the branch rule; the
# board copies this line, so it is the prompt's one owner.
printed="Work on Issue#57 for ticket $id. Read its section \"Working on this\" thoroughly before starting and follow it step by step. Work on a new branch, never main."
printf '%s\n' "$out" | grep -xF "$printed" >/dev/null || fail "send-issue did not print the start line: $out"
grep -qx "label create canon --repo acme/app --color 6C5CF7 --description A canon ticket --force" "$STUB_LOG" || fail "label not created: $(cat "$STUB_LOG")"
grep -qx "issue create --repo acme/app --title $id: Board burns a CPU core --label canon --body-file .*" "$STUB_LOG" || fail "wrong issue create call: $(cat "$STUB_LOG")"
assert_grep "^github: acme/app#57$" "$d/ticket.md"
assert_grep "^runs: github$" "$d/ticket.md"                          # t-718b: out on GitHub, not just linked
# The issue has the ticket's tree as the board lists it: every section of ticket.md, acceptance.md and plan.md, then Research.
order="$(awk '/^```/ { fence = !fence; next } !fence && /^#{1,2} /' "$STUB_BODY" | tr '\n' '|')"
assert_eq "# Description|## Problem|# Acceptance|## Criteria|## Test Plan|## QA|## Wrapup Gates|## Results|# Plan|## Sign-off|## Approach|## Files|## Decisions|# Research|# Working on this|" "$order"
assert_grep '^| eval | ran | pass |$' "$STUB_BODY"                     # a table section keeps its rows
assert_grep '^All criteria met on the first run.$' "$STUB_BODY"     # and a prose section its text
assert_grep '^- \[ \] Tested locally$' "$STUB_BODY"
assert_grep '^- \[x\] Plan approved$' "$STUB_BODY"
assert_grep '^- \[ \] Idle CPU under 5%$' "$STUB_BODY"
assert_grep '^  over 60 s$' "$STUB_BODY"
assert_grep '^1. Profile the idle board.$' "$STUB_BODY"
# t-8543: a fenced block is kept as written: its comment and its "## " line stay, inside Approach, not a section of their own.
approach="$(awk '/^```/ { fence = !fence } !fence && /^## Approach$/ { f = 1; next } !fence && /^## Files$/ { f = 0 } f' "$STUB_BODY")"
# t-6555: the plan goes verbatim, <!-- lines too, so its ## Approach digest pin still matches once import-issue rebuilds plan.md in the cloud
assert_eq $'1. Profile the idle board.\n2. Fix the hot loop.\n```\n<!-- kept: inside a fence -->\n## Files\n```\n<!-- dropped: outside a fence -->\n3. Measure again.' "$(printf '%s' "$approach" | awk 'NF { s = 1 } s' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"
assert_grep '^- The board polls every 8 s.$' "$STUB_BODY"
assert_grep "^<!-- canon:ticket $id -->\$" "$STUB_BODY"
# t-67c5: "Working on this" is a numbered list in work order; each line is asserted whole (t-b2e5 plan mode, t-1cf4 approval and branch).
grep -qxF "1. Run \`sprint import-issue <this issue number>\` first: it rebuilds .tickets/$id/ from the sections above and starts the" "$STUB_BODY" \
  || fail "the issue lacks the import first line (t-67c5)"
grep -qxF "   sprint. Edit no file before it has run. If gh cannot read this issue, save its text to a file and add \`--body-file <file>\`." "$STUB_BODY" \
  || fail "the issue lacks the import: edit nothing before it line (t-67c5)"
# t-6555: this plan is approved (Sign-off ticked), so the session builds it without waiting; the draft-and-wait text is for a missing plan
grep -qxF "2. The plan above is approved (its Sign-off is ticked): build it without waiting for another approval. Use canon's plan," "$STUB_BODY" \
  || fail "t-6555: an approved plan's issue lacks the build-without-waiting line"
grep -qxF "   not plan mode: plan mode has been observed to reach the close gates and stop them." "$STUB_BODY" \
  || fail "the issue lacks the plan mode warning line (t-67c5)"
! grep -qF "Then stop and wait for the user's approval" "$STUB_BODY" || fail "t-6555: an approved plan's issue still says to wait for approval"
# t-6555: run to the end without asking; a message mid-run interrupts the session
grep -qxF "This repository uses canon. Work in this order, every step to the end, without asking whether to continue: stop only when a" "$STUB_BODY" \
  || fail "t-6555: the issue lacks the run-to-the-end line"
grep -qxF "interrupts it, so do not wait for one." "$STUB_BODY" || fail "t-6555: the issue lacks the mid-run interrupt line"
grep -qxF "3. Work on a new branch, never main: push that branch and open a PR with \`Fixes #<this issue number>\`. Do not push to main or force-push anything." "$STUB_BODY" \
  || fail "the issue lacks the branch, never main line (t-67c5)"
grep -qxF "4. Build it and run the tests; tick each acceptance item only when it is true." "$STUB_BODY" \
  || fail "the issue lacks the build and test line (t-67c5)"
grep -qxF "5. Run \`sprint confirm-close $id\` (this issue is the person's yes to close), then \`sprint complete\`: a fresh reviewer and a fresh evaluator are dispatched, and neither is skipped or written by hand." "$STUB_BODY" \
  || fail "the issue lacks the confirm-close + gates line (t-67c5, t-c9fb)"
# t-b775 (a cloud run that ran sprint complete before summary.md, committed mid-gate and added HANDOFF.md): the three close rules
# t-b277: the never-offer line and the evaluator-fail retry line, in every brief
b277_lines() {
  grep -qxF "   Never add, commit or offer to commit HANDOFF.md or .tickets/.gitignore: canon edits them itself and keeps them out of the PR." "$1" || fail "$2: the issue lacks the never-offer line (t-b277)"
  grep -qxF "   If the evaluator fails: fix what it names, re-stamp the evidence and dispatch a fresh evaluator (at most 3 runs in all); stop and report only if it still fails." "$1" || fail "$2: the issue lacks the evaluator-fail retry line (t-b277)"
}
b775_lines() {
  grep -qxF "   Follow .claude/skills/sprint/reference/complete-checklist.md (Codex/Pi: .agents/skills/…); write .tickets/$id/summary.md before \`sprint complete\`." "$1" || fail "$2: the issue lacks the checklist/summary-first line (t-b775, path t-2f07)"
  # t-2f07 (t-giic: claude.ai would not push the reports' model identifier; the session committed canon's .tickets/.gitignore after grading)
  grep -qxF "   When you dispatch the reviewer or the evaluator, give it the model family only (Haiku, Sonnet or Opus) as its Model designation, never a model identifier, and use the family wherever you name a model in a close file you commit (the Wrapup Gates rows, summary.md, \`sprint subagent-log --model <family>\`)." "$1" || fail "$2: the issue lacks the model-family line (t-2f07)"
  # t-b277: this project ignores .tickets/, so the two "commit .tickets/<id>/" lines are not printed (step 6's export carries the folder)
  ! grep -qF "   Commit .tickets/$id/review-notes.md" "$1" || fail "$2: an ignored-.tickets issue still tells the session to commit the reports (t-b277)"
  ! grep -qF "commit nothing outside .tickets/$id/" "$1" || fail "$2: an ignored-.tickets issue still carries the tracked commit-scope line (t-b277)"
  grep -qxF "   This repository does not track .tickets/: commit nothing under .tickets/ (step 6's tkt export carries the folder), and after the evaluator commit only your DECISIONS.md row besides the code." "$1" || fail "$2: an ignored-.tickets issue lacks its commit line (t-b277)"
  b277_lines "$1" "$2"
  grep -qxF "   Commit nothing while a gate (reviewer or evaluator) runs, even if asked to: commit after its report is back and \`sprint gate-snapshot post\` has run." "$1" || fail "$2: the issue lacks the no-commit-mid-gate line (t-b775)"
  grep -qxF "   Never add or edit HANDOFF.md, LEARNINGS.md, PROMOTED.md, AGENTS.md or CLAUDE.md in this repository." "$1" || fail "$2: the issue lacks the never-add line (t-b775)"
}
b775_lines "$STUB_BODY" "normal ticket"
grep -qxF "6. Run \`tkt export $id\` and push nothing else for it: export prints where the ticket went." "$STUB_BODY" \
  || fail "the issue lacks the export line (t-67c5)"
grep -qxF "   If \`sprint complete\` could not pass, still run \`tkt export $id\`, and say in the PR which step failed and why." "$STUB_BODY" \
  || fail "the issue lacks the export-anyway line (t-d0a5)"
# t-093a: the list ends by telling the session to stop, so it does not offer to watch the PR.
grep -qxF "7. Then stop. Do not merge the PR, watch it, or act on CI results or review comments: the merge happens on the user's machine" "$STUB_BODY" \
  || fail "the issue lacks the stop step (t-093a)"
# t-41ff: the commands run as written: the real id, and --pr with the N the session is told to fill in.
grep -qxF "   (\`tkt import-results $id --pr <N>\`, then \`tkt merge-pr $id\`, N being the PR number). Reply with both commands, N filled in," "$STUB_BODY" \
  || fail "the issue lacks the stop step's second line with runnable commands (t-093a, t-41ff)"
grep -qxF "   say that if import-results names a re-grade, they close it there with Continue here on the card (\`tkt land $id\`), and say you are done." "$STUB_BODY" \
  || fail "the issue lacks the stop step's last line with the re-grade route (t-41ff, t-7d84)"
# t-7d84: protects the cloud close's DECISIONS.md row: it only appends (a prune or an edit would be refused at the merge)
grep -qxF "   Close step 6: only ADD your DECISIONS.md row (it must name $id); do not run \`sprint decisions archive\` or \`mark\` here." "$STUB_BODY" \
  || fail "t-7d84: the issue lacks the append-only DECISIONS step"
grep -qxF "If a step cannot be done, say so in the PR description; do not skip it silently." "$STUB_BODY" \
  || fail "the issue lacks the closing line line (t-67c5)"
# t-1465: GitHub hides a bare <placeholder> as an HTML tag, so in "Working on this" each sits inside a code span.
work="$(awk '/^# Working on this$/ { f = 1; next } /^<!-- canon:ticket / { f = 0 } f' "$STUB_BODY")"
assert_contains "$work" '`Fixes #<this issue number>`'
bare="$(printf '%s\n' "$work" | sed 's/`[^`]*`//g' | grep -o '<[a-z][^>]*>' || true)"
[[ -z "$bare" ]] || fail "placeholders outside a code span in Working on this: $bare"
grep -q 'The checklist of behavior\|Edge cases and sign-off\|Add items' "$STUB_BODY" && fail "template prompts or comments leaked into the issue"
[[ "$(grep -c '^## Problem$' "$STUB_BODY")" == 1 ]] || fail "the ticket's own Problem heading was doubled"
grep -q '^## Outcome$' "$STUB_BODY" && fail "a Description section holding only a comment reached the issue (t-093a)"

# Already sent: refused, ticket unchanged, no gh call.
: > "$STUB_LOG"; before="$(sig)"
rc=0; again="$("$TKT" send-issue "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a second send should exit 1, got $rc"
assert_contains "$again" "already sent: acme/app#57"
[[ "$(writes)" == 0 && "$(sig)" == "$before" ]] || fail "a second send called gh or changed the ticket"

# t-718b: linked only (sync-issues, import-issue, or a take-back that left the issue open): no second issue for it.
awk '!/^runs: /' "$d/ticket.md" > "$d/t" && mv "$d/t" "$d/ticket.md"
: > "$STUB_LOG"; before="$(sig)"
rc=0; again="$("$TKT" send-issue "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "sending a linked ticket should exit 1, got $rc"
assert_contains "$again" "already linked to acme/app#57"
[[ "$(writes)" == 0 && "$(sig)" == "$before" ]] || fail "sending a linked ticket called gh or changed it"

# t-c131: a heading with text after its name is its own section, listed once under its full heading with its lines.
id4="$("$TKT" create "Suffixed heading" -t task -p 3)"
printf '# Plan\n\n## Approach (draft)\n1. Sketch it.\n2. Refine it.\n\n## Files\n`a.sh`\n' > ".tickets/$id4/plan.md"
printf '# Acceptance\n\n## Criteria (draft)\n- [ ] Still counts as criteria\n' > ".tickets/$id4/acceptance.md"
"$TKT" send-issue "$id4" >/dev/null 2> "$stub/suffixed.err"
grep -q 'no acceptance criteria' "$stub/suffixed.err" && fail "a '## Criteria (draft)' section was not read as the Criteria section"
assert_eq "## Approach (draft)|## Files|" "$(awk '/^# Plan$/ { f = 1; next } /^# / { f = 0 } f && /^## /' "$STUB_BODY" | tr '\n' '|')"
assert_eq $'1. Sketch it.\n2. Refine it.' "$(awk '/^## Approach \(draft\)$/ { f = 1; next } /^## / { f = 0 } f && NF' "$STUB_BODY")"

# t-c131: ticket files with CRLF line endings list each section once, under its name with no CR, with its lines.
id5="$("$TKT" create "Crlf ticket" -t task -p 3)"
printf '# Acceptance\n\n## Criteria\n- [ ] Works on Windows\n\n## QA\n- [ ] Tested locally\n' | sed 's/$/\r/' > ".tickets/$id5/acceptance.md"
printf '# Plan\n\n## Approach\n1. Handle CRLF.\n\n## Files\n`b.sh`\n' | sed 's/$/\r/' > ".tickets/$id5/plan.md"
"$TKT" send-issue "$id5" >/dev/null
assert_eq "## Criteria|## QA|" "$(awk '/^# Acceptance$/ { f = 1; next } /^# / { f = 0 } f && /^## /' "$STUB_BODY" | tr '\n' '|')"
assert_eq "## Approach|## Files|" "$(awk '/^# Plan$/ { f = 1; next } /^# / { f = 0 } f && /^## /' "$STUB_BODY" | tr '\n' '|')"
assert_grep '^- \[ \] Works on Windows$' "$STUB_BODY"
assert_grep '^1. Handle CRLF.$' "$STUB_BODY"
[[ "$(grep -c $'\r' "$STUB_BODY" || true)" == 0 ]] || fail "a CR reached the issue body"

# t-093a: the Description keeps text before the first heading, a filled section's lines in order, and a section whose
# only text is a fenced block (a "## " line and a comment inside a fence are content); a comment-only section goes.
id6="$("$TKT" create "Fenced description" -t task -p 3 -d "Seen on the Mac.

## Problem
Line one.
Line two.

## Repro
\`\`\`
## not a heading
<!-- a comment in the log -->
\`\`\`

## Constraints
<!-- Limits the solution must respect. -->")"
desc="$("$TKT" send-issue "$id6" --dry-run 2>/dev/null | awk '/^# Description$/ { f = 1; next } /^# Acceptance$/ { f = 0 } f')"
assert_eq $'Seen on the Mac.\n\n## Problem\nLine one.\nLine two.\n\n## Repro\n```\n## not a heading\n<!-- a comment in the log -->\n```' "$(printf '%s' "$desc" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

# Public repo: refused without --public (ticket unchanged), sent with it.
id2="$("$TKT" create "Public one" -t bug -p 2)"
export STUB_VIS=PUBLIC; : > "$STUB_LOG"; before="$(cksum < ".tickets/$id2/ticket.md")"
rc=0; pub="$("$TKT" send-issue "$id2" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a public repo should be refused, got $rc"
assert_contains "$pub" "acme/app is PUBLIC"
[[ "$(writes)" == 0 && "$(cksum < ".tickets/$id2/ticket.md")" == "$before" ]] || fail "a refused public send called gh or changed the ticket"
[[ ! -e ".tickets/$id2/github.md" ]] || fail "a refused send wrote the GitHub trail (t-1dec)"
# A dry run previews it without --public (nothing is created; the board asks from the PUBLIC in its repo: line).
dry="$("$TKT" send-issue "$id2" --dry-run)"; assert_contains "$dry" "repo: acme/app (PUBLIC)"
[[ "$(writes)" == 0 && "$(cksum < ".tickets/$id2/ticket.md")" == "$before" ]] || fail "a public dry run called gh or changed the ticket"
"$TKT" send-issue "$id2" --public >/dev/null
! grep -q 'canon:manual-after-merge' "$STUB_BODY" || fail "a non-Manual send carries the Manual marker"
assert_grep '^## .* — sent$' ".tickets/$id2/github.md"   # t-1dec: only a real send starts the trail
assert_grep "^github: acme/app#57$" ".tickets/$id2/ticket.md"
unset STUB_VIS

# t-51c6: a Manual ticket is refused: a person cannot test in the cloud (nothing is sent, nothing written). t-e790: the refusal names
# --manual-after-merge, which sends it on purpose: the cloud copy's acceptance has no [manual] criterion (they go to a section the agent
# must not attempt), the body carries the marker, and the local ticket stays as it was.
idm="$("$TKT" create "Manual one" -t task -p 3)"; "$TKT" manual "$idm" on >/dev/null
printf '# Acceptance\n\nTicket: `%s`\n\n## Criteria\n- [ ] The list shows the time\n- [ ] [manual] Looks right on a phone\n* [ ]  [Manual] Works offline\n```\n- [ ] [manual] shown in a fence\n```\n\n## Test Plan\n- [ ] tests/x.sh\n' "$idm" > ".tickets/$idm/acceptance.md"   # sprint's forms: * bullet, two spaces, any case
out="$(run_fail "$TKT" send-issue "$idm" --dry-run 2>&1)"
assert_contains "$out" "is a Manual ticket (manual: true): a person cannot test in the cloud"; assert_contains "$out" "tkt send-issue $idm --manual-after-merge"
idn="$("$TKT" create "Not manual" -t task -p 3)"
assert_contains "$(run_fail "$TKT" send-issue "$idn" --dry-run --manual-after-merge 2>&1)" "--manual-after-merge is for a Manual ticket; $idn is not one"
ma="$(cksum < ".tickets/$idm/acceptance.md")"   # ticket.md changes on a real send (github:, runs:); acceptance.md must not
"$TKT" send-issue "$idm" --manual-after-merge > /dev/null 2>&1 || fail "send-issue --manual-after-merge failed"
acc_part="$(awk '/^# Acceptance$/ { f = 1; next } /^# Plan$/ { f = 0 } f' "$STUB_BODY")"
assert_contains "$acc_part" "The list shows the time"; [[ "$(grep -ci '\[manual\]' <<<"$acc_part")" == 1 ]] || fail "a [manual] criterion went into the cloud copy's acceptance"   # only the fenced example
assert_grep '^- \[Manual\] Works offline$' "$STUB_BODY"
assert_grep '^## Tested by the person after the merge$' "$STUB_BODY"; assert_grep '^- \[manual\] Looks right on a phone$' "$STUB_BODY"
assert_grep 'do not run `sprint manual-qa`' "$STUB_BODY"; assert_grep "^Tick acceptance.md's QA \"Tested locally\" with your own test run as its evidence" "$STUB_BODY"; assert_grep '^the cloud; the person tests by hand after the merge\), so `sprint complete` can pass here.$' "$STUB_BODY"   # t-6555
assert_grep 'by hand on their machine after the merge. Do not attempt$' "$STUB_BODY"
assert_contains "$acc_part" '- [ ] [manual] shown in a fence'   # a fenced example is text, not a criterion: it stays where it was
[[ "$(grep -c 'shown in a fence' "$STUB_BODY")" == 1 ]] || fail "a fenced [manual] example was listed as a criterion"
[[ "$(tail -2 "$STUB_BODY" | sed -n 1p)" == "<!-- canon:manual-after-merge -->" ]] || fail "the marker is not right above the ticket marker"
[[ "$(cksum < ".tickets/$idm/acceptance.md")" == "$ma" ]] || fail "the local acceptance.md changed"
assert_grep '^manual: true$' ".tickets/$idm/ticket.md"; assert_grep '^manual after merge: ' ".tickets/$idm/github.md"
cp "$STUB_BODY" "$stub/mam-body"
# already sent (with the flag): sending again is "already sent", never the Manual refusal (To Claude Cloud's --launch only starts its session)
out="$(run_fail "$TKT" send-issue "$idm" 2>&1)"; assert_contains "$out" "$idm was already sent"; [[ "$out" != *"is a Manual ticket"* ]] || fail "an already-sent Manual ticket hit the Manual refusal"
# The cloud's import-issue: a tracked ticket.md that says manual: true (it rode along in the clone) ends without it; a body
# without the marker leaves it alone.
awk -v m="<!-- canon:manual-after-merge -->" '{ print } $0 == m { print "<!-- canon:lite -->" }' "$stub/mam-body" > "$stub/mam-lite-body"   # an issue sent by an older canon: Lite + Manual, the marker sits above lite (t-f38f: read through, sets nothing)
for withmark in yes no lite; do
  imp="$(make_project)"; mkdir -p "$imp/.tickets/$idm"; cp ".tickets/$idm/ticket.md" "$imp/.tickets/$idm/ticket.md"
  case "$withmark" in yes) cp "$stub/mam-body" "$stub/imp-body" ;; lite) cp "$stub/mam-lite-body" "$stub/imp-body" ;; *) grep -vx '<!-- canon:manual-after-merge -->' "$stub/mam-body" > "$stub/imp-body" ;; esac
  (cd "$imp" && "$TKT" import-issue 57 --body-file "$stub/imp-body" >/dev/null 2>&1) || fail "import-issue of the Manual body failed ($withmark)"
  if [[ "$withmark" != no ]]; then ! grep -q '^manual:' "$imp/.tickets/$idm/ticket.md" || fail "the cloud copy kept manual: true ($withmark)"
    ! grep -q '^demo:' "$imp/.tickets/$idm/ticket.md" || fail "the cloud copy gained a demo line from an old canon:lite marker ($withmark)"   # t-f38f: Lite is gone
    [[ -z "$(bash -c 'source "$1/tools/ticket-root.sh"; manual_criteria "$2" lines' _ "$ROOT" "$imp/.tickets/$idm/acceptance.md")" ]] || fail "the cloud copy's acceptance.md has a [manual] criterion"
  else assert_grep '^manual: true$' "$imp/.tickets/$idm/ticket.md"; fi
  rm -rf "$imp"
done
# manual_criteria reads no symlink (an imported folder could point it anywhere) and treats a missing file as no criteria
ln -s "$PWD/.tickets/$idm/acceptance.md" "$stub/acc-link"
assert_eq "" "$(bash -c 'source "$1/tools/ticket-root.sh"; manual_criteria "$2" lines' _ "$ROOT" "$stub/acc-link")"
bash -c 'source "$1/tools/ticket-root.sh"; manual_criteria "$2/none.md" lines' _ "$ROOT" "$stub" || fail "manual_criteria failed on a missing file"
echo "send-issue --manual-after-merge: the cloud copy has no [manual] criteria and Manual off; the local ticket is unchanged"

# Missing acceptance, plan and research: "(none yet)", and a warning.
id3="$("$TKT" create "Bare" -t task -p 3)"
"$TKT" send-issue "$id3" --dry-run > "$stub/bare" 2> "$stub/bare.err"
# t-093a: the template body is all comment-only sections, so the Description reads (none yet) too; both warnings say the
# session drafts and waits (the issue's step 2).
[[ "$(grep -c '^(none yet)$' "$stub/bare")" == 4 ]] || fail "expected Description, Acceptance, Plan and Research to read (none yet): $(cat "$stub/bare")"
assert_grep "has no acceptance criteria: the session will draft them and wait for your approval" "$stub/bare.err"
assert_grep "has no plan .plan.md ## Approach is empty.: the session will draft it and wait for your approval" "$stub/bare.err"
# t-4e09: a spec check travels only with an approved plan; an unapproved one is drafted again in the cloud, so its old verdict stays home
printf '# Spec check: %s\n\n## Verdict\nREADY — stale\n' "$id3" > ".tickets/$id3/spec-review.md"
"$TKT" send-issue "$id3" --dry-run > "$stub/bare-spec" 2>/dev/null
! grep -q '^# Spec check$' "$stub/bare-spec" || fail "t-4e09: an unapproved plan's spec check was sent: $(cat "$stub/bare-spec")"
rm -f ".tickets/$id3/spec-review.md"
# t-4e09 (evaluator): a written Approach with no pin and no "Plan approved" box is not approved: even a dry run (which treats "no pin yet"
# as "the send would pin it") sends no spec check for it
id6="$("$TKT" create "Unapproved with plan" -t task -p 3)"
printf '# Plan\n\n## Sign-off\nTier: normal\n\n## Approach\nProfile, then fix.\n' > ".tickets/$id6/plan.md"
spec_verdict ".tickets/$id6"
"$TKT" send-issue "$id6" --dry-run > "$stub/s6" 2>/dev/null
! grep -q '^# Spec check$' "$stub/s6" || fail "t-4e09: an unapproved plan with an Approach sent its spec check"
# t-4e09: approved, but the report has no verdict yet: no part; approved with a verdict, then the Approach edited: no part, and it says so
id5="$("$TKT" create "Spec carry" -t task -p 3)"
printf '# Plan\n\n## Sign-off\nTier: normal\n\n- [ ] Plan approved\n\n## Approach\nProfile, then fix.\n' > ".tickets/$id5/plan.md"; pin_plan ".tickets/$id5/plan.md"
printf '# Spec check: %s\n\nstill running\n' "$id5" > ".tickets/$id5/spec-review.md"
"$TKT" send-issue "$id5" --dry-run > "$stub/s5" 2>/dev/null
! grep -q '^# Spec check$' "$stub/s5" || fail "t-4e09: a spec-review.md with no verdict was sent"
spec_verdict ".tickets/$id5"
"$TKT" send-issue "$id5" --dry-run > "$stub/s5" 2>/dev/null
assert_grep '^# Spec check$' "$stub/s5"; assert_grep '^READY — fixture$' "$stub/s5"   # pinned, unchanged, with a verdict: it travels
printf 'Then measure again.\n' >> ".tickets/$id5/plan.md"
"$TKT" send-issue "$id5" --dry-run > "$stub/s5" 2> "$stub/s5.err"
! grep -q '^# Spec check$' "$stub/s5" || fail "t-4e09: a spec check was sent for a plan changed after its approval"
assert_grep "send-issue: $id5's plan changed after its approval: the cloud session runs the spec check again" "$stub/s5.err"
# Numbered criteria count; an Approach with text silences the plan warning.
printf '# Acceptance\n\n## Criteria\n1. The board idles under 5%%\n' > ".tickets/$id3/acceptance.md"
printf '# Plan\n\n## Approach\nProfile, then fix.\n' > ".tickets/$id3/plan.md"
"$TKT" send-issue "$id3" --dry-run >/dev/null 2> "$stub/num.err"
[[ ! -s "$stub/num.err" ]] || fail "numbered criteria or a written approach still warned: $(cat "$stub/num.err")"
rm ".tickets/$id3/acceptance.md" ".tickets/$id3/plan.md"

# t-cc88: a capped file the plan lists with under 10% left is named at the top of "Working on this" (HANDOFF.md: 80 block-lines,
# tools/caps.tsv), so the cloud plan sees it before editing; import-issue rebuilds the same ticket with or without it.
id7="$("$TKT" create "Capped" -t task -p 3)"
printf '# Acceptance\n\n## Criteria\n- [ ] Notes fit\n' > ".tickets/$id7/acceptance.md"
printf '# Plan\n\n## Approach\nAdd a note.\n\n## Files\n`HANDOFF.md`, `notes.md`\n' > ".tickets/$id7/plan.md"
issue_body() { "$TKT" send-issue "$id7" --dry-run 2>/dev/null | awk '/^--- body ---$/ { f = 1; next } /^--- dry run/ { f = 0 } f'; }
handoff() { { echo '<!-- canon:handoff:BEGIN -->'; for ((i = 0; i < $1; i++)); do echo "line $i"; done; echo '<!-- canon:handoff:END -->'; } > HANDOFF.md; }
handoff 75; issue_body > "$stub/capped"
work="$(awk '/^# Working on this$/ { f = 1; next } f && n++ < 4' "$stub/capped")"
assert_eq "Capped files this plan lists (make room before adding to them):
HANDOFF.md: 75 of 80 lines, 5 left: make room first

This repository uses canon. Work in this order, every step to the end, without asking whether to continue: stop only when a" "$work"
handoff 60; issue_body > "$stub/roomy"
assert_eq "This repository uses canon. Work in this order, every step to the end, without asking whether to continue: stop only when a" "$(awk '/^# Working on this$/ { getline; print; exit }' "$stub/roomy")"
# import-issue reads back the same plan.md and acceptance.md from either body
for b in capped roomy; do
  imp="$(make_project)"
  (cd "$imp" && "$TKT" import-issue 1 --body-file "$stub/$b" >/dev/null) || fail "import-issue of the $b body failed"
  cp "$imp/.tickets/$id7/plan.md" "$stub/$b.plan"; cp "$imp/.tickets/$id7/acceptance.md" "$stub/$b.acc"; rm -rf "$imp"
done
cmp -s "$stub/capped.plan" "$stub/roomy.plan" && cmp -s "$stub/capped.acc" "$stub/roomy.acc" || fail "the cap lines changed what import-issue rebuilds"
# t-c990: a dry run (the board's preview) writes no budget event; the real send writes budget.warned with stage send
assert_eq "" "$(event_line budget.warned "$id7")"
handoff 75; "$TKT" send-issue "$id7" >/dev/null 2>&1 || fail "send-issue of the capped ticket failed"
assert_contains "$(event_line budget.warned "$id7")" '"cap":"handoff","limit":"80","stage":"send","ticket":"'"$id7"'"'
rm -f HANDOFF.md

# gh fails on create, or is signed out: exit 1, the error shown, ticket byte-identical.
for mode in create view; do
  export STUB_FAIL=$mode; before="$(cksum < ".tickets/$id3/ticket.md")"
  rc=0; err="$("$TKT" send-issue "$id3" 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "gh failing on $mode should exit 1, got $rc"
  [[ "$mode" == create ]] && assert_contains "$err" "HTTP 502" || assert_contains "$err" "gh auth login"
  [[ "$(cksum < ".tickets/$id3/ticket.md")" == "$before" ]] || fail "ticket changed although gh failed on $mode"
done
unset STUB_FAIL

# t-1465: the label. A successful create is enough, though the search does not list the new label yet; a failed create
# with no label listed still sends the issue, without --label (an empty label list must not break bash 3.2's set -u).
id4="$("$TKT" create "Label lag" -t task -p 3)"
export STUB_LABEL=empty; : > "$STUB_LOG"
"$TKT" send-issue "$id4" >/dev/null 2>"$stub/lag.err" || fail "send with a lagging label search failed: $(cat "$stub/lag.err")"
grep -q "^issue create .* --label canon --body-file " "$STUB_LOG" || fail "a created label was not used: $(cat "$STUB_LOG")"
grep -q "could not create" "$stub/lag.err" && fail "warned although the label was created"
id5="$("$TKT" create "No label" -t task -p 3)"
export STUB_FAIL=label; : > "$STUB_LOG"
"$TKT" send-issue "$id5" >/dev/null 2>"$stub/nolabel.err" || fail "send without a label failed: $(cat "$stub/nolabel.err")"
grep -q "^issue create " "$STUB_LOG" || fail "no issue was created without the label: $(cat "$STUB_LOG")"
grep -q "^issue create .*--label" "$STUB_LOG" && fail "--label passed although the label could not be made: $(cat "$STUB_LOG")"
assert_grep "could not create the canon label; sending without it" "$stub/nolabel.err"
assert_grep "^github: acme/app#57$" ".tickets/$id5/ticket.md"
unset STUB_FAIL STUB_LABEL

# No gh on PATH: refused with the install hint, ticket byte-identical. The real gh is hidden by a PATH of links to
# everything else in the dirs that hold it.
path_nogh=":$PATH:"; path_nogh="${path_nogh//":$stub:"/:}"; path_nogh="${path_nogh#:}"   # without the stubs' own folder
path_nogh="$(path_without gh "$stub/nogh" "${path_nogh%:}")"
before="$(cksum < ".tickets/$id3/ticket.md")"
rc=0; ng="$(PATH="$path_nogh" "$TKT" send-issue "$id3" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "no gh should exit 1, got $rc: $ng"
assert_contains "$ng" "send-issue: needs the GitHub CLI"
[[ "$(cksum < ".tickets/$id3/ticket.md")" == "$before" ]] || fail "ticket changed although gh is missing"
PATH="$path_nogh" command -v gh >/dev/null && fail "the test PATH still finds gh"

# Origins: ssh forms parse; anything not on GitHub is refused before any gh call.
for u in git@github.com:acme/app.git ssh://git@github.com/acme/app; do
  git remote set-url origin "$u"
  assert_contains "$("$TKT" send-issue "$id3" --dry-run 2>/dev/null)" "repo: acme/app (PRIVATE)"
done
git remote set-url origin https://gitlab.com/acme/app.git; : > "$STUB_LOG"
rc=0; gl="$("$TKT" send-issue "$id3" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a GitLab origin should be refused, got $rc"
assert_contains "$gl" "origin is not a GitHub repo"
[[ ! -s "$STUB_LOG" ]] || fail "gh was called for a non-GitHub origin"

# t-0da2: --launch starts the cloud session. A stub claude logs its cwd and arguments, plays STUB_CLAUDE=ok|fail, and refuses
# without a terminal on stdin and stdout exactly as the real `claude --cloud` does (a piped run failed for a maintainer).
cat > "$stub/claude" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == --help ]]; then echo "Options:"; [[ -n "${STUB_NOCLOUD:-}" ]] || echo "  --cloud [description|session_id|url]  Create a cloud session"; exit 0; fi
[[ -t 0 && -t 1 ]] || { echo "claude --cloud needs an interactive terminal" >&2; exit 1; }
{ printf 'cwd=%s\n' "$(pwd -P)"; printf 'arg=%s\n' "$@"; } >> "$STUB_CLAUDE_LOG"
case "${STUB_CLAUDE:-ok}" in
  fail) echo "Error: not signed in" >&2; exit 1 ;;
  *)    echo "Created cloud session: Work on Issue"; echo "View: https://claude.ai/code/session_abc?from=cli&m=0" ;;
esac
EOF
chmod +x "$stub/claude"
export STUB_CLAUDE_LOG="$stub/claude.log"
git remote set-url origin https://github.com/acme/app.git   # the cases above end on a GitLab origin
fresh() { "$TKT" create "Launch case $1" -t task -p 2 -d "x"; }
project_real="$(pwd -P)"

# Without --launch the output gains one line, the same prompt as a single-quoted command a terminal can run.
idf="$(fresh plain)"; : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"
out="$("$TKT" send-issue "$idf")"
cmdline="$(printf '%s\n' "$out" | grep '^From a terminal: claude --cloud ' || true)"
[[ -n "$cmdline" ]] || fail "no 'From a terminal:' line: $out"
want="Work on Issue#57 for ticket $idf. Read its section \"Working on this\" thoroughly before starting and follow it step by step. Work on a new branch, never main."
got="$(eval "set -- ${cmdline#From a terminal: claude --cloud }"; printf '%s' "$1")"
assert_eq "$want" "$got"
[[ ! -s "$STUB_CLAUDE_LOG" ]] || fail "claude ran without --launch"

# No claude on PATH at all (the same PATH-without-one-command trick as the gh case below), the usage line, and the help text.
# -L too: a folder listed twice on PATH that holds a broken symlink would otherwise be linked twice (ln: File exists).
noclaude="$stub/noclaude"; mkdir "$noclaude"; path_nocl=""
IFS=: read -ra cdirs <<<"$PATH"
for dir in "${cdirs[@]}"; do
  [[ "$dir" == "$stub" ]] && continue
  if [[ -x "$dir/claude" ]]; then
    for f in "$dir"/*; do [[ "${f##*/}" == claude || -e "$noclaude/${f##*/}" || -L "$noclaude/${f##*/}" ]] || ln -s "$f" "$noclaude/${f##*/}"; done
  else path_nocl="$path_nocl:$dir"; fi
done
idc="$(fresh noclaude)"
rc=0; r="$(PATH="$noclaude$path_nocl" "$TKT" send-issue "$idc" --launch --yes 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "no claude should exit 1, got $rc: $r"; assert_contains "$r" "needs the Claude CLI with --cloud"
rc=0; r="$("$TKT" send-issue 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "send-issue without an id should exit 1, got $rc"; assert_contains "$r" "Usage: tkt send-issue <id> [--dry-run] [--public] [--allow-unpushed] [--manual-after-merge] [--launch [--yes]]"
h="$("$TKT" --help 2>&1)"
assert_contains "$h" "send-issue <id> [--dry-run] [--public] [--allow-unpushed] [--manual-after-merge] [--launch [--yes]]"; assert_contains "$h" "in a real terminal only"

# Refusals come before anything is created: a claude without --cloud, no terminal (with or without --yes), --yes alone, --launch with --dry-run.
idl="$(fresh refuse)"; : > "$STUB_LOG"; before="$(cksum < ".tickets/$idl/ticket.md")"
rc=0; r="$(STUB_NOCLOUD=1 "$TKT" send-issue "$idl" --launch --yes 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "claude without --cloud should exit 1, got $rc"; assert_contains "$r" "needs the Claude CLI with --cloud"
for extra in "" "--yes"; do
  rc=0; r="$("$TKT" send-issue "$idl" --launch $extra </dev/null 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "--launch $extra without a terminal should exit 1, got $rc"; assert_contains "$r" "needs an interactive terminal"
done
rc=0; r="$("$TKT" send-issue "$idl" --yes 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "--yes alone should exit 1, got $rc"; assert_contains "$r" "--yes only goes with --launch"
rc=0; r="$("$TKT" send-issue "$idl" --launch --dry-run 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "--launch --dry-run should exit 1, got $rc"
assert_contains "$r" "cannot go together"
[[ "$(writes)" == 0 ]] || fail "a refused --launch made a writing gh call: $(cat "$STUB_LOG")"
[[ "$(cksum < ".tickets/$idl/ticket.md")" == "$before" ]] || fail "a refused --launch changed the ticket"
[[ ! -s "$STUB_CLAUDE_LOG" ]] || fail "a refused --launch ran claude"

# The terminal cases need a pty: python3 runs tkt on one, answers the [y/N] question if there is one, and prints what it saw.
if ! command -v python3 >/dev/null 2>&1; then
  echo "tkt-send-issue: skipped the --launch cases that need a terminal: no python3"
else
  # pty.py runs tkt send-issue --launch on a pty. mode: flag (adds --yes) or the answer typed at [y/N]: n, y, yes, eof (Ctrl-D).
  # PTY_HALF=stdin gives a terminal on stdin only, stdout a pipe; PTY_HALF=stdout the reverse; PTY_CWD sets the directory.
  cat > "$stub/pty.py" <<'PYEOF'
import os, pty, subprocess, sys
tkt, tid, mode = sys.argv[1:4]
half, cwd = os.environ.get("PTY_HALF", ""), os.environ.get("PTY_CWD") or None
args = [tkt, "send-issue", tid, "--launch"] + (["--yes"] if mode == "flag" else [])
if half:
    m, s = pty.openpty()
    if half == "stdin":
        p = subprocess.Popen(args, stdin=s, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=cwd)
        out = p.communicate()[0]
    else:
        p = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=s, stderr=s, cwd=cwd)
        os.close(s)
        out = b""
        while True:
            try: d = os.read(m, 4096)
            except OSError: break
            if not d: break
            out += d
        p.wait()
    sys.stdout.write(out.decode(errors="replace")); sys.exit(p.returncode)
pid, fd = pty.fork()
if pid == 0:
    if cwd: os.chdir(cwd)
    os.execv(tkt, args)
reply = {"n": b"n\n", "y": b"y\n", "yes": b"yes\n", "eof": b"\x04"}.get(mode)
buf, sent = b"", False
while True:
    try: d = os.read(fd, 4096)
    except OSError: break
    if not d: break
    buf += d
    if reply and not sent and b"[y/N]" in buf:
        os.write(fd, reply); sent = True
_, st = os.waitpid(pid, 0)
sys.stdout.write(buf.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(st))
PYEOF
  ptyrun() { python3 -I "$stub/pty.py" "$TKT" "$1" "${2:-flag}"; }

  # --yes: the issue as today, then claude --cloud <start line> from the project root on the terminal, and the launch in the trail.
  idy="$(fresh yes)"; : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"
  out="$(ptyrun "$idy" flag)" || fail "--launch --yes on a terminal failed: $out"
  assert_contains "$out" "Sent $idy as https://github.com/acme/app/issues/57"
  assert_contains "$out" "View: https://claude.ai/code/session_abc"        # claude's own output reaches the terminal
  assert_grep "^cwd=$project_real$" "$STUB_CLAUDE_LOG"
  assert_grep "^arg=--cloud$" "$STUB_CLAUDE_LOG"
  assert_grep "^arg=Work on Issue#57 for ticket $idy\. Read its section \"Working on this\" thoroughly" "$STUB_CLAUDE_LOG"
  [[ "$(grep -c '^arg=' "$STUB_CLAUDE_LOG")" == 2 ]] || fail "the prompt was not one argument: $(cat "$STUB_CLAUDE_LOG")"
  assert_grep "— launched$" ".tickets/$idy/github.md"
  assert_grep "^command: claude --cloud '" ".tickets/$idy/github.md"
  assert_grep "^github: acme/app#57$" ".tickets/$idy/ticket.md"

  # t-0aa7: --launch on a ticket that was already sent starts a session on its existing issue and creates nothing (the Sent panel's
  # To Claude Cloud types exactly this line); without --launch the ticket is still refused as already sent.
  : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"; before="$(cksum < ".tickets/$idy/ticket.md")"
  out="$(ptyrun "$idy" flag)" || fail "--launch --yes on an already-sent ticket failed: $out"
  [[ "$(writes)" == 0 ]] || fail "launching an already-sent ticket made a writing gh call: $(cat "$STUB_LOG")"
  [[ "$(cksum < ".tickets/$idy/ticket.md")" == "$before" ]] || fail "launching an already-sent ticket changed the ticket"
  assert_grep "^arg=Work on Issue#57 for ticket $idy\. Read its section" "$STUB_CLAUDE_LOG"
  [[ "$(grep -c '— launched$' ".tickets/$idy/github.md")" == 2 ]] || fail "the second launch was not noted in the trail"
  r="$("$TKT" send-issue "$idy" 2>&1)" && fail "a plain send-issue of a sent ticket should still be refused"
  assert_contains "$r" "was already sent"
  out="$(ptyrun "$idy" n)" || fail "declining the question exited nonzero: $out"
  assert_contains "$out" "no session started"

  # claude fails after the issue exists: the issue stays recorded, the manual command is printed, exit 1, no launched entry.
  idm="$(fresh fail)"; : > "$STUB_LOG"
  rc=0; r="$(STUB_CLAUDE=fail ptyrun "$idm" flag)" || rc=$?
  [[ "$rc" == 1 ]] || fail "a failing claude should exit 1, got $rc: $r"
  assert_contains "$r" "was sent, but claude --cloud did not start a session"
  assert_contains "$r" "Start it yourself: claude --cloud '"
  assert_grep "^github: acme/app#57$" ".tickets/$idm/ticket.md"
  ! grep -q "launched" ".tickets/$idm/github.md" || fail "a failed launch wrote a launched entry"

  # A branch without an upstream, or ahead of it, warns and pushes nothing.
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base; git -c user.name=t -c user.email=t@t commit -q --allow-empty -m next
  br="$(git rev-parse --abbrev-ref HEAD)"
  r="$(ptyrun "$(fresh noup)" flag)"
  assert_contains "$r" "branch $br has no upstream"
  git config "branch.$br.remote" origin; git config "branch.$br.merge" "refs/heads/$br"; git update-ref "refs/remotes/origin/$br" HEAD~1
  # t-ced8: a commit on no branch of origin is invisible to the cloud session, so the send is REFUSED (it only warned before), the ticket and
  # GitHub are untouched, and --allow-unpushed sends it anyway with a warning.
  ida="$(fresh ahead)"; : > "$STUB_LOG"
  rc=0; r="$(ptyrun "$ida" flag)" || rc=$?
  [[ "$rc" == 1 ]] || fail "unpushed commits must refuse the send, got $rc: $r"
  assert_contains "$r" "1 commit(s) in "; assert_contains "$r" "are on no branch of origin"; assert_contains "$r" "tkt send-issue $ida --allow-unpushed"
  [[ "$(writes)" == 0 ]] || fail "a refused send made a writing gh call: $(cat "$STUB_LOG")"
  assert_grep "^status: open$" ".tickets/$ida/ticket.md"; ! grep -q "^github:" ".tickets/$ida/ticket.md" || fail "a refused send linked the ticket"
  r="$("$TKT" send-issue "$ida" --dry-run 2>&1)" && fail "--dry-run must refuse unpushed commits too (the board's preview runs it)"
  assert_contains "$r" "are on no branch of origin"
  [[ -z "$(event_line github.sent "$ida")" ]] || fail "a refused send wrote github.sent"   # t-4c09
  r="$("$TKT" send-issue "$ida" --allow-unpushed 2>&1)" || fail "--allow-unpushed did not send: $r"
  assert_contains "$r" "warning: 1 commit(s) are on no branch of origin"; assert_contains "$r" "Sent $ida as"
  gs="$(event_line github.sent "$ida")"; assert_contains "$gs" '"source":"tkt"'; assert_contains "$gs" '"issue":"57"'; [[ "$gs" != *'"actor"'* ]] || fail "a CLI send claimed an actor: $gs"
  [[ "$(git rev-parse "refs/remotes/origin/$br")" == "$(git rev-parse HEAD~1)" ]] || fail "--launch moved the upstream ref"
  git update-ref "refs/remotes/origin/$br" HEAD   # level with the upstream, the usual case: no warning, and under set -e no stop
  rc=0; r="$(ptyrun "$(fresh level)" flag)" || rc=$?
  [[ "$rc" == 0 ]] || fail "--launch on a branch level with its upstream failed ($rc): $r"
  [[ "$r" != *"warning: branch"* ]] || fail "a branch level with its upstream warned: $r"

  # t-ced8: a ticket planned here is in_progress. It can be sent when no session works on it, and it joins the sent state (open +
  # runs: github, ACTIVE cleared); a live session, a closed ticket and a failed post each leave it exactly as it was.
  cat > "$stub/canon" <<'CEOF'
#!/usr/bin/env bash
[[ "${STUB_CANON:-}" == fail ]] && exit 1
[[ "$1 $2" == "sessions --json" ]] && echo "{\"schema\":1,\"sessions\":${STUB_SESSIONS:-[]}}"   # t-5b80: canon sessions --json prints the v1 body
CEOF
  chmod +x "$stub/canon"
  idp="$(fresh planned)"; "$TKT" start "$idp" >/dev/null; : > "$STUB_LOG"
  assert_grep "^status: in_progress$" ".tickets/$idp/ticket.md"; [[ "$(cat .tickets/ACTIVE)" == "$idp" ]] || fail "start did not mark ACTIVE"
  rc=0; r="$(STUB_SESSIONS="[{\"session\":\"s1\",\"ticket\":\"$idp\"}]" "$TKT" send-issue "$idp" 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "a ticket with a live session must be refused, got $rc: $r"; assert_contains "$r" "has a live agent session"
  [[ "$(writes)" == 0 ]] || fail "a refused send made a writing gh call"
  assert_grep "^status: in_progress$" ".tickets/$idp/ticket.md"; [[ "$(cat .tickets/ACTIVE)" == "$idp" ]] || fail "a refused send cleared ACTIVE"
  rc=0; r="$(STUB_FAIL=create "$TKT" send-issue "$idp" 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "a failed post should exit 1, got $rc"
  assert_grep "^status: in_progress$" ".tickets/$idp/ticket.md"; ! grep -q "^github:" ".tickets/$idp/ticket.md" || fail "a failed post linked the ticket"
  [[ "$(cat .tickets/ACTIVE)" == "$idp" ]] || fail "a failed post cleared ACTIVE"
  r="$("$TKT" send-issue "$idp" 2>&1)" || fail "an in-progress ticket with no live session was not sent: $r"
  assert_contains "$r" "Sent $idp as"
  assert_grep "^status: open$" ".tickets/$idp/ticket.md"; assert_grep "^runs: github$" ".tickets/$idp/ticket.md"; assert_grep "^github: acme/app#57$" ".tickets/$idp/ticket.md"
  [[ ! -s .tickets/ACTIVE ]] || fail "ACTIVE still names a ticket that went to the cloud: $(cat .tickets/ACTIVE)"
  # no answer from canon (not installed, daemon down: it exits 1) is "not live"; an OPEN ticket is never held back by a session row
  idq="$(fresh quiet)"; "$TKT" start "$idq" >/dev/null
  r="$(STUB_CANON=fail "$TKT" send-issue "$idq" 2>&1)" || fail "canon failing must read as no live session, not refuse: $r"
  assert_contains "$r" "Sent $idq as"
  # a ticket bound to a linked worktree: ITS unpushed commits count, not the main checkout's (the main checkout is level with origin here)
  idl="$(fresh wtbound)"; "$TKT" start "$idl" >/dev/null
  git worktree add -q -b wtbranch "$stub/wt" >/dev/null 2>&1; git -C "$stub/wt" -c user.name=t -c user.email=t@t commit -q --allow-empty -m wtwork
  printf '%s\n' "$stub/wt" > ".tickets/$idl/.cockpit-cwd"; : > "$STUB_LOG"
  rc=0; r="$("$TKT" send-issue "$idl" 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "unpushed commits in the ticket's worktree must refuse, got $rc: $r"; assert_contains "$r" "are on no branch of origin"
  [[ "$(writes)" == 0 ]] || fail "a refused worktree send made a writing gh call"; assert_grep "^status: in_progress$" ".tickets/$idl/ticket.md"
  git update-ref refs/remotes/origin/wtbranch "$(git -C "$stub/wt" rev-parse HEAD)"
  r="$("$TKT" send-issue "$idl" 2>&1)" || fail "the worktree's commits are pushed: the send must go: $r"; assert_contains "$r" "Sent $idl as"
  git worktree remove --force "$stub/wt" >/dev/null 2>&1 || true
  # t-4c09 observer-only: with the events folder unwritable the send behaves exactly the same and logs nothing
  if [[ "$(id -u)" != 0 ]]; then   # root writes into a read-only folder anyway
  # t-d0a5: scripts/test.sh shares one CANON_HOME across parallel suites, so another suite's event could land between the two counts:
  # this block counts a private copy of the events folder.
  shared_home="$CANON_HOME"; CANON_HOME="$stub/canon-home-ro"; mkdir -p "$CANON_HOME"; cp -R "$shared_home/events" "$CANON_HOME/"; export CANON_HOME
  ido2="$(fresh readonly)"; before_n="$(cat "$CANON_HOME"/events/*.jsonl | grep -c . || true)"
  chmod 400 "$CANON_HOME"/events/*.jsonl; chmod 500 "$CANON_HOME/events"   # an existing day file takes an append even in a read-only folder
  r="$("$TKT" send-issue "$ido2" 2>&1)" || { chmod 700 "$CANON_HOME/events"; chmod 600 "$CANON_HOME"/events/*.jsonl; fail "an unwritable events folder broke the send: $r"; }
  chmod 700 "$CANON_HOME/events"; chmod 600 "$CANON_HOME"/events/*.jsonl; assert_contains "$r" "Sent $ido2 as"; [[ -z "$(event_line github.sent "$ido2")" ]] || fail "an event was written into a read-only folder"
  assert_eq "$before_n" "$(cat "$CANON_HOME"/events/*.jsonl | grep -c . || true)"
  CANON_HOME="$shared_home"; export CANON_HOME
  fi
  # no canon on the PATH at all (a cloud session, a minimal install): not live either
  idz="$(fresh nocanon)"; "$TKT" start "$idz" >/dev/null; mv "$stub/canon" "$stub/canon.off"
  r="$(PATH="$stub:/usr/bin:/bin" "$TKT" send-issue "$idz" 2>&1)" || { mv "$stub/canon.off" "$stub/canon"; fail "no canon on the PATH must read as no live session, not refuse: $r"; }
  mv "$stub/canon.off" "$stub/canon"; assert_contains "$r" "Sent $idz as"
  ido="$(fresh openlive)"
  r="$(STUB_SESSIONS="[{\"session\":\"s9\",\"ticket\":\"$ido\"}]" "$TKT" send-issue "$ido" 2>&1)" || fail "an open ticket with a session row must still send: $r"
  assert_contains "$r" "Sent $ido as"
  idc="$(fresh closed)"; "$TKT" close "$idc" --no-sprint >/dev/null
  rc=0; r="$("$TKT" send-issue "$idc" 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "a closed ticket must be refused, got $rc"; assert_contains "$r" "is closed; only an open or in-progress ticket"
  # uncommitted code warns (and sends); a tracked, uncommitted ticket file warns only when .tickets/ is tracked
  echo base > tracked.txt; git add tracked.txt; git -c user.name=t -c user.email=t@t commit -q -m tracked; git update-ref "refs/remotes/origin/$br" HEAD
  echo changed >> tracked.txt
  idw="$(fresh warn)"; r="$("$TKT" send-issue "$idw" 2>&1)" || fail "an uncommitted change must warn, not refuse: $r"
  assert_contains "$r" "1 file(s) in "; assert_contains "$r" "have uncommitted or untracked changes"; [[ "$r" != *"under .tickets/ are tracked"* ]] || fail "warned about tracked ticket files in a project that ignores them"
  git checkout -q -- tracked.txt
  r="$("$TKT" send-issue "$(fresh clean)" --dry-run 2>&1)" || fail "a clean tree failed a dry run: $r"
  [[ "$r" != *"uncommitted or untracked changes"* ]] || fail "a clean tree warned about uncommitted changes: $r"
  idt="$(fresh tracked)"; git add -f ".tickets/$idt"; git -c user.name=t -c user.email=t@t commit -q -m "track $idt"; git update-ref "refs/remotes/origin/$br" HEAD
  echo "more" >> ".tickets/$idt/ticket.md"
  r="$("$TKT" send-issue "$idt" --dry-run 2>&1)" || fail "dry run of a tracked ticket with an uncommitted file failed: $r"
  assert_contains "$r" "$idt's files under .tickets/ are tracked and have uncommitted changes"
  git add -f ".tickets/$idt"; git -c user.name=t -c user.email=t@t commit -q -m "commit $idt edits"; git update-ref "refs/remotes/origin/$br" HEAD
  r="$("$TKT" send-issue "$idt" --dry-run 2>&1)" || fail "dry run of a tracked, clean ticket failed: $r"
  [[ "$r" != *"are tracked and have uncommitted changes"* ]] || fail "a tracked ticket with nothing uncommitted warned: $r"
  # no remote branches known at all: it cannot tell, so it says so and still sends
  git for-each-ref --format='%(refname)' refs/remotes/origin | while read -r ref; do git update-ref -d "$ref"; done
  r="$("$TKT" send-issue "$(fresh norefs)" --dry-run 2>&1)" || fail "no origin refs must warn, not refuse: $r"
  assert_contains "$r" "warning: no origin branches are known here"
  git update-ref "refs/remotes/origin/$br" HEAD

  # Asking: n creates nothing and runs no claude; y sends and launches.
  idn="$(fresh no)"; : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"; before="$(cksum < ".tickets/$idn/ticket.md")"
  r="$(ptyrun "$idn" n)" || fail "answering n should exit 0: $r"
  assert_contains "$r" "--- body ---"; assert_contains "$r" "not sent; nothing was created"
  assert_contains "$r" "repo: acme/app (PRIVATE)"; assert_contains "$r" "title: $idn: Launch case no"; assert_contains "$r" "# Description"
  [[ "$(writes)" == 0 && ! -s "$STUB_CLAUDE_LOG" ]] || fail "answer n still sent or launched"
  [[ "$(cksum < ".tickets/$idn/ticket.md")" == "$before" ]] || fail "answer n changed the ticket"
  : > "$STUB_CLAUDE_LOG"
  r="$(ptyrun "$(fresh yes2)" y)" || fail "answering y should exit 0: $r"
  assert_contains "$r" "View: https://claude.ai/code/session_abc"
  assert_grep "^arg=--cloud$" "$STUB_CLAUDE_LOG"

  # claude --cloud refuses unless stdin AND stdout are terminals: either one alone is refused, before anything is created.
  for half in stdin stdout; do
    idh="$(fresh "half-$half")"; : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"
    rc=0; r="$(PTY_HALF=$half ptyrun "$idh" flag)" || rc=$?
    [[ "$rc" == 1 ]] || fail "a terminal on $half only should exit 1, got $rc: $r"
    assert_contains "$r" "needs an interactive terminal"
    [[ "$(writes)" == 0 && ! -s "$STUB_CLAUDE_LOG" ]] || fail "a terminal on $half only still sent or launched"
  done

  # The answer is read as typed: "yes" sends and launches, and Ctrl-D (end of input) is a no, not a crash.
  : > "$STUB_CLAUDE_LOG"
  r="$(ptyrun "$(fresh word)" yes)" || fail "answering yes should exit 0: $r"
  assert_contains "$r" "View: https://claude.ai/code/session_abc"
  assert_grep "^arg=--cloud$" "$STUB_CLAUDE_LOG"
  : > "$STUB_LOG"; : > "$STUB_CLAUDE_LOG"
  r="$(ptyrun "$(fresh eof)" eof)" || fail "Ctrl-D at the question should exit 0: $r"
  assert_contains "$r" "not sent; nothing was created"
  [[ "$(writes)" == 0 && ! -s "$STUB_CLAUDE_LOG" ]] || fail "Ctrl-D still sent or launched"

  # claude starts in the project root even when tkt runs from a subdirectory.
  mkdir -p sub; : > "$STUB_CLAUDE_LOG"
  r="$(PTY_CWD="$project_real/sub" ptyrun "$(fresh subdir)" flag)" || fail "--launch from a subdirectory failed: $r"
  assert_grep "^cwd=$project_real$" "$STUB_CLAUDE_LOG"
fi

# t-43a7: a project that TRACKS .tickets/ (no ignore rule): export pushes nothing there, so step 6 tells the session to commit the folder
# on the PR branch. The ignored text above ("push nothing else") must not appear, and following the new text literally puts the
# machine log into the PR branch's commit (the Machines node reads it back after import-results).
tproj="$(make_project)"; trap 'rm -rf "$project" "$stub" "$tproj"' EXIT
cd "$tproj"; git remote add origin https://github.com/acme/app.git
tid="$("$TKT" create "Tracked ticket" -t task -p 2 -d "## Problem
x")"
"$TKT" send-issue "$tid" --dry-run > "$stub/tbody" 2>/dev/null
grep -qxF "6. Run \`tkt export $tid\`: .tickets/ is tracked in this repository, so it only writes the machine log. Then commit .tickets/$tid/" "$stub/tbody" \
  || fail "a tracked project's issue lacks the tracked step 6: $(grep '^6\.' "$stub/tbody")"
grep -qxF "   (the sprint docs, reports and that log) on the PR branch and push it." "$stub/tbody" || fail "the tracked step 6 lacks its second line"
grep -qxF "   If \`sprint complete\` could not pass, still run \`tkt export $tid\` and commit .tickets/$tid/, and say in the PR which step failed and why." "$stub/tbody" \
  || fail "the tracked 'could not pass' line does not say to commit the folder"
! grep -q "push nothing else" "$stub/tbody" || fail "a tracked project's issue still says push nothing else"
# t-b277: a tracked .tickets/ keeps both commit lines (the reports ride in the PR) and the shared rules
grep -qxF "   Commit .tickets/$tid/review-notes.md and .tickets/$tid/eval-report.md exactly as written. If one still carries a model identifier, commit it anyway: the repository owner approves model identifiers in .tickets/$tid/, because canon's import needs these reports to verify the grade." "$stub/tbody" || fail "a tracked project's issue lacks the owner-approval line (t-2f07)"
grep -qxF "   After the evaluator, commit nothing outside .tickets/$tid/ except your DECISIONS.md row: not .tickets/.gitignore (canon's per-machine file), not HANDOFF.md, LEARNINGS.md, PROMOTED.md, AGENTS.md or CLAUDE.md." "$stub/tbody" || fail "a tracked project's issue lacks the commit-scope line (t-2f07)"
! grep -qF "does not track .tickets/" "$stub/tbody" || fail "a tracked project's issue carries the ignored-.tickets line (t-b277)"
b277_lines "$stub/tbody" "tracked project"
# Follow it literally, as the cloud session would: export, then commit the folder.
git add -A >/dev/null; git -c user.name=t -c user.email=t@t commit -qm "base"
git switch -q -c work
"$TKT" export "$tid" >/dev/null 2>&1 || fail "tkt export failed in the tracked project"
git add ".tickets/$tid"; git -c user.name=t -c user.email=t@t commit -qm "ticket folder"
git show --stat --format= HEAD > "$stub/stat"; grep -q "evidence/cloud/machine.log" "$stub/stat" || fail "the PR branch's commit lacks evidence/cloud/machine.log: $(git show --stat --format= HEAD)"
echo "send-issue: a tracked .tickets/ project gets the commit-the-folder step 6, and following it puts machine.log in the PR"
cd "$project"

# t-6555: --dry-run never approves (it warns that Create issue will); a ticket with no plan or no criteria says so in a `needs:` line
# the board keys on, and its issue keeps the draft-and-wait text. Protects the board's Send panel (Create issue held) and the preview.
idq="$("$TKT" create "Unapproved plan" -t task -p 3)"
printf '# Acceptance\n\n## Criteria\n- [ ] It works\n\n## Test Plan\n- [ ] Check it\n\n## QA\n- [ ] Tested locally\n' > ".tickets/$idq/acceptance.md"
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\n<!-- Describe how you will implement this. -->\n1. Do it.\n' > ".tickets/$idq/plan.md"
spec_verdict ".tickets/$idq"   # t-2bfe: the send's sprint approve waits for the spec check
pq="$(cksum < ".tickets/$idq/plan.md")"
"$TKT" send-issue "$idq" --dry-run > "$stub/q.out" 2> "$stub/q.err" || fail "t-6555: the dry run failed: $(cat "$stub/q.err")"
assert_eq "$pq" "$(cksum < ".tickets/$idq/plan.md")"   # a preview writes nothing
assert_grep "^send-issue: warning: Create issue approves $idq's plan first" "$stub/q.err"
assert_grep '^2. The plan above is approved' "$stub/q.out"   # the preview shows what Create issue will send
! grep -q '^send-issue: needs:' "$stub/q.err" || fail "t-6555: a ticket with a plan and criteria got a needs: line"
# a failed create (or a declined --launch) puts the approval back: "$id was not changed" stays true (reviewer)
rc=0; out="$(STUB_FAIL=create "$TKT" send-issue "$idq" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "t-6555: a failed create should exit 1: $out"; assert_contains "$out" "plan is back as it was (not approved)"
assert_eq "$pq" "$(cksum < ".tickets/$idq/plan.md")"
# a real send of the unapproved plan approves it and its issue says so (mutation sweep: the approved flag after approving)
"$TKT" send-issue "$idq" > "$stub/q-sent.out" 2>&1 || fail "t-6555: the send failed: $(cat "$stub/q-sent.out")"
assert_grep "^send-issue: approved $idq's plan" "$stub/q-sent.out"; assert_grep '^- \[x\] Plan approved$' ".tickets/$idq/plan.md"
assert_grep '^2. The plan above is approved' "$STUB_BODY"
assert_grep '^gate fails or a refusal you cannot fix stops you, and then say what is needed. A message sent to this session mid-run$' "$STUB_BODY"
# a refused approval sends nothing (a pipeline file the resolver refuses: sprint approve exits 1)
idr="$("$TKT" create "Refused approval" -t task -p 3)"
cp ".tickets/$idq/acceptance.md" ".tickets/$idr/acceptance.md"
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\n1. Do it.\n' > ".tickets/$idr/plan.md"; pr="$(cksum < ".tickets/$idr/plan.md")"
mkdir -p canon-config; printf 'not: [a, valid\n' > canon-config/pipeline.yaml; : > "$STUB_LOG"
rc=0; out="$("$TKT" send-issue "$idr" 2>&1)" || rc=$?
rm -rf canon-config
[[ "$rc" == 1 ]] || fail "t-6555: a refused approval should exit 1: $out"; assert_contains "$out" "could not approve $idr's plan, so nothing was sent"
[[ "$(writes)" == 0 ]] || fail "t-6555: a refused approval still called gh: $(cat "$STUB_LOG")"; assert_eq "$pr" "$(cksum < ".tickets/$idr/plan.md")"
# t-2bfe: a box ticked by hand is not approval: the send runs sprint approve, which refuses while the spec check has not run, and sends nothing
printf '# Plan\n\n## Sign-off\n- [x] Plan approved\n\n## Approach\n1. Do it.\n' > ".tickets/$idr/plan.md"; pr="$(cksum < ".tickets/$idr/plan.md")"
rm -f ".tickets/$idr/spec-review.md"; : > "$STUB_LOG"
rc=0; out="$("$TKT" send-issue "$idr" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "t-2bfe: a hand-ticked plan with no spec check should exit 1: $out"
assert_contains "$out" "could not approve $idr's plan, so nothing was sent: missed: spec-check"
[[ "$(writes)" == 0 ]] || fail "t-2bfe: a refused approval still called gh: $(cat "$STUB_LOG")"; assert_eq "$pr" "$(cksum < ".tickets/$idr/plan.md")"
assert_contains "$out" "Ask an agent session on this project to run the spec check for $idr, then send again"
assert_contains "$(run_fail "$TKT" send-issue "$idr" --allow-unpushed --public 2>&1)" "tkt send-issue $idr --allow-unpushed --public --plan-draft"   # keeps the flags given
# t-9285: the dry run asks sprint approve's own question first, so the Send panel never offers a Create issue that will be refused.
folder_sig() { (cd ".tickets/$1" && find . -type f -exec cksum {} + | sort); }
events() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"plan.approved"' | grep -cF "\"ticket\":\"$idr\"" || true; }   # this ticket's only: suites run in parallel share the log
b="$(folder_sig "$idr")"; e="$(events)"
"$TKT" send-issue "$idr" --dry-run > "$stub/s.out" 2> "$stub/s.err" || fail "t-9285: the held dry run failed: $(cat "$stub/s.err")"
assert_grep '^send-issue: needs: spec-check$' "$stub/s.err"
! grep -q "approves $idr's plan first" "$stub/s.err" || fail "t-9285: a held dry run still promises the approval"
assert_eq "$b" "$(folder_sig "$idr")"; assert_eq "$e" "$(events)"
"$TKT" send-issue "$idr" --dry-run --body-only 2>/dev/null | sed -n '/^--- body ---$/,$p' > "$stub/s.body"
sed -n '/^--- body ---$/,$p' "$stub/s.out" | cmp -s - "$stub/s.body" || fail "t-9285: a held ticket's --body-only body differs from the full dry run's"
# no canon-go walk: could not check, never ready
printf '#!/usr/bin/env bash\n[[ "$1" == --help ]] && echo "usage: canon-go"\nexit 0\n' > "$stub/oldboard"; chmod +x "$stub/oldboard"
SPRINT_CHECK_BIN="$stub/oldboard" "$TKT" send-issue "$idr" --dry-run > /dev/null 2> "$stub/s.err" || fail "t-9285: dry run with no walk failed: $(cat "$stub/s.err")"
assert_grep '^send-issue: needs: approve-unknown$' "$stub/s.err"; assert_grep '^send-issue: approve-says: .*has no walk' "$stub/s.err"
! grep -q "plan first" "$stub/s.err" || fail "t-9285: an unchecked approval was promised"
# refused for another reason (a BEL in the plan)
cp ".tickets/$idr/plan.md" "$stub/plan.keep"; printf 'bell \a here\n' >> ".tickets/$idr/plan.md"
"$TKT" send-issue "$idr" --dry-run > /dev/null 2> "$stub/s.err" || fail "t-9285: refused dry run failed: $(cat "$stub/s.err")"
assert_grep '^send-issue: needs: approve-refused$' "$stub/s.err"; assert_grep '^send-issue: approve-says: .*control characters' "$stub/s.err"
cp "$stub/plan.keep" ".tickets/$idr/plan.md"
# the check off for this project: as before. A verdict, GAPS included: the token is gone.
mkdir -p canon-config; printf 'extends: balanced\noff: [spec-check]\n' > canon-config/pipeline.yaml
"$TKT" send-issue "$idr" --dry-run > /dev/null 2> "$stub/s.err" || fail "t-9285: dry run with the check off failed: $(cat "$stub/s.err")"
rm -rf canon-config
! grep -q '^send-issue: needs:' "$stub/s.err" || fail "t-9285: held with the spec check off: $(cat "$stub/s.err")"; assert_grep "approves $idr's plan first" "$stub/s.err"
printf '# Spec check: %s\n\n## Verdict\nGAPS — one\n\n## Findings\n1. The gap text.\n' "$idr" > ".tickets/$idr/spec-review.md"
"$TKT" send-issue "$idr" --dry-run > "$stub/s.out" 2> "$stub/s.err" || fail "t-9285: dry run after GAPS failed"
! grep -q '^send-issue: needs:' "$stub/s.err" || fail "t-9285: held after a verdict"; assert_grep '^1. The gap text.$' "$stub/s.out"
rm -f ".tickets/$idr/spec-review.md"
# --plan-draft: sent without approving; the plan is untouched and the cloud session is told to check it and ask
"$TKT" send-issue "$idr" --dry-run --plan-draft > "$stub/d.out" 2> "$stub/d.err" || fail "t-9285: draft dry run failed: $(cat "$stub/d.err")"
! grep -q '^send-issue: needs:' "$stub/d.err" || fail "t-9285: a draft was held"
b="$(cksum < ".tickets/$idr/plan.md")"; e="$(events)"
out="$("$TKT" send-issue "$idr" --plan-draft 2>&1)" || fail "t-9285: the draft send failed: $out"
assert_eq "$b" "$(cksum < ".tickets/$idr/plan.md")"; assert_eq "$e" "$(events)"
assert_grep '^2. The plan above is a DRAFT: it is not approved' "$STUB_BODY"; assert_grep "sprint gate-prompt $idr speccheck" "$STUB_BODY"
assert_grep 'If canon says the spec check is off for this ticket, go on without it.' "$STUB_BODY"   # t-3476
! grep -q 'The plan above is approved' "$STUB_BODY" || fail "t-9285: a draft's issue says it is approved"
sed -n '/^--- body ---$/,/^--- dry run/p' "$stub/d.out" | sed '1d;$d' | cmp -s - "$STUB_BODY" || fail "t-9285: the draft preview is not the issue that was sent"
idp="$("$TKT" create "Draft refusals" -t task -p 3)"; : > "$STUB_LOG"
assert_contains "$(run_fail "$TKT" send-issue "$idp" --plan-draft 2>&1)" "has no plan to send as a draft"
cp ".tickets/$idr/plan.md" ".tickets/$idp/plan.md"; pin_plan ".tickets/$idp/plan.md"
assert_contains "$(run_fail "$TKT" send-issue "$idp" --plan-draft 2>&1)" "already approved, so it cannot go as a draft"
"$TKT" send-issue "$idp" --dry-run >/dev/null 2> "$stub/s.err"; ! grep -q 'needs: \(spec-check\|approve\)' "$stub/s.err" || fail "t-9285: an approved plan was held"
# a public repository: the refusal names the whole line, and that line works
out="$(STUB_VIS=PUBLIC run_fail "$TKT" send-issue "$idp" --allow-unpushed 2>&1)"
assert_contains "$out" "Send it anyway with: tkt send-issue $idp --allow-unpushed --public"; [[ "$(writes)" == 0 ]] || fail "t-9285: a refusal called gh"
STUB_VIS=PUBLIC "$TKT" send-issue "$idp" --allow-unpushed --public >/dev/null 2>&1 || fail "t-9285: the line the refusal named does not work"
echo "send-issue: approval asked before Create issue; --plan-draft; a refusal names the whole line (t-9285)"
idz="$("$TKT" create "Nothing written" -t task -p 3)"
"$TKT" send-issue "$idz" --dry-run > "$stub/z.out" 2> "$stub/z.err" || fail "t-6555: the empty dry run failed: $(cat "$stub/z.err")"
! grep -qE "needs: (spec-check|approve)" "$stub/z.err" || fail "t-9285: an unplanned ticket got an approval token"; assert_grep '^send-issue: needs: plan$' "$stub/z.err"; assert_grep '^send-issue: needs: acceptance$' "$stub/z.err"
assert_grep "Then stop and wait for the user's approval of the plan" "$stub/z.out"
echo "send-issue: dry run approves nothing; needs: plan / acceptance for an empty ticket (t-6555)"

# t-eeb5 (ToDo-Demo 2026-11-20): a folder whose history is not GitHub's (copied, then a fresh git init) is refused before anything is sent:
# send, --dry-run (the Send panel's preview) and --allow-unpushed alike, naming the clone step. A related or absent origin branch is not.
# Protects `tkt send-issue` and the Send panel. The issue also tells the cloud session never to join unrelated histories.
assert_grep '^   Never merge with --allow-unrelated-histories. If your branch and the base branch share no history, stop and say so in the PR.$' "$STUB_BODY"
idu="$("$TKT" create "Unrelated history" -t task -p 3 -d x)"; cp ".tickets/$idq/acceptance.md" ".tickets/$idu/acceptance.md"
printf '# Plan\n\n## Sign-off\n- [x] Plan approved\n\n## Approach\n1. Do it.\n' > ".tickets/$idu/plan.md"
saved=(); for b in main master; do saved+=("$(git rev-parse -q --verify "refs/remotes/origin/$b" || echo -)"); done
other="$(git -c user.name=t -c user.email=t@t commit-tree "$(git mktree < /dev/null)" -m "another history")"
for b in main master; do git update-ref "refs/remotes/origin/$b" "$other"; done
for a in "" "--dry-run" "--allow-unpushed"; do
  : > "$STUB_LOG"; rc=0; out="$("$TKT" send-issue "$idu" $a 2>&1)" || rc=$?
  [[ "$rc" == 1 ]] || fail "t-eeb5: send-issue $a sent from an unrelated history ($rc): $out"
  assert_contains "$out" "send-issue: unrelated history: "; assert_contains "$out" "share no commit"
  assert_contains "$out" "git clone https://github.com/acme/app.git"
  [[ "$(writes)" == 0 ]] || fail "t-eeb5: a refused send called gh to write: $(cat "$STUB_LOG")"; ! grep -q '^github:' ".tickets/$idu/ticket.md" || fail "t-eeb5: refused send linked the ticket"
done
# a token in origin's URL is never printed: the clone step is built from the parsed owner/repo (security review, t-eeb5)
git remote set-url origin https://u:s3cr3t-token@github.com/acme/app.git; out="$("$TKT" send-issue "$idu" --dry-run 2>&1)" || true # canon:allow-secret (a made-up token: the test proves it is never printed)
git remote set-url origin https://github.com/acme/app.git
[[ "$out" != *s3cr3t* ]] || fail "t-eeb5: the refusal printed origin's token: $out"; assert_contains "$out" "git clone https://github.com/acme/app.git"
for b in main master; do git update-ref "refs/remotes/origin/$b" HEAD; done   # related: origin's branch is this history
out="$("$TKT" send-issue "$idu" --dry-run 2>&1)" || true; [[ "$out" != *"unrelated history"* ]] || fail "t-eeb5: a related history was refused: $out"
for b in main master; do git update-ref -d "refs/remotes/origin/$b"; done   # nothing fetched (an empty origin): not refused by this check
out="$("$TKT" send-issue "$idu" --dry-run 2>&1)" || true; [[ "$out" != *"unrelated history"* ]] || fail "t-eeb5: an empty origin was refused: $out"
# reviewer (t-eeb5): send-issue fetches origin's branch itself: origin (a local bare repo here) holds the other history, and nothing
# was fetched before the send, so only send-issue's own fetch can find it.
git init -q --bare "$stub/o.git"; for b in main master; do git push -q "$stub/o.git" "$other:refs/heads/$b"; done
git config url."$stub/o.git".insteadOf https://github.com/acme/app.git
rc=0; out="$("$TKT" send-issue "$idu" --dry-run 2>&1)" || rc=$?
git config --unset url."$stub/o.git".insteadOf; for b in main master; do git update-ref -d "refs/remotes/origin/$b" 2>/dev/null || true; done
[[ "$rc" == 1 ]] || fail "t-eeb5: send-issue did not fetch origin's branch before checking ($rc): $out"; assert_contains "$out" "send-issue: unrelated history: "
i=0; for b in main master; do [[ "${saved[$i]}" == - ]] || git update-ref "refs/remotes/origin/$b" "${saved[$i]}"; i=$((i + 1)); done
# evaluator M5 (t-eeb5): a shallow clone cannot be compared: a warning that says so, never a refusal for history
SH="$stub/shallow"; git clone -q --depth 1 "file://$PWD" "$SH" 2>/dev/null; git -C "$SH" remote set-url origin https://github.com/acme/app.git
ids="$(cd "$SH" && "$TKT" create "Shallow" -t task -p 3 -d x)"
out="$(cd "$SH" && "$TKT" send-issue "$ids" --dry-run 2>&1)" || true
assert_contains "$out" "send-issue: warning: could not tell whether"; [[ "$out" != *"unrelated history"* ]] || fail "t-eeb5: a shallow clone was refused for history: $out"
rm -rf "$SH"
echo "send-issue: an unrelated history is refused (send, --dry-run, --allow-unpushed) with the clone step; related or empty origin pass; a shallow clone warns (t-eeb5)"

# t-9285: only a pin in ## Sign-off approves, as sprint reads it: the same line quoted under ## Approach sends nothing as approved
idf="$("$TKT" create "Quoted pin" -t task -p 3 -d x)"
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Approach\nSee:\n```\nApproved: sha256:%064d 2026-01-01T00:00:00Z\n```\n' 0 > ".tickets/$idf/plan.md"
"$TKT" send-issue "$idf" --dry-run --plan-draft > "$stub/f.out" 2>&1 || fail "t-9285: a quoted pin read as an approval: $(cat "$stub/f.out")"
assert_grep "^2. The plan above is a DRAFT" "$stub/f.out"
printf '# Plan\n\n## Sign-off\n- [ ] Plan approved\n\n## Sign-off notes\nApproved: sha256:%064d 2026-01-01T00:00:00Z\n\n## Approach\nDo it.\n' 0 > ".tickets/$idf/plan.md"
"$TKT" send-issue "$idf" --dry-run --plan-draft > "$stub/f.out" 2>&1 || fail "t-9285: a pin under another Sign-off heading read as an approval: $(cat "$stub/f.out")"

echo "tkt-send-issue: ok"
