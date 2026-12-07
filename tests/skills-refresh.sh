#!/usr/bin/env bash

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

project="$(make_project)"
tmp_home="$(mktemp -d)"
trap 'rm -rf "$project" "$tmp_home"' EXIT

touch "$tmp_home/.zshrc"
export HOME="$tmp_home"
export SHELL="/bin/zsh"
export PATH="$TOOLS_DIR:$PATH"

# Simulate a pre-t-3832 project: AI-SKILLS table + legacy @-imports in CLAUDE.md/AGENTS.md
cat > "$project/CLAUDE.md" << EOF
@$ROOT/standards/efficiency.md
@$ROOT/skills/sprint/SKILL.md
User content.
EOF

cat > "$project/AGENTS.md" << EOF
@$ROOT/standards/efficiency.md
@$ROOT/skills/sprint/SKILL.md

<!-- AI-SKILLS:BEGIN -->
## Active canon skills
> Managed by \`skills.sh\` — use \`add\`/\`remove\` to change. Source: $ROOT

| Skill | Category | Source |
|-------|----------|--------|
| sprint | dev | $ROOT/skills/sprint/SKILL.md |
<!-- AI-SKILLS:END -->
User AGENTS content.
EOF

# Register the project so refresh has a registry entry
mkdir -p "$tmp_home/.config/canon"
printf '%s\n' "$project" > "$tmp_home/.config/canon/projects"

out="$("$SKILLS" refresh "$project" 2>&1)"
assert_contains "$out" "added the platforms line"   # t-5c4b: the block had none

# Legacy @-imports pruned
assert_count 0 "@$ROOT/standards/efficiency.md" "$project/CLAUDE.md"
assert_count 0 "@$ROOT/skills/sprint/SKILL.md" "$project/CLAUDE.md"
assert_count 0 "@$ROOT/standards/efficiency.md" "$project/AGENTS.md"
assert_count 0 "@$ROOT/skills/sprint/SKILL.md" "$project/AGENTS.md"

# User content preserved
assert_count 1 "User content." "$project/CLAUDE.md"
assert_count 1 "User AGENTS content." "$project/AGENTS.md"

# AI-SKILLS table still present, its old absolute row and "Source: <path>" note made portable once (t-97e2)
assert_count 1 "| sprint | dev | skills/sprint/SKILL.md |" "$project/AGENTS.md"
assert_count 0 "Source: $ROOT" "$project/AGENTS.md"
assert_count 1 "Paths are relative to the canon install." "$project/AGENTS.md"
# t-fcb1: the line canon writes, read from its one owner, tools/skills/agents.sh (PLATFORMS_NOTE)
PN="$(sed -n 's/^PLATFORMS_NOTE="\(.*\)"$/\1/p' "$ROOT/tools/skills/agents.sh")"
[[ "$PN" == "> Platforms: run canon's commands"* ]] || fail "PLATFORMS_NOTE not read from agents.sh: $PN"
# t-5c4b: an existing block gains the platforms line once, under its note (the cksum check below proves a second refresh adds none)
assert_count 1 "$PN" "$project/AGENTS.md"
[[ "$(grep -A1 '^> Managed by `sprint skills`' "$project/AGENTS.md" | tail -1)" == "> Platforms:"* ]] || fail "the platforms line is not under the note"
# t-a844: the old note (it named skills.sh, which no shell but PowerShell runs by that name) is replaced once, never doubled
assert_count 0 '> Managed by `skills.sh`' "$project/AGENTS.md"
assert_count 1 '> Managed by `sprint skills`' "$project/AGENTS.md"
sum_before="$(cksum < "$project/AGENTS.md")"
out="$("$SKILLS" refresh "$project" 2>&1)"
assert_eq "$sum_before" "$(cksum < "$project/AGENTS.md")"
[[ "$out" != *"added the platforms line"* ]] || fail "a refresh of a block that has the line claimed to add it"
# ...and an older wording of the line is replaced, never kept beside the new one
sed -i.bak 's/^> Platforms:.*/> Platforms: old wording./' "$project/AGENTS.md" && rm -f "$project/AGENTS.md.bak"
assert_count 1 "> Platforms: old wording." "$project/AGENTS.md"   # the plant took (t-fcb1: never a vacuous refresh)
"$SKILLS" refresh "$project" >/dev/null
assert_count 0 "old wording" "$project/AGENTS.md"
assert_count 1 "$PN" "$project/AGENTS.md"
# ...but a "> Platforms:" line of the user's own, outside the block, is kept
printf '\n> Platforms: user note.\n' >> "$project/AGENTS.md"
sed -i.bak "s/^> Platforms: run canon's.*/> Platforms: old wording./" "$project/AGENTS.md" && rm -f "$project/AGENTS.md.bak"
assert_count 1 "> Platforms: old wording." "$project/AGENTS.md"   # the in-block line was replaced, the user's kept
"$SKILLS" refresh "$project" >/dev/null
assert_count 1 "> Platforms: user note." "$project/AGENTS.md"
assert_count 1 "$PN" "$project/AGENTS.md"
# ...and a block whose note line is gone still gains it once, inside the block (before its end)
sed -i.bak -e '/^> Managed by `sprint skills`/d' -e "/^> Platforms: run canon's/d" "$project/AGENTS.md" && rm -f "$project/AGENTS.md.bak"
assert_count 0 "$PN" "$project/AGENTS.md"   # the line is really gone before the refresh
"$SKILLS" refresh "$project" >/dev/null
assert_count 1 "$PN" "$project/AGENTS.md"
[[ "$(sed -n '/<!-- AI-SKILLS:BEGIN -->/,/<!-- AI-SKILLS:END -->/p' "$project/AGENTS.md")" == *"$PN"* ]] || fail "the platforms line landed outside the block"
# t-a844: a block written before t-a844 (the portable note naming skills.sh, under the block's heading) gets the current note once, the rows unchanged;
# a line of the user's own outside the block stays, and a second refresh changes nothing
TN="$(sed -n 's/^SKILLS_TABLE_NOTE="\(.*\)"$/\1/p' "$ROOT/tools/skills/agents.sh" | sed 's/\\`/`/g')"
[[ "$TN" == '> Managed by `sprint skills`'* ]] || fail "SKILLS_TABLE_NOTE not read from agents.sh: $TN"
OLDN='> Managed by `skills.sh` — use `add`/`remove` to change. Paths are relative to the canon install.'
awk -v tn="$TN" -v old="$OLDN" '$0 == tn { next } { print } $0 == "## Active canon skills" { print old }' "$project/AGENTS.md" > "$project/AGENTS.md.tmp" && mv "$project/AGENTS.md.tmp" "$project/AGENTS.md"
printf '\n> Managed by `skills.sh` in my own words.\n' >> "$project/AGENTS.md"
assert_count 1 "$OLDN" "$project/AGENTS.md"   # the old note is really there before the refresh
rows_before="$(grep -c '^| ' "$project/AGENTS.md")"
"$SKILLS" refresh "$project" >/dev/null
assert_count 0 "$OLDN" "$project/AGENTS.md"
assert_count 1 "$TN" "$project/AGENTS.md"
assert_count 1 '> Managed by `skills.sh` in my own words.' "$project/AGENTS.md"
assert_eq "$rows_before" "$(grep -c '^| ' "$project/AGENTS.md")"
sum_once="$(cksum < "$project/AGENTS.md")"
"$SKILLS" refresh "$project" >/dev/null
assert_eq "$sum_once" "$(cksum < "$project/AGENTS.md")"

# Symlinks created/repaired by refresh (via cmd_add)
[[ -L "$project/.claude/skills" ]] || fail "expected .claude/skills symlink after refresh"
[[ "$(readlink "$project/.claude/skills")" == "$ROOT/skills" ]] || fail ".claude/skills should point to $ROOT/skills"
[[ -L "$project/.agents/skills" ]] || fail "expected .agents/skills symlink after refresh"

status_output="$("$SKILLS" status "$project")"
assert_contains "$status_output" "sprint                    [ok]"

# --- registered inject skill's @-import is kept in place, not pruned and re-appended (t-bd3e) ---
inj="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$inj"' EXIT
cat > "$inj/AGENTS.md" << AGENTSEOF
# Agents

<!-- AI-SKILLS:BEGIN -->
## Active canon skills
> Managed by \`skills.sh\` — use \`add\`/\`remove\` to change. Source: $ROOT

| Skill | Category | Source |
|-------|----------|--------|
| efficiency | agent-ops | $ROOT/standards/efficiency.md |
| sprint | dev | $ROOT/skills/sprint/SKILL.md |
<!-- AI-SKILLS:END -->
@$ROOT/standards/efficiency.md
User AGENTS content.
AGENTSEOF
line_before="$(grep -nxF "@$ROOT/standards/efficiency.md" "$inj/AGENTS.md" | cut -d: -f1)"
out="$("$SKILLS" refresh "$inj" 2>&1)"
[[ "$out" != *"legacy @-import: @$ROOT/standards/efficiency.md"* ]] || fail "registered efficiency import was pruned"
[ "$(grep -cxF "@$ROOT/standards/efficiency.md" "$inj/AGENTS.md")" -eq 1 ] || fail "efficiency import missing or duplicated"
# kept in place: still the line right after the block (t-5c4b's platforms line, added inside the block, shifts it down by one)
assert_eq "$((line_before + 1))" "$(grep -nxF "@$ROOT/standards/efficiency.md" "$inj/AGENTS.md" | cut -d: -f1)"
assert_eq "<!-- AI-SKILLS:END -->" "$(grep -B1 -xF "@$ROOT/standards/efficiency.md" "$inj/AGENTS.md" | head -1)"

# Same file with CRLF endings (Windows): the import is kept, not pruned, and neither it nor
# @PROMOTED.md is duplicated across two refreshes.
sed 's/$/\r/' "$inj/AGENTS.md" > "$inj/a.tmp" && mv "$inj/a.tmp" "$inj/AGENTS.md"
out="$("$SKILLS" refresh "$inj" 2>&1)"
[[ "$out" != *"legacy @-import: @$ROOT/standards/efficiency.md"* ]] || fail "CRLF: registered efficiency import was pruned"
"$SKILLS" refresh "$inj" >/dev/null 2>&1
[ "$(tr -d '\r' < "$inj/AGENTS.md" | grep -cxF "@$ROOT/standards/efficiency.md")" -eq 1 ] || fail "CRLF: efficiency import duplicated"
[ "$(tr -d '\r' < "$inj/AGENTS.md" | grep -cxF "@PROMOTED.md")" -eq 1 ] || fail "CRLF: @PROMOTED.md duplicated"
# t-5c4b: a CRLF block without the platforms line gains it once, CRLF-ended, and a second refresh neither changes nor claims it
sed -i.bak '/^> Platforms:/d' "$inj/AGENTS.md" && rm -f "$inj/AGENTS.md.bak"
out="$("$SKILLS" refresh "$inj" 2>&1)"
assert_contains "$out" "added the platforms line"
[ "$(grep -c "^> Platforms: run canon's.*"$'\r$' "$inj/AGENTS.md")" -eq 1 ] || fail "CRLF: the platforms line is missing, duplicated or not CRLF-ended"
sum_before="$(cksum < "$inj/AGENTS.md")"
out="$("$SKILLS" refresh "$inj" 2>&1)"
assert_eq "$sum_before" "$(cksum < "$inj/AGENTS.md")"
[[ "$out" != *"added the platforms line"* ]] || fail "CRLF: a refresh of a block that has the line claimed to add it"
# t-a844: a CRLF block's pre-t-a844 note (naming skills.sh) is rewritten once to the current note, still CRLF-ended
sed -i.bak 's/^> Managed by `sprint skills`/> Managed by `skills.sh`/' "$inj/AGENTS.md" && rm -f "$inj/AGENTS.md.bak"
[ "$(grep -c '^> Managed by `skills.sh`' "$inj/AGENTS.md")" -eq 1 ] || fail "CRLF: the old note was not planted"
"$SKILLS" refresh "$inj" >/dev/null 2>&1
[ "$(grep -c '^> Managed by `sprint skills`.*'$'\r$' "$inj/AGENTS.md")" -eq 1 ] || fail "CRLF: the migrated note is missing, duplicated or not CRLF-ended"


# --- t-6541: a project copied from elsewhere: its AGENTS.md row names a copy that is gone, .claude/skills is a real folder without
# sprint and .agents/skills is missing. status names every problem (never one tag over another) and the cause; --json is what
# the board's Projects card reads; refresh fixes all of it. Prod path: skills.sh status / status --json / refresh (the card's Refresh).
cp_proj="$(make_project)"
trap 'rm -rf "$project" "$tmp_home" "$inj" "$cp_proj"' EXIT
"$SKILLS" add sprint "$cp_proj" >/dev/null 2>&1
sed -i.bak 's#| skills/sprint/SKILL.md |#| /gone/canon/skills/sprint/SKILL.md |#' "$cp_proj/AGENTS.md" && rm -f "$cp_proj/AGENTS.md.bak"
grep -qF '/gone/canon/skills/sprint/SKILL.md' "$cp_proj/AGENTS.md" || fail "the test could not plant the stale row: $(grep -F sprint "$cp_proj/AGENTS.md")"
rm -rf "${cp_proj:?}/.claude/skills" "${cp_proj:?}/.agents/skills"; mkdir -p "$cp_proj/.claude/skills/other"
out="$("$SKILLS" status "$cp_proj")"
assert_contains "$out" "sprint                    [broken ref, stale path, missing link .claude/skills, missing link .agents/skills]"
assert_contains "$out" "this project was moved or copied, or canon was installed again"
assert_eq '{"skills":[{"name":"sprint","problems":["broken ref","stale path","missing link .claude/skills","missing link .agents/skills"]}],"issues":4}' "$("$SKILLS" status --json "$cp_proj")"
"$SKILLS" refresh "$cp_proj" >/dev/null 2>&1
assert_eq '{"skills":[{"name":"sprint","problems":[]}],"issues":0}' "$("$SKILLS" status --json "$cp_proj")"
assert_contains "$("$SKILLS" status "$cp_proj")" "sprint                    [ok]"
# review: a registered row that is not a skill folder (efficiency's standards/efficiency.md) has no links to check: it never shows
# a problem Refresh cannot clear
"$SKILLS" add efficiency "$cp_proj" >/dev/null 2>&1
grep -qF 'efficiency' "$cp_proj/AGENTS.md" || fail "the test could not register efficiency"
assert_eq "0" "$("$SKILLS" status --json "$cp_proj" | sed -E 's/.*"issues":([0-9]+).*/\1/')"
assert_contains "$("$SKILLS" status --json "$cp_proj")" '{"name":"efficiency","problems":[]}'
case "$("$SKILLS" status "$cp_proj")" in *"moved or copied"*) fail "a healthy project with efficiency printed the cause line";; esac

# --- t-38ab: a real folder where canon's link belongs (empty, or the copies Windows `ln` makes) is replaced by the link when it
# holds only what canon proved is its own; a project-local entry is never touched; refresh and status agree. Prod path: skills.sh
# refresh / add (what `canon update` runs on every registered project, and the Projects card's Refresh).
RF_DIRS=(/nonexistent-t38ab)
rf_proj() {   # rf_proj: sets RF_NEW to a registered project with sprint linked, then its skills and agents links removed for the case to rebuild
  RF_NEW="$(make_project)"; RF_DIRS+=("$RF_NEW")
  "$SKILLS" add sprint "$RF_NEW" >/dev/null 2>&1
  rm -rf "${RF_NEW:?}/.claude/skills" "${RF_NEW:?}/.agents/skills" "${RF_NEW:?}/.claude/agents"
}
trap 'rm -rf "$project" "$tmp_home" "$inj" "$cp_proj" "${RF_DIRS[@]}"' EXIT
is_link_to() { [[ -L "$1" && "$(readlink "$1")" == "$2" ]]; }
status_ok() { assert_eq '{"skills":[{"name":"sprint","problems":[]}],"issues":0}' "$("$SKILLS" status --json "$1")"; }

# 1. empty real folders become links; a second refresh changes nothing and says so
rf_proj; e1="$RF_NEW"; mkdir -p "$e1/.claude/skills" "$e1/.agents/skills"
"$SKILLS" refresh "$e1" >/dev/null 2>&1
is_link_to "$e1/.claude/skills" "$ROOT/skills" || fail "t-38ab: an empty .claude/skills was not replaced by a link"
is_link_to "$e1/.agents/skills" "$ROOT/skills" || fail "t-38ab: an empty .agents/skills was not replaced by a link"
status_ok "$e1"
"$SKILLS" refresh "$e1" >/dev/null 2>&1
export SKILLS_SH_ASSUME_YES=1   # the install-deny-rules offer is declined without a TTY, and its "[skip] ... not added" line counts as a refresh change
"$SKILLS" refresh "$e1" >/dev/null 2>&1   # settles every one-time change
assert_contains "$("$SKILLS" refresh "$e1" 2>&1)" "All up to date."

# 2. a real folder of byte-identical canon copies (the Windows `ln` copies) becomes a link
rf_proj; e2="$RF_NEW"; mkdir -p "$e2/.claude/skills" "$e2/.agents/skills"
cp -R "$ROOT/skills/sprint" "$e2/.claude/skills/sprint"; cp -R "$ROOT/skills/sprint" "$e2/.agents/skills/sprint"
"$SKILLS" refresh "$e2" >/dev/null 2>&1
is_link_to "$e2/.claude/skills" "$ROOT/skills" || fail "t-38ab: a folder of identical canon copies was not replaced by a link"
status_ok "$e2"

# 2b. the macOS/Linux per-skill layout an older canon made in a real folder (SKILL.md a symlink into canon) is canon's own too
sl="$(make_project)"; RF_DIRS+=("$sl"); "$SKILLS" add sprint "$sl" >/dev/null 2>&1; rm -rf "${sl:?}/.claude/skills" "${sl:?}/.agents/skills"
mkdir -p "$sl/.claude/skills/sprint"; ln -s "$ROOT/skills/sprint/SKILL.md" "$sl/.claude/skills/sprint/SKILL.md"
"$SKILLS" refresh "$sl" >/dev/null 2>&1
is_link_to "$sl/.claude/skills" "$ROOT/skills" || fail "t-38ab: a per-skill folder of symlinks into canon was not replaced by the link"
status_ok "$sl"

# 3. a project-local skill keeps the folder real and byte-identical; canon's skill in it serves reference/ too
rf_proj; e3="$RF_NEW"; mkdir -p "$e3/.claude/skills/mine"; printf 'MINE\n' > "$e3/.claude/skills/mine/SKILL.md"
"$SKILLS" refresh "$e3" >/dev/null 2>&1
[[ ! -L "$e3/.claude/skills" && -d "$e3/.claude/skills" ]] || fail "t-38ab: a folder with a project-local skill must stay a real folder"
assert_eq "MINE" "$(cat "$e3/.claude/skills/mine/SKILL.md")"
[[ -f "$e3/.claude/skills/sprint/reference/start-checklist.md" ]] || fail "t-38ab: sprint's reference/ is not served in the per-skill layout"
status_ok "$e3"

# 4. a stale copy that differs from canon's SKILL.md is left, named, and refresh does not claim all is well
rf_proj; e4="$RF_NEW"; mkdir -p "$e4/.claude/skills/mine" "$e4/.claude/skills/sprint"
printf 'MINE\n' > "$e4/.claude/skills/mine/SKILL.md"; printf 'OLD COPY\n' > "$e4/.claude/skills/sprint/SKILL.md"
"$SKILLS" refresh "$e4" >/dev/null 2>&1   # settles the one-time changes, so the next run is only about the folder
out4="$("$SKILLS" refresh "$e4" 2>&1)"
assert_eq "OLD COPY" "$(cat "$e4/.claude/skills/sprint/SKILL.md")"
assert_contains "$out4" "[needs attention]"
assert_contains "$out4" "stale link .claude/skills"
case "$out4" in *"All up to date."*) fail "t-38ab: refresh said All up to date while status reports a problem";; esac
assert_contains "$("$SKILLS" status "$e4")" "stale link .claude/skills"
assert_contains "$("$SKILLS" status "$e4")" "remove .claude/skills/sprint"   # the skill's own folder, never the whole skills folder (it holds the user's mine/)
assert_contains "$out4" "remove .claude/skills/sprint"

# 5. agents: empty or canon-only real folder -> link; a folder with a user's own file keeps it
rf_proj; e5="$RF_NEW"; mkdir -p "$e5/.claude/agents"
"$SKILLS" refresh "$e5" >/dev/null 2>&1
is_link_to "$e5/.claude/agents" "$ROOT/agents" || fail "t-38ab: an empty .claude/agents was not replaced by a link"
grep -qxF '/.claude/agents' "$e5/.gitignore" || fail "t-38ab: the replacement link .claude/agents is not gitignored (it would be committed)"
rf_proj; e6="$RF_NEW"; mkdir -p "$e6/.claude/agents"; cp "$ROOT"/agents/canon-*.md "$e6/.claude/agents/"
"$SKILLS" refresh "$e6" >/dev/null 2>&1
is_link_to "$e6/.claude/agents" "$ROOT/agents" || fail "t-38ab: a .claude/agents of canon-marked files was not replaced by a link"
rf_proj; e7="$RF_NEW"; mkdir -p "$e7/.claude/agents"; printf 'my own agent\n' > "$e7/.claude/agents/mine.md"
"$SKILLS" refresh "$e7" >/dev/null 2>&1
[[ ! -L "$e7/.claude/agents" && "$(cat "$e7/.claude/agents/mine.md")" == "my own agent" ]] || fail "t-38ab: a user's own agent file or its folder was touched"

# 6. nothing is removed or replaced through a planted link (t-f5e4's rule): .claude is a link to an outside folder holding an empty skills/
rf_proj; e8="$RF_NEW"; out8="$(mktemp -d)"; RF_DIRS+=("$out8"); rm -rf "$e8/.claude"; mkdir -p "$out8/skills"; ln -s "$out8" "$e8/.claude"
"$SKILLS" refresh "$e8" >/dev/null 2>&1 || true
[[ -d "$out8/skills" && ! -L "$out8/skills" ]] || fail "t-38ab: an empty skills/ behind a planted .claude link was replaced or removed"
[[ ! -e "$out8/agents" ]] || fail "t-38ab: a link was made behind a planted .claude link"

# 7. each proof is the ONLY reason a folder is kept (a guard no case fails without is no guard): nothing here may be replaced by the link
keep_real() {   # keep_real <label> <dir that must stay a real folder>
  [[ -d "$2" && ! -L "$2" ]] || fail "t-38ab: $1: a folder canon cannot prove is its own was replaced"
}
k1="$(make_project)"; RF_DIRS+=("$k1"); "$SKILLS" add sprint "$k1" >/dev/null 2>&1; rm -rf "${k1:?}/.claude/skills" "${k1:?}/.agents/skills"
mkdir -p "$k1/.claude/skills/sprint"; printf 'OLD COPY\n' > "$k1/.claude/skills/sprint/SKILL.md"   # a stale copy and nothing else
"$SKILLS" refresh "$k1" >/dev/null 2>&1; keep_real "a differing copy" "$k1/.claude/skills"
assert_eq "OLD COPY" "$(cat "$k1/.claude/skills/sprint/SKILL.md")"
k2="$(make_project)"; RF_DIRS+=("$k2"); "$SKILLS" add sprint "$k2" >/dev/null 2>&1; rm -rf "${k2:?}/.claude/skills" "${k2:?}/.agents/skills"
mkdir -p "$k2/.claude/skills"; cp -R "$ROOT/skills/sprint" "$k2/.claude/skills/sprint"; printf 'my notes\n' > "$k2/.claude/skills/sprint/notes.md"   # identical copy plus the user's own file
"$SKILLS" refresh "$k2" >/dev/null 2>&1; keep_real "a user file inside a canon skill folder" "$k2/.claude/skills"
assert_eq "my notes" "$(cat "$k2/.claude/skills/sprint/notes.md")"
k3="$(make_project)"; RF_DIRS+=("$k3"); "$SKILLS" add sprint "$k3" >/dev/null 2>&1; rm -rf "${k3:?}/.claude/skills" "${k3:?}/.agents/skills"
mkdir -p "$k3/.claude/skills/sprint"; ln -s /etc/hosts "$k3/.claude/skills/sprint/SKILL.md"   # a link that lands outside canon
"$SKILLS" refresh "$k3" >/dev/null 2>&1; keep_real "a link to a file outside canon" "$k3/.claude/skills"
[[ "$(readlink "$k3/.claude/skills/sprint/SKILL.md")" == /etc/hosts ]] || fail "t-38ab: a link outside canon was re-pointed or removed"
k4="$(make_project)"; RF_DIRS+=("$k4"); "$SKILLS" add sprint "$k4" >/dev/null 2>&1; rm -rf "${k4:?}/.claude/skills" "${k4:?}/.agents/skills"
mkdir -p "$k4/.claude/skills"; printf 'a file\n' > "$k4/.claude/skills/sprint"   # a FILE named like a canon skill
"$SKILLS" refresh "$k4" >/dev/null 2>&1; keep_real "a file named like a canon skill" "$k4/.claude/skills"
assert_eq "a file" "$(cat "$k4/.claude/skills/sprint")"
k5="$(make_project)"; RF_DIRS+=("$k5"); "$SKILLS" add sprint "$k5" >/dev/null 2>&1; rm -rf "${k5:?}/.claude/agents"
mkdir -p "$k5/.claude/agents"; printf 'no marker, canon name\n' > "$k5/.claude/agents/canon-reviewer.md"
"$SKILLS" refresh "$k5" >/dev/null 2>&1; keep_real "a canon-named agent file without the marker" "$k5/.claude/agents"
assert_eq "no marker, canon name" "$(cat "$k5/.claude/agents/canon-reviewer.md")"
k6="$(make_project)"; RF_DIRS+=("$k6"); "$SKILLS" add sprint "$k6" >/dev/null 2>&1; rm -rf "${k6:?}/.claude/agents"
mkdir -p "$k6/.claude/agents"; ln -s "$ROOT/agents/canon-reviewer.md" "$k6/.claude/agents/canon-reviewer.md"   # a link, not canon's own copy
"$SKILLS" refresh "$k6" >/dev/null 2>&1; keep_real "an agent file that is a link" "$k6/.claude/agents"
# a child the project already has in a canon skill folder is its own: not replaced, nothing linked inside it
k7="$(make_project)"; RF_DIRS+=("$k7"); "$SKILLS" add sprint "$k7" >/dev/null 2>&1; rm -rf "${k7:?}/.claude/skills" "${k7:?}/.agents/skills"
mkdir -p "$k7/.claude/skills/mine" "$k7/.claude/skills/sprint/reference"; printf 'x\n' > "$k7/.claude/skills/mine/SKILL.md"; printf 'mine\n' > "$k7/.claude/skills/sprint/reference/own.md"
"$SKILLS" refresh "$k7" >/dev/null 2>&1
[[ -d "$k7/.claude/skills/sprint/reference" && ! -L "$k7/.claude/skills/sprint/reference" && "$(cat "$k7/.claude/skills/sprint/reference/own.md")" == mine && ! -e "$k7/.claude/skills/sprint/reference/reference" ]] || fail "t-38ab: a reference/ the project already had was replaced or linked into"
# a name starting with ".." is the user's too (a glob of dir/* and dir/.[!.]* never matched it, so the folder passed as canon-only and the file went)
k8="$(make_project)"; RF_DIRS+=("$k8"); "$SKILLS" add sprint "$k8" >/dev/null 2>&1; rm -rf "${k8:?}/.claude/skills" "${k8:?}/.agents/skills" "${k8:?}/.claude/agents"
mkdir -p "$k8/.claude/skills" "$k8/.claude/agents"; cp -R "$ROOT/skills/sprint" "$k8/.claude/skills/sprint"; printf 'keep\n' > "$k8/.claude/skills/..keep"
cp "$ROOT"/agents/canon-*.md "$k8/.claude/agents/"; printf 'mine\n' > "$k8/.claude/agents/..mine"
"$SKILLS" refresh "$k8" >/dev/null 2>&1
keep_real "an identical copy beside a ..keep file" "$k8/.claude/skills"; assert_eq "keep" "$(cat "$k8/.claude/skills/..keep")"
keep_real "canon's agent files beside a ..mine file" "$k8/.claude/agents"; assert_eq "mine" "$(cat "$k8/.claude/agents/..mine")"
# a canon skill folder that is itself a link leaving the project gets nothing written behind it
k9="$(make_project)"; RF_DIRS+=("$k9"); out9="$(mktemp -d)"; RF_DIRS+=("$out9"); "$SKILLS" add sprint "$k9" >/dev/null 2>&1; rm -rf "${k9:?}/.claude/skills" "${k9:?}/.agents/skills"
mkdir -p "$k9/.claude/skills/mine"; printf 'x\n' > "$k9/.claude/skills/mine/SKILL.md"; printf 'out\n' > "$out9/file"; ln -s "$out9" "$k9/.claude/skills/sprint"
"$SKILLS" refresh "$k9" >/dev/null 2>&1
assert_eq "file" "$(ls -A "$out9" | tr '\n' ' ' | sed 's/ $//')"   # no reference/ or evals/ link planted outside the project
# a name with a newline must not split into fragments judged against the cwd: "SKILL.md\nSKILL.md" made both halves look like canon's files,
# so the folder passed as canon-only and the cwd's own SKILL.md was deleted
k10="$(make_project)"; RF_DIRS+=("$k10"); cwd10="$(mktemp -d)"; RF_DIRS+=("$cwd10"); "$SKILLS" add sprint "$k10" >/dev/null 2>&1; rm -rf "${k10:?}/.claude/skills" "${k10:?}/.agents/skills"
mkdir -p "$k10/.claude/skills"; cp -R "$ROOT/skills/sprint" "$k10/.claude/skills/sprint"; nl_name="$(printf 'SKILL.md\nSKILL.md')"
printf 'mine\n' > "$k10/.claude/skills/sprint/$nl_name"; cp "$ROOT/skills/sprint/SKILL.md" "$cwd10/SKILL.md"
( cd "$cwd10" && "$SKILLS" refresh "$k10" >/dev/null 2>&1 )
keep_real "a user file whose name has a newline" "$k10/.claude/skills"; assert_eq "mine" "$(cat "$k10/.claude/skills/sprint/$nl_name")"
cmp -s "$cwd10/SKILL.md" "$ROOT/skills/sprint/SKILL.md" || fail "t-38ab: a file in the cwd was deleted through a fragment of a split name"
# a clearing that stops part way (a read-only subfolder) leaves the skill served, not "missing link" (skipped as root, where chmod does not block)
if [[ "$(id -u)" != 0 ]]; then
  k11="$(make_project)"; RF_DIRS+=("$k11"); "$SKILLS" add sprint "$k11" >/dev/null 2>&1; rm -rf "${k11:?}/.claude/skills" "${k11:?}/.agents/skills"
  mkdir -p "$k11/.claude/skills"; cp -R "$ROOT/skills/sprint" "$k11/.claude/skills/sprint"; chmod a-w "$k11/.claude/skills/sprint/reference"
  "$SKILLS" refresh "$k11" >/dev/null 2>&1; chmod -R u+w "$k11/.claude/skills"
  [[ -e "$k11/.claude/skills/sprint/SKILL.md" ]] || fail "t-38ab: a removal that stopped part way left sprint without its SKILL.md"
  status_ok "$k11"
fi

# t-fcb1: canon's own AGENTS.md carries exactly the line agents.sh writes (a hand copy cannot drift)
[ "$(tr -d '\r' < "$ROOT/AGENTS.md" | grep -cxF "$PN")" -eq 1 ] || fail "canon's AGENTS.md platforms line differs from PLATFORMS_NOTE"
printf 'skills-refresh: ok\n'
