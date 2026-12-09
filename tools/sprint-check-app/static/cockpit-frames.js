// t-138a: the shell's model of what each project shows, as a browser chrome owns its tab strip: ordered frames, the active one
// per project, the last project. Pages (the boards) only report into it through the messages that already exist; observers listen
// for the data-less `canon-frames` event and re-read the getters. A frame id is 'board', a ticket's session (t-xxxx) or a scratch
// session or Terminal (s-xxxx). No imports and no message listener: the router (t-7872 item 8) comes later.
const LS = 'canon-frames';
const FRAME_ID_RE = /^(board|[ts]-[a-z0-9]{4})$/;
let lastPid = '';
let active = {};   // pid -> frame id
let list = {};     // pid -> the session tabs its board has open, in its order (the board is always first, so it is not stored)
let loaded = false;

function load() {
  if (loaded) return; loaded = true;
  try {
    const s = JSON.parse(localStorage.getItem(LS) || 'null');
    if (!s || typeof s !== 'object') return;
    if (typeof s.last === 'string') lastPid = s.last;
    if (s.active && typeof s.active === 'object') for (const [pid, id] of Object.entries(s.active)) if (typeof id === 'string' && FRAME_ID_RE.test(id)) active[pid] = id;
  } catch { /* no storage or a bad value: start empty */ }
}
function commit() {
  try { localStorage.setItem(LS, JSON.stringify({ last: lastPid, active })); } catch { /* private mode: lasts the page */ }
  if (typeof document !== 'undefined') document.dispatchEvent(new CustomEvent('canon-frames'));
}

export function lastProject() { load(); return lastPid; }
export function activeFrame(pid) { load(); return active[pid] || 'board'; }
export function frames(pid) { return (list[pid] || []).slice(); }

export function setLastProject(pid) {
  load();
  if (!pid || pid === lastPid) return false;
  lastPid = pid; commit(); return true;
}
// The frame a project's board reports in view ('' or 'board' = the Board alone). A malformed id changes nothing.
export function setActiveFrame(pid, id) {
  load();
  id = id || 'board';
  if (!pid || !FRAME_ID_RE.test(id) || active[pid] === id || (!active[pid] && id === 'board')) return false;
  if (id === 'board') delete active[pid]; else active[pid] = id;
  commit(); return true;
}
// The session tabs a project's board reports open (t-6f1d: a plain-closed tab is still a live session, so the poll cannot say). A
// stored active frame that is not among them falls back to the Board.
export function setFrames(pid, ids) {
  load();
  const next = [...new Set(ids.filter(id => FRAME_ID_RE.test(id) && id !== 'board'))];
  const was = list[pid] || [];
  const same = next.length === was.length && next.every((id, i) => id === was[i]);
  const gone = active[pid] && !next.includes(active[pid]);
  if (same && !gone) return false;
  list[pid] = next;
  if (gone) delete active[pid];
  commit(); return true;
}
// A closed project tab: its frames go with it; the stored last project stays so a launch can reopen it.
export function forgetProject(pid) {
  load();
  if (!(pid in list) && !(pid in active)) return false;
  delete list[pid]; delete active[pid];
  commit(); return true;
}
