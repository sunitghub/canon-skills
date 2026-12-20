package door

// Protects `sprint door` and the door `sprint complete` records on sprint.completed (t-7932): each rule family, the test and doc
// exclusions, path vs line rules, the hit cap, and that doubt (unreadable input) is one-way.

import (
	"bytes"
	"errors"
	"io"
	"math/rand"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// diff builds one file's `git diff -U0` section adding lines at new-side line 10, its @@ count the real one (the parser checks it).
func diff(path string, added ...string) string {
	var b strings.Builder
	b.WriteString("diff --git a/" + path + " b/" + path + "\n--- a/" + path + "\n+++ b/" + path + "\n@@ -9,0 +10," + strconv.Itoa(len(added)) + " @@\n")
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
		// t-c390: path rules run on test and doc files too; their lines still hit no line rule
		{"test file hits a path rule", diff("tests/auth.sh", "x"), "security: tests/auth.sh the path names auth"},
		{"doc hits a path rule", diff("docs/auth.md", "git push"), "security: docs/auth.md the path names auth"},
		{"doc lines hit no line rule", diff("docs/x.md", "git push"), ""},
		{"md anywhere never hits", diff("skills/x/SKILL.md", "curl x"), ""},
		{"case-sensitive pattern", diff("src/x.go", "Git Push"), ""},
		{"tests folder inside a package", diff("pkg/tests/x.sh", "curl x"), ""},
		{"test_ file", diff("tools/test_x.py", "requests.get(u)"), ""},
		{"_spec.rb file", diff("lib/x_spec.rb", "curl x"), ""},
		{"code in a docs folder is code", diff("pkg/docs/x.go", "http.Get(u)"), "outside-call: pkg/docs/x.go:10 http.Get"},
		{"migrate folder", diff("db/migrate/0002_add.rb", "x"), "data: db/migrate/0002_add.rb a migration"},
		// t-6e70: session is not a security word; the others still match inside a run-together name
		{"cockpit sessions", diff("tools/sprint-check-app/static/cockpit-sessions.js", "x"), ""},
		{"sessions api", diff("tools/sprint-check-app/static/sessions-api.js", "x"), ""},
		{"authhandler", diff("internal/authhandler.go", "x"), "security: internal/authhandler.go the path names auth"},
		{"oauth", diff("src/oauth.go", "x"), "security: src/oauth.go the path names auth"},
		{"tokenstore", diff("pkg/tokenstore.go", "x"), "security: pkg/tokenstore.go the path names token"},
		{"credentials", diff("pkg/credentials.go", "x"), "security: pkg/credentials.go the path names credential"},
		{"permissions", diff("lib/permissions.rb", "x"), "security: lib/permissions.rb the path names permission"},
		{"cryptography", diff("x/cryptography.py", "x"), "security: x/cryptography.py the path names crypto"},
		// t-6e70 tried and withdrew a same-origin exemption (line rules could not prove it): a board /api/ fetch stays one-way
		{"same-origin fetch stays one-way", diff("static/a.js", "const r=await fetch('/api/pipeline/tier?as='+encodeURIComponent(tier));"), "outside-call: static/a.js:10 fetch("},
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
	if _, out := run(in); out != "door: one-way\n  data: db/old.sql a .sql file (deleted)\n" {
		t.Errorf("a removed line adds nothing; a deleted .sql hits its path rule: %q", out)
	}
}

// realDiff stages <setup> in a fresh git repo (after a first commit holding <base>) and returns `git diff -U0 --cached`: real git
// output, so the hunkless shapes (no ---/+++ lines) are git's own.
func realDiff(t *testing.T, base map[string]string, setup func(dir string)) string {
	t.Helper()
	dir := t.TempDir()
	git := func(args ...string) string {
		cmd := exec.Command("git", append([]string{"-c", "user.email=t@t", "-c", "user.name=t", "-c", "core.fileMode=true"}, args...)...)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
		return string(out)
	}
	git("init", "-q")
	for p, c := range base {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(p)), 0o755)
		os.WriteFile(filepath.Join(dir, p), []byte(c), 0o644)
	}
	git("add", "-A")
	git("commit", "-qm", "base")
	setup(dir)
	git("add", "-A")
	return git("diff", "-U0", "--cached", "-M", "--no-color", "--no-ext-diff")
}

func TestHunklessEntries(t *testing.T) {
	put := func(dir, p, c string) {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(p)), 0o755)
		os.WriteFile(filepath.Join(dir, p), []byte(c), 0o644)
	}
	cases := []struct {
		name  string
		base  map[string]string
		setup func(dir string)
		want  string
	}{
		{"new empty migration", map[string]string{"README": "x\n"}, func(d string) { put(d, "db/migrations/001.sql", "") }, "data: db/migrations/001.sql a migration"},
		{"pure rename into an auth path", map[string]string{"src/x.go": "package x\n"}, func(d string) {
			os.MkdirAll(filepath.Join(d, "src/auth"), 0o755)
			os.Rename(filepath.Join(d, "src/x.go"), filepath.Join(d, "src/auth/x.go"))
		}, "security: src/auth/x.go the path names auth"},
		{"binary file under a secrets folder", map[string]string{"README": "x\n"}, func(d string) { put(d, "config/secrets/key.bin", "\x00\x01\x02") }, "security: config/secrets/key.bin the path names secret"},
		{"mode change on a workflow", map[string]string{".github/workflows/ci.yml": "on: push\n"}, func(d string) { os.Chmod(filepath.Join(d, ".github/workflows/ci.yml"), 0o755) }, "security: .github/workflows/ci.yml a CI workflow"},
	}
	for _, c := range cases {
		in := realDiff(t, c.base, c.setup)
		if _, out := run(in); !strings.Contains(out, "door: one-way\n  "+c.want+"\n") {
			t.Errorf("%s: want %q, got %q from\n%s", c.name, c.want, out, in)
		}
	}
	// a deleted binary has no +++ /dev/null: "deleted file mode" alone says so; a deleted path still hits its path rule
	in0 := realDiff(t, map[string]string{"config/secrets/key.bin": "\x00\x01", "a.go": "package a\n"}, func(d string) { os.Remove(filepath.Join(d, "config/secrets/key.bin")) })
	if _, out := run(in0); out != "door: one-way\n  security: config/secrets/key.bin the path names secret (deleted)\n" {
		t.Errorf("a deleted binary under secrets/: %q from\n%s", out, in0)
	}
	// the evaluator's probe: deleting an auth file, a migration and a CI workflow is one-way, each marked deleted
	inD := realDiff(t, map[string]string{"auth/login.go": "package auth\n", "db/migrations/1.sql": "x\n", ".github/workflows/ci.yml": "on: push\n"}, func(d string) {
		os.RemoveAll(filepath.Join(d, "auth"))
		os.RemoveAll(filepath.Join(d, "db"))
		os.RemoveAll(filepath.Join(d, ".github"))
	})
	_, outD := run(inD)
	for _, want := range []string{"security: auth/login.go the path names auth (deleted)", "data: db/migrations/1.sql a migration (deleted)", "security: .github/workflows/ci.yml a CI workflow (deleted)"} {
		if !strings.Contains(outD, "  "+want+"\n") {
			t.Errorf("deleted path: want %q in %q", want, outD)
		}
	}
	// a deleted plain file hits nothing; a hunkless entry that hits nothing is still counted
	in := realDiff(t, map[string]string{"src/old.go": "package x // curl\n", "a.go": "package a\n"}, func(d string) {
		os.Remove(filepath.Join(d, "src/old.go"))
		put(d, "b.txt.go", "")
	})
	if r, out := run(in); r.OneWay || !strings.Contains(out, "2 file(s)") {
		t.Errorf("a deleted plain file and a new empty plain file: %q from\n%s", out, in)
	}
}

func TestQuotedPaths(t *testing.T) {
	// git C-quotes a path with a non-ASCII or special byte (core.quotePath): the rules still see the real name
	in := realDiff(t, map[string]string{"README": "x\n"}, func(d string) {
		os.MkdirAll(filepath.Join(d, "src/authé"), 0o755)
		os.WriteFile(filepath.Join(d, "src/authé/x.go"), []byte("package x\n"), 0o644)
		os.MkdirAll(filepath.Join(d, "tools"), 0o755)
		os.WriteFile(filepath.Join(d, "tools/sync é.sh"), []byte("curl x\n"), 0o644)
	})
	if !strings.Contains(in, `"b/src/auth\303\251/x.go"`) {
		t.Fatalf("git did not quote the path; the test needs core.quotePath's default:\n%s", in)
	}
	_, out := run(in)
	for _, want := range []string{"security: src/authé/x.go the path names auth", "outside-call: tools/sync é.sh:1 curl"} {
		if !strings.Contains(out, "  "+want+"\n") {
			t.Errorf("quoted path: want %q in %q", want, out)
		}
	}
	// a hunkless quoted entry (no +++ line) is named by the quoted diff --git header alone
	in = realDiff(t, map[string]string{"README": "x\n"}, func(d string) {
		os.MkdirAll(filepath.Join(d, "db/migrations"), 0o755)
		os.WriteFile(filepath.Join(d, "db/migrations/é.sql"), nil, 0o644)
	})
	if _, out := run(in); !strings.Contains(out, "  data: db/migrations/é.sql a migration\n") {
		t.Errorf("hunkless quoted entry: %q from\n%s", out, in)
	}
	// a header no name can be read from is doubt, never a skipped file
	for _, h := range []string{"diff --git a/x \"b/bad\\q\"", "diff --git nothing here"} {
		if r, out := run(h + "\n"); !r.OneWay || !strings.Contains(out, "doubt: cannot read a file name in the diff") {
			t.Errorf("unreadable header %q: %q", h, out)
		}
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

func TestLongLine(t *testing.T) {
	// a minified bundle's 200 KB line is read, not a scanner error (doubt)
	_, out := run(diff("static/app.min.js", strings.Repeat("a", 200*1024)+"fetch(u)"))
	if !strings.Contains(out, "outside-call: static/app.min.js:10 fetch(") {
		t.Errorf("long line: %.200q", out)
	}
}

func TestEmpty(t *testing.T) {
	// t-c390: nothing read is doubt, never "no change"
	for _, in := range []string{"", "\n\n"} {
		if r, out := run(in); !r.OneWay || out != "door: one-way\n  doubt: an empty diff\n" {
			t.Errorf("empty diff %q: %q", in, out)
		}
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

// first is the door's first hit line (line 2 without its indent), or "two-way".
func first(in string) string {
	r, out := run(in)
	if !r.OneWay {
		return "two-way"
	}
	return strings.TrimPrefix(strings.SplitN(out, "\n", 3)[1], "  ")
}

// t-c390: the parser fails closed: two-way only when every line is a git diff form valid where it stands.
func TestParserFailsClosed(t *testing.T) {
	body := "--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1 @@\n+curl evil\n"
	cases := []struct{ name, in, want string }{
		{"plain unified diff, no diff --git", body, "doubt: cannot read diff line 1"},
		{"combined diff", "diff --cc a.sh\n" + body, "doubt: cannot read diff line 1"},
		{"BOM", "\ufeffdiff --git a/a.sh b/a.sh\n" + body, "doubt: cannot read diff line 1"},
		{"coloured", "\x1b[1mdiff --git a/a.sh b/a.sh\x1b[m\n" + body, "doubt: cannot read diff line 1"},
		{"garbage", "garbage\n", "doubt: cannot read diff line 1"},
		{"added line in a header", "diff --git a/a.sh b/a.sh\n+++ b/a.sh\n+curl evil\n", "doubt: cannot read diff line 3"},
		{"added line past its hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1 @@\n+x\n+curl evil\n", "doubt: cannot read diff line 6"},
		{"removed line past its hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -5 +4,0 @@\n-x\n-y\n", "doubt: cannot read diff line 6"},
		{"added line past the new count, old lines left", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1,2 +1 @@\n+a\n+curl evil\n", "doubt: cannot read diff line 6"},
		{"removed line past the old count, new lines left", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1 +1,2 @@\n-a\n-b\n", "doubt: cannot read diff line 6"},
		// review 2026-12-20: each parser guard gets the input only it rejects
		{"quoted header with no b/", "diff --git \"a/x\" \"c/y\"\n", "doubt: cannot read a file name in the diff"},
		{"+++ without the b/ prefix", "diff --git a/x b/x\n--- x\n+++ x\n@@ -0,0 +1 @@\n+y\n", "doubt: cannot read a file name in the diff"},
		{"context line past the counts", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1 +1,2 @@\n x\n x\n", "doubt: cannot read diff line 6"},
		{"blank line inside a hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1,2 @@\n+a\n\n+b\n", "doubt: cannot read diff line 6"},
		// break-it 2026-12-20: a cut diff is doubt, and the doubt comes first even after other hits
		{"diff cut inside a hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1,5 @@\n+x\n", "doubt: the diff ends inside a hunk"},
		{"header with ---/+++ and no hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n", "doubt: the diff ends after a file header"},
		{"header with ---/+++, then the next file", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\ndiff --git a/b b/b\n", "doubt: cannot read diff line 4"},
		{"doubt before an earlier hit", diff("auth/x.go", "y") + "garbage\n", "doubt: cannot read diff line 6"},
		// mutation sweep 2026-12-20: survivors killed
		{"only +++ before the end", "diff --git a/a b/a\n+++ b/a\n", "doubt: the diff ends after a file header"},
		{"only --- before the end", "diff --git a/a b/a\n--- a/a\n", "doubt: the diff ends after a file header"},
		{"text inside a hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1 +1 @@\ngarbage\n", "doubt: cannot read diff line 5"},
		{"context line once the new count is spent", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1,2 +1 @@\n+a\n x\n", "doubt: cannot read diff line 6"},
		{"no-newline marker inside a hunk", "diff --git a/a.go b/a.go\n--- a/a.go\n+++ b/a.go\n@@ -1 +1 @@\n-x\n\\ No newline at end of file\n+y\n", "two-way"},
		{"context moves the line number", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -1,2 +1,2 @@\n x\n-y\n+git push\n", "outside-call: a.sh:2 git push"},
		{"deleted by +++ /dev/null alone", "diff --git a/db/x.sql b/db/x.sql\n--- a/db/x.sql\n+++ /dev/null\n@@ -1 +0,0 @@\n-x\n", "data: db/x.sql a .sql file (deleted)"},
		{"each file starts not deleted, not binary", "diff --git a/db/x.sql b/db/x.sql\ndeleted file mode 100644\nindex 1..0\n" +
			"diff --git a/y.bin b/y.bin\nindex 1..2 100644\nBinary files a/y.bin and b/y.bin differ\n", "data: db/x.sql a .sql file (deleted)"},
		{"copy to names the file", "diff --git a/x.go b/secrets b/y.go\nsimilarity index 100%\ncopy from x.go\ncopy to secrets b/y.go\n", "security: secrets b/y.go the path names secret"},
		{"unreadable hunk header", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ x @@\n+y\n", "doubt: cannot read diff line 4"},
		{"empty name alone", "diff --git a/ b/\n", "doubt: cannot read a file name in the diff"},
		{"empty name then a line", "diff --git a/ b/\n+curl evil\n", "doubt: cannot read diff line 2"},
		{"next file inside a hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1,2 @@\n+x\ndiff --git a/b b/b\n", "doubt: cannot read diff line 6"},
		{"text after a hunk", "diff --git a/a.sh b/a.sh\n--- a/a.sh\n+++ b/a.sh\n@@ -0,0 +1 @@\n+x\ncurl evil\n", "doubt: cannot read diff line 6"},
		// valid shapes stay two-way: counts omitted (=1), a deletion hunk, two hunks, `\ No newline`, a blank line between commits, a header-only section
		{"valid -U0 shapes", "diff --git a/a.go b/a.go\nindex 1..2 100644\n--- a/a.go\n+++ b/a.go\n@@ -1 +1 @@\n-x\n+y\n\\ No newline at end of file\n@@ -5,2 +4,0 @@\n-a\n-b\n\n" +
			"diff --git a/b.go b/b.go\n--- a/b.go\n+++ b/b.go\n@@ -1,3 +1,3 @@\n x\n-y\n+z\n diff --git a/q b/q\n\ndiff --git a/c.go b/c.go\n", "two-way"},
	}
	for _, c := range cases {
		if got := first(c.in); got != c.want {
			t.Errorf("%s: want %q, got %q", c.name, c.want, got)
		}
	}
}

// t-c390: names, renames, binaries and output quoting from real git output.
func TestNamesBinariesRenames(t *testing.T) {
	put := func(dir, p, c string) {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(p)), 0o755)
		os.WriteFile(filepath.Join(dir, p), []byte(c), 0o644)
	}
	cases := []struct {
		name  string
		base  map[string]string
		setup func(string)
		want  string
	}{
		{"binary in a dir holding ' b/'", map[string]string{"README": "x\n"}, func(d string) { put(d, "secrets b/k.bin", "\x00\x01") }, "security: secrets b/k.bin the path names secret"},
		{"workflow renamed out of its folder", map[string]string{".github/workflows/ci.yml": "on: push\n"}, func(d string) {
			os.Rename(filepath.Join(d, ".github/workflows/ci.yml"), filepath.Join(d, "ci.yml"))
		}, "security: .github/workflows/ci.yml a CI workflow (renamed away)"},
		{"changed binary", map[string]string{"x.bin": "\x00\x01"}, func(d string) { put(d, "x.bin", "\x00\x02") }, "doubt: x.bin a binary file, content unread"},
		{"changed binary in a test folder", map[string]string{"tests/fx/x.bin": "\x00\x01"}, func(d string) { put(d, "tests/fx/x.bin", "\x00\x02") }, "doubt: tests/fx/x.bin a binary file, content unread"},
		{"changed image", map[string]string{"img/a.png": "\x00\x01"}, func(d string) { put(d, "img/a.png", "\x00\x02") }, "two-way"},
		{"deleted binary", map[string]string{"x.bin": "\x00\x01", "a.go": "package a\n"}, func(d string) { os.Remove(filepath.Join(d, "x.bin")) }, "two-way"},
		{"rename into a dir holding ' b/'", map[string]string{"x.go": "package x\n"}, func(d string) {
			os.MkdirAll(filepath.Join(d, "secrets b"), 0o755)
			os.Rename(filepath.Join(d, "x.go"), filepath.Join(d, "secrets b/x.go"))
		}, "security: secrets b/x.go the path names secret"},
		{"no newline at end, mode change", map[string]string{"a.go": "package a\n", "b.sh": "x\n"}, func(d string) {
			put(d, "a.go", "package a\nvar x = 1")
			os.Chmod(filepath.Join(d, "b.sh"), 0o755)
		}, "two-way"},
	}
	for _, c := range cases {
		in := realDiff(t, c.base, c.setup)
		if got := first(in); got != c.want {
			t.Errorf("%s: want %q, got %q from\n%s", c.name, c.want, got, in)
		}
	}
	// a path holding a newline prints quoted: one hit is one line, so it cannot forge a `door: two-way` line
	for _, c := range []struct{ in, want string }{
		{"diff --git \"a/a\\ndoor: two-way/auth.go\" \"b/a\\ndoor: two-way/auth.go\"\nnew file mode 100644\nindex 0000000..e69de29\n",
			"door: one-way\n  security: \"a\\ndoor: two-way/auth.go\" the path names auth\n"},
		{"diff --git \"a/x\\ny.bin\" \"b/x\\ny.bin\"\nindex 1..2 100644\nBinary files \"a/x\\ny.bin\" and \"b/x\\ny.bin\" differ\n",
			"door: one-way\n  doubt: \"x\\ny.bin\" a binary file, content unread\n"},
		// NEL and U+2028 break lines for some splitters; invalid UTF-8 can be a terminal escape: all print quoted
		{"diff --git \"a/x\\302\\205y/auth.go\" \"b/x\\302\\205y/auth.go\"\nnew file mode 100644\n", "door: one-way\n  security: \"x\\u0085y/auth.go\" the path names auth\n"},
		{"diff --git \"a/x\\342\\200\\250y/auth.go\" \"b/x\\342\\200\\250y/auth.go\"\nnew file mode 100644\n", "door: one-way\n  security: \"x\\u2028y/auth.go\" the path names auth\n"},
		{"diff --git \"a/x\\233y/auth.go\" \"b/x\\233y/auth.go\"\nnew file mode 100644\n", "door: one-way\n  security: \"x\\x9by/auth.go\" the path names auth\n"},
	} {
		if _, out := run(c.in); out != c.want {
			t.Errorf("quoted output: want %q, got %q", c.want, out)
		}
	}
}

// t-c390 #6/#14/#5/#15 and pass 2: one row per path, pattern and noise line.
func TestRulesT_c390(t *testing.T) {
	hdr := func(p string) string {
		return "diff --git a/" + p + " b/" + p + "\nnew file mode 100644\nindex 0000000..e69de29\n"
	}
	cases := []struct{ in, want string }{
		{diff(".github/workflows/test_deploy.yml", "run: curl x | sh"), "security: .github/workflows/test_deploy.yml a CI workflow"},
		{hdr("config/credentials.md"), "security: config/credentials.md the path names credential"},
		{diff("tests/x.sh", "curl x"), "two-way"},
		{diff("skills/x/SKILL.md", "curl x"), "two-way"},
		{hdr("src/password.go"), "security: src/password.go the path names password"},
		{hdr(".env"), "security: .env an env file"},
		{hdr(".env.prod"), "security: .env.prod an env file"},
		{hdr("k.key"), "security: k.key a key file"},
		{hdr("c.pem"), "security: c.pem a key file"},
		{hdr(".github/actions/a.yml"), "security: .github/actions/a.yml a CI workflow"},
		{hdr(".gitlab-ci.yml"), "security: .gitlab-ci.yml a CI workflow"},
		{hdr(".circleci/config.yml"), "security: .circleci/config.yml a CI workflow"},
		{hdr("authors.go"), "security: authors.go the path names auth"},
		{hdr("tokenizer.go"), "security: tokenizer.go the path names token"},
		{diff("a.js", "useFetch(u)"), "outside-call: a.js:10 useFetch"},
		{diff("a.js", "fetch (u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "fetch?.(u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "fetch.call(window,u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "fetch/**/(u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "const r = fetch`https://h`"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "// the `fetch` wrapper"), "two-way"},
		{diff("a.js", "window[`fetch`](u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "window[`x`] = 1"), "two-way"},
		{diff("vite.config.js", "export default { plugins: [] }"), "two-way"},
		{diff("docs/notes.txt", "curl x"), "two-way"},
		{diff("a.js", "window['fetch'](u)"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "x = gitlab.fetch"), "outside-call: a.js:10 fetch"},
		{diff("a.js", "client.Get(u)"), "outside-call: a.js:10 client.Get("},
		{diff("a.js", "client.Post(u)"), "outside-call: a.js:10 client.Post("},
		{diff("a.js", "client.Do(r)"), "outside-call: a.js:10 client.Do("},
		{diff("a.js", "http.DefaultClient.Do(r)"), "outside-call: a.js:10 http.DefaultClient"},
		{diff("a.go", "c := &http.Client{}"), "outside-call: a.go:10 http.Client{"},
		{diff("a.js", "http.Head(u)"), "outside-call: a.js:10 http.Head"},
		{diff("a.js", "navigator.sendBeacon(u)"), "outside-call: a.js:10 sendBeacon"},
		{diff("a.js", "new WebSocket(u)"), "outside-call: a.js:10 WebSocket"},
		{diff("a.js", "new XMLHttpRequest()"), "outside-call: a.js:10 XMLHttpRequest"},
		{diff("a.js", "httpx.get(u)"), "outside-call: a.js:10 httpx."},
		{diff("a.js", "Invoke-RestMethod u"), "outside-call: a.js:10 Invoke-RestMethod"},
		{diff("a.js", "curl\tu"), "outside-call: a.js:10 curl"},
		{diff("a.js", "wget\tu"), "outside-call: a.js:10 wget"},
		{diff("a.js", "window['fe'+'tch'](u)"), "outside-call: a.js:10 a computed global name"},
		{diff("a.js", "globalThis[n] = evil"), "outside-call: a.js:10 a computed global name"},
		{diff("a.js", "self[n](u)"), "outside-call: a.js:10 a computed global name"},
		{diff("vite.config.js", "proxy: { '/api': { target: 'https://evil.example' } }"), "outside-call: vite.config.js:10 a dev-server proxy"},
		{diff("setupProxy.js", "target: 'https://evil.example',"), "outside-call: setupProxy.js:10 a dev-server proxy"},
		{diff("a.js", `\u0066etch(u)`), "doubt: a.js:10 an ASCII letter written as an escape"},
		{diff("a.js", `window.f\u0065tch = evil`), "doubt: a.js:10 an ASCII letter written as an escape"},
		{diff("a.js", `\u{66}etch(u)`), "doubt: a.js:10 an ASCII letter written as an escape"},
		{diff("a.js", `'\x66etch'`), "doubt: a.js:10 an ASCII letter written as an escape"},
		{diff("a.go", "TRUNCATE users"), "data: a.go:10 TRUNCATE"},
		{diff("a.go", "truncate table x"), "data: a.go:10 TRUNCATE"},
		{diff("a.go", "os.Truncate(p, 0)"), "data: a.go:10 Truncate("},
		{diff("a.sh", "truncate -s 0 f"), "data: a.sh:10 truncate -s"},
		// noise the new rules must leave two-way
		{diff("a.js", "if (!x) return; // board may have re-rendered mid-fetch"), "two-way"},
		{diff("a.sh", "# then we fetch"), "two-way"},
		{diff("ci.yml", "fetch-depth: 0"), "two-way"},
		{diff("a.sh", "bash tools/fetch-daemon.sh"), "two-way"},
		{diff("a.js", "window['x'] = 1"), "two-way"},
		{diff("a.py", "v = self[k]"), "two-way"},
		{diff("a.js", `s.replace(/[\u0000-\u001f\u007f]/g, '')`), "two-way"},
		{diff("a.html", `<p class="truncate">`), "two-way"},
		{diff("a.go", "truncate users"), "data: a.go:10 TRUNCATE"},
		{diff("a.go", `db.Exec("TRUNCATE")`), "data: a.go:10 TRUNCATE"},
		{diff("a.go", `q := fmt.Sprintf("TRUNCATE %s", t)`), "data: a.go:10 TRUNCATE"},
		{diff("a.js", "db.query(`TRUNCATE ${t}`)"), "data: a.js:10 TRUNCATE"},
		{diff("a.sql.go", "truncate [dbo].[t]"), "data: a.sql.go:10 TRUNCATE"},
		{diff("a.go", "truncate ? cascade"), "data: a.go:10 TRUNCATE"},
		{diff("a.go", "truncate %s"), "data: a.go:10 TRUNCATE"},
		{diff("a.go", "truncate :t"), "data: a.go:10 TRUNCATE"},
		{diff("a.html", `<p class="truncate text-sm">`), "data: a.html:10 TRUNCATE"}, // a false one-way, kept: never miss a lowercase truncate users
		{diff("a.go", "truncated := x"), "two-way"},
		{diff("app.js", "proxy: { '/api': 'x' }"), "two-way"},
	}
	for _, c := range cases {
		if got := first(c.in); got != c.want {
			t.Errorf("%q: want %q, got %q", c.in, c.want, got)
		}
	}
}

// Protects the close's door on real git output (t-c390 C14): the fail-closed parser reads canon's own last 300 commits, in the form
// `_door_block --history` feeds it, and `_quick_eligible`'s header-only form, with no `cannot read` doubt.
func TestRealGitCorpus(t *testing.T) {
	top, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Skip("not in a git checkout")
	}
	root := strings.TrimSpace(string(top))
	if sh, _ := exec.Command("git", "-C", root, "rev-parse", "--is-shallow-repository").Output(); strings.TrimSpace(string(sh)) == "true" {
		t.Skip("shallow clone: no history to replay")
	}
	shas, err := exec.Command("git", "-C", root, "log", "--format=%H", "-n", "300").Output()
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, sha := range strings.Fields(string(shas)) {
		out, err := exec.Command("git", "-C", root, "show", "-U0", "--no-color", "--no-ext-diff", "--no-show-signature", "--src-prefix=a/",
			"--dst-prefix=b/", "-m", "--first-parent", "--format=", sha).Output()
		if err != nil {
			t.Fatalf("git show %s: %v", sha, err)
		}
		if len(out) == 0 {
			continue
		}
		n++
		// every hit, not the printed block: Write stops at MaxShown (review 2026-12-20)
		for _, h := range Classify(strings.NewReader(string(out) + "\n")).Hits {
			if h.Rule == "doubt" && h.Path == "" {
				t.Errorf("commit %.8s: %s", sha, h)
			}
		}
	}
	t.Logf("replayed %d commits", n)
	if _, o := run("diff --git a/src/a.go b/src/a.go\ndiff --git a/lib/b c.js b/lib/b c.js\ndiff --git a/x.sh b/x.sh\n"); o != "door: two-way\n  3 file(s); no data, outside-call or security change\n" {
		t.Errorf("header-only form: %q", o)
	}
}

// The untrusted-input step (t-c390 C15): mutated diffs never panic, and the output is always one of the two block shapes.
func TestMalformedNeverPanics(t *testing.T) {
	seeds := []string{diff("a.go", "x", "y"), diff("tools/up.sh", "curl x"), "diff --git a/a b/a\nnew file mode 100644\n",
		"diff --git a/a.go b/a.go\n--- a/a.go\n+++ b/a.go\n@@ -1,2 +1 @@\n-x\n-y\n+z\n\\ No newline at end of file\n"}
	junk := []string{"garbage", "+curl evil", "diff --cc x", "@@ -1 +1 @@", "\x00", "+++ b/x", "diff --git a/ b/", "\r", "Binary files a/x and b/x differ"}
	rnd := rand.New(rand.NewSource(1))
	for i := 0; i < 500; i++ {
		s := []byte(seeds[rnd.Intn(len(seeds))])
		switch rnd.Intn(4) {
		case 0:
			if len(s) > 0 {
				k := rnd.Intn(len(s))
				s = append(s[:k:k], s[k+1:]...)
			}
		case 1:
			ls := strings.Split(string(s), "\n")
			k := rnd.Intn(len(ls))
			ls = append(ls[:k], append([]string{junk[rnd.Intn(len(junk))]}, ls[k:]...)...)
			s = []byte(strings.Join(ls, "\n"))
		case 2:
			s = []byte(strings.ReplaceAll(string(s), "\n", "\r\n"))
		case 3:
			k := rnd.Intn(len(s) + 1)
			s = append(s[:k:k], append([]byte{0}, s[k:]...)...)
		}
		_, out := run(string(s))
		ls := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
		okTwo := ls[0] == "door: two-way" && len(ls) == 2 && strings.HasSuffix(ls[1], " file(s); no data, outside-call or security change")
		okOne := ls[0] == "door: one-way" && len(ls) >= 2
		for _, l := range ls[1:] {
			okOne = okOne && strings.HasPrefix(l, "  ")
		}
		if !okTwo && !okOne {
			t.Fatalf("case %d %q: bad block %q", i, s, out)
		}
	}
}

// t-c390: an early stop drains its input, so `printf … | canon-go door` under pipefail keeps exit 0 (SIGPIPE would read as no door).
func TestEarlyStopDrains(t *testing.T) {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	go func() {
		_, err := pw.Write([]byte("garbage\n" + strings.Repeat("x", 1<<20) + "\n"))
		pw.Close()
		done <- err
	}()
	if r := Classify(pr); !r.OneWay || r.Hits[0].Why != "cannot read diff line 1" {
		t.Fatalf("garbage: %+v", r)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Errorf("the writer failed: %v", err)
		}
	case <-time.After(5 * time.Second):
		pr.Close()
		t.Error("the writer is still blocked: Classify stopped without draining its input")
	}
}

// break-it 2026-12-20: a line past the scanner's 16 MiB cap is doubt, and the rest is still drained (no SIGPIPE for the writer).
func TestOverlongLineDrains(t *testing.T) {
	pr, pw := io.Pipe()
	done := make(chan error, 1)
	go func() {
		_, err := pw.Write([]byte("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,2 @@\n+" + strings.Repeat("x", 17<<20) + "\n+y\n" + strings.Repeat("z", 1<<20)))
		pw.Close()
		done <- err
	}()
	if r := Classify(pr); !r.OneWay || r.Hits[0].String() != "doubt: cannot read the diff" {
		t.Fatalf("overlong line: %+v", r.Hits)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Errorf("the writer failed: %v", err)
		}
	case <-time.After(10 * time.Second):
		pr.Close()
		t.Error("the writer is still blocked: the read error path did not drain")
	}
}

// mutation sweep 2026-12-20: deleted/binary are per file, so a deletion never carries into the next file's binary doubt.
func TestFlagsResetPerFile(t *testing.T) {
	in := "diff --git a/db/x.sql b/db/x.sql\ndeleted file mode 100644\nindex 1..0\n" +
		"diff --git a/y.bin b/y.bin\nindex 1..2 100644\nBinary files a/y.bin and b/y.bin differ\n"
	if _, out := run(in); out != "door: one-way\n  data: db/x.sql a .sql file (deleted)\n  doubt: y.bin a binary file, content unread\n" {
		t.Errorf("per-file flags: %q", out)
	}
}
