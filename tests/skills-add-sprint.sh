#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

project="$(make_project)"
tmp_home="$(mktemp -d)"
trap 'rm -rf "$project" "$tmp_home"' EXIT

touch "$tmp_home/.zshrc"
export HOME="$tmp_home"
# t-acfa: skills.sh never registers a project inside the system temp folder ($TMPDIR); this test is about registration, so its
# projects live beside the scratch TMPDIR, not in it.
mkdir "$tmp_home/tmp"; export TMPDIR="$tmp_home/tmp"
reg_project() { local d; d="$(mktemp -d "$tmp_home/proj.XXXXXX")" && git -C "$d" init -q && printf '%s\n' "$d"; }
export SHELL="/bin/zsh"
export PATH="$TOOLS_DIR:$PATH"

printf '# Claude\n' > "$project/CLAUDE.md"
printf '# Agents\n' > "$project/AGENTS.md"

out="$("$SKILLS" add sprint "$project" 2>&1)"
[[ "$out" != *"added the platforms line"* ]] || fail "a new block claimed to add the platforms line to an existing one"   # t-5c4b

assert_dir_exists "$project/.tickets"
# t-7a51: a new project (no .tickets/, no pipeline file before this add) gets the light check on, said once; skills.sh add sprint
assert_contains "$out" "  [sprint]  created canon-config/pipeline.yaml (light check on for small, easy-to-undo changes)"
assert_eq "on" "$("$TOOLS_DIR/pipeline.sh" light --project "$project")"
grep -qF "# light-check: on = fewer close checks" "$project/canon-config/pipeline.yaml" || fail "the seed has no comment saying how to turn it off"
grep -qF 'pipelineLightNote = "# light-check: on = fewer close checks for small changes that are easy to undo (two-way); set it to off to always run every check"' "$ROOT/tools/canon-go/internal/board/pipeline.go" \
  || fail "the seed's comment and the board's pipelineLightNote differ"
note="$(sed -n 's/^const pipelineLightNote = "\(.*\)"$/\1/p' "$ROOT/tools/canon-go/internal/board/pipeline.go")"
assert_eq "$note" "$(sed -n 2p "$project/canon-config/pipeline.yaml")"   # the seed's comment is the board's pipelineLightNote
assert_file_exists "$project/CLAUDE.md"
assert_file_exists "$project/AGENTS.md"

# No @-imports written into project files
assert_count 0 "@$ROOT" "$project/CLAUDE.md"
assert_count 0 "@$ROOT" "$project/AGENTS.md"

# AI-SKILLS table written
assert_count 1 "| sprint | dev | skills/sprint/SKILL.md |" "$project/AGENTS.md"
# t-5c4b: the block carries the platforms line every session loads, right under its note, and the section it points to exists
pline="$(grep '^> Platforms:' "$project/AGENTS.md" || true)"
assert_contains "$pline" "exactly as written, never piped into head, Select-Object, a pager or a filter"
assert_contains "$pline" "run from any shell through their .cmd shims, which start Git Bash; .sh scripts need Git Bash"
[[ "$(grep -A1 '^> Managed by `sprint skills`' "$project/AGENTS.md" | tail -1)" == "$pline" ]] || fail "the platforms line is not under the block's note"
sect="$(sed -n 's/.*efficiency-notes.md › \([A-Za-z ]*\) (canon install).*/\1/p' <<< "$pline")"
grep -qx "## $sect" "$ROOT/standards/efficiency-notes.md" || fail "the platforms line points at a section efficiency-notes.md does not have: '$sect'"

# t-97e2: the table names no machine path, so another install path (another machine: a cloud session, a teammate,
# CI) adding the same skill changes no tracked file. A symlink to this install gives a second SKILLS_ROOT.
assert_count 0 "$ROOT" "$project/AGENTS.md"
git -C "$project" add -A && git -C "$project" -c user.email=t@t -c user.name=t commit -qm base
other="$tmp_home/other-machine"; ln -s "$ROOT" "$other"
"$other/tools/skills.sh" add sprint "$project" >/dev/null
[ -z "$(git -C "$project" status --porcelain)" ] || fail "add from a second install path changed tracked files: $(git -C "$project" status --porcelain)"
assert_contains "$("$SKILLS" status "$project")" "sprint                    [ok]"
"$SKILLS" add sprint "$project" >/dev/null   # point the gitignored links back at this install for the checks below

# Symlinks created
[[ -L "$project/.claude/skills" ]] || fail "expected .claude/skills symlink after add"
[[ "$(readlink "$project/.claude/skills")" == "$ROOT/skills" ]] || fail ".claude/skills should point to $ROOT/skills"
[[ -L "$project/.agents/skills" ]] || fail "expected .agents/skills symlink after add"
[[ "$(readlink "$project/.agents/skills")" == "$ROOT/skills" ]] || fail ".agents/skills should point to $ROOT/skills"

# Re-add is idempotent
"$SKILLS" add sprint "$project" >/dev/null
assert_count 0 "@$ROOT" "$project/CLAUDE.md"
assert_count 1 "| sprint | dev | skills/sprint/SKILL.md |" "$project/AGENTS.md"
[[ -L "$project/.claude/skills" ]] || fail "expected .claude/skills symlink after re-add"
[[ "$(readlink "$project/.claude/skills")" == "$ROOT/skills" ]] || fail ".claude/skills stale after re-add"

status_output="$("$SKILLS" status "$project")"
assert_contains "$status_output" "sprint                    [ok]"

"$SKILLS" add context-check "$project" >/dev/null
assert_count 1 "| context-check | agent-ops | skills/context-check/SKILL.md |" "$project/AGENTS.md"
"$SKILLS" remove context-check "$project" >/dev/null
assert_count 0 "| context-check | agent-ops | skills/context-check/SKILL.md |" "$project/AGENTS.md"
assert_count 1 "| sprint | dev | skills/sprint/SKILL.md |" "$project/AGENTS.md"
[[ -L "$project/.claude/skills" ]] || fail "expected shared .claude/skills symlink to remain while sprint is registered"
[[ -L "$project/.agents/skills" ]] || fail "expected shared .agents/skills symlink to remain while sprint is registered"

set +e
addall_output="$("$SKILLS" addall "$project" 2>&1)"
addall_rc=$?
set -e
[[ "$addall_rc" -ne 0 ]] || fail "expected addall to fail"
assert_contains "$addall_output" "Usage: skills.sh <command> [skill] [project-dir]"

# Project registered in registry
projects_file="$tmp_home/.config/canon/projects"
assert_file_exists "$projects_file"
assert_count 1 "$project" "$projects_file"

# Re-add must not duplicate the registry entry
"$SKILLS" add sprint "$project" >/dev/null
assert_count 1 "$project" "$projects_file"

second_project="$(reg_project)"
printf '# Claude\n' > "$second_project/CLAUDE.md"
printf '# Agents\n' > "$second_project/AGENTS.md"

"$SKILLS" add sprint "$second_project" >/dev/null
assert_count 1 "$project" "$projects_file"
assert_count 1 "$second_project" "$projects_file"
[[ -L "$second_project/.claude/skills" ]] || fail "expected .claude/skills symlink in second_project"
[[ -L "$second_project/.agents/skills" ]] || fail "expected .agents/skills symlink in second_project"

"$SKILLS" remove sprint "$project" >/dev/null
assert_count 0 "$project" "$projects_file"
assert_count 1 "$second_project" "$projects_file"
[[ ! -L "$project/.claude/skills" ]] || fail "expected .claude/skills symlink removed after deregister"
[[ ! -L "$project/.agents/skills" ]] || fail "expected .agents/skills symlink removed after deregister"
[[ -L "$second_project/.claude/skills" ]] || fail "second_project .claude/skills should remain"

"$SKILLS" remove sprint "$second_project" >/dev/null
[[ ! -f "$projects_file" ]] || fail "expected project registry to be removed after last project deregisters"
[[ ! -L "$second_project/.claude/skills" ]] || fail "expected .claude/skills symlink removed from second_project"
[[ ! -L "$second_project/.agents/skills" ]] || fail "expected .agents/skills symlink removed from second_project"

"$SKILLS" remove sprint "$second_project" >/dev/null
[[ ! -f "$projects_file" ]] || fail "expected missing project registry to remain absent"

# --- CLAUDE.md <-> AGENTS.md bridge (ensure_claude_bridge) ---

# Fresh project, no CLAUDE.md at all: add creates it with @AGENTS.md.
bridge_project="$(reg_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project"' EXIT
"$SKILLS" add sprint "$bridge_project" >/dev/null
assert_file_exists "$bridge_project/CLAUDE.md"
assert_eq "@AGENTS.md" "$(cat "$bridge_project/CLAUDE.md")"

# Re-add is idempotent — no duplicate import, file unchanged.
"$SKILLS" add sprint "$bridge_project" >/dev/null
assert_count 1 "@AGENTS.md" "$bridge_project/CLAUDE.md"

# Existing CLAUDE.md that already has @AGENTS.md: byte-identical after add.
bridge_project2="$(reg_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2"' EXIT
printf '@AGENTS.md\n' > "$bridge_project2/CLAUDE.md"
before_hash="$(md5sum "$bridge_project2/CLAUDE.md" | cut -d' ' -f1)"
"$SKILLS" add sprint "$bridge_project2" >/dev/null
after_hash="$(md5sum "$bridge_project2/CLAUDE.md" | cut -d' ' -f1)"
assert_eq "$before_hash" "$after_hash"

# Non-interactive (test harness has no tty): existing CLAUDE.md without
# @AGENTS.md must be left untouched, no hang.
bridge_project3="$(reg_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3"' EXIT
printf '# Custom instructions\n' > "$bridge_project3/CLAUDE.md"
"$SKILLS" add sprint "$bridge_project3" >/dev/null
assert_eq "$(printf '# Custom instructions\n')" "$(cat "$bridge_project3/CLAUDE.md")"

# Real interactive add (simulated tty via python3's pty.fork): answering y appends the import.
run_with_tty() {
  python3 - "$1" "$2" <<'PYEOF'
import os, pty, sys, time

cmd, answer = sys.argv[1], sys.argv[2]
pid, master = pty.fork()
if pid == 0:
    os.environ.pop("SKILLS_SH_NO_TTY", None)  # t-2d74: this child has a real (pseudo) terminal
    os.execvp("/bin/bash", ["/bin/bash", "-c", cmd])
else:
    time.sleep(0.5)
    os.write(master, (answer + "\n").encode())
    try:
        while True:
            if not os.read(master, 4096):
                break
    except OSError:
        pass
    os.waitpid(pid, 0)
PYEOF
}

bridge_project4="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4"' EXIT
printf '# Custom instructions\n' > "$bridge_project4/CLAUDE.md"
run_with_tty "'$SKILLS' add sprint '$bridge_project4'" "y"
assert_count 1 "@AGENTS.md" "$bridge_project4/CLAUDE.md"
assert_contains "$(cat "$bridge_project4/CLAUDE.md")" "# Custom instructions"

# --- PROMOTED.md seeding (t-f65c) ---

promo="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4" "$promo"' EXIT
printf "# Agents\n" > "$promo/AGENTS.md"
"$SKILLS" add sprint "$promo" >/dev/null
assert_file_exists "$promo/PROMOTED.md"
assert_count 1 "<!-- canon:promoted:BEGIN -->" "$promo/PROMOTED.md"
assert_count 1 "<!-- canon:promoted:END -->" "$promo/PROMOTED.md"
[ "$(grep -cxF "@PROMOTED.md" "$promo/AGENTS.md")" -eq 1 ] || fail "expected exactly one @PROMOTED.md line"
[[ ! -e "$promo/LEARNINGS.md" ]] || fail "add sprint must not seed LEARNINGS.md"

# Existing PROMOTED.md content is never overwritten; re-add and refresh stay idempotent.
printf -- '- keep me (t-0000)\n' >> "$promo/PROMOTED.md"
before_hash="$(md5sum "$promo/PROMOTED.md" | cut -d' ' -f1)"
"$SKILLS" add sprint "$promo" >/dev/null
"$SKILLS" refresh "$promo" >/dev/null 2>&1
assert_eq "$before_hash" "$(md5sum "$promo/PROMOTED.md" | cut -d' ' -f1)"
[ "$(grep -cxF "@PROMOTED.md" "$promo/AGENTS.md")" -eq 1 ] || fail "re-add/refresh duplicated @PROMOTED.md"

# A project that added sprint before t-f65c (no PROMOTED.md, no import) is upgraded by refresh.
rm "$promo/PROMOTED.md"
grep -vxF "@PROMOTED.md" "$promo/AGENTS.md" > "$promo/AGENTS.tmp" && mv "$promo/AGENTS.tmp" "$promo/AGENTS.md"
"$SKILLS" refresh "$promo" >/dev/null 2>&1
assert_file_exists "$promo/PROMOTED.md"
[ "$(grep -cxF "@PROMOTED.md" "$promo/AGENTS.md")" -eq 1 ] || fail "refresh did not add @PROMOTED.md"

# canon itself (project_dir == SKILLS_ROOT) is never seeded.
fake_canon="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4" "$promo" "$fake_canon"' EXIT
printf '# Agents\n' > "$fake_canon/AGENTS.md"
SKILLS_ROOT="$fake_canon" bash -c 'source "$1"; source "$2"; ensure_promoted_learnings "$3"' _ "$ROOT/tools/skills/lib.sh" "$ROOT/tools/skills/prompts.sh" "$fake_canon"
[[ ! -e "$fake_canon/PROMOTED.md" ]] || fail "canon's own root must not get PROMOTED.md"
[ "$(grep -cxF "@PROMOTED.md" "$fake_canon/AGENTS.md")" -eq 0 ] || fail "canon's own AGENTS.md must not import PROMOTED.md"

# AGENTS.md without a trailing newline: the import still lands on its own line. Called directly —
# via `add`, skills_table_upsert rewrites AGENTS.md first, so this shape never reaches the hook.
no_nl="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4" "$promo" "$fake_canon" "$no_nl"' EXIT
printf '# Agents' > "$no_nl/AGENTS.md"
SKILLS_ROOT="$ROOT" bash -c 'source "$1"; source "$2"; ensure_promoted_learnings "$3"' _ "$ROOT/tools/skills/lib.sh" "$ROOT/tools/skills/prompts.sh" "$no_nl" >/dev/null
[ "$(grep -cxF "# Agents" "$no_nl/AGENTS.md")" -eq 1 ] || fail "@PROMOTED.md glued onto AGENTS.md's last line"
[ "$(grep -cxF "@PROMOTED.md" "$no_nl/AGENTS.md")" -eq 1 ] || fail "expected @PROMOTED.md on its own line"

# A dangling PROMOTED.md symlink is never written through (would create a file outside the project).
dangle="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4" "$promo" "$fake_canon" "$no_nl" "$dangle"' EXIT
printf '# Agents\n' > "$dangle/AGENTS.md"
ln -s "$dangle/outside/target.md" "$dangle/PROMOTED.md"
mkdir -p "$dangle/outside"
SKILLS_ROOT="$ROOT" bash -c 'source "$1"; source "$2"; ensure_promoted_learnings "$3"' _ "$ROOT/tools/skills/lib.sh" "$ROOT/tools/skills/prompts.sh" "$dangle" >/dev/null
[[ ! -e "$dangle/outside/target.md" ]] || fail "wrote through a dangling PROMOTED.md symlink"

# --- .gitattributes seeding (t-e681) ---
ga_trap() { trap 'rm -rf "$project" "$tmp_home" "$second_project" "$bridge_project" "$bridge_project2" "$bridge_project3" "$bridge_project4" "$promo" "$fake_canon" "$no_nl" "$dangle" '"$*" EXIT; }
ga_seed() { SKILLS_ROOT="$ROOT" bash -c 'source "$1"; source "$2"; ensure_gitattributes "$3"' _ "$ROOT/tools/skills/lib.sh" "$ROOT/tools/skills/prompts.sh" "$1"; }

# Absent: add sprint creates it with the marked block.
ga1="$(make_project)"; ga_trap "$ga1"
printf '# Agents\n' > "$ga1/AGENTS.md"
"$SKILLS" add sprint "$ga1" >/dev/null
assert_file_exists "$ga1/.gitattributes"
for l in "# canon:gitattributes:BEGIN" "*.sh text eol=lf" "# canon:gitattributes:END"; do
  [ "$(grep -cxF -- "$l" "$ga1/.gitattributes")" -eq 1 ] || fail "missing own-line: $l"
done
[[ ! -e "$ga1/LEARNINGS.md" ]] || fail "add sprint must not seed LEARNINGS.md"

# Re-add and refresh: byte-identical.
h="$(md5sum "$ga1/.gitattributes" | cut -d' ' -f1)"
out="$("$SKILLS" add sprint "$ga1" 2>&1)"; "$SKILLS" refresh "$ga1" >/dev/null 2>&1
assert_eq "$h" "$(md5sum "$ga1/.gitattributes" | cut -d' ' -f1)"
[[ "$out" != *".gitattributes"* ]] || fail "re-add should be silent about its own block: $out"

# Existing file, no *.sh rule, no trailing newline: appended, originals intact and in order.
ga2="$(make_project)"; ga_trap "$ga1" "$ga2"
printf '*.png binary\n*.txt text' > "$ga2/.gitattributes"
ga_seed "$ga2" >/dev/null
assert_eq "*.png binary" "$(sed -n 1p "$ga2/.gitattributes")"
assert_eq "*.txt text" "$(sed -n 2p "$ga2/.gitattributes")"
assert_eq "# canon:gitattributes:BEGIN" "$(sed -n 3p "$ga2/.gitattributes")"
[ "$(grep -cxF "*.sh text eol=lf" "$ga2/.gitattributes")" -eq 1 ] || fail "block not appended"

# Existing file with the user's own *.sh rule: untouched, note printed.
ga3="$(make_project)"; ga_trap "$ga1" "$ga2" "$ga3"
printf '*.sh -text\n' > "$ga3/.gitattributes"
h3="$(md5sum "$ga3/.gitattributes" | cut -d' ' -f1)"
out="$(ga_seed "$ga3")"
assert_contains "$out" "already has a *.sh rule"
assert_eq "$h3" "$(md5sum "$ga3/.gitattributes" | cut -d' ' -f1)"

# CRLF file that already has the marker: byte-identical, no second block.
ga4="$(make_project)"; ga_trap "$ga1" "$ga2" "$ga3" "$ga4"
printf '# canon:gitattributes:BEGIN\r\n*.sh text eol=lf\r\n# canon:gitattributes:END\r\n' > "$ga4/.gitattributes"
h4="$(md5sum "$ga4/.gitattributes" | cut -d' ' -f1)"
ga_seed "$ga4" >/dev/null
assert_eq "$h4" "$(md5sum "$ga4/.gitattributes" | cut -d' ' -f1)"

# Existing CRLF file without the marker: the appended block is CRLF too (no mixed endings),
# and git still reads the rule (reviewer finding, t-e681).
ga8="$(make_project)"; ga_trap "$ga1" "$ga2" "$ga3" "$ga4" "$ga8"
printf '*.png binary\r\n' > "$ga8/.gitattributes"
ga_seed "$ga8" >/dev/null
[ "$(grep -vc $'\r$' "$ga8/.gitattributes")" -eq 0 ] || fail "appended block left LF lines in a CRLF .gitattributes"
[ "$(grep -c "canon:gitattributes:BEGIN" "$ga8/.gitattributes")" -eq 1 ] || fail "CRLF append: block missing"
touch "$ga8/x.sh"
assert_contains "$(git -C "$ga8" check-attr eol -- x.sh)" "x.sh: eol: lf"

# canon's own root is never seeded.
ga5="$(make_project)"; ga_trap "$ga1" "$ga2" "$ga3" "$ga4" "$ga5"
SKILLS_ROOT="$ga5" bash -c 'source "$1"; source "$2"; ensure_gitattributes "$3"' _ "$ROOT/tools/skills/lib.sh" "$ROOT/tools/skills/prompts.sh" "$ga5" >/dev/null
[[ ! -e "$ga5/.gitattributes" ]] || fail "canon's own root must not get .gitattributes"

# End-to-end through real git with core.autocrlf=true: the seeded rule keeps a script LF on checkout,
# and without it the same checkout is CRLF (so this assertion can fail).
autocrlf_checkout_has_cr() {   # $1 = repo; commits run.sh, deletes it, checks it out, reports CR count
  git -C "$1" -c core.autocrlf=true add -A >/dev/null 2>&1
  git -C "$1" -c core.autocrlf=true -c user.email=t@t -c user.name=t commit -qm x >/dev/null 2>&1
  rm "$1/run.sh"
  git -C "$1" -c core.autocrlf=true checkout -- run.sh
  tr -cd '\r' < "$1/run.sh" | wc -c | tr -d ' '
}
ga6="$(make_project)"; ga7="$(make_project)"; ga_trap "$ga1" "$ga2" "$ga3" "$ga4" "$ga5" "$ga6" "$ga7"
printf '#!/usr/bin/env bash\necho hi\n' > "$ga6/run.sh"; cp "$ga6/run.sh" "$ga7/run.sh"
ga_seed "$ga6" >/dev/null
assert_eq "0" "$(autocrlf_checkout_has_cr "$ga6")"
[ "$(autocrlf_checkout_has_cr "$ga7")" -gt 0 ] || fail "control: autocrlf checkout without the rule should be CRLF"

# t-5a4b: a folder without git gets no .gitattributes (it has no use for it, and it's a stray file there).
ga8="$(mktemp -d)"; ga_trap "$ga8"
printf '# Agents\n' > "$ga8/AGENTS.md"
"$SKILLS" add sprint "$ga8" >/dev/null
[ ! -e "$ga8/.gitattributes" ] || fail "a folder without git got a .gitattributes"

# t-acfa: a project inside the system temp folder ($TMPDIR) is set up but never registered (the registry is what uninstall walks and
# edits); a registered folder that no longer exists is dropped the next time the registry is written, with one line saying so.
inside_tmp="$(mktemp -d "$TMPDIR/scratch.XXXXXX")"; git -C "$inside_tmp" init -q
printf '# Agents\n' > "$inside_tmp/AGENTS.md"
out="$("$SKILLS" add sprint "$inside_tmp" 2>&1)"
assert_contains "$out" "[registry]  not registered: $(cd "$inside_tmp" && pwd) is in the system temp folder"
[[ ! -f "$projects_file" ]] || ! grep -qxF "$(cd "$inside_tmp" && pwd)" "$projects_file" || fail "a project in TMPDIR was registered"
[[ -e "$inside_tmp/.claude/skills" || -e "$inside_tmp/.agents/skills" ]] || fail "a project in TMPDIR was not set up (only its registration is skipped)"
# ... and with TMPDIR unset, a project in macOS's own temp folder (/var/folders/…/T, from getconf) is refused too
if sys_tmp="$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)" && [[ -n "$sys_tmp" && -d "$sys_tmp" ]]; then
  in_sys="$(mktemp -d "${sys_tmp%/}/canon-acfa.XXXXXX")"; git -C "$in_sys" init -q
  out="$(env -u TMPDIR "$SKILLS" add sprint "$in_sys" 2>&1)"
  [[ "$out" == *"not registered: "*" is in the system temp folder"* ]] || fail "TMPDIR unset: a project in $sys_tmp was not refused: $out"
  ! grep -qxF "$(cd "$in_sys" && pwd)" "$projects_file" 2>/dev/null || fail "TMPDIR unset: a project in the system temp folder was registered"
  rm -rf "$in_sys"
fi
kept="$(reg_project)"; gone="$(reg_project)"
"$SKILLS" add sprint "$kept" >/dev/null; "$SKILLS" add sprint "$gone" >/dev/null
rm -rf "$gone"
fresh="$(reg_project)"
out="$("$SKILLS" add sprint "$fresh" 2>&1)"
assert_contains "$out" "[registry]  dropped 1 entry whose folder no longer exists"
assert_count 0 "$gone" "$projects_file"; assert_count 1 "$kept" "$projects_file"; assert_count 1 "$fresh" "$projects_file"
out="$("$SKILLS" add sprint "$fresh" 2>&1)"
[[ "$out" != *"[registry]  dropped"* ]] || fail "the dropped line printed when nothing was dropped"
# an empty TEMP/TMP must not make the current folder count as temp (a project under the cwd is still registered)
under_cwd="$(reg_project)"
out="$(cd "$tmp_home" && TEMP='' TMP='' "$SKILLS" add sprint "$under_cwd" 2>&1)"
[[ "$out" != *"not registered"* ]] || fail "a project under the cwd was refused as temp: $out"
assert_count 1 "$under_cwd" "$projects_file"
# a hand-edited registry: a blank line is not a vanished folder, and a last line without a newline is kept
{ printf '\n'; grep -vxF "$under_cwd" "$projects_file"; printf '%s' "$under_cwd"; } > "$projects_file.tmp"   # blank first line, no final newline
mv "$projects_file.tmp" "$projects_file"
out="$("$SKILLS" add sprint "$fresh" 2>&1)"
[[ "$out" != *"[registry]  dropped"* ]] || fail "a blank line or an unterminated last line was counted as a vanished folder: $out"
assert_count 1 "$kept" "$projects_file"; assert_count 1 "$under_cwd" "$projects_file"
# ... and on the remove path too (deregister rewrites the file with the removed line as the one it drops)
{ printf '\n'; cat "$projects_file"; } > "$projects_file.tmp" && mv "$projects_file.tmp" "$projects_file"
out="$("$SKILLS" remove sprint "$under_cwd" 2>&1)"
[[ "$out" != *"[registry]  dropped"* ]] || fail "remove counted a blank line as a vanished folder: $out"
assert_count 0 "$under_cwd" "$projects_file"; assert_count 1 "$kept" "$projects_file"

# t-7a51: a project canon already ran in (it has .tickets/), or one with its own pipeline file, gets nothing
old="$(reg_project)"; mkdir "$old/.tickets"; out2="$("$SKILLS" add sprint "$old" 2>&1)"
[[ ! -e "$old/canon-config" && "$out2" != *"created canon-config"* ]] || fail "an existing project got the light check seed"
own="$(reg_project)"; mkdir "$own/canon-config"; printf 'extends: canon-default\noff: [doc-audit]\n' > "$own/canon-config/pipeline.yaml"
"$SKILLS" add sprint "$own" >/dev/null 2>&1
assert_eq "extends: canon-default
off: [doc-audit]" "$(cat "$own/canon-config/pipeline.yaml")"

printf 'skills-add-sprint: ok\n'
