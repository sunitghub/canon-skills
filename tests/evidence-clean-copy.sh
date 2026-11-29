#!/usr/bin/env bash
# evidence-clean-copy (t-0fd8) — protects the close's full-suite stamp (complete-checklist step 3):
# `sprint evidence stamp <id> <name> --clean-copy -- <cmd>` (tools/evidence-copy.sh) stamps the command in a clean copy of the caller's
# HEAD, with the project's node_modules linked in, and removes the copy afterwards without ever deleting through that link. A Windows VM
# agent hand-built this with Remove-Item -Recurse -Force (t-sho6). Everything runs in throwaway repos with TMPDIR pinned, so every copy
# lands in this test's own folder; the canary file in node_modules must survive every case.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
EV="$ROOT/tools/evidence.sh"

WORK="$(mktemp -d)"; WORK="$(cd "$WORK" && pwd -P)"; trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg" LC_ALL=C CANON_HOME="$WORK/canon-home"
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
unset CANON_TICKETS_DIR
export SPRINT_CHECK_BIN="$WORK/no-board"
REPO="$WORK/repo"; ID="t-abcd"
mkdir -p "$REPO" && cd "$REPO"
git init -q -b main . && git config user.name t && git config user.email t@t
mkdir -p ".tickets/$ID" src node_modules/pkg; echo a > src/a.txt; echo '# t' > ".tickets/$ID/ticket.md"
echo canary > node_modules/pkg/canary
printf 'node_modules/\n' > .gitignore
git add src .gitignore && git add -f ".tickets/$ID/ticket.md" && git commit -qm base
C1="$(git rev-parse HEAD)"
ED="$REPO/.tickets/$ID/evidence"

ev() { set +e; out="$(cd "${CWD:-$REPO}" && bash "$EV" "$@" 2>&1)"; code=$?; set -e; }
copies() { find "$TMPDIR" -maxdepth 1 -name 'canon-clean-copy.*' | wc -l | tr -d ' '; }
canary_ok() { [[ "$(cat "$REPO/node_modules/pkg/canary" 2>/dev/null)" == canary ]] || fail "t-0fd8: the project's node_modules/pkg/canary is gone ($1)"; }

# 1. a dirty tree: HEAD is stamped in a copy, the change is named as not tested, the log lands in the project's ticket, the copy is gone
echo dirty >> src/a.txt
ev stamp "$ID" suite --clean-copy -- bash -c 'test -f node_modules/pkg/canary && git rev-parse HEAD && pwd -P'
assert_eq 0 "$code"
assert_contains "$out" "not tested (the clean copy has HEAD ${C1:0:7}, not this change): src/a.txt"
f="$ED/suite.log"; assert_file_exists "$f"
assert_eq "HEAD $C1" "$(sed -n 1p "$f" | cut -d' ' -f1-2)"
assert_eq "$C1" "$(sed -n 4p "$f")"                                           # the command saw the caller's HEAD
[[ "$(sed -n 5p "$f")" == "$TMPDIR"/canon-clean-copy.*/repo ]] || fail "t-0fd8: the command did not run in the copy: $(sed -n 5p "$f")"
git checkout -q -- src/a.txt
bash "$EV" stamp "$ID" plain -- bash -c 'test -f node_modules/pkg/canary && git rev-parse HEAD && pwd -P' >/dev/null 2>&1 || true
assert_eq "$(sed -n 2p "$ED/plain.log")" "$(sed -n 2p "$f")"                     # the same `$` line as a plain stamp (check's full_re reads it)
assert_eq 0 "$(copies)"; canary_ok "dirty tree"

# 2. the exit code is the command's
ev stamp "$ID" failing --clean-copy -- bash -c 'exit 7'
assert_eq 7 "$code"; assert_eq "exit 7" "$(tail -1 "$ED/failing.log")"; assert_eq 0 "$(copies)"; canary_ok "exit 7"

# 3. a detached HEAD on a commit no ref names, and a worktree caller: each stamps its own sha
git commit -q --allow-empty -m loose; LOOSE="$(git rev-parse HEAD)"; git checkout -q --detach "$LOOSE"; git reset -q --hard "$C1"
git checkout -q --detach "$LOOSE"; git branch -f main "$C1"
ev stamp "$ID" detached --clean-copy -- git rev-parse HEAD
assert_eq 0 "$code"; assert_eq "$LOOSE" "$(sed -n 4p "$ED/detached.log")"
git checkout -q main
git worktree add -q "$WORK/wt" -b wt-branch; (cd "$WORK/wt" && git commit -q --allow-empty -m wt); WT_SHA="$(git -C "$WORK/wt" rev-parse HEAD)"
CWD="$WORK/wt" CANON_TICKETS_DIR="$REPO/.tickets" ev stamp "$ID" wt --clean-copy -- git rev-parse HEAD
assert_eq 0 "$code"; assert_eq "$WT_SHA" "$(sed -n 4p "$ED/wt.log")"; assert_eq "HEAD $WT_SHA" "$(sed -n 1p "$ED/wt.log" | cut -d' ' -f1-2)"
assert_eq 0 "$(copies)"; canary_ok "worktree"

# 4. a relative .tickets argument is refused before anything is copied or run
for bad in ".tickets/$ID/evidence/out" "./.tickets/x" "--out=.tickets/x" ".//.tickets/x" "src/../.tickets/x" ".Tickets/x" "-o.tickets/x" "--a=b=.tickets/x"; do
  ev stamp "$ID" rel --clean-copy -- touch "$bad"
  assert_eq 125 "$code"; assert_contains "$out" "names .tickets inside the clean copy"; assert_eq 0 "$(copies)"
done
ev stamp "$ID" abs --clean-copy -- true "$REPO/.tickets/$ID/evidence/ok"   # the project's own absolute tickets path is allowed
assert_eq 0 "$code"
[[ ! -e "$ED/rel.log" ]] || fail "t-0fd8: a refused --clean-copy wrote a log"

# 4b. break-it t-0fd8: an exported GIT_DIR must not turn the copy's checkout on the caller (it detached the caller's HEAD); a relative
# TMPDIR is refused before anything is made; a caller in a subfolder runs the command in the same subfolder of the copy
before="$(git symbolic-ref -q HEAD)"
GIT_DIR="$REPO/.git" ev stamp "$ID" gitdir --clean-copy -- git rev-parse HEAD
assert_eq 0 "$code"; assert_eq "$before" "$(git symbolic-ref -q HEAD)"; assert_eq "" "$(git status --short --untracked-files=no)"
TMPDIR=rel ev stamp "$ID" reltmp --clean-copy -- true
assert_eq 2 "$code"; assert_contains "$out" "is not an absolute path"; [[ ! -e "$REPO/rel" ]] || fail "t-0fd8: a relative TMPDIR made a folder in the checkout"
CWD="$REPO/src" ev stamp "$ID" sub --clean-copy -- pwd -P
assert_eq 0 "$code"; [[ "$(sed -n 4p "$ED/sub.log")" == */repo/src ]] || fail "t-0fd8: a subfolder caller ran at the copy's root: $(sed -n 4p "$ED/sub.log")"

# 5. no node_modules in the project: no link, the stamp still runs
mv node_modules "$WORK/nm-away"
ev stamp "$ID" bare --clean-copy -- bash -c 'test ! -e node_modules'
assert_eq 0 "$code"; [[ "$out" != *"node_modules"* ]] || fail "t-0fd8: a project with no node_modules said something about a link: $out"
mv "$WORK/nm-away" node_modules; canary_ok "no node_modules"

# 6. an interrupt: TERM to the wrapper itself (its recorded PID) while the command runs still removes the copy
( cd "$REPO" && exec bash "$ROOT/tools/evidence-copy.sh" "$ID" term -- bash -c "touch '$WORK/term-running'; sleep 3" ) >/dev/null 2>&1 & WPID=$!
for _ in $(seq 1 300); do [[ -e "$WORK/term-running" ]] && break; sleep 0.1; done   # the command itself is running (not the clone): under load
assert_file_exists "$WORK/term-running"; assert_eq 1 "$(copies)"
kill -TERM "$WPID"; set +e; wait "$WPID"; tcode=$?; set -e
assert_eq 143 "$tcode"; assert_eq 0 "$(copies)"; canary_ok "TERM"
# ...and only after the running stamp finished: the copy is never deleted under a command still running in it
assert_file_exists "$ED/term.log"; assert_eq "exit 0" "$(tail -1 "$ED/term.log")"
# HUP (a closed terminal) waits the same way (break-it t-0fd8: untrapped, cleanup ran under the command)
rm -f "$WORK/term-running"
( cd "$REPO" && exec bash "$ROOT/tools/evidence-copy.sh" "$ID" hup -- bash -c "touch '$WORK/term-running'; sleep 3" ) >/dev/null 2>&1 & WPID=$!
for _ in $(seq 1 300); do [[ -e "$WORK/term-running" ]] && break; sleep 0.1; done
kill -HUP "$WPID"; set +e; wait "$WPID"; tcode=$?; set -e
assert_eq 129 "$tcode"; assert_eq 0 "$(copies)"; assert_file_exists "$ED/hup.log"; assert_eq "exit 0" "$(tail -1 "$ED/hup.log")"

# 7. delete safety. A stub rm on PATH fails the test if anything deletes recursively while a node_modules link is still inside the target
# (on the Mac a real rm -rf never follows the link, so only the order can be checked here; on Windows a junction may be followed)
STUB="$WORK/stub"; mkdir -p "$STUB"; REAL_RM="$(command -v rm)"
cat > "$STUB/rm" <<EOF
#!/usr/bin/env bash
rec=0; for a in "\$@"; do case "\$a" in -*r*|-*R*) rec=1 ;; esac; done
if (( rec )); then for a in "\$@"; do [[ "\$a" == -* ]] && continue
  [[ -z "\$(find "\$a" -name node_modules -type l 2>/dev/null)" ]] || { echo "rm -r with a link inside: \$a" >> "$WORK/bad-rm"; exit 1; }
done; fi
if [[ -f "$WORK/fail-unlink" && \$rec == 0 && "\${*: -1}" == */node_modules ]]; then exit 1; fi
if [[ -f "$WORK/eat-probe" && \$rec == 0 && "\${*: -1}" == */node_modules ]]; then "$REAL_RM" "\${*: -1}"; "$REAL_RM" -f "$REPO/node_modules/pkg/canary"; mv "$REPO/node_modules/pkg" "$WORK/pkg-eaten"; exit 0; fi
exec "$REAL_RM" "\$@"
EOF
chmod +x "$STUB/rm"
PATH="$STUB:$PATH" ev stamp "$ID" order --clean-copy -- true
assert_eq 0 "$code"; [[ ! -e "$WORK/bad-rm" ]] || fail "t-0fd8: the copy was deleted recursively before its node_modules link was removed: $(cat "$WORK/bad-rm")"
assert_eq 0 "$(copies)"; canary_ok "order"
# the link cannot be removed: the copy is left, its path printed, nothing deleted through it
touch "$WORK/fail-unlink"
PATH="$STUB:$PATH" ev stamp "$ID" stuck --clean-copy -- true
assert_eq 0 "$code"; assert_contains "$out" "left the clean copy at $TMPDIR/canon-clean-copy."; assert_eq 1 "$(copies)"; canary_ok "unlink failed"
rm -f "$WORK/fail-unlink"; for d in "$TMPDIR"/canon-clean-copy.*; do "$REAL_RM" -f "$d/repo/node_modules"; "$REAL_RM" -rf "$d"; done
# the unlink took the project's node_modules content with it (a junction removal that recursed, on Windows): the copy is left (reviewer t-0fd8)
touch "$WORK/eat-probe"
PATH="$STUB:$PATH" ev stamp "$ID" eaten --clean-copy -- true
assert_contains "$out" "left the clean copy at"; assert_eq 1 "$(copies)"
rm -f "$WORK/eat-probe"; mv "$WORK/pkg-eaten" "$REPO/node_modules/pkg"; echo canary > "$REPO/node_modules/pkg/canary"
for d in "$TMPDIR"/canon-clean-copy.*; do "$REAL_RM" -rf "$d"; done
# the command removed canon's marker: the folder is not canon's to delete any more
ev stamp "$ID" nomarker --clean-copy -- rm -f ../.canon-clean-copy
assert_eq 0 "$code"; assert_contains "$out" "left the clean copy at"; assert_contains "$out" "marker is gone"; canary_ok "marker gone"
for d in "$TMPDIR"/canon-clean-copy.*; do "$REAL_RM" -f "$d/repo/node_modules"; "$REAL_RM" -rf "$d"; done

# 8. a Windows-shaped run whose path conversion fails: the link is skipped with a message and no cmd.exe is called
W="$WORK/win"; mkdir -p "$W"
printf '#!/bin/sh\necho MINGW64_NT-10.0\n' > "$W/uname"; printf '#!/bin/sh\nexit 1\n' > "$W/cygpath"
printf '#!/bin/sh\necho called >> "%s/cmd-called"\nexit 1\n' "$WORK" > "$W/cmd.exe"; chmod +x "$W"/*
PATH="$W:$PATH" ev stamp "$ID" win --clean-copy -- bash -c 'test ! -e node_modules'
assert_contains "$out" "not linking node_modules into the clean copy: its path could not be converted"
[[ ! -e "$WORK/cmd-called" ]] || fail "t-0fd8: cmd.exe was called after a failed path conversion"
assert_eq 0 "$(copies)"; canary_ok "windows-shaped"

echo "evidence-clean-copy: ok (copy at the caller's sha, dirty paths named, relative .tickets refused, TERM cleans up, unlink before delete, leave on doubt, Windows conversion skip)"
