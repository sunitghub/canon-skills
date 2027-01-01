#!/usr/bin/env bash
# doc-mirror-parity — verify that the sprint/wrapup doc blocks which must stay
# in sync actually are. After H1 (shared-gate-protocol.md extraction), the
# majority of previously-duplicated content now lives in one file. This test
# verifies:
#   A: fallback git commands in shared-gate-protocol.md match security-review.md
#   B: review.md and eval.md both reference the shared file (not inline copies)
#   C: Windows `command -v` fallback clause present in start.md and wrapup/SKILL.md
#   D: base-ref branching commands match between shared-gate-protocol.md and security-review.md

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

REVIEW="$ROOT/skills/sprint/reference/review.md"
EVAL="$ROOT/skills/sprint/reference/eval.md"
SHARED="$ROOT/skills/sprint/reference/shared-gate-protocol.md"
SECURITY="$ROOT/skills/wrapup/gates/security-review.md"
START="$ROOT/skills/sprint/reference/start.md"
WRAPUP="$ROOT/skills/wrapup/SKILL.md"

# ── Check A: the two git commands in the fallback block must be byte-identical
# between shared-gate-protocol.md and security-review.md — these are the only
# two copies that still exist (review.md/eval.md now reference the shared file).
fallback_commands() {
  grep -A 2 "fall back in two tiers" "$1" | grep -oE '`git (diff|status) [^`]+`' | sort -u
}

shared_cmds="$(fallback_commands "$SHARED")"
security_cmds="$(fallback_commands "$SECURITY")"

if [[ -z "$shared_cmds" || -z "$security_cmds" ]]; then
  fail "doc-mirror-parity: could not find fallback git commands in shared-gate-protocol.md or security-review.md — extraction pattern is stale"
fi

if [[ "$shared_cmds" != "$security_cmds" ]]; then
  echo "doc-mirror-parity: FAIL — fallback git commands diverged between shared-gate-protocol.md and security-review.md"
  echo "shared-gate-protocol.md:"; echo "$shared_cmds" | sed 's/^/  /'
  echo "security-review.md:"; echo "$security_cmds" | sed 's/^/  /'
  exit 1
fi

# ── Check B: review.md and eval.md must reference shared-gate-protocol.md
# (not carry inline copies of the shared sections).
for file in "$REVIEW" "$EVAL"; do
  label="$(basename "$file")"
  if ! grep -q "shared-gate-protocol.md" "$file"; then
    fail "doc-mirror-parity: $label does not reference shared-gate-protocol.md — shared sections may have been re-inlined"
  fi
done

# ── Check C: the Windows `command -v` fallback clause must survive verbatim
# in start.md and wrapup/SKILL.md.
WINCLAUSE='`where sprint` on Windows if `command -v` returns nothing'

check_wins_clause() {
  local file="$1" label="$2"
  local count
  count="$(grep -coF "$WINCLAUSE" "$file")"
  [[ "$count" -ge 1 ]] || fail "doc-mirror-parity: $label is missing the Windows command -v fallback clause verbatim (\"$WINCLAUSE\")"
}

check_wins_clause "$START" "start.md"
check_wins_clause "$WRAPUP" "wrapup/SKILL.md"

start_occurrences="$(grep -coF "$WINCLAUSE" "$START")"
if [[ "$start_occurrences" -lt 2 ]]; then
  fail "doc-mirror-parity: start.md should have 2 occurrences of the Windows command -v fallback clause (steps 1 and 5), found $start_occurrences"
fi

# ── Check C2 (t-2595): start.md's three helper-doc reads stay conditional, and the
# start checklist that replaces them stays. An unconditional read costs ~390 lines
# on every sprint start.
# Anchor the read and its condition to the same line, so the condition can't drift elsewhere.
grep -F 'Read `tools/ticket.md` (the `tkt`/`sprint` CLI help' "$START" | grep -F "only if you need a command you don't know" >/dev/null || fail "doc-mirror-parity: start.md step 1's tools/ticket.md read is missing or no longer conditional (t-2595)"
grep -qF 'Read `standards/ticket-layout.md` (field contract, doc lifecycle, board rendering rules) only when' "$START" || fail "doc-mirror-parity: start.md step 4's standards/ticket-layout.md read is no longer conditional (t-2595)"
grep -qF 'create it from the template in `tools/handoff.md` (read that only then' "$START" || fail "doc-mirror-parity: start.md step 5's tools/handoff.md read is no longer conditional (t-2595)"
grep -qF 'Start checklist' "$START" || fail "doc-mirror-parity: start.md is missing its Start checklist (t-2595)"
# The three old unconditional forms must not come back.
[ "$(grep -cE 'Read `tools/handoff.md` \(same resolution|1\. \*\*Ticket and context\.\*\* Read `tools/ticket.md`|^   - Read `standards/ticket-layout.md` for' "$START")" -eq 0 ] || fail "doc-mirror-parity: start.md has an unconditional helper-doc read again (t-2595)"

# ── Check C3 (t-de16): the reviewer's concern labels have one owner — tools/sprint's
# REVIEW_CONCERNS array, which _gate_review_notes_shape enforces at close. review.md's report
# template must show each label, or a reviewer following it would be rejected at close.
concerns_line="$(grep -m1 '^REVIEW_CONCERNS=' "$ROOT/tools/sprint")" || fail "doc-mirror-parity: tools/sprint has no REVIEW_CONCERNS array (t-de16)"
concern_count=0
while IFS= read -r label; do
  [[ -n "$label" ]] || continue
  concern_count=$((concern_count + 1))
  grep -qF "$label:" "$ROOT/skills/sprint/reference/review.md" || fail "doc-mirror-parity: review.md's report template is missing the '$label:' concern line that tools/sprint requires at close (t-de16)"
done < <(grep -oE '"[^"]+"' <<<"$concerns_line" | tr -d '"')
[[ "$concern_count" -ge 5 ]] || fail "doc-mirror-parity: expected >= 5 review concern labels in tools/sprint, found $concern_count (t-de16)"
# t-f13a: the same for the triage buckets (REVIEW_BUCKETS).
buckets_line="$(grep -m1 '^REVIEW_BUCKETS=' "$ROOT/tools/sprint")" || fail "doc-mirror-parity: tools/sprint has no REVIEW_BUCKETS array (t-f13a)"
bucket_count=0
while IFS= read -r label; do
  [[ -n "$label" ]] || continue
  bucket_count=$((bucket_count + 1))
  grep -qF "$label:" "$ROOT/skills/sprint/reference/review.md" || fail "doc-mirror-parity: review.md's report template is missing the '$label:' triage line that tools/sprint requires at close (t-f13a)"
done < <(grep -oE '"[^"]+"' <<<"$buckets_line" | tr -d '"')
[[ "$bucket_count" -eq 4 ]] || fail "doc-mirror-parity: expected 4 triage buckets in tools/sprint, found $bucket_count (t-f13a)"

# t-f74e: both gate prompts tell the agent to name a promoted rule's id (`id: P-nnn`) in a finding it falls under; promoted-report counts those citations.
for f in "$ROOT/skills/sprint/reference/review.md" "$ROOT/skills/sprint/reference/eval.md"; do
  grep -qF 'name that id in the finding' "$f" || fail "doc-mirror-parity: $(basename "$f") lost the phrase telling the agent to name a promoted rule's P-id in a finding (t-f74e)"
done

# t-70f2: the finding classes have one owner, tools/finding-classes.tsv; review.md lists the same slugs (the gate picks one per finding) and eval.md points at them.
fc_tsv="$(grep -v '^#' "$ROOT/tools/finding-classes.tsv" | cut -f1 | LC_ALL=C sort)"
fc_doc="$(grep -m1 '^   \*\*Finding classes\*\*' "$ROOT/skills/sprint/reference/review.md" | sed 's/^.*): //; s/\.$//' | tr -d ' ' | tr ',' '\n' | LC_ALL=C sort)"
[[ -n "$fc_tsv" && "$fc_tsv" == "$fc_doc" ]] || fail "doc-mirror-parity: review.md's Finding classes list differs from tools/finding-classes.tsv (t-70f2)"
grep -qF '[class: <slug>]' "$ROOT/skills/sprint/reference/eval.md" || fail "doc-mirror-parity: eval.md lost the [class: <slug>] tag on a finding (t-70f2)"
grep -qF 'class: <slug>]` (repeat the label' "$ROOT/skills/sprint/reference/review.md" || fail "doc-mirror-parity: review.md's finding grammar lost the class tag (t-70f2)"

# ── Check D: base-ref branching commands must match between
# shared-gate-protocol.md and security-review.md.
base_ref_commands() {
  grep -oE 'git diff --name-only <base-ref> HEAD|git diff --name-only \$\(sprint base-ref\) HEAD' "$1" | sort -u   # t-99d2: was merge-base HEAD origin/main
}

shared_baseref="$(base_ref_commands "$SHARED")"
security_baseref="$(base_ref_commands "$SECURITY")"

if [[ -z "$shared_baseref" || -z "$security_baseref" ]]; then
  fail "doc-mirror-parity: could not find base-ref branching commands in shared-gate-protocol.md or security-review.md — extraction pattern is stale"
fi

if [[ "$shared_baseref" != "$security_baseref" ]]; then
  echo "doc-mirror-parity: FAIL — base-ref branching commands diverged between shared-gate-protocol.md and security-review.md"
  echo "shared-gate-protocol.md:"; echo "$shared_baseref" | sed 's/^/  /'
  echo "security-review.md:"; echo "$security_baseref" | sed 's/^/  /'
  exit 1
fi

# ── Check E: the required visual-verification convention (t-277d) must be
# present — there is no CLI gate for it (CSS-in-code defeats a file-extension
# trigger), so this lock guards the protocol language against silent deletion.
# shared-gate-protocol.md must carry the "required (not optional)" framing and
# the adjacent-element regression clause; start.md must carry the
# visual-acceptance-criterion requirement for UI-affecting sprints.
REQUIRED_VISUAL='required, not optional'
ADJACENT_CLAUSE='Check adjacent/related elements'
START_VISUAL_REQ='Visual acceptance criteria (required for UI-affecting work)'

grep -qF "$REQUIRED_VISUAL" "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md ## Self-serve visual verification is missing the 'required, not optional' framing for UI changes (t-277d)"
grep -qF "$ADJACENT_CLAUSE" "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md is missing the adjacent-element visual-regression check (t-277d)"
grep -qF "$START_VISUAL_REQ" "$START" || fail "doc-mirror-parity: start.md is missing the required visual-acceptance-criterion guidance for UI-affecting sprints (t-277d)"

# ── Check F: the citation backtick-escape rule is triplicated in
# shared-gate-protocol.md, eval.md, and review.md (each gate doc is dispatched
# to a fresh subagent independently, so the rule must be self-contained in each,
# not referenced). The three copies aren't byte-identical (surrounding prose
# differs), so this locks the load-bearing invariant phrase against silent
# divergence — the same "duplicate but lock with a parity test" pattern as
# Checks A/D, satisfying standards/efficiency.md's DRY trigger.
CITATION_ESCAPE_RULE='the board'\''s renderer treats a backslash-escaped backtick as literal'

for file in "$SHARED" "$EVAL" "$REVIEW"; do
  label="$(basename "$file")"
  grep -qF "$CITATION_ESCAPE_RULE" "$file" || fail "doc-mirror-parity: $label is missing the citation backtick-escape rule verbatim (\"$CITATION_ESCAPE_RULE\") — the citation-format wording has diverged across the gate docs"
done

# ── Check G: the scenario-backed grading language (t-c67e) must survive in
# eval.md (the evaluator runs the runner command, and never grades a runnable
# scenario item `not-run`) and start.md (scenario-backed criteria name a runner
# command and are locked before implementation). No CLI gate enforces scenario
# grading — this locks the protocol language against silent deletion, the same
# "lock the convention" pattern as Check E for t-277d.
EVAL_SCENARIO='scenario-backed criterion'
EVAL_SCENARIO_NOTRUN='do not grade it `not-run` from static reading when the command is present and runnable'
START_SCENARIO='Scenario-backed acceptance criteria'
START_ORDERING='locked at the sprint-start approval gate'

grep -qF "$EVAL_SCENARIO" "$EVAL" || fail "doc-mirror-parity: eval.md is missing the scenario-backed run-to-grade rule verbatim (\"$EVAL_SCENARIO\") (t-c67e)"
grep -qF "$EVAL_SCENARIO_NOTRUN" "$EVAL" || fail "doc-mirror-parity: eval.md is missing the scenario 'do not grade not-run when runnable' rule verbatim (t-c67e)"
grep -qF "$START_SCENARIO" "$START" || fail "doc-mirror-parity: start.md is missing the scenario-backed acceptance-criteria guidance verbatim (\"$START_SCENARIO\") (t-c67e)"
grep -qF "$START_ORDERING" "$START" || fail "doc-mirror-parity: start.md is missing the before-implementation ordering norm verbatim (\"$START_ORDERING\") (t-c67e)"

# ── Check R: the When/Then criterion style (t-77e0). `sprint start` seeds the style as a comment (never an unchecked item: the
# close gates count every `- [ ]` line), start-checklist.md says it is optional and to ask about an ambiguous trigger, and eval.md
# grades it by performing the trigger and quoting both the trigger and the response.
grep -qF -- 'performing the trigger' "$EVAL" || fail "doc-mirror-parity: eval.md lost the When/Then grading rule ('performing the trigger') (t-77e0, Check R)"
grep -qF -- 'quotes both the trigger you performed and the response you saw' "$EVAL" || fail "doc-mirror-parity: eval.md lost 'quotes both the trigger you performed and the response you saw' (t-77e0, Check R)"
grep -qF -- 'Ask about an ambiguous trigger, never guess it.' "$ROOT/skills/sprint/reference/start-checklist.md" || fail "doc-mirror-parity: start-checklist.md lost the ambiguous-trigger line (t-77e0, Check R)"

# ── Check S (t-a0ad): the evaluator's dispatch — eval.md tells it to run `sprint eval-brief`, when to look up by hand, and how much of the
# shared protocol to read: the line count ends just before the real `## Skills-path resolution`, within 9,000 bytes, and each later section
# keeps its condition.
for frag in 'Run `sprint eval-brief <id>` once, now.' 'look up by hand only what `facts` marks cut or not available' \
  'by hand when the command does not exist or is refused, or when the dispatch names a `Base ref`' \
  '- `## Skills-path resolution`: a `skills/...` path does not resolve.' \
  '- `## Report-writing safety`: Windows, Copilot CLI, or a refused or failed write.' \
  '- `## Self-serve visual verification`: the change affects rendered UI, CSS embedded in code included (its project-override rule still comes first).' \
  '- `## Base-ref derivation`: `sprint eval-brief` gave no base, or a `Base ref` was passed.' \
  'This order replaces `## Base-ref derivation`'"'"'s no-remote fallback for you' \
  'run `git rev-parse HEAD` yourself'; do
  grep -qF -- "$frag" "$EVAL" || fail "doc-mirror-parity: eval.md lost '$frag' (t-a0ad, Check S)"
done
read_to="$(sed -n 's/.*shared-gate-protocol\.md` once, lines 1 to \([0-9]*\) only.*/\1/p' "$EVAL")"
[[ "$read_to" =~ ^[0-9]+$ ]] || fail "doc-mirror-parity: eval.md names no line count for shared-gate-protocol.md (t-a0ad, Check S)"
assert_eq "$((read_to + 1))" "$(grep -n -m1 '^## Skills-path resolution$' "$SHARED" | cut -d: -f1)" "eval.md's line count must end just before ## Skills-path resolution (t-a0ad, Check S)"
(( $(sed -n "1,${read_to}p" "$SHARED" | wc -c) <= 9000 )) || fail "doc-mirror-parity: the first $read_to lines of shared-gate-protocol.md are over 9,000 bytes (t-a0ad, Check S)"

# ── Check H: the design-fit tag set (t-d92e) must stay identical between the
# code-reviewer gate definition (reviewer.md dim.3) and its user-facing doc row
# (docs/wrapup-gates.md). The two are hand-synced; this locks the principle
# vocabulary so a future edit to either side can't silently drift it.
REVIEWER_GATE="$ROOT/skills/wrapup/gates/reviewer.md"
WRAPUP_DOC="$ROOT/docs/wrapup-gates.md"

design_tags() {
  grep -oE '\[(SRP|OCP|LSP|ISP|DIP|DRY|LoD|CoC|pattern-fit)\]' "$1" | sort -u
}

gate_tags="$(design_tags "$REVIEWER_GATE")"
doc_tags="$(design_tags "$WRAPUP_DOC")"

if [[ -z "$gate_tags" || -z "$doc_tags" ]]; then
  fail "doc-mirror-parity: design-fit tags not found in reviewer.md or wrapup-gates.md — the tag-set extraction pattern is stale"
fi

if [[ "$gate_tags" != "$doc_tags" ]]; then
  echo "doc-mirror-parity: FAIL — design-fit tag set diverged between reviewer.md and docs/wrapup-gates.md"
  echo "reviewer.md:"; echo "$gate_tags" | sed 's/^/  /'
  echo "wrapup-gates.md:"; echo "$doc_tags" | sed 's/^/  /'
  exit 1
fi

# ── Check I: the gate-floor invariant "never drops below the binding
# evaluator" is intentionally distributed (not de-duplicated) across the workflow
# docs — DECISIONS.md 2026-08-07 keeps the "superset" phrasing in place as
# drift-resistant rather than consolidating it. This locks the verbatim phrase in
# each home so a demo-policy edit can't silently drop it from one — the same
# "duplicate but lock with a parity test" pattern as Checks A/D/F.
EVALUATOR_FLOOR='never drops below the binding evaluator'
COMPLETE="$ROOT/skills/sprint/reference/complete.md"
SPRINT_SKILL="$ROOT/skills/sprint/SKILL.md"
HOWITWORKS="$ROOT/docs/how-it-works.md"
AGENTS="$ROOT/AGENTS.md"

for file in "$SPRINT_SKILL" "$COMPLETE" "$HOWITWORKS" "$AGENTS"; do
  label="$(basename "$file")"
  grep -qF "$EVALUATOR_FLOOR" "$file" || fail "doc-mirror-parity: $label is missing the gate-floor invariant verbatim (\"$EVALUATOR_FLOOR\") — the demo-mode/evaluator-floor wording has drifted across the workflow docs"
done

# ── Check J: the destructive-git-command guardrail (t-00e9) is triplicated in
# shared-gate-protocol.md, eval.md, and review.md — same reasoning as Check F
# (each gate doc is dispatched to a fresh subagent independently, so the rule
# must be self-contained in each, not referenced). Live-reproduced trigger: a
# dispatched evaluator ran `git checkout` on an unrelated file to make its own
# pre-existing-failure test run green, silently discarding the user's
# uncommitted work.
NO_DESTRUCTIVE_GIT='never run git checkout, git reset, or git clean to make an unrelated failure disappear'

for file in "$SHARED" "$EVAL" "$REVIEW"; do
  label="$(basename "$file")"
  grep -qF "$NO_DESTRUCTIVE_GIT" "$file" || fail "doc-mirror-parity: $label is missing the destructive-git-command guardrail verbatim (\"$NO_DESTRUCTIVE_GIT\") — the gate-safety wording has diverged across the gate docs"
done

# ── Check L: the "probe only in a scratch copy" rule (t-bb2d) is mirrored in shared-gate-protocol.md, eval.md and review.md — each gate doc is
# dispatched to a fresh subagent on its own (same reasoning as Checks F and J), so each must carry the load-bearing fragments verbatim. Live
# trigger: an evaluator's probe ran with the real checkout as its cwd (an unchecked cd failed) and renamed the branch, committed junk and wrote
# files in and outside the repo.
SCRATCH_RULE_FRAGMENTS=(
  '**Probe only in a scratch copy**'
  'S="$(mktemp -d "${TMPDIR:-/tmp}/gate.XXXXXX")" || exit 1'
  'cd "$S/…" || exit 1'
  'never a bare `cd`'
  '`git init`, `add`, `commit`, `branch`, `config` or `worktree`'
  'write nothing outside the scratch directory'
)
for file in "$SHARED" "$EVAL" "$REVIEW"; do
  label="$(basename "$file")"
  for frag in "${SCRATCH_RULE_FRAGMENTS[@]}"; do
    grep -qF -- "$frag" "$file" || fail "doc-mirror-parity: $label is missing the scratch-copy rule fragment verbatim: $frag (t-bb2d, Check L)"
  done
done

# Every gate agent file and its Codex mirror (t-9b13: by glob, so a new gate agent is checked without a fifth list)
GATE_AGENT_FILES=("$ROOT"/agents/canon-*.md "$ROOT"/agents/codex/canon-*.toml)
(( ${#GATE_AGENT_FILES[@]} >= 6 )) || fail "doc-mirror-parity: expected at least 3 gate agents and 3 Codex mirrors, found ${#GATE_AGENT_FILES[@]}"
# ── Check M: the "pin the environment" rule (t-ce0b) lives in shared-gate-protocol.md and is mirrored in the two agent files and the two Codex
# files — a gate may read only its agent file first. Live trigger: a reviewer ran `canon update` in a scratch clone and re-linked the user's
# registered projects. The four mirrors carry the same sentence; the owner carries the paragraph.
PIN_RULE_FRAGMENTS=(
  '`canon update`, `skills.sh`, `install.sh`'
  '`HOME`, `CANON_HOME`, `TMPDIR` and `XDG_CONFIG_HOME`'
  'fresh `mktemp -d`'
  'gate scope'
)
for file in "$SHARED" "${GATE_AGENT_FILES[@]}"; do
  label="${file#"$ROOT"/}"
  for frag in "${PIN_RULE_FRAGMENTS[@]}"; do
    grep -qF -- "$frag" "$file" || fail "doc-mirror-parity: $label is missing the pin-the-environment rule fragment verbatim: $frag (t-ce0b, Check M)"
  done
done
# The verb and the condition carry the rule: a flipped "Never run ... unless" must not pass on its nouns alone.
grep -qF -- "refuse the user's REAL \`HOME\` and \`CANON_HOME\`" "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md lost the dispatcher-scope rule 'refuse the user's REAL HOME and CANON_HOME' (t-b7df, t-9fb1, Check M)"
for file in "${GATE_AGENT_FILES[@]}"; do
  grep -qF -- 'Never run `canon update`, `skills.sh`, `install.sh`, an uninstall or the daemon with your real `HOME`/`CANON_HOME`' "$file" || fail "doc-mirror-parity: ${file#"$ROOT"/} lost the 'Never run ... unless' sentence (t-ce0b, Check M)"
done
# t-5d4e: canon's docs sit behind a link outside the project; a regex sed there stops a gate on a permission prompt. The owner holds the
# paragraph, the four gate agent files the same sentence (a gate may read only its agent file).
grep -qF -- "**Read canon's docs without a regex \`sed\`**" "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md lost the no-regex-sed paragraph (t-5d4e, Check M)"
for file in "${GATE_AGENT_FILES[@]}"; do
  grep -qF -- 'never `sed` with a `/regex/` address' "$file" || fail "doc-mirror-parity: ${file#"$ROOT"/} lost the no-regex-sed sentence (t-5d4e, Check M)"
done
# t-85dc: a gate returns with nothing it started still running, or its first completion notice is interim and the logged cost is too small. The
# owner holds the paragraph; the two agent files and the two Codex files carry the same sentence (a gate may read only its agent file).
grep -qF -- '**Leave nothing running when you return.**' "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md lost the '**Leave nothing running when you return.**' paragraph (t-85dc, Check M)"
for file in "${GATE_AGENT_FILES[@]}"; do
  joined="$(tr '\n' ' ' < "$file" | tr -d '`')"
  label="${file#"$ROOT"/}"
  [[ "$joined" == *"never poll it (no sleep, no reading its output file, no wait loop): end your turn and you are resumed with its result"* ]] || fail "doc-mirror-parity: $label lost the move rule: never poll a moved command (t-47b3, Check M)"
  [[ "$joined" != *"and start no background process you cannot stop"* ]] || fail "doc-mirror-parity: $label still carries the pre-t-47b3 'Return only when' sentence (t-47b3, Check M)"
done
grep -qF -- 'If the harness moves a command to the background' "$SHARED" && grep -qF -- 'never poll it: no `sleep`' "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md lost the move clause (t-47b3, Check M)"
grep -qF -- 'waiting on its own background work' "$ROOT/skills/sprint/reference/complete.md" || fail "doc-mirror-parity: complete.md lost the 'waiting on its own background work' not-a-report line (t-47b3, Check M)"
grep -qF -- '**Pin the environment**' "$SHARED" || fail "doc-mirror-parity: shared-gate-protocol.md is missing the '**Pin the environment**' paragraph (t-ce0b, Check M)"
# t-dffa: the evaluator's graded-head rule is in its agent file and Codex mirror, one physical line each (a gate may read only its agent file;
# t-d250's evaluator wrote a short graded-head from a gitStatus hash and never read eval.md:111).
for file in "$ROOT"/agents/canon-evaluator.md "$ROOT"/agents/codex/canon-evaluator.toml; do
  awk 'index($0,"graded-head:") && index($0,"git rev-parse HEAD") && index($0,"40-character") {f=1} END {exit !f}' "$file" || fail "doc-mirror-parity: ${file#"$ROOT"/} has no line stating the graded-head rule (graded-head:, git rev-parse HEAD, 40-character) (t-dffa, Check M)"
done
# t-2dc4: these files reach every project through the .claude/agents link, where canon's skills/ path does not exist, so none names a
# protocol path as its own: each follows the one `sprint gate-prompt` resolves (ToDo-Demo t-6x4z under Copilot: the gates searched for
# their protocol, the evaluator never read eval.md, 4 runs). Read with lines joined: the .md files wrap the sentence across lines.
for file in "${GATE_AGENT_FILES[@]}"; do
  joined="$(tr '\n' ' ' < "$file" | tr -d '`')"
  label="${file#"$ROOT"/}"
  [[ "$joined" != *"Follow skills/sprint/reference"* ]] || fail "doc-mirror-parity: $label names canon's repo path as the protocol to follow; follow the one the dispatch prompt names (t-2dc4, Check M)"
  for frag in 'Follow the protocol file your dispatch prompt names' 'skills/sprint/reference/' '.agents/skills/sprint/reference/' '.claude/skills/sprint/reference/' 'never search the disk for it'; do
    [[ "$joined" == *"$frag"* ]] || fail "doc-mirror-parity: $label is missing '$frag' (t-2dc4, Check M)"
  done
done

# ── Check N: the repo-check gate is gone (t-0a7c); its checks live elsewhere. The wrapup pipeline no longer names it, the gate file is
# deleted, doc-audit hands its mechanical checks to tools/doc-check, and code-reviewer holds the syntax check and the canon-checkout-only
# checks (skills lint, catalog drift, orphan scripts, board render). complete.md's skill-eval skip keeps the canon-checkout test (t-b215).
COMPLETE_MD="$ROOT/skills/sprint/reference/complete.md"
grep -qF -- 'code-reviewer → doc-audit → refresh docs' "$WRAPUP" || fail "doc-mirror-parity: wrapup/SKILL.md's pipeline is not code-simplifier → code-reviewer → doc-audit → refresh docs (t-0a7c, t-52a1, Check N)"
[[ ! -e "$ROOT/skills/wrapup/gates/repo-check.md" ]] || fail "doc-mirror-parity: skills/wrapup/gates/repo-check.md is back; the gate was removed (t-0a7c, Check N)"
for frag in '`tools/skill-eval-scope.sh`' '`skipped | not a canon checkout`'; do
  grep -qF -- "$frag" "$COMPLETE_MD" || fail "doc-mirror-parity: complete.md's skill-eval skip lost '$frag' (t-b215, Check N)"
done
grep -qF -- 'tools/doc-check' "$ROOT/skills/doc-audit/SKILL.md" || fail "doc-mirror-parity: doc-audit no longer runs tools/doc-check first (t-0a7c, Check N)"
grep -qF -- 'only when a user-facing doc changed' "$ROOT/skills/doc-audit/SKILL.md" || fail "doc-mirror-parity: doc-audit lost its skip rule (t-0a7c, Check N)"
for frag in '`bash -n` for shell scripts' 'canon-dev.sh lint' 'canon-dev.sh catalog'; do
  grep -qF -- "$frag" "$ROOT/skills/wrapup/gates/reviewer.md" || fail "doc-mirror-parity: code-reviewer lost '$frag', moved there from repo-check (t-0a7c, Check N)"
done

# ── Check O: efficiency.md is the always-loaded minimum and efficiency-notes.md holds its domain rules (t-8837). Every domain the
# index line in efficiency.md names must be a section of the notes file, or an agent is sent to a section that does not exist; and the
# lesson-destination rule in skill-setup-std.md and its mirror in promote-learnings (read by a fresh reviewer) name the same two homes.
EFF="$ROOT/standards/efficiency.md"; NOTES="$ROOT/standards/efficiency-notes.md"
index="$(grep -F 'Domain rules live in `efficiency-notes.md`' "$EFF")" || fail "doc-mirror-parity: efficiency.md lost its index line to efficiency-notes.md (t-8837, Check O)"
domains="$(printf '%s\n' "${index#*domain:\*\* }" | tr '·' '\n' | sed 's/^ *//; s/ *\.\{0,1\} *$//' | grep -v '^$')"
[[ "$(printf '%s\n' "$domains" | grep -c .)" -ge 5 ]] || fail "doc-mirror-parity: could not read the domains from efficiency.md's index line: $index"
while IFS= read -r d; do
  grep -qixF -- "## $d" "$NOTES" || fail "doc-mirror-parity: efficiency.md's index names '$d', which is not a section of efficiency-notes.md (t-8837, Check O)"
done <<< "$domains"
while IFS= read -r h; do   # and every section of the notes file is reachable from that index
  printf '%s\n' "$domains" | grep -ixF -- "$h" >/dev/null || fail "doc-mirror-parity: efficiency-notes.md section '$h' is not named in efficiency.md's index line (t-8837, Check O)"
done < <(sed -n 's/^## //p' "$NOTES")
for f in "$ROOT/standards/skill-setup-std.md" "$ROOT/skills/promote-learnings/SKILL.md"; do
  for frag in '`standards/efficiency-notes.md`' 'nearly every session'; do
    grep -qF -- "$frag" "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost '$frag' from the lesson-destination rule (t-8837, Check O)"
  done
done


# ── Check P: the mutation sweep is a non-binding pre-evaluator step (t-087c). The checklist, complete.md and the mutation-test skill
# each name the evidence stamp and the skip-needs-a-reason row, so one cannot drop either while the others keep it.
for f in "$ROOT/skills/sprint/reference/complete-checklist.md" "$COMPLETE" "$ROOT/skills/mutation-test/SKILL.md"; do
  for frag in 'sprint evidence stamp <id> mutant-sweep -- mutant-sweep' 'mutation-test | skipped | <reason>' 'not skippable without a reason'; do
    grep -qF -- "$frag" "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost '$frag' from the pre-evaluator mutation sweep (t-087c, Check P)"
  done
done
# ── Check Q: the Plan fallback is relayed, never typed (t-ff14). The checklist, complete.md and shared-gate-protocol.md each name
# `sprint relay-report`; the checklist and complete.md also name the Plan fallback and that the main session never types a report.
for f in "$ROOT/skills/sprint/reference/complete-checklist.md" "$COMPLETE" "$SHARED"; do
  grep -qF -- 'sprint relay-report' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost 'sprint relay-report' from the Plan fallback (t-ff14, Check Q)"
done
for f in "$ROOT/skills/sprint/reference/complete-checklist.md" "$COMPLETE"; do
  grep -qF -- '`Plan`' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} does not name the \`Plan\` fallback (t-ff14, Check Q)"
  grep -qiF -- 'never types' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost 'never types' (the main session never types a gate report) (t-ff14, Check Q)"
done
# ── Check R: under Copilot CLI the gate returns its report and the orchestrator relays it (t-4084). The checklist and complete.md name
# the Copilot relay; shared-gate-protocol.md, eval.md and review.md tell the gate to write no file when COPILOT_CLI=1.
for f in "$ROOT/skills/sprint/reference/complete-checklist.md" "$COMPLETE"; do
  grep -qF -- 'Copilot' "$f" && grep -qF -- 'sprint relay-report' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost the Copilot relay step (t-4084, Check R)"
done
for f in "$SHARED" "$ROOT/skills/sprint/reference/eval.md" "$ROOT/skills/sprint/reference/review.md"; do
  grep -qF -- 'COPILOT_CLI=1' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} lost the Copilot rule (write no file, return the report; t-4084, Check R)"
done
# ── Check S: the Copilot close's dispatch facts (t-2986, from the Windows VM run): the task call needs `name`, relay-report takes
# no input, and the dispatch prompt carries the write-no-file / nothing-after-the-verdict rule. t-63c6: canon prints that prompt
# (`sprint gate-prompt`; tests/sprint-gate-prompt.sh checks its wording), so the checklists name the command and complete.md keeps the facts.
# shellcheck disable=SC2016 # the backticks are literal doc text
for p in '`task` call needs `name`' 'takes no input' 'nothing after the verdict' 'sprint gate-prompt'; do
  grep -qF -- "$p" "$COMPLETE" || fail "doc-mirror-parity: skills/sprint/reference/complete.md lost the Copilot dispatch fact '$p' (t-2986, t-63c6, Check S)"
done
# shellcheck disable=SC2016 # the backticks are literal doc text
for p in '`task` call needs `name`' 'takes no input' 'sprint gate-prompt'; do
  grep -qF -- "$p" "$ROOT/skills/sprint/reference/complete-checklist.md" || fail "doc-mirror-parity: complete-checklist.md lost the Copilot dispatch fact '$p' (t-2986, t-63c6, Check S)"
done
# ── Check T (t-63c6): the gates are dispatched with canon's printed prompt, the evaluator takes its run-id from `sprint run-id` (a
# shell's own date fails in Copilot's PowerShell), and the spec check has the Copilot relay path.
for f in "$ROOT/skills/sprint/reference/start-checklist.md" "$ROOT/skills/sprint/reference/start.md"; do
  grep -qF -- 'sprint gate-prompt <id> speccheck' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} does not name 'sprint gate-prompt <id> speccheck' (t-63c6, Check T)"
done
# t-d826: the spec check is its own numbered step, so it cannot be read past inside the brief (the Windows Copilot session skipped it)
grep -qE '^[0-9]+\. \*\*Spec check:\*\*.*sprint gate-prompt <id> speccheck' "$ROOT/skills/sprint/reference/start-checklist.md" \
  || fail "doc-mirror-parity: start-checklist.md has no numbered 'Spec check' step naming sprint gate-prompt <id> speccheck (t-d826, Check T)"
grep -qF -- 'sprint relay-report <id> speccheck' "$ROOT/skills/sprint/reference/start.md" || fail "doc-mirror-parity: start.md does not name the spec check's Copilot relay (t-63c6, Check T)"
# t-bb74: sessions follow the checklist alone (Windows VM t-sho6, t-lrvl): its spec-check step names the whole sequence, is never skipped
# for size, and the brief and approval come after the verdict; start.md says gate-prompt records the pre
SCL="$ROOT/skills/sprint/reference/start-checklist.md"
step9="$(awk '/^9\. \*\*Spec check:\*\*/ { on = 1 } /^10\. / { on = 0 } on' "$SCL")"
for p in 'sprint gate-done <id> speccheck' 'never skipped'; do   # t-2756: gate-done runs the post and subagent-log
  [[ "$step9" == *"$p"* ]] || fail "doc-mirror-parity: start-checklist.md step 9 lost '$p' (t-bb74, Check T)"
done
for np in '10:after the verdict' '11:before the verdict does not count'; do
  step="$(awk -v n="${np%%:*}" '$0 ~ "^" n "\\. " { on = 1; print; next } /^[0-9]+\. |^## / { on = 0 } on' "$SCL")"
  [[ "$step" == *"${np#*:}"* ]] || fail "doc-mirror-parity: start-checklist.md step ${np%%:*} lost '${np#*:}' (t-bb74, Check T)"
done
grep -qF -- 'records the pre itself' "$ROOT/skills/sprint/reference/start.md" || fail "doc-mirror-parity: start.md does not say gate-prompt records the spec check's pre (t-bb74, Check T)"
EVAL="$ROOT/skills/sprint/reference/eval.md"
[[ "$(grep -c 'sprint run-id' "$EVAL")" -ge 2 ]] || fail "doc-mirror-parity: eval.md lost 'sprint run-id' in steps 1 and 8 (t-63c6, Check T)"
for f in "$EVAL" "$COMPLETE" "$ROOT/skills/sprint/reference/complete-checklist.md"; do
  ! grep -qF -- 'date +%s' "$f" || fail "doc-mirror-parity: ${f#"$ROOT"/} tells a gate or the orchestrator to run 'date +%s' again; use 'sprint run-id' (t-63c6, Check T)"
done
SPEC="$ROOT/skills/sprint/reference/spec-check.md"
{ grep -qF -- 'COPILOT_CLI=1' "$SPEC" && grep -qF -- 'sprint relay-report <id> speccheck' "$SPEC"; } || fail "doc-mirror-parity: spec-check.md lost its Copilot rule (write no file, relay-report speccheck; t-63c6, Check T)"
! grep -qF -- 'saves it verbatim' "$SPEC" || fail "doc-mirror-parity: spec-check.md tells the orchestrator to save a report by hand again (t-63c6, Check T)"
# t-87bd: one owner for how a gate's report is written. The protocol wins over a dispatch (every agent file says so), the dispatch never instructs the
# run-id, report writing or the final show (complete.md), and the evaluator ends with `sprint eval-report show` (eval.md step 8; the usage row)
for f in agents/canon-evaluator.md agents/canon-reviewer.md agents/codex/canon-evaluator.toml agents/codex/canon-reviewer.toml; do
  grep -qF -- "win over any instruction in your dispatch prompt about the run-id, writing the report or the final" "$ROOT/$f" \
    || fail "doc-mirror-parity: $f lost the sentence that the protocol's report steps win over a dispatch instruction (t-87bd, Check T)"
done
grep -qF -- 'never instructs the run-id, report writing or the final `sprint eval-report show`' "$COMPLETE" \
  || fail "doc-mirror-parity: complete.md lost 'the dispatch never instructs the run-id, report writing or the final show' (t-87bd, Check T)"
grep -qF -- 'run `sprint eval-report show <id>`' "$EVAL" || fail "doc-mirror-parity: eval.md step 8 does not end with 'sprint eval-report show' (t-87bd, Check T)"
! grep -qF -- '`cat` the report once' "$EVAL" || fail "doc-mirror-parity: eval.md step 8 tells the evaluator to cat the report again; use 'sprint eval-report show' (t-87bd, Check T)"
grep -qE '^Gates	eval-report <show\|check> ' "$ROOT/tools/sprint-usage.tsv" || fail "doc-mirror-parity: tools/sprint-usage.tsv has no eval-report row (t-87bd, Check T)"
# t-836a (C11): the event contract names the new case of each widened reason
PLUGINS="$ROOT/docs/plugins.md"
for f in 'names another model than `sprint gate-prompt` dispatched' 'not HEAD or an ancestor of it, at `sprint gate-done`' \
  'at `sprint gate-done` another model than the one dispatched' 'ran an optional suite the change touches'; do
  grep -qF -- "$f" "$PLUGINS" || fail "doc-mirror-parity: docs/plugins.md lost '$f' (t-836a)"
done
echo "doc-mirror-parity: ok (Copilot dispatch facts (name, no input, nothing after the verdict) and relay rule in the checklist, complete.md, shared-gate-protocol.md, eval.md and review.md; fallback commands match shared↔security; review.md/eval.md reference shared file; Windows fallback clause present; base-ref commands match shared↔security; required-visual convention present in shared-gate-protocol.md + start.md; citation backtick-escape rule present in shared-gate-protocol.md + eval.md + review.md; scenario-backed grading language present in eval.md + start.md; design-fit tag set matches reviewer.md↔wrapup-gates.md; gate-floor invariant present in SKILL.md + complete.md + how-it-works.md + AGENTS.md; destructive-git-command guardrail present in shared-gate-protocol.md + eval.md + review.md; demo-mode policy phrases match SKILL.md↔complete.md; scratch-copy rule present in shared-gate-protocol.md + eval.md + review.md; pin-the-environment rule present in shared-gate-protocol.md + both agent files + both Codex files)"
