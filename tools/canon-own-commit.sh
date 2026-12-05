#!/usr/bin/env bash
# canon-own-commit.sh — t-e07c: canon's own writes to a project are committed on their own, so the next close does not stop on a dirty tree.
# Sourced (functions only, no side effects) by tools/skills/cmd-refresh.sh and tools/sprint. Never pushes; a failed commit warns and returns 0.
#   refresh (`canon update`, `skills.sh refresh`): whole-tree rule. Commits only when the tree was clean before the refresh, on a branch,
#     and every path the refresh changed is canon-managed (CANON_REFRESH_MANAGED_RE). Anything else commits nothing and prints why and the one command.
#   compaction (`tkt compact` at close): path rule. Commits only the paths compaction changed that were clean before it; the close's own
#     uncommitted files are left alone and not named. Untracked or ignored .tickets/ (canon's own repo) gives no commit and no line.

# The one owner of the paths a refresh writes: AGENTS.md and CLAUDE.md (@-imports, blank-line collapse), the repo-root .gitignore/.gitattributes,
# .tickets/.gitignore, and the linked skill folders. Anything else a refresh changes is not canon's to commit.
# shellcheck disable=SC2034 # read by tools/skills/cmd-refresh.sh
CANON_REFRESH_MANAGED_RE='^(AGENTS\.md|CLAUDE\.md|\.gitignore|\.gitattributes|\.tickets/\.gitignore|\.claude/skills/.+|\.agents/skills/.+)$'

# canon_own_snapshot <root> — prints the paths with any change (tracked or untracked, staged or not), one per line. A failed `git status`
# returns 1: an empty "before" would read as a clean tree and let the user's edits into canon's commit, so callers drop the file then.
canon_own_snapshot() {
  local s; s="$(git -C "$1" -c core.quotepath=off status --porcelain --untracked-files=all 2>/dev/null)" || return 1
  [[ -z "$s" ]] || sed -n 's/^.. //p' <<<"$s"
}

# canon_own_commit <root> <subject> <before-file> [managed-regex] — commits the paths this step changed (see the header for each mode).
canon_own_commit() {
  local root="$1" subject="$2" before="$3" managed="${4:-}" top after p mine=() outside=()
  [[ -f "$before" ]] || return 0   # no snapshot of the tree before this step: nothing can be told apart from the user's edits
  git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" || return 0
  after="$(canon_own_snapshot "$top")"
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    grep -Fxq -- "$p" "$before" 2>/dev/null && continue
    # Compaction: a path new to git (an evidence.tgz) is committed only into a ticket folder git already tracks at HEAD, so an
    # untracked .tickets/ stays untracked. A refresh skips this: a first install adds skill links to folders git does not track yet.
    if [[ -z "$managed" ]] && ! git -C "$top" cat-file -e "HEAD:$p" 2>/dev/null \
       && [[ -z "$(git --literal-pathspecs -C "$top" ls-tree -r --name-only HEAD -- "$(dirname "$p")" 2>/dev/null)" ]]; then
      continue
    fi
    mine+=("$p")
  done <<<"$after"
  (( ${#mine[@]} )) || return 0
  if [[ -n "$managed" ]]; then
    for p in "${mine[@]}"; do [[ "$p" =~ $managed ]] || outside+=("$p"); done
    if (( ${#outside[@]} )); then
      echo "canon: not committed: the refresh changed ${outside[*]}, which canon does not own; commit the refresh by hand after reviewing them."
      return 0
    fi
    local manual="git add -- ${mine[*]} && git commit -m '$subject'"
    if [[ -s "$before" ]]; then
      echo "canon: not committed: the tree had uncommitted changes before the refresh; commit the refresh by hand: $manual"
      return 0
    fi
    if ! git -C "$top" symbolic-ref -q HEAD >/dev/null 2>&1; then
      echo "canon: not committed: HEAD is detached; commit the refresh by hand: $manual"
      return 0
    fi
  fi
  # --literal-pathspecs: a changed file named like a glob (`n*.txt`) must not pull in the user's own dirty files that match it.
  # A deleted path stages its removal; a failed stage or commit keeps git's first line, so the cause is never hidden.
  local out err="" g=(git --literal-pathspecs -C "$top")
  for p in "${mine[@]}"; do
    out="$("${g[@]}" add -A -- "$p" 2>&1)" || out="$("${g[@]}" rm -q --cached --ignore-unmatch -- "$p" 2>&1)" || err="${err:-$out}"
  done
  if out="$("${g[@]}" commit -q -m "$subject" -- "${mine[@]}" 2>&1)"; then
    echo "canon: committed ${#mine[@]} canon-owned path(s) as $(git -C "$top" rev-parse --short HEAD): $subject"
  else
    err="${err:-$out}"
    echo "canon: could not commit ${mine[*]} ($subject); they stay uncommitted. git: ${err%%$'\n'*}"
  fi
  return 0
}
