#!/usr/bin/env bash
# pipeline.sh — the sprint pipeline's one reader (t-00e0). canon's default is skills/sprint/pipeline.yaml; a project may hold
# only what differs in <project>/canon-config/pipeline.yaml.
#   pipeline.sh resolve [--project <dir>|--as <tier>] [--full]   one line per node in run order: <order> <id> <kind> <on|off> <locked|open>
#                                                    (--as <tier>: that tier with no project, the table an untouched project gets; t-1d4a)
#                                                    (--full: tab separated, order id kind on|off locked|open group when prompt reason skip_on only produces note with about; "-" = none;
#                                                    a node with `only:` (it exists for one ticket option) or `before_approval: true` (it runs before the plan is approved,
#                                                    so it cannot change after it; t-9b13) is left out of the plain list, so the approve-time pin is unchanged)
#   pipeline.sh ids                                  the default's node ids, one per line
#   pipeline.sh verifies [<node>]                    <node><TAB><rule ids> canon checks when that node's step ends (t-836a)
#   pipeline.sh check [--project <dir>]              validate; prints "pipeline: ok (N nodes)"
#   pipeline.sh light [--project <dir>]              the project's light check, on or off (t-7a51; absent: off; economy: on unless the file says off; max: off)
#   pipeline.sh tier [--project <dir>] [--nodes]     the project's tier id (t-84b1); --nodes: `tier <id>`, then one line per node, <id> <locked|tier|open> <on|off> (who fixes the node, and the tier's default)
#   pipeline.sh tier --as <tier> [--nodes]           that tier's table with no project (t-90c6; the board's Use <tier> keeps the switches the tier allows)
#   pipeline.sh tiers [--default]                    the tier ids, one per line (t-525d: the seed's presets; the one list); --default: the one a person with no choice runs
# A project with no file, or a file of `extends: <tier>` alone (t-90c6: no switch of its own), runs the person's Model tier: CANON_USER_TIER, else the board's `user-tier`, else the seed's default tier; a file with any other line keeps its own tier. No --project is canon's default: balanced.
# The project file: `extends: <tier>` (required; t-84b1; the id of a seed preset): balanced (also the legacy `canon-default`), economy (code-simplifier off by default, light check on),
# max (spec check and reviewer on every tier, light check off, no `on:`, `off:` or `light-check:` line), checker-not-builder (spec check and reviewer on every tier, `off:` cannot name them). `on: [a, b]` (t-1a01: a tier-gated node, skip_on normal, run on every tier), `off: [a, b]` (or a `  - a` block list), `wrapup-order: [a, b, c]` (or a block
# list): a permutation of the nodes marked `group: wrapup`, nothing else; and `light-check: on|off` (t-7a51) at most once. Nothing is executed or evaluated from either file: they are read
# by awk as plain text, every line must match a shape listed here and in the default's header, and an id must be [a-z][a-z0-9-]*.
# A refusal exits 2 with one line naming the file, the line and the problem (a locked node, an unknown node, a bad shape). A project with
# no file gets canon's default. A symlink, a binary file or one over 64 KB is refused.

set -euo pipefail
export LC_ALL=C

_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
DEFAULT_FILE="$SCRIPT_DIR/../skills/sprint/pipeline.yaml"
MAX_BYTES=65536
SEED_FILE="${PIPELINE_SEED:-$SCRIPT_DIR/sprint-check-app/model-tiers.json}"   # t-525d: the tier ids are this file's presets (the test points it at a copy)
TIER_IDS=""; TIER_DEFAULT=""

usage() { sed -n '2,17p' "$_SOURCE" | sed 's/^# \{0,1\}//'; }
die() { echo "pipeline: $*" >&2; exit 2; }

# read -d '' (not $(cat <<…)): bash 3.2 mis-parses a quote inside a heredoc in a command substitution; read returns 1 at EOF, hence || true
read -r -d '' PROG <<'AWK' || true
function fail(f, n, msg) { gsub(/[^ -~]/, "?", msg); printf "pipeline: %s: line %d: %s\n", f, n, msg > "/dev/stderr"; exit 2 }   # msg may echo hostile bytes (a bad id): printable ASCII only
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function tier_known(t,   n, k, a) { if (t == "canon-default") return 1; n = split(ENVIRON["PIPE_TIERS"], a, " "); for (k = 1; k <= n; k++) if (a[k] == t) return 1; return 0 }   # t-525d: the ids come from the seed (bash passes them)
function tier_list(last,   n, k, a, out) { n = split(ENVIRON["PIPE_TIERS"], a, " "); for (k = 1; k <= n; k++) out = out (k > 1 ? (k == n && last != "" ? last : ", ") : "") a[k]; return out }
function okid(s) { return s ~ /^[a-z][a-z0-9-]*$/ && length(s) <= 40 }
function val(f, n, s,   v) {
  v = trim(s)
  if (v ~ /^"[^"]*"$/) return substr(v, 2, length(v) - 2)
  if (v ~ /["'#]/) fail(f, n, "a value with a quote or '#' must be one double-quoted string")
  return v
}
function readline(f, st,   rc) {
  rc = (getline line < f)
  if (rc < 0) { printf "pipeline: %s: cannot read\n", f > "/dev/stderr"; exit 2 }
  if (rc > 0) { st["n"]++; sub(/\r$/, "", line); if (length(line) > 400) fail(f, st["n"], "line over 400 characters"); if (st["n"] > 2000) fail(f, st["n"], "more than 2000 lines") }
  return rc
}
function parse_default(f,   st, innodes, k, idx, key, v, i) {
  st["n"] = 0; innodes = 0; N = 0
  while (readline(f, st) > 0) {
    ln = st["n"]
    if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) continue
    if (line == "nodes:") { if (innodes) fail(f, ln, "nodes: twice"); innodes = 1; continue }
    if (!innodes) fail(f, ln, "expected 'nodes:' first")
    if (line ~ /^  - id: /) {
      sub(/^  - id: /, "", line); v = val(f, ln, line)
      if (!okid(v)) fail(f, ln, "bad node id '" v "' (lowercase letters, digits and '-', starting with a letter)")
      if (v in SEEN) fail(f, ln, "node '" v "' listed twice")
      if (N >= 200) fail(f, ln, "more than 200 nodes")
      N++; ID[N] = v; SEEN[v] = N; continue
    }
    if (line ~ /^    [a-z_]+: /) {
      if (N == 0) fail(f, ln, "a field before any '- id:'")
      k = line; sub(/^    /, "", k); idx = index(k, ": "); key = substr(k, 1, idx - 1); v = val(f, ln, substr(k, idx + 2))
      if (key !~ /^(kind|order|locked|reason|group|when|prompt|skip_on|only|before_approval|produces|note|with|about|verifies)$/) fail(f, ln, "unknown field '" key "'")
      if ((N, key) in HAVE) fail(f, ln, "field '" key "' twice in node '" ID[N] "'")
      HAVE[N, key] = 1; F[N, key] = v; continue
    }
    fail(f, ln, "unsupported line (see the header of skills/sprint/pipeline.yaml)")
  }
  close(f)
  if (N == 0) fail(f, 0, "no nodes")
  for (i = 1; i <= N; i++) {
    if (!((i, "kind") in HAVE) || F[i, "kind"] !~ /^(step|gate|agent|you)$/) fail(f, 0, "node '" ID[i] "' needs kind: step, gate, agent or you")
    if (!((i, "order") in HAVE) || F[i, "order"] !~ /^[0-9]+$/) fail(f, 0, "node '" ID[i] "' needs a numeric order")
    if (F[i, "order"] in ORD) fail(f, 0, "nodes '" ORD[F[i, "order"]] "' and '" ID[i] "' share order " F[i, "order"])
    ORD[F[i, "order"]] = ID[i]
    if (!((i, "locked") in HAVE) || F[i, "locked"] !~ /^(true|false)$/) fail(f, 0, "node '" ID[i] "' needs locked: true or false")
    if (F[i, "locked"] == "true" && F[i, "reason"] == "") fail(f, 0, "locked node '" ID[i] "' needs a reason")
    if ((i, "group") in HAVE && F[i, "group"] != "wrapup") fail(f, 0, "node '" ID[i] "': group must be wrapup")
    if ((i, "skip_on") in HAVE && F[i, "skip_on"] !~ /^(light|manual|normal)(,(light|manual|normal))*$/) fail(f, 0, "node '" ID[i] "': skip_on must be light, manual and/or normal (t-1a01), comma-joined")
    if ((i, "only") in HAVE && F[i, "only"] != "manual") fail(f, 0, "node '" ID[i] "': only must be manual")
    if ((i, "before_approval") in HAVE && F[i, "before_approval"] != "true") fail(f, 0, "node '" ID[i] "': before_approval must be true")
    if ((i, "produces") in HAVE && F[i, "produces"] !~ /^[a-z]+\.[a-z-]+$/) fail(f, 0, "node '" ID[i] "': produces must be an artifact rule id (internal/artifact)")
    if ((i, "verifies") in HAVE && F[i, "verifies"] !~ /^[a-z]+\.[a-z-]+(,[a-z]+\.[a-z-]+)*$/) fail(f, 0, "node '" ID[i] "': verifies must be node rule ids (walk.NodeRules), comma-joined")
  }
  # t-a4e8: `with` names a later node this one is dispatched beside (it is not that node's precondition: canon-go walk --at)
  for (i = 1; i <= N; i++) if ((i, "with") in HAVE) {
    if (!(F[i, "with"] in SEEN)) fail(f, 0, "node '" ID[i] "': with names no node ('" F[i, "with"] "')")
    if (F[SEEN[F[i, "with"]], "order"] + 0 <= F[i, "order"] + 0) fail(f, 0, "node '" ID[i] "': with needs a node with a higher order")
  }
  # t-9b13: a node left out of the pin must really run before approval, or a close gate could leave the pin
  for (i = 1; i <= N; i++) if ((i, "before_approval") in HAVE) {
    if (!("approve-plan" in SEEN)) fail(f, 0, "node '" ID[i] "': before_approval needs the approve-plan node")
    if (F[i, "order"] + 0 >= F[SEEN["approve-plan"], "order"] + 0) fail(f, 0, "node '" ID[i] "': before_approval needs an order below approve-plan's")
  }
}
function parse_override(f,   st, cur, v, body, parts, m, j, t) {
  st["n"] = 0; cur = ""; EXT = 0; NO = 0; NW = 0; SAWOFF = 0; SAWON = 0; SAWWO = 0; LIGHT = ""
  while (readline(f, st) > 0) {
    ln = st["n"]
    if (line ~ /^[ \t]*$/ || line ~ /^[ \t]*#/) continue
    if (line ~ /^extends:/) {
      if (EXT) fail(f, ln, "extends twice")
      sub(/^extends:[ \t]*/, "", line); line = trim(line)
      if (!tier_known(line)) fail(f, ln, "extends must be " tier_list(" or ") " (or the legacy canon-default)")
      TIERID = (line == "canon-default") ? "balanced" : line   # t-84b1: the legacy value is the Balanced tier
      EXT = 1; cur = ""; continue
    }
    if (line ~ /^light-check:/) {   # t-7a51: the project's light check for two-way changes
      if (!LOCKLN) LOCKLN = ln
      if (LIGHT != "") fail(f, ln, "light-check twice")
      body = line; sub(/^light-check:[ \t]*/, "", body); body = trim(body)
      if (body != "on" && body != "off") fail(f, ln, "light-check must be on or off")
      LIGHT = body; cur = ""; continue
    }
    if (line ~ /^(on|off|wrapup-order):/) {
      key = line; sub(/:.*$/, "", key); body = line; sub(/^[a-z-]+:[ \t]*/, "", body); body = trim(body)
      if (key != "wrapup-order" && !LOCKLN) LOCKLN = ln
      if (key == "off") { if (SAWOFF) fail(f, ln, "off twice"); SAWOFF = 1 } else if (key == "on") { if (SAWON) fail(f, ln, "on twice"); SAWON = 1 } else { if (SAWWO) fail(f, ln, "wrapup-order twice"); SAWWO = 1 }
      cur = ""
      if (body == "") { cur = key; continue }
      if (substr(body, 1, 1) != "[" || substr(body, length(body), 1) != "]") fail(f, ln, key " must be [id, id] or a '  - id' list")
      body = substr(body, 2, length(body) - 2)
      if (index(body, "[") || index(body, "]")) fail(f, ln, key " must be [id, id] or a '  - id' list")
      if (trim(body) == "") continue
      m = split(body, parts, ",")
      for (j = 1; j <= m; j++) { t = trim(parts[j]); if (!okid(t)) fail(f, ln, "bad node id '" t "'"); push(f, ln, key, t) }
      continue
    }
    if (line ~ /^  - / && cur != "") {
      t = line; sub(/^  - /, "", t); t = trim(t)
      if (!okid(t)) fail(f, ln, "bad node id '" t "'")
      push(f, ln, cur, t); continue
    }
    fail(f, ln, "unsupported line (extends: <tier>, on: [..], off: [..], wrapup-order: [..], light-check: on|off)")
  }
  close(f)
  if (!EXT) fail(f, 0, "missing 'extends: <tier>' (" tier_list("") ", or the legacy canon-default)")
  if (ENVIRON["PIPE_USER_TIER"] != "") TIERID = ENVIRON["PIPE_USER_TIER"]   # t-90c6: the shell sets it only for an untouched file (extends: alone)
  apply_tier(f)
}
# t-84b1: the tier table, the one owner of what a tier fixes. The floor (a high-risk walk runs the spec check and the reviewer, canon-go walk)
# and the locked nodes (eval among them) are outside it.
function tier_runs_all(id) { return (TIERID == "max" || TIERID == "checker-not-builder") && (id == "spec-check" || id == "reviewer") }
function tier_default_off(id) { return TIERID == "economy" && id == "code-simplifier" }
function apply_tier(f,   id) {
  if (TIERID == "max" && LOCKLN) fail(f, LOCKLN, "max: every check is locked, so off:, on: and light-check: are not allowed")
  for (id in ONSET) if (F[SEEN[id], "skip_on"] !~ /(^|,)normal(,|$)/) {
    if (tier_default_off(id)) { delete ONSET[id]; REON[id] = 1 }   # on: switches a tier-off node back on
    else fail(f, ONLN[id], "node '" id "' is not tier-gated: on: switches only the spec check and the reviewer (skip_on: normal)")
  }
  for (id in OFFSET) if (tier_runs_all(id)) fail(f, OFFLN[id], "node '" id "' is set by the " TIERID " tier and cannot be switched off")
  for (id in SEEN) {
    if (tier_runs_all(id) && !(id in ONSET)) { ONSET[id] = 1; ONLN[id] = 0 }
    if (tier_default_off(id) && !(id in REON) && !(id in OFFSET)) { OFFSET[id] = 1; NO++ }
  }
  if (TIERID == "economy" && LIGHT == "") LIGHT = "on"   # max refused a light-check line above, so its light check stays off
}
function push(f, ln, key, id) {
  if (!(id in SEEN)) fail(f, ln, "unknown node '" id "'")
  if (key == "off") {
    if (id in OFFSET) fail(f, ln, "node '" id "' listed twice in off")
    if (F[SEEN[id], "locked"] == "true") fail(f, ln, "node '" id "' is locked: " F[SEEN[id], "reason"])
    OFFSET[id] = 1; OFFLN[id] = ln; NO++
  } else if (key == "on") {   # t-1a01: switches a tier-gated node (skip_on: normal) on for every tier
    if (id in ONSET) fail(f, ln, "node '" id "' listed twice in on")
    ONSET[id] = 1; ONLN[id] = ln   # tier-gated or not is checked in apply_tier, once the tier is known
  } else {
    if (id in WOSET) fail(f, ln, "node '" id "' listed twice in wrapup-order")
    WOSET[id] = 1; NW++; WO[NW] = id
  }
}
BEGIN {
  dflt = ENVIRON["PIPE_DEFAULT"]; proj = ENVIRON["PIPE_PROJECT"]; full = ENVIRON["PIPE_FULL"]
  TIERID = "balanced"
  parse_default(dflt)
  if (ENVIRON["PIPE_VERIFIES"] != "") {   # t-836a: canon's default only; a project file cannot hold the field
    one = ENVIRON["PIPE_VERIFIES"]
    if (one != "*" && !(one in SEEN)) { printf "pipeline: unknown node '%s'\n", one > "/dev/stderr"; exit 2 }
    for (i = 1; i <= N; i++) if (((i, "verifies") in HAVE) && (one == "*" || one == ID[i])) print ID[i] "\t" F[i, "verifies"]
    exit 0
  }
  if (proj != "") {
    parse_override(proj)
    for (id in ONSET) if (id in OFFSET) fail(proj, ONLN[id], "node '" id "' is in both on and off")
  } else if (ENVIRON["PIPE_USER_TIER"] != "") {   # t-90c6: no file, or tier --as: the tier alone, as an `extends:`-only file
    TIERID = ENVIRON["PIPE_USER_TIER"]; apply_tier("")
  }
  # t-749b: the evaluator's fast evidence is the project's own test command, narrowed: a project that switches test-stamp off (no test
  # command) has none either, so fast-evidence goes off with it and shows as off (its Wrapup Gates row and summary line, like any off node)
  if (("test-stamp" in OFFSET) && ("fast-evidence" in SEEN) && !("fast-evidence" in OFFSET)) { OFFSET["fast-evidence"] = 1; NO++ }
  if (ENVIRON["PIPE_LIGHT"] != "") { print (LIGHT == "" ? "off" : LIGHT); exit 0 }
  if (ENVIRON["PIPE_TIER"] == "id") { print TIERID; exit 0 }
  if (ENVIRON["PIPE_TIER"] == "nodes") {
    printf "tier\t%s\n", TIERID
    for (i = 1; i <= N; i++) {
      id = ID[i]
      by = (F[i, "locked"] == "true") ? "locked" : ((TIERID == "max" || tier_runs_all(id)) ? "tier" : "open")
      printf "%s\t%s\t%s\n", id, by, (tier_default_off(id) ? "off" : "on")
    }
    exit 0
  }
  # sort node indexes by order
  for (i = 1; i <= N; i++) S[i] = i
  for (i = 1; i < N; i++) for (j = i + 1; j <= N; j++) if (F[S[j], "order"] + 0 < F[S[i], "order"] + 0) { t = S[i]; S[i] = S[j]; S[j] = t }
  if (NW > 0) {
    g = 0
    for (i = 1; i <= N; i++) if (F[S[i], "group"] == "wrapup") { g++; GSLOT[g] = i; GROUPSET[ID[S[i]]] = 1 }
    ok = (NW == g)
    for (i = 1; ok && i <= NW; i++) if (!(WO[i] in GROUPSET)) ok = 0
    if (!ok) {
      list = ""
      for (i = 1; i <= g; i++) list = list (i > 1 ? ", " : "") ID[S[GSLOT[i]]]
      printf "pipeline: %s: wrapup-order must list exactly: %s\n", proj, list > "/dev/stderr"; exit 2
    }
    for (i = 1; i <= g; i++) NEWIDX[i] = SEEN[WO[i]]
    for (i = 1; i <= g; i++) { SLOTORDER[i] = F[S[GSLOT[i]], "order"]; S[GSLOT[i]] = NEWIDX[i] }
    for (i = 1; i <= g; i++) OVERRIDEORDER[S[GSLOT[i]]] = SLOTORDER[i]
  }
  for (i = 1; i <= N; i++) {
    x = S[i]; id = ID[x]
    if (full == "" && (((x, "only") in HAVE) || ((x, "before_approval") in HAVE))) continue
    ord = (x in OVERRIDEORDER) ? OVERRIDEORDER[x] : F[x, "order"]
    on = (id in OFFSET) ? "off" : ((id in ONSET) ? "all" : "on")   # t-1a01: "all" = a tier-gated node the project runs on every tier (plain output moves, so the pin catches a toggle)
    lk = (F[x, "locked"] == "true") ? "locked" : "open"
    if (full != "") {
      grp = ((x, "group") in HAVE) ? F[x, "group"] : "-"; wh = ((x, "when") in HAVE) ? F[x, "when"] : "-"
      pr = ((x, "prompt") in HAVE) ? F[x, "prompt"] : "-"; rs = ((x, "reason") in HAVE) ? F[x, "reason"] : "-"
      sk = ((x, "skip_on") in HAVE) ? F[x, "skip_on"] : "-"; ol = ((x, "only") in HAVE) ? F[x, "only"] : "-"
      if (id in ONSET) { sk = ""; m2 = split(F[x, "skip_on"], SK, ","); for (q = 1; q <= m2; q++) if (SK[q] != "normal") sk = sk (sk == "" ? "" : ",") SK[q]; if (sk == "") sk = "-" }
      pd = ((x, "produces") in HAVE) ? F[x, "produces"] : "-"; nt = ((x, "note") in HAVE) ? F[x, "note"] : "-"
      wt = ((x, "with") in HAVE) ? F[x, "with"] : "-"; ab = ((x, "about") in HAVE) ? F[x, "about"] : "-"
      printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", ord, id, F[x, "kind"], on, lk, grp, wh, pr, rs, sk, ol, pd, nt, wt, ab
    } else printf "%s %s %s %s %s\n", ord, id, F[x, "kind"], on, lk
  }
}
AWK

# project_file <dir>: the override path when the folder has one, else nothing; refuses a symlink, a binary or an oversized file
project_file() {
  local dir="$1" f size clean
  [[ -d "$dir" ]] || die "--project: not a folder: $dir"
  f="$dir/canon-config/pipeline.yaml"
  if [[ -L "$f" ]]; then die "$f: refusing a symlink"; fi
  [[ -e "$f" ]] || return 0
  [[ -f "$f" ]] || die "$f: not a regular file"
  [[ -r "$f" ]] || die "$f: not readable"
  size="$(wc -c < "$f" | tr -d ' ')"
  (( size <= MAX_BYTES )) || die "$f: over $MAX_BYTES bytes"
  clean="$(tr -d '\000' < "$f" | wc -c | tr -d ' ')"
  [[ "$clean" == "$size" ]] || die "$f: binary file (a NUL byte)"
  printf '%s\n' "$f"
}

# load_tiers — t-525d: the tier ids are the seed's presets (model-tiers.json), the default the one marked `default: true`; read once with
# builtins only (no process), and only when a tier is consulted: a read of canon's own default file needs no seed.
load_tiers() {
  [[ -z "$TIER_IDS" ]] || return 0
  [[ -r "$SEED_FILE" ]] || die "the tier list is unreadable: $SEED_FILE (run canon update)"
  local line on=0 id="" re_id='"id"[[:space:]]*:[[:space:]]*"([a-z][a-z0-9-]*)"' re_def='"default"[[:space:]]*:[[:space:]]*true'
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *'"presets"'* ]] && on=1
    (( on )) || continue
    if [[ "$line" =~ $re_id ]]; then id="${BASH_REMATCH[1]}"; TIER_IDS+="${TIER_IDS:+ }$id"; fi
    if [[ -z "$TIER_DEFAULT" && -n "$id" && "$line" =~ $re_def ]]; then TIER_DEFAULT="$id"; fi
  done < "$SEED_FILE"
  [[ -n "$TIER_IDS" && -n "$TIER_DEFAULT" ]] || die "no tier presets, or none marked default, in $SEED_FILE"
}
tier_valid() { [[ " $TIER_IDS " == *" $1 "* ]]; }

# user_tier — t-90c6: the person's Model tier as a pipeline tier, for a project the person has not changed: CANON_USER_TIER when it names
# a tier (the board and `sprint` set it, so a read starts no program), else the board binary's `user-tier` (only when its --help lists it),
# else the seed's default tier (what a new install and a new project start on).
user_tier() {
  local t="${CANON_USER_TIER:-}" b h
  load_tiers
  if tier_valid "$t"; then echo "$t"; return; fi
  # shellcheck source=platform-lib.sh
  source "$SCRIPT_DIR/platform-lib.sh"
  b="$(board_bin)"; h="$("$b" --help 2>/dev/null </dev/null)" || h=""
  case "$h" in *"user-tier"*) t="$("$b" user-tier "$SCRIPT_DIR/sprint-check-app/model-tiers.json" 2>/dev/null </dev/null)" || t="" ;; *) t="" ;; esac
  t="${t%%$'\n'*}"
  if tier_valid "$t"; then echo "$t"; else echo "$TIER_DEFAULT"; fi
}

run_resolve() {   # run_resolve <project dir or empty> <full flag or empty> [light] [id|nodes] [as-tier]: [light] prints the light check (on|off) instead; the fourth prints the tier (t-84b1); as-tier: the tier table of that tier, no project (t-90c6)
  local proj="" out rc=0 ut="${5:-}"
  [[ -f "$DEFAULT_FILE" ]] || die "canon's default pipeline is missing: $DEFAULT_FILE"
  if [[ -n "$1" || -n "$ut" ]]; then load_tiers; fi   # t-525d: a project file's `extends:` and a named tier are checked against the seed's ids
  if [[ -n "$1" ]]; then
    proj="$(project_file "$1")" || exit $?
    # t-90c6: a project with no file, or a file of `extends:` alone, has no switch of its own: it runs the person's Model tier
    if [[ -z "$proj" ]] || ! grep -Eqv '^[[:space:]]*(#.*)?$|^extends:' "$proj"; then ut="$(user_tier)"; fi
  fi
  out="$(PIPE_DEFAULT="$DEFAULT_FILE" PIPE_PROJECT="$proj" PIPE_FULL="$2" PIPE_LIGHT="${3:-}" PIPE_TIER="${4:-}" PIPE_USER_TIER="$ut" PIPE_TIERS="$TIER_IDS" awk "$PROG" </dev/null)" || rc=$?
  (( rc == 0 )) || exit "$rc"
  printf '%s\n' "$out"
}

cmd="${1:-}"; [[ $# -gt 0 ]] && shift
project=""; full=""
case "$cmd" in
  resolve|check)
    astier=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --project) [[ $# -ge 2 ]] || die "--project needs a folder"; project="$2"; shift 2 ;;
        --full) [[ "$cmd" == resolve ]] || die "--full is for resolve"; full=1; shift ;;
        --as) [[ "$cmd" == resolve ]] || die "--as is for resolve"; [[ $# -ge 2 ]] || die "--as needs a tier"; astier="$2"; shift 2 ;;   # t-1d4a: the Admin check list's table, no project
        *) die "unknown option $1" ;;
      esac
    done
    if [[ -n "$astier" ]]; then load_tiers; tier_valid "$astier" || die "--as: not a tier: $astier"; [[ -z "$project" ]] || die "--as takes no --project"; fi
    if [[ "$cmd" == resolve ]]; then run_resolve "$project" "$full" "" "" "$astier"
    else out="$(run_resolve "$project" "")" || exit $?; echo "pipeline: ok ($(printf '%s\n' "$out" | wc -l | tr -d ' ') nodes)"; fi ;;
  light)   # t-7a51: on | off, the project's light check (absent file or line: off)
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --project) [[ $# -ge 2 ]] || die "--project needs a folder"; project="$2"; shift 2 ;;
        *) die "unknown option $1" ;;
      esac
    done
    run_resolve "$project" "" light ;;
  tier)   # t-84b1: the project's tier id; --nodes: <id> <locked|tier|open> <on|off> per node
    nodes=""; astier=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --project) [[ $# -ge 2 ]] || die "--project needs a folder"; project="$2"; shift 2 ;;
        --as) [[ $# -ge 2 ]] || die "--as needs a tier"; astier="$2"; shift 2 ;;   # t-90c6: that tier's table, no project (the board's use-tier)
        --nodes) nodes=1; shift ;;
        *) die "unknown option $1" ;;
      esac
    done
    if [[ -n "$astier" ]]; then load_tiers; tier_valid "$astier" || die "--as: not a tier: $astier"; fi
    [[ -z "$astier" || -z "$project" ]] || die "--as takes no --project"
    run_resolve "$project" "" "" "$([[ -n "$nodes" ]] && echo nodes || echo id)" "$astier" ;;
  verifies)   # t-836a: <node><TAB><rule ids>, what canon checks when a node's step ends; the check's own owner is walk.NodeRules
    [[ $# -le 1 ]] || die "verifies takes at most one node id"
    [[ -f "$DEFAULT_FILE" ]] || die "canon's default pipeline is missing: $DEFAULT_FILE"
    PIPE_DEFAULT="$DEFAULT_FILE" PIPE_VERIFIES="${1:-*}" awk "$PROG" </dev/null ;;
  tiers)   # t-525d: the tier ids (one per line), or --default: the seed's default
    [[ $# -eq 0 || ( $# -eq 1 && "$1" == --default ) ]] || die "tiers takes at most --default"
    load_tiers
    if [[ $# -eq 1 ]]; then echo "$TIER_DEFAULT"; else printf '%s\n' $TIER_IDS; fi ;;
  ids)
    [[ $# -eq 0 ]] || die "ids takes no arguments"
    out="$(run_resolve "" "")" || exit $?
    printf '%s\n' "$out" | awk '{ print $2 }' ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
