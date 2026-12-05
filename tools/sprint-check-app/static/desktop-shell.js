// t-ac13: the desktop app's window (mockup tab 22). /desktop serves cockpit.html; on that path this module turns the
// Cockpit shell into the mockup's layout: title bar (canon, version, ‹, Quick | Deep), the sidebar (New task, Needs you,
// Projects with their tickets, Logbook, the footer buttons), the main area (a project's board: Quick opens a ticket's
// page, Deep shows the board), Settings › Core process, and the status bar. It reuses the shell's own pieces: projects,
// the session poll, project tabs, scratch start, Logbook, theme, keys, help and Admin's Restart. On /cockpit it does nothing.
import { esc, escAttr, IS_DESKTOP } from './cockpit-core.js';
import { getProjects } from './cockpit-projects.js';
import { openProject, openSessionInTab, postToBoard, activeTab } from './cockpit-tabs.js';
import { agentMark, agentName, ageShort, startScratch, sessionView, _projKey } from './cockpit-sessions.js';
import { openLogbookFor } from './cockpit-logbook.js';
import { restartDaemon, fmtUptime } from './cockpit-admin.js';

const ROWS_PER_PROJECT = 5;
const SEEN_KEY = 'canon-desktop-seen';   // ticket keys (pid/id) the user has opened: a closed one not in here shows the green dot
const MODE_KEY = 'canon-desktop-mode';
const FOLD_KEY = 'canon-desktop-folded';

let mode = 'quick';            // 'quick' | 'deep'
let selected = null;           // {pid, id}
let settingsOpen = false;
let sessions = [];
const tickets = new Map();     // pid -> [v1 ticket]
let seen = new Set(), folded = new Set();
let projectsFolded = false;
let coreInfo = { hello: null, cockpit: null };

const $ = id => document.getElementById(id);
const load = (k, d) => { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch (e) { return d; } };
const save = (k, v) => { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) { /* private mode: state lasts the page */ } };
const tkey = (pid, id) => pid + '/' + id;
// The session poll redraws every 5 s: rewrite a region only when its markup changed, so focus, a selection and the
// "Copied" label survive a poll that changed nothing (ages are whole minutes).
const drawn = new WeakMap();
function setHTML(el, html) { if (drawn.get(el) !== html) { el.innerHTML = html; drawn.set(el, html); } }
const appVersion = () => { const v = new URLSearchParams(location.search).get('app') || ''; return /^[0-9A-Za-z.+_-]{1,40}$/.test(v) ? v : ''; };
const onWindows = () => /Windows/i.test(navigator.userAgent);

// ── data ─────────────────────────────────────────────────────────────────────
async function getJSON(url) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(url + ': ' + r.status);
  return r.json();
}
async function loadTickets() {
  await Promise.all(getProjects().map(async p => {
    try { tickets.set(p.id, (await getJSON('/api/v1/tickets?project=' + encodeURIComponent(p.id))).tickets || []); }
    catch (e) { if (!tickets.has(p.id)) tickets.set(p.id, []); }
  }));
  renderSidebar();
}
async function loadCore() {
  try { coreInfo.hello = await getJSON('/api/v1/hello'); } catch (e) { coreInfo.hello = null; }
  try { coreInfo.cockpit = await getJSON('/api/cockpit'); } catch (e) { coreInfo.cockpit = null; }
  renderTitle(); renderStatus(); if (settingsOpen) renderSettings();
}
async function loadWeek() {
  try { const w = await getJSON('/api/v1/week'); weekLine(w); } catch (e) { weekLine(null); }
}

// ── which tickets a project lists ────────────────────────────────────────────
const liveFor = pid => {
  const proj = getProjects().find(p => p.id === pid);
  return proj ? sessions.filter(s => _projKey(s.project_root) === _projKey(proj.path)) : [];
};
const createdMs = t => { const ms = Date.parse(t.created); return isNaN(ms) ? 0 : ms; };
const hasTag = (t, tag) => String(t.tags || '').split(',').map(s => s.trim()).includes(tag);
export function rowsFor(pid, list, live, seenSet, nowMs) {
  const byTicket = new Map(live.filter(s => /^t-[a-z0-9]{4}$/.test(String(s.ticket || ''))).map(s => [s.ticket, s]));
  const newest = (a, b) => createdMs(b) - createdMs(a);
  const liveRows = list.filter(t => byTicket.has(t.id)).sort(newest);
  const doneRows = list.filter(t => t.status === 'closed' && !byTicket.has(t.id) && !seenSet.has(tkey(pid, t.id))
    && nowMs - (Date.parse(t.closed) || 0) < 24 * 3600e3).sort(newest);
  const paused = list.filter(t => t.status === 'in_progress' && !byTicket.has(t.id)).sort(newest);
  const nowOpen = list.filter(t => t.status === 'open' && hasTag(t, 'now') && !byTicket.has(t.id)).sort(newest);
  const shown = [...liveRows, ...doneRows, ...paused, ...nowOpen].slice(0, ROWS_PER_PROJECT);
  const ids = new Set(shown.map(t => t.id));
  const more = list.filter(t => (t.status === 'open' || t.status === 'in_progress') && !ids.has(t.id)).length;
  return { rows: shown.map(t => ({ t, s: byTicket.get(t.id) || null })), more };
}
function stateSlot(t, s, pid) {
  if (s) {
    const st = sessionView(s).state;
    if (st === 'needs-you') return '<b class="dk-need">Needs you</b>';
    if (st === 'working' || st === 'running') return '<i class="dk-spin" title="Working"></i>';
    return '';
  }
  if (t.status === 'closed' && !seen.has(tkey(pid, t.id))) return '<i class="dk-okdot" title="Done, not seen yet"></i>';
  if (t.status === 'in_progress') return '<i class="dk-pause" title="Paused: needs resume"></i>';
  return '';
}
function rowAge(t, s, nowMs) {
  if (s && typeof s.state_secs === 'number') return ageShort(s.state_secs);
  const ms = createdMs(t);
  return ms ? ageShort(Math.max(0, (nowMs - ms) / 1000)) : '';
}

// ── render: sidebar ──────────────────────────────────────────────────────────
function renderSidebar() {
  const side = $('dk-side'); if (!side) return;
  const projects = getProjects(), now = Date.now();
  const needs = sessions.filter(s => sessionView(s).state === 'needs-you' && sessionView(s).ticket);
  let h = '<button type="button" class="dk-new" id="dk-new" title="Start a quick scratch session in this project">+ New task</button>';
  if (needs.length) {
    h += '<div class="dk-sh" id="dk-needsh">Needs you</div>';
    for (const s of needs) {
      const v = sessionView(s);
      h += `<button type="button" class="dk-th dk-needrow" data-pid="${escAttr(v.pid)}" data-id="${escAttr(v.ticket)}"><span class="dk-dot ask"></span>${esc(v.label || 'Needs you')}<small>${esc(v.ticket)}</small></button>`;
    }
  }
  h += `<div class="dk-sec2"><button type="button" class="dk-sech2${projectsFolded ? ' fold' : ''}" id="dk-projh" aria-expanded="${!projectsFolded}">`
    + '<span class="st-ic"><svg viewBox="0 0 16 16"><path d="M2.5 2.5h4.5v4.5H2.5zM9 2.5h4.5v4.5H9zM2.5 9h4.5v4.5H2.5zM9 9h4.5v4.5H9z"/></svg></span>'
    + `Projects <small>${projects.length}</small><i>▾</i></button></div>`;
  if (!projectsFolded) for (const p of projects) {
    const list = tickets.get(p.id) || [];
    const { rows, more } = rowsFor(p.id, list, liveFor(p.id), seen, now);
    const f = folded.has(p.id);
    h += `<div class="dk-proj${f ? ' fold' : ''}" data-pid="${escAttr(p.id)}"><button type="button" class="dk-pc" data-fold="${escAttr(p.id)}" aria-expanded="${!f}" aria-label="Fold ${escAttr(p.name)}">▾</button>`
      + `<button type="button" class="dk-pname" data-board="${escAttr(p.id)}" title="Open the ${escAttr(p.name)} board">${esc(p.name)}</button>`
      + (f ? `<span class="pcnt">${rows.length + more} tasks</span>` : '') + '</div>';
    if (f) continue;
    for (const { t, s } of rows) {
      const on = selected && selected.pid === p.id && selected.id === t.id;
      const agent = (s && s.agent) || t.agent || 'claude';
      h += `<button type="button" class="dk-th dk-tk${on ? ' on' : ''}" data-pid="${escAttr(p.id)}" data-id="${escAttr(t.id)}" title="${escAttr(t.id + ' · ' + (t.title || '') + ' · ' + t.status)}">`
        + `<span class="dk-agi" title="${escAttr(agentName(agent) || agent)}">${agentMark(agent)}</span>${esc(t.id)}`
        + `<small>${esc(rowAge(t, s, now))}</small><span class="dk-st">${stateSlot(t, s, p.id)}</span></button>`;
    }
    if (more) h += `<button type="button" class="dk-th dk-more" data-board="${escAttr(p.id)}" title="Open the board: ${more} more open or in progress">+${more} on the board</button>`;
    h += `<button type="button" class="dk-th dk-log" data-log="${escAttr(p.id)}">≡ Logbook</button>`;
  }
  setHTML(side.querySelector('.dk-sidelist'), h);
}

// ── render: title bar, status bar ────────────────────────────────────────────
function renderTitle() {
  const v = $('dk-ver'); if (v) v.textContent = coreInfo.hello && coreInfo.hello.version ? 'v' + coreInfo.hello.version : '';
  for (const b of document.querySelectorAll('.dk-mode button')) {
    const on = b.dataset.mode === mode;
    b.classList.toggle('on', on); b.setAttribute('aria-pressed', String(on));
  }
}
function renderStatus() {
  const box = $('dk-sbar-agents'); if (!box) return;
  const counts = new Map();
  for (const s of sessions) { const a = String(s.agent || ''); if (a === 'claude' || a === 'copilot') counts.set(a, (counts.get(a) || 0) + 1); }
  setHTML(box, [...counts].map(([a, n]) =>
    `<button type="button" class="dk-meter2 dk-ag" data-sbag="${escAttr(a)}" title="${escAttr((a === 'claude' ? 'Claude Code' : 'Copilot CLI') + ' sessions canon is running now. Open the sessions list')}"><span class="ag">${esc(agentName(a))}</span><span class="dk-sdot"></span><b>${n}</b> running</button>`).join(''));
  const core = $('dk-core'); if (core) core.innerHTML = '<span class="dk-sdot"></span>core running';
}
function weekLine(w) {
  const el = $('dk-week'); if (!el) return;
  if (!w || typeof w.closed !== 'number') { el.hidden = true; return; }
  el.hidden = false;
  const pct = w.evaluated > 0 ? Math.round(100 * w.first_pass / w.evaluated) : null;
  el.innerHTML = `This week: <b>${w.closed}</b> closed` + (pct === null ? '' : ` · <b>${pct}%</b> verified first try`);
}

// ── render: Settings › Core process ──────────────────────────────────────────
function renderSettings() {
  const box = $('dk-settings'); if (!box) return;
  const hello = coreInfo.hello || {}, ck = coreInfo.cockpit || {};
  const n = sessions.length;   // the sessions list holds live sessions only
  const addr = location.host;
  const rows = sessions.map(s => {
    const v = sessionView(s);
    let st = '';
    if (v.state === 'working' || v.state === 'running') st = 'run';
    else if (v.state === 'needs-you') st = 'ask';
    return `<div class="cv-srow"><span class="dk-dot ${st}"></span><code>${esc(v.ticket || v.scratch || '')}</code><span>${esc(v.projName || v.name)}</span><span class="mut">${esc(v.label || '')}</span><small>${esc(typeof v.since === 'number' ? ageShort(v.since) : '')}</small></div>`;
  }).join('') || '<div class="cv-none">No active sessions.</div>';
  setHTML(box, `<div class="st-win">
    <div class="st-top"><div class="st-tabs" role="tablist"><button type="button" class="st-tab on" role="tab" aria-selected="true" title="This computer and every project: core, updates, alerts, models, logs"><svg viewBox="0 0 16 16"><path d="M8 2l5.5 3v6L8 14l-5.5-3V5z"/></svg>canon</button></div></div>
    <div class="st-main">
      <nav class="st-nav"><button type="button" class="st-ni" aria-current="true"><span class="st-ic"><svg viewBox="0 0 16 16"><path d="M3 3.5h10v4H3zM3 9.5h10v3H3zM5 5.5h.01M5 11h.01"/></svg></span>Core process</button></nav>
      <div class="st-body">
        <h3>Core process</h3>
        <p class="st-src">Started by the desktop app. The CLI and the browser Cockpit use this same core.</p>
        <div class="cv-card">
          <span class="st-orb cv-orb" aria-hidden="true"><i class="o1"></i><i class="o2"></i><b></b><u></u></span>
          <div class="cv-main">
            <div class="cv-h"><b>canon core</b><span class="cv-st">Running</span></div>
            <div class="cv-r"><span>Desktop app</span><b id="dk-app-ver">${esc(appVersion() || '—')}</b></div>
            <div class="cv-r"><span>Core</span><b>canon-go ${esc(hello.version || '—')} <span class="cv-hash" title="Build of core and its board; also in Copy diagnostics">(${esc(hello.commit || '—')})</span></b></div>
            <div class="cv-r"><span>Address</span><b><code>${esc(addr)}</code> · ${onWindows() ? 'this PC only' : 'this Mac only'}</b></div>
            <div class="cv-r"><span>Uptime</span><b>${esc(fmtUptime(ck.shell_uptime_secs))}</b></div>
            <div class="cv-note">${n} agent${n === 1 ? '' : 's'} running. Closing the window keeps them going.</div>
            <div class="cv-btns"><button type="button" class="dk-b p" id="dk-restart">↻ Restart core</button></div>
          </div>
        </div>
        <div class="cv-tiles"><div class="cv-t acc"><b>${getProjects().length}</b>Projects</div><div class="cv-t ok"><b>${n}</b>Running agents</div></div>
        <div class="cv-sess"><h4>Sessions · all projects</h4>${rows}</div>
        <div class="cv-acts"><button type="button" class="dk-b" id="dk-diag" title="Versions and build, address, uptime and the session list">Copy diagnostics</button></div>
      </div>
    </div></div>`);
}
export function diagnostics() {
  const hello = coreInfo.hello || {}, ck = coreInfo.cockpit || {};
  const lines = ['canon desktop diagnostics', 'Desktop app: ' + (appVersion() || '—'), 'Core: canon-go ' + (hello.version || '—') + ' (' + (hello.commit || '—') + ')',
    'Address: ' + location.host, 'Uptime: ' + fmtUptime(ck.shell_uptime_secs), 'Daemon: ' + (ck.running ? 'running' : 'not started'), 'Sessions:'];
  for (const s of sessions) { const v = sessionView(s); lines.push('  ' + (v.ticket || v.scratch || '?') + ' · ' + (v.projName || v.name) + ' · ' + (v.label || '') + ' · ' + (v.agent || '')); }
  if (!sessions.length) lines.push('  none');
  return lines.join('\n');
}

// ── modes and navigation ─────────────────────────────────────────────────────
const post = (pid, msg) => postToBoard(pid, Object.assign({ source: 'canon-cockpit-shell' }, msg));
function showSettings(on) {
  settingsOpen = on;
  document.documentElement.classList.toggle('dk-settings-on', on);
  $('dk-gear')?.classList.toggle('on', on);
  if (on) { renderSettings(); loadCore(); }
}
function openTicket(pid, id) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  showSettings(false);
  selected = { pid, id };
  seen.add(tkey(pid, id)); save(SEEN_KEY, [...seen]);
  openSessionInTab({ proot: proj.path, ticket: id, show: mode === 'deep' });
  renderSidebar();
}
function openBoard(pid) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  showSettings(false);
  setMode('deep');
  openProject(proj.id, proj.name, { quiet: true });
  post(pid, { type: 'show-board' });
}
function setMode(m) {
  if (m === mode) { renderTitle(); return; }
  mode = m; save(MODE_KEY, m);
  renderTitle();
  if (settingsOpen) return;
  const pid = selected ? selected.pid : activeTab;
  if (!getProjects().some(p => p.id === pid)) return;
  if (m === 'deep') post(pid, { type: 'show-board' });
  else if (selected) openTicket(selected.pid, selected.id);
}
function selectedProject() {
  const ps = getProjects();
  return (selected && ps.find(p => p.id === selected.pid)) || ps[0] || null;   // the selected row's project, else the first (criterion)
}

// ── build the frame once ─────────────────────────────────────────────────────
function build() {
  const html = document.documentElement;
  html.classList.add('desktop');
  const app = document.querySelector('.app');
  const tb = document.createElement('header');
  tb.className = 'dk-tb';
  tb.innerHTML = '<div class="dk-brand"><svg class="dk-logo" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true"><path d="M3 13.5 15.5 7l2 3.8L5 17.3z"/><circle cx="9" cy="17.5" r="3"/><path d="M19 6.5l2-1M19.5 9.5l2.2.3M18 4.5l.6-2"/></svg>'
    + '<span class="dk-app">canon</span><span class="dk-ver" id="dk-ver"></span>'
    + '<button type="button" class="dk-coll" id="dk-coll" aria-label="Collapse sidebar" title="Collapse sidebar">‹</button></div>'
    + '<div class="dk-mode" role="group" aria-label="Flow"><button type="button" data-mode="quick">Quick</button><button type="button" data-mode="deep">Deep</button></div>';
  const side = document.createElement('nav');
  side.className = 'dk-side'; side.id = 'dk-side'; side.setAttribute('aria-label', 'Projects and tasks');
  side.innerHTML = '<div class="dk-sidelist"></div><div class="dk-sfoot"><div class="dk-fbtns" id="dk-fbtns">'
    + '<button type="button" id="dk-gear" aria-label="Settings" title="Settings (Cmd+, or Ctrl+,)"><svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="2.2"/><path d="M8 1.8v1.6M8 12.6v1.6M1.8 8h1.6M12.6 8h1.6M3.6 3.6l1.1 1.1M11.3 11.3l1.1 1.1M3.6 12.4l1.1-1.1M11.3 4.7l1.1-1.1"/></svg></button>'
    + '</div></div>';
  const sbar = document.createElement('footer');
  sbar.className = 'dk-sbar'; sbar.setAttribute('role', 'status'); sbar.setAttribute('aria-label', 'Agent usage and core status');
  sbar.innerHTML = '<span class="dk-sbar-agents" id="dk-sbar-agents"></span><button type="button" class="dk-wk" id="dk-week" hidden title="From the activity log, all projects, last 7 days: tickets closed, and how many passed the binding evaluator on its first verdict"></button><span class="core" id="dk-core"></span>';
  const settings = document.createElement('section');
  settings.className = 'dk-settings'; settings.id = 'dk-settings';
  document.querySelector('.below').prepend(side);   // in the shell's grid, in place of its sidebar (hidden by desktop-shell.css)
  app.prepend(tb); app.append(sbar);
  document.querySelector('.main').append(settings);
  // the shell's footer buttons move into the icon grid: Theme ◐, Keyboard, Help (the shell modules find them by id)
  const grid = $('dk-fbtns');
  const theme = $('theme-btn'), keys = $('keys-btn'), help = $('help-btn'), pop = $('theme-pop');
  if (theme) { theme.textContent = '◐'; theme.title = 'Theme: mode and colours'; theme.setAttribute('aria-label', 'Theme'); grid.append(theme); }
  if (pop) side.querySelector('.dk-sfoot').append(pop);
  if (keys) grid.append(keys);
  if (help) { help.textContent = '?'; help.title = 'Help'; help.setAttribute('aria-label', 'Help'); grid.append(help); }
}
function wire() {
  document.addEventListener('click', ev => {
    const t = ev.target.closest('button'); if (!t) return;
    if (t.id === 'dk-new') { const p = selectedProject(); if (p) { showSettings(false); setMode('quick'); startScratch(p.id); } return; }
    if (t.id === 'dk-gear') { showSettings(!settingsOpen); return; }
    if (t.id === 'dk-coll') {
      const c = document.documentElement.classList.toggle('dk-coll');
      t.textContent = c ? '›' : '‹'; t.title = c ? 'Expand sidebar' : 'Collapse sidebar'; t.setAttribute('aria-label', t.title); return;
    }
    if (t.id === 'dk-projh') { projectsFolded = !projectsFolded; renderSidebar(); return; }
    if (t.id === 'dk-restart') { restartDaemon(); return; }
    if (t.id === 'dk-diag') {
      const show = label => { t.textContent = label; setTimeout(() => { t.textContent = 'Copy diagnostics'; }, 1500); };
      const copy = navigator.clipboard ? navigator.clipboard.writeText(diagnostics()) : Promise.reject();
      copy.then(() => show('Copied'), () => show('Copy failed'));   // a failed copy says so, not a dead click
      return;
    }
    if (t.id === 'dk-week') { const p = selectedProject(); if (p) openLogbookFor(p.id); return; }
    if (t.dataset.mode && t.closest('.dk-mode')) { showSettings(false); setMode(t.dataset.mode); return; }   // the theme picker's Mode buttons carry data-mode too
    if (t.dataset.fold) { const id = t.dataset.fold; folded.has(id) ? folded.delete(id) : folded.add(id); save(FOLD_KEY, [...folded]); renderSidebar(); return; }
    if (t.dataset.board) { openBoard(t.dataset.board); return; }
    if (t.dataset.log) { openLogbookFor(t.dataset.log); return; }
    if (t.dataset.sbag) { showSettings(true); return; }
    if (t.dataset.pid && t.dataset.id) { openTicket(t.dataset.pid, t.dataset.id); return; }
  });
  document.addEventListener('keydown', ev => {
    if (ev.key === ',' && (ev.metaKey || ev.ctrlKey) && !ev.altKey) { ev.preventDefault(); showSettings(true); }
  });
  document.addEventListener('canon-sessions', ev => {
    sessions = (ev.detail && ev.detail.rows) || [];
    renderSidebar(); renderStatus(); if (settingsOpen) renderSettings();
  });
  document.addEventListener('canon-projects', () => loadTickets());
}

export function initDesktop() {
  if (!IS_DESKTOP) return;
  seen = new Set(load(SEEN_KEY, [])); folded = new Set(load(FOLD_KEY, []));
  mode = load(MODE_KEY, 'quick') === 'deep' ? 'deep' : 'quick';
  build(); wire();
  renderTitle(); renderStatus(); renderSidebar();
  loadCore(); loadTickets(); loadWeek();
  setInterval(loadTickets, 30000);
  setInterval(loadWeek, 300000);
  setInterval(loadCore, 60000);
}
