// t-4bbd: the desktop window's "+ New task" composer (mockup tab 22, Quick Flow): Ticket | Scratch, the project chip, one text box.
// Ticket: Details (type, priority, tags; type inferred from the text until picked), Pipeline (the New Ticket dialog's close options),
// Models (Admin's preset; its menu applies a preset to Admin's picks, as Settings › Model tiers does), Save ticket and Start (the same POST /api/tickets as the board's New Ticket;
// Start then opens the ticket's page, where the agent is picked and the sprint runs, as the mockup's Start says).
// Scratch: today's scratch session; its text goes to the session page, which shows it and sends it only on a click there (Send to agent, or ▶ Run agent).
// t-b47f: Scratch's bulb (Improve ask) reshapes a thin request into slot lines with <!-- hint --> placeholders; undo restores the text.
// Only desktop-shell.js calls this, and only on /desktop.
import { esc, escAttr } from './cockpit-core.js';
import { getProjects } from './cockpit-projects.js';
import { applyPresetTo, presetMatches, saveTierPicks } from './cockpit-admin.js';
import { openTagMenu, tagLabel } from './tag-menu.js';
import { blobToBase64, insertPlainText, readClipboardImages } from './paste-image.js';
import { SCENARIO_SNIPPET, SCENARIO_FILE_SNIPPET, insertSnippetAtLine } from './editor-snippets.js';
import { TICKET_TYPES, TYPE_TEMPLATES, detectTicketType, MANUAL_LABEL, MANUAL_TIP, CI_LABEL } from './ticket-kinds.js';

// Ticket: a title line, then the box holds the ticket skeleton (ticket-kinds' New ticket text): each heading with its hint as a
// comment and an empty line to write under (user, VM walk). An empty title refuses Save and Start; a title-less text still gives one
// from its first written line (a pasted note).
const skeleton = type => TYPE_TEMPLATES[type] || TYPE_TEMPLATES.task;
const TITLE_PLACEHOLDER = 'The task in a line: the ticket title (a line like "fix …" makes it a Bug)';
const SCRATCH_PLACEHOLDER = 'Ask or try anything. No ticket and no gates; promote it to a ticket when it turns into work.';
// The close options a ticket can carry at create time (the board's New Ticket flags: manual, ci; t-f38f: Lite, Full check and the Cheap path switch are gone)
const PIPES = [
  { id: 'default', label: "Project's pipeline", tip: 'No option: the close runs the project pipeline (Settings › Project › Pipeline).' },
  { id: 'manual', label: MANUAL_LABEL, tip: MANUAL_TIP },
  { id: 'ci', label: CI_LABEL, tip: 'CI-eligible: headless grading can run against this ticket.' },
];
const label = t => t.charAt(0).toUpperCase() + t.slice(1);

let ctx = null;       // from desktop-shell.js: {openTicket(pid, id), startScratch(pid, text, sid), newScratchId(), refresh(), selectedPid(), openTiers(), note(msg)}
let st = null;        // the draft: the composer's state from New task until Start, Open or the strip tab's x (t-73da: it outlives its page)
// t-73da: the one writer of the draft. A draft starting, ending or moving to another project dispatches a data-less `canon-compose`;
// the shell's frame strip re-reads draftPid() for its New task tab, which sits in that project's strip only.
function setDraft(next) {
  const was = st && st.pid; st = next;
  if (was !== (st && st.pid)) document.dispatchEvent(new Event('canon-compose'));
}

const tagChips = () => st.tags.map(t => `<span class="dk-tagc">${esc(tagLabel(t))}</span>`).join('');
function fresh(pid) { return { pid, scratch: true, title: '', text: '', type: null, pri: 2, tags: [], pipe: 'default', det: true, ask: null, menu: '', err: '', saved: null, busy: false }; }
const box = () => document.getElementById('dk-compose');
const project = () => getProjects().find(p => p.id === st.pid) || null;
// The title is the first line that is not blank, a heading or a <!-- hint -->. Above the first heading it leaves the body; under one
// (the user wrote straight into Problem) it stays there too.
const isSkel = l => !l.trim() || /^#{1,6}\s/.test(l) || /^\s*<!--.*-->\s*$/.test(l);
// t-b47f: the one hint token: Ticket's title Tab, Scratch's Tab cycle and the offer text all read hints through it (global: matchAll and replace only)
const HINT = /<!--.*?-->/g;
const hintsIn = v => [...v.matchAll(HINT)];
// The text's own title: its first written line, only when it comes before the skeleton's first heading. A line under ## Problem is
// the problem, not the title (VM walk: an empty title line made the Problem text the ticket title), so then there is none.
const titleOf = text => {
  for (const l of text.split('\n')) {
    if (!isSkel(l)) return l.replace(/^#+\s*/, '').trim();
    if (/^#{1,6}\s/.test(l)) return '';
  }
  return '';
};
const bodyOf = text => {
  const lines = text.split('\n'), i = lines.findIndex(l => !isSkel(l)); if (i < 0) return text.trim();
  return (lines.slice(0, i).some(l => /^#{1,6}\s/.test(l)) ? lines : lines.filter((_, j) => j !== i)).join('\n').trim();
};
const titleNow = () => st.title.trim() || titleOf(st.text);
const typeNow = () => st.type || detectTicketType(titleNow()).type;
const untouched = () => Object.values(TYPE_TEMPLATES).includes(st.text) || !st.text.trim();

// t-b47f: the slots a thin ask usually misses, in the order the agent asks (canon's spec-check findings: done-when gaps, rules nothing holds,
// scope; audience is prompting practice). A slot is covered when its words match; a rough keyword check, the text stays the user's to edit.
const SLOTS = [
  { label: 'Done when', hint: 'how will you check it is done?', re: /\bdone when\b|\buntil\b|\bso that\b|\bfinished when\b|\bin (a |the )?(markdown|json|csv|table|list|bullet)|\b\d+\s*(words?|pages?|lines?|bullets?|points?|items?|slides?|paragraphs?|sentences?)\b|\bas an? (list|table|summary|report|doc|outline|script|function|test)\b/i },
  { label: 'Must not', hint: 'anything it must never do?', re: /\bmust not\b|\bmustn't\b|\bdo not\b|\bdon't\b|\bnever\b|\bwithout\b|\bavoid\b|\bno more than\b/i },
  { label: 'Scope', hint: 'what is in, what is out?', re: /\bscope\b|\bonly\b|\blimit(ed)? to\b|\bfocus(ed)? on\b|\bjust the\b|[\w.-]+\/[\w.-]+|\b[\w-]+\.(js|ts|go|py|md|sh|css|html|json|yml|yaml)\b/i },
  { label: 'Audience', hint: 'who is it for?', re: /\baudience\b|\breaders?\b|\bfor ((a|an|the|my|our|new|junior|senior|non-technical)\s+)*(beginners?|engineers?|developers?|devs|managers?|executives?|students?|customers?|users?|kids|children|team|readers?|leadership|stakeholders?|novices?|experts?)\b/i },
];
const SCRATCH_ROWS = 6;
const STOP_AFTER = 20;   // turns: the ticket names no N; filled from this default, never asked
// the checks run on every keystroke: they read the first 4000 characters only (the session page's own cap), so a huge paste cannot stall the box
const missing = text => SLOTS.filter(x => !x.re.test(text.slice(0, 4000)));
const slotLine = (label, rest) => (label + ':').padEnd(12) + rest;
const JUDGE = 'Where I left something out, use your judgment and say what you assumed.';
// The bulb's one reading of the box: dim (clear or empty), lit (2+ slots missing: a click reshapes) or on (reshaped: a click undoes), with its tooltip
function askView() {
  const text = st.text.trim(), miss = text ? missing(text) : [];
  if (st.ask) return { state: 'on', miss, tip: 'Reshaped into the template. Type over each hint (Tab jumps to the next), or leave it and the agent will ask. Click to undo.' };
  if (miss.length >= 2) return { state: 'lit', miss, tip: 'Missing: ' + miss.map(x => x.label).join(', ') + '. Click to improve the ask.' };
  return { state: 'dim', miss, tip: text ? 'Looks clear: nothing to improve.' : 'Type an ask; the bulb lights if it is missing something.' };
}
const selectHint = (ta, h) => ta.setSelectionRange(h.index, h.index + h[0].length);
// Back to the text before the reshape (undo, and a switch to Ticket: a ticket body never carries the slot template)
function endAsk() { if (st.ask) { st.text = st.ask.before; st.ask = null; } }
// What the agent gets from a reshaped box: answered lines as written (padding collapsed, each ending in a full stop: the session page's cleanOffer
// joins lines with spaces), no hint text, each unanswered slot line dropped and named once. A deleted line sends nothing.
function offerOf(text) {
  const kept = [], open = [];
  for (const raw of text.split('\n')) {
    const l = raw.replace(HINT, '').replace(/<!--.*$/, '').replace(/\s+/g, ' ').trim();   // a hint the person half-deleted goes too
    if (!l) continue;
    const bare = /^([A-Za-z ]+):$/.exec(l)?.[1];   // a label with nothing after it: the template's own, unanswered (the person's own "Steps:" line stays)
    if (bare && (SLOTS.some(x => x.label === bare) || bare === 'Stop after')) { if (bare !== 'Stop after') open.push(bare); continue; }
    kept.push(/[.!?:]$/.test(l) ? l : l + '.');
  }
  open.sort((a, b) => SLOTS.findIndex(x => x.label === a) - SLOTS.findIndex(x => x.label === b));
  if (open.length) kept.push('Not specified: ' + open.join(', ') + '. Ask me about these before you start (up to 3 questions).');
  return [...kept, JUDGE].join('\n');
}
const MAC = /Mac|iPhone|iPad/.test(navigator.platform);
const START_KEYS = MAC ? '⌘↵' : 'Ctrl ↵';
const BULB = '<svg viewBox="0 0 24 24" aria-hidden="true"><g class="rays"><path d="M12 1v1.5"/><path d="M4.2 4.2l1 1"/><path d="M19.8 4.2l-1 1"/><path d="M1.5 11H3"/><path d="M21 11h1.5"/></g><path class="glass" d="M12 5a5.5 5.5 0 0 0-3.3 9.9c.5.4.8 1 .8 1.7V17h5v-.4c0-.7.3-1.3.8-1.7A5.5 5.5 0 0 0 12 5z"/><path d="M9.8 19.5h4.4"/><path d="M10.5 22h3"/></svg>';

let tiers = null;      // {t: GET model-tiers, o: its options}: Admin's saved picks and its presets
async function loadTiers() {
  try {
    const [t, o] = await Promise.all(['/api/admin/model-tiers', '/api/admin/model-tiers/options'].map(u => fetch(u).then(r => (r.ok ? r.json() : null))));
    tiers = t && o ? { t, o } : null;
  } catch (e) { tiers = null; }
}
const agentsOf = () => ((tiers && tiers.o.agents) || []).map(a => a.id);
const presets = () => (tiers && tiers.o.presets) || [];
// Admin's preset by Admin's own rule: the first preset whose picks the saved defaults hold, else Custom
const presetNow = () => (tiers ? presets().find(p => presetMatches(p, tiers.t.defaults || {}, agentsOf())) || null : null);
const presetLabel = () => (!tiers ? 'Admin' : (presetNow() || { name: 'Custom' }).name);
// The menu's pick is Admin's preset for every sprint (no per-ticket model): saved through Admin's own route and validator
async function applyPreset(id) {
  const p = presets().find(x => x.id === id); if (!p || !tiers) return;
  const res = await saveTierPicks(data => applyPresetTo(data, p, agentsOf()));   // t-6276: on a fresh read, not this page's copy
  if (!res.ok) { if (st) { st.err = "Couldn't change the preset: " + (res.error || "the board server didn't answer") + '.'; render(); } return; }
  await loadTiers(); ctx.note('Model preset: ' + p.name + ' (Settings › Model tiers)');
  if (st) render();
}

function render() {
  const el = box(); if (!el || !st) return;
  const p = project(), name = p ? p.name : '—';
  if (st.saved) {
    el.innerHTML = `<div class="dk-sys">Quick Flow · <b class="dk-pn">${esc(name)}</b></div>
      <div class="dk-comp dk-saved"><b>Saved to the backlog</b><span>${esc(st.saved.id)} · ${esc(st.saved.title)} · ${esc(name)} · no sprint started</span>
      <div class="row"><button type="button" class="dk-b" data-cx="open">Open ticket</button><button type="button" class="dk-b p" data-cx="again">New task</button></div></div>`;
    return;
  }
  const sys = st.scratch ? `Scratch · <b class="dk-pn">${esc(name)}</b> · no ticket, no gates`
    : `Quick Flow · <button type="button" class="dk-chip dk-chipb dk-pn" id="cx-proj" aria-haspopup="menu" aria-expanded="${st.menu === 'proj'}" title="Project for this task">${esc(name)} ▾</button>`;
  const pipe = PIPES.find(x => x.id === st.pipe);
  const pill = (k, v, on, text) => `<button type="button" data-${k}="${escAttr(String(v))}" aria-pressed="${on}">${esc(text)}</button>`;
  const det = st.scratch || !st.det ? '' : `<div class="dk-det" aria-label="Ticket details">
      <div><span class="lb">Type</span>${TICKET_TYPES.map(t => pill('cxtype', t, t === typeNow(), label(t))).join('')}</div>
      <div><span class="lb">Priority</span>${[0, 1, 2, 3, 4].map(n => pill('cxpri', n, n === st.pri, 'P' + n)).join('')}</div>
      <div class="dk-tagrow"><span class="lb">Tags</span><span id="cx-tags">${tagChips()}</span><button type="button" id="cx-tagb" aria-haspopup="true" aria-expanded="false">+ Tags</button></div>
      <p class="hint">Collapsed, type and priority are inferred from the text ("fix …" is a Bug; P2 by default).</p></div>`;
  let menu = '';
  if (st.menu === 'proj') menu = `<div class="dk-menu" role="menu"><h6>Project</h6>${getProjects().map(x => `<button type="button" data-cxproj="${escAttr(x.id)}"><span class="tk">${x.id === st.pid ? '✓' : ''}</span><span><b>${esc(x.name)}</b></span></button>`).join('')}</div>`;
  if (st.menu === 'mod') {
    const cur = presetNow();
    menu = `<div class="dk-menu" role="menu"><h6>Model preset · Admin › Model tiers</h6>${presets().map(x => `<button type="button" data-cxpreset="${escAttr(x.id)}"><span class="tk">${cur && cur.id === x.id ? '✓' : ''}</span><span><b>${esc(x.name)}</b>${x.desc ? `<small>${esc(x.desc)}</small>` : ''}</span></button>`).join('')}
      <p class="dk-mnote">Admin's preset for every sprint, not only this task. <button type="button" class="dk-lnk" id="cx-tiers">Model tiers…</button></p></div>`;
  }
  if (st.menu === 'pipe') menu = `<div class="dk-menu" role="menu"><h6>This task's close</h6>${PIPES.map(x => `<button type="button" data-cxpipe="${x.id}"><span class="tk">${x.id === st.pipe ? '✓' : ''}</span><span><b>${esc(x.label)}</b><small>${esc(x.tip)}</small></span></button>`).join('')}</div>`;
  el.innerHTML = `<div class="dk-sys">${sys}</div>
    <div class="dk-comp">${st.scratch ? '' : `<input id="cx-title" class="dk-ttl" maxlength="200" aria-label="Title" placeholder="${escAttr(TITLE_PLACEHOLDER)}" autocomplete="off"><div class="dk-lrow"><label for="cx-text" class="dk-clbl">Description</label><div class="dk-tools" role="toolbar" aria-label="Description snippets"><button type="button" class="dk-tool" data-cxsnip="scenario" title="Scenario (Gherkin)" aria-label="Add Gherkin scenario"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 5h16"/><path d="M4 12h9"/><path d="M4 19h13"/><path d="m17 10 3 2-3 2"/></svg></button><button type="button" class="dk-tool" data-cxsnip="scenario-file" title="Scenario from .feature file" aria-label="Reference a Gherkin .feature file"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z"/><path d="M14 3v5h5"/><path d="M9 13h4"/><path d="M9 17h2"/></svg></button></div></div>`}
      <textarea id="cx-text" aria-label="${st.scratch ? 'Request' : 'Description'}" rows="${st.scratch ? SCRATCH_ROWS : 13}" spellcheck="true"${st.scratch ? ` placeholder="${escAttr(SCRATCH_PLACEHOLDER)}"` : ''}></textarea>
      <div class="row"><span class="dk-kind"><span class="dk-seg" role="group" aria-label="Kind"><button type="button" data-cxkind="scratch" aria-pressed="${st.scratch}">Scratch, no ticket</button><button type="button" data-cxkind="ticket" aria-pressed="${!st.scratch}">Ticket</button></span>${st.scratch ? `<span class="dk-askw"><button type="button" class="dk-ask" id="cx-ask" aria-describedby="cx-asktip">${BULB}</button><span class="dk-asktip" id="cx-asktip" role="tooltip"></span></span>` : ''}</span>
        ${st.scratch ? '' : `<button type="button" class="dk-chip dk-chipb" id="cx-det" aria-expanded="${st.det}">Details: ${esc(label(typeNow()))} · P${st.pri} ▾</button>
        <button type="button" class="dk-chip dk-chipb" id="cx-pipe" aria-expanded="${st.menu === 'pipe'}" title="${escAttr(pipe.tip)}">Pipeline: ${esc(pipe.label)} ▾</button>
        <button type="button" class="dk-chip dk-chipb" id="cx-mod" aria-haspopup="menu" aria-expanded="${st.menu === 'mod'}" title="Admin's model preset (Settings › Model tiers); it applies when the sprint starts">Models: ${esc(presetLabel())} ▾</button>`}
        <span class="send">${st.scratch ? '' : `<button type="button" class="dk-b" id="cx-save"${st.busy ? ' disabled' : ''} title="Create the ticket without starting it">Save ticket</button>`}<button type="button" class="dk-b p" id="cx-start"${st.busy ? ' disabled' : ''} aria-keyshortcuts="Meta+Enter Control+Enter" title="${st.scratch ? 'Start a scratch session in this project' : 'Create the ticket and open it; pick the agent and run the sprint there'} (${MAC ? 'Cmd' : 'Ctrl'}+Enter)">Start<kbd>${START_KEYS}</kbd></button></span></div>
      ${det}${menu}${st.err ? `<p class="dk-cxerr" role="alert">${esc(st.err)}</p>` : ''}</div>`;
  const ta = document.getElementById('cx-text');
  ta.value = st.text;
  ta.addEventListener('paste', onPaste);
  ta.addEventListener('input', () => { st.text = ta.value; if (st.ask && !ta.value.trim()) st.ask = null; syncAsk(); if (!st.type) redrawDetails(); });
  ta.addEventListener('keydown', e => {
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey) { e.preventDefault(); start(); return; }
    if (e.key !== 'Tab' || e.altKey || e.ctrlKey || e.metaKey || !st.ask) return;
    const hs = hintsIn(ta.value), at = e.shiftKey ? ta.selectionStart : ta.selectionEnd;
    const h = e.shiftKey ? hs.filter(x => x.index + x[0].length <= at).pop() : hs.find(x => x.index >= at);
    if (!h) return;   // past the last (or before the first) hint: the browser moves focus, no trap
    e.preventDefault(); selectHint(ta, h);
  });
  syncAsk();
  const ti = document.getElementById('cx-title');
  if (ti) { ti.value = st.title; ti.addEventListener('input', () => { st.title = ti.value; if (!st.type) redrawDetails(); }); }
  // t-65ed: Tab from the title into an untouched template lands on its first hint (selected, so typing answers it), not at the end of the
  // text where setting .value left the caret: that was the Open questions line. Only the Tab key does this; once any line is the user's own,
  // the browser's own focus move stays.
  if (ti) ti.addEventListener('keydown', e => {
    if (e.key !== 'Tab' || e.shiftKey || e.altKey || e.ctrlKey || e.metaKey || !ta.value.split('\n').every(isSkel)) return;
    const m = hintsIn(ta.value)[0]; if (!m) return;
    e.preventDefault(); ta.focus(); selectHint(ta, m);
  });
}
// t-b47f: the bulb, the box's template look and the writing tools' opt-outs, from st.ask and the text; in place, so focus and caret stay
function syncAsk() {
  const b = document.getElementById('cx-ask'), ta = document.getElementById('cx-text'); if (!ta) return;
  const on = !!st.ask;
  ta.spellcheck = !on;
  for (const a of ['data-gramm', 'data-enable-grammarly', 'data-lt-active']) { if (on) ta.setAttribute(a, 'false'); else ta.removeAttribute(a); }
  ta.closest('.dk-comp').classList.toggle('tpl', on);
  if (st.scratch) ta.rows = on ? Math.max(SCRATCH_ROWS, ta.value.split('\n').length) : SCRATCH_ROWS;   // the whole template shows, the person's words included
  if (!b) return;
  const { state, tip } = askView();
  b.dataset.ask = state; b.setAttribute('aria-label', tip); b.setAttribute('aria-disabled', String(state === 'dim'));
  document.getElementById('cx-asktip').textContent = tip;
}
// Only a lit bulb reshapes; an applied one undoes. A dim one is a quiet tooltip.
function askClick() {
  const ta = document.getElementById('cx-text');
  const { state, miss } = askView();
  if (state === 'dim') return;
  if (state === 'on') endAsk();
  else {
    const before = st.text, lines = [...miss.map(x => slotLine(x.label, `<!-- ${x.hint} -->`)), slotLine('Stop after', STOP_AFTER + ' turns')];
    st.ask = { before }; st.text = before.trimEnd() + '\n\n' + lines.join('\n');
  }
  ta.value = st.text; syncAsk(); ta.focus();
  const h = st.ask && hintsIn(ta.value)[0]; if (h) selectHint(ta, h);
}
// typing re-infers the type: update the two places that show it without redrawing the text box (focus and caret stay)
function redrawDetails() {
  const t = typeNow(), chip = document.getElementById('cx-det');
  if (chip) chip.textContent = `Details: ${label(t)} · P${st.pri} ▾`;
  for (const b of document.querySelectorAll('[data-cxtype]')) b.setAttribute('aria-pressed', String(b.dataset.cxtype === t));
}

// ── t-448b: pasted images ────────────────────────────────────────────────────
// An image pasted into the box is saved by the board under the draft's own scratch id (st.sid, minted at the first paste and kept
// through a Scratch/Ticket switch), and its absolute path is written into the text. Start gives that id to the scratch session
// (its folder goes when the session ends); Create moves the images into the new ticket; closing the draft removes them.
const SCRATCH_API = sid => '/api/scratch/' + encodeURIComponent(sid);
const postScratch = (sid, action, body, pid) => fetch(SCRATCH_API(sid) + '/' + action + (pid ? '?project=' + encodeURIComponent(pid) : ''),
  { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
const pending = () => !!(st && st.ups && st.ups.size);
// the text box keeps its caret and focus across the redraw an error needs
function renderKeepCaret() {
  const ta = document.getElementById('cx-text'), had = !!ta && document.activeElement === ta, a = ta ? ta.selectionStart : 0, b = ta ? ta.selectionEnd : 0;
  render();
  const n = document.getElementById('cx-text');
  if (had && n) { n.focus(); n.setSelectionRange(a, b); }
}
function onPaste(e) {
  const files = [...((e.clipboardData && e.clipboardData.items) || [])].filter(i => i.kind === 'file' && i.type.startsWith('image/'));
  if (!files.length) return;   // text: the browser's own paste, untouched
  e.preventDefault();
  const images = readClipboardImages(e);
  if (!images.length) { st.err = 'That image type is not supported: paste a png, jpeg, gif or webp.'; renderKeepCaret(); return; }
  if (st.err) { st.err = ''; renderKeepCaret(); }
  for (const img of images) pasteImage(img.blob);
}
function pasteImage(blob) {
  const mine = st, marker = '![Uploading image…]()';
  const sid = mine.sid || (mine.sid = ctx.newScratchId());
  const ups = mine.ups || (mine.ups = new Set());
  insertPlainText(document.getElementById('cx-text'), marker);
  const job = (async () => {
    let path = '', err = '';
    try {
      const r = await postScratch(sid, 'visual', { data: await blobToBase64(blob) });
      const d = await r.json().catch(() => ({}));
      if (r.ok && d.ok && d.path) path = d.path; else err = (d && d.error) || 'The image did not upload.';
    } catch (e) { err = "The board server didn't answer: the image was not saved."; }
    if (!st || st.sid !== sid) { if (path) postScratch(sid, 'visuals/discard', {}).catch(() => {}); return; }   // the draft ended while it uploaded
    const alt = path.split('/').pop().replace(/\.[^.]*$/, '').replace(/-/g, ' ');   // image-1.png: "image 1", the file's own number
    swapMarker(marker, path ? `![${alt}](${/\s/.test(path) ? `<${path}>` : path})` : '');
    if (err) { st.err = err; renderKeepCaret(); }
  })();
  ups.add(job);
  job.finally(() => ups.delete(job));
}
// the marker is found again afterwards: the person may keep typing while the image uploads
function swapMarker(marker, rep) {
  const ta = document.getElementById('cx-text');
  if (!ta) { st.text = st.text.replace(marker, () => rep); return; }
  const at = ta.value.indexOf(marker); if (at < 0) return;
  const end = at + marker.length, c = ta.selectionStart;
  ta.value = ta.value.slice(0, at) + rep + ta.value.slice(end);
  const to = c >= end ? c + rep.length - marker.length : c > at ? at + rep.length : c;
  ta.setSelectionRange(to, to);
  ta.dispatchEvent(new Event('input'));
}
// Start or Save pressed while an image still uploads: hold the buttons, wait, and tell the caller whether the same draft is still here
async function settle() {
  const mine = st, ups = mine.ups;
  mine.busy = true; render();
  await Promise.allSettled([...ups]);
  if (!st || st.ups !== ups) return false;
  st.busy = false;
  return true;
}
const discardImages = sid => { postScratch(sid, 'visuals/discard', {}).catch(() => {}); };

async function create(start) {
  if (pending() && !(await settle())) return;
  const title = titleNow();
  if (!title) { st.err = 'Write the title line first: it is the ticket title.'; render(); focusTitle(); return; }
  const p = project(); if (!p) { st.err = 'Add a project first.'; render(); return; }
  st.busy = true; st.err = ''; render();
  const mine = st;   // t-73da: the strip tab's x can end the draft while the POST runs
  const body = { title, type: typeNow(), status: 'open', priority: st.pri, body: st.title.trim() ? st.text.trim() : bodyOf(st.text), tags: st.tags,
    ci: st.pipe === 'ci', gate: 'full', manual: st.pipe === 'manual' };
  let r, d = {};
  try {
    r = await fetch('/api/tickets?project=' + encodeURIComponent(p.id), { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    d = await r.json().catch(() => ({}));
  } catch (e) { d = { error: "the board server didn't answer" }; }
  if (st !== mine) { ctx.refresh(); return; }   // the draft ended meanwhile: a created ticket still reaches the sidebar
  if (r && r.ok && d.ok !== false && d.id && mine.sid) {   // t-448b: the pasted images go into the new ticket's visuals/
    const sid = mine.sid; mine.sid = null;
    const moved = await postScratch(sid, 'visuals/move', { ticket: d.id }, p.id).then(x => x.ok, () => false);
    if (st !== mine) { ctx.refresh(); return; }
    if (!moved) ctx.note('The pasted images could not be moved into the ticket: its text still names their old path.');
  }
  st.busy = false;
  if (!r || !r.ok || d.ok === false || !d.id) { st.err = "Couldn't create the ticket: " + ((d && d.error) || (r ? 'HTTP ' + r.status : 'no answer')) + '. Your text is kept.'; render(); return; }
  ctx.refresh();
  if (start) { const pid = p.id; setDraft(null); ctx.openTicket(pid, d.id); return; }
  st.saved = { id: d.id, title };
  render();
}

// Start's one path: its button and Cmd/Ctrl+Enter in the box
function start() {
  if (st.busy) return;
  if (pending()) { settle().then(ok => { if (ok) start(); }); return; }
  if (!st.scratch) { create(true); return; }
  const p = project();
  if (!p) { st.err = 'Add a project first.'; render(); return; }
  const text = st.ask ? offerOf(st.text) : st.text.trim(), sid = st.sid;
  setDraft(null);
  ctx.startScratch(p.id, text, sid);   // the session page shows the text with its own Send to agent button
}

function onClick(ev) {
  const b = ev.target.closest('button'); if (!b || !st) return;
  if (b.dataset.cxkind) {
    const scratch = b.dataset.cxkind === 'scratch';
    if (!scratch) endAsk();
    if (scratch !== st.scratch && untouched()) st.text = scratch ? st.title.trim() : skeleton(typeNow());   // the skeleton is the Ticket box's; a typed title carries over to Scratch
    st.scratch = scratch; st.menu = ''; st.err = ''; render(); focusTitle(); return;
  }
  if (b.id === 'cx-ask') { askClick(); return; }
  if (b.dataset.cxsnip) {   // t-d1e0: the web editor's two Gherkin buttons, the same snippets (editor-snippets.js)
    const ta = document.getElementById('cx-text'); if (!ta) return;
    insertSnippetAtLine(ta, b.dataset.cxsnip === 'scenario' ? SCENARIO_SNIPPET : SCENARIO_FILE_SNIPPET); return;
  }
  if (b.id === 'cx-proj') { st.menu = st.menu === 'proj' ? '' : 'proj'; render(); return; }
  if (b.id === 'cx-pipe') { st.menu = st.menu === 'pipe' ? '' : 'pipe'; render(); return; }
  if (b.id === 'cx-det') { st.det = !st.det; st.menu = ''; render(); return; }
  if (b.id === 'cx-mod') { st.menu = st.menu === 'mod' ? '' : 'mod'; render(); return; }
  if (b.id === 'cx-tiers') { ctx.openTiers(); return; }
  if (b.dataset.cxpreset) { st.menu = ''; applyPreset(b.dataset.cxpreset); return; }
  if (b.id === 'cx-tagb') {   // the board's own checklist (tag-menu.js) on this project's catalog (mockup; user, VM walk)
    openTagMenu({ anchor: b, selected: st.tags, project: st.pid, onChange: next => {
      st.tags = next; const c = document.getElementById('cx-tags'); if (c) c.innerHTML = tagChips(); return true;   // chips only: a full render would drop the menu's anchor
    } });
    return;
  }
  if (b.dataset.cxproj) { setDraft({ ...st, pid: b.dataset.cxproj, menu: '' }); render(); return; }
  if (b.dataset.cxpipe) { st.pipe = b.dataset.cxpipe; st.menu = ''; render(); return; }
  if (b.dataset.cxtype) { if (untouched()) st.text = skeleton(b.dataset.cxtype); st.type = b.dataset.cxtype; render(); return; }   // a bug's skeleton has Expected and Actual
  if (b.dataset.cxpri) { st.pri = Number(b.dataset.cxpri); render(); return; }
  if (b.id === 'cx-save') { create(false); return; }
  if (b.id === 'cx-start') { start(); return; }
  if (b.dataset.cx === 'open' && st.saved) { const pid = st.pid, id = st.saved.id; setDraft(null); ctx.openTicket(pid, id); return; }
  if (b.dataset.cx === 'again') { st = fresh(st.pid); render(); focusTitle(); return; }
}

// ── entry points for desktop-shell.js ────────────────────────────────────────
export function initCompose(el, context) { ctx = context; el.addEventListener('click', onClick); }
// t-73da: a draft holding the person's words (a title, text that is not a skeleton, a saved ticket) is shown again, never replaced; an
// untouched one is, so New task still follows the selected project and a project menu's kind
const blank = () => !st.title.trim() && untouched() && !st.saved;
export function draftPid() { return st ? st.pid : ''; }
export function draftHasText() { return !!st && !blank(); }
export function draftSaved() { return !!(st && st.saved); }
export function discardDraft() { if (st && st.sid) discardImages(st.sid); setDraft(null); const el = box(); if (el) el.innerHTML = ''; }
export function openCompose(opts = {}) {   // opts: {pid, scratch} from a project's ⋯ menu
  if (!st || blank()) {
    if (st && st.sid) discardImages(st.sid);   // an untouched draft whose pasted image line was deleted
    setDraft(fresh(opts.pid || ctx.selectedPid()));
    if (opts.scratch === false) { st.scratch = false; st.text = skeleton('task'); }   // t-d1e0: Scratch is the default; a project menu's "New task here" asks for Ticket
  } else if (opts.pid && opts.pid !== st.pid) {   // a project's menu asked, but another project's draft holds words: say where it is
    const p = project();
    ctx.note(`Your New task draft for ${p ? p.name : 'another project'} is still open: close its tab to start one here`);
  }
  render(); focusTitle();
  loadTiers().then(() => { if (st && !st.scratch && !st.saved) { const c = document.getElementById('cx-mod'); if (c) c.textContent = `Models: ${presetLabel()} ▾`; } });
}
// Ticket: the title line; Scratch: the request box
function focusTitle() { document.getElementById(st && !st.scratch ? 'cx-title' : 'cx-text')?.focus(); }
