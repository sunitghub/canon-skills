#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
# t-acfa: skills.sh add registers each project in $HOME/.config/canon/projects; a scratch HOME keeps these scratch projects out of the
# user's real registry (which uninstall walks and edits). Every commit below passes its own identity, so no global git config is needed.
scratch_home="$(mktemp -d)"; HOME="$scratch_home"; export HOME

# ── Fresh install ────────────────────────────────────────────────────────────
project="$(make_project)"
trap 'rm -rf "$project" "$scratch_home"' EXIT

"$SKILLS" add sprint "$project" >/dev/null

hook="$project/.git/hooks/pre-commit"
assert_file_exists "$hook"
assert_grep "canon-managed-pre-commit-hook" "$hook"
[[ -x "$hook" ]] || fail "expected pre-commit hook to be executable"

# ── Idempotent re-install ────────────────────────────────────────────────────
before_sum="$(cksum "$hook")"
"$SKILLS" add sprint "$project" >/dev/null
after_sum="$(cksum "$hook")"
assert_eq "$before_sum" "$after_sum"

# ── Conflict with a pre-existing non-canon hook ─────────────────────────────
conflict_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$scratch_home"' EXIT
mkdir -p "$conflict_project/.git/hooks"
cat > "$conflict_project/.git/hooks/pre-commit" <<'EOF'
#!/usr/bin/env bash
echo "user's own hook"
EOF
chmod +x "$conflict_project/.git/hooks/pre-commit"

set +e
output="$("$SKILLS" add sprint "$conflict_project" 2>&1)"
set -e
assert_contains "$output" "already exists and is not canon-managed"
assert_contains "$(cat "$conflict_project/.git/hooks/pre-commit")" "user's own hook"

# ── Behavior: blocks a direct ticket-close edit ─────────────────────────────
behavior_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$scratch_home"' EXIT
"$SKILLS" add sprint "$behavior_project" >/dev/null

(
  cd "$behavior_project"
  mkdir -p .tickets/t-test1
  cat > .tickets/t-test1/ticket.md <<'EOF'
---
id: t-test1
status: open
---
# test
EOF
  git add .tickets/t-test1/ticket.md
  git -c user.email=t@t.com -c user.name=t commit -m "add ticket" -q

  sed -i.bak 's/status: open/status: closed/' .tickets/t-test1/ticket.md
  rm -f .tickets/t-test1/ticket.md.bak
  git add .tickets/t-test1/ticket.md
)

set +e
block_output="$(cd "$behavior_project" && git -c user.email=t@t.com -c user.name=t commit -m "sneaky close" 2>&1)"
block_rc=$?
set -e
[[ "$block_rc" -ne 0 ]] || fail "expected commit to be blocked"
assert_contains "$block_output" "BLOCKED — ticket closed by direct file edit"

# ── Behavior: does NOT block a never-before-committed ticket closed by sprint complete ──
(
  cd "$behavior_project"
  # Clean up t-test1's still-staged edit left behind by the blocked commit above —
  # a failed pre-commit hook does not unstage the index.
  git reset -q HEAD -- .tickets/t-test1/ticket.md
  git checkout -q -- .tickets/t-test1/ticket.md
  mkdir -p .tickets/t-test2
  cat > .tickets/t-test2/ticket.md <<'EOF'
---
id: t-test2
status: closed
---
# test2
EOF
  git add .tickets/t-test2/ticket.md
)

set +e
firstcommit_output="$(cd "$behavior_project" && git -c user.email=t@t.com -c user.name=t commit -m "close via sprint complete" 2>&1)"
firstcommit_rc=$?
set -e
[[ "$firstcommit_rc" -eq 0 ]] || fail "expected first-ever commit of an already-closed ticket to succeed: $firstcommit_output"
[[ "$firstcommit_output" != *"BLOCKED"* ]] || fail "expected no BLOCKED message for a never-before-committed ticket: $firstcommit_output"

# ── Behavior: does NOT block a legit CLI close of a PREVIOUSLY-COMMITTED ticket (t-dec8) ──
# The interim-commit workflow: a ticket is committed once as in_progress, then closed via the
# CLI. `tkt close` co-adds a `closed:` marker line, which the hook uses to allow the close —
# the case the old "never-committed only" exemption could not distinguish from a hand-edit.
(
  cd "$behavior_project"
  mkdir -p .tickets/t-test3
  cat > .tickets/t-test3/ticket.md <<'EOF'
---
id: t-test3
status: in_progress
---
# test3
EOF
  git add .tickets/t-test3/ticket.md
  git -c user.email=t@t.com -c user.name=t commit -m "interim commit (in_progress)" -q
  "$TKT" close t-test3 --no-sprint >/dev/null   # real CLI close → adds `closed:` marker
  grep -qE "^closed: " .tickets/t-test3/ticket.md || fail "expected tkt close to add a closed: marker"
  git add .tickets/t-test3/ticket.md
)

set +e
cliclose_output="$(cd "$behavior_project" && git -c user.email=t@t.com -c user.name=t commit -m "close via CLI" 2>&1)"
cliclose_rc=$?
set -e
[[ "$cliclose_rc" -eq 0 ]] || fail "expected CLI close of a previously-committed ticket to succeed: $cliclose_output"
[[ "$cliclose_output" != *"BLOCKED"* ]] || fail "expected no BLOCKED for a marker-bearing CLI close: $cliclose_output"

# ── Behavior: STILL blocks a hand-edit close of a previously-committed ticket (t-dec8 fail-open guard) ──
# Same interim-commit shape, but the close is a bare hand-edit (no `closed:` marker) — must block,
# proving previously-committed tickets are not blanket-exempted.
(
  cd "$behavior_project"
  mkdir -p .tickets/t-test4
  cat > .tickets/t-test4/ticket.md <<'EOF'
---
id: t-test4
status: in_progress
---
# test4
EOF
  git add .tickets/t-test4/ticket.md
  git -c user.email=t@t.com -c user.name=t commit -m "interim commit t-test4" -q
  sed -i.bak 's/status: in_progress/status: closed/' .tickets/t-test4/ticket.md
  rm -f .tickets/t-test4/ticket.md.bak
  git add .tickets/t-test4/ticket.md
)

set +e
handclose_output="$(cd "$behavior_project" && git -c user.email=t@t.com -c user.name=t commit -m "hand-edit close" 2>&1)"
handclose_rc=$?
set -e
[[ "$handclose_rc" -ne 0 ]] || fail "expected hand-edit close of a previously-committed ticket to be blocked"
assert_contains "$handclose_output" "BLOCKED — ticket closed by direct file edit"

# ── Behavior: the suite does not inherit git's hook environment (t-ce0b) ────
# git exports GIT_DIR / GIT_INDEX_FILE / GIT_PREFIX into a hook (absolute paths in a linked worktree). A suite that runs `git init`,
# `config` or `commit` in a temp dir then acts on the REAL repo: live, one commit flipped core.bare, made a branch and a worktree and
# committed the staged files as "init". The fixture suite below does exactly that and records the variables it sees; the commit is
# made from a linked worktree (where the leak is worst), with GIT_WORK_TREE exported by the caller so all four variables are checked.
leak_root="$(mktemp -d)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$scratch_home"' EXIT
leak_host="$leak_root/host"
leak_wt="$leak_root/wt"
leak_out="$leak_root/env-seen.txt"
mkdir -p "$leak_host/scripts"
git -C "$leak_host" init -q
cat > "$leak_host/scripts/test.sh" <<'EOF'
#!/usr/bin/env bash
env | grep -E '^GIT_(DIR|INDEX_FILE|WORK_TREE|PREFIX|AUTHOR_NAME|AUTHOR_EMAIL|AUTHOR_DATE)=' > "$LEAK_OUT" || true
t="$(mktemp -d)" && cd "$t" || exit 1
trap 'cd / && rm -rf "$t"' EXIT
git init -q
git config core.bare true
git -c user.email=x@x -c user.name=x commit -q --allow-empty -m leak-init
git branch leak-branch
exit 0
EOF
chmod +x "$leak_host/scripts/test.sh"
printf 'one\n' > "$leak_host/f.txt"
mkdir -p "$leak_host/.tickets/t-leak1"
printf -- '---\nid: t-leak1\nstatus: in_progress\n---\n# leak1\n' > "$leak_host/.tickets/t-leak1/ticket.md"
git -C "$leak_host" add scripts f.txt .tickets
git -C "$leak_host" -c user.email=t@t.com -c user.name=t commit -q -m base
"$SKILLS" add sprint "$leak_host" >/dev/null
git -C "$leak_host" worktree add -q -b leak-wt "$leak_wt"
git -C "$leak_host" branch --list > "$leak_root/branches-before.txt"

# leak_commit <message> <git commit args...>: change f.txt, commit it from the linked worktree through the hook, and prove the
# fixture suite ran, saw none of the four variables, and left the host repo as it was.
leak_n=0
leak_commit() {
  local msg="$1"; shift
  leak_n=$((leak_n + 1))
  rm -f "$leak_out"
  printf 'v%s\n' "$leak_n" > "$leak_wt/f.txt"
  [[ "${1:-}" == "-a" || "${1:-}" == "--amend" ]] || git -C "$leak_wt" add f.txt
  set +e
  leak_output="$(cd "$leak_wt" && LEAK_OUT="$leak_out" GIT_WORK_TREE="$leak_wt" git -c user.email=t@t.com -c user.name=t commit "$@" -m "$msg" 2>&1)"
  leak_rc=$?
  set -e
  [[ "$leak_rc" -eq 0 ]] || fail "expected the commit ($*) through the hook to succeed: $leak_output"
  assert_contains "$leak_output" "Tests passed"
  [[ -f "$leak_out" ]] || fail "expected the fixture suite to run from the hook ($*)"
  assert_eq "" "$(cat "$leak_out")"
  assert_eq "false" "$(git -C "$leak_host" config --get core.bare)"
  assert_eq "$(cat "$leak_root/branches-before.txt")" "$(git -C "$leak_host" branch --list)"
  assert_eq "$msg" "$(git -C "$leak_wt" log -1 --format=%s)"
  assert_eq "2" "$(git -C "$leak_host" worktree list | wc -l | tr -d ' ')"
}
leak_commit "real commit"
leak_commit "commit -a" -a
leak_commit "pathspec commit" f.txt
leak_commit "amended commit" --amend

# The hook's own checks keep the commit's index: `commit -a` stages into a temporary index, which only a hook still holding
# GIT_INDEX_FILE can see, so a hand-edit close made that way must still block.
sed -i.bak 's/status: in_progress/status: closed/' "$leak_wt/.tickets/t-leak1/ticket.md"
rm -f "$leak_wt/.tickets/t-leak1/ticket.md.bak"
set +e
leak_block="$(cd "$leak_wt" && git -c user.email=t@t.com -c user.name=t commit -a -m "sneaky close" 2>&1)"
leak_block_rc=$?
set -e
[[ "$leak_block_rc" -ne 0 ]] || fail "expected commit -a with a hand-edit close to be blocked"
assert_contains "$leak_block" "BLOCKED — ticket closed by direct file edit"

# ── Records-only commits skip the suite (t-7db9) ────────────────────────────
# Prod path: canon's installed pre-commit hook (scripts/pre-commit-hook-template.sh) in every project, and so tkt merge-pr's record commit.
# The fixture suite always fails: a commit that runs it is blocked, one that skips it says so and goes through.
rec_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$scratch_home"' EXIT
mkdir -p "$rec_project/scripts" "$rec_project/.tickets/t-rec1"
printf '#!/usr/bin/env bash
echo "suite ran"
echo "test failed"
exit 1
' > "$rec_project/scripts/test.sh"; chmod +x "$rec_project/scripts/test.sh"
printf 'echo hi\n' > "$rec_project/tool.sh"; printf 'n\n' > "$rec_project/.tickets/t-rec1/notes.md"
git -C "$rec_project" add scripts tool.sh .tickets; git -C "$rec_project" -c user.email=t@t -c user.name=t commit -q -m base
"$SKILLS" add sprint "$rec_project" >/dev/null
rec_commit() {   # rec_commit <msg> <paths...>: stage the paths, commit through the hook; sets rec_rc and rec_out
  local msg="$1"; shift
  git -C "$rec_project" add -A -- "$@"
  set +e; rec_out="$(cd "$rec_project" && git -c user.email=t@t -c user.name=t commit -m "$msg" 2>&1)"; rec_rc=$?; set -e
}
printf 'more\n' >> "$rec_project/.tickets/t-rec1/notes.md"; rec_commit "ticket notes" .tickets
assert_eq 0 "$rec_rc"; assert_contains "$rec_out" "Records only (.tickets/, HANDOFF, LEARNINGS, DECISIONS): test suite skipped."
[[ "$rec_out" != *"suite ran"* ]] || fail "t-7db9: the suite ran for a .tickets-only commit"
for f in HANDOFF.md LEARNINGS.md LEARNINGS-archive.md DECISIONS.md DECISIONS-archive.md; do printf 'x\n' > "$rec_project/$f"; done
rec_commit "docs records" HANDOFF.md LEARNINGS.md LEARNINGS-archive.md DECISIONS.md DECISIONS-archive.md
assert_eq 0 "$rec_rc"; assert_contains "$rec_out" "test suite skipped"
mkdir -p "$rec_project/docs"; printf 'x\n' > "$rec_project/docs/HANDOFF.md"; rec_commit "a HANDOFF.md not at the root" docs/HANDOFF.md
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: a docs/HANDOFF.md commit skipped the suite (records are root-level only)"; assert_contains "$rec_out" "suite ran"
git -C "$rec_project" reset -q; rm -rf "$rec_project/docs"
mkdir -p "$rec_project/.ticketsx"; printf 'x\n' > "$rec_project/.ticketsx/y"; rec_commit "a sibling of .tickets/" .ticketsx   # t-ab7e: the evaluator's surviving `.tickets*` mutant
[[ "$rec_rc" -ne 0 ]] || fail "t-ab7e: a .ticketsx/ commit skipped the suite (only .tickets/ itself is records)"; assert_contains "$rec_out" "suite ran"
git -C "$rec_project" reset -q; rm -rf "$rec_project/.ticketsx"
set +e; rec_out="$(cd "$rec_project" && git -c user.email=t@t -c user.name=t commit --allow-empty -m "empty" 2>&1)"; rec_rc=$?; set -e
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: an empty commit skipped the suite"; assert_contains "$rec_out" "suite ran"   # nothing staged keeps the suite
printf 'echo bye\n' >> "$rec_project/tool.sh"; rec_commit "code" tool.sh
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: a code commit skipped a failing suite"; assert_contains "$rec_out" "BLOCKED — test suite failed"
printf 'y\n' >> "$rec_project/.tickets/t-rec1/notes.md"; rec_commit "code and records" tool.sh .tickets
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: code staged with records skipped the suite"; assert_contains "$rec_out" "suite ran"
git -C "$rec_project" reset -q; git -C "$rec_project" checkout -q -- tool.sh .tickets
git -C "$rec_project" mv tool.sh .tickets/t-rec1/tool.sh
set +e; rec_out="$(cd "$rec_project" && git -c user.email=t@t -c user.name=t commit -m "move code into a ticket" 2>&1)"; rec_rc=$?; set -e
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: a git mv of code into .tickets/ skipped the suite (rename detection)"; assert_contains "$rec_out" "suite ran"
git -C "$rec_project" reset -q --hard
rec_key="AKIA""ABCDEFGHIJKLMNOP"; printf 'key = %s\n' "$rec_key" > "$rec_project/.tickets/t-rec1/leak.md"; rec_commit "secret in a ticket" .tickets
[[ "$rec_rc" -ne 0 ]] || fail "t-7db9: a records-only commit skipped the secret scan"; assert_contains "$rec_out" "aws-access-key"
git -C "$rec_project" reset -q; rm -f "$rec_project/.tickets/t-rec1/leak.md"
printf '# Claude\nRun wrapup before commits.\n' > "$rec_project/CLAUDE.md"; git -C "$rec_project" add CLAUDE.md
git -C "$rec_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "wrapup registered"
printf 'z\n' >> "$rec_project/.tickets/t-rec1/notes.md"; rec_commit "after a skip" .tickets
assert_eq 0 "$rec_rc"; assert_contains "$rec_out" "test suite skipped"; assert_contains "$rec_out" "Run /wrapup"   # the reminder still runs after a skip

# ── Covering suites (t-2912) ─────────────────────────────────────────────────
# Prod path: every `git commit` in a project with tests/suite-map.txt runs only the suites tools/covering-suites.sh picks. The
# fixture runner lists three suites and records the arguments it was run with; a full run is a run with no arguments.
cov_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$cov_project" "$scratch_home"' EXIT
mkdir -p "$cov_project/scripts" "$cov_project/tests" "$cov_project/docs" "$cov_project/src"
cat > "$cov_project/scripts/test.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--list" ]]; then printf '%s\n' tests/a.sh tests/b.sh tests/c.sh; exit 0; fi
printf 'args:[%s]\n' "$*" >> "$RUNS_LOG"   # absolute: a full run goes to a clean copy (t-e398)
pwd -P >> "$RUNS_LOG.pwd"
[[ "${PC_FAIL:-}" != 1 ]] || { echo "FAIL: fixture"; exit "${PC_CODE:-1}"; }
exit 0
EOF
chmod +x "$cov_project/scripts/test.sh"
printf 'docs/guide.md\n' > "$cov_project/tests/a.sh"; : > "$cov_project/tests/b.sh"; : > "$cov_project/tests/c.sh"
printf 'docs/*.md @named tests/c.sh\n' > "$cov_project/tests/suite-map.txt"
printf 'g\n' > "$cov_project/docs/guide.md"; printf 'x\n' > "$cov_project/src/app.sh"
printf 'runs.log\n' > "$cov_project/.gitignore"
git -C "$cov_project" add -A; git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m base
"$SKILLS" add sprint "$cov_project" >/dev/null
cov_commit() {   # cov_commit <msg> <paths...>: change and stage the paths, commit through the hook; sets cov_rc, cov_out, cov_runs
  local msg="$1" f; shift
  for f in "$@"; do printf 'more\n' >> "$cov_project/$f"; done
  git -C "$cov_project" add -- "$@"; rm -f "$cov_project/runs.log"
  set +e; cov_out="$(cd "$cov_project" && RUNS_LOG="$cov_project/runs.log" git -c user.email=t@t -c user.name=t commit -m "$msg" 2>&1)"; cov_rc=$?; set -e
  cov_runs="$(cat "$cov_project/runs.log" 2>/dev/null || true)"
}
# (a) a mapped path: exactly the selected suites (@named picks a.sh, the row adds c.sh, b.sh names nothing), each with its path.
cov_commit "mapped doc" docs/guide.md
assert_eq 0 "$cov_rc"; assert_eq "args:[--only tests/a.sh --only tests/c.sh]" "$cov_runs"
assert_contains "$cov_out" "[pre-commit] Covering suites (tests/suite-map.txt): 2 of 3"
assert_contains "$cov_out" "tests/a.sh  <- docs/guide.md"; assert_contains "$cov_out" "tests/c.sh  <- docs/guide.md"
[[ "$cov_out" =~ \[pre-commit\]\ Tests\ passed\ \([0-9]+s\)\. ]] || fail "t-2912: no seconds on the scoped pass line: $cov_out"
# (b) one unmapped path beside a mapped one: the full suite, and the path that forced it is named (never a silent skip).
cov_commit "mixed" docs/guide.md src/app.sh
assert_eq 0 "$cov_rc"; assert_eq "args:[]" "$cov_runs"
assert_contains "$cov_out" "[pre-commit] Full suite:"; assert_contains "$cov_out" "src/app.sh: no row in tests/suite-map.txt"
[[ "$cov_out" =~ \[pre-commit\]\ Tests\ passed\ \([0-9]+s\)\. ]] || fail "t-2912: no seconds on the full pass line: $cov_out"
# (e) a path its row maps but no suite names (@named finds nothing), beside a covered one: the full suite, the path named.
printf 'docs/*.md @named\n' > "$cov_project/tests/suite-map.txt"; git -C "$cov_project" add tests/suite-map.txt
git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "named-only row"
cov_commit "unnamed doc" docs/guide.md docs/other.md
assert_eq 0 "$cov_rc"; assert_eq "args:[]" "$cov_runs"
assert_contains "$cov_out" "docs/other.md: its tests/suite-map.txt rows select no suite"
# (g) t-1941: a HUB row (canon's tools/sprint, tools/tkt, ...). Prod path: a commit to a hub runs the row's other tokens at pre-commit,
# never the full suite; every other reader of the map (the close's evidence check, fast-evidence) gets ALL. @named:<text> picks the suite
# whose source holds only the text (b.sh); a.sh names docs/, not src/app.sh, and stays out.
printf '%s\n' '"$HUBVAR" run' > "$cov_project/tests/b.sh"
printf 'docs/*.md @named\nsrc/*.sh HUB @named:$HUBVAR\n' > "$cov_project/tests/suite-map.txt"; git -C "$cov_project" add tests/suite-map.txt tests/b.sh
git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "hub row"
cov_commit "hub only" src/app.sh
assert_eq 0 "$cov_rc"; assert_eq "args:[--only tests/b.sh]" "$cov_runs"
assert_contains "$cov_out" "[pre-commit] Covering suites (tests/suite-map.txt): 1 of 3"; assert_contains "$cov_out" "tests/b.sh  <- src/app.sh"
assert_eq "ALL	src/app.sh: tests/suite-map.txt row 'src/*.sh' is a hub" "$(bash "$ROOT/tools/covering-suites.sh" "$cov_project" src/app.sh)"
# the runner, the test hub and the map have no row in canon's map: ALL under --precommit too (a commit to them runs everything)
for p in scripts/test.sh tests/helpers.sh tests/suite-map.txt tools/platform-lib.sh; do   # platform-lib: tests/helpers.sh sources it
  grep -q "^ALL	$p: no row in tests/suite-map.txt$" <<<"$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" --precommit "$p")" || fail "t-1941: $p is not ALL under --precommit"
done
# canon's own tools/sprint row: its callers, exactly. Not the OPTIONAL bench suite (which names tools/sprint: @named never searches an
# OPTIONAL suite) and not a board suite that only names tools/sprint-check-app (an exact match, not a prefix).
hub_sel="$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" --precommit tools/sprint | cut -f2)"
grep -qxF tests/sprint.sh <<<"$hub_sel" || fail "t-1941: tools/sprint does not select tests/sprint.sh: $hub_sel"
grep -qF 'tools/sprint' "$ROOT/tests/bench-vs-plain.sh" || fail "t-1941: fixture: tests/bench-vs-plain.sh no longer names tools/sprint"
! grep -qxF tests/bench-vs-plain.sh <<<"$hub_sel" || fail "t-1941: @named searched the OPTIONAL suite tests/bench-vs-plain.sh"
! grep -qxF tests/sprint-check-editor.js <<<"$hub_sel" || fail "t-1941: tools/sprint selects a tools/sprint-check-app suite by prefix"
grep -qxF tests/skills-sprint-deps.sh <<<"$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" --precommit tools/skills.sh | cut -f2)" || fail "t-1941: tools/skills.sh misses a suite that calls it as \$SKILLS"
printf 'src/*.sh HUB @named:\n' > "$cov_project/tests/suite-map.txt"
set +e; hub_bad="$(bash "$ROOT/tools/covering-suites.sh" "$cov_project" --precommit src/app.sh 2>&1)"; hub_rc=$?; set -e
assert_eq 1 "$hub_rc"; assert_contains "$hub_bad" "'@named:' needs the text to look for"
# a HUB row with nothing else selects no suite even under --precommit: the full suite, never a silent skip
printf 'src/*.sh HUB\n' > "$cov_project/tests/suite-map.txt"
assert_eq "ALL	src/app.sh: its tests/suite-map.txt rows select no suite (no suite names it)" "$(bash "$ROOT/tools/covering-suites.sh" "$cov_project" --precommit src/app.sh)"
# --precommit and no path: usage, exit 2
set +e; hub_bad="$(bash "$ROOT/tools/covering-suites.sh" "$cov_project" --precommit 2>&1)"; hub_rc=$?; set -e
assert_eq 2 "$hub_rc"; assert_contains "$hub_bad" "usage: covering-suites.sh"
# a runner that offers --list-optional and fails it blocks the selection (exit 1, named), never a selection without its OPTIONAL labels
git -C "$cov_project" checkout -q -- tests/suite-map.txt
printf '#!/usr/bin/env bash\nif [[ "${1:-}" == "--list" ]]; then printf "%%s\\n" tests/a.sh tests/b.sh tests/c.sh; exit 0; fi\nif [[ "${1:-}" == "--list-optional" ]]; then exit 3; fi\n' > "$cov_project/scripts/test.sh"
set +e; hub_bad="$(bash "$ROOT/tools/covering-suites.sh" "$cov_project" --precommit docs/guide.md 2>&1)"; hub_rc=$?; set -e
assert_eq 1 "$hub_rc"; assert_contains "$hub_bad" "covering-suites: scripts/test.sh --list-optional failed"
git -C "$cov_project" checkout -q -- tests/suite-map.txt scripts/test.sh
# (c) a stale label in any row, even one this commit does not match: blocked, the row named, no suite run.
printf 'docs/*.md @named\nsrc/*.sh tests/gone.sh\n' > "$cov_project/tests/suite-map.txt"; git -C "$cov_project" add tests/suite-map.txt
git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "stale row"
cov_commit "doc under a stale map" docs/guide.md
[[ "$cov_rc" -ne 0 ]] || fail "t-2912: a stale map label did not block the commit"
assert_contains "$cov_out" "BLOCKED — tests/suite-map.txt could not pick the suites"; assert_contains "$cov_out" "row 'src/*.sh': 'tests/gone.sh' is not a scripts/test.sh --list label"
assert_eq "" "$cov_runs"
git -C "$cov_project" reset -q --hard
# (d) no map: the full suite with no arguments, as before t-2912 (every project that ships no map).
git -C "$cov_project" rm -q tests/suite-map.txt; git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "no map"
cov_commit "doc, no map" docs/guide.md
assert_eq 0 "$cov_rc"; assert_eq "args:[]" "$cov_runs"
[[ "$cov_out" != *"Covering suites"* && "$cov_out" != *"Full suite:"* ]] || fail "t-2912: a project with no map printed map output: $cov_out"
assert_contains "$cov_out" "[pre-commit] Running test suite..."
# (f) t-0fe6: canon's own map scopes a release commit (scripts/changelog-release.sh stages VERSION, CHANGELOG.md and deletes the
# fragments). Prod path: the pre-commit hook on every canon release commit; with no VERSION row it ran the full suite (378-411 s).
rel_out="$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" VERSION CHANGELOG.md changelog.d/t-rel1.md)"
[[ "$rel_out" != *ALL$'\t'* ]] || fail "t-0fe6: canon's map runs the full suite for a release commit: $rel_out"
for l in tests/changelog-release.sh tests/canon-version.sh tests/release.sh; do
  grep -q "^LABEL	$l	" <<<"$rel_out" || fail "t-0fe6: the release file set does not select $l: $rel_out"
done
rel_repo="$scratch_home/rel-repo"; mkdir -p "$rel_repo/changelog.d"   # canon's map, runner and suites, at a release commit's shape
cp -R "$ROOT/scripts" "$ROOT/tests" "$rel_repo/"
printf '0.0.1\n' > "$rel_repo/VERSION"; printf '# Changelog\n' > "$rel_repo/CHANGELOG.md"; printf -- '- Fixed: x (t-rel1)\n' > "$rel_repo/changelog.d/t-rel1.md"
git -C "$rel_repo" init -q; git -C "$rel_repo" add -A; git -C "$rel_repo" -c user.email=t@t -c user.name=t commit -q --no-verify -m base
printf '0.0.2\n' > "$rel_repo/VERSION"; printf '## [0.0.2]\n' >> "$rel_repo/CHANGELOG.md"
git -C "$rel_repo" rm -q changelog.d/t-rel1.md; git -C "$rel_repo" add VERSION CHANGELOG.md
rel_out="$(bash "$ROOT/tools/covering-suites.sh" "$rel_repo" --staged)"
[[ "$rel_out" != *ALL$'\t'* ]] || fail "t-0fe6: a staged release commit runs the full suite: $rel_out"
grep -q "^LABEL	tests/changelog-release.sh	.*changelog.d/t-rel1.md" <<<"$rel_out" || fail "t-0fe6: the deleted fragment is not a staged path under changelog-release: $rel_out"

# (g) t-e8fe: canon's own source rows. Prod path: the pre-commit hook on a commit to canon's Go code or shared scripts (it ran the full
# suite, ~524 s), and the close's readers, which must still get the full suite for them.
go_i=tools/canon-go/internal; ev_data=(skills/sprint/evals/evals.json skills/sprint/evals/history.jsonl)
hub_src=("$go_i"/{daemon/main,board/main,board/apiv1,events/events,settings/settings,common/modeltiers,transcript/usage,term/term,machine/machine}.go
  tools/{evidence,evidence-copy,pipeline,gate-snapshot,subagent-log}.sh tools/skills/cmd-add.sh scripts/pre-commit-hook-template.sh
  skills/sprint/pipeline.yaml canon-config/pipeline.yaml tools/sprint-check-app/model-tiers.json)
for p in "${hub_src[@]}" "${ev_data[@]}"; do [[ -f "$ROOT/$p" ]] || fail "t-e8fe: fixture: $p is gone"; done
src_out="$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" --precommit "${hub_src[@]}" "${ev_data[@]}")"
[[ -n "$src_out" && "$src_out" != *ALL$'\t'* ]] || fail "t-e8fe: a source row runs the full suite in the hook: $src_out"
for p in "${hub_src[@]}" "${ev_data[@]}"; do grep -qF "$p" <<<"$src_out" || fail "t-e8fe: $p selects no suite"; done
# suites a traced run saw reach the file though @named cannot find them: a row that loses one lets a break through the hook
while read -r p l; do
  awk -F'\t' -v p="$p" -v l="$l" '$2 == l { n = split($3, a, ", "); for (i = 1; i <= n; i++) if (a[i] == p) ok = 1 } END { exit !ok }' <<<"$src_out" \
    || fail "t-e8fe: $p does not select $l"
done <<PINS
$go_i/daemon/main.go $go_i/daemon
$go_i/daemon/main.go tests/runtime-dirs.sh
$go_i/board/main.go $go_i/board
$go_i/events/events.go tests/sprint.sh
tools/evidence.sh $go_i/board
tools/evidence.sh tests/tkt-land.sh
tools/evidence-copy.sh tests/sprint-gate-prompt.sh
tools/pipeline.sh $go_i/board
tools/pipeline.sh tests/sprint.sh
tools/gate-snapshot.sh tests/tkt-land.sh
tools/subagent-log.sh tests/sprint-gate-done.sh
tools/skills/cmd-add.sh tests/tkt-land.sh
scripts/pre-commit-hook-template.sh tests/canon-migrate.sh
skills/sprint/pipeline.yaml $go_i/board
skills/sprint/pipeline.yaml tests/sprint.sh
tools/sprint-check-app/model-tiers.json $go_i/board
PINS
src_out="$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" "${hub_src[@]}" "${ev_data[@]}")"
for p in "${hub_src[@]}"; do grep -qE "^ALL	$p: .* is a hub$" <<<"$src_out" || fail "t-e8fe: the close does not run the full suite for $p"; done
assert_eq "${#hub_src[@]}" "$(grep -c '^ALL	' <<<"$src_out")"   # the eval data adds no ALL line
# a Go test file stays on its package's row: the same suites as before the source rows, for the hook and for the close
want_t="$({ printf '%s\n' "$go_i/board" "$go_i/daemon"; sed -e 's/#.*//' -e 's/ *$//' "$ROOT/tests/pre-gate-suites.txt" | grep .; } | sort)"
for m in "" --precommit; do
  assert_eq "$want_t" "$(bash "$ROOT/tools/covering-suites.sh" "$ROOT" $m "$go_i"/{daemon/main,board/main,events/events}_test.go | cut -f2 | sort)"
done

# ── Covering suites in a clean copy (t-a76d, t-e84b) ─────────────────────────
# Prod path: every covering-suite commit. On a clean tree the subset runs in the clean copy of the staged tree (HEAD = a child, so at the release
# tag v<VERSION> a gate-file edit does not read as a changed release install) and its log is kept for the ticket's stamp and a second try.
printf 'docs/*.md @named tests/c.sh\n' > "$cov_project/tests/suite-map.txt"; printf '9.9.9\n' > "$cov_project/VERSION"
git -C "$cov_project" add tests/suite-map.txt VERSION; git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m "tag fixture"
git -C "$cov_project" tag -f v9.9.9 HEAD >/dev/null
cov_proj_real="$(cd "$cov_project" && pwd -P)"
tag_commit() {   # tag_commit [env...]: change docs/guide.md, stage it, commit through the hook; sets cov_rc, cov_out, cov_runs, cov_pwd
  printf 'more\n' >> "$cov_project/docs/guide.md"; git -C "$cov_project" add docs/guide.md; rm -f "$cov_project/runs.log" "$cov_project/runs.log.pwd"
  set +e; cov_out="$(cd "$cov_project" && env RUNS_LOG="$cov_project/runs.log" "$@" git -c user.email=t@t -c user.name=t commit -m "tag case" 2>&1)"; cov_rc=$?; set -e
  cov_runs="$(cat "$cov_project/runs.log" 2>/dev/null || true)"; cov_pwd="$(cat "$cov_project/runs.log.pwd" 2>/dev/null || true)"
}
tag_commit
assert_eq 0 "$cov_rc"; assert_eq "args:[--only tests/a.sh --only tests/c.sh]" "$cov_runs"
[[ -n "$cov_pwd" && "$cov_pwd" != "$cov_proj_real" ]] || fail "t-a76d: at the tag the covering suites did not run in a copy: '$cov_pwd'"
assert_eq "[pre-commit] exit 0" "$(printf '%s\n' "$cov_out" | grep '^\[pre-commit\]' | tail -n1)"
# HEAD is now one commit past the tag: the copy too, and the log is kept by the committed tree, the newest 3
cov_kept="$(cd "$cov_project" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/canon/only-suites"
for _i in 1 2 3 4; do
  tag_commit
  assert_eq 0 "$cov_rc"; assert_eq "args:[--only tests/a.sh --only tests/c.sh]" "$cov_runs"
  [[ "$cov_out" != *"not cached"* && "$cov_out" != *"running the suites"* && -n "$cov_pwd" && "$cov_pwd" != "$cov_proj_real" ]] || fail "t-e84b: off the tag the covering suites did not run in a copy: '$cov_pwd': $cov_out"
  assert_file_exists "$cov_kept/$(git -C "$cov_project" rev-parse 'HEAD^{tree}').log"
done
assert_eq 3 "$(find "$cov_kept" -type f | wc -l | tr -d ' ')"
# the same tree again: nothing runs, the hook says so, the commit goes on. retry: undo the commit, keep the index, commit again
retry() { git -C "$1" reset -q --soft HEAD~1; rm -f "$1/runs.log" "$1/runs.log.pwd"; set +e; rt_out="$(cd "$1" && RUNS_LOG="$1/runs.log" git -c user.email=t@t -c user.name=t commit -m again 2>&1)"; rt_rc=$?; set -e; }
rt_reused() { retry "$1"; assert_eq 0 "$rt_rc"; assert_contains "$rt_out" "[pre-commit] reused the kept pass of tree $(git -C "$1" rev-parse 'HEAD^{tree}' | cut -c1-12)"; [[ ! -e "$1/runs.log" ]] || fail "t-e84b: a reused tree ran its suites: $rt_out"; }
rt_runs() { retry "$1"; assert_eq 0 "$rt_rc"; [[ "$2" != "a symlinked "[fp]* ]] || assert_contains "$rt_out" "[pre-commit] not cached: "; [[ -e "$1/runs.log" && "$rt_out" != *reused* ]] || fail "t-e84b: $2 was reused: $rt_out"; }
rt_cases() {   # rt_cases <project> <cache folder>: each condition of a hook reuse, alone
  local pr="$1" k="$2" log; log="$k/$(git -C "$pr" rev-parse 'HEAD^{tree}').log"
  rt_reused "$pr"
  sed '$s/.*/exit 1/' "$log" > "$scratch_home/x.log"; cp "$scratch_home/x.log" "$log"; rt_runs "$pr" "a failed log"
  sed "1s/ [0-9a-f]\{40\} / $(git -C "$pr" rev-parse HEAD~1) /" "$log" > "$scratch_home/x.log"; cp "$scratch_home/x.log" "$log"; rt_runs "$pr" "a log whose commit has another tree"
  rm -f "$scratch_home/real.log"; mv "$log" "$scratch_home/real.log"; ln -s "$scratch_home/real.log" "$log"; rt_runs "$pr" "a symlinked log"; rm -f "$log"; cp "$scratch_home/real.log" "$log"; rt_reused "$pr"
  mv "$k" "$scratch_home/real-k"; ln -s "$scratch_home/real-k" "$k"; rt_runs "$pr" "a symlinked folder"; rm -f "$k"; mv "$scratch_home/real-k" "$k"
  mv "$(dirname "$k")" "$scratch_home/real-c"; ln -s "$scratch_home/real-c" "$(dirname "$k")"; rt_runs "$pr" "a symlinked parent"; rm -f "$(dirname "$k")"; mv "$scratch_home/real-c" "$(dirname "$k")"
  rt_reused "$pr"
}
rt_cases "$cov_project" "$cov_kept"
cov_log="$cov_kept/$(git -C "$cov_project" rev-parse 'HEAD^{tree}').log"; sed '2s/ --only tests\/c.sh//' "$cov_log" > "$scratch_home/x.log"; cp "$scratch_home/x.log" "$cov_log"; rt_runs "$cov_project" "a log missing a wanted suite"
# a failing run at the tag blocks, with the clean-copy message
git -C "$cov_project" tag -f v9.9.9 HEAD >/dev/null
tag_commit PC_FAIL=1
[[ "$cov_rc" -ne 0 ]] || fail "t-a76d: a failing covering run at the tag did not block the commit"
assert_contains "$cov_out" "BLOCKED — test suite failed (clean copy of the staged tree)"; assert_contains "$cov_out" "FAIL: fixture"; assert_contains "$cov_out" "CANON_PRECOMMIT_IN_PLACE=1 git commit"
tag_commit PC_FAIL=1 PC_CODE=125   # a suite's own 125 is a failure, never read as "not cached"
[[ "$cov_rc" -ne 0 ]] || fail "t-e84b: a run that exited 125 did not block"; assert_contains "$cov_out" "BLOCKED — test suite failed (clean copy of the staged tree)"
git -C "$cov_project" reset -q HEAD -- docs/guide.md; git -C "$cov_project" checkout -q -- docs/guide.md
# the subset in place, each with its reason (no commit yet: the "first" case below)
printf 'w\n' >> "$cov_project/src/app.sh"; tag_commit; git -C "$cov_project" checkout -q -- src/app.sh
assert_eq 0 "$cov_rc"; assert_contains "$cov_out" "[pre-commit] not cached: unstaged changes"; assert_eq "$cov_proj_real" "$cov_pwd"
tag_commit CANON_PRECOMMIT_IN_PLACE=1
assert_eq 0 "$cov_rc"; assert_contains "$cov_out" "[pre-commit] not cached: CANON_PRECOMMIT_IN_PLACE=1 (the covering suites run in place)"; assert_eq "$cov_proj_real" "$cov_pwd"
tag_commit CANON_PRECOMMIT_IN_PLACE=1 PC_FAIL=1; [[ "$cov_rc" -ne 0 ]] || fail "t-e84b: a failing in-place covering run did not block"; git -C "$cov_project" reset -q HEAD -- docs/guide.md; git -C "$cov_project" checkout -q -- docs/guide.md
mkdir -p "$cov_project/docs/tmp-rel"; tag_commit TMPDIR=docs/tmp-rel   # a relative TMPDIR: evidence-copy refuses to copy into the checkout
assert_eq 0 "$cov_rc"; assert_contains "$cov_out" "[pre-commit] not cached: the clean copy could not run the command"; assert_eq "$cov_proj_real" "$cov_pwd"
# a suite name precommit cannot match: in place, never a false "test suite failed"
cp "$cov_project/scripts/test.sh" "$scratch_home/runner.keep"; sed 's|tests/c.sh; exit 0|tests/c.sh tests/a+b.sh; exit 0|' "$scratch_home/runner.keep" > "$cov_project/scripts/test.sh"; : > "$cov_project/tests/a+b.sh"
printf 'docs/*.md tests/a+b.sh\n' > "$cov_project/tests/suite-map.txt"; git -C "$cov_project" add -A; git -C "$cov_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m odd
tag_commit; assert_eq 0 "$cov_rc"; assert_eq "args:[--only tests/a+b.sh]" "$cov_runs"; assert_contains "$cov_out" "[pre-commit] not cached: precommit runs"; assert_eq "$cov_proj_real" "$cov_pwd"
git -C "$cov_project" revert --no-edit HEAD~1 >/dev/null 2>&1 || git -C "$cov_project" -c user.email=t@t -c user.name=t revert --no-edit HEAD~1 >/dev/null
printf 'u\n' > "$cov_project/untracked.txt"; tag_commit; rm -f "$cov_project/untracked.txt"
assert_eq 0 "$cov_rc"; assert_contains "$cov_out" "[pre-commit] not cached: untracked files (the copy would not have them) (the covering suites run in place)"
assert_eq "$cov_proj_real" "$cov_pwd"

# no VERSION file, and a first commit (no commit yet: in place, with its reason): neither prints a stray shell error
for _tv in noversion first; do
  tv_project="$scratch_home/tag-$_tv"; mkdir -p "$tv_project/scripts" "$tv_project/tests" "$tv_project/docs"
  cp "$cov_project/scripts/test.sh" "$tv_project/scripts/"; printf 'docs/guide.md\n' > "$tv_project/tests/a.sh"; : > "$tv_project/tests/b.sh"; : > "$tv_project/tests/c.sh"; printf 'g\n' > "$tv_project/docs/guide.md"
  printf '* tests/a.sh\n' > "$tv_project/tests/suite-map.txt"; printf 'runs.log*\n' > "$tv_project/.gitignore"
  [[ "$_tv" == noversion ]] || printf '9.9.9\n' > "$tv_project/VERSION"
  git -C "$tv_project" init -q; "$SKILLS" add sprint "$tv_project" >/dev/null
  if [[ "$_tv" == noversion ]]; then   # a commit exists, no tag, no VERSION
    git -C "$tv_project" add -A; git -C "$tv_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m base; printf 'more\n' >> "$tv_project/docs/guide.md"
  fi
  git -C "$tv_project" add -A
  set +e; tv_out="$(cd "$tv_project" && RUNS_LOG="$tv_project/runs.log" git -c user.email=t@t -c user.name=t commit -m "tag case $_tv" 2>&1)"; tv_rc=$?; set -e
  assert_eq 0 "$tv_rc"; assert_contains "$tv_out" "[pre-commit] Covering suites (tests/suite-map.txt)"
  [[ "$tv_out" != *"No such file"* ]] || fail "t-a76d: $_tv: a stray shell error from the VERSION read: $tv_out"
  if [[ "$_tv" == first ]]; then assert_contains "$tv_out" "[pre-commit] not cached: no commit yet"; assert_eq "$(cd "$tv_project" && pwd -P)" "$(cat "$tv_project/runs.log.pwd")"
  else [[ "$tv_out" != *"not cached"* ]] || fail "t-e84b: a clean tree ran in place: $tv_out"; fi
done

# ── Cached full run (t-e398) ─────────────────────────────────────────────────
# Prod path: every full-suite pre-commit run. On a clean tree it runs in a clean copy of the staged tree (a temporary commit, HEAD its
# parent) and keeps the log by tree under <git common dir>/canon/full-suite, the newest 3, which the ticket's test-sh stamp reuses
# (tests/evidence.sh). Any other state runs in place with one "not cached:" line and never blocks the commit for it. Every exit ends
# with "[pre-commit] exit N".
pc_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$cov_project" "$pc_project" "$scratch_home"' EXIT
mkdir -p "$pc_project/scripts"
cat > "$pc_project/scripts/test.sh" <<'EOF'
#!/usr/bin/env bash
pwd -P >> "$RUNS_LOG"
printf '%s\n' "${CANON_TICKETS_DIR:-}" > "$RUNS_LOG.tickets"
[[ "${PC_FAIL:-}" != 1 ]] || { echo "FAIL: fixture"; exit 1; }
echo "fixture suite ok"
EOF
chmod +x "$pc_project/scripts/test.sh"
printf 'runs.log*\ntmp-rel/\n.tickets/\n' > "$pc_project/.gitignore"; mkdir -p "$pc_project/.tickets"; printf 'a\n' > "$pc_project/app.sh"; mkdir -p "$pc_project/tmp-rel"
git -C "$pc_project" add -A; git -C "$pc_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m base
"$SKILLS" add sprint "$pc_project" >/dev/null
git -C "$pc_project" add -A; git -C "$pc_project" -c user.email=t@t -c user.name=t commit -q --no-verify --allow-empty -m "canon setup"   # t-6a0f: skills.sh add commits its own files on a clean tree
pc_cache="$(cd "$pc_project" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/canon/full-suite"
pc_n=0
pc_commit() {   # pc_commit [env...]: change app.sh, stage it, commit through the hook; sets pc_rc, pc_out, pc_ran (the dirs the suite ran in)
  pc_n=$((pc_n + 1)); printf 'v%s\n' "$pc_n" >> "$pc_project/app.sh"; git -C "$pc_project" add app.sh; rm -f "$pc_project/runs.log"
  set +e; pc_out="$(cd "$pc_project" && env RUNS_LOG="$pc_project/runs.log" "$@" git -c user.email=t@t -c user.name=t commit -m "c$pc_n" 2>&1)"; pc_rc=$?; set -e
  pc_ran="$(cat "$pc_project/runs.log" 2>/dev/null || true)"
}
# (a) clean tree: the clean copy runs it, the log is kept by the committed tree, in stamp format, and names a temporary commit whose
# tree is the commit's and whose parent is the commit's parent.
pc_commit
assert_eq 0 "$pc_rc"
[[ "$pc_out" != *"not cached"* ]] || fail "t-e398: a clean-tree full run was not cached: $pc_out"
[[ -n "$pc_ran" && "$pc_ran" != "$(cd "$pc_project" && pwd -P)" ]] || fail "t-e398: the cached run did not run in a copy: '$pc_ran'"
pc_tree="$(git -C "$pc_project" rev-parse 'HEAD^{tree}')"; pc_log="$pc_cache/$pc_tree.log"
assert_file_exists "$pc_log"
[[ "$(sed -n 1p "$pc_log")" =~ ^HEAD\ ([0-9a-f]{40})\  ]] || fail "t-e398: cache line 1 is not a stamp line: $(sed -n 1p "$pc_log")"
pc_tmp="${BASH_REMATCH[1]}"
assert_eq "$pc_tree" "$(git -C "$pc_project" rev-parse "$pc_tmp^{tree}")"
assert_eq "$(git -C "$pc_project" rev-parse HEAD~1)" "$(git -C "$pc_project" rev-parse "$pc_tmp^")"
assert_eq '$ scripts/test.sh' "$(sed -n 2p "$pc_log")"
[[ "$(sed -n 3p "$pc_log")" == "# on "* ]] || fail "t-e398: cache line 3 is not the machine line"
assert_grep "fixture suite ok" "$pc_log"; assert_eq "exit 0" "$(tail -n1 "$pc_log")"
# the copy's suite gets the project's tickets folder, as a stamp's does (without it canon's suites ran 5x slower in the copy)
assert_eq "$(cd "$pc_project/.tickets" && pwd -P)" "$(cat "$pc_project/runs.log.tickets")"
assert_eq "[pre-commit] exit 0" "$(printf '%s\n' "$pc_out" | grep '^\[pre-commit\]' | tail -n1)"
# (b) the fallbacks: each runs in place, says why in one line, and the commit still passes
printf 'u\n' > "$pc_project/untracked.txt"; pc_commit; rm -f "$pc_project/untracked.txt"
assert_eq 0 "$pc_rc"; assert_contains "$pc_out" "[pre-commit] not cached: untracked files"
assert_eq "$(cd "$pc_project" && pwd -P)" "$pc_ran"
pc_commit CANON_PRECOMMIT_IN_PLACE=1
assert_eq 0 "$pc_rc"; assert_contains "$pc_out" "[pre-commit] not cached: CANON_PRECOMMIT_IN_PLACE=1"
assert_eq "$(cd "$pc_project" && pwd -P)" "$pc_ran"
pc_commit TMPDIR=tmp-rel   # a relative TMPDIR: the secret scan still runs, evidence-copy refuses to copy into the checkout
assert_eq 0 "$pc_rc"; assert_contains "$pc_out" "[pre-commit] not cached: the clean copy could not run the command"
printf 'w\n' >> "$pc_project/.gitignore"; pc_commit; git -C "$pc_project" checkout -q -- .gitignore
assert_eq 0 "$pc_rc"; assert_contains "$pc_out" "[pre-commit] not cached: unstaged changes"
pc_first="$scratch_home/pc-first"; mkdir -p "$pc_first/scripts"; cp "$pc_project/scripts/test.sh" "$pc_first/scripts/"
git -C "$pc_first" init -q; "$SKILLS" add sprint "$pc_first" >/dev/null; git -C "$pc_first" add -A
set +e; pc_out="$(cd "$pc_first" && RUNS_LOG="$pc_first/runs.log" git -c user.email=t@t -c user.name=t commit -m first 2>&1)"; pc_rc=$?; set -e
assert_eq 0 "$pc_rc"; assert_contains "$pc_out" "[pre-commit] not cached: no commit yet"
# (c) a failing cached run blocks, and the last line says so
pc_commit PC_FAIL=1
[[ "$pc_rc" -ne 0 ]] || fail "t-e398: a failing cached run did not block the commit"
assert_contains "$pc_out" "BLOCKED — test suite failed (clean copy of the staged tree)"
assert_eq "[pre-commit] exit 1" "$(printf '%s\n' "$pc_out" | grep '^\[pre-commit\]' | tail -n1)"
git -C "$pc_project" reset -q HEAD -- app.sh; git -C "$pc_project" checkout -q -- app.sh
# (d) the cache keeps the newest 3
pc_commit; pc_commit; pc_commit; pc_commit
assert_eq 3 "$(find "$pc_cache" -name '*.log' -type f | wc -l | tr -d ' ')"
assert_file_exists "$pc_cache/$(git -C "$pc_project" rev-parse 'HEAD^{tree}').log"
rt_cases "$pc_project" "$pc_cache"   # t-e84b: the full run, same conditions
# must-reject: a planted cache name with a newline names a second path (relative to the repo root); the prune never deletes it
printf 'keep\n' > "$pc_project/runs.log.victim.log"
pc_plant="$pc_cache/x"$'\n'"runs.log.victim.log"; : > "$pc_plant"; touch -t 200001010000 "$pc_plant"
pc_commit; [[ "$pc_rc" == 0 ]] || fail "t-e398: a planted cache name failed the commit: $pc_out"
assert_file_exists "$pc_project/runs.log.victim.log"; rm -f "$pc_plant"

# ── Non-git project: skip cleanly ───────────────────────────────────────────
nogit_project="$(mktemp -d)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$pc_project" "$nogit_project" "$scratch_home"' EXIT
printf '# Claude\n' > "$nogit_project/CLAUDE.md"
printf '# Agents\n' > "$nogit_project/AGENTS.md"
nogit_output="$("$SKILLS" add sprint "$nogit_project" 2>&1)"
assert_contains "$nogit_output" "$nogit_project/.git/hooks/pre-commit not found (not a git repo?)"
assert_contains "$("$SKILLS" status "$nogit_project" 2>&1)" "[skipped — not a git repo]"
[[ ! -d "$nogit_project/.git" ]] || fail "expected no .git to be created"

# ── Remove uninstalls the hook (t-0bcd) ─────────────────────────────────────
remove_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$pc_project" "$nogit_project" "$remove_project" "$scratch_home"' EXIT
"$SKILLS" add sprint "$remove_project" >/dev/null
assert_file_exists "$remove_project/.git/hooks/pre-commit"
"$SKILLS" remove sprint "$remove_project" >/dev/null
[[ ! -f "$remove_project/.git/hooks/pre-commit" ]] || fail "expected .git/hooks/pre-commit to be removed by skills.sh remove"

# ── A linked worktree (.git is a FILE): add, status and remove use the common hooks dir (t-80fc) ──
wt_main="$(make_project)"; wt_tree="$(mktemp -d)"; rm -rf "$wt_tree"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$pc_project" "$nogit_project" "$remove_project" "$wt_main" "$wt_tree" "$scratch_home"' EXIT
git -C "$wt_main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m seed
git -C "$wt_main" worktree add -q "$wt_tree"
[[ -f "$wt_tree/.git" ]] || fail "expected the linked worktree to have a .git FILE"
wt_hook="$(git_common_dir "$wt_tree")/hooks/pre-commit"
# GIT_* leaked from a calling hook (t-ce0b) must not aim the lookup at another repository
wt_out="$(GIT_DIR=/nonexistent GIT_WORK_TREE=/nonexistent GIT_COMMON_DIR=/nonexistent "$SKILLS" add sprint "$wt_tree" 2>&1)"
if [[ "$wt_out" == *"not a git repo"* ]]; then fail "skills.sh add skipped the hook in a linked worktree"; fi
assert_grep "canon-managed-pre-commit-hook" "$wt_hook"
assert_contains "$("$SKILLS" status "$wt_tree" 2>&1)" "pre-commit (git)          [ok]"
"$SKILLS" remove sprint "$wt_tree" >/dev/null
[[ ! -f "$wt_hook" ]] || fail "expected skills.sh remove from a worktree to remove the common pre-commit hook"
# a sprint project in git whose hook is gone reads "not wired"
"$SKILLS" add sprint "$wt_tree" >/dev/null 2>&1; rm -f "$wt_hook"
assert_contains "$("$SKILLS" status "$wt_tree" 2>&1)" "pre-commit (git)          [not wired]"
# a .git pointer whose git dir is gone skips cleanly, as "not a git repo"
broken="$(mktemp -d)"; printf 'gitdir: %s/missing\n' "$broken" > "$broken/.git"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$pc_project" "$nogit_project" "$remove_project" "$wt_main" "$wt_tree" "$broken" "$scratch_home"' EXIT
broken_out="$("$SKILLS" add sprint "$broken" 2>&1)" || fail "skills.sh add failed on a broken .git pointer: $(printf '%s' "$broken_out" | tail -3)"
assert_contains "$broken_out" "$broken/.git/hooks/pre-commit not found (not a git repo?)"

# ── Test-run events (t-fe6e) ────────────────────────────────────────────────
# Prod path: every `git commit` through canon's hook logs the suite run as test.run + test.suite (tests/events.sh pins the fields): the
# clean-copy run as trigger=pre-commit with the staged tree; an in-place run (a fallback) through `evidence.sh emit-run`
# as pre-commit-in-place, with the tree only when nothing unstaged or untracked was there. The hook's exit is the same either way.
fe_project="$(make_project)"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$cov_project" "$pc_project" "$fe_project" "$scratch_home"' EXIT
use_fresh_board "$scratch_home/bin"
export CANON_HOME="$scratch_home/fe-canon"
mkdir -p "$fe_project/scripts" "$fe_project/tests"
cat > "$fe_project/scripts/test.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--list" ]]; then printf '%s\n' tests/a.sh tests/b.sh; exit 0; fi
printf '\n== suite times (s), in run order\n'
if [[ "${1:-}" == --only ]]; then printf '2 %s\n' "$2"; else printf '2 tests/a.sh\n4 tests/b.sh\n'; fi
printf '== total 6s for 2 suite(s)\n'
EOF
chmod +x "$fe_project/scripts/test.sh"
: > "$fe_project/tests/a.sh"; : > "$fe_project/tests/b.sh"; printf 'x\n' > "$fe_project/app.sh"; mkdir -p "$fe_project/docs"; printf 'd\n' > "$fe_project/docs/g.md"
printf 'docs/*.md tests/a.sh\n' > "$fe_project/tests/suite-map.txt"
printf '.tickets/\n' > "$fe_project/.gitignore"
git -C "$fe_project" add -A; git -C "$fe_project" -c user.email=t@t -c user.name=t commit -q --no-verify -m base
"$SKILLS" add sprint "$fe_project" >/dev/null
git -C "$fe_project" add -A; git -C "$fe_project" -c user.email=t@t -c user.name=t commit -q --no-verify --allow-empty -m "canon setup"   # t-6a0f: skills.sh add commits its own files on a clean tree
fe_proj_p="$(cd "$fe_project" && pwd -P)"
fe_runs() {   # each test.run of the project: trigger tree scope suites
  cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | python3 -c '
import json, sys
for l in sys.stdin:
    e = json.loads(l)
    if e["kind"] == "test.run" and e["project"] == sys.argv[1]:
        d = e["data"]; print(d["trigger"], d.get("tree", "") or "-", d["scope"], d["suites"])' "$fe_proj_p"
}
fe_commit() {   # fe_commit <path> [env...]: change and stage the path, commit through the hook; sets fe_rc, fe_out
  local f="$1"; shift; printf 'more\n' >> "$fe_project/$f"; git -C "$fe_project" add -- "$f"
  set +e; fe_out="$(cd "$fe_project" && env "$@" git -c user.email=t@t -c user.name=t commit -m "fe $f" 2>&1)"; fe_rc=$?; set -e
}
fe_commit app.sh
assert_eq 0 "$fe_rc"
assert_eq "pre-commit $(git -C "$fe_project" rev-parse 'HEAD^{tree}') full 2" "$(fe_runs | tail -1)" "the clean-copy run: trigger pre-commit, the committed tree"
printf 'u\n' > "$fe_project/untracked.txt"; fe_commit app.sh; rm -f "$fe_project/untracked.txt"
assert_eq 0 "$fe_rc"; assert_contains "$fe_out" "not cached: untracked files"
assert_eq "pre-commit-in-place - full 2" "$(fe_runs | tail -1)" "an in-place run beside an untracked file: no tree"
fe_commit app.sh CANON_PRECOMMIT_IN_PLACE=1
assert_eq "pre-commit-in-place $(git -C "$fe_project" rev-parse 'HEAD^{tree}') full 2" "$(fe_runs | tail -1)" "an in-place run of a clean tree: its tree"
fe_commit docs/g.md
assert_eq 0 "$fe_rc"
assert_eq "pre-commit $(git -C "$fe_project" rev-parse 'HEAD^{tree}') only 1" "$(fe_runs | tail -1)" "--only coverage: scope only"
retry "$fe_project"; assert_contains "$rt_out" "[pre-commit] reused the kept pass"   # t-e84b: a reuse logs no run
assert_eq 5 "$(fe_runs | wc -l | tr -d ' ')" "one test.run per commit (t-6a0f: the registration's own commit goes through the hook too)"
unset CANON_HOME

# ── The callers list at a sprint's first commit (t-ec73) ────────────────────
# Prod path: the shipped hook's `sprint callers --first-commit`, through real `git commit` runs: shown once per sprint, before the tests,
# for the one sprint bound to the committing checkout, and never changing the commit's outcome.
cl_project="$(make_project)"; cl_wt="$cl_project-wt"; cl_stub="$scratch_home/cl-tools"
trap 'rm -rf "$project" "$conflict_project" "$behavior_project" "$leak_root" "$rec_project" "$cov_project" "$pc_project" "$fe_project" "$cl_project" "$cl_wt" "$scratch_home"' EXIT
export CANON_HOME="$scratch_home/cl-canon" CANON_PRECOMMIT_IN_PLACE=1
unset COCKPIT_TICKET COCKPIT_AGENT CANON_TICKETS_DIR CANON_CALLERS_MAX_S
cl_git() { git -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$cl_project/scripts" "$cl_project/src"
printf '#!/usr/bin/env bash\n[[ "${1:-}" != --list ]] || exit 0\n[[ "${PC_FAIL:-}" != 1 ]] || { echo "FAIL: fixture"; exit 1; }\necho "suite ran"\n' > "$cl_project/scripts/test.sh"; chmod +x "$cl_project/scripts/test.sh"
printf 'function hookfn() {}\n' > "$cl_project/src/def.js"; printf 'hookfn();\n' > "$cl_project/src/use.js"; printf '.tickets/\n' > "$cl_project/.gitignore"
git -C "$cl_project" add -A; cl_git -C "$cl_project" commit -q -m base; git -C "$cl_project" branch -M main
"$SKILLS" add sprint "$cl_project" >/dev/null
git -C "$cl_project" add -A; cl_git -C "$cl_project" commit -q --no-verify --allow-empty -m "canon setup"
git -C "$cl_project" update-ref refs/remotes/origin/main HEAD
cl_start() { (cd "$1" && "$SPRINT" start "$2" | awk '/Sprint started:/ { print $3 }'); }
cl_id="$(cl_start "$cl_project" "Hook A")"; cl_mark="$cl_project/.tickets/$cl_id/evidence/callers-first-commit"
cl_events() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"callers.listed"' | grep -F '"when":"first-commit"' || true; }
cl_count() { cl_events | grep -c . || true; }
cl_commit() {   # cl_commit <dir> <git commit args...>: change src/def.js, stage it, commit; sets cl_rc, cl_out
  local d="$1"; shift; printf '// %s\n' "$RANDOM$RANDOM" >> "$d/src/def.js"; git -C "$d" add src/def.js
  set +e; cl_out="$(cd "$d" && cl_git commit "$@" 2>&1)"; cl_rc=$?; set -e
}
cl_shown() { [[ "$cl_out" == *"src/use.js: hookfn:1"* && "$cl_out" == *"What else uses the names"* ]]; }
printf 'function hookfn(a) {}\n' > "$cl_project/src/def.js"
cl_commit "$cl_project" -m first
assert_eq 0 "$cl_rc"; cl_shown || fail "t-ec73: the first commit showed no list: $cl_out"
[[ "$cl_out" == *"src/use.js: hookfn:1"*"suite ran"* || "$cl_out" == *"src/use.js: hookfn:1"*"Tests passed"* ]] || fail "t-ec73: the list is not before the tests: $cl_out"
assert_eq 1 "$(cl_count)"; assert_contains "$(cl_events)" "\"ticket\":\"$cl_id\""
assert_grep $'^hookfn\tfn\tsrc/use\\.js\t1$' "$cl_project/.tickets/$cl_id/evidence/callers-seen.tsv"   # the builder's list, for gate.finding's seen
printf 'function hookfn(b) {}\n' > "$cl_project/src/def.js"; cl_commit "$cl_project" -m second
assert_eq 0 "$cl_rc"; ! cl_shown || fail "t-ec73: the second commit showed the list again"; assert_eq 1 "$(cl_count)"
(cd "$cl_project" && "$SPRINT" continue "$cl_id" >/dev/null 2>&1) || fail "t-ec73: sprint continue failed"; [[ -e "$cl_mark" ]] || fail "t-ec73: sprint continue removed the mark"
# a commit the tests refuse uses it up; so does nothing else (commit -a, a path-limited commit)
rm "$cl_mark"; printf 'function hookfn(c) {}\n' > "$cl_project/src/def.js"; PC_FAIL=1 cl_commit "$cl_project" -m refused
assert_eq 1 "$cl_rc"; cl_shown || fail "t-ec73: a refused commit showed no list: $cl_out"
cl_commit "$cl_project" -m retry; assert_eq 0 "$cl_rc"; ! cl_shown || fail "t-ec73: a retry showed the list again"
for how in all path; do
  rm "$cl_mark"; printf 'function hookfn(%s) {}\n' "$how" > "$cl_project/src/def.js"
  set +e
  if [[ $how == all ]]; then cl_out="$(cd "$cl_project" && cl_git commit -am all 2>&1)"
  else printf 'x\n' >> "$cl_project/src/use.js.other"; cl_out="$(cd "$cl_project" && cl_git commit -m path -- src/def.js 2>&1)"; fi
  cl_rc=$?; set -e; rm -f "$cl_project/src/use.js.other"
  assert_eq 0 "$cl_rc" "$how: $cl_out"; cl_shown || fail "t-ec73: commit $how showed no list: $cl_out"
done
# C5: the time limit, no baseline and a broken scanner each say so and leave the commit alone
cl_case() {   # cl_case <result>: a fresh mark, one commit; the newest first-commit event must carry <result>
  rm -f "$cl_mark"; rm -f "$CANON_HOME"/events/*.jsonl
  printf 'function hookfn(%s) {}\n' "$1$RANDOM" > "$cl_project/src/def.js"; cl_commit "$cl_project" -m "$1"
  assert_eq 0 "$cl_rc" "$1: $cl_out"; assert_eq 1 "$(cl_count)" "$1: $cl_out"; assert_contains "$(cl_events)" "\"result\":\"$1\""
}
CANON_CALLERS_MAX_S=0 cl_case incomplete; assert_contains "$cl_out" "scan stopped at 0 s"
git -C "$cl_project" update-ref -d refs/remotes/origin/main; cl_case failed; assert_contains "$cl_out" "callers: the list is missing (no origin/main"
git -C "$cl_project" update-ref refs/remotes/origin/main HEAD
cp -R "$ROOT/tools" "$cl_stub"; printf '#!/usr/bin/env bash\necho "callers: boom" >&2\nexit 1\n' > "$cl_stub/callers.sh"
cl_hook="$cl_project/.git/hooks/pre-commit"; cp "$cl_hook" "$scratch_home/cl-hook"; mkdir -p "$scratch_home/cl-root"; mv "$cl_stub" "$scratch_home/cl-root/tools"
sed -i.bak "s|^CANON_ROOT=.*|CANON_ROOT=\"$scratch_home/cl-root\"|" "$cl_hook"; rm "$cl_hook.bak"
cl_case failed; assert_contains "$cl_out" "callers: the list is missing (callers: boom)"
cp "$scratch_home/cl-hook" "$cl_hook"
# C4: the hook shows at most 60 lines of a longer list
mkdir -p "$cl_project/lib"; : > "$cl_project/lib/defs.js"
for i in $(seq 70); do echo "function clname$i() {}" >> "$cl_project/lib/defs.js"; echo "clname$i();" > "$cl_project/lib/use$i.js"; done
git -C "$cl_project" add lib; cl_git -C "$cl_project" commit -q --no-verify -m lib; git -C "$cl_project" update-ref refs/remotes/origin/main HEAD
rm -f "$cl_mark"; sed -i.bak 's/()/(a)/' "$cl_project/lib/defs.js"; rm "$cl_project/lib/defs.js.bak"; git -C "$cl_project" add lib
cl_commit "$cl_project" -m long; assert_eq 0 "$cl_rc"
[[ "$cl_out" == *"more lines: sprint callers prints them all"* ]] || fail "t-ec73: a long list was not cut: $cl_out"
assert_eq 58 "$(grep -c '^  lib/use' <<< "$cl_out" | tr -d ' ')"
# C6: nothing for a records-only commit, no bound sprint, two bound sprints, or the commit that ends a conflicted merge
rm -f "$cl_mark"; rm -f "$CANON_HOME"/events/*.jsonl
printf 'note\n' >> "$cl_project/HANDOFF.md"; git -C "$cl_project" add HANDOFF.md
cl_out="$(cd "$cl_project" && cl_git commit -m records 2>&1)"; [[ "$cl_out" != *"What else uses"* && ! -e "$cl_mark" ]] || fail "t-ec73: a records-only commit ran the list: $cl_out"
(cd "$cl_project" && "$TKT" reopen "$cl_id" >/dev/null); cl_commit "$cl_project" -m nosprint
[[ "$cl_out" != *"What else uses"* && ! -e "$cl_mark" ]] || fail "t-ec73: a commit with no sprint ran the list: $cl_out"
(cd "$cl_project" && "$TKT" start "$cl_id" >/dev/null); cl_two="$(cd "$cl_project" && "$TKT" create "Hook two")"
(cd "$cl_project" && "$TKT" start "$cl_two" >/dev/null); cl_commit "$cl_project" -m twosprints
[[ "$cl_out" != *"What else uses"* && ! -e "$cl_mark" ]] || fail "t-ec73: two bound sprints ran the list: $cl_out"
(cd "$cl_project" && "$TKT" reopen "$cl_two" >/dev/null)
git -C "$cl_project" checkout -q -b side; printf 'function hookfn(side) {}\n' > "$cl_project/src/def.js"; cl_git -C "$cl_project" commit -q --no-verify -am side
git -C "$cl_project" checkout -q main; printf 'function hookfn(main) {}\n' > "$cl_project/src/def.js"; cl_git -C "$cl_project" commit -q --no-verify -am onmain
cl_git -C "$cl_project" merge side >/dev/null 2>&1 && fail "t-ec73: the fixture merge did not conflict"
printf 'function hookfn(both) {}\n' > "$cl_project/src/def.js"; git -C "$cl_project" add src/def.js
cl_out="$(cd "$cl_project" && cl_git commit -m merged 2>&1)" || fail "t-ec73: the merge commit failed: $cl_out"
[[ "$cl_out" != *"What else uses"* && ! -e "$cl_mark" ]] || fail "t-ec73: a merge commit ran the list: $cl_out"
assert_eq 0 "$(cl_count)"
# C7: two sprints in two linked worktrees, each shown its own once
git -C "$cl_project" update-ref refs/remotes/origin/main HEAD
git -C "$cl_project" worktree add -q "$cl_wt" -b wt-branch
cl_b="$(cl_start "$cl_wt" "Hook B")"; [[ -n "$cl_b" ]] || fail "t-ec73: no sprint in the worktree"
rm -f "$CANON_HOME"/events/*.jsonl
for d in "$cl_wt" "$cl_project"; do
  printf 'function hookfn(%s) {}\n' "$(basename "$d" | tr -cd a-z)" > "$d/src/def.js"; cl_commit "$d" -m "own list"
  assert_eq 0 "$cl_rc" "$d: $cl_out"; cl_shown || fail "t-ec73: no list in $d: $cl_out"
done
assert_eq 2 "$(cl_count)"; assert_contains "$(cl_events | sed -n 1p)" "\"ticket\":\"$cl_b\""; assert_contains "$(cl_events | sed -n 2p)" "\"ticket\":\"$cl_id\""
cl_commit "$cl_wt" -m again; ! cl_shown || fail "t-ec73: the worktree was shown the list twice"
# the hook's default path (a clean copy of the staged tree) in a project that tracks .tickets/: the files the list leaves are ignored, so
# the run is still cached
unset CANON_PRECOMMIT_IN_PLACE
sed -i.bak '/^\.tickets\/$/d' "$cl_project/.gitignore"; rm "$cl_project/.gitignore.bak"; rm -f "$cl_mark"
git -C "$cl_project" add -A; cl_git -C "$cl_project" commit -q --no-verify -m "track tickets"
git -C "$cl_project" update-ref refs/remotes/origin/main HEAD
printf 'function hookfn(tracked) {}\n' > "$cl_project/src/def.js"; cl_commit "$cl_project" -m tracked
assert_eq 0 "$cl_rc" "$cl_out"; cl_shown || fail "t-ec73: no list with .tickets/ tracked: $cl_out"
[[ -e "$cl_mark" && "$cl_out" != *"not cached"* ]] || fail "t-ec73: the list's own files left the tree unclean: $cl_out"
unset CANON_HOME

printf 'git-precommit-hook: ok\n'
