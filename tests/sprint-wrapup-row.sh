#!/usr/bin/env bash
# sprint-wrapup-row — t-bcc1: `sprint wrapup-row <id> <gate> ran|skipped "<notes>"` writes one row of acceptance.md's ## Wrapup Gates
# table and emits wrapup.gate_finished, so the Sprint progress card draws each inline gate from its own event (hand-written rows emitted
# none, and the Windows run's card drew skipped gates as passed). Protects `sprint wrapup-row` and the event the card reads.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # canon_event writes through the board binary: build it, never the installed one (t-bcc1 reviewer)

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
export CANON_HOME="$W/canon-home"
project="$(make_project)"; project="$(cd "$project" && pwd -P)"
trap 'rm -rf "$W" "$project"' EXIT
unset COCKPIT_AGENT COCKPIT_TICKET COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR
cd "$project"
git commit -q --allow-empty -m init
id="$("$SPRINT" start "Wrapup rows" | awk '/Sprint started:/ { print $3 }')"
acc=".tickets/$id/acceptance.md"
section() { awk '/^##[[:space:]]+Wrapup Gates[[:space:]]*$/ { f = 1; next } /^##[[:space:]]/ { f = 0 } f && /^\|/' "$acc"; }
wr() { set +e; out="$("$SPRINT" wrapup-row "$@" 2>&1)"; code=$?; set -e; }

# 1. no section yet: the section, its header and the row are added; the event names the gate and the result
wr "$id" doc-audit skipped "no docs changed"
assert_eq 0 "$code"
assert_contains "$out" "$id: Wrapup Gates row doc-audit: skipped"
assert_eq $'| Gate | Status | Notes |\n|---|---|---|\n| doc-audit | skipped | no docs changed |' "$(section)"
ev="$(event_line wrapup.gate_finished "$id")"
assert_contains "$ev" '"gate":"doc-audit"'
assert_contains "$ev" '"result":"skipped"'

# 2. a second gate is appended to the table; the same gate again replaces its row in place; `|` in notes is escaped
wr "$id" code-simplifier ran "inline: nothing to simplify"
wr "$id" doc-audit ran 'tools/doc-check: exit 0 | 3 files'
assert_eq 0 "$code"
assert_eq $'| Gate | Status | Notes |\n|---|---|---|\n| doc-audit | ran | tools/doc-check: exit 0 \\| 3 files |\n| code-simplifier | ran | inline: nothing to simplify |' "$(section)"
assert_contains "$(event_line wrapup.gate_finished "$id")" '"result":"ran"'

# 3. text after the table and a later section stay where they are; a new row goes at the table's end
printf '\nA note under the table.\n\n## Later\nkeep me\n' >> "$acc"
wr "$id" break-it skipped "normal tier"
assert_eq "| break-it | skipped | normal tier |" "$(section | tail -1)"
assert_contains "$(cat "$acc")" $'A note under the table.\n\n## Later\nkeep me'
# the new row sits right after the table's last row, before the note
assert_eq "| break-it | skipped | normal tier |" "$(awk '/^\| code-simplifier /{ getline; print; exit }' "$acc")"
[[ "$(grep -c '^## Wrapup Gates' "$acc")" == 1 ]] || fail "a second Wrapup Gates section was added"

# 3b. a Wrapup Gates heading with no table yet gets the header; a same-named row in ANOTHER section's table is left alone
id2="$("$TKT" create "Heading only" | awk '{ print $NF }')"; mkdir -p ".tickets/$id2"
printf '# Acceptance\n\n## Notes\n| doc-audit | other | table |\n\n## Wrapup Gates\n\n## After\nx\n' > ".tickets/$id2/acceptance.md"
"$SPRINT" wrapup-row "$id2" doc-audit ran "first" >/dev/null
assert_eq $'# Acceptance\n\n## Notes\n| doc-audit | other | table |\n\n## Wrapup Gates\n\n| Gate | Status | Notes |\n|---|---|---|\n| doc-audit | ran | first |\n## After\nx' "$(cat ".tickets/$id2/acceptance.md")"

# 3c. t-bdba: wrapup-start records each gate's start and writes no file; a bad gate or ticket in the list records nothing. Protects
# `sprint wrapup-start`, which makes a closing gate read running on the progress card.
starts() { cat "$CANON_HOME"/events/*.jsonl | grep -c '"kind":"wrapup.gate_started"' || true; }
ws() { set +e; out="$("$SPRINT" wrapup-start "$@" 2>&1)"; code=$?; set -e; }
before="$(cat "$acc")"; assert_eq 0 "$(starts)"
ws "$id" security-review break-it
assert_eq 0 "$code"; assert_eq 2 "$(starts)"; assert_eq "$id: security-review started"$'\n'"$id: break-it started" "$out"
assert_contains "$(event_line wrapup.gate_started "$id")" '"gate":"break-it"'
for args in "$id reviewer" "$id doc-audit nope" "$id Doc-Audit" "$id" "t-zzzz doc-audit" "../x doc-audit" ""; do
  # shellcheck disable=SC2086  # the words are the arguments
  ws $args; assert_eq 1 "$code"
done
assert_eq 2 "$(starts)"; assert_eq "$before" "$(cat "$acc")"

# 4. refusals: nothing written, no event
before="$(cat "$acc")"; n="$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"
for args in "$id|Doc-Audit|ran|x" "$id|doc audit|ran|x" "$id|doc-audit|passed|x" "$id|doc-audit|ran|$(printf 'two\nlines')" "t-zzzz|doc-audit|ran|x"; do
  IFS='|' read -r a b c d <<< "$args"
  [[ "$args" == *lines* ]] && d=$'two\nlines'
  wr "$a" "$b" "$c" "$d"
  assert_eq 1 "$code"
  case "$args" in
    *Doc-Audit*|*"doc audit"*) assert_contains "$out" "is not a gate name" ;;
    *passed*) assert_contains "$out" "the status is ran or skipped" ;;
    *lines*) assert_contains "$out" "the notes are one line" ;;
    t-zzzz*) [[ -n "$out" ]] || fail "an unknown ticket was refused silently" ;;
  esac
done
wr "$id" doc-audit ran
assert_eq 1 "$code"; assert_contains "$out" 'Usage: sprint wrapup-row <id> <gate> ran|skipped "<notes>"'
assert_eq "$before" "$(cat "$acc")"
assert_eq "$n" "$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"

# 6. t-dd77: parallel calls never lose a row (each copied back its own read: 8 calls left 1 row). Prod path: the Wrapup Gates table
# every close reads, and wrapup.gate_finished, which the card draws each inline gate from.
id3="$("$TKT" create "Parallel rows" | awk '{ print $NF }')"; mkdir -p ".tickets/$id3"; acc3=".tickets/$id3/acceptance.md"; lk=".tickets/$id3/.docs-lock"
printf '# Acceptance\n\n## Criteria\n- [ ] x\n' > "$acc3"
rows3() { awk '/^##[[:space:]]+Wrapup Gates[[:space:]]*$/ { f = 1; next } /^##[[:space:]]/ { f = 0 } f && /^\| [^G-]/' "$acc3"; }
par() {   # par <notes> <gate...>: one wrapup-row per gate, all at once; fails if any exits non-zero
  local n="$1" g pids=() p bad=0; shift
  for g in "$@"; do "$SPRINT" wrapup-row "$id3" "$g" ran "$n" >/dev/null 2>&1 & pids+=($!); done
  for p in "${pids[@]}"; do wait "$p" || bad=1; done
  [[ "$bad" == 0 ]] || fail "a parallel wrapup-row exited non-zero"
}
par n g1 g2 g3 g4 g5 g6 g7 g8
assert_eq $'| g1 | ran | n |\n| g2 | ran | n |\n| g3 | ran | n |\n| g4 | ran | n |\n| g5 | ran | n |\n| g6 | ran | n |\n| g7 | ran | n |\n| g8 | ran | n |' \
  "$(rows3 | sort)" "8 parallel calls: exactly g1..g8"
[[ ! -e "$lk" ]] || fail "the lock outlived the calls"
# 2 replace existing rows, 2 add new gates: exactly 4 rows, the replaced ones carry the new notes
printf '# Acceptance\n\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n| doc-audit | skipped | old |\n| code-simplifier | skipped | old |\n' > "$acc3"
par new doc-audit code-simplifier code-reviewer docs
assert_eq $'| code-reviewer | ran | new |\n| code-simplifier | ran | new |\n| doc-audit | ran | new |\n| docs | ran | new |' "$(rows3 | sort)" "replace + add in parallel"

# a fresh lock held by another writer: exit 1 within 20 s naming .docs-lock; the file, the events and the lock stay as they were
mkdir "$lk"; printf 'other\n' > "$lk/owner"
before3="$(cat "$acc3")"; n3="$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"; s0=$SECONDS
wr "$id3" break-it skipped "x"
assert_eq 1 "$code"; assert_contains "$out" ".docs-lock"
(( SECONDS - s0 <= 20 )) || fail "a held lock took $((SECONDS - s0)) s to refuse (bound 20 s)"
assert_eq "$before3" "$(cat "$acc3")"; assert_eq "$n3" "$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"
assert_eq other "$(cat "$lk/owner")" "someone else's lock is left in place"
# the same lock aged past 5 minutes (a crashed writer): taken over, the row lands, no lock left
touch -t "$(date -v-10M +%Y%m%d%H%M.%S 2>/dev/null || date -d '-10 min' +%Y%m%d%H%M.%S)" "$lk"
wr "$id3" break-it skipped "stale taken over"
assert_eq 0 "$code"; assert_contains "$(rows3)" "| break-it | skipped | stale taken over |"
[[ ! -e "$lk" && -z "$(ls -d ".tickets/$id3"/.docs-lock* 2>/dev/null)" ]] || fail "the stale takeover left a lock folder"
# a refusal takes no lock and leaves none
wr "$id3" Bad-Gate ran x; assert_eq 1 "$code"; [[ ! -e "$lk" ]] || fail "a refusal left .docs-lock"

# a write that did not land: a cat shim prints nothing for the temp file holding this row, so the copy-back writes an empty file and the
# row is not there: exit 1, no success line, no event
SHIM="$(mktemp -d)"; cat > "$SHIM/cat" <<'SH'
#!/bin/bash
for a in "$@"; do [[ -f "$a" ]] && /usr/bin/grep -q 'never lands' "$a" && exit 0; done
exec /bin/cat "$@"
SH
chmod +x "$SHIM/cat"
n3="$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"
set +e; out="$(PATH="$SHIM:$PATH" "$SPRINT" wrapup-row "$id3" docs ran "never lands" 2>&1)"; code=$?; set -e
assert_eq 1 "$code"; assert_contains "$out" "did not land"
[[ "$out" != *"Wrapup Gates row docs"* ]] || fail "a write that did not land printed success"
assert_eq "$n3" "$(cat "$CANON_HOME"/events/*.jsonl | grep -c wrapup.gate_finished)"
[[ ! -e "$lk" ]] || fail "a failed write left .docs-lock"
rm -rf "$SHIM"

# 5. --help lists it
assert_contains "$("$SPRINT" --help 2>&1 || true)" '  wrapup-row <id> <gate> ran|skipped "<notes>"'

echo "sprint-wrapup-row: ok"
