#!/usr/bin/env bash
# sprint-control-chars — t-7d5a: on the Windows VM a PowerShell "..." string wrote plan.md, turning `a / `v into BEL / VT, and
# sprint approve pinned "Add uthor". Protects sprint approve's pinned Approach, the close (sprint complete's first gate) and the
# evaluator's pre-flight (check-evidence): each refuses a plan.md or acceptance.md holding a C0 control character other than tab,
# newline and CR, naming file:line, the cause and the repair; and sprint repair-escapes, which puts the backticks back all-or-nothing,
# byte-exactly, keeping each file's final newline. Tab, CRLF and UTF-8 text are accepted everywhere.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # sprint approve walks the pipeline through the board binary (a clean copy has none built)

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
export CANON_HOME="$W/canon-home" CANON_GATE_SCOPE_DIR="$W/registry"
project="$(make_project)"; project="$(cd "$project" && pwd -P)"
trap 'rm -rf "$W" "$project"' EXIT
unset COCKPIT_AGENT COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR
cd "$project"
git commit -q --allow-empty -m init
id="$("$SPRINT" start "Control chars" | awk '/Sprint started:/ { print $3 }')"
t=".tickets/$id"
run() { set +e; out="$("$SPRINT" "$@" 2>&1)"; code=$?; set -e; }
plan() { printf '# Plan\n\n## Sign-off\nTier: normal | Risk: x\n\n- [ ] Plan approved\n\n## Approach\n%b\n' "$1" > "$t/plan.md"; }
sum() { cat "$t/plan.md" "$t/acceptance.md" 2>/dev/null | cksum; }
spec_verdict "$t"

# 1. sprint approve refuses BEL / VT, names file:line, the cause and the repair, and writes nothing
plan '- Add \x07uthor field\n- Read \x0Balues.author'
before="$(sum)"
run approve "$id"
assert_eq 1 "$code"
assert_contains "$out" "sprint approve: $id's planning files hold control characters (nothing written):"
assert_contains "$out" ".tickets/$id/plan.md:9: BEL (\`a)"
assert_contains "$out" ".tickets/$id/plan.md:10: VT (\`v)"
assert_contains "$out" "a PowerShell double-quoted string"
assert_contains "$out" "Repair: sprint repair-escapes $id"
assert_eq "$before" "$(sum)"

# 2. acceptance.md is checked too (ESC)
cp "$t/acceptance.md" "$W/acc"; printf 'x \033[1m bold\n' >> "$t/acceptance.md"
run approve "$id"; assert_eq 1 "$code"; assert_contains "$out" ".tickets/$id/acceptance.md:"; assert_contains "$out" "ESC (\`e)"

# 3. sprint repair-escapes puts the backticks back byte-exactly, keeps a missing final newline, then approve passes
printf 'no newline at end \xe2\x80\x94' >> "$t/acceptance.md"
run repair-escapes "$id"
assert_eq 0 "$code"
assert_contains "$out" "put the backticks back in plan.md acceptance.md"
assert_contains "$out" "run sprint approve $id again"
assert_eq "$(printf -- '- Add `author field\n- Read `values.author')" "$(sed -n '9,10p' "$t/plan.md")"
assert_eq "$(printf 'x `e[1m bold\nno newline at end \xe2\x80\x94' | cksum)" "$(sed -n '/^x `e\[1m bold$/,$p' "$t/acceptance.md" | cksum)"
[[ "$(tail -c 1 "$t/acceptance.md" | od -An -c | tr -d ' ')" != '\n' ]] || fail "repair added a final newline acceptance.md did not have"
run approve "$id"; assert_eq 0 "$code"
cp "$W/acc" "$t/acceptance.md"

# 4. a clean file is left alone, byte-identical
plan '- Clean\ttabbed \xe2\x80\x9cquoted\xe2\x80\x9d line\r'
before="$(sum)"
run repair-escapes "$id"; assert_eq 0 "$code"; assert_contains "$out" "hold no control characters; nothing changed"; assert_eq "$before" "$(sum)"

# 5. all or nothing: an unmappable 0x01 (alone and beside a BEL) or a NUL changes no file, is named, exit 1
for bad in '- Odd \x01 byte' '- Odd \x01 byte and \x07uthor' '- A \x00 byte'; do
  plan "$bad"; before="$(sum)"
  run repair-escapes "$id"
  assert_eq 1 "$code"; assert_contains "$out" "nothing changed"; assert_eq "$before" "$(sum)"
done
assert_contains "$out" "NUL"
plan '- Odd \x01 byte'; run repair-escapes "$id"; assert_contains "$out" "plan.md:9: 0x01"
# t-7d5a review: both files, and acceptance.md alone: one named line each (they ran together once); NUL with its line number
cp "$t/acceptance.md" "$W/acc2"; printf 'odd \002 here\n' >> "$t/acceptance.md"; aline="$(wc -l < "$t/acceptance.md" | tr -d ' ')"
run repair-escapes "$id"; assert_eq 1 "$code"
assert_contains "$out" "$(printf '  .tickets/%s/plan.md:9: 0x01\n  .tickets/%s/acceptance.md:%s: 0x02' "$id" "$id" "$aline")"
plan '- Clean'; run repair-escapes "$id"; assert_eq 1 "$code"; assert_contains "$out" "  .tickets/$id/acceptance.md:$aline: 0x02"
cp "$W/acc2" "$t/acceptance.md"
plan '- A \x00 byte'; run repair-escapes "$id"; assert_contains "$out" ".tickets/$id/plan.md:9: NUL"

# 6. tab, CRLF and UTF-8 pass approve, check-evidence and the close's first gate
plan '- Tab\there, em dash \xe2\x80\x94 and \xe2\x80\x9cquotes\xe2\x80\x9d\r'
printf 'line\twith tab\r\n' >> "$t/acceptance.md"
run approve "$id"; assert_eq 0 "$code"
run check-evidence "$id"; [[ "$out" != *"control characters"* ]] || fail "check-evidence refused clean UTF-8/tab/CRLF text: $out"
run complete "$id"; [[ "$out" != *"control characters"* ]] || fail "sprint complete refused clean UTF-8/tab/CRLF text: $out"

# 7. check-evidence and sprint complete refuse BEL, complete first of all: no event, no file written
plan '- Add \x07uthor'
run check-evidence "$id"; assert_eq 1 "$code"; assert_contains "$out" "check-evidence: $id's planning files hold control characters"
ev_before="$(cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | cksum)"; files_before="$(find "$t" -type f -exec cksum {} + | sort | cksum)"
run complete "$id"
assert_eq 1 "$code"; assert_contains "$out" "sprint complete: $id's planning files hold control characters"
assert_eq "$ev_before" "$(cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | cksum)"
assert_eq "$files_before" "$(find "$t" -type f -exec cksum {} + | sort | cksum)"

# 8. the Windows guidance is where every project's AGENTS.md line points
win="$(grep -A3 -F -- '- **Windows: the `.cmd` shims' "$ROOT/standards/efficiency-notes.md")"
assert_contains "$win" "never a double-quoted PowerShell string"

echo "sprint-control-chars: ok"
