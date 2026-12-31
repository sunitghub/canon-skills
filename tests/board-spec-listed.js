#!/usr/bin/env node
// t-e2cf: the board cases the callers list names (`tools/evidence.sh listed`), for tests/run-board-spec.sh --listed.
//   pattern <list>            the --grep that runs them: each title literal and anchored at the end, `${...}` as any text
//   record <list> <report>    one `run-board-spec: listed case <hash> ran|skipped|unmatched` line per case, from a Playwright JSON report
'use strict';
const fs = require('fs');

const ESC = { n: '\n', t: '\t', r: '\r', b: '\b', f: '\f', v: '\v', 0: '\0' };

// The title as written in the source -> the pieces of the case's name between its interpolations.
function pieces(src) {
  const out = [''];
  for (let i = 0; i < src.length; i++) {
    const c = src[i];
    if (c === '\\' && i + 1 < src.length) {
      const rest = src.slice(i + 1);
      const hex = rest.match(/^u\{([0-9a-fA-F]+)\}|^u([0-9a-fA-F]{4})|^x([0-9a-fA-F]{2})/);
      if (hex) { out[out.length - 1] += String.fromCodePoint(parseInt(hex[1] || hex[2] || hex[3], 16)); i += hex[0].length; }
      else { out[out.length - 1] += Object.prototype.hasOwnProperty.call(ESC, src[i + 1]) ? ESC[src[i + 1]] : src[i + 1]; i++; }
    } else if (c === '$' && src[i + 1] === '{') {
      let depth = 0, quote = '', j = i + 1;
      for (; j < src.length; j++) {
        const d = src[j];
        if (quote) { if (d === '\\') j++; else if (d === quote) quote = ''; }   // a brace in a string closes nothing
        else if (d === "'" || d === '"' || d === '`') quote = d;
        else if (d === '{') depth++;
        else if (d === '}' && --depth === 0) break;
      }
      out.push('');
      i = j;
    } else out[out.length - 1] += c;
  }
  return out;
}

const one = (title) => pieces(title).map((p) => p.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&')).join('.*') + '$';

function cases(list) {
  return fs.readFileSync(list, 'utf8').split('\n').filter((l) => l.startsWith('case\t')).map((l) => {
    const f = l.split('\t');
    return { hash: f[1], title: f.slice(3).join('\t') };
  });
}

// /.../ with no flags: Playwright reads a bare string as case-insensitive.
const pattern = (list) => '/(?:' + cases(list).map((c) => one(c.title)).join('|') + ')/';

function titles(report) {
  const out = [];
  const walk = (s) => { for (const sp of s.specs || []) out.push({ title: sp.title, skipped: (sp.tests || []).length > 0 && sp.tests.every((t) => t.status === 'skipped') }); for (const c of s.suites || []) walk(c); };
  for (const s of JSON.parse(fs.readFileSync(report, 'utf8')).suites || []) walk(s);
  return out;
}

const [mode, list, report] = process.argv.slice(2);
if (mode === 'pattern' && list) process.stdout.write(pattern(list));
else if (mode === 'record' && list && report) {
  const ran = titles(report);
  for (const c of cases(list)) {
    const re = new RegExp(one(c.title));
    const hits = ran.filter((t) => re.test(t.title));
    console.log(`run-board-spec: listed case ${c.hash} ${!hits.length ? 'unmatched' : hits.every((t) => t.skipped) ? 'skipped' : 'ran'}`);
  }
} else { console.error('usage: board-spec-listed.js pattern <list> | record <list> <report>'); process.exit(2); }
