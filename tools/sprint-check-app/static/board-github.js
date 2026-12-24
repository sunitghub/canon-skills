// t-718b: the GitHub workflow on the board. Every action is one route from t-d271, each running one tkt command
// (send-issue, github-status, import-results, merge-pr --check / --yes, take-back); this module adds no logic of its
// own beyond choosing which button a card shows. A ticket with runs: github (and its github: link, no merged: line) is
// out on GitHub: it shows in In progress (board-helpers.js effectiveStatus) with a GitHub chip and one stage button instead of Start.
import { withBusy } from './busy.js';
import { state, docSlug } from './board-core.js';
import { cockpitState, openTerminalPane } from './board-cockpit.js';
import { esc, escAttr, isWindowsBrowser } from './board-helpers.js';
import { render, showToast } from './board-render.js';
import { boardHidden, loadData, SHELL_TAB } from './board-core.js';
import { resetPanelDrag, resetPanelResize } from './board-panels.js';
import { openModal, activateDoc, renderModalDocs } from './board-modal.js';
import { activateGhost, renderModalBody } from './board-docs.js';
import { runSteps, stepsNode, keepFocus } from './steps-dialog.js';

const POLL_MS = 120000;          // github-status per card out on GitHub; the server caches each for 30 s
const FAST_POLL_MS = 30000;      // t-d0ed: a card still waiting for its cloud session's first push or PR is checked this often (the server caches 30 s)
const MERGE_POLL_MS = 2000;
const BODY_FIRST_CAP_MS = 6000;   // t-515d: the longest the checks wait for the issue body (the VM's body alone is ~4.2 s)
const STALE_DAYS = 3;          // t-6f51: a send with no PR and no issue activity for this long reads as stale in the picker
const VERDICT_POLL_MS = 8000;   // t-9285: how often a panel held on the spec check looks for its verdict
const RECENT_S = 300;           // t-3741: a file written this recently starts unticked in Commit and push
const AUTO_MERGE_KEY = 'canon.mergeWithoutAsking';   // t-7329: the Check & merge panel's checkbox, remembered by this browser (unchecking it forgets it)
const MERGE_LOST_POLLS = 5;   // failed polls in a row before the merge dialog stops waiting
const statusById = new Map();    // id -> {ok, status?, output, pending?}
const mergeById = new Map();     // id -> {status, output, exit_code, elapsed} while a merge job is followed
let pollTimer = null;

// github: is only the issue link (sync-issues and import-issue write it too); runs: github says a cloud session has it.
// t-2906: the worktree branch a closed, unmerged local ticket waits to merge ({branch, path}, from the board's tickets API), or null.
export function wtMerge(t) { return t && !ghOut(t) && t.wt_merge && t.wt_merge.branch ? t.wt_merge : null; }
// t-607a: a worktree ticket tkt merge merged whose push or reset is still to do ({into, branch, push_done, reset_done}), or null.
export function wtFinish(t) { return t && !ghOut(t) && t.finish && (!t.finish.push_done || !t.finish.reset_done) ? t.finish : null; }
export function ghOut(t) { return !!(t && t.runs === 'github' && t.github && !t.merged); }
// t-788f: a Manual cloud ticket merged here and left open for the person's test (sent --manual-after-merge, its cloud copy closed):
// the card's next step is Test & close, never Start.
export function ghTestClose(t) {
  return !!(t && t.runs === 'github' && t.merged && String(t.manual) === 'true' && t.cloud_status === 'closed' && t.status === 'open');
}
// t-92f2: tkt land made its worktree and the close there has not happened yet: the card and the rail resume the session in it.
export function ghClosingHere(t) { return ghOut(t) && !!stageOf(t).landed && t.status !== 'closed' && t.status !== 'cancelled'; }
// t-3786: the one rule for "this tab's rail is the GitHub panel" (t-718b: a GitHub pick, or a ticket out on GitHub; t-92f2: not one
// closing here, whose session runs in the worktree tkt land made).
export function ghRailShown(tab, t) { return !!tab && !!t && !!(tab.ghPick || (ghOut(t) && !ghClosingHere(t))); }

function ghParts(t) {
  const m = /^([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#([0-9]+)$/.exec(String(t.github || ''));
  return m ? { repo: m[1], issue: m[2] } : null;
}
const ghApi = (id, what) => `/api/ticket/${encodeURIComponent(id)}/github/${what}`;
async function getJSON(url) { const r = await fetch(url); if (!r.ok) throw new Error(`HTTP ${r.status}`); return r.json(); }
async function postJSON(url, body) {
  const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body || {}) });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return r.json();
}

// ── Card: chip and the one stage button ─────────────────────────────────────────────────────────────────────────────
function stageOf(t) {
  const s = statusById.get(t.id);
  if (mergeById.get(t.id)?.status === 'running') return { stage: 'merging' };
  if (!s || s.pending) return { stage: 'unknown' };   // its first status is still on the way: no "can't check" flash
  if (!s.ok || !s.status) return { stage: 'error', output: s.output };
  return s.status;
}
// A PR number from github-status goes into a link and a label: digits only, else none.
const prOf = st => (/^[0-9]+$/.test(String(st.pr ?? '')) ? Number(st.pr) : 0);
function lastLine(text) {
  const lines = String(text || '').split(/\r?\n|\r/).map(l => l.trim()).filter(Boolean);
  return lines.length ? lines[lines.length - 1] : '';
}
function mmss(sec) { sec = Math.max(0, Math.round(sec || 0)); return `${Math.floor(sec / 60)}m${String(sec % 60).padStart(2, '0')}s`; }

// t-2560: a cloud session pushes its branch before its evaluator and opens the PR when it finishes, so "a branch, no PR" within an
// hour of the trail's newest send or launch (github-status `started`) is the session still working, not one that stopped short.
const CLOUD_WORKING_MS = 60 * 60 * 1000;
// t-cd57: the newest sign of life: the launch/send (started) or the PR head's last push (pr_pushed, absent from an older tkt). NaN-safe.
function cloudLastActivity(st) {
  const at = [st.started, st.pr_pushed].map(v => (v ? Date.parse(v) : NaN)).filter(v => !Number.isNaN(v));
  return at.length ? Math.max(...at) : NaN;
}
// t-2560, t-cd57: a branch with no PR, or an open PR with nothing back, within the hour of the last launch or push: the session is
// still working (it pushes before its evaluator), not stopped. The Cloud row reads the same window (remoteAgents, cloudStartingWindow).
function cloudWorking(st) {
  if (st.stage !== 'branch' && st.stage !== 'pr-open') return false;
  const at = cloudLastActivity(st);
  return !Number.isNaN(at) && Date.now() - at < CLOUD_WORKING_MS;
}
const agoMin = (at) => `${Math.max(0, Math.round((Date.now() - at) / 60000))} min ago`;
// t-a7e0: a session was launched (the trail's newest event is the launch) and has not pushed yet, within the same hour: starting.
// The Cloud row reads the same rule from the board (remoteAgents, cloudStartingWindow).
function cloudStarting(st) {
  if (st.stage !== 'sent' || !st.launched || st.launched !== st.started) return false;
  const at = Date.parse(st.launched);
  return !Number.isNaN(at) && Date.now() - at < CLOUD_WORKING_MS;
}
// t-1148: a ticket closed here whose only trace on GitHub is a branch or a send has nothing running there (the Cloud row says the same).
const closedHere = (t, st) => t.status === 'closed' && (st.stage === 'branch' || st.stage === 'sent');
// t-2560: on Windows To Claude Cloud copies the command and types su; the message walks through the rest (t-df13).
// t-d0ed (t-c8c8): canon cannot see a cloud session start, so it remembers on this machine that the command was copied for a ticket
// (memory and localStorage, with the time); the card then offers a quieter `Started?` and asks before copying it again.
const CLOUD_COPIED_KEY = 'canon-cloud-copied';
const cloudCopied = new Map();
try {
  for (const [k, v] of Object.entries(JSON.parse(localStorage.getItem(CLOUD_COPIED_KEY) || '{}'))) if (/^t-[a-z0-9]{4}$/.test(k) && Number.isFinite(v)) cloudCopied.set(k, v);
} catch { /* storage refused or not JSON: start empty */ }
function recordCloudCopy(id) {
  cloudCopied.set(id, Date.now());
  try { localStorage.setItem(CLOUD_COPIED_KEY, JSON.stringify(Object.fromEntries(cloudCopied))); } catch { /* the page's life only */ }
  render();   // the card swaps To Claude Cloud for Started?
}
// The project's root as a person types it: backslashes on Windows. The board has it from /api/git.
const projectRootText = () => { const r = state.gitRoot || ''; return r && isWindowsBrowser() ? r.replace(/\//g, '\\') : r; };
function toCloudTip() {
  return isWindowsBrowser() ? 'Copies the command and opens the Terminal with su typed: press Enter, approve the prompt, then paste it'
    : 'Open the Terminal with the command typed (you press Enter)';
}

export function ghChipHTML(t) {
  if (!ghOut(t)) return '';
  const p = ghParts(t), st = stageOf(t), n = p ? `GitHub #${p.issue}` : 'GitHub';
  let text = n, title = String(t.github), failed = false;
  if (closedHere(t, st)) { text += ' · closed here'; title = `Closed here; nothing is open on GitHub (tkt take-back ${t.id} clears this)`; }   // t-1148
  else if (st.stage === 'sent' && cloudStarting(st)) { text += ' · starting'; title = 'A cloud session was launched; it has not pushed its branch yet'; }   // t-a7e0
  else if (st.stage === 'sent') text += ' · sent';
  else if (st.stage === 'pr-open' && t.status === 'closed') {   // t-1dfb: closed on this machine (Finish, then Check & merge are next): the cloud is not working on it
    text += `${prOf(st) ? ` · PR #${prOf(st)}` : ' · PR open'} · closed here, not merged`; title = `Closed on this machine; the PR is not merged yet. Its card shows the next step (Finish, then Check & merge).`;
  }
  else if (st.stage === 'pr-open' && st.land && !st.close_here) { text += `${prOf(st) ? ` · PR #${prOf(st)}` : ' · PR open'} · imported, sprint did not finish`; title = `Results are imported but the cloud sprint did not finish: Continue here (tkt land ${t.id})`; }   // t-b99b
  else if (st.stage === 'pr-open' && cloudWorking(st)) {   // t-cd57
    text += `${prOf(st) ? ` · PR #${prOf(st)}` : ' · PR open'} · cloud working · last push ${agoMin(cloudLastActivity(st))}`;
    title = 'The cloud session is still closing (it pushes before its evaluator). Leave it running and do not message it: a message interrupts it.';
  }
  else if (st.stage === 'pr-open') text += prOf(st) ? ` · PR #${prOf(st)}` : ' · PR open';
  else if (st.stage === 'branch' && cloudWorking(st)) { text += ' · cloud session working'; title = `${st.branch} is pushed; the session opens its PR when it finishes`; }
  else if (st.stage === 'branch') { text += ' · branch, no PR'; title = `${st.branch} is on GitHub with no PR`; }
  else if (st.stage === 'results-ready' && st.results_verdict === 'fail') {   // t-a1f8: only an explicit fail, never a missing report
    text += ' · results ready · eval failed'; failed = true;
    title = 'The cloud evaluator failed on these results. Usually: ask the cloud session to fix it and run its evaluator again, then import.';
  }
  else if (st.stage === 'results-ready') text += ' · results ready';
  else if (st.stage === 'results-in') text += ' · results in';
  else if (st.stage === 'merging') { const m = mergeById.get(t.id); text += ` · merging… ${mmss(m.elapsed)}`; title = lastLine(m.output) || title; }
  else if (st.stage === 'error') { text += " · can't check"; title = st.output || title; }
  else if (st.warning) { text += ' · ⚠ merge not recorded'; title = String(st.warning); }   // t-7c89: merged on GitHub, a check failed
  if (ghClosingHere(t)) { text += ` · closing in land/${t.id}`; title = `Closing in ${st.landed}: sprint complete there, then Finish`; }   // t-92f2
  return `<span class="card-gh-chip${failed ? ' gh-eval-failed' : ''}" data-id="${esc(t.id)}" title="${escAttr(title)}">${esc(text)}</span>`
    + (st.stage === 'merging' ? '' : `<button class="card-gh-takeback" type="button" data-id="${esc(t.id)}" title="Bring this ticket back to work on it here">take back</button>`);
}

export function ghButtonHTML(t) {
  const btn = (action, label, title) =>
    `<button class="card-start card-gh-btn" type="button" data-id="${esc(t.id)}" data-gh-action="${action}" title="${escAttr(title)}">${esc(label)}</button>`;
  // t-2906: a closed worktree ticket whose branch is not in main yet gets the same Check & merge as a PR (tkt merge picks the branch).
  if (!ghOut(t)) {
    if (ghTestClose(t)) return btn('test-close', 'Test & close', 'Record what you tested on the merged code, then close the ticket (sprint manual-qa, then sprint complete)');
    if (wtMerge(t)) return btn('merge', 'Check & merge', `Check ${wtMerge(t).branch} and merge it into ${wtMerge(t).into || 'the default branch'} here after your confirmation`);
    const f = wtFinish(t);   // t-607a: merged here; the push and the worktree reset are left
    return f ? btn('wt-finish', 'Finish', `${f.branch} is merged into ${f.into}: push ${f.into} to origin and reset the worktree, each after its own confirmation`)
      + `<button class="card-gh-dismiss" type="button" data-id="${esc(t.id)}" title="Hide the Finish step for this ticket (you push and reset yourself)">dismiss</button>` : '';
  }
  const st = stageOf(t);
  // t-c259: imported, not closed, PR open: the close finishes here, in a worktree at the PR head.
  // t-6623: once that worktree exists the card offers Finish (tkt land --finish), which removes it after the close.
  // t-92f2: until sprint complete closes it there, the next step is a session in that worktree (the card's own Resume opens it).
  if (ghClosingHere(t)) return `<button class="card-start resume" data-id="${esc(t.id)}" title="${escAttr(`Resume the close in the worktree at ${st.landed}: run sprint complete there, then Finish`)}">▶ Resume</button>`;
  if (st.landed) return btn('finish', 'Finish', `Remove the worktree at ${st.landed} once sprint complete has closed the ticket there (tkt land --finish)`);
  // t-d0a5: PR open but nothing came back (the cloud session stopped before its close): close it here, the same tkt land.
  // t-cd57: still working (a push or launch within the hour): no Close here, and not Continue here either (close_here also sets land)
  if (st.land && st.close_here && cloudWorking(st)) return prOf(st) ? btn('pr', 'PR ↗', `PR #${prOf(st)} on GitHub; the cloud session is still closing`) : '';
  if (st.land && st.close_here) return btn('close-here', 'Close here', 'The cloud session stopped before its close: make a worktree at the PR head and close the ticket there (tkt land)');
  if (st.land) return btn('land', 'Continue here', 'Make a worktree at the PR head and continue the ticket there (tkt land)');
  if (st.stage === 'results-ready') return btn('import', 'Import results', 'Bring the cloud session\'s results back into this ticket');
  if (st.stage === 'results-in' || st.stage === 'merging') return btn('merge', 'Check & merge', 'Check the PR and merge it after your confirmation');
  // t-9955: "↗" goes to GitHub and changes nothing; Create PR is the one that makes something.
  if (st.stage === 'pr-open' && prOf(st)) return btn('pr', 'PR ↗', `PR #${prOf(st)} on GitHub`);
  const p = ghParts(t);
  const issue = btn('issue', 'Issue ↗', p ? `Issue #${p.issue} on GitHub` : 'The issue on GitHub');
  if (closedHere(t, st)) return issue;   // t-1148: closed here: nothing to create or start
  if (st.stage === 'branch' && cloudWorking(st)) return issue;   // t-2560: no Create PR while the session may still open its own
  if (st.stage === 'branch') return btn('open-pr', 'Create PR', `The session pushed ${st.branch} without a PR: create one. If its cloud session may still be running, wait: it opens the PR itself when it finishes`);
  // t-d7b7: a ticket sent earlier (from a terminal, or a board tab since closed) starts its cloud session from its card, the same
  // To Claude Cloud as the Sent panel's (launchToCloud): the line is typed in a Terminal, never run for you.
  if (st.stage === 'sent') {
    const at = cloudCopied.get(t.id);
    const started = at ? btn('started', 'Started?', `Command ready at ${new Date(at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}. If you started it, the card moves on once the session pushes; click to copy again`).replace('card-start card-gh-btn', 'card-start card-gh-btn quiet') : '';
    return (started || btn('to-cloud', 'To Claude Cloud', toCloudTip())) + issue;
  }
  return issue;
}

export function bindGithubCardButtons(root) {
  root.querySelectorAll('.card-gh-btn').forEach(b => b.addEventListener('click', e => {
    e.stopPropagation();
    const t = state.tickets.find(x => x.id === b.dataset.id);
    if (t) ghAction(t, b.dataset.ghAction);
  }));
  root.querySelectorAll('.card-gh-dismiss').forEach(b => b.addEventListener('click', e => {
    e.stopPropagation();
    const t = state.tickets.find(x => x.id === b.dataset.id);
    if (t) dismissFinish(t, b);
  }));
  root.querySelectorAll('.card-gh-takeback').forEach(b => b.addEventListener('click', e => {
    e.stopPropagation();
    const t = state.tickets.find(x => x.id === b.dataset.id);
    if (t) takeBack(t, b);
  }));
}

function openUrl(url) { window.open(url, '_blank', 'noopener'); }

async function ghAction(t, action) {
  const p = ghParts(t), st = stageOf(t), pr = prOf(st);
  if (action === 'issue' && p) return openUrl(`https://github.com/${p.repo}/issues/${p.issue}`);
  if (action === 'pr' && p && pr) return openUrl(`https://github.com/${p.repo}/pull/${pr}`);
  if (action === 'import') return importResults(t, pr);
  if (action === 'merge') return checkAndMerge(t, wtMerge(t) ? '' : pr);
  if (action === 'open-pr' && p) return openPr(t, p, st);
  if (action === 'land') return continueHere(t, pr);
  if (action === 'close-here') return closeHere(t, pr);
  if (action === 'finish') return finishHere(t);
  if (action === 'wt-finish') return finishStep(t);
  if (action === 'to-cloud') return launchToCloud(t, msg => showToast(msg));
  if (action === 'test-close') return testAndClose(t);
  if (action === 'started') {
    const v = await openDialog({ title: `Start another cloud session for ${t.id}?`, body: `A cloud session may already be running for issue #${p ? p.issue : '?'}. Start another one?`, ok: 'Start another', cancel: 'Cancel' });
    if (!v || !v.ok) return;
    return launchToCloud(t, msg => showToast(msg));
  }
}

// ── Test & close (t-788f): the person's test of a merged Manual cloud ticket, recorded, then the close ────────────────────────────
const TC_BY_KEY = 'canon.testClose.by';
function testCloseForm() {
  const f = document.createElement('div'); f.className = 'gh-tc-form'; f.id = 'gh-tc-form';
  let by = ''; try { by = localStorage.getItem(TC_BY_KEY) || ''; } catch { /* no storage: start empty */ }
  f.innerHTML = `<label class="gh-tc-by">Tested by <input type="text" id="gh-tc-by" maxlength="80" autocomplete="name"></label>
    <div class="gh-tc-steps" id="gh-tc-steps" role="list"></div>
    <button type="button" id="gh-tc-add">Add a step</button>`;
  f.querySelector('#gh-tc-by').value = by;
  const list = f.querySelector('#gh-tc-steps');
  const addStep = () => {
    if (list.children.length >= 10) return;
    const n = list.children.length + 1;
    const row = document.createElement('div'); row.className = 'gh-tc-step'; row.setAttribute('role', 'listitem');
    row.innerHTML = `<input type="text" class="gh-tc-what" maxlength="200" aria-label="Step ${n}: what you tested" placeholder="What you tested">
      <label><input type="radio" name="gh-tc-r${n}" value="pass" checked> Pass</label>
      <label><input type="radio" name="gh-tc-r${n}" value="fail"> Fail</label>`;
    list.appendChild(row);
    f.querySelector('#gh-tc-add').disabled = list.children.length >= 10;
  };
  addStep();
  f.querySelector('#gh-tc-add').addEventListener('click', addStep);
  return f;
}
function testCloseValues(f) {
  const by = f.querySelector('#gh-tc-by').value.trim();
  const steps = [...f.querySelectorAll('.gh-tc-step')].map(r => ({ what: r.querySelector('.gh-tc-what').value.trim(), result: r.querySelector('input[type=radio]:checked').value }))
    .filter(s => s.what);
  const bad = !by ? 'Say who tested it.' : !steps.length ? 'Add at least one step you tested.'
    : steps.some(s => s.what.includes('|')) ? 'A step cannot contain |.' : '';
  return { by, steps, bad };
}
async function testAndClose(t) {
  const form = testCloseForm();
  const shown = openDialog({ title: `Test & close ${t.id}`, body: `The merged code is on this machine. Test it, then record each step you tested. Record and close keeps the record (sprint manual-qa) and, when every step passed, closes the ticket (sprint complete ${t.id}). A failed step is kept and the ticket stays open.`, ok: 'Record and close', cancel: 'Cancel' });
  // Record and close is offered only for a form the route accepts: a name, a step, no | (manual-qa's separator)
  const check = () => updateDialog({ okDisabled: !!testCloseValues(form).bad }, shown.gen);
  updateDialog({ table: form }, shown.gen); check();
  form.addEventListener('input', check); form.addEventListener('click', check);
  const v = await shown;
  if (!v || !v.ok) return;
  const { by, steps } = testCloseValues(form);
  try { localStorage.setItem(TC_BY_KEY, by); } catch { /* no storage: nothing remembered */ }
  const run = openDialog({ title: `Recording the test for ${t.id}…`, pre: 'Running sprint manual-qa…', cancel: 'Close', escape: false });
  let res;
  try { res = await postJSON(ghApi(t.id, 'test-close'), { by, steps }); }
  catch (e) { res = { ok: false, qa: { ok: false, output: String(e.message || e) } }; }
  const qaOk = !!(res.qa && res.qa.ok), failed = steps.some(s => s.result === 'fail');
  updateDialog({
    title: res.ok ? `${t.id} is closed` : failed && qaOk ? `Recorded; ${t.id} stays open` : `${t.id} was not closed`,
    body: res.ok ? 'Your test is recorded and the ticket is closed. Next: Commit and push, so the close is on origin too.'
      : failed && qaOk ? 'A step failed: it is recorded, and the ticket stays open. Fix it in a new sprint, then test again.'
      : 'Nothing was closed. The output says why.',
    pre: [(res.qa && res.qa.output) || '', (res.close && res.close.output) || ''].filter(Boolean).join('\n'), escape: true,
  }, run.gen);
  statusById.delete(t.id);
  await loadData();
}

// ── Continue here (t-c259, renamed t-6623): a cloud PR whose gates did not pass on its head is closed on this machine ──────────────
async function continueHere(t, pr, fix = false) {
  const head = pr ? `PR #${pr}'s` : 'the PR\'s';
  const ask = openDialog({
    title: fix ? `Fix ${t.id} here?` : `Continue ${t.id} here?`,
    body: `Creates a worktree on land/${t.id} at ${head} head and starts the ticket there.${fix ? ' Fix what failed, commit it there, and run sprint complete again.' : ' Run the evaluator and sprint complete in that worktree.'} Then Finish on the card removes the worktree. Nothing is pushed or merged.`,
    ok: 'Create worktree', cancel: 'Cancel',
  });
  if (!(await ask).ok) return;
  return landRun(t, { ...(pr ? { pr } : {}), ...(fix ? { fix: true } : {}) }, 'Preparing', 'Worktree ready');
}

// t-d0a5: the card cannot tell a stopped cloud session from one still working, so the confirm says when to use it.
async function closeHere(t, pr) {
  const head = pr ? `PR #${pr}'s` : 'the PR\'s';
  const ask = openDialog({
    title: `Close ${t.id} here?`,
    body: `Use this only once the cloud session has stopped: nothing came back from it (no results to import). Creates a worktree on land/${t.id} at ${head} head and starts the ticket there; run the close in that worktree, then Finish on the card removes it. Nothing is pushed or merged.`,
    ok: 'Create worktree', cancel: 'Cancel',
  });
  if (!(await ask).ok) return;
  return landRun(t, pr ? { pr } : {}, 'Preparing', 'Worktree ready');
}

async function finishHere(t) {
  const st = stageOf(t);
  const ask = openDialog({
    title: `Finish ${t.id}?`,
    body: `Removes the worktree at ${st.landed} and its land/${t.id} branch (the branch stays if it holds commits the PR does not). It needs sprint complete to have closed the ticket there with a passing verdict. Nothing is pushed or merged.`,
    ok: 'Finish', cancel: 'Cancel',
  });
  if (!(await ask).ok) return;
  return landRun(t, { finish: true }, 'Finishing', 'Closed here');
}

// t-92f2: the close of a cloud ticket on this machine, as numbered steps in the card's words; tkt's own output stays under a
// closed Details. merge: the base a conflicting PR must merge first. All text
// goes in as textContent: the path and the output come from tkt and git.
function closeStepsNode({ path = '', merge = '', fix = false, manual = false, id = '', raw = '' }) {
  const node = document.createElement('div'), ol = document.createElement('ol');
  node.className = 'gh-steps';
  const step = (...parts) => {
    const li = document.createElement('li');
    for (const p of parts) li.append(p);
    ol.append(li);
  };
  const code = text => Object.assign(document.createElement('code'), { className: 'gh-steps-path', textContent: text });
  if (merge) step(`In the worktree, merge ${merge} (git merge ${merge}), resolve the conflicting files, commit, and push the branch to the PR.`);
  if (path) step('Open a session in the worktree: Resume on the card, or a terminal at', code(path));
  else step('Open a session in the worktree: Resume on the card.');
  if (fix) step('Fix what failed there, commit it, and push it to the PR branch.');
  // t-7d84: a Manual ticket's close needs the person's own test on record first (the VM run: sprint complete refused without it)
  if (manual) step('Test the change yourself, then tell the agent the result so it records it:', code(`sprint manual-qa ${id}`));
  step('Ask the agent to run sprint complete: it runs the evaluator there and closes the ticket.');
  step('Press Finish on the card: it removes the worktree.');
  step('Press Check & merge.');
  node.append(ol);
  if (raw) {
    const det = document.createElement('details'), sum = document.createElement('summary'), pre = document.createElement('pre');
    sum.textContent = 'Details'; pre.className = 'gh-dialog-pre'; pre.textContent = raw;
    det.append(sum, pre); node.append(det);
  }
  return node;
}

async function landRun(t, body, doing, done) {
  // t-acb7: the run is a one-step job on the shared runner (progress, the step, tkt's output under Details); a successful Continue here
  // then swaps in its own numbered steps (the path and what to do next), which already fold the same output.
  const run = openDialog({ title: `${doing} ${t.id}…`, cancel: 'Close', escape: false });
  let res;
  const out = await runSteps({ steps: [{ title: 'Run tkt land', run: async () => {
    try { res = await postJSON(ghApi(t.id, 'land'), body); }
    catch (e) { res = { ok: false, output: String(e.message || e) }; }
    return { ok: !!res.ok, detail: res.output || '' };
  } }] }, { update: st => updateDialog({ table: stepsNode(st) }, run.gen), ask: async () => true, stopped: () => false });
  if (res.ok && !body.finish) {
    const text = res.output || '';
    const path = (text.match(/^\s*worktree: (.+?)(?: \(branch [^)]*\))?\s*$/m) || [])[1] || '';
    const merge = (text.match(/git merge (origin\/\S+?),? /) || [])[1] || '';
    updateDialog({ title: done, body: '', pre: '', table: closeStepsNode({ path, merge, fix: !!body.fix, manual: String(t.manual) === 'true', id: t.id, raw: text }), escape: true }, run.gen);
  } else updateDialog({ title: res.ok ? done : 'Nothing was changed', body: '', pre: '', table: stepsNode(out), escape: true }, run.gen);
  statusById.delete(t.id);
  await loadData();
}

// ── Create PR (t-24b1, label t-9955): a session pushed its branch and stopped short of a PR ─────────────────────────────────────────
async function openPr(t, p, st) {
  const ask = openDialog({
    title: `Create a PR for ${t.id}?`,
    body: `Opens a pull request on ${p.repo} from ${st.branch} into its default branch, with "Fixes #${p.issue}", so Import results and Check & merge can find it.`,
    ok: 'Create PR', cancel: 'Cancel',
  });
  if (!(await ask).ok) return;
  const run = openDialog({ title: `Creating a PR for ${t.id}…`, pre: 'Running tkt open-pr…', cancel: 'Close', escape: false });
  let res;
  try { res = await postJSON(ghApi(t.id, 'open-pr'), {}); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  updateDialog({ title: res.ok ? 'PR created' : 'No PR created', body: res.ok ? '' : 'Nothing was created on GitHub.', pre: res.output || '', escape: true }, run.gen);
  statusById.delete(t.id);
  await pollGithub(true);
}

// ── Status polling ──────────────────────────────────────────────────────────────────────────────────────────────────
async function fetchStatus(t) {
  try {
    const res = await getJSON(ghApi(t.id, 'status'));
    statusById.set(t.id, res);
  } catch (e) {
    statusById.set(t.id, { ok: false, output: String(e.message || e) });
  }
}
export async function pollGithub(force) {
  if (boardHidden() && !force) return;   // nothing changes on screen while the page, or this Cockpit tab (t-c21a), is hidden
  const out = (state.tickets || []).filter(ghOut);
  if (!out.length) return;
  await Promise.all(out.map(fetchStatus));
  render();
}
// The cards that wait on the cloud (sent, or a branch with no PR yet) are asked sooner than the 2-minute tick: that is when the first push shows.
async function pollWaiting() {
  if (boardHidden()) return;
  const waiting = (state.tickets || []).filter(t => ghOut(t) && ['sent', 'branch'].includes(stageOf(t).stage));
  if (!waiting.length) return;
  await Promise.all(waiting.map(fetchStatus));
  render();
}
// A card that just appeared out on GitHub gets its stage at once, not at the next 2-minute tick.
export function ensureGithubStatus() {
  const missing = (state.tickets || []).filter(t => ghOut(t) && !statusById.has(t.id));
  if (!missing.length) return;
  missing.forEach(t => statusById.set(t.id, { pending: true }));
  Promise.all(missing.map(fetchStatus)).then(render);
}

// ── The dialog (#gh-dialog): a title, text or output, an optional checkbox, up to two buttons ───────────────────────
function dialog() {
  return {
    el: document.getElementById('gh-dialog'),
    title: document.getElementById('gh-dialog-title'),
    body: document.getElementById('gh-dialog-body'),
    pre: document.getElementById('gh-dialog-pre'),
    table: document.getElementById('gh-dialog-table'),
    check: document.getElementById('gh-dialog-check'),
    checkLabel: document.getElementById('gh-dialog-check-label'),
    auto: document.getElementById('gh-dialog-auto'),
    autoLabel: document.getElementById('gh-dialog-auto-label'),
    ok: document.getElementById('gh-dialog-ok'),
    cancel: document.getElementById('gh-dialog-cancel'),
    box: document.getElementById('gh-dialog-box'),
  };
}
let dlgClose = null;
let dlgGen = 0;          // which openDialog() the dialog shows: a late answer for an older one must not fill it
let dlgEscape = true;    // t-e523: while a step runs, Escape does nothing; only the dialog's own buttons close it
let dlgFollow = true;    // the log follows new output until the user scrolls up, and again once they scroll back down
let dlgReturn = null;    // where focus goes back to when the dialog closes
let dlgAsk = null;       // t-7329: an ask shown inside the open panel: its resolver; OK and Cancel answer it and leave the panel open
let dlgStop = null;      // t-7329: what Stop does while a merge runs (the panel stays open and shows how the job ends)
// Returns a promise of the choice; .gen is this dialog's number for updateDialog.
export function openDialog({ title, body = '', pre = '', check = '', ok = '', cancel = 'Close', escape = true }) {
  const d = dialog();
  if (!d.el.classList.contains('open')) { dlgReturn = document.activeElement; resetPanelDrag(d.box); resetPanelResize(d.box); }
  answerAsk(false); dlgStop = null;
  const gen = ++dlgGen;
  dlgEscape = escape;
  dlgFollow = true;
  d.title.textContent = title;
  d.body.textContent = body;
  d.pre.textContent = oneProgressLine(pre); d.pre.hidden = !pre; d.pre.scrollTop = d.pre.scrollHeight;
  d.table.replaceChildren(); d.table.hidden = true;   // a table belongs to one dialog: the next one starts without it
  d.check.checked = false; d.checkLabel.hidden = !check;
  d.autoLabel.hidden = true;   // t-7329: only Check & merge offers it (it shows the panel again)
  d.checkLabel.querySelector('span').textContent = check;
  d.ok.textContent = ok; d.ok.hidden = !ok; d.ok.disabled = false;
  setCancel(d, cancel);
  d.el.classList.add('open');
  const done = new Promise(resolve => {
    dlgClose = v => {
      answerAsk(false); dlgStop = null;
      d.el.classList.remove('open'); dlgClose = null; resolve(v);
      const back = dlgReturn; dlgReturn = null;
      if (back && back.isConnected && typeof back.focus === 'function') back.focus();
    };
    d.ok.onclick = () => dlgAsk ? answerAsk(true) : dlgClose && dlgClose({ ok: true, checked: d.check.checked, issues: [...d.table.querySelectorAll('input[type=checkbox]:checked')].map(b => +b.dataset.issue) });
    d.cancel.onclick = () => dlgAsk ? answerAsk(false) : dlgStop ? dlgStop() : dlgClose && dlgClose({ ok: false });
  });
  (d.ok.hidden ? d.cancel : d.ok).focus();
  done.gen = gen;
  return done;
}
// t-7329: an ask INSIDE the open panel (the one confirm of a multi-step job): the panel stays open, OK resolves true, Cancel false.
function answerAsk(v) { const a = dlgAsk; dlgAsk = null; if (a) a(v); }
function panelAsk(gen, text, ok, cancel = 'Cancel') {
  return new Promise(resolve => {
    if (!dlgClose || gen !== dlgGen) return resolve(false);   // the person closed the panel meanwhile: that is a No
    answerAsk(false);
    dlgAsk = resolve;
    updateDialog({ body: text, ok, cancel, escape: true }, gen);
  });
}
function closePanel(gen) { if (dlgClose && gen === dlgGen) dlgClose({ ok: false }); }
// The runner's ui for panel number gen: the cards go in the table slot, the ask is in-panel, and nothing stops a run between steps.
function panelUi(gen) {
  return { update: st => updateDialog({ table: stepsNode(st) }, gen), ask: (text, o) => panelAsk(gen, text, (o && o.ok) || 'Continue'), stopped: () => false };
}
// Changes the dialog only while it still shows dialog number gen (any when gen is omitted and one is open).
function updateDialog(fields, gen) {
  if (!dlgClose || (gen !== undefined && gen !== dlgGen)) return;
  const d = dialog();
  if ('title' in fields) d.title.textContent = fields.title;
  if ('body' in fields) d.body.textContent = fields.body;
  if ('pre' in fields) { d.pre.textContent = oneProgressLine(fields.pre); d.pre.hidden = !fields.pre; if (dlgFollow) d.pre.scrollTop = d.pre.scrollHeight; }
  if ('ok' in fields) {
    d.ok.textContent = fields.ok; d.ok.hidden = !fields.ok;
    if (fields.ok) d.ok.focus(); else if (document.activeElement === d.ok || !d.el.contains(document.activeElement)) d.cancel.focus();
  }
  if ('table' in fields) { keepFocus(d.table, () => d.table.replaceChildren(...(fields.table ? [fields.table] : []))); d.table.hidden = !fields.table; }
  if ('okLabel' in fields) d.ok.textContent = fields.okLabel;   // a new label only: focus stays where the user is (a Space on a checkbox must not land on Create)
  if ('okDisabled' in fields) d.ok.disabled = fields.okDisabled;
  if ('cancel' in fields) setCancel(d, fields.cancel);
  if ('escape' in fields) dlgEscape = fields.escape;
}
// Stop ends a running step and is then the dialog's main action (fills red on hover); Close and Cancel only close it
// (red outline on hover). buttons.css, t-e523.
function setCancel(d, label) {
  d.cancel.textContent = label;
  d.cancel.classList.toggle('b-danger-main', label === 'Stop');
  d.cancel.classList.toggle('b-close', label !== 'Stop');
}
// merge-pr prints "running …" once, then again with the time every few seconds; the dialog shows only the newest of a
// run of them (t-e523).
const PROGRESS = /^merge(-pr)?: running .*…/;
function oneProgressLine(text) {
  const lines = String(text).split('\n');
  return lines.filter((l, i) => !(PROGRESS.test(l) && PROGRESS.test(lines[i + 1] || ''))).join('\n');
}

// ── Import results ──────────────────────────────────────────────────────────────────────────────────────────────────
// t-7329: one panel (the shared steps runner): Import (the one POST), then the steps that read what came back. tkt prints everything at
// once, so the cards are filled from the one response; nothing here pretends to be live. Every text below goes in through stepsNode's textContent.
const DOC_FILE = /^[\w.-]+\.md$/;
function parseImport(out) {
  const o = String(out || '');
  const cnt = o.match(/^import-results: (\d+) files into \S+ \((\d+) local files kept/m) || [];
  const names = ((o.match(/^ {2}files: (.*)$/m) || [])[1] || '').split(', ').filter(Boolean);
  const more = names.length && /^… and \d+ more$/.test(names[names.length - 1]) ? names.pop() : '';
  const st = o.match(/^ {2}status: (\S+)(.*)$/m) || [];
  const ev = o.match(/^ {2}evaluator: (.+?) {2}graded-head: (\S+)/m) || [];
  const head = (o.match(/^ {2}(PR #\d+ head .+)$/m) || [])[1] || '';
  const evidence = [...o.matchAll(/^ {2}evidence ran on: (.+)$/gm)].map(m => m[1]);
  return { landed: !!cnt[1], n: cnt[1] || '', kept: cnt[2] || '0', names, more, status: st[1] || '', statusNote: (st[2] || '').trim(), verdict: ev[1] || '', graded: ev[2] || '', head, evidence };
}

async function importResults(t, pr) {
  const sg = stageOf(t), failing = sg.results_verdict === 'fail', unbound = sg.results_unbound === true;   // t-a1f8 / t-783c: an unbound gate is not a failed evaluation
  const shown = openDialog({ title: failing ? (unbound ? `Import ${t.id}'s results?` : `Import failing results for ${t.id}?`) : `Importing results for ${t.id}…`, cancel: 'Cancel', escape: false });
  const gen = shown.gen;
  let res = { ok: false, output: '' }, p = parseImport('');
  // Open file: the ticket's own doc in the board's ticket view (the doc list names it `<id>/<file>`); no such doc after the import just opens the ticket
  const open = file => () => {
    closePanel(gen); openModal(t.id);
    const cur = state.tickets.find(x => x.id === t.id) || t, doc = (cur.docs || []).find(d => d.file === file || String(d.file).endsWith(`/${file}`));
    if (doc) { activateDoc(cur, doc.file); renderModalDocs(cur); renderModalBody(cur); }
  };
  const out = await runSteps({
    confirmWith: () => ({
      text: unbound
        ? 'The cloud evaluator could not bind: the cloud checkout has no sprint skills (no eval.md), so it graded nothing. Asking the cloud session to run it again will not help. Import the results, then Continue here: the evaluator on this machine binds and is the one that counts.'
        : 'The cloud evaluator failed on these results. Usually you ask the cloud session to fix it and run its evaluator again, then import. Importing now brings the failing report here; the card then offers Continue here to finish the close on this machine.',
      ok: unbound ? 'Import' : 'Import anyway',
    }),
    steps: [
      { title: 'Import', confirm: failing, run: async () => {
        updateDialog({ title: `Importing results for ${t.id}…`, body: '', cancel: 'Close' }, gen);
        try { res = await postJSON(ghApi(t.id, 'import'), pr ? { pr } : {}); }
        catch (e) { res = { ok: false, output: String(e.message || e) }; }
        p = parseImport(res.output);
        return { ok: res.ok || p.landed, mark: res.ok ? undefined : 'failed', detail: res.output || '', expanded: !res.ok,
          subtitle: res.ok ? 'tkt import-results finished' : (refusalReason(res.output) || 'Import refused') };
      } },
      { title: 'Files', run: async () => ({ ok: true,
        subtitle: p.landed ? `${p.n} files, ${p.kept} local kept in .before-import` : 'no files came back',
        items: [...p.names.map(n => ({ title: n, status: 'done', action: DOC_FILE.test(n) && n !== 'ticket.md' ? { label: 'Open file', run: open(n) } : null })),
          ...(p.more ? [{ title: p.more, status: 'done' }] : [])] }) },
      { title: 'Ticket status', run: async () => p.status === 'closed' ? { ok: true, subtitle: 'closed' }
        : { ok: true, warn: true, subtitle: `${p.status || 'unknown'}${p.statusNote ? ` ${p.statusNote}` : ''}` } },
      { title: 'Evaluator', run: async () => {
        const g = p.graded && p.graded !== 'none' ? ` · graded-head ${p.graded}` : '';
        if (p.verdict === 'pass') return { ok: true, subtitle: `pass${g}` };
        if (p.verdict === 'fail') return unbound
          ? { ok: true, warn: true, subtitle: 'could not bind: the cloud checkout had no sprint skills, so it graded nothing' }
          : { ok: true, mark: 'failed', subtitle: `the cloud evaluator failed${g}` };
        return { ok: true, warn: true, subtitle: p.verdict || 'no eval-report.md' };
      } },
      { title: 'PR head', skip: () => !pr, run: async () => {
        if (!p.head) return { ok: true, warn: true, subtitle: 'not checked' };
        if (/does NOT match/.test(p.head)) return { ok: true, mark: 'failed', subtitle: p.head };
        return /graded-head/.test(p.head) ? { ok: true, subtitle: p.head } : { ok: true, warn: true, subtitle: p.head };
      } },
      { title: 'Evidence', run: async () => ({ ok: true, subtitle: p.evidence.length ? `ran on ${p.evidence.length} other machine${p.evidence.length === 1 ? '' : 's'}` : 'nothing recorded from another machine',
        items: p.evidence.map(e => ({ title: e, status: 'done' })) }) },
    ],
  }, panelUi(gen));
  if (out.status === 'cancelled') { closePanel(gen); return; }
  const text = res.output || '';
  const noVerdict = /no eval-report\.md|graded-head: none|NOT match graded-head/.test(text);
  const fixCmd = (text.match(/next: (tkt land [\w-]+ --pr \d+ --fix)/) || [])[1] || '';   // t-75f5: a cloud-closed ticket with a mismatched head: `land` needs --fix
  const didNotClose = res.ok && !fixCmd && /expected closed: the cloud sprint did not finish|^\s*next: tkt land [\w-]+( --pr \d+)?\s*$/m.test(text);   // t-92f2
  const moved = !res.ok && !fixCmd && (text.match(/since then it changes: ([^\n]+)/) || [])[1];   // t-7d84: the PR's head moved after its grade
  const head = pr ? `PR #${pr}'s` : 'the PR\'s';
  const landNote = `Creates a worktree on land/${t.id} at ${head} head and starts the ticket there. Run the evaluator and sprint complete in that worktree. Then Finish on the card removes the worktree. Nothing is pushed or merged.`;
  let title, body, primary = null;
  if (didNotClose) { title = 'Imported; the cloud sprint did not close'; body = `Close it on this machine. ${landNote}`; primary = { label: 'Continue here', run: () => landRun(t, pr ? { pr } : {}, 'Preparing', 'Worktree ready') }; }
  else if (moved) { title = 'Imported; the PR changed after its grade'; body = `${moved} changed after the cloud's evaluator graded it, so there is nothing to merge yet. Close it on this machine. ${landNote}`; primary = { label: 'Continue here', run: () => landRun(t, pr ? { pr } : {}, 'Preparing', 'Worktree ready') }; }
  else if (res.ok) {
    // t-7329: nothing needs the person (every card Completed or Skipped): carry straight on into Check & merge in this panel, whose one ask is the only stop.
    // A card that Needs you or Failed (a failed or unbound evaluator, a head that was not checked) keeps the button, so the person looks first.
    const clean = out.steps.every(s => s.status === 'done' || s.status === 'skipped');
    const go = () => checkAndMerge(state.tickets.find(x => x.id === t.id) || t, wtMerge(t) ? '' : pr, gen, `${p.n} files imported; evaluator ${p.verdict || 'none'}`);
    if (clean) { statusById.delete(t.id); await loadData(); return go(); }
    title = `Results are back in .tickets/${t.id}/`; body = 'Look at the cards marked Needs you or Failed, then: Check & merge.'; primary = { label: 'Check & merge', run: go };
  }
  else if (fixCmd) { title = 'Imported, but the cloud sprint did not close'; body = `The cloud closed this ticket, but the PR\'s head is not the commit its evaluator graded, so Check & merge is not offered. Close it again on this machine: ${fixCmd}. It makes a worktree at the PR\'s head to grade and close in (docs/setup.md › Claude cloud sessions).`; primary = { label: 'Fix here', run: () => landRun(t, { ...(pr ? { pr } : {}), fix: true }, 'Preparing', 'Worktree ready') }; }
  else if (noVerdict) { title = 'Imported, but the cloud sprint did not close'; body = `There is no passing evaluator verdict on the PR\'s head, so there is nothing to merge yet. Finish the close on this machine (docs/setup.md › Claude cloud sessions). ${landNote}`; primary = { label: 'Continue here', run: () => landRun(t, pr ? { pr } : {}, 'Preparing', 'Worktree ready') }; }
  else { title = 'Import failed'; body = 'Nothing was changed.'; }
  statusById.delete(t.id);
  updateDialog({ title, body, ok: '', cancel: 'Close', escape: true }, gen);
  const ask = primary ? panelAsk(gen, body, primary.label, 'Close') : null;
  await loadData();
  if (!ask) return;
  if (!(await ask)) { closePanel(gen); return; }
  return primary.run();
}

// ── Check & merge ───────────────────────────────────────────────────────────────────────────────────────────────────
// t-a463: the one line that says WHY, shown above the log (a long log tail buries it). Prefers the line that names the refusal.
function refusalReason(out) {
  const lines = String(out || '').split('\n').map(s => s.trim()).filter(Boolean);
  const hit = lines.find(s => /is a draft|GitHub refused|gh could not merge|failed on .* \+ |cannot merge cleanly|not open|blocked by|comes from a fork|not the commit the evaluator graded|does not merge into|already (merged|in )|not closed|uncommitted changes|is unchanged|moved while/.test(s)) || lines[0] || '';
  return hit.replace(/^merge(-pr)?:\s*/, '');
}
// t-41ff: merge-pr's "Local <branch>:" line (or t-e7fb's "The PR is merged on GitHub, but local <branch> was not updated" refusal) and the indented lines under it (the files that stopped the update, the next step).
function localMainNote(out) {
  const lines = String(out || '').split('\n');
  const i = lines.findIndex(s => /^(Local [^:]+: |The PR is merged on GitHub, but local )/.test(s));   // t-e7fb: the refusal's first line is now plain words
  if (i < 0) return '';
  const rest = [];
  for (const s of lines.slice(i + 1)) { if (!/^ {2}\S/.test(s)) break; rest.push(s.trim()); }
  return [lines[i], ...rest].join(' ');
}
const isDraftRefusal = out => /is a draft; GitHub will not merge it|is a draft: run gh pr ready/.test(out || '');
// A cloud PR is always opened as a draft and GitHub will not merge one: the dialog's button marks it ready (the click is the consent; tkt
// pr-ready re-checks that it is this ticket's own open same-repo draft; gh pr ready --undo reverses it), then runs Check & merge again.
async function markReady(t, pr, panel) {
  const shown = panel !== undefined && dlgClose && panel === dlgGen ? { gen: panel } : openDialog({ title: `Marking ${t.id}'s PR ready…`, body: 'Running tkt pr-ready.', cancel: 'Close', escape: false });
  if (shown.gen === panel) updateDialog({ title: `Marking ${t.id}'s PR ready…`, body: 'Running tkt pr-ready.', pre: '', ok: '', cancel: 'Close', escape: false }, panel);
  let res;
  try { res = await postJSON(ghApi(t.id, 'ready'), pr ? { pr } : {}); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  if (!res.ok) { updateDialog({ title: 'Could not mark it ready', body: 'Nothing was changed.', pre: res.output || '', escape: true }, shown.gen); return; }
  updateDialog({ title: 'Marked ready', body: 'Checking it again…', pre: res.output || '', escape: false }, shown.gen);
  await checkAndMerge(t, pr, shown.gen);
}

// t-2906: the words a merge's dialogs use: a worktree ticket's branch ("feat/x", merged into main here) or a PR.
function mergeWords(t, pr) {
  const wm = wtMerge(t);
  return wm ? { wt: true, kind: 'branch', name: wm.branch, into: wm.into || '' } : { wt: false, kind: 'PR', name: pr ? `PR #${pr}` : '', into: '' };
}
const nextLine = out => ((String(out || '').match(/^next: (.+)$/m) || [])[1] || '').trim();

// t-7329: Check & merge in the same panel. `Check` is read-only (it runs none of the PR's code and changes nothing), so it runs BEFORE the one ask;
// the ask is built from what it found. Everything that changes anything (Mark ready, the merge) comes after the click. A draft PR is a normal
// path here: its ask names Mark ready and the merge together. panel: the gen of an open panel to continue in (Import results hands it over).
async function checkAndMerge(t, pr, panel, lead = '') {
  const prQ = pr ? `?pr=${encodeURIComponent(pr)}` : '';
  const prB = pr ? { pr } : {};
  const w = mergeWords(t, pr);
  const reopen = mergeById.get(t.id)?.status === 'running';   // t-89b1: the card's button reopens a merge still running
  const mirrors = (statusById.get(t.id)?.status?.mirrors || []).filter(m => typeof m === 'string' && m);
  const head = `Check & merge${w.name ? ` ${w.name}` : ''}${w.into ? ` into ${w.into}` : ''}`;
  let gen;
  if (panel !== undefined && dlgClose && panel === dlgGen) { gen = panel; updateDialog({ title: reopen ? `Checking & merging ${t.id}` : head, body: '', pre: '', ok: '', cancel: 'Cancel', escape: false }, gen); }
  else gen = openDialog({ title: reopen ? `Checking & merging ${t.id}` : head, cancel: 'Cancel', escape: false }).gen;
  if (!reopen) updateDialog({ body: `Running the checks that run none of the ${w.kind}'s code…` }, gen);
  // t-7329: unchecked by default (the one ask stays). Checked: a clean check on a PR that is not a draft and has no test command (so none of its
  // code runs here) merges without the ask; a draft, a refusal or a test command still asks. Read at the ask, so ticking it during the check counts.
  const dl = dialog();
  if (!reopen) {
    dl.autoLabel.hidden = false;
    try { dl.auto.checked = localStorage.getItem(AUTO_MERGE_KEY) === '1'; } catch { dl.auto.checked = false; }
    dl.auto.onchange = () => { try { localStorage.setItem(AUTO_MERGE_KEY, dl.auto.checked ? '1' : '0'); } catch { /* no storage: this panel only */ } };
  }
  const S = { chk: null, draft: false, st: null, merged: false, started: false };
  const readCheck = async () => {
    try { return await getJSON(ghApi(t.id, 'merge-check') + prQ); }
    catch (e) { return { ok: false, output: String(e.message || e) }; }
  };
  const steps = [];
  if (!reopen && lead) steps.push({ title: 'Import results', readonly: true, run: async () => ({ ok: true, subtitle: lead }) });   // t-7329: a clean import carried on into this job: its card stays at the top
  if (!reopen) steps.push(
    { title: 'Check', readonly: true, run: async () => {
      S.chk = await readCheck();
      updateDialog({ pre: S.chk.output || '' }, gen);
      if (!S.chk.ok) {
        if (!w.wt && isDraftRefusal(S.chk.output)) { S.draft = true; return { ok: true, warn: true, subtitle: `PR #${pr} is a draft: it is marked ready after your confirm` }; }
        return { ok: false, subtitle: (refusalReason(S.chk.output) || 'Not mergeable here').replace(/[.:\s]+$/, '') };
      }
      return { ok: true, subtitle: `The ${w.kind} can be merged; nothing was run` };
    } },
    { title: pr ? `Mark PR #${pr} ready` : 'Mark ready', confirm: true, skip: () => !S.draft, run: async () => {
      let res; try { res = await postJSON(ghApi(t.id, 'ready'), prB); } catch (e) { res = { ok: false, output: String(e.message || e) }; }
      updateDialog({ pre: res.output || '' }, gen);
      return { ok: !!res.ok, subtitle: res.ok ? `PR #${pr} is ready; gh pr ready --undo ${pr} reverses it` : 'Could not mark it ready' };
    } },
    { title: 'Check again', skip: () => !S.draft, run: async () => {
      S.chk = await readCheck();
      updateDialog({ pre: S.chk.output || '' }, gen);
      return { ok: !!S.chk.ok, subtitle: S.chk.ok ? `The PR can be merged; nothing was run` : `${(refusalReason(S.chk.output) || 'Not mergeable here').replace(/[.:\s]+$/, '')}. PR #${pr} is now marked ready; gh pr ready --undo ${pr} reverses it` };
    } },
  );
  steps.push({ title: 'Run tests & merge', confirm: !reopen, run: async ctx => {
    if (!reopen) {
      // t-89b1: the card's Check & merge button spins until the board has started the merge
      const mb = document.querySelector(`.card-gh-btn[data-id="${CSS.escape(t.id)}"][data-gh-action="merge"]`);
      try { await withBusy(mb, 'Merging…', () => postJSON(ghApi(t.id, 'merge'), prB)); }
      catch (e) { showToast(`Could not start the merge: ${e.message || e}`, 'block'); return { ok: false, subtitle: 'Could not start the merge', detail: String(e.message || e) }; }
    }
    S.started = true;
    dl.autoLabel.hidden = true;
    updateDialog({ body: `Running the tests on the base branch + ${w.kind}…`, ok: '', cancel: 'Stop', escape: false }, gen);
    dlgStop = () => { stopMerge(t); closePanel(gen); };   // t-e523: Stop asks the job to stop and closes the panel; the card keeps following the job
    for (let lost = 0; ;) {
      let st;
      try { st = await getJSON(ghApi(t.id, 'merge')); } catch { st = null; }
      if (!st && ++lost >= MERGE_LOST_POLLS) { dlgStop = null; S.lost = true; return { ok: false, subtitle: 'Lost contact' }; }
      if (st) {
        lost = 0;
        mergeById.set(t.id, st);
        // t-f9b1: past GitHub's merge, a stalled local update must not read as a merge still to come (the Windows VM, 2026-11-19)
        const ghDone = !w.wt && /^Merged PR #\d+ into /m.test(st.output || '');
        if (st.status === 'running') {
          ctx.set({ subtitle: ghDone ? `Merged on GitHub; updating your local branch… ${mmss(st.elapsed)}` : `Running… ${mmss(st.elapsed)}` });
          updateDialog({ pre: st.output || '', body: ghDone ? `Merged on GitHub; updating your local branch… ${mmss(st.elapsed)}. If this stays, Stop is safe: then run git pull origin, then tkt merge-pr ${t.id}, in the Terminal.` : `Running… ${mmss(st.elapsed)}` }, gen);
        }
        render();
        if (st.status !== 'running') break;
      }
      await new Promise(r => setTimeout(r, MERGE_POLL_MS));
    }
    dlgStop = null;
    S.st = mergeById.get(t.id); mergeById.delete(t.id);
    const out = S.st && S.st.output || '';
    S.merged = !!(S.st && S.st.exit_code === 0 && /^Merged (PR #\d+|\S+) into /m.test(out));
    S.finishOffer = S.merged && w.wt && out.includes('tkt finish');   // t-607a: tkt merge's Next line names the Finish step
    S.stalled = !S.merged && !w.wt && /^Merged PR #\d+ into /m.test(out);   // t-f9b1: GitHub merged it, the local update did not finish
    updateDialog({ pre: S.finishOffer ? out.replace(/^next: tkt finish .*\n?/m, '') : out }, gen);
    return { ok: S.merged, subtitle: S.merged ? 'Merged' : S.stalled ? 'Merged on GitHub; the local branch was not updated' : (refusalReason(out) || 'Not merged') };
  } });
  const out = await runSteps({
    steps,
    // the verdict is tkt's own LAST line (the check returns right after it); the lines above carry the PR's text (titles, file names, docs), which can say anything
    auto: () => dl.auto.checked && !S.draft && !!S.chk && S.chk.ok && /^\S+: ready: no test command \(pass --test\); would merge /.test(String(S.chk.output || '').trimEnd().split('\n').pop()),
    confirmWith: () => {
      if (S.draft) return { text: `PR #${pr} is a draft, and GitHub will not merge a draft. This marks PR #${pr} ready (gh pr ready --undo ${pr} reverses it), checks it again, then runs its tests on this machine and merges it. Nothing from the PR runs before you press the button.`, ok: 'Mark ready & merge' };
      const o = String(S.chk.output || '');
      // t-7c89: informational only; the merge works the same.
      const ahead = (o.match(/local (\S+) has (\d+) commits? that aren't on GitHub/) || []);
      const aheadNote = ahead[2] ? ` Your local ${ahead[1]} has ${ahead[2]} commit${ahead[2] === '1' ? '' : 's'} that aren't on GitHub. This merge tests and merges the PR without ${ahead[2] === '1' ? 'it' : 'them'}; afterwards, run git pull (or push first).` : '';
      const into = w.wt ? (o.match(/^merge: into (\S+)/m) || [])[1] || '' : '';
      if (into) updateDialog({ title: `Check & merge ${w.name} into ${into}` }, gen);   // t-607a: the target is the check report's `merge: into <branch>` line (tkt's choice)
      return { text: `Running the tests runs the ${w.kind}'s code on this machine. Nothing from the ${w.kind} runs before you press the button.${aheadNote}`,
        ok: `${/no test command/.test(o) ? 'Merge (no tests)' : 'Run tests & merge'}${into ? ` into ${into}` : ''}` };   // t-2560
    },
  }, panelUi(gen));
  updateDialog({ cancel: 'Close' }, gen);
  if (out.status === 'cancelled') { closePanel(gen); return; }
  const bad = out.steps.find(s => s.status === 'failed');
  const outTxt = S.st ? S.st.output || '' : '';
  let body, offer = null;
  if (out.status === 'done' || (bad && S.started)) {
    // t-24b1: merge-pr fast-forwards local main itself (its last line says how); the canon.mirror remotes are offered here, named, and pushed only on this click.
    const merged = S.merged, local = merged ? localMainNote(outTxt) : '';
    const pushOffer = !S.finishOffer && merged && mirrors.length ? `Push main to ${mirrors.join(', ')}` : '';
    const suiteFailed = !merged && /failed on .* \+ PR #\d+/.test(outTxt);   // t-6623: the suite failed on the base + PR here: the PR can be fixed in a worktree
    const draftRefused = !merged && isDraftRefusal(outTxt);   // t-a463
    if (S.lost) body = 'The board stopped hearing about this merge. It may still be running: check the ticket in a few minutes.';
    else if (S.stalled) body = `The PR is merged on GitHub, but your local branch was not updated here. In the Terminal run git pull origin, then tkt merge-pr ${t.id} (it records the merge).`;
    else if (merged) body = `${w.wt ? `${w.name} is merged into ${(outTxt.match(/^Merged \S+ into (\S+) /m) || [])[1] || 'main'} here.${S.finishOffer ? ' Next: Finish pushes it to origin and resets the worktree, each after its own confirmation.' : nextLine(outTxt) ? ` Next: ${nextLine(outTxt).replace(/[.\s]+$/, '')}.` : ''}` : 'The PR is merged and the issue closed by its Fixes line.'}${local ? ` ${local}` : ''}${pushOffer ? ` Also push main to ${mirrors.join(', ')} (git config canon.mirror)?` : ''}`;
    else body = `${(refusalReason(outTxt) || 'Not merged').replace(/[.:\s]+$/, '')}. ${w.wt ? 'Nothing was merged; main is unchanged.' : 'Nothing changed on GitHub.'} See the output.`;
    if (S.stalled || S.lost) offer = null;
    else if (S.finishOffer) offer = { label: 'Finish…', run: () => finishStep(t, (outTxt.match(/^Merged \S+ into (\S+) /m) || [])[1]) };
    else if (pushOffer) offer = { label: pushOffer, run: () => pushMain(mirrors) };
    else if (draftRefused) offer = { label: 'Mark ready', run: () => markReady(t, pr, gen) };
    else if (suiteFailed) offer = { label: 'Fix here', run: () => continueHere(t, pr, true) };
    updateDialog({ title: S.lost ? 'Lost contact' : S.stalled ? 'Merged on GitHub' : merged ? 'Merged' : 'Not merged' }, gen);
  } else if (bad) {
    // the check or the ready step refused: nothing was merged. t-ca00: merge-pr names the conflicting files; the way out is the worktree fix the suite-failure case already offers.
    const chkOut = (S.chk && S.chk.output) || '';
    const conflict = !w.wt && /mergeable: CONFLICTING/.test(chkOut);   // only a real conflict: BEHIND, UNKNOWN or UNSTABLE refusals keep only Close
    const files = (chkOut.match(/conflicts in: (.+)/) || [])[1];
    const wtNext = w.wt ? nextLine(chkOut) : '';   // t-2906: a worktree branch's way out is in the worktree, said in words
    body = `${bad.subtitle}.${(conflict || w.wt) && files ? ` Conflicts in: ${files.trim()}.` : ''}${wtNext ? ` Next: ${wtNext.replace(/[.\s]+$/, '')}.` : ''} ${bad.title === 'Check' ? 'Nothing was run or changed.' : ''}`.trim();
    if (conflict) offer = { label: 'Fix here', run: () => continueHere(t, pr, true) };
    updateDialog({ title: 'Not merged' }, gen);
  }
  statusById.delete(t.id);
  const wait = offer ? panelAsk(gen, body, offer.label, 'Close') : (updateDialog({ body, ok: '', escape: true }, gen), null);
  await loadData();
  if (!wait) return;
  if (!(await wait)) { closePanel(gen); return; }
  return offer.run();
}

// t-607a: the Finish step after a worktree merge. Each action is its own dialog with its own button (the confirm); what is
// left comes from tkt finish --check (finish-check), so a push that was done by hand is not offered again. Nothing is forced.
const finishDone = (out, which) => new RegExp(`^finish: ${which}: .*(already on origin|nothing to reset)`, 'm').test(out || '');
export async function finishStep(t, target) {
  const into = target || (t.finish && t.finish.into) || 'the default branch';
  for (;;) {
    const reading = openDialog({ title: `Finish ${t.id}`, body: 'Reading what is left to do…', cancel: 'Close', escape: false });
    let chk;
    try { chk = await getJSON(ghApi(t.id, 'finish-check')); }
    catch (e) { chk = { ok: false, output: String(e.message || e) }; }
    if (!chk.ok) { updateDialog({ title: 'Could not read the Finish step', body: 'Nothing was changed.', pre: chk.output || '', escape: true }, reading.gen); return; }
    const pushed = finishDone(chk.output, 'push'), reset = finishDone(chk.output, 'reset');
    if (pushed && reset) { updateDialog({ title: 'Finished', body: `${into} is on origin and the worktree is reset.`, pre: '', escape: true }, reading.gen); await loadData(); return; }
    const pushing = !pushed;
    updateDialog({
      title: pushing ? `Push ${into}` : 'Reset the worktree',
      body: pushing ? `Sends the commits below to origin's ${into}: a normal push, never forced, no other branch.${/also commits canon's merge record/.test(chk.output || '') ? ` It first commits canon's own merge record for ${t.id} (the files named below), so ${into} is not left showing modified files.` : ''}`
        : `Puts the worktree back at origin's ${into} so the next ticket starts clean (tkt worktree-reset, run in the worktree's folder). It refuses uncommitted work.`,
      pre: chk.output || '', ok: pushing ? `Push ${into}` : 'Reset the worktree', cancel: 'Not now', escape: true,
    }, reading.gen);
    const v = await reading;
    if (!v || !v.ok) return;
    const run = openDialog({ title: pushing ? `Pushing ${into}…` : 'Resetting the worktree…', body: 'Running tkt finish…', cancel: 'Close', escape: false });
    let res;
    try { res = await postJSON(ghApi(t.id, pushing ? 'finish-push' : 'finish-reset'), {}); }
    catch (e) { res = { ok: false, output: String(e.message || e) }; }
    await loadData();
    if (!res.ok) { updateDialog({ title: pushing ? 'Not pushed' : 'Not reset', body: 'Nothing was forced. See the output.', pre: res.output || '', escape: true }, run.gen); return; }
    updateDialog({ title: pushing ? 'Pushed' : 'Reset', body: pushing ? 'Next: reset the worktree.' : '', pre: res.output || '', ok: pushing ? 'Continue' : '', escape: true }, run.gen);
    const next = await run;
    if (!pushing || !next || !next.ok) return;
  }
}

// t-607a: the card's dismiss: the Finish step is hidden for this ticket (a ticket field, so a reload keeps it).
async function dismissFinish(t, btn) {
  let res;
  try { res = await withBusy(btn, '', () => postJSON(ghApi(t.id, 'finish-dismiss'), {})); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  if (!res.ok) { showToast(`Could not dismiss: ${res.output || 'see the board log'}`, 'block'); return; }
  await loadData();
}

async function pushMain(mirrors) {
  const run = openDialog({ title: `Pushing main to ${mirrors.join(', ')}…`, pre: 'Running tkt push-main…', cancel: 'Close', escape: false });
  let res;
  try { res = await postJSON('/api/github/push-main', {}); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  updateDialog({ title: res.ok ? 'Pushed' : 'Not every mirror was pushed', body: res.ok ? '' : 'Nothing was forced. See the output.', pre: res.output || '', escape: true }, run.gen);
}

async function stopMerge(t) {
  try { await postJSON(ghApi(t.id, 'merge-stop'), {}); } catch {}
}

// ── Take back ───────────────────────────────────────────────────────────────────────────────────────────────────────
async function takeBack(t, btn) {
  const p = ghParts(t);
  const v = await openDialog({
    title: `Take ${t.id} back from GitHub?`,
    body: `It returns to Open so you can start it here. Stop its cloud session first. The cloud branch and any PR stay on GitHub.`,
    check: p ? `Also close issue #${p.issue} with a comment` : '',
    ok: 'Take back', cancel: 'Cancel',
  });
  if (!v || !v.ok) return;
  let res;
  try { res = await withBusy(btn, 'Taking back\u2026', () => postJSON(ghApi(t.id, 'take-back'), { close_issue: !!v.checked })); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  if (!res.ok) { await openDialog({ title: 'Could not take it back', body: 'Nothing was changed.', pre: res.output || '' }); return; }
  statusById.delete(t.id);
  showToast(`${t.id} is back on this machine`, 'ok');
  await loadData();
}

// ── Readiness (t-24b1): the picker's GitHub row reads t-90a3's doctor, the one source of the checks ─────────────────
const DOCTOR_RETRY_MS = 30000;
let doctor = { state: 'unknown' };   // unknown | pending | ready | bad | failed; ready and bad carry n (not bad) of m checks
let doctorAt = 0;
let place = null;   // { tab, onPick } of the picker that drew the row, so the answer can replace just that row
function ensureDoctor() {
  if (doctor.state === 'ready' || doctor.state === 'pending') return;
  if ((doctor.state === 'bad' || doctor.state === 'failed') && Date.now() - doctorAt < DOCTOR_RETRY_MS) return;
  doctor = { state: 'pending' }; doctorAt = Date.now();
  getJSON('/api/github/doctor').then(res => {
    const checks = res && res.ok && res.doctor && Array.isArray(res.doctor.checks) ? res.doctor.checks : null;
    const req = checks ? checks.filter(c => c && !c.optional) : [];   // t-d287: an optional check (the test command) never decides readiness
    const n = req.filter(c => c.status !== 'bad').length, m = req.length;
    doctor = { state: !m ? 'failed' : n === m ? 'ready' : 'bad', n, m };   // no checks at all: the read failed
  }, () => { doctor = { state: 'failed', n: 0, m: 0 }; }).then(() => { swapPlaceRow(); paintSyncButton(); });
  paintSyncButton();
}
// t-9641: GitHub Sync is greyed out until the checks pass (no GitHub origin included); the tooltip says where to fix
// it. The doctor runs once per board load (ensureDoctor at init), and again when the picker asks or the board gets focus
// or becomes visible again (t-f053), each only after the retry window: never on a timer.
let syncTitle = '';
function paintSyncButton() {
  const b = document.getElementById('btn-gh-sync');
  if (!b) return;
  if (!syncTitle) syncTitle = b.title;
  const ready = doctor.state === 'ready';
  b.disabled = !ready;
  b.title = ready ? syncTitle
    : doctor.state === 'unknown' || doctor.state === 'pending' ? 'Checking GitHub…'
    : 'Set up GitHub first: Cockpit › Factory › GitHub';
}
// The answer replaces only the "checking…" row, never the whole picker: a redraw could land after a GitHub pick and
// rebuild the send panel mid-send.
function swapPlaceRow() {
  const el = document.getElementById('ck-gh-place');
  if (!el || !el.classList.contains('ck-gh-checking') || !place) return;
  el.outerHTML = githubPlaceRowHTML(place.tab);
  bindPlaceRow();
}
function openFactoryGithub() {
  if (window.parent === window) {
    terminalStep('tkt github-doctor', showToast, () => 'GitHub is not set up for this project: press Enter in the Terminal to run tkt github-doctor, which lists what to fix.');
    return;
  }
  window.parent.postMessage({ source: 'canon-board', type: 'open-factory-github', tab: SHELL_TAB }, location.origin);
}
function bindPlaceRow() {
  const el = document.getElementById('ck-gh-place');
  if (!el || !place) return;
  if (el.classList.contains('ck-gh-setup')) {
    el.addEventListener('click', openFactoryGithub);
    el.addEventListener('keydown', e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openFactoryGithub(); } });
  } else if (el.dataset.github) {
    const onPick = place.onPick;
    el.addEventListener('click', () => onPick(el));
  }
}
// The picker calls this once its rows are in the page; onPick(row) is what picking the GitHub place does there.
export function bindGithubPickerRows(box, tab, onPick) {
  place = { tab, onPick };
  box.querySelectorAll('.ck-gh-takeback').forEach(b => b.addEventListener('click', e => {
    e.stopPropagation();
    const t = state.tickets.find(x => x.id === b.dataset.id);
    if (t) takeBack(t, b);   // t-6f51: the card's own dialog; nothing else takes a ticket back
  }));
  bindPlaceRow();
  swapPlaceRow();   // an answer that landed while the picker was still building its rows
}
function githubPlaceRowHTML(tab) {
  ensureDoctor();
  if (doctor.state === 'unknown' || doctor.state === 'pending') {
    return `<div class="ck-worktree-held-row ck-gh-checking" id="ck-gh-place"><span class="ck-worktree-held-branch">GitHub · checking…</span><span class="ck-worktree-held-why">reading the GitHub checks</span></div>`;
  }
  if (doctor.state === 'bad' || doctor.state === 'failed') {
    const what = doctor.state === 'bad' ? `set up first (${doctor.n} of ${doctor.m} ready)` : 'set up first (the checks could not run)';
    return `<div class="ck-worktree-held-row ck-gh-setup" id="ck-gh-place" role="button" tabindex="0" title="Opens Factory › GitHub, which lists what to fix"><span class="ck-worktree-held-branch">GitHub · ${what}</span><span class="ck-worktree-held-why">open Factory › GitHub</span></div>`;
  }
  return `<div class="ck-worktree-row ck-gh-row${tab.ghPick ? ' selected' : ''}" id="ck-gh-place" data-github="new" title="Sends this ticket as an issue to your repo; a cloud agent works it and opens a PR">
      <div class="ck-worktree-radio"></div>
      <div class="ck-worktree-labels"><div class="ck-worktree-label">GitHub · new issue</div><div class="ck-worktree-sub">A Cloud Agent works it</div></div>
    </div>`;
}

// ── The worktree picker's GitHub rows, and the panel shown instead of the terminal ──────────────────────────────────
// t-ced8: a ticket can go to a cloud session while it is open, or in progress with nothing working on it (planned here, then handed
// over): a live session for it (a row in the daemon's list) means someone is working it. `tkt send-issue` makes the same call and
// owns the other checks (unpushed commits, a live session it can see, a closed ticket), so the Terminal and this row agree.
function githubCanSend(t) {
  if (!t || t.scratch || ghOut(t)) return false;
  if (t.status === 'open') return true;
  return t.status === 'in_progress' && !t.working && !(state.cockpitRows && state.cockpitRows.get(t.id));   // t.working: an agent outside the Cockpit (t-187e)
}
export function githubPickerRowsHTML(t, tab) {
  if (!githubCanSend(t)) return '';
  // A closed or cancelled ticket is not busy in the cloud: one closed by hand never gets merged: (t-093a). ghOut() stays
  // true for it, because a closed, imported ticket still needs its Check & merge button.
  const busy = (state.tickets || []).filter(x => ghOut(x) && x.status !== 'closed' && x.status !== 'cancelled');
  // t-6f51: the busy rows fold into one line, as "N worktrees unavailable" does; the place row to send another stays outside.
  const fold = busy.length ? `<details class="ck-worktree-held ck-gh-busy-fold"><summary>${busy.length} ticket${busy.length === 1 ? '' : 's'} on GitHub</summary>`
    + busy.map(x => {
      const p = ghParts(x), idle = staleDays(x);
      const why = idle ? `no activity for ${idle} days: ${esc(x.id)}` : `cloud · busy: ${esc(x.id)}`;
      return `<div class="ck-worktree-held-row ck-gh-busy${idle ? ' ck-gh-stale' : ''}" data-id="${escAttr(x.id)}"><span class="ck-worktree-held-branch">GitHub${p ? ` #${esc(p.issue)}` : ''}</span><span class="ck-worktree-held-why">${why}</span>`
        + (idle ? `<button type="button" class="ck-gh-takeback" data-id="${escAttr(x.id)}" title="Bring this ticket back to work on it here">Take back</button>` : '') + `</div>`;
    }).join('') + `</details>` : '';
  return fold + githubPlaceRowHTML(tab);
}
// t-6f51: whole days of silence on a send that has no PR (stage sent: no results branch, no session branch either), 0 when it is not stale.
// issue_updated is github-status's one added field: the issue's updatedAt, which a comment moves too.
function staleDays(t) {
  const st = statusById.get(t.id)?.status;
  if (!st || st.stage !== 'sent' || prOf(st) || !st.issue_updated) return 0;
  const at = Date.parse(st.issue_updated);
  const days = Number.isFinite(at) ? Math.floor((Date.now() - at) / 86400000) : 0;
  return days >= STALE_DAYS ? days : 0;
}

// t-8627: a preview answer that arrives after a later call (or a hide) must not write: each call takes a number, and only the latest may.
let ghPanelGen = 0;

function stopVerdictWatch() { if (verdictTimer) { clearInterval(verdictTimer); verdictTimer = null; } }
export function hideGithubPanel() {
  ghPanelGen++;
  stopVerdictWatch();
  const panel = document.getElementById('ck-gh-panel');
  if (panel) { panel.hidden = true; panel.innerHTML = ''; }
}

// t-9285: a dry run's lines, each marked when it is the issue's own text (between tkt's two marker lines): a ticket that quotes one of tkt's
// `send-issue:` lines must neither hold the panel nor lose that line from the preview.
function previewLines(output) {
  const all = String(output || '').split(/\r?\n/), from = all.indexOf('--- body ---'), end = all.lastIndexOf('--- dry run: nothing was created ---');
  return all.map((text, i) => ({ text, issue: from >= 0 && i > from && (end < from || i < end) }));
}

let sendShown = null, sendingId = '', verdictTimer = null;   // t-6555: a send in flight is never redrawn under the person (a second Create could duplicate the issue)
export async function showGithubPanel(t, tab, { reload = false, draft = false } = {}) {
  const panel = document.getElementById('ck-gh-panel');
  if (!panel) return;
  const sent = tab && tab.ghSent && tab.ghSent.id === t.id;
  // t-8627: a panel already sending this ticket (loading, or a form with a preview) stays as it is; a failed preview still
  // reloads. openCockpit mounts once more when its rail render ends, and a GitHub pick and a failed send made before that lost
  // their reason to the second render.
  // t-6555: a doc save asks for a reload on purpose (reload), which this guard must let through
  if (!reload && !sent && !ghOut(t) && !panel.hidden && panel.querySelector('[data-gh-send]')?.dataset.ghSend === t.id) return;
  // t-32f9: so does a panel whose Commit and push form is open (a failed preview offers it, and would otherwise reload under it).
  if (!sent && !ghOut(t) && !panel.hidden && panel.querySelector('#ck-gh-cp')?.dataset.open === t.id) return;
  if (!reload && !panel.hidden && panel.querySelector('#ck-gh-draft') && sendShown && sendShown.id === t.id) draft = true;   // t-9285: a redraw of a refused draft (its tab still mounting) stays one
  const gen = ++ghPanelGen;
  stopVerdictWatch();
  panel.hidden = false;
  if (sent) return showSent(panel, t, tab);   // kept across tab switches until dismissed
  if (ghOut(t)) {
    const p = ghParts(t);
    // t-1dfb: closed on this machine, PR not merged: nothing is working there and there is nothing to take back
    panel.innerHTML = t.status === 'closed'
      ? `<div class="ck-gh-box"><h3>${esc(t.id)} is closed here</h3>
      <p>Its pull request${p ? ` (issue #${esc(p.issue)})` : ''} is not merged yet. Its card shows the next step: Finish, then Check &amp; merge.</p></div>`
      : `<div class="ck-gh-box"><h3>${esc(t.id)} is out on GitHub${p ? ` as issue #${esc(p.issue)}` : ''}</h3>
      <p>A cloud agent works it there; this ticket does not run here until you take it back. Its card shows the next step.</p></div>`;
    return;
  }
  sendShown = { id: t.id, tab, draft };   // t-6555: which tab drew this Send view, so a doc save can redraw it in place
  panel.innerHTML = `<div class="ck-gh-box" data-gh-send="${esc(t.id)}"><h3>Send ${esc(t.id)} to GitHub</h3><p>Loading the preview…</p></div>`;
  let pv;
  // t-e790: a Manual ticket goes only on purpose: the preview is the --manual-after-merge issue, and Create waits for the checkbox
  const manual = String(t.manual) === 'true';
  // t-9285: draft sends the plan unapproved (--plan-draft): the cloud session runs the spec check and waits for the approval
  const query = [manual ? 'manual_after_merge=1' : '', draft ? 'plan_draft=1' : ''].filter(Boolean).join('&'), qs = query ? '?' + query : '';
  // t-515d: the body goes out alone (three parallel tkt runs made it 12 s on Windows, where process starts cost most); the checks start
  // when it answers, ok or not, or at BODY_FIRST_CAP_MS if it hangs, so the first paint is the body's own time.
  // t-74e5: the issue text alone (tkt send-issue --dry-run --body-only: no fetch, no gh) paints first when it beats the full preview; its
  // failure, or a reply after the full preview, a tab switch or a hide, changes nothing. Create stays off until the full preview answers.
  let previewDone = false;
  const bodyP = getJSON(ghApi(t.id, 'send-body') + qs).then(b => {
    if (previewDone || !b || !b.ok || gen !== ghPanelGen || (tab && (tab !== cockpitState || !tab.ghPick))) return;
    const text = previewLines(b.output).filter(l => l.issue || !/^send-issue: /.test(l.text)).map(l => l.text).join('\n');
    panel.innerHTML = `<div class="ck-gh-box" data-gh-send="${esc(t.id)}"><h3>Send ${esc(t.id)} to GitHub</h3>
      <p id="ck-gh-checking">Checking GitHub…</p>
      <pre class="ck-gh-pre" id="ck-gh-preview">${esc(text)}</pre>
      <div class="ck-gh-actions"><button type="button" class="ck-gh-create" id="ck-gh-create" disabled>Create issue</button></div></div>`;
  }).catch(() => {});
  let capTimer;
  await Promise.race([bodyP, new Promise(res => { capTimer = setTimeout(res, BODY_FIRST_CAP_MS); })]);
  clearTimeout(capTimer);
  if (gen !== ghPanelGen || (tab && (tab !== cockpitState || !tab.ghPick))) return;   // hidden or taken over meanwhile: start nothing
  // t-7b14: the Commit and push list starts with the preview, so Step 1 waits for the slower of the two, not their sum;
  // a clean tree never awaits it (a late reply is dropped) and the catch keeps a refused request from going unhandled.
  const cpP = getJSON(ghApi(t.id, 'commit-push-preview')).catch(() => ({ ok: false }));
  try { pv = await getJSON(ghApi(t.id, 'send-preview') + qs); }
  catch (e) { pv = { ok: false, output: String(e.message || e) }; }
  previewDone = true;
  if (gen !== ghPanelGen) return;   // a later call (the Sent panel, a tab switch) or a hide owns the panel now
  if (tab && (tab !== cockpitState || !tab.ghPick)) return;   // another tab, or another place, was picked meanwhile
  const lines = previewLines(pv.output), outLines = lines.filter(l => !l.issue).map(l => l.text);   // what tkt says, never the issue's own text
  const isPublic = outLines.some(l => /\(PUBLIC\)/.test(l));
  // t-093a: send-issue's warnings (no criteria, no plan) are a note above the preview, in the CLI's own words; they don't block.
  const WARN = /^send-issue: warning: /;
  // t-6555: a fixed `needs:` token (never the warning's words, P-057) holds Create issue until the plan and the criteria are written
  const NEEDS = /^send-issue: needs: (plan|acceptance)$/;
  // t-9285: the approval Create issue makes would be refused (sprint approve --ready): the token names why, approve's own words follow
  const APPROVAL = /^send-issue: needs: (spec-check|approve-unknown|approve-refused)$/, REASON = /^send-issue: approve-says: /;
  const held = outLines.map(l => (APPROVAL.exec(l) || [])[1]).find(Boolean) || '';
  const heldWhy = outLines.filter(l => REASON.test(l)).map(l => l.replace(REASON, '')).join('\n');
  const facts = pushFacts(outLines, 'send-issue: ');
  const needs = outLines.map(l => (NEEDS.exec(l) || [])[1]).filter(Boolean);
  const warns = outLines.filter(l => WARN.test(l) && !(needs.length && /has no (acceptance criteria|plan)/.test(l))).map(l => l.replace(WARN, ''));
  const preview = lines.filter(({ text: l, issue }) => issue || !(WARN.test(l) || NEEDS.test(l) || APPROVAL.test(l) || REASON.test(l) || PUSH_FACT.test(l))).map(l => l.text).join('\n');
  // t-32f9: unpushed commits refuse the send and uncommitted files only warn; either way the cloud would not see them, so offer
  // to commit and push from here (tkt commit-push, after a confirm that names the files and the branch).
  const localChanges = warns.some(w => /have uncommitted or untracked changes/.test(w));
  const unpushed = !pv.ok && facts.commits.length > 0;
  const cpOffer = /are on no branch of origin/.test(pv.output || '') || localChanges;
  // t-6f51: a changed tracked file is something the cloud would miss, so Create issue waits for Commit and push (or an explicit
  // opt-out). t-eeb5: an untracked project file too (ToDo-Demo: index.html was never committed, the cloud's PR then added its own
  // copy and Check & merge could not update the folder). The kinds come from the same list the Commit and push form shows; unreadable = tracked.
  let kinds = { tracked: 0, untracked: 0 };
  if (localChanges) {
    const cp = await cpP;
    if (gen !== ghPanelGen) return;
    if (tab && (tab !== cockpitState || !tab.ghPick)) return;
    const cpLines = cp.ok ? String(cp.output || '').split(/\r?\n/) : [];
    const canonOwn = new Set(cpLines.map(l => /^canon: (.+)$/.exec(l)).filter(Boolean).map(m => m[1]));   // t-a1f8: canon's own setup, not counted
    const files = cp.ok ? cpLines.map(l => /^file: (..) (.+)$/.exec(l)).filter(m => m && !canonOwn.has(m[2])) : null;
    // t-8ae5: the warning (tkt send-issue) leaves .tickets/ out because the cloud rebuilds the ticket from the issue; the counts here follow it.
    const counted = files && files.filter(m => !/^\.tickets\//.test(m[2]));
    kinds = files ? { tracked: counted.filter(m => m[1] !== '??').length, untracked: counted.filter(m => m[1] === '??').length } : { tracked: 1, untracked: 0 };
  }
  if (pv.ok) withoutNote = { id: '', text: '' };
  const needPush = pv.ok && (kinds.tracked > 0 || kinds.untracked > 0);
  panel.innerHTML = `<div class="ck-gh-box"${pv.ok ? ` data-gh-send="${esc(t.id)}"` : ''}>
      <h3>Send ${esc(t.id)} to GitHub</h3>
      <p>${pv.ok ? 'The issue, exactly as it will be created. Nothing is sent until you press Create issue.' : 'The preview failed, so nothing can be sent yet:'}</p>
      ${needs.length ? `<div class="ck-gh-note" id="ck-gh-needs" role="note"><p>Write ${needs.map(n => n === 'plan' ? 'the plan' : 'the acceptance criteria').join(' and ')} first: the cloud session starts from them, and Create issue approves the plan.</p><div class="ck-gh-actions">${needs.map(n => `<button type="button" data-gh-needs="${n}">Open ${n === 'plan' ? 'Plan' : 'Acceptance'} ↗</button>`).join('')}</div></div>` : ''}
      ${held ? heldHTML(t, held, heldWhy) : ''}
      ${draft ? `<div class="ck-gh-note" id="ck-gh-draft" role="note">${pv.ok ? '<p>The plan goes as a draft, not approved: the cloud session runs the spec check, then waits for your approval before it builds.</p>' : ''}<div class="ck-gh-actions"><button type="button" id="ck-gh-undraft">Don\'t send as draft</button></div></div>` : ''}
      ${warns.length ? `<div class="ck-gh-note" id="ck-gh-note" role="note">${warns.map(w => `<p>${esc(w)}</p>`).join('')}</div>` : ''}
      ${manual ? `<div class="ck-gh-note" id="ck-gh-manual" role="note"><p>${esc(t.id)} is a Manual ticket: you test it by hand. The cloud does the rest; its [manual] criteria stay here, and the ticket stays open after the merge until you test the merged result and close it.</p></div>` : ''}
      ${localChanges ? `<h4 class="ck-gh-step" id="ck-gh-step1">Step 1: Commit and push — the cloud only sees what is on GitHub</h4>` : ''}
      ${localChanges && !kinds.tracked && kinds.untracked ? `<p id="ck-gh-untracked">${kinds.untracked} new file${kinds.untracked === 1 ? ' is' : 's are'} not tracked, so the cloud will not see ${kinds.untracked === 1 ? 'it' : 'them'}, and its PR would collide with ${kinds.untracked === 1 ? 'it' : 'them'} here. Commit and push first.</p>` : ''}
      ${unpushed ? `<p id="ck-gh-facts">${esc(factsLine(t, facts))}</p>` : ''}
      ${cpOffer ? `<div class="ck-gh-cp" id="ck-gh-cp">${cpOpenHTML(t, facts, unpushed)}</div>` : ''}
      <pre class="ck-gh-pre" id="ck-gh-preview">${esc(preview)}</pre>
      ${needPush ? `<label class="ck-gh-public"><input type="checkbox" id="ck-gh-skip"> Send without these changes (the cloud will not see them)</label>` : ''}
      ${isPublic ? `<label class="ck-gh-public"><input type="checkbox" id="ck-gh-public"> This repository is public: anyone could read the ticket's notes. Send anyway.</label>` : ''}
      ${manual && pv.ok ? `<label class="ck-gh-public"><input type="checkbox" id="ck-gh-manual-ok"> Send it. Will test after merged</label>` : ''}
      ${localChanges ? `<h4 class="ck-gh-step" id="ck-gh-step2">Step 2: Create issue</h4>` : ''}
      <div class="ck-gh-actions"><button type="button" class="ck-gh-create" id="ck-gh-create"${pv.ok && !needPush && !manual && !needs.length && !held ? '' : ' disabled'}>Create issue</button><span class="ck-gh-status" id="ck-gh-status" role="status"></span></div>
    </div>`;
  if (cpOffer) wireCommitPush(t, tab, gen, facts, unpushed);
  if (held) wireHeld(t, tab, gen, held);
  document.getElementById('ck-gh-undraft')?.addEventListener('click', () => showGithubPanel(t, tab, { reload: true }));
  const create = document.getElementById('ck-gh-create');
  const skip = document.getElementById('ck-gh-skip');
  const mok = document.getElementById('ck-gh-manual-ok');
  const canCreate = () => pv.ok && !needs.length && !held && (!needPush || skip.checked) && (!manual || (mok && mok.checked));
  // t-6555: open the ticket at the doc it still needs (a ghost doc when the file does not exist yet); saving it re-reads this panel
  panel.querySelectorAll('[data-gh-needs]').forEach(b => b.addEventListener('click', () => {
    openModal(t.id);
    const cur = state.tickets.find(x => x.id === t.id) || t, slug = b.dataset.ghNeeds;
    const doc = (cur.docs || []).find(d => docSlug(cur, d.file) === slug);
    if (doc) { activateDoc(cur, doc.file); renderModalDocs(cur); renderModalBody(cur); } else activateGhost(cur, slug);
  }));
  skip?.addEventListener('change', () => { create.disabled = !canCreate(); });
  mok?.addEventListener('change', () => { create.disabled = !canCreate(); });
  create?.addEventListener('click', async () => {
    const pub = document.getElementById('ck-gh-public');
    if (pub && !pub.checked) { document.getElementById('ck-gh-status').textContent = 'Tick the public-repository box first.'; return; }
    // Held before the await: a tab switch replaces the panel, and a late failure must not write into the next one.
    const statusEl = document.getElementById('ck-gh-status'), previewEl = document.getElementById('ck-gh-preview');
    create.disabled = true; create.textContent = 'Sending…'; sendingId = t.id;
    let res;
    const body = {};
    if (pub) body.public = true;
    if (draft) body.plan_draft = true;
    if (manual) body.manual_after_merge = true;   // t-e790: only reachable with the box ticked (canCreate)
    try { res = await postJSON(ghApi(t.id, 'send'), body); }
    catch (e) { res = { ok: false, output: String(e.message || e) }; }
    finally { sendingId = ''; }
    if (!res.ok) {
      create.disabled = !canCreate(); create.textContent = 'Create issue';
      statusEl.textContent = 'Not sent; nothing changed.';
      previewEl.textContent = res.output || '';
      return;
    }
    const n = (/issues\/([0-9]+)/.exec(res.output || '') || [])[1] || '';
    const url = (/(https:\/\/github\.com\/\S+\/issues\/[0-9]+)/.exec(res.output || '') || [])[1] || '';
    // The start line is the one send-issue prints after "type:" (t-093a): the CLI owns its text, the board only shows it.
    const outL = String(res.output || '').split(/\r?\n/);
    const at = outL.findIndex(l => /type:\s*$/.test(l));
    const line = at >= 0 ? (outL[at + 1] || '').trim() : '';
    // t-0da2: the same prompt as a terminal command, on the line send-issue prints after the prompt; the board never runs it.
    const cmd = (outL.find(l => l.startsWith('From a terminal: ')) || '').slice('From a terminal: '.length).trim();
    if (tab) tab.ghSent = { id: t.id, n, url, line, cmd };
    if (!tab || tab === cockpitState) showSent(panel, t, tab || { ghSent: { id: t.id, n, url, line, cmd } });
    statusById.delete(t.id);
    await loadData();
  });
}

// t-32f9: the Send panel's Commit and push. The list is tkt commit-push --dry-run's, untracked files unticked (one may be a secret);
// nothing runs until the confirm, which names every file and the branch. Then the send preview runs again.
// t-9285: what tkt says about the commits no branch of origin has (`unpushed:`, `unpushed-files:`, `overlap:`, `plan-files:`, `hold:`
// lines, with send-issue's prefix in the preview and bare in commit-push's dry run). Fixed tokens, never the refusal's wording (P-057).
const PUSH_FACT = /^send-issue: (unpushed|unpushed-files|overlap|plan-files|hold): /;
function pushFacts(lines, prefix = '') {
  const of = key => lines.filter(l => l.startsWith(prefix + key + ': ')).map(l => l.slice((prefix + key + ': ').length));
  return {
    commits: of('unpushed').map(l => /^(\d+) (\S+) (\S+)$/.exec(l)).filter(Boolean).map(m => ({ n: +m[1], id: m[2], status: m[3] })),
    files: +(of('unpushed-files')[0] || 0), planFiles: +(of('plan-files')[0] || 0), overlap: of('overlap'),
    holds: of('hold').map(l => { const m = /^ticket (\S+) (\S+)$/.exec(l); return m ? `${m[1]} is ${statusWord(m[2])}, and its commits would go too` : l === 'binaries' ? 'canon\'s binaries are not released for these commits' : l; }),
  };
}
const statusWord = s => s.replace(/_/g, ' ');
function factsLine(t, f) {
  const plural = (n, w) => `${n} ${w}${n === 1 ? '' : 's'}`;
  const who = f.commits.map(c => plural(c.n, 'commit') + (c.id === '-' ? ' naming no ticket' : ` from ${c.id} (${c.status === 'unknown' ? 'no such ticket here' : statusWord(c.status)})`)).join(', ');
  const shown = f.overlap.slice(0, 5).join(', ') + (f.overlap.length > 5 ? ` and ${f.overlap.length - 5} more` : '');
  return `${who} · touch ${plural(f.files, 'file')}, ` + (f.overlap.length ? `${f.overlap.length} in ${t.id}'s plan: ${shown}` : f.planFiles ? `none in ${t.id}'s plan` : `and ${t.id}'s plan lists no files to compare`);
}
let withoutNote = { id: '', text: '' };   // Send without them's outcome: opening the Terminal draws this panel again
function cpOpenHTML(t, f, unpushed) {
  const why = f.holds.join('; ');
  return `<div class="ck-gh-actions"><button type="button" id="ck-gh-cp-open"${why ? ` disabled title="${escAttr(why)}"` : ''}>${why ? `Commit and push: held, ${esc(why)}` : 'Commit and push…'}</button>`
    + (unpushed ? '<button type="button" id="ck-gh-without" title="Opens the Terminal with the command typed (you press Enter): the cloud session will not see these commits">Send without them</button><span class="ck-gh-status" id="ck-gh-without-status" role="status">' + (withoutNote.id === t.id ? esc(withoutNote.text) : '') + '</span>' : '') + '</div>';
}

// t-9285: the approval would be refused, so the panel says why and offers ways on that work from here; the board never starts the check.
function heldHTML(t, held, why) {
  const lead = held === 'spec-check' ? `The spec check has not run. Create issue approves ${esc(t.id)}'s plan, which needs one.`
    : held === 'approve-unknown' ? `Could not check whether ${esc(t.id)}'s plan can be approved, so Create issue is off.` : `${esc(t.id)}'s plan cannot be approved yet, so Create issue is off.`;
  return `<div class="ck-gh-note" id="ck-gh-held" role="note"><p>${lead}</p>${held !== 'spec-check' && why ? `<pre class="ck-gh-pre">${esc(why)}</pre>` : ''}
      <div class="ck-gh-actions">${held === 'spec-check' ? '<button type="button" id="ck-gh-spec-copy" title="Paste it into an agent session on this project">Copy prompt</button>' : ''}<button type="button" id="ck-gh-again">Check again</button><button type="button" id="ck-gh-as-draft" title="The cloud session runs the spec check and waits for your approval">Send as draft…</button><span class="ck-gh-status" id="ck-gh-held-status" role="status"></span></div></div>`;
}
const VERDICT = /^## Verdict[^\n]*\n\s*\**(READY|GAPS)\b(?!\**\s*\|)/im;   // bold and any case, as canon-go's artifact check reads it
let verdictSeen = '';   // the text the last re-read was for: kept across redraws, so a verdict the approval still refuses is not read on every tick
function wireHeld(t, tab, gen, held) {
  const again = draft => showGithubPanel(t, tab, { reload: true, draft });
  document.getElementById('ck-gh-again').addEventListener('click', () => again(false));
  document.getElementById('ck-gh-as-draft').addEventListener('click', () => again(true));
  document.getElementById('ck-gh-spec-copy')?.addEventListener('click', async () => {
    const text = `Run canon's spec check for ${t.id}: get the prompt with \`sprint gate-prompt ${t.id} speccheck\`, dispatch the canon-spec-checker agent with it, then run \`sprint gate-done ${t.id} speccheck\`. Show me its verdict and findings, then stop: do not approve the plan or start building.`;
    const status = document.getElementById('ck-gh-held-status');
    try { await navigator.clipboard.writeText(text); status.textContent = 'Copied. Paste it into an agent session on this project; this panel updates when the verdict is in.'; }
    catch { status.textContent = `Copy was blocked. Ask an agent session on this project: ${text}`; }
  });
  if (held !== 'spec-check') return;
  // The verdict is written by another session, so nothing here saves a doc: look for it while the panel waits. One re-read per text.
  verdictTimer = setInterval(async () => {
    if (document.hidden || t.id === sendingId) return;
    const cur = state.tickets.find(x => x.id === t.id), doc = cur && (cur.docs || []).find(d => docSlug(cur, d.file) === 'spec-review');
    if (!doc) return;
    let text = '';
    try { text = String((await getJSON(`/api/doc/${encodeURIComponent(doc.file)}`)).content || ''); } catch { return; }   // tried again on the next tick
    if (gen !== ghPanelGen || text === verdictSeen || !VERDICT.test(text.replace(/\r/g, ''))) return;
    verdictSeen = text;
    again(false);
  }, VERDICT_POLL_MS);
}

function wireCommitPush(t, tab, gen, facts, unpushed) {
  const open = document.getElementById('ck-gh-cp-open');
  open?.addEventListener('click', () => showCommitPush(t, tab, gen, facts, unpushed));
  document.getElementById('ck-gh-without')?.addEventListener('click', () => {
    const line = `tkt send-issue ${t.id} --allow-unpushed` + (String(t.manual) === 'true' ? ' --manual-after-merge' : '');
    terminalStep(line, msg => { withoutNote = { id: t.id, text: msg }; const s = document.getElementById('ck-gh-without-status'); if (s) s.textContent = msg; },
      copied => `${copied ? 'Copied. It is also typed' : 'Copy was blocked, but the command is typed'} in the Terminal in ${terminalPlace()}: press Enter to send ${t.id} without these commits.`);
  });
}
async function showCommitPush(t, tab, gen, sendFacts, unpushed) {
  const box = document.getElementById('ck-gh-cp');
  if (!box) return;
  box.dataset.open = t.id;
  box.innerHTML = '<p>Reading the changes…</p>';
  let pv;
  try { pv = await getJSON(ghApi(t.id, 'commit-push-preview')); }
  catch (e) { pv = { ok: false, output: String(e.message || e) }; }
  if (gen !== ghPanelGen) return;
  if (!pv.ok) { box.innerHTML = `<p>Could not read the changes:</p><pre class="ck-gh-pre">${esc(pv.output || '')}</pre>`; return; }
  const lines = String(pv.output || '').split(/\r?\n/);
  const branch = (lines.find(l => l.startsWith('branch: ')) || '').slice('branch: '.length);
  const name = branch.split(' ')[0];
  const holds = pushFacts(lines).holds;   // t-9285: tkt refuses this push too; the page may have loaded before the commits
  // t-420c: origin has commits this branch lacks: the "merge:" line says Commit and push brings them in first (a merge commit or a
  // fast-forward), and the commits follow, indented; a rewritten origin is refused, so the button waits.
  const mi = lines.findIndex(l => l.startsWith('merge: '));
  const merge = mi < 0 ? null : { text: lines[mi].slice('merge: '.length), commits: [] };
  if (merge) for (let i = mi + 1; i < lines.length && /^  \S/.test(lines[i]); i++) merge.commits.push(lines[i].trim());
  const rewritten = !!merge && / was rewritten \(force-pushed/.test(merge.text);
  // t-420c: origin's tip as previewed goes back with the POST, so a push never carries a merge the form did not show
  const originTip = ((lines.find(l => /^origin: [0-9a-f]{40}$/.test(l)) || '').slice('origin: '.length));
  // t-3741: "mtime: <epoch seconds> <path>" lines say when each file was last written (absent in an older tkt: nothing is recent).
  const mtimes = new Map(lines.map(l => /^mtime: (\d+) (.+)$/.exec(l)).filter(Boolean).map(m => [m[2], +m[1]]));
  const nowS = Date.now() / 1000;
  const canonOwn = new Set(lines.map(l => /^canon: (.+)$/.exec(l)).filter(Boolean).map(m => m[1]));   // t-a1f8
  const files = lines.map(l => /^file: (..) (.+)$/.exec(l)).filter(Boolean).map(m => {
    const age = mtimes.has(m[2]) ? Math.max(0, Math.floor(nowS - mtimes.get(m[2]))) : Infinity;
    return { path: m[2], untracked: m[1] === '??', age: age < RECENT_S ? age : null, canon: canonOwn.has(m[2]) };
  });
  // t-a1f8: commits on no branch of origin (tkt's `ahead:` line); an older tkt prints none and the button stays "Commit and push"
  const aheadLine = lines.find(l => /^ahead: \d+$/.test(l));
  const ahead = aheadLine ? +aheadLine.slice('ahead: '.length) : null;
  // An agent is working in this checkout: its files may be half done, so nothing starts ticked. state.cockpitRows holds this
  // project's live sessions only (any ticket); t.working is an agent outside the Cockpit on this ticket (t-187e).
  const busy = !!t.working || [...state.cockpitRows.values()].some(r => r.state !== 'exited');
  const startTicked = f => !busy && !f.untracked && f.age === null;
  const ago = s => s < 60 ? s + 's' : Math.floor(s / 60) + 'm';
  box.innerHTML = `<p>Branch: <code>${esc(branch)}</code></p>
      ${merge ? `<div class="ck-gh-note" id="ck-gh-cp-merge" role="note"><p>${esc(merge.text)}</p>${merge.commits.length ? `<pre class="ck-gh-pre">${esc(merge.commits.join('\n'))}</pre>` : ''}</div>` : ''}
      ${files.length && busy ? '<p class="ck-gh-cp-busy" id="ck-gh-cp-busy" role="note"><strong>An agent session is working in this checkout:</strong> these files may be its work in progress. Tick only what you mean to send.</p>' : ''}
      ${files.some(f => !f.canon) ? `<ul class="ck-gh-cp-files" id="ck-gh-cp-files">${files.map((f, i) => [f, i]).filter(([f]) => !f.canon).map(([f, i]) => `<li><label><input type="checkbox" data-i="${i}"${startTicked(f) ? ' checked' : ''}> <code>${esc(f.path)}</code> <span class="ck-gh-cp-st">${f.untracked ? 'new, not tracked' : 'changed'}</span>${/^\.tickets\//.test(f.path) ? ` <span class="ck-gh-cp-ago ck-gh-cp-own">tracked in git here: commit it so the cloud's copy matches the issue</span>` : ''}${f.age === null ? '' : ` <span class="ck-gh-cp-ago">changed ${ago(f.age)} ago</span>`}</label></li>`).join('')}</ul>` : `<p id="ck-gh-cp-none">${canonOwn.size ? 'No changes of yours: only canon\'s own setup, which the cloud does not need.' : 'No uncommitted files: only the commits already here are pushed.'}</p>`}
      ${canonOwn.size ? `<details class="ck-gh-cp-canon" id="ck-gh-cp-canon"><summary>canon's setup files (${files.filter(f => f.canon).length}) — not needed for the cloud</summary><ul class="ck-gh-cp-files">${files.map((f, i) => [f, i]).filter(([f]) => f.canon).map(([f, i]) => `<li><label><input type="checkbox" data-i="${i}"> <code>${esc(f.path)}</code> <span class="ck-gh-cp-st">${f.untracked ? 'new, not tracked' : 'changed'}</span></label></li>`).join('')}</ul></details>` : ''}
      <p class="ck-gh-cp-note" id="ck-gh-cp-note">This ticket's own files go in the issue below (Description, Acceptance, Plan, Research); the cloud session rebuilds <code>.tickets/${esc(t.id)}/</code> from it, so they are not committed here unless your project tracks them in git.</p>
      ${files.length ? `<label class="ck-gh-cp-msg">Commit message <input type="text" id="ck-gh-cp-msg" maxlength="200" value="${escAttr(`chore: ${t.id} work for the cloud session`)}"></label>` : ''}
      <div class="ck-gh-actions"><button type="button" class="ck-gh-create" id="ck-gh-cp-go"${rewritten || holds.length ? ' disabled' : ''}${holds.length ? ` title="${escAttr(holds.join('; '))}"` : ''}>${holds.length ? `Commit and push: held, ${esc(holds.join('; '))}` : 'Commit and push'}</button><button type="button" id="ck-gh-cp-cancel">Cancel</button><span class="ck-gh-status" id="ck-gh-cp-status" role="status"></span></div>
      <pre class="ck-gh-pre" id="ck-gh-cp-out" hidden></pre>`;
  // t-a1f8: the button names what is left to do, from the ticks and tkt's `ahead:` count (never its wording): something ticked → Commit and
  // push; nothing ticked with commits to push → Push; nothing at all → disabled. Without an `ahead:` line (an older tkt) it stays as it was.
  const go = document.getElementById('ck-gh-cp-go');
  const syncGo = () => {
    if (rewritten || holds.length || ahead === null) return;
    const n = box.querySelectorAll('input[type=checkbox][data-i]:checked').length;
    go.textContent = n ? 'Commit and push' : ahead > 0 ? 'Push' : 'Nothing to send — go to Create issue';
    go.disabled = !n && ahead === 0;
  };
  box.querySelectorAll('input[type=checkbox][data-i]').forEach(b => b.addEventListener('change', syncGo));
  syncGo();
  document.getElementById('ck-gh-cp-cancel').addEventListener('click', () => {
    delete box.dataset.open;
    box.innerHTML = cpOpenHTML(t, sendFacts, unpushed);
    wireCommitPush(t, tab, gen, sendFacts, unpushed);
  });
  document.getElementById('ck-gh-cp-go').addEventListener('click', async () => {
    const status = document.getElementById('ck-gh-cp-status');
    const chosen = [...box.querySelectorAll('input[type=checkbox][data-i]:checked')].map(b => files[+b.dataset.i].path);
    const msg = (document.getElementById('ck-gh-cp-msg')?.value || '').trim();
    if (chosen.length && !msg) { status.textContent = 'Write a commit message first.'; return; }
    const choice = await openDialog({
      title: `Commit and push ${t.id}?`,
      body: (merge && !rewritten ? `Merges origin/${name} into ${name}, then ` : '') + (chosen.length
        ? `${merge && !rewritten ? 'commits' : 'Commits'} ${chosen.length} file(s) on ${name}, then pushes ${name} to origin. Never forced.`
        : `${merge && !rewritten ? 'pushes' : 'Pushes'} ${name} to origin. Never forced.`),
      pre: chosen.length ? `${chosen.join('\n')}\n\nmessage: ${msg}` : '',
      ok: 'Commit and push', cancel: 'Cancel', escape: true,
    });
    if (!choice || !choice.ok || gen !== ghPanelGen) return;
    status.textContent = 'Committing and pushing…';
    let res;
    const body = chosen.length ? { files: chosen, message: msg } : {};
    if (originTip) body.origin = originTip;
    try { res = await withBusy(document.getElementById('ck-gh-cp-go'), 'Pushing\u2026', () => postJSON(ghApi(t.id, 'commit-push'), body)); }   // t-89b1
    catch (e) { res = { ok: false, output: String(e.message || e) }; }
    if (gen !== ghPanelGen) return;
    if (!res.ok) {
      status.textContent = 'Not pushed; see why below.';
      const outEl = document.getElementById('ck-gh-cp-out');
      if (outEl) { outEl.textContent = res.output || ''; outEl.hidden = false; }
      return;
    }
    // t-5273: a ticked file that was clean again by the commit (the list went stale) is left out, not refused: say which
    const out = res.output || '', left = [...out.matchAll(/^commit-push: (.+) is no longer changed: left out\r?$/gm)].map(m => m[1]);
    const lead = /nothing to commit or push/.test(out) ? 'Nothing to commit or push.' : `Pushed ${name} to origin.`;
    showToast(left.length ? `${lead} Left out: ${left.join(', ')} (no longer changed)` : lead);
    hideGithubPanel();
    showGithubPanel(t, tab);   // the send preview runs again on what origin has now
  });
}

// t-9285: the one way a board step hands a command to the Terminal: copy `copy`, open a new Terminal below, type `line` there (never sent)
// and say what to do next. The Terminal page types only the lines it knows (daemon/web/cockpit.html, type-command): a new line goes there too.
// `text(copied)` is the message; resolves to whether the copy worked.
async function terminalStep(line, say, text, copy = line) {
  let copied = false;
  try { await navigator.clipboard.writeText(copy); copied = true; } catch { copied = false; }
  const below = await openTerminalPane('below', { fresh: true, typeLine: line });
  say(text(copied) + (below ? '' : '\nThe window is too short for a split, so the Terminal opened as its own tab.'));
  return copied;
}
const terminalPlace = () => projectRootText() || 'the project\'s root folder';

// t-0aa7: To Claude Cloud types `tkt send-issue <id> --launch` (the ticket is already sent: tkt then starts the session on its issue and
// creates nothing). On Windows only the su route is proven (t-353a), so `su` is typed and the command is on the clipboard.
// One handler for the Sent panel and a sent card (t-d7b7); `say` puts the outcome where the caller shows status.
export async function launchToCloud(t, say) {
  if (!/^t-[a-z0-9]{4}$/.test(t.id)) return;
  const line = `tkt send-issue ${t.id} --launch`, here = terminalPlace();
  if (isWindowsBrowser()) {
    // t-e28c: numbered, one step per line; the heading says whether the command is on the clipboard
    const copied = await terminalStep('su', say, ok => [ok ? 'Copied. The command is on your clipboard, and su is typed in the Terminal. Now:' : 'Copy was blocked, but su is typed in the Terminal. Now:', ...[
      'Press Enter in the Terminal, then approve the Windows prompt: you get a Git Bash shell.',
      ok ? 'Paste the command in it and press Enter.' : `Type ${line} and press Enter.`,
      'When the session is created, type exit, then press Ctrl+. and x, then Enter to close the Terminal.',
      'Close this panel. You can follow the rest of the progress on the board.',
    ].map((l, i) => `${i + 1}. ${l}`)].join('\n'), line);
    if (copied) recordCloudCopy(t.id);   // a blocked copy launched nothing: the card keeps To Claude Cloud
    return;
  }
  await terminalStep(line, say, copied => (copied ? `Copied. It is also typed in the Terminal in ${here}: press Enter. To run it elsewhere, paste it in a terminal window in ${here}.\nClose this panel once you have run the command. You can follow the rest of the progress on the board.` : `Copy was blocked, but the command is typed in the Terminal in ${here}: press Enter.`));
  recordCloudCopy(t.id);
}

function showSent(panel, t, tab) {
  const { n, line, cmd } = tab.ghSent;
  panel.innerHTML = `<div class="ck-gh-box ck-gh-sent" id="ck-gh-sent">
      <h3>Sent ${esc(t.id)} as issue #${esc(n)}</h3>
      <p>Run it in the cloud:</p>
      <ol class="ck-gh-steps">
        <li><span class="ck-gh-prose">One time only: in claude.ai/code create an environment named <b>canon</b>, set Network access to Limited with Allow package managers ticked, and paste the allowed domains and the setup script. Both are in Factory › GitHub (Copy domains, Copy setup script), or print them with <code>tkt cloud-env</code>.</span></li>
        <li>Start a Claude cloud session on the canon environment, one of:
          <div class="ck-gh-ways" id="ck-gh-hint">
            ${cmd ? `<div class="ck-gh-way"><button type="button" class="ck-gh-create" id="ck-gh-to-cloud" title="${escAttr(toCloudTip())}">To Claude Cloud</button><span>To Claude Cloud: runs canon's command <code>tkt send-issue ${esc(t.id)} --launch</code> (on Windows it copies that line and types <code>su</code> in the Terminal: paste it after <code>su</code>, steps below).</span></div>
            <div class="ck-gh-way"><button type="button" id="ck-gh-copy-cmd" title="For a real terminal in this project; refused inside a Claude session">Copy command</button><span>Copy command: copies the <code>claude --cloud '…'</code> command, for a terminal you open yourself.</span></div>` : ''}
            ${line ? `<div class="ck-gh-way"><button type="button" id="ck-gh-copy">Copy prompt</button><span>Copy prompt: copies the text below, for claude.ai/code.</span><pre class="ck-gh-pre ck-gh-prompt" id="ck-gh-prompt">${esc(line)}</pre></div>` : `<div class="ck-gh-way"><span>Point it at issue #${esc(n)}.</span></div>`}
          </div>
          <span class="ck-gh-status" id="ck-gh-status" role="status"></span>
        </li>
        <li><span class="ck-gh-prose">The card moves to In progress. When the session finishes it shows Results ready: press Import results, then Check &amp; merge.</span></li>
      </ol>
      ${doctor.state === 'ready' ? '' : `<p class="ck-gh-prereq" id="ck-gh-prereq">First time on this repository? The cloud session needs the Claude GitHub App installed on it and the canon environment (Factory › GitHub › Cloud environment). After you change the environment's setup script, start a new session: an open one keeps the old script.</p>`}
    </div>`;
  const copyText = async (text, note = 'Copied.') => {
    const s = document.getElementById('ck-gh-status');
    try { await navigator.clipboard.writeText(text); s.textContent = note; return true; }
    catch { s.textContent = `Copy was blocked: select "${text}" above.`; return false; }
  };
  document.getElementById('ck-gh-copy')?.addEventListener('click', () => copyText(line));
  document.getElementById('ck-gh-copy-cmd')?.addEventListener('click', () => { const r = projectRootText(); copyText(cmd, r ? `Copied. Paste it in a terminal window in ${r}.` : 'Copied.'); });
  document.getElementById('ck-gh-to-cloud')?.addEventListener('click', () => launchToCloud(t, msg => {
    const status = document.getElementById('ck-gh-status');   // opening the Terminal rebuilds this panel: look it up at say-time
    if (status) status.textContent = msg;
  }));
}

// ── GitHub Sync (t-90a3): the dry run first, then one sync on Create ──────────────────────────────────────────
const SYNC_WARNING = 'The label admits an issue; it does not vouch for it. An author can edit the text after it is labelled, and an issue template can apply the label. Read the issues before creating them.';
// The preview as a table: Idx, Issue, Reason and a checkbox per row. A waiting issue starts ticked; a skipped one is disabled and its
// Reason says why (and, for a ticket closed here, to close the issue on GitHub). Every cell is text: a title is GitHub's, not ours.
function syncRows(intake) {
  const waiting = (intake.waiting || []).map(w => ({ issue: w.issue, title: w.title, reason: `new: becomes a ${w.type} ticket (P${w.priority})`, pickable: true }));
  const skipped = (intake.skipped || []).map(s => ({ issue: s.issue, title: s.title || '', reason: s.reason, pickable: false }));
  return waiting.concat(skipped).sort((a, b) => b.issue - a.issue);
}
function syncTable(rows, onChange) {
  const t = document.createElement('table'); t.className = 'lb-table gh-sync-table';
  const head = t.createTHead().insertRow();
  for (const h of ['Idx', 'Issue', 'Reason', '']) { const th = document.createElement('th'); th.textContent = h; if (!h) th.setAttribute('aria-label', 'Create'); head.append(th); }
  const body = t.createTBody();
  rows.forEach((r, i) => {
    const tr = body.insertRow();
    tr.insertCell().textContent = String(i + 1);
    const issue = tr.insertCell(); const num = document.createElement('b'); num.textContent = '#' + r.issue;
    issue.append(num, ' ' + r.title);
    const why = tr.insertCell(); why.className = 'gh-sync-why'; why.textContent = r.reason;
    const box = document.createElement('input'); box.type = 'checkbox'; box.checked = r.pickable; box.disabled = !r.pickable; box.dataset.issue = String(r.issue);
    box.setAttribute('aria-label', `Create #${r.issue}`); box.addEventListener('change', onChange);
    tr.insertCell().append(box);
    if (!r.pickable) tr.className = 'gh-sync-skip';
  });
  return t;
}
async function syncFromGithub() {
  const shown = openDialog({ title: 'GitHub Sync', pre: 'Reading the issues labelled canon…', ok: 'Create tickets', cancel: 'Cancel', escape: false });
  updateDialog({ okDisabled: true }, shown.gen);
  let res;
  try { res = await getJSON('/api/github/intake'); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  const rows = res.ok && res.intake ? syncRows(res.intake) : [];
  if (!rows.length) {
    updateDialog({ body: res.ok ? 'Nothing to create.' : 'The preview failed; nothing was written.', pre: res.ok ? '' : (res.output || ''), ok: 'Create tickets', okDisabled: true, escape: true }, shown.gen);
  } else {
    const picked = () => [...document.querySelectorAll('#gh-dialog-table input[type=checkbox]:checked')].map(b => +b.dataset.issue);
    const refresh = () => { const n = picked().length; updateDialog({ body: n ? SYNC_WARNING : 'Nothing to create.', okLabel: `Create ${n} selected`, okDisabled: !n }, shown.gen); };
    updateDialog({ pre: '', table: syncTable(rows, refresh), escape: true }, shown.gen);
    refresh();
    // The keyboard starts on the first row you can tick, but only while this dialog is still the one shown: a late reply for a
    // closed one must not take focus from whatever the user has moved to.
    if (dlgGen === shown.gen) (document.querySelector('#gh-dialog-table input:not(:disabled)') || dialog().cancel).focus();
  }
  const choice = await shown;
  if (!choice.ok) return;
  const issues = choice.issues;
  const run = openDialog({ title: 'GitHub Sync', pre: 'Running tkt sync-issues…', cancel: 'Close', escape: false });
  try { res = await postJSON('/api/github/sync', { issues }); }
  catch (e) { res = { ok: false, output: String(e.message || e) }; }
  updateDialog({ body: res.ok ? '' : 'Sync failed.', pre: res.output || '', escape: true }, run.gen);
  await loadData();
}

// While the dialog is open: Escape closes it (unless a merge is running), and Tab stays among its controls.
function dialogKeys(e) {
  if (!dlgClose) return;
  const d = dialog();
  if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); if (dlgEscape) dlgClose({ ok: false }); return; }
  if (e.key !== 'Tab') return;
  const items = [...d.table.querySelectorAll('input[type=checkbox]'), d.check, d.ok, d.cancel].filter(x => x && !x.hidden && !x.disabled && x.offsetParent !== null);
  if (!items.length) return;
  const i = items.indexOf(document.activeElement);
  const next = e.shiftKey ? (i <= 0 ? items.length - 1 : i - 1) : (i === -1 || i === items.length - 1 ? 0 : i + 1);
  e.preventDefault(); items[next].focus();
}

export function initGithub() {
  document.addEventListener('keydown', dialogKeys, true);
  const pre = document.getElementById('gh-dialog-pre');
  pre.addEventListener('scroll', () => { dlgFollow = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 4; });
  document.getElementById('btn-gh-sync').addEventListener('click', syncFromGithub);
  ensureDoctor();   // t-9641: the Sync button's state
  if (!pollTimer) { pollTimer = setInterval(() => pollGithub(false), POLL_MS); setInterval(pollWaiting, FAST_POLL_MS); }
  document.addEventListener('visibilitychange', () => { if (!document.hidden) { pollGithub(false); ensureDoctor(); } });
  // t-f053: the Cockpit hides a board with its view container, which fires no visibilitychange in an iframe; it focuses the
  // frame when the board comes back, so a Check fixed in Factory re-enables Sync. ensureDoctor stays bounded by DOCTOR_RETRY_MS.
  window.addEventListener('focus', ensureDoctor);
  // t-6555: a doc saved in Ticket details re-reads the Send panel showing that ticket (its preview and its needs: lines), so writing
  // the plan enables Create issue without a tab switch. Only a panel already on that ticket's Send view is touched.
  window.addEventListener('canon:doc-saved', e => {
    const id = e.detail && e.detail.id;
    if (!id || id === sendingId || !sendShown || sendShown.id !== id || !document.querySelector(`#ck-gh-panel [data-gh-send="${CSS.escape(id)}"]`)) return;
    const t = state.tickets.find(x => x.id === id);
    if (t) showGithubPanel(t, sendShown.tab, { reload: true, draft: sendShown.draft });
  });
}
