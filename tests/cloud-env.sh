#!/usr/bin/env bash
# t-9955: tools/cloud-env.sh owns the Claude cloud recipe. Protects `tkt cloud-env` (what a user pastes into the environment
# dialog), the doctor's `cloud` field (Factory › GitHub's Copy buttons) and docs/setup.md, which must show the same --go recipe.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
CE="$ROOT/tools/cloud-env.sh"

# Base vs --go: four base domains (getcanon.dev first: install.sh reads its release manifest), four more with --go;
# the Go toolchain block only with --go, between the install line and the tool wrappers.
assert_eq "getcanon.dev github.com raw.githubusercontent.com objects.githubusercontent.com" "$(bash "$CE" domains | paste -sd' ' -)"
assert_eq "8" "$(bash "$CE" domains --go | wc -l | tr -d ' ')"
assert_eq "go.dev dl.google.com proxy.golang.org sum.golang.org" "$(bash "$CE" domains --go | tail -4 | paste -sd' ' -)"
base="$(bash "$CE" script)"; go="$(bash "$CE" script --go)"
grep -q 'GOV=' <<< "$base" && fail "the base script carries the Go block"
grep -q 'GOV=' <<< "$go" || fail "the --go script lacks the Go block"
for s in "$base" "$go"; do
  assert_eq "#!/bin/bash" "$(head -1 <<< "$s")"
  assert_contains "$s" "https://getcanon.dev/install.sh | bash"
  assert_contains "$s" '"$HOME/.canon/current/agents" "$HOME/.canon/agents"'
  assert_contains "$s" 'the close will run on fallback agents'
  grep -q '|| true$' <<< "$(grep 'canon-reviewer' <<< "$s")" && fail "the agent copy still swallows failure with || true"
  assert_contains "$s" 'if ! command -v shellcheck >/dev/null 2>&1; then'
  assert_contains "$s" 'setup: shellcheck not installed (apt-get failed); pre-gate-check will skip its shellcheck step'
done

# t-f3d6: the shellcheck block under a stub PATH. apt-get fails and records its call: setup warns and goes on (exit 0 under
# set -e); with shellcheck already on PATH, apt-get is never called.
sc_run() { # $1 = stub dir (sets rc, err)
  local b; b="$(sed -n '/^if ! command -v shellcheck/,/^fi$/p' <<< "$base")"
  rc=0; err="$(PATH="$1" "$BASH" -c "set -e; $b" 2>&1 >/dev/null)" || rc=$?
}
stub="$(mktemp -d)"
printf '#!/bin/sh\necho called >> "%s/apt.calls"\nexit 1\n' "$stub" > "$stub/apt-get"; chmod +x "$stub/apt-get"
sc_run "$stub"; assert_eq 0 "$rc"
assert_eq "setup: shellcheck not installed (apt-get failed); pre-gate-check will skip its shellcheck step" "$err"
[[ -s "$stub/apt.calls" ]] || fail "shellcheck missing: apt-get was not called"
rm -f "$stub/apt.calls"; printf '#!/bin/sh\nexit 0\n' > "$stub/shellcheck"; chmod +x "$stub/shellcheck"
sc_run "$stub"; assert_eq 0 "$rc"; assert_eq "" "$err"
[[ ! -e "$stub/apt.calls" ]] || fail "shellcheck present: apt-get was called"
rm -rf "$stub"

# The setup tail under a fake HOME (tail_run sets rc and err): current/ layout, flat layout, neither (loud on stderr, exit 0, nothing copied).
tail_run() { # $1 = fake HOME
  local t; t="$(sed -n '/^mkdir -p "\$HOME\/.claude\/agents"$/,/^done$/p' <<< "$base")"
  rc=0; err="$(HOME="$1" bash -c "set -e; $t" 2>&1 >/dev/null)" || rc=$?
}
fh="$(mktemp -d)"
for lay in current/agents agents; do
  rm -rf "$fh/.canon" "$fh/.claude"; mkdir -p "$fh/.canon/$lay"; touch "$fh/.canon/$lay/canon-reviewer.md" "$fh/.canon/$lay/canon-evaluator.md" "$fh/.canon/$lay/canon-spec-checker.md"
  tail_run "$fh"; assert_eq 0 "$rc"; assert_eq "" "$err"
  [[ -f "$fh/.claude/agents/canon-reviewer.md" && -f "$fh/.claude/agents/canon-evaluator.md" && -f "$fh/.claude/agents/canon-spec-checker.md" ]] \
    || fail "$lay: agents not copied"
done
# t-f3d6: a release without the spec checker: named on stderr, the other two copied, exit 0
rm -rf "$fh/.canon" "$fh/.claude"; mkdir -p "$fh/.canon/agents"; touch "$fh/.canon/agents/canon-reviewer.md" "$fh/.canon/agents/canon-evaluator.md"
tail_run "$fh"; assert_eq 0 "$rc"
assert_contains "$err" "canon-spec-checker.md not copied"
[[ "$err" != *"canon-reviewer.md not copied"* && -f "$fh/.claude/agents/canon-evaluator.md" ]] || fail "no spec checker: the other agents were not copied"
# found but the copy fails (the destination name is taken by a folder: fails as root too, as a cloud session runs): loud, exit 0
rm -rf "$fh/.canon" "$fh/.claude"; mkdir -p "$fh/.canon/agents" "$fh/.claude/agents/canon-reviewer.md"
touch "$fh/.canon/agents/canon-reviewer.md" "$fh/.canon/agents/canon-evaluator.md" "$fh/.canon/agents/canon-spec-checker.md"
tail_run "$fh"; assert_eq 0 "$rc"
assert_contains "$err" "canon-reviewer.md not copied"; assert_contains "$err" "fallback agents"
[[ "$err" != *"canon-evaluator.md not copied"* && -f "$fh/.claude/agents/canon-evaluator.md" ]] || fail "copy failure: the other agent was not copied"
rm -rf "$fh/.canon" "$fh/.claude"; mkdir -p "$fh/.canon"
tail_run "$fh"; assert_eq 0 "$rc"
assert_contains "$err" "canon-reviewer.md not copied"; assert_contains "$err" "canon-evaluator.md not copied"
assert_contains "$err" "canon-spec-checker.md not copied"
assert_contains "$err" '$HOME/.canon/current/agents and $HOME/.canon/agents'; assert_contains "$err" "fallback agents"
[[ -z "$(ls "$fh/.claude/agents")" ]] || fail "neither: something was copied"
rm -rf "$fh"
# t-0391: the default-branch fetch, run as the setup script runs it (from the folder holding the checkouts). A shallow single-branch
# clone of a work branch has no origin/<default>; afterwards origin/HEAD and origin/<default> exist with history, so sprint base-ref
# resolves. The default here is not main, so origin/HEAD (set-head) is what names it. An unreachable origin: one setup: line, exit 0.
fetch_run() { # $1 = folder holding the checkouts (sets rc, err)
  local f; f="$(sed -n '/^for r in \. \*\/; do$/,/^done$/p' <<< "$base")"
  [[ -n "$f" ]] || fail "the setup script has no default-branch fetch loop"
  # t-783c: the loop also links canon's skills into each repo; a stub skills.sh under a stub HOME records the calls (SKILLS_FAIL=1 makes it fail)
  mkdir -p "$1/.stubhome/.canon/tools"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "$STUB_LINKS"\n[ -z "${SKILLS_FAIL:-}" ]\n' > "$1/.stubhome/.canon/tools/skills.sh"
  STUB_LINKS="$1/.links"; : > "$STUB_LINKS"
  rc=0; err="$(cd "$1" && HOME="$1/.stubhome" STUB_LINKS="$STUB_LINKS" bash -c "set -e; $f" 2>&1 >/dev/null)" || rc=$?
}
fw="$(mktemp -d)"; fid=(-c user.email=t@t -c user.name=t)
git init -q -b trunk "$fw/seed"; for i in 1 2 3; do git -C "$fw/seed" "${fid[@]}" commit -q --allow-empty -m "c$i"; done
git -C "$fw/seed" checkout -q -b work; git -C "$fw/seed" "${fid[@]}" commit -q --allow-empty -m w
git clone -q --bare "$fw/seed" "$fw/origin.git"; git -C "$fw/origin.git" symbolic-ref HEAD refs/heads/trunk   # origin's default: trunk
mkdir "$fw/box"; git clone -q --depth 1 --single-branch --branch work "file://$fw/origin.git" "$fw/box/app"
git -C "$fw/box/app" remote set-head origin -d   # clone --branch points origin/HEAD at work; a cloud checkout has none
[[ "$(git -C "$fw/box/app" rev-parse --is-shallow-repository)" == true ]] || fail "fixture: the clone is not shallow"
rc=0; (cd "$fw/box/app" && "$SPRINT" base-ref >/dev/null 2>&1) || rc=$?; [[ "$rc" != 0 ]] || fail "fixture: base-ref resolved before the fetch"
fetch_run "$fw/box"; assert_eq 0 "$rc"; assert_eq "" "$err"
assert_eq "origin/trunk" "$(git -C "$fw/box/app" symbolic-ref -q --short refs/remotes/origin/HEAD)"
assert_eq "false" "$(git -C "$fw/box/app" rev-parse --is-shallow-repository)"
# t-783c: the cloud checkout gets canon's skills linked in (a gitignored link otherwise missing there: the evaluator reported the gate unbound)
assert_eq "link-worktree app/" "$(cat "$fw/box/.links")"
SKILLS_FAIL=1 fetch_run "$fw/box"; assert_eq 0 "$rc"
assert_contains "$err" "setup: could not link canon's skills into app/"; assert_contains "$err" "gate unbound"
assert_eq "$(git -C "$fw/seed" rev-parse trunk)" "$(cd "$fw/box/app" && "$SPRINT" base-ref)"
# origin's HEAD names no branch: `remote show` says "(unknown)", and the loop falls back to main (not a fetch of "(unknown)")
git -C "$fw/origin.git" symbolic-ref HEAD refs/heads/nope
fetch_run "$fw/box"; assert_eq 0 "$rc"
assert_eq "setup: could not fetch origin/main in app/; sprint base-ref may not resolve there" "$err"
git -C "$fw/box/app" remote set-url origin "file://$fw/nowhere.git"
fetch_run "$fw/box"; assert_eq 0 "$rc"
assert_eq "setup: could not fetch origin/main in app/; sprint base-ref may not resolve there" "$err"
rm -rf "$fw"
[[ "$(grep -n 'GOV=' <<< "$go" | cut -d: -f1)" -lt "$(grep -n '^for t in' <<< "$go" | cut -d: -f1)" ]] || fail "the Go block is not before the wrappers"
rc=0; bash "$CE" domains --python >/dev/null 2>&1 || rc=$?; assert_eq 1 "$rc"
rc=0; bash "$CE" >/dev/null 2>&1 || rc=$?; assert_eq 1 "$rc"

# tkt cloud-env picks --go from a tracked go.mod at any depth (canon's own is tools/canon-go/go.mod); untracked does not count.
project="$(make_project)"; trap 'rm -rf "$project"' EXIT
cd "$project"
json() { "$TKT" cloud-env --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["go"], len(d["domains"]), "GOV=" in d["setup_script"])'; }
assert_eq "False 4 False" "$(json)"
mkdir -p tools/canon-go && printf 'module x\n' > tools/canon-go/go.mod
assert_eq "False 4 False" "$(json)"   # not tracked yet
git add tools/canon-go/go.mod
assert_eq "True 8 True" "$(json)"
txt="$("$TKT" cloud-env)"
assert_contains "$txt" "# Network access: Limited, with these domains added and Allow package managers ticked (a Go project: base plus Go)"
assert_contains "$txt" "sum.golang.org"
assert_contains "$txt" "add your own stack's domains yourself"
assert_eq "$go" "$(sed -n '/^# Setup script$/,$p' <<< "$txt" | tail -n +2)"
rc=0; "$TKT" cloud-env --yaml >/dev/null 2>&1 || rc=$?; assert_eq 1 "$rc"
# A tools/ copy without cloud-env.sh: text mode says what is missing and exits 1 (not 127); --json gives empty values.
part="$(mktemp -d)"; cp "$ROOT/tools/tkt" "$ROOT/tools/ticket-root.sh" "$ROOT/tools/frontmatter-lib.sh" "$ROOT/tools/platform-lib.sh" "$part/"
rc=0; err="$("$part/tkt" cloud-env 2>&1 >/dev/null)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$err" "cloud-env.sh is missing; run canon update"
assert_eq '{"go":true,"domains":[],"setup_script":""}' "$("$part/tkt" cloud-env --json 2>/dev/null)"
rm -rf "$part"

# docs/setup.md shows the full (--go) recipe: the script block byte for byte and the same domain list.
doc="$ROOT/docs/setup.md"
blk="$(awk '/^## /{on = ($0 == "## Claude cloud sessions")} on && /^- \*\*Setup script\*\*/{s=1; next} s && /^  ```bash$/{b=1; next} b && /^  ```$/{exit} b{sub(/^  /, ""); print}' "$doc")"
assert_eq "$go" "$blk"
doms="$(awk '/^## /{on = ($0 == "## Claude cloud sessions")} on && /^- \*\*Network access:\*\*/{d=1} on && /^- \*\*Setup script\*\*/{d=0} d' "$doc" \
  | grep -oE '`[a-z0-9.-]+\.(dev|com|org)`' | tr -d '`' | paste -sd' ' -)"
assert_eq "$(bash "$CE" domains --go | paste -sd' ' -)" "$doms"
# t-f3d6: the section's prose (outside the script block) names the spec checker and says why shellcheck is installed.
prose="$(awk '/^## /{on = ($0 == "## Claude cloud sessions")} on && /^  ```bash$/{b=1; next} b && /^  ```$/{b=0; next} on && !b' "$doc")"
assert_contains "$prose" '`canon-spec-checker` runs'
assert_contains "$prose" 'The `shellcheck` block installs it'
echo "cloud-env: ok"
