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

# 5c. what git hides or the finder cannot read is said, never a silent "no callers" (C2, C4)
git checkout -q .
printf 'function loadcfg() { :; }\nloadcfg --caller\nx=1\n' > src/hunk.sh
printf 'function binfn() {}\n' > src/bin.js; printf 'function quoted() {}\n' > 'src/q"u.js'; printf 'function quotedref() {}\n' > src/qr.js; printf 'quotedref();\n' > 'src/r"r.js'
printf 'function Ptrname() {}\nfunction dashfn() {}\n' > src/word.js; printf 'Ptrname->count;\nx = dashfn-1;\necho $Ptrname;\n' > src/word.php
git add -A; git commit -q -m hidden
git config diff.interHunkContext 50
printf 'function loadcfg() { true; }\nloadcfg --caller\nx=2\n' > src/hunk.sh
echo 'src/bin.js -diff' > .gitattributes
printf 'function binfn(a) {}\n' > src/bin.js; printf 'function quoted(a) {}\n' > 'src/q"u.js'; printf 'function quotedref(a) {}\n' > src/qr.js
printf 'function Ptrname(a) {}\nfunction dashfn(a) {}\n' > src/word.js; printf '#!/bin/sh\nhostile() { :; }\n' > src/newtool
run --base HEAD; assert_eq 0 "$code"
assert_contains "$out" "src/hunk.sh: loadcfg:2"
assert_contains "$out" 'src/r"r.js: quotedref:1'
assert_contains "$out" "hostile:"   # named by an untracked script with no extension
assert_contains "$out" "src/word.php: Ptrname:1,3 dashfn:2"
unscanned="$(grep '^  not scanned:' <<< "$out")"; assert_contains "$unscanned" "src/bin.js"; assert_contains "$unscanned" 'src/q"u.js'; absent "$unscanned" '\"'
git config --unset diff.interHunkContext; git checkout -q .; rm .gitattributes src/newtool

# 5d. long lines: name reading skips them and says so, and the time cap still bounds the scan (C5)
mkdir -p zz; awk 'BEGIN { s = "a."; while (length(s) < 40000) s = s s; for (i = 0; i < 600; i++) print s }' > zz/long.js; git add -A; git commit -q -m long
printf 'function hostile(d) {}\n' > src/h.js
CANON_CALLERS_MAX_S=1 run --base HEAD; assert_contains "$out" "scan stopped at 1 s"
git checkout -q .; awk 'BEGIN { for (i = 0; i < 2000; i++) printf "o.abc;"; print "" }' > zz/long.js
run --base HEAD; assert_contains "$out" "not scanned: zz/long.js (long line)"
git checkout -q .; git rm -q zz/long.js; git commit -q -m nolong

# 5e. every printed line fits, every unscanned file is named, direction and C1 controls are dropped (C4, C8)
for i in $(seq 12); do echo x > "src/a-rather-long-file-name-number-$i.json"; done
longname="$(printf 'n%.0s' $(seq 300))"; printf 'function %s() {}\n' "$longname" > src/ln.js; for i in $(seq 21); do echo "$longname();"; done > src/lnuse.js
printf 'function ctlfn() {}\n' > src/ctl.js; printf "test('a\302\233b\342\200\256c', () => ctlfn());\n" > tests/ctl.spec.js
git add -A; git commit -q -m wide
for i in $(seq 12); do echo y > "src/a-rather-long-file-name-number-$i.json"; done
printf 'function %s(a) {}\n' "$longname" > src/ln.js; printf 'function ctlfn(a) {}\n' > src/ctl.js
run --base HEAD; assert_eq 0 "$code"
awk 'length($0) > 200 { bad = 1 } END { exit bad }' <<< "$out" || fail "a line over 200 bytes: $out"
for i in $(seq 12); do assert_contains "$out" "number-$i.json"; done
assert_contains "$out" 'tests/ctl.spec.js "abc": ctlfn:1'
git checkout -q .

# 5f. no list is written through a symlinked folder, and a run that dies leaves no earlier list (C9)
mkdir "$W/real"; ln -s "$W/real" "$W/linkdir"
run --base HEAD --tsv "$W/linkdir/l.tsv"; assert_eq 1 "$code"; assert_contains "$err" "symlink"
mkdir -p "$W/real/sub"; run --base HEAD --tsv "$W/linkdir/sub/l.tsv"; assert_eq 1 "$code"
[[ ! -e "$W/real/l.tsv" && ! -e "$W/real/sub/l.tsv" ]] || fail "written through a symlinked folder"
echo stale > "$W/stale.tsv"; TMPDIR="$W/nowhere" run --base HEAD --tsv "$W/stale.tsv"; [[ "$code" != 0 && ! -e "$W/stale.tsv" ]] || fail "a dead run left an earlier list"

# 5g. a newline in a name, a folder swapped for a symlink, nested control sequences (C8)
git checkout -q .
mkdir -p sw; printf 'hostile();\n' > sw/in.js; printf 'hostile();\n' > "$(printf 'nl\nname.js')"
printf "test('a\302\302\233\233b', () => ctlfn());\n" > tests/ctl.spec.js; git add -A; git commit -q -m shapes
rm -r sw; mkdir "$W/out-sw"; printf 'hostile();\nhostile();\n' > "$W/out-sw/in.js"; ln -s "$W/out-sw" sw
printf 'function hostile(e) {}\n' > src/h.js; printf 'function ctlfn(b) {}\n' > src/ctl.js
run --base HEAD; assert_eq 0 "$code"
assert_contains "$out" "nl?name.js"; absent "$out" "sw/in.js:"; assert_contains "$out" 'tests/ctl.spec.js "ab": ctlfn:1'
rm sw; git checkout -q .; git rm -q "$(printf 'nl\nname.js')"; git commit -q -m nonl

# 5h. colour config, a dirty tree under --head, a typed const, CRLF CSS, direction marks (C2, C4, C8)
git checkout -q .
printf 'function targetfn() {}\n' > src/t.js; printf 'a\nb\nold\ntargetfn();\n' > src/tu.js
printf 'export const loadAll: Loader = () => 1;\n' > src/l.ts; printf 'loadAll();\n' > src/lu.ts
printf '.zed-old,\r\n.zed-two { }\r\n' > src/z.css; printf '<i class="zed-one">\n' > src/z.html
printf "test('a\342\200\217\330\234b', () => targetfn());\n" > tests/ctl.spec.js; git add -A; git commit -q -m five-h
printf 'function targetfn(a) {}\n' > src/t.js; printf 'a\nb\nNEW\ntargetfn();\n' > src/tu.js
printf 'export const loadAll: Loader = () => 2;\n' > src/l.ts; printf '.zed-one,\r\n.zed-two { color: red }\r\n' > src/z.css
git add -A; git commit -q -m change
git config color.ui always; sed -i.bak 1d src/tu.js; rm src/tu.js.bak
run --base HEAD~1 --head HEAD; assert_eq 0 "$code"
assert_contains "$out" "src/tu.js: targetfn:3"; assert_contains "$out" "src/lu.ts: loadAll:1"; assert_contains "$out" "src/z.html: zed-one:1"
assert_contains "$out" 'tests/ctl.spec.js "ab": targetfn:1'
git config --unset color.ui; git checkout -q .
mkdir -p vendor; printf 'function loadAll() {}\n' > vendor/untracked.js
run --base HEAD; assert_eq "callers: no names found in the diff" "$out"   # an untracked vendored file gives no names
rm -r vendor

# 5i. a diff that cannot read a blob is a failure, though the file names can still be listed; bad arguments are refused (C4, C8)
git checkout -q .
run --base -O; assert_eq 2 "$code"
run --base HEAD --max-lines 1x; assert_eq 2 "$code"
rc=0; "$SPRINT" callers '../x' >/dev/null 2>"$W/err" || rc=$?; assert_eq 2 "$rc"; grep -q '^usage:' "$W/err" || fail "sprint callers accepted a path as a ticket id"
git init -q "$W/broken"; cd "$W/broken"
printf 'function gone() {}\n' > a.js; git add -A; git -c user.name=t -c user.email=t@e commit -q -m one
blob="$(git rev-parse HEAD:a.js)"; printf 'function gone(a) {}\n' > a.js; git -c user.name=t -c user.email=t@e commit -q -am two
rm -f ".git/objects/${blob:0:2}/${blob:2}"
run --base HEAD~1 --head HEAD; assert_eq 1 "$code"; assert_eq "" "$out"; assert_contains "$err" "git diff failed"
cd "$project"

# 5j. the recognised definition, id and class forms (C2)
git checkout -q .
printf 'export enum Colour { a }\nexport const enum Kinds { b }\nexport abstract class Shape {}\ndeclare function declared(): void;\nfunction* generated() {}\n' > src/forms.ts
printf 'const a = <div className="my-card" />;\nconst b = "<p class=\x27solo-box\x27 id=\x27solo-id\x27>";\n' > src/forms.jsx
printf 'functionBeta()\n{\n  :\n}\ndash-name() { :; }\n' > src/forms.sh
printf 'Colour; Kinds; Shape; declared; generated;\nmy-card solo-box solo-id\nfunctionBeta\ndash-name\n' > src/forms-use.js
git add -A; git commit -q -m forms
sed -i.bak 's/$/ /' src/forms.ts src/forms.jsx src/forms.sh; rm src/forms.*.bak
printf 'functionBeta() \n{\n  :\n}\ndash-name() { :; } \n' > src/forms.sh
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
for n in Colour Kinds Shape declared generated functionBeta dash-name; do assert_eq "$([[ $n == functionBeta ]] && echo 3 || { [[ $n == dash-name ]] && echo 4 || echo 1; })," "$(row "$n" fn src/forms-use.js)"; done
for n in my-card solo-box solo-id; do assert_eq "2," "$(row "$n" sel src/forms-use.js)"; done
git checkout -q .

# 5k. the cap on reading untracked files marks the saved list too (C5, C9)
mkdir "$W/slow"; printf '#!/bin/sh\nfor a; do [ "$a" = --no-index ] && sleep 1.2; done\nexec %s "$@"\n' "$(command -v git)" > "$W/slow/git"; chmod +x "$W/slow/git"
for i in 1 2 3 4; do echo x > "untracked$i.js"; done
PATH="$W/slow:$PATH" CANON_CALLERS_MAX_S=1 run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$out" "scan stopped at 1 s"; assert_eq "# incomplete" "$(head -n 1 "$W/tsv")"
rm untracked[1-4].js

# 5l. routes with parameters, indented definitions, and the other promised spellings (C2)
git checkout -q .
printf 'fetch(`/api/tickets/${t.id}/shut`);\nmux.Handle("POST /api/sessions/{id}/resume", h)\napp.get("/api/users/:uid/rename", f)\nfetch(`/api/boards/purge${qs}`);\nfetch(`/api/items/${id}`);\n' > src/routes.js
printf 'namespace N {\n  export class Inner {}\n  interface Shape2 {}\n  type Alias = string;\n  let render2 = () => 1;\n  function nested2() {}\n  const local2 = list.map(i => i);\n}\nvar legacy = 1;\n' > src/indent.ts
printf 'def pyfunc(a):\n    pass\n' > src/forms.py
printf 'func (s *S) GoMethod() {}\nfunc PlainGo() {}\n' > src/forms.go
printf 'class Plain {}\nfunction pick(k) { if (k === \x27z\x27) go(); }\nconst q = document.getElementById(\x27direct-id\x27);\nrun_it () # why\n' > src/plain.js
printf 'sh_fn () # why\n{ :; }\n' > src/plain.sh
printf 'Plain PlainGo direct-id sh_fn\npress(\x27z\x27);\n' > src/plain-use.js
printf 'shut resume rename purge items\nInner Shape2 Alias render2 legacy pyfunc GoMethod nested2 local2 idsel\n' > src/more-use.js
printf '#idsel { }\n' > src/ids.css
git add -A; git commit -q -m spellings
sed -i.bak 's/$/ /' src/routes.js src/indent.ts src/forms.py src/forms.go src/plain.js; rm src/*.bak; printf 'sh_fn () # because\n{ :; }\n' > src/plain.sh; printf '#idsel { color: red }\n' > src/ids.css
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
for n in shut resume rename purge items; do assert_eq "1," "$(row "$n" route src/more-use.js)"; done
assert_eq "2," "$(row idsel sel src/more-use.js)"; assert_eq "" "$(row local2 fn src/more-use.js)"
for n in Inner Shape2 Alias render2 legacy pyfunc GoMethod nested2; do assert_eq "2," "$(row "$n" fn src/more-use.js)"; done
for n in Plain PlainGo sh_fn; do assert_eq "1," "$(row "$n" fn src/plain-use.js)"; done
assert_eq "1," "$(row direct-id sel src/plain-use.js)"; assert_eq "2," "$(row z key src/plain-use.js)"
absent "$out" "tickets"; absent "$out" "sessions"; absent "$out" "boards"
git checkout -q .
printf 'Change `/api/tickets/{id}/shut`.\n' > "$W/plan.txt"; run --plan "$W/plan.txt"; assert_contains "$out" "shut:"

echo stale > "$W/stale.tsv"; run --base "" --tsv "$W/stale.tsv"; [[ "$code" == 2 && ! -e "$W/stale.tsv" ]] || fail "a run with no base left an earlier list"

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
ref="refs/remotes/origin/$(git rev-parse --abbrev-ref HEAD)"; at="$(git rev-parse "$ref")"; git update-ref -d "$ref"
"$SPRINT" callers "$id" >/dev/null 2>&1 && fail "sprint callers ran with no baseline"
[[ ! -e "$t/evidence/callers.tsv" ]] || fail "no baseline left an earlier list"
git update-ref "$ref" "$at"
mkdir "$W/elsewhere"; mv "$t" "$W/elsewhere/t"; ln -s "$W/elsewhere/t" "$t"; rm -rf "$W/elsewhere/t/evidence"
"$SPRINT" callers "$id" >/dev/null 2>&1 && fail "sprint callers ran in a symlinked ticket folder"
[[ ! -e "$W/elsewhere/t/evidence/callers.tsv" ]] || fail "written through a symlinked ticket folder"
rm "$t"; mv "$W/elsewhere/t" "$t"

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
graded="$(sed -n 's/^head=//p' "$t/gate-snapshot.txt")"; [[ "$graded" =~ ^[0-9a-f]{40}$ ]] || fail "the snapshot holds no head"
gd >/dev/null 2>&1 && fail "gate-done passed a report with no Dead code line"
assert_eq "" "$(events)"; [[ ! -e "$t/gate-findings.reviewer.sum" ]] || fail "a refused report left a marker"
cp "$W/good" "$t/review-notes.md"
git commit -q --allow-empty -m "after the review"   # t-9588: a later commit does not change the commit the reviewer read
printf 'saveDraft\tfn\tsrc/other.js\t1\n' > "$t/evidence/callers-seen.tsv"   # t-ec73: the builder's own list
gd >/dev/null || fail "gate-done failed"
assert_eq 4 "$(events | grep -cF "\"head\":\"$graded\"")"
assert_eq 4 "$(events | wc -l | tr -d ' ')"
one="$(events | sed -n 1p)"; assert_contains "$one" '"class":"missed-caller","file":"src/other.js"'; assert_contains "$one" '"line":"1","listed":"line"'; assert_contains "$one" '"seen":"line"'
assert_contains "$(events | sed -n 2p)" '"seen":"file"'; assert_contains "$(events | sed -n 3p)" '"seen":"no"'; absent "$(events | sed -n 4p)" '"seen"'
rm "$t/evidence/callers-seen.tsv"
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

# t-9588: a snapshot of another role gives no head, and an older canon-go still gets the finding
"$SPRINT" gate-prompt "$id" evaluator >/dev/null 2>&1 || fail "gate-prompt evaluator failed"
rm "$t/gate-findings.reviewer.sum"; : > "$W/before"; events > "$W/before"
"$SPRINT" gate-done "$id" reviewer --tokens 1 --tool-uses 1 --minutes 1 >/dev/null 2>&1 || fail "gate-done on the evaluator's snapshot failed"
new="$(events | tail -n +"$(( $(wc -l < "$W/before") + 1 ))")"; assert_contains "$new" '"class":"missed-caller"'; absent "$new" '"head"'
"$SPRINT" gate-prompt "$id" reviewer >/dev/null 2>&1 || fail "gate-prompt reviewer failed"
rm "$t/gate-findings.reviewer.sum"; events > "$W/before"
SPRINT_CHECK_BIN="$(old_schema_board "$W")" "$SPRINT" gate-done "$id" reviewer --tokens 1 --tool-uses 1 --minutes 1 >/dev/null 2>&1 || fail "gate-done with an older canon-go failed"
new="$(events | tail -n +"$(( $(wc -l < "$W/before") + 1 ))")"; assert_contains "$new" '"class":"missed-caller"'; absent "$new" '"head"'
# a canon-go without --seen is not handed it, and still writes the findings
printf '#!/usr/bin/env bash\nfor a in "$@"; do [[ "$a" != --seen ]] || exit 2; done\n"%s" "$@" | sed "s/ \\[--seen <tsv>\\]//"\nexit "${PIPESTATUS[0]}"\n' "$SPRINT_CHECK_BIN" > "$W/noseen"; chmod +x "$W/noseen"
rm "$t/gate-findings.reviewer.sum"; events > "$W/before"
SPRINT_CHECK_BIN="$W/noseen" "$SPRINT" gate-done "$id" reviewer --tokens 1 --tool-uses 1 --minutes 1 >/dev/null 2>&1 || fail "gate-done with a canon-go without --seen failed"
new="$(events | tail -n +"$(( $(wc -l < "$W/before") + 1 ))")"; [[ "$new" == *'"class":"missed-caller"'* ]] || fail "a canon-go without --seen lost the finding"

# a gate prompt with no baseline leaves no earlier list either (C9)
git update-ref -d "$ref"; mkdir -p "$t/evidence"; echo stale > "$t/evidence/callers.tsv"
"$SPRINT" gate-prompt "$id" evaluator >/dev/null 2>&1 || true
[[ ! -e "$t/evidence/callers.tsv" ]] || fail "gate-prompt with no baseline left an earlier list"
git update-ref "$ref" "$at"

# 9. a missing list leaves listed out; an incomplete one too
sed -i.bak 's/^fine$/fine again/' "$t/review-notes.md"; rm "$t/review-notes.md.bak"
printf '# incomplete\nsaveDraft\tfn\tsrc/other.js\t1\n' > "$W/inc"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$t/review-notes.md" --role reviewer --table "$TOOLS_DIR/finding-classes.tsv" --root "$project" --callers "$W/inc" | sed -n 1p)"
assert_eq $'missed-caller\x1fsrc/other.js\x1f1\x1f' "$got"
grep -q '^missed-caller' "$TOOLS_DIR/finding-classes.tsv" || fail "missed-caller is not a finding class"
grep -qF 'missed-caller' "$ROOT/skills/sprint/reference/review.md" && grep -qF 'missed-caller' "$ROOT/skills/sprint/reference/eval.md" || fail "a gate doc does not name missed-caller"

# 9b. a list past the report limit is still read, and a FIFO marker never hangs gate-done (C10)
{ for i in $(seq 9000); do printf 'common\tfn\tsome/long/path/number/%s.js\t0\n' "$i"; done; printf 'saveDraft\tfn\tsrc/other.js\t1\n'; } > "$W/big"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$t/review-notes.md" --role reviewer --table "$TOOLS_DIR/finding-classes.tsv" --root "$project" --callers "$W/big" | sed -n 1p)"
assert_eq $'missed-caller\x1fsrc/other.js\x1f1\x1fline' "$got"
rm "$t/gate-findings.reviewer.sum"; mkfifo "$t/gate-findings.reviewer.sum"
gd >/dev/null 2>&1 || fail "gate-done failed with a FIFO marker"
rm "$t/gate-findings.reviewer.sum"

# 10. an evaluator report's numbered findings are logged the same way (C10)
printf 'evaluator-run-id: 1-1\n\n## Findings\n1. src/other.js:1 still passes one argument [class: missed-caller]\n' > "$W/eval.md"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$W/eval.md" --role evaluator --table "$TOOLS_DIR/finding-classes.tsv" --root "$project")"
assert_eq $'missed-caller\x1fsrc/other.js\x1f1\x1f' "$got"

# --- t-ec73: removed quoted text and numbers, the callers.listed event and the builder's saved list ---
# 11. text: each quote style in a test file; num: a line of a file the diff changes. Never: re-added, no letter, a backslash, short, a text
# only a test file removed, a number in an unchanged file or glued to a dot (C1)
cd "$project"; git checkout -q .
printf 'const A = "Close me"; const B = "Keep me"; const C = "---"; const D = "a\\nb"; const E = "no"; // limit 300\nconst F = `Tick tock`;\n' > src/txt.js
printf "const G = 'Single one';\n// 300 again\nv = id500;\n// 500 kept\n" >> src/txt.js
printf "x('Close me'); y(\"Single one\"); z(\`Tick tock\`);\nk('Keep me', '---', 'a\\\\nb', 'no');\nq('Only in test');\n" > tests/txt.spec.js
printf "w('Only in test');\n" > tests/txt2.spec.js
printf "limit 300\nold 1.300 v300\ny('Close me');\n" > src/unchanged.txt.js
git add -A; git commit -q -m texts
printf 'const B = "Keep me"; // limit 400\n// 300 again\n// 500 kept\n' > src/txt.js
sed -i.bak "s/q('Only in test');/q('other words');/" tests/txt.spec.js; rm tests/txt.spec.js.bak
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_eq "1," "$(row "'Close me'" text tests/txt.spec.js)"
assert_eq "1," "$(row "'Single one'" text tests/txt.spec.js)"
assert_eq "1," "$(row "'Tick tock'" text tests/txt.spec.js)"
assert_eq "" "$(row "'Keep me'" text tests/txt.spec.js)"
assert_eq "" "$(row "'Only in test'" text tests/txt2.spec.js)"
absent "$out" "'---'"; absent "$out" "'a"; absent "$out" "'no'"
assert_eq "" "$(row 300 num src/unchanged.txt.js)"; absent "$out" "unchanged.txt.js"
absent "$out" "v300"
absent "$out" " 500:"   # digits inside a word are not a number
assert_eq "" "$(row "'Close me'" text src/unchanged.txt.js)"   # a removed text is looked up in test files only
assert_contains "$out" "src/txt.js: 300:2"
awk -F'\t' '!/^#/ && NF != 4 { bad = 1 } END { exit bad }' "$W/tsv" || fail "a saved row has not 4 columns: $(cat "$W/tsv")"
git checkout -q .
# what a hunk adds back, or is too short, too long, escaped or part of a word, is not listed; a test file's own removal is not looked up
long="$(printf 'z%.0s' $(seq 81))"
printf 'const A = "kept text"; const n = 4321; const G = "gone text";\nconst B = "qx"; const C = "%s"; const D = 42; const F = 6789px; const H = "back\\slash";\n// 4321 42 6789\n' "$long" > src/lim.js
printf 'f("kept text", "qx", "%s", "back\\slash");\ng("gone text"); h("gone text");\n' "$long" > tests/lim.spec.js
printf 'ok("spec only text");\n' > tests/lim2.spec.js; printf 'ok("spec only text");\n' > tests/lim3.spec.js
git add -A; git commit -q -m limits
printf 'const A2 = "kept text"; const n2 = 4321;\nconst Z = 1;\n// 4321 42 6789\n' > src/lim.js; : > tests/lim2.spec.js
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
[[ "$(row "'gone text'" text tests/lim.spec.js)" == "2," ]] || fail "one line listed twice, or not at all: $out"
[[ -z "$(row "'kept text'" text tests/lim.spec.js)" ]] || fail "an added-back text was listed"
absent "$out" " 4321:"
[[ "$out" != *"'qx'"* ]] || fail "a 2-letter text was listed"
[[ "$out" != *zzzz* ]] || fail "a text over 80 was listed"
[[ "$out" != *slash* ]] || fail "a text with a backslash was listed"
[[ "$out" != *" 42:"* ]] || fail "a 2-digit number was listed"
[[ "$out" != *" 6789:"* ]] || fail "digits followed by letters were listed"
[[ "$out" != *"spec only text"* ]] || fail "a test file's own removal was looked up"
git checkout -q .; git rm -qf src/lim.js tests/lim.spec.js tests/lim2.spec.js tests/lim3.spec.js; git commit -q -m nolim

# a key comparison in a test file is not a name
printf 'x();\n' > tests/k.spec.js; git add -A; git commit -q -m key
printf "if (k === 'q') x();\n" > tests/k.spec.js; run --base HEAD; assert_eq "callers: no names found in the diff" "$out" "a test file's key comparison"
git checkout -q .; git rm -qf tests/k.spec.js; git commit -q -m nokey

# 12. the limits hold for the new kinds: over 20 uses is a count, the time cap marks the list, no backtick or long line (C2)
printf 'const A = "often `said` here";\n' > src/often.js; for i in $(seq 21); do echo "f('often \`said\` here'); // $i"; done > tests/often.spec.js
printf 'const B = "%s";\n' "$(printf 'w%.0s' $(seq 70))" >> src/often.js; printf "g('%s');\n" "$(printf 'w%.0s' $(seq 70))" >> tests/often.spec.js
git add -A; git commit -q -m often; : > src/often.js
run --base HEAD --tsv "$W/tsv"; assert_eq 0 "$code"
assert_contains "$out" "too common to list: 'often said here' (21 references)"
absent "$out" '`'
awk 'length($0) > 200 { bad = 1 } END { exit bad }' <<< "$out" || fail "a line over 200 bytes"
CANON_CALLERS_MAX_S=0 run --base HEAD --tsv "$W/tsv"; assert_eq "# incomplete" "$(head -n 1 "$W/tsv")"
git checkout -q .
# a large diff stays inside the cap: thousands of removed texts against thousands of test lines (a lookup per text stops here)
awk 'BEGIN { for (i = 0; i < 4000; i++) print "const v" i " = \"removed text " i "\";" }' > src/bulk.js
awk 'BEGIN { for (i = 0; i < 8000; i++) print "expect(\"some other string " i "\");"; print "expect(\"removed text 7\");" }' > tests/bulk.spec.js
git add -A; git commit -q -m bulk; : > src/bulk.js
CANON_CALLERS_MAX_S=3 run --base HEAD; assert_eq 0 "$code"; absent "$out" "scan stopped"; assert_contains "$out" "'removed text 7':8001"
git checkout -q .; git rm -q src/bulk.js tests/bulk.spec.js; git commit -q -m nobulk

# a line of escaped quotes with no closer must not stall a sprint's first commit (the names pass has no clock)
awk 'BEGIN { l = "\""; for (i = 0; i < 2490; i++) l = l "\\\""; for (j = 0; j < 10; j++) print l }' > src/esc.js; git add src/esc.js
began=$SECONDS; run --base HEAD; assert_eq 0 "$code"; (( SECONDS - began < 6 )) || fail "escaped quotes took $((SECONDS - began)) s"
git rm -qf src/esc.js

printf 'x = "only in a python test"\n' > test_thing.py; printf 'ok("only in a python test");\n' > tests/py.spec.js
git add -A; git commit -q -m pytest; : > test_thing.py; run --base HEAD; assert_eq 0 "$code"; absent "$out" "'only in a python test'"
git checkout -q .; git rm -qf test_thing.py tests/py.spec.js; git commit -q -m nopytest

# 13. sprint callers writes one by-hand event with the counts of the list's first line, in a repo with odd file names (C8, C9)
listed() { cat "$CANON_HOME"/events/*.jsonl 2>/dev/null | grep -F '"kind":"callers.listed"' || true; }
field() { sed -n "s/.*\"$2\":\"\([^\"]*\)\".*/\1/p" <<< "$1"; }
rm -f "$CANON_HOME"/events/*.jsonl
printf 'function oddfn() {}\n' > src/odd.js
for f in "src/a b.js" "src/q'x é.js" "tests/o dd.spec.js"; do printf 'oddfn();\n' > "$f"; done
git add -A; git commit -q -m odd; git update-ref "$ref" HEAD
printf 'function oddfn(a) {}\n' > src/odd.js
out="$("$SPRINT" callers "$id")"; ev="$(listed)"; assert_eq 1 "$(grep -c . <<< "$ev")"
assert_eq "by-hand" "$(field "$ev" when)"; assert_eq "listed" "$(field "$ev" result)"
head1="${out%%$'\n'*}"; assert_eq "callers: $(field "$ev" names) names from the diff; $(field "$ev" places) references outside it in 3 files, $(field "$ev" tests) tests" "$head1"
assert_eq "1 3 0" "$(field "$ev" names) $(field "$ev" places) $(field "$ev" tests)"
[[ "$(field "$ev" ms)" =~ ^[0-9]+$ ]] || fail "ms is not digits: $ev"
for k in names places tests ms; do [[ "$(field "$ev" $k)" =~ ^[0-9]+$ ]] || fail "$k is not digits: $ev"; done
absent "$ev" "odd.js"; absent "$ev" "oddfn"
[[ -f "$t/evidence/callers-seen.tsv" ]] || fail "a by-hand run kept no list for seen"
git checkout -q .
# only a too-common name and no place is `listed`, not `none`
printf 'function busyfn() {}\n' > src/busy.js; for i in $(seq 21); do echo "busyfn(); // $i"; done > src/busyuse.js
git add -A; git commit -q -m busy; git update-ref "$ref" HEAD
printf 'function busyfn(a) {}\n' > src/busy.js; rm -f "$CANON_HOME"/events/*.jsonl; "$SPRINT" callers "$id" >/dev/null
assert_eq "listed 0" "$(field "$(listed)" result) $(field "$(listed)" places)" "too common only"
git checkout -q .
# a referencing file named like the time-cap line leaves the result `listed`
printf 'oddfn();\n' > 'scan stopped at x.js'; git add 'scan stopped at x.js'; git commit -q -m named; git update-ref "$ref" HEAD
printf 'function oddfn(a) {}\n' > src/odd.js; rm -f "$CANON_HOME"/events/*.jsonl; "$SPRINT" callers "$id" >/dev/null
assert_eq "listed 4" "$(field "$(listed)" result) $(field "$(listed)" places)"
git checkout -q .
rm -f "$CANON_HOME"/events/*.jsonl; "$SPRINT" callers "$id" >/dev/null; ev="$(listed)"; assert_eq "none 0 0 0" "$(field "$ev" result) $(field "$ev" names) $(field "$ev" places) $(field "$ev" tests)"
# 14. a failing scanner or no baseline: exit 1 as before, one `failed` event, and the earlier list is gone (C8, C10)
nc="$W/broken-tools"; cp -R "$TOOLS_DIR" "$nc"; printf '#!/usr/bin/env bash\necho "callers: boom" >&2\nexit 1\n' > "$nc/callers.sh"
for how in scanner baseline; do
  "$SPRINT" callers "$id" >/dev/null; [[ -f "$t/evidence/callers-seen.tsv" ]] || fail "no list to remove"
  rm -f "$CANON_HOME"/events/*.jsonl; code=0
  if [[ $how == scanner ]]; then "$nc/sprint" callers "$id" >/dev/null 2>"$W/err" || code=$?
  else git update-ref -d "$ref"; "$SPRINT" callers "$id" >/dev/null 2>"$W/err" || code=$?; git update-ref "$ref" HEAD; fi
  assert_eq 1 "$code" "$how"; ev="$(listed)"; assert_eq 1 "$(grep -c . <<< "$ev")"; assert_eq "failed 0 0 0" "$(field "$ev" result) $(field "$ev" names) $(field "$ev" places) $(field "$ev" tests)"
  [[ ! -e "$t/evidence/callers-seen.tsv" ]] || fail "a failed by-hand run ($how) left the list for seen"
done
assert_grep "no git baseline" "$W/err"
# while a gate is open its own run prints and logs, and leaves the builder's list alone (C10)
"$SPRINT" callers "$id" >/dev/null; cp "$t/evidence/callers-seen.tsv" "$W/builder.tsv"; printf 'function oddfn(a) {}\n' > src/odd.js
: > "$t/gate-snapshot.txt.scope"; "$SPRINT" callers "$id" >/dev/null; rm "$t/gate-snapshot.txt.scope"
cmp -s "$W/builder.tsv" "$t/evidence/callers-seen.tsv" || fail "a run while a gate is open replaced the builder's list"
# a scope file a gate left behind stops counting after 2 h
: > "$t/gate-snapshot.txt.scope"; touch -t 202001010000 "$t/gate-snapshot.txt.scope"; "$SPRINT" callers "$id" >/dev/null; rm "$t/gate-snapshot.txt.scope"
cmp -s "$W/builder.tsv" "$t/evidence/callers-seen.tsv" && fail "a stale scope file froze the builder's list"
git checkout -q .
# a failed first-commit run removes it too, and so does a new sprint start
"$SPRINT" callers "$id" >/dev/null; rm -f "$t/evidence/callers-first-commit"
"$nc/sprint" callers --first-commit >/dev/null 2>&1 || fail "a failing first-commit run changed the exit code"
[[ -e "$t/evidence/callers-first-commit" && ! -e "$t/evidence/callers-seen.tsv" ]] || fail "a failed first-commit run left the list for seen"
"$SPRINT" callers "$id" >/dev/null; "$TOOLS_DIR/tkt" reopen "$id" >/dev/null; "$SPRINT" start "$id" >"$W/err" 2>&1 || fail "sprint start again: $(tail -3 "$W/err")"
[[ ! -e "$t/evidence/callers-seen.tsv" && ! -e "$t/evidence/callers-first-commit" ]] || fail "sprint start kept the saved list or the mark"

# the first-commit run and the removals never write or delete through a link; an unwritable mark is said
first() { "$SPRINT" callers --first-commit 2>&1 || fail "--first-commit changed the exit code"; }
rm -rf "$t/evidence/callers-first-commit"; mv "$t" "$W/tk"; ln -s "$W/tk" "$t"; first >/dev/null
[[ ! -e "$W/tk/evidence/callers-first-commit" ]] || fail "a mark was written through a symlinked ticket folder"
rm "$t"; mv "$W/tk" "$t"; mkdir -p "$t/evidence"; mv "$t/evidence" "$W/ev"; ln -s "$W/ev" "$t/evidence"; first >/dev/null
[[ ! -e "$W/ev/callers-first-commit" ]] || fail "a mark was written through a symlinked evidence folder"
printf 'keep\n' > "$W/ev/callers-seen.tsv"; "$SPRINT" callers "$id" >/dev/null 2>&1 && fail "a list was written through a symlinked evidence folder"
assert_eq "keep" "$(cat "$W/ev/callers-seen.tsv")"
rm "$t/evidence"; mv "$W/ev" "$t/evidence"; rm -f "$t/evidence/callers-first-commit"
ln -s "$W/nowhere" "$t/evidence/callers-first-commit"; first >/dev/null; [[ ! -e "$W/nowhere" ]] || fail "a mark was written through a link"
rm "$t/evidence/callers-first-commit"; mv "$t/evidence" "$W/ev"; : > "$t/evidence"
assert_contains "$(first)" "its first-commit mark cannot be written"
rm "$t/evidence"; mv "$W/ev" "$t/evidence"

# 15. gate.finding's seen is read from the builder's list, not the gates' (C10)
printf 'function oddfn(a) {}\n' > src/odd.js; "$SPRINT" callers "$id" >/dev/null; git checkout -q .
printf '# Review Notes\nModel: sonnet (Admin Reviewer default, claude)\nChanged files: src/odd.js\n## Findings\nCorrectness: src/a b.js:1 x [severity: low · confidence: high · class: missed-caller]\n' > "$W/seen.md"
printf 'evaluator-run-id: 1-1\n\n## Findings\n1. tests/txt2.spec.js:1 a [class: missed-caller]\n2. src/odd.js:1 b [class: missed-caller]\n' > "$W/seen-eval.md"
printf 'oddfn\tfn\ttests/txt2.spec.js\t1\n' > "$t/evidence/callers-seen.tsv"
printf 'oddfn\tfn\tsrc/odd.js\t1\n' > "$W/gates.tsv"
got="$("$SPRINT_CHECK_BIN" gate-findings --report "$W/seen-eval.md" --role evaluator --table "$TOOLS_DIR/finding-classes.tsv" --root "$project" --callers "$W/gates.tsv" --seen "$t/evidence/callers-seen.tsv")"
assert_eq $'missed-caller\x1ftests/txt2.spec.js\x1f1\x1fno\x1fline\nmissed-caller\x1fsrc/odd.js\x1f1\x1fline\x1fno' "$got"

# 16. t-e2cf: --tests names each reference on a real line of a test file with its case title; a joined title is none, and a
# title is written as it is in the source (the gate's list, never cut or cleaned)
git checkout -q .; git add -A; git commit -q -m before-tests --allow-empty
mkdir -p src tests; printf 'function hostfn() {}\n' > src/host.js
cat > tests/host.spec.js <<'EOF'
test('says "a" $(x) `y` | \'q\'', () => { hostfn(); });
test('joined ' + name, () => { hostfn(); });
test(`goes on
  here`, () => { hostfn(); });
EOF
git add src/host.js tests/host.spec.js; git commit -q -m host
sed -i.bak 's/()/(a)/' src/host.js; rm src/host.js.bak; git commit -q -am host2
run --base HEAD~1 --head HEAD --tests "$W/tests.tsv"; assert_eq 0 "$code" "$err"
want="$(cat <<'EOF'
tests/host.spec.js	1	says "a" $(x) `y` | \'q\'
tests/host.spec.js	2	
tests/host.spec.js	4	
EOF
)"
assert_eq "$want" "$(cat "$W/tests.tsv")"
# --answer: one cleaned line saved with HEAD and the place count, one event with counts only
git update-ref "refs/remotes/origin/$(git rev-parse --abbrev-ref HEAD)" HEAD~1
long="$(printf 'x%.0s' $(seq 400))"
out="$("$SPRINT" callers "$id" --answer "$(printf 'checked `a`\n\033b\342\200\256\302\205 %s' "$long")")" || fail "callers --answer failed: $out"
line="$(cat "$t/evidence/callers-answer.md")"
assert_eq 1 "$(wc -l < "$t/evidence/callers-answer.md" | tr -d ' ')"
assert_contains "$line" "$(git rev-parse HEAD) places="; assert_contains "$line" "checked a b xx"
absent "$line" '`'; absent "$line" $'\033'; absent "$line" $'\342\200\256'; absent "$line" $'\302\205'; (( ${#line} < 370 )) || fail "the answer was not cut at 300: ${#line}"
ev="$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"when":"answered"' | tail -n 1)"
assert_contains "$ev" '"kind":"callers.listed"'; absent "$ev" "checked"
if "$SPRINT" callers "$id" --answer "  " >/dev/null 2>&1; then fail "an empty answer was taken"; fi

echo "callers: OK"
