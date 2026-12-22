package board

import (
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// Prod paths: GET /api/ticket-evidence (the list, and ?check=1) and GET /api/ticket-evidence-file, the ticket viewer's Evidence entry (t-bdba).

type evAnswer struct {
	OK         bool              `json:"ok"`
	Error      string            `json:"error"`
	Files      []evidenceFile    `json:"files"`
	Unreadable []string          `json:"unreadable"`
	More       bool              `json:"more"`
	Verdicts   []evidenceVerdict `json:"verdicts"`
}

func evGet(t *testing.T, target string, hdr ...string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:8423"+target, nil)
	for i := 0; i+1 < len(hdr); i += 2 {
		req.Header.Set(hdr[i], hdr[i+1])
	}
	w := httptest.NewRecorder()
	handle(w, req)
	return w
}

func evJSON(t *testing.T, target string) evAnswer {
	t.Helper()
	w := evGet(t, target)
	var a evAnswer
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &a) != nil {
		t.Fatalf("%s = %d %s", target, w.Code, w.Body)
	}
	return a
}

func evFile(t *testing.T, id, p string) *httptest.ResponseRecorder {
	t.Helper()
	return evGet(t, "/api/ticket-evidence-file?ticket="+id+"&path="+url.QueryEscape(p))
}

// evProject is a throwaway project with one ticket, t-aaaa, and canon's real tools folder for the check.
func evProject(t *testing.T) (root, ev string) {
	t.Helper()
	root = resolvedOrAbs(setupTestProject(t))
	old := toolsDir
	tools, err := filepath.Abs("../../..")
	if err != nil || !exists(filepath.Join(tools, "evidence.sh")) {
		t.Fatalf("canon's tools folder: %s %v", tools, err)
	}
	toolsDir = tools
	t.Cleanup(func() { toolsDir = old })
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: open\ntype: task\n---\n# T\n")
	return root, filepath.Join(root, ".tickets", "t-aaaa", "evidence")
}

func stampLog(sha, exit string) string {
	return "HEAD " + sha + " 2026-12-01T10:00:00Z\n$ true\n# on x; bash 5.2.1\nout <b>x</b>\nexit " + exit + "\n"
}

func treeState(t *testing.T, dir string) string {
	t.Helper()
	var b strings.Builder
	filepath.Walk(dir, func(p string, fi os.FileInfo, err error) error {
		if err == nil && !fi.IsDir() {
			raw, _ := os.ReadFile(p)
			fmt.Fprintf(&b, "%s|%s|%d|%x\n", p, fi.Mode(), fi.ModTime().UnixNano(), raw)
		}
		return nil
	})
	return b.String()
}

func TestTicketEvidenceList(t *testing.T) {
	root, ev := evProject(t)
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.OK || a.Files == nil || len(a.Files) != 0 {
		t.Fatalf("no folder: %+v, want ok and an empty list", a)
	}
	os.MkdirAll(ev, 0o755)
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.OK || len(a.Files) != 0 {
		t.Fatalf("empty folder: %+v", a)
	}
	writeFile(t, filepath.Join(ev, "ok.log"), stampLog(strings.Repeat("a", 40), "0"))
	writeFile(t, filepath.Join(ev, "red.log"), stampLog(strings.Repeat("a", 40), "3"))
	writeFile(t, filepath.Join(ev, "plain.log"), "hello\nexit 0\n")
	writeFile(t, filepath.Join(ev, "history", "ok-1.log"), stampLog(strings.Repeat("b", 40), "0"))
	writeFile(t, filepath.Join(ev, "screenshots", "a.PNG"), "png")
	writeFile(t, filepath.Join(ev, "notes.md"), "x")
	writeFile(t, filepath.Join(ev, "x.svg"), "<svg/>")
	got := map[string]evidenceFile{}
	a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa")
	for _, f := range a.Files {
		got[f.Path] = f
	}
	want := map[string][3]string{ // kind, stamped, exit
		"ok.log": {"log", "2026-12-01T10:00:00Z", "0"}, "red.log": {"log", "2026-12-01T10:00:00Z", "3"}, "plain.log": {"log", "", ""},
		"history/ok-1.log": {"log", "2026-12-01T10:00:00Z", "0"}, "screenshots/a.PNG": {"image", "", ""}, "notes.md": {"other", "", ""}, "x.svg": {"other", "", ""},
	}
	// the keys board-evidence.js reads
	raw := evGet(t, "/api/ticket-evidence?ticket=t-aaaa").Body.String()
	for _, k := range []string{`"path":"ok.log"`, `"kind":"log"`, `"at":"`, `"stamped":"2026-12-01T10:00:00Z"`, `"exit":"3"`, `"more":false`, `"unreadable":`} {
		if !strings.Contains(raw, k) {
			t.Errorf("the list lacks %s: %s", k, raw)
		}
	}
	if len(got) != len(want) || a.More || len(a.Unreadable) != 0 {
		t.Fatalf("list = %+v", a)
	}
	for p, w := range want {
		if f := got[p]; f.Kind != w[0] || f.Stamped != w[1] || f.Exit != w[2] || f.At == "" {
			t.Errorf("%s = %+v, want %v", p, f, w)
		}
	}
	for _, bad := range []string{"", "../t-aaaa", "t-aaaa%2F..", "T-AAAA"} {
		if w := evGet(t, "/api/ticket-evidence?ticket="+bad); w.Code != http.StatusBadRequest {
			t.Errorf("id %q = %d, want 400", bad, w.Code)
		}
	}
	// a file where the folder should be is an error, never "no evidence"
	os.RemoveAll(ev)
	writeFile(t, ev, "x")
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); a.OK || !strings.Contains(a.Error, "not a folder") || strings.Contains(a.Error, root) {
		t.Fatalf("a file in the folder's place: %+v", a)
	}
}

func TestTicketEvidenceFile(t *testing.T) {
	root, ev := evProject(t)
	writeFile(t, filepath.Join(ev, "screenshots", "a.png"), "PNG")
	writeFile(t, filepath.Join(ev, "page.png"), "<html><script>x</script>")
	writeFile(t, filepath.Join(ev, "ok.log"), stampLog("abcdef1", "0"))
	writeFile(t, filepath.Join(ev, "x.svg"), "<svg/>")
	writeFile(t, filepath.Join(ev, "notes.md"), "n")
	writeFile(t, filepath.Join(ev, "dir.png", "in.txt"), "n")
	writeFile(t, filepath.Join(ev, "big.log"), "FIRST\n"+strings.Repeat("x", evidenceLogTail)+"\nLAST\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-bbbb", "evidence", "secret.png"), "SECRET")
	writeFile(t, filepath.Join(root, "secret.log"), "SECRET")
	for p, typ := range map[string]string{"screenshots/a.png": "image/png", "page.png": "image/png", "ok.log": "text/plain; charset=utf-8"} {
		w := evFile(t, "t-aaaa", p)
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != typ || w.Header().Get("X-Content-Type-Options") != "nosniff" {
			t.Errorf("%s = %d %v", p, w.Code, w.Header())
		}
	}
	for ext, typ := range map[string]string{"gif": "image/gif", "jpg": "image/jpeg", "JPEG": "image/jpeg", "webp": "image/webp"} {
		writeFile(t, filepath.Join(ev, "t."+ext), "x")
		if w := evFile(t, "t-aaaa", "t."+ext); w.Code != http.StatusOK || w.Header().Get("Content-Type") != typ {
			t.Errorf("t.%s = %d %s, want %s", ext, w.Code, w.Header().Get("Content-Type"), typ)
		}
	}
	if b := evFile(t, "t-aaaa", "ok.log").Body.String(); b != stampLog("abcdef1", "0") {
		t.Errorf("a small log is served whole, got %q", b)
	}
	if b := evFile(t, "t-aaaa", "big.log").Body.String(); strings.Contains(b, "FIRST") || !strings.HasSuffix(b, "LAST\n") || !strings.HasPrefix(b, "[the first 12 bytes are not shown]\n") {
		t.Errorf("a long log is its end with a note, got %.60q", b)
	}
	for _, p := range []string{"", ".", "/", "..", "x.svg", "notes.md", "dir.png", "missing.png", "../ticket.md", "../../t-bbbb/evidence/secret.png", "screenshots/../screenshots/a.png",
		"./ok.log", "screenshots//a.png", `screenshots\a.png`, "ok.log\x00.png", "ok.log:s.log", filepath.Join(root, "secret.log"), "../../../secret.log"} {
		if w := evFile(t, "t-aaaa", p); w.Code != http.StatusNotFound || strings.Contains(w.Body.String(), "SECRET") {
			t.Errorf("path %q = %d %.40q, want 404", p, w.Code, w.Body)
		}
	}
	// another site's page gets neither route
	for _, target := range []string{"/api/ticket-evidence?ticket=t-aaaa", "/api/ticket-evidence?ticket=t-aaaa&check=1", "/api/ticket-evidence-file?ticket=t-aaaa&path=ok.log"} {
		for _, h := range [][]string{{"Origin", "https://evil.example"}, {"Sec-Fetch-Site", "cross-site"}} {
			if w := evGet(t, target, h...); w.Code != http.StatusForbidden {
				t.Errorf("%s with %v = %d, want 403", target, h, w.Code)
			}
		}
	}
}

func evRepo(t *testing.T, root string) string {
	t.Helper()
	writeFile(t, filepath.Join(root, "a.txt"), "a\n")
	writeFile(t, filepath.Join(root, ".gitignore"), ".tickets/\n")
	runCmd(t, root, "git", "init", "-q", "-b", "main")
	runCmd(t, root, "git", "config", "user.email", "t@t")
	runCmd(t, root, "git", "config", "user.name", "t")
	runCmd(t, root, "git", "add", "a.txt", ".gitignore")
	runCmd(t, root, "git", "commit", "-qm", "one")
	return runGitIn(root, "rev-parse", "HEAD")
}

func verdictsOf(a evAnswer) string {
	var s []string
	for _, v := range a.Verdicts {
		s = append(s, v.Name+"="+v.Kind+"/"+v.Exit)
	}
	return strings.Join(s, " ")
}

func TestTicketEvidenceCheck(t *testing.T) {
	root, ev := evProject(t)
	sha := evRepo(t, root)
	if got := evGet(t, "/api/ticket-evidence?ticket=t-aaaa&check=1").Body.String(); got != `{"ok":true,"verdicts":[]}` {
		t.Fatalf("check with no evidence folder = %s", got)
	}
	t.Setenv("CANON_TICKETS_DIR", t.TempDir()) // the board's own environment never picks the tickets the check reads
	writeFile(t, filepath.Join(ev, "ok.log"), stampLog(sha, "0"))
	writeFile(t, filepath.Join(ev, "red.log"), stampLog(sha, "3"))
	writeFile(t, filepath.Join(ev, "plain.log"), "x\n")
	writeFile(t, filepath.Join(ev, "history", "h.log"), stampLog(sha, "0"))
	writeFile(t, filepath.Join(root, ".tickets", "ACTIVE"), "t-aaaa\n")
	before := treeState(t, root)
	a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1")
	if got := verdictsOf(a); !a.OK || got != "ok.log=fresh/0 plain.log=unstamped/? red.log=fresh/3" {
		t.Fatalf("check at the stamped commit = %q (%+v)", got, a)
	}
	evJSON(t, "/api/ticket-evidence?ticket=t-aaaa")
	evFile(t, "t-aaaa", "ok.log")
	if after := treeState(t, root); after != before {
		t.Fatal("reading the evidence changed the project (or its .git)")
	}
	if got := evGet(t, "/api/ticket-evidence?ticket=t-aaaa&check=1").Body.String(); !strings.Contains(got, `{"name":"ok.log","kind":"fresh","exit":"0"}`) {
		t.Errorf("the verdict's keys = %s", got)
	}
	writeFile(t, filepath.Join(root, "a.txt"), "b\n")
	runCmd(t, root, "git", "commit", "-qam", "two")
	if got := verdictsOf(evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1")); !strings.Contains(got, "ok.log=stale/0") {
		t.Fatalf("after a code change = %q, want stale", got)
	}
}

// A ticket bound to a worktree: its evidence is the worktree's, judged against the worktree's commit.
func TestTicketEvidenceBoundWorktree(t *testing.T) {
	root, ev := evProject(t)
	old := evRepo(t, root)
	wt := filepath.Join(resolvedOrAbs(t.TempDir()), "wt")
	runCmd(t, root, "git", "worktree", "add", "-q", "-b", "work", wt)
	writeFile(t, filepath.Join(wt, "a.txt"), "wt\n")
	runCmd(t, wt, "git", "commit", "-qam", "wt")
	sha := runGitIn(wt, "rev-parse", "HEAD")
	writeFile(t, filepath.Join(wt, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: in_progress\ntype: task\n---\n# T\n")
	writeFile(t, filepath.Join(wt, ".tickets", "t-aaaa", "evidence", "wt.log"), stampLog(sha, "0"))
	writeFile(t, filepath.Join(ev, "main.log"), stampLog(old, "0"))
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); len(a.Files) != 1 || a.Files[0].Path != "main.log" {
		t.Fatalf("not bound = %+v, want the project's", a)
	}
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", ".cockpit-cwd"), wt+"\n")
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); len(a.Files) != 1 || a.Files[0].Path != "wt.log" {
		t.Fatalf("bound list = %+v, want the worktree's", a)
	}
	if got := verdictsOf(evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1")); got != "wt.log=fresh/0" {
		t.Fatalf("bound check = %q", got)
	}
}

// .tickets is gitignored in canon: a worktree has no copy of its ticket. The logs are the project's, judged against the worktree's commit.
func TestTicketEvidenceBoundWorktreeWithoutACopy(t *testing.T) {
	root, ev := evProject(t)
	base := evRepo(t, root)
	wt := filepath.Join(resolvedOrAbs(t.TempDir()), "wt")
	runCmd(t, root, "git", "worktree", "add", "-q", "-b", "work", wt)
	writeFile(t, filepath.Join(wt, "a.txt"), "wt\n")
	runCmd(t, wt, "git", "commit", "-qam", "wt")
	writeFile(t, filepath.Join(ev, "base.log"), stampLog(base, "0"))
	writeFile(t, filepath.Join(ev, "wt.log"), stampLog(runGitIn(wt, "rev-parse", "HEAD"), "0"))
	check := func() string { return verdictsOf(evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1")) }
	if got := check(); got != "base.log=fresh/0 wt.log=stale/0" {
		t.Fatalf("not bound: %q, want the project's commit", got)
	}
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", ".cockpit-cwd"), wt+"\n")
	if got := check(); got != "base.log=stale/0 wt.log=fresh/0" {
		t.Fatalf("bound: %q, want the worktree's commit", got)
	}
}

// Two logs evidence.sh would name alike get no verdict (one's could pass for the other's), and the listing stops at its cap.
func TestTicketEvidenceNamesAndCaps(t *testing.T) {
	root, ev := evProject(t)
	sha := evRepo(t, root)
	writeFile(t, filepath.Join(ev, "a@.log"), stampLog(sha, "1"))
	writeFile(t, filepath.Join(ev, "aé.log"), stampLog(sha, "0"))
	writeFile(t, filepath.Join(ev, "ok.log"), stampLog(sha, "0"))
	if got := verdictsOf(evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1")); got != "ok.log=fresh/0" {
		t.Errorf("verdicts = %q, want only the plain name's", got)
	}
	writeFile(t, filepath.Join(ev, "1/2/3/4/5/six.png"), "x")
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); a.More || len(a.Files) != 4 {
		t.Errorf("five folders deep: %+v", a)
	}
	writeFile(t, filepath.Join(ev, "1/2/3/4/5/6/seven.png"), "x")
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.More || len(a.Files) != 4 {
		t.Errorf("six folders deep: more=%v %d files, want more and 4", a.More, len(a.Files))
	}
	big, _ := os.Create(filepath.Join(ev, "big.png"))
	big.Truncate(evidenceMaxImage + 1)
	big.Close()
	if w := evFile(t, "t-aaaa", "big.png"); w.Code != http.StatusNotFound {
		t.Errorf("an image over the cap = %d", w.Code)
	}
	for i := range evidenceMaxFiles {
		os.Mkdir(filepath.Join(ev, fmt.Sprintf("d%d", i)), 0o755)
	}
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.More {
		t.Error("folders alone never reach the cap")
	}
}

// A check that cannot run says so; it never answers a list a page could read as current.
func TestTicketEvidenceCheckFailures(t *testing.T) {
	_, ev := evProject(t)
	writeFile(t, filepath.Join(ev, "ok.log"), stampLog("abcdef1", "0"))
	check := func() evAnswer { return evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1") }
	if a := check(); a.OK || !strings.Contains(a.Error, "not inside a git repository") || a.Verdicts != nil {
		t.Errorf("no git repository = %+v", a)
	}
	stub := t.TempDir()
	toolsDir = stub
	if a := check(); a.OK || !strings.Contains(a.Error, "missing") {
		t.Errorf("no evidence.sh = %+v", a)
	}
	count := filepath.Join(stub, "runs")
	writeFile(t, filepath.Join(stub, "evidence.sh"), "echo run >> '"+count+"'\nsleep 1\nprintf 'fresh\\t0\\tok.log\\n'\n")
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			if a := check(); verdictsOf(a) != "ok.log=fresh/0" {
				t.Errorf("shared run = %+v", a)
			}
		})
	}
	wg.Wait()
	if b, _ := os.ReadFile(count); strings.Count(string(b), "run") != 1 {
		t.Errorf("four asks at once ran the check %d times, want 1", strings.Count(string(b), "run"))
	}
	writeFile(t, filepath.Join(stub, "evidence.sh"), "echo garbage\n")
	if a := check(); a.OK || a.Error == "" {
		t.Errorf("an unreadable answer = %+v", a)
	}
	was := evidenceCheckTimeout
	evidenceCheckTimeout = 200 * time.Millisecond
	t.Cleanup(func() { evidenceCheckTimeout = was })
	writeFile(t, filepath.Join(stub, "evidence.sh"), "printf 'fresh\\t0\\tok.log\\n'\nsleep 20\n")
	t0 := time.Now()
	if a := check(); a.OK || !strings.Contains(a.Error, "longer than") || time.Since(t0) > 8*time.Second {
		t.Errorf("timeout = %+v after %s", a, time.Since(t0))
	}
	t.Setenv("PATH", t.TempDir())
	if a := check(); a.OK || !strings.Contains(a.Error, "bash") {
		t.Errorf("no bash = %+v", a)
	}
}

// Random hostile paths and log contents: no panic, no 5xx, no byte from outside the folder.
func TestTicketEvidenceFuzz(t *testing.T) {
	root, ev := evProject(t)
	writeFile(t, filepath.Join(root, "secret.log"), "SECRET")
	writeFile(t, filepath.Join(root, ".tickets", "t-bbbb", "evidence", "s.log"), "SECRET")
	rng := rand.New(rand.NewSource(20261222))
	bits := []string{"..", "/", "\\", ".", "ok.log", "secret.log", "t-bbbb", "evidence", "s.log", "%2e%2e", "\x00", "\n", "\u2028", "é", ":", "C:", "//", "screenshots", ".png", " ", strings.Repeat("a", 300)}
	lines := []string{"HEAD " + strings.Repeat("a", 40) + " 2026-12-01T10:00:00Z", "HEAD x", "exit 0", "exit 999", "exit 1", "\x00\xff", "\r", "", "<script>", "exit 0 "}
	for i := range 400 {
		var p, body strings.Builder
		for range rng.Intn(6) {
			p.WriteString(bits[rng.Intn(len(bits))])
		}
		for range rng.Intn(6) {
			body.WriteString(lines[rng.Intn(len(lines))] + []string{"\n", "\r\n", ""}[rng.Intn(3)])
		}
		writeFile(t, filepath.Join(ev, "ok.log"), body.String())
		if w := evFile(t, "t-aaaa", p.String()); w.Code >= 500 || strings.Contains(w.Body.String(), "SECRET") {
			t.Fatalf("case %d path %q = %d %.60q", i, p.String(), w.Code, w.Body)
		}
		if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.OK || len(a.Files) != 1 {
			t.Fatalf("case %d body %q: %+v", i, body.String(), a)
		}
	}
}
