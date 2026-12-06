// t-4bbd: the desktop window's "+ New task" composer (mockup tab 22, Quick Flow): Ticket | Scratch, the project chip, one text box.
// Ticket: Details (type, priority, tags; type inferred from the text until picked), Pipeline (the New Ticket dialog's close options),
// Models (Admin's preset, shown, not picked here), Save ticket and Start (the same POST /api/tickets as the board's New Ticket;
// Start then opens the ticket's page, where the agent is picked and the sprint runs, as the mockup's Start says).
// Scratch: today's scratch session. Only desktop-shell.js calls this, and only on /desktop.
import { esc, escAttr } from './cockpit-core.js';
import { getProjects } from './cockpit-projects.js';
import { presetMatches } from './cockpit-admin.js';
import { TICKET_TYPES, detectTicketType, LITE_LABEL, LITE_TIP, MANUAL_LABEL, MANUAL_TIP, FULL_LABEL, FULL_TIP } from './ticket-kinds.js';

const PLACEHOLDER = 'Describe the task in a line, or fill in:\n## Problem: what is wrong or missing, and for whom?\n## Outcome: what is true when this is done?\n'
  + '## Constraints: limits the solution must respect\n## Open questions: anything to decide before planning\nA pasted list becomes the criteria. Start runs it; Save ticket files it for later.';
const SCRATCH_PLACEHOLDER = 'Ask or try anything. No ticket and no gates; promote it to a ticket when it turns into work.';
// The close options a ticket can carry at create time (the board's New Ticket flags: demo, manual, full_check, ci)
const PIPES = [
  { id: 'default', label: "Project's pipeline", tip: 'No option: the close runs the project pipeline (Settings › Project › Pipeline).' },
  { id: 'demo', label: LITE_LABEL + ' close', tip: LITE_TIP },
  { id: 'manual', label: MANUAL_LABEL, tip: MANUAL_TIP },
  { id: 'full_check', label: FULL_LABEL, tip: FULL_TIP },
  { id: 'ci', label: 'CI', tip: 'CI-eligible: headless grading can run against this ticket.' },
];
const TAGS_MAX = 8;
const label = t => t.charAt(0).toUpperCase() + t.slice(1);

let ctx = null;       // from desktop-shell.js: {openTicket(pid, id), startScratch(pid), refresh(), selectedPid(), openTiers()}
let st = null;        // the composer's state while it is open

function fresh(pid) { return { pid, scratch: false, text: '', type: null, pri: 2, tags: [], pipe: 'default', det: true, menu: '', tagOpen: false, err: '', saved: null, busy: false }; }
const box = () => document.getElementById('dk-compose');
const project = () => getProjects().find(p => p.id === st.pid) || null;
const titleOf = text => (text.split('\n').find(l => l.trim()) || '').replace(/^#+\s*/, '').trim();
const bodyOf = text => { const lines = text.split('\n'), i = lines.findIndex(l => l.trim()); return i < 0 ? '' : lines.slice(i + 1).join('\n').trim(); };
const typeNow = () => st.type || detectTicketType(titleOf(st.text)).type;

// Admin's preset by Admin's own rule: the first preset whose picks the saved defaults hold, else Custom
async function presetName() {
  try {
    const [t, o] = await Promise.all(['/api/admin/model-tiers', '/api/admin/model-tiers/options'].map(u => fetch(u).then(r => (r.ok ? r.json() : null))));
    if (!t || !o) return '';
    const agents = (o.agents || []).map(a => a.id), hit = (o.presets || []).find(p => presetMatches(p, t.defaults || {}, agents));
    return hit ? hit.name : 'Custom';
  } catch (e) { return ''; }
}
let preset = '';

function render() {
  const el = box(); if (!el || !st) return;
  const p = project(), name = p ? p.name : '—';
  if (st.saved) {
    el.innerHTML = `<div class="dk-sys">Quick Flow · <b>${esc(name)}</b></div>
      <div class="dk-comp dk-saved"><b>Saved to the backlog</b><span>${esc(st.saved.id)} · ${esc(st.saved.title)} · ${esc(name)} · no sprint started</span>
      <div class="row"><button type="button" class="dk-b" data-cx="open">Open ticket</button><button type="button" class="dk-b" data-cx="deep">Open in Deep (board)</button><button type="button" class="dk-b p" data-cx="again">New task</button></div></div>`;
    return;
  }
  const sys = st.scratch ? `Scratch · ${esc(name)} · no ticket, no gates`
    : `Quick Flow · <button type="button" class="dk-chip dk-chipb" id="cx-proj" aria-haspopup="menu" aria-expanded="${st.menu === 'proj'}" title="Project for this task">${esc(name)} ▾</button>`;
  const pipe = PIPES.find(x => x.id === st.pipe);
  const pill = (k, v, on, text) => `<button type="button" data-${k}="${escAttr(String(v))}" aria-pressed="${on}">${esc(text)}</button>`;
  const det = st.scratch || !st.det ? '' : `<div class="dk-det" aria-label="Ticket details">
      <div><span class="lb">Type</span>${TICKET_TYPES.map(t => pill('cxtype', t, t === typeNow(), label(t))).join('')}</div>
      <div><span class="lb">Priority</span>${[0, 1, 2, 3, 4].map(n => pill('cxpri', n, n === st.pri, 'P' + n)).join('')}</div>
      <div class="dk-tagrow"><span class="lb">Tags</span>${st.tags.map(t => `<span class="dk-tagc">${esc(t)}</span>`).join('')}<button type="button" id="cx-tagb" aria-expanded="${st.tagOpen}">+ Tags</button>
        ${st.tagOpen ? `<span class="dk-tagin"><input id="cx-tagin" maxlength="40" placeholder="tag, Enter" aria-label="New tag"></span>` : ''}</div>
      <p class="hint">Collapsed, type and priority are inferred from the text ("fix …" is a Bug; P2 by default).</p></div>`;
  let menu = '';
  if (st.menu === 'proj') menu = `<div class="dk-menu" role="menu"><h6>Project</h6>${getProjects().map(x => `<button type="button" data-cxproj="${escAttr(x.id)}"><span class="tk">${x.id === st.pid ? '✓' : ''}</span><span><b>${esc(x.name)}</b></span></button>`).join('')}</div>`;
  if (st.menu === 'pipe') menu = `<div class="dk-menu" role="menu"><h6>This task's close</h6>${PIPES.map(x => `<button type="button" data-cxpipe="${x.id}"><span class="tk">${x.id === st.pipe ? '✓' : ''}</span><span><b>${esc(x.label)}</b><small>${esc(x.tip)}</small></span></button>`).join('')}</div>`;
  el.innerHTML = `<div class="dk-sys">${sys}</div>
    <div class="dk-comp"><textarea id="cx-text" aria-label="Task" rows="6" placeholder="${escAttr(st.scratch ? SCRATCH_PLACEHOLDER : PLACEHOLDER)}"></textarea>
      <div class="row"><span class="dk-seg" role="group" aria-label="Kind"><button type="button" data-cxkind="ticket" aria-pressed="${!st.scratch}">Ticket</button><button type="button" data-cxkind="scratch" aria-pressed="${st.scratch}">Scratch, no ticket</button></span>
        ${st.scratch ? '' : `<button type="button" class="dk-chip dk-chipb" id="cx-det" aria-expanded="${st.det}">Details: ${esc(label(typeNow()))} · P${st.pri} ▾</button>
        <button type="button" class="dk-chip dk-chipb" id="cx-pipe" aria-expanded="${st.menu === 'pipe'}" title="${escAttr(pipe.tip)}">Pipeline: ${esc(pipe.label)} ▾</button>
        <button type="button" class="dk-chip dk-chipb" id="cx-mod" title="Admin's model preset (Settings › Model tiers); it applies when the sprint starts">Models: ${esc(preset || 'Admin')} ▸</button>`}
        <span class="send">${st.scratch ? '' : `<button type="button" class="dk-b" id="cx-save"${st.busy ? ' disabled' : ''} title="Create the ticket without starting it">Save ticket</button>`}<button type="button" class="dk-b p" id="cx-start"${st.busy ? ' disabled' : ''} title="${st.scratch ? 'Start a scratch session in this project' : 'Create the ticket and open it; pick the agent and run the sprint there'}">Start</button></span></div>
      ${det}${menu}${st.err ? `<p class="dk-cxerr" role="alert">${esc(st.err)}</p>` : ''}</div>`;
  const ta = document.getElementById('cx-text');
  ta.value = st.text;
  ta.addEventListener('input', () => { st.text = ta.value; if (!st.type) redrawDetails(); });
}
// typing re-infers the type: update the two places that show it without redrawing the text box (focus and caret stay)
function redrawDetails() {
  const t = typeNow(), chip = document.getElementById('cx-det');
  if (chip) chip.textContent = `Details: ${label(t)} · P${st.pri} ▾`;
  for (const b of document.querySelectorAll('[data-cxtype]')) b.setAttribute('aria-pressed', String(b.dataset.cxtype === t));
}

async function create(start) {
  const title = titleOf(st.text);
  if (!title) { st.err = 'Write the task first: its first line is the ticket title.'; render(); return; }
  const p = project(); if (!p) { st.err = 'Add a project first.'; render(); return; }
  st.busy = true; st.err = ''; render();
  const body = { title, type: typeNow(), status: 'open', priority: st.pri, body: bodyOf(st.text), tags: st.tags,
    ci: st.pipe === 'ci', gate: 'full', demo: st.pipe === 'demo', manual: st.pipe === 'manual', full_check: st.pipe === 'full_check' };
  let r, d = {};
  try {
    r = await fetch('/api/tickets?project=' + encodeURIComponent(p.id), { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    d = await r.json().catch(() => ({}));
  } catch (e) { d = { error: "the board server didn't answer" }; }
  st.busy = false;
  if (!r || !r.ok || d.ok === false || !d.id) { st.err = "Couldn't create the ticket: " + ((d && d.error) || (r ? 'HTTP ' + r.status : 'no answer')) + '. Your text is kept.'; render(); return; }
  ctx.refresh();
  if (start) { const pid = p.id; st = null; ctx.openTicket(pid, d.id); return; }
  st.saved = { id: d.id, title };
  render();
}

function onClick(ev) {
  const b = ev.target.closest('button'); if (!b || !st) return;
  const p = project();
  if (b.dataset.cxkind) { st.scratch = b.dataset.cxkind === 'scratch'; st.menu = ''; st.err = ''; render(); return; }
  if (b.id === 'cx-proj') { st.menu = st.menu === 'proj' ? '' : 'proj'; render(); return; }
  if (b.id === 'cx-pipe') { st.menu = st.menu === 'pipe' ? '' : 'pipe'; render(); return; }
  if (b.id === 'cx-det') { st.det = !st.det; st.menu = ''; render(); return; }
  if (b.id === 'cx-mod') { ctx.openTiers(); return; }
  if (b.id === 'cx-tagb') { st.tagOpen = !st.tagOpen; render(); if (st.tagOpen) document.getElementById('cx-tagin')?.focus(); return; }
  if (b.dataset.cxproj) { st.pid = b.dataset.cxproj; st.menu = ''; render(); return; }
  if (b.dataset.cxpipe) { st.pipe = b.dataset.cxpipe; st.menu = ''; render(); return; }
  if (b.dataset.cxtype) { st.type = b.dataset.cxtype; render(); return; }
  if (b.dataset.cxpri) { st.pri = Number(b.dataset.cxpri); render(); return; }
  if (b.id === 'cx-save') { create(false); return; }
  if (b.id === 'cx-start') {
    if (!st.scratch) { create(true); return; }
    if (!p) { st.err = 'Add a project first.'; render(); return; }
    const text = st.text.trim();
    ctx.startScratch(p.id);
    // a session takes its first input from the terminal; no route sends it text, so the text goes to the clipboard to paste
    if (text && navigator.clipboard) navigator.clipboard.writeText(text).then(() => ctx.note('Your text is on the clipboard: paste it into the session.'), () => {});
    st = null;
    return;
  }
  if (b.dataset.cx === 'open' && st.saved) { const pid = st.pid, id = st.saved.id; st = null; ctx.openTicket(pid, id); return; }
  if (b.dataset.cx === 'deep' && st.saved) { const pid = st.pid; st = null; ctx.openBoard(pid); return; }
  if (b.dataset.cx === 'again') { st = fresh(st.pid); render(); document.getElementById('cx-text')?.focus(); return; }
}
function onKey(ev) {
  if (ev.target.id !== 'cx-tagin' || ev.key !== 'Enter' || !st) return;
  ev.preventDefault();
  const v = ev.target.value.trim().replace(/,/g, '');
  if (v && !st.tags.includes(v) && st.tags.length < TAGS_MAX) st.tags.push(v);
  ev.target.value = '';
  render(); document.getElementById('cx-tagin')?.focus();
}

// ── entry points for desktop-shell.js ────────────────────────────────────────
export function initCompose(el, context) { ctx = context; el.addEventListener('click', onClick); el.addEventListener('keydown', onKey); }
export function openCompose() {
  st = fresh(ctx.selectedPid());
  render(); document.getElementById('cx-text')?.focus();
  presetName().then(n => { preset = n; if (st && !st.scratch && !st.saved) { const c = document.getElementById('cx-mod'); if (c) c.textContent = `Models: ${preset || 'Admin'} ▸`; } });
}
