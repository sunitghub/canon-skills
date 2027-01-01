# shellcheck shell=bash
# close-lib.sh — `sprint close <id>` (t-ca5c), sourced by tools/sprint only when that command runs. It does every close step
# canon can do, then stops at the one thing only a model or a person can do, and is run again after that. canon-go close-step
# decides the step (internal/walk, one owner); this file reads the facts it needs and runs the existing commands, each as its
# own `sprint` process, so every step keeps its own refusal and writes. It records no yes, no verdict and no manual test.

CLOSE_WHY_MARK='<!-- close:why -->'
CLOSE_LOCK=""

_close_unlock() { [[ -z "$CLOSE_LOCK" ]] || rm -rf -- "$CLOSE_LOCK"; CLOSE_LOCK=""; }

# _close_lock <ticket dir> — one `sprint close` per ticket. A lock whose process is gone is taken over.
_close_lock() {
  local l="$1/.close-lock" pid="" try
  for try in 1 2; do
    if mkdir "$l" 2>/dev/null; then printf '%s\n' "$$" > "$l/pid"; CLOSE_LOCK="$l"; return 0; fi
    pid="$(cat "$l/pid" 2>/dev/null)" || pid=""
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
      echo "sprint close: another sprint close is running for this ticket (PID $pid); nothing changed" >&2; return 1
    fi
    (( try == 2 )) || rm -rf -- "$l"
  done
  echo "sprint close: cannot take $l; remove it if no sprint close is running" >&2
  return 1
}

# _close_fail <step> <exit> — the one line for a step that failed: what it printed stands above; the next run starts there.
_close_fail() {
  echo "sprint close: $1 failed (exit $2): fix what it printed above, then run sprint close $CLOSE_ID again" >&2
  return 1
}

_close_sprint() { bash "$SCRIPT_DIR/sprint" "$@"; }

# _close_ok_evidence — sets CLOSE_EV (the ok logs, comma-joined, as _walk reads them) and CLOSE_EVCHECK (check's lines)
_close_ok_evidence() {
  local line
  CLOSE_EV=""; CLOSE_EVCHECK=""
  compgen -G "$CLOSE_TDIR/evidence/*.log" > /dev/null || return 0
  CLOSE_EVCHECK="$(CANON_TICKETS_DIR="$(dirname "$CLOSE_TDIR")" "$SCRIPT_DIR/evidence.sh" check "$CLOSE_ID" 2>&1)" \
    || { echo "sprint close: evidence.sh check could not read the evidence: ${CLOSE_EVCHECK##*$'\n'}" >&2; return 1; }
  while IFS= read -r line; do
    _evidence_ok "$line" || continue
    line="${line#* }"; CLOSE_EV+="${CLOSE_EV:+,}${line%%.log *}"
  done <<< "$CLOSE_EVCHECK"
}

# _close_ran_row <gate> — 0 when acceptance.md's ## Wrapup Gates holds a `ran` row for it
_close_ran_row() {
  grep -qE "^\|[[:space:]]*$1[[:space:]]*\|[[:space:]]*ran[[:space:]]*\|" <<< "$(_acceptance_section "Wrapup Gates" "$CLOSE_TDIR/acceptance.md" 2>/dev/null)"
}

_close_has_git() { git -C "$CLOSE_REPO" rev-parse --verify -q HEAD >/dev/null 2>&1; }

# _close_dispatched — the gate last dispatched: the snapshot's role; with no git there is no snapshot, so the prompt file that
# has no matching "recorded" mark. Sets CLOSE_ROLE and CLOSE_SENT (the file whose time is the dispatch's).
_close_dispatched() {
  local r p
  CLOSE_ROLE=""; CLOSE_SENT="$CLOSE_TDIR/gate-snapshot.txt"
  if _close_has_git; then
    [[ ! -f "$CLOSE_SENT" ]] || CLOSE_ROLE="$(sed -n '/^role=/{s///p;q;}' "$CLOSE_SENT")"
    return 0
  fi
  for r in evaluator reviewer; do
    p="$CLOSE_TDIR/close-prompt-$r.txt"
    [[ -f "$p" && ! -f "$CLOSE_TDIR/gate-done.$r" ]] || continue
    CLOSE_ROLE="$r"; CLOSE_SENT="$p"; return 0
  done
}

# _close_changed — the files changed since the gates' base, outside .tickets/. An empty list is an error: it would make "every
# file is a doc" true, and a skip would be recorded on nothing. Exit 3: the list cannot be had at all (no baseline, as in a
# project with no origin, or a failed git diff), so nothing is skipped.
_close_changed() {
  local base out
  base="$(gate_base "$CLOSE_REPO")" || { echo "sprint close: no git baseline ($base): every check is yours, canon skips none" >&2; return 3; }
  out="$(git -C "$CLOSE_REPO" -c core.quotePath=false diff --name-only --no-renames --relative "$base" HEAD)" \
    || { echo "sprint close: git diff failed: every check is yours, canon skips none" >&2; return 3; }
  out="$(grep -v '^\.tickets/' <<< "$out" || true)"
  [[ -n "$out" ]] || { echo "sprint close: no file changed since $base: commit the build first" >&2; return 1; }
  printf '%s\n' "$out"
}

# _close_kind_facts — md-only, user-docs, code, skill-run, sweep. Read only while a check has no row; otherwise the values that
# skip nothing are passed.
_close_kind_facts() {
  local need="$1" files f first pfx md_only=1 docs=0 code=0 skill=1 sweep=1 out rc=0
  if (( need )); then files="$(_close_changed)" || { rc=$?; (( rc == 3 )) || return 1; need=0; }; fi
  if (( ! need )); then CLOSE_FACTS+=(md-only=0 user-docs=1 code=1 skill-run=1 sweep=1); return 0; fi
  rc=0
  pfx="$(git -C "$CLOSE_ROOT" rev-parse --show-prefix)" || return 1   # a project in a subfolder of its repo: docs are its own
  while IFS= read -r f; do
    [[ "$f" == *.md ]] || md_only=0
    case "${f#"$pfx"}" in
      README.md) docs=1 ;;
      docs/*/*|tools/*/*|standards/*/*) ;;
      docs/*.md|tools/*.md|standards/*.md) docs=1 ;;
      skills/*/*/*) ;;
      skills/*/SKILL.md) docs=1 ;;
    esac
    case "$f" in
      *.sh|*.bash|*.js|*.mjs|*.cjs|*.py|*.go) code=1 ;;
      *) first=""; IFS= read -r -n 2 first < <(git -C "$CLOSE_REPO" show "HEAD:./$f" 2>/dev/null) || true
         [[ "$first" != '#!' ]] || code=1 ;;
    esac
  done <<< "$files"
  if [[ -f "$CLOSE_REPO/tools/skill-eval-scope.sh" ]]; then
    out="$(cd "$CLOSE_REPO" && bash tools/skill-eval-scope.sh 2>&1)" || { echo "sprint close: tools/skill-eval-scope.sh failed: ${out##*$'\n'}" >&2; return 1; }
    grep -q '^run ' <<< "$out" || skill=0
  else
    skill=0
  fi
  if (( code )); then
    "$SCRIPT_DIR/mutant-sweep" --check >/dev/null 2>&1 || rc=$?
    (( rc != 3 )) || sweep=0
  fi
  CLOSE_FACTS+=("md-only=$md_only" "user-docs=$docs" "code=$code" "skill-run=$skill" "sweep=$sweep")
}

# _close_tick <write 0|1> — prints how many unticked Criteria and Test Plan boxes have their one `pass` row in eval-report.md,
# and with 1 ticks them. A Criteria box matches by its label (C1), else its whole text; a Test Plan box by whole text. A
# `[manual]` box and every box outside those two sections is left alone.
_close_tick() {
  local write="$1" acc="$CLOSE_TDIR/acceptance.md" report="$CLOSE_TDIR/eval-report.md" rows tmp n
  [[ -f "$report" && -f "$acc" ]] || { echo 0; return 0; }
  rows="$(_eval_rows "$report")" || return 1
  tmp="$(mktemp)" || return 1
  n="$(ROWS="$rows" LC_ALL=C awk -v out="$tmp" '
    function norm(x) { gsub(/\\\|/, "|", x); gsub(/\*/, "", x); gsub(/[[:space:]]+/, " ", x); sub(/^ /, "", x); sub(/ $/, "", x); return x }
    # a label is followed by its separator: `S3 bucket` and `C1.2` are not the labels S3 and C1
    function label(x) { return match(x, /^[A-Z][0-9]+[a-z]?/) && substr(x, RLENGTH + 1) ~ /^($|[:)]|\.($|[^0-9])| +(-|—))/ ? substr(x, RSTART, RLENGTH) : "" }
    BEGIN { k = split(ENVIRON["ROWS"], r, "\n"); for (i = 1; i <= k; i++) { split(r[i], c, "\t"); sec[i] = c[1]; txt[i] = norm(c[2]); st[i] = c[3] } }
    { line = $0 }
    /^## / { s = /^## Criteria[[:space:]]*$/ ? "Criteria" : /^## Test Plan[[:space:]]*$/ ? "Test Plan" : "" }
    s != "" && /^[[:space:]]*[-*] \[ \] / && tolower($0) !~ /\[manual\]/ {
      t = $0; sub(/^[[:space:]]*[-*] \[ \] /, "", t); t = norm(t); l = s == "Criteria" ? label(t) : ""
      m = 0
      for (i = 1; i <= k; i++) if (sec[i] == s && (l != "" ? label(txt[i]) == l : txt[i] == t)) { m++; got = st[i] }
      if (m == 1 && got == "pass") { sub(/\[ \]/, "[x]", line); n++ }
    }
    { print line > out }
    END { print n + 0 }' "$acc")" || { rm -f "$tmp"; return 1; }
  if (( write && n > 0 )); then
    _docs_lock "$CLOSE_TDIR" || { rm -f "$tmp"; return 1; }
    { wt_write_ok "$acc" && cat "$tmp" > "$acc"; } || { _docs_unlock; rm -f "$tmp"; return 1; }
    _docs_unlock
  fi
  rm -f "$tmp"
  echo "$n"
}

# _close_events <kind> [<reason>] — how many of this sprint's events of that kind name this ticket (and reason)
_close_events() {
  local files=() since; event_files || { echo 0; return 0; }
  since="$(_sprint_started_ts "$CLOSE_ID")"
  awk -v t="\"ticket\":\"$CLOSE_ID\"" -v k="\"kind\":\"$1\"" -v r="${2:-}" -v since="$since" '
    index($0, t) && index($0, k) && (r == "" || index($0, r)) && match($0, /"ts":"[0-9T:-]+/) && substr($0, RSTART + 6, 19) >= since { n++ }
    END { print n + 0 }' "${files[@]}"
}

# _close_summary — drafts summary.md from canon's own records; only called when there is none.
_close_summary() {
  local acc="$CLOSE_TDIR/acceptance.md" out="$CLOSE_TDIR/summary.md" runs refused removed="$1" tmp
  runs="$(_close_events gate.finished '"role":"evaluator"')"
  refused=$(( $(_close_events gate.rejected '"reason":"stale_evidence"') + $(_close_events gate.rejected '"reason":"check_red"') ))
  tmp="$(mktemp)" || return 1
  {
    echo "# Summary: $CLOSE_ID"
    echo
    echo "| Acceptance item | Status | Notes |"
    echo "|---|---|---|"
    LC_ALL=C awk '
      /^## / { on = /^## Criteria[[:space:]]*$/ }
      on && /^[[:space:]]*[-*] \[[ xX]\] / {
        t = $0; done = ($0 ~ /^[[:space:]]*[-*] \[[xX]\]/); sub(/^[[:space:]]*[-*] \[[ xX]\] /, "", t)
        if (length(t) > 160) t = substr(t, 1, 157) "..."
        gsub(/\|/, "\\|", t); print "| " t " | " (done ? "delivered" : "partial") " |  |"
      }' "$acc"
    echo
    echo "## Gates"
    _acceptance_section "Wrapup Gates" "$acc" | awk -F'|' '{ g = $2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", g) } g == "reviewer" || g == "eval" || g == "second-eval" { print "- " g ":" $3 "|" $4 }' | sed 's/|$//'
    echo
    echo "## Deviations"
    _acceptance_section "Wrapup Gates" "$acc" | awk -F'|' '{ g = $2; s = $3; r = $4; gsub(/^[[:space:]]+|[[:space:]]+$/, "", g); gsub(/^[[:space:]]+|[[:space:]]+$/, "", s); gsub(/^[[:space:]]+|[[:space:]]+$/, "", r) } s == "skipped" { print "- " g " skipped: " r }'
    (( runs < 2 )) || echo "- the evaluator ran $runs times"
    (( refused == 0 )) || echo "- evidence was refused $refused time(s) before the close"
    [[ "$removed" == none ]] || echo "Pipeline: removed $removed (canon-config/pipeline.yaml)"
    echo
    echo "Why: $CLOSE_WHY_MARK replace this line with why the sprint differed from its plan, or \"as planned\"."
  } > "$tmp"
  wt_write_ok "$out" || { rm -f "$tmp"; return 1; }
  cat "$tmp" > "$out"; rm -f "$tmp"
  echo "sprint close: drafted $out"
}

# _close_facts — sets CLOSE_FACTS (every fact canon-go close-step requires), CLOSE_EV and CLOSE_REMOVED.
_close_facts() {
  local answer=no open=none returned=0 dirty=0 verdict=none graded=current fails answered=0 override=0 second=0 testcmd=0 tick=0 summary=missing learned=0 why=0 boxes=0
  local snap acc="$CLOSE_TDIR/acceptance.md" role report mark v out n need=0 g
  CLOSE_FACTS=()
  [[ "$(close_answer "$CLOSE_ID")" != yes ]] || answer=yes

  _close_dispatched; role="$CLOSE_ROLE"; snap="$CLOSE_SENT"
  if [[ "$role" == reviewer || "$role" == evaluator ]]; then
    report="$CLOSE_TDIR/$(gate_report "$role")"; mark="$CLOSE_TDIR/gate-done.$role"
    if ! [[ -f "$report" && -f "$mark" && "$(cat "$mark")" == "$(cksum < "$report")" ]]; then
      open="$role"
      # under Copilot the gate writes nothing: its report is copied from the session record, when the run has ended
      if [[ "$(_report_harness)" == copilot ]] && ! [[ -f "$report" && ! "$snap" -nt "$report" ]]; then _close_sprint relay-report "$CLOSE_ID" "$role" >/dev/null 2>&1 || true; fi
      if [[ -f "$report" && ! "$snap" -nt "$report" && -n "$(gate_verdict "$role" "$report")" ]]; then returned=1; fi
    fi
  fi

  if _close_has_git; then
    out="$(git -C "$CLOSE_REPO" -c core.quotePath=false status --porcelain --untracked-files=no -- ':/' ':(top,exclude).tickets' ':(top,exclude)HANDOFF.md' \
      ':(top,exclude)DECISIONS.md' ':(top,exclude)LEARNINGS.md' ':(top,exclude)LEARNINGS-archive.md' ":(top,exclude)$MERGE_SAFE_AUDIT_LOG")" \
      || { echo "sprint close: git status failed" >&2; return 1; }
    CLOSE_DIRTY="$out"
    [[ -z "$out" ]] || dirty=1
  fi

  fails="$(get_field "$CLOSE_TDIR/ticket.md" eval_fail_count 2>/dev/null)" || fails=""
  [[ "$fails" =~ ^[0-9]+$ ]] || fails=0
  ! grep -qE '^- [0-9-]{10}, after 2 fails, the person answered: ' "$acc" 2>/dev/null || answered=1   # only --answer's own line
  [[ "$(get_field "$CLOSE_TDIR/ticket.md" eval_override 2>/dev/null)" != true ]] || override=1

  report="$CLOSE_TDIR/eval-report.md"
  if [[ -f "$report" && "$open" != evaluator ]]; then
    v="$(gate_verdict evaluator "$report")"
    if [[ -n "$v" ]]; then
      verdict="$v"
      _gate_eval_report_fresh "$CLOSE_ID" "$CLOSE_TDIR" eval-report.md >/dev/null 2>&1 || graded=moved
    fi
  fi

  CLOSE_REMOVED="$(_pipeline_removed "$CLOSE_ROOT")" || { echo "sprint close: $CLOSE_REMOVED" >&2; return 1; }
  [[ "$CLOSE_REMOVED" != "-" ]] || CLOSE_REMOVED=none
  _close_ok_evidence || return 1

  if [[ "$verdict" == pass && "$graded" == current ]] && ! _close_ran_row second-eval; then
    out="$(cmd_second_eval "$CLOSE_ID" 2>/dev/null)" || out=""
    [[ -z "$out" || "$out" == skip:* ]] || { second=1; CLOSE_SECOND="$out"; }
  fi
  [[ ! -f "$CLOSE_REPO/scripts/test.sh" ]] || testcmd=1
  if [[ "$verdict" == pass && "$graded" == current ]]; then
    n="$(_close_tick 0)" || { echo "sprint close: could not read the evaluator's rows" >&2; return 1; }
    (( n == 0 )) || tick=1
  fi
  if [[ -f "$CLOSE_TDIR/summary.md" ]]; then
    summary=present
    ! grep -qF -- "$CLOSE_WHY_MARK" "$CLOSE_TDIR/summary.md" || why=1
  fi
  [[ ! -f "$CLOSE_TDIR/close-learned" && ! -f "$CLOSE_TDIR/learnings.md" ]] || learned=1
  ! grep -qE '^[[:space:]]*[-*] \[ \]' "$acc" || boxes=1

  # a check still without a row: only then does canon need to know what changed
  while IFS= read -r g; do
    [[ -z "$g" ]] || grep -qE "^\|[[:space:]]*${g}[[:space:]]*\|" <<< "$(_acceptance_section "Wrapup Gates" "$acc")" || need=1
  done <<< "$CLOSE_CHECKS"
  [[ "$answer" == yes ]] || need=0   # no yes: the question is the step, whatever git can say
  _close_kind_facts "$need" || return 1

  local baseline=1; gate_base "$CLOSE_REPO" >/dev/null 2>&1 || baseline=0
  CLOSE_FACTS+=("baseline=$baseline" "answer=$answer" "open=$open" "returned=$returned" "dirty=$dirty" "verdict=$verdict" "graded=$graded" "fails=$fails"
    "answered=$answered" "override=$override" "removed=$CLOSE_REMOVED" "second=$second" "testcmd=$testcmd" "tick=$tick"
    "summary=$summary" "learned=$learned" "why=$why" "boxes=$boxes")
}

# _close_next — one decision: resolves the pipeline, reads the facts and sets CLOSE_STEP to close-step's line. Never in `$()`:
# the facts it sets (dirty files, the second evaluator's model, the evidence lines) are read by the stops.
_close_next() {
  local full b f args=()
  full="$("$SCRIPT_DIR/pipeline.sh" resolve --full --project "$CLOSE_ROOT" 2>&1)" || { echo "sprint close: ${full##*$'\n'}" >&2; return 1; }
  full="$(_no_git_pipeline "$full" 2>&1)" || { echo "sprint close: $full" >&2; return 1; }
  CLOSE_FULL="$full"
  CLOSE_CHECKS="$(awk -F'\t' '$4 != "off" && $12 == "acceptance.wrapup-row" { print $2 }' <<< "$full")"
  b="$(board_has 'close-step <ticket dir>')" || { echo "sprint close: this install's canon-go has no close-step (run canon update)" >&2; return 1; }
  _close_facts || return 1
  for f in "${CLOSE_FACTS[@]}"; do args+=(--fact "$f"); done
  CLOSE_STEP="$("$b" close-step "$CLOSE_TDIR" ${CLOSE_EV:+--evidence "$CLOSE_EV"} "${args[@]}" <<< "$full")"
}

# _close_prompt_path <gate> — the gate's prompt file, from the pipeline's prompt column
_close_prompt_path() {
  local p; p="$(awk -F'\t' -v g="$1" '$2 == g { print $8; exit }' <<< "$CLOSE_FULL")"
  [[ "$p" == - || -z "$p" ]] && return 0
  local dir=.claude; [[ "$(_report_harness)" != copilot ]] || dir=.agents
  if [[ -f "$CLOSE_ROOT/$p" ]]; then echo "$p"; else echo "${p/skills\//$dir/skills/}"; fi
}

_close_stop_checks() {
  local list="$1" g out rc=0
  echo "sprint close: stop — your checks. Do each in this order, commit any fix, then report them all in one call."
  local -a gates; IFS=, read -r -a gates <<< "$list"
  for g in "${gates[@]}"; do
    out="$(_close_prompt_path "$g")"
    echo "  $g${out:+: read $out}"
  done
  # the progress card's running rows; a session-rule warning on stderr (t-b098) is said once, so it must reach the agent
  { _close_sprint wrapup-start "$CLOSE_ID" "${gates[@]}" 2>&1 >/dev/null || true; } | grep '^\[sprint\] ' >&2 || true
  if [[ ",$list," == *,doc-audit,* && -x "$SCRIPT_DIR/doc-check" ]]; then
    echo "tools/doc-check:"
    out="$("$SCRIPT_DIR/doc-check" --root "$CLOSE_REPO" 2>&1)" || rc=$?
    printf '%s\n' "${out:-(clean)}" | sed 's/^/  /'
    (( rc == 0 )) || echo "  exit $rc: fix these as part of doc-audit"
  fi
  echo "Then: sprint close $CLOSE_ID$(for g in "${gates[@]}"; do printf ' --row %s ran|skipped "<evidence>"' "$g"; done)"
}

_close_stop_waiting() {
  local role="$1" f="$CLOSE_TDIR/close-prompt-$1.txt"
  echo "sprint close: stop — the $role has not reported a verdict. If it is still running, wait. If it was never dispatched, dispatch it with this prompt:"
  if [[ -f "$f" ]]; then cat "$f"; else _close_sprint gate-prompt "$CLOSE_ID" "$role" || return 1; fi
  echo "If it returned its report instead of writing it: sprint relay-report $CLOSE_ID $role"
  echo "When it has reported: sprint close $CLOSE_ID"
}

_close_stop_gate() {
  local role="$1" err out rc=0 pat='^stale (test-sh-fast|board-spec-listed|test-sh-optional)\.log '
  # t-e2cf: where the listed tests are only told (Manual, fast-evidence off), a log that is not there asks for no run
  if [[ "$(get_field "$CLOSE_TDIR/ticket.md" manual 2>/dev/null)" == true ]] || _fast_evidence_off "$CLOSE_ID"; then
    pat='^stale test-sh-fast\.log exit=[0-9]'
  fi
  # the two logs canon owns are refreshed here: pre-gate by close-step, a stale test-sh-fast or board-spec-listed here
  if [[ "$role" == evaluator ]] && grep -qE "$pat" <<< "$CLOSE_EVCHECK"; then
    _close_sprint fast-evidence "$CLOSE_ID" || { _close_fail fast-evidence $?; return 1; }
  fi
  err="$(mktemp)" || return 1
  out="$(_close_sprint gate-prompt "$CLOSE_ID" "$role" 2>"$err")" || rc=$?
  if (( rc != 0 )); then
    cat "$err" >&2; rm -f "$err"; printf '%s\n' "$out"
    _close_fail "gate-prompt $role" "$rc"; return 1
  fi
  wt_write_ok "$CLOSE_TDIR/close-prompt-$role.txt" || { rm -f "$err"; return 1; }
  _close_has_git || rm -f "$CLOSE_TDIR/gate-done.$role"   # with git, gate-snapshot pre clears it
  { printf '%s\n' "$out"; grep '^gate-prompt: dispatch' "$err" || true; } > "$CLOSE_TDIR/close-prompt-$role.txt"
  echo "sprint close: stop — dispatch the $role with the prompt below, verbatim. When it returns: sprint close $CLOSE_ID"
  cat "$err" >&2; rm -f "$err"
  printf '%s\n' "$out"
}

_close_stop_summary() {
  local boxes
  echo "sprint close: stop — finish the record, then run sprint close $CLOSE_ID"
  if grep -qF -- "$CLOSE_WHY_MARK" "$CLOSE_TDIR/summary.md"; then echo "- summary.md: replace the Why line ($CLOSE_TDIR/summary.md)"; fi
  boxes="$(awk '/^## / { s = substr($0, 4) } /^[[:space:]]*[-*] \[ \]/ { print s "\t" $0 }' "$CLOSE_TDIR/acceptance.md")"
  if [[ -n "$boxes" ]]; then
    echo "- unticked boxes in acceptance.md (tick each only once evidenced):"
    while IFS=$'\t' read -r s l; do
      if [[ "$l" == *\[[Mm][Aa][Nn][Uu][Aa][Ll]\]* ]]; then echo "    $l  (the person tests it: sprint manual-qa)"
      elif [[ "$s" == QA* ]]; then echo "    $l  (you, on the person's words or automated evidence)"
      else echo "    $l  (you, with dated evidence: the evaluator's rows matched no single pass)"; fi
    done <<< "$boxes"
  fi
  echo "- DECISIONS.md: one row (rule, falsifier, id) for a choice future sprints must respect"
  echo "- route each ## Noticed bullet in summary.md: [t-xxxx] or [dismissed: why]"
  echo "- conventions: propose a line and ask the person before writing it"
  [[ ! -f "$CLOSE_TDIR/learnings.md" ]] || echo "- tkt learn wrote learnings.md: run /learnings-sweep $CLOSE_ID"
}

_close_say_testcmd() {
  echo "sprint close: stop — canon does not know this project's full test command: sprint evidence stamp $CLOSE_ID test-sh --clean-copy -- <project test command>, then sprint close $CLOSE_ID"
}

# _close_rows <gate status evidence>... — the model's results. Every triple is checked before any is written.
_close_rows() {
  local -a rows=("$@")
  local i g full on late=""
  full="$("$SCRIPT_DIR/pipeline.sh" resolve --full --project "$CLOSE_ROOT")" || return 1
  on="$(awk -F'\t' '$4 != "off" && $12 == "acceptance.wrapup-row" { print $2 }' <<< "$full")"
  # high-risk: security-review and the sweep see the reviewer's fixes, so their rows wait for its report
  if [[ "$(_signoff_tier "$CLOSE_TDIR/plan.md")" == high-risk && ! -f "$CLOSE_TDIR/review-notes.md" ]]; then late=" security-review mutation-test "; fi
  for (( i = 0; i < ${#rows[@]}; i += 3 )); do
    g="${rows[i]}"
    [[ "$late" != *" $g "* ]] || { echo "sprint close: --row $g comes after the reviewer, which has not reported" >&2; return 1; }
    [[ "$g" != reviewer && "$g" != eval ]] || { echo "sprint close: --row $g is refused: canon records a gate's verdict from its report" >&2; return 1; }
    grep -qxF -- "$g" <<< "$on" || { echo "sprint close: --row $g is not a check that is on in this pipeline (one of: ${on//$'\n'/ })" >&2; return 1; }
    [[ "${rows[i+1]}" == ran || "${rows[i+1]}" == skipped ]] || { echo "sprint close: --row $g: the status is ran or skipped, not '${rows[i+1]}'" >&2; return 1; }
    [[ -n "${rows[i+2]//[[:space:]]/}" ]] || { echo "sprint close: --row $g needs its evidence" >&2; return 1; }
  done
  _close_sprint wrapup-row "$CLOSE_ID" "${rows[@]}"
}

# _close_answer_record <words> — the person's answer before a third evaluator run, kept in acceptance.md
_close_answer_record() {
  local words="$1" acc="$CLOSE_TDIR/acceptance.md" fails
  fails="$(get_field "$CLOSE_TDIR/ticket.md" eval_fail_count 2>/dev/null)" || fails=""
  [[ "$fails" == 2 ]] || { echo "sprint close: --answer is for the stop after two evaluator fails (this ticket has ${fails:-0})" >&2; return 1; }
  [[ -n "${words//[[:space:]]/}" && "$words" != *$'\n'* && "$words" != *$'\r'* ]] || { echo "sprint close: --answer takes the person's words on one line" >&2; return 1; }
  wt_write_ok "$acc" || return 1
  grep -q '^## Evaluator answers$' "$acc" || printf '\n## Evaluator answers\n' >> "$acc"
  printf -- '- %s, after 2 fails, the person answered: %s\n' "$(date -u +%Y-%m-%d)" "$words" >> "$acc"
}

cmd_close() {
  local usage='Usage: sprint close <ticket-id> [--row <gate> ran|skipped "<evidence>"]... [--answer "<the person'"'"'s words>"]'
  local id="${1:-}" answer="" answered=0 step last="" rc out cur
  local -a rows=()
  [[ "$id" =~ ^t-[a-z0-9]{4}$ ]] || { echo "$usage" >&2; return 2; }
  shift
  while (( $# )); do
    case "$1" in
      --row) (( $# >= 4 )) || { echo "$usage" >&2; return 2; }; rows+=("$2" "$3" "$4"); shift 4 ;;
      --answer) (( $# >= 2 )) || { echo "$usage" >&2; return 2; }; answer="$2"; answered=1; shift 2 ;;
      *) echo "$usage" >&2; return 2 ;;
    esac
  done
  CLOSE_ID="$id"
  CLOSE_ROOT="$(cd "$(project_root)" && pwd -P)"
  CLOSE_REPO="$(worktree_root 2>/dev/null)" || CLOSE_REPO="$CLOSE_ROOT"
  local hs=0; git_head_state "$CLOSE_REPO" || hs=$?   # t-8717: once, before any step reads git
  (( hs != 2 )) || { echo "sprint close: git cannot be read here (above): nothing ran" >&2; return 1; }
  CLOSE_TDIR="$(ticket_dir_for "$id")"
  [[ -f "$CLOSE_TDIR/ticket.md" && -f "$CLOSE_TDIR/acceptance.md" && -f "$CLOSE_TDIR/plan.md" ]] || { echo "sprint close: no sprint files for $id here" >&2; return 1; }
  CLOSE_TDIR="$(cd "$CLOSE_TDIR" && pwd -P)"
  cur="$("$TKT_BIN" current 2>&1)" || { echo "sprint close: no active sprint: ${cur:-none}" >&2; return 1; }
  [[ "${cur%% *}" == "$id" ]] || { echo "sprint close: $id is not the active sprint (${cur%% *} is)" >&2; return 1; }
  _close_lock "$CLOSE_TDIR" || return 1
  trap _close_unlock EXIT
  trap 'exit 130' INT TERM

  while true; do
    _close_next || { echo "sprint close: could not decide the next step: nothing ran" >&2; return 1; }
    step="$CLOSE_STEP"
    # the model's results go in once a returned gate is recorded, never before the yes
    if (( ${#rows[@]} )) && [[ "$step" == "stop waiting "* ]]; then
      echo "sprint close: no row written while the ${step##* } has not reported: send --row again with the call after it returns" >&2; return 1
    fi
    if (( ${#rows[@]} )) && [[ "$step" != "run gate-done "* && "$step" != "stop close-question" ]]; then
      _close_rows "${rows[@]}" || return 1
      rows=()
      continue
    fi
    # the person's answer is written only at its own stop, so never while a gate is out or before one is due
    if (( answered )) && [[ "$step" == "stop "* || "$step" == "run complete" ]]; then
      [[ "$step" == "stop answer" ]] || { echo "sprint close: --answer is for the stop after two evaluator fails; this run is at '$step': nothing written" >&2; return 1; }
      _close_answer_record "$answer" || return 1
      answered=0; continue
    fi
    [[ "$step" != "$last" ]] || { echo "sprint close: '$step' ran and nothing changed: run it by hand to see why (sprint next $id)" >&2; return 1; }
    last="$step"
    rc=0
    case "$step" in
      "stop close-question") cmd_ask_close "$id"; return 1 ;;
      "stop waiting "*) _close_stop_waiting "${step##* }"; return ;;
      "stop commit")
        echo "sprint close: stop — commit these first (stage each by path), then run sprint close $id"
        printf '%s\n' "$CLOSE_DIRTY"; return 0 ;;
      "stop checks "*) _close_stop_checks "${step##* }"; return 0 ;;
      "stop gate "*) _close_stop_gate "${step##* }"; return ;;
      "stop findings")
        local after="fix, commit"
        # with no git canon cannot see a fix: the person's session removes the recorded report, and the next run dispatches again
        _close_has_git || after="fix, then remove that report"
        echo "sprint close: stop — the evaluator did not pass ($(gate_verdict evaluator "$CLOSE_TDIR/eval-report.md")). Read $CLOSE_TDIR/eval-report.md, $after, then run sprint close $id"
        return 0 ;;
      "stop answer")
        echo "sprint close: stop — the evaluator failed twice on this ticket. If the same criterion failed twice, ask the person whether it is wrong before a third run."
        echo "On their answer: sprint close $id --answer \"<their words>\""
        return 0 ;;
      "stop budget")
        echo "sprint close: stop — the evaluator failed 3 times: the retry budget is used up. Diagnose the root cause with the person, or set eval_override: true with a dated waiver."
        return 0 ;;
      "stop second-eval")
        echo "sprint close: stop — a second evaluator is due on $CLOSE_SECOND. By hand (complete.md \"Second evaluator\"):"
        echo "  sprint gate-prompt $id evaluator2, then dispatch canon-evaluator on $CLOSE_SECOND with it"
        echo "  sprint gate-snapshot post $CLOSE_TDIR/gate-snapshot.txt, then sprint subagent-log --agent-id <its run-id> --agent-type evaluator2"
        echo "  sprint eval-compare $id (show the person), then sprint wrapup-row $id second-eval ran \"<model>; Disagreements: <n>; <what they decided>\""
        echo "Then: sprint close $id"
        return 0 ;;
      "stop testcmd") _close_say_testcmd; return 0 ;;
      "stop summary") _close_stop_summary; return 0 ;;
      "skip "*)
        local gate why
        read -r _ gate why <<< "$step"
        case "$why" in
          removed) why="$PIPELINE_REMOVED_PHRASE" ;;
          md-only) why="every changed file is *.md" ;;
          no-user-docs) why="no user-facing doc changed" ;;
          no-skill) why="no skill or gate agent changed (tools/skill-eval-scope.sh)" ;;
          no-logic) why="no logic files changed" ;;
          no-python3) why="no pyth""on3" ;;   # the interpreter's name as data: this row text runs nothing
        esac
        _close_sprint wrapup-row "$id" "$gate" skipped "$why" || { _close_fail "wrapup-row $gate" $?; return 1; } ;;
      "run gate-done "*)
        _close_sprint gate-done "$id" "${step##* }" || {
          _close_fail "gate-done ${step##* }" $? || true   # the hint below must still print under errexit
          local snap="$CLOSE_TDIR/gate-snapshot.txt" rep; rep="$CLOSE_TDIR/$(gate_report "${step##* }")"
          # t-3208: gate-done writes .checked only once the comparison passed; without it the snapshot is the recovery record
          if [[ -f "$snap" && "$(cat "$snap.checked" 2>/dev/null)" != "$(cksum < "$snap")" ]]; then
            echo "The snapshot comparison did not pass: show this to the person, with the recovery hash; only after they say so remove $rep and $snap, then run sprint close $id" >&2
          else
            echo "To dispatch the ${step##* } again instead: remove $rep and $snap, then run sprint close $id" >&2
          fi
          return 1; }
        # advisory, so it stops once: the gate is recorded and the next run goes on
        if [[ "${step##* }" == reviewer && "$(gate_verdict reviewer "$CLOSE_TDIR/review-notes.md")" == NO ]]; then
          echo "sprint close: stop — the reviewer said NO (advisory). Read $CLOSE_TDIR/review-notes.md, fix what you accept and commit, then run sprint close $id"
          (( ! ${#rows[@]} )) || echo "No row was written: send --row again with that call."
          return 0
        fi ;;
      "run pre-gate")
        out="$(_close_sprint pre-gate-check "$id" 2>&1)" || rc=$?
        printf '%s\n' "$out"
        (( rc == 0 )) || { _close_fail pre-gate-check "$rc"; return 1; }
        if grep -qE 'switches to the Close model|Fresh session:' <<< "$out"; then
          echo "sprint close: stop — end your turn now; then run sprint close $id"; return 0
        fi ;;
      "run fast-evidence")
        # with no scripts/test.sh the narrowed run cannot exist: the project's full-suite stamp is the fast evidence
        [[ -f "$CLOSE_REPO/scripts/test.sh" ]] || { _close_say_testcmd; return 0; }
        _close_sprint fast-evidence "$id" || { _close_fail fast-evidence $?; return 1; } ;;
      "run test-stamp")
        echo "sprint close: stamping the full suite (several minutes; run sprint close in the background if your tool has a time limit)"
        _close_sprint evidence stamp "$id" test-sh --clean-copy -- scripts/test.sh || { _close_fail "the full-suite stamp" $?; return 1; } ;;
      "run tick") _close_tick 1 >/dev/null || { _close_fail tick $?; return 1; } ;;
      "run summary") _close_summary "$CLOSE_REMOVED" || { _close_fail summary $?; return 1; } ;;
      "run learn")
        "$TKT_BIN" learn "$id" || { _close_fail "tkt learn" $?; return 1; }
        { wt_write_ok "$CLOSE_TDIR/close-learned" && : > "$CLOSE_TDIR/close-learned"; } || { _close_fail "the tkt learn mark" $?; return 1; } ;;
      "run complete")
        _close_sprint complete "$id" || { rc=$?; echo "sprint close: sprint complete refused (above): fix it, then run sprint close $id" >&2; return "$rc"; }
        return 0 ;;
      *) echo "sprint close: canon-go gave a step this install does not know: $step (run canon update)" >&2; return 1 ;;
    esac
  done
}
