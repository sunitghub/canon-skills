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
	"unicode"
	"unicode/utf8"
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

var dataLines = []string{"os.Remove", "RemoveAll", "rm -rf", "rmdir", "Remove-Item", "Truncate(", "truncate -s"}

var sqlWords = []string{"DROP TABLE", "ALTER TABLE", "DELETE FROM"}

// truncateRe is SQL's TRUNCATE (t-c390): upper case anywhere, as before; lower case only before a name, quote or placeholder, so
// `class="truncate"` and Go's `truncated` read two-way. A class list (`"truncate text-sm"`) still hits: a kept false one-way.
var truncateRe = regexp.MustCompile("TRUNCATE|(?i:\\btruncate\\s+(?:table\\s+)?[\"'`\\w%$\\[{:@?])")

var outsideLines = []string{"http.Get", "http.Post", "http.Head", "http.NewRequest", "http.DefaultClient", "http.Client{", "client.Get(",
	"client.Post(", "client.Do(", "fetch(", "useFetch", "axios", "requests.", "httpx.", "urllib", "sendBeacon", "WebSocket",
	"XMLHttpRequest", "curl ", "curl\t", "wget ", "wget\t", "gh api", "gh pr ", "gh release", "gh issue", "git push", "npm publish",
	"Invoke-WebRequest", "Invoke-RestMethod"}

// fetchRe is a fetch call that does not spell `fetch(` (t-c390): a tagged template (fetch`…`, not a `fetch` quoted in a comment), a space or comment before the paren, `?.(`, `.call/.apply/.bind`,
// a bracketed 'fetch', or a fetch ending the line in a value place (`x = a.fetch` with its `(` on the next line).
var fetchRe = regexp.MustCompile("(?:^|[^`])" + `fetch(?:\s|/\*.*?\*/)*` + "`" + `|fetch(?:\s|/\*.*?\*/)+\(|fetch\s*\?\.\s*\(|fetch\s*\.\s*(?:call|apply|bind)\b|\[\s*['"` + "`" +
	`]fetch['"` + "`" + `]\s*\]|(?:^|[.=(,:?])\s*fetch\s*;?\s*$`)

// globalRe opens a computed name on the page's global (`window[k]`, and `self[k]` in web files): unless k is one plain quoted name
// (literalKeyRe), the name can spell fetch from pieces (`window['fe'+'tch']`) and no word rule can read it.
var (
	globalRe     = regexp.MustCompile(`\b(?:window|globalThis)\s*\[`)
	selfRe       = regexp.MustCompile(`(?:^|[^.\w$])self\s*\[`)
	literalKeyRe = regexp.MustCompile(`^\s*(?:'[A-Za-z0-9_$-]*'|"[A-Za-z0-9_$-]*"|` + "`[A-Za-z0-9_$-]*`" + `)\s*\]`)
)

// escapeRe is an ASCII letter written as an escape (`\u0066etch`, `\u{66}`, `\x66`): a name the word rules cannot read.
var escapeRe = regexp.MustCompile(`(?i)\\u00(?:4[1-9a-f]|5[0-9a]|6[1-9a-f]|7[0-9a])|\\u\{0*(?:4[1-9a-f]|5[0-9a]|6[1-9a-f]|7[0-9a])\}|\\x(?:4[1-9a-f]|5[0-9a]|6[1-9a-f]|7[0-9a])`)

var hunkRe = regexp.MustCompile(`^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@`)

// securityWords match as substrings of a path segment, so a run-together name (authhandler.go, tokenstore.go) still hits. No
// "session": it named the board's terminal sessions far more than login ones (t-6e70, the user's call).
var securityWords = []string{"auth", "secret", "credential", "token", "permission", "crypto", "password"}

var ciPrefixes = []string{".github/workflows/", ".github/actions/", ".circleci/"}

var imageExts = []string{".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".bmp"}

var webExts = []string{".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".html", ".vue", ".svelte"}

var proxyFiles = []string{"vite.config.", "webpack.config.", "next.config.", "nuxt.config."}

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

// isDoc: a doc file's lines hit no line rule; its path still hits path rules (t-c390). A docs/ folder is no exemption: code there is code.
func isDoc(p string) bool {
	return strings.HasSuffix(p, ".md") || strings.HasSuffix(p, ".txt")
}

func hasPrefixAny(s string, list []string) bool {
	for _, x := range list {
		if strings.HasPrefix(s, x) {
			return true
		}
	}
	return false
}

func hasSuffixAny(s string, list []string) bool {
	for _, x := range list {
		if strings.HasSuffix(s, x) {
			return true
		}
	}
	return false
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
	if hasPrefixAny(lp, ciPrefixes) || lp == ".gitlab-ci.yml" {
		return Hit{"security", p, 0, "a CI workflow"}, true
	}
	if strings.HasPrefix(b, ".env") {
		return Hit{"security", p, 0, "an env file"}, true
	}
	if strings.HasSuffix(b, ".key") || strings.HasSuffix(b, ".pem") {
		return Hit{"security", p, 0, "a key file"}, true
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

// computedGlobal: a `window[` / `globalThis[` (or, in a web file, `self[`) whose key is not one plain quoted name.
func computedGlobal(p, l string) bool {
	locs := globalRe.FindAllStringIndex(l, -1)
	if hasSuffixAny(strings.ToLower(p), webExts) {
		locs = append(locs, selfRe.FindAllStringIndex(l, -1)...)
	}
	for _, m := range locs {
		if !literalKeyRe.MatchString(l[m[1]:]) {
			return true
		}
	}
	return false
}

func lineHit(p string, n int, l string) (Hit, bool) {
	up := strings.ToUpper(l)
	for _, w := range sqlWords {
		if strings.Contains(up, w) {
			return Hit{"data", p, n, w}, true
		}
	}
	if truncateRe.MatchString(l) {
		return Hit{"data", p, n, "TRUNCATE"}, true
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
	if fetchRe.MatchString(l) {
		return Hit{"outside-call", p, n, "fetch"}, true
	}
	if computedGlobal(p, l) {
		return Hit{"outside-call", p, n, "a computed global name"}, true
	}
	if b := path.Base(p); b == "setupProxy.js" || hasPrefixAny(b, proxyFiles) {
		if strings.Contains(l, "proxy") || strings.Contains(l, "target:") {
			return Hit{"outside-call", p, n, "a dev-server proxy"}, true
		}
	}
	if escapeRe.MatchString(l) {
		return Hit{"doubt", p, n, "an ASCII letter written as an escape"}, true
	}
	return Hit{}, false
}

// header lines git writes between `diff --git` and the first @@ that name nothing the door reads
var headerLines = []string{"index ", "old mode ", "new mode ", "new file mode ", "similarity index ", "dissimilarity index ", "copy from "}

// Classify reads a unified diff (`git diff -U0`, any number of files) and returns its door. It fails closed (t-c390): two-way only
// when every line is a git diff form valid where it stands — outside a file only `diff --git` (or a blank line); in a header only
// git's header lines; in a hunk only +/-/space/`\` lines within the @@ counts; after a hunk only @@, `\` or the next file. The
// first other line stops the read as doubt, and so do empty input and a read error.
// Each file's name comes from its header: `diff --git a/<old> b/<new>`, then `rename to`, `copy to`, `+++ b/<new>` or a deletion when
// present. Git writes no ---/+++ for a hunkless entry (a pure rename, a new empty file, a binary or mode change), so the `diff --git`
// line alone must name it; the header is settled at the file's first @@ or at the next file (t-7932 review).
func Classify(r io.Reader) Result {
	const (
		outside = iota
		header
		hunk
		after
	)
	var res Result
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
	state, n, line, oldLeft, newLeft := outside, 0, 0, 0, 0
	cur, skip, sawFile, marked := "", true, false, false // marked: the header has ---/+++, which git writes only before a hunk
	pend, from, deleted, binary := "", "", false, false
	settle := func() {
		if state != header {
			return
		}
		res.Files++
		if pend == "?" { // a header whose name cannot be read is doubt, never a skipped file (security review 2026-11-30)
			res.Hits = append(res.Hits, Hit{Rule: "doubt", Why: "cannot read a file name in the diff"})
			cur, skip = "", true
			return
		}
		cur = pend
		skip = isTest(cur) || isDoc(cur)
		// path rules run on every file, tests and docs too (t-c390). A deleted path hits too: removing a migration, an auth file or a
		// CI workflow is not cheap to undo (evaluator, t-7932); its hunk holds only removed lines, which no line rule reads
		if h, ok := pathHit(cur); ok {
			if deleted {
				h.Why += " (deleted)"
			}
			res.Hits = append(res.Hits, h)
		}
		// a rename reads its old path too: moving a workflow out of .github/workflows/ removes it (t-c390, P-103)
		if from != "" && from != cur {
			if h, ok := pathHit(from); ok {
				h.Why += " (renamed away)"
				res.Hits = append(res.Hits, h)
			}
		}
		// a binary is doubt in a test or doc file too: its content is unread either way (the user's call, t-c390)
		if binary && !deleted && !hasSuffixAny(strings.ToLower(cur), imageExts) {
			res.Hits = append(res.Hits, Hit{"doubt", cur, 0, "a binary file, content unread"})
		}
	}
	startHunk := func(l string) bool {
		m := hunkRe.FindStringSubmatch(l)
		if m == nil {
			return false
		}
		count := func(s string) int {
			if s == "" {
				return 1
			}
			v, _ := strconv.Atoi(s)
			return v
		}
		line, _ = strconv.Atoi(m[3])
		oldLeft, newLeft = count(m[2]), count(m[4])
		state = hunk
		if oldLeft == 0 && newLeft == 0 {
			state = after
		}
		return true
	}
	ok := true
	for ok && sc.Scan() {
		n++
		l := sc.Text()
		if l == "" && state != hunk {
			continue
		}
		if strings.HasPrefix(l, "diff --git ") && state != hunk {
			if state == header && marked { // ---/+++ then no @@: a cut or forged diff
				ok = false
				break
			}
			settle()
			state, sawFile, marked = header, true, false
			cur, skip, line, deleted, binary, from = "", true, 0, false, false, ""
			pend = gitHeaderPath(l)
			continue
		}
		switch state {
		case outside:
			ok = false
		case header:
			switch {
			case strings.HasPrefix(l, "deleted file mode "):
				deleted = true
			case hasPrefixAny(l, headerLines):
			case strings.HasPrefix(l, "rename from "):
				from = unquote(strings.TrimPrefix(l, "rename from "), "")
			case strings.HasPrefix(l, "rename to "):
				pend = unquote(strings.TrimPrefix(l, "rename to "), "")
			case strings.HasPrefix(l, "copy to "):
				pend = unquote(strings.TrimPrefix(l, "copy to "), "")
			case strings.HasPrefix(l, "Binary files ") && strings.HasSuffix(l, " differ"):
				binary = true
			case strings.HasPrefix(l, "--- "):
				marked = true
			case strings.HasPrefix(l, "+++ "):
				marked = true
				if p := strings.TrimSuffix(strings.TrimPrefix(l, "+++ "), "\t"); p == "/dev/null" { // git ends a name holding a space with a tab
					deleted = true
				} else {
					pend = unquote(p, "b/")
				}
			case strings.HasPrefix(l, "@@ "):
				settle()
				ok = startHunk(l)
			default:
				ok = false
			}
		case hunk:
			switch {
			case strings.HasPrefix(l, "+") && newLeft > 0:
				if !skip && cur != "" {
					if h, hit := lineHit(cur, line, l[1:]); hit {
						res.Hits = append(res.Hits, h)
					}
				}
				newLeft--
				line++
			case strings.HasPrefix(l, "-") && oldLeft > 0:
				oldLeft--
			case strings.HasPrefix(l, " ") && oldLeft > 0 && newLeft > 0:
				oldLeft--
				newLeft--
				line++
			case strings.HasPrefix(l, `\`):
			default:
				ok = false
			}
			if ok && oldLeft == 0 && newLeft == 0 {
				state = after
			}
		case after:
			switch {
			case strings.HasPrefix(l, "@@ "):
				ok = startHunk(l)
			case strings.HasPrefix(l, `\`):
			default:
				ok = false
			}
		}
	}
	// a doubt goes first: callers read only the first hit line, and Write caps the rest at MaxShown
	stop := func(why string) {
		res.Hits = append([]Hit{{Rule: "doubt", Why: why}}, res.Hits...)
		io.Copy(io.Discard, r) // drain the rest: a writer piping into `canon-go door` must not die of SIGPIPE (pipefail would lose the doubt)
	}
	if err := sc.Err(); err != nil {
		stop("cannot read the diff")
		return Result{OneWay: true, Hits: res.Hits[:1], Files: res.Files}
	}
	switch {
	case !ok: // the first unreadable line stops the read: nothing after it is trusted, and its file is not settled
		stop("cannot read diff line " + strconv.Itoa(n))
	case state == hunk: // input ended with lines the @@ counts still owe: a cut diff
		stop("the diff ends inside a hunk")
	case state == header && marked:
		stop("the diff ends after a file header")
	default:
		settle()
		if !sawFile {
			res.Hits = append(res.Hits, Hit{Rule: "doubt", Why: "an empty diff"})
		}
	}
	res.OneWay = len(res.Hits) > 0
	return res
}

// gitHeaderPath is the new path of `diff --git a/<old> b/<new>`: git's C-quoted form (`"b/caf\303\251.go"`, core.quotePath)
// unquoted, else the second of two equal halves (`a/X b/X`, so a name holding " b/" is still split right, t-c390), else the text after
// the only " b/". A rename's halves differ; its `rename to` names it again. "?" when no name can be read: the caller makes it doubt.
func gitHeaderPath(l string) string {
	rest := strings.TrimPrefix(l, "diff --git ")
	if strings.HasSuffix(rest, `"`) {
		if i := strings.LastIndex(rest, ` "b/`); i >= 0 {
			return unquote(rest[i+1:], "b/")
		}
		return "?"
	}
	if k := len(rest) - 5; k >= 0 && k%2 == 0 {
		x := k / 2
		if strings.HasPrefix(rest, "a/") && rest[2+x:5+x] == " b/" && rest[2:2+x] == rest[5+x:] {
			if x == 0 {
				return "?"
			}
			return rest[5+x:]
		}
	}
	if strings.Count(rest, " b/") == 1 {
		if p := rest[strings.Index(rest, " b/")+3:]; p != "" {
			return p
		}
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
	if h.Rule == "doubt" && h.Path == "" {
		return "doubt: " + h.Why
	}
	loc := shown(h.Path)
	if h.Line > 0 {
		loc += ":" + strconv.Itoa(h.Line)
	}
	return h.Rule + ": " + loc + " " + h.Why
}

// shown is a path as a hit prints it: Go-quoted when it holds a control byte, so a name with a newline can never print a line of its
// own (a forged `door: two-way`, t-c390), under any line splitter.
func shown(p string) string {
	if !utf8.ValidString(p) {
		return strconv.Quote(p)
	}
	for _, r := range p {
		if !unicode.IsPrint(r) && r != ' ' { // control bytes, NEL, U+2028/9: anything a line splitter might break on
			return strconv.Quote(p)
		}
	}
	return p
}
