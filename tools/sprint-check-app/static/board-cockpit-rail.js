import { DESKTOP, SHELL_TAB, docSlug, freshShellSessions, state } from './board-core.js';
import { displayTicketId, effectiveStatus, esc, escAttr } from './board-helpers.js';
import { SCRATCH_ID, announceScratchTabs, findTicketById, normProjectPath, postToTab, postWrite, renderScratchWhere, showToast } from './board-render.js';
import { activateDoc, modalState, openModal } from './board-modal.js';
import { fetchSessions } from './sessions-api.js';
import { hasFilledCheckbox, hasUsefulSectionText, sectionContent } from './board-docs.js';
import { applyPane, initPane } from './board-pane.js';
import { buildStamps, lightFromEvents, needsStampCheck, progressCardHtml, reportFacts, rowStates, setupLine, sprintProgress, stepStartTimes, ticketMode, ticketNodes, wrapupRows } from './sprint-progress-card.js';
import { activeTabId, announceActiveSession, closeTab, cockpitState, cockpitTabs, newCockpitTabState, openLeaveConfirm, openTerminalCloseConfirm, refreshSessionStateChip, renderSessionStateChip, sessionIsLive, sessionNeedsYou, sessionWorking, setActiveTab, teardownCockpit, unmountTab } from './board-cockpit.js';
import { cockpitPathKey, maybeMountCockpitTerminal, renderCockpitWorktree, syncGithubPanel } from './board-worktree.js';

// t-a198: the keyboard prefix (see the shell). Keys typed with focus in the board come here; the terminal frame's
// come through the message relay above. Ignored in fields and under a modal; a standalone board has no shell.
// canon:prefix-keys:begin (t-a198) — identical in cockpit.html, static/board-cockpit-rail.js and cockpit-daemon/web/cockpit.html; tests/prefix-keys-parity.sh pins the copies
function canonPrefixLabel() {
  var v = 'ctrl+.';
  try { var s = localStorage.getItem('canon-prefix'); if (s && /^ctrl\+[^A-Za-z0-9\s\\+]$/.test(s)) v = s; } catch (e) {}
  return v;
}
function canonPrefixKeys(emit) {
  var armed = false, sub = false, timer = null, swallow = null;   // sub: `P` was pressed, one more key follows (t-ccf5)
  function disarm() { armed = false; sub = false; if (timer) { clearTimeout(timer); timer = null; } }
  function arm() { if (timer) clearTimeout(timer); timer = setTimeout(function () { if (armed) { disarm(); emit('cancel', ''); } }, 1500); }
  function handle(e) {
    var t = e.type, k = e.key;
    if (swallow !== null && e.code === swallow && (t === 'keypress' || t === 'keyup')) {
      if (t === 'keyup') swallow = null;
      e.preventDefault(); e.stopPropagation();
      return true;
    }
    if (t !== 'keydown' || e.isComposing) return false;
    if (k === 'Control' || k === 'Shift' || k === 'Alt' || k === 'Meta' || k === 'AltGraph' || k === 'CapsLock') return false;
    swallow = null;
    if (armed) {
      var was = sub;
      swallow = e.code;
      e.preventDefault(); e.stopPropagation();
      if (k === 'Escape') { disarm(); emit('cancel', ''); return true; }
      if (!was && k === 'P') { sub = true; arm(); emit('armed', 'P'); return true; }   // the project-view namespace: P then one key
      disarm();
      emit('key', was ? 'P' + k : k);
      return true;
    }
    var altgr = e.getModifierState && e.getModifierState('AltGraph');
    if (e.ctrlKey && !e.altKey && !altgr && !e.metaKey && !e.shiftKey && !e.repeat && k === canonPrefixLabel().slice(5)) {
      armed = true; swallow = e.code;
      arm();
      e.preventDefault(); e.stopPropagation();
      emit('armed', '');
      return true;
    }
    return false;
  }
  return { handle: handle, cancel: function () { if (armed) { disarm(); emit('cancel', ''); } } };
}
// canon:prefix-keys:end
export const boardKeys = canonPrefixKeys((type, key) => {
  if (window.parent === window) return;
  try { window.parent.postMessage({ source: 'canon-board', type: 'prefix-' + type, key, tab: SHELL_TAB }, location.origin); } catch {}
});
function boardKeyBlocked(e) {
  const t = e.target;
  if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return true;
  return !!document.querySelector('#commit-overlay.open, #create-overlay.open, #modal-overlay.open, #tour-overlay.open');
}

// t-2d2e: a freshly opened project tab's ticket list loads after its iframe does.
export function openTicketWhenLoaded(ticket, tries) {
  if (findTicketById(ticket)) { openCockpit(ticket); return; }
  // t-4bbd: a big project's first ticket load outlasts the 5 s of tries (canon's ~1,950: ~12 s), so wait for it before counting them
  if (!state.ticketsLoaded) { setTimeout(() => openTicketWhenLoaded(ticket, tries), 250); return; }
  if (tries > 0) { setTimeout(() => openTicketWhenLoaded(ticket, tries - 1), 250); return; }
  showToast(`⚠ ${ticket} not found in this project`, 'warn');
}

// t-4456: a Cloud row in the shell's Agents list shows its ticket on the board: back to the board (an open session view stays alive under
// it), the card scrolled into its lane and pulsed (twice). Nothing opens a session view and nothing is written. A card the board does not
// show (a filtered or archived ticket, one this board does not have) is said in a toast, never an error.
const CARD_PULSE_MS = 2400;
export function showTicketWhenLoaded(ticket, tries) {
  const card = [...document.querySelectorAll('#board .card')].find(c => c.dataset.id === ticket);
  if (card) {
    if (document.getElementById('cockpit-overlay')?.classList.contains('open')) closeCockpit();
    card.scrollIntoView({ block: 'center', behavior: 'smooth' });
    card.classList.remove('animate-in');   // its first-render animation (board-lanes.css, same specificity, loaded later) would override the pulse
    card.dataset.pulse = '1';
    const off = () => { delete card.dataset.pulse; document.removeEventListener('pointerdown', off, true); };
    document.addEventListener('pointerdown', off, true);
    setTimeout(off, CARD_PULSE_MS);
    return;
  }
  if (tries > 0) { setTimeout(() => showTicketWhenLoaded(ticket, tries - 1), 250); return; }
  showToast(`${ticket} is not shown on this board right now (a filter, an archived ticket, a folded lane or "N older" hides it)`, 'warn');
}

// t-bc04: ticket status badge (topbar #ck-status + rail #ck-tc-status), colored
// to match the board's status columns (--col-* vars). Live-updates via the poll.
export function statusBadgeInfo(status) {
  switch (status) {
    case 'in_progress': return { label: 'in progress', cls: 'st-progress' };
    case 'closed':      return { label: 'closed',      cls: 'st-done' };
    case 'cancelled':   return { label: 'discarded',   cls: 'st-discarded' };
    case 'archived':    return { label: 'archived',    cls: 'st-discarded' };
    case 'open':        return { label: 'open',        cls: 'st-open' };
    case 'scratch':     return { label: 'scratch',     cls: DESKTOP ? 'st-scratch' : 'st-open' };   // desktop: its own chip, in the theme's accent (VM walk: it read as a grey open)
    default:            return { label: status || '',  cls: 'st-open' };
  }
}
function renderCockpitStatusBadge(t) {
  const info = statusBadgeInfo(t && t.status);
  for (const id of ['ck-status', 'ck-tc-status']) {
    const el = document.getElementById(id);
    if (!el) continue;
    el.textContent = t && t.term ? 'terminal' : info.label;
    el.className = 'ck-status-badge ' + info.cls;
  }
  renderClosedHint(t);
}
// t-27bc: a closed ticket whose session is over says what to do, instead of leaving an empty tab: close it (the tab's own x), and for work done
// in a worktree the next step is on the board, Check & merge on the card in Done. Not for a Terminal, a scratch or an open ticket, and not
// while a session is still running (the agent may still be printing its summary).
export function closedHintText(t, live) {
  if (!t || t.term || t.scratch || t.status !== 'closed' || live) return '';
  return 'This ticket is closed. You can close this tab. If the work was done in a worktree, the next step is Check & merge on its card in Done.';
}
export function renderClosedHint(t) {
  const el = document.getElementById('ck-tc-closed');
  if (!el) return;
  const text = closedHintText(t, sessionIsLive());
  el.textContent = text; el.hidden = !text;
}

// t-bc04: clamp the preview width to a sane range so a stale/huge persisted
// value can't wedge the pane off-screen.
function clampPreviewW(w) {
  // Allow the preview to grow to most of the window (splitter can move far
  // left); keep a thin terminal sliver visible. No fixed px ceiling — the old
  // 900px cap was the wall that made the splitter feel stuck on wide screens.
  const max = Math.round(window.innerWidth * 0.92);
  return Math.max(240, Math.min(w, max));
}
let _ckPreviewResizeWired = false;
// t-bc04: apply the persisted width and wire the left-edge drag handle (once).
// Width is driven by the --ck-preview-w CSS var (not an inline width), so the
// more-specific `.ck-preview.collapsed{width:40px}` rule still wins on collapse.
function ensurePreviewResize() {
  const pv = document.getElementById('ck-preview');
  const handle = document.getElementById('ck-preview-resize');
  if (!pv || !handle) return;
  const stored = parseInt(localStorage.getItem('ck-preview-w') || '', 10);
  if (!isNaN(stored)) pv.style.setProperty('--ck-preview-w', clampPreviewW(stored) + 'px');
  if (_ckPreviewResizeWired) return;
  _ckPreviewResizeWired = true;
  let startX = 0, startW = 0, dragging = false;
  handle.addEventListener('mousedown', (e) => {
    dragging = true; startX = e.clientX; startW = pv.getBoundingClientRect().width;
    document.body.style.userSelect = 'none';
    e.preventDefault();
  });
  document.addEventListener('mousemove', (e) => {
    if (!dragging) return;
    // Panel is on the right (border-left): dragging left widens it.
    pv.style.setProperty('--ck-preview-w', clampPreviewW(startW + (startX - e.clientX)) + 'px');
  });
  document.addEventListener('mouseup', () => {
    if (!dragging) return;
    dragging = false;
    document.body.style.userSelect = '';
    localStorage.setItem('ck-preview-w', String(clampPreviewW(Math.round(pv.getBoundingClientRect().width))));
  });
}

// t-8a2a: renders the tab strip into both containers it can appear in — on
// the board (visible when the overlay is closed) and mirrored in the topbar
// (visible while a session is open) — from the same cockpitTabs data, so
// "back to board shows N running" and in-overlay switching both work from one
// render call. A pill's own needs-you dot is how a BACKGROUND tab's status
// stays visible without switching to it (the topbar badge only reflects the
// active tab).
// t-2aed: a Terminal starts as soon as it opens (no agent to start), so its x ends it, through the same "Close this Terminal?" dialog as
// Ctrl+. then x; every other tab's x still only hides the tab (t-8a2a). A Terminal that is no longer live just closes.
const isTerminalTab = id => state.scratch.get(id)?.term === true;
const isLiveTerminal = id => isTerminalTab(id) && ['running', 'needs-you'].includes(cockpitTabs[id]?.status);

export function renderTabStrip() {
  const ids = Object.keys(cockpitTabs);
  const html = ids.map(id => {
    const tab = cockpitTabs[id];
    const t = findTicketById(id);
    const label = t ? displayTicketId(t) : id;
    const needsYou = tab.status === 'needs-you';
    // t-d0ed: the top bar no longer repeats the title, so hovering the pill gives it (a scratch session: its own title) and the status.
    const tip = t ? [t.title || (t.scratch ? 'Scratch session' : ''), t.scratch ? '' : String(t.status || '').replace(/_/g, ' ').replace(/^./, c => c.toUpperCase())].filter(Boolean).join('\n') : '';
    return `<span class="ck-tab-pill${id === activeTabId ? ' active' : ''}" data-tab-id="${esc(id)}"${tip ? ` title="${escAttr(tip)}"` : ''}>`
      + (needsYou ? '<span class="ck-tab-pill-needsyou" title="Agent is waiting on you"></span>' : '')
      + `<span class="ck-tab-pill-id">${esc(label)}</span>`
      + `<button class="ck-tab-pill-close b-close" data-tab-id="${esc(id)}" title="${isTerminalTab(id) ? 'End this Terminal' : 'Close tab (session stays running)'}" type="button">×</button>`
      + `</span>`;
  }).join('');
  for (const containerId of ['ck-tab-strip', 'ck-tab-strip-topbar']) {
    const el = document.getElementById(containerId);
    if (!el) continue;
    el.innerHTML = html;
    el.hidden = ids.length === 0;
  }
  document.querySelectorAll('.ck-tab-pill').forEach(pill => {
    pill.addEventListener('click', () => openCockpit(pill.dataset.tabId));
  });
  document.querySelectorAll('.ck-tab-pill-close').forEach(btn => {
    btn.addEventListener('click', async (e) => {
      e.stopPropagation();
      const id = btn.dataset.tabId;
      if (isLiveTerminal(id)) {   // t-2aed: switch to it first, so the dialog acts on THIS Terminal
        await openCockpit(id);
        if (activeTabId === id && cockpitState && !cockpitState._ending) openTerminalCloseConfirm();
        return;
      }
      closeTab(id);
    });
  });
}

// Rail rendering for the ACTIVE tab only (grill #1: rail/badge stay singular,
// driven by whichever tab is active, re-rendered on switch — no per-tab
// accordion/scroll state). Shared by a fresh tab open and a switch to an
// already-open tab; never touches the terminal iframe itself.
// t-dba0: a Terminal tab's Paging control. The value is terminal.paging from the project's settings files (the local file wins); a change
// is saved to the LOCAL file through /api/settings and applies to the next Terminal. A file the board cannot use is said, not hidden.
function setPagingOption(sel, value) {   // a hand-edited number outside the presets gets its own option
  if (![...sel.options].some(o => o.value === value)) {
    const o = document.createElement('option');
    o.value = value; o.textContent = `${value} lines`;
    sel.append(o);
  }
  sel.value = value;
  sel.dataset.was = value;
}
let pagingLoad = 0;
async function loadPaging() {
  const sel = document.getElementById('ck-paging-sel'), msg = document.getElementById('ck-paging-msg');
  if (!sel) return;
  const mine = ++pagingLoad;   // a slower, older answer must not overwrite a newer one
  if (!sel.dataset.bound) {
    sel.dataset.bound = '1';
    sel.addEventListener('change', async () => {
      const was = sel.dataset.was, raw = sel.value;
      const r = await postWrite('/api/settings', { key: 'terminal.paging', value: /^\d+$/.test(raw) ? Number(raw) : raw }, 'save the paging setting');
      if (!r.ok) { setPagingOption(sel, was); msg.textContent = ''; return; }
      sel.dataset.was = raw;
      msg.textContent = 'Saved: applies to the next Terminal.';
    });
  }
  msg.textContent = '';
  sel.disabled = true;
  try {
    const r = await fetch('/api/settings');
    const d = await r.json().catch(() => null);
    if (mine !== pagingLoad) return;
    if (!r.ok || !d || d.ok === false) { msg.textContent = (d && d.error) || `The settings could not be read (HTTP ${r.status}).`; return; }
    const v = d.values && d.values['terminal.paging'];
    setPagingOption(sel, v ? String(v.value) : 'auto');
    sel.disabled = false;
    if (d.warnings && d.warnings.length) msg.textContent = d.warnings[0];
  } catch { msg.textContent = 'The settings could not be read: the board server did not answer.'; }
}

export async function renderCockpitRail(t) {
  renderSessionStateChip();
  refreshSessionStateChip();
  document.getElementById('cockpit').classList.toggle('scratch-mode', !!t.scratch);
  document.getElementById('cockpit').classList.toggle('term-mode', !!t.term);   // t-57ab: a terminal has no agent to promote
  document.getElementById('ck-scratch-kind').textContent = t.term ? 'TERMINAL' : 'SCRATCH';
  if (t.term) loadPaging();
  document.getElementById('ck-scratch-sub').textContent = t.term ? 'restricted prompt · ls, cat, read-only tkt · su for a full shell' : 'no ticket · no gates';
  document.getElementById('ck-scratch-end').textContent = t.term ? 'Closing it ends the Terminal, and anything you started in su.' : 'End keeps any uncommitted changes in place.';
  const endBtn = document.getElementById('ck-end-session');   // t-2aed: a Terminal's End Session asks "Close this Terminal?", as the tab x and Ctrl+. then x do
  endBtn.disabled = false;
  endBtn.title = t.term ? 'End this Terminal (same as Ctrl+. then x)' : 'Save state and end this session';
  document.getElementById('ck-id').textContent = displayTicketId(t);
  document.getElementById('ck-tc-id').textContent = displayTicketId(t);
  document.getElementById('ck-tc-title').textContent = t.title || '';
  renderCockpitStatusBadge(t);
  if (t.scratch) {   // t-47f1: no worktree, plan, acceptance or state to show
    renderScratchWhere(cockpitState);
    return;
  }
  await renderCockpitWorktree(t);
  // t-1357: once the worktree lock/main path are known, pull the active
  // ticket's docs from the worktree the session runs in (if any) so the rail
  // reflects that tree, not the main checkout. Then (re)render the doc panels.
  await fetchCockpitWorktreeDocs(t);
  await renderCockpitDocs(t);
  await renderCockpitProgress(t);
}

// t-8a2a: one shared 5s poll for every open tab, not N independent timers
// (grill #2) — daemon-staleness relay reaches EVERY open tab's iframe each
// tick, but the rail-refresh render calls only run for the active tab (that
// DOM belongs to whichever tab is shown). Started once, by the first tab to
// open; stops itself once the last tab closes (also enforced by unmountTab).
let cockpitPollTimer = null;

export function stopCockpitPoll() {
  if (cockpitPollTimer) { clearInterval(cockpitPollTimer); cockpitPollTimer = null; }
}

function ensureCockpitPollTimer() {
  if (cockpitPollTimer) return;
  cockpitPollTimer = setInterval(async () => {
    const ids = Object.keys(cockpitTabs);
    if (!ids.length) { stopCockpitPoll(); return; }
    // t-74d6: re-check daemon staleness on the poll (GET /api/cockpit =
    // discover, never relaunch) and re-relay to every open tab's iframe, so a
    // daemon that drifts while sessions are open surfaces the banner without
    // a remount — this matters for a backgrounded tab too, since the drift
    // affects the real running process regardless of visibility.
    try {
      const cr = await fetch('/api/cockpit');
      const cd = await cr.json();
      if (cd && cd.running) {
        const bi = { stale: !!cd.stale, running_build: cd.running_build || null, latest_build: cd.latest_build || null };
        for (const tid of ids) {
          const tab = cockpitTabs[tid];
          tab.buildInfo = bi;
          if (tab.addr && tab.iframeEl && tab.iframeEl.contentWindow) {
            tab.iframeEl.contentWindow.postMessage({ source: 'canon-cockpit', type: 'daemon-build', info: bi }, 'http://' + tab.addr);
          }
        }
      }
    } catch {}
    refreshSessionStateChip(); // t-824e: the active tab's state chip
    const ct = findTicketById(activeTabId);
    if (!ct || ct.scratch) return;
    await fetchCockpitWorktreeDocs(ct);
    renderCockpitDocs(ct);
    renderCockpitProgress(ct);
    renderCockpitStatusBadge(ct);
  }, 5000);
}

// tabSessionGone — t-25f1: true when an open ticket tab is mid-End (_ending: its 'ended' reply was lost or is late) and the daemon's
// /sessions list (fetched now) no longer has this ticket in this project. Only a tab mid-End is ever asked about: a live tab is
// never torn down on a list that might miss it (the full board spec caught that; a path form the list writes differently would
// too). A mid-End tab still listed is still saving; an unanswered list keeps the plain switch.
async function tabSessionGone(tab, t) {
  if (!t || !tab._ending) return false;
  const res = await fetchSessions({ timeoutMs: 3000 });
  if (!res.answered) return false;
  const root = normProjectPath(state.gitRoot);
  return !res.rows.some(r => r && String(r.ticket || '') === t.id && normProjectPath(r.project_root) === root);   // /sessions lists only live sessions
}

export async function openCockpit(id) {
  const t = findTicketById(id);
  if (!t) return;
  state.selectedId = id;
  ensurePreviewResize();
  document.getElementById('cockpit-overlay').classList.add('open');

  const old = cockpitTabs[id];   // read before the await: a second Resume meanwhile must not unmount the tab this one opens
  if (old && await tabSessionGone(old, t) && cockpitTabs[id] === old) {
    // t-25f1: its session ended (an End still in flight, or the daemon no longer lists it): switching to it would show its old
    // end screen ("Ending without saving…") with nothing running. Finish its End sequence (its done flag then stops the
    // 90 s fallback from tearing down the new tab) or unmount it, then open a fresh tab below.
    if (old._onEnded) { setActiveTab(id); old._onEnded(); }
    if (cockpitTabs[id] === old) unmountTab(id);
    document.getElementById('cockpit-overlay').classList.add('open');
  }
  if (cockpitTabs[id]) {
    // Already open — switch only. Never re-src's the iframe, never
    // reconnects; the terminal keeps its live connection while backgrounded.
    // t-82f4: same guarantee now extends to the preview pane — setActiveTab()
    // below restores this tab's own preview container + collapsed state
    // exactly as left, instead of the old unconditional reset.
    setActiveTab(id);
    const tab = cockpitTabs[id];
    await renderCockpitRail(t);
    if (cockpitState !== tab) { renderTabStrip(); return; }   // t-9285: another tab came up meanwhile and owns the screen now
    if (cockpitState.needsRemount) {
      cockpitState.needsRemount = false;
      await maybeMountCockpitTerminal(t);
    } else await syncGithubPanel(t);   // t-3786: the shared GitHub panel follows the switch (this tab's own, or none)
    renderTabStrip();
    return;
  }

  // New tab: mount a fresh, persistent iframe for this ticket. data-tab-id
  // is a STABLE identifier (unlike id="ck-iframe", which migrates to
  // whichever tab is active) — lets a background tab's own iframe still be
  // located directly, e.g. for tests.
  const iframe = document.createElement('iframe');
  iframe.title = 'Agent terminal';
  iframe.style.visibility = 'hidden';
  iframe.dataset.tabId = id;
  document.getElementById('ck-term').appendChild(iframe);
  cockpitTabs[id] = newCockpitTabState(id, iframe);
  // t-ba90: a new tab starts at the width the rail shows now (the last width set); sections start at the markup defaults.
  const railNow = document.querySelector('#cockpit .ck-rail');
  if (railNow) cockpitTabs[id].railWidth = railNow.style.width || railNow.dataset.customWidth || '';
  setActiveTab(id);
  announceScratchTabs();
  // t-cd06: resuming an in_progress ticket reuses its persisted worktree
  // server-side (the daemon owns that, not the board) — only a fresh OPEN
  // start needs an explicit row picked before the terminal is allowed to mount.
  cockpitState.worktreeCwd = (t.status === 'open') ? null : '';
  if (state.adoptCwd && typeof state.adoptCwd[id] === 'string') {   // t-f553: continue where the scratch session ran
    const c = state.adoptCwd[id];
    cockpitState.worktreeCwd = (!c || normProjectPath(c) === normProjectPath(state.gitRoot)) ? '' : c;
    delete state.adoptCwd[id];
  }
  renderTabStrip();
  const tab = cockpitTabs[id];
  await renderCockpitRail(t);
  // t-9285: another tab came up meanwhile (To Claude Cloud right after a send): mounting now would load this ticket's page into that tab's
  // frame, over the line typed there. This tab mounts its own when it is shown.
  if (cockpitState === tab) await maybeMountCockpitTerminal(t); else tab.needsRemount = true;
  ensureCockpitPollTimer();
}

// t-8a2a (grill #3): "← Board" only hides the overlay — no session ends, no
// iframe is touched. Every open tab (this one and any others) keeps running
// hidden in the background; the board's own tab strip still shows them, and
// reopening any of them restores that view without reconnecting. Ending a
// session is now a separate, explicit action — see #ck-end-session below.
export function closeCockpit() {
  document.getElementById('cockpit-overlay').classList.remove('open');
  announceActiveSession();
  applyPane(activeTabId, false, cockpitTabs);   // t-ccf5: the Board alone again; the pane is remembered
}

// t-2687: a tab that was never attached (closed/reopened, or opened from the COCKPIT SESSIONS
// row and Start not yet pressed) has no session id/token, so the board can't end the daemon's
// live session for that ticket (t-ddc8: the board never holds the daemon token). Tearing the
// tab down anyway looked like success while the session kept running — find it and say so.
// live: ask the daemon now. The close-tab guard needs it: a session started since the shell's last poll must not be missed.
export async function findLiveDaemonSession(ticketId, { live = false } = {}) {
  try {
    let list = live ? null : freshShellSessions();   // t-90f5: the shell's answer when there is one, so the chip agrees with the Agents list
    if (!list) {
      const answer = await fetchSessions();
      if (!answer.answered) return null;
      list = answer.rows;
    }
    if (!Array.isArray(list)) return null;
    const root = state.git && state.git.root ? cockpitPathKey(state.git.root) : '';
    // Match the project too so two projects sharing a ticket id don't collide — but when either root is
    // unknown (e.g. the board fell back to mock git data) it can't be checked, so the ticket id decides.
    // /api/v1/sessions lists only non-exited sessions (daemon handleSessions).
    return list.find(s => String(s.ticket) === ticketId
      && (!root || !s.project_root || cockpitPathKey(s.project_root) === root)) || null;
  } catch { return null; }
}

function openDetachedSessionNotice(s) {
  // A notice, not a choice: hide the two actions (a disabled Save & End still reads as clickable)
  // and let the dismiss button say OK. openLeaveConfirm() restores all three for the normal dialog.
  document.getElementById('ck-leave-save').style.display = 'none';
  document.getElementById('ck-leave-skip').style.display = 'none';
  const ok = document.getElementById('ck-leave-cancel');
  ok.disabled = false;
  ok.textContent = 'OK';
  // t-f553: a scratch tab has no sprint; its button is Run agent.
  const scratch = SCRATCH_ID.test(String(s.ticket || ''));
  document.getElementById('ck-leave-confirm-title').textContent = scratch ? 'A scratch session is still running' : 'A sprint session is still running';
  document.getElementById('ck-leave-confirm-body').textContent =
    `A ${String(s.agent || 'agent')} session for this ${scratch ? 'scratch session' : 'ticket'} is still running in the daemon but isn't attached to this tab, ` +
    `so End session can't end it from here. Click ▶ ${scratch ? 'Run agent' : 'Run sprint'} to reattach, then End session.`;
  document.getElementById('ck-leave-confirm-status').textContent = '';
  document.getElementById('ck-leave-confirm').classList.add('open');
}

// t-1357: when the cockpit session runs in a WORKTREE, its plan/acceptance/
// HANDOFF live on the worktree's branch — the board's main .tickets/<id>/ shows
// only the committed ticket.md. Pull those docs from the effective worktree so
// the rail reflects the tree the agent is editing. Effective cwd = the daemon-
// resolved actual cwd (post-Start, t-7590) else the persisted lock cwd. Skips
// (clears the cache → main-checkout path) for the main checkout or when there's
// no worktree. Fails safe: any error clears the cache.
async function fetchCockpitWorktreeDocs(t) {
  let eff = cockpitState.actualCwd;
  if (!eff) {
    const lock = cockpitState.worktreeLock || {};
    if (lock.locked && lock.cwd) eff = lock.cwd;
  }
  const mainPath = cockpitState.worktreeMainPath;
  if (!eff || (mainPath && cockpitPathKey(eff) === cockpitPathKey(mainPath))) {
    cockpitState.worktreeDocs = null;
    return;
  }
  try {
    const r = await fetch(`/api/cockpit-docs/${encodeURIComponent(t.id)}?cwd=${encodeURIComponent(eff)}`);
    cockpitState.worktreeDocs = r.ok ? await r.json() : null;
  } catch {
    cockpitState.worktreeDocs = null;
  }
}

// t-6254: the rail's Ticket details row. The poll already reads plan.md and acceptance.md (the worktree's copy wins,
// t-1357); the first read is the baseline, a later change marks that doc New until the popup shows it. View-only.
const CK_WATCHED_DOCS = [['plan', 'Plan'], ['acceptance', 'Acceptance']];

// null = the ticket has no such doc; undefined = the read failed (skip this tick, never read it as "absent").
async function fetchCockpitDoc(t, slug) {
  const wd = (cockpitState.worktreeDocs || {})[slug];
  if (wd != null) return wd;
  const doc = (t.docs || []).find(d => docSlug(t, d.file) === slug);
  if (!doc) return null;
  try {
    const r = await fetch(`/api/doc/${encodeURIComponent(doc.file)}`);
    if (r.ok) return (await r.json()).content || '';
  } catch {}
  return undefined;
}

// A doc still at its seeded skeleton has nothing to read yet; the first real content is "written", later edits "updated".
function ckDocHasSubstance(slug, text) {
  if (text == null) return false;
  if (slug === 'plan') return hasUsefulSectionText(sectionContent(text, 'Approach'), ['How will we implement it?']);
  return hasFilledCheckbox(sectionContent(text, 'Criteria'));
}

function ckNewestFresh(cs) {   // fresh keeps insertion order, so the last key is the newest change
  const keys = Object.keys(cs.fresh);
  return keys.length ? keys[keys.length - 1] : '';
}

export function renderCockpitDetails(cs) {
  if (!cs || cs !== cockpitState) return;
  const slug = ckNewestFresh(cs);
  const badge = document.getElementById('ck-details-badge');
  badge.style.display = slug ? '' : 'none';
  badge.textContent = slug ? cs.fresh[slug] : '';
  document.getElementById('ck-details-note').style.display = slug ? 'none' : '';   // the badge takes the note's line
}

export async function renderCockpitDocs(t) {
  const cs = cockpitState;
  const src = cs.worktreeDocs ? 'worktree' : 'main';
  if (cs.docSeenSrc !== src) { cs.docSeenSrc = src; cs.docSeen = {}; cs.fresh = {}; }   // another copy of the docs is not a change
  for (const [slug, name] of CK_WATCHED_DOCS) {
    const content = await fetchCockpitDoc(t, slug);
    if (cs !== cockpitState) return;   // the tab switched while reading
    if (content === undefined) continue;
    if (!(slug in cs.docSeen)) { cs.docSeen[slug] = content; continue; }
    const prev = cs.docSeen[slug];
    if (prev === content) continue;
    cs.docSeen[slug] = content;
    if (content === null) continue;
    delete cs.fresh[slug];
    cs.fresh[slug] = `${name} ${ckDocHasSubstance(slug, prev) ? 'updated' : 'written'}`;
  }
  renderCockpitDetails(cs);
  renderCockpitChanges(t);
}

// Opens the ticket viewer over the cockpit on the newest New doc (or Description). A worktree session's plan and
// acceptance are the worktree's copies: editable when the board serves the ticket live from that worktree (docs_from, t-26f9:
// etag-guarded writes into its copy, the same view as its card, t-b3fc), else shown read-only.
export function openCockpitDetails() {
  const t = findTicketById(activeTabId);
  const cs = cockpitState;
  if (!t || !cs) return;
  modalState.docOverride = {};
  if (!(t.docs_from && t.docs_from.branch)) for (const [slug] of CK_WATCHED_DOCS) {
    const wd = (cs.worktreeDocs || {})[slug];
    const doc = (t.docs || []).find(d => docSlug(t, d.file) === slug);
    if (wd != null && doc) modalState.docOverride[doc.file] = wd;
  }
  openModal(t.id);
  const slug = ckNewestFresh(cs);
  const doc = slug && (t.docs || []).find(d => docSlug(t, d.file) === slug);
  if (doc) activateDoc(t, doc.file);
}

// t-5a4b: "Changes since you started" for a project without git — the daemon's snapshot comparison
// (added / edited / deleted / renamed since the session's baseline), shown in the sidebar and the cockpit.
const CHANGE_SYMBOL = { added: '+', modified: '~', deleted: '\u2212', renamed: '\u2192' };
async function fetchChanges(id) {
  try { const r = await fetch('/api/cockpit-changes?id=' + encodeURIComponent(id)); return r.ok ? await r.json() : null; } catch { return null; }
}
function changeRows(c, max) {
  const files = Array.isArray(c && c.files) ? c.files : [];
  const rows = files.slice(0, max).map(f => {
    const what = f.status === 'renamed' ? `${f.from} \u2192 ${f.path}` : f.path;
    const lines = (f.added_lines || f.removed_lines) ? ` (+${f.added_lines || 0} \u2212${f.removed_lines || 0})` : '';
    return `<div class="change-row"><span class="change-sym">${esc(CHANGE_SYMBOL[f.status] || '~')}</span><span class="change-path" title="${escAttr(what)}">${esc(what)}</span><span class="change-lines">${esc(lines)}</span></div>`;
  });
  const total = Number(c && c.total) || files.length;
  if (total > max) rows.push(`<div class="change-more">and ${total - max} more</div>`);
  if (!rows.length) rows.push(`<div class="change-empty">${esc((c && c.note) || 'Nothing has changed yet.')}</div>`);
  else if (c && c.note) rows.push(`<div class="change-empty">${esc(c.note)}</div>`);
  return rows.join('');
}
async function renderCockpitChanges(t) {
  if (state.isGitProject || !t || !t.id) return;
  const box = document.getElementById('ck-changes');
  if (!box) return;
  const c = await fetchChanges(t.id);
  box.innerHTML = changeRows(c, 20);
  const n = c && Number(c.total);
  document.getElementById('ck-changes-count').textContent = n ? `(${n})` : '';
}
let sidebarChangesStamp = 0;
export async function renderSidebarChanges() {
  if (state.isGitProject) return;
  const box = document.getElementById('s-changes');
  if (!box || Date.now() - sidebarChangesStamp < 8000) return;
  sidebarChangesStamp = Date.now();
  const active = (state.tickets || []).filter(t => effectiveStatus(t) === 'in_progress').slice(0, 3);
  if (!active.length) { box.innerHTML = '<div class="change-empty">No sprint is running.</div>'; return; }
  const parts = await Promise.all(active.map(async t => `<div class="change-ticket">${esc(t.id)}</div>` + changeRows(await fetchChanges(t.id), 6)));
  box.innerHTML = parts.join('');
}

// t-5ef8: the rail's Sprint progress card, read through the public API only (GET /api/v1/pipeline, /api/v1/sprint/<id>, /api/v1/events),
// so a third-party widget can draw the same card. The nodes are read once per tab (the reader runs a script); the snapshot every tick; the
// event strip when the snapshot or the needs-you state changed, else every 30 s (session.needs_you and other kinds are not in the snapshot).
const PROGRESS_EVENTS_MS = 30000;
const PROGRESS_REPORTS = [['speccheck', 'spec-review'], ['reviewer', 'review-notes'], ['evaluator', 'eval-report']];   // t-e371: role -> report slug
const PROGRESS_EVENTS_LIMIT = 500;

// the array at key of a /api/v1 answer, or null for anything else (a failed request, a non-JSON body, no such array): never a stale value.
async function v1List(url, key) {
  try {
    const r = await fetch(url);
    if (!r.ok) return null;
    const body = await r.json();
    return body && Array.isArray(body[key]) ? body[key] : null;
  } catch { return null; }
}

// t-e7f6: the board's JSON at url, or null for a failed request or a non-JSON body (the setup line then leaves that half out)
async function jsonOrNull(url) {
  try { const r = await fetch(url); return r.ok ? await r.json() : null; } catch { return null; }
}

// t-59b7: each stamped log's verdict (tools/evidence.sh's own) by log name, or null when the check gave no answer: never a stale one
async function stampVerdicts(id) {
  const a = await jsonOrNull(`/api/ticket-evidence?ticket=${encodeURIComponent(id)}&check=1`);
  return a && a.ok && Array.isArray(a.verdicts)
    ? Object.fromEntries(a.verdicts.map(v => [String(v.name || '').replace(/\.log$/, ''), { kind: v.kind, exit: v.exit }])) : null;
}
// The check runs git per log (about a second), so it never holds the card up: asked when the ticket's events change and again 60 s after the
// last answer (an edit logs no event), one at a time; its answer redraws the card.
const STAMP_CHECK_MS = 60000;
function refreshStampCheck(t, cs, p, key) {
  if (p.checking || (key === p.checkedKey && Date.now() - p.checkedAt < STAMP_CHECK_MS)) return;
  p.checking = true;
  stampVerdicts(t.id).then(v => {
    Object.assign(p, { verdicts: v, checking: false, checkedKey: key, checkedAt: Date.now() });
    if (cs === cockpitState) renderCockpitProgress(t);
  });
}

export async function renderCockpitProgress(t) {
  const cs = cockpitState, box = document.getElementById('ck-progress');
  if (!cs || !box) return;
  if (box.dataset.ticket !== t.id) { box.innerHTML = ''; box.dataset.ticket = t.id; if (cs.progress) cs.progress.html = ''; }   // another tab's card never stays on this one
  const p = cs.progress || (cs.progress = {});
  const unavailable = () => { if (cs === cockpitState) { box.innerHTML = '<div class="spc-ev-empty">Sprint progress unavailable</div>'; p.html = ''; } };
  // one read of the nodes per tab: a render that overlaps another waits on the same request; a failed read is retried next tick
  if (!p.nodes) p.nodes = v1List('/api/v1/pipeline', 'nodes').then(n => { if (!n) p.nodes = null; return n; });
  const served = await p.nodes;
  if (cs !== cockpitState) return;
  if (!served) { unavailable(); return; }
  const snap = await v1List(`/api/v1/sprint/${encodeURIComponent(t.id)}`, 'events');
  if (cs !== cockpitState) return;
  if (!snap) { unavailable(); return; }
  const needsYou = sessionNeedsYou();
  const key = JSON.stringify(snap) + '|' + needsYou;
  if (key !== p.key || Date.now() - (p.eventsAt || 0) >= PROGRESS_EVENTS_MS) {
    const all = await v1List(`/api/v1/events?ticket=${encodeURIComponent(t.id)}&limit=${PROGRESS_EVENTS_LIMIT}`, 'events');   // t-eeb1: the ticket's run
    if (cs !== cockpitState) return;
    if (!all) { p.key = ''; unavailable(); return; }
    p.events = all.filter(e => e && e.data && e.data.ticket === t.id);   // t-985c: for each step's start time; a board older than ticket= sends others' too
    // t-e371: each gate's report (the worktree's copy first, as plan.md): a relayed verdict counts though no event was logged
    const reports = {};
    for (const [role, slug] of PROGRESS_REPORTS) {
      const text = await fetchCockpitDoc(t, slug);
      if (cs !== cockpitState) return;
      if (typeof text === 'string') reports[role] = reportFacts(text);
    }
    p.reports = reports;
    p.key = key;
    p.eventsAt = Date.now();
  }
  // t-e7f6: the preset and template names, read once per tab (a failed read is retried next tick)
  if (!p.setupSrc) p.setupSrc = Promise.all([jsonOrNull('/api/admin/model-tiers/options'), jsonOrNull('/api/pipeline')])
    .then(([o, pipe]) => { if (!o || !pipe) p.setupSrc = null; return { presets: o && Array.isArray(o.presets) ? o.presets : null, pipe: pipe && pipe.ok ? pipe : null }; });
  const src = await p.setupSrc;
  if (cs !== cockpitState) return;
  const planWritten = ckDocHasSubstance('plan', (cs.docSeen || {}).plan);
  const mode = lightFromEvents(ticketMode(t), [...snap, ...(p.events || [])]);   // t-323f: the close's own record, not a stale ticket
  if (needsStampCheck([...snap, ...(p.events || [])])) refreshStampCheck(t, cs, p, JSON.stringify(snap));
  const planTier = String(t.plan_tier || ''), artifacts = { reports: p.reports || {}, wrapup: wrapupRows((cs.docSeen || {}).acceptance), verdicts: p.verdicts };
  const nodes = ticketNodes(served, [...snap, ...(p.events || [])], artifacts, { planTier, mode });   // t-59b7: every card call below reads these
  // t-985c: start times from the ticket's events, the snapshot's (one per kind) filling what the events window no longer holds
  const times = { ...stepStartTimes(nodes, snap, mode), ...stepStartTimes(nodes, p.events || [], mode) };
  // t-fdab: the board's plan_tier and spec_check (walk.PlanTier / walk.Active, the rules sprint approve reads) for the plan stretch
  // a missing spec_check (a failed read, an older board) counts as runs, as a missing Tier does for walk.Active: never a false red
  const plan = { planWritten, planTier, specRuns: t.spec_check !== 'off' };
  const rows = rowStates(nodes, [...snap, ...(p.events || [])], artifacts, plan);   // t-bcc1; t-e371: + reports, Wrapup Gates
  const setup = setupLine(snap.find(e => e && e.kind === 'sprint.started'), src.presets, src.pipe);
  const stamps = buildStamps([...snap, ...(p.events || [])]);   // t-bdba
  const live = { ...sprintProgress(nodes, snap, { ...plan, needsYou, mode, working: sessionWorking() }), times, rows, stamps, setup };
  const html = progressCardHtml(nodes, mode, live);
  if (html !== p.html || !box.firstChild) { box.innerHTML = html; p.html = html; }   // an unchanged card is not redrawn: the pulse keeps running, a screen reader is not re-told
}

// t-1543: this file's load-time code; board-main.js runs it after every module has loaded.
export function initCockpitRail() {
  window.addEventListener('canon:tabs-changed', () => renderTabStrip());   // t-d0ed: a scratch rename changes a pill's tooltip
  initPane(() => applyPane(activeTabId, document.getElementById('cockpit-overlay').classList.contains('open'), cockpitTabs));   // t-ccf5
  ['keydown', 'keypress', 'keyup'].forEach(type => document.addEventListener(type, e => {
    if (window.parent === window) return;
    if (type === 'keydown' && boardKeyBlocked(e)) { boardKeys.cancel(); return; }
    boardKeys.handle(e);
  }, true));

  // t-448b: Cmd/Ctrl+A with focus in the board (a click on the rail or a button) selected every rail line. On the session page, outside a
  // field, it selects the terminal's text instead; with no terminal to ask it selects nothing.
  document.addEventListener('keydown', e => {
    if (e.key.toLowerCase() !== 'a' || !(e.metaKey || e.ctrlKey) || e.altKey || e.shiftKey || boardKeyBlocked(e)) return;
    if (!cockpitState || !document.getElementById('cockpit-overlay').classList.contains('open')) return;
    e.preventDefault();
    if (cockpitState.iframeEl) cockpitState.iframeEl.focus();
    postToTab(cockpitState, { type: 'select-all' });
  });

  document.getElementById('ck-end-session').addEventListener('click', async () => {
    if (!cockpitState || cockpitState._ending) return;
    if (state.scratch.get(cockpitState.id)?.term === true) {   // t-2aed
      if (sessionIsLive()) openTerminalCloseConfirm(); else closeTab(cockpitState.id);
      return;
    }
    if (sessionIsLive()) { openLeaveConfirm(); return; }
    const tab = cockpitState;
    const detached = await findLiveDaemonSession(tab.id, { live: true });
    if (cockpitState !== tab || tab._ending) return; // switched tabs (or an end began) during the lookup
    // Run sprint may have attached while we were looking: then this is a live tab, and tearing it down
    // (or calling it unattached) would be the original orphan bug again.
    if (sessionIsLive()) { openLeaveConfirm(); return; }
    if (detached) { openDetachedSessionNotice(detached); return; }
    teardownCockpit();
  });
}
