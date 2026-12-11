#!/usr/bin/env bash
# canon-uninstall.sh — `canon uninstall` (t-3897). Plan first, confirm, then remove canon from this machine.
#
# Destructive, so: nothing is written until the plan is printed and confirmed; anything doubtful REFUSES and says why (a dirty or unpushed git
# clone is never deleted: the exact manual `rm -rf` is printed instead, even with --yes; live agent sessions need --force). This install's own Cockpit
# board and daemon are stopped by the command itself (tools/cockpit-stop-lib.sh: found by recorded pid or port, verified against this install, SIGTERM
# only, never by name); any OTHER process started from the install folder blocks the run. `skills.sh uninstall` does the per-project work (hooks,
# symlinks, imports, registrations); this script adds the Cockpit stop, the data, runtime-state and install-folder removal, empty .claude/.agents
# folders, and on Windows the user PATH entry (tools/canon-uninstall.ps1, run detached after this process exits). Shell rc lines are reported, never
# edited (t-f01d). In the versioned layout (t-50f7, t-cb66) it holds the update lock (pkg-lib.sh pkg_lock) while it deletes, so it refuses while an
# update runs, and --keep-data keeps every data entry of the home (pkg_is_data).
#
# Usage: canon uninstall [--dry-run] [--yes] [--keep-data] [--force]
# Exit: 0 done / dry-run / nothing to do, 1 refused or failed, 2 usage or no terminal and no --yes.
set -euo pipefail

# Bumped on every change to this command, and shown in the plan and --help, so a stale copy of the script is obvious on a machine that was updated by hand.
UNINSTALL_REV=15
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
INSTALL="$(cd "$SCRIPT_DIR/.." && pwd -P)"
# t-50f7: run from a package of the versioned layout, the install is the whole home (packages/, current, the tools compat link, the data):
# CODE is the package current names; CLONE is a single-tree install's own clone (every package clone is checked in the layout).
LAYOUT=0; CODE="$INSTALL"; CLONE="$INSTALL"
if [ "$(basename "$(dirname "$INSTALL")")" = packages ] && [ -L "$(dirname "$(dirname "$INSTALL")")/current" ]; then
  LAYOUT=1; INSTALL="$(dirname "$(dirname "$INSTALL")")"; CODE="$INSTALL/current"; CLONE=""
fi
# shellcheck source=platform-lib.sh
source "$SCRIPT_DIR/platform-lib.sh"
# shellcheck source=cockpit-stop-lib.sh
source "$SCRIPT_DIR/cockpit-stop-lib.sh"
# shellcheck source=desktop-place.sh
source "$SCRIPT_DIR/desktop-place.sh"   # t-e37c: where install / canon update placed the desktop app
# shellcheck source=pkg-lib.sh
[[ -f "$SCRIPT_DIR/gate-scope-lib.sh" ]] && source "$SCRIPT_DIR/gate-scope-lib.sh" || gate_scope_guard() { return 0; }   # t-b7df (as in tools/canon)
source "$SCRIPT_DIR/pkg-lib.sh"   # pkg_is_data: what the home may hold besides the packages; pkg_lock, pkg_in_use

usage() {
  echo "canon uninstall — remove canon from this machine   [uninstall rev $UNINSTALL_REV]"
  cat <<'EOF'

Usage: canon uninstall [--dry-run] [--yes] [--keep-data] [--force]

  --dry-run    Print what would be removed and change nothing
  --yes        Skip the confirmation prompt (never overrides a refusal)
  --keep-data  Keep the data and the skills registrations. In the versioned layout (packages/,
               current) that is every data entry of the home: cockpit/ (project registrations and the
               restore snapshots of projects without git), events/, themes/, settings.json, integrity/,
               logs/, .canon-track and .canon-cache; only packages/, current, the tools link and the
               update lock go. Otherwise it is the Cockpit data (<data root>/cockpit).
  --force      Also end live agent sessions (without it, running sessions make the uninstall refuse)

With no terminal and no --yes it prints the plan and exits 2 without changing anything.
It stops this install's Cockpit board and daemon itself (found by their recorded pid or port and
verified against this install; never by name). Anything else running from the install folder still blocks it,
and in the versioned layout so does a running canon update (it takes the same update lock).
EOF
}

dry=0; yes=0; keep=0; force=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1 ;;
    --yes|-y) yes=1 ;;
    --keep-data) keep=1 ;;
    --force) force=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "canon uninstall: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[ "$dry" = 1 ] || gate_scope_guard "canon uninstall" || exit 1   # t-b7df
[ -n "${HOME:-}" ] && [ -d "$HOME" ] || { echo "canon uninstall: HOME is not set to an existing folder." >&2; exit 1; }
HOME_P="$(cd "$HOME" && pwd -P)"
CONFIG_DIR="$HOME/.config/canon"
# t-cb66: in the layout the data lives in the home this install is (a custom home with CANON_HOME unset is not ~/.canon)
if [ "$LAYOUT" = 1 ]; then DATA_ROOT="$INSTALL"; else DATA_ROOT="${CANON_HOME:-$HOME/.canon}"; fi
DATA_DIR="$DATA_ROOT/cockpit"
PORT="${CANON_COCKPIT_PORT:-8899}"

# ── the install-folder safety rule ──────────────────────────────────────────────────────────────────────────────────────────────────────────
# Sets VERDICT=ok|refuse and VERDICT_WHY. A folder is deleted only when every check passes; a git clone only when clean and fully pushed.
VERDICT=refuse; VERDICT_WHY=""
# clone_verdict <clone> <label>: 0 when deleting the git clone loses nothing, else 1 with VERDICT_WHY naming <label>.
clone_verdict() {
  local CLONE="$1" cl="$2"
  local dirty up ahead excl=""
  # The Cockpit data dir may live inside the clone (the default); it is not clone state.
  case "$DATA_DIR" in "$CLONE"/*) excl=":(exclude)${DATA_DIR#"$CLONE"/}" ;; esac
  if [ -n "$excl" ]; then dirty="$(git -C "$CLONE" status --porcelain -- . "$excl" 2>/dev/null)" || dirty="?"
  else dirty="$(git -C "$CLONE" status --porcelain 2>/dev/null)" || dirty="?"; fi
  if [ -n "$dirty" ]; then VERDICT_WHY="$cl has uncommitted or untracked changes"; return 1; fi
  # t-50f7: a release install sits detached exactly on its release tag (and a clone moved into the layout keeps that): HEAD then holds
  # nothing of the user's, so it needs no upstream; the checks below still cover local branches, stashes, worktrees and edits
  if [ "$(git -C "$CLONE" rev-parse --abbrev-ref HEAD 2>/dev/null)" = HEAD ] && git -C "$CLONE" describe --tags --exact-match HEAD >/dev/null 2>&1; then :
  else
    up="$(git -C "$CLONE" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || up=""
    if [ -z "$up" ]; then VERDICT_WHY="$cl has no upstream branch, so unpushed work cannot be ruled out"; return 1; fi
    ahead="$(git -C "$CLONE" rev-list --count '@{u}..HEAD' 2>/dev/null)" || ahead="?"
    if [ "$ahead" != 0 ]; then VERDICT_WHY="$cl has $ahead commit(s) not on its upstream ($up, as last fetched)"; return 1; fi
  fi
  # Work that is not in the working tree or on HEAD's upstream, and that deleting the clone would lose.
  local other
  other="$(git -C "$CLONE" rev-list --branches --not --remotes 2>/dev/null | head -1)" || other="?"
  if [ -n "$other" ]; then VERDICT_WHY="$cl has a local branch with commits that are on no remote"; return 1; fi
  if git -C "$CLONE" rev-parse -q --verify refs/stash >/dev/null 2>&1; then VERDICT_WHY="$cl has stashed changes"; return 1; fi
  if [ "$(git -C "$CLONE" worktree list --porcelain 2>/dev/null | grep -c '^worktree ')" -gt 1 ]; then VERDICT_WHY="$cl has linked worktrees (they would be left pointing at a deleted folder)"; return 1; fi
  if [ -n "$(git -C "$CLONE" ls-files -v 2>/dev/null | grep -m1 '^[Sh] ')" ]; then VERDICT_WHY="$cl has local edits hidden with skip-worktree or assume-unchanged"; return 1; fi
  return 0
}

install_verdict() {
  VERDICT=refuse
  case "$INSTALL" in /*) ;; *) VERDICT_WHY="the install path is not absolute"; return 0 ;; esac
  if [ "$INSTALL" = "/" ]; then VERDICT_WHY="the install folder resolves to /"; return 0; fi
  if [ "$INSTALL" = "$HOME_P" ]; then VERDICT_WHY="the install folder is your home folder"; return 0; fi
  case "$HOME_P/" in "$INSTALL"/*) VERDICT_WHY="the install folder contains your home folder"; return 0 ;; esac
  if [ ! -f "$CODE/tools/canon" ] || [ ! -f "$CODE/tools/skills.sh" ]; then
    VERDICT_WHY="it does not look like a canon install (tools/canon or tools/skills.sh is missing)"; return 0
  fi
  local ip="$CONFIG_DIR/install_path" rec
  if [ -f "$ip" ]; then
    rec="$(cd "$(cat "$ip")" 2>/dev/null && pwd -P)" || rec=""
    # in the layout install_path names <home>/current (a package, physically); before an install moved into it, <home> itself
    case "$LAYOUT:$rec" in "1:$INSTALL/packages/"*) rec="$INSTALL" ;; esac
    # shellcheck disable=SC2088  # the message names the path as the user writes it
    if [ "$rec" != "$INSTALL" ]; then VERDICT_WHY="~/.config/canon/install_path names a different folder ($(cat "$ip"))"; return 0; fi
  fi
  # t-50f7: in the versioned layout every package that is a git clone (packages/main, and a release clone moved in from the single-tree
  # install, which keeps its .git) is checked, not only main
  local c
  if [ "$LAYOUT" = 1 ]; then
    # In the layout the whole home is deleted, so, as an untracked file kept a single-tree clone, anything canon did not put there keeps it.
    # Neither --yes, --force nor --keep-data overrides this (they never overrode a refusal).
    local e n unknown="" k=0
    for e in "$INSTALL"/* "$INSTALL"/.[!.]* "$INSTALL"/..?*; do
      [ -e "$e" ] || [ -L "$e" ] || continue
      n="$(basename "$e")"
      case "$n" in
        packages|.update.lock|.update.lock.dead.*|.DS_Store) continue ;;
        current|tools) [ -L "$e" ] && continue ;;
      esac
      ! pkg_is_data "$n" || continue
      k=$((k + 1)); [ -d "$e" ] && [ ! -L "$e" ] && n="$n/"
      [ "$k" -gt 3 ] || unknown="$unknown${unknown:+, }$n"
    done
    # t-cb66: packages/ holds the packages (a release name, main) and the temps an interrupted update or install leaves, which canon update
    # sweeps (pkg_sweep); a .tmp-migrate.* (an interrupted move into the layout may have left the user's files there) or anything else keeps
    # the home. A temp some program still runs from (an installer's bootstrap clone) keeps it too, as pkg_sweep skips it.
    local busy="" re='^v[0-9]+\.[0-9]+\.[0-9]+$'
    for e in "$INSTALL"/packages/* "$INSTALL"/packages/.[!.]* "$INSTALL"/packages/..?*; do
      [ -e "$e" ] || [ -L "$e" ] || continue
      n="$(basename "$e")"
      if [ -d "$e" ] && [ ! -L "$e" ]; then
        case "$n" in
          main) continue ;;
          .tmp-v*|.tmp-main.*|.boot.*) pkg_in_use "$e" && busy="${busy:-packages/$n}"; continue ;;
        esac
        [[ ! "$n" =~ $re ]] || continue
        n="$n/"
      elif [ "$n" = .DS_Store ]; then continue
      fi
      k=$((k + 1)); [ "$k" -gt 3 ] || unknown="$unknown${unknown:+, }packages/$n"
    done
    if [ "$k" -gt 0 ]; then
      [ "$k" -le 3 ] || unknown="$unknown, ..."
      VERDICT_HOLDS_USER_FILES=1; VERDICT_WHY="it holds $k item(s) canon did not put there ($unknown); move them out of $INSTALL, then run this again"; return 0
    fi
    if [ -n "$busy" ]; then VERDICT_WHY="$busy is in use by a running program (an install or update in progress); run this again when it has finished"; return 0; fi
    for c in "$INSTALL"/packages/*; do
      [ -e "$c/.git" ] || continue
      clone_verdict "$c" "the git clone packages/$(basename "$c")" || return 0
    done
  elif [ -e "$CLONE/.git" ]; then
    clone_verdict "$CLONE" "the git clone" || return 0
  fi
  VERDICT=ok; VERDICT_WHY=""
}

# ── what is registered, running, stored ─────────────────────────────────────────────────────────────────────────────────────────────────────
# Both registries: skills.sh's ~/.config/canon/projects (Git Bash paths such as /c/Users/x) and the Cockpit's projects.json (JSON-escaped, and on Windows
# C:\Users\x): the same project can appear in both spellings, so every path is brought to the Git Bash form first (cygpath, when present), and the dedupe compares canon's key, ignoring case on Windows.
normalize_path() {
  local p="$1" q
  if _is_windows && command -v cygpath >/dev/null 2>&1; then
    case "$p" in [A-Za-z]:[\\/]*) if q="$(cygpath -u "$p" 2>/dev/null)" && [ -n "$q" ]; then p="$q"; fi ;; esac
  fi
  printf '%s\n' "$p"
}
projects_union() {
  local raw p
  raw="$({ [ -f "$CONFIG_DIR/projects" ] && cat "$CONFIG_DIR/projects" || true
    if [ -f "$DATA_DIR/projects.json" ]; then
      grep -oE '"path"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' "$DATA_DIR/projects.json" | while IFS= read -r line; do
        p="${line#*\"path\"}"; p="${p#*\"}"; p="${p%\"}"
        p="${p//\\\"/\"}"; p="${p//\\\//\/}"; p="${p//\\\\/\\}"
        printf '%s\n' "$p"
      done || true
    fi; } | sed '/^[[:space:]]*$/d' | sed 's/\r$//')"
  [ -n "$raw" ] || return 0
  # t-c8c6: one project, one entry, by canon's key (C:\x\p, C:/x/p and /c/x/p are one folder even without cygpath), case folded on Windows only
  local win=0; _is_windows && win=1
  # shellcheck disable=SC2154  # canon_awk_pkey comes from platform-lib.sh, sourced at the top
  printf '%s\n' "$raw" | while IFS= read -r p; do normalize_path "$p"; done \
    | LC_ALL=C awk -v win="$win" "$canon_awk_pkey"'{ k = pkey($0); if (win) k = tolower(k); if (!seen[k]++) print }' | sort
}

# Processes whose command line mentions the install folder, excluding this script and its ancestors. Printed as "pid command".
install_processes() {
  if _is_windows && command -v powershell.exe >/dev/null 2>&1; then
    # Git Bash's ps has no -axo: ask Windows for the processes whose executable lives in the install folder (it locks those files), as install.ps1 does
    local win; win="$(cygpath -w "$INSTALL")"
    powershell.exe -NoProfile -Command "Get-Process -ErrorAction SilentlyContinue | Where-Object { \$_.Path -and \$_.Path.StartsWith('$win\\', [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { '{0} {1}' -f \$_.Id, \$_.Path }" 2>/dev/null | tr -d '\r' | sed '/^[[:space:]]*$/d' || true
    return 0
  fi
  local skip=" $$ " pid="$$"
  while [ -n "$pid" ] && [ "$pid" != 0 ] && [ "$pid" != 1 ]; do
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')" || pid=""
    [ -z "$pid" ] || skip="$skip$pid "
  done
  ps_utf8 -axo pid=,command= 2>/dev/null | while read -r p cmd; do
    case "$skip" in *" $p "*) continue ;; esac
    # this script's own subshells (command substitutions fork with the same command line; bash 3.2 has no $BASHPID to tell them apart)
    case "$cmd" in */canon-uninstall.sh*|*"/tools/canon uninstall"*) continue ;; esac
    case "$cmd" in *"$INSTALL/"*) printf '%s %s\n' "$p" "$cmd" ;; esac
  done || true
}

board_up() { board_curl -s -o /dev/null --max-time 3 "http://127.0.0.1:$PORT/api/version" 2>/dev/null; }

human_size() { du -sk "$1" 2>/dev/null | awk '{ s=$1; if (s>=1048576) printf "%.1f GB", s/1048576; else if (s>=1024) printf "%.1f MB", s/1024; else printf "%d KB", s }'; }

rc_lines() {  # shell rc files naming <install>/tools: "file:line: text"
  local f
  for f in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.profile" "$HOME/.bash_profile" "$HOME/.zprofile"; do
    [ -f "$f" ] || continue
    grep -nF -e "$INSTALL/tools" -e "$INSTALL/current/tools" "$f" 2>/dev/null | sed "s#^#$f:#" || true
  done
}

windows_path_entry() { printf '%s\\tools' "$(cygpath -w "$INSTALL")"; }

user_path_value() { powershell.exe -NoProfile -Command "[Environment]::GetEnvironmentVariable('PATH','User')" 2>/dev/null | tr -d '\r'; }
user_path_has_entry() {  # Windows only: 0 yes, 1 no, 2 cannot tell
  local cur
  cur="$(user_path_value)" || return 2
  [ -n "$cur" ] || return 2
  printf '%s\n' "$cur" | tr ';' '\n' | grep -qixF "$(windows_path_entry)"
}
other_canon_path_entries() {  # user PATH entries that look like canon but are not this install's: reported, never touched
  user_path_value | tr ';' '\n' | grep -i 'canon' | grep -vixF "$(windows_path_entry)" || true
}

# ── the plan ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
install_verdict
projects="$(projects_union)"
n_projects=0; [ -z "$projects" ] || n_projects="$(printf '%s\n' "$projects" | wc -l | tr -d ' ')"
have_data=0; [ -d "$DATA_DIR" ] && have_data=1
n_snapshots=0
[ "$have_data" = 0 ] || [ ! -d "$DATA_DIR/changes" ] || n_snapshots="$(find "$DATA_DIR/changes" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | wc -l | tr -d ' ')"
data_inside=0; keep_top=cockpit; case "$DATA_DIR" in "$INSTALL"/*) data_inside=1; keep_top="${DATA_DIR#"$INSTALL"/}"; keep_top="${keep_top%%/*}" ;; esac
# t-cb66: in the layout --keep-data keeps every data entry of the home (pkg_is_data), not only keep_top. Windows has no layout, so its
# keep_top hand-over to canon-uninstall.ps1 (and Git Bash's single-tree path) is unchanged.
keep_names=""
if [ "$LAYOUT" = 1 ]; then
  for e in "$INSTALL"/* "$INSTALL"/.[!.]* "$INSTALL"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="$(basename "$e")"; pkg_is_data "$n" || continue
    [ ! -d "$e" ] || [ -L "$e" ] || n="$n/"
    keep_names="$keep_names${keep_names:+, }$n"
  done
fi
# the live pid holding the update lock, when it is not this command (which holds it itself after the confirmation)
lock_holder() {
  local p; p="$(cat "$INSTALL/.update.lock/pid" 2>/dev/null)" || p=""
  if [ -n "$p" ] && [ "$p" != "$$" ] && _pkg_alive "$p"; then printf '%s\n' "$p"; fi
}
# The Cockpit board and daemon of THIS install are stopped by the command itself (cockpit-stop-lib.sh); anything else running from the install
# folder still blocks it. A board that answers but cannot be identified as ours (another install, no lsof/ss) keeps the old refusal.
# (a function, not an inline case: bash 3.2 mis-parses `case ... )` inside $( ))
drop_ours() { local line; while IFS= read -r line; do [ -n "$line" ] || continue; case "$stop_pids" in *" ${line%% *} "*) ;; *) printf '%s\n' "$line" ;; esac; done; }
# Everything the plan and the refusals depend on. It runs for the plan AND again after the confirmation prompt: a session started, or a process
# that appeared or went away while the prompt was open, must change what happens.
probe_all() {
  probe_daemon; probe_board
  stop_pids=" ${BOARD_PID:-} ${DAEMON_PID:-} ${LAUNCHER_PID:-} "
  procs="$(install_processes | drop_ours)" || procs=""
  blockers=""
  if [ "$DAEMON_STATUS" = ours ] && [ "${SESSIONS:-0}" -gt 0 ] && [ "$force" != 1 ]; then
    blockers="$blockers$SESSIONS live agent session(s) are running in the Cockpit; stopping the daemon ends them. Save & End them in the Cockpit first, or re-run with --force."$'\n'
  fi
  if [ "$BOARD_STATUS" = foreign ]; then
    blockers="$blockers""port $PORT is held by a process that is not this install's board (${BOARD_FOREIGN}); it is not touched. Stop it yourself, or point CANON_COCKPIT_PORT at this install's port."$'\n'
  fi
  # Running inside the Cockpit (a Scratch terminal is a child of the daemon): stopping it would kill this very command half-way.
  local anc p; anc=" $(ancestor_pids | tr '\n' ' ') "
  for p in ${DAEMON_PID:-} ${BOARD_PID:-} ${LAUNCHER_PID:-}; do
    case "$anc" in *" $p "*) blockers="$blockers""this command is running inside the Cockpit (its parent chain includes pid $p, which it would stop). Run it from an ordinary terminal outside the Cockpit."$'\n' ;; esac
  done
  if [ "$BOARD_STATUS" = unknown ]; then
    blockers="$blockers""something answers on port $PORT but it cannot be identified as this install's Cockpit board; close its window (the terminal running 'canon') and run this again."$'\n'
  fi
  # t-e37c: the desktop app holds its exe (Windows) and keeps running without its bundle (macOS): it is quit first, never killed
  local dos=darwin; ! _is_windows || dos=windows
  if desktop_running "$dos"; then
    blockers="$blockers""the canon desktop app is open; quit it from its menu-bar or tray icon (Quit), then run this again."$'\n'
  fi
  local lh; [ "$LAYOUT" != 1 ] || lh="$(lock_holder)" || lh=""
  if [ -n "${lh:-}" ]; then
    blockers="$blockers""a canon update is running (pid $lh; its lock is $INSTALL/.update.lock); let it finish, then run this again."$'\n'
  fi
}
probe_all

print_plan() {
  echo "canon uninstall — plan (nothing is changed until you confirm)   [canon $(tr -d '[:space:]' < "$CODE/VERSION" 2>/dev/null || echo unknown), uninstall rev $UNINSTALL_REV]"
  echo ""
  echo "Install folder: $INSTALL"
  if [ "$VERDICT" = ok ]; then
    if [ "$keep" = 1 ] && [ "$LAYOUT" = 1 ]; then echo "  -> DELETE packages/, current, the tools link and the update lock; KEEP the data (--keep-data): ${keep_names:-none}"
    elif [ "$keep" = 1 ] && [ "$data_inside" = 1 ]; then echo "  -> DELETE everything in it except $keep_top/ (kept: --keep-data)"
    else echo "  -> DELETE"; fi
  else
    echo "  -> KEEP: $VERDICT_WHY"
    # Not for a home that holds the user's own files: that rm -rf would delete them.
    [ -n "${VERDICT_HOLDS_USER_FILES:-}" ] || echo "     Remove it yourself when you are sure:  rm -rf \"$INSTALL\""
  fi
  echo ""
  echo "Projects to clean ($n_projects, from ~/.config/canon/projects and the Cockpit registry):"
  if [ -n "$projects" ]; then printf '%s\n' "$projects" | while IFS= read -r p; do
    if [ -d "$p" ]; then echo "  clean   $p"; else echo "  skip    $p (folder missing)"; fi
  done; else echo "  (none)"; fi
  echo "  Per project: canon hooks, skill/agent symlinks, canon imports (via skills.sh uninstall); empty .claude/ and .agents/ folders."
  echo "  Left on purpose: .gitignore canon lines, the .gitattributes canon block, AGENTS.md/CLAUDE.md @ imports, PROMOTED.md, .tickets/."
  echo ""
  echo "Cockpit data: $DATA_DIR"
  if [ "$have_data" = 0 ]; then echo "  (none)"
  elif [ "$keep" = 1 ]; then echo "  -> KEEP (--keep-data): $(human_size "$DATA_DIR"), $n_snapshots restore snapshot(s) of projects without git"
  else echo "  -> DELETE: $(human_size "$DATA_DIR"), including $n_snapshots restore snapshot(s) of projects without git (these cannot be recreated)"; fi
  echo "Config: $CONFIG_DIR  -> $([ "$keep" = 1 ] && echo 'KEEP the skills registrations (--keep-data)' || echo 'removed by skills.sh uninstall')"
  # t-e37c: the desktop app, wherever install or canon update placed it
  if _is_windows; then echo "Desktop app: %LOCALAPPDATA%\\Programs\\canon\\canon-desktop.exe and the Start-menu shortcut  -> REMOVE (by PowerShell, after this command)"
  elif app="$(desktop_app_path darwin)" && { [ -e "$app" ] || [ -L "$app" ]; }; then echo "Desktop app: $app  -> DELETE"; fi
  echo ""
  if _is_windows; then
    echo "Windows user PATH entry: $(windows_path_entry)"
    user_path_has_entry && echo "  -> REMOVE (the old PATH value is printed first)" || { [ $? = 1 ] && echo "  (not present)" || echo "  (could not read the user PATH; it will be checked when removing)"; }
    others="$(other_canon_path_entries)"
    if [ -n "$others" ]; then echo "  Other PATH entries that mention canon (a different install or clone; left alone):"; printf '%s\n' "$others" | sed 's/^/    /'; fi
  else
    local rc; rc="$(rc_lines)"
    if [ -n "$rc" ]; then
      echo "Shell rc lines naming $INSTALL/tools (reported, NOT edited):"
      printf '%s\n' "$rc" | sed 's/^/  /'
      echo "  Remove with your editor, or:  sed -i.bak '\\#$INSTALL/\\(current/\\)\\{0,1\\}tools#d' <file>   (macOS: sed -i '' ...)"
    else echo "Shell rc files: no line names $INSTALL/tools."; fi
  fi
  echo ""
  echo "Cockpit processes:"
  if [ "$BOARD_STATUS" = ours ]; then echo "  will stop: the Cockpit board (pid $BOARD_PID, port $PORT)$([ -n "$LAUNCHER_PID" ] && echo "; the terminal running 'canon' (pid $LAUNCHER_PID) exits with it")"; fi
  if [ "$DAEMON_STATUS" = ours ]; then echo "  will stop: the Cockpit daemon (pid $DAEMON_PID)$([ "${SESSIONS:-0}" -gt 0 ] && echo ", ending $SESSIONS live agent session(s)")"; fi
  if [ "$BOARD_STATUS" != ours ] && [ "$DAEMON_STATUS" != ours ]; then echo "  (none running)"; fi
  rs="$(state_dirs_to_remove)"
  if [ -n "$rs" ]; then echo "Cockpit runtime state (daemon address/token, live-session records):"; printf '%s\n' "$rs" | sed 's/^/  will delete: /'; fi
  echo ""
  if [ -n "$blockers" ]; then printf '%s' "$blockers" | while IFS= read -r b; do echo "BLOCKED: $b"; done; fi
  if [ -n "$procs" ]; then echo "BLOCKED: processes are running from the install folder (not killed by this command):"; printf '%s\n' "$procs" | sed 's/^/  /' | cut -c1-160; fi
}

print_plan
if [ "$dry" = 1 ]; then echo ""; echo "Dry run: nothing was changed."; exit 0; fi

if [ "$yes" != 1 ]; then
  if [ -t 0 ]; then
    # a BLOCKED line refuses after the prompt anyway: stop here instead of asking for a yes that cannot be used
    if [ -n "$blockers" ] || [ -n "$procs" ]; then echo ""; echo "Nothing was changed. Fix what is BLOCKED above, then run canon uninstall again."; exit 1; fi
    printf '\nType yes to continue: '
    read -r answer || answer=""
    [ "$answer" = yes ] || { echo "Nothing was changed."; exit 1; }
  else
    echo ""
    echo "Not a terminal and no --yes: nothing was changed. Re-run with --yes to proceed, or --dry-run to preview."
    exit 2
  fi
fi

# t-cb66: in the layout hold the update lock (as canon update does) from here to the end, so no update writes the home while it is deleted.
# A live holder refuses before anything changes; a stale one (its pid is gone) is taken over. Every exit releases it (the trap; the default
# run deletes it with the home, last).
if [ "$LAYOUT" = 1 ]; then
  pkg_lock "$INSTALL" || { echo "canon uninstall: $PKG_ERR; let it finish, then run this again. Nothing was changed." >&2; exit 1; }
  trap 'pkg_unlock' EXIT
  [ -z "$PKG_NOTE" ] || echo "canon uninstall: $PKG_NOTE."
  [ "$VERDICT" != ok ] || install_verdict   # an update may have changed the home before the lock: decide again (a KEEP never becomes a DELETE)
fi
probe_all   # the world may have changed while the prompt was open (a new session, a process gone): decide again on what is true now
echo ""
echo "Working... (nothing below is undone by closing this window; each step prints when it finishes)"
# ── refusals (before any signal or write) ───────────────────────────────────────────────────────────────────────────────────────────────────
if [ -n "$blockers" ]; then
  echo "" >&2
  printf '%s' "$blockers" | while IFS= read -r b; do echo "canon uninstall: $b" >&2; done
  echo "Nothing was changed." >&2
  exit 1
fi
if [ -n "$procs" ]; then
  echo "canon uninstall: processes are running from $INSTALL (not this install's Cockpit board or daemon):" >&2; printf '%s\n' "$procs" | sed 's/^/  /' | cut -c1-160 >&2
  echo "Close them, then run this again. Nothing was changed." >&2
  exit 1
fi

# ── stop the Cockpit ──────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
# Daemon first (its SIGTERM handler ends every agent session cleanly), then the board; a process that will not exit is reported by pid and
# NOTHING is deleted. The `canon` launcher in the board's terminal exits by itself once the board is gone.
echo ""
if [ "$DAEMON_STATUS" = ours ] || [ "$BOARD_STATUS" = ours ]; then
  echo "[1/5] Stopping the Cockpit..."
  if [ "$DAEMON_STATUS" = ours ]; then
    stop_verified "$DAEMON_PID" daemon || { echo "canon uninstall: the Cockpit daemon (pid $DAEMON_PID) did not exit within ${CANON_STOP_WAIT}s; nothing was deleted. Stop it yourself, then run this again." >&2; exit 1; }
    if [ "$STOP_SIGNALLED" = 1 ]; then echo "  [stopped]  the Cockpit daemon (pid $DAEMON_PID)"; else echo "  [gone]  the Cockpit daemon (pid $DAEMON_PID) had already exited"; fi
  fi
  if [ "$BOARD_STATUS" = ours ]; then
    stop_verified "$BOARD_PID" board || { echo "canon uninstall: the Cockpit board (pid $BOARD_PID) did not exit within ${CANON_STOP_WAIT}s; nothing was deleted. Close it yourself, then run this again." >&2; exit 1; }
    if [ "$STOP_SIGNALLED" = 1 ]; then echo "  [stopped]  the Cockpit board (pid $BOARD_PID)"; else echo "  [gone]  the Cockpit board (pid $BOARD_PID) had already exited"; fi
    if [ -n "$LAUNCHER_PID" ]; then
      w=0; while [ "$w" -lt $((CANON_STOP_WAIT * 5)) ] && [ -n "$(_proc_ident "$LAUNCHER_PID")" ]; do sleep 0.2; w=$((w + 1)); done
    fi
  fi
  procs="$(install_processes)"
  if [ -n "$procs" ]; then
    echo "canon uninstall: processes are still running from $INSTALL after the Cockpit was stopped:" >&2; printf '%s\n' "$procs" | sed 's/^/  /' | cut -c1-160 >&2
    echo "Close them, then run this again. Nothing was deleted." >&2
    exit 1
  fi
else
  echo "[1/5] Cockpit board and daemon: not running, nothing to stop."
fi
# ── execute ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
failed=0
echo ""
echo "[2/5] Cleaning $n_projects project(s) with skills.sh uninstall$(_is_windows && echo " (on Windows this can take about 10 seconds per project)")..."
# skills.sh uninstall works from ~/.config/canon/projects: add projects only the Cockpit knows, so they are cleaned too.
if [ -n "$projects" ]; then
  mkdir -p "$CONFIG_DIR"
  printf '%s\n' "$projects" | while IFS= read -r p; do
    grep -qxF "$p" "$CONFIG_DIR/projects" 2>/dev/null || printf '%s\n' "$p" >> "$CONFIG_DIR/projects"
  done
fi
reg_backup=""
if [ "$keep" = 1 ] && [ -f "$CONFIG_DIR/projects" ]; then reg_backup="$(mktemp)"; cp "$CONFIG_DIR/projects" "$reg_backup"; fi
# A failing project cleanup stops the run here: deleting the install folder now would leave project hooks pointing at nothing.
if ! CANON_UNINSTALL_RUNNING=1 SKILLS_SH_NO_TTY=1 bash "$SCRIPT_DIR/skills.sh" uninstall </dev/null; then
  echo "canon uninstall: skills.sh uninstall failed; the Cockpit (already stopped) is down, and the Cockpit data and the install folder were left in place. Fix the error above and run this again." >&2
  exit 1
fi
# --keep-data keeps the skills registrations, which skills.sh uninstall deletes along with install_path
if [ -n "$reg_backup" ]; then mkdir -p "$CONFIG_DIR" && cp "$reg_backup" "$CONFIG_DIR/projects" && rm -f "$reg_backup" && echo "  [kept]  $CONFIG_DIR/projects (--keep-data)"; fi
if [ -n "$projects" ]; then printf '%s\n' "$projects" | while IFS= read -r p; do
  [ -d "$p" ] || continue
  rmdir "$p/.claude" "$p/.agents" 2>/dev/null || true   # only when empty
done; fi

if [ "$keep" != 1 ] && [ "$have_data" = 1 ]; then
  echo ""
  echo "[3/5] Removing Cockpit data..."
  # the folder must be exactly <data root>/cockpit and not the home folder or a parent of it
  if [ "$(basename "$DATA_DIR")" = cockpit ] && [ "$DATA_DIR" != "$HOME_P/cockpit" ] && [ "${DATA_DIR#/}" != "$DATA_DIR" ]; then
    rm -rf -- "$DATA_DIR" && echo "  [removed]  $DATA_DIR" || { echo "  [fail]  could not remove $DATA_DIR" >&2; failed=1; }
    [ "$data_inside" = 1 ] || rmdir "$DATA_ROOT" 2>/dev/null || true
  else
    echo "  [refused]  $DATA_DIR is not a <data root>/cockpit folder" >&2; failed=1
  fi
elif [ "$keep" = 1 ]; then
  echo ""
  echo "[3/5] Cockpit data: kept (--keep-data)"
else
  echo ""
  echo "[3/5] Cockpit data: none found, nothing to remove."
fi

# The daemon's runtime state (<tmp>/canon-cockpit-board and friends) goes with the data, after the per-project cleanup succeeded.
echo ""
echo "Cockpit runtime state:"
remove_state_dirs || failed=1

if ! _is_windows; then desktop_unplace_darwin || failed=1; fi   # t-e37c: ~/Applications/canon.app, only canon's own

echo ""
echo "[4/5] Install folder: $INSTALL"
if [ "$VERDICT" != ok ]; then
  echo "  [kept]  $INSTALL ($VERDICT_WHY)"
  [ -n "${VERDICT_HOLDS_USER_FILES:-}" ] || echo "  To remove it:  rm -rf \"$INSTALL\""
elif _is_windows; then
  echo "  Deleted by PowerShell after this command exits (a running script cannot delete its own folder)."
  echo ""
  echo "[5/5] Windows: handing over to PowerShell: it removes the PATH entry now and deletes the folder in the background once nothing holds it; the result goes to the log it names."
  tmpd="$(mktemp -d)"; cp "$SCRIPT_DIR/canon-uninstall.ps1" "$tmpd/canon-uninstall.ps1"
  ps_keep=0; [ "$keep" = 1 ] && [ "$data_inside" = 1 ] && ps_keep=1
  exec "${CANON_UNINSTALL_POWERSHELL:-powershell.exe}" -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$tmpd/canon-uninstall.ps1")" \
    -InstallDir "$(cygpath -w "$INSTALL")" -ToolsEntry "$(windows_path_entry)" -KeepCockpit "$ps_keep" -KeepName "$keep_top" -LogFile "$(cygpath -w "$tmpd/canon-uninstall.log")"
elif [ "$LAYOUT" = 1 ]; then
  # t-cb66: everything but the update lock (and, with --keep-data, the data) first, so no update starts on a half-deleted home; the lock last
  lfail=0
  for e in "$INSTALL"/* "$INSTALL"/.[!.]* "$INSTALL"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n="$(basename "$e")"
    [ "$n" != .update.lock ] || continue
    if [ "$keep" = 1 ] && pkg_is_data "$n"; then continue; fi
    rm -rf -- "$e" || lfail=1
  done
  if [ "$lfail" = 1 ]; then echo "  [fail]  could not clear $INSTALL" >&2; failed=1
  elif [ "$keep" = 1 ]; then pkg_unlock; echo "  [removed]  packages/, current, the tools link and the update lock; kept the data: ${keep_names:-none}"
  else rm -rf -- "$INSTALL" && echo "  [removed]  $INSTALL" || { echo "  [fail]  could not remove $INSTALL" >&2; failed=1; }; fi
else
  if [ "$keep" = 1 ] && [ "$data_inside" = 1 ]; then
    find "$INSTALL" -mindepth 1 -maxdepth 1 ! -name "$keep_top" -exec rm -rf -- {} + && echo "  [removed]  everything in $INSTALL except $keep_top/" || { echo "  [fail]  could not clear $INSTALL" >&2; failed=1; }
  else
    rm -rf -- "$INSTALL" && echo "  [removed]  $INSTALL" || { echo "  [fail]  could not remove $INSTALL" >&2; failed=1; }
  fi
fi

echo ""
if _is_windows; then echo "[5/5] Windows PATH entry: kept, because the install folder was kept."
else echo "[5/5] Shell rc files: lines naming this install were listed in the plan above; they are not edited."; fi

echo ""
if [ "$failed" = 0 ]; then echo "canon uninstall: done."; else echo "canon uninstall: finished with errors — see [fail] above." >&2; exit 1; fi
