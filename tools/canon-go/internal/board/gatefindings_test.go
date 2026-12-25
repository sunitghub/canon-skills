package board

import "testing"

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
