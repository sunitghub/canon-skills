#!/usr/bin/env bash
# evidence (t-e3cd) — tools/evidence.sh writes builder evidence that names the commit that was tested (`stamp`) and tells a gate whether a
# log is still good for a given head (`check`). `check` reads files an agent wrote, so the hostile shapes and a random loop are here.
# Everything runs in a throwaway git repo; nothing touches the real tree or the real .tickets.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
EV="$ROOT/tools/evidence.sh"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg" LC_ALL=C
unset CANON_TICKETS_DIR   # a stamp taken for the whole suite sets it (plain-clone workflow); every call here must use the throwaway repo's own .tickets/
export SPRINT_CHECK_BIN="$WORK/no-board"   # t-c542: the uname fallback below; the `canon-go machine` header has its own block
REPO="$WORK/repo"; ID="t-abcd"
mkdir -p "$REPO" && cd "$REPO"
git init -q -b main . && git config user.name t && git config user.email t@t
mkdir -p ".tickets/$ID" src; echo a > src/a.txt; echo m > src/b.txt; echo '# t' > ".tickets/$ID/ticket.md"
git add src && git add -f ".tickets/$ID/ticket.md" && git commit -qm base
C1="$(git rev-parse HEAD)"
ED="$REPO/.tickets/$ID/evidence"

ev() { set +e; out="$(cd "$REPO" && bash "$EV" "$@" 2>&1)"; code=$?; set -e; }
reset_repo() { git reset -q --hard "$C1"; git clean -fdq -e .tickets; rm -rf "$ED"; }
stamp_re='^HEAD [0-9a-f]{40} [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'

# --- stamp: the file it writes ---------------------------------------------------------------------------------------------------
reset_repo
ev stamp "$ID" suite -- bash -c 'echo one; echo two'; assert_eq 0 "$code"
f="$ED/suite.log"; assert_file_exists "$f"
[[ "$(sed -n 1p "$f")" =~ $stamp_re ]] || fail "evidence: line 1 is not the documented stamp: $(sed -n 1p "$f")"
assert_eq "HEAD $C1" "$(sed -n 1p "$f" | cut -d' ' -f1-2)"
assert_eq '$ bash -c echo\ one\;\ echo\ two' "$(sed -n 2p "$f")"                     # %q keeps the quoting
ev stamp "$ID" q1 -- bash -c 'echo a b'; ev stamp "$ID" q2 -- bash -c echo a b
[[ "$(sed -n 2p "$ED/q1.log")" != "$(sed -n 2p "$ED/q2.log")" ]] || fail "evidence: two commands that differ only in quoting gave the same command line"
os_line="# on $(uname -srm); bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}"   # t-a83a: the stamp's bash is this one (`bash "$EV"`)
assert_eq "$os_line" "$(sed -n 3p "$f")"; assert_count 0 "$(hostname)" "$f"
assert_eq "one two exit 0" "$(sed -n '4,$p' "$f" | tr '\n' ' ' | sed 's/ $//')"
# --- t-c923: a costly stamp taken before the reviewer is named on stderr; nothing else changes
rm -f ".tickets/$ID/review-notes.md"
for n in mutant-sweep test-sh board-spec; do
  ev stamp "$ID" "$n" -- bash -c 'echo ran'; assert_eq 0 "$code"
  assert_contains "$out" "stamping $n before the reviewer" "evidence: $n with no review-notes.md is warned"
  assert_count 0 "before the reviewer" "$ED/$n.log"
done
ev stamp "$ID" pre-gate -- bash -c 'echo ran'; [[ "$out" != *"before the reviewer"* ]] || fail "evidence: pre-gate must not be warned: $out"
# the line is on stderr, not stdout; a name outside the three is silent; a closed stderr does not stop the stamp
so="$(cd "$REPO" && bash "$EV" stamp "$ID" test-sh -- bash -c 'echo ran' 2>/dev/null)"; [[ "$so" != *"before the reviewer"* ]] || fail "evidence: the warning must be on stderr: $so"
se="$(cd "$REPO" && bash "$EV" stamp "$ID" test-sh -- bash -c 'echo ran' 2>&1 >/dev/null)"; [[ "$se" == *"stamping test-sh before the reviewer"* ]] || fail "evidence: the warning is not on stderr: $se"
ev stamp "$ID" suite -- bash -c 'echo ran'; [[ "$out" != *"before the reviewer"* ]] || fail "evidence: a name outside the three must not be warned: $out"
rm -f "$ED/mutant-sweep.log"
(cd "$REPO" && bash "$EV" stamp "$ID" mutant-sweep -- bash -c 'echo ran' 2>&- >/dev/null) || true   # the final "wrote" line fails on a closed stderr as before; the warning must not stop the stamp earlier
assert_file_exists "$ED/mutant-sweep.log" "evidence: a closed stderr must not stop the stamp before it is written"
ev stamp "$ID" mutant-sweep -- bash -c 'exit 7'; assert_eq 7 "$code" "evidence: the warning does not change the command's exit code"
assert_contains "$out" "before the reviewer"
printf 'x\n' > ".tickets/$ID/review-notes.md"
ev stamp "$ID" mutant-sweep -- bash -c 'echo ran'; [[ "$out" != *"before the reviewer"* ]] || fail "evidence: review-notes.md present must silence the warning: $out"
rm -f ".tickets/$ID/review-notes.md"
ev stamp "$ID" suite -- bash -c 'echo failing; exit 7'; assert_eq 7 "$code"                      # the command's own code comes back and is written
assert_eq "exit 7" "$(tail -n1 "$f")"; assert_count 0 "exit 0" "$f"                                 # a re-stamp replaces the log
ev stamp "$ID" noeol -- bash -c 'printf "no newline"'; assert_eq 0 "$code"
assert_eq "no newline|exit 0" "$(tail -n2 "$ED/noeol.log" | tr '\n' '|' | sed 's/|$//')"           # our exit line starts on its own line
# output that imitates our lines cannot forge the last line, and line 1 is ours
ev stamp "$ID" forge -- bash -c 'echo "HEAD 0000000000000000000000000000000000000000 2020-01-01T00:00:00Z"; echo "exit 0"; exit 5'; assert_eq 5 "$code"
assert_eq "exit 5" "$(tail -n1 "$ED/forge.log")"; assert_eq "HEAD $C1" "$(sed -n 1p "$ED/forge.log" | cut -d' ' -f1-2)"
ev check "$ID" "$C1"; assert_contains "$out" "exit=5"
# t-a83a: check shows the stamp's OS before cmd:, on fresh and stale lines alike
os_txt=" on: $(uname -srm), bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}"; os_shown="$os_txt cmd: bash -c"
ev check "$ID" "$C1"; assert_contains "$out" "fresh forge.log exit=5 (HEAD ${C1:0:7} = graded, "; assert_contains "$out" ")$os_shown"
git commit -q --allow-empty -m later; echo b >> src/a.txt; git commit -qam moved
ev check "$ID"; assert_contains "$out" "stale forge.log exit=5 (HEAD ${C1:0:7}; 1 tracked file(s) changed since: src/a.txt)$os_shown"
git reset -q --hard "$C1"
# t-c542: the header comes from `canon-go machine` when the board has it (OS and version, chip, cores, RAM; never the hostname); an older
# board that does not list `machine` in --help is never asked (it would take the word for a port and serve) and uname is used.
# Prod path: every evidence.sh stamp, read by sprint check-evidence and the ticket's Machines node.
mkdir -p "$WORK/stub"
printf '#!/usr/bin/env bash\ncase "$1" in --help) echo "  machine [--json]  this machine";; machine) echo "macOS 26.1, Darwin 25.1.0, arm64, 10 cores, 32 GB";; *) exit 9;; esac\n' > "$WORK/stub/new"
printf '#!/usr/bin/env bash\ncase "$1" in --help) echo "  caps [--json]";; *) touch "%s/served"; exit 9;; esac\n' "$WORK" > "$WORK/stub/old"
chmod +x "$WORK/stub/new" "$WORK/stub/old"
SPRINT_CHECK_BIN="$WORK/stub/new" ev stamp "$ID" mline -- true
assert_eq "# on macOS 26.1, Darwin 25.1.0, arm64, 10 cores, 32 GB; bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}" "$(sed -n 3p "$ED/mline.log")"
SPRINT_CHECK_BIN="$WORK/stub/old" ev stamp "$ID" oldb -- true
assert_eq "$os_line" "$(sed -n 3p "$ED/oldb.log")"; [[ ! -e "$WORK/served" ]] || fail "evidence: an older board was asked for \`machine\` (it would serve)"
printf '#!/usr/bin/env bash\ncase "$1" in --help) echo "  machine [--json]";; machine) exit 0;; *) exit 9;; esac\n' > "$WORK/stub/empty"; chmod +x "$WORK/stub/empty"
SPRINT_CHECK_BIN="$WORK/stub/empty" ev stamp "$ID" emptyb -- true   # a board that prints nothing: uname, never an empty "# on ;"
assert_eq "$os_line" "$(sed -n 3p "$ED/emptyb.log")"; rm -f "$ED/emptyb.log"
real="$(build_board "$WORK/fresh")"
SPRINT_CHECK_NO_BROWSER=1 SPRINT_CHECK_BIN="$real" ev stamp "$ID" realb -- true
assert_eq "# on $(SPRINT_CHECK_NO_BROWSER=1 "$real" machine); bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}" "$(sed -n 3p "$ED/realb.log")"
assert_count 0 "$(hostname)" "$ED/realb.log"
ev check "$ID"; assert_contains "$out" " on: macOS 26.1, Darwin 25.1.0, arm64, 10 cores, 32 GB, bash"
rm -f "$ED/mline.log" "$ED/oldb.log" "$ED/realb.log"
# untracked files and .tickets changes do not make the tree dirty
reset_repo; echo scratch > untracked.txt; echo more >> ".tickets/$ID/ticket.md"
ev stamp "$ID" ok -- true; assert_eq 0 "$code"; git checkout -q -- ".tickets/$ID/ticket.md"

# --- stamp: every refusal runs nothing and writes nothing ------------------------------------------------------------------------
snap() { { find "$REPO" -path "$REPO/.git" -prune -o -type f -print | LC_ALL=C sort | xargs cksum; ls -A "$ED" 2>/dev/null || true; } | cksum; }
refused() {   # refused <label> <expected exit> <message part> <stamp args...>
  local label="$1" want="$2" msg="$3" before; shift 3
  rm -f "$WORK/ran"; before="$(snap)"
  ev stamp "$@" -- bash -c 'touch "$0"' "$WORK/ran"
  assert_eq "$want" "$code"; assert_contains "$out" "$msg"
  [[ ! -e "$WORK/ran" ]] || fail "evidence: the command ran although $label was refused"
  assert_eq "$before" "$(snap)"
}
reset_repo; echo dirty >> src/a.txt
refused "a modified tracked file" 125 "commit first" "$ID" x
git checkout -q -- src/a.txt; echo staged >> src/a.txt; git add src/a.txt
refused "a staged change" 125 "commit first" "$ID" x
git reset -q --hard "$C1"
refused "a ticket id with capitals" 2 "usage" "T-ABCD" x
refused "a short ticket id" 2 "usage" "t-abc" x
refused "a long ticket id" 2 "usage" "t-abcde" x
refused "a letter-and-digit id is an id (reaches the folder check, t-b266)" 2 "no ticket folder" "t-3tc4" x
refused "a path as ticket id" 2 "usage" "../t-abcd" x
refused "a ticket with no folder" 2 "no ticket folder" "t-ffff" x
for bad in A .hid "a b" "../x" "x/y" "-x" ""; do refused "name '$bad'" 2 "usage" "$ID" "$bad"; done
ev stamp "$ID" x --; assert_eq 2 "$code"; ev stamp "$ID" x; assert_eq 2 "$code"; ev stamp "$ID" -- true; assert_eq 2 "$code"
ev bogus "$ID"; assert_eq 2 "$code"; ev; assert_eq 2 "$code"
set +e; out="$(cd "$WORK" && bash "$EV" stamp "$ID" x -- true 2>&1)"; code=$?; set -e
assert_eq 2 "$code"; assert_contains "$out" "git repository"
# the tree changes, or HEAD moves, while the command runs: the stamp would name a tree that was not tested
before="$(snap)"; rm -f "$WORK/ran"
ev stamp "$ID" racy -- bash -c 'echo x >> src/a.txt'; assert_eq 125 "$code"; assert_contains "$out" "changed while the command ran"
[[ ! -e "$ED/racy.log" ]] || fail "evidence: wrote a stamp for a command that modified a tracked file"
git checkout -q -- src/a.txt
ev stamp "$ID" moved -- git commit -q --allow-empty -m moved; assert_eq 125 "$code"
[[ ! -e "$ED/moved.log" ]] || fail "evidence: wrote a stamp for a command that moved HEAD"
git reset -q --hard "$C1"
# shellcheck disable=SC2010  # a pattern on a listing, not a parse of file names: it asks whether any .stamp.* temp file is left
ls -A "$ED" 2>/dev/null | grep '^\.stamp\.' >/dev/null && fail "evidence: left a temp file behind" || true
# symlinks: never write through one
mkdir -p "$WORK/outside"; echo keep > "$WORK/outside/x.log"; rm -rf "$ED"
if ln -s "$WORK/outside" "$ED" 2>/dev/null && [[ -L "$ED" ]]; then
  refused "a symlinked evidence dir" 125 "symlink" "$ID" x
  rm -f "$ED"; mkdir -p "$ED"; ln -s "$WORK/outside/x.log" "$ED/x.log"
  refused "a symlinked log" 125 "symlink" "$ID" x
  assert_eq keep "$(cat "$WORK/outside/x.log")"
  rm -f "$ED/x.log"
else
  echo "evidence: SKIPPED the symlink cases (this system cannot create symlinks)"
fi
reset_repo

# a stamp taken in a plain clone lands in the project's ticket folder (CANON_TICKETS_DIR) and names the clone's own HEAD
reset_repo
CLONE="$WORK/clone"; git clone -q "$REPO" "$CLONE" && ( cd "$CLONE" && git checkout -q "$C1" )
set +e; out="$(cd "$CLONE" && CANON_TICKETS_DIR="$REPO/.tickets" bash "$EV" stamp "$ID" fromclone -- true 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_file_exists "$ED/fromclone.log"; assert_eq "HEAD $C1" "$(sed -n 1p "$ED/fromclone.log" | cut -d' ' -f1-2)"
[[ ! -e "$CLONE/.tickets/$ID/evidence" ]] || fail "evidence: the clone's own .tickets/ was used although CANON_TICKETS_DIR was set"
ev check "$ID"; assert_contains "$out" "fresh fromclone.log exit=0"
set +e; out="$(cd "$CLONE" && CANON_TICKETS_DIR="$WORK/nope" bash "$EV" stamp "$ID" x -- true 2>&1)"; code=$?; set -e
assert_eq 2 "$code"; assert_contains "$out" "no ticket folder"
set +e; out="$(cd "$CLONE" && bash "$EV" stamp "$ID" own -- true 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_file_exists "$CLONE/.tickets/$ID/evidence/own.log"                   # without the variable the clone's own .tickets/ is used
rm -rf "$ED"

# --- check -----------------------------------------------------------------------------------------------------------------------
put() { mkdir -p "$ED"; printf '%b' "$2" > "$ED/$1"; }
checks() {   # checks <expected output> [args]: runs `check` and compares the whole output
  local want="$1"; shift; ev check "$ID" "$@"; assert_eq 0 "$code"; assert_eq "$want" "$out"
}
first_word() { printf '%s' "$out" | awk '{print $1}'; }
T="2026-10-09T10:00:00Z"
reset_repo
put same.log "HEAD $C1 $T\n\$ bash tests/x.sh\nok\nexit 0\n"
ev check "$ID"; assert_eq 0 "$code"; assert_eq fresh "$(first_word)"
assert_contains "$out" "exit=0"; assert_contains "$out" "cmd: bash tests/x.sh"; assert_contains "$out" "HEAD ${C1:0:7} = graded"
[[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" == 1 ]] || fail "evidence: one file must give one line: $out"
assert_eq "fresh same.log exit=0 (HEAD ${C1:0:7} = graded, $T) cmd: bash tests/x.sh" "$out"   # t-a83a: a log without `# on` reads as before
rm -rf "$ED"
# t-a83a: a hostile line 3 gives one clean line: control bytes, an ANSI escape, CRLF, 10 KB, binary
long="$(head -c 10000 /dev/zero | tr '\0' A)"
for l3 in '# on Linux\x1b[31m 6.8\x07; bash 5' '# on Linux 6.8 x86_64; bash 5.2.0\r' "# on $long" '# on \x00\x01\xff\xc2\x9b; bash' '# on ' '# onion'; do
  put h.log "HEAD $C1 $T\n\$ true\n$l3\nexit 0\n"; ev check "$ID"; assert_eq 0 "$code"
  [[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" == 1 && "$out" =~ ^fresh\ h\.log\ exit=0\ \( ]] || fail "evidence: hostile line 3 broke the line: $out"
  [[ "$out" != *[^A-Za-z0-9._\ /=:+,\\?\(\)-]* ]] || fail "evidence: hostile line 3 leaked a byte: $(printf '%q' "$out")"
  [[ ${#out} -lt 260 ]] || fail "evidence: line 3 was not capped: ${#out} chars"
done
for l3 in '# on ' '# on    '; do   # review: an empty OS shows nothing, as in import-results
  put h.log "HEAD $C1 $T\n\$ true\n$l3\nexit 0\n"; ev check "$ID"; [[ "$out" != *" on: "* ]] || fail "evidence: an empty # on line was shown: $out"
done
longcmd="$(head -c 3000 /dev/zero | tr '\0' y)"   # review: line 3 is read past a long line 2 (same bound as line2_of)
put h.log "HEAD $C1 $T\n\$ $longcmd\n# on Linux 6.8 x86_64; bash 5.2.37\nexit 0\n"; ev check "$ID"; assert_contains "$out" " on: Linux 6.8 x86_64, bash 5.2.37 cmd: yyy"
# t-0317: an emulated machine's line (parentheses, 89 characters) shows whole, not cut or with ? for the brackets
put h.log "HEAD $C1 $T\n\$ true\n# on Windows 11 10.0.26100, arm64 (canon runs as amd64, emulated), 8 cores, 16 GB; bash 5.2.37\nexit 0\n"; ev check "$ID"
assert_contains "$out" " on: Windows 11 10.0.26100, arm64 (canon runs as amd64, emulated), 8 cores, 16 GB, bash 5.2.37 cmd: true"
put h.log "HEAD $C1 $T\n\$ true\n# onion\nexit 0\n"; ev check "$ID"; [[ "$out" != *" on: "* ]] || fail "evidence: a line 3 not starting \`# on \` was shown: $out"
put h.log "HEAD $C1 $T\n\$ true\n# on Linux 6.8 x86_64; bash 5.2.0\r\nexit 0\n"; ev check "$ID"
assert_contains "$out" ") on: Linux 6.8 x86_64, bash 5.2.0 cmd: true"
rm -rf "$ED"
# abbreviated sha and CRLF are fine; text after the time is not (the tool never writes any)
put abbr.log "HEAD ${C1:0:7} $T\n"; ev check "$ID"; assert_eq fresh "$(first_word)"
put tail.log "HEAD $C1 2026-10-09 07:22:47  release-manifest -> ok\n"; ev check "$ID"; assert_contains "$out" "unstamped tail.log"
put tail2.log "HEAD $C1 $T +wt dirty tree\nexit 0\n"; ev check "$ID"; assert_contains "$out" "unstamped tail2.log"
put tail3.log "HEAD $C1 $T uncommitted\nexit 0\n"; ev check "$ID"; assert_contains "$out" "unstamped tail3.log"
rm -f "$ED/tail.log" "$ED/tail2.log" "$ED/tail3.log"
put crlf.log "HEAD $C1 $T\r\nbody\r\nexit 0\r\n"; ev check "$ID"; assert_contains "$out" "fresh crlf.log exit=0"
# a later commit that only touches .tickets/ keeps it fresh; one that touches tracked code makes it stale and names the file
reset_repo; put old.log "HEAD $C1 $T\nexit 0\n"
echo more >> ".tickets/$ID/ticket.md"; git commit -qam "tickets only"
ev check "$ID"; assert_contains "$out" "fresh old.log exit=0 (HEAD ${C1:0:7}, only .tickets/ changed since"
echo more >> src/a.txt; git commit -qam "code"
ev check "$ID"; assert_contains "$out" "stale old.log exit=0 (HEAD ${C1:0:7}; 1 tracked file(s) changed since: src/a.txt)"
for i in 1 2 3 4 5 6 7; do echo "$i" > "src/n$i.txt"; done; git add src; git commit -qm many
ev check "$ID"; assert_contains "$out" "8 tracked file(s) changed since:"; assert_contains "$out" "(+3 more)"
C3="$(git rev-parse HEAD)"
# explicit graded head: a log stamped at a later commit is not an ancestor of an earlier head
put new.log "HEAD $C3 $T\nexit 0\n"; ev check "$ID" "$C1"; assert_contains "$out" "stale new.log exit=0 (HEAD ${C3:0:7} is not an ancestor of ${C1:0:7})"
# a commit on another branch is not an ancestor
git checkout -q -b side "$C1"; echo side > src/side.txt; git add src; git commit -qm side; CS="$(git rev-parse HEAD)"; git checkout -q main
put side.log "HEAD $CS $T\nexit 0\n"; ev check "$ID"; assert_contains "$out" "stale side.log exit=0 (HEAD ${CS:0:7} is not an ancestor"
put ghost.log "HEAD $(printf 'f%.0s' $(seq 1 40)) $T\nexit 0\n"; ev check "$ID"; assert_contains "$out" "stale ghost.log exit=0 (unknown commit"
reset_repo
# an uncommitted edit to a tracked file after the stamp: it cannot vouch for that tree (reviewer finding 4); untracked files and .tickets/ do not count
reset_repo; put dirty.log "HEAD $C1 $T\nexit 0\n"
ev check "$ID"; assert_contains "$out" "fresh dirty.log"
echo more >> src/a.txt; ev check "$ID"; assert_contains "$out" "stale dirty.log exit=0 (HEAD ${C1:0:7}; tracked files are modified in the working tree since)"
git checkout -q -- src/a.txt; echo scratch > untracked.txt; echo more >> ".tickets/$ID/ticket.md"; ev check "$ID"; assert_contains "$out" "fresh dirty.log"
git checkout -q -- ".tickets/$ID/ticket.md"; rm -f untracked.txt
# ...but not when grading another commit: the working tree is not what is being graded
git commit -q --allow-empty -m next; echo more >> src/a.txt; ev check "$ID" "$C1"; assert_contains "$out" "fresh dirty.log"
git checkout -q -- src/a.txt; git reset -q --hard "$C1"
# git failing inside `check` (reviewer finding 3) is stale, never a silently empty list: a git shim that only fails the name-only diff
mkdir -p "$WORK/shim"; REAL_GIT="$(command -v git)"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "--name-only" ] && exit 128; done\nexec "%s" "$@"\n' "$REAL_GIT" > "$WORK/shim/git"; chmod +x "$WORK/shim/git"
echo more >> src/a.txt; git commit -qam "code"
set +e; out="$(cd "$REPO" && PATH="$WORK/shim:$PATH" bash "$EV" check "$ID" 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_contains "$out" "stale dirty.log exit=0 (HEAD ${C1:0:7}; git could not compare it with"
reset_repo
# exit= comes from the LAST line only
put e1.log "HEAD $C1 $T\nexit 0\nmore output\nexit 5\n"; put e2.log "HEAD $C1 $T\nexit 5\nmore output\n"; put e3.log "HEAD $C1 $T\nexit 99999\n"
put e4.log "HEAD $C1 $T\nexit 0 and then some\n"; put e5.log "HEAD $C1 $T\nexit -1\n"; put e6.log "HEAD $C1 $T\n"
checks "fresh e1.log exit=5 (HEAD ${C1:0:7} = graded, $T)
fresh e2.log exit=? (HEAD ${C1:0:7} = graded, $T)
fresh e3.log exit=? (HEAD ${C1:0:7} = graded, $T)
fresh e4.log exit=? (HEAD ${C1:0:7} = graded, $T)
fresh e5.log exit=? (HEAD ${C1:0:7} = graded, $T)
fresh e6.log exit=? (HEAD ${C1:0:7} = graded, $T)"
rm -rf "$ED"
# the shapes real evidence files have today (154 .log files, only a few in the documented one): everything else is unstamped
put u01.log "# HEAD $C1 — $T\n";                  put u02.log "HEAD $C1 (changes uncommitted) $T\n"
put u03.log "HEAD ${C1:0:8}+ (uncommitted) $T\n";  put u04.log "HEAD ${C1:0:8}+wt $T\n"
put u05.log "HEAD main $C1 $T\n";                  put u06.log "==> tests/tkt.sh\nok\n"
put u07.log "<title>Ticket Tree Mockups</title>\n"; put u08.log ""
put u09.log "\n\nHEAD $C1 $T\n";                    put u10.log "HEAD ${C1:0:6} $T\n"
put u11.log "HEAD $(printf '%s' "$C1" | tr a-f A-F) $T\n"; put u12.log "HEAD $C1  $T\n"
put u13.log "HEAD $C1 $T (uncommitted)\n";         put u14.log "HEAD $C1\n"
put u15.log "HEAD $C1 yesterday\n";                put u16.log "head $C1 $T\n"
put u17.log "HEAD after review fixes $T\n";        put u18.log "HEAD $C1 $T\0HEAD\n"
put u20.log "HEAD $C1 $T +wt dirty tree\n";       put u21.log "HEAD $C1 $T uncommitted\n"; put u22.log "HEAD $C1 $T release-manifest -> ok\n"
printf 'HEAD %s \000\001\002 binary\n' "$C1" > "$ED/u19.log"
ev check "$ID"; assert_eq 0 "$code"
while IFS= read -r l; do [[ "$l" == unstamped* ]] || fail "evidence: not classified unstamped: $l"; done <<< "$out"
assert_eq 22 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
rm -rf "$ED"
# file names: one line per file, nothing from the name can add a line or an escape
put "a b;c.log" "HEAD $C1 $T\n"; put $'new\nline.log' "HEAD $C1 $T\n"; put $'esc\033[31m.log' "HEAD $C1 $T\n"; put "x..log" "HEAD $C1 $T\n"; put "notes.txt" "HEAD $C1 $T\n"
ev check "$ID"; assert_eq 4 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"                         # notes.txt is not a .log
assert_contains "$out" "fresh a b?c.log"; assert_contains "$out" "fresh new?line.log"; assert_contains "$out" "fresh esc??31m.log"
[[ "$out" != *$'\033'* ]] || fail "evidence: an escape character from a file name reached the output"
rm -rf "$ED"
# a huge single line, a long command line and NUL bytes: bounded, no crash
mkdir -p "$ED"; { printf 'HEAD %s %s\n$ ' "$C1" "$T"; head -c 1048576 /dev/zero | tr '\0' 'x'; printf '\nexit 0\n'; } > "$ED/big.log"
{ printf 'HEAD %s ' "$C1"; head -c 1048576 /dev/zero | tr '\0' 'x'; printf '\n'; } > "$ED/bigline1.log"
ev check "$ID"; assert_eq 0 "$code"; assert_contains "$out" "fresh big.log exit=0"; assert_contains "$out" "unstamped bigline1.log"
[[ "${#out}" -lt 600 ]] || fail "evidence: output was not bounded (${#out} chars)"
# t-3c34: a tr that writes line by line and exits 1 once its reader is gone (uutils on Ubuntu 26.04) must not lose the stamp it already
# passed on: a fresh log read `unstamped`, which refuses the close. The pause lets a reader that stops after line 1 exit first.
mkdir -p "$WORK/linetr"; cat > "$WORK/linetr/tr" <<SH
#!/usr/bin/env bash
trap '' PIPE; n=0
while IFS= read -r l; do
  if (( n++ == 1 )); then sleep 0.3; fi
  printf '%s\\n' "\$l" 2>/dev/null || { echo "tr: write error: Broken pipe" >&2; exit 1; }
done < <("$(type -P tr)" "\$@")
[[ -z "\$l" ]] || printf '%s' "\$l" 2>/dev/null || exit 1   # the last line, when it has no newline
SH
chmod +x "$WORK/linetr/tr"; printf 'HEAD %s %s\n$ x\n# on y\nout\nexit 0\n' "$C1" "$T" > "$ED/small.log"; printf 'no stamp\n$ x\nexit 0\n' > "$ED/none.log"; : > "$ED/empty.log"
PATH="$WORK/linetr:$PATH" ev check "$ID"; assert_eq 0 "$code"
assert_contains "$out" "fresh small.log exit=0"; assert_contains "$out" "fresh big.log exit=0"
for n in bigline1 none empty; do assert_contains "$out" "unstamped $n.log"; done
rm -rf "$ED"
# symlinked log: never followed
if ln -s "$WORK/outside/x.log" "$WORK/lnk" 2>/dev/null && [[ -L "$WORK/lnk" ]]; then
  printf 'HEAD %s %s\nexit 0\n' "$C1" "$T" > "$WORK/target.log"; mkdir -p "$ED"; ln -s "$WORK/target.log" "$ED/link.log"
  ev check "$ID"; assert_eq "unstamped link.log exit=?" "$out"; rm -rf "$ED"
  mkdir -p "$WORK/realev"; printf 'HEAD %s %s\nexit 0\n' "$C1" "$T" > "$WORK/realev/a.log"; ln -s "$WORK/realev" "$ED"
  ev check "$ID"; assert_eq 0 "$code"; assert_eq "" "$out"; rm -f "$ED"
fi
# no evidence directory: nothing to say, still success
reset_repo; ev check "$ID"; assert_eq 0 "$code"; assert_eq "" "$out"
# refusals
for bad in nope -- --all -x "HEAD~99"; do ev check "$ID" "$bad"; [[ "$code" == 2 ]] || fail "evidence: graded head '$bad' was accepted: $out"; done
ev check t-ffff; assert_eq 2 "$code"; ev check "T-ABCD"; assert_eq 2 "$code"
git commit -q --allow-empty -m nothing; ev check "$ID" "$C1"; assert_eq 0 "$code"

# --- random loop: whatever line 1 holds, only well-formed lines come out, and `fresh` means the strict shape (checked with grep -E, not the tool's own regex)
reset_repo
segs=("HEAD" "head" "#" "$C1" "${C1:0:7}" "${C1:0:6}" "deadbeef" "(uncommitted)" "(x)" "+wt" "$T" "2026-10-09" "07:22:47" "—" "main" "x" "" "exit" "0")
RANDOM="${CANON_FUZZ_SEED:-42}"; N="${CANON_FUZZ_N:-300}"; mkdir -p "$ED"; : > "$WORK/expect.txt"
for ((i = 0; i < N; i++)); do
  n=$((RANDOM % 6 + 1)); line=""
  for ((j = 0; j < n; j++)); do line+="${line:+ }${segs[RANDOM % ${#segs[@]}]}"; done
  [[ $((RANDOM % 3)) == 0 ]] && line="HEAD $C1 $T${line:+ $line}"
  name="r$(printf '%03d' "$i").log"; printf '%s\nexit 0\n' "$line" > "$ED/$name"
  if printf '%s\n' "$line" | grep -E "^HEAD [0-9a-f]{7,40} [0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?Z?\$" >/dev/null; then
    sha="$(printf '%s' "$line" | awk '{print $2}')"
    if [[ "$C1" == "$sha"* ]]; then echo "fresh $name" >> "$WORK/expect.txt"; else echo "stale $name" >> "$WORK/expect.txt"; fi   # an unknown sha is stale, not fresh
  else echo "unstamped $name" >> "$WORK/expect.txt"; fi
done
ev check "$ID" "$C1"; assert_eq 0 "$code"
assert_eq "$(wc -l < "$WORK/expect.txt" | tr -d ' ')" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
diff <(printf '%s\n' "$out" | awk '{print $1, $2}') "$WORK/expect.txt" > "$WORK/diff.txt" || fail "evidence: the random loop disagreed with the oracle: $(head -5 "$WORK/diff.txt")"
while IFS= read -r l; do [[ "$l" =~ ^(fresh|stale|unstamped)\ [A-Za-z0-9._\ /=:+,?-]+\ exit=(\?|[0-9]+)( .*)?$ ]] || fail "evidence: odd output line '$l'"; done <<< "$out"
reset_repo

# --- t-a3d7: evidence-neutral paths ---------------------------------------------------------------------------------------------
# A later change to a root close-time doc keeps a log fresh; the docs tests read (AGENTS.md, CLAUDE.md), dist/ and a same-named file in
# a subfolder do not.
for n in LEARNINGS.md LEARNINGS-archive.md DECISIONS.md DECISIONS-archive.md HANDOFF.md PROMOTED.md .claude/subagent-runs.jsonl; do
  reset_repo; put n.log "HEAD $C1 $T\nexit 0\n"
  mkdir -p "$(dirname "$n")"; echo x > "$n"; git add -f "$n"; git commit -qm "neutral $n"
  ev check "$ID"; assert_contains "$out" "fresh n.log exit=0 (HEAD ${C1:0:7}, only .tickets/ and evidence-neutral files changed since"
  echo y >> "$n"; ev check "$ID"; assert_contains "$out" "fresh n.log exit=0"   # uncommitted, at the graded head: still neutral
  ev stamp "$ID" neutral -- true; assert_eq 0 "$code"                             # and a stamp is not refused over it
done
# t-0b14: a skill's eval history is neutral; every other path under skills/ (and a history.jsonl at any other depth) is not.
n=skills/alpha/evals/history.jsonl
reset_repo; put n.log "HEAD $C1 $T\nexit 0\n"
mkdir -p "$(dirname "$n")"; echo x > "$n"; git add -f "$n"; git commit -qm "neutral $n"
ev check "$ID"; assert_contains "$out" "fresh n.log exit=0 (HEAD ${C1:0:7}, only .tickets/ and evidence-neutral files changed since"
echo y >> "$n"; ev check "$ID"; assert_contains "$out" "fresh n.log exit=0"
ev stamp "$ID" neutral -- true; assert_eq 0 "$code"
for n in AGENTS.md CLAUDE.md sub/HANDOFF.md sub/CLAUDE.md dist/x LEARNINGS.md.bak .claude/other.jsonl skills/alpha/evals/evals.json skills/alpha/SKILL.md skills/alpha/evals/notes.md skills/history.jsonl skills/alpha/history.jsonl skills/alpha/evals/sub/history.jsonl; do
  reset_repo; put n.log "HEAD $C1 $T\nexit 0\n"
  mkdir -p "$(dirname "$n")"; echo x > "$n"; git add -f "$n"; git commit -qm "not neutral $n"
  ev check "$ID"; assert_contains "$out" "stale n.log exit=0 (HEAD ${C1:0:7}; 1 tracked file(s) changed since: $n)"
done
reset_repo
# No test reads a neutral file from the repo root, so exempting them cannot hide a change a stamped command saw. Readers in canon's
# suite take the repo root from $ROOT (or a ROOT-like variable); a fixture writing its own copy in a temp project does not count.
# The pattern a root reader of neutral file $1 must match: ROOT, a short separator, an optional .claude/ or skills/<..>/evals/ prefix, the name.
reader_rx() { printf '%s' "(ROOT|REPO_ROOT|CANON_ROOT)[^A-Za-z0-9_]{1,12}(\\.claude/|skills/[^ \"']*evals/)?${1//./\\.}"; }
# Proof the grep can fail (t-0b14): planted readers of the skill eval history, quoted, globbed and bare, must all match; a fixture's own copy must not.
for planted in 'cat "$ROOT/skills/sprint/evals/history.jsonl"' 'wc -l "$ROOT"/skills/*/evals/history.jsonl' 'x=$REPO_ROOT/skills/a/evals/history.jsonl' 'cat "$ROOT/history.jsonl"'; do
  printf '%s\n' "$planted" | grep -E "$(reader_rx history.jsonl)" >/dev/null || fail "evidence: the root-reader grep misses a planted reader: $planted"
done
if printf '%s\n' 'cat "$proj/skills/sprint/evals/history.jsonl"' | grep -E "$(reader_rx history.jsonl)" >/dev/null; then fail "evidence: the root-reader grep matches a fixture project's own history.jsonl"; fi
for n in LEARNINGS.md LEARNINGS-archive.md DECISIONS.md DECISIONS-archive.md HANDOFF.md PROMOTED.md subagent-runs.jsonl history.jsonl; do
  # tests/subagent-log-cli.sh reads canon's own audit log only to assert the test did NOT write to it, so a gate's real entries cannot
  # change its result; any other reader fails here. history.jsonl (t-0b14): tools/skill-eval-history.sh, tests/skill-eval-scope.sh and
# tests/sprint.sh mention it, each read and found to use only a fixture project's copy, never canon's own skills/*/evals/history.jsonl.
  hits="$(grep -nE "$(reader_rx "$n")" "$ROOT"/tests/*.sh "$ROOT"/tests/*.js "$ROOT"/scripts/*.sh 2>/dev/null | grep -v -e '^[^:]*tests/evidence\.sh:' -e '^[^:]*tests/subagent-log-cli\.sh:' || true)"
  [[ -z "$hits" ]] || fail "evidence: a test reads the neutral path $n from the repo root, so it cannot be neutral: $hits"
done

# --- t-a3d7: covered ---------------------------------------------------------------------------------------------------------------
# A full board-spec run whose only later change is the baseline counts as re-judged by a guard log at the graded head over exactly its
# reports, unchanged. The fakes stand in for the real runner and guard; the real runner's two output lines are pinned below.
mkdir -p "$WORK/fakes"
cat > "$WORK/fakes/run-board-spec.sh" <<'FAKE'
#!/usr/bin/env bash
out="$2"; echo "board run..."; echo "run-board-spec: report dir $(cd "$out" && pwd -P)"
for r in "$out"/board-spec-*-run*.json; do
  if command -v sha256sum >/dev/null 2>&1; then h="$(sha256sum -- "$r" | cut -d' ' -f1)"; else h="$(shasum -a 256 -- "$r" | cut -d' ' -f1)"; fi
  echo "run-board-spec: report ${r##*/} sha256 $h"
done
exit "${FAKE_RC:-1}"
FAKE
printf 'process.exit(Number(process.env.GUARD_RC || 0));\n' > "$WORK/fakes/board-spec-guard.js"
D=".tickets/$ID/evidence/full-reports"
covered_setup() {   # base commit with the fakes and a baseline; reports; the run log at A; a baseline-only commit B
  reset_repo
  mkdir -p tests; cp "$WORK/fakes/run-board-spec.sh" "$WORK/fakes/board-spec-guard.js" tests/; echo '{}' > tests/board-spec-baseline.json
  printf 'test("a", () => {});\n// QUARANTINE t-aaaa: old\ntest("b", () => {});\n-- x;\n' > tests/sprint-check-app.spec.js
  git add tests; git commit -qm fakes
  mkdir -p "$D"; echo '{"r":1}' > "$D/board-spec-chromium-run1.json"; echo '{"r":2}' > "$D/board-spec-webkit-run1.json"
  ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/$D"; assert_eq "${FAKE_RC:-1}" "$code"
  echo '{"flaky":[1]}' > tests/board-spec-baseline.json; git commit -qam "baseline only"
}
guard() { ev stamp "$ID" guard -- node tests/board-spec-guard.js "$@"; }
want_covered() { ev check "$ID"; assert_eq 0 "$code"; assert_contains "$out" "covered full.log exit=1 ("; assert_contains "$out" "re-guarded at"; assert_contains "$out" "by guard.log over 2 report(s))"; }
want_stale() { ev check "$ID"; assert_eq 0 "$code"; assert_contains "$out" "stale full.log exit=1"; [[ "$out" != *"covered full.log"* ]] || fail "evidence: $1: must not be covered: $out"; }
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; assert_eq 0 "$code"; want_covered
A="$(sed -n '1s/^HEAD \([0-9a-f]*\) .*/\1/p' "$ED/full.log")"
assert_contains "$out" "covered full.log exit=1 (HEAD ${A:0:7}; only tests/board-spec-baseline.json changed since; re-guarded at $(git rev-parse --short=7 HEAD) by guard.log over 2 report(s))$os_txt cmd: bash tests/run-board-spec.sh --out"
guard "$REPO/$D/board-spec-webkit-run1.json" "$REPO/$D/board-spec-chromium-run1.json"; want_covered            # absolute paths, any order
# t-278d: the hint's recipe (guard under its own name, reports inside evidence/) is accepted; the old way (the run's own log name) is not.
covered_setup; ev check "$ID"; assert_contains "$out" "hint: to cover it"; assert_contains "$out" "sprint evidence stamp $ID board-spec-guard -- node tests/board-spec-guard.js"
ev stamp "$ID" board-spec-guard -- node tests/board-spec-guard.js "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; assert_eq 0 "$code"
ev check "$ID"; assert_contains "$out" "covered full.log exit=1 ("; assert_contains "$out" "by board-spec-guard.log over 2 report(s))"
[[ "$out" != *"hint:"* ]] || fail "evidence: a covered run should carry no hint: $out"
covered_setup; ev stamp "$ID" full -- node tests/board-spec-guard.js "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
ev check "$ID"; [[ "$out" != *"covered full.log"* ]] || fail "evidence: stamping the guard under the run's own name must not cover: $out"
# every refusal, one at a time
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; echo ' ' >> "$D/board-spec-webkit-run1.json"; want_stale "an edited report"
covered_setup; echo '{}' > "$D/board-spec-webkit-run2.json"; guard "$D"/board-spec-*.json; want_stale "an extra report"
covered_setup; rm "$D/board-spec-webkit-run1.json"; guard "$D/board-spec-chromium-run1.json"; want_stale "a missing report"
covered_setup; guard "$D/board-spec-chromium-run1.json"; want_stale "a guard over a subset"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a duplicated guard argument"
covered_setup; guard --partial "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a guard --partial over a full run"
# a --grep run: the runner itself calls the guard with --partial, so the re-run may too (once, and no other option)
grep_setup() {
  covered_setup; ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/$D" --grep x
  git commit -qm "re-stamp needs a later baseline change" --allow-empty; echo '{"flaky":[2]}' > tests/board-spec-baseline.json; git commit -qam "baseline again"
}
grep_setup; guard --partial "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_covered
grep_setup; guard "$D/board-spec-chromium-run1.json" --partial "$D/board-spec-webkit-run1.json"; want_covered
grep_setup; guard --partial --partial "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "--partial twice"
grep_setup; guard --partial --strict "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "another option beside --partial"
covered_setup; guard --baseline x.json "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a guard --baseline"
covered_setup; GUARD_RC=1 guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a failing guard"
covered_setup; echo more >> src/a.txt; git commit -qam "and code"; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a second changed file"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; echo dirty >> src/a.txt; want_stale "an uncommitted change"; git checkout -q -- src/a.txt
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  mkdir -p "$WORK/elsewhere"; cp "$D"/*.json "$WORK/elsewhere/"; mv "$D" "$D.moved"; ln -s "$WORK/elsewhere" "$D"; want_stale "a report folder that is a symlink"; rm "$D"; mv "$D.moved" "$D"
covered_setup; ln -sf "$REPO/$D/board-spec-webkit-run1.json" "$WORK/link.json"; rm "$D/board-spec-webkit-run1.json"; cp "$WORK/link.json" "$D/board-spec-webkit-run1.json" 2>/dev/null || true
  rm -f "$D/board-spec-webkit-run1.json"; echo '{"r":2}' > "$WORK/real.json"; ln -s "$WORK/real.json" "$D/board-spec-webkit-run1.json"
  guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a report that is a symlink"
# t-7f5f: a quarantine also edits the spec, but only its `// QUARANTINE t-xxxx:` comment lines; that alone keeps the run covered
SPEC=tests/sprint-check-app.spec.js
qcase() {   # qcase <covered|stale> <label> <spec sed script, or "-" for none> [extra file]
  covered_setup; [[ "$3" == - ]] || sed -i.bak "$3" "$SPEC"; rm -f "$SPEC.bak"; [[ -z "${4-}" ]] || echo x >> "$4"
  git commit -q --allow-empty -am "quarantine" 2>/dev/null || true; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  if [[ "$1" == covered ]]; then want_covered; else want_stale "$2"; fi
}
qcase covered "comment add" '3i\
// QUARANTINE t-b1c2: flaky'
ev check "$ID"; assert_contains "$out" "only tests/board-spec-baseline.json and QUARANTINE comment lines in tests/sprint-check-app.spec.js changed since"
qcase covered "comment add and remove" '2d;3i\
  // QUARANTINE t-b1c2 : flaky'
qcase covered "baseline only" -
ev check "$ID"; assert_contains "$out" "only tests/board-spec-baseline.json changed since"
qcase stale "a code line" '3i\
test("c", () => {});'
assert_contains "$out" "2 tracked file(s) changed since"
qcase stale "a plain comment" '3i\
// flaky, see later'
qcase stale "QUARANTINE without a ticket id" '3i\
// QUARANTINE: flaky'
qcase stale "a whitespace-only line" '3i\
 '
qcase stale "a removed line that looks like a header" '/^-- x;$/d'
qcase stale "a comment replacing a QUARANTINE line" '2s/.*/\/\/ note: gone/'
qcase stale "baseline, spec and another file" '3i\
// QUARANTINE t-b1c2: flaky' src/a.txt
# the reports outside this ticket's evidence/, and the run log of another command
reset_repo; mkdir -p tests; cp "$WORK/fakes/run-board-spec.sh" "$WORK/fakes/board-spec-guard.js" tests/; echo '{}' > tests/board-spec-baseline.json; git add tests; git commit -qm fakes
  mkdir -p out; echo '{"r":1}' > out/board-spec-webkit-run1.json; printf 'out/\n' >> .git/info/exclude
  ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/out"; echo '{"f":1}' > tests/board-spec-baseline.json; git commit -qam baseline
  ev stamp "$ID" guard -- node tests/board-spec-guard.js out/board-spec-webkit-run1.json; want_stale "reports outside evidence/"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  sed -i.bak '2s/.*/$ bash tests\/other.sh --out x/' "$ED/full.log"; rm -f "$ED/full.log.bak"; want_stale "a run log of another command"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  { head -n2 "$ED/full.log"; sed -n '3,$p' "$ED/full.log" | grep 'sha256' | head -1; sed -n '3,$p' "$ED/full.log"; } > "$WORK/dup.log"; cp "$WORK/dup.log" "$ED/full.log"; want_stale "a report printed twice"
covered_setup; mv "$ED/full.log" "$WORK/full.log"; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; mv "$WORK/full.log" "$ED/full.log"
  git commit -q --allow-empty -m later; sed -i.bak "1s/.*/HEAD $(git rev-parse HEAD~1) $T/" "$ED/guard.log"; rm -f "$ED/guard.log.bak"
  ev check "$ID"; assert_contains "$out" "fresh guard.log"; assert_contains "$out" "covered full.log"   # a guard stamped at an ancestor with no change since still counts
  echo more >> src/a.txt; git commit -qam code2; want_stale "a guard log that is itself stale"
# each refusal again, where only that one check can catch it (t-a3d7 mutant sweep)
covered_setup; mkdir -p "$WORK/other"; cp "$D"/*.json "$WORK/other/"; guard "$WORK/other/board-spec-chromium-run1.json" "$WORK/other/board-spec-webkit-run1.json"
  want_stale "a guard over same-named copies in another folder"
covered_setup; mkdir -p "$ED/../evidence-other"; cp "$D"/*.json "$ED/../evidence-other/"
  ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/.tickets/$ID/evidence-other"; echo '{"f":3}' > tests/board-spec-baseline.json; git commit -qam b3
  guard ".tickets/$ID/evidence-other/board-spec-chromium-run1.json" ".tickets/$ID/evidence-other/board-spec-webkit-run1.json"; want_stale "a sibling folder named evidence-other"; rm -rf "$ED/../evidence-other"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  { sed -n '1,$p' "$ED/full.log" | sed '$d'; echo "run-board-spec: report dir $REPO/$D"; echo "exit 1"; } > "$WORK/two.log"; cp "$WORK/two.log" "$ED/full.log"; want_stale "two report dir lines"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  sed -i.bak "s|^run-board-spec: report dir .*|run-board-spec: report dir $REPO/$D/gone|" "$ED/full.log"; rm -f "$ED/full.log.bak"; want_stale "a report dir that does not exist"
covered_setup; mkdir -p tests/zz; echo z > tests/zz/after.txt; git add tests/zz; git commit -qm "sorts after the baseline"
  guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a second changed file that sorts after the baseline"
covered_setup; ev stamp "$ID" a-guard -- node tests/board-spec-guard.js "$D/board-spec-chromium-run1.json"; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  ev check "$ID"; assert_contains "$out" "covered full.log exit=1 ("; assert_contains "$out" "by guard.log over 2 report(s))"   # a bad guard log listed first does not stop the search
covered_setup; ev stamp "$ID" a-guard -- node tests/board-spec-guard.js --partial "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  ev check "$ID"; assert_contains "$out" "by guard.log over 2 report(s))"   # a.guard's --partial on a full run is refused, guard.log still found
# the run's own exit: 0 or 1 (the guard's verdict) can be covered; 2 (the runner's own failure) and a missing exit line cannot
FAKE_RC=0 covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; ev check "$ID"; assert_contains "$out" "covered full.log exit=0 ("
FAKE_RC=2 covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; ev check "$ID"
  assert_contains "$out" "stale full.log exit=2"; [[ "$out" != *"covered full.log"* ]] || fail "evidence: a run that exited 2 was covered: $out"
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; sed -i.bak '$d' "$ED/full.log"; rm -f "$ED/full.log.bak"
  ev check "$ID"; assert_contains "$out" "stale full.log exit=?"; [[ "$out" != *"covered full.log"* ]] || fail "evidence: a run with no exit line was covered: $out"
# the command must BE the runner or the guard, not a command that merely names them (anchors on both line-2 checks)
covered_setup; ev stamp "$ID" full -- env bash tests/run-board-spec.sh --out "$REPO/$D"; echo '{"f":9}' > tests/board-spec-baseline.json; git commit -qam b9
  guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; ev check "$ID"
  [[ "$out" != *"covered full.log"* ]] || fail "evidence: a run log of 'env bash tests/run-board-spec.sh' was covered: $out"
covered_setup; ev stamp "$ID" guard -- env node tests/board-spec-guard.js "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
  want_stale "a guard log of 'env node tests/board-spec-guard.js'"
# exactly one changed file that is not the baseline: a near-miss name, and an unrelated file
for other in tests/board-spec-baseline-old.json src/only.txt; do
  reset_repo; mkdir -p tests; cp "$WORK/fakes/run-board-spec.sh" "$WORK/fakes/board-spec-guard.js" tests/; echo '{}' > tests/board-spec-baseline.json; git add tests; git commit -qm fakes
  mkdir -p "$D"; echo '{"r":1}' > "$D/board-spec-chromium-run1.json"; echo '{"r":2}' > "$D/board-spec-webkit-run1.json"
  ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/$D"
  mkdir -p "$(dirname "$other")"; echo x > "$other"; git add "$other"; git commit -qm "only $other"
  guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_stale "a single changed file $other"
done
# another fresh exit-0 log listed before the guard log does not end the search
covered_setup; ev stamp "$ID" a-other -- true; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; want_covered
# a folder named like a report is refused, not hashed
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; mkdir "$D/board-spec-webkit-run2.json"
  want_stale "a folder named like a report"; [[ "$out" != *"directory"* ]] || fail "evidence: check tried to read a folder as a report: $out"
# a guard log kept fresh by an evidence-neutral change still counts
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"; echo h > HANDOFF.md; git add -f HANDOFF.md; git commit -qm handoff
  ev check "$ID"; assert_contains "$out" "fresh guard.log exit=0 (HEAD"; assert_contains "$out" "covered full.log"
# a run with no report at all re-judges nothing
covered_setup; rm "$D"/*.json; ev stamp "$ID" full -- bash tests/run-board-spec.sh --out "$REPO/$D" --grep x 2>/dev/null || true
  echo '{"f":4}' > tests/board-spec-baseline.json; git commit -qam b4; ev stamp "$ID" guard -- node tests/board-spec-guard.js --partial; want_stale "no report"
# an ancestor stamp with only .tickets/ changes since, but an uncommitted tracked edit now, is stale
reset_repo; put anc.log "HEAD $C1 $T\nexit 0\n"; echo t >> ".tickets/$ID/ticket.md"; git commit -qam tk; echo dirty >> src/a.txt
  ev check "$ID"; assert_contains "$out" "stale anc.log exit=0 (HEAD ${C1:0:7}; tracked files are modified in the working tree since)"; git checkout -q -- src/a.txt
# an evidence folder with no log prints nothing and exits 0, under macOS's bash 3.2 as well
reset_repo; mkdir -p "$ED"; echo x > "$ED/notes.txt"
for sh in bash /bin/bash; do set +e; out="$(cd "$REPO" && "$sh" "$EV" check "$ID" 2>&1)"; code=$?; set -e; assert_eq 0 "$code"; assert_eq "" "$out"; done

# hostile run logs (t-02ca): every hostile line, alone and before and after the valid folder line. None makes a log covered, except where noted.
covered_setup; guard "$D/board-spec-chromium-run1.json" "$D/board-spec-webkit-run1.json"
cp "$ED/full.log" "$WORK/full.orig"
valid="$(grep '^run-board-spec: report dir ' "$WORK/full.orig")" || valid=""   # empty: the assert below says what is missing
RD="$(cd "$REPO" && pwd -P)"   # resolved: on macOS an unresolved /var path is refused for the wrong reason
assert_eq "run-board-spec: report dir $RD/$D" "$valid"
empty_dir='run-board-spec: report dir '; dotdot_report='run-board-spec: report ../board-spec-webkit-run1.json sha256 aaaa'
bad=("$empty_dir" "run-board-spec: report dir $RD/$D/.." "run-board-spec: report dir $RD/$D/../.." 'run-board-spec: report dir /' "run-board-spec: report dir $RD/.tickets/t-ffff/evidence/full-reports"
     "run-board-spec: report dir $RD/$D/" "run-board-spec: report dir  $RD/$D" "run-board-spec: report dir $RD/./$D" 'run-board-spec: report board-spec-webkit-run1.json sha256 0000000000000000000000000000000000000000000000000000000000000000'
     "$dotdot_report" "run-board-spec: report dir $(printf 'x%.0s' $(seq 1 3000))" $'run-board-spec: report dir \x01\x02' "run-board-spec: report dir \$(touch $WORK/pwned)")
n_refused=0; n_covered=0; n_open=0
for line in "${bad[@]}"; do
  for pos in none first last; do   # where the valid folder line stands: absent, before the hostile line, after it
    { head -n2 "$WORK/full.orig"
      if [[ "$pos" == first ]]; then printf '%s\n' "$valid"; fi
      printf '%s\n' "$line"
      sed -n '3,$p' "$WORK/full.orig" | grep -v '^run-board-spec: report dir ' | sed '$d'   # the genuine lines, less the exit line
      if [[ "$pos" == last ]]; then printf '%s\n' "$valid"; fi
      printf 'exit 1\n'; } > "$ED/full.log"
    ev check "$ID"; assert_eq 0 "$code"
    case "$pos:$line" in
      "first:$dotdot_report"|"last:$dotdot_report")   # not a report line, so check skips it; the genuine lines still verify
        assert_contains "$out" "covered full.log exit=1 ("; n_covered=$((n_covered + 1)) ;;
      "first:$empty_dir")   # exit 0 only: covered today just because $(...) drops the trailing newline; a stricter guard may refuse it
        n_open=$((n_open + 1)) ;;
      *)
        [[ "$out" != *"covered full.log"* ]] || fail "evidence: hostile run log made it covered (valid folder line: $pos): $line"
        assert_contains "$out" "stale full.log exit=1"
        n_refused=$((n_refused + 1)) ;;
    esac
  done
done
assert_eq "36 refused, 2 covered, 1 exit 0 only" "$n_refused refused, $n_covered covered, $n_open exit 0 only"
[[ ! -e "$WORK/pwned" ]] || fail "evidence: a report dir line was executed"
reset_repo
# the real runner prints exactly the lines check parses
grep -qF 'echo "run-board-spec: report dir $OUT"' "$ROOT/tests/run-board-spec.sh" || fail "evidence: tests/run-board-spec.sh no longer prints its report dir line"
grep -qF 'echo "run-board-spec: report ${r##*/} sha256 $h"' "$ROOT/tests/run-board-spec.sh" || fail "evidence: tests/run-board-spec.sh no longer prints its report sha256 lines"
grep -qF 'OUT="$(cd "$OUT" && pwd -P)"' "$ROOT/tests/run-board-spec.sh" || fail "evidence: tests/run-board-spec.sh must print the resolved report dir"

# --- the rules the evaluator reads stay in the docs: a later edit cannot drop the independence floor or the budget without failing here ---------------
need() {   # need <file> <fixed phrase> <what it carries>
  grep -qF -- "$2" "$ROOT/$1" || fail "evidence: $1 no longer says: $3 ('$2')"
}
need skills/sprint/reference/eval.md '5b. **Reuse fresh builder evidence (floor and budget).**' "the evidence-reuse step exists"
need skills/sprint/reference/eval.md 'A `fresh` log with `exit=0` may stand in' "only a fresh, exit-0 log may be reused"
need skills/sprint/reference/eval.md 'A `stale` or `unstamped` log, an `exit=` other than 0, or no log gets no reuse' "stale, unstamped, failing and missing logs get no reuse"
need skills/sprint/reference/eval.md 'Every test file or suite this sprint added or changed, once' "floor (a): the evaluator runs the changed suites itself"
need skills/sprint/reference/eval.md 'min(3, number of new guards)' "floor (b): mutants the evaluator runs itself"
need skills/sprint/reference/eval.md 'pick 2 suites yourself' "floor (c): the spot-check against the log"
need skills/sprint/reference/eval.md 'drop reuse of that log' "a spot-check disagreement voids reuse"
need skills/sprint/reference/eval.md 'count the new guards yourself from the diff' "the evaluator counts the new guards, not the builder"
need skills/sprint/reference/eval.md 'A log with no list to sample from gets no reuse' "a log the spot-check cannot sample gets no reuse"
need skills/sprint/reference/eval.md 'every long command under `timeout 600`' "a per-command timeout value"
need skills/sprint/reference/eval.md 'a base-control run names the base commit, so it is never `fresh`' "a base control is never reused"
need skills/sprint/reference/eval.md '25 minutes from the epoch you stamped in step 1' "the 25-minute budget"
need skills/sprint/reference/eval.md 'every item without evidence is `not-run`' "a spent budget fails closed"
need skills/sprint/reference/eval.md 'Evidence reuse: <n> of <m>' "the report line"
need skills/sprint/reference/start.md 'sprint evidence stamp <id> <name> -- <command>' "the builder writes evidence with the stamp tool"
need skills/sprint/reference/start.md 'an `(uncommitted)` stamp is never reusable' "an uncommitted stamp is never reusable"
need skills/sprint/reference/complete.md "the evaluator's elapsed minutes" "the eval row records evaluator minutes"
need skills/sprint/reference/complete.md 'run `sprint check-evidence <id>`' "the evidence pre-flight before dispatch"
need skills/sprint/reference/complete.md 'On exit 1, do not dispatch' "a refused pre-flight blocks the dispatch"
need skills/sprint/reference/eval.md 'A `covered` run log stands in for the full board spec' "covered is reusable"
need skills/sprint/reference/start.md 'with `--out .tickets/<id>/evidence/<dir>`' "the full spec is stamped with its reports in evidence/"

# --- t-29ee: the scope of a log ---------------------------------------------------------------------------------------------------
# Prod path: every `evidence.sh check`, read by `sprint check-evidence` before the evaluator is dispatched. A shell suite `tests/<x>.sh` that a
# stamped board spec or Go mutation sweep cannot run is not a reason to rerun it; anything else, and every other command, stays stale.
scope_repo() {   # resets, builds a small tree, commits it as CB
  reset_repo
  mkdir -p tests/sub tools/canon-go/internal/x tools/sprint-check-app/static
  printf 'spec names machine-load.sh\n' > tests/sprint-check-app.spec.js
  printf '#!/bin/sh\nexit 0\n# source tests/machine-load.sh\n' > tests/run-board-spec.sh
  chmod +x tests/run-board-spec.sh
  printf 'source helpers.sh\n' > tests/machine-load.sh
  echo h > tests/helpers.sh; echo o > tests/unnamed.sh; echo d > tests/docnamed.sh; echo g > tests/named-by-go.sh; echo t > tests/named-by-tool.sh
  echo s > tests/sub/deep.sh; echo n > tests/notes.txt
  printf 'package x\n' > tools/canon-go/internal/x/x.go
  printf 'package x\n// see tests/named-by-go.sh\n' > tools/canon-go/internal/x/x_test.go
  printf '#!/bin/sh\nexit 0\n' > tools/mutant-sweep; chmod +x tools/mutant-sweep
  printf '# runs tests/named-by-tool.sh\n' > tools/tool.sh
  printf 'see tests/docnamed.sh\n' > tools/note.md
  echo js > tools/sprint-check-app/static/a.js
  git add tests tools; git commit -qm scope-base; CB="$(git rev-parse HEAD)"
}
chg() {   # chg <file>...: one commit that changes them
  local f; for f in "$@"; do mkdir -p "$(dirname "$f")"; echo "x$RANDOM" >> "$f"; done
  git add "$@"; git commit -qm "change $*"
}
GO_MAP='go -C tools/canon-go test ./internal/x -count=1'
fresh_scope() { assert_contains "$out" "fresh $1.log exit=0 (HEAD ${CB:0:7}; only files outside its scope changed since: $2;"; }
stale_with()  { assert_contains "$out" "stale $1.log exit=0 (HEAD ${CB:0:7}; $2"; }

# the board spec: a suite nobody names is out of scope; one the runner names, one a named suite names, and anything else are in
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh --runs 1; assert_eq 0 "$code"
chg tests/unnamed.sh; ev check "$ID"; fresh_scope bs tests/unnamed.sh
chg tests/docnamed.sh; ev check "$ID"; fresh_scope bs "tests/docnamed.sh, tests/unnamed.sh"      # named only in a *.md: a doc is not run (git lists files in name order)
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/machine-load.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/machine-load.sh)"
scope_repo; ev stamp "$ID" bs -- tests/run-board-spec.sh; chg tests/helpers.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/helpers.sh)"   # named only by machine-load.sh: through the runner, transitively
scope_repo; ev stamp "$ID" bs -- ./tests/run-board-spec.sh; chg tests/named-by-tool.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/named-by-tool.sh)"   # named in tools/
for f in tools/sprint-check-app/static/a.js tests/sprint-check-app.spec.js tests/run-board-spec.sh tools/canon-go/internal/x/x.go tools/tool.sh tests/sub/deep.sh tests/notes.txt; do
  scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg "$f"; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: $f)"
done
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/new-suite.sh; ev check "$ID"; fresh_scope bs tests/new-suite.sh   # a new suite nothing names cannot be run by it
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh tools/sprint-check-app/static/a.js tests/other-new.sh; ev check "$ID"
stale_with bs "1 tracked file(s) changed since: tools/sprint-check-app/static/a.js (+2 outside its scope ignored))"
# t-749b: a Go test file is never compiled into the board the spec drives (protects check-evidence on the close's full board spec);
# the Go source beside it, and the same test file for a Go sweep (the loop below), still stale
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tools/canon-go/internal/x/x_test.go; ev check "$ID"; fresh_scope bs tools/canon-go/internal/x/x_test.go
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tools/canon-go/internal/x/x_test.go tools/canon-go/internal/x/x.go; ev check "$ID"
stale_with bs "1 tracked file(s) changed since: tools/canon-go/internal/x/x.go (+1 outside its scope ignored))"
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tools/x_test.go.js; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tools/x_test.go.js)"

# a Go mutation sweep: the readers are tools/canon-go, not the runner's sources
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --timeout 150 --map "tools/canon-go/internal/x/x.go=$GO_MAP" --report r.md; assert_eq 0 "$code"
chg tests/unnamed.sh tests/machine-load.sh; ev check "$ID"; fresh_scope sw "tests/machine-load.sh, tests/unnamed.sh"
for f in tools/canon-go/internal/x/x.go tools/canon-go/internal/x/x_test.go tests/named-by-go.sh tools/tool.sh; do
  scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP"; chg "$f"; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: $f)"
done
mkdir -p "$WORK/bin"; printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/mutant-sweep"; chmod +x "$WORK/bin/mutant-sweep"   # the bare name, as an installed canon has it
scope_repo; PATH="$WORK/bin:$PATH" ev stamp "$ID" sw -- mutant-sweep --map "tools/canon-go/internal/x/x.go=go test ./internal/x" --map "tools/canon-go/internal/x/x_test.go=go -C tools/canon-go test ./internal/x"; assert_eq 0 "$code"
chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"   # a bare `go test` (no -C tools/canon-go) is not a form canon stamps: no scope

# any other command, a map that is not (only) a Go test, a test command that chains another command, and a log with no command: today's rule
scope_repo; ev stamp "$ID" a -- tools/mutant-sweep --map "tools/x.sh=bash tests/other.sh"
ev stamp "$ID" b -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP" --map "tools/x.sh=bash tests/other.sh"
ev stamp "$ID" c -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP; bash tests/unnamed.sh"
ev stamp "$ID" d -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP && bash tests/unnamed.sh"
ev stamp "$ID" e -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP | cat"
ev stamp "$ID" f -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP \$(echo hi)"
ev stamp "$ID" g -- tools/mutant-sweep --timeout 150 --report r.md
ev stamp "$ID" h -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=go -C elsewhere test ./x"
ev stamp "$ID" suite -- bash -c 'true'
ev stamp "$ID" pre -- bash tools/tool.sh
printf '%b' "HEAD $CB $T\nexit 0\n" > "$ED/bare.log"
chg tests/unnamed.sh; ev check "$ID"
for n in a b c d e f g h suite pre bare; do assert_contains "$out" "stale $n.log exit=0 (HEAD ${CB:0:7}; 1 tracked file(s) changed since: tests/unnamed.sh)"; done
# the stamped line is only split, never run: a command text that would create a file does nothing when read
scope_repo; mkdir -p "$ED"; marker="$WORK/ran-marker"; rm -f "$marker"
printf '%b' "HEAD $CB $T\n\$ tools/mutant-sweep --map x=go\\\\ test\\\\ \$(touch\\\\ $marker)\nexit 0\n" > "$ED/h.log"
chg tests/unnamed.sh; ev check "$ID"; [[ ! -e "$marker" ]] || fail "evidence: a stamped command line was run while being read"
assert_contains "$out" "stale h.log exit=0"
# uncommitted edit at the graded head: the working tree is not what was stamped, scope or not
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; echo more >> tests/unnamed.sh; ev check "$ID"
assert_contains "$out" "stale bs.log exit=0 (HEAD ${CB:0:7}; tracked files are modified in the working tree since)"; git checkout -q -- tests/unnamed.sh
# neutral files still behave as before when mixed with an out-of-scope suite
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh LEARNINGS.md; ev check "$ID"; fresh_scope bs tests/unnamed.sh
# a changed baseline next to an out-of-scope suite is still the baseline-only case, not stale
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh tests/board-spec-baseline.json; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/board-spec-baseline.json (+1 outside its scope ignored))"

# The rule is sound only while no reader source globs or builds a `tests/` path at run time; the tool audits itself (the two classification lines in
# tools/sprint and tools/tkt are allow-listed inside it). Prod path: a new such line fails this suite instead of silently widening what a log may skip.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then   # a mutant-sweep copy of the project has no .git; every real run and every clone stamp does
  out="$(cd "$ROOT" && bash "$EV" scope-audit 2>&1)" || fail "evidence: $out"
  assert_eq "scope-audit: ok" "$out"
fi

# --- t-29ee, break-it findings: every case below was a false "fresh" (or a gap) in the first version ---------------------------------
# a suite deleted since the stamp may have been run by it: stale when it was named (directly or through a suite), fresh when nothing named it
for f in tests/machine-load.sh tests/helpers.sh; do
  scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; git rm -q "$f"; git commit -qm "delete $f"; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: $f)"
done
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; git rm -q tests/unnamed.sh; git commit -qm "delete unnamed"; ev check "$ID"; fresh_scope bs tests/unnamed.sh
# a binary reader source (a NUL byte) must not hide the suite it names
scope_repo; printf 'bash tests/named-by-tool.sh\n\0\n' > tools/tool.sh; git add tools; git commit -qm "binary tool"; CB="$(git rev-parse HEAD)"
ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/named-by-tool.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/named-by-tool.sh)"
# go test arguments: a short list is a scope; anything that can run or read another file is not
for args in "-count=1" "-run 'APIv1' -count=1" "-run=APIv1 -v -race -short -timeout 120s" "-timeout=90s ./..." "./internal/x ./internal/..."; do
  scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=go -C tools/canon-go test $args"
  chg tests/unnamed.sh; ev check "$ID"; fresh_scope sw tests/unnamed.sh
done
for args in "-exec ../../tests/unnamed.sh ./..." "-toolexec=../../tests/unnamed.sh ./..." "-C ../.. ./..." "-overlay x.json ./..." "-modfile=x.mod ./..." "-o x ./..." \
            "./../../tests" "../x" "-run A|B" "-run a\ b" "-vet=off" "-count=x" "-timeout" "-run" "./x/../../y" "/abs/path"; do
  scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=go -C tools/canon-go test $args"
  chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
done
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=go -C tools/canon-go -v test ./..."; chg tests/unnamed.sh; ev check "$ID"
stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"                      # a flag before `test`
# a mapped file is mutated and run by its test, so a change to it is in scope even when it is a suite nobody names; an odd file name is no scope
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tests/unnamed.sh=go -C tools/canon-go test ./..."; chg tests/unnamed.sh; ev check "$ID"
stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/a b.go=go -C tools/canon-go test ./..."; chg tests/unnamed.sh; ev check "$ID"
stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
# the board-spec line: plain flags are a scope; a chained command, a quoted or odd argument is not (a hand-written line is not %q text)
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh --runs 2 --browsers chromium,webkit --out .tickets/t-abcd/evidence/spec --strict
chg tests/unnamed.sh; ev check "$ID"; fresh_scope bs tests/unnamed.sh
for line in 'tests/run-board-spec.sh && bash tests/unnamed.sh' 'tests/run-board-spec.sh ; bash tests/unnamed.sh' 'tests/run-board-spec.sh | cat' 'tests/run-board-spec.sh $(bash tests/unnamed.sh)' \
            'bash tests/run-board-spec.sh --grep "a b"' 'tests/run-board-spec.sh \&\&\ bash\ tests/unnamed.sh' 'bash tests/run-board-spec.sh `x`' 'tests/run-board-spec.sh >out'; do
  scope_repo; mkdir -p "$ED"; printf '%s\n%s\nexit 0\n' "HEAD $CB $T" "\$ $line" > "$ED/l.log"
  chg tests/unnamed.sh; ev check "$ID"; stale_with l "1 tracked file(s) changed since: tests/unnamed.sh)"
done
# a reader that globs or builds a suite path at run time is no scope (here the stamp itself is taken after the glob appeared); the classification
# lines the real tools carry do not count, and `scope-audit` names the offender
for body in 'for t in tests/*.sh; do bash "$t"; done' 'bash "tests/$1.sh"' 'bash tests/"$n".sh' 'bash tests/${n}.sh' 'ls tests/?.sh'; do
  scope_repo; printf '%s\n' "$body" > tools/tool.sh; git add tools; git commit -qm "glob"; CB="$(git rev-parse HEAD)"
  ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/unnamed.sh)"
  ev scope-audit; assert_eq 1 "$code"; assert_contains "$out" "tools/tool.sh:1:"
done
scope_repo; printf '%s\n' 'case $p in tests/*|test/*|spec/*|*/tests/*) return 0 ;; esac' 'tests/sprint-check-app.spec.js|tests/run-board-spec.sh|tests/board-spec-*) board=1 ;;' > tools/tool.sh
git add tools; git commit -qm "classification only"; CB="$(git rev-parse HEAD)"
ev scope-audit; assert_eq 0 "$code"; assert_eq "scope-audit: ok" "$out"
ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh; ev check "$ID"; fresh_scope bs tests/unnamed.sh
# a Go sweep's readers are audited too, and a glob there is found
scope_repo; printf 'package x\n// bash tests/*.sh\n' > tools/canon-go/internal/x/x.go; git add tools; git commit -qm "go glob"; ev scope-audit; assert_eq 1 "$code"; assert_contains "$out" "tools/canon-go/internal/x/x.go:2:"
# `scope-audit` takes no argument, and says so on a clean repo too (the old check passed only because a glob fixture was still in place)
scope_repo; ev scope-audit; assert_eq 0 "$code"; assert_eq "scope-audit: ok" "$out"
ev scope-audit extra; assert_eq 2 "$code"; assert_contains "$out" "usage: evidence.sh"
ev scope-audit t-abcd; assert_eq 2 "$code"

# --- t-29ee, reviewer findings: a long line, other spellings of --map, and a git error --------------------------------------------------------
# a sweep line longer than 512 bytes is read whole: a bash map after nine Go maps is seen, and an all-Go line of the same length is still a scope
many=(); for i in 1 2 3 4 5 6 7 8 9; do many+=(--map "tools/canon-go/internal/x/x$i.go=$GO_MAP"); done
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep "${many[@]}" --map "tools/y.go=bash tests/unnamed.sh"; assert_eq 0 "$code"
[[ "$(sed -n 2p "$ED/sw.log" | wc -c | tr -d ' ')" -gt 600 ]] || fail "evidence: the long-line fixture is not long enough"
chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep "${many[@]}"; chg tests/unnamed.sh; ev check "$ID"; fresh_scope sw tests/unnamed.sh
huge=(); for i in $(seq 1 300); do huge+=(--map "tools/canon-go/internal/x/x.go=$GO_MAP"); done      # a line past the read bound may be cut: no scope
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep "${huge[@]}"; assert_eq 0 "$code"
[[ "$(sed -n 2p "$ED/sw.log" | wc -c | tr -d ' ')" -gt 16000 ]] || fail "evidence: the huge-line fixture is not past the read bound"
chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
# the cut is still a valid all-Go line (a long --report value fills the read bound), so only the length bound keeps the bash map after it unseen
pad="$(head -c 16350 /dev/zero | tr '\0' a)"
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP" --report "$pad" --map "tools/y.go=bash tests/unnamed.sh"; assert_eq 0 "$code"
chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
# only the flags mutant-sweep takes, in the spelling this reads: --map=X, an abbreviation, an unknown flag, -h and a stray argument give no scope
GO1="tools/canon-go/internal/x/x.go=$GO_MAP"
for extra in "--map=tools/y.go=bash tests/unnamed.sh" "--ma tools/y.go=bash tests/unnamed.sh" "--m tools/y.go=bash tests/unnamed.sh" "--foo" "-h" "stray" "--timeout abc" "--jobs x" "--report a;b" "--base" "--timeout"; do
  scope_repo; read -r -a ex <<< "$extra"
  if [[ "$extra" == "--map="* ]]; then ev stamp "$ID" sw -- tools/mutant-sweep --map "$GO1" "$extra"; else ev stamp "$ID" sw -- tools/mutant-sweep --map "$GO1" "${ex[@]}"; fi
  assert_eq 0 "$code"; chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
done
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --timeout 150 --jobs 8 --base origin/main --map "$GO1" --report .tickets/t-abcd/mutation-report.md; chg tests/unnamed.sh; ev check "$ID"; fresh_scope sw tests/unnamed.sh
# a git error while reading the sources is no scope, never "nothing names this suite": git grep is made to fail (exit 128) and the log stays stale
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh
ev check "$ID"; fresh_scope bs tests/unnamed.sh                                                       # the control: without the fault it is fresh
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=grep.threads GIT_CONFIG_VALUE_0=bogus ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/unnamed.sh)"
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "$GO1"; chg tests/unnamed.sh
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=grep.threads GIT_CONFIG_VALUE_0=bogus ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=grep.threads GIT_CONFIG_VALUE_0=bogus ev scope-audit; assert_eq 1 "$code"; assert_contains "$out" "git grep failed"   # an unreadable source is not a clean one
# --- t-29ee, sweep survivors: the rules a mutant of a guard line could weaken -------------------------------------------------------------
# a mode is exactly stamp, check or scope-audit; a ticket folder that is a symlink is refused
ev scope-audits; assert_eq 2 "$code"; ev scope-x "$ID"; assert_eq 2 "$code"
scope_repo; mv "$REPO/.tickets/$ID" "$REPO/.tickets/real"; ln -s real "$REPO/.tickets/$ID"
ev check "$ID"; assert_eq 2 "$code"; assert_contains "$out" "no ticket folder"; rm "$REPO/.tickets/$ID"; mv "$REPO/.tickets/real" "$REPO/.tickets/$ID"
# every command a map may carry is checked whole: another tool, another module, another flag spelling and a value with a tail all give no scope
for cmd in "go -C tools/other test ./internal/x" "go -X tools/canon-go test ./internal/x" "go -C tools/canon-go-evil test ./internal/x" "go -C tools/canon-go build ./internal/x" \
           "bash -C tools/canon-go test ./internal/x" "go -C tools/canon-go test ./internal/x -count=5x" "go -C tools/canon-go test ./internal/x -count=x5" \
           "go -C tools/canon-go test ./internal/x -timeout=5ss" "go -C tools/canon-go test ./internal/x -timeout 5ss" "go -C tools/canon-go test ./internal/x -run=a.b" \
           "go -C tools/canon-go test ./internal/x -run a-b" "go -C tools/canon-go test ./internal/x -run=a*" "go -C tools/canon-go test ./a@b" \
           "go -C tools/canon-go test ./a/../b" "go -C tools/canon-go test ./../x"; do
  scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$cmd"; assert_eq 0 "$code"
  chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
done
# board-spec arguments and sweep numbers are matched whole
for arg in 'x*' 'a?b'; do
  scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh "$arg"; assert_eq 0 "$code"; chg tests/unnamed.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/unnamed.sh)"
done
for num in "--timeout 5x" "--timeout x5" "--jobs 8x" "--jobs x8"; do
  scope_repo; read -r -a ex <<< "$num"; ev stamp "$ID" sw -- tools/mutant-sweep --map "tools/canon-go/internal/x/x.go=$GO_MAP" "${ex[@]}"; assert_eq 0 "$code"
  chg tests/unnamed.sh; ev check "$ID"; stale_with sw "1 tracked file(s) changed since: tests/unnamed.sh)"
done
# a suite named by two suites at one level, each naming another: both second-level suites are in scope
scope_repo; printf '# tests/p.sh tests/q.sh\n' >> tests/run-board-spec.sh; printf '# tests/r.sh\n' > tests/p.sh; printf '# tests/s.sh\n' > tests/q.sh; echo r > tests/r.sh; echo s > tests/s.sh
git add tests; git commit -qm two-level; CB="$(git rev-parse HEAD)"
ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/s.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/s.sh)"
# only an exact `tests/<name>.sh` is a suite: a backup copy and a nested tests/ folder are not dropped
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh.bak; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/unnamed.sh.bak)"
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg sub/tests/unnamed.sh; ev check "$ID"; stale_with bs "1 tracked file(s) changed since: sub/tests/unnamed.sh)"
# a lookup is by whole line: a suite whose name sits inside another (load.sh in machine-load.sh, x.sh before x.sh.sh) is not in scope because of it
scope_repo; echo l > tests/load.sh; echo x > tests/x.sh; echo xx > tests/x.sh.sh; printf '# tests/x.sh.sh\n' >> tests/run-board-spec.sh; git add tests; git commit -qm names; CB="$(git rev-parse HEAD)"
ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/load.sh tests/x.sh; ev check "$ID"; fresh_scope bs "tests/load.sh, tests/x.sh"
# and likewise for a mapped file: sub/tests/unnamed.sh and tests/unnamed.sh.bak are readers, tests/unnamed.sh is not
scope_repo; ev stamp "$ID" sw -- tools/mutant-sweep --map "sub/tests/unnamed.sh=$GO_MAP" --map "tests/unnamed.sh.bak=$GO_MAP"; assert_eq 0 "$code"
chg tests/unnamed.sh; ev check "$ID"; fresh_scope sw tests/unnamed.sh
# the list of ignored files shows five names, then the count of the rest
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/f1.sh tests/f2.sh tests/f3.sh tests/f4.sh tests/f5.sh; ev check "$ID"
fresh_scope bs "tests/f1.sh, tests/f2.sh, tests/f3.sh, tests/f4.sh, tests/f5.sh"; [[ "$out" != *"more"* ]] || fail "evidence: five names must not say more: $out"
chg tests/f6.sh; ev check "$ID"; fresh_scope bs "tests/f1.sh, tests/f2.sh, tests/f3.sh, tests/f4.sh, tests/f5.sh (+1 more)"
# each kind prints its offending lines on a line of their own (the Go file is a reader of both kinds)
scope_repo; printf 'x tests/$y\n' >> tools/tool.sh; printf '// tests/$z\n' >> tools/canon-go/internal/x/x.go; git add tools; git commit -qm two-globs
ev scope-audit; assert_eq 1 "$code"
[[ "$(printf '%s\n' "$out" | grep -c '^HEAD:tools/tool.sh:')" -eq 1 && "$(printf '%s\n' "$out" | grep -c '^HEAD:tools/canon-go/internal/x/x.go:')" -eq 2 ]] || fail "evidence: scope-audit did not print one line per offending source: $out"

# the audit prints repo text, so it prints no control byte and no long line (an escape code in a source must not reach the terminal)
scope_repo; printf 'bash tests/*.sh \033[31mred\033[0m %s\n' "$(head -c 600 /dev/zero | tr '\0' z)" > tools/tool.sh; git add tools; git commit -qm "escape in a glob line"
ev scope-audit; assert_eq 1 "$code"; assert_contains "$out" "tools/tool.sh:1:"
[[ "$out" != *$'\033'* ]] || fail "evidence: scope-audit printed a raw escape byte"
[[ "$(printf '%s\n' "$out" | awk '{ if (length($0) > m) m = length($0) } END { print m }')" -lt 340 ]] || fail "evidence: scope-audit printed a long line"
# a git error confined to the transitive read of a named suite (so the glob valve does not fire): the suites that machine-load.sh names go unseen, and
# nothing may be dropped on that blindness. A shim for `git` fails only a `grep` of tests/machine-load.sh.
mkdir -p "$WORK/shim"; printf '%s\n' '#!/bin/sh' 'case " $* " in *" grep "*tests/machine-load.sh*) echo "fatal: injected" >&2; exit 128 ;; esac' 'exec "$REAL_GIT" "$@"' > "$WORK/shim/git"; chmod +x "$WORK/shim/git"
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/helpers.sh   # helpers.sh is named only by machine-load.sh, which the runner names
REAL_GIT="$(command -v git)" PATH="$WORK/shim:$PATH" ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/helpers.sh)"
scope_repo; ev stamp "$ID" bs -- bash tests/run-board-spec.sh; chg tests/unnamed.sh
REAL_GIT="$(command -v git)" PATH="$WORK/shim:$PATH" ev check "$ID"; stale_with bs "1 tracked file(s) changed since: tests/unnamed.sh)"   # blind reads drop nothing, not even an unrelated suite

# --- t-e9aa: canon's own setup lines (skills add, the worktree link) in a tracked repo-root .gitignore/.gitattributes are not a change ---
# VM 2026-11-19: the close's first stamp refused twice over them. Fixtures from canon's real writers (as tests/sprint.sh's canon_setup).
# Protects `sprint evidence stamp` / `sprint check-evidence` and so `sprint pre-gate-check`, the close's first step.
canon_lines() { ( SKILLS_ROOT="$ROOT"; source "$ROOT/tools/skills/lib.sh"; source "$ROOT/tools/skills/project.sh"; source "$ROOT/tools/skills/prompts.sh"
  case "${1:-}" in attrs) ensure_gitattributes "$REPO" ;; *) _ensure_mirror_gitignored "$REPO"; _ensure_agents_link_gitignored "$REPO" ;; esac ) >/dev/null; }
reset_repo; printf 'node_modules/\n' > .gitignore; printf '*.png binary\n' > .gitattributes; git add .gitignore .gitattributes; git commit -qm "own ignores"; C3="$(git rev-parse HEAD)"
canon_lines; [[ -n "$(git status --porcelain -- .gitignore)" ]] || fail "t-e9aa setup: canon's writers changed nothing"
ev stamp "$ID" canon-only -- true; assert_eq 0 "$code"
assert_contains "$out" "evidence: canon's own setup lines in .gitignore are uncommitted; they are not part of this stamp (commit them on their own any time)"
ev check "$ID"; assert_contains "$out" "fresh canon-only.log"; [[ "$out" != *"note:"* ]] || fail "t-e9aa: the helper's note reached check's output: $out"
# committed later on their own: still fresh (not a reason to restamp)
git commit -qm "chore: canon ignore rules" .gitignore; ev check "$ID"; assert_contains "$out" "fresh canon-only.log"
# .gitattributes alike
git reset -q --hard "$C3"; rm -rf "$ED"; canon_lines attrs; [[ -n "$(git status --porcelain -- .gitattributes)" ]] || fail "t-e9aa setup: ensure_gitattributes changed nothing"; ev stamp "$ID" attrs-only -- true; assert_eq 0 "$code"
assert_contains "$out" "canon's own setup lines in .gitattributes are uncommitted"
# one extra line of the person's, or another changed file: refused as before, and check calls it stale
git reset -q --hard "$C3"; rm -rf "$ED"; canon_lines; echo "my-own-line" >> .gitignore
refused "canon's lines plus one of the person's" 125 "commit first" "$ID" x
git checkout -q -- .gitignore; canon_lines; echo more >> src/a.txt
refused "canon's lines plus another changed file" 125 "commit first" "$ID" x
git reset -q --hard "$C3"; rm -rf "$ED"; ev stamp "$ID" base3 -- true; echo "my-own-line" >> .gitignore; git commit -qm "a person's ignore line" .gitignore
ev check "$ID"; assert_contains "$out" "stale base3.log"
echo "evidence: canon's own setup lines pass the stamp and keep logs fresh; anything else does not (t-e9aa)"

# --- t-2ce8: a full-suite log is `covered` by `--only` re-runs after a suite-only change or an out-of-branch failure -------------------
SR="$WORK/suites"; mkdir -p "$SR/scripts" "$SR/tests" "$SR/src" "$SR/.tickets/$ID"; cd "$SR"
git init -q -b main . && git config user.name t && git config user.email t@t
cat > scripts/test.sh <<'RUNNER'
tests=(
  "$ROOT/tests/a.sh"
  "$ROOT/tests/b.sh"
  "$ROOT/tests/c.sh"
  "$ROOT/tests/d.sh"
  "$ROOT/tests/e.sh"
)
  suite tools/canon-go/internal/board go_board
  suite tests/n.js node "$ROOT/tests/n.js"
RUNNER
for t in a b c d; do echo "echo $t" > "tests/$t.sh"; done; echo 'source "$(dirname "$0")/d.sh"' > tests/e.sh
echo 'x' > tests/helpers.sh; echo '1' > tests/n.js; echo p > src/p.txt; echo '# t' > ".tickets/$ID/ticket.md"
git add scripts tests src && git commit -qm base; git switch -q -c feat; echo q >> src/p.txt; git commit -qam product; F1="$(git rev-parse HEAD)"
SED="$SR/.tickets/$ID/evidence"; T="2026-11-20T10:00:00Z"
sev() { set +e; out="$(cd "$SR" && bash "$EV" check "$ID" 2>&1)"; code=$?; set -e; }
sput() { mkdir -p "$SED"; printf '%b' "$2" > "$SED/$1"; }
line_of() { printf '%s\n' "$out" | grep -E "^[a-z]+ $1 " || true; }
full() { sput full.log "HEAD $1 $T\n\$ scripts/test.sh${3:-}\n$2"; }
# (3) only registered suite files changed since the stamp
full "$F1" "ok\nexit 0\n"; echo a2 >> tests/a.sh; git commit -qam "test edit"; F2="$(git rev-parse HEAD)"
sev; [[ "$(line_of full.log)" == "stale full.log exit=0 "* ]] || fail "evidence: a suite edit with no re-run must stay stale: $out"
sput only.log "HEAD $F2 $T\n\$ scripts/test.sh --only tests/a.sh\nexit 0\n"; sev
assert_contains "$(line_of full.log)" "covered full.log exit=0 (HEAD ${F1:0:7}; suite file(s) changed since; re-run at ${F2:0:7} by only.log over 1 suite(s))"
full "$F1" "ok\nexit 0\n" " --jobs 4"; sev; assert_contains "$(line_of full.log)" "covered full.log exit=0"   # --jobs N is still the full suite
sput only.log "HEAD $F2 $T\n\$ bash scripts/test.sh --jobs 2 --only tests/b.sh --only tests/a.sh\nexit 0\n"; sev; assert_contains "$(line_of full.log)" "covered full.log"
for bad in "HEAD $F2 $T\n\$ scripts/test.sh --only tests/a.sh\nexit 1\n" "HEAD $F2 $T\n\$ scripts/test.sh --only tests/b.sh\nexit 0\n" \
           "HEAD $F1 $T\n\$ scripts/test.sh --only tests/a.sh\nexit 0\n" "HEAD $F2 $T\n\$ bash -c scripts/test.sh\\\\ --only\\\\ tests/a.sh\nexit 0\n" \
           "HEAD $F2 $T\n\$ scripts/test.sh --only tests/a.sh --list\nexit 0\n" "\$ scripts/test.sh --only tests/a.sh\nexit 0\n"; do
  sput only.log "$bad"; sev; [[ "$(line_of full.log)" == "stale full.log "* ]] || fail "evidence: a re-run that does not prove tests/a.sh at HEAD covered the full suite ($bad): $out"
done
sput only.log "HEAD $F2 $T\n\$ scripts/test.sh --only tests/a.sh\nexit 0\n"
sput list.log "HEAD $F1 $T\n\$ scripts/test.sh --list\nexit 0\n"; sev; [[ "$(line_of list.log)" == "stale list.log "* ]] || fail "evidence: a --list log was covered as a suite run: $out"; rm "$SED/list.log"
full "$F1" "boom\nexit 1\n"; sev; [[ "$(line_of full.log)" == "stale full.log exit=1 "* ]] || fail "evidence: an unexplained failure was covered by a suite-edit re-run: $out"
full "$F1" "ok\nexit 0\n"
sput wrap.log "HEAD $F1 $T\n\$ bash -c scripts/test.sh\nexit 0\n"; sev; [[ "$(line_of wrap.log)" == "stale wrap.log "* ]] || fail "evidence: a wrapped runner was treated as the full suite: $out"; rm "$SED/wrap.log"
# a changed non-suite file (a helper, the runner itself, product code) or a suite another file names keeps it stale
for chg in tests/helpers.sh scripts/test.sh src/p.txt; do
  git switch -q --detach "$F2"; echo z >> "$chg"; git commit -qam "$chg"; H="$(git rev-parse HEAD)"
  sput only.log "HEAD $H $T\n\$ scripts/test.sh --only tests/a.sh --only $chg\nexit 0\n"; sev   # even "re-run" by name, a non-suite is never covered
  [[ "$(line_of full.log)" == "stale full.log "* ]] || fail "evidence: a change to $chg was covered by suite re-runs: $out"
done
git switch -q --detach "$F1"; echo d2 >> tests/d.sh; git commit -qam d; H="$(git rev-parse HEAD)"
sput only.log "HEAD $H $T\n\$ scripts/test.sh --only tests/d.sh --only tests/e.sh\nexit 0\n"; sev
[[ "$(line_of full.log)" == "stale full.log "* ]] || fail "evidence: a suite that another file sources was covered: $out"
git switch -q --detach "$F1"; echo 2 >> tests/n.js; git commit -qam n; H="$(git rev-parse HEAD)"
sput only.log "HEAD $H $T\n\$ scripts/test.sh --only tests/n.js\nexit 0\n"; sev; assert_contains "$(line_of full.log)" "covered full.log exit=0"
# (2) failing only on suites the branch did not change, each re-run alone and passing at the graded head
git switch -q feat; git reset -q --hard "$F1"; rm -f "$SED/only.log"
full "$F1" "==> tests/b.sh\nFAILED: tests/b.sh (exit 1)\nFAILED: tools/canon-go/internal/board (exit 137)\nexit 1\n"; sev
[[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: a failing full suite with no re-run must stay failing: $out"
sput only.log "HEAD $F1 $T\n\$ scripts/test.sh --only tests/b.sh\nexit 0\n"; sev
[[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: one failed suite re-run covered two: $out"
sput only.log "HEAD $F1 $T\n\$ scripts/test.sh --only tools/canon-go/internal/board --only tests/b.sh\nexit 0\n"; sev
assert_contains "$(line_of full.log)" "covered full.log exit=1 (HEAD ${F1:0:7}; failing only on suite(s) the branch did not change; re-run at ${F1:0:7} by only.log over 2 suite(s))"
full "$F1" "==> tests/b.sh\nFAIL: b: an assertion failed\nFAILED: tests/b.sh (exit 1)\nexit 1\n"; sev   # t-bc1e: a suite's own fail() line is not a run-level failure
assert_contains "$(line_of full.log)" "covered full.log exit=1"
full "$F1" "FAILED: tests/b.sh (exit 1)\nFAIL: the test run left sprint-check servers running (PIDs): 1\nexit 1\n"; sev
[[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: a run-level FAIL was covered by suite re-runs: $out"
full "$F1" "boom\nexit 1\n"; sev; [[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: a failure with no FAILED line was covered: $out"
full "$F1" "FAILED: tests/b.sh (exit 1)\nexit 1\n"; sput only.log "HEAD $F1 $T\n\$ scripts/test.sh --only tests/b.sh\nexit 0\n"; sev; assert_contains "$(line_of full.log)" "covered full.log exit=1"
git switch -q --detach main; echo side >> src/p.txt; git commit -qam side; SIDE="$(git rev-parse HEAD)"; git switch -q feat
full "$SIDE" "FAILED: tests/b.sh (exit 1)\nexit 1\n"; sev   # stamped off the branch: stale for "not an ancestor", never covered by failures
[[ "$(line_of full.log)" == "stale full.log exit=1 "* ]] || fail "evidence: a failing log from a non-ancestor commit was covered: $out"
full "$F1" "FAILED: tests/b.sh (exit 1)\nexit 1\n"
git branch -q -f main "$F1"; sev; [[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: graded on main itself, yet a failure was covered: $out"; git branch -q -f main "$(git rev-parse feat~1)"
git branch -q -m main trunk; sev; [[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: no merge base with main, yet covered: $out"; git branch -q -m trunk main
echo c2 >> tests/c.sh; git commit -qam "branch edits c"; F3="$(git rev-parse HEAD)"
full "$F3" "FAILED: tests/c.sh (exit 1)\nexit 1\n"; sput only.log "HEAD $F3 $T\n\$ scripts/test.sh --only tests/c.sh\nexit 0\n"; sev
[[ "$(line_of full.log)" == "fresh full.log exit=1 "* ]] || fail "evidence: a failing suite the branch changed was covered by a solo pass: $out"
# check-evidence counts a covered full-suite log as ok
full "$F3" "FAILED: tests/b.sh (exit 1)\nexit 1\n"; sput only.log "HEAD $F3 $T\n\$ scripts/test.sh --only tests/b.sh\nexit 0\n"
set +e; out="$(cd "$SR" && CANON_HOME="$WORK/ch" bash "$ROOT/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_contains "$out" "ok      covered full.log exit=1"
cd "$REPO"
echo "evidence: a full-suite log is covered by --only re-runs only after a suite-only change or an out-of-branch failure (t-2ce8)"

# --- t-ef9c: a late fix in a non-suite path is `covered` by --only re-runs of the suites tests/suite-map.txt selects ----------------
# Protects `sprint check-evidence` (the evaluator's close gate): a narrower re-run counts only when it re-ran every selected suite.
MR="$WORK/mapped"; mkdir -p "$MR/scripts" "$MR/tests" "$MR/src" "$MR/tools" "$MR/.tickets/$ID"; cd "$MR"
git init -q -b main . && git config user.name t && git config user.email t@t
cat > scripts/test.sh <<'RUNNER'
tests=(
  "$ROOT/tests/a.sh"
  "$ROOT/tests/b.sh"
  "$ROOT/tests/c.sh"
  "$ROOT/tests/d.sh"
)
if [[ "${1-}" == --list ]]; then touch "$(dirname "$0")/../LIST-RAN"; printf '%s\n' tests/a.sh tests/b.sh tests/c.sh tests/d.sh; exit 0; fi
RUNNER
for t in a b c d; do echo "echo $t" > "tests/$t.sh"; done
printf 'src/p.txt tests/a.sh\nsrc/q.txt tests/b.sh tests/c.sh\nsrc/all.txt ALL\nsrc/hub.txt HUB tests/a.sh\n# rows for the self-edit cases: without the guard these paths would map to a suite\ntests/suite-map.txt tests/c.sh\ntools/covering-suites.sh tests/c.sh\ntests/pre-gate-suites.txt tests/c.sh\n' > tests/suite-map.txt
echo 'tests/d.sh' > tests/pre-gate-suites.txt
for f in p q all hub; do echo 1 > "src/$f.txt"; done; echo x > tools/covering-suites.sh; echo '# t' > ".tickets/$ID/ticket.md"
git add scripts tests src tools && git commit -qm base; M0="$(git rev-parse HEAD)"
MED="$MR/.tickets/$ID/evidence"
mev() { set +e; out="$(cd "$MR" && bash "$EV" check "$ID" "$@" 2>&1)"; code=$?; set -e; }
mput() { mkdir -p "$MED"; printf '%b' "$2" > "$MED/$1"; }
mline() { printf '%s\n' "$out" | grep -E "^[a-z]+ $1 " || true; }
mstale() { mev "$@"; [[ "$(mline full.log)" == "stale full.log exit=0 "* ]] || fail "evidence: t-ef9c: $MSG must stay stale: $out"; }
# late <path>...: the full log at M0, then one commit appending a comment line to each path (the map and pins stay valid)
late() { git reset -q --hard "$M0"; rm -rf "$MED"; mput full.log "HEAD $M0 $T\n\$ scripts/test.sh\nexit 0\n"; for f in "$@"; do echo "# 2" >> "$f"; done; git commit -qam late; MH="$(git rev-parse HEAD)"; }
only() { mput "${2:-only.log}" "HEAD $MH $T\n\$ scripts/test.sh$1\nexit 0\n"; }
# covered: a product fix, every selected suite plus the pin re-run at HEAD
late src/q.txt; only " --only tests/b.sh --only tests/c.sh --only tests/d.sh"; mev
assert_contains "$(mline full.log)" "covered full.log exit=0 (HEAD ${M0:0:7}; file(s) changed since, suites from tests/suite-map.txt; re-run at ${MH:0:7} by only.log over 3 suite(s))"
[[ ! -e "$MR/LIST-RAN" ]] || fail "evidence: t-ef9c: check ran the judged tree's scripts/test.sh: $out"
# covered: a product fix plus its own suite file (the existing suite rule and the map together)
late src/p.txt tests/a.sh; only " --only tests/a.sh --only tests/d.sh"; mev; assert_contains "$(mline full.log)" "covered full.log exit=0"
# the hint names exactly the missing suites, in the map's order, under a log name not yet taken
late src/q.txt; mev; assert_contains "$out" "  hint: to cover it, stamp the missing suites: sprint evidence stamp $ID test-sh-only -- scripts/test.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"
only " --only tests/b.sh" test-sh-only.log; mev
assert_contains "$out" "  hint: to cover it, stamp the missing suites: sprint evidence stamp $ID test-sh-only2 -- scripts/test.sh --only tests/c.sh --only tests/d.sh"
only " --only tests/c.sh --only tests/d.sh" test-sh-only2.log; mev; assert_contains "$(mline full.log)" "covered full.log exit=0"; [[ "$out" != *"hint: to cover it"* ]] || fail "evidence: t-ef9c: a covered log carries a re-run hint: $out"
# stays stale: one selected suite missing (C3), the pin missing, an ALL path, an unmapped path, a self-edit of the map, its reader or the pins
MSG="a re-run missing tests/c.sh"; late src/q.txt; only " --only tests/b.sh --only tests/d.sh"; mstale
MSG="a re-run missing the pin"; late src/q.txt; only " --only tests/b.sh --only tests/c.sh"; mstale
MSG="an ALL path"; late src/all.txt tests/a.sh;   # with a suite file, so only the ALL guard keeps it stale
 only " --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"; mstale; [[ "$out" != *"hint:"* ]] || fail "evidence: t-ef9c: an ALL path got a hint: $out"
# t-1941: a HUB path (canon's tools/sprint, tools/tkt, ...) is narrowed at pre-commit only: the close's check still needs the full stamp.
# Prod path: sprint complete's evidence check after a late hub fix. Its row's own suite and the pin are re-run, and it stays stale, no hint.
MSG="a HUB path"; late src/hub.txt; only " --only tests/a.sh --only tests/d.sh"; mstale; [[ "$out" != *"hint:"* ]] || fail "evidence: t-1941: a HUB path got a hint: $out"
MSG="an unmapped path"; late scripts/test.sh; only " --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"; mstale
for f in tests/suite-map.txt tools/covering-suites.sh tests/pre-gate-suites.txt; do
  MSG="a late edit to $f"; late "$f" src/p.txt; only " --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"; mstale
done
# stays stale: no map, a map row naming a label the runner does not run, a runner with no suite lines, a graded head that is not HEAD
# (each setup commit comes before the stamp, so only the late src/p.txt fix is "changed since")
pre() { git reset -q --hard "$M0"; rm -rf "$MED"; eval "$1"; git add -A scripts tests; git commit -qm setup; mput full.log "HEAD $(git rev-parse HEAD) $T\n\$ scripts/test.sh\nexit 0\n"; echo 2 >> src/p.txt; git commit -qam late; MH="$(git rev-parse HEAD)"; }
MSG="no map"; pre 'git rm -q tests/suite-map.txt'; only " --only tests/a.sh --only tests/d.sh"; mstale
MSG="a bad map row"; pre "echo 'src/z.txt tests/zz.sh' >> tests/suite-map.txt"; only " --only tests/a.sh --only tests/d.sh"; mstale
cat > "$WORK/no-suites.sh" <<'RUNNER'
touch "$(dirname "$0")/../LIST-RAN"; echo tests/a.sh
RUNNER
MSG="a runner with no suite lines"; pre 'cp "$WORK/no-suites.sh" scripts/test.sh'; only " --only tests/a.sh --only tests/d.sh"; mstale
[[ ! -e "$MR/LIST-RAN" ]] || fail "evidence: t-ef9c: a runner with no suite lines was run to list its suites: $out"
MSG="a graded head behind HEAD"; late src/p.txt; only " --only tests/a.sh --only tests/d.sh"; G="$MH"; echo 3 >> src/q.txt; git commit -qam after; mstale "$G"
# a second late fix: the first re-run log is now stale, so the hint reuses its name and stamping it ends in check-evidence ok
late src/q.txt; only " --only tests/b.sh --only tests/c.sh --only tests/d.sh" test-sh-only.log; echo 3 >> src/p.txt; git commit -qam "second late fix"; MH="$(git rev-parse HEAD)"; mev
assert_contains "$out" "  hint: to cover it, stamp the missing suites: sprint evidence stamp $ID test-sh-only -- scripts/test.sh --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"
only " --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh" test-sh-only.log
set +e; out="$(cd "$MR" && CANON_HOME="$WORK/ch" bash "$ROOT/tools/sprint" check-evidence "$ID" 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_contains "$out" "ok      covered full.log exit=0"
git reset -q --hard "$M0"; rm -f "$MR/LIST-RAN"
cd "$REPO"
# canon's own runner: the labels covering-suites.sh reads from its text (CANON_SUITE_RUNNER, what check uses) are the --list labels,
# so a path that is a label selects itself and nothing falls to ALL for want of a label
want_labels="$(bash "$ROOT/scripts/test.sh" --list)"; nl="$(grep -c . <<< "$want_labels")"
(( nl > 50 )) || fail "evidence: t-ef9c: scripts/test.sh --list printed $nl labels"
# shellcheck disable=SC2086,SC2046   # labels are word lists by design
got_sel="$(cd "$ROOT" && CANON_SUITE_RUNNER="$ROOT/scripts/test.sh" bash tools/covering-suites.sh "$ROOT" $want_labels $(bash "$ROOT/scripts/test.sh" --list-optional) 2>&1)" || fail "evidence: t-ef9c: covering-suites.sh failed on the runner-text labels: $got_sel"
[[ "$(grep -c $'^ALL\t' <<< "$got_sel" || true)" -eq 0 ]] || fail "evidence: t-ef9c: a --list label fell to ALL under the runner-text labels: $(grep $'^ALL\t' <<< "$got_sel")"
while IFS= read -r l; do grep -qxF -- "$l" <<< "$(awk -F'\t' '$1 == "LABEL" { print $2 }' <<< "$got_sel")" || fail "evidence: t-ef9c: runner-text labels miss --list label $l"; done <<< "$want_labels"
hub_text="$(cd "$ROOT" && CANON_SUITE_RUNNER="$ROOT/scripts/test.sh" bash tools/covering-suites.sh "$ROOT" --precommit tools/sprint 2>&1)"   # t-1941: @named never searches an OPTIONAL suite
[[ "$hub_text" == *$'LABEL\ttests/sprint.sh\t'* && "$hub_text" != *bench-vs-plain* ]] || fail "evidence: t-1941: runner-text --precommit tools/sprint searched the OPTIONAL suite or missed tests/sprint.sh: $hub_text"
grep -qx $'LABEL\ttests/bench-vs-plain.sh\ttests/bench-vs-plain.sh' <<< "$got_sel" || fail "evidence: t-1941: the runner-text labels miss the OPTIONAL suite tests/bench-vs-plain.sh: $(grep bench <<< "$got_sel")"
echo "evidence: a late fix's full-suite log is covered by re-runs of exactly the suites tests/suite-map.txt selects (t-ef9c)"

# --- t-b5a6: a full suite is stamped as test-sh, the one name the close's test-stamp reads ------------------------------------------
# prod path: `sprint evidence stamp` (the close's full-suite stamp) and `sprint check-evidence`. A stub board records events, so "no event"
# is proved against a stub that does record the accepted stamp.
reset_repo
cat > "$WORK/evboard" <<'STUB'
#!/usr/bin/env bash
if [[ "${1-}" == --help ]]; then echo "event <kind>"; exit 0; fi
printf '%s\n' "$*" >> "${0%/*}/events.txt"
STUB
chmod +x "$WORK/evboard"
evb() { set +e; out="$(cd "$REPO" && SPRINT_CHECK_BIN="$WORK/evboard" bash "$EV" "$@" 2>&1)"; code=$?; set -e; }
for cmd in "scripts/test.sh" "bash scripts/test.sh" "./scripts/test.sh" "scripts/test.sh --jobs 4"; do
  for name in full-suite test-sh-only suite; do
    rm -f "$WORK/events.txt"; before="$(snap)"
    # shellcheck disable=SC2086
    evb stamp "$ID" "$name" -- $cmd
    assert_eq 125 "$code"
    assert_contains "$out" "evidence: a full-suite run is stamped as test-sh (the close's test-stamp reads only test-sh.log): sprint evidence stamp $ID test-sh -- $cmd"
    assert_eq "$before" "$(snap)"; [[ ! -e "$ED/$name.log" ]] || fail "evidence: t-b5a6: a refused stamp wrote $name.log"
    [[ ! -e "$WORK/events.txt" ]] || fail "evidence: t-b5a6: a refused stamp logged an event: $(cat "$WORK/events.txt")"
  done
done
# accepted: test-sh itself, a --only re-run under any name,
# a wrapped runner (not full_re) and any other command
mkdir -p scripts; printf '#!/usr/bin/env bash\necho suite "$@"\n' > scripts/test.sh; chmod +x scripts/test.sh; git add scripts; git commit -qm runner
rm -f "$WORK/events.txt"
evb stamp "$ID" test-sh -- scripts/test.sh; assert_eq 0 "$code"; assert_file_exists "$ED/test-sh.log"
assert_contains "$(cat "$WORK/events.txt")" "name=test-sh"   # the stub records events: the refusals above logged none
evb stamp "$ID" test-sh-only -- scripts/test.sh --only tests/a.sh; assert_eq 0 "$code"; assert_file_exists "$ED/test-sh-only.log"
evb stamp "$ID" wrapped -- bash -c scripts/test.sh; assert_eq 0 "$code"; assert_file_exists "$ED/wrapped.log"
evb stamp "$ID" other -- true; assert_eq 0 "$code"; assert_file_exists "$ED/other.log"
echo "evidence: a full suite under any name but test-sh is refused before it runs; other stamps run (t-b5a6)"

# check: a reusable full-suite log under another name gets the hint; none with test-sh.log, or for a stale or failing log
H="$(git rev-parse HEAD)"; T="2026-11-26T10:00:00Z"
hint="  hint: test-stamp reads only test-sh.log: stamp the full suite as test-sh: sprint evidence stamp $ID test-sh -- scripts/test.sh"
rm -rf "$ED"; mkdir -p "$ED"; printf 'HEAD %s %s\n$ scripts/test.sh --jobs 2\nok\nexit 0\n' "$H" "$T" > "$ED/full-suite.log"
ev check "$ID"; assert_eq 0 "$code"
assert_eq "$hint" "$(printf '%s\n' "$out" | grep -A1 '^fresh full-suite.log exit=0 ' | sed -n 2p)"   # right after its own line, which is unchanged
printf 'HEAD %s %s\n$ scripts/test.sh --only tests/a.sh\nexit 0\n' "$H" "$T" > "$ED/only.log"
ev check "$ID"; assert_count 1 "hint: test-stamp reads only" <(printf '%s\n' "$out")   # a --only re-run is not the full suite
cp "$ED/full-suite.log" "$ED/test-sh.log"; ev check "$ID"; [[ "$out" != *"hint: test-stamp"* ]] || fail "evidence: t-b5a6: hint printed although test-sh.log exists: $out"
rm "$ED/test-sh.log"; printf 'HEAD %s %s\n$ scripts/test.sh\nFAILED: tests/a.sh\nexit 1\n' "$H" "$T" > "$ED/full-suite.log"
ev check "$ID"; [[ "$out" != *"hint: test-stamp"* ]] || fail "evidence: t-b5a6: hint printed for a failing log: $out"
printf 'HEAD %s %s\n$ scripts/test.sh\nok\nexit 0\n' "$C1" "$T" > "$ED/full-suite.log"
ev check "$ID"; [[ "$(printf '%s\n' "$out" | grep '^[a-z]* full-suite.log')" == stale* ]] || fail "evidence: t-b5a6: setup: the old log is not stale: $out"
[[ "$out" != *"hint: test-stamp"* ]] || fail "evidence: t-b5a6: hint printed for a stale log: $out"
echo "evidence: check hints a full suite stamped under another name only while it is reusable and test-sh.log is missing (t-b5a6)"

# --- t-749b: the evaluator's fast evidence (test-sh-fast.log) runs every suite tests/suite-map.txt selects; test-sh.log is a full run ---------
# Prod path: `sprint fast-evidence` (evidence.sh fast-labels picks the suites) and `sprint check-evidence` / the walk before the evaluator.
# The map repo above, graded on main itself: the merge base is HEAD, so the ticket's base (canon-go ticket-base, a stub board here) is the base.
cd "$MR"; git reset -q --hard "$M0"; rm -rf "$MED"
cat > "$WORK/tbboard" <<'STUB'
#!/usr/bin/env bash
if [[ "${1-}" == --help ]]; then echo "  ticket-base --project <root> <id>"; exit 0; fi
[[ "${1-}" == ticket-base && "${2-}" == --project ]] && cat "${0%/*}/ticket-base.txt"
STUB
chmod +x "$WORK/tbboard"; echo "$M0" > "$WORK/ticket-base.txt"
fev() { set +e; out="$(cd "$MR" && SPRINT_CHECK_BIN="$WORK/tbboard" bash "$EV" "$@" 2>&1)"; code=$?; set -e; }
fline() { printf '%s\n' "$out" | grep -A1 -E "^[a-z]+ test-sh-fast\.log " || true; }
echo 2 >> src/q.txt; git commit -qam fix; FH="$(git rev-parse HEAD)"
fev fast-labels "$ID"; assert_eq 0 "$code"; assert_eq $'tests/b.sh\ntests/c.sh\ntests/d.sh' "$out"   # the map's suites plus the pin, in order
fput() { mput test-sh-fast.log "HEAD $FH $T\n\$ scripts/test.sh$1\n${2:-exit 0}\n"; }
fput " --only tests/b.sh --only tests/c.sh --only tests/d.sh"; fev check "$ID"
assert_contains "$(fline)" "fresh test-sh-fast.log exit=0 (HEAD ${FH:0:7} = graded"; [[ "$(fline)" != *hint:* ]] || fail "evidence: t-749b: a complete fast log got a hint: $out"
fput " --only tests/b.sh --only tests/d.sh"; fev check "$ID"   # C3: one selected suite missing
assert_contains "$(fline)" "stale test-sh-fast.log exit=0 (misses suite(s) tests/suite-map.txt selects for this change: --only tests/c.sh)"
assert_contains "$(fline)" "  hint: sprint fast-evidence $ID"
fput ""; fev check "$ID"; assert_contains "$(fline)" "stale test-sh-fast.log exit=0 (not a scripts/test.sh --only run)"
fput " --only tests/b.sh --only tests/c.sh --only tests/d.sh"
set +e; out="$(cd "$MR" && SPRINT_CHECK_BIN="$WORK/no-board" bash "$EV" check "$ID" 2>&1)"; set -e   # no ticket base on main: no base to select from
assert_contains "$(fline)" "stale test-sh-fast.log exit=0 (the change needs the full suite: no base to diff from"
set +e; out="$(cd "$MR" && SPRINT_CHECK_BIN="$WORK/no-board" bash "$EV" fast-labels "$ID" 2>&1)"; set -e; assert_contains "$out" $'ALL\tno base to diff from'
echo 2 >> src/all.txt; git commit -qam all; FH="$(git rev-parse HEAD)"   # an ALL path: only the full suite will do
fev fast-labels "$ID"; assert_contains "$out" $'ALL\ttests/suite-map.txt selects the full suite'
fput " --only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"; fev check "$ID"
assert_contains "$(fline)" "stale test-sh-fast.log exit=0 (the change needs the full suite: tests/suite-map.txt selects the full suite"
assert_contains "$(fline)" "  hint: stamp the full suite instead: sprint evidence stamp $ID test-sh --clean-copy -- scripts/test.sh"
# the walk's evidence: a fresh fast log is ok; a log named test-sh must not be an --only re-run (the close's test-stamp)
rm -rf "$MED"; mput test-sh.log "HEAD $FH $T\n\$ scripts/test.sh --only tests/a.sh\nexit 0\n"; fev check "$ID"
assert_contains "$out" "stale test-sh.log exit=0 (a scripts/test.sh --only re-run, not the full suite)"
mput test-sh.log "HEAD $FH $T\n\$ npm test\nexit 0\n"; fev check "$ID"; assert_contains "$out" "fresh test-sh.log exit=0"   # a project's own test command is its full suite
mput test-sh.log "HEAD $FH $T\n\$ scripts/test.sh\nexit 0\n"; fev check "$ID"; assert_contains "$out" "fresh test-sh.log exit=0"
git reset -q --hard "$M0"; rm -rf "$MED"
# a push to main during the close (main now holds the ticket's first fix) must not narrow the selection: the older base, the ticket's, wins
git switch -q -c feat749; echo 3 >> src/q.txt; git commit -qam "first fix"; git branch -f main HEAD; echo 3 >> src/p.txt; git commit -qam "second fix"
echo "$M0" > "$WORK/ticket-base.txt"; fev fast-labels "$ID"
assert_eq $'tests/a.sh\ntests/b.sh\ntests/c.sh\ntests/d.sh' "$(printf '%s\n' "$out" | sort)"
git switch -q main; git reset -q --hard "$M0"; git branch -q -D feat749
echo "evidence: a fast log counts only with every suite the map selects; a test-sh log never as an --only re-run (t-749b)"

# --- t-749b: graded on main, the ticket's base tells the suites the ticket changed (a failing full log can be covered on main) -----------
TR="$WORK/onmain"; mkdir -p "$TR/scripts" "$TR/tests" "$TR/src" "$TR/.tickets/$ID"; cd "$TR"
git init -q -b main . && git config user.name t && git config user.email t@t
printf 'tests=(\n  "$ROOT/tests/a.sh"\n  "$ROOT/tests/b.sh"\n)\n' > scripts/test.sh; echo a > tests/a.sh; echo b > tests/b.sh; echo p > src/p.txt; echo '# t' > ".tickets/$ID/ticket.md"
git add scripts tests src && git commit -qm base; B0="$(git rev-parse HEAD)"; echo 2 >> src/p.txt; git commit -qam ticket; B1="$(git rev-parse HEAD)"
TED="$TR/.tickets/$ID/evidence"; mkdir -p "$TED"
printf 'HEAD %s %s\n$ scripts/test.sh\nFAILED: tests/b.sh (exit 1)\nexit 1\n' "$B1" "$T" > "$TED/full.log"
printf 'HEAD %s %s\n$ scripts/test.sh --only tests/b.sh\nexit 0\n' "$B1" "$T" > "$TED/only.log"
echo "$B0" > "$WORK/ticket-base.txt"
tev() { set +e; out="$(cd "$TR" && SPRINT_CHECK_BIN="$1" bash "$EV" check "$ID" 2>&1)"; set -e; }
tev "$WORK/tbboard"; assert_contains "$out" "covered full.log exit=1 (HEAD ${B1:0:7}; failing only on suite(s) the branch did not change; re-run at ${B1:0:7} by only.log over 1 suite(s))"
tev "$WORK/no-board"; assert_contains "$out" "fresh full.log exit=1"   # no recorded base: unchanged rule, nothing is "untouched"
echo "$B1" > "$WORK/ticket-base.txt"; tev "$WORK/tbboard"; assert_contains "$out" "fresh full.log exit=1"   # a base equal to the graded head tells nothing
echo nonsense > "$WORK/ticket-base.txt"; tev "$WORK/tbboard"; assert_contains "$out" "fresh full.log exit=1"
git reset -q --hard "$B0"; echo 2 >> tests/b.sh; git commit -qam "ticket edits b"; B2="$(git rev-parse HEAD)"; echo "$B0" > "$WORK/ticket-base.txt"   # must-reject: the ticket changed the failing suite
printf 'HEAD %s %s\n$ scripts/test.sh\nFAILED: tests/b.sh (exit 1)\nexit 1\n' "$B2" "$T" > "$TED/full.log"
printf 'HEAD %s %s\n$ scripts/test.sh --only tests/b.sh\nexit 0\n' "$B2" "$T" > "$TED/only.log"
tev "$WORK/tbboard"; assert_contains "$out" "fresh full.log exit=1"
cd "$REPO"
echo "evidence: on main the ticket's base decides which failing suites the ticket left untouched (t-749b)"

# ── t-e398: a test-sh stamp reuses the pre-commit hook's clean-copy run of the same content ───────────────────────────────────────────
# Prod path: `sprint evidence stamp <id> test-sh [--clean-copy] -- scripts/test.sh` and `sprint fast-evidence` (the close's test-stamp and
# the evaluator's fast evidence). The hook keeps <git dir>/canon/full-suite/<tree>.log naming a temporary commit of the staged tree
# (tests/git-precommit-hook.sh makes them for real); a reuse copies it, never runs the suite, and `check` reads it fresh by content.
reset_repo
mkdir -p scripts; printf '#!/usr/bin/env bash\ntouch "%s/suite-ran"\necho suite\n' "$WORK" > scripts/test.sh; chmod +x scripts/test.sh
git add scripts; git commit -qm runner
RC="$REPO/.git/canon/full-suite"
ran() { [[ -e "$WORK/suite-ran" ]]; }
pc_cache() {   # pc_cache <line 2 command> <exit>: stage a change to src/a.txt, keep a hook-style log for its tree, then commit it
  echo "v$RANDOM" >> src/a.txt; git add src/a.txt
  local tree tmpc; tree="$(git write-tree)"; tmpc="$(git commit-tree "$tree" -p HEAD -m tmp)"
  mkdir -p "$RC"; printf 'HEAD %s %s\n$ %s\n# on fixture\nsuite\nexit %s\n' "$tmpc" "$T" "$1" "$2" > "$RC/$tree.log"
  git commit -qm real; PCT="$tmpc"; PCLOG="$RC/$tree.log"
}
# reuse: the log is copied, nothing runs, the event says reused, and check reads the temporary commit fresh (same content)
rm -f "$WORK/suite-ran"; rm -rf "$ED"; pc_cache scripts/test.sh 0
ev stamp "$ID" test-sh -- scripts/test.sh; assert_eq 0 "$code"
assert_contains "$out" "evidence: reused the kept full run of tree"
! ran || fail "evidence: t-e398: a matching pre-commit run was re-run instead of reused"
assert_eq "$(cat "$PCLOG")" "$(cat "$ED/test-sh.log")"
ev check "$ID"; assert_contains "$out" "fresh test-sh.log exit=0 (HEAD ${PCT:0:7}, same tree as graded $(git rev-parse --short=7 HEAD)"
rm -f "$ED/test-sh.log"; ev stamp "$ID" test-sh --clean-copy -- scripts/test.sh; assert_eq 0 "$code"
assert_contains "$out" "evidence: reused the kept full run of tree"; ! ran || fail "evidence: t-e398: --clean-copy re-ran a matching pre-commit run"
# a neutral-only commit after it (a LEARNINGS row) keeps both the reuse and the freshness
echo row >> LEARNINGS.md; git add LEARNINGS.md; git commit -qm learnings
rm -f "$ED/test-sh.log"; ev stamp "$ID" test-sh -- scripts/test.sh; assert_contains "$out" "reused the kept full run"; ! ran || fail "evidence: t-e398: a LEARNINGS-only commit stopped the reuse"
ev check "$ID"; assert_contains "$out" "fresh test-sh.log exit=0 (HEAD ${PCT:0:7}, same tree as graded"
# must-reject: each runs the command as before
reject() { rm -f "$WORK/suite-ran" "$ED/test-sh.log" "$ED/test-sh-fast.log"; ev stamp "$ID" "$@"; ran || fail "evidence: t-e398: $MSG was reused: $out"; [[ "$out" != *reused* ]] || fail "evidence: t-e398: $MSG printed reused: $out"; }
rm -rf "$RC"; pc_cache scripts/test.sh 1; MSG="a failing run"; reject test-sh -- scripts/test.sh
rm -rf "$RC"; pc_cache "bash scripts/test.sh" 0; MSG="another command"; reject test-sh -- scripts/test.sh
rm -rf "$RC"; pc_cache scripts/test.sh 0; echo later >> src/b.txt; git commit -qam later; MSG="another tree"; reject test-sh -- scripts/test.sh
rm -rf "$RC"; pc_cache "scripts/test.sh --only tests/a.sh" 0; MSG="the name test-sh-fast"; reject test-sh-fast -- scripts/test.sh --only tests/a.sh
rm -rf "$RC"; pc_cache scripts/test.sh 0; mv "$PCLOG" "$WORK/real.log"; ln -s "$WORK/real.log" "$PCLOG"; MSG="a symlinked cache log"; reject test-sh -- scripts/test.sh
rm -rf "$RC"; pc_cache scripts/test.sh 0; mv "$RC" "$WORK/real-cache"; ln -s "$WORK/real-cache" "$RC"; MSG="a symlinked cache folder"; reject test-sh -- scripts/test.sh
rm -f "$RC"; rm -rf "$WORK/real-cache"
# freshness by content: a non-ancestor commit with one tracked file changed stays stale
echo other > src/b.txt; git add src/b.txt; other="$(git commit-tree "$(git write-tree)" -p HEAD -m other)"; git reset -q --hard HEAD
mkdir -p "$ED"; printf 'HEAD %s %s\n$ scripts/test.sh\nexit 0\n' "$other" "$T" > "$ED/test-sh.log"
ev check "$ID"; assert_contains "$out" "stale test-sh.log exit=0 (HEAD ${other:0:7} is not an ancestor of"
rm -rf "$RC" "$ED"; rm -f "$WORK/suite-ran"
# precommit refuses any command but the full suite or its --only suites, before anything runs, and writes no cache log
ev precommit -- scripts/test.sh tests/a.sh; assert_eq 125 "$code"; assert_contains "$out" "precommit runs the full suite or its --only suites only"
ev precommit -- bash -c true; assert_eq 125 "$code"; assert_contains "$out" "precommit runs the full suite or its --only suites only"
! ran || fail "evidence: t-e398: a refused precommit ran the command"
[[ ! -d "$RC" ]] || [[ -z "$(ls -A "$RC")" ]] || fail "evidence: t-e398: a refused precommit wrote a cache log"
# t-a76d, t-e84b: an --only run goes to the clean copy, prints its log and keeps it in only-suites/ (newest 3), never touching full-suite/;
# a second run of the same tree is reused: nothing runs, one line; a wanted suite the kept log lacks runs again
OC="$REPO/.git/canon/only-suites"
mkdir -p "$RC"; for n in 1 2 3 4; do f="$RC/$(printf '%040d' "$n").log"; printf 'HEAD x\n' > "$f"; touch -t "20000101000$n" "$f"; done
ev precommit -- scripts/test.sh --only tests/a.sh; assert_eq 0 "$code"; ran || fail "evidence: t-a76d: the --only precommit run did not run the command"
assert_contains "$out" "suite"
assert_eq 4 "$(find "$RC" -name '*.log' -type f | wc -l | tr -d ' ')"; assert_eq "$(git write-tree).log" "$(ls -A "$OC")"
rm -f "$WORK/suite-ran"; ev precommit -- scripts/test.sh --only tests/a.sh; assert_eq 0 "$code"; ! ran || fail "evidence: t-e84b: the hook re-ran suites that passed on this tree"
assert_eq "evidence: reused the kept pass of tree $(git write-tree | cut -c1-12) ($(cd "$OC" && pwd -P)/$(git write-tree).log); no suite was run" "$out"
ev precommit -- scripts/test.sh --only tests/a.sh --only tests/b.sh; ran || fail "evidence: t-e84b: a suite the kept log lacks was not run: $out"
rm -rf "$RC" "$OC"; rm -f "$WORK/suite-ran"
echo "evidence: a test-sh stamp reuses the pre-commit run of the same content, and check reads it fresh (t-e398)"

# ── t-e84b: an --only stamp reuses the hook's covering run; test-sh reuses only the cache ────────────────────────────────────────
# Prod path: `sprint fast-evidence` and `sprint evidence stamp` at the close. reusable_log owns the rule; one must-run case per condition.
oc_cache() { rm -rf "$RC" "$OC"; pc_cache "scripts/test.sh $1" "$2"; mkdir -p "$OC"; mv "$PCLOG" "$OC/"; PCLOG="$OC/${PCLOG##*/}"; rm -f "$WORK/suite-ran" "$ED"/*.log; }
AB="--only tests/a.sh --only tests/b.sh"
for flag in "" --clean-copy; do for lab in "--only tests/a.sh --only tests/b.sh" "--only tests/b.sh" "--jobs 2 --only tests/b.sh"; do   # the exact suites, then fewer than the log ran
  oc_cache "$AB" 0; ev stamp "$ID" quick $flag -- scripts/test.sh $lab; assert_eq 0 "$code"
  assert_contains "$out" "evidence: reused the pre-commit covering run of tree ${PCLOG##*/}"; ! ran || fail "evidence: t-e84b: a covering run was re-run ($flag $lab): $out"
  assert_eq "$(cat "$PCLOG")" "$(cat "$ED/quick.log")"; assert_eq "-rw-r--r--" "$(ls -l "$ED/quick.log" | cut -c1-10)"
  ev check "$ID"; assert_contains "$out" "fresh quick.log exit=0 (HEAD ${PCT:0:7}, same tree as graded"
done; done
only_runs() { rm -f "$WORK/suite-ran"; ev stamp "$ID" quick -- scripts/test.sh $AB; ran || fail "evidence: t-e84b: $MSG was reused: $out"; [[ "$out" != *reused* ]] || fail "evidence: t-e84b: $MSG printed reused: $out"; }
MSG="a failed covering run"; oc_cache "$AB" 1; only_runs
MSG="a log missing a wanted suite"; oc_cache "--only tests/a.sh" 0; only_runs
MSG="a log of another command"; oc_cache "$AB --other" 0; only_runs
MSG="a run before a tracked change"; oc_cache "$AB" 0; echo later >> src/b.txt; git commit -qam later; only_runs
MSG="a log whose first line is damaged"; oc_cache "$AB" 0; sed '1s/.*/HEAD garbage/' "$PCLOG" > "$WORK/x.log"; mv "$WORK/x.log" "$PCLOG"; only_runs
MSG="a log of a commit this repo no longer has"; oc_cache "$AB" 0; sed "1s/ [0-9a-f]\{40\} / $(printf 'd%.0s' {1..40}) /" "$PCLOG" > "$WORK/x.log"; mv "$WORK/x.log" "$PCLOG"; assert_contains "$(head -n1 "$PCLOG")" "HEAD dddd"; only_runs
MSG="a symlinked log"; oc_cache "$AB" 0; mv "$PCLOG" "$WORK/real.log"; ln -s "$WORK/real.log" "$PCLOG"; only_runs
MSG="a symlinked folder"; oc_cache "$AB" 0; mv "$OC" "$WORK/real-only"; ln -s "$WORK/real-only" "$OC"; only_runs; rm -f "$OC"; rm -rf "$WORK/real-only"
MSG="a symlinked parent"; oc_cache "$AB" 0; mv "$REPO/.git/canon" "$WORK/real-canon"; ln -s "$WORK/real-canon" "$REPO/.git/canon"; only_runs; rm -f "$REPO/.git/canon"; rm -rf "$WORK/real-canon"
oc_cache "$AB" 0; echo dirty >> src/b.txt; ev stamp "$ID" quick -- scripts/test.sh $AB; assert_eq 125 "$code"   # a modified tracked file: refused, as before
[[ "$out" != *reused* && ! -e "$ED/quick.log" ]] || fail "evidence: t-e84b: a dirty tree reused a covering run: $out"; git checkout -q -- src/b.txt
rm -rf "$OC" "$RC"

# t-d729: test-sh reuses only the cache in the git folder: a commit can write .tickets/, so a log there proves nothing, whatever it says. Each
# forged log has exit 0, the right commit and this machine's exact line 3; `Evidence/` is the spelling git calls untracked on macOS
OT="$REPO/.tickets/t-othr"; mkdir -p "$OT" "$ED"; ev stamp "$ID" probe -- true; HERE="$(sed -n 3p "$ED/probe.log")"; [[ "$HERE" == "# on "* ]] || fail "evidence: t-e84b: setup: no machine line: $HERE"
ev stamp "$ID" probe --clean-copy -- true; assert_eq "$HERE; clean copy" "$(sed -n 3p "$ED/probe.log")"; rm -f "$ED/probe.log"
full_runs() { rm -f "$WORK/suite-ran"; ev stamp "$ID" test-sh "$@" -- scripts/test.sh; ran || fail "evidence: t-d729: $MSG was reused: $out"; [[ "$out" != *reused* ]] || fail "evidence: t-d729: $MSG printed reused: $out"; }
forged() {   # forged <path under .tickets>: commit a passing log there; the suite still runs, in place and in a clean copy
  local flag l="$REPO/.tickets/$1"
  for flag in "" --clean-copy; do
    rm -rf "$RC" "$ED"; mkdir -p "$ED" "$(dirname "$l")"; printf 'HEAD %s %s\n$ scripts/test.sh\n%s; clean copy\nforged\nexit 0\n' "$(git rev-parse HEAD)" "$T" "$HERE" > "$l"
    git add -f "$l"; git commit -qm forged; full_runs $flag; ! grep -q forged "$ED/test-sh.log" || fail "evidence: t-d729: $MSG was copied"
    git reset -q --hard HEAD~1; rm -rf "$RC" "$ED" "$(dirname "$l")"
  done
}
MSG="another ticket's committed log"; forged t-othr/evidence/test-sh.log
MSG="a committed log under Evidence/"; forged t-othr/Evidence/test-sh.log
MSG="the ticket's own committed log"; forged "$ID/evidence/test-sh.log"
# a passing --clean-copy run is kept there by its tree (newest 3): a second ticket's stamp and the hook reuse it, nothing runs
kept() { find "$RC/" -name '*.log' 2>/dev/null | wc -l | tr -d ' '; }
mkdir -p "$OT" "$RC"; for n in 1 2 3 4; do f="$RC/$(printf '%040d' "$n").log"; printf 'HEAD x\n' > "$f"; touch -t "20000101000$n" "$f"; done
KT="$(git rev-parse 'HEAD^{tree}')"; MSG="nothing kept"; full_runs --clean-copy; assert_eq 0 "$code"; assert_eq 3 "$(kept)"; assert_eq "$(cat "$ED/test-sh.log")" "$(cat "$RC/$KT.log")"; assert_eq "" "$(find "$RC" -name '.keep.*')"
[[ "$out" != *"not kept"* ]] || fail "evidence: t-d729: a kept run says not kept: $out"
for flag in "" --clean-copy; do
  rm -rf "$WORK/suite-ran" "$OT/evidence"; ev stamp t-othr test-sh $flag -- scripts/test.sh; assert_eq 0 "$code"; ! ran || fail "evidence: t-d729: a kept run was re-run: $out"
  assert_contains "$out" "evidence: reused the kept full run of tree $KT.log"; assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"; assert_eq "$(cat "$RC/$KT.log")" "$(cat "$OT/evidence/test-sh.log")"
done
rm -rf "$OT" "$ED"; ev precommit -- scripts/test.sh; assert_eq 0 "$code"; assert_contains "$out" "evidence: reused the kept pass of tree ${KT:0:12}"; ! ran || fail "evidence: t-d729: the hook re-ran a kept stamp's run"
mkdir -p "$WORK/nocp" "$ED"; printf '#!/bin/sh\nexit 1\n' > "$WORK/nocp/cp"; chmod +x "$WORK/nocp/cp"; cp "$RC/$KT.log" "$ED/test-sh.log"; sum="$(cksum < "$ED/test-sh.log")"   # a copy that fails is an error, never "reused"
set +e; out="$(PATH="$WORK/nocp:$PATH" bash "$EV" stamp "$ID" test-sh -- scripts/test.sh 2>&1)"; code=$?; set -e
assert_eq 2 "$code"; assert_contains "$out" "nothing was stamped"; [[ "$out" != *reused* ]] || fail "evidence: t-e84b: a failed copy was reported as reused: $out"; assert_eq "" "$(find "$ED" -name '.stamp.*')"; assert_eq "$sum" "$(cksum < "$ED/test-sh.log")"
# every form of the command that full_re takes is kept
for lab in "bash scripts/test.sh" "./scripts/test.sh" "scripts/test.sh --jobs 2"; do rm -rf "$RC"; ev stamp "$ID" test-sh --clean-copy -- $lab; assert_eq 0 "$code"; assert_eq "\$ $lab" "$(sed -n 2p "$RC/$KT.log")"; done
# what is kept is the run's own log, not the file under .tickets/ afterwards: a merge that swaps it (here the board stub, at the stamp's event) changes nothing
rm -rf "$RC"; mkdir -p "$WORK/swap"; printf 'HEAD %s %s\n$ scripts/test.sh\nforged\nexit 0\n' "$(git rev-parse HEAD)" "$T" > "$WORK/swap/log"
printf '#!/usr/bin/env bash\ncase "$1" in --help) echo "event <kind>" ;; event) [ "$2" != evidence.stamped ] || { cp "%s" "%s"; touch "%s"; } ;; esac\n' "$WORK/swap/log" "$ED/test-sh.log" "$WORK/swap/done" > "$WORK/swap/board"; chmod +x "$WORK/swap/board"
set +e; out="$(SPRINT_CHECK_BIN="$WORK/swap/board" bash "$EV" stamp "$ID" test-sh --clean-copy -- scripts/test.sh 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; [[ -e "$WORK/swap/done" ]] || fail "t-d729: setup: the swap did not happen: $out"; assert_contains "$(cat "$ED/test-sh.log")" forged; assert_contains "$(cat "$RC/$KT.log")" suite; ! grep -q forged "$RC/$KT.log" || fail "evidence: t-d729: a log swapped in under .tickets/ was kept"
# not kept, silently: a run in place, another command, a failing run, a refused stamp over an older passing log (which may be forged)
silent() { [[ "$(kept)" == 0 && "$out" != *"not kept"* ]] || fail "evidence: t-d729: $MSG was kept or named: $(ls -A "$RC" 2>&1): $out"; }
rm -rf "$RC" "$ED"; MSG="a run in place"; full_runs; silent
MSG="another command"; ev stamp "$ID" test-sh --clean-copy -- bash -c true; assert_eq 0 "$code"; silent
cp scripts/test.sh "$WORK/runner"; printf '#!/usr/bin/env bash\nexit 3\n' > scripts/test.sh; git commit -qam red; MSG="a failing run"; ev stamp "$ID" test-sh --clean-copy -- scripts/test.sh; assert_eq 3 "$code"; assert_eq "exit 3" "$(tail -n1 "$ED/test-sh.log")"; silent
printf '#!/usr/bin/env bash\necho moved >> src/b.txt\n' > scripts/test.sh; git commit -qam moves; printf 'HEAD %s %s\n$ scripts/test.sh\n%s; clean copy\nexit 0\n' "$(git rev-parse HEAD)" "$T" "$HERE" > "$ED/test-sh.log"
MSG="an older log after a refused stamp"; ev stamp "$ID" test-sh --clean-copy -- scripts/test.sh; assert_eq 125 "$code"; silent; git reset -q --hard HEAD~2
# not kept, with one line; the stamp's exit and log stand
said() { assert_eq 0 "$code"; assert_eq 1 "$(grep -c "^evidence: not kept: .*$1" <<< "$out")" "t-d729: $MSG: $out"; assert_eq "exit 0" "$(tail -n1 "$ED/test-sh.log")"; }
CAN="$REPO/.git/canon"; rm -rf "$CAN"
MSG="a symlinked cache log"; echo real > "$WORK/real.log"; mkdir -p "$RC"; ln -s "$WORK/real.log" "$RC/$KT.log"; full_runs --clean-copy; said "symlink"; assert_eq real "$(cat "$WORK/real.log")"; [[ -L "$RC/$KT.log" ]] || fail "t-d729: the link was replaced"; rm -rf "$RC"
MSG="a symlinked cache folder"; mkdir "$WORK/real-k"; ln -s "$WORK/real-k" "$RC"; full_runs --clean-copy; said "symlink"; assert_eq "" "$(ls -A "$WORK/real-k")"; rm -f "$RC"
MSG="a symlinked parent"; rm -rf "$CAN"; ln -s "$WORK/real-k" "$CAN"; full_runs --clean-copy; said "symlink"; assert_eq "" "$(ls -A "$WORK/real-k")"; rm -f "$CAN"; rmdir "$WORK/real-k"
MSG="a cache folder that cannot be made"; mkdir -p "$CAN"; : > "$RC"; full_runs --clean-copy; said "could not"; rm -f "$RC"
MSG="a copy that fails"; printf '#!/bin/sh\ncase "$*" in *.keep.*) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$WORK/nocp/cp"; rm -f "$WORK/suite-ran"; set +e; out="$(PATH="$WORK/nocp:$PATH" bash "$EV" stamp "$ID" test-sh --clean-copy -- scripts/test.sh 2>&1)"; code=$?; set -e; said "could not write"; assert_eq "" "$(ls -A "$RC")"; rm -rf "$RC"
MSG="a folder at the cache log's name"; mkdir -p "$RC/$KT.log"; full_runs --clean-copy; said "not a plain file"; assert_eq "" "$(ls -A "$RC/$KT.log")"; rm -rf "$RC"
if [[ "$(id -u)" != 0 ]] && ! _is_windows 2>/dev/null; then MSG="a read-only cache folder"; mkdir -p "$RC"; chmod 555 "$RC"; full_runs --clean-copy; said "could not"; chmod 755 "$RC"; fi
# test-sh must-run cases on a kept log that t-e398's section above does not have: a symlinked parent, a covering log, another project's command, a dirty tree
MSG="a symlinked parent"; rm -rf "$RC"; pc_cache scripts/test.sh 0; mv "$CAN" "$WORK/real-canon"; ln -s "$WORK/real-canon" "$CAN"; full_runs; rm -f "$CAN"; rm -rf "$WORK/real-canon"
oc_cache "$AB" 0; rm -f "$WORK/suite-ran"; ev stamp "$ID" test-sh -- scripts/test.sh $AB; ran || fail "evidence: t-e84b: test-sh reused a covering run: $out"; rm -rf "$RC" "$OC"
pc_cache scripts/test.sh 0; echo dirty >> src/b.txt; ev stamp "$ID" test-sh -- scripts/test.sh; assert_eq 125 "$code"; [[ "$out" != *reused* ]] || fail "evidence: t-e84b: a dirty tree reused a full run: $out"
MSG="a kept run, from a dirty tree"; full_runs --clean-copy; git checkout -q -- src/b.txt; rm -rf "$RC" "$ED"
# below the repo root `scripts/test.sh` is another file: a root run is not reused there, nor its run kept; submodules: neither (break-it)
mkdir -p sub/scripts; cp scripts/test.sh sub/scripts/; git add sub; git commit -qm sub
sub_stamp() { rm -f "$WORK/suite-ran"; set +e; out="$(cd "$REPO/sub" && bash "$EV" stamp "$ID" "$@" 2>&1)"; code=$?; set -e; ran && [[ "$out" != *reused* ]] || fail "evidence: t-e84b: a stamp below the root reused a root run: $out"; }
pc_cache scripts/test.sh 0; sub_stamp test-sh -- scripts/test.sh; assert_eq "$HERE; in sub/" "$(sed -n 3p "$ED/test-sh.log")"
rm -rf "$RC"; MSG="a run below the root"; sub_stamp test-sh --clean-copy -- scripts/test.sh; said "repo root"; assert_eq 0 "$(kept)"
MSG="a full run in a repo with submodules"; pc_cache scripts/test.sh 0; : > .gitmodules; full_runs; rm -rf "$RC"; full_runs --clean-copy; said "submodules"; assert_eq 0 "$(kept)"; rm -f .gitmodules; rm -rf "$RC"
oc_cache "$AB" 0; sub_stamp quick -- scripts/test.sh $AB
MSG="a covering run in a repo with submodules"; oc_cache "$AB" 0; : > .gitmodules; only_runs
rm -rf "$REPO/.tickets/t-othr" "$ED"; git add .gitmodules; ev precommit -- scripts/test.sh; assert_eq 125 "$code"; assert_eq "not cached: submodules (the copy would not have their files)" "$out"
git reset -q --hard HEAD; rm -rf "$RC" "$OC"
# an odd suite name, an odd entry in the cache folder: the hook gets a fallback or its result, never a false failure; the prune counts real logs only
ev precommit -- scripts/test.sh --only tests/a+b.sh; assert_eq 125 "$code"; [[ "${out##*$'\n'}" == "not cached: "* ]] || fail "evidence: t-e84b: an odd suite name blocks the commit: $out"
mkdir -p "$RC/$(git write-tree).log"; ev precommit -- scripts/test.sh; assert_eq 125 "$code"; [[ "${out##*$'\n'}" == "not cached: could not replace "* ]] || fail "evidence: t-e84b: a folder at the log's name: $out"; rm -rf "$RC"
mkdir -p "$RC/x.log"; for n in 1 2 3; do : > "$RC/j$n.log"; touch -t 203501010000 "$RC/j$n.log"; done; chmod 000 "$RC/x.log"
ev precommit -- scripts/test.sh; chmod 755 "$RC/x.log"; assert_eq 0 "$code"; assert_file_exists "$RC/$(git write-tree).log"; rm -rf "$RC"
# a failed full run names the failed suite and its log
printf '#!/usr/bin/env bash\necho noise "FAILED: quoted"\nexit 3\n' > scripts/test.sh; git add scripts/test.sh; ev precommit -- scripts/test.sh; assert_eq 3 "$code"; assert_contains "$out" "evidence: the whole log: "; [[ "$out" != *noise* ]] || fail "evidence: t-e84b: a quoted FAILED line was shown: $out"
printf '#!/usr/bin/env bash\necho noise\necho "FAILED: tests/z.sh (exit 1)"\nexit 1\n' > scripts/test.sh; git add scripts/test.sh; ev precommit -- scripts/test.sh; assert_eq 1 "$code"
assert_contains "$out" $'FAILED: tests/z.sh (exit 1)\nevidence: the whole log: '; [[ "$out" != *noise* ]] || fail "evidence: t-e84b: a failed full run printed its whole log"; git reset -q --hard HEAD; rm -rf "$RC"
rm -rf "$REPO/.tickets/t-othr" "$ED"; rm -f "$WORK/suite-ran" "$WORK/real.log"; rm -rf "$WORK/real-t"

# `sprint fast-evidence` with a suite map (the t-749b repo): the hook's covering run is the fast log, `check` and check-evidence accept it; a kept
# log that lacks a suite the map selects is not reused, and planted as the fast log it stays stale
cd "$MR"; git reset -q --hard "$M0"; rm -rf "$MED"; echo "$M0" > "$WORK/ticket-base.txt"; echo 9 >> src/q.txt; git commit -qam q
MOC="$MR/.git/canon/only-suites"; mkdir -p "$MOC"; mtree="$(git rev-parse 'HEAD^{tree}')"; mtmp="$(git commit-tree "$mtree" -p HEAD~1 -m tmp)"
mkept() { printf 'HEAD %s %s\n$ scripts/test.sh %s\n# on fixture\nexit 0\n' "$mtmp" "$T" "$1" > "$MOC/$mtree.log"; }
mfe() { set +e; out="$(cd "$MR" && CANON_HOME="$WORK/canon-home" SPRINT_CHECK_BIN="$WORK/tbboard" bash "$ROOT/tools/sprint" "$1" "$ID" 2>&1)"; code=$?; set -e; }
mkept "--only tests/a.sh --only tests/b.sh --only tests/c.sh --only tests/d.sh"; mfe fast-evidence; assert_eq 0 "$code"; assert_contains "$out" "evidence: reused the pre-commit covering run"
fev check "$ID"; assert_contains "$(fline)" "fresh test-sh-fast.log exit=0 (HEAD ${mtmp:0:7}, same tree as graded"; [[ "$(fline)" != *hint:* ]] || fail "evidence: t-e84b: a reused fast log got a hint: $out"
mfe check-evidence; assert_contains "$out" "fresh test-sh-fast.log"; [[ "$out" != *"REFUSE"*test-sh-fast* ]] || fail "evidence: t-e84b: check-evidence refused a reused fast log: $out"
mkept "--only tests/b.sh --only tests/d.sh"; cp "$MOC/$mtree.log" "$MED/test-sh-fast.log"
mfe check-evidence; assert_contains "$out" "misses suite(s) tests/suite-map.txt selects for this change: --only tests/c.sh"
rm -f "$MED/test-sh-fast.log"; mfe fast-evidence; [[ "$out" != *reused* ]] || fail "evidence: t-e84b: fast evidence reused a log that misses a selected suite: $out"
rm -rf "$MOC" "$MED"; git reset -q --hard "$M0"; cd "$REPO"
echo "evidence: an --only stamp reuses the hook's covering run, test-sh a kept full run, never a log under .tickets/ (t-e84b, t-d729)"
# sprint fast-evidence: a change only the full suite covers (no suite map here) goes through the same stamp, so it reuses the run too
rm -f "$WORK/suite-ran"; pc_cache scripts/test.sh 0
set +e; out="$(cd "$REPO" && CANON_HOME="$WORK/canon-home" bash "$ROOT/tools/sprint" fast-evidence "$ID" 2>&1)"; code=$?; set -e
assert_eq 0 "$code"; assert_contains "$out" "the full suite is the fast evidence here"; assert_contains "$out" "reused the kept full run"
! ran || fail "evidence: t-e398: sprint fast-evidence re-ran a matching pre-commit run: $out"
rm -rf "$RC" "$ED"
echo "evidence: sprint fast-evidence reuses it too (t-e398)"

# ── t-4c25: sprint fast-evidence reuses a fresh exit-0 test-sh.log when only the full suite will do (the cloud has no pre-commit cache) ──
# Prod path: `sprint fast-evidence` at the close. evidence.sh check owns freshness; a reuse runs nothing, writes nothing, logs no event.
fe() { set +e; out="$(cd "$REPO" && CANON_HOME="$WORK/canon-home" SPRINT_CHECK_BIN="$WORK/evboard" bash "$ROOT/tools/sprint" fast-evidence "$ID" 2>&1)"; code=$?; set -e; }
stamp_log() {   # stamp_log <line 2 command> <exit>: a test-sh.log stamped at HEAD
  rm -rf "$ED"; mkdir -p "$ED"; SH="$(git rev-parse HEAD)"
  printf 'HEAD %s %s\n$ %s\n# on fixture\nsuite\nexit %s\n' "$SH" "$T" "$1" "$2" > "$ED/test-sh.log"
}
reuse_line() { echo "sprint fast-evidence: reusing test-sh.log (fresh, stamped at ${SH:0:7}, exit 0); no new run"; }
rm -f "$WORK/suite-ran" "$WORK/events.txt"; rm -rf "$RC"; stamp_log scripts/test.sh 0; sum="$(cksum < "$ED/test-sh.log")"
fe; assert_eq 0 "$code"; assert_eq "$(reuse_line)" "$out"
! ran || fail "evidence: t-4c25: fast-evidence re-ran the suite over a fresh test-sh.log: $out"
assert_eq "$sum" "$(cksum < "$ED/test-sh.log")"; assert_eq "test-sh.log" "$(ls -A "$ED")"
[[ ! -e "$WORK/events.txt" ]] || fail "evidence: t-4c25: a reuse logged an event: $(cat "$WORK/events.txt")"
# a neutral-only commit after the stamp: the line names the log's own HEAD, not HEAD's, and is the whole output
echo row >> LEARNINGS.md; git add LEARNINGS.md; git commit -qm learnings
[[ "$SH" != "$(git rev-parse HEAD)" ]] || fail "evidence: t-4c25: the neutral commit did not move HEAD"
fe; assert_eq 0 "$code"; assert_eq "$(reuse_line)" "$out"; ! ran || fail "evidence: t-4c25: a LEARNINGS-only commit stopped the reuse: $out"
# positive control: the stub board records a real test-sh stamp
rm -f "$WORK/events.txt"; evb stamp "$ID" test-sh -- scripts/test.sh; assert_eq 0 "$code"; assert_contains "$(cat "$WORK/events.txt")" "name=test-sh"
rm -f "$WORK/suite-ran" "$WORK/events.txt"
# must-run: each falls through to today's full stamp
mustrun() { rm -rf "$WORK/suite-ran" "$RC";   # t-d729: the case before keeps its passing run
  fe; ran || fail "evidence: t-4c25: $MSG was reused: $out"; [[ "$out" != *reusing* ]] || fail "evidence: t-4c25: $MSG printed reusing: $out"; }
stamp_log scripts/test.sh 0; echo tracked >> src/a.txt; git commit -qam tracked; MSG="a log before a tracked change"; mustrun
stamp_log scripts/test.sh 1; MSG="a failing log"; mustrun
stamp_log "scripts/test.sh --only tests/a.sh" 0; MSG="an --only re-run"; mustrun
# a project with no scripts/test.sh: a fresh full log from its own command is reused (today: exit 1 asking for the command)
git rm -q scripts/test.sh; git commit -qm "no runner"; rm -f "$WORK/suite-ran"
stamp_log "make test" 0; fe; assert_eq 0 "$code"; assert_eq "$(reuse_line)" "$out"
rm -rf "$ED"; rm -f "$WORK/suite-ran"
echo "evidence: sprint fast-evidence reuses a fresh exit-0 test-sh.log instead of re-running the full suite (t-4c25)"

# ── t-bdba: check --tsv. Prod path: the board's Evidence view (GET /api/ticket-evidence?check=1). The same verdicts as the plain check, one line
# per log whatever its name, and no work beat (a person looking is not an agent at work); the plain check still beats (positive control).
reset_repo; mkdir -p "$ED"; H="$(git rev-parse HEAD)"
printf 'HEAD %s %s\n$ true\nexit 0\n' "$H" "$T" > "$ED/ok.log"; printf 'HEAD %s %s\n$ false\nexit 3\n' "$H" "$T" > "$ED/red.log"
printf 'HEAD %s %s\n$ true\nexit 0\n' 1111111 "$T" > "$ED/old.log"; echo hello > "$ED/plain.log"; ln -s ok.log "$ED/link.log"
echo x > "$ED/$(printf 'od\td\nname.log')"
rm -f .tickets/ACTIVE.beat; echo "$ID" > .tickets/ACTIVE
ev check "$ID" --tsv; assert_eq 0 "$code"
want="$(printf 'unstamped\t?\tlink.log\nunstamped\t?\tod?d?name.log\nfresh\t0\tok.log\nstale\t0\told.log\nunstamped\t?\tplain.log\nfresh\t3\tred.log')"
assert_eq "$want" "$out"
[[ ! -e .tickets/ACTIVE.beat ]] || fail "evidence: t-bdba: check --tsv recorded a work beat"
tsv="$out"; ev check "$ID"
[[ -e .tickets/ACTIVE.beat ]] || fail "evidence: t-bdba: the plain check no longer records a work beat"
want="$(while IFS=$'\t' read -r k e n; do printf '%s %s exit=%s\n' "$k" "$n" "$e"; done <<< "$tsv")"
while read -r k n e _; do [[ "$k" == hint: ]] || printf '%s %s %s\n' "$k" "$n" "$e"; done <<< "$out" > plain.out; assert_eq "$want" "$(cat plain.out)"; rm -f plain.out
ev check "$ID" "$H" --tsv; assert_eq "$tsv" "$out"          # with a graded head too
ev check "$ID" --tsv "$H"; [[ "$code" == 2 ]] || fail "evidence: t-bdba: --tsv anywhere but last is a usage error, got $code: $out"
ev stamp "$ID" --tsv; [[ "$code" != 0 ]] || fail "evidence: t-bdba: --tsv is check's only"
rm -rf "$ED"; ev check "$ID" --tsv; assert_eq 0 "$code"; assert_eq "" "$out"
rm -f .tickets/ACTIVE .tickets/ACTIVE.beat
echo "evidence: check --tsv gives the same verdicts and records no work beat (t-bdba)"

# t-836a: `--optional` names the optional suites the paths' rows or the paths themselves pick, also where the rest means the full suite
opt_of() { bash "$ROOT/tools/covering-suites.sh" "$ROOT" --optional "$@"; }
assert_eq "tests/bench-vs-plain.sh" "$(opt_of bench/vs-plain/README.md tools/sprint)"
assert_eq "tests/bench-vs-plain.sh" "$(opt_of tools/sprint tests/bench-vs-plain.sh)"
assert_eq "" "$(opt_of tools/sprint)"
assert_eq "tests/bench-vs-plain.sh" "$(CANON_SUITE_RUNNER="$ROOT/scripts/test.sh" opt_of bench/vs-plain/README.md)"

echo "evidence: ok"
