#!/usr/bin/env bash
# gate-snapshot.sh — snapshot the repo before a gate subagent runs and compare after (t-bb2d).
#
# A gate (reviewer, evaluator) is read-only by contract, but a probe script that runs with the real checkout as its cwd can rename
# the branch, commit junk, write files and overwrite the audit log (live: t-1b74 round 1). `git status --porcelain` alone shows none
# of the first, and misses a second edit to an already-modified file. This records, and compares, what a read-only gate must not move:
#   the branch, HEAD, every ref, the porcelain lines (untracked files expanded), a digest of the uncommitted tracked content
#   (`git diff HEAD`), and .claude/subagent-runs.jsonl (digest and rows). `.tickets/` is ignored: the gate writes its report there.
# The audit log is shared by every session on the checkout (t-9527). For a snapshot at .tickets/<id>/, `post` passes a change that rows of
# OTHER tickets explain: an appended row, a replaced one (same agent_id and ticket), the oldest rows pruned at AUDIT_LOG_CAP. It stops
# on anything else: an overwrite, a removed row, an added row naming this ticket, no ticket or not well formed. Limit: a gate's own
# row naming another ticket, or a same-agent_id, same-ticket rewrite of another ticket's row, passes. A snapshot elsewhere: any change stops.
# `pre` also prints a recovery hash (`git stash create`, non-destructive); on a difference `post` names each one and exits 1: stop and
# surface it, never auto-apply the hash. Where there is nothing to ask git about (no .git at or above, or no commit on any ref) both modes warn
# and exit 0; a repository git cannot read stops both, as does a failed git call mid-snapshot (git_head_state, t-3208, t-8717).
# Not seen: the content of untracked files, and anything outside the repository.
#
# Branches and tags are compared with their shas (a gate that resets or force-updates another branch is a change), except branches checked out in
# ANOTHER worktree: a commit there is that session's work, not a gate's, so only the name is compared (a created, renamed or deleted branch still
# shows). `refs/remotes`, `refs/heads/scratch/<n>` while checked out at <project>-worktrees/scratch-<n> (the Cockpit's Scratch sessions come and go while a gate runs, t-525d) and the stash are not compared (a fetch moves them). The current branch's sha is covered by HEAD. Only this project's own
# `.tickets/` and `.claude/subagent-runs.jsonl` are excluded from the tree comparison, found relative to the repository root (a project may sit in a
# subdirectory); the audit log is the project's (`project_root`, like subagent-log.sh), also when run from a linked worktree.
# Order around a dispatch: `pre`, the gate, `post`, THEN subagent-log.sh (its append is a change this tool would flag), then the next `pre`.
#
# `pre --role reviewer|evaluator|speccheck` also prints the model to dispatch that gate with (`sprint gate-model`, t-c723).
#
# Usage: gate-snapshot.sh pre <snapshot-file> | gate-snapshot.sh post <snapshot-file>
set -euo pipefail

# Resolve symlinks so SCRIPT_DIR points to the real file location.
_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
source "$SCRIPT_DIR/ticket-root.sh"
source "$SCRIPT_DIR/platform-lib.sh"   # canon_event (t-8854)
source "$SCRIPT_DIR/gate-scope-lib.sh"   # t-b7df: the gate's scratch scope
"$SCRIPT_DIR/work-beat" touch || true   # t-187e: a gate around this ticket is a sign an agent is on it

mode="${1:-}"; file="${2:-}"; role=""; asked=0
[[ "${5:-}" != --asked ]] || asked=1
# t-8854: `pre … --role <role>` names the gate about to run, for the gate.started event (optional); the roles are platform-lib.sh's GATE_ROLES.
if [[ "$mode" == pre && "${3:-}" == --role ]]; then role="${4:-}"; gate_role_ok "$role" || role="?"; fi
if [[ ( "$mode" != pre && "$mode" != post ) || -z "$file" || "$role" == "?" ]]; then
  echo "Usage: gate-snapshot.sh pre <snapshot-file> [--role ${GATE_ROLES// /|}] | post <snapshot-file>" >&2
  exit 2
fi

file="$(ticket_path "$file")"   # t-597f: `.tickets/<id>/…` from a land worktree is the main checkout's ticket folder

gs=0; git_head_state || gs=$?   # t-3208, t-8717: broken git is not "no git": a comparison that cannot run stops the gate
if (( gs != 0 )); then
  # t-3208: pre records only where a commit exists, so a post that cannot read one is a difference, never a skip
  if [[ "$mode" == post ]] && grep -q '^head=' "$file" 2>/dev/null; then
    echo "gate-snapshot: STOP: the repository or HEAD that pre recorded cannot be read now. Surface this to the user with the recovery hash ($(sed -n 's/^stash=//p' "$file")); never auto-apply it." >&2
    exit 1
  fi
  if (( gs == 2 )); then echo "gate-snapshot: $mode stopped: git cannot be read (above), so nothing can be compared." >&2; exit 1; fi
  echo "gate-snapshot: $mode skipped — no git repository or no commit yet, so there is nothing to compare."
  exit 0
fi
root="$(git rev-parse --show-toplevel)" || { echo "gate-snapshot: $mode stopped: git names no work tree, so nothing can be compared." >&2; exit 1; }

digest() {  # stdin -> sha256 hex (sha256sum, shasum, else cksum)
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  else cksum | cut -d' ' -f1
  fi
}

audit_log() { echo "$(project_root)/.claude/subagent-runs.jsonl"; }

# snap_fail <what> — t-8717: a failed git call never records as an empty result. snapshot() runs where `set -e` is off, so every
# call is checked.
snap_fail() { echo "gate-snapshot: git $1 failed (above), so nothing was recorded or compared" >&2; exit 1; }

snapshot() {
  local audit_file proot prel="" prs=0 others scratch wts EXCLUDES branch head diff refs st rc=0
  audit_file="$(audit_log)"
  # this project's path relative to the repository root (empty when the project is the repository)
  proot="$(cd "$(project_root)" && pwd -P)"
  # asked of git itself (it ends in "/"): comparing `pwd -P` with --show-toplevel never matches on Windows (/tmp/x vs C:/.../x, t-7301)
  # no .git at or above it: a linked worktree of a bare or --separate-git-dir clone, where the project is the repository
  git_state "$proot" 2>/dev/null || prs=$?
  (( prs == 1 )) || prel="$(git -C "$proot" rev-parse --show-prefix)" || snap_fail "rev-parse"
  EXCLUDES=(":(exclude)${prel}.tickets" ":(exclude)${prel}.claude/subagent-runs.jsonl")
  wts="$(git -C "$root" worktree list --porcelain)" || snap_fail "worktree list"
  # branches checked out in a worktree other than this one: their sha is not compared
  others="$(awk -v me="$root" '/^worktree /{wt=substr($0,10)} /^branch /{ if (wt != me) print substr($0,8) }' <<< "$wts")"
  # a Scratch session's own worktrees, as the daemon names them: <project>-worktrees/scratch-<n> on branch scratch/<n> (t-525d)
  scratch="$(awk -v sib="$(cd "$(dirname "$root")" && pwd -P)/$(basename "$root")-worktrees" '/^worktree /{wt=substr($0,10)} /^branch refs\/heads\/scratch\/[0-9]+$/{ n=substr($0,27); if (wt == sib "/scratch-" n) print substr($0,8) }' <<< "$wts")"
  branch="$(git -C "$root" symbolic-ref -q --short HEAD)" || rc=$?
  (( rc < 2 )) || snap_fail "symbolic-ref"
  echo "branch=${branch:-DETACHED}"
  head="$(git -C "$root" rev-parse HEAD)" || snap_fail "rev-parse HEAD"
  echo "head=$head"
  diff="$(git -C "$root" diff HEAD --binary -- . "${EXCLUDES[@]}" | digest)" || snap_fail "diff"
  echo "diff=$diff"
  if [[ -f "$audit_file" ]]; then
    # one read for the digest and the rows; a log that cannot be read records nothing (checked here: errexit is off in pre's group)
    local copy; copy="$(mktemp)"
    cat "$audit_file" > "$copy" || { rm -f "$copy"; echo "gate-snapshot: could not read $audit_file (nothing recorded)" >&2; exit 1; }
    echo "audit=$(digest < "$copy")"
    LC_ALL=C awk '{ print "audit_row " $0 }' "$copy"   # awk, not sed: it ends an unterminated last row
    rm -f "$copy"
  else echo "audit=absent"; fi
  refs="$(git -C "$root" for-each-ref --format='%(refname) %(objectname)' refs/heads refs/tags)" || snap_fail "for-each-ref"
  while read -r name sha; do
    [[ -n "$name" ]] || continue
    if grep -qxF "$name" <<< "$others"; then
      # t-525d: a Cockpit Scratch session adds and removes scratch/<n> with its worktree (daemon createScratchWorktree): not a gate's doing; a scratch/<n> anywhere else still shows
      grep -qxF "$name" <<< "$scratch" || echo "ref $name -"
    else echo "ref $name $sha"; fi
  done <<< "$refs" | sort
  st="$(git -C "$root" status --porcelain --untracked-files=all -- . "${EXCLUDES[@]}")" || snap_fail "status"
  [[ -z "$st" ]] || sed 's/^/status /' <<< "$st" | sort
}

field() { LC_ALL=C sed -n "s/^$2=//p" "$1" | head -1; }   # <file> <key>

# audit_rows_verdict <pre snapshot> <now snapshot> <ticket id> — "ok" when other tickets' rows explain the whole difference, else why not.
audit_rows_verdict() {
  OWN="$3" CAP="$AUDIT_LOG_CAP" LC_ALL=C awk '   # bytes: the log may hold any
    function val(s, k) { return match(s, "\"" k "\":\"[^\"]*\"") ? substr(s, RSTART + length(k) + 4, RLENGTH - length(k) - 5) : "" }
    function stop(why) { print why; done = 1; exit }
    !sub(/^audit_row /, "") { next }
    FILENAME == ARGV[1] { pre[++np] = $0; next }
    { now[++nn] = $0 }
    END {
      if (done) exit
      j = 1
      for (i = 1; i <= nn; i++) {
        for (k = j; k <= np && pre[k] != now[i]; k++) ;
        if (k > np) { add[++na] = now[i]; continue }
        for (; j < k; j++) gone[++ng] = j
        if (!first) first = k
        j = k + 1
      }
      for (; j <= np; j++) gone[++ng] = j
      if (!na && !ng) stop("its bytes changed but no row did")
      for (i = 1; i <= na; i++) {
        r = add[i]
        if (r !~ /^[{]"ts":"[^"\\]*","agent_id":"[^"\\]*","agent_type":"[^"\\]*"(,"[a-z_]+":("[^"\\]*"|[0-9]+([.][0-9]+)?))*[}]$/) stop("an added row is not well formed")
        c = r; if (gsub(/"ticket":/, "", c) != 1 || val(r, "ticket") == "") stop("an added row does not name one ticket")
        if (val(r, "ticket") == ENVIRON["OWN"]) stop("a row for this ticket was added")
        by[val(r, "agent_id") SUBSEP val(r, "ticket")] = i
      }
      for (g = 1; g <= ng; g++) {
        r = pre[gone[g]]; key = val(r, "agent_id") SUBSEP val(r, "ticket")
        # `by` never holds this ticket: an added row naming it has already stopped
        if (key in by) { replaced[by[key]] = 1; continue }
        # pruned rows sit above every survivor; with no survivor `first` is 0 and this stops
        if (nn != ENVIRON["CAP"] + 0 || gone[g] > first) stop("a row was removed or edited")
        pruned++
      }
      for (i in replaced) nr++
      if (pruned > na - nr) stop("more rows were dropped than added")
      print "ok"
    }
  ' <(cat "$1") <(cat "$2")
}

# audit_change — prints why the audit log's change since `pre` stops the gate; nothing when it is other sessions' rows.
audit_change() {
  local tdir log why
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || tdir=""
  log="$(audit_log)"
  if [[ "$(basename "$(dirname "$tdir")")" != .tickets || ! -f "$tdir/ticket.md" ]]; then echo "changed"; return 0; fi
  if [[ ! -f "$log" ]]; then echo "changed: the file is gone"; return 0; fi
  if [[ "$(wc -c < "$log")" -ne "$(LC_ALL=C tr -d '\000' < "$log" | wc -c)" ]]; then echo "changed: it holds NUL bytes"; return 0; fi
  why="$(audit_rows_verdict "$file" "$now" "$(basename "$tdir")")" || why="the row comparison failed"
  [[ "$why" == ok ]] || echo "changed: ${why:-the row comparison said nothing}"
}

# emit_gate_started — gate.started for the ticket whose folder holds the snapshot file (.tickets/<id>/…): its role, the
# attempt (eval_fail_count + 1) and a hash of acceptance.md + plan.md. Observer-only; nothing for a file outside a ticket.
emit_gate_started() {
  local tdir id fails docs
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 0
  id="$(basename "$tdir")"
  [[ "$(basename "$(dirname "$tdir")")" == .tickets && -f "$tdir/ticket.md" ]] || return 0
  fails="$(sed -n 's/^eval_fail_count:[[:space:]]*//p' "$tdir/ticket.md" | head -1)"
  [[ "$fails" =~ ^[0-9]+$ ]] || fails=0
  docs="$(cat "$tdir/acceptance.md" "$tdir/plan.md" 2>/dev/null | digest | cut -c1-12)"
  canon_event gate.started gate-snapshot "$(dirname "$(dirname "$tdir")")" "ticket=$id" "role=$role" "attempt=$((fails + 1))" "docs=$docs" \
    ${GATE_MODEL:+"model=$GATE_MODEL"}
}

# print_gate_model — t-c723: the model to dispatch this gate with, resolved by `sprint gate-model` for the ticket whose folder holds the
# snapshot file, printed right before the dispatch so the agent passes it (a Copilot session that skipped complete.md's lookup ran its
# gates on the agent file's floor). Nothing for another role or a file outside a ticket. t-e7f6: a `model: <m>` line's <m> is kept in
# GATE_MODEL for gate.started, so the card shows the model while the gate runs; a ticket rule or a none line names none.
GATE_MODEL=""
print_gate_model() {
  local tdir id line agent
  [[ "$role" =~ ^(reviewer|evaluator|speccheck)$ ]] || return 0
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 0
  id="$(basename "$tdir")"
  [[ "$(basename "$(dirname "$tdir")")" == .tickets && -f "$tdir/plan.md" ]] || return 0
  agent="canon-$role"; [[ "$role" != speccheck ]] || agent=canon-spec-checker
  # a failed lookup is said, never silent: silence leaves the agent on the unaided lookup that floored the Copilot gates
  line="$("$SCRIPT_DIR/sprint" gate-model "$id" "$role" 2>&1)" || {
    echo "gate-snapshot: dispatch $agent: no model line (sprint gate-model failed: ${line%%$'\n'*}); look it up as complete.md \"Model tier for gates\" says"
    return 0
  }
  case "$line" in
    "model: "*) echo "gate-snapshot: dispatch $agent with $line"; GATE_MODEL="${line#model: }"; GATE_MODEL="${GATE_MODEL%% *}" ;;
    ?*) echo "gate-snapshot: dispatch $agent: $line" ;;
  esac
}

# print_land_close_docs — t-8bd8: in a tkt land worktree, where the close writes its own docs (steps 6 and 8): the main checkout, not here.
print_land_close_docs() {
  local wt main; wt="$(worktree_root)"; _is_land_worktree "$wt" || return 0
  main="$(land_main_root "$wt")" || return 0
  echo "gate-snapshot: this is a land worktree: write the close's DECISIONS.md row, LEARNINGS.md row and any HANDOFF.md note in $main/, not here (sprint complete refuses them here)"
}

# print_report_path — t-597f: where this gate writes its report, as an absolute path in the ticket's folder, for the dispatch prompt: a
# gate told `.tickets/<id>/…` writes it relative to its own folder, and in a land worktree that makes a .tickets/ there.
print_report_path() {
  local tdir name
  case "$role" in reviewer) name=review-notes.md ;; evaluator) name=eval-report.md ;; evaluator2) name=eval-report-2.md ;;
    speccheck) name=spec-review.md ;; *) return 0 ;; esac
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 0
  [[ "$(basename "$(dirname "$tdir")")" == .tickets && -f "$tdir/ticket.md" ]] || return 0
  echo "gate-snapshot: the gate writes its report to $tdir/$name (give the gate this absolute path)"
}

# print_gate_prompt — t-63c6: the command that prints this gate's whole dispatch prompt; the session passes its output verbatim, so no
# protocol input (the report's first line, the Model line, the evidence) depends on the session copying it by hand.
print_gate_prompt() {
  local tdir
  [[ "$role" =~ ^(reviewer|evaluator|evaluator2|speccheck)$ ]] || return 0
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 0
  [[ "$(basename "$(dirname "$tdir")")" == .tickets && -f "$tdir/ticket.md" ]] || return 0
  echo "gate-snapshot: prompt: sprint gate-prompt $(basename "$tdir") $role (pass its output to the gate verbatim)"
}

# refuse_unready_gate — t-40a9: a gate that `sprint gate-prompt` would refuse is refused here too, before the snapshot, the
# gate scope and gate.started are written: the progress card read a refused evaluator as running (Windows VM, t-sho6). The rule is
# gate-prompt's own (`--check`), asked from this checkout as gate-prompt is; a file outside a ticket folder is not a gate.
# t-3476: `--asked` (gate-prompt's own call) skips the question for the spec check alone: it has just asked, maybe with --anyway.
refuse_unready_gate() {
  local tdir
  [[ "$role" =~ ^(reviewer|evaluator|evaluator2|speccheck)$ ]] || return 0
  [[ "$role" != speccheck || "$asked" != 1 ]] || return 0
  tdir="$(cd "$(dirname "$file")" 2>/dev/null && pwd -P)" || return 0
  [[ "$(basename "$(dirname "$tdir")")" == .tickets && -f "$tdir/ticket.md" && -f "$tdir/plan.md" ]] || return 0
  "$SCRIPT_DIR/sprint" gate-prompt "$(basename "$tdir")" "$role" --check || {
    echo "gate-snapshot: pre refused: the $role must not start yet (nothing recorded); fix what gate-prompt names above, then run pre again" >&2
    exit 1
  }
}

spec_docs() { cat "$(dirname "$file")/acceptance.md" "$(dirname "$file")/plan.md" 2>/dev/null | digest; }   # the two files the spec check grades

if [[ "$mode" == pre ]]; then
  refuse_unready_gate
  stash_note=""
  stash="$(git -C "$root" stash create 2>/dev/null)" || { stash=""; stash_note="not available (git stash create failed): resolve it first"; }
  # `git stash create` exits 0 but prints a message such as "f: needs merge" while paths are unmerged: only a real commit is a recovery hash
  if [[ -n "$stash" ]] && ! git -C "$root" rev-parse --verify -q "${stash}^{commit}" >/dev/null 2>&1; then stash=""; stash_note="not available (unmerged paths or a stash error): resolve or commit first"; fi
  # t-9b13: the spec check grades acceptance.md and plan.md, which live under .tickets/ (left out above, where reports are written): their
  # digest is recorded so post can say if the gate changed what it grades
  wt_write_ok "$file" "$file.scope" "$file.checked" || exit 1   # t-f7e6
  rm -f "$file.checked"   # t-2f0b: a new snapshot ends the last gate-done's "post already passed" (sprint gate-done)
  # t-ca5c: and its "recorded" mark: the report on disk is the last run's until this gate reports
  [[ -z "$role" ]] || ! wt_write_ok "$(dirname "$file")/gate-done.$role" || rm -f "$(dirname "$file")/gate-done.$role"
  # t-bb74: set -e does not stop on a failed redirect of a { } group: without the check pre said "recorded" and logged gate.started
  # t-8717: written aside first, so a git call that fails mid-snapshot leaves no half-recorded file
  tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
  { snapshot; echo "stash=${stash:-none}"; [[ -z "$role" ]] || echo "role=$role"; [[ "$role" != speccheck ]] || echo "specdocs=$(spec_docs)"; } > "$tmp" \
    && cat "$tmp" > "$file" || { echo "gate-snapshot: pre could not write $file (nothing recorded)" >&2; exit 1; }
  echo "gate-snapshot: pre recorded in $file (branch $(field "$file" branch) at $(field "$file" head | cut -c1-7))."
  if [[ -n "$stash" ]]; then
    echo "gate-snapshot: recovery hash for uncommitted work: $stash (git stash apply $stash; never auto-apply)"
  elif [[ -n "$stash_note" ]]; then
    echo "gate-snapshot: recovery: $stash_note."
  else
    echo "gate-snapshot: recovery: nothing to recover, the tree has no uncommitted tracked changes."
  fi
  # t-b7df: register the gate's scratch scope (the guard in canon update / skills.sh enforces it); post removes it
  if scope="$(gate_scope_create "$file")"; then
    printf 'CANON_HOME=%s/canon\nTMPDIR=%s/tmp\n' "$scope" "$scope" > "$file.scope"
    echo "gate-snapshot: gate scope active until post: canon update, skills.sh and uninstall refuse real HOME/CANON_HOME meanwhile; a pi gate runs under: env \$(cat $file.scope) pi -p …"
  fi
  print_gate_model
  print_report_path
  print_gate_prompt
  print_land_close_docs
  emit_gate_started
  exit 0
fi

# t-597f: a gate that wrote `.tickets/<id>/…` relative to a land worktree made a .tickets/ there; it hides the ticket from every reader
# in that worktree (and .tickets/ is outside the comparison below). Said before anything else; post again once moved (the scope stays).
# t-edda: a land worktree whose .tickets/ pattern Git Bash converted: the gate graded against the PR's copy of the ticket; say so first
if [[ "$mode" == post ]] && lrep="$(land_sparse_repair "$(worktree_root)")"; then
  printf 'gate-snapshot: %s\n' "$lrep" >&2; exit 1
fi
if [[ "$mode" == post ]] && strays="$(stray_tickets)"; then
  echo "gate-snapshot: post stopped — a .tickets/ in this worktree hides the ticket (a gate wrote a relative path):" >&2
  printf '%s\n' "$strays" | sed 's/^/  /' >&2
  echo "  move each file into $(_worktree_main_tickets "$(worktree_root)")/<id>/, remove $(worktree_root)/.tickets, then run post again" >&2
  exit 1
fi
if [[ "$mode" == post ]]; then gate_scope_remove "$file" || true; ! wt_write_ok "$file.scope" || rm -f "$file.scope"; fi   # t-f7e6 (evaluator): the removal too   # t-b7df: the gate is over, its scope ends
if [[ ! -f "$file" ]]; then
  echo "gate-snapshot: no pre snapshot at $file — run 'sprint gate-snapshot pre $file' before the dispatch." >&2
  exit 1
fi
now="$(mktemp)"; trap 'rm -f "$now"' EXIT
snapshot > "$now"
n=0
say() { echo "$*"; n=$((n + 1)); }

b0="$(field "$file" branch)"; b1="$(field "$now" branch)"
[[ "$b0" == "$b1" ]] || say "BRANCH changed: $b0 -> $b1"
h0="$(field "$file" head)"; h1="$(field "$now" head)"
if [[ "$h0" != "$h1" ]]; then
  if git -C "$root" merge-base --is-ancestor "$h0" "$h1" 2>/dev/null; then
    say "HEAD moved: ${h0:0:7}..${h1:0:7} ($(git -C "$root" rev-list --count "$h0..$h1") new commit(s))"
  else
    say "HEAD moved: ${h0:0:7} -> ${h1:0:7} (history rewritten, or another branch checked out)"
  fi
fi
ref_added="$(grep '^ref ' "$now" | sort | comm -13 <(grep '^ref ' "$file" | sort) - || true)"
ref_gone="$(grep '^ref ' "$file" | sort | comm -13 <(grep '^ref ' "$now" | sort) - || true)"
if [[ -n "$ref_added$ref_gone" ]]; then
  say "refs changed (a branch or tag was created, renamed, deleted or moved):"
  [[ -z "$ref_added" ]] || printf '%s\n' "$ref_added" | sed 's/^ref /  + /'
  [[ -z "$ref_gone" ]] || printf '%s\n' "$ref_gone" | sed 's/^ref /  - /'
fi
st_added="$(grep '^status ' "$now" | comm -13 <(grep '^status ' "$file") - || true)"
st_gone="$(grep '^status ' "$file" | comm -13 <(grep '^status ' "$now") - || true)"
if [[ -n "$st_added$st_gone" ]]; then
  say "working-tree paths changed:"
  [[ -z "$st_added" ]] || printf '%s\n' "$st_added" | sed 's/^status /  now: /'
  [[ -z "$st_gone" ]] || printf '%s\n' "$st_gone" | sed 's/^status /  was: /'
fi
[[ "$(field "$file" diff)" == "$(field "$now" diff)" ]] || say "uncommitted content of tracked files changed (a path already modified before the dispatch counts too)"
if [[ "$(field "$file" audit)" != "$(field "$now" audit)" ]]; then
  ac="$(audit_change)"
  [[ -z "$ac" ]] || say ".claude/subagent-runs.jsonl (the audit log) $ac"
fi
sd="$(field "$file" specdocs)"
[[ -z "$sd" || "$sd" == "$(spec_docs)" ]] || say "acceptance.md or plan.md changed during the spec check (it may write only spec-review.md)"

if [[ "$n" -gt 0 ]]; then
  echo "gate-snapshot: STOP — $n difference(s) since the pre snapshot. A gate is read-only by contract: surface this to the user with the recovery hash ($(field "$file" stash)); never auto-apply it."
  exit 1
fi
echo "gate-snapshot: post ok — nothing changed."
