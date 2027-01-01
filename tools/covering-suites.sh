#!/usr/bin/env bash
# covering-suites — t-2912: which `scripts/test.sh --list` suites cover a set of changed paths, read from the project's
# tests/suite-map.txt (the one owner of the map). The pre-commit hook runs only these; the close's full stamp stays the gate.
#
# Usage: covering-suites.sh <project root> [--precommit] --staged | <project root> [--precommit] <path>...
#        covering-suites.sh <project root> --optional <path>...   (the optional suites the paths need, one label per line; t-836a)
#
# Prints one of:
#   ALL<TAB><reason>                  (one or more lines): run the full suite; each line names a path that forced it
#   LABEL<TAB><label><TAB><paths>     (one or more lines): run just these; <paths> pulled the label in
# Never exits 0 with neither. CANON_SUITE_RUNNER=<file>, when set, reads the labels from that runner's text instead of running
# `scripts/test.sh --list` (t-ef9c). Exit 1: the map fails its self-check (the row is named on stderr) or the suite list cannot be
# read; exit 2: usage.
#
# Map rows: `<pattern> <token>...  # why`. <pattern> is a shell `case` glob (`*` also matches `/`; `!(...)` and `@(...)` work). A token is a --list label,
# `ALL` (that path runs the full suite), or `@named` (every suite whose source names the path, as written or by its last two
# path parts). A path is mapped when a row matches it; the union of every matching row is taken, and a mapped path that
# selects no suite (an `@named` row no suite names it under) runs the full suite. A path that is itself a
# --list label selects itself. Every scoped run adds the whole-repo pins in tests/pre-gate-suites.txt.
# t-1941: `@named:<text>` selects every suite whose source contains <text> (a hub's helper variable, e.g. `$SPRINT`). `HUB` marks a hub
# row (tools/sprint, tools/tkt, ...): ALL for every reader, except `--precommit` (the pre-commit hook only), where the row's other tokens
# select. The close's readers (evidence.sh check's covered rule, sprint fast-evidence) never pass it, so a hub change still needs the full
# stamp: text selection is never complete (t-2633). A label may also be a `scripts/test.sh --list-optional` suite, which no full run starts.
# Self-check on every run: each row's labels must be --list labels (a stale label would select the wrong suites). A pattern
# that matches nothing is harmless: an unmatched path runs the full suite (changelog.d/ is empty after each release).

set -euo pipefail
shopt -s extglob   # t-e8fe: map patterns may use !(...) and @(...)

usage() { echo "usage: covering-suites.sh <project root> [--precommit] --staged | <project root> [--precommit] <path>... | <project root> --optional <path>..." >&2; exit 2; }
[[ $# -ge 2 ]] || usage
ROOT="$1"; shift
OPTIONAL=0; if [[ "$1" == "--optional" ]]; then OPTIONAL=1; shift; [[ $# -ge 1 ]] || usage; fi
PRECOMMIT=0; if [[ "$1" == "--precommit" ]]; then PRECOMMIT=1; shift; [[ $# -ge 1 ]] || usage; fi
[[ -d "$ROOT" ]] || { echo "covering-suites: no such folder: $ROOT" >&2; exit 2; }
MAP_NAME="tests/suite-map.txt"   # one literal: evidence.sh scope-audit reads a tests path followed by a variable as a suite built at run time
MAP="$ROOT/$MAP_NAME"
PINS="$ROOT/tests/pre-gate-suites.txt"
NL=$'\n'; TAB=$'\t'

if [[ "$1" == "--staged" ]]; then
  [[ $# -eq 1 ]] || usage
  PATHS="$(git -C "$ROOT" diff --cached --name-only --no-renames)" || { echo "covering-suites: cannot read the staged paths" >&2; exit 1; }
else
  PATHS="$(printf '%s\n' "$@")"
fi

if [[ ! -f "$MAP" ]]; then (( OPTIONAL )) || printf 'ALL\tno tests/suite-map.txt\n'; exit 0; fi

# t-ef9c: evidence.sh check names a copy of the graded runner instead, because check runs nothing from the tree it judges: the labels are
# its `"$ROOT/<label>"` lines (the OPTIONAL list's too) and `suite <label> …` lines, read as text (tests/evidence.sh pins that they include every --list label on canon's runner).
OPT_LABELS=""
if [[ -n "${CANON_SUITE_RUNNER:-}" ]]; then
  OPT_LABELS="$(sed -nE -e '/^OPTIONAL=\(/,/^\)/s#^  "\$ROOT/([A-Za-z0-9._/-]+)"$#\1#p' -- "$CANON_SUITE_RUNNER")" || { echo "covering-suites: cannot read $CANON_SUITE_RUNNER" >&2; exit 1; }
  LABELS="$(sed -nE -e 's#^  "\$ROOT/([A-Za-z0-9._/-]+)"$#\1#p' -e 's#^  suite ([A-Za-z0-9._/-]+) .*#\1#p' -- "$CANON_SUITE_RUNNER")" || { echo "covering-suites: cannot read $CANON_SUITE_RUNNER" >&2; exit 1; }
  [[ -n "$LABELS" ]] || { echo "covering-suites: $CANON_SUITE_RUNNER names no suite" >&2; exit 1; }
  RUN_LABELS="$(sed -nE -e '/^OPTIONAL=\(/,/^\)/d' -e 's#^  "\$ROOT/([A-Za-z0-9._/-]+)"$#\1#p' -e 's#^  suite ([A-Za-z0-9._/-]+) .*#\1#p' -- "$CANON_SUITE_RUNNER")" || { echo "covering-suites: cannot read $CANON_SUITE_RUNNER" >&2; exit 1; }
else
  LABELS="$(bash "$ROOT/scripts/test.sh" --list 2>/dev/null)" || { echo "covering-suites: scripts/test.sh --list failed" >&2; exit 1; }
  # t-1941: asked only of a runner that offers --list-optional: a project's own runner may treat an unknown flag as a full run
  _opt=""; RUN_LABELS="$LABELS"   # @named searches only these: an OPTIONAL suite is selected by its own label alone
  if grep -qF -- '--list-optional' "$ROOT/scripts/test.sh" 2>/dev/null; then
    _opt="$(bash "$ROOT/scripts/test.sh" --list-optional 2>/dev/null)" || { echo "covering-suites: scripts/test.sh --list-optional failed" >&2; exit 1; }
  fi
  if [[ -n "$_opt" ]]; then LABELS+="$NL$_opt"; OPT_LABELS="$_opt"; fi
fi
[[ -n "$LABELS" ]] || { echo "covering-suites: scripts/test.sh --list printed no suites" >&2; exit 1; }
is_label() { grep -qxF -- "$1" <<<"$LABELS"; }

# Rows: comments and blank lines dropped, one row per line as "<pattern> <tokens...>".
ROWS="$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$MAP" | grep -v '^[[:space:]]*$' || true)"
[[ -n "$ROWS" ]] || { echo "covering-suites: $MAP has no rows" >&2; exit 1; }

# Self-check: every row, not only the ones this commit matches, so a stale label fails the first commit after it goes stale.
while read -r pat toks; do
  [[ -n "$toks" ]] || { echo "covering-suites: tests/suite-map.txt row '$pat' lists no suite" >&2; exit 1; }
  for t in $toks; do
    case "$t" in
      ALL|@named|HUB) ;;
      @named:?*) ;;
      @named:) echo "covering-suites: tests/suite-map.txt row '$pat': '@named:' needs the text to look for" >&2; exit 1 ;;
      *) is_label "$t" || { echo "covering-suites: tests/suite-map.txt row '$pat': '$t' is not a scripts/test.sh --list label (nor --list-optional)" >&2; exit 1; } ;;
    esac
  done
done <<<"$ROWS"

# --optional (t-836a): the optional suites (no full run starts them) that these paths' rows name by label, or that are a changed path
# themselves, whatever else the change selects; one label per line, nothing when there is none.
if (( OPTIONAL )); then
  [[ -n "$OPT_LABELS" ]] || exit 0
  is_opt() { grep -qxF -- "$1" <<<"$OPT_LABELS"; }
  found=""
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    if is_opt "$p"; then found+="$p$NL"; fi
    while read -r pat toks; do
      # shellcheck disable=SC2254
      case "$p" in $pat) ;; *) continue ;; esac
      for t in $toks; do if is_opt "$t"; then found+="$t$NL"; fi; done
    done <<<"$ROWS"
  done <<<"$PATHS"
  printf '%s' "$found" | awk '!seen[$0]++'
  exit 0
fi

# Suites whose source names <path>: the path as written, or its last two parts (`reference/complete.md` from a skill folder).
# named_text <text>...: suites whose source contains any <text> (t-1941: `@named:<text>`).
named() { local p="$1"; named_text "$p" "$(basename "$(dirname "$p")")/$(basename "$p")"; }
named_text() {
  local files="" l t pats=()
  for t in "$@"; do pats+=(-e "$t"); done
  while IFS= read -r l; do if [[ -f "$ROOT/$l" ]]; then files+="$ROOT/$l$NL"; fi; done <<<"$RUN_LABELS"
  [[ -n "$files" ]] || return 0
  printf '%s' "$files" | tr '\n' '\0' | xargs -0 grep -lF "${pats[@]}" 2>/dev/null | sed "s|^$ROOT/||" || true
}

FULL=""; SEL=""   # SEL: "<label>\t<path>" lines, in the order found
add() { SEL+="$1$TAB$2$NL"; }
while IFS= read -r p; do
  [[ -n "$p" ]] || continue
  case "$p" in .tickets/*|HANDOFF.md|LEARNINGS.md|LEARNINGS-*.md|DECISIONS.md|DECISIONS-*.md) continue ;; esac   # records: the hook's t-7db9 rule
  if is_label "$p"; then add "$p" "$p"; continue; fi
  mapped=0; before="$SEL$FULL"
  while read -r pat toks; do
    # shellcheck disable=SC2254
    case "$p" in $pat) ;; *) continue ;; esac
    mapped=1
    if (( ! PRECOMMIT )) && [[ " $toks " == *" HUB "* ]]; then FULL+="$p: tests/suite-map.txt row '$pat' is a hub$NL"; continue; fi
    for t in $toks; do
      case "$t" in
        ALL) FULL+="$p: tests/suite-map.txt row '$pat' says ALL$NL" ;;
        HUB) ;;
        @named) while IFS= read -r l; do if [[ -n "$l" ]]; then add "$l" "$p"; fi; done <<<"$(named "$p")" ;;
        @named:*) while IFS= read -r l; do if [[ -n "$l" ]]; then add "$l" "$p"; fi; done <<<"$(named_text "${t#@named:}")" ;;
        *) add "$t" "$p" ;;
      esac
    done
  done <<<"$ROWS"
  if (( ! mapped )); then FULL+="$p: no row in $MAP_NAME$NL"
  elif [[ "$SEL$FULL" == "$before" ]]; then FULL+="$p: its $MAP_NAME rows select no suite (no suite names it)$NL"   # never dropped silently
  fi
done <<<"$PATHS"

if [[ -n "$FULL" ]]; then printf '%s' "$FULL" | sed 's/^/ALL	/'; exit 0; fi
if [[ -z "$SEL" ]]; then printf 'ALL\tno changed path outside the records\n'; exit 0; fi
if [[ -f "$PINS" ]]; then
  while IFS= read -r l; do
    [[ -n "$l" ]] || continue
    is_label "$l" || { echo "covering-suites: tests/pre-gate-suites.txt: '$l' is not a scripts/test.sh --list label" >&2; exit 1; }
    add "$l" "tests/pre-gate-suites.txt"
  done <<<"$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e 's/^[[:space:]]*//' "$PINS" | grep -v '^$' || true)"
fi
# One line per label, its paths joined, in --list order (the order the runner prints them).
while IFS= read -r l; do
  ps="$(awk -F'\t' -v l="$l" '$1 == l && !seen[$2]++ { printf "%s%s", (n++ ? ", " : ""), $2 }' <<<"$SEL")"
  if [[ -n "$ps" ]]; then printf 'LABEL\t%s\t%s\n' "$l" "$ps"; fi
done <<<"$LABELS"
exit 0
