#!/usr/bin/env bash
# release-daemon-publish (t-9383, t-bdb0): scripts/release-daemon.sh publishes canon-go, the one program holding the board and the daemon
# (every target, release canon-go-<key>), against a fake `gh` that models GitHub releases in a directory. It must create what is missing, add only the
# assets a release lacks, never overwrite one, verify every asset by downloading it back, and write the manifest last, newest
# line last. Real Go cross-builds of tiny stub packages, so the build flags and paths are exercised for real.
set -euo pipefail
export SPRINT_CHECK_NO_BROWSER=1   # no board starts here; tests/no-browser-in-tests.sh matches a board binary spelling
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
command -v go >/dev/null 2>&1 || { echo "release-daemon-publish: go absent: skipped"; exit 0; }
WORK="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg"
ident=(-c user.email=t@example.com -c user.name=test)

# t-bdb0: one program, tools/canon-go/cmd/canon-go. Keys come from tools/src-key.sh (the release key `canon-go`, the stamped `daemon` part
# key). t-b62a retired the headless helper and t-bdb0 the two separate programs: no new release names them.
R="$WORK/repo"; M="$R/tools/canon-go"
mkdir -p "$R/scripts" "$M/cmd/canon-go" "$M/internal/artifact" "$M/internal/board" "$M/internal/daemon" "$M/internal/common" "$M/internal/events" "$M/internal/machine" "$M/internal/term" "$M/internal/settings" "$M/internal/transcript" "$M/internal/walk" "$M/internal/door"
cp "$ROOT/scripts/release-daemon.sh" "$R/scripts/"; cp "$ROOT/tools/src-key.sh" "$R/tools/"; cp "$ROOT/THIRD-PARTY-NOTICES.md" "$R/"; echo 0.3.0 > "$R/VERSION"
LV="$(go env GOVERSION)"   # the local Go: pins equal to it need no download in a hermetic test
printf 'module canon\n\ngo 1.21\n\ntoolchain %s\n' "$LV" > "$M/go.mod"; : > "$M/go.sum"
printf 'package main\n\nvar version, commit, daemonKey string\n\nfunc main() { println(version, commit, daemonKey) }\n' > "$M/cmd/canon-go/main.go"
for d in internal/artifact internal/board internal/daemon internal/common internal/events internal/machine internal/term internal/settings internal/transcript internal/walk internal/door; do printf 'package x\n' > "$M/$d/x.go"; done
# the manifest starts with the older programs' lines (as canon's did): a release drops them (t-e064: each tree carries its own copy)
OLDLINES="$(printf '0123456789ab windows-amd64 %064d\n0123456789ab sprint-check-windows-amd64 %064d\n0123456789ab darwin-arm64 %064d' 1 2 3)"
printf '# header\n%s\n' "$OLDLINES" > "$R/tools/cockpit-daemon.sha256"
# t-e37c: the desktop app ships beside canon-go; desktop/build.sh is a stub writing the two outputs the release packs (bin/ is ignored)
cp "$ROOT/.gitignore" "$R/"; mkdir -p "$R/desktop"
printf 'module canon-desktop\n\ngo 1.27.4\n\nrequire github.com/wailsapp/wails/v3 v3.1.0\n' > "$R/desktop/go.mod"
printf '#!/usr/bin/env bash\nmkdir -p bin/canon.app/Contents/MacOS\nprintf exe > bin/canon-desktop.exe\nprintf app > bin/canon.app/Contents/MacOS/canon-desktop\n' > "$R/desktop/build.sh"
git -C "$R" init -q -b main; git -C "$R" "${ident[@]}" add -A; git -C "$R" "${ident[@]}" commit -qm seed
key() { bash -c 'source "$1/tools/src-key.sh"; canon_src_key "$1" "$2"' _ "$R" "$1" | cut -c1-12; }
k="$(key canon-go)"; dsk="$(key canon-desktop)"; dk="$(bash -c 'source "$1/tools/src-key.sh"; canon_src_key "$1" daemon' _ "$R")"

# The fake gh: releases are directories under $FAKE_GH.
STUBS="$WORK/stubs"; mkdir -p "$STUBS" "$WORK/gh"; export FAKE_GH="$WORK/gh" STUB_LOG="$WORK/gh.log"
cat > "$STUBS/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "$1" = release ] || exit 2; sub="$2"; shift 2
case "$sub" in
  view) tag="$1"; [ -d "$FAKE_GH/$tag" ] || exit 1
        if printf '%s ' "$@" | grep -- '--json' >/dev/null; then ls "$FAKE_GH/$tag"; fi ;;
  create) tag="$1"; shift; mkdir -p "$FAKE_GH/$tag"
          while [ $# -gt 0 ]; do case "$1" in --repo|--target|--title|--notes) shift 2 ;; *) cp "$1" "$FAKE_GH/$tag/"; shift ;; esac; done ;;
  upload) tag="$1"; f="$2"; [ ! -e "$FAKE_GH/$tag/$(basename "$f")" ] || { echo "asset exists" >&2; exit 1; }; cp "$f" "$FAKE_GH/$tag/" ;;
  download) tag="$1"; shift; dir=""; pat=""; while [ $# -gt 0 ]; do case "$1" in --dir) dir="$2"; shift 2 ;; --pattern) pat="$2"; shift 2 ;; *) shift ;; esac; done
            [ -z "${FAKE_GH_SERVE_BAD:-}" ] || { printf 'tampered' > "$dir/$pat"; exit 0; }
            [ -f "$FAKE_GH/$tag/$pat" ] && cp "$FAKE_GH/$tag/$pat" "$dir/" ;;
esac
GH
chmod +x "$STUBS/gh"
# A go shim: records the toolchain and go.mod of each build the script makes. It passes GOTOOLCHAIN through, except with SHIM_FORCE_LOCAL=1, where it
# builds with the local Go whatever was asked (a script that ignored its pin, or an exported GOTOOLCHAIN=local).
REAL_GO="$(command -v go)"; export REAL_GO GO_LOG="$WORK/go.log"
cat > "$STUBS/go" <<'GO'
#!/usr/bin/env bash
[ "${1:-}" = list ] && { echo "github.com/wailsapp/wails/v3 ${STUB_WAILS_VERSIONS:-v3.0.0 v3.1.0}"; exit 0; }   # t-e37c: the newest-stable-Wails check
if [ "${1:-}" = build ] && [ -f go.mod ] && grep -qE '^module canon' go.mod; then echo "GOTOOLCHAIN=${GOTOOLCHAIN:-} $(tr '\n' ' ' < go.mod)" >> "$GO_LOG"; fi
[ -z "${SHIM_FORCE_LOCAL:-}" ] || export GOTOOLCHAIN=local
# SHIM_NOISY_VERSION=1: `go version -m` goes on writing after its first line, as a real module listing does (t-90bc)
if [ -n "${SHIM_NOISY_VERSION:-}" ] && [ "${1:-}" = version ] && [ "${2:-}" = -m ]; then "$REAL_GO" "$@"; sleep 0.3; seq 1 100000; exit; fi
exec "$REAL_GO" "$@"
GO
chmod +x "$STUBS/go"
# clean, unless STUB_CANON_GO_VULN=1 plants a finding in tools/canon-go (t-69d8; tests/fetch-daemon.sh cases 12 and 12b cover the other refusals)
printf '#!/bin/sh\ncase "$PWD" in */tools/canon-go) [ -z "${STUB_CANON_GO_VULN:-}" ] || { echo "Vulnerability #1: GO-2026-0001"; exit 3; } ;; esac\nexit 0\n' > "$STUBS/govulncheck"
printf '#!/bin/sh\nfor a; do last="$a"; done; printf zip > "$last"\n' > "$STUBS/ditto"   # the .app zip, on any test machine
chmod +x "$STUBS/govulncheck" "$STUBS/ditto"
export CANON_RELEASE_HOST=Darwin-arm64 CANON_GOVULNCHECK="$STUBS/govulncheck"
run() { : > "$STUB_LOG"; : > "$GO_LOG"; set +e; out="$(cd "$R" && PATH="$STUBS:$PATH" bash scripts/release-daemon.sh 2>&1)"; rc=$?; set -e; }
assets() { ls "$FAKE_GH/$1" 2>/dev/null | LC_ALL=C sort | tr '\n' ' '; }

T5="darwin-amd64 darwin-arm64 linux-amd64 linux-arm64 windows-amd64"
# 0. --help prints the usage and an unknown argument is refused: neither builds, calls gh or touches the manifest (prod path: the
# maintainer's release step; `--help` once published a release because any argument but --dry-run meant "publish").
man0="$(cksum < "$R/tools/cockpit-daemon.sha256")"
for a in --help -h --dryrun; do
  : > "$STUB_LOG"; : > "$GO_LOG"; set +e; out="$(cd "$R" && PATH="$STUBS:$PATH" bash scripts/release-daemon.sh "$a" 2>&1)"; rc=$?; set -e
  case "$a" in --dryrun) [ "$rc" -eq 2 ] || fail "release-daemon $a: exit $rc, want 2 (refused): $out" ;; *) [ "$rc" -eq 0 ] || fail "release-daemon $a: exit $rc, want 0: $out" ;; esac
  assert_contains "$out" "usage: scripts/release-daemon.sh"
  [ ! -s "$STUB_LOG" ] && [ ! -s "$GO_LOG" ] || fail "release-daemon $a: ran gh or go: $(cat "$STUB_LOG" "$GO_LOG")"
  [ -z "$(ls -A "$FAKE_GH")" ] || fail "release-daemon $a: created a release: $(ls "$FAKE_GH")"
  [ "$(cksum < "$R/tools/cockpit-daemon.sha256")" = "$man0" ] || fail "release-daemon $a: changed the manifest"
done

# 0b. t-69d8: a real run (no --dry-run) with a vulnerability reachable from tools/canon-go publishes nothing: no build, no gh call, no manifest line
STUB_CANON_GO_VULN=1 run; [[ "$rc" == 1 ]] || fail "a vulnerable tools/canon-go must stop the release ($rc): $out"
assert_contains "$out" "govulncheck finds a vulnerability reachable from tools/canon-go on darwin (GO-2026-0001)"
[[ ! -s "$STUB_LOG" && ! -s "$GO_LOG" ]] || fail "a refused release ran gh or go build: $(cat "$STUB_LOG" "$GO_LOG")"
[[ -z "$(ls -A "$FAKE_GH")" && "$(cksum < "$R/tools/cockpit-daemon.sha256")" == "$man0" ]] || fail "a refused release left something behind"

# 1. a first release creates one release with the five assets, verifies them, and writes the header plus this key's lines only (t-e064)
run; [[ "$rc" == 0 ]] || fail "first publish failed ($rc): $out"
assert_eq "THIRD-PARTY-NOTICES.md canon-go-darwin-amd64 canon-go-darwin-arm64 canon-go-linux-amd64 canon-go-linux-arm64 canon-go-windows-amd64.exe " "$(assets "canon-go-$k")"
assert_eq "$(printf 'canon-desktop-%s\ncanon-go-%s' "$dsk" "$k")" "$(ls "$FAKE_GH")"   # t-b62a, t-bdb0: no other release; t-e37c: the desktop app's
assert_eq "THIRD-PARTY-NOTICES.md canon-desktop-darwin-arm64.zip canon-desktop-windows-amd64.exe " "$(assets "canon-desktop-$dsk")"
m="$R/tools/cockpit-daemon.sha256"
assert_eq 7 "$(grep -vc '^#' "$m")"; assert_eq '# header' "$(grep '^#' "$m")"   # t-e064: the header stays, the older keys' lines go
! grep -qF '0123456789ab' "$m" || fail "a release must drop the older keys' lines (t-e064): $(cat "$m")"
for t in $T5; do grep -q "^$k canon-go-$t [0-9a-f]\{64\}\$" "$m" || fail "manifest lacks the line for canon-go-$t"; done
want="$(shasum -a 256 "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe" | awk '{print $1}')"; grep -q "^$k canon-go-windows-amd64 $want\$" "$m" || fail "the manifest hash is not the published asset's hash"
for a in windows-amd64:canon-desktop-windows-amd64.exe darwin-arm64:canon-desktop-darwin-arm64.zip; do   # t-e37c: the desktop lines carry the published assets' hashes
  want="$(shasum -a 256 "$FAKE_GH/canon-desktop-$dsk/${a#*:}" | awk '{print $1}')"; grep -q "^$dsk canon-desktop-${a%%:*} $want\$" "$m" || fail "no manifest line for canon-desktop-${a%%:*} with the published hash: $(cat "$m")"
done
# each Unix asset is built for its own target (a wrong GOOS/GOARCH would publish another platform's binary under this name) and carries
# the commit stamp (fetch-daemon's VERSION_CHECK reads it; no stamp = a re-download at every start) and the daemon key (the board's stale check)
host="$(uname -s | tr 'A-Z' 'a-z')-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
assert_contains "$(file -b "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe")" "PE32+ executable"   # not the loop's last Unix target
grep -qaF "${k:0:8}" "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe" || fail "canon-go-windows-amd64.exe lacks its commit stamp ${k:0:8}"   # cannot run it here
grep -qaF "$dk" "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe" || fail "canon-go-windows-amd64.exe lacks its daemon key"
# each pair is a regex: file 5.45 (Linux) prints "Mach-O 64-bit arm64 executable", macOS's file "Mach-O 64-bit executable arm64"
for pair in "darwin-arm64:Mach-O 64-bit (executable arm64|arm64 executable)" "darwin-amd64:Mach-O 64-bit (executable x86_64|x86_64 executable)" "linux-amd64:ELF 64-bit LSB executable, x86-64" "linux-arm64:ELF 64-bit LSB executable, ARM aarch64"; do
  desc="$(file -b "$FAKE_GH/canon-go-$k/canon-go-${pair%%:*}")"
  [[ "$desc" =~ ${pair#*:} ]] || fail "canon-go-${pair%%:*}: expected /${pair#*:}/; got: $desc"
done
if [[ -f "$FAKE_GH/canon-go-$k/canon-go-$host" ]]; then
  ran="$("$FAKE_GH/canon-go-$k/canon-go-$host" 2>&1)"; assert_contains "$ran" "${k:0:8}"; assert_contains "$ran" "$dk"
fi
# the five module builds each set GOTOOLCHAIN to the module's toolchain line (not the installed Go: t-7efe), and nothing else is built
assert_eq 5 "$(grep -c '^GOTOOLCHAIN=' "$GO_LOG")"
[[ "$(grep -c "^GOTOOLCHAIN=$LV module canon  go 1.21  toolchain $LV " "$GO_LOG")" == 5 ]] || fail "the five module builds must each set GOTOOLCHAIN to go.mod's toolchain line: $(cat "$GO_LOG")"
# 1b. t-0859: the bytes do not depend on VERSION (the stub prints `version`, so a build that still stamped it would differ):
# two dry runs of the same source with different VERSION files print the same hash for every target
dry() { (cd "$R" && PATH="$STUBS:$PATH" bash scripts/release-daemon.sh --dry-run 2>&1 | grep -v '^release-daemon:'); }
d1="$(dry)"; echo 9.9.9 > "$R/VERSION"; d2="$(dry)"; echo 0.3.0 > "$R/VERSION"
assert_eq 7 "$(printf '%s\n' "$d1" | grep -c .)"; assert_eq "$d1" "$d2"
# 2. the same source again: nothing is uploaded or created, the manifest is the same set of lines
before="$(sort "$m")"; run; [[ "$rc" == 0 ]] || fail "second publish failed: $out"
! grep -qE ' (create|upload) ' "$STUB_LOG" || fail "a second run created or uploaded something: $(cat "$STUB_LOG")"
assert_eq "$before" "$(sort "$m")"
# 2b. t-90bc: the pin check reads only the first line of `go version -m`; a Go still writing after it (SIGPIPE under pipefail) is not an unpinned build
SHIM_NOISY_VERSION=1 run; [[ "$rc" == 0 ]] || fail "a go that keeps writing after its first version line failed the pin check ($rc): $out"
# 3. a release that lacks one asset (the real case: 0e2fd866 shipped without its Windows exe) gets only that asset
rm "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe"; printf '# header\n' > "$m"
run; [[ "$rc" == 0 ]] || fail "adding a missing asset failed: $out"
assert_eq 1 "$(grep -c 'release upload' "$STUB_LOG")"; grep -q "release upload canon-go-$k .*canon-go-windows-amd64.exe" "$STUB_LOG" || fail "the wrong asset was uploaded: $(cat "$STUB_LOG")"
# 4. a published asset is never overwritten, and an EXISTING release no longer blocks the manifest when today's build differs
# (t-7f09: an asset built by an earlier run, or before t-0859): the manifest records the published asset, with a warning
printf 'someone else built this' > "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe"; printf '# header\n' > "$m"
run; [[ "$rc" == 0 ]] || fail "a differing asset in an existing release must not stop the run (rc=$rc): $out"
assert_contains "$out" "warning: canon-go-windows-amd64.exe on canon-go-$k (an existing release) differs from this build"
pub="$(shasum -a 256 "$FAKE_GH/canon-go-$k/canon-go-windows-amd64.exe" | awk '{print $1}')"
grep -q "^$k canon-go-windows-amd64 $pub\$" "$m" || fail "the manifest must record the published asset's hash: $(cat "$m")"
assert_eq 7 "$(grep -vc '^#' "$m")"
! grep -q 'release upload .*canon-go-windows-amd64.exe' "$STUB_LOG" || fail "an existing asset was overwritten"
# 4b. ...but a manifest line that names another hash for that key and target is the authority: the run stops, the manifest is unchanged
printf '# header\n%s canon-go-windows-amd64 %064d\n' "$k" 0 > "$m"; before="$(cat "$m")"
run; [[ "$rc" == 1 ]] || fail "a published asset that contradicts the manifest must stop the run (rc=$rc): $out"
assert_contains "$out" "but tools/cockpit-daemon.sha256 records"; assert_eq "$before" "$(cat "$m")"
printf '# header\n%s\n' "$OLDLINES" > "$m"
# 5. a download that does not match what was built stops the run before the manifest is touched
rm -rf "${FAKE_GH:?}"/*; export FAKE_GH_SERVE_BAD=1; run; unset FAKE_GH_SERVE_BAD
[[ "$rc" == 1 ]] || fail "a tampered download must stop the run: $out"; assert_eq "$(printf '# header\n%s' "$OLDLINES")" "$(cat "$m")"
# 6. a re-release with new source leaves only the new key's lines (t-e064: the previous key's tree carries its own copy)
rm -rf "${FAKE_GH:?}"/*; run; [[ "$rc" == 0 ]] || fail "publishing to an empty release store failed ($rc): $out"
echo "// v2" >> "$M/internal/board/x.go"; git -C "$R" "${ident[@]}" commit -qam "board v2"
k2="$(key canon-go)"; run; [[ "$rc" == 0 ]] || fail "re-release failed: $out"
[[ "$k2" != "$k" ]] || fail "a board change must re-key canon-go"
# t-bdb0: a board-only change is a new canon-go release, but it stamps the SAME daemon key, so a running daemon is not flagged stale
assert_eq "$dk" "$(bash -c 'source "$1/tools/src-key.sh"; canon_src_key "$1" daemon' _ "$R")"
grep -qaF "$dk" "$FAKE_GH/canon-go-$k2/canon-go-windows-amd64.exe" || fail "a board-only release changed the stamped daemon key"
assert_eq "$k2 canon-go-windows-amd64" "$(grep ' canon-go-windows-amd64 ' "$m" | tail -1 | awk '{print $1" "$2}')"
assert_eq 1 "$(grep -c ' canon-go-windows-amd64 ' "$m")"   # t-e064: only the new key's line
! grep -q "^$k " "$m" || fail "a re-release must drop the previous key's lines (t-e064): $(cat "$m")"
# 7. dirty source is refused, as before
echo "// dirty" >> "$M/internal/board/x.go"; run; [[ "$rc" == 1 ]] || fail "a dirty source must stop the release (rc=$rc): $out"; assert_contains "$out" "uncommitted changes"
# 8. every go build in the release script carries -trimpath (without it the bytes depend on the checkout path; tests/build-zip-go-package.sh guards the stamping, this guards the flag)
builds="$(grep -c 'go build' "$ROOT/scripts/release-daemon.sh")"; trim="$(grep 'go build' "$ROOT/scripts/release-daemon.sh" | grep -c -- '-trimpath')"
[[ "$builds" -ge 1 && "$builds" == "$trim" ]] || fail "release-daemon.sh: $builds go build lines, $trim with -trimpath"
# 9. a malformed toolchain line in the module's go.mod stops the run before anything is published or written; raising the pin
# re-keys canon-go and both part keys (go.mod is in each), so a fixed build is a new release
git -C "$R" "${ident[@]}" checkout -q -- tools/canon-go; rm -rf "${FAKE_GH:?}"/*; printf '# header\n' > "$m"
cp "$M/go.mod" "$WORK/pin.go.mod"
for bad in "1.27.2" "go1.27"; do
  printf 'module canon\n\ngo 1.21\n\ntoolchain %s\n' "$bad" > "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "pin: '$bad'"
  run; [[ "$rc" == 1 ]] || fail "toolchain '$bad' must stop the run (rc=$rc): $out"
  assert_eq "# header" "$(cat "$m")"; ! grep -qE ' (create|upload) ' "$STUB_LOG" || fail "toolchain '$bad': something was published"
  assert_contains "$out" "toolchain goX.Y.Z"
done
cp "$WORK/pin.go.mod" "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "pin back"
k1="$(key canon-go)"; k1d="$(key daemon)"
printf 'module canon\n\ngo 1.21\n\ntoolchain go1.21.6\n' > "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "pin raised"
[[ "$k1" != "$(key canon-go)" && "$k1d" != "$(key daemon)" ]] || fail "raising the pin must change the release key and the daemon key (a new release)"
cp "$WORK/pin.go.mod" "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "pin back again"
# 9c. the module (canon-go): a go.mod without a toolchain line is refused, and so is a binary built with other than that toolchain
cp "$M/go.mod" "$WORK/d.go.mod"; printf 'module canon\n\ngo 1.21\n' > "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "module without toolchain"
run; [[ "$rc" == 1 ]] || fail "a module go.mod with no toolchain line must stop the run (rc=$rc): $out"; assert_contains "$out" "toolchain goX.Y.Z"
printf 'module canon\n\ngo 1.21\n\ntoolchain go1.21.5\n' > "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "module toolchain 1.21.5"
SHIM_FORCE_LOCAL=1 run; [[ "$rc" == 1 ]] || fail "a daemon not built with its toolchain must stop the run (rc=$rc): $out"; assert_contains "$out" "not the pinned go1.21.5"; assert_eq "# header" "$(cat "$m")"
cp "$WORK/d.go.mod" "$M/go.mod"; git -C "$R" "${ident[@]}" commit -qam "module toolchain back"
# 10. the real tree pins one Go: tools/canon-go/go.mod has a toolchain line
dv="$(awk '/^toolchain /{print $2}' "$ROOT/tools/canon-go/go.mod")"; [[ "$dv" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "tools/canon-go/go.mod has no toolchain line ('$dv')"
echo "release-daemon-publish: ok (creates, adds only missing assets, never overwrites, verifies by download, manifest last and newest-last; bytes free of VERSION; existing releases recorded as published)"
