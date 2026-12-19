#!/usr/bin/env bash
# t-0304: tests/helpers.sh gives every suite a fixture git config, so a host that signs commits (commit.gpgsign=true with a signer, set through
# GIT_CONFIG_COUNT/KEY/VALUE or ~/.gitconfig) cannot fail a fixture commit or tag. Protects the full-suite stamp (close gate) and the
# pre-commit hook's covering suites on a signing host (Claude cloud).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
fail() { echo "helpers-git-fixture: FAIL — $*" >&2; exit 1; }
mkdir -p "$W/home"; printf '[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /usr/bin/false\n' > "$W/home/.gitconfig"
hostile=(HOME="$W/home" GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=true GIT_CONFIG_KEY_1=gpg.program GIT_CONFIG_VALUE_1=/usr/bin/false
  GIT_CONFIG_PARAMETERS="'tag.gpgsign=true'")
out="$(env "${hostile[@]}" bash -c '
  set -euo pipefail
  source "$1/tests/helpers.sh"
  [[ "${GIT_CONFIG_NOSYSTEM:-}" == 1 ]] || { echo "GIT_CONFIG_NOSYSTEM not 1"; exit 1; }
  [[ -z "${GIT_CONFIG_COUNT:-}${GIT_CONFIG_KEY_0:-}${GIT_CONFIG_VALUE_1:-}${GIT_CONFIG_PARAMETERS:-}" ]] || { echo "GIT_CONFIG_* env survived"; exit 1; }
  [[ -f "$GIT_CONFIG_GLOBAL" ]] || { echo "no fixture GIT_CONFIG_GLOBAL"; exit 1; }
  for k in user.name user.email; do [[ -n "$(git config --get "$k")" ]] || { echo "$k unset"; exit 1; }; done
  [[ "$(git config --get commit.gpgsign)" == false && "$(git config --get tag.gpgsign)" == false ]] || { echo "signing not off"; exit 1; }
  r="$(mktemp -d)"; git init -q "$r"; git -C "$r" commit -q --allow-empty -m one; git -C "$r" tag -a v1 -m v1; echo ok
' _ "$ROOT" 2>&1)" || fail "$out"
[[ "$out" == *ok ]] || fail "unexpected output: $out"
echo "helpers-git-fixture: PASS"
