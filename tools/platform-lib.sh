#!/usr/bin/env bash
# platform-lib.sh — OS probes and the board binary, shared by skills.sh, the Cockpit launchers and sprint-headless(-eval) (t-55c1).
# Source, don't execute. No dependencies beyond bash + coreutils: on Windows, canon may assume only
# Git for Windows (Git Bash and its bundled tools) plus Windows' own cmd.exe/powershell.exe.

_is_windows() {
  case "$(uname -s 2>/dev/null)" in MINGW*|CYGWIN*|MSYS*) return 0 ;; esac
  return 1
}

# t-0fd8: moved from tools/skills/project.sh, one copy for skills.sh and the clean-copy stamp (tools/evidence-copy.sh).
# Create a directory symlink (Unix) or junction (Windows — no elevated rights needed).
_create_dir_link() {
  local target="$1" link="$2"
  if _is_windows; then
    # mklink /J fails if a junction already exists — remove before recreating
    # MSYS_NO_PATHCONV: without it, Git Bash mangles the /c flag into a Windows
    # path, so cmd.exe opens interactively instead of running the command.
    [ -d "$link" ] && MSYS_NO_PATHCONV=1 cmd.exe /c rmdir "$(cygpath -w "$link")" > /dev/null 2>&1 || true
    MSYS_NO_PATHCONV=1 cmd.exe /c mklink /J "$(cygpath -w "$link")" "$(cygpath -w "$target")" > /dev/null
  else
    ln -sfn "$target" "$link"
  fi
}

# Remove a directory symlink (Unix) or junction (Windows) without touching contents.
_remove_dir_link() {
  local link="$1"
  if _is_windows; then
    MSYS_NO_PATHCONV=1 cmd.exe /c rmdir "$(cygpath -w "$link")" > /dev/null 2>&1
  else
    rm "$link"
  fi
}

# t-7ab9 (t-fff4's test wrapper, moved here): a function named like the command, on purpose. macOS mktemp ignores TMPDIR for `mktemp -d`
# and bare `mktemp` and writes under the per-user folder (getconf DARWIN_USER_TEMP_DIR), which Claude Code's sandbox refuses, so a sandboxed
# session could not run sprint start/approve or a gate snapshot. With TMPDIR set those two forms get a template inside it (its trailing /
# dropped: a // path breaks Go path comparisons); any other arguments, or TMPDIR unset, run the real one. GNU mktemp (Linux, Git Bash)
# already behaves this way. Only a shell that sources this file and its subshells see it. A PATH builder must use `type -P`.
# shellcheck disable=SC2120  # it forwards "$@": callers pass -d or a template, or nothing
mktemp() {
  if [[ -n "${TMPDIR:-}" && ( $# == 0 || ( $# == 1 && "$1" == -d ) ) ]]; then command mktemp "$@" "${TMPDIR%/}/canon.XXXXXX"
  else command mktemp "$@"; fi
}

# canon_lock_path <dir> — t-154c: the folder as the Cockpit daemon (a Windows program) reads it, for a .cockpit-cwd lock: on Git Bash
# the Windows form C:/Users/... (cygpath -m of the symlink-resolved path, else `pwd -W`, else that path as it is); elsewhere `pwd -P`.
# tkt wrote /c/Users/... and the daemon started the session in the main checkout instead (the VM, 2026-11-19).
canon_lock_path() {
  local p w
  p="$(cd "$1" 2>/dev/null && pwd -P)" || { printf '%s\n' "$1"; return 0; }
  if _is_windows; then
    if command -v cygpath >/dev/null 2>&1 && w="$(cygpath -m "$p" 2>/dev/null)" && [[ -n "$w" ]]; then printf '%s\n' "$w"; return 0; fi
    if w="$(cd "$1" 2>/dev/null && pwd -W 2>/dev/null)" && [[ -n "$w" ]]; then printf '%s\n' "$w"; return 0; fi
  fi
  printf '%s\n' "$p"
}

# canon_trace_start — t-f9b1: with CANON_TRACE set (1, or a file path), every command the calling script runs from here on is appended to a trace
# file as "<seconds> <file>:<line> <command>" (the text before expansion), so a hang names its last command. A DEBUG trap with functrace, not
# set -x: bash 3.2 (macOS) has no BASH_XTRACEFD. Unset: nothing happens. An unwritable file is said once and tracing stays off.
canon_trace_start() {
  case "${CANON_TRACE:-}" in ""|0|false|no|off) return 0 ;; esac   # reviewer: "0" is off, never a file named 0
  local f="$CANON_TRACE"
  [[ "$f" == 1 ]] && f="${TMPDIR:-/tmp}/canon-trace-$(date +%s)-$$.log"
  if ! : >> "$f" 2>/dev/null; then echo "${0##*/}: cannot write the trace file $f; not tracing" >&2; return 0; fi
  CANON_TRACE_FILE="$f"
  echo "${0##*/}: tracing to $f" >&2
  set -o functrace
  trap 'printf "%s %s:%s %s\n" "$SECONDS" "${BASH_SOURCE[0]##*/}" "$LINENO" "$BASH_COMMAND" >> "$CANON_TRACE_FILE" 2>/dev/null || true' DEBUG
}

# True if path is a directory symlink (Unix) or junction (Windows).
_is_dir_link() {
  local link="$1"
  if _is_windows; then
    # t-f7e6: the path goes in through an environment variable, never into the command text: a folder name with a ' (a person's
    # O'Brien, or a name a branch chose) would otherwise end the quoted string and run as PowerShell.
    [ -d "$link" ] && \
      CANON_LINK_PATH="$(cygpath -w "$link")" powershell.exe -NoProfile -Command \
        '$i=Get-Item -LiteralPath $env:CANON_LINK_PATH -EA SilentlyContinue; if($i){($i.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0}' \
        2>/dev/null | tr -d '\r\n' | grep -qi "true"
  else
    [ -L "$link" ]
  fi
}

# t-f5e4: a branch or cloud PR controls what is in a worktree, so a link planted at .claude, .agents or deeper must not carry a
# write out of it. Same rule as the Go side (worktreelinks.go underLink / notRegular), held by tests/worktree-links-parity.sh.
# _under_link <root> <path>: 0 when a folder from <root> down to <path>'s parent is a symlink/junction or not a folder
# (canon then writes nothing below it). Stricter than resolving the path: a link that points back inside is refused too.
_under_link() {
  local root="${1%/}" rel part cur
  rel="$(dirname "$2")"; rel="${rel#"$root"}"; rel="${rel#/}"
  [ -n "$rel" ] || return 1
  cur="$root"
  while [ -n "$rel" ]; do
    part="${rel%%/*}"; cur="$cur/$part"
    case "$rel" in */*) rel="${rel#*/}" ;; *) rel="" ;; esac
    [ -e "$cur" ] || [ -L "$cur" ] || return 1   # not there yet: mkdir makes a real folder
    _is_dir_link "$cur" && return 0
    [ -d "$cur" ] || return 0
  done
  return 1
}
# _not_regular <path>: 0 when <path> exists and is not a plain file (a symlink, even a dangling one, or a folder).
_not_regular() { { [ -e "$1" ] || [ -L "$1" ]; } && { [ -L "$1" ] || [ ! -f "$1" ]; }; }

# wt_write_ok <path>... — t-f7e6: the check every bash writer into .tickets/ or .claude/ makes first. In a linked worktree a branch or cloud
# PR controls the tree, so a write is refused (one line on stderr, return 1) when a folder from the worktree's top down to <path> is a
# link or junction (.tickets itself included) or <path> exists and is not a plain file. A path outside that worktree (CANON_TICKETS_DIR
# naming the main checkout's tickets) and any write in a main checkout pass: a person's own links there are theirs (user, 2026-11-15).
# The worktree is asked of git from $PWD, once per folder, never from <path>'s folder: from there git follows the planted link and can
# answer for an outside repository. Call it as `wt_write_ok "$f" || <refuse>`, so a caller without this file (127) refuses too.
_WT_ASKED="" _WT_TOP_P="" _WT_TOP_L=""
_wt_top() {
  [[ "$_WT_ASKED" == "$PWD" ]] && return 0
  _WT_ASKED="$PWD"; _WT_TOP_P=""; _WT_TOP_L=""
  local out top gd cdir pre
  out="$(git -C "$PWD" rev-parse --show-toplevel --absolute-git-dir --git-common-dir --show-prefix 2>/dev/null)" || return 0
  { read -r top; read -r gd; read -r cdir; read -r pre || true; } <<< "$out"   # pre is an empty last line at the top: read returns 1
  cdir="$(cd "$PWD" && cd "$cdir" 2>/dev/null && pwd -P)" && gd="$(cd "$gd" 2>/dev/null && pwd -P)" || return 0
  [[ "$gd" != "$cdir" ]] || return 0   # the main checkout: its git dir is the common one
  _WT_TOP_P="$(cd "$top" && pwd -P)"
  pre="${pre%/}"; _WT_TOP_L="$PWD"; [[ -z "$pre" ]] || _WT_TOP_L="${PWD%/"$pre"}"
}
wt_write_ok() {
  local arg p top
  _wt_top
  for arg in "$@"; do
    p="$arg"; case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
    if [[ -n "$_WT_TOP_P" && "$p" == "$_WT_TOP_P/"* ]]; then top="$_WT_TOP_P"
    elif [[ -n "$_WT_TOP_L" && "$p" == "$_WT_TOP_L/"* ]]; then top="$_WT_TOP_L"
    else continue; fi
    if _not_regular "$p"; then echo "canon: refusing to write $arg: it is a link or not a plain file in this worktree (t-f7e6)" >&2; return 1; fi
    if _under_link "$top" "$p"; then echo "canon: refusing to write $arg: a folder on its path is a link or junction in this worktree (t-f7e6)" >&2; return 1; fi
  done
  return 0
}

# utf8_locale — a UTF-8 locale to run ps under (the current one if it is UTF-8), or nothing and 1 when the machine has none (t-50f7).
# Under the C locale ps escapes the bytes of a non-ASCII path in a command line (macOS: M-CM-), so matching a process to an install folder
# by its path would silently miss; with a UTF-8 locale it prints them as they are.
utf8_locale() {
  local cur="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" all c
  case "$cur" in *.[Uu][Tt][Ff]-8|*.[Uu][Tt][Ff]8|*.[Uu][Tt][Ff]-8@*|*.[Uu][Tt][Ff]8@*) printf '%s\n' "$cur"; return 0 ;; esac
  all="$(locale -a 2>/dev/null)" || all=""
  for c in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
    case $'\n'"$all"$'\n' in *$'\n'"$c"$'\n'*) printf '%s\n' "$c"; return 0 ;; esac
  done
  return 1
}

# ps_utf8 <ps arguments...> — ps under utf8_locale when there is one (command lines then carry non-ASCII paths as bytes).
ps_utf8() {
  local l
  if l="$(utf8_locale)"; then LC_ALL="$l" ps "$@"; else ps "$@"; fi
}

# has_non_ascii <text> — the text has a byte outside printable ASCII (what a ps without a UTF-8 locale cannot show as it is).
has_non_ascii() { [ -n "$(printf '%s' "$1" | LC_ALL=C tr -d ' -~')" ]; }

# board_rel_path — canon's program, canon-go (the board server and the Cockpit daemon in one, t-bdb0), relative to a canon install
# (t-15d8: the Go board on every OS). The one owner of this path: cockpit-launch-lib.sh starts it (`canon-go board <port>`) and
# cockpit-stop-lib.sh recognises the running board and daemon by it plus their mode word. tools/fetch-daemon.sh's component table
# names the same destination (it runs standalone, without this file).
board_rel_path() {
  if _is_windows; then echo tools/canon-go-win.exe; else echo tools/canon-go-bin/canon-go; fi
}

# board_bin — canon-go of this install: <install>/$(board_rel_path), or SPRINT_CHECK_BIN when set (a test's build).
board_bin() {
  if [[ -n "${SPRINT_CHECK_BIN:-}" ]]; then echo "$SPRINT_CHECK_BIN"; return; fi
  local d=.; [[ "${BASH_SOURCE[0]}" == */* ]] && d="${BASH_SOURCE[0]%/*}"   # t-f1fc: no dirname fork (~0.08 s a start in Git Bash)
  echo "$(cd "$d/.." && pwd)/$(board_rel_path)"
}

# board_helper_bin — board_bin when it has the helper subcommands (t-b62a: they replaced inline python3); else says how to get it
# and fails. Callers check first, so a missing binary never surfaces after a paid `claude -p` run. Checked through --help: an older
# board takes an unknown first word for a port and would start serving instead of answering. canon-go takes a helper word as the
# board's (only `daemon` and `board` are mode words, t-bdb0), so callers run `<bin> headless-json` as before.
board_helper_bin() {
  local b h; b="$(board_bin)"
  h="$("$b" --help 2>/dev/null)" || h=""
  case "$h" in *headless-json*) echo "$b"; return 0 ;; esac
  echo "canon's board binary ($b) is missing, does not run, or is older than these tools; run canon update to fetch it." >&2
  return 1
}

# headless_parse <board> — `claude -p --output-format json` on stdin; sets IS_ERROR (True/False/PARSE_ERROR), SESSION_ID and
# RESULT_TEXT for tools/sprint-headless and tools/sprint-headless-eval.
headless_parse() {
  local parsed; parsed="$("$1" headless-json)"
  # shellcheck disable=SC2034  # set for the caller: headless_parse's contract
  IS_ERROR="$(printf '%s\n' "$parsed" | cut -f1)"
  # shellcheck disable=SC2034  # set for the caller
  SESSION_ID="$(printf '%s\n' "$parsed" | cut -f2)"
  # shellcheck disable=SC2034  # set for the caller
  RESULT_TEXT="$(printf '%s\n' "$parsed" | cut -f3- | tr '\002' '\n')"
}

# close_started_since_start <id> — t-985c: true when the activity log holds a close.started for <id> after its newest sprint.started (the
# daemon's closeBeganIn is the Go reader of the same rule, t-3e06). pre-gate-check.sh records the close once per sprint by it; `sprint
# pre-gate-check` prints the Close model line when that run recorded it.
close_started_since_start() { event_since_start "$1" close.started; }

# event_files — fills the caller's local `files` array with the event logs under $CANON_HOME/events (an array, so a path with a
# space stays one word); returns 1 when there are none. One owner for every event reader here and in tools/sprint (t-2756).
event_files() {
  local d="${CANON_HOME:-${HOME:-}/.canon}/events" f
  for f in "$d"/*.jsonl; do [[ -f "$f" ]] && files+=("$f"); done
  (( ${#files[@]} ))
}

# event_since_start <id> <kind> — true when the activity log holds a <kind> event for <id> after its newest sprint.started
# (the person's yes to the close is close_answer's in tools/sprint: a later no withdraws it, t-cc4e).
event_since_start() {
  local files=(); event_files || return 1
  awk -v t="\"ticket\":\"$1\"" -v k="\"kind\":\"$2\"" 'index($0, t) { if (index($0, "\"kind\":\"sprint.started\"")) s = 0; else if (index($0, k)) s = 1 } END { exit !s }' "${files[@]}"
}

# The gate roles (t-864c: one list, read by gate-snapshot.sh --role and subagent-log.sh --agent-type): each writes one report under
# .tickets/<id>/ (gate_report) whose verdict gate.finished carries (gate_verdict).
GATE_ROLES="reviewer evaluator speccheck evaluator2"
gate_role_ok() { [[ -n "${1:-}" && " $GATE_ROLES " == *" $1 "* ]]; }
gate_report() {
  case "$1" in
    reviewer) echo review-notes.md ;; evaluator) echo eval-report.md ;; evaluator2) echo eval-report-2.md ;; speccheck) echo spec-review.md ;;
  esac
}
# gate_verdict <role> <report file> — the evaluators' `pass:`/`fail:`/… line; the others' first word under `## Verdict`
gate_verdict() {
  case "$1" in
    evaluator|evaluator2) awk 'match($0, /^(pass|fail|partial|not-run):/) { print substr($0, 1, RLENGTH - 1); exit }' "$2" ;;
    *) awk '/^## Verdict/ { on = 1; next } on && NF { print $1; exit }' "$2" | tr -d '*' ;;
  esac
}

# gate_finished_event <source> <root> <ticket> <role> <model> <tokens> <minutes> [<transcript path>] [<usage source: transcript|typed>] [<model id>] — the one gate.finished writer (t-e371: subagent-log and
# Copilot's relay-report): the verdict its report states (unknown if none yet), the reviewer's Act On count, and under Claude Code which
# agent really ran the evaluator. Observer-only, like canon_event.
gate_finished_event() {
  local src="$1" root="$2" t="$3" role="$4" model="$5" tokens="$6" minutes="$7" tx="${8:-}" usage="${9:-}" mid="${10:-}" tdir rep verdict=unknown acts act="" agent=""
  tdir="$root/.tickets/$t"; rep="$tdir/$(gate_report "$role")"
  [ -f "$rep" ] && verdict="$(gate_verdict "$role" "$rep" 2>/dev/null)"
  [[ "$verdict" =~ ^(YES|NO|pass|fail|partial|not-run|READY|GAPS)$ ]] || verdict=unknown
  # t-9113: how many Act On items the reviewer raised (an `Act On: none` line is 0; the rule of tools/sprint's review check), so the log can
  # say whether the reviewer changed the outcome. Absent when the report has no Act On line (an evaluator run, or no report).
  if [[ "$role" == reviewer && -f "$tdir/review-notes.md" ]]; then
    acts="$(grep -E "^[[:space:]]*[-*]?[[:space:]]*Act On:[[:space:]]*[^[:space:]]" "$tdir/review-notes.md" | sed -E 's/^[[:space:]]*[-*]?[[:space:]]*Act On:[[:space:]]*//; s/\r$//' | tr '[:upper:]' '[:lower:]')" || acts=""
    [[ -z "$acts" ]] || act="$(grep -cvE '^none([^[:alnum:]_]|$)' <<< "$acts" || true)"
  fi
  # t-ff14: which agent really ran the evaluator (canon-evaluator, or a general-purpose/Plan fallback), from the harness's own transcript the
  # caller found (`sprint gate-done`'s _gate_usage: the one that holds its run-id, t-87bd), never from what the caller says. Absent when none.
  if [[ ( "$role" == evaluator || "$role" == evaluator2 ) && -n "$tx" && -f "${tx%.jsonl}.meta.json" ]]; then
    agent="$(sed -nE '/"agentType"/{s/.*"agentType"[[:space:]]*:[[:space:]]*"([A-Za-z0-9-]{1,32})".*/\1/p;q;}' "${tx%.jsonl}.meta.json")"
  fi
  canon_event gate.finished "$src" "$root" "ticket=$t" "role=$role" "verdict=$verdict" \
    ${model:+"model=$model"} ${tokens:+"tokens=$tokens"} ${tokens:+${usage:+"usage=$usage"}} ${minutes:+"minutes=$minutes"} ${agent:+"agent=$agent"} ${act:+"act_on=$act"} ${mid:+"model_id=$mid"}
  return 0
}

# gate_finished_relayed <ticket> <role> — t-e371: true when the newest gate.started/gate.finished for that ticket and role is Copilot's
# relay-report gate.finished (source sprint): that run is already logged, so subagent-log writes no second event for it.
gate_finished_relayed() {
  local files=(); event_files || return 1
  T="\"ticket\":\"$1\"" R="\"role\":\"$2\"" awk '
    index($0, ENVIRON["T"]) && index($0, ENVIRON["R"]) {
      if (index($0, "\"kind\":\"gate.started\"")) s = 0
      else if (index($0, "\"kind\":\"gate.finished\"")) s = index($0, "\"source\":\"sprint\"") > 0
    } END { exit !s }' "${files[@]}"
}

# canon_event <kind> <source> <project dir> key=value... — one event line (t-f182) through the board binary, after the write it
# describes succeeded. Observer-only: never prints, never fails, never waits on a missing or older board (it is skipped).
# The board is checked once per shell (_CANON_EVENT_BOARD: a path, or "-" for none), through its --help: a board from
# before t-f182 has the other helpers but not `event`, and would take the word for a port and serve forever.
canon_event() {
  local root b h
  if [ -z "${_CANON_EVENT_BOARD:-}" ]; then
    _CANON_EVENT_BOARD=-
    b="$(board_bin)"; h="$("$b" --help 2>/dev/null)" || h=""
    case "$h" in *"event <kind>"*) _CANON_EVENT_BOARD="$b" ;; esac
    case "$h" in *"[--actor "*) _CANON_EVENT_ACTOR_OK=1 ;; *) _CANON_EVENT_ACTOR_OK= ;; esac
  fi
  [ "$_CANON_EVENT_BOARD" != - ] || return 0
  root="$(cd "$3" 2>/dev/null && pwd -P)" || root="$3"
  # t-7c89: CANON_EVENT_ACTOR=system marks a record canon makes itself; a board without --actor writes the line without it.
  local actor=()
  [ -z "${CANON_EVENT_ACTOR:-}" ] || [ -z "${_CANON_EVENT_ACTOR_OK:-}" ] || actor=(--actor "$CANON_EVENT_ACTOR")
  "$_CANON_EVENT_BOARD" event "$1" --source "$2" --project "$root" ${actor[@]+"${actor[@]}"} "${@:4}" </dev/null >/dev/null 2>&1 || true
  return 0
}

# callers_run <when> <ticket dir> <callers.sh args>... — t-ec73: the one runner of tools/callers.sh: times it, writes the
# callers.listed event (counts only; none with no ticket dir) and leaves what it printed in CALLERS_OUT. Returns 1 when the scan failed.
# Run it in the checkout to scan.
callers_run() {
  local when="$1" tdir="$2" t0 rc=0; shift 2
  t0="$(_now_ms)"
  CALLERS_OUT="$(bash "$(dirname "${BASH_SOURCE[0]}")/callers.sh" "$@" 2>&1)" || rc=$?
  callers_event "$when" "$tdir" "$(($(_now_ms) - t0))" "$rc"
  return $((rc != 0))
}

# callers_event <when> <ticket dir> <ms> <rc> — the event of one run, from CALLERS_OUT; a run that never started passes rc 1.
callers_event() {
  local when="$1" tdir="$2" ms="$3" rc="$4" result=failed names=0 places=0 tests=0 out nl=$'\n'
  [[ -n "$tdir" ]] || return 0
  if (( rc == 0 )); then
    out="$nl${CALLERS_OUT-}"
    local re='^callers: [0-9]+ names from .*; [0-9]+ references .*, [0-9]+ tests$' head="${CALLERS_OUT%%$nl*}"
    if [[ "$head" =~ $re ]]; then
      names="${head#callers: }"; names="${names%% *}"
      places="${head#*; }"; places="${places%% *}"
      tests="${head##*, }"; tests="${tests%% *}"
    fi
    local stop="$nl  scan stopped at [0-9]+ s: the list is incomplete($nl|\$)"   # the whole line: a file can be named like its start
    if [[ "$out" =~ $stop ]]; then result=incomplete
    elif [[ "$places" == 0 && "$out" != *"$nl  too common to list: "* ]]; then result=none
    else result=listed; fi
  fi
  canon_event callers.listed sprint "$(dirname "$(dirname "$tdir")")" "ticket=${tdir##*/}" "when=$when" "names=$names" \
    "places=$places" "tests=$tests" "ms=$ms" "result=$result"
}

# _now_ms — milliseconds from date where it has %N (GNU, recent macOS), else whole seconds
_now_ms() {
  local n; n="$(date +%s%N 2>/dev/null)" || n=""
  if [[ "$n" =~ ^[0-9]{19}$ ]]; then echo "${n:0:13}"; else echo "$(($(date +%s) * 1000))"; fi
}

# t-ec73: the list the builder saw (first commit, or by hand), kept apart from the gates' callers.tsv for gate.finding's `seen`
callers_seen_drop() { evidence_drop "$1" callers-seen.tsv; }

# evidence_drop <ticket dir> <file>... — removes files from its evidence/, never through a symlinked folder
evidence_drop() {
  local d="$1" f; shift
  [[ -L "$d" || -L "$d/evidence" ]] && return 0
  for f in "$@"; do rm -f -- "$d/evidence/$f"; done
}

# machine_line — this machine in one line from the board binary (t-c542: OS and version, chip, cores, RAM; never the hostname),
# when it has `machine` (checked through --help: an older board takes the word for a port and serves); else fails.
machine_line() {
  local b h; b="$(board_bin)"
  h="$("$b" --help 2>/dev/null)" || h=""
  case "$h" in *"machine [--json]"*) "$b" machine 2>/dev/null ;; *) return 1 ;; esac
}

# main_checkout <any checkout dir> — the project's main checkout (the folder holding git's common dir), physical path; fails for a
# folder outside git or a layout without a .git folder (bare).
main_checkout() {
  local common
  common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  [ "$(basename "$common")" = .git ] || return 1
  (cd -P "$(dirname "$common")" 2>/dev/null && pwd -P)
}

# recent_board — the board binary when it has `recent` (t-2db7; checked through --help: an older board takes the word for a port and
# serves); else fails.
recent_board() {
  local b h; b="$(board_bin)"; h="$("$b" --help 2>/dev/null)" || h=""
  case "$h" in *"recent --project"*) echo "$b" ;; *) return 1 ;; esac
}

# handoff_recent <any checkout dir> — t-2db7: rewrite the Recent activity block of the MAIN checkout's HANDOFF.md from the activity
# log, from whichever checkout a command runs in. A worktree's own HANDOFF.md never gets it (branches would conflict on it at every
# merge). Observer-only like canon_event: no HANDOFF.md, no git, an older board or a failed write changes nothing and never fails.
handoff_recent() {
  local main b
  main="$(main_checkout "$1")" || return 0
  [ -f "$main/HANDOFF.md" ] || return 0
  b="$(recent_board)" || return 0
  "$b" recent --project "$main" --handoff "$main/HANDOFF.md" </dev/null >/dev/null 2>&1 || true
  return 0
}

# cap_board — the board binary when it has `caps` (checked through --help: an older board takes the word for a port and serves); else fails.
cap_board() { board_has "caps [--json]"; }
# board_has <needle> — board_bin when its --help lists <needle> (a helper this install's binary has); else fails. Through --help because an older
# board takes an unknown first word for a port and would start serving instead of answering (see board_helper_bin).
board_has() {
  local b h; b="$(board_bin)"; h="$("$b" --help 2>/dev/null)" || h=""
  case "$h" in *"$1"*) echo "$b" ;; *) return 1 ;; esac
}
# heavy_kind <stamp name> <its `$ <command>` line> — t-9cc4: the one rule for a heavy stamp (t-749b: the close runs it once, after the
# evaluator's pass): `suite` for the full suite's stamp (test-sh), `board` for a full board spec (tests/run-board-spec.sh with no --grep or --listed) or a
# guard over one (board-spec-guard.js with no --partial), whatever the stamp is called; exit 1 for any other.
heavy_kind() {
  [[ "$1" != test-sh ]] || { echo suite; return 0; }
  # t-e2cf: the evaluator's own two logs are never deferred, whatever command was stamped under their names
  [[ "$1" != test-sh-fast && "$1" != board-spec-listed ]] || return 1
  if [[ "$2" =~ ^\$\ (bash\ )?(\./)?tests/run-board-spec\.sh(\ |$) && " $2 " != *" --grep "* && " $2 " != *" --listed "* ]]; then echo board; return 0; fi
  if [[ "$2" =~ ^\$\ node\ tests/board-spec-guard\.js\  && " $2 " != *" --partial "* ]]; then echo board; return 0; fi
  return 1
}
# canon_run_events — t-9cc4: 0 when the board binary takes the started/refused events and their fields (it has transcript-model, added with
# them); an older one refuses a whole event for one unknown field, so the callers then write what they wrote before.
canon_run_events() { board_has 'transcript-model' >/dev/null; }
# event_takes <kind> <field> — 0 when this canon-go takes <field> on <kind>: an older one refuses a whole event for one unknown field.
# `--help` first: an older board takes an unknown word for a port and serves.
event_takes() {
  local b s
  b="$(board_has 'api schema')" || return 1
  s="$("$b" api schema --json 2>/dev/null)" || return 1
  K="\"$1\": [" N="\"name\": \"$2\"" awk 'index($0, ENVIRON["K"]) { on = 1; next } on && /\]/ { exit }
    on && index($0, ENVIRON["N"]) { found = 1; exit } END { exit !found }' <<< "$s"
}
# event_id_field <kind> <field> <id> — t-9588: prints `<field>=<id>` when <id> is a full commit id and this canon-go takes that field
# on that kind, else nothing.
event_id_field() {
  [[ "${3:-}" =~ ^[0-9a-f]{40}$ ]] || return 0
  if event_takes "$1" "$2"; then printf '%s=%s' "$2" "$3"; fi
  return 0
}
# class_table — this install's tools/finding-classes.tsv (t-70f2), the one table of finding classes.
class_table() { echo "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/finding-classes.tsv"; }
# canon_usage <table> — print a CLI's help from its usage table (t-ffa8: tools/sprint-usage.tsv, tools/tkt-usage.tsv, the one owner
# of each help text). Rows: `@intro|@footer<TAB>text`, `@group<TAB>Name` (declares the group order), `Group<TAB>synopsis<TAB>description`;
# '#' and blank lines skipped. Commands print by declared group, then file order, so a row added anywhere lands in its group. Descriptions
# start at column 29 (a synopsis of 26+ chars puts its description on the next line) and wrap at 80. A row naming an undeclared group fails.
canon_usage() {
  [[ -f "$1" ]] || { echo "usage table missing: $1 (run canon update to restore canon's tools)" >&2; return 1; }
  awk -F'\t' -v col=28 -v width=80 '
    function emit(syn, desc,   n, w, i, line, pad, first) {
      pad = sprintf("%" col "s", "")
      if (length(syn) <= col - 3) line = sprintf("  %-" (col - 2) "s", syn)
      else { print "  " syn; line = pad }
      n = split(desc, w, " "); first = 1
      for (i = 1; i <= n; i++) {
        if (!first && length(line) + 1 + length(w[i]) > width) { print line; line = pad; first = 1 }
        line = line (first ? "" : " ") w[i]; first = 0
      }
      if (n || length(syn) <= col - 3) { sub(/ +$/, "", line); print line }
    }
    /^#/ || /^[[:space:]]*$/ { next }
    $1 == "@intro"  { intro[++ni] = $2; next }
    $1 == "@footer" { foot[++nf] = $2; next }
    $1 == "@group"  { gname[++ng] = $2; gid[$2] = ng; next }
    { r++; rg[r] = $1; rs[r] = $2; rd[r] = $3; rl[r] = FNR }
    END {
      for (i = 1; i <= r; i++) if (!(rg[i] in gid)) { printf "%s:%d: group \"%s\" has no @group row\n", FILENAME, rl[i], rg[i] > "/dev/stderr"; exit 2 }
      for (i = 1; i <= ni; i++) print intro[i]
      for (g = 1; g <= ng; g++) {
        print ""; print gname[g] ":"
        for (i = 1; i <= r; i++) if (rg[i] == gname[g]) emit(rs[i], rd[i])
      }
      if (nf) print ""
      for (i = 1; i <= nf; i++) print foot[i]
    }' "$1"
}
# cap_table — this install's tools/caps.tsv (t-19bb), the table the tools that run here enforce.
cap_table() { local d=.; [[ "${BASH_SOURCE[0]}" == */* ]] && d="${BASH_SOURCE[0]%/*}"; echo "$(cd "$d" && pwd)/caps.tsv"; }
# cap_read <caps --json output> — sets CAP_NAME CAP_USED CAP_LIMIT CAP_UNIT CAP_LEFT CAP_OVER; fails unless it is a reading:
# "not capped" and "not present" exit 0 too, so exit 0 alone never means within (t-19bb).
cap_read() {   # t-f1fc: bash regexes, no sed forks; `.*` first, so the last "key": wins, as the sed it replaced did (caps --json is one line)
  local j="$1" re
  CAP_USED=""; re='.*"used":([0-9-]*)'; [[ $j =~ $re ]] && CAP_USED="${BASH_REMATCH[1]}"; [ -n "$CAP_USED" ] || return 1
  CAP_NAME=""; re='.*"name":"([^"]*)"'; [[ $j =~ $re ]] && CAP_NAME="${BASH_REMATCH[1]}"
  CAP_LIMIT=""; re='.*"limit":([0-9]*)'; [[ $j =~ $re ]] && CAP_LIMIT="${BASH_REMATCH[1]}"
  CAP_UNIT=""; re='.*"unit":"([^"]*)"'; [[ $j =~ $re ]] && CAP_UNIT="${BASH_REMATCH[1]}"
  CAP_LEFT=""; re='.*"left":([0-9-]*)'; [[ $j =~ $re ]] && CAP_LEFT="${BASH_REMATCH[1]}"
  CAP_OVER=""; re='.*"over":([a-z]*)'; [[ $j =~ $re ]] && CAP_OVER="${BASH_REMATCH[1]}"
  return 0
}

# plan_files <plan.md>: every token under its ## Files, one per line, once (a file name, or a word beside it). t-9285: the one reader of
# that section for cap_headroom and tkt's push facts.
plan_files() {
  awk '/^```/ { fence = !fence } !fence && /^## / { f = ($0 ~ /^## Files[[:space:]]*$/); next }
            f { gsub(/\r/, ""); n = split($0, tk, /[ \t,;()`]+/); for (i = 1; i <= n; i++) { t = tk[i]; sub(/[.:]$/, "", t); if (t != "" && !seen[t]++) print t } }' "$1"   # t-f1fc: one awk (was awk | tr | tr | sed | awk): a program start is ~0.08 s in Git Bash
}

# cap_headroom <project root> <plan.md> [<source> <ticket> <stage>] — t-cc88: one line per file named under plan.md's ## Files that
# has a tools/caps.tsv row with under 10% left or over it ("<file>: 895 of 900 words, 5 left: make room first"), so a plan sees a
# nearly full file before editing it. A capped file the meter cannot measure says so; silence means room. With a stage, each line
# also writes budget.warned / budget.exceeded (t-c990; the row name, never the path). Information only: never fails.
cap_headroom() {
  local root="$1" plan="$2" src="${3:-}" ticket="${4:-}" stage="${5:-}" b f out err rc kind
  [ -f "$plan" ] || return 0
  local table; table="$(cap_table)"
  # t-54c9: only a token that can match a row reaches canon-go (the --help probe and one caps run each cost ~0.1-0.2 s in Git Bash).
  # findCapRow (caps.go) stays the one matcher: a token matches a row's name, its path, or the same file through links, so its basename is in
  # the table text (any case: Windows resolves case) unless the token or the row's path is a link. Read the table once; an unreadable table
  # or a linked row path turns the filter off (every token goes, as before).
  local tsv="" filter=true tok row nocase=false toks=() cands=()
  if [ -r "$table" ]; then IFS= read -r -d '' tsv < "$table" || true; else filter=false; fi
  if $filter; then
    while IFS=$'\t' read -r _ row _; do
      if [[ -n "$row" && "$row" != "#"* && "$row" != - && -L "$root/$row" ]]; then filter=false; break; fi
    done <<< "$tsv"
  fi
  while IFS= read -r tok; do toks+=("$tok"); done < <(plan_files "$plan")
  shopt -q nocasematch && nocase=true
  for tok in ${toks[@]+"${toks[@]}"}; do
    [ -f "$root/$tok" ] || continue
    if $filter && [[ ! -L "$root/$tok" ]]; then
      shopt -s nocasematch; [[ "$tsv" == *"${tok##*/}"* ]] && rc=0 || rc=1; $nocase || shopt -u nocasematch
      (( rc == 0 )) || continue
    fi
    cands+=("$tok")
  done
  (( ${#cands[@]} )) || return 0
  b="$(cap_board)" || return 0
  err="$(mktemp)" || return 0
  for f in "${cands[@]}"; do
    rc=0; out="$(cd "$root" && "$b" caps --json --table "$table" "$f" </dev/null 2>"$err")" || rc=$?
    if [ "$rc" -eq 2 ]; then printf '%s: cap not measured: %s\n' "$f" "$(head -1 "$err")"; continue; fi
    cap_read "$out" || continue
    if [ "$CAP_OVER" = true ]; then kind=budget.exceeded; printf '%s: %s of %s %s, over by %s: make room first\n' "$f" "$CAP_USED" "$CAP_LIMIT" "$CAP_UNIT" "$((CAP_USED - CAP_LIMIT))"
    elif [ $((CAP_LEFT * 10)) -lt "$CAP_LIMIT" ]; then kind=budget.warned; printf '%s: %s of %s %s, %s left: make room first\n' "$f" "$CAP_USED" "$CAP_LIMIT" "$CAP_UNIT" "$CAP_LEFT"
    else continue; fi
    [ -z "$stage" ] || canon_event "$kind" "$src" "$root" "ticket=$ticket" "cap=$CAP_NAME" "used=$CAP_USED" "limit=$CAP_LIMIT" "unit=$CAP_UNIT" "stage=$stage"
  done
  rm -f "$err"
  return 0
}

# ── Talking to the Cockpit's board (t-5b80: one owner; canon, canon-uninstall.sh, cockpit-launch-lib.sh and pkg-lib.sh all use it) ──
# The Cockpit's board: board_probe sets `port` and `base` in the caller's scope (declare them local) and succeeds when the board answers;
# require_board <exit code> does the same and, when it does not, says so and exits with that code.
# board_curl is curl for the board, which is on 127.0.0.1: never through a proxy named in the environment (http_proxy, ALL_PROXY), which would see
# every request and could answer in the board's place.
board_curl() { curl --noproxy '*' "$@"; }
# in_range <value> <max>: a plain decimal from 1 to max. Digits only, no leading zero (bash reads 08 as a bad octal) and no more digits than max has
# (2^64+1 would wrap to 1 in bash arithmetic); a value that goes into a URL as written is checked with this, never with a bare -le.
in_range() { [[ "$1" =~ ^[1-9][0-9]*$ && ${#1} -le ${#2} && "$1" -le "$2" ]]; }
board_probe() {
  port="${CANON_COCKPIT_PORT:-8899}"   # it goes into a URL: a value like 1@host or 8899/x would reach another host or path
  in_range "$port" 65535 || { echo "canon: CANON_COCKPIT_PORT must be a port number (1 to 65535), got '$port'" >&2; exit 2; }
  base="http://127.0.0.1:$port"; board_curl -s -o /dev/null --max-time 3 "$base/api/version"
}
require_board() { board_probe || { echo "The Cockpit is not running on port $port. Start it with: canon" >&2; exit "$1"; }; }
# v1_get <args...> <url>: GET a v1 route of the board (args go to board_curl). An error status fails (-f). Sets V1_HDR (the response header lines) and V1_BODY (the
# body as sent) for the caller; returns curl's status. v1_daemon_down says whether that answer was marked daemon-down (t-46b9): the board answers
# 200 with an empty list when the Cockpit daemon did not answer, and only this header (X-Cockpit-Daemon: down) tells that from "no sessions".
v1_get() {
  local out
  out="$(board_curl -sfGi --max-time 10 "$@")" || return $?
  V1_HDR="${out%%$'\r\n\r\n'*}"
  # shellcheck disable=SC2034  # read by the callers
  V1_BODY="${out#*$'\r\n\r\n'}"
}
v1_daemon_down() { local h; h="$(printf '%s' "${V1_HDR:-}" | tr 'A-Z' 'a-z')"; [[ "$h" =~ x-cockpit-daemon:[[:space:]]*down ]]; }

# canon_awk_pkey — t-134b: the awk source of pkey(p), ONE definition of "the same folder" for awk programs that compare paths (sprint close-hint; token-spend now uses the Go twin common.PathKey).
# A folder has several spellings on Windows: C:\x and the JSON-escaped C:\\x (native tools, Claude Code transcripts), C:/x (git and native
# programs: Git Bash converts a /c/x argument for a native exe, so canon-go stores it so) and /c/x (Git Bash): all become /c/x. A trailing slash is dropped
# (the root / stays), a run of slashes is one (a UNC prefix keeps its two), a UNC path stays //host/share, a POSIX path is otherwise unchanged. Only the drive letter is lower-cased: Windows paths are
# case-insensitive, but lower-casing a whole path would merge /c/Foo and /c/foo on macOS and Linux. A backslash is always a separator (a POSIX
# folder named a\b reads as a/b). NOT handled: \\?\ and device paths,
# drive-relative C:x, 8.3 names, per-folder case sensitivity; a . or .. segment is left as it is (never resolved: a string cannot know a symlink). A key is
# for comparing, never a path to hand to another program. The contract and its sources: docs/research-path-and-rule-standards.md section 1.5; its corpus:
# tests/fixtures/path-keys.tsv (tests/path-forms.sh). Use: awk "$canon_awk_pkey"'...program...' (the text ends in a newline), or canon_path_key below.
# shellcheck disable=SC2034  # read by the scripts that source this file (tools/sprint)
canon_awk_pkey='function pkey(p,   unc, lead) {
  unc = (p ~ /^\\\\+[^\\]/)
  gsub(/\\+/, "/", p)
  if (unc) p = "/" p
  lead = (p ~ /^\/\/[^\/]/)   # a UNC prefix keeps its two slashes; every other run of slashes is one (Windows collapses them too)
  gsub(/\/+/, "/", p)
  if (lead) p = "/" p
  if (p ~ /^[A-Za-z]:(\/|$)/) p = "/" tolower(substr(p, 1, 1)) substr(p, 3)
  if (p ~ /[^\/]\/+$/) sub(/\/+$/, "", p)   # a trailing slash goes, a bare / or // stays
  return p
}
'

# canon_path_key <path> — t-141a: the key of ONE path for shell code that compares paths (the same text as canon_awk_pkey, so there is no second
# shell definition; the Go twin is common.PathKey, tools/canon-go/internal/common/pathkey.go, checked against the same corpus). A pure function: no filesystem, no environment, no OS test, the same answer on every OS. Compare two keys, never two raw spellings;
# when both folders exist compare file identity first (`[ a -ef b ]`, unverified on Git Bash, t-c8c6) and use the key only as the fallback. Never hand
# a key to another program. An empty path has an empty key: two empty keys are "no path", never "the same folder". A newline is encoded as %0A so
# two paths that differ only by a newline never merge (awk reads a line at a time). No argument is an empty path (safe under `set -u`).
canon_path_key() { local p="${1-}"; printf '%s\n' "${p//$'\n'/%0A}" | LC_ALL=C awk "$canon_awk_pkey"'{ print pkey($0) }'; }

# canon_same_folder <a> <b> — t-c8c6: the contract's two steps in one place. Both exist: file identity (`[ a -ef b ]`, which follows symlinks).
# Otherwise, and also when identity says no: equal canon_path_key keys. That second fallback is on purpose while `-ef` is unverified on Git Bash
# for Windows (a `-ef` that cannot read a C:\ spelling must not refuse the one folder); its cost is that two real POSIX folders whose names differ
# only by a backslash (a/b vs a\b) compare the same. Once t-e88d shows `-ef` works there, identity decides when both exist. An empty path is
# never the same folder as anything.
canon_same_folder() {
  [ -n "${1-}" ] && [ -n "${2-}" ] || return 1
  if [ -e "$1" ] && [ -e "$2" ] && [ "$1" -ef "$2" ]; then return 0; fi
  [ "$(canon_path_key "$1")" = "$(canon_path_key "$2")" ]
}
