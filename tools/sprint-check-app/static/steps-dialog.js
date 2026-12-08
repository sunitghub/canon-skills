// The steps runner (t-acb7): one owner for a multi-step job shown as a progress bar and a list of steps. Pure logic and DOM building;
// the caller supplies the dialog (board-github.js's updateDialog), so a node suite runs it with no browser.
//
// job = { steps: [{ title, run(ctx) -> { ok, detail } | Promise, confirm?, pause? }] }
// Default is run-through: step 1 to N with no prompt between steps. The only stops are a failed step, a step marked
// `confirm: true` (all of them are listed and asked ONCE, before anything runs), `pause: true` (opt-in, asked before that step),
// and Stop. A step that throws is a failed step: its message is the detail, never a normal result.

// ui = { update(state), ask(text) -> Promise<boolean>, stopped() -> boolean }
export async function runSteps(job, ui) {
  const steps = job.steps.map(s => ({ title: s.title, status: 'pending', detail: '' }));
  const state = { steps, done: 0, total: steps.length, status: 'running' };
  const push = () => ui.update(state);
  const sure = job.steps.filter(s => s.confirm).map(s => s.title);
  if (sure.length && !(await ui.ask(`This will: ${sure.join('; ')}.`))) { state.status = 'cancelled'; push(); return state; }
  for (let i = 0; i < job.steps.length; i++) {
    const s = job.steps[i];
    if (s.pause && !(await ui.ask(`Continue with: ${s.title}?`))) { state.status = 'cancelled'; push(); return state; }
    steps[i].status = 'running'; push();
    let r;
    try { r = await s.run({ index: i, steps: state.steps }); }
    catch (e) { r = { ok: false, detail: String((e && e.message) || e) }; }
    steps[i].detail = (r && r.detail) || '';
    if (!r || r.ok !== true) { steps[i].status = 'failed'; state.status = 'failed'; push(); return state; }
    steps[i].status = 'done'; state.done = i + 1; push();
    if (ui.stopped()) { state.status = 'stopped'; push(); return state; }
  }
  state.status = 'done'; push();
  return state;
}

const MARK = { done: '✓', running: '…', pending: '·', failed: '✗' };
// state -> a node for the dialog's table slot. Every text goes in as textContent: details come from tkt and git.
export function stepsNode(state, doc = document) {
  const node = doc.createElement('div'), bar = doc.createElement('div'), fill = doc.createElement('i'), ol = doc.createElement('ol');
  node.className = 'gh-run'; bar.className = 'gh-run-bar'; ol.className = 'gh-run-list';
  bar.setAttribute('role', 'progressbar'); bar.setAttribute('aria-valuemin', '0');
  bar.setAttribute('aria-valuemax', String(state.total)); bar.setAttribute('aria-valuenow', String(state.done));
  fill.style.width = `${state.total ? Math.round(100 * state.done / state.total) : 0}%`;
  bar.append(fill);
  const count = doc.createElement('p'); count.className = 'gh-run-count'; count.textContent = `${state.done}/${state.total}`;
  for (const s of state.steps) {
    const li = doc.createElement('li'), mark = doc.createElement('b'), t = doc.createElement('span');
    li.className = `gh-run-step gh-run-${s.status}`; mark.textContent = MARK[s.status] || '·'; t.textContent = s.title;
    li.append(mark, t);
    if (s.detail) {
      const det = doc.createElement('details'), sum = doc.createElement('summary'), pre = doc.createElement('pre');
      det.open = s.status === 'failed'; sum.textContent = 'Details'; pre.className = 'gh-dialog-pre'; pre.textContent = s.detail;
      det.append(sum, pre); li.append(det);
    }
    ol.append(li);
  }
  node.append(count, bar, ol);
  return node;
}
