#!/usr/bin/env bash
# callers.sh — t-7f89: what else uses the names a change touched. The list `sprint callers`, `sprint approve`, `pre-gate-check` and the gate
# prompts show. Bash + git + POSIX awk (Git Bash has all three). It informs; the one gate rule on it is
# tools/evidence.sh's, before the evaluator (t-e2cf).
#
#   callers.sh --base <ref> [--head <ref>] [--tsv <file>]   names from the diff (no --head: the working tree, untracked files too)
#   ... --tests <file>   (t-e2cf) also writes path, line, case title for each reference on a real line of a test file (title as written in
#                        the source, empty when the scan gives none); `# incomplete` first at the time cap. --head is then always the diff's
#                        end, even on a modified tree, so the gates' list never takes names from untracked files.
#   callers.sh --plan <file> [--tsv <file>]                 names from the backticked identifiers, #ids, .classes and /api/ routes in <file>
# --max-lines N prints the first N lines and a count of the rest (the pre-gate field and the gate prompts).
#
# t-ec73: two more kinds, from what a non-test code file's hunk removes and does not add back: `text` (quoted, 3-80 bytes, a letter, no
# backslash), looked up between quotes in test files, and `num` (3+ digits), looked up only in the files the diff changes.
# References are read from the checked-out tracked files in one awk pass with a whole-word lookup: `git grep -f` with many patterns took
# over 25 s on canon's tree (t-7f89). A name used more than 20 times is counted, not listed. Docs, vendored folders and .tickets/ are
# skipped. Everything printed comes from the repo, so control characters and backticks are dropped and each line is cut at 200 bytes.
# --tsv writes name, kind, path, line (line 0: a file holding a too-common name); `# incomplete` first when the time cap stopped the scan.
# Exit 0 (a list or a said reason for none), 1 (a git read or the write failed: no list, and --tsv is removed), 2 usage.
set -euo pipefail

base="" head="" plan="" tsv="" tests="" lines=0 max="${CANON_CALLERS_MAX_S:-5}"
usage() { echo "usage: callers.sh --base <ref> [--head <ref>] | --plan <file>  [--tsv <file>] [--tests <file>] [--max-lines N]" >&2; exit 2; }
while (( $# )); do
  case "$1" in
    --base) base="${2-}"; shift 2 || usage ;;
    --head) head="${2-}"; shift 2 || usage ;;
    --plan) plan="${2-}"; shift 2 || usage ;;
    --tsv) tsv="${2-}"; shift 2 || usage ;;
    --tests) tests="${2-}"; shift 2 || usage ;;
    --max-lines) lines="${2-}"; shift 2 || usage; [[ "$lines" =~ ^[0-9]+$ ]] || usage ;;
    *) usage ;;
  esac
done
[[ "$base" != -* && "$head" != -* ]] || usage
[[ "$max" =~ ^[0-9]+$ ]] || max=5

work=""
fail() { printf 'callers: %s\n' "$(printf '%s' "$1" | LC_ALL=C tr -d '[:cntrl:]`' | cut -c1-180)" >&2; exit 1; }
trap '[[ -z "$work" ]] || rm -rf "$work"' EXIT
# the list is written inside a checkout an agent can write: never through a symlinked file or folder
if [[ -n "$tsv" ]]; then
  [[ ! -L "$tsv" && ! -L "$(dirname "$tsv")" && ! -L "$(dirname "$(dirname "$tsv")")" ]] || { echo "callers: $tsv is (under) a symlink; not written" >&2; exit 1; }
  rm -f -- "$tsv"   # an earlier run's list must not survive a run that dies
fi
[[ -n "$base" || -n "$plan" ]] || usage
[[ -z "$plan" ]] || { [[ -f "$plan" && -r "$plan" ]] || fail "cannot read $plan"; plan="$(cd "$(dirname "$plan")" && pwd -P)/$(basename "$plan")"; }
[[ -z "$tsv" ]] || { mkdir -p "$(dirname "$tsv")" || fail "cannot create the folder for $tsv"; tsv="$(cd "$(dirname "$tsv")" && pwd -P)/$(basename "$tsv")"; }
[[ -z "$tests" || "$tests" == /* ]] || tests="$PWD/$tests"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "not a git repository"
cd "$root"
work="$(mktemp -d "${TMPDIR:-/tmp}/callers.XXXXXX")"
export LC_ALL=C
g() { git -c core.quotePath=false "$@"; }

: > "$work/diff"; : > "$work/untracked"; : > "$work/late"
# references are read from the checkout: --head's line numbers hold only while the tree matches it, else compare with the tree
[[ -z "$head" || -n "$tests" ]] || git diff --quiet --no-ext-diff "$head" -- 2>/dev/null || head=""
if [[ -n "$base" ]]; then
  range=("$base"); [[ -z "$head" ]] || range+=("$head")
  g diff -U0 --inter-hunk-context=0 --no-color --no-ext-diff --no-textconv --no-renames --no-relative --src-prefix=a/ --dst-prefix=b/ "${range[@]}" -- > "$work/diff" 2>"$work/err" \
    || fail "git diff failed: $(head -n 1 "$work/err")"
  if [[ -z "$head" ]]; then
    g ls-files -z --others --exclude-standard > "$work/u0" 2>"$work/err" || fail "git ls-files failed: $(head -n 1 "$work/err")"
    since=$SECONDS
    while IFS= read -r -d '' f; do
      [[ ! "$f" =~ (^|/)(node_modules|dist|build|__pycache__|vendor)/ ]] || continue
      (( SECONDS - since <= max )) || { echo "(more untracked files: time cap)" >> "$work/late"; break; }
      [[ "$f" != .tickets/* && -f "$f" && ! -L "$f" && "$f" != *$'\n'* ]] || continue
      printf '%s\n' "$f" >> "$work/untracked"
      rc=0; g diff -U0 --inter-hunk-context=0 --no-color --no-ext-diff --no-textconv --no-index --src-prefix=a/ --dst-prefix=b/ -- /dev/null "$f" >> "$work/diff" 2>"$work/err" || rc=$?
      (( rc <= 1 )) || fail "git diff failed: $(head -n 1 "$work/err")"
    done < "$work/u0"
  fi
fi
# the files references are read from: tracked text files (-I skips binaries) plus new untracked ones
rc=0; g grep --no-color -z -I -l -e '' > "$work/tracked.z" 2>"$work/err" || rc=$?
(( rc <= 1 )) || fail "git grep failed: $(head -n 1 "$work/err")"
# a name with a newline would split into two other paths: said, not read
: > "$work/badnames"
while IFS= read -r -d '' f; do
  if [[ "$f" == *$'\n'* ]]; then printf '%s\n' "${f//$'\n'/?}" >> "$work/badnames"; else printf '%s\n' "$f"; fi
done < "$work/tracked.z" > "$work/tracked"
cat "$work/tracked" "$work/untracked" \
  | { grep -vE '(^|/)(node_modules|dist|build|__pycache__|vendor)/|\.(md|txt|csv|jsonl|log|svg|map|lock|min\.js)$|(^|/)CHANGELOG[^/]*$|^\.tickets/|^\.reports/' || (( $? == 1 )); } > "$work/candidates"
# only regular files are ever opened: a committed symlink could name /dev/zero or a file outside the checkout
lastdir="" linked=0
while IFS= read -r f; do
  d="${f%/*}"; [[ "$d" != "$f" ]] || d=""
  if [[ "$d" != "$lastdir" ]]; then   # a folder swapped for a symlink would lead the read outside the checkout
    lastdir="$d"; linked=0
    while [[ -n "$d" ]]; do [[ ! -L "$d" ]] || linked=1; [[ "$d" == */* ]] || break; d="${d%/*}"; done
  fi
  (( linked )) || [[ ! -f "$f" || -L "$f" ]] || printf '%s\n' "$f"
done < "$work/candidates" > "$work/files"

cat > "$work/names.awk" <<'AWK'
# the diff (or the plan text) -> kind<TAB>name on stdout; changed new-file lines, unsupported and unscanned files to their own files
function out(k, n) { if (length(n) > 2 || k == "key") if (!((k, n) in seen)) { seen[k, n] = 1; print k "\t" n } }
# the last literal segment of a route: `${id}`, `{id}` and `:id` parts are parameters, not names
function route(r,   n, p, i) {
  gsub(/\$?\{[^}]*\}/, "/:/", r); n = split(r, p, "/")
  for (i = n; i > 0; i--) if (p[i] ~ /^[A-Za-z0-9_-]+$/) { if (p[i] != "api") out("route", p[i]); return }
}
function def(l) {
  sub(/^[ \t]+/, "", l); sub(/^export (default )?/, "", l); sub(/^declare /, "", l); sub(/^abstract /, "", l); sub(/^async /, "", l); sub(/^const enum /, "enum ", l)
  if (l ~ /^function([ \t]+\*?|\*)[ \t]*[A-Za-z_$]/) sub(/^function[ \t]*\*?[ \t]*/, "", l)
  else if (l ~ /^(class|def|type|interface|enum) /) sub(/^[a-z]+ /, "", l)
  else if (l ~ /^(const|let|var) [A-Za-z_$][A-Za-z0-9_$]* *[:=]/) sub(/^[a-z]+ /, "", l)
  else if (l ~ /^func /) sub(/^func (\([^)]*\) )?/, "", l)
  else if (l !~ /^[A-Za-z_][A-Za-z0-9_-]*[ \t]*\(\)[ \t]*\{/ && !(kind == "sh" && l ~ /^[A-Za-z_][A-Za-z0-9_-]*[ \t]*\(\)[ \t]*(#.*)?$/)) return ""
  if (kind == "sh") match(l, /^[A-Za-z_][A-Za-z0-9_-]*/); else match(l, /^[A-Za-z_$][A-Za-z0-9_$]*/)
  return substr(l, 1, RLENGTH)
}
function lang(p,   e, first) {
  e = p; sub(/.*\//, "", e)
  if (p ~ /^\.tickets\/|^\.reports\// || e ~ /\.(md|txt)$|^CHANGELOG/) return "doc"
  if (e ~ /\.(js|ts|jsx|tsx|mjs|cjs|html|htm)$/) return "js"
  if (e ~ /\.(py|go)$/) return "code"
  if (e ~ /\.(sh|bash)$/) return "sh"
  if (e ~ /\.(css|scss)$/) return "css"
  if (e ~ /\.(cs|rs|java|kt|rb|php|swift|c|h|cpp|scala|lua|ps1)$/) return "bare"
  if (e !~ /\./ && (p in regular)) { first = ""; getline first < ("./" p); close("./" p); if (first ~ /^#!.*sh/) return "sh" }
  return "other"
}
# `const ta = document.getElementById('cx-text')` anywhere in the changed file: a changed line using `ta.` touches cx-text
function bindings(p,   s, x, v) {
  split("", bound)
  if (!(p in regular)) return
  while ((getline s < ("./" p)) > 0)
    if (match(s, /(const|let|var) [A-Za-z_$][A-Za-z0-9_$]* *= *document\.getElementById\(.[A-Za-z0-9_-]+/)) {
      x = substr(s, RSTART, RLENGTH); v = x; sub(/^[a-z]+ /, "", v); sub(/[ =].*/, "", v); sub(/.*\(./, "", x); bound[v] = x }
  close("./" p)
}
function testpath(p) { return p ~ /(^|\/)(tests?|__tests__)\/|\.(test|spec)\.|_test\.(go|py)$|(^|\/)test_[^\/]*\.py$/ }
function quoted(s, set,   q, t, i, c, n) {
  while (match(s, /["'`]/)) {
    q = substr(s, RSTART, 1); s = substr(s, RSTART + 1); n = length(s); t = ""
    for (i = 1; i <= n; i++) { c = substr(s, i, 1); if (c == q) break; t = t c; if (c == "\\") t = t substr(s, ++i, 1) }
    # no closer: every later q in s is escaped too, so drop them; rescanning from each one took minutes on a 5 KB line
    if (i > n) { gsub(q, " ", s); continue }
    if (length(t) >= 3 && length(t) <= 80 && t ~ /[A-Za-z]/ && t !~ /\\|[[:cntrl:]]/) set[t] = 1
    s = substr(s, i + 1)
  }
}
function numbers(s, set,   p, b) {
  while (match(s, /[0-9]+/)) {
    p = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""; b = substr(s, RSTART + RLENGTH, 1)
    if (RLENGTH >= 3 && p !~ /[A-Za-z0-9_.#-]/ && b !~ /[A-Za-z0-9_.-]/) set[substr(s, RSTART, RLENGTH)] = 1
    s = substr(s, RSTART + RLENGTH)
  }
}
# one hunk's removed texts and numbers that its added lines do not hold
function flush(   t) {
  for (t in rq) if (!(t in aq)) out("text", t)
  for (t in rn) if (!(t in an)) out("num", t)
  split("", rq); split("", aq); split("", rn); split("", an)
}
function changed(l, side,   t, x, y, n, p, i, d, v) {
  sub(/\r$/, "", l)
  if (kind == "doc") return
  if (kind == "other") { if (!(path in other)) { other[path] = 1; print path > notscanned } return }
  if (length(l) > 5000) { if (!(path in long)) { long[path] = 1; print path " (long line)" > notscanned } return }
  if (!testpath(path)) { if (side == "-") { quoted(l, rq); numbers(l, rn) } else { quoted(l, aq); numbers(l, an) } }
  if (kind == "bare") {
    e = path; sub(/.*\./, ".", e); if (!(e in ext)) { ext[e] = 1; print e > unsupported }
    t = l; while (match(t, /[A-Za-z_][A-Za-z0-9_]*/)) { if (RLENGTH >= 5) out("bare", substr(t, RSTART, RLENGTH)); t = substr(t, RSTART + RLENGTH) }
    return
  }
  # indented: functions, types and arrow values count; other indented values are locals
  d = def(l); if (d != "" && (l !~ /^[ \t]/ || l ~ /function|def |func |=[ \t]*(async[ \t]*)?(\([^)]*\)|[A-Za-z_$][A-Za-z0-9_$]*)[ \t]*=>|^[ \t]+(export )?(default )?(declare )?(abstract )?(const )?(class|interface|type|enum) /)) out("fn", d)
  t = l; while (match(t, /\/api\/([A-Za-z0-9_\/:-]|\$?\{[^}]*\})+/)) { route(substr(t, RSTART, RLENGTH)); t = substr(t, RSTART + RLENGTH) }
  if (kind == "css" && (l ~ /\{/ || l ~ /,[ \t]*$/)) {
    t = l; sub(/\{.*/, "", t)
    while (match(t, /[.#][A-Za-z_][A-Za-z0-9_-]*/)) { out("sel", substr(t, RSTART + 1, RLENGTH - 1)); t = substr(t, RSTART + RLENGTH) }
  }
  if (kind != "js" || test) return
  t = l; while (match(t, /(^|[ \t<"'])(id|class|className)=["'][A-Za-z][A-Za-z0-9_ -]*["'$]/)) {
    x = substr(t, RSTART, RLENGTH); sub(/^[^=]*=./, "", x); sub(/["'$]$/, "", x); n = split(x, p, " "); for (i = 1; i <= n; i++) out("sel", p[i]); t = substr(t, RSTART + RLENGTH) }
  t = l; while (match(t, /getElementById\(.[A-Za-z0-9_-]+/)) { out("sel", substr(t, RSTART + 16, RLENGTH - 16)); t = substr(t, RSTART + RLENGTH) }
  if (l ~ /\]\$?\/\.test\((k|key)\)|(^|[^A-Za-z0-9_])(k|key) === '[a-z]'/) {
    t = l; while (match(t, /\[[A-Za-z0-9-]+\]|=== '[a-z]'/)) {
      x = substr(t, RSTART, RLENGTH); gsub(/.-./, "", x); gsub(/[^a-z]/, "", x); for (i = 1; i <= length(x); i++) out("key", substr(x, i, 1)); t = substr(t, RSTART + RLENGTH) }
  }
  t = l; while (match(t, /[A-Za-z_$][A-Za-z0-9_$]*\./)) { v = substr(t, RSTART, RLENGTH - 1); if (v in bound) out("sel", bound[v]); t = substr(t, RSTART + RLENGTH) }
}
mode == "plan" {   # backticked tokens only; a path, option or command is not one of these shapes
  n = split($0, part, "`")
  for (i = 2; i <= n; i += 2) {
    t = part[i]; sub(/\(\)$/, "", t)
    if (t ~ /^\/api\/([A-Za-z0-9_\/:-]|\$?\{[^}]*\})+$/) route(t)
    else if (t ~ /^[#.][A-Za-z_][A-Za-z0-9_-]*$/) out("sel", substr(t, 2))
    else if (t ~ /^[A-Za-z_$][A-Za-z0-9_$]*$/) out("fn", t)
  }
  next
}
BEGIN { if (files != "") while ((getline f < files) > 0) regular[f] = 1 }
# headers only before the first @@: an added line that starts `++ ` must not read as a file header
/^diff --git / { flush(); inhdr = 1; path = ""; next }
inhdr && /^\+\+\+ / { p = substr($0, 5); sub(/\t$/, "", p); if (p ~ /^"/) { path = "\""; kind = "doc"; next }   # a quoted path is left to the unnamed-file list
  if (p != "/dev/null") { path = substr(p, 3); print path > headers; kind = lang(path); test = testpath(path); if (kind == "js") bindings(path) } next }
inhdr && /^--- / { p = substr($0, 5); sub(/\t$/, "", p); if (p ~ /^"/) oldpath = "quoted.md"; else if (p != "/dev/null") { oldpath = substr(p, 3); print oldpath > headers } next }
/^@@/ {
  flush()
  inhdr = 0
  if (path == "") { path = oldpath; kind = lang(path); test = 0; deleted = 1 } else deleted = 0
  split($3, a, ","); s = substr(a[1], 2) + 0; c = (a[2] == "") ? 1 : a[2] + 0
  if (!deleted) for (i = 0; i < c; i++) print path ":" (s + i) > chg
  next
}
!inhdr && /^[+-]/ { changed(substr($0, 2), substr($0, 1, 1)) }
END { flush() }
AWK

: > "$work/chg"; : > "$work/unsupported"; cat "$work/badnames" "$work/late" > "$work/notscanned"; : > "$work/headers"
if [[ -n "$plan" ]]; then
  awk -v mode=plan -f "$work/names.awk" "$plan" > "$work/names" || fail "could not read names from the plan"
else
  awk -v files="$work/files" -v chg="$work/chg" -v unsupported="$work/unsupported" -v notscanned="$work/notscanned" -v headers="$work/headers" -f "$work/names.awk" "$work/diff" > "$work/names" \
    || fail "could not read names from the diff"
  # a changed file the headers did not name (binary to git, or a path git quotes) is said, never silently left out
  g diff --name-only -z --no-renames --no-relative "${range[@]}" -- > "$work/changed.z" 2>"$work/err" || fail "git diff failed: $(head -n 1 "$work/err")"
  { tr '\0' '\n' < "$work/changed.z"; cat "$work/untracked"; } \
    | awk -v headers="$work/headers" 'BEGIN { while ((getline h < headers) > 0) seen[h] = 1 }
        !($0 in seen) && $0 !~ /^\.(tickets|reports)\/|\.(md|txt)$/' >> "$work/notscanned"
fi

cat > "$work/scan.awk" <<'AWK'
function now() { srand(); return srand() }
# also C1 controls, line separators and bidi overrides (bytes, under LC_ALL=C); a cut never splits a UTF-8 character
function cut(s, n) {
  if (length(s) <= n) return s
  if (substr(s, n + 1, 1) !~ /[\200-\277]/) return substr(s, 1, n)
  s = substr(s, 1, n); sub(/[\300-\377][\200-\277]*$/, "", s); return s
}
function clean(s) { gsub(/[[:cntrl:]`]/, "", s); while (gsub(/\302[\200-\237]|\342\200[\216\217\250-\256]|\330\234|\342\201[\246-\251]/, "", s)) {}; return cut(s, 200) }
function title(s,   q, i, c, r) {
  if (match(s, /^[ \t]*(test|it)(\.(only|skip|fixme))?\([ \t]*['"`]/)) {
    q = substr(s, RLENGTH, 1); r = substr(s, RLENGTH + 1)
    for (i = 1; i <= length(r); i++) { c = substr(r, i, 1); if (c == "\\") i++; else if (c == q) break }
    if (i > length(r)) return ""   # a title that goes on to the next line
    if (substr(r, i + 1) !~ /^[ \t\r]*(,|$)/) return ""   # t-e2cf: a joined title ('a ' + b) is not the case's name
    return substr(r, 1, i - 1) }
  if (match(s, /^(func Test|[ \t]*def test_)[A-Za-z0-9_]*/)) { r = substr(s, 1, RLENGTH); sub(/.*[ \t]/, "", r); return r }
  if (s ~ /^[ \t]*test\.describe|^[ \t]?[ \t]?[ \t]?[ \t]?(async )?function /) return ""
  return cur
}
function hit(m,   k) {
  if ((f ":" ln) in changedline) return
  count[m]++
  if (!((m, f) in infile)) { infile[m, f] = 1; mfiles[m] = mfiles[m] f "\n" }
  if (count[m] <= 20) { nh[m]++; hfile[m, nh[m]] = f; hline[m, nh[m]] = ln; htitle[m, nh[m]] = istest ? cur : ""; htest[m, nh[m]] = istest }
}
function shown(m) { return (m in lit) ? (kind[m] == "text" ? SQ lit[m] SQ : lit[m]) : m }
function saved(m) { return (m in lit) ? clean(shown(m)) : m }
function once(m) { if (last[m] != f ":" ln) { last[m] = f ":" ln; hit(m) } }
function word(m) { if ((m in kind) && kind[m] != "key" && last[m] != f ":" ln) { last[m] = f ":" ln; hit(m) } }
BEGIN {
  list = ENVIRON["CL_WORK"]; max = ENVIRON["CL_MAX"] + 0; tsv = ENVIRON["CL_TSV"]
  SQ = sprintf("%c", 39); quotes = SQ "\"`"
  while ((getline s < (list "/names")) > 0) {
    split(s, a, "\t")
    if (a[1] == "text" || a[1] == "num") {   # keyed apart from the names, so no word of a file ever matches them
      m = SUBSEP a[1] SUBSEP a[2]; kind[m] = a[1]; lit[m] = a[2]; order[++nn] = m
      if (a[1] == "text") { textkey[a[2]] = m; nt++ } else { numkey[a[2]] = m; nnum++ }
    } else if (!(a[2] in kind)) { kind[a[2]] = a[1]; order[++nn] = a[2]; if (a[1] == "key") nk++ }
  }
  while ((getline s < (list "/headers")) > 0) touched[s] = 1
  while ((getline s < (list "/chg")) > 0) changedline[s] = 1
  start = now(); stopped = 0
  while (nn && !stopped && (getline f < (list "/files")) > 0) {
    istest = (f ~ /(^|\/)(tests?|__tests__)\/|\.(test|spec)\.|_test\.(go|py)$|(^|\/)test_[^\/]*\.py$/)
    ln = 0; cur = ""; bytes = 0
    while ((getline s < ("./" f)) > 0) {
      bytes += length(s)   # long lines: read the clock by bytes too
      if (ln++ % 2000 == 0 || bytes > 1000000) { bytes = 0; if (now() - start >= max) { stopped = 1; break } }
      if (istest) cur = title(s)
      # each stretch between two of the same quote is looked up once: one lookup per removed text stopped a large diff at the time cap
      if (nt && istest && s ~ /["'`]/) for (qi = 1; qi <= 3; qi++) {
        ns = split(s, seg, substr(quotes, qi, 1))
        for (i = 2; i < ns; i++) if (seg[i] in textkey) once(textkey[seg[i]])
      }
      if (nnum && (f in touched)) {   # one split: cutting the line number by number grew with its square
        x = s; gsub(/[^A-Za-z0-9_.#-]+/, " ", x); nx = split(x, tok, " ")
        for (i = 1; i <= nx; i++) if (tok[i] in numkey) once(numkey[tok[i]])
      }
      if (nk && index(s, "(")) for (m in kind) if (kind[m] == "key" && (index(s, "('" m "')") || index(s, "(\"" m "\")"))) hit(m)
      gsub(/[^A-Za-z0-9_$-]+/, " ", s); nw = split(s, w, " ")
      for (i = 1; i <= nw; i++) {
        word(w[i])
        if (w[i] !~ /[-$]/) continue
        np = split(w[i], part, /[-$]+/)
        for (j = 1; j <= np; j++) if (part[j] != w[i] && (part[j] in kind) && kind[part[j]] != "sel" && kind[part[j]] != "route") word(part[j])
      }
    }
    close("./" f)
  }
  if (ENVIRON["CL_LATE"] != "") stopped = 1   # the untracked files were not all read
  if (tsv != "") { printf "" > tsv; if (stopped) print "# incomplete" > tsv }
  tf = ENVIRON["CL_TESTS"]
  if (tf != "") { printf "" > tf; if (stopped) print "# incomplete" > tf }
  for (i = 1; i <= nn; i++) {
    m = order[i]; if (!count[m]) continue
    if (count[m] > 20) {
      common = common "  too common to list: " cut(clean(shown(m)), 150) " (" count[m] " references)\n"
      if (tsv != "") { c = split(mfiles[m], p, "\n"); for (j = 1; j < c; j++) if (p[j] !~ /\t/) print saved(m) "\t" kind[m] "\t" p[j] "\t0" > tsv }
      continue
    }
    named++
    for (j = 1; j <= nh[m]; j++) {
      p1 = hfile[m, j]; key = p1 SUBSEP htitle[m, j]
      if (!(key in gidx)) { gidx[key] = ++ng; gfile[ng] = p1; gtitle[ng] = htitle[m, j]; gtest[ng] = htest[m, j] }
      g = gidx[key]; if (!((g, m) in gm)) { gm[g, m] = 1; gn[g]++; gnames[g] = gnames[g] " " shown(m) ":" hline[m, j] } else gnames[g] = gnames[g] "," hline[m, j]
      refs++; if (!(p1 in seenf)) { seenf[p1] = 1; nf++ }
      if (tsv != "" && p1 !~ /\t/) print saved(m) "\t" kind[m] "\t" p1 "\t" hline[m, j] > tsv
      if (tf != "" && htest[m, j] && p1 !~ /\t/) print p1 "\t" hline[m, j] "\t" htitle[m, j] > tf
    }
  }
  for (g = 1; g <= ng; g++) if (gtest[g] && gtitle[g] != "") ntests++
  if (ENVIRON["CL_FROM"] == "the plan" && !named && common == "") printf "callers: the plan names no function, id or route\n"
  else if (!nn) printf "callers: no names found in %s\n", ENVIRON["CL_FROM"]
  else printf "callers: %d names from %s; %d references outside it in %d files, %d tests\n", nn, ENVIRON["CL_FROM"], refs, nf, ntests
  if (stopped) printf "  scan stopped at %d s: the list is incomplete\n", max
  while ((getline s < (list "/unsupported")) > 0) printf "  no definition finder for %s; showing bare-name matches\n", clean(s)
  # every unscanned file is named: as many lines as it takes, none cut
  while ((getline s < (list "/notscanned")) > 0) {
    s = clean(s)
    if (unsc != "" && length(unsc) + length(s) > 180) { print "  not scanned:" unsc; unsc = "" }
    unsc = unsc " " cut(s, 180)
  }
  if (unsc != "") print "  not scanned:" unsc
  # tests first, then the groups touching the most names (bucketed: no sort that grows with the square of the groups)
  for (g = 1; g <= ng; g++) bucket[gtest[g] ? 1 : 0, gn[g]] = bucket[gtest[g] ? 1 : 0, gn[g]] g " "
  for (t = 1; t >= 0; t--) for (sz = nn; sz >= 1; sz--) {
    c = split(bucket[t, sz], p, " ")
    for (i = 1; i <= c; i++) { g = p[i]; print clean("  " gfile[g] (gtitle[g] != "" ? " \"" cut(gtitle[g], 90) "\"" : "") ":" gnames[g]) }
  }
  printf "%s", common
}
AWK

from="the diff"; [[ -z "$plan" ]] || from="the plan"
CL_WORK="$work" CL_MAX="$max" CL_TSV="${tsv:+$work/tsv}" CL_TESTS="${tests:+$work/tests}" CL_FROM="$from" CL_LATE="$(head -n 1 "$work/late")" awk -f "$work/scan.awk" > "$work/out" || fail "the scan failed"
if [[ -n "$tsv" ]]; then   # mktemp creates the sibling exclusively under a name nobody can plant
  sibling="$(mktemp "$(dirname "$tsv")/.callers.XXXXXX")" || fail "could not write $tsv"
  { cat "$work/tsv" > "$sibling" && mv -f "$sibling" "$tsv"; } || { rm -f -- "$sibling"; fail "could not write $tsv"; }
fi
[[ -z "$tests" ]] || cat "$work/tests" > "$tests" || fail "could not write $tests"
awk -v n="$lines" '!n || NR <= n { print } END { if (n && NR > n) print "  ... " NR - n " more lines: sprint callers prints them all" }' "$work/out"
