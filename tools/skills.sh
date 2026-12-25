#!/usr/bin/env bash
# skills.sh — skill registration and install lifecycle for canon projects
# Dispatcher: sources all sub-scripts, then dispatches to cmd_* functions.
set -euo pipefail

SCRIPT="${BASH_SOURCE[0]}"
while [ -L "$SCRIPT" ]; do SCRIPT="$(readlink "$SCRIPT")"; done
SKILLS_ROOT="$(cd "$(dirname "$SCRIPT")/.." && pwd)"

# shellcheck source=tools/skills/lib.sh
source "$(dirname "$SCRIPT")/skills/lib.sh"
# shellcheck source=tools/skills/project.sh
source "$(dirname "$SCRIPT")/skills/project.sh"
# shellcheck source=tools/skills/agents.sh
source "$(dirname "$SCRIPT")/skills/agents.sh"
# shellcheck source=tools/skills/display.sh
source "$(dirname "$SCRIPT")/skills/display.sh"
# shellcheck source=tools/skills/prompts.sh
source "$(dirname "$SCRIPT")/skills/prompts.sh"
# shellcheck source=tools/skills/cmd-add.sh
source "$(dirname "$SCRIPT")/skills/cmd-add.sh"
# shellcheck source=tools/skills/cmd-status.sh
source "$(dirname "$SCRIPT")/skills/cmd-status.sh"
# shellcheck source=tools/canon-own-commit.sh
source "$(dirname "$SCRIPT")/canon-own-commit.sh"
# shellcheck source=tools/skills/cmd-refresh.sh
source "$(dirname "$SCRIPT")/skills/cmd-refresh.sh"
# shellcheck source=tools/skills/cmd-remove.sh
source "$(dirname "$SCRIPT")/skills/cmd-remove.sh"
# shellcheck source=tools/skills/cmd-help.sh
source "$(dirname "$SCRIPT")/skills/cmd-help.sh"
# shellcheck source=tools/skills/cmd-init.sh
source "$(dirname "$SCRIPT")/skills/cmd-init.sh"
# shellcheck source=tools/skills/cmd-uninstall.sh
source "$(dirname "$SCRIPT")/skills/cmd-uninstall.sh"
# shellcheck source=tools/skills/cmd-git-setup.sh
source "$(dirname "$SCRIPT")/skills/cmd-git-setup.sh"

# Handle: skills.sh --scan [dir]  or  skills.sh [dir] --scan
_scan_dir=""
_remaining_args=()
for _arg in "$@"; do
  if [ "$_arg" = "--scan" ]; then
    _scan_dir="${_scan_dir:-__pending__}"
  elif [ -z "$_scan_dir" ] || [ "$_scan_dir" = "__pending__" ]; then
    if [ "$_scan_dir" = "__pending__" ] && [ -d "$_arg" ]; then
      _scan_dir="$_arg"
    else
      _remaining_args+=("$_arg")
    fi
  else
    _remaining_args+=("$_arg")
  fi
done

if [ -n "$_scan_dir" ]; then
  _scan_dir="${_scan_dir/__pending__/$(pwd)}"
  set -- "${_remaining_args[@]+"${_remaining_args[@]}"}"
  cmd_status "$_scan_dir"
  exit $?
fi

cmd="${1:-list}"
shift || true

# Handle: skills <skill-name> --h / -h / --help
case "${1:-}" in
  --h|--help|-h) cmd_help "$cmd"; exit 0 ;;
esac

# t-b7df: while a close gate's scope is live, nothing that rewrites registered projects runs on the real HOME/CANON_HOME
[[ -f "$(dirname "$SCRIPT")/gate-scope-lib.sh" ]] && source "$(dirname "$SCRIPT")/gate-scope-lib.sh" || gate_scope_guard() { return 0; }   # a tools/ copy without the lib has no scope to enforce
case "$cmd" in add|refresh|remove|init|uninstall|link-worktree|git-setup) gate_scope_guard "skills.sh $cmd" || exit 1 ;; esac

case "$cmd" in
  list)    cmd_list    "$@" ;;
  add)     cmd_add     "$@" ;;
  refresh) cmd_refresh "$@" ;;
  status)  cmd_status  "$@" ;;
  remove)  cmd_remove  "$@" ;;
  help)    cmd_help    "$@" ;;
  init)    cmd_init    "$@" ;;
  uninstall) cmd_uninstall "$@" ;;
  link-worktree) link_worktree "$@" ;;
  git-setup) cmd_git_setup "$@" ;;
  catalog|lint|delete)
    echo "Error: '$cmd' is a contributor command — use canon-dev.sh instead."
    echo "  canon-dev.sh $cmd $*"
    exit 1
    ;;
  *)
    _print_usage
    exit 1
    ;;
esac
