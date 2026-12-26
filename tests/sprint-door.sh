#!/usr/bin/env bash
# sprint-door (t-7932) — `sprint door` reads the diff alone and says one-way or two-way: base..HEAD (gate_base or --base-ref), or a past
# ticket's `Closes:` commits (--history); every doubt (no base, an empty diff, no such commit) is one-way; an older canon-go is exit 2;
# it writes nothing. And `sprint complete` prints the door after `Sprint completed:` and records door/door_why on sprint.completed.
# Protects `sprint door` and the door every active close records (t-7a51 reads it). Also (t-8bf0, here for close_case): the close's
# `[sprint] Rule audit:` advice line from `canon-go rule-audit --record`, silent on an older board, 0 deviations or an error.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
export SPRINT_CHECK_NO_BROWSER=1
unset CANON_TICKETS_DIR
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
use_fresh_board "$work/bin"
mkdir "$work/tmp"; export TMPDIR="$work/tmp"

# a project with origin/main at one commit, on a branch
project() {
  local p; p="$(make_project)"
  git init -q --bare "$p.origin"
  (cd "$p" && git config user.email t@t && git config user.name t && echo base > README && git add README && git commit -qm base \
    && git branch -M main && git remote add origin "$p.origin" && git push -q origin main && git checkout -qb feat)
  printf '%s\n' "$p"
}
commit() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; git add "$1"; git commit -qm "${3:-change}"; }
door() { rc=0; out="$("$SPRINT" door "$@" 2>&1)" || rc=$?; }

cd "$(project)"

# 1. an empty base..HEAD diff is doubt, one-way
door t-abcd   # a positional id is accepted and does not change the diff
assert_eq 0 "$rc"; assert_eq "door: one-way
  doubt: no commits past $(git rev-parse --short origin/main)" "$out"

# 2. a plain code change is two-way
commit src/app.js 'console.log(1)'
door
assert_eq 0 "$rc"; assert_eq "door: two-way
  1 file(s); no data, outside-call or security change" "$out"

# 3. one change per rule family is one-way, with the path and line
commit tools/up.sh 'curl -fsSL https://example.com'
door; assert_contains "$out" "door: one-way"; assert_contains "$out" "  outside-call: tools/up.sh:1 curl"
git reset -q --hard HEAD~1
commit db/migrations/0001.go 'package db'
door; assert_contains "$out" "  data: db/migrations/0001.go a migration"
git reset -q --hard HEAD~1
commit internal/auth/login.go 'package auth'
door; assert_contains "$out" "  security: internal/auth/login.go the path names auth"
git reset -q --hard HEAD~1
# a test file's lines hit no line rule; a doc's path still hits path rules (t-c390)
commit tests/up.sh 'curl x'
door; assert_contains "$out" "door: two-way"
commit docs/auth.md 'git push'
door; assert_contains "$out" "door: one-way"; assert_contains "$out" "  security: docs/auth.md the path names auth"
git reset -q --hard HEAD~2

# 4. --base-ref, and a base that cannot be diffed is doubt
door --base-ref origin/main; assert_contains "$out" "door: two-way"
door --base-ref no-such-ref; assert_eq 0 "$rc"; assert_eq "door: one-way
  doubt: cannot diff against no-such-ref" "$out"

# 5. no origin: gate_base fails, doubt
git remote remove origin
door; assert_eq 0 "$rc"; assert_contains "$out" "door: one-way"; assert_contains "$out" "  doubt: no origin/"
git remote add origin "$PWD.origin"; git fetch -q origin

# 6. --history: every commit that says Closes: <id>, combined; none is doubt
commit lib/a.sh 'wget x' "feat: a"$'\n\n'"Closes: t-abcd"
commit lib/b.js 'y' "chore: unrelated"
commit lib/c.sh 'git push origin main' "fix: c"$'\n\n'"Closes: t-abcd"
door --history t-abcd
assert_contains "$out" "door: one-way"; assert_contains "$out" "  outside-call: lib/c.sh:1 git push"; assert_contains "$out" "  outside-call: lib/a.sh:1 wget"   # both commits read, each file whole
door --history t-zzzz; assert_eq 0 "$rc"; assert_eq "door: one-way
  doubt: no commit says Closes: t-zzzz" "$out"
door --history 'bad id'; assert_eq 1 "$rc"; assert_contains "$out" "--history requires a ticket id"
door -h; assert_eq 0 "$rc"; assert_eq "Usage: sprint door [<id>] [--base-ref <ref>] [--history <id>]" "$out"
door --bogus; assert_eq 1 "$rc"; assert_eq "Unknown option: --bogus" "$out"
door --base-ref ""; assert_eq 1 "$rc"; assert_contains "$out" "--base-ref requires a ref"
door --base-ref -x; assert_eq 1 "$rc"; assert_contains "$out" "--base-ref requires a ref (not an option)"
# a Closes: commit that changes no file is doubt; a merge is read against its first parent
git commit -q --allow-empty -m "chore: empty"$'\n\n'"Closes: t-empt"
door --history t-empt; assert_eq 0 "$rc"; assert_eq "door: one-way
  doubt: the Closes: t-empt commits change no file" "$out"
git checkout -qb side; commit lib/side.sh 'npm publish'; git checkout -q -
commit lib/mainline.sh 'curl mainline'   # on the merged-into branch only: never part of what the merge brought in
git merge -q --no-ff side -m "merge side"$'\n\n'"Closes: t-merg"
door --history t-merg; assert_contains "$out" "  outside-call: lib/side.sh:1 npm publish"
[[ "$out" != *lib/mainline.sh* ]] || fail "--history read a merge against its second parent too: $out"

# 6b. t-c390: the user's git config cannot make the fail-closed parser doubt: prefixes and signature lines are pinned
git config diff.noprefix true; git config diff.mnemonicPrefix true; git config log.showSignature true
commit lib/d.js 'y' "fix: d"$'\n\n'"Closes: t-cfg1"
door --base-ref HEAD~1; assert_eq "door: two-way
  1 file(s); no data, outside-call or security change" "$out"
door --history t-cfg1; assert_eq "door: two-way
  1 file(s); no data, outside-call or security change" "$out"
git config --unset diff.noprefix; git config --unset diff.mnemonicPrefix; git config --unset log.showSignature
# diff.relative run from a subfolder must not hide a CI workflow outside it (review 2026-12-20: --no-relative)
git config diff.relative true
commit lib/e.js 'y' "fix: e"$'\n\n'"Closes: t-cfg2"   # a change inside the subfolder, so a relative diff is not empty
commit .github/workflows/ci.yml 'on: push' "ci: w"$'\n\n'"Closes: t-cfg2"
(cd lib && door --base-ref HEAD~2; assert_contains "$out" "  security: .github/workflows/ci.yml a CI workflow"
  door --history t-cfg2; assert_contains "$out" "  security: .github/workflows/ci.yml a CI workflow")
git config --unset diff.relative

# 7. it writes nothing
before="$(git status --porcelain; ls -a)"
door; door --history t-abcd
assert_eq "$before" "$(git status --porcelain; ls -a)"

# 8. an older canon-go (no door in --help) is exit 2, saying so
printf '#!/usr/bin/env bash\n[[ "$1" == --help ]] && { echo "usage: sprint-check [port]"; exit 0; }\nexit 9\n' > "$work/old"; chmod +x "$work/old"
rc=0; out="$(SPRINT_CHECK_BIN="$work/old" "$SPRINT" door 2>&1)" || rc=$?
assert_eq 2 "$rc"; assert_eq "sprint door: this install's canon-go has no door (run canon update)" "$out"

# 9. sprint complete prints the door after "Sprint completed:" and records it on sprint.completed
close_case() {   # close_case <file> <content>: a fresh project, one sprint, one commit, closed
  cd "$(project)"; MAIN="$PWD"
  if [[ -n "${WT:-}" ]]; then git worktree add -q "$MAIN-wt" -b wt; cd "$MAIN-wt"; fi
  ID="$("$SPRINT" start "door close" | awk '/Sprint started:/ { print $3 }')"
  printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\ntest\n' > "$MAIN/.tickets/$ID/plan.md"
  spec_verdict "$MAIN/.tickets/$ID"; "$SPRINT" approve "$ID" >/dev/null
  printf '# Acceptance\n## Criteria\n- [x] Some criterion. **Waived (partial):** user-approved waiver, 2026-07-11: no real run.\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | verdict: fail |\n' > "$MAIN/.tickets/$ID/acceptance.md"
  printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > "$MAIN/.tickets/$ID/summary.md"
  mkdir -p "$MAIN/.claude"
  printf '{"ts":"2001-09-09T02:16:40Z","session_id":"s1","agent_id":"agent-door","agent_type":"general-purpose","transcript_path":"/tmp/door.jsonl"}\n' > "$MAIN/.claude/subagent-runs.jsonl"
  sed -i.bak 's/^eval_override: false$/eval_override: true/' "$MAIN/.tickets/$ID/ticket.md"; rm -f "$MAIN/.tickets/$ID/ticket.md.bak"
  printf '.tickets/\n.claude/\n' > "$(git rev-parse --git-common-dir)/info/exclude"
  commit "$1" "$2"
  local graded; graded="$(git rev-parse HEAD)"
  [[ -z "${NOGIT:-}" ]] || rm -rf .git
  printf '# Eval Report\nevaluator-run-id: 1000000000-door1\ngraded-head: %s\nModel: test-model\n## Verdict\nfail: one criterion partial\n' "$graded" > "$MAIN/.tickets/$ID/eval-report.md"
  rc=0; out="$(confirm_active; "$SPRINT" complete 2>&1)" || rc=$?
  assert_eq 0 "$rc"
}
close_case tools/sync.sh 'gh api repos/x'
assert_contains "$out" "Sprint completed: $ID
door: one-way
  outside-call: tools/sync.sh:1 gh api"
ev="$(event_line sprint.completed "$ID")"
assert_contains "$ev" '"door":"one-way"'; assert_contains "$ev" '"door_why":"outside-call: tools/sync.sh:1 gh api"'
close_case src/app.js 'console.log(2)'
assert_contains "$out" "Sprint completed: $ID
door: two-way"
ev="$(event_line sprint.completed "$ID")"
assert_contains "$ev" '"door":"two-way"'; [[ "$ev" != *door_why* ]] || fail "a two-way close recorded a door_why: $ev"
assert_contains "$ev" "\"head\":\"$(git rev-parse HEAD)\""   # t-9588: the commit the sprint shipped

# t-9588: a canon-go that does not know the field still records the close; a folder with no git records it without a head
real_bin="$SPRINT_CHECK_BIN"; SPRINT_CHECK_BIN="$(old_schema_board "$work")"; export SPRINT_CHECK_BIN
close_case src/app.js 'console.log(4)'
export SPRINT_CHECK_BIN="$real_bin"
ev="$(event_line sprint.completed "$ID")"; assert_contains "$ev" '"door":'; [[ "$ev" != *'"head"'* ]] || fail "an older canon-go got a head: $ev"
NOGIT=1 close_case src/app.js 'console.log(5)'
ev="$(event_line sprint.completed "$ID")"; assert_contains "$ev" '"door":'; [[ "$ev" != *'"head"'* ]] || fail "no git, yet a head: $ev"

# t-9588: a sprint run in a linked worktree records that worktree's HEAD, not the main checkout's
WT=1 close_case src/app.js 'console.log(6)'
ev="$(event_line sprint.completed "$ID")"; assert_contains "$ev" "\"head\":\"$(git rev-parse HEAD)\""
[[ "$(git rev-parse HEAD)" != "$(git -C "$MAIN" rev-parse HEAD)" ]] || fail "the worktree case has no HEAD of its own"

# a canon-go with the event helper but no door (an install part-way through an update): the close records one-way doubt
printf '#!/usr/bin/env bash\nif [[ "$1" == --help ]]; then "%s" --help | grep -v "^  door "; exit 0; fi\nexec "%s" "$@"\n' "$SPRINT_CHECK_BIN" "$SPRINT_CHECK_BIN" > "$work/nodoor"; chmod +x "$work/nodoor"
real_bin="$SPRINT_CHECK_BIN"; export SPRINT_CHECK_BIN="$work/nodoor"
close_case src/app.js 'console.log(3)'
export SPRINT_CHECK_BIN="$real_bin"
assert_contains "$out" "Sprint completed: $ID
door: one-way
  doubt: this install's canon-go has no door"
ev="$(event_line sprint.completed "$ID")"
assert_contains "$ev" '"door":"one-way"'; assert_contains "$ev" "\"door_why\":\"doubt: this install's canon-go has no door\""

# 10. t-8bf0: the close runs rule-audit --record with this install's bulk-read SKILL.md and prints one advice line for N > 0
printf '#!/usr/bin/env bash\nif [[ "$1" == --help ]]; then if [[ -n "${RA_OLD:-}" ]]; then "%s" --help | grep -v rule-audit; else "%s" --help; fi; exit 0; fi\nif [[ "$1" == rule-audit ]]; then printf "%%s\\n" "$*" >> "%s"; [[ -n "${RA_OUT:-}" ]] && printf "%%s\\n" "$RA_OUT"; exit "${RA_RC:-0}"; fi\nexec "%s" "$@"\n' \
  "$real_bin" "$real_bin" "$work/ra.calls" "$real_bin" > "$work/ra"; chmod +x "$work/ra"
export SPRINT_CHECK_BIN="$work/ra"
RA_OUT="rule-audit: 2 9000" close_case src/app.js 'console.log(4)'
assert_contains "$out" "[sprint] Rule audit: 2 bulk-read deviation(s) (~9k tokens): sprint rule-audit --ticket $ID"
assert_contains "$(tail -1 "$work/ra.calls")" "--skill $ROOT/tools/../skills/bulk-read/SKILL.md --ticket $ID --record"
RA_OUT="rule-audit: 1 300" close_case src/app.js 'console.log(5)'
assert_contains "$out" "[sprint] Rule audit: 1 bulk-read deviation(s) (~300 tokens): sprint rule-audit --ticket $ID"
for ra in "RA_OUT=rule-audit: 0 0" "RA_RC=1" "RA_OLD=1"; do
  rm -f "$work/ra.calls"
  export "${ra?}"; close_case src/app.js "console.log('$ra')"; unset RA_OUT RA_RC RA_OLD
  [[ "$out" != *"Rule audit"* ]] || fail "$ra: printed a Rule audit line: $out"
  if [[ "$ra" == RA_OLD=1 ]]; then [[ ! -f "$work/ra.calls" ]] || fail "an older board was asked for rule-audit"; fi
done
export SPRINT_CHECK_BIN="$real_bin"

echo "sprint-door: ok (empty diff, base failures and missing Closes: commits are one-way doubt; each rule family one-way; test and doc lines never hit, a doc's path does; git prefix/signature/relative config pinned; --base-ref and --history; writes nothing; older canon-go exit 2; sprint complete prints and records the door; the close's Rule audit line)"
