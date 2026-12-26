package walk

// Protects `sprint close` (t-ca5c): the next action for each state and tier, and that a missing or unknown fact is an
// error, never a step.

import (
	"bytes"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// base is a confirmed, clean, committed close of a code change with a user-facing doc, nothing done yet.
func base() map[string]string {
	return map[string]string{
		"answer": "yes", "open": "none", "returned": "0", "dirty": "0", "verdict": "none", "graded": "current", "fails": "0",
		"answered": "0", "override": "0", "md-only": "0", "user-docs": "1", "code": "1", "skill-run": "1", "sweep": "1",
		"removed": "none", "baseline": "1", "second": "0", "testcmd": "1", "tick": "0", "summary": "missing", "learned": "0", "why": "0", "boxes": "0",
	}
}

func rows(ids ...string) string {
	s := "# Acceptance\n\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n"
	for _, id := range ids {
		s += "| " + id + " | ran | x |\n"
	}
	return s
}

// stepIn runs close-step on a ticket folder holding files, with base() changed by set.
func stepIn(t *testing.T, files map[string]string, ev string, set map[string]string) (string, int) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	all := map[string]string{"ticket.md": ticketMD, "plan.md": planMD}
	maps.Copy(all, files)
	for n, c := range all {
		if err := os.WriteFile(filepath.Join(dir, n), []byte(c), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	f := base()
	maps.Copy(f, set)
	args := []string{dir}
	if ev != "" {
		args = append(args, "--evidence", ev)
	}
	for _, k := range slices.Sorted(maps.Keys(f)) {
		if f[k] != "" {
			args = append(args, "--fact", k+"="+f[k])
		}
	}
	var out, errb bytes.Buffer
	// the default pipeline skips the reviewer on normal tier; pipe() is the walk tests' shorter copy without that
	gated := strings.Replace(pipe("on"), "\tlight,manual\t-\treview.done", "\tlight,manual,normal\t-\treview.done", 1)
	code := RunStep(args, strings.NewReader(gated), &out, &errb)
	if code != 0 {
		return errb.String(), code
	}
	return strings.TrimSuffix(out.String(), "\n"), code
}

func TestStep(t *testing.T) {
	high := strings.Replace(planMD, "Tier: normal", "Tier: high-risk", 1)
	allNormal := []string{"code-simplifier", "doc-audit", "skill-eval", "security-review", "mutation-test"}
	done := map[string]string{"acceptance.md": rows(allNormal...)}
	with := func(m map[string]string, k, v string) map[string]string {
		c := maps.Clone(m)
		c[k] = v
		return c
	}
	passed := with(with(done, "eval-report.md", evalMD), "review-notes.md", reviewMD)
	for _, c := range []struct {
		name  string
		files map[string]string
		ev    string
		set   map[string]string
		want  string
	}{
		{"not confirmed", nil, "pre-gate", map[string]string{"answer": "no"}, "stop close-question"},
		{"a returned gate is recorded first", nil, "", map[string]string{"open": "evaluator", "returned": "1", "dirty": "1"}, "run gate-done evaluator"},
		{"a running gate is waited for", nil, "", map[string]string{"open": "reviewer", "dirty": "1"}, "stop waiting reviewer"},
		{"dirty", nil, "", map[string]string{"dirty": "1"}, "stop commit"},
		{"pre-gate first", nil, "", nil, "run pre-gate"},
		{"no baseline: no pre-gate to run", nil, "", map[string]string{"baseline": "0"}, "stop checks " + strings.Join(allNormal, ",")},
		{"normal: every check in one stop", nil, "pre-gate", nil, "stop checks " + strings.Join(allNormal, ",")},
		{"md only skips the simplifier", nil, "pre-gate", map[string]string{"md-only": "1"}, "skip code-simplifier md-only"},
		{"no user doc", nil, "pre-gate", map[string]string{"user-docs": "0"}, "skip doc-audit no-user-docs"},
		{"no skill", nil, "pre-gate", map[string]string{"skill-run": "0"}, "skip skill-eval no-skill"},
		{"no logic", nil, "pre-gate", map[string]string{"code": "0"}, "skip mutation-test no-logic"},
		{"no python", nil, "pre-gate", map[string]string{"sweep": "0"}, "skip mutation-test no-python3"},
		{"a removed node gets its row", nil, "pre-gate", map[string]string{"removed": "break-it"}, "skip break-it removed"},
		{"high-risk: the reviewer's batch first", map[string]string{"plan.md": high}, "pre-gate", nil, "stop checks code-simplifier,doc-audit,skill-eval"},
		{"high-risk: then the reviewer", map[string]string{"plan.md": high, "acceptance.md": rows("code-simplifier", "doc-audit", "skill-eval")}, "pre-gate", nil, "stop gate reviewer"},
		{"high-risk: security and sweep after it", map[string]string{"plan.md": high, "acceptance.md": rows("code-simplifier", "doc-audit", "skill-eval"), "review-notes.md": reviewMD}, "pre-gate", nil, "stop checks security-review,mutation-test"},
		{"fast evidence before the evaluator", done, "pre-gate", nil, "run fast-evidence"},
		{"then the evaluator", done, "pre-gate,test-sh-fast", nil, "stop gate evaluator"},
		{"pre-gate before the reviewer", map[string]string{"plan.md": high, "acceptance.md": rows("code-simplifier", "doc-audit", "skill-eval")}, "", nil, "run pre-gate"},
		{"pre-gate before the evaluator", done, "", nil, "run pre-gate"},
		{"an override does not stand in for a first verdict", done, "pre-gate,test-sh-fast", map[string]string{"override": "1"}, "stop gate evaluator"},
		{"a fail on the graded commit", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "fail", "fails": "1"}, "stop findings"},
		{"a fix after a fail", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "fail", "graded": "moved", "fails": "1"}, "stop gate evaluator"},
		{"a change after a pass", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "pass", "graded": "moved"}, "stop gate evaluator"},
		{"a third run needs the person", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "fail", "graded": "moved", "fails": "2"}, "stop answer"},
		{"answered", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "fail", "graded": "moved", "fails": "2", "answered": "1"}, "stop gate evaluator"},
		{"budget", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "fail", "graded": "moved", "fails": "3", "answered": "1"}, "stop budget"},
		{"an override closes a fail", passed, "pre-gate,test-sh", map[string]string{"verdict": "fail", "override": "1"}, "run summary"},
		{"second evaluator", passed, "pre-gate", map[string]string{"verdict": "pass", "second": "1"}, "stop second-eval"},
		{"full suite", passed, "pre-gate,test-sh-fast", map[string]string{"verdict": "pass"}, "run test-stamp"},
		{"unknown command", passed, "pre-gate", map[string]string{"verdict": "pass", "testcmd": "0"}, "stop testcmd"},
		{"ticks", passed, "test-sh", map[string]string{"verdict": "pass", "tick": "1"}, "run tick"},
		{"summary", passed, "test-sh", map[string]string{"verdict": "pass"}, "run summary"},
		{"learn", passed, "test-sh", map[string]string{"verdict": "pass", "summary": "present"}, "run learn"},
		{"the why line", passed, "test-sh", map[string]string{"verdict": "pass", "summary": "present", "learned": "1", "why": "1"}, "stop summary"},
		{"an open box", passed, "test-sh", map[string]string{"verdict": "pass", "summary": "present", "learned": "1", "boxes": "1"}, "stop summary"},
		{"complete", passed, "test-sh", map[string]string{"verdict": "pass", "summary": "present", "learned": "1"}, "run complete"},
	} {
		if got, code := stepIn(t, c.files, c.ev, c.set); code != 0 || got != c.want {
			t.Errorf("%s: got %q (exit %d), want %q", c.name, got, code, c.want)
		}
	}
}

func TestStepRefusesBadFacts(t *testing.T) {
	for name, set := range map[string]map[string]string{
		"missing": {"dirty": ""},
		"value":   {"dirty": "maybe"},
		"unknown": {"colour": "red"},
		"count":   {"fails": "two"},
		"removed": {"removed": "../x"},
	} {
		if got, code := stepIn(t, nil, "", set); code != 2 || strings.HasPrefix(got, "run ") || strings.HasPrefix(got, "stop ") {
			t.Errorf("%s: got %q (exit %d), want exit 2", name, got, code)
		}
	}
}

// every closed fact refuses a value outside its list: listed here by name, so a list emptied in factValues fails.
func TestStepRefusesAValueOutsideAFactsList(t *testing.T) {
	for _, name := range []string{"answer", "open", "returned", "dirty", "baseline", "verdict", "graded", "answered", "override", "md-only",
		"user-docs", "code", "skill-run", "sweep", "second", "testcmd", "tick", "summary", "learned", "why", "boxes"} {
		if got, code := stepIn(t, nil, "", map[string]string{name: "bogus"}); code != 2 {
			t.Errorf("%s=bogus: got %q (exit %d), want exit 2", name, got, code)
		}
	}
	if got, code := stepIn(t, nil, "../x", nil); code != 2 {
		t.Errorf("a bad --evidence: got %q (exit %d), want exit 2", got, code)
	}
}
