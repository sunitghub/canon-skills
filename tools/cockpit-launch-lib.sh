#!/usr/bin/env bash
# cockpit-launch-lib.sh — shared launcher helpers for `sprint-check` and
# `canon` (t-4700). Source, don't execute: `source
# "$SCRIPT_DIR/cockpit-launch-lib.sh"`.
#
# t-55c1: nothing here may require Python. On Windows canon may assume only Git for Windows, so the
# port check, browser open and project registration are bash/coreutils/curl only. t-15d8: the server
# is the Go board on every OS (board_bin).

# shellcheck source=tools/platform-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/platform-lib.sh"

_port_in_use() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"$port" -sTCP:LISTEN -t >/dev/null 2>&1
  elif command -v ss >/dev/null 2>&1; then
    local listeners; listeners="$(ss -ltn 2>/dev/null)" || listeners=""   # captured first: grep -q exiting early SIGPIPEs a long ss listing under pipefail
    grep -q ":${port}[^0-9]" <<<"$listeners"
  else
    # Git Bash has neither lsof nor ss. Bash's own /dev/tcp connects only if something is listening.
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null
  fi
}

open_browser() {
  local url="$1"
  # t-2453: the desktop app runs canon and shows the Cockpit in its own window, so it asks for no browser.
  if [[ "${CANON_NO_BROWSER:-}" == 1 ]]; then
    echo "Cockpit: $url"
    return 0
  fi
  if command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" &
  elif command -v wslview >/dev/null 2>&1; then
    wslview "$url" &
  elif [[ -f /proc/version ]] && grep -qi microsoft /proc/version 2>/dev/null; then
    powershell.exe /c "start '$url'" &
  elif _is_windows; then
    MSYS_NO_PATHCONV=1 cmd.exe /c start "" "$url" >/dev/null 2>&1 &
  elif command -v open >/dev/null 2>&1; then
    open "$url"
  else
    echo "Open in your browser: $url" >&2
  fi
}

# start_cockpit_server <port> — background the Go board (t-15d8: every OS, no Python); sets SERVER_PID. The caller opens the browser.
# The binary is fetched, not committed (t-9383): on Windows only when missing and never built; on macOS/Linux at every start, which
# is a stamp check when current and builds an unreleased board or daemon change from source where Go is installed. SPRINT_CHECK_BIN
# skips the fetch.
start_cockpit_server() {
  local port="$1" dir bin
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  bin="$(board_bin)"
  if [[ -z "${SPRINT_CHECK_BIN:-}" ]]; then
    if _is_windows; then
      [[ -f "$bin" ]] || CANON_FETCH_NO_BUILD=1 bash "$dir/fetch-daemon.sh" --quiet >&2 || true
    else
      bash "$dir/fetch-daemon.sh" --quiet >&2 || true
    fi
  fi
  if [[ ! -f "$bin" ]]; then
    echo "Error: no board server at $bin — run canon update (or the installer again) to fetch it." >&2
    return 1
  fi
  SPRINT_CHECK_NO_BROWSER=1 "$bin" board "$port" &   # t-bdb0: the mode word, so canon stop knows the board by it
  # shellcheck disable=SC2034  # read by the sourcing launcher
  SERVER_PID=$!
}

# wait_for_board <port> <server_pid> — block until the board answers /api/version (the probe
# board_up and canon status use). Returns 0 when it answers, 1 if the server process exited first,
# 2 if nothing answered within CANON_BOARD_WAIT_SECS (default 10). A fixed sleep guessed the start time
# and left Safari on "can't connect" after a cold start (t-302d).
_board_wait_secs() {   # CANON_BOARD_WAIT_SECS if a positive integer, else 10; never feed the raw env value to bash arithmetic
  local s="${CANON_BOARD_WAIT_SECS:-10}"
  if [[ "$s" =~ ^[0-9]+$ && "$s" -gt 0 ]]; then echo "$s"; else echo 10; fi
}

wait_for_board() {
  local port="$1" pid="$2" tries i
  tries=$(( $(_board_wait_secs) * 10 ))
  for ((i = 0; i < tries; i++)); do
    kill -0 "$pid" 2>/dev/null || return 1
    if command -v curl >/dev/null 2>&1; then
      board_curl -s -f -o /dev/null --max-time 1 "http://127.0.0.1:$port/api/version" && return 0
    else
      _port_in_use "$port" && return 0
    fi
    sleep 0.1
  done
  return 2
}

# JSON string escaping for a filesystem path (backslash and double quote; paths carry no control chars).
_json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

# cockpit_register_project <cockpit_port> <abs_path> -> prints registry id on
# stdout, or nothing on failure (caller falls back to the bare /cockpit URL).
# Idempotent: an already-registered path is looked up rather than re-added.
# Parses the board's own JSON (`"key":"v"`, or with a space after the colon) with sed/awk, no Python.
cockpit_register_project() {
  local port="$1" path="$2"
  command -v curl >/dev/null 2>&1 || return 1
  local base="http://127.0.0.1:$port" esc resp id
  esc="$(_json_escape "$path")"
  resp="$(board_curl -s -X POST "$base/api/projects" \
    -H 'Content-Type: application/json' -H "Origin: $base" \
    -d "{\"path\": \"$esc\"}" 2>/dev/null)" || return 1
  if printf '%s' "$resp" | grep -q '"ok": *true'; then
    id="$(printf '%s' "$resp" | sed -n 's/.*"project": *{[^}]*"id": *"\([^"]*\)".*/\1/p' | head -1)"
    if [[ -n "$id" ]]; then
      echo "$id"
      return 0
    fi
  fi
  # Already registered — look it up by resolved path instead of reimplementing
  # the registry's path-hash id locally: one object per record, match its exact "path".
  board_curl -s "$base/api/projects" -H "Origin: $base" 2>/dev/null | tr '\n' ' ' |
    WANT="\"$esc\"" awk 'BEGIN { RS = "}"; want = ENVIRON["WANT"] } {   # ENVIRON: -v would unescape \"
      if (match($0, /"path": *"([^"\\]|\\.)*"/)) {
        p = substr($0, RSTART, RLENGTH); sub(/^"path": */, "", p)
        if (p == want && match($0, /"id": *"[^"]*"/)) {
          i = substr($0, RSTART, RLENGTH); sub(/^"id": *"/, "", i); sub(/"$/, "", i); print i; exit
        }
      }
    }'
}
