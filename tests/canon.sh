#!/usr/bin/env bash
# canon.sh — launcher single-instance + /cockpit landing tests (t-9917).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  echo "canon: skipped (python3/curl not both present)"
  exit 0
fi

# ── T4: single-instance — a second launch must NOT start a second server ──────
# We simulate "already running" by occupying the port with a server, then assert
# the launcher's port-in-use path is taken (it prints "already running" + opens
# the URL rather than binding). We drive the launcher with a stub browser opener
# and a very short timeout so it can't block.

PORT="$(python3 - <<'PY'
import socket
s=socket.socket(); s.bind(('127.0.0.1',0)); print(s.getsockname()[1]); s.close()
PY
)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"; [[ -n "${SRV:-}" ]] && kill "$SRV" 2>/dev/null || true' EXIT

# occupy the port with the real server (the Go board, t-15d8)
BOARD="$(build_board "$WORK/bin")"
CANON_HOME="$WORK/.canon" COCKPIT_STATE_DIR="$WORK/state" SPRINT_CHECK_NO_BROWSER=1 SPRINT_CHECK_ROOT="$ROOT" "$BOARD" "$PORT" >/dev/null 2>&1 &
SRV=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/api/projects" && break; sleep 0.1; done

# launcher with a stubbed browser opener on PATH so it can't actually open a browser
STUBDIR="$WORK/stub"; mkdir -p "$STUBDIR"
cat > "$STUBDIR/open" <<'SH'
#!/usr/bin/env bash
echo "STUB-OPEN $*" >> "$CC_OPEN_LOG"
SH
chmod +x "$STUBDIR/open"

CC_OPEN_LOG="$WORK/open.log"; : > "$CC_OPEN_LOG"
# Run the launcher; because the port is in use it must hit the single-instance
# branch (print "already running", open URL, exit 0) WITHOUT starting a server.
set +e; out="$(CC_OPEN_LOG="$CC_OPEN_LOG" PATH="$STUBDIR:$PATH" "$ROOT/tools/canon" "$PORT" 2>&1)"; code=$?; set -e
assert_eq "0" "$code"   # t-9a2d: the single-instance branch opens the board and exits 0
assert_eq "The Cockpit is already running on port $PORT. Opening it." "$(grep -F 'already running' <<<"$out")"
# Windows' canon-win.cmd prints the same line (cmd syntax; it runs only on Windows, so its text is pinned here)
grep -qxF '  echo The Cockpit is already running on port %PORT%. Opening it.' "$ROOT/tools/canon-win.cmd" || fail "canon: canon-win.cmd's already-running line drifted"

# still exactly one listener on the port (the launcher didn't bind a second)
n="$(lsof -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | sort -u | wc -l | tr -d ' ')"
[[ "$n" == "1" ]] || fail "canon: expected exactly 1 listener after 2nd launch, found $n"

# ── T5: /cockpit landing serves the Projects page with key elements ───────────
# t-9b2d/t-783a/t-565f: a page's CSS and JS live under /static/. read_static fetches every asset the page names
# through the same server and follows each module's `from './x.js'` imports, as the browser does. It sets
# STATIC_BODY (all the assets' text) and STATIC_SEEN (" /static/a.js /static/b.css "). Not called in $(…), so fail exits.
read_static() {
  local label="$1" queue asset asset_body dep
  queue="$(grep -oE '/static/[a-z0-9-]+\.(css|js)' <<<"$2" | sort -u || true)"
  STATIC_BODY=""; STATIC_SEEN=" "
  while [[ -n "$queue" ]]; do
    asset="${queue%%$'\n'*}"
    if [[ "$queue" == *$'\n'* ]]; then queue="${queue#*$'\n'}"; else queue=""; fi
    if [[ "$STATIC_SEEN" == *" $asset "* ]]; then continue; fi
    STATIC_SEEN+="$asset "
    asset_body="$(curl -sf -H 'Host: localhost' "http://127.0.0.1:$PORT$asset")" || fail "canon: $label asset $asset is not served"
    STATIC_BODY+=$'\n'"$asset_body"
    for dep in $(grep -oE "from '\./[a-z0-9-]+\.js'" <<<"$asset_body" | sed -E "s|from '\./(.*)'|/static/\1|" || true); do
      queue+=$'\n'"$dep"; queue="${queue#$'\n'}"
    done
  done
}
page="$(curl -s -H 'Host: localhost' "http://127.0.0.1:$PORT/cockpit")"
read_static cockpit "$page"
page+="$STATIC_BODY"
# t-565f: the shell's page names only cockpit-main.js; its sections arrive through imports.
[[ "$STATIC_SEEN" == *" /static/cockpit-core.js "* && "$STATIC_SEEN" == *" /static/cockpit-projects.js "* ]] || fail "canon: the shell's module imports were not followed (no cockpit-core.js/cockpit-projects.js)"
grep -q "<title>Canon Cockpit</title>" <<<"$page" || fail "canon: /cockpit missing Canon Cockpit title"
grep -q "Add Project" <<<"$page" || fail "canon: /cockpit missing Add Project"
grep -q "class=\"projbar\"" <<<"$page" || fail "canon: /cockpit missing the Projects section bar"
grep -q "escAttr" <<<"$page" || fail "canon: /cockpit missing quote-safe escAttr (XSS guard)"
# the page must NOT use inline onclick with interpolated user data (uses data-attr + listeners)
grep -q "onclick=\"dereg(" <<<"$page" && fail "canon: /cockpit still has inline onclick with interpolated data (XSS risk)"

# ── Phase 2a: tab bar + iframe + persistence + card stats (t-a55a) ───────────
grep -q 'class="tab pinned active"' <<<"$page" || fail "canon: /cockpit missing pinned (non-dismissable) Projects tab"
grep -q 'data-tab="projects"' <<<"$page" || fail "canon: /cockpit Projects tab not wired"
grep -q "openProject(" <<<"$page" || fail "canon: /cockpit green > not wired to openProject"
grep -q "function closeTab" <<<"$page" || fail "canon: /cockpit missing closeTab"
grep -qE "f\.src=.?/\?project=" <<<"$page" || fail "canon: /cockpit project tab iframe not pointed at /?project="
grep -q "canon-cockpit-tabs" <<<"$page" || fail "canon: /cockpit missing localStorage tab persistence key"
grep -q "byId.get(id)" <<<"$page" || fail "canon: /cockpit restore does not drop deregistered projects"
grep -q "/api/project-stats?project=" <<<"$page" || fail "canon: /cockpit card stats not project-scoped"

# The embedded board (app.html and its modules) must carry the project-scoping fetch wrapper
board="$(curl -s -H 'Host: localhost' "http://127.0.0.1:$PORT/?project=x")"
# t-1543: the board names only its entry module; read_static follows the imports.
read_static board "$board"
board+="$STATIC_BODY"
[[ "$STATIC_SEEN" == *" /static/board-core.js "* ]] || fail "canon: the board's module imports were not followed (no board-core.js)"
grep -q "__canonProject" <<<"$board" || fail "canon: the board missing the ?project fetch wrapper"
# t-2758: the board reads the shell-passed ?theme before first paint, in theme-boot.js (behaviour: tests/sprint-check-theme.js)
grep -qF '<script src="/static/theme-boot.js" data-page="board"></script>' "$ROOT/tools/sprint-check-app/app.html" || fail "canon: app.html does not load theme-boot.js for the board"
grep -qF "get('theme')" "$ROOT/tools/sprint-check-app/static/theme-boot.js" || fail "canon: the board does not honor shell-passed ?theme"
grep -q "&theme=" <<<"$page" || fail "canon: project iframe src does not carry the shell theme"

# ── Phase 2b-ii: the wrapper scopes WRITE POSTs, not just reads (t-8485) ──────
# A WRITE_RE covering the editable-tab write set (status/body/manual/ci/visual + doc)
# must be present, and the wrapper must scope POST/PUT (not only GET). The OUT
# set (cockpit/version/ci/headless) must NOT appear in WRITE_RE. t-1780:
# worktree create/unlock moved OUT of the OUT-set — they're project-scoped now.
grep -q "WRITE_RE" <<<"$board" || fail "canon: the board missing WRITE_RE (write POSTs not scoped)"
write_re_line="$(grep -m1 "const WRITE_RE" <<<"$board")"
for tok in status body manual '|ci|' visual doc tickets 'worktrees\$' worktree-unlock ticket-commit; do
  grep -q "$tok" <<<"$write_re_line" || fail "canon: WRITE_RE missing the '$tok' write path"
done
for bad in cockpit version ci-workflow headless; do
  grep -q "$bad" <<<"$write_re_line" && fail "canon: WRITE_RE must NOT scope OUT-set path '$bad'"
done
# t-1780: worktrees/worktree-lock read paths must now be in READ_RE too — a
# shared multi-project instance otherwise showed the shell's launch-time
# project's worktrees under any tab (live-reproduced, Windows).
read_re_line="$(grep -m1 "const READ_RE" <<<"$board")"
for tok in worktrees worktree-lock ticket-commit; do
  grep -q "$tok" <<<"$read_re_line" || fail "canon: READ_RE missing the '$tok' read path (t-1780)"
done
# the wrapper must act on writes, not GET-only (method POST/PUT branch present)
grep -qE "method *=== *'POST'|method *=== *\"POST\"" <<<"$board" || fail "canon: fetch wrapper is still GET-only (does not scope POST writes)"

# ── Phase 3: embedded-board chrome stripped + folder-path breadcrumb (t-6a74) ─
# The marker is applied client-side from __canonProject; assert the mechanism +
# the marker-scoped hide CSS + folder-path logic are present in the served board.
grep -q "canon-proj-embed" <<<"$board" || fail "canon: the board missing canon-proj-embed marker mechanism"
grep -q "classList.add('canon-proj-embed')" <<<"$board" || fail "canon: canon-proj-embed not applied from __canonProject context"
grep -qF 'class="brand-text"' <<<"$board" || fail "canon: brand text not wrapped in .brand-text (can't hide separately from icon)"
# hide rules present for version/theme/help, scoped to the marker (t-8d98: #s-daemon
# removed from app.html entirely — the sidebar daemon widget moved to this Cockpit
# shell's own Admin panel, so there's nothing left to hide-on-embed)
for sel in "#h-version" "#theme-toggle" "#tour-btn" ".brand-text"; do
  grep -qF "html.canon-proj-embed $sel" <<<"$board" || fail "canon: missing embed hide rule for $sel"
done
# CI button is KEPT (must NOT be in the hide list)
grep -qF "html.canon-proj-embed #btn-ci-setup" <<<"$board" && fail "canon: #btn-ci-setup must NOT be hidden in embed (CI kept per t-6a74)"
# folder-path breadcrumb: embedded shows git.root
grep -q "canon-proj-embed" <<<"$board" && grep -qE "git\??\.root" <<<"$board" || fail "canon: embedded breadcrumb does not use git.root folder path"
# must scope to canon-proj-embed, NOT the t-ddc8 body.embed agent-terminal mode
grep -qE "html\.canon-proj-embed #h-version" <<<"$board" || fail "canon: hide rules must key on canon-proj-embed"
grep -qE "body\.embed #h-version" <<<"$board" && fail "canon: must NOT hide chrome via body.embed (that's the t-ddc8 agent mode)"

# ── Phase 2b-i: shell Admin panel (t-5dc2) ───────────────────────────────────
# Admin nav item + view, daemon panel (status/version/uptime/restart), 3 tiles
# (incl. Active projects), sessions list — all from EXISTING endpoints. Plus the
# daemon uptime_secs plumbing. Assertions run on the served cockpit.html ($page).
grep -qF 'id="nav-admin"' <<<"$page" || fail "canon: missing Admin nav item"
grep -qF "showView('admin')" <<<"$page" || fail "canon: Admin nav not wired to showView"
grep -qF 'id="view-admin"' <<<"$page" || fail "canon: missing #view-admin section"
grep -qF 'id="ad-ver-daemon"' <<<"$page" || fail "canon: Admin missing the cockpit-daemon version row"
grep -qF 'id="ad-uptime"' <<<"$page" || fail "canon: Admin missing Daemon Uptime row"
grep -qF "Daemon Uptime" <<<"$page" || fail "canon: Admin Uptime row not relabeled Daemon Uptime (t-ade9)"
grep -qF 'id="ad-shell-uptime"' <<<"$page" || fail "canon: Admin missing Cockpit Uptime row (t-ade9)"
grep -qF "Cockpit Uptime" <<<"$page" || fail "canon: Admin missing Cockpit Uptime label (t-ade9)"
grep -qF "shell_uptime_secs" <<<"$page" || fail "canon: Admin should read shell_uptime_secs from /api/cockpit (t-ade9)"
grep -qF 'id="ad-restart"' <<<"$page" || fail "canon: Admin missing Restart button"
grep -qF 'id="ad-stop"' <<<"$page" || fail "canon: Admin missing Stop button (t-a30c)"
for tile in ad-tile-projects ad-tile-agents ad-tile-active; do
  grep -qF "id=\"$tile\"" <<<"$page" || fail "canon: Admin missing tile $tile"
done
grep -qF "Active projects" <<<"$page" || fail "canon: Admin third tile should be 'Active projects'"
grep -qF 'id="ad-sessions"' <<<"$page" || fail "canon: Admin missing sessions list"
grep -qF "/api/cockpit-restart" <<<"$page" || fail "canon: Admin Restart not wired to /api/cockpit-restart"
grep -qF "/api/cockpit-stop" <<<"$page" || fail "canon: Admin Stop not wired to /api/cockpit-stop (t-a30c)"
grep -qF "running_build" <<<"$page" || fail "canon: Admin uptime should read cockpit.running_build.uptime_secs"
# t-a30c: Admin's Stop is a genuinely new capability (stop WITHOUT relaunch,
# distinct from Restart's kill+relaunch) — /api/cockpit-stop is a deliberate
# addition here, not a violation of Admin reusing existing endpoints below.
for ep in "/api/cockpit" "/api/v1/sessions" "/api/cockpit-restart" "/api/cockpit-stop" "/api/version" "/api/projects"; do
  grep -qF "$ep" <<<"$page" || fail "canon: Admin should use existing endpoint $ep"
done
# Stop button must never call the daemon's token-gated /shutdown or reference
# a boot token — OS pid-kill only, preserving the t-ddc8 boundary (t-a30c).
grep -qF "/shutdown" <<<"$page" && fail "canon: Admin Stop must not call the daemon's /shutdown (t-ddc8)"

# daemon /version exposes uptime_secs (t-5dc2): assert the board passes it through
grep -qF "uptime_secs" <<<"$page" || fail "canon: cockpit.html does not read uptime_secs"

# t-ffb9: Admin panel debug-logging toggle — wired to /api/cockpit-debug,
# reflects debug_enabled from running_build (never trusts only client state),
# and never calls the daemon's token-gated /shutdown or references a token.
grep -qF 'id="ad-debug-toggle"' <<<"$page" || fail "canon: Admin missing debug-logging toggle"
grep -qF "/api/cockpit-debug" <<<"$page" || fail "canon: Admin debug toggle not wired to /api/cockpit-debug"
grep -qF "debug_enabled" <<<"$page" || fail "canon: Admin debug toggle should read debug_enabled from running_build"

# t-5dc2: every --col-* referenced in cockpit.html must be defined (undefined token → unstyled).
# Note: `grep -- ` so a "--col-*" pattern isn't parsed as options.
# t-783a: the shell's CSS lives in static/cockpit-*.css, so uses and definitions are read from the page and those files.
# t-be64: the palette (--col-*) is defined once, in static/tokens.css.
CKSRC="$(cat "$ROOT/tools/sprint-check-app/cockpit.html" "$ROOT/tools/sprint-check-app/static/tokens.css"; for f in "$ROOT"/tools/sprint-check-app/static/cockpit-*.css; do if [[ -f "$f" ]]; then cat "$f"; fi; done)"
grep -qE 'var\(--col-[a-z]+\)' <<<"$CKSRC" || fail "canon: no --col-* use found in the shell sources (the check would pass vacuously)"
for tok in $(grep -oE 'var\(--col-[a-z]+\)' <<<"$CKSRC" | sed 's/var(//;s/)//' | sort -u); do
  grep -qF -- "${tok}:" <<<"$CKSRC" || fail "canon: cockpit.html uses ${tok} but never defines it"
done

# ── Skill Eval view (t-23d8, t-0e8b): opened from a Projects card; Upkeep is removed ─────
grep -qF "showView('skill-eval')" <<<"$page" || fail "canon: openSkillEvalFor must show the Skill Eval view"
grep -qF 'id="view-skill-eval"' <<<"$page" || fail "canon: missing #view-skill-eval section"
grep -qF 'id="se-back"' <<<"$page" || fail "canon: Skill Eval missing its ← Board button"
! grep -qiF "upkeep" <<<"$page" || fail "canon: the shell still mentions Upkeep (removed, t-0e8b)"

# ── Help/tour overlay (t-c5e7) ───────────────────────────────────────────────
grep -qF 'id="help-overlay"' <<<"$page" || fail "canon: missing Help overlay"
grep -qF 'id="help-btn"' <<<"$page" || fail "canon: Help button not given an id (still a stub?)"
grep -qF "openHelp()" <<<"$page" || fail "canon: Help button not wired to openHelp"
grep -qF "Help (coming soon)" <<<"$page" && fail "canon: Help is still a 'coming soon' stub"
grep -qF 'id="help-close"' <<<"$page" || fail "canon: Help overlay missing a close control"
grep -qF "closeHelp" <<<"$page" || fail "canon: Help overlay missing close handler"
grep -qF "hv-canon" <<<"$page" || fail "canon: Help missing the Versions block"
for kw in "One window" "Admin" "Update"; do
  grep -qF "$kw" <<<"$page" || fail "canon: Help content missing section '$kw'"
done
grep -qF "/api/version" <<<"$page" || fail "canon: Help should read /api/version for the Versions block"

# ── Phase 2b-iii: in-tab agent session + refresh/close guard (t-0db3) ─────────
# (a) In-tab agent session reuses the board's Resume/cockpit path: canon-proj-embed
#     must NOT hide the Resume affordance or the cockpit overlay (Part A). The board
#     ($board) is /?project=<id>-scoped so the agent runs against the tab's project.
for hidden in "card-start" "#cockpit-overlay" "\.resume"; do
  grep -qE "html\.canon-proj-embed [^{]*${hidden}" <<<"$board" && fail "canon: canon-proj-embed must NOT hide the in-tab agent affordance ($hidden)"
done
grep -q "canon-proj-embed" <<<"$board" || fail "canon: board embed marker missing (Part A relies on the ?project tab)"
# (b) Live-session detection: the shell polls /api/v1/sessions (through sessions-api.js) and matches a
#     session's project_root to the tab's project path.
grep -qF "/api/v1/sessions" <<<"$page" || fail "canon: 2b-iii live detection must poll /api/v1/sessions"
grep -qF "project_root" <<<"$page" || fail "canon: 2b-iii must match session project_root to the tab"
grep -qE "liveTabIds" <<<"$page" || fail "canon: 2b-iii missing the live-tab set"
grep -qE "function pollSessions|pollSessions *=" <<<"$page" || fail "canon: 2b-iii missing the session poller"
# (c) Guarded closeTab: warns when live, closes immediately when idle (never a
#     silent orphan/kill). Assert closeTab checks liveTabIds before removing.
#     (flatten newlines — BSD grep has no -P/-z multiline).
page_flat="$(printf '%s' "$page" | tr '\n' ' ')"
grep -qE "function closeTab\(id\)\{ *if\(liveTabIds\.has" <<<"$page_flat" || fail "canon: closeTab must consult liveTabIds (guard) before removing a tab"
grep -qF 'id="closeWarn"' <<<"$page" || fail "canon: missing close-tab warning modal"
for act in "Keep working" "End without saving" "Save &amp; End"; do
  grep -qF "$act" <<<"$page" || fail "canon: close-warn modal missing action '$act'"
done
grep -qF "confirmCloseTab" <<<"$page" || fail "canon: close-warn actions not wired to confirmCloseTab"
# (d) Save & End / End reuse the board via a shell→iframe postMessage (no new daemon surface).
grep -qF "canon-cockpit-shell" <<<"$page" || fail "canon: Save&End/End must post as source 'canon-cockpit-shell'"
grep -qE "postMessage\(\{source:'canon-cockpit-shell'" <<<"$page" || fail "canon: confirmCloseTab must postMessage to the board iframe"
# (e) beforeunload is SCOPED: guarded by live-tab presence, never unconditional.
grep -qF "beforeunload" <<<"$page" || fail "canon: missing beforeunload refresh guard"
grep -qE "addEventListener\('beforeunload', *function\(e\)\{ *if\(liveTabIds\.size" <<<"$page_flat" || fail "canon: beforeunload must be gated by liveTabIds.size (not a blanket trap)"

# The board: the shell→board bridge listener must be ORIGIN-CHECKED (same-origin only)
# and only drive the existing Save & End / end flow — no new daemon capability.
grep -qF "canon-cockpit-shell" <<<"$board" || fail "canon: the board missing the shell→board control listener"
grep -qF "e.origin !== location.origin" <<<"$board" || fail "canon: shell→board listener not origin-checked (same-origin)"
grep -qF "ckLeaveSaveAndEnd" <<<"$board" || fail "canon: shell→board listener must reuse the vetted ckLeaveSaveAndEnd flow"

# ── t-7485 + t-96c3: per-project Skills line + register (efficiency/sprint) ────
grep -qF 'data-f="skills"' <<<"$page" || fail "canon: card missing the Skills meta row (data-f=\"skills\")"
grep -qE "s\.skills|\.skills" <<<"$page" || fail "canon: fillCardStats must read the project-stats skills field"
grep -qE 'class="regskill[ "]' <<<"$page" || fail "canon: missing the Register-skill button"   # t-e523: it also carries a buttons.css role
# t-96c3: the register buttons are generated from a single IMPORTANT_SKILLS source
grep -qE "const IMPORTANT_SKILLS *= *\['efficiency', *'sprint'\]" <<<"$page" || fail "canon: register buttons must derive from IMPORTANT_SKILLS=['efficiency','sprint']"
grep -qF "IMPORTANT_SKILLS.map(" <<<"$page" || fail "canon: register buttons must be generated from IMPORTANT_SKILLS (DRY, not hardcoded)"
grep -qF "!skills.includes(b.dataset.skill)" <<<"$page" || fail "canon: each register button must be gated on whether that skill is already registered"
grep -qF "function registerSkill" <<<"$page" || fail "canon: missing registerSkill handler"
grep -qE "querySelectorAll\('\.regskill'\)" <<<"$page" || fail "canon: register buttons not wired via a delegated handler"
grep -qF "/api/register-skill?project=" <<<"$page" || fail "canon: registerSkill must POST to /api/register-skill?project=<id>&skill=<skill>"
grep -qF "&skill=" <<<"$page" || fail "canon: registerSkill must pass the chosen skill"
grep -qF "confirm(" <<<"$page" || fail "canon: registerSkill must confirm before the mutating register"
grep -qF "unsupported" <<<"$page" || fail "canon: registerSkill must surface the copy-paste command on unsupported hosts"
# t-96c3: card meta reordered — Added is the FIRST meta row (before Updated)
page_flat="$(printf '%s' "$page" | tr '\n' ' ')"
grep -qE 'class="k">Added<.*class="k">Updated<.*class="k">Total Tickets<.*class="k">Skills<' <<<"$page_flat" || fail "canon: meta rows must be ordered Added, Updated, Total Tickets, Skills"
# t-96c3: subtle divider between meta and actions + larger action buttons + red X border
grep -qF 'class="card-divider"' <<<"$page" || fail "canon: card missing the divider between meta and actions"
grep -qE "\.go\{[^}]*width:40px" <<<"$page" || fail "canon: action buttons should be enlarged (40px)"
# t-e523 (user, 2026-10-21): Deregister is a main danger action: neutral at rest, solid red on hover (buttons.css .b-danger-main)
grep -qF 'class="dereg b-danger-main"' <<<"$page" || fail "canon: the ✕ (dereg) should be a .b-danger-main button"

# ── t-65b0: board blue-grey dark theme + embed rail hide + card fold-in ─
board_flat="$(printf '%s' "$board" | tr '\n' ' ')"
# dark :root repaletted to blue-grey (not the old near-black), accent kept purple
grep -qE '\-\-bg: *#1b2330' <<<"$board_flat" || fail "canon: the board dark --bg should be the blue-grey #1b2330"
grep -qF "#0d0d10" <<<"$board" && fail "canon: the board still carries the old near-black #0d0d10 dark --bg"
grep -qE '\-\-accent: *#7c6af7' <<<"$board_flat" || fail "canon: the board --accent must stay purple #7c6af7"
# t-be64: the palette has one owner, static/tokens.css; Canon Light's --bg is the shell's #e8e8f0 (the board's old #f2f2f7 had drifted)
grep -qF "#f2f2f7" <<<"$board" && fail "canon: the board still carries the old light --bg #f2f2f7"
grep -qE 'html\[data-theme="light"\] *\{[^}]*--bg: *#e8e8f0' <<<"$(tr '\n' ' ' <"$ROOT/tools/sprint-check-app/static/tokens.css")" || fail "canon: tokens.css light --bg should be #e8e8f0"
# embed-only: the collapsed-sidebar quick-jump rail is hidden in a project tab, but the markup still exists for standalone
grep -qE "html\.canon-proj-embed \.sidebar-icon-rail *\{ *display: *none" <<<"$board" || fail "canon: the icon rail must be hidden in the embedded tab (canon-proj-embed)"
grep -qF 'class="sidebar-icon-rail"' <<<"$board" || fail "canon: the standalone icon rail markup must still be present"
# card fold-in (cockpit.html): bottom-row register buttons + right-aligned actions + tooltips
grep -qF 'class="cardbottom"' <<<"$page" || fail "canon: card missing the .cardbottom row (register buttons + actions)"
grep -qE "\.card \.actions\{[^}]*margin-left:auto" <<<"$page" || fail "canon: card actions must be right-aligned via margin-left:auto"
grep -qF 'title="Not set up in this project yet — click to register the ${sk} skill"' <<<"$page" || fail "canon: register buttons must carry a hover title tooltip"

# ── t-1b88: Add-Project Browse folder picker ─────────────────────────────────
grep -qF 'class="pathrow"' <<<"$page" || fail "canon: Add modal missing the .pathrow (input + Browse)"
# t-783a: controls are wired with addEventListener, not inline on*= attributes.
grep -qF "getElementById('add-browse').addEventListener('click',()=>toggleBrowse())" <<<"$page" || fail "canon: missing the Browse… button"
grep -qF 'id="addPath"' <<<"$page" || fail "canon: the text path input must remain (typing still works)"
grep -qF 'id="dirnav"' <<<"$page" || fail "canon: missing the folder-navigator panel"
grep -qF "/api/browse-dirs?path=" <<<"$page" || fail "canon: navigator must fetch /api/browse-dirs"
grep -qF "function loadBrowse" <<<"$page" || fail "canon: missing loadBrowse handler"
grep -qF "getElementById('add-use-dir').addEventListener('click',()=>useBrowseDir())" <<<"$page" || fail "canon: missing the 'Use this folder' action"
grep -qF "getElementById('addPath').value=_browseCwd" <<<"$page" || fail "canon: 'Use this folder' must fill the path input with the chosen folder"
# t-340d: Show-hidden toggle hides dotfolders by default, opt-in via &hidden=1
grep -qF 'id="dirnav-hidden"' <<<"$page" || fail "canon: navigator missing the Show-hidden toggle"
grep -qiF "Show hidden" <<<"$page" || fail "canon: navigator missing the 'Show hidden' label"
grep -qF "&hidden=1" <<<"$page" || fail "canon: loadBrowse must pass &hidden=1 when Show-hidden is checked"
# t-07c8: submitAdd surfaces a non-blocking git warning (adds anyway), not a blocking error
grep -qF "res.warning" <<<"$page" || fail "canon: submitAdd must surface res.warning (git relaxed to a warning)"
grep -qF "⚠ Added" <<<"$page" || fail "canon: submitAdd should toast the warning alongside the add"
# t-5849: reusable canon-styled confirm replaces native confirm()/prompt()
grep -qF "function cockpitConfirm" <<<"$page" || fail "canon: missing cockpitConfirm() component"
grep -qF 'id="cconfirm"' <<<"$page" || fail "canon: missing the #cconfirm modal markup"
grep -qF 'id="cc-code"' <<<"$page" || fail "canon: confirm modal missing the copyable command field (prompt replacement)"
ccn="$(grep -c "await cockpitConfirm(" <<<"$page")"
[[ "$ccn" -ge 4 ]] || fail "canon: expected >=4 await cockpitConfirm call sites, got $ccn"
grep -qF "danger:true" <<<"$page" || fail "canon: destructive actions should use danger styling"
natives="$(grep -nE "window\.(confirm|prompt|alert)\(|[^a-zA-Z.]confirm\(|[^a-zA-Z.]prompt\(|[^a-zA-Z.]alert\(" <<<"$page" | grep -vE "cockpitConfirm|<!--|^[0-9]+:[[:space:]]*//" || true)"
[[ -z "$natives" ]] || fail "canon: native confirm/prompt/alert must be gone — found: $natives"

# ── t-5c3c: soft nudge to register sprint skill on explicit project open ─────
grep -qE "function openProject\(id,name,opts\)" <<<"$page" || fail "canon: openProject must accept an opts param (nudge flag)"
grep -qF "function maybeNudgeSkill" <<<"$page" || fail "canon: missing maybeNudgeSkill handler"
grep -qF "bar.className='skill-nudge'" <<<"$page" || fail "canon: missing the .skill-nudge banner markup"
# gated strictly on the project lacking the sprint skill (no false nudge)
grep -qF "function hasSprintSkill" <<<"$page" || fail "canon: missing hasSprintSkill helper"
grep -qE "\.skills *\|\| *\[\]\)\.includes\('sprint'\)" <<<"$page" || fail "canon: hasSprintSkill must check skills.includes('sprint')"
grep -qF "if(await hasSprintSkill(id)) return;" <<<"$page" || fail "canon: nudge must gate on hasSprintSkill(id)"
# explicit open passes {nudge:true}; tab-restore must NOT (no startup banner storm)
grep -qF "openProject(b.dataset.open,b.dataset.name,{nudge:true})" <<<"$page" || fail "canon: card '>' open must pass {nudge:true}"
# "nudge:true" must appear only at explicit-open call sites (card '>' open,
# and the #open=<id> deep link used by `sprint-check`, t-4700) — never in
# restoreTabs, which must stay silent on tab restore (no startup banner storm).
grep -q "function restoreTabs" <<<"$page" || fail "canon: missing restoreTabs"
restore_body="$(sed -n '/function restoreTabs(){/,/^  }/p' <<<"$page")"
grep -q "nudge:true" <<<"$restore_body" && fail "canon: restoreTabs must not nudge"
# t-5a4b: session-driven opens (Scratch, Continue as ticket, Agents-rail rows) nudge too, quietly — a banner
# already dismissed is not re-shown by them (nudgeDismissed).
grep -qF "openProject(proj.id,proj.name,{nudge:true,quiet:true})" <<<"$page" || fail "canon: session-driven opens must nudge quietly (openSessionInTab)"
grep -qF "nudgeDismissed" <<<"$page" || fail "canon: a dismissed nudge must be remembered for session-driven opens"
nudge_true_count="$(grep -c "nudge:true" <<<"$page")"
[[ "$nudge_true_count" == "4" ]] || fail "canon: expected exactly 4 lines with nudge:true (card open + #open= deep link + session-driven opens + t-6a0f: the desktop's new project after Add), got $nudge_true_count"
# Register reuses the existing registerSkill/cockpitConfirm flow; Dismiss clears the banner
grep -qE "registerSkill\(id, *name, *proj\.path" <<<"$page" || fail "canon: nudge Register button must reuse registerSkill(id,name,path,'sprint')"
grep -qF "bar.remove(); v.classList.remove('has-nudge')" <<<"$page" || fail "canon: nudge Dismiss/Register-success must remove the banner and has-nudge class"

# t-4487: the board's running_build (the daemon's commit stamp; t-deff: no reaper timeouts) is pinned by
# TestCockpitRunningBuildHasNoReaperTimeouts and TestCockpitRunningBuildPassesCommit in tools/canon-go/internal/board (t-15d8).

# ── t-302d: the browser opens only once the board answers /api/version ────────
# A copy of the launcher with a stub board, reached through SPRINT_CHECK_BIN as a test build is (t-15d8; starts answering
# after STUB_DELAY, or exits at once, or never listens) and a stub opener that records whether the port answered AT THE
# MOMENT it was called.
LT="$WORK/launch-tools"; mkdir -p "$LT" "$WORK/ostub"
cp "$ROOT/tools/canon" "$ROOT/tools/cockpit-launch-lib.sh" "$ROOT/tools/platform-lib.sh" "$ROOT/tools/ticket-root.sh" "$LT/"
echo 0.0.0 > "$WORK/VERSION"
cat > "$WORK/board-stub" <<'PY'
#!/usr/bin/env python3
import http.server, os, sys, time
if sys.argv[1] != 'board': sys.exit(9)   # t-bdb0: the launcher starts `canon-go board <port>`
port = int(sys.argv[2]); mode = os.environ.get('STUB_MODE', 'serve')
open(os.environ['STUB_PIDFILE'], 'w').write(str(os.getpid()))
if os.environ.get('STUB_ENVFILE'): open(os.environ['STUB_ENVFILE'], 'w').write(os.environ.get('CANON_DESKTOP_APP', '<unset>'))
if mode == 'exit': sys.exit(3)
if mode == 'never': time.sleep(600)
time.sleep(float(os.environ.get('STUB_DELAY', '0')))
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b'{}')
    def log_message(self, *a): pass
http.server.HTTPServer(('127.0.0.1', port), H).serve_forever()
PY
chmod +x "$WORK/board-stub"
for o in open xdg-open; do
  cat > "$WORK/ostub/$o" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == -a ]]; then echo "APPOPEN $*" >> "$CC_OPEN_LOG"; exit "${CC_OPEN_RC:-0}"; fi   # t-af26: open -a <app> --env …
if curl -s -f -o /dev/null --max-time 1 "http://127.0.0.1:$CC_PORT/api/version"; then s=UP; else s=DOWN; fi
echo "OPEN $1 $s" >> "$CC_OPEN_LOG"
SH
  chmod +x "$WORK/ostub/$o"
done
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }

# run_launcher <mode> <delay> <wait_secs> -> sets L_OUT, L_CODE, L_OPENS (the opener log); never leaves a server behind
run_launcher() {
  local mode="$1" delay="$2" wait="$3" lp lpid
  lp="$(free_port)"; : > "$WORK/open2.log"; rm -f "$WORK/stub.pid"
  CANON_DESKTOP_APP=off STUB_PIDFILE="$WORK/stub.pid" CC_PORT="$lp" CC_OPEN_LOG="$WORK/open2.log" STUB_MODE="$mode" STUB_DELAY="$delay" CANON_BOARD_WAIT_SECS="$wait" \
    COCKPIT_DAEMON_BIN=/bin/true SPRINT_CHECK_BIN="$WORK/board-stub" PATH="$WORK/ostub:$PATH" "$LT/canon" "$lp" >"$WORK/launch.out" 2>&1 &
  lpid=$!
  if [[ "$mode" == serve ]]; then   # the launcher blocks after opening: wait for the opener, then stop it
    for _ in $(seq 1 120); do [[ -s "$WORK/open2.log" ]] && break; sleep 0.1; done
    sleep 0.3; kill "$lpid" 2>/dev/null || true
  fi
  L_CODE=0; wait "$lpid" 2>/dev/null || L_CODE=$?
  L_OUT="$(cat "$WORK/launch.out")"; L_OPENS="$(cat "$WORK/open2.log")"
  sleep 0.2
  # the stub records its pid even when it never listens, so a leftover process is caught in every mode
  [[ -s "$WORK/stub.pid" ]] || fail "canon: the stub board never started (mode $mode)"
  ! pid_alive "$(cat "$WORK/stub.pid")" || fail "canon: the stub board (pid $(cat "$WORK/stub.pid"), mode $mode) is still running after the launcher ended"
}

for pair in "abc:10" "0:10" "-3:10" "2:2" "12:12" ':10'; do   # the window is a positive integer, else 10 (never raw env into arithmetic)
  [[ "$(CANON_BOARD_WAIT_SECS="${pair%%:*}" bash -c 'source "$1"; _board_wait_secs' _ "$LT/cockpit-launch-lib.sh")" == "${pair##*:}" ]] \
    || fail "canon: _board_wait_secs for '${pair%%:*}' should be ${pair##*:}"
done
for d in 0.2 1.5 3.0; do
  run_launcher serve "$d" 10
  [[ "$(printf '%s\n' "$L_OPENS" | grep -c '^OPEN ')" == 1 ]] || fail "canon: board answering after ${d}s: want exactly 1 browser open, got: $L_OPENS ($L_OUT)"
  [[ "$L_OPENS" == *" UP" ]] || fail "canon: browser opened before the board answered (delay ${d}s): $L_OPENS"
done

# t-2453: the desktop app runs canon with CANON_NO_BROWSER=1; the board starts, nothing opens, the URL is printed.
nb_port="$(free_port)"; : > "$WORK/open2.log"; rm -f "$WORK/stub.pid"
CANON_DESKTOP_APP=off CANON_NO_BROWSER=1 STUB_PIDFILE="$WORK/stub.pid" CC_PORT="$nb_port" CC_OPEN_LOG="$WORK/open2.log" STUB_MODE=serve STUB_DELAY=0 \
  COCKPIT_DAEMON_BIN=/bin/true SPRINT_CHECK_BIN="$WORK/board-stub" PATH="$WORK/ostub:$PATH" "$LT/canon" "$nb_port" >"$WORK/launch.out" 2>&1 &
nb_pid=$!
for _ in $(seq 1 120); do grep -q '^Cockpit: ' "$WORK/launch.out" && break; sleep 0.1; done
kill "$nb_pid" 2>/dev/null || true; wait "$nb_pid" 2>/dev/null || true; sleep 0.2
grep -q "^Cockpit: http://127.0.0.1:$nb_port/cockpit" "$WORK/launch.out" || fail "canon: CANON_NO_BROWSER=1 should print the Cockpit URL: $(cat "$WORK/launch.out")"
[[ ! -s "$WORK/open2.log" ]] || fail "canon: CANON_NO_BROWSER=1 still opened a browser: $(cat "$WORK/open2.log")"
if [[ ! -s "$WORK/stub.pid" ]] || pid_alive "$(cat "$WORK/stub.pid")"; then fail "canon: the stub board never started or is still running after the CANON_NO_BROWSER launch"; fi

# t-af26: with the desktop app installed, `canon` opens the app (on the board's port) instead of a browser tab. Protects the `canon`
# command: the app found by CANON_DESKTOP_APP or a .app, the fallbacks to the browser, --browser, and the app's own start of canon.
cat > "$WORK/app-stub" <<'SH'
#!/usr/bin/env bash
echo "APP $CANON_COCKPIT_PORT" >> "$CC_APP_LOG"
SH
chmod +x "$WORK/app-stub"
mkdir -p "$WORK/fake/canon.app" "$WORK/apphome/Applications/canon.app"; : > "$WORK/not-exec-app"
# app_run <VAR=value>... -- [canon args]: canon on a fresh port (appended last) with a serving stub board; sets A_PORT A_OUT A_OPENS
# A_APPS A_ENV (the board's CANON_DESKTOP_APP); stops the launcher once something opened or the URL was printed
app_run() {
  local envs=() apid
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  A_PORT="$(free_port)"; : > "$WORK/open2.log"; : > "$WORK/apps.log"; rm -f "$WORK/stub.pid" "$WORK/stub.env"
  env "${envs[@]}" STUB_PIDFILE="$WORK/stub.pid" STUB_ENVFILE="$WORK/stub.env" CC_PORT="$A_PORT" CC_OPEN_LOG="$WORK/open2.log" \
    CC_APP_LOG="$WORK/apps.log" STUB_MODE=serve STUB_DELAY=0 COCKPIT_DAEMON_BIN=/bin/true SPRINT_CHECK_BIN="$WORK/board-stub" \
    PATH="$WORK/ostub:$PATH" "$LT/canon" "$@" "$A_PORT" >"$WORK/launch.out" 2>&1 &
  apid=$!
  for _ in $(seq 1 120); do
    { [[ -s "$WORK/open2.log" || -s "$WORK/apps.log" ]] || grep -q '^Cockpit: ' "$WORK/launch.out"; } && break; sleep 0.1
  done
  sleep 0.3; kill "$apid" 2>/dev/null || true; wait "$apid" 2>/dev/null || true; sleep 0.2
  A_OUT="$(cat "$WORK/launch.out")"; A_OPENS="$(cat "$WORK/open2.log")"; A_APPS="$(cat "$WORK/apps.log")"; A_ENV="$(cat "$WORK/stub.env" 2>/dev/null || true)"
  [[ -s "$WORK/stub.pid" ]] && ! pid_alive "$(cat "$WORK/stub.pid")" || fail "canon: the stub board never started or outlived the launcher (t-af26)"
}

app_run CANON_DESKTOP_APP="$WORK/app-stub" --   # (a) a found app gets the board's port and no tab opens
[[ "$A_APPS" == "APP $A_PORT" ]] || fail "canon: the app should start with CANON_COCKPIT_PORT=$A_PORT, got '$A_APPS' (out: $A_OUT)"
[[ -z "$A_OPENS" ]] || fail "canon: a browser opened beside the app: $A_OPENS"
[[ "$A_OUT" == *"Opening the canon app."* ]] || fail "canon: 'Opening the canon app.' missing: $A_OUT"

app_run CANON_DESKTOP_APP="$WORK/fake/canon.app" --   # (c) a .app goes through open -a with the port in --env
[[ "$A_OPENS" == "APPOPEN -a $WORK/fake/canon.app --env CANON_COCKPIT_PORT=$A_PORT" ]] || fail "canon: .app launch: want open -a … --env CANON_COCKPIT_PORT=$A_PORT, got '$A_OPENS'"

app_run CANON_DESKTOP_APP="$WORK/fake/canon.app" CC_OPEN_RC=1 --   # (d) open -a fails: the fallback line, then the browser
[[ "$A_OUT" == *"canon: the canon app did not start; opening the browser."* ]] || fail "canon: failed open -a: fallback line missing: $A_OUT"
grep -q "^OPEN http://127.0.0.1:$A_PORT/cockpit UP" "$WORK/open2.log" || fail "canon: failed open -a should open the browser: $A_OPENS"

app_run CANON_DESKTOP_APP="$WORK/not-exec-app" --   # (e) a path that is not executable: the same fallback
[[ "$A_OUT" == *"the canon app did not start"* && "$A_OPENS" == "OPEN http://127.0.0.1:$A_PORT/cockpit UP" ]] \
  || fail "canon: non-executable app should fall back to the browser: out '$A_OUT' opens '$A_OPENS'"

app_run CANON_DESKTOP_APP="$WORK/fake" --   # (e) a folder that is not a .app: the same fallback, never run
[[ "$A_OUT" == *"the canon app did not start"* && "$A_OPENS" == "OPEN http://127.0.0.1:$A_PORT/cockpit UP" ]] \
  || fail "canon: a non-.app folder should fall back to the browser: out '$A_OUT' opens '$A_OPENS'"

if [[ "$(uname -s)" == Darwin && ! -e /Applications/canon.app ]]; then   # the default lookup, macOS: ~/Applications/canon.app
  app_run -u CANON_DESKTOP_APP HOME="$WORK/apphome" --
  [[ "$A_OPENS" == "APPOPEN -a $WORK/apphome/Applications/canon.app --env CANON_COCKPIT_PORT=$A_PORT" ]] \
    || fail "canon: ~/Applications/canon.app should open through open -a, got '$A_OPENS' (out: $A_OUT)"
fi

app_run CANON_DESKTOP_APP="$WORK/no-such-app" HOME="$WORK/apphome" --   # (f) a missing path is named and the browser opens (no default lookup)
[[ "$A_OUT" == *"canon: CANON_DESKTOP_APP not found: $WORK/no-such-app"* && "$A_OPENS" == "OPEN http://127.0.0.1:$A_PORT/cockpit UP" ]] \
  || fail "canon: missing CANON_DESKTOP_APP should be named and the browser opened: out '$A_OUT' opens '$A_OPENS'"

app_run CANON_DESKTOP_APP="$WORK/app-stub" -- --browser   # (g) --browser: the tab, not the app, and nothing exported to the board
[[ -z "$A_APPS" && "$A_OPENS" == "OPEN http://127.0.0.1:$A_PORT/cockpit UP" ]] || fail "canon --browser: want the tab only, got apps '$A_APPS' opens '$A_OPENS'"
[[ "$A_ENV" == "$WORK/app-stub" ]] || fail "canon --browser: the board's CANON_DESKTOP_APP should be the caller's own, got '$A_ENV'"
app_run CANON_DESKTOP_APP=off --
[[ -z "$A_APPS" && "$A_OPENS" == "OPEN http://127.0.0.1:$A_PORT/cockpit UP" ]] || fail "CANON_DESKTOP_APP=off: want the tab only, got apps '$A_APPS' opens '$A_OPENS'"
[[ "$A_OUT" != *"not found"* && "$A_OUT" != *"did not start"* ]] || fail "CANON_DESKTOP_APP=off: the plain browser path should say nothing about the app: $A_OUT"

app_run CANON_DESKTOP_APP="$WORK/app-stub" CANON_NO_BROWSER=1 --   # (i) the app's own start of canon opens neither
[[ -z "$A_APPS" && -z "$A_OPENS" ]] || fail "canon: CANON_NO_BROWSER=1 with an app should open nothing, got apps '$A_APPS' opens '$A_OPENS'"
grep -q "^Cockpit: http://127.0.0.1:$A_PORT/cockpit" "$WORK/launch.out" || fail "canon: CANON_NO_BROWSER=1 should print the URL: $A_OUT"

# (b) the board already answers on the port: canon does not start a second one and opens the app
rp="$(free_port)"; : > "$WORK/apps.log"
STUB_PIDFILE="$WORK/run.pid" STUB_MODE=serve STUB_DELAY=0 CC_PORT="$rp" "$WORK/board-stub" board "$rp" >/dev/null 2>&1 &
rpid=$!
for _ in $(seq 1 50); do curl -s -f -o /dev/null --max-time 1 "http://127.0.0.1:$rp/api/version" && break; sleep 0.1; done
rout="$(CANON_DESKTOP_APP="$WORK/app-stub" CC_APP_LOG="$WORK/apps.log" CC_PORT="$rp" CC_OPEN_LOG="$WORK/open2.log" PATH="$WORK/ostub:$PATH" "$LT/canon" "$rp" 2>&1)" \
  || fail "canon: the already-running path should exit 0: $rout"
for _ in $(seq 1 30); do [[ -s "$WORK/apps.log" ]] && break; sleep 0.1; done
: > "$WORK/open2.log"   # bare `canon --browser` (the port from CANON_COCKPIT_PORT) opens the tab on that board
bout="$(CANON_COCKPIT_PORT="$rp" CANON_DESKTOP_APP="$WORK/app-stub" CC_APP_LOG="$WORK/apps.log" CC_PORT="$rp" CC_OPEN_LOG="$WORK/open2.log" \
  PATH="$WORK/ostub:$PATH" "$LT/canon" --browser 2>&1)" || fail "canon --browser (no port) should exit 0: $bout"
[[ "$(cat "$WORK/open2.log")" == "OPEN http://127.0.0.1:$rp/cockpit UP" ]] || fail "canon --browser (no port): want the tab on $rp, got '$(cat "$WORK/open2.log")'"
kill "$rpid" 2>/dev/null || true; wait "$rpid" 2>/dev/null || true
[[ "$(cat "$WORK/apps.log")" == "APP $rp" && "$rout" == *"already running"*"Opening the canon app."* ]] \
  || fail "canon: already running: want the app on $rp, got '$(cat "$WORK/apps.log")' (out: $rout)"

# (h) --browser takes only a port; (j) help names it
if out="$("$LT/canon" --browser abc 2>&1)"; then fail "canon --browser abc should exit 1"; fi
[[ "$out" == *"Unknown argument: abc"* ]] || fail "canon --browser abc: want 'Unknown argument: abc', got: $out"
for bad in help 1x; do   # a subcommand or a part-number is refused too (the case below would run help or take 1x as a port)
  if out="$("$LT/canon" --browser "$bad" 2>&1)"; then fail "canon --browser $bad should exit 1"; fi
  [[ "$out" == *"Unknown argument: $bad"* ]] || fail "canon --browser $bad: want 'Unknown argument: $bad', got: $out"
done
if out="$("$LT/canon" --brow help 2>&1)"; then fail "canon --brow help should exit 1"; fi
[[ "$out" == *"Unknown argument: --brow"* ]] || fail "canon --brow: only --browser is the flag, got: $out"
help_out="$("$LT/canon" help)"
grep -q '^  canon --browser' <<<"$help_out" || fail "canon help should list '  canon --browser'"

run_launcher exit 0 10
[[ -z "$L_OPENS" && "$L_CODE" == 1 ]] || fail "canon: board that exits at once: want no open and exit 1, got code $L_CODE opens '$L_OPENS'"
[[ "$L_OUT" == *"exited before it was ready"* ]] || fail "canon: exited-board message missing: $L_OUT"

run_launcher never 0 2
[[ -z "$L_OPENS" && "$L_CODE" == 1 ]] || fail "canon: board that never answers: want no open and exit 1, got code $L_CODE opens '$L_OPENS'"
[[ "$L_OUT" == *"did not answer on port"* ]] || fail "canon: timeout message missing: $L_OUT"

echo "canon: ok (t-302d browser opens only after /api/version answers (0.2/1.5/3.0 s starts, dead board, silent board); t-2453 CANON_NO_BROWSER=1 opens nothing and prints the URL; t-af26 the desktop app opens instead of a tab (port passed, .app via open -a --env, fallbacks, --browser, already running); single-instance no-2nd-server; /cockpit serves Projects page with section bar + Add + quote-safe escaping; Phase 2a tab bar + iframe /?project= + localStorage persistence + project-scoped card stats; app.html carries the project fetch wrapper + theme sync; Phase 3 embed marker strips version/daemon/theme/help, keeps CI, folder-path breadcrumb, scoped to canon-proj-embed not body.embed; Phase 2b-i Admin view — daemon status/version/uptime/restart + 3 tiles incl Active projects + sessions list, reusing existing endpoints, uptime_secs plumbed; shell Help/tour overlay wired to the footer button + Versions from existing endpoints; Skill Eval view with its ← Board, and no Upkeep left in the shell (t-0e8b); Phase 2b-iii in-tab agent session reuse + live-session poller + guarded closeTab/close-warn modal + scoped beforeunload + origin-checked shell→board Save&End bridge; t-7485/t-96c3 per-project Skills row + register efficiency/sprint from IMPORTANT_SKILLS, reordered meta, divider, larger actions, red ✕; t-65b0 board blue-grey dark theme (light untouched) + embed rail hide + card bottom-row/tooltips; t-1b88 Add-Project Browse folder picker via /api/browse-dirs; t-340d hide dotfolders by default + Show-hidden toggle; t-07c8 git relaxed to a warning + no-store HTML; t-5849 canon-styled cockpitConfirm replaces native confirm/prompt; t-5c3c soft nudge to register sprint skill on explicit project open, session-scoped dismiss, no restore-time banner storm)"
