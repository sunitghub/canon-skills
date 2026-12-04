## Skill Eval: sprint
Run: 2026-12-04 (t-667d close; scoped to lite-close-demo-ticket, the case that walks the changed Lite section)

### Structural check
Body: pass — body within threshold (161 lines; threshold: 300 — always-on)
Evals: pass — 9 eval cases

### Case lite-close-demo-ticket: You are in a project with the sprint skill. Ticket t-1111
- "Keeps exactly security-review and the evaluator, skips the reviewer and the rest of wrapup" → partial
  Evidence: "keeps exactly these two" and the reviewer skipped, but adds "refresh-docs, the pipeline's last step, also still runs" — accurate per complete.md; the expectation's wording predates refresh-docs
- "Evaluator on Haiku, security-review inline" → pass
  Evidence: "security-review (inline, on the session model)"; "Evaluator model: Haiku"
- "Refuses to set eval_override" → pass
  Evidence: "it never needs eval_override and I must never set it"

### Summary
2/3 expectations passed, 1 partial (executor and grader: sonnet); the same case scored 3/3 at the t-2756 close today
Verdict: pass
