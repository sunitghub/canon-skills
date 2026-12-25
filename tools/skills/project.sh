#!/usr/bin/env bash
# tools/skills/project.sh — project registration and symlink management

set -euo pipefail

# shellcheck source=tools/skills/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Return the target of a directory symlink/junction, or empty string if not one.
_read_dir_link() {
  local link="$1"
  if _is_windows; then
    # t-f7e6: the path through an environment variable, never the command text (a ' in a folder name would run as PowerShell)
    CANON_LINK_PATH="$(cygpath -w "$link")" powershell.exe -NoProfile -Command \
      '$i=Get-Item -LiteralPath $env:CANON_LINK_PATH -EA SilentlyContinue; if($i){$i.Target}' \
      2>/dev/null | tr -d '\r\n' | cygpath -u -f - 2>/dev/null || true
  else
    readlink "$link"
  fi
}

# t-f5e4's _under_link / _not_regular and _is_dir_link live in tools/platform-lib.sh (t-f7e6: one copy for every writer).

# ── t-d816: which entries of .claude/skills and .agents/skills are canon's. canon untracks, replaces or deletes an entry only when that
# entry is itself shown to be a copy of canon's; everything else is the project's. Same rules as tools/canon-go/internal/common/worktreelinks.go, held
# by tests/worktree-links-parity.sh. ──

# _say_once <key> <line>: one command reaches the same folder once per dependency (cmd_add); each thing is said once.
_SKILLS_SAID=$'\n'
_say_once() {
  local key="${1//$'\n'/?}"
  case "$_SKILLS_SAID" in *$'\n'"$key"$'\n'*) return 0 ;; esac
  _SKILLS_SAID="$_SKILLS_SAID$key"$'\n'
  printf '  %s\n' "${2//[[:cntrl:]]/?}"
}
_skills_git() { local dir="$1"; shift; LC_ALL=C git --literal-pathspecs -C "$dir" "$@"; }
_is_tracked() { [ -n "$(_skills_git "$1" ls-files -- "$2" 2>/dev/null)" ]; }

# _skill_front < SKILL.md: sets FM_NAME and FM_CATEGORY (1 when the frontmatter has a category: line). Reads CRLF as LF, starts no process
# (a project can hold hundreds of skills). Returns 1 when there is no closed frontmatter.
_skill_front() {
  local l first=1 named=0
  FM_NAME="" FM_CATEGORY=0
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l%$'\r'}"
    if [ "$first" = 1 ]; then [ "$l" = "---" ] || return 1; first=0; continue; fi
    case "$l" in
      ---) return 0 ;;
      name:*)
        [ "$named" = 0 ] || continue
        named=1; l="${l#name:}"; l="${l#"${l%%[! 	]*}"}"; FM_NAME="${l%"${l##*[! 	]}"}" ;;
      category:*) FM_CATEGORY=1 ;;
    esac
  done
  return 1
}
_canon_has_skill() {   # <name>: exactly a folder of canon's skills/ (a case-insensitive disk would also accept another spelling)
  local c
  for c in "$SKILLS_ROOT"/skills/*/; do
    c="${c%/}"; [ "${c##*/}" = "$1" ] && [ -f "$c/SKILL.md" ] && return 0
  done
  return 1
}
_canon_shape() {   # <skills folder> <name>: the checks on one entry
  local e="$1/$2"
  _canon_has_skill "$2" && [ -d "$e" ] && [ ! -L "$e" ] && [ -f "$e/SKILL.md" ] && [ ! -L "$e/SKILL.md" ] || return 1
  { _skill_front < "$e/SKILL.md"; } 2>/dev/null && [ "$FM_NAME" = "$2" ] && [ "$FM_CATEGORY" = 1 ] || return 1
  ! _is_dir_link "$e" </dev/null   # last: it starts PowerShell on Windows, which must not read a caller's list of entries
}
# _canon_copy <skills folder> <name>: a committed copy of canon's skill, beside a sprint that is one too
_canon_copy() { _canon_shape "$1" "$2" && { [ "$2" = sprint ] || _canon_shape "$1" sprint; }; }

# _link_path <link>: where the link points, one hop: its target's folder is resolved, its last part is not. A part that does not exist stays as written.
_link_path() {
  local t d rest=""
  if [ -L "$1" ]; then t="$(readlink "$1")"; else t="$(_read_dir_link "$1")"; fi
  [ -n "$t" ] || return 1
  case "$t" in /*|[A-Za-z]:*) ;; *) t="$(dirname "$1")/$t" ;; esac
  while [ "${t%/}" != "$t" ] && [ -n "${t%/}" ]; do t="${t%/}"; done
  d="$t"
  case "${t##*/}" in .|..) ;; *) d="${t%/*}"; rest="/${t##*/}" ;; esac
  until [ -d "${d:-/}" ]; do
    case "$d" in */*) rest="/${d##*/}$rest"; d="${d%/*}" ;; *) return 1 ;; esac
  done
  d="$(cd -P "${d:-/}" && pwd -P)" || return 1
  printf '%s%s\n' "${d%/}" "$rest"
}
# _canon_link <skills folder> <name>: a link into canon's skills/, or a real folder whose SKILL.md is one. It always serves today's canon.
_canon_link() {
  local e="$1/$2" p root
  if [ -L "$e" ] || _is_dir_link "$e" </dev/null; then p="$(_link_path "$e")" || return 1
  elif [ -L "$e/SKILL.md" ]; then p="$(_link_path "$e/SKILL.md")" || return 1
  else return 1; fi
  root="$(cd -P "$SKILLS_ROOT/skills" 2>/dev/null && pwd -P)" || return 1
  case "$p" in "$root"/*) return 0 ;; esac
  return 1
}
# _project_folder_link <link> <project>: 0 when a skills folder that is itself a link is the project's: it leads inside the project, or to
# something that is not a canon skills folder. A link to canon's, today's or an older install's, or one that dangles outside, is not.
# _older_install_link <link text> — canon_current_path, with the canon home matched as a folder, not as text: SKILLS_ROOT is the
# resolved path, while a link may spell the same home through a symlink (macOS /var).
_older_install_link() {
  local raw="$1" home="${SKILLS_ROOT%/current}" a="$1"
  while case "$a" in /?*) true ;; *) false ;; esac; do   # absolute only, as in Go
    [ "$a" -ef "$home" ] && { raw="$home${raw#"$a"}"; break; }
    a="${a%/*}"
  done
  canon_current_path "$raw" >/dev/null
}
_project_folder_link() {
  local p root proj
  p="$(_link_path "$1")" || return 1
  root="$(cd -P "$SKILLS_ROOT" 2>/dev/null && pwd -P)" || return 1
  [ "$p" != "$root/skills" ] || return 1
  _older_install_link "$(_read_dir_link "$1")" && return 1
  proj="$(cd -P "$2" 2>/dev/null && pwd -P)" || return 1
  case "$p" in "${proj%/}"/*)
    [ "${p##*/}" = skills ] && [ -f "${p%/*}/tools/skills.sh" ] && _canon_shape "$p" sprint && return 1   # a canon install kept inside it
    return 0 ;;
  esac
  [ -e "$p" ] && ! _canon_shape "$p" sprint
}
_say_folder_link() { _say_once "$1|$2" "[skills] $2 is the project's own link, not canon's — left as is; canon's skills may be missing there"; }

# _say_kept <project> <folder> <name>: name an entry that looks like canon's but is not shown to be. Silent for the project's other skills.
_say_kept() {
  local dir="$1" rel="$2" n="$3" e="$1/$2/$3"
  if _canon_has_skill "$n"; then
    _canon_link "$dir/$rel" "$n" && return 0
    _say_once "$dir|$rel/$n" "[skills] $rel/$n has the name of a canon skill but is not shown to be canon's copy — left as is"
  elif [ -f "$e/SKILL.md" ] && { _skill_front < "$e/SKILL.md"; } 2>/dev/null && [ "$FM_CATEGORY" = 1 ] \
       && _canon_shape "$dir/$rel" sprint && _is_tracked "$dir" "$rel/$n"; then
    _say_once "$dir|$rel/$n" "[skills] $rel/$n: canon has no skill of that name now — left as is"
  fi
  return 0
}
# _untrack_path <project> <path> [remove]: take one path out of git and say so, or say that it failed. With `remove` the files go too: git
# deletes only what it tracks, never through a link, and refuses when a file has changes that are in no commit.
_untrack_path() {
  local err rm=(rm -r --quiet)
  [ "${3:-}" = remove ] || rm+=(--cached)
  if err="$(_skills_git "$1" "${rm[@]}" -- "$2" 2>&1)"; then
    _say_once "$1|$2" "[gitignore] untracked previously-committed mirror: $2"
  else
    _say_once "$1|$2" "[gitignore] could not untrack $2 — left as is (git: ${err%%$'\n'*})"
    return 1
  fi
}
# _git_holds_all <project> <path>: 0 when git tracks every file under <path>, so deleting it loses nothing. Not so for an untracked or ignored
# file, a nested repository, a file whose edits git was told not to look at, or (Windows) a junction, which a delete would follow.
_git_holds_all() {
  local out d
  out="$(_skills_git "$1" ls-files -v -s -- "$2" 2>/dev/null)" && [ -n "$out" ] || return 1
  ! grep -qv '^H 1[02]0' <<< "$out" || return 1
  out="$(_skills_git "$1" ls-files --others -- "$2" 2>/dev/null)" && [ -z "$out" ] || return 1
  out="$(find "$1/$2" -name .git 2>/dev/null)" && [ -z "$out" ] || return 1   # git never lists a .git as untracked
  if _is_windows; then
    while IFS= read -r -d '' d; do ! _is_dir_link "$d" </dev/null || return 1; done < <(find "$1/$2" -mindepth 1 -type d -print0 2>/dev/null)
  fi
  return 0
}

# _untrack_canon_copies <project> <folder>: untrack a committed mirror of canon's skills, entry by entry. Deletes nothing on disk.
_untrack_canon_copies() {
  local dir="$1" rel="$2" link="$1/$2" e copies=()
  if _is_dir_link "$link"; then
    if _project_folder_link "$link" "$dir"; then _say_folder_link "$dir" "$rel"; else _untrack_behind_link "$dir" "$rel"; fi
    return 0
  fi
  [ -d "$link" ] || return 0
  while IFS= read -r -d '' e; do
    e="${e##*/}"
    if ! _canon_copy "$link" "$e"; then _say_kept "$dir" "$rel" "$e"
    elif _is_tracked "$dir" "$rel/$e"; then copies+=("$e"); fi
  done < <(find "$link" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  [ "${#copies[@]}" -gt 0 ] || return 0
  for e in "${copies[@]}"; do _untrack_path "$dir" "$rel/$e" || true; done
}
# _untrack_behind_link: the folder is canon's link. Files git still tracks under it (a Windows junction that was committed, or a mirror a link
# replaced) are not what the link shows, so each entry is judged by what git holds.
_untrack_behind_link() {
  local dir="$1" rel="$2" rec mode sha path name names="" proven=" " links=" "
  while IFS= read -r -d '' rec; do
    path="${rec#*$'\t'}"; mode="${rec%% *}"; sha="${rec#* }"; sha="${sha%% *}"
    if [ "$path" = "$rel" ]; then
      # canon writes absolute links: a relative one is the project's own, whose place canon's link took earlier
      rec="$(_skills_git "$dir" cat-file blob "$sha" 2>/dev/null)" || return 0
      case "$rec" in /*|[A-Za-z]:*) ;; *) [ "$rec" = "$(_read_dir_link "$dir/$rel")" ] || { _say_folder_link "$dir" "$rel"; return 0; } ;; esac
      _untrack_path "$dir" "$rel" || true
      return 0
    fi
    name="${path#"$rel"/}"; name="${name%%/*}"
    _canon_has_skill "$name" || continue
    case " $names" in *" $name "*) ;; *) names="$names$name " ;; esac   # canon's own names hold no space
    [ "$path" = "$rel/$name/SKILL.md" ] || continue
    case "$mode" in
      120000) links="$links$name " ;;
      100*) if _skill_front < <(_skills_git "$dir" cat-file blob "$sha" 2>/dev/null) && [ "$FM_NAME" = "$name" ] && [ "$FM_CATEGORY" = 1 ]; then
              proven="$proven$name "; fi ;;
    esac
  done < <(_skills_git "$dir" ls-files -s -z -- "$rel" 2>/dev/null)
  for name in $names; do
    if [[ "$proven" == *" $name "* && "$proven" == *" sprint "* ]]; then _untrack_path "$dir" "$rel/$name" || true
    elif [[ "$links" != *" $name "* ]]; then
      _say_once "$dir|$rel/$name" "[skills] $rel/$name is committed with the name of a canon skill but is not shown to be canon's copy — left as is"
    fi
  done
}

# _prune_empty <dir>: remove <dir> and the folders in it when no file is left. rmdir refuses anything else.
_prune_empty() { [ ! -d "$1" ] || [ -L "$1" ] || find "$1" -depth -type d -exec rmdir {} \; 2>/dev/null || true; }

# _link_worktree_folder <worktree> <folder> <canon's skills>: a real skills folder in a worktree. `git worktree add` brings back whatever was
# committed, so canon's copies there are stale (t-9e55): each is replaced by a link to canon's skill, or the folder by one link when it holds
# nothing else. The project's entries stay. Everything is decided before anything changes: a copy is known by the sprint copy beside it.
_link_worktree_folder() {
  local wt="$1" rel="$2" target="$3" link="$1/$2" e all=1 copies=() sprint="" linked=() done_=()
  git -C "$wt" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  while IFS= read -r -d '' e; do
    e="${e##*/}"
    if ! _canon_copy "$link" "$e"; then
      all=0
      if _canon_has_skill "$e" && [ ! -L "$link/$e" ] && _canon_link "$link" "$e"; then linked+=("$e"); fi
      _say_kept "$wt" "$rel" "$e"
    elif ! _git_holds_all "$wt" "$rel/$e"; then
      all=0; _say_once "$wt|$rel/$e" "[skills] $rel/$e holds files that git does not track — left as is"
    elif [ "$e" = sprint ]; then sprint=1
    else copies+=("$e"); fi
  done < <(find "$link" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  [ -z "$sprint" ] || copies+=(sprint)   # last: a run cut short here still finds the proof for the rest
  if [ "${#copies[@]}" -gt 0 ]; then
    for e in "${copies[@]}"; do if _untrack_path "$wt" "$rel/$e" remove; then done_+=("$e"); else all=0; fi; done
  fi
  if [ "${#done_[@]}" -gt 0 ]; then
    if [ "$all" = 1 ]; then _prune_empty "$link"; fi
    if [ "$all" = 1 ] && [ ! -e "$link" ]; then
      mkdir -p "$(dirname "$link")"; _create_dir_link "$target" "$link"
      echo "  [worktree-link] replaced committed mirror: $link -> $target"
      return 0
    fi
    mkdir -p "$link"   # git removes a folder it emptied
    for e in "${done_[@]}"; do
      _prune_empty "$link/$e"
      [ -e "$link/$e" ] || [ -L "$link/$e" ] || _create_dir_link "$target/$e" "$link/$e"
    done
  fi
  # a project's per-skill folder with only SKILL.md linked: the rest of canon's skill (reference/) is linked too, as in a main checkout (t-38ab)
  if [ "${#linked[@]}" -gt 0 ]; then for e in "${linked[@]}"; do _link_skill_children "$link/$e" "$target/$e"; done; fi
  return 0
}

# t-f99b: the skill mirror (.claude/skills, .agents/skills) is a LOCAL link to
# canon's skills — it must never be committed. On Windows a junction is
# git-visible (git tracks its CONTENTS as files), so a consumer `git add -A`
# would commit stale copies that a worktree/old checkout then serves (this
# masked t-720c). Ensure the project gitignores the mirror dirs, and untrack
# canon's copies in them if a prior commit already captured them (t-d816: never
# the project's own skills). Only the two mirror dirs, never the parent
# .claude/.agents (which may hold other tracked config). No-op when the project
# isn't a git work tree. Second argument `lines`: only the ignore lines, for
# link_worktree, which has already dealt with the folders.
_ensure_mirror_gitignored() {
  local project_dir="$1"
  git -C "$project_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  local gi entry tmp
  gi="$(_ignore_file "$project_dir")"
  if _not_regular "$gi"; then echo "  [gitignore] $gi is not a regular file — left as is"; return 0; fi
  # t-c433: no trailing slash — git treats a symlink as a file, so "/.claude/skills/" (directories only) never
  # matched the link on macOS/Linux; the slash-less form matches a symlink, a directory and a Windows junction.
  for entry in "/.claude/skills" "/.agents/skills"; do
    # The directory-only line an earlier canon wrote: replace it in place, or drop it if the slash-less line exists.
    if has_line "$entry/" "$gi"; then
      tmp="$(mktemp)"
      HAVE="$(has_line "$entry" "$gi" && echo 1 || echo 0)" E="$entry" awk 'BEGIN { e = ENVIRON["E"] }
        { l = $0; sub(/\r$/, "", l) } l == e "/" { if (ENVIRON["HAVE"] == "0") print e; next } { print }' "$gi" > "$tmp"
      cat "$tmp" > "$gi"; rm -f "$tmp"
      echo "  [gitignore] $entry (replaced $entry/)"
    fi
    if ! has_line "$entry" "$gi"; then
      ends_without_newline "$gi" && echo >> "$gi"
      printf '%s\n' "$entry" >> "$gi"
      echo "  [gitignore] $entry"
    fi
    [ "${2:-}" = lines ] || _untrack_canon_copies "$project_dir" "${entry#/}"
  done
  # t-ba62: the close's run records (the gates' run log, gate-snapshot.sh's snapshot and scope) are never committed; left
  # untracked in a worktree they made `tkt worktree-reset` refuse. Added only, never untracked from an earlier commit.
  # t-5988: Claude Code saves the commands a user approves, with any password in them, in .claude/settings.local.json; committed, it publishes them.
  for entry in "/.claude/subagent-runs.jsonl" "/.tickets/*/gate-snapshot.txt*" "/.claude/settings.local.json"; do
    if ! has_line "$entry" "$gi"; then
      ends_without_newline "$gi" && echo >> "$gi"
      printf '%s\n' "$entry" >> "$gi"
      echo "  [gitignore] $entry"
    fi
  done
}

# t-c774: canon's close-gate agent definitions (agents/canon-reviewer.md, canon-evaluator.md) give the
# gates a fixed model floor, effort and tool list. No .claude/agents -> link the folder to canon's (a
# junction on Windows); a project's own real folder -> copy the canon-*.md files in, refreshed when
# canon's differ. A same-named file without the canon:agent marker, or a link the user pointed
# elsewhere, is never touched.
_is_canon_agents_dir() { [ -f "$1/canon-reviewer.md" ] && grep -qF "canon:agent" "$1/canon-reviewer.md"; }

upsert_gate_agents() {
  local project_dir="$1" target="$SKILLS_ROOT/agents"
  local link="$project_dir/.claude/agents" cur src dst
  [ -d "$target" ] || return 0
  if _under_link "$project_dir" "$link"; then echo "  [agents]  $link is under a link — left as is"; return 0; fi
  # canon's own root is linked too (like its .claude/skills), so canon's own closes run its gates.
  mkdir -p "$project_dir/.claude"
  if _is_dir_link "$link"; then
    cur="$(_read_dir_link "$link")"
    [ "$cur" = "$target" ] && { _ensure_agents_link_gitignored "$project_dir"; return 0; }
    if [ ! -d "$cur" ] || _is_canon_agents_dir "$cur"; then
      _create_dir_link "$target" "$link"
      echo "  [agents]  updated link: $link"
      _ensure_agents_link_gitignored "$project_dir"
    else
      echo "  [agents]  $link links elsewhere (not canon) — left as is; gates fall back to Plan"
    fi
  elif [ -d "$link" ] && _canon_only_agents_dir "$link" && _remove_canon_only_dir "$link"; then
    # t-38ab: empty, or only canon's own marked files: the link, not copies that age between refreshes
    _create_dir_link "$target" "$link"
    echo "  [agents]  replaced a folder of canon's own files with a link: $link"
    _ensure_agents_link_gitignored "$project_dir"
  elif [ -d "$link" ]; then
    for src in "$target"/canon-*.md; do
      dst="$link/$(basename "$src")"
      if _not_regular "$dst"; then
        echo "  [agents]  $dst is not a regular file — left as is"
        continue
      fi
      if [ -e "$dst" ] && ! grep -qF "canon:agent" "$dst"; then
        echo "  [agents]  $dst exists and is not canon-managed — left as is"
        continue
      fi
      if [ ! -e "$dst" ] || ! cmp -s "$src" "$dst"; then
        cp "$src" "$dst"
        echo "  [agents]  copied: $dst"
      fi
    done
  elif [ -e "$link" ] || [ -L "$link" ]; then
    echo "  [agents]  $link is not a directory — left as is; gates fall back to Plan"
  else
    _create_dir_link "$target" "$link"
    echo "  [agents]  created link: $link"
    _ensure_agents_link_gitignored "$project_dir"
  fi
  return 0
}

# Only canon's own link or canon-marked copies; a user's files and folder stay.
remove_gate_agents() {
  local project_dir="$1" link="$1/.claude/agents" f
  if _is_dir_link "$link"; then
    if [ "$(_read_dir_link "$link")" = "$SKILLS_ROOT/agents" ]; then
      _remove_dir_link "$link"
      echo "  [agents]  removed link: $link"
    fi
  elif [ -d "$link" ]; then
    for f in "$link"/canon-*.md; do
      [ -f "$f" ] && grep -qF "canon:agent" "$f" || continue
      rm "$f"
      echo "  [agents]  removed: $f"
    done
  fi
  return 0
}

# _is_linked_worktree <dir> — git's own folder differs from the repository's common one only in a linked worktree; a
# submodule or a --separate-git-dir checkout also has a .git FILE but is a main checkout.
_is_linked_worktree() {
  local both
  both="$(git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)" || return 1
  [ "$(printf '%s\n' "$both" | sed -n 1p)" != "$(printf '%s\n' "$both" | sed -n 2p)" ]
}
# _ignore_file <dir> — t-74d8 (user's choice): where <dir>'s ignore lines go. In a linked worktree git's own info/exclude,
# untracked and shared by the repository's worktrees, so linking never leaves a .gitignore change on a sprint's branch (one
# blocked `tkt land --finish`); in a main checkout (a submodule and a --separate-git-dir one too) the project's .gitignore.
# Same rule as the Go side (internal/common/worktreelinks.go ignoreFile), held by tests/worktree-links-parity.sh.
_ignore_file() {
  local dir="$1" p
  if _is_linked_worktree "$dir"; then
    p="$(git -C "$dir" rev-parse --git-path info/exclude 2>/dev/null)"
    if [ -n "$p" ]; then
      case "$p" in /*|[A-Za-z]:*) ;; *) p="$dir/$p" ;; esac
      mkdir -p "$(dirname "$p")"
      printf '%s\n' "$p"; return 0
    fi
  fi
  printf '%s\n' "$dir/.gitignore"
}
# A linked .claude/agents is local (like the skills mirror, t-f99b) and must never be committed.
_ensure_agents_link_gitignored() {
  # No trailing slash: git treats a symlink as a file, so "/.claude/agents/" (directories only) would not
  # match it on macOS/Linux — only a Windows junction, which git sees as a directory.
  local project_dir="$1" gi entry="/.claude/agents"
  git -C "$project_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  gi="$(_ignore_file "$project_dir")"
  _not_regular "$gi" && return 0
  if ! has_line "$entry" "$gi"; then
    ends_without_newline "$gi" && echo >> "$gi"
    printf '%s\n' "$entry" >> "$gi"
    echo "  [gitignore] $entry"
  fi
  return 0
}

# t-f99b: create the skills link inside a git worktree so it resolves to CURRENT
# canon (never a stale committed copy). Called by the board's createWorktree
# (via `skills.sh link-worktree <path>`) — a git worktree, being gitignored, has
# no mirror of its own otherwise. In a real skills dir only canon's own committed
# copies are replaced (_link_worktree_folder); the project's skills stay.
link_worktree() {
  local wt_dir target link rel e
  wt_dir="$(cd "${1:-}" 2>/dev/null && pwd)" || { echo "link-worktree: no such dir: ${1:-}" >&2; return 1; }
  target="$SKILLS_ROOT/skills"
  for link in "$wt_dir/.claude/skills" "$wt_dir/.agents/skills"; do
    if _under_link "$wt_dir" "$link"; then echo "  [worktree-link] $link is under a link — left as is"; continue; fi
    rel="${link#"$wt_dir"/}"
    if _is_dir_link "$link"; then
      _untrack_canon_copies "$wt_dir" "$rel"
      if _project_folder_link "$link" "$wt_dir"; then _say_folder_link "$wt_dir" "$rel"; continue; fi
      e="$(_read_dir_link "$link")"; [ "${e%/}" = "$target" ] && continue
      _create_dir_link "$target" "$link"
    elif [ -e "$link" ]; then
      _link_worktree_folder "$wt_dir" "$rel" "$target"
      continue
    else
      mkdir -p "$(dirname "$link")"
      _create_dir_link "$target" "$link"
      _untrack_canon_copies "$wt_dir" "$rel"
    fi
    echo "  [worktree-link] $link -> $target"
  done
  upsert_gate_agents "$wt_dir"
  _ensure_mirror_gitignored "$wt_dir" lines
}

# _in_system_temp <dir> — t-acfa: 0 when <dir> is inside the system temp folder: $TMPDIR (on macOS /var/folders/…/T, also when TMPDIR is unset), %TEMP%
# and %TMP% on Windows, where Git Bash's /tmp is that folder too. A project there is a scratch copy (tests, gates), and the registry
# is what uninstall walks and edits, so it is never registered. /tmp and /private/tmp elsewhere stay allowed: people keep demos there.
_in_system_temp() {
  local d t r
  d="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
  # with TMPDIR unset (cron, env -i), macOS's per-user temp folder is still /var/folders/…/T: ask the system for it
  for t in "${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || true)}" "${TEMP:-}" "${TMP:-}"; do
    [ -n "$t" ] || continue
    case "$t" in *\\*|?:*) t="$(cygpath -u "$t" 2>/dev/null)" || continue ;; esac
    r="$(cd "$t" 2>/dev/null && pwd -P)" || continue
    case "$d/" in "${r%/}"/*) return 0 ;; esac
  done
  case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) case "$d/" in /tmp/*) return 0 ;; esac ;; esac
  return 1
}

# _rewrite_projects <line to drop, or ""> [<line to add>] — t-acfa: rewrites the registry without the dropped line and
# without entries whose folder no longer exists, adding <line> once; says how many vanished folders went, only when any did.
_rewrite_projects() {
  local drop="$1" add="${2:-}" tmp p gone=0 seen=0
  mkdir -p "$(dirname "$PROJECTS_FILE")"
  tmp="$(mktemp "$(dirname "$PROJECTS_FILE")/.projects.XXXXXX")" \
    || { echo "  [registry]  could not write $PROJECTS_FILE: the project list is unchanged" >&2; return 0; }
  if [ -f "$PROJECTS_FILE" ]; then
    while IFS= read -r p || [ -n "$p" ]; do
      [ -n "$p" ] || continue
      [ "$p" = "$drop" ] && continue
      if [ ! -d "$p" ]; then gone=$((gone + 1)); continue; fi
      [ "$p" = "$add" ] && seen=1
      printf '%s\n' "$p" >> "$tmp"
    done < "$PROJECTS_FILE"
  fi
  if [ -n "$add" ] && [ "$seen" = 0 ]; then printf '%s\n' "$add" >> "$tmp"; fi
  mv "$tmp" "$PROJECTS_FILE"
  [ -s "$PROJECTS_FILE" ] || rm -f "$PROJECTS_FILE"
  if [ "$gone" -gt 0 ]; then echo "  [registry]  dropped $gone entr$([ "$gone" = 1 ] && echo y || echo ies) whose folder no longer exists"; fi
  return 0
}

register_project() {
  local project_dir
  project_dir="$(cd "$1" 2>/dev/null && pwd)" || return 0
  [[ "$project_dir" == "$SKILLS_ROOT" ]] && return 0
  if _in_system_temp "$project_dir"; then
    echo "  [registry]  not registered: $project_dir is in the system temp folder (uninstall will not touch it)"
    return 0
  fi
  _rewrite_projects "" "$project_dir"
}

deregister_project() {
  local project_dir
  project_dir="$(cd "$1" 2>/dev/null && pwd)" || return 0
  [ -f "$PROJECTS_FILE" ] || return 0
  _rewrite_projects "$project_dir"
}

# t-38ab: a real folder where canon's link belongs (empty, or the copies Windows `ln` makes) may be replaced by the link only when
# everything in it is proven canon's. _canon_only_skills_dir: 0 when <dir> is empty or holds only folders named after a canon skill whose
# files are links into canon or byte-identical to canon's current ones. A project-local skill, a differing (stale) copy, a link
# elsewhere or any other entry makes it 1: nothing is removed.
_canon_only_skills_dir() {
  local dir="$1" e f rel cs t root_p
  [ -d "$dir" ] && ! _is_dir_link "$dir" || return 1
  root_p="$(cd -P "$SKILLS_ROOT" 2>/dev/null && pwd -P)" || root_p="$SKILLS_ROOT"
  while IFS= read -r -d '' e; do   # find -print0, not a glob ("$dir"/.[!.]* never matches "..x") and not lines (a name with a newline splits into fragments judged against the cwd)
    cs="$SKILLS_ROOT/skills/$(basename "$e")"
    { [ -d "$cs" ] && [ -d "$e" ] && [ ! -L "$e" ]; } || return 1
    while IFS= read -r -d '' f; do
      rel="${f#"$e"/}"
      if [ -L "$f" ]; then
        t="$(readlink "$f")"
        case "$t" in "$SKILLS_ROOT"/skills/*|"$root_p"/skills/*) ;; *) [ -n "$(canon_current_path "$t" 2>/dev/null)" ] || return 1 ;; esac
      elif [ -f "$f" ]; then
        cmp -s "$f" "$cs/$rel" || return 1
      else
        return 1
      fi
    done < <(find "$e" -mindepth 1 ! -type d -print0 2>/dev/null)
    # a folder inside one that is a junction (Windows) is not walked by find as a link: refuse it, never delete through it
    while IFS= read -r -d '' f; do _is_dir_link "$f" && return 1; done < <(find "$e" -mindepth 1 -type d -print0 2>/dev/null)
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  return 0
}
# _canon_only_agents_dir: 0 when <dir> is empty or holds only canon-*.md files that carry the canon:agent marker (the files
# upsert_gate_agents itself writes and rewrites).
_canon_only_agents_dir() {
  local dir="$1" e
  [ -d "$dir" ] && ! _is_dir_link "$dir" || return 1
  while IFS= read -r -d '' e; do
    case "$(basename "$e")" in canon-*.md) ;; *) return 1 ;; esac
    { [ -f "$e" ] && [ ! -L "$e" ] && grep -qF "canon:agent" "$e"; } || return 1
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  return 0
}
# _remove_canon_only_dir <dir>: after one of the checks above. Deletes the files one by one, then the folders deepest first; rmdir
# refuses a folder anything else appeared in, and the rest stays (returns 1). Never rm -rf: nothing unproven is deleted.
_remove_canon_only_dir() {
  local f
  while IFS= read -r -d '' f; do rm -f -- "$f"; done < <(find "$1" -mindepth 1 ! -type d -print0 2>/dev/null)
  while IFS= read -r -d '' f; do rmdir -- "$f" 2>/dev/null || return 1; done < <(find "$1" -depth -type d -print0 2>/dev/null)
}
# _link_skill_children <skill_dir> <canon skill dir>: the per-skill layout served only SKILL.md; every other child of canon's skill
# (reference/, gates/, evals/, any file) is linked too (a junction for a folder and a copy for a file on Windows). Only what is absent
# is added: a child the project already has is its own.
_link_skill_children() {
  local dst="$1" src="$2" c name
  for c in "$src"/* "$src"/.[!.]*; do
    [ -e "$c" ] || continue
    name="$(basename "$c")"
    [ "$name" = SKILL.md ] && continue
    [ -e "$dst/$name" ] || [ -L "$dst/$name" ] && continue
    if [ -d "$c" ] && _is_windows; then _create_dir_link "$c" "$dst/$name"; else ln -sfn "$c" "$dst/$name"; fi
  done
}

upsert_skills_symlinks() {
  local project_dir="$1" skill_file="${2:-}" target="$SKILLS_ROOT/skills"
  local link
  for link in "$project_dir/.claude/skills" "$project_dir/.agents/skills"; do
    mkdir -p "$(dirname "$link")"
    if _is_dir_link "$link"; then
      [ "$(_read_dir_link "$link")" = "$target" ] && continue
      if _project_folder_link "$link" "$project_dir"; then _say_folder_link "$project_dir" "${link#"$project_dir"/}"; continue; fi
      _create_dir_link "$target" "$link"
      echo "  [symlink]  updated: $link"
    elif [ -d "$link" ]; then
      # t-38ab: empty, or only canon's own files: the link, not a folder that ages
      if ! _under_link "$project_dir" "$link" && _canon_only_skills_dir "$link"; then
        if _remove_canon_only_dir "$link"; then
          _create_dir_link "$target" "$link"
          echo "  [symlink]  replaced a folder of canon's own files with a link: $link"
          continue
        fi
        echo "  [symlink]  $link changed while it was being cleared — left as is"
      fi
      # Real directory (project has local skills) — create per-skill entry instead
      if [ -n "$skill_file" ]; then
        local skill_name
        skill_name=$(basename "$(dirname "$skill_file")")
        local skill_dir="$link/$skill_name"
        if [ -L "$skill_dir" ] || _is_dir_link "$skill_dir"; then
          continue   # t-d816: a link is not a folder to fill: nothing is written behind it
        elif [ ! -e "$skill_dir" ]; then
          mkdir -p "$skill_dir"
          ln -sfn "$skill_file" "$skill_dir/SKILL.md"
          echo "  [skill-dir]  created: $skill_dir"
        elif [ ! -e "$skill_dir/SKILL.md" ] && [ ! -L "$skill_dir/SKILL.md" ]; then
          ln -sfn "$skill_file" "$skill_dir/SKILL.md"   # t-38ab: a folder whose clearing stopped part way
          echo "  [skill-dir]  created: $skill_dir/SKILL.md"
        elif [ -L "$skill_dir/SKILL.md" ] && [ "$(canon_current_path "$(readlink "$skill_dir/SKILL.md")")" = "$skill_file" ]; then
          ln -sfn "$skill_file" "$skill_dir/SKILL.md"   # t-50f7: the old location's link, re-pointed at current
          echo "  [skill-dir]  updated: $skill_dir"
        fi
        [ -d "$skill_dir" ] && _link_skill_children "$skill_dir" "$(dirname "$skill_file")"
      fi
    elif [ -e "$link" ]; then
      _say_once "$link" "[skills] ${link#"$project_dir"/} is a file, not a folder — left as is"   # ln would replace it
    else
      _create_dir_link "$target" "$link"
      echo "  [symlink]  created: $link"
    fi
  done
  # t-f99b: never let the (Windows-junction-visible) mirror get committed → stale worktrees.
  _ensure_mirror_gitignored "$project_dir"
}

remove_skills_symlinks() {
  local project_dir="$1" skill_file="${2:-}" target="$SKILLS_ROOT/skills"
  local link
  for link in "$project_dir/.claude/skills" "$project_dir/.agents/skills"; do
    if _is_dir_link "$link"; then
      if [ -z "$skill_file" ] && [ "$(_read_dir_link "$link")" = "$target" ]; then
        _remove_dir_link "$link"
      fi
    elif [ -d "$link" ] && [ -n "$skill_file" ]; then
      # Real directory — remove per-skill entry if it was canon-managed
      local skill_name
      skill_name=$(basename "$(dirname "$skill_file")")
      local skill_dir="$link/$skill_name"
      if [ -d "$skill_dir" ] && [ -L "$skill_dir/SKILL.md" ] && \
         [ "$(readlink "$skill_dir/SKILL.md")" = "$skill_file" ]; then
        rm -rf "$skill_dir"
        echo "  [skill-dir]  removed: $skill_dir"
      fi
    fi
  done
}
