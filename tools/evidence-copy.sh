#!/usr/bin/env bash
# evidence-copy.sh — t-0fd8: `sprint evidence stamp <id> <name> --clean-copy -- <command...>` (evidence.sh hands it over). Stamps the
# command in a clean copy of this checkout's HEAD, so a close's full-suite stamp needs no hand-made clone (the Windows VM's agent wrote
# one with Remove-Item -Recurse -Force, t-sho6). The copy is `git clone --shared` at the caller's exact HEAD sha in a fresh mktemp
# folder holding canon's marker file, with the project's node_modules linked in when there is one (a junction on Windows). The stamp
# itself is this install's unchanged `evidence.sh stamp`, run inside the copy with CANON_TICKETS_DIR set: its guards, log and event keep
# one owner. Cleanup removes the link without recursing, checks the link is gone and the project's node_modules is intact, and only then
# deletes the exact marked folder; on any doubt it leaves the folder and prints its path (the worst outcome is a leftover temp folder).
# Exit: the stamp's; 125 a refusal before anything ran (a relative .tickets argument); 2 a usage or repository error.
set -euo pipefail

_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
source "$SCRIPT_DIR/ticket-root.sh"
source "$SCRIPT_DIR/platform-lib.sh"   # _is_windows, _is_dir_link, _create_dir_link, _remove_dir_link

usage() { echo "usage: evidence.sh stamp <ticket-id> <name> --clean-copy -- <command...> | evidence-copy.sh --at <commit> --out <absolute log> -- <command...>" >&2; exit 2; }
refuse() { echo "evidence: $*" >&2; exit 125; }
die() { echo "evidence: $*" >&2; exit 2; }

# t-e398: `--at <commit> --out <absolute log> -- <command...>` (evidence.sh precommit, the pre-commit hook's full run): the copy is at
# <commit> (a temporary commit of the staged tree), and inside it `evidence.sh stamp-to <log>` writes the same log with no ticket or event.
at="" out=""
if [[ "${1-}" == --at ]]; then
  [[ $# -ge 5 && "$2" =~ ^[0-9a-f]{40}$ && "$3" == --out && "$4" == /* && "$5" == -- ]] || usage
  at="$2" out="$4"; shift 5
  [[ $# -ge 1 ]] || usage
else
  [[ $# -ge 4 && "$3" == -- && "$1" =~ ^t-[a-z0-9]{4}$ && "$2" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || usage
  id="$1" name="$2"; shift 3
fi

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
if [[ -n "$at" ]]; then sha="$(git -C "$root" rev-parse --verify -q "$at^{commit}")" || die "no commit $at"
else sha="$(git -C "$root" rev-parse --verify -q HEAD)" || die "this repository has no commit yet"; fi
prefix="$(git rev-parse --show-prefix 2>/dev/null || true)"   # the caller's subfolder: the command runs there in the copy, as a plain stamp would
tdir="${CANON_TICKETS_DIR:-$(tickets_dir)}"   # evidence.sh's own rule: an inherited value wins; a land worktree's is the main checkout's
if [[ -z "$at" ]]; then
  tdir="$(cd "$tdir" 2>/dev/null && pwd -P)" || die "no tickets folder at ${CANON_TICKETS_DIR:-$(tickets_dir)}"
  [[ -d "$tdir/$id" && ! -L "$tdir/$id" ]] || die "no ticket folder $id under $tdir"
else
  tdir="$(cd "$tdir" 2>/dev/null && pwd -P)" || tdir="$root/.tickets"   # only the .tickets argument check below reads it
fi
[[ "${TMPDIR:-/tmp}" == /* ]] || die "TMPDIR '${TMPDIR}' is not an absolute path, so the clean copy would land inside this checkout; nothing was copied"

# .tickets in the command resolves inside the copy, and what it writes is deleted with it (a board-spec --out): any argument naming
# .tickets in any spelling or case is refused unless it holds the project's own tickets path (break-it t-0fd8: ./, ../, -o, a 2nd =)
for a in "$@"; do
  low="$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')"
  [[ "$low" != *.tickets* || "$low" == *"$(printf '%s' "$tdir" | tr '[:upper:]' '[:lower:]')"* ]] ||
    refuse "'$a' names .tickets inside the clean copy, which is deleted after the stamp: use the project's absolute path ($tdir/...); nothing was run"
done

# the copy's git must be the copy's: an exported GIT_DIR (or its kin) would point the clone's checkout at this checkout (break-it t-0fd8
# detached the caller's HEAD); the caller's repo, HEAD and prefix are read above, before this
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX

# what the copy does not have: tracked changes, outside the evidence-neutral paths (evidence.sh neutral is their one owner); the --at copy
# is the staged tree itself, which the caller checked
[[ -n "$at" ]] || {
neutral=()
while IFS= read -r p; do [[ -n "$p" ]] && neutral+=("$p"); done < <("$SCRIPT_DIR/evidence.sh" neutral)
if changed="$(git -C "$root" -c core.quotepath=off diff --no-renames --name-only HEAD -- . "${neutral[@]}" 2>/dev/null)"; then
  while IFS= read -r p; do [[ -z "$p" ]] || echo "evidence: not tested (the clean copy has HEAD ${sha:0:7}, not this change): $p" >&2; done <<< "$changed"
else
  echo "evidence: could not list this checkout's changes (git diff failed); the clean copy has HEAD ${sha:0:7} only" >&2
fi
}

D="" link="" nm="" probe=""
cleanup() {
  trap - EXIT INT TERM HUP QUIT
  [[ -n "$D" ]] || return 0
  if [[ -n "$link" ]]; then
    _remove_dir_link "$link" >/dev/null 2>&1 || true
    if [[ -e "$link" || -L "$link" ]] || { [[ -n "$probe" ]] && [[ ! -e "$nm/$probe" && ! -L "$nm/$probe" ]]; }; then
      echo "evidence: left the clean copy at $D: its node_modules link was not removed cleanly (remove that link without recursing, then the folder)" >&2
      return 0
    fi
  fi
  if [[ "$D" == /*/* && -d "$D" && ! -L "$D" && -f "$D/.canon-clean-copy" ]] && rm -rf -- "$D" 2>/dev/null && [[ ! -e "$D" ]]; then return 0; fi
  echo "evidence: left the clean copy at $D (not removed: its marker is gone or the delete failed)" >&2
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP    # a closed terminal: wait for the running stamp, then clean up (break-it t-0fd8: untrapped, the copy went under it)
trap 'exit 131' QUIT

D="$(mktemp -d "${TMPDIR:-/tmp}/canon-clean-copy.XXXXXX")" || die "could not make a temp folder"
[[ "$D" == /*/* && -d "$D" && ! -L "$D" ]] || { bad="$D"; D=""; die "mktemp gave '$bad', not a new absolute folder; nothing was copied"; }
D="$(cd "$D" && pwd -P)"
: > "$D/.canon-clean-copy"

git clone -q --shared --no-checkout "$root" "$D/repo" 2>/dev/null || die "could not clone $root into $D/repo"
git -C "$D/repo" -c advice.detachedHead=false checkout -q --detach "$sha" 2>/dev/null || die "could not check out $sha in the clean copy"
[[ "$(git -C "$D/repo" rev-parse HEAD)" == "$sha" ]] || die "the clean copy is not at $sha"

# node_modules: this checkout's, else the project's (a land worktree has none of its own)
nm="$root/node_modules"; [[ -d "$nm" ]] || nm="$(dirname "$tdir")/node_modules"
if [[ -d "$nm" ]]; then
  nm="$(cd "$nm" && pwd -P)"
  if _is_windows && { [[ -z "$(cygpath -w "$nm" 2>/dev/null)" ]] || [[ -z "$(cygpath -w "$D/repo/node_modules" 2>/dev/null)" ]]; }; then
    echo "evidence: not linking node_modules into the clean copy: its path could not be converted for Windows; the command runs without it" >&2
  else
    for f in "$nm"/* "$nm"/.[!.]*; do [[ -e "$f" || -L "$f" ]] && { probe="${f##*/}"; break; }; done   # one entry to see survive cleanup
    if _create_dir_link "$nm" "$D/repo/node_modules" >/dev/null 2>&1 && _is_dir_link "$D/repo/node_modules"; then
      link="$D/repo/node_modules"
    else
      echo "evidence: could not link node_modules into the clean copy; the command runs without it" >&2
    fi
  fi
fi

set +e
run="$D/repo/$prefix"; [[ -d "$run" ]] || run="$D/repo"
if [[ -n "$at" ]]; then
  echo "evidence: running the suites in a clean copy of the staged tree (commit ${sha:0:7}) at $D/repo (removed afterwards)" >&2
  # the project's tickets folder, as a stamp passes it: without it the suites run 5x slower in the copy (t-e398: 1225 s vs 238 s, tests/sprint.sh)
  if [[ -d "$tdir" ]]; then (cd "$run" && CANON_TICKETS_DIR="$tdir" "$SCRIPT_DIR/evidence.sh" stamp-to "$out" -- "$@")
  else (cd "$run" && "$SCRIPT_DIR/evidence.sh" stamp-to "$out" -- "$@"); fi
else
  echo "evidence: stamping $name in a clean copy of HEAD ${sha:0:7} at $D/repo (removed afterwards)" >&2
  (cd "$run" && CANON_TICKETS_DIR="$tdir" "$SCRIPT_DIR/evidence.sh" stamp "$id" "$name" -- "$@")
fi
rc=$?
[[ -n "$at" ]] || "$SCRIPT_DIR/evidence.sh" keep "$tdir/$id/evidence/$name.log" "$rc"   # t-d729: it says why when it does not; the stamp's exit stands
set -e
exit "$rc"
