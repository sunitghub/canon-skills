#!/usr/bin/env bash
# Cloud round trip (t-554c): tkt send-issue → sprint import-issue rebuilds the same ticket; tkt export → tkt import-results
# brings a cloud sprint's .tickets/<id>/ back. A bare repo plays origin for the pushes; a stub gh plays GitHub.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"   # t-f182: tkt's events go through the board binary

W="$(mktemp -d "${TMPDIR:-/tmp}/cloud-round-trip.XXXXXX")"
trap 'rm -rf "$W"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$W/gitconfig"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git config --global init.defaultBranch main

mkdir "$W/bin"
cat > "$W/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
# STUB_CLOUD=1 plays a Claude cloud session: its GitHub proxy refuses GraphQL (t-35d2), so only `gh api` (REST) answers.
if [[ "${STUB_CLOUD:-}" == 1 && "$1" != api ]]; then
  echo "HTTP 403: GraphQL is not allowed through this proxy (https://api.github.com/graphql)" >&2; exit 1
fi
case "$1 $2" in
  "repo view")    echo "${STUB_VIS:-PRIVATE}" ;;
  api\ repos/*/pulls*) [[ "${STUB_FAIL:-}" == prlist ]] && { echo "HTTP 502: pulls" >&2; exit 1; }   # t-4b34: REST; prints what --jq would (the PR numbers)
                  if [[ -n "${STUB_PULLS_JSON:-}" ]]; then   # run the real --jq filter over a fixture (gh's --jq is jq syntax)
                    expr=""; while [[ $# -gt 0 ]]; do [[ "$1" == --jq ]] && expr="$2"; shift; done
                    jq -r "$expr" "$STUB_PULLS_JSON"
                  else printf '%b' "${STUB_PRS_FIXING:-}"; fi ;;
  api\ repos/*/issues/*) [[ "${STUB_FAIL:-}" == api ]] && { echo "HTTP 404: Not Found" >&2; exit 1; }
                  # t-fe22: the real --jq over a REST-shaped issue (author_association, user.login, body); STUB_ASSOC/STUB_LOGIN pick the author
                  expr="" prev=""; for a in "$@"; do [[ "$prev" == --jq ]] && expr="$a"; prev="$a"; done
                  if [[ "${STUB_CRLF:-}" == 1 ]]; then sed 's/$/\r/' "$STUB_BODY"; else cat "$STUB_BODY"; fi \
                    | jq -Rs --arg a "${STUB_ASSOC-OWNER}" --arg l "${STUB_LOGIN-me}" '{author_association: $a, user: {login: $l}, body: .}' | jq -r "$expr" ;;
  api\ repos/*)   v="${STUB_VIS:-PRIVATE}"; echo "$v" | tr '[:upper:]' '[:lower:]' ;;
  "label create") exit 0 ;;
  "label list")   echo canon ;;
  "issue create") while [[ $# -gt 0 ]]; do [[ "$1" == --body-file ]] && cp "$2" "$STUB_BODY"; shift; done
                  echo "https://github.com/acme/app/issues/57" ;;
  "issue view")   cat "$STUB_BODY" ;;
  "pr view")      if [[ " $* " == *" isCrossRepository "* ]]; then
                    # the exact question _pr_in_repo asks: a PR number, the ticket's repository, nothing else
                    [[ "$*" =~ ^pr\ view\ [0-9]+\ --repo\ acme/app\ --json\ isCrossRepository\ --jq\ \.isCrossRepository$ ]] || { echo "bad PR question: $*" >&2; exit 9; }
                    [[ "${STUB_CROSS:-}" == fail ]] && { echo "HTTP 502: pr view" >&2; exit 1; }
                    echo "${STUB_CROSS:-false}"
                  elif [[ " $* " == *" baseRefName "* ]]; then echo "${STUB_PR_BASE:-main}"   # t-eeb5: import-results' history check
                  else echo "${STUB_PR_HEAD:?}"; fi ;;
  "pr diff")      printf '%s\n' ${STUB_PR_FILES:-docs/x.md} ;;
  "pr list")      printf '%b' "${STUB_PRS:-}" ;;
  *) echo "unexpected gh call: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$W/bin/gh"
# No network in this test: export's anonymous fallback (curl https://github.com/<repo>) must never decide a result here.
printf '#!/usr/bin/env bash\necho "curl $*" >> "$STUB_LOG"; exit 7\n' > "$W/bin/curl"; chmod +x "$W/bin/curl"
export PATH="$W/bin:$PATH" STUB_LOG="$W/gh.log" STUB_BODY="$W/issue-body.md"
: > "$STUB_LOG"
sec() { awk -v h="## $2" '$0 == h { f = 1; next } f && /^#{1,2} / { exit } f && !/^<!--/ { print }' "$1" | awk 'NF { s = 1 } s'; }

# ---- 1. send-issue → import-issue rebuilds the same ticket ----
A="$W/laptop"; mkdir "$A" && git -C "$A" init -q && git -C "$A" remote add origin https://github.com/acme/app.git
cd "$A"
id="$("$TKT" create "Board burns a CPU core" -t bug -p 1 -d '## Problem
The board uses a core while idle.

```bash
# a shell comment, not a heading
top -l 1
```

## Outcome
- Idle under 5%')"
d=".tickets/$id"
printf '# Acceptance\n\n## Criteria\n- [ ] Idle CPU under 5%%\n\n## Test Plan\n- [ ] Measure for 60 s\n\n## QA\n- [ ] Tested locally\n\n## Wrapup Gates\n| Gate | Status | Reason |\n|------|--------|--------|\n| eval | ran | pass |\n' > "$d/acceptance.md"
# t-6555: a written but unapproved plan, with the skeleton's comment under ## Approach: the send approves it (sprint approve), and the pin
# must still match in the cloud once import-issue rebuilds plan.md from the issue
printf '# Plan\n\n## Sign-off\nTier: normal\n\n- [ ] Plan approved\n\n## Approach\n<!-- Describe how you will implement this. Keep this heading unchanged. -->\n1. Profile it.\n# a note in the plan, not a part\n2. Fix it.\n\n## Files\n`server.py`\n' > "$d/plan.md"
spec_verdict "$d"   # t-2bfe: the send approves, and approve waits for the spec check
printf '1. GAPS folded: the poll interval is named in the plan.\n' >> "$d/spec-review.md"   # t-4e09: a finding that must arrive intact
printf '# Research: x\n\n- Polls every 8 s.\n' > "$d/research.md"
sout="$("$TKT" send-issue "$id")"
assert_contains "$sout" "approved $id's plan"
assert_grep '^- \[x\] Plan approved$' "$d/plan.md"; pin_laptop="$(sed -n 's/^Approved: sha256:\([0-9a-f]*\) .*/\1/p' "$d/plan.md")"
[[ -n "$pin_laptop" ]] || fail "t-6555: the send did not pin the approved Approach"
# t-1dec: a real send starts the GitHub trail: the heading, then one dated block with the issue and repo.
gt="$A/$d/github.md"
assert_eq "# GitHub" "$(head -1 "$gt")"; assert_eq 1 "$(grep -c '^## ' "$gt")"
assert_grep '^## [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+Z — sent$' "$gt"
assert_grep '^issue: https://github.com/acme/app/issues/57$' "$gt"; assert_grep '^repo: acme/app$' "$gt"

B="$W/cloud"; mkdir "$B" && git -C "$B" init -q && git -C "$B" remote add origin https://github.com/acme/app.git
cd "$B"
export STUB_CLOUD=1   # everything the cloud session runs, up to "Back on the laptop", goes through REST only
# gh cannot read the issue: exit 1, gh's error and the --body-file hint, nothing written.
rc=0; out="$(STUB_FAIL=api "$TKT" import-issue 57 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a failing gh api should exit 1, got $rc"
assert_contains "$out" "HTTP 404: Not Found"; assert_contains "$out" "add --body-file <file>"
[[ ! -e .tickets/$id ]] || fail "a failed import wrote .tickets/$id"
# t-fe22: an issue read through gh becomes a ticket only when GitHub calls its author OWNER, MEMBER or COLLABORATOR (a cloud session
# then reads it as instructions). Prod path: tkt import-issue and sprint import-issue (the cloud session's first step). A refusal names
# the author, offers no way round it, makes one read and writes nothing: no .tickets/ (this clone has none yet), info/exclude, HANDOFF.md.
printf 'local handoff\n' > HANDOFF.md
treesnap() { find . -path ./.git/objects -prune -o -type f -print | sort | xargs cksum; }
before="$(treesnap)"
for a in NONE CONTRIBUTOR FIRST_TIME_CONTRIBUTOR FIRST_TIMER MANNEQUIN "" owner "OWNER " $'OWNER\r'; do
  for cmd in "$TKT" "$SPRINT"; do
    : > "$STUB_LOG"
    rc=0; out="$(STUB_ASSOC="$a" STUB_LOGIN=$'drive\033[2J\302\233by' "$cmd" import-issue 57 2>&1)" || rc=$?
    [[ "$rc" != 0 ]] || fail "$cmd import-issue of an issue by '$a' should be refused"
    want="$a"; [[ "$a" =~ ^[A-Z_]+$ ]] || want=-
    assert_contains "$out" "issue #57 on acme/app was opened by drive[2Jby ($want), not an owner, member or collaborator"
    [[ "$out" != *body-file* ]] || fail "the refusal offers --body-file as a way round it: $out"
    LC_ALL=C grep -q $'\033\|\302\233' <<< "$out" && fail "a control character in the login reached the terminal"
    assert_eq 1 "$(grep -c 'issues/57' "$STUB_LOG")"   # the author and the text are one read
    assert_eq "$before" "$(treesnap)"
  done
done
[[ ! -e .tickets ]] || fail "a refused import created .tickets/"
rm HANDOFF.md
for a in MEMBER COLLABORATOR; do   # the other trusted associations rebuild the ticket (OWNER is the stub's default, used below)
  mkdir "$W/trust-$a" && git -C "$W/trust-$a" init -q && git -C "$W/trust-$a" remote add origin https://github.com/acme/app.git
  assert_eq "$id" "$(cd "$W/trust-$a" && STUB_ASSOC=$a "$TKT" import-issue 57 2>/dev/null)"
  assert_file_exists "$W/trust-$a/.tickets/$id/plan.md"
done
"$SPRINT" import-issue 57 > "$W/import.out"
e="$B/.tickets/$id"
grep -qx '/HANDOFF.md' "$B/$(git -C "$B" rev-parse --git-path info/exclude)" || fail "t-b277: sprint import-issue did not pass --cloud (HANDOFF.md not hidden in the cloud clone)"
assert_grep "^github: acme/app#57$" "$e/ticket.md"
grep -q '^runs:' "$e/ticket.md" && fail "the cloud's ticket says runs: (t-718b: there the work is local)"
assert_grep "^# Board burns a CPU core$" "$e/ticket.md"
assert_grep "^type: bug$" "$e/ticket.md"
assert_grep "^priority: 1$" "$e/ticket.md"
assert_grep "^status: in_progress$" "$e/ticket.md"            # sprint import-issue started it
assert_contains "$(event_line ticket.created "$id")" "\"project\":\"$(cd "$B" && pwd -P)\""   # t-f182: import-issue's own event (the newest for this id), not the sender's
assert_contains "$(event_line ticket.created "$id")" '"title":"Board burns a CPU core"'
assert_contains "$(cat "$W/import.out")" "Sprint started: $id"
for h in Problem Outcome; do assert_eq "$(sec "$A/$d/ticket.md" "$h")" "$(sec "$e/ticket.md" "$h")"; done
assert_grep '^# a shell comment, not a heading$' "$e/ticket.md"   # a "# " line inside a code fence stays content
for h in Criteria "Test Plan" QA "Wrapup Gates"; do assert_eq "$(sec "$A/$d/acceptance.md" "$h")" "$(sec "$e/acceptance.md" "$h")"; done
for h in Sign-off Approach Files; do assert_eq "$(sec "$A/$d/plan.md" "$h")" "$(sec "$e/plan.md" "$h")"; done
assert_grep '^- \[x\] Plan approved$' "$e/plan.md"            # sprint start kept the approved plan
# t-6555: the pin survived the trip: sprint approve recomputes the cloud copy's Approach digest, and it is the laptop's
assert_grep "^Approved: sha256:$pin_laptop " "$e/plan.md"
# t-4e09: the spec check the plan was approved on came with the issue: the same verdict and findings, dated after the cloud sprint's start,
# so the cloud session's gate-prompt speccheck says it already ran (t-0391's cloud session ran it again: ~1 min and its tokens, every send).
# Prod path: tkt send-issue's # Spec check part, tkt import-issue, sprint import-issue.
assert_eq "$(sed -n '/^## Verdict/,$p' "$A/$d/spec-review.md")" "$(sed -n '/^## Verdict/,$p' "$e/spec-review.md")"
assert_contains "$(cat "$W/import.out")" "the spec check came with the issue (spec-review.md); it is not run again"
# the date is set after the sprint's start, not left at the import's write (evaluator: a same-second import and start hid a missing touch in
# about half the runs); compared in milliseconds, so the result does not depend on where a second boundary falls
python3 -I - "$e/spec-review.md" "$(event_line sprint.started "$id")" <<'PYEOF' || fail "t-4e09: spec-review.md is dated before the cloud sprint's start (no touch after cmd_start)"
import datetime, json, os, sys
ts = json.loads(sys.argv[2])["ts"].replace("Z", "+00:00")
start = datetime.datetime.fromisoformat(ts).timestamp()
sys.exit(0 if os.stat(sys.argv[1]).st_mtime >= start else 1)
PYEOF
rc=0; out="$(cd "$B" && "$SPRINT" gate-prompt "$id" speccheck --anyway 2>&1)" || rc=$?   # t-3476: a normal ticket, so only --anyway reaches the "already ran" rule
assert_eq 1 "$rc"; assert_contains "$out" "the spec check already ran for this sprint"
# t-4e09 (reviewer): a verdict already on disk that this import did not write graded some other plan: never re-dated, never announced
S2="$W/cloud-stale"; mkdir "$S2" && git -C "$S2" init -q && git -C "$S2" remote add origin https://github.com/acme/app.git
awk '/^# Spec check$/ { skip = 1; next } /^# Working on this$/ { skip = 0 } !skip' "$STUB_BODY" > "$W/no-spec.md"
mkdir -p "$S2/.tickets/$id" && printf '# Spec check: %s\n\n## Verdict\nREADY — an older plan\n' "$id" > "$S2/.tickets/$id/spec-review.md"
touch -t 200001010000 "$S2/.tickets/$id/spec-review.md"
out="$(cd "$S2" && "$SPRINT" import-issue 57 --body-file "$W/no-spec.md" 2>&1)" || fail "t-4e09: the import with a stale verdict on disk failed: $out"
[[ "$out" != *"came with the issue"* ]] || fail "t-4e09: a verdict this import did not write was announced as the issue's"
[[ "$(date -u -r "$S2/.tickets/$id/spec-review.md" +%Y)" == 2000 ]] || fail "t-4e09: a verdict this import did not write was re-dated"
rm -rf "$S2"
(cd "$B" && "$SPRINT" approve "$id" >/dev/null) || fail "t-6555: sprint approve failed in the cloud copy"
assert_eq "$pin_laptop" "$(sed -n 's/^Approved: sha256:\([0-9a-f]*\) .*/\1/p' "$e/plan.md")"
assert_contains "$(cat "$W/import.out")" "already approved (its Sign-off has the Approved pin): build it without waiting"
assert_grep '^2. Fix it.$' "$e/plan.md"                        # a top-level "# " line in a section is content, not a part
assert_grep '^- Polls every 8 s.$' "$e/research.md"

# An issue edited on github.com comes back with CRLF: it imports identical to the LF body, but for the creation time (t-35d2).
for v in lf crlf; do
  mkdir "$W/$v" && git -C "$W/$v" init -q && git -C "$W/$v" remote add origin https://github.com/acme/app.git
  (cd "$W/$v" && STUB_CRLF=$([[ $v == crlf ]] && echo 1 || echo 0) "$TKT" import-issue 57 >/dev/null 2>&1) || fail "import-issue ($v) failed"
done
grep -q $'\r' "$W/crlf/.tickets/$id/ticket.md" && fail "a CR reached ticket.md"
diff -r -I "^created: " "$W/lf/.tickets" "$W/crlf/.tickets" >/dev/null || fail "a CRLF issue body imported differently: $(diff -r "$W/lf/.tickets" "$W/crlf/.tickets" | head -5)"

# t-4b34: a PR that says "Fixes #57" is the evidence a cloud session ran, so a recovered ticket is out on GitHub again (runs: github) and the board card
# shows its state. No PR: nothing set (an issue about to be worked locally must not claim a session, t-718b). A failed lookup says so and still imports.
# (The cloud session's own REST read of the issue looks too: before its PR exists the answer is "none", silently; the plain imports below run as STUB_CLOUD.)
runs_of() { sed -n 's/^runs: //p' "$1/.tickets/$id/ticket.md"; }
assert_eq "" "$(runs_of "$W/lf")"   # the plain import above found no PR
mkdir "$W/pr-open" && git -C "$W/pr-open" init -q && git -C "$W/pr-open" remote add origin https://github.com/acme/app.git
(cd "$W/pr-open" && STUB_PRS_FIXING='58\n' "$TKT" import-issue 57 >/dev/null 2>&1) || fail "import-issue with an open PR failed"
assert_eq "github" "$(runs_of "$W/pr-open")"
# a full page (100 PRs) with no match may hide an older fixing PR: that is a could-not-check, never a quiet "none"; the note is one line
if command -v jq >/dev/null 2>&1; then
  jq -n '[range(100) | {number: ., state: "open", merged_at: null, body: "unrelated"}]' > "$W/pulls-full.json"
  mkdir "$W/pj-full" && git -C "$W/pj-full" init -q && git -C "$W/pj-full" remote add origin https://github.com/acme/app.git
  out="$(cd "$W/pj-full" && STUB_PULLS_JSON="$W/pulls-full.json" "$TKT" import-issue 57 2>&1)" || fail "import-issue (full page) failed: $out"
  assert_contains "$out" "only the newest 100 PRs were checked and none says Fixes #57"; assert_eq "" "$(runs_of "$W/pj-full")"
  [[ "$(printf '%s\n' "$out" | grep -c "could not check")" == 1 ]] || fail "the could-not-check note is not one line: $out"
fi
# the filter itself (needs jq): an open PR and a merged PR count; a closed-unmerged one, an empty body and #570 do not
if command -v jq >/dev/null 2>&1; then
  printf '%s' '[{"number":6,"state":"closed","merged_at":null,"body":"Fixes #57"},{"number":8,"state":"open","merged_at":null,"body":null},{"number":9,"state":"open","merged_at":null,"body":"Fixes #570"}]' > "$W/pulls-none.json"
  printf '%s' '[{"number":6,"state":"closed","merged_at":null,"body":"Fixes #57"},{"number":7,"state":"closed","merged_at":"2026-01-01T00:00:00Z","body":"fixes #57."}]' > "$W/pulls-merged.json"
  printf '%s' '[{"number":5,"state":"open","merged_at":null,"body":"Fixes #57 and more"}]' > "$W/pulls-open.json"
  for case in none:"" merged:github open:github; do
    k="${case%%:*}"; want="${case#*:}"; mkdir "$W/pj-$k" && git -C "$W/pj-$k" init -q && git -C "$W/pj-$k" remote add origin https://github.com/acme/app.git
    out="$(cd "$W/pj-$k" && STUB_PULLS_JSON="$W/pulls-$k.json" "$TKT" import-issue 57 2>&1)" || fail "import-issue ($k pulls) failed: $out"
    assert_eq "$want" "$(runs_of "$W/pj-$k")"; [[ "$out" != *"could not check"* ]] || fail "a plain answer printed the could-not-check note ($k): $out"
  done
fi
mkdir "$W/pr-fail" && git -C "$W/pr-fail" init -q && git -C "$W/pr-fail" remote add origin https://github.com/acme/app.git
rc=0; out="$(cd "$W/pr-fail" && STUB_FAIL=prlist "$TKT" import-issue 57 2>&1)" || rc=$?
assert_eq 0 "$rc"; assert_contains "$out" "could not check acme/app for a PR that fixes #57"; assert_contains "$out" "the card shows no cloud state until one is found"
assert_eq "" "$(runs_of "$W/pr-fail")"; assert_file_exists "$W/pr-fail/.tickets/$id/ticket.md"

# --body-file: no gh read at all.
C="$W/cloud2"; mkdir "$C" && git -C "$C" init -q && git -C "$C" remote add origin https://github.com/acme/app.git
cd "$C"; : > "$STUB_LOG"
assert_eq "$id" "$("$TKT" import-issue 57 --body-file "$STUB_BODY" 2>/dev/null)"
grep -qE '^(issue view|api )' "$STUB_LOG" && fail "--body-file still read the issue through gh"
grep -q '^api repos/.*/pulls' "$STUB_LOG" && fail "--body-file looked for a PR (a --body-file import and sync-issues never look)"
assert_eq "" "$(runs_of "$C")"
# Refusals: no marker; a differing file without --force (and nothing written); --force replaces it.
grep -v 'canon:ticket' "$STUB_BODY" > "$W/no-marker.md"
rc=0; out="$("$TKT" import-issue 58 --body-file "$W/no-marker.md" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a body without the marker should be refused"; assert_contains "$out" "no canon:ticket marker"
printf 'my local plan\n' > ".tickets/$id/plan.md"
rc=0; out="$("$TKT" import-issue 57 --body-file "$STUB_BODY" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a differing plan.md should be refused"; assert_contains "$out" "already has different: plan.md"
assert_eq "my local plan" "$(cat ".tickets/$id/plan.md")"
"$TKT" import-issue 57 --body-file "$STUB_BODY" --force >/dev/null 2>&1
assert_grep '^1. Profile it.$' ".tickets/$id/plan.md"
assert_eq "my local plan" "$(cat ".tickets/$id/.before-import/plan.md")"   # --force kept what it replaced
# t-4e09: spec-review.md has the same refusal and backup as the other three files (the issue's # Spec check part)
grep -q '^# Spec check$' "$STUB_BODY" || fail "t-4e09: the sent body has no # Spec check part to import"
printf 'my local spec check\n' > ".tickets/$id/spec-review.md"
rc=0; out="$("$TKT" import-issue 57 --body-file "$STUB_BODY" 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "spec-review.md"
assert_eq "my local spec check" "$(cat ".tickets/$id/spec-review.md")"
"$TKT" import-issue 57 --body-file "$STUB_BODY" --force >/dev/null 2>&1
assert_grep '^## Verdict$' ".tickets/$id/spec-review.md"
assert_eq "my local spec check" "$(cat ".tickets/$id/.before-import/spec-review.md")"

# ---- t-b277: --cloud (sprint import-issue) hides canon's own HANDOFF.md and .tickets/.gitignore from git status; a plain import never does ----
# claude.ai's Stop hook asks to commit every changed file: on ToDo-Demo, where both are TRACKED, info/exclude could not hide them.
hide_repo() {   # hide_repo <dir> <track handoff 0|1> <track .tickets/.gitignore 0|1> <ignore .tickets/ 0|1>
  mkdir -p "$1" && git -C "$1" init -q && git -C "$1" config user.name t && git -C "$1" config user.email t@t
  echo x > "$1/README"; git -C "$1" add README
  [[ "$4" == 1 ]] && { echo '.tickets/' > "$1/.gitignore"; git -C "$1" add .gitignore; }
  [[ "$2" == 1 ]] && { echo '# Handoff' > "$1/HANDOFF.md"; git -C "$1" add HANDOFF.md; }
  [[ "$3" == 1 ]] && { mkdir -p "$1/.tickets"; echo 'ACTIVE' > "$1/.tickets/.gitignore"; git -C "$1" add -f .tickets/.gitignore; }
  git -C "$1" commit -qm base
}
hstat() { git -C "$1" status --porcelain --untracked-files=all -- HANDOFF.md .tickets/.gitignore; }
# both tracked, .tickets/ tracked: both skip-worktree; canon's later edits never show; twice adds nothing
H1="$W/hide1"; hide_repo "$H1" 1 1 0
(cd "$H1" && "$TKT" import-issue 57 --cloud --body-file "$STUB_BODY" >/dev/null 2>&1) || fail "t-b277: import-issue --cloud failed"
assert_eq "S HANDOFF.md" "$(git -C "$H1" ls-files -v HANDOFF.md)"; assert_eq "S .tickets/.gitignore" "$(git -C "$H1" ls-files -v .tickets/.gitignore)"
echo edited >> "$H1/HANDOFF.md"; echo '*/gate-snapshot.txt' >> "$H1/.tickets/.gitignore"; assert_eq "" "$(hstat "$H1")"
ex1="$(git -C "$H1" rev-parse --git-path info/exclude)"; (cd "$H1" && "$TKT" import-issue 57 --cloud --body-file "$STUB_BODY" --force >/dev/null 2>&1) || true
[[ "$(grep -c '^/HANDOFF.md$' "$H1/$ex1" 2>/dev/null || true)" == 0 ]] || fail "t-b277: a tracked HANDOFF.md was also put in info/exclude"
# neither tracked: info/exclude lines (once), and a later file never shows
H2="$W/hide2"; hide_repo "$H2" 0 0 0
(cd "$H2" && "$TKT" import-issue 57 --cloud --body-file "$STUB_BODY" >/dev/null 2>&1) || fail "t-b277: import-issue --cloud failed (untracked)"
(cd "$H2" && "$TKT" import-issue 57 --cloud --body-file "$STUB_BODY" --force >/dev/null 2>&1) || true
ex2="$H2/$(git -C "$H2" rev-parse --git-path info/exclude)"
assert_eq "1" "$(grep -cx '/HANDOFF.md' "$ex2")"; assert_eq "1" "$(grep -cx '/.tickets/.gitignore' "$ex2")"
echo h > "$H2/HANDOFF.md"; mkdir -p "$H2/.tickets"; echo x >> "$H2/.tickets/.gitignore"; assert_eq "" "$(hstat "$H2")"
[[ -z "$(git -C "$H2" ls-files -v | grep '^S ' || true)" ]] || fail "t-b277: an untracked file was marked skip-worktree"
# a tracked HANDOFF.md in a project that ignores .tickets/: still hidden
H3="$W/hide3"; hide_repo "$H3" 1 0 1
(cd "$H3" && "$TKT" import-issue 57 --cloud --body-file "$STUB_BODY" >/dev/null 2>&1) || fail "t-b277: import-issue --cloud failed (ignored .tickets)"
assert_eq "S HANDOFF.md" "$(git -C "$H3" ls-files -v HANDOFF.md)"; echo e >> "$H3/HANDOFF.md"; assert_eq "" "$(hstat "$H3")"
# without --cloud (a plain import, and sync-issues, which calls it the same way on the person's machine): nothing hidden
H4="$W/hide4"; hide_repo "$H4" 1 1 0
(cd "$H4" && "$TKT" import-issue 57 --body-file "$STUB_BODY" >/dev/null 2>&1) || fail "t-b277: plain import-issue failed"
[[ -z "$(git -C "$H4" ls-files -v | grep '^S ' || true)" ]] || fail "t-b277: a plain import marked a file skip-worktree"
ex4="$H4/$(git -C "$H4" rev-parse --git-path info/exclude)"; ! grep -qx '/HANDOFF.md' "$ex4" 2>/dev/null || fail "t-b277: a plain import excluded HANDOFF.md"
echo edited >> "$H4/HANDOFF.md"; [[ -n "$(hstat "$H4")" ]] || fail "t-b277: a plain import hid a real HANDOFF.md edit"
grep -qF 'cmd_import_issue "$n" --body-file' "$ROOT/tools/tkt" && ! grep -q 'cmd_import_issue "$n" .*--cloud' "$ROOT/tools/tkt" || fail "t-b277: sync-issues must call import-issue without --cloud"
cd "$A"

# ---- 2. export → import-results ----
git init -q --bare "$W/origin.git"
X="$W/cloud-x"; git clone -q "$W/origin.git" "$X" 2>/dev/null; cd "$X"
# origin looks like GitHub (export checks its visibility); pushes still land in the bare repo.
git remote set-url origin https://github.com/acme/app.git && git config url."$W/origin.git".pushInsteadOf https://github.com/acme/app.git
printf '.tickets/\n' > .gitignore && git add .gitignore && git commit -qm init && git push -q origin HEAD:main
mkdir -p ".tickets/$id/evidence" && cp "$e/ticket.md" "$e/acceptance.md" ".tickets/$id/"
sed -i.bak 's/^status: in_progress$/status: closed/' ".tickets/$id/ticket.md" && rm ".tickets/$id/ticket.md.bak"
printf 'graded-head: %s\n## Verdict\npass: all criteria met\n' "$(git rev-parse HEAD)" > ".tickets/$id/eval-report.md"
printf 'cloud plan\n' > ".tickets/$id/plan.md"
printf '\x00\x01binary\xff' > ".tickets/$id/evidence/report.json"
# t-a83a: evidence stamped on another OS (twice), on this machine's, with a hostile line 3, and in a subfolder (not read)
for n in 1 2; do printf 'HEAD 0 T\n$ true\n# on Plan9 4.0 mips; bash 5.2.0\nexit 0\n' > ".tickets/$id/evidence/a$n.log"; done   # sorted first, so a dedupe that sees only the latest OS fails
printf 'HEAD 0 T\n$ true\nPlan8 output on line 3\nexit 0\n' > ".tickets/$id/evidence/oldfmt.log"   # an older log: line 3 is output, never an OS
printf 'HEAD 0 T\n$ true\n# on    ; bash 5\nexit 0\n' > ".tickets/$id/evidence/empty.log"   # blank OS: no note
printf 'HEAD 0 T\n$ %s\n# on Haiku R1 x86; bash 5\nexit 0\n' "$(head -c 3000 /dev/zero | tr '\0' y)" > ".tickets/$id/evidence/longcmd.log"   # line 3 read past a long line 2
printf 'HEAD 0 T\n$ true\n# on %s; bash 3.2.57\nexit 0\n' "$(uname -srm)" > ".tickets/$id/evidence/here.log"
printf 'HEAD 0 T\n$ true\n# on Evil\x1b[2J\x07 1.0 \xc2\x9b%s; bash 5\r\nexit 0\n' "$(head -c 3000 /dev/zero | tr '\0' x)" > ".tickets/$id/evidence/hostile.log"
mkdir -p ".tickets/$id/evidence/old" && printf 'HEAD 0 T\n$ true\n# on Hidden 1 x; bash 5\nexit 0\n' > ".tickets/$id/evidence/old/hidden.log"
printf '/tmp/x\n' > ".tickets/$id/.cockpit-cwd"
# t-9527: a gate's snapshot holds the whole audit log: never exported
printf 'audit_row {}\n' > ".tickets/$id/gate-snapshot.txt"; printf 'TMPDIR=/tmp/x\n' > ".tickets/$id/gate-snapshot.txt.scope"
mkdir -p ".tickets/$id/.before-import" && printf 'old plan\n' > ".tickets/$id/.before-import/plan.md"   # t-41ff: a backup is never exported
st_before="$(git status --porcelain)"; idx_before="$(git ls-files -s | cksum)"
# A public repo: refused, nothing pushed.
rc=0; out="$(STUB_VIS=PUBLIC "$TKT" export "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "export to a public repo should be refused"; assert_contains "$out" "acme/app is PUBLIC"
[[ -z "$(git --git-dir="$W/origin.git" branch --list "canon-results/*")" ]] || fail "a refused export pushed a branch"
out="$("$TKT" export "$id" 2>/dev/null)"
assert_contains "$out" "pushed .tickets/$id/ to canon-results/$id. On your machine: tkt import-results $id --pr <N>, then tkt merge-pr $id"
files="$(git --git-dir="$W/origin.git" ls-tree -r --name-only "canon-results/$id" | tr '\n' ' ')"
assert_eq ".tickets/$id/acceptance.md .tickets/$id/eval-report.md .tickets/$id/evidence/a1.log .tickets/$id/evidence/a2.log .tickets/$id/evidence/cloud/machine.log .tickets/$id/evidence/empty.log .tickets/$id/evidence/here.log .tickets/$id/evidence/hostile.log .tickets/$id/evidence/longcmd.log .tickets/$id/evidence/old/hidden.log .tickets/$id/evidence/oldfmt.log .tickets/$id/evidence/report.json .tickets/$id/plan.md .tickets/$id/ticket.md " "$files"
# t-2560: export records the machine it ran on (the cloud's) for the ticket's Machines node: the evidence header form, no hostname
ml=".tickets/$id/evidence/cloud/machine.log"
assert_eq "# on $("$SPRINT_CHECK_BIN" machine); bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}.${BASH_VERSINFO[2]}" "$(git --git-dir="$W/origin.git" show "canon-results/$id:$ml" | sed -n 3p)"
assert_count 0 "$(hostname)" "$ml"
assert_eq "$st_before" "$(git status --porcelain)"
assert_eq "$idx_before" "$(git ls-files -s | cksum)"
rm -rf ".tickets/$id/.before-import"

# A ticket.md whose id points outside its folder (a cloned repo controls it): refused, nothing pushed.
mkdir -p .tickets/t-evil1 && printf -- '---\nid: ../../.git\nstatus: closed\n---\n# x\n' > .tickets/t-evil1/ticket.md
rc=0; out="$("$TKT" export ../../.git 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "export of a ticket whose id leaves its folder should be refused"
assert_contains "$out" "does not belong to a ticket folder named by its id"
[[ -z "$(git --git-dir="$W/origin.git" branch --list 'canon-results/../*' 'canon-results/.git*')" ]] || fail "a refused export pushed a branch"
rm -rf .tickets/t-evil1

# Tracked .tickets/: nothing pushed, told to commit it with the PR.
T="$W/tracked"; git clone -q "$W/origin.git" "$T" 2>/dev/null; cd "$T"
git remote set-url origin https://github.com/acme/app.git
rm -f .gitignore; mkdir -p ".tickets/$id" && cp "$e/ticket.md" ".tickets/$id/"
out="$("$TKT" export "$id")"; assert_contains "$out" "commit it on the PR branch. On your machine: tkt import-results $id --pr <N>, then tkt merge-pr $id"
assert_file_exists "$T/.tickets/$id/evidence/cloud/machine.log"   # t-2560: written before the tracked-folder answer, so it rides in the PR
assert_eq "1" "$(git --git-dir="$W/origin.git" branch --list "canon-results/*" | grep -c .)"

# t-b775: in a clone that tracks .tickets/, import-issue hides canon's per-machine .tickets/.gitignore from git status (claude.ai's stop
# hook asks to commit every untracked file), once, and a gate's snapshot files never show. Protects the cloud's first step.
"$TKT" import-issue 57 --force >/dev/null 2>&1 || fail "import-issue in the tracked clone failed"
"$TKT" import-issue 57 --force >/dev/null 2>&1 || fail "a second import-issue in the tracked clone failed"
assert_file_exists "$T/.tickets/.gitignore"
assert_eq 1 "$(grep -cxF '.tickets/.gitignore' "$T/.git/info/exclude")"
touch ".tickets/$id/gate-snapshot.txt" ".tickets/$id/gate-snapshot.txt.scope"
st="$(git status --porcelain --untracked-files=all)"
[[ "$st" != *".tickets/.gitignore"* && "$st" != *"gate-snapshot"* ]] || fail "canon's per-machine files show in the cloud clone's git status: $st"
rm -f ".tickets/$id/gate-snapshot.txt" ".tickets/$id/gate-snapshot.txt.scope"

# t-2f07 (t-giic: the cloud committed canon's two new .tickets/.gitignore lines after grading; import refused): a PR head whose only change
# outside .tickets/<id>/ is canon's own seeded lines added to .tickets/.gitignore is late docs; a person's line or a removed canon line is not.
# Protects `tkt import-results` and Check & merge (merge-pr calls the same late_docs_delta).
LD="$W/latedocs"; git init -q -b main "$LD"; git -C "$LD" config user.name t; git -C "$LD" config user.email t@t
mkdir -p "$LD/.tickets/t-ld01"; printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\nACTIVE\nACTIVE.beat\n.before-import/\n' > "$LD/.tickets/.gitignore"
echo x > "$LD/.tickets/t-ld01/ticket.md"; echo code > "$LD/app.js"; git -C "$LD" add -f -A; git -C "$LD" commit -qm graded; LG="$(git -C "$LD" rev-parse HEAD)"
ld() { bash -c 'source "$1"; late_docs_delta "$2" "$3" "$4" t-ld01 >/dev/null' _ "$ROOT/tools/ticket-root.sh" "$LD" "$LG" "$1"; }
ldcase() { git -C "$LD" checkout -q "$LG"; eval "$1"; git -C "$LD" add -f -A; git -C "$LD" commit -qm case; local h; h="$(git -C "$LD" rev-parse HEAD)"; set +e; ld "$h"; local rc=$?; set -e; assert_eq "$2" "$rc"; }
ldcase "printf '*/gate-snapshot.txt\n*/gate-snapshot.txt.scope\n' >> '$LD/.tickets/.gitignore'; echo s > '$LD/.tickets/t-ld01/summary.md'" 0
ldcase "printf 'my-own-line\n' >> '$LD/.tickets/.gitignore'" 1
ldcase "printf 'ACTIVE.beat\n++ evil\n' >> '$LD/.tickets/.gitignore'" 1   # reviewer: a content line that looks like a diff header
ldcase "sed -i.bak '/^ACTIVE\$/d' '$LD/.tickets/.gitignore'; rm -f '$LD/.tickets/.gitignore.bak'" 1
ldcase "sed -i.bak '/^ACTIVE\$/d' '$LD/.tickets/.gitignore'; rm -f '$LD/.tickets/.gitignore.bak'; printf '*/gate-snapshot.txt\n*/gate-snapshot.txt.scope\n' >> '$LD/.tickets/.gitignore'" 1   # t-b277: a removed line is not excused by canon's own additions
ldcase "printf '%s' \"\$(cat '$LD/.tickets/.gitignore')\" > '$LD/.tickets/.gitignore'; git -C '$LD' add -f -A; git -C '$LD' commit -qm nonl; printf '\n*/gate-snapshot.txt\n' >> '$LD/.tickets/.gitignore'" 0
git -C "$LD" checkout -q "$LG"; git -C "$LD" rm -q --cached .tickets/.gitignore; git -C "$LD" commit -qm "no ignore file"; LG="$(git -C "$LD" rev-parse HEAD)"
ldcase "printf '# canon runtime files — per-machine session state, never commit (t-2f53)\n.cockpit-*\n*/gate-snapshot.txt\n' > '$LD/.tickets/.gitignore'" 0
echo "cloud round trip: canon's own .tickets/.gitignore lines added after grading are late docs; anything else is not (t-2f07)"

# Back on the laptop: files byte-for-byte, a local edit kept aside, github: kept, branch deleted, PR head checked.
unset STUB_CLOUD
L="$W/laptop2"; git clone -q "$W/origin.git" "$L" 2>/dev/null; cd "$L"
mkdir -p ".tickets/$id" && cp "$A/$d/ticket.md" "$A/$d/plan.md" "$A/$d/github.md" ".tickets/$id/"
export STUB_PR_HEAD; # every board and Go path is a trigger on its own (the failed check keeps the branch, so the head still mismatches); a high-risk plan is one too
for f in tests/run-board-spec.sh tests/board-spec-baseline.json tools/sprint-check-app/x.js; do
  out="$(STUB_PR_HEAD=0000000000000000000000000000000000000000 STUB_PR_FILES="$f" "$TKT" import-results "$id" --pr 58 2>&1)" || true; assert_contains "$out" "re-grade needed on this Mac: board change (full board spec), PR head"
  [[ "$out" != *"LEARNINGS.md row"* ]] || fail "a refused import (rc != 0) still reached the LEARNINGS.md row step (t-8a0d): $out"
done
for f in tools/canon-go/internal/board/x.go tools/canon-go/go.mod tools/canon-go/internal/daemon/x.go; do   # t-8020: the board+daemon module
  out="$(STUB_PR_HEAD=0000000000000000000000000000000000000000 STUB_PR_FILES="$f" "$TKT" import-results "$id" --pr 58 2>&1)" || true; assert_contains "$out" "re-grade needed on this Mac: Go change (needs a release), PR head"
done
# the high-risk trigger reads the imported plan, which import-results itself replaces: call the function on a plan file
eval "$(sed -n '/^_regrade_triggers() {/,/^}/p' "$TKT")"
mkdir -p "$W/hr"; printf '## Sign-off\nTier: normal | Risk: high\n' > "$W/hr/plan.md"
assert_eq "high-risk ticket" "$(printf 'docs/x.md\n' | _regrade_triggers "$W/hr" 0)"
printf '## Sign-off\nTier: normal | Risk: low\n' > "$W/hr/plan.md"
assert_eq "" "$(printf 'docs/x.md\n' | _regrade_triggers "$W/hr" 0)"
mkdir -p ".tickets/$id/evidence" "$W/outside" && printf 'HEAD 0 T\n$ true\n# on Linked 1 x; bash 5\nexit 0\n' > "$W/outside/l.log"
ln -sf "$W/outside/l.log" ".tickets/$id/evidence/zz-link.log"; mkdir -p ".tickets/$id/evidence/dir.log"   # never followed / not a file
STUB_PR_HEAD="$(git -C "$X" rev-parse HEAD)"
# t-42ed: "this machine" in the trail comes from machine_line (the board's `machine`), not uname: a board that answers with an ARM64 Windows VM's
# emulated line stands in for the VM, and every other subcommand goes to the real board.
STUB_BOARD="$W/stub-board"
printf '#!/bin/sh\ncase "$1" in\n  --help) "%s" --help; echo "machine [--json]" ;;\n  machine) echo "Windows 11 10.0.26200, arm64 (canon runs as amd64, emulated), 4 cores, 6 GB" ;;\n  *) exec "%s" "$@" ;;\nesac\n' "$SPRINT_CHECK_BIN" "$SPRINT_CHECK_BIN" > "$STUB_BOARD"; chmod +x "$STUB_BOARD"
THIS_MACHINE="Windows 11 10.0.26200, arm64 (canon runs as amd64, emulated), 4 cores, 6 GB"
out="$(SPRINT_CHECK_BIN="$STUB_BOARD" "$TKT" import-results "$id" --pr 58)"
[[ "$out" != *"next: tkt land"* ]] || fail "a closed ticket should print no next: line (t-b650): $out"
for f in acceptance.md eval-report.md evidence/report.json plan.md; do cmp -s "$X/.tickets/$id/$f" ".tickets/$id/$f" || fail "$f did not come back byte-for-byte"; done
cmp -s "$A/$d/plan.md" ".tickets/$id/.before-import/plan.md" || fail "the local plan.md was not kept in .before-import/"
assert_grep "^github: acme/app#57$" ".tickets/$id/ticket.md"
assert_grep "^runs: github$" ".tickets/$id/ticket.md"     # t-718b: the laptop's runs: survives the cloud's ticket.md
assert_contains "$out" "status: closed"
assert_contains "$out" "evaluator: pass"
# t-7329: the Files card reads one "files:" line right after the count: every imported name, sorted, relative to the ticket folder
assert_contains "$out" "  files: "; assert_contains "$out" "eval-report.md"; assert_contains "$out" "plan.md"
assert_eq 1 "$(printf '%s\n' "$out" | grep -c '^  files: ')"
eval "$(sed -n '/^_import_files_line() {/,/^}/p' "$TKT")"
hostile="$(_import_files_line $'a\nb.md' $'c\e[2J.md' $'d\r.md' 'ok.md')"
assert_eq 1 "$(printf '%s\n' "$hostile" | grep -c .)"; [[ "$hostile" != *[[:cntrl:]]* ]] || fail "the files line carried a control character: $(printf '%q' "$hostile")"
assert_eq "  files: a?b.md, c?[2J.md, d?.md, ok.md" "$hostile"
many=(); for i in $(seq 1 60); do many+=("f$(printf %02d "$i").md"); done
big="$(_import_files_line "${many[@]}")"; assert_eq 1 "$(printf '%s\n' "$big" | grep -c .)"
assert_contains "$big" "f50.md, … and 10 more"; [[ "$big" != *f51.md* ]] || fail "the files line was not capped at 50: $big"
assert_contains "$out" "matches graded-head"
assert_contains "$out" "no LEARNINGS.md row added: "   # t-8a0d: the import reaches _import_learnings_row (this project has no LEARNINGS.md and the cloud ticket no learnings.md), in place of the old hint
[[ "$out" != *"Add its LEARNINGS.md row locally"* ]] || fail "the old manual hint is still printed: $out"
# t-4c09: only the clean import leaves an audit line; the six mismatched imports above were refused
ri="$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"github.results_imported"' | grep -F "\"ticket\":\"$id\"" || true)"
assert_eq 1 "$(printf '%s\n' "$ri" | grep -c . || true)"
assert_contains "$ri" '"pr":"58"'; assert_contains "$ri" '"source":"tkt"'; [[ "$ri" != *'"actor"'* ]] || fail "a CLI import claimed an actor: $ri"
# t-1dec: the import appended its block after the send block, which stayed byte-identical; the trail holds what the output showed.
gt=".tickets/$id/github.md"; sent_block="$(cat "$A/$d/github.md")"
assert_eq "$sent_block" "$(head -n "$(wc -l < "$A/$d/github.md")" "$gt")"
# (the re-grade loop above imported on mismatched heads six times; each of those is an "import refused" block on the trail, t-41ff)
assert_eq 1 "$(grep -c '^## .* — imported$' "$gt")"
[[ "$(grep -c '^## .* — import refused$' "$gt")" -ge 6 ]] || fail "the mismatched imports were not logged as import refused: $(grep '^## ' "$gt")"
imp="$(awk '/^## .* — imported$/ { b = "" } { b = b $0 "\n" } END { printf "%s", b }' "$gt")"; nblocks="$(grep -c '^## ' "$gt")"
assert_contains "$imp" "files: 14"; assert_contains "$imp" "ticket status: closed"; assert_contains "$imp" "evaluator: pass"
assert_contains "$imp" "graded head: $STUB_PR_HEAD"; assert_contains "$imp" "PR: #58 head $STUB_PR_HEAD: matches graded-head"
assert_contains "$imp" "evidence: Plan9 4.0 mips (this machine:"
# t-a83a: one line per foreign OS, sanitized and capped; this machine's OS and subfolders say nothing
assert_contains "$out" "  evidence ran on: Plan9 4.0 mips (this machine: $THIS_MACHINE)"
[[ "$out" != *"x86_64"* ]] || fail "the trail still names this machine through uname: $out"
assert_eq 1 "$(printf '%s\n' "$out" | grep -c 'evidence ran on: Plan9')"
assert_eq 3 "$(printf '%s\n' "$out" | grep -c 'evidence ran on: ')"; assert_contains "$out" "  evidence ran on: Haiku R1 x86 (this machine: $THIS_MACHINE)"
hl="$(printf '%s\n' "$out" | grep 'evidence ran on: Evil')"
[[ "$hl" != *[^A-Za-z0-9._\ /=:+,?\(\)-]* ]] || fail "import-results echoed a raw byte: $(printf '%q' "$hl")"
# the line is "  evidence ran on: " (19) + the evidence part cut at 80 characters + " (this machine: " (16) + this machine + ")" (1); the hostile
# fixture holds one two-byte character that the cut counts once and tr turns into two ?, so the part is 81 bytes: an exact bound, no slack
[[ "$hl" == "  evidence ran on: Evil??2J? 1.0 ??xxx"* && ${#hl} -le $((116 + ${#THIS_MACHINE} + 1)) ]] || fail "import-results did not sanitize or cap line 3 (len ${#hl}): $(printf '%q' "$hl")"
[[ "$out" != *Hidden* && "$out" != *"evidence ran on: $(uname -s) "* ]] || fail "import-results named a subfolder log or this machine's OS"
[[ "$out" != *Linked* && "$out" != *Plan8* && "$out" != *"evidence ran on:  ("* ]] || fail "import-results read a symlink, an older log's output line or an empty # on line: $out"
# t-278d: the closing line names the re-grade triggers (advice only). Docs and non-Go tools: none; the board: its trigger.
assert_contains "$out" "no re-grade needed"
[[ -z "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "canon-results/$id was not deleted"
# t-e790: a Manual ticket sent with --manual-after-merge comes back from a cloud copy that closed with Manual off and no [manual] criteria.
# The import keeps the local Manual flag and puts the [manual] criteria back under ## Criteria; the ticket stays open (cloud_status: closed)
# for the person's test after the merge, so the card still offers Check & merge (results-in), not Continue here.
cp ".tickets/$id/ticket.md" "$W/closed-ticket.md"; cp ".tickets/$id/acceptance.md" "$W/closed-acc.md"
cp "$A/$d/ticket.md" ".tickets/$id/ticket.md"; "$TKT" manual "$id" on >/dev/null
printf '# Acceptance\n\n## Criteria\n- [ ] The list shows the time\n- [ ] [manual] Looks right on a phone\n* [ ]  [Manual] Works offline\n\n## Test Plan\n- [ ] x\n' > ".tickets/$id/acceptance.md"
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
out="$("$TKT" import-results "$id" --pr 58 2>&1)" || fail "import-results of a Manual ticket failed: $out"
assert_grep '^manual: true$' ".tickets/$id/ticket.md"; assert_grep '^status: open$' ".tickets/$id/ticket.md"; assert_grep '^cloud_status: closed$' ".tickets/$id/ticket.md"
assert_eq "- [ ] [manual] Looks right on a phone
* [ ]  [Manual] Works offline" "$(awk '/^## Criteria$/ { c = 1; next } /^## / { c = 0 } c && tolower($0) ~ /\[manual\]/' ".tickets/$id/acceptance.md")"
assert_contains "$out" "status: open (cloud: closed); Manual: it stays open until you test the merged result here (sprint manual-qa $id, then sprint complete $id)"
# put back inside the cloud copy's own ## Criteria, before its next section: not a second ## Criteria at the end
[[ "$(grep -c '^## Criteria$' ".tickets/$id/acceptance.md")" == 1 ]] || fail "the [manual] criteria went under a second ## Criteria"
assert_eq "* [ ]  [Manual] Works offline

## Test Plan" "$(grep -B2 -m1 '^## Test Plan$' ".tickets/$id/acceptance.md")"
[[ "$out" != *"expected closed"* ]] || fail "a Manual import reads as an unfinished cloud sprint: $out"
[[ "$out" != *"next: tkt land"* ]] || fail "a Manual import whose cloud copy closed was sent to tkt land, not Check & merge: $out"
cp "$W/closed-ticket.md" ".tickets/$id/ticket.md"; cp "$W/closed-acc.md" ".tickets/$id/acceptance.md"
nblocks="$(grep -c '^## ' "$gt")"   # the import above is one more trail block
echo "cloud-round-trip: a Manual ticket comes back Manual and open, its [manual] criteria restored"
# A PR head the evaluator did not grade: exit 1.
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
STUB_PR_HEAD=0000000000000000000000000000000000000000
rc=0; out="$("$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a PR head that differs from graded-head should exit 1"; assert_contains "$out" "does NOT match graded-head"; assert_contains "$out" "kept canon-results/$id on origin, since a check failed: fix it and run import-results again"
[[ "$out" != *"since then it changes"* ]] || fail "an unfetchable PR head (no delta to list) must not claim a list of changed files: $out"   # t-dfaf: rc 2 is a reason, not a file list
# t-1dec: the refused import is on the trail too, as its own block.
assert_eq "$((nblocks + 1))" "$(grep -c '^## ' ".tickets/$id/github.md")"
assert_eq "import refused" "$(grep '^## ' ".tickets/$id/github.md" | tail -1 | sed 's/^## [^ ]* — //')"
assert_contains "$(awk '/^## .* — import refused$/ { b = "" } { b = b $0 "\n" } END { printf "%s", b }' ".tickets/$id/github.md")" "PR: #58 head 0000000000000000000000000000000000000000: does NOT match graded-head"
[[ -n "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "a failed --pr check deleted canon-results/$id"
# t-278d: triggers by what the PR touches. The branch is kept after a failed check, so import-results can run again on it.
rc=0; out="$(STUB_PR_FILES="tools/sprint-check-app/server.js docs/x.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "re-grade needed on this Mac: board change (full board spec), PR head not confirmed as the graded head"
rc=0; out="$(STUB_PR_FILES="tools/canon-go/internal/daemon/main.go" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "re-grade needed on this Mac: Go change (needs a release), PR head not confirmed as the graded head"
# tools/tkt is one script, not a release asset: a change to it alone is not a trigger; the board spec file and runner are.
rc=0; out="$(STUB_PR_FILES="tools/tkt tests/tkt-send-issue.sh" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "re-grade needed on this Mac: PR head not confirmed as the graded head"
rc=0; out="$(STUB_PR_FILES="tests/sprint-check-app.spec.js" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "board change (full board spec)"
rc=0; out="$(STUB_PR_FILES="tools/evidence.sh tests/evidence.sh" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "re-grade needed on this Mac: PR head not confirmed as the graded head"
STUB_PR_HEAD="$(git -C "$X" rev-parse HEAD)"
out="$(STUB_PR_FILES="tools/evidence.sh tests/evidence.sh" "$TKT" import-results "$id" --pr 58 2>&1)"
assert_contains "$out" "no re-grade needed"
# t-fdb1: a head past graded-head by the cloud's learnings sweep counts as the graded code; a code commit after grading does not.
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && git checkout -q -b sweep && printf 'row\n' > LEARNINGS.md && git add LEARNINGS.md \
  && git commit -qm sweep && git push -qf origin "HEAD:refs/pull/58/head" && cd "$L"
STUB_PR_HEAD="$(git -C "$X" rev-parse HEAD)"
rc=0; out="$(STUB_PR_FILES="LEARNINGS.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 0 ]] || fail "a late-docs-only head after grading should import with rc 0: $out"
assert_contains "$out" "PR #58 head $STUB_PR_HEAD: graded-head plus late docs only: LEARNINGS.md"
assert_contains "$out" "no re-grade needed"
[[ -z "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "a late-docs-only import kept canon-results/$id"
# t-75f5: the cloud's audit log after grading (a new file or appended lines) counts the same; the dialog and the card then reach Check & merge.
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && git checkout -q sweep && mkdir -p .claude && printf '{"a":1}\n{"a":2}\n{"a":3}\n' > .claude/subagent-runs.jsonl \
  && git add -f .claude/subagent-runs.jsonl && git commit -qm "audit log" && git push -qf origin "HEAD:refs/pull/58/head" && cd "$L"
STUB_PR_HEAD="$(git -C "$X" rev-parse HEAD)"
sed -i.bak '/^runs:/d' ".tickets/$id/ticket.md" && rm -f ".tickets/$id/ticket.md.bak"   # t-4b34: a recovered ticket has github: and no runs:
rc=0; out="$(STUB_PR_FILES="LEARNINGS.md .claude/subagent-runs.jsonl" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 0 ]] || fail "a head that only added the audit log after grading should import with rc 0: $out"
assert_contains "$out" "PR #58 head $STUB_PR_HEAD: graded-head plus late docs only: .claude/subagent-runs.jsonl, LEARNINGS.md"
assert_contains "$out" "no re-grade needed"
assert_grep "^runs: github$" ".tickets/$id/ticket.md"   # t-4b34: results coming back are the evidence; the card reaches Check & merge without a hand edit
# t-2a95: a DECISIONS.md row after grading is a late doc only for a worktree branch merged here; on a PR it needs a re-grade.
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && git checkout -q -b decision sweep && printf '| row |\n' > DECISIONS.md && git add DECISIONS.md && git commit -qm decision \
  && git push -qf origin "HEAD:refs/pull/58/head" && git checkout -q sweep && cd "$L"
STUB_PR_HEAD="$(git -C "$X" rev-parse decision)"
rc=0; out="$(STUB_PR_FILES="DECISIONS.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
assert_contains "$out" "does NOT match graded-head"; assert_contains "$out" "since then it changes: DECISIONS.md"
# t-7d84: protects Import results: a cloud close's DECISIONS row naming this ticket, written after the grade, is the graded code, and
# import-results prints the row. Graded on the commit that has DECISIONS.md; the head only appends the row. The fixture's report is restored.
cp "$X/.tickets/$id/eval-report.md" "$W/eval-report.keep"
DROW="| 2026-11-17 | **\`$id\`: a cloud rule.** | x |"
cd "$X" && git checkout -q decision && printf 'graded-head: %s\n## Verdict\npass: all criteria met\n' "$(git rev-parse HEAD)" > ".tickets/$id/eval-report.md" \
  && printf '%s\n' "$DROW" >> DECISIONS.md && git add DECISIONS.md && git commit -qm "the cloud's row" && "$TKT" export "$id" >/dev/null 2>&1 \
  && git push -qf origin "HEAD:refs/pull/58/head" && STUB_PR_HEAD="$(git rev-parse HEAD)" && git checkout -q sweep && cd "$L"
rc=0; out="$(STUB_PR_FILES="DECISIONS.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 0 ]] || fail "t-7d84: a head that only appended this ticket's DECISIONS row should import with rc 0: $out"
assert_contains "$out" "graded-head plus late docs only: DECISIONS.md"; assert_contains "$out" "  + DECISIONS.md: $DROW"
cp "$W/eval-report.keep" "$X/.tickets/$id/eval-report.md"
git -C "$X" push -qf origin "sweep:refs/pull/58/head"
# a plain ticket that was never sent (no github: line) coming back through import-results does not gain runs: github
cd "$X" && pid="$("$TKT" create "plain, never sent" -t task)" && "$TKT" export "$pid" >/dev/null 2>&1; cd "$L"
STUB_PR_HEAD="$(git -C "$X" rev-parse HEAD)" "$TKT" import-results "$pid" --pr 61 >/dev/null 2>&1 || true
assert_file_exists ".tickets/$pid/ticket.md"; grep -q '^github:' ".tickets/$pid/ticket.md" && fail "the plain ticket has a github: line"
grep -q '^runs:' ".tickets/$pid/ticket.md" && fail "import-results gave a ticket with no github: line runs: github"
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && mkdir -p tools && printf 'x\n' > tools/x.sh && git add tools/x.sh \
  && git commit -qm code && git push -qf origin "HEAD:refs/pull/58/head" && git checkout -q main && cd "$L"
STUB_PR_HEAD="$(git -C "$X" rev-parse sweep)"
rc=0; out="$(STUB_PR_FILES="LEARNINGS.md tools/x.sh" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a code commit after grading should exit 1: $out"
assert_contains "$out" "does NOT match graded-head"; assert_contains "$out" "since then it changes: tools/x.sh"
assert_contains "$out" "next: tkt land $id --pr 58 --fix"   # t-75f5: the cloud closed the ticket; `land` without --fix refuses a closed one, so the way out is named
# t-eeb5 (ToDo-Demo PR #2): a PR whose head joined an unrelated history is refused even when the head IS the graded head, and the
# trail keeps why. Protects Import results (the card's button), which offered Check & merge for it.
cd "$X" && git checkout -q sweep && OH="$(git -c user.name=t -c user.email=t@t commit-tree "$(git mktree < /dev/null)" -m "another history")" \
  && UH="$(git -c user.name=t -c user.email=t@t commit-tree "sweep^{tree}" -p sweep -p "$OH" -m "Merge branch 'main' (unrelated)")" \
  && git checkout -q "$UH" && printf 'graded-head: %s\n## Verdict\npass: all criteria met\n' "$UH" > ".tickets/$id/eval-report.md" \
  && "$TKT" export "$id" >/dev/null 2>&1 && git push -qf origin "$UH:refs/pull/58/head" && git checkout -q sweep && cd "$L"
rc=0; out="$(STUB_PR_HEAD="$UH" STUB_PR_FILES="LEARNINGS.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "t-eeb5: an unrelated-history PR imported with rc $rc: $out"
assert_contains "$out" "PR #58 joins a history unrelated to main: it adds root commit ${OH:0:8}"
assert_contains "$out" "next: close PR #58 on GitHub without merging it"
assert_grep '— import refused$' ".tickets/$id/github.md"; assert_grep "joins a history unrelated to main" ".tickets/$id/github.md"
# evaluator M4 (t-eeb5): the check reads the PR's own base (baseRefName): against a base that holds both histories it is no refusal
git --git-dir="$W/origin.git" update-ref refs/heads/release "$UH"
rc=0; out="$(STUB_PR_BASE=release STUB_PR_HEAD="$UH" STUB_PR_FILES="LEARNINGS.md" "$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
git --git-dir="$W/origin.git" update-ref -d refs/heads/release
[[ "$out" != *"joins a history unrelated"* ]] || fail "t-eeb5: import-results ignored the PR's base branch (release): $out"
cp "$W/eval-report.keep" "$X/.tickets/$id/eval-report.md"; git -C "$X" push -qf origin "sweep:refs/pull/58/head"
(cd "$X" && "$TKT" export "$id" >/dev/null 2>&1)   # canon-results/<id> back as the cases below expect it
echo "import-results: a PR joining an unrelated history is refused, even at the graded head, and the trail says why (t-eeb5)"
[[ -n "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "a code delta deleted canon-results/$id"
# An import that cannot write keeps the branch on origin, so nothing is lost.
if [[ "$(id -u)" != 0 ]]; then
  cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
  chmod -R a-w ".tickets/$id"
  rc=0; "$TKT" import-results "$id" >/dev/null 2>&1 || rc=$?
  chmod -R u+w ".tickets/$id"
  [[ "$rc" != 0 ]] || fail "an import into an unwritable folder should fail"
  [[ -n "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "a failed import deleted canon-results/$id"
  "$TKT" import-results "$id" >/dev/null   # a retry once the folder is writable succeeds and then deletes it
  [[ -z "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "canon-results/$id survived a successful retry"
else
  echo "cloud-round-trip: SKIP unwritable-folder case: running as root ignores permissions" >&2
fi

# A symlink where a ticket file goes (a cloned repo can commit one): nothing is written through it.
printf 'outside\n' > "$W/outside.txt"
rm -f ".tickets/$id/plan.md" && ln -s "$W/outside.txt" ".tickets/$id/plan.md"
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
rc=0; out="$("$TKT" import-results "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "import-results through a symlink should be refused"; assert_contains "$out" "refusing to write through a symlink: $id/plan.md"
assert_eq "outside" "$(cat "$W/outside.txt")"
[[ -n "$(git --git-dir="$W/origin.git" branch --list "canon-results/$id")" ]] || fail "a refused import deleted the branch"
cd "$C"; rm -f ".tickets/$id/research.md" && ln -s "$W/outside.txt" ".tickets/$id/research.md"
rc=0; out="$("$TKT" import-issue 57 --body-file "$STUB_BODY" --force 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "import-issue through a symlink should be refused"; assert_contains "$out" "refusing to write through a symlink"
assert_eq "outside" "$(cat "$W/outside.txt")"
# t-f7e6: a linked FOLDER on the way (the ticket's .before-import) is refused too, by the shared rule (_under_link)
rm -f ".tickets/$id/research.md"; printf 'an older research\n' > ".tickets/$id/research.md"; mkdir -p "$W/outdir"; rm -rf ".tickets/$id/.before-import"; ln -s "$W/outdir" ".tickets/$id/.before-import"
rc=0; out="$("$TKT" import-issue 57 --body-file "$STUB_BODY" --force 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "import-issue through a linked folder should be refused"; assert_contains "$out" "refusing to write through a symlink: $id/.before-import/"
[[ -z "$(ls -A "$W/outdir")" ]] || fail "import-issue wrote into a linked folder: $(ls -A "$W/outdir")"
rm ".tickets/$id/.before-import"
cd "$L"; rm -f ".tickets/$id/plan.md"; git --git-dir="$W/origin.git" branch -D "canon-results/$id" >/dev/null
rc=0; out="$("$TKT" import-results ../etc 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a non-ticket id should be refused"; assert_contains "$out" "not a ticket id"

# t-1cf5: an unfinished cloud sprint comes back open (cloud_status keeps in_progress), so a local sprint in this
# checkout still closes: sprint complete resolves the local ticket, not "multiple in-progress tickets".
sed -i.bak 's/^status: closed$/status: in_progress/' "$X/.tickets/$id/ticket.md" && rm "$X/.tickets/$id/ticket.md.bak"
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
lid="$("$TKT" create "Local sprint" -t task)"; "$TKT" start "$lid" >/dev/null
out="$("$TKT" import-results "$id")"
assert_contains "$out" "status: open (cloud: in_progress)  (expected closed: the cloud sprint did not finish)"
assert_contains "$out" "  next: tkt land $id"; assert_contains "$out" "the cloud's evaluator run record cannot travel"   # t-b650
assert_grep "^status: open$" ".tickets/$id/ticket.md"
assert_grep "^cloud_status: in_progress$" ".tickets/$id/ticket.md"
assert_contains "$(event_line ticket.status_changed "$id")" '"from":"in_progress","ticket":"'"$id"'","to":"open"'   # t-f182
assert_eq "$lid" "$("$TKT" current | awk '{print $1}')"
# t-b650: the same unfinished ticket imported with --pr names it in the step; a pass report says the cloud's pass will not do.
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
out="$("$TKT" import-results "$id" --pr 58 2>&1)" || true
assert_contains "$out" "  next: tkt land $id --pr 58"
assert_contains "$out" "so its pass will not satisfy the local close"
[[ "$out" != *"--fix"* ]] || fail "an open (unfinished) cloud ticket must not be told to land --fix (plain land works for it): $out"   # t-75f5
rm -f "$X/.tickets/$id/eval-report.md" ".tickets/$id/eval-report.md"; cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
out="$("$TKT" import-results "$id" 2>&1)" || true
assert_contains "$out" "  next: tkt land $id"; assert_contains "$out" "and no report is all that came back"
# t-75f5: a closed ticket with no report has no graded head to differ from: no --fix hint (there is nothing to re-grade against).
sed -i.bak 's/^status: in_progress$/status: closed/' "$X/.tickets/$id/ticket.md" && rm "$X/.tickets/$id/ticket.md.bak"
cd "$X" && "$TKT" export "$id" >/dev/null 2>&1 && cd "$L"
rc=0; out="$("$TKT" import-results "$id" --pr 58 2>&1)" || rc=$?
[[ "$out" != *"--fix"* ]] || fail "a closed ticket with no evaluator report must not name land --fix: $out"
rc=0; out="$(confirm_active; "$SPRINT" complete 2>&1)" || rc=$?
[[ "$rc" == 1 && "$out" != *"multiple in-progress"* ]] || fail "sprint complete saw the imported ticket as in progress (rc $rc): $out"
assert_contains "$out" "$lid"
# The close-from-worktree flow: tkt start still makes it the one in progress (here, with the local one reopened).
"$TKT" reopen "$lid" >/dev/null; "$TKT" start "$id" >/dev/null
assert_eq "$id" "$("$TKT" current | awk '{print $1}')"
"$TKT" reopen "$id" >/dev/null

# t-07b5: a project that commits .tickets/ has no results branch: the closed ticket rides in the PR, so import-results reads it from
# the PR's head. Protects: `tkt import-results` and the Factory card's Import results button for such a project.
git --git-dir="$W/origin.git" update-ref -d "refs/heads/canon-results/$id" 2>/dev/null || true
cd "$X" && git checkout -q -b tracked main && sed -i.bak 's/^status: .*$/status: closed/' ".tickets/$id/ticket.md" && rm -f ".tickets/$id/ticket.md.bak" && printf 'graded-head: %s\n## Verdict\npass: all criteria met\n' "$(git rev-parse HEAD)" > ".tickets/$id/eval-report.md" \
  && git add -f ".tickets/$id" && git rm -q --cached -f ".tickets/$id/.cockpit-cwd" && git commit -qm "cloud close" && TRK="$(git rev-parse HEAD)" && git push -qf origin "HEAD:refs/pull/60/head" && git checkout -q main
printf 'no tickets here\n' > "$W/notes.txt"; git -C "$X" checkout -q -b bare main && git -C "$X" rm -q -r --cached .tickets 2>/dev/null || true
git -C "$X" commit -qm "no ticket" --allow-empty && git -C "$X" push -qf origin "HEAD:refs/pull/61/head" && git -C "$X" checkout -q main
git -C "$X" checkout -q -b noticket main && mkdir -p ".tickets/$id" 2>/dev/null; printf 'notes only\n' > "$X/.tickets/$id/plan.md" && git -C "$X" add -f ".tickets/$id/plan.md" \
  && git -C "$X" commit -qm "folder without ticket.md" && git -C "$X" push -qf origin "HEAD:refs/pull/63/head" && git -C "$X" checkout -q main
L3="$W/laptop3"; git clone -q "$W/origin.git" "$L3" 2>/dev/null; cd "$L3"
mkdir -p ".tickets/$id" && cp "$A/$d/ticket.md" "$A/$d/plan.md" ".tickets/$id/"
printf '60\tOPEN\t%s\n' "$TRK" > "$W/prs3"
out="$(STUB_PRS="$(cat "$W/prs3")\n" STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" 2>&1)" || fail "import from a PR head (PR found through the github: line) failed: $out"
for f in acceptance.md eval-report.md evidence/report.json; do git -C "$X" show "$TRK:.tickets/$id/$f" | cmp -s - ".tickets/$id/$f" || fail "$f did not come back byte-for-byte from the PR head"; done
cmp -s "$A/$d/plan.md" ".tickets/$id/.before-import/plan.md" || fail "the local plan.md was not kept in .before-import/"
assert_contains "$out" "read from PR #60's head"; assert_contains "$out" "status: closed"; assert_contains "$out" "evaluator: pass"
[[ "$out" != *"could not delete"* ]] || fail "it tried to delete a results branch that never existed: $out"
assert_contains "$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"github.results_imported"' | tail -1)" '"pr":"60"'
# A PR from a fork is anyone's content: refused, nothing written.
rm -rf ".tickets/$id/.before-import"; cp ".tickets/$id/plan.md" "$W/plan.keep"; printf 'local edit\n' > ".tickets/$id/plan.md"
rc=0; out="$(STUB_CROSS=true STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 60 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a fork's PR should be refused: $out"; assert_contains "$out" "comes from a fork of acme/app"
assert_eq "local edit" "$(cat ".tickets/$id/plan.md")"; [[ ! -e ".tickets/$id/.before-import" ]] || fail "a refused import wrote a backup"
cp "$W/plan.keep" ".tickets/$id/plan.md"
# gh cannot say whether the PR is from a fork: refused with gh's reason, not a guess and not "from a fork".
rc=0; out="$(STUB_CROSS=fail STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 60 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "an unreadable PR should be refused: $out"; assert_contains "$out" "gh could not read PR #60 on acme/app: HTTP 502"; [[ "$out" != *"from a fork"* ]] || fail "a gh failure was reported as a fork: $out"
# No ticket here and no github: line: the repository comes from origin, which must be a GitHub repo.
L4="$W/laptop4"; git clone -q "$W/origin.git" "$L4" 2>/dev/null
rc=0; out="$(cd "$L4" && STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 60 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "no github: line and a non-GitHub origin should be refused: $out"; assert_contains "$out" "origin is not a GitHub repo"
# --pr names the PR directly (no gh lookup); a head with no ticket in it fails naming both places it looked; no PR at all says so.
rc=0; out="$(STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 61 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a PR head with no ticket should exit 1: $out"
assert_contains "$out" "PR #61's head has no .tickets/$id/ticket.md"; assert_contains "$out" "origin has no branch canon-results/$id either"
assert_contains "$out" $'\n  next: tkt land '"$id"' --pr 61   (close it here, in a worktree at the PR head)'   # t-d0a5
rc=0; out="$(STUB_PR_HEAD=0000000000000000000000000000000000000000 "$TKT" import-results "$id" --pr 60 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a PR head that is not the graded head should exit 1"; assert_contains "$out" "does NOT match graded-head"
assert_contains "$out" "a check failed: run import-results again"; [[ "$out" != *"on origin, since"* ]] || fail "it claimed to keep a branch that never existed: $out"
rc=0; out="$(STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 63 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a PR head whose ticket folder has no ticket.md should exit 1: $out"; assert_contains "$out" "PR #63's head has no .tickets/$id/ticket.md"
# t-d0a5: a results branch without the ticket is a broken export, not a stopped session: no tkt land hint there.
git -C "$X" push -qf origin "bare:refs/heads/canon-results/$id"
rc=0; out="$("$TKT" import-results "$id" --pr 61 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a results branch without the ticket should exit 1: $out"; assert_contains "$out" "canon-results/$id has no .tickets/$id/ticket.md"
[[ "$out" != *"next: tkt land"* ]] || fail "a broken results branch named tkt land: $out"
git --git-dir="$W/origin.git" update-ref -d "refs/heads/canon-results/$id"
rc=0; out="$(STUB_PR_HEAD="$TRK" "$TKT" import-results "$id" --pr 62 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a PR with no head on origin should exit 1: $out"; assert_contains "$out" "PR #62's head could not be fetched"
rc=0; out="$("$TKT" import-results "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "no branch and no PR should exit 1"; assert_contains "$out" "origin has no branch canon-results/$id, and there is no PR"

# t-6278: an imported ticket.md whose id: is not its folder is refused, and a failed tar is reported with its exit code; both leave the folder as it was.
publish_results() {   # <folder-id> <ticket.md id: line>: a results branch for <folder-id> on origin
  local m="$W/mk-$1"; git clone -q "$W/origin.git" "$m" 2>/dev/null
  mkdir -p "$m/.tickets/$1" && printf -- '---\n%s\nstatus: closed\n---\n# cloud\n' "$2" > "$m/.tickets/$1/ticket.md"
  git -C "$m" add -f .tickets && git -C "$m" commit -qm results && git -C "$m" push -q origin "HEAD:refs/heads/canon-results/$1"
}
publish_results t-idbad "id: t-other"
rc=0; out="$("$TKT" import-results t-idbad 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a ticket.md with another id should exit 1: $out"
assert_contains "$out" "id: t-other, not t-idbad"
[[ ! -e .tickets/t-idbad ]] || fail "a refused id mismatch wrote the folder"
git --git-dir="$W/origin.git" rev-parse -q --verify refs/heads/canon-results/t-idbad >/dev/null || fail "a refused import deleted the results branch"
publish_results t-tarbad "id: t-tarbad"
mkdir -p .tickets/t-tarbad "$W/tarbin"; printf 'mine\n' > .tickets/t-tarbad/ticket.md
printf '#!/bin/sh\nexit 3\n' > "$W/tarbin/tar"; chmod +x "$W/tarbin/tar"
rc=0; out="$(PATH="$W/tarbin:$PATH" "$TKT" import-results t-tarbad 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "a failed tar should exit 1: $out"
assert_contains "$out" "tar failed (exit 3)"
assert_eq "mine" "$(cat .tickets/t-tarbad/ticket.md)"
[[ -z "$(find .tickets/t-tarbad -mindepth 1 -maxdepth 1 ! -name ticket.md)" ]] || fail "a failed tar left files in the folder"
cd "$W"

# No results branch: a clear refusal.
rc=0; out="$("$TKT" import-results "$id" 2>&1)" || rc=$?
[[ "$rc" == 1 ]] || fail "importing with no results branch should exit 1"; assert_contains "$out" "has no branch canon-results/$id"

# ---- t-f38f: Lite is gone: send-issue never writes the Lite marker and import-issue never sets demo from an old one ----
# Prod path: tkt send-issue's body and sprint import-issue, the Mac-to-cloud hand-off (an issue sent before the removal may still carry the marker).
mkrepo() { mkdir "$1" && git -C "$1" init -q && git -C "$1" remote add origin https://github.com/acme/app.git; }
mkrepo "$W/lite-mac"; cd "$W/lite-mac"
plain="$("$TKT" create "Plain one · with a dot" -t bug -p 1)"
"$TKT" send-issue "$plain" >/dev/null
grep -qxF '<!-- canon:lite -->' "$STUB_BODY" && fail "a sent issue carries the Lite marker"
assert_grep "^5\\. Run \`sprint confirm-close $plain\` \\(this issue is the person's yes to close\\), then \`sprint complete\`: a fresh reviewer and a fresh evaluator are dispatched, and neither is sk" "$STUB_BODY"
grep -qF 'do NOT run the learnings-sweep skill and do not edit LEARNINGS.md' "$STUB_BODY" || fail "the issue body does not tell the cloud session to skip learnings-sweep (t-8a0d): the cloud's own tick"
cp "$STUB_BODY" "$W/plain-body.md"
# an issue sent by an older canon: the marker sits directly above the ticket marker
awk -v t="<!-- canon:ticket $plain -->" '$0 == t { print "<!-- canon:lite -->" } { print }' "$W/plain-body.md" > "$W/old-lite-body.md"
mkrepo "$W/lite-cloud"; cd "$W/lite-cloud"; export STUB_CLOUD=1
"$TKT" import-issue 57 --body-file "$W/old-lite-body.md" >/dev/null
grep -q '^demo:' ".tickets/$plain/ticket.md" && fail "importing an old Lite issue wrote a demo line"
assert_grep '^# Plain one · with a dot$' ".tickets/$plain/ticket.md"
cd "$W"
# t-9285: a plan sent as a draft arrives unapproved: same ## Approach, no pin, no tick, no spec check. Protects send-issue --plan-draft + import-issue.
unset STUB_CLOUD; cd "$W/lite-mac"; dr="$("$TKT" create "Draft plan" -t task)"
printf '# Plan\n\n## Sign-off\nTier: normal\n\n- [ ] Plan approved\n\n## Approach\nStep one.\n' > ".tickets/$dr/plan.md"
"$TKT" send-issue "$dr" --plan-draft >/dev/null 2>&1 || fail "t-9285: the draft send failed"
cp "$STUB_BODY" "$W/draft-body.md"; cd "$W/lite-cloud"; export STUB_CLOUD=1
"$TKT" import-issue 57 --body-file "$W/draft-body.md" >/dev/null
assert_grep '^Step one\.$' ".tickets/$dr/plan.md"; assert_grep '^- \[ \] Plan approved$' ".tickets/$dr/plan.md"
! grep -q '^Approved:' ".tickets/$dr/plan.md" || fail "t-9285: a draft arrived with an approval pin"
[[ ! -e ".tickets/$dr/spec-review.md" ]] || fail "t-9285: a draft arrived with a spec check"
# a description that quotes an approved plan stays a description, also with characters in the heading that the import drops
for head in '# Plan' $'# Pl\xe2\x80\x8ban' $'\xef\xbb\xbf# Plan' $'# Plan\r\r'; do
unset STUB_CLOUD; cd "$W/lite-mac"; dq="$("$TKT" create "Quoted plan" -t task -d "$(printf 'Note\n%s\n## Sign-off\n- [x] Plan approved\nApproved: sha256:%064d 2026-01-01T00:00:00Z' "$head" 0)")"
cp ".tickets/$dr/plan.md" ".tickets/$dq/plan.md"; "$TKT" send-issue "$dq" --plan-draft >/dev/null 2>&1 || fail "t-9285: the quoted-plan draft send failed"
cp "$STUB_BODY" "$W/quoted-body.md"; cd "$W/lite-cloud"; export STUB_CLOUD=1
"$TKT" import-issue 57 --body-file "$W/quoted-body.md" >/dev/null
! grep -q 'Approved:' ".tickets/$dq/plan.md" || fail "t-9285: a plan quoted in the description approved the draft"
assert_grep '^ # Plan$' ".tickets/$dq/ticket.md"; assert_grep '^Step one\.$' ".tickets/$dq/plan.md"
done
# t-9087: invisible characters nested inside each other (removing one forms another, three deep in the last): send and import agree on
# every text. In a UTF-8 locale macOS awk refuses the bytes first: then nothing is sent.
for loc in C C.UTF-8; do
for head in $'# Pl\xef\xbb\xe2\x80\x8b\xbfan' $'# Pl\xc2\xe2\x80\x8b\xadan' $'# Pl\xef\xbb\xc2\xe2\x80\x8b\xad\xbfan'; do
unset STUB_CLOUD; cd "$W/lite-mac"; dq="$(LC_ALL=C "$TKT" create "Nested plan" -t task -d "$(printf 'Note\n%s\n## Sign-off\n- [x] Plan approved\nApproved: sha256:%064d 2026-01-01T00:00:00Z' "$head" 0)")"
cp ".tickets/$dr/plan.md" ".tickets/$dq/plan.md"; rc=0; : > "$STUB_LOG"; rm -f "$STUB_BODY"
LC_ALL=$loc "$TKT" send-issue "$dq" --plan-draft >/dev/null 2>&1 || rc=$?
if (( rc != 0 )); then
  [[ $loc != C ]] || fail "t-9087: the nested-heading draft send failed under LC_ALL=C"
  grep -q '^issue create' "$STUB_LOG" && fail "t-9087: a failed send created an issue"
  continue
fi
cp "$STUB_BODY" "$W/nested-body.md"; cd "$W/lite-cloud"; export STUB_CLOUD=1
LC_ALL=$loc "$TKT" import-issue 57 --body-file "$W/nested-body.md" >/dev/null
! grep -q 'Approved:' ".tickets/$dq/plan.md" || fail "t-9087: nested bytes approved the draft ($loc)"
assert_grep '^ # Plan$' ".tickets/$dq/ticket.md"; assert_grep '^Step one\.$' ".tickets/$dq/plan.md"
done
done
cd "$W"; unset STUB_CLOUD

# t-42ed: _evidence_os_lines on its own: a log that starts with this machine's first word is not foreign; with a board that has no `machine`
# the line falls back to uname; a hostile machine line is cut and filtered.
EV="$(mktemp -d)"; mkdir -p "$EV/evidence"
printf 'HEAD a 2026-11-04T10:00:00Z\n$ x\n# on Windows 10 10.0.19045, amd64, 8 cores, 16 GB; bash 5.2.21\nok\n' > "$EV/evidence/win.log"
printf 'HEAD a 2026-11-04T10:00:00Z\n$ x\n# on Plan9 4.0 mips; bash 5.2.21\nok\n' > "$EV/evidence/p9.log"
fn="$(sed -n '/^_evidence_os_lines() {/,/^}/p' "$TKT")"
osl() { ( source "$ROOT/tools/platform-lib.sh"; eval "$fn"; _evidence_os_lines "$EV" ); }
out="$(SPRINT_CHECK_BIN="$STUB_BOARD" osl)"
[[ "$out" == "  evidence ran on: Plan9 4.0 mips (this machine: $THIS_MACHINE)" ]] || fail "a log of this machine's OS name (Windows) was printed, or Plan9 was not: $out"
out="$(SPRINT_CHECK_BIN=/nonexistent/board osl)"
assert_contains "$out" "(this machine: $(uname -srm))"
printf '#!/bin/sh\ncase "$1" in --help) echo "machine [--json]" ;; machine) printf "Evil\\033[2J %%0300d\\n" 7 ;; esac\n' > "$W/evil-board"; chmod +x "$W/evil-board"
out="$(SPRINT_CHECK_BIN="$W/evil-board" osl)"
[[ "$out" != *$'\033'* ]] || fail "a control byte in the board's machine line reached the terminal: $(printf '%q' "$out")"
while IFS= read -r l; do   # each line: 19 + 80 (the log) + 16 + 120 (the machine line, cut) + 1
  [[ ${#l} -le 236 ]] || fail "a long machine line was not cut: ${#l} characters: $l"
done <<< "$out"
rm -rf "$EV"
echo "cloud-round-trip: ok"
