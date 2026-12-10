#!/usr/bin/env bash
# desktop-build (t-e37c): desktop/build.sh runs the wails3 tool at the Wails version desktop/go.mod pins, so raising the pin (which the
# release requires: scripts/release-daemon.sh refuses a pin older than the newest stable Wails) moves the tool with it.
# Prod path: scripts/release-daemon.sh builds the Windows exe and the macOS app with desktop/build.sh. A stub `go` records each call.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
WORK="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$WORK/xdg"
R="$WORK/repo"; D="$R/desktop"; mkdir -p "$D/build/windows" "$WORK/stubs"
cp "$ROOT/desktop/build.sh" "$D/"; echo 0.9.0 > "$R/VERSION"; : > "$D/build/windows/icon.ico"; : > "$D/build/windows/canon.exe.manifest"
cat > "$WORK/stubs/go" <<'EOF'
#!/bin/sh
echo "$*" >> "$GO_CALLS"
out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done
[ -z "$out" ] || : > "$out"
EOF
chmod +x "$WORK/stubs/go"; export GO_CALLS="$WORK/go.calls"
pin() { printf 'module canon-desktop\n\ngo 1.27.4\n\ntoolchain go1.27.5\n\nrequire github.com/wailsapp/wails/v3 %s\n' "$1" > "$D/go.mod"; }
pin v3.9.9
git -C "$R" init -q -b main; git -C "$R" -c user.email=t@example.com -c user.name=test add -A; git -C "$R" -c user.email=t@example.com -c user.name=test commit -qm seed
build() { : > "$GO_CALLS"; set +e; out="$(cd "$D" && PATH="$WORK/stubs:$PATH" bash build.sh windows 2>&1)"; rc=$?; set -e; }

build; [[ "$rc" == 0 ]] || fail "build.sh windows failed ($rc): $out"
assert_contains "$(cat "$GO_CALLS")" "run github.com/wailsapp/wails/v3/cmd/wails3@v3.9.9 generate syso"
! grep -q 'wails3@v3.1.0' "$GO_CALLS" || fail "build.sh still runs a hard-coded wails3 version: $(cat "$GO_CALLS")"
# a pin that is not a release (or no pin) stops the build before anything runs
pin v3.2.0-nightly.20261205; build
[[ "$rc" == 1 ]] || fail "a prerelease pin must stop build.sh ($rc): $out"; assert_contains "$out" "does not pin github.com/wailsapp/wails/v3 to a release"
[[ ! -s "$GO_CALLS" ]] || fail "build.sh ran go before refusing: $(cat "$GO_CALLS")"
echo "desktop-build: ok (wails3 follows go.mod's pin; a prerelease or missing pin refuses)"
