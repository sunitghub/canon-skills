// t-65ed: the one owner of "is this project set up": the skills check (GET /api/skills-health) and the GitHub doctor
// (GET /api/github/doctor). The desktop sidebar's alert icon, the board rail's Project panel, the Projects card and Factory read it; nothing
// copies the rule. A read that could not run is `unknown`, never a problem (no false alarm). The doctor runs `gh` per check, so its runs are
// serialised: a sidebar of N projects never starts N at once. No imports: the board and the Cockpit shell both load this file.
export const HEALTH_TTL = 30000;          // the skills check
export const DOCTOR_TTL = 5 * 60000;     // the GitHub doctor runs gh per check: the 60 s poll must not re-run it
const doctors = new Map();   // project id -> { at, p: Promise<{ok, doctor?, output?}> }
const skills = new Map();    // project id -> { at, p: Promise<json|null> }
let doctorQueue = Promise.resolve();
const fresh = (e, force, ttl = HEALTH_TTL) => e && !force && Date.now() - e.at < ttl;

export function fetchDoctor(pid, force) {
  const e = doctors.get(pid);
  if (fresh(e, force, DOCTOR_TTL)) return e.p;
  const run = () => fetch('/api/github/doctor?project=' + encodeURIComponent(pid))
    .then(r => r.ok ? r.json() : { ok: false, output: 'HTTP ' + r.status }, err => ({ ok: false, output: String(err.message || err) }))
    .catch(() => ({ ok: false, output: 'bad answer' }));
  const p = doctorQueue.then(run, run).then(res => { if (!(res && res.ok && res.doctor) && doctors.get(pid) && doctors.get(pid).p === p) doctors.delete(pid); return res; });   // a failed read is tried again next time
  doctors.set(pid, { at: Date.now(), p }); doctorQueue = p;
  return p;
}
function fetchSkills(pid, force) {
  const e = skills.get(pid);
  if (fresh(e, force)) return e.p;
  const p = fetch('/api/skills-health?project=' + encodeURIComponent(pid)).then(r => r.ok ? r.json() : null).catch(() => null);
  skills.set(pid, { at: Date.now(), p });
  return p;
}

export function checksOf(res) { return res && res.ok && res.doctor && Array.isArray(res.doctor.checks) ? res.doctor.checks : null; }
// notset: no GitHub origin/repo; needs: another check is bad; ready: none bad; unknown: no checks could be read
export function githubState(res) {
  const checks = checksOf(res);
  if (!checks) return 'unknown';
  if (checks.some(c => (c.id === 'origin' || c.id === 'repo') && c.status === 'bad')) return 'notset';
  return checks.some(c => c.status === 'bad') ? 'needs' : 'ready';
}
// none: the check ran and the project has no sprint skill, the skill that runs canon's sprints (t-6a0f); bad: a skill reports problems
export function skillsState(h) {
  if (!h || !h.ok) return { state: 'unknown', problems: [] };
  const list = h.skills || [];
  const problems = list.filter(s => s.problems && s.problems.length).map(s => s.name + ': ' + s.problems.join(', '));
  if (problems.length) return { state: 'bad', problems };
  return { state: list.some(s => s.name === 'sprint') ? 'ok' : 'none', problems };
}
// `proj` (the /api/projects entry) when the caller has it: a project whose folder is gone is `missing` and nothing is read from it (t-3ba0)
export async function projectHealth(pid, force, proj) {
  if (proj && proj.missing) return { missing: true, path: proj.path || '', skills: { state: 'unknown', problems: [] }, github: { state: 'unknown' } };
  const [sk, gh] = await Promise.all([fetchSkills(pid, force), fetchDoctor(pid, force)]);
  return { skills: skillsState(sk), github: { state: githubState(gh) } };
}
// What is not set up, one line each; empty when healthy or unknown.
export function healthIssues(h) {
  const out = [];
  if (h && h.missing) out.push('Folder not found: ' + h.path);
  if (h && h.skills && h.skills.state === 'none') out.push('Skills: sprint not set up');
  if (h && h.skills && h.skills.state === 'bad') for (const p of h.skills.problems) out.push('Skills: ' + p);
  if (h && h.github && h.github.state === 'notset') out.push('GitHub: not set up');
  else if (h && h.github && h.github.state === 'needs') out.push('GitHub: needs setup');
  return out;
}
// Tell the pages a project's health changed; the event carries the id only, readers call projectHealth().
export function notifyHealth(pid) {
  if (typeof document !== 'undefined') document.dispatchEvent(new CustomEvent('canon-project-health', { detail: { pid } }));
}
// Drop the entries (the next read asks again) and notify; `keepDoctor` for an action that cannot change GitHub's answer (Refresh skills).
export function invalidateHealth(pid, keepDoctor) { if (!keepDoctor) doctors.delete(pid); skills.delete(pid); notifyHealth(pid); }
