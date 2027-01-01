#!/usr/bin/env bash
# run-board-spec-isolation (t-2992) — tests/run-board-spec.sh keeps a spec board away from the real Cockpit daemon and never lets a
# leak look clean: the board's COCKPIT_STATE_DIR is inside its copy and its COCKPIT_DAEMON_BIN names no file, and a process left
# from the copy exits 2 even when the guard fails too. rsync, go, curl and npx are stubs on PATH (no browsers, no board).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/tests/helpers.sh"
t="${TMPDIR:-/tmp}"; WORK="$(mktemp -d "${t%/}/rbsi-test.XXXXXX")"; WORK="$(cd "$WORK" && pwd -P)"
kill_leaks() {   # only the PIDs the npx stub recorded for the processes it leaked on purpose
  if [ -s "$WORK/leakpids" ]; then while read -r p; do kill "$p" 2>/dev/null || true; done < "$WORK/leakpids"; fi
  : > "$WORK/leakpids"
}
trap 'kill_leaks; rm -rf "$WORK"' EXIT

# a fake canon tree holding only the runner, so the copy is tiny and the real tree is never touched
FAKE="$WORK/root"; mkdir -p "$FAKE/tests" "$FAKE/tools/canon-go" "$FAKE/node_modules" "$WORK/bin" "$WORK/state"   # t-8020: the runner starts the board from tools/canon-go
cp "$ROOT/tests/run-board-spec.sh" "$ROOT/tests/machine-load.sh" "$FAKE/tests/"
echo 'console.log("board-spec-guard: 1 violation(s)"); process.exit(1)' > "$FAKE/tests/board-spec-guard.js"   # a guard that always fails
git -C "$FAKE" init -q
printf '#!/bin/sh\nfor a; do last="$prev"; prev="$a"; done\ncp -a "$last." "$prev" 2>/dev/null || cp -a "$last" "$prev"\n' > "$WORK/bin/rsync"   # rsync -a --exclude.. SRC/ DST/
printf '#!/bin/sh\necho "$SPRINT_CHECK_ROOT $COCKPIT_STATE_DIR $COCKPIT_DAEMON_BIN" >> "$STATE/boards"\ngit -C "$SPRINT_CHECK_ROOT" worktree list >> "$STATE/copy-worktrees" 2>&1\ngit -C "$SPRINT_CHECK_ROOT" rev-parse --abbrev-ref HEAD >> "$STATE/copy-branch" 2>&1\ngit -C "$SPRINT_CHECK_ROOT" diff --cached --name-only >> "$STATE/copy-staged" 2>&1\ntouch "$STATE/ready"\nexec sleep 600\n' > "$WORK/bin/go"   # records the board's env (its root is the copy) and the worktrees, branch and staged files the copy sees (t-cab4)
printf '#!/bin/sh\n[ -e "$STATE/ready" ]\n' > "$WORK/bin/curl"   # the board is up once the stub has recorded all it sees (the runner kills it right after: no race)
cat > "$WORK/bin/npx" <<'STUB'
#!/bin/bash
# npx playwright test ...: optionally leave a process behind in the copy, then write a report
[ -n "${LEAK:-}" ] && { bash -c 'sleep 20; :' "spec-isolation-leakmark" "$PWD" >/dev/null 2>&1 & echo "$!" >> "$STATE/../leakpids"; }
echo "$*" >> "$STATE/npx-args"
ls .tickets > "$STATE/copy-tickets" 2>/dev/null || :   # t-fff4: what tickets the copy got
# t-1311: the report is $REPORT's file (webkit's: $REPORT_WEBKIT, when set), else one passing test
r="${REPORT:-}"; case "$*" in *--browser=webkit*) r="${REPORT_WEBKIT:-$r}" ;; esac
if [ -n "$r" ]; then cat "$r"; else echo '{"suites":[],"errors":[],"stats":{"expected":1,"skipped":0,"unexpected":0,"flaky":0}}'; fi > "$PLAYWRIGHT_JSON_OUTPUT_NAME"
exit 0
STUB
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/pgrep"   # t-8627: no other run (the suite running this test must not make the machine "busy")
echo "0.1 0.1 0.1 1/100 999" > "$WORK/loadavg"
chmod +x "$WORK/bin/"*

run() {   # run <name> <args...> [env via RUN_ENV]: sets out (stdout+stderr) and rc
  local name="$1"; shift
  rm -rf "$WORK/state"/*; mkdir -p "$WORK/out-$name"
  set +e
  out="$(env -u CANON_TICKETS_DIR STATE="$WORK/state" TMPDIR="$WORK" ML_LOADAVG_FILE="$WORK/loadavg" ML_WAIT_POLL=1 PATH="$WORK/bin:$PATH" ${RUN_ENV:-} bash "$FAKE/tests/run-board-spec.sh" --out "$WORK/out-$name" "$@" 2>&1)"; rc=$?
  set -e
}

RUN_ENV=""; run clean --runs 1 --browsers chromium --no-guard
assert_eq 0 "$rc"; assert_contains "$out" "no process left running from the copy"
read -r d sd bin < "$WORK/state/boards"
assert_eq "$d/.spec-cockpit-state" "$sd"   # never the real daemon's $TMPDIR/canon-cockpit-board
assert_eq "$d/.spec-no-daemon" "$bin"; [ ! -e "$bin" ] || fail "run-board-spec: the spec board's daemon bin exists: $bin"

# t-cab4: the copy sees none of the source's worktrees (the board in it listed real leftovers and t-8a2a failed), and the run records them
git -C "$FAKE" -c user.name=t -c user.email=t@e commit -q --allow-empty -m base; git -C "$FAKE" worktree add -q "$WORK/wt2" -b wt2
RUN_ENV=""; run worktrees --runs 1 --browsers chromium --no-guard
assert_eq 0 "$rc"; assert_eq 1 "$(wc -l < "$WORK/state/copy-worktrees" | tr -d ' ')"   # the copy itself only
[[ "$(cat "$WORK/state/copy-worktrees")" != *wt2* ]] || fail "run-board-spec: the copy lists the source's worktree: $(cat "$WORK/state/copy-worktrees")"
assert_eq 2 "$(grep -c 'machine-load: worktrees: ' "$WORK/out-worktrees/machine-load.txt")"; assert_contains "$(cat "$WORK/out-worktrees/machine-load.txt")" "wt2"
git -C "$FAKE" worktree remove --force "$WORK/wt2"
# a source that is not a git checkout is recorded as unknown, never an empty line that reads as "no worktrees"
mv "$FAKE/.git" "$WORK/fake-git-aside"; run nogit --runs 1 --browsers chromium --no-guard; mv "$WORK/fake-git-aside" "$FAKE/.git"
assert_eq 0 "$rc"; assert_contains "$(cat "$WORK/out-nogit/machine-load.txt")" "machine-load: worktrees: unknown"
# a linked-worktree source (its .git is a file pointing into the main repo): the copy gets its own git dir, keeps the branch, sees no worktrees
LWT="$WORK/linked"; git -C "$FAKE" worktree add -q "$LWT" -b linked
mkdir -p "$LWT/tests" "$LWT/tools/canon-go" "$LWT/node_modules"
cp "$FAKE/tests/run-board-spec.sh" "$FAKE/tests/machine-load.sh" "$FAKE/tests/board-spec-guard.js" "$LWT/tests/"
[ -f "$LWT/.git" ] || fail "run-board-spec-isolation: the linked worktree's .git is not a file"
echo staged > "$LWT/staged.txt"; git -C "$LWT" add staged.txt   # only this worktree's own index has it
MAIN_FAKE="$FAKE"; FAKE="$LWT"; run linked --runs 1 --browsers chromium --no-guard; FAKE="$MAIN_FAKE"
assert_eq 0 "$rc"; assert_eq 1 "$(wc -l < "$WORK/state/copy-worktrees" | tr -d ' ')"
[[ "$(cat "$WORK/state/copy-worktrees")" != *"$MAIN_FAKE"* ]] || fail "run-board-spec: the copy of a linked worktree lists the main checkout: $(cat "$WORK/state/copy-worktrees")"
assert_eq linked "$(cat "$WORK/state/copy-branch")"
assert_eq staged.txt "$(cat "$WORK/state/copy-staged")"   # the copy kept this worktree's index, not the main checkout's
git -C "$FAKE" worktree remove --force "$LWT"

# a leak exits 2 with the guard skipped, and still 2 when the guard fails (exit 1) too
RUN_ENV="LEAK=1"; run leak --runs 1 --browsers chromium --no-guard
assert_eq 2 "$rc"; assert_contains "$out" "processes from the copy are still running"
kill_leaks
run leakguard --runs 1 --browsers chromium
assert_contains "$out" "board-spec-guard:"; assert_eq 2 "$rc"
kill_leaks
# t-1311: --no-guard never judges failures, but a report where no test ran, with a top-level error or without stats exits 1 and is named
R="$WORK/reports"; mkdir -p "$R"
stats() { printf '{"suites":[],"errors":[%s],"stats":{"expected":%s,"skipped":%s,"unexpected":%s,"flaky":%s}}\n' "$4" "$1" "$2" "$3" "${5:-0}"; }   # stats <expected> <skipped> <unexpected> <errors> [flaky]
stats 0 0 0 '{"message":"Error: No tests found.\nMake sure that arguments are regular expressions matching test files."}' > "$R/zero"   # what Playwright writes for a --grep that matches no title
stats 0 3 0 '' > "$R/skipped"; stats 1 0 0 '{"message":"\u001b[31mError: broken \u0007hook\u001b[39m\nsecond line"}' > "$R/toperror"
stats 0 0 1 '' > "$R/failed"; stats 0 0 0 '' 1 > "$R/flaky"; echo 'not json' > "$R/notjson"; echo '{}' > "$R/empty"
noguard() {   # noguard <report> <expected rc> [text the output holds]
  RUN_ENV="REPORT=$R/$1"; run "ng-$1" --runs 1 --browsers chromium --no-guard; RUN_ENV=""
  assert_eq "$2" "$rc" "$1: $out"; [ -z "${3:-}" ] || assert_contains "$out" "$3"
}
noguard zero 1 "run-board-spec: board-spec-chromium-run1.json: Playwright reported an error: Error: No tests found."
[[ "$out" != *"Make sure that"* ]] || fail "run-board-spec: printed more than the error's first line: $out"
noguard skipped 1 "run-board-spec: board-spec-chromium-run1.json: no test ran"
noguard toperror 1 "run-board-spec: board-spec-chromium-run1.json: Playwright reported an error: Error: broken hook"$'\n'
noguard notjson 1 "run-board-spec: board-spec-chromium-run1.json: the report is not readable JSON"
noguard empty 1 "run-board-spec: board-spec-chromium-run1.json: the report has no stats"
noguard failed 0
noguard flaky 0
RUN_ENV="REPORT_WEBKIT=$R/skipped"; run ng-webkit --runs 1 --browsers chromium,webkit --no-guard
assert_eq 1 "$rc"; assert_contains "$out" "run-board-spec: board-spec-webkit-run1.json: no test ran"
[[ "$out" != *"board-spec-chromium-run1.json: "* ]] || fail "run-board-spec: the chromium report was rejected too: $out"
RUN_ENV="LEAK=1 REPORT=$R/zero"; run ng-leak --runs 1 --browsers chromium --no-guard; RUN_ENV=""
assert_eq 2 "$rc"; assert_contains "$out" "board-spec-chromium-run1.json: Playwright reported an error"   # a leak outranks it
kill_leaks
# t-8627: a busy machine is waited out and then refused (exit 2, nothing started, no copy left behind); --allow-busy runs anyway
echo "99.0 99.0 99.0 1/100 999" > "$WORK/loadavg"
RUN_ENV="ML_WAIT_MAX=0"; run busy --runs 1 --browsers chromium --no-guard
assert_eq 2 "$rc"; assert_contains "$out" "still busy after 0s"; assert_contains "$out" "the machine stayed busy"
[ ! -e "$WORK/state/boards" ] || fail "run-board-spec: a board was started on a busy machine"
[ -z "$(ls -d "$WORK"/board-spec-copy.* 2>/dev/null)" ] || fail "run-board-spec: a refused run left its copy behind"
run allowed --runs 1 --browsers chromium --no-guard --allow-busy
assert_eq 0 "$rc"; assert_contains "$out" "WARNING: the machine is busy"   # still told, not blocked
# t-43a2: without --runs a browser runs once and is repeated (to 3) only when the guard rejects its first report; --runs N is exactly N.
nreports() { ls "$WORK/out-$1/board-spec-$2-run"*.json 2>/dev/null | wc -l | tr -d ' '; }
echo "0.1 0.1 0.1 1/100 999" > "$WORK/loadavg"; RUN_ENV=""
echo 'process.exit(0)' > "$FAKE/tests/board-spec-guard.js"   # a guard that passes
run adaptive-clean --browsers chromium,webkit
assert_eq 0 "$rc"; assert_eq 1 "$(nreports adaptive-clean chromium)"; assert_eq 1 "$(nreports adaptive-clean webkit)"
assert_contains "$out" "chromium: run 1 clean, no repeat needed"
echo 'process.exit(process.argv.slice(2).some(a => /board-spec-webkit-run/.test(a)) ? 1 : 0)' > "$FAKE/tests/board-spec-guard.js"   # rejects only webkit's report
run adaptive-webkit --browsers chromium,webkit
assert_eq 1 "$rc"   # the final guard (webkit rejected) still fails the run
assert_eq 1 "$(nreports adaptive-webkit chromium)"; assert_eq 3 "$(nreports adaptive-webkit webkit)"   # only the rejected browser is repeated
assert_contains "$out" "webkit: run 1 was rejected by the guard"; assert_contains "$out" "chromium: run 1 clean, no repeat needed"
run explicit --runs 2 --browsers chromium,webkit
assert_eq 1 "$rc"
assert_eq 2 "$(nreports explicit chromium)"; assert_eq 2 "$(nreports explicit webkit)"   # an explicit --runs is exactly that many, whatever the guard says
run noguard --browsers chromium --no-guard
assert_eq 1 "$(nreports noguard chromium)"; assert_contains "$out" "the guard is skipped"
# a reused --out must not leave an earlier run's reports for the guard and the stamp to judge
echo 'process.exit(0)' > "$FAKE/tests/board-spec-guard.js"
mkdir -p "$WORK/out-reuse"; echo '{"suites":[]}' > "$WORK/out-reuse/board-spec-chromium-run2.json"; echo '{"suites":[]}' > "$WORK/out-reuse/board-spec-chromium-run3.json"
run reuse --browsers chromium
assert_eq 0 "$rc"; assert_eq 1 "$(nreports reuse chromium)"; [ ! -e "$WORK/out-reuse/board-spec-chromium-run3.json" ] || fail "run-board-spec: a stale run3 report survived a reused --out"
# t-23f6: Chromium runs every test; WebKit gets --grep @webkit, and a user --grep must match as well (a lookahead pair, not a replacement)
echo 'process.exit(0)' > "$FAKE/tests/board-spec-guard.js"
run tags --runs 1 --browsers chromium,webkit --no-guard
A="$WORK/state/npx-args"
assert_eq 1 "$(grep -c -- '--browser=chromium' "$A")"
ch="$(grep -- '--browser=chromium' "$A")"; wk="$(grep -- '--browser=webkit' "$A")"   # whole-stream reads: no early-exit reader under pipefail
[[ "$ch" != *--grep* ]] || fail "run-board-spec: chromium was given a --grep"
[[ "$wk" == *'--grep @webkit' ]] || fail "run-board-spec: webkit did not get --grep @webkit: $(cat "$A")"
run tags-user --runs 1 --browsers chromium,webkit --no-guard --grep 'popover|menu'
ch="$(grep -- '--browser=chromium' "$A")"; wk="$(grep -- '--browser=webkit' "$A")"
[[ "$ch" == *'--grep popover|menu' ]] || fail "run-board-spec: chromium lost the user --grep: $(cat "$A")"
[[ "$wk" == *'--grep ^(?=.*@webkit)(?=.*(?:popover|menu))'* ]] || fail "run-board-spec: webkit --grep is not @webkit AND the user pattern: $(cat "$A")"
# t-fff4: a checkout with no node_modules (a land or Cockpit worktree) is refused before any scratch folder exists, with the fix; a missing
# tickets folder is said in one line and the run goes on; CANON_TICKETS_DIR's tickets are what the copy gets.
mv "$FAKE/node_modules" "$WORK/nm-aside"
scratch() { { ls -d "$WORK"/board-spec-* 2>/dev/null || :; } | wc -l | tr -d ' '; }   # the runner's scratch folders
before="$(scratch)"
RUN_ENV=""; run nonm --runs 1 --browsers chromium --no-guard
assert_eq 2 "$rc"; assert_contains "$out" "run-board-spec: no node_modules in $FAKE: run npm ci"
assert_eq "$before" "$(scratch)"
git -C "$FAKE" -c user.name=t -c user.email=t@e commit -q --allow-empty -m base2; git -C "$FAKE" worktree add -q "$WORK/wt3" -b wt3
mkdir -p "$WORK/wt3/tests"; cp "$FAKE/tests/"*.sh "$FAKE/tests/board-spec-guard.js" "$WORK/wt3/tests/"; mv "$WORK/nm-aside" "$FAKE/node_modules"
set +e; out="$(env -u CANON_TICKETS_DIR TMPDIR="$WORK" PATH="$WORK/bin:$PATH" bash "$WORK/wt3/tests/run-board-spec.sh" --runs 1 --browsers chromium --no-guard 2>&1)"; rc=$?; set -e
assert_eq 2 "$rc"; assert_contains "$out" "(a linked worktree): ln -s '$FAKE/node_modules' '$(cd "$WORK/wt3" && pwd -P)/node_modules'"
mv "$FAKE/node_modules" "$WORK/nm-aside"   # a worktree whose main checkout has none either: the general line, never a link to nothing
set +e; out="$(env -u CANON_TICKETS_DIR TMPDIR="$WORK" PATH="$WORK/bin:$PATH" bash "$WORK/wt3/tests/run-board-spec.sh" --runs 1 --browsers chromium --no-guard 2>&1)"; rc=$?; set -e
assert_eq 2 "$rc"; assert_contains "$out" ": run npm ci"; [[ "$out" != *"ln -s"* ]] || fail "run-board-spec: named a node_modules the main checkout lacks: $out"
mv "$WORK/nm-aside" "$FAKE/node_modules"
git -C "$FAKE" worktree remove --force "$WORK/wt3"
RUN_ENV=""; run notk --runs 1 --browsers chromium --no-guard
assert_eq 0 "$rc"; assert_contains "$out" "run-board-spec: no tickets folder at $FAKE/.tickets: the specs that read named tickets will fail"
mkdir -p "$WORK/main-tickets/t-ab12" "$FAKE/.tickets/t-old"   # the tree has a stale ticket of its own: the copy gets CANON_TICKETS_DIR's only
RUN_ENV="CANON_TICKETS_DIR=$WORK/main-tickets"; run tkdir --runs 1 --browsers chromium --no-guard; RUN_ENV=""
assert_eq 0 "$rc"; [[ "$out" != *"no tickets folder"* ]] || fail "run-board-spec: CANON_TICKETS_DIR's folder was reported missing: $out"
assert_eq "t-ab12" "$(cat "$WORK/state/copy-tickets")"
RUN_ENV="CANON_TICKETS_DIR=$WORK/no-such-tickets"; run tkgone --runs 1 --browsers chromium --no-guard; RUN_ENV=""   # named but missing: said, the run goes on
assert_eq 0 "$rc"; assert_contains "$out" "run-board-spec: no tickets folder at $WORK/no-such-tickets"
rm -rf "$FAKE/.tickets"
# t-e2cf: --listed builds its --grep from the list: each title literal, case-sensitive and anchored at the end, `${...}` as any text, so
# no title is ever run or becomes part of a command; each listed case is reported by its hash
mkdir -p "$FAKE/tools"; cp "$ROOT/tests/board-spec-listed.js" "$FAKE/tests/"
cat > "$FAKE/tools/evidence.sh" <<'SH'
[ -z "${NONE:-}" ] || { printf 'base\tx\n'; exit 0; }
printf 'base\tx\n'
cat <<'L'
case	h1	1	-a "b" $(touch pwned) `c` | d.e (f) \'g\'
case	h2	2	mode: ${name}, \u0041/1
case	h3	3	brace ${x ? '}' : 'y'} end
L
SH
git -C "$FAKE" -c user.name=t -c user.email=t@e commit -q --allow-empty -m listed
RUN_ENV=""; run listed --runs 1 --browsers chromium --no-guard --listed "$(git -C "$FAKE" rev-parse HEAD)"
assert_eq 0 "$rc" "$out"; assert_contains "$out" "run-board-spec: listed case h1 unmatched"; assert_contains "$out" "run-board-spec: listed case h2 unmatched"
[[ "$out" != *'touch pwned'* && ! -e "$FAKE/pwned" ]] || fail "run-board-spec: a case title was printed or run: $out"
grep_arg="$(sed 's/.*--grep //' "$WORK/state/npx-args")"
cat > "$WORK/pattern-check.js" <<'JS'
const m = process.argv[2].match(/^\/(.*)\/$/); if (!m) throw new Error('not a flagless /regex/: ' + process.argv[2]);
const re = new RegExp(m[1]);
const t = 'p f s -a "b" $(touch pwned) `c` | d.e (f) \'g\'';
for (const s of [t, 'p f s mode: anything here, A/1', 'p f s brace y end']) if (!re.test(s)) throw new Error('missed ' + s);
for (const s of [t.replace('-a', '-A'), t.replace('d.e', 'dxe'), t + ' more', 'mode: x, A/1 and more']) if (re.test(s)) throw new Error('matched ' + s);
JS
node "$WORK/pattern-check.js" "$grep_arg" || fail "run-board-spec: the --listed pattern is wrong: $grep_arg"
RUN_ENV="NONE=1"; run listednone --runs 1 --browsers chromium --no-guard --listed "$(git -C "$FAKE" rev-parse HEAD)"; RUN_ENV=""
assert_eq 0 "$rc" "$out"; assert_contains "$out" "names no board case"; [[ ! -e "$WORK/state/npx-args" ]] || fail "run-board-spec: ran with no listed case"
run listedgrep --listed x --grep y; assert_eq 2 "$rc"
# record: a case that ran, one Playwright skipped, one the report does not hold
printf 'case\th1\t1\talpha\ncase\th2\t2\tbeta\ncase\th3\t3\tgamma\n' > "$WORK/rec.list"
printf '{"suites":[{"specs":[{"title":"alpha","tests":[{"status":"expected"}]},{"title":"beta","tests":[{"status":"skipped"}]}]}]}' > "$WORK/rec.json"
assert_eq $'run-board-spec: listed case h1 ran\nrun-board-spec: listed case h2 skipped\nrun-board-spec: listed case h3 unmatched' \
  "$(node "$ROOT/tests/board-spec-listed.js" record "$WORK/rec.list" "$WORK/rec.json")"

echo "run-board-spec-isolation: ok"
