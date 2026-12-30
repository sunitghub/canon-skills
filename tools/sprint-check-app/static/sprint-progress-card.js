// t-2755: the Sprint progress card, drawn from the resolved pipeline's nodes for one kind of ticket. One pure function, so the Pipeline tab's
// "Preview a ticket" and a ticket's live card in the Cockpit rail (t-5ef8) draw the same list and cannot drift. Display only: it builds a
// string from the nodes it is given, escapes every value, and sends nothing.
import { esc } from './html-escape.js';

const LABEL = { start: 'Start', plan: 'Plan', 'spec-check': 'Spec check', 'approve-plan': 'Approve plan', build: 'Build', 'confirm-close': 'Confirm close', 'your-test': 'Your test', reviewer: 'Reviewer', eval: 'Evaluator', close: 'Move to Done', 'board-spec': 'Board spec', 'fresh-build': 'Fresh session', 'fresh-close': 'Fresh session' };
export const TAG = { step: 'Step', gate: 'Gate', agent: 'Agent', you: 'You' };
export const MODES = [['normal', 'Normal'], ['manual', 'Manual']];   // t-f38f: Lite and its Manual + Lite, and the cheap-path preview, are gone
export const label = id => LABEL[id] || id;
const CLOSING = 'Closing';   // t-9cc4: the close's name, on its parent row and as a stage
// t-7a51: a light-check ticket's mode carries '+light' (sprint confirm-close marks a two-way change `light: true`); the preview tabs never do
const isLight = m => String(m).endsWith('+light');
const base = m => String(m).replace(/\+light$/, '');
const isManual = m => base(m) === 'manual';

// the options of a ticket of this kind that skip the node: '', 'Manual', 'light check' or a ' + ' join (the node's skip_on, from pipeline.yaml)
export function skippedBy(n, mode) {
  const on = (n.skip_on || '').split(',');
  return [isManual(mode) && on.includes('manual') ? 'Manual' : '', isLight(mode) && on.includes('light') ? 'light check' : ''].filter(Boolean).join(' + ');
}

// each row: what the ticket of this kind does at the node. A node only Manual tickets have is left out of the others.
function note(n, mode) {
  if (n.tier_gated && n.on === false) return ['hr', 'high-risk only'];   // t-1a01: no plan Tier (the preview, or none written yet): no claim of a skip or a run
  // t-d282: an Off or Skipped row's note is one word; its reason is the tooltip (the third value), also its accessible name
  if (n.on === false) return ['off', 'Off', n.off_why || (n.off_by ? `Off in the ${n.off_by} tier` : 'Off in this project')];   // t-84b1: the Pipeline preview names the tier that turned it off
  const sb = skippedBy(n, mode);
  if (sb) return ['skip', 'Skipped', 'Skipped by ' + sb.replace('light check', 'the light check').replace(' + ', ' and ')];
  if (n.id === 'your-test') return ['wait', 'waiting for your test'];
  if (n.id === 'eval' && isManual(mode)) return ['ro', 'read-only audit'];
  return ['', ''];
}

// t-323f: the newest close.confirmed decides light (check=light) or not (check=full, or none: the light check off), as sprint complete
// reads it; with no confirmation, the ticket's flag stands. The rail's ticket object can be older than the close (the VM card showed Reviewer as run): its events are live.
export function lightFromEvents(mode, events) {
  const confirmed = (Array.isArray(events) ? events : []).filter(e => e && e.kind === 'close.confirmed');
  if (!confirmed.length) return mode;
  const newest = confirmed.reduce((a, b) => (tsOf(b) >= tsOf(a) ? b : a));
  // a confirmation with no check (the light check off) clears light too: confirm-close sets the ticket's light false then (reviewer)
  return (newest.data || {}).check === 'light' ? (isLight(mode) ? mode : `${mode}+light`) : base(mode);
}

// t-5ef8: a ticket's mode from its manual flag (and the light check's), the same values the preview tabs use.
export function ticketMode(t) {
  const manual = String(t && t.manual) === 'true', light = String(t && t.light) === 'true';
  return (manual ? 'manual' : 'normal') + (light ? '+light' : '');
}

const ROLE_NODE = { speccheck: 'spec-check', reviewer: 'reviewer', evaluator: 'eval', evaluator2: 'eval' };
const tsOf = e => { const n = Date.parse(e && e.ts); return Number.isFinite(n) ? n : -Infinity; };
const attemptOf = d => (d && d.attempt ? ` · attempt ${d.attempt}` : '');
const SWITCH_FAIL = { // t-985c: a Build switch that did not start the build (t-d2ab's build.switch outcomes)
  not_taken: d => d.line === 'clear' ? 'Build switch: Claude Code did not answer /clear; type sprint continue and the ticket id'   // t-1a63
    : `Build switch: the continue line was not taken (${d.attempts || '?'} tries); type continue`,
  not_at_rest: d => `Build switch: the session was not ready (${d.reason || 'unknown'})`,
  write_error: () => 'Build switch: could not type into the session',
};

// t-59b7: the newest thing this ticket recorded for a node: 'ran' (a start, a finish, a report or a `ran` row), 'skipped' or ''.
// This run's events first; with none, the Wrapup Gates table and the gate reports, whatever run wrote them.
function recordOf(id, run, { reports = {}, wrapup = {} }) {
  for (let i = run.length - 1; i >= 0; i--) {
    const e = run[i], d = e.data || {};
    if (/^gate\.(started|finished)$/.test(e.kind) && ROLE_NODE[String(d.role || '')] === id) return 'ran';
    if (e.kind.startsWith('wrapup.gate_') && String(d.gate || '') === id) return e.kind === 'wrapup.gate_started' || d.result === 'ran' ? 'ran' : 'skipped';   // `removed` never ran
  }
  const role = { 'spec-check': 'speccheck', reviewer: 'reviewer' }[id];
  return wrapup[id] || (role && (reports[role] || {}).verdict ? 'ran' : '');
}

// t-59b7: the nodes as THIS ticket meets them, for the live card only: a node is Off when the ticket will not run it and has not. A
// tier-gated node (served on: false) runs on a high-risk plan Tier, is Off on any other, and says "high-risk only" while there is no Tier
// (with no Tier, a Manual or light-check skip wins: that the ticket will not run it is already known).
export function ticketNodes(nodes, events, artifacts = {}, { planTier = '', mode = 'normal' } = {}) {
  const run = sinceStart(sortedEvents(events));
  return (nodes || []).map(n => {
    if (n.on !== false) return n;
    if ((INLINE_GATES.includes(n.id) || n.id === 'spec-check' || n.id === 'reviewer') && recordOf(n.id, run, artifacts) === 'ran') return { ...n, on: true };
    if (!n.tier_gated) return n;
    if (!planTier) return skippedBy(n, mode) ? { ...n, on: true } : n;
    return planTier === 'high-risk' ? { ...n, on: true } : { ...n, tier_gated: false, off_why: 'High-risk sprints only' };
  });
}

// t-985c: the first step of the close that runs for a ticket of this kind: the first node after Build that is not Your test and not
// skipped or off (the light check skips the inline wrapup gates, so its first is security-review).
export function firstClosing(nodes, mode) {
  const ns = nodes || [], b = ns.findIndex(n => n.id === 'build');
  const n = ns.slice(b + 1).find(x => x.id !== 'your-test' && x.on !== false && !skippedBy(x, mode));
  return n ? n.id : '';
}

// t-37c7: the close began: close.started, a wrapup gate, or a reviewer/evaluator gate event (one owner for the fold and the rows).
// t-323f: or the session switched to the Close model (build.switch stage close): on the VM it came before close.started, and Build sat
// neither current nor done in between.
function closeBeganIn(evs) {
  return evs.some(e => e.kind === 'close.started' || e.kind.startsWith('wrapup.') || (e.kind === 'build.switch' && String((e.data || {}).stage || '') === 'close')
    || (e.kind.startsWith('gate.') && ['reviewer', 'evaluator', 'evaluator2'].includes(String((e.data || {}).role || ''))));
}

// t-fdab: the steps a sprint waits on the person at, and the one copy of their wording (the card's status, the sidebar's tooltip)
export const WAIT_LABEL = { 'approve-plan': 'approve the plan', 'confirm-close': 'confirm the close' };
// t-3476: a spec check refused because the tier or the project has it off is no status: the card reads as if it never happened
const tierOff = e => e.kind === 'gate.rejected' && (e.data || {}).reason === 'tier_off';
const sortedEvents = events => (Array.isArray(events) ? events : []).filter(e => e && typeof e.kind === 'string' && !tierOff(e)).sort((a, b) => tsOf(a) - tsOf(b));
// the events of the newest sprint run: from its newest sprint.started on (all of them when none is in the list)
function sinceStart(evs) {
  for (let i = evs.length - 1; i >= 0; i--) if (evs[i].kind === 'sprint.started') return evs.slice(i);
  return evs;
}
// the kind of the run's newest spec check event ('' for none). t-88d6: only gate.finished is its end, never the verdict in spec-review.md: the
// agent writes that file and keeps running (a Copilot relay logs gate.finished too, t-e371). Started again after a finish, it runs again.
const specStateIn = run => (run.filter(e => /^gate\.(started|finished)$/.test(e.kind) && String((e.data || {}).role || '') === 'speccheck').pop() || {}).kind || '';
// t-fdab: the spec check comes next: the board says sprint approve needs it (spec_check on, walk.Active) and it has not finished since the newest start
// (t-88d6: or it is running, needed or not)
const specPendingIn = (run, specRuns) => { const s = specStateIn(run); return s === 'gate.started' || (!!specRuns && !s); };
// t-fdab: the ONE rule for "the sprint waits on you" (the card's red row and the desktop sidebar's Needs you): 'approve-plan' once the plan
// is written (plan.md's Approach, or a Sign-off Tier the board serves) and no spec check is pending, until plan.approved; 'confirm-close'
// from the newest close.asked (sprint ask-close) until a yes (close.confirmed), a no (close.declined) or the close beginning; else ''.
// Pure: events are the ticket's (any order, repeats allowed); planTier and specRuns are the ticket's plan_tier and spec_check == 'on'.
export function waitingOn(events, { planWritten = false, planTier = '', specRuns = false } = {}) {
  const run = sinceStart(sortedEvents(events));
  if (!run.length || run.some(e => e.kind === 'sprint.completed')) return '';
  // a spec check, running or finished, means the plan was written (the check reads it)
  if (!run.some(e => e.kind === 'plan.approved')) return (planWritten || planTier || specStateIn(run)) && !specPendingIn(run, specRuns) ? 'approve-plan' : '';
  let a = -1;
  for (let i = run.length - 1; i >= 0 && a < 0; i--) if (run[i].kind === 'close.asked') a = i;
  if (a < 0) return '';
  const after = run.slice(a + 1);
  return after.some(e => e.kind === 'close.confirmed' || e.kind === 'close.declined') || closeBeganIn(after) ? '' : 'confirm-close';
}

// t-9cc4: a start with no end after this long (killed, a slept machine) is not running; a full board spec can take about 2 hours at worst
const START_MAX_MS = 2 * 3600e3, BOARD_MAX_MS = 4 * 3600e3;
// a start dated ahead of the clock (the clock was set back since) is not running either: no end would ever sort after it
const isLive = (e, now, max = START_MAX_MS) => now - tsOf(e) < max && tsOf(e) - now < 60e3;
// t-9cc4: when the run's close began: the person's yes, or the close's first own event; null before it, or once a no came after both
const closeStep = e => e.kind === 'close.confirmed' || closeBeganIn([e]);
function closingFrom(run) {
  const from = run.findIndex(closeStep), no = run.map(e => e.kind).lastIndexOf('close.declined');
  return from < 0 || (no >= 0 && !run.slice(no).some(closeStep)) ? null : tsOf(run[from]);
}
// t-9cc4: the row an evidence.* event belongs to in a close: a full board spec (heavy, from its command) the card's own row; the full suite
// Test stamp once the Evaluator passed, fast evidence before (sprint fast-evidence may run the full suite); '' for any other stamp
function stampRow(e, run) {
  const d = e.data || {}, name = String(d.name || '');
  if (d.heavy === 'board') return BOARD_ROW.id;
  if (name === 'test-sh-fast') return 'fast-evidence';
  if (name !== 'test-sh') return '';
  const ev = run.filter(x => ['gate.started', 'gate.finished'].includes(x.kind) && (x.data || {}).role === 'evaluator' && tsOf(x) <= tsOf(e)).pop();
  return ev && ev.kind === 'gate.finished' && ev.data.verdict === 'pass' ? 'test-stamp' : 'fast-evidence';
}
// t-9cc4: the close's steps that started and have not ended, oldest first: { e, row }. Ends: a gate's own finish or refusal, a stamp's
// evidence.stamped or .refused of its name, and for sprint complete its completion or any refusal.
function openStarts(run, now) {
  const from = closingFrom(run), out = [];
  if (from === null) return out;
  run.forEach((e, i) => {
    const d = e.data || {}, later = ok => run.slice(i + 1).some(ok), same = k => x => String((x.data || {})[k] || '') === String(d[k] || '');
    let row = '', ended = false, max = START_MAX_MS;
    if (e.kind === 'gate.started' && d.role !== 'speccheck') {
      row = ROLE_NODE[d.role] || '';
      ended = later(x => ['gate.started', 'gate.finished', 'gate.rejected'].includes(x.kind) && (same('role')(x) || (x.kind === 'gate.rejected' && (x.data || {}).role === 'sprint')));
    } else if (e.kind === 'evidence.started') {
      row = stampRow(e, run);
      if (d.heavy === 'board') max = BOARD_MAX_MS;
      ended = later(x => x.kind.startsWith('evidence.') && same('name')(x));
    } else if (e.kind === 'wrapup.gate_started') {   // t-bdba: sprint wrapup-start; sprint wrapup-row ends it
      row = INLINE_GATES.includes(d.gate) ? d.gate : '';
      ended = later(x => ['wrapup.gate_started', 'wrapup.gate_finished'].includes(x.kind) && same('gate')(x));
    } else if (e.kind === 'complete.started') {
      row = 'close';
      ended = later(x => ['complete.started', 'complete.refused', 'gate.rejected', 'sprint.completed'].includes(x.kind));
    }
    if (row && !ended && tsOf(e) >= from && isLive(e, now, max)) out.push({ e, row });
  });
  return out;
}

// t-bdba: the one name for where an open sprint stands, in the card's own words: Plan, Spec check, Approve plan, Build, Confirm close or Closing;
// '' when no sprint is open. The desktop sidebar shows it between turns: it reads the ticket's events only, never the session's activity.
// Same inputs as waitingOn. Pure.
export function sprintStage(events, { planWritten = false, planTier = '', specRuns = false } = {}) {
  const run = sinceStart(sortedEvents(events));
  if (!run.some(e => e.kind === 'sprint.started') || run.some(e => e.kind === 'sprint.completed')) return '';
  const waiting = waitingOn(run, { planWritten, planTier, specRuns });
  if (waiting) return label(waiting);
  if (closingFrom(run) !== null) return CLOSING;
  // t-beed: a switch back to Plan (a refused --quick start) reopens the plan
  const step = run.filter(e => e.kind === 'plan.approved' || (e.kind === 'build.switch' && String((e.data || {}).stage || '') === 'plan')).pop();
  if (step && step.kind === 'plan.approved') return label('build');
  return label((planWritten || planTier || specStateIn(run)) && specPendingIn(run, specRuns) ? 'spec-check' : 'plan');
}

// the row an event puts the card on ('' for none); fold() reads it for the newest event and for the last row reached. plan: the plan stretch's
// row once the plan is done (t-fdab: Spec check while it is pending, else Approve plan), 'plan' before.
function rowOf(e, ids, mode, nodes, plan) {
  const d = (e && e.data) || {}, role = String(d.role || '');
  switch (e && e.kind) {
    case 'sprint.started': return plan;
    case 'plan.approved': return 'build';
    case 'build.switch':
      if (d.stage === 'close') return '';   // t-3e06: the Close switch keeps the close's own rows
      if (d.stage === 'plan') return plan;   // t-beed: a switch back to Plan (a refused --quick start)
      return 'build';
    case 'close.started': return firstClosing(nodes, mode);
    case 'gate.started': case 'gate.rejected': return ROLE_NODE[role] || '';
    case 'gate.finished':
      if (role === 'speccheck') return 'approve-plan';
      if (role === 'reviewer') return ids[ids.indexOf('reviewer') + 1] || '';
      return d.verdict === 'pass' ? '' : ROLE_NODE[role] || '';   // t-9cc4: Move to Done waits for sprint complete
    case 'close.confirmed': return '';   // t-37c7: the yes (sprint confirm-close, before the close) moves no row
    case 'close.asked': return 'confirm-close';   // t-fdab: sprint ask-close
    case 'close.declined': return 'build';   // t-fdab: the person said no: the build goes on
    case 'wrapup.gate_started': return ids.includes(String(d.gate || '')) ? String(d.gate) : '';
    default: return '';
  }
}

// t-e371: the kinds that carry a status of their own; the card never shows an event's kind (a stray `wrapup.gate_finished` line above Start)
const STATUS_KINDS = new Set(['sprint.started', 'plan.approved', 'build.switch', 'close.started', 'gate.started', 'gate.rejected', 'manual_qa.recorded',
  'gate.finished', 'close.confirmed', 'close.asked', 'close.declined', 'sprint.completed', 'wrapup.gate_started', 'wrapup.gate_finished',
  'session.stop_ignored', 'session.model_mismatch']);

// t-b098: a session rule that fired is said until a later stage event, a fresh-session outcome included (which carries no status of its own)
const RULE_STATUS = {
  'session.stop_ignored': () => 'Agent was told to end its turn and kept going: step refused',
  'session.model_mismatch': d => `${d.stage === 'close' ? 'Close' : 'Build'} is running on ${d.live || 'another model'}, not ${d.model || 'the picked one'}: type /model ${d.model || ''}`.trim(),
};
const unanswered = events => {
  const answered = (Array.isArray(events) ? events : []).filter(e => e && e.kind === 'session.fresh' && (e.data || {}).outcome !== 'asked').map(tsOf);
  return e => !Object.hasOwn(RULE_STATUS, e.kind) || !answered.some(at => at > tsOf(e));
};

// t-5ef8: the live card's state, folded from GET /api/v1/sprint/<ticket>'s events (the latest of each lifecycle kind). The newest event
// decides the current node; planWritten (plan.md's Approach has content: nothing emits plan.written yet), the ticket's planTier and specRuns
// (t-fdab, served by the board) and needsYou (the session waits on the person) refine it; waitingOn
// decides every "Waiting on you". Returns { cur: node id or '', reached: the last row reached when cur is '', tone: idle|blue|amber|red|green,
// status, closed, pulse (t-15e9: true only while a stage switch is pending), waiting (waitingOn's step), closing (t-9cc4: from the yes until
// Done: the Closing parent is active), closePulse (its dot pulses: the session works, passed in as working, and no row is current) }.
// During the close the newest start with no end is the current row (openStarts, against now). Pure: no fetch, no DOM.
export function sprintProgress(nodes, events, { planWritten = false, needsYou = false, mode = 'normal', planTier = '', specRuns = false, working = false, now = Date.now() } = {}) {
  const ids = (nodes || []).map(n => n.id);
  const evs = sortedEvents(events).filter(e => STATUS_KINDS.has(e.kind)).filter(unanswered(events));
  const run = sinceStart(evs), planDone = !!(planWritten || planTier || specStateIn(run)), specPend = planDone && specPendingIn(run, specRuns);
  const plan = !planDone ? 'plan' : specPend ? 'spec-check' : 'approve-plan';
  const waiting = waitingOn(evs, { planWritten, planTier, specRuns });
  const latest = evs.length ? evs[evs.length - 1] : null;
  // t-40a9: sprint complete logs close.confirmed (and removed-node rows) after sprint.completed: a completion newer than the newest start is closed
  const completed = [...evs].reverse().find(e => e.kind === 'sprint.completed'), started = [...evs].reverse().find(e => e.kind === 'sprint.started');
  if (completed && (!started || evs.indexOf(completed) > evs.indexOf(started))) return { cur: '', reached: '', tone: 'green', status: 'Closed', closed: true, waiting: '' };
  const d = (latest && latest.data) || {};
  // t-985c: a status with no row of its own (a manual_qa refusal, the QA record) keeps the rows already passed done
  const reachedEv = [...evs].reverse().find(e => rowOf(e, ids, mode, nodes, plan));
  const reached = reachedEv ? rowOf(reachedEv, ids, mode, nodes, plan) : '';
  const all = sinceStart(sortedEvents(events)), closing = closingFrom(all) !== null;
  const cur = latest ? rowOf(latest, ids, mode, nodes, plan) : '';
  // the plan stretch's own status (waitingOn below turns it red once the plan waits on you)
  const planStatus = c => ({ cur: c, tone: 'blue', status: !planDone ? 'Writing the plan' : specPend ? 'Plan written: spec check next' : 'Plan written' });
  let r;
  switch (latest ? latest.kind : '') {
    case '': r = { cur: '', tone: 'idle', status: 'Not started' }; break;
    case 'sprint.started': r = planStatus(cur); break;
    case 'plan.approved': r = { cur, tone: 'blue', status: 'Implementing' }; break;
    case 'build.switch': {
      const close = d.stage === 'close', toPlan = d.stage === 'plan';
      if (d.outcome === 'pending') {   // t-15e9: the daemon is about to type the stage's /model and continue line: say so, pulsing, until an outcome lands
        const to = shortModel(d.model);
        r = { cur, tone: 'blue', status: `Switching to ${to || 'the next model'} for ${close ? 'the close' : d.stage === 'plan' ? 'Plan' : 'Build'}\u2026`, pulse: true, switchTo: to || 'next model' };
        break;
      }
      if (Object.hasOwn(SWITCH_FAIL, d.outcome)) r = { cur, tone: 'red', status: SWITCH_FAIL[d.outcome](d).replace(/^Build/, close ? 'Close' : toPlan ? 'Plan' : 'Build'), line: true };
      else if (toPlan) r = planStatus(cur);   // t-beed: as sprint.started
      else r = { cur, tone: 'blue', status: close ? 'Closing' : 'Implementing' };
      break;
    }
    case 'wrapup.gate_started': case 'wrapup.gate_finished': r = { cur, tone: 'blue', status: 'Closing' }; break;   // t-e371: never the kind
    case 'close.started': r = { cur, tone: 'blue', status: 'Closing' }; break;
    case 'gate.started':
      if (!isLive(latest, now)) { r = { cur: '', tone: 'blue', status: 'A gate started and never reported back' }; break; }   // t-9cc4
      r = { cur, tone: 'amber', status: `Running${attemptOf(d)}` }; break;   // the row names the step (user, t-985c)
    case 'gate.rejected': {
      // t-37c7: a premature sprint complete (role sprint, before any close event) keeps the row it reached, red; after the close
      // began, and for manual_qa, it stays on no row with the head line (t-985c)
      const keep = String(d.role || '') === 'sprint' && d.reason !== 'manual_qa' && !closing && !closeBeganIn(evs);   // t-9cc4: from the yes on, Build is done
      // manual_qa comes from check-evidence (role evaluator) and sprint complete (role sprint): either way the next step is the person's
      r = { cur: keep ? reached : cur, tone: 'red', status: d.reason === 'manual_qa' ? 'Waiting on you: record your manual check' : d.reason === 'step_missed' ? `Gate refused: ${d.check || 'an earlier step'} was missed` : `Close refused: ${d.reason || 'no reason given'}` };   // t-7f89: gate-prompt refused, not the close
      break;
    }
    // t-a238: a waiver is the person's choice to skip the check, never shown as a recorded check
    case 'manual_qa.recorded':
      if (d.result === 'fail') r = { cur: '', tone: 'red', status: 'Manual check failed' };
      else if (d.result === 'waived') r = { cur: '', tone: 'blue', status: `Manual check waived${d.by ? ` by ${d.by}` : ''}` };
      else r = { cur: '', tone: 'blue', status: 'Manual check recorded' };
      break;
    case 'gate.finished':
      if (d.role === 'speccheck') r = { cur, tone: 'blue', status: 'Spec check done' };   // waitingOn turns it red once the plan waits on you
      else if (d.role === 'reviewer') r = { cur, tone: 'blue', status: 'In your session' };
      else if (d.verdict === 'pass') r = { cur, tone: 'blue', status: 'Ready to close' };
      else r = { cur, tone: 'red', status: `${d.verdict || 'no verdict'}` };
      break;
    case 'close.confirmed': {   // t-9cc4 (amends t-37c7): Build ends at the yes and Closing is active; a yes given again once the close runs keeps its row
      const before = evs.slice(0, -1), at = before.filter(e => !e.kind.startsWith('close.') || e.kind === 'close.started').pop();   // not the ask itself
      const dead = at && at.kind === 'gate.started' && !isLive(at, now);
      r = { cur: closeBeganIn(before) && !dead ? rowOf(at, ids, mode, nodes, plan) : '', tone: 'blue', status: 'Close confirmed' };
      break;
    }
    case 'close.asked': r = { cur, tone: 'blue', status: 'Asked to close' }; break;   // t-fdab: waitingOn makes it red until an answer
    case 'close.declined': r = { cur, tone: 'blue', status: 'Implementing' }; break;   // t-fdab: a no: the build goes on
    case 'session.stop_ignored': case 'session.model_mismatch': r = { cur: reached, tone: 'red', status: RULE_STATUS[latest.kind](d), line: true }; break;   // t-b098: line: said on screen, not only in the row's tooltip
    default: r = { cur: '', tone: 'idle', status: '' };   // unreachable: STATUS_KINDS lists every case above (sprint.completed returns before the switch)
  }
  // t-9cc4: a step that started and has not ended is what runs, unless something the person must read came after it (a refusal, a pending switch)
  const opens = openStarts(all, now), open = opens[opens.length - 1], said = latest ? tsOf(latest) : -Infinity;
  const runs = id => id === BOARD_ROW.id || (nodes || []).some(n => n.id === id && n.on !== false && !skippedBy(n, mode));
  if (open && !(tsOf(open.e) < said && (r.tone === 'red' || r.pulse))) {
    const g = open.e.kind === 'gate.started';
    r = { cur: runs(open.row) ? open.row : '', tone: g ? 'amber' : 'blue', status: g ? `Running${attemptOf(open.e.data || {})}` : open.row === 'close' ? 'Moving to Done' : 'Running' };
  } else {
    // a close refused with no reason of its own; a gate.rejected of the same attempt has already said why
    const at = k => all.map(e => e.kind).lastIndexOf(k), no = at('complete.refused');
    if (no >= 0 && no > at('complete.started') && at('gate.rejected') < at('complete.started') && tsOf(all[no]) >= said) r = { cur: '', tone: 'red', status: 'Close refused: the session says why' };
  }
  // t-fdab: waitingOn is the one "waiting on you" rule. A refused close (other than the unconfirmed one) and a Build switch that failed or
  // is pending keep their own status: they say what to do first.
  const own = latest && (Object.hasOwn(RULE_STATUS, latest.kind) || (latest.kind === 'gate.rejected' && d.reason !== 'close_confirm') || (latest.kind === 'build.switch' && (d.outcome === 'pending' || Object.hasOwn(SWITCH_FAIL, d.outcome))));
  if (waiting && !own) r = { cur: waiting, tone: 'red', status: `Waiting on you: ${WAIT_LABEL[waiting]}` };
  if (needsYou && r.tone !== 'idle') r = { ...r, tone: 'red', pulse: false, line: r.line || r.pulse, status: `Needs you · ${r.status}` };
  // t-bdba: the other steps running beside the current one (break-it beside the Reviewer)
  const also = [...new Set(opens.map(o => o.row))].filter(id => id !== r.cur && runs(id));
  return { ...r, also, reached: r.cur ? '' : reached, closed: false, waiting, closing, closePulse: closing && working && !r.cur && !r.pulse };
}

// t-bcc1: inline close gates, ended by `sprint wrapup-row`'s wrapup.gate_finished
export const INLINE_GATES = ['code-simplifier', 'code-reviewer', 'doc-audit', 'skill-eval', 'break-it', 'security-review', 'mutation-test'];
// t-bcc1: the kinds that end each row; tests/pipeline-events.sh checks every node has one and that it is emitted
export const ROW_END = {
  start: ['sprint.started'], plan: ['plan.approved'], 'spec-check': ['gate.finished'], 'approve-plan': ['plan.approved'],
  build: ['close.confirmed', 'close.started', 'wrapup.gate_finished', 'gate.started', 'gate.finished'], 'your-test': ['manual_qa.recorded'],
  reviewer: ['gate.finished'], eval: ['gate.finished'], close: ['sprint.completed'], 'confirm-close': ['close.confirmed'], 'test-stamp': ['evidence.stamped'], 'fast-evidence': ['evidence.stamped'],
  ...Object.fromEntries(INLINE_GATES.map(g => [g, ['wrapup.gate_finished']])),
};
const GATE_ROLE = { 'spec-check': 'speccheck', reviewer: 'reviewer', eval: 'evaluator' };   // evaluator2 never counts
// t-749b: the log names that end each stamp row: the evaluator's fast evidence (or a full suite, which serves it), the full suite after it
const STAMP_LOGS = { 'fast-evidence': ['test-sh-fast', 'test-sh'], 'test-stamp': ['test-sh'] };

// t-59b7: what `evidence.sh check`'s verdict says of one log: accepted, failed, stale or unchecked (no verdict, or `unstamped`), best first
const STAMP_CLASSES = ['accepted', 'failed', 'unchecked', 'stale'];
const STAMP_TIPS = { stale: 'Not current: stamped before the last change, or not a run this step accepts', unchecked: 'Stamp not checked' };
function stampClass(v) {
  if (v && v.kind === 'covered') return 'accepted';
  if (v && v.kind === 'fresh') return String(v.exit) === '0' ? 'accepted' : 'failed';
  return v && v.kind === 'stale' ? 'stale' : 'unchecked';
}
// t-59b7: an open sprint's stamp row, from its logs' verdicts: null with no stamp event, else { state, tip, served }. A row is done only on a
// log the close would accept now. served: who a full run that serves this row was made for, when not this row.
function stampVerdict(id, run, verdicts, from) {
  const logs = STAMP_LOGS[id].map(name => ({ name, e: run.filter(x => x.kind === 'evidence.stamped' && String((x.data || {}).name || '') === name).pop() }))
    .filter(l => l.e).map(l => ({ ...l, cls: stampClass((verdicts || {})[l.name]) }));
  if (!logs.length) return null;
  const best = logs.sort((a, b) => STAMP_CLASSES.indexOf(a.cls) - STAMP_CLASSES.indexOf(b.cls))[0];   // a tie keeps STAMP_LOGS' order: the fast log
  const out = { state: best.cls === 'accepted' ? 'done' : best.cls === 'failed' ? 'failed' : '', tip: STAMP_TIPS[best.cls] || '', served: '' };
  if (out.state === 'done' && best.name === 'test-sh') {
    const owner = stampRow(best.e, run);
    if (String((best.e.data || {}).reused || '') === '1' || from === null || tsOf(best.e) < from) out.served = 'served by an earlier stamp';
    else if (owner !== id) out.served = `served by ${owner === 'fast-evidence' ? 'fast evidence' : 'test stamp'}`;
  }
  return out;
}

// t-1d4a: step.cost's `models` ("model:calls,model:calls") -> the model with the most calls, the first listed on a tie; '' for none. Pure.
export function topModel(models) {
  let best = '', most = 0;
  for (const part of String(models || '').split(',')) {
    const i = part.lastIndexOf(':'), id = part.slice(0, i).trim(), n = Number(part.slice(i + 1));
    if (i > 0 && id && n > most) { best = id; most = n; }
  }
  return best;
}

// t-bcc1: each row's state from its own end event, never its position (t-pnu4): id -> { state: done|skipped|notrun|failed|'', runs:
// its role's gate.started count }. Events may repeat (snapshot + window): deduplicated by id. Pure. plan (t-fdab): { planWritten, planTier }:
// Plan is done once the plan is written, not only once it is approved; the card's Confirm close row (CONFIRM_ROW) gets a state too.
export function rowStates(nodes, events, artifacts = {}, { planWritten = false, planTier = '' } = {}) {
  const seen = new Set(), evs = [];
  for (const e of (Array.isArray(events) ? events : [])) {
    if (!e || typeof e.kind !== 'string') continue;
    const k = e.id || `${e.kind}|${e.ts}|${JSON.stringify(e.data || {})}`;
    if (!seen.has(k)) { seen.add(k); evs.push(e); }
  }
  evs.sort((a, b) => tsOf(a) - tsOf(b));
  const d = e => (e && e.data) || {};
  const last = (kind, ok = () => true) => { for (let i = evs.length - 1; i >= 0; i--) if (evs[i].kind === kind && ok(d(evs[i]))) return evs[i]; return null; };
  const count = (kind, ok) => evs.filter(e => e.kind === kind && ok(d(e))).length;
  const role = r => x => String(x.role || '') === r;
  const closeBegan = closeBeganIn(evs), run = sinceStart(evs), from = closingFrom(run);
  // t-9cc4: a stamp row's newest event in this close: started (running, or never ended), stamped or refused
  const stampOf = id => run.filter(e => e.kind.startsWith('evidence.') && from !== null && tsOf(e) >= from && stampRow(e, run) === id).pop();
  const seenModel = stage => { const e = run.filter(x => x.kind === 'session.model' && d(x).line === 'seen' && d(x).stage === stage).pop(); return (e && d(e).model) || ''; };
  const out = {};
  const rep = (artifacts && artifacts.reports) || {}, wrap = (artifacts && artifacts.wrapup) || {};
  // t-e371: a gate whose report holds a verdict ran, even when the session never logged it (Copilot relays write no event)
  const byReport = role => { const f = rep[role]; return f && f.verdict ? f : null; };
  // t-40a9: a gate whose newest gate.started has no gate.finished after it is running: an older run's finish or report never ends its row
  const running = r => { const s = last('gate.started', role(r)), f = last('gate.finished', role(r)); return !!s && (!f || evs.indexOf(s) > evs.indexOf(f)); };
  // t-3df9: the model a row ran on: the gate event's, else its report's Model line; Build from implement.started, Close from the Close switch
  const modelOf = id => {
    const role = GATE_ROLE[id];
    if (role) {
      const e = last('gate.finished', x => String(x.role || '') === role), s = last('gate.started', x => String(x.role || '') === role);
      if (s && d(s).model && (!e || tsOf(s) > tsOf(e))) return String(d(s).model);   // t-e7f6: the running gate's model, from its gate.started
      return (e && (d(e).model_id || d(e).model)) || (byReport(role) || {}).model || '';
    }
    // t-1d4a: Start and Plan name what the plan step ran on, Build what the build did: the measured step.cost once the ticket closed, else the
    // daemon's own record while it runs (session.model for Plan, implement.started or session.model for Build); never Admin's picks
    const measured = step => { const e = last('step.cost', x => String(x.step || '') === step); return e ? topModel(d(e).models) : ''; };
    const recorded = stage => { const e = last('session.model', x => String(x.stage || '') === stage); return (e && d(e).model) || ''; };
    if (id === 'start' || id === 'plan') return measured('plan') || seenModel('plan') || recorded('plan');   // t-9cc4: seen = the full id the session's transcript names
    if (id === 'build') { const e = last('implement.started'); return measured('build') || seenModel('build') || (e && d(e).model) || recorded('build'); }
    if (id === 'close') { const e = last('build.switch', x => x.stage === 'close' && x.outcome === 'started'); return seenModel('close') || (e && d(e).model) || ''; }
    return '';
  };
  // t-e7f6: when a row ended, from the event that ended it (a group's end time); undefined when no event did
  const endOf = id => {
    const role = GATE_ROLE[id];
    const e = role ? last('gate.finished', x => String(x.role || '') === role)
      : STAMP_LOGS[id] ? last('evidence.stamped', x => STAMP_LOGS[id].includes(String(x.name || '')))
      : INLINE_GATES.includes(id) ? last('wrapup.gate_finished', x => String(x.gate || '') === id) : null;
    return e && Number.isFinite(tsOf(e)) ? tsOf(e) : undefined;
  };
  for (const n of (nodes || [])) {
    const id = n.id;
    let state = '', stamp = null;
    if (id === 'start') state = last('sprint.started') ? 'done' : '';
    else if (id === 'plan') state = last('plan.approved') || planWritten || planTier ? 'done' : '';
    else if (id === 'approve-plan') state = last('plan.approved') ? 'done' : '';
    else if (GATE_ROLE[id] && running(GATE_ROLE[id])) state = '';
    else if (id === 'spec-check') state = last('gate.finished', role('speccheck')) || byReport('speccheck') ? 'done' : (last('plan.approved') && !last('gate.started', role('speccheck')) ? 'notrun' : '');
    else if (id === 'build') state = closeBegan || from !== null ? 'done' : '';
    else if (id === 'your-test') { const e = last('manual_qa.recorded'); state = !e ? '' : d(e).result === 'fail' ? 'failed' : 'done'; }
    else if (id === 'reviewer') state = last('gate.finished', role('reviewer')) || byReport('reviewer') ? 'done' : '';
    else if (id === 'eval') {
      const e = last('gate.finished', role('evaluator')), v = e ? String(d(e).verdict || '') : (byReport('evaluator') || {}).verdict;
      state = !v && !e ? '' : v === 'pass' ? 'done' : 'failed';
    }
    else if (id === 'close') state = last('sprint.completed') ? 'done' : '';
    else if (STAMP_LOGS[id]) {   // t-a4e8, t-749b, t-9cc4; t-59b7: an open sprint's row reads the check's verdict, a closed one its stamp
      const e = last('evidence.stamped', x => STAMP_LOGS[id].includes(String(x.name || '')));
      state = !e ? '' : String(d(e).exit) === '0' ? 'done' : 'failed';
      if (!run.some(x => x.kind === 'sprint.completed')) {
        const v = stampVerdict(id, run, artifacts && artifacts.verdicts, from);
        if (v) { state = v.state; stamp = v; }
      }
      const s = stampOf(id);
      if (s && s.kind !== 'evidence.stamped') { state = s.kind === 'evidence.refused' ? 'failed' : ''; stamp = null; }
    }
    else if (INLINE_GATES.includes(id)) {
      const e = last('wrapup.gate_finished', x => String(x.gate || '') === id);
      const r = e ? String(d(e).result || '') : String(wrap[id] || '');   // t-e371: else the Wrapup Gates row in acceptance.md
      state = r === 'ran' ? 'done' : r === 'skipped' ? 'skipped' : '';
    }
    // t-beed: the door (sprint.completed's, t-7932) is not shown: it decides the light check before the close, and a closed card offers nothing to act on
    out[id] = { state, runs: GATE_ROLE[id] ? count('gate.started', role(GATE_ROLE[id])) : 0, model: modelOf(id), end: endOf(id), ...(stamp && { tip: stamp.tip, served: stamp.served }) };
  }
  // t-9cc4: the Board spec row exists only once a full board spec was stamped in this close
  const bs = stampOf(BOARD_ROW.id);
  if (bs) out[BOARD_ROW.id] = { state: bs.kind === 'evidence.started' ? '' : bs.kind === 'evidence.stamped' && String(d(bs).exit) === '0' ? 'done' : 'failed', runs: 0, model: '', end: bs.kind === 'evidence.started' ? undefined : tsOf(bs) };
  // t-1a63: a fresh session's row exists only once the Cockpit tried one for that stage
  for (const stage of ['build', 'close']) {
    const e = run.filter(x => x.kind === 'session.fresh' && d(x).stage === stage && ['started', 'not_taken'].includes(d(x).outcome)).pop();
    if (e) out['fresh-' + stage] = { state: d(e).outcome === 'started' ? 'done' : 'failed', runs: 0, model: '', end: tsOf(e) };
  }
  // t-fdab: the yes to the close since the newest start (an older sprint run's yes does not count)
  const yes = last('close.confirmed'), st = last('sprint.started');
  out[CONFIRM_ROW.id] = { state: yes && (!st || evs.indexOf(yes) > evs.indexOf(st)) ? 'done' : '', runs: 0, model: '', end: yes ? tsOf(yes) : undefined };
  return out;
}

// t-bdba: the stamped test runs made during Build, oldest first, one per stamp name (its newest run between the first approval of the plan and the
// close): { name, state: 'running' | 'done' | 'failed' | 'stopped', start, end }. A run started in Build may end in the close. stopped: refused,
// or a start with no end past the limits above. The close's own stamps are its rows (stampRow). Pure.
export function buildStamps(events, now = Date.now()) {
  const run = sinceStart(sortedEvents(events)), from = closingFrom(run), ok = run.find(e => e.kind === 'plan.approved');
  if (!ok) return [];
  const newest = new Map(), seen = new Set(), nameOf = e => String((e.data || {}).name || '');
  for (const e of run) {
    const key = `${e.kind}|${e.ts}|${nameOf(e)}`;   // the rail passes the snapshot and the events: most come twice
    if (!e.kind.startsWith('evidence.') || !nameOf(e) || seen.has(key)) continue;
    seen.add(key);
    const t = tsOf(e), was = newest.get(nameOf(e)), starts = e.kind === 'evidence.started', open = !!was && was.kind === 'evidence.started';
    const end = starts ? {} : { kind: e.kind, endAt: t, exit: (e.data || {}).exit };
    if (open && !starts) newest.set(nameOf(e), { ...was, ...end });
    else if (t >= tsOf(ok) && (from === null || t < from)) newest.set(nameOf(e), { ...e, ...end });
    else if (open) newest.set(nameOf(e), { ...was, kind: 'evidence.refused' });   // run again in the close: Build's own never ended
  }
  return [...newest.values()].map(e => {
    const heavy = (e.data || {}).heavy, names = { board: label(BOARD_ROW.id), suite: 'Full test suite' };
    let state = 'stopped';
    if (e.kind === 'evidence.stamped') state = String(e.exit) === '0' ? 'done' : 'failed';
    else if (e.kind === 'evidence.started' && isLive(e, now, heavy === 'board' ? BOARD_MAX_MS : START_MAX_MS)) state = 'running';
    return { name: Object.hasOwn(names, heavy) ? names[heavy] : nameOf(e), start: tsOf(e), end: e.endAt, state };
  }).sort((a, b) => a.start - b.start);
}

// t-e371: what the card reads from a gate's report (spec-review.md, review-notes.md, eval-report.md): the first word of the line under
// `## Verdict` (READY/GAPS, YES/NO, pass/fail/partial/not-run), lowercased, and the `Model:` line's value. Text only; '' when absent.
export function reportFacts(text) {
  const lines = String(text || '').split(/\r?\n/);
  let verdict = '', model = '';
  const h = lines.findIndex(l => /^##\s+Verdict\s*$/i.test(l));
  if (h >= 0) { const v = lines.slice(h + 1).find(l => l.trim()); if (v && !/^#/.test(v)) verdict = (v.trim().match(/^[*_`]*([A-Za-z-]+)/) || [])[1] || ''; }
  const m = lines.find(l => /^Model:\s*\S/.test(l));
  if (m) model = m.replace(/^Model:\s*/, '').replace(/\s*\(.*$/, '').trim();
  return { verdict: verdict.toLowerCase(), model };
}

// t-e371: the `## Wrapup Gates` table of acceptance.md: gate -> ran | skipped (the first word of its Status cell). Only that section.
export function wrapupRows(text) {
  const out = {};
  let inSec = false;
  for (const l of String(text || '').split(/\r?\n/)) {
    if (/^##\s/.test(l)) { inSec = /^##\s+Wrapup Gates\s*$/i.test(l); continue; }
    const c = inSec && l.trim().startsWith('|') ? l.split('|').map(x => x.trim()) : null;
    if (!c || c.length < 4) continue;
    const st = (c[2].match(/^(ran|skipped)\b/i) || [])[1];
    if (st && INLINE_GATES.includes(c[1])) out[c[1]] = st.toLowerCase();
  }
  return out;
}

// t-3df9: a model's short name for the card's second line: family + version (Sonnet 5.5, Haiku 4.5), GPT models as GPT-6 Luna; an alias
// (sonnet) is its family alone (t-9cc4: never a version another row's record names). The full value stays in the line's title.
export function shortModel(m) {
  const v = String(m || '').trim();
  if (!v) return '';
  const p = v.toLowerCase().replace(/^claude[-\s]/, '').split(/[-\s]+/).filter(Boolean);
  if (!p.length) return v;   // a bare `claude-`
  if (p[0] === 'gpt') return ['GPT-' + (p[1] || ''), ...p.slice(2).map(w => w[0].toUpperCase() + w.slice(1))].join(' ').replace(/^GPT- /, 'GPT ');
  const ver = [];
  for (const x of p.slice(1)) { if (!/^\d+(\.\d+)?$/.test(x) || x.length >= 8) break; ver.push(x); }
  return (p[0][0].toUpperCase() + p[0].slice(1)) + (ver.length ? ' ' + ver.join('.') : '');
}

// t-985c (user: "only event_start"): each step's start time, epoch ms by node id, from the ticket's events (the newest of each source).
export function stepStartTimes(nodes, events, mode = 'normal') {
  const out = {}, put = (id, e) => { const t = tsOf(e); if (id && Number.isFinite(t) && !(out[id] >= t)) out[id] = t; };
  const evs = sortedEvents(events), run = sinceStart(evs), from = closingFrom(run);
  for (const e of evs) {
    const d = e.data || {};
    switch (e.kind) {
      case 'sprint.started': put('start', e); put('plan', e); break;
      case 'plan.approved': put('approve-plan', e); break;
      case 'close.asked': put(CONFIRM_ROW.id, e); break;   // t-fdab: Confirm close starts when the question is put
      case 'implement.started': put('build', e); break;
      case 'build.switch': if (d.outcome === 'started' && d.stage !== 'close' && d.stage !== 'plan') put('build', e); break;   // t-beed: a switch back to Plan never dates Build
      case 'close.started': put(firstClosing(nodes, mode), e); break;
      case 'session.fresh': if (d.outcome === 'started' || d.outcome === 'not_taken') put('fresh-' + d.stage, e); break;   // t-1a63
      case 'wrapup.gate_started': put(String(d.gate || ''), e); break;
      case 'gate.started': put(ROLE_NODE[String(d.role || '')], e); break;
      case 'evidence.started': if (from !== null && tsOf(e) >= from) put(stampRow(e, run), e); break;   // t-9cc4
      case 'complete.started': case 'sprint.completed': put('close', e); break;   // t-37c7: Close is dated by its end, never by the yes (close.confirmed)
      default: break;
    }
  }
  // a ticket with no Cockpit Build switch: Build began when the plan was approved
  if (out.build === undefined && out['approve-plan'] !== undefined) out.build = out['approve-plan'];
  return out;
}

// t-e7f6: a row's time: the clock alone for today, the date first for an earlier day (a ticket resumed on another day read as today);
// the full date and time is the time's tooltip. Local time zone and calendar date.
const clock = d => d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
// t-e7f6 + the close after midnight: a time shows its date unless it is today AND on the ticket's start day (start: the Start step's
// epoch ms, when known), so a close that crosses midnight dates its Close rows the way Wrapup gates already does.
export function when(t, now = Date.now(), start) {
  const d = new Date(t);
  const onStartDay = !Number.isFinite(start) || sameDay(d, new Date(start));
  return sameDay(d, new Date(now)) && onStartDay ? clock(d) : `${d.getMonth() + 1}/${d.getDate()} ${clock(d)}`;
}
// built from its two halves: dateStyle+timeStyle joins them with "at" in WebKit and "," in Chromium
export const fullWhen = t => { const d = new Date(t); return `${d.toLocaleDateString('en-US', { dateStyle: 'medium' })}, ${clock(d)}`; };

// t-e7f6: the card's two groups, by position so they keep the pipeline's order (a project's wrapup order moves the children): Wrapup
// gates = after Build (Your test stays its own row) and before the Reviewer; Final checks = the Reviewer to the row before Move to Done. Returns
// the shown list with each group's run of nodes replaced by { group, label, kids } (kids marks it: a node has a group field too); flat when Build or Close is missing.
export const GROUPS = { wrapup: 'Wrapup gates', close: 'Final checks' };
export function groupRows(shown) {
  const ids = shown.map(n => n.id), b = ids.indexOf('build'), c = ids.indexOf('close');
  if (b < 0 || c < b) return shown;
  const r = ids.indexOf('reviewer'), split = r > b && r < c ? r : c;
  const head = shown.slice(0, b + 1), mid = shown.slice(b + 1, c), own = n => n.id === 'your-test' || n.id === 'fresh-close', lone = mid.filter(own);   // t-1a63: a fresh session comes before the close's gates
  const kids = mid.filter(n => !own(n));
  const w = kids.filter(n => ids.indexOf(n.id) < split), cl = kids.filter(n => ids.indexOf(n.id) >= split);
  return [...head, ...lone, ...(w.length ? [{ group: 'wrapup', label: GROUPS.wrapup, kids: w }] : []),
    ...(cl.length ? [{ group: 'close', label: GROUPS.close, kids: cl }] : []), ...shown.slice(c)];
}

// t-fdab: the person's yes to the close, a row the card draws (not a pipeline node: sprint complete's own gate enforces the yes)
export const CONFIRM_ROW = { id: 'confirm-close', kind: 'you' };
// t-9cc4: a full board spec stamped in the close, a row the card draws after Test stamp (not a node: other projects have no board spec)
export const BOARD_ROW = { id: 'board-spec', kind: 'step', on: true };
// t-fdab: the close as one parent row (Closing, t-7163: not Close, the last step's name, nor Finish, the board's post-close step) in run order: Confirm close, the Wrapup and Close gate groups, then Close. Takes groupRows' list (which
// Admin's check list also reads, unchanged) and returns it with that run (from the first gate group, or Close when there is none, through
// Close) wrapped as { group: 'closeall', label: 'Closing', kids }; unchanged when the list has no Close row.
export function closeParent(grouped) {
  const i = grouped.findIndex(x => (x.kids ? x.group === 'wrapup' || x.group === 'close' : x.id === 'close'));
  const c = grouped.findIndex(x => !x.kids && x.id === 'close');
  if (i < 0 || c < i) return grouped;
  return [...grouped.slice(0, i), { group: 'closeall', label: CLOSING, kids: [CONFIRM_ROW, ...grouped.slice(i, c + 1)] }, ...grouped.slice(c + 1)];
}

// t-e7f6: the line under the rail's "Sprint progress" label: the run's Model tier and its pipeline, from the ticket's sprint.started
// (run_preset, run_pipeline). presets: /api/admin/model-tiers/options' presets (null when that read failed); pipe: /api/pipeline's reply
// (null when it failed). A half that cannot be named from what was read is left out, never guessed. t-84b1: the project file names a tier,
// so a run on today's file reads "<Tier> checks"; a project with changes of its own reads "Custom pipeline".
export function setupLine(started, presets, pipe) {
  const d = (started && started.data) || {}, pr = String(d.run_preset || ''), pl = String(d.run_pipeline || '');
  let a = '', b = '';
  if (pr === 'custom') a = 'Custom';
  else if (pr && Array.isArray(presets)) { const p = presets.find(x => x && x.id === pr); a = p && p.name ? String(p.name) : pr; }
  if (pl === 'canon-default') b = "canon's default";
  else if (/^[0-9a-f]{12}$/.test(pl) && pipe && typeof pipe.digest === 'string') {
    b = pl === pipe.digest && !pipe.changed && pipe.tier_name ? `${pipe.tier_name} checks` : 'Custom pipeline';
  }
  return [a, b].filter(Boolean).join(' \u00b7 ');
}

// t-59b7: the newest run holds a test-sh or test-sh-fast stamp and is not closed: the only case the rail asks for the check.
export function needsStampCheck(events) {
  const run = sinceStart(sortedEvents(events));
  return !run.some(e => e.kind === 'sprint.completed')
    && run.some(e => e.kind === 'evidence.stamped' && STAMP_LOGS['fast-evidence'].includes(String((e.data || {}).name || '')));
}

// live (t-5ef8, the rail's card): { cur, also (rows running beside cur, t-bdba), reached, tone, status, closed, times (node id → epoch ms, t-985c), rows (rowStates, t-bcc1), stamps (buildStamps, t-bdba), setup (setupLine, t-e7f6), now (epoch ms for the date rule; tests) }. Without it the card is the
// Pipeline tab's preview, unchanged.
export function progressCardHtml(nodes, mode, live) {
  const title = (MODES.find(m => m[0] === mode) || MODES[0])[1];
  const list = nodes || [];
  const shown = list.filter(n => !(n.only === 'manual' && !isManual(mode)));
  if (live && live.rows && live.rows[BOARD_ROW.id]) {
    const t = shown.findIndex(n => n.id === 'test-stamp'), c = shown.findIndex(n => n.id === 'close');
    if (c >= 0) shown.splice(t >= 0 ? t + 1 : c, 0, BOARD_ROW);
  }
  // t-1a63: before Build, and after it (and Your test), before the close's gates
  const freshRow = (id, at) => { if (live && live.rows && live.rows[id] && at >= 0) shown.splice(at, 0, { id, kind: 'step', on: true }); };
  freshRow('fresh-build', shown.findIndex(n => n.id === 'build'));
  freshRow('fresh-close', shown.findLastIndex(n => n.id === 'build' || n.id === 'your-test') + 1 || -1);
  const times = (live && live.times) || {}, now = (live && live.now) || Date.now();
  const at = t => Number.isFinite(t) ? when(t, now, times.start) : '';
  const timeSpan = (text, tip) => text ? `<span class="spc-t" title="${esc(tip)}">${esc(text)}</span>` : '';
  // one row's facts: what the ticket of this kind does there and, live, its state from its own end event (t-bcc1)
  const facts = n => {
    const [cls, text, why] = note(n, mode);
    const gone = cls === 'skip' || cls === 'off';
    const cur = !!live && n.id === live.cur;
    const rs = (live && live.rows && live.rows[n.id]) || { state: '', runs: 0 };
    const runs = !!live && !gone && !cur && (live.also || []).includes(n.id);
    const done = !!live && !gone && cls !== 'hr' && !cur && !runs && (live.closed || rs.state === 'done');
    return { cls, text, why, gone, cur, runs, rs, done };
  };
  // t-bdba: the test runs under Build. One pulse at a time: a running one takes it from Build's own dot, never from "needs you" or a pending switch
  const stamps = cur => {
    if (!live || !(live.stamps || []).length) return '';
    return `<ol class="spc-rail spc-kids">${live.stamps.map(s => {
      const runs = s.state === 'running', bad = { failed: 'failed', stopped: 'not finished' }[s.state] || '';
      const t = runs || !Number.isFinite(s.end) ? s.start : s.end;
      const say = esc(`${s.name}: ${runs ? 'Running \u00b7 started ' + at(s.start) : (bad || 'passed') + ' \u00b7 ' + at(t)}`);
      return `<li class="spc-stamp ${s.state}${runs && cur && live.tone !== 'red' && !live.pulse ? ' pulse' : ''}" title="${say}" aria-label="${say}"><span class="spc-dot" aria-hidden="true"></span><span class="spc-n">${esc(s.name)}</span>`
        + (runs || bad ? `<span class="spc-note${bad ? ' fail' : ''}">${bad || 'Running'}</span>` : '') + timeSpan(at(t), fullWhen(t)) + '</li>';
    }).join('')}</ol>`;
  };
  const row = n => {
    const { cls, text, why, gone, cur, runs, rs, done } = facts(n);
    const [ncls, ntext] = cls === 'wait' && rs.state === 'done' ? ['', ''] : text || !live || gone ? [cls, text]
      : rs.state === 'skipped' ? ['skip quiet', 'skipped'] : rs.state === 'notrun' && !cur ? ['skip', 'not run'] : rs.state === 'failed' && !cur ? ['fail', 'failed']
      : ['', ''];
    const t = live && !gone && rs.state !== 'skipped' ? times[n.id] : undefined, hm = at(t);   // t-323f: a skipped row ran at no time
    // t-985c: the current step's status is its tooltip and accessible name, not a line under it (user: pulse only, no box)
    const say = cur || runs ? esc(`${label(n.id)}: ${runs ? 'Running' : live.status}${hm ? ' · started ' + hm : ''}`) : '';
    const tip = say ? ` title="${say}" aria-label="${say}"`
      : !gone && rs.tip ? ` title="${esc(rs.tip)}" aria-label="${esc(`${label(n.id)}: ${rs.tip}`)}"` : '';   // t-59b7: why a stamp row is not done
    // t-3df9 (user 11-23): line 2, muted and indented under the name: the model the row ran on, and the run count from run 2 (never a guess);
    // t-e7f6: Close's model is the session's, said so it never reads as the Evaluator's
    const m = shortModel(rs.model);
    const sub = !live || gone ? [] : [m && n.id === 'close' ? 'Session: ' + m : m, rs.runs > 1 ? `Run ${rs.runs}` : '', done && rs.served].filter(Boolean);
    return `<li class="spc-row${gone ? ' gone' : ''}${done ? ' done' : ''}${cur ? ' cur' : ''}${runs ? ' runs' : ''}" data-spc-row="${esc(n.id)}"${tip}><span class="spc-dot" aria-hidden="true"></span>`
      + `<span class="spc-n">${esc(label(n.id))}</span><span class="spc-k ${n.kind === 'you' ? 'you' : n.kind === 'agent' ? 'agent' : ''}">${esc(TAG[n.kind] || n.kind)}</span>`
      + (ntext ? `<span class="spc-note ${ncls}"${why && gone ? ` tabindex="0" title="${esc(why)}" aria-label="${esc(why)}"` : ''}>${esc(ntext)}</span>` : '')
      + timeSpan(hm, Number.isFinite(t) ? fullWhen(t) : '')
      + (sub.length ? `<span class="spc-sub"${rs.model ? ` title="${esc(rs.model)}"` : ''}>${esc(sub.join(' · '))}</span>` : '')
      + (n.id === 'close' && isManual(mode) ? '<span class="spc-line">Your sign-off closes: the question reads your record back.</span>' : '')
      + (n.id === 'close' && isLight(mode) && live && !gone ? '<span class="spc-line" data-spc-light>light check · two-way</span>' : '')
      + (n.id === 'build' ? stamps(cur) : '')
      + '</li>';
  };
  // t-e7f6: a group's parent row: n of m (m = children that run for this ticket, n = those done or skipped), the worst child state, and
  // its time from the earliest child start to the latest child end once all are through. Nothing counts: struck through, no count.
  // t-fdab: the Closing parent holds groups: its state reads every row under it, and it carries no count or time (its groups do)
  const group = g => {
    const parent = g.kids.some(k => k.kids);
    const fs = g.kids.flatMap(k => (k.kids ? k.kids : [k])).map(n => ({ n, ...facts(n) })), counted = fs.filter(f => !f.gone && f.cls !== 'hr');
    const through = counted.filter(f => f.done || (!!live && !f.cur && f.rs.state === 'skipped' && !f.runs));
    const failed = counted.some(f => f.rs.state === 'failed'), cur = counted.some(f => f.cur || f.runs);   // failed outranks current
    const all = counted.length > 0 && through.length === counted.length;
    const gone = counted.length === 0;
    let state = '';
    if (live && !gone) state = failed ? ' grp-fail' : cur ? ' grp-cur' : all ? ' grp-done' : '';
    // t-9cc4: Closing is active from the yes until Done, whatever its steps' states; its dot pulses only when no row under it does
    if (live && parent && live.closing) state = ' grp-cur' + (live.closePulse ? ' grp-pulse' : '');
    let tm = '', tip = '';
    if (live && !gone && !parent) {
      const ran = counted.filter(f => f.rs.state !== 'skipped');   // t-323f: skipped rows date nothing (all skipped: no range)
      const starts = ran.map(f => times[f.n.id]).filter(Number.isFinite), ends = all ? ran.map(f => f.rs.end).filter(Number.isFinite) : [];
      if (starts.length) {
        const s0 = Math.min(...starts), e0 = ends.length ? Math.max(...ends) : NaN;
        tm = at(s0); tip = fullWhen(s0);
        if (Number.isFinite(e0)) { const te = sameDay(new Date(s0), new Date(e0)) ? clock(new Date(e0)) : at(e0); if (te !== clock(new Date(s0)) || !sameDay(new Date(s0), new Date(e0))) tm += '–' + te; tip += ' – ' + fullWhen(e0); }
      }
    }
    const count = live && !gone && !parent ? `<span class="spc-note spc-count">${through.length} of ${counted.length}</span>` : '';
    // its own class and grp-* states, not a row's (spc-row, done, cur, gone): a locator or count of rows never matches a parent
    return `<li class="spc-grp${gone ? ' grp-gone' : ''}${state}" data-spc-grp="${esc(g.group)}"><span class="spc-dot" aria-hidden="true"></span>`
      + `<span class="spc-n">${esc(g.label)}</span>${count}${timeSpan(tm, tip)}`
      + `<ol class="spc-rail spc-kids">${g.kids.map(x => (x.kids ? group(x) : row(x))).join('')}</ol></li>`;
  };
  const rows = closeParent(groupRows(shown)).map(x => x.kids ? group(x) : row(x)).join('');
  if (!live) return `<div class="spc-head">Sprint progress &middot; a ${esc(title)} ticket</div><ol class="spc-rail">${rows}</ol>`;
  const curShown = live.cur === CONFIRM_ROW.id || shown.some(n => n.id === live.cur);   // t-fdab: Confirm close is drawn, not a node
  // t-7632: a pending switch is this tag, not the status line
  const tag = live.pulse ? `<span class="spc-switch" data-pulse="1" role="img" title="${esc(live.status)}" aria-label="${esc(live.status)}">\u2192 ${esc(live.switchTo)}</span>` : '';
  const setup = live.setup || tag ? `<div class="spc-setup"${live.setup ? ' title="Model tiers preset (Admin › Model tiers) · pipeline (Factory › Pipeline)"' : ''}>${live.setup ? `<span class="spc-setup-t">${esc(live.setup)}</span>` : ''}${tag}</div>` : '';
  // the rail's section label already says "Sprint progress": the head names only a ticket option
  return `<div class="spc-live" data-tone="${esc(live.tone)}"${live.pulse ? ' data-still="1"' : ''}>${setup}${mode === 'normal' ? '' : `<div class="spc-head">a ${esc(title)} ticket</div>`}`
    + (live.pulse || (curShown && !live.line) ? '' : `<div class="spc-status">${esc(live.status)}</div>`)
    + `<ol class="spc-rail">${rows}</ol></div>`;
}
