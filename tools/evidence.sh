#!/usr/bin/env bash
# evidence.sh — builder evidence a gate can check instead of re-running (t-e3cd).
#   evidence.sh stamp <ticket-id> <name> -- <command...>
#   evidence.sh check <ticket-id> [<graded-head>] [--tsv]
#   evidence.sh scope-audit      (t-29ee) exit 1 and name the lines when a source of a log's scope builds a suite path at run time
# stamp runs the command and writes .tickets/<id>/evidence/<name>.log: line 1 `HEAD <sha> <UTC time>`, line 2 `$ <command>`, line 3
# `# on <machine>; bash <x.y.z>` (t-c542: `canon-go machine`, e.g. "macOS 26.1, Darwin 25.1.0, arm64, 10 cores, 32 GB", else
# `uname -srm` when the board binary is missing or older; t-a83a: the machine, never its hostname; the bash running this script, which a `bash <script>` command
# also uses, not a shebang's own interpreter), the combined output, and a last line `exit <rc>` (never the command's own output: ours is
# appended after it). It exits with the command's own code.
# t-c923: stamping mutant-sweep, test-sh or board-spec while the ticket has no review-notes.md prints one advisory line on stderr (never in the log): the reviewer's fixes would make it stale.
# It refuses, running nothing and writing nothing, with 125 (like `timeout`, so a command's own exit 2 is not mistaken for a refusal) when
# tracked files are modified (a stamp names the commit that was tested, so the tree must BE that commit; untracked files, .tickets/ and
# the evidence-neutral close-time docs below are ignored), and again, writing nothing, if tracked files changed while the command ran.
# check classifies every evidence/*.log (top level only: subfolders hold history) against a graded head (default HEAD), one line each:
#   fresh <file> exit=<N>      line 1 is exactly `HEAD <sha> <time>` (nothing after the time) and the sha is the graded head or an ancestor with no
#                              tracked file changed since, committed or not, other than the evidence-neutral paths below
#   covered <file> exit=<N>    t-a3d7: a tests/run-board-spec.sh log whose reports sit in a folder inside this evidence/ dir, stale only because
#                              tests/board-spec-baseline.json changed since, that ended in exit 0 or 1 (the guard's verdict; 2 is the
#                              runner's own failure: the tree moved or a process leaked), and re-judged at the graded head by a fresh exit-0 log of
#                              `node tests/board-spec-guard.js` over exactly those reports, each still matching the sha256 the run log printed
#   covered <file> exit=<N>    t-2ce8: a `scripts/test.sh` full-suite log stale only for registered suite files no other file names (the
#                              map and pins only select suites, so they do not count), and/or
#                              failing only on suites the branch did not change, each re-run by a fresh exit-0 `scripts/test.sh --only` log;
#                              t-ef9c: other changed paths count when covering-suites.sh maps them (no ALL; graded head = clean HEAD; the map,
#                              its reader and the pins unchanged) and those suites plus the pins were re-run; otherwise a `  hint:` names the re-run
#   stale <file> exit=<N>      stamped, but older with such changes, an unknown sha, or not an ancestor
#   unstamped <file> exit=?    anything else: `# HEAD …`, `(uncommitted)`, `+wt`, no line 1, empty, binary, a symlink (never followed)
#   (t-278d) a log stale only for the baseline but not covered gets a `  hint:` line after it with the covered recipe.
# `exit=` is read from the LAST line only. Log content is never echoed beyond the sha, the time, a short sanitized `$` line and, before it,
# ` on: <os>, bash <x.y.z>` from a line 3 `# on …` (sanitized; absent for an older log, whose line is then unchanged). A stamp proves
# freshness, not truth: the evaluator still runs its own floor (eval.md). check exits 0 for any content; 2 for a usage or repository error.
# --tsv (t-bdba) prints each verdict as `<kind><TAB><exit><TAB><file>` with no notes or hints, for a program (the board's Evidence view); a viewer
# is not an agent at work, so it records no work beat.
# CANON_TICKETS_DIR (optional) names the .tickets/ directory to use, for a stamp taken in a plain clone, whose own .tickets/ is not the project's.
set -euo pipefail

# Resolve symlinks so SCRIPT_DIR points to the real file location.
_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$_SOURCE" ]; do
  _DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
  _SOURCE="$(readlink "$_SOURCE")"
  [[ "$_SOURCE" != /* ]] && _SOURCE="$_DIR/$_SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$_SOURCE")" && pwd)"
source "$SCRIPT_DIR/ticket-root.sh"
source "$SCRIPT_DIR/platform-lib.sh"   # machine_line (t-c542)

usage() { echo "usage: evidence.sh stamp <ticket-id> <name> [--clean-copy] -- <command...> | evidence.sh check <ticket-id> [<graded-head>] [--tsv] | evidence.sh fast-labels <ticket-id> | evidence.sh optional-labels <ticket-id> | evidence.sh listed <ticket-id> | evidence.sh listed --base <sha> | evidence.sh precommit -- scripts/test.sh (the pre-commit hook) | evidence.sh stamp-to <log> -- <command...> (evidence-copy.sh --at) | evidence.sh emit-run <pre-commit-in-place|manual> <log> <exit> [only] | evidence.sh scope-audit | evidence.sh neutral" >&2; exit 2; }
refuse() { echo "evidence: $*" >&2; exit 125; }
die() { echo "evidence: $*" >&2; exit 2; }

id_re='^t-[a-z0-9]{4}$'
stamp_re='^HEAD ([0-9a-f]{7,40}) ([0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}(:[0-9]{2})?Z?)$'
STAMP_OPEN=0 HEAVY=""
# stamp_not_written — t-9cc4: evidence.refused for a stamp whose evidence.started is out and whose log was not written (the tree changed while
# it ran, or Ctrl-C or TERM ended it), from write_log's EXIT trap; without it the card would show the step as running. Keeps the exit code.
stamp_not_written() {
  (( STAMP_OPEN )) || return 0
  STAMP_OPEN=0
  canon_event evidence.refused evidence "$proj" "ticket=$id" "name=$name" ${HEAVY:+"heavy=$HEAVY"}
}
exit_re='^exit (0|[1-9][0-9]{0,2})$'
line2_of() { head -c 16384 -- "$1" | LC_ALL=C tr -d '\000' | sed -n '2p' | tr -d '\r'; }   # a longer line 2 is cut, so it parses as nothing
LATE_STAMPS="mutant-sweep test-sh board-spec"   # t-c923: the costly stamps; one taken before the reviewer is stale once its fixes land (t-07b9 measured 6.2 h of 18.8 h)
# t-2ce8: a full-suite log (`scripts/test.sh`, optionally `--jobs N`) and a suite re-run (the same plus one or more `--only <label>`);
# t-b5a6: stamp refuses a full suite under any name but test-sh, the one name the close's test-stamp reads
full_re='^\$ (bash )?(\./)?scripts/test\.sh( --jobs [1-9][0-9]{0,2})?$'
only_re='^\$ (bash )?(\./)?scripts/test\.sh( --jobs [1-9][0-9]{0,2})?( --only [A-Za-z0-9._/-]+)+$'
mode="${1-}"
# t-0fd8: `stamp <id> <name> --clean-copy -- <command...>` stamps in a clean copy of HEAD, made and removed by evidence-copy.sh; t-e398: the
# hand-off waits until the reuse check in stamp mode, so a matching pre-commit run is copied, not re-run
CLEAN_COPY=0
if [[ "$mode" == stamp && "${4-}" == --clean-copy && "${5-}" == -- ]]; then CLEAN_COPY=1; set -- "${@:1:3}" "${@:5}"; fi
[[ "$mode" == stamp || "$mode" == check || "$mode" == fast-labels || "$mode" == listed || "$mode" == optional-labels || "$mode" == scope-audit || "$mode" == neutral || "$mode" == precommit || "$mode" == stamp-to || "$mode" == keep || "$mode" == emit-run ]] || usage
shift
id="" LISTED_BASE=""
if [[ "$mode" == scope-audit || "$mode" == neutral ]]; then
  [[ $# -eq 0 ]] || usage
elif [[ "$mode" == listed && "${1-}" == --base ]]; then   # t-e2cf: the board runner knows the base it was given, not a ticket
  [[ $# -eq 2 && "$2" =~ ^[0-9a-f]{40,64}$ ]] || usage
  LISTED_BASE="$2"; shift 2
elif [[ "$mode" != precommit && "$mode" != stamp-to && "$mode" != keep && "$mode" != emit-run ]]; then   # t-e398: the id-less modes parse their own arguments below
  [[ $# -ge 1 && "${1-}" =~ $id_re ]] || usage
  id="$1"; shift
fi
TSV=0
if [[ "$mode" == check && $# -gt 0 && "${!#}" == --tsv ]]; then TSV=1; set -- "${@:1:$#-1}"; fi
# nocache <why> — t-e398: `precommit` could not run the command at all; the hook reads this last line and runs the suite in place
nocache() { echo "not cached: $*"; exit 125; }

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
if ! git -C "$root" rev-parse --verify -q HEAD >/dev/null 2>&1; then
  [[ "$mode" != precommit ]] || nocache "no commit yet"
  die "this repository has no commit yet"
fi
if [[ "$mode" != scope-audit && "$mode" != neutral && "$mode" != precommit && "$mode" != stamp-to && "$mode" != keep && "$mode" != emit-run && -z "$LISTED_BASE" ]]; then
  (( TSV )) || "$SCRIPT_DIR/work-beat" touch || true   # t-187e
  tdir="${CANON_TICKETS_DIR:-$(tickets_dir)}"   # a plain clone has its own empty .tickets/: point this at the project's, and the stamp still names the clone's HEAD
  [[ -d "$tdir/$id" && ! -L "$tdir/$id" ]] || die "no ticket folder $id under $tdir"
  edir="$tdir/$id/evidence"
fi

# Evidence-neutral paths (t-a3d7): written at close, and read by no test (tests/evidence.sh greps the suite to prove it), so a change to
# them cannot change what a stamped command saw. Repo root only. Narrower than the stale-eval guard's late-doc list in tools/sprint on
# purpose: tests read the root AGENTS.md and CLAUDE.md, and dist/ holds built binaries. Also skills/<name>/evals/history.jsonl (t-0b14):
# the skill-eval gate appends a pass rate after the full-suite stamp; the glob is exactly three segments, so evals.json and SKILL.md stay in.
NEUTRAL=(':(exclude).tickets' ':(exclude,literal)LEARNINGS.md' ':(exclude,literal)LEARNINGS-archive.md' ':(exclude,literal)DECISIONS.md'
  ':(exclude,literal)DECISIONS-archive.md' ':(exclude,literal)HANDOFF.md' ':(exclude,literal)PROMOTED.md' ':(exclude,literal).claude/subagent-runs.jsonl'
  ':(exclude,glob)skills/*/evals/history.jsonl')
# `evidence.sh neutral` prints the pathspecs one per line: the one owner, read by `sprint check-evidence` for the manual-QA record (t-aa24).
[[ "$mode" != neutral ]] || { printf '%s\n' "${NEUTRAL[@]}"; exit 0; }
tracked_changed() {   # the tracked paths (worktree or index) that differ from HEAD, outside the evidence-neutral paths
  git -C "$root" -c core.quotepath=off diff --no-renames --name-only HEAD -- . "${NEUTRAL[@]}" 2>/dev/null
}
# t-e9aa: canon's own setup lines in a repo-root .gitignore/.gitattributes (skills add, the worktree link) are not a change: they stopped the
# close's first stamp twice on the VM. Exactly canon's edit only (canon_drop_setup_edits, ticket-root.sh); a failed git call counts as dirty.
tracked_dirty() {
  local c; c="$(tracked_changed)" || return 0
  [[ -n "$(printf '%s\n' "$c" | canon_drop_setup_edits "$root" HEAD)" ]]
}
# canon_setup_notes — t-e9aa: the stderr line for each repo-root file whose only change is canon's own setup edit (the stamp still goes ahead).
canon_setup_notes() {
  local c kept f; c="$(tracked_changed)" || return 0; kept="$(printf '%s\n' "$c" | canon_drop_setup_edits "$root" HEAD)"
  for f in .gitignore .gitattributes; do
    if [[ $'\n'"$c"$'\n' == *$'\n'"$f"$'\n'* && $'\n'"$kept"$'\n' != *$'\n'"$f"$'\n'* ]]; then
      echo "evidence: canon's own setup lines in $f are uncommitted; they are not part of this stamp (commit them on their own any time)" >&2 || true
    fi
  done
}

# --- t-29ee: the scope of a log -------------------------------------------------------------------------------------------------------
# A log is stale after any non-neutral tracked change, except that a change to a shell suite `tests/<x>.sh` does not matter to a stamped
# command that cannot run it. Only two command shapes are known to read little of the tree, and the rule is conservative: when in doubt
# (any other command, a suite a source of the command names directly or through another suite, a deleted suite, a source that builds a suite
# path at run time) the log stays stale.
#   board spec  `[bash] tests/run-board-spec.sh [plain flags]`   reads the spec, the runner, tests/board-spec-*.js and tools/ (no *.md;
#               t-749b: no tools/**/*_test.go either, which go build never compiles, so a Go-test-only change leaves the log fresh)
#   Go sweep    `mutant-sweep ... --map FILE=go -C tools/canon-go test [plain args] ...` for EVERY map   reads tools/canon-go (no *.md) and each FILE
# The stamped line is %q text from a file an agent can write, so it is only split (never evaluated) and matched strictly.
readers_board() { printf '%s\n' tests/sprint-check-app.spec.js tests/run-board-spec.sh ':(glob)tests/board-spec-*.js' tools ':(exclude,glob)**/*.md' ':(exclude,glob)tools/**/*_test.go'; }
readers_go()    { printf '%s\n' tools/canon-go ':(exclude,glob)**/*.md'; }

# go_test_ok <test command> — 0 only for `go -C tools/canon-go test` with arguments from a short list: package paths inside that module (no `..`
# segment), -v -race -short, -count=N, -timeout D, -run NAME. Anything else is 1: -exec, -toolexec, a second -C, -overlay, -modfile, -o or a shell
# control character can run or read files the Go sources do not name.
go_test_ok() {
  local -a a=(); local i=4 t v
  read -r -a a <<< "$1" || true
  [[ "${a[0]-}" == go && "${a[1]-}" == -C && "${a[2]-}" == tools/canon-go && "${a[3]-}" == test ]] || return 1
  case "$1" in *[\;\&\|\(\)\<\>\$\`]*) return 1 ;; esac
  while (( i < ${#a[@]} )); do
    t="${a[$i]}"; i=$((i + 1))
    case "$t" in
      -v|-race|-short) ;;
      -count=*|-timeout=*) [[ "$t" =~ ^-(count|timeout)=[0-9]+[smh]?$ ]] || return 1 ;;
      -timeout) [[ "${a[$i]-}" =~ ^[0-9]+[smh]?$ ]] || return 1; i=$((i + 1)) ;;
      -run=*|-run)
        if [[ "$t" == -run ]]; then v="${a[$i]-}"; i=$((i + 1)); else v="${t#-run=}"; fi
        v="${v//\\\'/}"   # %q writes a quote as \'
        [[ "$v" =~ ^[A-Za-z0-9_]+$ ]] || return 1 ;;
      ./*) [[ "$t" =~ ^\./[A-Za-z0-9_./-]*$ && "/$t/" != */../* ]] || return 1 ;;
      *) return 1 ;;
    esac
  done
}

# reader_sources <line 2 of a log> prints the pathspecs, one per line, or nothing: then there is no scope.
reader_sources() {
  local c="${1#\$ }" ph=$'\001' t maps=0 want="" bad=0 first rest=1 file
  local -a toks=() files=()
  c="${c//\\ /$ph}"
  read -r -a toks <<< "$c" || true
  [[ ${#toks[@]} -gt 0 ]] || return 0
  first="${toks[0]//$ph/ }"
  if [[ "$first" == bash && ${#toks[@]} -gt 1 ]]; then first="${toks[1]//$ph/ }"; rest=2; fi
  case "$first" in
    tests/run-board-spec.sh|./tests/run-board-spec.sh)
      for t in "${toks[@]:$rest}"; do t="${t//$ph/ }"; t="${t//\\/}"; [[ "$t" =~ ^[A-Za-z0-9_./=,:@%+-]+$ ]] || return 0; done   # %q escapes a comma; an escaped & or quote is still refused
      readers_board; return 0 ;;
    mutant-sweep|tools/mutant-sweep|./tools/mutant-sweep)
      for t in "${toks[@]:1}"; do   # only the flags mutant-sweep takes, each with a plain value: argparse also takes --map=X and abbreviations, which this does not
        t="${t//$ph/ }"
        if [[ -n "$want" ]]; then
          case "$want" in
            map) maps=$((maps + 1)); file="${t%%=*}"; go_test_ok "${t#*=}" || bad=1; [[ "$file" =~ ^[A-Za-z0-9_./-]+$ ]] || bad=1; files+=("$file") ;;
            timeout|jobs) [[ "$t" =~ ^[0-9]+$ ]] || bad=1 ;;
            *) [[ "$t" =~ ^[A-Za-z0-9_./-]+$ ]] || bad=1 ;;   # report, base
          esac
          want=""
        else
          case "$t" in --map) want="map" ;; --timeout) want="timeout" ;; --jobs) want="jobs" ;; --report) want="report" ;; --base) want="base" ;; *) bad=1 ;; esac
        fi
      done
      [[ $maps -gt 0 && $bad -eq 0 && -z "$want" ]] || return 0
      readers_go
      for file in "${files[@]}"; do printf '%s\n' "$file"; done   # a mapped file is mutated and read by its test: in scope itself
      return 0 ;;
  esac
  return 0
}

# computed_suite_refs <tree> <pathspec>... — the lines of the reader sources that glob or build a `tests/` path at run time (`tests/*.sh`, `tests/$x`,
# `tests/"$x"`), which the names found by scope_suites would miss. The lines that only CLASSIFY paths (tools/sprint, tools/tkt, internal/door) are allowed; this file
# names the patterns, runs no suite, and is left out. Text mode (-a): a NUL byte must not hide a line. A name assembled from pieces (`"s"".sh"`, `${n}.sh`)
# is beyond any static scan: that residual risk is accepted, and the evaluator floor and the full suite still run.
computed_suite_refs() {
  local g="$1" out rc=0; shift
  out="$(git -C "$root" grep -a -n -E 'tests/[^[:space:]"'"'"']*[$*?{]|tests/"' "$g" -- "$@" ':(exclude)tools/evidence.sh' 2>/dev/null)" || rc=$?
  if [[ $rc -gt 1 ]]; then echo "git grep failed (exit $rc): the sources could not be read"; return 0; fi   # an unreadable source is not a clean one
  printf '%s\n' "$out" | grep -vF -e 'tests/*|test/*|spec/*' -e 'tests/sprint-check-app.spec.js|tests/run-board-spec.sh|tests/board-spec-*)' \
    -e '{"tests/", "test/", "spec/", "__tests__/"}' -e '{"/tests/", "/test/", "/spec/", "/__tests__/"}' || true   # t-7932: internal/door's test-path rule
}

# scope_audit — `evidence.sh scope-audit`: the offending lines for both shapes at HEAD, exit 1 when there are any. tests/evidence.sh runs it on the real repo.
scope_audit() {
  local kind p bad="" out; local -a rd
  for kind in board go; do
    rd=(); while IFS= read -r p; do rd+=("$p"); done < <(readers_$kind)
    out="$(computed_suite_refs HEAD "${rd[@]}" | LC_ALL=C tr -c '[:print:]\n' '?' | cut -c1-300)"   # repo text: no control byte, no long line
    if [[ -n "$out" ]]; then bad+="$out"$'\n'; fi
  done
  if [[ -n "$bad" ]]; then printf 'scope-audit: a reader source builds a suite path at run time, so an unnamed suite may be run; update the scope rule, then the allow-list in computed_suite_refs:\n%s' "$bad" >&2; return 1; fi
  echo "scope-audit: ok"
}

# gg_words <tree> -- <pathspec>... — sets WORDS to the `<name>.sh` words in those files (text mode, so a NUL byte does not hide a name) and SCOPE_FAIL=1
# when git itself fails (exit above 1; 1 only means no match).
gg_words() {
  local rc=0
  WORDS="$(git -C "$root" grep -a -h -o -E '[A-Za-z0-9_.-]+\.sh' "$@" 2>/dev/null)" || rc=$?
  [[ $rc -le 1 ]] || SCOPE_FAIL=1
  WORDS="$(printf '%s\n' "$WORDS" | sort -u)"
}

# suites_in_words <suite names> — those of them that WORDS (from gg_words) names, one per line
suites_in_words() { printf '%s\n' "$1" | grep -Fx -f <(printf '%s\n' "$WORDS") || true; }

# scope_suites <tree> <pathspec>... — fills SCOPED: the shell suites (basenames in tests/ of that tree) that the reader sources name, and those the
# named suites name in turn, until nothing new is named. A name counts wherever it appears as a word `<name>.sh` (a path, a `source`, a comment):
# over-reading only keeps a log stale. A git error sets SCOPE_FAIL, and then no suite is dropped.
scope_suites() {
  local g="$1" ls all queue next s
  shift
  SCOPED=""
  if ! ls="$(git -C "$root" ls-tree --name-only "$g" tests/ 2>/dev/null)"; then SCOPE_FAIL=1; ls=""; fi
  all="$(printf '%s\n' "$ls" | sed -n 's|^tests/||p' | grep -E '^[A-Za-z0-9_.-]+\.sh$' || true)"
  gg_words "$g" -- "$@"
  queue="$(suites_in_words "$all")"
  while [[ -n "$queue" ]]; do
    SCOPED+="$queue"$'\n'
    next=""
    for s in $queue; do
      gg_words "$g" -- "tests/$s"
      next+="$(suites_in_words "$all")"$'\n'
    done
    queue="$(printf '%s' "$next" | sed '/^$/d' | sort -u | grep -Fvx -f <(printf '%s' "$SCOPED") || true)"
  done
}

if [[ "$mode" == scope-audit ]]; then scope_audit; exit $?; fi

# on_line — a log's line 3: this machine and the bash running this script (t-c542: canon-go machine, else uname), and the folder when the
# command ran below the repo root (t-e84b: `scripts/test.sh` there is another command, so its log never stands in for a root run); a run in
# evidence-copy.sh's clean copy ends `; clean copy`: only that one is known to have needed no untracked or ignored file
on_line() {
  local os in; in="$(git rev-parse --show-prefix 2>/dev/null)" || in="?"
  os="$(machine_line)" && [[ -n "$os" ]] || os="$(uname -srm 2>/dev/null)" || os=unknown
  printf '# on %s; bash %s.%s.%s%s' "${os:-unknown}" "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}" "${BASH_VERSINFO[2]}" "${in:+; in $(printf '%q' "$in")}"
  [[ ! -f "$root/../.canon-clean-copy" ]] || printf '; clean copy'
}

# write_log <log> <command...> — the stamp's writer (t-e398: one owner for `stamp` and the id-less `stamp-to`): runs the command at HEAD and
# writes `HEAD <sha> <time>`, `$ <command>`, `# on <machine>`, its output and `exit N` to a temp file beside <log>, moved over it only
# when HEAD and the tracked files did not move meanwhile. Sets RC and SECS.
write_log() {
  local log="$1" head_sha tmp t0; shift
  head_sha="$(git -C "$root" rev-parse HEAD)"
  tmp="$(mktemp "$(dirname "$log")/.stamp.XXXXXX")"; trap 'rm -f "$tmp"; stamp_not_written' EXIT
  printf 'HEAD %s %s\n$ %s\n%s\n' "$head_sha" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$cmd_text" "$(on_line)" > "$tmp"
  t0=$SECONDS
  set +e; "$@" < /dev/null >> "$tmp" 2>&1; RC=$?; set -e
  SECS=$((SECONDS - t0))
  if tracked_dirty || [[ "$(git -C "$root" rev-parse HEAD)" != "$head_sha" ]]; then
    refuse "tracked files or HEAD changed while the command ran, so the stamp would name a tree that was not tested; nothing was written"
  fi
  if [[ -s "$tmp" && -n "$(tail -c1 "$tmp")" ]]; then printf '\n' >> "$tmp"; fi
  printf 'exit %s\n' "$RC" >> "$tmp"
  [[ ! -f "$root/../.canon-clean-copy" ]] || cp -- "$tmp" "$root/../stamp.log" || true   # t-d729: for `keep`, from this run itself: <log> may be under .tickets/
  chmod 644 "$tmp"; mv -f "$tmp" "$log"; trap - EXIT   # mktemp makes it 0600; the other logs are 0644
  HEAD_SHA="$head_sha"
}

# emit_test_run <trigger> <log> <exit> <tree> <project> <scope> [<ticket> <name>] — t-fe6e: a scripts/test.sh log's run as events: one test.run
# and one test.suite per line of its `== suite times (s), in run order` block (`<seconds> <label>`, ` (failed)` appended for a failed
# suite; any other line is skipped). No block: nothing (another project's test command). A board binary whose `api schema` lacks test.run
# (it predates t-fe6e; `canon-go event` exits 0 whatever it writes) gets one stderr line and no event. Observer-only: always returns 0.
emit_test_run() {
  local trigger="$1" log="$2" rc="$3" tree="$4" p="$5" scope="$6" tk="${7:-}" nm="${8:-}" b sch body total run_id ver n=0 nf=0 t label failed
  local extra=() re='^([0-9]+) ([^ ]+)( \(failed\))?$'
  [[ -f "$log" ]] || return 0
  body="$(awk '/^== suite times \(s\), in run order$/ { on = 1; seen = 1; next } /^== / { on = 0 } on { print } END { if (!seen) exit 3 }' "$log")" || return 0
  b="$(board_bin)"; sch="$("$b" api schema 2>/dev/null)" || sch=""
  if ! grep -qF '"test.run"' <<<"$sch"; then
    echo "evidence: the board binary ($b) predates the test.run event, so this test run is not logged: rebuild it (scripts/build-zip.sh)" >&2 || true
    return 0
  fi
  total="$(awk '/^== total [0-9]+s for / { sub(/^== total /, ""); sub(/s for .*/, ""); print; exit }' "$log")"
  while IFS= read -r t; do [[ "$t" =~ $re ]] || continue; n=$((n + 1)); [[ -z "${BASH_REMATCH[3]}" ]] || nf=$((nf + 1)); done <<<"$body"
  run_id="$(od -An -tx1 -N8 /dev/urandom 2>/dev/null | tr -d ' \n')"
  ver="$(tr -d ' \t\r\n' 2>/dev/null < "$root/VERSION")" || ver=""   # stderr first: a project with no VERSION says nothing
  [[ -z "$tk" ]] || extra+=("ticket=$tk"); [[ -z "$nm" ]] || extra+=("name=$nm")
  canon_event test.run evidence "$p" "run_id=$run_id" "trigger=$trigger" "tree=$tree" "version=$ver" "scope=$scope" \
    "suites=$n" "failed=$nf" "exit=$rc" "seconds=$total" ${extra[@]+"${extra[@]}"}
  while IFS= read -r t; do
    [[ "$t" =~ $re ]] || continue
    label="${BASH_REMATCH[2]}"; failed=0; [[ -z "${BASH_REMATCH[3]}" ]] || failed=1
    canon_event test.suite evidence "$p" "run_id=$run_id" "label=$label" "seconds=${BASH_REMATCH[1]}" "failed=$failed"
  done <<<"$body"
  return 0
}

# same_content <a> <b> — t-e398: 0 when the two commits differ in no tracked path outside the evidence-neutral ones (the freshness rule for a
# log whose commit is not an ancestor: a pre-commit run's temporary commit has the tree the real commit got, never its sha)
same_content() { git -C "$root" diff --quiet --no-renames "$1" "$2" -- . "${NEUTRAL[@]}" 2>/dev/null; }

# cache_dir <full-suite|only-suites> — t-e398: where the pre-commit hook keeps its clean-copy runs, one log per tree, under <git common
# dir>/canon: full runs and (t-e84b) covering `--only` runs apart, so small commits never push out a full run
cache_dir() {
  local d; d="$(git -C "$root" rev-parse --git-common-dir 2>/dev/null)" || return 1
  [[ "$d" == /* ]] || d="$root/$d"
  d="$(cd "$d" 2>/dev/null && pwd -P)" || return 1
  printf '%s/canon/%s' "$d" "$1"
}

# only_labels <line 2> — t-e84b: the suites a `scripts/test.sh --only` command names, one per line
only_labels() { local w prev=""; for w in $1; do if [[ "$prev" == --only ]]; then printf '%s\n' "$w"; fi; prev="$w"; done; }

# reusable_log <log> <wanted line 2> <tree | HEAD> — t-e84b: the one rule for a kept run that stands in for a new one. 0 (and
# REUSED_SHA, the commit it tested) when it exited 0, ran the wanted command (for an --only command: every wanted suite, more is fine),
# at exactly <tree>, or for HEAD at the same content, with no symlink at the log, its folder or that folder's parent. The caller checks its
# own working tree is clean, and passes only a log from cache_dir: a log's text proves nothing about who wrote it (t-d729).
reusable_log() {
  local f="$1" want="$2" at="$3" d first have labels l
  d="$(dirname "$f")"
  [[ -f "$f" && ! -L "$f" && ! -L "$d" && ! -L "$(dirname "$d")" ]] || return 1
  first="$(head -n1 -- "$f" | tr -d '\r')"; [[ "$first" =~ $stamp_re ]] || return 1
  REUSED_SHA="$(git -C "$root" rev-parse --verify -q "${BASH_REMATCH[1]}^{commit}" 2>/dev/null)" || return 1
  [[ "$(tail -n1 -- "$f" | tr -d '\r')" == "exit 0" ]] || return 1
  have="$(line2_of "$f")"
  if [[ "$want" =~ $only_re ]]; then
    [[ "$have" =~ $only_re ]] || return 1
    labels="$(only_labels "$have")"
    while IFS= read -r l; do grep -Fxq -e "$l" <<< "$labels" || return 1; done <<< "$(only_labels "$want")"
  else [[ "$have" == "$want" ]] || return 1; fi
  if [[ "$at" == HEAD ]]; then same_content "$REUSED_SHA" HEAD
  else [[ "$(git -C "$root" rev-parse --verify -q "$REUSED_SHA^{tree}" 2>/dev/null)" == "$at" ]]; fi
}

# prune_cache <cache folder> — keeps the newest 3 logs; deletes only a <tree>.log directly in it (a planted name with a newline must not aim rm elsewhere)
prune_cache() {
  local f
  { ls -t -- "$1"/*.log 2>/dev/null || true; } | { grep -E '/[0-9a-f]{40,64}\.log$' || true; } | tail -n +4 | while IFS= read -r f; do
    if [[ "$f" == "$1/"* && "${f##*/}" =~ ^[0-9a-f]{40,64}\.log$ && -f "$f" && ! -L "$f" ]]; then rm -f -- "$f"; fi   # a skip must not fail the run (set -e)
  done
}

# --- precommit (t-e398): `precommit -- <command...>`, run by the pre-commit hook for every suite run. Runs the command in a clean copy
# of the staged tree (a temporary commit with HEAD as parent, made by commit-tree, never on a branch) and keeps the log in cache_dir
# as <tree>.log (the newest 3 per kind). Exit: the command's; 125 with a last `not cached: <why>` line when it could not run it (the hook
# then runs the suites in place). t-e84b: a kept pass of the same tree that ran these suites is reused: nothing runs, no event.
if [[ "$mode" == precommit ]]; then
  [[ $# -ge 2 && "$1" == -- ]] || usage
  shift
  cmd_text="$(printf '%q ' "$@")"; cmd_text="${cmd_text% }"
  if [[ "\$ $cmd_text" =~ $only_re ]]; then scope=only kind="only-suites"
  elif [[ "\$ $cmd_text" =~ $full_re ]]; then scope=full kind="full-suite"
  else nocache "precommit runs the full suite or its --only suites only (scripts/test.sh [--jobs N] [--only <label>]...), not: $cmd_text"; fi
  git -C "$root" diff --quiet 2>/dev/null || nocache "unstaged changes (the copy holds only the staged tree)"
  [[ -z "$(git -C "$root" ls-files --others --exclude-standard 2>/dev/null)" ]] || nocache "untracked files (the copy would not have them)"
  [[ ! -e "$root/.gitmodules" ]] || nocache "submodules (the copy would not have their files)"
  tree="$(git -C "$root" write-tree 2>/dev/null)" || nocache "git write-tree failed"
  cdir="$(cache_dir "$kind")" || nocache "no git common dir"
  out="$cdir/$tree.log"
  if reusable_log "$out" "\$ $cmd_text" "$tree"; then
    echo "evidence: reused the kept pass of tree ${tree:0:12} ($out); no suite was run"; exit 0
  fi
  tmpc="$(GIT_AUTHOR_NAME=canon GIT_AUTHOR_EMAIL=canon@localhost GIT_COMMITTER_NAME=canon GIT_COMMITTER_EMAIL=canon@localhost \
    git -C "$root" commit-tree "$tree" -p HEAD -m "canon pre-commit run (t-e398)" 2>/dev/null)" || nocache "git commit-tree failed"
  for p in "$(dirname "$cdir")" "$cdir"; do [[ ! -L "$p" ]] || nocache "$p is a symlink"; done   # <git dir>/canon and its cache folder
  mkdir -p "$cdir" 2>/dev/null || nocache "could not make $cdir"
  [[ ! -L "$out" ]] || nocache "$out is a symlink"
  rm -f -- "$out" 2>/dev/null || nocache "could not replace $out"
  set +e; bash "$SCRIPT_DIR/evidence-copy.sh" --at "$tmpc" --out "$out" -- "$@"; rc=$?; set -e
  [[ -f "$out" && ! -L "$out" ]] || nocache "the clean copy could not run the command (evidence-copy exit $rc)"
  emit_test_run pre-commit "$out" "$rc" "$tree" "$root" "$scope" || true   # t-fe6e
  # what the hook shows when the run failed: a covering run whole, a full run's failed suites and where its log is
  if [[ "$scope" == only ]]; then cat -- "$out" || true
  elif (( rc )); then LC_ALL=C grep -a -E '^FAIL(ED)?: ' -- "$out" | cut -c1-400 || true; echo "evidence: the whole log: $out"; fi
  prune_cache "$cdir"
  exit "$rc"
fi

# --- stamp-to (t-e398): `stamp-to <absolute log path> -- <command...>`, the id-less stamp evidence-copy.sh --out runs inside its copy: the
# same log, no ticket and no event (the hook's cache is not evidence until a ticket's stamp reuses it).
if [[ "$mode" == stamp-to ]]; then
  [[ $# -ge 3 && "$1" == /* && "$2" == -- ]] || usage
  log="$1"; shift 2
  [[ -d "$(dirname "$log")" && ! -L "$(dirname "$log")" && ! -L "$log" ]] || refuse "$log: its folder is missing or a link is on the path"
  cmd_text="$(printf '%q ' "$@")"; cmd_text="${cmd_text% }"
  if tracked_dirty; then refuse "tracked files differ from HEAD: a stamp names the commit that was tested"; fi
  write_log "$log" "$@"
  exit "$RC"
fi

# --- keep (t-d729): `keep <absolute log path>`, run by evidence-copy.sh in the caller's folder after a ticket's clean-copy stamp: a passing
# full run's log goes to the cache under its commit's tree, so other tickets' stamps and the hook reuse it. The log is write_log's copy beside
# the clean copy (none after a refusal), never the ticket's, which a merge can swap meanwhile. Always exits 0; the stamp stands.
if [[ "$mode" == keep ]]; then
  [[ $# -eq 1 && "$1" == /* ]] || usage
  log="$1"
  [[ -f "$log" && "$(tail -n1 -- "$log")" == "exit 0" && "$(line2_of "$log")" =~ $full_re ]] || exit 0
  not_kept() { echo "evidence: not kept: $*" >&2; exit 0; }
  [[ -z "$(git rev-parse --show-prefix 2>/dev/null)" ]] || not_kept "the stamp ran below the repo root"
  [[ ! -e "$root/.gitmodules" ]] || not_kept "submodules (git may hide a changed one)"
  first="$(head -n1 -- "$log" | tr -d '\r')"; [[ "$first" =~ $stamp_re ]] || not_kept "$log has no commit line"
  tree="$(git -C "$root" rev-parse --verify -q "${BASH_REMATCH[1]}^{tree}")" || not_kept "no commit ${BASH_REMATCH[1]} here"
  cdir="$(cache_dir full-suite)" || not_kept "no git common dir"
  out="$cdir/$tree.log"
  for p in "$(dirname "$cdir")" "$cdir" "$out"; do [[ ! -L "$p" ]] || not_kept "$p is a symlink"; done
  [[ ! -e "$out" || -f "$out" ]] || not_kept "$out is not a plain file"
  mkdir -p "$cdir" 2>/dev/null || not_kept "could not make $cdir"
  tmp="$(mktemp "$cdir/.keep.XXXXXX" 2>/dev/null)" || not_kept "could not write in $cdir"
  trap 'rm -f -- "$tmp"' EXIT
  { cp -- "$log" "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$out"; } 2>/dev/null || not_kept "could not write $out"
  prune_cache "$cdir"
  exit 0
fi

if [[ "$mode" == stamp ]]; then
  [[ $# -ge 3 && "$2" == -- ]] || usage
  name="$1"; shift 2
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || usage
  [[ ! -L "$edir" ]] || refuse "$edir is a symlink"
  [[ ! -e "$edir" || -d "$edir" ]] || refuse "$edir is not a directory"
  log="$edir/$name.log"
  [[ ! -L "$log" ]] || refuse "$log is a symlink"
  [[ ! -e "$log" || -f "$log" ]] || refuse "$log is not a plain file"
  wt_write_ok "$log" || refuse "a link or junction is on the path to $log in this worktree (t-f7e6)"
  cmd_text="$(printf '%q ' "$@")"; cmd_text="${cmd_text% }"   # %q keeps the quoting, so two commands that differ only in quoting give different lines
  if [[ "$name" != test-sh && "\$ $cmd_text" =~ $full_re ]]; then
    refuse "a full-suite run is stamped as test-sh (the close's test-stamp reads only test-sh.log): sprint evidence stamp $id test-sh -- $cmd_text"
  fi
  # proj: t-e1c5: a stamp from a plain clone (CANON_TICKETS_DIR set) names the project that owns the ticket, not the clone's temp folder:
  # the card's events read keeps only the board's project and its worktrees, so the clone's test-sh stamp never ended its row
  proj="$root"; [[ -z "${CANON_TICKETS_DIR:-}" ]] || proj="$(cd "$tdir/.." 2>/dev/null && pwd -P)" || proj="$root"
  # t-e398, t-e84b: a stamp copies a kept green run of the same content instead of running the suites again (reusable_log), newest first, on a
  # clean tree. An --only stamp: the hook's covering runs. test-sh: the hook's full runs and passing --clean-copy stamps (`keep`), never a log
  # under .tickets/, which a commit can write (t-d729). Never below the repo root (`scripts/test.sh` is another file there) or with submodules (git may hide a changed one).
  cands=() kind="" what=""
  if [[ "$name" == test-sh ]]; then kind="full-suite" what="the kept full run"; elif [[ "\$ $cmd_text" =~ $only_re ]]; then kind="only-suites" what="the pre-commit covering run"; fi
  if [[ -n "$kind" && -z "$(git rev-parse --show-prefix 2>/dev/null)" && ! -e "$root/.gitmodules" ]] && ! tracked_dirty; then
    if cdir="$(cache_dir "$kind")"; then while IFS= read -r f; do cands+=("$f"); done < <(ls -t -- "$cdir"/*.log 2>/dev/null); fi
  fi
  for f in ${cands[@]+"${cands[@]}"}; do
    reusable_log "$f" "\$ $cmd_text" HEAD || continue
    mkdir -p "$edir"
    tmp="$(mktemp "$edir/.stamp.XXXXXX")"; trap 'rm -f "$tmp"' EXIT
    { cp -- "$f" "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$log"; } || die "could not copy $f to $log; nothing was stamped"
    trap - EXIT
    echo "evidence: reused $what of tree ${f##*/} (commit ${REUSED_SHA:0:7}, same content as HEAD $(git -C "$root" rev-parse --short HEAD)); wrote $log" >&2
    if [[ "$name" == test-sh ]] && canon_run_events; then HEAVY=suite; fi
    canon_event evidence.stamped evidence "$proj" "ticket=$id" "name=$name" "exit=0" "seconds=0" "reused=1" ${HEAVY:+"heavy=$HEAVY"}
    exit 0
  done
  if (( CLEAN_COPY )); then exec bash "$SCRIPT_DIR/evidence-copy.sh" "$id" "$name" -- "$@"; fi
  if tracked_dirty; then refuse "tracked files differ from HEAD: commit first, because a stamp names the commit that was tested"; fi
  canon_setup_notes
  # t-c923: advisory, stderr only, never in the log: the stamp, the exit code and the event are the same with or without it.
  if [[ " $LATE_STAMPS " == *" $name "* && ! -f "$tdir/$id/review-notes.md" ]]; then
    echo "evidence: stamping $name before the reviewer: its fixes will make this log stale; run the reviewer first unless this tier skips it" >&2 || true   # a closed stderr must not stop the stamp under set -e
  fi
  mkdir -p "$edir"
  # t-9cc4: the step's start, here only: a reuse, a refusal before the run and the --clean-copy hand-off (it stamps inside the copy) never reach it
  if canon_run_events; then
    HEAVY="$(heavy_kind "$name" "\$ $cmd_text")" || HEAVY=""
    trap stamp_not_written EXIT; STAMP_OPEN=1   # until write_log sets its own: an evidence folder it cannot write to ends the step too
    canon_event evidence.started evidence "$proj" "ticket=$id" "name=$name" ${HEAVY:+"heavy=$HEAVY"}
  fi
  write_log "$log" "$@"
  STAMP_OPEN=0
  echo "evidence: wrote $log (HEAD ${HEAD_SHA:0:7}, exit $RC)" >&2
  # t-9113: one event per written stamp (the command ran, whatever its exit), so the activity log can count reruns; observer-only.
  canon_event evidence.stamped evidence "$proj" "ticket=$id" "name=$name" "exit=$RC" "seconds=$SECS" ${HEAVY:+"heavy=$HEAVY"}
  scope=full; [[ " $cmd_text " != *" --only "* ]] || scope=only
  emit_test_run stamp "$log" "$RC" "$(git -C "$root" rev-parse "$HEAD_SHA^{tree}" 2>/dev/null || true)" "$proj" "$scope" "$id" "$name" || true   # t-fe6e
  exit "$RC"
fi

# --- emit-run (t-fe6e): `emit-run <pre-commit-in-place|manual> <log> <exit> [only]`, the pre-commit hook's in-place and --only runs (and a
# log logged on purpose): the run's events from its log. tree = the staged tree only when the working tree has no unstaged or untracked
# change (the run tested exactly that tree), else empty, so a dirty run never pairs with a clean one in a flake count.
if [[ "$mode" == emit-run ]]; then
  [[ ( $# -eq 3 || ( $# -eq 4 && "$4" == only ) ) && ( "$1" == pre-commit-in-place || "$1" == manual ) && "$3" =~ ^[0-9]{1,3}$ ]] || usage
  [[ -f "$2" && ! -L "$2" ]] || die "emit-run: no such log file: $2"
  scope=full; [[ "${4-}" != only ]] || scope=only
  tree=""
  if git -C "$root" diff --quiet 2>/dev/null && [[ -z "$(git -C "$root" ls-files --others --exclude-standard 2>/dev/null)" ]]; then
    tree="$(git -C "$root" write-tree 2>/dev/null)" || tree=""
  fi
  emit_test_run "$1" "$2" "$3" "$tree" "$root" "$scope" || true
  exit 0
fi

# --- check (and fast-labels and listed, which grade HEAD) ---
[[ ( "$mode" != fast-labels && "$mode" != listed && "$mode" != optional-labels ) || $# -eq 0 ]] || usage
graded="${1-}"
if [[ -z "$graded" ]]; then graded="HEAD"
else
  [[ "$graded" != -* ]] || die "graded head must not start with '-'"
fi
graded="$(git -C "$root" rev-parse --verify -q "$graded^{commit}" 2>/dev/null)" || die "graded head '${1-HEAD}' is not a commit"
# t-e2cf: a ticket with no evidence/ yet is still told which listed tests have not run (never the board's --tsv)
[[ "$mode" != check ]] || { [[ ! -L "$edir" ]] && { [[ -d "$edir" ]] || (( ! TSV )); }; } || exit 0
wt_dirty=0   # grading HEAD while tracked files are modified: a stamp cannot vouch for a tree it did not see
if [[ "$graded" == "$(git -C "$root" rev-parse HEAD)" ]] && tracked_dirty; then wt_dirty=1; fi
nfile="$(mktemp)"; trap 'rm -f "$nfile"' EXIT

safe() { printf '%s' "$1" | LC_ALL=C tr -c 'A-Za-z0-9._ /=:+,()\\-' '?'; }

shopt -s nullglob
sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum -- "$1" | cut -d' ' -f1; else shasum -a 256 -- "$1" | cut -d' ' -f1; fi; }

# quarantine_only_diff <from> <to> — t-7f5f: 0 when every added or removed line of the board spec between the two commits is a
# `// QUARANTINE t-xxxx: reason` comment (checked line by line on -U0), else 1. Any other line, or a diff git cannot produce, is 1.
quarantine_only_diff() {
  local out line inhunk=0
  out="$(git -C "$root" diff -U0 --no-renames "$1" "$2" -- tests/sprint-check-app.spec.js 2>/dev/null)" || return 1
  while IFS= read -r line; do
    if (( ! inhunk )); then   # headers come only before the first hunk; after it `--- x` is a removed line `-- x`
      case "$line" in "diff --git "*|"index "*|"--- "*|"+++ "*|"") continue ;; esac
    fi
    case "$line" in
      "@@ "*) inhunk=1 ;;
      +*|-*) [[ "${line:1}" =~ ^[[:space:]]*//[[:space:]]*QUARANTINE[[:space:]]+t-[a-z0-9]{4}[[:space:]]*: ]] || return 1 ;;
      *) return 1 ;;
    esac
  done <<< "$out"
  return 0
}

# join_names <names...> — sets JOINED_N (how many) and JOINED: the first five names, printed with `safe`, then ` (+N more)` for the rest
join_names() {
  local p; JOINED=""; JOINED_N=0
  for p in "$@"; do JOINED_N=$((JOINED_N + 1)); if [[ $JOINED_N -le 5 ]]; then JOINED+="${JOINED:+, }$(safe "$p")"; fi; done
  if [[ $JOINED_N -gt 5 ]]; then JOINED+=" (+$((JOINED_N - 5)) more)"; fi
}

# classify_one <file> — sets LINE (the output line), KIND (its first word), CODE and BASEONLY (1 when the only non-neutral tracked change since
# the stamp is tests/board-spec-baseline.json, optionally with QUARANTINE-comment-only edits to the spec (t-7f5f): the one case `covered` may lift). Called directly, never in $(...), so the globals survive.
classify_one() {
  local f="$1" first last sha when cmdline osline shown full names p readers dropped kept ign wtline stamped_scope scopecmd readers_nl scoped_nl
  BASEONLY=0; SPECQ=0; CODE="?"; STAMP=""; SHOWN=""; CHG=""
  base="$(safe "${f##*/}")"
  if [[ -L "$f" || ! -f "$f" ]]; then KIND=unstamped; LINE="unstamped $base exit=?"; return 0; fi
  first="$(head -c 512 -- "$f" | LC_ALL=C tr -d '\000' | sed -n '1p' | tr -d '\r')" || first=""   # sed reads to the end: after `head -n1` a tr that fails on the closed pipe (uutils) lost the stamp (t-3c34)
  last="$(tail -c 256 -- "$f" | LC_ALL=C tr -d '\000' | tail -n1 | tr -d '\r')" || last=""
  if [[ "$last" =~ $exit_re ]]; then CODE="${BASH_REMATCH[1]}"; fi
  if [[ ! "$first" =~ $stamp_re ]]; then KIND=unstamped; CODE="?"; LINE="unstamped $base exit=?"; return 0; fi
  sha="${BASH_REMATCH[1]}"; when="${BASH_REMATCH[2]}"
  cmdline="$(head -c 512 -- "$f" | LC_ALL=C tr -d '\000' | sed -n '2p' | tr -d '\r')" || cmdline=""
  shown=""; if [[ "$cmdline" == '$ '* ]]; then shown=" cmd: $(safe "${cmdline:2:120}")"; fi
  osline="$(head -c 16384 -- "$f" | LC_ALL=C tr -d '\000' | sed -n '3p' | tr -d '\r')" || osline=""   # t-a83a; an old log has none. Bound as line2_of: a long line 2 must not cut it
  if [[ "$osline" == '# on '* && "${osline:5}" =~ [^[:space:]] ]]; then osline="${osline:5:100}"; shown=" on: $(safe "${osline//; /, }")$shown"; fi
  SHOWN="$shown"; STAMP="${sha:0:7}"
  wtline="stale $base exit=$CODE (HEAD ${sha:0:7}; tracked files are modified in the working tree since)$shown"   # tracked files differ from HEAD in the working tree
  KIND=stale
  full="$(git -C "$root" rev-parse --verify -q "$sha^{commit}" 2>/dev/null)" || { LINE="stale $base exit=$CODE (unknown commit $sha)$shown"; return 0; }
  if [[ "$full" == "$graded" ]]; then
    if (( wt_dirty )); then LINE="$wtline"
    else KIND=fresh; LINE="fresh $base exit=$CODE (HEAD ${sha:0:7} = graded, $when)$shown"; fi
    return 0
  fi
  if ! git -C "$root" merge-base --is-ancestor "$full" "$graded" 2>/dev/null; then
    # t-e398: a pre-commit run reused by a stamp names its temporary commit, which has the real commit's tree, never its sha
    if (( ! wt_dirty )) && same_content "$full" "$graded"; then
      KIND=fresh; LINE="fresh $base exit=$CODE (HEAD ${sha:0:7}, same tree as graded ${graded:0:7} outside the neutral paths, $when)$shown"; return 0
    fi
    LINE="stale $base exit=$CODE (HEAD ${sha:0:7} is not an ancestor of ${graded:0:7})$shown"; return 0
  fi
  if ! git -C "$root" diff --name-only -z --no-renames "$full" "$graded" -- . "${NEUTRAL[@]}" > "$nfile" 2>/dev/null; then
    LINE="stale $base exit=$CODE (HEAD ${sha:0:7}; git could not compare it with ${graded:0:7})$shown"; return 0
  fi
  names=(); while IFS= read -r -d '' p; do names+=("$p"); done < "$nfile"
  # t-e9aa: a commit whose only change is canon's own setup edit of the stamped copy does not stale the log
  if (( ${#names[@]} )); then
    local cnames=(); while IFS= read -r p; do [[ -n "$p" ]] && cnames+=("$p"); done < <(printf '%s\n' "${names[@]}" | canon_drop_setup_edits "$root" "$full" "$graded")
    names=(${cnames[@]+"${cnames[@]}"})
  fi
  dropped=(); kept=(); readers=()   # t-29ee: shell suites this log's command cannot run are not a reason to rerun it
  scopecmd="$(line2_of "$f")"   # the whole line (cmdline above is cut at 512 bytes); a line that may itself be cut gives no scope
  if (( ${#scopecmd} < 16000 )); then while IFS= read -r p; do [[ -n "$p" ]] && readers+=("$p"); done < <(reader_sources "$scopecmd"); fi
  if [[ ${#readers[@]} -gt 0 && ${#names[@]} -gt 0 ]]; then
    if [[ -n "$(computed_suite_refs "$graded" "${readers[@]}")" ]]; then readers=(); fi   # a source builds suite paths at run time: no scope
  fi
  if [[ ${#readers[@]} -gt 0 && ${#names[@]} -gt 0 ]]; then
    SCOPE_FAIL=0
    scope_suites "$full" "${readers[@]}"; stamped_scope="$SCOPED"   # the tree that was tested: a suite deleted since then was one it may have run
    scope_suites "$graded" "${readers[@]}"; SCOPED="$stamped_scope$SCOPED"
    readers_nl=$'\n'"$(printf '%s\n' "${readers[@]}")"$'\n'; scoped_nl=$'\n'"$SCOPED"   # whole-line lookups by pattern: a pipe into grep -q can SIGPIPE its writer
    for p in "${names[@]}"; do
      if (( SCOPE_FAIL )); then kept+=("$p"); continue; fi   # git failed while reading the sources: drop nothing
      # a reader source is in scope itself, named or not; any other suite is out only when no source names it
      if [[ "$p" =~ ^tests/([A-Za-z0-9_.-]+\.sh)$ && "$readers_nl" != *$'\n'"$p"$'\n'* && "$scoped_nl" != *$'\n'"${BASH_REMATCH[1]}"$'\n'* ]]; then dropped+=("$p")
      elif [[ "${readers[0]}" == tests/sprint-check-app.spec.js && "$p" =~ ^tools/[A-Za-z0-9_./-]+_test\.go$ ]]; then dropped+=("$p")   # t-749b: go build never compiles a _test.go file into the board the spec drives
      else kept+=("$p"); fi
    done
    names=(); [[ ${#kept[@]} -eq 0 ]] || names=("${kept[@]}")
  fi
  if [[ ${#names[@]} -eq 0 && ${#dropped[@]} -gt 0 ]]; then   # t-29ee: everything that changed is outside this log's scope
    join_names "${dropped[@]}"
    if (( wt_dirty )); then LINE="$wtline"
    else KIND=fresh; LINE="fresh $base exit=$CODE (HEAD ${sha:0:7}; only files outside its scope changed since: $JOINED; $when)$shown"; fi
    return 0
  fi
  if [[ ${#names[@]} -eq 0 ]]; then
    if (( wt_dirty )); then LINE="$wtline"
    elif git -C "$root" diff --quiet --no-renames "$full" "$graded" -- . ':(exclude).tickets' 2>/dev/null; then
      KIND=fresh; LINE="fresh $base exit=$CODE (HEAD ${sha:0:7}, only .tickets/ changed since, $when)$shown"
    else KIND=fresh; LINE="fresh $base exit=$CODE (HEAD ${sha:0:7}, only .tickets/ and evidence-neutral files changed since, $when)$shown"; fi
    return 0
  fi
  if [[ ${#names[@]} -eq 1 && "${names[0]}" == tests/board-spec-baseline.json ]]; then BASEONLY=1
  else   # t-7f5f: a quarantine also adds/removes a `// QUARANTINE t-xxxx:` comment in the spec, which changes no behaviour
    BASEONLY=1
    for p in "${names[@]}"; do
      case "$p" in tests/board-spec-baseline.json) ;; tests/sprint-check-app.spec.js) SPECQ=1 ;; *) BASEONLY=0 ;; esac
    done
    if (( BASEONLY && SPECQ )) && ! quarantine_only_diff "$full" "$graded"; then BASEONLY=0; fi
  fi
  join_names "${names[@]}"
  ign=""; if [[ ${#dropped[@]} -gt 0 ]]; then ign=" (+${#dropped[@]} outside its scope ignored)"; fi
  if (( ! wt_dirty )); then CHG="$(printf '%s\n' "${names[@]}")"; fi   # t-2ce8: what suite_covered_by may re-run
  LINE="stale $base exit=$CODE (HEAD ${sha:0:7}; $JOINED_N tracked file(s) changed since: $JOINED$ign)$shown"
}

# covered_by <run-log> — t-a3d7: prints "<guard log> <report count>" when a fresh exit-0 guard log re-judges this run's reports at the
# graded head, else nothing. Every input is a file an agent can write, so each link is checked once, never trusted: the run log is a
# run-board-spec log that printed exactly one report folder and one sha256 per report; the folder is a real directory inside this
# ticket's evidence/ (the printed path is the resolved one, so no symlinked component); the reports there are exactly the printed set,
# unchanged, none a symlink; and the guard log runs `node tests/board-spec-guard.js` over exactly those files and nothing else (an
# option such as --baseline or --strict is not a report, so it fails that), except --partial once when the run was a --grep run, which
# is how the runner itself calls the guard (${GREP:+--partial}). A dirty tree needs no check here: no guard log is fresh then.
covered_by() {
  local run="$1" dir rdir recorded names actual="" fpath g a apath adir got i partial_ok=0 partial_seen
  local -a args
  [[ "$(line2_of "$run")" =~ ^\$\ (bash\ )?(\./)?tests/run-board-spec\.sh(\ |$) ]] || return 0
  if [[ " $(line2_of "$run") " == *" --grep "* || " $(line2_of "$run") " == *" --listed "* ]]; then partial_ok=1; fi
  dir="$(LC_ALL=C grep -a -E '^run-board-spec: report dir ' -- "$run" | sed 's/^run-board-spec: report dir //' | tr -d '\r')" || dir=""
  rdir="$(cd "$dir" 2>/dev/null && pwd -P)" || return 0   # none, or a second folder line, is no real path
  [[ "$rdir" == "$REDIR"/* && "$dir" == "$rdir" ]] || return 0
  recorded="$(LC_ALL=C grep -a -E '^run-board-spec: report board-spec-[a-z]+-run[0-9]+\.json sha256 [0-9a-f]{64}$' -- "$run" | sed 's/^run-board-spec: report //' | sort)" || recorded=""
  [[ -n "$recorded" ]] || return 0   # a run with no report re-judges nothing
  for fpath in "$rdir"/board-spec-*-run*.json; do
    [[ -f "$fpath" && ! -L "$fpath" ]] || return 0
    actual+="${fpath##*/} sha256 $(sha256_of "$fpath")"$'\n'
  done
  [[ "$(printf '%s' "$actual" | sort)" == "$recorded" ]] || return 0   # also refuses a report printed twice
  names="$(printf '%s\n' "$recorded" | cut -d' ' -f1)"
  for i in "${!FILES[@]}"; do
    [[ "${KINDS[$i]}" == fresh && "${CODES[$i]}" == 0 ]] || continue
    g="${FILES[$i]}"
    [[ "$(line2_of "$g")" =~ ^\$\ node\ tests/board-spec-guard\.js\ (.+)$ ]] || continue
    read -r -a args <<< "${BASH_REMATCH[1]}"   # split on spaces without globbing; a %q-quoted path never names a report
    got=""; partial_seen=0
    for a in "${args[@]}"; do
      if [[ "$a" == --partial ]] && (( partial_ok && ! partial_seen )); then partial_seen=1; continue; fi
      if [[ "$a" == /* ]]; then apath="$a"; else apath="$root/$a"; fi
      adir="$(cd "$(dirname "$apath")" 2>/dev/null && pwd -P)" || { got="x"; break; }
      [[ "$adir" == "$rdir" ]] || { got="x"; break; }
      got+="${apath##*/}"$'\n'
    done
    [[ "$got" != x && "$(printf '%s' "$got" | sort)" == "$names" ]] || continue
    printf '%s %s' "${g##*/}" "$(printf '%s\n' "$names" | wc -l | tr -d ' ')"; return 0
  done
  return 0   # the caller assigns this under set -e
}

# is_suite <label> — 0 when the graded head's scripts/test.sh runs <label> as a suite: a `"$ROOT/<label>"` line of tests=( or a
# `suite <label> ` line. Read from git, never run: check executes nothing from the tree it judges.
is_suite() {
  [[ "$1" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
  grep -Fxq -e "  \"\$ROOT/$1\"" -e "  suite $1 node \"\$ROOT/$1\"" <<< "$RUNNER" && return 0
  [[ "$1" == tools/canon-go/internal/board || "$1" == tools/canon-go/internal/daemon ]] && grep -Fq "  suite $1 go_" <<< "$RUNNER"
}
# map_labels <path>... — t-ef9c: the suites tests/suite-map.txt selects for changed non-suite paths, one label per line, via
# covering-suites.sh reading the graded runner as text (so nothing in the judged tree runs). Fails (prints nothing) when
# the graded head is not the clean checkout the map is read from, a path edits the map, its reader or the pins, or any path maps to ALL.
map_labels() {
  local p out rf
  [[ "$graded" == "$(git -C "$root" rev-parse HEAD)" ]] || return 1
  for p in "$@"; do case "$p" in tests/suite-map.txt|tools/covering-suites.sh|tests/pre-gate-suites.txt) return 1 ;; esac; done
  rf="$(mktemp)" || return 1
  printf '%s\n' "$RUNNER" > "$rf"
  out="$(CANON_SUITE_RUNNER="$rf" bash "$SCRIPT_DIR/covering-suites.sh" "$root" "$@" 2>/dev/null)" || { rm -f "$rf"; return 1; }
  rm -f "$rf"
  [[ -n "$out" ]] && ! grep -q '^ALL'$'\t' <<< "$out" || return 1
  awk -F'\t' '$1 == "LABEL" { print $2 }' <<< "$out"
}
# ticket_base — t-749b: the commit this ticket's sprint started from (canon-go ticket-base, read from the event log), when it is a full sha
# and an ancestor of the graded head; else nothing. The diff base for a close graded on main, where the merge base is the graded head.
ticket_base() {
  local b tb
  b="$(board_has 'ticket-base --project')" || return 0
  tb="$("$b" ticket-base --project "$root" "$id" 2>/dev/null)" || return 0
  [[ "$tb" =~ ^[0-9a-f]{40}$ ]] && git -C "$root" merge-base --is-ancestor "$tb" "$graded" 2>/dev/null && printf '%s' "$tb"
  return 0
}
# change_base — t-749b: the base the ticket's change is read from: the older of the merge base with main (origin/main) and the ticket's own
# base (as sprint door, t-7a51), so neither a push to main during the close nor a close graded on main itself narrows it; nothing when
# neither is known or the only one is the graded head.
change_base() {
  local mb tb
  mb="$(git -C "$root" merge-base "$graded" main 2>/dev/null || git -C "$root" merge-base "$graded" origin/main 2>/dev/null)" || mb=""
  [[ "$mb" != "$graded" ]] || mb=""
  tb="$(ticket_base)"; [[ "$tb" != "$graded" ]] || tb=""
  if [[ -n "$tb" ]] && { [[ -z "$mb" ]] || git -C "$root" merge-base --is-ancestor "$tb" "$mb" 2>/dev/null; }; then printf '%s' "$tb"; else printf '%s' "$mb"; fi
}
# suite_covered_by <i> — t-2ce8: for a full-suite log that is stale only because registered suite files changed, and/or failing only on
# suites the branch did not change, prints "<re-run logs>|<what>|<count>" when fresh exit-0 `--only` logs at the graded head re-ran
# every one of those suites, else nothing. Each link is checked, never trusted: a changed suite that another tracked file names (a
# sourced helper, a required module) keeps the log stale; a failing log needs `FAILED:` lines and no other `FAIL:` line (the registry or
# leaked-server checks fail the whole run, which no suite re-run clears); a failed suite's path changed on the branch (the branch may
# have made it flaky), or no merge base with main and no ticket base (t-749b: on main the ticket's base stands in) keeps it failing.
suite_covered_by() {
  local i="$1" f="${FILES[$1]}" p b hits base want="" what="" k g a got="" used="" n=0
  [[ "$(line2_of "$f")" =~ $full_re ]] || return 0
  RUNNER="$(git -C "$root" show "$graded:scripts/test.sh" 2>/dev/null)" || return 0
  if [[ "${KINDS[$i]}" == stale ]]; then
    [[ -n "${CHGS[$i]}" ]] || return 0   # stale for another reason (unknown commit, not an ancestor, a dirty tree)
    local other=() mapped
    while IFS= read -r p; do
      [[ -n "$p" ]] || continue
      if ! is_suite "$p"; then other+=("$p"); continue; fi
      b="${p##*/}"
      hits="$(git -C "$root" grep -l -F -e "$b" "$graded" -- tests scripts tools ':(exclude,glob)**/*.md' 2>/dev/null | sed "s/^$graded://" | grep -vFx -e "$p" -e scripts/test.sh -e tests/suite-map.txt -e tests/pre-gate-suites.txt || true)"   # t-ef9c: the map and pins only select suites, never load one
      [[ -z "$hits" ]] || return 0
      want+="$p"$'\n'
    done <<< "${CHGS[$i]}"
    what="suite file(s) changed since"
    if (( ${#other[@]} )); then
      mapped="$(map_labels "${other[@]}")" || return 0
      want+="$mapped"$'\n'; what="file(s) changed since, suites from tests/suite-map.txt"
    fi
  fi
  if [[ "${CODES[$i]}" != 0 ]]; then
    [[ "${CODES[$i]}" =~ ^[0-9]+$ ]] || return 0
    ! LC_ALL=C grep -a -q -E '^FAIL: (the test run |--only asked )' -- "$f" || return 0   # scripts/test.sh's own run-level failures; a suite's fail() line is its FAILED: entry (t-bc1e)
    base="$(change_base)"; [[ -n "$base" ]] || return 0   # t-749b: no base (graded on main with no ticket base): nothing is "untouched"
    k=0
    while IFS= read -r p; do
      [[ -n "$p" ]] || continue
      is_suite "$p" || return 0
      git -C "$root" diff --quiet --no-renames "$base" "$graded" -- "$p" 2>/dev/null || return 0
      want+="$p"$'\n'; k=$((k + 1))
    done < <(LC_ALL=C grep -a -E '^FAILED: [A-Za-z0-9._/-]+ \(exit [0-9]+\)$' -- "$f" | sed -E 's/^FAILED: ([^ ]+) .*/\1/')
    (( k )) || return 0
    what="${what:+$what and }failing only on suite(s) the branch did not change"
  fi
  want="$(printf '%s' "$want" | awk 'NF && !seen[$0]++')"; [[ -n "$want" ]] || return 0   # first-seen order: the hint lists them as covering-suites.sh did
  for k in "${!FILES[@]}"; do
    [[ "${KINDS[$k]}" == fresh && "${CODES[$k]}" == 0 ]] || continue
    g="$(line2_of "${FILES[$k]}")"; [[ "$g" =~ $only_re ]] || continue
    a=0; for p in $g; do if (( a )); then got+="$p"$'\n'; used+="${used:+, }${FILES[$k]##*/}"; fi; if [[ "$p" == --only ]]; then a=1; else a=0; fi; done
  done
  local miss=""
  while IFS= read -r p; do if grep -Fxq -e "$p" <<< "$got"; then n=$((n + 1)); else miss+=" --only $p"; fi; done <<< "$want"
  if [[ -n "$miss" ]]; then printf 'hint|%s' "$miss"; return 0; fi
  used="$(printf '%s' "$used" | tr ',' '\n' | sed 's/^ //' | sort -u | paste -sd, - | sed 's/,/, /g')"
  printf '%s|%s|%s' "$used" "$what" "$n"
}

# listed_want — t-e2cf: the tests the callers list names for the change, computed here and never read from .tickets/. Sets LISTED, one
# tab-separated line per fact: `base <sha>`, `suite <label>` (a scripts/test.sh suite a listed test file needs), `case <hash of title>
# <line> <title>` (a board spec case), `nosuite <path>` and `untitled <line>` (shown, never required), `incomplete` (the scan hit its
# time cap), `unchecked <why>` (nothing to compare with) or `fail <why>` (the scan failed). On a clean tree the result is kept per HEAD,
# base and script content under <git common dir>/canon/listed, with the trust of the hook's kept runs there (t-d729). Computed once.
LISTED_DONE=0
listed_want() {
  (( ! LISTED_DONE )) || return 0
  LISTED_DONE=1; LISTED=""
  local base cache="" tcache="" cdir="" key="" tf err line p n title
  RUNNER="$(git -C "$root" show "$graded:scripts/test.sh" 2>/dev/null)" || { LISTED=$'unchecked\tthe project has no scripts/test.sh'; return 0; }
  [[ "$graded" == "$(git -C "$root" rev-parse HEAD)" ]] || { LISTED=$'unchecked\tthe graded commit is not the checked-out one'; return 0; }
  # the kept list: under a name built from the base, and for a ticket also from what decides that base, so a hit skips the base lookup
  # (canon-go ticket-base reads the event log: 0.2 s, over C11's budget on every check)
  if ! tracked_dirty && cdir="$(cache_dir listed)" && [[ ! -L "$cdir" && ! -L "$(dirname "$cdir")" ]]; then
    key="$(cat "$SCRIPT_DIR/callers.sh" "$SCRIPT_DIR/evidence.sh" "$SCRIPT_DIR/covering-suites.sh" 2>/dev/null | git -C "$root" hash-object --stdin)" || key=""
  else cdir="" key=""; fi
  if [[ -n "$key" && -z "$LISTED_BASE" ]]; then
    tcache="$(printf '%s %s %s %s' "$id" "$(git -C "$root" rev-parse -q --verify main 2>/dev/null)" "$(git -C "$root" rev-parse -q --verify origin/main 2>/dev/null)" "$key" \
      | git -C "$root" hash-object --stdin)" && tcache="$cdir/$graded-$tcache" || tcache=""
    if [[ -n "$tcache" && -f "$tcache" && ! -L "$tcache" ]]; then LISTED="$(cat "$tcache")"; return 0; fi
  fi
  base="${LISTED_BASE:-$(change_base)}"
  [[ -n "$base" ]] || { LISTED=$'unchecked\tno base to compare with (no branch off main and no recorded ticket base)'; return 0; }
  # the ticket-named entry skips the base lookup, so only a base the lookup did give may be kept there: a failed one must not stick
  [[ -z "$tcache" || -n "$(ticket_base)" ]] || tcache=""
  if [[ -n "$key" ]]; then
    cache="$cdir/$graded-$base-$key"
    if [[ -f "$cache" && ! -L "$cache" ]]; then LISTED="$(cat "$cache")"; listed_keep "$tcache"; return 0; fi
  fi
  tf="$(mktemp)" || { LISTED=$'fail\tno temporary file'; return 0; }
  err="$(cd "$root" && bash "$SCRIPT_DIR/callers.sh" --base "$base" --head "$graded" --tests "$tf" 2>&1 >/dev/null)" \
    || { rm -f "$tf"; LISTED=$'fail\t'"$(safe "${err##*$'\n'}")"; return 0; }
  LISTED=$'base\t'"$base"
  local paths=() others=() keep=() out labels="" cases="" untitled="" nosuite="" titles=$'\n' seen=$'\n' optional rf board=0
  if git -C "$root" cat-file -e "$graded:tests/run-board-spec.sh" 2>/dev/null && git -C "$root" cat-file -e "$graded:tests/sprint-check-app.spec.js" 2>/dev/null; then board=1
  else LISTED+=$'\nnoboard'; fi
  while IFS= read -r line; do
    [[ "$line" != "# incomplete" ]] || { LISTED+=$'\nincomplete'; continue; }
    p="${line%%$'\t'*}"; line="${line#*$'\t'}"; n="${line%%$'\t'*}"; title="${line#*$'\t'}"
    if [[ "$p" == tests/sprint-check-app.spec.js ]]; then
      if [[ -z "$title" ]]; then untitled+="${untitled:+ }$n"
      elif (( board )) && [[ "$titles" != *$'\n'"$title"$'\n'* ]]; then
        titles+="$title"$'\n'
        cases+=$'\n'"case"$'\t'"$(printf '%s' "$title" | git -C "$root" hash-object --stdin)"$'\t'"$n"$'\t'"$title"
      fi
    fi
    [[ "$seen" == *$'\n'"$p"$'\n'* ]] || { seen+="$p"$'\n'; paths+=("$p"); }
  done < "$tf"
  rm -f "$tf"
  optional="$(sed -n '/^OPTIONAL=(/,/^)/p' <<< "$RUNNER")"
  for p in ${paths[@]+"${paths[@]}"}; do
    if ! is_suite "$p"; then others+=("$p")
    elif [[ "$optional" == *"\"\$ROOT/$p\""* ]]; then nosuite+=$'\n'"nosuite"$'\t'"$p"   # no full run starts an optional suite
    else labels+="$p"$'\n'; fi
  done
  if (( ${#others[@]} )); then
    rf="$(mktemp)" || { LISTED=$'fail\tno temporary file'; return 0; }
    printf '%s\n' "$RUNNER" > "$rf"
    while (( ${#others[@]} )); do
      out="$(CANON_SUITE_RUNNER="$rf" bash "$SCRIPT_DIR/covering-suites.sh" "$root" "${others[@]}" 2>&1)" \
        || { rm -f "$rf"; LISTED=$'fail\t'"$(safe "${out##*$'\n'}")"; return 0; }
      if [[ $'\n'"$out" == *$'\nALL\t'* ]]; then   # drop the paths it maps to the full suite (a helper) and ask again
        keep=()
        for p in "${others[@]}"; do
          if [[ $'\n'"$out" == *$'\nALL\t'"$p: "* ]]; then nosuite+=$'\n'"nosuite"$'\t'"$p"; else keep+=("$p"); fi
        done
        if (( ${#keep[@]} == ${#others[@]} )); then for p in "${others[@]}"; do nosuite+=$'\n'"nosuite"$'\t'"$p"; done; keep=(); fi
        others=(${keep[@]+"${keep[@]}"})
      else
        labels+="$(awk -F'\t' '$1 == "LABEL" && $3 != "tests/pre-gate-suites.txt" { print $2 }' <<< "$out")"$'\n'
        break
      fi
    done
    rm -f "$rf"
  fi
  while IFS= read -r p; do [[ -z "$p" || "$optional" == *"\"\$ROOT/$p\""* ]] || LISTED+=$'\n'"suite"$'\t'"$p"; done <<< "$(sort -u <<< "$labels")"
  p=$'\nnosuite\ttests/sprint-check-app.spec.js'; nosuite="${nosuite//"$p"/}"   # its cases are required or shown by line
  LISTED+="$cases$nosuite"
  [[ -z "$untitled" ]] || LISTED+=$'\n'"untitled"$'\t'"$untitled"
  listed_keep "$cache"; listed_keep "$tcache"
  return 0
}
# listed_keep <cache file> — writes LISTED there (nothing with no name, as on a dirty tree) and keeps the folder's newest 10
listed_keep() {
  local d t p
  [[ -n "$1" && $'\n'"$LISTED"$'\n' != *$'\nincomplete\n'* ]] || return 0   # a scan cut short must not stick
  d="$(dirname "$1")"
  mkdir -p "$d" 2>/dev/null && t="$(mktemp "$d/.listed.XXXXXX" 2>/dev/null)" || return 0
  { printf '%s\n' "$LISTED" > "$t" && mv -f "$t" "$1"; } 2>/dev/null || rm -f -- "$t"
  { ls -t -- "$d" 2>/dev/null || true; } | { grep -E '^[0-9a-f-]+$' || true; } | tail -n +11 | while IFS= read -r p; do rm -f -- "$d/$p"; done
}
listed_of() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' <<< "$LISTED"; }

# listed_check — t-e2cf: before the evaluator, the listed tests must have run green at the graded head. Turns a log that does not hold them
# stale, or adds a stale line for a log that is missing; each carries the one command that fixes it. Reads LINES/KINDS/CODES.
listed_check() {
  local i fast=-1 board=-1 full=0 have=$'\n' l w="" miss="" cases want bad="" ok
  (( ! wt_dirty || ! ${#FILES[@]} )) || return 0   # tracked edits: every log is already stale, and nothing is cached: no scan
  listed_want
  for i in ${FILES[@]+"${!FILES[@]}"}; do
    case "${FILES[$i]##*/}" in test-sh-fast.log) fast=$i ;; board-spec-listed.log) board=$i ;; esac
    ok=0; [[ ( "${KINDS[$i]}" == fresh && "${CODES[$i]}" == 0 ) || "${LINES[$i]}" == "covered "* ]] && ok=1
    (( ok )) || continue
    l="$(line2_of "${FILES[$i]}")"
    if [[ "$l" =~ $full_re ]]; then full=1; elif [[ "$l" =~ $only_re ]]; then have+="$(only_labels "$l")"$'\n'; fi
  done
  local hint=$'\n'"  hint: sprint fast-evidence $id"
  w="$(listed_of fail)"
  if [[ -n "$w" ]]; then
    bad="(the callers list could not be computed, so the tests it names are unknown: $w)"$'\n'"  hint: sprint callers $id"
  elif (( ! full )); then
    while IFS= read -r l; do [[ -z "$l" || "$have" == *$'\n'"$l"$'\n'* ]] || miss+=" $l"; done <<< "$(listed_of suite)"
    [[ -z "$miss" ]] || bad="(no ok log at this commit ran the suite(s) the callers list names:$(safe "$miss"))$hint"
  fi
  # a fast log that is already ok was held to the same suites by fast_check; a missing one, or a failed scan, is said here
  if [[ -n "$bad" ]]; then
    if (( fast < 0 )); then LINES+=("stale test-sh-fast.log exit=? $bad")
    elif [[ -n "$w" && "${KINDS[$fast]}" == fresh && "${CODES[$fast]}" == 0 ]]; then LINES[$fast]="stale test-sh-fast.log exit=0 $bad"; fi
  fi
  cases="$(listed_of case)"
  [[ -n "$cases" ]] || return 0
  want="\$ tests/run-board-spec.sh --runs 1 --browsers chromium --listed $(listed_of base)"
  local n; n="$(grep -c . <<< "$cases")"
  if (( board < 0 )); then
    LINES+=("stale board-spec-listed.log exit=? (the callers list names $n board case(s) and none has run)$hint"); return 0
  fi
  if [[ ( "${KINDS[$board]}" == fresh && "${CODES[$board]}" == 0 ) || "${LINES[$board]}" == "covered "* ]]; then
    bad=""
    [[ "$(line2_of "${FILES[$board]}")" == "$want" ]] || bad="another command or base"
    while IFS= read -r l; do
      [[ -n "$bad" ]] || LC_ALL=C grep -a -q -E "^run-board-spec: listed case $l (ran|skipped|unmatched)\$" -- "${FILES[$board]}" || bad="not every case is recorded as run"
    done <<< "$cases"
    [[ -z "$bad" ]] || LINES[$board]="stale board-spec-listed.log exit=${CODES[$board]} (the callers list names $n board case(s): $bad)$hint"
  elif [[ "${LINES[$board]}" != *$'\n'"  hint: sprint "* ]]; then
    LINES[$board]+="$hint"
  fi
}

# fast_want — t-749b: the suites the evaluator's fast evidence (test-sh-fast.log) must run at the graded head: the labels
# tests/suite-map.txt selects (map_labels, pins included) for the tracked paths changed since change_base (the older of the merge
# base with main and the ticket's own base). Sets FAST_WANT (one label per line), or FAST_ALL (why only the full suite will do). Computed once.
FAST_DONE=0
fast_want() {
  (( ! FAST_DONE )) || return 0
  FAST_DONE=1; FAST_WANT=""; FAST_ALL=""
  local base p paths=()
  RUNNER="$(git -C "$root" show "$graded:scripts/test.sh" 2>/dev/null)" || { FAST_ALL="the graded head has no scripts/test.sh"; return 0; }
  base="$(change_base)"
  [[ -n "$base" ]] || { FAST_ALL="no base to diff from (no branch off main and no recorded ticket base)"; return 0; }
  git -C "$root" diff --name-only -z --no-renames "$base" "$graded" -- . "${NEUTRAL[@]}" > "$nfile" 2>/dev/null \
    || { FAST_ALL="git could not diff ${base:0:7} with ${graded:0:7}"; return 0; }
  while IFS= read -r -d '' p; do paths+=("$p"); done < "$nfile"
  (( ${#paths[@]} )) || { FAST_ALL="no tracked change since ${base:0:7}"; return 0; }
  FAST_WANT="$(map_labels "${paths[@]}")" && [[ -n "$FAST_WANT" ]] \
    || { FAST_WANT=""; FAST_ALL="tests/suite-map.txt selects the full suite for this change (a hub, an unmapped path, or the map itself)"; return 0; }
  FAST_MAP="$FAST_WANT"
  listed_want   # t-e2cf: and the suites of the tests the callers list names
  local l; l="$(listed_of suite)"
  [[ -z "$l" ]] || FAST_WANT="$(printf '%s\n%s\n' "$FAST_WANT" "$l" | awk 'NF && !seen[$0]++')"
  return 0
}
# fast_check <i> — t-749b: a fresh exit-0 test-sh-fast.log counts only when it is a `scripts/test.sh --only` run of every label fast_want
# selects; else its line turns stale with a hint (the fast log a builder wrote by hand cannot skip a covering suite).
fast_check() {
  local i="$1" g p a=0 got="" miss="" mapped=""
  g="$(line2_of "${FILES[$i]}")"
  if [[ ! "$g" =~ $only_re ]]; then
    LINES[$i]="stale test-sh-fast.log exit=${CODES[$i]} (not a scripts/test.sh --only run)${SHOWNS[$i]}"$'\n'"  hint: sprint fast-evidence $id"; return 0
  fi
  fast_want
  if [[ -n "$FAST_ALL" ]]; then
    LINES[$i]="stale test-sh-fast.log exit=${CODES[$i]} (the change needs the full suite: $FAST_ALL)${SHOWNS[$i]}"$'\n'"  hint: stamp the full suite instead: sprint evidence stamp $id test-sh --clean-copy -- scripts/test.sh"; return 0
  fi
  for p in $g; do if (( a )); then got+="$p"$'\n'; fi; if [[ "$p" == --only ]]; then a=1; else a=0; fi; done
  while IFS= read -r p; do [[ -z "$p" ]] || grep -Fxq -e "$p" <<< "$got" || miss+=" --only $p"; done <<< "$FAST_WANT"
  while IFS= read -r p; do [[ -z "$p" ]] || grep -Fxq -e "$p" <<< "$got" || mapped=1; done <<< "$FAST_MAP"
  if [[ -n "$miss" && -z "$mapped" ]]; then
    LINES[$i]="stale test-sh-fast.log exit=${CODES[$i]} (no ok log at this commit ran the suite(s) the callers list names:$(safe "${miss//--only /}"))${SHOWNS[$i]}"$'\n'"  hint: sprint fast-evidence $id"
  elif [[ -n "$miss" ]]; then
    LINES[$i]="stale test-sh-fast.log exit=${CODES[$i]} (misses suite(s) tests/suite-map.txt selects for this change:$miss)${SHOWNS[$i]}"$'\n'"  hint: sprint fast-evidence $id"
  fi
}

# optional_want — t-836a: the optional suites (scripts/test.sh --list-optional: no full run starts them) that the tracked paths changed
# since change_base need, read from the map. Sets OPT_WANT; returns 1 when they cannot be computed. None in a project with no
# scripts/test.sh or no suite map, or with no base to diff from.
optional_want() {
  OPT_WANT=""
  local base p rf out paths=()
  [[ -f "$root/tests/suite-map.txt" && "$graded" == "$(git -C "$root" rev-parse HEAD)" ]] || return 0
  RUNNER="$(git -C "$root" show "$graded:scripts/test.sh" 2>/dev/null)" || return 0
  # only a runner that lists them the way covering-suites reads them (`  "$ROOT/<path>"`): any other shape sees no change
  [[ -n "$(sed -n '/^OPTIONAL=(/,/^)/{/^  "\$ROOT\//p;}' <<< "$RUNNER")" ]] || return 0
  base="$(change_base)"; [[ -n "$base" ]] || return 0
  git -C "$root" diff --name-only -z --no-renames "$base" "$graded" -- . "${NEUTRAL[@]}" > "$nfile" || return 1
  while IFS= read -r -d '' p; do paths+=("$p"); done < "$nfile"
  (( ${#paths[@]} )) || return 0
  rf="$(mktemp)" || return 1
  printf '%s\n' "$RUNNER" > "$rf"
  out="$(CANON_SUITE_RUNNER="$rf" bash "$SCRIPT_DIR/covering-suites.sh" "$root" --optional "${paths[@]}")" || { rm -f "$rf"; return 1; }
  rm -f "$rf"
  OPT_WANT="$out"
}

# optional_scan — after the logs are classified: OPT_MISS, the wanted suites no ok log at this commit ran; OPT_STAMP, those no ok log
# other than test-sh-optional.log ran (what one new test-sh-optional stamp must hold, so it never drops one it held).
optional_scan() {
  local i l ok have=$'\n' elsewhere=$'\n' got
  OPT_MISS=""; OPT_STAMP=""
  for i in ${FILES[@]+"${!FILES[@]}"}; do
    ok=0; [[ ( "${KINDS[$i]}" == fresh && "${CODES[$i]}" == 0 ) || "${LINES[$i]}" == "covered "* ]] && ok=1
    (( ok )) || continue
    l="$(line2_of "${FILES[$i]}")"; [[ "$l" =~ $only_re ]] || continue
    got="$(only_labels "$l")"$'\n'; have+="$got"
    [[ "${FILES[$i]##*/}" == test-sh-optional.log ]] || elsewhere+="$got"
  done
  while IFS= read -r l; do
    [[ -n "$l" ]] || continue
    [[ "$have" == *$'\n'"$l"$'\n'* ]] || OPT_MISS+=" $l"
    [[ "$elsewhere" == *$'\n'"$l"$'\n'* ]] || OPT_STAMP+="$l"$'\n'
  done <<< "$OPT_WANT"
}

# the rule fast-evidence's verifies list names (t-836a): an optional suite the change touches is not skipped silently. A stale line for
# test-sh-optional.log, which `sprint check-evidence` refuses like any other log.
_rule_suites_optional() {
  local i at=-1 bad
  (( ! wt_dirty || ! ${#FILES[@]} )) || return 0   # tracked edits: every log is already stale
  if ! optional_want; then
    LINES+=("stale test-sh-optional.log exit=? (the optional suites this change needs could not be computed)"$'\n'"  hint: sprint fast-evidence $id"); return 0
  fi
  [[ -n "$OPT_WANT" ]] || return 0
  optional_scan
  [[ -n "$OPT_MISS" ]] || return 0
  for i in ${FILES[@]+"${!FILES[@]}"}; do [[ "${FILES[$i]##*/}" != test-sh-optional.log ]] || at=$i; done
  bad="(the change touches an optional suite no full run starts, and no ok log at this commit ran it:$(safe "$OPT_MISS"))"$'\n'"  hint: sprint fast-evidence $id"
  if (( at < 0 )); then LINES+=("stale test-sh-optional.log exit=? $bad")
  else LINES[$at]="stale test-sh-optional.log exit=${CODES[$at]} $bad"; fi
}

# hint_name_taken <log> — t-ef9c: a hint never names a log that already counts (fresh, exit 0); a stale or failing one is reused.
hint_name_taken() {
  local j
  for j in "${!FILES[@]}"; do [[ "${FILES[$j]}" == "$1" ]] || continue; [[ "${KINDS[$j]}" == fresh && "${CODES[$j]}" == 0 ]] && return 0; return 1; done
  return 1
}
if [[ "$mode" == listed ]]; then listed_want; printf '%s\n' "$LISTED"; exit 0; fi
if [[ "$mode" == fast-labels ]]; then   # t-749b: what `sprint fast-evidence` stamps: `ALL<TAB><why>`, or one label per line
  fast_want
  if [[ -n "$FAST_ALL" ]]; then printf 'ALL\t%s\n' "$FAST_ALL"; else printf '%s\n' "$FAST_WANT"; fi
  exit 0
fi
REDIR=""; [[ ! -d "$edir" ]] || REDIR="$(cd "$edir" && pwd -P)"
FILES=(); KINDS=(); CODES=(); LINES=(); BASES=(); SPECQS=(); STAMPS=(); SHOWNS=(); CHGS=()
for f in "$edir"/*.log; do
  classify_one "$f"
  FILES+=("$f"); KINDS+=("$KIND"); CODES+=("$CODE"); LINES+=("$LINE"); BASES+=("$BASEONLY"); SPECQS+=("$SPECQ"); STAMPS+=("$STAMP"); SHOWNS+=("$SHOWN"); CHGS+=("$CHG")
done
for i in ${FILES[@]+"${!FILES[@]}"}; do
  if [[ "${BASES[$i]}" == 1 && "${CODES[$i]}" =~ ^[01]$ ]]; then   # exit 2: the run itself failed, nothing to re-judge
    g="$(covered_by "${FILES[$i]}")"
    if [[ -n "$g" ]]; then
      what="only tests/board-spec-baseline.json changed since"
      if [[ "${SPECQS[$i]}" == 1 ]]; then what="only tests/board-spec-baseline.json and QUARANTINE comment lines in tests/sprint-check-app.spec.js changed since"; fi
      LINES[$i]="covered $(safe "${FILES[$i]##*/}") exit=${CODES[$i]} (HEAD ${STAMPS[$i]}; $what; re-guarded at ${graded:0:7} by $(safe "${g% *}") over ${g##* } report(s))${SHOWNS[$i]}"
    elif [[ "$(line2_of "${FILES[$i]}")" =~ ^\$\ (bash\ )?(\./)?tests/run-board-spec\.sh(\ |$) ]]; then
      # t-278d: the recipe, so the next stamp neither overwrites the run's log nor leaves its reports outside evidence/.
      LINES[$i]+=$'\n'"  hint: to cover it, keep the run's --out folder inside .tickets/$id/evidence/, then stamp the guard under its OWN name, never this log's (that overwrites it): sprint evidence stamp $id board-spec-guard -- node tests/board-spec-guard.js <those reports>"
    fi
  fi
  if [[ "${KINDS[$i]}" == stale || ( "${KINDS[$i]}" == fresh && "${CODES[$i]}" != 0 ) ]]; then
    g="$(suite_covered_by "$i")"
    if [[ "$g" == hint\|* ]]; then
      # t-ef9c: the exact re-run, under a name no log has yet, so it never overwrites an earlier re-run
      k=""; while hint_name_taken "$edir/test-sh-only$k.log"; do k=$(( ${k:-1} + 1 )); done
      LINES[$i]+=$'\n'"  hint: to cover it, stamp the missing suites: sprint evidence stamp $id test-sh-only$k -- scripts/test.sh${g#hint|}"
    elif [[ -n "$g" ]]; then
      IFS='|' read -r a what n <<< "$g"
      LINES[$i]="covered $(safe "${FILES[$i]##*/}") exit=${CODES[$i]} (HEAD ${STAMPS[$i]}; $what; re-run at ${graded:0:7} by $(safe "$a") over $n suite(s))${SHOWNS[$i]}"
    fi
  fi
  # t-749b: the fast log must run every covering suite; test-sh.log (the close's test-stamp reads only it) must not be an --only re-run
  if [[ "${FILES[$i]##*/}" == test-sh-fast.log ]]; then
    if [[ "${KINDS[$i]}" == fresh && "${CODES[$i]}" == 0 ]]; then fast_check "$i"
    elif [[ "${LINES[$i]}" != *$'\n'"  hint: "* ]]; then LINES[$i]+=$'\n'"  hint: sprint fast-evidence $id"; fi
  elif [[ "${FILES[$i]##*/}" == test-sh.log && "${KINDS[$i]}" == fresh && "$(line2_of "${FILES[$i]}")" =~ $only_re ]]; then   # any project command is a full run; only canon's --only re-run is not
    LINES[$i]="stale test-sh.log exit=${CODES[$i]} (a scripts/test.sh --only re-run, not the full suite)${SHOWNS[$i]}"$'\n'"  hint: sprint evidence stamp $id test-sh --clean-copy -- scripts/test.sh"
  fi
  # t-b5a6: a full suite the evaluator could reuse, under a name the close's test-stamp does not read
  if [[ ! -e "$edir/test-sh.log" ]] && { [[ "${KINDS[$i]}" == fresh && "${CODES[$i]}" == 0 ]] || [[ "${LINES[$i]}" == "covered "* ]]; } && [[ "$(line2_of "${FILES[$i]}")" =~ $full_re ]]; then
    LINES[$i]+=$'\n'"  hint: test-stamp reads only test-sh.log: stamp the full suite as test-sh: sprint evidence stamp $id test-sh -- scripts/test.sh"
  fi
done
if [[ "$mode" == optional-labels ]]; then   # what `sprint fast-evidence` stamps as test-sh-optional: nothing when all have run
  optional_want || die "the optional suites this change needs could not be computed"
  if [[ -n "$OPT_WANT" ]]; then optional_scan; [[ -z "$OPT_MISS" ]] || printf '%s' "$OPT_STAMP"; fi
  exit 0
fi
if (( TSV )); then
  for i in ${FILES[@]+"${!FILES[@]}"}; do printf '%s\t%s\t%s\n' "${LINES[$i]%% *}" "${CODES[$i]}" "$(safe "${FILES[$i]##*/}")"; done
else
  listed_check
  _rule_suites_optional
  for l in ${LINES[@]+"${LINES[@]}"}; do echo "$l"; done
fi
exit 0
