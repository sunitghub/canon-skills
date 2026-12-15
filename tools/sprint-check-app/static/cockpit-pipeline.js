// t-3a58: the Cockpit's Factory > Pipeline tab. It lists one project's sprint pipeline (GET /api/pipeline, which runs tools/pipeline.sh,
// the one reader) and changes it (POST /api/pipeline): switch an optional node off, move a wrapup gate with its arrows, Reset. The
// page never builds the file: it sends an op and the board writes canon-config/pipeline.yaml from the ids the reader listed.
// Declarations only; initPipeline() is run by cockpit-main.js with the other modules' load-time code.
import { esc, escAttr, toast, cockpitConfirm } from './cockpit-core.js';
import { withBusy } from './busy.js';
import { getProjects } from './cockpit-projects.js';
import { showView } from './cockpit-views.js';
import { factoryProject, setFactoryProject } from './cockpit-factory.js';
import { TAG, MODES, CHEAP, label, progressCardHtml, skippedBy } from './sprint-progress-card.js';

const INLINE = new Set(['code-simplifier', 'code-reviewer', 'security-review', 'doc-audit']);   // run in your session, on its model
const FILE = 'canon-config/pipeline.yaml';
let pipePid = '', pipeData = null, pipeBusy = false, pipeGen = 0, focusAfter = '';
// t-51c6: "Preview a ticket": what a ticket's Lite or Manual option skips, read from each node's skip_on / only (pipeline.yaml, the one list).
// Display only: nothing here is saved or sent, and a project-level switch-off keeps its own wording.
let pipePrev = 'normal';
const CHEAP_LINE = 'Cheap path: Start, Plan and Approve plan are one step. Canon writes the criteria from your prompt; your one yes is the plan approval, still yours and still required.';
const prevBtn = ([k, v]) => `<button type="button" data-pl-prev="${k}" aria-pressed="${k === pipePrev}">${v}</button>`;
const prevManual = () => pipePrev === 'manual' || pipePrev === 'both';

const $ = id => document.getElementById(id);

// the dropdown is a view of the Factory project (cockpit-factory.js owns it, t-6276)
function pipePick() {
  const sel = $('fac-pipe-project'), projects = getProjects(), pid = factoryProject();
  sel.innerHTML = projects.map(p => `<option value="${escAttr(p.id)}">${esc(p.name)}</option>`).join('');
  sel.value = pid;
  const p = projects.find(x => x.id === pid);
  $('fac-pipe-proj').innerHTML = p
    ? `Project <b>${esc(p.name)}</b> · <code>${esc(p.path)}</code><span class="fac-proj-note">Any change to canon's defaults is saved in canon-config/ at the project root.</span>`
    : 'No projects yet. Add one from the Projects page.';
  return pid;
}

export async function loadPipeline(force) {
  const pid = pipePick();
  if (!pid) { renderEmpty(); return; }
  if (!force && pid === pipePid && pipeData) { render(pipeData); return; }
  const drawn = pid === pipePid && pipeData;   // a reload of the project on screen (a tab visit, after a refused write) keeps its card live
  pipePid = pid; const gen = ++pipeGen;
  if (!drawn) { pipeData = null; pipeLoading(pid); }   // t-2e36: nothing drawn from the last project's copy, and the wait is shown, until this reply lands
  let data;
  try {
    const r = await fetch('/api/pipeline?project=' + encodeURIComponent(pid));
    data = r.ok ? await r.json() : { ok: false, error: 'The board answered ' + r.status + '.' };
  } catch (e) { data = { ok: false, error: 'Could not reach the board: ' + String(e.message || e) }; }
  if (gen !== pipeGen) return;   // the project changed while this was loading
  pipeLoading('');
  pipeData = data; render(data);
}

// t-2e36: the card says it is loading (spinner and the project's name), is dimmed and takes no input until the reply for the
// project now picked is drawn. On Windows a load can take seconds; without this the last project's card stayed live under the new name.
function pipeLoading(pid) {
  const card = $('fac-pipe-card');
  if (!pid) { card.removeAttribute('aria-busy'); card.inert = false; return; }
  const p = getProjects().find(x => x.id === pid);
  card.setAttribute('aria-busy', 'true'); card.inert = true;
  $('fac-pipe-src').innerHTML = `<span class="spin" aria-hidden="true"></span>Loading ${esc(p ? p.name : pid)}\u2026`;
}

function renderEmpty() {
  pipeData = null;
  $('fac-pipe-rows').innerHTML = '';
  $('fac-pipe-cardprev').innerHTML = '';   // t-2755: a card for a project that is gone must not stay
  $('fac-pipe-src').innerHTML = '';
  $('fac-pipe-tpl').innerHTML = ''; $('fac-pipe-tpl-d').hidden = true;
  $('fac-pipe-why-t').hidden = true; $('fac-pipe-why').hidden = true;
  $('fac-pipe-reset').disabled = true;
  $('fac-pipe-yaml').textContent = '';
}

// t-1a01: a tier-gated node runs on high-risk sprints by default; a project switches it on for every sprint. The reviewer also says what it is for.
const REVIEWER_BLURB = 'A second fresh agent reads the change for quality, scope and your standards before the evaluator grades. It never blocks a close and adds a few minutes per sprint. Turn it on for shared or security-sensitive code, or when several people merge cloud work. The evaluator alone checks your acceptance criteria.';
function TIER_WHY(n) {
  const base = n.on ? 'Runs on every sprint: switched on for this project.' : 'Runs on high-risk sprints. Switch on to run it on every sprint.';
  return n.id === 'reviewer' ? base + ' ' + REVIEWER_BLURB : base;
}

function rowHtml(n, group) {
  const gi = group.indexOf(n.id);
  const tag = `<span class="pl-k ${n.kind === 'you' ? 'you' : n.kind === 'agent' ? 'agent' : ''}">${esc(TAG[n.kind] || n.kind)}</span>`;
  const mv = n.group === 'wrapup'
    ? `<span class="pl-mvs"><button type="button" class="pl-mv" data-pl-mv="${escAttr(n.id)}:-1" aria-label="Move ${escAttr(label(n.id))} up"${gi === 0 ? ' disabled' : ''}>&uarr;</button> <button type="button" class="pl-mv" data-pl-mv="${escAttr(n.id)}:1" aria-label="Move ${escAttr(label(n.id))} down"${gi === group.length - 1 ? ' disabled' : ''}>&darr;</button></span>`
    : '<span></span>';
  const sw = n.locked
    ? `<span class="pl-lock" tabindex="0" title="${escAttr(n.reason)}" aria-label="${escAttr(label(n.id))} is locked: ${escAttr(n.reason)}">locked &middot; why</span>`
    : `<button type="button" class="pl-sw" role="switch" data-pl-tg="${escAttr(n.id)}" aria-checked="${n.on}" aria-label="${escAttr(label(n.id))} runs"></button>`;
  const why = n.locked ? n.reason : n.tier_gated ? TIER_WHY(n) : (n.when ? 'Runs only when: ' + n.when : '');
  const sb = skippedBy(n, pipePrev), idle = n.only === 'manual' && !prevManual(), ro = n.id === 'eval' && prevManual();
  const fold = pipePrev === 'cheap' && (n.id === 'plan' || n.id === 'approve-plan') ? '<span class="pl-sk mn">folded into Start &middot; cheap path</span>' : '';
  const chips = fold + (sb ? `<span class="pl-sk${sb === 'Manual' ? ' mn' : ''}">skipped &middot; ${esc(sb)}</span>` : '')
    + (idle ? '<span class="pl-sk mn">Manual tickets only</span>' : '')
    + (ro ? '<span class="pl-sk mn">read-only audit &middot; Manual</span>' : '');
  const skipNote = n.skip_on && !sb ? `<span class="pl-w">Skipped on ${n.skip_on.split(',').map(o => o === 'lite' ? 'Lite' : o === 'light' ? 'Light check' : o === 'normal' ? 'normal-tier' : 'Manual').join(', ').replace(/, ([^,]*)$/, ' and $1')} tickets</span>` : '';
  const cheapNote = pipePrev === 'cheap' && n.id === 'start' ? `<span class="pl-w" data-pl-cheap>${esc(CHEAP_LINE)}</span>` : '';
  const evalNote = n.id === 'eval' ? `<span class="pl-w">${ro ? 'On a Manual ticket it runs nothing and writes no tests: it checks your record is fresh, has no failing step, and matches the diff and the acceptance.' : 'On a Manual ticket it becomes a read-only audit of your record.'}</span>` : '';
  const model = n.model
    ? `<span class="pl-w"><span class="pl-md" title="${escAttr(n.model.source)}" tabindex="0">model &middot; ${(n.model.agents && n.model.agents.length ? n.model.agents.map(a => `${esc(a.agent)} &middot; ${esc(a.name)}`).join('&ensp;') : esc(n.model.name))}</span> ${esc(n.model.source)};${n.id === 'eval' ? ' a Lite ticket runs it on the Lite evaluator pick, and' : ''} a ticket's <code>Gate model:</code> wins &middot; <button type="button" class="pl-link" data-pl-admin>change in Admin</button></span>`
    : INLINE.has(n.id) ? '<span class="pl-w">runs in your session &middot; session model</span>' : '';
  const swShown = sb && !n.locked ? `<button type="button" class="pl-sw" role="switch" aria-checked="false" disabled aria-label="${escAttr(label(n.id))} is skipped on this ticket"></button>` : sw;
  return `<div class="pl-row${n.on ? '' : ' off'}${n.group === 'wrapup' ? ' sub' : ''}${sb ? ' skp' : ''}${idle ? ' idle' : ''}" data-pl-row="${escAttr(n.id)}"><span>${tag}</span><div><span class="pl-n">${esc(label(n.id))}</span>${chips}${why ? `<span class="pl-w">${esc(why)}</span>` : ''}${skipNote}${cheapNote}${evalNote}${model}</div>${mv}${swShown}</div>`;
}

// t-2087: the templates are a row of choices under the heading, each with its blurb. The board owns the list and what each one
// switches off; the page only names the pick. No choice is checked when the state matches no template (custom).
// t-e7f6 (t-7a51 part 1): each card is one short line; each template's why (the figures) sits behind "Why these three?".
let pipeWhy = false, lightWhy = false;   // t-6027: "How canon decides" open or shut
function showLightWhy(open) {
  lightWhy = open;
  $('fac-pipe-light-why-t').setAttribute('aria-expanded', String(open));
  $('fac-pipe-light-why').hidden = !open;
}
function tplWhy(d) {
  return (d.templates || []).map(t => `<p><b>${esc(t.name)}.</b> ${esc(t.why || '')}</p>`).join('');
}
function showWhy(open) {
  pipeWhy = open;
  const b = $('fac-pipe-why-t');
  b.setAttribute('aria-expanded', String(open)); b.textContent = open ? 'Hide why' : 'Why these three?';
  $('fac-pipe-why').hidden = !open;
}
function tplPicker(d) {
  return (d.templates || []).map(t => `<label class="pl-tpl-o"><input type="radio" name="fac-pipe-tpl" value="${escAttr(t.id)}"${t.id === d.template ? ' checked' : ''}>`
    + `<span class="pl-tpl-n">${esc(t.name)}</span><span class="pl-tpl-b">${esc(t.blurb)}</span></label>`).join('');
}

async function pickTemplate(sel) {
  if (!pipeData || !pipeData.ok) return;
  if (pipeBusy) { render(pipeData); return; }   // a keyboard pick during a save is dropped: show the saved state again
  const id = sel.value, t = (pipeData.templates || []).find(x => x.id === id);
  if (!t || id === pipeData.template) return;
  send({ op: 'template', id }, `${t.name}: saved in ${FILE}.`, '[name="fac-pipe-tpl"]:checked', t);
}

// t-2087: nothing is saved straight away when the change picks a template or would create the file: a confirm says what is
// written and how to share it; Cancel sends nothing and redraws the project's state (the switch, arrow or choice goes back).
// t-89b1: the write runs inside the confirm (its OK button spins until the board answers), or, when nothing is confirmed,
// under withBusy on the control that started it.
function confirmWrite(body, t, action, ctl) {
  const share = `It is saved in ${FILE}; commit it so teammates and cloud sessions use it.`;
  if (t) return cockpitConfirm({ title: `Use ${t.name}?`, okLabel: `Use ${t.name}`, focusCancel: true, code: `git add ${FILE}`, action,
    body: (pipeData.template === '' ? `This replaces the project's own pipeline changes with ${t.name}. ` : '') + share });
  if (pipeData.exists || body.op === 'reset') return (ctl ? withBusy(ctl, '', action) : action()).then(() => true);
  return cockpitConfirm({ title: 'Save the pipeline?', okLabel: 'Save', code: `git add ${FILE}`, body: `This change creates ${FILE}. ${share}`, action });
}

function render(d) {
  if (pipePrev === 'cheap' && d.light !== 'on') pipePrev = 'normal';   // t-62a2: the cheap preview needs the light check
  $('fac-pipe-prev-seg').innerHTML = [...MODES, ...(d.ok && d.light === 'on' ? [CHEAP] : [])].map(prevBtn).join('');
  $('fac-pipe-light-cheap').hidden = !(d.ok && d.light === 'on');
  const rows = $('fac-pipe-rows'), src = $('fac-pipe-src'), reset = $('fac-pipe-reset'), yaml = $('fac-pipe-yaml'), sum = $('fac-pipe-file-sum');
  reset.disabled = !(d.can_reset && (d.changed || !d.ok));
  if (d.exists && !d.ok) reset.disabled = !d.can_reset;
  yaml.textContent = d.exists && d.text ? d.text : 'extends: canon-default\n# a change adds only what differs, for example:\n# off: [mutation-test]\n# wrapup-order: [doc-audit, code-reviewer, code-simplifier]\n';
  sum.textContent = d.exists ? 'The file in canon-config/' : 'The file a first change would write';
  $('fac-pipe-cardprev').innerHTML = '';   // t-2755: cleared first, so an unreadable file never leaves the last project's card
  $('fac-pipe-tpl').innerHTML = ''; $('fac-pipe-tpl-d').hidden = true;   // t-2087: an unreadable file shows no choices
  $('fac-pipe-why-t').hidden = true; $('fac-pipe-why').hidden = true; $('fac-pipe-why').innerHTML = '';
  $('fac-pipe-light-box').hidden = true;   // t-6027: shown only for a readable project
  $('fac-pipe-commit').hidden = true; $('fac-pipe-steps-n').textContent = 'Steps and gates'; $('fac-pipe-steps-sum').textContent = '';
  if (!d.ok) {
    stepsForced = !$('fac-pipe-steps').open; $('fac-pipe-steps').open = true;   // t-323f: the error sits where the rows go; not the person's choice
    src.innerHTML = d.exists ? `Using: <b>${FILE}</b> (not readable)` : '';
    rows.innerHTML = `<div class="pl-row pl-err"><span></span><div><span class="pl-n">${esc(d.error || 'The pipeline could not be read.')}</span><span class="pl-w">Fix or remove ${FILE}, or press Reset to rewrite it as canon's default.</span></div><span></span><span></span></div>`;
    return;
  }
  // t-e7f6: what the project uses, on the heading row (mockup): the file and its template, or canon's default with no file yet
  const tn = ((d.templates || []).find(t => t.id === d.template) || {}).name;
  // t-323f: the light check is a change too: never "no changes" beside a file that turns it on
  const said = [tn || 'your changes', d.light === 'on' ? 'light check on' : d.changed ? '' : 'no changes'].filter(Boolean).join(d.light === 'on' ? ' \u00b7 ' : ', ');
  src.innerHTML = d.exists ? `Using: <b>${FILE}</b> (${esc(said)})` : `Using: <b>canon&rsquo;s default</b> (no project file)`;
  $('fac-pipe-tpl').innerHTML = tplPicker(d);
  $('fac-pipe-why').innerHTML = tplWhy(d); $('fac-pipe-why-t').hidden = !(d.templates || []).length; showWhy(pipeWhy);
  $('fac-pipe-tpl-d').hidden = d.template !== '';   // custom: no choice is checked, this line says why
  $('fac-pipe-light-box').hidden = false; $('fac-pipe-light').checked = d.light === 'on'; showLightWhy(lightWhy);   // t-6027
  $('fac-pipe-commit').hidden = !(d.exists && d.committed === false);   // t-323f
  const off = d.nodes.filter(n => n.on === false).length;
  $('fac-pipe-steps-n').textContent = `Steps and gates (${d.nodes.length})`;
  $('fac-pipe-steps-sum').textContent = [d.exists ? tn || 'your changes' : "canon's default", `light check ${d.light === 'on' ? 'on' : 'off'}`,
    `${off} gate${off === 1 ? '' : 's'} off`].join(' \u00b7 ');
  const group = d.nodes.filter(n => n.group === 'wrapup').map(n => n.id);
  rows.innerHTML = d.nodes.map(n => rowHtml(n, group)).join('');
  $('fac-pipe-cardprev').innerHTML = progressCardHtml(d.nodes, pipePrev);   // t-2755: the same nodes, drawn as a ticket's Sprint progress card
  if (focusAfter) {
    const el = rows.querySelector(focusAfter) || $('fac-pipe-tpl').querySelector(focusAfter) || $('fac-pipe-light-box').querySelector(focusAfter);   // t-2087: the template choices; t-6027: the light check
    // an arrow that has reached the end is disabled now: keep focus in the row's other arrow, or the row itself
    (el && !el.disabled ? el : rows.querySelector('[data-pl-row] button:not(:disabled)'))?.focus();
    focusAfter = '';
  }
}

async function send(body, okMsg, focusSel, tpl, ctl) {
  if (pipeBusy || !pipePid) return;
  const pid = pipePid;
  let res = null;
  const post = async () => {
    if (pipeBusy || pid !== pipePid) return;   // the confirm waited: another change may have started, or the project changed
    pipeBusy = true; $('fac-pipe-card').classList.add('pl-busy'); focusAfter = focusSel || '';
    try {
      const r = await fetch('/api/pipeline?project=' + encodeURIComponent(pid), { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
      res = await r.json().catch(() => null);
      if (!res) res = { ok: false, error: 'The board answered ' + r.status + '.' };
    } catch (e) { res = { ok: false, error: 'Could not reach the board: ' + String(e.message || e) }; }
    pipeBusy = false; $('fac-pipe-card').classList.remove('pl-busy');
  };
  if (!(await confirmWrite(body, tpl, post, ctl))) { if (pipeData) render(pipeData); return; }   // null: another project is loading
  if (!res || pid !== pipePid) return;   // nothing was sent, or the project changed meanwhile
  if (res.ok) {
    pipeData = res; render(res); toast(okMsg);
  } else {
    toast(res.error || 'The change was refused.');
    focusAfter = ''; loadPipeline(true);   // show what is really on disk
  }
}

const STEPS_KEY = 'canon-pipeline-steps-open';   // t-323f: the section's open state, per browser
let stepsForced = false;   // the page opened it to show an error: that toggle is not stored (reviewer, t-323f)
export function initPipeline() {
  document.addEventListener('DOMContentLoaded', () => {
    $('fac-pipe-project').addEventListener('change', e => setFactoryProject(e.target.value));
    try { $('fac-pipe-steps').open = localStorage.getItem(STEPS_KEY) === '1'; } catch {}
    $('fac-pipe-steps').addEventListener('toggle', () => {
      if (stepsForced) { stepsForced = false; return; }
      try { localStorage.setItem(STEPS_KEY, $('fac-pipe-steps').open ? '1' : '0'); } catch {}
    });
    $('fac-pipe-reset').addEventListener('click', () => send({ op: 'reset' }, "Reset: canon-config/pipeline.yaml now holds canon's default.", '', null, $('fac-pipe-reset')));
    $('fac-pipe-tpl').addEventListener('change', e => { if (e.target.name === 'fac-pipe-tpl') pickTemplate(e.target); });
    $('fac-pipe-why-t').addEventListener('click', () => showWhy(!pipeWhy));
    $('fac-pipe-light-why-t').addEventListener('click', () => showLightWhy(!lightWhy));
    // t-6027: the project's light check; a tick that would create the file asks first (confirmWrite); Cancel or a refusal redraws the saved state
    $('fac-pipe-light').addEventListener('change', e => {
      const cb = e.target;
      if (!pipeData || !pipeData.ok || pipeBusy) { if (pipeData) render(pipeData); return; }
      const on = cb.checked;
      send({ op: 'light', on }, `Light check: ${on ? 'on' : 'off'}, saved in ${FILE}.`, '#fac-pipe-light', null, cb);
    });
    $('fac-pipe-prev').innerHTML = '<span class="pl-prev-k">Preview a ticket</span><span class="pl-prev-seg" id="fac-pipe-prev-seg">'
      + MODES.map(prevBtn).join('')
      + '</span><span class="pl-prev-h">Lite and Manual are set per ticket (New Ticket, Options). They only skip optional gates: a gate this project switched off stays off, and locked rows always run. Nothing here saves the preview.</span>';
    $('fac-pipe-prev').addEventListener('click', e => {
      const b = e.target.closest('[data-pl-prev]'); if (!b) return;
      pipePrev = b.dataset.plPrev;
      $('fac-pipe-prev').querySelectorAll('[data-pl-prev]').forEach(x => x.setAttribute('aria-pressed', String(x === b)));
      if (pipeData && pipeData.ok) render(pipeData);
    });
    $('fac-pipe-rows').addEventListener('click', e => {
      if (e.target.closest('[data-pl-admin]')) { showView('admin'); return; }   // the models are Admin's: this page only shows them
      const tg = e.target.closest('[data-pl-tg]');
      if (tg && pipeData && pipeData.nodes) {
        const id = tg.dataset.plTg, n = pipeData.nodes.find(x => x.id === id);
        if (n) send({ op: 'toggle', id, on: !n.on }, n.on ? `${label(id)} removed: saved in ${FILE}.` : `${label(id)} runs again: saved in ${FILE}.`, `[data-pl-tg="${CSS.escape(id)}"]`, null, tg);
        return;
      }
      const mv = e.target.closest('[data-pl-mv]');
      if (mv && pipeData && pipeData.nodes) {
        const [id, dir] = mv.dataset.plMv.split(':'), ids = pipeData.nodes.filter(n => n.group === 'wrapup').map(n => n.id), i = ids.indexOf(id), j = i + Number(dir);
        if (i < 0 || j < 0 || j >= ids.length) return;
        [ids[i], ids[j]] = [ids[j], ids[i]];
        send({ op: 'order', wrapup: ids }, `Wrapup order saved in ${FILE}.`, `[data-pl-mv="${CSS.escape(id)}:${dir}"]`, null, mv);
      }
    });
  });
}
