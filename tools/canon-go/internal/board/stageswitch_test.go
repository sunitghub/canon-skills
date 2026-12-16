package board

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// t-d48e: `canon-go stage-switch` is what sprint approve and pre-gate-check ask before they print "end your turn now". The seed's defaults
// are Economy's (Sonnet for plan, build and close): neither stage stops; a ticket's Plan model of Opus brings the approve stop back;
// bad input is a usage error, never `same`. Protects sprint approve's and the close's stop line (tools/sprint _stage_switch).
func TestStageSwitchCLI(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir()) // no user registry: the seed decides
	seed, _ := filepath.Abs("../../../sprint-check-app/model-tiers.json")
	plan := filepath.Join(t.TempDir(), "plan.md")
	write := func(tier string) {
		if err := os.WriteFile(plan, []byte("# Plan\n\n## Sign-off\n"+tier+"\n\n## Approach\nx\n"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	run := func(args ...string) (int, string) {
		var out, errb bytes.Buffer
		code, handled := runHelper(append([]string{"stage-switch"}, args...), strings.NewReader(""), &out, &errb)
		if !handled {
			t.Fatal("stage-switch is not a helper")
		}
		return code, strings.TrimSpace(out.String())
	}
	write("Tier: normal")
	for _, stage := range []string{"build", "close"} {
		want := "same"
		if code, got := run(stage, "claude", seed, plan); code != 0 || got != want {
			t.Errorf("seed, %s: code %d, got %q, want %q", stage, code, got, want)
		}
	}
	write("Tier: normal | Plan model: opus")
	if code, got := run("build", "claude", seed, plan); code != 0 || got != "switch" {
		t.Errorf("Plan model opus, seed Build sonnet: code %d, got %q, want switch", code, got)
	}
	if _, got := run("build", "claude", seed, filepath.Join(t.TempDir(), "missing.md")); got != "same" {
		t.Errorf("an unreadable plan.md reads as no ticket line: got %q, want the seed's same", got)
	}
	if _, got := run("gate", "claude", seed, plan); got != "switch" {
		t.Errorf("an unknown stage: got %q, want switch", got)
	}
	if code, got := run("build", "claude", seed); code != 2 || got != "" {
		t.Errorf("missing argument: code %d out %q, want 2 and no output", code, got)
	}
}
