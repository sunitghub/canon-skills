// t-138a, t-6f1d: cockpit-frames.js, the shell's per-project frame model. Protects the desktop sidebar's frame mark, the frame strip
// (t-6f1d) and the launch on the last project (the restore path in cockpit-tabs.js / desktop-shell.js).
const assert = require('assert');
const path = require('path');
const { pathToFileURL } = require('url');
(async () => {
  const file = path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'cockpit-frames.js');
  const store = {}; let events = 0, detail = 'unset';
  global.localStorage = { getItem: k => (k in store ? store[k] : null), setItem: (k, v) => { store[k] = String(v); } };
  global.CustomEvent = class { constructor(t, o) { this.type = t; this.detail = o && o.detail; } };
  global.document = { dispatchEvent: e => { events++; detail = e.detail; } };
  const fresh = () => import(pathToFileURL(file).href + '?' + Math.random());
  const F = await fresh();

  assert.strictEqual(F.activeFrame('p1'), 'board'); assert.strictEqual(F.lastProject(), '');
  assert.ok(F.setLastProject('p1')); assert.ok(!F.setLastProject('p1'), 'same value: no write, no event');
  assert.strictEqual(events, 1); assert.strictEqual(detail, undefined, 'the event carries no data');

  assert.ok(F.setFrames('p1', ['t-ab12', 's-cd34', 't-ab12'])); assert.ok(!F.setFrames('p1', ['t-ab12', 's-cd34']), 'same list: no write');
  assert.deepStrictEqual(F.frames('p1'), ['t-ab12', 's-cd34'], 'the board\'s order, no repeats'); F.frames('p1').push('x'); assert.strictEqual(F.frames('p1').length, 2, 'a copy: the caller cannot edit the list');
  assert.deepStrictEqual(F.frames('nope'), []);
  assert.ok(F.setActiveFrame('p1', 't-ab12')); assert.strictEqual(F.activeFrame('p1'), 't-ab12');
  for (const bad of ['../x', 't-ab', 'S-cd34', 5, 'x y']) assert.ok(!F.setActiveFrame('p1', bad), 'malformed id changes nothing: ' + bad);
  assert.strictEqual(F.activeFrame('p1'), 't-ab12');

  // survives a reload: a new module instance reads what the old one stored
  const R = await fresh();
  assert.strictEqual(R.lastProject(), 'p1'); assert.strictEqual(R.activeFrame('p1'), 't-ab12');
  // the session is gone after a restart: the first board report that no longer lists it puts the project back on its Board
  assert.ok(R.setFrames('p1', ['s-cd34'])); assert.strictEqual(R.activeFrame('p1'), 'board');
  assert.strictEqual(JSON.parse(store['canon-frames']).active.p1, undefined, 'the fallback is stored too');

  // a closed project forgets its frames, not the last project
  R.setActiveFrame('p1', 's-cd34'); assert.ok(R.forgetProject('p1')); assert.strictEqual(R.activeFrame('p1'), 'board'); assert.strictEqual(R.lastProject(), 'p1');
  // a corrupt store starts empty
  store['canon-frames'] = '{not json'; const C = await fresh(); assert.strictEqual(C.lastProject(), '');
  console.log('frames-unit: ok');
})().catch(e => { console.error(e); process.exit(1); });
