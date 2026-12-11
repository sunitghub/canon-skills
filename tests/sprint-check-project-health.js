#!/usr/bin/env node
// sprint-check-project-health (t-65ed): static/project-health.js, the one reader of a project's setup state (skills check + GitHub doctor).
// Protects the desktop sidebar's alert icon, the board rail's Project panel (Factory/Skills rows) and Factory's doctor cache: a read that
// failed is `unknown` (no false alarm), no origin is `notset`, and doctor runs never overlap.
const path = require('path');
const { pathToFileURL } = require('url');
let fails = 0;
const ok = (name, cond, detail) => { if (cond) console.log('  ok   ' + name); else { fails++; console.log('  FAIL ' + name + (detail != null ? '  => ' + JSON.stringify(detail) : '')); } };
(async () => {
  const H = await import(pathToFileURL(path.join(__dirname, '..', 'tools', 'sprint-check-app', 'static', 'project-health.js')).href);
  const doc = checks => ({ ok: true, doctor: { checks } });
  const c = (id, status) => ({ id, status });
  ok('no origin check ok, another bad: needs', H.githubState(doc([c('gh', 'bad'), c('origin', 'ok')])) === 'needs');
  ok('origin bad: notset', H.githubState(doc([c('gh', 'ok'), c('origin', 'bad')])) === 'notset');
  ok('repo bad: notset', H.githubState(doc([c('repo', 'bad')])) === 'notset');
  ok('none bad: ready', H.githubState(doc([c('gh', 'ok'), c('tests', 'warn')])) === 'ready');
  ok('HTTP error: unknown', H.githubState({ ok: false, output: 'HTTP 500' }) === 'unknown');
  ok('no checks array: unknown', H.githubState({ ok: true, doctor: {} }) === 'unknown' && H.githubState(null) === 'unknown');
  ok('skills problems: bad with text', JSON.stringify(H.skillsState({ ok: true, skills: [{ name: 'sprint', problems: ['missing link .claude/skills'] }] })) === JSON.stringify({ state: 'bad', problems: ['sprint: missing link .claude/skills'] }));
  ok('skills clean: ok', H.skillsState({ ok: true, skills: [{ name: 'sprint', problems: [] }] }).state === 'ok');
  ok('skills check that could not run: unknown, never a problem', H.skillsState({ ok: false, error: 'x' }).state === 'unknown' && H.skillsState(null).state === 'unknown');
  const bad = { skills: { state: 'bad', problems: ['sprint: missing link .claude/skills'] }, github: { state: 'notset' } };
  ok('healthIssues names both', JSON.stringify(H.healthIssues(bad)) === JSON.stringify(['Skills: sprint: missing link .claude/skills', 'GitHub: not set up']));
  ok('healthIssues: needs setup', H.healthIssues({ skills: { state: 'ok', problems: [] }, github: { state: 'needs' } })[0] === 'GitHub: needs setup');
  ok('healthIssues: unknown and healthy are silent', !H.healthIssues({ skills: { state: 'unknown', problems: [] }, github: { state: 'unknown' } }).length && !H.healthIssues({ skills: { state: 'ok', problems: [] }, github: { state: 'ready' } }).length);

  // t-6a0f: no sprint skill is a setup gap (none), a folder that is gone comes first and reads nothing
  ok('no skills at all: none', H.skillsState({ ok: true, skills: [], issues: 0 }).state === 'none');
  ok('other skills but no sprint: none', H.skillsState({ ok: true, skills: [{ name: 'efficiency', problems: [] }] }).state === 'none');
  ok('none names the gap', JSON.stringify(H.healthIssues({ skills: { state: 'none', problems: [] }, github: { state: 'ready' } })) === JSON.stringify(['Skills: sprint not set up']));
  ok('missing first, then the rest', JSON.stringify(H.healthIssues({ missing: true, path: '/p/ToDo', skills: { state: 'none', problems: [] }, github: { state: 'notset' } })) === JSON.stringify(['Folder not found: /p/ToDo', 'Skills: sprint not set up', 'GitHub: not set up']));
  {
    let asked = 0; const was = global.fetch; global.fetch = async () => { asked++; return { ok: true, json: async () => ({}) }; };
    const m = await H.projectHealth('gone', true, { id: 'gone', path: '/p/gone', missing: true });
    ok('a missing project: no skills or doctor read', asked === 0 && m.missing === true && JSON.stringify(H.healthIssues(m)) === JSON.stringify(['Folder not found: /p/gone']), { asked, m });
    global.fetch = was;
  }
  // the read: one fetch per project inside the TTL, doctor runs one at a time, a failed doctor is not cached
  let live = 0, maxLive = 0; const calls = { doctor: 0, skills: 0 };
  global.fetch = async url => {
    if (url.startsWith('/api/skills-health')) { calls.skills++; return { ok: true, json: async () => ({ ok: true, skills: [] }) }; }
    calls.doctor++; live++; maxLive = Math.max(maxLive, live);
    await new Promise(r => setTimeout(r, 10)); live--;
    return { ok: true, json: async () => ({ ok: true, doctor: { checks: [c('gh', 'ok')] } }) };
  };
  await Promise.all(['a', 'b', 'c'].map(p => H.projectHealth(p)));
  ok('three projects: doctor runs never overlap', maxLive === 1 && calls.doctor === 3, { maxLive, calls });
  await H.projectHealth('a'); await H.projectHealth('a');
  ok('inside the TTL a project is read once', calls.doctor === 3 && calls.skills === 3, calls);
  let seen = null; global.document = { dispatchEvent: e => { seen = e; } }; global.CustomEvent = class { constructor(t, o) { this.type = t; this.detail = o && o.detail; } };
  H.invalidateHealth('a');
  ok('invalidateHealth notifies with the id and the next read asks again', seen && seen.type === 'canon-project-health' && seen.detail.pid === 'a');
  await H.projectHealth('a');
  ok('after invalidate the doctor is asked again', calls.doctor === 4, calls);
  // the doctor runs gh: it is cached for DOCTOR_TTL (5 min), the skills check only for HEALTH_TTL (30 s); Refresh skills keeps the doctor entry
  const realNow = Date.now; let t0 = realNow();
  Date.now = () => t0;
  await H.projectHealth('t'); const d0 = calls.doctor, s0 = calls.skills;
  t0 += 60000; await H.projectHealth('t');
  ok('after 60 s skills are read again, the doctor is not (gh is slow)', calls.skills === s0 + 1 && calls.doctor === d0, calls);
  t0 += 5 * 60000; await H.projectHealth('t');
  ok('after 5 min the doctor is read again', calls.doctor === d0 + 1, calls);
  H.invalidateHealth('t', true); await H.projectHealth('t');
  ok('invalidateHealth(pid, true) keeps the doctor entry', calls.doctor === d0 + 1, calls);
  Date.now = realNow;
  global.fetch = async () => { throw new Error('offline'); };
  const h = await H.projectHealth('z');
  ok('offline: both unknown, no alert', h.skills.state === 'unknown' && h.github.state === 'unknown' && !H.healthIssues(h).length, h);
  global.fetch = async () => ({ ok: true, json: async () => ({ ok: true, doctor: { checks: [c('origin', 'bad')] } }) });
  const again = await H.projectHealth('z');
  ok('a failed read was not cached: z reads again', again.github.state === 'notset', again);
  process.exit(fails ? 1 : 0);
})();
