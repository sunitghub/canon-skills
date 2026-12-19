#!/usr/bin/env node
// board-spec-scope-unit (t-d997): the spec map's selection rules (tests/board-spec-scope.js) on a hand-made map and real `git diff -U0`
// output from a scratch repo, the line carrying a replay uses, and the recorder's wiring (guarded require, the runner's copy
// exclusion, the gitignore). Protects the selector a close will run in slice 2 and every plain board spec run (the recorder never
// loads without BOARD_SPEC_RECORD).
'use strict';
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const S = require('./board-spec-scope');

const ROOT = path.join(__dirname, '..');
const SPEC = 'tests/sprint-check-app.spec.js';
const JS = 'tools/sprint-check-app/static/board-create.js';
const GO = 'tools/canon-go/internal/board/main.go';
let n = 0;
const ok = (name, fn) => { fn(); n++; };

// a scratch repo: real diffs for the rules
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'spec-scope-unit-'));
process.on('exit', () => fs.rmSync(dir, { recursive: true, force: true }));
// t-a875: no host git setting reaches the fixture commits (a signing host fails them with 128; port of tests/helpers.sh's t-0304 pin)
const gitCfg = path.join(dir, '.fixture-gitconfig');
fs.writeFileSync(gitCfg, '[user]\n\tname = canon-test\n\temail = canon-test@example.invalid\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n');
const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([k]) => !/^GIT_CONFIG_(PARAMETERS|COUNT|KEY_|VALUE_)/.test(k)));
Object.assign(gitEnv, { GIT_CONFIG_GLOBAL: gitCfg, GIT_CONFIG_NOSYSTEM: '1' });
const git = (...a) => execFileSync('git', a, { cwd: dir, encoding: 'utf8', env: gitEnv });
git('init', '-q'); git('config', 'user.email', 't@t'); git('config', 'user.name', 't');
const write = (f, text) => { fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true }); fs.writeFileSync(path.join(dir, f), text); };
const jsV1 = ['const TOP = 1;', 'function a() {', '  return 1;', '}', 'function b() {', '  const inner = () => 2;', '  return inner();', '}', 'function dead() {', '  return 3;', '}', ''].join('\n');
const specV1 = [
  "const { test } = require('@playwright/test');",   // 1
  "test.describe('group', () => {",                 // 2
  "  test('one', async () => {",                     // 3
  '    await go(1);',                                // 4
  '  });',                                           // 5
  "  test('two', async () => {",                     // 6
  '    await go(2);',                                // 7
  '  });',                                           // 8
  '});',                                             // 9
  "test.describe.serial('serial group', () => {",   // 10
  "  test('s1', async () => {});",                   // 11
  "  test('s2', async () => {});",                   // 12
  '});', ''].join('\n');
write(JS, jsV1); write(SPEC, specV1);
git('add', '-A'); git('commit', '-qm', 'base');
const base = git('rev-parse', 'HEAD').trim();
const diffTo = (edit) => { edit(); git('add', '-A'); git('commit', '-qm', 'c'); const h = S.hunks(git('diff', '-U0', '--no-renames', '--no-color', base, 'HEAD')); git('reset', '-q', '--hard', base); return h; };

// map: tests 0 one, 1 two, 2 s1, 3 s2 (serial), 4 failed, 5 own process, 6 own context
const map = {
  commit: base,
  tests: [
    { title: ['group', 'one'], line: 3, status: 'passed', ms: 1000 },
    { title: ['group', 'two @webkit'], line: 6, status: 'passed', ms: 1000 },
    { title: ['serial group', 's1'], line: 11, status: 'passed', ms: 1000 },
    { title: ['serial group', 's2'], line: 12, status: 'passed', ms: 1000 },
    { title: ['x', 'flaked'], line: 100, status: 'failed', ms: 1000 },
    { title: ['x', 'own board'], line: 101, status: 'passed', ms: 1000, ownProcess: true },
    { title: ['x', 'own context'], line: 102, status: 'passed', ms: 1000, ownContext: true },
  ],
  js: { [JS]: { funcs: [[2, 4], [5, 8], [6, 6], [9, 11]], by: { '2-4': [0], '5-8': [1, 2], '6-6': [1] } } },
  go: { [GO]: { funcs: [[10, 20], [30, 40]], by: { '10-20': [0] } } },
  go_startup: [`${GO}:30-40`],
};
const specAt = () => specV1;
const sel = h => S.select(JSON.parse(JSON.stringify(map)), h, specAt);
const always = [4, 6];   // failed while recording, own context

ok('in-function JS change: the tests that ran the innermost function, plus the always-selected', () => {
  const r = sel(diffTo(() => write(JS, jsV1.replace('return 1;', 'return 11;'))));
  assert.deepStrictEqual(r.tests, [0, ...always]);
});
ok('a change in a nested function selects that function\'s tests, not its parent\'s', () => {
  const r = sel(diffTo(() => write(JS, jsV1.replace('() => 2', '() => 22'))));
  assert.deepStrictEqual(r.tests, [1, ...always]);
});
ok('a function no test ran selects none (only the always-selected)', () => {
  const r = sel(diffTo(() => write(JS, jsV1.replace('return 3;', 'return 33;'))));
  assert.deepStrictEqual(r.tests, always);
});
ok('a serial group: one selected test selects the group', () => {
  const r = sel(diffTo(() => write(JS, jsV1.replace('return inner();', 'return inner() + 0;'))));
  assert.deepStrictEqual(r.tests, [1, 2, 3, ...always]);
});
ok('a top-level JS line, and an insertion after a function\'s closing brace, mean full', () => {
  assert.match(sel(diffTo(() => write(JS, jsV1.replace('const TOP = 1;', 'const TOP = 2;')))).full, /outside any function/);
  assert.match(sel(diffTo(() => write(JS, jsV1.replace('}\nfunction b', '}\nconst X = 1;\nfunction b')))).full, /outside any function/);
});
ok('an insertion inside a function goes to that function', () => {
  const r = sel(diffTo(() => write(JS, jsV1.replace('  return 1;', '  const y = 0;\n  return 1;'))));
  assert.deepStrictEqual(r.tests, [0, ...always]);
});
ok('board-wide files: CSS, HTML, other board files, the spec shared code, the runner', () => {
  for (const f of ['tools/sprint-check-app/static/tokens.css', 'tools/sprint-check-app/app.html', 'tools/sprint-check-app/cockpit.html',
    'tools/sprint-check-app/model-tiers.json', 'tools/canon-go/go.mod', 'tests/board-spec-ids.js', 'tests/fixtures/x.json',
    'tests/run-board-spec.sh', 'package.json']) assert.strictEqual(S.classify(f), 'full', f);
  assert.strictEqual(S.classify(JS), 'js');
  assert.strictEqual(S.classify(GO), 'go');
  for (const f of ['tools/canon-go/internal/board/main_test.go', 'tools/sprint', 'docs/x.md', 'tests/sprint-light.sh']) assert.strictEqual(S.classify(f), 'none', f);
  const r = sel(diffTo(() => write('tools/sprint-check-app/static/tokens.css', ':root{}')));
  assert.match(r.full, /board-wide/);
});
ok('no board change selects nothing (not even the always-selected)', () => {
  assert.deepStrictEqual(sel(diffTo(() => write('tools/sprint', 'x'))).tests, []);
});
ok('Go: a startup function selects every test; a Go change adds the own-process tests; a package var is full', () => {
  const all = map.tests.map((_, i) => i);
  assert.deepStrictEqual(sel(new Map([[GO, [[35, 35, ['x']]]]])).tests, all);
  assert.deepStrictEqual(sel(new Map([[GO, [[15, 15, ['x']]]]])).tests, [0, ...always, 5].sort((a, b) => a - b));
  assert.match(sel(new Map([[GO, [[25, 25, ['var x = 1']]]]])).full, /outside any function/);
});
ok('spec: a changed test body selects its test; a new hook or describe-level declaration is full; a line outside tests is full', () => {
  assert.deepStrictEqual(sel(diffTo(() => write(SPEC, specV1.replace('go(2)', 'go(22)')))).tests, [1, ...always]);
  assert.match(sel(diffTo(() => write(SPEC, specV1.replace("  });\n  test('two'", "  });\n  test.beforeEach(() => {});\n  test('two'")))).full, /describe-level/);
  assert.match(sel(diffTo(() => write(SPEC, specV1.replace("  });\n  test('two'", "  });\n  const helper = 1;\n  test('two'")))).full, /describe-level/);
  assert.match(sel(diffTo(() => write(SPEC, specV1.replace("require('@playwright/test');", "require('@playwright/test'); // x")))).full, /outside any test/);
  // a const inside the body (deeper than the test line) stays the test's
  assert.deepStrictEqual(sel(diffTo(() => write(SPEC, specV1.replace('    await go(2);', '    const z = 2;\n    await go(z);')))).tests, [1, ...always]);
});
ok('looped tests share a line: a body change selects every variant; a loop header between tests is full (reviewer)', () => {
  const loopSpec = specV1.replace("  test('two', async () => {", "  for (const v of ['x', 'y']) test(`two ${v}`, async () => {");
  const m = JSON.parse(JSON.stringify(map));
  m.tests.splice(2, 0, { title: ['group', 'two y'], line: 6, status: 'passed', ms: 1000 });   // index 2: the second variant
  const r = S.select(m, new Map([[SPEC, [[7, 7, ['    await go(22);']]]]]), () => loopSpec);
  assert.ok(r.tests.includes(1) && r.tests.includes(2), `both variants: ${r.tests}`);
  assert.match(S.select(m, new Map([[SPEC, [[5.5, 5.5, ["  for (const v of ['a', 'b']) {"]]]]]), () => loopSpec).full, /describe-level/);
  assert.match(S.select(m, new Map([[SPEC, [[5.5, 5.5, ["  test.skip(process.platform === 'win32');"]]]]]), () => loopSpec).full, /describe-level/);
  assert.match(S.select(m, new Map([[SPEC, [[5.5, 5.5, ['  if (process.env.X) {']]]]]), () => loopSpec).full, /describe-level/);
});
ok('sweep gaps: an unmapped static file is full; an unrecorded test is always selected; a .go file outside tools/canon-go selects nothing; a change on a test\'s own line is that test\'s', () => {
  assert.match(sel(new Map([['tools/sprint-check-app/static/new-file.js', [[1, 1, ['x']]]]])).full, /not in the map/);
  const m = JSON.parse(JSON.stringify(map)); m.tests.push({ title: ['x', 'skipped early'], line: 103, status: 'passed', unrecorded: true });
  assert.ok(S.select(m, new Map([[JS, [[3, 3, ['x']]]]]), specAt).tests.includes(7), 'unrecorded test selected');
  assert.strictEqual(S.classify('tests/board-spec-funcs.go'), 'none');
  assert.deepStrictEqual(sel(new Map([[SPEC, [[6, 6, ["  test('two!', async () => {"]]]]])).tests, [1, ...always]);
});
ok('replay carry: a line shifts by the hunks above it; one changed in between stands for that hunk', () => {
  // between ticket head and the map: 2 lines inserted after line 5, line 20 replaced by 3 lines
  const between = [{ a: 5, b: 0, c: 6, d: 2 }, { a: 20, b: 1, c: 23, d: 3 }];
  assert.deepStrictEqual(S.carry([[3, 3, []]], between), [[3, 3, []]]);
  assert.deepStrictEqual(S.carry([[5, 5, []]], between), [[5, 5, []]]);   // the line an insertion follows does not move
  assert.deepStrictEqual(S.carry([[10, 12, []]], between), [[12, 14, []]]);
  assert.deepStrictEqual(S.carry([[20, 20, []]], between), [[23, 25, []]]);
  assert.deepStrictEqual(S.carry([[30, 30, []]], between), [[34, 34, []]]);
});
ok('minutes: a full stamp is Chromium + WebKit (@webkit titles); a selection is its share', () => {
  const m = S.minutes(map, [0, 1], null);
  assert.strictEqual(m.wk, 1);
  assert.strictEqual(+(m.part).toFixed(3), +(3 / 8).toFixed(3));   // chromium 2 + webkit 1 of 7 + 1
});
ok('the recorder: loaded only under BOARD_SPEC_RECORD, before the spec takes child_process; never copied into a run; gitignored', () => {
  const spec = fs.readFileSync(path.join(ROOT, SPEC), 'utf8').split('\n');
  const at = spec.findIndex(l => l.includes("require('./board-spec-record')"));
  assert.ok(at >= 0 && /^if \(process\.env\.BOARD_SPEC_RECORD\) require\('\.\/board-spec-record'\)\(test\);/.test(spec[at]), 'guarded require');
  assert.ok(at < spec.findIndex(l => l.includes("require('child_process')")), 'before child_process is taken');
  assert.match(fs.readFileSync(path.join(ROOT, 'tests/run-board-spec.sh'), 'utf8'), /rsync -a [^\n]*--exclude \/tests\/\.board-spec-map /);
  assert.match(fs.readFileSync(path.join(ROOT, '.gitignore'), 'utf8'), /^tests\/\.board-spec-map\/$/m);   // ignored: never in a commit, so never in a release zip
});
ok('merge refuses a reported test with no recorder row', () => {
  const rec = fs.mkdtempSync(path.join(dir, 'rec-'));
  fs.writeFileSync(path.join(rec, 'tests.jsonl'), JSON.stringify({ n: 0, title: ['g', 'a'], line: 1, status: 'passed', js: {}, flush: 'ok' }) + '\n');
  const report = path.join(rec, 'r.json');
  fs.writeFileSync(report, JSON.stringify({ suites: [{ title: 'x.spec.js', suites: [{ title: 'g', specs: [
    { title: 'a', line: 1, tests: [{ results: [{ status: 'passed', duration: 5 }] }] },
    { title: 'b', line: 2, tests: [{ results: [{ status: 'passed', duration: 5 }] }] }] }] }] }));
  let err = '';
  try { execFileSync('node', [path.join(__dirname, 'board-spec-scope.js'), 'merge', '--rec', rec, '--report', report, '--module', path.join(ROOT, 'tools/canon-go'), '--commit', base, '--out', path.join(rec, 'm.gz')], { stdio: 'pipe' }); }
  catch (e) { err = String(e.stderr); assert.strictEqual(e.status, 2); }
  assert.match(err, /"g › b" is in the report but has no recorder row/);
});

console.log(`board-spec-scope-unit: ok (${n} cases)`);
