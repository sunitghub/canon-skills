#!/usr/bin/env node
// steps-dialog (t-acb7): static/steps-dialog.js, the runner behind the board's multi-step dialogs (Finish and Continue here today; Check & merge,
// Import results and the Factory next). Protects the default every migrated flow gets: run-through with no prompt between steps, one up-front
// ask for irreversible steps, a failed step halting the run with its detail, and Stop ending it between steps.
const path = require('path');
const { pathToFileURL } = require('url');
let fails = 0;
const ok = (name, cond, detail) => { if (cond) console.log('  ok   ' + name); else { fails++; console.log('  FAIL ' + name + (detail != null ? '  => ' + detail : '')); } };
(async () => {
  const M = await import(pathToFileURL(path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'steps-dialog.js')).href);
  const ui = (opts = {}) => { const seen = [], asks = []; let calls = 0; return { seen, asks,
    update: s => seen.push(`${s.done}/${s.total}:${s.status}`), ask: async t => { asks.push(t); return opts.answer !== false; }, stopped: () => !!(opts.stopAfter && ++calls >= opts.stopAfter) }; };   // stopped() is asked once per finished step
  const good = n => ({ title: `step ${n}`, run: async () => ({ ok: true, detail: `out ${n}` }) });
  let u = ui(); let r = await M.runSteps({ steps: [1, 2, 3, 4, 5].map(good) }, u);
  ok('5 plain steps run 1/5 to 5/5 with zero prompts', r.status === 'done' && r.done === 5 && u.asks.length === 0, JSON.stringify([r.status, r.done, u.asks]));
  ok('every step reported running then done', r.steps.every(s => s.status === 'done') && u.seen.includes('4/5:running'));
  const order = []; u = ui();
  r = await M.runSteps({ steps: [{ title: 'a', run: async () => { order.push('a'); return { ok: true }; } }, { title: 'sure', confirm: true, run: async () => { order.push('sure'); return { ok: true }; } }, { title: 'z', confirm: true, run: async () => { order.push('z'); return { ok: true }; } }] }, u);
  ok('confirm steps are asked once, up front, listing both', u.asks.length === 1 && /sure/.test(u.asks[0]) && /z/.test(u.asks[0]) && r.status === 'done', JSON.stringify(u.asks));
  order.length = 0; u = ui({ answer: false });
  r = await M.runSteps({ steps: [{ title: 'a', run: async () => { order.push('a'); return { ok: true }; } }, { title: 'sure', confirm: true, run: async () => ({ ok: true }) }] }, u);
  ok('declining the up-front ask runs nothing', r.status === 'cancelled' && order.length === 0);
  u = ui(); let after = false;
  r = await M.runSteps({ steps: [good(1), { title: 'bad', run: async () => ({ ok: false, detail: 'raw boom' }) }, { title: 'never', run: async () => { after = true; return { ok: true }; } }] }, u);
  ok('a failed step halts the run and keeps its raw detail', r.status === 'failed' && r.steps[1].status === 'failed' && r.steps[1].detail === 'raw boom' && r.steps[2].status === 'pending' && !after);
  r = await M.runSteps({ steps: [{ title: 'throws', run: async () => { throw new Error('exploded'); } }] }, ui());
  ok('a step that throws is a failed step with the message', r.status === 'failed' && r.steps[0].detail === 'exploded');
  r = await M.runSteps({ steps: [{ title: 'no result', run: async () => undefined }] }, ui());
  ok('a step that returns nothing is a failure, never a pass', r.status === 'failed');
  u = ui(); r = await M.runSteps({ steps: [good(1), { title: 'wait', pause: true, run: async () => ({ ok: true }) }, good(3)] }, u);
  ok('pause asks before that step only', u.asks.length === 1 && /wait/.test(u.asks[0]) && r.status === 'done');
  u = ui({ answer: false }); r = await M.runSteps({ steps: [good(1), { title: 'wait', pause: true, run: async () => ({ ok: true }) }, good(3)] }, u);
  ok('declining a pause stops there', r.status === 'cancelled' && r.done === 1);
  u = ui({ stopAfter: 2 }); r = await M.runSteps({ steps: [1, 2, 3, 4].map(good) }, u);
  ok('Stop ends the run between steps', r.status === 'stopped' && r.done === 2 && r.steps[2].status === 'pending', JSON.stringify([r.status, r.done]));
  // the node: textContent only, a progress bar, Details open on a failed step
  const mk = tag => { const el = { tag, children: [], attrs: {}, style: {}, className: '', textContent: '', append(...c) { this.children.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; } }; return el; };
  const node = M.stepsNode({ steps: [{ title: '<img onerror=x>', status: 'failed', detail: '<b>raw</b>' }], done: 0, total: 1 }, { createElement: mk });
  const flat = (n, out = []) => { out.push(n); (n.children || []).forEach(c => typeof c === 'object' && flat(c, out)); return out; };
  const all = flat(node);
  ok('step title and detail are text, never markup', all.some(n => n.textContent === '<img onerror=x>') && all.some(n => n.textContent === '<b>raw</b>') && !all.some(n => n.innerHTML));
  ok('progress bar carries now/max', all.some(n => n.attrs && n.attrs['aria-valuemax'] === '1' && n.attrs['aria-valuenow'] === '0'));
  ok('a failed step opens its Details', all.some(n => n.tag === 'details' && n.open === true));
  process.exit(fails ? 1 : 0);
})();
