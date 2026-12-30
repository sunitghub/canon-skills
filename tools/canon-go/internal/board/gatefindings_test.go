package board

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Protects gate.finding's `listed` field (sprint gate-done).
func TestGfListed(t *testing.T) {
	tsv := []string{"a\tfn\tx.go\t3", "p\tfn\ty.go\t0", "a\tfn\ty2.go\t0", "b\tfn\ty2.go\t9"}
	for _, c := range []struct{ file, line, want string }{
		{"x.go", "3", "line"}, {"x.go", "4", "file"}, {"y.go", "1", "common"}, {"y2.go", "1", "file"}, {"z.go", "1", "no"}, {"", "", ""},
	} {
		if got := gfListed(tsv, c.file, c.line); got != c.want {
			t.Errorf("%s:%s = %q, want %q", c.file, c.line, got, c.want)
		}
	}
	if got := gfListed(append([]string{"# incomplete"}, tsv...), "x.go", "3"); got != "" {
		t.Errorf("incomplete list = %q", got)
	}
	if got := gfListed(nil, "x.go", "3"); got != "" {
		t.Errorf("no list = %q", got)
	}
}

// Protects gate.finding's `seen` field (t-ec73): read from --seen, a fifth field only when it is asked for.
func TestGateFindingsSeen(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	if out, err := exec.Command("git", "-C", dir, "init", "-q").CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	write("a.go", "x\n")
	if out, err := exec.Command("git", "-C", dir, "add", "a.go").CombinedOutput(); err != nil {
		t.Fatalf("git add: %v %s", err, out)
	}
	table := write("table.tsv", "missed-caller\tx\ty\n")
	report := write("report.md", "evaluator-run-id: 1-1\n\n## Findings\n1. a.go:1 x [class: missed-caller]\n")
	gates, seen := write("gates.tsv", "a\tfn\tb.go\t1\n"), write("seen.tsv", "a\tfn\ta.go\t1\n")
	run := func(extra ...string) string {
		var out, errb bytes.Buffer
		args := append([]string{"--report", report, "--role", "evaluator", "--table", table, "--root", dir, "--callers", gates}, extra...)
		if rc := gateFindingsCLI(args, &out, &errb); rc != 0 {
			t.Fatalf("rc %d: %s", rc, errb.String())
		}
		return out.String()
	}
	for _, c := range []struct {
		args []string
		want string
	}{
		{[]string{"--seen", seen}, "missed-caller\x1fa.go\x1f1\x1fno\x1fline\n"},
		{[]string{"--seen", filepath.Join(dir, "none.tsv")}, "missed-caller\x1fa.go\x1f1\x1fno\x1f\n"},
		{nil, "missed-caller\x1fa.go\x1f1\x1fno\n"},
	} {
		if got := run(c.args...); got != c.want {
			t.Errorf("%v = %q, want %q", c.args, got, c.want)
		}
	}
}
