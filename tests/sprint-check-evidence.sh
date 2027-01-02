#!/usr/bin/env bash
# sprint-check-evidence (t-a3d7) — `sprint check-evidence <id>`, the pre-flight complete.md step 3 runs before dispatching the
# evaluator: ok only when every top-level evidence log is fresh with exit 0 or covered (evidence.sh check owns those words).
# Runs in a throwaway git repo; nothing touches the real tree or the real .tickets.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/check-evidence.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg" LC_ALL=C
unset CANON_TICKETS_DIR
REPO="$WORK/repo"; ID=t-abcd; ED="$REPO/.tickets/$ID/evidence"
mkdir -p "$REPO" && cd "$REPO"
git init -q -b main . && git config user.name t && git config user.email t@t
mkdir -p ".tickets/$ID" src; echo a > src/a.txt; echo '# t' > ".tickets/$ID/ticket.md"
git add src && git commit -qm base
C1="$(git rev-parse HEAD)"; T="2026-10-14T10:00:00Z"

ce() { set +e; out="$(cd "$REPO" && bash "$ROOT/tools/sprint" check-evidence "$@" 2>&1)"; code=$?; set -e; }
put() { mkdir -p "$(dirname "$ED/$1")"; printf '%b' "$2" > "$ED/$1"; }

# usage
ce; assert_eq 2 "$code"; assert_contains "$out" "usage: sprint check-evidence"
ce nope; assert_eq 2 "$code"
ce 't-abcd;x'; assert_eq 2 "$code"
# t-b266: an id with letters past f (an older or hand-made one, t-3tc4) is a ticket id like any other: it gets past the usage check
# to evidence.sh (no such ticket folder here, so that is what refuses it); only a non-id still gets the usage line
ce t-3tc4; [[ "$out" != *"usage: sprint check-evidence"* ]] || fail "check-evidence refused the letter-and-digit id t-3tc4 as not an id: $out"
for bad in T-3TC4 t- t-3tc t-3tc45 t-3t_4 't-3tc4/../x' 't-3tc4 '; do ce "$bad"; assert_eq 2 "$code"; assert_contains "$out" "usage: sprint check-evidence"; done
# no hand-written hex-only ticket-id pattern is left in the shipped tools or the board's Go source (t-b266: four of them rejected t-3tc4)
hexleft="$(grep -rInE 't-\[(0-9a-f|a-f0-9)\]' "$ROOT/tools" 2>/dev/null | grep -v 'node_modules\|_test.go' | grep -v "^$ROOT/tools/sprint-check-app/tests/" || true)"
[[ -z "$hexleft" ]] || fail "a hex-only ticket-id pattern is back (ids may use a-z and 0-9): $hexleft"
# no evidence at all: nothing to refuse
ce "$ID"; assert_eq 0 "$code"; assert_contains "$out" "no stamped logs"
# fresh exit 0 only: ok
put a.log "HEAD $C1 $T\n\$ bash tests/x.sh\nexit 0\n"; put b.log "HEAD $C1 $T\nexit 0\n"
ce "$ID"; assert_eq 0 "$code"; assert_contains "$out" "check-evidence: ok (2 log(s) fresh with exit 0 or covered)"; assert_count 0 "REFUSE" <(printf '%s' "$out")
# t-a83a: a stamp's `# on` line 3 puts " on: …" in check's line; still ok
put os.log "HEAD $C1 $T\n\$ bash tests/x.sh\n# on Linux 6.8.0 x86_64; bash 5.2.21\nexit 0\n"
ce "$ID"; assert_eq 0 "$code"; assert_contains "$out" "ok      fresh os.log exit=0 (HEAD ${C1:0:7} = graded, $T) on: Linux 6.8.0 x86_64, bash 5.2.21 cmd:"
assert_contains "$out" "check-evidence: ok (3 log(s)"; rm "$ED/os.log"
# each kind of bad log refuses on its own, named, with the fix hints
put c.log "HEAD $C1 $T\nexit 3\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  fresh c.log exit=3"; assert_contains "$out" "1 of 3 log(s)"
assert_contains "$out" "exit=N     fix the failure and re-stamp"; assert_contains "$out" "do not dispatch it yet"
# t-f096: a plain red log: Next leads, only the exit=N row prints (no flake lines, no stale or unstamped row)
assert_eq "Next: sprint evidence stamp $ID c -- <its command>: fix the failure in c.log (exit=3) first" "$(head -n1 <<< "$out")"
assert_count 0 "board-spec-guard.js" <(printf \'%s\' "$out"); assert_count 0 "  stale      " <(printf \'%s\' "$out"); assert_count 0 "  unstamped  " <(printf \'%s\' "$out")
rm "$ED/c.log"
put d.log "no stamp\nexit 0\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  unstamped d.log"; assert_contains "$out" "move a history or off-tree log into a subfolder"
assert_eq "Next: sprint evidence stamp $ID d -- <its command>: d.log has no stamp (or move it into a subfolder of evidence/)" "$(head -n1 <<< "$out")"; assert_count 0 "  exit=N  " <(printf \'%s\' "$out")
# a red full board spec run keeps the flake rows; its stamped command is read from line 2
rm "$ED/d.log"; put spec.log "HEAD $C1 $T\n\$ bash tests/run-board-spec.sh\nexit 1\n"; ce "$ID"
assert_contains "$out" "Next: sprint evidence stamp $ID spec -- bash tests/run-board-spec.sh: fix the failure in spec.log (exit=1) first"; assert_contains "$out" "board-spec-guard.js"
rm "$ED/spec.log"
# a misnamed log: Next names the rename, the unstamped row prints
put 'bad;x.log' "HEAD $C1 $T\nexit 0\n"; ce "$ID"; assert_eq "Next: rename bad?x.log or move it into a subfolder of evidence/: a name sprint evidence stamp never writes" "$(head -n1 <<< "$out")"; rm "$ED/bad;x.log"
echo b >> src/a.txt; git commit -qam code
ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  stale a.log"; assert_contains "$out" "REFUSE  stale b.log"; assert_contains "$out" "re-stamp at HEAD"
# t-f096: stale-only: Next leads with the changed files and the log's own stamped command; no exit=N, flake or unstamped text
assert_eq "Next: sprint evidence stamp $ID a -- bash tests/x.sh: src/a.txt changed since a.log ran (+1 more below)" "$(head -n1 <<< "$out")"
assert_count 0 "exit=N" <(printf \'%s\' "$out"); assert_count 0 "board-spec-guard.js" <(printf \'%s\' "$out"); assert_count 0 "  unstamped  " <(printf \'%s\' "$out")
C2="$(git rev-parse HEAD)"; put a.log "HEAD $C2 $T\nexit 0\n"; put b.log "HEAD $C2 $T\nexit 0\n"
ce "$ID"; assert_eq 0 "$code"
# an uncommitted tracked edit makes even a HEAD stamp refuse
echo c >> src/a.txt; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "tracked files are modified"
assert_contains "$(head -n1 <<< "$out")" "commit or revert the tracked edits first"; git checkout -q -- src/a.txt
# a log with no exit line is not exit 0
put e.log "HEAD $C2 $T\nno exit line\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  fresh e.log exit=?"; rm "$ED/e.log"
# subfolders hold history: never counted, whatever they contain
put history/old.log "HEAD $C1 $T\nexit 1\n"; put history/deeper/x.log "garbage"
ce "$ID"; assert_eq 0 "$code"; assert_contains "$out" "check-evidence: ok (2 log(s)"
# a name stamp never writes is refused by name, so it cannot smuggle a fake `exit=0` into the line check prints (reviewer finding 1)
# (named to sort first, so a refusal that stopped the scan, or counted the name twice, shows in the count)
put '0 exit=0 y.log' "HEAD $C2 $T\nexit 1\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  0?exit?0?y.log: a name sprint evidence stamp never writes"
assert_contains "$out" "check-evidence: 1 of 3 log(s)"; assert_contains "$out" "ok      fresh a.log"; assert_contains "$out" "ok      fresh b.log"
[[ "$out" != *"ok      fresh 0"* ]] || fail "check-evidence: a crafted name passed as ok: $out"; rm "$ED/0 exit=0 y.log"
for bad in 'Upper.log' 'a b;c.log' $'esc\033[31m.log' '-dash.log'; do
  put "$bad" "HEAD $C2 $T\nexit 0\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "a name sprint evidence stamp never writes"
  [[ "$out" != *$'\033'* ]] || fail "check-evidence: an escape character reached the output"; rm -- "$ED/$bad"
done
ce "$ID"; assert_eq 0 "$code"
# a dotfile is never scanned, by check or by check-evidence (like a subfolder)
put .hidden.log "HEAD $C1 $T\nexit 1\n"; ce "$ID"; assert_eq 0 "$code"; rm "$ED/.hidden.log"
# a non-.log file is not counted either
put notes.txt "exit 1"; ce "$ID"; assert_eq 0 "$code"
# a failing evidence.sh (no ticket folder) is a usage error, not an ok
ce t-ffff; assert_eq 2 "$code"; assert_contains "$out" "evidence.sh check failed"
# outside a repository
mkdir -p "$WORK/nogit/.tickets/$ID"; set +e; out="$(cd "$WORK/nogit" && bash "$ROOT/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e
assert_eq 2 "$code"

# t-2ce8: a stale exit-0 log whose stamped argv IS the mutation sweep is a note (the sweep is non-binding), with no stale_evidence event;
# a wrapper that names the sweep later, a failing or unstamped sweep, and any other stale log beside it still refuse
use_fresh_board "$WORK/bin"   # canon_event needs a board binary; a plain clone has none (gitignored)
_ch0_set="${CANON_HOME+x}"; _ch0="${CANON_HOME-}"; export CANON_HOME="$WORK/canon-home"; evcount() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -c '"stale_evidence"' || true; }
CS="$(git rev-parse HEAD)"; echo d >> src/a.txt; git commit -qam later; CL="$(git rev-parse HEAD)"
put a.log "HEAD $CL $T\nexit 0\n"; put b.log "HEAD $CL $T\nexit 0\n"
for cmd in 'mutant-sweep --map x' 'tools/mutant-sweep --check' './tools/mutant-sweep' '/opt/canon/tools/mutant-sweep --map y' 'python3 tools/mutant-sweep.py' 'python3 /opt/c/tools/mutant-sweep.py --map z'; do
  put sweep.log "HEAD $CS $T\n\$ $cmd\nexit 0\n"; before="$(evcount)"; ce "$ID"
  assert_eq 0 "$code"; assert_contains "$out" "  note    stale sweep.log exit=0"; assert_contains "$out" "(non-binding sweep from an older commit: not re-stamped, not reused)"
  [[ "$out" != *REFUSE* ]] || fail "check-evidence refused a stale sweep ($cmd): $out"; assert_eq "$before" "$(evcount)"
done
for cmd in "bash -c 'mutant-sweep --map x'" 'env mutant-sweep --map x' 'echo mutant-sweep' 'tools/mutant-sweepx' 'mutant-sweep.py' 'python3 mutant-sweep.py' 'bash tests/x.sh mutant-sweep'; do
  put sweep.log "HEAD $CS $T\n\$ $cmd\nexit 0\n"; before="$(evcount)"; ce "$ID"
  assert_eq 1 "$code"; assert_contains "$out" "REFUSE  stale sweep.log"; [[ "$out" != *"non-binding sweep"* ]] || fail "check-evidence noted a non-sweep ($cmd): $out"
  [[ "$(evcount)" -gt "$before" ]] || fail "no stale_evidence event for a refused non-sweep ($cmd)"
done
put sweep.log "HEAD $CS $T\n\$ mutant-sweep --map x\nexit 1\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  stale sweep.log exit=1"
put sweep.log "HEAD $CL $T\n\$ mutant-sweep --map x\nexit 1\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  fresh sweep.log exit=1"
put sweep.log "\$ mutant-sweep --map x\nexit 0\n"; ce "$ID"; assert_eq 1 "$code"; assert_contains "$out" "REFUSE  unstamped sweep.log"
put sweep.log "HEAD $CS $T\n\$ mutant-sweep --map x\nexit 0\n"; put b.log "HEAD $CS $T\n\$ bash tests/x.sh\nexit 0\n"; ce "$ID"
assert_eq 1 "$code"; assert_contains "$out" "  note    stale sweep.log"; assert_contains "$out" "REFUSE  stale b.log"
rm "$ED/sweep.log"; put b.log "HEAD $CL $T\nexit 0\n"
# t-e042: restore the run's pinned CANON_HOME (scripts/test.sh), never unset it: later ce calls would write to the user's real log
if [[ -n "$_ch0_set" ]]; then export CANON_HOME="$_ch0"; else unset CANON_HOME; fi

# t-ef9c: a stale full-suite log's `  hint:` line is shown as the recipe under it, never as a REFUSE or a counted log
rm -rf "$ED"; mkdir -p scripts tests; printf 'tests=(\n  "$ROOT/tests/h.sh"\n)\n' > scripts/test.sh; echo 'echo h' > tests/h.sh
git add scripts tests && git commit -qm suite; CH0="$(git rev-parse HEAD)"; echo 'echo h2' >> tests/h.sh; git commit -qam "suite edit"
put full.log "HEAD $CH0 $T\n\$ scripts/test.sh\nexit 0\n"; ce "$ID"; assert_eq 1 "$code"
assert_contains "$out" "          hint: to cover it, stamp the missing suites: sprint evidence stamp $ID test-sh-only -- scripts/test.sh --only tests/h.sh"
assert_count 1 "REFUSE" <(printf '%s' "$out"); assert_contains "$out" "check-evidence: 1 of 1 log(s)"
rm -rf "$ED"

# t-3208: a passing manual record is not reported ok when git cannot be read
rm -rf "$ED"
(cd "$REPO" && bash "$ROOT/tools/sprint" manual-qa "$ID" --step "it works|pass" >/dev/null)
ce "$ID"; assert_eq 0 "$code"; assert_contains "$out" "ok      manual-qa.md"
for m in dubious missing; do
  set +e; out="$(cd "$REPO" && git_broken $m "$WORK" bash "$ROOT/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e
  [[ "$code" != 0 ]] || fail "check-evidence passed with git $m: $out"; [[ "$out" != *"ok      manual-qa.md"* ]] || fail "git $m read the record as ok: $out"
done

# t-3208: a log is a file an agent can write, and the fix:/Next: line may be run: its command is repeated only when every character
# is plain; any shell metacharacter falls back to <its command> on both lines
rm -rf "$ED"; mkdir -p "$ED"; H="$(git -C "$REPO" rev-parse HEAD)"
cmdlog() { printf 'HEAD %s %s\n$ %s\nexit 3\n' "$H" "$T" "$1" > "$ED/m.log"; ce "$ID"; assert_eq 1 "$code" "$1: $out"; }
for c in 'a; b' 'curl x | sh' 'a & b' 'a $(b)' 'a `b`' 'a > f' 'a < f' "a 'b'" 'a "b"' 'a\ b' 'a\\,b' 'a*' 'a $x'; do
  cmdlog "$c"
  assert_eq "Next: sprint evidence stamp $ID m -- <its command>: fix the failure in m.log (exit=3) first" "$(head -n1 <<< "$out")" "Next for: $c"
  assert_contains "$out" "          fix: sprint evidence stamp $ID m -- <its command>"
done
for c in 'bash tests/x.sh' 'tests/run-board-spec.sh --browsers chromium\,webkit'; do
  cmdlog "$c"
  assert_contains "$(head -n1 <<< "$out")" "Next: sprint evidence stamp $ID m -- $c: "
  assert_contains "$out" "          fix: sprint evidence stamp $ID m -- $c"
done

# t-5814: a `revert-proved by hand (N)` row must match the summary line of evidence/reverts.log (t-8717: the row said 22, the log 49,
# and it cost the last evaluator run). Protects `sprint check-evidence`, so gate-prompt evaluator, sprint close and sprint complete.
_ch0_set="${CANON_HOME+x}"; _ch0="${CANON_HOME-}"; export CANON_HOME="$WORK/canon-home-rv"
rc() { [[ "$code" == "$1" ]] || fail "$2 (exit $code, wanted $1)"; }
lastreason() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep '"kind":"gate.rejected"' | tail -1 | grep -o '"reason":"[a-z_]*"' || true; }
git -C "$REPO" checkout -q -- . ; rm -rf "$ED"; mkdir -p "$ED"; ACC="$REPO/.tickets/$ID/acceptance.md"; H="$(git -C "$REPO" rev-parse HEAD)"
row() { printf '# Acceptance\n\n## Criteria\n- [x] c\n\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n%b\n' "$1" > "$ACC"; }
rv() { row "| mutation-test | skipped | revert-proved by hand $1 |"; }
sum() { printf 'PROVED %s  SURVIVED 0  ELSEWHERE 0  TIMEOUT 0  BAD-EXPECT 0\nunproven total: 0 (per condition)' "$1"; }
rlog() { local body="$1" head="${2:-$H}"; printf 'HEAD %s %s\n$ mutant-sweep --reverts .tickets/%s/evidence/reverts.json\n%b\nexit 0\n' "$head" "$T" "$ID" "$body" > "$ED/reverts.log"; }
quiet() { [[ "$out" != *"line "*": "* && "$out" != *"syntax error"* && "$out" != *"No such file"* && "$out" != *"Permission denied"* ]] || fail "t-5814: shell error text: $out"; }
W_CMD="sprint wrapup-row $ID mutation-test skipped \"revert-proved by hand (49)\""
S_CMD="sprint evidence stamp $ID reverts -- mutant-sweep --reverts .tickets/$ID/evidence/reverts.json"

# mismatch: both numbers, the fix on line 1, its own event reason; the per-guard PROVED lines are never the count
rv '(22)'; rlog "PROVED g.sh one\nPROVED 22 g.sh\n$(sum 49)"; ce "$ID"; quiet
rc 1 "mismatch: $out"; assert_contains "$out" "REFUSE  mutation-test row says revert-proved by hand (22) but reverts.log says PROVED 49"
assert_eq "Next: $W_CMD: the count must match reverts.log" "$(head -n1 <<< "$out")"; assert_eq '"reason":"revert_count"' "$(lastreason)"
ce "$ID" --close; rc 1 "mismatch --close: $out"; assert_contains "$out" "but reverts.log says PROVED 49"
# equal counts, text after the bracket, leading zeros, CRLF, a NUL on another line: no refusal
for r in '(49)' '(49): every guard' '(049)'; do rv "$r"; rlog "$(sum 49)"; ce "$ID"; quiet; rc 0 "equal $r: $out"; done
printf '# Acceptance\r\n\r\n## Wrapup Gates\r\n| Gate | Status | Notes |\r\n|---|---|---|\r\n| mutation-test | skipped | revert-proved by hand (49) |\r\n' > "$ACC"
printf 'HEAD %s %s\r\n$ mutant-sweep --reverts x\r\n%s\r\nexit 0\n' "$H" "$T" "$(sum 49)" > "$ED/reverts.log"; ce "$ID"; quiet; rc 0 "CRLF: $out"
printf 'HEAD %s %s\r\n$ mutant-sweep --reverts x\r\n%s\r\nexit 0\n' "$H" "$T" "$(sum 22)" > "$ED/reverts.log"; ce "$ID"; rc 1 "CRLF mismatch: $out"
rv '(49)'; rlog "a\0b\n\0$(sum 49)"; ce "$ID"; quiet; rc 0 "NUL: $out"
rv '(123456789012345678901234567890)'; rlog "$(sum 49)"; ce "$ID"; quiet; rc 1 "30 digits: $out"
# rows that are not read: ran, another reason, a bracket that holds more than digits
for r in '| mutation-test | ran | revert-proved by hand (22) |' '| mutation-test | skipped | no logic file (22) |' \
  '| mutation-test | skipped | revert-proved by hand (16 rules, evidence/x.md) |' '| mutation-test | skipped | revert-proved by hand (.tickets/x) |' \
  '| mutation-test | skipped | revert-proved by hand |'; do
  row "$r"; rm -f "$ED/reverts.log"; ce "$ID"; rc 0 "not read: $r: $out"
done
# the row with no usable log: missing (with an empty evidence/ and with none), symlink, unreadable, no summary, two summaries
unusable() { ce "$ID"; quiet; rc 1 "$1: $out"; assert_contains "$out" "REFUSE  mutation-test row says revert-proved by hand (49) but reverts.log $1"; assert_contains "$out" "Next: "; }
rv '(49)'; rm -f "$ED/reverts.log"; unusable "is missing"; assert_eq "Next: $S_CMD: reverts.log is missing" "$(head -n1 <<< "$out")"; assert_eq '"reason":"revert_count"' "$(lastreason)"
rm -rf "$ED"; unusable "is missing"; mkdir -p "$ED"
rlog "$(sum 49)"; mv "$ED/reverts.log" "$WORK/real.log"; ln -s "$WORK/real.log" "$ED/reverts.log"; unusable "is a symlink"; rm "$ED/reverts.log"
rlog "$(sum 49)"; chmod 000 "$ED/reverts.log"
if [[ ! -r "$ED/reverts.log" ]]; then ce "$ID"; rc 1 "unreadable: $out"; assert_contains "$out" "reverts.log cannot be read"; fi
chmod 644 "$ED/reverts.log"
rlog "PROVED g.sh one"; unusable "has 0 summary lines"; assert_eq "Next: $S_CMD: reverts.log has 0 summary lines" "$(head -n1 <<< "$out")"
rlog "$(sum 49)\n$(sum 49)"; unusable "has 2 summary lines"
# an earlier refusal keeps Next: and today's reason; the row's refusal is still listed
rv '(22)'; rlog "$(sum 49)"; printf 'HEAD %s %s\nexit 0\n' "$C1" "$T" > "$ED/c.log"; ce "$ID"; rc 1 "t-5814: $out"
assert_contains "$(head -n1 <<< "$out")" "changed since c.log ran"; assert_contains "$out" "but reverts.log says PROVED 49"; assert_eq '"reason":"stale_evidence"' "$(lastreason)"
rm "$ED/c.log"
# a Manual ticket is refused too (every other red log there is only a note)
cp "$REPO/.tickets/$ID/ticket.md" "$WORK/ticket.saved"
printf -- '---\nid: %s\nmanual: true\n---\n# t\n' "$ID" > "$REPO/.tickets/$ID/ticket.md"
(cd "$REPO" && bash "$ROOT/tools/sprint" manual-qa "$ID" --step "it works|pass" >/dev/null)
ce "$ID"; rc 1 "manual: $out"; assert_contains "$out" "but reverts.log says PROVED 49"
rm -f "$ED/reverts.log"; ce "$ID"; rc 1 "manual, no log: $out"; assert_contains "$out" "but reverts.log is missing"
ce "$ID" --close; rc 1 "--close, no log: $out"; assert_contains "$out" "but reverts.log is missing"
cp "$WORK/ticket.saved" "$REPO/.tickets/$ID/ticket.md"; rm -f "$ED/manual-qa.md"
# a byte that is not UTF-8, in another row or in this one, does not switch the check off (this suite's LC_ALL=C would hide it)
rlog "$(sum 49)"
for r in '| doc-audit | ran | caf\xe9 |\n| mutation-test | skipped | revert-proved by hand (22) |' '| mutation-test | skipped | revert-proved by hand (22) caf\xe9 |'; do
  row "$r"; LC_ALL=en_US.UTF-8 ce "$ID"; rc 1 "bad byte: $out"; assert_contains "$out" "but reverts.log says PROVED 49"
done
# every matching row is checked, not only the first; a zero count matches zero and nothing else
row '| mutation-test | skipped | revert-proved by hand (49) |\n| mutation-test | skipped | revert-proved by hand (22) |'
ce "$ID"; rc 1 "second row: $out"; assert_contains "$out" "by hand (22) but reverts.log says PROVED 49"
rv '(0)'; rlog "$(sum 0)"; ce "$ID"; quiet; rc 0 "zero: $out"
rv '(1)'; ce "$ID"; rc 1 "one against zero: $out"; assert_contains "$out" "says PROVED 0"
rv '(49)'; rlog "$(sum 049)"; ce "$ID"; quiet; rc 0 "padded log count: $out"
rlog "$(sum 49)"
# t-6fa4: every `unproven:` condition needs its own line in reverts-triage.md. Protects `sprint check-evidence` (and so gate-prompt
# evaluator, sprint close and sprint complete) from an evaluator run that fails on a condition nobody answered.
TRI="$ED/reverts-triage.md"
ulog() { local total="$1"; shift; rlog "$(printf 'PROVED 49  SURVIVED 0  ELSEWHERE 0  TIMEOUT 0  BAD-EXPECT 0\n'; (( $# )) && printf 'unproven: %s\n' "$@"; printf 'unproven total: %s (per condition)' "$total")"; }
two() { ulog 2 'tools/g.sh:3:11 -n "$secret"' 'tools/h x.sh:5:4 ! -L "$d"'; }
ans() { printf -- '- tools/g.sh:3:11 — %b\n- tools/h x.sh:5:4 — system: cd fails\n' "$1" > "$TRI"; }
refused() { ce "$ID"; quiet; rc 1 "$1: $out"; assert_contains "$out" "REFUSE  mutation-test row says revert-proved by hand but $1"; }
rv '(49)'; rm -f "$TRI"; two
refused "2 unproven condition(s) have no answer (reverts-triage.md is missing): tools/g.sh:3:11 tools/h?x.sh:5:4"
assert_contains "$(head -n1 <<< "$out")" "Next: give each a row"; assert_eq '"reason":"revert_unproven"' "$(lastreason)"
[[ "$out" != *secret* && "$out" != *'-L "'* ]] || fail "t-6fa4: source text repeated: $out"
ce "$ID" --close; rc 1 "unanswered --close: $out"; assert_contains "$out" "have no answer"
# answered: every allowed word
for w in covered message system not-a-check; do ans "$w: a second check does it"; ce "$ID"; quiet; rc 0 "answered $w: $out"; done
# a reason may mention the phrase inside a longer one
ans 'covered: no failing test is possible, line 9 checks it first'; ce "$ID"; rc 0 "longer reason: $out"
# not an answer: each leaves tools/g.sh:3:11 unanswered
one="1 unproven condition(s) have no answer: tools/g.sh:3:11"
for r in 'covered: no failing test' 'system: (no failing test)' 'covered: .' 'covered: No failing test.' 'covered:' 'covered:   ' 'because: a second check' 'a second check covers it'; do
  ans "$r"; refused "$one"
done
printf -- '- tools/h x.sh:5:4 — system: cd fails\n' > "$TRI"; base="$(cat "$TRI")"
for l in '- tools/g.sh:3 — covered: x' '- tools/g.sh — covered: x' '- tools/g.sh:3:12 — covered: x' '- tools/g.sh:4:11 — covered: x' \
  '- tools/other.sh:3:11 — covered: x' '- tools/g.sh:3:11, tools/h x.sh:5:4 — covered: x' '- tools/g.sh:3:11 - covered: x' 'tools/g.sh:3:11 — covered: x'; do
  printf '%s\n%s\n' "$base" "$l" > "$TRI"; refused "$one"
done
# unusable triage file
rm -f "$TRI"; ans 'covered: x'; mv "$TRI" "$WORK/tri.md"; ln -s "$WORK/tri.md" "$TRI"
refused "2 unproven condition(s) have no answer (reverts-triage.md is a symlink)"; rm "$TRI"
ans 'covered: x'; chmod 000 "$TRI"
if [[ ! -r "$TRI" ]]; then refused "2 unproven condition(s) have no answer (reverts-triage.md cannot be read)"; fi
chmod 644 "$TRI"
# CRLF, a NUL and a byte that is not UTF-8 change no answer
printf -- '- tools/g.sh:3:11 — covered: caf\xe9 \0x\r\n- tools/h x.sh:5:4 — system: cd fails\r\n' > "$TRI"; LC_ALL=en_US.UTF-8 ce "$ID"; quiet; rc 0 "CRLF, NUL, bad byte: $out"
# the clean-up of both files: a CR or a NUL neither hides an answer nor makes one (tools/sprint, _reverts_unproven_check)
printf -- '- tools/g.sh:3:11 \xe2\x80\x94 covered: no failing test\r\n- tools/h x.sh:5:4 \xe2\x80\x94 system: cd fails\r\n' > "$TRI"; refused "1 unproven condition(s) have no answer: tools/g.sh:3:11"
printf -- '- tools/g.sh:3\0:11 \xe2\x80\x94 covered: x\n- tools/h x.sh:5:4 \xe2\x80\x94 system: cd fails\n' > "$TRI"; ce "$ID"; quiet; rc 0 "NUL in a triage key: $out"
ans 'covered: x'
P2='PROVED 49  SURVIVED 0  ELSEWHERE 0  TIMEOUT 0  BAD-EXPECT 0'
rlog "$P2\nunproven: tools/g.sh:3:11 x\r\nunproven total: 1 (per condition)\r"; ce "$ID"; quiet; rc 0 "CRLF log: $out"
rlog "$P2\nunproven: tools/g.sh:3:11 x\nunproven total: 1\0000 (per condition)"; ce "$ID"; quiet; rc 0 "NUL in the log: $out"
two
# unusable log: each refuses with the stamp command, whatever the triage says
ans 'covered: x'
old="reverts.log is from an older mutant-sweep (lines not listed per condition)"
badlog() { rlog "$1"; refused "$2"; assert_eq "Next: $S_CMD: $2" "$(head -n1 <<< "$out")"; assert_eq '"reason":"revert_unproven"' "$(lastreason)"; }
P='PROVED 49  SURVIVED 0  ELSEWHERE 0  TIMEOUT 0  BAD-EXPECT 0'
badlog "$P\nunproven total: 0" "$old"
badlog "$P\nunproven: tools/g.sh:3 x\nunproven total: 1 (per condition)" "$old"
badlog "$P" "reverts.log has 0 unproven total lines"
badlog "$P\nunproven total: 0 (per condition)\nunproven total: 0 (per condition)" "reverts.log has 2 unproven total lines"
badlog "$P\nunproven: tools/g.sh:3:11 x\nunproven total: 0 (per condition)" "reverts.log lists 1 unproven lines but its total says 0"
# silent: no row of this kind, or nothing unproven
rm -f "$TRI"; two
for r in '| mutation-test | ran | revert-proved by hand (49) |' '| mutation-test | skipped | 49 reverts proved, evidence/reverts.log |' '| doc-audit | ran | x |'; do
  row "$r"; ce "$ID"; rc 0 "silent: $r: $out"
done
rv '(49)'; ulog 0; ce "$ID"; quiet; rc 0 "total 0, no triage: $out"
# another refusal keeps its reason and Next:; this one is still listed
two; printf 'HEAD %s %s\nexit 0\n' "$C1" "$T" > "$ED/c.log"; ce "$ID"; rc 1 "t-6fa4 with c.log: $out"
assert_contains "$(head -n1 <<< "$out")" "changed since c.log ran"; assert_contains "$out" "have no answer"; assert_eq '"reason":"stale_evidence"' "$(lastreason)"
rm "$ED/c.log"
# C7: with the row, a log that is not fresh and green refuses, answered or not
ulog 0; echo e >> "$REPO/src/a.txt"; git -C "$REPO" commit -qam after
stale="reverts.log is not fresh with exit 0 at this commit"
refused "$stale"; assert_eq "Next: $S_CMD: $stale" "$(head -n1 <<< "$out")"; assert_eq '"reason":"revert_unproven"' "$(lastreason)"
ce "$ID" --close; rc 1 "stale --close: $out"; assert_contains "$out" "$stale"
[[ "$out" != *"note    stale reverts.log"* ]] || fail "t-6fa4: a stale reverts.log was also noted as non-binding: $out"
H="$(git -C "$REPO" rev-parse HEAD)"; rlog "$P\nunproven total: 0 (per condition)"; sed -i.bak 's/^exit 0$/exit 1/' "$ED/reverts.log"; rm "$ED/reverts.log.bak"; refused "$stale"
# without the row, a stale sweep log is still a note
row '| mutation-test | ran | swept |'; ulog 0; echo f >> "$REPO/src/a.txt"; git -C "$REPO" commit -qam after2; ce "$ID"; rc 0 "stale, no row: $out"; assert_contains "$out" "note    stale reverts.log"
rm -rf "$ED" "$ACC"
if [[ -n "$_ch0_set" ]]; then export CANON_HOME="$_ch0"; else unset CANON_HOME; fi

# t-e2cf: the tests the callers list names must have run green before the evaluator. prod path: `sprint check-evidence` (the gate) and
# `sprint fast-evidence` (its one fix). A fixture project with its own suites, suite map and a stub board runner.
L="$WORK/listed"; mkdir -p "$L"; cd "$L"
git init -q -b main . && git config user.name t && git config user.email t@t
mkdir -p ".tickets/$ID/evidence" src tests scripts tools
echo '# t' > ".tickets/$ID/ticket.md"; printf '.tickets/\n' > .gitignore
printf 'function greetUser() { return 1; }\n' > src/app.js
printf '#!/usr/bin/env bash\n# calls greetUser\nexit 0\n' > tests/a.sh
printf '#!/usr/bin/env bash\nexit 0\n' > tests/b.sh
printf '#!/usr/bin/env bash\n[ ! -f "$ROOT/red" ] || exit 1\nexit 0\n' > tests/c.sh
printf 'greet_helper() { echo greetUser; }\n' > tests/helpers.sh
cat > tests/sprint-check-app.spec.js <<'JS'
test('greets "x" $(touch pwned) `y` | z (${n})', async () => {
  greetUser();
});
test('joined ' + name, async () => {
  greetUser();
});
test('other', async () => {});
JS
cat > tests/run-board-spec.sh <<'SH'
#!/usr/bin/env bash
# stub board runner: records each listed case as run, as the real one does from Playwright's report
while (( $# )); do [[ "$1" != --listed ]] || base="$2"; shift; done
[[ ! -f red ]] || { echo "stub: a listed case failed"; exit 1; }
"$EVSH" listed --base "$base" | awk -F'\t' '$1 == "case" { print "run-board-spec: listed case " $2 " ran" }'
SH
cat > scripts/test.sh <<'SH'
#!/usr/bin/env bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; export ROOT
tests=(
  "$ROOT/tests/a.sh"
  "$ROOT/tests/b.sh"
  "$ROOT/tests/c.sh"
)
[[ "${1:-}" != --list ]] || { printf 'tests/a.sh\ntests/b.sh\ntests/c.sh\n'; exit 0; }
want=(); while (( $# )); do [[ "$1" != --only ]] || { want+=("$2"); shift; }; shift; done
(( ${#want[@]} )) || want=(tests/a.sh tests/b.sh tests/c.sh)
for t in "${want[@]}"; do bash "$ROOT/$t" || exit 1; echo "ran $t"; done
SH
printf 'src/*  tests/b.sh\n' > tests/suite-map.txt
chmod +x scripts/test.sh tests/run-board-spec.sh
git add .gitignore src tests scripts && git commit -qm base
export EVSH="$ROOT/tools/evidence.sh"
lce() { set +e; out="$(cd "$L" && bash "$ROOT/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e; }
lfe() { set +e; out="$(cd "$L" && bash "$ROOT/tools/sprint" fast-evidence "$ID" 2>&1)"; code=$?; set -e; }
led="$L/.tickets/$ID/evidence"

# C6: on main itself there is no base: said, never refused
lce; assert_eq 0 "$code" "$out"; assert_contains "$out" "the tests it names were not checked: no base to compare with"
git checkout -qb work
sed -i.bak 's/return 1/return 2/' src/app.js; rm src/app.js.bak; git commit -qam change

# C4: nothing has run at all: refused, with the one fix
lce; assert_eq 1 "$code" "$out"
assert_contains "$out" "Next: sprint fast-evidence $ID"
assert_contains "$out" "ran the suite(s) the callers list names: tests/a.sh"
assert_contains "$out" "REFUSE  stale board-spec-listed.log exit=? (the callers list names 1 board case(s) and none has run)"
# C7: the helper and the joined title are shown, never required
assert_contains "$out" "listed but not required (no suite, or no case title): tests/helpers.sh and the board spec's line(s) 5"
[[ ! -e pwned && ! -e "$L/.tickets/pwned" ]] || fail "check-evidence ran a case title"
[[ "$out" != *'touch pwned'* ]] || fail "check-evidence printed a case title: $out"

# C2, C3: fast-evidence stamps the map's suite, the listed one and the listed board case
lfe; assert_eq 0 "$code" "$out"
assert_contains "$(sed -n 2p "$led/test-sh-fast.log")" "--only tests/a.sh"
assert_contains "$(sed -n 2p "$led/test-sh-fast.log")" "--only tests/b.sh"
assert_eq "\$ tests/run-board-spec.sh --runs 1 --browsers chromium --listed $(git rev-parse main)" "$(sed -n 2p "$led/board-spec-listed.log")"
lce; assert_eq 0 "$code" "$out"

# C8: the list in evidence/ is not read: an empty one changes nothing
: > "$led/callers.tsv"; rm "$led/board-spec-listed.log"; lce; assert_eq 1 "$code"; assert_contains "$out" "board-spec-listed.log"
# C4: a log without the case, and a log stamped with another command
lfe; assert_eq 0 "$code" "$out"
sed -i.bak '/listed case/d' "$led/board-spec-listed.log"; rm "$led/board-spec-listed.log.bak"
lce; assert_eq 1 "$code"; assert_contains "$out" "not every case is recorded as run"
lfe; sed -i.bak '2s/chromium/webkit/' "$led/board-spec-listed.log"; rm "$led/board-spec-listed.log.bak"
lce; assert_eq 1 "$code"; assert_contains "$out" "another command or base"
# that log is never deferred as a heavy one, whatever command was stamped under its name
EVSH="$EVSH" bash "$ROOT/tools/evidence.sh" stamp "$ID" board-spec-listed -- tests/run-board-spec.sh >/dev/null 2>&1 || true
lce; assert_eq 1 "$code" "a bare board command passed as the listed run: $out"; assert_contains "$out" "REFUSE  stale board-spec-listed.log"
# a scan cut short is never kept: the next one, with time, names the suite again
rm -rf "$L/.git/canon/listed"
out="$(cd "$L" && CANON_CALLERS_MAX_S=0 bash "$ROOT/tools/evidence.sh" listed "$ID")"; assert_contains "$out" "incomplete"
out="$(cd "$L" && bash "$ROOT/tools/evidence.sh" listed "$ID")"; assert_contains "$out" "tests/a.sh" "the cut list stuck"
lfe

# C4: a red board log: fix first, then the same command
echo x > red; lfe; assert_eq 1 "$code" "$out"; rm red
lce; assert_eq 1 "$code"; assert_contains "$out" "Next: sprint fast-evidence $ID: fix the failure in board-spec-listed.log (exit=1) first"

# told, never refused: a Manual ticket, and a pipeline with fast-evidence off
rm "$led/board-spec-listed.log"
mkdir -p canon-config; printf 'extends: canon-default\noff: [fast-evidence]\n' > canon-config/pipeline.yaml
git add canon-config; git commit -qm off; lfe >/dev/null; rm "$led/board-spec-listed.log"
lce; assert_eq 0 "$code" "$out"; assert_contains "$out" "(not required: this pipeline has fast-evidence off)"
# only canon's own lines are excused: a stale log whose command merely holds the words is refused as any other
printf 'HEAD %s %s\n$ echo callers list names\nexit 0\n' "$(git rev-parse HEAD~1)" "$T" > "$led/forged.log"
lce; assert_eq 1 "$code" "a log's own words excused it: $out"; assert_contains "$out" "REFUSE  stale forged.log"; rm "$led/forged.log"
git reset -q --hard HEAD~1; rm -rf "$led"; mkdir -p "$led"
mkdir -p canon-config; printf 'extends: canon-default\noff: [fast-evidence]\n' > canon-config/pipeline.yaml
"$ROOT/tools/evidence.sh" stamp "$ID" test-sh-fast -- scripts/test.sh --only tests/b.sh >/dev/null 2>&1
lce; assert_eq 0 "$code" "fast-evidence off, a fast log short of a listed suite: $out"
assert_contains "$out" "the callers list names: tests/a.sh"; rm "$led/test-sh-fast.log"
rm -rf canon-config "$led"; mkdir -p "$led"

# C3: the full suite standing in (an unmapped path) still stamps the board cases, and covers the listed suites
echo 'x' > unmapped.txt2; git add unmapped.txt2; git commit -qm unmapped
lfe; assert_eq 0 "$code" "$out"; [[ -f "$led/test-sh.log" && -f "$led/board-spec-listed.log" ]] || fail "full suite: a log is missing: $(ls "$led") $out"
lce; assert_eq 0 "$code" "$out"

# C6: a failed scan refuses and says why
nc="$WORK/nocallers"; mkdir -p "$nc"; cp -R "$ROOT/tools" "$nc/tools"; cp -R "$ROOT/skills" "$nc/skills"; rm "$nc/tools/callers.sh"
# one ticket's failing list leaves another ticket's answer as it was
other=t-zzzz; mkdir -p ".tickets/$other/evidence"; echo '# o' > ".tickets/$other/ticket.md"
oce() { set +e; out="$(cd "$L" && bash "$ROOT/tools/sprint" check-evidence "$other" 2>&1)"; code=$?; set -e; }
oce; obefore="$code $out"
set +e; out="$(cd "$L" && bash "$nc/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e
assert_eq 1 "$code" "$out"; assert_contains "$out" "the callers list could not be computed"
lce; assert_eq 0 "$code" "a failed scan stuck to the next answer: $out"
oce; assert_eq "$obefore" "$code $out"; rm -rf ".tickets/$other"
# a Manual ticket is told, never refused for the listed tests (its own manual-QA rule still applies)
printf -- '---\nmanual: true\n---\n# t\n' > ".tickets/$ID/ticket.md"; mv "$led/test-sh.log" "$WORK/test-sh.keep"; rm "$led/board-spec-listed.log"
lce; assert_contains "$out" "note    stale board-spec-listed.log"; assert_contains "$out" "(not required: a Manual ticket"
[[ "$out" != *"REFUSE  stale board-spec-listed"* ]] || fail "a Manual ticket was refused for the listed tests: $out"
echo '# t' > ".tickets/$ID/ticket.md"; mv "$WORK/test-sh.keep" "$led/test-sh.log"
# the kept list: an entry that skips the base lookup is written only when the lookup gave a base
tb_stub() { printf '#!/usr/bin/env bash\ncase "$1" in --help) echo "  ticket-base --project <root> <id>";; ticket-base) %s;; *) exit 9;; esac\n' "$1" > "$WORK/tbstub"; chmod +x "$WORK/tbstub"; }
kept() { rm -rf "$L/.git/canon/listed"; (cd "$L" && SPRINT_CHECK_BIN="$WORK/tbstub" bash "$ROOT/tools/evidence.sh" listed "$ID" >/dev/null); ls "$L/.git/canon/listed" | wc -l | tr -d ' '; }
tb_stub 'exit 1'; assert_eq 1 "$(kept)" "a failed ticket-base lookup left an entry that skips it"
tb_stub "git -C '$L' rev-parse main"; assert_eq 2 "$(kept)"
cd "$REPO"

# t-836a (C6): an optional suite (no full run starts it) the change touches needs an ok log of its own, whatever else the change selects
O="$WORK/opt"; oid=t-abcd; oed="$O/.tickets/$oid/evidence"
mkdir -p "$O/.tickets/$oid" "$O/scripts" "$O/tests" "$O/bench" "$O/src"; cd "$O"
git init -q -b main . && git config user.name t && git config user.email t@t
echo '.tickets/' > .gitignore; echo '# t' > ".tickets/$oid/ticket.md"; echo a > src/a; echo a > bench/a; echo a > hub
cat > scripts/test.sh <<'SH'
#!/usr/bin/env bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
tests=(
  "$ROOT/tests/a.sh"
)
OPTIONAL=(
  "$ROOT/tests/opt.sh"
)
[[ "${1:-}" != --list ]] || { echo tests/a.sh; exit 0; }
[[ "${1:-}" != --list-optional ]] || { echo tests/opt.sh; exit 0; }
want=(); while (( $# )); do [[ "$1" != --only ]] || { want+=("$2"); shift; }; shift; done
(( ${#want[@]} )) || want=(tests/a.sh)
for t in "${want[@]}"; do bash "$ROOT/$t" || exit 1; done
SH
echo 'exit 0' > tests/a.sh; printf '[ ! -f red ] || exit 1\n' > tests/opt.sh
printf 'bench/* tests/opt.sh\nhub ALL\nsrc/* tests/a.sh\n' > tests/suite-map.txt
chmod +x scripts/test.sh
git add .gitignore scripts tests bench src hub && git commit -qm base
git checkout -qb work
oce() { set +e; out="$(cd "$O" && bash "$ROOT/tools/sprint" check-evidence "$oid" "$@" 2>&1)"; code=$?; set -e; }
ofe() { set +e; out="$(cd "$O" && bash "$ROOT/tools/sprint" fast-evidence "$oid" 2>&1)"; code=$?; set -e; }
change() { git reset -q --hard main; rm -rf "$oed"; for f in "$@"; do echo b >> "$f"; done; git commit -qam change; }
miss='the change touches an optional suite no full run starts, and no ok log at this commit ran it: tests/opt.sh'

change bench/a
oce; assert_eq 1 "$code" "$out"; assert_contains "$out" "$miss"; assert_contains "$out" "Next: sprint fast-evidence $oid"
change bench/a hub   # the hub selects the full suite, which never starts the optional one
oce; assert_eq 1 "$code" "$out"; assert_contains "$out" "$miss"
ofe; assert_eq 0 "$code" "$out"; assert_contains "$(sed -n 2p "$oed/test-sh-optional.log")" "--only tests/opt.sh"
oce; assert_eq 0 "$code" "$out"; oce --close; assert_eq 0 "$code" "$out"
change tests/opt.sh hub   # the suite's own file, no map row for it
oce; assert_eq 1 "$code" "$out"; assert_contains "$out" "$miss"
oce --close; assert_eq 1 "$code" "--close passed a missing optional suite: $out"; assert_contains "$out" "$miss"
change bench/a; ofe; assert_eq 0 "$code" "$out"
echo c >> src/a; git commit -qam later   # stale
oce; assert_eq 1 "$code" "$out"; assert_contains "$out" "test-sh-optional.log"
change bench/a; touch red; ofe; assert_eq 1 "$code" "$out"; rm red
oce; assert_eq 1 "$code" "a red optional log passed: $out"; assert_contains "$out" "$miss"
change src/a; oce; [[ "$out" != *"optional suite"* ]] || fail "an untouched optional suite was asked for: $out"

# a leftover optional log nothing needs any more is retired by fast-evidence, whether the change stopped touching the suite or the
# fast run now runs it itself
change bench/a hub; ofe; assert_eq 0 "$code" "$out"
git checkout -q main -- bench/a; git commit -qm unbench; ofe; assert_eq 0 "$code" "$out"
[[ ! -e "$oed/test-sh-optional.log" ]] || fail "the optional log nothing needs was left: $out"
oce; [[ "$out" != *"test-sh-optional"* ]] || fail "a retired optional log is still refused: $out"
change bench/a hub; ofe; assert_eq 0 "$code" "$out"
git checkout -q main -- hub; git commit -qm unhub; ofe; assert_eq 0 "$code" "$out"
[[ ! -e "$oed/test-sh-optional.log" ]] || fail "the optional log the fast run replaced was left: $out"
oce; assert_eq 0 "$code" "$out"
# a new optional stamp keeps the suite the old one held: two optional suites, needed one after the other
git reset -q --hard main; rm -rf "$oed"; first_main="$(git rev-parse main)"; git checkout -qb two
sed -i.bak -e 's|^  "\$ROOT/tests/opt.sh"$|&\
  "$ROOT/tests/opt2.sh"|' -e 's|echo tests/opt.sh;|printf "%s\\n" tests/opt.sh tests/opt2.sh;|' scripts/test.sh; rm -f scripts/test.sh.bak
echo 'exit 0' > tests/opt2.sh; mkdir -p bench2; echo a > bench2/a; echo 'bench2/* tests/opt2.sh' >> tests/suite-map.txt
git add scripts tests bench2; git commit -qm two-base; git branch -qf main HEAD
echo b >> bench/a; echo b >> bench2/a; echo b >> hub; git commit -qam both
(cd "$O" && bash "$ROOT/tools/sprint" evidence stamp "$oid" test-sh-optional -- scripts/test.sh --only tests/opt.sh >/dev/null 2>&1) || fail "stamp one optional suite"
ofe; assert_eq 0 "$code" "$out"   # only opt2 is missing; the new log must still hold opt
assert_contains "$(sed -n 2p "$oed/test-sh-optional.log")" "tests/opt.sh"; assert_contains "$(sed -n 2p "$oed/test-sh-optional.log")" "tests/opt2.sh"
oce; assert_eq 0 "$code" "$out"
git checkout -q work; git branch -qf main "$first_main"; git branch -qD two
# a runner that spells its optional suites another way sees no change
change bench/a; printf '#!/usr/bin/env bash\nALL=(unit)\nOPTIONAL=(slow)\n[[ "${1:-}" != --list ]] || echo unit\n[[ "${1:-}" != --list-optional ]] || echo slow\n' > scripts/test.sh
git commit -qam shape; oce; [[ "$out" != *"optional suite"* && "$out" != *"test-sh-optional"* ]] || fail "another runner shape was refused: $out"

# told, never refused: a Manual ticket, and fast-evidence off
change bench/a
printf -- '---\nmanual: true\n---\n# t\n' > ".tickets/$oid/ticket.md"; oce
assert_contains "$out" "note    stale test-sh-optional.log"; [[ "$out" != *"REFUSE  stale test-sh-optional"* ]] || fail "a Manual ticket was refused: $out"
echo '# t' > ".tickets/$oid/ticket.md"
mkdir -p canon-config; printf 'extends: canon-default\noff: [fast-evidence]\n' > canon-config/pipeline.yaml; git add canon-config; git commit -qm off
oce; assert_eq 0 "$code" "$out"; assert_contains "$out" "note    stale test-sh-optional.log"
# no change at all for a project with no suite map, or no scripts/test.sh
change bench/a; git rm -q tests/suite-map.txt; git commit -qm nomap; oce; [[ "$out" != *"optional suite"* ]] || fail "no map: $out"
change bench/a; git rm -q scripts/test.sh; git commit -qm norunner; oce; [[ "$out" != *"optional suite"* ]] || fail "no runner: $out"
cd "$REPO"

echo "sprint-check-evidence: ok"
