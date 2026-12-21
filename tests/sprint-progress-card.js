#!/usr/bin/env node
// sprint-progress-card (t-5ef8) — protects the Cockpit rail's Sprint progress card: the fold (sprintProgress) and the live render
// (progressCardHtml with `live`) of tools/sprint-check-app/static/sprint-progress-card.js, the REAL module the board and the shell load.
// Every row of acceptance.md's state table goes through both: the current node, the tone, the status words and the done rows. The rail
// itself (what it fetches, when, and that a switched tab keeps its card) is the board spec's "Sprint progress card in the rail" group.
const path = require('path');
const { pathToFileURL } = require('url');

const CARD = path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'sprint-progress-card.js');
import(pathToFileURL(CARD).href).then(({ waitingOn, WAIT_LABEL, familyVersions, closeParent, lightFromEvents, sprintProgress, progressCardHtml, ticketMode, MODES, stepStartTimes, firstClosing, rowStates, topModel, ROW_END, INLINE_GATES, reportFacts, wrapupRows, shortModel, when, fullWhen, groupRows, setupLine }) => {
  let fails = 0;
  function ok(name, cond, detail) {
    if (cond) console.log('  ok   ' + name);
    else { fails++; console.log('  FAIL ' + name + (detail != null ? '  => ' + JSON.stringify(detail) : '')); }
  }
  // pipeline nodes as GET /api/v1/pipeline serves them (shared with the board spec's rail stubs)
  const NODES = require('./fixtures/sprint-progress-nodes.json');
  const IDS = NODES.filter(n => n.only !== 'manual').map(n => n.id);   // a Normal ticket's rows: a Manual-only node (your-test) is not drawn
  const DRAWN = IDS.flatMap(id => (id === 'build' ? [id, 'confirm-close'] : [id]));   // t-fdab: the card draws Confirm close first under Close
  const events = list => list.map(([kind, data], i) => ({ kind, ts: `2026-11-19T10:00:0${i}.000Z`, data: { ticket: 't-1', ...(data || {}) } }));
  const rows = html => [...html.matchAll(/<li class="spc-row([^"]*)" data-spc-row="([^"]+)"/g)].map(m => ({ cls: m[1], id: m[2] }));
  // t-985c: the status is the current row's title ("<Step>: <status>…") or, with no current row, the head line
  const statusOf = html => { const t = /class="spc-row[^"]* cur"[^>]*title="([^"]*)"/.exec(html); if (t) return t[1]; return (/<div class="spc-status"[^>]*>([^<]*)</.exec(html) || [])[1] || ''; };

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
    ['evaluator passed', [['gate.finished', { role: 'evaluator', verdict: 'pass' }]], {}, 'close', 'blue', ['Ready to close']],
    ['close confirmed (t-37c7: the yes keeps Build)', [['plan.approved'], ['close.confirmed']], {}, 'build', 'blue', ['Close confirmed']],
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
    ok(`${name}: no status line under a row, no box, no event strip`, !/<span class="spc-status">/.test(html) && !html.includes('spc-evs'), null);
    ok(`${name}: the current row's title is also its aria-label`, !cur || /class="spc-row[^"]* cur"[^>]*title="([^"]*)" aria-label="\1"/.test(html), null);
  }

  // t-15e9: a pending switch that needs the person stops pulsing; the pulse marker rides the status element
  {
    const pend = events([['plan.approved'], ['build.switch', { stage: 'build', line: 'switch', outcome: 'pending', model: 'sonnet' }]]);
    ok('pending + needs you: red, no pulse', sprintProgress(NODES, pend, { needsYou: true }).pulse === false && sprintProgress(NODES, pend, { needsYou: true }).tone === 'red');
    const html = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, pend), rows: rowStates(NODES, pend) });
    ok('the pulse sits on the status line, whose text names the model', /<div class="spc-status" data-pulse="1">Switching to Sonnet for Build\u2026<\/div>/.test(html), html.slice(0, 300));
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
      ok(`${k} newest: Closing, and no kind in the card`, w.status === 'Closing' && !html.includes(k), [w, html.slice(0, 120)]);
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
    ok('t-37c7: the yes, then a premature complete: Build current, red', conf.cur === 'build' && conf.tone === 'red' && conf.status === 'Close refused: missed: pre-gate', conf);
    const late = sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['gate.rejected', { role: 'sprint', reason: 'integrity' }]]));
    ok('t-37c7: a role=sprint refusal after the close began stays on no row (t-985c)', late.cur === '' && late.status === 'Close refused: integrity', late);
    const began = sprintProgress(NODES, events([['plan.approved'], ['close.confirmed'], ['close.started']]));
    ok('t-37c7: close.started after the yes: the first closing row is current', began.cur === firstClosing(NODES, 'normal') && began.status === 'Closing', began);
    const mid = sprintProgress(NODES, events([['plan.approved'], ['close.started'], ['close.confirmed']]));
    ok('t-37c7: the yes during the close keeps the closing row', mid.cur === firstClosing(NODES, 'normal') && mid.status === 'Close confirmed', mid);
    const evp = sprintProgress(NODES, events([['gate.started', { role: 'evaluator' }], ['gate.finished', { role: 'evaluator', verdict: 'pass' }], ['close.confirmed']]));
    ok('t-37c7: the yes after an evaluator pass keeps Close current', evp.cur === 'close' && evp.status === 'Close confirmed', evp);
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
      && !/ done\b/.test(li(h, 'doc-audit').slice(0, 60)) && li(h, 'doc-audit').includes('<span class="spc-note skip">skipped</span>')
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
    const ts = (data) => rowStates(NODES, evts([['evidence.stamped', data]]))['test-stamp'].state;
    ok('test-stamp: done on a test-sh stamp with exit 0, failed on exit 1, nothing on another log', ts({ name: 'test-sh', exit: '0' }) === 'done' && ts({ name: 'test-sh', exit: '1' }) === 'failed' && ts({ name: 'pre-gate', exit: '0' }) === '');
    // t-749b: the fast-evidence row ends on the fast log or a full suite (which serves it); test-stamp never on the fast log
    const fe = (data) => rowStates(NODES, evts([['evidence.stamped', data]]))['fast-evidence'].state;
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
      const real = out.trim().split('\n').map(l => l.split('\t')).map(f => ({ id: f[1], kind: f[2], order: Number(f[0]), on: f[3] === 'on', skip_on: dash(f[9]), only: dash(f[10]), group: dash(f[5]) }));
      ok('the node fixture equals canon\'s pipeline as tools/pipeline.sh resolves it', JSON.stringify(real) === JSON.stringify(NODES), real.map(n => n.id));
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
    ok('Wrapup gates before the Reviewer, Close gates from it to Close', shape(NODES) === 'start plan spec-check approve-plan build your-test wrapup[code-simplifier,code-reviewer,doc-audit,skill-eval,break-it] close[reviewer,security-review,mutation-test,fast-evidence,eval,test-stamp] close', shape(NODES));
    const swapped = NODES.slice(); const i = swapped.findIndex(n => n.id === 'code-simplifier'), j = swapped.findIndex(n => n.id === 'doc-audit');
    [swapped[i], swapped[j]] = [swapped[j], swapped[i]];
    ok('a project\'s wrapup order moves the children', shape(swapped).includes('wrapup[doc-audit,code-reviewer,code-simplifier,skill-eval,break-it]'), shape(swapped));
    ok('no Build or Close: flat', shape(NODES.filter(n => n.id !== 'close')) === NODES.filter(n => n.id !== 'close').map(n => n.id).join(' '));
    ok('no Reviewer node: every gate is a Wrapup gate', shape(NODES.filter(n => n.id !== 'reviewer')).includes('wrapup[code-simplifier,code-reviewer,doc-audit,skill-eval,break-it,security-review,mutation-test,fast-evidence,eval,test-stamp] close'), shape(NODES.filter(n => n.id !== 'reviewer')));
    const pl = progressCardHtml(NODES, 'normal');
    ok('the parents are named Wrapup gates and Close gates', /data-spc-grp="wrapup"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Wrapup gates<\/span>/.test(pl) && /data-spc-grp="close"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Close gates<\/span>/.test(pl));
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
    const draw = (evs, extra = {}) => { const rows = rowStates(NODES, evs, extra.art || {}); return progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs), rows, times: stepStartTimes(NODES, evs), now: T(59), ...extra }); };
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
    // Close gates' end: the latest of its children's end events, whichever kind ends it (a gate's finish, the test-sh stamp)
    const hm = m => new Date(T(m)).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
    const closeDone = last => [...rev, ev('gate.finished', 31, { role: 'reviewer', verdict: 'YES' }), ev('wrapup.gate_finished', 33, { gate: 'security-review', result: 'ran' }),
      ev('wrapup.gate_finished', 34, { gate: 'mutation-test', result: 'skipped' }), ev('gate.started', 40, { role: 'evaluator' }),
      ev('evidence.stamped', last === 'stamp' ? 55 : 38, { name: 'test-sh', exit: '0' }), ev('evidence.stamped', 57, { name: 'board-spec', exit: '0' }),
      ev('gate.finished', last === 'stamp' ? 45 : 50, { role: 'evaluator', verdict: 'pass' })];
    [g, cls] = grp(draw(closeDone('eval')), 'close');
    ok('Close gates all through: ends at the evaluator\'s finish', / grp-done/.test(cls) && g.includes(`–${hm(50)}</span>`), g);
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
    ok('the line is first, escaped, with where each is set', /^<div class="spc-live"[^>]*><div class="spc-setup" title="Model tiers preset \(Admin › Model tiers\) · pipeline \(Factory › Pipeline\)">Economy · canon&#39;s &lt;b&gt;<\/div><div class="spc-status">/.test(h), h.slice(0, 260));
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
    const draw = evs => progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, evs), rows: rowStates(NODES, evs) });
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
    ok('...and its Close gates group is current, not failed', / grp-cur\b/.test(g2) && !/ grp-fail\b/.test(g2), g2);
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
    ok('Build not done on close.confirmed alone', st([['plan.approved'], ['close.confirmed', { check: 'full' }]]) !== 'done');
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
    c = card([['sprint.started'], ['gate.started', { role: 'speccheck' }]], { ...HR, reports: { speccheck: { verdict: 'ready' } } });
    ok('t-fdab C2: a report verdict (Copilot relay) ends the spec check too', c.st.cur === 'approve-plan' && c.st.tone === 'red', c.st);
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
    ok('t-fdab C8, t-7163: the Closing parent holds Confirm close, Wrapup gates, Close gates, Close in that order',
      /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span><ol class="spc-rail spc-kids"><li class="spc-row[^"]*" data-spc-row="confirm-close"[^]*?data-spc-grp="wrapup"[^]*?data-spc-grp="close"[^]*?data-spc-row="close"[^]*<\/ol><\/li><\/ol><\/div>$/.test(c.html), c.html.slice(-600));
    ok('t-fdab C8: Confirm close carries the You tag', /data-spc-row="confirm-close"[^>]*><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Confirm close<\/span><span class="spc-k you">You<\/span>/.test(c.html), null);
    c = card([...ASK, ['close.confirmed', { check: 'full' }]], {});
    ok('t-fdab C8: after the yes Confirm close is done and Build stays current (t-37c7)', / done\b/.test(c.cls('confirm-close')) && c.st.cur === 'build' && c.st.waiting === '', [c.cls('confirm-close'), c.st]);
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
    ok('t-fdab C9: closeParent wraps a Close gates group with no Wrapup group', onlyClose.length === 2 && onlyClose[1].group === 'closeall' && onlyClose[1].kids.map(k => k.id || k.group).join() === 'confirm-close,close,close', onlyClose);
    ok('t-fdab C9: a list whose Close row comes before its groups is left alone', closeParent([{ id: 'close' }, { group: 'wrapup', kids: [] }]).length === 2);
    const live = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, events(ASK), {}), rows: rowStates(NODES, events(ASK)), times: stepStartTimes(NODES, events(ASK)) });
    ok('t-fdab C9: the Closing parent carries no count or time of its own (its groups do)', /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span><ol/.test(live) && /data-spc-grp="wrapup"[^>]*>[^]*?spc-count/.test(live), live.slice(live.indexOf('closeall') - 40, live.indexOf('closeall') + 200));
    // break-it: event text is data: prototype names, dates and nested data never throw or become a version
    ok('t-fdab C12: a prototype name in event text is no family and never throws', JSON.stringify(familyVersions(events([['x', { model: 'claude-constructor-5', reason: 'see claude-__proto__-1' }]]))) === '{"constructor":"5"}');
    ok('t-fdab C12: an alias that is a prototype name gets no version', shortModel('constructor', {}) === 'Constructor' && shortModel('opus', Object.create({ opus: '9' })) === 'Opus');
    ok('t-fdab C12: a date is never a version', JSON.stringify(familyVersions(events([['x', { model: 'claude-opus-20250514' }], ['y', { model: 'claude-sonnet-4-20250514' }]]))) === '{"sonnet":"4"}');
    let deep = []; for (let i = 0; i < 100000; i++) deep = [deep];
    ok('t-fdab C12: nested event data is not read (no stack overflow)', JSON.stringify(familyVersions([{ kind: 'x', data: { x: deep, m: 'claude-opus-5-5' } }])) === '{"opus":"5.5"}');
    ok('t-fdab C5: the wait wording has one copy', WAIT_LABEL['approve-plan'] === 'approve the plan' && WAIT_LABEL['confirm-close'] === 'confirm the close');
    // C9: the Pipeline preview draws the same Closing parent; groupRows (Admin's check list) keeps its two groups
    const pv = progressCardHtml(NODES, 'normal');
    ok('t-fdab C9: the preview draws the Closing parent with Confirm close, Wrapup gates, Close gates', /data-spc-grp="closeall"[^]*?data-spc-row="confirm-close"[^]*?data-spc-grp="wrapup"[^]*?data-spc-grp="close"/.test(pv), null);
    ok('t-7163: the preview\'s parent reads Closing and its last row, the Close step, still reads Close', /data-spc-grp="closeall"><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Closing<\/span>/.test(pv) && /data-spc-row="close"[^>]*><span class="spc-dot" aria-hidden="true"><\/span><span class="spc-n">Close<\/span>/.test(pv), pv.slice(pv.indexOf('closeall') - 40, pv.indexOf('closeall') + 160));
    ok('t-fdab C9: groupRows is unchanged (no closeall for Admin)', !groupRows(NODES.filter(n => n.only !== 'manual')).some(x => x.group === 'closeall'));
    ok('t-fdab: closeParent leaves a list with no Close row alone', JSON.stringify(closeParent([{ id: 'start' }])) === JSON.stringify([{ id: 'start' }]));
    // C12: an alias takes the one version the ticket's events name for its family, else the family alone
    const one = familyVersions(events([['step.cost', { models: 'claude-opus-5-5:50' }], ['gate.finished', { role: 'evaluator', model: 'opus' }]]));
    const two = familyVersions(events([['step.cost', { models: 'claude-opus-5-5:50,claude-opus-4-1:2' }]]));
    ok('t-fdab C12: opus with claude-opus-5-5 in the events reads Opus 5.5', shortModel('opus', one) === 'Opus 5.5', shortModel('opus', one));
    ok('t-fdab C12: opus with two Opus versions reads Opus', shortModel('opus', two) === 'Opus', shortModel('opus', two));
    ok('t-fdab C12: opus with none reads Opus; full ids keep their version', shortModel('opus', {}) === 'Opus' && shortModel('claude-sonnet-5-5', two) === 'Sonnet 5.5' && shortModel('sonnet', familyVersions(events([['x', { model: 'claude-sonnet-5-5' }]]))) === 'Sonnet 5.5');
    const ev12 = events([['sprint.started'], ['plan.approved'], ['step.cost', { step: 'plan', models: 'claude-opus-5-5:9' }], ['gate.finished', { role: 'evaluator', verdict: 'pass', model: 'opus' }]]);
    const h12 = progressCardHtml(NODES, 'normal', { ...sprintProgress(NODES, ev12, {}), rows: rowStates(NODES, ev12), versions: familyVersions(ev12) });
    ok('t-fdab C12: the Evaluator row (alias) and the Plan row (full id) both read Opus 5.5', /data-spc-row="eval"[^]*?<span class="spc-sub" title="opus">Opus 5\.5<\/span>/.test(h12) && /data-spc-row="plan"[^]*?<span class="spc-sub"[^>]*>Opus 5\.5<\/span>/.test(h12), null);
    const sw = sprintProgress(NODES, events([['plan.approved'], ['build.switch', { stage: 'close', outcome: 'pending', model: 'opus' }]]), { versions: one });
    ok('t-fdab C12: the Switching status names the version too', sw.status.includes('Switching to Opus 5.5'), sw.status);
  }

  if (fails) { console.log(`sprint-progress-card: ${fails} failure(s)`); process.exit(1); }
  console.log('sprint-progress-card: ok');
}).catch(e => { console.error('sprint-progress-card: could not load the module:', e.message); process.exit(1); });
