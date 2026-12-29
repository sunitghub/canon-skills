#!/usr/bin/env bash

set -euo pipefail

# t-fff4 / t-7ab9: the mktemp wrapper (bare `mktemp` and `mktemp -d` inside a pinned TMPDIR on macOS) lives in tools/platform-lib.sh.
# shellcheck source=../tools/platform-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../tools/platform-lib.sh"

# -P (physical path) so this matches lsof's resolved cwd exactly — plain pwd
# doesn't traverse a symlinked path component (t-2a71: sweep_stale_stub_processes
# below compares against this as its default root).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# t-90c6: a project with no file, or a file of `extends:` alone, runs the person's Model tier. A suite is written for Balanced's gates (the
# suites that test the tier set or unset their own), so no machine's Admin pick moves a result.
export CANON_USER_TIER=balanced
# t-f182: tkt, sprint and the board append events to $CANON_HOME/events; a test never writes into the user's own log
# (scripts/test.sh pins one for the run; a test run on its own gets its own).
if [[ -z "${CANON_HOME:-}" ]]; then CANON_HOME="$(mktemp -d)"; export CANON_HOME; fi
# t-0231: under Claude Code, `sprint complete` checks the harness's own subagent transcripts (which an agent cannot write)
# behind eval-report.md. Tests build fake gate reports with made-up run-ids, so they must never see a real Claude Code
# environment: no CLAUDECODE, and a config root that does not exist (the check then fails open). A test that exercises the
# check sets both itself.
unset CLAUDECODE
unset COPILOT_CLI   # t-4084: likewise Copilot CLI (it sets COPILOT_CLI=1 for its subprocesses); a test that exercises its branch sets it
# t-1cfc, t-ce0b: a suite run from a pre-commit hook (an install that predates the t-ce0b fix) inherits git's GIT_DIR / GIT_INDEX_FILE, and every
# `git init` / `git commit` in a temp dir then acts on the real repository. No suite wants them.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX
# t-0304: no host git setting reaches a fixture commit or tag. A host that signs (commit.gpgsign=true, gpg.program=<a signer>, set in its
# global config or through GIT_CONFIG_COUNT/KEY/VALUE, which outranks the global file) made every `git commit` in a fixture fail with 128.
# Always override, never keep the caller's value: the caller is the host.
unset GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT "${!GIT_CONFIG_KEY_@}" "${!GIT_CONFIG_VALUE_@}"
_GIT_FIXTURE_CFG="$(mktemp -d)/gitconfig"
printf '[user]\n\tname = canon-test\n\temail = canon-test@example.invalid\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n' > "$_GIT_FIXTURE_CFG"
export GIT_CONFIG_GLOBAL="$_GIT_FIXTURE_CFG" GIT_CONFIG_NOSYSTEM=1
# t-a4e8: the full-suite stamp runs in a clone with CANON_TICKETS_DIR=<project>/.tickets (complete-checklist.md step 3), so a fixture
# ticket would be looked up in the real project. A suite that needs it sets it per command.
unset CANON_TICKETS_DIR
# t-0391: skills.sh never registers a project in a temp folder, and it reads %TEMP%/%TMP% too (tools/skills/project.sh _in_system_temp).
# A Linux box that exports TEMP=/tmp TMP=/tmp (the Claude cloud image) made every /tmp scratch project unregistered, so the suites that
# pin TMPDIR to make registration hold still failed. Off Windows the suites' TMPDIR is the one temp folder; on Windows TEMP/TMP stay.
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) ;; *) unset TEMP TMP ;; esac
export CLAUDE_CONFIG_DIR="/nonexistent-canon-test-claude-config"
# t-eeb5: send-issue fetches origin's branch (the unrelated-history check), and test projects point origin at https://github.com/acme/app.git:
# no suite may reach GitHub. git may use only the file transport (local paths, and URLs a suite's insteadOf or git wrapper rewrites to
# one), so an https or ssh fetch fails at once. Not an insteadOf: `git remote get-url` would show it, and tkt reads the repo name there.
export GIT_ALLOW_PROTOCOL=file
TOOLS_DIR="$ROOT/tools"
# shellcheck disable=SC2034  # read by the suites that source this file
{
  TKT="$TOOLS_DIR/tkt"
  SPRINT="$TOOLS_DIR/sprint"
  SKILLS="$ROOT/tools/skills.sh"
  CANON_DEV="$ROOT/tools/canon-dev.sh"
}

# path_without <cmd> <linkdir> <path>: print <path> with <cmd> on none of it, for a suite that needs a host without it (t-3c34). Every folder
# that holds <cmd> gives way to <linkdir>, links to all its other entries (what <linkdir> already holds wins). -L beside -e: a dangling link
# reads as missing to -e, so a second folder with the same one (/usr/bin, then /bin) linked it again and ln failed.
path_without() {
  local cmd="$1" dest="$2" out="$2" d f n dirs; mkdir -p "$dest"
  IFS=: read -ra dirs <<<"$3"
  for d in "${dirs[@]}"; do
    if [[ -x "$d/$cmd" ]]; then
      for f in "$d"/*; do n="${f##*/}"; [[ "$n" == "$cmd" || -e "$dest/$n" || -L "$dest/$n" ]] || ln -s "$f" "$dest/$n" || return 1; done   # said here: set -e is off inside a caller's $(...)
    else out+=":$d"; fi
  done
  printf '%s\n' "$out"
}

# as_plain_user <command...>: run it so that file modes bind it. Root (a cloud container) ignores them through CAP_DAC_OVERRIDE, so a
# `chmod a-w` check showed nothing there; the child runs without that capability and gets the same refusal as any user (t-3c34).
as_plain_user() {
  if [[ "$(id -u)" == 0 ]]; then setpriv --bounding-set=-dac_override,-dac_read_search -- "$@"; else "$@"; fi
}

# link_real_bins <dir> <tool>...: symlink each tool into <dir>, for a suite that runs with PATH=<dir> only (t-a1e2). It links the first
# `type -aP` match that is not a `#!` script: a Claude cloud session puts Claude Code's rm-guard (`#!/bin/sh`) first on PATH, and it runs the
# next rm on PATH by name, which <dir> alone lacks (exit 127). When every match is a script it links the first and says so on stderr; a
# tool with no match is skipped. Always returns 0. type -aP, not type -a: this file's mktemp is a function (t-fff4); hash -r first, since
# for a command already run (hashed) bash's type -aP prints only the hashed path.
link_real_bins() {
  local dir="$1" tool p first hdr; shift
  for tool in "$@"; do
    first=""
    while IFS= read -r p; do
      [[ -n "$first" ]] || first="$p"
      hdr=""; IFS= read -r -n2 hdr < "$p" 2>/dev/null || true
      if [[ "$hdr" != "#!" ]]; then ln -sf "$p" "$dir/$tool"; continue 2; fi
    done < <(hash -r; type -aP "$tool" 2>/dev/null || true)
    if [[ -n "$first" ]]; then
      ln -sf "$first" "$dir/$tool"; echo "link_real_bins: $tool is a wrapper script (no binary on PATH)" >&2
    fi
  done
  return 0
}

# <output> <file> <evaluator|reviewer> — t-b2a9: every message about a missing or unverifiable gate report says a
# fresh subagent writes it and the file is never hand-made (tests/sprint.sh, tests/sprint-stale-report.sh).
assert_gate_notice() {
  assert_contains "$1" "Never create or edit $2 yourself"
  assert_contains "$1" "subagent_type \"canon-$3\""
  # t-0231: the step number is part of the notice (3 = evaluator, 2 = reviewer), so a wrong pointer is a test failure
  assert_contains "$1" "complete.md step $([[ "$3" == reviewer ]] && echo 2 || echo 3))"
}

# confirm_active: record the person's yes for the active sprint, if any (t-c9fb: sprint complete refuses without it); silent, never fails.
# A suite calls it right before a `sprint complete` that tests something else; the guard's own cases call confirm-close directly.
# confirm_active [<sprint binary>]: the same install's tkt names the active ticket.
# t-749b: it also stamps the full suite (`true`) at HEAD, unless a test wrote its own test-sh.log, as close_ready does for a gate: sprint complete now
# refuses without one (the stamp runs after the evaluator). A refused stamp (a dirty tree) is ignored: that close then tests something else.
confirm_active() {
  local s="${1:-$SPRINT}" a d; a="$("$(dirname "$s")/tkt" current 2>/dev/null | awk '{print $1}')" || true
  [[ -n "$a" ]] || return 0
  "$s" confirm-close "$a" >/dev/null 2>&1
  d="$PWD"; while [[ "$d" != / && ! -d "$d/.tickets/$a" ]]; do d="$(dirname "$d")"; done; d="$d/.tickets/$a/evidence"   # the project may sit inside a larger repo
  if [[ ! -e "$d/test-sh.log" || "$(sed -n 2p "$d/test-sh.log")" == '$ true' ]]; then
    "$s" evidence stamp "$a" test-sh -- true >/dev/null 2>&1 || true   # its own earlier stamp is re-taken at HEAD; a log a test wrote is left alone
  fi
  return 0
}

# pid_alive <pid>: running. A zombie (killed but unreaped) is dead: where PID 1 never reaps orphans (a Claude cloud container's
# process_api), `kill -0` still succeeds on one forever (t-90bc).
# Where ps has no `-o stat=` (Git Bash on Windows) it prints nothing and this is plain `kill -0`.
pid_alive() { kill -0 "$1" 2>/dev/null && [[ "$(ps -o stat= -p "$1" 2>/dev/null || true)" != Z* ]]; }

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  local expected="$1" actual="$2"
  [[ "$actual" == "$expected" ]] || fail "expected '$expected', got '$actual'"
}

assert_contains() {
  local haystack="$1" needle="$2"
  [[ "$haystack" == *"$needle"* ]] || fail "expected output to contain '$needle'; got: $haystack"
}

assert_file_exists() {
  [[ -f "$1" ]] || fail "expected file to exist: $1"
}

assert_dir_exists() {
  [[ -d "$1" ]] || fail "expected directory to exist: $1"
}

assert_grep() {
  local pattern="$1" file="$2"
  grep -qE "$pattern" "$file" || fail "expected $file to match $pattern"
}

assert_count() {
  local expected="$1" pattern="$2" file="$3" actual
  actual="$(grep -cF "$pattern" "$file" 2>/dev/null || true)"
  assert_eq "$expected" "$actual"
}

# t-9b2d: the board's sources as one text (app.html, then every static/*.css and *.js), so a grep
# test still finds a rule after the rule moves out of app.html. Usage: board_sources "$ROOT" > file
# t-565f: static/ also holds the Cockpit shell's cockpit-* files; they belong to shell_sources, not here.
board_sources() {
  local f
  cat "$1/tools/sprint-check-app/app.html"
  for f in "$1"/tools/sprint-check-app/static/*.css "$1"/tools/sprint-check-app/static/*.js; do
    case "${f##*/}" in cockpit-*|split-handle.js) continue ;; esac   # t-ccf5: split-handle.js is a pane resize handle (arrow keys on purpose), not the ticket modal
    if [[ -f "$f" ]]; then cat "$f"; fi
  done
}

# t-565f: the Cockpit shell's sources as one text (cockpit.html, then its static/cockpit-*.css and *.js).
# Usage: shell_sources "$ROOT" > file
shell_sources() {
  local f
  cat "$1/tools/sprint-check-app/cockpit.html"
  for f in "$1"/tools/sprint-check-app/static/cockpit-*.css "$1"/tools/sprint-check-app/static/cockpit-*.js; do
    if [[ -f "$f" ]]; then cat "$f"; fi
  done
}

# build_board <dir> — build canon-go (the board, t-bdb0) from this checkout to <dir>/canon-go-bin/canon-go and print that path (t-15d8: the only
# board). The same file name as an install's, so scripts/test.sh's leak check sees every test board. No Go is a failure, never a skip:
# a suite that silently stopped testing the board would still pass.
# An optional second argument is extra -ldflags (a test that needs a stamped build, e.g. -X main.daemonKey=...).
# t-bdb0: canon-go holds the daemon too, whose third-party modules a test that pinned HOME would download again into a read-only module
# cache under its temp home (network, and an rm -rf that fails): the build runs with the HOME this file was first sourced under,
# exported so a suite run from a suite that pinned HOME (tests/worktree-suites.sh) keeps it.
export _BUILD_BOARD_HOME="${_BUILD_BOARD_HOME:-${HOME:-}}"
build_board() {
  local out="$1/canon-go-bin/canon-go"
  command -v go >/dev/null 2>&1 || fail "build_board: go is required to build the board (tools/canon-go)"
  mkdir -p "$1/canon-go-bin"
  (cd "$ROOT/tools/canon-go" && HOME="$_BUILD_BOARD_HOME" go build ${2:+-ldflags "$2"} -o "$out" ./cmd/canon-go) || fail "build_board: go build of tools/canon-go/cmd/canon-go failed"
  printf '%s\n' "$out"
}

# cap_check <board> <name> [path] (t-19bb): the row's line from the board's cap meter against tools/caps.tsv; fails the test when the
# file is over its cap, cannot be measured, or has no row (a missing row must never read as "no cap").
cap_check() {
  local out rc=0; out="$("$1" caps --table "$ROOT/tools/caps.tsv" "${@:2}" 2>&1)" || rc=$?
  [[ $rc -eq 0 && "$out" == *" left" ]] || fail "cap: $out"
}

# spec_verdict <ticket dir> — t-2bfe: write a spec check's verdict, so `sprint approve` (which refuses until the spec check ran)
# approves in a fixture that is not about the spec check.
spec_verdict() { printf '# Spec check: %s\n\n## Verdict\nREADY — fixture\n' "$(basename "$1")" > "$1/spec-review.md"; }

# pin_plan <plan.md> — t-2bfe: tick the box and add the pin `sprint approve` writes (the real ## Approach digest, read with tools/sprint's
# own functions), for a fixture that needs an approved plan but is not about approving (approve needs a spec check and canon-go walk).
pin_plan() {
  local d; d="$( eval "$(sed -n '/^_acceptance_section()/,/^}/p;/^_approach_digest()/,/^}/p' "$SPRINT")"; _approach_digest "$1" )"
  [[ "$d" =~ ^[0-9a-f]{64}$ ]] || fail "pin_plan: no digest for $1"
  awk -v pin="Approved: sha256:$d 2026-11-25T00:00:00Z" '!done && /^[[:space:]]*[-*] \[[ xX]\] Plan approved/ { sub(/\[ \]/, "[x]"); print; print pin; done = 1; next } { print }' "$1" > "$1.pin" && mv "$1.pin" "$1"
}

# close_ready <ticket dir> — t-a4e8: every close step before the evaluator done, for a fixture that dispatches a gate but is not about
# the walk: the spec verdict, a Wrapup Gates row for each node whose produces is its row (read from pipeline.sh, the one list), a
# reviewer verdict, a fresh full-suite stamp and (t-0517: the reviewer refuses without one) a fresh pre-gate stamp. Run it from the project
# with HEAD committed; the plan's pin is pin_plan's.
close_ready() {
  local d="$1" g
  spec_verdict "$d"
  printf '# Review Notes\n\n## Verdict\nYES — fixture\n' > "$d/review-notes.md"
  { printf '\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n'
    for g in $("$TOOLS_DIR/pipeline.sh" resolve --full | awk -F'\t' '$12 == "acceptance.wrapup-row" { print $2 }'); do printf '| %s | ran | fixture |\n' "$g"; done
  } >> "$d/acceptance.md"
  "$SPRINT" evidence stamp "$(basename "$d")" test-sh -- true >/dev/null 2>&1 || fail "close_ready: the test-sh stamp failed"
  "$SPRINT" evidence stamp "$(basename "$d")" pre-gate -- true >/dev/null 2>&1 || fail "close_ready: the pre-gate stamp failed"
}

# use_fresh_board <dir> — build the board into <dir> and export SPRINT_CHECK_BIN to it (t-b62a: skills.sh's settings edits and
# sprint-headless run the board binary's helpers, and the fetched binary may be older than the tools under test).
use_fresh_board() {
  SPRINT_CHECK_BIN="$(build_board "$1")"; export SPRINT_CHECK_BIN
}

# old_schema_board <dir> — a canon-go from before t-9588's commit ids: `api schema` names no head or sha, and it drops a whole event
# that carries one, as the real one does for a field it does not know. Wraps $SPRINT_CHECK_BIN; prints the wrapper's path.
old_schema_board() {
  cat > "$1/old-schema-board" <<EOF
#!/usr/bin/env bash
export SPRINT_CHECK_NO_BROWSER=1
if [[ "\$1 \$2" == "api schema" ]]; then "$SPRINT_CHECK_BIN" "\$@" | grep -vE '"name": "(head|sha)"'; exit 0; fi
if [[ "\$1" == event ]]; then for a in "\$@"; do [[ "\$a" != head=* && "\$a" != sha=* ]] || exit 2; done; fi
exec "$SPRINT_CHECK_BIN" "\$@"
EOF
  chmod +x "$1/old-schema-board"; printf '%s\n' "$1/old-schema-board"
}

# event_line <kind> <ticket>: the newest event of that kind for that ticket in $CANON_HOME/events (t-f182), or nothing.
event_line() {
  cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F "\"kind\":\"$1\"" | grep -F "\"ticket\":\"$2\"" | tail -1 || true
}

# git_dir <repo-dir> / git_common_dir <repo-dir>: that checkout's git directory as an absolute, physical path (t-80fc). In a
# linked worktree .git is a FILE: per-worktree state (HEAD, index) is under git_dir, hooks, config and refs under git_common_dir.
# A test that needs a real checkout's git metadata asks git; never "$dir/.git/hooks".
git_dir() { (cd "$1" && cd "$(git rev-parse --git-dir)" && pwd -P); }
git_common_dir() { (cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd -P); }

make_project() {
  local dir
  dir="$(mktemp -d)"
  git -C "$dir" init -q
  printf '%s\n' "$dir"
}

# copy_canon_tree <dest> — copy canon's working tree (tracked + untracked-not-ignored files, as they are on disk) into <dest>,
# without .git. A test that writes under its root uses a copy instead of the checkout it runs in (t-1cfc), and still sees
# uncommitted edits.
copy_canon_tree() {
  local dest="$1"
  mkdir -p "$dest"
  (cd "$ROOT" && git ls-files -z --cached --others --exclude-standard \
    | while IFS= read -r -d '' f; do if [ -e "$f" ] || [ -L "$f" ]; then printf '%s\0' "$f"; fi; done \
    | tar -c --null -T - -f -) | tar -x -f - -C "$dest"
}

run_ok() {
  "$@"
}

# _etime_to_seconds <etime> — converts ps -o etime='s "[[dd-]hh:]mm:ss" format
# to a plain integer count of seconds. Portable across BSD (macOS) and GNU
# (Linux) ps, which both use this same format for -o etime.
_etime_to_seconds() {
  local etime="$1" days=0 rest hh mm ss
  if [[ "$etime" == *-* ]]; then
    days="${etime%%-*}"
    rest="${etime#*-}"
  else
    rest="$etime"
  fi
  IFS=: read -r a b c <<< "$rest"
  if [[ -n "$c" ]]; then
    hh="$a"; mm="$b"; ss="$c"
  else
    hh=0; mm="$a"; ss="$b"
  fi
  echo $(( 10#$days*86400 + 10#$hh*3600 + 10#$mm*60 + 10#$ss ))
}

# How ps shows a `python3 -` stub: as typed, as a versioned or full path, or (t-3f04) as a framework build's re-exec into Python.app,
# `.../Python.app/Contents/MacOS/Python -`, which Homebrew's Python 3.15 does. Anchored on a path boundary and the lone `-`, so a
# `python3 script.py` or a `mypython3 -` never matches; the age and cwd gates below still decide what is killed.
STUB_PROC_RE='(^|/)(python3(\.[0-9]+)?|Python) -$'

# sweep_stale_stub_processes [max_age_seconds] [root] — kills any bare
# `python3 -` process (t-2a71: the test-stub-daemon pattern spawned by
# `exec python3 - <<PY ... PY`, indistinguishable from anything else by argv
# alone) whose cwd is <root> (default: this repo's root) AND whose age
# exceeds max_age_seconds (default 300 — a generous ceiling above any single
# test run's real duration). A trap-based `cleanup EXIT` inside the test
# script itself cannot help here: it never runs at all if the process is
# SIGKILLed or its parent shell is torn down non-gracefully, which is exactly
# how these leak. Both gates are required — cwd alone would risk killing an
# unrelated python3 REPL a developer is running by hand in this same repo;
# age alone would risk killing a genuinely concurrent, still-legitimate test
# run's own live stub. On any doubt, this skips rather than kills — a missed
# sweep just means "still leaked, try again next run" (recoverable); a
# wrongful kill destroys someone's in-progress work (not recoverable).
sweep_stale_stub_processes() {
  command -v pgrep >/dev/null 2>&1 && command -v lsof >/dev/null 2>&1 || return 0
  local max_age="${1:-300}" root="${2:-$ROOT}"
  local pid etime secs cwd
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    etime="$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ')" || continue
    [[ -n "$etime" ]] || continue
    secs="$(_etime_to_seconds "$etime")"
    [[ "$secs" -gt "$max_age" ]] || continue
    cwd="$(lsof -p "$pid" 2>/dev/null | awk '$4=="cwd"{print $NF}')"
    [[ "$cwd" == "$root" ]] || continue
    kill "$pid" 2>/dev/null || true
  done < <(pgrep -f "$STUB_PROC_RE" 2>/dev/null || true)
}

# git_broken <dubious|missing> <scratch dir> <command...> — t-3208: run a command with git unusable while .git stays: not the
# owner, or no git on PATH (a folder of links to /bin and /usr/bin without it).
git_broken() {
  local mode="$1" d="$2/nogit-bin" b n; shift 2
  case "$mode" in
    dubious) env GIT_TEST_ASSUME_DIFFERENT_OWNER=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "$@" ;;
    missing)
      if [[ ! -d "$d" ]]; then
        mkdir -p "$d"
        for b in /bin/* /usr/bin/*; do n="${b##*/}"; [[ "$n" == git* || -e "$d/$n" ]] || ln -s "$b" "$d/$n"; done
      fi
      env PATH="$d" "$@" ;;
  esac
}

# damage_repo <orphan|dangling|index|bare|badref|detached> — t-8717: in a repository with a commit (the cwd), leave one git can
# only partly answer for: an orphan branch, HEAD naming a missing branch, a corrupt index, core.bare beside a work tree, a corrupt
# branch ref, a detached HEAD whose object is missing.
damage_repo() {
  case "$1" in
    orphan) git checkout -q --orphan damaged-orphan ;;
    dangling) git symbolic-ref HEAD refs/heads/damaged-nope ;;
    index) printf junk > .git/index ;;
    bare) git config core.bare true ;;
    badref) echo garbage > ".git/$(git symbolic-ref HEAD)" ;;
    detached) echo 1111111111111111111111111111111111111111 > .git/HEAD ;;
    *) fail "damage_repo: unknown state $1" ;;
  esac
}

# git_failing <arguments> <scratch dir> <command...> — t-8717: run a command whose every git call carrying <arguments> (whole words, in order) fails as git
# does (128, a fatal: line), and the rest run for real.
git_failing() {
  local arg="$1" d="$2/failing-git" real; shift 2
  real="$(command -v git)"
  mkdir -p "$d"
  printf '%s\n' '#!/usr/bin/env bash' '[[ " $* " != *" $SHIM_FAIL "* ]] || { echo "fatal: shim refused $SHIM_FAIL" >&2; exit 128; }' 'exec "$SHIM_GIT" "$@"' > "$d/git"
  chmod +x "$d/git"
  env PATH="$d:$PATH" SHIM_FAIL="$arg" SHIM_GIT="$real" "$@"
}

run_fail() {
  local output rc
  set +e
  output="$("$@" 2>&1)"
  rc=$?
  set -e
  [[ "$rc" -ne 0 ]] || fail "expected command to fail: $*"
  printf '%s\n' "$output"
}

# build_tickets_fixture <dir> — seeds <dir>/.tickets with t-placeholder (no
# plan approval, no Sign-off section) and t-ready (approved plan) — the
# minimal pair that exercises acceptance_has_items/plan_has_approach/
# plan_approved computation. Shared by sprint-check-server.sh and
# sprint-check-api.sh so both test against one fixture definition.
build_tickets_fixture() {
  local dir="$1"
  mkdir -p "$dir/.tickets/t-placeholder" "$dir/.tickets/t-ready"

  cat > "$dir/.tickets/t-placeholder/ticket.md" <<'EOF'
---
id: t-placeholder
status: open
type: task
priority: 2
created: 2026-06-08T00:00:00Z
---
# Placeholder plan
EOF
  cat > "$dir/.tickets/t-placeholder/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Has criteria

## Test Plan
- [x] Has tests
EOF
  cat > "$dir/.tickets/t-placeholder/plan.md" <<'EOF'
# Plan

## Approach
<!-- Describe how you will implement this. Keep this heading unchanged. -->

## Decisions
EOF

  cat > "$dir/.tickets/t-ready/ticket.md" <<'EOF'
---
id: t-ready
status: open
type: task
priority: 2
created: 2026-06-08T00:00:00Z
---
# Ready plan
EOF
  cat > "$dir/.tickets/t-ready/acceptance.md" <<'EOF'
# Acceptance

## Criteria
- [x] Has criteria

## Test Plan
- [x] Has tests
EOF
  cat > "$dir/.tickets/t-ready/plan.md" <<'EOF'
# Plan

## Sign-off
- [x] Plan approved

## Approach
Use the smallest board-side check that catches untouched templates.

## Decisions
EOF
}
