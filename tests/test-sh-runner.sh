#!/usr/bin/env bash
# test-sh-runner (t-2633) — scripts/test.sh's own behaviour: `--list` (the one list of suites; scripts/test-hermetic.sh reads it), and
# the timing table every run prints. The table runs on a copy of the real runner whose suite list is replaced by fakes, with go and
# node kept off PATH. Nothing touches the real tree.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

t="${TMPDIR:-/tmp}"; WORK="$(mktemp -d "${t%/}/test-sh-runner.XXXXXX")"; : > "$WORK/srv-pids"
trap 'while read -r p; do kill "$p" 2>/dev/null || true; done < "$WORK/srv-pids"; rm -rf "$WORK"' EXIT   # fake servers, by recorded PID
export SPRINT_CHECK_NO_BROWSER=1   # tests/no-browser-in-tests.sh reads a board binary spelling as a start; none starts here
export LC_ALL=C TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"

# --- --list ---------------------------------------------------------------------------------------------------------------------
LIST="$(bash "$ROOT/scripts/test.sh" --list)"
assert_eq "" "$(printf '%s\n' "$LIST" | sort | uniq -d)"                        # no suite listed twice
while IFS= read -r l; do [[ -e "$ROOT/$l" ]] || fail "test.sh --list names $l, which does not exist"; done <<< "$LIST"
# the dry pass reaches every invocation in the file: the .sh labels are the tests=( array, the .js labels every node line, plus the Go three
assert_eq "$(awk '/^tests=\(/{f=1;next} /^\)/{f=0} f' "$ROOT/scripts/test.sh" | grep -c 'tests/')" "$(printf '%s\n' "$LIST" | grep -c '\.sh$')"
assert_eq "$(grep -c '^  suite tests/[^ ]*\.js node "\$ROOT/tests/' "$ROOT/scripts/test.sh")" "$(printf '%s\n' "$LIST" | grep -c '\.js$')"
for g in tools/canon-go/internal/board tools/canon-go/internal/daemon; do assert_contains "$LIST" "$g"; done
assert_contains "$LIST" "tests/test-sh-runner.sh"
set +e; out="$(bash "$ROOT/scripts/test.sh" --help 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "usage: scripts/test.sh [--list]"
set +e; out="$(bash "$ROOT/scripts/test.sh" --bogus 2>&1)"; rc=$?; set -e; assert_eq 2 "$rc"; assert_contains "$out" "test.sh: unknown option --bogus"

# every SERIAL label is a --list label (a typo would quietly run that suite in the batch)
serial="$(awk '/^SERIAL=\(/{f=1; next} f && /^\)/{exit} f && !/^ *#/{print $1}' "$ROOT/scripts/test.sh")"
[[ -n "$serial" ]] || fail "test.sh: SERIAL lists no suite"
while IFS= read -r l; do grep -qxF "$l" <<< "$LIST" || fail "test.sh: SERIAL names $l, which --list does not"; done <<< "$serial"

# every LONGEST label is a --list label (t-b792): a renamed suite would quietly lose its early start
longest="$(sed -n '/^LONGEST=(/,/)$/p' "$ROOT/scripts/test.sh" | sed -e 's/^LONGEST=(//' -e 's/)$//' | tr -s ' ' '\n' | grep . || true)"
[[ -n "$longest" ]] || fail "test.sh: LONGEST lists no suite"
while IFS= read -r l; do grep -qxF "$l" <<< "$LIST" || fail "test.sh: LONGEST names $l, which --list does not"; done <<< "$longest"

# --- copies of the real runner with fake suites; go and node kept off PATH -----------------------------------------------------------
mkdir -p "$WORK/bin"
link_real_bins "$WORK/bin" bash sh python3 git sort head tail mktemp grep sed awk cat rm sleep dirname cut wc tr comm ps pgrep uniq basename env ls \
  xargs date mv mkdir touch nproc sysctl pkill kill

# --- t-a1e2: link_real_bins skips a '#!' wrapper (Claude Code's rm-guard in a cloud session runs the next rm on PATH by name) ----------
FIX="$WORK/fix"; CUT="$WORK/cut"; mkdir -p "$FIX" "$CUT"
# like the rm-guard: run the next rm on PATH after this one's own dir, builtins only (the cut PATH holds nothing else)
cat > "$FIX/rm" <<'EOF'
#!/bin/sh
own="${0%/*}"; rest="$PATH:"
while [ -n "$rest" ]; do d="${rest%%:*}"; rest="${rest#*:}"; [ "$d" = "$own" ] || { [ -x "$d/rm" ] && exec "$d/rm" "$@"; }; done
echo "rm: command not found" >&2; exit 127
EOF
chmod +x "$FIX/rm"
(PATH="$FIX:$PATH"; rm -f "$WORK/none"; link_real_bins "$CUT" rm)   # rm run first: hashed, as in a suite that already used it
: > "$WORK/victim"
set +e; env PATH="$CUT" rm "$WORK/victim"; rc=$?; set -e
assert_eq 0 "$rc"; [[ ! -e "$WORK/victim" ]] || fail "link_real_bins: rm under the cut PATH removed nothing"
IFS= read -r -n2 hdr < "$CUT/rm" || true
[[ "$hdr" != "#!" ]] || fail "link_real_bins linked the #! wrapper for rm: $(readlink "$CUT/rm")"
# every match a script: the first is linked and named on stderr; no match: nothing linked, exit 0 under set -e (a top-level call)
printf '#!/bin/sh\ntrue\n' > "$FIX/a1e2-only-script"; chmod +x "$FIX/a1e2-only-script"
err="$( (PATH="$FIX:$PATH"; link_real_bins "$CUT" a1e2-only-script) 2>&1 >/dev/null)"
assert_eq "$FIX/a1e2-only-script" "$(readlink "$CUT/a1e2-only-script")"
assert_eq "link_real_bins: a1e2-only-script is a wrapper script (no binary on PATH)" "$err"
link_real_bins "$CUT" a1e2-no-such-tool
[[ ! -e "$CUT/a1e2-no-such-tool" && ! -L "$CUT/a1e2-no-such-tool" ]] || fail "link_real_bins linked a tool with no match"
# both cut-down-PATH suites call the helper and keep no type -P link loop of their own
for f in tests/test-sh-runner.sh tests/pre-gate-check.sh; do
  if grep -nE 'type -P "\$[a-z]+"' "$ROOT/$f"; then fail "$f: a type -P link loop is back; call link_real_bins (t-a1e2)"; fi
  grep -qE '^link_real_bins "\$[A-Za-z_{}]+' "$ROOT/$f" || fail "$f: no link_real_bins call (t-a1e2)"
  # the call keeps stderr: a 2> would hide the wrapper warning (the call may continue on a following line)
  calls="$(awk '/^link_real_bins /{c=1} c{print; c=/\\$/}' "$ROOT/$f")"
  [[ "$calls" != *"2>"* ]] || fail "$f: link_real_bins call redirects stderr (t-a1e2)"
done
runner_copy() {   # runner_copy <dir> <suite...>: the real test.sh with its tests=( list replaced by the given suites
  local d="$1"; shift
  mkdir -p "$d/scripts" "$d/tests"
  { awk '/^tests=\(/{exit} {print}' "$ROOT/scripts/test.sh"; echo 'tests=('; for t in "$@"; do echo "  \"\$ROOT/$t\""; done; echo ')'
    awk 'f; /^tests=\(/{s=1} s && /^\)/{f=1}' "$ROOT/scripts/test.sh"; } > "$d/scripts/test.sh"
}

# A failing run: twelve timed suites, the slowest first, the failing one timed and marked, the run's own exit code kept.
T="$WORK/runner"; names=(tests/slow.sh); for k in 01 02 03 04 05 06 07 08 09 10; do names+=("tests/t$k.sh"); done; names+=(tests/bad.sh)
runner_copy "$T" "${names[@]}"
printf 'sleep 2\necho slow-ok\n' > "$T/tests/slow.sh"; printf 'sleep 1\necho bad-runs; exit 3\n' > "$T/tests/bad.sh"
for k in 01 02 03 04 05 06 07 08 09 10; do echo 'true' > "$T/tests/t$k.sh"; done
set +e; out="$(PATH="$WORK/bin" bash "$T/scripts/test.sh" 2>&1)"; rc=$?; set -e
assert_eq 3 "$rc"                                                                  # the failing suite's own code
assert_contains "$out" "==> tests/slow.sh"; assert_contains "$out" "slow-ok"; assert_contains "$out" "==> tests/bad.sh"
assert_contains "$out" "== suite times (s), in run order"; assert_contains "$out" "== total "; assert_contains "$out" "for 12 suite(s)"
slowest="$(printf '%s\n' "$out" | sed -n '/^== slowest 10 (s)$/,/^== total/p' | sed '1d;$d')"
assert_eq 10 "$(printf '%s\n' "$slowest" | wc -l | tr -d ' ')"
[[ "$(printf '%s\n' "$slowest" | head -1)" =~ ^[2-9]\ tests/slow\.sh$ ]] || fail "test.sh: slowest 10 must start with the slow suite: $slowest"
[[ "$out" =~ (^|$'\n')[1-9][0-9]*\ tests/bad\.sh\ \(failed\) ]] || fail "test.sh: the failing suite's time is missing or zero: $out"

# A passing run: exit 0, each go/node skip line printed once (never from the dry pass), and --list unchanged by go/node being absent.
P="$WORK/pass"; runner_copy "$P" tests/a.sh tests/b.sh
echo 'echo a-ran prompt=${GIT_TERMINAL_PROMPT-unset}' > "$P/tests/a.sh"; echo 'echo b-ran' > "$P/tests/b.sh"
set +e; out="$(GIT_TERMINAL_PROMPT=1 PATH="$WORK/bin" bash "$P/scripts/test.sh" 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "a-ran"; assert_contains "$out" "b-ran"; assert_contains "$out" "All tests passed."
# t-9791: the runner forces git never to prompt on the tty: a prompt from the background batch group stops the whole group on a pty (board Check & merge)
assert_contains "$out" "a-ran prompt=0"
for skipped_line in "==> tools/canon-go/internal/board skipped (go absent)" \
  "==> tools/canon-go/internal/daemon skipped (go absent)" "==> desktop skipped (go absent)" "==> tests/sprint-check-gherkin.js skipped (node absent)"; do
  assert_eq 1 "$(printf '%s\n' "$out" | grep -cxF "$skipped_line")"
done
set +e; out="$(PATH="$WORK/bin" bash "$P/scripts/test.sh" --list 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_eq 28 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"; [[ "$out" != *"==>"* ]] || fail "--list printed a run line: $out"

# --- t-f869: a Cockpit session's env (COCKPIT_*, CANON_BOARD_WAIT_SECS, CANON_NO_BROWSER) never reaches a suite, in any run mode -------
# This suite may itself run from a session (bash tests/test-sh-runner.sh): clear the caller's own first, so each run sees only the probe values.
for _v in $(compgen -e); do case "$_v" in COCKPIT_*|CANON_BOARD_WAIT_SECS|CANON_NO_BROWSER) unset "$_v" ;; esac; done
V="$WORK/env"; runner_copy "$V" tests/a.sh tests/b.sh
echo 'echo "probe ${COCKPIT_SESSION-unset} ${COCKPIT_FUTURE_X-unset} ${CANON_BOARD_WAIT_SECS-unset} ${CANON_NO_BROWSER-unset} ${KEEP_ME-unset}"' > "$V/tests/a.sh"
echo true > "$V/tests/b.sh"
for mode in "--jobs 2" "--jobs 1" "--only tests/a.sh"; do
  set +e; out="$(COCKPIT_SESSION=s-ab12-9 COCKPIT_FUTURE_X=7 CANON_BOARD_WAIT_SECS=3 CANON_NO_BROWSER=1 KEEP_ME=1 PATH="$WORK/bin" \
    bash "$V/scripts/test.sh" $mode 2>&1)"; rc=$?; set -e
  assert_eq 0 "$rc"
  # every session variable dropped, KEEP_ME kept; the dropped names (sorted) in one setup line
  [[ "$(printf '%s\n' "$out" | grep -cx 'probe unset unset unset unset 1')" == 1 ]] || fail "t-f869: a suite saw a session variable ($mode): $(grep '^probe ' <<< "$out")"
  [[ "$(printf '%s\n' "$out" | grep -cxF '# setup: dropped session env: CANON_BOARD_WAIT_SECS CANON_NO_BROWSER COCKPIT_FUTURE_X COCKPIT_SESSION')" == 1 ]] \
    || fail "t-f869: no single dropped-env line naming the four ($mode): $(grep 'dropped session env' <<< "$out" || echo none)"
  [[ "$out" != *"s-ab12-9"* ]] || fail "test.sh printed a dropped variable's value ($mode): $out"
done
set +e; out="$(KEEP_ME=1 PATH="$WORK/bin" bash "$V/scripts/test.sh" --jobs 2 2>&1)"; rc=$?; set -e   # none set: no line
assert_eq 0 "$rc"; assert_eq 1 "$(printf '%s\n' "$out" | grep -cx 'probe unset unset unset unset 1')"
[[ "$out" != *"dropped session env"* ]] || fail "test.sh printed a dropped-env line with no session variable set: $out"
set +e; with="$(COCKPIT_SESSION=s-ab12-9 CANON_NO_BROWSER=1 bash "$ROOT/scripts/test.sh" --list 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_eq "$LIST" "$with"                                     # --list unchanged by the variables

# --- t-abb1: the parallel run -----------------------------------------------------------------------------------------------------
X="$WORK/par"; runner_copy "$X" tests/a.sh tests/b.sh tests/c.sh tests/d.sh tests/e.sh tests/f.sh
printf 'sleep 2; echo A-out\n' > "$X/tests/a.sh"                          # slow, and first
printf 'echo B-out; exit 4\n' > "$X/tests/b.sh"                           # the first failure
printf 'echo C-out\n' > "$X/tests/c.sh"                                    # must still run
printf 'echo D-out; exit 5\n' > "$X/tests/d.sh"                           # a second failure
printf 'echo e > "$TMPDIR/shared"; sleep 1; [ "$(cat "$TMPDIR/shared")" = e ] && echo E-ok\n' > "$X/tests/e.sh"   # a fixed temp name ...
printf 'echo f > "$TMPDIR/shared"; sleep 1; [ "$(cat "$TMPDIR/shared")" = f ] && echo F-ok\n' > "$X/tests/f.sh"   # ... in two suites
set +e; out="$(PATH="$WORK/bin" bash "$X/scripts/test.sh" --jobs 4 2>&1)"; rc=$?; set -e
assert_eq 4 "$rc"                                                                  # the first failing suite's code, in list order
for t in a b c d e f; do assert_eq 1 "$(printf '%s\n' "$out" | grep -cx "==> tests/$t.sh")"; done   # every suite exactly once
heads="$(printf '%s\n' "$out" | grep '^==> tests/[a-f]\.sh$' | tr '\n' ' ')"
assert_eq "==> tests/a.sh ==> tests/b.sh ==> tests/c.sh ==> tests/d.sh ==> tests/e.sh ==> tests/f.sh " "$heads"   # list order, slow a.sh first
assert_contains "$out" "==> tests/a.sh"$'\n'"A-out"$'\n'"==> tests/b.sh"$'\n'"B-out"   # each suite's output under its own header
assert_contains "$out" "C-out"; assert_contains "$out" "E-ok"; assert_contains "$out" "F-ok"
assert_contains "$out" "FAILED: tests/b.sh (exit 4)"$'\n'"FAILED: tests/d.sh (exit 5)"
assert_contains "$out" "0 tests/b.sh (failed)"; [[ "$out" != *"tests/c.sh (failed)"* ]] || fail "a passing suite was marked failed"
# shellcheck disable=SC2010  # a listing of the run folder names, for the failure message only
assert_eq "" "$(ls "$TMPDIR" | grep '^test-sh-run\.' || true)"                    # the run folder is removed
# a TMPDIR ending in "/" (macOS's own) gives no suite a "//" path; t.TempDir() keeps it, filepath.Join drops it (cockpit-daemon failed)
T2="$WORK/slash"; runner_copy "$T2" tests/a.sh tests/b.sh; echo 'echo "dir=$TMPDIR"' > "$T2/tests/a.sh"; echo true > "$T2/tests/b.sh"
set +e; out="$(TMPDIR="$TMPDIR/" PATH="$WORK/bin" bash "$T2/scripts/test.sh" --jobs 2 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "dir=$TMPDIR/test-sh-run."; [[ "$out" != *"//"* ]] || fail "a suite's TMPDIR has a //: $out"
# --jobs 1: the sequential run stops at the first failure
set +e; out="$(PATH="$WORK/bin" bash "$X/scripts/test.sh" --jobs 1 2>&1)"; rc=$?; set -e
assert_eq 4 "$rc"; assert_contains "$out" "B-out"; [[ "$out" != *"C-out"* ]] || fail "--jobs 1 ran past the first failure"
for bad in "--jobs 0" "--jobs x" "--jobs" "--jobs -1" "--jobs 5x"; do
  set +e; out="$(PATH="$WORK/bin" bash "$X/scripts/test.sh" $bad 2>&1)"; rc=$?; set -e
  assert_eq 2 "$rc"; assert_contains "$out" "test.sh: --jobs needs a positive number"
done
# t-b792: the suites named in LONGEST start first, whatever their place in list order; each still runs once and prints in list order
L2="$WORK/longest"; runner_copy "$L2" tests/a.sh tests/b.sh tests/c.sh tests/canon-update.sh tests/sprint.sh
mkdir -p "$L2/mark"
for t in a b c; do printf 'echo %s >> "$MARK/order"; echo %s-out\n' "$t" "$t" > "$L2/tests/$t.sh"; done
printf 'echo canon-update >> "$MARK/order"; sleep 1; echo cu-out\n' > "$L2/tests/canon-update.sh"
printf 'echo sprint >> "$MARK/order"; sleep 1; echo sp-out\n' > "$L2/tests/sprint.sh"
set +e; out="$(MARK="$L2/mark" PATH="$WORK/bin" bash "$L2/scripts/test.sh" --jobs 2 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"
first2="$(head -n 2 "$L2/mark/order" | sort | tr '\n' ' ')"
assert_eq "canon-update sprint " "$first2"                                         # the two LONGEST suites started before a, b and c
assert_eq 5 "$(wc -l < "$L2/mark/order" | tr -d ' ')"                              # every suite ran, once
heads="$(printf '%s\n' "$out" | grep -E '^==> tests/[a-z-]+\.sh$' | tr '\n' ' ')"   # exact suite headers: the "skipped (node absent)" line is not one
assert_eq "==> tests/a.sh ==> tests/b.sh ==> tests/c.sh ==> tests/canon-update.sh ==> tests/sprint.sh " "$heads"   # printed in list order
# SERIAL: a listed suite runs alone after the batch; the others mark themselves running while they run
Z="$WORK/ser"; runner_copy "$Z" tests/p1.sh tests/s.sh tests/p2.sh tests/p3.sh
awk '/^SERIAL=\(/{print "SERIAL=(tests/s.sh)"; f=1} f{if (/^\)/) f=0; next} {print}' "$Z/scripts/test.sh" > "$Z/t" && mv "$Z/t" "$Z/scripts/test.sh"
grep -q '^SERIAL=(tests/s.sh)' "$Z/scripts/test.sh" || fail "could not set SERIAL in the runner copy"
mkdir -p "$WORK/running"
for t in p1 p2 p3; do printf 'touch "%s/running/%s"; sleep 1; rm "%s/running/%s"; echo %s-ok\n' "$WORK" "$t" "$WORK" "$t" "$t" > "$Z/tests/$t.sh"; done
printf 'if [ -n "$(ls "%s/running")" ]; then echo "S-overlapped: $(ls "%s/running")"; exit 7; fi; echo S-alone\n' "$WORK" "$WORK" > "$Z/tests/s.sh"
set +e; out="$(PATH="$WORK/bin" bash "$Z/scripts/test.sh" --jobs 4 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "S-alone"; assert_contains "$out" "p1-ok"; assert_contains "$out" "p3-ok"
assert_contains "$out" "==> tests/sprint-check-gherkin.js skipped (node absent)"$'\n'"==> tests/s.sh"$'\n'"S-alone"   # a SERIAL suite prints after the batch

# the default worker count: the CPU count (nproc), at most 8; a count that is not a number runs one at a time. Each suite records how
# many suites it saw running at once (it stays ~2 s, so every suite started together is seen).
C="$WORK/cpus"; cs=(); for k in 01 02 03 04 05 06 07 08 09 10; do cs+=("tests/c$k.sh"); done; runner_copy "$C" "${cs[@]}"; mkdir -p "$WORK/live"
for k in 01 02 03 04 05 06 07 08 09 10; do
  printf 'touch "%s/live/%s"; m=0; for _ in 1 2 3 4 5 6 7 8 9 10; do n=$(ls "%s/live" | wc -l); [ "$n" -gt "$m" ] && m=$n; sleep 0.2; done; rm "%s/live/%s"; echo "seen=$m"\n' \
    "$WORK" "$k" "$WORK" "$WORK" "$k" > "$C/tests/c$k.sh"
done
for want in "3 3" "20 8"; do
  mkdir -p "$WORK/cpu-${want%% *}"; printf '#!/bin/sh\necho %s\n' "${want%% *}" > "$WORK/cpu-${want%% *}/nproc"; chmod +x "$WORK/cpu-${want%% *}/nproc"
  set +e; out="$(PATH="$WORK/cpu-${want%% *}:$WORK/bin" bash "$C/scripts/test.sh" 2>&1)"; rc=$?; set -e
  assert_eq 0 "$rc"; assert_eq "${want#* }" "$(printf '%s\n' "$out" | sed -n 's/^seen= *//p' | sort -n | tail -1)"
done
for v in abc x4 4x; do   # not a whole number: one at a time, so the run stops at the first failure
  mkdir -p "$WORK/cpu-$v"; printf '#!/bin/sh\necho %s\n' "$v" > "$WORK/cpu-$v/nproc"; chmod +x "$WORK/cpu-$v/nproc"
  set +e; out="$(PATH="$WORK/cpu-$v:$WORK/bin" bash "$X/scripts/test.sh" 2>&1)"; rc=$?; set -e
  assert_eq 4 "$rc"; [[ "$out" != *"C-out"* ]] || fail "nproc $v: the run was not one at a time"
done
# skip lines ahead of other suites (go absent, node present): every later suite still runs
N="$WORK/node"; runner_copy "$N" tests/a.sh; echo 'echo a-ran' > "$N/tests/a.sh"
mkdir -p "$WORK/nodebin"; printf '#!/bin/sh\necho "node-ran $(basename "$1")"\n' > "$WORK/nodebin/node"; chmod +x "$WORK/nodebin/node"
set +e; out="$(PATH="$WORK/nodebin:$WORK/bin" bash "$N/scripts/test.sh" --jobs 4 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "==> tools/canon-go/internal/daemon skipped (go absent)"$'\n'"==> desktop skipped (go absent)"$'\n'"==> tests/sprint-check-gherkin.js"$'\n'"node-ran sprint-check-gherkin.js"
assert_contains "$out" "node-ran sprint-check-api-scoping.js"
# an interrupted run stops every process its suites started (not only xargs's own workers) and removes its folder
I="$WORK/int"; runner_copy "$I" tests/a.sh tests/b.sh; mkdir -p "$WORK/int-tmp"
printf 'sleep 60 & echo $! > "%s/int-child"; echo $$ > "%s/int-suite"; wait\n' "$WORK" "$WORK" > "$I/tests/a.sh"; echo 'true' > "$I/tests/b.sh"
TMPDIR="$WORK/int-tmp" PATH="$WORK/bin" bash "$I/scripts/test.sh" --jobs 2 > "$WORK/int-out" 2>&1 & ipid=$!
for _ in $(seq 100); do [[ -s "$WORK/int-suite" ]] && break; sleep 0.1; done
[[ -s "$WORK/int-suite" ]] || fail "the interrupted run's suite never started: $(cat "$WORK/int-out")"
kill -TERM "$ipid"; wait "$ipid" 2>/dev/null || true; sleep 1
left=""
for f in int-suite int-child; do
  if pid_alive "$(cat "$WORK/$f")"; then kill "$(cat "$WORK/$f")" 2>/dev/null || true; left+=" $f"; fi
done
[[ -z "$left" ]] || fail "an interrupted run left suite processes running:$left"
assert_eq "" "$(ls "$WORK/int-tmp")"                                              # the run folder is removed

# --- the two timing-table gaps t-2633's last evaluator found -----------------------------------------------------------------------
# a passing sequential run marks nothing failed (CURRENT is cleared after each suite)
set +e; out="$(PATH="$WORK/bin" bash "$P/scripts/test.sh" --jobs 1 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; [[ "$out" != *"(failed)"* ]] || fail "a passing --jobs 1 run printed a failed row: $out"
assert_eq 1 "$(printf '%s\n' "$out" | grep -cxF "==> tools/canon-go/internal/daemon skipped (go absent)")"   # the sequential run prints skips too
# the slowest 10 are sorted, even when the slow suite runs last
L="$WORK/late"; runner_copy "$L" tests/q1.sh tests/q2.sh tests/q3.sh
echo 'true' > "$L/tests/q1.sh"; echo 'sleep 1' > "$L/tests/q2.sh"; echo 'sleep 2' > "$L/tests/q3.sh"
for j in 1 4; do
  set +e; out="$(PATH="$WORK/bin" bash "$L/scripts/test.sh" --jobs "$j" 2>&1)"; rc=$?; set -e
  assert_eq 0 "$rc"
  assert_eq "tests/q3.sh tests/q2.sh tests/q1.sh" "$(printf '%s\n' "$out" | sed -n '/^== slowest 10 (s)$/,/^== total/p' | sed '1d;$d' | awk '{print $2}' | tr '\n' ' ' | sed 's/ $//')"
done

# --- t-72e9: the leak check counts only servers this run started -------------------------------------------------------------------
# A fake board server (its command line matches the real check's pattern), started in a subshell so it is orphaned at once, or under a
# wrapper that outlives the suite. A suite that leaks one with the run's own CANON_TEST_RUN fails the run; one with no marker, or another
# run's, stands for a server started by anything else on the machine (a concurrent board spec, your own board) and must not.
# t-15d8: the real Go board. Not a relabelled `sleep`: macOS hides the environment of Apple's own binaries from ps -E, so the run marker
# could never be read and every leak would pass. The board refuses port 0 (t-f4ea): each one starts its search 20 ports after the last.
O="$WORK/orph"; runner_copy "$O" tests/a.sh; FAKE_BOARD="$(build_board "$O/tools")"
LEAK_PORT=$((20000 + RANDOM % 10000))
leak() {   # leak <env prefix>: a suite line that orphans a fake server under that environment and records its PID
  LEAK_PORT=$((LEAK_PORT + 20))
  printf '( %s SPRINT_CHECK_NO_BROWSER=1 "%s" %s >/dev/null 2>&1 & echo $! >> "%s/srv-pids"; echo $! > "%s/last-pid" )\n' "$1" "$FAKE_BOARD" "$LEAK_PORT" "$WORK" "$WORK"
}
echo 'echo "marker=$CANON_TEST_RUN"' > "$O/tests/a.sh"   # each run's own value: set, and not another run's
m1="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs 1 2>&1 | sed -n 's/^marker=//p')"
m2="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs 1 2>&1 | sed -n 's/^marker=//p')"
[[ -n "$m1" && -n "$m2" && "$m1" != "$m2" ]] || fail "test.sh: CANON_TEST_RUN must be set and differ per run: '$m1' '$m2'"
for j in 1 2; do
  leak "" > "$O/tests/a.sh"
  set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs "$j" 2>&1)"; rc=$?; set -e
  assert_eq 1 "$rc"; assert_contains "$out" "FAIL: the test run left sprint-check servers running (PIDs): $(cat "$WORK/last-pid")"
  # not orphaned: a leaked wrapper still waits on it, so its parent is not PID 1; it is still this run's leak
  LEAK_PORT=$((LEAK_PORT + 20))
  printf '( sh -c '"'"'SPRINT_CHECK_NO_BROWSER=1 "%s" %s >/dev/null 2>&1 & echo $! >> "%s/srv-pids"; echo $! > "%s/last-pid"; wait'"'"' >/dev/null 2>&1 & echo $! >> "%s/srv-pids" )\n' \
    "$FAKE_BOARD" "$LEAK_PORT" "$WORK" "$WORK" "$WORK" > "$O/tests/a.sh"
  set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs "$j" 2>&1)"; rc=$?; set -e
  [[ "$(ps -o ppid= -p "$(cat "$WORK/last-pid")" | tr -d ' ')" != 1 ]] || fail "the wrapped fake server was orphaned: the case tests nothing"
  # the live wrapper (its command line names the server too) is listed beside the server on Linux: the server's PID must be one of them
  assert_eq 1 "$rc"; assert_contains "$out" "FAIL: the test run left sprint-check servers running (PIDs):"
  [[ " $(printf '%s\n' "$out" | sed -n 's/^FAIL: the test run left sprint-check servers running (PIDs): //p') " == *" $(cat "$WORK/last-pid") "* ]] || fail "the wrapped fake server $(cat "$WORK/last-pid") was not named as leaked: $out"
  { leak "env -u CANON_TEST_RUN"; leak 'CANON_TEST_RUN="${CANON_TEST_RUN}x"'; } > "$O/tests/a.sh"   # no marker; another run's (a longer value)
  set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs "$j" 2>&1)"; rc=$?; set -e
  assert_eq 0 "$rc"; [[ "$out" != *"left sprint-check servers"* ]] || fail "--jobs $j: a server this run did not start failed it: $out"
done
assert_eq 10 "$(wc -l < "$WORK/srv-pids" | tr -d ' ')"
while read -r p; do kill "$p" 2>/dev/null || true; done < "$WORK/srv-pids"; sleep 0.5
while read -r p; do ! pid_alive "$p" || fail "fake server $p still running"; done < "$WORK/srv-pids"

# t-acfa: a suite that writes the user's project registry ($HOME/.config/canon/projects, which uninstall walks and edits) fails
# the run, naming the file and each added line, even when every suite passes; a run that leaves it alone passes. A scratch HOME
# stands in for the user's.
for mode in writes clean; do
  G="$WORK/reg-$mode"; runner_copy "$G" tests/ok.sh
  mkdir -p "$G/home/.config/canon"; printf '/Users/x/real-project\n' > "$G/home/.config/canon/projects"
  if [[ "$mode" == writes ]]; then printf 'echo /Users/x/scratch-project >> "$HOME/.config/canon/projects"\n' > "$G/tests/ok.sh"
  else echo 'true' > "$G/tests/ok.sh"; fi
  set +e; out="$(HOME="$G/home" PATH="$WORK/bin" bash "$G/scripts/test.sh" 2>&1)"; rc=$?; set -e
  if [[ "$mode" == writes ]]; then
    assert_eq 1 "$rc"
    assert_contains "$out" "FAIL: the test run changed your project registry $G/home/.config/canon/projects"
    assert_contains "$out" "  added:   /Users/x/scratch-project"
  else
    assert_eq 0 "$rc"; [[ "$out" != *"changed your project registry"* ]] || fail "a run that left the registry alone was failed: $out"
  fi
done

# t-2ce8: --only <label> runs just those suites (both runners), exits with a failing one's code, refuses an unknown label, and never
# passes when a wanted suite could not run (go/node absent); the evidence `covered` rule for a full-suite log depends on this
O="$WORK/only"; runner_copy "$O" tests/a.sh tests/b.sh tests/c.sh
printf 'echo a-ran\n' > "$O/tests/a.sh"; printf 'echo b-ran\n' > "$O/tests/b.sh"; printf 'echo c-ran; exit 5\n' > "$O/tests/c.sh"
for j in 4 1; do
  set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs "$j" --only tests/b.sh 2>&1)"; rc=$?; set -e
  assert_eq 0 "$rc"; assert_contains "$out" "b-ran"; assert_contains "$out" "All tests passed."; assert_contains "$out" "for 1 suite(s)"
  [[ "$out" != *a-ran* && "$out" != *c-ran* && "$out" != *"skipped ("* ]] || fail "test.sh --only ran or printed another suite (jobs $j): $out"
  set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs "$j" --only tests/c.sh --only tests/a.sh 2>&1)"; rc=$?; set -e
  assert_eq 5 "$rc"; assert_contains "$out" "a-ran"; assert_contains "$out" "c-ran"; [[ "$out" != *b-ran* ]] || fail "test.sh --only ran tests/b.sh (jobs $j): $out"
done
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --only tests/a.sh --only tests/nope.sh 2>&1)"; rc=$?; set -e
assert_eq 2 "$rc"; assert_contains "$out" "--only tests/nope.sh is not a suite label"; [[ "$out" != *a-ran* ]] || fail "test.sh ran suites before refusing an unknown label: $out"
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --only 2>&1)"; rc=$?; set -e; assert_eq 2 "$rc"; assert_contains "$out" "--only needs a suite label"
# t-1941: an OPTIONAL suite (canon's tests/bench-vs-plain.sh). Prod path: the full-suite stamp never starts it; --only (what the pre-commit
# hook runs for the paths tests/suite-map.txt maps to it) does. The real list's entry is swapped for a fixture suite.
grep -qxF '  "$ROOT/tests/bench-vs-plain.sh"' "$O/scripts/test.sh" || fail "t-1941: fixture: the runner's OPTIONAL list has no bench-vs-plain line"
sed -i.bak 's#^  "\$ROOT/tests/bench-vs-plain\.sh"$#  "$ROOT/tests/opt.sh"#' "$O/scripts/test.sh" && rm -f "$O/scripts/test.sh.bak"
printf 'echo opt-ran\n' > "$O/tests/opt.sh"; printf 'echo c-ran\n' > "$O/tests/c.sh"
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --list-optional)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_eq "tests/opt.sh" "$out"   # covering-suites.sh treats a failing --list-optional as a broken runner
[[ "$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --list)" != *opt.sh* ]] || fail "t-1941: --list printed an OPTIONAL suite"
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --jobs 2 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "for 3 suite(s)"; [[ "$out" != *opt-ran* ]] || fail "t-1941: a full run started an OPTIONAL suite: $out"
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --only tests/opt.sh --only tests/a.sh 2>&1)"; rc=$?; set -e
assert_eq 0 "$rc"; assert_contains "$out" "opt-ran"; assert_contains "$out" "a-ran"; assert_contains "$out" "for 2 suite(s)"
set +e; out="$(PATH="$WORK/bin" bash "$O/scripts/test.sh" --only tools/canon-go/internal/board 2>&1)"; rc=$?; set -e
assert_eq 2 "$rc"; assert_contains "$out" "FAIL: --only asked for 1 suite(s), 0 ran"; [[ "$out" != *"All tests passed."* ]] || fail "test.sh passed an --only run that ran nothing: $out"

# t-e042: a suite that drops the run's CANON_HOME pin and writes an event naming a project inside the run folder fails the run (exit 1,
# the count and the first line printed); events for other projects, a missing log folder and a read-only look at an existing file pass.
# Each inner run is started with `env -u CANON_HOME HOME=...`, so its watched log is $WORK/home/.canon/events, never this run's folder.
# Protects the release's full-suite stamp and every metric read from the event log.
LK="$WORK/leak"; runner_copy "$LK" tests/leak.sh
leakrun() { set +e; out="$(env -u CANON_HOME HOME="$WORK/home" PATH="$WORK/bin" bash "$LK/scripts/test.sh" --jobs "$1" 2>&1)"; rc=$?; set -e; }
EV="$WORK/home/.canon/events"; DAY="$EV/2026-11-27.jsonl"; OLD='{"kind":"x","project":"/Users/x/real"}'
for j in 1 2; do
  # (a) a fixture drops the pin and appends a line whose project is its own TMPDIR (pwd -P form) to today's file
  rm -rf "${WORK:?}/home"; mkdir -p "$EV"; echo "$OLD" > "$DAY"
  printf '%s\n' 'unset CANON_HOME' 'f="$HOME/.canon/events/2026-11-27.jsonl"' \
    'printf "{\"kind\":\"gate.rejected\",\"project\":\"%s/repo\"}\n" "$(cd "$TMPDIR" && pwd -P)" >> "$f"' > "$LK/tests/leak.sh"
  leakrun "$j"; assert_eq 1 "$rc"; assert_contains "$out" "test-sh: 1 event(s) leaked into $WORK/home/.canon"; assert_contains "$out" '"kind":"gate.rejected"'
  # (b) a line for a project outside the run folder (the user's board writing meanwhile) never fails the run
  printf '%s\n' 'f="$HOME/.canon/events/2026-11-27.jsonl"' 'echo "{\"kind\":\"x\",\"project\":\"/Users/x/other/repo\"}" >> "$f"' > "$LK/tests/leak.sh"
  leakrun "$j"; assert_eq 0 "$rc"; [[ "$out" != *"leaked into"* ]] || fail "--jobs $j: an outside project failed the run: $out"
  # (c) the leak goes to a file that did not exist when the run started (a new day)
  printf '%s\n' 'f="$HOME/.canon/events/new-day-$$.jsonl"' \
    'printf "{\"kind\":\"gate.rejected\",\"project\":\"%s/repo\"}\n" "$(cd "$TMPDIR" && pwd -P)" > "$f"' > "$LK/tests/leak.sh"
  leakrun "$j"; assert_eq 1 "$rc"; assert_contains "$out" "test-sh: 1 event(s) leaked into"
  # (d) no watched log folder at all
  rm -rf "${WORK:?}/home"; echo 'true' > "$LK/tests/leak.sh"
  leakrun "$j"; assert_eq 0 "$rc"; assert_contains "$out" "All tests passed."
  # (e) the check only reads: an existing file is byte for byte what it was, plus the fixture's own append
  mkdir -p "$EV"; printf '%s\n' "$OLD" "$OLD" > "$DAY"; before="$(cksum < "$DAY")"
  leakrun "$j"; assert_eq 0 "$rc"; assert_eq "$before" "$(cksum < "$DAY")"; assert_eq 2 "$(wc -l < "$DAY" | tr -d ' ')"
  printf '%s\n' 'echo "{\"kind\":\"x\",\"project\":\"/Users/x/other\"}" >> "$HOME/.canon/events/2026-11-27.jsonl"' > "$LK/tests/leak.sh"
  leakrun "$j"; assert_eq 0 "$rc"; assert_eq "$(printf '%s\n%s\n%s\n' "$OLD" "$OLD" '{"kind":"x","project":"/Users/x/other"}' | cksum)" "$(cksum < "$DAY")"
  # (f) a watched file that cannot be read
  if [[ "$(id -u)" == 0 ]]; then echo "skip (f): root"
  else
    echo 'true' > "$LK/tests/leak.sh"; chmod 000 "$DAY"
    leakrun "$j"; chmod 644 "$DAY"; assert_eq 1 "$rc"; assert_contains "$out" "test-sh: cannot read event log $DAY: leak check not run"
  fi
done
# a caller that pins CANON_HOME elsewhere still has $HOME/.canon/events watched: a suite that unsets the pin writes there
for j in 1 2; do
  rm -rf "${WORK:?}/home" "${WORK:?}/pinned"; mkdir -p "$EV" "$WORK/pinned"
  printf '%s\n' 'unset CANON_HOME' 'f="$HOME/.canon/events/2026-11-27.jsonl"' \
    'printf "{\"kind\":\"gate.rejected\",\"project\":\"%s/repo\"}\n" "$(cd "$TMPDIR" && pwd -P)" >> "$f"' > "$LK/tests/leak.sh"
  set +e; out="$(env CANON_HOME="$WORK/pinned" HOME="$WORK/home" PATH="$WORK/bin" bash "$LK/scripts/test.sh" --jobs "$j" 2>&1)"; rc=$?; set -e
  assert_eq 1 "$rc"; assert_contains "$out" "test-sh: 1 event(s) leaked into $WORK/home/.canon"
done
rm -rf "${WORK:?}/home"

echo "test-sh-runner: ok"
