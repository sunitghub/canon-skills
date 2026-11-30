// board-spec-record (t-d997): while tests/run-board-spec.sh --record-map runs, record what each board spec test executes.
// Loaded by tests/sprint-check-app.spec.js only when BOARD_SPEC_RECORD names the recording folder; it is never loaded otherwise.
//
// Per test it appends one JSON line to $BOARD_SPEC_RECORD/tests.jsonl:
//   n       the test's flush index (a counter file in the folder, so a restarted worker never reuses one)
//   title   the test's title path below the file (describe titles, then the test title); line: its line in the spec
//   status  Playwright's status for it; js: { repo path: [[first line, last line], ...] } of each JS function it ran at least once
//           (Chromium block coverage of every page of its context, from the page's creation; the whole-script function is left out:
//           the selector treats top-level code as board-wide); ownProcess: a canon-go board or daemon the spec started was alive;
//           ownContext: the test opened its own browser context (its pages are not recorded); flush: 'ok' or the Go flush's error.
// After the line it POSTs the board's /__spec-cover/flush?test=<n> (a -tags boardcover board), which writes that test's Go
// counters to $GOCOVERDIR/t<n>/ and clears them. Must be required before the spec takes child_process.spawn.
const fs = require('fs');
const path = require('path');
const cp = require('child_process');

module.exports = function record(test) {
  const dir = process.env.BOARD_SPEC_RECORD;
  const base = process.env.SPRINT_CHECK_BASE || 'http://localhost:8423';
  const repo = path.join(__dirname, '..');
  const out = path.join(dir, 'tests.jsonl');
  const counter = path.join(dir, 'counter');

  // a canon-go process the spec starts (its own board, a daemon) lives across tests: every test that runs while one is alive is marked
  const alive = new Set();
  const spawn = cp.spawn;
  cp.spawn = function (cmd, ...rest) {
    const p = spawn.call(this, cmd, ...rest);
    if (path.basename(String(cmd)).startsWith('canon-go')) {
      alive.add(p);
      p.on('exit', () => alive.delete(p));
    }
    return p;
  };

  let current = null;
  const nextIndex = () => {
    let n = 0;
    try { n = Number(fs.readFileSync(counter, 'utf8')) || 0; } catch {}
    fs.writeFileSync(counter, String(n + 1));
    return n;
  };
  // /static/<name> -> its file in the repo; an inline or other script is left to the HTML rule (any app.html change is board-wide)
  const repoPath = url => {
    try {
      const u = new URL(url);
      return u.pathname.startsWith('/static/') ? `tools/sprint-check-app${u.pathname}` : null;
    } catch { return null; }
  };
  const lineAt = source => {
    const starts = [0];
    for (let i = 0; i < source.length; i++) if (source.charCodeAt(i) === 10) starts.push(i + 1);
    return off => { let lo = 0, hi = starts.length - 1; while (lo < hi) { const m = (lo + hi + 1) >> 1; if (starts[m] <= off) lo = m; else hi = m - 1; } return lo + 1; };
  };
  const add = (entries, js) => {
    for (const e of entries) {
      const file = repoPath(e.url);
      if (!file || !e.source) continue;
      const at = lineAt(e.source), seen = new Set(js[file] || []);
      for (const f of e.functions) {
        const r = f.ranges[0];
        if (!r || r.count === 0 || (r.startOffset === 0 && r.endOffset >= e.source.length)) continue;
        seen.add(`${at(r.startOffset)}-${at(r.endOffset - 1)}`);
      }
      js[file] = [...seen];
    }
  };
  const start = p => p.coverage.startJSCoverage({ resetOnNavigation: false }).catch(() => {});

  test.beforeEach(async ({ page, context, browser }) => {
    current = { pages: new Set([page]), ownContext: false, ownProcess: alive.size > 0 };
    if (!browser.__specRecord) {
      const newContext = browser.newContext.bind(browser);
      browser.newContext = (...a) => { if (current) current.ownContext = true; return newContext(...a); };
      browser.__specRecord = true;
    }
    context.on('page', p => { if (current) { current.pages.add(p); start(p); } });
    await start(page);
  });

  test.afterEach(async ({}, testInfo) => {
    const rec = current; current = null;
    const js = {};
    for (const p of rec.pages) {
      if (p.isClosed()) continue;
      try { add(await p.coverage.stopJSCoverage(), js); } catch {}
    }
    const n = nextIndex();
    let flush = 'ok';
    try {
      const r = await fetch(`${base}/__spec-cover/flush?test=${n}`, { method: 'POST' });
      if (r.status !== 204) flush = `HTTP ${r.status}: ${(await r.text()).slice(0, 200)}`;
    } catch (e) { flush = String(e && e.message || e); }
    fs.appendFileSync(out, JSON.stringify({
      n, title: testInfo.titlePath.slice(1), line: testInfo.line, status: testInfo.status,
      js: Object.fromEntries(Object.entries(js).map(([f, l]) => [path.relative(repo, path.join(repo, f)), l.map(s => s.split('-').map(Number))])),
      ownProcess: rec.ownProcess || alive.size > 0, ownContext: rec.ownContext, flush,
    }) + '\n');
  });
};
