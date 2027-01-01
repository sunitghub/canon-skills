#!/usr/bin/env python3
"""mutant-sweep — generated mutants over a sprint's changed lines (t-1fac).

Usage: mutant-sweep [--base <ref>] [--jobs N] [--timeout S] [--report <md>] --map <file>=<test cmd> ...
       mutant-sweep --reverts <file.json> [--base <ref>] [--jobs N] [--timeout S]

Applies every operator in OPS at every occurrence on the lines added or changed since <base>
(default: `sprint base-ref`, the merge-base with origin/<default branch>) in each mapped file, then runs that file's test command
on a fresh copy of the project, one mutant per copy. Shell, JS, Python and Go. Advisory: exit 0 after a
sweep, 1 when a test fails unmutated (baseline), 2 on a usage or base-ref error, 4 when the canary finds a
leak. The real tree is never written: copies, their HOME/TMPDIR/CANON_HOME/XDG_CONFIG_HOME and every
test's process group live under one temp root that is removed on exit, timeout or interrupt. Caches that
default under HOME (GOMODCACHE, GOPATH, GOCACHE, PLAYWRIGHT_BROWSERS_PATH) are resolved from the real
environment and passed through.

--reverts (t-713e) runs hand-picked revert proofs: each row of the JSON list {guard, file, from, to, test, expect} replaces `from`
with `to` in its own clone of HEAD (push disabled), commits it and runs `test`, which must fail and print `expect`. Verdicts:
PROVED, SURVIVED, ELSEWHERE (failed without `expect`), TIMEOUT, BAD-EXPECT (`expect` prints on the unchanged clone). It then lists
every changed condition no PROVED row changes. Exit 0 only when every row is PROVED, 1 otherwise, 2 on a bad row or a dirty tree.

Canary (t-eb40): after the sweep, the real ~/.canon is scanned for the
temp root's path; a hit is printed as `mutant-sweep: LEAK <file>` and exits 4, after the report.
"""
import difflib
import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor, wait, FIRST_COMPLETED

# (family, old, new, languages). Symbolic operators match only when no other operator character
# touches them, so `==` is not found inside `===`, `<=` or `=>`.
OPS = [
    ('cmp', '==', '!=', 'sh js py go'), ('cmp', '!=', '==', 'sh js py go'),
    ('cmp', '===', '!==', 'js'), ('cmp', '!==', '===', 'js'),
    ('cmp', ' -eq ', ' -ne ', 'sh'), ('cmp', ' -ne ', ' -eq ', 'sh'),
    ('cmp', ' -lt ', ' -ge ', 'sh'), ('cmp', ' -ge ', ' -lt ', 'sh'),
    ('cmp', ' -gt ', ' -le ', 'sh'), ('cmp', ' -le ', ' -gt ', 'sh'),
    ('cmp', '<', '>=', 'js py go'), ('cmp', '>=', '<', 'js py go'), ('cmp', '>', '<=', 'js py go'), ('cmp', '<=', '>', 'js py go'),
    ('off-by-one', ' -lt ', ' -le ', 'sh'), ('off-by-one', ' -le ', ' -lt ', 'sh'),
    ('off-by-one', ' -gt ', ' -ge ', 'sh'), ('off-by-one', ' -ge ', ' -gt ', 'sh'),
    ('off-by-one', '<', '<=', 'js py go'), ('off-by-one', '<=', '<', 'js py go'),
    ('off-by-one', '>', '>=', 'js py go'), ('off-by-one', '>=', '>', 'js py go'),
    ('bool', '&&', '||', 'sh js go'), ('bool', '||', '&&', 'sh js go'),
    ('bool', ' and ', ' or ', 'py'), ('bool', ' or ', ' and ', 'py'),
    ('bool', 'true', 'false', 'sh js go'), ('bool', 'false', 'true', 'sh js go'),
    ('bool', 'True', 'False', 'py'), ('bool', 'False', 'True', 'py'), ('const', 'None', 'False', 'py'),
    ('identity', ' is not ', ' is ', 'py'), ('identity', ' is ', ' is not ', 'py'),
    ('membership', ' not in ', ' in ', 'py'), ('membership', ' in ', ' not in ', 'py'),
    ('nil', '!= nil', '== nil', 'go'), ('nil', '== nil', '!= nil', 'go'),
    ('err', 'err != nil', 'err == nil', 'go'), ('err', 'err == nil', 'err != nil', 'go'),
    ('code', 'return 0', 'return 1', 'sh py go'), ('code', 'return 1', 'return 0', 'sh py go'),
    ('code', 'exit 0', 'exit 1', 'sh'), ('code', 'exit(0)', 'exit(1)', 'js py'),
    ('code', 'Exit(0)', 'Exit(1)', 'go'), ('code', 'Exit(1)', 'Exit(0)', 'go'),
    ('sort', 'sort -u', 'sort', 'sh'), ('sort', '.sort()', '', 'js py'),
]
SYM = set('=!<>&|')
WORD = re.compile(r'\w')
BLOCK = {'{', '}', 'fi', 'done', 'esac', 'then', 'else', 'do', ';;', '};', '});', ')', '])', '];'}
# the operator families whose match marks a line as a guard (--reverts lists those no proved row covers)
GUARD_FAMILIES = ('cmp', 'bool', 'negation', 'drop-conjunct', 'nil', 'err', 'identity', 'membership')
REVERT_FIELDS = ('guard', 'file', 'from', 'to', 'test', 'expect')
REVERT_VERDICTS = ['PROVED', 'SURVIVED', 'ELSEWHERE', 'TIMEOUT', 'BAD-EXPECT']
FAIL_LINE = re.compile(r'^\s*(FAILED\b|FAIL\b|not ok\b|✗|✘)')   # FAILED: pytest's summary line (t-1816)


def lang_of(path, text):
    if path.endswith(('.js', '.mjs', '.cjs')):
        return 'js'
    if path.endswith('.go'):
        return 'go'
    first = text.split('\n', 1)[0]
    if path.endswith('.py') or re.match(r'#!.*\bpython[0-9.]*\b', first):
        return 'py'
    if path.endswith('.sh') or re.match(r'#!.*\b(bash|sh)\b', first):
        return 'sh'
    return None


def string_spans(line, lang):
    if lang == 'py':
        pat = r'"""(?:[^\\]|\\.)*?"""|\'\'\'(?:[^\\]|\\.)*?\'\'\'|"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\''
    elif lang == 'go':
        pat = r'"(?:[^"\\]|\\.)*"|`[^`]*`|\'(?:[^\'\\]|\\.)+\''
    else:
        pat = r'"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\'' if lang == 'js' else r'"(?:[^"\\]|\\.)*"|\'[^\']*\''
    if lang == 'js':
        pat += r'|`(?:[^`\\]|\\.)*`'
    return [(m.start(), m.end()) for m in re.finditer(pat, line)]


def code_end(line, lang, spans):
    """Index where a trailing comment starts (outside strings), else len(line)."""
    inside = lambda i: any(a <= i < b for a, b in spans)
    if lang in ('js', 'go'):
        for m in re.finditer(r'//|/\*', line):
            if not inside(m.start()) and (m.start() == 0 or line[m.start() - 1] != ':'):
                return m.start()
    else:
        for m in re.finditer(r'#', line):
            i = m.start()
            if not inside(i) and (lang == 'py' or i == 0 or line[i - 1] in ' \t;'):
                return i
    return len(line)


def is_comment(stripped, lang):
    if lang == 'go':
        return stripped.startswith(('//', '/*')) or re.match(r'\*(\s|/|$)', stripped) is not None   # `*p = x` is code
    if lang == 'js':
        return stripped.startswith(('//', '/*', '*'))
    return stripped.startswith('#')


def blind_lines(src, lang):
    """0-based lines that open, sit inside or close a multi-line string or block comment: never mutated."""
    if lang not in ('py', 'go'):
        return set()
    text = '\n'.join(src)
    skip, line, i, n = set(), 0, 0, len(text)
    cur = start = None
    while i < n:
        c = text[i]
        if cur:
            if lang == 'py' and c == '\\':
                line += text[i + 1:i + 2] == '\n'
                i += 2
                continue
            if text.startswith(cur, i):
                i += len(cur)
                if start != line:
                    skip.update(range(start, line + 1))
                cur = None
                continue
            line += c == '\n'
            i += 1
            continue
        if c == '\n':
            line += 1
        elif (lang == 'py' and c == '#') or (lang == 'go' and text.startswith('//', i)):
            j = text.find('\n', i)
            i = n if j < 0 else j
            continue
        elif lang == 'go' and text.startswith('/*', i):
            cur, start, i = '*/', line, i + 2
            continue
        elif lang == 'go' and c == '`':
            cur, start, i = '`', line, i + 1
            continue
        elif lang == 'py' and text.startswith(('"""', "'''"), i):
            cur, start, i = text[i:i + 3], line, i + 3
            continue
        elif c in '"\'':
            j = i + 1
            while j < n and text[j] not in (c, '\n'):
                j += 2 if text[j] == '\\' else 1
            i = j + 1
            continue
        i += 1
    return skip


def bounded(line, k, tok):
    """True when tok at k is a whole operator or word, not part of a longer one."""
    before = line[k - 1] if k else ''
    after = line[k + len(tok)] if k + len(tok) < len(line) else ''
    if tok[0] in SYM or tok[0] in '<>':
        return before not in SYM and after not in SYM
    if WORD.match(tok[0]) and before and WORD.match(before):
        return False
    if WORD.match(tok[-1]) and after and WORD.match(after):
        return False
    return True


def conjunct_drops(line, lo, hi, spans):
    """Drop one operand of a `&&`/`||` chain, within its innermost bracket group."""
    inside = lambda i: any(a <= i < b for a, b in spans)
    stack = [lo]
    group = []
    i = lo
    while i < hi:
        if inside(i):
            i += 1
            continue
        two = line[i:i + 2]
        if two == '[[' or line[i] in '([':
            step = 2 if two == '[[' else 1
            stack.append(i + step)
            i += step
            continue
        if two == ']]' or line[i] in ')]':
            if len(stack) > 1:
                stack.pop()
            i += 2 if two == ']]' else 1
            continue
        if two in ('&&', '||') and bounded(line, i, two):
            group.append((i, stack[-1], len(stack)))
            i += 2
            continue
        i += 1
    out = []
    for k, start, lvl in group:
        # right operand ends at the next operator on the same level or the group's close
        end = hi
        for k2, _, lvl2 in group:
            if k2 > k and lvl2 == lvl:
                end = k2
                break
        else:
            d = 0
            j = k + 2
            while j < hi:
                if not inside(j):
                    if line[j:j + 2] == '[[' or line[j] in '([':
                        d += 1
                    elif line[j:j + 2] == ']]' or line[j] in ')]':
                        if d == 0:
                            end = j
                            break
                        d -= 1
                    elif line[j] == ';' and d == 0 and lvl == 1:
                        end = j
                        break
                j += 2 if line[j:j + 2] in ('[[', ']]') else 1
        prev = start
        for k2, _, lvl2 in group:
            if k2 < k and lvl2 == lvl and k2 >= start:
                prev = k2 + 2
        left = line[prev:k]
        right = line[k + 2:end]
        if left.strip() and right.strip():
            lead = left[:len(left) - len(left.lstrip())]
            out.append((f'drop-conjunct: left of {line[k:k+2]}@{k+1}', line[:prev] + lead + right.lstrip() + line[end:]))
            out.append((f'drop-conjunct: right of {line[k:k+2]}@{k+1}', line[:k].rstrip() + (' ' if line[end:end + 1] in (']', ')') else '') + line[end:]))
    return out


SKIPPED = {'var': 0, 'out': 0}   # mutants the two shell rules left out (t-2602), reported by main
BARE_VAR = re.compile(r'^(?:\$\{[^}]*\}|\$\w+)(?:[/:](?:\$\{[^}]*\}|\$\w+))*$')
OUTPUT_ONLY = re.compile(r'^\s*(?:echo|printf)(?:\s+[^\s|;&<>(){}`$\\]*)*\s*(?:>&2)?\s*$')


def output_only(line, spans, hi):
    """A shell line that only prints: echo/printf, optionally >&2, nothing that does work."""
    if '$(' in line[:hi] or '`' in line[:hi]:
        return False
    code, last = '', 0
    for a, b in spans:
        if b > hi:
            break
        code += line[last:a] + 'S'
        last = b
    return bool(OUTPUT_ONLY.match(code + line[last:hi]))


def mutants_for_line(line, lang):
    spans = string_spans(line, lang)
    hi = code_end(line, lang, spans)
    inside = lambda i: any(a <= i < b for a, b in spans)
    out = []
    stripped = line.strip()
    if stripped not in BLOCK and not stripped.endswith('{'):
        out.append(('delete-line', ''))
    for fam, old, new, langs in OPS:
        if lang not in langs.split():
            continue
        j = 0
        while True:
            k = line.find(old, j, hi)
            if k < 0:
                break
            j = k + 1
            if inside(k) or not bounded(line, k, old):
                continue
            if lang == 'go' and old[0] == '<' and line[k + len(old):k + len(old) + 1] == '-':
                continue   # a channel receive, not a comparison
            out.append((f'{fam}: {old.strip() or old} -> {new.strip() or repr(new)}@{k+1}', line[:k] + new + line[k + len(old):]))
    # negation removal
    if lang == 'py':
        for m in re.finditer(r'(?<!\w)not (?!in\b)', line[:hi]):
            k = m.start()
            if not inside(k) and not line[:k].endswith('is '):
                out.append((f'negation: drop not@{k+1}', line[:k] + line[m.end():]))
    else:
        neg = r'(?:^\s*|\[\[ |\bif |\bwhile |; |&& |\|\| )(! )' if lang == 'sh' else r'(!)(?=[\w(!$])'
        for m in re.finditer(neg, line[:hi]):
            k = m.start(1)
            if not inside(k) and (lang == 'sh' or not k or line[k - 1] not in SYM):
                out.append((f'negation: drop !@{k+1}', line[:k] + line[m.end(1):]))
    if lang == 'py':
        m = re.match(r'(\s*)return (?!None\s*$)(\S.*?)\s*$', line[:hi])
        if m and not inside(m.start(2)):
            out.append((f'return-value: {m.group(2)[:20]} -> None@{m.start(2)+1}', line[:m.start(2)] + 'None' + line[m.end(2):]))
        for m in re.finditer(r'\b(sorted|set)\(', line[:hi]):
            if inside(m.start()):
                continue
            depth, j = 1, m.end()
            while j < hi and depth:
                if not inside(j):
                    depth += (line[j] in '([{') - (line[j] in ')]}')
                    if depth == 1 and line[j] == ',':
                        break
                j += 1
            if depth == 0:
                out.append((f'sort: drop {m.group(1)}()@{m.start()+1}', line[:m.start()] + line[m.end():j - 1] + line[j:]))
    if lang == 'sh':
        for m in re.finditer(r'\bexit ([1-9]\d*)\b', line[:hi]):
            if not inside(m.start()):
                out.append((f'code: exit {m.group(1)} -> exit 0@{m.start()+1}', line[:m.start()] + 'exit 0' + line[m.end():]))
        for m in re.finditer(r'\s*\|\s*uniq\b[^|;)]*', line[:hi]):
            if not inside(m.start()):
                out.append((f'sort: drop uniq@{m.start()+1}', line[:m.start()] + line[m.end():]))
        # widened literal: the pattern after == / != in [[ ]] loses its tail
        for m in re.finditer(r'(?<= )(?:==|!=) ("?)([^\s"\]]+)\1(?= )', line[:hi]):
            pat = m.group(2)
            cut = max(pat.rfind('/'), pat.rfind('.'), pat.rfind('-'))
            wide = pat[:cut + 1] + '*' if cut >= 0 and not pat.endswith('*') else ('*' if pat != '*' else None)
            if wide and wide != pat and '$' not in pat[cut + 1:]:
                s, e = m.start(2), m.end(2)
                if m.group(1):
                    s, e = s - 1, e + 1
                    wide = '"' + pat[:cut + 1] + '"*' if cut >= 0 else '*'
                out.append((f'widen: {pat} -> {wide.replace(chr(34), "")}@{s+1}', line[:s] + wide + line[e:]))
    # dropped anchors and emptied string constants
    for a, b in spans:
        if b > hi:
            continue
        n = 3 if line[a:a + 3] in ('"""', "'''") else 1
        body = line[a + n:b - n]
        q = line[a:a + n]
        if lang == 'go' and q == "'":
            continue   # a rune literal cannot be empty
        if body.startswith('^'):
            out.append((f'drop-anchor: ^@{a+n+1}', line[:a + n] + body[1:] + line[b - n:]))
        if body.endswith('$') and not body.endswith('\\$') and len(body) > 1:
            out.append((f'drop-anchor: $@{b-n}', line[:b - n - 1] + line[b - n:]))
        if lang == 'sh' and q == '"' and BARE_VAR.match(body):
            SKIPPED['var'] += 1   # emptying a lone variable only proves a fallback to the cwd or a default
            continue
        if body:
            out.append((f'empty-string: {q}{body[:20]}{q}@{a+1}', line[:a] + q + q + line[b:]))
    if lang == 'sh':
        m = re.search(r'=~ \^', line[:hi])
        if m and not inside(m.start()):
            out.append((f'drop-anchor: ^@{m.start()+4}', line[:m.start() + 3] + line[m.start() + 4:]))
        m = re.search(r'=~ \S*[^\\]\$(?= ]])', line[:hi])
        if m and not inside(m.start()):
            k = m.end() - 1
            out.append((f'drop-anchor: $@{k+1}', line[:k] + line[k + 1:]))
    if lang == 'js':
        for m in re.finditer(r'(?:(?<=[=(,:\[!&|?{;])|(?<=[=(,:\[!&|?{;]\s)|(?<=\breturn\s))/(\^?)((?:[^/\\\n]|\\.)+?)(\$?)/[gimsuy]*', line[:hi]):
            if inside(m.start()):
                continue
            if m.group(1):
                out.append((f'drop-anchor: ^@{m.start(1)+1}', line[:m.start(1)] + line[m.end(1):]))
            if m.group(3):
                out.append((f'drop-anchor: $@{m.start(3)+1}', line[:m.start(3)] + line[m.end(3):]))
    out.extend(conjunct_drops(line, 0, hi, spans))
    if lang == 'sh' and output_only(line, spans, hi):
        keep = [x for x in out if x[0] == 'delete-line']
        SKIPPED['out'] += len(out) - len(keep)
        return keep
    if lang in ('sh', 'js'):
        return out
    seen = {}   # py/go: two rows can yield the same text; keep the first position, the later (more specific) name
    for name, new in out:
        seen[new] = name
    return [(name, new) for new, name in seen.items()]


# --- t-6fa4: conditions, the unit of --reverts coverage -----------------------------------------------------------------------
def blank_sh(code):
    """`code` with the inside of every quoted string turned to `x`, same length. Quotes nest through `$( )`; an unclosed quote is
    left as it is (a line of a multi-line awk program)."""
    out = list(code)

    def skip(i, q):   # index of the quote that closes the one at i - 1, else None
        ansi = code[:i].endswith("$'")   # $'...' takes backslash escapes
        while i < len(code):
            c = code[i]
            if c == '\\' and (q != "'" or ansi):
                i += 2
                continue
            if c == q:
                return i
            if q == '"' and code.startswith('$(', i):
                depth, i = 1, i + 2
                while i < len(code) and depth:
                    if code[i] in '"\'':
                        j = skip(i + 1, code[i])
                        i = i if j is None else j
                    else:
                        depth += (code[i] == '(') - (code[i] == ')')
                    i += 1
                continue
            i += 1
        return None

    i = 0
    while i < len(code):
        if code[i] == '\\':
            i += 2
            continue
        if code[i] in '"\'`':
            j = skip(i + 1, code[i])
            if j is not None:
                out[i + 1:j] = 'x' * (j - i - 1)
                i = j
        i += 1
    return ''.join(out)


def operands(m, lo, hi, ops):
    """(start, end) of each operand of m[lo:hi] split at `ops`, without the brackets the split leaves unbalanced."""
    cuts = [x for x in re.finditer(ops, m[lo:hi])]
    edges = [lo] + [e for x in cuts for e in (lo + x.start(), lo + x.end())] + [hi]
    out = []
    for a, b in zip(edges[::2], edges[1::2]):
        while True:
            while a < b and m[a].isspace():
                a += 1
            while b > a and m[b - 1].isspace():
                b -= 1
            extra = m[a:b].count('(') - m[a:b].count(')')
            if extra > 0 and m[a:a + 1] == '(':
                a += 1
            elif extra < 0 and m[b - 1:b] == ')':
                b -= 1
            else:
                break
        if a < b:
            out.append((a, b))
    return out


def closing(m, i):
    """Index of the `)` matching the `(` at i, else None."""
    depth = 0
    for j in range(i, len(m)):
        depth += (m[j] == '(') - (m[j] == ')')
        if not depth:
            return j
    return None


C_IF = re.compile(r'(?:^\s*|[;{}):]\s*|\belse\s+)if\s*\(')
TESTS = (('[[ ', ' ]]'), ('(( ', '))'), ('((', '))'), ('[ ', ' ]'))


def c_ifs(m):
    """(inside-start, inside-end) of each C-like `if (...)`: JS, and awk in a multi-line shell string. A shell `if (( ))` is not one."""
    out = []
    for x in C_IF.finditer(m):
        i = x.end() - 1
        j = closing(m, i)
        if j is None:
            out.append((i + 1, len(m.rstrip().rstrip('{').rstrip())))
            continue
        rest = m[j + 1:]
        if re.match(r'\s*(;|&&|\|\||\d*[<>])', rest) or (not rest.strip() and m[i + 1:i + 2] == '(' and closing(m, i + 1) == j - 1):
            continue   # shell: `if (cmd) && ...` or `if (( n ))`
        out.append((i + 1, j))
    return out


def sh_tests(m, taken):
    """(start, inside-start, inside-end, end) of each `[[ ]]`, `(( ))` and `[ ]` outside the C-like ifs in `taken`."""
    out, i = [], 0
    while i < len(m):
        skip = next((b for a, b in taken if a - 1 <= i < b), None)   # a - 1: the `if`'s own paren
        if skip is not None:
            i = skip
            continue
        before = m[i - 1] if i else ''
        for op, cl in TESTS:
            if not m.startswith(op, i) or before not in ' \t;({!&|' or re.search(r'\bfor\s*$', m[:i]):
                continue
            j = m.find(cl, i + len(op))
            if j < 0 and op.startswith('(('):
                continue   # a subshell in a subshell, not arithmetic
            out.append((i, i + len(op), len(m.rstrip()) if j < 0 else j, len(m.rstrip()) if j < 0 else j + len(cl)))
            i = out[-1][3] - 1
            break
        i += 1
    x = re.search(r' \]\]', m)
    if x and '[[ ' not in m[:x.start()]:   # the close of a test a line above opened
        a = len(m) - len(m.lstrip())
        out.append((a, a, x.start(), x.end()))
    return out


def sh_chains(m):
    """(start of the command, index of its `||`, end of the action) for each `X || action`, groups and `;` respected."""
    out, stack, start, i = [], [], 0, 0
    waiting = []   # (command start, `||` index, group depth)

    def end_at(k, depth):
        while waiting and waiting[-1][2] >= depth:
            a, op, _ = waiting.pop()
            out.append((a, op, k))

    while i < len(m):
        two, c = m[i:i + 2], m[i]
        brace = c in '{}' and (not i or m[i - 1] in ' \t;') and (i + 1 == len(m) or m[i + 1] in ' \t;)')
        if c == '(' or (brace and c == '{'):
            stack.append(start)
            start = i + 1
        elif c == ')' or (brace and c == '}'):
            end_at(i, len(stack))
            start = stack.pop() if stack else i + 1
        elif two == '||':
            end_at(i, len(stack))
            waiting.append((start, i, len(stack)))
            i += 2
            continue
        elif two == '&&':
            end_at(i, len(stack))
            i += 2
            continue
        elif c == ';' or (c == '|' and m[i - 1:i] != '>') or (c == '&' and m[i - 1:i] not in ('>', '<') and m[i + 1:i + 2] != '>'):
            end_at(i, len(stack))
            start = i + 1
        else:
            word = re.match(r'(then|do|else)(?![\w-])', m[i:])
            if word and (not i or m[i - 1] in ' \t;'):
                start = i + word.end()
                i = start
                continue
        i += 1
    end_at(len(m.rstrip()), 0)
    return out


def sh_conditions(m):
    """The spans of the shell (and embedded awk) conditions on a blanked line."""
    cif = c_ifs(m)
    out = [s for a, b in cif for s in operands(m, a, b, r'&&|\|\|')]
    tests = sh_tests(m, cif)
    lone = {}   # test start -> its index in out, for a `[[ x ]] || action` counted once
    for a, ia, ib, b in tests:
        parts = operands(m, ia, ib, r'&&|\|\|')
        if len(parts) == 1:
            lone[a] = (len(out), b)
        out += parts
    inside = lambda k: any(a <= k < b for a, _, _, b in tests) or any(a <= k < b for a, b in cif)
    headers = []
    for x in re.finditer(r'(?:^\s*|[;{()]\s*|\b(?:then|else|do)\s+)(if|elif|while)\s+', m):
        a = x.end()
        if m[a:a + 1] == '(' and (x.group(1) == 'while' or any(s == a + 1 for s, _ in cif)):
            continue   # awk's `while (` and `if (`
        stop = next((k for k in range(a, len(m)) if m[k] == ';' and not inside(k) and re.match(r';\s*(then|do)\b', m[k:])), len(m.rstrip()))
        headers.append((a, stop))
        parts = operands(m, a, stop, r'&&|\|\|')
        for pa, pb in parts:
            if not any(t[0] < pb and pa < t[3] for t in tests) and (len(parts) > 1 or x.group(1) != 'while'):
                out.append((pa, pb))
    for a, op, end in sh_chains(m):
        if inside(op) or any(h <= op < s for h, s in headers):
            continue
        a += len(m[a:op]) - len(m[a:op].lstrip())
        end = len(m[:end].rstrip())
        x = m[a:op].rstrip()
        within = [t for t in tests if a <= t[0] < op]
        if not within:
            out.append((a, end))
        elif len(within) == 1 and within[0][0] in lone and a + len(x) == within[0][3] and x.lstrip('! ').startswith(('[', '(')):
            k, _ = lone[within[0][0]]
            out[k] = (a, end)
    return sorted(set(out))


def conditions(line, lang):
    """(start, end) of each condition on a line: what one row has to change to cover it (t-6fa4; the shapes are in
    skills/mutation-test/SKILL.md)."""
    if lang == 'sh':
        m = blank_sh(line)   # quotes nest through $( ), so a `#` inside one is not a comment
        x = re.search(r'(?<![^ \t;])#', m)
        return sh_conditions(m[:x.start() if x else len(m)])
    code = line[:code_end(line, lang, string_spans(line, lang))]
    m = list(code)
    for a, b in string_spans(code, lang):
        m[a + 1:b - 1] = 'x' * (b - a - 2)
    m = ''.join(m)
    if lang == 'js':
        return sorted({s for a, b in c_ifs(m) for s in operands(m, a, b, r'&&|\|\|')})
    if lang == 'py':
        x = re.match(r'\s*(?:el)?if\b', m)
        if not x:
            return []
        flat, n = m, 1
        while n:
            flat, n = re.subn(r'[(\[{][^()\[\]{}]*[)\]}]', lambda g: 'x' * len(g[0]), flat)
        colon = re.compile(r':(?!=)').search(flat, x.end())
        return operands(m, x.end(), colon.start() if colon else len(m.rstrip()), r'\b(?:and|or)\b')
    x = re.match(r'\s*(?:\}\s*else\s+)?if\b', m)
    if not x:
        return []
    stop = len(m.rstrip())
    if m[:stop].endswith('{'):
        stop -= 1
    a = max(x.end(), m.rfind(';', 0, stop) + 1)
    return operands(m, a, stop, r'&&|\|\|')


def edit_windows(head, at, old, new):
    """Every (start, end) of `head` that the row's change can be read as: `old` at `at` without the start and end it shares with
    `new`. A pure deletion or insertion has one reading per place it can slide to (t-6fa4)."""
    p = len(os.path.commonprefix([old, new]))
    q = len(os.path.commonprefix([old[p:][::-1], new[p:][::-1]]))
    a, b = at + p, at + len(old) - q
    out = [(a, b)]
    if a == b:
        mid = new[p:len(new) - q]
        lo, m = a, mid
        while lo > 0 and m and head[lo - 1] == m[-1]:
            lo, m = lo - 1, m[-1] + m[:-1]
            out.append((lo, lo))
        hi, m = a, mid
        while hi < len(head) and m and head[hi] == m[0]:
            hi, m = hi + 1, m[1:] + m[0]
            out.append((hi, hi))
    elif p + q == len(new):
        lo, hi = a, b
        while lo > 0 and head[lo - 1] == head[hi - 1]:
            lo, hi = lo - 1, hi - 1
            out.append((lo, hi))
        lo, hi = a, b
        while hi < len(head) and head[lo] == head[hi]:
            lo, hi = lo + 1, hi + 1
            out.append((lo, hi))
    return out


def hunk_windows(head, at, old, new):
    """edit_windows for each run of changed lines, so lines a row leaves as they were between two edits are not covered."""
    a, b = old.splitlines(keepends=True), new.splitlines(keepends=True)
    offsets = [at]
    for x in a:
        offsets.append(offsets[-1] + len(x))
    return [edit_windows(head, offsets[i1], ''.join(a[i1:i2]), ''.join(b[j1:j2]))
            for tag, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if tag != 'equal']


BESIDE = re.compile(r'[\s\[\]()!&|;]*')


def touched(window, spans, head):
    """The conditions, as file offsets, that one reading of a change touches."""
    a, b = window
    if a < b:
        return {s for s in spans if a < s[1] and b > s[0]}
    return {(x, y) for x, y in spans if x <= a <= y or (a < x and BESIDE.fullmatch(head, a, x)) or (a > y and BESIDE.fullmatch(head, y, a))}


def git(*args, cwd=None):
    return subprocess.run(['git', *args], cwd=cwd, capture_output=True, text=True, errors='surrogateescape')


def changed_lines(base, path, untracked):
    if path in untracked:
        return None  # every line
    r = git('--literal-pathspecs', 'diff', '-U0', '--no-ext-diff', '--text', base, '--', path)
    if r.returncode:
        raise SystemExit(f'mutant-sweep: git diff failed for {path}: {r.stderr.strip()}')
    lines = set()
    for m in re.finditer(r'^@@ -\S+ \+(\d+)(?:,(\d+))? @@', r.stdout, re.M):
        start, count = int(m.group(1)), int(m.group(2) or 1)
        lines.update(range(start, start + count))
    return lines


def is_test_path(p):
    parts = p.split('/')
    return any(x in ('tests', 'test', '__tests__', 'spec') for x in parts[:-1]) or re.search(r'\.(test|spec)\.\w+$|_test\.(go|py)$|^test_\w+\.py$', parts[-1])


def parses(f, lang):
    """Whether the file still parses in its language. A missing checker (node, gofmt) reads as parsing."""
    check = {'sh': ['bash', '-n', f], 'js': ['node', '--check', f], 'py': [sys.executable, '-m', 'py_compile', f],
             'go': ['gofmt', '-e', f]}[lang]
    return not shutil.which(check[0]) or not subprocess.run(check, capture_output=True).returncode


def first_fail(text):
    fl = [x.strip() for x in text.splitlines() if FAIL_LINE.match(x)]
    return fl[0][:120] if fl else ''


def shown(text):
    """Row and source text comes from files; keep control bytes off the terminal."""
    return ''.join(c if c.isprintable() else '?' for c in text)


def candidate_lines(text, lang, want):
    """(0-based index, line) for each code line of `want` (1-based numbers; None: every line), comments and docstrings left out."""
    src = text.split('\n')
    blind = blind_lines(src, lang)
    for i, line in enumerate(src):
        if (want is not None and i + 1 not in want) or i in blind:
            continue
        if line.strip() and not is_comment(line.strip(), lang):
            yield i, line


def load_rows(path, top):
    """The --reverts rows, each checked against HEAD before any test runs. Raises SystemExit(2 text) naming the row or file."""
    def bad(msg):
        print(f'mutant-sweep: {shown(msg)}', file=sys.stderr)
        raise SystemExit(2)
    try:
        with open(path, encoding='utf-8') as fh:
            rows = json.load(fh)
    except (OSError, ValueError, RecursionError) as e:
        bad(f'{path}: {e}')
    if not isinstance(rows, list) or not rows:
        bad(f'{path}: not a non-empty JSON list of rows')
    real_top = os.path.realpath(top)
    for n, row in enumerate(rows, 1):
        if not isinstance(row, dict):
            bad(f'{path}: row {n} is not an object')
        name = f' ({row["guard"]})' if isinstance(row.get('guard'), str) and row['guard'] else ''
        for k in REVERT_FIELDS:
            if k not in row:
                bad(f"row {n}{name}: field '{k}' is missing")
            if not isinstance(row[k], str):
                bad(f"row {n}{name}: field '{k}' is not a string")
            if not row[k] and k != 'to':
                bad(f"row {n}{name}: field '{k}' is empty")
            try:
                row[k].encode('utf-8')
            except UnicodeError:
                bad(f"row {n}{name}: field '{k}' is not valid text")
            if '\0' in row[k]:
                bad(f"row {n}{name}: field '{k}' holds a NUL")
        if row['from'] == row['to']:
            bad(f"row {n}{name}: 'from' and 'to' are the same")
        f = os.path.normpath(row['file'])
        if os.path.isabs(f) or f == '..' or f.startswith('..' + os.sep) or os.path.commonpath([real_top, os.path.realpath(os.path.dirname(os.path.join(real_top, f)))]) != real_top:
            bad(f'row {n}{name}: file must be inside the project: {row["file"]}')
        f = f.replace(os.sep, '/')
        entries = [e.split('\t', 1) for e in git('--literal-pathspecs', 'ls-tree', '-z', 'HEAD', '--', f).stdout.split('\0') if e]
        if not entries:
            bad(f'row {n}{name}: file is not committed: {row["file"]}')
        mode = entries[0][0].split()
        if [e[1] for e in entries] != [f] or mode[1] != 'blob':   # `.` lists the root's children, not itself
            bad(f'row {n}{name}: file is not a file: {row["file"]}')
        if mode[0] == '120000':
            bad(f'row {n}{name}: file is a symlink: {row["file"]}')
        # the committed text, which is what the clone holds: the working copy may be gone or differ
        text = subprocess.run(['git', 'cat-file', 'blob', mode[2]], capture_output=True).stdout.decode('utf-8', 'surrogateescape')
        at = text.find(row['from'])
        if at < 0:
            bad(f"row {n}{name}: 'from' is not in {row['file']}")
        if text.find(row['from'], at + 1) >= 0:
            bad(f"row {n}{name}: 'from' is in {row['file']} more than once")
        row.update(file=f, text=text[:at] + row['to'] + text[at + len(row['from']):],
                   windows=hunk_windows(text, at, row['from'], row['to']))
    return rows


def unproven(base, proved):
    """`file:line:col source` for each changed condition of a non-test logic file that no proved row changes (t-6fa4)."""
    r = git('diff', '-z', '--name-only', '--no-renames', base, 'HEAD')
    if r.returncode:
        raise SystemExit(f'mutant-sweep: git diff failed: {r.stderr.strip()}')
    out = []
    with tempfile.TemporaryDirectory(prefix='mutant-sweep.') as tmp:
        for path in sorted(x for x in r.stdout.split('\0') if x):
            if path.startswith('.tickets/') or is_test_path(path) or not os.path.isfile(path) or os.path.islink(path):
                continue
            blob = subprocess.run(['git', 'cat-file', 'blob', f'HEAD:{path}'], capture_output=True)
            if blob.returncode:
                raise SystemExit(f'mutant-sweep: git cat-file failed for {shown(path)}')
            text = blob.stdout.decode('utf-8', 'surrogateescape')
            lang = lang_of(path, text)
            if lang is None:
                continue
            src = text.split('\n')
            probe = os.path.join(tmp, os.path.basename(path))

            def mutant_parses(i, new):
                with open(probe, 'w', encoding='utf-8', errors='surrogateescape', newline='') as fh:
                    fh.write('\n'.join(src[:i] + [new] + src[i + 1:]))
                return parses(probe, lang)

            starts = [0]
            for x in src:
                starts.append(starts[-1] + len(x) + 1)
            found = []   # (line index, column index, text, (file offset, file offset))
            for i, line in candidate_lines(text, lang, changed_lines(base, path, set())):
                spans = conditions(line, lang)
                if not spans and any(name.split(':')[0] in GUARD_FAMILIES and mutant_parses(i, new)
                                     for name, new in mutants_for_line(line, lang)):
                    spans = [(len(line) - len(line.lstrip()), len(line[:code_end(line, lang, string_spans(line, lang))].rstrip()))]
                if not spans and i and src[i - 1].rstrip().endswith(('&&', '||', ' and', ' or')):
                    spans = [(len(line) - len(line.lstrip()), len(line.rstrip()))]
                found += [(i, a, line[a:b].strip(), (starts[i] + a, starts[i] + b)) for a, b in spans]
            every, covered = [f[3] for f in found], set()
            for r in proved:
                if r['file'] == path:
                    for hunk in r['windows']:
                        covered |= min((touched(w, every, text) for w in hunk), key=len)
            out += [f'{path}:{i + 1}:{a + 1} {src_text[:120]}' for i, a, src_text, at in found if at not in covered]
    return out


def run_reverts(a, base, top, real_home):
    rows = load_rows(a.reverts_path, top)
    r = git('status', '--porcelain', '-z', '--untracked-files=no', '--', '.', ':(exclude).tickets')   # .tickets: where evidence is written
    if r.returncode or r.stdout:
        what = r.stdout.split('\0')[0][3:] if r.stdout else r.stderr.strip()
        print(f'mutant-sweep: uncommitted tracked changes: {shown(what)}', file=sys.stderr)
        return 2
    head = git('rev-parse', 'HEAD').stdout.strip()
    env = dict(os.environ, **home_caches())
    # an exported GIT_DIR and kin would point the clone's git at this repo (t-0fd8); CANON_TICKETS_DIR would hand a test the real tickets
    # COCKPIT_* (set in a board session) changes what canon's own commands print, so scripts/test.sh drops it too
    drop = [k for k in env if k.startswith('COCKPIT_')]
    for k in git('rev-parse', '--local-env-vars').stdout.split() + ['CANON_TICKETS_DIR'] + drop:
        env.pop(k, None)
    root = tempfile.mkdtemp(prefix='mutant-sweep.')
    sweep = Sweep(root, top, [], env, a.timeout)

    def on_signal(sig, _frm):
        sweep.stop()
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    ex = ThreadPoolExecutor(a.jobs)

    def collect(futs):   # the main thread only waits, so a signal never lands between starting a test and recording its group
        pending = set(futs)
        while pending:
            _, pending = wait(pending, timeout=0.5)
        return {key: f.result() for f, key in futs.items()}

    try:
        print(f'mutant-sweep: reverts, base {base[:12]}, {len(rows)} rows', flush=True)
        bases = collect({ex.submit(sweep.run_clone, cmd, head): cmd for cmd in sorted({row['test'] for row in rows})})
        for cmd, (rc, text) in bases.items():
            if rc != 0:
                why = f'no exit in {a.timeout}s' if rc is None else first_fail(text) or f'exit {rc}'
                print(f'baseline fails: {shown(cmd)} ({shown(why)})', file=sys.stderr)
                return 1
        bad_expect = {n for n, row in enumerate(rows) if row['expect'] in bases[row['test']][1]}
        done = collect({ex.submit(sweep.run_clone, row['test'], head, row): n for n, row in enumerate(rows) if n not in bad_expect})
    except KeyboardInterrupt:
        sweep.stop()
        ex.shutdown(wait=True, cancel_futures=True)
        print('mutant-sweep: interrupted; every test stopped and temp files removed', file=sys.stderr)
        return 130
    finally:
        sweep.stop()
        ex.shutdown(wait=True, cancel_futures=True)
        shutil.rmtree(root, ignore_errors=True)

    proved, counts = [], dict.fromkeys(REVERT_VERDICTS, 0)
    for n, row in enumerate(rows):
        detail = ''
        if n in bad_expect:
            st, detail = 'BAD-EXPECT', "'expect' is already printed by the unchanged run"
        else:
            rc, text = done[n]
            if rc is None:
                st, detail = 'TIMEOUT', f'no exit in {a.timeout}s'
            elif rc == 0:
                st = 'SURVIVED'
            elif row['expect'] in text:
                st = 'PROVED'
                proved.append(row)
            else:
                st, detail = 'ELSEWHERE', f"exit {rc} without 'expect': {first_fail(text)}"
        counts[st] += 1
        print(shown(f"{st} {row['file']} {row['guard']}" + (f' | {detail}' if detail else '')))
    print('  '.join(f'{k} {v}' for k, v in counts.items()))
    leaks = canary(real_home, root)
    for f in leaks:
        print(f'mutant-sweep: LEAK {f} names the sweep root {root}', file=sys.stderr)
    if not leaks:
        print('canary: real ~/.canon untouched')
    missing = unproven(base, proved)
    for m in missing:
        print(f'unproven: {shown(m)}')
    print(f'unproven total: {len(missing)} (per condition)')
    if leaks:
        return 4
    return 0 if counts['PROVED'] == len(rows) else 1


class Sweep:
    def __init__(self, root, top, files, env_base, timeout):
        self.root, self.top, self.files, self.timeout = root, top, files, timeout
        self.env_base = env_base
        self.lock = threading.Lock()
        self.groups = set()
        self.stopping = False
        self.n = 0

    def copy(self, dest):
        for rel in self.files:
            src = os.path.join(self.top, rel)
            dst = os.path.join(dest, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.islink(src):
                os.symlink(os.readlink(src), dst)
            elif os.path.isfile(src):
                shutil.copy2(src, dst)

    def fresh(self):
        """A new numbered folder with the pinned HOME, TMPDIR, CANON_HOME and XDG_CONFIG_HOME inside; None once stopping."""
        with self.lock:
            if self.stopping:
                return None
            self.n += 1
            d = os.path.join(self.root, f'm{self.n}')
        for sub in ('home', 'tmp', 'canon-home', 'xdg'):
            os.makedirs(os.path.join(d, sub))
        return d

    def pinned(self, d):
        return dict(self.env_base, HOME=os.path.join(d, 'home'), TMPDIR=os.path.join(d, 'tmp'), CANON_HOME=os.path.join(d, 'canon-home'),
                    XDG_CONFIG_HOME=os.path.join(d, 'xdg'))

    def execute(self, cmd, d, work):
        """Runs cmd in work, in its own process group. Returns (exit code, or None on timeout; output)."""
        log = os.path.join(d, 'out.log')
        with open(log, 'wb') as out:
            p = subprocess.Popen(['bash', '-c', cmd], cwd=work, env=self.pinned(d), stdout=out, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL, start_new_session=True)
        with self.lock:
            self.groups.add(p.pid)
            if self.stopping:
                self._kill(p.pid)
        try:
            rc = p.wait(timeout=self.timeout)
        except subprocess.TimeoutExpired:
            rc = None
        # the test's own background children die with its group, finished or not
        self._kill(p.pid)
        p.wait()
        with self.lock:
            self.groups.discard(p.pid)
        with open(log, errors='replace') as fh:
            return rc, fh.read()

    def run(self, cmd, path=None, new_text=None, lang=None):
        """Returns (status, detail). One fresh copy, removed before returning."""
        d = self.fresh()
        if d is None:
            return ('STOPPED', '')
        try:
            work = os.path.join(d, 'r')
            self.copy(work)
            if path is not None:
                f = os.path.join(work, path)
                with open(f, 'w') as fh:
                    fh.write(new_text)
                if not parses(f, lang):
                    return ('INVALID', '')
            rc, text = self.execute(cmd, d, work)
            if rc is None:
                return ('KILLED(timeout)', f'no exit in {self.timeout}s')
            if rc == 0:
                return ('SURVIVED', '')
            fl = first_fail(text)
            if fl:
                return ('KILLED', fl)
            tail = [x for x in text.splitlines() if x.strip()]
            return ('KILLED(crash)', f'exit {rc}: ' + (tail[-1][:100] if tail else ''))
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def run_clone(self, cmd, head, row=None):
        """One clone of HEAD, with the row's replacement committed. Returns (exit code or None on timeout, output); None once stopping."""
        d = self.fresh()
        if d is None:
            return None
        try:
            work = os.path.join(d, 'r')
            env = self.pinned(d)

            def g(*args, cwd=work):
                r = subprocess.run(['git', *args], cwd=cwd, env=env, capture_output=True, text=True, errors='replace')
                if r.returncode:
                    raise SystemExit(f'mutant-sweep: git {args[0]} failed in the clone: {r.stderr.strip()}')

            g('clone', '-q', '--shared', '--no-checkout', self.top, work, cwd=d)
            g('remote', 'set-url', '--push', 'origin', os.path.join(d, 'no-push'))
            g('checkout', '-q', '--detach', head)
            if row is not None:
                with open(os.path.join(work, row['file']), 'w', encoding='utf-8', errors='surrogateescape', newline='') as fh:
                    fh.write(row['text'])
                g('-c', 'user.name=mutant-sweep', '-c', 'user.email=mutant-sweep@localhost', '-c', 'commit.gpgsign=false',
                  '-c', 'core.hooksPath=' + os.path.join(d, 'no-hooks'), 'commit', '-q', '--no-verify', '-am', 'revert')
            return self.execute(cmd, d, work)
        finally:
            shutil.rmtree(d, ignore_errors=True)

    @staticmethod
    def _kill(pgid):
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def stop(self):
        with self.lock:
            self.stopping = True
            for g in list(self.groups):
                self._kill(g)


def home_caches():
    """Cache locations that default under HOME, resolved from the real environment before HOME is pinned."""
    out = {}
    if shutil.which('go'):
        keys = ['GOMODCACHE', 'GOPATH', 'GOCACHE']
        try:
            r = subprocess.run(['go', 'env'] + keys, capture_output=True, text=True, timeout=30)
            vals = r.stdout.split('\n') if r.returncode == 0 else []
        except (OSError, subprocess.TimeoutExpired):
            vals = []
        out.update({k: v.strip() for k, v in zip(keys, vals) if v.strip()})
    pw = os.environ.get('PLAYWRIGHT_BROWSERS_PATH')
    if not pw:
        local = os.environ.get('LOCALAPPDATA', '')
        for c in (os.path.expanduser('~/Library/Caches/ms-playwright'), os.path.expanduser('~/.cache/ms-playwright'),
                  os.path.join(local, 'ms-playwright') if local else ''):
            if c and os.path.isdir(c):
                pw = c
                break
    if pw:
        out['PLAYWRIGHT_BROWSERS_PATH'] = pw
    return out


def canary(real_home, root, max_files=2000, max_bytes=5 << 20):
    """Files under the real ~/.canon that name the sweep root: anything a mutant wrote there carries that path.
    .git and node_modules are skipped, so a checkout's objects never use up the file budget before events/."""
    needles = {root.encode(), os.path.realpath(root).encode()}   # macOS: /var/... is /private/var/... to getcwd
    hits, seen = [], 0
    for dirpath, dirs, names in os.walk(os.path.join(real_home, '.canon')):
        dirs[:] = sorted(x for x in dirs if x not in ('.git', 'node_modules'))
        for n in sorted(names):
            f = os.path.join(dirpath, n)
            if seen >= max_files:
                return hits
            try:
                if os.path.islink(f) or not os.path.isfile(f) or os.path.getsize(f) >= max_bytes:
                    continue
                seen += 1
                with open(f, 'rb') as fh:
                    data = fh.read()
            except OSError:   # a real writer can remove or rotate a file mid-scan
                continue
            if b'\0' not in data and any(x in data for x in needles):
                hits.append(f)
    return hits


def gate_base():
    """t-99d2: the gates' base, from `sprint base-ref` (its one owner: gate_base in tools/ticket-root.sh). shutil.which finds sprint.cmd on
    Windows, and running its resolved path avoids the .cmd shim gotcha of a bare name without a shell. Without sprint on PATH (mutant-sweep
    installed on its own), the same rule here: origin/HEAD's branch, else main, else master, merge-base with origin/<it>."""
    sp = shutil.which('sprint')
    if sp:
        r = subprocess.run([sp, 'base-ref'], capture_output=True, text=True)
        out = (r.stdout + r.stderr).strip()
        # an older sprint without base-ref says so (unknown command / usage): use the lookup below instead of stopping
        if r.returncode == 0 or any(k in out for k in ('no default branch', 'no origin/', 'no common ancestor')):
            return r, ('sprint base-ref: ' + (out or 'failed') + '; pass --base <ref>')
    h = git('symbolic-ref', '-q', '--short', 'refs/remotes/origin/HEAD')
    b = h.stdout.strip()[len('origin/'):] if h.returncode == 0 and h.stdout.strip().startswith('origin/') else ''
    if not b:
        for c in ('main', 'master'):
            if git('rev-parse', '-q', '--verify', 'refs/heads/' + c).returncode == 0:
                b = c
                break
    if not b:   # a clone without origin/HEAD or a local default branch: the remote's own main or master (as _base_branch)
        for c in ('main', 'master'):
            if git('rev-parse', '-q', '--verify', 'refs/remotes/origin/' + c).returncode == 0:
                b = c
                break
    if not b:
        return git('rev-parse', '--verify', '--quiet', 'refs/heads/no-default-branch'), 'no default branch (origin/HEAD unset, no main or master); pass --base <ref>'
    return git('merge-base', 'HEAD', 'origin/' + b), f'git merge-base HEAD origin/{b} failed; pass --base <ref>'


def main():
    real_home = os.path.expanduser('~')   # read at launch, before anything pins HOME
    ap = argparse.ArgumentParser(prog='mutant-sweep', description='Generated mutants over changed lines (advisory).')
    ap.add_argument('--base')
    ap.add_argument('--jobs', type=int, default=min(os.cpu_count() or 1, 8))
    ap.add_argument('--timeout', type=int, default=300)
    ap.add_argument('--report')
    ap.add_argument('--reverts', metavar='FILE.json')
    ap.add_argument('--map', action='append', default=[], metavar='FILE=CMD')
    a = ap.parse_args()
    if a.reverts and (a.map or a.report):
        ap.error('--reverts takes no --map and no --report')
    if not a.reverts and not a.map:
        ap.error('at least one --map <file>=<test cmd> is required')
    if a.jobs < 1 or a.timeout < 1:
        ap.error('--jobs and --timeout must be at least 1')
    r = git('rev-parse', '--show-toplevel')
    if r.returncode:
        print('mutant-sweep: not inside a git work tree', file=sys.stderr)
        return 2
    top = r.stdout.strip()
    a.reverts_path = os.path.abspath(a.reverts) if a.reverts else None   # relative to where it was typed, not the top
    os.chdir(top)
    if a.base:
        r = git('rev-parse', '--verify', '--quiet', a.base + '^{commit}')
        what = f'--base {a.base} is not a commit'
    else:
        r, what = gate_base()
    if r.returncode or not r.stdout.strip():
        print(f'mutant-sweep: {what}', file=sys.stderr)
        return 2
    base = r.stdout.strip()
    if a.reverts:
        return run_reverts(a, base, top, real_home)

    maps = {}
    for m in a.map:
        f, sep, cmd = m.partition('=')
        if not sep or not f or not cmd.strip():
            ap.error(f'--map needs <file>=<test cmd>: {m!r}')
        f = os.path.normpath(f)
        if os.path.isabs(f) or f == '..' or f.startswith('..' + os.sep):
            ap.error(f'--map file must be inside the project: {f}')
        maps[f] = cmd

    r = git('ls-files', '-z', '--cached', '--others', '--exclude-standard')
    files = [x for x in r.stdout.split('\0') if x]
    untracked = set(x for x in git('ls-files', '-z', '--others', '--exclude-standard').stdout.split('\0') if x)
    changed = set(x for x in git('diff', '-z', '--name-only', '--no-renames', base).stdout.split('\0') if x) | untracked

    unsupported, unmapped, todo = [], [], []
    for path in sorted(changed):
        if path in maps or not os.path.isfile(path) or os.path.islink(path) or is_test_path(path):
            continue
        with open(path, errors='replace') as fh:
            if lang_of(path, fh.read(4096)):
                unmapped.append(path)
    for path, cmd in maps.items():
        if not os.path.isfile(path) or os.path.islink(path):
            print(f'mutant-sweep: --map file not found: {path}', file=sys.stderr)
            return 2
        text = open(path, errors='replace').read()
        lang = lang_of(path, text)
        if lang is None:
            unsupported.append(path)
            continue
        if lang == 'js' and not shutil.which('node'):
            unsupported.append(path + ' (node not found)')
            continue
        if lang == 'go' and not shutil.which('gofmt'):
            unsupported.append(path + ' (gofmt not found)')
            continue
        want = changed_lines(base, path, untracked) if path in changed else set()
        src = text.split('\n')
        for i, line in candidate_lines(text, lang, want):
            for name, new in mutants_for_line(line, lang):
                if new == line:
                    continue
                todo.append((path, i, name, '\n'.join(src[:i] + [new] + src[i + 1:]), lang, cmd))

    nskip = SKIPPED['var'] + SKIPPED['out']
    skipped_note = f"skipped by rule: {nskip} (bare-variable strings {SKIPPED['var']}, output-only lines {SKIPPED['out']})" if nskip else ''
    env = dict(os.environ, **home_caches())
    root = tempfile.mkdtemp(prefix='mutant-sweep.')
    if any(t[4] == 'go' for t in todo):
        env['GOCACHE'] = os.path.join(root, 'gocache')   # one cache for the sweep's builds (go's cache is safe for parallel use), gone with the root
    sweep = Sweep(root, top, files, env, a.timeout)

    def on_signal(sig, _frm):
        sweep.stop()
        raise KeyboardInterrupt
    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    results = []
    ex = ThreadPoolExecutor(a.jobs)
    try:
        print(f'mutant-sweep: base {base[:12]}, {len(todo)} mutants in {len(maps) - len(unsupported)} file(s)', flush=True)
        if skipped_note:
            print(skipped_note, flush=True)
        for p in unsupported:
            print(f'unsupported: {p}')
        for p in unmapped:
            print(f'unmapped: {p}')
        # the main thread only waits, so a signal never lands between starting a test and recording its group
        base_futs = {ex.submit(sweep.run, cmd): cmd for cmd in sorted({t[5] for t in todo})}
        pending = set(base_futs)
        while pending:
            _, pending = wait(pending, timeout=0.5)
        for f, cmd in base_futs.items():
            st, why = f.result()
            if st != 'SURVIVED':
                print(f'baseline fails: {cmd} ({st} {why})'.rstrip(), file=sys.stderr)
                return 1
        futs = {ex.submit(sweep.run, cmd, path, new, lang): (path, i, name) for path, i, name, new, lang, cmd in todo}
        pending = set(futs)
        while pending:
            done, pending = wait(pending, timeout=0.5, return_when=FIRST_COMPLETED)
            for f in done:
                results.append((*futs[f], *f.result()))
    except KeyboardInterrupt:
        sweep.stop()
        ex.shutdown(wait=True, cancel_futures=True)
        print('mutant-sweep: interrupted; every test stopped and temp files removed', file=sys.stderr)
        return 130
    finally:
        sweep.stop()
        ex.shutdown(wait=True, cancel_futures=True)
        shutil.rmtree(root, ignore_errors=True)

    order = ['KILLED', 'KILLED(crash)', 'KILLED(timeout)', 'SURVIVED', 'INVALID']
    counts = {k: sum(1 for x in results if x[3] == k) for k in order}
    print('  '.join(f'{k} {v}' for k, v in counts.items()))
    results.sort(key=lambda x: (x[0], x[1], x[2]))
    srcs = {p: open(p, errors='replace').read().split('\n') for p in maps if p not in unsupported}
    surv = [x for x in results if x[3] == 'SURVIVED']
    for path, i, name, st, why in surv:
        print(f'{path}:{i + 1} {name} | {srcs[path][i].strip()[:100]}')
    leaks = canary(real_home, root)
    if a.report:
        with open(a.report, 'w') as fh:
            fh.write('# Mutation Report\n\n' + f'Base `{base[:12]}`. ' + ', '.join(f'{k} {v}' for k, v in counts.items()) + '.\n\n')
            fh.write('Each mutant ran in its own copy with HOME, TMPDIR, CANON_HOME and XDG_CONFIG_HOME pinned inside it. Canary: '
                     + (', '.join(f'LEAK `{f}`' for f in leaks) if leaks else 'real ~/.canon untouched') + '.\n\n')
            if skipped_note:
                fh.write(skipped_note + '\n\n')
            for p in unsupported:
                fh.write(f'- unsupported: `{p}`\n')
            for p in unmapped:
                fh.write(f'- unmapped: `{p}`\n')
            fh.write('\n| File:line | Mutation | Verdict | Source |\n|---|---|---|---|\n')
            cell = lambda t: t.replace('|', '\\|')
            for path, i, name, st, why in surv:
                fh.write(f'| {path}:{i + 1} | `{cell(name)}` | SURVIVED | `{cell(srcs[path][i].strip()[:80])}` |\n')
    for f in leaks:
        print(f'mutant-sweep: LEAK {f} names the sweep root {root}', file=sys.stderr)
    if leaks:
        return 4
    print('canary: real ~/.canon untouched')
    return 0


if __name__ == '__main__':
    sys.exit(main())
