import { displayTicketId } from './board-helpers.js';
import { refreshLive, render } from './board-render.js';

// ── Config ───────────────────────────────────────────────────────────────

export const COLUMNS = [
  { status: 'open',        label: 'Open',        cls: 'col-open',      dotVar: '--col-open'       },
  { status: 'in_progress', label: 'In Progress',  cls: 'col-progress',  dotVar: '--col-progress'   },
  { status: 'closed',      label: 'Done',         cls: 'col-done',      dotVar: '--col-done'       },
  { status: 'cancelled',   label: 'Discarded',    cls: 'col-discarded', dotVar: '--col-discarded'  },
];
const STATUS_ORDER = COLUMNS.map(c => c.status);

// t-0447: a ticket tagged `now` shows in this lane (first, only while it holds a card) instead of its status lane. Not in COLUMNS:
// the sidebar counts by status, and a ticket is never "now" in the file.
export const NOW_COLUMN = { status: 'now', label: 'NOW', cls: 'col-now' };
export const NOW_TAG = 'now';
export const NOW_DONE_DAYS = 7;   // a closed `now` ticket leaves NOW for Done this long after its `closed:` time

// ── Mock data (fallback when server not running) ──────────────────────────

const MOCK = {
  tickets: [
    { id:'t-ialk', status:'in_progress', type:'feature', priority:1,
      title:'Build sprint-check GUI — kanban app.html + Python server',
      created: ago(1), body:'## Goal\nSelf-contained HTML kanban board served by Python stdlib HTTP server.\n\n## Columns\n- Open\n- In Progress\n- Done\n- Discarded\n\n## Sidebar\nHANDOFF Current Focus + recent git log + ticket summary.' },
    { id:'t-sc02', status:'open', type:'task', priority:2,
      title:'Wire the board server to read real .tickets/ files',
      created: ago(0.5), body:'Connect GET /api/tickets to actual ticket files.\nParse YAML frontmatter and return JSON.' },
    { id:'t-sc03', status:'open', type:'task', priority:2,
      title:'Add POST endpoint for status changes',
      created: ago(0.3), body:'POST /api/ticket/:id/status updates the YAML status field in place without corrupting the markdown body.' },
    { id:'t-sc04', status:'open', type:'chore', priority:3,
      title:'Register sprint-check in skills.sh + CATALOG',
      created: ago(0.1), body:'Add skill doc (sprint-check.md), register with skills.sh, update CATALOG.md.' },
    { id:'t-sc05', status:'closed', type:'task', priority:2,
      title:'Design folder structure under tools/',
      created: ago(2), body:'Decision: tools/sprint-check/ for the server + app.html. Launcher at tools/sprint-check.sh.' },
    { id:'t-sc06', status:'closed', type:'task', priority:1,
      title:'Research cross-platform GUI framework',
      created: ago(3), body:'Evaluated Electrobun, Zero Native (Vercel Labs), Neutralinojs, Python tkinter.\n\nDecision: Python http.server + browser — zero install, works on macOS / Linux / WSL.' },
    { id:'t-sc07', status:'cancelled', type:'feature', priority:3,
      title:'Native window via Electrobun',
      created: ago(4), body:'Dropped — macOS only, requires Bun runtime. Python + browser covers all targets.' },
  ],
  handoff: {
    focus: 'Building sprint-check — local kanban dashboard for canon projects. Sprinting the GUI (app.html) now.',
  },
  git: {
    project: 'canon',
    branch:  'main',
    modified: 3,
    log: [
      { hash:'f9078a1', message:'feat: add changes summary table to wrapup' },
      { hash:'8344b7b', message:'feat: silent-pass for all-LOW impact' },
      { hash:'fbddcff', message:'chore: expand sprint skills list summary' },
      { hash:'a1f41d7', message:'feat: add impact-analysis sub-skill' },
      { hash:'1a33da2', message:'docs: update setup guide' },
    ],
  },
};

function ago(days) {
  return new Date(Date.now() - days * 86400000).toISOString();
}

// ── State ────────────────────────────────────────────────────────────────

export const COLLAPSE_STATUSES = new Set(['closed', 'cancelled']);
export const COL_LIMIT = 5;
export const DEBUG = new URLSearchParams(location.search).has('debug');
// t-67ab: the token the Canon Cockpit gave this tab's iframe; echoed on every message to the
// shell so it knows which tab sent it (Safari reports the shell itself as event.source).
export const SHELL_TAB = new URLSearchParams(location.search).get('tab') || '';
function debugLog(...args) {
  if (DEBUG) console.log('[sprint-check]', ...args);
}

// ── Ticket creation ───────────────────────────────────────────────────────

export const TICKET_TYPES = ['feature', 'task', 'bug', 'chore', 'epic'];

// t-b0c9: the intent skeleton a new ticket starts with. The same text lives in tools/tkt (ticket_skeleton) and
// sprint-check-go; tests/ticket-skeleton.sh keeps the three identical. Hints are HTML comments, which the board does not render.
const SKELETON_REST = `## Outcome\n<!-- What is true when this is done? -->\n\n## Constraints\n<!-- Limits the solution must respect. -->\n\n## Open questions\n<!-- Anything to decide before planning. The plan answers or carries forward each one. -->\n`;
const SKELETON = `## Problem\n<!-- What is wrong or missing, and for whom? -->\n\n` + SKELETON_REST;
const BUG_SKELETON = `## Problem\n<!-- What is broken, and for whom? -->\n\n## Expected\n<!-- What should happen. -->\n\n## Actual\n<!-- What happens instead, and the steps to see it. -->\n\n` + SKELETON_REST;

export const TYPE_TEMPLATES = {
  feature: SKELETON,
  task:    SKELETON,
  bug:     BUG_SKELETON,
  chore:   SKELETON,
  epic:    SKELETON,
};

export function detectTicketType(title) {
  const t = title.toLowerCase();
  if (/\b(fix|bug|error|crash|broken|regression|failing|cannot|can'?t)\b/.test(t))
    return { type: 'bug',     reason: 'looks like a bug fix' };
  if (/\b(epic|initiative|milestone|programme|program)\b/.test(t))
    return { type: 'epic',    reason: 'looks like an epic' };
  if (/\b(chore|cleanup|clean up|remove|delete|deprecat|upgrade|bump|renovate)\b/.test(t))
    return { type: 'chore',   reason: 'looks like maintenance' };
  if (/\b(add|build|implement|create|introduce|new|design|support)\b/.test(t))
    return { type: 'feature', reason: 'looks like a new feature' };
  return   { type: 'task',    reason: 'general task' };
}

export const DOC_TYPES = [
  {
    name: 'Acceptance',  slug: 'acceptance',
    hint: 'Criteria and Test Plan sections both need checklist items — sprint complete blocks without them.',
    suggestedFor: ['open', 'in_progress'],
    template:
`# Acceptance

<!-- Keep the Ticket line below unchanged. -->
Ticket: \`<id>\`

## Criteria
The checklist of behavior that must be true before the sprint can close.
<!-- Add or edit checklist items below. Keep this heading unchanged. -->
<!-- Optional style for behavior: When <trigger>, <system> <does response>. Example: When tkt gets an unknown id, it exits 1 and names the id. Docs and files stay free text. -->

- [ ]

## Test Plan
The commands or checks that prove the criteria work.
<!-- Add or edit test commands below. Keep this heading unchanged. -->

- [ ]

## QA
Edge cases and sign-off.
<!-- Add or edit QA items below. Keep this heading unchanged. -->

- [ ] Tested locally
`,
  },
  {
    name: 'Plan',        slug: 'plan',
    hint: 'Capture the approach and record decisions before source edits begin.',
    suggestedFor: ['open', 'in_progress'],
    template:
`# Plan

<!-- Keep the Ticket line below unchanged. -->
Ticket: \`<id>\`
<!-- Keep this doc under ~500 words — it is injected at every session start. -->

## Sign-off
<!-- Fill in: Tier: <tier> | Risk: <blast radius / key risks, one line> -->
<!-- Optional, append: | Gate model: <value> -- forces the sprint-close reviewer/evaluator onto that model, overriding the automatic Admin Reviewer and Evaluator defaults. Valid values (case-insensitive): a model id (e.g. haiku, sonnet, opus), or the literal "session" to force full session-model review. Omit entirely for automatic behavior -- there is no separate "auto" value; absence already means automatic. -->

- [ ] Plan approved — proceed to implementation

## Approach
<!-- Describe how you will implement this. Keep this heading unchanged. -->

## Files
<!-- List files to create or modify. -->

## Decisions
<!-- Record non-obvious tradeoffs and why. Answer each item under the ticket's ## Open questions here, or write "carried forward: <question>". Keep this heading unchanged. -->
`,
  },
  {
    name: 'Research',    slug: 'research',
    hint: 'Objective compression of truth — what the system does, which files matter, constraints, and unknowns. No implementation planning here.',
    suggestedFor: ['open', 'in_progress'],
    template:
`# Research

<!-- Keep the Ticket line below unchanged. -->
Ticket: \`<id>\`

## Objective
One sentence: what system behavior was researched.

## Relevant Files
| File | Why relevant | Evidence |
|---|---|---|
| \`path/file.ext:42\` | Entry point for X | Function Y calls Z |

## System Model
- Fact about how the subsystem works.
- Fact about data flow or control flow.

## Constraints
- Non-obvious constraint and its source.

## Unknowns
- Question that must be resolved before planning, or "None".

## Not In Scope
- Relevant-looking files intentionally excluded and why.
`,
  },
];

export function docSlug(t, file) {
  if (file.includes('/')) return file.split('/').pop().replace('.md', '');
  return file.replace(`${displayTicketId(t)}-`, '').replace('.md', '');
}

export function docFileFor(t, slug) {
  const id = displayTicketId(t);
  return t.layout === 'folder' ? `${id}/${slug}.md` : `${id}-${slug}.md`;
}

// t-26f9: the docs the server will write in a worktree (acceptance.md, plan.md, research.md)
export const LIVE_EDITABLE_SLUGS = ['acceptance', 'plan', 'research'];
export function availableDocTypes(t) {
  const existingSlugs = (t.docs || []).map(d => docSlug(t, d.file));
  // t-26f9: in a worktree the board writes only acceptance.md, plan.md and research.md
  const writable = dt => !t.docs_from || LIVE_EDITABLE_SLUGS.includes(dt.slug);
  return DOC_TYPES.filter(dt => !existingSlugs.includes(dt.slug) && writable(dt));
}

export const state = {
  tickets:[], handoff:null, git:null, selectedId:null, expandedCols: new Set(),
  hiddenLanes: null, hiddenLanesKey: '',        // t-0447: lanes folded to a strip, read from localStorage on first use (per project root, t-71c8)
  boardFirstRender: true, query: '', queryMode: 'search', why: null,
  cockpitRows: new Map(), cockpitRowsKey: '',   // t-28ec: this project's live sessions by ticket id
  shellSessions: null,                          // t-90f5: the Cockpit shell's last /api/v1/sessions rows {rows, at}
  scratch: new Map(),                           // t-47f1: open scratch sessions (s-xxxx) — no ticket behind them
};

// t-90f5: one owner for session state inside the Cockpit. The shell polls /api/v1/sessions and posts every answer to
// each board; the header chip, the cards and the shell's Agents list then show the same answer. Rows older than two polls
// (or a board with no shell) fall back to the board's own fetch.
export const SHELL_SESSIONS_FRESH_MS = 12000;
export function freshShellSessions() {
  const s = state.shellSessions;
  return s && Date.now() - s.at < SHELL_SESSIONS_FRESH_MS ? s.rows : null;
}
// t-27bc: the same list, only when the daemon itself answered it (the shell sends up:true): an empty list from a failed poll must not read as "no sessions".
export function freshDaemonSessions() {
  const s = state.shellSessions;
  return s && s.up === true && Date.now() - s.at < SHELL_SESSIONS_FRESH_MS ? s.rows : null;
}

// t-0447: which lanes are folded to a strip is a view preference kept per browser (never in a ticket); a missing or
// throwing localStorage just means nothing is hidden. t-71c8: one choice per project root (the board's own /api/git root), so hiding a
// lane in one project's tab leaves every other project's board alone; the old single key every project shared is read as the
// fallback until the project saves its own.
const HIDDEN_LANES_KEY = 'sprint-check-hidden-lanes';
const hiddenLanesKey = () => HIDDEN_LANES_KEY + ':' + ((state.git && state.git.root) || '');
export function hiddenLanes() {
  const key = hiddenLanesKey();
  if (!state.hiddenLanes || state.hiddenLanesKey !== key) {
    state.hiddenLanes = new Set();
    state.hiddenLanesKey = key;
    try {
      const v = JSON.parse(localStorage.getItem(key) ?? localStorage.getItem(HIDDEN_LANES_KEY) ?? '[]');
      if (Array.isArray(v)) v.forEach(x => { if (typeof x === 'string') state.hiddenLanes.add(x); });
    } catch {}
  }
  return state.hiddenLanes;
}
export function toggleHiddenLane(lane) {
  const set = hiddenLanes();
  if (set.has(lane)) set.delete(lane); else set.add(lane);
  try { localStorage.setItem(hiddenLanesKey(), JSON.stringify([...set])); } catch {}
}

// ── Data layer ───────────────────────────────────────────────────────────

// t-c21a: the board's poll. Each reply carries an ETag (a hash of the reply); a poll that already holds it gets an empty 304,
// and when all three are unchanged the timed poll does not re-render the cards (at least one full render a minute keeps
// time-based lanes right). A loadData() a user action calls always renders: those callers drop client state (a GitHub
// stage, a dialog's result) and count on the redraw. A hidden board (a Cockpit tab not on screen, or a hidden page) does
// not poll; it loads as soon as it is shown.
export const POLL_MS = 8000;
const FULL_RENDER_MS = 60000;
const pollTags = {};   // url -> the ETag of the reply now in state
let lastFullRender = 0;
let lastLoad = 0;

export function boardHidden() {
  if (document.hidden) return true;
  try { return !!window.frameElement && window.frameElement.getClientRects().length === 0; } catch { return false; }   // display:none view
}

export function pollData() { if (!boardHidden()) loadData({ quiet: true }); }
export function loadIfStale() { if (!boardHidden() && Date.now() - lastLoad >= POLL_MS) loadData({ quiet: true }); }
// t-323f: the Cockpit rail's tick: the ticket list re-read once a poll interval whatever the board view shows (pollData skips a hidden
// board), so a flag written mid-session (confirm-close's light: true) reaches the Sprint progress card without a reload. A 304 costs nothing.
export function loadForRail() { return Date.now() - lastLoad >= POLL_MS ? loadData({ quiet: true }) : Promise.resolve(); }

async function fetchPolled(url) {
  const r = await fetch(url, { cache: 'no-store', headers: pollTags[url] ? { 'If-None-Match': pollTags[url] } : {} });
  if (r.status === 304) return { same: true, ok: true };
  const data = await r.json();
  const tag = r.headers.get('ETag');
  if (tag && r.ok) pollTags[url] = tag; else delete pollTags[url];
  return { same: false, ok: r.ok, data };
}

export async function loadData(opts) {
  lastLoad = Date.now();
  setDot('loading');
  try {
    const [tr, hr, gr] = await Promise.all([
      fetchPolled('/api/tickets?all=1'),
      fetchPolled('/api/handoff'),
      fetchPolled('/api/git'),
    ]);
    if (!tr.ok) throw new Error();
    if (!tr.same) state.tickets = tr.data;
    if (!hr.same) state.handoff = hr.data;
    if (!gr.same) state.git     = gr.data;
    setDot('live');
    if (opts?.quiet && tr.same && hr.same && gr.same && Date.now() - lastFullRender < FULL_RENDER_MS) { refreshLive(); return; }
  } catch {
    for (const url in pollTags) delete pollTags[url];   // mock data on screen: the next poll must fetch the real replies
    state.tickets = MOCK.tickets;
    state.handoff = MOCK.handoff;
    state.git     = MOCK.git;
    setDot('mock');
  }
  lastFullRender = Date.now();
  render();
}

function setDot(s) {
  const el = document.getElementById('refresh-dot');
  el.className = 'refresh-dot' + (s !== 'live' ? ' ' + s : '');
}

// t-99fa/t-5c20: header shows the human semantic version (canon vX.Y.Z); the
// per-component build details (board commit, cockpit-daemon build) live in the
// "?" tour panel's Versions section, not a cramped tooltip.
export async function fetchVersion() {
  try {
    const r = await fetch('/api/version');
    if (!r.ok) return;
    const d = await r.json();
    const semver = (d && d.version) ? d.version : 'dev';
    const el = document.getElementById('h-version');
    if (el) { el.textContent = 'canon v' + semver; el.removeAttribute('title'); }
    const canonEl = document.getElementById('tv-canon');
    if (canonEl) canonEl.textContent = 'v' + semver + (d && d.commit && d.commit !== 'dev' ? ' (' + d.commit + ')' : '');
    const boardEl = document.getElementById('tv-board');
    if (boardEl) boardEl.textContent = (d && d.commit) ? d.commit : '—';
    const dmnEl = document.getElementById('tv-daemon');
    if (dmnEl) dmnEl.textContent = (d && d.daemon) ? d.daemon : 'not built';
  } catch {}
}

// t-1543: this file's load-time code; board-main.js runs it after every module has loaded.
export function initCore() {
  // ── Canon Cockpit project scoping (t-a55a) ────────────────────────────────
  // When the board is embedded in a Cockpit tab it is loaded as /?project=<id>.
  // Thread that id onto the board's READ /api/ calls so every panel shows the
  // tab's project. One fetch wrapper covers all ~44 call sites (pre-mortem #1:
  // missing one would leak another project's data). Only READ endpoints are
  // scoped — writes stay on the server's default project this phase (read-only
  // tab), matching the backend (Phase 2b scopes writes). Absent param → no-op,
  // so the standalone single-project board is byte-unchanged.
  (function(){
    const _project = new URLSearchParams(location.search).get('project') || '';
    if (!_project) return; // standalone board — leave fetch untouched
    // t-6a74 (Phase 3): mark the embedded project-tab context so shell-provided
    // chrome (version/daemon/theme/help) can be hidden and the breadcrumb swapped
    // to the folder path. Distinct from the t-ddc8 `body.embed` agent-terminal mode.
    document.documentElement.classList.add('canon-proj-embed');
    // Read endpoints that resolve via effective_root on the server. t-1780:
    // worktrees/worktree-lock now scope too — a shared multi-project instance
    // otherwise showed the shell's launch-time project's worktrees under any tab.
    // (`ticket-image` is deliberately absent: it's only ever an <img> src the browser loads directly, so
    // resolveMockupSrc scopes it itself — t-7d83.)
    // t-5ef8: the rail's Sprint progress card reads v1 pipeline, sprint/<id> and events for the tab's project; t-e7f6: + pipeline (its setup line).
    const READ_RE = /^\/api\/(settings$|pipeline$|tickets|handoff|logbook|tags$|git|why|doc\/|commit\/|project-stats|worktrees|worktree-lock\/|ticket-feature\/|ticket-commit\/|ticket-machines$|cockpit-changes$|ticket\/[^/]+\/github\/|github\/|v1\/(pipeline$|sprint\/|events$))/;
    // t-8485: editable-tab WRITE endpoints that also take ?project (POST). Scope
    // these so drag-status / create / edit-body / edit-doc / demo / visual / worktree
    // create/unlock done inside a project tab target THAT project. Deliberately
    // EXCLUDES the OUT set (cockpit / cockpit-restart / version / ci-workflow /
    // headless-run) and /api/projects (registry add) — those stay unscoped.
    // t-d271: the GitHub workflow routes (ticket/<id>/github/*, github/sync*) run tkt in the tab's project.
    // t-d254: ticket-commit/ (GET plan + POST commit) — unscoped, a tab would classify
    // and COMMIT in the board's default project instead of the tab's (live-caught, VM).
    const WRITE_RE = /^\/api\/(settings$|tickets$|tags$|ticket\/[^/]+\/(status|body|demo|manual|full_check|tags|visual|github\/)|doc\/|worktrees$|worktree-unlock\/|ticket-commit\/|github\/)/;
    const _fetch = window.fetch.bind(window);
    window.fetch = function(input, init){
      try {
        const method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
        let url = typeof input === 'string' ? input : (input && input.url);
        if (typeof url === 'string') {
          // Match on the pathname (WRITE_RE anchors like `tickets$`, so compare path only).
          const path = url.split('?')[0];
          const isRead  = method === 'GET' && READ_RE.test(path);
          const isWrite = (method === 'POST' || method === 'PUT') && WRITE_RE.test(path);
          if (isRead || isWrite) {
            const u = new URL(url, location.origin);
            if (!u.searchParams.has('project')) {
              u.searchParams.set('project', _project);
              url = u.pathname + u.search;
              if (typeof input === 'string') input = url;
              else input = new Request(url, input);
            }
          }
        }
      } catch (e) { /* fall through to unmodified fetch */ }
      return _fetch(input, init);
    };
    // expose for the shell/debug
    window.__canonProject = _project;
  })();
}
