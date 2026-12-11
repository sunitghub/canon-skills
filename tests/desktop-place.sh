#!/usr/bin/env bash
# desktop-place (t-e37c): tools/desktop-place.sh puts the verified desktop app where a person opens it and takes it away again.
# Prod paths: tools/fetch-daemon.sh --with-desktop (install.sh's canon update, install.ps1, canon update, a package install) places it;
# canon uninstall (tools/canon-uninstall.sh) removes it. Hermetic: HOME and LOCALAPPDATA are temp folders; nothing real is touched.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
WORK="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" LOCALAPPDATA="$WORK/localappdata" TMPDIR="$WORK/tmp" XDG_CONFIG_HOME="$WORK/xdg"
mkdir -p "$HOME" "$TMPDIR"
# shellcheck source=tools/desktop-place.sh
source "$ROOT/tools/desktop-place.sh"
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }

# ── Windows: the exe goes to %LOCALAPPDATA%\Programs\canon (spelt with / here: no cygpath off Windows) ──
printf 'exe v1' > "$WORK/v1.exe"; printf 'exe v2' > "$WORK/v2.exe"
dest="$LOCALAPPDATA/Programs/canon/canon-desktop.exe"; st="$WORK/placed-win"
out="$(desktop_place windows "$WORK/v1.exe" "$(sha "$WORK/v1.exe")" "$st")"
assert_contains "$out" "placed canon-desktop.exe in $LOCALAPPDATA/Programs/canon"
assert_eq "exe v1" "$(cat "$dest")"
out="$(desktop_place windows "$WORK/v1.exe" "$(sha "$WORK/v1.exe")" "$st")"
assert_eq "" "$out"   # the stamp names this file at this place: nothing is copied again
out="$(desktop_place windows "$WORK/v2.exe" "$(sha "$WORK/v2.exe")" "$st")"   # an update replaces it; no copy is left aside
assert_eq "exe v2" "$(cat "$dest")"
for f in "$LOCALAPPDATA/Programs/canon"/* "$LOCALAPPDATA/Programs/canon"/.[!.]*; do [ -e "$f" ] || continue; [ "$(basename "$f")" = canon-desktop.exe ] || fail "an update left $(basename "$f") beside the exe"; done
# a file that does not match its manifest line is never placed, and the placed app stays as it was
set +e; out="$(desktop_place windows "$WORK/v1.exe" "$(sha "$WORK/v2.exe")" "$WORK/placed-win2" 2>&1)"; rc=$?; set -e
[ "$rc" = 1 ] || fail "a checksum mismatch must return 1, got $rc"
assert_contains "$out" "does not match its checksum"
assert_eq "exe v2" "$(cat "$dest")"

# break-it (t-e37c close): whatever sits at the temp name never redirects the copy (a link outside, a folder), and a placed exe that
# was changed is placed again rather than skipped
mkdir -p "$WORK/outside"; echo ORIGINAL > "$WORK/outside/victim.txt"; d="$LOCALAPPDATA/Programs/canon"
ln -s "$WORK/outside/victim.txt" "$d/.canon-desktop.exe.new"
desktop_place windows "$WORK/v1.exe" "$(sha "$WORK/v1.exe")" "$WORK/placed-win3" >/dev/null
assert_eq ORIGINAL "$(cat "$WORK/outside/victim.txt")"; [ -f "$dest" ] && [ ! -L "$dest" ] || fail "the placed exe is not a plain file after a link sat at the temp name"
mkdir -p "$d/.canon-desktop.exe.new/sub"
desktop_place windows "$WORK/v2.exe" "$(sha "$WORK/v2.exe")" "$WORK/placed-win4" >/dev/null
[ -f "$dest" ] || fail "a folder at the temp name became the placed exe"; assert_eq "exe v2" "$(cat "$dest")"
echo TAMPERED > "$dest"; out="$(desktop_place windows "$WORK/v2.exe" "$(sha "$WORK/v2.exe")" "$WORK/placed-win4")"
assert_contains "$out" "placed canon-desktop.exe"; assert_eq "exe v2" "$(cat "$dest")"

# ── macOS: canon.app goes to ~/Applications (created when missing), unpacked from the verified zip ──
if ! command -v ditto >/dev/null 2>&1; then echo "desktop-place: ditto absent (not macOS): the macOS cases are skipped"; echo "desktop-place: ok"; exit 0; fi
mkapp() { # <dir> <marker>: a zip holding canon.app with the executable canon-desktop
  mkdir -p "$1/canon.app/Contents/MacOS"; printf '%s' "$2" > "$1/canon.app/Contents/MacOS/canon-desktop"
  (cd "$1" && ditto -c -k --keepParent canon.app "$1.zip")
}
mkapp "$WORK/a1" "app v1"; mkapp "$WORK/a2" "app v2"
app="$HOME/Applications/canon.app"; st="$WORK/placed-mac"
[ ! -e "$HOME/Applications" ] || fail "the fixture HOME must start without Applications"
out="$(desktop_place darwin "$WORK/a1.zip" "$(sha "$WORK/a1.zip")" "$st")"
assert_contains "$out" "placed canon.app in $HOME/Applications"
assert_eq "app v1" "$(cat "$app/Contents/MacOS/canon-desktop")"
printf 'mine' > "$HOME/Applications/Other.txt"   # the person's own file beside it
out="$(desktop_place darwin "$WORK/a2.zip" "$(sha "$WORK/a2.zip")" "$st")"
assert_eq "app v2" "$(cat "$app/Contents/MacOS/canon-desktop")"
for f in "$HOME/Applications"/.canon-app.*; do [ ! -e "$f" ] || fail "an update left its temp folder $f in ~/Applications"; done
# break-it: a canon.app that is not canon's (no Contents/MacOS/canon-desktop, or a link) is the person's: never replaced or deleted;
# and a release zip without canon's executable is not placed
mkdir -p "$WORK/home3/Applications/canon.app/Contents/MacOS"; echo theirs > "$WORK/home3/Applications/canon.app/Contents/MacOS/OtherCanon"
set +e; out="$(HOME="$WORK/home3" desktop_place darwin "$WORK/a2.zip" "$(sha "$WORK/a2.zip")" "$WORK/placed-mac3" 2>&1)"; rc=$?; set -e
[ "$rc" = 1 ] || fail "replacing someone else's canon.app must refuse, got $rc: $out"; assert_contains "$out" "is not canon's app; it was left as it is"
assert_eq theirs "$(cat "$WORK/home3/Applications/canon.app/Contents/MacOS/OtherCanon")"
mkdir -p "$WORK/bad/canon.app/Contents/MacOS"; echo x > "$WORK/bad/canon.app/Contents/MacOS/Other"; (cd "$WORK/bad" && ditto -c -k --keepParent canon.app "$WORK/bad.zip")
mkdir -p "$WORK/home4"; set +e; out="$(HOME="$WORK/home4" desktop_place darwin "$WORK/bad.zip" "$(sha "$WORK/bad.zip")" "$WORK/placed-mac4" 2>&1)"; rc=$?; set -e
[ "$rc" = 1 ] && [ ! -e "$WORK/home4/Applications/canon.app" ] || fail "a zip without canon's executable was placed ($rc): $out"
# a mismatch places nothing: a fresh HOME stays without the app
mkdir -p "$WORK/home2"
set +e; out="$(HOME="$WORK/home2" desktop_place darwin "$WORK/a1.zip" "$(sha "$WORK/a2.zip")" "$WORK/placed-mac2" 2>&1)"; rc=$?; set -e
[ "$rc" = 1 ] || fail "a checksum mismatch must return 1, got $rc"
[ ! -e "$WORK/home2/Applications/canon.app" ] || fail "a checksum mismatch placed the app"

# ── uninstall: canon's own app goes, the person's file stays; a canon.app that is not canon's is kept ──
out="$(desktop_unplace_darwin)"
assert_contains "$out" "[removed]  $app"
[ ! -e "$app" ] || fail "uninstall left $app"
assert_eq "mine" "$(cat "$HOME/Applications/Other.txt")"
mkdir -p "$app/Contents/MacOS"; printf 'x' > "$app/Contents/MacOS/SomeoneElse"
out="$(desktop_unplace_darwin)"
assert_contains "$out" "[kept]  $app (not canon's app)"
[ -d "$app" ] || fail "uninstall removed a canon.app that is not canon's"
echo "desktop-place: ok"
