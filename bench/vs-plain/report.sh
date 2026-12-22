#!/usr/bin/env bash
# report.sh — t-e85f: the canon-vs-plain table from run.sh's rows, as Markdown. Per arm and step: kept rows (status ok) and dropped
# ones (failed, incomplete, contaminated, named with their reasons below the table), mean $, mean minutes, hidden tests passed,
# $ per passing test (sum of $ over sum of passes; n/a when nothing passed), and for canon the mean token-spend phases and gate tokens.
# t-e9df: rows also split by the close that ran (run.sh's close column: light | full | n/a); each canon group is set against the
# mean of the ok plain rows at its step (x plain $, x plain min), its gate share (gates over planning + implementation + gates), and
# the 2x line (<=2x: yes only when both ratios are at most 2 and its mean passed is at least plain's).
# t-fe6e: every group also gets cache hit (the sum of cache_read over the sum of input + cache_read + cache_write, kept rows), the mean
# cache read, the mean turns and the mean turns to the first edit (t-e6b7): canon's cost is the volume it re-reads, not a low hit ratio (t-e9df: 95-96% hit, 2.4-5.3M read a step).
# t-e590: a second table, where the minutes go (run.sh's min_* columns, minutes.js), means over the same ok rows.
#   bench/vs-plain/report.sh [results.tsv]
set -euo pipefail
BENCH="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
f="${1:-$BENCH/results/results.tsv}"
[[ -f "$f" ]] || { echo "report.sh: no results file: $f" >&2; exit 1; }
command -v node >/dev/null || { echo "report.sh: needs node" >&2; exit 1; }
node - "$f" <<'EOF'
const fs = require('fs');
const lines = fs.readFileSync(process.argv[2], 'utf8').split('\n').filter(Boolean);
const head = lines.shift().split('\t');
const rows = lines.map(l => Object.fromEntries(l.split('\t').map((v, i) => [head[i], v])));
const num = v => { const m = /^([0-9.]+)([kM]?)$/.exec(v || ''); return m ? Number(m[1]) * ({ k: 1e3, M: 1e6 }[m[2]] || 1) : null; };
const mean = xs => { const v = xs.filter(x => x !== null); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
const fmt = (x, d = 2) => x === null ? 'n/a' : x.toFixed(d);
const tok = x => x === null ? 'n/a' : x >= 1e6 ? (x / 1e6).toFixed(1) + 'M' : Math.round(x / 1e3) + 'k';
const gateTok = (r, names) => { if (!r.gate_runs || r.gate_runs === 'n/a') return null; let s = 0, any = false;
  for (const g of r.gate_runs.split(';')) { const m = /^([^=]+)=([0-9]+)tok/.exec(g); if (m && names.includes(m[1])) { s += Number(m[2]); any = true; } } return any ? s : null; };
const groups = new Map();
for (const r of rows) { const k = `${r.arm}\t${r.step}\t${r.close || 'n/a'}`; if (!groups.has(k)) groups.set(k, []); groups.get(k).push(r); }
const isPlain = arm => arm.startsWith('plain');
const plainAt = step => { const k = rows.filter(r => isPlain(r.arm) && r.step === step && r.status === 'ok');
  return k.length ? { cost: mean(k.map(r => num(r.cost_usd))), min: mean(k.map(r => num(r.minutes))), passed: mean(k.map(r => num(r.passed))) } : null; };
const ratio = (a, b) => a === null || b === null || !b ? null : a / b;
const out = ['| arm | step | close | kept | dropped | mean $ | mean min | passed (mean / total) | $ per passing test | x plain $ | x plain min | ≤2x | planning | implementation | gates | gate share | spec check + reviewer tok | cache hit | cache read | turns | turns to edit |',
             '|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|'];
const mins = ['', 'Where the minutes go (each group of columns after session sums to it; README.md says what they mean):', '',
              '| arm | step | close | kept | session | plan | build | close stage | outside | gates | tests | other tools | model | each gate |', '|---|---|---|---|---|---|---|---|---|---|---|---|---|---|'];
const eachGate = kept => { const by = new Map();   // role -> its minutes over the kept rows, shown as the mean per row
  for (const r of kept) for (const m of (r.gate_minutes || '').matchAll(/([a-z]+)=([0-9.]+)/g)) by.set(m[1], (by.get(m[1]) || 0) + Number(m[2]));
  return by.size ? [...by].map(([role, m]) => `${role} ${fmt(m / kept.length, 1)}`).join(', ') : 'n/a'; };
const notes = [];
for (const k of [...groups.keys()].sort()) {
  const all = groups.get(k), kept = all.filter(r => r.status === 'ok'), dropped = all.filter(r => r.status !== 'ok');
  for (const r of dropped) notes.push(`- ${r.arm} run ${r.run} step ${r.step}: ${r.status} (${r.reason || 'no reason'})`);
  const [arm, step, close] = k.split('\t');
  const sumCost = kept.reduce((a, r) => a + (num(r.cost_usd) || 0), 0), sumPass = kept.reduce((a, r) => a + (num(r.passed) || 0), 0);
  mins.push(`| ${arm} | ${step} | ${close} | ${kept.length} | ` + ['session', 'plan', 'build', 'close', 'outside', 'gates', 'tests', 'tools', 'model']
    .map(c => fmt(mean(kept.map(r => num(r['min_' + c]))), 1)).join(' | ') + ` | ${eachGate(kept)} |`);
  const canon = !isPlain(arm);   // canon, canon-lean (t-8882) and any canon label (t-e9df) carry the split
  const mCost = mean(kept.map(r => num(r.cost_usd))), mMin = mean(kept.map(r => num(r.minutes))), mPass = mean(kept.map(r => num(r.passed)));
  const pl = canon ? plainAt(step) : null, xc = pl ? ratio(mCost, pl.cost) : null, xm = pl ? ratio(mMin, pl.min) : null;
  let two = 'n/a';
  if (xc !== null && xm !== null && mPass !== null && pl.passed !== null) two = xc <= 2 + 1e-9 && xm <= 2 + 1e-9 && mPass >= pl.passed ? 'yes' : 'no';
  const mPlan = mean(kept.map(r => num(r.planning))), mImpl = mean(kept.map(r => num(r.implementation))), mGates = mean(kept.map(r => num(r.gates)));
  const share = mPlan === null || mImpl === null || mGates === null || !(mPlan + mImpl + mGates) ? 'n/a' : Math.round(100 * mGates / (mPlan + mImpl + mGates)) + '%';
  const sums = kept.reduce((s, r) => { const i = num(r.input_tokens), c = num(r.cache_read), w = num(r.cache_write);
    return i === null || c === null || w === null ? s : { read: s.read + c, all: s.all + i + c + w }; }, { read: 0, all: 0 });
  const cache = `${sums.all > 0 ? (100 * sums.read / sums.all).toFixed(1) + '%' : 'n/a'} | ${tok(mean(kept.map(r => num(r.cache_read))))} | ${fmt(mean(kept.map(r => num(r.turns))), 1)} | ${fmt(mean(kept.map(r => num(r.first_edit_turn))), 1)} |`;
  out.push(`| ${arm} | ${step} | ${close} | ${kept.length} | ${dropped.length} | ${fmt(mCost)} | ${fmt(mMin, 1)} | ` +
    `${fmt(mPass, 1)} / ${kept[0] ? kept[0].total : 'n/a'} | ${kept.length && sumPass > 0 ? (sumCost / sumPass).toFixed(3) : 'n/a'} | ` +
    (canon ? `${fmt(xc)} | ${fmt(xm)} | ${two} | ${tok(mPlan)} | ${tok(mImpl)} | ${tok(mGates)} | ${share} | ${tok(mean(kept.map(r => gateTok(r, ['speccheck', 'reviewer']))))} | ${cache}`
           : `n/a | n/a | n/a | n/a | n/a | n/a | n/a | n/a | ${cache}`));
}
console.log([...out, ...mins].join('\n'));
if (notes.length) console.log('\nDropped rows (not in the means):\n' + notes.join('\n'));
EOF
