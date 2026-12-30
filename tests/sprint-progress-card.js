#!/usr/bin/env node
// sprint-progress-card (t-5ef8) — protects the Cockpit rail's Sprint progress card: the fold (sprintProgress) and the live render
// (progressCardHtml with `live`) of tools/sprint-check-app/static/sprint-progress-card.js, the REAL module the board and the shell load.
// Every row of acceptance.md's state table goes through both: the current node, the tone, the status words and the done rows. The rail
// itself (what it fetches, when, and that a switched tab keeps its card) is the board spec's "Sprint progress card in the rail" group.
const path = require('path');
const { pathToFileURL } = require('url');

const CARD = path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'sprint-progress-card.js');
// t-9cc4: a start with no end is running only for some hours: now is just after the fixtures
Date.now = () => Date.parse('2026-11-19T11:00:00.000Z');
import(pathToFileURL(CARD).href).then(({ buildStamps, sprintStage, waitingOn, WAIT_LABEL, closeParent, lightFromEvents, sprintProgress, progressCardHtml, ticketMode, MODES, stepStartTimes, firstClosing, rowStates, topModel, ROW_END, INLINE_GATES, reportFacts, wrapupRows, shortModel, when, fullWhen, groupRows, setupLine, ticketNodes, needsStampCheck }) => {
  let fails = 0;
  function ok(name, cond, detail) {
    if (cond) console.log('  ok   ' + name);
    else { fails++; console.log('  FAIL ' + name + (detail != null ? '  => ' + JSON.stringify(detail) : '')); }
  }
  // pipeline nodes as GET /api/v1/pipeline serves them (shared with the board spec's rail stubs)
  const SERVED = require('./fixtures/sprint-progress-nodes.json');
  const NODES = ticketNodes(SERVED, [], {}, { planTier: 'high-risk' });   // t-59b7: the cases below are a ticket whose tier-gated gates run
  const fresh = (exit = '0') => ({ kind: 'fresh', exit });
  const OK = { verdicts: { 'test-sh': fresh(), 'test-sh-fast': fresh() } };   // t-59b7: the check accepts both logs
  const said = data => ({ verdicts: { [data.name]: fresh(data.exit) } });   // t-59b7: the check agrees with the stamp's own exit
  const IDS = NODES.filter(n => n.only !== 'manual').map(n => n.id);   // a Normal ticket's rows: a Manual-only node (your-test) is not drawn
  const DRAWN = IDS.flatMap(id => (id === 'build' ? [id, 'confirm-close'] : [id]));   // t-fdab: the card draws Confirm close first under Close
  const events = list => list.map(([kind, data], i) => ({ kind, ts: `2026-11-19T10:00:0${i}.000Z`, data: { ticket: 't-1', ...(data || {}) } }));
  const rows = html => [...html.matchAll(/<li class="spc-row([^"]*)" data-spc-row="([^"]+)"/g)].map(m => ({ cls: m[1], id: m[2] }));
  // t-985c: the status is the current row's title ("<Step>: <status>…") or, with no current row, the head line
  const statusOf = html => { const t = /class="spc-row[^"]* cur"[^>]*title="([^"]*)"/.exec(html); if (t) return t[1]; return (/<div class="spc-status"[^>]*>([^<]*)</.exec(html) || /class="spc-switch"[^>]*title="([^"]*)"/.exec(html) || [])[1] || ''; };

  // [name, events (oldest first), options, current node, tone, words the status line holds]
  const STATES = [
    ['no sprint events', [], {}, '', 'idle', ['Not started']],
    ['started, plan empty', [['sprint.started']], {}, 'plan', 'blue', ['Writing the plan']],
    ['started, plan written', [['sprint.started']], { planWritten: true }, 'approve-plan', 'red', ['Waiting on you']],
    ['spec check running', [['sprint.started'], ['gate.started', { role: 'speccheck' }]], {}, 'spec-check', 'amber', ['Spec check: Running']],
    ['spec check finished', [['gate.finished', { role: 'speccheck', verdict: 'READY' }]], {}, 'approve-plan', 'red', ['Waiting on you']],
    ['plan approved', [['sprint.started'], ['plan.approved']], {}, 'build', 'blue', ['Implementing']],
    ['reviewer running', [['plan.approved'], ['gate.started', { role: 'reviewer', attempt: '2' }]], {}, 'reviewer', 'amber', ['Reviewer: Running · attempt 2']],
    ['reviewer finished', [['gate.finished', { role: 'reviewer', verdict: 'YES' }]], {}, 'security-review', 'blue', ['In your session']],
    ['evaluator running', [['gate.started', { role: 'evaluator', attempt: '1' }]], {}, 'eval', 'amber', ['Evaluator: Running · attempt 1']],
    ['second eval running', [['gate.started', { role: 'evaluator2' }]], {}, 'eval', 'amber', ['Evaluator: Running']],
    ['evaluator failed', [['gate.finished', { role: 'evaluator', verdict: 'fail' }]], {}, 'eval', 'red', ['Evaluator: fail']],
    ['evaluator other verdict', [['gate.finished', { role: 'evaluator', verdict: 'error' }]], {}, 'eval', 'red', ['Evaluator: error']],
    ['reviewer refused', [['gate.rejected', { role: 'reviewer', reason: 'stale' }]], {}, 'reviewer', 'red', ['Close refused', 'stale']],
    ['evaluator refused', [['gate.rejected', { role: 'evaluator', reason: 'stale' }]], {}, 'eval', 'red', ['Close refused', 'stale']],
    ['evaluator refused, naming its log (t-ca5c)', [['gate.rejected', { role: 'evaluator', reason: 'stale_evidence', check: 'go', log_kind: 'stale' }]], {}, 'eval', 'red', ['Close refused', 'stale_evidence']],
    ['gate refused for a missed step (t-7f89)', [['gate.rejected', { role: 'evaluator', reason: 'step_missed', check: 'doc-audit' }]], {}, 'eval', 'red', ['Gate refused', 'doc-audit']],
    ['evaluator passed', [['gate.finished', { role: 'evaluator', verdict: 'pass' }]], {}, '', 'blue', ['Ready to close']],
    ['close confirmed (t-9cc4: Build ends, Closing is active)', [['plan.approved'], ['close.confirmed']], {}, '', 'blue', ['Close confirmed']],
    ['closed', [['plan.approved'], ['sprint.completed']], {}, '', 'green', ['Closed']],
    ['needs you while building', [['plan.approved']], { needsYou: true }, 'build', 'red', ['Needs you', 'Implementing']],
    ['needs you does not wake an idle card', [], { needsYou: true }, '', 'idle', ['Not started']],
    ['needs you does not reopen a closed sprint', [['sprint.completed']], { needsYou: true }, '', 'green', ['Closed']],
    // t-985c: the close began; the switch's own outcomes
    ['close started', [['plan.approved'], ['close.started']], {}, 'code-simplifier', 'blue', ['Closing']],
    ['switch not taken', [['plan.approved'], ['build.switch', { outcome: 'not_taken', attempts: '3' }]], {}, 'build', 'red', ['Build switch: the continue line was not taken (3 tries); type continue']],
    ['switch not at rest', [['plan.approved'], ['build.switch', { outcome: 'not_at_rest', reason: 'not_quiet' }]], {}, 'build', 'red', ['Build switch: the session was not ready (not_quiet)']],
    ['switch write error', [['plan.approved'], ['build.switch', { outcome: 'write_error' }]], {}, 'build', 'red', ['Build switch: could not type into the session']],
    ['switch started', [['plan.approved'], ['build.switch', { outcome: 'started' }]], {}, 'build', 'blue', ['Implementing']],
    // t-15e9: the daemon is about to type the stage's /model and continue line: the status line says so until an outcome lands
    ['switch pending (build)', [['plan.approved'], ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'sonnet' }]], {}, 'build', 'blue', ['Switching to Sonnet for Build\u2026']],
    ['switch pending (close)', [['plan.approved'], ['close.started'], ['build.switch', { stage: 'close', line: 'switch', outcome: 'pending', model: 'claude-opus-5.5' }]], {}, '', 'blue', ['Switching to Opus 5.5 for the close\u2026']],
    // t-beed: a switch back to Plan (a refused --quick start) is the Plan row, never Build (this row expected build before)
    ['switch pending (back to plan)', [['sprint.started'], ['build.switch', { stage: 'plan', line: 'switch', outcome: 'pending', model: 'opus' }]], {}, 'plan', 'blue', ['Switching to Opus for Plan\u2026']],
    ['back to plan, started', [['sprint.started'], ['build.switch', { stage: 'plan', line: 'continue', outcome: 'started' }]], {}, 'plan', 'blue', ['Writing the plan']],
    ['back to plan, started, plan written', [['sprint.started'], ['build.switch', { stage: 'plan', line: 'continue', outcome: 'started' }]], { planWritten: true }, 'approve-plan', 'red', ['Waiting on you: approve the plan']],
    ['back to plan, not taken', [['sprint.started'], ['build.switch', { stage: 'plan', line: 'continue', outcome: 'not_taken', attempts: '3' }]], {}, 'plan', 'red', ['Plan switch: the continue line was not taken (3 tries); type continue']],
    ['pending, then started', [['plan.approved'], ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'sonnet' }], ['build.switch', { stage: 'build', line: 'continue', outcome: 'started' }]], {}, 'build', 'blue', ['Implementing']],
    ['pending, then not taken', [['plan.approved'], ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'sonnet' }], ['build.switch', { stage: 'build', line: 'continue', outcome: 'not_taken', attempts: '3' }]], {}, 'build', 'red', ['Build switch: the continue line was not taken (3 tries); type continue']],
    ['a restore record never moves the card', [['plan.approved'], ['build.switch', { outcome: 'started' }], ['model.default', { outcome: 'restore_failed', reason: 'not_saved' }]], {}, 'build', 'blue', ['Implementing']],
  ];
  for (const [name, evs, opts, cur, tone, words] of STATES) {
    const st = sprintProgress(NODES, events(evs), opts);
    const own = rowStates(NODES, events(evs));
    const html = progressCardHtml(NODES, 'normal', { ...st, rows: own });
    const r = rows(html), curRows = r.filter(x => / cur\b/.test(x.cls)).map(x => x.id);
    const done = r.filter(x => / done\b/.test(x.cls)).map(x => x.id);
    const status = statusOf(html);
    // t-bcc1: done = the rows whose own end event exists (never the rows above the current one), the current row excepted
    const wantDone = tone === 'green' ? DRAWN : DRAWN.filter(id => own[id].state === 'done' && id !== cur);
    ok(`${name}: current ${cur || '(none)'}`, (cur ? curRows.length === 1 && curRows[0] === cur : curRows.length === 0) && st.cur === cur, { st, curRows });
    ok(`${name}: tone ${tone}`, st.tone === tone && html.includes(`data-tone="${tone}"`), st.tone);
    ok(`${name}: status says ${words.join(' + ')}`, words.every(w => status.includes(w)), status);
    ok(`${name}: done rows`, JSON.stringify(done) === JSON.stringify(wantDone), done);
    ok(`${name}: the pulse marker is on a pending switch only`, (html.match(/data-pulse="1"/g) || []).length === (name.startsWith('switch pending') ? 1 : 0), st.pulse);
    // t-7632: a failed switch is said on a red line even with a current row; a pending one only in the setup line's tag
    if (/switch (not|write)|then not taken|plan, not taken/.test(name)) ok(`${name}: the failed switch is a line on screen`, html.includes(`<div class="spc-status">${st.status}</div>`), html.slice(0, 300));
    if (name.startsWith('switch pending')) ok(`${name}: a tag, no status line`, /class="spc-switch"/.test(html) && !html.includes('class="spc-status"'), html.slice(0, 400));
    ok(`${name}: no status line under a row, no box, no event strip`, !/<span class="spc-status">/.test(html) && !html.includes('spc-evs'), null);
    ok(`${name}: the current row's title is also its aria-label`, !cur || /class="spc-row[^"]* cur"[^>]*title="([^"]*)" aria-label="\1"/.test(html), null);
  }

  // t-15e9, t-7632: a pending switch is a small pulsing tag on the setup line; one that needs the person is the red line instead
  {
    const pend = events([['plan.approved'], ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'sonnet' }]]);
    const card = (o, setup) => { const st = sprintProgress(NODES, pend, o); return { st, html: progressCardHtml(NODES, 'normal', { ...st, setup, rows: rowStates(NODES, pend) }) }; };
    const need = card({ needsYou: true }, 'Balanced · Balanced checks');
    ok('pending + needs you: red, no pulse', need.st.pulse === false && need.st.tone === 'red');
    ok('pending + needs you: no tag, the red status line', !need.html.includes('spc-switch') && need.html.includes('<div class="spc-status">Needs you · Switching to Sonnet for Build\u2026</div>'), need.html.slice(0, 400));
    const tag = '<span class="spc-switch" data-pulse="1" role="img" title="Switching to Sonnet for Build\u2026" aria-label="Switching to Sonnet for Build\u2026">\u2192 Sonnet</span>';
    const h = card({}, 'Balanced · Balanced checks').html;
    ok('the tag ends the setup line and carries the full sentence', h.includes(`<span class="spc-setup-t">Balanced · Balanced checks</span>${tag}</div>`), h.slice(0, 500));
    const bare = card({}, '').html;
    ok('no setup text: the tag alone in the same place, with no preset tooltip', bare.includes(`<div class="spc-setup">${tag}</div>`), bare.slice(0, 400));
    const unnamed = sprintProgress(NODES, events([['plan.approved'], ['build.switch', { stage: 'build', outcome: 'pending' }]]), {});
    ok('a switch naming no model', progressCardHtml(NODES, 'normal', unnamed).includes('>\u2192 next model</span>'));
  }

  // the newest event decides, whatever order the snapshot lists them in; an event with no usable ts counts as oldest
  {
    const st = sprintProgress(NODES, [{ kind: 'gate.started', ts: '2026-11-19T10:05:00.000Z', data: { role: 'reviewer' } }, { kind: 'plan.approved', ts: '2026-11-19T10:01:00.000Z', data: {} }, { kind: 'sprint.started', ts: 'not a time', data: {} }]);
    ok('the newest event by ts decides, not the list order', st.cur === 'reviewer' && st.tone === 'amber', st);
    ok('a missing or non-array event list is "Not started"', sprintProgress(NODES, null).status === 'Not started' && sprintProgress(NODES, [null, {}]).tone === 'idle');
  }

  // edges of the fold the state table does not reach (the mutation sweep found them unpinned)
  {
    ok('a gate with no role: "Running", no row', sprintProgress(NODES, events([['gate.started', {}]])).status === 'Running' && sprintProgress(NODES, events([['gate.started', {}]])).cur === '');
    ok('a running gate never repeats its name (user, t-985c)', sprintProgress(NODES, events([['gate.started', { role: 'evaluator', attempt: '2' }]])).status === 'Running · attempt 2');
    const unk = sprintProgress(NODES, events([['some.future_kind']]));
    // t-e371: the card never prints an event's kind; a kind with no status of its own leaves the previous one
    ok('a kind the card does not know is never shown', unk.tone === 'idle' && unk.cur === '' && unk.status === 'Not started', unk);
    const after = sprintProgress(NODES, events([['plan.approved'], ['some.future_kind'], ['implement.started']]));
    ok('a kind with no status after approval keeps Implementing', after.status === 'Implementing' && after.cur === 'build', after);
    for (const k of ['wrapup.gate_started', 'wrapup.gate_finished']) {
      const w = sprintProgress(NODES, events([['plan.approved'], ['close.started'], [k, { gate: 'doc-audit', result: 'ran' }]]));
      const html = progressCardHtml(NODES, 'normal', { ...w, rows: rowStates(NODES, events([['plan.approved'], ['close.started'], [k, { gate: 'doc-audit', result: 'ran' }]])) });
      ok(`${k} newest: its status, and no kind in the card`, w.status === (k.endsWith('started') ? 'Running' : 'Closing') && !html.includes(k), [w, html.slice(0, 120)]);
    }
    const nokind = sprintProgress(NODES, [{ ts: '2026-11-19T10:00:00.000Z', data: {} }]);
    ok('an event with no kind is ignored', nokind.status === 'Not started', nokind);
    const tie = sprintProgress(NODES, [{ kind: 'plan.approved', ts: '2026-11-19T10:00:00.000Z', data: {} }, { kind: 'gate.started', ts: '2026-11-19T10:00:00.000Z', data: { role: 'reviewer' } }]);
    ok('two events at the same ts: the later one in the list decides', tie.cur === 'reviewer', tie);
    const nonodes = sprintProgress(null, events([['gate.finished', { role: 'reviewer' }]]));
    ok('no node list: the fold still answers (no node after Reviewer)', nonodes.tone === 'blue' && nonodes.cur === '', nonodes);
    ok('no node list: the card draws no rows', !progressCardHtml(null, 'normal', { ...sprintProgress(null, []), events: [] }).includes('spc-row'));
    const first = progressCardHtml(NODES, 'normal', { cur: 'start', tone: 'blue', status: 'S', closed: false });
    ok('the first node current: its status in its own title', /data-spc-row="start" title="Start: S"/.test(first) && !first.includes('spc-status'), first);
  }

  // a skipped node keeps .gone and is never .done (a light-check ticket skips the wrapup rows); the Manual head (t-f38f: Lite is gone); Normal has no head (the rail's label says Sprint progress)
  {
    ok('Manual: the Manual-only node is drawn', rows(progressCardHtml(NODES, 'manual', { ...sprintProgress(NODES, []), events: [] })).some(x => x.id === 'your-test'));
    ok('Normal: the Manual-only node is not drawn', !rows(progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, []), events: [] })).some(x => x.id === 'your-test'));
    const lite = progressCardHtml(NODES, 'normal+light', { ...sprintProgress(NODES, events([['gate.started', { role: 'evaluator' }]])), events: [] });
    const r = rows(lite);
    ok('Light: a skipped node before the current one stays gone, not done', r.find(x => x.id === 'reviewer').cls.includes('gone') && !r.find(x => x.id === 'reviewer').cls.includes('done'));
    ok('Light: a kept node before the current one with no end event of its own is NOT done (t-bcc1)', !r.find(x => x.id === 'security-review').cls.includes('done'));
    ok('Manual: the head names the option', progressCardHtml(NODES, 'manual', { ...sprintProgress(NODES, []), events: [] }).includes('<div class="spc-head">a Manual ticket</div>'));
    ok('Lite is gone: no Lite or both tab', !MODES.some(m => ['lite', 'both'].includes(m[0])));
    ok('Normal: no head', !progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, []), events: [] }).includes('spc-head'));
  }

  // t-985c: a status with no row (role=sprint refusal, the QA record) is the head line; the rows already passed stay done
  {
    const ref = sprintProgress(NODES, events([['plan.approved'], ['gate.started', { role: 'evaluator' }], ['gate.rejected', { role: 'sprint', reason: 'manual_qa' }]]));
    const h = progressCardHtml(NODES, 'normal', ref);
    ok('a role=sprint refusal is on no row, red, says what to do', ref.cur === '' && ref.tone === 'red' && statusOf(h) === 'Waiting on you: record your manual check', ref);
    const hr = progressCardHtml(NODES, 'normal', { ...ref, rows: rowStates(NODES, events([['plan.approved'], ['gate.started', { role: 'evaluator' }], ['gate.rejected', { role: 'sprint', reason: 'manual_qa' }]])) });
    ok('under it only the rows with their own end event are done (t-bcc1): plan, approve plan, build', rows(hr).filter(x => / done\b/.test(x.cls)).map(x => x.id).join() === 'plan,approve-plan,build', rows(hr));
    const ev = sprintProgress(NODES, events([['gate.started', { role: 'evaluator' }], ['gate.rejected', { role: 'evaluator', reason: 'manual_qa' }]]));
    ok('check-evidence\'s manual_qa (role evaluator, the VM case): on the Evaluator row, the person\'s step', ev.cur === 'eval' && ev.status === 'Waiting on you: record your manual check', ev);
    const cleared = sprintProgress(NODES, events([['gate.rejected', { role: 'evaluator', reason: 'manual_qa' }], ['manual_qa.recorded', { result: 'pass' }]]));
    ok('...and the QA record clears it', cleared.tone === 'blue' && cleared.status === 'Manual check recorded', cleared);
    const other = sprintProgress(NODES, events([['plan.approved'], ['gate.rejected', { role: 'sprint', reason: 'integrity' }]]));
    // t-37c7 (user 11-29, amends t-985c before the close only): a premature sprint complete keeps Build current, red
    ok('a role=sprint refusal before the close keeps Build current: Close refused + reason', other.cur === 'build' && other.tone === 'red' && other.status === 'Close refused: integrity', other);
    const conf = sprintProgress(NODES, events([['plan.approved'], ['close.confirmed'], ['gate.rejected', { role: 'sprint', reason: 'missed: pre-gate' }]]));
    ok('t-37c7: the yes, then a premature complete: red, no row (t-9cc4: Build ended at the yes)', conf.cur === '' && conf.tone === 'red' && conf.status === 'Close refused: missed: pre-gate', conf);
    const late = sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['gate.rejected', { role: 'sprint', reason: 'integrity' }]]));
    ok('t-37c7: a role=sprint refusal after the close began stays on no row (t-985c)', late.cur === '' && late.status === 'Close refused: integrity', late);
    const began = sprintProgress(NODES, events([['plan.approved'], ['close.confirmed'], ['close.started']]));
    ok('t-37c7: close.started after the yes: the first closing row is current', began.cur === firstClosing(NODES, 'normal') && began.status === 'Closing', began);
    const mid = sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['close.confirmed']]));
    ok('t-37c7: the yes during the close keeps the closing row', mid.cur === firstClosing(NODES, 'normal') && mid.status === 'Close confirmed', mid);
    const evp = sprintProgress(NODES, events([['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'pass' }], ['close.confirmed']]));
    ok('t-37c7: the yes after an evaluator pass leaves Move to Done alone (t-9cc4)', evp.cur === '' && evp.status === 'Close confirmed', evp);
    // t-37c7 (reviewer + sweep): each way the close begins ends the pre-close rule; manual_qa and other roles never take it
    for (const [why, ev] of [['a wrapup gate', ['wrapup.gate_started', { gate: 'doc-audit' }]], ['a reviewer gate', ['gate.started', { role: 'reviewer' }]], ['an evaluator gate', ['gate.finished', { role: 'evaluator', verdict: 'fail' }]], ['a second eval', ['gate.started', { role: 'evaluator2' }]]]) {
      const x = sprintProgress(NODES, events([['plan.approved'], ev, ['gate.rejected', { role: 'sprint', reason: 'integrity' }]]));
      ok(`t-37c7: a role=sprint refusal after ${why} stays on no row`, x.cur === '' && x.status === 'Close refused: integrity', x);
    }
    const mq = sprintProgress(NODES, events([['plan.approved'], ['gate.rejected', { role: 'sprint', reason: 'manual_qa' }]]));
    ok('t-37c7: manual_qa before the close keeps t-985c (no row, its own status)', mq.cur === '' && mq.status === 'Waiting on you: record your manual check', mq);
    const or = sprintProgress(NODES, events([['plan.approved'], ['gate.rejected', { role: 'other', reason: 'integrity' }]]));
    ok('t-37c7: only role sprint keeps the row', or.cur === '', or);
    const tm = events([['plan.approved'], ['close.confirmed'], ['sprint.completed']]);
    ok('t-37c7: close.confirmed dates no row; sprint.completed dates Close', stepStartTimes(NODES, tm.slice(0, 2)).close === undefined && stepStartTimes(NODES, tm).close === Date.parse(tm[2].ts), stepStartTimes(NODES, tm));
    const rec = sprintProgress(NODES, events([['gate.started', { role: 'evaluator' }], ['gate.rejected', { role: 'sprint', reason: 'manual_qa' }], ['manual_qa.recorded', { result: 'pass' }]]));
    ok('the QA record clears the refusal: blue, recorded', rec.cur === '' && rec.tone === 'blue' && rec.status === 'Manual check recorded', rec);
    const bad = sprintProgress(NODES, events([['manual_qa.recorded', { result: 'fail' }]]));
    ok('a failed QA record: red, failed', bad.tone === 'red' && bad.status === 'Manual check failed', bad);
    // t-a238: the person's waiver reads waived with their name, never recorded; the your-test row is done
    const wv = sprintProgress(NODES, events([['manual_qa.recorded', { result: 'waived', by: 'Sunit J' }]]));
    ok('a waived QA record: blue, waived by the person', wv.tone === 'blue' && wv.status === 'Manual check waived by Sunit J', wv);
    const wv0 = sprintProgress(NODES, events([['manual_qa.recorded', { result: 'waived' }]]));
    ok('a waived record with no name: waived, no "by"', wv0.status === 'Manual check waived', wv0);
    ok('your test: a waived record is done', rowStates(NODES, events([['manual_qa.recorded', { result: 'waived', by: 'x' }]]))['your-test'].state === 'done');
    ok('Light: the close starts at the first row that runs', firstClosing(NODES, 'normal+light') === 'security-review' && sprintProgress(NODES, events([['close.started']]), { mode: 'normal+light' }).cur === 'security-review');
    ok('Manual: Your test is not the close\'s first row', firstClosing(NODES, 'manual') === 'code-simplifier');
  }

  // t-985c: each started step's start time (only starts, user), right-aligned; a skipped row keeps its note; the preview has none
  {
    const at = mm => `2026-11-19T10:${mm}:00.000Z`, hm = t => new Date(t).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
    const evs = [
      { kind: 'sprint.started', ts: at('00'), data: {} }, { kind: 'gate.started', ts: at('02'), data: { role: 'speccheck' } },
      { kind: 'plan.approved', ts: at('05'), data: {} }, { kind: 'implement.started', ts: at('06'), data: {} },
      { kind: 'close.started', ts: at('20'), data: {} }, { kind: 'gate.started', ts: at('25'), data: { role: 'reviewer' } },
      { kind: 'gate.started', ts: at('30'), data: { role: 'evaluator' } }, { kind: 'gate.started', ts: at('40'), data: { role: 'evaluator', attempt: '2' } },
    ];
    const t = stepStartTimes(NODES, evs);
    ok('start times by step', t.start === Date.parse(at('00')) && t.plan === Date.parse(at('00')) && t['spec-check'] === Date.parse(at('02')) && t['approve-plan'] === Date.parse(at('05'))
      && t.build === Date.parse(at('06')) && t['code-simplifier'] === Date.parse(at('20')) && t.reviewer === Date.parse(at('25')), t);
    ok('the evaluator\'s newest start counts', t.eval === Date.parse(at('40')), t.eval);
    ok('no Cockpit switch: Build starts at the approval', stepStartTimes(NODES, evs.filter(e => e.kind !== 'implement.started')).build === Date.parse(at('05')));
    ok('a started switch is Build\'s start; a failed one is not', stepStartTimes(NODES, [{ kind: 'build.switch', ts: at('07'), data: { outcome: 'started' } }]).build === Date.parse(at('07'))
      && stepStartTimes(NODES, [{ kind: 'build.switch', ts: at('07'), data: { outcome: 'not_taken' } }]).build === undefined);
    // t-beed: a switch back to Plan never dates Build; a stage-build one and an old one with no stage still do
    ok('a started switch back to Plan is not Build\'s start', stepStartTimes(NODES, [{ kind: 'build.switch', ts: at('07'), data: { stage: 'plan', outcome: 'started' } }]).build === undefined
      && stepStartTimes(NODES, [{ kind: 'build.switch', ts: at('07'), data: { stage: 'build', outcome: 'started' } }]).build === Date.parse(at('07')));
    ok('a wrapup row with its own start event', stepStartTimes(NODES, [{ kind: 'wrapup.gate_started', ts: at('21'), data: { gate: 'doc-audit' } }])['doc-audit'] === Date.parse(at('21')));
    // t-e7f6: now is the same day, so each time is the clock alone; a row is its own <li> (a group's parent holds its children)
    const html = progressCardHtml(NODES, 'normal+light', { ...sprintProgress(NODES, evs, { mode: 'normal+light' }), times: stepStartTimes(NODES, evs, 'normal+light'), now: Date.parse(at('50')) });
    const chunks = html.split('<li').map(x => x.split('</li>')[0]);
    const li = id => chunks.find(x => x.includes(`data-spc-row="${id}"`)) || '';
    ok('a started row shows its start time, right-aligned', li('approve-plan').includes(`<span class="spc-t" title="${new Date(at('05')).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' })}">${hm(at('05'))}</span>`), li('approve-plan'));
    ok('a skipped row keeps its note and no time', li('reviewer').includes('<span class="spc-note skip" tabindex="0" title="Skipped by the light check" aria-label="Skipped by the light check">Skipped</span>') && !li('reviewer').includes('skipped · ') && !li('reviewer').includes('spc-t'), li('reviewer'));
    ok('a step not started shows no time', !li('close').includes('spc-t'));
    ok('the current row\'s tooltip adds its start time', /title="Evaluator: Running · attempt 2 · started [^"]+"/.test(html), li('eval'));
    ok('no finish times, no event strip', chunks.filter(x => x.includes('data-spc-row=') && x.includes('class="spc-t"')).length === Object.keys(stepStartTimes(NODES, evs, 'normal+light')).filter(k => !NODES.find(n => n.id === k && String(n.skip_on || '').includes('light'))).length /* the light check skips these rows: their note, no time */ && !html.includes('spc-ev'), html.match(/spc-t">[^<]*/g));
  }

  // t-bcc1: each row's state from its own end event (the Windows run, t-pnu4: a skipped Spec check drawn done; a reviewer re-run after the
  // Evaluator passed took the Evaluator's done away; skipped wrapup rows drawn green)
  {
    const li = (html, id) => { const m = new RegExp(`<li class="spc-row([^"]*)" data-spc-row="${id}"[^]*?</li>`).exec(html); return m ? m[0] : ''; };
    // events() numbers seconds 0-9 only: this block's lists are longer, so it gives each its own minute
    const evts = list => list.map(([kind, data], i) => ({ kind, ts: `2026-11-19T10:${String(i).padStart(2, '0')}:00.000Z`, data: { ticket: 't-1', ...(data || {}) } }));
    const draw = list => { const ev = evts(list); return progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, ev), rows: rowStates(NODES, ev) }); };
    // the spec check never ran, the plan was approved: "not run", not done
    let h = draw([['sprint.started'], ['plan.approved']]);
    ok('spec check skipped: not done, "not run"', !/ done\b/.test(li(h, 'spec-check').slice(0, 60)) && li(h, 'spec-check').includes('<span class="spc-note skip">not run</span>'), li(h, 'spec-check'));
    ok('...while Start, Plan and Approve plan are done from their own events', ['start', 'plan', 'approve-plan'].every(id => / done\b/.test(li(h, id).slice(0, 60))), h);
    // a spec check that ran is done and never "not run"
    h = draw([['sprint.started'], ['gate.started', { role: 'speccheck' }], ['gate.finished', { role: 'speccheck', verdict: 'READY' }], ['plan.approved']]);
    ok('spec check ran: done', / done\b/.test(li(h, 'spec-check').slice(0, 60)) && !li(h, 'spec-check').includes('not run'), li(h, 'spec-check'));
    // the t-pnu4 close: evaluator passed, then a third reviewer run; wrapup rows ran or skipped
    const close = [['sprint.started'], ['plan.approved'], ['close.started'],
      ['wrapup.gate_finished', { gate: 'code-simplifier', result: 'ran' }], ['wrapup.gate_finished', { gate: 'doc-audit', result: 'skipped' }],
      ['gate.started', { role: 'reviewer' }], ['gate.finished', { role: 'reviewer', verdict: 'YES' }],
      ['wrapup.gate_finished', { gate: 'security-review', result: 'ran' }],
      ['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'pass' }],
      ['gate.started', { role: 'reviewer' }], ['gate.finished', { role: 'reviewer', verdict: 'YES' }], ['gate.started', { role: 'reviewer' }]];
    h = draw(close);
    ok('a reviewer re-run after the pass leaves the Evaluator done', / done\b/.test(li(h, 'eval').slice(0, 60)), li(h, 'eval'));
    ok('the current row is never also done, though its own end event exists (the re-run reviewer)', !/ done\b/.test(li(h, 'reviewer').slice(0, 60)), li(h, 'reviewer'));
    ok('...the Reviewer is current and says run 3', / cur\b/.test(li(h, 'reviewer').slice(0, 60)) && /title="Reviewer: Running/.test(li(h, 'reviewer')), li(h, 'reviewer'));
    ok('a wrapup row that ran is done; one skipped is "skipped", not done; one with no event is neither', / done\b/.test(li(h, 'code-simplifier').slice(0, 60))
      && !/ done\b/.test(li(h, 'doc-audit').slice(0, 60)) && li(h, 'doc-audit').includes('<span class="spc-note skip quiet">skipped</span>')
      && !/ done\b/.test(li(h, 'code-reviewer').slice(0, 60)) && !li(h, 'code-reviewer').includes('spc-note'), [li(h, 'doc-audit'), li(h, 'code-reviewer')]);
    ok('security-review done from its own event, after the reviewer', / done\b/.test(li(h, 'security-review').slice(0, 60)));
    const rs = rowStates(NODES, evts(close));
    // the whole table, written out (not derived from rowStates): each row's own state after the t-pnu4 close
    const want = { start: 'done', plan: 'done', 'spec-check': 'notrun', 'approve-plan': 'done', build: 'done', 'your-test': '', 'code-simplifier': 'done',
      'code-reviewer': '', 'doc-audit': 'skipped', 'skill-eval': '', 'break-it': '', reviewer: '',   // t-40a9: the re-run reviewer is running
      'security-review': 'done', 'mutation-test': '', 'fast-evidence': '', eval: 'done', 'test-stamp': '', close: '' };
    ok('each row\'s own state after the close, row by row', Object.entries(want).every(([id, st]) => rs[id] && rs[id].state === st), Object.fromEntries(Object.entries(rs).map(([k, v]) => [k, v.state])));
    const before = rowStates(NODES, evts([['sprint.started']]));
    ok('before any close event: nothing past Start is done, Spec check not yet "not run"', Object.entries(before).every(([id, v]) => v.state === (id === 'start' ? 'done' : '')), before);
    // t-a4e8: the full-suite stamp row ends on its own evidence.stamped (name test-sh): exit 0 done, else failed; another log never
    const ts = (data) => rowStates(NODES, evts([['evidence.stamped', data]]), said(data))['test-stamp'].state;
    ok('test-stamp: done on a test-sh stamp with exit 0, failed on exit 1, nothing on another log', ts({ name: 'test-sh', exit: '0' }) === 'done' && ts({ name: 'test-sh', exit: '1' }) === 'failed' && ts({ name: 'pre-gate', exit: '0' }) === '');
    // t-749b: the fast-evidence row ends on the fast log or a full suite (which serves it); test-stamp never on the fast log
    const fe = (data) => rowStates(NODES, evts([['evidence.stamped', data]]), said(data))['fast-evidence'].state;
    ok('fast-evidence: done on test-sh-fast or test-sh exit 0, failed on exit 1, nothing on another log; test-stamp not on test-sh-fast',
      fe({ name: 'test-sh-fast', exit: '0' }) === 'done' && fe({ name: 'test-sh', exit: '0' }) === 'done' && fe({ name: 'test-sh-fast', exit: '1' }) === 'failed'
      && fe({ name: 'test-sh-only', exit: '0' }) === '' && ts({ name: 'test-sh-fast', exit: '0' }) === '');
    ok('a sprint.completed closes the Close row', rowStates(NODES, evts([['sprint.completed']])).close.state === 'done');
    // t-beed: the door (sprint.completed's, t-7932) is never on the card: no row field, no line under the Close row
    const oneWay = evts([['sprint.completed', { door: 'one-way', door_why: 'outside-call: tools/tkt:42 gh api' }]]), doorRows = rowStates(NODES, oneWay);
    const doorHtml = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, oneWay), rows: doorRows });
    ok('a one-way door gives the Close row no door field and the card no door line', !('door' in doorRows.close) && !doorHtml.includes('data-spc-door') && !doorHtml.includes('gh api'), doorRows.close);
    ok('a started spec check that has not finished is neither done nor "not run"', rowStates(NODES, evts([['gate.started', { role: 'speccheck' }], ['plan.approved']]))['spec-check'].state === '');
    ok('Build from each close signal alone: close.started, a reviewer gate, an evaluator2 gate; not a speccheck gate',
      ['close.started', 'gate.started:reviewer', 'gate.finished:evaluator2'].every(k => { const [kind, r] = k.split(':'); return rowStates(NODES, evts([[kind, r ? { role: r } : {}]])).build.state === 'done'; })
      && rowStates(NODES, evts([['gate.started', { role: 'speccheck' }]])).build.state === '');
    ok('one run shows no "run 1"', !li(draw([['gate.started', { role: 'reviewer' }], ['gate.finished', { role: 'reviewer', verdict: 'YES' }], ['close.confirmed']]), 'reviewer').includes('run '));
    ok('an event list with holes and no ts sorts and folds', rowStates(NODES, [null, { kind: 'plan.approved' }, { ts: 'x' }, { kind: 'gate.finished', ts: '2026-11-19T10:00:00.000Z', data: { role: 'reviewer' } }]).reviewer.state === 'done');
    ok('the newest wrapup result for a gate wins', rowStates(NODES, evts([['wrapup.gate_finished', { gate: 'doc-audit', result: 'skipped' }], ['wrapup.gate_finished', { gate: 'doc-audit', result: 'ran' }]]))['doc-audit'].state === 'done');
    ok('run counts per role: reviewer 3, evaluator 1, spec check 0', rs.reviewer.runs === 3 && rs.eval.runs === 1 && rs['spec-check'].runs === 0, rs);
    h = draw(close.slice(0, -1));   // the third run not started: the Reviewer row is not current, shows "run 2"
    ok('a gate row that ran twice shows "Run 2" on its second line', li(h, 'reviewer').includes('<span class="spc-sub">Run 2</span>'), li(h, 'reviewer'));
    ok('the Second eval never counts as an Evaluator run', rowStates(NODES, events([['gate.started', { role: 'evaluator' }], ['gate.started', { role: 'evaluator2' }]])).eval.runs === 1);
    ok('a failed evaluator: not done, "failed" once it is not current', (() => { const x = draw([['gate.finished', { role: 'evaluator', verdict: 'fail' }], ['gate.started', { role: 'reviewer' }]]); return !/ done\b/.test(li(x, 'eval').slice(0, 60)) && li(x, 'eval').includes('<span class="spc-note fail">failed</span>'); })());
    ok('Build is done once the close began, not before', rowStates(NODES, events([['plan.approved']])).build.state === '' && rowStates(NODES, events([['plan.approved'], ['wrapup.gate_finished', { gate: 'doc-audit', result: 'ran' }]])).build.state === 'done');
    { const ev = evts([['plan.approved'], ['manual_qa.recorded', { result: 'pass' }], ['close.started']]);
      const m = progressCardHtml(NODES, 'manual', { ...sprintProgress(NODES, ev, { mode: 'manual' }), rows: rowStates(NODES, ev) });
      ok('a Your test row done from its record drops "waiting for your test" (t-bcc1 reviewer)', / done\b/.test(li(m, 'your-test').slice(0, 60)) && !li(m, 'your-test').includes('waiting for your test'), li(m, 'your-test')); }
    ok('your test: a passing record is done, a failing one failed', rowStates(NODES, events([['manual_qa.recorded', { result: 'pass' }]]))['your-test'].state === 'done' && rowStates(NODES, events([['manual_qa.recorded', { result: 'fail' }]]))['your-test'].state === 'failed');
    // the snapshot and the events window both hold an event: counted once
    const dup = events([['gate.started', { role: 'reviewer' }]]).map(e => ({ ...e, id: 'x1' }));
    ok('an event in both the snapshot and the window counts once', rowStates(NODES, [...dup, ...dup]).reviewer.runs === 1);
    ok('every inline gate is a pipeline node with an end kind', INLINE_GATES.every(g => NODES.some(n => n.id === g) && ROW_END[g]));
  }

  // t-3df9 + t-3e06: the second line names the model a row ran on (never a guess); t-e371: a report or a Wrapup Gates row stands in for a
  // missing event. Protects the Cockpit rail's Sprint progress card.
  {
    const li2 = (html, id) => { const m = new RegExp(`<li[^>]*data-spc-row="${id}"[\\s\\S]*?</li>`).exec(html); return m ? m[0] : ''; };
    const draw2 = (list, art) => { const ev = events(list); return progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, ev), rows: rowStates(NODES, ev, art) }); };
    const ran = draw2([['plan.approved'], ['implement.started', { model: 'claude-sonnet-5-5' }], ['gate.started', { role: 'reviewer' }], ['gate.finished', { role: 'reviewer', verdict: 'YES', model: 'gpt-6-luna' }],
      ['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'fail', model: 'sonnet' }], ['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'pass', model: 'claude-opus-5-5' }],
      ['build.switch', { stage: 'close', outcome: 'started', model: 'claude-sonnet-5.5' }]]);
    ok('an agent row that ran shows its model, full id in the title', li2(ran, 'reviewer').includes('<span class="spc-sub" title="gpt-6-luna">GPT-6 Luna</span>'), li2(ran, 'reviewer'));
    ok('a second run on another model shows the latest and Run 2', li2(ran, 'eval').includes('>Opus 5.5 · Run 2</span>'), li2(ran, 'eval'));
    ok('Build shows implement.started\'s model', li2(ran, 'build').includes('>Sonnet 5.5</span>'), li2(ran, 'build'));
    ok('Close shows the Close switch\'s model, as the session\'s (t-e7f6)', li2(ran, 'close').includes('title="claude-sonnet-5.5">Session: Sonnet 5.5</span>'), li2(ran, 'close'));
    ok('the name stays on line 1 with its chip, before the second line', /<span class="spc-n">Reviewer<\/span><span class="spc-k agent">Agent<\/span><span class="spc-sub"/.test(li2(ran, 'reviewer')), li2(ran, 'reviewer'));
    const before = draw2([['plan.approved']]);
    ok('a row that has not run has no second line (no preview)', !li2(before, 'reviewer').includes('spc-sub') && !li2(before, 'eval').includes('spc-sub') && !li2(before, 'close').includes('spc-sub'), [li2(before, 'reviewer'), li2(before, 'close')]);
    ok('the Close switch never moves the card back to Build', sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['build.switch', { stage: 'close', outcome: 'started' }]])).status === 'Closing'
      && sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['build.switch', { stage: 'close', outcome: 'not_taken', attempts: '3' }]])).status.startsWith('Close switch:'));
    ok('a Close switch is not Build\'s start time', stepStartTimes(NODES, events([['plan.approved'], ['build.switch', { stage: 'close', outcome: 'started' }]])).build === stepStartTimes(NODES, events([['plan.approved']])).build);
    // t-1d4a: Start, Plan and Build name the model the step ran on: step.cost's measured one, else the daemon's own record (never Admin's picks).
    // Hand-computed from t-w95l's events (cheap path, closed 12-15): step.cost plan claude-sonnet-5-5:2 and build claude-sonnet-5-5:19.
    const w95l = [['sprint.started'], ['plan.approved'], ['implement.started', { model: 'sonnet' }], ['sprint.completed'],
      ['step.cost', { step: 'plan', models: 'claude-sonnet-5-5:2' }], ['step.cost', { step: 'build', models: 'claude-sonnet-5-5:19' }], ['step.cost', { step: 'close', models: 'claude-sonnet-5-5:8' }]];
    const mw = rowStates(NODES, events(w95l));
    ok('a closed ticket names Sonnet on Start, Plan and Build from step.cost (t-w95l)', ['start', 'plan', 'build'].every(id => mw[id].model === 'claude-sonnet-5-5'), ['start', 'plan', 'build'].map(id => mw[id].model));
    const drawn = draw2(w95l);
    ok('the card draws it on the Start, Plan and Build rows', ['start', 'plan', 'build'].every(id => li2(drawn, id).includes('>Sonnet 5.5</span>')), ['start', 'plan', 'build'].map(id => li2(drawn, id)));
    ok('topModel: most calls wins (1 Opus + 80 Sonnet is Sonnet)', topModel('claude-opus-5-5:1,claude-sonnet-5-5:80') === 'claude-sonnet-5-5');
    ok('topModel: a tie names the first listed', topModel('claude-opus-5-5:3,claude-sonnet-5-5:3') === 'claude-opus-5-5');
    ok('topModel: nothing readable is no model', topModel('') === '' && topModel(undefined) === '' && topModel('garbage') === '' && topModel('claude-opus-5-5:0') === '');
    ok('step.cost beats the daemon\'s record', rowStates(NODES, events([['session.model', { stage: 'plan', model: 'opus', line: 'spawn' }], ['step.cost', { step: 'plan', models: 'claude-sonnet-5-5:4' }]])).plan.model === 'claude-sonnet-5-5');
    const liveEv = [['sprint.started'], ['session.model', { stage: 'plan', model: 'claude-opus-5-5', line: 'spawn' }], ['plan.approved'], ['session.model', { stage: 'build', model: 'claude-opus-5-5', line: 'same' }]];
    const ml = rowStates(NODES, events(liveEv));
    ok('live: Plan and Build keeping one model name it from session.model (no implement.started)', ml.start.model === 'claude-opus-5-5' && ml.plan.model === 'claude-opus-5-5' && ml.build.model === 'claude-opus-5-5', [ml.start.model, ml.plan.model, ml.build.model]);
    ok('live: Build prefers implement.started over session.model', rowStates(NODES, events([['session.model', { stage: 'build', model: 'opus', line: 'same' }], ['implement.started', { model: 'sonnet' }]])).build.model === 'sonnet');
    const withSM = events(liveEv), noSM = withSM.filter(e => e.kind !== 'session.model');   // same timestamps either way
    ok('session.model changes no state, status or Build start time', JSON.stringify(sprintProgress(NODES, withSM)) === JSON.stringify(sprintProgress(NODES, noSM))
      && stepStartTimes(NODES, withSM).build === stepStartTimes(NODES, noSM).build && stepStartTimes(NODES, noSM).build != null
      && JSON.stringify(Object.values(rowStates(NODES, withSM)).map(r => r.state)) === JSON.stringify(Object.values(rowStates(NODES, noSM)).map(r => r.state)));
    const none = rowStates(NODES, events([['sprint.started'], ['plan.approved']]));
    ok('no step.cost and no record: no model (never a guess)', none.start.model === '' && none.plan.model === '' && none.build.model === '', [none.start.model, none.plan.model, none.build.model]);
    // reports stand in for a missing gate.finished
    const facts = reportFacts('# Spec check\n\nModel: sonnet (Admin Spec check default, claude)\n\n## Verdict\nGAPS — two.\n');
    ok('reportFacts reads the verdict word and the Model line', facts.verdict === 'gaps' && facts.model === 'sonnet', facts);
    ok('reportFacts: bold YES under the heading, pass: prefix, nothing', reportFacts('## Verdict\n\n**YES** fine').verdict === 'yes' && reportFacts('## Verdict\n\npass: all hold').verdict === 'pass' && reportFacts('no verdict here').verdict === '');
    const art = { reports: { speccheck: { verdict: 'ready', model: 'sonnet' }, reviewer: { verdict: 'yes', model: 'gpt-6-luna' }, evaluator: { verdict: 'pass', model: 'claude-sonnet-5-5' } } };
    const rs = rowStates(NODES, events([['plan.approved']]), art);
    ok('a report with a verdict marks Spec check, Reviewer and Evaluator done, with the report\'s model', rs['spec-check'].state === 'done' && rs.reviewer.state === 'done' && rs.eval.state === 'done' && rs.reviewer.model === 'gpt-6-luna', rs);
    // t-40a9: a report never ends a run that started after it and has not finished
    const rr = rowStates(NODES, events([['plan.approved'], ['gate.started', { role: 'speccheck' }], ['gate.started', { role: 'reviewer' }], ['gate.started', { role: 'evaluator' }]]), art);
    ok('a report does not end a newer started run of its gate', rr['spec-check'].state === '' && rr.reviewer.state === '' && rr.eval.state === '' && rr.eval.runs === 1, rr);
    ok('a spec check that never logged its start reads done from its report, not "not run"', rowStates(NODES, events([['plan.approved']]), art)['spec-check'].state === 'done');
    ok('an evaluator report other than pass is failed', rowStates(NODES, events([['plan.approved']]), { reports: { evaluator: { verdict: 'fail' } } }).eval.state === 'failed');
    ok('no report and no event: not run / empty, as before', rowStates(NODES, events([['plan.approved']]), {})['spec-check'].state === 'notrun' && rowStates(NODES, events([['plan.approved']]), {}).reviewer.state === '');
    const acc = '## Criteria\n| doc-audit | ran | not this table |\n\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n| security-review | ran | ok |\n| mutation-test | skipped | no logic |\n| reviewer | ran | YES |\n';
    const wr = wrapupRows(acc);
    ok('wrapupRows reads only the Wrapup Gates table\'s inline gates', JSON.stringify(wr) === JSON.stringify({ 'security-review': 'ran', 'mutation-test': 'skipped' }), wr);
    const rw = rowStates(NODES, events([['plan.approved'], ['close.started']]), { wrapup: wr });
    ok('a hand-typed Wrapup Gates row turns its gate done or skipped', rw['security-review'].state === 'done' && rw['mutation-test'].state === 'skipped' && rw['doc-audit'].state === '', rw);
    ok('shortModel', shortModel('claude-sonnet-5-5') === 'Sonnet 5.5' && shortModel('claude-haiku-4-5-20251001') === 'Haiku 4.5' && shortModel('claude-opus-5.5') === 'Opus 5.5' && shortModel('gpt-6-luna') === 'GPT-6 Luna'
      && shortModel('sonnet') === 'Sonnet' && shortModel('Claude Sonnet 5.5') === 'Sonnet 5.5' && shortModel('') === '', ['claude-sonnet-5-5', 'gpt-6-luna', 'Claude Sonnet 5.5'].map(shortModel));
    ok('a model from the log is escaped', draw2([['gate.finished', { role: 'reviewer', verdict: 'YES', model: '<img src=x>' }]]).includes('&lt;img'));
    // mutation survivors (t-3e06 sweep): each pins one rule the fold or a reader holds
    ok('a Close switch is never the Build row', sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['build.switch', { stage: 'close', outcome: 'started' }]])).cur !== 'build'
      && sprintProgress(NODES, events([['plan.approved'], ['build.switch', { outcome: 'started' }]])).cur === 'build');
    ok('wrapup.gate_started makes its gate the current row; an unknown gate none', sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['wrapup.gate_started', { gate: 'doc-audit' }]])).cur === 'doc-audit'
      && sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['wrapup.gate_started', { gate: 'nope' }]])).cur === '');
    ok('only a started Close switch names the Close model', rowStates(NODES, events([['build.switch', { outcome: 'started', model: 'haiku' }], ['build.switch', { stage: 'close', outcome: 'not_taken', model: 'opus' }]])).close.model === '');
    ok('a gate event with no model falls back to its report\'s', rowStates(NODES, events([['gate.finished', { role: 'reviewer', verdict: 'YES' }]]), { reports: { reviewer: { verdict: 'yes', model: 'sonnet' } } }).reviewer.model === 'sonnet');
    ok('a report without a verdict does not mark its row done', rowStates(NODES, events([['plan.approved'], ['close.started']]), { reports: { reviewer: { verdict: '', model: 'sonnet' } } }).reviewer.state === '');
    ok('wrapupRows stops at the next heading and needs ran/skipped first', JSON.stringify(wrapupRows('## Wrapup Gates\n| doc-audit | was ran | x |\n| security-review | ran | x |\n## Later\n| mutation-test | ran | x |\n')) === JSON.stringify({ 'security-review': 'ran' }));
    ok('reportFacts: a heading right under Verdict is no verdict; Model must start its line', reportFacts('## Verdict\n## Next\nYES').verdict === '' && reportFacts('Gate Model: opus\n').model === '');
  }

  // a status or reason from the log is escaped too
  ok('a refusal reason is escaped', progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, events([['gate.rejected', { role: 'evaluator', reason: '<img src=x>' }]])), events: [] }).includes('Close refused: &lt;img src=x&gt;'));

  // the preview (no live) is unchanged: no done/cur marks, no live wrapper
  {
    const prev = progressCardHtml(NODES, 'normal');
    ok('the Pipeline preview keeps its head and draws no live state', prev.startsWith('<div class="spc-head">Sprint progress &middot; a Normal ticket</div>') && !/ (done|cur)\b|spc-live|spc-status|spc-t"|title=/.test(prev));
  }

  // t-59b7: the rows of the served shape (tier-gated: on false, tier_gated true), as the rail draws them through ticketNodes. Protects the card
  // the board loads: Off only for a step this ticket will not run and has not.
  {
    const sv = list => list.map(([kind, data], i) => ({ kind, ts: `2026-11-19T10:00:${String(i).padStart(2, '0')}.000Z`, data: { ticket: 't-1', ...(data || {}) } }));
    const draw = (evs, { planTier = '', art = {}, mode = 'normal', nodes = SERVED } = {}) => {
      const all = sv(evs), n = ticketNodes(nodes, all, art, { planTier, mode });
      return progressCardHtml(n, mode, { ...sprintProgress(n, all, { planTier, mode }), rows: rowStates(n, all, art, { planTier }) });
    };
    const is3 = (name, got, want) => ok('t-59b7 C3: ' + name, got === want, got);
    const li = (html, id) => (new RegExp(`<li class="spc-row[^"]*" data-spc-row="${id}"[^]*?</li>`).exec(html) || [''])[0];
    const off = h => / gone\b/.test(h.slice(0, h.indexOf('>'))) || />Off</.test(h);
    const count = html => (/data-spc-grp="close">[^]*?<span class="spc-note spc-count">([^<]*)</.exec(html) || [])[1] || '';
    for (const [id, role] of [['spec-check', 'speccheck'], ['reviewer', 'reviewer']]) {
      const running = li(draw([['sprint.started'], ['plan.approved'], ['gate.started', { role }]], { planTier: 'high-risk' }), id);
      ok(`t-59b7 C2: high-risk ${id} running is current and titled, not Off`, /spc-row cur/.test(running) && /title="[^"]*: Running/.test(running) && !off(running), running);
      ok(`t-59b7 C2: high-risk ${id} not yet run is not Off`, !off(li(draw([['sprint.started']], { planTier: 'high-risk' }), id)));
    }
    ok('t-59b7 C2: the light check still skips a high-risk Reviewer', /Skipped/.test(li(draw([['sprint.started']], { planTier: 'high-risk', mode: 'normal+light' }), 'reviewer')));
    ok('t-59b7: with no tier a light-check ticket reads Skipped, not "high-risk only"', /Skipped/.test(li(draw([['sprint.started']], { mode: 'normal+light' }), 'reviewer')));
    for (const tier of ['normal', 'bugfix', 'trivial']) {
      const h = li(draw([['sprint.started']], { planTier: tier }), 'reviewer');
      ok(`t-59b7 C4: ${tier} draws Off "High-risk sprints only"`, off(h) && h.includes('title="High-risk sprints only"'), h);
    }
    const none = li(draw([['sprint.started']]), 'reviewer');
    ok('t-59b7 C4: no tier yet says "high-risk only", not struck', none.includes('high-risk only') && !/ gone\b/.test(none), none);
    const closed = draw([['sprint.started'], ['sprint.completed']]);
    ok('t-59b7 C4: a closed card never draws an untiered gate done, nor counts it', !/ done\b/.test(li(closed, 'reviewer').slice(0, 60)) && count(closed) === count(draw([['sprint.started'], ['sprint.completed']], { planTier: 'normal' })), [li(closed, 'reviewer'), count(closed)]);
    ok('t-59b7 C4: neither state counts in the group', count(draw([['sprint.started']])) === count(draw([['sprint.started']], { planTier: 'normal' })) && count(draw([['sprint.started']], { planTier: 'normal' })) === `0 of ${Number((count(draw([['sprint.started']], { planTier: 'high-risk' })).split(' of ')[1])) - 1}`, [count(draw([['sprint.started']])), count(draw([['sprint.started']], { planTier: 'high-risk' }))]);
    const all = SERVED.map(n => (n.id === 'reviewer' ? { ...n, on: true } : n));
    ok('t-59b7 C4: a tier-gated row served on: true draws as any row', !off(li(draw([['sprint.started']], { planTier: 'normal', nodes: all }), 'reviewer')));
    // C3: an off row (Economy's code-simplifier) is not Off once the ticket recorded it; a newer `skipped` leaves it Off
    const eco = SERVED.map(n => (n.id === 'code-simplifier' ? { ...n, on: false } : n));
    const simp = (evs, o = {}) => li(draw(evs, { nodes: eco, ...o }), 'code-simplifier');
    ok('t-59b7 C3: no record leaves it Off', off(simp([['sprint.started']])));
    ok('t-59b7 C3: a started row is not Off', !off(simp([['sprint.started'], ['wrapup.gate_started', { gate: 'code-simplifier' }]])));
    ok('t-59b7 C3: a `ran` row is not Off', !off(simp([['sprint.started'], ['wrapup.gate_finished', { gate: 'code-simplifier', result: 'ran' }]])));
    ok('t-59b7 C3: the newest record `skipped` stays Off', off(simp([['sprint.started'], ['wrapup.gate_started', { gate: 'code-simplifier' }], ['wrapup.gate_finished', { gate: 'code-simplifier', result: 'skipped' }]])));
    ok('t-59b7 C3: a `removed` record (sprint complete, for a node the project removed) stays Off', off(simp([['sprint.started'], ['sprint.completed'], ['wrapup.gate_finished', { gate: 'code-simplifier', result: 'removed' }]])));
    ok('t-59b7 C3: a `ran` Wrapup Gates row counts', !off(simp([['sprint.started']], { art: { wrapup: { 'code-simplifier': 'ran' } } })));
    ok('t-59b7 C3: a `skipped` Wrapup Gates row stays Off', off(simp([['sprint.started']], { art: { wrapup: { 'code-simplifier': 'skipped' } } })));
    ok('t-59b7 C3: an earlier run\'s record does not count', off(simp([['wrapup.gate_finished', { gate: 'code-simplifier', result: 'ran' }], ['sprint.started']])));
    ok('t-59b7 C3: a reviewer report verdict counts on a normal ticket', !off(li(draw([['sprint.started']], { planTier: 'normal', art: { reports: { reviewer: { verdict: 'yes' } } } }), 'reviewer')));
    // what counts as a record of THIS node, and which nodes a record or a Tier can turn on
    const onOf = (id, evs, o = {}, nodes = SERVED) => ticketNodes(nodes, sv([['sprint.started'], ...evs]), o.art || {}, { planTier: o.planTier || 'normal' }).find(n => n.id === id).on;
    for (const [id, role] of [['spec-check', 'speccheck'], ['reviewer', 'reviewer']]) {
      for (const kind of ['gate.started', 'gate.finished']) is3(`a ${kind} of ${role} turns ${id} on`, onOf(id, [[kind, { role }]]), true);
      is3(`a ${role} report verdict turns ${id} on`, onOf(id, [], { art: { reports: { [role]: { verdict: 'yes' } } } }), true);
      is3(`${id}: another role's gate does not`, onOf(id, [['gate.started', { role: 'evaluator' }]]), false);
      is3(`${id}: a rejected gate is not a record`, onOf(id, [['gate.rejected', { role }]]), false);
    }
    is3("another gate's wrapup row is not this row's record", onOf('code-simplifier', [['wrapup.gate_started', { gate: 'doc-audit' }]], {}, eco), false);
    is3('a non-wrapup event naming the gate is not a record', onOf('code-simplifier', [['evidence.started', { gate: 'code-simplifier' }]], {}, eco), false);
    const offEval = SERVED.map(n => (n.id === 'eval' ? { ...n, on: false } : n));
    is3('a switched-off node no record can turn on stays off', onOf('eval', [['gate.finished', { role: 'evaluator' }]], { art: { wrapup: { eval: 'ran' } } }, offEval), false);
    is3('a switched-off node the Tier does not decide stays off on high-risk', onOf('eval', [], { planTier: 'high-risk' }, offEval), false);
    ok('t-59b7 C4: a closed card with no tier never draws a high-risk only row done', !/ done\b/.test((/class="spc-row[^"]*" data-spc-row="reviewer"/.exec(closed) || [' done'])[0]), li(closed, 'reviewer'));

    // C5: the Pipeline tab's preview never goes through ticketNodes
    const prev = li(progressCardHtml(SERVED, 'normal'), 'reviewer');
    ok('t-59b7 C5: the preview says "high-risk only", not struck', prev.includes('high-risk only') && !/ gone\b/.test(prev), prev);
  }

  // t-59b7: the two stamp rows read `evidence.sh check`'s verdict on an open sprint. Protects the card the board loads: done only on a log the
  // close would accept now.
  {
    const E = (mm, kind, data = {}) => ({ kind, ts: `2026-11-19T10:${String(mm).padStart(2, '0')}:00.000Z`, data: { ticket: 't-1', ...data } });
    const fast = E(20, 'evidence.stamped', { name: 'test-sh-fast', exit: '0' }), full = (mm, more = {}) => E(mm, 'evidence.stamped', { name: 'test-sh', exit: '0', ...more });
    const base = [E(0, 'sprint.started'), E(5, 'plan.approved'), E(10, 'close.started')];
    const pass = E(30, 'gate.finished', { role: 'evaluator', verdict: 'pass' });
    const st = (evs, verdicts) => { const r = rowStates(NODES, evs, { verdicts }); return { fe: r['fast-evidence'], ts: r['test-stamp'] }; };
    const show = r => [r.state, r.tip || '', r.served || ''].join('|');
    const STALE = 'Not current: stamped before the last change, or not a run this step accepts', NONE = 'Stamp not checked';
    const is = (name, got, want) => ok('t-59b7 ' + name, got === want, got);
    const one = [...base, full(25)];
    is('C6: accepted fresh exit 0 is done', st(one, { 'test-sh': fresh() }).ts.state, 'done');
    is('C6: covered is done', st(one, { 'test-sh': { kind: 'covered', exit: '1' } }).ts.state, 'done');
    is('C6: fresh with another exit is failed', st(one, { 'test-sh': fresh('1') }).ts.state, 'failed');
    is('C7: stale is empty with its tooltip', show(st(one, { 'test-sh': { kind: 'stale', exit: '0' } }).ts), `|${STALE}|`);
    for (const [why, v] of [['unstamped', { 'test-sh': { kind: 'unstamped', exit: '?' } }], ['no verdict for the log', {}], ['no answer', null]])
      is(`C8: ${why} is empty, not checked`, show(st(one, v).ts), `|${NONE}|`);
    is('C8: a row with no stamp is as before', show(st(base, null).ts), '||');
    const closed = [...base, full(25), E(40, 'sprint.completed')];
    is('C8: a closed card draws as its stamp said', show(st(closed, null).ts), 'done||');
    const both = [...base, fast, full(40)];
    is('C6: an accepted fast log wins for fast-evidence, no served line', show(st(both, { 'test-sh-fast': fresh(), 'test-sh': fresh() }).fe), 'done||');
    is('C6: else an accepted full log beats a stale fast one', st(both, { 'test-sh-fast': { kind: 'stale', exit: '0' }, 'test-sh': fresh() }).fe.state, 'done');
    is('C6: failed beats not checked', st(both, { 'test-sh-fast': fresh('1') }).fe.state, 'failed');
    is('C6: not checked beats stale', show(st(both, { 'test-sh-fast': { kind: 'stale', exit: '0' } }).fe), `|${NONE}|`);
    is('C6: an accepted full log beats a failed fast one', st(both, { 'test-sh-fast': fresh('1'), 'test-sh': fresh() }).fe.state, 'done');
    is('C8: a closed card with a failed stamp stays failed', st([...base, full(25, { exit: '1' }), E(40, 'sprint.completed')], null).ts.state, 'failed');
    is('C6: another stamp name does not fill a row', show(st([...base, E(20, 'evidence.stamped', { name: 'pre-gate', exit: '0' })], { 'pre-gate': fresh() }).fe), '||');
    is('C9: a reused fast log gets no served line', st([...base, E(20, 'evidence.stamped', { name: 'test-sh-fast', exit: '0', reused: '1' })], { 'test-sh-fast': fresh() }).fe.served, '');
    is('C9: a full run with no close begun is an earlier stamp', st([E(0, 'sprint.started'), full(8)], { 'test-sh': fresh() }).ts.served, 'served by an earlier stamp');
    is('C9: a full run before the Evaluator passed serves test-stamp from fast evidence', st([...base, full(25), pass], { 'test-sh': fresh() }).ts.served, 'served by fast evidence');
    is('C9: ...and the row it ran for says nothing', st([...base, full(25), pass], { 'test-sh': fresh() }).fe.served, '');
    is('C9: a full run after the Evaluator passed serves fast evidence from the test stamp', st([...base, pass, full(35)], { 'test-sh': fresh() }).fe.served, 'served by test stamp');
    is('C9: ...and test-stamp says nothing', st([...base, pass, full(35)], { 'test-sh': fresh() }).ts.served, '');
    for (const [why, evs] of [['reused', [...base, pass, full(35, { reused: '1' })]], ['stamped before the close', [E(0, 'sprint.started'), E(5, 'plan.approved'), full(8), E(10, 'close.started'), pass]]]) {
      const r = st(evs, { 'test-sh': fresh() });
      is(`C9: ${why}: both rows say an earlier stamp`, [r.fe.served, r.ts.served].join(), 'served by an earlier stamp,served by an earlier stamp');
    }
    is('C9: a reused stamp before the Evaluator says an earlier stamp, not fast evidence', st([...base, full(25, { reused: '1' }), pass], { 'test-sh': fresh() }).ts.served, 'served by an earlier stamp');
    ok('t-59b7 C6: a running stamp is neither done nor tipped', show(st([...base, pass, full(35), E(40, 'evidence.started', { name: 'test-sh' })], { 'test-sh': fresh() }).ts) === '||');
    ok('t-59b7 C10: the check is wanted only for an open sprint with a test-sh stamp', needsStampCheck(one) && needsStampCheck([...base, fast])
      && !needsStampCheck(base) && !needsStampCheck(closed) && !needsStampCheck([...base, E(20, 'evidence.stamped', { name: 'pre-gate', exit: '0' })]) && !needsStampCheck([full(8), E(9, 'sprint.started')]));
    const evs = [...base, full(25), pass];
    const html = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs), rows: rowStates(NODES, evs, { verdicts: { 'test-sh': fresh() } }) });
    ok('t-59b7 C9: the served line is the row\'s second line', /data-spc-row="test-stamp"(?:(?!<\/li>)[^])*<span class="spc-sub">served by fast evidence<\/span>/.test(html), html);
    const stale = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs), rows: rowStates(NODES, evs, { verdicts: { 'test-sh': { kind: 'stale', exit: '0' } } }) });
    ok('t-59b7 C7: the stale row carries the tooltip', stale.includes(`data-spc-row="test-stamp" title="${STALE}"`), stale);
  }

  // a ticket's mode from its manual / light fields (strings or booleans); a leftover demo: true is read and ignored (t-f38f)
  ok('ticketMode', ticketMode({ demo: 'true' }) === 'normal' && ticketMode({ manual: true }) === 'manual' && ticketMode({ demo: true, manual: 'true' }) === 'manual' && ticketMode({ light: 'true' }) === 'normal+light' && ticketMode({ manual: 'false' }) === 'normal' && ticketMode(null) === 'normal');

  // the fixture is canon's real pipeline as the one reader resolves it (the shape /api/v1/pipeline serves): a pipeline.yaml change shows here
  {
    const { execFileSync } = require('child_process');
    let out = null;
    try { out = execFileSync('bash', [path.join(__dirname, '..', 'tools', 'pipeline.sh'), 'resolve', '--full'], { encoding: 'utf8' }); } catch (e) { out = null; }
    if (out === null) console.log('  skip the fixture matches tools/pipeline.sh (bash or the reader unavailable)');
    else {
      const dash = v => (v === '-' ? '' : v);
      // as the board's pipelineGate serves it: a tier-gated node (skip_on lists normal) is on only when the project runs it on every tier
      const real = out.trim().split('\n').map(l => l.split('\t')).map(f => {
        const gated = dash(f[9]).split(',').includes('normal');
        return { id: f[1], kind: f[2], order: Number(f[0]), on: gated ? f[3] === 'all' : f[3] === 'on' || f[3] === 'all', tier_gated: gated, skip_on: dash(f[9]), only: dash(f[10]), group: dash(f[5]) };
      });
      ok('the node fixture equals canon\'s pipeline as tools/pipeline.sh resolves it', JSON.stringify(real) === JSON.stringify(SERVED), real.map(n => n.id));
    }
  }


  // t-e7f6 (1): a time from an earlier day carries its date; today's is the clock alone; the tooltip is the full date and time
  {
    const t = new Date(2026, 10, 25, 18, 48).getTime(), sameDay = new Date(2026, 10, 25, 23, 0).getTime(), nextDay = new Date(2026, 10, 26, 0, 5).getTime();
    ok('today: the clock alone', when(t, sameDay) === '6:48 PM', when(t, sameDay));
    ok('an earlier day: M/D then the clock', when(t, nextDay) === '11/25 6:48 PM', when(t, nextDay));
    ok('the full date and time', fullWhen(t) === 'Nov 25, 2026, 6:48 PM', fullWhen(t));
    // the close after midnight: a time on a later day than the ticket's start keeps its date even when it is today
    const after = new Date(2026, 10, 26, 4, 27).getTime(), todayAfter = new Date(2026, 10, 26, 9, 0).getTime();
    ok('today, but a day after the start: the date stays', when(after, todayAfter, t) === '11/26 4:27 AM', when(after, todayAfter, t));
    ok('today and the start day: the clock alone', when(t, sameDay, t) === '6:48 PM', when(t, sameDay, t));
    ok('the same day of another month or year is another day', when(t, new Date(2026, 11, 25, 9, 0).getTime()) === '11/25 6:48 PM' && when(t, new Date(2027, 10, 25, 9, 0).getTime()) === '11/25 6:48 PM');
    const live = { ...sprintProgress(NODES, []), times: { start: t }, now: nextDay };
    ok('a row from an earlier day shows its date, the tooltip the full date', progressCardHtml(NODES, 'normal', live).includes('<span class="spc-t" title="Nov 25, 2026, 6:48 PM">11/25 6:48 PM</span>'));
  }

  // t-e7f6 (2a): two groups by position, in pipeline order; Your test stays its own row; a reordered wrapup moves the children
  {
    const shape = list => groupRows(list).map(x => x.kids ? `${x.group}[${x.kids.map(k => k.id).join(',')}]` : x.id).join(' ');
    ok('Wrapup gates before the Reviewer, Final checks from it to Close', shape(NODES) === 'start plan spec-check approve-plan build your-test wrapup[code-simplifier,code-reviewer,doc-audit,skill-eval,break-it] close[reviewer,security-review,mutation-test,fast-evidence,eval,test-stamp] close', shape(NODES));
    const swapped = NODES.slice(); const i = swapped.findIndex(n => n.id === 'code-simplifier'), j = swapped.findIndex(n => n.id === 'doc-audit');
    [swapped[i], swapped[j]] = [swapped[j], swapped[i]];
    ok('a project\'s wrapup order moves the children', shape(swapped).includes('wrapup[doc-audit,code-reviewer,code-simplifier,skill-eval,break-it]'), shape(swapped));
    ok('no Build or Close: flat', shape(NODES.filter(n => n.id !== 'close')) === NODES.filter(n => n.id !== 'close').map(n => n.id).join(' '));
    ok('no Reviewer node: every gate is a Wrapup gate', shape(NODES.filter(n => n.id !== 'reviewer')).includes('wrapup[code-simplifier,code-reviewer,doc-audit,skill-eval,break-it,security-review,mutation-test,fast-evidence,eval,test-stamp] close'), shape(NODES.filter(n => n.id !== 'reviewer')));
    const pl = progressCardHtml(NODES, 'normal');
    ok('the parents are named Wrapup gates and Final checks', /data-spc-grp="wrapup"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Wrapup gates<\/span>/.test(pl) && /data-spc-grp="close"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Final checks<\/span>/.test(pl));
    const off = NODES.map(n => n.id === 'doc-audit' ? { ...n, on: false } : n);
    const pv = progressCardHtml(off, 'normal');
    ok('the preview draws both parents with their children nested, an off child struck through', /data-spc-grp="wrapup"[^]*?<ol class="spc-rail spc-kids">[^]*?data-spc-row="doc-audit"/.test(pv)
      && /<li class="spc-row gone" data-spc-row="doc-audit"/.test(pv) && /data-spc-grp="close"[^]*?data-spc-row="eval"/.test(pv) && !pv.includes('spc-count'));
  }

  // t-e7f6 (2b): a parent's n of m, worst child state, and start-end time
  {
    const T = m => Date.parse(`2026-11-19T10:${String(m).padStart(2, '0')}:00.000Z`);
    const ev = (kind, m, data) => ({ kind, ts: new Date(T(m)).toISOString(), data: { ticket: 't-1', ...data } });
    const grp = (html, g) => (new RegExp(`<li class="spc-grp([^"]*)" data-spc-grp="${g}">[^]*?(?=<ol)`).exec(html) || ['', ''])
    const draw = (evs, extra = {}) => { const rows = rowStates(NODES, evs, { ...OK, ...extra.art }); return progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs), rows, times: stepStartTimes(NODES, evs), now: T(59), ...extra }); };
    const wrap = ['code-simplifier', 'code-reviewer', 'doc-audit', 'skill-eval', 'break-it'];
    let evs = [ev('plan.approved', 1), ev('close.started', 10), ev('wrapup.gate_finished', 12, { gate: 'code-simplifier', result: 'ran' }), ev('wrapup.gate_finished', 14, { gate: 'code-reviewer', result: 'skipped' })];
    let [g, cls] = grp(draw(evs), 'wrapup');
    ok('n of m counts done and skipped children', g.includes('<span class="spc-note spc-count">2 of 5</span>'), g);
    ok('a part-done group starts at its first child\'s start, no end yet', g.includes(`>${when(T(10), T(59))}</span>`) && !g.includes('–'), g);
    ok('a part-done group is neither done nor failed', !/ grp-done| grp-fail/.test(cls), cls);
    evs = [...evs, ...wrap.slice(2).map((id, k) => ev('wrapup.gate_finished', 20 + k, { gate: id, result: 'ran' }))];
    [g, cls] = grp(draw(evs), 'wrapup');
    ok('every child through: done, 5 of 5, start-end to the latest end event', / grp-done/.test(cls) && g.includes('5 of 5') && g.includes(`>${when(T(10), T(59))}–${new Date(T(22)).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })}</span>`), g);
    ok('the parent tooltip names both full times', g.includes(`title="${fullWhen(T(10))} – ${fullWhen(T(22))}"`), g);
    const rev = [...evs, ev('gate.started', 30, { role: 'reviewer' })];
    [g, cls] = grp(draw(rev), 'close');
    ok('a running child makes its parent current', / grp-cur/.test(cls) && g.includes('0 of 6'), [cls, g]);
    const failed = [...rev, ev('gate.finished', 31, { role: 'reviewer', verdict: 'YES' }), ev('gate.started', 32, { role: 'evaluator' }), ev('gate.finished', 40, { role: 'evaluator', verdict: 'fail' })];
    [, cls] = grp(draw(failed), 'close');
    ok('a failed child makes its parent failed', / grp-fail/.test(cls), cls);
    // Final checks' end: the latest of its children's end events, whichever kind ends it (a gate's finish, the test-sh stamp)
    const hm = m => new Date(T(m)).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
    const closeDone = last => [...rev, ev('gate.finished', 31, { role: 'reviewer', verdict: 'YES' }), ev('wrapup.gate_finished', 33, { gate: 'security-review', result: 'ran' }),
      ev('wrapup.gate_finished', 34, { gate: 'mutation-test', result: 'skipped' }), ev('gate.started', 40, { role: 'evaluator' }),
      ev('evidence.stamped', last === 'stamp' ? 55 : 38, { name: 'test-sh', exit: '0' }), ev('evidence.stamped', 57, { name: 'board-spec', exit: '0' }),
      ev('gate.finished', last === 'stamp' ? 45 : 50, { role: 'evaluator', verdict: 'pass' })];
    [g, cls] = grp(draw(closeDone('eval')), 'close');
    ok('Final checks all through: ends at the evaluator\'s finish', / grp-done/.test(cls) && g.includes(`–${hm(50)}</span>`), g);
    [g] = grp(draw(closeDone('stamp')), 'close');
    ok('a later test-sh stamp is the end; another stamp is not', g.includes(`–${hm(55)}</span>`), g);
    const art = { wrapup: Object.fromEntries(wrap.map(id => [id, 'skipped'])) };
    [g, cls] = grp(draw([ev('plan.approved', 1)], { art }), 'wrapup');
    ok('skips read from acceptance.md: done, with no end time', / grp-done/.test(cls) && g.includes('5 of 5') && !g.includes('–'), g);
    const lite = progressCardHtml(NODES, 'normal+light', { ...sprintProgress(NODES, []), rows: {}, times: { 'code-simplifier': T(10) } });
    [g, cls] = grp(lite, 'wrapup');
    ok('a group whose children all skip on this ticket: struck through, no count, no time', / grp-gone/.test(cls) && !g.includes('spc-count') && !g.includes('spc-t'), [cls, g]);
  }

  // t-e7f6 (3b): a running gate shows the model on its gate.started; once it finishes, the finished event's
  {
    const ev = (kind, s, data) => ({ kind, ts: `2026-11-19T10:00:${String(s).padStart(2, '0')}.000Z`, data: { ticket: 't-1', ...data } });
    let r = rowStates(NODES, [ev('gate.started', 1, { role: 'evaluator', model: 'sonnet' })]);
    ok('a running gate: its started event\'s model', r.eval.model === 'sonnet', r.eval);
    r = rowStates(NODES, [ev('gate.started', 1, { role: 'evaluator', model: 'sonnet' }), ev('gate.finished', 2, { role: 'evaluator', verdict: 'fail', model: 'claude-sonnet-5-5' })]);
    ok('a finished gate: the finished event\'s model', r.eval.model === 'claude-sonnet-5-5', r.eval);
    r = rowStates(NODES, [ev('gate.finished', 2, { role: 'evaluator', verdict: 'fail', model: 'claude-sonnet-5-5' }), ev('gate.started', 3, { role: 'evaluator', model: 'opus' })]);
    ok('a re-run after a finish: the new start\'s model', r.eval.model === 'opus', r.eval);
    r = rowStates(NODES, [ev('gate.started', 1, { role: 'reviewer', model: 'haiku' })]);
    ok('a running gate\'s model is on the card while it runs', progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, []), rows: r }).includes('title="haiku">Haiku</span>'));
  }

  // t-e7f6 (4): the setup line under the rail's label: preset and tier names, never a guess
  {
    const st = data => ({ kind: 'sprint.started', data });
    const presets = [{ id: 'economy', name: 'Economy' }, { id: 'balanced', name: 'Balanced' }];
    const pipe = { digest: 'abcdef012345', changed: false, tier: 'economy', tier_name: 'Economy' };   // t-84b1: the project file names a tier
    ok('preset and canon\'s default', setupLine(st({ run_preset: 'economy', run_pipeline: 'canon-default' }), presets, pipe) === "Economy · canon's default");
    ok('a digest equal to the project\'s names its tier', setupLine(st({ run_preset: 'balanced', run_pipeline: 'abcdef012345' }), presets, pipe) === 'Balanced · Economy checks');
    ok('a matching digest with changes of the project\'s own: Custom pipeline', setupLine(st({ run_pipeline: 'abcdef012345' }), presets, { ...pipe, changed: true }) === 'Custom pipeline');
    ok('a digest that differs (changed since start): Custom pipeline', setupLine(st({ run_pipeline: '999999999999' }), presets, pipe) === 'Custom pipeline');
    ok('a run_pipeline that is not exactly 12 hex names nothing', setupLine(st({ run_pipeline: 'xabcdef012345' }), presets, pipe) === '' && setupLine(st({ run_pipeline: 'abcdef0123456' }), presets, pipe) === '');
    ok('custom preset; an unknown preset id shown as its id', setupLine(st({ run_preset: 'custom' }), null, null) === 'Custom' && setupLine(st({ run_preset: 'mine-1' }), presets, null) === 'mine-1');
    ok('failed reads leave that half out', setupLine(st({ run_preset: 'economy', run_pipeline: 'abcdef012345' }), null, null) === '' && setupLine(st({ run_preset: 'economy', run_pipeline: 'canon-default' }), null, null) === "canon's default");
    ok('no sprint.started: no line', setupLine(undefined, presets, pipe) === '' && !progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, []), setup: '' }).includes('spc-setup'));
    const h = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, []), setup: "Economy · canon's <b>" });
    ok('the line is first, escaped, with where each is set', /^<div class="spc-live"[^>]*><div class="spc-setup" title="Model tiers preset \(Admin › Model tiers\) · pipeline \(Factory › Pipeline\)"><span class="spc-setup-t">Economy · canon&#39;s &lt;b&gt;<\/span><\/div><div class="spc-status">/.test(h), h.slice(0, 260));
  }

  // t-84b1: a node a tier turned off is struck on the Pipeline preview with the tier's name; a project's own switch-off keeps its wording
  {
    const n2 = [{ id: 'start', kind: 'step', on: true, locked: true }, { id: 'code-simplifier', kind: 'agent', on: false, off_by: 'Economy', group: 'wrapup' }, { id: 'doc-audit', kind: 'agent', on: false, group: 'wrapup' }];
    const h2 = progressCardHtml(n2, 'normal');
    ok('a tier-off node reads "off in the Economy tier"', /data-spc-row="code-simplifier"[^]*?<span class="spc-note off" tabindex="0" title="Off in the Economy tier" aria-label="Off in the Economy tier">Off<\/span>/.test(h2), h2);
    ok('a project switch-off still reads "off in this project"', /data-spc-row="doc-audit"[^]*?<span class="spc-note off" tabindex="0" title="Off in this project" aria-label="Off in this project">Off<\/span>/.test(h2), h2);
  }

  // t-d282: an Off or Skipped note is one word, its reason the keyboard-reachable tooltip; a row that runs has no note. Protects the card on the
  // Cockpit rail and Factory > Pipeline's preview.
  {
    const n3 = [{ id: 'start', kind: 'step', on: true, locked: true }, { id: 'reviewer', kind: 'agent', on: true, skip_on: 'manual,light' }, { id: 'doc-audit', kind: 'agent', on: true }];
    const word = (mode, id, why) => new RegExp(`data-spc-row="${id}"[^]*?<span class="spc-note skip" tabindex="0" title="${why}" aria-label="${why}">Skipped</span>`).test(progressCardHtml(n3, mode));
    ok('light skip: Skipped by the light check', word('normal+light', 'reviewer', 'Skipped by the light check'));
    ok('Manual skip: Skipped by Manual', word('manual', 'reviewer', 'Skipped by Manual'));
    ok('Manual and light: Skipped by Manual and the light check', word('manual+light', 'reviewer', 'Skipped by Manual and the light check'));
    const h3 = progressCardHtml(n3, 'normal+light'), run = h3.split('<li').find(x => x.includes('data-spc-row="doc-audit"')) || '';
    ok('a row that runs has no note', run && !run.includes('spc-note'), run);
    ok('the old wording is not drawn', !/skipped ·|off in /.test(h3.replace(/title="[^"]*"|aria-label="[^"]*"/g, '')), h3);
  }

  // t-40a9 (criteria 2-3, hand-computed): sprint complete logs close.confirmed and removed-node rows after sprint.completed, and a gate's
  // re-run is running until its own finish. Protects the Cockpit rail's Sprint progress card at close (Windows VM run t-sho6).
  {
    const at = s => `2026-11-28T20:06:${String(s).padStart(2, '0')}.000Z`;
    const ev = (kind, s, data) => ({ kind, ts: at(s), data: { ticket: 't-1', ...data } });
    const rowCls = (html, id) => (new RegExp(`<li class="spc-row([^"]*)" data-spc-row="${id}"`).exec(html) || [])[1];
    const grpCls = (html, g) => (new RegExp(`<li class="spc-grp([^"]*)" data-spc-grp="${g}"`).exec(html) || [])[1];
    const draw = evs => progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs, { now: Date.parse(at(59)) }), rows: rowStates(NODES, evs) });
    const closed = [ev('sprint.started', 1), ev('plan.approved', 2), ev('close.started', 3), ev('gate.finished', 4, { role: 'evaluator', verdict: 'pass' }),
      ev('sprint.completed', 23), ev('close.confirmed', 25, { tier: 'normal' }), ev('wrapup.gate_finished', 26, { gate: 'mutation-test', result: 'removed' })];
    const st = sprintProgress(NODES, closed);
    ok('a close.confirmed and a removed row after sprint.completed: Closed, green, no current row', st.closed === true && st.tone === 'green' && st.status === 'Closed' && st.cur === '', st);
    const cc = rowCls(draw(closed), 'close');
    ok('...drawn, the Close row is done and not current', / done\b/.test(cc) && !/ cur\b/.test(cc), cc);
    const reopened = sprintProgress(NODES, [ev('sprint.completed', 10), ev('sprint.started', 20)]);
    ok('a sprint.started after the completion (reopened) is not closed', reopened.closed === false && reopened.tone !== 'green', reopened);
    const rerun = [ev('plan.approved', 0), ev('gate.started', 1, { role: 'evaluator' }), ev('gate.finished', 10, { role: 'evaluator', verdict: 'fail' }), ev('gate.started', 20, { role: 'evaluator' })];
    const r2 = rowStates(NODES, rerun).eval;
    ok('an evaluator re-run after a fail is running, run 2', r2.state === '' && r2.runs === 2, r2);
    const g2 = grpCls(draw(rerun), 'close');
    ok('...and its Final checks group is current, not failed', / grp-cur\b/.test(g2) && !/ grp-fail\b/.test(g2), g2);
    ok('...its pass then ends it done', rowStates(NODES, [...rerun, ev('gate.finished', 30, { role: 'evaluator', verdict: 'pass' })]).eval.state === 'done');
    ok('a fail report never ends a started run with no finish', rowStates(NODES, [ev('plan.approved', 0), ev('gate.started', 20, { role: 'evaluator' })], { reports: { evaluator: { verdict: 'fail' } } }).eval.state === '');
    ok('a pass report with no gate event still reads done (t-e371)', rowStates(NODES, [ev('plan.approved', 0)], { reports: { evaluator: { verdict: 'pass' } } }).eval.state === 'done');
    const rv = rowStates(NODES, [ev('plan.approved', 0), ev('gate.started', 5, { role: 'reviewer' }), ev('gate.finished', 10, { role: 'reviewer', verdict: 'YES' }), ev('gate.started', 20, { role: 'reviewer' })]).reviewer;
    ok('a reviewer re-run is running, not a stale done, run 2', rv.state === '' && rv.runs === 2, rv);
  }

  // t-323f (the VM's light close): the newest close.confirmed decides light; none leaves the ticket's mode; other kinds never count
  {
    const cc = (check, ss) => ({ kind: 'close.confirmed', ts: `2026-11-30T09:00:${ss}.000Z`, data: { ticket: 't-1', check } });
    ok('light: check=light adds +light', lightFromEvents('normal', [cc('light', '01')]) === 'normal+light');
    ok('light: already light stays one +light', lightFromEvents('normal+light', [cc('light', '01')]) === 'normal+light');
    ok('light: a newer check=full takes it back', lightFromEvents('normal+light', [cc('light', '01'), cc('full', '02')]) === 'normal');
    ok('light: the newest wins whatever the order given', lightFromEvents('normal', [cc('light', '03'), cc('full', '02')]) === 'normal+light');
    ok('light: same second, the later one in the feed wins', lightFromEvents('normal', [cc('full', '02'), cc('light', '02')]) === 'normal+light');
    ok('light: no confirmation leaves the ticket mode', lightFromEvents('manual+light', []) === 'manual+light' && lightFromEvents('normal', null) === 'normal');
    ok('light: another kind is not a confirmation', lightFromEvents('normal', [{ kind: 'close.started', ts: '2026-11-30T09:00:09.000Z', data: { check: 'light' } }]) === 'normal');
    ok('light: a newer confirmation without check (light check off) clears it', lightFromEvents('normal+light', [cc('light', '01'),
      { kind: 'close.confirmed', ts: '2026-11-30T09:00:02.000Z', data: { ticket: 't-1' } }]) === 'normal');
    // t-323f: the session's switch to the Close model begins the close: Build is done (ROW 'build' state), a Build switch is not
    const st = evs => rowStates(NODES, events(evs)).build.state;
    ok('Build done on the Close switch', st([['plan.approved'], ['build.switch', { stage: 'close', outcome: 'started' }]]) === 'done', st([['plan.approved'], ['build.switch', { stage: 'close', outcome: 'started' }]]));
    ok('Build not done on the Build switch', st([['plan.approved'], ['build.switch', { stage: 'build', outcome: 'started' }]]) !== 'done');
    ok('Build done at the yes (t-9cc4)', st([['plan.approved'], ['close.confirmed', { check: 'full' }]]) === 'done');
    ok('Build done on a reviewer gate event', st([['plan.approved'], ['gate.started', { role: 'reviewer' }]]) === 'done');
    ok('Build not done on a spec check gate event', st([['plan.approved'], ['gate.finished', { role: 'speccheck' }]]) !== 'done');
  }

  {
    // t-fdab: the plan stretch and the close question, each state then the event that ends it (good-then-bad). Hand-worked from plan.md's
    // Root-why examples: Spec check is current while the board says it runs (spec_check on) and no verdict landed since the newest start;
    // Approve plan is red only after it; Confirm close is red from close.asked until a yes, a no or the close beginning.
    const card = (evs, opts) => {
      const st = sprintProgress(NODES, events(evs), opts);
      const own = rowStates(NODES, events(evs), {}, opts);
      const html = progressCardHtml(NODES, 'normal', { ...st, rows: own });
      const cls = id => (new RegExp(`<li class="spc-row([^"]*)" data-spc-row="${id}"`).exec(html) || [])[1];
      return { st, own, html, cls };
    };
    const HR = { planWritten: true, planTier: 'high-risk', specRuns: true };
    let c = card([['sprint.started']], HR);
    ok('t-fdab C1: plan written, spec check runs, no verdict: Spec check current, blue', c.st.cur === 'spec-check' && c.st.tone === 'blue' && c.st.waiting === '', c.st);
    ok('t-fdab C1: Start and Plan done, Approve plan not current', / done\b/.test(c.cls('start')) && / done\b/.test(c.cls('plan')) && !/ cur\b/.test(c.cls('approve-plan')), [c.cls('start'), c.cls('plan'), c.cls('approve-plan')]);
    ok('t-fdab C1: the plan tier alone marks the plan written (the sidebar has no plan text)', card([['sprint.started']], { planTier: 'high-risk', specRuns: true }).st.cur === 'spec-check');
    c = card([['sprint.started'], ['gate.finished', { role: 'speccheck', verdict: 'READY' }]], HR);
    ok('t-fdab C2: after the spec verdict Approve plan is current, red, waiting on you', c.st.cur === 'approve-plan' && c.st.tone === 'red' && c.st.status === 'Waiting on you: approve the plan' && c.st.waiting === 'approve-plan', c.st);
    ok('t-fdab C2: Start, Plan, Spec check done', ['start', 'plan', 'spec-check'].every(id => / done\b/.test(c.cls(id))), ['start', 'plan', 'spec-check'].map(c.cls));
    // t-88d6: the agent writes spec-review.md, then keeps running: only the check's own gate.finished ends its row, whatever is on disk.
    // Hand-worked: started, report written: Spec check; finished: Approve plan; started again: Spec check; finished again: Approve plan.
    const START = ['gate.started', { role: 'speccheck' }], END = ['gate.finished', { role: 'speccheck', verdict: 'READY' }], WROTE = { ...HR, reports: { speccheck: { verdict: 'ready' } } };
    for (const [name, seq, opts, runs] of [
      ['a report verdict with the check still running', [START], WROTE, true],
      ['the finish after it', [START, END], WROTE, false],
      ['a check started again after a finish', [START, END, START], WROTE, true],
      ['the second finish', [START, END, START, END], WROTE, false],
      ['a check started by hand where the ticket does not need one', [START], { ...WROTE, specRuns: false }, true],
    ]) {
      const evs = [['sprint.started'], ...seq];
      c = card(evs, opts);
      ok(`t-88d6: ${name}: ${runs ? 'Spec check runs, nothing waits on you' : 'Approve plan waits on you'}`,
        runs ? c.st.cur === 'spec-check' && c.st.tone === 'amber' && c.st.status === 'Running' && / cur\b/.test(c.cls('spec-check')) && !/ cur\b/.test(c.cls('approve-plan')) && waitingOn(events(evs), opts) === ''
          : c.st.cur === 'approve-plan' && c.st.tone === 'red' && c.st.status === 'Waiting on you: approve the plan' && / done\b/.test(c.cls('spec-check')) && waitingOn(events(evs), opts) === 'approve-plan', c.st);
    }
    ok('t-88d6: a written plan alone (no Tier) waits on you, or on the spec check when the ticket needs one', waitingOn(events([['sprint.started']]), { planWritten: true }) === 'approve-plan'
      && waitingOn(events([['sprint.started']]), { planWritten: true, specRuns: true }) === '' && card([['sprint.started']], { planWritten: true, specRuns: true }).st.cur === 'spec-check');
    ok('t-88d6: a Tier alone waits on you when the ticket needs no spec check', waitingOn(events([['sprint.started']]), { planTier: 'normal' }) === 'approve-plan');
    c = card([['sprint.started'], START, ['build.switch', { stage: 'plan', line: 'switch', outcome: 'started' }]], {});
    ok('t-88d6: a running spec check means the plan is written, also after a switch back to Plan', c.st.cur === 'spec-check' && c.st.waiting === '', c.st);
    ok('t-88d6: a gate event with no data is no spec check and does not throw', waitingOn([{ kind: 'sprint.started', ts: '2026-11-19T10:00:00.000Z' }, { kind: 'gate.started', ts: '2026-11-19T10:00:01.000Z' }], { planTier: 'normal' }) === 'approve-plan');
    // reviewer: sprint start keeps an older run's spec-review.md: with no spec check dispatched in this run its verdict is not this run's
    c = card([['sprint.started']], { reports: { speccheck: { verdict: 'ready' } }, specRuns: true });
    ok('t-fdab C1: an older run\'s spec report alone does not mark the plan written or wait on you', c.st.cur === 'plan' && c.st.tone === 'blue' && c.st.waiting === '', c.st);
    c = card([['sprint.started']], { ...HR, reports: { speccheck: { verdict: 'ready' } } });
    ok('t-fdab C1: an older run\'s spec report does not end this run\'s spec check', c.st.cur === 'spec-check' && c.st.waiting === '', c.st);
    c = card([['gate.finished', { role: 'speccheck', verdict: 'READY' }], ['sprint.started']], HR);
    ok('t-fdab C1: a verdict from before the newest start does not count', c.st.cur === 'spec-check' && c.st.waiting === '', c.st);
    c = card([['sprint.started']], { planWritten: true, planTier: 'normal', specRuns: false });
    ok('t-fdab C3: spec check off: Plan done, Approve plan current and red', c.st.cur === 'approve-plan' && c.st.tone === 'red' && / done\b/.test(c.cls('plan')), c.st);
    c = card([['sprint.started'], ['gate.finished', { role: 'speccheck' }], ['plan.approved']], HR);
    ok('t-fdab C4: plan.approved: Build current, nothing red, no wait', c.st.cur === 'build' && c.st.tone === 'blue' && c.st.waiting === '', c.st);
    ok('t-fdab C2->C4: waitingOn says approve-plan, then nothing after the approval',
      waitingOn(events([['sprint.started'], ['gate.finished', { role: 'speccheck' }]]), HR) === 'approve-plan'
      && waitingOn(events([['sprint.started'], ['gate.finished', { role: 'speccheck' }], ['plan.approved']]), HR) === '');
    ok('t-fdab: waitingOn with no plan written and no tier is nothing', waitingOn(events([['sprint.started']]), {}) === '');
    const ASK = [['sprint.started'], ['plan.approved'], ['close.asked']];
    c = card(ASK, {});
    ok('t-fdab C8: close.asked: Confirm close current, red, waiting on you', c.st.cur === 'confirm-close' && c.st.tone === 'red' && c.st.status === 'Waiting on you: confirm the close' && / cur\b/.test(c.cls('confirm-close')), c.st);
    ok('t-fdab C8, t-7163: the Closing parent holds Confirm close, Wrapup gates, Final checks, Move to Done in that order',
      /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span><ol class="spc-rail spc-kids"><li class="spc-row[^"]*" data-spc-row="confirm-close"[^]*?data-spc-grp="wrapup"[^]*?data-spc-grp="close"[^]*?data-spc-row="close"[^]*<\/ol><\/li><\/ol><\/div>$/.test(c.html), c.html.slice(-600));
    ok('t-fdab C8: Confirm close carries the You tag', /data-spc-row="confirm-close"[^>]*><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Confirm close<\/span><span class="spc-k you">You<\/span>/.test(c.html), null);
    c = card([...ASK, ['close.confirmed', { check: 'full' }]], {});
    ok('t-fdab C8: after the yes Confirm close is done and Build too, no row current (t-9cc4)', / done\b/.test(c.cls('confirm-close')) && / done\b/.test(c.cls('build')) && c.st.cur === '' && c.st.waiting === '', [c.cls('confirm-close'), c.st]);
    c = card([...ASK, ['close.declined']], {});
    ok('t-fdab C8: a no ends the ask: Build current, Confirm close not done, no wait', c.st.cur === 'build' && c.st.tone === 'blue' && !/ done\b/.test(c.cls('confirm-close')) && c.st.waiting === '', c.st);
    ok('t-fdab C8: the close beginning ends the ask', waitingOn(events([...ASK, ['close.started']])) === '' && waitingOn(events(ASK)) === 'confirm-close');
    ok('t-fdab C8: an ask again after a no waits again', waitingOn(events([...ASK, ['close.declined'], ['close.asked']])) === 'confirm-close');
    ok('t-fdab C8: the unconfirmed close refusal after the ask still says confirm the close',
      sprintProgress(NODES, events([...ASK, ['gate.rejected', { role: 'sprint', reason: 'close_confirm' }]]), {}).status === 'Waiting on you: confirm the close');
    ok('t-fdab C8: lightFromEvents ignores the ask', lightFromEvents('normal', events(ASK)) === 'normal');
    // reviewer mutants: the newest run's yes only; a refused close or a pending switch keeps its own status; a completed sprint waits on no one
    c = card([['sprint.started'], ['plan.approved'], ['close.asked'], ['close.confirmed'], ['sprint.started']], {});
    ok('t-fdab C8: an older run\'s yes does not mark Confirm close done', !/ done\b/.test(c.cls('confirm-close')) && c.own['confirm-close'].state === '', c.own['confirm-close']);
    // (events that do not begin the close, so the ask still stands: only the own-status rule decides)
    const refused = sprintProgress(NODES, events([...ASK, ['gate.rejected', { role: 'sprint', reason: 'acceptance' }]]), {});
    ok('t-fdab C8: a refused close after the ask keeps its own status', refused.waiting === 'confirm-close' && refused.status.includes('Close refused'), refused);
    const pend = sprintProgress(NODES, events([...ASK, ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'opus' }]]), {});
    ok('t-fdab C8: a pending switch after the ask keeps its own status', pend.status.startsWith('Switching to') && pend.pulse === true, pend);
    ok('t-fdab C8: a completed sprint waits on no one', waitingOn(events([...ASK, ['sprint.completed']])) === '');
    // mutation sweep survivors (t-fdab): each pins a rule the sweep showed no test could fail
    ok('t-fdab C1: a running spec check (started, no verdict or report) is not a verdict', waitingOn(events([['sprint.started'], ['gate.started', { role: 'speccheck' }]]), HR) === '');
    ok('t-fdab C1: another gate\'s finish is not a spec verdict', waitingOn(events([['sprint.started'], ['gate.finished', { role: 'reviewer' }]]), HR) === '');
    ok('t-fdab C1: the plan stretch says what comes next', card([['sprint.started']], HR).st.status === 'Plan written: spec check next' && card([['sprint.started']], {}).st.status === 'Writing the plan', card([['sprint.started']], HR).st.status);
    ok('t-fdab C1: rowStates marks Plan done on the tier alone, and not with neither', rowStates(NODES, events([['sprint.started']]), {}, { planTier: 'normal' }).plan.state === 'done' && rowStates(NODES, events([['sprint.started']]), {}, {}).plan.state === '');
    const resumed = sprintProgress(NODES, events([...ASK, ['build.switch', { stage: 'build', line: 'continue', outcome: 'started' }]]), {});
    ok('t-fdab C8: a started switch after the ask still waits on you (only pending or failed keep their own)', resumed.status === 'Waiting on you: confirm the close', resumed);
    ok('t-fdab C8: Confirm close starts when the question is put', stepStartTimes(NODES, events(ASK))['confirm-close'] === Date.parse(events(ASK)[2].ts), stepStartTimes(NODES, events(ASK)));
    const onlyClose = closeParent([{ id: 'build' }, { group: 'close', kids: [{ id: 'eval' }] }, { id: 'close' }]);
    ok('t-fdab C9: closeParent wraps a Final checks group with no Wrapup group', onlyClose.length === 2 && onlyClose[1].group === 'closeall' && onlyClose[1].kids.map(k => k.id || k.group).join() === 'confirm-close,close,close', onlyClose);
    ok('t-fdab C9: a list whose Close row comes before its groups is left alone', closeParent([{ id: 'close' }, { group: 'wrapup', kids: [] }]).length === 2);
    const live = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, events(ASK), {}), rows: rowStates(NODES, events(ASK)), times: stepStartTimes(NODES, events(ASK)) });
    ok('t-fdab C9: the Closing parent carries no count or time of its own (its groups do)', /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span><ol/.test(live) && /data-spc-grp="wrapup"[^>]*>[^]*?spc-count/.test(live), live.slice(live.indexOf('closeall') - 40, live.indexOf('closeall') + 200));
    // break-it: event text is data: prototype names, dates and nested data never throw or become a version
    ok('t-fdab C12: an alias that is a prototype name gets no version', shortModel('constructor') === 'Constructor');
    ok('t-fdab C5: the wait wording has one copy', WAIT_LABEL['approve-plan'] === 'approve the plan' && WAIT_LABEL['confirm-close'] === 'confirm the close');
    // C9: the Pipeline preview draws the same Closing parent; groupRows (Admin's check list) keeps its two groups
    const pv = progressCardHtml(NODES, 'normal');
    ok('t-fdab C9: the preview draws the Closing parent with Confirm close, Wrapup gates, Final checks', /data-spc-grp="closeall"[^]*?data-spc-row="confirm-close"[^]*?data-spc-grp="wrapup"[^]*?data-spc-grp="close"/.test(pv), null);
    ok('t-7163: the preview\'s parent reads Closing and its last row, the close step, reads Move to Done (t-9cc4)', /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span>/.test(pv) && /data-spc-row="close"[^>]*><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Move to Done<\/span>/.test(pv), pv.slice(pv.indexOf('closeall') - 40, pv.indexOf('closeall') + 160));
    ok('t-fdab C9: groupRows is unchanged (no closeall for Admin)', !groupRows(NODES.filter(n => n.only !== 'manual')).some(x => x.group === 'closeall'));
    ok('t-fdab: closeParent leaves a list with no Close row alone', JSON.stringify(closeParent([{ id: 'start' }])) === JSON.stringify([{ id: 'start' }]));
  }

  // t-9cc4: what runs during the close. T(min) is minutes after the t-77b4 sprint's start; draw() reads the card the way the CSS does:
  // pulses = the elements that would animate (a current row's or a pulsing Closing dot unless the switch tag pulses, or that tag).
  {
    const T = m => new Date(Date.parse('2026-12-21T19:47:00.000Z') + m * 60e3).toISOString();
    const E = (m, kind, data) => ({ kind, ts: T(m), data: { ticket: 't-1', ...(data || {}) } });
    const draw = (evs, now, o = {}) => {
      const opts = { working: true, now: Date.parse(T(now)), planWritten: true, ...o };
      const st = sprintProgress(NODES, evs, opts), own = rowStates(NODES, evs, OK, opts);
      const html = progressCardHtml(NODES, 'normal', { ...st, rows: own, times: stepStartTimes(NODES, evs), now: opts.now });
      const still = html.includes('data-still="1"'), cur = rows(html).filter(r => / cur\b/.test(r.cls)).map(r => r.id);
      const grp = g => (new RegExp(`<li class="spc-grp([^"]*)" data-spc-grp="${g}"`).exec(html) || [])[1] || '';
      const pulses = [...(still ? [] : cur), ...(!still && /grp-pulse/.test(html) ? ['Closing'] : []), ...(html.includes('data-pulse="1"') ? ['tag'] : [])];
      return { st, own, html, cur: cur.join(), pulses: pulses.join(), closing: grp('closeall'), cls: id => (rows(html).find(r => r.id === id) || { cls: null }).cls,
        sub: id => (new RegExp(`data-spc-row="${id}"[^]*?</li>`).exec(html) || [''])[0].replace(/^[^]*?class="spc-sub"[^>]*>([^<]*)<[^]*$|^[^]*$/, '$1') };
    };
    // the t-77b4 close with the events this ticket adds, and the one thing that pulses after each (hand-worked from the ticket's Expected)
    const R = [
      [0, 'sprint.started', {}], [13, 'plan.approved', {}], [28, 'close.asked', {}],
      [41, 'close.confirmed', {}, 'Closing'],
      [41.1, 'evidence.started', { name: 'pre-gate' }, 'Closing'], [41.3, 'evidence.stamped', { name: 'pre-gate', exit: '0' }, 'Closing'],
      [41.4, 'close.started', {}, 'code-simplifier'], [41.5, 'wrapup.gate_finished', { gate: 'code-simplifier', result: 'ran' }, 'Closing'],
      [42, 'gate.started', { role: 'reviewer', model: 'opus' }, 'reviewer'], [44, 'wrapup.gate_finished', { gate: 'doc-audit', result: 'skipped' }, 'reviewer'],
      [49, 'gate.finished', { role: 'reviewer', verdict: 'NO', model: 'opus', model_id: 'claude-opus-5-6' }, 'security-review'],
      [58, 'wrapup.gate_finished', { gate: 'security-review', result: 'ran' }, 'Closing'],
      [59, 'evidence.started', { name: 'test-sh-fast' }, 'fast-evidence'], [61, 'evidence.stamped', { name: 'test-sh-fast', exit: '0' }, 'Closing'],
      [62, 'gate.started', { role: 'evaluator', model: 'opus' }, 'eval'], [66, 'gate.finished', { role: 'evaluator', verdict: 'pass', model: 'opus', model_id: 'claude-opus-5-5' }, 'Closing'],
      [66.1, 'evidence.started', { name: 'test-sh', heavy: 'suite' }, 'test-stamp'], [70, 'evidence.stamped', { name: 'test-sh', exit: '0', heavy: 'suite' }, 'Closing'],
      [70.1, 'evidence.started', { name: 'full', heavy: 'board' }, 'board-spec'], [107, 'evidence.stamped', { name: 'full', exit: '0', heavy: 'board' }, 'Closing'],
      [108, 'complete.started', {}, 'close'], [108.1, 'sprint.completed', {}, ''],
    ];
    const upTo = i => R.slice(0, i + 1).map(([m, k, d]) => E(m, k, d));
    R.forEach(([m, k, d, want], i) => {
      const c = draw(upTo(i), m + 0.01), name = `t-9cc4 replay ${m} ${k} ${d.name || d.role || d.gate || ''}`;
      ok(`${name}: at most one pulse`, !c.pulses.includes(','), c.pulses);
      if (want === undefined) return;
      ok(`${name}: ${want || 'nothing'} pulses`, c.pulses === want, [c.pulses, c.st]);
      ok(`${name}: Closing is ${k === 'sprint.completed' ? 'done' : 'active'}`, (k === 'sprint.completed' ? / grp-done/ : / grp-cur/).test(c.closing), c.closing);
      ok(`${name}: Build is done`, / done\b/.test(c.cls('build')), c.cls('build'));
      const idle = draw(upTo(i), m + 0.01, { working: false });
      ok(`${name}: an idle session never pulses Closing`, !/grp-pulse/.test(idle.html), idle.pulses);
    });
    const at = (n, now, o) => draw(upTo(R.findIndex(r => r[1] === n[0] && (!n[1] || r[2].name === n[1] || r[2].role === n[1]))), now, o);
    const ids = html => rows(html).map(r => r.id);
    let c = at(['evidence.started', 'full'], 105);
    ok('t-9cc4 C3: 35 minutes in, Board spec is still current, after test-stamp and before the last row', c.cur === 'board-spec' && ids(c.html).slice(-3).join() === 'test-stamp,board-spec,close', ids(c.html));
    ok('t-9cc4 C6: Move to Done is neither current nor done while it runs', c.cls('close') === '', c.cls('close'));
    ok('t-9cc4 C3: no full board spec, no row', !ids(at(['evidence.stamped', 'test-sh'], 71).html).includes('board-spec'));
    ok('t-9cc4 C3: stamped 0 is done', / done\b/.test(at(['evidence.stamped', 'full'], 107.5).cls('board-spec')));
    const base = upTo(R.findIndex(r => r[1] === 'evidence.stamped' && r[2].name === 'test-sh')), board = E(70.1, 'evidence.started', { name: 'full', heavy: 'board' });
    c = draw([...base, board, E(107, 'evidence.stamped', { name: 'full', exit: '1', heavy: 'board' })], 108);
    ok('t-9cc4 C3: stamped 1 reads failed', c.html.includes('data-spc-row="board-spec"') && /data-spc-row="board-spec"[^]*?spc-note fail">failed/.test(c.html) && c.cur === '');
    c = draw([...base, board, E(90, 'evidence.refused', { name: 'full', heavy: 'board' })], 91);
    ok('t-9cc4 C3: refused: not current, reads failed', c.cur === '' && c.own['board-spec'].state === 'failed' && c.pulses === 'Closing', [c.cur, c.own['board-spec']]);
    c = draw([...base, board, E(90, 'evidence.refused', { name: 'full', heavy: 'board' }), E(92, 'evidence.started', { name: 'full', heavy: 'board' })], 93);
    ok('t-9cc4 C3: run again: current, no longer failed', c.cur === 'board-spec' && c.own['board-spec'].state === '', c.own['board-spec']);
    // C4: refused suites; a full suite before the pass is the fast evidence
    const pass = upTo(R.findIndex(r => r[1] === 'gate.finished' && r[2].role === 'evaluator')), pre = upTo(R.findIndex(r => r[2].gate === 'security-review'));
    c = draw([...pass, E(67, 'evidence.started', { name: 'test-sh', heavy: 'suite' }), E(68, 'evidence.refused', { name: 'test-sh', heavy: 'suite' })], 69);
    ok('t-9cc4 C4: a refused full suite: test-stamp failed, not current', c.cur === '' && c.own['test-stamp'].state === 'failed' && c.own['fast-evidence'].state === 'done', c.own['test-stamp']);
    c = draw([...pre, E(59, 'evidence.started', { name: 'test-sh', heavy: 'suite' })], 60);
    ok('t-9cc4 C4: the full suite before the pass is on fast-evidence', c.cur === 'fast-evidence', c.cur);
    c = draw([...pre, E(59, 'evidence.started', { name: 'test-sh-fast' }), E(60, 'evidence.refused', { name: 'test-sh-fast' })], 60.5);
    ok('t-9cc4 C4: refused fast evidence reads failed', c.cur === '' && c.own['fast-evidence'].state === 'failed');
    c = draw([E(0, 'sprint.started'), E(1, 'plan.approved'), E(5, 'evidence.started', { name: 'test-sh-fast' }), E(6, 'evidence.started', { name: 'b', heavy: 'board' })], 7);
    ok('t-9cc4 C4: stamps before the yes move no row and draw none', c.cur === 'build' && c.own['board-spec'] === undefined && !/grp-cur|grp-pulse/.test(c.closing), [c.cur, c.closing]);
    c = draw([E(0, 'sprint.started'), E(1, 'plan.approved'), E(5, 'evidence.started', { name: 'test-sh-fast' }), E(6, 'close.confirmed')], 7);
    ok('t-9cc4 C4: a stamp begun before the yes stays off the card after it', c.cur === '' && c.pulses === 'Closing', c.st);
    // C6: a refused close, with no reason of its own and with one
    const go = upTo(R.findIndex(r => r[1] === 'complete.started'));
    c = draw([...go, E(108.1, 'complete.refused')], 109);
    ok('t-9cc4 C6: complete.refused: red, Close refused, no row current', c.cur === '' && c.st.tone === 'red' && c.st.status.startsWith('Close refused') && c.html.includes('Close refused'), c.st);
    c = draw([...go, E(108.1, 'gate.rejected', { role: 'sprint', reason: 'caps' })], 109);
    ok('t-9cc4 C6: a reason is shown', c.st.status === 'Close refused: caps' && c.cur === '', c.st);
    c = draw([...go, E(108.1, 'gate.rejected', { role: 'sprint', reason: 'caps' }), E(108.2, 'complete.refused')], 109);
    ok('t-9cc4 C6: ...and kept when the same attempt also wrote complete.refused', c.st.status === 'Close refused: caps', c.st);
    c = draw([...go, E(108.1, 'gate.rejected', { role: 'sprint', reason: 'caps' }), E(110, 'complete.started')], 111);
    ok('t-9cc4 C6: the next attempt runs again', c.cur === 'close' && c.st.tone === 'blue', c.st);
    c = draw([...go, E(108.1, 'gate.rejected', { role: 'sprint', reason: 'caps' }), E(110, 'complete.started'), E(110.1, 'complete.refused')], 111);
    ok('t-9cc4 C6: an older attempt\'s reason is not this one\'s', c.st.status === 'Close refused: the session says why', c.st);
    // C7: from the yes, not before; a no takes it back; needs you is steady
    ok('t-9cc4 C7: the ask alone is no active close', at(['close.asked'], 29).st.closing === false);
    c = draw([...upTo(2), E(30, 'close.confirmed'), E(31, 'close.declined')], 32);
    ok('t-9cc4 C7: a no after the yes ends it', c.st.closing === false && c.cur === 'build', c.st);
    c = at(['close.confirmed'], 41.05, { needsYou: true, working: false });
    ok('t-9cc4 C7: needs you: active, steady', / grp-cur/.test(c.closing) && c.pulses === '', c.closing);
    // a second yes while the close runs (its ask comes first, always): the row the close was on, never Confirm close
    for (const [step, row] of [[E(41.4, 'close.started'), firstClosing(NODES, 'normal')], [E(49, 'gate.finished', { role: 'reviewer', verdict: 'YES' }), 'security-review']]) {
      c = draw([...upTo(3), step, E(50, 'close.asked'), E(51, 'close.confirmed')], 52);
      ok(`t-9cc4: a second yes after ${step.kind} keeps ${row} current`, c.cur === row && c.pulses === row, [c.cur, c.pulses]);
    }
    // a close that began, then a no: a refused close stays on no row (t-985c), Build is long done
    c = draw([...upTo(1), E(30, 'close.started'), E(31, 'close.asked'), E(32, 'close.declined'), E(33, 'gate.rejected', { role: 'sprint', reason: 'integrity' })], 34);
    ok('t-9cc4: a refusal after a close that began and a no stays on no row', c.cur === '', c.st);
    // C8: starts with no end; a pending switch's tag is the one pulse
    ok('t-9cc4 C8: a board spec runs for up to 4 hours', at(['evidence.started', 'full'], 70 + 239).cur === 'board-spec' && at(['evidence.started', 'full'], 70 + 241).pulses === 'Closing');
    ok('t-9cc4 C8: another stamp for up to 2', at(['evidence.started', 'test-sh'], 66 + 119).cur === 'test-stamp' && at(['evidence.started', 'test-sh'], 66 + 121).cur === '');
    ok('t-9cc4 C8: a gate for up to 2', at(['gate.started', 'evaluator'], 62 + 119).cur === 'eval' && at(['gate.started', 'evaluator'], 62 + 121).cur === '');
    ok('t-9cc4 C8: sprint complete for up to 2', at(['complete.started'], 108 + 119).cur === 'close' && at(['complete.started'], 108 + 121).cur === '');
    c = at(['plan.approved'], 13 + 180);
    ok('t-9cc4 C8: a 3-hour Build is still current', c.pulses === 'build', c.pulses);
    for (const stage of ['build', 'close']) {
      c = draw([...(stage === 'close' ? upTo(6) : upTo(1)), E(43, 'build.switch', { stage, line: 'switch', outcome: 'pending', model: 'opus' })], 43.1);
      ok(`t-9cc4 C8: a pending ${stage} switch: only the tag pulses`, c.pulses === 'tag' && c.st.status === `Switching to Opus for ${stage === 'close' ? 'the close' : 'Build'}…`, [c.pulses, c.st]);
    }
    // reviewer: what the person must read wins over a step that still runs; work after a refusal clears it
    const runs = E(68, 'evidence.started', { name: 'test-sh', heavy: 'suite' });
    c = draw([...pass, runs, E(69, 'gate.rejected', { role: 'sprint', reason: 'caps' })], 70);
    ok('t-9cc4: a refusal shows over a stamp that still runs', c.st.tone === 'red' && c.st.status === 'Close refused: caps', c.st);
    c = draw([...pass, runs, E(69, 'build.switch', { stage: 'close', line: 'switch', outcome: 'pending', model: 'opus' })], 70);
    ok('t-9cc4: a pending switch shows over a stamp that still runs', c.pulses === 'tag', [c.pulses, c.st]);
    c = draw([...go, E(108.1, 'complete.refused'), E(110, 'gate.finished', { role: 'evaluator', verdict: 'pass' })], 111);
    ok('t-9cc4: an evaluator pass after a refusal clears it', c.st.status === 'Ready to close', c.st);
    ok('t-9cc4: a stamp from before the yes gives its row no start time', stepStartTimes(NODES, [E(0, 'sprint.started'), E(5, 'evidence.started', { name: 'test-sh-fast' }), E(6, 'close.confirmed')])['fast-evidence'] === undefined);
    const offNodes = NODES.map(n => (n.id === 'test-stamp' ? { ...n, on: false } : n));
    ok('t-9cc4: a step the pipeline has off is never current', sprintProgress(offNodes, [...pass, runs], { now: Date.parse(T(69)) }).cur === '');
    // mutation sweep: which stamp or gate an end belongs to, and what the row says
    const suite = m => E(m, 'evidence.started', { name: 'test-sh', heavy: 'suite' });
    ok('t-9cc4: a running stamp says Running, sprint complete Moving to Done', draw([...pass, suite(67)], 68).st.status === 'Running' && draw(go, 108.05).st.status === 'Moving to Done');
    ok('t-9cc4: another stamp\'s end does not end this one', draw([...pass, suite(67), E(68, 'evidence.stamped', { name: 'pre-gate', exit: '0' })], 69).cur === 'test-stamp');
    ok('t-9cc4: another gate\'s finish does not end this one', draw([...upTo(3), E(42, 'gate.started', { role: 'evaluator' }), E(43, 'gate.finished', { role: 'reviewer', verdict: 'YES' })], 44).cur === 'eval');
    ok('t-9cc4 C4: a reviewer re-run after the pass leaves the full suite on test-stamp', draw([...pass, E(66.5, 'gate.finished', { role: 'reviewer', verdict: 'NO' }), suite(67)], 68).cur === 'test-stamp');
    ok('t-9cc4 C4: the full suite after a failed evaluator is on fast-evidence', draw([...pre, E(62, 'gate.finished', { role: 'evaluator', verdict: 'fail' }), suite(67)], 68).cur === 'fast-evidence');
    ok('t-9cc4 C4: ...and after the evaluator started again', draw([...pass, E(66.5, 'gate.started', { role: 'evaluator' }), suite(67)], 68).cur === 'fast-evidence');
    ok('t-9cc4: a running step shows its start time', stepStartTimes(NODES, [...pass, suite(67)])['test-stamp'] === Date.parse(T(67)) && stepStartTimes(NODES, go).close === Date.parse(T(108)));
    c = draw([...base, board], 71);
    ok('t-9cc4 C3: Board spec has its name, a Step tag, and no end while it runs', /data-spc-row="board-spec"[^]*?>Board spec<[^]*?>Step</.test(c.html) && c.own['board-spec'].end === undefined, c.own['board-spec']);
    ok('t-9cc4 C3: its end is its stamp\'s time', draw([...base, board, E(107, 'evidence.stamped', { name: 'full', exit: '0', heavy: 'board' })], 108).own['board-spec'].end === Date.parse(T(107)));
    const noStamp = NODES.filter(n => n.id !== 'test-stamp'), ev2 = [...base, board], o2 = { now: Date.parse(T(71)) };
    ok('t-9cc4 C3: in a pipeline with no test-stamp it sits before the last row', rows(progressCardHtml(noStamp, 'normal', { ...sprintProgress(noStamp, ev2, o2), rows: rowStates(noStamp, ev2) })).map(r => r.id).slice(-2).join() === 'board-spec,close');
    ok('t-9cc4: a second yes 3 hours into a close with no gate keeps its row', draw([...upTo(3), E(42, 'close.started'), E(230, 'close.asked'), E(231, 'close.confirmed')], 232).cur === firstClosing(NODES, 'normal'));
    c = draw([...upTo(2), E(30, 'evidence.started', { name: 'full', heavy: 'board' }), E(35, 'evidence.stamped', { name: 'full', exit: '0', heavy: 'board' }), E(41, 'close.confirmed')], 42);
    ok('t-9cc4 C4: a board spec stamped before the yes draws no row after it', c.own['board-spec'] === undefined, c.own['board-spec']);
    ok('t-9cc4 C4: with no close, a stamp dates no row', stepStartTimes(NODES, [E(0, 'sprint.started'), E(5, 'evidence.started', { name: 'test-sh-fast' })])['fast-evidence'] === undefined);
    ok('t-9cc4 C7: a yes after a no is a close again', draw([...upTo(3), E(42, 'close.declined'), E(50, 'close.confirmed')], 51).st.closing === true);
    ok('t-9cc4 C7: a close that began with no recorded yes is active too', draw([...upTo(1), E(41, 'close.started')], 42).st.closing === true);
    c = draw([...upTo(3), E(42, 'gate.started', { role: 'reviewer' })], 42 + 121);
    ok('t-9cc4 C8: a gate that never came back says so, in blue', c.st.status === 'A gate started and never reported back' && c.st.tone === 'blue', c.st);
    // break-it: event text and times the card must survive
    const S3 = upTo(3);
    for (const [why, e] of [['a bare claude-', E(42, 'gate.started', { role: 'reviewer', model: 'claude-' })], ['a bare claude- in step.cost', E(42, 'step.cost', { step: 'build', models: 'claude-:5' })],
      ...['constructor', '__proto__', 'toString'].map(o => [`the switch outcome ${o}`, E(42, 'build.switch', { stage: 'build', outcome: o })])]) {
      let err = ''; try { c = draw([...S3, e], 43); } catch (x) { err = x.message; }
      ok(`t-9cc4: ${why} neither throws nor prints an object`, !err && !c.html.includes('[object'), err || c.st);
    }
    let noData = ''; try { draw([...S3, E(42, 'gate.started', { role: 'reviewer' }), { kind: 'gate.rejected', ts: T(43) }], 44); } catch (x) { noData = x.message; }
    ok('t-9cc4: an event with no data never throws', noData === '', noData);
    for (const [k, d] of [['gate.started', { role: 'reviewer' }], ['evidence.started', { name: 'test-sh' }], ['complete.started', {}]]) ok(`t-9cc4 C8: a ${k} dated a day ahead is not running`, draw([...S3, E(1500, k, d)], 43).cur === '');
    c = draw([...S3, E(42, 'gate.started', { role: 'reviewer' }), E(400, 'close.asked'), E(401, 'close.confirmed')], 402);
    ok('t-9cc4 C8: a second yes does not revive a gate that died hours ago', c.cur === '' && c.pulses === 'Closing', c.st);
    // C12: each row from its own record; an alias stays an alias whatever versions the ticket names
    const seen = (m, stage, model) => E(m, 'session.model', { stage, model, line: 'seen' }), alias = (m, stage) => E(m, 'session.model', { stage, model: 'opus', line: 'same' });
    const V = [...upTo(R.findIndex(r => r[1] === 'gate.finished' && r[2].role === 'evaluator')), seen(1, 'plan', 'claude-opus-5-6'), seen(14, 'build', 'claude-sonnet-5-6'), alias(20, 'build'),
      E(13.5, 'implement.started', { model: 'opus' }), seen(43, 'close', 'claude-fable-5-2'), E(43.5, 'build.switch', { stage: 'close', line: 'continue', outcome: 'started', model: 'opus' })];
    c = draw(V, 67);
    ok('t-9cc4 C12: Start and Plan, Build, Move to Done: their own stage\'s transcript', ['start', 'plan', 'build', 'close'].map(c.sub).join('|') === 'Opus 5.6|Opus 5.6|Sonnet 5.6|Session: Fable 5.2', ['start', 'plan', 'build', 'close'].map(c.sub));
    ok('t-9cc4 C12: Reviewer Opus 5.6, Evaluator Opus 5.5: each gate\'s own', c.sub('reviewer') === 'Opus 5.6' && c.sub('eval') === 'Opus 5.5', [c.sub('reviewer'), c.sub('eval')]);
    c = draw([...V, E(68, 'gate.started', { role: 'evaluator', model: 'opus' })], 69);
    ok('t-9cc4 C12: a running gate reads the alias alone', c.sub('eval') === 'Opus · Run 2', c.sub('eval'));
    c = draw([seen(-90, 'plan', 'claude-opus-5-5'), E(0, 'sprint.started'), alias(1, 'plan')], 2);
    ok('t-9cc4 C12: an older run\'s transcript record is not this run\'s', c.sub('plan') === 'Opus', c.sub('plan'));
    ok('t-9cc4 C12: gates run inline and scripts name no model', ['code-simplifier', 'security-review', 'test-stamp', 'fast-evidence'].every(id => c.sub(id) === ''));
    // C13: one time when start and end read the same
    const w = progressCardHtml(NODES, 'normal', { cur: '', tone: 'blue', status: '', now: Date.parse(T(60)), times: { 'code-simplifier': Date.parse(T(41.1)) }, rows: Object.fromEntries(INLINE_GATES.map(g => [g, { state: 'done', runs: 0, end: Date.parse(T(41.5)) }])) });
    const wt = (/data-spc-grp="wrapup"[^]*?class="spc-t"[^>]*>([^<]*)</.exec(w) || [])[1];
    ok('t-9cc4 C13: a group that starts and ends in one minute shows the time once', !!wt && !wt.includes('–'), wt);
    // C9
    ok('t-9cc4 C9: the names', ['Closing', 'Confirm close', 'Wrapup gates', 'Final checks', 'Move to Done'].every(n => c.html.includes(`<span class="spc-n">${n}</span>`)) && !/>Close( gates)?</.test(c.html));
  }

  // t-bdba: sprintStage, the desktop sidebar's stage. Each step is a stage, then the event that ends it, by hand; the card's own current row (or
  // its Closing parent) names the same step.
  {
    const HR = { planTier: 'high-risk', specRuns: true }, NR = { planTier: 'normal' };
    const S = ['sprint.started'], A = ['plan.approved'], SC = k => [k, { role: 'speccheck' }];
    for (const [name, evs, opts, want] of [
      ['no events', [], {}, ''],
      ['a ticket before sprint start', [['implement.started']], NR, ''],
      ['started', [S], {}, 'Plan'],
      ['started, nothing written, a spec check to come', [S], { specRuns: true }, 'Plan'],
      ['plan text alone, a spec check to come', [S], { planWritten: true, specRuns: true }, 'Spec check'],
      ['plan written, spec check next', [S], HR, 'Spec check'],
      ['spec check running', [S, SC('gate.started')], NR, 'Spec check'],
      ['spec check finished', [S, SC('gate.started'), SC('gate.finished')], HR, 'Approve plan'],
      ['plan written, no spec check', [S], NR, 'Approve plan'],
      ['approved', [S, A], NR, 'Build'],
      ['the switch to Build', [S, A, ['build.switch', { stage: 'build', outcome: 'started' }]], NR, 'Build'],
      ['a refused close, before any yes', [S, A, ['gate.rejected', { role: 'sprint', reason: 'close_confirm' }]], NR, 'Build'],
      ['asked to close', [S, A, ['close.asked']], NR, 'Confirm close'],
      ['a no', [S, A, ['close.asked'], ['close.declined']], NR, 'Build'],
      ['a yes', [S, A, ['close.asked'], ['close.confirmed']], NR, 'Closing'],
      ['reviewer running', [S, A, ['close.confirmed'], ['close.started'], ['gate.started', { role: 'reviewer' }]], NR, 'Closing'],
      ['evaluator passed', [S, A, ['close.confirmed'], ['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'pass' }]], NR, 'Closing'],
      ['completed', [S, A, ['close.confirmed'], ['sprint.completed']], NR, ''],
      ['started again after a close', [S, A, ['close.confirmed'], ['sprint.completed'], S], {}, 'Plan'],
    ]) {
      const got = sprintStage(events(evs), opts);
      ok(`t-bdba stage: ${name} is ${want || 'none'}`, got === want && sprintStage(events(evs).reverse(), opts) === want, got);
      const st = sprintProgress(NODES, events(evs), opts);
      const card = st.closed || !evs.some(e => e[0] === 'sprint.started') ? '' : st.closing ? 'Closing' : { plan: 'Plan', 'spec-check': 'Spec check', 'approve-plan': 'Approve plan', build: 'Build', 'confirm-close': 'Confirm close' }[st.cur];
      ok(`t-bdba stage: ${name}: the card agrees`, card === want || (want === 'Build' && !st.cur), { card, cur: st.cur });
    }
    ok('t-bdba stage: a switch back to Plan reopens the plan', sprintStage(events([S, A, ['build.switch', { stage: 'plan', outcome: 'started' }]]), {}) === 'Plan');
    ok('t-bdba stage: junk events do not throw', sprintStage([null, 3, {}, { kind: 4 }, { kind: 'sprint.started' }], NR) === 'Approve plan' && sprintStage(null) === '');
  }

  // t-bdba C20: the stamped test runs under Build. Times by hand: approved 10:00, minutes after it.
  {
    const T0 = Date.parse('2026-11-19T10:00:00.000Z'), M = 60e3;
    const E = (m, kind, data) => ({ id: kind + m, kind, ts: new Date(T0 + m * M).toISOString(), data: { ticket: 't-1', ...(data || {}) } });
    const base = [E(-9, 'sprint.started'), E(0, 'plan.approved')], B = { name: 'board-spec', heavy: 'board' };
    const at = (evs, m) => buildStamps([...base, ...evs], T0 + m * M).map(s => [s.name, s.state, (s.start - T0) / M, s.end === undefined ? '' : (s.end - T0) / M].join(' '));
    const is = (name, got, want) => ok('t-bdba C20: ' + name, JSON.stringify(got) === JSON.stringify(want), got);
    const s1 = E(5, 'evidence.started', B);
    is('running', at([s1], 20), ['Board spec running 5 ']);
    is('passed', at([s1, E(38, 'evidence.stamped', { ...B, exit: '0' })], 40), ['Board spec done 5 38']);
    is('failed', at([s1, E(38, 'evidence.stamped', { ...B, exit: '2' })], 40), ['Board spec failed 5 38']);
    is('refused', at([s1, E(9, 'evidence.refused', B)], 40), ['Board spec stopped 5 9']);
    is('run again', at([s1, E(9, 'evidence.refused', B), E(12, 'evidence.started', B)], 40), ['Board spec running 12 ']);
    is('a board spec with no end: running to 4 hours', [at([s1], 5 + 239)[0], at([s1], 5 + 241)[0]], ['Board spec running 5 ', 'Board spec stopped 5 ']);
    is('another with no end: 2 hours', [at([E(5, 'evidence.started', { name: 'go' })], 5 + 119)[0], at([E(5, 'evidence.started', { name: 'go' })], 5 + 121)[0]], ['go running 5 ', 'go stopped 5 ']);
    is('two names, oldest first', at([E(6, 'evidence.started', { name: 'test-sh', heavy: 'suite' }), s1, E(8, 'evidence.stamped', { name: 'test-sh', heavy: 'suite', exit: '0' })], 9), ['Board spec running 5 ', 'Full test suite done 6 8']);
    is('one run again goes after the other', at([s1, E(6, 'evidence.started', { name: 'go' }), E(7, 'evidence.refused', B), E(12, 'evidence.started', B)], 13), ['go running 6 ', 'Board spec running 12 ']);
    is('a stamp in the close is not Build\'s', at([E(50, 'close.confirmed'), E(60, 'evidence.started', B)], 61), []);
    is('one that began in Build ends in the close', at([s1, E(20, 'close.confirmed'), E(38, 'evidence.stamped', { ...B, exit: '0' })], 40), ['Board spec done 5 38']);
    is('a newer one in the close leaves Build\'s as it ended', at([s1, E(9, 'evidence.stamped', { ...B, exit: '1' }), E(20, 'close.confirmed'), E(30, 'evidence.started', B)], 40), ['Board spec failed 5 9']);
    is('killed in Build, run again in the close: the close\'s end is not Build\'s', at([s1, E(20, 'close.confirmed'), E(30, 'evidence.started', B), E(38, 'evidence.stamped', { ...B, exit: '0' })], 40), ['Board spec stopped 5 ']);
    is('each event twice, as the rail passes them', (() => { const a = [s1, E(6, 'evidence.started', { name: 'go' }), E(38, 'evidence.stamped', { ...B, exit: '0' }), E(39, 'evidence.stamped', { name: 'go', exit: '0' })]; return at([...a, ...a], 40); })(), ['Board spec done 5 38', 'go done 6 39']);
    is('approved a second time: the runs before it stay', at([s1, E(9, 'evidence.refused', B), E(10, 'plan.approved')], 40), ['Board spec stopped 5 9']);
    is('before the approval, no name, junk', at([E(-2, 'evidence.started', B), E(3, 'evidence.started', {}), null, { kind: 7 }], 5), []);
    is('no approval', buildStamps([E(-9, 'sprint.started'), s1], T0 + 9 * M), []);
    const draw = (evs, m, over) => { const all = [...base, ...evs], n = T0 + m * M; return progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, all, { planWritten: true }), times: stepStartTimes(NODES, all), rows: rowStates(NODES, all), stamps: buildStamps(all, n), now: n, ...over }); };
    const plain = draw([], 20), on = draw([s1], 20), li = h => (/<li class="spc-stamp([^"]*)"[^>]*>/.exec(h) || [])[1];
    ok('t-bdba C20: no run, the card as before', plain === draw([], 20, { stamps: undefined }) && !plain.includes('spc-stamp'));
    ok('t-bdba C20: it sits inside Build, and adds no row', /data-spc-row="build"(?:(?!<li class="spc-(?:row|grp))[^])*class="spc-stamp/.test(on) && JSON.stringify(rows(on)) === JSON.stringify(rows(plain)), li(on));
    ok('t-bdba C20: running pulses and says so', li(on) === ' running pulse' && /title="Board spec: Running · started /.test(on) && on.includes('<span class="spc-note">Running</span>'), li(on));
    ok('t-bdba C20: needs you, or a pending switch, keeps the pulse', li(draw([s1], 20, { tone: 'red' })) === ' running' && li(draw([s1], 20, { pulse: true })) === ' running');
    ok('t-bdba C20: ended, in words', [['0', ' done', 'passed'], ['1', ' failed', 'failed']].every(([exit, c, w]) => { const h = draw([s1, E(9, 'evidence.stamped', { ...B, exit })], 20); return li(h) === c && h.includes(`title="Board spec: ${w} · `); }) && draw([s1, E(9, 'evidence.refused', B)], 20).includes('<span class="spc-note fail">not finished</span>'));
    const time = h => (/class="spc-stamp[^]*?class="spc-t"[^>]*>([^<]*)</.exec(h) || [])[1], clock = m => new Date(T0 + m * M).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
    ok('t-bdba C20: its time is the end once it ended, else the start', time(on) === clock(5) && time(draw([s1, E(9, 'evidence.stamped', { ...B, exit: '0' })], 20)) === clock(9) && time(draw([s1], 5 + 241)) === clock(5), [time(on)]);
    const evil = draw([E(5, 'evidence.started', { name: '"><img src=x onerror=1>' })], 20);
    ok('t-bdba C20: a hostile name is text', !evil.includes('<img') && evil.includes('&lt;img'));
  }

  // t-bdba C21: a closing gate runs from sprint wrapup-start to its wrapup-row
  {
    const T0 = Date.parse('2026-11-19T10:00:00.000Z'), M = 60e3;
    const E = (m, kind, data) => ({ id: kind + m, kind, ts: new Date(T0 + m * M).toISOString(), data: { ticket: 't-1', ...(data || {}) } });
    const base = [E(-9, 'sprint.started'), E(0, 'plan.approved'), E(10, 'close.confirmed')], G = g => ({ gate: g });
    const at = (evs, m) => { const all = [...base, ...evs], n = T0 + m * M, st = sprintProgress(NODES, all, { planWritten: true, now: n }); return { st, html: progressCardHtml(NODES, 'normal', { ...st, times: stepStartTimes(NODES, all), rows: rowStates(NODES, all), now: n }) }; };
    const cls = (h, id) => (new RegExp(`<li class="spc-row([^"]*)" data-spc-row="${id}"`).exec(h) || [])[1], grp = (h, g) => (new RegExp(`<li class="spc-grp([^"]*)" data-spc-grp="${g}"`).exec(h) || [])[1];
    const one = at([E(11, 'wrapup.gate_started', G('doc-audit'))], 12);
    ok('t-bdba C21: started: the current row, running', one.st.cur === 'doc-audit' && one.st.status === 'Running' && one.st.also.length === 0 && cls(one.html, 'doc-audit') === ' cur', [one.st, cls(one.html, 'doc-audit')]);
    const end = at([E(11, 'wrapup.gate_started', G('doc-audit')), E(12, 'wrapup.gate_finished', { gate: 'doc-audit', result: 'ran' })], 13);
    ok('t-bdba C21: its row ends it', end.st.cur === '' && cls(end.html, 'doc-audit') === ' done', [end.st.cur, cls(end.html, 'doc-audit')]);
    const two = [E(11, 'wrapup.gate_started', G('break-it')), E(12, 'gate.started', { role: 'reviewer' })], b = at(two, 13);
    ok('t-bdba C21: two at once: the newest is current, the other reads running', b.st.cur === 'reviewer' && b.st.also.join() === 'break-it' && cls(b.html, 'reviewer') === ' cur' && cls(b.html, 'break-it') === ' runs' && grp(b.html, 'wrapup') === ' grp-cur' && /title="break-it: Running · started /.test(b.html), [b.st, cls(b.html, 'break-it'), grp(b.html, 'wrapup')]);
    const c = at([...two, E(14, 'gate.finished', { role: 'reviewer', verdict: 'NO' })], 15);
    ok('t-bdba C21: the newer ends first: the other is current', c.st.cur === 'break-it' && c.st.also.length === 0, c.st);
    const again = at([E(11, 'wrapup.gate_finished', { gate: 'doc-audit', result: 'ran' }), E(12, 'wrapup.gate_started', G('doc-audit')), E(13, 'wrapup.gate_started', G('security-review'))], 14);
    ok('t-bdba C21: a second run is not done while it runs', cls(again.html, 'doc-audit') === ' runs', cls(again.html, 'doc-audit'));
    ok('t-bdba C21: with no end it stops after 2 hours', at([E(11, 'wrapup.gate_started', G('doc-audit'))], 11 + 119).st.cur === 'doc-audit' && cls(at([E(11, 'wrapup.gate_started', G('doc-audit')), E(12, 'wrapup.gate_started', G('skill-eval'))], 11 + 120.5).html, 'doc-audit') === '');
    ok('t-bdba C21: a gate that is no row, none', at([E(11, 'wrapup.gate_started', G('nope'))], 12).st.also.length === 0);
  }

  // t-1a63 (C11): a fresh session's row, only where the Cockpit tried one. Protects the Sprint progress card.
  {
    const E = (m, kind, data) => ({ kind, ts: new Date(Date.parse('2026-12-23T10:00:00.000Z') + m * 60e3).toISOString(), data: { ticket: 't-1', ...(data || {}) } });
    const F = (m, stage, outcome) => E(m, 'session.fresh', { stage, outcome });
    const draw = evs => progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs, {}), rows: rowStates(NODES, evs), times: stepStartTimes(NODES, evs) });
    const base = [E(0, 'sprint.started'), E(1, 'plan.approved')], ids = h => rows(h).map(r => r.id), cls = (h, id) => (rows(h).find(r => r.id === id) || { cls: null }).cls;
    const both = draw([...base, F(2, 'build', 'started'), E(20, 'close.started'), F(21, 'close', 'not_taken')]), i = ids(both);
    ok('t-1a63: the build row is before Build, the close row after it and before the first gate', i.indexOf('fresh-build') === i.indexOf('build') - 1 && i.indexOf('fresh-close') === i.indexOf('build') + 1 && i.indexOf('fresh-close') < i.indexOf('code-simplifier'), i);
    ok('t-1a63: started is done, not_taken failed', / done\b/.test(cls(both, 'fresh-build')) && /data-spc-row="fresh-close"[^]*?spc-note fail">failed/.test(both), both);
    ok('t-1a63: both read Fresh session', (both.match(/>Fresh session</g) || []).length === 2);
    const t = stepStartTimes(NODES, [...base, F(2, 'build', 'started'), F(21, 'close', 'not_taken'), F(22, 'close', 'skipped')]);
    ok('t-1a63: each row carries its own time, a skip none', t['fresh-build'] === Date.parse('2026-12-23T10:02:00.000Z') && t['fresh-close'] === Date.parse('2026-12-23T10:21:00.000Z'), t);
    const plain = draw(base);
    for (const [name, evs] of [['asked', [F(2, 'build', 'asked')]], ['skipped', [F(2, 'build', 'skipped')]]]) ok(`t-1a63: ${name} draws no row`, draw([...base, ...evs]) === plain);
    ok('t-1a63: an earlier sprint\'s row is not drawn', !ids(draw([...base, F(2, 'build', 'started'), E(30, 'sprint.started')])).includes('fresh-build'));
    ok('t-1a63: the Pipeline preview has none', !progressCardHtml(NODES, 'normal').includes('Fresh session'));
    const st = sprintProgress(NODES, [...base, E(20, 'close.started'), E(21, 'build.switch', { stage: 'close', line: 'clear', outcome: 'not_taken' })], {});
    ok('t-1a63: an unanswered /clear says what to type', st.tone === 'red' && st.status === 'Close switch: Claude Code did not answer /clear; type sprint continue and the ticket id', st);
  }

  // t-b098 (C8): a session rule that fired is the card's status until a later stage event or a fresh-session answer. Protects the card.
  {
    const E = (m, kind, data) => ({ kind, ts: new Date(Date.parse('2026-12-26T10:00:00.000Z') + m * 60e3).toISOString(), data: { ticket: 't-1', ...(data || {}) } });
    const base = [E(0, 'sprint.started'), E(1, 'plan.approved')];
    const ignored = E(2, 'session.stop_ignored', { stage: 'build', command: 'wrapup-start' }), wrong = E(2, 'session.model_mismatch', { stage: 'build', model: 'sonnet', live: 'claude-opus-5-6' });
    const st = evs => sprintProgress(NODES, [...base, ...evs], {});
    ok('t-b098: the ignored stop', st([ignored]).status === 'Agent was told to end its turn and kept going: step refused' && st([ignored]).tone === 'red' && st([ignored]).cur === 'build', st([ignored]));
    for (const e of [ignored, wrong]) {
      const html = progressCardHtml(NODES, 'normal', { ...st([e]), rows: rowStates(NODES, [...base, e]) });
      ok(`t-b098: ${e.kind} is a line on screen, not only the row's tooltip`, html.includes(`<div class="spc-status">${st([e]).status.replace(/"/g, '&quot;')}</div>`), html);
    }
    ok('t-b098: the wrong model', st([wrong]).status === 'Build is running on claude-opus-5-6, not sonnet: type /model sonnet', st([wrong]));
    ok('t-b098: the close names Close', st([E(2, 'session.model_mismatch', { stage: 'close', model: 'sonnet', live: 'x' })]).status.startsWith('Close is running on x'));
    for (const later of [E(3, 'wrapup.gate_started', { gate: 'doc-audit' }), E(3, 'close.started'), E(3, 'session.fresh', { stage: 'build', outcome: 'skipped' }), E(3, 'sprint.started')])
      ok(`t-b098: ${later.kind} replaces it`, !/told to end|is running on/.test(st([ignored, later]).status + st([wrong, later]).status), st([ignored, later]));
    ok('t-b098: an outcome before the rule fired does not hide it', st([E(1.5, 'session.fresh', { stage: 'build', outcome: 'skipped' }), wrong]).status.startsWith('Build is running on'));
    ok('t-b098: a needs-you session keeps the rule\'s words', sprintProgress(NODES, [...base, ignored], { needsYou: true }).status.endsWith('step refused'));
    ok('t-b098: the ask itself does not', st([wrong, E(3, 'session.fresh', { stage: 'build', outcome: 'asked' })]).status.startsWith('Build is running on'));
  }

  // t-3476 (C9): a refused spec check (tier_off) changes nothing. Protects the card on a normal ticket that asked for a spec check.
  {
    const written = events([['sprint.started']]);
    const refused = events([['sprint.started'], ['gate.rejected', { role: 'speccheck', reason: 'tier_off', check: 'tier' }]]);
    const opts = { planWritten: true, planTier: 'normal' };
    ok('t-3476: the card state is the one without the refusal', JSON.stringify(sprintProgress(NODES, refused, opts)) === JSON.stringify(sprintProgress(NODES, written, opts)), sprintProgress(NODES, refused, opts));
    ok('t-3476: it still waits on the plan approval', sprintProgress(NODES, refused, opts).status.startsWith('Waiting on you'), sprintProgress(NODES, refused, opts));
    ok('t-3476: the sidebar stage is the one without it', JSON.stringify(sprintStage(refused, opts)) === JSON.stringify(sprintStage(written, opts)), sprintStage(refused, opts));
  }

  if (fails) { console.log(`sprint-progress-card: ${fails} failure(s)`); process.exit(1); }
  console.log('sprint-progress-card: ok');
}).catch(e => { console.error('sprint-progress-card: could not load the module:', e.message); process.exit(1); });
