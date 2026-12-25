#!/usr/bin/env bash
# pre-gate-check.sh <ticket-id> — t-014f: cheap deterministic checks on the sprint's changed files, stamped as
# evidence before any gate is dispatched, so the evaluator reads the result instead of rediscovering it.
#   Runs shellcheck (warning severity and up: info notes such as SC1091 must not refuse a close) on changed .sh, node --check on changed .js, go vet on the changed Go packages. A failing tool exits
#   non-zero (the stamped log then ends `exit 1`, which `sprint check-evidence` refuses). A MISSING tool is never a
#   pass: the line says `<tool> skipped | no <tool>`.
#   A project with tests/gate-cases/ also runs the gate eval set (gate-cases.sh run) and says `gate cases N/N`; a failing case is non-zero (t-2178).
#   t-9a2b: also advisory, `go-checks ok (<tools that ran>)|findings (advisory)|skipped`: tools/go-checks.sh (staticcheck + gosec) on the changed Go packages.
#   Advisory only (never a refusal): symbols declared in a changed file and referenced nowhere (dead-code-scan.sh
#   --changed), and every changed file the scan cannot read ("not scanned").
#   t-835f: also advisory, a `size` field: `planned N files, changed M, +A/-D` from the same diff, with `unplanned:` (a changed file plan.md's
#   `## Files` does not name; a `dir/` entry names all under it), `large:` / `total` (net lines over tools/size-caps.tsv) and `no test:` (a new
#   non-doc file when the diff holds no test file). Line count is not quality, so it never changes the exit code.
#   t-c8c6: also advisory, a `path forms` field: added shell lines outside platform-lib.sh/ticket-root.sh that write a drive-letter pattern or compare a
#   cygpath -u result inside [ ] / [[ ]] (a second copy of the path rule; compare with canon_same_folder or canon_path_key).
#   t-c2de: also advisory, an `artifacts ok|<n> findings (advisory)|error (advisory)|skipped | <reason>` field: canon-go validate (the
#   artifact schema) on the ticket's folder, its findings printed after the line.
#   t-dc18: also advisory, an `agent files` field naming each changed always-on agent file (rows `agent-file` in size-caps.tsv: CLAUDE.md, AGENTS.md, PROMOTED.md, standards/efficiency.md) with its first added lines, so a deployment note
#   written into an agent-private file is seen at the close instead of after the word cap trips.
# Output: the one stamped line (plus the failing tool's output when a check fails); the full log is
# <tickets dir>/<id>/evidence/pre-gate.log (the checkout's .tickets/, or CANON_TICKETS_DIR when it has none), written through evidence.sh stamp.
# Changed files = committed diff from PRE_GATE_BASE (default: `sprint base-ref`, the merge-base with origin/<default branch>) to HEAD. Complexity is not
# checked: no tool in canon's stack measures it (go vet, shellcheck and node --check do not), and none is added.
set -euo pipefail

_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
# t-99d2: gate_base, the gates' one base rule
source "$SCRIPT_DIR/ticket-root.sh"

# t-835f: is_test_path <path>: a test file by canon's names. Written with a prefix strip, not a `tests/` glob: evidence.sh's scope audit refuses a reader source that builds a suite path at run time.
is_test_path() { [[ "${1#tests/}" != "$1" ]] && return 0; case "$1" in *_test.go|*.test.js|*.spec.js) return 0 ;; esac; return 1; }

# t-e07c: canon_only_file <base> <path>: every commit in base..HEAD that changes the path is canon's own (`chore: canon <ver> install update` or `chore: tkt compact`), so it is not an unplanned change.
canon_only_file() {
  local subj seen=0
  while IFS= read -r subj; do
    seen=1
    [[ "$subj" =~ ^chore:\ (canon\ .+\ install\ update|tkt\ compact)$ ]] || return 1
  done < <(git log --format=%s "$1"..HEAD -- "$2" 2>/dev/null)
  (( seen ))
}

# t-835f: size_report <base> prints the `size (advisory)` text. Flags are advisory; a missing plan, limit table or diff says skipped, never a pass.
size_report() {
  local base="$1" root td plan sect fnet tnet a d f n=0 m=0 ta=0 tdl=0 dirs="" tok planned unp="" nu=0 large="" newsrc="" nn=0 hastest=0 st flags
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "size: skipped | not a git checkout"; return; }
  td="$root/.tickets"; [[ -d "$td" ]] || td="${CANON_TICKETS_DIR-}"
  plan="$td/${PRE_GATE_ID-}/plan.md"
  [[ -n "${PRE_GATE_ID-}" && -f "$plan" ]] || { echo "size: skipped | no plan.md"; return; }
  fnet="$(awk -F'\t' '$1=="file-net" { print $2 }' "$SCRIPT_DIR/size-caps.tsv" 2>/dev/null)"
  tnet="$(awk -F'\t' '$1=="total-net" { print $2 }' "$SCRIPT_DIR/size-caps.tsv" 2>/dev/null)"
  [[ "$fnet" =~ ^[0-9]+$ && "$tnet" =~ ^[0-9]+$ ]] || { echo "size: skipped | no limits in size-caps.tsv"; return; }
  sect="$(awk '/^## Files/ { on = 1; next } /^## / { on = 0 } on' "$plan")"
  while IFS= read -r tok; do [[ "$tok" == */ ]] && dirs+="$tok"$'\n'; done < <(tr -s ' ;,`\t\r' '\n' <<<"$sect")
  while IFS=$'\t' read -r a d f; do
    [[ -n "$f" && "$f" != .tickets/* ]] || continue
    [[ "$a" =~ ^[0-9]+$ ]] || { a=0; d=0; }
    m=$((m + 1)); ta=$((ta + a)); tdl=$((tdl + d)); planned=0
    [[ "$sect" == *"$f"* ]] && planned=1
    while IFS= read -r tok; do [[ -n "$tok" && "$f" == "$tok"* ]] && planned=1; done <<<"$dirs"
    canon_only_file "$base" "$f" && planned=1   # t-e07c
    if ((planned)); then n=$((n + 1)); else nu=$((nu + 1)); ((nu > 8)) || unp+=" $f"; fi
    ((a - d > fnet)) && large+=" $f +$((a - d))"
    ! is_test_path "$f" || hastest=1
  done < <(git -c core.quotePath=false diff --numstat --no-renames "$base" HEAD)
  while IFS=$'\t' read -r st f; do
    [[ "$st" == A && "$f" != .tickets/* ]] || continue
    [[ "$f" == *.md ]] && continue; ! is_test_path "$f" || continue
    nn=$((nn + 1)); ((nn > 8)) || newsrc+=" $f"
  done < <(git -c core.quotePath=false diff --name-status --no-renames "$base" HEAD)
  flags=""
  ((nu)) && flags+="; unplanned:$unp$( ((nu > 8)) && echo " +$((nu - 8)) more")"
  [[ -z "$large" ]] || flags+="; large:$large"
  ((ta - tdl > tnet)) && flags+="; total +$((ta - tdl))"
  ((nn && !hastest)) && flags+="; no test:$newsrc$( ((nn > 8)) && echo " +$((nn - 8)) more")"
  echo "size (advisory): planned $n files, changed $m, +$ta/-$tdl${flags:-; flags none}"
}

# t-dc18: agent_file_report <base> prints the `agent files (advisory)` text: each changed file the `agent-file` rows of size-caps.tsv watch (a name with a `/` matches that path, a bare name at any depth), with +A/-D and its first 3 added lines (80 characters each, control characters such as an escape sequence replaced by a space: the lines are repo text and reach the terminal). Advisory: the reviewer judges, a missing row says skipped, never none.
agent_file_report() {
  local base="$1" names w a d f ln n=0 k out="" hit
  names="$(awk -F'\t' '$1=="agent-file" && $2!="" { print $2 }' "$SCRIPT_DIR/size-caps.tsv" 2>/dev/null)"
  [[ -n "$names" ]] || { echo "agent files: skipped | no agent-file rows in size-caps.tsv"; return; }
  while IFS=$'\t' read -r a d f; do
    [[ -n "$f" ]] || continue
    hit=0
    while IFS= read -r w; do [[ "$f" == "$w" || ( "$w" != */* && "$f" == */"$w" ) ]] && hit=1; done <<<"$names"
    ((hit)) || continue
    [[ "$a" =~ ^[0-9]+$ ]] || { a=0; d=0; }
    n=$((n + 1)); ((n > 8)) && continue
    out+="; $f +$a/-$d"; k=0
    while IFS= read -r ln; do
      [[ -n "${ln//[[:space:]]/}" ]] || continue
      k=$((k + 1)); ((k > 3)) && continue
      out+=" \"${ln:0:80}\""
    done < <(git --literal-pathspecs -c core.quotePath=false diff -U0 --no-renames "$base" HEAD -- "$f" | awk '/^@@/ { h = 1; next } h && /^\+/ { l = substr($0, 2); gsub(/[[:cntrl:]]/, " ", l); print l }')
    ((k > 3)) && out+=" +$((k - 3)) more"
  done < <(git -c core.quotePath=false diff --numstat --no-renames "$base" HEAD)
  ((n > 8)) && out+="; +$((n - 8)) more files"
  echo "agent files (advisory): $([[ -n "$out" ]] && echo "${out#; }" || echo none)"
}

# t-c8c6: path_forms_report <base> prints the `path forms (advisory)` text: each added shell line (a .sh/.bash file, or a file with no extension whose first
# line is a sh shebang) outside the owners of the path rule (tools/platform-lib.sh: canon_path_key, canon_same_folder; tools/ticket-root.sh) that writes a
# drive-letter pattern ([A-Za-z]:) or compares a `cygpath -u` result inside a test bracket (an assignment is a conversion, not named). Such a line is usually a second copy of the rule: compare through
# canon_same_folder or canon_path_key instead. A conversion for a native program is fine; the reviewer judges, so it never changes the exit code.
PATH_FORM_OWNERS="tools/platform-lib.sh tools/ticket-root.sh"
# t-c2de: artifacts_report sets art_line (the `artifacts` field) and art_out (the findings, or validate's error): the artifact schema
# (canon-go validate) on the ticket's folder. Advisory: a finding or an error never changes the exit code.
artifacts_report() {
  local root td b out vrc=0
  art_line=""; art_out=""
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
  td="$root/.tickets"; [[ -n "$root" && -d "$td" ]] || td="${CANON_TICKETS_DIR-}"
  [[ -n "${PRE_GATE_ID-}" && -n "$td" && -d "$td/$PRE_GATE_ID" ]] || { art_line="artifacts skipped | no ticket dir"; return; }
  b="$(board_has 'validate <ticket dir')" || { art_line="artifacts skipped | canon-go has no validate"; return; }
  out="$("$b" validate "$td/$PRE_GATE_ID" 2>&1 </dev/null)" || vrc=$?
  case "$vrc" in
    0) art_line="artifacts ok" ;;
    1) art_line="artifacts $(grep -c . <<<"$out") findings (advisory)"; art_out="$out" ;;
    *) art_line="artifacts error (advisory)"; art_out="$out" ;;
  esac
}

# t-7f89: callers_report <base> sets cal_line (the `callers` field) and cal_out (the list, at most 60 lines): what else uses the changed
# names (tools/callers.sh). Advisory: a failed run says the list is missing and never changes the exit code.
callers_report() {
  local root td out args=(--base "$1" --head HEAD)
  cal_out=""
  root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
  td="$root/.tickets"; [[ -n "$root" && -d "$td" ]] || td="${CANON_TICKETS_DIR-}"
  [[ -z "${PRE_GATE_ID-}" || -z "$td" || ! -d "$td/$PRE_GATE_ID" ]] || args+=(--tsv "$td/$PRE_GATE_ID/evidence/callers.tsv")
  if ! out="$(bash "$SCRIPT_DIR/callers.sh" "${args[@]}" 2>&1)"; then cal_line="callers (advisory): the list is missing (${out##*$'\n'})"; return; fi
  cal_line="callers (advisory): ${out%%$'\n'*}"; cal_line="${cal_line/callers: /}"
  [[ "$out" != *$'\n'* ]] || cal_out="$(awk 'NR <= 60 { print } END { if (NR > 60) print "  ... " NR - 60 " more lines: sprint callers prints them all" }' <<<"$out")"
}

path_forms_report() {
  local base="$1" f hits="" n=0 h
  while IFS= read -r f; do
    [[ -n "$f" && " $PATH_FORM_OWNERS " != *" $f "* ]] || continue
    is_test_path "$f" && continue; case "$f" in .tickets/*) continue ;; *.sh|*.bash) ;; *) [[ "${f##*/}" != *.* && -n "$(git show "HEAD:$f" 2>/dev/null | sed -n '1{/^#!.*sh/p;}')" ]] || continue ;; esac
    while IFS= read -r h; do
      n=$((n + 1)); ((n <= 8)) && hits+=" $f:$h"
    done < <(git --literal-pathspecs -c core.quotePath=false diff -U0 --no-renames "$base" HEAD -- "$f" | awk '
      /^@@/ { split($3, a, ","); ln = substr(a[1], 2) + 0; next }
      /^\+\+\+/ { next }
      /^\+/ { l = substr($0, 2); t = l; sub(/^[[:space:]]+/, "", t)
              if (t !~ /^#/ && (l ~ /\[[A-Za-z]-[A-Za-z]([A-Za-z]-[A-Za-z])?\]:/ || l ~ /\[[^]]*(==?|!=)[^]]*cygpath -u|\[[^]]*cygpath -u[^]]*(==?|!=)/)) print ln
              ln++; next }')
  done < <(git -c core.quotePath=false diff --name-only --diff-filter=d --no-renames "$base" HEAD)
  ((n > 8)) && hits+=" +$((n - 8)) more"
  echo "path forms (advisory):${hits:- none}"
}

# t-5ed4: changelog_report <base> prints the `changelog (advisory)` text, only in canon's repo (HEAD tracks scripts/changelog-release.sh) and
# only when the sprint's diff changes CHANGELOG.md: there a sprint writes changelog.d/<id>.md, so two tickets never conflict on one file.
changelog_report() {
  git cat-file -e "HEAD:scripts/changelog-release.sh" 2>/dev/null || return 0
  git diff --quiet --no-renames "$1" HEAD -- CHANGELOG.md && return 0
  echo " | changelog (advisory): CHANGELOG.md changed; write the entry as changelog.d/${PRE_GATE_ID:-<id>}.md instead (the release builds the section)"
}

run_checks() {
  local base files f line="pre-gate" fails="" adv="" out rc=0 sc=() nd=() gd=() d
  if [[ -n "${PRE_GATE_BASE-}" ]]; then base="$PRE_GATE_BASE"
  else base="$(gate_base .)" || { echo "pre-gate: no git baseline ($base); set PRE_GATE_BASE" >&2; return 2; }   # t-99d2
  fi
  files="$(git -c core.quotePath=false diff --name-only --diff-filter=d "$base" HEAD | grep -v '^\.tickets/' || true)"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    case "$f" in
      *.sh|*.bash) sc+=("$f") ;;
      *.js|*.mjs|*.cjs) nd+=("$f") ;;
      *.go) d="$(dirname "$f")"; [[ " ${gd[*]-} " == *" $d "* ]] || gd+=("$d") ;;
    esac
  done <<<"$files"

  if ((${#sc[@]})); then
    if command -v shellcheck >/dev/null 2>&1; then
      if out="$(shellcheck -x -S warning "${sc[@]}" 2>&1)"; then line+=" | shellcheck ${#sc[@]} ok"
      else line+=" | shellcheck FAIL"; fails+="$out"$'\n'; rc=1; fi
    else line+=" | shellcheck skipped | no shellcheck"; fi
  fi
  if ((${#nd[@]})); then
    if command -v node >/dev/null 2>&1; then
      local bad=0
      for f in "${nd[@]}"; do out="$(node --check "$f" 2>&1)" || { bad=1; fails+="$out"$'\n'; }; done
      if ((bad)); then line+=" | node --check FAIL"; rc=1; else line+=" | node --check ${#nd[@]} ok"; fi
    else line+=" | node --check skipped | no node"; fi
  fi
  if ((${#gd[@]})); then
    if command -v go >/dev/null 2>&1; then
      local bad=0 mod rel lint=0 lbad=0 lmods=() lpkgs=() i ran
      for d in "${gd[@]}"; do
        mod="$d"; while [[ "$mod" != . && ! -f "$mod/go.mod" ]]; do mod="$(dirname "$mod")"; done
        [[ -f "$mod/go.mod" ]] || continue
        rel="./${d#"$mod"/}"; [[ "$d" == "$mod" ]] && rel=.
        out="$(cd "$mod" && go vet "$rel" 2>&1)" || { bad=1; fails+="$out"$'\n'; }
        lmods+=("$mod"); lpkgs+=("$rel")
      done
      if ((bad)); then line+=" | go vet FAIL"; rc=1; else line+=" | go vet ${#gd[@]} pkg ok"; fi
      # t-9a2b: staticcheck + gosec through go-checks.sh (the module's .gosec-excludes), advisory: a finding never changes rc.
      # Checked here, not by go-checks' exit, since a run with both tools missing also exits 0.
      if ! type -P staticcheck >/dev/null && ! type -P gosec >/dev/null; then line+=" | go-checks skipped | no staticcheck/gosec"
      elif ((${#lmods[@]})); then
        for i in "${!lmods[@]}"; do
          lint=1; out="$("$SCRIPT_DIR/go-checks.sh" "${lmods[$i]}" "${lpkgs[$i]}" 2>&1)" || { lbad=1; adv+="$out"$'\n'; }
        done
        # t-2800: say which linters ran, so one missing tool is not read as both clean
        ran="staticcheck + gosec"; type -P staticcheck >/dev/null || ran="gosec only"; type -P gosec >/dev/null || ran="staticcheck only"
        if ((lbad)); then line+=" | go-checks findings (advisory)"; elif ((lint)); then line+=" | go-checks ok ($ran)"; fi
      fi
    else line+=" | go vet skipped | no go"; fi
  fi

  # t-2178: the gate eval set. A project with tests/gate-cases/ runs it here, before any gate: a guard that stopped catching its recorded miss fails the close.
  local gcroot gc gcrc=0 gsum gskip
  gcroot="$(git rev-parse --show-toplevel 2>/dev/null)" || gcroot=""
  if [[ -n "$gcroot" && -d "$gcroot/tests/gate-cases" ]]; then
    gc="$(GATE_CASES_DIR="$gcroot/tests/gate-cases" "$SCRIPT_DIR/gate-cases.sh" run 2>&1)" || gcrc=$?
    gsum="$(sed -n 's/^gate cases: \([0-9]*\) of \([0-9]*\) pass.*/\1\/\2/p' <<<"$gc" | tail -n 1)"   # the summary is the last such line: a failing case's own output may print one
    gskip="$(sed -n 's/^gate cases: .*, \([0-9]*\) skipped$/\1/p' <<<"$gc" | tail -n 1)"
    [[ -z "$gskip" ]] || gsum+=" (${gskip} skipped)"
    if ((gcrc)); then line+=" | gate cases FAIL ${gsum:-?}"; fails+="$gc"$'\n'; rc=1; else line+=" | gate cases ${gsum:-?}"; fi
  fi

  # t-91da: a project's fast pin suites, listed one `scripts/test.sh --list` label per line in tests/pre-gate-suites.txt, run in ONE
  # `scripts/test.sh --only` call before any stamp: a branch's own cap, lint or doc-parity slip fails here in seconds, not in a 7-minute
  # full stamp (four such re-stamps on 2026-11-20). No file: no step. A list with no runner fails loudly; a list with no label is a note.
  local plist plabels=() pl pout prc=0 punk
  if [[ -n "$gcroot" && -f "$gcroot/tests/pre-gate-suites.txt" ]]; then
    plist="$gcroot/tests/pre-gate-suites.txt"
    while IFS= read -r pl || [[ -n "$pl" ]]; do
      pl="${pl%%#*}"; pl="$(printf '%s' "$pl" | tr -d '[:space:]')"
      [[ -n "$pl" ]] && plabels+=(--only "$pl")
    done < "$plist"
    if [[ ${#plabels[@]} -eq 0 ]]; then line+=" | pins none listed"
    elif [[ ! -f "$gcroot/scripts/test.sh" ]]; then line+=" | pins FAIL (no scripts/test.sh)"; fails+="pre-gate: tests/pre-gate-suites.txt lists suites but $gcroot/scripts/test.sh does not exist"$'\n'; rc=1
    else
      pout="$(cd "$gcroot" && bash scripts/test.sh "${plabels[@]}" 2>&1)" || prc=$?
      if (( prc == 0 )); then line+=" | pins $(( ${#plabels[@]} / 2 )) ok"
      else
        punk="$(sed -n '/^test\.sh: --only .* is not a suite label/{s/^test\.sh: --only \(.*\) is not a suite label.*/\1/p;q;}' <<<"$pout")"; punk="$(printf '%s' "$punk" | LC_ALL=C tr -c 'A-Za-z0-9._/-' '?')"
        if (( prc == 2 )) && [[ -n "$punk" ]]; then line+=" | pins FAIL (unknown label $punk)"; else line+=" | pins FAIL"; fi
        fails+="$pout"$'\n'; rc=1
      fi
    fi
  fi

  # Advisory: dead code in changed files (declarations from them, references from every tracked file).
  local args=() scan dead="" ns=""
  while IFS= read -r f; do [[ -n "$f" ]] && args+=(--changed "$f"); done <<<"$files"
  if ((${#args[@]})); then
    scan="$("$SCRIPT_DIR/dead-code-scan.sh" "${args[@]}" 2>/dev/null)" || scan=""
    dead="$(awk -F'\t' '$1=="DEAD" { if (++n <= 8) l = l (l == "" ? "" : " ") $2 ":" $3 } END { if (n > 8) l = l " +" (n - 8) " more"; if (l != "") print l }' <<<"$scan")"
    ns="$(sed -n 's/^# not scanned: //p' <<<"$scan")"
  fi
  line+=" | dead code (advisory): ${dead:-none} | not scanned: ${ns:-none}"
  line+=" | $(size_report "$base")"
  line+=" | $(agent_file_report "$base")"
  line+=" | $(path_forms_report "$base")"
  local art_line art_out
  artifacts_report
  line+=" | $art_line"
  local cal_line cal_out
  callers_report "$base"
  line+=" | $cal_line"
  line+="$(changelog_report "$base")"
  printf '%s\n' "$line"
  [[ -z "$fails" ]] || printf '%s' "$fails"
  [[ -z "$adv" ]] || printf 'go-checks (advisory):\n%s' "$adv"
  [[ -z "$art_out" ]] || printf 'artifacts (advisory):\n%s\n' "$art_out"
  [[ -z "$cal_out" ]] || printf 'callers (advisory):\n%s\n' "$cal_out"
  return "$rc"
}

if [[ "${1-}" == --run ]]; then run_checks; exit $?; fi

id="${1-}"
[[ "$id" =~ ^t-[a-z0-9]{4}$ ]] || { echo "usage: pre-gate-check.sh <ticket-id>" >&2; exit 2; }
export PRE_GATE_ID="$id"
set +e; msg="$("$SCRIPT_DIR/evidence.sh" stamp "$id" pre-gate -- bash "$SCRIPT_DIR/pre-gate-check.sh" --run 2>&1)"; rc=$?; set -e
# 125 or 2 from evidence.sh itself (a refusal, a missing ticket): nothing was stamped, say why.
if [[ $rc -eq 125 || ( $rc -eq 2 && "$msg" != "evidence: wrote "* ) ]]; then printf '%s\n' "$msg" >&2; exit "$rc"; fi
# Show the stamped result: everything between the three header lines and the final `exit` line. The log's path is evidence.sh's to name (it honours
# CANON_TICKETS_DIR, so a land worktree or a plain clone with no .tickets/ of its own stamps into the project's): read it from its own line, never recompute it.
log="$(awk '/^evidence: wrote / { sub(/^evidence: wrote /, ""); sub(/ \(HEAD [^)]*\)$/, ""); print; exit }' <<<"$msg")"
if [[ -z "$log" || ! -f "$log" || ! -r "$log" ]]; then echo "pre-gate-check: stamped, but evidence.sh did not name a readable log: $msg" >&2; exit "$rc"; fi
sed -e '1,3d' -e '$d' "$log"
grep "^evidence: canon's own setup lines" <<<"$msg" || true   # t-e9aa: why a tree with canon's own ignore lines counted as clean
# t-985c: the close began. Once per sprint (a re-run after a fix must not move the Sprint progress card back from a later gate): only when
# the activity log has no close.started for this ticket since its newest sprint.started. The project is the ticket folder's grandparent, as
# gate-snapshot.sh's events: a land worktree or a clone stamps into the project's .tickets/. Observer-only: never changes the exit.
tdir="$(dirname "$(dirname "$log")")"
if ! close_started_since_start "$id"; then canon_event close.started sprint "$(dirname "$(dirname "$tdir")")" "ticket=$id" || true; fi
exit "$rc"
