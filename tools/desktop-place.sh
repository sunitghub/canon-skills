#!/usr/bin/env bash
# desktop-place.sh — t-e37c: where canon puts its desktop app on this machine, and how it is placed and removed. Source it; run as a program it only answers `is-placed <darwin|windows> <stamp file>` (exit 0/1, t-1773).
# tools/fetch-daemon.sh fetches and verifies the app into the install (tools/canon-desktop/); desktop_place then copies it to where a
# person opens apps, and canon uninstall removes it (desktop_unplace). One owner of the paths; install.ps1 and canon-uninstall.ps1
# spell the Windows ones in PowerShell (the Start-menu shortcut needs it).
#   macOS (arm64): ~/Applications/canon.app (no admin rights; Finder lists it under Applications; user 2026-12-10, as Herdr does)
#   Windows:       %LOCALAPPDATA%\Programs\canon\canon-desktop.exe
# The app never carries canon-go: it starts the installed `canon` from PATH and checks its version (t-84b7).

# desktop_place_dir <darwin|windows>: the folder the app goes in. Returns 1 when it cannot be named (no HOME / LOCALAPPDATA).
desktop_place_dir() {
  case "$1" in
    darwin) [ -n "${HOME:-}" ] || return 1; printf '%s\n' "$HOME/Applications" ;;
    windows)
      local la="${LOCALAPPDATA:-}"; [ -n "$la" ] || return 1
      if command -v cygpath >/dev/null 2>&1; then la="$(cygpath -u "$la")"; fi
      printf '%s\n' "$la/Programs/canon" ;;
    *) return 1 ;;
  esac
}

# desktop_app_path <darwin|windows>: the placed app itself.
desktop_app_path() {
  local d; d="$(desktop_place_dir "$1")" || return 1
  case "$1" in darwin) printf '%s\n' "$d/canon.app" ;; windows) printf '%s\n' "$d/canon-desktop.exe" ;; esac
}

_dp_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else return 1; fi
}

# desktop_place <darwin|windows> <verified file> <sha256 from the manifest> <stamp file>: put the app where a person opens it.
# The file is checked against the sha256 again here, so nothing reaches the Applications or Programs folder unverified; a mismatch
# places nothing. The stamp (in the install, never beside the app) records what was placed, so an unchanged app is not copied
# again. Prints where it placed the app; returns 1 with the reason on stderr.
desktop_place() {
  local os="$1" src="$2" want="$3" stamp="$4" dir dest got tmpd old
  dir="$(desktop_place_dir "$os")" || { echo "canon-desktop: cannot name the folder for the app (no HOME or LOCALAPPDATA); not placed" >&2; return 1; }
  dest="$(desktop_app_path "$os")"
  got="$(_dp_sha256 "$src" 2>/dev/null)" || got=""
  [ "${#want}" = 64 ] && [ "$got" = "$want" ] || { echo "canon-desktop: $(basename "$src") does not match its checksum (got ${got:0:12}..., want ${want:0:12}...); the app was not placed" >&2; return 1; }
  if [ -e "$dest" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$want $dest" ]; then
    # unchanged since it was placed; a Windows exe is a single file, so it is also re-hashed (a changed one is placed again)
    if [ "$os" = darwin ]; then return 0; fi
    if [ -f "$dest" ] && [ "$(_dp_sha256 "$dest" 2>/dev/null)" = "$want" ]; then return 0; fi
  fi
  # a ~/Applications/canon.app that is not canon's (a symlink, or no Contents/MacOS/canon-desktop) is the person's: never replaced
  if [ "$os" = darwin ] && { [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -f "$dest/Contents/MacOS/canon-desktop" ]; }; }; then
    echo "canon-desktop: $dest is not canon's app; it was left as it is and the app was not placed (move it, then run canon update)" >&2; return 1
  fi
  mkdir -p "$dir" || { echo "canon-desktop: could not create $dir; not placed" >&2; return 1; }
  case "$os" in
    darwin)
      tmpd="$(mktemp -d "$dir/.canon-app.XXXXXX")" || { echo "canon-desktop: could not write in $dir; not placed" >&2; return 1; }
      if ! ditto -x -k "$src" "$tmpd" || [ -L "$tmpd/canon.app" ] || [ ! -f "$tmpd/canon.app/Contents/MacOS/canon-desktop" ] || [ -L "$tmpd/canon.app/Contents/MacOS/canon-desktop" ]; then
        rm -rf -- "$tmpd"; echo "canon-desktop: $(basename "$src") does not hold canon.app with Contents/MacOS/canon-desktop; not placed" >&2; return 1
      fi
      # the old copy moves aside first, so a failed move leaves the old app in place
      if [ -e "$dest" ] || [ -L "$dest" ]; then mv -- "$dest" "$tmpd/replaced.app" || { rm -rf -- "$tmpd"; echo "canon-desktop: could not replace $dest; not placed" >&2; return 1; }; fi
      mv -- "$tmpd/canon.app" "$dest" || { [ ! -e "$tmpd/replaced.app" ] || mv -- "$tmpd/replaced.app" "$dest"; rm -rf -- "$tmpd"; echo "canon-desktop: could not move the app into $dir" >&2; return 1; }
      rm -rf -- "$tmpd" ;;
    windows)
      rm -f -- "$dir"/canon-desktop.exe.old-* 2>/dev/null || true   # left by an earlier update while the app ran
      rm -rf -- "$dir/.canon-desktop.exe.new"   # whatever sits at the temp name (a leftover, a folder, a link) goes first: cp never writes through it
      cp -- "$src" "$dir/.canon-desktop.exe.new" || { echo "canon-desktop: could not write in $dir; not placed" >&2; return 1; }
      old=""
      # a running exe cannot be overwritten but can be renamed: the running copy goes aside, the new one takes its name
      if [ -e "$dest" ]; then old="$dest.old-$$"; mv -f -- "$dest" "$old" || { rm -f -- "$dir/.canon-desktop.exe.new"; echo "canon-desktop: could not replace $dest; not placed" >&2; return 1; }; fi
      mv -f -- "$dir/.canon-desktop.exe.new" "$dest" || { [ -z "$old" ] || mv -f -- "$old" "$dest"; echo "canon-desktop: could not move the app into $dir" >&2; return 1; }
      [ -z "$old" ] || rm -f -- "$old" 2>/dev/null || true ;;
    *) return 1 ;;
  esac
  printf '%s %s\n' "$want" "$dest" > "$stamp" 2>/dev/null || true
  echo "canon-desktop: placed $(basename "$dest") in $dir"
}

# desktop_is_placed <darwin|windows> <stamp file>: 0 when the app was placed here (new or unchanged since: both write the stamp) and is
# still there, and CANON_NO_DESKTOP is not 1. The one owner of "is an app placed" for the installers' next-step line (t-d250).
desktop_is_placed() {
  local os="$1" stamp="$2" dest
  [ "${CANON_NO_DESKTOP:-0}" != 1 ] || return 1
  dest="$(desktop_app_path "$os")" || return 1
  [ "$(cut -d' ' -f2- "$stamp" 2>/dev/null)" = "$dest" ] && [ -e "$dest" ]
}

# desktop_running <darwin|windows>: 0 when the canon desktop app is running for this user (its process name, canon-desktop), 1 when not
# or when that cannot be read. canon uninstall refuses while it runs: Windows cannot delete a running exe, and on macOS the app would
# stay open after its bundle is gone.
desktop_running() {
  case "$1" in
    windows) local out; out="$(tasklist.exe //FI "IMAGENAME eq canon-desktop.exe" //NH 2>/dev/null)" || return 1
             [[ "$(printf '%s' "$out" | tr -d '\r' | tr 'A-Z' 'a-z')" == *canon-desktop.exe* ]] ;;
    darwin) pgrep -x -u "$(id -u)" canon-desktop >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# desktop_unplace_darwin: remove ~/Applications/canon.app if it is canon's (its executable is canon-desktop); never follows a symlink,
# never touches anything else in the folder. Prints what it did; returns 1 on a failure.
desktop_unplace_darwin() {
  local dest; dest="$(desktop_app_path darwin)" || return 0
  [ -e "$dest" ] || [ -L "$dest" ] || return 0
  if [ -L "$dest" ] || [ ! -f "$dest/Contents/MacOS/canon-desktop" ]; then echo "  [kept]  $dest (not canon's app)"; return 0; fi
  rm -rf -- "$dest" && echo "  [removed]  $dest" || { echo "  [fail]  could not remove $dest" >&2; return 1; }
}

# Run as a program (t-1773): `desktop-place.sh is-placed <darwin|windows> <stamp file>` exits 0/1 through desktop_is_placed. install.ps1 calls it
# with plain path arguments: Windows PowerShell 5.1 strips the double quotes from an inline `bash -c` script. The stamp path is converted
# with cygpath when there is one (a Windows path in, a Git Bash path out). Sourcing runs none of this and returns 0.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if [[ "${1:-}" == is-placed && $# -eq 3 ]]; then
    dp_stamp="$3"
    if command -v cygpath >/dev/null 2>&1; then dp_stamp="$(cygpath -u "$dp_stamp")" || exit 1; fi
    desktop_is_placed "$2" "$dp_stamp"
    exit $?
  fi
  echo "usage: desktop-place.sh is-placed <darwin|windows> <stamp file>" >&2
  exit 2
fi
