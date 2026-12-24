// t-4bbd: the desktop window's Settings (mockup tab 22): one frame, tabs `canon` and `Project`, a page list on the left, the page on
// the right. Pages either render here (Core process, Skills, Deregister) or are today's Cockpit panels MOVED in on first show
// (Admin's Model tiers, Logging, Integrity; Factory's GitHub, Pipeline, Agentic factory): one copy in the DOM, their own modules still
// render and wire them, so the browser Cockpit and the desktop share them. Only desktop-shell.js calls this, and only on /desktop.
import { esc, escAttr } from './cockpit-core.js';
import { getProjects, refreshSkills, dereg, registerSkill } from './cockpit-projects.js';
import { showAdminPanel, loadAdmin, fmtUptime } from './cockpit-admin.js';
import { facTab, ghPickProject, factoryProject, setFactoryProject } from './cockpit-factory.js';
import { agentMark, agentName, _projKey, scratchIcon, sessionTime, sessionView, ticketTitle } from './cockpit-sessions.js';
import { canKill, confirmEnd } from './cockpit-end.js';

const ic = d => `<span class="st-ic"><svg viewBox="0 0 16 16"><path d="${d}"/></svg></span>`;
const ICONS = {
  core: 'M3 3.5h10v4H3zM3 9.5h10v3H3zM5 5.5h.01M5 11h.01',
  tiers: 'M3 13V9M6.5 13V6M10 13V8M13.5 13V3',
  logging: 'M3 4h10M3 7h10M3 10h7M3 13h5',
  integrity: 'M8 2l5 2v4c0 3-2.2 5-5 6-2.8-1-5-3-5-6V4z',
  github: 'M5 3v7M5 10a2 2 0 1 0 0 3 2 2 0 0 0 0-3zM11 3a2 2 0 1 0 0 3 2 2 0 0 0 0-3zM11 6c0 3-6 2-6 4',
  pipeline: 'M2.5 8h3M10.5 8h3M5.5 6h5v4h-5zM13.5 5.5v5',
  factory: 'M2 13.67V7l4 2.33v-2.33l4 2.33V3.33h3v10.33zM4.67 11.67h1M8 11.67h1M11 11.67h0.67',   // the Cockpit's Factory nav icon (cockpit.html #nav-factory), scaled from 24 to 16 units
  config: 'M3 5h10M3 11h10M9 3v4M5.5 9v4',   // two sliders: a track each with its knob
  skills: 'M8 2.5l1.7 3.5 3.8.5-2.8 2.6.7 3.8L8 11.1 4.6 12.9l.7-3.8L2.5 6.5l3.8-.5z',
  dereg: 'M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.7 9h5.6l.7-9',
};
// The page registry: the one place that says what Settings shows and in what order. `node` = a Cockpit panel moved in by id.
// `wide`: a page of grids that reflow into the frame's width; every other page (rows of a card, a form) stops at a reading width.
const PAGES = [
  { tab: 'canon', id: 'core', label: 'Core process', icon: 'core' },
  { tab: 'canon', id: 'tiers', wide: true, label: 'Model tiers', icon: 'tiers', sep: true, node: 'ad-panel-tiers', show: () => { showAdminPanel('tiers'); loadAdmin(); } },
  { tab: 'canon', id: 'logging', label: 'Logging', icon: 'logging', node: 'ad-panel-logging', show: () => showAdminPanel('logging') },
  { tab: 'canon', id: 'integrity', label: 'Integrity', icon: 'integrity', node: 'ad-panel-integrity', show: () => showAdminPanel('integrity') },
  { tab: 'project', id: 'github', wide: true, label: 'GitHub', icon: 'github', node: 'fac-gh', show: () => facTab('gh') },
  { tab: 'project', id: 'pipeline', wide: true, label: 'Pipeline', icon: 'pipeline', node: 'fac-pipe', show: () => facTab('pipe') },
  { tab: 'project', id: 'factory', wide: true, label: 'Agentic factory', icon: 'factory', node: 'fac-line', show: () => facTab('line') },
  { tab: 'project', id: 'skills', label: 'Skills', icon: 'skills', show: () => loadSkills() },
  { tab: 'project', id: 'config', label: 'Config', icon: 'config', show: () => loadConfig() },
  { tab: 'project', id: 'dereg', label: 'Deregister or remove', icon: 'dereg', sep: true, danger: true, show: () => renderDereg() },
];
const TAB_ICON = { canon: 'M8 2l5.5 3v6L8 14l-5.5-3V5z', project: 'M2 4.5h4l1.5 1.5H14v6.5H2z' };

let ctx = null;               // from desktop-shell.js: {core(), setHTML(el, html), addProject(), openSession(view)}
let tab = 'canon', page = { canon: 'core', project: 'github' };
const $ = id => document.getElementById(id);
const pagesOf = t => PAGES.filter(p => p.tab === t);
const project = () => getProjects().find(p => p.id === factoryProject()) || null;

function build(box) {
  box.innerHTML = `<div class="st-win">
    <div class="st-top"><div class="st-tabs" role="tablist">${['canon', 'project'].map(t =>
      `<button type="button" class="st-tab" role="tab" data-sttab="${t}"><svg viewBox="0 0 16 16"><path d="${TAB_ICON[t]}"/></svg>${t === 'canon' ? 'canon' : 'Project'}${t === 'project' ? '<span class="st-pchip" id="st-pchip"></span>' : ''}</button>`).join('')}</div></div>
    <div class="st-main"><nav class="st-nav" id="st-nav" aria-label="Settings pages"><div class="st-proj" id="st-proj" hidden><div class="st-plabel">Project</div><div class="st-prow" id="st-prow"><button type="button" class="st-padd" id="st-padd" title="Add a project" aria-label="Add a project">+</button></div></div><div id="st-list"></div></nav>
      <div class="st-body" id="st-body">${PAGES.map(p => `<section class="st-page${p.wide ? ' st-wide' : ''}" data-stsec="${p.id}" hidden></section>`).join('')}</div></div></div>`;
  // Factory's own project picker moves into the nav: it is a view of factoryProject(), which GitHub and Pipeline also follow (t-6276)
  const sel = $('fac-gh-project'); if (sel) $('st-prow').prepend(sel);
  box.addEventListener('click', ev => {
    const b = ev.target.closest('button'); if (!b || !box.contains(b)) return;
    if (b.dataset.sttab) { tab = b.dataset.sttab; draw(); return; }
    if (b.dataset.stpage) { page[tab] = b.dataset.stpage; draw(); return; }
    if (b.id === 'st-padd' || b.id === 'st-noproj-add') { ctx.addProject(); return; }
    if (b.id === 'st-skreg') { const p = project(); if (p) registerSkill(p.id, p.name, p.path, 'sprint', b).then(loadSkills); return; }
    if (b.id === 'st-skrefresh') { const p = project(); if (p) refreshSkills(p.id, p.name, p.path, b).then(loadSkills); return; }
    if (b.id === 'st-dereg') { const p = project(); if (p) dereg(p.id, p.name); return; }
  });
  box.addEventListener('change', ev => { if (Object.hasOwn(CONFIG_KEYS, ev.target.id)) saveConfig(ev.target); });   // t-9c10, t-1a63
  // t-6276: Factory refreshes its own panels (GitHub, Pipeline); Settings redraws the chip and its own project pages
  document.addEventListener('canon-factory-project', () => {
    drawChip();
    const p = PAGES.find(x => x.id === page[tab]);
    if (tab === 'project' && p && !p.node && $('dk-settings')?.offsetParent !== null) showPage();
  });
}

function drawChip() { const c = $('st-pchip'), p = project(); if (c) { c.textContent = p ? p.name : ''; c.hidden = !p; } }
function draw() {
  for (const b of document.querySelectorAll('[data-sttab]')) { const on = b.dataset.sttab === tab; b.classList.toggle('on', on); b.setAttribute('aria-selected', String(on)); }
  const hasProjects = getProjects().length > 0;
  $('st-proj').hidden = tab !== 'project';
  if (hasProjects) ghPickProject();   // fills the picker from the registry, keeping its value (the Project tab's chip names it)
  drawChip();
  const list = tab === 'project' && !hasProjects ? []
    : pagesOf(tab).map(p => `${p.sep ? '<hr class="st-sep">' : ''}<button type="button" class="st-ni${p.danger ? ' danger' : ''}" data-stpage="${p.id}"${p.id === page[tab] ? ' aria-current="true"' : ''}>${ic(ICONS[p.icon])}${esc(p.label)}</button>`);
  $('st-list').innerHTML = list.join('');
  showPage();
}
function showPage() {
  const none = tab === 'project' && !getProjects().length;
  for (const s of document.querySelectorAll('.st-page')) s.hidden = none || s.dataset.stsec !== page[tab];
  if (none) { noProjects(); return; }
  const p = PAGES.find(x => x.id === page[tab]), sec = document.querySelector(`.st-page[data-stsec="${p.id}"]`);
  $('st-noproj')?.remove();
  if (p.node && !sec.firstChild) { const n = $(p.node); if (n) sec.append(n); }
  if (p.id === 'core') renderCore();
  else if (p.show) p.show();
}
function noProjects() {
  if ($('st-noproj')) return;
  $('st-body').insertAdjacentHTML('beforeend', '<div class="st-noproj" id="st-noproj"><h3>No project registered</h3><p class="st-src">Project settings belong to a project. Add one first.</p><button type="button" class="dk-b p" id="st-noproj-add">Add a project</button></div>');
}

// ── Core process ─────────────────────────────────────────────────────────────
// A second Open of the same session within this window is the second click of a double click: it is ignored, so the board gets one open.
let lastOpen = { key: '', at: 0 };
const OPEN_REPEAT_MS = 600;
export function renderCore() {
  const sec = document.querySelector('.st-page[data-stsec="core"]'); if (!sec || !ctx) return;
  const { hello = {}, cockpit = {}, sessions = [], windows = false, state = { cls: '', label: 'Running' } } = ctx.core();
  const n = sessions.length;
  // t-05f7: each row is the sidebar's session row (agent mark, title, project · kind · where · time) with Open and Kill, the Admin table's paths
  const views = sessions.map(s => sessionView(s));
  const rows = views.map((v, i) => {
    const st = v.state === 'working' || v.state === 'running' ? 'run' : v.state === 'needs-you' ? 'ask' : '';
    const kind = v.agent === 'term' ? 'Terminal' : (agentName(v.agent) || v.agent || 'agent');
    const icon = v.scratch ? scratchIcon(v.agent) : agentMark(v.agent);   // the sidebar row's expression (cockpit-sessions.js)
    const pid = (getProjects().find(p => _projKey(p.path) === _projKey(v.proot)) || {}).id || '';
    const head = v.ticket ? `<span class="ag-id">${esc(v.ticket)}</span>${esc(ticketTitle(pid, v.ticket))}` : esc(v.scrTitle || (v.agent === 'term' ? 'Terminal' : 'Scratch session'));
    const where = !v.cwd || _projKey(v.cwd) === _projKey(v.proot) ? 'main checkout' : (v.cwd.split(/[\\/]/).filter(Boolean).pop() || v.cwd);
    const dur = sessionTime(v).dur;
    const meta = [v.projName || v.name, kind, where, dur ? dur + ' in session' : ''].filter(Boolean).join(' \u00b7 ');
    return `<div class="cv-srow"><span class="dk-dot ${st}"></span><span class="cv-sicon">${icon}</span>`
      + `<div class="cv-stext"><div class="cv-stitle" title="${escAttr(v.ticket || v.scratch || '')}">${head}</div><div class="cv-smeta">${esc(meta)}</div></div>`
      + `<div class="cv-sacts"><button type="button" class="dk-b" data-sopen="${i}" title="Show this session's tab">Open</button>`
      + (canKill(v) ? `<button type="button" class="dk-b b-danger" data-skill="${i}" title="End now, without saving; it asks first">Kill</button>` : '') + `</div></div>`;
  }).join('') || '<div class="cv-none">No active sessions.</div>';
  ctx.setHTML(sec, `<h3>Core process</h3>
    <p class="st-src">Started by the desktop app. The CLI and the browser Cockpit use this same core.</p>
    <div class="cv-card">
      <span class="st-orb cv-orb" aria-hidden="true"><i class="o1"></i><i class="o2"></i><b></b><u></u></span>
      <div class="cv-main">
        <div class="cv-h"><b>canon core</b><span class="cv-st ${state.cls}">${state.label}</span></div>
        <div class="cv-r"><span>Desktop app</span><b id="dk-app-ver">${esc(hello.version || '—')}</b></div>
        <div class="cv-r"><span>Core</span><b>canon-go ${esc(hello.version || '—')}</b></div>
        <div class="cv-r"><span>Address</span><b><code>${esc(location.host)}</code> · ${windows ? 'this PC only' : 'this Mac only'}</b></div>
        <div class="cv-r"><span>Uptime</span><b>${esc(fmtUptime(cockpit.shell_uptime_secs))}</b></div>
        <div class="cv-note">${n} agent${n === 1 ? '' : 's'} running. Closing the window keeps them going.</div>
        <div class="cv-btns"><button type="button" class="dk-b b-danger-main" id="dk-stop" title="Stop the daemon that runs the agents; it asks first">■ Stop core</button><button type="button" class="dk-b p" id="dk-restart">↻ Restart core</button></div>
      </div>
    </div>
    <div class="cv-tiles"><div class="cv-t acc"><b>${getProjects().length}</b>Projects</div><div class="cv-t ok"><b>${n}</b>Running agents</div></div>
    <div class="cv-sess"><h4>Sessions · all projects</h4>${rows}</div>
    <div class="cv-acts"><button type="button" class="dk-b" id="dk-diag" title="Versions and build, address, uptime and the session list">Copy diagnostics</button></div>`);
  // onclick, not addEventListener: setHTML keeps the list node when its markup is unchanged (a poll), so each render replaces the handler instead of stacking one
  const list = sec.querySelector('.cv-sess'); if (list) list.onclick = ev => {
    const b = ev.target.closest('button[data-sopen],button[data-skill]'); if (!b) return;
    if (b.dataset.sopen !== undefined) {
      const v = views[+b.dataset.sopen], key = (v.sid || '') + '|' + (v.ticket || v.scratch || ''), now = Date.now();
      if (key === lastOpen.key && now - lastOpen.at < OPEN_REPEAT_MS) return;
      lastOpen = { key, at: now };
      ctx.openSession(v);   // the sidebar's own open: it leaves Settings, which a tab change alone does not when the project is already on screen (t-bad2)
    }
    else confirmEnd(views[+b.dataset.skill], 'kill');
  };
}

// ── Skills, Deregister ───────────────────────────────────────────────────────
let skillsGen = 0;
async function loadSkills() {
  const sec = document.querySelector('.st-page[data-stsec="skills"]'), p = project(); if (!sec || !p) return;
  const gen = ++skillsGen;
  let h = null;
  try { const r = await fetch('/api/skills-health?project=' + encodeURIComponent(p.id)); h = r.ok ? await r.json() : null; } catch (e) { h = null; }
  if (gen !== skillsGen) return;   // a later project or Refresh owns the page
  const list = h && h.ok ? (h.skills || []).map(s => {
    const bad = s.problems && s.problems.length;
    return `<div class="st-skill${bad ? ' bad' : ''}"><b>${esc(s.name)}</b><span>${bad ? '⚠ ' + esc(s.problems.join(', ')) : 'ok'}</span></div>`;
  }).join('') || '<div class="cv-none">No skills installed in this project.</div>'
    : `<div class="cv-none">⚠ ${esc((h && h.error) || 'could not check')}</div>`;
  // the sprint skill is the one canon needs (the session page's "Register sprint" nudge): offer it here too, through the same flow
  const noSprint = h && h.ok && !(h.skills || []).some(s => s.name === 'sprint');
  sec.innerHTML = `<h3>Skills</h3><p class="st-src">The canon skills installed in <b>${esc(p.name)}</b>, and any problem Refresh can fix.</p>
    <div class="cv-sess st-skills">${list}</div><div class="cv-acts">${noSprint ? '<button type="button" class="dk-b p" id="st-skreg" title="Add canon\'s sprint skill to this project (skills.sh add sprint)">Register sprint</button>' : ''}<button type="button" class="dk-b" id="st-skrefresh">Refresh skills</button></div>`;
}
// ── Config (t-9c10) ──────────────────────────────────────────────────────────
// claude.remote_control and the claude.fresh_* keys (t-1a63) of the project's .canon/settings.local.json, through /api/settings (loopback Origin, one setting.changed event).
const RC_KEY = 'claude.remote_control';
// t-1a63: with both fresh boxes off nothing is cleared whatever the limit says, so the limit is disabled and keeps its value
const CONFIG_KEYS = { 'st-rc': RC_KEY, 'st-fc': 'claude.fresh_close', 'st-fb': 'claude.fresh_build', 'st-fm': 'claude.fresh_min_tokens' };
const FRESH_LIMITS = [150000, 250000, 350000, 600000];
let configGen = 0;
const syncFreshLimit = () => { $('st-fm').disabled = !!$('st-fm').dataset.bad || !($('st-fc').checked || $('st-fb').checked); };
async function loadConfig() {
  const sec = document.querySelector('.st-page[data-stsec="config"]'), p = project(); if (!sec || !p) return;
  const gen = ++configGen;
  let values = null, problem = '', freshProblem = '';
  try {
    const r = await fetch('/api/settings?project=' + encodeURIComponent(p.id)), d = await r.json().catch(() => null);
    if (!r.ok || !d || d.ok === false) problem = (d && d.error) || `The settings could not be read (HTTP ${r.status}).`;
    else { 
      values = d.values || {};
      const about = w => w.includes('claude.fresh_');   // t-1a63: a fresh-session warning belongs to its own box, and never blocks Remote Control
      problem = (d.warnings || []).find(w => !about(w)) || ''; freshProblem = (d.warnings || []).find(about) || '';
    }
  } catch (e) { problem = 'The settings could not be read: the board server did not answer.'; }
  if (!values) freshProblem = problem;
  if (gen !== configGen) return;   // a later project or save owns the page
  const val = k => values && values[k] ? values[k].value : undefined;
  const box = (id, dead) => { const on = val(CONFIG_KEYS[id]) === true; return `<input type="checkbox" id="${id}" data-was="${on ? '1' : ''}"${on ? ' checked' : ''}${dead(on) ? ' disabled' : ''}>`; };
  const limit = val(CONFIG_KEYS['st-fm']) || FRESH_LIMITS[0], unread = () => !values;
  sec.innerHTML = `<h3>Config</h3><p class="st-src">Settings for <b>${esc(p.name)}</b> only, saved in its <code>.canon/settings.local.json</code> (not committed).</p>
    <div class="st-cfg">
      <label class="st-opt">${box('st-rc', on => problem && !on)} <b>Start Claude sessions with Remote Control on</b></label>
      <div class="cv-note">New Claude sessions start with <code>--remote-control &lt;ticket id&gt;</code>, so the Claude Code app lists them by ticket id. Off by default; applies to the next session. A Team or Enterprise organization can disable Remote Control: sessions then start but cannot be reached remotely.</div>
      <div class="cv-note" id="st-rc-msg" role="status">${esc(problem)}</div>
    </div>
    <div class="st-cfg" id="st-fresh">
      <label class="st-opt">${box('st-fc', unread)} <b>Start large closes in a fresh Claude session</b></label>
      <label class="st-opt">${box('st-fb', unread)} <b>Start large builds in a fresh Claude session</b></label>
      <label class="st-opt">Start fresh when the session holds at least <select id="st-fm" data-was="${esc(String(limit))}"${values ? '' : ' data-bad="1"'}>${FRESH_LIMITS.map(n => `<option value="${n}"${n === limit ? ' selected' : ''}>${n / 1000}k tokens</option>`).join('')}</select></label>
      <div class="cv-note">When the close or build begins, the Cockpit clears a session this large and continues from the ticket files, so later steps do not re-read the earlier conversation. It adds about a minute. Claude Code only; applies to the next session.</div>
      <div class="cv-note" id="st-fresh-msg" role="status">${esc(freshProblem)}</div>
    </div>`;
  syncFreshLimit();
}
async function saveConfig(el) {
  const p = project(); if (!p) return;
  const check = el.type === 'checkbox', msg = $(el.id === 'st-rc' ? 'st-rc-msg' : 'st-fresh-msg'), was = el.dataset.was, want = check ? el.checked : Number(el.value);
  el.disabled = true; msg.textContent = '';
  let ok = false, why = '';
  try {
    const r = await fetch('/api/settings?project=' + encodeURIComponent(p.id), { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ key: CONFIG_KEYS[el.id], value: want }) });
    const d = await r.json().catch(() => ({}));
    ok = r.ok && d.ok !== false; why = (d && d.error) || `HTTP ${r.status}`;
  } catch (e) { why = 'the board server did not answer'; }
  el.disabled = false;
  if (ok) el.dataset.was = check ? (want ? '1' : '') : String(want);
  else if (check) el.checked = was === '1';
  else el.value = was;
  if (el.id !== 'st-rc' && $('st-fm')) syncFreshLimit();
  msg.textContent = ok ? 'Saved: applies to the next Claude session.' : `Could not save: ${why}`;
  if (ok && el.id === 'st-rc') document.dispatchEvent(new CustomEvent('canon-remote-control'));
}
function renderDereg() {
  const sec = document.querySelector('.st-page[data-stsec="dereg"]'), p = project(); if (!sec || !p) return;
  sec.innerHTML = `<h3>Deregister or remove</h3><p class="st-src">Removes <b>${esc(p.name)}</b> (<code>${esc(p.path)}</code>) from canon's project list. The folder and its files are not touched.</p>
    <div class="cv-acts"><button type="button" class="dk-b danger" id="st-dereg" data-id="${escAttr(p.id)}">Deregister ${esc(p.name)}</button></div>`;
}

// ── entry points for desktop-shell.js ────────────────────────────────────────
export function initSettings(box, context) { ctx = context; build(box); }
export function openSettings(to, pid) {   // pid: a project's ⋯ › Project settings opens on that project
  if (to) { const p = PAGES.find(x => x.id === to); if (p) { tab = p.tab; page[tab] = p.id; } }
  draw();
  if (pid) setFactoryProject(pid);   // refuses an unregistered id
}
export function projectsChanged() { if ($('st-list') && $('dk-settings')?.offsetParent !== null) draw(); }
