---
name: mutation-test
description: Generates mutants over a sprint's changed lines (mutant-sweep) and triages every survivor — a surviving mutant is a test that cannot fail. Use when asked to mutation-test, check whether tests have teeth, or find tests that pass no matter what the code does. A non-binding pre-evaluator step at sprint close for logic changes, not a close gate.
category: dev
tags: [testing, quality, mutation-testing, verification]
hidden: true
---

# Mutation Test

Operationalizes canon's thesis that **"the tests pass" is a claim that needs its own evidence.**
Break the code on purpose: flip a boolean, negate a conditional, delete a statement — then run the
suite. If nothing fails, the test was decoration. A surviving mutant is a **test that cannot fail.**

At sprint close this is a **pre-evaluator step for shell, JS, Python or Go logic changes** (t-087c): run it, kill or
triage every survivor, record the result in `evidence/`, then the evaluator is dispatched. It is **non-binding, not a
gate**: it reports surviving mutants and never blocks `sprint complete`. But it is not skippable without a reason: the
Wrapup Gates row reads `ran | …` or `mutation-test | skipped | <reason>`. When every new guard in the diff has a proved revert
row (see "Hand revert proofs"), the row may read `mutation-test | skipped | revert-proved by hand (N)`, N being the `PROVED`
count in a stamped `evidence/reverts.log`. A count typed without that log is not a reason: `sprint check-evidence` refuses the row when the
numbers differ or the log is missing, unusable or out of date. Without that row, a stale sweep log is not re-stamped
(`complete.md` step 3, close-speed rules).
It **complements, does not replace, the fresh-context evaluator**: the evaluator checks acceptance
criteria against the code; mutation-test checks whether the tests protecting that code have teeth.

## Run the sweep, on changed lines only

`mutant-sweep` (bare, on PATH like `sprint`; `tools/mutant-sweep` in canon; needs `python3`) generates
the mutants; do not pick them by hand (hand-picked sets missed the gaps that cost `t-b860` three
failed evaluator runs). Run it from the project root:

```bash
mutant-sweep --map <logic file>=<test command> [--map ...] --report .tickets/<id>/mutation-report.md
```

- **Logic files only.** Map production shell, JS, Python and Go files from the sprint diff; never docs, config,
  generated files or the tests themselves (mutating a test proves nothing). If the diff changed no
  logic file, report "no logic files changed" and stop.
- **One `--map` per changed logic file**, naming the test command that covers it: take it from
  `acceptance.md ## Test Plan` and the tests changed alongside. The tool never guesses: a changed
  shell, JS, Python or Go file with no `--map` is listed `unmapped`, so a gap shows instead of passing silently.
- **A map must finish well inside `--timeout` (300 s).** A file slower than that (`tests/evidence.sh`, 523 s) fails at the baseline and mutates nothing: map a focused command (the file's setup plus the new block), check by hand that one mutant fails it, and leave the whole file to the full-suite stamp (t-c923; class: sweep-map-exceeds-timeout; id: P-081).
- **Scope = changed lines.** Only lines added or changed since `sprint base-ref` (the merge-base of HEAD and origin's default branch)
  (`--base <ref>` to override) are mutated. A failed merge-base exits 2 and runs nothing.
- **Shell, JS, Python and Go** (`bash -n` / `node --check` / `python3 -m py_compile` / `gofmt -e` drop mutants
  that do not parse, reported `INVALID`, never counted as survivors); any other mapped file is listed `unsupported`.
  A Go file's `--map` test should be the narrowest package test (`go test ./<pkg>/ -run <Name>`): a mutant that
  does not type-check fails that test and is KILLED(crash).
- **Operators** (one fixed table in the tool, applied at every occurrence): comparison and
  `&&`/`||`/`and`/`or` flips, off-by-one, `true`/`false`/`None`, `is`/`in` and `err != nil` flips, negation removal, return/exit codes, sort/unique
  removal (`sorted()`/`set()` too), a dropped `&&`/`||` operand, a dropped regex anchor, a widened pattern, an emptied
  string constant, and whole-line deletion. Two shell-only rules leave mutants out, counted in the report as
  `skipped by rule:`: a double-quoted string that is only variable expansions (`"$x"`, `"$a/$b"`) is not emptied
  (it mostly falls back to the cwd or a default, an equivalent mutant), and a line that is only `echo`/`printf` gets
  just `delete-line` (an emptied message only proves a test pins its text).
- **Isolation.** Every mutant runs in a fresh copy of the project (tracked + untracked files, no
  `.git`) with its own `HOME`, `TMPDIR`, `CANON_HOME` and `XDG_CONFIG_HOME`; the real tree is never written.
  Caches that default under HOME (`GOMODCACHE`, `GOPATH`, `GOCACHE`, `PLAYWRIGHT_BROWSERS_PATH`) are passed through.
  Each test runs in its own process group, killed after it exits or times out (`--timeout`, default
  300 s); Ctrl-C/TERM stops every test and removes the temp root. So it runs inline, not in a
  dispatched subagent.
- **Baseline.** Each test command first runs on an unmutated copy; if it fails there (for example
  it needs the project's `.git`), the tool stops with `baseline fails: <cmd>` instead of reporting
  false kills. Map a test that does not need git history, or note the file as not swept.

Verdicts: `KILLED` (the test failed with a `FAIL`/`not ok` line, quoted), `KILLED(crash)` (failed
without one), `KILLED(timeout)`, `SURVIVED`, `INVALID`. The tool exits 0 after a sweep (4 if the canary below finds a leak).

**Canary.** After the sweep the tool scans the real `~/.canon` for the sweep's temp path (anything a
mutant wrote there carries it). Clean: `canary: real ~/.canon untouched`. A hit prints
`mutant-sweep: LEAK <file>` and exits 4 (after the report): a mutant escaped its pins. Remove the
leaked lines from that file before closing, and note it in the report.

## Hand revert proofs (`--reverts`)

For a sprint whose guards are few, or whose suites are too slow to sweep, prove each guard by running its revert:

```bash
mutant-sweep --reverts .tickets/<id>/evidence/reverts.json
```

`reverts.json` is a list of rows, one per guard: `guard` (a name), `file`, `from` (text found exactly once in the committed file),
`to` (empty deletes it), `test` (a command) and `expect` (the failure text of the assertion that guards it). Each row runs in its
own clone of `HEAD`, so commit first. Only `PROVED` counts. `SURVIVED`: no test fails. `ELSEWHERE`: something else failed first, so
the guard is masked. `BAD-EXPECT`: the unchanged run already prints `expect`. It then lists
`unproven: <file>:<line>:<col> <text>`, one entry for each changed condition no proved row changes, and
`unproven total: <n> (per condition)`. A row covers only what differs between its `from` and `to`: dropping one operand with its `&&`
or `||` covers that operand, and inserted text (`false && `) covers the condition it sits in or beside.

A condition is: in shell, each `&&`/`||` operand inside `[[ ]]`, `(( ))` or an `if`/`elif`/`while`; a lone `[[ ]]`, `[ ]` or `(( ))`
test; `X || <action>`, counted once with X (a row changing only the action covers it); a lone `if`/`elif <command>`. In awk inside a
multi-line shell string and in Go, each operand of an `if` and a lone `if`. In Python and JS, each operand of an `if`. Any other line
with a comparison, boolean, negation or dropped-operand mutant is one entry, and so is a line after one ending in `&&`, `||`, `and`
or `or`. A row that edits two places on one line also covers what lies between them. Not seen: a Go `if` body on its `if` line, shell on a line
that closes a string opened on an earlier line or inside `"$( )"`, awk on one quoted line, a Python or JS bare truthiness test inside anything but an `if`, and any shape not named here. Give a guard the list
cannot see its own row.

Answer each entry with a row, or with its own line in `.tickets/<id>/evidence/reverts-triage.md`:

```
- tools/g.sh:12:4 — system: cd into the checkout fails only when the disk does
```

The word is one of `covered` (a second check covers it), `message` (it only changes a message), `system` (it fires only when git or
the system fails) or `not-a-check` (it refuses, skips and catches nothing). A reason for several lines, a whole file, or that says only
`no failing test` answers nothing. With the `revert-proved by hand (N)` row, `sprint check-evidence` refuses while any entry is
unanswered, or `reverts.log` is not fresh and green at the commit. The evaluator still judges whether each reason is true.

Run it unstamped before the reviewer. After the last reviewer or security-review fix is committed, stamp it once:

```bash
sprint evidence stamp <id> reverts -- mutant-sweep --reverts .tickets/<id>/evidence/reverts.json
```

No working Python 3: record `mutation-test | skipped | no python3`.

## Triage every survivor

A surviving mutant is a place where the code can be broken and no test complains. For each one,
before the reviewer and evaluator run:

1. **Fix a test** — state the expectation independently (see README's "test that could not fail"
   example) so the mutant fails it, then re-run the sweep; or
2. **Delete a redundant check** the mutant shows does nothing; or
3. **Mark it equivalent, with a reason** (why no input can tell the mutant from the code): the reason is a probe showing no input reaches the difference, not an argument (t-2af0; class: equivalent-mutant-unproven; id: P-001).

Append the triage under the tool's table in `.tickets/<id>/mutation-report.md`:

```markdown
## Triage
- tools/foo.sh:42 `cmp: == -> !=@14` — fixed: tests/foo.sh pins the `==` branch.
- tools/foo.sh:55 `delete-line` — equivalent: the `if` above already returns 0.
```

If zero mutants survive, say so — that is a passing signal, not a no-op. Non-binding: it never
blocks close.

## Record it in evidence/

Once every survivor is killed or triaged and any test fix is committed, re-run the final sweep through the evidence stamp,
on that clean commit, before the evaluator is dispatched:

```bash
sprint evidence stamp <id> mutant-sweep -- mutant-sweep --map <logic file>=<test command> [--map ...] --report .tickets/<id>/mutation-report.md
```

The log in `.tickets/<id>/evidence/mutant-sweep.log` names the commit that was swept; re-stamp after any later tracked
change. The re-run rewrites `mutation-report.md`, so append the `## Triage` section again after it (`.tickets/` is
evidence-neutral: editing the report does not make the stamp stale). A sweep with survivors still exits 0. A leak (exit 4) or a failed merge-base (exit 2) leaves a non-zero log, and
`sprint check-evidence` refuses to let the evaluator run until it is fixed and re-stamped.

## Promotion path (out of scope here)

This skill runs before the evaluator but stays non-binding by design. Promoting it to a **binding close gate** is deliberately
deferred: do it only once the false-positive rate is known from real runs, and only for
logic-bearing changes — gated by a structural path check (the close-gate model tier once
used a docs-only allowlist for this; `skills/sprint/reference/complete.md` retired it in
`t-4b5a`, so any promotion would need its own). Until then, no `tools/sprint`
`_gate_*` function references this skill.

## Gotchas

- **A moved file mutates every moved line.** The sweep diffs with `--no-renames`, so a rename counts all its lines as changed (10,727 mutants for a Go move): map only files with real edits, and hand-mutate the `git diff -M` diff of moved files (`t-8020`).
- **A survivor on a line the diff did not change cannot appear** — only changed lines are mutated.
  A guard the sprint relies on but did not touch needs its own revert test.
- **Slow tests.** Every mutant runs its mapped command once; map the narrowest test that covers the
  file, not the full suite.
- **Flaky tests** produce false kills. If a kill cannot be reproduced, treat it as survived and flag
  the flake.
- **A test that starts a process in a new session** (`setsid`, a daemon that detaches) leaves the
  test's process group, so the tool cannot stop it; such a test must stop its own children.
