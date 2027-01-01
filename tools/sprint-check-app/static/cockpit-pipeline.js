// t-3a58: the Cockpit's Factory > Pipeline tab. It lists one project's sprint pipeline (GET /api/pipeline, which runs tools/pipeline.sh,
// the one reader) and changes it (POST /api/pipeline): switch an optional node off, move a wrapup gate with its arrows, Reset. The
// page never builds the file: it sends an op and the board writes canon-config/pipeline.yaml from the ids the reader listed.
// t-84b1: the project file names a Model tier (extends: <tier>); the page follows it and says, per row, what the tier fixed.
// Declarations only; initPipeline() is run by cockpit-main.js with the other modules' load-time code.
import { esc, escAttr, toast, cockpitConfirm, IS_DESKTOP } from './cockpit-core.js';
import { withBusy } from './busy.js';
import { getProjects } from './cockpit-projects.js';
import { showView } from './cockpit-views.js';
import { factoryProject, setFactoryProject } from './cockpit-factory.js';
import { TAG, MODES, label, progressCardHtml, skippedBy } from './sprint-progress-card.js';

const INLINE = new Set(['code-simplifier', 'code-reviewer', 'security-review', 'doc-audit']);   // run in your session, on its model
const FILE = 'canon-config/pipeline.yaml';
let pipePid = '', pipeData = null, pipeBusy = false, pipeGen = 0, focusAfter = '', tierName = '';
// t-51c6: "Preview a ticket": what a ticket's Manual option skips, read from each node's skip_on / only (pipeline.yaml, the one list).
// Display only: nothing here is saved or sent, and a project-level switch-off keeps its own wording.
let pipePrev = 'normal';
const prevBtn = ([k, v]) => `<button type="button" data-pl-prev="${k}" aria-pressed="${k === pipePrev}">${v}</button>`;
const prevManual = () => pipePrev === 'manual';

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

// t-836a: the rules canon checks (GET /api/pipeline's `rules`, the table `sprint rules` prints). Read only: no switch, button or input.
function renderRules(rules) {
  $('fac-pipe-rules').hidden = !rules.length;
  $('fac-pipe-rule-rows').innerHTML = rules.map(r => `<div class="pl-rule" data-pl-rule="${escAttr(r.id)}"><div class="pl-rule-at">${esc(r.nodes.length ? r.nodes.map(checkName).join(', ') : 'Session')}</div><div><span class="pl-n">${esc(r.id)}</span><span class="pl-w">${esc(r.does)}</span><span class="pl-w">Checked: ${esc(r.when)}</span></div></div>`).join('');
}

function renderEmpty() {
  renderRules([]);
  pipeData = null;
  $('fac-pipe-rows').innerHTML = '';
  $('fac-pipe-cardprev').innerHTML = '';   // t-2755: a card for a project that is gone must not stay
  $('fac-pipe-src').innerHTML = '';
  $('fac-pipe-follow').innerHTML = '';
  $('fac-pipe-reset').disabled = true;
  $('fac-pipe-yaml').textContent = '';
}

// t-1d4a: what a check does on a sprint, one rule for this page's chips and Admin > Model tiers' check list: always (locked), high-risk (tier-gated
// and not switched on: it runs on high-risk sprints only), on, or off. A check is any node that is neither a You row nor a locked step.
export const checkState = n => n.locked ? 'always' : n.tier_gated && !n.on ? 'high-risk' : n.on ? 'on' : 'off';
export const isCheck = n => n.kind !== 'you' && !(n.kind === 'step' && n.locked);
export const checkName = id => { const l = label(id); return l !== id ? l : id.charAt(0).toUpperCase() + id.slice(1).replace(/-/g, ' '); };

// t-1a01: a tier-gated node runs on high-risk sprints by default; a project switches it on for every sprint. The reviewer also says what it is for.
const REVIEWER_BLURB = 'A second fresh agent reads the change for quality, scope and your standards before the evaluator grades. It never blocks a close and adds a few minutes per sprint. Turn it on for shared or security-sensitive code, or when several people merge cloud work. The evaluator alone checks your acceptance criteria.';
function TIER_WHY(n) {
  const base = n.on ? 'Runs on every sprint: switched on for this project.' : 'Runs on high-risk sprints. Switch on to run it on every sprint.';
  return n.id === 'reviewer' ? base + ' ' + REVIEWER_BLURB : base;
}

// t-84b1: a node the tier fixes (Max and Checker ≠ builder lock the spec check and the reviewer on): the page offers no switch
const TIER_SET_WHY = n => `The ${tierName} tier ${n.on ? 'runs' : 'skips'} this on every sprint, so it has no switch here. Change the tier in Admin > Model tiers, then Reset.`;

function rowHtml(n, group) {
  const gi = group.indexOf(n.id);
  const tag = `<span class="pl-k ${n.kind === 'you' ? 'you' : n.kind === 'agent' ? 'agent' : ''}">${esc(TAG[n.kind] || n.kind)}</span>`;
  const mv = n.group === 'wrapup'
    ? `<span class="pl-mvs"><button type="button" class="pl-mv" data-pl-mv="${escAttr(n.id)}:-1" aria-label="Move ${escAttr(label(n.id))} up"${gi === 0 ? ' disabled' : ''}>&uarr;</button> <button type="button" class="pl-mv" data-pl-mv="${escAttr(n.id)}:1" aria-label="Move ${escAttr(label(n.id))} down"${gi === group.length - 1 ? ' disabled' : ''}>&darr;</button></span>`
    : '<span></span>';
  const byTier = n.by === 'tier';
  const sw = byTier
    ? `<span class="pl-set" tabindex="0" title="${escAttr(TIER_SET_WHY(n))}" aria-label="${escAttr(label(n.id))} is set by the ${escAttr(tierName)} tier: ${n.on ? 'on' : 'off'}">set by ${esc(tierName)} &middot; ${n.on ? 'on' : 'off'}</span>`
    : n.locked
    ? `<span class="pl-lock" tabindex="0" title="${escAttr(n.reason)}" aria-label="${escAttr(label(n.id))} is locked: ${escAttr(n.reason)}">locked &middot; why</span>`
    : `<button type="button" class="pl-sw" role="switch" data-pl-tg="${escAttr(n.id)}" aria-checked="${n.on}" aria-label="${escAttr(label(n.id))} runs"></button>`;
  const why = n.locked ? n.reason : byTier ? TIER_SET_WHY(n) : n.tier_off ? `The ${tierName} tier turns this off by default. Switch on to run it.` : n.tier_gated ? TIER_WHY(n) : (n.when ? 'Runs only when: ' + n.when : '');
  const sb = skippedBy(n, pipePrev), idle = n.only === 'manual' && !prevManual(), ro = n.id === 'eval' && prevManual();
  const gated = checkState(n) === 'high-risk' && !byTier;   // t-4cf5: off here, yet it runs on high-risk sprints: not struck, as the Sprint progress card shows it
  const chips = (gated ? '<span class="pl-sk hr">high-risk only</span>' : '') + (sb ? `<span class="pl-sk${sb === 'Manual' ? ' mn' : ''}">skipped &middot; ${esc(sb)}</span>` : '')
    + (idle ? '<span class="pl-sk mn">Manual tickets only</span>' : '')
    + (ro ? '<span class="pl-sk mn">read-only audit &middot; Manual</span>' : '');
  const skipNote = n.skip_on && !sb ? `<span class="pl-w">Skipped on ${n.skip_on.split(',').map(o => o === 'light' ? 'Light check' : o === 'normal' ? 'normal-tier' : 'Manual').join(', ').replace(/, ([^,]*)$/, ' and $1')} tickets</span>` : '';
  const evalNote = n.id === 'eval' ? `<span class="pl-w">${ro ? 'On a Manual ticket it runs nothing and writes no tests: it checks your record is fresh, has no failing step, and matches the diff and the acceptance.' : 'On a Manual ticket it becomes a read-only audit of your record.'}</span>` : '';
  const model = n.model
    ? `<span class="pl-w"><span class="pl-md" title="${escAttr(n.model.source)}" tabindex="0">model &middot; ${(n.model.agents && n.model.agents.length ? n.model.agents.map(a => `${esc(a.agent)}: ${esc(a.name)}`).join(' &middot; ') : esc(n.model.name))}</span> ${esc(n.model.source)}; a ticket's <code>Gate model:</code> wins &middot; <button type="button" class="pl-link" data-pl-admin>change in Admin</button></span>`
    : INLINE.has(n.id) ? '<span class="pl-w">runs in your session &middot; session model</span>' : '';
  const swShown = sb && !n.locked && !byTier ? `<button type="button" class="pl-sw" role="switch" aria-checked="false" disabled aria-label="${escAttr(label(n.id))} is skipped on this ticket"></button>` : sw;
  return `<div class="pl-row${n.on || gated ? '' : ' off'}${n.group === 'wrapup' ? ' sub' : ''}${sb ? ' skp' : ''}${idle ? ' idle' : ''}" data-pl-row="${escAttr(n.id)}"><span>${tag}</span><div><span class="pl-n">${esc(label(n.id))}</span>${chips}${why ? `<span class="pl-w">${esc(why)}</span>` : ''}${skipNote}${evalNote}${model}</div>${mv}${swShown}</div>`;
}

// t-2087: nothing is saved straight away when the change would create the file: a confirm says what is written and how to share it;
// Cancel sends nothing and redraws the project's state (the switch or arrow goes back). t-89b1: the write runs inside the confirm
// (its OK button spins until the board answers), or, when nothing is confirmed, under withBusy on the control that started it.
function confirmWrite(body, action, ctl) {
  const share = `It is saved in ${FILE}; commit it so teammates and cloud sessions use it.`;
  if (pipeData.exists || body.op === 'reset') return (ctl ? withBusy(ctl, '', action) : action()).then(() => true);
  return cockpitConfirm({ title: 'Save the pipeline?', okLabel: 'Save', code: `git add ${FILE}`, body: `This change creates ${FILE}, naming the ${tierName} tier. ${share}`, action });
}

function render(d) {
  $('fac-pipe-prev-seg').innerHTML = MODES.map(prevBtn).join('');
  const rows = $('fac-pipe-rows'), src = $('fac-pipe-src'), reset = $('fac-pipe-reset'), yaml = $('fac-pipe-yaml'), sum = $('fac-pipe-file-sum');
  reset.disabled = !(d.can_reset && (d.changed || !d.ok));
  if (d.exists && !d.ok) reset.disabled = !d.can_reset;
  tierName = d.tier_name || d.tier || '';
  yaml.textContent = d.exists && d.text ? d.text : `extends: ${d.tier || 'balanced'}\n# a change adds only what differs, for example:\n# off: [mutation-test]\n# wrapup-order: [doc-audit, code-reviewer, code-simplifier]\n`;
  sum.textContent = d.exists ? 'The file in canon-config/' : 'The file a first change would write';
  $('fac-pipe-cardprev').innerHTML = '';   // t-2755: cleared first, so an unreadable file never leaves the last project's card
  renderRules(d.rules || []);   // canon's own table, so it draws also beside an unreadable project file
  $('fac-pipe-follow').innerHTML = '';   // an unreadable file says nothing of a tier
  $('fac-pipe-use').hidden = true;
  $('fac-pipe-commit').hidden = true; $('fac-pipe-steps-n').textContent = 'Steps and gates'; $('fac-pipe-steps-sum').textContent = '';
  if (!d.ok) {
    stepsForced = !$('fac-pipe-steps').open; $('fac-pipe-steps').open = true;   // t-323f: the error sits where the rows go; not the person's choice
    src.innerHTML = d.exists ? `Using: <b>${FILE}</b> (not readable)` : '';
    rows.innerHTML = `<div class="pl-row pl-err"><span></span><div><span class="pl-n">${esc(d.error || 'The pipeline could not be read.')}</span><span class="pl-w">Fix or remove ${FILE}, or press Reset to rewrite it as canon's default.</span></div><span></span><span></span></div>`;
    return;
  }
  // t-84b1: the heading row names the file or canon's default; the follow line says which Model tier the checks come from
  src.innerHTML = d.exists ? `Using: <b>${FILE}</b> (${esc(tierName)} tier${d.changed ? ', your changes' : ''})` : `Using: <b>your Model tier</b> (no project file)`;
  // t-90c6: a project with no switch of its own runs the Model tier; its file decides the checks once a check is switched here
  const utier = esc(d.user_tier_name || d.user_tier || '');
  // t-114e: the wording keys on untouched (no switch of its own), not on the two tiers agreeing: a file with switches that names the Model tier is not "nothing written"
  const tierOf = d.untouched ? `Follows your Model tier: <b>${esc(tierName)}</b>`
    : d.follows ? `This project's file names <b>${esc(tierName)}</b>, the same as your Model tier.`
    : `This project's file decides its checks: <b>${esc(tierName)}</b> (you changed it here). Your Model tier, <b>${utier}</b>, picks the models.`;
  $('fac-pipe-follow').innerHTML = tierOf + `<span class="pl-fnote">${d.untouched
    ? 'Switch a check below and this project&rsquo;s file is written, naming this tier and your change, so the same checks run on every machine and in CI.'
    : 'The project file names the tier, so the same checks run on every machine and in CI.'}</span>`;
  const use = $('fac-pipe-use');
  use.hidden = d.follows; use.textContent = `Use ${d.user_tier_name || d.user_tier || ''} for this project`;
  reset.disabled = !(d.can_reset && (d.changed || !d.follows));
  $('fac-pipe-commit').hidden = !(d.exists && d.committed === false);   // t-323f
  const off = d.nodes.filter(n => n.on === false).length;
  $('fac-pipe-steps-n').textContent = `Steps and gates (${d.nodes.length})`;
  $('fac-pipe-steps-sum').textContent = [`${tierName} tier`, `light check ${d.light === 'on' ? 'on' : 'off'}`,
    `${off} gate${off === 1 ? '' : 's'} off`].join(' \u00b7 ');
  const group = d.nodes.filter(n => n.group === 'wrapup').map(n => n.id);
  rows.innerHTML = d.nodes.map(n => rowHtml(n, group)).join('');
  $('fac-pipe-cardprev').innerHTML = progressCardHtml(d.nodes.map(n => n.tier_off && !n.on ? { ...n, off_by: tierName } : n), pipePrev);   // t-84b1: a tier-off node is struck with the tier's name   // t-2755: the same nodes, drawn as a ticket's Sprint progress card
  if (focusAfter) {
    const el = rows.querySelector(focusAfter);
    // an arrow that has reached the end is disabled now: keep focus in the row's other arrow, or the row itself
    (el && !el.disabled ? el : rows.querySelector('[data-pl-row] button:not(:disabled)'))?.focus();
    focusAfter = '';
  }
}

async function send(body, okMsg, focusSel, ctl) {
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
  if (!(await confirmWrite(body, post, ctl))) { if (pipeData) render(pipeData); return; }   // null: another project is loading
  if (!res || pid !== pipePid) return;   // nothing was sent, or the project changed meanwhile
  if (res.ok) {
    pipeData = res; render(res);
    toast(Array.isArray(res.dropped) && res.dropped.length ? `${okMsg} Dropped, the tier fixes ${res.dropped.length === 1 ? 'it' : 'them'}: ${res.dropped.join(', ')}.` : okMsg);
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
    $('fac-pipe-reset').addEventListener('click', () => send({ op: 'reset' }, `Reset: ${FILE} now names your Model tier.`, '', $('fac-pipe-reset')));
    $('fac-pipe-use').addEventListener('click', () => send({ op: 'use-tier' }, `${FILE} now names your Model tier.`, '', $('fac-pipe-use')));
    $('fac-pipe-prev').innerHTML = '<span class="pl-prev-k">Preview a ticket</span><span class="pl-prev-seg" id="fac-pipe-prev-seg">'
      + MODES.map(prevBtn).join('')
      + '</span><span class="pl-prev-h">Manual is set per ticket (New Ticket, Options). It only skips optional gates: a gate this project switched off stays off, and locked rows always run. Nothing here saves the preview.</span>';
    $('fac-pipe-prev').addEventListener('click', e => {
      const b = e.target.closest('[data-pl-prev]'); if (!b) return;
      pipePrev = b.dataset.plPrev;
      $('fac-pipe-prev').querySelectorAll('[data-pl-prev]').forEach(x => x.setAttribute('aria-pressed', String(x === b)));
      if (pipeData && pipeData.ok) render(pipeData);
    });
    $('fac-pipe-rows').addEventListener('click', e => {
      if (e.target.closest('[data-pl-admin]')) {   // the models are Admin's: this page only shows them
        // t-beed: the desktop app keeps Model tiers as a Settings page and shows no Admin view (the shell listens; no import: it imports this file)
        if (IS_DESKTOP) document.dispatchEvent(new CustomEvent('canon-open-settings', { detail: { page: 'tiers' } }));
        else showView('admin');
        return;
      }
      const tg = e.target.closest('[data-pl-tg]');
      if (tg && pipeData && pipeData.nodes) {
        const id = tg.dataset.plTg, n = pipeData.nodes.find(x => x.id === id);
        if (n) send({ op: 'toggle', id, on: !n.on }, n.on ? `${label(id)} removed: saved in ${FILE}.` : `${label(id)} runs again: saved in ${FILE}.`, `[data-pl-tg="${CSS.escape(id)}"]`, tg);
        return;
      }
      const mv = e.target.closest('[data-pl-mv]');
      if (mv && pipeData && pipeData.nodes) {
        const [id, dir] = mv.dataset.plMv.split(':'), ids = pipeData.nodes.filter(n => n.group === 'wrapup').map(n => n.id), i = ids.indexOf(id), j = i + Number(dir);
        if (i < 0 || j < 0 || j >= ids.length) return;
        [ids[i], ids[j]] = [ids[j], ids[i]];
        send({ op: 'order', wrapup: ids }, `Wrapup order saved in ${FILE}.`, `[data-pl-mv="${CSS.escape(id)}:${dir}"]`, mv);
      }
    });
  });
}
