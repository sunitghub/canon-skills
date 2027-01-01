#!/usr/bin/env bash
# sprint-stale-report — split from tests/sprint.sh (t-1941: it alone set the wall of every tools/sprint pre-commit run). `sprint complete`
# refuses an evaluator report graded at another commit (t-1b74), except canon's own .gitignore/.gitattributes setup lines (t-52f0).
# Prod path: the close's stale-report gate (_gate_eval_report's graded-head check) on every sprint complete.

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
CANON_HOME="$(mktemp -d)"; export CANON_HOME   # t-280d: it counts close.confirmed events; scripts/test.sh shares one log across parallel suites (t-1941: the split raced here)
use_fresh_board "$(mktemp -d)"   # t-f182: sprint complete's event goes through the board binary

# t-1b74: a stale evaluator report. The report records the commit it graded (graded-head:), and `sprint complete` refuses when a
# tracked file outside the late-doc/artifact allow-list differs from that commit; honest path easy, a forgotten re-grade loud.
fr_project="$(make_project)"
(
  cd "$fr_project"
  git config user.email t@example.com; git config user.name test
  mkdir -p .claude src dist tools
  echo 'a' > src/app.js; echo '# L' > LEARNINGS.md; echo 'z' > dist/a.zip; echo 'x' > tools/cockpit-daemon-win.exe
  git add -A >/dev/null && git commit -qm base
  now="$(date +%s)"; stamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fr_ticket() { # starts a sprint with every doc valid except the report; sets fid
    local out; out="$("$SPRINT" start "stale eval $1")"
    fid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
    printf '# Plan\n## Sign-off\n- [x] Plan approved\n## Approach\ntest\n' > ".tickets/$fid/plan.md"; pin_plan ".tickets/$fid/plan.md"
    printf '# Acceptance\n## Criteria\n- [x] item\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > ".tickets/$fid/acceptance.md"
    printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > ".tickets/$fid/summary.md"
    printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$stamp" > .claude/subagent-runs.jsonl
  }
  fr_report() { # <graded-head value>...: a passing report that records each value as a graded-head line
    { printf '# Eval Report\nevaluator-run-id: %s\n' "$now-7000"; local g; for g in "$@"; do printf 'graded-head: %s\n' "$g"; done
      printf 'Model: test-model\n## Verdict\npass: all criteria met\n'; } > ".tickets/$fid/eval-report.md"
  }
  fr_complete() { confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1; }   # not Claude Code: the transcript check fails open, the rest still runs
  head0="$(git rev-parse HEAD)"

  fr_ticket missing; fr_report
  # a report without the line, two different values, and a value that is not a commit are each refused
  sed -i.bak '/^graded-head:/d' ".tickets/$fid/eval-report.md" && rm -f ".tickets/$fid/eval-report.md.bak"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "missing graded-head"; assert_gate_notice "$out" eval-report.md evaluator
  fr_report "$head0" "0000000000000000000000000000000000000001"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "more than one graded-head"; assert_gate_notice "$out" eval-report.md evaluator
  fr_report "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "is not a commit"; assert_gate_notice "$out" eval-report.md evaluator

  # a code commit after grading is stale, and eval_override does not bypass it
  fr_report "$head0"
  echo 'b' >> src/app.js; git add src/app.js; git commit -qm "code after grading"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"
  assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "src/app.js"; assert_contains "$out" "re-dispatch a fresh evaluator"
  assert_contains "$(event_line gate.rejected "$fid")" '"reason":"graded_head_stale"'
  assert_gate_notice "$out" eval-report.md evaluator
  sed -i.bak 's/^eval_override: false/eval_override: true/' ".tickets/$fid/ticket.md" && rm -f ".tickets/$fid/ticket.md.bak"
  printf '\nwaived 2026-01-01 test\n' >> ".tickets/$fid/acceptance.md"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"
  head1="$(git rev-parse HEAD)"

  # re-graded at the new HEAD: only late docs, hook-built artifacts and untracked files differ afterwards, which is allowed
  "$TKT" close "$fid" --no-sprint >/dev/null
  fr_ticket late; fr_report "$head1"
  echo '| row |' >> LEARNINGS.md; git add LEARNINGS.md; git commit -qm "learnings"
  echo 'narrative' > HANDOFF.md; echo '| d |' > DECISIONS.md; echo '| a |' > DECISIONS-archive.md   # t-2a95: the close's own docs (MERGE_SAFE_CLOSE_ALT)
  git add -f HANDOFF.md DECISIONS.md DECISIONS-archive.md; git commit -qm "close docs"
  mkdir -p docs; echo n > docs/HANDOFF.md; git add docs/HANDOFF.md; git commit -qm "a nested HANDOFF.md"   # not the close's doc: refused
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "docs/HANDOFF.md"
  git reset -q --hard HEAD~1
  echo 'zz' > dist/a.zip; git add dist; git commit -qm "hook artifacts"
  echo 'scratch' > untracked-scratch.txt
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # a tracked exe changed after grading is stale now: no hook commits those any more (t-9383)
  fr_ticket exe; fr_report "$(git rev-parse HEAD)"
  echo 'changed' > tools/cockpit-daemon-win.exe; git add tools; git commit -qm "exe changed"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tools/cockpit-daemon-win.exe"
  git reset -q --hard HEAD~1
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # an uncommitted edit to a tracked code file is stale too
  fr_ticket dirty; fr_report "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git checkout -q src/app.js
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # t-8d28: the advisory skill-eval gate appends a TRACKED skills/<name>/evals/history.jsonl line, so it must run and be committed before
  # the evaluator grades (complete.md step 1): a line committed after grading is stale; one committed before it is not.
  mkdir -p skills/alpha/evals; echo '{"evals":[]}' > skills/alpha/evals/evals.json; : > skills/alpha/evals/history.jsonl
  git add skills >/dev/null; git commit -qm "skill with evals"
  fr_ticket hist; fr_report "$(git rev-parse HEAD)"
  echo '{"date":"2026-10-09","model":"m","pass":1,"total":2}' >> skills/alpha/evals/history.jsonl; git add skills; git commit -qm "history after grading"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"
  assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "skills/alpha/evals/history.jsonl"
  fr_report "$(git rev-parse HEAD)"   # graded after the line was committed
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # t-7301: on Windows `git rev-parse --show-toplevel` spells the repo "C:/..." while the shell's `pwd -P` says "/tmp/...". The
  # gate compared the two, never matched, built a bogus pathspec and passed every stale edit (failed open). A git stub that
  # rewrites only the `git -C <project> rev-parse --show-toplevel` answer (the compared one; a C:/ root would not exist off Windows) reproduces the mismatch on any OS; the refusal must hold under it.
  wgit="$(mktemp -d)"; REAL_GIT="$(command -v git)"; export REAL_GIT
  cat > "$wgit/git" <<'STUB'
#!/bin/sh
for a in "$@"; do
  if [ "$1" = -C ] && [ "$a" = --show-toplevel ]; then printf 'C:%s\n' "$("$REAL_GIT" "$@")"; exit 0; fi
done
exec "$REAL_GIT" "$@"
STUB
  chmod +x "$wgit/git"
  fr_ticket winpath; fr_report "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js
  out="$(confirm_active; run_fail env -u CLAUDECODE PATH="$wgit:$PATH" "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git checkout -q src/app.js
  assert_contains "$(PATH="$wgit:$PATH" fr_complete)" "Sprint completed: $fid"
  rm -rf "$wgit"; unset REAL_GIT

  # graded-head must be a full hex commit sha: an abbreviation or a ref name is refused (HEAD would hide committed changes)
  # t-2dc4: and says so, never "not a commit" (a short hash resolves in git; ToDo-Demo t-6x4z reran the evaluator on that message)
  fr_ticket refs; fr_report "$(git rev-parse --short HEAD)"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "is not a full commit hash: record the 40-character output of \`git rev-parse HEAD\`"
  [[ "$out" != *"is not a commit in this repository"* ]] || fail "a short graded-head must not read as 'not a commit in this repository': $out"
  fr_report "HEAD"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "graded-head 'HEAD' is not a full commit hash"

  # a tracked .tickets/ (consumer projects), AGENTS.md and any CLAUDE.md are written after grading by complete.md steps 6-7: allowed
  fr_report "$(git rev-parse HEAD)"
  mkdir -p docs; echo 'c' > AGENTS.md; echo 'c' > CLAUDE.md; echo 'c' > docs/CLAUDE.md
  git add -f -A .tickets AGENTS.md CLAUDE.md docs/CLAUDE.md; git commit -qm "ticket docs and convention files"
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # t-836a (C4): a squash or rebase merge leaves the graded commit outside HEAD's history. `sprint complete` gains no ancestor rule
  # (eval-report check has it: tests/sprint-gate-done.sh 9j), so a sibling commit with the same tree still closes
  fr_ticket sibling; fr_report "$(git commit-tree 'HEAD^{tree}' -p HEAD -m sibling)"
  assert_contains "$(fr_complete)" "Sprint completed: $fid"

  # a rename counts through its old path; a non-ASCII code path is named verbatim; a long change list still gets the full message
  fr_ticket rename; fr_report "$(git rev-parse HEAD)"
  git mv src/app.js dist/app.js; git commit -qm "move code into dist"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "src/app.js"
  git mv dist/app.js src/app.js; git commit -qm "move it back"
  fr_report "$(git rev-parse HEAD)"; printf 'q\n' > "é.js"; git add "é.js"; git commit -qm "non-ascii code"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "é.js"
  fr_report "$(git rev-parse HEAD)"; mkdir -p many
  for i in $(seq 1 500); do : > "many/file-$(printf '%0150d' "$i").js"; done
  git add many; git commit -qm "many files"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "500 file(s)"
)
rm -rf "$fr_project"

# t-1b74, t-9383: the post-commit hook commits no artifacts any more, so the allow-list must not exempt any (a change to a tracked exe after grading is stale)
grep -q 'ARTIFACT_PATHS' "$ROOT/scripts/install-hooks.sh" && fail "scripts/install-hooks.sh must not list hook artifacts any more (t-9383)"
[ "$(sed 's/\\//g' "$ROOT/tools/sprint" | grep -cE 'win\.exe')" -eq 0 ] || fail "tools/sprint's late-path list still exempts a Windows exe, which no hook commits any more"

# t-1b74: shared fixture for the repository-shape cases below
fr_gate_docs() { # <ticket dir> <jsonl file> <run-id> <graded-head>
  local t="$1"
  printf '# Plan\n## Sign-off\n- [x] Plan approved\n## Approach\ntest\n' > "$t/plan.md"; pin_plan "$t/plan.md"
  printf '# Acceptance\n## Criteria\n- [x] item\n## Test Plan\n- [x] npm test\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > ""$t/acceptance.md""
  printf '# Summary\n| Item | Status |\n|---|---|\n| done | delivered |\n' > "$t/summary.md"
  printf '{"ts":"%s","session_id":"s1","agent_id":"x","agent_type":"evaluator","transcript_path":""}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$2"
  printf '# Eval Report\nevaluator-run-id: %s\ngraded-head: %s\nModel: test-model\n## Verdict\npass: all criteria met\n' "$3" "$4" > "$t/eval-report.md"
}

# t-3208: with git broken and .git there, sprint complete and eval-report check refuse on a normal and on a trivial ticket (the
# trivial one reaches only the close's own stamp gate), and a Manual ticket's record is not read as fresh
gb_project="$(make_project)"; gb_scratch="$(mktemp -d)"
(
  cd "$gb_project"; here="$(pwd -P)"
  git config user.email t@example.com; git config user.name test
  mkdir -p src; echo a > src/app.js; printf '.tickets/\n.claude/\n' > .gitignore; git add -A >/dev/null && git commit -qm base
  for tier in normal trivial manual; do
    gid="$("$SPRINT" start "broken git $tier" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$gid"
    mkdir -p .claude; fr_gate_docs "$t" .claude/subagent-runs.jsonl "$(date +%s)-7000" "$(git rev-parse HEAD)"
    [[ "$tier" != trivial ]] || { printf '# Plan\n## Sign-off\nTier: trivial | Risk: x\n\n- [x] Plan approved\n## Approach\ntest\n' > "$t/plan.md"; pin_plan "$t/plan.md"; }
    if [[ "$tier" == manual ]]; then "$TKT" manual "$gid" on >/dev/null; "$SPRINT" manual-qa "$gid" --step "it works|pass" >/dev/null; fi
    confirm_active
    for m in dubious missing; do
      set +e; out="$(git_broken $m "$gb_scratch" env -u CLAUDECODE "$SPRINT" complete 2>&1)"; code=$?; set -e
      [[ "$code" != 0 ]] || fail "complete passed a $tier ticket with git $m: $out"
      # with no git on PATH, a canon install that is a git checkout refuses first at its own integrity gate (it needs git too)
      if [[ "$m" == dubious ]]; then
        assert_contains "$out" "git cannot read the repository at $here" "complete $tier $m: $out"
        [[ "$tier" != manual ]] || assert_contains "$out" "manual-qa.md is bad" "complete manual $m: $out"
      fi
      assert_contains "$(cat "$t/ticket.md")" "status: in_progress"
      if [[ "$tier" == normal ]]; then
        set +e; out="$(git_broken $m "$gb_scratch" env -u CLAUDECODE "$SPRINT" eval-report check "$gid" 2>&1)"; code=$?; set -e
        [[ "$code" != 0 ]] || fail "eval-report check passed with git $m: $out"
        assert_contains "$out" "git cannot be read here"
      fi
    done
    "$TKT" close "$gid" --no-sprint >/dev/null
  done
)
rm -rf "$gb_project" "$gb_scratch"

# t-8717: the same three tickets where git answers only partly (a file changed after grading), and in the two folders that keep closing
hs_project=""; hs_ticket() { # <tier>: a fresh project with a graded, confirmed ticket; sets hs_project, gid and t; leaves the cwd in it
  hs_project="$(make_project)"; cd "$hs_project"
  git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo a > src/app.js; printf '.tickets/\n.claude/\n' > .gitignore
  [[ "${2:-}" == nocommit || "${2:-}" == plain ]] || { git add -A && git commit -qm base; }
  [[ "${2:-}" != plain ]] || rm -rf .git
  gid="$("$SPRINT" start "partial git $1" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$gid"
  fr_gate_docs "$t" .claude/subagent-runs.jsonl "$(date +%s)-7000" "$(git rev-parse -q --verify HEAD 2>/dev/null || echo none)"
  [[ "$1" != trivial ]] || { printf '# Plan\n## Sign-off\nTier: trivial | Risk: x\n\n- [x] Plan approved\n## Approach\ntest\n' > "$t/plan.md"; pin_plan "$t/plan.md"; }
  if [[ "$1" == manual ]]; then "$TKT" manual "$gid" on >/dev/null; "$SPRINT" manual-qa "$gid" --step "it works|pass" >/dev/null; fi
  confirm_active
}
hs_run() { set +e; out="$(env -u CLAUDECODE "$@" 2>&1)"; code=$?; set -e; }
(
  for s in orphan dangling index bare; do
    for tier in normal trivial manual; do
      hs_ticket "$tier"; echo changed >> src/app.js; damage_repo "$s"
      hs_run "$SPRINT" eval-report check "$gid"
      [[ "$code" != 0 && "$out" != *"eval-report check: ok"* ]] || fail "eval-report check passed ($s $tier): $out"
      hs_run "$SPRINT" complete
      [[ "$code" != 0 ]] || fail "complete passed ($s $tier): $out"
      assert_contains "$(cat "$t/ticket.md")" "status: in_progress"
      [[ "$tier" != manual ]] || assert_contains "$out" "manual-qa.md is bad" "$s: $out"
      cd /; rm -rf "$hs_project"
    done
  done
  # HEAD reads but the diff against the recorded commit fails (its tree is gone): a refusal with git's error, never "no change"
  for tier in normal manual; do
    hs_ticket "$tier"; tree="$(git rev-parse 'HEAD^{tree}')"
    echo changed >> src/app.js; git commit -qam later; rm -f ".git/objects/${tree:0:2}/${tree:2}"
    if [[ "$tier" == normal ]]; then
      hs_run "$SPRINT" eval-report check "$gid"
      [[ "$code" != 0 ]] || fail "eval-report check passed with a failing diff: $out"
      assert_contains "$out" "git diff failed"; grep -qE '(fatal|error):' <<< "$out" || fail "git's error is missing: $out"
    else
      hs_run "$SPRINT" complete; [[ "$code" != 0 ]] || fail "$out"; assert_contains "$out" "manual-qa.md is bad: git diff failed"
      grep -qE 'manual-qa.md is bad: git diff failed.*(fatal|error):' <<< "$out" || fail "git's error is missing: $out"
    fi
    cd /; rm -rf "$hs_project"
  done
  # the same failure for a project in a subfolder, whose diff is its own call
  sf="$(make_project)"; cd "$sf"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/src proj/.claude proj/.tickets; echo a > proj/src/app.js; printf '.tickets/\n.claude/\n' > .gitignore; git add -A; git commit -qm base
  cd proj; sfid="$("$SPRINT" start "subtree failing diff" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sfid" .claude/subagent-runs.jsonl "$(date +%s)-7000" "$(git rev-parse HEAD)"; confirm_active
  tree="$(git rev-parse 'HEAD^{tree}')"; echo changed >> src/app.js; git commit -qam later; rm -f "$sf/.git/objects/${tree:0:2}/${tree:2}"
  hs_run "$SPRINT" eval-report check "$sfid"; [[ "$code" != 0 ]] || fail "eval-report check passed with a failing subfolder diff: $out"
  assert_contains "$out" "git diff failed"
  cd /; rm -rf "$sf"
  for s in plain nocommit; do
    for tier in normal trivial manual; do
      hs_ticket "$tier" "$s"
      hs_run "$SPRINT" eval-report check "$gid"; assert_eq 0 "$code" "eval-report check ($s $tier): $out"
      hs_run "$SPRINT" complete; assert_eq 0 "$code" "complete ($s $tier): $out"
      assert_contains "$(cat "$t/ticket.md")" "status: closed"
      cd /; rm -rf "$hs_project"
    done
  done
)

# t-1b74: a sprint run from a linked worktree is graded against the worktree's own commits, not the main checkout's working tree
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b wtb "$wt_dir"
  cd "$wt_dir"; echo 'b' >> src/app.js; git add src/app.js; git commit -qm "work done in the worktree"
  out="$("$SPRINT" start "worktree stale eval")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs "$wt_main/.tickets/$wid" "$wt_main/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  # t-8f48, t-2906: a close in a linked worktree names the next step, Check & merge.
  assert_contains "$out" "Next: Check & merge on the board's card (or tkt merge $wid)"
  # t-ba62: the record lives in the main checkout here (no .tickets/ in the worktree), so nothing in this worktree is flagged
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "warned about the main checkout's files: $out"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-8f48: a tkt land worktree (branch land/<id>) ends with `tkt land --finish`, so its close does not name worktree-reset
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b land/t-0000 "$wt_dir"
  cd "$wt_dir"; echo 'b' >> src/app.js; git add src/app.js; git commit -qm "work done in the land worktree"
  out="$("$SPRINT" start "land worktree close")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs "$wt_main/.tickets/$wid" "$wt_main/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  [[ "$out" != *"tkt worktree-reset"* ]] || fail "a close in a land/ worktree named tkt worktree-reset"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-ba62: a project that tracks .tickets/ (the t-1bd9 rehearsal's shape): sprint start in the worktree makes DECISIONS.md and HANDOFF.md
# there, untracked, and the close names each one (prod path: sprint complete in a worktree, whose untracked record made
# tkt worktree-reset refuse); a tracked or ignored one is not named, and the close still succeeds.
wt_main="$(make_project)"; wt_dir="$(mktemp -d)/wt"
(
  cd "$wt_main"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude .tickets; echo 'a' > src/app.js; : > .tickets/.keep; git add -A >/dev/null && git commit -qm base
  git worktree add -q -b wtt "$wt_dir"
  cd "$wt_dir"; mkdir -p .claude
  out="$("$SPRINT" start "tracked tickets worktree")"; wid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  [[ -f "$wt_dir/DECISIONS.md" && -f "$wt_dir/HANDOFF.md" ]] || fail "fixture: sprint start did not make the record in the worktree"
  echo 'b' >> src/app.js; git add src/app.js ".tickets/$wid"; git commit -qm "work done in the worktree"
  fr_gate_docs "$wt_dir/.tickets/$wid" "$wt_dir/.claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid"
  assert_contains "$out" "warning: DECISIONS.md is untracked in this worktree"
  assert_contains "$out" "warning: HANDOFF.md is untracked in this worktree"
  [[ "$out" != *"LEARNINGS.md is untracked"* ]] || fail "warned about a LEARNINGS.md that does not exist"
  # tracked and ignored: no warning
  out="$("$SPRINT" start "tracked tickets worktree 2")"; wid2="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  git add DECISIONS.md HANDOFF.md ".tickets/$wid" ".tickets/$wid2"; git commit -qm "the record"
  echo 'x' > LEARNINGS.md; echo 'LEARNINGS.md' >> "$(git rev-parse --git-common-dir)/info/exclude"
  fr_gate_docs "$wt_dir/.tickets/$wid2" "$wt_dir/.claude/subagent-runs.jsonl" "$(date +%s)-7001" "$(git rev-parse HEAD)"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $wid2"
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "warned about a tracked or ignored record: $out"
)
rm -rf "$wt_main" "$(dirname "$wt_dir")"

# t-1b74: a project that is a subdirectory of a larger repository is graded on its own subtree only
sub_top="$(make_project)"
(
  cd "$sub_top"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/src other proj/.tickets proj/.claude; echo 'a' > proj/src/app.js; echo 'a' > other/x.js; git add -A >/dev/null && git commit -qm base
  cd proj
  out="$("$SPRINT" start "subtree stale eval")"; sid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  echo 'b' >> ../other/x.js; git add ../other/x.js; git commit -qm "outside the project"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)"; assert_contains "$out" "Sprint completed: $sid"
  [[ "$out" != *"tkt worktree-reset"* ]] || fail "a close in the main checkout named tkt worktree-reset"   # t-8f48
  [[ "$out" != *"is untracked in this worktree"* ]] || fail "the main checkout's close warned about an untracked record"   # t-ba62
  out="$("$SPRINT" start "subtree stale eval 2")"; sid2="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid2" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  echo 'c' >> src/app.js; git add src/app.js; git commit -qm "inside the project"
  out="$(confirm_active; run_fail env -u CLAUDECODE "$SPRINT" complete)"; assert_contains "$out" "tracked files changed after the evaluator graded"; assert_contains "$out" "src/app.js"
)
rm -rf "$sub_top"

# t-1b74: a folder without git has nothing to compare, so the gate is skipped and a report without graded-head closes
ng_dir="$(mktemp -d)"
(
  cd "$ng_dir"; mkdir -p .claude
  out="$("$SPRINT" start "no git stale eval")"; nid="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$nid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "ignored"
  sed -i.bak '/^graded-head:/d' ".tickets/$nid/eval-report.md" && rm -f ".tickets/$nid/eval-report.md.bak"
  assert_contains "$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" "Sprint completed: $nid"
)
rm -rf "$ng_dir"

# t-52f0: registering skills edits the project's tracked .gitignore (and .gitattributes) and leaves it uncommitted, so a fresh project's
# first close was refused as stale. Exactly canon's own setup lines may differ from graded-head; anything else in those files still refuses.
# The canon edits come from the real writers (tools/skills/project.sh, prompts.sh), never from a copied list.
canon_setup() { # <project dir> [mirror|worktree]: what skills registration (default), a project with its own .claude/agents (mirror),
  # or a new Cockpit worktree (worktree, the real link_worktree) does to the project's .gitignore and .gitattributes
  ( SKILLS_ROOT="$ROOT"; source "$ROOT/tools/skills/lib.sh"; source "$ROOT/tools/skills/project.sh"; source "$ROOT/tools/skills/prompts.sh"
    case "${2:-}" in
      mirror) _ensure_mirror_gitignored "$1" ;;
      worktree) link_worktree "$1" ;;
      *) _ensure_mirror_gitignored "$1"; _ensure_agents_link_gitignored "$1"; ensure_gitattributes "$1" ;;
    esac ) >/dev/null
}
cg_project="$(make_project)"
(
  cd "$cg_project"; git config user.email t@example.com; git config user.name test
  mkdir -p src .claude; echo 'a' > src/app.js; printf 'node_modules/\n' > .gitignore; printf '*.png binary\n' > .gitattributes
  git add -A >/dev/null && git commit -qm base
  cg_start() { # <title>: a sprint whose report grades the current HEAD; sets cid
    cid="$("$SPRINT" start "canon setup $1" | awk '/Sprint started:/ { print $3 }')"
    fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  }
  cg_refuses() { # <file> <case>: the close is refused and names <file>
    local out rc=0; out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || rc=$?
    [[ $rc -ne 0 && "$out" == *"tracked files changed after the evaluator graded"*"$1"* ]] || fail "t-52f0 case '$2' was not refused naming $1: $out"
  }
  cg_refused() { cg_refuses "$@"; git checkout -q -- "$1"; }   # ... and the edit is then undone
  cg_closes() { # <case>
    local out; out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true
    [[ "$out" == *"Sprint completed: $cid"* ]] || fail "t-52f0 case '$1' did not close: $out"
  }

  # canon's lines, uncommitted: the reported case. The replay's scratch repo is gone afterwards, refused or not (TMPDIR pinned and empty)
  cg_tmp="$(mktemp -d)"
  cg_start uncommitted; canon_setup "$PWD"
  [[ "$(git status --porcelain -- .gitignore .gitattributes)" == *" M .gitattributes"*" M .gitignore"* ]] || fail "fixture: registration should leave both files modified: $(git status --porcelain)"
  echo 'secret.js' >> .gitignore; TMPDIR="$cg_tmp" cg_refuses .gitignore "canon lines plus another line, TMPDIR pinned"
  [ -z "$(ls -A "$cg_tmp")" ] || fail "t-52f0: a refused close left its scratch repo in TMPDIR: $(ls -A "$cg_tmp")"
  sed -i.bak '/^secret\.js$/d' .gitignore && rm -f .gitignore.bak
  TMPDIR="$cg_tmp" cg_closes "canon lines, uncommitted"
  [ -z "$(ls -A "$cg_tmp")" ] || fail "t-52f0: a passing close left its scratch repo in TMPDIR: $(ls -A "$cg_tmp")"
  rm -rf "$cg_tmp"
  # committed after grading, the same
  git add .gitignore .gitattributes; git commit -qm "canon setup"; git reset -q --hard HEAD~1
  cg_start committed; canon_setup "$PWD"; git add .gitignore .gitattributes; git commit -qm "canon setup"
  cg_closes "canon lines, committed after grading"
  git reset -q --hard HEAD~1

  # t-ae3b: Windows git (core.autocrlf=true) with a project .gitignore that is LF-only: the replayed old file comes back CRLF, canon's own
  # lines must still pass, and a real extra line must still refuse with the reason printed
  git config core.autocrlf true
  cg_start autocrlf-lf; canon_setup "$PWD"
  cg_closes "autocrlf=true, LF-only .gitignore, canon lines uncommitted"
  git reset -q --hard HEAD; git checkout -q -- . ; git config core.autocrlf true
  cg_start autocrlf-extra; canon_setup "$PWD"; echo 'secret.js' >> .gitignore
  cg_refuses .gitignore "autocrlf=true plus another line"
  [[ "$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" == *"differs from canon's own setup edit"*"secret.js"* ]] || fail "t-ae3b: a refused .gitignore did not say how it differs"
  git checkout -q -- .gitignore .gitattributes; cg_closes "autocrlf extra line undone"
  # a carriage return inside a line is not a line ending: it still refuses (the guard strips only a trailing one)
  cg_start autocrlf-midcr; canon_setup "$PWD"; sed -i.bak 's#^/\.agents/skills$#/.agents/sk\rills#' .gitignore && rm -f .gitignore.bak
  cg_refuses .gitignore "a carriage return inside a canon line"
  git checkout -q -- .gitignore .gitattributes; cg_closes "mid-line carriage return undone"; git config --unset core.autocrlf

  # any other line beside canon's, or instead of them, is refused, in either file
  cg_start refusals
  canon_setup "$PWD"; echo 'secret.js' >> .gitignore; cg_refused .gitignore "canon lines plus another line"; git checkout -q -- .gitattributes
  echo 'secret.js' >> .gitignore; cg_refused .gitignore "another line only"
  sed -i.bak '/node_modules/d' .gitignore && rm -f .gitignore.bak; cg_refused .gitignore "a user line removed"
  printf '/.claude/skills\nnode_modules/\nnode_modules/\n' > .gitignore; cg_refused .gitignore "a user line repeated"   # a user line repeated is not canon's
  git rm -q .gitignore; cg_refuses .gitignore "file deleted"; git reset -q HEAD .gitignore; git checkout -q -- .gitignore
  canon_setup "$PWD"; echo '*.js -diff' >> .gitattributes; cg_refused .gitattributes "attributes block plus another line"; git checkout -q -- .gitignore
  # only one line may come back verbatim (the newline fix): lines moved around are a change
  printf 'node_modules/\na\nb\nc\nd\n' > .gitignore; git add .gitignore; git commit -qm "more ignores"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf 'node_modules/\nb\na\nd\nc\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "lines moved twice"
  # a graded copy git cannot give (cat-file fails, or answers nothing) refuses rather than passing canon's lines unread
  cg_git="$(mktemp -d)"; REAL_GIT="$(command -v git)"; export REAL_GIT
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = --filters ] && { "$REAL_GIT" "$@"; exit 1; }; done\nexec "$REAL_GIT" "$@"\n' > "$cg_git/git"; chmod +x "$cg_git/git"
  canon_setup "$PWD"; PATH="$cg_git:$PATH" cg_refuses .gitignore "git cat-file fails"
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = --filters ] && exit 0; done\nexec "$REAL_GIT" "$@"\n' > "$cg_git/git"
  PATH="$cg_git:$PATH" cg_refuses .gitignore "git cat-file answers nothing"
  git checkout -q -- .gitignore .gitattributes; rm -rf "$cg_git"; unset REAL_GIT
  if [[ "$(git config core.filemode)" == true ]]; then   # Git for Windows sets it false and sees no mode change at all
    chmod +x .gitignore; cg_refuses .gitignore "mode change"; chmod -x .gitignore
  fi
  # a nested .gitignore is not the project's own: canon never writes one, so its lines there are a change
  mkdir -p sub; printf 'x\n' > sub/.gitignore; git add sub; git commit -qm "nested ignore"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '/.claude/skills\n' >> sub/.gitignore; cg_refused sub/.gitignore "nested .gitignore"
  cg_closes "nested .gitignore committed before grading"

  # the older directory-only lines replaced in place, a last line without a newline, and a CRLF .gitattributes
  printf 'node_modules/\n/.claude/skills/\n/.agents/skills/\n' > .gitignore; printf 'dist' > .gitattributes
  git add .gitignore .gitattributes; git commit -qm "old canon lines, no final newline"
  cg_start oldlines; canon_setup "$PWD"
  [[ "$(cat .gitignore)" == *$'/.claude/skills\n'* && "$(cat .gitignore)" != *'skills/'* ]] || fail "fixture: the old lines should be replaced: $(cat .gitignore)"
  cg_closes "old slash lines replaced, attributes without final newline"
  printf 'dist' > .gitignore; printf '*.png binary\r\n' > .gitattributes; git add .gitignore .gitattributes; git commit -qm "crlf attributes"
  cg_start crlf; canon_setup "$PWD"
  grep -q $'eol=lf\r$' .gitattributes || fail "fixture: the canon block should follow the file's CRLF"
  cg_closes "ignore without final newline, CRLF attributes"

  # break-it (t-52f0): order decides both files, so one moved line is a change; the newline fix pairs only the last line
  printf '*.log\n!important.log\n' > .gitignore; printf '*.png binary\n*.png diff\n' > .gitattributes
  git add .gitignore .gitattributes; git commit -qm "order matters"
  cg_start breakit
  printf '!important.log\n*.log\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "one line moved, beside a canon line"
  printf '*.png diff\n*.png binary\n' > .gitattributes; cg_refused .gitattributes "attributes line moved"
  # the old directory line may go only when its replacement is there
  printf '*.log\n!important.log\n/.claude/skills/\n' > .gitignore; git add .gitignore; git commit -qm "old canon line"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '*.log\n!important.log\n' > .gitignore; cg_refused .gitignore "old canon line dropped, nothing in its place"
  # canon writes its block whole, and never over a *.sh rule the project already has
  printf '*.png binary\n*.png diff\n*.sh text eol=lf\n' > .gitattributes; cg_refused .gitattributes "a lone canon rule line"
  printf '*.sh binary\n' > .gitattributes; git add .gitattributes; git commit -qm "own sh rule"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  printf '*.sh binary\n# canon:gitattributes:BEGIN\n# Shell scripts stay LF: bash can'"'"'t run CRLF, and Git for Windows checks out CRLF by default.\n*.sh text eol=lf\n# canon:gitattributes:END\n' > .gitattributes
  cg_refused .gitattributes "canon block over the project's own *.sh rule"
  cg_closes "break-it refusals restored"
  # canon's edit still passes under diff.interHunkContext, and on an attributes file that ends in a bare CR
  printf '/.claude/skills/\nnode_modules\n' > .gitignore; git add .gitignore; git commit -qm "old line"; git config diff.interHunkContext 1
  cg_start hunkctx; canon_setup "$PWD"; git checkout -q -- .gitattributes
  cg_closes "canon edit with diff.interHunkContext set"
  git config --unset diff.interHunkContext; git add .gitignore; git commit -qm "canon lines"
  printf '*.txt text\r' > .gitattributes; git add .gitattributes; git commit -qm "bare CR"
  cg_start barecr; canon_setup "$PWD"
  cg_closes "canon block on attributes ending in a bare CR"

  # break-it pass 2: canon's edit is replayed, so where a line goes and every CR count
  printf 'a\n/.claude/skills\n!/.claude/skills\n' > .gitignore
  printf '* -text\n' > .gitattributes; git add .gitignore .gitattributes; git commit -qm "negated mirror, own text rule"
  cg_start pass2
  printf 'a\n/.claude/skills\n!/.claude/skills\n/.claude/skills\n' > .gitignore; cg_refused .gitignore "canon line re-added after its negation"
  printf '# canon:gitattributes:BEGIN\n# Shell scripts stay LF: bash can'"'"'t run CRLF, and Git for Windows checks out CRLF by default.\n*.sh text eol=lf\n# canon:gitattributes:END\n* -text\n' > .gitattributes
  cg_refused .gitattributes "canon block inserted above the project's rules"
  printf 'a\nfoo' > .gitignore; git add .gitignore; git commit -qm "no final newline"
  fr_gate_docs ".tickets/$cid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  canon_setup "$PWD"; git checkout -q -- .gitattributes; perl -pi -e 's/^foo$/foo\r\r/' .gitignore   # canon's edit, plus two CRs
  [[ "$(od -c .gitignore)" == *'f   o   o  \r  \r  \n'* ]] || fail "fixture: expected foo<CR><CR> in .gitignore: $(od -c .gitignore)"
  cg_refused .gitignore "extra CRs on a line beside canon's edit"
  canon_setup "$PWD"; git checkout -q -- .gitattributes; mv .gitignore sneaky; ln -s sneaky .gitignore   # canon's exact bytes, behind a link
  cg_refuses .gitignore "symlinked .gitignore"; rm .gitignore sneaky; git checkout -q -- .gitignore
  cg_closes "pass 2 refusals restored"
  # the writers' own CR handling, an attributes rule that makes the diff binary, and a CRLF checkout (core.autocrlf, Git for Windows)
  printf '*.sh\r\r\n.gitignore -diff\n' > .gitattributes; git add .gitattributes; git commit -qm "odd attributes"
  cg_start oddattr; canon_setup "$PWD"
  cg_closes "canon edit beside a '*.sh<CR><CR>' line and a binary-diff .gitignore"
  git add .gitignore .gitattributes; git commit -qm "canon lines"
  printf 'node_modules/\n' > .gitignore; git add .gitignore; git commit -qm "plain ignore"
  git config core.autocrlf true; rm .gitignore; git checkout -q -- .gitignore
  [[ "$(od -c .gitignore)" == *'\r'* ]] || fail "fixture: core.autocrlf should check .gitignore out CRLF"
  cg_start autocrlf; canon_setup "$PWD"
  cg_closes "canon lines appended to a CRLF checkout"
  git config --unset core.autocrlf; rm .gitignore; git checkout -q -- .gitignore   # back to the LF checkout
  # a project with its own .claude/agents folder gets only the mirror lines; a new worktree gets the agents line first
  cg_start mirroronly; canon_setup "$PWD" mirror
  cg_closes "mirror lines only"
  git checkout -q -- .gitignore
  cg_start wtorder; canon_setup "$PWD" worktree
  [[ "$(cat .gitignore)" == *$'/.claude/agents\n/.claude/skills'* ]] || fail "fixture: link_worktree should add the agents line before the mirror lines: $(cat .gitignore)"
  cg_closes "worktree order (agents, then mirror)"
  git checkout -q -- .gitignore
)
rm -rf "$cg_project"

# t-52f0: a project inside a larger repository: its own .gitignore (proj/.gitignore from the repository root) is allowed the same lines
cs_top="$(make_project)"
(
  cd "$cs_top"; git config user.email t@example.com; git config user.name test
  mkdir -p proj/src proj/.claude proj/.tickets; echo 'a' > proj/src/app.js; printf 'x\n' > proj/.gitignore; printf 'y\n' > .gitignore
  git add -A >/dev/null && git commit -qm base
  cd proj
  sid="$("$SPRINT" start "subtree canon setup" | awk '/Sprint started:/ { print $3 }')"
  fr_gate_docs ".tickets/$sid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  canon_setup "$PWD"
  # t-749b: the graded-head gate allows proj/.gitignore's canon lines; the full-suite stamp cannot be taken beside them (evidence.sh
  # exempts only the repo root's setup edits), so this close stops at the stamp gate, past the graded-head one
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true
  [[ "$out" != *"tracked files changed after the evaluator graded"* ]] || fail "t-52f0 case 'subtree project' refused the canon lines: $out"
  assert_contains "$out" "missed: test-stamp"
)
rm -rf "$cs_top"

# t-52f0 end to end, the user's path: a fresh project with a tracked .gitignore, registered through the real skills.sh add, closes its first sprint
e2e_dir="$(mktemp -d)"
(
  mkdir -p "$e2e_dir/home" "$e2e_dir/tmp" "$e2e_dir/proj"; touch "$e2e_dir/home/.zshrc"
  export HOME="$e2e_dir/home" CANON_HOME="$e2e_dir/home/.canon" XDG_CONFIG_HOME="$e2e_dir/home/.config" TMPDIR="$e2e_dir/tmp" SHELL=/bin/zsh SKILLS_SH_NO_TTY=1
  cd "$e2e_dir/proj"; git init -q; git config user.email t@example.com; git config user.name test
  printf 'node_modules/\n' > .gitignore; echo 'a' > app.js; git add .gitignore app.js; git commit -qm base
  echo wip > wip.txt   # t-6a0f: a dirty tree, so the registration leaves its .gitignore edit uncommitted (this case is that state)
  "$SKILLS" add sprint "$e2e_dir/proj" >/dev/null 2>&1 || fail "skills.sh add sprint failed in the fixture"
  rm -f wip.txt
  [[ "$(git status --porcelain -- .gitignore)" == " M .gitignore" ]] || fail "fixture: skills.sh add should leave .gitignore modified: $(git status --porcelain)"
  # t-323f: the seed's Economy tier turns the light check on, and with it confirm-close refuses an uncommitted tree (tests/sprint-light.sh); this case
  # is t-52f0's (canon's own .gitignore edit, uncommitted, never blocks the close), so it runs with the light check off
  printf 'light-check: off\n' >> canon-config/pipeline.yaml
  eid="$("$SPRINT" start "first close after setup" | awk '/Sprint started:/ { print $3 }')"
  mkdir -p .claude; fr_gate_docs ".tickets/$eid" ".claude/subagent-runs.jsonl" "$(date +%s)-7000" "$(git rev-parse HEAD)"
  # t-84b1: the Economy tier turns code-simplifier off, and the close shows a removed gate like any other
  printf '| code-simplifier | skipped | removed in this project'"'"'s pipeline |\n' >> ".tickets/$eid/acceptance.md"; printf 'Pipeline: removed code-simplifier (canon-config/pipeline.yaml)\n' >> ".tickets/$eid/summary.md"
  out="$(confirm_active; env -u CLAUDECODE "$SPRINT" complete 2>&1)" || true; [[ "$out" == *"Sprint completed: $eid"* ]] || fail "t-52f0 case 'real skills.sh add' did not close: $out"
)
rm -rf "$e2e_dir"
