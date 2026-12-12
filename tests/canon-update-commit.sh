#!/usr/bin/env bash
# canon-update-commit (t-e07c) — tools/canon-own-commit.sh in a scratch git repo.
# Refresh (`canon update`, `skills.sh refresh`; tools/skills/cmd-refresh.sh): commits only on a clean tree, on a branch, and only canon-managed
# paths; a pre-staged unrelated file, an unmanaged change and a no-change refresh each commit nothing.
# Compaction (`sprint complete`, tools/sprint): commits only the paths compaction changed that were clean before it; the close's own dirty
# files are left alone, and an ignored or untracked .tickets/ gives no commit and no line.
# Hermetic: a scratch repo, pinned TMPDIR and HOME, and a canary proving nothing leaks into the caller's home.

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
OWN="$ROOT/tools/canon-own-commit.sh"

WORK="$(mktemp -d)"; finished=0
trap 'rm -rf "$WORK"; [[ "$finished" == 1 ]] || exit 1' EXIT   # bash 3.2 exits 0 on an unbound variable: only reaching the end passes
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg" LC_ALL=C
mkdir -p "$WORK/tmp" "$WORK/home"; : > "$WORK/home/canary"
export TMPDIR="$WORK/tmp" HOME="$WORK/home"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# shellcheck source=../tools/canon-own-commit.sh
source "$OWN"

# Fresh scratch repo with a committed baseline: AGENTS.md (managed), src.txt (not managed), notes.txt, evid.log, and .tickets/ tracked.
newrepo() {
  R="$WORK/$1"; mkdir -p "$R"; git -C "$R" init -q
  printf 'agents v1\n' > "$R/AGENTS.md"; printf 'src\n' > "$R/src.txt"; printf 'mine\n' > "$R/notes.txt" ; printf 'handoff\n' > "$R/HANDOFF.md"
  mkdir -p "$R/.tickets/old"; printf 'a\n' > "$R/.tickets/old/evid.log"
  git -C "$R" add -A; git -C "$R" commit -qm init
}
last_subject() { git -C "$R" log -1 --format=%s; }
head_count() { git -C "$R" rev-list --count HEAD; }
in_last_commit() { git -C "$R" show --name-only --format= HEAD > "$WORK/last-files"; grep -Fqx -- "$1" "$WORK/last-files"; }   # a file, not a pipe: grep -q would SIGPIPE git under pipefail
refresh() {   # refresh <before-file> <subject>: the same call cmd-refresh.sh makes, with its managed-path regex
  canon_own_commit "$R" "chore: canon 9.9.9 install update" "$1" "$CANON_MANAGED_RE"
}

# --- fix 1: refresh ---
newrepo r1
before="$WORK/b-r1"; canon_own_snapshot "$R" > "$before"
printf 'agents v2\n' > "$R/AGENTS.md"
out="$(refresh "$before")"
[[ "$(last_subject)" == "chore: canon 9.9.9 install update" ]] || fail "refresh: no install-update commit on a clean tree: $out"
in_last_commit AGENTS.md || fail "refresh: AGENTS.md not in the commit"
[[ "$(git -C "$R" status --porcelain)" == "" ]] || fail "refresh: tree not clean after the commit"

# t-d250: a refresh also writes .claude/settings.json, PROMOTED.md and canon-config/pipeline.yaml (the VM walk's refresh stopped on
# settings.json): the refresh's one managed list covers them, so the project is clean afterwards. Protects `sprint skills refresh` and `canon update`.
newrepo r1b
before="$WORK/b-r1b"; canon_own_snapshot "$R" > "$before"
printf 'agents v2\n' > "$R/AGENTS.md"; mkdir -p "$R/.claude" "$R/canon-config"
printf '{}\n' > "$R/.claude/settings.json"; printf 'p\n' > "$R/PROMOTED.md"; printf 'x: 1\n' > "$R/canon-config/pipeline.yaml"
out="$(refresh "$before")"
[[ "$(last_subject)" == "chore: canon 9.9.9 install update" ]] || fail "refresh: settings.json/PROMOTED.md/pipeline.yaml were not committed: $out"
for f in .claude/settings.json PROMOTED.md canon-config/pipeline.yaml; do in_last_commit "$f" || fail "refresh: $f not in the commit"; done
[[ "$(git -C "$R" status --porcelain)" == "" ]] || fail "refresh: tree not clean after a refresh that wrote settings.json"

newrepo r2
printf 'staged\n' > "$R/notes.txt"; git -C "$R" add notes.txt
before="$WORK/b-r2"; canon_own_snapshot "$R" > "$before"
printf 'agents v2\n' > "$R/AGENTS.md"
n="$(head_count)"; out="$(refresh "$before")"
[[ "$(head_count)" == "$n" ]] || fail "refresh: committed on a tree with a pre-staged file: $out"
[[ "$out" == *"not committed"*"uncommitted changes before the refresh"*"git add -- AGENTS.md"* ]] || fail "refresh: no named command for the pre-staged case: $out"
[[ "$(git -C "$R" diff --cached --name-only)" == notes.txt ]] || fail "refresh: the user's staged file was touched"

newrepo r3
before="$WORK/b-r3"; canon_own_snapshot "$R" > "$before"
printf 'agents v2\n' > "$R/AGENTS.md"; printf 'src v2\n' > "$R/src.txt"
n="$(head_count)"; out="$(refresh "$before")"
[[ "$(head_count)" == "$n" ]] || fail "refresh: committed a path canon does not own: $out"
[[ "$out" == *"src.txt, which canon does not own"* ]] || fail "refresh: the unmanaged path is not named: $out"

newrepo r4
before="$WORK/b-r4"; canon_own_snapshot "$R" > "$before"
n="$(head_count)"; out="$(refresh "$before")"
[[ "$(head_count)" == "$n" && -z "$out" ]] || fail "refresh: a no-change refresh made a commit or printed: [$out]"

newrepo r5
before="$WORK/b-r5"; canon_own_snapshot "$R" > "$before"
printf '@/x\n' > "$R/CLAUDE.md"
refresh "$before" >/dev/null
in_last_commit CLAUDE.md || fail "refresh: CLAUDE.md (canon-managed @-imports) was not committed"

# a first install: a new skill link in a folder git does not track yet is still the refresh's to commit
newrepo r8
before="$WORK/b-r8"; canon_own_snapshot "$R" > "$before"
mkdir -p "$R/.claude/skills/sprint"; printf 'skill\n' > "$R/.claude/skills/sprint/SKILL.md"
refresh "$before" >/dev/null
in_last_commit .claude/skills/sprint/SKILL.md || fail "refresh: a first install's new skill link was not committed"

# an unanchored managed-path regex would own docs/AGENTS.md and AGENTS.md.bak: neither is canon's, so nothing is committed
newrepo r6
mkdir -p "$R/docs"; printf 'd\n' > "$R/docs/AGENTS.md"; printf 'b\n' > "$R/AGENTS.md.bak"; git -C "$R" add -A; git -C "$R" commit -qm extra
before="$WORK/b-r6"; canon_own_snapshot "$R" > "$before"
printf 'x\n' > "$R/docs/AGENTS.md"
n="$(head_count)"; out="$(refresh "$before")"
[[ "$(head_count)" == "$n" && "$out" == *"docs/AGENTS.md"*"does not own"* ]] || fail "managed regex: docs/AGENTS.md was owned: $out"
git -C "$R" checkout -q -- docs/AGENTS.md
canon_own_snapshot "$R" > "$before"; printf 'x\n' > "$R/AGENTS.md.bak"
out="$(refresh "$before")"
[[ "$(head_count)" == "$n" && "$out" == *"AGENTS.md.bak"*"does not own"* ]] || fail "managed regex: AGENTS.md.bak was owned: $out"

# a detached HEAD commits nothing and says so
newrepo r7
git -C "$R" checkout -q --detach
before="$WORK/b-r7"; canon_own_snapshot "$R" > "$before"
printf 'agents v2\n' > "$R/AGENTS.md"
n="$(head_count)"; rc=0; out="$(refresh "$before")" || rc=$?
[[ "$rc" == 0 && "$(head_count)" == "$n" && "$out" == *"HEAD is detached"*"git add -- AGENTS.md"* ]] || fail "detached HEAD: committed or silent (rc=$rc): $out"

# not a git repository: nothing is printed and the call succeeds, so a refresh of a plain folder never fails on the commit step
# run from inside another repo with a canon-managed change: a non-repo root must never fall through to the caller's repo (git -C "")
NR="$WORK/not-a-repo"; mkdir -p "$NR"; : > "$WORK/b-nr"
newrepo nr-cwd; printf 'agents v2\n' > "$R/AGENTS.md"; n="$(head_count)"
rc=0; out="$(cd "$R" && canon_own_commit "$NR" "chore: canon 9.9.9 install update" "$WORK/b-nr" "$CANON_MANAGED_RE")" || rc=$?
[[ "$rc" == 0 && -z "$out" && "$(head_count)" == "$n" ]] || fail "non-repo: rc=$rc out=[$out] (a commit landed in the caller's repo?)"

# --- fix 2: compaction (no managed regex: path rule) ---
newrepo c1
printf 'mine2\n' > "$R/HANDOFF.md"; printf 'mine2\n' > "$R/notes.txt"    # close's own dirty files, before compaction
before="$WORK/b-c1"; canon_own_snapshot "$R" > "$before"
git -C "$R" rm -q .tickets/old/evid.log; mkdir -p "$R/.tickets/old"; printf 'tgz\n' > "$R/.tickets/old/evidence.tgz"   # what compaction does: delete loose, write the archive
out="$(canon_own_commit "$R" "chore: tkt compact" "$before")"
[[ "$(last_subject)" == "chore: tkt compact" ]] || fail "compact: no commit: $out"
in_last_commit .tickets/old/evid.log || fail "compact: the deletion is not in the commit"
in_last_commit .tickets/old/evidence.tgz || fail "compact: the new evidence.tgz is not in the commit (left untracked, the next close is dirty)"
in_last_commit HANDOFF.md && fail "compact: a close file dirty before was committed"
in_last_commit notes.txt && fail "compact: an unrelated dirty file was committed"
[[ "$out" != *HANDOFF.md* ]] || fail "compact: the close's own dirty file is named in the output: $out"
[[ "$(git -C "$R" status --porcelain -- HANDOFF.md notes.txt | sort)" == $' M HANDOFF.md\n M notes.txt' ]] || fail "compact: close files not left dirty"

newrepo c2
printf '.tickets/\n' > "$R/.gitignore"; git -C "$R" add .gitignore; git -C "$R" commit -qm ignore; git -C "$R" rm -rq --cached .tickets
before="$WORK/b-c2"; canon_own_snapshot "$R" > "$before"
n="$(head_count)"; out="$(canon_own_commit "$R" "chore: tkt compact" "$before")"
[[ "$(head_count)" == "$n" && -z "$out" ]] || fail "compact: an ignored or untracked .tickets gave a commit or a line: [$out]"

# an untracked (not ignored) .tickets/: compaction's new archive stays untracked, never a lone commit into the user's repo
newrepo c5
git -C "$R" rm -rq --cached .tickets; git -C "$R" commit -qm untrack
before="$WORK/b-c5"; canon_own_snapshot "$R" > "$before"
rm "$R/.tickets/old/evid.log"; printf 'tgz\n' > "$R/.tickets/old/evidence.tgz"
n="$(head_count)"; out="$(canon_own_commit "$R" "chore: tkt compact" "$before")"
[[ "$(head_count)" == "$n" && -z "$out" ]] || fail "compact: an untracked .tickets/ got a commit or a line: [$out]"

# a failed "before" snapshot (callers drop the file) commits nothing: an empty one would read as a clean tree and sweep the user's edits
newrepo c6
printf 'user edit\n' > "$R/notes.txt"; git -C "$R" rm -q .tickets/old/evid.log
n="$(head_count)"; out="$(canon_own_commit "$R" "chore: tkt compact" "$WORK/b-c6-missing")"
[[ "$(head_count)" == "$n" && -z "$out" ]] || fail "compact: committed without a before snapshot: [$out]"
rc=0; canon_own_snapshot "$WORK/not-a-repo-c6" >/dev/null 2>&1 || rc=$?
[[ "$rc" != 0 ]] || fail "snapshot: a failed git status returned 0 (callers would keep an empty before file)"

# --- a changed file named like a glob must not pull in the user's own dirty file that the glob matches (security: --literal-pathspecs) ---
newrepo c4
printf 'g\n' > "$R/n*.txt"; git -C "$R" add -A; git -C "$R" commit -qm glob
printf 'user edit\n' > "$R/notes.txt"
before="$WORK/b-c4"; canon_own_snapshot "$R" > "$before"
rm -f "$R/n*.txt"
canon_own_commit "$R" "chore: tkt compact" "$before" >/dev/null
in_last_commit 'n*.txt' || fail "glob path: the changed file n*.txt was not committed"
in_last_commit notes.txt && fail "glob path: the user's dirty notes.txt was committed through the glob"
[[ "$(git -C "$R" status --porcelain -- notes.txt)" == " M notes.txt" ]] || fail "glob path: notes.txt not left dirty"

# --- a refused commit names git's first line, never a silent "could not commit" ---
newrepo c3
printf 'mine3\n' > "$R/HANDOFF.md"; git -C "$R" add HANDOFF.md; git -C "$R" commit -qm handoff
printf '#!/usr/bin/env bash\necho "hook: nope" >&2\nexit 1\n' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
before="$WORK/b-c3"; canon_own_snapshot "$R" > "$before"
git -C "$R" rm -q .tickets/old/evid.log
out="$(canon_own_commit "$R" "chore: tkt compact" "$before")"
[[ "$out" == *"could not commit"*"git: hook: nope"* ]] || fail "refused commit: git's first line is not named: $out"

# --- the real call site: `skills.sh refresh <dir>` (tools/skills/cmd-refresh.sh) commits its refresh with the real VERSION ---
F="$WORK/refresh-proj"; mkdir -p "$F"; git -C "$F" init -q
printf '# Agents\n\n@/nowhere/standards/efficiency.md\n\n\n<!-- AI-SKILLS:BEGIN -->\n<!-- AI-SKILLS:END -->\n' > "$F/AGENTS.md"
git -C "$F" add -A; git -C "$F" commit -qm init
RH="$WORK/refresh-home"; mkdir -p "$RH/tmp"
env -i PATH="$PATH" HOME="$RH" TMPDIR="$RH/tmp" CANON_HOME="$RH/.canon" XDG_CONFIG_HOME="$RH/.config" SKILLS_SH_NO_TTY=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  bash "$ROOT/tools/skills.sh" refresh "$F" </dev/null >"$WORK/refresh.out" 2>&1 || fail "refresh: skills.sh refresh failed: $(tail -n 3 "$WORK/refresh.out")"
want_ver="$(tr -d '[:space:]' < "$ROOT/VERSION")"
[[ "$(git -C "$F" log -1 --format=%s)" == "chore: canon $want_ver install update" ]] || fail "refresh call site: expected 'chore: canon $want_ver install update', got '$(git -C "$F" log -1 --format=%s)'"
[[ "$want_ver" != unknown && -n "$want_ver" ]] || fail "refresh call site: VERSION did not read"
git -C "$F" show --name-only --format= HEAD > "$WORK/last-files"; grep -qx AGENTS.md "$WORK/last-files" || fail "refresh call site: AGENTS.md not in the commit"
[[ -z "$(git -C "$F" status --porcelain)" ]] || fail "refresh call site: tree not clean after the commit"
grep -q "canon: committed" "$WORK/refresh.out" || fail "refresh call site: the commit is not named in the output: $(cat "$WORK/refresh.out")"
[[ -z "$(find "$RH/tmp" -mindepth 1 -print -quit)" ]] || fail "refresh call site: the before-snapshot temp file was left in TMPDIR: $(find "$RH/tmp" -mindepth 1)"

# the same call site on a tree with the user's own uncommitted .gitignore (a canon-managed path): skills.sh refresh must leave it alone and commit nothing
F2="$WORK/refresh-dirty"; mkdir -p "$F2"; git -C "$F2" init -q
printf '# Agents\n\n@/nowhere/standards/efficiency.md\n\n\n<!-- AI-SKILLS:BEGIN -->\n<!-- AI-SKILLS:END -->\n' > "$F2/AGENTS.md"
git -C "$F2" add -A; git -C "$F2" commit -qm init; printf 'node_modules/\n' > "$F2/.gitignore"   # the user's own file, a path canon would own
env -i PATH="$PATH" HOME="$RH" TMPDIR="$RH/tmp" CANON_HOME="$RH/.canon" XDG_CONFIG_HOME="$RH/.config" SKILLS_SH_NO_TTY=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  bash "$ROOT/tools/skills.sh" refresh "$F2" </dev/null >"$WORK/refresh2.out" 2>&1 || fail "refresh (dirty): skills.sh refresh failed: $(tail -n 3 "$WORK/refresh2.out")"
[[ "$(git -C "$F2" log -1 --format=%s)" == init ]] || fail "refresh call site: committed on a tree with the user's own file"
grep -q "not committed" "$WORK/refresh2.out" || fail "refresh call site: the refusal is not named: $(cat "$WORK/refresh2.out")"
[[ "$(git -C "$F2" status --porcelain .gitignore)" == "?? .gitignore" ]] || fail "refresh call site: the user's .gitignore was committed or touched"

# acceptance: update then close, no step between — the refresh and the close's compaction each commit their own writes, so the tree is
# clean and the close's first stamp runs (evidence.sh refuses a dirty tree with 125). Protects: the close's first stamp after `canon update`.
F3="$WORK/refresh-close"; mkdir -p "$F3/.tickets/t-e2e0" "$F3/.tickets/old"; git -C "$F3" init -q
printf '# Agents\n\n@/nowhere/standards/efficiency.md\n\n\n<!-- AI-SKILLS:BEGIN -->\n<!-- AI-SKILLS:END -->\n' > "$F3/AGENTS.md"
printf -- '---\nid: t-e2e0\nstatus: in_progress\n---\n# e2e\n' > "$F3/.tickets/t-e2e0/ticket.md"; printf 'a\n' > "$F3/.tickets/old/evid.log"
git -C "$F3" add -A; git -C "$F3" commit -qm init
env -i PATH="$PATH" HOME="$RH" TMPDIR="$RH/tmp" CANON_HOME="$RH/.canon" XDG_CONFIG_HOME="$RH/.config" SKILLS_SH_NO_TTY=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  bash "$ROOT/tools/skills.sh" refresh "$F3" </dev/null >"$WORK/refresh3.out" 2>&1 || fail "update+close: skills.sh refresh failed: $(tail -n 3 "$WORK/refresh3.out")"
canon_own_snapshot "$F3" > "$WORK/b-f3"
rm "$F3/.tickets/old/evid.log"; printf 'tgz\n' > "$F3/.tickets/old/evidence.tgz"
R="$F3"; canon_own_commit "$F3" "chore: tkt compact" "$WORK/b-f3" >/dev/null
[[ -z "$(git -C "$F3" status --porcelain)" ]] || fail "update+close: tree not clean: $(git -C "$F3" status --porcelain)"
rc=0; (cd "$F3" && bash "$ROOT/tools/evidence.sh" stamp t-e2e0 quick -- true) >"$WORK/stamp3.out" 2>&1 || rc=$?
[[ "$rc" == 0 ]] || fail "update+close: the first stamp exited $rc (125 = dirty tree): $(cat "$WORK/stamp3.out")"

# --- canary: nothing wrote into the pinned home ---
[[ -f "$WORK/home/canary" && "$(ls -A "$WORK/home" | wc -l | tr -d ' ')" == 1 ]] || fail "canary: the test wrote into HOME"

finished=1
echo "canon-update-commit: ok"
