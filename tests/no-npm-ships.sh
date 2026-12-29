#!/usr/bin/env bash
# no-npm-ships (t-69d8): `npx canon-skills` brings no other npm package to a user's machine and runs no npm script there. package.json may name dev dependencies
# only, npm ships bin/ and nothing else of ours, and every file in bin/ loads Node built-ins or its own neighbours. Prod path: the package users install.
# The reader takes no JavaScript apart: every `require` and `import` word in bin/ must be a form it can read, so one in a comment fails too
# (reword the comment). That way it can refuse too much, never miss a load.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
command -v node >/dev/null 2>&1 || fail "no-npm-ships: node is missing, so nothing was checked"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/check.js" <<'JS'
const fs = require('fs'), path = require('path'), mod = require('module');
const root = path.resolve(process.argv[2]), bin = path.join(root, 'bin'), bad = [];
const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
for (const k of ['dependencies', 'optionalDependencies', 'peerDependencies', 'bundleDependencies', 'bundledDependencies']) {
  const v = pkg[k];   // an object, a list, or (bundle*) true for all of them
  if (v && (typeof v !== 'object' || Object.keys(v).length)) bad.push(`package.json has ${k}: npm installs them for a user`);
}
for (const s of ['preinstall', 'install', 'postinstall', 'prepare'])
  if (pkg.scripts && s in pkg.scripts) bad.push(`package.json has a ${s} script: npm runs it on a user's machine`);
if (JSON.stringify(pkg.files) !== '["bin/"]') bad.push(`package.json files is ${JSON.stringify(pkg.files)}, not ["bin/"]`);

const builtin = (n) => mod.builtinModules.includes(n) || (n.startsWith('node:') && (mod.isBuiltin ? mod.isBuiltin(n) : mod.builtinModules.includes(n.slice(5))));
const check = (file, spec) => {
  if (builtin(spec)) return;
  if (/^\.\.?(\/|$)/.test(spec)) {
    if (!(path.resolve(path.dirname(file), spec) + path.sep).startsWith(bin + path.sep)) bad.push(`${path.relative(root, file)} loads '${spec}', outside bin/`);
  } else bad.push(`${path.relative(root, file)} loads '${spec}', not a Node built-in`);
};
const LIT = '([\'"`])([^\'"`\\\\$\\n]+)\\1';   // a plain literal: no escape, no ${}
const call = new RegExp(`^\\s*\\(\\s*${LIT}\\s*\\)`), from = new RegExp(`^[\\w\\s{},*$]*?${LIT}`);
const scan = (file) => {
  const src = fs.readFileSync(file, 'utf8');
  for (const m of src.matchAll(/\b(require|import|createRequire)\b/g)) {
    const rest = src.slice(m.index + m[0].length);
    if (m[1] === 'require' && /^\.main\b/.test(rest)) continue;
    const hit = m[1] === 'createRequire' ? null : call.exec(rest) || (m[1] === 'import' ? from.exec(rest) : null);
    if (hit) check(file, hit[2]);
    else bad.push(`${path.relative(root, file)}:${src.slice(0, m.index).split('\n').length} has ${m[1]} with a name that cannot be read`);
  }
  for (const m of src.matchAll(new RegExp(`\\bexport\\b[\\w\\s{},*$]*\\bfrom\\s*${LIT}`, 'g'))) check(file, m[2]);
};
let n = 0;
const walk = (dir) => {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const f = path.join(dir, e.name);
    if (e.isDirectory()) walk(f);
    else if (!e.isFile() || !e.name.endsWith('.js')) bad.push(`${path.relative(root, f)} is not a .js file`);
    else { n++; scan(f); }
  }
};
walk(bin);
if (!n) bad.push('bin/ holds no .js file');
if (bad.length) { console.log(bad.join('\n')); process.exit(1); }
console.log(`${n} file(s) in bin/`);
JS
npm_ships_check() { node "$WORK/check.js" "$1" 2>&1; }

real="$(npm_ships_check "$ROOT")" || fail "no-npm-ships: $real"

# one violation at a time, on a copy of what ships: each must fail, and say why
n=0
copy() { rm -rf "$WORK/c"; mkdir "$WORK/c"; cp -R "$ROOT/package.json" "$ROOT/bin" "$WORK/c/"; }
caught() { # <text the check must print>
  local got; n=$((n + 1))
  if got="$(npm_ships_check "$WORK/c")"; then fail "no-npm-ships: a planted '$1' passed: $got"; fi
  [[ "$got" == *"$1"* ]] || fail "no-npm-ships: expected '$1', got: $got"
}
pkg() { # <JavaScript that changes p, the parsed package.json> <text>
  copy; node -e 'const fs = require("fs"), f = process.argv[1], p = JSON.parse(fs.readFileSync(f, "utf8")); eval(process.argv[2]); fs.writeFileSync(f, JSON.stringify(p))' "$WORK/c/package.json" "$1"; caught "$2"
}
js() { copy; printf '%s\n' "$1" >> "$WORK/c/bin/install.js"; caught "$2"; }   # <line added to bin/install.js> <text>
okjs() { local got; copy; printf '%s\n' "$1" >> "$WORK/c/bin/install.js"; echo '' > "$WORK/c/bin/near.js"; got="$(npm_ships_check "$WORK/c")" || fail "no-npm-ships: '$1' must pass, got: $got"; }

for k in dependencies optionalDependencies peerDependencies; do pkg "p.$k = { x: '1' }" "package.json has $k"; done
for k in bundleDependencies bundledDependencies; do pkg "p.$k = ['x']" "package.json has $k"; done
pkg "p.bundleDependencies = true" "package.json has bundleDependencies"
for s in preinstall install postinstall prepare; do pkg "p.scripts.$s = 'x'" "package.json has a $s script"; done
pkg "p.files.push('tools/')" 'files is ["bin/","tools/"]'
pkg "delete p.files" 'files is undefined'
copy; echo x > "$WORK/c/bin/x.node"; caught "bin/x.node is not a .js file"
copy; mkdir "$WORK/c/bin/sub"; echo "require('left-pad')" > "$WORK/c/bin/sub/a.js"; caught "bin/sub/a.js loads 'left-pad'"
copy; rm "$WORK/c/bin/install.js"; caught "bin/ holds no .js file"
js "require('left-pad')" "loads 'left-pad', not a Node built-in"
js "require('node:left-pad')" "loads 'node:left-pad', not a Node built-in"
js "import('left-pad')" "loads 'left-pad', not a Node built-in"
js "import x, { y } from 'left-pad'" "loads 'left-pad', not a Node built-in"
js "import 'left-pad'" "loads 'left-pad', not a Node built-in"
js "export * from 'left-pad'" "loads 'left-pad', not a Node built-in"
js "require('../tools/x.js')" "loads '../tools/x.js', outside bin/"
js "require('/opt/x.js')" "loads '/opt/x.js', not a Node built-in"
js "require('left' + '-pad')" "has require with a name that cannot be read"
js 'require(`${name}`)' "has require with a name that cannot be read"
js "import(name)" "has import with a name that cannot be read"
js "const r = require; r('left-pad')" "has require with a name that cannot be read"
js "createRequire(__filename)('left-pad')" "has createRequire with a name that cannot be read"
for l in "require('node:fs')" "require('fs/promises')" "require('./near')" "import('node:os')" "import fs2 from 'fs'"; do okjs "$l"; done

# a machine without node is a failure, never a skip
nonode="$(path_without node "$WORK/nonode" "$PATH")"
if out="$(PATH="$nonode" bash "${BASH_SOURCE[0]}" 2>&1)"; then fail "no-npm-ships: passed without node: $out"; fi
assert_contains "$out" "node is missing, so nothing was checked"
echo "no-npm-ships: ok ($real, Node built-ins only, dev dependencies only; $n planted breaks caught)"
