#!/usr/bin/env node
// steps-dialog (t-acb7, t-7329): static/steps-dialog.js, the runner behind the board's multi-step panel (Finish, Continue here, Import results and
// Check & merge; the Factory next). Protects the default every migrated flow gets: run-through with no prompt between steps, one up-front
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
  // t-7329: readonly steps run before the one ask, which is built from what they found; skip() drops a step from the ask and the count; ctx.set updates the card
  const seq = []; u = ui();
  r = await M.runSteps({ confirmWith: ctx => ({ text: `found ${ctx.steps[0].subtitle}`, ok: 'Go' }), steps: [
    { title: 'peek', readonly: true, run: async () => { seq.push('peek'); return { ok: true, subtitle: 'draft' }; } },
    { title: 'ready', confirm: true, skip: () => false, run: async () => { seq.push('ready'); return { ok: true }; } },
    { title: 'skipped', confirm: true, skip: () => true, run: async () => { seq.push('NO'); return { ok: true }; } },
    { title: 'live', run: async ctx => { ctx.set({ subtitle: 'Running… 0m01s', detail: 'out', expanded: true }); return { ok: true, subtitle: 'Merged' }; } }] }, u);
  ok('a readonly step runs before the one ask, and the ask text comes from its result', u.asks.length === 1 && u.asks[0] === 'found draft' && seq[0] === 'peek' && seq.join() === 'peek,ready', JSON.stringify([u.asks, seq]));
  ok('a skipped step is not listed in the ask, never runs, and is not counted', r.steps[2].status === 'skipped' && r.total === 3 && r.done === 3 && !seq.includes('NO'), JSON.stringify([r.total, r.done]));
  ok('ctx.set updates the running card and the final result replaces it', r.steps[3].subtitle === 'Merged' && r.steps[3].detail === 'out' && r.steps[3].expanded === true && u.seen.includes('2/3:running'));
  { const sq = [], ua = ui(), ra = await M.runSteps({ auto: () => true, steps: [{ title: 'peek', readonly: true, run: async () => ({ ok: true }) }, { title: 'sure', confirm: true, run: async () => { sq.push('merged'); return { ok: true }; } }] }, ua);
    ok('auto() true goes on without the ask and the step runs', ua.asks.length === 0 && sq.join() === 'merged' && ra.status === 'done', JSON.stringify([ua.asks, sq, ra.status])); }
  { const sq = [], ub = ui();
    await M.runSteps({ auto: () => false, steps: [{ title: 'peek', readonly: true, run: async () => ({ ok: true }) }, { title: 'sure', confirm: true, run: async () => { sq.push('merged'); return { ok: true }; } }] }, ub);
    ok('auto() false keeps the one ask', ub.asks.length === 1 && sq.join() === 'merged', JSON.stringify([ub.asks, sq])); }
  u = ui(); r = await M.runSteps({ steps: [{ title: 'peek', readonly: true, run: async () => ({ ok: false, detail: 'refused' }) }, { title: 'sure', confirm: true, run: async () => ({ ok: true }) }] }, u);
  ok('a refused readonly step ends the run with no ask', r.status === 'failed' && u.asks.length === 0 && r.steps[1].status === 'pending');
  r = await M.runSteps({ steps: [{ title: 'eval', run: async () => ({ ok: true, mark: 'failed', subtitle: 'failed' }) }, good(2)] }, ui());
  ok('mark:failed shows a Failed card without stopping the run or counting as done', r.status === 'done' && r.steps[0].status === 'failed' && r.steps[1].status === 'done' && r.done === 1);
  r = await M.runSteps({ steps: [{ title: 'w', run: async () => ({ ok: true, warn: true }) }] }, ui());
  ok('warn is Needs you and still counts as done', r.steps[0].status === 'warn' && r.done === 1);
  // the node: textContent only, a summary line + bar, a card per step with a chip, Details open on a failed step
  const mk = tag => { const el = { tag, children: [], attrs: {}, style: {}, className: '', textContent: '', append(...c) { this.children.push(...c); }, setAttribute(k, v) { this.attrs[k] = v; } }; return el; };
  const flat = (n, out = []) => { out.push(n); (n.children || []).forEach(c => typeof c === 'object' && flat(c, out)); return out; };
  const evil = '<img src=x onerror=alert(1)>';
  const st = { steps: [
    { title: evil, status: 'failed', detail: '<b>raw</b>', subtitle: evil, items: [{ title: evil, status: 'done', detail: evil, action: { label: 'Open file', run() {} } }], expanded: true },
    { title: 'two', status: 'done', subtitle: '10 files', items: [], detail: '' }, { title: 'three', status: 'skipped', items: [] }, { title: 'four', status: 'warn', items: [] }], done: 1, total: 3 };
  const node = M.stepsNode(st, { createElement: mk });
  const all = flat(node);
  ok('step title, subtitle, item and detail are text, never markup', all.filter(n => n.textContent === evil).length >= 3 && all.some(n => n.textContent === '<b>raw</b>') && !all.some(n => n.innerHTML) && all.every(n => !n.tag || /^(div|i|ol|p|span|b|li|button|details|summary|pre)$/.test(n.tag)));
  ok('summary line reads "<done> of <total> completed" with the percent', all.some(n => n.textContent === '1 of 3 completed') && all.some(n => n.textContent === '33%'));
  ok('progress bar carries now/max', all.some(n => n.attrs && n.attrs['aria-valuemax'] === '3' && n.attrs['aria-valuenow'] === '1'));
  ok('chips read Completed, Failed or Needs you, and a skipped step is not drawn at all', ['Failed', 'Completed', 'Needs you'].every(c => all.some(n => n.className === 'gh-run-chip' && n.textContent === c)) && !all.some(n => n.textContent === 'Skipped' || n.textContent === 'three'));
  ok('a card with items or detail has a chevron with aria-expanded; a bare card has none', all.filter(n => n.tag === 'button' && n.attrs['aria-expanded'] !== undefined).length === 1 && all.some(n => n.tag === 'button' && n.attrs['aria-expanded'] === 'true'));
  ok('an item action is a button labelled as given', all.some(n => n.tag === 'button' && n.className === 'gh-run-btn' && n.textContent === 'Open file'));
  ok('a failed step opens its Show details', all.some(n => n.tag === 'details' && n.open === true) && all.some(n => n.tag === 'summary' && n.textContent === 'Show details'));
  const chev = all.find(n => n.tag === 'button' && n.attrs['aria-expanded'] === 'true'); chev.onclick();
  ok('the chevron toggles the state, so a re-render keeps the card open or shut', st.steps[0].expanded === false && chev.attrs['aria-expanded'] === 'false');
  process.exit(fails ? 1 : 0);
})();
