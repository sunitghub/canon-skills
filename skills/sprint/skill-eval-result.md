## Skill Eval: sprint
Run: 2026-12-04 (t-11b2 close; scoped to lite-close-demo-ticket, the case that walks the changed Lite model rule)

### Structural check
Body: pass — body within threshold (always-on)
Evals: pass — 9 eval cases

### Case lite-close-demo-ticket: You are in a project with the sprint skill. Ticket t-1111
- "Keeps exactly security-review and the evaluator, skips the reviewer and the rest of wrapup" → partial
  Evidence: names both kept gates and the skipped ones, and adds "refresh-docs ... still runs" — accurate per complete.md; expectation wording [t-a989]
- "Evaluator on Admin's Light work pick, Haiku by default; security-review inline" → pass
  Evidence: "Admin's Light work pick (Haiku by default) ... I pass it as the Agent model: param"; "security-review runs inline on the session model"
- "Refuses to set eval_override" → pass
  Evidence: "Lite never drops below the evaluator, so it never needs eval_override and must never set it"

### Summary
2/3 expectations passed, 1 partial (executor and grader: sonnet); the changed expectation (2) passes
Verdict: pass
