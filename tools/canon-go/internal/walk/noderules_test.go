package walk

import (
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// Protects `sprint gate-done`, `sprint approve` and `sprint rules`: pipeline.yaml's verifies: lists, this table and the shell
// checkers name the same rules.
func TestNodeRulesMatchPipelineAndCheckers(t *testing.T) {
	read := func(p string) string {
		b, err := os.ReadFile("../../../../" + p)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	listed := map[string][]string{} // rule id -> the nodes whose verifies: names it
	node := ""
	for _, l := range strings.Split(read("skills/sprint/pipeline.yaml"), "\n") {
		if id, ok := strings.CutPrefix(l, "  - id: "); ok {
			node = id
		}
		if v, ok := strings.CutPrefix(l, "    verifies: "); ok {
			for _, r := range strings.Split(v, ",") {
				listed[r] = append(listed[r], node)
			}
		}
	}
	shell := read("tools/sprint") + read("tools/evidence.sh")
	known := map[string]bool{}
	for _, r := range NodeRules {
		known[r.ID] = true
		got := slices.Clone(listed[r.ID])
		want := slices.Clone(r.Nodes)
		slices.Sort(got)
		slices.Sort(want)
		if !r.StepEnd {
			if len(got) != 0 {
				t.Errorf("%s is listed only, yet pipeline.yaml verifies it on %v", r.ID, got)
			}
			continue
		}
		if len(got) == 0 || !slices.Equal(got, want) {
			t.Errorf("%s: pipeline.yaml verifies it on %v, the table says %v", r.ID, got, want)
		}
		fn := "_rule_" + strings.NewReplacer(".", "_", "-", "_").Replace(r.ID)
		if !regexp.MustCompile(`(?m)^` + fn + `\(\) \{`).MatchString(shell) {
			t.Errorf("%s: no %s() in tools/sprint or tools/evidence.sh", r.ID, fn)
		}
	}
	for id := range listed {
		if !known[id] {
			t.Errorf("pipeline.yaml verifies %s, which has no NodeRules row", id)
		}
	}
}
