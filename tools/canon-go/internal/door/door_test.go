package door

// Protects `sprint door` and the door `sprint complete` records on sprint.completed (t-7932): each rule family, the test and doc
// exclusions, path vs line rules, the hit cap, and that doubt (unreadable input) is one-way.

import (
	"bytes"
	"errors"
	"strings"
	"testing"
)

// diff builds one file's `git diff -U0` section adding lines at new-side line 10.
func diff(path string, added ...string) string {
	var b strings.Builder
	b.WriteString("diff --git a/" + path + " b/" + path + "\n--- a/" + path + "\n+++ b/" + path + "\n@@ -9,0 +10," + "1 @@\n")
	for _, l := range added {
		b.WriteString("+" + l + "\n")
	}
	return b.String()
}

func run(s string) (Result, string) {
	r := Classify(strings.NewReader(s))
	var out bytes.Buffer
	Write(&out, r)
	return r, out.String()
}

func TestRules(t *testing.T) {
	cases := []struct {
		name, in, want string // want: "" = two-way, else the first hit line
	}{
		{"plain code", diff("tools/canon-go/internal/board/x.go", `fmt.Println("hi")`), ""},
		{"migration folder", diff("db/migrations/0001_init.go", "x"), "data: db/migrations/0001_init.go a migration"},
		{"sql file", diff("db/seed.sql", "x"), "data: db/seed.sql a .sql file"},
		{"prisma", diff("prisma/app.prisma", "x"), "data: prisma/app.prisma a .prisma file"},
		{"schema file", diff("src/schema.ts", "x"), "data: src/schema.ts a schema file"},
		{"sql words any case", diff("src/repo.go", `q := "delete from users"`), "data: src/repo.go:10 DELETE FROM"},
		{"rm -rf", diff("tools/clean.sh", `rm -rf "$dir"`), "data: tools/clean.sh:10 rm -rf"},
		{"RemoveAll", diff("internal/x/x.go", "os.RemoveAll(d)"), "data: internal/x/x.go:10 os.Remove"},
		{"Remove-Item", diff("install.ps1", "Remove-Item $p"), "data: install.ps1:10 Remove-Item"},
		{"http.Get", diff("internal/x/x.go", "http.Get(u)"), "outside-call: internal/x/x.go:10 http.Get"},
		{"fetch", diff("static/app.js", "await fetch(url)"), "outside-call: static/app.js:10 fetch("},
		{"curl", diff("tools/up.sh", "curl -fsSL $u"), "outside-call: tools/up.sh:10 curl"},
		{"gh api", diff("tools/tkt", "gh api repos/x"), "outside-call: tools/tkt:10 gh api"},
		{"git push", diff("tools/tkt", "git push origin main"), "outside-call: tools/tkt:10 git push"},
		{"npm publish", diff("scripts/rel.sh", "npm publish"), "outside-call: scripts/rel.sh:10 npm publish"},
		{"auth path segment", diff("internal/auth/login.go", "x"), "security: internal/auth/login.go the path names auth"},
		{"token in file name, any case", diff("src/Tokens.js", "x"), "security: src/Tokens.js the path names token"},
		{"workflow", diff(".github/workflows/ci.yml", "x"), "security: .github/workflows/ci.yml a CI workflow"},
		{"test file never hits a line rule", diff("tests/x.sh", "curl x", "rm -rf y"), ""},
		{"go test file", diff("internal/x/x_test.go", "http.Get(u)"), ""},
		{"test file never hits a path rule", diff("tests/auth.sh", "x"), ""},
		{"doc never hits", diff("docs/auth.md", "git push"), ""},
		{"md anywhere never hits", diff("skills/x/SKILL.md", "curl x"), ""},
		{"case-sensitive pattern", diff("src/x.go", "Git Push"), ""},
	}
	for _, c := range cases {
		r, out := run(c.in)
		if c.want == "" {
			if r.OneWay || out != "door: two-way\n  1 file(s); no data, outside-call or security change\n" {
				t.Errorf("%s: want two-way, got %q", c.name, out)
			}
			continue
		}
		if !r.OneWay || !strings.HasPrefix(out, "door: one-way\n  "+c.want+"\n") {
			t.Errorf("%s: want first hit %q, got %q", c.name, c.want, out)
		}
	}
}

func TestRemovedLinesAndDeletedFiles(t *testing.T) {
	in := "diff --git a/tools/x.sh b/tools/x.sh\n--- a/tools/x.sh\n+++ b/tools/x.sh\n@@ -5 +4,0 @@\n-curl old\n" +
		"diff --git a/db/old.sql b/db/old.sql\ndeleted file mode 100644\n--- a/db/old.sql\n+++ /dev/null\n@@ -1 +0,0 @@\n-DROP TABLE x\n"
	if r, out := run(in); r.OneWay || !strings.Contains(out, "2 file(s)") {
		t.Errorf("removed lines and a deleted file add nothing: %q", out)
	}
}

func TestLinesThatLookLikeHeaders(t *testing.T) {
	// inside a hunk, "+++ x" is an added line "++ x" and "--- x" a removed "-- x": never a file name
	in := "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1 +1,2 @@\n--- old comment\n+++ counter\n+git push\n"
	if _, out := run(in); !strings.Contains(out, "outside-call: a.sh:2 git push") || !strings.Contains(out, "door: one-way") {
		t.Errorf("a header-shaped line inside a hunk: %q", out)
	}
}

func TestLineNumbersAcrossHunks(t *testing.T) {
	in := "diff --git a/a.go b/a.go\n--- a/a.go\n+++ b/a.go\n@@ -1,0 +2,2 @@\n+x\n+y\n@@ -40 +42 @@\n-old\n+git push\n"
	if _, out := run(in); !strings.Contains(out, "outside-call: a.go:42 git push") {
		t.Errorf("line number from the second hunk: %q", out)
	}
}

func TestOneHitPerLineInRuleOrder(t *testing.T) {
	// data comes before outside-call on the same line
	_, out := run(diff("a.sh", "curl x && rm -rf y"))
	if strings.Count(out, "\n  ") != 1 || !strings.Contains(out, "data: a.sh:10 rm -rf") {
		t.Errorf("one hit per line, data first: %q", out)
	}
}

func TestCap(t *testing.T) {
	var lines []string
	for i := 0; i < 13; i++ {
		lines = append(lines, "git push")
	}
	_, out := run(diff("a.sh", lines...))
	if strings.Count(out, "outside-call:") != MaxShown || !strings.HasSuffix(out, "  … and 3 more\n") {
		t.Errorf("cap at %d then the rest counted: %q", MaxShown, out)
	}
}

func TestEmpty(t *testing.T) {
	if r, out := run(""); r.OneWay || out != "door: two-way\n  0 file(s); no data, outside-call or security change\n" {
		t.Errorf("empty diff: %q", out)
	}
}

type badReader struct{}

func (badReader) Read([]byte) (int, error) { return 0, errors.New("boom") }

func TestUnreadableIsDoubt(t *testing.T) {
	r := Classify(badReader{})
	var out bytes.Buffer
	Write(&out, r)
	if !r.OneWay || out.String() != "door: one-way\n  doubt: cannot read the diff\n" {
		t.Errorf("unreadable input must be one-way doubt: %q", out.String())
	}
}
