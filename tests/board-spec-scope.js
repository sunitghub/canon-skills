#!/usr/bin/env node
// board-spec-scope (t-d997, slice 1): the board spec map — which spec tests a change can reach.
//
//   node tests/board-spec-scope.js merge --rec <dir> --report <json> --module <tools/canon-go> --commit <sha> --minutes <m> --out <map.json.gz>
//   node tests/board-spec-scope.js select --map <map.json.gz> [--to <ref>] [--test-list <file>]
//   node tests/board-spec-scope.js replay --map <map.json.gz> [--code-only] <ticket>...
//   node tests/board-spec-scope.js list-board-tickets [--count N]
//
// merge (run by tests/run-board-spec.sh --record-map): joins tests/board-spec-record.js's per-test JS functions, the boardcover board's
// per-test Go counters ($rec/gocov/t<n>, read with `go tool covdata func`, joined to tests/board-spec-funcs.go's ranges), the startup
// Go functions (they count for every test) and the JSON report's status and duration into one gzipped map. It refuses (exit 2) a
// reported test without a recorder row, and a failed flush.
//
// select: diffs the map's commit to --to (default HEAD; the working tree is not read) and prints `full: <first reason>` or the selected
// tests and `selected N of M tests`; --test-list writes Playwright --test-list lines (`<spec> › <describe> › <title>`). The rules:
//   - a changed or deleted line, or an inserted line's place, inside a function goes to the tests that ran its innermost function
//     (JS from Chromium coverage; Go by top-level func, plus every test for a startup func); a function no test ran selects none;
//   - outside any function (top-level JS, Go package vars and init) -> full;
//   - app.html, cockpit.html, any .css, any other file under tools/sprint-check-app/ or tools/canon-go/ that is not a mapped .js/.go
//     (model-tiers.json, themes, go.mod), the spec outside a test body, the tests/board-spec- helper files, tests/fixtures/, the runner, the
//     Playwright config, package.json -> full; a _test.go file selects nothing; any other file (shell tools, docs) selects nothing;
//   - a changed test body selects that test (a body runs from its test's line to the line before the next test, or full when that
//     span holds a describe, a hook or a top-level declaration); a test the map lacks, or one that failed or was skipped while
//     recording, is always selected when anything is; any Go change selects the tests that ran beside their own board or daemon,
//     any change the tests that opened their own browser context; one test of a describe.serial group selects the group.
//   WebKit's set is the selected tests whose title carries @webkit.
//
// replay: each ticket's commits by `Closes: <id>` (head = newest, base = the oldest one's parent; `<id>=<base>..<head>` names them); its changed lines are carried to the
// map's commit through `git diff <ticket head> <map commit>` (an unchanged line keeps its place; one changed in between is changed),
// then selected as above. --code-only leaves the spec file out (a falsifier replay: the test fix must not select the test). One row
// per ticket: selected Chromium/WebKit counts or full, and minutes against a full stamp (Chromium + WebKit; full counts 100 %).
// list-board-tickets: the newest closed tickets whose Closes: commits touch the board or its spec.
'use strict';
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const SPEC = 'tests/sprint-check-app.spec.js';
const git = (...a) => execFileSync('git', a, { cwd: ROOT, encoding: 'utf8', maxBuffer: 1 << 28 });
const die = (msg, code = 2) => { process.stderr.write(`board-spec-scope: ${msg}\n`); process.exit(code); };
function args(argv) {
  const o = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--code-only') o.codeOnly = true;
    else if (a.startsWith('--')) o[a.slice(2)] = argv[++i];
    else o._.push(a);
  }
  return o;
}
const key = t => [...t.title].join(' › ');

// ---- merge ----------------------------------------------------------------------------------------------------------------------
function reportTests(report) {
  const out = [];
  const walk = (suite, titles) => {
    for (const s of suite.suites || []) walk(s, s.title ? [...titles, s.title] : titles);
    for (const spec of suite.specs || []) for (const t of spec.tests || []) {
      const rs = t.results || [];
      out.push({ title: [...titles, spec.title], line: spec.line, status: rs.length ? rs[rs.length - 1].status : 'skipped',
        ms: rs.reduce((n, r) => n + (r.duration || 0), 0) });
    }
  };
  // the top suite is the spec file: its title is the file name, never a describe
  for (const s of report.suites || []) walk(s, []);
  return out;
}
function goFuncs(moduleDir) {
  const out = new Map();   // rel path -> [[name, s, e]]
  const text = execFileSync('go', ['run', path.join(ROOT, 'tests/board-spec-funcs.go'), moduleDir], { encoding: 'utf8', maxBuffer: 1 << 26 });
  for (const line of text.split('\n')) {
    if (!line) continue;
    const [f, name, s, e] = line.split('\t');
    if (!out.has(f)) out.set(f, []);
    out.get(f).push([name, +s, +e]);
  }
  return out;
}
function covered(dir, modulePath, funcs, moduleDir) {
  // `go tool covdata func` lines: <modulePath>/<rel>:<line>:\t<name>\t<pct>%  -> the ast func holding that line, when it ran
  const text = execFileSync('go', ['tool', 'covdata', 'func', '-i', dir], { cwd: moduleDir, encoding: 'utf8', maxBuffer: 1 << 26 });
  const hit = [];
  for (const line of text.split('\n')) {
    const m = /^(\S+?):(\d+):\s+(\S+)\s+([\d.]+)%$/.exec(line.trim());
    if (!m || Number(m[4]) === 0 || !m[1].startsWith(modulePath + '/')) continue;
    const rel = m[1].slice(modulePath.length + 1), ln = +m[2];
    const f = (funcs.get(rel) || []).find(([name, s, e]) => name === m[3].replace(/^.*\./, '') && s <= ln && ln <= e);
    if (f) hit.push(`${rel}\t${f[1]}-${f[2]}`);
  }
  return hit;
}
function merge(o) {
  for (const k of ['rec', 'report', 'module', 'commit', 'out']) if (!o[k]) die(`merge needs --${k}`);
  const moduleDir = path.resolve(o.module);
  const modulePath = /^module\s+(\S+)/m.exec(fs.readFileSync(path.join(moduleDir, 'go.mod'), 'utf8'))[1];
  const moduleRel = path.relative(ROOT, moduleDir).split(path.sep).join('/');
  const rows = fs.readFileSync(path.join(o.rec, 'tests.jsonl'), 'utf8').split('\n').filter(Boolean).map(l => JSON.parse(l));
  const byKey = new Map();
  for (const r of rows) {
    if (r.flush !== 'ok') die(`the Go flush failed after "${r.title.join(' › ')}": ${r.flush}`);
    byKey.set(key(r), r);   // a retried test keeps its last row
  }
  const tests = reportTests(JSON.parse(fs.readFileSync(o.report, 'utf8')));
  for (const t of tests) if (!byKey.has(key(t)) && t.status !== 'skipped') die(`"${t.title.join(' › ')}" is in the report but has no recorder row (the map would miss it)`);
  const funcs = goFuncs(moduleDir);
  const js = {}, go = {};
  const put = (tbl, file, range, i) => { ((tbl[file] ||= { funcs: [], by: {} }).by[range] ||= []).push(i); };
  const startup = covered(path.join(o.rec, 'gocov', 'tstartup'), modulePath, funcs, moduleDir).map(h => `${moduleRel}/${h}`);
  const outTests = tests.map((t, i) => {
    const r = byKey.get(key(t));
    if (!r) return { ...t, unrecorded: true };   // skipped before its hooks ran
    for (const [file, ranges] of Object.entries(r.js)) for (const [s, e] of ranges) put(js, file, `${s}-${e}`, i);
    const dir = path.join(o.rec, 'gocov', `t${r.n}`);
    if (!fs.existsSync(dir)) die(`no Go counters for "${t.title.join(' › ')}" (${dir})`);
    for (const h of covered(dir, modulePath, funcs, moduleDir)) { const [f, rg] = h.split('\t'); put(go, `${moduleRel}/${f}`, rg, i); }
    return { ...t, ownProcess: !!r.ownProcess, ownContext: !!r.ownContext };
  });
  for (const [rel, list] of funcs) {
    const file = `${moduleRel}/${rel}`;
    (go[file] ||= { funcs: [], by: {} }).funcs = list.map(([, s, e]) => [s, e]);
  }
  for (const f of Object.keys(js)) js[f].funcs = Object.keys(js[f].by).map(r => r.split('-').map(Number));
  const map = { schema: 1, commit: o.commit, chromium_minutes: Number(o.minutes) || null, tests: outTests, js, go,
    go_startup: startup.map(h => h.replace('\t', ':')) };
  fs.mkdirSync(path.dirname(o.out), { recursive: true });
  fs.writeFileSync(o.out, zlib.gzipSync(JSON.stringify(map)));
  console.log(`board-spec-scope: map ${o.out}: ${outTests.length} tests, ${Object.keys(js).length} JS files, ${Object.keys(go).length} Go files, ${startup.length} startup funcs, at ${o.commit.slice(0, 8)}`);
}

// ---- select ---------------------------------------------------------------------------------------------------------------------
const loadMap = f => JSON.parse(zlib.gunzipSync(fs.readFileSync(f)));
// hunks of `git diff -U0`: per file, the old-side spots [first, last, removed and added lines] (a pure insertion after line a is
// [a + 0.5, a + 0.5, ...])
function hunks(diffText) {
  const out = new Map(); let file = null, cur = null;
  for (const line of diffText.split('\n')) {
    let m;
    if ((m = /^diff --git a\/(.+) b\/(.+)$/.exec(line))) { file = m[2]; cur = null; if (!out.has(file)) out.set(file, []); }
    else if ((m = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/.exec(line)) && file) {
      const a = +m[1], b = m[2] === undefined ? 1 : +m[2];
      cur = b === 0 ? [a + 0.5, a + 0.5, []] : [a, a + b - 1, []];
      out.get(file).push(cur);
    } else if (cur && /^[-+]/.test(line) && !/^(---|\+\+\+) /.test(line)) cur[2].push(line.slice(1));
  }
  return out;
}
const SPEC_WIDE = [/^tests\/board-spec-[^/]+\.js$/, /^tests\/fixtures\//, /^tests\/run-board-spec\.sh$/, /^playwright\.config\./, /^package(-lock)?\.json$/];
function classify(file) {
  if (file === SPEC) return 'spec';
  if (file.startsWith('tools/canon-go/') && file.endsWith('_test.go')) return 'none';
  if (file.startsWith('tools/canon-go/') && file.endsWith('.go')) return 'go';
  if (/^tools\/sprint-check-app\/static\/.+\.js$/.test(file)) return 'js';
  if (file.startsWith('tools/sprint-check-app/') || file.startsWith('tools/canon-go/')) return 'full';
  if (SPEC_WIDE.some(re => re.test(file))) return 'full';
  return 'none';
}
// the innermost function of `funcs` ([s, e] line ranges) holding [a, b]
function innermost(funcs, a, b) {
  let best = null;
  for (const [s, e] of funcs) if (s <= a && b <= e && (!best || e - s < best[1] - best[0])) best = [s, e];
  return best;
}
// spec test bodies at the map's commit: [first, last, indexes], from a test line up to (not including) the next test line, so a
// line inserted just before the next test (a new test, say) still falls in one. Tests on one line (a `for (...) test(...)` loop:
// reviewer, 2026-11-30) share their body: a change there is every variant's.
function bodies(map, specText) {
  const lines = specText.split('\n');
  const at = new Map();
  map.tests.forEach((t, i) => { if (!at.has(t.line)) at.set(t.line, []); at.get(t.line).push(i); });
  const starts = [...at.keys()].sort((x, y) => x - y);
  return starts.map((ln, k) => [ln, (k + 1 < starts.length ? starts[k + 1] : lines.length + 1) - 0.5, at.get(ln)]);
}
// a line that is not test-body code when it sits at its test's own indentation or less: a describe, hook or test modifier
// (test.<anything>), a declaration, or a control line that can wrap tests (a loop's data or header, an if)
const WIDE_LINE = /^\s*(test\.\w+|(async\s+)?function\s|(const|let|var|class)\s|(for|while|if|else|switch|try)\b|\}?\s*else\b)/;
const indent = l => (/^\s*/.exec(l) || [''])[0].length;
function select(map, changed, specAt) {
  const sel = new Set(), full = [];
  let goChanged = false, any = false;
  for (const [file, spots] of changed) {
    const kind = classify(file);
    if (kind === 'none') continue;
    any = true;
    if (kind === 'full') { full.push(`${file} is board-wide`); continue; }
    if (kind === 'spec') {
      const text = specAt(), lines = text.split('\n'), bs = bodies(map, text);
      for (const [a, b, text] of spots) {
        const body = bs.find(([s, e]) => s <= a && b <= e);
        if (!body) { full.push(`${file}:${Math.floor(a)} is outside any test`); continue; }
        // a body runs to the next test's line, so the span can hold describe-level code after the test's own closing line: a hook,
        // a helper, a new describe. A changed line like that, at the test's indentation or less, is not this test's alone.
        const ind = indent(lines[body[0] - 1]);
        if ((text || []).some(l => WIDE_LINE.test(l) && (indent(l) <= ind || /^\s*test\./.test(l)))) {
          full.push(`${file}:${Math.floor(a)} changes describe-level code`); continue;
        }
        body[2].forEach(i => sel.add(i));
      }
      continue;
    }
    if (kind === 'go') goChanged = true;
    const tbl = (kind === 'go' ? map.go : map.js)[file];
    if (!tbl) { full.push(`${file} is not in the map`); continue; }
    for (const [a, b] of spots) {
      const f = innermost(tbl.funcs, a, b);
      if (!f) { full.push(`${file}:${Math.floor(a)} is outside any function`); continue; }
      const r = `${f[0]}-${f[1]}`;
      if (kind === 'go' && map.go_startup.includes(`${file}:${r}`)) { map.tests.forEach((_, i) => sel.add(i)); continue; }
      for (const i of tbl.by[r] || []) sel.add(i);
    }
  }
  if (full.length) return { full: full[0], reasons: full };
  if (!any) return { tests: [] };
  map.tests.forEach((t, i) => {
    if (t.unrecorded || t.status !== 'passed' || t.ownContext || (goChanged && t.ownProcess)) sel.add(i);
  });
  // a describe.serial group runs as one: its tests depend on each other's state
  const serial = (specAt().match(/test\.describe\.serial\(\s*(['"`])((?:(?!\1).)*)\1/g) || []).map(s => s.replace(/^test\.describe\.serial\(\s*['"`]/, '').slice(0, -1));
  for (const title of serial) {
    const group = map.tests.map((t, i) => [t, i]).filter(([t]) => t.title.includes(title)).map(([, i]) => i);
    if (group.some(i => sel.has(i))) group.forEach(i => sel.add(i));
  }
  return { tests: [...sel].sort((x, y) => x - y) };
}
function changedSince(map, to, paths) {
  return hunks(git('diff', '-U0', '--no-renames', '--no-color', map.commit, to, '--', ...(paths || [])));
}
function minutes(map, idx, webkitMs) {
  const ms = i => map.tests[i].ms || 0;
  const chrAll = map.tests.reduce((n, _, i) => n + ms(i), 0);
  const wk = map.tests.map((t, i) => [t, i]).filter(([t]) => /@webkit/.test(t.title[t.title.length - 1]));
  const wkMs = i => (webkitMs && webkitMs.get(key(map.tests[i]))) || ms(i);
  const wkAll = wk.reduce((n, [, i]) => n + wkMs(i), 0);
  if (idx === null) return { part: 1, full: (chrAll + wkAll) / 60000 };
  const set = new Set(idx);
  const chr = idx.reduce((n, i) => n + ms(i), 0), w = wk.filter(([, i]) => set.has(i));
  const part = (chr + w.reduce((n, [, i]) => n + wkMs(i), 0)) / (chrAll + wkAll || 1);
  return { wk: w.length, part, full: (chrAll + wkAll) / 60000 };
}
function testListLine(t) { return [SPEC, ...t.title].join(' › '); }

function cmdSelect(o) {
  if (!o.map) die('select needs --map');
  const map = loadMap(o.map), to = o.to || 'HEAD';
  const r = select(map, changedSince(map, to), () => git('show', `${map.commit}:${SPEC}`));
  if (r.full) { console.log(`full: ${r.full}`); return; }
  if (o['test-list']) fs.writeFileSync(o['test-list'], r.tests.map(i => testListLine(map.tests[i])).join('\n') + '\n');
  else for (const i of r.tests) console.log(testListLine(map.tests[i]));
  const wk = r.tests.filter(i => /@webkit/.test(map.tests[i].title[map.tests[i].title.length - 1])).length;
  console.log(`selected ${r.tests.length} of ${map.tests.length} tests (${wk} @webkit)`);
}

// ---- replay ---------------------------------------------------------------------------------------------------------------------
function ticketRange(id) {
  // <id>=<base>..<head>: a ticket whose code commits carry no Closes: line (older closes)
  const m = /^[^=]+=([^.]+)\.\.(.+)$/.exec(id);
  if (m) return { base: git('rev-parse', m[1]).trim(), head: git('rev-parse', m[2]).trim() };
  const shas = git('log', '--format=%H', '-E', `--grep=^Closes: ${id}([^0-9a-z]|$)`).split('\n').filter(Boolean);
  if (!shas.length) return null;
  return { head: shas[0], base: git('rev-parse', `${shas[shas.length - 1]}^`).trim() };
}
// carry the ticket's changed spots (at its head) to the map's commit: through `git diff <head> <map commit>`, a line outside every
// hunk shifts by the hunks above it; one inside a hunk changed in between, so it stands for that whole hunk at the map's commit
function carry(spots, between) {
  return spots.map(([a, b, text]) => {
    const move = x => {
      let shift = 0;
      for (const h of between) {
        if (h.b === 0 ? x <= h.a : x < h.a) break;
        if (h.b === 0 || x > h.a + h.b - 1) { shift += h.d - h.b; continue; }
        return null;   // changed in between
      }
      return x + shift;
    };
    const ma = move(a), mb = move(b);
    if (ma === null || mb === null) {
      const h = between.find(h => (h.b === 0 ? false : (a <= h.a + h.b - 1 && b >= h.a)));
      return h ? [h.c, Math.max(h.c, h.c + h.d - 1), text] : [a, b, text];
    }
    return [ma, mb, text];
  });
}
function betweenHunks(from, to, file) {
  const out = [];
  for (const line of git('diff', '-U0', '--no-renames', '--no-color', from, to, '--', file).split('\n')) {
    const m = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/.exec(line);
    if (m) out.push({ a: +m[1], b: m[2] === undefined ? 1 : +m[2], c: +m[3], d: m[4] === undefined ? 1 : +m[4] });
  }
  return out;
}
function newestWebkit() {
  // the newest full WebKit report under .tickets/*/evidence/ (any depth): per-test durations for the WebKit share
  let best = null;
  const walk = d => { let es; try { es = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of es) { const p = path.join(d, e.name); if (e.isDirectory()) walk(p); else if (/^board-spec-webkit-run\d+\.json$/.test(e.name)) { const m = fs.statSync(p).mtimeMs; if (!best || m > best.m) best = { p, m }; } } };
  for (const t of fs.readdirSync(path.join(ROOT, '.tickets'))) walk(path.join(ROOT, '.tickets', t, 'evidence'));
  if (!best) return null;
  const m = new Map();
  for (const t of reportTests(JSON.parse(fs.readFileSync(best.p, 'utf8')))) m.set(key(t), t.ms);
  return m.size >= 100 ? m : null;
}
function cmdReplay(o) {
  if (!o.map) die('replay needs --map');
  const map = loadMap(o.map), wk = newestWebkit();
  const fullM = minutes(map, null, wk).full;
  console.log(`replay against the map at ${map.commit.slice(0, 8)}: ${map.tests.length} tests; a full stamp ${fullM.toFixed(1)} min (Chromium + WebKit)`);
  console.log('ticket\tchromium\twebkit\tshare\tminutes\tsaved\tnote');
  const shares = [];
  for (const id of o._) {
    const r = ticketRange(id);
    if (!r) { console.log(`${id}\t-\t-\t-\t-\t-\tno Closes: commits`); continue; }
    const own = hunks(git('diff', '-U0', '--no-renames', '--no-color', r.base, r.head));
    const changed = new Map();
    for (const [file, spots] of own) {
      if (o.codeOnly && file === SPEC) continue;
      let exists = true; try { execFileSync('git', ['cat-file', '-e', `${map.commit}:${file}`], { cwd: ROOT, stdio: 'ignore' }); } catch { exists = false; }
      changed.set(file, exists ? carry(spots, betweenHunks(r.head, map.commit, file)) : spots);
    }
    const s = select(map, changed, () => git('show', `${map.commit}:${SPEC}`));
    if (s.full) { shares.push(1); console.log(`${id}\tfull\tfull\t100%\t${fullM.toFixed(1)}\t0.0\t${s.full}`); continue; }
    const m = minutes(map, s.tests, wk);
    shares.push(m.part);
    console.log(`${id}\t${s.tests.length}\t${m.wk}\t${(m.part * 100).toFixed(0)}%\t${(m.part * fullM).toFixed(1)}\t${((1 - m.part) * fullM).toFixed(1)}\t${s.tests.length ? '' : 'no board change'}`);
    if (o.show) for (const i of s.tests) console.log(`\t${testListLine(map.tests[i])}`);
  }
  if (shares.length) {
    const sorted = [...shares].sort((x, y) => x - y), med = sorted[Math.floor((sorted.length - 1) / 2)];
    console.log(`median share ${(med * 100).toFixed(0)}% of a full stamp over ${shares.length} ticket(s)`);
  }
}
function cmdList(o) {
  const n = Number(o.count) || 20, seen = [];
  const log = git('log', '--format=%x00%B', '--name-only', '-E', '--grep=Closes: t-[0-9a-z]{4}');
  for (const chunk of log.split('\x00').slice(1)) {
    const id = (/Closes: (t-[0-9a-z]{4})/.exec(chunk) || [])[1];
    if (!id || seen.includes(id)) continue;
    let status = ''; try { status = (/^status: (\S+)/m.exec(fs.readFileSync(path.join(ROOT, '.tickets', id, 'ticket.md'), 'utf8')) || [])[1]; } catch {}
    if (status !== 'closed') continue;   // a replay needs the ticket's whole change
    if (/^(tools\/sprint-check-app\/|tools\/canon-go\/internal\/board\/|tests\/sprint-check-app\.spec\.js)/m.test(chunk)) seen.push(id);
    if (seen.length >= n) break;
  }
  console.log(seen.join(' '));
}

if (require.main === module) {
  const [cmd, ...rest] = process.argv.slice(2);
  const o = args(rest);
  if (cmd === 'merge') merge(o);
  else if (cmd === 'select') cmdSelect(o);
  else if (cmd === 'replay') cmdReplay(o);
  else if (cmd === 'list-board-tickets') cmdList(o);
  else die('usage: merge | select | replay | list-board-tickets (see the header)');
}
module.exports = { hunks, classify, innermost, select, carry, bodies, reportTests, minutes };
