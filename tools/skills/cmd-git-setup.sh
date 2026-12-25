#!/usr/bin/env bash
# tools/skills/cmd-git-setup.sh — skills.sh git-setup

# cmd_git_setup [dir] — t-a88d: what registration skips in a folder without git, done once git is there: the .gitattributes block
# (sprint only) and canon's pre-commit hook. The board's Turn on git runs it before its first commit. Registers nothing.
cmd_git_setup() {
  local project_dir="${1:-$(pwd)}" names hooks
  names="$(registered_skill_names "$project_dir/AGENTS.md")"
  if ! grep -qxE 'sprint|sprint-check|ticket' <<< "$names"; then
    echo "  [skip]  no sprint, sprint-check or ticket skill is registered in $project_dir"
    return 0
  fi
  if grep -qx sprint <<< "$names"; then
    ensure_gitattributes "$project_dir" || true   # never the reason a project goes without the hook
  fi
  # git's template folder may hold no hooks folder, and _init_git_precommit reads a missing one as "not a git repo"
  if [ -e "$project_dir/.git" ]; then
    hooks="$(_git_hooks_dir "$project_dir")"
    # that folder may also hold links, and writing through one changes a file outside the project
    if [ -L "$hooks" ] || [ -L "$hooks/pre-commit" ]; then
      echo "  [fail]  $hooks or its pre-commit is a link; left as is"
      return 1
    fi
    mkdir -p "$hooks"
  fi
  _init_git_precommit "$project_dir"
}
