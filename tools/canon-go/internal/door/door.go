// Package door classifies a change as a one-way or two-way door from its diff alone (t-7932): one-way when it writes data, calls an
// outside service or touches security; two-way otherwise. It reads only `git diff -U0` output (never plan or ticket prose, never an
// agent's judgment), like `sprint suggest-tier`. Doubt is one-way: structural risk may only reduce gates when it is proven.
package door

import (
	"bufio"
	"fmt"
	"io"
	"path"
	"strconv"
	"strings"
)

// Hit is one reason a change is one-way: the rule family, the path, the new-side line (0 for a path rule) and what matched.
type Hit struct {
	Rule string // data | outside-call | security | doubt
	Path string
	Line int
	Why  string
}

// Result is a diff's door: OneWay with its hits, or two-way over Files files.
type Result struct {
	OneWay bool
	Hits   []Hit
	Files  int
}

// MaxShown is how many hit lines Write prints before "… and <n> more".
const MaxShown = 10

var dataPaths = []string{".sql", ".prisma"}

var dataLines = []string{"os.Remove", "RemoveAll", "rm -rf", "rmdir", "Remove-Item"}

var sqlWords = []string{"DROP TABLE", "ALTER TABLE", "DELETE FROM", "TRUNCATE"}

var outsideLines = []string{"http.Get", "http.Post", "http.NewRequest", "fetch(", "axios", "requests.", "urllib", "curl ", "wget ",
	"gh api", "gh pr ", "gh release", "gh issue", "git push", "npm publish", "Invoke-WebRequest"}

var securityWords = []string{"auth", "secret", "credential", "token", "permission", "crypto", "session"}

// isTest is suggest-tier's _st_is_test (tools/sprint): a test source file.
func isTest(p string) bool {
	for _, pre := range []string{"tests/", "test/", "spec/", "__tests__/"} {
		if strings.HasPrefix(p, pre) {
			return true
		}
	}
	for _, seg := range []string{"/tests/", "/test/", "/spec/", "/__tests__/"} {
		if strings.Contains(p, seg) {
			return true
		}
	}
	b := path.Base(p)
	for _, s := range []string{".test.", ".spec.", "_test.", "Test.", "Tests."} {
		if strings.Contains(b, s) {
			return true
		}
	}
	return strings.HasPrefix(b, "test_") || strings.HasSuffix(b, "_spec.rb")
}

// isDoc: a doc file never hits a rule (acceptance.md criterion 2).
func isDoc(p string) bool {
	if strings.HasSuffix(p, ".md") || strings.HasSuffix(p, ".txt") {
		return true
	}
	return strings.HasPrefix(p, "docs/") || strings.Contains(p, "/docs/")
}

func pathHit(p string) (Hit, bool) {
	lp := strings.ToLower(p)
	segs := strings.Split(lp, "/")
	for _, s := range segs[:len(segs)-1] {
		if s == "migrations" || s == "migrate" {
			return Hit{"data", p, 0, "a migration"}, true
		}
	}
	b := segs[len(segs)-1]
	for _, ext := range dataPaths {
		if strings.HasSuffix(b, ext) {
			return Hit{"data", p, 0, "a " + ext + " file"}, true
		}
	}
	if strings.HasPrefix(b, "schema.") {
		return Hit{"data", p, 0, "a schema file"}, true
	}
	if strings.HasPrefix(lp, ".github/workflows/") {
		return Hit{"security", p, 0, "a CI workflow"}, true
	}
	for _, s := range segs {
		for _, w := range securityWords {
			if strings.Contains(s, w) {
				return Hit{"security", p, 0, "the path names " + w}, true
			}
		}
	}
	return Hit{}, false
}

func lineHit(p string, n int, l string) (Hit, bool) {
	up := strings.ToUpper(l)
	for _, w := range sqlWords {
		if strings.Contains(up, w) {
			return Hit{"data", p, n, w}, true
		}
	}
	for _, w := range dataLines {
		if strings.Contains(l, w) {
			return Hit{"data", p, n, w}, true
		}
	}
	for _, w := range outsideLines {
		if strings.Contains(l, w) {
			return Hit{"outside-call", p, n, strings.TrimSpace(w)}, true
		}
	}
	return Hit{}, false
}

// Classify reads a unified diff (`git diff -U0`, any number of files) and returns its door. A read error is one-way doubt.
func Classify(r io.Reader) Result {
	var res Result
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	cur, skip, line, head := "", true, 0, false // head: between "diff --git" and the first @@, where ---/+++ are file names, not lines
	seen := map[string]bool{}
	for sc.Scan() {
		l := sc.Text()
		switch {
		case strings.HasPrefix(l, "diff --git "):
			cur, skip, line, head = "", true, 0, true
		case head && strings.HasPrefix(l, "+++ "):
			cur = strings.TrimPrefix(strings.TrimPrefix(l, "+++ "), "b/")
			if cur == "/dev/null" { // a deleted file: removing code adds nothing; its path was named on the --- line
				cur = ""
				continue
			}
			if !seen[cur] {
				seen[cur] = true
				res.Files++
			}
			skip = isTest(cur) || isDoc(cur)
			if !skip {
				if h, ok := pathHit(cur); ok {
					res.Hits = append(res.Hits, h)
				}
			}
		case head && strings.HasPrefix(l, "--- "):
			if p := strings.TrimPrefix(l, "--- "); p != "/dev/null" {
				p = strings.TrimPrefix(p, "a/")
				if !seen[p] {
					seen[p] = true
					res.Files++
				}
			}
		case strings.HasPrefix(l, "@@ "):
			line, head = hunkStart(l), false
		case strings.HasPrefix(l, "+") && cur != "":
			if !skip {
				if h, ok := lineHit(cur, line, l[1:]); ok {
					res.Hits = append(res.Hits, h)
				}
			}
			line++
		case strings.HasPrefix(l, " ") && cur != "":
			line++
		}
	}
	if err := sc.Err(); err != nil {
		return Result{OneWay: true, Hits: []Hit{{Rule: "doubt", Why: "cannot read the diff"}}, Files: res.Files}
	}
	res.OneWay = len(res.Hits) > 0
	return res
}

// hunkStart is the new-side start line of "@@ -a,b +c,d @@".
func hunkStart(l string) int {
	f := strings.Fields(l)
	if len(f) < 3 || !strings.HasPrefix(f[2], "+") {
		return 0
	}
	n, _ := strconv.Atoi(strings.SplitN(f[2][1:], ",", 2)[0])
	return n
}

// Write prints the block `sprint door` and `sprint complete` show: `door: one-way|two-way`, then the hit lines or the file count.
func Write(w io.Writer, r Result) {
	if !r.OneWay {
		fmt.Fprintf(w, "door: two-way\n  %d file(s); no data, outside-call or security change\n", r.Files)
		return
	}
	fmt.Fprintln(w, "door: one-way")
	for i, h := range r.Hits {
		if i == MaxShown {
			fmt.Fprintf(w, "  … and %d more\n", len(r.Hits)-MaxShown)
			break
		}
		fmt.Fprintln(w, "  "+h.String())
	}
}

// String is a hit's line without the indent: `<rule>: <path>[:<line>] <why>`, or `doubt: <why>`.
func (h Hit) String() string {
	if h.Rule == "doubt" {
		return "doubt: " + h.Why
	}
	loc := h.Path
	if h.Line > 0 {
		loc += ":" + strconv.Itoa(h.Line)
	}
	return h.Rule + ": " + loc + " " + h.Why
}
