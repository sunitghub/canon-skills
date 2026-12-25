#!/usr/bin/env bash
# callers (t-7f89) — protects `sprint callers` (tools/callers.sh: what else uses the names a change touched) and the gate.finding event
# `sprint gate-done` writes. A fixture repo of its own, plain JavaScript with no setup; hostile names, titles and paths are data.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
export CANON_GATE_SCOPE_DIR="$W/registry" CANON_HOME="$W/canon-home"
project="$(make_project)"; project="$(cd "$project" && pwd -P)"
cleanup() {
  local f d
  for f in "$CANON_GATE_SCOPE_DIR"/*; do
    [[ -f "$f" ]] || continue
    d="$(sed -n 's/^dir=//p' "$f")"; [[ "$d" == /*/* ]] && rm -rf "$d"
  done
  rm -rf "$W" "$project"
}
trap cleanup EXIT
unset COCKPIT_AGENT COPILOT_CLI CLAUDECODE CANON_TICKETS_DIR CANON_CALLERS_MAX_S
cd "$project"
CALLERS="$TOOLS_DIR/callers.sh"
run() { set +e; out="$(bash "$CALLERS" "$@" 2>"$W/err")"; code=$?; err="$(cat "$W/err")"; set -e; }
absent() { [[ "$1" != *"$2"* ]] || fail "'$2' must not appear in: $1"; }
row() { awk -F'\t' -v n="$1" -v k="$2" -v f="$3" '$1 == n && $2 == k && $3 == f { print $4 }' "$W/tsv" | tr '\n' ',' ; }

# 1. every name kind, the changed-line filter and a test's title (C2, C3, C12)
mkdir -p src tests
cat > src/app.js <<'EOF'
const ta = document.getElementById('cx-text');
export function saveDraft(x) { return fetch('/api/drafts/save'); }
const html = `<div class="dk-row">x</div>`;
function keys(k) { if (/^[fl]$/.test(k)) step(k); }
ta.value = '';
EOF
printf '.dk-row { color: red; }\n' > src/app.css
cat > tests/app.spec.js <<'EOF'
test('saves a draft', async () => { await page.route('**/api/drafts/save', r => r); saveDraft(1); });
test('keys move', async () => { prefix('f'); await page.locator('.dk-row'); });
test('types in the box', async () => { await page.locator('#cx-text').fill('a'); });
EOF
printf 'saveDraft(2); // caller\n' > src/other.js
git add -A; git commit -q -m init
sed -i.bak -e 's/function saveDraft(x)/function saveDraft(x, y)/' -e 's/x<\/div>/y<\/div>/' -e 's/step(k); }/step(k + 1); }/' -e "s/ta.value = '';/ta.focus();/" src/app.js; rm src/app.js.bak
printf '.dk-row { color: blue; }\n' > src/app.css
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$(head -n 1 <<< "$out")" "references outside it in"
assert_eq "1," "$(row saveDraft fn src/other.js)"
assert_eq "1," "$(row saveDraft fn tests/app.spec.js)"
assert_eq "1," "$(row save route tests/app.spec.js)"
assert_eq "2," "$(row f key tests/app.spec.js)"
assert_eq "2," "$(row dk-row sel tests/app.spec.js)"
assert_eq "3," "$(row cx-text sel tests/app.spec.js)"
assert_contains "$out" 'tests/app.spec.js "saves a draft":'
assert_contains "$out" 'tests/app.spec.js "keys move":'
[[ "$(row saveDraft fn src/app.js)" == "" ]] || fail "a reference on a changed line was listed"
first_app="$(grep -n '^  src/' <<< "$out" | awk -F: 'NR == 1 { print $1 }')"; last_test="$(grep -n '^  tests/' <<< "$out" | awk -F: 'END { print $1 }')"
[[ -z "$first_app" || "$last_test" -lt "$first_app" ]] || fail "tests are not listed first: $out"

# 2. more than 20 references is a count only; exactly 20 is listed (C3, C9)
git checkout -q .
printf 'function twentyfn() {}\nfunction manyfn() {}\n' > src/def.js
{ for i in $(seq 20); do echo "twentyfn(); // $i"; done; for i in $(seq 21); do echo "manyfn(); // $i"; done; } > src/uses.js
git add -A; git commit -q -m many
sed -i.bak 's/()/(a)/' src/def.js; rm src/def.js.bak
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$out" "too common to list: manyfn (21 references)"
assert_contains "$out" "src/uses.js: twentyfn:1,"
assert_eq "0," "$(row manyfn fn src/uses.js)"
absent "$out" "manyfn:21"

# 3. never a false "no callers": no names, an unsupported language, a file type not scanned, a failed git read (C4, C9)
git checkout -q .
run --base HEAD; assert_eq 0 "$code"; assert_eq "callers: no names found in the diff" "$out"
printf 'class Order { void shipIt() {} }\n' > src/Order.java; printf 'ship it\n' > src/notes.java.orig; printf 'public void run() { new Order().shipIt(); }\n' > src/Main.java
git add -A; git commit -q -m java
sed -i.bak 's/void shipIt()/void shipIt(int n)/' src/Order.java; rm src/Order.java.bak; printf '{"a":1}\n' > src/c.json
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$out" "no definition finder for .java; showing bare-name matches"
assert_contains "$out" "src/Main.java:"; assert_contains "$out" "shipIt:1"
assert_contains "$out" "not scanned: src/c.json"
: > "$W/tsv"
run --base nosuchref --tsv "$W/tsv"; assert_eq 1 "$code"; assert_eq "" "$out"; assert_contains "$err" "git diff failed"
[[ ! -e "$W/tsv" ]] || fail "a failed run left the saved list"

# 4. the time cap says so and marks the saved list (C5, C9)
CANON_CALLERS_MAX_S=0 run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$out" "scan stopped at 0 s"
assert_eq "# incomplete" "$(head -n 1 "$W/tsv")"

# 5. hostile shapes are data (C8, C9): backticks, $(...), quotes, an escape, CRLF, binary, `++ ` lines, odd paths, a symlinked output
git checkout -q .; rm -f src/c.json
printf 'function hostile() {}\n' > src/h.js
printf "test('a \`b\` \$(touch %s/PWNED) \"q\" \033[31m end', () => hostile());\r\n" "$W" > tests/h.spec.js
printf 'hostile(); // x\n' > 'src/with space é.js'
printf 'hostile(); // x\nlateradded();\n' > './-dash.js'
printf 'hostile\0hostile\n' > src/bin.dat
git add -A; git commit -q -m hostile
printf '++ function notaheader() {}\nfunction lateradded() {}\nfunction hostile(a) {}\n' > src/h.js
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
[[ ! -e "$W/PWNED" ]] || fail "a title reached a shell"
absent "$out" '`'; [[ "$out" != *$'\033'* && "$out" != *$'\r'* ]] || fail "a control character was printed"
assert_contains "$out" 'src/with space é.js: hostile:1'
assert_contains "$out" '  -dash.js: hostile:1'; assert_contains "$out" 'lateradded:2'   # found only if the ++ line was not read as a file header
absent "$out" "bin.dat"
awk 'length($0) > 200 { bad = 1 } END { exit bad }' <<< "$out" || fail "a line over 200 bytes"
: > "$W/victim"; ln -s "$W/victim" "$W/link.tsv"
run --base HEAD --tsv "$W/link.tsv"; assert_eq 1 "$code"; assert_contains "$err" "symlink"
[[ ! -s "$W/victim" ]] || fail "written through a symlink"

# 5b. a committed symlink is never opened: a link to an endless device and one to a file outside the checkout (security review)
git checkout -q .
printf 'const zz = document.getElementById("zzsecret");\n' > "$W/outside.js"
ln -s /dev/zero src/zero; ln -s "$W/outside.js" src/link.js; git add -A; git commit -q -m links
printf 'function hostile(c) {}\n' > src/h.js; rm src/link.js src/zero; ln -s /dev/zero src/zero; ln -s /dev/zero src/link.js
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"; assert_contains "$out" "hostile:"; absent "$out" "zzsecret"
absent "$out" "scan stopped"
git checkout -q .

# 6. --plan: backticked identifiers, ids, classes and routes; paths, options and commands are skipped (C6)
git checkout -q .
printf 'Use `saveDraft` and `#cx-text`; run `LC_ALL=C` and `--names` from `tools/x.sh`.\n' > "$W/plan.txt"
run --plan "$W/plan.txt"; assert_eq 0 "$code"
assert_contains "$out" "saveDraft:"; assert_contains "$out" "cx-text:"; absent "$out" "LC_ALL"
printf 'Change `--names` and `tools/x.sh`.\n' > "$W/plan.txt"
run --plan "$W/plan.txt"; assert_eq "callers: the plan names no function, id or route" "$out"

# 7. `sprint callers` lists committed and uncommitted changes; the checklist names it (C6)
grep -qF 'sprint callers <id>' "$ROOT/skills/sprint/reference/start-checklist.md" || fail "start-checklist.md does not name sprint callers"
git update-ref "refs/remotes/origin/$(git rev-parse --abbrev-ref HEAD)" HEAD   # the gates' base
id="$("$SPRINT" start "Callers" | awk '/Sprint started:/ { print $3 }')"
t=".tickets/$id"
sed -i.bak 's/function saveDraft(x)/function saveDraft(x, y)/' src/app.js; rm src/app.js.bak; git add src/app.js; git commit -q -m committed
printf 'function hostile(b) {}\n' > src/h.js
out="$("$SPRINT" callers "$id")"
assert_contains "$out" "saveDraft:"; assert_contains "$out" "hostile:"
assert_grep $'^saveDraft\tfn\tsrc/other\.js\t1$' "$t/evidence/callers.tsv"
git checkout -q .

# 8. gate-done writes one gate.finding per tagged finding, once per report (C10, C11)
printf '# Plan\n\n## Sign-off\nTier: high-risk | Risk: x\n\n- [x] Plan approved\n\n## Approach\nx\n' > "$t/plan.md"; pin_plan "$t/plan.md"
close_ready "$t"
"$SPRINT" gate-prompt "$id" reviewer >/dev/null 2>&1 || fail "gate-prompt reviewer failed: $("$SPRINT" gate-prompt "$id" reviewer 2>&1 | tail -3)"
cat > "$t/review-notes.md" <<'EOF'
# Review Notes
Model: sonnet (Admin Reviewer default, claude)
Changed files: src/app.js
## Findings
Correctness: src/other.js:1 — still passes one argument [severity: high · confidence: high · class: missed-caller]
Correctness: src/other.js:99 — same file, other line [severity: low · confidence: high · class: missed-caller]
Correctness: src/def.js:1 — not in the list [severity: low · confidence: high · class: missing-test]
Scope creep: no tracked file named, ../../etc/passwd:3 [severity: low · confidence: high · class: not-a-class]
Visual regression: none — checked no UI files changed, src/app.js:1
Dead code: none — checked no code orphaned, src/app.js:1
Unnecessary complexity: none — checked one function, src/app.js:1
Standards violations: none — checked efficiency.md, src/app.js:1
## Triage
Act On: none
Consider: none
Noted: none
Dismissed: none
## Verdict
YES
fine
EOF
events() { cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"gate.finding"' || true; }
gd() { "$SPRINT" gate-done "$id" reviewer --tokens 1 --tool-uses 1 --minutes 1; }
# a report the close refuses logs nothing, so its correction is not logged twice
cp "$t/review-notes.md" "$W/good"; grep -v '^Dead code:' "$W/good" > "$t/review-notes.md"
gd >/dev/null 2>&1 && fail "gate-done passed a report with no Dead code line"
assert_eq "" "$(events)"; [[ ! -e "$t/gate-findings.reviewer.sum" ]] || fail "a refused report left a marker"
cp "$W/good" "$t/review-notes.md"
gd >/dev/null || fail "gate-done failed"
assert_eq 4 "$(events | wc -l | tr -d ' ')"
assert_contains "$(events | sed -n 1p)" '"class":"missed-caller","file":"src/other.js","line":"1","listed":"line"'
assert_contains "$(events | sed -n 2p)" '"listed":"file"'
assert_contains "$(events | sed -n 3p)" '"listed":"no"'
assert_contains "$(events | sed -n 4p)" '"class":"unknown"'
absent "$(events | sed -n 4p)" '"file"'; absent "$(events | sed -n 4p)" '"listed"'
absent "$(events)" "still passes"
gd >/dev/null 2>&1 || fail "the repeated gate-done failed"
assert_eq 4 "$(events | wc -l | tr -d ' ')"
# the marker in the ticket folder trips neither the next gate nor the artifact check
"$SPRINT" gate-prompt "$id" evaluator >/dev/null 2>"$W/err" || fail "gate-prompt evaluator after the marker: $(tail -3 "$W/err")"
absent "$("$SPRINT" validate "$id" 2>&1 || true)" "gate-findings"

# 9. a missing list leaves listed out; an incomplete one too
sed -i.bak 's/^fine$/fine again/' "$t/review-notes.md"; rm "$t/review-notes.md.bak"
printf '# incomplete\nsaveDraft\tfn\tsrc/other.js\t1\n' > "$W/inc"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$t/review-notes.md" --role reviewer --table "$TOOLS_DIR/finding-classes.tsv" --root "$project" --callers "$W/inc" | sed -n 1p)"
assert_eq $'missed-caller\x1fsrc/other.js\x1f1\x1f' "$got"
grep -q '^missed-caller' "$TOOLS_DIR/finding-classes.tsv" || fail "missed-caller is not a finding class"
grep -qF 'missed-caller' "$ROOT/skills/sprint/reference/review.md" && grep -qF 'missed-caller' "$ROOT/skills/sprint/reference/eval.md" || fail "a gate doc does not name missed-caller"

# 10. an evaluator report's numbered findings are logged the same way (C10)
printf 'evaluator-run-id: 1-1\n\n## Findings\n1. src/other.js:1 still passes one argument [class: missed-caller]\n' > "$W/eval.md"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$W/eval.md" --role evaluator --table "$TOOLS_DIR/finding-classes.tsv" --root "$project")"
assert_eq $'missed-caller\x1fsrc/other.js\x1f1\x1f' "$got"

echo "callers: OK"
