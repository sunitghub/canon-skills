#!/usr/bin/env bash
# t-b2ff: canon, tkt and sprint refuse to run in a folder that is not a project (a system folder or a drive root, each
# with no .git), print why and exit 1, and create nothing. The same corpus runs through the bash table (tools/ticket-root.sh) here and
# through the Go table (internal/common TestNotAProject). Protects the commands every user runs and the board's start (an
# Administrator PowerShell opens in C:\Windows\System32).
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$W/xdg" LC_ALL=C
unset CANON_TICKETS_DIR
HOME_DIR="$W/home"; mkdir -p "$HOME_DIR" "$W/plain" "$W/proj" "$W/tonly/.tickets" "$W/gith" "$HOME_DIR/work"
git -C "$W/proj" init -q; git -C "$W/gith" init -q
source "$ROOT/tools/ticket-root.sh"

why() { ( HOME="$2"; folder_guard_reason "$1" ); }   # <dir> <home>

# The corpus (one line per case): <dir> <home> -> reason or empty. Same kinds as the Go test.
check() { assert_eq "$3" "$(why "$1" "$2")"; }
# t-d0a5: the guard resolves a folder with cd, so a path this machine lacks can never be refused (/private/etc on Linux):
# such a system folder is checked only where it exists, and the ones left out are named at the end.
absent=()
check_dir() { if [[ -d "$1" ]]; then check "$@"; else absent+=("$1"); fi; }
# t-9d04: the rows whose answer does not depend on the machine come from the table the Go test reads too (one answer, bash and Go)
rows=0
while IFS=$'\t' read -r d want note; do
  [[ -z "$d" || "$d" == \#* ]] && continue
  [[ "$want" == - ]] && want=""
  [[ "$(why "$d" "$HOME_DIR")" == "$want" ]] || fail "folder-guard: '$d' ($note): got '$(why "$d" "$HOME_DIR")', want '$want'"
  rows=$((rows + 1))
done < "$ROOT/tests/fixtures/folder-guard.tsv"
[[ "$rows" -ge 22 ]] || fail "folder-guard: only $rows table rows ran (the table has 22)"
check_dir /usr                          "$HOME_DIR" "a system folder"
check_dir /etc                          "$HOME_DIR" "a system folder"
check_dir /var                          "$HOME_DIR" "a system folder"
for d in /System /Applications /Library; do   # macOS folders: only where they exist (the bash check reads the real folder)
  [[ -d "$d" ]] && check "$d" "$HOME_DIR" "a system folder"
done
check_dir /private/etc                  "$HOME_DIR" "a system folder"       # macOS's physical /etc, reached without the /etc alias
check_dir /private/var                  "$HOME_DIR" "a system folder"
check_dir /bin                          "$HOME_DIR" "a system folder"
check_dir /sbin                         "$HOME_DIR" "a system folder"
check_dir /opt                          "$HOME_DIR" "a system folder"
check "$HOME_DIR"                    "$HOME_DIR" ""                       # t-dec4: the home folder is a project like any other
check "$HOME_DIR/work"               "$HOME_DIR" ""
check "$W/plain"                     "$HOME_DIR" ""                       # a plain folder with no git is a supported project
check "$W/proj"                      "$HOME_DIR" ""
check "$W/gith"                      "$W/gith"   ""                       # a dotfiles repository in the home folder is a project
check "$W/tonly"                     "$W/tonly"  ""
check "$W/tonly"                     "$HOME_DIR" ""
check "$W/plain"                     ""          ""

# End to end, in a refused folder (a system folder: /etc, read-only here): each command says why, exits 1 and creates nothing. The home folder is
# NOT refused (t-dec4). Commands that could write run only when not root, under a timeout, so a regression cannot fill or hang a real folder.
REFUSED=/etc; export HOME="$HOME_DIR"
if [[ -d "$REFUSED" && ! -e "$REFUSED/.tickets" ]]; then
  refused() { # <label> <command...>: run in $REFUSED
    local label="$1"; shift
    local out rc=0
    out="$(cd "$REFUSED" && timeout 20 "$@" 2>&1)" || rc=$?
    [[ "$rc" == 1 ]] || fail "folder-guard: $label exited $rc in $REFUSED, want 1: $out"
    [[ "$out" == *"is not a project (a system folder with no git repository)"* ]] || fail "folder-guard: $label gave no reason: $out"
    [[ ! -e "$REFUSED/.tickets" ]] || { rm -f "$REFUSED/.tickets" 2>/dev/null; fail "folder-guard: $label created $REFUSED/.tickets"; }
  }
  refused "tkt ls"        "$TKT" ls
  if [[ "$(id -u)" != 0 ]]; then
    refused "tkt create"    "$TKT" create "x"
    refused "tkt start"     "$TKT" start t-aaaa
    refused "sprint start"  "$SPRINT" start t-aaaa
    refused "canon"         bash "$TOOLS_DIR/canon"
  fi
  # ... but the help and version of each still answer there.
  for c in "$TKT --help" "$SPRINT help" "bash $TOOLS_DIR/canon --help" "bash $TOOLS_DIR/canon version"; do
    (cd "$REFUSED" && $c >/dev/null 2>&1) || fail "folder-guard: '$c' failed in $REFUSED"
  done
  # The subcommands that are not "start the Cockpit" are not blocked there: canon update (run from System32 by a Windows admin), stop, status.
  out="$(cd "$REFUSED" && bash "$TOOLS_DIR/canon" update bogus 2>&1)" && fail "folder-guard: canon update bogus should refuse its own argument"
  [[ "$out" == *"takes no arguments"* && "$out" != *"is not a project"* ]] || fail "folder-guard: canon update was blocked by the folder guard: $out"
  out="$(cd "$REFUSED" && CANON_COCKPIT_PORT=58999 bash "$TOOLS_DIR/canon" stop 2>&1)" || fail "folder-guard: canon stop failed in $REFUSED: $out"
  [[ "$out" != *"is not a project"* ]] || fail "folder-guard: canon stop was blocked by the folder guard: $out"
fi

# The board binary refuses too, before it listens (the launchers all end here).
BOARD="$(build_board "$W/bin")"
out="$(cd "$W/plain" && SPRINT_CHECK_NO_BROWSER=1 SPRINT_CHECK_ROOT=/etc timeout 20 "$BOARD" 8457 2>&1)" && fail "folder-guard: SPRINT_CHECK_ROOT=/etc started the board"
[[ "$out" == *"is not a project (a system folder with no git repository)"*"mkdir -p"* ]] || fail "folder-guard: SPRINT_CHECK_ROOT=/etc gave no reason: $out"

# Allowed folders work as before: a plain folder, a git repository and a folder with only .tickets.
for d in "$W/plain" "$W/proj" "$W/tonly"; do
  (cd "$d" && "$TKT" ls >/dev/null 2>&1) || fail "folder-guard: tkt ls failed in $d"
done
(cd "$W/plain" && "$TKT" create "still works" >/dev/null) || fail "folder-guard: tkt create failed in a plain folder"

# t-5738/t-dec4: the home folder is a project like any other when canon starts IN it, and a folder under home never adopts home's .tickets.
STRAY="$W/stray"; mkdir -p "$STRAY/Documents/app" "$STRAY/repo" "$STRAY/.tickets/t-aaaa"; git -C "$STRAY/repo" init -q
printf -- '---\nid: t-aaaa\nstatus: open\n---\n# old\n' > "$STRAY/.tickets/t-aaaa/ticket.md"
export HOME="$STRAY"
resolves() { # <label> <folder> <want project folder>: the project folder tickets_dir picks from <folder>
  local got; got="$(cd "$2" && bash -c 'source "$1/tools/ticket-root.sh"; tickets_dir' _ "$ROOT")"
  [[ "$(cd "$(dirname "$got")" && pwd -P)" == "$(cd "$3" && pwd -P)" ]] || fail "folder-guard: $1: tickets_dir from $2 gave $got, want a project at $3"
}
resolves "a folder under home"            "$STRAY/Documents/app" "$STRAY/Documents/app"
resolves "a repository under home"        "$STRAY/repo"          "$STRAY/repo"
resolves "the home folder itself"         "$STRAY"               "$STRAY"
(cd "$STRAY/Documents/app" && "$TKT" create "from under home" >/dev/null 2>&1) || fail "folder-guard: tkt create failed under a home folder that has a .tickets"
[[ -n "$(ls "$STRAY/Documents/app/.tickets" 2>/dev/null)" && "$(ls "$STRAY/.tickets")" == "t-aaaa" ]] || fail "folder-guard: the ticket went to home's .tickets instead of the project folder"
# started in home: it works, on home's own .tickets, and sees the ticket that is there
out="$(cd "$STRAY" && "$TKT" ls 2>&1)" || fail "folder-guard: tkt ls failed in the home folder: $out"
[[ "$out" == *"t-aaaa"* && "$out" != *"is not a project"* ]] || fail "folder-guard: the home folder did not use its own .tickets: $out"
(cd "$STRAY" && "$TKT" create "made in home" >/dev/null 2>&1) || fail "folder-guard: tkt create failed in the home folder"
[[ "$(ls "$STRAY/.tickets" | wc -l | tr -d ' ')" == 2 ]] || fail "folder-guard: a ticket made in the home folder did not land in its .tickets"
# started in home, home wins even when a folder ABOVE home has a .tickets of its own (the exception that keeps home a project)
HP="$W/hp"; mkdir -p "$HP/.tickets" "$HP/home/.tickets" "$HP/home/sub"
(export HOME="$HP/home"; resolves "home with a .tickets above it" "$HP/home" "$HP/home"; resolves "a folder under home, a .tickets above home" "$HP/home/sub" "$HP/home/sub")
# started in home with NO .tickets of its own, a .tickets above home is not adopted (home is the project); and a dotfiles .git in home does not take over the folders under it
HQ="$W/hq"; mkdir -p "$HQ/.tickets" "$HQ/home/sub" "$HQ/home/.git"
(export HOME="$HQ/home"; resolves "started in home, a .tickets above and none in home" "$HQ/home" "$HQ/home"; resolves "a folder under a home that is a dotfiles repository" "$HQ/home/sub" "$HQ/home/sub")
# started in home with NO .git and NO .tickets of its own and a .tickets above home: home is the project (nothing above it is adopted). The earlier
# fixtures all gave home a .git or a .tickets, which masked this (t-dec4 evaluator).
HN="$W/hn"; mkdir -p "$HN/.tickets" "$HN/home/sub"
(export HOME="$HN/home"; resolves "started in a bare home, a .tickets above it" "$HN/home" "$HN/home"; resolves "under a bare home, a .tickets above it" "$HN/home/sub" "$HN/home/sub")
# HOME reached through a symlink: a folder under it resolves to itself from either spelling, and the symlinked home is its own project
HL="$W/hl"; mkdir -p "$HL/real/app" "$HL/real/.tickets"; ln -s "$HL/real" "$HL/link"
(export HOME="$HL/link"; resolves "a folder under a symlinked HOME, via the real path" "$HL/real/app" "$HL/real/app"; resolves "a folder under a symlinked HOME, via the link" "$HL/link/app" "$HL/real/app"; resolves "a symlinked HOME itself" "$HL/link" "$HL/real")
# a refused folder's text quotes a HOME with a space in the example
if [[ -d "$REFUSED" ]]; then
  SP="$W/with space"; mkdir -p "$SP"; out="$(cd "$REFUSED" && HOME="$SP" "$TKT" ls 2>&1)" && fail "folder-guard: tkt ls ran in $REFUSED"
  [[ "$out" == *"mkdir -p \"$SP/projects/demo\""* ]] || fail "folder-guard: the example folder is not quoted for a HOME with a space: $out"
  # t-dec4: on Windows (Git Bash under PowerShell) the same refusal shows C:\Windows\System32 and an example command PowerShell accepts; the sentence is the
  # one internal/common's TestNotAProjectMessage pins. cygpath is stubbed (this fixture's home becomes C:\Users\agentops, /etc becomes C:\Windows\System32),
  # uname by CANON_HOST_OS.
  STRAY_P="$(cd "$STRAY" && pwd -P)"; mkdir -p "$W/winbin"
  cat > "$W/winbin/cygpath" <<STUB
#!/usr/bin/env bash
[ "\$1" = -w ] && shift
p="\$1"
case "\$p" in
  /etc|/private/etc) p="C:/Windows/System32" ;;
  "$STRAY_P"*|"$STRAY"*) p="\${p#$STRAY_P}"; p="C:/Users/agentops\${p#$STRAY}" ;;
esac
printf '%s\\n' "\$p" | sed 's#/#\\\\#g'
STUB
  chmod +x "$W/winbin/cygpath"
  out="$(cd "$REFUSED" && PATH="$W/winbin:$PATH" CANON_HOST_OS=MINGW64_NT-10.0 "$TKT" ls 2>&1)" && fail "folder-guard: tkt ls ran in $REFUSED (windows form case)"
  want='tkt: C:\Windows\System32 is not a project (a system folder with no git repository). Make a folder for your work, for example: mkdir "C:\Users\agentops\projects\demo", cd into it, run git init, then run tkt again.'
  assert_eq "$want" "$out"
fi

# the board starts there (this checks only its start guard; its project finder is covered by TestFindProjectRootSkipsAStrayHomeTickets, the daemon's by TestTicketsDirInSkipsAStrayHomeTickets)
out="$(cd "$STRAY/Documents/app" && SPRINT_CHECK_NO_BROWSER=1 timeout 8 "$BOARD" 8458 2>&1 || true)"
[[ "$out" != *"is not a project"* ]] || fail "folder-guard: the board refused a folder under a home that has a stray .tickets: $out"

# Both installers end by saying where to go next, with the home path (a first-time user has no project folder yet)
grep -q 'Next: open a terminal in your project folder (for example %s/projects/demo' "$ROOT/install.sh" || fail "folder-guard: install.sh does not print the next step"
# install.ps1 has two endings: the bootstrap one (irm ... | iex, canon update: the first-run path) and the file one; both must say it
# t-141a: the Projects page offers git init per project, so neither installer tells the user to run it first
grep -qi 'git init' "$ROOT/install.sh" && fail "folder-guard: install.sh still tells the user to git init" || true
ps1_code="$(grep -v '^[[:space:]]*#' "$ROOT/install.ps1")"   # a variable, not a pipe into grep -q: that reader stops early and can SIGPIPE its writer under pipefail
grep -qi 'git init' <<<"$ps1_code" && fail "folder-guard: install.ps1 still tells the user to git init" || true
[[ "$(grep -v '^[[:space:]]*#' "$ROOT/install.ps1" | grep -c 'Next: open a terminal in your project folder (for example \$HOME\\projects\\demo')" == 2 ]] || fail "folder-guard: install.ps1 must print the next step in both its bootstrap and its file ending"
awk '/^[[:space:]]*#/{next} /^if [(][$]Bootstrap[)] [{]/{b=1; f=0} b&&/Next: open a terminal/{f=1} b&&/canon installed successfully/{ok=f} b&&/^  return/{b=0} END{exit !ok}' "$ROOT/install.ps1" || fail "folder-guard: the bootstrap ending of install.ps1 does not print the next step before it returns"

# t-d250: with the desktop app placed, the next step opens the app and keeps the terminal as the second way; the decision is
# desktop-place.sh's own (desktop_is_placed), never an installer's own Test-Path. Protects the install and `canon update` last lines.
grep -q 'Next: open canon from ~/Applications/canon.app, then Add a project' "$ROOT/install.sh" || fail "folder-guard: install.sh lacks the app next step"
[[ "$(grep -c 'desktop_is_placed' "$ROOT/install.sh")" -ge 1 ]] || fail "folder-guard: install.sh must ask desktop_is_placed"
[[ "$(grep -v '^[[:space:]]*#' "$ROOT/install.ps1" | grep -c 'Next: open canon from the Start menu, then Add a project')" == 2 ]] || fail "folder-guard: install.ps1 must print the app next step in both endings"
# t-1773: install.ps1 asks through the entry point with plain path arguments; Windows PowerShell 5.1 strips the double quotes from an inline bash -c script
[[ "$(grep -v '^[[:space:]]*#' "$ROOT/install.ps1" | grep -c 'is-placed windows')" == 1 ]] || fail "folder-guard: install.ps1 must ask desktop-place.sh is-placed windows"
[[ "$(grep -v '^[[:space:]]*#' "$ROOT/install.ps1" | grep -c "bash -c '[^']*\"")" == 0 ]] || fail "folder-guard: install.ps1 passes bash -c a script with a double quote (PowerShell 5.1 strips it)"
grep -q 'is-placed' <(sed -n 2p "$ROOT/tools/desktop-place.sh") || fail "folder-guard: desktop-place.sh's header must name the is-placed entry point"
# the PowerShell run-canon lines show only when no app was placed
awk '/^[[:space:]]*#/{next} /\$placed = Test-CanonDesktopPlaced/{p=1} p&&/This PowerShell window: run canon/{ok=1} p&&/if \(-not \$placed\)/{g=1} END{exit !(ok&&g)}' "$ROOT/install.ps1" || fail "folder-guard: install.ps1's 'run canon' lines must sit under if (-not \$placed)"
dp_tmp="$(mktemp -d)"; dp_stamp="$dp_tmp/placed"; dp_run() { bash "$ROOT/tools/desktop-place.sh" "$@"; }   # the entry point, as install.ps1 runs it
( HOME="$dp_tmp" ; export HOME; mkdir -p "$HOME/Applications/canon.app"; unset CANON_NO_DESKTOP
  ! dp_run is-placed darwin "$dp_stamp" || exit 1                                    # no stamp: not placed
  printf 'abc %s\n' "$HOME/Applications/canon.app" > "$dp_stamp"
  dp_run is-placed darwin "$dp_stamp" || exit 2                                      # stamped and there: placed
  ! CANON_NO_DESKTOP=1 dp_run is-placed darwin "$dp_stamp" || exit 3                 # CANON_NO_DESKTOP=1 keeps the terminal line
  printf 'abc /elsewhere/canon.app\n' > "$dp_stamp"; ! dp_run is-placed darwin "$dp_stamp" || exit 4   # a stamp for another path
  printf 'abc %s\n' "$HOME/Applications/canon.app" > "$dp_stamp"
  rm -rf "$HOME/Applications/canon.app"; ! dp_run is-placed darwin "$dp_stamp" || exit 5   # the app is gone: not placed
  dp_run is-placed darwin >/dev/null 2>&1; [[ $? == 2 ]] || exit 6                   # wrong argument count: usage, 2
  dp_run nope darwin "$dp_stamp" >/dev/null 2>&1; [[ $? == 2 ]] || exit 7            # unknown subcommand: usage, 2
  # sourced under set -e with positional args (fetch-daemon.sh --with-desktop): returns 0, runs no entry point
  dp_out="$(bash -c 'set -euo pipefail; source "$1"; echo sourced' _ "$ROOT/tools/desktop-place.sh" --with-desktop)" || exit 8
  [[ "$dp_out" == sourced ]] || exit 8
  # windows: the stamp arrives in Windows form; only the cygpath conversion finds it
  mkdir -p "$dp_tmp/bin" "$dp_tmp/la/Programs/canon"; : > "$dp_tmp/la/Programs/canon/canon-desktop.exe"
  printf '#!/bin/sh\nprintf "%%s\\n" "$2" | tr "\\\\" "/"\n' > "$dp_tmp/bin/cygpath"; chmod +x "$dp_tmp/bin/cygpath"
  printf 'abc %s\n' "$dp_tmp/la/Programs/canon/canon-desktop.exe" > "$dp_tmp/win placed"
  LOCALAPPDATA="$dp_tmp/la" PATH="$dp_tmp/bin:$PATH" dp_run is-placed windows "${dp_tmp//\//\\}\\win placed" || exit 9
) || fail "folder-guard: the desktop-place.sh is-placed entry point answered wrong (exit $?)"
rm -rf "$dp_tmp"

[[ ${#absent[@]} -eq 0 ]] || echo "folder-guard: not on this machine, so not checked: ${absent[*]}"
echo "folder-guard: ok"
