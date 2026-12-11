#!/usr/bin/env bash
# tools/skills/cmd-add.sh — skills.sh add

_gi_fingerprint() { git -C "$1" hash-object -- .gitignore 2>/dev/null || true; }

cmd_add() {
  local skill="${1:-}"
  local project_dir="${2:-$(pwd)}"
  local as_dep="${3:-}"  # "dep" when called recursively for a dependency

  [ -z "$skill" ] && { echo "Usage: skills.sh add <skill-name> [project-dir]"; exit 1; }
  local gi_before; gi_before="$(_gi_fingerprint "$project_dir")"
  local skill_file
  skill_file=$(find_skill "$skill") || {
    echo "Error: skill '$skill' not found. Run 'sprint skills list' to see available skills."
    exit 1
  }

  local name desc category
  name=$(fm_field "$skill_file" name)
  desc=$(fm_field "$skill_file" description)
  category=$(fm_field "$skill_file" category)

  # Hidden skills are internal-only — block direct registration
  if [ -z "$as_dep" ] && [ "$(fm_field "$skill_file" hidden)" = "true" ]; then
    echo "Error: '$skill' is an internal skill and cannot be registered directly."
    echo "It is loaded automatically when a parent skill (e.g. wrapup) is registered."
    exit 1
  fi

  # t-6a0f (t-8aad): what this registration writes is committed on its own (_add_commit at each return), as a refresh does
  # (tools/canon-own-commit.sh); otherwise the first sprint's close stops at pre-gate on AGENTS.md it did not write. A dependency's own
  # call is part of its parent's registration: the parent commits.
  local own_before=""
  if [ -z "$as_dep" ]; then own_before="$(mktemp)"; canon_own_snapshot "$project_dir" > "$own_before" || { rm -f "$own_before"; own_before=""; }; fi

  # Inject-style skills: write @-import to AGENTS.md (for context injection) AND a
  # table row (for table-only discovery) — both point at the same file.
  if [ "$(fm_field "$skill_file" inject)" = "true" ]; then
    local inject_line="@$skill_file"
    local inject_target="$project_dir/AGENTS.md"
    echo "Registering: $name ($category)"
    if has_line "$inject_line" "$inject_target"; then
      echo "  [AGENTS.md]  already present"
    else
      echo "$inject_line" >> "$inject_target"
      echo "  [AGENTS.md]  added @-import"
    fi
    skills_table_upsert "$inject_target" "$name" "| $name | $category | ${skill_file#"$SKILLS_ROOT"/} |"
    ensure_claude_bridge "$project_dir"
    register_project "$project_dir"
    echo ""
    echo "Done. $desc"
    [ "$name" = "efficiency" ] && offer_model_tiers_note "$project_dir"
    _add_commit "$project_dir" "$name" "$own_before"
    return 0
  fi

  # Resolve dependencies first (no-op for table — deps load via symlink discovery)
  while IFS= read -r dep; do
    [ -n "$dep" ] && cmd_add "$dep" "$project_dir" "dep"
  done < <(resolve_deps "$skill_file")

  # A dependency (e.g. a hidden sub-skill like wrapup) never gets an AGENTS.md row, but its
  # files must still be linked so a bare `skills/<dep>/SKILL.md` reference can resolve —
  # without this, a real (non-symlink) pre-existing .claude/skills dir leaves it unreachable
  # (t-1b2c).
  if [ -n "$as_dep" ]; then
    upsert_skills_symlinks "$project_dir" "$skill_file"
    return 0
  fi
  echo "Registering: $name ($category)"

  local agents_file="$project_dir/AGENTS.md"
  # t-97e2: relative to the canon install, so another machine (a cloud session, a teammate, CI) writes the same row
  local skill_row="| $name | $category | ${skill_file#"$SKILLS_ROOT"/} |"

  skills_table_upsert "$agents_file" "$name" "$skill_row"
  ensure_claude_bridge "$project_dir"
  _init_claude "$project_dir/.claude/settings.json" 2>/dev/null || true

  echo ""
  echo "Done. $desc"

  _post_register_prompts "$name" "$project_dir" || true
  _prune_redundant_deps "$skill_file" "$project_dir" "$name"

  register_project "$project_dir"
  upsert_skills_symlinks "$project_dir" "$skill_file"
  _add_commit "$project_dir" "$name" "$own_before"
  # t-ae3b: a registration that changed the tracked .gitignore and could not commit it (t-6a0f) leaves it uncommitted; commit it before a
  # sprint's gates run. No word refresh greps as a change (cmd-refresh.sh), and only when THIS call changed the file.
  if [ -z "$as_dep" ] && [ "$(_gi_fingerprint "$project_dir")" != "$gi_before" ] \
     && [ -n "$(git -C "$project_dir" status --porcelain -- .gitignore 2>/dev/null)" ]; then
    echo "Next: commit .gitignore before you start a sprint, so its close is not asked to grade again."
  fi
  return 0
}

# _add_commit <project-dir> <skill> <before-file>: commit the paths this registration changed (canon_own_commit's whole-tree rule)
_add_commit() {
  [ -n "$3" ] || return 0
  canon_own_commit "$1" "chore: canon: register $2" "$3" "$CANON_ADD_MANAGED_RE" "the registration"
  rm -f "$3"
}
