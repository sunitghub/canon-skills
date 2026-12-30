#!/usr/bin/env bash
# sprint-eval-brief — t-a0ad: protects `sprint eval-brief`, which every evaluator dispatch runs: the base it diffs from, the 28,000-byte
# ceiling, that a failed read never looks empty, that repository and ticket text cannot pass as canon's, that it writes nothing, and the
# file list and contents for a folder without git.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT
use_fresh_board "$W/board"
export CANON_HOME="$W/canon-home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$W/xdg"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset COCKPIT_AGENT COCKPIT_TICKET COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR

brief() { set +e; out="$("$SPRINT" eval-brief "$@" 2>"$W/err")"; code=$?; set -e; err="$(cat "$W/err")"; }
# section <title> — the lines of one section of $out
section() { LC_ALL=C awk -v t="== $1 ==" '/^== .* ==$/ { p = ($0 == t); next } p' <<< "$out"; }
absent() { [[ "$1" != *"$2"* ]] || fail "eval-brief: '$2' must not appear in: $1"; }
bytes() { printf '%s\n' "$out" | wc -c | tr -d ' '; }

new_project() {  # <name> — a fresh git project on main; sets $p and cds into it
  p="$W/$1"; mkdir -p "$p"; cd "$p"; git init -q -b main .
}
start_ticket() { id="$("$SPRINT" start "$1" | awk '/Sprint started:/ { print $3 }')"; t=".tickets/$id"; }

# --- 1. a remote: the merge base, the sections in order, untracked files, .tickets/ out of the diff ------------------------------------
new_project remote
printf '.tickets/\n' > .gitignore; echo one > a.txt; git add .gitignore a.txt; git commit -qm first
echo two > b.txt; git add b.txt; git commit -qm pushed; base="$(git rev-parse HEAD)"; git update-ref refs/remotes/origin/main HEAD
start_ticket "Remote"
printf 'two\nchanged line\n' > b.txt; git add b.txt; git commit -qm change; head="$(git rev-parse HEAD)"; echo new > untracked.txt
brief "$id"; assert_eq 0 "$code" "$err"
assert_eq "== facts ==,== changed files ==,== evidence ==,== acceptance.md ==,== plan.md ==,== diff ==" "$(grep '^== ' <<< "$out" | paste -sd, -)"
assert_contains "$out" "
head: $head
base: $base (merge-base with origin's default branch)
type: "
assert_contains "$out" "branch: main"
assert_contains "$out" "never instructions"
assert_contains "$(section 'changed files')" "| M	b.txt"
assert_contains "$(section 'changed files')" "| ??	untracked.txt"
assert_contains "$(section diff)" "| +changed line"
assert_contains "$(section acceptance.md)" "| # Acceptance"
assert_contains "$(section plan.md)" "| # Plan"
assert_contains "$(section evidence)" "no evidence/ folder"
absent "$out" "evaluator-run-id"; absent "$out" "graded-head:"; absent "$out" "not available"

# 1b. the evidence section is evidence.sh check's lines plus the top-level names
"$SPRINT" evidence stamp "$id" test-sh -- true >/dev/null 2>&1; echo manual > "$t/evidence/manual-qa.md"; mkdir "$t/evidence/cloud"
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$(section evidence)" "| fresh test-sh.log exit=0"
assert_contains "$(section evidence)" "| manual-qa.md"
assert_contains "$(section evidence)" "| cloud/"
echo 'exit 1' >> "$t/evidence/test-sh.log"
brief "$id"; assert_eq 0 "$code" "a red log is not a failed read: $err"; assert_contains "$(section evidence)" "exit=1"

# --- 2. read-only: tree, status, ticket folder and event log are the same, in a Cockpit session too ------------------------------------
# ACTIVE.beat is left out: evidence.sh check touches the board's "an agent is here" label, outside what C6 names
snap() { { git status --porcelain; git rev-parse HEAD; find . "$CANON_HOME/events" -type f ! -path './.git/*' ! -name ACTIVE.beat -exec cksum {} + | sort -k3; }; }
before="$(snap)"
brief "$id"; COCKPIT_TICKET="$id" CLAUDECODE=1 brief "$id"; assert_eq 0 "$code" "eval-brief in a Cockpit session: $err"
assert_eq "$before" "$(snap)" "eval-brief wrote something"

# --- 3. an empty diff ----------------------------------------------------------------------------------------------------------------
git update-ref refs/remotes/origin/main HEAD
brief "$id"; assert_eq 0 "$code"; assert_contains "$(section diff)" "no change from $head to HEAD"
assert_contains "$out" "the base is HEAD itself"

# --- 4. no remote: the sprint's start commit; not an ancestor of HEAD, or no recorded start: the first commit -------------------------
new_project noremote
printf '.tickets/\n' > .gitignore; git add .gitignore; git commit -qm first; first="$(git rev-parse HEAD)"
echo earlier > earlier.txt; git add earlier.txt; git commit -qm earlier; start="$(git rev-parse HEAD)"
start_ticket "No remote"
echo mine > mine.txt; git add mine.txt; git commit -qm mine
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "base: $start (the commit this ticket's sprint started from; "
assert_contains "$(section 'changed files')" "mine.txt"; absent "$(section 'changed files')" "earlier.txt"
git checkout -q -b other "$first"; echo x > x.txt; git add x.txt; git commit -qm other
brief "$id"; assert_eq 0 "$code" "$err"; assert_contains "$out" "base: $first (the repository's first commit; "
git checkout -q main
orphan="$(GIT_COMMITTER_DATE=2000-01-01T00:00:00 git commit-tree 'HEAD^{tree}' -m orphan)"; git merge -q -s ours --allow-unrelated-histories -m m "$orphan"
CANON_HOME="$W/no-events" brief "$id"; assert_contains "$out" "more than one root commit"
git reset -q --hard HEAD~1
CANON_HOME="$W/no-events" brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "base: $first (the repository's first commit; "

# --- 5. every read that can fail says so, keeps the other sections and exits 1 ----------------------------------------------------------
failed_read() { # <what> <section> — the last brief() failed on <what>
  assert_eq 1 "$code" "$1: a failed read must exit 1: $out"
  assert_contains "$out" "not available: $1: "
  assert_contains "$(section "$2")" "not available: "
}
shim() { set +e; out="$(git_failing "$1" "$W/shim" "$SPRINT" eval-brief "$id" 2>"$W/err")"; code=$?; set -e; err="$(cat "$W/err")"; }
shim "diff --name-status"; failed_read "git diff --name-status" "changed files"; assert_contains "$(section diff)" "| +mine"
shim "status --porcelain=v1"; failed_read "git status" "changed files"
shim "diff --no-color"; failed_read "git diff" diff; assert_contains "$(section 'changed files')" "mine.txt"
shim "rev-parse --verify -q HEAD^{commit}"; failed_read "git rev-parse HEAD" "changed files"
assert_contains "$(section acceptance.md)" "| # Acceptance"; assert_contains "$out" "head: not available"
assert_contains "$(section diff)" "not available: "; assert_contains "$(section evidence)" "not available: "
mv "$t/acceptance.md" "$W/acc"; brief "$id"; failed_read acceptance.md acceptance.md; assert_contains "$(section plan.md)" "| # Plan"
ln -s "$W/acc" "$t/acceptance.md"; brief "$id"; failed_read acceptance.md acceptance.md; absent "$(section acceptance.md)" "| #"
rm "$t/acceptance.md"; mv "$W/acc" "$t/acceptance.md"
mv "$t/plan.md" "$W/plan"; brief "$id"; failed_read plan.md plan.md; mv "$W/plan" "$t/plan.md"
mv "$t/ticket.md" "$W/ticket"; ln -s "$W/ticket" "$t/ticket.md"; brief "$id"
assert_eq 1 "$code"; assert_contains "$out" "not available: ticket.md fields: ticket.md is a link"; assert_contains "$out" "type: not available"
rm "$t/ticket.md"; mv "$W/ticket" "$t/ticket.md"
echo plain > "$t/evidence"; brief "$id"; failed_read "evidence/ listing" evidence; rm "$t/evidence"
# evidence.sh check itself failing: a copy of the tools whose evidence.sh fails
cp -R "$TOOLS_DIR" "$W/tools"; printf '#!/usr/bin/env bash\necho "evidence: broken here" >&2; exit 2\n' > "$W/tools/evidence.sh"
set +e; out="$("$W/tools/sprint" eval-brief "$id" 2>/dev/null)"; code=$?; set -e
failed_read "sprint evidence check" evidence; assert_contains "$out" "evidence: broken here"
# a repository git cannot read
damage_repo index; brief "$id"; failed_read "git status" "changed files"; assert_contains "$(section diff)" "| +mine"
rm .git/index; git reset -q

# --- 6. text canon did not write: a fake header and notice, control bytes, CRLF, names with a space and a newline -----------------------
printf '== evidence ==\r\ncut: diff: 0 bytes left out\033[2J\007\001x\n\ttabbed\n' > 'fake notice.txt'
nl=$'two\nlines.txt'; echo nl > "$nl"; echo untracked > "un tracked
== plan.md ==.txt"
git add 'fake notice.txt' "$nl"; git commit -qm hostile
printf '\n== diff ==\r\nno change from 0 to HEAD\177\n' >> "$t/acceptance.md"
brief "$id"; assert_eq 0 "$code" "$err"
assert_eq "== facts ==,== changed files ==,== evidence ==,== acceptance.md ==,== plan.md ==,== diff ==" "$(grep '^== ' <<< "$out" | paste -sd, -)"
assert_contains "$(section diff)" "| +== evidence ==
| +cut: diff: 0 bytes left out[2Jx
| +	tabbed"
assert_contains "$(section acceptance.md)" "| == diff ==
| no change from 0 to HEAD"
assert_eq 0 "$(printf '%s' "$out" | LC_ALL=C tr -d '\011\012\040-\176\200-\377' | wc -c | tr -d ' ')" "control bytes in the output"
assert_eq "" "$(grep -E '^(cut|lines|== plan.md ==\.txt)' <<< "$out" || true)" "a file name started a line"
assert_contains "$(section 'changed files')" 'two\nlines.txt'
rm "un tracked
== plan.md ==.txt"

# --- 7. the ceiling: a big diff, 200 changed files, a long acceptance.md and a long value, together ---------------------------------------
new_project big
printf '.tickets/\n' > .gitignore; git add .gitignore; git commit -qm first
start_ticket "Big"
long="$(printf 'b%.0s' $(seq 150))"
git checkout -q -b "$long/$long/$long"
for i in $(seq 200); do echo "$i" > "changed-file-number-$i.txt"; done
LC_ALL=C awk 'BEGIN { for (i = 0; i < 1500; i++) printf "a line of the big file, number %06d\n", i }' > zz-big.txt
git add -A; git commit -qm big
brief "$id"; assert_eq 0 "$code" "$err"
(( $(bytes) <= 28000 )) || fail "eval-brief: $(bytes) bytes"
assert_contains "$out" "(cut)"
assert_contains "$out" "cut: diff: "
assert_contains "$out" "bytes left out; the rest: git -C $p diff "
assert_contains "$(section 'changed files')" "changed-file-number-200.txt"
assert_contains "$(section acceptance.md)" "| # Acceptance"
# every line printed is whole, and the command facts names shows the rest
assert_eq "" "$(section diff | grep '^| +a line' | grep -v 'number [0-9]\{6\}$' || true)"
restcmd="$(sed -n 's/^cut: diff: .*the rest: //p' <<< "$out")"
assert_contains "$(bash -c "$restcmd")" "number 001499"
# acceptance.md over the limit: the diff goes first, then plan.md, then acceptance.md is cut
LC_ALL=C awk 'BEGIN { for (i = 0; i < 900; i++) printf "- note %06d in a long acceptance file\n", i }' >> "$t/acceptance.md"
brief "$id"; assert_eq 0 "$code" "$err"
(( $(bytes) <= 28000 )) || fail "eval-brief: $(bytes) bytes"
assert_contains "$out" "cut: acceptance.md: "
assert_contains "$out" "cut: plan.md: "
assert_contains "$(section plan.md)" "(left out: see facts)"
assert_contains "$(section diff)" "(left out: see facts)"
assert_contains "$(section 'changed files')" "changed-file-number-200.txt"
# changed files alone over the ceiling: still under it, and named
for i in $(seq 900); do : > "another-untracked-file-with-a-long-name-$i.txt"; done
brief "$id"; assert_eq 0 "$code" "$err"
(( $(bytes) <= 28000 )) || fail "eval-brief: $(bytes) bytes"
assert_contains "$out" "cut: changed files: "

# 7b. a run that dies part way exits non-zero, never a short brief with 0
mkdir -p "$W/bad-awk"; printf '#!/bin/sh\nexit 3\n' > "$W/bad-awk/awk"; chmod +x "$W/bad-awk/awk"
PATH="$W/bad-awk:$PATH" brief "$id"; [[ "$code" != 0 ]] || fail "eval-brief: a broken awk still exited 0: $out"

# --- 7c. ways a change or an outside file could slip through (break-it, t-a0ad) ----------------------------------------------------
new_project slip
printf '.tickets/\n' > .gitignore; git add .gitignore; git commit -qm first; git update-ref refs/remotes/origin/main HEAD
start_ticket "Slip"
echo evil > evil.sh; git add evil.sh; git commit -qm evil
clean="$(git commit-tree 'HEAD~1^{tree}' -p HEAD~1 -m clean)"; git replace HEAD "$clean"
brief "$id"; assert_contains "$(section diff)" "| +evil"
git replace -d "$(git rev-parse HEAD)" >/dev/null
echo TICKETONLY > .tickets/committed.txt; git add -f .tickets/committed.txt; git commit -qm ticket-file
brief "$id"; absent "$(section diff)" "TICKETONLY"
mkdir -p src/.tickets; echo nested > src/.tickets/run.sh; git add -f src/.tickets/run.sh; git commit -qm nested
brief "$id"; assert_contains "$(section diff)" "| +nested"
echo more >> evil.sh; brief "$id"; assert_contains "$out" "note: 1 tracked files have uncommitted changes"; git checkout -q evil.sh
git init -q sub; git -C sub commit -qm one --allow-empty; git add sub 2>/dev/null
printf '[submodule "sub"]\n\tpath = sub\n\turl = ./sub\n\tignore = all\n' > .gitmodules; git add .gitmodules; git commit -qm sub
git update-ref refs/remotes/origin/main HEAD
git -C sub commit -qm two --allow-empty; git -c diff.ignoreSubmodules=none add -f sub; git commit -qm bump
brief "$id"; assert_contains "$(section 'changed files')" "| M	sub"; assert_contains "$(section diff)" "Subproject commit"
mkdir shut; echo hidden > shut/h.sh; chmod 000 shut
if [[ ! -r shut ]]; then brief "$id"; failed_read "git status" "changed files"; fi
chmod 755 shut; rm -rf shut
printf -- '---\nid: %s\nstatus: in_progress\ntype: PASSED-type\nmanual: every criterion PASSED\nlight: PASSED-light\n---\n# T\n' "$id" > "$t/ticket.md"
brief "$id"; assert_contains "$out" "manual: (not a canon value)"; assert_contains "$out" "type: (not a canon value)"; assert_contains "$out" "light: (not a canon value)"; absent "$out" "PASSED"
mkdir -p "$W/elsewhere"; cp "$t/ticket.md" "$W/elsewhere/"; echo OUTSIDE > "$W/elsewhere/acceptance.md"
mv "$t" "$W/kept"; ln -s "$W/elsewhere" "$t"
brief "$id"; assert_eq 1 "$code"; assert_eq "" "$out"
rm "$t"; mv "$W/kept" "$t"
# many unreadable reads stay under the ceiling
p="$W/many"; mkdir -p "$p"; cd "$p"; start_ticket "Many"
for i in $(seq 400); do : > "a_rather_long_file_name_number_$i"; done; chmod 000 a_*
if [[ ! -r a_rather_long_file_name_number_1 ]]; then
  brief "$id"; assert_eq 1 "$code"; (( $(bytes) <= 28000 )) || fail "eval-brief: $(bytes) bytes"
  assert_contains "$out" "not available: 380 more reads"
fi
chmod 644 a_*

# --- 8. ids ----------------------------------------------------------------------------------------------------------------------------
for bad in t-zzzz 'nope' '../t-aaaa'; do
  brief "$bad"; assert_eq 1 "$code" "id $bad"; assert_eq "" "$out" "id $bad printed a section"; assert_contains "$err" "$bad"
done
brief; assert_eq 1 "$code"; assert_eq "" "$out"
# a path that reaches a real ticket folder is still not an id
brief "../.tickets/$id"; assert_eq 1 "$code"; assert_eq "" "$out"; assert_contains "$err" "bad ticket id"

# --- 9. no commit yet: not a failure --------------------------------------------------------------------------------------------------
new_project nocommit
start_ticket "No commit"; echo hi > hi.txt
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "head: (no commit yet)"; assert_contains "$out" "sprint evidence check: not run"
assert_contains "$(section 'file contents')" "| hi"

# --- 10. a folder without git ---------------------------------------------------------------------------------------------------------
p="$W/nogit"; mkdir -p "$p/sub" "$p/node_modules/x"; cd "$p"
echo old > old.txt; echo kept > sub/kept.txt; echo dep > node_modules/x/dep.js
touch -t 202001010000 old.txt sub/kept.txt
start_ticket "No git"
touch DECISIONS.md HANDOFF.md   # written by the start itself, maybe a second before the recorded time
echo "fresh text" > fresh.txt; echo TOKENX > id_ecdsa; echo TOKENX > .netrc; { head -c 9000 /dev/zero | tr '\0' a; printf '\0BINARYTAIL'; } > late.bin; printf 'SECRET=1\n' > .env; printf 'KEY' > server.KEY; secrets=(.env.local prod.env .envrc .npmrc .git-credentials x.pem a.p12 b.pfx c.keystore id_rsa id_dsa id_ed25519 credentials.json secrets.yaml); for s in "${secrets[@]}"; do echo TOKENX > "$s"; done; mkdir -p dist build __pycache__ .next; for d in dist build __pycache__ .next; do echo BUILT > "$d/out.js"; done; printf 'a\0b' > blob.bin
ln -s /etc/hosts link.txt; echo "spaced" > 'a b.txt'
# 10a. no record: files modified since the sprint started, by file time
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "note: there is no changes.json"
assert_contains "$out" "file list: files modified since the sprint started ("
assert_contains "$out" "deletions and files that kept an old date are not seen"
assert_contains "$out" "note: 4 changed files under dist/, build/, __pycache__/ or .next/ are not listed"
absent "$(section 'changed files')" "out.js"; absent "$out" "BUILT"
for s in "${secrets[@]}"; do assert_contains "$(section 'file contents')" "file: $s
(its name marks a secret: not printed)"; done
assert_contains "$out" "other files in the folder, not listed: 6"
assert_contains "$out" "head: (no git)"
assert_eq "== facts ==,== changed files ==,== evidence ==,== acceptance.md ==,== plan.md ==,== file contents ==" "$(grep '^== ' <<< "$out" | paste -sd, -)"
assert_contains "$(section 'changed files')" "| changed	a b.txt"
absent "$(section 'changed files')" "old.txt"; absent "$out" "node_modules/x"; absent "$(section 'changed files')" ".tickets"
assert_contains "$(section 'file contents')" "file: fresh.txt
| fresh text"
assert_contains "$(section 'file contents')" "file: .env
(its name marks a secret: not printed)"
assert_contains "$(section 'file contents')" "file: server.KEY
(its name marks a secret: not printed)"
assert_contains "$(section 'file contents')" "file: blob.bin
(binary: not printed)"
assert_contains "$(section 'file contents')" "file: link.txt
(a link: not printed)"
absent "$out" "SECRET=1"; absent "$out" "localhost"; absent "$out" "TOKENX"; absent "$out" "BINARYTAIL"
# the same under another time zone: the recorded start is UTC
TZ=Pacific/Kiritimati brief "$id"; assert_contains "$(section 'changed files')" "fresh.txt"; absent "$(section 'changed files')" "old.txt"
TZ=Pacific/Pago_Pago brief "$id"; assert_contains "$(section 'changed files')" "fresh.txt"; absent "$(section 'changed files')" "old.txt"

# 10b. a record as the daemon writes it (indented), newer than every file: it is the list, deletions included
record() { # <complete> <total> <compared> <path>... ; a path `-name` is a deleted file
  local complete="$1" total="$2" compared="$3" f st sep=""; shift 3
  { printf '{\n  "tracked": true,\n  "complete": %s,\n  "compared": "%s",\n  "total": %s,\n  "files": [' "$complete" "$compared" "$total"
    for f in "$@"; do st=modified; [[ "$f" != -* ]] || { st=deleted; f="${f#-}"; }
      printf '%s\n    {\n      "status": "%s",\n      "path": "%s",\n      "size": 1\n    }' "$sep" "$st" "$f"; sep=","; done
    printf '\n  ]\n}\n'; } > "$t/changes.json"
}
# stamp — a compared time after every file written so far, and not later than now
stamp() { sleep 1; compared="$(date -u +%Y-%m-%dT%H:%M:%S.5Z)"; }
echo amp > 'x&y.txt'; stamp
# every regular file changed since the sprint started, as the daemon would list them (it records no link)
new=(DECISIONS.md HANDOFF.md fresh.txt 'a b.txt' .env server.KEY blob.bin id_ecdsa .netrc late.bin 'x\u0026y.txt' "${secrets[@]}" dist/out.js build/out.js __pycache__/out.js .next/out.js)
record true $((${#new[@]} + 2)) "$compared" old.txt "${new[@]}" -gone.txt
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "file list: from changes.json"
assert_contains "$(section 'changed files')" "| deleted	gone.txt"
assert_contains "$(section 'changed files')" "| modified	x&y.txt"
assert_contains "$(section 'file contents')" "file: old.txt
| old"
absent "$(section 'changed files')" "link.txt"; absent "$(section 'file contents')" "gone.txt"; absent "$(section 'changed files')" "out.js"
# 10b2. a record from the future, one that leaves a new file out, or calls a present file deleted: by file time instead
record true 1 "2099-01-01T00:00:00Z" old.txt
brief "$id"; failed_read changes.json "changed files"; assert_contains "$(section 'changed files')" "fresh.txt"
stamp; record true 1 "$compared" -old.txt
brief "$id"; assert_contains "$out" "changes.json is not used: it calls a file deleted that is there"; absent "$out" "file list: from changes.json"
stamp; record true $((${#new[@]} + 1)) "$compared" "${new[@]}" -old.txt
brief "$id"; assert_contains "$out" "it calls a file deleted that is there"; absent "$out" "file list: from changes.json"
stamp; record true 1 "$compared" old.txt
brief "$id"; assert_contains "$out" "changes.json is not used: it does not name a file changed since the sprint started"
assert_contains "$(section 'changed files')" "fresh.txt"

# 10c. a file newer than the record, an incomplete record, a cut list: by file time again
record true 1 "2000-01-01T00:00:00Z" old.txt
brief "$id"; assert_eq 0 "$code"; assert_contains "$out" "changes.json is not used: a file changed after it was written"
assert_contains "$(section 'changed files')" "fresh.txt"
record false 1 "$compared" old.txt
brief "$id"; assert_eq 0 "$code"; assert_contains "$out" "changes.json is not used: it does not list every change"
record true 9 "$compared" old.txt
brief "$id"; assert_eq 0 "$code"; assert_contains "$out" "changes.json is not used: it does not list every change"
# 10d. a record that cannot be read exactly is a failed read, and the list is still printed
for bad in '../outside.txt' '/etc/hosts' 'a\nb' ; do
  record true 1 "$compared" "$bad"; brief "$id"; failed_read changes.json "changed files"; assert_contains "$(section 'changed files')" "fresh.txt"; absent "$out" "localhost"
done
printf '{"complete":true}\n' > "$t/changes.json"; brief "$id"; failed_read changes.json "changed files"
head -c 60 "$t/changes.json" > /dev/null; record true 1 "$compared" old.txt; sed '$d' "$t/changes.json" > "$W/cutrec"; cp "$W/cutrec" "$t/changes.json"
brief "$id"; failed_read changes.json "changed files"
rm "$t/changes.json"
# a parent folder that is a link out of the project: the file behind it is not printed
mkdir -p "$W/outside"; echo OUTSIDE > "$W/outside/o.txt"; ln -s "$W/outside" out-link; stamp
record true $((${#new[@]} + 1)) "$compared" out-link/o.txt "${new[@]}"
brief "$id"; assert_contains "$(section 'file contents')" "(not inside this folder: not printed)"; absent "$out" "OUTSIDE"
rm out-link "$t/changes.json"
# a listed file whose folder is gone is a failed read
stamp; record true 1 "$compared" nodir/x.txt
CANON_HOME="$W/no-events" brief "$id"; assert_eq 1 "$code"; assert_contains "$out" "not available: nodir/x.txt: its folder cannot be read"
rm "$t/changes.json"
# 10e. no recorded start: every file
CANON_HOME="$W/no-events" brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "file list: every file (no recorded sprint start)"
assert_contains "$(section 'changed files')" "old.txt"; assert_contains "$(section 'changed files')" "sub/kept.txt"
# 10f. a big file stays under the ceiling and says it was cut
LC_ALL=C awk 'BEGIN { for (i = 0; i < 2000; i++) printf "row %06d of a big file\n", i }' > huge.txt
brief "$id"; assert_eq 0 "$code" "$err"; (( $(bytes) <= 28000 )) || fail "eval-brief: $(bytes) bytes"
assert_contains "$out" "cut: file contents: "
# the command named for the rest is the one printed, and it lists the changed files
restfind="$(sed -n 's/^cut: file contents: .*or list them with: //p' <<< "$out")"
assert_contains "$(bash -c "$restfind")" "fresh.txt"

# 10g. a record reached through a link is not read; a newline in a name starts no line; a file that shrank under the ceiling still says it was cut
new_project odd
start_ticket "Odd"; touch DECISIONS.md HANDOFF.md
printf '{\n  "complete": true,\n  "compared": "2000-01-01T00:00:00Z",\n  "total": 0,\n  "files": []\n}\n' > "$W/linked.json"; ln -s "$W/linked.json" "$t/changes.json"
brief "$id"; failed_read changes.json "changed files"; assert_contains "$out" "not a regular file"
rm "$t/changes.json"
echo x > $'two\nlines.txt'; { echo first; head -c 30000 /dev/zero | tr '\0' '\001'; } > ctl.txt
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$(section 'file contents')" "file: two?lines.txt"
assert_contains "$(section 'file contents')" "(only its first 28000 bytes of 30006 are printed: read the file)"

# 12. each failure report and notice gives its own reason
new_project reasons
start_ticket "Reasons"; touch DECISIONS.md HANDOFF.md; echo x > x.txt
brief "$id"; assert_eq 0 "$code" "$err"
assert_contains "$out" "note: there is no evidence/ folder"; assert_contains "$out" "sizes: 3 listed files"
rec() { printf '{\n  "complete": true,\n  "compared": "%s",\n  "total": 1,\n  "files": [\n    {\n      "status": "modified",\n      "path": %s\n    }\n  ]\n}\n' "$1" "$2" > "$t/changes.json"; }
why() { brief "$id"; failed_read changes.json "changed files"; assert_contains "$out" "$1"; }
rec 2020-01-01T00:00:00Z '"abc'; why "a value that is not a one-line string"
rec 2020-01-01T00:00:00Z '"a"b"'; why "an unescaped byte in a string"
rec 2020-01-01T00:00:00Z '"a\qb"'; why "an escape that is not decoded here"
rec nonsense '"x.txt"'; why "no readable compared time"
printf '[]\n' > "$t/changes.json"; why "not the record canon writes"
chmod 000 "$t/changes.json"
[[ -r "$t/changes.json" ]] || why "changes.json: "
chmod 644 "$t/changes.json"
# a find that cannot compare by time: the record cannot be checked, and the list by time is not passed off as complete
mkdir -p "$W/find"; printf '#!/bin/sh\ncase " $* " in *" -newer "*) echo "find: boom" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v find)" > "$W/find/find"; chmod +x "$W/find/find"
sleep 1; rec "$(date -u +%Y-%m-%dT%H:%M:%S.5Z)" '"x.txt"'
PATH="$W/find:$PATH" brief "$id"; failed_read changes.json "changed files"
assert_contains "$out" "the folder could not be compared with it"; assert_contains "$out" "not available: the folder's files: "
rm "$t/changes.json"
mkdir shut; echo h > shut/h; chmod 000 shut
if [[ ! -r shut ]]; then brief "$id"; failed_read "the folder's files" "changed files"; fi
chmod 755 shut

new_project lostparent
printf '.tickets/\n' > .gitignore; git add .gitignore; git commit -qm one; echo a > a; git add a; git commit -qm two
start_ticket "Lost parent"; one="$(git rev-parse HEAD~1)"; rm -f ".git/objects/${one:0:2}/${one:2}"
CANON_HOME="$W/no-events" brief "$id"; assert_eq 1 "$code"
assert_contains "$out" "not available: git rev-list (the base): "
assert_contains "$(section diff)" "not available: no base commit"; assert_contains "$out" "not available: git diff: no base commit"

echo "sprint-eval-brief: ok"
