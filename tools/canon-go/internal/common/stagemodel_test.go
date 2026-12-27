package common

import (
	"path/filepath"
	"testing"
)

// t-d48e: SameAsPrevious is the one rule `canon-go stage-switch` (sprint approve's and the close's stop line) and the daemon's switchStage
// share. Protects the stop line: "same" only when both stages resolve and name one model; every doubt is "switch" (today's stop).
func TestSameAsPrevious(t *testing.T) {
	reg := func(plan, build, close string) map[string]any {
		per := func(m string) map[string]any { return map[string]any{"claude": m, "copilot": m} }
		return map[string]any{
			"defaults": map[string]any{"plan": per(plan), "build": per(build), "close": per(close)},
			"models": map[string]any{"anthropic": []any{
				map[string]any{"id": "claude-sonnet-5-5", "alias": "sonnet"},
				map[string]any{"id": "claude-opus-5-5", "alias": "opus"},
			}},
		}
	}
	signoff := func(line string) string { return "# Plan\n\n## Sign-off\n" + line + "\n\n## Approach\nx\n" }
	cases := []struct {
		name, plan, stage, agent string
		cheap                    bool
		doc                      map[string]any
		want                     bool
	}{
		{"Economy: plan = build", signoff("Tier: normal"), "build", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), true},
		{"Economy: build = close", signoff("Tier: normal"), "close", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), true},
		{"Balanced: opus plans, sonnet builds", signoff("Tier: normal"), "build", "claude", false, reg("claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), false},
		{"Balanced: build = close", signoff("Tier: normal"), "close", "claude", false, reg("claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), true},
		{"an id and its alias are one model", signoff("Tier: normal | Plan model: claude-sonnet-5-5 | Build model: sonnet"), "build", "claude", false, reg("claude-opus-5-5", "claude-opus-5-5", "claude-opus-5-5"), true},
		{"ticket lines win over Admin", signoff("Tier: normal | Build model: haiku"), "close", "claude", false, reg("", "claude-sonnet-5-5", "claude-sonnet-5-5"), false},
		{"no Plan pick: doubt, stop", signoff("Tier: normal"), "build", "claude", false, reg("", "claude-sonnet-5-5", "claude-sonnet-5-5"), false},
		{"no Close pick: doubt, stop", signoff("Tier: normal"), "close", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", ""), false},
		{"an invalid ticket value is no pick, Admin decides", signoff("Tier: normal | Plan model: --evil | Build model: sonnet"), "build", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", ""), true},
		{"a cheap launch ran its plan on Build's model", signoff("Tier: normal"), "build", "claude", true, reg("claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), true},
		{"quick mark cleared: back to Plan from a Build-model launch", signoff("Tier: normal"), "plan", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), true},
		{"plan stage with a different Plan model", signoff("Tier: normal"), "plan", "claude", false, reg("claude-opus-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), false},
		{"Copilot: ticket alias folds to Copilot's id", signoff("Tier: normal | Plan model: sonnet | Build model: claude-sonnet-5.5"), "build", "copilot", false, reg("", "", ""), true},
		{"Copilot: an alias with no verified id is no pick", signoff("Tier: normal | Plan model: opus | Build model: opus"), "build", "copilot", false, reg("", "", ""), false},
		{"unknown stage", signoff("Tier: normal"), "gate", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", "claude-sonnet-5-5"), false},
		{"empty plan.md reads as no ticket line", "", "build", "claude", false, reg("claude-sonnet-5-5", "claude-sonnet-5-5", ""), true},
	}
	for _, c := range cases {
		if got := SameAsPrevious(c.doc, c.plan, c.stage, c.agent, c.cheap, nil); got != c.want {
			t.Errorf("%s: SameAsPrevious = %v, want %v", c.name, got, c.want)
		}
	}
}

// t-b098: two ids the registry both holds are two models, though one family. Protects the Build and Close model warning.
func TestSameModelRegistryHoldsBoth(t *testing.T) {
	doc := LoadModelTiers(filepath.Join(t.TempDir(), "none.json"), filepath.Join("..", "..", "..", "sprint-check-app", "model-tiers.json"))
	if SameModel(doc, "claude-sonnet-5-5", "claude-sonnet-5") {
		t.Error("two registry ids of one family matched")
	}
	if !SameModel(doc, "claude-sonnet-5-5", "claude-sonnet-5-9") {
		t.Error("an id the registry lacks did not match by family")
	}
}

// t-b098: a bare family pick matches any version of that family and no other. Protects the Build and Close model warning.
func TestSameModelBareFamily(t *testing.T) {
	doc := map[string]any{}
	for _, f := range []string{"opus", "sonnet", "haiku", "fable"} {
		if !SameModel(doc, f, "claude-"+f+"-9-9") {
			t.Errorf("%s: a version of the family did not match", f)
		}
		other := "sonnet"
		if f == other {
			other = "opus"
		}
		if SameModel(doc, f, "claude-"+other+"-9-9") {
			t.Errorf("%s matched %s", f, other)
		}
		if SameModel(doc, "claude-"+f+"-9-9", other) {
			t.Errorf("claude-%s matched the bare %s", f, other)
		}
	}
}
