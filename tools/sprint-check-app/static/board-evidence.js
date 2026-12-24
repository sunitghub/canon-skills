// t-bdba: the ticket modal's read-only Evidence node: the test logs and screenshots in .tickets/<id>/evidence/, from GET /api/ticket-evidence
// (the files), the same route with check=1 (each stamped log's verdict, tools/evidence.sh's own) and GET /api/ticket-evidence-file. The files
// show at once; the verdicts follow. A verdict that did not arrive reads "Not checked", never current. Every name and every log is untrusted text.
import { esc, escAttr } from './board-helpers.js';
import { modalState, renderModalDocs } from './board-modal.js';
import { refreshModalActions, renderModalBody } from './board-docs.js';

export const EVIDENCE_VIEW = 'evidence';

let listed = { id: '', answer: null };   // the open ticket's last answer: { ok, files, unreadable, more } or { ok:false, error }

const answerOf = t => (listed.id === t.id ? listed.answer : null);

// the node shows for a folder with a file in it, and for one that could not be read
export function evidenceNodeHTML(t) {
  const a = answerOf(t), on = modalState.view === EVIDENCE_VIEW;
  if (!on && (!a || (a.ok && !a.files.length && !(a.unreadable || []).length))) return '';
  return `<div class="doc-node"><span class="doc-expander-spacer"></span><button class="doc-tab doc-view${on ? ' active' : ''}" data-view="${EVIDENCE_VIEW}" title="The test logs and screenshots recorded for this ticket">Evidence</button></div>`;
}

export function activateEvidence(t) {
  if (modalState.editMode) return;
  modalState.ghost = '';
  modalState.view = EVIDENCE_VIEW;
  renderModalDocs(t);
  renderModalBody(t);
  refreshModalActions(t);
}

async function getAnswer(t, check) {
  try {
    const r = await fetch('/api/ticket-evidence?ticket=' + encodeURIComponent(t.id) + (check ? '&check=1' : ''));
    if (!r.ok) throw new Error('HTTP ' + r.status);
    const a = await r.json();
    if (a.ok ? !Array.isArray(check ? a.verdicts : a.files) : !a.error) throw new Error('unexpected answer');
    return a;
  } catch (e) {
    return { ok: false, error: e.message };
  }
}

// openModal: is there evidence to show a node for? Another ticket opened meanwhile keeps its own answer.
export async function loadEvidence(t) {
  if (!/^t-/.test(t.id)) { listed = { id: t.id, answer: null }; return; }   // the route takes canon's ids only
  listed = { id: t.id, answer: null };
  const mine = listed, a = await getAnswer(t, false);
  if (listed !== mine) return;
  mine.answer = a;
  if (!modalState.editMode) renderModalDocs(t);
}

const when = iso => { const d = new Date(iso); return isNaN(d) ? '' : d.toLocaleDateString(undefined, { dateStyle: 'medium' }) + ', ' + d.toLocaleTimeString(undefined, { timeStyle: 'short' }); };
const timeOf = f => Date.parse(f.stamped || f.at) || 0;
const newest = (a, b) => timeOf(b) - timeOf(a) || (a.path < b.path ? -1 : 1);
const plural = (n, one) => `${n} ${one}${n === 1 ? '' : 's'}`;

// an <img> is loaded by the browser itself, past the fetch wrapper: scoped here, as resolveMockupSrc does
function fileURL(t, path, scoped) {
  const proj = scoped && window.__canonProject ? '&project=' + encodeURIComponent(window.__canonProject) : '';
  return `/api/ticket-evidence-file?ticket=${encodeURIComponent(t.id)}&path=${encodeURIComponent(path)}${proj}`;
}

// [class, words] of a top-level log's chips. v: undefined while checking, null when there is no verdict for it. t-9285: on a ticket that is
// done, code moving on after its close says nothing about the run, so a stale log gets no chip for it (and never "Current").
export function logChips(v, done = false) {
  if (v === undefined) return [['ev-dim', 'Checking…']];
  if (!v) return [['ev-dim', 'Not checked']];
  if (v.kind === 'unstamped') return [['ev-dim', 'Not stamped']];
  const out = [];
  if (v.exit !== '0') out.push(['ev-bad', 'Failed']);
  if (v.kind === 'stale') { if (!done) out.push(['ev-warn', 'Code changed since']); }
  else if (v.kind !== 'fresh' && v.kind !== 'covered') return [['ev-dim', 'Not checked']];
  else if (!out.length) out.push(['ev-ok', 'Current']);
  return out;
}
const chipsHTML = (v, done) => logChips(v, done).map(([c, w]) => `<span class="ev-chip ${c}">${w}</span>`).join('');

const logHTML = (f, judged) => `<div class="ev-log" data-path="${escAttr(f.path)}"><button class="ev-open" aria-expanded="false"><span class="ev-name">${esc(f.path)}</span>`
  + `<span class="mc-dim">${f.exit ? 'exit ' + esc(f.exit) + ' · ' : ''}${f.stamped ? 'stamped ' : ''}${esc(when(f.stamped || f.at))}</span></button>${judged ? `<span class="ev-chips">${chipsHTML(undefined)}</span>` : ''}</div>`;
const foldHTML = (title, logs) => (logs.length ? `<details class="ev-fold"><summary>${title} (${logs.length})</summary>${logs.sort(newest).map(f => logHTML(f, false)).join('')}</details>` : '');

async function toggleLog(t, btn) {
  const row = btn.closest('.ev-log'), open = row.nextElementSibling;
  if (open && open.classList.contains('ev-text')) { open.remove(); btn.setAttribute('aria-expanded', 'false'); return; }
  const pre = document.createElement('pre');
  pre.className = 'ev-text';
  pre.tabIndex = 0;
  pre.textContent = 'Loading…';
  row.after(pre);
  btn.setAttribute('aria-expanded', 'true');
  try {
    const r = await fetch(fileURL(t, row.dataset.path, false));
    if (!r.ok) throw new Error('HTTP ' + r.status);
    pre.textContent = await r.text();
  } catch (e) {
    pre.textContent = "Couldn't read this log: " + e.message;
  }
}

function openImage(btn) {
  const d = document.createElement('dialog'), img = document.createElement('img'), close = document.createElement('button');
  d.className = 'ev-full';
  d.setAttribute('aria-label', btn.dataset.path);
  close.textContent = 'Close';
  img.src = btn.querySelector('img').src;
  img.alt = btn.dataset.path;
  d.append(close, img);
  d.addEventListener('click', () => d.close());
  d.addEventListener('keydown', e => { e.stopPropagation(); if (e.key === 'Escape') { e.preventDefault(); d.close(); } });   // Escape closes the picture, not the ticket under it
  d.addEventListener('close', () => { d.remove(); btn.focus(); });
  document.body.append(d);
  d.showModal();
}

export async function renderEvidencePane(t, seq) {
  const body = document.getElementById('m-body');
  body.innerHTML = '<div class="machines-pane"><span class="mc-dim">Loading…</span></div>';
  const a = await getAnswer(t, false);
  if (seq !== modalState.renderSeq) return;   // the user moved on while this was loading
  listed = { id: t.id, answer: a };
  if (!a.ok) {
    body.innerHTML = `<div class="machines-pane"><p class="mc-err">Couldn't read the evidence: ${esc(a.error)}</p></div>`;
    return;
  }
  const logs = a.files.filter(f => f.kind === 'log'), images = a.files.filter(f => f.kind === 'image'), others = a.files.length - logs.length - images.length;
  const inDir = d => logs.filter(f => f.path.startsWith(d + '/'));
  const top = logs.filter(f => !f.path.includes('/')), history = inDir('history'), cloud = inDir('cloud');
  const rest = logs.filter(f => f.path.includes('/') && !history.includes(f) && !cloud.includes(f));
  const notes = [
    (a.unreadable || []).length ? `<p class="mc-err">Couldn't read: ${esc(a.unreadable.join(', '))}</p>` : '',
    a.more ? '<p class="mc-err">There are more files than this view lists.</p>' : '',
    others ? `<p class="mc-dim">${plural(others, 'other file')} in the folder ${others === 1 ? 'is' : 'are'} not shown here.</p>` : '',
  ].join('');
  body.innerHTML = '<div class="machines-pane ev-pane">'
    + (a.files.length || notes ? '' : '<h3>No evidence yet</h3>')
    + (top.length ? `<h3>Test logs</h3><p class="ev-why mc-err" hidden></p><div>${top.sort(newest).map(f => logHTML(f, true)).join('')}</div>` : '')
    + (images.length ? `<h3>Screenshots</h3><div class="ev-shots">${images.map(f => `<button class="ev-shot" data-path="${escAttr(f.path)}" title="${escAttr(f.path)}"><img src="${escAttr(fileURL(t, f.path, true))}" alt="" loading="lazy"><span>${esc(f.path)}</span></button>`).join('')}</div>` : '')
    + foldHTML('Earlier runs', history) + foldHTML('From cloud sessions', cloud) + foldHTML('Logs in other folders', rest) + notes + '</div>';
  body.querySelectorAll('.ev-open').forEach(b => b.addEventListener('click', () => toggleLog(t, b)));
  body.querySelectorAll('.ev-shot').forEach(b => b.addEventListener('click', () => openImage(b)));
  if (!top.length) return;
  const c = await getAnswer(t, true);
  if (seq !== modalState.renderSeq) return;
  const verdicts = new Map((c.ok ? c.verdicts : []).map(v => [v.name, v]));
  const done = t.status !== 'open' && t.status !== 'in_progress';
  body.querySelectorAll('.ev-chips').forEach(el => { el.innerHTML = chipsHTML(verdicts.get(el.closest('.ev-log').dataset.path) || null, done); });
  if (!c.ok) {
    const why = body.querySelector('.ev-why');
    why.textContent = "Couldn't check whether these logs are current: " + c.error;
    why.hidden = false;
  }
}
