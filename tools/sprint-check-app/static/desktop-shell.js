// t-ac13: the desktop app's window (mockup tab 22). /desktop serves cockpit.html; on that path this module turns the
// Cockpit shell into the mockup's layout: title bar (canon, version, ‹, the frame strip), the sidebar (New task, Needs you,
// Projects with their tickets and scratch sessions, each project's ⋯ menu, the footer buttons), the main area (a project's board, or one of its session tabs), Settings › Core process, and the status bar. It reuses the shell's own pieces: projects,
// the session poll, project tabs, scratch start, Logbook, theme, keys, help and Admin's Restart. On /cockpit it does nothing.
import { cockpitConfirm, esc, escAttr, IS_DESKTOP, toast } from './cockpit-core.js';
import { prefixLabel } from './cockpit-keys.js';
import { activateTab, closeSplit, isProjectTab, openMenu, openProject, openSessionInTab, postToBoard, activeTab, openTabs, split } from './cockpit-tabs.js';
import { openSessionMenu } from './cockpit-end.js';
import { activeFrame, frames } from './cockpit-frames.js';
import { SCRATCH_ID_RE, agentMark, agentName, ageShort, newScratchId, scratchIcon, startScratch, sessionView, taskText, suSpan, _projKey } from './cockpit-sessions.js';
import { cloudAge, cloudClass, cloudGlyphHTML, cloudMark, cloudRowsFor, cloudTabsChanged, cloudWhat, providerOf, showCloudTicket } from './cockpit-cloud.js';
import { openLogbookFor } from './cockpit-logbook.js';
import { restartDaemon, stopDaemon, fmtUptime } from './cockpit-admin.js';
import { dereg, getProjects, load as loadProjects, openAdd } from './cockpit-projects.js';
import { initSettings, openSettings, renderCore, projectsChanged } from './desktop-settings.js';
import { discardDraft, draftHasText, draftPid, draftSaved, initCompose, openCompose } from './desktop-compose.js';
import { projectHealth, healthIssues } from './project-health.js';
import { workingTip } from './working-tip.js';
import { WAIT_LABEL, sprintStage, waitingOn } from './sprint-progress-card.js';

const ROWS_PER_PROJECT = 5;
const FOLDER_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" aria-hidden="true"><path d="M3 6.5h6l2 2.5h10v10H3z"/></svg>';
const SEEN_KEY = 'canon-desktop-seen';   // ticket keys (pid/id) the user has opened: a closed one not in here shows the green dot
const FOLD_KEY = 'canon-desktop-folded';

let closing = null;            // t-01e9: {pid, id} the strip x asked the board to close, until the board reports it gone
let selected = null;           // {pid, id} (a ticket) or {pid, scratch} (a scratch session)
let pmenu = '';                // the project whose ⋯ menu is open
let mainPage = null;           // what the main area shows over the board: null | 'settings' | 'add' | 'compose'
let sessions = [];
const tickets = new Map();     // pid -> [v1 ticket]
const health = new Map();      // pid -> projectHealth() answer (t-65ed); an unread project has none and shows no alert
const remote = new Map();      // pid -> true when the project's claude.remote_control reads true (t-9c10); anything else shows no icon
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
// t-89a5: what the last reads say, never a constant: a failed read is "not answering". t-d280: running:false is the session daemon not
// started yet (it starts on the first session), core answers: never "stopped".
export function coreState() {
  const ck = coreInfo.cockpit;
  if (!coreInfo.read) return { cls: 'off', word: 'checking', label: 'Checking' };   // the first read has not come back: not a failure yet
  if (!coreInfo.hello || !ck) return { cls: 'bad', word: 'not answering', label: 'Not answering' };
  if (ck.running === false) return { cls: '', word: 'running · sessions idle', label: 'Running · sessions idle' };
  return { cls: '', word: 'running', label: 'Running' };
}
async function loadCore() {
  try { coreInfo.hello = await getJSON('/api/v1/hello'); } catch (e) { coreInfo.hello = null; }
  try { coreInfo.cockpit = await getJSON('/api/cockpit'); } catch (e) { coreInfo.cockpit = null; }
  coreInfo.read = true;
  renderTitle(); renderStatus(); if (mainPage === 'settings') renderCore();
}
// The footer's week is the project on screen's (user, VM walk: "per project"); with none, every project's. The newest ask wins, and a
// failed one (core answers a busy scan with 503) keeps the line it has: it names its project, so it is never shown as another's.
let weekAsk = 0, weekSoon = 0;
// t-e4e8: the project the week line counts and names (the one on screen); its click opens this project's Logbook too
function weekProject() { return isProjectTab(activeTab) ? getProjects().find(p => p.id === activeTab) || null : null; }
async function loadWeek() {
  const ask = ++weekAsk, proj = weekProject();
  let w = null;
  try { w = await getJSON('/api/v1/week' + (proj ? '?project=' + encodeURIComponent(proj.id) : '')); } catch (e) { return; }
  if (ask === weekAsk) weekLine(w, proj && w && w.project === proj.id ? proj.name : '');   // named only when core counted that project
}

// ── which tickets a project lists ────────────────────────────────────────────
const liveFor = pid => {
  const proj = getProjects().find(p => p.id === pid);
  return proj ? sessions.filter(s => _projKey(s.project_root) === _projKey(proj.path)) : [];
};
const createdMs = t => { const ms = Date.parse(t.created); return isNaN(ms) ? 0 : ms; };
// t-73da: the cloud rows the sidebar shows for a project (the one rule): a ticket with a live session here is its live row instead
const shownCloud = pid => { const live = new Set(liveFor(pid).map(s => s.ticket)); return cloudRowsFor(pid).filter(r => !live.has(r.id)); };
const hasTag = (t, tag) => String(t.tags || '').split(',').map(s => s.trim()).includes(tag);
// t-e7b9: an in-progress ticket an agent outside canon holds (the work beat's `working`): shown working, sorted with the live rows
const beat = t => t.status === 'in_progress' && !!t.working;
// A live row's place: its session's start, latest first; 0 (an old daemon, or an agent outside canon) sorts after the known ones.
const startedMs = s => (s && Date.parse(s.started)) || 0;
// t-73da: `cloud` is the project's shown cloud rows (shownCloud). A ticket out on GitHub is a cloud row, outside the five-row cap, and
// never listed or counted again.
export function rowsFor(pid, list, live, seenSet, nowMs, cloud = []) {
  const byTicket = new Map(live.filter(s => /^t-[a-z0-9]{4}$/.test(String(s.ticket || ''))).map(s => [s.ticket, s]));
  const out = new Set(cloud.map(r => r.id));
  list = list.filter(t => !out.has(t.id));
  const newest = (a, b) => createdMs(b) - createdMs(a);
  const liveRows = list.filter(t => byTicket.has(t.id) || beat(t)).sort((a, b) => startedMs(byTicket.get(b.id)) - startedMs(byTicket.get(a.id)) || newest(a, b));
  const doneRows = list.filter(t => t.status === 'closed' && !byTicket.has(t.id) && !seenSet.has(tkey(pid, t.id))
    && nowMs - (Date.parse(t.closed) || 0) < 24 * 3600e3).sort(newest);
  const paused = list.filter(t => t.status === 'in_progress' && !byTicket.has(t.id) && !beat(t)).sort(newest);
  const nowOpen = list.filter(t => t.status === 'open' && hasTag(t, 'now') && !byTicket.has(t.id)).sort(newest);
  // t-e4e8: free slots fill with the project's other open tickets, highest priority first (p0 before p4), newest within a priority
  const prio = t => { const n = Number(t.priority); return Number.isFinite(n) ? n : 9; };
  const fill = list.filter(t => t.status === 'open' && !hasTag(t, 'now') && !byTicket.has(t.id)).sort((a, b) => prio(a) - prio(b) || newest(a, b));
  const shown = [...liveRows, ...doneRows, ...paused, ...nowOpen, ...fill].slice(0, ROWS_PER_PROJECT);
  const ids = new Set(shown.map(t => t.id));
  const left = list.filter(t => (t.status === 'open' || t.status === 'in_progress') && !ids.has(t.id));
  const open = left.filter(t => t.status === 'open').length;
  return { rows: shown.map(t => ({ t, s: byTicket.get(t.id) || null })), more: left.length, moreOpen: open, moreProg: left.length - open, cloud, nLive: Math.min(liveRows.length, ROWS_PER_PROJECT) };
}
// t-73da: a cloud row, as the Agents list's (user 12-09): cockpit-cloud.js's mark and glyph for every provider, and on hover only its
// line of when the provider was last read and the next look, which cockpit-cloud.js's ticker counts each second (empty here: a ticking
// value would redraw the list). No native tooltip; the accessible name carries the title and the state in words.
function cloudRowHTML(pid, r, nowMs, on) {
  const about = (r.title ? r.title + ' · ' : '') + cloudWhat(r) + (r.issue ? ' · issue #' + r.issue : '');
  return `<button type="button" class="dk-th dk-tk dk-cloud st ${cloudClass(r)}${on ? ' on' : ''}" data-pid="${escAttr(pid)}" data-id="${escAttr(r.id)}" data-cloud="${escAttr(pid + '/' + r.id)}" data-provider="${escAttr(r.provider)}" data-state="${escAttr(r.state)}" aria-label="${escAttr(r.id + ': ' + about)}">`
    + `<span class="dk-agi">${cloudMark(r)}</span>${esc(r.id)}<small>${esc(cloudAge(r, nowMs))}</small>`
    + `<span class="dk-st">${cloudGlyphHTML(r)}</span>`
    + `<span class="dk-ctip" role="tooltip" data-cloud-tip></span></button>`;
}
// t-fdab, t-bdba: where the sprint of a ticket with a live session stands: its stage, and the step it waits on the person at. The card's own
// rules (sprintStage, waitingOn) read the ticket's sprint snapshot, at most every 10 s per ticket; the ticket's plan_tier and spec_check
// (served with /api/v1/tickets) stand in for the plan text the shell does not read. stage is null until the first read answers: not known is
// never shown as "no sprint".
const waits = new Map();   // pid/ticket -> { at, step, stage }
const UNREAD = { step: '', stage: null };
function sprintAt(pid, t) {
  const k = tkey(pid, t.id), w = waits.get(k), now = Date.now();
  if (!w || now - w.at >= 10e3) {
    waits.set(k, { ...(w || UNREAD), at: now });
    getJSON(`/api/v1/sprint/${encodeURIComponent(t.id)}?project=${encodeURIComponent(pid)}`).then(d => {
      const opts = { planTier: String(t.plan_tier || ''), specRuns: t.spec_check !== 'off' };   // missing: runs (the rail's rule)
      const step = waitingOn(d.events || [], opts), stage = sprintStage(d.events || [], opts), was = waits.get(k) || UNREAD;
      waits.set(k, { at: now, step, stage });
      if (was.step !== step || was.stage !== stage) renderSidebar();
    }).catch(() => {});   // a failed read keeps the last answer; the next poll asks again
  }
  return w || UNREAD;
}
// t-bdba: a live ticket row's info column: the sprint's stage, else (no open sprint) the open icon; nothing while the
// first sprint read is out. It does not depend on the session's activity, so it holds between turns.
const OPEN_ICON = '<svg class="dk-open" viewBox="0 0 16 16" role="img" aria-label="Session open"><title>Session open</title><rect x="1.8" y="3" width="12.4" height="10" rx="2"/><path d="M4.6 6.4L6.8 8l-2.2 1.6M8.4 10h3"/></svg>';
function stageSlot(t, s, pid) {
  if (!s) return '';
  const stage = sprintAt(pid, t).stage;
  if (stage === null) return '';
  return stage ? `<span class="dk-stage" title="${escAttr('Sprint stage: ' + stage)}">${esc(stage)}</span>` : OPEN_ICON;
}
// the step a done session's sprint waits on the person at, '' for none
const waitsOn = (t, v, pid) => (v.state === 'done' && t ? sprintAt(pid, t).step : '');
function stateSlot(t, s, pid) {   // t is null for a scratch session
  if (s) {
    const v = sessionView(s), step = waitsOn(t, v, pid);
    if (v.state === 'needs-you') return '<b class="dk-need">Needs you</b>';
    if (step) return `<b class="dk-need" data-wait="${escAttr(step)}" title="${escAttr('Waiting on you: ' + WAIT_LABEL[step])}">Needs you</b>`;
    if (v.state === 'working' || v.state === 'running') return '<i class="dk-spin" title="Working"></i>';
    if (v.bgTasks) return `<i class="dk-spin" title="${escAttr('Working \u00b7 ' + taskText(v, 'background '))}"></i>`;   // t-bdba: the agent goes on by itself when it ends
    if (v.state === 'done') return '<i class="dk-done" title="Done \u00b7 waiting for your next prompt"></i>';
    return '';
  }
  if (t.status === 'closed' && !seen.has(tkey(pid, t.id))) return '<i class="dk-okdot" title="Done, not seen yet"></i>';
  if (beat(t)) return `<i class="dk-spin" title="${escAttr(workingTip(t.working))}"></i>`;
  if (t.status === 'in_progress') return '<i class="dk-pause" title="Paused: needs resume"></i>';
  return '';
}
// A row's age is the time alone (user: a word beside it crowded the row): the marker says the state, the tooltip what the age counts. A live row
// has none while working (state_secs is only the time since the last output then) or beside Needs you.
function ageSlot(t, s, nowMs, pid) {   // t is null for a scratch session
  if (!s) {
    const ms = createdMs(t);
    return `<small>${ms ? esc(ageShort(Math.max(0, (nowMs - ms) / 1000))) : ''}</small>`;
  }
  const v = sessionView(s);
  if (v.since === null || !['done', 'idle'].includes(v.state) || waitsOn(t, v, pid)) return '<small></small>';
  const age = ageShort(v.since), tip = v.state === 'idle' && !v.bgTasks ? `Idle for ${age}` : `Last turn ended ${age} ago`;
  return `<small title="${escAttr(tip)}">${esc(age)}</small>`;
}

// ── render: sidebar ──────────────────────────────────────────────────────────
// One fold caret for every foldable row (the Projects header, each project): a chevron in a hit box, turned when folded (.fold)
const LOG_ICON = '<svg class="scr-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 3.5h11a1.5 1.5 0 0 1 1.5 1.5v14a1.5 1.5 0 0 1-1.5 1.5H6z"/><path d="M6 3.5v17M9.5 8h5.5M9.5 11.5h5.5"/></svg>';
const CARET = '<span class="dk-caret" aria-hidden="true"><svg viewBox="0 0 12 12"><path d="M3 4.5l3 3 3-3"/></svg></span>';
// t-65ed: an alert beside a project whose skills or GitHub setup has a proven problem; it names each, and a click opens the page to fix
// t-9c10: the "Settings Remote" glyph (a remote under two signal waves) after the name: Remote Control is on for this project's Claude
// sessions. The waves pulse outward (CSS); the phase comes from the clock, so a sidebar redraw continues the pulse instead of restarting it.
const RC_ICON = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M6.8 7.6h2.4a1 1 0 0 1 1 1v5.2a1 1 0 0 1-1 1H6.8a1 1 0 0 1-1-1V8.6a1 1 0 0 1 1-1zM8 10.4h.01"/><path class="w1" d="M6.2 5.6a2.4 2.4 0 0 1 3.6 0"/><path class="w2" d="M4.3 3.7a5 5 0 0 1 7.4 0"/></svg>';
const RC_PERIOD = 1.8;   // seconds; desktop-shell.css's dk-rc-wave runs on the same period
function remoteIcon(p) {
  if (!remote.get(p.id)) return '';
  // t-94ca: the newest flagged session with a verdict decides; Claude refusing it swaps the pulse for a steady amber warning
  const decided = liveFor(p.id).filter(s => s.remote === 'accepted' || s.remote === 'not-accepted').pop();
  if (decided && decided.remote === 'not-accepted') {
    const t = 'Claude did not accept Remote Control for the last session here (organization policy, plan, version or sign-in)';
    return `<span class="dk-rc warn" role="img" title="${t}" aria-label="${t}">${RC_ICON}</span>`;
  }
  const phase = -((Date.now() / 1000) % RC_PERIOD);
  return `<span class="dk-rc" role="img" style="--rc-phase:${phase.toFixed(2)}s" title="Remote Control is on for Claude sessions in this project" aria-label="Remote Control is on for Claude sessions in this project">${RC_ICON}</span>`;
}
// one GET per project; the sidebar redraws only when an answer differs from what is shown
let remoteGen = 0;
async function loadRemote() {
  const gen = ++remoteGen, now = new Map();
  for (const p of getProjects()) {
    try {
      const r = await fetch('/api/settings?project=' + encodeURIComponent(p.id)), d = r.ok ? await r.json() : null;
      now.set(p.id, !!(d && d.ok !== false && d.values && d.values['claude.remote_control'] && d.values['claude.remote_control'].value === true));
    } catch { now.set(p.id, false); }
  }
  if (gen !== remoteGen) return;   // a later load owns the answer
  const same = now.size === remote.size && [...now].every(([k, v]) => remote.get(k) === v);
  if (same) return;
  remote.clear(); for (const [k, v] of now) remote.set(k, v);
  renderSidebar();
}
function alertIcon(p) {
  const lines = healthIssues(health.get(p.id)); if (!lines.length) return '';
  return `<button type="button" class="dk-alert" data-alert="${escAttr(p.id)}" title="${escAttr(lines.join('\n'))}" aria-label="${escAttr(p.name + ' setup: ' + lines.join('; '))}">\u26a0\ufe0e</button>`;
}
// one project at a time (the doctor runs gh; project-health.js queues it too); the sidebar redraws once per project
async function loadHealth(force, only) {
  for (const p of getProjects()) {
    if (only && p.id !== only) continue;
    try { health.set(p.id, await projectHealth(p.id, force, p)); } catch { /* keep what is shown */ }
    renderSidebar();
  }
}
// t-6a0f: the poll re-reads the project list, and the Projects module reloads (cards, sidebar, health) only when a project came, went, or
// its folder went missing or came back: a folder restored while the app is open clears its alert within one poll
export async function pollProjects() {
  let list; try { list = await getJSON('/api/projects'); } catch (e) { return loadHealth(false); }
  const key = ps => (Array.isArray(ps) ? ps : []).map(p => p.id + (p.missing ? '!' : '')).sort().join('|');
  if (key(list) !== key(getProjects())) return loadProjects();   // its canon-projects event runs loadHealth and loadRemote
  loadRemote();   // a hand edit of .canon/settings.local.json shows within one poll
  return loadHealth(false);
}
// t-138a: a project's row marks the frame its board reports in view (each project's own, not only the one on screen); the clicked row
// stands in until the board has reported
function frameOn(pid, id, clicked) {
  const f = activeFrame(pid);
  return f === 'board' ? !!clicked : f === id;
}
function renderSidebar() {
  const side = $('dk-side'); if (!side) return;
  const projects = getProjects(), now = Date.now();
  const needs = sessions.filter(s => sessionView(s).state === 'needs-you' && sessionView(s).ticket);
  let h = `<button type="button" class="dk-new" id="dk-new" title="Start a quick scratch session in this project">+ New task<kbd class="dk-kh" aria-hidden="true">${esc(prefixLabel())} T</kbd></button>`;
  if (needs.length) {
    h += '<div class="dk-sh" id="dk-needsh">Needs you</div>';
    for (const s of needs) {
      const v = sessionView(s);
      h += `<button type="button" class="dk-th dk-needrow" data-pid="${escAttr(v.pid)}" data-id="${escAttr(v.ticket)}"><span class="dk-dot ask"></span>${esc(v.label || 'Needs you')}<small>${esc(v.ticket)}</small></button>`;
    }
  }
  // t-6a0f: "Projects" opens the Projects page (a card per project, with its alerts); the caret alone folds the list
  h += `<div class="dk-sec2"><div class="dk-sech2${projectsFolded ? ' fold' : ''}"><button type="button" id="dk-projh"${!mainPage && activeTab === 'projects' ? ' class="on" aria-current="page"' : ''} title="Open the Projects page">`
    + '<span class="st-ic"><svg viewBox="0 0 16 16"><path d="M2.5 2.5h4.5v4.5H2.5zM9 2.5h4.5v4.5H9zM2.5 9h4.5v4.5H2.5zM9 9h4.5v4.5H9z"/></svg></span>'
    + `Projects <small>${projects.length}</small></button><button type="button" class="dk-projfold" id="dk-projfold" aria-expanded="${!projectsFolded}" aria-label="${projectsFolded ? 'Show' : 'Hide'} the projects">${CARET}</button></div>`
    + '<button type="button" class="dk-padd" id="dk-padd" title="Add a project" aria-label="Add a project">+</button></div>';
  const cur = mainPage ? '' : activeTab;   // the project on screen (its tab: a board or one of its tickets): its row is marked (user, VM walk, like Orca)
  if (!projects.length) h += '<div class="dk-noproj">No projects yet. Add one with <b>+</b>.</div>';
  if (!projectsFolded) for (const p of projects) {
    const list = tickets.get(p.id) || [];
    const { rows, more, moreOpen, moreProg, cloud, nLive } = rowsFor(p.id, list, liveFor(p.id), seen, now, shownCloud(p.id));
    const f = folded.has(p.id);
    h += `<div class="dk-proj${f ? ' fold' : ''}${p.id === cur ? ' cur' : ''}" data-pid="${escAttr(p.id)}"${p.id === cur ? ' aria-current="true"' : ''}><button type="button" class="dk-pc" data-fold="${escAttr(p.id)}" aria-expanded="${!f}" aria-label="Fold ${escAttr(p.name)}">${CARET}</button>`
      // the description on hover (user: the name stays the folder's; the rail's Project section shows it too), and the ticket count on the
      // row's right, in the column of the Projects header's count caret (user, VM walk)
      + `<button type="button" class="dk-pname dk-pn" data-board="${escAttr(p.id)}" title="${escAttr((p.description ? p.description + '\n' : '') + 'Open the ' + p.name + ' board')}">${esc(p.name)}</button>`
      + remoteIcon(p)
      + alertIcon(p)
      + `<span class="pcnt" title="${list.length} ticket${list.length === 1 ? '' : 's'}">${list.length}</span>`
      + `<kbd class="dk-kh dk-pkh" aria-hidden="true">${esc(prefixLabel())} d</kbd><button type="button" class="dk-pmore" data-pmenu="${escAttr(p.id)}" aria-haspopup="menu" aria-expanded="${pmenu === p.id}" title="${escAttr(p.name)}: board, new task, scratch, terminal, Logbook, settings" aria-label="${escAttr(p.name)} menu">⋯</button>${pmenu === p.id ? projectMenu(p) : ''}</div>`;
    if (f) continue;
    // scratch sessions and Terminals (s-xxxx): no ticket, so rowsFor never lists them. Every running thing is a leaf under its
    // project with its own icon (user, VM walk: two Terminals had no place to be found), as the Cockpit's Agents list shows them
    const scratchRows = [];
    for (const s of liveFor(p.id)) {
      const v = sessionView(s); if (!v.scratch) continue;
      const on = frameOn(p.id, v.scratch, selected && selected.pid === p.id && selected.scratch === v.scratch);
      const html = `<button type="button" class="dk-th dk-tk dk-scr${on ? ' on' : ''}" data-pid="${escAttr(p.id)}" data-scr="${escAttr(v.scratch)}" title="${escAttr(v.scratch + ' · ' + (v.scrTitle || 'Scratch session') + ' · ' + v.label)}">`
        + `<span class="dk-agi" title="${escAttr(v.agent === 'term' ? 'Terminal' : agentName(v.agent) || v.agent)}">${v.agent === 'term' ? scratchIcon('term') : agentMark(v.agent || 'claude')}</span>${v.agent === 'term' ? `<span class="dk-scrw">${esc(v.scrTitle || 'Terminal')}</span>` : `${esc(v.scratch)}<span class="dk-stage">Scratch</span>`}`
        + `${v.agent === 'term' ? OPEN_ICON : ''}${ageSlot(null, s, now, p.id)}<span class="dk-st">${stateSlot(null, s, p.id)}</span>${suSpan(v)}</button>`;
      scratchRows.push({ at: startedMs(s), html });
    }
    const cloudHTML = cloud.map(r => cloudRowHTML(p.id, r, now, frameOn(p.id, r.id, selected && selected.pid === p.id && selected.id === r.id))).join('');
    const ticketRows = rows.map(({ t, s }) => {
      const on = frameOn(p.id, t.id, selected && selected.pid === p.id && selected.id === t.id);
      const agent = (s && s.agent) || t.agent || 'claude';
      const html = `<button type="button" class="dk-th dk-tk${on ? ' on' : ''}" data-pid="${escAttr(p.id)}" data-id="${escAttr(t.id)}" title="${escAttr(t.id + ' · ' + (t.title || '') + ' · ' + t.status)}">`
        + `<span class="dk-agi" title="${escAttr(agentName(agent) || agent)}">${agentMark(agent)}</span>${esc(t.id)}`
        + `${stageSlot(t, s, p.id)}${ageSlot(t, s, now, p.id)}<span class="dk-st">${stateSlot(t, s, p.id)}</span></button>`;
      return { at: startedMs(s), html };
    });
    // t-73da (user 12-09): everything running sits at the top. Ticket sessions, scratch sessions and Terminals are one list, the latest
    // started first (user 12-30); then the cloud rows, then the rest (done, paused, open)
    const running = [...ticketRows.slice(0, nLive), ...scratchRows].sort((a, b) => b.at - a.at);
    h += running.map(r => r.html).join('') + cloudHTML + ticketRows.slice(nLive).map(r => r.html).join('');
    // what the rows leave out, by status (VM walk: "+1 on the board" did not say what it was)
    const moreText = [moreOpen ? `+${moreOpen} open` : '', moreProg ? `+${moreProg} in progress` : ''].filter(Boolean).join(' · ');
    if (more) h += `<button type="button" class="dk-th dk-more" data-board="${escAttr(p.id)}" title="Open the board: ${more} more to do">${moreText}</button>`;
    h += `<button type="button" class="dk-th dk-log" data-log="${escAttr(p.id)}"><span class="dk-agi">${LOG_ICON}</span>Logbook</button>`;   // the last leaf, always (mockup)
  }
  // a redraw (the sidebar polls) keeps the keyboard's place in an open ⋯ menu
  const items = [...side.querySelectorAll('.dk-pmenu button')], at = items.indexOf(document.activeElement);
  setHTML(side.querySelector('.dk-sidelist'), h);
  if (at >= 0) side.querySelectorAll('.dk-pmenu button')[at]?.focus();
}

// The project ⋯ menu (mockup): the board header's buttons, which the desktop hides (board-cockpit.css), and the project's pages
// Terminal beside / below opens a Terminal pane next to what this project shows (the board's own m / M), opening its board first
// when it is not on screen; they replace a plain Terminal item (user: "This is getting long"). The split itself is the keyboard's (v, V).
function projectMenu(p) {
  const it = (act, text) => `<button type="button" role="menuitem" data-pact="${act}" data-pid="${escAttr(p.id)}">${esc(text)}</button>`;
  // t-6a0f: a project whose folder is gone can only be deregistered (nothing else has a folder to act in)
  if (p.missing) return `<div class="dk-pmenu" role="menu" aria-label="${escAttr(p.name)}"><div class="dk-pmhead dk-pn" title="${escAttr(p.path || '')}">${esc(p.name)}</div>${it('dereg', 'Deregister…')}</div>`;
  // the project it acts on, named first (user, VM walk: a right-click left no hint which project the menu was for)
  return `<div class="dk-pmenu" role="menu" aria-label="${escAttr(p.name)}"><div class="dk-pmhead dk-pn" title="${escAttr(p.path || '')}">${esc(p.name)}</div>${it('task', 'New task here')}${it('scratch', 'Scratch here, no ticket')}<hr>`
    + `${it('tbeside', 'Terminal beside')}${it('tbelow', 'Terminal below')}<hr>${it('gh-sync', 'GitHub Sync')}${it('ci', 'Set up CI gate')}<hr>${it('settings', 'Project settings')}${it('dereg', 'Deregister…')}</div>`;
}
function projectAction(act, pid) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  pmenu = ''; renderSidebar();
  if (act === 'task' || act === 'scratch') { showPage('compose'); openCompose({ pid, scratch: act === 'scratch' }); }
  else if (act === 'settings') showSettings(true, 'github', pid);
  else if (act === 'dereg') dereg(pid, proj.name);
  else if (act === 'tbeside' || act === 'tbelow') {
    if (mainPage || activeTab !== pid) openBoard(pid);   // the pane goes beside what the project shows: its board, when it was not on screen
    post(pid, { type: 'open-terminal-request', placement: act === 'tbeside' ? 'beside' : 'below' });
  }
  else { openBoard(pid); post(pid, { type: 'board-action', action: act }); }   // gh-sync, ci: the board's own buttons
}

// ── render: title bar, status bar ────────────────────────────────────────────
function renderTitle() {
  const v = $('dk-ver'); if (v) v.textContent = coreInfo.hello && coreInfo.hello.version ? 'v' + coreInfo.hello.version : '';
  const u = $('dk-unsplit'); if (u) u.hidden = !split;   // the Cockpit's "Close split" lives on its tab strip, which the desktop hides
  renderFrames();
}
// t-6f1d: the frame strip: the Board, then each session tab the project's board has open (cockpit-frames.js; the board reports them).
// Board is always there and has no x; a session tab's x asks the board to close it by its kind (a live session asks first).
// t-73da: the strip's project: the draft's own on the New task page, else the project on screen
function stripProject() { return (mainPage === 'compose' && draftPid()) || frameProject(); }
function frameProject() { return isProjectTab(activeTab) ? activeTab : selected ? selected.pid : (getProjects().find(p => !p.missing) || {}).id || ''; }   // the project on screen: a prefix-key tab switch leaves `selected` on the old project
function renderFrames() {
  const box = $('dk-frames'); if (!box) return;
  const pid = stripProject();
  const proj = getProjects().find(p => p.id === pid), name = $('dk-stripname');
  name.hidden = box.hidden = (!!mainPage && mainPage !== 'compose') || !proj;
  if (box.hidden) return;
  name.title = proj.path || ''; setHTML(name, `${FOLDER_ICON}<b>${esc(proj.name)}</b>`);   // outside the strip, so scrolling the tabs never hides it
  // t-af32: one folder tab per frame (the web Cockpit's .tab look): the label and, for a session, its x live inside it
  const cur = mainPage === 'compose' ? 'compose' : activeFrame(pid), tab = (id, label, title, x, icon = '') => `<span class="dk-ft${cur === id ? ' on' : ''}"><button type="button" role="tab" class="dk-fl" data-frame="${escAttr(id)}" aria-selected="${cur === id}"${title ? ` title="${escAttr(title)}"` : ''}>${icon}${esc(label)}</button>${x ? `<button type="button" class="dk-fx" data-fclose="${escAttr(id)}" aria-label="Close ${escAttr(id)}" title="Close ${escAttr(id)}">×</button>` : ''}</span>`;
  setHTML(box, tab('board', 'Board', '', false) + frames(pid).map(id => {
    const row = sessions.map(sessionView).find(v => v.pid === pid && (v.ticket === id || v.scratch === id));
    const icon = SCRATCH_ID_RE.test(id) ? scratchIcon(row && row.agent === 'term' ? 'term' : '') : '';   // the plain pencil, or the Terminal's own icon
    return tab(id, id, row && row.label ? row.label : '', true, icon);
  }).join('') + (draftPid() === pid ? tab('compose', 'New task', 'Your unsent New task draft', true) : ''));   // t-73da: the shell's own tab, in its project's strip
}
// t-73da: the New task tab's x ends the draft; words in it are asked about first (canon's dialog, Cancel keeps them)
async function closeDraft() {
  const body = draftSaved() ? 'The ticket you saved stays on the board; only this page closes.' : 'Its text is not saved anywhere.';
  if (draftHasText() && !await cockpitConfirm({ title: 'Discard this New task draft?', body, okLabel: 'Discard', danger: true, focusCancel: true })) return;
  discardDraft();
  if (mainPage === 'compose') goBack();
}
function openFrame(pid, id) { if (id === 'compose') { showPage('compose'); openCompose({ pid }); } else if (id === 'board') openBoard(pid); else if (/^t-/.test(id)) openTicket(pid, id); else openScratchRow(pid, id); }
// Ctrl+. n / b / f / l: between the strip's tabs, wrapping: f the Board (always the first, user 12-09), l the last, the New task tab
// included (t-73da); the Board alone is nothing to move to (t-af32)
function stepFrame(k) {
  const pid = stripProject();
  if (!pid || !getProjects().some(p => p.id === pid)) return;
  const ids = ['board', ...frames(pid), ...(draftPid() === pid ? ['compose'] : [])];
  if (ids.length < 2) return;
  const at = Math.max(0, ids.indexOf(mainPage === 'compose' ? 'compose' : activeFrame(pid)));
  if (k === 'f') openFrame(pid, 'board');
  else if (k === 'l') openFrame(pid, ids[ids.length - 1]);
  else openFrame(pid, ids[(at + (k === 'n' ? 1 : -1) + ids.length) % ids.length]);
}
function renderStatus() {
  const box = $('dk-sbar-agents'); if (!box) return;
  const counts = new Map();
  for (const s of sessions) { const a = String(s.agent || ''); if (a === 'claude' || a === 'copilot') counts.set(a, (counts.get(a) || 0) + 1); }
  // t-73da: the cloud rows the sidebar shows, every project, counted per provider (GitHub today)
  const cloudN = new Map();
  for (const p of getProjects()) for (const r of shownCloud(p.id)) cloudN.set(r.provider, (cloudN.get(r.provider) || 0) + 1);
  setHTML(box, [...counts].map(([a, n]) =>
    `<button type="button" class="dk-meter2 dk-ag" data-sbag="${escAttr(a)}" title="${escAttr((a === 'claude' ? 'Claude Code' : 'Copilot CLI') + ' sessions canon is running now. Open the sessions list')}"><span class="ag">${esc(agentName(a))}</span><span class="dk-sdot"></span><b>${n}</b> running</button>`).join('')
    + [...cloudN].map(([key, n]) => { const name = providerOf({ provider: key }).name;
      return `<button type="button" class="dk-meter2 dk-ag dk-cloudc" data-cloudp="${escAttr(key)}" title="${escAttr('Tickets out on ' + name + ' (cloud sessions). Show them in the sidebar')}"><span class="ag">${esc(name)}</span><span class="dk-sdot"></span><b>${n}</b></button>`; }).join(''));   // the dot as the agent counts' (user 12-09)
  const core = $('dk-core'); if (core) { const c = coreState(); core.innerHTML = `<span class="dk-sdot ${c.cls}"></span>core ${c.word}`; }
}
function weekLine(w, name) {
  const el = $('dk-week'); if (!el) return;
  if (!w || typeof w.closed !== 'number') { el.hidden = true; return; }
  el.hidden = false;
  const pct = w.evaluated > 0 ? Math.round(100 * w.first_pass / w.evaluated) : null;
  el.title = `From the activity log, ${name ? name + ' (its worktrees too)' : 'all projects'}, last 7 days: tickets closed, and how many passed the binding evaluator on its first verdict`;
  el.innerHTML = `This week${name ? ' ' + esc(name) : ''}: <b>${w.closed}</b> closed` + (pct === null ? '' : ` · <b>${pct}%</b> verified first try`);
}

export function diagnostics() {
  const hello = coreInfo.hello || {}, ck = coreInfo.cockpit || {};
  const lines = ['canon desktop diagnostics', 'Desktop app: ' + (hello.version || '—') + ' (build ' + (appVersion() || '—') + ')', 'Core: canon-go ' + (hello.version || '—') + ' (' + (hello.commit || '—') + ')',
    'Address: ' + location.host, 'Uptime: ' + fmtUptime(ck.shell_uptime_secs), 'Daemon: ' + (ck.running ? 'running' : 'not started'), 'Sessions:'];
  for (const s of sessions) { const v = sessionView(s); lines.push('  ' + (v.ticket || v.scratch || '?') + ' · ' + (v.projName || v.name) + ' · ' + (v.label || '') + ' · ' + (v.agent || '')); }
  if (!sessions.length) lines.push('  none');
  return lines.join('\n');
}

// ── modes and navigation ─────────────────────────────────────────────────────
const post = (pid, msg) => postToBoard(pid, Object.assign({ source: 'canon-cockpit-shell' }, msg));
// A page over the board remembers what it was opened from, and the title bar's crumb goes back to it (user, VM walk: Settings
// opened from New task lost the task page). Hidden, a page keeps its DOM, so the composer's text is still there on the way back.
const PAGE_LABEL = { settings: 'Settings', add: 'Add a project', compose: 'New task' };
let backTo = null;
function showPage(name) {
  backTo = name && name !== mainPage ? mainPage : name ? backTo : null;
  mainPage = name;
  renderCrumb(); renderSidebar(); renderTitle();
  for (const n of ['settings', 'add', 'compose']) document.documentElement.classList.toggle('dk-' + n + '-on', n === name);
  $('dk-gear')?.classList.toggle('on', name === 'settings');
}
function goBack() { const to = backTo; mainPage = null; showPage(to); }
function renderCrumb() {
  const c = $('dk-crumb'); if (!c) return;
  c.hidden = !mainPage || mainPage === 'compose';   // t-73da: the New task page is a tab in the strip, which says where you are
  // t-6a0f: with no project board open, going back shows the Projects page, and the crumb says so
  const home = isProjectTab(activeTab) ? 'Board' : 'Projects';
  setHTML(c, mainPage && !c.hidden ? `<button type="button" id="dk-back" title="Back to ${escAttr(backTo ? PAGE_LABEL[backTo] : home === 'Board' ? 'the board' : 'the Projects page')}">${esc(backTo ? PAGE_LABEL[backTo] : home)}</button><span aria-hidden="true">›</span><b>${esc(PAGE_LABEL[mainPage])}</b>` : '');
}
function showSettings(on, to, pid) {
  if (!on) { if (mainPage === 'settings') goBack(); return; }
  showPage('settings'); openSettings(to, pid); loadCore();
}
// "Add a project" (mockup): today's Add Project dialog behind Choose folder…; Recent repos, Clone from GitHub and the drop zone are not built,
// so there is no source switch yet (t-6a0f: a one-option switch read as a second Choose folder… button)
function showAddProject() {
  showPage('add');
  setHTML($('dk-addproj'), `<div class="ap-head"><h2>Add a project</h2></div>
    <div class="ap-card"><h3>1 · Where is it?</h3>
      <div class="ap-pick"><button type="button" class="dk-b" id="dk-choose">Choose folder…</button><span class="ap-note">Opens canon's folder browser. canon registers the folder; your files are not changed.</span></div></div>
    <p class="ap-also">Also: <code>canon</code> in a terminal in the project folder. Both write the same project list in core, so the app, the Cockpit and the CLI see the same projects.</p>`);
}
function openTicket(pid, id) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  if (mainPage) showPage(null);
  selected = { pid, id };
  seen.add(tkey(pid, id)); save(SEEN_KEY, [...seen]);
  openSessionInTab({ proot: proj.path, ticket: id });
  renderSidebar(); renderTitle();
}
// t-73da: a cloud row, as the web Cockpit's Cloud row: the project's Board with the ticket's card pulsed (its To Claude Cloud, Issue,
// take back). A ticket tab would only say the ticket is out on GitHub (user, Mac app 12-09).
function openCloudTicket(pid, id) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  openBoard(pid);
  selected = { pid, id };   // the clicked row stays marked while the Board is in view
  showCloudTicket(pid, id);
  renderSidebar();
}
function openScratchRow(pid, id) {   // a running scratch session: its own session page, as the Agents row reopens it
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  if (mainPage) showPage(null);
  selected = { pid, scratch: id };
  openSessionInTab({ proot: proj.path, scratch: id });
  renderSidebar(); renderTitle();
}
function openBoard(pid, nudge) {
  const proj = getProjects().find(p => p.id === pid); if (!proj) return;
  if (mainPage) showPage(null);
  selected = null;   // the board alone: no ticket on screen
  openProject(proj.id, proj.name, nudge ? { nudge: true } : { quiet: true });   // t-6a0f: a new project or a card's › offers Register sprint
  post(pid, { type: 'show-board' });
  renderSidebar(); renderTitle();
}
function showProjects() { if (mainPage) showPage(null); selected = null; activateTab('projects'); renderSidebar(); renderTitle(); }   // t-6a0f
function selectedProject() {
  const ps = getProjects().filter(p => !p.missing);   // t-6a0f: never a project whose folder is gone
  // the selected row's project, else the project on screen (user 12-08, t-d798: on B's board "This week B" and + New task are B's), else the first
  return (selected && ps.find(p => p.id === selected.pid)) || (isProjectTab(activeTab) && ps.find(p => p.id === activeTab)) || ps[0] || null;
}

// ── build the frame once ─────────────────────────────────────────────────────
function build() {
  const html = document.documentElement;
  html.classList.add('desktop');
  const app = document.querySelector('.app');
  const tb = document.createElement('header');
  tb.className = 'dk-tb';
  tb.innerHTML = '<div class="dk-brand">'
    + '<span class="dk-name"><span class="dk-app">canon</span><span class="dk-ver" id="dk-ver"></span></span>'
    + '<button type="button" class="dk-coll" id="dk-coll" aria-label="Collapse sidebar" title="Collapse sidebar">‹</button></div>'
    + '<span class="dk-stripname" id="dk-stripname" hidden></span>'
    + '<nav class="dk-frames" id="dk-frames" role="tablist" aria-label="Frames" hidden></nav>'
    + '<nav class="dk-crumb" id="dk-crumb" aria-label="Where you are" hidden></nav>'
    + '<button type="button" class="dk-b dk-unsplit" id="dk-unsplit" hidden title="Show one project again">× Close split</button>';
  const logo = document.querySelector('.side .brand .logo');   // the Cockpit's logo, moved (user, VM walk: as the Cockpit's, saying canon)
  if (logo) tb.querySelector('.dk-brand').prepend(logo);
  const side = document.createElement('nav');
  side.className = 'dk-side'; side.id = 'dk-side'; side.setAttribute('aria-label', 'Projects and tasks');
  side.innerHTML = '<div class="dk-sidelist"></div><div class="dk-sfoot"><div class="dk-fbtns" id="dk-fbtns">'
    + '<button type="button" id="dk-gear" aria-label="Settings" title="Settings (Cmd+, or Ctrl+,)"><svg class="dk-cog" viewBox="0 0 16 16"><circle cx="8" cy="8" r="5.6" stroke-width="2.4" stroke-dasharray="2.2 2.2"/><circle cx="8" cy="8" r="4"/><circle cx="8" cy="8" r="1.6"/></svg></button>'
    + '</div></div>';
  const sbar = document.createElement('footer');
  sbar.className = 'dk-sbar'; sbar.setAttribute('role', 'status'); sbar.setAttribute('aria-label', 'Agent usage and core status');
  sbar.innerHTML = '<span class="dk-sbar-agents" id="dk-sbar-agents"></span><span class="dk-wkc"><button type="button" class="dk-wk" id="dk-week" hidden></button></span><span class="core" id="dk-core"></span>';
  const settings = document.createElement('section');
  settings.className = 'dk-settings'; settings.id = 'dk-settings';
  const addproj = document.createElement('section');
  addproj.className = 'dk-addproj'; addproj.id = 'dk-addproj';
  const compose = document.createElement('section');
  compose.className = 'dk-compose'; compose.id = 'dk-compose';
  document.querySelector('.below').prepend(side);   // in the shell's grid, in place of its sidebar (hidden by desktop-shell.css)
  const grip = $('side-resize'); if (grip) document.querySelector('.below').append(grip);   // the shell's own divider: its handlers and stored width come along
  app.prepend(tb); app.append(sbar);
  document.querySelector('.main').append(settings, addproj, compose);
  initCompose(compose, {
    openTicket: (pid, id) => { loadTickets().then(() => openTicket(pid, id)); },
    refresh: () => loadTickets(),
    startScratch: (pid, text, sid) => { showPage(null); startScratch(pid, text, sid); }, newScratchId,
    selectedPid: () => (selectedProject() || {}).id || '', openTiers: () => showSettings(true, 'tiers'), note: msg => toast(msg),
  });
  initSettings(settings, {
    core: () => ({ hello: coreInfo.hello || {}, cockpit: coreInfo.cockpit || {}, sessions, windows: onWindows(), state: coreState() }),
    setHTML, addProject: showAddProject,
    openSession: v => {
      const proj = getProjects().find(p => _projKey(p.path) === _projKey(v.proot)); if (!proj) { toast('Project not registered: ' + v.proot); return; }
      if (v.ticket) openTicket(proj.id, v.ticket); else if (v.scratch) openScratchRow(proj.id, v.scratch);
    },
  });
  // the shell's footer buttons move into the icon grid: Theme ◐, Keyboard, Help (the shell modules find them by id)
  const grid = $('dk-fbtns');
  const theme = $('theme-btn'), keys = $('keys-btn'), help = $('help-btn'), pop = $('theme-pop');
  if (theme) { theme.textContent = '◐'; theme.title = 'Theme: mode and colours'; theme.setAttribute('aria-label', 'Theme'); grid.append(theme); }
  if (pop) document.querySelector('.below').append(pop);   // not inside the sidebar: its overflow:auto clipped the 300 px popover
  if (keys) grid.append(keys);
  if (help) { help.textContent = '?'; help.title = 'Help'; help.setAttribute('aria-label', 'Help'); grid.append(help); }
}
function wire() {
  // t-af32: the shared key sheet says f / l and n / b move between project tabs; in this window they move between the project's frames
  for (const tr of document.querySelectorAll('#keys-sheet .keys-table tr')) {
    const k = tr.cells[0] && tr.cells[0].textContent.replace(/\s/g, '');
    if (k === 'f/l') tr.cells[1].textContent = 'First / last tab of this project'; else if (k === 'n/b') tr.cells[1].textContent = 'Next / previous tab of this project';
    else if (k === 't') {   // t-df0a: a Terminal tab; the project menu gets its own row beside it
      tr.cells[1].textContent = 'Terminal tab in this project';
      const d = tr.cloneNode(true); d.cells[0].innerHTML = '<kbd>d</kbd>'; d.cells[1].textContent = 'Open the ⋯ menu of this project'; tr.after(d);
    }
  }
  document.addEventListener('click', ev => {
    const t = ev.target.closest('button'); if (!t) return;
    if (t.id === 'dk-new') { showPage('compose'); openCompose(); return; }
    if (t.id === 'dk-back') { goBack(); return; }
    if (t.id === 'dk-unsplit') { closeSplit(); renderTitle(); return; }
    if (t.id === 'dk-gear') { showSettings(mainPage !== 'settings'); return; }
    if (t.id === 'dk-padd') { showAddProject(); return; }
    if (t.id === 'dk-choose') { openAdd(); return; }
    if (t.id === 'dk-stop') { Promise.resolve(stopDaemon()).then(() => setTimeout(loadCore, 800)); return; }
    if (t.id === 'dk-coll') {
      const c = document.documentElement.classList.toggle('dk-side-off');   // its own name: .dk-coll is the button's class, and its 22 px box once sized <html> itself
      t.textContent = c ? '›' : '‹'; t.title = c ? 'Expand sidebar' : 'Collapse sidebar'; t.setAttribute('aria-label', t.title); return;
    }
    if (t.id === 'dk-projfold') { projectsFolded = !projectsFolded; renderSidebar(); return; }
    if (t.id === 'dk-projh') { showProjects(); return; }
    if (t.id === 'dk-restart') { Promise.resolve(restartDaemon()).then(() => setTimeout(loadCore, 800)); return; }
    if (t.id === 'dk-diag') {
      const show = label => { t.textContent = label; setTimeout(() => { t.textContent = 'Copy diagnostics'; }, 1500); };
      const copy = navigator.clipboard ? navigator.clipboard.writeText(diagnostics()) : Promise.reject();
      copy.then(() => show('Copied'), () => show('Copy failed'));   // a failed copy says so, not a dead click
      return;
    }
    if (t.id === 'dk-week') { const p = weekProject() || getProjects().find(x => !x.missing); if (p) openLogbookFor(p.id); return; }   // t-df0a: no project on screen: the first one, never a stale selected row
    if (t.dataset.frame || t.dataset.fclose) {   // t-6f1d: the frame strip
      const pid = stripProject(), id = t.dataset.frame || t.dataset.fclose; if (!pid) return;
      if (t.dataset.fclose === 'compose') { closeDraft(); return; }
      if (t.dataset.fclose) { closing = { pid, id }; post(pid, { type: 'close-tab', id }); return; }   // t-01e9: the board closes it by its kind (a live session asks first); canon-frames tells us if it went
      openFrame(pid, id);
      return;
    }
    if (t.dataset.fold) { const id = t.dataset.fold; folded.has(id) ? folded.delete(id) : folded.add(id); save(FOLD_KEY, [...folded]); renderSidebar(); return; }
    if (t.dataset.alert) {   // the first problem picks the page that fixes it (t-6a0f: a missing folder can only be deregistered)
      const pid = t.dataset.alert, h = health.get(pid), proj = getProjects().find(p => p.id === pid);
      if (h && h.missing) { if (proj) dereg(pid, proj.name); return; }
      showSettings(true, h && (h.skills.state === 'bad' || h.skills.state === 'none') ? 'skills' : 'github', pid); return;
    }
    if (t.dataset.board) { openBoard(t.dataset.board); return; }
    if (t.dataset.log) { openLogbookFor(t.dataset.log); return; }
    if (t.dataset.sbag) { showSettings(true, 'core'); return; }
    if (t.dataset.cloudp) {   // t-73da: that provider's first cloud row; a folded list or project opens first, so focus can land
      const key = t.dataset.cloudp, mine = r => r.provider === key;
      if (document.documentElement.classList.contains('dk-side-off')) $('dk-coll')?.click();
      const pid = getProjects().find(p => shownCloud(p.id).some(mine))?.id;
      if (projectsFolded || (pid && folded.has(pid))) { projectsFolded = false; if (pid) { folded.delete(pid); save(FOLD_KEY, [...folded]); } renderSidebar(); }
      document.querySelector(`.dk-side .dk-cloud[data-provider="${CSS.escape(key)}"]`)?.focus(); return;
    }
    if (t.dataset.pmenu) { pmenu = pmenu === t.dataset.pmenu ? '' : t.dataset.pmenu; renderSidebar(); return; }
    if (t.dataset.pact) { projectAction(t.dataset.pact, t.dataset.pid); return; }
    if (t.dataset.pid && t.dataset.scr) { openScratchRow(t.dataset.pid, t.dataset.scr); return; }
    if (t.dataset.cloud && t.dataset.pid && t.dataset.id) { openCloudTicket(t.dataset.pid, t.dataset.id); return; }
    if (t.dataset.pid && t.dataset.id) { openTicket(t.dataset.pid, t.dataset.id); return; }
  });
  const frameMenu = (b, x, y) => {   // t-df0a: canon's own menu for a strip tab (Open beside / below wait for frame splits, t-be10)
    const pid = stripProject(), id = b.dataset.frame; if (!pid) return;
    if (id === 'compose') { openMenu([{ label: 'Open', fn: () => openFrame(pid, id) }, { label: 'Discard', fn: closeDraft }], x, y); return; }   // t-73da
    const items = [{ label: 'Open', fn: () => openFrame(pid, id) }, { label: 'Copy id', fn: () => navigator.clipboard && navigator.clipboard.writeText(id).then(() => toast('Copied ' + id)).catch(() => toast('Could not copy ' + id)) }];
    if (id !== 'board') items.splice(1, 0, { label: 'Close', fn: () => { closing = { pid, id }; post(pid, { type: 'close-tab', id }); } });
    openMenu(items, x, y);
  };
  document.addEventListener('contextmenu', ev => {
    const b = ev.target.closest('.dk-frames [data-frame]'); if (!b) return;
    ev.preventDefault(); frameMenu(b, ev.clientX, ev.clientY);
  });
  document.addEventListener('keydown', ev => {   // Shift+F10 or the menu key on a focused strip tab
    if (!(ev.key === 'ContextMenu' || (ev.key === 'F10' && ev.shiftKey))) return;
    const b = ev.target.closest && ev.target.closest('.dk-frames [data-frame]'); if (!b) return;
    ev.preventDefault(); const r = b.getBoundingClientRect(); frameMenu(b, r.left, r.bottom + 4);
  });
  document.addEventListener('contextmenu', ev => {   // a project row: its ⋯ menu, as a click on ⋯ opens it (user, VM walk)
    const pr = ev.target.closest('.dk-side .dk-proj'); if (!pr) return;
    ev.preventDefault(); pmenu = pr.dataset.pid; renderSidebar();
  });
  document.addEventListener('contextmenu', ev => {   // a running leaf (ticket, scratch, Terminal): the Cockpit's session menu (Open, Save & End, Kill)
    const b = ev.target.closest('.dk-side .dk-tk'); if (!b) return;
    const key = b.dataset.scr || b.dataset.id;
    const s = liveFor(b.dataset.pid).find(x => String(x.ticket || '') === key); if (!s) return;
    ev.preventDefault(); openSessionMenu(sessionView(s), ev.clientX, ev.clientY);
  });
  document.addEventListener('click', ev => {   // a click outside the open ⋯ menu closes it
    if (pmenu && !ev.target.closest('.dk-pmenu, [data-pmenu]')) { pmenu = ''; renderSidebar(); }
  });
  document.addEventListener('keydown', ev => {
    if (pmenu && (ev.key === 'ArrowDown' || ev.key === 'ArrowUp')) {   // the open ⋯ menu's items: up / down, wrapping; Enter activates the focused one
      ev.preventDefault();
      const bs = [...document.querySelectorAll('.dk-pmenu button')]; if (!bs.length) return;
      const i = bs.indexOf(document.activeElement);
      bs[i < 0 ? (ev.key === 'ArrowDown' ? 0 : bs.length - 1) : (i + (ev.key === 'ArrowDown' ? 1 : -1) + bs.length) % bs.length].focus();
    }
    if (ev.key === 'Escape' && pmenu) { const was = pmenu; pmenu = ''; renderSidebar(); $(`dk-side`)?.querySelector(`[data-pmenu="${CSS.escape(was)}"]`)?.focus(); }
    if (ev.key === ',' && (ev.metaKey || ev.ctrlKey) && !ev.altKey) { ev.preventDefault(); showSettings(true); }
    // the app's webview binds no reload key, so a stuck layout could only be left by quitting the app
    if (ev.key === 'F5' || (/^r$/i.test(ev.key) && (ev.metaKey || ev.ctrlKey) && !ev.altKey && !ev.shiftKey)) { ev.preventDefault(); location.reload(); }
  });
  document.addEventListener('canon-sessions', ev => {
    sessions = (ev.detail && ev.detail.rows) || [];
    renderSidebar(); renderStatus(); renderFrames(); if (mainPage === 'settings') renderCore();
  });
  // the project marked in the sidebar and Close split follow the tab and split state at once; a page over the boards (Settings, New
  // task, Add a project) closes only when the tab really changes (a prefix key), as renderTabs also runs on every sessions poll
  let shownTab = activeTab;
  document.addEventListener('canon-tabs', () => {
    if (activeTab !== shownTab) { shownTab = activeTab; if (mainPage) showPage(null); clearTimeout(weekSoon); weekSoon = setTimeout(loadWeek, 300); }   // a run of tab keys asks once
    renderSidebar(); renderTitle();
  });
  // The Cockpit's prefix keys that land on what this window hides: a opens Settings › Core process (its Admin), p the sidebar's
  // project list (its Projects grid), T New task
  document.addEventListener('canon-prefix-key', ev => {
    const k = ev.detail && ev.detail.key;
    if (k === 'a') { ev.preventDefault(); showSettings(true, 'core'); }
    else if (k === 'p') {   // a folded sidebar opens first: focus cannot land in a list that is not shown
      ev.preventDefault(); if (mainPage) showPage(null);
      if (document.documentElement.classList.contains('dk-side-off')) $('dk-coll')?.click();
      (document.querySelector('.dk-proj.cur .dk-pname') || document.querySelector('.dk-pname'))?.focus();
    }
    else if (k === 'T') { ev.preventDefault(); showPage('compose'); openCompose(); }
    else if (k === 't') {   // t-df0a: a Terminal tab in the project on screen (the web window's t is the session menu, which the Close dialog takes over)
      const pid = frameProject(); if (!pid) return;
      ev.preventDefault(); if (mainPage) showPage(null); else if (activeTab !== pid) openBoard(pid);
      post(pid, { type: 'open-terminal-request', placement: '' });
    }
    else if (k === 'd') {   // t-df0a: the ⋯ menu of the project on screen; a folded sidebar opens first, as p does
      const pid = frameProject(); if (!pid) return;
      ev.preventDefault(); if (mainPage) showPage(null);
      if (document.documentElement.classList.contains('dk-side-off')) $('dk-coll')?.click();
      pmenu = pid; renderSidebar(); document.querySelector('.dk-pmenu button')?.focus();
    }
    else if (k === 'x' && (mainPage || activeFrame(frameProject()) === 'board')) ev.preventDefault();   // t-01e9: the Board and the pages are never closed here: nothing to close
    else if (/^[nbfl]$/.test(k)) { ev.preventDefault(); if (mainPage && mainPage !== 'compose') showPage(null); else stepFrame(k); }   // t-af32: frames of this project; over a page, back to the board (t-73da: New task is a tab)
    else if (/^[1-9]$/.test(k)) {   // a tab key leaves Settings for the board, even the tab already behind it (user, VM walk)
      if (mainPage) showPage(null);
      const t = openTabs[+k - 1];   // t-e4e8: the web code switches to that project after this handler; a project tab shows its Board, not its last open tab
      if (t) setTimeout(() => openBoard(t.id), 0);
    }
  });
  document.addEventListener('canon-frames', () => {
    if (closing && !frames(closing.pid).includes(closing.id)) {   // t-01e9: the frame the strip x asked to close is gone: its sidebar row is no longer the selected one
      if (selected && selected.pid === closing.pid && (selected.id === closing.id || selected.scratch === closing.id)) selected = null;
      closing = null;
    }
    if (selected) {   // t-e4e8: the selected row follows the frame the board reports in view (a row clicked stands in until the first report names it)
      const own = selected.id || selected.scratch, f = activeFrame(selected.pid);
      if (f === own) selected.seen = true;
      else if (selected.seen) selected = f === 'board' ? null : /^t-/.test(f) ? { pid: selected.pid, id: f, seen: true } : { pid: selected.pid, scratch: f, seen: true };
    }
    renderSidebar(); renderFrames();
  });   // t-138a: a board reported its frame in view; t-6f1d: and its open tabs
  document.addEventListener('canon-remote-control', () => loadRemote());   // t-9c10: the Config page saved or read it
  document.addEventListener('canon-projects', () => { loadTickets(); loadHealth(false); loadRemote(); projectsChanged(); cloudTabsChanged(); });   // t-73da: a new project's cloud rows now
  document.addEventListener('canon-cloud', () => { renderSidebar(); renderStatus(); });
  document.addEventListener('canon-compose', renderFrames);   // t-73da: a draft started or ended: the strip's New task tab
  document.addEventListener('canon-open-settings', ev => showSettings(true, ev.detail.page, ev.detail.pid));
  // t-6a0f: the Projects page's card and + Add Project, and a project just added, open the app's own pages
  document.addEventListener('canon-desktop-open', ev => { const d = ev.detail || {}; if (d.page === 'add') showAddProject(); else if (d.page === 'board' && d.pid) openBoard(d.pid, d.nudge); });
  document.addEventListener('canon-project-health', ev => { loadHealth(false, ev.detail && ev.detail.pid); if (ev.detail && ev.detail.pid) postToBoard(ev.detail.pid, { source: 'canon-cockpit-shell', type: 'project-health' }); });   // t-65ed: Refresh skills, Register, Check again
}

// The webview's own menu (Back, Refresh, Save as, Print, Inspect): kept only where it edits text, as in a board (board-core.js keepEditMenu)
function keepEditMenu(e) {
  const t = e.target, sel = String(getSelection() || '');
  if (e.defaultPrevented || (t.closest && t.closest('input, textarea, [contenteditable=""], [contenteditable="true"]'))) return;
  if (sel && !(t.closest && t.closest('.dk-tb, .dk-side, .dk-sbar'))) return;   // t-df0a: macOS selects the word under a right-click, so a selection no longer keeps the native menu on the window's own chrome
  e.preventDefault();
}
export function initDesktop() {
  if (!IS_DESKTOP) return;
  addEventListener('contextmenu', keepEditMenu);   // on window: after the document's own menus (a leaf's), which win
  seen = new Set(load(SEEN_KEY, [])); folded = new Set(load(FOLD_KEY, []));
  build(); wire();
  renderTitle(); renderStatus(); renderSidebar();
  loadCore(); loadTickets(); loadWeek(); loadHealth(false);
  setInterval(loadTickets, 30000);
  setInterval(loadWeek, 300000);
  setInterval(loadCore, 60000);
  setInterval(pollProjects, 60000);
}
