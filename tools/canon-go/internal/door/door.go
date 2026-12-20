// Package door classifies a change as a one-way or two-way door from its diff alone (t-7932): one-way when it writes data, calls an
// outside service or touches security; two-way otherwise. It reads only `git diff -U0` output (never plan or ticket prose, never an
// agent's judgment), like `sprint suggest-tier`. Doubt is one-way: structural risk may only reduce gates when it is proven.
package door

import (
	"bufio"
	"fmt"
	"io"
	"path"
	"regexp"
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

// securityWords match as substrings of a path segment, so a run-together name (authhandler.go, tokenstore.go) still hits. No
// "session": it named the board's terminal sessions far more than login ones (t-6e70, the user's call).
var securityWords = []string{"auth", "secret", "credential", "token", "permission", "crypto"}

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
		if w == "fetch(" && sameOriginFetches(p, l) {
			continue
		}
		if strings.Contains(l, w) {
			return Hit{"outside-call", p, n, strings.TrimSpace(w)}, true
		}
	}
	return Hit{}, false
}

// sameOriginFetches: p is a JS or TS file and every fetch( on line l is the bare global called with one quoted
// '/api/...' literal as its whole URL, a call to the page's own server (t-6e70). Anything else is doubt: a variable URL, another
// origin ('//host', '/\host'), a member or longer name (client.fetch, gitlab. fetch, $c->fetch, prefetch), a fetch( that starts
// the line (it may continue 'gitlab.' above), a literal followed by more than ) , or +, or a non-JS file.
func sameOriginFetches(p, l string) bool {
	if !jsFile(p) {
		return false
	}
	parts := strings.Split(l, "fetch(") // no fetch( leaves the loop empty (true); lineHit's Contains then finds nothing
	for i := range parts[1:] {
		if !callStart(parts[i]) || !apiLiteral(parts[i+1]) { // a literal holding fetch( never closes in its part: doubt
			return false
		}
	}
	return true
}

// fetchWord: the word fetch (not prefetch or fetchData) not directly followed by "(": an import, a parameter, an assignment,
// fetch?., fetch.call, ['fetch'] or a line break, anything that may rebind fetch or call it unseen (t-6e70: an allowlist,
// since each list of rebinding shapes leaked another). withBlock and baseElement change what a bare fetch or a relative URL
// means. One such added line voids every same-origin fetch( in the diff.
var (
	fetchWord   = regexp.MustCompile(`(^|[^\w$])fetch($|[^\w$(])`)
	withBlock   = regexp.MustCompile(`(^|[^\w$.])with\s*\(`)
	baseElement = regexp.MustCompile(`(?i)<base[\s>/]` + "|['\"`]base['\"`]")
)

// voidsFetch: line l of file p changes fetch's context (see fetchWord). The words count only in a JS or TS file's code: a line
// that is wholly a comment (// …, or * / /* … with no */) is skipped; a <base> counts in any file (HTML moves JS's URLs).
func voidsFetch(p, l string) bool {
	if baseElement.MatchString(l) {
		return true
	}
	if !jsFile(p) {
		return false
	}
	t := strings.TrimSpace(l)
	if strings.HasPrefix(t, "//") || (strings.HasPrefix(t, "*") || strings.HasPrefix(t, "/*")) && !strings.Contains(t, "*/") {
		return false
	}
	return fetchWord.MatchString(l) || withBlock.MatchString(l)
}

func jsFile(p string) bool {
	switch path.Ext(strings.ToLower(p)) {
	case ".js", ".mjs", ".cjs", ".jsx", ".ts", ".mts", ".cts", ".tsx": // not HTML or a template: an entity (&#46;) or a component
		// method (Vue's fetch) can stand before or behind a bare-looking fetch(
		return true
	}
	return false
}

// callStart: the text before a fetch( ends, after spaces, where an expression starts: one of ( [ { , ; = ! & | + ?, a lone ':',
// an arrow '=>', or the word await or return. The line's start is not one (see sameOriginFetches).
func callStart(before string) bool {
	b := strings.TrimRight(before, " \t")
	switch {
	case b == "":
		return false
	case strings.HasSuffix(b, "=>"):
		return true
	case strings.HasSuffix(b, "::"):
		return false
	}
	for _, kw := range []string{"await", "return"} {
		if strings.HasSuffix(b, kw) {
			return !nameByte(b[:len(b)-len(kw)])
		}
	}
	return strings.ContainsRune("([{,;=!&|+?:", rune(b[len(b)-1]))
}

// nameByte: s ends in a byte that continues a name or member access (a letter, digit, _, $, '.', '#' or any non-ASCII byte).
func nameByte(s string) bool {
	if s == "" {
		return false
	}
	c := s[len(s)-1]
	return c >= 0x80 || c == '_' || c == '$' || c == '.' || c == '#' || '0' <= c && c <= '9' || 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z'
}

// apiLiteral: rest (the text after fetch() opens with a quote, then /api/, and the literal closes on this line followed, after
// spaces, by ) , or +: the literal is the whole URL or its start.
func apiLiteral(rest string) bool {
	if rest == "" || !strings.ContainsRune("'\"`", rune(rest[0])) || !strings.HasPrefix(rest[1:], "/api/") {
		return false
	}
	q := rest[0]
	for k := 1; k < len(rest); k++ {
		switch rest[k] {
		case '\\':
			k++
		case q:
			after := strings.TrimLeft(rest[k+1:], " \t")
			return after != "" && strings.ContainsRune("),+", rune(after[0]))
		}
	}
	return false
}

// Classify reads a unified diff (`git diff -U0`, any number of files) and returns its door. A read error is one-way doubt.
// Each file's name comes from its header: `diff --git a/<old> b/<new>`, then `rename to`, `+++ b/<new>` or a deletion when present.
// Git writes no ---/+++ for a hunkless entry (a pure rename, a new empty file, a binary or mode change), so the `diff --git` line
// alone must name it; the header is settled at the file's first @@ or at the next file (t-7932 review).
func Classify(r io.Reader) Result {
	var res Result
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	cur, skip, line, head := "", true, 0, false // head: inside a file's header, where ---/+++ are names, not lines
	pend, deleted := "", false
	var spared []Hit // same-origin fetch( lines, one-way after all when the diff also changes fetch's context (voided)
	voided := false
	settle := func() {
		if !head {
			return
		}
		head = false
		res.Files++
		if pend == "?" { // a header whose name cannot be read is doubt, never a skipped file (security review 2026-11-30)
			res.Hits = append(res.Hits, Hit{Rule: "doubt", Why: "cannot read a file name in the diff"})
			cur, skip = "", true
			return
		}
		cur = pend
		skip = isTest(cur) || isDoc(cur)
		if !skip {
			// a deleted path hits its path rule too: removing a migration, an auth file or a CI workflow is not cheap to undo
			// (evaluator, t-7932); its hunk holds only removed lines, which no line rule reads
			if h, ok := pathHit(cur); ok {
				if deleted {
					h.Why += " (deleted)"
				}
				res.Hits = append(res.Hits, h)
			}
		}
	}
	for sc.Scan() {
		l := sc.Text()
		switch {
		case strings.HasPrefix(l, "diff --git "):
			settle()
			cur, skip, line, head, deleted = "", true, 0, true, false
			pend = gitHeaderPath(l)
		case head && strings.HasPrefix(l, "deleted file mode"):
			deleted = true
		case head && strings.HasPrefix(l, "rename to "):
			pend = unquote(strings.TrimPrefix(l, "rename to "), "")
		case head && strings.HasPrefix(l, "+++ "):
			if p := strings.TrimSuffix(strings.TrimPrefix(l, "+++ "), "\t"); p == "/dev/null" { // git ends a name holding a space with a tab
				deleted = true
			} else {
				pend = unquote(p, "b/")
			}
		case head && strings.HasPrefix(l, "--- "):
		case strings.HasPrefix(l, "@@ "):
			settle()
			line = hunkStart(l)
		case head:
		case strings.HasPrefix(l, "+") && cur != "":
			if !skip {
				if h, ok := lineHit(cur, line, l[1:]); ok {
					res.Hits = append(res.Hits, h)
				} else if strings.Contains(l, "fetch(") { // a fetch( no rule hit was spared as same-origin
					spared = append(spared, Hit{"outside-call", cur, line, "fetch("})
				}
			}
			if voidsFetch(cur, l[1:]) { // a test or doc file voids too: a test's fetch mock, a served docs/ page's <base>
				voided = true
			}
			line++
		case strings.HasPrefix(l, " ") && cur != "":
			line++
		}
	}
	settle()
	if voided {
		res.Hits = append(res.Hits, spared...)
	}
	if err := sc.Err(); err != nil {
		return Result{OneWay: true, Hits: []Hit{{Rule: "doubt", Why: "cannot read the diff"}}, Files: res.Files}
	}
	res.OneWay = len(res.Hits) > 0
	return res
}

// gitHeaderPath is the new path of `diff --git a/<old> b/<new>`: the text after the last " b/", or git's C-quoted form
// (`"b/caf\303\251.go"`, core.quotePath) unquoted. A path holding " b/" itself is named again by rename to / +++ when git writes
// them. "?" when no name can be read: the caller makes it doubt.
func gitHeaderPath(l string) string {
	if strings.HasSuffix(l, `"`) {
		if i := strings.LastIndex(l, ` "b/`); i >= 0 {
			return unquote(l[i+1:], "b/")
		}
		return "?"
	}
	if i := strings.LastIndex(l, " b/"); i >= 0 {
		return l[i+3:]
	}
	return "?"
}

// unquote is a header path as git wrote it: a C-quoted one ("…" with \ooo, \t, \", \\) decoded, then <prefix> cut. A quoted
// path that does not decode, or lacks <prefix>, is "?" (doubt).
func unquote(p, prefix string) string {
	if strings.HasPrefix(p, `"`) {
		u, err := strconv.Unquote(p)
		if err != nil {
			return "?"
		}
		p = u
	}
	if prefix != "" {
		if !strings.HasPrefix(p, prefix) {
			return "?"
		}
		p = p[len(prefix):]
	}
	if p == "" {
		return "?"
	}
	return p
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
