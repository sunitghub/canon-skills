#!/usr/bin/env bash
# sprint-manual-merged — t-788f: `sprint complete <id>` for a Manual cloud ticket merged here (sent --manual-after-merge, cloud copy
# closed, Check & merge done, left open for the person's test). Protects the one close that path has: it closes after the person's
# fresh all-pass manual-qa.md only when the merge commit's PR head is the graded commit plus late docs, the cloud's verdict is a real
# pass and nothing but [manual] criteria is unchecked; every other shape is refused and changes nothing. Also: a named id that is not the
# active sprint never closes the active sprint, and the active id keeps the full close.

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

W="$(cd "$(mktemp -d)" && pwd -P)"
CANON_HOME="$W/canon-home"; export CANON_HOME
trap 'rm -rf "$W"' EXIT
use_fresh_board "$W/board"   # the close's events go through the board binary (built before HOME moves)
unset CANON_TICKETS_DIR COCKPIT_AGENT   # the full run's stamp sets CANON_TICKETS_DIR for canon's own .tickets: this project's must be read
export HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config"; mkdir -p "$HOME"
git config --global user.name t; git config --global user.email t@e; git config --global init.defaultBranch main
P="$W/p"; mkdir "$P"; cd "$P"; git init -q
printf '.tickets/\n' > .gitignore; echo v1 > src.txt; git add .gitignore src.txt; git commit -qm init
id="$("$TKT" create "CSV export")"; t=".tickets/$id"; f="$t/ticket.md"

# the PR: the graded commit, then the cloud's late docs; merged with a merge commit (gh pr merge --merge)
git checkout -q -b pr; echo v2 > src.txt; printf '| Date | Decision | Reason |\n' > DECISIONS.md; git add -f DECISIONS.md; git commit -qam graded; G="$(git rev-parse HEAD)"
# t-7d84: the cloud close's DECISIONS row (written after the grade, naming this ticket) is a late doc for this close too
echo row > LEARNINGS.md; printf '| 2026-11-17 | **`%s`: exports are CSV.** | x |\n' "$id" >> DECISIONS.md; git add LEARNINGS.md; git add -f DECISIONS.md
git commit -qm sweep; L="$(git rev-parse HEAD)"
git checkout -q main; git merge -q --no-ff pr -m "Merge PR #2"; M="$(git rev-parse HEAD)"

field() { awk -v k="$1" -v v="$2" '/^---$/ && ++n == 2 { print k ": " v } { print }' "$f" > "$W/fm" && mv "$W/fm" "$f"; }
field runs github; field github acme/app#1; field manual true; field cloud_status closed; field merged "$M"
printf 'evaluator-run-id: 1-1\ngraded-head: %s\npass: all met\n' "$G" > "$t/eval-report.md"
printf '# Acceptance\n\n## Criteria\n- [x] Export writes every todo\n- [ ] [manual] The file opens in a spreadsheet\n\n## Test Plan\n- [x] x\n\n## QA\n- [x] Tested locally\n' > "$t/acceptance.md"

events() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -c '"kind":"\(sprint.completed\|close.confirmed\)"' || true; }
snap() { cat "$f" "$t/acceptance.md"; events; }
refused() {   # refused <what the output names> — the close refuses, naming it, and changes nothing
  local before after rc=0 out
  before="$(snap)"; out="$("$SPRINT" complete "$id" 2>&1)" || rc=$?
  after="$(snap)"
  [[ "$rc" == 1 ]] || fail "expected a refusal ($1), got rc $rc: $out"
  assert_contains "$out" "$1"
  [[ "$before" == "$after" ]] || fail "a refusal ($1) changed the ticket, acceptance.md or the events"
}

# no test recorded yet; then an n/a-only record; then a failing one
refused "the person's test is not recorded (manual-qa.md is absent"
"$SPRINT" manual-qa "$id" --by tester --step "opened it|n/a" >/dev/null
refused "with no pass step"
"$SPRINT" manual-qa "$id" --by tester --step "opened it|fail" >/dev/null
refused "manual-qa.md is failing"
"$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null

# not a ticket id, or one this project does not hold
rc=0; out="$("$SPRINT" complete bogus 2>&1)" || rc=$?; [[ "$rc" == 1 ]] || fail "sprint complete bogus: rc $rc"; assert_contains "$out" "Usage: sprint complete [<ticket-id>]"
refused_other() { local rc=0 out; out="$("$SPRINT" complete "$1" 2>&1)" || rc=$?; [[ "$rc" == 1 ]] || fail "sprint complete $1: rc $rc: $out"; assert_contains "$out" "$2"; }
refused_other t-zz99 "no ticket.md"
# each shape it must refuse (put back after each)
cp "$f" "$W/f.ok"; cp "$t/eval-report.md" "$W/e.ok"; cp "$t/acceptance.md" "$W/a.ok"
sed -i.bak 's/^manual: true$/manual: false/' "$f"; rm -f "$f.bak";                     refused "it is not a Manual ticket"; cp "$W/f.ok" "$f"
sed -i.bak 's/^cloud_status: closed$/cloud_status: in_progress/' "$f"; rm -f "$f.bak";  refused "its cloud copy did not close"; cp "$W/f.ok" "$f"
sed -i.bak '/^merged: /d' "$f"; rm -f "$f.bak";                                         refused "it is not merged yet"; cp "$W/f.ok" "$f"
sed -i.bak 's/^status: open$/status: closed/' "$f"; rm -f "$f.bak";                     refused "its status is closed, not open"; cp "$W/f.ok" "$f"   # in_progress would make it the active sprint: the full close
printf 'evaluator-run-id: 1-1\ngraded-head: %s\nfail: not yet\n' "$G" > "$t/eval-report.md";  refused "eval-report.md has no pass: verdict line"
sed -i.bak 's/^eval_override: false$/eval_override: true/' "$f"; rm -f "$f.bak";        refused "eval-report.md has no pass: verdict line"   # an override never passes here
cp "$W/f.ok" "$f"; cp "$W/e.ok" "$t/eval-report.md"
rm "$t/eval-report.md";                                                                  refused "there is no eval-report.md"
printf 'evaluator-run-id: 1-1\npass: all met\n' > "$t/eval-report.md";                 refused "eval-report.md has no single graded-head"
printf 'evaluator-run-id: 1-1\ngraded-head: %s\ngraded-head: %s\npass: all met\n' "$G" "$L" > "$t/eval-report.md"; refused "eval-report.md has no single graded-head"
cp "$W/e.ok" "$t/eval-report.md"
rm "$t/acceptance.md";                                                                  refused "there is no acceptance.md"; cp "$W/a.ok" "$t/acceptance.md"
sed -i.bak 's/^- \[x\] Export writes every todo$/- [ ] Export writes every todo/' "$t/acceptance.md"; rm -f "$t/acceptance.md.bak"
refused "acceptance.md has unchecked items other than [manual] criteria"; cp "$W/a.ok" "$t/acceptance.md"
# a code commit after the graded head in the PR: not the graded code
git checkout -q -b pr2 "$L"; echo v3 > src.txt; git commit -qam "late code"; git checkout -q main
git merge -q --no-ff pr2 -m "Merge PR #3"; M2="$(git rev-parse HEAD)"
"$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null
sed -i.bak "s/^merged: .*/merged: $M2/" "$f"; rm -f "$f.bak";                           refused "is not the graded ${G:0:7} plus late docs only"
# a squash merge: no PR head to check
echo v4 > other.txt; git add other.txt; git commit -qm "squashed PR #4"; S="$(git rev-parse HEAD)"   # a squash merge lands on main as one commit
"$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null
sed -i.bak "s/^merged: .*/merged: $S/" "$f"; rm -f "$f.bak";                            refused "has no PR head to check (a squash or rebase merge)"
cp "$W/f.ok" "$f"
# merged: in the PR #n form (no merge commit recorded), and a merge this checkout does not hold (the test would be of older code)
sed -i.bak "s/^merged: .*/merged: PR #2/" "$f"; rm -f "$f.bak";                         refused "is not a merge commit in this repository"; cp "$W/f.ok" "$f"
git checkout -q "$G~1"; "$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null
refused "is not in this checkout's HEAD"; git checkout -q main
# a stale record: tracked code changed after the test was recorded
git reset -q --hard "$M"; "$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null
echo v5 > src.txt; git commit -qam "after the test";                                    refused "manual-qa.md is stale"
git reset -q --hard "$M"; "$SPRINT" manual-qa "$id" --by tester --step "opened it in Numbers|pass" >/dev/null

# another sprint is active: a named id that cannot take this path never closes it
other="$("$TKT" create "Other work")"; "$TKT" start "$other" >/dev/null
sed -i.bak 's/^manual: true$/manual: false/' "$f"; rm -f "$f.bak"
rc=0; out="$("$SPRINT" complete "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a named non-active id closed something: $out"
assert_contains "$out" "it is not the active sprint ($other)"
assert_grep '^status: in_progress$' ".tickets/$other/ticket.md"
cp "$W/f.ok" "$f"

# the active sprint's own id keeps the full close (its gates refuse here: no plan.md), never this path
rc=0; out="$("$SPRINT" complete "$other" 2>&1)" || rc=$?   # t-c9fb: the full close asks for the yes first
[[ "$rc" != 0 && "$out" != *"manual-after-merge"* ]] || fail "sprint complete <active id> did not take the full close: $out"
assert_contains "$out" "no close confirmation since this sprint started"
# t-dd77: a late wrapup-row holds the ticket's .docs-lock: the close waits, then exits 1 naming it; nothing ticked, closed or recorded
mkdir "$t/.docs-lock"; refused ".docs-lock"; rmdir "$t/.docs-lock"
# the close: ticks the [manual] criteria, closes the ticket, records the two events with tier manual-merged
out="$("$SPRINT" complete "$id" 2>&1)" || fail "the manual-after-merge close refused: $out"
assert_contains "$out" "Sprint completed: $id (manual-after-merge"; assert_contains "$out" "your test of the merged code here: "
assert_contains "$out" "Next: commit .tickets/$id and push"
assert_grep '^status: closed$' "$f"
assert_grep "^- \[x\] \[manual\] The file opens in a spreadsheet — manual-qa.md $(date -u +%Y-%m-%d)$" "$t/acceptance.md"
assert_eq 2 "$(events)"
assert_contains "$(event_line sprint.completed "$id")" "\"head\":\"$(git rev-parse HEAD)\""   # t-9588
[[ ! -e "$t/.docs-lock" ]] || fail "t-dd77: the manual-after-merge close left its .docs-lock"
grep -h '"kind":"close.confirmed"' "$CANON_HOME"/events/*.jsonl | grep '"tier":"manual-merged"' >/dev/null || fail "close.confirmed has no tier manual-merged"
assert_grep '^status: in_progress$' ".tickets/$other/ticket.md"   # the active sprint is untouched

# t-8990: protects Test & close in a project that tracks .tickets/ (the user's ToDo-Demo): the close is committed as
# "chore: record <id> close" and pushed, main is clean for the ticket, and no "Next: commit" line is printed.
git init -q --bare -b main "$W/o.git"; git remote add origin "$W/o.git"
sed -i.bak '/^\.tickets\/$/d' .gitignore; rm -f .gitignore.bak; git add .gitignore; git commit -qm "track tickets"
# mk <title> <n>: a tracked Manual ticket with its own PR #<n>: a graded commit, then the cloud's late docs, merged with a merge commit
mk() {
  local nid keepf="$f" g m; nid="$("$TKT" create "$1")"; f=".tickets/$nid/ticket.md"
  git checkout -q -b "pr$2"; echo "v$2" > src.txt; git commit -qam "graded$2"; g="$(git rev-parse HEAD)"; echo "row$2" >> LEARNINGS.md; git add LEARNINGS.md; git commit -qm "sweep$2"
  git checkout -q main; git merge -q --no-ff "pr$2" -m "Merge PR #$2"; m="$(git rev-parse HEAD)"
  field runs github; field github "acme/app#$2"; field manual true; field cloud_status closed; field merged "$m"; f="$keepf"
  printf 'evaluator-run-id: 1-1\ngraded-head: %s\npass: all met\n' "$g" > ".tickets/$nid/eval-report.md"; cp "$W/a.ok" ".tickets/$nid/acceptance.md"
  git add ".tickets/$nid"; git commit -qm "the ticket $nid"; git push -q origin main; printf '%s\n' "$nid"
}
id2="$(mk "CSV import" 5)"; t2=".tickets/$id2"; git branch -q -u origin/main
# closed on a feature branch: no record commit there and nothing pushed (the base is the default branch, never the checked-out one)
id3="$(mk "PDF export" 6)"; git checkout -q -b feat/mine; git commit -q --allow-empty -m "wip"
"$SPRINT" manual-qa "$id3" --waived-by tester --reason "trusted the cloud run" >/dev/null   # t-a238: the person's waiver closes it too, and says so
out="$("$SPRINT" complete "$id3" 2>&1)" || fail "t-8990: the Manual close on a feature branch refused: $out"
assert_contains "$out" "and your waiver (by tester))"
assert_contains "$out" "record: the main checkout is on feat/mine, not main"; assert_contains "$out" "Next: commit .tickets/$id3"
assert_eq "wip" "$(git log -1 --format=%s)"; git --git-dir="$W/o.git" rev-parse -q --verify refs/heads/feat/mine >/dev/null && fail "t-8990: the feature branch was pushed"
git checkout -q main; git add ".tickets/$id3"; git commit -qm "close $id3 by hand"; git push -q origin main
"$SPRINT" manual-qa "$id2" --by tester --step "imported a CSV|pass" >/dev/null
out="$("$SPRINT" complete "$id2" 2>&1)" || fail "t-8990: the tracked Manual close refused: $out"
assert_contains "$out" "record: committed"; assert_contains "$out" "and pushed main to origin"
[[ "$out" != *"Next: commit"* ]] || fail "t-8990: printed Next: commit although the close was recorded: $out"
assert_eq "chore: record $id2 close" "$(git log -1 --format=%s)"
assert_eq "$(git rev-parse HEAD)" "$(git --git-dir="$W/o.git" rev-parse main)"
assert_eq "" "$(git status --porcelain -- "$t2")"
echo "sprint-manual-merged: a tracked Manual close is recorded and pushed (t-8990)"

echo "sprint-manual-merged: ok"
