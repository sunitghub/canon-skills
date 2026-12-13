// The steps runner (t-acb7, restyled t-7329): one owner for a multi-step job shown as a summary, a progress bar and a card per step.
// Pure logic and DOM building; the caller supplies the dialog (board-github.js's updateDialog), so a node suite runs it with no browser.
//
// job = { steps: [{ title, run(ctx) -> { ok, detail, subtitle?, items?, warn?, mark?, expanded? } | Promise, confirm?, pause?, readonly?, skip?(ctx), icon? }],
//         confirmWith?(ctx) -> { text, ok } }
// Default is run-through: step 1 to N with no prompt between steps. The only stops are a failed step, a step marked
// `confirm: true` (all of them are listed and asked ONCE, before anything runs), `pause: true` (opt-in, asked before that step),
// and Stop. A step that throws is a failed step: its message is the detail, never a normal result.
// t-7329: a leading run of `readonly: true` steps (they change nothing and run no PR code) runs BEFORE that one ask, so the ask can be built
// from what they found (`confirmWith`); `skip(ctx)` is read at the ask (a skipped step is not drawn and not counted); `ctx.set({subtitle,
// detail, items})` updates the running step's card live.
//
// ui = { update(state), ask(text, { ok }) -> Promise<boolean>, stopped() -> boolean }

export async function runSteps(job, ui) {
  const steps = job.steps.map(s => ({ title: s.title, status: 'pending', detail: '', subtitle: '', icon: s.icon || '', items: [], expanded: false }));
  const state = { steps, done: 0, total: steps.length, status: 'running' };
  const sync = () => {
    state.total = steps.filter(s => s.status !== 'skipped').length;
    state.done = steps.filter(s => s.status === 'done' || s.status === 'warn').length;
  };
  const push = () => { sync(); ui.update(state); };
  const finish = status => { state.status = status; push(); return state; };
  const ctxFor = i => ({ index: i, steps, set: f => { Object.assign(steps[i], pick(f)); push(); } });
  const runOne = async i => {
    steps[i].status = 'running'; push();
    let r;
    try { r = await job.steps[i].run(ctxFor(i)); }
    catch (e) { r = { ok: false, detail: String((e && e.message) || e) }; }
    Object.assign(steps[i], pick(r || {}));
    if (!r || r.ok !== true) { steps[i].status = 'failed'; steps[i].expanded = true; return false; }
    steps[i].status = r.mark === 'failed' ? 'failed' : r.warn ? 'warn' : 'done';   // mark:'failed' is a finding the run goes on past (an evaluator that failed is shown, not a stop)
    push();
    return true;
  };
  let i = 0;
  while (i < job.steps.length && job.steps[i].readonly) {
    if (!(await runOne(i))) return finish('failed');
    i++;
    if (ui.stopped()) return finish('stopped');
  }
  for (let k = i; k < job.steps.length; k++) if (job.steps[k].skip && job.steps[k].skip(ctxFor(k))) steps[k].status = 'skipped';
  const sure = job.steps.filter((s, k) => k >= i && s.confirm && steps[k].status !== 'skipped').map(s => s.title);
  if (sure.length) {
    const w = job.confirmWith ? job.confirmWith(ctxFor(i)) : { text: `This will: ${sure.join('; ')}.` };
    push();
    if (!(job.auto && job.auto(ctxFor(i))) && !(await ui.ask(w.text, { ok: w.ok }))) return finish('cancelled');   // auto(): the person said to go on without asking when the findings are clean
  }
  for (; i < job.steps.length; i++) {
    const s = job.steps[i];
    if (steps[i].status === 'skipped') continue;
    if (s.pause && !(await ui.ask(`Continue with: ${s.title}?`, {}))) return finish('cancelled');
    if (!(await runOne(i))) return finish('failed');
    if (ui.stopped()) return finish('stopped');
  }
  return finish('done');
}

// Only the card fields a step may set (a step's result is data, never a place to overwrite status).
function pick(f) {
  const o = {};
  if (typeof f.detail === 'string') o.detail = f.detail;
  if (typeof f.subtitle === 'string') o.subtitle = f.subtitle;
  if (Array.isArray(f.items)) o.items = f.items;
  if (typeof f.expanded === 'boolean') o.expanded = f.expanded;
  return o;
}

const MARK = { done: '✓', running: '…', pending: '·', failed: '✗', skipped: '–', warn: '!' };
const CHIP = { done: 'Completed', running: 'Running', pending: 'Pending', failed: 'Failed', skipped: 'Skipped', warn: 'Needs you' };

// state -> a node for the dialog's table slot. Every text goes in as textContent: details, file names and item titles come from
// tkt, git and a cloud branch. A card's open state lives in `state` (step.expanded), so a re-render keeps it (C3).
export function stepsNode(state, doc = document) {
  const el = (tag, cls, text) => { const e = doc.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  const node = el('div', 'gh-run'), bar = el('div', 'gh-run-bar'), fill = el('i'), list = el('ol', 'gh-run-list');
  const total = state.total, done = state.done, pct = total ? Math.round(100 * done / total) : 0;
  bar.setAttribute('role', 'progressbar'); bar.setAttribute('aria-valuemin', '0');
  bar.setAttribute('aria-valuemax', String(total)); bar.setAttribute('aria-valuenow', String(done));
  fill.style.width = `${pct}%`;
  bar.append(fill);
  const count = el('p', 'gh-run-count');
  count.append(el('span', '', `${done} of ${total} completed`), el('span', 'gh-run-pct', `${pct}%`));
  state.steps.forEach((s, n) => {
    if (s.status === 'skipped') return;   // t-7329: a step that does not apply is not shown
    const li = el('li', `gh-run-step gh-run-${s.status}`), head = el('div', 'gh-run-head');
    const icon = el('b', 'gh-run-icon', s.icon || MARK[s.status] || '·');
    icon.setAttribute('aria-hidden', 'true');
    const text = el('div', 'gh-run-text');
    text.append(el('span', 'gh-run-title', s.title));
    if (s.subtitle) text.append(el('span', 'gh-run-sub', s.subtitle));
    const chip = el('span', 'gh-run-chip', CHIP[s.status] || 'Pending');
    head.append(icon, text, chip);
    const body = el('div', 'gh-run-body');
    const hasBody = !!(s.detail || (s.items && s.items.length));
    for (const it of s.items || []) {
      const row = el('div', `gh-run-item gh-run-item-${it.status || 'done'}`);
      const t = el('div', 'gh-run-text');
      t.append(el('span', 'gh-run-title', it.title));
      if (it.detail) t.append(el('span', 'gh-run-sub', it.detail));
      row.append(t);
      if (it.status) row.append(el('span', 'gh-run-chip', CHIP[it.status] || it.status));
      if (it.action && it.action.label) {
        const b = el('button', 'gh-run-btn', it.action.label);
        b.type = 'button'; b.setAttribute('data-focus-key', `item-${n}-${it.title}`);
        b.onclick = () => it.action.run && it.action.run();
        row.append(b);
      }
      body.append(row);
    }
    if (s.detail) {
      const det = el('details', 'gh-run-details'), pre = el('pre', 'gh-dialog-pre', s.detail);
      det.open = s.status === 'failed';
      det.append(el('summary', '', 'Show details'), pre);
      body.append(det);
    }
    if (hasBody) {
      const chev = el('button', 'gh-run-chev', s.expanded ? '▴' : '▾');
      chev.type = 'button'; chev.setAttribute('aria-expanded', String(!!s.expanded));
      chev.setAttribute('aria-label', `${s.expanded ? 'Collapse' : 'Expand'} ${s.title}`);
      chev.setAttribute('data-focus-key', `chev-${n}`);
      body.hidden = !s.expanded;
      chev.onclick = () => {
        s.expanded = !s.expanded; body.hidden = !s.expanded;
        chev.textContent = s.expanded ? '▴' : '▾'; chev.setAttribute('aria-expanded', String(s.expanded));
        chev.setAttribute('aria-label', `${s.expanded ? 'Collapse' : 'Expand'} ${s.title}`);
      };
      head.append(chev);
      li.append(head, body);
    } else li.append(head);
    list.append(li);
  });
  node.append(count, bar, list);
  return node;
}

// Runs fn (a re-render of `container`) and puts focus back on the control that had it, found by data-focus-key (C3).
export function keepFocus(container, fn) {
  const a = container.ownerDocument && container.ownerDocument.activeElement;
  const key = a && container.contains(a) && a.getAttribute ? a.getAttribute('data-focus-key') : null;
  fn();
  if (!key) return;
  const back = [...container.querySelectorAll('[data-focus-key]')].find(e => e.getAttribute('data-focus-key') === key);
  if (back) back.focus();
}
