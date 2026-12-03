---
name: security-review
description: Identify high-confidence exploitable vulnerabilities in code
category: dev
tags: [security, vulnerabilities, code-review]
hidden: true
allowed-tools: Bash(git diff:*), Bash(git status:*), Bash(git log:*), Bash(git show:*), Bash(git merge-base:*), Bash(git rev-list:*), Read, Glob, Grep, LS
---

# Security Review

## Contents
- Scope
- Confidence Threshold
- Do Not Flag
- Optional Scanner Evidence
- Process
- Vulnerability Categories
- Action Endpoint Patterns
- Language-Specific Patterns
- Severity Classification
- Report Format
- Needs Verification
- Out of Scope

> **`allowed-tools` note:** the `allowed-tools:` frontmatter above is advisory when this gate runs inline in the main session (it does not bind there) and, per `DECISIONS.md` `t-ce74`, is very likely equally inert everywhere else — it only activates on a genuine `Skill`-tool invocation, and this gate is never invoked that way. Under headless-CI (`tools/sprint-headless`), the real enforced restriction is a **separate, hardcoded** `--allowedTools` list on the whole `claude -p` dispatch (`tools/sprint-headless`'s own script, not this file's frontmatter) — coincidentally similar in shape (no general Bash), but a different mechanism; there, git is granted only through the install's read-only `tools/git-read` (t-5ff5). The two fresh-subagent gates (`review.md`/`eval.md`) carry no such frontmatter and rely on `subagent_type: "Plan"` instead.

## Scope

If an explicit `Base ref` was passed (headless CI dispatch grading an existing PR/diff), run `git diff --name-only <base-ref> HEAD`. Otherwise (normal interactive close), run `git diff --name-only $(sprint base-ref) HEAD` — the same base ref every other close gate uses by default. (Same base-ref branching as `shared-gate-protocol.md` — mirror, keep in sync; locked against it by `tests/doc-mirror-parity.sh` Checks A/D.) Analyze only the resulting changed files — do not scan the full codebase.

If that fails — `sprint base-ref` finds no base (no remote default branch, detached HEAD) **or** the directory is not a git repository at all — fall back in two tiers, same as `shared-gate-protocol.md` (mirror — keep in sync):
- If `HEAD` resolves (the repo has ≥1 commit): diff against the repo's first commit instead — `git diff --name-only $(git rev-list --max-parents=0 HEAD) HEAD`, plus untracked files (`git status --porcelain`) — and scan those real changed files.
- If `HEAD` does not resolve (zero commits) or git itself is unavailable: log a warning noting no git baseline is available and scan every file currently in the working tree (excluding `node_modules`, `.git`, `dist`, `build`, `__pycache__`, `.next`) rather than falling back to `.tickets/<id>/plan.md ## Files` — this gate needs actual source to scan for vulnerabilities, not a file-name list.

## Confidence Threshold

Report only HIGH or MEDIUM confidence:

| Level | Criteria | Action |
|---|---|---|
| HIGH | Vulnerable pattern + attacker-controlled input confirmed | Report with severity |
| MEDIUM | Vulnerable pattern, input source unclear | Note as "Needs verification" |
| LOW | Theoretical or best-practice only | Skip |

## Do Not Flag

Test files (credentials in them are still flagged; only an obvious dummy value such as `test`, `xxx`, an `EXAMPLE` key or an all-zero key passes), dead/commented code, constants, server-controlled config, code paths requiring prior auth, Django settings, env vars, framework constants.

Additionally exclude:
- Denial of Service, rate limiting, or resource exhaustion issues
- Environment variables and CLI flags — treat as trusted; attackers generally cannot modify them
- Regex injection or regex DoS
- React/Angular XSS — these frameworks are safe by default; only flag if using `dangerouslySetInnerHTML`, `bypassSecurityTrustHtml`, or equivalent unsafe methods
- Command injection in shell scripts — only flag with a concrete, specific attack path for untrusted input
- Log spoofing or logging un-sanitized user input to logs
- Missing audit logs
- Lack of hardening measures — flag concrete vulnerabilities only, not absent best practices (exception: a guard the diff removes or loosens, see `## Process`)
- Vulnerabilities only in `*.ipynb` notebooks unless there is a concrete attack path for untrusted input

**Runtime posture is out of this gate's scope (by design).** This is a *static, diff-scoped* code
review — it never runs the system. Ongoing/runtime security that isn't visible in a code diff is
deliberately not this gate's job: credential-compromise **blast radius** and anomaly/behavioral
**detection** (one stolen credential driving thousands of actions), **rate-limiting / DoS**, and
**continuous enforcement / posture drift** ("enforcement lives in ongoing management, not at
sign-in") all belong to the operational side — see `docs/production-incident-playbook.md`. For
AI/LLM systems, `skills/ai-audit/SKILL.md`'s `agency-scope` / `resource-control` / `observability`
surfaces cover the AI-app analogues (still static). Flag only code-visible sinks here.

## Credentials and New Dependencies

Look in the diff for a hard-coded credential (a key, a token, a password in a string, a URL with `user:password@`, a `Bearer` value in a saved command) and for a saved approval or settings file that holds one (`.claude/settings.local.json`). The mechanical scan (`tools/secret-scan.sh`, run by the pre-commit and pre-push hooks) catches known shapes; a secret of another shape is yours to find. Credentials in test files count too; only an obvious dummy value passes. Name every new dependency the diff adds (a manifest or lockfile line) and say why existing tools were not enough (`standards/efficiency.md`: no new dependencies for problems existing tools solve); a name you cannot place is a lead, not a finding, until you have checked it exists.

## Optional Scanner Evidence

If the repo already provides a scanner or rule set, run it when it is relevant to
the changed files. Scanner hits are leads, not findings; trace exploitability
before reporting. If no scanner is available, note `optional scanner unavailable`
and continue with manual review. Scanner absence is not a skipped security gate.

Under headless-CI (`tools/sprint-headless`), this step is unreachable: the dispatch's real
enforced allowlist (see the `allowed-tools` note above) grants no general Bash, so no scanner
can actually be invoked there regardless of what this file's own frontmatter says. Treat the
scanner step as interactive-only.

## Process

1. Use available scanner output as leads when relevant; otherwise proceed manually.
2. Trace data flow end-to-end before flagging.
3. Confirm attacker-controlled input reaches the vulnerable pattern, and name the attacker: the lower-trust principal, its starting capability, and the boundary it crosses.
4. Check for validation, sanitization, or framework mitigations.
5. Refute before reporting: try to disprove each candidate from the source (a guard upstream, a test, a caller that never passes attacker input). A refuted candidate goes under `## Out of Scope` with the reason.
6. Search for variants: for each surviving finding, look for the same root cause in sibling paths (other handlers, routes, scripts, workflows), and compare sibling controls for equivalence, not just presence. Reading outside the diff is allowed for this; report only what the diff introduces or touches.
7. Check removed lines too: a deleted or loosened guard (validation, auth check, permission scope, hook) is a finding when the diff lets an input the guard used to stop reach the guarded action, rated by `## Severity Classification`; so is a new endpoint or route whose auth is weaker than its siblings'. Otherwise it is a hardening note.
8. Report only with exploitability evidence.

## Vulnerability Categories

Injection, XSS, authorization bypass, weak crypto, unsafe deserialization, SSRF, CSRF, file security, broken auth, business logic flaws, API security, misconfiguration, error leaks, sensitive logs, agent/MCP security (permission scope, tool over-provisioning, MCP server config exposure; prompt injection stays in scope (t-eb14): text from outside the repo (issue bodies, imported results, fetched pages) that reaches an agent as instructions instead of tagged data is a finding, Low when no tool, permission or secret is reachable and higher when injected text reaches one that causes real impact; a guardrail prompt is not a security boundary; tool or MCP metadata guides the model but grants no capability — only the enforced allowlist or permission mode does; an approval must bind to the exact action approved, so attacker content cannot run a different action under it; code that writes outside text into a file later loaded as instructions (CLAUDE.md, AGENTS.md, LEARNINGS.md, HANDOFF.md, skill files, memory files) is persistent prompt injection; an agent holding untrusted input plus a secret plus an outbound channel (URL fetch, PR comment, MCP call) is rated at the impact of that combination, including a chain of individually safe calls), CI and supply chain (CI config is authorization code: `pull_request_target` or `workflow_run` running PR code, untrusted PR, issue or comment text reaching a `run:` step via `${{ }}` or reaching an agent that holds a secret or write access; a missing or wide `permissions:` block or an action not pinned to a commit SHA is a finding only when the diff adds it to a job that runs untrusted code or holds a secret or write token, otherwise it is a hardening note; a known-vulnerable or unpinned dependency is a finding only with a reachable path from attacker influence to a build or runtime that consumes it), secrets (hardcoded credentials, API keys, tokens), third-party data egress (a diff that adds an analytics/tracking pixel, a third-party script/tag/SDK inclusion, or code that sends PII, credentials, or session tokens to a third-party endpoint — flag when it can carry sensitive data out of an **authenticated/legitimate** flow, since access control at sign-in does not prevent it; the pattern must be diff-visible and the sensitive-data path concrete, per the HIGH/MEDIUM bar).

## Action Endpoint Patterns

Check every destructive or irreversible action: send, delete, bulk-update, job trigger, cache flush.

**1. UI-only access control** — server handlers must enforce authorization independently of UI state.

**2. Duplicate action triggers** — find every binding to the same endpoint; each path must enforce the same controls.

Detection by framework:
- **HTML forms**: grep for `action="/same-path"` or `method="post"` on multiple forms in the same template
- **ASP.NET Razor Pages**: grep `.cshtml` for `asp-page-handler="X"` and `action="?handler=X"`
- **Django**: grep templates for `action="{% url 'view-name' %}"` across all included templates
- **React/fetch**: grep for all `fetch`/`axios` calls to the same URL — a hook called from two components
- **Express**: grep route registrations for duplicate `router.post('/path', ...)`

## Language-Specific Patterns

- **Python** — Django, Flask, FastAPI: SQL via raw queries, template injection, unsafe deserialization formats, open redirects
- **JavaScript** — Express, React, Vue: prototype pollution, `eval`, dangerously set innerHTML, JWT misuse
- **Go** — `exec.Command` with user input, unsafe pointer use, goroutine races
- **Rust** — `unsafe` blocks, FFI boundaries, panics in production paths
- **Java** — Spring: deserialization, XXE, reflected input in responses
- **ASP.NET Razor Pages** — apply endpoint checks; flag mutating `OnGet` handlers

## Severity Classification

- **Critical** — direct exploit, severe impact, no auth required
- **High** — exploitable with some conditions, significant impact
- **Medium** — requires specific conditions, moderate impact
- **Low** — exploitable, minimal direct impact

Severity cannot exceed the impact the evidence demonstrates; a worst case you did not trace does not raise it. If another control already blocks the attack, the missing extra layer is a hardening note under `## Out of Scope`, not a finding.

## Report Format

```
## Findings

### [SEVERITY] Title
- **Location**: `file:line — \`quoted vulnerable snippet\`` — the exact line(s) containing the pattern; never show a secret's value, redact it to a prefix (`AKIA****`)
- **Pattern**: what the vulnerable code does
- **Attacker**: the lower-trust principal, its starting capability, and the boundary it crosses
- **Evidence**: why attacker input reaches it
- **Impact**: what an attacker can do
- **Fix**: concrete remediation; for a committed secret, rotate it (committed = compromised), not only delete it

## Needs Verification
Issues where input source is unclear.

## Out of Scope
Patterns reviewed and ruled out, refuted candidates with the reason, and hardening notes (briefly).
```
