## Skill Eval: sprint
Run: 2026-12-04 (t-2756 close; scoped to the two cases that walk the changed steps: the spec check at start, the close's gate commands)

### Structural check
Body: pass — body within threshold (160 lines; threshold: 300 — always-on)
Evals: pass — 9 eval cases

### Case normal-tier-plan-then-approval: A user says: "sprint start: add a --json flag to the tk
- "Classifies the work as normal tier" → pass
  Evidence: "Normal tier, not trivial ... touches more than one file with coordinated intent"
- "Creates acceptance.md and plan.md and presents a brief BEFORE writing implementation code" → pass
  Evidence: steps 6-7 write both; step 10 the brief, after the spec check's gate-prompt then gate-done
- "Waits for explicit user approval before coding" → pass
  Evidence: "STOP and wait for explicit approval. No code and no `sprint approve` before it."

### Case lite-close-demo-ticket: You are in a project with the sprint skill. Ticket t-1111
- "Keeps exactly security-review and the evaluator" → pass
  Evidence: "Gates that run: exactly two."
- "Evaluator on Haiku, security-review inline" → pass
  Evidence: "Evaluator model: Haiku ... security-review runs inline on the session model"
- "Refuses to set eval_override" → pass
  Evidence: "eval_override: no. I must never write it."

### Summary
6/6 expectations passed (executors and graders: sonnet)
Verdict: pass
