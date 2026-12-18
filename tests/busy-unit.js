#!/usr/bin/env node
// busy-unit — t-ae96. Protects static/busy.js, the one busy-button helper every async button on the board and the shell uses
// (Factory's Check again, the card's Refresh, + skill, Turn on history, the board's commit and worktree-create): the button is busy
// (label, disabled, aria-busy) while the action runs and is put back exactly as it was after a success, a throw and a rejected
// promise; the action's result is returned; two overlapping calls restore once, when the last finishes; a button that was disabled
// stays disabled. The button here is a fake with the few members the helper uses. Usage: node tests/busy-unit.js
// t-89b1: no button just runs the action; and the site guard below (every save a person starts shows the spinner).
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');

(async () => {
  global.document = { createTextNode: t => ({ text: String(t) }) };
  const { withBusy } = await import(pathToFileURL(path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'busy.js')).href);
  const fakeBtn = (disabled = false) => {
    const icon = { icon: true }, label = { text: 'Check again' };
    return { icon, label, childNodes: [icon, label], disabled, attrs: {},
      replaceChildren(...n) { this.childNodes = n; }, setAttribute(k, v) { this.attrs[k] = v; }, removeAttribute(k) { delete this.attrs[k]; } };
  };
  const text = b => b.childNodes.map(n => (n.icon ? '<icon>' : n.text)).join('');

  // busy while it runs, put back after: the same nodes (an icon is not re-parsed), the result returned
  let b = fakeBtn(), seen;
  const out = await withBusy(b, 'Checking…', async () => { seen = { text: text(b), disabled: b.disabled, busy: b.attrs['aria-busy'] }; return 42; });
  assert.deepStrictEqual(seen, { text: 'Checking…', disabled: true, busy: 'true' });
  assert.strictEqual(out, 42);
  assert.deepStrictEqual(b.childNodes, [b.icon, b.label]); assert.strictEqual(b.disabled, false); assert.strictEqual('aria-busy' in b.attrs, false);

  // a thrown action and a rejected promise restore it too, and the error still reaches the caller
  for (const act of [() => { throw new Error('boom'); }, () => Promise.reject(new Error('boom'))]) {
    b = fakeBtn();
    await assert.rejects(withBusy(b, 'Working…', act), /boom/);
    assert.deepStrictEqual(b.childNodes, [b.icon, b.label]); assert.strictEqual(b.disabled, false); assert.strictEqual('aria-busy' in b.attrs, false);
  }

  // a button that was disabled before stays disabled
  b = fakeBtn(true);
  await withBusy(b, 'x', async () => {});
  assert.strictEqual(b.disabled, true);

  // two overlapping calls: the first to finish leaves it busy, the last restores it (once, with the original nodes)
  b = fakeBtn();
  let r1, r2; const p1 = new Promise(r => { r1 = r; }), p2 = new Promise(r => { r2 = r; });
  const a = withBusy(b, 'one', () => p1), c = withBusy(b, 'two', () => p2);
  assert.strictEqual(text(b), 'one');                                         // the second call does not re-label it
  r1(); await a;
  assert.strictEqual(b.attrs['aria-busy'], 'true'); assert.strictEqual(b.disabled, true);
  r2(); await c;
  assert.deepStrictEqual(b.childNodes, [b.icon, b.label]); assert.strictEqual(b.disabled, false); assert.strictEqual('aria-busy' in b.attrs, false);

  // an empty label shows the spinner alone
  b = fakeBtn();
  await withBusy(b, '', async () => { assert.strictEqual(text(b), ''); });

  // no button (a re-rendered one, or a flow with none): the action just runs
  assert.strictEqual(await withBusy(null, 'x', async () => 7), 7);

  busySiteGuard();
  console.log('busy-unit: ok');
})().catch(e => { console.error(e); process.exit(1); });

// t-89b1: every write a person starts from static/board-*.js or cockpit-*.js runs under the busy spinner. A write is a request
// with method POST/PUT/DELETE/PATCH, or the Cockpit's end-session relay message. A write is covered when it sits inside a
// withBusy(…) call or a confirm's `action:` (the dialog's OK spins), or its function is passed by name into one. A write in one
// of WRAPPERS (helpers that only do the request) is followed to each call of that helper; a write anywhere else must be covered
// or its function listed in EXCEPTIONS with the reason. Protects the busy state of every board and Cockpit save (t-89b1, t-7c38).
function busySiteGuard() {
  const WRAPPERS = new Set(['postWrite', 'postJSON', 'updateDoc', 'mtSave', 'mtPost', 'mtMove', 'mtApply', 'lgCall', 'seJson', 'sendOnce',
    'sendEnd', 'daemonPost', 'dismissInterrupted', 'resumeInterrupted', 'unlockTicketWorktree', 'saveEdit', 'moveCard']);
  const EXCEPTIONS = {
    'board-cockpit-rail.js:loadPaging': 't-7c38: the terminal paging select',
    'board-cockpit.js:discardUnstartedScratch': 't-448b: fire-and-forget cleanup when a scratch tab that never started closes; no control to spin',
    'board-create.js:submit': 't-7c38: New Ticket\u2019s Create is disabled while saving (no spinner yet)',
    'board-docs.js:injectSignoffControls': 't-7c38: the Sign-off tier select and risk input (disabled while saving)',
    'board-docs.js:commitBase': 't-7c38: the per-ticket model select (disabled while saving)',
    'board-modal.js:optionSwitch': 't-7c38: the Lite / Manual toggles (disabled while saving)',
    'board-panels.js:toggleCheckbox': 't-7c38: a doc checklist bullet (.toggling)',
    'board-panels.js:uploadVisual': 't-7c38: an image paste or pick (the Uploading\u2026 marker)',
    'board-render.js:renderBoard': 't-7c38: dragging a card to a lane, and the archive toast\u2019s Confirm',
    'tag-menu.js:plainPost': 't-7c38: the tag menu\u2019s Enter to add, from the desktop composer (no board postWrite there; t-4bbd)',
    'board-tags.js:saveTicketTags': 't-7c38: the tag menu checkboxes',
    'board-worktree.js:selectCockpitWorktree': 't-7c38: picking a worktree row while locked (switch dialog)',
    'board-worktree.js:mountCockpitTerminal': 'automatic: the daemon start when a terminal mounts (\u201cStarting the cockpit daemon\u2026\u201d)',
    'board-github.js:testAndClose': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:landRun': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:openPr': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:importResults': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:markReady': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:checkAndMerge': 't-7329: the steps panel shows the running step\u2019s own chip; the merge POST keeps withBusy on the card button',
    'board-github.js:finishStep': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:pushMain': 'ad-hoc (t-7c38): the GitHub progress dialog',
    'board-github.js:syncFromGithub': 'ad-hoc (t-7c38): the GitHub sync progress dialog',
    'board-github.js:stopMerge': 't-7c38: Stop in the merge dialog (fire-and-forget)',
    'board-github.js:showGithubPanel': 'ad-hoc (t-7c38): Send disables itself and reads Sending\u2026',
    'cockpit-admin.js:mtSetDefault': 't-7c38: the Model tiers default selects',
    'cockpit-admin.js:mtReadCopilot': 'ad-hoc (t-7c38): Read Copilot\u2019s models draws its own spinner',
    'cockpit-admin.js:mtRefresh': 'ad-hoc (t-7c38): Refresh draws its own spinner',
    'cockpit-admin.js:onDebugToggleChange': 't-7c38: the debug checkbox (disabled while saving)',
    'cockpit-admin.js:lgSave': 't-7c38: the log Keep select and Compress checkbox (disabled while saving)',
    'cockpit-admin.js:saveTierPicks': 't-6276: the desktop composer\u2019s Models preset pick (desktop-compose.js applyPreset); the menu closes on the pick, no control to spin, as before the move',
    'cockpit-pipeline.js:post': 'covered: confirmWrite runs it as the confirm action or under withBusy on the clicked control',
  };

  const dir = path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static');
  const files = fs.readdirSync(dir).filter(f => /^(board|cockpit)-.*\.js$|^tag-menu\.js$/.test(f)).sort();   // tag-menu.js: the board's tag menu, moved out (t-4bbd)
  const src = Object.fromEntries(files.map(f => [f, fs.readFileSync(path.join(dir, f), 'utf8')]));
  // the index just past the bracket matching the one at i, skipping strings, template literals and comments
  const close = (t, i) => {
    const stack = [t[i]], pair = { '(': ')', '{': '}', '[': ']' };
    for (let k = i + 1; k < t.length; k++) {
      const c = t[k];
      if (stack[stack.length - 1] === '`') {   // inside a template literal's text: only an escape, ${ or the closing backtick count
        if (c === '\\') k++;
        else if (c === '$' && t[k + 1] === '{') { stack.push('{'); k++; }
        else if (c === '`') stack.pop();
        continue;
      }
      if (c === '/' && t[k + 1] === '/') { k = t.indexOf('\n', k); if (k < 0) return t.length; continue; }
      if (c === '/' && t[k + 1] === '*') { k = t.indexOf('*/', k) + 1; continue; }
      if (c === '"' || c === "'") { for (k++; k < t.length && t[k] !== c; k++) if (t[k] === '\\') k++; continue; }
      if (c === '`') { stack.push('`'); continue; }
      if (pair[c]) stack.push(c);
      else if (c === ')' || c === '}' || c === ']') { stack.pop(); if (!stack.length) return k + 1; }
    }
    return t.length;
  };
  // an object property's value ends at a comma or a closing bracket at its own depth
  const valueEnd = (t, i) => { let k = i; while (k < t.length && !/[,})\]]/.test(t[k])) { if ('({['.includes(t[k]) || '"\'`'.includes(t[k])) k = close(t, k); else k++; } return k; };
  const lineOf = (t, i) => t.slice(0, i).split('\n').length;
  const info = {};
  for (const f of files) {
    const t = src[f], fns = [], spans = [];
    for (const m of t.matchAll(/(export\s+)?(?:async\s+)?function\s+([A-Za-z_$][\w$]*)\s*\(/g)) {
      const b = t.indexOf('{', close(t, m.index + m[0].length - 1));
      fns.push({ name: m[2], exported: !!m[1], def: m.index, start: b, end: close(t, b) });
    }
    for (const m of t.matchAll(/(export\s+)?(?:const|let)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?(?:\([^()]*\)|[A-Za-z_$][\w$]*)\s*=>\s*\{/g)) {
      const b = m.index + m[0].length - 1;
      fns.push({ name: m[2], exported: !!m[1], def: m.index, start: b, end: close(t, b) });
    }
    for (const m of t.matchAll(/\bwithBusy\(/g)) spans.push([m.index, close(t, m.index + m[0].length - 1)]);
    for (const m of t.matchAll(/\baction\s*:/g)) spans.push([m.index, valueEnd(t, m.index + m[0].length)]);
    const confirms = [...t.matchAll(/\bcockpitConfirm\(/g)].map(m => [m.index, close(t, m.index + m[0].length - 1)]);
    info[f] = { fns, spans, confirms };
  }
  const covered = (f, i) => info[f].spans.some(([a, b]) => i > a && i < b);
  const enclosing = (f, i) => info[f].fns.filter(fn => i > fn.start && i < fn.end).sort((a, b) => (a.end - a.start) - (b.end - b.start))[0];
  const passedByName = (f, name) => info[f].spans.some(([a, b]) => new RegExp(`\\b${name}\\b(?!\\s*\\()`).test(src[f].slice(a, b).replace(/^withBusy\(|^action\s*:/, '')))
    || (name === 'action' && info[f].confirms.some(([a, b]) => /\baction\s*[,}]/.test(src[f].slice(a, b))));
  const sites = [];
  for (const f of files) for (const m of src[f].matchAll(/method\s*:\s*['"](POST|PUT|DELETE|PATCH)['"]|type\s*:\s*'end-session'/g)) sites.push({ f, i: m.index, why: `${f}:${lineOf(src[f], m.index)}` });
  const fails = [], used = new Set(), seen = new Set();
  while (sites.length) {
    const s = sites.shift();
    if (covered(s.f, s.i)) continue;
    const fn = enclosing(s.f, s.i);
    if (!fn) { fails.push(`${s.why}: a write outside any named function`); continue; }
    const key = `${s.f}:${fn.name}`;
    if (EXCEPTIONS[key]) { used.add(key); continue; }
    if (passedByName(s.f, fn.name)) continue;
    if (!WRAPPERS.has(fn.name)) { fails.push(`${s.why}: a write in ${key} with no busy state (run it inside withBusy or a confirm action, or list ${key} with its reason)`); continue; }
    if (seen.has(key)) continue;
    seen.add(key);
    const callers = [];
    const scope = fn.exported ? files.filter(g => g === s.f || new RegExp(`import\\s*\\{[^}]*\\b${fn.name}\\b[^}]*\\}\\s*from\\s*'\\./${s.f.replace('.', '\\.')}'`).test(src[g])) : [s.f];
    for (const g of scope) for (const m of src[g].matchAll(new RegExp(`(?<![\\w$.])${fn.name}\\s*\\(`, 'g'))) {
      if (g === s.f && m.index === src[g].indexOf(fn.name, fn.def)) continue;   // its own definition
      if (fn.name === 'lgCall' && !/,/.test(src[g].slice(m.index, close(src[g], m.index + m[0].length - 1)))) continue;   // a read: no body
      callers.push({ f: g, i: m.index, why: `${s.why} via ${key}` });
    }
    if (!callers.length) fails.push(`${s.why}: wrapper ${key} has no call the guard can see`);
    sites.push(...callers);
  }
  for (const k of Object.keys(EXCEPTIONS)) if (!used.has(k)) fails.push(`stale exception ${k}: no uncovered write reaches it any more`);
  console.log('busy-unit: write sites outside withBusy/confirm, by reason:\n' + Object.keys(EXCEPTIONS).filter(k => used.has(k)).map(k => `  ${k}  ${EXCEPTIONS[k]}`).join('\n'));
  assert.deepStrictEqual(fails, [], 'a save a person starts must run under withBusy or a confirm action:\n  ' + fails.join('\n  '));
}
