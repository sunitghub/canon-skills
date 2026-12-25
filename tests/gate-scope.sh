#!/usr/bin/env bash
# gate-scope (t-b7df): a close gate's scratch scope is made by gate-snapshot.sh pre, and while it is live the commands that act on
# registered projects (canon update, skills.sh add/refresh/..., canon uninstall) refuse a real HOME/CANON_HOME. Live trigger: a reviewer's
# `canon update` once re-linked the user's registered projects (2026-10-09). Also protects: a crashed gate (no post) must not block the
# user's own update forever (staleness), and `post` must end the scope.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

TOOL="$ROOT/tools/gate-snapshot.sh"
proj="$(make_project)"; scratch="$(mktemp -d)"
trap 'rm -rf "$proj" "$scratch"' EXIT
export CANON_GATE_SCOPE_DIR="$scratch/registry"   # this test never registers a scope the rest of the suite could see
cd "$proj"; git config user.email t@example.com; git config user.name test
echo a > a.txt; git add -A >/dev/null; git commit -qm base
snap="$scratch/snap"
realhome="$scratch/realhome"; mkdir -p "$realhome/.canon"   # stands in for the user's real home and canon home
reg="$CANON_GATE_SCOPE_DIR"
CANON="$ROOT/tools/canon"
real_env() { HOME="$realhome" CANON_HOME="$realhome/.canon" "$@"; }   # the dispatcher runs in the user's real environment (t-9fb1: pre records it)
guard() { bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" >/dev/null 2>&1; }

# no scope registered: nothing is refused
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" bash -c 'source "$1"; gate_scope_guard "canon update"' _ "$ROOT/tools/gate-scope-lib.sh" 2>&1)" || fail "guard must pass with no gate scope"

real_env "$TOOL" pre "$snap" > "$scratch/pre.out"
scope="$(sed -n 's/^CANON_HOME=\(.*\)\/canon$/\1/p' "$snap.scope")"
[[ -n "$scope" && -d "$scope/home" && -d "$scope/canon" ]] || fail "pre must create and report a scratch scope: $(cat "$scratch/pre.out")"
assert_contains "$(cat "$snap.scope")" "TMPDIR=$scope/tmp"   # what a pi gate is launched with (env $(cat snap.scope) pi -p …)

# the real-path canon update is rejected, and says why and when it clears (a concurrent run of the user's own gets this message)
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" run_fail "$CANON" update)"
assert_contains "$out" "refused"
# t-11e6: one line and one, naming the gate's start and project; the internals are for CANON_DEBUG=1 only
assert_contains "$out" "canon update: refused — a canon close gate (reviewer/evaluator) started at "
assert_contains "$out" " in $(basename "$proj") is still registered."
assert_contains "$out" "Run it again when it finishes. No gate running there? Clear it now: canon gate-scope clear; otherwise it clears by "
[[ "$(printf '%s\n' "$out" | grep -c .)" -le 2 ]] || fail "the default refusal must be at most two lines: $out"
[[ "$out" != *REAL\ home* && "$out" != *t-b7df* && "$out" != *"$scope"* && "$out" != *gate-snapshot.sh* ]] || fail "the default refusal must not carry the internals: $out"
started="$(printf '%s' "$out" | sed -n 's/.*started at \([0-2][0-9]\):[0-5][0-9] in .*/\1/p')"; clears="$(printf '%s' "$out" | sed -n 's/.*clears by \([0-2][0-9]\):[0-5][0-9]\..*/\1/p')"
gap=$(( (10#$clears - 10#$started + 24) % 24 ))   # the TTL is two hours; a daylight-saving change on the day shifts the local clock by one
[[ -n "$started" && -n "$clears" && $gap -ge 1 && $gap -le 3 ]] || fail "start and clears-by are HH:MM, about two hours (the TTL) apart: $out"
dbg="$(HOME="$realhome" CANON_HOME="$realhome/.canon" CANON_DEBUG=1 run_fail "$CANON" update)"
assert_contains "$dbg" "clears when the gate ends"; assert_contains "$dbg" "scope: $scope"
assert_contains "$dbg" "REAL home and canon home"; assert_contains "$dbg" "a scratch HOME and CANON_HOME"   # t-9fb1: with CANON_DEBUG the message still says what is blocked and what is fine
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" run_fail "$ROOT/tools/skills.sh" refresh)"
assert_contains "$out" "refused"
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" run_fail "$ROOT/tools/skills.sh" git-setup "$realhome")"; assert_contains "$out" "skills.sh git-setup"   # t-a88d
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" run_fail "$ROOT/tools/canon-uninstall.sh" --yes)"
assert_contains "$out" "refused"
# a half-pinned gate (CANON_HOME in the scope, HOME real) is still refused; fully pinned goes through
HOME="$realhome" CANON_HOME="$scope/canon" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>/dev/null && fail "HOME outside the scope must be refused"
HOME="$scope/home" CANON_HOME="$scope/canon" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" || fail "a pinned run must pass"
# read-only commands are untouched
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" "$ROOT/tools/skills.sh" list 2>&1 || true)"
[[ "$out" != *refused* ]] || fail "skills.sh list must not be guarded: $out"

# t-9fb1: only the REAL home and canon home are refused; any other HOME/CANON_HOME (a test's scratch dirs, as every canon suite pins) goes through while
# another project's gate is live: the stamps that failed on canon-site's gate
sh_="$scratch/sh"; mkdir -p "$sh_/home/.canon" "$sh_/canon"
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard || fail "a scratch HOME and CANON_HOME must pass while a gate is live"
HOME="$sh_/home" env -u CANON_HOME bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" >/dev/null 2>&1 || fail "a scratch HOME with CANON_HOME unset (-> HOME/.canon) must pass"
HOME="$sh_/home" CANON_HOME="$realhome/.canon" guard && fail "the real CANON_HOME with a scratch HOME must be refused"
HOME="$realhome" CANON_HOME="$sh_/canon" guard && fail "the real HOME with a scratch CANON_HOME must be refused"
ln -s "$realhome" "$scratch/linkhome"
HOME="$scratch/linkhome" CANON_HOME="$scratch/linkhome/.canon" guard && fail "a symlink to the real home is the real home"
HOME="$realhome/" CANON_HOME="$realhome/.canon/" guard && fail "a trailing slash must not hide the real home"
HOME="$scratch/realhome/../realhome" CANON_HOME="$scratch/realhome/../realhome/.canon" guard && fail "a .. spelling must not hide the real home"
(cd "$realhome" && HOME=. CANON_HOME=./.canon guard) && fail "a relative HOME that is the real home must be refused"
HOME="" CANON_HOME="" guard && fail "an empty HOME must be refused (fail closed)"
# a spelling that differs only in case reaches the same folder on a case-insensitive disk (macOS): identity, not text, decides
up="$(printf '%s' "$realhome" | tr 'a-z' 'A-Z')"
if [[ "$up" != "$realhome" && -d "$up" ]]; then HOME="$up" CANON_HOME="$up/.canon" guard && fail "a case spelling of the real home is the real home"; fi
# a path that does not exist yet but resolves to the real home as text is refused: a later mkdir -p would make the folder and the same spelling is the real home
HOME="$realhome/no-such-dir/.." CANON_HOME="$sh_/canon" guard && fail "a nonexistent .. spelling of the real home must be refused"
HOME="$sh_/home" CANON_HOME="$realhome/.canon/no-such-dir/.." guard && fail "a nonexistent .. spelling of the real canon home must be refused"
HOME="$realhome//./x/.." CANON_HOME="$sh_/canon" guard && fail "//, . and .. spellings of the real home must be refused"
(cd "$realhome" && HOME="no-such-dir/.." CANON_HOME="$sh_/canon" guard) && fail "a relative nonexistent .. spelling of the real home must be refused"
HOME="$realhome/a/b/c/../../.." CANON_HOME="$sh_/canon" guard && fail "several nonexistent components then .. back to the real home must be refused"
HOME="$sh_/home" CANON_HOME="$realhome/.canon/a/b/../.." guard && fail "several nonexistent components then .. back to the real canon home must be refused"
# a symlink into a folder INSIDE the real home, then a missing folder, then ..: the kernel follows the link before it pops .., so this is the real home
mkdir -p "$realhome/sub" "$realhome/.canon/sub"; ln -s "$realhome/sub" "$scratch/link2"; ln -s "$realhome/.canon/sub" "$scratch/link3"
HOME="$scratch/link2/nx/../.." CANON_HOME="$sh_/canon" guard && fail "a symlinked prefix, a missing folder and .. that lead to the real home must be refused"
HOME="$sh_/home" CANON_HOME="$scratch/link3/nx/../.." guard && fail "the same through a symlink into the real canon home must be refused"
HOME="$scratch/link2/.." CANON_HOME="$sh_/canon" guard && fail "a symlink into the real home then .. (no missing folder) is the real home and must be refused"
HOME="$scratch/link2/../.." CANON_HOME="$sh_/canon" guard || fail "the folder that holds the real home is not the real home and must pass"
HOME="$scratch/link2" CANON_HOME="$sh_/canon" guard || fail "a symlink to a folder inside the real home is not the real home and must pass"
# a path with a newline cannot be walked (read stops at the line end): refused, and the kernel does treat "$R/x<NL>/.." as R once x<NL> exists
nl=$'x\n'
HOME="$realhome/$nl/.." CANON_HOME="$sh_/canon" guard && fail "a HOME with a newline in a component must be refused"
HOME="$sh_/home" CANON_HOME="$realhome/.canon/$nl/.." guard && fail "a CANON_HOME with a newline in a component must be refused"
# a newline in the CURRENT directory's path with a relative CANON_HOME or HOME that has a missing folder and ..: the walk must not split on lines (eval run 2)
mkdir -p "$realhome/sub"; ln -sfn "$realhome/sub" "$scratch/a"$'\n'"b"
(cd "$scratch/a"$'\n'"b" && HOME="$sh_/home" CANON_HOME="nx/../../.canon" guard) && fail "a relative CANON_HOME that leads to the real canon home from a newline-named cwd must be refused"
(cd "$scratch/a"$'\n'"b" && HOME="nx/../.." CANON_HOME="$sh_/canon" guard) && fail "a relative HOME that leads to the real home from a newline-named cwd must be refused"
mkdir -p "$realhome/d"$'\n'"x"; (cd "$realhome/d"$'\n'"x" && HOME="$sh_/home" CANON_HOME="../.canon/nx/.." guard) && fail "a relative CANON_HOME from a real cwd with a newline in its name must be refused"
# a scratch path that does not exist yet and does not lead to the real home is fine
HOME="$sh_/deep/a/b/c" CANON_HOME="$sh_/deep/a/b/c/.canon" guard || fail "a deep nonexistent scratch path must pass"
HOME="$realhome/a/b/c" CANON_HOME="$realhome/a/b/c/.canon" guard || fail "a (nonexistent) folder INSIDE the real home is not the real home and must pass"
HOME="/" CANON_HOME="/no-such-canon-root" guard || fail "the filesystem root is not the real home"
HOME="$sh_/not-made-yet" CANON_HOME="$sh_/not-made-yet/.canon" guard || fail "a nonexistent scratch HOME elsewhere must pass"
out="$(HOME="$sh_/home" CANON_HOME="$sh_/canon" "$ROOT/tools/skills.sh" remove no-such-skill 2>&1 || true)"
[[ "$out" != *"close gate"* ]] || fail "skills.sh with a scratch HOME was refused by the gate scope: $out"
# a record from an older version (no home=/canon= lines) keeps the old rule: refuse unless both are inside the scope
f="$(ls "$reg"/*)"; cp "$f" "$scratch/rec.keep"; sed -i.bak '/^home=/d;/^canon=/d' "$f"; rm -f "$f.bak"
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard && fail "an old-format record must keep the old rule (scratch outside the scope is refused)"
HOME="$scope/home" CANON_HOME="$scope/canon" guard || fail "an old-format record must let the gate's own scope through"
# the old rule needs BOTH inside the scope: one inside and one outside is refused
HOME="$scope/home" CANON_HOME="$sh_/canon" guard && fail "old rule: HOME in the scope but CANON_HOME outside must be refused"
HOME="$sh_/home" CANON_HOME="$scope/canon" guard && fail "old rule: CANON_HOME in the scope but HOME outside must be refused"
# a record naming only one of home= / canon= is not a new-format record: the old rule applies too
cp "$scratch/rec.keep" "$f"; sed -i.bak '/^canon=/d' "$f"; rm -f "$f.bak"
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard && fail "a record with only home= must keep the old rule"
cp "$scratch/rec.keep" "$f"; sed -i.bak '/^home=/d' "$f"; rm -f "$f.bak"
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard && fail "a record with only canon= must keep the old rule"
# the old-rule refusal says so (it must not tell the user a scratch HOME is fine when it is not), for an old record and for a partial one
out="$(HOME="$sh_/home" CANON_HOME="$sh_/canon" CANON_DEBUG=1 bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>&1 || true)"
assert_contains "$out" "made by an older canon"; [[ "$out" != *"are fine"* ]] || fail "the old-rule refusal must not say a scratch HOME is fine: $out"
cp "$scratch/rec.keep" "$f"; sed -i.bak '/^canon=/d' "$f"; rm -f "$f.bak"
out="$(HOME="$sh_/home" CANON_HOME="$sh_/canon" CANON_DEBUG=1 bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>&1 || true)"
assert_contains "$out" "made by an older canon"
# t-11e6: a record from an older canon has no project (and no start worth naming): the line falls back to "is running"
cp "$scratch/rec.keep" "$f"; sed -i.bak '/^project=/d' "$f"; rm -f "$f.bak"
out="$(HOME="$realhome" CANON_HOME="$realhome/.canon" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>&1 || true)"
assert_contains "$out" "x: refused — a canon close gate (reviewer/evaluator) is running."
[[ "$out" != *"started at"* ]] || fail "a record without a project must not claim a start: $out"
assert_contains "$out" "clears by "
cp "$scratch/rec.keep" "$f"
grep -qx "project=$(basename "$proj")" "$f" || fail "pre did not record the project the gate runs in: $(cat "$f")"
grep -q "^home=$(cd -P "$realhome" && pwd -P)\$" "$f" && grep -q "^canon=$(cd -P "$realhome/.canon" && pwd -P)\$" "$f" || fail "pre did not record the real home and canon home: $(cat "$f")"

# the pi launch environment (scope CANON_HOME + TMPDIR, real HOME) and a bare TMPDIR change are still refused (reviewer t-b7df: the registry must not hide behind TMPDIR)
# shellcheck disable=SC2046  # the .scope file holds KEY=VALUE words for env: split on purpose
(env $(cat "$snap.scope") HOME="$realhome" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>/dev/null) && fail "pi env with a real HOME must be refused"
(HOME="$realhome" CANON_HOME="$realhome/.canon" TMPDIR="$scratch/other" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>/dev/null) && fail "a changed TMPDIR must not hide the scope"

# post ends the scope
"$TOOL" post "$snap" >/dev/null
[[ ! -e "$snap.scope" ]] || fail "post must remove the gate's .scope file"   # t-f7e6: that removal is now behind the worktree link check
[[ ! -d "$scope" && ! -e "$snap.scope" ]] || fail "post must delete the scratch scope"
HOME="$realhome" CANON_HOME="$realhome/.canon" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" || fail "after post the real path must pass"

# a second gate with its own stand-in real home. (1) A real canon home that does not exist when pre runs is recorded as it will be, so a symlinked spelling of it is
# refused. (2) A Unicode-form spelling of the real home plus a missing folder plus .. leads to the same folder (APFS treats NFC and NFD as one name): refused.
rh3="$scratch/rh3"; mkdir -p "$rh3"; HOME="$rh3" CANON_HOME="$rh3/.canon" "$TOOL" pre "$scratch/snap3" >/dev/null
ln -s "$rh3" "$scratch/lnk3"
HOME="$sh_/home" CANON_HOME="$scratch/lnk3/.canon" guard && fail "a symlinked spelling of a real canon home that did not exist at pre time must be refused"
HOME="$sh_/home" CANON_HOME="$rh3/.canon" guard && fail "a real canon home that did not exist at pre time must be refused"
"$TOOL" post "$scratch/snap3" >/dev/null
nfc="$(printf 'r\303\251al')"; nfd="$(printf 're\314\201al')"; mkdir -p "$scratch/$nfc/.canon"
if [[ -d "$scratch/$nfd" ]]; then
  HOME="$scratch/$nfc" CANON_HOME="$scratch/$nfc/.canon" "$TOOL" pre "$scratch/snap4" >/dev/null
  HOME="$scratch/$nfd/nx/.." CANON_HOME="$sh_/canon" guard && fail "an NFD spelling of the real home plus a missing folder and .. must be refused"
  HOME="$sh_/home" CANON_HOME="$scratch/$nfd/.canon/nx/.." guard && fail "an NFD spelling of the real canon home plus a missing folder and .. must be refused"
  "$TOOL" post "$scratch/snap4" >/dev/null
fi

# a real home whose own name has a newline cannot live in the line-based record: pre writes no home=/canon= lines, so the old rule applies and a scratch HOME outside the scope is refused (fail closed)
nlh="$scratch/nlhome"$'\n'"x"; mkdir -p "$nlh/.canon"; HOME="$nlh" CANON_HOME="$nlh/.canon" "$TOOL" pre "$scratch/snap5" >/dev/null
rec5="$(cat "$reg"/*)"; [[ "$rec5" != *$'\nhome='* ]] || fail "a newline in the real home must not be written as home="
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard && fail "with no home=/canon= (a newline in the real home) the old rule applies: a scratch HOME outside the scope is refused"
"$TOOL" post "$scratch/snap5" >/dev/null

# eval run 3: a component that ENDS in a newline must not lose it (a command substitution strips it, so "h<NL>/inner" was recorded as "h/inner", a folder that is not there).
# (1) a real home under such a component, reached through a symlink: the symlink spelling is refused; (2) a real home that itself ends in a newline: fail closed (old rule);
# (3) the caller side: a symlink inside such a folder to the real home, then a missing folder and ..
rh6="$scratch/h6"$'\n'; mkdir -p "$rh6/inner/.canon"; ln -s "$rh6/inner" "$scratch/lnk6"
HOME="$rh6/inner" CANON_HOME="$rh6/inner/.canon" "$TOOL" pre "$scratch/snap6" >/dev/null
HOME="$scratch/lnk6" CANON_HOME="$sh_/canon" guard && fail "a symlink to a real home under a component that ends in a newline must be refused"
HOME="$sh_/home" CANON_HOME="$scratch/lnk6/.canon" guard && fail "a symlink to a real canon home under a component that ends in a newline must be refused"
"$TOOL" post "$scratch/snap6" >/dev/null
rh7="$scratch/h7"$'\n'; mkdir -p "$rh7/.canon"; HOME="$rh7" CANON_HOME="$rh7/.canon" "$TOOL" pre "$scratch/snap7" >/dev/null
[[ "$(cat "$reg"/*)" != *$'\nhome='* ]] || fail "a real home that ends in a newline must not be written as home="
HOME="$sh_/home" CANON_HOME="$sh_/canon" guard && fail "a real home that ends in a newline falls back to the old rule: a scratch HOME outside the scope is refused"
"$TOOL" post "$scratch/snap7" >/dev/null
rh8="$scratch/h8"; mkdir -p "$rh8/.canon" "$scratch/q8"$'\n'; ln -s "$rh8" "$scratch/q8"$'\n'"/to"; HOME="$rh8" CANON_HOME="$rh8/.canon" "$TOOL" pre "$scratch/snap8" >/dev/null
HOME="$scratch/q8"$'\n'"/to/nx/.." CANON_HOME="$sh_/canon" guard && fail "a symlink to the real home inside a folder that ends in a newline, then a missing folder and .., must be refused"
"$TOOL" post "$scratch/snap8" >/dev/null

# a gate that crashed before post: the scope goes stale by age, and by its scratch dir being gone
g() { HOME="$realhome" CANON_HOME="$realhome/.canon" "$@" bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>/dev/null; }
real_env "$TOOL" pre "$snap" >/dev/null
real_env env CANON_GATE_SCOPE_TTL=3600 bash -c 'source "$1"; gate_scope_guard x' _ "$ROOT/tools/gate-scope-lib.sh" 2>/dev/null && fail "a fresh scope must still block"
f="$(ls "$reg"/*)"; sed -i.bak "s/^created=.*/created=$(( $(date +%s) - 7300 ))/" "$f"; rm -f "$f.bak"
g env || fail "a scope older than the TTL (default 2h) must be stale, not block forever"
[[ ! -e "$f" ]] || fail "a stale record must be cleaned up"
real_env "$TOOL" pre "$snap" >/dev/null; f="$(ls "$reg"/*)"; rm -rf "$(sed -n 's/^dir=//p' "$f")"
g env || fail "a scope whose scratch dir is gone must be stale"

# t-b775 (VM 2026-11-19: two sessions closed without post; canon update and skills add refused for 2 h each): a record names its snapshot
# (snap=, its last line), and once that ticket is closed or its folder is gone the scope is stale. Protects canon update / skills.sh /
# uninstall after a close, and canon gate-scope clear as the way out of any record (older ones included).
td="$scratch/proj/.tickets/t-ab12"; mkdir -p "$td"
mkreg() { real_env bash -c 'source "$1"; gate_scope_create "$2" >/dev/null' _ "$ROOT/tools/gate-scope-lib.sh" "$1"; }   # what gate-snapshot.sh pre registers
printf -- '---\nid: t-ab12\nstatus: in_progress\n---\n# x\n' > "$td/ticket.md"
mkreg "$td/gate-snapshot.txt"; f="$(ls "$reg"/*)"
[[ "$(tail -1 "$f")" == "snap=$(cd "$td" && pwd -P)/gate-snapshot.txt" ]] || fail "snap= must be the record's last line, the absolute snapshot path: $(cat "$f")"
g env && fail "an open ticket's scope must still block"
out="$(real_env run_fail "$CANON" update)"; assert_contains "$out" "No gate running there? Clear it now: canon gate-scope clear; otherwise it clears by "
sed -i.bak 's/^status: in_progress$/status: closed/' "$td/ticket.md"; rm -f "$td/ticket.md.bak"; sdir="$(sed -n 's/^dir=//p' "$f")"
g env || fail "a closed ticket's scope must be stale"
[[ ! -e "$f" && ! -e "$sdir" ]] || fail "the closed ticket's record and scratch dir must be removed"
printf -- '---\r\nid: t-ab12\r\nstatus: closed\r\n---\r\n# x\r\n' > "$td/ticket.md"; mkreg "$td/gate-snapshot.txt"
g env || fail "a CRLF ticket.md that reads closed must be stale"
printf -- '---\nid: t-ab12\nstatus: in_progress\n---\n# x\n' > "$td/ticket.md"; mkreg "$td/gate-snapshot.txt"
rm -rf "$scratch/proj"
g env || fail "a scope whose ticket folder is gone (a removed land worktree) must be stale"
# a record without snap= (an older canon) keeps the old rules: it still blocks while fresh
real_env "$TOOL" pre "$snap" >/dev/null; f="$(ls "$reg"/*)"; sed -i.bak '/^snap=/d' "$f"; rm -f "$f.bak"
g env && fail "a fresh record without snap= must still block"
# canon gate-scope clear: no terminal lists and keeps; y ends it; n keeps it; none registered says so
out="$(real_env "$CANON" gate-scope clear < /dev/null)"; assert_contains "$out" "is registered."; assert_contains "$out" "(no terminal to ask: kept)"
[[ -e "$f" ]] || fail "gate-scope clear with no terminal must keep the record"
# the y/n answers need a pseudo-terminal from script(1); Git Bash on Windows has none, so they skip there, loudly (as in tkt-merge-pr.sh)
if command -v script >/dev/null 2>&1; then
tty_run() { local a="$1"; shift; if [[ "$(uname)" == Darwin ]]; then { sleep 1; printf '%s\n' "$a"; sleep 1; } | script -q /dev/null "$@"; else { sleep 1; printf '%s\n' "$a"; sleep 1; } | script -qec "$(printf '%q ' "$@")" /dev/null; fi; }   # the answer after the prompt is up   # BSD and util-linux script(1) differ
out="$(tty_run n env HOME="$realhome" CANON_HOME="$realhome/.canon" CANON_GATE_SCOPE_DIR="$reg" "$CANON" gate-scope clear)"; assert_contains "$out" "kept"
[[ -e "$f" ]] || fail "gate-scope clear answered n must keep the record"
sdir="$(sed -n 's/^dir=//p' "$f")"
out="$(tty_run y env HOME="$realhome" CANON_HOME="$realhome/.canon" CANON_GATE_SCOPE_DIR="$reg" "$CANON" gate-scope clear)"; assert_contains "$out" "ended"
[[ ! -e "$f" && ! -e "$sdir" ]] || fail "gate-scope clear answered y must remove the record and its scratch dir"
else echo "gate-scope: SKIP the y/n cases of gate-scope clear: no script(1) here"; rm -f "$f"; fi
assert_contains "$(real_env "$CANON" gate-scope clear < /dev/null)" "No canon close gate is registered."

# t-11e6: a control character in the working folder's name (a tab, an escape) never reaches the recorded project name, so it never reaches the terminal
ctl="$scratch/ctl"$'\t'"x"$'\033'"y"; mkdir -p "$ctl"
(cd "$ctl" && CANON_GATE_SCOPE_DIR="$scratch/registry-ctl" HOME="$realhome" CANON_HOME="$realhome/.canon" bash -c 'source "$1"; gate_scope_create "$2" >/dev/null' _ "$ROOT/tools/gate-scope-lib.sh" "$scratch/snap-ctl")
recorded="$(sed -n 's/^project=//p' "$scratch"/registry-ctl/*)"
[[ "$recorded" == "ctlxy" ]] || fail "the recorded project name must lose its control characters (ctl<TAB>x<ESC>y -> ctlxy): $(printf '%s' "$recorded" | od -c)"
echo "gate-scope: ok (pre makes a scope, real-path canon update/skills/uninstall refused with reason and clear-time, pinned and read-only pass, post ends it, stale by age and by missing dir, by a closed or vanished ticket (t-b775), gate-scope clear)"
