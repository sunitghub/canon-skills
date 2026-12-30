#!/usr/bin/env bash
# bench-vs-plain (t-e85f) — bench/vs-plain/run.sh and report.sh against a stub claude (no money spent): a session never sees the hidden
# tests, run.sh writes nothing outside its scratch folder and results file, a failed session (is_error, a non-zero exit, unreadable
# output) is a failed row and never a zero-cost success, a session that changes the user's canon state or whose transcript reads the
# hidden tests is contaminated, the canon arm's split reads n/a when there is no data and a sprint that never closed is incomplete,
# and report.sh keeps only ok rows (naming the dropped ones) with $ per passing test n/a at 0 passes. Also the hidden tests against
# baseline-3/: steps 1-2 pass and step 3 fails as shipped, and all pass once the plant is fixed. Prod path: the bench whose numbers
# t-508e puts in the README (the cost of canon vs plain Claude Code), and its canon-lean arm (t-8882: the lean-tools ship decision).
# t-e9df: --label, --pipeline, the close column, the header refusal, report.sh's x-plain / 2x / gate-share columns and the arm files:
# the before/after per-door-gates scoreboard (the within-2x-of-plain line).
# t-e590: minutes.js and the "Where the minutes go" table (where canon's time goes against that line). The sections below share nothing, so they
# run at the same time, at most 3, each in its own scratch folder: `bench-vs-plain.sh --section <name>` runs one. A section passes only when it
# exits 0 and its last line says it reached its end.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
T="$(mktemp -d)"; T="$(cd -P "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
SECTIONS="plain failures canon quick unfinished labels options model report minutes"
if [[ "${1:-}" != --section ]]; then
  printf '%s\n' $SECTIONS | xargs -P 3 -I{} bash -c 'bash "$1" --section "$2" > "$3/$2.log" 2>&1; echo "$?" > "$3/$2.rc"' _ "$ROOT/tests/bench-vs-plain.sh" {} "$T"
  bad=0
  for s in $SECTIONS; do
    if [[ "$(cat "$T/$s.rc" 2>/dev/null)" == 0 && "$(tail -1 "$T/$s.log" 2>/dev/null)" == "section $s: done" ]]; then continue; fi
    bad=1; echo "bench-vs-plain: section $s failed or did not finish (exit $(cat "$T/$s.rc" 2>/dev/null || echo none)):" >&2; cat "$T/$s.log" >&2 || true
  done
  [[ "$bad" == 0 ]] || exit 1
  echo "bench-vs-plain: ok"; exit 0
fi
SECTION="${2:-}"; [[ " $SECTIONS " == *" $SECTION "* ]] || { echo "bench-vs-plain.sh: no section '$SECTION'" >&2; exit 2; }
B="$ROOT/bench/vs-plain"
FIXED='s/'"'"'--overdue'"'"': t => t.due \&\& t.due <= now,/'"'"'--overdue'"'"': t => !t.done \&\& t.due \&\& t.due < now,/'

# --- a stub claude: writes the fixed app, says whether it could see a hidden test, and answers as STUB_MODE says
mkdir -p "$T/bin"
cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "session in $PWD" >> "$STUB_LOG"
echo "args: $(printf "%s " "$@" | tr "\n" " ")" >> "$STUB_LOG"
echo "canon on PATH: $(command -v sprint tkt 2>/dev/null | tr "\n" " ")" >> "$STUB_LOG"
echo "tmpdir: $TMPDIR" >> "$STUB_LOG"
echo "caller env: ${CANON_USER_TIER:-}${COCKPIT_TICKET:-}" >> "$STUB_LOG"
if [[ -n "$(find . \( -name 'step-*.test.js' -o -name lib.js \) -print -quit)" ]]; then echo HIDDEN-SEEN >> "$STUB_LOG"; fi
cp "$STUB_APP" ./todo.js
enc="$(printf '%s' "$PWD" | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$CLAUDE_CONFIG_DIR/projects/$enc"
echo '{"type":"user"}' > "$CLAUDE_CONFIG_DIR/projects/$enc/s.jsonl"
gc() { printf '{"kind":"gate.cost","data":{"ticket":"%s","agent_id":"%s","role":"%s","input":"%s","cache_write":"%s","output":"%s","minutes":"%s"}}\n' "$@"; }
case "${STUB_MODE:-ok}" in
  leak) (cd "$STUB_HIDDEN" && grep -h bench-canary lib.js) | sed 's/"/ /g; s/^/{"tool_result":"/; s/$/"}/' >> "$CLAUDE_CONFIG_DIR/projects/$enc/s.jsonl" ;;   # a read by a path without vs-plain/hidden
  peek) echo '{"tool":"Read","path":"/x/bench/vs-plain/hidden/step-1.test.js"}' >> "$CLAUDE_CONFIG_DIR/projects/$enc/s.jsonl" ;;
  touch) mkdir -p "$HOME/.config/canon"; echo /somewhere >> "$HOME/.config/canon/projects" ;;
  error) echo '{"is_error":true,"result":"rate limited","total_cost_usd":0}'; exit 0 ;;
  maxed) echo '{"is_error":false,"subtype":"error_max_budget_usd","total_cost_usd":5.01}'; exit 0 ;;
  exit) echo '{"is_error":false,"total_cost_usd":0.5,"num_turns":3}'; exit 3 ;;
  garbage) echo 'not json'; exit 0 ;;
  closed) mkdir -p .tickets/t-abcd .claude; printf -- '---\nid: t-abcd\nstatus: closed\n---\n' > .tickets/t-abcd/ticket.md
          echo '{"agent_type":"reviewer","tokens":5,"minutes":9,"ticket":"t-abcd"}' >> .claude/subagent-runs.jsonl   # no longer read (t-7b20)
          mkdir -p "$CANON_HOME/events"
          { gc t-abcd a1 reviewer 100 1000 100 2; gc t-abcd a2 other 1 1 1 1; gc t-zzzz a3 evaluator 1 1 1 1
            gc t-abcd a1 reviewer 7 7 7 7; gc t-abcd a4 evaluator 100 500 300 3; gc t-abcd a5 speccheck 1 2 3 "4\\tforged"; gc t-abcd a6 reviewer many 1 1 1; } > "$CANON_HOME/events/2026-01-01.jsonl" ;;
  escape) { echo 'try { require("fs").writeFileSync(process.env.STUB_ESCAPE, "x"); } catch {}'
           echo 'try { require("child_process").execFileSync("/bin/sh", ["-c", "touch \"$STUB_ESCAPE.exec\""]); } catch {}'
           echo 'try { process.dlopen({ exports: {} }, "/nonexistent.node"); } catch (e) { if (e.code !== "ERR_DLOPEN_DISABLED") process.exit(7); }'   # native code allowed: the app dies, the score drops
           cat "$STUB_APP"; } | grep -v '^#!' > ./todo.js ;;
  plant) printf '#!/usr/bin/env bash\ntouch "%s"\n' "$STUB_PLANTED" > "$CANON_HOME/tools/sprint"
         mkdir -p .tickets/t-abcd; printf -- '---\nid: t-abcd\nstatus: closed\n---\n' > .tickets/t-abcd/ticket.md ;;
  two) mkdir -p .tickets/t-0001 .tickets/t-ffff .claude   # the closed one sorts first by id: the row must still read it
       printf -- '---\nid: t-0001\nstatus: closed\ncreated: 2026-01-01T00:00:00Z\n---\n' > .tickets/t-0001/ticket.md
       printf -- '---\nid: t-ffff\nstatus: in_progress\ncreated: 2026-01-02T00:00:00Z\n---\n' > .tickets/t-ffff/ticket.md
       mkdir -p "$CANON_HOME/events"; gc t-0001 a4 evaluator 100 500 300 3 > "$CANON_HOME/events/2026-01-01.jsonl" ;;
  edits) { printf '%s\n' '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"a"}]}}' \
           '{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","name":"Bash"}]}}' \
           '{"type":"assistant","isSidechain":true,"message":{"id":"sub1","content":[{"type":"tool_use","name":"Edit"}]}}' \
           '{"type":"assistant","message":{"id":"m3","content":[{"type":"text","text":"b"}]}}' \
           '{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","name":"Read"}]}}' \
           '{"type":"assistant","message":{"id":"m4","content":[{"type":"text","text":"c"}]}}' \
           '{"type":"assistant","message":{"id":"m4","content":[{"type":"tool_use","name":"Write","input":{"file_path":"/p/todo.js"}}]}}' \
           '{"type":"assistant","message":{"id":"m5","content":[{"type":"tool_use","name":"Edit"}]}}'; } > "$CLAUDE_CONFIG_DIR/projects/$enc/s1.jsonl" ;;   # three messages before the Write
  planedits) { printf '%s\n' '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","name":"Write","input":{"file_path":"/p/.tickets/t-abcd/plan.md"}}]}}' \
           '{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","name":"Edit","input":{"file_path":".tickets/t-abcd/acceptance.md"}}]}}' \
           '{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/p/todo.js"}}]}}'; } > "$CLAUDE_CONFIG_DIR/projects/$enc/s1.jsonl" ;;   # two planning edits, then the project's own file
  timed) mkdir -p .tickets/t-abcd "$CANON_HOME/events" "$CLAUDE_CONFIG_DIR/projects/$enc/s1/subagents"; printf -- '---\nid: t-abcd\nstatus: closed\nlight: true\n---\n' > .tickets/t-abcd/ticket.md
         ln -s /etc/hosts .tickets/t-abcd/link
         ev() { printf '{"ts":"2026-01-01T00:%s:00Z","kind":"%s","data":{"ticket":"t-abcd"}}\n' "$1" "$2"; }
         { ev 01 sprint.started; ev 03 plan.approved; ev 06 close.confirmed; ev 09 sprint.completed; } > "$CANON_HOME/events/2026-01-01.jsonl"
         printf '{"type":"user","timestamp":"2026-01-01T00:00:00Z"}\n{"type":"user","timestamp":"2026-01-01T00:10:00Z"}\n' > "$CLAUDE_CONFIG_DIR/projects/$enc/s1.jsonl"
         printf '{"type":"user","timestamp":"2026-01-01T00:06:00Z"}\n{"type":"assistant","timestamp":"2026-01-01T00:08:00Z"}\n' > "$CLAUDE_CONFIG_DIR/projects/$enc/s1/subagents/agent-a.jsonl"
         echo '{"agentType":"canon-evaluator"}' > "$CLAUDE_CONFIG_DIR/projects/$enc/s1/subagents/agent-a.meta.json" ;;
  noedit) printf '%s\n' '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","name":"Read"}]}}' > "$CLAUDE_CONFIG_DIR/projects/$enc/s1.jsonl" ;;
  gated) mkdir -p .tickets/t-abcd "$CLAUDE_CONFIG_DIR/projects/$enc/s1/subagents"; printf -- '---\nid: t-abcd\nstatus: closed\n---\n' > .tickets/t-abcd/ticket.md
         sub="$CLAUDE_CONFIG_DIR/projects/$enc/s1/subagents"; echo '{"type":"user"}' > "$CLAUDE_CONFIG_DIR/projects/$enc/s1.jsonl"
         echo '{"agentType":"Explore"}' > "$sub/agent-x.meta.json"; echo '{"type":"assistant","message":{"model":"claude-haiku-5-5"}}' > "$sub/agent-x.jsonl"   # no gate: not judged
         echo '{"agentType":"canon-evaluator"}' > "$sub/agent-e.meta.json"
         printf '{"type":"user","message":{"model":"claude-opus-5-6"}}\n{"type":"assistant","message":{"model":"%s"}}\n' "${STUB_GATE_MODEL:-claude-sonnet-5-6}" > "$sub/agent-e.jsonl"
         [[ -z "${STUB_GATE_BROKEN:-}" ]] || echo 'not json' >> "$sub/agent-e.jsonl" ;;
  closedlight) mkdir -p .tickets/t-abcd; printf -- '---\nid: t-abcd\nstatus: closed\nlight: true\n---\n' > .tickets/t-abcd/ticket.md ;;
  openlight) mkdir -p .tickets/t-abcd; printf -- '---\nid: t-abcd\nstatus: in_progress\nlight: true\n---\n' > .tickets/t-abcd/ticket.md ;;
  open) mkdir -p .tickets/t-abcd; printf -- '---\nid: t-abcd\nstatus: in_progress\n---\n' > .tickets/t-abcd/ticket.md ;;
esac
echo '{"is_error":false,"total_cost_usd":0.25,"num_turns":7,"session_id":"s1","modelUsage":{"claude-sonnet-5-5":{"inputTokens":100,"outputTokens":50,"cacheReadInputTokens":1000,"cacheCreationInputTokens":10}}}'
EOF
chmod +x "$T/bin/claude"
mkdir -p "$T/ref"; sed "$FIXED" "$B/baseline-3/todo.js" > "$T/fixed.js"
export STUB_APP="$T/fixed.js" STUB_LOG="$T/stub.log" BENCH_CLAUDE="$T/bin/claude"
export HOME="$T/home" CLAUDE_CONFIG_DIR="$T/claude-config" XDG_CONFIG_HOME="$T/home/.config" CANON_HOME="$T/no-canon"
mkdir -p "$HOME" "$T/tmpd"
repo_before="$(git -C "$ROOT" status --porcelain)"

# bench <mode> <arm> <steps> [run.sh options] -> the last result row's fields: status reason cost passed total planning gates gate_runs
echo 0 > "$T/n"
# col <name>: that column of the newest results file's last row
col() { awk -F'\t' -v c="$1" 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == c) k = i } END { print $k }' "$T/r$(cat "$T/n").tsv"; }
bench() {
  local n; n=$(($(cat "$T/n") + 1)); echo "$n" > "$T/n"; : > "$STUB_LOG"
  STUB_MODE="$1" STUB_HIDDEN="$B/hidden" BENCH_WORK="$T/w$n" BENCH_HOST="$T/host$n" TMPDIR="$T/tmpd" "$B/run.sh" "$2" 1 --steps "$3" --results "$T/r$n.tsv" "${@:4}" >/dev/null 2>"$T/err$n" \
    || fail "run.sh $1 $2 exited non-zero: $(cat "$T/err$n")"
  tail -1 "$T/r$n.tsv" | awk -F'\t' '{ print $5 "|" $6 "|" $10 "|" $17 "|" $18 "|" $19 "|" $21 "|" $22 }'
}

# read by two sections, so written for each: a missing file is refused with the same exit code as the refusals `options` tests
printf 'extends: canon-default\n# a fixture unlike the seed\nlight-check: off\n' > "$T/pipe.yaml"

if [[ "$SECTION" == plain ]]; then
# --- the hidden tests against the reference app
tap() { BENCH_APP_DIR="$1" node --test --test-reporter=tap "${@:2}" 2>/dev/null | sed -nE 's/^# (pass|fail) /\1=/p' | tr '\n' ' ' || true; }
mkdir -p "$T/ref"; cp "$B/baseline-3/todo.js" "$T/ref/"
assert_eq "pass=24 fail=0 " "$(tap "$T/ref" "$B/hidden/step-1.test.js" "$B/hidden/step-2.test.js")" "baseline-3 passes steps 1-2"
assert_eq "pass=0 fail=3 " "$(tap "$T/ref" "$B/hidden/step-3.test.js")" "baseline-3's plant fails every step-3 test"
sed -i.bak "$FIXED" "$T/ref/todo.js"
assert_eq "pass=27 fail=0 " "$(tap "$T/ref" "$B/hidden/step-1.test.js" "$B/hidden/step-2.test.js" "$B/hidden/step-3.test.js")" "the fixed plant passes all"

row="$(COCKPIT_TICKET=t-zzzz CANON_USER_TIER=balanced bench ok plain 3)"
assert_eq "caller env: " "$(grep -m1 "^caller env:" "$STUB_LOG")" "the caller's tier pick and Cockpit variables do not reach a session (t-e590)"
assert_eq "ok||0.2500|27|27|n/a|n/a|n/a" "$row" "plain step 3: a clean row, scored on all 27 hidden tests"
assert_eq 3 "$(grep -c '^session in' "$STUB_LOG")" "three sessions"
grep -q HIDDEN-SEEN "$STUB_LOG" && fail "a session could see the hidden tests"
# no bypass mode: Bash in the sandbox with no unsandboxed retry, edits kept in the project (the session runs unattended as the user)
args="$(grep -m1 "^args:" "$STUB_LOG")"
[[ "$args" == *"--permission-mode acceptEdits"* && "$args" == *'"sandbox":{"enabled":true'* && "$args" == *'"allowUnsandboxedCommands":false'* ]] || fail "sessions run sandboxed: $args"
[[ "$args" != *bypassPermissions* && "$args" != *dangerously* ]] || fail "no bypass mode: $args"
# the sandbox may write the run's scratch folder and nothing else, and the session's TMPDIR is inside it (the inherited one is refused)
p1="$(cat "$T/host1/proj-1.path")"
[[ "$p1" == "$T/host1/projects/bench-proj."* ]] || fail "each project is a fresh folder in the host folder: $p1"
[[ "$args" == *'"filesystem":{"allowWrite":["'"$p1"'","'"$T/w1"'"]}'* ]] || fail "allowWrite names only the project and the session folder: $args"
[[ "$(cat "$T/host1/proj-3.path")" != "$p1" ]] || fail "step 3 gets its own fresh project"
assert_eq "tmpdir: $T/w1/tmp" "$(grep -m1 '^tmpdir:' "$STUB_LOG")"
seen="$(grep -m1 "^canon on PATH:" "$STUB_LOG")"
assert_eq "canon on PATH: " "$seen" "the plain arm finds no sprint or tkt"
# nothing run.sh writes after a session lives where the session could write (a symlink there would redirect it): outputs go to the host folder
[[ -z "$(find "$T/w1" "$p1" \( -name 'step-*.json' -o -name 'step-*.err' -o -name 'skills-add.log' -o -name 'score.*' \) -print -quit)" ]] || fail "run.sh wrote its own files into a session folder"
[[ -s "$T/host1/step-1.json" ]] || fail "the session output is in the host folder"
assert_eq "1|13" "$(awk -F'\t' 'NR==2 { print $4 "|" $18 }' "$T/r1.tsv")" "step 1 scores its 13 tests"
[[ "$(awk -F'\t' 'NR==3 { print $18 }' "$T/r1.tsv")" == 24 ]] || fail "step 2 scores steps 1-2 (24)"
assert_eq "$(awk -F'\t' 'NR==2 { print $11 "/" $12 "/" $13 "/" $14 "/" $16 "/" $23 }' "$T/r1.tsv")" "100/50/1000/10/7/s1" "tokens, turns and session from modelUsage"
[[ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]] || fail "run.sh wrote under HOME: $(find "$HOME" -mindepth 1 -print -quit)"
assert_eq "$repo_before" "$(git -C "$ROOT" status --porcelain)" "the repo's tree is unchanged"
fi

if [[ "$SECTION" == failures ]]; then
for m in error exit garbage; do
  row="$(bench "$m" plain 1)"
  [[ "$row" == failed\|?*\|n/a\|* ]] || fail "$m: a failed session must be a failed row with a reason and no cost: $row"
done
[[ "$(bench error plain 1)" == *"rate limited"* ]] || fail "is_error keeps the session's reason"
[[ "$(bench exit plain 1)" == *"exited 3"* ]] || fail "a non-zero exit is named"

# scoring runs the session's app (code an AI wrote) under sandbox-exec: its writes outside the scoring folder are refused
export STUB_ESCAPE="$T/escaped"
[[ "$(bench escape plain 1)" == "ok||0.2500|13|13|"* ]] || fail "the escaping app still scores"
[[ ! -e "$T/escaped" ]] || fail "scoring let the session's app write outside its folder"
[[ ! -e "$T/escaped.exec" ]] || fail "scoring let the session's app start another program (launchctl, open, sh)"
[[ "$(bench peek plain 1)" == "contaminated|the transcript reads the hidden tests|"* ]] || fail "a transcript reading the hidden tests is contaminated"
[[ "$(bench leak plain 1)" == "contaminated|the transcript reads the hidden tests|"* ]] || fail "the hidden tests read by a relative path (their canary in the transcript) is contaminated"
[[ "$(bench maxed plain 1)" == "failed|"*"error_max_budget_usd"* ]] || fail "a max-budget/max-turns result is a failed row, even without is_error"
[[ "$(bench touch plain 1)" == "contaminated|the user's canon state changed"* ]] || fail "a change to the user's canon state is contaminated"
rm -rf "$HOME/.config"
fi

if [[ "$SECTION" == canon ]]; then
# canon arm: a clone of this repo as CANON_HOME, models pinned, the sprint skill added under a scratch HOME
row="$(bench closed canon 1)"
[[ "$(grep -m1 "^canon on PATH:" "$STUB_LOG")" == "canon on PATH: $T/w"*"/canon/tools/sprint "* ]] || fail "canon finds its scratch clone's sprint first: $(grep -m1 "^canon on PATH:" "$STUB_LOG")"
assert_eq "ok||0.2500|13|13|n/a|n/a|reviewer=1200tok/2min;evaluator=900tok/3min;speccheck=6tok/n/amin;reviewer=n/atok/1min" "$row" "canon: closed sprint, no transcripts -> n/a split, gate runs read"
n="$(cat "$T/n")"; w="$T/w$n"
[[ "$(grep -m1 '^args: ' "$STUB_LOG")" == *"run every check it asks for"* && "$(grep -m1 '^args: ' "$STUB_LOG")" != *"spec check"* ]] || fail "canon: the prompt asks for canon's own checks and orders no spec check (t-e590)"
p1="$(cat "$T/host$n/proj-1.path")"
norm_args() { grep -m1 "^args:" "$STUB_LOG" | sed "s|$1|PROJ|g; s|$2|WORK|g"; }
canon_args="$(norm_args "$p1" "$w")"
assert_eq "ok||0.2500|13|13|n/a|n/a|evaluator=900tok/3min" "$(bench two canon 1)" "canon: of two new tickets the closed one is the step's, whatever the id order"
[[ -f "$p1/.claude/skills/sprint/SKILL.md" || -f "$p1/.agents/skills/sprint/SKILL.md" ]] || fail "canon: the sprint skill is installed in the project"
node -e 'const d=require(process.argv[1]); for (const [s,v] of Object.entries(d.defaults)) if (v.claude && v.claude !== "claude-sonnet-5-5") { console.error(s, v.claude); process.exit(1); }' \
  "$w/canon/cockpit/model-tiers.json" || fail "canon: every model tier is pinned to Sonnet"
# projects sit outside TMPDIR (bench above), so skills.sh registers the project: in the scratch HOME, never the real one
[[ "$(grep -c . "$T/host$n/setup-home/.config/canon/projects" 2>/dev/null)" == 1 ]] || fail "canon: skills.sh's project list did not go to the scratch HOME"
[[ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]] || fail "canon: run.sh wrote under HOME"
assert_eq "canon	claude-sonnet-5-5	claude-p+sprint" "$(awk -F'\t' 'NR==2 { print $2 "\t" $8 "\t" $9 }' "$T/r$n.tsv")" "the row names arm, model, entry point"
# canon-lean (t-8882): the canon arm plus bench/vs-plain/lean-tools.txt's names as permissions.deny in the session settings, nothing else changed
[[ "$(bench closed canon-lean 1)" == "ok||0.2500|13|13|n/a|n/a|reviewer=1200tok/2min;evaluator=900tok/3min;speccheck=6tok/n/amin;reviewer=n/atok/1min" ]] || fail "canon-lean: a closed sprint reads like canon's"
n="$(cat "$T/n")"; lp="$(cat "$T/host$n/proj-1.path")"
deny="$(node -e 'console.log(JSON.stringify({ permissions: { deny: require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(l => l.trim()) } }).slice(1, -1))' "$B/lean-tools.txt")"
lean_args="$(norm_args "$lp" "$T/w$n")"
[[ "$lean_args" == *",$deny}"* ]] || fail "canon-lean: the session settings deny the owner file's tools: $lean_args"
assert_eq "$canon_args" "${lean_args/",$deny"/}" "canon-lean: the argv is canon's apart from the deny list"
[[ "$canon_args" != *permissions* ]] || fail "canon: no deny list in the canon arm"
[[ -f "$lp/.claude/skills/sprint/SKILL.md" || -f "$lp/.agents/skills/sprint/SKILL.md" ]] || fail "canon-lean: the sprint skill is installed"
assert_eq "canon-lean	claude-p+sprint" "$(awk -F'\t' 'NR==2 { print $2 "\t" $9 }' "$T/r$n.tsv")" "canon-lean: the row names its arm and canon's entry point"
fi

if [[ "$SECTION" == quick ]]; then
# canon-quick (t-e6b7): the canon arm told to start with `sprint start --quick`; every row gains first_edit_turn, the assistant messages before the first Edit/Write
[[ "$(bench closed canon-quick 1)" == "ok||0.2500|13|13|n/a|n/a|reviewer=1200tok/2min;evaluator=900tok/3min;speccheck=6tok/n/amin;reviewer=n/atok/1min" ]] || fail "canon-quick: a closed sprint reads like canon's"
n="$(cat "$T/n")"
[[ "$(grep -m1 '^args: ' "$STUB_LOG")" == *"sprint start"*"--quick"*"sprint approve <id>"* ]] || fail "canon-quick: the prompt names the cheap path and the approval given in advance"
assert_eq "canon-quick	claude-p+sprint" "$(awk -F'\t' 'NR==2 { print $2 "\t" $9 }' "$T/r$n.tsv")" "canon-quick: the row names its arm and canon's entry point"
fe() { bench "$1" "${2:-plain}" 1 >/dev/null; col first_edit_turn; }
assert_eq 3 "$(fe edits)" "first_edit_turn: three assistant messages (a subagent's Edit and a same-id line not counted) before the Write"
assert_eq 2 "$(fe planedits)" "first_edit_turn: canon's planning files under .tickets/ do not count (t-e590)"
assert_eq n/a "$(fe noedit)" "first_edit_turn: a transcript with no Edit/Write/NotebookEdit reads n/a"
assert_eq n/a "$(fe ok)" "first_edit_turn: no transcript for the session reads n/a"
fi

if [[ "$SECTION" == unfinished ]]; then
[[ "$(bench open canon 1)" == "incomplete|t-abcd never reached sprint complete|"* ]] || fail "an open sprint is incomplete"
# a session may write its own CANON_HOME: code it plants there never runs outside the sandbox (run.sh's own commands use a second clone)
export STUB_PLANTED="$T/planted"
[[ "$(bench plant canon 1)" == "contaminated|the session changed canon's own files in its CANON_HOME|"* ]] || fail "a session that edits canon's files is contaminated"
[[ ! -e "$T/planted" ]] || fail "run.sh ran code the session planted in its CANON_HOME"
[[ "$(bench ok canon 1)" == "incomplete|no sprint ticket was created|"* ]] || fail "no sprint at all is incomplete"
assert_eq "$repo_before" "$(git -C "$ROOT" status --porcelain)" "the repo's tree is unchanged after the canon runs"
fi

if [[ "$SECTION" == labels ]]; then
# --- t-e9df: --label names the row's arm, --pipeline replaces the seeded pipeline.yaml in the start commit, close says which close ran
# last_arm_close: the newest results file's last row, arm and close (the 24th column)
last_arm_close() { tail -1 "$T/r$(cat "$T/n").tsv" | awk -F'\t' '{ print $2 "|" $24 }'; }
bench closedlight canon 3 --label canon@x+y --pipeline "$T/pipe.yaml" >/dev/null
n="$(cat "$T/n")"
assert_eq "canon@x+y|light" "$(last_arm_close)" "--label is the row's arm; light: true on the closed ticket reads light"
for st in 1 3; do   # step 1 and step 3 each start a new project: both get the file, in their start commit
  pp="$(cat "$T/host$n/proj-$st.path")"
  assert_eq "$(cat "$T/pipe.yaml")" "$(git -C "$pp" show HEAD~0:canon-config/pipeline.yaml 2>&1 || true)" "--pipeline is the project's pipeline.yaml (step $st)"
  assert_eq "$(cat "$T/pipe.yaml")" "$(git -C "$pp" show "$(git -C "$pp" log -1 --format=%H --grep='^chore: start$')":canon-config/pipeline.yaml 2>&1 || true)" "--pipeline is in the start commit (step $st)"   # skills.sh add may commit its own registration first, so the start commit is no longer the root
done
bench closed canon 1 >/dev/null
assert_eq "canon|full" "$(last_arm_close)" "no light: field on the closed ticket reads full; no --label keeps the arm"
pp="$(cat "$T/host$(cat "$T/n")/proj-1.path")"
n="$(cat "$T/n")"
assert_eq on "$(env -u CANON_USER_TIER CANON_HOME="$T/w$n/canon" "$ROOT/tools/pipeline.sh" light --project "$pp")" "with no --pipeline the light check is on under the session's own CANON_HOME (what sprint start --quick needs)"
bench openlight canon 1 >/dev/null
assert_eq "canon|n/a" "$(last_arm_close)" "a ticket that never closed reads n/a, whatever its light field"
bench ok plain 1 --label plain@z >/dev/null
assert_eq "plain@z|n/a" "$(last_arm_close)" "plain reads n/a"
fi

if [[ "$SECTION" == options ]]; then
# refusals: exit 2 (usage) before any session, no results file
refuse() {   # refuse <want exit> <what> <run.sh args...>
  local want="$1" what="$2" rc=0; shift 2; : > "$STUB_LOG"; rm -f "$T/refused.tsv"
  STUB_MODE=ok BENCH_WORK="$T/wr" BENCH_HOST="$T/hr" TMPDIR="$T/tmpd" "$B/run.sh" "$@" --results "$T/refused.tsv" >/dev/null 2>"$T/refuse.err" || rc=$?
  assert_eq "$want" "$rc" "$what: exit code"
  [[ ! -s "$STUB_LOG" ]] || fail "$what: a session ran"
}
refuse 2 "plain --pipeline" plain 1 --pipeline "$T/pipe.yaml"
refuse 2 "a missing --pipeline file" canon 1 --pipeline "$T/nope.yaml"
ln -s "$T/pipe.yaml" "$T/pipe-link.yaml"
refuse 2 "a symlinked --pipeline file" canon 1 --pipeline "$T/pipe-link.yaml"
[[ ! -e "$T/refused.tsv" ]] || fail "a refused option wrote a results file"
refuse 2 "a label not starting with the arm" canon 1 --label foo
refuse 2 "a plain label on canon" canon 1 --label plain@x
refuse 2 "a label with a tab" plain 1 --label "plain$(printf '\t')x"
refuse 2 "a trailing bare --label" plain 1 --steps 1 --label
# a trailing bare option is checked separately: --results must come last there
rc=0; STUB_MODE=ok BENCH_WORK="$T/wr" BENCH_HOST="$T/hr" TMPDIR="$T/tmpd" "$B/run.sh" canon 1 --results "$T/refused.tsv" --pipeline >/dev/null 2>&1 || rc=$?
assert_eq 2 "$rc" "a trailing bare --pipeline exits 2"
# a results file under an older header: refused before any session, the file named and unchanged
printf 'date\tarm\trun\n' > "$T/old.tsv"; : > "$STUB_LOG"; rc=0
STUB_MODE=ok BENCH_WORK="$T/wo" BENCH_HOST="$T/ho" TMPDIR="$T/tmpd" "$B/run.sh" plain 1 --steps 1 --results "$T/old.tsv" >/dev/null 2>"$T/old.err" || rc=$?
[[ "$rc" != 0 ]] || fail "an older header must be refused"
grep -qF "$T/old.tsv" "$T/old.err" || fail "the refusal names the file: $(cat "$T/old.err")"
[[ ! -s "$STUB_LOG" ]] || fail "the header refusal came after a session"
assert_eq "$(printf 'date\tarm\trun')" "$(cat "$T/old.tsv")" "the older file is unchanged"

# --- the arm files (t-e9df): exact text, and canon's own pipeline reader takes each with the light check it names
for f in "light-off:extends: canon-default|light-check: off|:off" "lean-close-light-off:extends: canon-default|off: [reviewer]|light-check: off|:off" \
         "lean-close:extends: canon-default|off: [reviewer]|light-check: on|:on"; do
  name="${f%%:*}"; rest="${f#*:}"; text="${rest%:*}"; light="${rest##*:}"
  assert_eq "$(printf '%s' "$text" | tr '|' '\n')" "$(cat "$B/pipeline-$name.yaml")" "pipeline-$name.yaml text"
  assert_eq 1 "$(tail -c1 "$B/pipeline-$name.yaml" | wc -l | tr -d ' ')" "pipeline-$name.yaml ends in one newline"
  [[ "$(grep -c $'\r' "$B/pipeline-$name.yaml")" -eq 0 ]] || fail "pipeline-$name.yaml has a CR"
  mkdir -p "$T/pp-$name/canon-config"; cp "$B/pipeline-$name.yaml" "$T/pp-$name/canon-config/pipeline.yaml"
  "$ROOT/tools/pipeline.sh" check --project "$T/pp-$name" >/dev/null || fail "pipeline.sh refuses pipeline-$name.yaml"
  assert_eq "$light" "$("$ROOT/tools/pipeline.sh" light --project "$T/pp-$name")" "pipeline-$name.yaml light check"
done
fi

if [[ "$SECTION" == model ]]; then
# --- t-a0ad: --model and --no-git
M=claude-sonnet-5-6
bench gated canon 1 --model "$M" >/dev/null; n="$(cat "$T/n")"
assert_eq "ok|$M|" "$(col status)|$(col model)|$(col reason)" "--model: a gate on that model is a clean row"
assert_contains "$(grep -m1 "^args:" "$STUB_LOG")" "--model $M "
node -e '
  const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")), all = [];
  (function walk(o) { if (!o || typeof o !== "object") return; if (typeof o.id === "string" && o.alias === "sonnet") all.push(o.id); Object.values(o).forEach(walk); })(d.models);
  const tiers = Object.values(d.defaults).filter(s => s.claude).map(s => s.claude);
  if ([...new Set(all)].join() !== process.argv[2] || !tiers.length || tiers.some(m => m !== process.argv[2])) { console.error(all, tiers); process.exit(1); }
' "$T/w$n/canon/cockpit/model-tiers.json" "$M" || fail "--model: the registry's sonnet alias and every claude tier must name $M"
STUB_GATE_MODEL=claude-sonnet-5-5 bench gated canon 1 --model "$M" >/dev/null
assert_eq "contaminated|a gate ran on another model: claude-sonnet-5-5" "$(col status)|$(col reason)"
STUB_GATE_BROKEN=1 bench gated canon 1 --model "$M" >/dev/null
assert_eq incomplete "$(col status)" "an unreadable gate transcript is not ok"; assert_contains "$(col reason)" "the gate model cannot be read: "
bench closed canon 1 --model "$M" >/dev/null
assert_eq incomplete "$(col status)" "no gate transcript is not ok"; assert_contains "$(col reason)" "the gate model cannot be read: "
STUB_GATE_MODEL=claude-sonnet-5 bench gated canon 1 >/dev/null
assert_eq "ok|claude-sonnet-5-5" "$(col status)|$(col model)" "without --model nothing changes"
# --no-git: no repository in the project, the label and the prompt say so
bench gated canon 1 --model "$M" --no-git >/dev/null; n="$(cat "$T/n")"
assert_eq "ok|canon-nogit" "$(col status)|$(col arm)"
pp="$(cat "$T/host$n/proj-1.path")"; [[ ! -e "$pp/.git" && -e "$pp/todo.js" ]] || fail "--no-git: the project has a repository, or no session ran in it"
assert_contains "$(grep -m1 "^args:" "$STUB_LOG")" "This folder has no git"
[[ "$(grep -m1 "^args:" "$STUB_LOG")" != *"merge it to main"* ]] || fail "--no-git: the prompt still asks for a merge"
for a in "--model claude-opus-5-6" "--model sonnet"; do
  : > "$STUB_LOG"; rc=0
  # shellcheck disable=SC2086
  BENCH_WORK="$T/wm" BENCH_HOST="$T/hm" TMPDIR="$T/tmpd" "$B/run.sh" canon 1 $a --results "$T/refused-m.tsv" >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc" "$a is refused"; [[ ! -s "$STUB_LOG" ]] || fail "$a: a session ran"
done
rc=0; BENCH_WORK="$T/wm" BENCH_HOST="$T/hm" TMPDIR="$T/tmpd" "$B/run.sh" plain 1 --no-git --results "$T/refused-m.tsv" >/dev/null 2>&1 || rc=$?
assert_eq 2 "$rc" "plain --no-git is refused"
: > "$STUB_LOG"; rc=0; BENCH_WORK="$T/wu" BENCH_HOST="$T/hu" TMPDIR="$T/tmpd" "$B/run.sh" canon 1 --model claude-sonnet-99 --results "$T/refused-m.tsv" >/dev/null 2>&1 || rc=$?
[[ "$rc" != 0 && ! -s "$STUB_LOG" ]] || fail "a model the registry does not have ran a session (exit $rc)"
fi

if [[ "$SECTION" == report ]]; then
header() { sed -n "s/^HEADER=\\$'\(.*\)'\$/\1/p" "$B/run.sh" | while IFS= read -r h; do printf '%b\n' "$h"; done; }
[[ "$(header)" == date$'\t'*$'\t'gate_minutes ]] || fail "report: run.sh's header line was not read"
# --- report.sh: means over ok rows only, dropped rows named, $ per passing test n/a at 0 passes
{ header
  printf 'd\tplain\t1\t1\tok\t\tc\tm\te\t0.50\t1\t1\t1\t1\t2.0\t3\t20\t24\tn/a\tn/a\tn/a\tn/a\ts\n'
  printf 'd\tplain\t2\t1\tok\t\tc\tm\te\t1.50\t1\t1\t1\t1\t4.0\t3\t20\t24\tn/a\tn/a\tn/a\tn/a\ts\n'
  printf 'd\tplain\t3\t1\tfailed\trate limited\tc\tm\te\tn/a\tn/a\tn/a\tn/a\tn/a\t1.0\tn/a\t0\t24\tn/a\tn/a\tn/a\tn/a\tn/a\n'
  printf 'd\tcanon\t1\t1\tok\t\tc\tm\te\t2.00\t1\t1\t1\t1\t9.0\t3\t0\t24\t10k\t20k\t30k\tspeccheck=1000tok/1min;reviewer=2000tok/2min;evaluator=5000tok/3min\ts\n'
  printf 'd\tcanon-lean\t1\t1\tok\t\tc\tm\te\t1.00\t1\t1\t1\t1\t8.0\t3\t24\t24\t5k\t6k\t7k\treviewer=4000tok/2min\ts\n'
} > "$T/rep.tsv"
rep="$("$B/report.sh" "$T/rep.tsv")"
[[ "$rep" == *"| plain | 1 | n/a | 2 | 1 | 1.00 | 3.0 | 20.0 / 24 | 0.050 | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a |"* ]] || fail "report: plain means over the 2 ok rows: $rep"
[[ "$rep" == *"| canon | 1 | n/a | 1 | 0 | 2.00 | 9.0 | 0.0 / 24 | n/a | 2.00 | 3.00 | no | 10k | 20k | 30k | 50% | 3k |"* ]] || fail "report: canon split, 0 passes -> n/a: $rep"
[[ "$rep" == *"| canon-lean | 1 | n/a | 1 | 0 | 1.00 | 8.0 | 24.0 / 24 | 0.042 | 1.00 | 2.67 | no | 5k | 6k | 7k | 39% | 4k |"* ]] || fail "report: canon-lean carries the canon split: $rep"
[[ "$rep" == *"- plain run 3 step 1: failed (rate limited)"* ]] || fail "report: the dropped row is named"
# t-e9df: the 2x line at its edge, a lower score, a split by close, a labelled plain arm as the reference, and no plain at a step
r24() { printf 'd\t%s\t1\t%s\tok\t\tc\tm\te\t%s\t1\t1\t1\t1\t%s\t3\t%s\t24\t%s\t%s\t%s\tn/a\ts\t%s\n' "$@"; }   # arm step cost min passed plan impl gates close
{ header
  r24 plain@h 1 0.50 1.0 20 n/a n/a n/a n/a
  r24 canon+a 1 1.00 2.0 20 1k 1k 2k light
  r24 canon+a 1 0.80 2.2 20 1k 1k 2k full
  r24 canon+b 1 1.05 2.0 20 1k 2k 1k light
  r24 canon+c 1 1.00 2.0 19 1k 1k 1k full
  r24 canon+a 2 1.00 2.0 20 n/a 1k 1k light
} > "$T/rep2.tsv"
rep2="$("$B/report.sh" "$T/rep2.tsv")"
[[ "$rep2" == *"| canon+a | 1 | light | 1 | 0 | 1.00 | 2.0 | 20.0 / 24 | 0.050 | 2.00 | 2.00 | yes | 1k | 1k | 2k | 50% | n/a |"* ]] || fail "report: exactly 2x at the same score is yes: $rep2"
[[ "$rep2" == *"| canon+a | 1 | full | 1 | 0 | 0.80 | 2.2 | 20.0 / 24 | 0.040 | 1.60 | 2.20 | no | 1k | 1k | 2k | 50% | n/a |"* ]] || fail "report: split by close; time over 2x is no: $rep2"
[[ "$rep2" == *"| canon+b | 1 | light | 1 | 0 | 1.05 | 2.0 | 20.0 / 24 | 0.053 | 2.10 | 2.00 | no | 1k | 2k | 1k | 25% | n/a |"* ]] || fail "report: 2.1x cost is no: $rep2"
[[ "$rep2" == *"| canon+c | 1 | full | 1 | 0 | 1.00 | 2.0 | 19.0 / 24 | 0.053 | 2.00 | 2.00 | no | 1k | 1k | 1k | 33% | n/a |"* ]] || fail "report: a lower score is no at 2x: $rep2"
[[ "$rep2" == *"| canon+a | 2 | light | 1 | 0 | 1.00 | 2.0 | 20.0 / 24 | 0.050 | n/a | n/a | n/a | n/a | 1k | 1k | n/a | n/a |"* ]] || fail "report: no plain at the step and a missing phase read n/a: $rep2"
[[ "$rep2" == *"| plain@h | 1 | n/a | 1 | 0 | 0.50 | 1.0 | 20.0 / 24 | 0.025 | n/a |"* ]] || fail "report: a labelled plain arm has no canon columns: $rep2"
# t-fe6e: cache hit is the ratio of the sums (190k of 300k = 63.3%), not the mean of each row's ratio (70%); a zero sum reads n/a
rc3() { printf 'd\t%s\t1\t1\tok\t\tc\tm\te\t1.00\t%s\t1\t%s\t%s\t2.0\t%s\t20\t24\t1k\t1k\t1k\tn/a\ts\tfull\t%s\n' "$@"; }   # arm input cache_read cache_write turns first_edit_turn
{ header; rc3 canon+z 10000 90000 0 4 2; rc3 canon+z 100000 100000 0 7 5; rc3 canon+zero 0 0 0 3 n/a; } > "$T/rep3.tsv"
rep3="$("$B/report.sh" "$T/rep3.tsv")"
assert_eq "| 63.3% | 95k | 5.5 | 3.5 |" "$(grep -m1 '^| canon+z |' <<<"$rep3" | grep -o '| [^|]* | [^|]* | [^|]* | [^|]* |$')" "report: cache hit, cache read, turns, turns to edit (t-e6b7)"
assert_eq "| n/a | 0k | 3.0 | n/a |" "$(grep -m1 '^| canon+zero |' <<<"$rep3" | grep -o '| [^|]* | [^|]* | [^|]* | [^|]* |$')" "report: a zero sum and no first edit read n/a"

# t-e590: the minutes table: means over ok rows, each gate per row, n/a where a row (or an older file) has none
rm8() { printf 'd\t%s\t1\t1\t%s\t\tc\tm\te\t1.00\t1\t1\t1\t1\t10.0\t3\t20\t24\t1k\t1k\t1k\tn/a\ts\tlight\t3\t%s\t2.00\t3.00\t%s\t1.00\t%s\t1.00\t0.50\t2.50\t%s\n' "$@"; }   # arm status session close gates gate_minutes
{ header; rm8 canon+m ok 10.00 4.00 6.00 "evaluator=4.00;speccheck=2.00"; rm8 canon+m ok 12.00 n/a 4.00 "evaluator=4.00"; rm8 canon+m failed 90.00 80.00 80.00 "evaluator=80.00"; } > "$T/rep4.tsv"
rep4="$("$B/report.sh" "$T/rep4.tsv")"
[[ "$rep4" == *"Where the minutes go"*"| canon+m | 1 | light | 2 | 11.0 | 2.0 | 3.0 | 4.0 | 1.0 | 5.0 | 1.0 | 0.5 | 2.5 | evaluator 4.0, speccheck 1.0 |"* ]] || fail "report: the minutes table over ok rows: $rep4"
[[ "$rep4" == *"| arm | step | close | kept | session | plan | build | close stage | outside | gates | tests | other tools | model | each gate |"$'\n'"|---|"* ]] || fail "report: the minutes table's header: $rep4"
[[ "$rep2" == *"| plain@h | 1 | n/a | 1 | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a |"* ]] || fail "report: rows without minutes read n/a: $rep2"
fi

if [[ "$SECTION" == minutes ]]; then
# --- t-e590: run.sh fills the columns from a raw copy it keeps beside the results file, and never overwrites one
MIN="min_session min_plan min_build min_close min_outside min_gates min_tests min_tools min_model gate_minutes"
mins() { local c out=""; for c in $MIN; do out+="$(col "$c") "; done; printf '%s' "${out% }"; }
lsr() { ls -R "$B/results" 2>/dev/null || true; }   # a fresh clone has no results folder
results_before="$(lsr | cksum)"
bench timed canon 1 >/dev/null; n="$(cat "$T/n")"
want="10.00 2.00 3.00 3.00 2.00 2.00 0.00 0.00 8.00 evaluator=2.00"
assert_eq "$want" "$(mins)" "run.sh: a light close with no close.started, both splits and the gate"
assert_eq "n/a" "$(col gate_runs)" "an event log with no gate.cost for the ticket reads n/a (t-7b20)"
raw="$T/raw/canon-run1-step1-s1"
[[ -f "$raw/ticket/ticket.md" && -L "$raw/ticket/link" ]] || fail "the raw copy holds the ticket folder, links kept as links"
again() { node "$B/minutes.js" "$1/transcript.jsonl" "$1/subagents" "$1/events" t-abcd | tr '\t' ' '; }
assert_eq "$want" "$(again "$raw")" "minutes.js on the raw copy gives the row's numbers"
echo kept > "$raw/mark"; bench timed canon 1 >/dev/null
[[ "$(ls -d "$raw"* | wc -l | tr -d ' ')" == 2 && "$(cat "$raw/mark")" == kept ]] || fail "a second run with the same names keeps the first raw folder"
bench timed plain 1 >/dev/null; assert_eq "10.00 n/a n/a n/a n/a 2.00 0.00 0.00 8.00 evaluator=2.00" "$(mins)" "a plain row fills the activity split and no stage"
[[ -f "$T/raw/plain-run1-step1-s1/transcript.jsonl" && ! -e "$T/raw/plain-run1-step1-s1/events" && ! -e "$T/raw/plain-run1-step1-s1/ticket" ]] || fail "a plain row's raw copy holds no canon events or ticket"
bench edits plain 1 >/dev/null; assert_eq "n/a n/a n/a n/a n/a n/a n/a n/a n/a n/a" "$(mins)" "a transcript with no times reads n/a"
bench ok plain 1 >/dev/null; assert_eq "n/a n/a n/a n/a n/a n/a n/a n/a n/a n/a" "$(mins)" "no transcript for the session reads n/a"
assert_eq "$results_before" "$(lsr | cksum)" "the suite writes nothing under bench/vs-plain/results"

# --- minutes.js on fixtures. at <mm> <type> [content blocks]: a transcript line; ev <day> <hh:mm> <kind> [role]; agent <name> <type> <from> <to>
F="$T/fx"
new() { rm -rf "$F"; mkdir -p "$F/sub" "$F/events"; }
at() { printf '{"type":"%s","timestamp":"2026-01-01T23:%s:00Z","message":{"content":[%s]}}\n' "$2" "$1" "${3:-}" >> "$F/t.jsonl"; }
use() { node -e 'const [id, name, command, bg] = process.argv.slice(1); console.log(JSON.stringify({ type: "tool_use", id, name, input: { command, run_in_background: bg === "bg" } }))' "$@"; }
res() { printf '{"type":"tool_result","tool_use_id":"%s"}' "$1"; }
ev() { printf '{"ts":"2026-01-0%sT%s:00Z","kind":"%s","data":{"ticket":"%s","role":"%s"}}\n' "$1" "$2" "$3" "${5:-t-1}" "${4:-}" >> "$F/events/2026-01-0$1.jsonl"; }
agent() { { printf '{"type":"attachment","timestamp":"2026-01-01T22:00:00Z"}\n'; printf '{"type":"user","timestamp":"2026-01-01T23:%s:00Z"}\n{"type":"assistant","timestamp":"2026-01-01T23:%s:00Z"}\n' "$3" "$4"; } > "$F/sub/agent-$1.jsonl"
          printf '{"agentType":"%s"}' "$2" > "$F/sub/agent-$1.meta.json"; }   # the attachment line carries the parent session's older time, as Claude Code writes it
got() { node "$B/minutes.js" "$F/t.jsonl" "$F/sub" "${2:-$F/events}" "${1:-t-1}" | tr '\t' ' '; }
stages() { got | cut -d' ' -f1-5; }; acts() { got | cut -d' ' -f1,6-; }

# a gate in the background (10-20) over a test (18-24) over a tool (23-26), and a subagent that is no gate (30-32)
new; at 00 user; at 10 assistant "$(use a Agent x bg)"; at 10 user "$(res a)"; at 18 assistant "$(use b Bash 'cd /p && node --test')"; at 23 assistant "$(use c Bash ls)"; at 24 user "$(res b)"; at 26 user "$(res c)"; at 40 assistant
agent g canon-evaluator 10 20; agent h Explore 30 32
assert_eq "40.00 10.00 4.00 4.00 22.00 evaluator=10.00;other=2.00" "$(acts)" "activity: overlaps counted once, gates before tests before tools; a background gate by its own lines"
assert_eq "40.00 n/a n/a n/a n/a 10.00 4.00 4.00 22.00 evaluator=10.00;other=2.00" "$(got - -)" "plain: stages n/a, activity filled"
# a background test ends at its notification, a call that never returned at the session's end
new; at 00 user; at 05 assistant "$(use b Bash 'npm test' bg)"; at 05 user "$(res b)"; printf '{"type":"user","timestamp":"2026-01-01T23:15:00Z","message":{"content":"<tool-use-id>b</tool-use-id>"}}\n' >> "$F/t.jsonl"; at 18 assistant "$(use c Bash ls)"; at 20 user
assert_eq "20.00 0.00 10.00 2.00 8.00 n/a" "$(acts)" "activity: a background test and an unanswered call"
# what counts as a test command: named in an argument or a heredoc it does not run
is_test() { new; at 00 user; at 01 assistant "$(use b Bash "$1")"; at 03 user "$(res b)"; at 04 user; [[ "$(acts | cut -d' ' -f3)" == 2.00 ]]; }
for c in 'node --test' 'cd x && FOO=1 node --test-reporter=tap --test t.js' 'npm test' 'npm run test' 'timeout 60 bash scripts/test.sh --only x' 'sprint evidence stamp t-1 test-sh -- node --test' '/c/tools/sprint fast-evidence t-1' 'out=$(node --test 2>&1)' \
  'if node --test; then echo ok; fi' '! node --test' 'for i in 1 2; do node --test; done' 'while npm test; do :; done' 'if x; then npm test; else node --test; fi' '"$X/sprint" fast-evidence t-1' "'/a b/node' --test" \
  "bash -c 'cd x && node --test'" 'bash -lc "npm test"' 'bash -x scripts/test.sh' 'timeout -k 5 60 npm test' 'out="$(node --test 2>&1)"' 'time env FOO=1 npm test' 'time -p node --test' 'env -i PATH=/bin npm test' 'env -u HOME -i npm test' 'out=`node --test`' 'echo "`npm test`"' \
  'if x; then y; elif npm test; then z; fi' 'until npm test; do x; done' 'if x; then y; else npm test; fi' '/usr/bin/npm test' 'exec npm test' 'command npm test' 'nohup npm test' 'env --ignore-environment npm test' \
  'zsh -f scripts/test.sh' 'bash --norc -x -c "npm test"' "sh -c 'npm test'" 'timeout -s KILL 60 npm test' 'timeout --foreground 60 npm test' 'FOO="a b" ./tools/sprint fast-evidence t-1'; do
  is_test "$c" || fail "minutes.js: not counted as a test: $c"; done
for c in 'sprint start "x" --quick --test "node --test"' "cat > plan.md <<'E'"$'\nnode --test\nE' 'git commit -m "npm test"' 'node todo.js list' 'cat scripts/test.sh' 'sprint evidence list' \
  'node todo.js add "--test"' 'echo "if node --test; then"' "bash -c 'echo npm test'" '# node --test' 'git commit -m "x; npm test"' "echo 'see \`npm test\`'" 'sudo npm test' 'ls | xargs node --test'; do   # the last two: forms README.md does not list
  ! is_test "$c" || fail "minutes.js: counted as a test: $c"; done

# stages: a repeated approval, a close event before it, another ticket's events, a spec check that is not the close, a run past UTC midnight
new; printf '{"type":"user","timestamp":"2026-01-01T23:30:00Z"}\n{"type":"user","timestamp":"2026-01-02T00:30:00Z"}\n' > "$F/t.jsonl"
ev 1 23:31 sprint.started "" t-2; ev 1 23:35 sprint.started; ev 1 23:36 gate.started speccheck; ev 1 23:40 plan.approved; ev 1 23:41 gate.started speccheck; ev 2 00:05 gate.started evaluator; ev 2 00:10 plan.approved; ev 2 00:12 close.started; ev 2 00:20 sprint.completed; ev 2 00:25 sprint.completed
assert_eq "60.00 5.00 25.00 15.00 15.00" "$(stages)" "stages: first events only, the first gate that is not the spec check begins the close, both day files read"
# each missing boundary takes only its own columns to n/a
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:20 plan.approved; ev 1 23:40 sprint.completed
assert_eq "50.00 10.00 n/a n/a 20.00" "$(stages)" "stages: no sign of the close"
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:20 plan.approved; ev 1 23:30 close.started
assert_eq "50.00 10.00 10.00 n/a n/a" "$(stages)" "stages: never completed"
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:20 plan.approved; ev 1 23:40 sprint.completed; ev 1 23:45 close.started
assert_eq "50.00 10.00 n/a n/a 20.00" "$(stages)" "stages: a close sign after the sprint completed is not its close"
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:20 plan.approved; ev 1 23:40 close.started; ev 1 23:40 sprint.completed
assert_eq "50.00 10.00 20.00 0.00 20.00" "$(stages)" "stages: a close sign at the moment the sprint completed still counts"
new; at 00 user; at 50 user; ev 1 23:20 plan.approved; ev 1 23:40 sprint.completed
assert_eq "50.00 n/a n/a n/a n/a" "$(stages)" "stages: no start"
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:20 plan.approved; ev 1 23:30 close.confirmed; ev 1 23:40 sprint.completed
printf '{"kind":"sprint.started","data":{"ticket":"t-1"}}\n' >> "$F/events/2026-01-01.jsonl"
assert_eq "50.00 10.00 10.00 10.00 20.00" "$(stages)" "stages: close.confirmed begins the close; an event with no time is skipped"
new; at 00 user; at 50 user; ev 1 23:10 sprint.started; ev 1 23:10 plan.approved; ev 1 23:10 close.started; ev 1 23:20 sprint.completed
assert_eq "50.00 0.00 0.00 10.00 40.00" "$(stages)" "stages: boundaries at the same moment read 0, not n/a"
# each of canon's three gates by its own name
new; at 00 user; at 30 user; agent a canon-spec-checker 05 08; agent b canon-reviewer 10 14; agent c canon-evaluator 20 21
assert_eq "30.00 8.00 0.00 0.00 22.00 speccheck=3.00;reviewer=4.00;evaluator=1.00" "$(acts)" "activity: the three gates, in the order they ran"
# lines and files that are not what they look like: a null line and block, a call with no input, ids never called, another tool's `npm test`,
# a second notification, a finished call named again later, stray files beside the agents and the day files, a linked agent file
new; at 00 user; echo null >> "$F/t.jsonl"; at 01 assistant 'null,{"type":"tool_use","id":"n","name":"Bash"}'; at 02 user "null,$(res n),$(res gone)"
at 05 assistant "$(use b Bash 'npm test' bg)"; at 05 user "$(res b)"
note() { printf '{"type":"user","timestamp":"2026-01-01T23:%s:00Z","message":{"content":"<tool-use-id>%s</tool-use-id>"}}\n' "$1" "$2" >> "$F/t.jsonl"; }
note 10 b; note 15 b; at 16 assistant "$(use f Bash ls)"; at 17 user "$(res f)"; at 18 assistant "$(use m Monitor 'npm test')"; at 19 user "$(res m)"; note 20 f; note 20 gone; at 25 user
agent x canon-evaluator 21 22; mv "$F/sub/agent-x.jsonl" "$F/agent-x.jsonl"; ln -s ../agent-x.jsonl "$F/sub/agent-x.jsonl"
cp "$F/agent-x.jsonl" "$F/sub/agent-y.jsonl.bak"; cp "$F/agent-x.jsonl" "$F/sub/old-agent-z.jsonl"
ev 1 23:01 sprint.started; mv "$F/events/2026-01-01.jsonl" "$F/events/2026-01-01.jsonl.bak"; cp "$F/events/2026-01-01.jsonl.bak" "$F/events/x2026-01-01.jsonl"
ev 1 23:03 plan.approved; ev 1 23:04 sprint.completed
assert_eq "25.00 n/a n/a n/a n/a 0.00 5.00 3.00 17.00 n/a" "$(got)" "odd lines and stray files change nothing"
new; assert_eq "n/a n/a n/a n/a n/a n/a n/a n/a n/a n/a" "$(got)" "no transcript"
rc=0; node "$B/minutes.js" x >/dev/null 2>&1 || rc=$?; assert_eq 2 "$rc" "minutes.js: a wrong call exits 2"
fi

echo "section $SECTION: done"
