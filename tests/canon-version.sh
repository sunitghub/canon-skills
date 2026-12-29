#!/usr/bin/env bash
# tests/canon-version.sh — `canon --version` prints the repo's VERSION file (the single owner of the number),
# and reports "unknown" rather than failing when an install has no VERSION file.

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/tools"
cp "$ROOT/tools/canon" "$ROOT/tools/cockpit-launch-lib.sh" "$ROOT/tools/platform-lib.sh" "$ROOT/tools/ticket-root.sh" "$tmp/tools/"
assert_eq "canon unknown" "$("$tmp/tools/canon" --version)"

# t-6226: a copy, never "$ROOT/tools/canon": it reads the .canon-track beside it, and a dev checkout may hold one saying main
cp "$ROOT/VERSION" "$tmp/VERSION"
want="canon $(tr -d '[:space:]' < "$ROOT/VERSION")"
for flag in --version -V version; do
  assert_eq "$want" "$("$tmp/tools/canon" "$flag")"
done
printf 'main\n' > "$tmp/.canon-track"
out="$("$tmp/tools/canon" --version)"
assert_eq "$want (development version, following main)" "${out%%$'\n'*}"

printf 'canon-version: ok\n'
