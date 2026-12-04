#!/usr/bin/env bash
# sprint-start-lite — t-667d: `sprint start <id|"title"> --lite` makes the sprint Lite from its first step (demo: true before the start steps
# print), so the spec check never runs: `sprint approve` needs no spec-review.md and `gate-prompt speccheck` refuses on a Lite ticket.
# Cloud t-eb8d and Windows t-5002 ran the spec check because Lite was set after the start (1.6-2.3 min each). Protects `sprint start`
# (every sprint), `sprint gate-prompt speccheck` and the Lite path the demo uses.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

project="$(make_project)"
trap 'rm -rf "$project"' EXIT
cd "$project"
git commit -q --allow-empty -m init
run() { set +e; out="$("$SPRINT" "$@" 2>&1)"; code=$?; set -e; }
tickets() { local n=0 f; for f in .tickets/*/ticket.md; do [[ -f "$f" ]] && n=$((n + 1)); done; echo "$n"; }

# 1. malformed calls exit 1 before any ticket is created or started
n0="$(tickets)"
for args in "--lite" "x --fast" "--lite x" "x --lite y"; do
  # shellcheck disable=SC2086  # each case is split into its words on purpose
  run start $args
  assert_eq 1 "$code"; assert_contains "$out" "[--lite]"
done
assert_eq "$n0" "$(tickets)"

# 2. a new title: demo: true, the Lite line; approve needs no spec check; gate-prompt speccheck refuses and records nothing
run start "Lite todo" --lite
assert_eq 0 "$code"; id="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"; t=".tickets/$id"
assert_grep '^demo: true$' "$t/ticket.md"
assert_contains "$out" "$id: Lite (demo: true): the spec check and the wrapup gates are skipped; the evaluator still runs"
printf '# Plan\n\n## Sign-off\nTier: normal | Risk: low\n\n- [x] Plan approved\n\n## Approach\nBuild it.\n' > "$t/plan.md"
[[ ! -e "$t/spec-review.md" ]] || fail "setup: a spec-review.md exists"
run approve "$id"; assert_eq 0 "$code" "approve with no spec check on a Lite ticket: $out"
for a in "" --check; do
  # shellcheck disable=SC2086
  run gate-prompt "$id" speccheck $a
  assert_eq 1 "$code"; assert_contains "$out" "gate-prompt: $id is Lite: the spec check is skipped; go on to the brief"
done
[[ ! -e "$t/gate-snapshot.txt" ]] || fail "gate-prompt speccheck recorded a snapshot for a Lite ticket"
# only the spec check: a Lite close still dispatches the binding evaluator (and nothing is refused as Lite for it)
run gate-prompt "$id" evaluator --check; [[ "$out" != *"is Lite"* ]] || fail "gate-prompt refused the evaluator on a Lite ticket: $out"
"$TKT" close "$id" --no-sprint >/dev/null 2>&1 || fail "could not close $id"

# 3. an existing ticket id, and no --lite: unchanged
id2="$("$TKT" create "Existing" -t task -p 3)"
run start "$id2" --lite; assert_eq 0 "$code"; assert_grep '^demo: true$' ".tickets/$id2/ticket.md"
"$TKT" close "$id2" --no-sprint >/dev/null 2>&1 || fail "could not close $id2"
run start "Normal one"; assert_eq 0 "$code"; id3="$(awk '/Sprint started:/ { print $3 }' <<< "$out")"
! grep -q '^demo:' ".tickets/$id3/ticket.md" || fail "sprint start without --lite set demo"
[[ "$out" != *"Lite (demo: true)"* ]] || fail "sprint start without --lite printed the Lite line"
run gate-prompt "$id3" speccheck --check; [[ "$out" != *"is Lite"* ]] || fail "a normal ticket was refused as Lite: $out"

echo "sprint-start-lite: ok (malformed calls start nothing, --lite on a title and an id, approve without spec check, gate-prompt refuses, no --lite unchanged)"
