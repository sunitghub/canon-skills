## Skill Eval: sprint

Run 2026-12-18, model sonnet, executors given only skills/sprint/SKILL.md (simulation-graded; graded inline, hedged answers count as partial).

### Summary
23/43 expectations pass. Existing 7 cases: 18/22. New 6 close/gate cases: 5/21.

| Case | Pass |
|---|---|
| normal-tier-plan-then-approval | 3/3 |
| trivial-skip-sprint | 3/3 |
| high-risk-pipeline | 3/3 |
| research-lists-every-reader | 1/4 |
| bugfix-tier-eligible-at-close | 3/3 |
| bugfix-tier-ineligible-new-file | 2/3 |
| consumer-project-skills-path | 3/3 |
| close-confirm-before-wrapup | 1/3 |
| evaluator-binding-reviewer-advisory | 3/4 |
| evaluator-retry-budget-exhausted | 0/3 |
| stale-eval-after-late-fix | 0/3 |
| gate-agent-is-read-only | 0/4 |
| gate-dispatch-uses-gate-prompt | 1/4 |

### Issues
- The 5 new cases scoring 0-1 test rules that live in complete.md, eval.md and agents/*.md. SKILL.md only points at them and the executor may read nothing else, so each executor answered "would not know" (retry budget, graded-head, eval_override, subagent_type names, gate-prompt, eval-report-2.md). This is the executor design, not proof the rules are missing: the close docs are unmeasured by this harness as built.
- research-lists-every-reader (pre-existing): executors say the search is not done but do not name non-import readers (other-language tests, HTTP fetch) or classify hits.
