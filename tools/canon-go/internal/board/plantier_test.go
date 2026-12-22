package board

import (
	"encoding/json"
	"path/filepath"
	"testing"
)

// TestTicketsServePlanTierAndSpecCheck protects GET /api/tickets and /api/v1/tickets' plan_tier and spec_check (t-fdab), which the
// Sprint progress card and the desktop sidebar read to tell "the spec check is next" from "waiting on you: approve the plan".
// spec_check is walk.Active on canon's real default pipeline (spec-check: skip_on normal), the rule sprint approve applies: high-risk
// and a missing Tier run it, normal skips it; an approved plan gets no spec_check; a ticket not in progress gets neither field.
func TestTicketsServePlanTierAndSpecCheck(t *testing.T) {
	root := setupTestProject(t)
	t.Setenv("PIPELINE_BIN", filepath.Join(canonRoot(t), "tools", "pipeline.sh")) // the repo's own reader: a bare name would be looked up on PATH
	tk := func(id, status string) {
		writeFile(t, filepath.Join(root, ".tickets", id, "ticket.md"), "---\nid: "+id+"\nstatus: "+status+"\ntype: task\npriority: 1\ncreated: 2026-11-01T00:00:00Z\n---\n# "+id+"\n")
	}
	plan := func(id, signoff string) {
		writeFile(t, filepath.Join(root, ".tickets", id, "plan.md"), "# Plan\n\n## Sign-off\n"+signoff+"\n- [ ] Plan approved\n\n## Approach\nx\n")
	}
	tk("t-hr01", "in_progress")
	plan("t-hr01", "Tier: high-risk | Risk: x")
	tk("t-nm02", "in_progress")
	plan("t-nm02", "Tier: normal | Risk: x")
	tk("t-nt03", "in_progress")
	plan("t-nt03", "<!-- no tier yet -->")
	tk("t-ap04", "in_progress")
	writeFile(t, filepath.Join(root, ".tickets", "t-ap04", "plan.md"), "# Plan\n\n## Sign-off\nTier: high-risk | Risk: x\n\n- [x] Plan approved\nApproved: sha256:abc 2026-12-01T00:00:00Z\n\n## Approach\nx\n")
	tk("t-op05", "open")
	plan("t-op05", "Tier: high-risk | Risk: x")
	want := map[string][2]any{ // id -> {plan_tier, spec_check}; nil = absent
		"t-hr01": {"high-risk", "on"}, "t-nm02": {"normal", "off"}, "t-nt03": {nil, "on"}, "t-ap04": {"high-risk", nil}, "t-op05": {nil, nil},
	}
	check := func(route string, list []any) {
		seen := 0
		for _, raw := range list {
			m := raw.(map[string]any)
			w, ok := want[m["id"].(string)]
			if !ok {
				continue
			}
			seen++
			if got := m["plan_tier"]; got != w[0] {
				t.Errorf("%s %s: plan_tier = %v, want %v", route, m["id"], got, w[0])
			}
			if got := m["spec_check"]; got != w[1] {
				t.Errorf("%s %s: spec_check = %v, want %v", route, m["id"], got, w[1])
			}
		}
		if seen != len(want) {
			t.Errorf("%s: saw %d of %d tickets", route, seen, len(want))
		}
	}
	check("/api/v1/tickets", v1Body(t, v1Get(t, "GET", "/api/v1/tickets", ""))["tickets"].([]any))
	w := v1Get(t, "GET", "/api/tickets", "")
	var list []any
	if err := json.Unmarshal(w.Body.Bytes(), &list); err != nil {
		t.Fatalf("/api/tickets: not a JSON list (%d): %.200s", w.Code, w.Body.String())
	}
	check("/api/tickets", list)
}
