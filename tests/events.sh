#!/usr/bin/env bash
# events (t-f182) — the event stream from every writer: tkt and sprint through `sprint-check event`, and the board's own
# routes, into $CANON_HOME/events/<UTC day>.jsonl. Protects tkt create/start/close, sprint start, the board's create and
# status routes (the events they leave, and that they behave the same when events cannot be written), and the shape every
# reader (t-0b89, t-4c09) depends on.
set -euo pipefail
export SPRINT_CHECK_NO_BROWSER=1   # the board starts here
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
unset COCKPIT_TICKET COCKPIT_SESSION   # t-5eb5: a run inside a Cockpit session must not add `session` to sprint.started
CANON_GATE_SCOPE_DIR="$(mktemp -d)/registry"; export CANON_GATE_SCOPE_DIR   # t-b7df: gate-snapshot pre registers a gate scope; keep it out of the shared /tmp
command -v python3 >/dev/null 2>&1 || fail "events: python3 is required (this test's JSON reader)"

W="$(mktemp -d)"; W="$(cd "$W" && pwd -P)"
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do [[ -n "$p" ]] && kill "$p" 2>/dev/null || true; done; chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
use_fresh_board "$W/bin"
# HOME too, not only CANON_HOME: a writer that ignored CANON_HOME (a mutant did, in the t-f182 sweep) would fall back to
# ~/.canon and write the user's own log. Set after the board is built (the Go build cache lives under HOME on macOS).
mkdir -p "$W/userhome"
export CANON_HOME="$W/home" HOME="$W/userhome" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset CANON_TICKETS_DIR   # a stamp from a clone exports it (the real project's .tickets); these projects use their own
EV="$CANON_HOME/events"
TKT="$ROOT/tools/tkt"; SPRINT="$ROOT/tools/sprint"
mkproj() { mkdir -p "$1/.tickets"; git -C "$1" init -q; git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init; }
# events [kind]: every event line, as "kind source ticket from>to" (from>to only for a status change)
events() {
  python3 - "$EV" "${1:-}" <<'PY'
import glob, json, os, sys
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for line in open(f):
        e = json.loads(line)
        if sys.argv[2] and e["kind"] != sys.argv[2]: continue
        d = e["data"]
        parts = [e["kind"], e["source"], d.get("ticket", "")]
        if e["kind"] == "ticket.status_changed": parts.append("%s>%s" % (d.get("from", ""), d.get("to", "")))
        print(" ".join(parts))
PY
}
shape() {   # shape <kind> <source>: the top-level keys and data keys of the last such event
  python3 - "$EV" "$1" "$2" <<'PY'
import glob, json, os, sys
last = None
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for line in open(f):
        e = json.loads(line)
        if e["kind"] == sys.argv[2] and e["source"] == sys.argv[3]: last = e
print(" ".join(sorted(last)), "|", " ".join(sorted(last["data"])), "|", last["schema"], len(last["id"]), last["project"])
PY
}

# 1. tkt: create, start, close — each change leaves its event, in order, with the project's real path
P="$W/proj"; mkproj "$P"
id="$(cd "$P" && "$TKT" create "First & <one>" -t bug -p 1)"
(cd "$P" && "$TKT" start "$id" >/dev/null && "$TKT" close "$id" --no-sprint >/dev/null)
assert_eq "ticket.created tkt $id
ticket.status_changed tkt $id open>in_progress
ticket.status_changed tkt $id in_progress>closed
ticket.closed tkt $id" "$(events)"
assert_eq "data host id kind project schema source ts | priority ticket title type | 1 16 $P" "$(shape ticket.created tkt)"
# t-c542: a shell tool's event names this machine too: the one writer (the board binary) adds the host
assert_eq "$(python3 -c 'import socket; print(socket.gethostname())')" "$(python3 - "$EV" <<'PY'
import glob, json, os, sys
print([json.loads(l) for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))) for l in open(f)][-1].get("host", ""))
PY
)"
# a no-op move (start on an in-progress ticket) is not a change: no event, from tkt as from the board
nop="$(cd "$P" && "$TKT" create "No-op")"; (cd "$P" && "$TKT" start "$nop" >/dev/null && "$TKT" start "$nop" >/dev/null)
assert_eq 1 "$(events ticket.status_changed | grep -c " $nop ")"

# 2. sprint start (with a title) and the events it causes
P2="$W/proj2"; mkproj "$P2"
(cd "$P2" && "$SPRINT" start "Sprint one" >/dev/null)
sid="$(cd "$P2" && "$TKT" list 2>/dev/null | awk 'NR==1{print $1}')"
assert_contains "$(events sprint.started)" "sprint.started sprint $sid"
assert_eq "data host id kind project schema source ts | base run_agent run_pipeline run_preset ticket | 1 16 $P2" "$(shape sprint.started sprint)"   # t-2a21: the run's agent, pipeline and preset
# t-5eb5: started in a Cockpit scratch session, sprint.started names the session (the tab's Continue as offer reads it); only a scratch
# COCKPIT_TICKET and a well-formed COCKPIT_SESSION count
sess_of() { python3 - "$EV" "$1" <<'PY'
import glob, json, os, sys
last = None
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for line in open(f):
        e = json.loads(line)
        if e["kind"] == "sprint.started" and e["data"].get("ticket") == sys.argv[2]: last = e
print(last["data"].get("session", "-") if last else "no-event")
PY
}
sstart() {   # <title> <env...>: a fresh project (one active sprint each), sprint start under that env; prints the id
  local p="$W/scr-$RANDOM" t; mkproj "$p"; t="$(cd "$p" && "$TKT" create "$1")"
  (cd "$p" && env "${@:2}" "$SPRINT" start "$t" >"$W/sstart.out" 2>&1) || cat "$W/sstart.out" >&2
  echo "$t"
}
t1="$(sstart "Scratch one" COCKPIT_TICKET=s-ab12 COCKPIT_SESSION=Ab_9-z)"
assert_eq "Ab_9-z" "$(sess_of "$t1")"
t2="$(sstart "Ticket tab" COCKPIT_TICKET=t-ab12 COCKPIT_SESSION=Ab_9-z)"
assert_eq "-" "$(sess_of "$t2")"
t3="$(sstart "No session" COCKPIT_TICKET=s-ab12)"
assert_eq "-" "$(sess_of "$t3")"
t4="$(sstart "Bad session" COCKPIT_TICKET=s-ab12 "COCKPIT_SESSION=a b")"
assert_eq "-" "$(sess_of "$t4")"

# 3. the board: + New and a status move, with the same shape as tkt's
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
SPRINT_CHECK_ROOT="$P" COCKPIT_STATE_DIR="$W/ck" COCKPIT_DAEMON_BIN=/usr/bin/false "$SPRINT_CHECK_BIN" "$port" >/dev/null 2>&1 &
PIDS+=("$!")
base="http://127.0.0.1:$port"
for _ in $(seq 1 100); do curl -s -o /dev/null "$base/api/git" && break; sleep 0.1; done
bid="$(curl -s -X POST -H 'Content-Type: application/json' -d '{"title":"From the board","type":"task","priority":2}' "$base/api/tickets" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"status":"in_progress"}' "$base/api/ticket/$bid/status"
assert_contains "$(events)" "ticket.created board $bid"
assert_contains "$(events)" "ticket.status_changed board $bid open>in_progress"
t_shape="$(shape ticket.created tkt)"; b_shape="$(shape ticket.created board)"
assert_eq "${t_shape%%|*|*}" "${b_shape%%|*|*}"   # parity: same top-level keys
assert_eq "$(cut -d'|' -f2 <<<"$t_shape")" "$(cut -d'|' -f2 <<<"$b_shape")"   # and the same data keys
[[ "$(shape ticket.status_changed board | cut -d'|' -f2)" == "$(shape ticket.status_changed tkt | cut -d'|' -f2)" ]] || fail "status_changed differs between tkt and the board"

# 3b. the board closes (status_changed and closed), keeps a title on one line, and a worktree-bound ticket's move
# (written into the worktree's copy) is recorded too, with the main project as `project`
curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"status":"closed"}' "$base/api/ticket/$bid/status"
assert_contains "$(event_line ticket.status_changed "$bid")" '"from":"in_progress","ticket":"'"$bid"'","to":"closed"'
assert_contains "$(event_line ticket.closed "$bid")" '"source":"board"'
nid="$(curl -s -X POST -H 'Content-Type: application/json' -d '{"title":"two\nlines","type":"task","priority":2}' "$base/api/tickets" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
assert_contains "$(event_line ticket.created "$nid")" '"title":"two lines"'
wid="$(cd "$P" && "$TKT" create "Bound one")"
git -C "$P" add -A && git -C "$P" -c user.email=t@t -c user.name=t commit -qm bound
git -C "$P" worktree add -q -b "sprint/$wid" "$W/wt-$wid"
echo "$W/wt-$wid" > "$P/.tickets/$wid/.cockpit-cwd"
curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"status":"in_progress"}' "$base/api/ticket/$wid/status"
grep -q '^status: in_progress' "$W/wt-$wid/.tickets/$wid/ticket.md" || fail "setup: the bound move did not land in the worktree"
assert_contains "$(event_line ticket.status_changed "$wid")" '"from":"open","ticket":"'"$wid"'","to":"in_progress"'
assert_contains "$(event_line ticket.status_changed "$wid")" "\"project\":\"$P\""

# 3c. from a subfolder, tkt and sprint still name the project's root
mkdir -p "$P2/src/deep"
sub="$(cd "$P2/src/deep" && "$TKT" create "From a subfolder")"
(cd "$P2/src/deep" && "$TKT" start "$sub" >/dev/null && "$TKT" close "$sub" --no-sprint >/dev/null)
for k in ticket.created ticket.status_changed ticket.closed; do assert_contains "$(event_line "$k" "$sub")" "\"project\":\"$P2\""; done
P3="$W/proj3"; mkproj "$P3"; mkdir -p "$P3/src"
(cd "$P3/src" && "$SPRINT" start "Deep sprint" >/dev/null)
s3="$(cd "$P3" && "$TKT" list 2>/dev/null | awk 'NR==1{print $1}')"
assert_contains "$(event_line sprint.started "$s3")" "\"project\":\"$P3\""

# 4. a 60 KB description stays out of the event
big="$(head -c 60000 /dev/zero | tr '\0' d)"
id60="$(cd "$P" && "$TKT" create "Big one" -d "$big")"
line="$(grep -h "\"$id60\"" "$EV"/*.jsonl | grep '"ticket.created"')"
(( ${#line} < 2048 )) || fail "a 60 KB description made a ${#line}-byte event"
[[ "$line" != *ddddd* ]] || fail "the description leaked into the event"

# 5. observer-only: an unwritable events folder, no board, or an older board — same exit code, output and ticket file
snap() { (cd "$1" && "$TKT" create "Same $2" -p 3 | sed 's/t-[a-z0-9]*/ID/'; echo "rc=$?"); }
want="$(snap "$P" a)"
# Unusable for everyone, root included: CANON_HOME under a regular file, so every write fails "not a directory".
: > "$W/not-a-dir"
assert_eq "$want" "$(CANON_HOME="$W/not-a-dir/home" snap "$P" b)"
(cd "$P" && CANON_HOME="$W/not-a-dir/home" "$TKT" start "$id60" >/dev/null && CANON_HOME="$W/not-a-dir/home" "$TKT" close "$id60" --no-sprint >/dev/null) \
  || fail "tkt start/close failed with an unusable events folder"
# sprint start, and the board's create and status routes, behave the same with an unusable events folder
P4="$W/proj4"; mkproj "$P4"; P5="$W/proj5"; mkproj "$P5"
o_ok="$(cd "$P4" && "$SPRINT" start "Observer sprint" 2>&1 | sed 's/t-[a-z0-9]\{4\}/ID/g; s#'"$P4"'#ROOT#g')"
o_bad="$(cd "$P5" && CANON_HOME="$W/not-a-dir/home" "$SPRINT" start "Observer sprint" 2>&1 | sed 's/t-[a-z0-9]\{4\}/ID/g; s#'"$P5"'#ROOT#g')"
assert_eq "$o_ok" "$o_bad"
port2="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
SPRINT_CHECK_ROOT="$P5" CANON_HOME="$W/not-a-dir/home" COCKPIT_STATE_DIR="$W/ck2" COCKPIT_DAEMON_BIN=/usr/bin/false "$SPRINT_CHECK_BIN" "$port2" >/dev/null 2>&1 &
PIDS+=("$!")
base2="http://127.0.0.1:$port2"
for _ in $(seq 1 100); do curl -s -o /dev/null "$base2/api/git" && break; sleep 0.1; done
oid="$(curl -s -X POST -H 'Content-Type: application/json' -d '{"title":"Board without events","type":"task","priority":2}' "$base2/api/tickets" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
[[ -f "$P5/.tickets/$oid/ticket.md" ]] || fail "the board did not create a ticket with an unusable events folder"
assert_eq True "$(curl -s -X POST -H 'Content-Type: application/json' -d '{"status":"in_progress"}' "$base2/api/ticket/$oid/status" | python3 -c 'import json,sys; print(json.load(sys.stdin)["ok"])')"
grep -q '^status: in_progress' "$P5/.tickets/$oid/ticket.md" || fail "the board's status move did not land with an unusable events folder"


if [[ "$(id -u)" != 0 ]]; then
  chmod 400 "$EV"/*.jsonl; chmod 500 "$EV"
  assert_eq "$want" "$(snap "$P" e)"
  chmod 700 "$EV"; chmod 600 "$EV"/*.jsonl
fi
assert_eq "$want" "$(SPRINT_CHECK_BIN="$W/no-board" snap "$P" c)"
printf '#!/bin/sh\n[ "$1" = --help ] && { echo "sprint-check-win (headless-json only)"; exit 0; }\nsleep 20\n' > "$W/old-board"; chmod +x "$W/old-board"
start=$SECONDS; assert_eq "$want" "$(SPRINT_CHECK_BIN="$W/old-board" snap "$P" d)"
(( SECONDS - start < 10 )) || fail "an older board without \`event\` held tkt up"
[[ "$(grep -l 'Same b' "$P"/.tickets/*/ticket.md | wc -l | tr -d ' ')" == 1 ]] || fail "the ticket was not written with an unusable events folder"
for f in "$EV"/*.jsonl; do ! grep -q 'Same b\|Same c\|Same d\|Same e' "$f" || fail "an event was written although it could not or should not be"; done
[[ -f "$W/not-a-dir" && ! -s "$W/not-a-dir" ]] || fail "the file standing in for CANON_HOME was written to"
# a bad call to the writer is refused, noted, and still exits 0 with no output: an unknown kind, no kind, a bare word,
# a dangling --project
n0="$(cat "$EV"/*.jsonl | wc -l | tr -d ' ')"
for args in "ticket.deleted --source tkt --project $P ticket=t-x" "" "ticket.closed --source tkt --project $P t-bare" "ticket.closed --source tkt ticket=t-y --project"; do
  # shellcheck disable=SC2086
  out="$("$SPRINT_CHECK_BIN" event $args)"; rc=$?
  assert_eq "0:" "$rc:$out"
done
assert_eq "$n0" "$(cat "$EV"/*.jsonl | wc -l | tr -d ' ')"
errs="$(cat "$EV/emit-errors.log")"
assert_contains "$errs" 'unknown event kind "ticket.deleted"'; assert_contains "$errs" 'unknown event kind ""'
assert_contains "$errs" 'has no field "t-bare"'; assert_contains "$errs" 'has no field "--project"'

# 6. 16 writer processes at once: whole lines, none lost
CH="$W/conc"; writers=(); for w in $(seq 1 16); do
  ( for _ in $(seq 1 50); do CANON_HOME="$CH" "$SPRINT_CHECK_BIN" event ticket.created --source tkt --project "$P" "ticket=t-w$w" "title=$(head -c 190 /dev/zero | tr '\0' t)"; done ) &
  writers+=("$!")
done; wait "${writers[@]}"   # not a bare wait: the board from step 3 is a background job too
assert_eq 800 "$(EV="$CH/events"; cat "$EV"/*.jsonl | python3 -c 'import json,sys; print(sum(1 for l in sys.stdin if json.loads(l)))')"

# 7. across midnight: each event in its UTC day's file
MH="$W/mid"
for ts in 2026-10-19T23:59:59.500Z 2026-10-20T00:00:00.500Z; do CANON_HOME="$MH" CANON_EVENTS_CLOCK="$ts" "$SPRINT_CHECK_BIN" event ticket.closed --source tkt --project "$P" ticket=t-mid; done
assert_eq "2026-10-19.jsonl 2026-10-20.jsonl" "$(cd "$MH/events" && printf '%s ' *.jsonl | sed 's/ $//')"

# 8. close gates (t-8854): gate.started from `gate-snapshot.sh pre --role`, gate.finished from subagent-log.sh with the report's
# verdict, gate.rejected from the check commands; and each tool behaves the same with an unusable events folder
G="$W/gates"; mkproj "$G"; gid="$(cd "$G" && "$TKT" create "Gated")"; gt="$G/.tickets/$gid"
printf '# A\n\n- [x] c\n' > "$gt/acceptance.md"; printf '# P\n' > "$gt/plan.md"; sed -i.bak 's/^eval_fail_count: 0$/eval_fail_count: 2/' "$gt/ticket.md"; rm -f "$gt/ticket.md.bak"
git -C "$G" add -A; git -C "$G" -c user.email=t@t -c user.name=t commit -qm gated
# t-40a9: this ticket is not close-ready, so a reviewer pre is refused (gate-prompt --check) and writes nothing; the spec check has no
# readiness rule, so it carries the event's fields here. Protects the rail card: a refused gate never reads as started (Windows VM, t-sho6).
rc=0; out="$(cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role reviewer 2>&1)" || rc=$?
assert_eq 1 "$rc"; assert_contains "$out" "gate-prompt: the advisory reviewer must not run yet"; assert_contains "$out" "gate-snapshot: pre refused"
assert_eq "" "$(cat "$EV"/*.jsonl 2>/dev/null | grep '"kind":"gate.started"' || true)"
[[ ! -e "$gt/gate-snapshot.txt" && ! -e "$gt/gate-snapshot.txt.scope" ]] || fail "t-40a9: a refused pre wrote its snapshot or scope file"
(cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role speccheck >/dev/null)
docs="$(cat "$gt/acceptance.md" "$gt/plan.md" | shasum -a 256 | cut -c1-12)"
assert_contains "$(event_line gate.started "$gid")" '"data":{"attempt":"3","docs":"'"$docs"'","model":"sonnet","role":"speccheck","ticket":"'"$gid"'"}'
assert_contains "$(event_line gate.started "$gid")" '"source":"gate-snapshot"'
rc=0; (cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role judge >/dev/null 2>&1) || rc=$?
assert_eq 2 "$rc"
printf '# Review\n\n## Verdict\n\nNO\n' > "$gt/review-notes.md"
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id reviewer-x --agent-type reviewer --ticket "$gid" --tokens 1200 --minutes 2.5 --model claude-sonnet-5-5 >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"data":{"minutes":"2.5","model":"claude-sonnet-5-5","role":"reviewer","ticket":"'"$gid"'","tokens":"1200","verdict":"NO"}'
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id 123-4 --agent-type evaluator --ticket "$gid" >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"verdict":"unknown"'   # no eval-report.md yet
printf 'evaluator-run-id: 1-2\n\npartial: half done\n' > "$gt/eval-report.md"
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id 123-5 --agent-type evaluator --ticket "$gid" --outcome fail >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"role":"evaluator","ticket":"'"$gid"'","verdict":"partial"'   # t-e371: an empty field is left out
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id plain --agent-type general-purpose --ticket "$gid" >/dev/null)
[[ "$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.finished"')" == 3 ]] || fail "a non-gate subagent run made a gate.finished event"
# t-7c89: a second log call for the same agent id (the totals arrive late) replaces that run's row and writes no second gate.finished.
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id reviewer-x --agent-type reviewer --ticket "$gid" --tokens 1500 --minutes 3 >/dev/null)
[[ "$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.finished"')" == 3 ]] || fail "a repeated agent id made a second gate.finished event"
assert_eq 1 "$(grep -c '"agent_id":"reviewer-x"' "$G/.claude/subagent-runs.jsonl")"
[[ "$(grep '"agent_id":"reviewer-x"' "$G/.claude/subagent-runs.jsonl" | grep -c '"tokens":1500')" == 1 ]] || fail "the later row's numbers did not win"
# t-9b13: the spec check at sprint start is a gate too: gate.started with role speccheck, gate.finished with spec-review.md's READY or GAPS.
(cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role speccheck >/dev/null)
assert_contains "$(event_line gate.started "$gid")" '"role":"speccheck"'
printf '# Spec check: x\n\n## Verdict\nGAPS — criterion 2 has no Test Plan line\n' > "$gt/spec-review.md"
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id spec-x --agent-type speccheck --ticket "$gid" --tokens 900 --minutes 1 --model claude-sonnet-5 >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"role":"speccheck","ticket":"'"$gid"'","tokens":"900","verdict":"GAPS"'
# t-864c: the second evaluator is a gate role too (platform-lib.sh GATE_ROLES): its verdict is eval-report-2.md's line, never eval-report.md's
n0="$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.started"')"   # t-40a9: not close-ready, so the second evaluator is refused, nothing written
rc=0; (cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role evaluator2 >/dev/null 2>&1) || rc=$?
assert_eq 1 "$rc"; assert_eq "$n0" "$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.started"')"
printf 'evaluator-run-id: 1-9\n\nfail: criterion 2 has no test\n' > "$gt/eval-report-2.md"
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id 123-9 --agent-type evaluator2 --ticket "$gid" --tokens 800 --minutes 1 >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"role":"evaluator2","ticket":"'"$gid"'","tokens":"800","verdict":"fail"'   # eval-report.md says partial
# t-7c89: the only row for an agent id is replaced too (grep -v finds no other line), and still no second gate.finished.
SG="$(mktemp -d)"; git -C "$SG" init -q; (cd "$SG" && "$ROOT/tools/subagent-log.sh" --agent-id solo --agent-type general-purpose >/dev/null 2>&1 && "$ROOT/tools/subagent-log.sh" --agent-id solo --agent-type general-purpose --tokens 900 --minutes 1 >/dev/null 2>&1)
assert_eq 1 "$(wc -l < "$SG/.claude/subagent-runs.jsonl" | tr -d ' ')"
grep -q '"tokens":900' "$SG/.claude/subagent-runs.jsonl" || fail "the lone row was not replaced by the later one"
rm -rf "$SG"
# t-7c89: CANON_EVENT_ACTOR=system puts actor:system on an event canon records itself.
# t-9588: each of the four kinds gets its commit id from a canon-go that takes it, and none from an older one or for a short id
idf() { (source "$ROOT/tools/platform-lib.sh"; event_id_field "$@"); }
full="$(printf 'd4%.0s' {1..20})"; ob="$(mktemp -d)"; old="$(old_schema_board "$ob")"
for pair in "sprint.completed head" "gate.finding head" "github.merged sha" "branch.merged sha"; do
  read -r kind field <<< "$pair"
  assert_eq "$field=$full" "$(idf "$kind" "$field" "$full")"
  assert_eq "" "$(SPRINT_CHECK_BIN="$old" idf "$kind" "$field" "$full")"
  assert_eq "" "$(idf "$kind" "$field" "${full:0:7}")"
done
rm -rf "$ob"

(source "$ROOT/tools/platform-lib.sh"; CANON_EVENT_ACTOR=system canon_event github.merged tkt "$G" "ticket=$gid" pr=7)
assert_contains "$(event_line github.merged "$gid")" '"actor":"system"'
# t-7c89: canon_event passes --actor only when the board advertises it and CANON_EVENT_ACTOR is set; a failing board never fails it.
FB="$(mktemp -d)"
printf '#!/bin/sh\n[ "$1" = --help ] && { echo "  event <kind> --project <dir> [--actor user|agent|system] key=value..."; exit 0; }\necho "$*" >> "%s/args"\nexit 1\n' "$FB" > "$FB/with"
printf '#!/bin/sh\n[ "$1" = --help ] && { echo "  event <kind> --project <dir> key=value..."; exit 0; }\necho "$*" >> "%s/args"\n' "$FB" > "$FB/without"
chmod +x "$FB/with" "$FB/without"
actors() { ( source "$ROOT/tools/platform-lib.sh"
  rc=0; board_bin() { echo "$FB/$FBIN"; }
  CANON_EVENT_ACTOR=system canon_event k1 src "$FB" a=1 || rc=1
  CANON_EVENT_ACTOR='' canon_event k2 src "$FB" a=2 || rc=1
  unset CANON_EVENT_ACTOR; canon_event k3 src "$FB" a=3 || rc=1
  echo "rc=$rc" >> "$FB/args" ); }
: > "$FB/args"; FBIN=with actors; a="$(cat "$FB/args")"
assert_contains "$a" "event k1 --source src --project"; assert_contains "$a" "--actor system a=1"
[[ "$(grep '^event k2' "$FB/args")" != *--actor* && "$(grep '^event k3' "$FB/args")" != *--actor* ]] || fail "an unset or empty CANON_EVENT_ACTOR passed --actor (or kept the previous call's): $a"
assert_contains "$a" "rc=0"   # the board exits 1 and canon_event still returns 0
: > "$FB/args"; FBIN=without actors >/dev/null; [[ "$(cat "$FB/args")" != *--actor* ]] || fail "--actor went to a board that does not list it: $(cat "$FB/args")"
rm -rf "$FB"
# the replace leaves another agent's row alone (the grep -v pattern is the agent id, not empty)
grep -q '"agent_id":"plain"' "$G/.claude/subagent-runs.jsonl" || fail "replacing a row removed another agent's row"
# t-ff14, t-87bd: an evaluator's gate.finished names the agent type of the harness transcript `sprint gate-done` passes (--transcript; a
# fallback shows as general-purpose), and leaves the field out when none is passed (the old run-id search is gone).
FX="$(mktemp -d)"; mkdir -p "$FX/projects/-p/s1/subagents"
printf '{"agentType": "general-purpose"}\n' > "$FX/projects/-p/s1/subagents/agent-a1.meta.json"
printf 'evaluator-run-id: 777-1\n' > "$FX/projects/-p/s1/subagents/agent-a1.jsonl"
(cd "$G" && "$ROOT/tools/subagent-log.sh" --agent-id 777-1 --agent-type evaluator --transcript "$FX/projects/-p/s1/subagents/agent-a1.jsonl" --ticket "$gid" >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"agent":"general-purpose"'
printf '{"agentType": "general-purpose"}\n' > "$FX/projects/-p/s1/subagents/agent-a2.meta.json"
printf 'evaluator-run-id: 777-2\n' > "$FX/projects/-p/s1/subagents/agent-a2.jsonl"   # a transcript holds this run-id, but no caller passed it
(cd "$G" && CLAUDECODE=1 CLAUDE_CONFIG_DIR="$FX" "$ROOT/tools/subagent-log.sh" --agent-id 777-2 --agent-type evaluator --ticket "$gid" >/dev/null)
[[ "$(event_line gate.finished "$gid")" != *'"agent"'* ]] || fail "gate.finished named an agent with no transcript behind it"
rm -rf "$FX"
# t-ff14: the two new fields are cut at their limits (agent 32, gate_agents 8), never copied whole
long="$(head -c 40 /dev/zero | tr '\0' a)"
CANON_HOME="$W/cap" "$SPRINT_CHECK_BIN" event gate.finished --source sprint --project "$P" "ticket=t-cap" "agent=$long"
CANON_HOME="$W/cap" "$SPRINT_CHECK_BIN" event sprint.started --source sprint --project "$P" "ticket=t-cap" "gate_agents=$long"
assert_contains "$(cat "$W/cap"/events/*.jsonl)" "\"agent\":\"$(printf %.32s "$long")\""
assert_contains "$(cat "$W/cap"/events/*.jsonl)" "\"gate_agents\":\"$(printf %.8s "$long")\""
[[ "$(cat "$W/cap"/events/*.jsonl)" != *"$(printf %.33s "$long")"* ]] || fail "an event field was copied past its limit"
(cd "$G" && "$SPRINT" check-review-notes "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" '"reason":"review_shape","role":"reviewer"'
mkdir -p "$gt/evidence"; printf 'not a stamped log\n' > "$gt/evidence/x.log"
(cd "$G" && "$SPRINT" check-evidence "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" '"reason":"stale_evidence","role":"evaluator"'
assert_contains "$(event_line gate.rejected "$gid")" '"check":"x","log_kind":"unstamped"'   # t-ca5c: the log and its kind
# t-ca5c: a canon-go that does not take log_kind still gets the event, without it
printf '#!/usr/bin/env bash\nif [[ "${1:-} ${2:-}" == "api schema" ]]; then "%s" "$@" | grep -v log_kind; else exec "%s" "$@"; fi\n' "$SPRINT_CHECK_BIN" "$SPRINT_CHECK_BIN" > "$W/old-go"; chmod +x "$W/old-go"
n0="$(grep -c gate.rejected <<< "$(cat "$CANON_HOME"/events/*.jsonl)")"
(cd "$G" && SPRINT_CHECK_BIN="$W/old-go" "$SPRINT" check-evidence "$gid" >/dev/null 2>&1) || true
assert_eq "$((n0 + 1))" "$(grep -c gate.rejected <<< "$(cat "$CANON_HOME"/events/*.jsonl)")"
assert_contains "$(event_line gate.rejected "$gid")" '"check":"x"'; [[ "$(event_line gate.rejected "$gid")" != *log_kind* ]] || fail "t-ca5c: an older canon-go was sent log_kind"
[[ "$("$SPRINT_CHECK_BIN" api schema | sed -n '/"gate.rejected"/,/]/p')" == *'"name": "log_kind"'* ]] || fail "t-ca5c: api schema lists no log_kind field on gate.rejected"
# t-0517: a fresh red pre-gate or suite log among the refused ones makes the one event check_red, naming that log (the first such);
# protects the activity log's readers (gate-insights, close-hint) and the schema the board serves (canon-go api schema)
printf 'HEAD %s 2026-11-22T00:00:00Z\n$ scripts/test.sh\nexit 1\n' "$(git -C "$G" rev-parse HEAD)" > "$gt/evidence/test-sh.log"
(cd "$G" && "$SPRINT" check-evidence "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" '"check":"test-sh","reason":"check_red","role":"evaluator"'
rm "$gt/evidence/test-sh.log"
[[ "$("$SPRINT_CHECK_BIN" api schema | sed -n '/"gate.rejected"/,/]/p')" == *'"name": "check"'* ]] || fail "t-0517: api schema lists no check field on gate.rejected"
# run from a subfolder, each gate tool still names the project root; a snapshot outside any ticket emits nothing; a verdict
# that is not one of the known words reads unknown; a non-numeric eval_fail_count counts as 0
mkdir -p "$G/src/deep"
(cd "$G/src/deep" && "$ROOT/tools/gate-snapshot.sh" pre "../../.tickets/$gid/gate-snapshot.txt" --role speccheck >/dev/null)
assert_contains "$(event_line gate.started "$gid")" "\"project\":\"$G\""
printf '# Review\n\n## Verdict\n\nMaybe\n' > "$gt/review-notes.md"
(cd "$G/src/deep" && "$ROOT/tools/subagent-log.sh" --agent-id reviewer-y --agent-type reviewer --ticket "$gid" >/dev/null)
assert_contains "$(event_line gate.finished "$gid")" '"verdict":"unknown"'; assert_contains "$(event_line gate.finished "$gid")" "\"project\":\"$G\""
(cd "$G/src/deep" && "$SPRINT" check-review-notes "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" "\"project\":\"$G\""
(cd "$G/src/deep" && "$SPRINT" check-evidence "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" '"reason":"stale_evidence"'; assert_contains "$(event_line gate.rejected "$gid")" "\"project\":\"$G\""
printf 'HEAD %s 2026-11-22T00:00:00Z\n$ scripts/test.sh\nexit 1\n' "$(git -C "$G" rev-parse HEAD)" > "$gt/evidence/test-sh.log"   # t-0517: check_red too
(cd "$G/src/deep" && "$SPRINT" check-evidence "$gid" >/dev/null 2>&1) || true
assert_contains "$(event_line gate.rejected "$gid")" '"reason":"check_red"'; assert_contains "$(event_line gate.rejected "$gid")" "\"project\":\"$G\""
rm "$gt/evidence/test-sh.log"
n0="$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.started"')"
(cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre "$W/loose-snapshot.txt" --role reviewer >/dev/null)
assert_eq "$n0" "$(cat "$EV"/*.jsonl | grep -c '"kind":"gate.started"')"
sed -i.bak 's/^eval_fail_count: 2$/eval_fail_count: lots/' "$gt/ticket.md"; rm -f "$gt/ticket.md.bak"
(cd "$G" && "$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role speccheck >/dev/null)
assert_contains "$(event_line gate.started "$gid")" '"attempt":"1"'
for tool in pre log review evidence; do
  case $tool in
    pre) cmd=("$ROOT/tools/gate-snapshot.sh" pre ".tickets/$gid/gate-snapshot.txt" --role evaluator) ;;
    log) cmd=("$ROOT/tools/subagent-log.sh" --agent-id 9-9 --agent-type evaluator --ticket "$gid") ;;
    review) cmd=("$SPRINT" check-review-notes "$gid") ;;
    evidence) cmd=("$SPRINT" check-evidence "$gid") ;;
  esac
  a_rc=0; a="$(cd "$G" && "${cmd[@]}" 2>&1)" || a_rc=$?
  b_rc=0; b="$(cd "$G" && CANON_HOME="$W/not-a-dir/home" "${cmd[@]}" 2>&1)" || b_rc=$?
  assert_eq "$a_rc:$(sed 's/[0-9a-f]\{40\}/H/g' <<<"$a")" "$b_rc:$(sed 's/[0-9a-f]\{40\}/H/g' <<<"$b")"
done

# 9. t-9113: the two facts a sealed day cannot be backfilled with. The reviewer's gate.finished carries act_on (the Act On items; `none` is 0;
# absent without such a line), and every written evidence stamp is an evidence.stamped event, whatever the command's exit; a refusal writes none.
A="$W/act"; mkproj "$A"; aid="$(cd "$A" && "$TKT" create "Acted")"; at="$A/.tickets/$aid"
printf '# Review\n\n## Triage\n\nAct On: a.go:1 — x\nAct On: b.go:2 — y\nConsider: none\n\n## Verdict\n\nNO\n' > "$at/review-notes.md"
(cd "$A" && "$ROOT/tools/subagent-log.sh" --agent-id act-1 --agent-type reviewer --ticket "$aid" >/dev/null)
assert_contains "$(event_line gate.finished "$aid")" '"act_on":"2"'
printf 'evaluator-run-id: 1-3\n\npass: ok\n' > "$at/eval-report.md"
(cd "$A" && "$ROOT/tools/subagent-log.sh" --agent-id act-4 --agent-type evaluator --ticket "$aid" >/dev/null)
[[ "$(event_line gate.finished "$aid")" != *act_on* ]] || fail "an evaluator run recorded act_on (review-notes.md with Act On items sits beside it)"
printf '# Review\n\n## Triage\n\nAct On: none\n\n## Verdict\n\nYES\n' > "$at/review-notes.md"
(cd "$A" && "$ROOT/tools/subagent-log.sh" --agent-id act-2 --agent-type reviewer --ticket "$aid" >/dev/null)
assert_contains "$(event_line gate.finished "$aid")" '"act_on":"0"'
printf '# Review\n\n## Verdict\n\nYES\n' > "$at/review-notes.md"   # no Act On line at all: not recorded, not 0
(cd "$A" && "$ROOT/tools/subagent-log.sh" --agent-id act-3 --agent-type reviewer --ticket "$aid" >/dev/null)
[[ "$(event_line gate.finished "$aid")" != *act_on* ]] || fail "a review with no Act On line recorded act_on"
git -C "$A" add -A; git -C "$A" -c user.email=t@t -c user.name=t commit -qm acted
rc=0; (cd "$A" && "$ROOT/tools/evidence.sh" stamp "$aid" suite -- bash -c 'exit 0' >/dev/null 2>&1) || rc=$?; assert_eq 0 "$rc"
grep -qE '"data":\{"exit":"0","name":"suite","seconds":"[0-9]+","ticket":"'"$aid"'"\}' <<< "$(event_line evidence.stamped "$aid")" || fail "the suite stamp's event lacks exit 0, the suite name and its ticket: $(event_line evidence.stamped "$aid")"   # seconds: any whole number (a stamp can take 1 s under load)
assert_contains "$(event_line evidence.stamped "$aid")" '"source":"evidence"'
rc=0; (cd "$A" && "$ROOT/tools/evidence.sh" stamp "$aid" suite -- bash -c 'exit 7' >/dev/null 2>&1) || rc=$?; assert_eq 7 "$rc"
assert_contains "$(event_line evidence.stamped "$aid")" '"exit":"7"'
assert_eq 2 "$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')"
echo dirty >> "$A/.gitignore"; git -C "$A" add .gitignore; rc=0; (cd "$A" && "$ROOT/tools/evidence.sh" stamp "$aid" suite -- true >/dev/null 2>&1) || rc=$?
assert_eq 125 "$rc"   # a dirty tracked tree refuses: nothing ran, no event
assert_eq 2 "$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')"
assert_contains "$(event_line evidence.stamped "$aid")" "\"project\":\"$A\""   # in the project: the project (unchanged)
# t-e1c5: the close's full-suite stamp runs in a plain clone with CANON_TICKETS_DIR=<project>/.tickets; its event names the project, not
# the clone, or the card's events read (scoped to the board's project) drops it and the test-stamp row never ends (Windows VM t-sho6).
git -C "$A" checkout -q -- .gitignore; git -C "$A" reset -q
git clone -q "$A" "$W/act-clone"
rc=0; (cd "$W/act-clone" && CANON_TICKETS_DIR="$A/.tickets" "$ROOT/tools/evidence.sh" stamp "$aid" test-sh -- true >/dev/null 2>&1) || rc=$?; assert_eq 0 "$rc"
assert_eq 3 "$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')"
assert_contains "$(event_line evidence.stamped "$aid")" '"name":"test-sh"'
assert_contains "$(event_line evidence.stamped "$aid")" "\"project\":\"$A\""
[[ "$(cat "$EV"/*.jsonl)" != *"$W/act-clone"* ]] || fail "t-e1c5: a clone stamp's event named the clone"
[[ -f "$A/.tickets/$aid/evidence/test-sh.log" ]] || fail "t-e1c5: the clone stamp's log is not in the project's ticket folder"
# t-e398: a test-sh stamp that reuses the pre-commit hook's run of the same content is still one evidence.stamped, marked reused=1 with
# seconds=0: the card's test-stamp row and the close-time metric (reused runs per close) read it.
atree="$(git -C "$A" rev-parse 'HEAD^{tree}')"; atmp="$(git -C "$A" -c user.email=t@t -c user.name=t commit-tree "$atree" -p HEAD -m tmp)"; mkdir -p "$A/.git/canon/full-suite"
printf 'HEAD %s 2026-12-01T00:00:00Z\n$ scripts/test.sh\n# on x\nok\nexit 0\n' "$atmp" > "$A/.git/canon/full-suite/$atree.log"
rc=0; (cd "$A" && "$ROOT/tools/evidence.sh" stamp "$aid" test-sh -- scripts/test.sh >/dev/null 2>&1) || rc=$?; assert_eq 0 "$rc"
assert_contains "$(event_line evidence.stamped "$aid")" '"data":{"exit":"0","heavy":"suite","name":"test-sh","reused":"1","seconds":"0","ticket":"'"$aid"'"}'
assert_eq 4 "$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')"

# 9. t-985c: the Sprint progress card's close.started (the first `sprint pre-gate-check` of a sprint only: a re-run must not move the
# card back from a later gate) and manual_qa.recorded (fail if any step failed). Protects the close's first step and the person's QA record.
C="$W/close"; mkproj "$C"; cid="$(cd "$C" && "$TKT" create "Closing")"
git -C "$C" add -A; git -C "$C" -c user.email=t@t -c user.name=t commit -qm closing
"$SPRINT_CHECK_BIN" event sprint.started --source sprint --project "$C" "ticket=$cid" </dev/null >/dev/null
(cd "$C" && "$ROOT/tools/pre-gate-check.sh" "$cid" >/dev/null 2>&1) || true
assert_contains "$(event_line close.started "$cid")" '"data":{"ticket":"'"$cid"'"}'
assert_contains "$(event_line close.started "$cid")" "\"project\":\"$(cd "$C" && pwd -P)\""
(cd "$C" && "$ROOT/tools/pre-gate-check.sh" "$cid" >/dev/null 2>&1) || true
assert_eq 1 "$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"close.started"' | grep -cF "\"ticket\":\"$cid\"")"   # a re-run records nothing
"$SPRINT_CHECK_BIN" event sprint.started --source sprint --project "$C" "ticket=$cid" </dev/null >/dev/null   # a new sprint of the same ticket
(cd "$C" && "$ROOT/tools/pre-gate-check.sh" "$cid" >/dev/null 2>&1) || true
assert_eq 2 "$(cat "$CANON_HOME"/events/*.jsonl | grep -F '"kind":"close.started"' | grep -cF "\"ticket\":\"$cid\"")"   # its first close counts again
# 9b. t-3e06: `sprint pre-gate-check` names the Close model when its run recorded the sprint's first close.started (the Cockpit then
# switches the session at the turn end), and prints nothing on a re-run, under pi, or with no Close pick. Protects the close's switch.
pgc() { local rc=0; out="$(cd "$C" && env "$@" "$SPRINT" pre-gate-check "$cid" 2>&1)" || rc=$?; }
newsprint() { "$SPRINT_CHECK_BIN" event sprint.started --source sprint --project "$C" "ticket=$cid" </dev/null >/dev/null; }
printf '# Plan\n\n## Sign-off\nTier: normal | Close model: opus\n\n## Approach\nx\n' > "$C/.tickets/$cid/plan.md"
newsprint; pgc COCKPIT_TICKET="$cid" COCKPIT_AGENT=claude
assert_contains "$out" "This session switches to the Close model (opus, from the ticket's Close model line) when this turn ends: end your turn now."
pgc COCKPIT_TICKET="$cid" COCKPIT_AGENT=claude
[[ "$out" != *"Close model"* ]] || fail "a re-run of pre-gate-check named the Close model again: $out"
newsprint; pgc COCKPIT_TICKET= COCKPIT_AGENT=claude
assert_contains "$out" "Close model (the ticket's Close model line): opus: switch with /model opus"
newsprint; pgc COCKPIT_TICKET= COCKPIT_AGENT=pi
[[ "$out" != *"Close model"* ]] || fail "pre-gate-check named a Close model outside the Cockpit under pi: $out"
printf '# Plan\n\n## Sign-off\nTier: normal\n\n## Approach\nx\n' > "$C/.tickets/$cid/plan.md"
newsprint; pgc COCKPIT_TICKET="$cid" COCKPIT_AGENT=claude
# t-d48e: the seed's Build and Close are both Sonnet, so the close starts with no stop; a different Build model (ticket line) still stops
assert_contains "$out" "Close model: sonnet (from Admin > Model tiers), the same as the Build model: keep going, do not end your turn."
[[ "$out" != *"end your turn now"* ]] || fail "build = close still says end your turn now: $out"
printf '# Plan\n\n## Sign-off\nTier: normal | Build model: haiku\n\n## Approach\nx\n' > "$C/.tickets/$cid/plan.md"
newsprint; pgc COCKPIT_TICKET="$cid" COCKPIT_AGENT=claude
assert_contains "$out" "This session switches to the Close model (sonnet, from Admin > Model tiers) when this turn ends: end your turn now."
printf '# Plan\n\n## Sign-off\nTier: normal\n\n## Approach\nx\n' > "$C/.tickets/$cid/plan.md"
mkdir -p "$CANON_HOME/cockpit"; python3 - "$ROOT/tools/sprint-check-app/model-tiers.json" "$CANON_HOME/cockpit/model-tiers.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1])); doc["defaults"]["close"] = {}
json.dump(doc, open(sys.argv[2], "w"))
PY
newsprint; pgc COCKPIT_TICKET="$cid" COCKPIT_AGENT=claude
[[ "$out" != *"Close model"* ]] || fail "pre-gate-check named a Close model with no pick: $out"
rm -f "$CANON_HOME/cockpit/model-tiers.json"
(cd "$C" && "$ROOT/tools/sprint" manual-qa "$cid" --by tester --step "looks right|pass" --step "n/a bit|n/a" >/dev/null)
assert_contains "$(event_line manual_qa.recorded "$cid")" '"data":{"by":"tester","result":"pass","ticket":"'"$cid"'"}'   # t-a238: by is the record's name
(cd "$C" && "$ROOT/tools/sprint" manual-qa "$cid" --by tester --step "looks right|pass" --step "broke|fail" >/dev/null)
assert_contains "$(event_line manual_qa.recorded "$cid")" '"result":"fail"'

# 10. t-fe6e: a scripts/test.sh log's suite-times block becomes one test.run and one test.suite per good line. Prod paths: evidence.sh stamp
# (every close's stamps), its --clean-copy, and emit-run (the pre-commit hook's in-place and --only runs; the hook itself: tests/git-precommit-hook.sh).
# test_runs <project>: each test.run of that project as `k=v ...` (run_id left out), then its test.suite lines as `  label seconds failed`.
test_runs() {
  python3 - "$EV" "$1" <<'PY'
import glob, json, os, sys
runs, suites = [], {}
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for line in open(f):
        e = json.loads(line)
        if e.get("project") != sys.argv[2]: continue
        d = e["data"]
        if e["kind"] == "test.run": runs.append(d)
        elif e["kind"] == "test.suite": suites.setdefault(d["run_id"], []).append(d)
for d in runs:
    print(" ".join("%s=%s" % (k, d.get(k, "")) for k in ("trigger", "name", "ticket", "tree", "version", "scope", "suites", "failed", "exit", "seconds")))
    for x in suites.get(d["run_id"], []): print("  %s %s %s" % (x["label"], x["seconds"], x["failed"]))
PY
}
FE="$W/fe6e"; mkproj "$FE"; feid="$(cd "$FE" && "$TKT" create "Suites")"
printf '1.2.3\n' > "$FE/VERSION"
cat > "$FE/fake-suite.sh" <<'SH'
#!/usr/bin/env bash
printf '==> tests/a.sh\nok\n\n== suite times (s), in run order\n3 tests/a.sh\n5 tests/b.sh (failed)\nnot a suite line\n12 tools/canon-go/internal/x\n== slowest 10 (s)\n12 tools/canon-go/internal/x\n== total 7s for 3 suite(s)\n'
exit "${1:-0}"
SH
printf '.tickets/\n' > "$FE/.gitignore"
git -C "$FE" add -A; git -C "$FE" -c user.email=t@t -c user.name=t commit -qm suites
fe_tree="$(git -C "$FE" rev-parse 'HEAD^{tree}')"
SUITES=$'  tests/a.sh 3 0\n  tests/b.sh 5 1\n  tools/canon-go/internal/x 12 0'
rc=0; (cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" suite -- bash fake-suite.sh 1 >/dev/null 2>&1) || rc=$?; assert_eq 1 "$rc"
assert_eq "trigger=stamp name=suite ticket=$feid tree=$fe_tree version=1.2.3 scope=full suites=3 failed=1 exit=1 seconds=7
$SUITES" "$(test_runs "$FE")" "a stamp's run: one test.run, one test.suite per good line, the malformed line skipped"
fe_rid="$(grep -h '"kind":"test.run"' "$EV"/*.jsonl | grep -o '"run_id":"[0-9a-f]*"' || true)"
[[ "${fe_rid%%$'\n'*}" =~ ^\"run_id\":\"[0-9a-f]{16}\"$ ]] || fail "test.run's run_id is 16 hex"
(cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" suite-only -- bash fake-suite.sh 0 --only tests/a.sh >/dev/null 2>&1)
assert_contains "$(test_runs "$FE" | grep '^trigger' | tail -1)" "name=suite-only ticket=$feid tree=$fe_tree version=1.2.3 scope=only suites=3 failed=1 exit=0"
n_before="$(test_runs "$FE" | grep -c '^trigger')"
(cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" plain -- bash -c 'echo no block here' >/dev/null 2>&1)
assert_eq "$n_before" "$(test_runs "$FE" | grep -c '^trigger')" "a log with no suite-times block: no test.run"
# a test-sh stamp that reuses the hook's clean-copy run of the same tree writes evidence.stamped reused=1 and no second test.run
fe_cache="$(cd "$FE" && cd "$(git rev-parse --git-common-dir)" && pwd -P)/canon/full-suite"; mkdir -p "$fe_cache"
{ printf 'HEAD %s 2026-12-02T00:00:00Z\n$ scripts/test.sh\n# on test\n' "$(git -C "$FE" rev-parse HEAD)"; bash "$FE/fake-suite.sh"; printf 'exit 0\n'; } > "$fe_cache/$fe_tree.log"
(cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" test-sh -- scripts/test.sh >/dev/null 2>&1)
assert_contains "$(event_line evidence.stamped "$feid")" '"reused":"1"'
assert_eq "$n_before" "$(test_runs "$FE" | grep -c '^trigger')" "a reused stamp: no second test.run"
rm -rf "$fe_cache"
# t-e84b: so do an --only stamp that reuses the hook's covering run and a hook run that reuses its own kept pass
fe_only="${fe_cache%/*}/only-suites"; mkdir -p "$fe_only"; n_suites="$(cat "$EV"/*.jsonl | grep -c '"kind":"test.suite"')"; n_stamps="$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')"
{ printf 'HEAD %s 2026-12-02T00:00:00Z\n$ scripts/test.sh --only tests/a.sh\n# on test\n' "$(git -C "$FE" rev-parse HEAD)"; bash "$FE/fake-suite.sh"; printf 'exit 0\n'; } > "$fe_only/$fe_tree.log"
(cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" test-sh-fast -- scripts/test.sh --only tests/a.sh >/dev/null 2>&1)
assert_contains "$(event_line evidence.stamped "$feid")" '"data":{"exit":"0","name":"test-sh-fast","reused":"1","seconds":"0","ticket":"'"$feid"'"}'
assert_eq "$((n_stamps + 1))" "$(cat "$EV"/*.jsonl | grep -c '"kind":"evidence.stamped"')" "a reused --only stamp: one evidence.stamped"
assert_contains "$(cd "$FE" && "$ROOT/tools/evidence.sh" precommit -- scripts/test.sh --only tests/a.sh 2>&1)" "evidence: reused the kept pass"
assert_eq "$n_before" "$(test_runs "$FE" | grep -c '^trigger')" "a reused covering run: no test.run"
assert_eq "$n_suites" "$(cat "$EV"/*.jsonl | grep -c '"kind":"test.suite"')" "a reused covering run: no test.suite"
rm -rf "$fe_only"
# --clean-copy: the copy's stamp names the real project and HEAD's tree
(cd "$FE" && "$ROOT/tools/evidence.sh" stamp "$feid" suite-cc --clean-copy -- bash fake-suite.sh 0 >/dev/null 2>&1)
assert_contains "$(test_runs "$FE" | grep '^trigger' | tail -1)" "trigger=stamp name=suite-cc ticket=$feid tree=$fe_tree version=1.2.3 scope=full"
# emit-run: a clean working tree gives the staged tree; an untracked file gives none (that run did not test one tree)
bash "$FE/fake-suite.sh" > "$W/fe-run.log" || true
(cd "$FE" && "$ROOT/tools/evidence.sh" emit-run pre-commit-in-place "$W/fe-run.log" 0 only >/dev/null 2>&1)
assert_eq "trigger=pre-commit-in-place name= ticket= tree=$fe_tree version=1.2.3 scope=only suites=3 failed=1 exit=0 seconds=7" "$(test_runs "$FE" | grep '^trigger' | tail -1)"
printf 'x\n' > "$FE/untracked.txt"
(cd "$FE" && "$ROOT/tools/evidence.sh" emit-run manual "$W/fe-run.log" 0 >/dev/null 2>&1)
assert_eq "trigger=manual name= ticket= tree= version=1.2.3 scope=full suites=3 failed=1 exit=0 seconds=7" "$(test_runs "$FE" | grep '^trigger' | tail -1)"
rm -f "$FE/untracked.txt"
rc=0; (cd "$FE" && "$ROOT/tools/evidence.sh" emit-run stamp "$W/fe-run.log" 0 >/dev/null 2>&1) || rc=$?; assert_eq 2 "$rc" "emit-run refuses a trigger it does not own"
# emit-run needs no ticket folder: the hook calls it in any project, one with no .tickets/ too (reviewer Act On)
NT="$W/fe6e-no-tickets"; mkdir -p "$NT"; git -C "$NT" init -q; printf 'x\n' > "$NT/f"
git -C "$NT" add f; git -C "$NT" -c user.email=t@t -c user.name=t commit -qm init
rc=0; err="$(cd "$NT" && "$ROOT/tools/evidence.sh" emit-run pre-commit-in-place "$W/fe-run.log" 0 2>&1 >/dev/null)" || rc=$?
assert_eq 0 "$rc" "emit-run in a project with no .tickets/"; assert_eq "" "$err" "emit-run with no .tickets/: nothing on stderr"
assert_contains "$(test_runs "$(cd "$NT" && pwd -P)" | grep '^trigger')" "trigger=pre-commit-in-place"
# a board binary that predates test.run: one stderr line naming the rebuild, no test.run or test.suite, the stamp's exit unchanged
STUB="$W/old-board"; cat > "$STUB" <<SH
#!/usr/bin/env bash
case "\$1" in
  --help) echo "usage: canon-go event <kind> [--actor x]" ;;
  api) echo '{"events":{"kinds":{"evidence.stamped":[]}}}' ;;
  event) echo "\$2" >> "$W/old-board.calls"; echo "\$*" >> "$W/old-board.args" ;;
  transcript-model) echo claude-opus-5-6 ;;
esac
exit 0
SH
chmod +x "$STUB"
rc=0; err="$(cd "$FE" && SPRINT_CHECK_BIN="$STUB" "$ROOT/tools/evidence.sh" stamp "$feid" suite-old -- bash fake-suite.sh 3 2>&1 >/dev/null)" || rc=$?
assert_eq 3 "$rc"; assert_contains "$err" "scripts/build-zip.sh"
assert_eq "evidence.stamped" "$(cat "$W/old-board.calls")" "an old binary: no test.run or test.suite sent to it"

# 10. t-9cc4: a stamp says when its command starts and, when no log is written, that it ended: the card's running row in a close. Protects
# `sprint evidence stamp` on every path. ste: "<kind suffix>:<name>:<heavy>" per evidence event of the ticket, in order.
ST="$W/st"; mkproj "$ST"; stid="$(cd "$ST" && "$TKT" create "Starts")"; mkdir -p "$ST/tests"
printf '#!/usr/bin/env bash\nexit "${RB_RC:-0}"\n' > "$ST/tests/run-board-spec.sh"; printf 'process.exit(0)\n' > "$ST/tests/board-spec-guard.js"; echo a > "$ST/f"
chmod +x "$ST/tests/run-board-spec.sh"; git -C "$ST" add f tests; git -C "$ST" -c user.email=t@t -c user.name=t commit -qm st
ste() { python3 - "$EV" "$stid" <<'PY'
import glob, json, os, sys
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for l in open(f):
        e = json.loads(l); d = e["data"]
        if e["kind"].startswith("evidence.") and d.get("ticket") == sys.argv[2]: print("%s:%s:%s" % (e["kind"][9:], d["name"], d.get("heavy", "")), end=" ")
PY
}
st_n=""; stamp() { rc=0; (cd "$ST" && "$ROOT/tools/evidence.sh" stamp "$stid" "$@" >/dev/null 2>&1) || rc=$?; }
want_new() { local all; all="$(ste)"; assert_eq "$1" "${all#"$st_n"}" "$2"; st_n="$all"; }
stamp plain -- true; assert_eq 0 "$rc"; want_new "started:plain: stamped:plain: " "a plain stamp"
stamp fast --clean-copy -- true; assert_eq 0 "$rc"; want_new "started:fast: stamped:fast: " "a clean-copy stamp starts once"
stamp any-name -- tests/run-board-spec.sh --out x; want_new "started:any-name:board stamped:any-name:board " "a full board spec by its command"
stamp board-spec -- bash tests/run-board-spec.sh --grep rail; want_new "started:board-spec: stamped:board-spec: " "a --grep run is no full spec, whatever its name"
stamp guard -- node tests/board-spec-guard.js r.json; want_new "started:guard:board stamped:guard:board " "the guard over a full run"
stamp guard2 -- node tests/board-spec-guard.js --partial r.json; want_new "started:guard2: stamped:guard2: " "a partial guard"
stamp test-sh -- true; want_new "started:test-sh:suite stamped:test-sh:suite " "the full suite"
stamp test-sh-fast -- true; want_new "started:test-sh-fast: stamped:test-sh-fast: " "the fast suite"
stamp moved -- bash -c "echo b > '$ST/f'"; assert_eq 125 "$rc"; want_new "started:moved: refused:moved: " "the tree changed while it ran"
stamp early -- true; assert_eq 125 "$rc"; want_new "" "refused before the run"
git -C "$ST" checkout -q -- f
chmod 555 "$ST/.tickets/$stid/evidence"; rc=0; (cd "$ST" && as_plain_user "$ROOT/tools/evidence.sh" stamp "$stid" shut -- true >/dev/null 2>&1) || rc=$?; chmod 755 "$ST/.tickets/$stid/evidence"; [[ $rc != 0 ]] || fail "t-9cc4: a stamp into an unwritable folder passed"
want_new "started:shut: refused:shut: " "the evidence folder cannot be written"
# TERM and Ctrl-C (INT, to the process group as a terminal sends it): the end is recorded and the exit code is the signal's
for sig in TERM INT; do
  rm -f "$W/st-up"
  assert_eq "$([[ $sig == TERM ]] && echo 143 || echo 130)" "$(cd "$ST" && python3 - "$sig" "$W/st-up" "$ROOT/tools/evidence.sh" "$stid" <<'PY'
import os, signal, subprocess, sys, time
sig, up, ev, tid = sys.argv[1:]
p = subprocess.Popen([ev, "stamp", tid, "cut", "--", "bash", "-c", "touch '%s'; exec sleep 30" % up], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     preexec_fn=lambda: signal.signal(signal.SIGINT, signal.default_int_handler))
end = time.time() + 20
while not os.path.exists(up) and time.time() < end: time.sleep(0.05)
os.killpg(p.pid, getattr(signal, "SIG" + sig))
rc = p.wait(20); print(128 - rc if rc < 0 else rc)
PY
)" "$sig: exit code"
  want_new "started:cut: refused:cut: " "$sig during the command"
  [[ ! -e "$ST/.tickets/$stid/evidence/cut.log" ]] || fail "t-9cc4: an interrupted stamp left a log"
done
# an older board binary takes none of this: it gets the stamp's end as before; an unwritable log changes nothing
: > "$W/old-board.calls"; rc=0; (cd "$ST" && SPRINT_CHECK_BIN="$STUB" "$ROOT/tools/evidence.sh" stamp "$stid" test-sh -- true >/dev/null 2>&1) || rc=$?
assert_eq 0 "$rc"; assert_eq "evidence.stamped" "$(cat "$W/old-board.calls")" "an old binary: no started, no refused"
rc=0; (cd "$ST" && CANON_HOME="$W/not-a-dir/home" "$ROOT/tools/evidence.sh" stamp "$stid" quiet -- bash -c 'exit 4' >/dev/null 2>&1) || rc=$?; assert_eq 4 "$rc"
assert_eq "exit 4" "$(tail -1 "$ST/.tickets/$stid/evidence/quiet.log")"
printf '{"type":"assistant","message":{"id":"m","model":"claude-opus-5-6"}}\n' > "$W/st-tx.jsonl"; : > "$W/old-board.args"
(cd "$ST" && SPRINT_CHECK_BIN="$STUB" "$ROOT/tools/subagent-log.sh" --agent-id st-1 --agent-type reviewer --model opus --transcript "$W/st-tx.jsonl" --ticket "$stid" >/dev/null) || fail "t-9cc4: subagent-log failed with an old board"
assert_contains "$(cat "$W/old-board.args")" "event gate.finished"; [[ "$(cat "$W/old-board.args")" != *model_id* ]] || fail "t-9cc4: an old board was sent model_id"
# one writer each
for k in evidence.started evidence.refused complete.started complete.refused; do
  assert_eq 1 "$(git -C "$ROOT" grep -hE "canon_event $k( |\$)" -- tools ':!tools/canon-go' | grep -c .)" "writers of $k"
done

echo "events: ok (tkt, sprint and board writers; parity; 60 KB body kept out; observer-only; 16 writers; day files; close.started once per sprint, the Close model line, manual_qa.recorded; test.run/test.suite from evidence.sh)"
