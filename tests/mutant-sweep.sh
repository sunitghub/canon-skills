#!/usr/bin/env bash
# mutant-sweep (t-1fac) — tools/mutant-sweep mutates only a diff's changed lines, runs each mutant's test in a fresh copy, and
# leaves no process, temp folder or edit behind after a run, a timeout or a TERM. Everything runs in throwaway git repos.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
TOOL="$ROOT/tools/mutant-sweep"
command -v node >/dev/null || fail "mutant-sweep: node not found (needed for the JS cases)"
HAVE_GO=0; command -v gofmt >/dev/null && HAVE_GO=1   # the Go cases need gofmt (t-a3ef)

T="${TMPDIR:-/tmp}"; WORK="$(mktemp -d "${T%/}/mutant-sweep-test.XXXXXX")"
PIDS="$WORK/pids"; TESTS="$WORK/tests"; : > "$PIDS"; : > "$TESTS"
reap() {   # a broken tool can leave its tests running: stop exactly the pids (and groups) they recorded
  # A recorded pid has usually exited (the test checks that) and may be reused by any process of yours: scripts/test.sh's own
  # `sleep 0.2` took a SIGKILL here and the whole suite run died. Kill a pid only while its command is still one this test started.
  local pid
  while read -r pid; do
    [[ "$pid" =~ ^[0-9]+$ ]] || continue
    case "$(ps -o command= -p "$pid" 2>/dev/null)" in
      "sleep 300"|"sleep 120"|"bash tests/t-loop.sh"*|"bash ./loop.sh"*) kill -KILL -- "-$pid" "$pid" 2>/dev/null || true ;;
    esac
  done < <(cat "$TESTS" "$PIDS" 2>/dev/null)
}
trap 'reap; rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg" CANON_HOME="$WORK/canon-home"
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"     # the tool's temp root lands here, so a leak is visible
export HOME="$WORK/real-home"; mkdir -p "$HOME/.canon"   # the "real" home the tool must leave alone (t-eb40)
echo 0.17.0 > "$HOME/.canon/VERSION"   # an innocent file: only a file naming the sweep root is a leak
MODCACHE=""; command -v go >/dev/null && MODCACHE="$(go env GOMODCACHE)"   # resolved under the "real" HOME; mutants must get it
REPO="$WORK/repo"
mkdir -p "$REPO/tests" && cd "$REPO"
git init -q -b main . && git config user.name t && git config user.email t@t

put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }
put weak.sh '#!/usr/bin/env bash
old() { [[ "$1" == a ]]; }'
put strong.sh '#!/usr/bin/env bash'
put weak.js 'const old = (a) => a === 1;'
put loop.sh '#!/usr/bin/env bash'
put other.sh '#!/usr/bin/env bash'
put x.rb 'x = 1'
put weak.py 'import re'
put weak.go 'package main

import "os"'
git add -A && git commit -q -m base
BASE="$(git rev-parse HEAD)"

# The changed lines: one per operator family, so a test that always passes lets every valid mutant survive and be listed.
cat >> weak.sh <<'EOF'
is_json() { [[ "$1" == *.json && ! -L "$1" ]] || return 1; }
pick() { [[ $1 -lt 3 ]] && echo "low"; sort -u "$2" | uniq; }
[[ $x =~ ^ab$ ]] || exit 2
if [[ "$y" == cfg.json ]]; then
  echo true
fi
cd "$1/$2" || return 1
p="$1 (staged)"
echo "$(date)"
echo "done" >&2
printf "%s %s\n" "a" "b"   # "c" d
echo "x" | tee out.log
EOF
cat >> weak.js <<'EOF'
const f = (a, b, s) => { if (a !== 1 && b <= 2) return !s; return /^x$/.test(s) ? [3, 1].sort() : false; };
EOF
cat >> strong.sh <<'EOF'
pick() { if [[ "$1" == yes ]]; then echo Y; else echo N; fi; }
EOF
put tests/t-strong.sh '#!/usr/bin/env bash
source ./strong.sh
[[ "$(pick yes)" == Y && "$(pick no)" == N ]] || { echo "FAIL: pick"; exit 1; }'
# t-1816: a pytest-shaped FAILED line (no word boundary after FAIL) reads as a KILLED assertion; a bare traceback as KILLED(crash).
put pyfix.py 'def add(a, b):
    return a + b'
put tests/t-pytest.sh '#!/usr/bin/env bash
python3 -c "
import pyfix
if pyfix.add(1, 3) != 4:
    print(\"FAILED tests/test_x.py::test_add - assert 3 == 4\"); raise SystemExit(1)"'
put tests/t-crash.sh '#!/usr/bin/env bash
python3 -c "
import pyfix
if pyfix.add(1, 3) != 4:
    print(\"Traceback (most recent call last):\"); raise SystemExit(1)"'
cat >> loop.sh <<'EOF'
[[ "$1" == go ]] || exit 0
while :; do sleep 1; done
EOF
# The loop test leaves a background child in its process group and records it: every recorded pid must be gone afterwards.
put tests/t-loop.sh "#!/usr/bin/env bash
echo \$\$ >> '$TESTS'
sleep 300 & echo \$! >> '$PIDS'
bash ./loop.sh stop"
echo 'echo hi' >> other.sh
echo 'y = 2' >> x.rb
cat >> weak.py <<'EOF'
def f(a, b, xs, d, m):
    if a == 1 and not b or m is not None and a in d:
        return sorted(set(xs))
    # if a == 1 and not b
    msg = "a == b and not c"
    if a <= 2 and m == None:
        return 0
    return a < 3 or False
    return re.match("^ab$", msg)
    return xs.sort()
def g(a):
    """
    a == 1 and not b
    """
    return a
def h(a):
    s = """x \
b == 1
"""
    return a == 2
def k(a):
    b = a == 3
    """
    a == 3 and not b
    """
    return a
EOF
cat >> weak.go <<'EOF'
func f(err error, p *int, n int) int {
	if err != nil && n < 3 {
		return 1
	}
	// if err != nil && n < 3
	s := "p == nil"
	if p == nil || n >= 2 {
		return 0
	}
	ok := true
	ok = !ok
	var (
		k = s
	)
	os.Exit(1)
	return 2
}

/*
if n == 1 && err != nil {
*/
func r(p *int, ch chan int, n int) {
	*p = n < 3
	v := <-ch
}
EOF
git add -A && git commit -q -m change

TREE_BEFORE="$(git status --porcelain; find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 shasum)"

bounded() {   # bounded <cmd...>: stdout+stderr in $out, exit code in $code; a run still going after 120 s fails the suite
  "$@" > "$WORK/out" 2>&1 &
  local pid=$! n=0
  while kill -0 "$pid" 2>/dev/null; do
    if (( ++n > 1200 )); then kill -KILL "$pid"; fail "mutant-sweep: still running after 120 s: $*"; fi
    sleep 0.1
  done
  set +e; wait "$pid"; code=$?; set -e
  out="$(cat "$WORK/out")"
}
sweep() { bounded "$TOOL" --base "$BASE" --jobs 4 "$@"; }

# --- only changed lines, every operator family --------------------------------------------------------------------------------
sweep --map weak.sh='true ./other.sh' --map weak.js=true --map weak.py=true --map weak.go=true --map x.rb=true --report "$WORK/report.md"   # a command naming other.sh does not map it
[[ "$code" == 0 ]] || fail "mutant-sweep: weak sweep exited $code: $out"
[[ "$out" != *"weak.sh:2 "* ]] || fail "mutant-sweep: mutated an unchanged line: $out"
for want in \
  'weak.sh:3 cmp: == -> !=@' 'weak.sh:3 bool: || -> &&@' 'weak.sh:3 negation: drop !@' 'weak.sh:3 code: return 1 -> return 0@' \
  'weak.sh:3 drop-conjunct: left of &&@' 'weak.sh:3 drop-conjunct: right of &&@' 'weak.sh:3 drop-conjunct: right of ||@' \
  'weak.sh:3 delete-line |' \
  'weak.sh:4 cmp: -lt -> -ge@' 'weak.sh:4 off-by-one: -lt -> -le@' 'weak.sh:4 bool: && -> ||@' 'weak.sh:4 sort: sort -u -> sort@' \
  'weak.sh:4 sort: drop uniq@' \
  'weak.sh:5 drop-anchor: ^@' 'weak.sh:5 drop-anchor: $@' 'weak.sh:5 code: exit 2 -> exit 0@' \
  'weak.sh:6 widen: cfg.json -> cfg.*@' \
  'weak.sh:9 delete-line' 'weak.sh:10 empty-string: "$1 (staged)"@' 'weak.sh:11 empty-string: "$(date)"@' 'weak.sh:12 delete-line' \
  'weak.sh:14 empty-string: "x"@' \
  'weak.js:2 cmp: !== -> ===@' 'weak.js:2 cmp: <= -> >@' 'weak.js:2 off-by-one: <= -> <@' 'weak.js:2 bool: && -> ||@' \
  'weak.js:2 negation: drop !@' 'weak.js:2 drop-anchor: ^@' 'weak.js:2 drop-anchor: $@' "weak.js:2 sort: .sort() -> ''@" \
  'weak.js:2 bool: false -> true@' 'weak.js:2 drop-conjunct: left of &&@'; do
  assert_contains "$out" "$want"
done
assert_contains "$out" "unsupported: x.rb"
# t-2602: a lone-variable string and an output-only line lose their mutants; text next to a variable, or an echo that does work, keeps them.
for none in 'weak.sh:3 empty-string' 'weak.sh:9 empty-string' 'weak.sh:7 bool' 'weak.sh:12 empty-string' 'weak.sh:13 empty-string'; do
  [[ "$out" != *"$none"* ]] || fail "mutant-sweep: '$none' should be skipped by rule: $out"
done
assert_contains "$out" "skipped by rule: 10 (bare-variable strings 5, output-only lines 5)"
# Python and Go (t-a3ef): one fixture line per family; a comment line, a docstring or block-comment body and the operators
# inside a string yield nothing, and a mutant that does not parse is INVALID (never listed as a survivor).
for want in \
  'weak.py:3 cmp: == -> !=@' 'weak.py:3 bool: and -> or@' 'weak.py:3 bool: or -> and@' 'weak.py:3 negation: drop not@' \
  'weak.py:3 identity: is not -> is@' 'weak.py:3 membership: in -> not in@' 'weak.py:3 const: None -> False@' \
  'weak.py:4 sort: drop sorted()@' 'weak.py:4 sort: drop set()@' 'weak.py:4 return-value: sorted(set(xs)) -> None@' \
  'weak.py:6 empty-string: "a == b and not c"@' 'weak.py:7 cmp: <= -> >@' 'weak.py:7 off-by-one: <= -> <@' \
  'weak.py:8 code: return 0 -> return 1@' 'weak.py:9 bool: False -> True@' 'weak.py:10 drop-anchor: ^@' 'weak.py:10 drop-anchor: $@' \
  "weak.py:11 sort: .sort() -> ''@" 'weak.py:21 cmp: == -> !=@' 'weak.py:23 cmp: == -> !=@'; do
  assert_contains "$out" "$want"
done
for none in 'weak.py:5 ' 'weak.py:6 cmp' 'weak.py:6 bool' 'weak.py:6 negation' 'weak.py:14 ' 'weak.py:19 ' 'weak.py:25 ' 'weak.py:2 delete-line'; do
  [[ "$out" != *"$none"* ]] || fail "mutant-sweep: '$none' should generate nothing (comment, string, docstring or INVALID): $out"
done
if (( HAVE_GO )); then
  for want in \
    'weak.go:5 err: err != nil -> err == nil@' 'weak.go:5 bool: && -> ||@' 'weak.go:5 cmp: < -> >=@' 'weak.go:5 off-by-one: < -> <=@' \
    'weak.go:6 code: return 1 -> return 0@' 'weak.go:9 empty-string: "p == nil"@' \
    'weak.go:10 nil: == nil -> != nil@' 'weak.go:10 bool: || -> &&@' 'weak.go:10 cmp: >= -> <@' 'weak.go:11 code: return 0 -> return 1@' \
    'weak.go:13 bool: true -> false@' 'weak.go:14 negation: drop !@' 'weak.go:18 code: Exit(1) -> Exit(0)@' 'weak.go:26 cmp: < -> >=@'; do
    assert_contains "$out" "$want"
  done
  for none in 'weak.go:8 ' 'weak.go:9 cmp' 'weak.go:9 nil' 'weak.go:15 delete-line' 'weak.go:22 ' 'weak.go:23 ' 'weak.go:27 cmp'; do
    [[ "$out" != *"$none"* ]] || fail "mutant-sweep: '$none' should generate nothing (comment, string, block comment or INVALID): $out"
  done
else
  echo "SKIP: mutant-sweep Go cases (no gofmt)"
fi
assert_contains "$out" "unmapped: other.sh"
[[ "$out" =~ INVALID\ [1-9] ]] || fail "mutant-sweep: deleting the 'if' line should be INVALID: $out"
[[ "$out" =~ KILLED\ 0 ]] || fail "mutant-sweep: a test that always passes killed something: $out"
assert_contains "$(cat "$WORK/report.md")" "skipped by rule: 10 (bare-variable strings 5, output-only lines 5)"
assert_contains "$(cat "$WORK/report.md")" "| weak.sh:3 | \`cmp: == -> !=@"
assert_contains "$(cat "$WORK/report.md")" "| weak.sh:3 | \`bool: \\|\\| -> &&@"   # a | in a cell would split the table row

# --- a test with teeth kills every mutant, quoting its FAIL line ---------------------------------------------------------------
sweep --map strong.sh='bash tests/t-strong.sh'
[[ "$code" == 0 ]] || fail "mutant-sweep: strong sweep exited $code: $out"
[[ "$out" =~ SURVIVED\ 0 ]] || fail "mutant-sweep: the strong test let a mutant survive: $out"
[[ "$out" =~ KILLED\ [1-9] ]] || fail "mutant-sweep: no KILLED count: $out"

# --- t-1816: a pytest FAILED line is a KILLED assertion, a bare traceback is KILLED(crash) -------------------------------------
sweep --map pyfix.py='bash tests/t-pytest.sh'
[[ "$code" == 0 ]] || fail "mutant-sweep: pytest sweep exited $code: $out"
[[ "$out" =~ KILLED\ [1-9] && "$out" =~ KILLED\(crash\)\ 0 ]] || fail "mutant-sweep: a pytest FAILED line did not read as KILLED: $out"
sweep --map pyfix.py='bash tests/t-crash.sh'
[[ "$code" == 0 ]] || fail "mutant-sweep: crash sweep exited $code: $out"
[[ "$out" =~ KILLED\ 0 && "$out" =~ KILLED\(crash\)\ [1-9] ]] || fail "mutant-sweep: a traceback-only failure was not KILLED(crash): $out"
python3 -I - "$TOOL.py" <<'PY' || fail "mutant-sweep: FAIL_LINE pattern table"
import importlib.util, sys
spec = importlib.util.spec_from_file_location('ms', sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
for ln in ['FAILED tests/x.py::t - msg', 'FAILED tests/x.py::t', 'FAILED', 'FAIL: x', 'not ok 1 - x', '✗ x', '✘ x']:
    assert m.FAIL_LINE.match(ln), 'should match: ' + ln
for ln in ['no FAILED tests', 'FAILEDX', 'Traceback (most recent call last):']:
    assert not m.FAIL_LINE.match(ln), 'should not match: ' + ln
PY

# --- timeout: the whole process group dies, background children included -------------------------------------------------------
sweep --timeout 3 --map loop.sh='bash tests/t-loop.sh'
[[ "$code" == 0 ]] || fail "mutant-sweep: loop sweep exited $code: $out"
[[ "$out" =~ KILLED\(timeout\)\ [1-9] ]] || fail "mutant-sweep: the looping mutant was not KILLED(timeout): $out"
[[ "$(wc -l < "$PIDS")" -ge 2 ]] || fail "mutant-sweep: the loop test recorded no children"
while read -r pid; do
  ! pid_alive "$pid" || { kill "$pid"; fail "mutant-sweep: test child $pid outlived its mutant"; }
done < "$PIDS"

# --- refusals run nothing ----------------------------------------------------------------------------------------------------
MARK="$WORK/ran"
bounded "$TOOL" --base nope --map weak.sh="touch '$MARK'"
assert_eq 2 "$code"; assert_contains "$out" "--base nope is not a commit"
bounded "$TOOL" --map weak.sh="touch '$MARK'"   # no origin/main here
assert_eq 2 "$code"; assert_contains "$out" "pass --base <ref>"   # t-99d2: the reason now comes from sprint base-ref (or its own lookup)
printf '#!/usr/bin/env bash\necho x\n' > "$WORK/x.sh"   # exists, so only the guard can refuse it
for bad in ../x.sh "$WORK/x.sh"; do
  bounded "$TOOL" --base "$BASE" --map "$bad=touch '$MARK'"
  assert_eq 2 "$code"; assert_contains "$out" "--map file must be inside the project: $bad"
done
[[ ! -e "$MARK" ]] || fail "mutant-sweep: a refused sweep ran its test"
sweep --map weak.sh="echo run >> '$MARK'; exit 3"
assert_eq 1 "$code"; assert_contains "$out" "baseline fails: echo run"
assert_eq 1 "$(grep -c . "$MARK")"     # the baseline only, no mutant
bounded "$TOOL" --base "$(git rev-parse HEAD)" --map weak.sh="touch '$MARK.none'"   # no changed line: no mutant, no baseline
assert_eq 0 "$code"; [[ ! -e "$MARK.none" ]] || fail "mutant-sweep: ran a baseline with no mutants"

# --- TERM mid-run: every test stopped, temp root removed ------------------------------------------------------------------------
: > "$PIDS"
"$TOOL" --base "$BASE" --jobs 2 --timeout 60 --map weak.sh="sleep 120 & echo \$! >> '$PIDS'; wait" > "$WORK/term.out" 2>&1 &
SWEEP=$!
for _ in $(seq 100); do [[ "$(wc -l < "$PIDS")" -ge 2 ]] && break; sleep 0.1; done
[[ "$(wc -l < "$PIDS")" -ge 1 ]] || { kill "$SWEEP"; fail "mutant-sweep: TERM case never started a test"; }
kill -TERM "$SWEEP"
n=0   # promptly: the tests' own 60 s timeout would also end them, so waiting for it would hide a TERM that stops nothing
while kill -0 "$SWEEP" 2>/dev/null; do
  if (( ++n > 100 )); then kill -KILL "$SWEEP"; fail "mutant-sweep: still running 10 s after TERM"; fi
  sleep 0.1
done
set +e; wait "$SWEEP"; code=$?; set -e
assert_eq 130 "$code"
assert_contains "$(cat "$WORK/term.out")" "interrupted"
while read -r pid; do
  ! pid_alive "$pid" || { kill "$pid"; fail "mutant-sweep: test child $pid outlived a TERM'd sweep"; }
done < "$PIDS"
leftover="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mutant-sweep.*')"
[[ -z "$leftover" ]] || fail "mutant-sweep: temp root left behind: $leftover"

# --- t-a5f6: no working Python 3 is a clean skip (exit 3), never a shebang error or a hang ---------------------------------------------
SKIP_MSG='mutant-sweep: skipped — no working python3 (record: mutation-test | skipped | no python3)'
BASH_BIN="$(command -v bash)"
stubs() {   # stubs <dir>: a PATH folder holding only what the launcher itself needs, and no interpreter
  mkdir -p "$1"; local b; for b in dirname sleep; do ln -sf "$(command -v "$b")" "$1/$b"; done
}
NOPY="$WORK/nopy"; stubs "$NOPY"
nopy_run() { bounded env PATH="$1" "$BASH_BIN" "$TOOL" "${@:2}"; }
nopy_run "$NOPY" --base "$BASE" --map weak.sh="touch '$MARK.py'"
assert_eq 3 "$code"; assert_contains "$out" "$SKIP_MSG"; [[ ! -e "$MARK.py" ]] || fail "mutant-sweep: ran a test with no Python"
STORE="$WORK/store"; stubs "$STORE"   # Windows' Store alias: on PATH, prints an install prompt, runs no Python
printf '#!/bin/sh\necho "Python was not found; run without arguments to install from the Microsoft Store."\nexit 9009\n' > "$STORE/python3"
cp "$STORE/python3" "$STORE/python"; chmod +x "$STORE/python3" "$STORE/python"
nopy_run "$STORE" --check; assert_eq 3 "$code"; assert_contains "$out" "$SKIP_MSG"
PY2="$WORK/py2"; stubs "$PY2"   # a Python 2: runs whatever -c code it gets as Python 2 would, so a version-3 test is false, all else true
printf '#!/bin/sh\ncase "$2" in *"version_info[0] == 3"*) exit 1 ;; esac\nexit 0\n' > "$PY2/python"; chmod +x "$PY2/python"
nopy_run "$PY2" --check; assert_eq 3 "$code"
HANG="$WORK/hang"; stubs "$HANG"   # a probe that never returns: killed after 5 s by its PID
printf '#!/bin/sh\necho $$ > "%s/hang.pid"\nexec sleep 60\n' "$WORK" > "$HANG/python3"; chmod +x "$HANG/python3"
t0=$SECONDS; nopy_run "$HANG" --check
assert_eq 3 "$code"; (( SECONDS - t0 < 7 )) || fail "mutant-sweep: a hanging probe took $((SECONDS - t0)) s"
hp="$(cat "$WORK/hang.pid")"; ! pid_alive "$hp" || { kill "$hp"; fail "mutant-sweep: the hung probe $hp outlived the launcher"; }
FALL="$WORK/fall"; mkdir -p "$FALL"   # python3 broken, python is a real Python 3: the sweep runs on python
printf '#!/bin/sh\nexit 1\n' > "$FALL/python3"; chmod +x "$FALL/python3"; ln -sf "$(command -v python3)" "$FALL/python"
bounded env PATH="$FALL:$PATH" "$TOOL" --base "$BASE" --map weak.sh=true
assert_eq 0 "$code"; assert_contains "$out" "mutant-sweep: base"
bounded "$TOOL" --check; assert_eq 0 "$code"; assert_eq "" "$out"

# --- t-eb40: HOME is pinned per mutant, and the canary names a leak into the real ~/.canon ----------------------------------------
sweep --map strong.sh="echo x > \"\$HOME/leak\"; [[ -z '$MODCACHE' || \"\$GOMODCACHE\" == '$MODCACHE' ]] || { echo 'FAIL: GOMODCACHE'; exit 1; }; bash tests/t-strong.sh"
[[ "$code" == 0 ]] || fail "mutant-sweep: HOME sweep exited $code: $out"
[[ ! -e "$HOME/leak" ]] || fail "mutant-sweep: a mutant wrote into the real HOME"
assert_contains "$out" "canary: real ~/.canon untouched"
sweep --map strong.sh="pwd >> '$HOME/.canon/events.jsonl'; bash tests/t-strong.sh" --report "$WORK/leak.md"   # bypasses HOME, as t-f182's did
assert_eq 4 "$code"; assert_contains "$out" "mutant-sweep: LEAK $HOME/.canon/events.jsonl"
assert_contains "$(cat "$WORK/leak.md")" "Canary: LEAK"
rm -f "$HOME/.canon/events.jsonl"

# --- the real tree is untouched --------------------------------------------------------------------------------------------------
assert_eq "$TREE_BEFORE" "$(git status --porcelain; find . -path ./.git -prune -o -type f -print0 | sort -z | xargs -0 shasum)"

# --- t-713e: --reverts, hand-picked revert proofs run in clones of HEAD --------------------------------------------------------
R2="$WORK/reverts"; mkdir -p "$R2/tests" && cd "$R2"
git init -q -b main . && git config user.name t && git config user.email t@t
put g.sh '#!/usr/bin/env bash'
put old.sh '#!/usr/bin/env bash'   # deleted by the change: the unproven list must pass over it
put .a x   # sorts first at the root, so a row naming `.` cannot lean on the first entry being a folder
put tests/t-g.sh '#!/usr/bin/env bash'
git add -A && git commit -q -m base
B2="$(git rev-parse HEAD)"
cat >> g.sh <<'EOF'
pos() { [[ $1 -gt 0 ]] || { echo no; return 1; }; echo yes; }
small() { [[ $1 -lt 10 ]] || { echo big; return 1; }; echo ok; }
# a comment: [[ a == b ]]
dup() { [[ $1 == x && $1 == x ]]; }
EOF
cat >> tests/t-g.sh <<'EOF'
source ./g.sh
git rev-parse -q --verify HEAD >/dev/null || { echo "FAIL: not a git checkout"; exit 1; }
echo "ok: started"
[[ "$(pos 0)" == no ]] || { echo "FAIL: pos accepted 0"; exit 1; }
[[ "${1:-}" != small || "$(small 99)" == big ]] || { echo "FAIL: small accepted 99"; exit 1; }
EOF
put .tickets/t-0000/evidence/p.sh '#!/usr/bin/env bash
q() { [[ $1 == q ]]; }'
printf 'run it with !force\n' > notes.md   # `!` reads as a guard if a non-code file is scanned
printf 'def f(a):\n    for x in a:\n        pass\n' > loop.py   # `in` -> `not in` does not parse here
ln -s g.sh link.sh; mkdir -p "$WORK/outside" && printf 'pos\n' > "$WORK/outside/o.sh"; ln -s "$WORK/outside" outdir
mkdir -p "$R2-sib" && printf 'pos\n' > "$R2-sib/o.sh"; ln -s "$R2-sib" sibdir   # a sibling whose path starts with the project's
git rm -q old.sh
git add -A && git commit -q -m change
REFS_BEFORE="$(git for-each-ref)"; CANON_BEFORE="$(find "$HOME/.canon" -type f -print0 | sort -z | xargs -0 shasum)"

# rows <json object of overrides>...: each argument is one row, a good default with these fields replaced (null drops the field)
rows() {
  python3 -I - "$@" > "$WORK/rows.json" <<'PY'
import json, sys
out = []
for a in sys.argv[1:]:
    r = {'guard': 'pos', 'file': 'g.sh', 'from': '[[ $1 -gt 0 ]]', 'to': 'true', 'test': 'bash tests/t-g.sh', 'expect': 'FAIL: pos accepted 0'}
    r.update(json.loads(a))
    out.append({k: v for k, v in r.items() if v is not None})
print(json.dumps(out))
PY
}
reverts() { bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B2" --jobs 4 "$@"; }

rows '{}' '{"guard":"small","from":"small() { [[ $1 -lt 10 ]] || { echo big; return 1; }; echo ok; }\n","to":"","test":"bash tests/t-g.sh small","expect":"FAIL: small"}'
reverts
[[ "$code" == 0 ]] || fail "reverts: two good rows exited $code: $out"
assert_contains "$out" "PROVED g.sh pos"
assert_contains "$out" "PROVED g.sh small"
assert_contains "$out" "PROVED 2  SURVIVED 0  ELSEWHERE 0  TIMEOUT 0  BAD-EXPECT 0"
# C4: the two proved lines are covered, the uncovered one is named, comments and test files are not
assert_contains "$out" 'unproven: g.sh:5:12 $1 == x'
assert_contains "$out" 'unproven: g.sh:5:23 $1 == x'
for none in 'unproven: g.sh:2' 'unproven: g.sh:3' 'unproven: g.sh:4' 'unproven: tests/' 'unproven: .tickets/'; do
  [[ "$out" != *"$none"* ]] || fail "reverts: '$none' should not be listed: $out"
done
[[ "$out" != *'unproven: notes.md'* ]] || fail "reverts: a non-code file was listed: $out"
[[ "$out" != *'unproven: loop.py'* ]] || fail "reverts: a line with no parsing mutant was listed: $out"
assert_eq "unproven total: 2 (per condition)" "$(tail -n 1 "$WORK/out")"

rows '{"guard":"a\u001b[31mb"}'
reverts
assert_contains "$out" 'PROVED g.sh a?[31mb'
[[ "$out" != *$'\033'* ]] || fail "reverts: a control character reached the terminal"
bounded "$TOOL" --base "$B2"; [[ "$code" == 2 && "$out" == *"at least one --map"* ]] || fail "reverts: no --map and no --reverts was not refused ($code): $out"

rows '{}' '{"guard":"small","from":"-lt 10","to":"-lt 1000","expect":"FAIL: small"}' '{"guard":"elsewhere","expect":"FAIL: another check"}' \
  '{"guard":"early","expect":"ok: started"}' '{"guard":"loop","from":"echo no; return 1;","to":"sleep 30;"}'
reverts --timeout 4
assert_eq 1 "$code"
for want in 'PROVED g.sh pos' 'SURVIVED g.sh small' 'ELSEWHERE g.sh elsewhere' 'BAD-EXPECT g.sh early' 'TIMEOUT g.sh loop' \
  'PROVED 1  SURVIVED 1  ELSEWHERE 1  TIMEOUT 1  BAD-EXPECT 1'; do
  assert_contains "$out" "$want"
done
assert_contains "$out" 'unproven: g.sh:3:11 [[ $1 -lt 10 ]] || { echo big; return 1; }'   # a row that is not PROVED covers nothing

MARK="$WORK/reverts-ran"
rows '{"test":"touch '"$MARK"'; exit 3"}'
reverts
assert_eq 1 "$code"; assert_contains "$out" "baseline fails: touch"
assert_eq "" "$(grep -E '^(PROVED|SURVIVED|ELSEWHERE) ' "$WORK/out" || true)"
rm -f "$MARK"

# C3: every bad row or file refuses with exit 2 before any test runs, a good row in front of it included
refuse() {   # refuse <expected text> <row overrides>
  rows "{\"test\":\"touch '$MARK'\"}" "$(python3 -I -c 'import json,sys; r=json.loads(sys.argv[1]); r.setdefault("test","touch "+sys.argv[2]); print(json.dumps(r))' "$2" "$MARK")"
  reverts
  [[ "$code" == 2 && "$out" == *"$1"* ]] || fail "reverts: not refused: $1 (exit $code): $out"
  [[ ! -e "$MARK" ]] || fail "reverts: a refused file ran a test ($1)"
}
refuse "row 2 (pos): field 'expect' is missing" '{"expect":null}'
refuse "row 2 (pos): field 'to' is missing" '{"to":null}'
refuse "row 2 (pos): field 'from' is not a string" '{"from":1}'
refuse "row 2: field 'guard' is empty" '{"guard":""}'
refuse "row 2 (pos): field 'test' is empty" '{"test":""}'
refuse "row 2 (pos): 'from' and 'to' are the same" '{"to":"[[ $1 -gt 0 ]]"}'
refuse "row 2 (pos): 'from' is not in g.sh" '{"from":"nowhere"}'
refuse "row 2 (pos): 'from' is in g.sh more than once" '{"from":"$1 == x"}'
refuse "row 2 (pos): file must be inside the project" '{"file":"/etc/hosts"}'
refuse "row 2 (pos): file must be inside the project" '{"file":"../outside/o.sh"}'
refuse "row 2 (pos): file must be inside the project" '{"file":"outdir/o.sh","from":"pos"}'
refuse "row 2 (pos): file is not committed" '{"file":"gone.sh"}'
refuse "row 2 (pos): file is a symlink" '{"file":"link.sh","from":"g.sh"}'
refuse "row 2 (pos): file is not a file" '{"file":"tests"}'
refuse "row 2 (pos): file is not a file" '{"file":"."}'
refuse "row 2 (pos): file is not a file" '{"file":"tests/.."}'
refuse "row 2 (pos): file must be inside the project" '{"file":"sibdir/o.sh","from":"pos"}'
refuse "row 2 (pos): field 'expect' holds a NUL" '{"expect":"a\u0000b"}'
refuse "row 2 (pos): field 'expect' is not valid text" '{"expect":"a\ud800b"}'
for text in 'not json' '[]' '{}' '[1]'; do
  printf '%s\n' "$text" > "$WORK/rows.json"; reverts
  assert_eq 2 "$code"; assert_contains "$out" "rows.json"
done
python3 -I -c 'print("[" * 200000 + "]" * 200000)' > "$WORK/rows.json"; reverts
[[ "$code" == 2 && "$out" == *"rows.json"* ]] || fail "reverts: a deeply nested rows file was not refused ($code)"
bounded "$TOOL" --reverts "$WORK/absent.json" --base "$B2"; assert_eq 2 "$code"; assert_contains "$out" "absent.json"
rows "{\"test\":\"touch '$MARK'\"}"
echo '# dirt' >> g.sh; reverts
assert_eq 2 "$code"; assert_contains "$out" "uncommitted tracked changes: g.sh"
[[ ! -e "$MARK" ]] || fail "reverts: a dirty tree ran a test"
git checkout -q g.sh
rm g.sh; reverts   # a committed file gone from disk is a dirty tree, not a crash
[[ "$code" == 2 && "$out" == *"uncommitted tracked changes: g.sh"* ]] || fail "reverts: a deleted file was not refused as dirty ($code): $out"
[[ ! -e "$MARK" ]] || fail "reverts: a deleted file ran a test"
git checkout -q g.sh
echo '# log' >> .tickets/t-0000/evidence/p.sh; cp "$WORK/rows.json" tests/rel.json   # a tracked .tickets file may be dirty (evidence is written there)
cd tests; bounded "$TOOL" --reverts rel.json --base "$B2"; cd ..   # a relative path is read from where it was typed
[[ "$code" != 2 ]] || fail "reverts: a dirty .tickets file or a relative rows path was refused: $out"
rm -f tests/rel.json "$MARK"; git checkout -q .tickets
bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B2" --map g.sh=true; assert_eq 2 "$code"; assert_contains "$out" "--reverts takes no --map"
bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B2" --report "$WORK/r.md"
[[ "$code" == 2 && "$out" == *"--reverts takes no --map"* ]] || fail "reverts: --report was not refused ($code): $out"

rows "{\"test\":\"pwd >> '$HOME/.canon/events.jsonl'; bash tests/t-g.sh\"}"
reverts
assert_eq 4 "$code"; assert_contains "$out" "mutant-sweep: LEAK $HOME/.canon/events.jsonl"
[[ "$out" != *"canary: real ~/.canon untouched"* ]] || fail "reverts: a leak also read untouched: $out"
rm -f "$HOME/.canon/events.jsonl"

# C6: a test that pushes reaches nothing; an exported GIT_DIR does not redirect the clone; the caller's tickets dir is not handed on
rows '{"test":"git push -q origin HEAD:refs/heads/pushed; bash tests/t-g.sh"}'
reverts
assert_eq 0 "$code"
assert_eq "$REFS_BEFORE" "$(git for-each-ref)"
rows '{"test":"[[ -z \"${CANON_TICKETS_DIR:-}${COCKPIT_TICKET:-}\" ]] || { echo FAIL: tickets dir or cockpit; exit 1; }; bash tests/t-g.sh"}'
bounded env GIT_DIR="$R2/.git" GIT_WORK_TREE="$R2" CANON_TICKETS_DIR="$R2/.tickets" COCKPIT_TICKET=t-0000 "$TOOL" --reverts "$WORK/rows.json" --base "$B2"
[[ "$code" == 0 ]] || fail "reverts: exported git or tickets variables changed the run: $code: $out"
assert_eq "$REFS_BEFORE" "$(git for-each-ref)"
assert_eq "" "$(git status --porcelain)"
assert_eq "$CANON_BEFORE" "$(find "$HOME/.canon" -type f -print0 | sort -z | xargs -0 shasum)"
leftover="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mutant-sweep.*')"
[[ -z "$leftover" ]] || fail "reverts: temp root left behind: $leftover"

: > "$PIDS"
rows "{\"test\":\"sleep 120 & echo \$! >> '$PIDS'; wait\"}"
"$TOOL" --reverts "$WORK/rows.json" --base "$B2" --timeout 60 > "$WORK/term.out" 2>&1 &
SWEEP=$!
for _ in $(seq 100); do [[ "$(wc -l < "$PIDS")" -ge 1 ]] && break; sleep 0.1; done
[[ "$(wc -l < "$PIDS")" -ge 1 ]] || { kill "$SWEEP"; fail "reverts: TERM case never started a test"; }
kill -TERM "$SWEEP"
n=0
while kill -0 "$SWEEP" 2>/dev/null; do
  if (( ++n > 100 )); then kill -KILL "$SWEEP"; fail "reverts: still running 10 s after TERM"; fi
  sleep 0.1
done
set +e; wait "$SWEEP"; code=$?; set -e
assert_eq 130 "$code"
while read -r pid; do
  ! pid_alive "$pid" || { kill "$pid"; fail "reverts: test child $pid outlived a TERM'd run"; }
done < "$PIDS"
leftover="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'mutant-sweep.*')"
[[ -z "$leftover" ]] || fail "reverts: temp root left behind after TERM: $leftover"

# t-6fa4: coverage is per condition. One fixture per shape; the column and text are exact, so a shape dropped from the scan (which
# falls back to the whole line, or lists nothing) fails here.
R3="$WORK/shapes"; mkdir -p "$R3" && cd "$R3"
git init -q -b main . && git config user.name t && git config user.email t@t
put s.sh '#!/usr/bin/env bash'; put t.sh '#!/usr/bin/env bash'
git add -A && git commit -q -m base
B3="$(git rev-parse HEAD)"
cat >> s.sh <<'EOF'
[[ -n "$x" ]]
[ -f "$x" ]
(( n > 1 ))
[[ ! -L "$x" && $x =~ ^a ]]
if grep -q a f; then :; fi
if a; then :; elif grep -q b f; then :; fi
while read -r a && [[ -n $a ]]; do :; done
cp a b || true
[[ -z $x ]] || return 0
if a && b; then :; fi
[[ -d a && -e b ]] || return 1
awk 'BEGIN {
  if (length(t) >= 3 && t ~ /a/) x = 1
  for (t in r) if (!(t in q)) out(t)
}'
while read -r z; do :; done
EOF
printf 'if (a && b) x();\nif (c) x();\n' > j.js
printf 'package g\n\nfunc f() {\n\tif a && b {\n\t}\n\tif x := g(); x != nil {\n\t}\n}\n' > g.go
printf 'if a and b:\n    pass\nelif c or d:\n    pass\n' > p.py
cat >> t.sh <<'EOF'
[[ ! -e "$mark" && ! -L "$mark" ]] || return 0
cp c d || true
[[ -n $y && -z $z ]] || exit 1
[[ -n $w ]] && :
EOF
git add -A && git commit -q -m change
anyrow() { python3 -I -c 'import json,sys; print(json.dumps({"guard":sys.argv[1],"file":"t.sh","from":sys.argv[2],"to":sys.argv[3],"test":"[[ \"$(git log -1 --format=%s)\" != revert ]] || { echo FAIL: changed; exit 1; }","expect":"FAIL: changed"}))' "$@"; }
shapes() { local IFS=,; printf '[%s]' "$*" > "$WORK/rows.json"; bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B3" --jobs 4; }

shapes "$(anyrow action 'cp c d || true' 'cp c d || false')"
[[ "$code" == 0 ]] || fail "shapes: exit $code: $out"
for want in 's.sh:2:4 -n "$x"' 's.sh:3:3 -f "$x"' 's.sh:4:4 n > 1' 's.sh:5:4 ! -L "$x"' 's.sh:5:17 $x =~ ^a' 's.sh:6:4 grep -q a f' \
  's.sh:7:4 a' 's.sh:7:20 grep -q b f' 's.sh:8:7 read -r a' 's.sh:8:23 -n $a' 's.sh:9:1 cp a b || true' 's.sh:10:1 [[ -z $x ]] || return 0' \
  's.sh:11:4 a' 's.sh:11:9 b' 's.sh:12:4 -d a' 's.sh:12:12 -e b' 's.sh:14:7 length(t) >= 3' 's.sh:14:25 t ~ /a/' 's.sh:15:20 !(t in q)' \
  'j.js:1:5 a' 'j.js:1:10 b' 'j.js:2:5 c' 'g.go:4:5 a' 'g.go:4:10 b' 'g.go:6:15 x != nil' 'p.py:1:4 a' 'p.py:1:10 b' 'p.py:3:6 c' 'p.py:3:11 d'; do
  grep -qxF -- "unproven: $want" "$WORK/out" || fail "shapes: not listed as '$want': $out"
done
[[ "$out" != *'s.sh:17:'* ]] || fail "shapes: a lone while command was listed: $out"
[[ "$out" != *'t.sh:3:'* ]] || fail "shapes: a row that changes only the action did not cover 'X || action': $out"

# the tie-break: a dropped operand with its && covers only that operand (t-ec73's tools/sprint line), in either direction
shapes "$(anyrow first '[[ ! -e "$mark" && ! -L "$mark" ]] || return 0' '[[ ! -L "$mark" ]] || return 0')"
grep -qxF -- 'unproven: t.sh:2:20 ! -L "$mark"' "$WORK/out" || fail "tie-break: the kept operand was covered: $out"
[[ "$out" != *'t.sh:2:4 '* ]] || fail "tie-break: the dropped operand is still listed: $out"
shapes "$(anyrow second '[[ ! -e "$mark" && ! -L "$mark" ]] || return 0' '[[ ! -e "$mark" ]] || return 0')"
grep -qxF -- 'unproven: t.sh:2:4 ! -e "$mark"' "$WORK/out" || fail "tie-break: the kept operand was covered: $out"
[[ "$out" != *'t.sh:2:20 '* ]] || fail "tie-break: the dropped operand is still listed: $out"
# an action-only change of a compound test covers no operand
shapes "$(anyrow act '|| exit 1' '|| exit 0')"
assert_contains "$out" 'unproven: t.sh:4:4 -n $y'
assert_contains "$out" 'unproven: t.sh:4:13 -z $z'
# a row that only inserts covers the condition it is inserted into or beside, on either side
shapes "$(anyrow before '[[ -n $w ]]' '[[ false && -n $w ]]')"
[[ "$out" != *'t.sh:5:4 '* ]] || fail "insertion before: still listed: $out"
shapes "$(anyrow after '-n $w ]]' '-n $w && false ]]')"
[[ "$out" != *'t.sh:5:4 '* ]] || fail "insertion after: still listed: $out"
shapes "$(anyrow outside '[[ -n $w ]]' 'false && [[ -n $w ]]')"
[[ "$out" != *'t.sh:5:4 '* ]] || fail "insertion outside the brackets: still listed: $out"
[[ "$out" == *'t.sh:2:4 '* ]] || fail "insertion: another line was covered: $out"

# the line reader: quotes, nesting, escapes, redirections, groups and a test split over lines. The list for q.sh is exact.
cd "$R3"
B4="$(git rev-parse HEAD)"
cat > q.sh <<'EOF'
[[ "a && b" == "$x" ]]
[[ "a\"b || c" == "$x" ]]
echo 'a\' || true
[[ "$(f "a) || (" )" == x ]]
v="$(g ")" && h)" || return 1
v="$(a $(b) "c && d")" || return 2
echo a\" && [[ -n $p ]]
[[ ( -n a || -n b ) && -n c ]]
if (cd d) && (ls); then :; fi
if ((n > 1)); then :; fi
if ((a) && (b)) z = 1
if ((a || b)) z = 1
arr[ 1 ]=2
  && -z $q ]] || return 1
((cd e && ls) || true)
x=1; cp a b || true
f() { cp a b; } && { rm c || true; }
{ cp a b && mv b c; } || true
cp a b 2>&1 || true
cp a b &>/dev/null || true
cp a b >| c || true
sleep 1 & wait || true
if x; then cp a b || true; fi
athen b || true
echo ${v} || true
: "$(echo "}")"; rm d || true
if ((n > 2))
then :; fi
if ((c) && (d))
  z = 1
if (e)
  z = 2
if [[ -n $a && -n $b ]]; then :; fi
while [[ -n $c || -n $d ]]; do :; done
if ((n > 3)) z = 1
EOF
git add q.sh && git commit -q -m quoting
bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B4" --jobs 4
got="$(grep '^unproven: q\.sh:' "$WORK/out" | sed 's/^unproven: q\.sh://')"
cat > "$WORK/want" <<'EOF'
1:4 "a && b" == "$x"
2:4 "a\"b || c" == "$x"
3:1 echo 'a\' || true
4:4 "$(f "a) || (" )" == x
5:1 v="$(g ")" && h)" || return 1
6:1 v="$(a $(b) "c && d")" || return 2
7:16 -n $p
8:6 -n a
8:14 -n b
8:24 -n c
9:4 (cd d)
9:14 (ls)
10:6 n > 1
11:5 (a)
11:12 (b)
12:6 a
12:11 b
14:6 -z $q
15:2 (cd e && ls) || true
16:6 cp a b || true
17:22 rm c || true
18:1 { cp a b && mv b c; } || true
19:1 cp a b 2>&1 || true
20:1 cp a b &>/dev/null || true
21:1 cp a b >| c || true
22:11 wait || true
23:4 x
23:12 cp a b || true
24:1 athen b || true
25:1 echo ${v} || true
26:18 rm d || true
27:6 n > 2
29:5 (c)
29:12 (d)
31:5 e
33:7 -n $a
33:16 -n $b
34:10 -n $c
34:19 -n $d
35:5 (n > 3)
EOF
want="$(cat "$WORK/want")"
assert_eq "$want" "$got"

# t-6fa4 break-it: each of these left a changed condition unlisted, or crashed the list
R4="$WORK/breakit"; mkdir -p "$R4" && cd "$R4"
git init -q -b main . && git config user.name t && git config user.email t@t
printf '*.crlf.sh text eol=crlf\nattr.sh -diff\n' > .gitattributes
git add -A && git commit -q -m base
B5="$(git rev-parse HEAD)"
printf '#!/bin/bash\necho start\n[ "$1" != no ] || exit 1\necho end\n' > wide.sh
cat > hash.sh <<'EOF'
v="$(printf "%s" "a # b")"; [[ -n $v ]] || exit 1
w=$'it\'s #'; [ -f nope ] && exit 5
case $v in
  a) if grep -q x f; then :; fi ;;
esac
if (cd /) 2>/dev/null && grep -q zz f; then :; fi
if [ -n "$a" ] ||
   test -f nope; then :; fi
if a ||
   [[ -n $p && -n $q ]]; then :; fi
EOF
printf 'switch (k) { case 1: if (ready) f(); }\nif (one &&\n    two) f();\n' > k.js
printf 'if a and b: print("y"[0:])\n' > one.py
printf '#!/bin/bash\n# \0 caf\xe9\n[ -f bin ] || exit 1\n' > nul.sh
printf '#!/bin/bash\n[ -f attr ] || exit 1\n' > attr.sh
printf '#!/bin/bash\n[ -f magic ] || exit 1\n' > ':x.sh'
printf '#!/bin/bash\n#\n#\n#\n[ -f A ] || true\n[ -f B ] || true\n[ -f C ] || true\n' > e.crlf.sh
git add -A && git --literal-pathspecs add ':x.sh' && git commit -q -m change
rm "$R4/e.crlf.sh" && git -C "$R4" checkout -q e.crlf.sh
hrow() { python3 -I -c 'import json,sys; print(json.dumps({"guard":sys.argv[1],"file":sys.argv[1],"from":sys.argv[2],"to":sys.argv[3],"test":"[[ \"$(git log -1 --format=%s)\" != revert ]] || { echo FAIL: changed; exit 1; }","expect":"FAIL: changed"}))' "$@"; }
printf '[%s,%s]' "$(hrow wide.sh $'echo start\n[ "$1" != no ] || exit 1\necho end' $'echo START\n[ "$1" != no ] || exit 1\necho END')" \
  "$(hrow e.crlf.sh '[ -f C ] || true' '[ -f C ] || exit 3')" > "$WORK/rows.json"
bounded "$TOOL" --reverts "$WORK/rows.json" --base "$B5" --jobs 4
[[ "$code" == 0 ]] || fail "break-it: exit $code: $out"
for want in 'wide.sh:3:1 ' 'hash.sh:1:29 ' 'hash.sh:2:17 ' 'hash.sh:4:9 ' 'hash.sh:6:26 ' 'hash.sh:8:4 ' 'hash.sh:10:7 ' 'hash.sh:10:16 ' 'k.js:1:26 ' 'k.js:3:5 ' \
  'one.py:1:4 a' 'nul.sh:3:1 ' 'attr.sh:2:1 ' ':x.sh:2:1 ' 'e.crlf.sh:5:1 ' 'e.crlf.sh:6:1 '; do
  grep -qF -- "unproven: $want" "$WORK/out" || fail "break-it: not listed: '$want': $out"
done
grep -qxF -- 'unproven: one.py:1:10 b' "$WORK/out" || fail "break-it: a python operand ran into its action: $out"
[[ "$out" != *'e.crlf.sh:7:'* ]] || fail "break-it: a CRLF checkout moved the covered condition: $out"

echo "PASS: mutant-sweep"

