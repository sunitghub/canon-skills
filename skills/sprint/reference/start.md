---
name: start
description: Full sprint-start protocol — ticket creation, tier classification, planning files, research, grill, impact analysis, approval
category: dev
tags: [workflow, planning, sprint]
hidden: true
---

# Sprint Start

The normal path is `start-checklist.md` (one page); this file is the full protocol and its reasons.

**Trigger:** "sprint start", "start a sprint for X", "let's work on X" — or any normal/high-risk request to add, fix, update, debug, implement, or build something.

**Resuming:** `sprint start <id>` refuses an in_progress ticket. When asked to `sprint continue <id>`, run it: it is read-only and prints the ticket's state and its Start context (step 1). Then read the related DECISIONS rows and that block instead of DECISIONS.md and HANDOFF.md, open `plan.md` and `acceptance.md` to find the first unchecked item, and carry on from there. Do not re-orient from scratch or re-ask for a plan approval already recorded in `plan.md`.

## Contents

Steps (normal-tier skips 7-9; high-risk runs the full pipeline):
- 1. Ticket and context
- 2. Skill check
- 3. Classify tier
- 4. Planning files
- 5. Context
- 6. Normal path
- 7. Research high-risk work
- 8. Grill high-risk work
- 9. Impact analysis for high-risk work
- 10. Sprint brief
- 11. Wait for explicit approval

Start checklist — rules that need no reference read (each owned by the step named):
- Pass the real ticket id, never a paraphrased title (step 1).
- Never write ticket status directly; `sprint`/`tkt` own it (`SKILL.md`).
- A template-only Description is not "unspecified" — acceptance.md/plan.md may hold the contract (step 4).

1. **Ticket and context.** Run `sprint start "<title>"` or `sprint start <ticket-id>`. If the request already names an existing ticket, pass that ID verbatim — only pass a title when no ticket exists yet. Per `sprint start --help`: a title creates a new ticket; an ID starts the sprint on the existing one, no duplicate created. It matches its argument against existing tickets first, so a paraphrased title instead of the real ID causes a false miss and a duplicate ticket. `sprint start` creates/starts the ticket, marks it active, ensures `DECISIONS.md`/`HANDOFF.md` exist, and seeds `acceptance.md`/`plan.md` skeletons (see Planning Files) if absent. Once started, **read the ticket's own docs before drafting a plan or asking the user for direction**: `sprint start` ends with a `Start context` block (t-209e) holding `.tickets/<id>/ticket.md`'s body (the Description), whether `acceptance.md` and `plan.md` are template, written or approved, `research.md`'s size, the active skills and HANDOFF.md's Current Focus and In Progress. Read it instead of opening those files; open one only when its line says `cut` or `(unavailable)`, or when a step needs its full text. Read `tools/ticket.md` (the `tkt`/`sprint` CLI help — a **different file** from the ticket's own `ticket.md`, which holds the Description and frontmatter) only if you need a command you don't know: a plain relative path inside canon itself; inside a consumer project (`tools/` not symlinked in), find it via `command -v sprint`'s containing directory instead (`where sprint` on Windows if `command -v` returns nothing) — `ticket.md` sits beside `sprint` there. An empty or template-only Description does not mean the work is unspecified — the build contract may live entirely in `acceptance.md`/`plan.md` (see Planning Files).

2. **Skill check.** Read the Start context's `skills:` line (the project's active skills; `sprint skills list` shows the whole catalog) and ask: does an existing skill already cover this work? If yes, use it — don't reinvent. If no skill covers it and the work is reusable across projects, note it as a candidate for a new skill in `plan.md`. Building a new skill follows the same sprint flow as any other work.

3. **Classify tier.** Decide normal vs high-risk using the workflow tiers in `skills/sprint/SKILL.md`. The `trivial` and `bugfix` tiers are not chosen here — they are *complete-time downgrades* decided at close from the actual diff (see `reference/complete.md` steps 2-3); a sprint always starts as normal or high-risk.
   - **Maintenance-skills chore (t-354b).** If the active ticket's `ticket.md`
     frontmatter carries a `skills:` line (a Chore created via the board's
     Maintenance multi-select or `tkt create --skills`, allowlisted to
     `context-check`, `context-doctor`, `dead-code-cleanup`), the sprint's
     **planned work IS running those skills**: read each named skill's
     `SKILL.md` and follow it, and seed `acceptance.md ## Criteria` with each
     skill's expected output (e.g. "`context-doctor` writes `claude-optimization.md`
     with a Summary table"; "`dead-code-cleanup` reports candidates and removes
     only those the user confirms"). **Close tier follows what actually changed,
     never the "maintenance" label** (same invariant as bugfix): a run whose
     whole output is reports/`.md` is a two-way change (the project's light check may close it light; the binding
     evaluator still grades the report), while a `dead-code-cleanup` that actually
     **deletes code** is a normal-tier close with the binding evaluator mandatory.
     `dead-code-cleanup` is advisory-first — never delete without explicit user
     confirmation.

4. **Planning files.** Both files were already seeded by step 1 (skeleton `## Criteria`/`## Test Plan`/`## QA` in `acceptance.md`, skeleton `## Sign-off`/`## Approach`/`## Files`/`## Decisions` in `plan.md`) — fill them in now, before the brief. The approval gate in step 11 blocks code, not planning file content.
   - `acceptance.md` — specific, binary conditions that define "done" under `## Criteria` and `## Test Plan`. For criteria that depend on a server field, computed value, or internal state: name the exact field or condition, not just the user-visible behavior. "Blocked when `acceptance_unchecked` is true" is verifiable; "blocked when items are unchecked" is ambiguous — two similar-sounding conditions can map to different fields and the evaluator cannot distinguish them without live execution. `## QA`'s "Tested locally" box also blocks close if left unchecked — check it once you've actually verified the change, not before. This "not before" discipline applies to every box in `## Criteria`, `## Test Plan`, and `## QA`, not just this one: tick each box at the moment its evidence exists, never in bulk. A single find-replace across the checklist converts unverified items into claims silently, and `sprint complete` cannot tell the difference — it gates on boxes being *checked*, not on them being *true*. Live-reproduced (a consumer project, `t-f413`): three items were bulk-ticked, including "verified across all 25 nodes", which the evaluator later falsified against a capture containing 15.
   - **A criterion may not depend on an artifact the close sequence has not produced yet.** Criteria are graded by the evaluator at `complete.md` **step 3**, so anything a criterion cites must already exist. `summary.md` is written at **step 8**, so a criterion requiring something "recorded in `summary.md`" demands what cannot be there and fails correctly. `eval-report.md` is the grading step's *own* output, so citing it is circular. `review-notes.md` does exist by then (step 2) but is advisory and skipped on the `bugfix` and `demo` paths, so leaning on it makes a criterion tier-dependent. Cite instead: `acceptance.md` itself, `plan.md`, `research.md`, the code and its output, or an evidence file this sprint writes during implementation. A Test Plan item that depends on the evaluator's own elapsed minutes or budget is circular for the same reason (it failed pass 1 in `t-e3cd`).
   - **A criterion that needs a person (t-aa24).** Tag it `[manual]` after the checkbox (`- [ ] [manual] The list looks right in a browser`) when only a human can judge it: look and feel, a real device or browser, a flow on a machine the gates do not have. The pre-flight (`sprint check-evidence`) then refuses to dispatch the evaluator until `sprint manual-qa <id> --step "<what>|pass"` has recorded what the person tested, in their own words (t-a238), so a failing run never has to teach it (ToDo-Demo t-32ah: three evaluator runs, about 93% of the ticket's tokens). A criterion a gate can check is not tagged. When a fix changes a criterion's meaning, amend it in `acceptance.md` in the same step.
   - **Each item a `## Test Plan` line names is graded on its own.** When a planned test changes place, reword its line to name the file it went to before ticking it (t-788f; class: test-plan-line-stale; id: P-127). A line that names several paths ("Save & End, Kill, reap"), variants (worktree vs main), themes ("in dark and light") or a UI cap plus a toast is graded per named item, so map every one to its own assertion before the gates are dispatched. A "covered by existing test X" claim needs a read of X showing it reaches that path; spec-wide routes and stubs often bypass it (`t-f553`, `t-d9e6`, `t-9e5c`, `t-5716`). Save evidence under `.tickets/<id>/evidence/`, never only in `/tmp`, and write each log with `sprint evidence stamp <id> <name> -- <command>` (a `sprint` subcommand, so it runs from bash, PowerShell or cmd.exe): it writes line 1 `HEAD <sha> <UTC time>`, the command and a last line `exit <rc>`, and refuses on a dirty tracked tree, so the stamp names the commit that was tested. A hand-written stamp is the exception that fails: only 18 of 154 real logs had the documented shape (`t-e3cd`). Stamp the full board spec with `--out .tickets/<id>/evidence/<dir>` (its reports and their sha256 then let a later baseline-only change be re-judged by a stamped guard run instead of a 35-minute re-run, t-a3d7), and run `sprint check-evidence <id>` before dispatching the evaluator. t-749b: the full board spec and the full suite are stamped once, after the evaluator's pass (the evaluator grades `sprint fast-evidence` and the `--grep` runs; complete.md "Heavy stamps after the evaluator"), so a Test Plan line for either names that order. Stamp the full suite with `sprint evidence stamp <id> test-sh --clean-copy -- <command>` (a clean copy of HEAD; the log lands in the sprint's ticket folder and names that HEAD) and re-stamp after any later tracked change; an `(uncommitted)` stamp is never reusable. The evaluator re-runs less for a `fresh` log (`eval.md` step 5b, `sprint evidence check`), never for a stale or unstamped one. Any count you quote must match the logs you kept (`t-183f`, `t-a2f9`). Before dispatch, diff each promised assertion against the test diff, run each Test Plan command exactly as written and read its count (`go test -run` matching nothing passes), and back a "doc and code agree" line with a test that reads the doc (t-be64, t-0aa7, t-ced8, t-15b5, t-75f5, t-862e; class: test-plan-promise-unfulfilled; id: P-007). Stamp every run you cite (a `--grep` group, solo flake reruns, a pty reproduction) from a clone of the final head; a criterion checked against data the gate sandbox cannot read (`~/.claude` transcripts) needs a stamped log from an independent checker, shown to fail on a broken copy (t-63a7, t-3d04, t-ada9, t-6fb8; class: unstamped-or-unreachable-evidence; id: P-008).
   - **Name only assertions the spec makes (t-df0a, t-e4e8, t-01e9).** Write a Test Plan line only for an assertion the spec makes: read the spec, write each acceptance line from the code it describes (`+N open` counted both), and check each named assertion exists (a named Enter, menu Close or aria-selected that no spec asserts fails the evaluator); give each new branch (`needs-you`, `_ending`) a mutant that fails it (t-df0a, t-e4e8, t-01e9; class: test-plan-names-unmade-assertion; id: P-160).
   - **Verify the plan's premise before approval.** A perf or cost ticket measures each proposed lever on real data, and a UI ticket finds where the user's flow really lives (their screenshot's path), so the plan targets the lever and surface that matter (t-43a2, t-2602, t-23f6, t-ccf5; class: plan-premise-unverified; id: P-006).
   - **Every change a criterion names is on the branch before the evaluator runs.** A release (push, tag, a green public workflow) is never a criterion: canon releases after the close, so put it under a post-close heading from the start (t-2c06; class: release-in-close-criteria; id: P-126). A CHANGELOG note meant for the version heading is either a criterion met now or no criterion (`t-8854`). A criterion that needs a live run you cannot do here (an unauthenticated harness, another OS) is worded to what can be checked, or waived by the user before grading; an "offers exactly X" list is taken from the code that builds it and asserted exactly (`toEqual`) (`t-1583`, `t-99b2`).
   - **A criterion states its limit (t-6387).** Name a closed list, a file or command that yields the list, or a stated limit. Bad: "no claim it does not make", or "a Bash call whose command runs a test" with no list of forms. Good: "each quoted string has a captured file". With no limit, each evaluator run finds another true miss and fixing them never ends (t-d3c6: nine runs; t-e590: three).
   - **A criterion referencing a gitignored file (e.g. `DECISIONS.md`) must say so explicitly**
     and instruct the evaluator to read it directly — `eval.md`'s changed-files-list method
     (`git diff --name-only`) can never see a file that's gitignored, so an unqualified
     reference to one is an ungradeable criterion, not a real gap (`t-bcbc`).
   - **Visual acceptance criteria (required for UI-affecting work).** If this
     sprint changes anything user-visible — UI layout, component markup,
     styling/CSS (**including CSS embedded in code**: Streamlit `_CSS` strings,
     styled-components/CSS-in-JS, inline `style=` attributes, theme tokens),
     theming, or a widget swap — `acceptance.md ## Criteria` **must** include at
     least one *visual* criterion pinning the expected **rendered** state of the
     affected element (e.g. "the primary Ask button renders with the aqua→green
     gradient fill and dark label"), and `## Test Plan` must include a
     rendered-output verification step. The trigger is *user-visible impact*, not
     the file extension in the diff — a change that touches no `.css`/`.html`
     file (a `_CSS`-string edit, or a widget swap that changes a rendered testid)
     is still a UI change. **Logic/unit tests are render-blind:** Streamlit
     AppTest, jsdom, and logic-only snapshots verify behavior/DOM structure but
     cannot see computed styles, gradients, or a rendered testid — a criterion
     that only asserts behavior will not catch a styling regression (live case:
     a consumer project's `t-b75f` wrapped a button in `st.form`, silently changing its
     testid and dropping its gradient, invisible to AppTest until a later bug
     ticket). The reviewer/evaluator verify visual criteria against actual
     rendered output — see `shared-gate-protocol.md ## Self-serve visual
     verification` for the browser-binary recipe (no Node/Playwright needed).
   - **Untrusted-input criterion (required when the sprint adds a tool, endpoint, or parser that
     reads input it does not control** — files or JSON from a user-picked folder, request payloads,
     paths). `## Test Plan` must include a malformed-input step **run before the close gates are
     dispatched**: feed it the shapes it must survive — wrong types (list/dict/null/NaN where a
     scalar is expected), empty, huge or deeply nested input, CRLF/binary, symlinks and `..` in
     paths — and assert it fails cleanly (a structured error, never a traceback or a silently
     unenforced limit). A short random loop of a few hundred cases is enough. Live-caught:
     `t-57df`'s evaluator failed twice on crashes a pre-gate fuzz would have found, and `t-23d8`'s
     reviewer found a NaN cost cap and inner symlinks the same way. Also feed code that rewrites a delimited block in a user's file the shapes that break it: markers quoted inside a code fence, duplicate or unclosed pairs, and CRLF (`t-bd3e`); and on every refusal path assert nothing was left behind, creating side effects only after the last refusal check (`t-47f1`). Add Unicode whitespace (NBSP, U+2028) and whitespace-only lines, and half-typed input (`t-`, a trailing comma); a parser rewrite runs old and new over the same inputs and diffs them (t-5157, t-b198; class: input-handling-not-fuzzed; id: P-005). For `Tier: high-risk` sprints of
     this kind, or any sprint of this kind whose blast radius is real, plan the optional advisory break-it gate too
     (`reference/break-it.md` says when).
   - **Scenario-backed acceptance criteria (optional — for input→output claims).** A criterion
     that is a genuine input→output claim MAY carry a Given/When/Then block — an inline
     ` ```gherkin ` block (`t-6e32`), or a ` ```gherkin-file ` reference to a ticket-local
     `.feature` (`t-f89a`). If it does, `## Test Plan` **must** name the exact runner command
     that executes it (e.g. `python dsl_runner.py specs/discount.feature`): the evaluator grades a
     **scenario-backed** criterion by *running that command and reading the boolean exit code*,
     not by reading prose. A ` ```gherkin-file ` reference MAY additionally carry a
     `runner: <cmd>` line inside the fence (e.g. `runner: python dsl_runner.py`, `t-6f8e`) — when
     present it is the **structured home** of the runner command: the board renders the resolved
     `<runner> <feature-path>` beneath the scenario panel (display only — the board never executes
     it) and the evaluator forms and runs that same command, so the command travels with the spec
     it checks instead of living only in prose. The `## Test Plan` item still carries the checkable
     line (it may restate that command or reference the scenario's runner). canon ships no runner —
     the project provides a small fixed-pattern one,
     deliberately not a general Gherkin engine.
     This is additive — most criteria stay prose; use it only where a machine can answer
     pass/fail. **Ordering (what makes it a real check):** scenario-backed criteria must be
     **locked at the sprint-start approval gate**, before implementation — never add or edit a
     scenario during implementation to match the code you just wrote. A spec authored alongside
     the code it checks is a regression lock, not a correctness proof; the fresh evaluator
     discloses a scenario that appears authored or edited alongside the implementation.

     **Build instruction (seed into `plan.md`).** When a scenario-backed criterion is present and the
     implementation doesn't exist yet, seed a reusable *build instruction* into `plan.md` so the
     author only had to write the readable scenario: (1) extract the scenario into a derived
     `.feature` — Acceptance stays the source, don't hand-edit the `.feature`; (2) **infer the
     function _signature_ only** from the scenario (`Given` → inputs, `Then` → output fields) — the
     author supplies no signature. Inference stops at the signature: it does **not** extend to
     business-rule *values*; (3) implement it — **default JavaScript** (`app/<name>.js`); (4) build a small
     fixed-pattern runner whose default command is `node dsl_runner.js specs/<name>.feature`; (5) **write the runner command into `## Test Plan` yourself — one line per
     `.feature`** (option B: the agent owns the command because it chose the name/path/language;
     never hardcode it for the author — `t-a2f0`); (6) **never invent rule values the scenarios don't
     pin.** Before implementing, list every behavior the scenarios leave unspecified — exact
     thresholds, rates, boundary/edge values, ranges *between* the given data points, unhandled
     inputs — and surface them to the user as explicit gaps to confirm; a scenario proving "40 is
     rejected" pins only "min > 40", never "min = 50". Ask if the signature **or** any rule value is
     ambiguous — do not fill the gap with a plausible guess (a guessed threshold still makes the
     runner pass, so neither the runner nor the fresh evaluator will catch it — `t-ef19`).
     The board seeds the matching `## Test Plan` *placeholder* in Acceptance on save when a scenario
     is present (`t-321a`, never a hardcoded command); `sprint start` writes this build instruction
     into `plan.md`. **Language default is
     JavaScript** — the runner-command examples in the scenario-backed rules above (shown as
     `python dsl_runner.py …`) and in `eval.md`/`complete.md` (shown as `node dsl_runner.js …`)
     are language-agnostic illustrations of *a runner command*, not a language
     mandate; use Python (`discount.py` + `python dsl_runner.py`) only when the user asks for it.
   - `plan.md` — write `Tier: <tier>` in `## Sign-off` with the plan (t-fdab: `walk.PlanTier` reads it before approval, so the board's Sprint progress card knows whether the spec check comes next; step 11 adds the Risk); files to inspect, files to create/modify, step-by-step build plan under `## Approach`. For `type: bug` tickets, structure the plan around the five incident stages (Surface/Trace/Isolate/Resolve/Harden). Write `## Approach` lean (short bullets, `file:line` references, nothing restated from the ticket; plus `standards/efficiency.md`'s Token Efficiency section if the project registered efficiency) from this first draft, not just when trimming the whole doc for its ~500-word budget at close — it's re-read on every compaction/context reset, so lean prose pays off for the rest of the ticket's lifetime.
   - **Visual reference artifacts.** Visual reference (pasted image, or a file path
     from the user — including an absolute host path like `C:\...\Mockup-1.jpg`) as
     sprint direction:

     **Prefer a code/HTML mockup over a screenshot or prose description when the user
     can provide one** — a working `.html`/component mockup (or a code file to port) is a
     higher-fidelity design input than an image, since the agent reads the actual markup
     rather than an approximation. Copy it to `.tickets/<id>/visuals/<name>.html` and link
     it in `plan.md` (`[mockup](visuals/<name>.html)`); it is a reference file, not an
     image, so `_gate_visual_embed` (image embeds only) does not apply. When the reference
     is an image/screenshot instead, use the embed flow:
     1. **Copy the actual file** to `.tickets/<id>/visuals/<name>.<ext>` — name alone
        isn't enough; the board only serves images from inside the ticket's own
        folder, so a file left at its original location is unreachable.
     2. **Insert a real markdown image embed** — `![alt](visuals/<name>.<ext>)`,
        relative to the ticket's own folder, not the full API path — in
        `plan.md`/`acceptance.md`. A bare or backticked filename mention (e.g.
        `` `Mockup-1.jpg` `` or `` `visuals/<name>.<ext>` `` in prose) is not an
        embed and renders as plain text.
     3. **Multiple candidates** (e.g. two UI options): name each distinctly
        (`visuals/option-a.png`, `visuals/option-b.png`), embed all candidates in
        `plan.md` alongside the choice under `## Decisions`, embed only the chosen
        one in `acceptance.md` — keep discarded candidates in `visuals/` for
        traceability, don't delete. Before writing each candidate's label and
        description, `Read` that specific copied file again and describe what's
        actually seen — live-reproduced failure: two visuals got swapped relative
        to their labels, tracked by copy/filename order instead of re-checking the
        file itself, so "Candidate A" described the wrong image. No mechanical gate
        catches this (`_gate_visual_embed` only checks a real embed exists and the
        file is present, not that content matches label) — fix is re-verifying at
        write time.

     `sprint complete`'s `_gate_visual_embed` enforces both steps mechanically — it
     blocks close if any image-extension filename mentioned in `plan.md`/`acceptance.md`
     never resolves to a real embed in that same file, or if a real embed's target file
     was never actually copied to `visuals/`.

     In a sprint that deletes or only mentions a picture, write its name without the extension in `plan.md`/`acceptance.md`: a named `x.png` demands a real embed and blocks close (hit twice in a day: `t-fc00`, `t-1d53`).

     This block is about the design **input** the agent builds from. Verifying the
     **rendered output** (that the built UI matches) is a separate concern — keep the
     visual acceptance criteria + rendered-output screenshot checks
     (`shared-gate-protocol.md`) unchanged; a screenshot is the right artifact there.
   - `research.md` — objective compression of truth, brief for normal-tier, full orient protocol for high-risk/brownfield (see Research below). Constraints/discoveries may carry the optional 🔴/🟡/🟢 priority glyph defined in `tools/handoff.md` (`## Priority and dates`) — 🔴 load-bearing, 🟢 info-only — and spell any referenced future date absolutely.
   - If these already exist with real content (not just the skeleton): read them and proceed without recreating.
   - **A template-only Description is not "unspecified."** A new ticket starts from the intent skeleton (`## Problem`, `## Outcome`, `## Constraints`, `## Open questions`; a bug also `## Expected` / `## Actual`), each heading followed only by an HTML-comment hint — headings with nothing but their hints are not a real description (t-b0c9; older board tickets carry `## Description` with a prompt line such as `What should be built?`, read the same way). When `acceptance.md` (criteria/scenario) or `plan.md` already specify the work, treat **that** as the build contract and proceed; do not stall or ask the user for direction solely because the Description is empty or still the seeded template.
   - Read `standards/ticket-layout.md` (field contract, doc lifecycle, board rendering rules) only when a field, doc type, or rendering rule is unclear.
   - Record the tier and one-line reason in `plan.md`.
   - **Job-type planning step (JTBD).** Job type is *orthogonal to risk tier* — it adds a
     planning step, it never changes which gates run. Before drafting `## Approach`, route by job:
     - `type: bug` → run **root-why** (read `skills/sprint/reference/root-why.md`): the 5-Whys
       root cause, and convert the reported bug into an independently-stated corrected invariant
       + ≥1 hand-computed worked example before any code. This complements the five-incident-stage
       plan structure noted in the `plan.md` bullet above.
     - **refactor job** (restructuring without behavior change) → run the **mikado** skill to
       produce a reversible dependency graph before touching code; log the graph in `plan.md`.
       (Refactor is recognized as a job shape here, not a ticket `type`.)
     - any other type → no extra planning step.
   - A sprint that edits a gate file (`tools/sprint`, `tools/evidence.sh`, a gate prompt) commits the edit before it runs the suite or `sprint complete`: with the edit uncommitted on top of the release commit the integrity check refuses ("differs from the release it came from"); committed, the checkout reads `not-from-release`, a notice, and the close goes on, so no release is needed first (t-e151, t-29ee; class: gate-file-edit-blocks-close; id: P-059).

5. **Context.** Read in order:
   - For `type: bug` tickets: grep the repo's bug-pattern log, if present, for similar symptoms before diagnosing. Known patterns reduce time-to-root-cause and avoid repeating past fixes.
   - `DECISIONS.md` at repo root — create with empty log table if absent. Do not read it whole
     (canon's is 700 KB): `sprint start` prints the rows that name the files and tickets the
     ticket names, and `sprint decisions related <path or t-id>` lists more (t-79bf). Read those
     rows and identify any that constrain or conflict with this sprint's
     request. The lookup matches text, so also grep the file for a component the ticket governs
     but does not name. A conflict is not a passive note — it must be surfaced in the brief and
     resolved by the user before any implementation proceeds. `DECISIONS-archive.md` (if
     present) holds entries already superseded — historical reference, not part of this scan.
     Within a still-live entry, ignore any fragment tagged `superseded-by: <YYYY-MM-DD>` in its
     Reason cell — that fragment was retired by a later decision (the entry itself stays because
     its other topics are live), so do not surface it as a live constraint or resurrect it.
   - `HANDOFF.md` — the Start context prints its Current Focus and In Progress; open the file only when that part says `cut` or `(unavailable)`, or you need its Discoveries; if absent, create it from the template in `tools/handoff.md` (read that only then, or when you will write to `HANDOFF.md` — resolved like step 1's `tools/ticket.md`: plain relative path in canon itself, or via `command -v sprint`'s directory in a consumer project, or `where sprint` on Windows if `command -v` returns nothing)
   - `LEARNINGS.md` at repo root, if present — pending/promoted findings from past sprints (see `skills/learnings-sweep/SKILL.md`). Absent is a valid result: no sprint has produced a keeper yet.
   - Active sprint files
   - Closed tickets in `.tickets/` that touched files this sprint will modify — note any whose behavior must still hold

6. **Normal path.** For normal-tier work:
   - Inspect the files and callers needed for the requested change. For a large file you need to
     *understand* rather than edit, use `skills/bulk-read/SKILL.md` instead of reading it directly
     — a size-gated, citation-only subagent dispatch that keeps raw content out of your own context.
   - Write a brief `research.md` — a few bullets of findings and constraints — before drafting `## Approach`. Keep it short; this is not the full orient protocol (see step 7 for why this file matters even when planning stays in the same session). Bullets may carry the optional priority glyph from `tools/handoff.md` (`## Priority and dates`) so the load-bearing constraints stand out.
   - Fill in `## Approach` in `plan.md` and `## Test Plan` in `acceptance.md` (not `plan.md` — `plan.md`'s skeleton has no Test Plan heading, and every grading step reads/grades it from `acceptance.md`). Both headings already exist from step 1's skeleton — this is filling them in, not creating them.
   - **Perspective check.** Before drafting the brief, ask one challenge question from each lens: (a) *user* — will the behavior change match what they expect? (b) *security* — does this touch auth, input validation, or trust boundaries? (c) *architect* — does this add surface that canon's minimalism principle would resist? Surface any concern in the brief. **This check is not normal-tier-only: high-risk sprints run the same three-lens perspective check during orient (step 7), before presenting the research summary. It is complementary to grill (step 8), not subsumed by it — grill resolves implementation gray areas within the approved scope, while the perspective check challenges the change itself from the user/security/architect lenses.**
   - Produce the sprint brief from Step 10.
   - Skip Steps 7-9 unless new findings promote the work to high-risk.

7. **Research high-risk work.** Read `skills/sprint/reference/orient.md` and follow the orient protocol. Writes findings to `.tickets/<id>/research.md`. Also run step 6's **Perspective check** (the user/security/architect lenses) here, and fold any concern into the summary you present. After research is complete, pause and present a brief summary — what was found, key constraints, open unknowns — and ask the user to review before proceeding to Plan. (Normal-tier writes the same file, just brief — per step 6 — instead of running the full orient protocol. Either way, a planning step reads curated findings from `research.md`, not the raw exploration transcript.)

8. **Grill high-risk work.** Surface implementation gray areas — decisions that could reasonably go several ways and would materially change what gets built.

   - Analyze the request and identify up to 5 gray areas (API shape, data model, UI behavior, error handling approach, integration pattern, scope boundary, etc.)
   - If no genuine gray areas exist: skip silently.
   - **If gray areas exist:** present them numbered. For each: state the decision to be made and the tradeoffs. Wait for the user to resolve all of them before proceeding.
   - Grill clarifies implementation inside the approved scope; it does not add scope.
   - Log each resolved gray area under `## Grill` in `plan.md`.

   **Pre-mortem.** Once the approach is chosen (gray areas resolved or none found),
   run a pre-mortem on the chosen path:

   > "List what would have to be true for this approach to go badly, ranked by likelihood."

   This is not a re-evaluation of the choice — it's failure-path construction on
   the approved direction. Present findings concisely. If any finding would
   materially change the approach, surface it to the user before proceeding.
   Log the pre-mortem under `## Pre-mortem` in `plan.md`.

9. **Impact analysis for high-risk work.** Read `skills/sprint/reference/impact-analysis.md` and run the full impact analysis process. Writes `## Impact Assessment` to `plan.md` and required mitigation tests to `acceptance.md ## Test Plan`. Resolve any human checkpoint before implementation.

10. **Sprint brief.** First the **spec check** (t-9b13): once `acceptance.md` and `plan.md` are written, dispatch the
   spec checker (`sprint approve` refuses until its verdict is written, t-2bfe), unless `sprint pipeline resolve --full --project <root>` says `spec-check` is off or one of the ticket's options is in
   its `skip_on` column (the ticket's options: `light`, `manual`, `normal`). `sprint gate-prompt` refuses when the spec check is off for this ticket (go on to the brief; `--anyway` runs it, only when the person asks, t-3476). A verdict from this sprint makes it refuse a second run; a deliberate re-run (a plan that changed shape) deletes the old `spec-review.md` and passes `--again`, so a failed re-run leaves no stale verdict. Then
   `sprint gate-prompt <id> speccheck` (it records the pre itself when none is open, t-bb74: the card shows the spec check running;
   it runs once a sprint, t-2756: GAPS are folded into the brief, never re-run for, and `--again` is only for a plan that changed shape); the `Agent` tool with
   `subagent_type: "canon-spec-checker"` (fallback `general-purpose`), given `sprint gate-prompt <id> speccheck`'s output verbatim
   (t-63c6: it names spec-check.md, the `Model:` line and the absolute report path, or under Copilot the write-no-file rule; add
   nothing of your own); under Copilot `sprint relay-report <id> speccheck` then saves the review and logs the gate's finish (t-e371); then `sprint gate-done <id> speccheck` (it reads the usage from the gate's transcript)
   (gate-snapshot post, then subagent-log; a post difference exits 1: stop and show the person what it names, as for a close gate). Model: the one `sprint gate-prompt` names on stderr (`sprint gate-model`, t-c723): a ticket's `Gate model:`, else Admin > Model tiers' Spec check default for the agent; none means omit it (the agent file's floor). Its findings never block and you never apply them yourself: put them in the brief, and the person decides. A failed or
   refused dispatch is said in the brief, not retried in a loop. Then produce:
   - What this sprint accomplishes (one sentence)
   - Tier: trivial skipped / normal / high-risk, with the reason
   - **DECISIONS.md conflicts or constraints:** list every applicable entry verbatim. If
     any entry conflicts with the requested approach, call it out explicitly here — do not
     proceed past this point without the user acknowledging the conflict and deciding how
     to resolve it. If none apply, state "no applicable decisions found."
   - Files expected to be created or modified
   - Impact summary: overall rating + any HIGH dimensions with their required actions called out, or "normal tier — no high-risk triggers found"
   - Human checkpoint: required/not required; if required, the decision and approved autonomy
   - Acceptance criteria (verbatim from acceptance.md)
   - Test plan (verbatim from acceptance.md ## Test Plan)
   - **Spec check:** its verdict (READY or GAPS) and each finding with its suggested fix, or why it did not run (off, failed)
   - **Open questions:** each item under the ticket's `## Open questions`, with its answer (a `plan.md ## Decisions` entry) or "carried forward: <question>" when it stays open past planning — none may silently disappear between ticket and plan (t-b0c9; no gate checks this, the questions are prose)
   - Other open questions or blockers still unresolved

11. **Wait for explicit approval.** Do not write code until confirmed. On approval, update `plan.md` — complete the risk summary line in `## Sign-off` (the Tier written with the plan, step 4, then `| Risk: <blast radius / key risks, one line>` — use tier classification for normal, impact analysis findings for high-risk), run `sprint approve <id>` (ticks the `- [ ] Plan approved` box and pins `## Approach`), and add any grill resolutions. `sprint approve` prints the pinned `## Approach` and `acceptance.md`'s `## Criteria` back: read that echo against the brief you showed, and put anything the brief promised that is missing into the file, then run `sprint approve <id>` again before building (t-1386: a guard approved only in chat was never built or graded). `sprint approve` names the Build model: in a Cockpit session it says the session switches when this turn ends, so end the turn there and the Cockpit types `/model <build>` and a line that continues the build (t-3425); when the Build model is the Plan model (t-d48e) it says `keep building, do not end your turn` instead: build at once, nothing is typed; elsewhere it gives the `/model` line to type. A per-ticket `| Plan model: <value>`, `| Build model: <value>` or `| Close model: <value>` on the Sign-off line overrides Admin's pick for that stage (Close: the session's model once `sprint pre-gate-check` records `close.started`, t-3e06); `Gate model:` sets only the close gates. This is the durable approval record; `sprint complete` gates on it. (`plan.md`'s skeleton was seeded in step 1 and filled in during step 4 — this step finalizes it, it does not create it.) If a normal/high-risk sprint turns out mid-flight to be genuinely trivial (grill or impact analysis reveals a one-liner with no coordinated multi-file intent, and the change is not one of `SKILL.md`'s four categorical not-trivial triggers — new file, test/build-infrastructure wiring, hook/pipeline/post-commit script change, or coordinated multi-file intent), the `## Sign-off` line can instead read `Tier: trivial | Risk: <reason>` — see `skills/sprint/reference/complete.md`'s reviewer/evaluator gates for what that downgrade skips.

    **Optional gate-model override.** If the user asks (now, or any time before `sprint
    complete` runs) to run the close-gate reviewer/evaluator on a specific model — e.g.
    "run review/eval on haiku" — append `| Gate model: <value>` to the same Sign-off line
    (`<value>` is case-insensitive: a model id such as `haiku`/`opus`, or the literal
    `session` to force full session-model review — there is no separate `auto` value;
    omitting the field entirely already means automatic). Write it immediately when asked,
    not deferred, so a later compaction doesn't lose it. A user can also add this segment
    by hand-editing `plan.md` directly, without asking — the skeleton seeded in step 1
    already carries a commented hint showing the exact syntax and valid values. See
    `complete.md`'s "Model tier for gates" for how this value is applied at close.

    Re-read `plan.md` after compaction or context reset.

    **During implementation, `plan.md` and `acceptance.md` are the source of truth.** If chat history or new discoveries conflict with the approved plan, stop and surface the conflict before changing scope. The agent resolves ambiguity inside the approved scope; scope changes require user confirmation.

    **If `acceptance.md ## Criteria` is edited or gains an item mid-sprint, sync `acceptance.md ## Test Plan` in the same pass** — add coverage for the new/changed behavior, and fix any existing Test Plan line whose coverage no longer matches. Do this before reporting the update as done, not only when asked. If the change also affects the implementation approach, update `plan.md ## Approach` too.
