package board

import (
	"path/filepath"

	"canon/internal/walk"
)

// t-fdab: what the Sprint progress card and the desktop sidebar need to tell "the spec check is next" from "waiting on you: approve
// the plan". plan_tier is the plan's Sign-off Tier (walk.PlanTier, the line sprint approve reads); spec_check (on|off) is walk.Active
// for the resolved spec-check node, the rule sprint approve applies, so the card cannot disagree with the CLI. spec_check is set only
// for an in-progress ticket whose plan has no approval stamp yet: the pipeline is read at most once per call, and only then.
func annotatePlan(root string, tickets []ticket) {
	td := ticketsDirForRoot(root)
	var spec *walk.Node
	resolved := false
	for _, t := range tickets {
		id, _ := t["id"].(string)
		if t["status"] != "in_progress" || !ticketIDRe.MatchString(id) {
			continue
		}
		dir := filepath.Join(td, id)
		tier := walk.PlanTier(dir)
		if tier != "" {
			t["plan_tier"] = tier
		}
		if approved, _, ok := tsPlan(filepath.Join(dir, "plan.md")); ok && approved != "" {
			continue
		}
		if !resolved {
			resolved, spec = true, specCheckNode(root)
		}
		if spec == nil {
			continue
		}
		wt, err := walk.ReadTicket(dir)
		if err != nil {
			continue // a ticket.md the walk refuses: no answer, never a guess
		}
		wt.Tier = tier
		if on, err := walk.Active(*spec, wt); err == nil {
			t["spec_check"] = map[bool]string{true: "on", false: "off"}[on]
		}
	}
}

// specCheckNode is the project's resolved spec-check node in the walk's terms (the reader's raw on/all/off, `-` for none), nil when
// the pipeline cannot be read or has no spec-check node.
func specCheckNode(root string) *walk.Node {
	var nodes []pipelineNode
	var err error
	if root == "" {
		nodes, err = pipelineDefault()
	} else {
		nodes, err = pipelineResolve(root)
	}
	if err != nil {
		return nil
	}
	dash := func(s string) string {
		if s == "" {
			return "-"
		}
		return s
	}
	for _, n := range nodes {
		if n.ID == "spec-check" {
			return &walk.Node{ID: n.ID, On: n.onRaw, SkipOn: dash(n.SkipOn), Only: dash(n.Only)}
		}
	}
	return nil
}
