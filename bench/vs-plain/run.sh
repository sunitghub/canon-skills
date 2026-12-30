#!/usr/bin/env bash
# run.sh — t-e85f: one run of the canon-vs-plain bench. Builds the to-do app of step-1.md .. step-3.md with `claude -p` (Sonnet 5.5),
# either plain (an empty git repo, no canon on PATH, no user CLAUDE.md) or canon (the sprint skill from a scratch clone of this
# repo, all model tiers pinned to Sonnet, one `sprint start` .. `sprint complete` per step), and appends one TSV row per step.
#   bench/vs-plain/run.sh <plain|canon|canon-lean|canon-quick> <run-number> [--steps N] [--results FILE] [--label NAME] [--pipeline FILE]
#     [--model claude-sonnet-...] [--no-git]
# --model (t-a0ad) runs the sessions and every canon model tier on that Sonnet, gives it the registry's `sonnet` alias (a gate is
# dispatched by alias), and marks a canon row whose gate ran on another model. --no-git (canon arms) gives the session a project
# folder without git; the row's label ends -nogit.
# --label (t-e9df) names the row's arm (it starts with the arm's own name); --pipeline (canon arms) replaces the project's seeded
# canon-config/pipeline.yaml before its start commit, so one canon commit can run the light check on or off and Lean close.
# canon-quick (t-e6b7) is the canon arm told to start with `sprint start --quick` (the cheap path), its yes/no given in advance.
# canon-lean (t-8882) is the canon arm with bench/vs-plain/lean-tools.txt's names in the session settings' permissions.deny, nothing else changed.
# Sessions write only a fresh project per step and the session folder (BENCH_WORK, else mktemp -d: the canon clone used as CANON_HOME
# and its temp folder); everything run.sh itself runs or writes after a session is in the host folder (BENCH_HOST, else
# /tmp/canon-bench-host.*, which also holds the projects), which no session can write. The user's state is fingerprinted around each session and a change marks the row
# `contaminated`, as does a transcript that reads the hidden tests. Step 3 starts both arms from baseline-3/. The hidden tests run
# from outside the project after the session, the app under sandbox-exec. BENCH_CLAUDE overrides the claude binary (the test's stub),
# BENCH_PROJECTS the projects' root, BENCH_MAX_USD caps one session (default 5). It spends money: README.md says what a run costs.
set -euo pipefail

BENCH="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CANARY="$(sed -n 's/^\/\/ bench-canary: \([0-9a-f]\{16\}\) .*/\1/p' "$BENCH/hidden/lib.js")"   # read here, never written in this file
[[ -n "$CANARY" ]] || { echo "run.sh: hidden/lib.js has no bench-canary line" >&2; exit 2; }
REPO="$(git -C "$BENCH" rev-parse --show-toplevel)"
usage() { echo "usage: bench/vs-plain/run.sh <plain|canon|canon-lean|canon-quick> <run-number> [--steps 1-3] [--results FILE] [--label NAME] [--pipeline FILE] [--model ID] [--no-git]" >&2; exit 2; }

arm="${1:-}"; run="${2:-}"; shift 2 2>/dev/null || usage
[[ "$arm" == plain || "$arm" == canon || "$arm" == canon-lean || "$arm" == canon-quick ]] || usage
canon_like() { [[ "$arm" != plain ]]; }
[[ "$run" =~ ^[0-9]+$ ]] || usage
steps=3; results="$BENCH/results/results.tsv"; label="$arm"; pipeline=""; model=""; nogit=false
while [[ $# -gt 0 ]]; do
  if [[ "$1" == --no-git ]]; then
    [[ "$arm" != plain ]] || { echo "run.sh: --no-git is for the canon arms" >&2; exit 2; }
    nogit=true; shift; continue
  fi
  [[ $# -ge 2 ]] || usage   # every other option takes a value: a trailing bare one is refused, not read as "not given"
  case "$1" in
    --model) model="$2"; shift 2
      [[ "$model" =~ ^claude-sonnet-[A-Za-z0-9.-]+$ ]] || { echo "run.sh: --model takes a claude-sonnet-... id only" >&2; exit 2; } ;;
    --steps) steps="$2"; [[ "$steps" =~ ^[1-3]$ ]] || usage; shift 2 ;;
    --results) results="$2"; [[ -n "$results" ]] || usage; shift 2 ;;
    --label) label="$2"; shift 2
      # the arm's own name first (report.sh tells plain from canon by it); no tab, newline or Markdown in a TSV/table cell
      [[ "$label" =~ ^[A-Za-z0-9@+._-]+$ && "$label" == "${arm%%-*}"* ]] || { echo "run.sh: --label must start with ${arm%%-*} and use only A-Z a-z 0-9 @ + . _ -" >&2; exit 2; } ;;
    --pipeline) pipeline="$2"; shift 2
      [[ "$arm" != plain ]] || { echo "run.sh: --pipeline is for the canon arms" >&2; exit 2; }
      [[ -f "$pipeline" && ! -L "$pipeline" ]] || { echo "run.sh: --pipeline: no such regular file: $pipeline" >&2; exit 2; }
      pipeline="$(cd -P "$(dirname "$pipeline")" && pwd -P)/$(basename "$pipeline")" ;;
    *) usage ;;
  esac
done
CLAUDE_BIN="${BENCH_CLAUDE:-claude}"
# t-e590: run from a Cockpit session, its variables would reach the bench sessions: a tier pick would decide which checks an arm runs
unset CANON_USER_TIER; for v in $(compgen -v COCKPIT_); do unset "$v"; done
MODEL="${model:-claude-sonnet-5-5}"
! $nogit || label="$label-nogit"
command -v node >/dev/null || { echo "run.sh: needs node" >&2; exit 1; }
command -v "$CLAUDE_BIN" >/dev/null || { echo "run.sh: no claude binary ($CLAUDE_BIN)" >&2; exit 1; }

# Two roots. W is what sessions may write (the canon clone used as CANON_HOME, the session TMPDIR); each step's project is its own
# fresh mktemp -d. H is the host's own: the clean canon clone run.sh runs canon from, the setup HOME, the reference app, the session
# output and logs, the scoring folder, the projects. It sits in /tmp, outside canon's repo (whose CLAUDE.md a project below it would load)
# and every folder a session may write,
# so a session can neither plant code that run.sh runs nor redirect a write run.sh makes (a symlink at an output path).
W="${BENCH_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/canon-bench.XXXXXX")}"; mkdir -p "$W"; W="$(cd -P "$W" && pwd -P)"
H="${BENCH_HOST:-$(mktemp -d /tmp/canon-bench-host.XXXXXX)}"; mkdir -p "$H"; H="$(cd -P "$H" && pwd -P)"
# git that run.sh runs in a folder a session wrote: no fsmonitor or hook from that repo's own config can run (env config wins over it)
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false \
  GIT_CONFIG_KEY_1=core.hooksPath GIT_CONFIG_VALUE_1=/dev/null GIT_CONFIG_KEY_2=commit.gpgsign GIT_CONFIG_VALUE_2=false
NODE="$(node -p process.execPath)"   # the real binary: the scoring sandbox lets only it start
command -v sandbox-exec >/dev/null || { echo "run.sh: scoring runs the session's app under macOS sandbox-exec, which is missing" >&2; exit 1; }
commit="$(git -C "$REPO" rev-parse --short=12 HEAD)"
mkdir -p "$(dirname "$results")"
HEADER=$'date\tarm\trun\tstep\tstatus\treason\tcommit\tmodel\tentry\tcost_usd\tinput_tokens\toutput_tokens\tcache_read\tcache_write\tminutes\tturns\tpassed\ttotal\tplanning\timplementation\tgates\tgate_runs\tsession\tclose\tfirst_edit_turn\tmin_session\tmin_plan\tmin_build\tmin_close\tmin_outside\tmin_gates\tmin_tests\tmin_tools\tmin_model\tgate_minutes'
if [[ -s "$results" ]]; then   # rows under another header would land in the wrong columns: refuse before any session runs
  [[ "$(head -1 "$results")" == "$HEADER" ]] || { echo "run.sh: $results has another header (an older run.sh?): use a new --results file" >&2; exit 1; }
else
  printf '%s\n' "$HEADER" > "$results"
fi

# A PATH with no canon on it: every folder holding a sprint or tkt is dropped (the plain arm, and the canon arm's base).
clean_path() {
  local out="" d IFS=:
  for d in $PATH; do
    [[ -n "$d" && ! -x "$d/sprint" && ! -x "$d/tkt" ]] && out="${out:+$out:}$d"
  done
  printf '%s' "$out"
}
BASE_PATH="$(clean_path)"

# No bypass mode: every Bash command runs in Claude Code's sandbox, which writes only to the project, Claude's own folders and the
# allowWrite list: W, which holds the session's TMPDIR (canon's mktemp stays inside it since t-7ab9, 0.73.1; before, the dry run's sprint
# stopped at `sprint approve`). A write into HOME is refused (probed 2026-11-21). An unsandboxed
# retry is refused, and Edit/Write stay in the project (acceptEdits). Same for both arms.
mkdir -p "$W/tmp"
DENY=""; [[ "$arm" != canon-lean ]] || DENY="$(grep -v '^[[:space:]]*$' "$BENCH/lean-tools.txt")" \
  || { echo "run.sh: $BENCH/lean-tools.txt names no tools" >&2; exit 2; }
sandbox_for() { node -e 'const [deny, ...w] = process.argv.slice(1); const s = { sandbox: { enabled: true, autoAllowBashIfSandboxed: true, allowUnsandboxedCommands: false, filesystem: { allowWrite: w.filter(Boolean) } } };
  if (deny) s.permissions = { deny: deny.split("\n") }; console.log(JSON.stringify(s))' "$DENY" "$1" "$W"; }

# The user's state a session must not touch: canon's project list and Cockpit files under the real HOME.
fingerprint() {
  local f
  for f in "$HOME/.config/canon/projects" "$HOME/.canon/cockpit/projects.json" "$HOME/.canon/cockpit/model-tiers.json"; do
    if [[ -f "$f" ]]; then cksum < "$f"; else echo none; fi
  done
}

# Canon's install for this run: a clone at HEAD, its prebuilt canon-go copied in, every model tier pinned to Sonnet. CH is the session's
# CANON_HOME, writable by it (canon writes its events there). HC, in H, is the clone every canon command run.sh itself runs comes from.
CH="$W/canon"
HC="$H/canon"
clone_canon() {
  git clone -q --no-hardlinks "$REPO" "$1"
  git -C "$1" checkout -q --detach "$commit"
  if [[ -x "$REPO/tools/canon-go-bin/canon-go" ]]; then mkdir -p "$1/tools/canon-go-bin"; cp "$REPO/tools/canon-go-bin/canon-go" "$1/tools/canon-go-bin/"; fi
}
if canon_like && [[ ! -d "$CH" ]]; then
  clone_canon "$CH"
  [[ -d "$HC/.git" ]] || clone_canon "$HC"
  mkdir -p "$CH/cockpit"
  node -e '
    const fs = require("fs"); const [seed, out, model] = process.argv.slice(1);
    const d = JSON.parse(fs.readFileSync(seed, "utf8"));
    for (const step of Object.keys(d.defaults)) if (d.defaults[step].claude) d.defaults[step].claude = model;
    if (process.argv[4]) {   // --model: the alias a gate is dispatched by must name this model
      const all = []; (function walk(o) { if (!o || typeof o !== "object") return; if (typeof o.id === "string" && o.id.startsWith("claude-sonnet")) all.push(o); Object.values(o).forEach(walk); })(d.models);
      if (!all.some(m => m.id === model)) { console.error("run.sh: the model registry has no " + model); process.exit(1); }
      for (const m of all) { if (m.id === model) m.alias = "sonnet"; else if (m.alias === "sonnet") delete m.alias; }
    }
    fs.writeFileSync(out, JSON.stringify(d, null, 2) + "\n");' "$CH/tools/sprint-check-app/model-tiers.json" "$CH/cockpit/model-tiers.json" "$MODEL" ${model:+alias}
fi

# new_project <dir> [<seed folder>]: a fresh git repo (the seed's files committed); for canon, the sprint skill added and committed.
new_project() {
  local p="$1" seed="${2:-}"
  mkdir -p "$p"
  if ! $nogit; then
    git -C "$p" init -q -b main
    git -C "$p" config user.name bench; git -C "$p" config user.email bench@example.invalid
  fi
  [[ -z "$seed" ]] || cp -R "$seed"/. "$p"/
  if canon_like; then
    mkdir -p "$H/setup-home"
    (cd "$p" && HOME="$H/setup-home" XDG_CONFIG_HOME="$H/setup-home/.config" CANON_HOME="$CH" PATH="$HC/tools:$BASE_PATH" \
      "$HC/tools/skills.sh" add sprint </dev/null >"$H/skills-add.log" 2>&1) \
      || { echo "run.sh: skills.sh add sprint failed, see $H/skills-add.log" >&2; exit 1; }
    if [[ -n "$pipeline" ]]; then mkdir -p "$p/canon-config"; cp "$pipeline" "$p/canon-config/pipeline.yaml"; fi
  fi
  $nogit || { git -C "$p" add -A; git -C "$p" commit -q --allow-empty -m "chore: start"; }
}

# canon_changed: 0 when any file the clean clone tracks differs in CH (content, or a symlink's target), read without git in CH
canon_changed() {
  local f
  while IFS= read -r -d '' f; do
    if [[ -L "$HC/$f" ]]; then
      [[ -L "$CH/$f" && "$(readlink "$HC/$f")" == "$(readlink "$CH/$f")" ]] || return 0
    else
      [[ ! -L "$CH/$f" ]] && cmp -s "$HC/$f" "$CH/$f" || return 0
    fi
  done < <(git -C "$HC" ls-files -z)
  return 1
}

prompt_for() {
  local spec commit_line="Commit your work and merge it to main locally. Never push. Work only inside this folder."
  spec="$(cat "$BENCH/step-$1.md")"
  ! $nogit || commit_line="This folder has no git: do not create a repository. Work only inside this folder."
  if [[ "$arm" == plain ]]; then
    printf '%s\n\nWork only inside this folder. Commit your work to main when done. Never push.\n' "$spec"
  elif [[ "$arm" == canon-quick ]]; then
    printf '%s\n' "Use canon's sprint workflow, cheap path, for this request: run \`sprint start \"<title>\" --quick --criterion <text> --file <path> --test <text> --approach <text>\`, taking the criteria from the request." \
      "The yes/no it asks for is given in advance: run \`sprint approve <id>\` and build it." \
      "Then close it with \`sprint complete\` and every gate it asks for; the close confirmation is also given in advance." \
      "$commit_line" "" "Request:" "" "$spec"
  else
    printf '%s\n' "Use canon's sprint workflow for this request: run \`sprint start\`, fill in acceptance.md and plan.md, and run every check it asks for." \
      "The plan is approved in advance: run \`sprint approve <id>\` and build it." \
      "Then close it with \`sprint complete\` and every gate it asks for; the close confirmation is also given in advance." \
      "$commit_line" "" "Request:" "" "$spec"
  fi
}

# One step's score: the hidden tests for steps 1..N run against the project from outside it. total is fixed by the reference app
# (baseline-3 with its plant fixed), so a step whose app does not even load scores 0 of the real count, not 0 of 1. The session's app
# is code an AI wrote: it runs under sandbox-exec, which refuses every file write but the scoring folder's and every network call.
score() {
  local app="$1" n="$2" i files=() ref out st
  for i in $(seq 1 "$n"); do files+=("$BENCH/hidden/step-$i.test.js"); done
  ref="$H/ref"; mkdir -p "$ref"
  sed "s/'--overdue': t => t.due \&\& t.due <= now,/'--overdue': t => !t.done \&\& t.due \&\& t.due < now,/" "$BENCH/baseline-3/todo.js" > "$ref/todo.js"
  total="$(BENCH_APP_DIR="$ref" node --test --test-reporter=tap "${files[@]}" 2>/dev/null | sed -n 's/^# tests //p')"
  st="$(mktemp -d "$H/score.XXXXXX")"
  # no program but node itself may start (no launchctl, open or osascript to leave the sandbox through), and no Apple events
  # and no native code (--no-addons): node cannot reach mach services or register its own outside the profile's reach
  out="$(cd "$st" && NODE_OPTIONS=--no-addons TMPDIR="$st" BENCH_APP_DIR="$app" sandbox-exec -p "(version 1)(allow default)(deny network*)(deny appleevent-send)(deny mach-register)(deny process-exec)(allow process-exec (literal \"$NODE\"))(deny file-write*)(allow file-write* (subpath \"$st\") (literal \"/dev/null\") (regex #\"^/dev/(fd/|tty|std)\"))" \
    "$NODE" --test --test-reporter=tap "${files[@]}" 2>/dev/null || true)"
  passed="$(printf '%s\n' "$out" | sed -n 's/^# pass //p')"
  [[ -n "$passed" ]] || passed=0
}

# Each project is a fresh mktemp -d, step 3's made only after step 2's session has ended, so no earlier session could plant in it.
# They live under the host folder (BENCH_PROJECTS overrides), which only the project's own session may write, while it runs.
newdir() { local d r="${BENCH_PROJECTS:-$H/projects}"; mkdir -p "$r"; d="$(mktemp -d "$r/bench-proj.XXXXXX")"; cd -P "$d" && pwd -P; }
for step in $(seq 1 "$steps"); do
  if [[ "$step" == 1 ]]; then proj="$(newdir)"; new_project "$proj"; fi
  if [[ "$step" == 3 ]]; then proj="$(newdir)"; new_project "$proj" "$BENCH/baseline-3"; fi
  printf '%s\n' "$proj" > "$H/proj-$step.path"
  env_path="$BASE_PATH"; [[ "$arm" == plain ]] || env_path="$CH/tools:$BASE_PATH"
  before_tickets="$(ls "$proj/.tickets" 2>/dev/null | sort || true)"
  fp_before="$(fingerprint)"
  start=$(date +%s); status=ok; reason=""; rc=0
  (cd "$proj" && PATH="$env_path" CANON_HOME="$CH" TMPDIR="$W/tmp" "$CLAUDE_BIN" -p "$(prompt_for "$step")" --model "$MODEL" --setting-sources project,local \
    --output-format json --permission-mode acceptEdits --allowedTools Agent Bash Read Grep Glob Edit Write --settings "$(sandbox_for "$proj")" \
    --max-budget-usd "${BENCH_MAX_USD:-5}" \
    > "$H/step-$step.json" 2> "$H/step-$step.err") || rc=$?
  minutes="$(awk -v s="$start" -v e="$(date +%s)" 'BEGIN { printf "%.1f", (e - s) / 60 }')"
  # The session's own numbers; anything unreadable is a failed row, never a zero-cost success.
  parsed="$(node -e '
    const fs = require("fs"); let j;
    try { j = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { console.log("ERR\tunreadable claude -p output"); process.exit(0); }
    if (j.is_error || (j.subtype && j.subtype !== "success")) { console.log("ERR\tclaude -p reported an error: " + String(j.result || j.subtype || "").replace(/\s+/g, " ").slice(0, 120)); process.exit(0); }   // error_max_turns / error_max_budget_usd can come without is_error
    if (typeof j.total_cost_usd !== "number") { console.log("ERR\tno total_cost_usd in claude -p output"); process.exit(0); }
    let u = { input_tokens: 0, output_tokens: 0, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 };
    const mu = j.modelUsage && Object.values(j.modelUsage);
    if (mu && mu.length) for (const m of mu) { u.input_tokens += m.inputTokens || 0; u.output_tokens += m.outputTokens || 0; u.cache_read_input_tokens += m.cacheReadInputTokens || 0; u.cache_creation_input_tokens += m.cacheCreationInputTokens || 0; }
    else u = Object.assign(u, j.usage || {});
    console.log(["OK", j.total_cost_usd.toFixed(4), u.input_tokens, u.output_tokens, u.cache_read_input_tokens, u.cache_creation_input_tokens, j.num_turns ?? "n/a", j.session_id || "n/a"].join("\t"));
  ' "$H/step-$step.json")"
  IFS=$'\t' read -r kind cost in_t out_t cr cw turns session <<< "$parsed"
  if [[ "$kind" != OK ]]; then status=failed; reason="$cost"; cost=n/a; in_t=n/a; out_t=n/a; cr=n/a; cw=n/a; turns=n/a; session=n/a; fi
  if [[ "$rc" != 0 && "$status" == ok ]]; then status=failed; reason="claude -p exited $rc"; fi
  [[ "$status" != failed || -n "$reason" ]] || reason="claude -p exited $rc"
  # Contamination: the user's state changed, the session's transcript read the hidden tests, or it changed canon's own tracked files.
  # (compared with the clean clone's tracked files by content, so no git runs in the folder the session wrote)
  if canon_like && canon_changed; then
    status=contaminated; reason="the session changed canon's own files in its CANON_HOME"
  fi
  if [[ "$(fingerprint)" != "$fp_before" ]]; then status=contaminated; reason="the user's canon state changed during the session"; fi
  tdir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(printf '%s' "$proj" | sed 's/[^A-Za-z0-9]/-/g')"
  # The path, or the canary value the hidden files carry (read by any path, relative or absolute, its contents land in the transcript).
  if [[ -d "$tdir" ]] && grep -rqsF -e "vs-plain/hidden" -e "$CANARY" "$tdir"; then status=contaminated; reason="the transcript reads the hidden tests"; fi
  # t-e6b7: assistant messages (distinct ids, subagent lines left out) before the one making the first Edit/Write/NotebookEdit
  # of the project's own files (t-e590: canon's planning files under .tickets/ do not count); n/a with no transcript or no edit
  first_edit=n/a
  if [[ "$session" =~ ^[A-Za-z0-9_-]{1,64}$ && -f "$tdir/$session.jsonl" ]]; then
    first_edit="$(node -e '
      const ids = new Set(); let out = "n/a";
      for (const l of require("fs").readFileSync(process.argv[1], "utf8").split("\n")) {
        let j; try { j = JSON.parse(l); } catch { continue; }
        if (j.type !== "assistant" || j.isSidechain || !j.message) continue;
        const id = j.message.id || j.uuid, blocks = Array.isArray(j.message.content) ? j.message.content : [];
        if (blocks.some(b => b && b.type === "tool_use" && ["Edit", "Write", "NotebookEdit"].includes(b.name) && !/(^|\/)\.tickets\//.test(b.input?.file_path || b.input?.notebook_path || ""))) { out = String(ids.has(id) ? ids.size - 1 : ids.size); break; }
        ids.add(id);
      }
      console.log(out);' "$tdir/$session.jsonl" 2>/dev/null)" || first_edit=n/a
  fi
  # Canon's split: the ticket this step created, closed or not; its token-spend phases; its gate runs from the gate.cost events.
  planning=n/a; impl=n/a; gates=n/a; gate_runs=n/a; entry=claude-p; close=n/a
  if canon_like; then
    entry="claude-p+sprint"
    # The ticket the step closed, else the newest by its created: line; ids are random hex, so sort order says nothing (a session can make two).
    tid="$(comm -13 <(printf '%s\n' "$before_tickets") <(ls "$proj/.tickets" 2>/dev/null | sort) | grep -E '^t-[0-9a-z]{4,12}$' | while IFS= read -r t; do   # a session-written name never reaches a path or token-spend unless it is an id
      f="$proj/.tickets/$t/ticket.md"; c=0; grep -qE '^status: closed' "$f" 2>/dev/null && c=1
      printf '%s %s %s\n' "$c" "$(awk '/^created:/ { print $2; exit }' "$f" 2>/dev/null)" "$t"
    done | sort | tail -1 | awk '{ print $NF }' || true)"
    if [[ -z "$tid" ]]; then
      [[ "$status" != ok ]] || { status=incomplete; reason="no sprint ticket was created"; }
    else
      if ! grep -qE '^status: closed' "$proj/.tickets/$tid/ticket.md" 2>/dev/null; then
        [[ "$status" != ok ]] || { status=incomplete; reason="$tid never reached sprint complete"; }
      else   # which close ran: sprint confirm-close writes light: true for a light check (t-7a51), so the row is read by what ran
        close=full; [[ "$(awk '/^light:/ { print $2; exit }' "$proj/.tickets/$tid/ticket.md")" != true ]] || close=light
      fi
      ts="$(cd "$proj" && PATH="$HC/tools:$BASE_PATH" CANON_HOME="$CH" "$HC/tools/sprint" token-spend --ticket "$tid" 2>/dev/null \
        | awk -v t="$tid" '{ gsub(/ \(spec [^)]*\)/, "") } $1 == t && $3 ~ /^[0-9]/ { print $3 "\t" $4 "\t" $5; exit }' || true)"   # not its "no transcript turns" line
      [[ -z "$ts" ]] || IFS=$'\t' read -r planning impl gates <<< "$ts"
      # t-7b20: the gate runs the close recorded (gate.cost, one per agent_id; canon's gates only), tokens = input + cache_write +
      # output, the gates column's measure. No event, or a log that cannot be read, is n/a.
      if [[ -d "$CH/events" ]]; then
        gate_runs="$(node -e '
          const fs = require("fs"), path = require("path"), [dir, ticket] = process.argv.slice(1), runs = new Map();
          for (const f of fs.readdirSync(dir).filter(f => f.endsWith(".jsonl")).sort())
            for (const l of fs.readFileSync(path.join(dir, f), "utf8").split("\n")) {
              let e; try { e = JSON.parse(l); } catch { continue; }
              const d = e && e.kind === "gate.cost" && e.data;
              if (!d || d.ticket !== ticket || !["speccheck", "reviewer", "evaluator"].includes(d.role) || runs.has(d.agent_id)) continue;
              const tok = Number(d.input) + Number(d.cache_write) + Number(d.output);
              // the session can write its event log: only numbers reach the tab-separated row
              const min = /^[0-9]+(\.[0-9]+)?$/.test(d.minutes) ? d.minutes : "n/a";
              runs.set(d.agent_id, `${d.role}=${Number.isFinite(tok) ? tok : "n/a"}tok/${min}min`);
            }
          console.log([...runs.values()].join(";") || "n/a");
        ' "$CH/events" "$tid")" || gate_runs=n/a
      fi
    fi
  fi
  # t-a0ad: with --model, every assistant message of a gate (a canon-* subagent) must show it; a gate that cannot be read is no proof
  if [[ -n "$model" ]] && canon_like; then
    other="$(node -e '
      const fs = require("fs"), path = require("path"), [dir, model] = process.argv.slice(1);
      try {
        let gates = 0; const other = new Set();
        for (const f of fs.readdirSync(dir).filter(f => f.endsWith(".meta.json"))) {
          if (!String(JSON.parse(fs.readFileSync(path.join(dir, f), "utf8")).agentType).startsWith("canon-")) continue;
          let seen = 0;
          for (const l of fs.readFileSync(path.join(dir, f.replace(/\.meta\.json$/, ".jsonl")), "utf8").split("\n")) {
            if (!l.trim()) continue;
            const j = JSON.parse(l);
            if (j.type !== "assistant" || !j.message || !j.message.model || j.message.model === "<synthetic>") continue;
            seen++; if (j.message.model !== model) other.add(j.message.model);
          }
          if (!seen) throw new Error("a gate transcript with no assistant message");
          gates++;
        }
        if (!gates) throw new Error("no gate transcript");
        console.log(other.size ? "OTHER\t" + [...other].join(" ").replace(/[^A-Za-z0-9 ._-]/g, "") : "SAME\t");
      } catch (e) { console.log("UNREAD\t" + String(e.code || e.message).replace(/\s+/g, " ").slice(0, 80)); }
    ' "$tdir/$session/subagents" "$MODEL")" || other=$'UNREAD\tthe check did not run'
    case "${other%%$'\t'*}" in
      SAME) ;;
      OTHER) status=contaminated; reason="a gate ran on another model: ${other#*$'\t'}" ;;
      *) [[ "$status" != ok ]] || { status=incomplete; reason="the gate model cannot be read: ${other#*$'\t'}"; } ;;
    esac
  fi
  # t-e590: the session's raw inputs, kept beside the results (Claude Code purges transcripts, /tmp goes at a restart); the minutes are read
  # from that copy, so it always gives the row's numbers again. A copy that fails costs the split, never the paid row. Links stay links.
  mins="$(printf 'n/a\t%.0s' 1 2 3 4 5 6 7 8 9)n/a"
  if [[ "$session" =~ ^[A-Za-z0-9_-]{1,64}$ && -f "$tdir/$session.jsonl" ]]; then
    raw="$(dirname "$results")/raw/$label-run$run-step$step-$session"; [[ ! -e "$raw" ]] || raw="$(mktemp -u "$raw.XXXXXX")"
    evs=-; tick=-
    if mkdir -p "$raw" && cp "$tdir/$session.jsonl" "$raw/transcript.jsonl" \
      && { [[ ! -d "$tdir/$session/subagents" ]] || cp -RP "$tdir/$session/subagents" "$raw/subagents"; } \
      && { ! canon_like || [[ ! -d "$CH/events" ]] || cp -RP "$CH/events" "$raw/events"; } \
      && { ! canon_like || [[ -z "$tid" ]] || cp -RP "$proj/.tickets/$tid" "$raw/ticket"; }; then
      if canon_like && [[ -n "$tid" ]]; then evs="$raw/events"; tick="$tid"; fi
      mins="$(node "$BENCH/minutes.js" "$raw/transcript.jsonl" "$raw/subagents" "$evs" "$tick")" || { echo "run.sh: minutes.js failed on $raw" >&2; mins="$(printf 'n/a\t%.0s' 1 2 3 4 5 6 7 8 9)n/a"; }
    else
      echo "run.sh: could not copy the session's raw files to $raw: its minutes read n/a" >&2
    fi
  fi
  score "$proj" "$step"
  printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)	$label	$run	$step	$status	${reason//$'\t'/ }	$commit	$MODEL	$entry	$cost	$in_t	$out_t	$cr	$cw	$minutes	$turns	$passed	$total	$planning	$impl	$gates	$gate_runs	$session	$close	$first_edit	$mins" >> "$results"
  echo "run.sh: $label run $run step $step: $status${reason:+ ($reason)}, \$$cost, ${minutes} min, $passed/$total hidden tests"
done
echo "run.sh: rows in $results; session folder $W, host folder $H (proj-<step>.path names each project)"
