#!/usr/bin/env bash
# gate-snapshot (t-bb2d): a gate subagent is read-only by contract, so the orchestrator snapshots the repo before a dispatch and
# compares after. Live trigger: an evaluator's probe ran with the real checkout as its cwd and renamed the branch, committed junk,
# wrote files and overwrote the audit log, none of which `git status --porcelain` alone shows.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

TOOL="$ROOT/tools/gate-snapshot.sh"
[[ -x "$TOOL" ]] || fail "tools/gate-snapshot.sh is missing or not executable"

proj="$(make_project)"; scratch="$(mktemp -d)"
trap 'rm -rf "$proj" "$scratch" "${nogit:-}"' EXIT
cd "$proj"
git config user.email t@example.com; git config user.name test
mkdir -p src .claude .tickets/t-x; echo 'a' > src/app.js; echo 'k' > keep.txt; echo '{}' > .claude/subagent-runs.jsonl; echo 't' > .tickets/t-x/ticket.md
printf '.claude/\n' > .gitignore   # .tickets/ is tracked here, as in a consumer project
git add -A >/dev/null && git commit -qm base
snap="$scratch/snap"
export CANON_GATE_SCOPE_DIR="$scratch/registry"   # t-b7df: pre registers a gate scope; none of these runs ever posts one
orig="$(git branch --show-current)"   # the default branch name depends on the machine

take() { "$TOOL" pre "$snap" > "$scratch/pre.out" 2>&1; }
differs() { # <what the post must name>
  local out; out="$(run_fail "$TOOL" post "$snap")"
  assert_contains "$out" "$1"; assert_contains "$out" "STOP"
}

# nothing changed, and a read-only gate's own report under .tickets/ is not a difference
take; assert_contains "$(cat "$scratch/pre.out")" "recovery"
"$TOOL" post "$snap" >/dev/null || fail "an untouched repo must pass"
echo 'report' > .tickets/t-x/eval-report.md; echo 'edited' >> .tickets/t-x/ticket.md   # a new file and an edit of a tracked ticket file
"$TOOL" post "$snap" >/dev/null || fail "a new file and an edit under .tickets/ must be ignored"

# a read-only gate that only reads git still passes
git log --oneline -1 >/dev/null; git diff --name-only HEAD >/dev/null; git status --porcelain >/dev/null
"$TOOL" post "$snap" >/dev/null || fail "read-only git must pass"

# the incident: a probe rename the branch, committed junk, wrote files and overwrote the audit log
take
git branch -m "$orig" renamed; echo 'junk' > junk.txt; git add junk.txt; git commit -qm junk; echo '{"x":1}' > .claude/subagent-runs.jsonl
out="$(run_fail "$TOOL" post "$snap")"
assert_contains "$out" "BRANCH changed"; assert_contains "$out" "HEAD moved"; assert_contains "$out" "audit log"; assert_contains "$out" "STOP"
git branch -m renamed "$orig"; git reset -q --hard HEAD~1; echo '{}' > .claude/subagent-runs.jsonl
"$TOOL" post "$snap" >/dev/null || fail "after restoring, the repo must pass again"

# each detection on its own
take; git commit -q --allow-empty -m "empty commit"; differs "HEAD moved: "; git reset -q --hard HEAD~1
take; git branch extra; differs "refs changed"; git branch -q -D extra
take; git tag v-junk; differs "refs changed"; git tag -d v-junk >/dev/null
take; git branch -m "$orig" other; differs "BRANCH changed"; git branch -m other "$orig"
take; echo 'j' > src/new-file.js; differs "src/new-file.js"; rm src/new-file.js
take; mkdir -p deep/dir; echo 'j' > deep/dir/f.txt; differs "deep/dir/f.txt"; rm -rf deep
take; rm keep.txt; differs "keep.txt"; git checkout -q keep.txt
take; echo 'edit' >> src/app.js; differs "src/app.js"; git checkout -q src/app.js
take; echo '{"y":2}' > .claude/subagent-runs.jsonl; differs "audit log"; echo '{}' > .claude/subagent-runs.jsonl

# t-3a14: a subagent-log.sh append is reported the same with or without --model (the field changes nothing gate-snapshot sees)
take; "$ROOT/tools/subagent-log.sh" --agent-id snap1 --agent-type evaluator --tokens 5 >/dev/null; plain_out="$(run_fail "$TOOL" post "$snap")"
echo '{}' > .claude/subagent-runs.jsonl
take; "$ROOT/tools/subagent-log.sh" --agent-id snap2 --agent-type evaluator --tokens 5 --model claude-sonnet-5 >/dev/null; model_out="$(run_fail "$TOOL" post "$snap")"
assert_grep '"model":"claude-sonnet-5"}$' .claude/subagent-runs.jsonl
echo '{}' > .claude/subagent-runs.jsonl
assert_contains "$plain_out" "audit log"; assert_eq "$plain_out" "$model_out"

# a file that was already modified before the dispatch: a further edit (same porcelain line) is still seen
echo 'pre-existing edit' >> src/app.js
take; echo 'second edit' >> src/app.js; differs "uncommitted content"
git checkout -q src/app.js

# a staged change shows up too, and a history rewrite is named as one
take; echo 's' > staged.txt; git add staged.txt; differs "staged.txt"; git reset -q staged.txt; rm staged.txt
take; git commit -q --amend -m "rewritten base"; differs "HEAD moved"

# the recovery hash is printed when the tree has uncommitted work, and says so when it is clean
echo 'dirty' >> src/app.js
take; assert_contains "$(cat "$scratch/pre.out")" "recovery"; git checkout -q src/app.js

# a commit in a sibling worktree during the dispatch is not a gate's doing (refs are compared by name); a branch a gate creates still is
sib="$(mktemp -d)/sib"; git worktree add -q -b sibling "$sib"
take; ( cd "$sib"; echo c > sib.txt; git add sib.txt; git commit -qm "sibling work" )
"$TOOL" post "$snap" >/dev/null || fail "a commit in a sibling worktree must not trip the snapshot"
take; git branch gate-made; differs "refs changed"; git branch -q -D gate-made
git worktree remove --force "$sib"; git branch -q -D sibling

# t-525d (user): a Cockpit Scratch session adds a worktree on scratch/<n> (and removes it) while a gate runs: not a gate's doing. Protects the
# snapshot every reviewer, evaluator and spec-check dispatch passes through (the live t-525d evaluator close was refused for one); any other new branch still shows.
take; scr="$(dirname "$proj")/$(basename "$proj")-worktrees/scratch-1"; git worktree add -q -b scratch/1 "$scr"
"$TOOL" post "$snap" >/dev/null || fail "a scratch/<n> worktree created during a gate must not trip the snapshot"
git worktree remove --force "$scr"; rmdir "$(dirname "$scr")" 2>/dev/null; git branch -q -D scratch/1
"$TOOL" post "$snap" >/dev/null || fail "a scratch/<n> worktree removed during a gate must not trip the snapshot"
take; git branch scratchy-but-not; differs "refs changed"; git branch -q -D scratchy-but-not
take; git branch scratch/7; differs "refs changed"; git branch -q -D scratch/7   # a scratch/<n> a gate makes with no worktree still shows (security review)
take; w2="$(mktemp -d)/w"; git worktree add -q -b scratch/x "$w2"; differs "refs changed"; git worktree remove --force "$w2"; git branch -q -D scratch/x
take; w4="$(mktemp -d)/x-worktrees/scratch-9"; git worktree add -q -b scratch/9 "$w4"; differs "refs changed"; git worktree remove --force "$w4"; git branch -q -D scratch/9   # a look-alike suffix elsewhere is not the daemon's path
take; w3="$(mktemp -d)/elsewhere"; git worktree add -q -b scratch/8 "$w3"; differs "refs changed"; git worktree remove --force "$w3"; git branch -q -D scratch/8   # a gate's worktree on a scratch/<n> branch elsewhere still shows   # non-numeric is not a Scratch session's

# run from a linked worktree the audit log is the project's (the main checkout's, where subagent-log.sh writes it; .tickets/ is not tracked there)
wp="$(make_project)"; wt="$(mktemp -d)/wt"
( cd "$wp"; git config user.email t@example.com; git config user.name test
  mkdir -p .claude .tickets/t-w; echo '{}' > .claude/subagent-runs.jsonl; echo s > a.txt; printf '.claude/\n.tickets/\n' > .gitignore
  git add -A >/dev/null && git commit -qm base
  git worktree add -q -b wtb "$wt"
  cd "$wt"; "$TOOL" pre "$scratch/wsnap" >/dev/null
  echo '{"w":1}' > "$wp/.claude/subagent-runs.jsonl"
  out="$(run_fail "$TOOL" post "$scratch/wsnap")"; assert_contains "$out" "audit log" )
rm -rf "$wp" "$(dirname "$wt")"

# a consumer project tracks .tickets/ and .claude/: the gate's report is fine, an audit-log append is the one thing named (not also a tree change)
tc="$(make_project)"
( cd "$tc"; git config user.email t@example.com; git config user.name test
  mkdir -p .claude .tickets/t-y; echo '{}' > .claude/subagent-runs.jsonl; echo t > .tickets/t-y/ticket.md; echo s > a.txt
  git add -A >/dev/null && git commit -qm base
  "$TOOL" pre "$scratch/tc" >/dev/null
  echo r > .tickets/t-y/eval-report.md; echo e >> .tickets/t-y/ticket.md
  "$TOOL" post "$scratch/tc" >/dev/null || fail "tracked .tickets/ changes must be ignored"
  echo '{"a":1}' >> .claude/subagent-runs.jsonl
  out="$(run_fail "$TOOL" post "$scratch/tc")"; assert_contains "$out" "audit log"
  [[ "$out" != *"working-tree paths changed"* && "$out" != *"uncommitted content"* ]] || fail "a tracked audit log must be reported once, as the audit log: $out"
  echo '{}' > .claude/subagent-runs.jsonl; git checkout -q .claude/subagent-runs.jsonl
  "$TOOL" pre "$scratch/tc" >/dev/null; mkdir -p sub/.claude; echo j > sub/.claude/subagent-runs.jsonl
  out="$(run_fail "$TOOL" post "$scratch/tc")"; assert_contains "$out" "sub/.claude/subagent-runs.jsonl" )
rm -rf "$tc"

# a project in a subdirectory of a larger repository: its .tickets/ is excluded at any depth
mono="$(make_project)"
( cd "$mono"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/.tickets/t-z proj/.claude; echo t > proj/.tickets/t-z/ticket.md; echo s > proj/a.txt; git add -A >/dev/null && git commit -qm base
  cd proj; "$TOOL" pre "$scratch/mono" >/dev/null
  echo r > .tickets/t-z/eval-report.md; echo e >> .tickets/t-z/ticket.md
  "$TOOL" post "$scratch/mono" >/dev/null || fail "a subdirectory project's .tickets/ must be ignored"
  echo j > junk.txt; out="$(run_fail "$TOOL" post "$scratch/mono")"; assert_contains "$out" "junk.txt"
  rm junk.txt; "$TOOL" pre "$scratch/mono" >/dev/null; mkdir -p ../other/.tickets; echo j > ../other/.tickets/x
  out="$(run_fail "$TOOL" post "$scratch/mono")"; assert_contains "$out" "other/.tickets/x" )
rm -rf "$mono"

# t-8120 (Windows): `git rev-parse --show-toplevel` answers "C:/..." while `pwd -P` says "/c/...". Before t-7301 the tool built the
# project prefix by stripping one from the other, never matched, and passed the whole "/c/..." path as `:(exclude)/c/.../.tickets`,
# which git.exe rejects: "Invalid path '/c'" at every Windows sprint close. The stub models both halves on any OS: it answers
# `-C ... --show-toplevel` in Windows spelling (t-7301's stub) and, like git.exe, refuses a pathspec that is an absolute POSIX path.
win="$(make_project)"; wgit="$(mktemp -d)"; REAL_GIT="$(command -v git)"; export REAL_GIT
cat > "$wgit/git" <<'STUB'
#!/bin/sh
for a in "$@"; do
  case "$a" in ":(exclude)/"*) p="${a#:(exclude)}"; echo "fatal: Invalid path '/${p#/}': No such file or directory" >&2; exit 128 ;; esac
  if [ "$1" = -C ] && [ "$a" = --show-toplevel ]; then printf 'C:%s\n' "$("$REAL_GIT" "$@")"; exit 0; fi
done
exec "$REAL_GIT" "$@"
STUB
chmod +x "$wgit/git"
( cd "$win"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/.tickets/t-w proj/.claude; echo t > proj/.tickets/t-w/ticket.md; echo s > proj/a.txt; git add -A >/dev/null && git commit -qm base
  cd proj; export PATH="$wgit:$PATH"
  out="$("$TOOL" pre "$scratch/win" 2>&1)" || fail "pre must succeed with Windows path spellings: $out"
  assert_contains "$out" "pre recorded"
  echo r > .tickets/t-w/eval-report.md; echo e >> .tickets/t-w/ticket.md
  "$TOOL" post "$scratch/win" >/dev/null || fail "with Windows path spellings, the project's .tickets/ must be ignored"
  echo j > a.txt; out="$(run_fail "$TOOL" post "$scratch/win")"; assert_contains "$out" "proj/a.txt" )
rm -rf "$win" "$wgit"

# unmerged paths: `git stash create` prints "f: needs merge" and exits 0; that text is not a recovery hash
um="$(make_project)"
( cd "$um"; git config user.email t@example.com; git config user.name test
  echo a > f; git add f; git commit -qm base; b="$(git branch --show-current)"
  git checkout -q -b other; echo x > f; git commit -qam x; git checkout -q "$b"; echo y > f; git commit -qam y; git merge other >/dev/null 2>&1 || true
  out="$("$TOOL" pre "$scratch/um" 2>&1)"; assert_contains "$out" "not available"; [[ "$out" != *"needs merge"* ]] || fail "the stash error must not be reported as a hash: $out" )
rm -rf "$um"

# another branch (checked out nowhere) reset by a gate is a change, and so is a force-moved tag; only branches checked out in ANOTHER worktree are exempt
git commit -q --allow-empty -m "c2"; git branch side HEAD~1; git tag t1 HEAD~1
take; git branch -f side HEAD; differs "refs changed"; git branch -q -D side
take; git tag -f t1 HEAD >/dev/null; differs "refs changed"; git tag -d t1 >/dev/null

# only the project's own .tickets/ is excluded: a nested one is a path like any other
take; mkdir -p src/.tickets; echo j > src/.tickets/junk; differs "src/.tickets/junk"; rm -rf src/.tickets

# t-9527: the audit log is shared by every session, so for a ticket's snapshot (`sprint gate-done`'s post) other tickets' rows are not the
# gate's doing. Every row other sessions write comes from the real subagent-log.sh.
log=.claude/subagent-runs.jsonl; ts=.tickets/t-x/gate-snapshot.txt
: > .tickets/t-x/acceptance.md; : > .tickets/t-x/plan.md   # as every real ticket has
logrow() { "$ROOT/tools/subagent-log.sh" --agent-id "$1" --agent-type evaluator --ticket "$2" --tokens 5 >/dev/null 2>&1; }
raw() { printf '{"ts":"2026-01-01T00:00:00Z","agent_id":"%s","agent_type":"evaluator","ticket":"%s"}\n' "$1" "$2"; }
tpre() { "$TOOL" pre "$ts" >/dev/null 2>&1; }
tpass() { "$TOOL" post "$ts" >/dev/null || fail "$1"; }
tstop() { local out; out="$(run_fail "$TOOL" post "$ts")"; assert_contains "$out" "(the audit log) changed: $1"; }
reset_log() { { raw a t-a; raw mine t-x; raw b t-b; } > "$log"; tpre; }
edit() { sed "$1" "$log" > "$scratch/edit" && cp "$scratch/edit" "$log"; }

reset_log; logrow c t-c; tpass "another ticket's appended row must pass"
reset_log; logrow a t-a; tpass "another ticket's replaced row must pass"
reset_log; edit '1s/00:00:00Z/00:00:01Z/'; tpass "an in-place rewrite of another ticket's row passes (the stated limit)"
rm "$log"; tpre; logrow c t-c; tpass "a log another session creates must pass"

reset_log; raw z t-z > "$log"; tstop "a row was removed"
reset_log; : > "$log"; tstop "a row was removed"
reset_log; rm "$log"; tstop "the file is gone"
reset_log; edit '1d'; tstop "a row was removed"   # head row, below the cap
reset_log; edit '2s/00:00:00Z/00:00:01Z/'; tstop "a row for this ticket was added"
reset_log; logrow mine t-x; tstop "a row for this ticket was added"
reset_log; logrow c t-x; tstop "a row for this ticket was added"
reset_log; "$ROOT/tools/subagent-log.sh" --agent-id n --agent-type evaluator >/dev/null 2>&1; tstop "an added row does not name one ticket"
reset_log; echo '{"ts":"t","agent_id":"d","agent_type":"evaluator","ticket":"t-c","ticket":"t-x"}' >> "$log"; tstop "an added row does not name one ticket"
reset_log; echo '{"ts":"t","agent_id":"d","agent_type":"evaluator","ticket":"t-c"' >> "$log"; tstop "an added row is not well formed"
reset_log; { raw a t-a | tr -d '\n'; printf '\0junk\n'; raw mine t-x; raw b t-b; raw c t-c; } > "$log"; tstop "it holds NUL bytes"
reset_log; printf '%s' "$(cat "$log")" > "$scratch/edit"; cp "$scratch/edit" "$log"; tstop "its bytes changed but no row did"

# the same three, and a middle row, on a log holding no row of this ticket
others() { { raw a t-a; raw b t-b; raw d t-d; } > "$log"; tpre; }
others; raw z t-z > "$log"; tstop "a row was removed"
others; : > "$log"; tstop "a row was removed"
others; rm "$log"; tstop "the file is gone"
others; edit '2d'; tstop "a row was removed"

reset_log; edit '2s/"t-x"/"t-c"/'; tstop "a row was removed or edited"   # this ticket's row retagged to another ticket
reset_log; raw e "" >> "$log"; tstop "an added row does not name one ticket"
# one byte that is not UTF-8, from any session, must not break post
reset_log; printf '{"ts":"t","agent_id":"\377","agent_type":"evaluator","ticket":"t-c"}\n' >> "$log"; tpre
LC_ALL=en_US.UTF-8 "$TOOL" post "$ts" >/dev/null || fail "a non-UTF-8 byte in an unchanged log must pass"
logrow c t-c; LC_ALL=en_US.UTF-8 "$TOOL" post "$ts" >/dev/null || fail "a non-UTF-8 byte in the log must not stop an append"
# a comparison that fails is a stop, never a pass
reset_log; logrow c t-c
mkdir -p "$scratch/stub"; printf '#!/bin/sh\n[ -z "$OWN" ] || exit 2\nexec "%s" "$@"\n' "$(command -v awk)" > "$scratch/stub/awk"; chmod +x "$scratch/stub/awk"
PATH="$scratch/stub:$PATH" tstop "the row comparison failed"
# a log that cannot be read at pre records nothing (skipped where chmod cannot hide a file)
reset_log; chmod 000 "$log"
if [[ ! -r "$log" ]]; then out="$(run_fail "$TOOL" pre "$ts")"; assert_contains "$out" "could not read"; fi
chmod 644 "$log"

# at the cap every append drops the oldest row
capped() { local i; for ((i = 1; i <= ${1:-500}; i++)); do raw "r$i" t-old; done > "$log"; tpre; }
capped; logrow c t-c; logrow d t-d; assert_eq 500 "$(grep -c . "$log")"; tpass "rows pruned at the cap must pass"
capped; edit '1,2d'; raw c t-c >> "$log"; raw d t-d >> "$log"; tpass "two pruned, two added"
capped; edit '1,2d'; raw c t-c >> "$log"; tstop "a row was removed"   # below the cap
capped 502; edit '1,3d'; raw c t-c >> "$log"; tstop "more rows were dropped than added"   # a log over the cap (merged)
capped; edit '250d'; raw c t-c >> "$log"; tstop "a row was removed"   # a middle row, log still at the cap
capped; for ((i = 1; i <= 500; i++)); do raw "z$i" t-z; done > "$log"; tstop "a row was removed"   # no pre row survives

# outside a ticket folder the ticket is unknown: any change stops
take; logrow c t-c; differs "audit log"
echo '{}' > "$log"

# usage errors
run_fail "$TOOL" >/dev/null; run_fail "$TOOL" bogus "$snap" >/dev/null; run_fail "$TOOL" post "$scratch/missing-file" >/dev/null

# where git cannot be asked (no repository, or no commit yet) it warns and does not block
nogit="$(mktemp -d)"
( cd "$nogit"; out="$("$TOOL" pre "$scratch/ng" 2>&1)"; assert_contains "$out" "skipped"; out="$("$TOOL" post "$scratch/ng" 2>&1)"; assert_contains "$out" "skipped" )
nocommit="$(make_project)"
( cd "$nocommit"; out="$("$TOOL" pre "$scratch/nc" 2>&1)"; assert_contains "$out" "skipped" ); rm -rf "$nocommit"

# t-9b13: the spec check grades acceptance.md and plan.md (under .tickets/, otherwise ignored): with --role speccheck, post names an edit to
# either; its own report and an edit during another gate's run are not differences
sd="$(mktemp -d)"; mkdir -p "$sd/.tickets/t-s"; spj="$(make_project)"
( cd "$spj"; git config user.email t@example.com; git config user.name test; mkdir -p .tickets/t-s
  printf '# A\n- [ ] c\n' > .tickets/t-s/acceptance.md; printf '# P\n' > .tickets/t-s/plan.md; git add -A >/dev/null; git commit -qm base
  ss=.tickets/t-s/gate-snapshot.txt
  "$TOOL" pre "$ss" --role speccheck >/dev/null 2>&1
  echo 'report' > .tickets/t-s/spec-review.md
  "$TOOL" post "$ss" >/dev/null || fail "the spec check's own report must not count as a difference"
  "$TOOL" pre "$ss" --role speccheck >/dev/null 2>&1
  echo '- [ ] a criterion the checker added' >> .tickets/t-s/acceptance.md
  out="$(run_fail "$TOOL" post "$ss")"; assert_contains "$out" "acceptance.md or plan.md changed during the spec check"
  "$TOOL" pre "$ss" --role speccheck >/dev/null 2>&1
  echo '## Approach rewritten by the checker' >> .tickets/t-s/plan.md
  out="$(run_fail "$TOOL" post "$ss")"; assert_contains "$out" "acceptance.md or plan.md changed during the spec check"
  "$TOOL" pre "$ss" --role reviewer >/dev/null 2>&1
  echo '- [x] ticked by the person' >> .tickets/t-s/plan.md
  "$TOOL" post "$ss" >/dev/null || fail "an edit of plan.md during the reviewer must stay ignored (only the spec check grades it)" ); rm -rf "$spj" "$sd"

# t-3476: pre refuses a spec check the tier has off, as gate-prompt does, before it records anything; --asked (gate-prompt's own call)
# skips the question for the spec check alone. Protects `sprint gate-snapshot pre`.
( use_fresh_board "$scratch/board"; off="$(make_project)"; cd "$off"
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base   # pre records nothing before a first commit
  export CANON_HOME="$scratch/off-home" CANON_GATE_SCOPE_DIR="$scratch/off-reg"; unset CANON_TICKETS_DIR
  mkdir -p .tickets/t-abcd; os=.tickets/t-abcd/gate-snapshot.txt
  printf -- '---\nid: t-abcd\nstatus: in_progress\ntype: task\npriority: 1\n---\n# t\n' > .tickets/t-abcd/ticket.md
  printf '# A\n' > .tickets/t-abcd/acceptance.md
  tier() { printf '# P\n\n## Sign-off\nTier: %s\n' "$1" > .tickets/t-abcd/plan.md; }
  unrecorded() { [[ ! -e "$os" && ! -e "$os.scope" && -z "$(ls -A "$CANON_GATE_SCOPE_DIR" 2>/dev/null)" ]] || fail "t-3476: a refused pre ($1) recorded something"
    ! grep -q '"kind":"gate.started"' "$CANON_HOME"/events/*.jsonl 2>/dev/null || fail "t-3476: a refused pre ($1) logged gate.started"; }
  tier normal; out="$(run_fail "$TOOL" pre "$os" --role speccheck)"; assert_contains "$out" "Tier is normal"; assert_contains "$out" "pre refused"; unrecorded normal
  out="$(run_fail "$TOOL" pre "$os" --role evaluator --asked)"; assert_contains "$out" "pre refused"; unrecorded "evaluator --asked"
  tier high-risk; "$TOOL" pre "$os" --role speccheck >/dev/null 2>&1 || fail "t-3476: pre refused a high-risk spec check"
  [[ -f "$os" && -f "$os.scope" ]] || fail "t-3476: a high-risk spec check pre recorded nothing"
  "$TOOL" post "$os" >/dev/null || fail "t-3476: post after the high-risk pre"
  rm -rf "$off" ) || exit 1

# t-3208: a .git that git cannot read is never "no git": git_state says 2 and both modes stop; only no .git at all (or no commit) skips
brk="$(mktemp -d)"; brk="$(cd "$brk" && pwd -P)"
( mkdir -p "$brk/repo/sub" "$brk/plain" "$brk/home/proj"; cd "$brk/repo"; git init -q; git config user.email t@example.com; git config user.name test
  echo a > a; git add a; git commit -qm base; git worktree add -q "$brk/wt" -b wt
  mkdir "$brk/home/.git"
  gs() { set +e; out="$(cd "$2" && ${1:+git_broken "$1" "$brk"} bash -c 'source "$1/tools/ticket-root.sh"; git_state' _ "$ROOT" 2>&1)"; code=$?; set -e; }
  gs "" "$brk/repo"; assert_eq 0 "$code" "a repository: $out"
  gs "" "$brk/plain"; assert_eq 1 "$code" "a plain folder: $out"
  gs missing "$brk/plain"; assert_eq 1 "$code" "a plain folder with no git on PATH: $out"
  for m in dubious missing; do
    for d in "$brk/repo" "$brk/repo/sub" "$brk/wt"; do
      gs $m "$d"; assert_eq 2 "$code" "git_state $m in $d: $out"
      want="$d"; [[ "$d" != "$brk/repo/sub" ]] || want="$brk/repo"
      assert_contains "$out" "git cannot read the repository at $want"
    done
    set +e; out="$(cd "$brk/repo" && git_broken $m "$brk" "$TOOL" pre "$brk/snap" 2>&1)"; code=$?; set -e
    assert_eq 1 "$code" "pre $m: $out"; [[ "$out" != *skipped* ]] || fail "pre $m skipped: $out"
    set +e; out="$(cd "$brk/repo" && git_broken $m "$brk" "$TOOL" post "$brk/snap" 2>&1)"; code=$?; set -e
    assert_eq 1 "$code" "post $m: $out"; [[ "$out" != *skipped* ]] || fail "post $m skipped: $out"
  done
  mkdir "$brk/dangle"; ln -s "$brk/nowhere" "$brk/dangle/.git"; gs "" "$brk/dangle"; assert_eq 2 "$code" "a dangling .git link: $out"
  # a commit pre recorded that post cannot read (an orphan branch, a removed .git) stops; it is not "no git"
  for how in orphan removed; do
    cp -R "$brk/repo" "$brk/$how"; cd "$brk/$how"
    CANON_GATE_SCOPE_DIR="$brk/reg" "$TOOL" pre "$brk/$how.snap" >/dev/null 2>&1
    if [[ "$how" == orphan ]]; then git checkout -q --orphan other; else rm -rf .git; fi
    set +e; out="$(CANON_GATE_SCOPE_DIR="$brk/reg" "$TOOL" post "$brk/$how.snap" 2>&1)"; code=$?; set -e
    assert_eq 1 "$code" "post after $how: $out"; assert_contains "$out" "cannot be read now"
  done
  # a .git at home counts: git cannot read it, so a folder below is refused, not called "no git"
  set +e; out="$(cd "$brk/home/proj" && HOME="$brk/home" bash -c 'source "$1/tools/ticket-root.sh"; git_state' _ "$ROOT" 2>&1)"; code=$?; set -e
  assert_eq 2 "$code" "a .git at home: $out"
  for mode in pre post; do
    set +e; out="$(cd "$brk/plain" && git_broken missing "$brk" "$TOOL" $mode "$brk/snap2" 2>&1)"; code=$?; set -e
    assert_eq 0 "$code" "$mode in a plain folder, no git: $out"; assert_contains "$out" "skipped"
  done
  mkdir "$brk/nocommit"; cd "$brk/nocommit"; git init -q; out="$("$TOOL" post "$brk/snap3" 2>&1)"; assert_contains "$out" "skipped" )
rm -rf "$brk"

# t-8717: git that answers only partly is never "no commit": git_head_state says which, and both modes stop
gh="$(mktemp -d)"; gh="$(cd "$gh" && pwd -P)"
(
  export CANON_GATE_SCOPE_DIR="$gh/reg"
  mk() { git init -q "$1"; git -C "$1" config user.email t@example.com; git -C "$1" config user.name test; echo a > "$1/a"; git -C "$1" add a; git -C "$1" commit -qm base; }
  st() { set +e; out="$(bash -c 'source "$1/tools/ticket-root.sh"; "$2" "$3"' _ "$ROOT" "$1" "$2" 2>&1)"; code=$?; set -e; }   # <function> <dir>
  snap() { set +e; out="$(cd "$2" && "$TOOL" "$1" "$3" 2>&1)"; code=$?; set -e; }   # <mode> <dir> <file>
  stopped() { # <what>
    assert_eq 1 "$code" "$1: $out"
    [[ "$out" != *skipped* && "$out" != *"nothing to recover"* && "$out" != *"nothing changed"* ]] || fail "$1 passed: $out"
  }
  mk "$gh/ok"; st git_head_state "$gh/ok"; assert_eq 0 "$code" "a repository: $out"
  mkdir "$gh/plain"; st git_head_state "$gh/plain"; assert_eq 1 "$code" "a plain folder: $out"
  git init -q "$gh/new"; st git_head_state "$gh/new"; assert_eq 3 "$code" "git init: $out"
  for s in orphan dangling index bare badref detached; do
    mk "$gh/$s"; snap pre "$gh/$s" "$gh/$s.before"; assert_eq 0 "$code" "pre before $s: $out"
    (cd "$gh/$s" && damage_repo "$s")
    st git_head_state "$gh/$s"; assert_eq 2 "$code" "$s: $out"; assert_eq 1 "$(grep -c . <<< "$out")" "$s prints one line: $out"
    case "$s" in orphan|dangling) assert_contains "$out" "commit first, or restore HEAD" ;; esac
    snap pre "$gh/$s" "$gh/$s.after"; stopped "pre $s"; [[ ! -e "$gh/$s.after" ]] || fail "a refused pre wrote a snapshot ($s)"
    snap post "$gh/$s" "$gh/$s.before"; stopped "post $s"
  done
  # no commit means none on ANY ref: one only on a remote ref or a tag is not a new repository
  for ref in refs/remotes/origin/main refs/tags/v1; do
    d="$gh/only-${ref##*/}"; git init -q "$d"; git -C "$d" fetch -q --no-tags "$gh/ok" "HEAD:$ref"
    st git_head_state "$d"; assert_eq 2 "$code" "a commit only on $ref: $out"
    # packed, no loose ref file is left: only the walk over the refs sees the commit
    git -C "$d" pack-refs --all; st git_head_state "$d"; assert_eq 2 "$code" "a commit only on a packed $ref: $out"
  done
  # an inner .git with no HEAD: git answers for the outer repository, which is refused; real layouts are not
  mk "$gh/outer"; mk "$gh/outer/inner"; snap pre "$gh/outer/inner" "$gh/inner.before"; assert_eq 0 "$code" "$out"
  rm "$gh/outer/inner/.git/HEAD"
  st git_state "$gh/outer/inner"; assert_eq 2 "$code" "inner without HEAD: $out"; assert_contains "$out" "repository at $gh/outer/inner:"
  snap pre "$gh/outer/inner" "$gh/inner.after"; stopped "pre inner"; [[ ! -e "$gh/inner.after" ]] || fail "a refused pre wrote a snapshot (inner)"
  snap post "$gh/outer/inner" "$gh/inner.before"; stopped "post inner"
  mkdir "$gh/ok/sub"; git -C "$gh/ok" worktree add -q "$gh/wt" -b wt
  mk "$gh/super"; git -C "$gh/super" submodule --quiet add "$gh/ok" mod
  git clone -q --separate-git-dir "$gh/sep.git" "$gh/ok" "$gh/sep"
  # a linked worktree of a bare or --separate-git-dir clone: the folder project_root names is no repository
  mkdir "$gh/bare-side" "$gh/sep-side"
  git clone -q --bare "$gh/ok" "$gh/bare-side/x.git"; git -C "$gh/bare-side/x.git" worktree add -q "$gh/bare-wt" -b bare-wt
  git clone -q --separate-git-dir "$gh/sep-side/x.git" "$gh/ok" "$gh/sep2"; git -C "$gh/sep2" worktree add -q "$gh/sep-wt" -b sep-wt
  for d in ok ok/sub wt super/mod sep bare-wt sep-wt; do
    st git_state "$gh/$d"; assert_eq 0 "$code" "$d is a real layout: $out"
    snap pre "$gh/$d" "$gh/layout.snap"; assert_eq 0 "$code" "pre in $d: $out"
    snap post "$gh/$d" "$gh/layout.snap"; assert_eq 0 "$code" "post in $d: $out"
  done
  # git says nothing about a ref that points at itself, or one it may not read: neither is a new repository
  mk "$gh/selfref"; b="$(git -C "$gh/selfref" symbolic-ref HEAD)"; echo "ref: $b" > "$gh/selfref/.git/$b"
  st git_head_state "$gh/selfref"; assert_eq 2 "$code" "a ref that points at itself: $out"
  mk "$gh/noread"; chmod 000 "$gh/noread/.git/refs/heads"
  if ! ls "$gh/noread/.git/refs/heads" >/dev/null 2>&1; then st git_head_state "$gh/noread"; assert_eq 2 "$code" "unreadable refs: $out"; fi   # not root, not Windows
  chmod 755 "$gh/noread/.git/refs/heads"
  mk "$gh/tree"; tree="$(git -C "$gh/tree" rev-parse 'HEAD^{tree}')"; echo "$tree" > "$gh/tree/.git/HEAD"; st git_head_state "$gh/tree"; assert_eq 2 "$code" "HEAD names a tree: $out"
  git init -q --bare "$gh/barerepo.git"; st git_state "$gh/barerepo.git"; assert_eq 0 "$code" "a bare repository has no .git to look for: $out"
  git init -q "$gh/dangle-ref"; ln -s "$gh/nowhere" "$gh/dangle-ref/.git/refs/heads/gone"
  if [[ -L "$gh/dangle-ref/.git/refs/heads/gone" ]]; then st git_head_state "$gh/dangle-ref"; assert_eq 2 "$code" "a ref that is a dangling link: $out"; fi   # Git Bash may copy instead
  mk "$gh/loose-head"; git -C "$gh/loose-head" checkout -q --detach; git -C "$gh/loose-head" for-each-ref --format='delete %(refname)' | git -C "$gh/loose-head" update-ref --stdin
  snap pre "$gh/loose-head" "$gh/detached.snap"; assert_eq 0 "$code" "pre on a detached HEAD: $out"; snap post "$gh/loose-head" "$gh/detached.snap"; assert_eq 0 "$code" "post on a detached HEAD: $out"
  mkdir "$gh/snapdir"; snap pre "$gh/ok" "$gh/snapdir"; assert_eq 1 "$code" "a snapshot path that cannot be written: $out"; [[ "$out" != *"pre recorded"* ]] || fail "$out"
  git init -q "$gh/staged"; echo a > "$gh/staged/a"; git -C "$gh/staged" add a; st git_head_state "$gh/staged"; assert_eq 3 "$code" "staged, never committed: $out"
  (cd "$gh" && CDPATH=".:$gh" st git_head_state new && assert_eq 3 "$code" "a new repository with CDPATH set: $out")
  if git init -q --ref-format=reftable "$gh/reftable" 2>/dev/null; then st git_head_state "$gh/reftable"; assert_eq 3 "$code" "a new reftable repository: $out"; fi
  # a git call that fails inside the snapshot stops pre and leaves no file; a failed stash is not "nothing to recover"
  for a in --show-prefix list symbolic-ref "rev-parse HEAD" --binary for-each-ref status; do
    set +e; out="$(cd "$gh/ok" && git_failing "$a" "$gh" "$TOOL" pre "$gh/shim.snap" 2>&1)"; code=$?; set -e
    assert_eq 1 "$code" "pre with git $a failing: $out"; [[ ! -e "$gh/shim.snap" ]] || fail "pre wrote a snapshot with git $a failing"
  done
  set +e; out="$(cd "$gh/ok" && git_failing stash "$gh" "$TOOL" pre "$gh/stash.snap" 2>&1)"; code=$?; set -e
  assert_eq 0 "$code" "$out"; assert_contains "$out" "recovery: not available"; [[ "$out" != *"nothing to recover"* ]] || fail "$out"
  for mode in pre post; do
    for d in plain new; do snap $mode "$gh/$d" "$gh/skip.snap"; assert_eq 0 "$code" "$mode in $d: $out"; assert_contains "$out" "skipped"; done
  done
)
rm -rf "$gh"

echo "gate-snapshot: ok (clean pass, .tickets/ ignored, Windows path spellings (t-8120), commit/branch/ref/tag/untracked/deleted/edited/staged/audit-log each named, incident reproduced, sibling and linked worktrees, tracked .tickets/.claude, subdirectory project, unmerged stash, no-git warns, other tickets' audit-log rows pass and tampering stops (t-9527))"
