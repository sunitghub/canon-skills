# shellcheck shell=bash
# ── Chained hook (t-2194) ───────────────────────────────────────────────────
# A hook that was in place before canon's moves to pre-commit.local; it runs first, always, with the same
# arguments and stdin, from the repo root. Its non-zero exit fails the commit before any canon check.
_CHAIN_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || _CHAIN_ROOT=""
[ -z "$_CHAIN_ROOT" ] || cd "$_CHAIN_ROOT" || exit 1
_CHAIN_HOOK=$(git rev-parse --git-path hooks/pre-commit.local 2>/dev/null) || _CHAIN_HOOK=""
if [ -n "$_CHAIN_HOOK" ] && [ -x "$_CHAIN_HOOK" ]; then
  "$_CHAIN_HOOK" "$@" || exit $?
fi

# t-e398: every exit from here on ends with one result line, so `git commit … | tail -1` can never hide a refusal (t-3a9c's release)
trap 'echo "[pre-commit] exit $?"' EXIT

# ── Secret scan (t-5988) ─────────────────────────────────────────────────────
# A credential in a commit is in history for good: refuse it before the commit exists. `git commit --no-verify` is the deliberate override.
SECRET_SCAN="$CANON_ROOT/tools/secret-scan.sh"
if [ ! -f "$SECRET_SCAN" ]; then
  echo ""
  echo "[pre-commit] BLOCKED — the secret scan is missing ($SECRET_SCAN): a scan that cannot run is not a clean one."
  echo "  Run canon update (it refreshes this hook), or commit with --no-verify on purpose."
  exit 1
fi
_scan_rc=0; bash "$SECRET_SCAN" --staged || _scan_rc=$?
if [ "$_scan_rc" -ne 0 ]; then
  echo ""
  if [ "$_scan_rc" -eq 1 ]; then
    echo "[pre-commit] BLOCKED — the staged change adds what looks like a secret (above)."
  else
    echo "[pre-commit] BLOCKED — the secret scan could not run (exit $_scan_rc, above): a scan that failed is not a clean one."
  fi
  echo "  Fix it, or commit with --no-verify on purpose."
  exit 1
fi

TKT_BIN="$CANON_ROOT/tools/tkt"
[ -f "$TKT_BIN" ] || TKT_BIN=$(command -v tkt 2>/dev/null || command -v tk 2>/dev/null || true)

GIT_ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0

# ── Direct ticket status edit detection ─────────────────────────────────────
# Block commits that flip a ticket directly to closed — that bypasses sprint complete.
DIRECT_CLOSE=""
DIRECT_OPEN=""
while IFS= read -r ticket_file; do
  # Skip tickets with no prior committed version — a never-before-committed file
  # shows its entire content as added lines, so this check can't distinguish a
  # legitimate sprint-complete close (done before the file's first commit) from
  # a hand-edit bypass. Other layers (tkt close's own refusal, the CLI's
  # structural gates) remain the primary defense for that narrower case.
  git cat-file -e "HEAD:$ticket_file" 2>/dev/null || continue
  ticket_diff=$(git diff --cached -- "$ticket_file" 2>/dev/null)
  # A legitimate CLI close (sprint complete / tkt close) co-adds a `closed:` marker line
  # in the same diff via tkt's cmd_set_status; a bare hand-edit of status does not (t-dec8).
  # Only the marker-less status flip is a hand-edit bypass worth blocking — this is what
  # lets a real sprint-complete close of a previously-committed (e.g. interim-committed
  # in_progress) ticket through, which the old "never-committed only" exemption could not.
  if echo "$ticket_diff" | grep -q "^+status: closed"; then
    echo "$ticket_diff" | grep -q "^+closed:" || DIRECT_CLOSE=1
  fi
  echo "$ticket_diff" | grep -q "^+status: in_progress" && DIRECT_OPEN=1
done < <(git diff --cached --name-only 2>/dev/null | grep "^\.tickets/")

if [ -n "$DIRECT_CLOSE" ]; then
  echo ""
  echo "[pre-commit] BLOCKED — ticket closed by direct file edit."
  echo "  Use 'sprint complete' instead of editing status: closed manually."
  exit 1
fi
if [ -n "$DIRECT_OPEN" ]; then
  echo ""
  echo "[pre-commit] WARNING — ticket set to in_progress by direct file edit."
  echo "  Prefer 'sprint start' to open a sprint properly."
fi

# ── Active tickets (open + in_progress) ─────────────────────────────────────
TICKETS=""
if [ -n "$TKT_BIN" ]; then
  TICKETS=$(
    { "$TKT_BIN" ls --status=in_progress 2>/dev/null || true;
      "$TKT_BIN" ls --status=open        2>/dev/null || true; } \
    | grep -v "^No tickets" | head -5
  )
fi

# ── High-risk Sign-off gate ──────────────────────────────────────────────────
# Block commits when the active sprint is high-risk and Sign-off is unchecked.
_signoff_section() {
  awk '/^## Sign-off[[:space:]]*$/{f=1;next} /^## /{f=0} f' "$1"
}
ACTIVE_ID=$(cat "$GIT_ROOT/.tickets/ACTIVE" 2>/dev/null | tr -d '[:space:]')
if [ -n "$ACTIVE_ID" ]; then
  ACTIVE_PLAN="$GIT_ROOT/.tickets/$ACTIVE_ID/plan.md"
  if [ -f "$ACTIVE_PLAN" ] && grep -qiE 'tier[[:space:]]*:?[[:space:]]*\*{0,2}high-risk' "$ACTIVE_PLAN"; then
    if _signoff_section "$ACTIVE_PLAN" | grep -qE '^[[:space:]]*[-*] \[ \]'; then
      echo ""
      echo "[pre-commit] BLOCKED — high-risk sprint $ACTIVE_ID has unchecked Sign-off."
      echo "  Check the approval box in .tickets/$ACTIVE_ID/plan.md ## Sign-off before committing."
      exit 1
    fi
  fi
fi

# ── Test suite ───────────────────────────────────────────────────────────────
TEST_RUNNER="$GIT_ROOT/scripts/test.sh"
# t-7db9: a commit of records only (.tickets/, the root HANDOFF/LEARNINGS/DECISIONS files) runs no code, so the suite proves nothing
# about it (and a suite that cannot run here refused tkt merge-pr's record commit). --no-renames: a `git mv` of code into .tickets/
# must show its old path too. Nothing staged keeps the suite.
RECORDS_ONLY=0
STAGED_PATHS="$(git diff --cached --name-only --no-renames 2>/dev/null)"
if [ -n "$STAGED_PATHS" ]; then
  RECORDS_ONLY=1
  while IFS= read -r p; do
    case "$p" in
      .tickets/*|HANDOFF.md|LEARNINGS.md|LEARNINGS-*.md|DECISIONS.md|DECISIONS-*.md) ;;
      *) RECORDS_ONLY=0; break ;;
    esac
  done <<< "$STAGED_PATHS"
fi
if [[ "$RECORDS_ONLY" == 1 && -x "$TEST_RUNNER" ]]; then
  echo "[pre-commit] Records only (.tickets/, HANDOFF, LEARNINGS, DECISIONS): test suite skipped."
elif [[ -x "$TEST_RUNNER" ]]; then
  # t-2912: a project with tests/suite-map.txt runs only the suites that cover the staged paths (tools/covering-suites.sh owns the
  # rule); any path the map does not cover runs the full suite, and a map that fails its self-check blocks the commit. No map: the
  # full suite, as before. The close's full-suite stamp stays the gate.
  ONLY_ARGS=()
  if [ -f "$GIT_ROOT/tests/suite-map.txt" ]; then
    COVER="$CANON_ROOT/tools/covering-suites.sh"
    # t-1941: --precommit, so a hub's map row (HUB: tools/sprint, tools/tkt, ...) runs its callers here; the close still stamps the full suite
    _cov_rc=0; cover_out="$(bash "$COVER" "$GIT_ROOT" --precommit --staged 2>&1)" || _cov_rc=$?
    if [ "$_cov_rc" -ne 0 ]; then
      echo ""
      echo "[pre-commit] BLOCKED — tests/suite-map.txt could not pick the suites (exit $_cov_rc):"
      echo "$cover_out" | sed 's/^/  /'
      echo "  Fix the row it names, or commit with --no-verify on purpose."
      exit 1
    fi
    if grep -q '^ALL	' <<< "$cover_out"; then
      echo "[pre-commit] Full suite:"
      grep '^ALL	' <<< "$cover_out" | cut -f2- | sed 's/^/  /'
    else
      _total="$(bash "$TEST_RUNNER" --list 2>/dev/null | grep -c . || true)"
      echo "[pre-commit] Covering suites (tests/suite-map.txt): $(grep -c '^LABEL	' <<< "$cover_out") of $_total"
      while IFS='	' read -r _k _label _why; do
        [ "$_k" = LABEL ] || continue   # cover_out carries the tool's stderr too
        echo "  $_label  <- $_why"
        ONLY_ARGS+=(--only "$_label")
      done <<< "$cover_out"
    fi
  fi
  [ "${#ONLY_ARGS[@]}" -gt 0 ] || echo "[pre-commit] Running test suite..."
  _t0=$SECONDS
  # t-e398: a full run on a clean tree goes to a clean copy of the staged tree and is kept by tree (evidence.sh precommit), so the
  # ticket's test-sh stamp of the same content copies it instead of running the suite again. Anything else runs in place, as before.
  _cached=0 _why="" _pc_rc=0
  # t-a76d: with HEAD exactly on the release tag v<VERSION> a gate file's edit makes canon-go read this checkout as a changed release install, so
  # every suite that reaches `sprint complete` is refused. The commit ends that state, so the covering suites run in the same clean copy (HEAD = a child).
  _at_tag=""
  if [ "${#ONLY_ARGS[@]}" -gt 0 ]; then
    _ver="" _tagc=""
    [ ! -f "$GIT_ROOT/VERSION" ] || _ver="$(tr -d ' \t\r\n' < "$GIT_ROOT/VERSION" 2>/dev/null || true)"
    [ -z "$_ver" ] || _tagc="$(git rev-parse -q --verify "refs/tags/v$_ver^{commit}" 2>/dev/null || true)"
    # a non-empty tag commit: with no tag and no commit yet both sides are empty, which must never read as "at the tag"
    if [ -n "$_tagc" ] && [ "$_tagc" = "$(git rev-parse -q --verify HEAD 2>/dev/null || true)" ]; then
      _at_tag="v$_ver"
      echo "[pre-commit] HEAD is release tag $_at_tag: covering suites run in a clean copy of the staged tree"
    fi
  fi
  if [ "${#ONLY_ARGS[@]}" -eq 0 ] || [ -n "$_at_tag" ]; then
    if [ "${CANON_PRECOMMIT_IN_PLACE:-}" = 1 ]; then _why="CANON_PRECOMMIT_IN_PLACE=1"
    elif [ ! -f "$CANON_ROOT/tools/evidence.sh" ]; then _why="this install has no tools/evidence.sh"
    else
      test_output="$(env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_AUTHOR_DATE bash "$CANON_ROOT/tools/evidence.sh" precommit -- scripts/test.sh ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} 2>&1)" || _pc_rc=$?
      _last="$(printf '%s\n' "$test_output" | tail -n1)"
      if [ "$_pc_rc" -eq 125 ] && [ "${_last#not cached: }" != "$_last" ]; then _why="${_last#not cached: }"   # it could not run the suite at all
      else _cached=1; fi
    fi
    [ "$_cached" = 1 ] || echo "[pre-commit] not cached: $_why ($([ -n "$_at_tag" ] && echo "the covering suites" || echo "the full suite") run in place)"
  fi
  # git exports its own repo into a hook (GIT_INDEX_FILE and GIT_PREFIX always, GIT_DIR from a linked worktree, GIT_WORK_TREE when the caller set it). A suite that runs
  # `git init`/`config`/`worktree` in a temp dir would act on THIS repo instead (t-ce0b). Only the suite is cleaned: the checks
  # above and below need the commit's own index (evidence.sh precommit keeps it: its write-tree reads the commit's index; its copy unsets them).
  # git (seen on 2.54) also exports the commit's GIT_AUTHOR_NAME/EMAIL/DATE: a suite test that commits would take your identity over its own config.
  if [ "$_cached" = 1 ]; then
    if [ "$_pc_rc" -ne 0 ]; then
      echo "[pre-commit] BLOCKED — test suite failed (clean copy of the staged tree):"
      echo "$test_output"
      exit 1
    fi
  else
    _ip_rc=0
    test_output="$(env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_PREFIX -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_AUTHOR_DATE bash "$TEST_RUNNER" ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} 2>&1)" || _ip_rc=$?
    # t-fe6e: the in-place run's suites as events (the clean-copy run above logs its own); observer-only, never changes the outcome
    if [ -f "$CANON_ROOT/tools/evidence.sh" ] && _ip_log="$(mktemp "${TMPDIR:-/tmp}/canon-precommit-run.XXXXXX" 2>/dev/null)"; then
      printf '%s\n' "$test_output" > "$_ip_log" 2>/dev/null || true
      _ip_scope=""; [ "${#ONLY_ARGS[@]}" -eq 0 ] || _ip_scope=only
      bash "$CANON_ROOT/tools/evidence.sh" emit-run pre-commit-in-place "$_ip_log" "$_ip_rc" $_ip_scope </dev/null >/dev/null || true
      rm -f "$_ip_log"
    fi
    if [ "$_ip_rc" -ne 0 ]; then
      echo "[pre-commit] BLOCKED — test suite failed:"
      echo "$test_output"
      exit 1
    fi
  fi
  echo "[pre-commit] Tests passed ($((SECONDS - _t0))s)."
fi

# ── Windows .cmd wrapper coverage check (advisory) ──────────────────────────
while IFS= read -r f; do
  [[ "$f" == tools/* ]] || continue
  base="${f#tools/}"
  # Only check .sh files or extensionless files (skip .cmd, .json, etc.)
  if [[ "$base" == *.sh ]]; then
    name="${base%.sh}"
  elif [[ "$base" != *.* ]]; then
    name="$base"
  else
    continue
  fi
  if [[ ! -f "$GIT_ROOT/tools/${name}.cmd" ]]; then
    echo ""
    echo "[pre-commit] NOTICE: $f staged without tools/${name}.cmd"
    echo "  Windows users need a .cmd wrapper. Generate one:"
    echo "    $CANON_ROOT/scripts/gen-cmd-wrapper.sh $name"
  fi
done < <(git diff --cached --name-only --diff-filter=A 2>/dev/null)

# ── Wrapup and ticket reminders ──────────────────────────────────────────────
CLAUDE_MD="$GIT_ROOT/CLAUDE.md"
WRAPUP_REGISTERED=0
if [ -f "$CLAUDE_MD" ] && grep -qF "wrapup" "$CLAUDE_MD" 2>/dev/null; then
  WRAPUP_REGISTERED=1
fi

[ -n "$TICKETS" ] || [ "$WRAPUP_REGISTERED" = "1" ] || exit 0

echo ""
echo "[pre-commit] Before committing, verify:"
N=0
if [ -n "$TICKETS" ]; then
  N=$(( N + 1 ))
  echo "  $N. Open/in-progress tickets — should any be closed first?"
  echo "$TICKETS" | sed 's/^/     /'
fi
if [ "$WRAPUP_REGISTERED" = "1" ]; then
  N=$(( N + 1 ))
  echo "  $N. Run /wrapup if not already done for these changes."
fi

# Block when wrapup is registered AND tickets are still open
if [ "$WRAPUP_REGISTERED" = "1" ] && [ -n "$TICKETS" ]; then
  echo ""
  echo "[pre-commit] BLOCKED — open tickets exist and wrapup is registered."
  echo "  Run /wrapup, then 'sprint complete' to close the ticket before committing."
  exit 1
fi

exit 0
