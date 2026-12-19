#!/usr/bin/env bash
# skills-mirror-gitignore — t-f99b: the canon skill mirror (.claude/skills,
# .agents/skills) must never be committed (on Windows a junction is git-visible,
# so committing it makes worktrees/old checkouts serve STALE skills). Verify
# project.sh gitignores + untracks the mirror, and that link_worktree creates a
# link resolving to CURRENT canon.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }

# Fake canon skills source with a marker file.
FAKE_CANON="$(mktemp -d)"
mkdir -p "$FAKE_CANON/skills/sprint"
echo "CURRENT-CANON-MARKER" > "$FAKE_CANON/skills/sprint/SKILL.md"
export SKILLS_ROOT="$FAKE_CANON"

# shellcheck source=tools/skills/lib.sh
source "$ROOT/tools/skills/lib.sh" 2>/dev/null || true
# shellcheck source=tools/skills/project.sh
source "$ROOT/tools/skills/project.sh"

PROJ="$(mktemp -d)"; WT="$(mktemp -d)"
cleanup() { rm -rf "$FAKE_CANON" "$PROJ" "$WT"; }
trap cleanup EXIT

# ── 1. _ensure_mirror_gitignored: gitignore + untrack a previously-committed mirror ──
git -C "$PROJ" init -q
git -C "$PROJ" config user.email t@t; git -C "$PROJ" config user.name t
mkdir -p "$PROJ/.agents/skills/sprint"
echo "STALE" > "$PROJ/.agents/skills/sprint/SKILL.md"       # simulate committed (Windows-junction) contents
git -C "$PROJ" add -A && git -C "$PROJ" commit -qm "committed mirror"

_ensure_mirror_gitignored "$PROJ"

grep -qxF "/.agents/skills" "$PROJ/.gitignore" || fail "gitignore missing /.agents/skills"
grep -qxF "/.claude/skills" "$PROJ/.gitignore" || fail "gitignore missing /.claude/skills"
grep -qxF "/.claude/settings.local.json" "$PROJ/.gitignore" || fail "gitignore missing /.claude/settings.local.json (t-5988: saved approvals can hold a password)"
[ -z "$(git -C "$PROJ" ls-files .agents/skills)" ] || fail "mirror still tracked after untrack"
# idempotent: second run adds no duplicate lines
_ensure_mirror_gitignored "$PROJ" >/dev/null
[ "$(grep -c '/.agents/skills' "$PROJ/.gitignore")" -eq 1 ] || fail "gitignore line duplicated (not idempotent)"

# ── 2. link_worktree: creates a link resolving to CURRENT canon + gitignores ──
git -C "$WT" init -q
link_worktree "$WT" >/dev/null
[ -e "$WT/.agents/skills/sprint/SKILL.md" ] || fail "worktree link does not resolve to canon skills"
[ "$(cat "$WT/.agents/skills/sprint/SKILL.md")" = "CURRENT-CANON-MARKER" ] || fail "worktree link resolves to STALE content, not current canon"
grep -qxF "/.agents/skills" "$WT/.gitignore" || fail "worktree .gitignore missing mirror entry"

# ── 3. link_worktree REPLACES a committed (tracked) stale mirror (t-9e55) ──
# `git worktree add` on a repo that committed the mirror materializes the stale
# copy before the link runs; link_worktree must replace it with a link to CURRENT
# canon, not skip it.
WTC="$(mktemp -d)"
git -C "$WTC" init -q; git -C "$WTC" config user.email t@t; git -C "$WTC" config user.name t
mkdir -p "$WTC/.agents/skills/sprint"
echo "STALE" > "$WTC/.agents/skills/sprint/SKILL.md"          # committed canon mirror (has the marker)
git -C "$WTC" add -A && git -C "$WTC" commit -qm "committed mirror"
link_worktree "$WTC" >/dev/null
_is_dir_link "$WTC/.agents/skills" || fail "committed mirror was not replaced with a link"
[ "$(cat "$WTC/.agents/skills/sprint/SKILL.md")" = "CURRENT-CANON-MARKER" ] || fail "replaced mirror does not resolve to CURRENT canon"
[ -z "$(git -C "$WTC" ls-files .agents/skills)" ] || fail "replaced mirror still tracked"
rm -rf "$WTC"

# ── 4. link_worktree PRESERVES a genuine project-local skills dir (no canon marker) ──
WTP="$(mktemp -d)"
git -C "$WTP" init -q; git -C "$WTP" config user.email t@t; git -C "$WTP" config user.name t
mkdir -p "$WTP/.agents/skills/myproj"
echo "PROJECT-LOCAL" > "$WTP/.agents/skills/myproj/thing.md"  # tracked, but NO sprint/SKILL.md marker
git -C "$WTP" add -A && git -C "$WTP" commit -qm "project-local skills"
link_worktree "$WTP" >/dev/null
_is_dir_link "$WTP/.agents/skills" && fail "project-local skills dir was wrongly replaced with a link"
[ "$(cat "$WTP/.agents/skills/myproj/thing.md")" = "PROJECT-LOCAL" ] || fail "project-local content lost"
rm -rf "$WTP"

# ── 5. The board's own worktree link (replace a committed mirror, keep a no-marker dir) is
# TestLinkSkillsIntoWorktreeReplacesCommittedMirror in tools/canon-go/internal/board (t-15d8). ──

# ── 6. t-c433: git must not list the mirror as untracked — as symlinks (macOS/Linux) or real dirs (Windows) ──
mirror_listed() { git -C "$1" status --porcelain --untracked-files=all | grep -E '^\?\? \.(claude|agents)/skills' || true; }
SYM="$(mktemp -d)"; git -C "$SYM" init -q
upsert_skills_symlinks "$SYM" >/dev/null; _ensure_mirror_gitignored "$SYM" >/dev/null
_is_dir_link "$SYM/.claude/skills" && _is_dir_link "$SYM/.agents/skills" || fail "symlink fixture: mirror links not created"
[ -z "$(mirror_listed "$SYM")" ] || fail "symlinked mirror listed by git status: $(mirror_listed "$SYM")"
git -C "$SYM" check-ignore -q .claude/skills && git -C "$SYM" check-ignore -q .agents/skills || fail "git check-ignore misses a symlinked mirror"
[ "$(cat "$SYM/.gitignore")" = "$(printf '/.claude/skills\n/.agents/skills\n/.claude/subagent-runs.jsonl\n/.tickets/*/gate-snapshot.txt*\n/.claude/settings.local.json')" ] || fail "fresh .gitignore content: $(cat "$SYM/.gitignore")"
RD="$(mktemp -d)"; git -C "$RD" init -q
mkdir -p "$RD/.claude/skills/x" "$RD/.agents/skills/x"; echo s > "$RD/.claude/skills/x/f"; echo s > "$RD/.agents/skills/x/f"
_ensure_mirror_gitignored "$RD" >/dev/null
[ -z "$(mirror_listed "$RD")" ] || fail "real-dir mirror listed by git status: $(mirror_listed "$RD")"
# t-ba62: the close's run records are ignored, so a worktree sprint leaves nothing untracked for tkt worktree-reset to refuse
# (prod path: skills.sh add/refresh, then sprint complete in a linked worktree).
mkdir -p "$RD/.tickets/t-ab12"; : > "$RD/.claude/subagent-runs.jsonl"; : > "$RD/.tickets/t-ab12/gate-snapshot.txt"; : > "$RD/.tickets/t-ab12/gate-snapshot.txt.scope"
for f in .claude/subagent-runs.jsonl .tickets/t-ab12/gate-snapshot.txt .tickets/t-ab12/gate-snapshot.txt.scope; do
  git -C "$RD" check-ignore -q "$f" || fail "run record not gitignored: $f"
done
: > "$RD/.tickets/t-ab12/summary.md"; git -C "$RD" check-ignore -q .tickets/t-ab12/summary.md && fail "the ignore line also hides the ticket's own docs"

# ── 7. t-c433: repair an old directory-only line in place; idempotent; no leftover or duplicate ──
RP="$(mktemp -d)"; git -C "$RP" init -q
printf 'node_modules/\n/.claude/skills/\ndist/\n' > "$RP/.gitignore"
_ensure_mirror_gitignored "$RP" >/dev/null
[ "$(cat "$RP/.gitignore")" = "$(printf 'node_modules/\n/.claude/skills\ndist/\n/.agents/skills\n/.claude/subagent-runs.jsonl\n/.tickets/*/gate-snapshot.txt*\n/.claude/settings.local.json')" ] || fail "repaired .gitignore: $(cat "$RP/.gitignore")"
before="$(cksum < "$RP/.gitignore")"; _ensure_mirror_gitignored "$RP" >/dev/null
[ "$(cksum < "$RP/.gitignore")" = "$before" ] || fail "repair is not idempotent"
printf '/.claude/skills/\n/.claude/skills\n' > "$RP/.gitignore"        # both forms already present
_ensure_mirror_gitignored "$RP" >/dev/null
[ "$(grep -c '^/.claude/skills' "$RP/.gitignore")" -eq 1 ] || fail "both forms: expected one slash-less line, got: $(cat "$RP/.gitignore")"
grep -qxF "/.claude/skills/" "$RP/.gitignore" && fail "both forms: directory-only line left behind"

# ── 8. t-c433: a .gitignore with no trailing newline is not corrupted ──
NN="$(mktemp -d)"; git -C "$NN" init -q
printf 'dist/' > "$NN/.gitignore"
_ensure_mirror_gitignored "$NN" >/dev/null
[ "$(cat "$NN/.gitignore")" = "$(printf 'dist/\n/.claude/skills\n/.agents/skills\n/.claude/subagent-runs.jsonl\n/.tickets/*/gate-snapshot.txt*\n/.claude/settings.local.json')" ] || fail "no-trailing-newline .gitignore: $(cat "$NN/.gitignore")"
# t-ba62: an older install's file (mirror lines present, no trailing newline) gets the run-record lines on their own lines
printf '/.claude/skills\n/.agents/skills' > "$NN/.gitignore"; _ensure_mirror_gitignored "$NN" >/dev/null
[ "$(cat "$NN/.gitignore")" = "$(printf '/.claude/skills\n/.agents/skills\n/.claude/subagent-runs.jsonl\n/.tickets/*/gate-snapshot.txt*\n/.claude/settings.local.json')" ] || fail "run-record lines glued to an unterminated line: $(cat "$NN/.gitignore")"

# ── 9. t-c433 end to end through the real client: skills.sh add, then refresh over the old lines ──
E2E="$(mktemp -d)"; E2E_HOME="$(mktemp -d)"
git -C "$E2E" init -q
(
  unset SKILLS_ROOT
  export HOME="$E2E_HOME" SHELL=/bin/zsh SKILLS_SH_NO_TTY=1
  touch "$E2E_HOME/.zshrc"
  "$ROOT/tools/skills.sh" add sprint "$E2E" >/dev/null 2>&1
  [ -z "$(mirror_listed "$E2E")" ] || fail "skills.sh add left the mirror listed: $(mirror_listed "$E2E")"
  printf '/.claude/skills/\n/.agents/skills/\n' > "$E2E/.gitignore"     # what an older canon wrote
  [ -n "$(mirror_listed "$E2E")" ] || fail "fixture: the old directory-only lines should leave the symlinks listed"
  "$ROOT/tools/skills.sh" refresh "$E2E" >/dev/null 2>&1
  [ -z "$(mirror_listed "$E2E")" ] || fail "skills.sh refresh did not repair the old lines: $(mirror_listed "$E2E")"
)
# ── 10. t-ae3b: the "commit .gitignore" hint is for a registration that CHANGED the file, and never reads as a refresh change ──
H="$(mktemp -d)"; H_HOME="$(mktemp -d)"; git -C "$H" init -q; git -C "$H" config user.email t@example.com; git -C "$H" config user.name test
printf 'node_modules/\n' > "$H/.gitignore"; git -C "$H" add .gitignore; git -C "$H" commit -qm base
(
  unset SKILLS_ROOT
  export HOME="$H_HOME" SHELL=/bin/zsh SKILLS_SH_NO_TTY=1
  touch "$H_HOME/.zshrc"
  printf 'wip\n' > "$H/wip.txt"   # t-6a0f: a dirty tree, so the registration cannot commit its own writes and must say so
  out="$("$ROOT/tools/skills.sh" add sprint "$H" 2>&1)"
  [[ "$out" == *"Next: commit .gitignore"* ]] || fail "a registration that changed .gitignore did not say to commit it: $out"
  [[ "$out" == *"canon: not committed: the tree had uncommitted changes before the registration"* ]] || fail "t-6a0f: a dirty tree's refusal is not named: $out"
  rm -f "$H/wip.txt"; git -C "$H" add -A; git -C "$H" commit -qm "canon setup"
  # t-6a0f: on a clean tree the registration commits its own writes (.gitignore among them), so there is nothing to tell the person
  H2="$(mktemp -d)"; git -C "$H2" init -q; git -C "$H2" config user.email t@example.com; git -C "$H2" config user.name test
  printf 'node_modules/\n' > "$H2/.gitignore"; git -C "$H2" add .gitignore; git -C "$H2" commit -qm base
  out="$("$ROOT/tools/skills.sh" add sprint "$H2" 2>&1)"
  [[ "$out" == *"canon: committed"*"chore: canon: register sprint"* ]] || fail "t-6a0f: a clean-tree registration did not commit its own writes: $out"
  [[ "$out" != *"Next: commit .gitignore"* ]] || fail "t-6a0f: a committed .gitignore still got the commit hint: $out"
  [ -z "$(git -C "$H2" status --porcelain)" ] || fail "t-6a0f: the registration left the tree dirty: $(git -C "$H2" status --porcelain)"
  git -C "$H2" show --name-only --format= HEAD > "$H2.files"
  for f in AGENTS.md CLAUDE.md PROMOTED.md canon-config/pipeline.yaml .gitignore; do grep -Fxq -- "$f" "$H2.files" || fail "t-6a0f: the registration commit lacks $f: $(cat "$H2.files")"; done
  rm -f "$H2.files"
  # t-d250: registration and refresh share ONE managed-paths list (they were two lists for one fact)
  [ "$(grep -rhoE 'CANON_(ADD|REFRESH)_MANAGED_RE' "$ROOT/tools" | wc -l | tr -d ' ')" = 0 ] || fail "t-d250: a second managed-paths list is back (CANON_ADD_/CANON_REFRESH_MANAGED_RE)"
  grep -q 'CANON_MANAGED_RE' "$ROOT/tools/skills/cmd-add.sh" && grep -q 'CANON_MANAGED_RE' "$ROOT/tools/skills/cmd-refresh.sh" || fail "t-d250: add and refresh must both use CANON_MANAGED_RE"
  rm -rf "$H2"
  out="$("$ROOT/tools/skills.sh" add sprint "$H" 2>&1)"
  [[ "$out" != *"Next: commit .gitignore"* ]] || fail "a registration that changed nothing still said to commit .gitignore: $out"
  echo 'foo' >> "$H/.gitignore"      # the user's own edit: not canon's to mention, and refresh must stay quiet about it
  out="$("$ROOT/tools/skills.sh" add sprint "$H" 2>&1)"
  [[ "$out" != *"Next: commit .gitignore"* ]] || fail "a registration that changed nothing mentioned the user's own .gitignore edit: $out"
  out="$("$ROOT/tools/skills.sh" refresh "$H" 2>&1)"
  [[ "$out" != *"Next: commit .gitignore"* && "$out" != *"[gitignore]"* ]] || fail "refresh read the user's own .gitignore edit as a canon change: $out"
)
rm -rf "$H" "$H_HOME"
rm -rf "$SYM" "$RD" "$RP" "$NN" "$E2E" "$E2E_HOME"
# ── 11. t-d8af: a .gitignore that ends in NUL bytes (a write cut off by a crash; the user's Windows project) or with no newline:
#        canon's first line starts on its own line, so git reads it. `$(tail -c1)` dropped the NUL and glued the line on. ──
for f in 'x\0\0' 'x' ''; do
  ND="$(mktemp -d)"; git -C "$ND" init -q; mkdir -p "$ND/.claude/skills"; printf "$f" > "$ND/.gitignore"
  _ensure_mirror_gitignored "$ND" >/dev/null
  git -C "$ND" check-ignore -q -- .claude/skills || fail "after a .gitignore of '$f', .claude/skills is not ignored: $(od -c "$ND/.gitignore")"
  _ensure_mirror_gitignored "$ND" >/dev/null   # a second run adds nothing (has_line reads past the NUL bytes)
  [ "$(LC_ALL=C grep -acxF /.claude/skills "$ND/.gitignore")" = 1 ] || fail "a second run duplicated canon's line after a .gitignore of '$f'"
  rm -rf "$ND"
done
# the other two callers on a NUL-ended file: _ensure_agents_link_gitignored's line and ensure_blank_sep's separator start on a new line
ND="$(mktemp -d)"; git -C "$ND" init -q; printf 'x\0\0' > "$ND/.gitignore"
_ensure_agents_link_gitignored "$ND" >/dev/null
git -C "$ND" check-ignore -q -- .claude/agents || fail "after a NUL-ended .gitignore, /.claude/agents is not ignored: $(od -c "$ND/.gitignore")"
printf 'x\0' > "$ND/blk"; ensure_blank_sep "$ND/blk"
[ "$(od -An -c "$ND/blk" | tr -d ' \n')" = 'x\0\n\n' ] || fail "ensure_blank_sep on a NUL-ended file: $(od -c "$ND/blk")"
rm -rf "$ND"
# ends_without_newline: true only for a non-empty file whose last byte is not a newline, NUL included (all six tools/skills sites use it)
EW="$(mktemp -d)"
printf 'x\0' > "$EW/nul"; printf 'x' > "$EW/plain"; printf 'x\n' > "$EW/nl"; : > "$EW/empty"
ends_without_newline "$EW/nul" || fail "a NUL-ended file must read as having no final newline"
ends_without_newline "$EW/plain" || fail "a file with no final newline was missed"
! ends_without_newline "$EW/nl" || fail "a newline-ended file read as having none"
! ends_without_newline "$EW/empty" || fail "an empty file must not get a leading newline"
! ends_without_newline "$EW/missing" || fail "a missing file must not get a leading newline"
rm -rf "$EW"
# the NUL-blind idiom itself ([ -n "$(tail -c1 f)" ]) is gone from every tools/skills site, ensure_blank_sep included (reviewer t-d8af)
[ -z "$(git -C "$ROOT" grep -n -e '-n "$(tail -c1' -- tools/skills)" ] || fail "a tools/skills site still reads the last byte with [ -n \"\$(tail -c1 …)\" ]: $(git -C "$ROOT" grep -n -e '-n "$(tail -c1' -- tools/skills)"

echo "skills-mirror-gitignore: ok"
