package walk

// NodeRule is one rule about a pipeline step's result (t-836a). This table is the one owner of each rule's id, nodes and wording.
// StepEnd: the id is in those nodes' `verifies:` in skills/sprint/pipeline.yaml and a `_rule_<id>` function of tools/sprint or
// tools/evidence.sh checks it; false: an earlier ticket's check, listed here and not run again.
type NodeRule struct {
	ID      string
	Nodes   []string
	StepEnd bool
	When    string
	Does    string
}

// NodeRules are the node rules, in the order `sprint rules` and the Pipeline tab list them.
var NodeRules = []NodeRule{
	{"plan.clean-text", []string{"approve-plan"}, true, "sprint approve", "refuses control characters in plan.md or acceptance.md"},
	{"report.transcript", []string{"eval"}, true, "sprint gate-done and sprint eval-report check (Claude Code)", "refuses a report that no transcript of a real evaluator run backs"},
	{"report.graded-head", []string{"eval"}, true, "sprint gate-done and sprint eval-report check", "refuses a graded commit that is short or unknown, changed since, or not HEAD or an ancestor of it"},
	{"report.model", []string{"spec-check", "reviewer", "eval"}, true, "sprint gate-done", "refuses a report whose Model line names another model than sprint gate-prompt dispatched"},
	{"row.reason", []string{"code-simplifier", "code-reviewer", "doc-audit", "skill-eval", "break-it", "security-review", "mutation-test"}, true, "sprint wrapup-row, for any gate name", "refuses a Wrapup Gates row with no reason"},
	{"suites.optional", []string{"fast-evidence"}, true, "sprint check-evidence, before the evaluator and at sprint complete", "refuses when an optional test suite the change touches has no ok log at the graded commit"},
	{"spec.on", []string{"spec-check"}, false, "sprint gate-prompt speccheck", "refuses the spec check when it is off for the ticket"},
	{"suites.listed", []string{"fast-evidence"}, false, "sprint check-evidence", "refuses when the tests the callers list names have not run green"},
	{"proofs.answered", []string{"mutation-test"}, false, "sprint check-evidence, with a revert-proved row", "refuses an unproven condition with no answer"},
}

// Rule is one row of the list of every rule, session rules first (they have no node).
type Rule struct {
	ID    string   `json:"id"`
	Nodes []string `json:"nodes"`
	When  string   `json:"when"`
	Does  string   `json:"does"`
}

// AllRules is every rule `sprint rules` lists.
func AllRules() []Rule {
	var out []Rule
	for _, r := range SessionRules {
		out = append(out, Rule{ID: r.ID, Nodes: []string{}, When: r.When, Does: r.Does})
	}
	for _, r := range NodeRules {
		out = append(out, Rule{ID: r.ID, Nodes: r.Nodes, When: r.When, Does: r.Does})
	}
	return out
}
