#!/usr/bin/env node
// minutes.js (t-e590): where one bench session's wall time went, as ten tab-separated values in COLUMNS' order. Reads only its arguments,
// so run.sh's raw copy of a session gives the row's numbers again. A value that cannot be known prints n/a, never 0.
//   minutes.js <transcript.jsonl> <subagents dir> <events dir | -> <ticket id | ->
// Two splits, each summing to min_session (the transcript's first to last line): by stage (canon's events) and by activity
// (gates, then test commands, then other tools; the rest is the model's own turns). README.md says what each column means.
const fs = require('fs'), path = require('path');
const COLUMNS = ['min_session', 'min_plan', 'min_build', 'min_close', 'min_outside', 'min_gates', 'min_tests', 'min_tools', 'min_model', 'gate_minutes'];
const GATES = { 'canon-spec-checker': 'speccheck', 'canon-reviewer': 'reviewer', 'canon-evaluator': 'evaluator' };

const files = (dir, re) => { try { return fs.readdirSync(dir, { withFileTypes: true }).filter(e => e.isFile() && re.test(e.name)).map(e => path.join(dir, e.name)).sort(); } catch { return []; } };
const lines = f => { let s; try { s = fs.readFileSync(f, 'utf8'); } catch { return []; }
  return s.split('\n').flatMap(raw => { try { const j = JSON.parse(raw); return j && typeof j === 'object' ? [{ j, raw }] : []; } catch { return []; } }); };
const at = v => { const t = Date.parse(v); return Number.isNaN(t) ? null : t; };
const span = ls => { const ts = ls.map(l => at(l.j.timestamp)).filter(t => t !== null); return ts.length ? [Math.min(...ts), Math.max(...ts)] : null; };

// A test command at a command's start, also after a shell word (`if`, `!`, `do`), in `bash -c '...'`, "$(...)" and backticks.
// README.md lists the forms seen; a pattern cannot know every way to run a test, so any other counts as another tool. Heredocs are dropped and
// quoted text becomes one word first: `sprint start --quick --test "node --test"` runs no test.
const TEST = /^(?:\w+=\S*\s+|(?:if|elif|while|until|then|else|do|!|exec|command|nohup)\s+|time\s+(?:-\S+\s+)*|env\s+(?:-u\s+\S+\s+|-\S+\s+)*|(?:bash|sh|zsh)\s+(?:-\S+\s+)*|timeout\s+(?:-[ks]\s+\S+\s+|-\S+\s+)*\S+\s+)*(?:(?:\S*\/)?node\s(?:.*\s)?--test\b|(?:\S*\/)?npm\s+(?:run\s+)?test\b|(?:\S*\/)?scripts\/test\.sh\b|(?:\S*\/)?sprint\s+(?:evidence\s+stamp|fast-evidence)\b)/;
const oneWord = text => text.startsWith('-') ? 'Q' : text.replace(/[\s;&|(){}`]/g, '_');
const isTest = cmd => String(cmd || '').replace(/<<-?\s*(['"]?)(\w+)\1[\s\S]*?\n\s*\2(?=\n|$)/g, '')
  .replace(/\b((?:ba|z)?sh\s+(?:-\S+\s+)*-\w*c)\s+(?:'([^']*)'|"((?:\\.|[^"\\])*)")/g, (_, sh, a, b) => `${sh};${a ?? b};`)
  .replace(/'([^']*)'|"((?:\\.|[^"\\])*)"/g, (_, a, b) => a !== undefined ? oneWord(a) : oneWord(b) + [...b.matchAll(/\$\(([^()]*)\)|`([^`]*)`/g)].map(m => `;${m[1] ?? m[2]};`).join(''))
  .split(/[;&|\n(){}`]+/).some(part => TEST.test(part.trim()));

const total = iv => { let sum = 0, end = -Infinity; for (const [a, b] of iv.filter(([a, b]) => b > a).sort((x, y) => x[0] - y[0])) { if (b > end) { sum += b - Math.max(a, end); end = b; } } return sum; };

function split(transcript, subDir, eventsDir, ticket) {
  const out = Object.fromEntries(COLUMNS.map(c => [c, null]));
  const main = lines(transcript), session = span(main);
  if (!session) return out;
  const [t0, t1] = session, clip = ([a, b]) => [Math.max(a, t0), Math.min(b, t1)];
  out.min_session = t1 - t0;

  // Activity. A background command ends at its task notification, not at the tool_result that says it was launched.
  const calls = new Map(), tests = [], tools = [], gates = [], runs = [];
  for (const { j, raw } of main) {
    const t = at(j.timestamp); if (t === null) continue;
    for (const b of Array.isArray(j.message && j.message.content) ? j.message.content : []) {
      if (b && b.type === 'tool_use') calls.set(b.id, { from: t, to: null, bg: !!(b.input && b.input.run_in_background), test: b.name === 'Bash' && isTest(b.input && b.input.command) });
      if (b && b.type === 'tool_result' && calls.has(b.tool_use_id)) { const c = calls.get(b.tool_use_id); if (c.to === null) c.to = t; }
    }
    for (const m of raw.matchAll(/<tool-use-id>([\w-]+)<\/tool-use-id>/g)) { const c = calls.get(m[1]); if (c && c.bg && !c.done) { c.to = t; c.done = true; } }
  }
  for (const c of calls.values()) (c.test ? tests : tools).push(clip([c.from, c.to === null ? t1 : c.to]));
  for (const f of files(subDir, /^agent-.*\.jsonl$/)) {
    const s = span(lines(f).filter(l => l.j.type === 'user' || l.j.type === 'assistant')); if (!s) continue;   // its attachment lines carry the parent session's older times
    let type = ''; try { type = JSON.parse(fs.readFileSync(f.replace(/\.jsonl$/, '.meta.json'), 'utf8')).agentType; } catch {}
    const role = Object.hasOwn(GATES, type) ? GATES[type] : 'other';
    (role === 'other' ? tools : gates).push(clip(s)); runs.push({ role, from: s[0], ms: s[1] - s[0] });
  }
  const g = total(gates), gt = total([...gates, ...tests]), all = total([...gates, ...tests, ...tools]);
  Object.assign(out, { min_gates: g, min_tests: gt - g, min_tools: all - gt, min_model: t1 - t0 - all });
  if (runs.length) out.gate_minutes = runs.sort((a, b) => a.from - b.from).map(r => `${r.role}=${(r.ms / 60000).toFixed(2)}`).join(';');

  // Stages. The first event of each kind counts; a light close often has no close.started, so the first sign of the close is used.
  // `-` for either argument matches no event, so every stage reads n/a.
  const ev = files(eventsDir, /^\d{4}-\d\d-\d\d\.jsonl$/).flatMap(lines).map(l => l.j).filter(e => e.data && e.data.ticket === ticket && at(e.ts) !== null)
    .map(e => ({ kind: e.kind, role: e.data.role, t: at(e.ts) })).sort((a, b) => a.t - b.t);
  const first = (from, ok, to = Infinity) => { if (from === null) return null; const e = ev.find(x => x.t >= from && x.t <= to && ok(x)); return e ? e.t : null; };
  const start = first(-Infinity, e => e.kind === 'sprint.started'), end = first(start, e => e.kind === 'sprint.completed'), upTo = end === null ? Infinity : end;
  const approved = first(start, e => e.kind === 'plan.approved', upTo);
  const closing = first(approved, e => e.kind === 'close.started' || e.kind === 'close.confirmed' || (e.kind === 'gate.started' && e.role !== 'speccheck'), upTo);
  const between = (a, b) => { if (a === null || b === null) return null; const [x, y] = clip([a, b]); return Math.max(0, y - x); };
  Object.assign(out, { min_plan: between(start, approved), min_build: between(approved, closing), min_close: between(closing, end) });
  const inside = between(start, end); out.min_outside = inside === null ? null : t1 - t0 - inside;
  return out;
}

const print = o => COLUMNS.map(c => o[c] === null ? 'n/a' : typeof o[c] === 'number' ? (o[c] / 60000).toFixed(2) : o[c]).join('\t');
if (process.argv.length !== 6) { console.error('usage: minutes.js <transcript.jsonl> <subagents dir> <events dir | -> <ticket id | ->'); process.exit(2); }
console.log(print(split(...process.argv.slice(2))));
