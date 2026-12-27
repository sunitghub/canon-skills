//go:build !windows

package daemon

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"canon/internal/common"
	"canon/internal/events"

	pty "github.com/aymanbagabas/go-pty"
)

const bootTok = "boot-token-test"

// fakeSprint writes a script that stands in for `claude`: it records its argv
// and pid, prints READY, then echoes stdin (so input round-trips). Set as
// COCKPIT_SPRINT_BIN. It never sees any daemon token.
//
// argv is recorded one element per line behind an ARGC count, not as "$*" — a
// space-joined "$*" cannot tell `["sprint start t-ab12"]` from
// `["start", "t-ab12"]`, so it would pass either way and never catch a
// regression back to the bash-CLI shape.
func fakeSprint(t *testing.T) (bin, argvFile, pidFile string) {
	t.Helper()
	dir := t.TempDir()
	argvFile = filepath.Join(dir, "argv.txt")
	pidFile = filepath.Join(dir, "pid.txt")
	bin = filepath.Join(dir, "fake-sprint.sh")
	// Writes to a .tmp path and renames into place so a concurrent reader (waitFile,
	// which returns as soon as the file is non-empty) never observes a partial
	// write — the file doesn't exist at all until the rename makes it appear whole.
	script := "#!/bin/sh\n" +
		"tmp=\"" + argvFile + ".tmp\"\n" +
		"printf 'ARGC:%s\\n' \"$#\" > \"$tmp\"\n" +
		"for a in \"$@\"; do printf 'ARG:%s\\n' \"$a\" >> \"$tmp\"; done\n" +
		"mv \"$tmp\" \"" + argvFile + "\"\n" +
		"printf '%s\\n' \"$$\" > \"" + pidFile + "\"\n" +
		"printf 'READY\\n'\n" +
		"cat\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// newTestServer leaves cfg.addr empty on purpose: with no callback URL the hook
// is skipped, so argv stays exactly the joined prompt and the argv assertions
// don't have to carry a temp-dir path. Tests that need the hook use
// newTestServerWithAddr.
func newTestServer(t *testing.T, bin string) (*httptest.Server, string) {
	t.Helper()
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	return ts, ts.URL
}

// seedTicketDir creates <root>/.tickets/<ticket>/ so handleStart's existence
// check (t-ef59) doesn't reject the "t-ab12" happy path every other test
// assumes works. Empty is intentional — a ticket dir need not hold
// ticket.md/plan.md yet to be startable (t-ef59 ## Decisions).
func seedTicketDir(t *testing.T, root, ticket string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(root, ".tickets", ticket), 0o755); err != nil {
		t.Fatal(err)
	}
}

// killAllSessions kills every session's child process so a leaked fake-sprint.sh
// (blocked forever on "cat" reading stdin) doesn't survive the test — at
// stress-test iteration counts, enough leaked processes exhaust file
// descriptors and cause unrelated later spawns to fail with 500s. Registered
// as a t.Cleanup after ts.Close's, so it runs first (LIFO) and reaps
// processes before the TempDirs referenced by projectRoot/stateDir/fakeSprint
// are removed.
//
// t-c8be: it is also how a test ENDS a session mid-test. The daemon attaches a second start of the same ticket
// to the first live session when the project-root strings are equal (liveSessionForTicket, main.go), so a test
// that needs a second spawn for the same ticket must end the first one — it used to get one only by accident,
// when a symlinked TMPDIR (macOS /var, /tmp) made the verbatim root differ from git's resolved path.
func killAllSessions(s *server) {
	s.mu.Lock()
	sessions := make([]*session, 0, len(s.sessions))
	for _, se := range s.sessions {
		sessions = append(sessions, se)
	}
	s.mu.Unlock()
	for _, se := range sessions {
		se.mu.Lock()
		se.killed = true
		se.mu.Unlock()
		killProcess(se.cmd)
		se.closePty() // once-guarded: waitExit may be closing it too (go-pty's Close is not concurrency-safe)
		se.markDone()
		se.cleanup()
	}
	for _, se := range sessions {
		waitSessionWriters(se)
	}
	s.recording.Wait() // t-5a4b: change recordings write into the ticket folder too
}

// waitSessionWriters — t-183f: readLoop and waitExit still log into the ticket dir after the kill; wait for
// them (5 s at most) so nothing writes while t.TempDir's cleanup is removing it.
func waitSessionWriters(se *session) {
	stopped := make(chan struct{})
	go func() { se.bg.Wait(); close(stopped) }()
	select {
	case <-stopped:
	case <-time.After(5 * time.Second):
	}
}

// endSession ends one session mid-test the daemon's way (killSession) and waits for what still writes into
// the project after it: its readLoop and waitExit, and the change recording. killSession takes the session out
// of s.sessions, so killAllSessions at cleanup no longer waits for it: go-checks' race run (0.91.45) caught
// TestSpawnGitHubRestricted's TempDir removal failing with "directory not empty".
func endSession(s *server, se *session) {
	s.killSession(se)
	waitSessionWriters(se)
	s.recording.Wait()
}

// newTestServerWithAddr sets a callback addr (so the needs-you hook is written)
// and returns the *server, for tests that inspect per-session state such as the
// status-only token or the hook dir.
func newTestServerWithAddr(t *testing.T, bin string) (*httptest.Server, string, *server) {
	t.Helper()
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	return ts, ts.URL, s
}

func startSession(t *testing.T, base, ticket, token string) *http.Response {
	t.Helper()
	return startSessionCwd(t, base, ticket, "", token)
}

// startSessionCwd is startSession plus a t-cd06 `cwd` field on the request body.
func startSessionCwd(t *testing.T, base, ticket, cwd, token string) *http.Response {
	t.Helper()
	m := map[string]string{"ticket": ticket}
	if cwd != "" {
		m["cwd"] = cwd
	}
	body, _ := json.Marshal(m)
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", bytes.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

// fakeSprintCwd is fakeSprint's script minus the argv capture, plus a `pwd`
// capture — used by t-cd06's cwd-routing tests, which only care where the
// child actually ran, not what it was called with.
func fakeSprintCwd(t *testing.T) (bin, cwdFile string) {
	t.Helper()
	dir := t.TempDir()
	cwdFile = filepath.Join(dir, "cwd.txt")
	bin = filepath.Join(dir, "fake-sprint-cwd.sh")
	script := "#!/bin/sh\n" +
		"pwd > \"" + cwdFile + "\"\n" +
		"printf 'READY\\n'\n" +
		"cat\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// gitWorktreeFixture git-inits root, commits an empty tree so worktrees can be
// added, then adds one real worktree at a sibling path. Returns the resolved
// (symlink-evaluated) absolute path of that worktree, matching the form
// resolveSpawnCwd compares against.
func gitWorktreeFixture(t *testing.T, root string) (worktreePath string) {
	t.Helper()
	run := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", args...)
		cmd.Dir = root
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	run("init", "-q")
	run("config", "user.email", "test@example.com")
	run("config", "user.name", "test")
	run("commit", "--allow-empty", "-q", "-m", "init")
	wt := filepath.Join(filepath.Dir(root), filepath.Base(root)+"-worktree")
	run("worktree", "add", "-q", wt, "-b", "feat/test")
	resolved, err := filepath.EvalSymlinks(wt)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		exec.Command("git", "-C", root, "worktree", "remove", "-f", wt).Run()
	})
	return resolved
}

func TestTicketValidationAndInjection(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)
	bad := []string{"t-aaaa; touch PWNED", "t-aaaa`touch x`", "../../etc", "t-ABCD", "t-abc", "", "t-abcde", "tt-abcd"}
	for _, id := range bad {
		resp := startSession(t, base, id, bootTok)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("ticket %q: want 400, got %d", id, resp.StatusCode)
		}
		resp.Body.Close()
	}
	// The injection candidate must never have reached exec: no spawn happened.
	if _, err := os.Stat(argvFile); err == nil {
		t.Fatal("a rejected ticket still spawned a process (argv file exists)")
	}
	// A valid id is accepted.
	resp := startSession(t, base, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("valid ticket: want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()
}

// A shape-valid ticket id that doesn't exist in the project must never reach
// spawn(): the daemon's fixed prompt would resolve to nothing and the spawned
// agent goes hunting for context instead of failing clearly (t-842b, fixed by
// t-ef59).
func TestStartRejectsMissingTicketDir(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir() // no .tickets/ at all
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("missing ticket dir: want 400, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	if _, err := os.Stat(argvFile); err == nil {
		t.Fatal("a missing ticket dir still spawned a process (argv file exists)")
	}
}

// A ticket directory that exists but has no ticket.md/plan.md yet is still
// startable — the check is existence, not content completeness (t-ef59 ##
// Decisions).
func TestStartAllowsEmptyTicketDir(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("empty ticket dir: want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
}

// A .tickets/<id> path that exists as a file, not a directory, is treated as
// absent — IsDir(), not existence alone.
func TestStartRejectsTicketPathThatIsAFile(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, ".tickets"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12"), []byte("not a dir"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("ticket path is a file: want 400, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	if _, err := os.Stat(argvFile); err == nil {
		t.Fatal("a file-shaped ticket path still spawned a process (argv file exists)")
	}
}

func TestOriginAndHostRejected(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)

	// Foreign Origin → 403.
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", strings.NewReader(`{"ticket":"t-ab12"}`))
	req.Header.Set("Authorization", "Bearer "+bootTok)
	req.Header.Set("Origin", "http://evil.example.com")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("foreign origin: want 403, got %d", resp.StatusCode)
	}
	resp.Body.Close()

	// Foreign Host → 403.
	req2, _ := http.NewRequest(http.MethodPost, base+"/session/start", strings.NewReader(`{"ticket":"t-ab12"}`))
	req2.Header.Set("Authorization", "Bearer "+bootTok)
	req2.Host = "evil.example.com"
	resp2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatal(err)
	}
	if resp2.StatusCode != http.StatusForbidden {
		t.Fatalf("foreign host: want 403, got %d", resp2.StatusCode)
	}
	resp2.Body.Close()

	// Loopback Origin is allowed.
	req3, _ := http.NewRequest(http.MethodPost, base+"/session/start", strings.NewReader(`{"ticket":"t-ab12"}`))
	req3.Header.Set("Authorization", "Bearer "+bootTok)
	req3.Header.Set("Origin", "http://127.0.0.1:5173")
	resp3, err := http.DefaultClient.Do(req3)
	if err != nil {
		t.Fatal(err)
	}
	if resp3.StatusCode != http.StatusOK {
		t.Fatalf("loopback origin: want 200, got %d", resp3.StatusCode)
	}
	resp3.Body.Close()
}

func TestStartRequiresBootToken(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)
	for _, tok := range []string{"", "wrong-token"} {
		resp := startSession(t, base, "t-ab12", tok)
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("token %q: want 401, got %d", tok, resp.StatusCode)
		}
		resp.Body.Close()
	}
}

func TestSessionTokenRequired(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// Wrong/missing session token on input → 401.
	for _, tok := range []string{"", "nope", bootTok} {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("x"))
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		if r.StatusCode != http.StatusUnauthorized {
			t.Fatalf("session token %q: want 401, got %d", tok, r.StatusCode)
		}
		r.Body.Close()
	}
}

func TestLifecycle(t *testing.T) {
	bin, argvFile, pidFile := fakeSprint(t)
	_, base := newTestServer(t, bin)

	resp := startSession(t, base, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if out.Session == "" || out.Token == "" {
		t.Fatal("missing session/token")
	}

	// argv targeting + no-token-in-argv. --session-id <uuid> then the joined
	// prompt — the two-arg bash-CLI shape drops the ticket id under a real
	// `claude` (t-842b); a fresh spawn always pins a session id (t-2e7e).
	argv := waitFile(t, argvFile, 3*time.Second)
	assertFreshSpawnArgv(t, argv, "sprint start t-ab12")
	if strings.Contains(argv, out.Token) || strings.Contains(argv, bootTok) {
		t.Fatalf("token leaked into argv: %q", argv)
	}

	// Attach #1: see READY.
	ctx1, cancel1 := context.WithCancel(context.Background())
	buf1 := streamCollect(t, ctx1, base, out.Session, out.Token)
	waitFor(t, buf1, "READY", 3*time.Second)

	// Input echoes back (cat).
	inReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("hello-cockpit\n"))
	inReq.Header.Set("Authorization", "Bearer "+out.Token)
	ir, err := http.DefaultClient.Do(inReq)
	if err != nil {
		t.Fatal(err)
	}
	ir.Body.Close()
	waitFor(t, buf1, "hello-cockpit", 3*time.Second)
	cancel1() // detach (PTY keeps running)

	// Attach #2: scrollback replays prior output (reattach).
	ctx2, cancel2 := context.WithCancel(context.Background())
	defer cancel2()
	buf2 := streamCollect(t, ctx2, base, out.Session, out.Token)
	waitFor(t, buf2, "READY", 3*time.Second)
	waitFor(t, buf2, "hello-cockpit", 3*time.Second)
	cancel2()

	// Kill → 204, session gone, no orphan.
	pid := atoi(strings.TrimSpace(waitFile(t, pidFile, 3*time.Second)))
	killReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/kill", nil)
	killReq.Header.Set("Authorization", "Bearer "+out.Token)
	kr, err := http.DefaultClient.Do(killReq)
	if err != nil {
		t.Fatal(err)
	}
	kr.Body.Close()
	if kr.StatusCode != http.StatusNoContent {
		t.Fatalf("kill: want 204, got %d", kr.StatusCode)
	}
	// Session removed.
	sr := startStream(t, base, out.Session, out.Token)
	if sr.StatusCode != http.StatusNotFound {
		t.Fatalf("after kill, stream: want 404, got %d", sr.StatusCode)
	}
	sr.Body.Close()
	// Process (and group) gone — no orphan.
	if !waitProcessGone(pid, 3*time.Second) {
		t.Fatalf("process %d still alive after kill (orphan)", pid)
	}
}

// ── test helpers ────────────────────────────────────────────────────────────

type safeBuf struct {
	mu sync.Mutex
	b  bytes.Buffer
}

func (s *safeBuf) Write(p []byte) (int, error) { s.mu.Lock(); defer s.mu.Unlock(); return s.b.Write(p) }
func (s *safeBuf) String() string              { s.mu.Lock(); defer s.mu.Unlock(); return s.b.String() }

func startStream(t *testing.T, base, sid, token string) *http.Response {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, base+"/session/"+sid+"/stream", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

// streamCollect opens an SSE stream and decodes `data:` payloads into a buffer.
func streamCollect(t *testing.T, ctx context.Context, base, sid, token string) *safeBuf {
	t.Helper()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, base+"/session/"+sid+"/stream", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("stream: want 200, got %d", resp.StatusCode)
	}
	out := &safeBuf{}
	go func() {
		defer resp.Body.Close()
		rd := bufio.NewReader(resp.Body)
		for {
			line, err := rd.ReadString('\n')
			if strings.HasPrefix(line, "data: ") {
				if dec, e := base64.StdEncoding.DecodeString(strings.TrimSpace(line[len("data: "):])); e == nil {
					out.Write(dec)
				}
			}
			if err != nil {
				return
			}
		}
	}()
	return out
}

// streamCollectFrames is streamCollect but keeps the event name, as
// "<event>=<data>\n" per frame — needed where the event type is the thing under
// test, since a terminal that merely printed the word "needs-you" would satisfy
// a data-only assertion.
func streamCollectFrames(t *testing.T, ctx context.Context, base, sid, token string) *safeBuf {
	t.Helper()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, base+"/session/"+sid+"/stream", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("stream: want 200, got %d", resp.StatusCode)
	}
	out := &safeBuf{}
	go func() {
		defer resp.Body.Close()
		rd := bufio.NewReader(resp.Body)
		event := ""
		for {
			line, err := rd.ReadString('\n')
			switch {
			case strings.HasPrefix(line, "event: "):
				event = strings.TrimSpace(line[len("event: "):])
			case strings.HasPrefix(line, "data: "):
				if dec, e := base64.StdEncoding.DecodeString(strings.TrimSpace(line[len("data: "):])); e == nil {
					out.Write([]byte(event + "=" + string(dec) + "\n"))
				}
			}
			if err != nil {
				return
			}
		}
	}()
	return out
}

func waitFor(t *testing.T, buf *safeBuf, want string, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if strings.Contains(buf.String(), want) {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %q; got %q", want, buf.String())
}

var testUUIDRe = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)

// assertFreshSpawnArgv checks the argv shape for a fresh (non-resumed)
// spawn — optionally a leading --model pair, then --session-id <uuid>, then
// the joined prompt as the last element — and returns the generated uuid
// (t-2e7e). extraArgc is any leading argv elements before --session-id
// (e.g. 2 for "--model haiku").
func assertFreshSpawnArgv(t *testing.T, argv, wantPrompt string, leading ...string) string {
	t.Helper()
	lines := strings.Split(strings.TrimRight(argv, "\n"), "\n")
	wantArgc := len(leading) + 3
	if len(lines) != wantArgc+1 || lines[0] != fmt.Sprintf("ARGC:%d", wantArgc) {
		t.Fatalf("argv shape unexpected: %q (want ARGC:%d)", argv, wantArgc)
	}
	for i, want := range leading {
		if lines[1+i] != "ARG:"+want {
			t.Fatalf("argv shape unexpected: %q (leading arg %d want %q)", argv, i, want)
		}
	}
	off := 1 + len(leading)
	if lines[off] != "ARG:--session-id" {
		t.Fatalf("argv shape unexpected: %q (want --session-id at position %d)", argv, off)
	}
	id := strings.TrimPrefix(lines[off+1], "ARG:")
	if !testUUIDRe.MatchString(id) {
		t.Fatalf("argv session id not a valid UUID: %q", id)
	}
	if lines[off+2] != "ARG:"+wantPrompt {
		t.Fatalf("argv shape unexpected: %q (want prompt %q at position %d)", argv, wantPrompt, off+2)
	}
	return id
}

func waitFile(t *testing.T, path string, timeout time.Duration) string {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if b, err := os.ReadFile(path); err == nil && len(b) > 0 {
			return string(b)
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for file %s", path)
	return ""
}

func waitProcessGone(pid int, timeout time.Duration) bool {
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if err := syscall.Kill(pid, 0); err == syscall.ESRCH {
			return true
		}
		time.Sleep(20 * time.Millisecond)
	}
	return syscall.Kill(pid, 0) == syscall.ESRCH
}

func atoi(s string) int { n := 0; fmt.Sscanf(s, "%d", &n); return n }

func TestCockpitPageAndAssets(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)

	resp, err := http.Get(base + "/cockpit")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("cockpit: want 200, got %d", resp.StatusCode)
	}
	page := string(body)
	if !strings.Contains(page, bootTok) {
		t.Fatal("boot token not injected into cockpit page")
	}
	if strings.Contains(page, "__COCKPIT_TOKEN__") {
		t.Fatal("token placeholder not replaced")
	}
	if !strings.Contains(page, "/web/vendor/xterm.js") {
		t.Fatal("cockpit page does not reference xterm.js")
	}

	r2, err := http.Get(base + "/web/vendor/xterm.js")
	if err != nil {
		t.Fatal(err)
	}
	b2, _ := io.ReadAll(r2.Body)
	r2.Body.Close()
	if r2.StatusCode != http.StatusOK || len(b2) < 10000 {
		t.Fatalf("xterm.js asset: status %d, %d bytes", r2.StatusCode, len(b2))
	}

	// SRI: the integrity attribute on each vendored asset must match that
	// asset's own actual served bytes (sha384, base64), not merely be present.
	for _, name := range []string{"xterm.css", "xterm.js", "xterm-addon-fit.js"} {
		re := regexp.MustCompile(`(?:href|src)="/web/vendor/` + regexp.QuoteMeta(name) + `" integrity="sha384-([^"]+)"`)
		m := re.FindStringSubmatch(page)
		if m == nil {
			t.Fatalf("%s: no integrity attribute found in cockpit page", name)
		}
		ar, err := http.Get(base + "/web/vendor/" + name)
		if err != nil {
			t.Fatal(err)
		}
		ab, _ := io.ReadAll(ar.Body)
		ar.Body.Close()
		sum := sha512.Sum384(ab)
		want := base64.StdEncoding.EncodeToString(sum[:])
		if m[1] != want {
			t.Fatalf("%s: integrity %s does not match served bytes' hash sha384-%s", name, m[1], want)
		}
	}

	// Valid ?ticket= is prefilled; an invalid one is dropped.
	r3, _ := http.Get(base + "/cockpit?ticket=t-ab12")
	b3, _ := io.ReadAll(r3.Body)
	r3.Body.Close()
	if !strings.Contains(string(b3), "t-ab12") {
		t.Fatal("valid ticket not prefilled")
	}
	r4, _ := http.Get(base + "/cockpit?ticket=evil;rm")
	b4, _ := io.ReadAll(r4.Body)
	r4.Body.Close()
	if strings.Contains(string(b4), "evil;rm") {
		t.Fatal("invalid ticket was not dropped from prefill")
	}
}

// fakeSprintQuickExit writes a script that prints READY then exits immediately
// (no `cat`, unlike fakeSprint) — used to test the natural-exit paths (closed-PTY
// status, reap-after-TTL) without an explicit /kill.
func fakeSprintQuickExit(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "fake-sprint-quick.sh")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nprintf 'READY\\n'\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin
}

// waitForSessionExited polls /input until the closed-PTY 410 path fires,
// i.e. until the session has naturally exited.
func waitForSessionExited(t *testing.T, base, sid, token string, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+sid+"/input", strings.NewReader(""))
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode == http.StatusGone {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("timed out waiting for session to exit")
}

func TestClosedPTYReturns410(t *testing.T) {
	t.Parallel()
	bin := fakeSprintQuickExit(t)
	_, base := newTestServer(t, bin)

	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	waitForSessionExited(t, base, out.Session, out.Token, 3*time.Second)

	inReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("x"))
	inReq.Header.Set("Authorization", "Bearer "+out.Token)
	ir, err := http.DefaultClient.Do(inReq)
	if err != nil {
		t.Fatal(err)
	}
	ir.Body.Close()
	if ir.StatusCode != http.StatusGone {
		t.Fatalf("input after natural exit: want 410, got %d", ir.StatusCode)
	}

	rzBody, _ := json.Marshal(map[string]int{"Cols": 80, "Rows": 24})
	rzReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/resize", bytes.NewReader(rzBody))
	rzReq.Header.Set("Authorization", "Bearer "+out.Token)
	rr, err := http.DefaultClient.Do(rzReq)
	if err != nil {
		t.Fatal(err)
	}
	rr.Body.Close()
	if rr.StatusCode != http.StatusGone {
		t.Fatalf("resize after natural exit: want 410, got %d", rr.StatusCode)
	}
}

// resizeRecPTY records every Resize the daemon makes; the embedded nil Pty panics if anything else is called.
type resizeRecPTY struct {
	pty.Pty
	calls [][2]int
}

func (p *resizeRecPTY) Resize(cols, rows int) error {
	p.calls = append(p.calls, [2]int{cols, rows})
	return nil
}

// Protects POST /session/<sid>/resize (t-6dad): a size under 10x2 never reaches the PTY, so the agent is never
// told to redraw one character wide; real sizes still pass.
func TestResizeFloor(t *testing.T) {
	s := &server{}
	for _, c := range []struct {
		cols, rows, want int
	}{{2, 16, 400}, {9, 24, 400}, {80, 1, 400}, {0, 0, 400}, {10, 2, 204}, {80, 24, 204}} {
		rec := &resizeRecPTY{}
		se := &session{pty: rec, cols: 74, rows: 16}
		body, _ := json.Marshal(map[string]int{"Cols": c.cols, "Rows": c.rows})
		w := httptest.NewRecorder()
		s.handleResize(w, httptest.NewRequest(http.MethodPost, "/session/x/resize", bytes.NewReader(body)), se)
		if w.Code != c.want {
			t.Errorf("%dx%d: status %d, want %d", c.cols, c.rows, w.Code, c.want)
		}
		if c.want == 400 {
			if len(rec.calls) != 0 || se.cols != 74 || se.rows != 16 {
				t.Errorf("%dx%d refused but PTY resized %v, stored %dx%d (want none, 74x16)", c.cols, c.rows, rec.calls, se.cols, se.rows)
			}
		} else if len(rec.calls) != 1 || rec.calls[0] != [2]int{c.cols, c.rows} || se.cols != c.cols || se.rows != c.rows {
			t.Errorf("%dx%d accepted but PTY got %v, stored %dx%d", c.cols, c.rows, rec.calls, se.cols, se.rows)
		}
	}
}

func TestSessionReapedAfterNaturalExitTTL(t *testing.T) {
	t.Parallel()
	bin := fakeSprintQuickExit(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), sessionReapTTL: 50 * time.Millisecond})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	base := ts.URL

	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	waitForSessionExited(t, base, out.Session, out.Token, 3*time.Second)

	// Still present right after exit (410, the grace period before reap) —
	// not yet 404.
	inReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("x"))
	inReq.Header.Set("Authorization", "Bearer "+out.Token)
	ir, err := http.DefaultClient.Do(inReq)
	if err != nil {
		t.Fatal(err)
	}
	ir.Body.Close()
	if ir.StatusCode != http.StatusGone {
		t.Fatalf("immediately after exit: want 410 (still present), got %d", ir.StatusCode)
	}

	// After the TTL elapses, the reaper deletes the entry — same request now 404.
	deadline := time.Now().Add(3 * time.Second)
	for {
		req2, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("x"))
		req2.Header.Set("Authorization", "Bearer "+out.Token)
		r2, err := http.DefaultClient.Do(req2)
		if err != nil {
			t.Fatal(err)
		}
		r2.Body.Close()
		if r2.StatusCode == http.StatusNotFound {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("session not reaped after TTL, last status %d", r2.StatusCode)
		}
		time.Sleep(20 * time.Millisecond)
	}
	waitEvent(t, out.Session, "session.exited", map[string]string{"reason": "exited"}) // t-8854
}

func TestConstantTimeAuthEdgeCases(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)

	// Boot token: same length as the real one but wrong bytes, and empty.
	sameLenWrong := strings.Repeat("x", len(bootTok))
	for _, tok := range []string{sameLenWrong, ""} {
		resp := startSession(t, base, "t-ab12", tok)
		if resp.StatusCode != http.StatusUnauthorized {
			t.Fatalf("boot token %q: want 401, got %d", tok, resp.StatusCode)
		}
		resp.Body.Close()
	}

	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// Session token: same length as the real one but wrong bytes, and empty.
	sameLenWrongSess := strings.Repeat("y", len(out.Token))
	for _, tok := range []string{sameLenWrongSess, ""} {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("x"))
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		if r.StatusCode != http.StatusUnauthorized {
			t.Fatalf("session token %q: want 401, got %d", tok, r.StatusCode)
		}
	}

	// Sanity: the real token still works — the constant-time swap didn't
	// break correctness, only timing.
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("hi\n"))
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	if r.StatusCode != http.StatusNoContent {
		t.Fatalf("correct session token: want 204, got %d", r.StatusCode)
	}
}

// TestNeedsYouStatus covers the whole needs-you path short of a live claude: the
// hook's POST flips the status, an attached stream is told, a reattaching stream
// is told too (so a fresh tab can't show green over an unanswered prompt), the
// human typing clears it, and the endpoint is token-gated and validated like
// every other per-session endpoint.
func TestNeedsYouStatus(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// The hook holds a status-only token, not the session token.
	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	if se == nil {
		t.Fatal("session not registered")
	}
	statusTok := se.statusToken
	if statusTok == "" || statusTok == out.Token {
		t.Fatalf("status token must exist and differ from the session token (got %q vs %q)", statusTok, out.Token)
	}

	statusURL := base + "/session/" + out.Session + "/status"
	post := func(tok, body string) int {
		req, _ := http.NewRequest(http.MethodPost, statusURL, strings.NewReader(body))
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}

	// Unauthorized and malformed are rejected before any state change.
	if got := post("", "needs-you"); got != http.StatusUnauthorized {
		t.Fatalf("no token: want 401, got %d", got)
	}
	if got := post(strings.Repeat("z", len(statusTok)), "needs-you"); got != http.StatusUnauthorized {
		t.Fatalf("wrong token: want 401, got %d", got)
	}
	// Capability separation, both directions. The session token must not be able
	// to write status, and (the one that matters) the status token must not reach
	// /input — the endpoint that writes to the PTY master, which would let the
	// spawned agent answer its own permission prompt.
	if got := post(out.Token, "needs-you"); got != http.StatusUnauthorized {
		t.Fatalf("session token on /status: want 401, got %d", got)
	}
	for _, action := range []string{"input", "kill", "resize"} {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/"+action, strings.NewReader("1\n"))
		req.Header.Set("Authorization", "Bearer "+statusTok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		if r.StatusCode != http.StatusUnauthorized {
			t.Fatalf("status token on /%s: want 401, got %d", action, r.StatusCode)
		}
	}
	for _, bad := range []string{"", "done", "NEEDS-YOU", "needs-you\x00extra", "running; rm -rf /"} {
		if got := post(statusTok, bad); got != http.StatusBadRequest {
			t.Fatalf("status %q: want 400, got %d", bad, got)
		}
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	buf := streamCollectFrames(t, ctx, base, out.Session, out.Token)
	waitFor(t, buf, "out=READY", 3*time.Second)

	if got := post(statusTok, "needs-you"); got != http.StatusNoContent {
		t.Fatalf("needs-you: want 204, got %d", got)
	}
	waitFor(t, buf, "status=needs-you", 3*time.Second)
	waitEvent(t, out.Session, "session.needs_you", map[string]string{"ticket": "t-ab12"}) // t-8854: written by the move into needs-you itself

	// A newly attached stream learns the pending status from the replay.
	ctx2, cancel2 := context.WithCancel(context.Background())
	defer cancel2()
	buf2 := streamCollectFrames(t, ctx2, base, out.Session, out.Token)
	waitFor(t, buf2, "status=needs-you", 3*time.Second)
	cancel2()

	// Typing answers whatever was asked, so the status clears itself.
	inReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/input", strings.NewReader("1\n"))
	inReq.Header.Set("Authorization", "Bearer "+out.Token)
	ir, err := http.DefaultClient.Do(inReq)
	if err != nil {
		t.Fatal(err)
	}
	ir.Body.Close()
	// Must be a running that arrives AFTER the needs-you. A bare
	// waitFor("status=running") would already be satisfied by the replay frame the
	// stream emits on attach, and so would pass even if input cleared nothing.
	waitForAfter(t, buf, "status=needs-you", "status=running", 3*time.Second)
	waitEvent(t, out.Session, "session.needs_you", map[string]string{"ticket": "t-ab12"}) // t-8854
	if n := countEvents(out.Session, "session.needs_you"); n != 1 {                       // only the move into needs-you, never running
		t.Errorf("%d session.needs_you events, want 1", n)
	}
}

// waitForAfter waits for `want` to appear at some point after the first
// occurrence of `after`, so a transition can be asserted rather than mere
// presence.
func waitForAfter(t *testing.T, buf *safeBuf, after, want string, timeout time.Duration) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for {
		s := buf.String()
		if i := strings.Index(s, after); i >= 0 && strings.Contains(s[i+len(after):], want) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %q after %q; got %q", want, after, buf.String())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// TestHookSettingsFile asserts the shape of what the daemon hands `claude
// --settings`: the Notification event, a curl call that reads its credential
// from a -K file, and the token in that 0600 file rather than in the command
// string (which Claude Code runs through a shell, where it would land in `ps`).
func TestHookSettingsFile(t *testing.T) {
	s := newServer(config{token: bootTok, addr: "127.0.0.1:8455", projectRoot: t.TempDir(), stateDir: t.TempDir()})
	dir, err := s.writeHookSettings("sid123", "sess-token-abc")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)

	raw, err := os.ReadFile(filepath.Join(dir, "settings.json"))
	if err != nil {
		t.Fatal(err)
	}
	var parsed struct {
		Hooks map[string][]struct {
			Matcher string
			Hooks   []struct{ Type, Command string }
		}
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		t.Fatalf("settings.json is not valid JSON: %v", err)
	}
	// t-824e: one entry per status, each with a matcher, so only real questions mark needs-you
	// (never reaped) and finishing/idling at the prompt marks awaiting-input (reaped normally).
	want := map[string]string{
		"permission_prompt|elicitation_dialog|elicitation_url_dialog|agent_needs_input": "needs-you",
		"idle_prompt|agent_completed": "awaiting-input",
	}
	n, ok := parsed.Hooks["Notification"]
	if !ok || len(n) != len(want) {
		t.Fatalf("want %d Notification entries, got %+v", len(want), parsed.Hooks)
	}
	if strings.Contains(string(raw), "sess-token-abc") {
		t.Errorf("session token leaked into settings.json: %s", raw)
	}
	// t-d2ab: UserPromptSubmit posts `prompt` (a submitted prompt, the Build switch's taken signal) with the status-only token
	up := parsed.Hooks["UserPromptSubmit"]
	if len(up) != 1 || len(up[0].Hooks) != 1 || !strings.Contains(up[0].Hooks[0].Command, "prompt.conf") {
		t.Fatalf("want one UserPromptSubmit hook running prompt.conf, got %+v", up)
	}
	pc, err := os.ReadFile(filepath.Join(dir, "prompt.conf"))
	if err != nil || !strings.Contains(string(pc), `data-binary = "@-"`) || !strings.Contains(string(pc), "Bearer sess-token-abc") || !strings.Contains(string(pc), "/session/sid123/prompt") {
		t.Fatalf("prompt.conf: %q (%v)", pc, err)
	}
	// t-e115: no greyed prompt suggestions in a Cockpit claude session (one Tab/Right + Enter would send an agent-written line)
	var top map[string]any
	_ = json.Unmarshal(raw, &top)
	if v, ok := top["promptSuggestionEnabled"]; !ok || v != false {
		t.Errorf("settings.json must set promptSuggestionEnabled false, got %v (present %v)", v, ok)
	}
	for _, e := range n {
		status, known := want[e.Matcher]
		if !known || len(e.Hooks) != 1 {
			t.Fatalf("unexpected Notification entry %+v", e)
		}
		cmd := e.Hooks[0].Command
		if !strings.Contains(cmd, "curl -K ") || !strings.Contains(cmd, status+".conf") {
			t.Errorf("%s: hook command should read its credential from %s.conf via -K: %q", status, status, cmd)
		}
		if strings.Contains(cmd, "sess-token-abc") {
			t.Errorf("session token leaked into the hook command string: %q", cmd)
		}
		conf, err := os.ReadFile(filepath.Join(dir, status+".conf"))
		if err != nil {
			t.Fatal(err)
		}
		// noproxy is asserted because its absence is silent: curl would route the ping
		// through a proxy and the hook's `|| true` would swallow the failure, disabling
		// needs-you with the whole suite still green.
		for _, w := range []string{"sess-token-abc", "/session/sid123/status", "127.0.0.1:8455", "noproxy = \"*\"", "data = \"" + status + "\""} {
			if !strings.Contains(string(conf), w) {
				t.Errorf("%s.conf missing %q: %s", status, w, conf)
			}
		}
	}
	for _, f := range []string{"needs-you.conf", "awaiting-input.conf", "settings.json"} {
		fi, err := os.Stat(filepath.Join(dir, f))
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != 0o600 {
			t.Errorf("%s mode = %v, want 0600", f, fi.Mode().Perm())
		}
	}
}

// The daemon must write nothing into the target project — that is what keeps
// DECISIONS.md's 2026-07-02 "zero Claude Code hooks in a project's settings"
// intact while still using the hook signal.
func TestSpawnLeavesProjectUntouched(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	existing := filepath.Join(root, ".claude", "settings.local.json")
	if err := os.MkdirAll(filepath.Dir(existing), 0o755); err != nil {
		t.Fatal(err)
	}
	before := []byte(`{"permissions":{"ask":["Write"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}`)
	if err := os.WriteFile(existing, before, 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, addr: "127.0.0.1:8455", stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	resp.Body.Close()
	argv := waitFile(t, argvFile, 3*time.Second)

	after, err := os.ReadFile(existing)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Fatalf("daemon modified the project's settings:\nbefore: %s\nafter:  %s", before, after)
	}
	entries, err := os.ReadDir(filepath.Join(root, ".claude"))
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 1 {
		t.Fatalf("daemon added files to the project's .claude/: %v", entries)
	}
	// The hook rode in on argv instead, pointing outside the project.
	if !strings.Contains(argv, "--settings") {
		t.Fatalf("no --settings in argv: %q", argv)
	}
	if strings.Contains(argv, root) {
		t.Fatalf("--settings points inside the project: %q", argv)
	}
}

// TestHookDirLifecycle pins the two halves of hook-dir hygiene: kill removes the
// live session's dir, and the boot sweep clears crash debris while leaving a
// concurrent daemon's fresh dirs alone. Without these, deleting both cleanup()
// call sites left the whole suite green.
func TestHookDirLifecycle(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	if se == nil || se.hookDir == "" {
		t.Fatal("expected a hook dir for a session started with a known addr")
	}
	if _, err := os.Stat(se.hookDir); err != nil {
		t.Fatalf("hook dir missing while the session is live: %v", err)
	}

	killReq, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/kill", nil)
	killReq.Header.Set("Authorization", "Bearer "+out.Token)
	kr, err := http.DefaultClient.Do(killReq)
	if err != nil {
		t.Fatal(err)
	}
	kr.Body.Close()
	if _, err := os.Stat(se.hookDir); !os.IsNotExist(err) {
		t.Fatalf("hook dir survived kill: %v", err)
	}

	// Boot sweep: an old dir goes, a fresh one stays.
	hooks := s.hookStateDir()
	old := filepath.Join(hooks, "session-old")
	fresh := filepath.Join(hooks, "session-fresh")
	for _, d := range []string{old, fresh} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	stale := time.Now().Add(-48 * time.Hour)
	if err := os.Chtimes(old, stale, stale); err != nil {
		t.Fatal(err)
	}
	s.sweepStaleHookDirs(24 * time.Hour)
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Errorf("stale hook dir survived the sweep: %v", err)
	}
	if _, err := os.Stat(fresh); err != nil {
		t.Errorf("sweep removed a fresh hook dir (would clobber a live sibling daemon): %v", err)
	}
}

type gateModelCase struct{ Name, Plan, Parse, Expect, Label string }

// label is the case's Sign-off field (t-3425); a case without one is `Gate model:`.
func (c gateModelCase) label() string {
	if c.Label == "" {
		return "gate"
	}
	return c.Label
}

func loadGateModelFixtures(t *testing.T) []gateModelCase {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("..", "..", "..", "..", "tests", "fixtures", "gate-model-cases.json"))
	if err != nil {
		t.Fatal(err)
	}
	var fx struct{ Cases []gateModelCase }
	if err := json.Unmarshal(raw, &fx); err != nil {
		t.Fatal(err)
	}
	if len(fx.Cases) == 0 {
		t.Fatal("no fixture cases loaded")
	}
	return fx.Cases
}

// TestParseGateModelFixtures and TestResolveGateModelFixtures run the real Go
// port over the same fixture set tests/gate-model-parity.sh feeds the real
// bash/awk implementation in tools/gate-model.sh. Both must agree, so a
// divergence in either port fails one of the two suites.
func TestParseGateModelFixtures(t *testing.T) {
	for _, c := range loadGateModelFixtures(t) {
		if got := common.ParseSignoffModel(c.Plan, c.label()); got != c.Parse {
			t.Errorf("%s: common.ParseSignoffModel(%s) = %q, want %q", c.Name, c.label(), got, c.Parse)
		}
	}
}

func TestResolveGateModelFixtures(t *testing.T) {
	for _, c := range loadGateModelFixtures(t) {
		root := t.TempDir()
		dir := filepath.Join(root, ".tickets", "t-ab12")
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(c.Plan), 0o644); err != nil {
			t.Fatal(err)
		}
		s := newServer(config{projectRoot: root, stateDir: t.TempDir()})
		if got := s.signoffModelIn(root, "t-ab12", c.label()); got != c.Expect {
			t.Errorf("%s: signoffModelIn(%s) = %q, want %q", c.Name, c.label(), got, c.Expect)
		}
	}
}

// t-ef27: a valid `openai:<id>` resolves to no model WITHOUT the "ignoring invalid"
// warning (it is a real value, just not a --model); a malformed id still warns.
// Both return "" — only the warning tells them apart, so this reads stderr.
func TestGateModelOpenAIWarning(t *testing.T) {
	for _, tc := range []struct {
		gate     string
		wantWarn bool
	}{
		{"openai:gpt-6-luna", false},
		{"OpenAI:GPT-6-Luna", false},
		{"openai:", true},
		{"openai:--model", true},
	} {
		t.Run(tc.gate, func(t *testing.T) {
			root := t.TempDir()
			dir := filepath.Join(root, ".tickets", "t-ab12")
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			plan := "## Sign-off\nTier: normal | Risk: none | Gate model: " + tc.gate + "\n"
			if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
				t.Fatal(err)
			}
			r, w, err := os.Pipe()
			if err != nil {
				t.Fatal(err)
			}
			old := os.Stderr
			os.Stderr = w
			s := newServer(config{projectRoot: root, stateDir: t.TempDir()})
			got := s.signoffModelIn(root, "t-ab12", "gate")
			w.Close()
			os.Stderr = old
			out, _ := io.ReadAll(r)
			if got != "" {
				t.Errorf("signoffModelIn(gate) = %q, want \"\"", got)
			}
			if warned := strings.Contains(string(out), "ignoring invalid Gate model"); warned != tc.wantWarn {
				t.Errorf("warned=%v, want %v; stderr: %s", warned, tc.wantWarn, out)
			}
		})
	}
}

// A missing plan.md is the common case for a brand-new ticket — no override, no error.
func TestResolveGateModelNoPlan(t *testing.T) {
	root := t.TempDir()
	s := newServer(config{projectRoot: root, stateDir: t.TempDir()})
	if got := s.signoffModelIn(root, "t-ab12", "gate"); got != "" {
		t.Fatalf("signoffModelIn(gate) with no plan.md = %q, want \"\"", got)
	}
}

// TestSpawnModelFlag proves the resolved model actually reaches argv (and that a
// rejected one does not). Value-level semantics are covered exhaustively by the
// fixture tests above; these are the end-to-end paths through spawn().
func TestSpawnModelFlag(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, tierLine string
		wantLeading    []string // leading argv elements before --session-id, if any
	}{
		// t-3425: the session runs on its stage's model (Plan until sprint approve's record, then Build); Gate model is the gates' only
		{"resolved Plan model reaches argv, prompt stays last",
			"Tier: high-risk | Risk: none | Plan model: haiku",
			[]string{"--model", "haiku"}},
		{"no suffix means no flag",
			"Tier: normal | Risk: none",
			nil},
		{"Gate model no longer sets the session",
			"Tier: normal | Risk: none | Gate model: haiku",
			nil},
		{"an approved plan runs on the Build model, not the Plan model",
			"Tier: normal | Risk: none | Plan model: haiku | Build model: sonnet\n\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z",
			[]string{"--model", "sonnet"}},
		{"session means no flag",
			"Tier: normal | Risk: none | Plan model: session",
			nil},
		{"a value with shell metacharacters never becomes an argv element",
			"Tier: normal | Risk: none | Plan model: haiku;touch$(id)",
			nil},
		// plan.md is writable by the agent this value configures, so a value that
		// could be re-read as a flag must never reach argv — otherwise a session
		// could escalate the next one past the inherited-permissions guarantee.
		{"a leading-hyphen value never reaches argv as a second flag",
			"Tier: normal | Risk: none | Plan model: --dangerously-skip-permissions",
			nil},
		{"a real hyphenated model id still reaches argv",
			"Tier: normal | Risk: none | Plan model: claude-sonnet-5",
			[]string{"--model", "claude-sonnet-5"}},
		// t-ef27: openai:<id> is for the close gates under Copilot CLI; the session
		// itself runs on the harness default, so it must not become --model.
		{"openai:<id> means no flag on a claude spawn",
			"Tier: normal | Risk: none | Plan model: openai:gpt-6-luna",
			nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			bin, argvFile, _ := fakeSprint(t)
			root := t.TempDir()
			dir := filepath.Join(root, ".tickets", "t-ab12")
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			plan := "# Plan\n\n## Sign-off\n" + strings.ReplaceAll(tc.tierLine, `\n`, "\n") + "\n\n## Approach\n1. do it\n"
			if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
				t.Fatal(err)
			}
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })

			resp := startSession(t, ts.URL, "t-ab12", bootTok)
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("start: %d", resp.StatusCode)
			}
			resp.Body.Close()
			argv := waitFile(t, argvFile, 3*time.Second)
			assertFreshSpawnArgv(t, argv, "sprint start t-ab12", tc.wantLeading...)
		})
	}
}

// t-d8b0: end to end through spawn() — the session's model (t-3425: the Plan model line here) reaches a real
// copilot argv as Copilot's own id, or not at all (logged), never as an alias.
func TestCopilotSpawnMapsGateModel(t *testing.T) {
	debugEnabled.Store(true)
	t.Cleanup(func() { debugEnabled.Store(false) })
	for _, tc := range []struct {
		gate    string
		want    []string // expected leading argv before --session-id
		logSkip bool
	}{
		{"haiku", []string{"--model", "claude-haiku-5.5"}, false},
		{"opus", nil, true},
		{"gpt-5.4", []string{"--model", "gpt-5.4"}, false},
		{"openai:gpt-6-luna", nil, false}, // t-ef27: gates only, the session uses Copilot's default
	} {
		t.Run(tc.gate, func(t *testing.T) {
			bin, argvFile, _ := fakeSprint(t)
			t.Setenv("COCKPIT_COPILOT_BIN", bin)
			t.Setenv("COPILOT_HOME", t.TempDir())
			root := t.TempDir()
			dir := filepath.Join(root, ".tickets", "t-ab12")
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			plan := "# Plan\n\n## Sign-off\nTier: normal | Risk: none | Plan model: " + tc.gate + "\n\n## Approach\n1. do it\n" // t-3425: the stage's model
			if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
				t.Fatal(err)
			}
			s := newServer(config{token: bootTok, sprintBin: "/usr/bin/false", projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			resp := startSessionWithAgent(t, ts.URL, "t-ab12", "copilot", bootTok)
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("start: %d", resp.StatusCode)
			}
			resp.Body.Close()
			argv := waitFile(t, argvFile, 3*time.Second)
			lines := strings.Split(strings.TrimSpace(argv), "\n")
			var got []string
			for _, l := range lines[1:] {
				a := strings.TrimPrefix(l, "ARG:")
				if a == "--session-id" {
					break
				}
				got = append(got, a)
			}
			if strings.Join(got, " ") != strings.Join(tc.want, " ") {
				t.Fatalf("copilot argv before --session-id = %q, want %q (full argv %q)", got, tc.want, lines)
			}
			log, _ := os.ReadFile(filepath.Join(dir, ".cockpit-debug.log"))
			if skip := strings.Contains(string(log), "spawn model="+tc.gate+" omitted for copilot"); skip != tc.logSkip {
				t.Errorf("debug log skip line present=%v, want %v; log:\n%s", skip, tc.logSkip, log)
			}
		})
	}
}

// ── t-2e7e: session id resume/fresh + idle reaping ──────────────────────────

func writeTicketStatus(t *testing.T, root, ticket, status string) {
	t.Helper()
	dir := filepath.Join(root, ".tickets", ticket)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	body := "---\nid: " + ticket + "\nstatus: " + status + "\n---\n# test\n"
	if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestResolveClaudeSessionID(t *testing.T) {
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	// Hermetic claude store: resume-eligibility now depends on a conversation
	// file existing under CLAUDE_CONFIG_DIR (t-77d7), so pin it away from the
	// developer's real ~/.claude.
	claudeDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", claudeDir)
	s := newServer(config{projectRoot: root, stateDir: t.TempDir()})

	// No ticket.md at all → fresh, and the id gets persisted.
	id1, resuming := s.resolveClaudeSessionID("t-ab12")
	if resuming {
		t.Fatal("expected fresh (no status file), got resuming")
	}
	if !testUUIDRe.MatchString(id1) {
		t.Fatalf("id1 not a valid UUID: %q", id1)
	}
	persisted, err := os.ReadFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-session-id"))
	if err != nil || strings.TrimSpace(string(persisted)) != id1 {
		t.Fatalf("id1 not persisted correctly: %v %q", err, persisted)
	}

	// status: open (not in_progress) with a persisted id from above → still
	// fresh; a reopened ticket must never resume a stale, unrelated conversation.
	writeTicketStatus(t, root, "t-ab12", "open")
	id2, resuming := s.resolveClaudeSessionID("t-ab12")
	if resuming || id2 == id1 {
		t.Fatalf("expected a fresh id on status:open, got resuming=%v id=%q (was %q)", resuming, id2, id1)
	}

	// status: in_progress with a persisted id BUT no conversation file yet →
	// ghost id (minted before claude ever wrote a turn). Must NOT resume; must
	// reuse the same id for a fresh start rather than hand claude a --resume it
	// will reject (t-77d7).
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	idGhost, resuming := s.resolveClaudeSessionID("t-ab12")
	if resuming {
		t.Fatalf("expected fresh start for a ghost id (no conversation file), got resuming")
	}
	if idGhost != id2 {
		t.Fatalf("ghost fallback must reuse the persisted id %q, got %q", id2, idGhost)
	}

	// Now the conversation file exists → resume that exact id.
	writeClaudeConversation(t, claudeDir, id2)
	id3, resuming := s.resolveClaudeSessionID("t-ab12")
	if !resuming || id3 != id2 {
		t.Fatalf("expected resume of %q, got resuming=%v id=%q", id2, resuming, id3)
	}
}

// t-f15b (mirroring claude's t-77d7): copilot's resume signal is ticket
// status PLUS a real on-disk session (copilotSessionExists) — ticket
// in_progress + a persisted id is necessary but not sufficient; a ghost id
// (minted before copilot ever created a session, e.g. a crashed spawn) must
// fall back to fresh rather than retry a --resume copilot will reject. Own
// file, isolated from claude's (t-66b2).
func TestResolveCopilotSessionID(t *testing.T) {
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	// Hermetic copilot store, pinned away from the developer's real ~/.copilot.
	copilotHome := t.TempDir()
	t.Setenv("COPILOT_HOME", copilotHome)
	s := newServer(config{projectRoot: root, stateDir: t.TempDir()})

	// No ticket.md status yet → fresh, id persisted to the copilot-specific file.
	id1, resuming := s.resolveCopilotSessionIDIn(root, "t-ab12")
	if resuming {
		t.Fatal("expected fresh (no status file), got resuming")
	}
	if !testUUIDRe.MatchString(id1) {
		t.Fatalf("id1 not a valid UUID: %q", id1)
	}
	persisted, err := os.ReadFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id"))
	if err != nil || strings.TrimSpace(string(persisted)) != id1 {
		t.Fatalf("id1 not persisted correctly: %v %q", err, persisted)
	}

	// status: in_progress with a persisted id BUT no session-state dir yet →
	// ghost id (minted before copilot ever wrote a session, matching the
	// pre-t-f15b/t-66b2 argv-crash scenario). Must NOT resume; must reuse the
	// same id for a fresh start rather than hand copilot a --resume it will
	// reject with "No session, task, or name matched".
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	idGhost, resuming := s.resolveCopilotSessionIDIn(root, "t-ab12")
	if resuming {
		t.Fatalf("expected fresh start for a ghost id (no session-state dir), got resuming")
	}
	if idGhost != id1 {
		t.Fatalf("ghost fallback must reuse the persisted id %q, got %q", id1, idGhost)
	}

	// Now the session-state dir exists (copilot actually created it) → resume.
	writeCopilotSessionState(t, copilotHome, id1)
	id2, resuming := s.resolveCopilotSessionIDIn(root, "t-ab12")
	if !resuming || id2 != id1 {
		t.Fatalf("expected resume of %q, got resuming=%v id=%q", id1, resuming, id2)
	}

	// A prior claude session id for the same ticket must never leak into
	// copilot's resume — the two files are deliberately separate (t-66b2).
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-session-id"), []byte("claude-only-id\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	id3, resuming := s.resolveCopilotSessionIDIn(root, "t-ab12")
	if !resuming || id3 != id1 || id3 == "claude-only-id" {
		t.Fatalf("expected copilot resume to stay on its own id %q, got resuming=%v id=%q", id1, resuming, id3)
	}
}

// fakeCopilotDeadResume mirrors a real copilot install where the persisted id
// passes copilotSessionExists's directory check (session-state/<id>/ exists)
// but copilot itself rejects the --resume (t-6ce0's live-reproduced gap: the
// directory can exist without a matching row in copilot's real session-store.db
// index). --resume=<id> prints the exact real error text and exits immediately;
// any other invocation (the fresh-start retry) behaves like a normal
// long-running session.
func fakeCopilotDeadResume(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-copilot-dead-resume.sh")
	script := "#!/bin/sh\n" +
		"case \"$*\" in\n" +
		"  *--resume=*)\n" +
		"    printf 'Error: No session, task, or name matched .\\n'\n" +
		"    exit 1\n" +
		"    ;;\n" +
		"esac\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do :; done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// fakeCopilotHealthyResume behaves like a real, successfully-resumed session
// regardless of --resume vs fresh-start argv — used to prove a LEGITIMATE
// resume is never touched by the new grace-check/retry logic.
func fakeCopilotHealthyResume(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-copilot-healthy.sh")
	script := "#!/bin/sh\nprintf 'READY\\n'\nwhile IFS= read -r line; do :; done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// startSessionWithAgentBody is startSession plus an explicit agent field,
// returning the parsed {Session, Token} rather than just a status code
// (startSessionAgent, t-0d67, only returns the status code).
func startSessionWithAgentBody(t *testing.T, base, ticket, agent, token string) (sid, tok string, status int) {
	t.Helper()
	m := map[string]string{"ticket": ticket, "agent": agent}
	body, _ := json.Marshal(m)
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct{ Session, Token string }
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return out.Session, out.Token, resp.StatusCode
}

// t-6ce0: a copilot resume that copilotSessionExists's directory check
// wrongly trusted (the exact live-reproduced gap — a session-state directory
// exists with no matching session-store.db row) is transparently retried as a
// fresh start, all within the one POST /session/start call. The client must
// only ever see the working, second session.
func TestHandleStartRecoversFromDeadCopilotResume(t *testing.T) {
	bin := fakeCopilotDeadResume(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	copilotHome := t.TempDir()
	t.Setenv("COPILOT_HOME", copilotHome)
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	// Seed a persisted id whose session-state dir exists (passes the
	// proactive check) but has no real backing session — the live-reproduced
	// gap. staleID is deliberately the id fakeCopilotDeadResume rejects.
	staleID := "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
	idPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id")
	if err := os.WriteFile(idPath, []byte(staleID+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeCopilotSessionState(t, copilotHome, staleID)

	sid, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok)
	if status != http.StatusOK {
		t.Fatalf("start: want 200, got %d", status)
	}
	if sid == "" {
		t.Fatal("expected a session id back — the client must see the recovered session, not the failed one")
	}
	// The returned session must actually be alive (the retried fresh start),
	// not the dead one — poll for it to still be registered a moment later.
	time.Sleep(200 * time.Millisecond)
	s.mu.Lock()
	_, stillThere := s.sessions[sid]
	s.mu.Unlock()
	if !stillThere {
		t.Fatal("recovered session did not survive — recovery returned a dead session")
	}
	// The id file must now hold a DIFFERENT id than the stale one, so the next
	// start also takes the fresh-start path (no repeat failure, no loop).
	newID, err := os.ReadFile(idPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(newID)) == staleID {
		t.Fatal(".cockpit-copilot-session-id was not replaced after recovery")
	}
}

// fakeCopilotDeadResumeSlowExit prints the dead-resume error immediately, like
// fakeCopilotDeadResume, but then stays alive for well longer than
// copilotResumeGraceWindow before ever exiting — simulating t-2e84's
// live-reproduced Windows gap, where the daemon's own se.exited flag (set only
// inside readLoop() on PTY EOF) can lag the real process state. Within the
// grace window, se.exited is guaranteed still false here, while the failure
// text is already in the buffer — exactly the scenario the old exited-gated
// check missed.
func fakeCopilotDeadResumeSlowExit(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-copilot-dead-resume-slow.sh")
	script := "#!/bin/sh\n" +
		"case \"$*\" in\n" +
		"  *--resume=*)\n" +
		"    printf 'Error: No session, task, or name matched .\\n'\n" +
		"    sleep 5\n" +
		"    exit 1\n" +
		"    ;;\n" +
		"esac\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do :; done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-2e84: recovery must act on the failure text alone, without waiting for
// se.exited — a process that has printed the dead-resume error but hasn't
// been observed as exited yet (matching the live-reproduced Windows gap,
// simulated here via fakeCopilotDeadResumeSlowExit's deliberately slow exit)
// must still be recovered well within the grace window, not left to time out.
func TestHandleStartRecoversBeforeExitIsObserved(t *testing.T) {
	bin := fakeCopilotDeadResumeSlowExit(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	copilotHome := t.TempDir()
	t.Setenv("COPILOT_HOME", copilotHome)
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	staleID := "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff"
	idPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id")
	if err := os.WriteFile(idPath, []byte(staleID+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeCopilotSessionState(t, copilotHome, staleID)

	start := time.Now()
	sid, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok)
	elapsed := time.Since(start)
	if status != http.StatusOK || sid == "" {
		t.Fatalf("start: want 200 + session id, got %d %q", status, sid)
	}
	// Must recover well within copilotResumeGraceWindow (2s) — comfortably
	// less than the fake binary's 5s sleep, proving recovery didn't wait for
	// (or need) the slow-exiting process to actually exit first.
	if elapsed >= copilotResumeGraceWindow {
		t.Fatalf("recovery took %v — as long as the full grace window; it waited for exit instead of acting on the buffer content", elapsed)
	}
	newID, err := os.ReadFile(idPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(newID)) == staleID {
		t.Fatal(".cockpit-copilot-session-id was not replaced — recovery did not fire before exit was observed")
	}
}

// fakeCopilotDeadResumeDelayedOutput simulates the live-measured Windows gap
// (t-a4ed): a dead --resume attempt whose failure text doesn't land until
// partway through the grace window — writes nothing for half of it (matching the real
// live capture, where a dead resume spent its first ~2s producing only a
// TUI-init escape burst before the actual error text appeared around 2.9s in,
// likely a real network round-trip to GitHub's backend) before printing the
// error and exiting. t-2e84's original 2s window would have closed before
// this text ever appeared; this locks in the widened window actually
// catching it.
func fakeCopilotDeadResumeDelayedOutput(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-copilot-dead-resume-delayed.sh")
	script := "#!/bin/sh\n" +
		"case \"$*\" in\n" +
		"  *--resume=*)\n" +
		"    sleep 1\n" +
		"    printf 'Error: No session, task, or name matched .\\n'\n" +
		"    exit 1\n" +
		"    ;;\n" +
		"esac\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do :; done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-a4ed: recovery must catch a dead-resume failure that doesn't reveal
// itself until partway through the grace window, not just an instant one —
// the real live-reproduced Windows gap this ticket fixes.
func TestHandleStartRecoversFromDelayedDeadCopilotResume(t *testing.T) {
	bin := fakeCopilotDeadResumeDelayedOutput(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	copilotHome := t.TempDir()
	t.Setenv("COPILOT_HOME", copilotHome)
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	// t-67a6: window and delay scaled together from 6s/3s, so the text still lands halfway through the window.
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir(), resumeGrace: 2 * time.Second})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	staleID := "cccccccc-dddd-4eee-8fff-000000000000"
	idPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id")
	if err := os.WriteFile(idPath, []byte(staleID+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeCopilotSessionState(t, copilotHome, staleID)

	sid, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok)
	if status != http.StatusOK || sid == "" {
		t.Fatalf("start: want 200 + session id, got %d %q", status, sid)
	}
	newID, err := os.ReadFile(idPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(newID)) == staleID {
		t.Fatal(".cockpit-copilot-session-id was not replaced — the delayed failure text was never caught within the grace window")
	}
}

// t-6ce0: a LEGITIMATE copilot resume (the process stays alive) must never be
// touched by the grace-check — same session returned, id file unchanged.
func TestHandleStartDoesNotRetryHealthyCopilotResume(t *testing.T) {
	bin := fakeCopilotHealthyResume(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	copilotHome := t.TempDir()
	t.Setenv("COPILOT_HOME", copilotHome)
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir(), resumeGrace: time.Second}) // t-67a6: scaled from the 6s default
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	realID := "11111111-2222-4333-8444-555555555555"
	idPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id")
	if err := os.WriteFile(idPath, []byte(realID+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeCopilotSessionState(t, copilotHome, realID)

	start := time.Now()
	sid, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok)
	elapsed := time.Since(start)
	if status != http.StatusOK || sid == "" {
		t.Fatalf("start: want 200 + session id, got %d %q", status, sid)
	}
	// A healthy resume never exits, so the grace-check must run the FULL
	// window before giving up and returning it — proves the wait actually
	// happened (not skipped), while still returning the original session.
	if elapsed < s.cfg.resumeGrace {
		t.Fatalf("expected the full %v grace window for a still-running resume, took %v", s.cfg.resumeGrace, elapsed)
	}
	got, err := os.ReadFile(idPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(got)) != realID {
		t.Fatalf(".cockpit-copilot-session-id changed for a healthy resume: got %q, want %q", got, realID)
	}
}

// t-577e: a copilot ticket that is in_progress but has no resumable session
// starts fresh with "sprint continue", an open one with "sprint start".
func TestSpawnCopilotContinuesInProgressTicketWithoutSession(t *testing.T) {
	for _, tc := range []struct{ status, prompt string }{
		{"in_progress", "sprint continue t-ab12"},
		{"open", "sprint start t-ab12"},
	} {
		t.Run(tc.status, func(t *testing.T) {
			bin, argvFile, _ := fakeSprint(t)
			root := t.TempDir()
			writeTicketStatus(t, root, "t-ab12", tc.status)
			t.Setenv("COPILOT_HOME", t.TempDir())
			t.Setenv("COCKPIT_COPILOT_BIN", bin)
			s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })

			if _, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok); status != http.StatusOK {
				t.Fatalf("start: %d", status)
			}
			argv := waitFile(t, argvFile, 3*time.Second)
			if !strings.Contains(argv, "ARG:--interactive\nARG:"+tc.prompt+"\n") {
				t.Fatalf("argv %q lacks --interactive %q", argv, tc.prompt)
			}
		})
	}
}

// t-6ce0: claude/pi (and any copilot FRESH start) must never enter the
// grace-check at all — proves the copilotResumeAttempt scoping is a real
// guard, not decorative. If claude were subjected to the same grace-check by
// mistake, this start would take at least copilotResumeGraceWindow to return.
func TestHandleStartNeverGraceChecksNonCopilotAgent(t *testing.T) {
	sprintBin, _, _ := fakeSprint(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir()) // empty store — resolveClaudeSessionID falls back to a fresh start
	s := newServer(config{token: bootTok, sprintBin: sprintBin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	start := time.Now()
	sid, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "claude", bootTok)
	elapsed := time.Since(start)
	if status != http.StatusOK || sid == "" {
		t.Fatalf("start: want 200 + session id, got %d %q", status, sid)
	}
	if elapsed >= copilotResumeGraceWindow {
		t.Fatalf("claude start took %v — as long as the copilot grace window; the scoping guard is not working", elapsed)
	}
}

// writeCopilotSessionState creates a fake real copilot session directory for
// sid under home, mirroring copilot's real layout
// (<home>/session-state/<sid>/, verified live against an actual `copilot`
// install — see research.md). The directory just needs to exist; copilotSessionExists
// only checks presence, not contents.
func writeCopilotSessionState(t *testing.T, home, sid string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(home, "session-state", sid), 0o755); err != nil {
		t.Fatal(err)
	}
}

func TestCopilotSessionExists(t *testing.T) {
	home := t.TempDir()

	// Empty id/home are never resumable.
	if copilotSessionExists(home, "") {
		t.Fatal("empty sid must not be resumable")
	}
	if copilotSessionExists("", "some-id") {
		t.Fatal("empty home must not be resumable")
	}
	// No session-state dir yet (the crashed-spawn / ghost-id case).
	sid := "c9b27a3d-6e6b-442d-a75d-274506f3fd86"
	if copilotSessionExists(home, sid) {
		t.Fatalf("sid %q must not be resumable before its session-state dir exists", sid)
	}
	// After the real session-state dir lands, it is resumable.
	writeCopilotSessionState(t, home, sid)
	if !copilotSessionExists(home, sid) {
		t.Fatalf("sid %q must be resumable once its session-state dir exists", sid)
	}
	// A different id is still not resumable — the check is id-specific.
	if copilotSessionExists(home, "00000000-0000-4000-8000-000000000000") {
		t.Fatal("an unrelated id must not be reported resumable")
	}
	// A plain FILE named after the id (not a directory) must not count.
	fileSid := "1f6f6f0e-6f0a-4b0a-9c0a-6f0a4b0a9c0a"
	if err := os.MkdirAll(filepath.Join(home, "session-state"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "session-state", fileSid), []byte("not a dir"), 0o644); err != nil {
		t.Fatal(err)
	}
	if copilotSessionExists(home, fileSid) {
		t.Fatal("a plain file (not a directory) must not count as a real session")
	}
}

func TestCopilotHomeDir(t *testing.T) {
	t.Setenv("COPILOT_HOME", "/custom/copilot/home")
	if got := copilotHomeDir(); got != "/custom/copilot/home" {
		t.Fatalf("COPILOT_HOME override not honored: got %q", got)
	}
	t.Setenv("COPILOT_HOME", "")
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skip("no home dir resolvable in this environment")
	}
	want := filepath.Join(home, ".copilot")
	if got := copilotHomeDir(); got != want {
		t.Fatalf("default copilot home: got %q, want %q", got, want)
	}
}

// writeClaudeConversation creates a fake persisted claude conversation for sid
// under configDir, mirroring claude's real layout
// (<configDir>/projects/<encoded-cwd>/<sid>.jsonl). The project-dir name is
// arbitrary: claudeConversationExists globs by session id across all projects,
// so the encoded cwd doesn't matter to the check.
func writeClaudeConversation(t *testing.T, configDir, sid string) {
	t.Helper()
	dir := filepath.Join(configDir, "projects", "-some-proj")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, sid+".jsonl"), []byte(`{"sessionId":"`+sid+`"}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestClaudeConversationExists(t *testing.T) {
	configDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", configDir)

	// Empty id is never resumable.
	if claudeConversationExists("") {
		t.Fatal("empty sid must not be resumable")
	}
	// No file yet.
	sid := "c9b27a3d-6e6b-442d-a75d-274506f3fd86"
	if claudeConversationExists(sid) {
		t.Fatalf("sid %q must not be resumable before its conversation exists", sid)
	}
	// After the conversation file lands, it is resumable.
	writeClaudeConversation(t, configDir, sid)
	if !claudeConversationExists(sid) {
		t.Fatalf("sid %q must be resumable once its .jsonl exists", sid)
	}
	// A different id is still not resumable — the check is id-specific.
	if claudeConversationExists("00000000-0000-4000-8000-000000000000") {
		t.Fatal("an unrelated id must not be reported resumable")
	}
}

func TestSpawnResumesPersistedSessionOnlyWhenInProgress(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "open")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	// First spawn: status is "open" → fresh --session-id.
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	var firstOut struct{ Session, Token string }
	if err := json.NewDecoder(resp.Body).Decode(&firstOut); err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	argv := waitFile(t, argvFile, 3*time.Second)
	firstID := assertFreshSpawnArgv(t, argv, "sprint start t-ab12")

	// t-c6fa: end the first session before spawning again -- a real second
	// Start/Resume only ever happens after the prior session has ended (the
	// single-pane UI never lets a live session's own card be re-clicked), and
	// since t-c6fa the daemon now ATTACHES to a same-ticket session that's
	// still live rather than spawning a second one -- leaving it live here
	// would attach instead of exercising the fresh-vs-resume decision below.
	killReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+firstOut.Session+"/kill", nil)
	killReq.Header.Set("Authorization", "Bearer "+firstOut.Token)
	kr, err := http.DefaultClient.Do(killReq)
	if err != nil {
		t.Fatal(err)
	}
	kr.Body.Close()
	if kr.StatusCode != http.StatusNoContent {
		t.Fatalf("kill first session: want 204, got %d", kr.StatusCode)
	}

	// Flip to in_progress (as the real sprint skill would) and spawn again —
	// must resume the SAME id via --resume, never --fork-session.
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	// Resume is now gated on a persisted conversation existing (t-77d7); pin a
	// hermetic claude store and plant the conversation for firstID so the real
	// resume path is exercised rather than the ghost-id fresh-start fallback.
	claudeDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", claudeDir)
	writeClaudeConversation(t, claudeDir, firstID)
	if err := os.Truncate(argvFile, 0); err != nil {
		t.Fatal(err)
	}
	resp2 := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("second start: %d", resp2.StatusCode)
	}
	resp2.Body.Close()
	argv2 := waitFile(t, argvFile, 3*time.Second)
	want := "ARGC:2\nARG:--resume\nARG:" + firstID + "\n"
	if argv2 != want {
		t.Fatalf("resume argv = %q, want %q", argv2, want)
	}
	if strings.Contains(argv2, "--fork-session") {
		t.Fatalf("resume argv must never include --fork-session: %q", argv2)
	}
}

// TestSpawnStartsFreshWhenPersistedSessionHasNoConversation is the t-77d7
// regression: an in_progress ticket whose persisted id names no resumable
// conversation (minted before claude ever wrote a turn) must start FRESH via
// --session-id + the sprint-continue prompt (t-577e: `sprint start` refuses an
// in_progress ticket), never `--resume <id>` — which claude rejects with "No
// conversation found with session ID".
func TestSpawnStartsFreshWhenPersistedSessionHasNoConversation(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	// in_progress with a persisted id, but the claude store is empty (hermetic).
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	if err := os.MkdirAll(filepath.Join(root, ".tickets", "t-ab12"), 0o755); err != nil {
		t.Fatal(err)
	}
	ghostID := "c9b27a3d-6e6b-442d-a75d-274506f3fd86"
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-session-id"), []byte(ghostID+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir()) // empty store → no conversation for ghostID

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	resp.Body.Close()
	argv := waitFile(t, argvFile, 3*time.Second)

	if strings.Contains(argv, "--resume") {
		t.Fatalf("ghost id must not trigger --resume: %q", argv)
	}
	// Fresh start reuses the SAME persisted id (not a newly minted one).
	usedID := assertFreshSpawnArgv(t, argv, "sprint continue t-ab12")
	if usedID != ghostID {
		t.Fatalf("fresh fallback must reuse the persisted id %q, got %q", ghostID, usedID)
	}
}

// fakeAgentThatSaves simulates a real agent responding to the daemon's
// injected save prompt: on seeing that specific text on stdin, it prints the
// exact marker line (t-2e7e). Never exits on its own (like fakeSprint), so
// the test controls its lifetime entirely via the reaper/kill.
func fakeAgentThatSaves(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-saves.sh")
	script := "#!/bin/sh\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*) printf '" + cockpitSaveMarker + "\\n' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// fakeAgentThatIgnores never responds to anything on stdin — used to exercise
// the save-fallback force-kill path (t-2e7e).
func fakeAgentThatIgnores(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-ignores.sh")
	script := "#!/bin/sh\nprintf 'READY\\n'\ncat >/dev/null\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-deff: Save & End (no idle timer any more) ends a session whose agent prints the save marker.
func TestSaveAndEndKillsAfterSaveMarker(t *testing.T) {
	t.Parallel()
	bin := fakeAgentThatSaves(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 3 * time.Second,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if code, body := postSaveAndEnd(t, ts.URL, out.Session, out.Token); code != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d %s", code, body)
	}

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			// t-d9e6: reaped on purpose — not offered after a restart.
			waitSnapshotGone(t, s, "t-ab12")
			waitEvent(t, out.Session, "session.saved", map[string]string{"by": "marker"}) // t-8854
			waitEvent(t, out.Session, "session.exited", map[string]string{"reason": "killed"})
			return // saved and ended — success
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("Save & End with a responsive fake agent never ended the session")
}

func TestSaveAndEndFallbackKillsWhenMarkerNeverAppears(t *testing.T) {
	t.Parallel()
	bin := fakeAgentThatIgnores(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 200 * time.Millisecond,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if code, body := postSaveAndEnd(t, ts.URL, out.Session, out.Token); code != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d %s", code, body)
	}

	// saveFallback (200ms) + generous margin.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			return // fallback force-killed it — success
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("Save & End with an unresponsive fake agent was never fallback-killed")
}

// fakeAgentThatTouches simulates a full-screen TUI (pi) that saves state on the
// prompt but NEVER emits a clean marker line the claude-tuned parser survives:
// on the save prompt it touches a watched state file (plan.md, relative to its
// cwd) and prints only non-marker chatter. The ONLY way a session with this
// agent can end before saveFallback is the t-2c9e file-settle path.
func fakeAgentThatTouches(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-touches.sh")
	script := "#!/bin/sh\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*) touch .tickets/t-ab12/plan.md ; printf 'saved to files (no clean marker)\\n' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-2c9e: the interactive Save & End endpoint ends a session that saved its
// state to disk WITHOUT a clean marker line (the pi case) — via file-settle,
// well before the fallback. saveFallback is set large so a pass can only come
// from file-settle, not the fallback timer.
func TestSaveAndEndFileSettleEndsSession(t *testing.T) {
	t.Parallel()
	bin := fakeAgentThatTouches(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 30 * time.Second, saveQuiesce: 200 * time.Millisecond,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// Trigger the interactive daemon-side Save & End.
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if r.StatusCode != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d", r.StatusCode)
	}
	r.Body.Close()

	// Ends via file-settle (touch + ~200ms quiesce + poll) — must be well under
	// the 30s fallback. 8s is generous margin over the 500ms poll cadence.
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			// t-d9e6: ended on purpose — not offered after a restart.
			waitSnapshotGone(t, s, "t-ab12")
			waitEvent(t, out.Session, "session.saved", map[string]string{"by": "file-settle"}) // t-8854
			return                                                                             // ended via file-settle — success
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("save-and-end did not end the session via file-settle before the deadline (fallback was 30s)")
}

// fakeAgentStuckUnauthenticated never exits and, on receiving the save prompt,
// re-prints copilot's real "not logged in" text instead of acting on it —
// touches no file, emits no clean marker (t-af51's exact reported shape).
func fakeAgentStuckUnauthenticated(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-stuck.sh")
	script := "#!/bin/sh\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*) printf 'Please use /login to sign in to use Copilot.\\n' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-af51: a copilot session stuck at its own "not logged in" prompt never
// exits, never touches a watched file, never emits the save marker — without
// the copilotNeedsLogin short-circuit, saveAndEnd would wait out the full
// (large, here) saveFallback. saveQuiesce/idle intervals set large too, so a
// pass can only come from the login-detection short-circuit, not another path.
func TestSaveAndEndDetectsCopilotNotLoggedIn(t *testing.T) {
	bin := fakeAgentStuckUnauthenticated(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 30 * time.Second, saveQuiesce: time.Hour,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionWithAgent(t, ts.URL, "t-ab12", "copilot", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if r.StatusCode != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d", r.StatusCode)
	}
	r.Body.Close()

	// Must end via the login short-circuit within a handful of 500ms poll
	// ticks — 8s margin, well under the 30s fallback and saveQuiesce=1h
	// (so file-settle/marker paths cannot be what ends it).
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			return // ended via the login-detection short-circuit — success
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("save-and-end did not short-circuit on copilot's not-logged-in output before the deadline (fallback was 30s)")
}

// fakeAgentPreLoginStuck prints copilot's real "not logged in" text ONCE, at
// spawn — before any save prompt is ever sent — then never repeats it, even
// when it receives the save prompt (t-acc5's exact reported shape: the
// realistic sequence, unlike fakeAgentStuckUnauthenticated above which only
// prints the text IN RESPONSE TO the save prompt).
func fakeAgentPreLoginStuck(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-prelogin-stuck.sh")
	script := "#!/bin/sh\n" +
		"printf 'Please use /login to sign in to use Copilot.\\n'\n" +
		"while IFS= read -r line; do :; done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-acc5: the realistic case t-af51 missed — copilot shows "not logged in" at
// spawn, well before Save & End is ever clicked, and never repeats itself in
// response to the save prompt. Without the pre-check (scanning a tail of
// se.buf as it stands before writing the prompt), this would wait out the
// full saveFallback exactly like the live-reproduced Windows VM bug.
func TestSaveAndEndDetectsPreExistingCopilotNotLoggedIn(t *testing.T) {
	bin := fakeAgentPreLoginStuck(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 30 * time.Second, saveQuiesce: time.Hour,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionWithAgent(t, ts.URL, "t-ab12", "copilot", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// Give the fake binary a moment to print its one-shot login line BEFORE
	// Save & End is invoked — this is the whole point of the test.
	time.Sleep(200 * time.Millisecond)

	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if r.StatusCode != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d", r.StatusCode)
	}
	r.Body.Close()

	// Must end almost immediately (the pre-check fires before the prompt is
	// even written) — well under the 30s fallback and saveQuiesce=1h.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			return // ended via the pre-check short-circuit — success
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("save-and-end did not short-circuit on a PRE-EXISTING not-logged-in state before the deadline (fallback was 30s)")
}

// fakeAgentRecoveredLogin prints copilot's login text once at spawn, then
// (simulating a mid-session `/login`) floods enough real output to push that
// mention well outside copilotLoginTailWindow, then behaves like a normal
// healthy session that saves via file-settle when asked.
func fakeAgentRecoveredLogin(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-recovered.sh")
	script := "#!/bin/sh\n" +
		"printf 'Please use /login to sign in to use Copilot.\\n'\n" +
		// Flood well past copilotLoginTailWindow (4096 bytes) so the early
		// mention is pushed out of the tail the pre-check scans.
		"i=0; while [ $i -lt 200 ]; do printf 'working on the task, line %d of real output...\\n' \"$i\"; i=$((i+1)); done\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*) touch .tickets/t-ab12/plan.md ; printf 'saved to files (no clean marker)\\n' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-acc5: a session that mentioned the login text early but has since
// recovered (ran /login, did substantial real work) must NOT be
// short-circuited by that stale early mention — proves the tail-window
// scoping is a real guard against false positives, not just a detection
// widening with no safety limit.
func TestSaveAndEndDoesNotFalsePositiveOnStaleLoginMention(t *testing.T) {
	bin := fakeAgentRecoveredLogin(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 6 * time.Second, saveQuiesce: 200 * time.Millisecond,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionWithAgent(t, ts.URL, "t-ab12", "copilot", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// Let the flood of "real work" output finish before Save & End.
	time.Sleep(300 * time.Millisecond)

	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if r.StatusCode != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d", r.StatusCode)
	}
	r.Body.Close()

	// Must end via file-settle (the healthy path), not an immediate
	// short-circuit — if it ends in well under saveQuiesce's 200ms, the
	// pre-check false-fired on the stale early mention.
	minHealthyEnd := time.Now().Add(150 * time.Millisecond)
	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			if time.Now().Before(minHealthyEnd) {
				t.Fatal("session ended suspiciously fast — the pre-check likely false-fired on the stale early login mention")
			}
			return // ended via file-settle — success, not a false positive
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("save-and-end did not end via file-settle before the deadline (fallback was 6s)")
}

// t-af51: the login-text short-circuit is scoped to agent=="copilot" — a
// claude session printing the exact same words must NOT be short-circuited,
// proving the scoping guard is real, not decorative. saveFallback is small
// (2s) so the test finishes quickly, ending via the normal fallback path.
func TestSaveAndEndDoesNotShortCircuitNonCopilotAgent(t *testing.T) {
	t.Parallel()
	bin := fakeAgentStuckUnauthenticated(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 2 * time.Second, saveQuiesce: time.Hour,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok) // default agent: claude
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	if r.StatusCode != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d", r.StatusCode)
	}
	r.Body.Close()

	// Must survive at least 1s (well past the 500ms poll cadence) — if the
	// scoping guard were missing, the session would end almost immediately
	// just like the copilot test above.
	time.Sleep(1 * time.Second)
	s.mu.Lock()
	_, stillThere := s.sessions[out.Session]
	s.mu.Unlock()
	if !stillThere {
		t.Fatal("claude session was short-circuited on copilot's login text — the agent==\"copilot\" scoping guard is not working")
	}
}

// startSessionWithAgent is startSession plus an agent field on the request body.
func startSessionWithAgent(t *testing.T, base, ticket, agent, token string) *http.Response {
	t.Helper()
	m := map[string]string{"ticket": ticket, "agent": agent}
	body, _ := json.Marshal(m)
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

// t-2c9e: the save-and-end endpoint is gated by the session token (like /input),
// not the boot token or the status token.
func TestSaveAndEndEndpointRequiresToken(t *testing.T) {
	bin := fakeAgentThatIgnores(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token, PreviewToken string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	for _, tok := range []string{"", "nope", bootTok} {
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		got := r.StatusCode
		r.Body.Close()
		if got != http.StatusUnauthorized {
			t.Fatalf("save-and-end with token %q: want 401, got %d", tok, got)
		}
	}
	// The real session token is accepted.
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	got := r.StatusCode
	r.Body.Close()
	if got != http.StatusAccepted {
		t.Fatalf("save-and-end with session token: want 202, got %d", got)
	}
}

// fakeAgentThatWritesBurst simulates a multi-file save in progress: on the save
// prompt it touches a watched file repeatedly (every ~300ms for ~3s) then stops.
// Used to prove the t-2c9e debounce HOLDS through continued writes — the core
// safety property: the session must NOT be killed mid-write (which would
// truncate a multi-file save); it may only end after writes quiesce.
func fakeAgentThatWritesBurst(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-burst.sh")
	script := "#!/bin/sh\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*)\n" +
		"      i=0\n" +
		"      while [ $i -lt 10 ]; do touch .tickets/t-ab12/plan.md; sleep 0.3; i=$((i+1)); done\n" +
		"      printf 'burst done (no marker)\\n' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// t-2c9e core safety: while the agent is actively writing the state files, the
// debounce must keep the session ALIVE (a mid-write kill would truncate a
// multi-file save). The session may end only AFTER writes quiesce.
func TestSaveAndEndDebounceHoldsThroughContinuedWrites(t *testing.T) {
	t.Parallel()
	bin := fakeAgentThatWritesBurst(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 30 * time.Second, saveQuiesce: 1 * time.Second,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()

	alive := func() bool {
		s.mu.Lock()
		_, ok := s.sessions[out.Session]
		s.mu.Unlock()
		return ok
	}

	// Wait for the first write (the burst has begun), then sleep PAST one full
	// quiesce window (1s) while writes are still ongoing (~3s burst). If the
	// debounce is correct, continued writes keep resetting it → still alive. A
	// broken/first-write-fires debounce would have killed it by now.
	planPath := filepath.Join(root, ".tickets", "t-ab12", "plan.md")
	wDeadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(wDeadline) {
		if _, err := os.Stat(planPath); err == nil {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if _, err := os.Stat(planPath); err != nil {
		t.Fatal("burst agent never wrote plan.md")
	}
	time.Sleep(1500 * time.Millisecond) // > saveQuiesce, still inside the ~3s burst
	if !alive() {
		t.Fatal("session ended DURING the continuous-write burst — debounce fired mid-save (would truncate a multi-file write)")
	}

	// Once the burst stops and writes quiesce (~1s), it must end — under 30s fallback.
	deadline := time.Now().Add(12 * time.Second)
	for time.Now().Before(deadline) {
		if !alive() {
			return // ended after quiesce — success
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("session never ended after the write burst quiesced (file-settle should have fired post-burst)")
}

// fakeAgentWithStaleMarker prints the exact marker line unprompted, early in
// its own output (simulating an unrelated earlier mention of this feature's
// own marker string), then goes unresponsive like fakeAgentThatIgnores. Used
// to prove saveAndEndIdle only counts output written AFTER its save prompt
// (t-2e7e regression: a naive whole-buffer scan would false-kill instantly).
func fakeAgentWithStaleMarker(t *testing.T) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-stale-marker.sh")
	// The trailing "sleep 1" guarantees the marker line lands in se.buf and
	// this process goes quiet before the test sends Save & End.
	script := "#!/bin/sh\n" +
		"printf '" + cockpitSaveMarker + "\\n'\n" +
		"sleep 1\n" +
		"cat >/dev/null\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

func TestSaveAndEndIgnoresMarkerPredatingTheSavePrompt(t *testing.T) {
	t.Parallel()
	bin := fakeAgentWithStaleMarker(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		// saveFallback deliberately longer than saveAndEnd's fixed 500ms poll
		// interval, so the "early" check below lands after at least one real poll
		// (where a whole-buffer-scan bug would already have false-killed) but well
		// before the fallback would kill it anyway — otherwise the fallback alone
		// could mask a broken marker scan.
		saveFallback: 6 * time.Second,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	// The stale marker lands in se.buf before the save prompt: let the fake agent print it and go quiet
	// (its sleep 1), then Save & End, then wait past one 500ms poll tick, so a whole-buffer scan bug would
	// already have false-killed by now.
	time.Sleep(2 * time.Second)
	if code, body := postSaveAndEnd(t, ts.URL, out.Session, out.Token); code != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d %s", code, body)
	}
	time.Sleep(1500 * time.Millisecond)
	s.mu.Lock()
	_, stillThereEarly := s.sessions[out.Session]
	s.mu.Unlock()
	if !stillThereEarly {
		t.Fatal("session was killed on a stale marker line that predates any save prompt")
	}

	// It must still end eventually via the fallback (the agent never responds
	// to the real save prompt either) — proving Save & End did run.
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("session was never ended via the fallback path")
}

// TestSaveAndEndAbortsWhenHumanReturnsMidSave proves saveAndEnd honors
// plan.md's stated guarantee ("any real activity resets it") even after the
// save-and-kill sequence has already begun (t-2e7e, reviewer-caught: the
// original implementation only checked activity BEFORE starting the
// sequence, never during the wait for the save marker/fallback).
func TestSaveAndEndAbortsWhenHumanReturnsMidSave(t *testing.T) {
	t.Parallel()
	bin := fakeAgentThatIgnores(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	// saveFallback(4s) puts the kill deadline 4s after Save & End starts; the human's input lands well before it, and the
	// abort happens within one 100ms poll tick, so the session must survive past that deadline.
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: 4 * time.Second,
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	s.mu.Lock()
	_, ok := s.sessions[out.Session]
	s.mu.Unlock()
	if !ok {
		t.Fatal("session already gone before the human could respond")
	}
	reapSeen := time.Now()
	if code, body := postSaveAndEnd(t, ts.URL, out.Session, out.Token); code != http.StatusAccepted {
		t.Fatalf("save-and-end: want 202, got %d %s", code, body)
	}
	time.Sleep(300 * time.Millisecond)

	// A human sends real input mid-wait — this must abort the pending kill.
	inReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/input", strings.NewReader("still here\n"))
	inReq.Header.Set("Authorization", "Bearer "+out.Token)
	ir, err := http.DefaultClient.Do(inReq)
	if err != nil {
		t.Fatal(err)
	}
	ir.Body.Close()
	if ir.StatusCode != http.StatusNoContent {
		t.Fatalf("input: want 204, got %d", ir.StatusCode)
	}

	// Confirm the session survives past what would have been the fallback kill (Save & End start + saveFallback 4s).
	time.Sleep(time.Until(reapSeen.Add(4500 * time.Millisecond)))
	s.mu.Lock()
	_, stillThere := s.sessions[out.Session]
	s.mu.Unlock()
	if !stillThere {
		t.Fatal("session was killed even though a human sent real input mid-save-wait")
	}
}

// ── t-b19b: preview pane path safety + auth ─────────────────────────────────

func TestPreviewRootFor(t *testing.T) {
	root := t.TempDir()
	appDir := filepath.Join(root, "examples", "foo")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	indexFile := filepath.Join(appDir, "index.html")
	if err := os.WriteFile(indexFile, []byte("<html></html>"), 0o644); err != nil {
		t.Fatal(err)
	}

	// Happy path: the reported file's containing directory, resolved.
	got, ok := previewRootFor(indexFile, root)
	if !ok {
		t.Fatal("expected ok for a file under projectRoot")
	}
	wantResolved, _ := filepath.EvalSymlinks(appDir)
	if got != wantResolved {
		t.Fatalf("got %q, want %q", got, wantResolved)
	}

	// Relative path rejected outright — PREVIEW_FILE must report an absolute path.
	if _, ok := previewRootFor("examples/foo/index.html", root); ok {
		t.Fatal("expected relative path to be rejected")
	}

	// Outside projectRoot entirely.
	outside := t.TempDir()
	outsideFile := filepath.Join(outside, "index.html")
	os.WriteFile(outsideFile, []byte("x"), 0o644)
	if _, ok := previewRootFor(outsideFile, root); ok {
		t.Fatal("expected a path outside projectRoot to be rejected")
	}

	// Nonexistent directory.
	if _, ok := previewRootFor(filepath.Join(root, "does", "not", "exist", "index.html"), root); ok {
		t.Fatal("expected a nonexistent directory to be rejected")
	}

	// Symlink escape: a directory INSIDE projectRoot that's actually a symlink
	// pointing outside it must not be accepted just because its unresolved
	// path looks contained.
	escapeLink := filepath.Join(root, "escape")
	if err := os.Symlink(outside, escapeLink); err != nil {
		t.Skipf("symlink not supported on this platform: %v", err)
	}
	escapeFile := filepath.Join(escapeLink, "index.html")
	if _, ok := previewRootFor(escapeFile, root); ok {
		t.Fatal("expected a symlink escaping projectRoot to be rejected")
	}
}

// t-8e73: a worktree session's files live in a SIBLING directory of the main checkout, so the
// project root alone can never contain them — previewRootFor must accept any of several roots.
func TestPreviewRootForMultipleRoots(t *testing.T) {
	main := t.TempDir()
	wt := t.TempDir() // stands in for a sibling worktree: not under `main`
	wtFile := filepath.Join(wt, "site", "index.html")
	if err := os.MkdirAll(filepath.Dir(wtFile), 0o755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(wtFile, []byte("x"), 0o644)

	// The bug: with only the main checkout allowed, the worktree file is rejected.
	if _, ok := previewRootFor(wtFile, main); ok {
		t.Fatal("a file outside the only allowed root must be rejected")
	}
	// The fix: allowed once the session's own worktree is an allowed root too.
	got, ok := previewRootFor(wtFile, main, wt)
	if !ok {
		t.Fatal("a file under the second allowed root must be accepted")
	}
	want, _ := filepath.EvalSymlinks(filepath.Dir(wtFile))
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
	// Empty roots are ignored (a session without a cwd must not allow "everything").
	if _, ok := previewRootFor(wtFile, "", main); ok {
		t.Fatal("an empty root must be ignored, not treated as allow-all")
	}
	if _, ok := previewRootFor(wtFile); ok {
		t.Fatal("no roots at all must allow nothing")
	}
	// Still rejected with extra roots: outside every root, relative, nonexistent.
	other := t.TempDir()
	otherFile := filepath.Join(other, "index.html")
	os.WriteFile(otherFile, []byte("x"), 0o644)
	if _, ok := previewRootFor(otherFile, main, wt); ok {
		t.Fatal("a file outside every allowed root must be rejected")
	}
	if _, ok := previewRootFor("site/index.html", main, wt); ok {
		t.Fatal("a relative path must be rejected")
	}
	if _, ok := previewRootFor(filepath.Join(wt, "nope", "index.html"), main, wt); ok {
		t.Fatal("a nonexistent directory must be rejected")
	}
	// Symlink escape from the SECOND root: a dir inside the worktree pointing outside every root.
	link := filepath.Join(wt, "escape")
	if err := os.Symlink(other, link); err != nil {
		t.Skipf("symlink not supported on this platform: %v", err)
	}
	if _, ok := previewRootFor(filepath.Join(link, "index.html"), main, wt); ok {
		t.Fatal("a symlink escaping the worktree must be rejected")
	}
}

// t-8e73, end to end: a session started in a real linked worktree (a sibling dir of the main checkout,
// exactly the reported layout) can preview its own worktree's files, and a session's extra root is its
// own cwd only.
func TestPreviewRootWorktreeSession(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: the worktree must physically hold the ticket dir to be startable

	wtSite := filepath.Join(wt, "site")
	mainSite := filepath.Join(root, "site")
	for _, d := range []string{wtSite, mainSite} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	wtFile := filepath.Join(wtSite, "index.html")
	mainFile := filepath.Join(mainSite, "index.html")
	os.WriteFile(wtFile, []byte("<html>worktree</html>"), 0o644)
	os.WriteFile(mainFile, []byte("<html>main</html>"), 0o644)
	outsideFile := filepath.Join(t.TempDir(), "index.html")
	os.WriteFile(outsideFile, []byte("x"), 0o644)

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	start := func(cwd string) (sid, tok, ptok string) {
		resp := startSessionCwd(t, ts.URL, "t-ab12", cwd, bootTok)
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			b, _ := io.ReadAll(resp.Body)
			t.Fatalf("start in %q: want 200, got %d: %s", cwd, resp.StatusCode, b)
		}
		var out struct{ Session, Token, PreviewToken string }
		json.NewDecoder(resp.Body).Decode(&out)
		return out.Session, out.Token, out.PreviewToken
	}
	setRoot := func(sid, tok, path string) int {
		body, _ := json.Marshal(map[string]string{"path": path})
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+sid+"/preview-root", bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}

	// Session in the WORKTREE.
	sid, tok, ptok := start(wt)
	if got := setRoot(sid, tok, wtFile); got != http.StatusNoContent {
		t.Fatalf("worktree file from a worktree session: want 204, got %d", got)
	}
	r, err := http.Get(ts.URL + "/session/" + sid + "/preview/" + ptok + "/index.html")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(r.Body)
	r.Body.Close()
	if r.StatusCode != http.StatusOK || string(b) != "<html>worktree</html>" {
		t.Fatalf("serving the worktree file: status=%d body=%q", r.StatusCode, b)
	}
	if got := setRoot(sid, tok, mainFile); got != http.StatusNoContent {
		t.Fatalf("main-checkout file from a worktree session (regression): want 204, got %d", got)
	}
	if got := setRoot(sid, tok, outsideFile); got != http.StatusBadRequest {
		t.Fatalf("a path outside both roots: want 400, got %d", got)
	}
	killAllSessions(s)

	// Session in the MAIN checkout must not reach into the worktree.
	sid2, tok2, _ := start("")
	if got := setRoot(sid2, tok2, wtFile); got != http.StatusBadRequest {
		t.Fatalf("a main-checkout session previewing a worktree file: want 400, got %d", got)
	}
	if got := setRoot(sid2, tok2, mainFile); got != http.StatusNoContent {
		t.Fatalf("main-checkout file from a main-checkout session: want 204, got %d", got)
	}
}

// t-8e73 review finding: the persisted .cockpit-cwd lives in .tickets/ where the agent can write. A tampered
// value must NOT widen the preview — se.cwd is re-validated against the project root / a live
// `git worktree list` when the preview root is set (defence in depth behind the spawn-time check, t-6a45) —
// while a persisted REAL worktree still works.
func TestPreviewRootIgnoresTamperedPersistedCwd(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root) // real repo + real sibling worktree
	seedTicketDir(t, root, "t-ab12")
	seedTicketDir(t, wt, "t-ab12")
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", "ticket.md"),
		[]byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// An attacker-chosen directory that is NOT a worktree of the project, made to look startable.
	tampered := t.TempDir()
	seedTicketDir(t, tampered, "t-ab12")
	secret := filepath.Join(tampered, "index.html")
	os.WriteFile(secret, []byte("secret"), 0o644)
	wtFile := filepath.Join(wt, "index.html")
	os.WriteFile(wtFile, []byte("ok"), 0o644)
	cwdFile := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	setRoot := func(sid, tok, path string) int {
		body, _ := json.Marshal(map[string]string{"path": path})
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+sid+"/preview-root", bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}
	start := func() (sid, tok string) {
		resp := startSessionCwd(t, ts.URL, "t-ab12", "", bootTok)
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			b, _ := io.ReadAll(resp.Body)
			t.Fatalf("start: want 200, got %d: %s", resp.StatusCode, b)
		}
		var out struct{ Session, Token string }
		json.NewDecoder(resp.Body).Decode(&out)
		return out.Session, out.Token
	}

	// Tampered persisted cwd: its preview must stay bounded to the project root.
	os.WriteFile(cwdFile, []byte(tampered+"\n"), 0o600)
	sid, tok := start()
	if got := setRoot(sid, tok, secret); got != http.StatusBadRequest {
		t.Fatalf("a file under a TAMPERED persisted cwd: want 400, got %d", got)
	}
	killAllSessions(s)

	// A persisted cwd that really is a worktree of the project keeps working.
	os.WriteFile(cwdFile, []byte(wt+"\n"), 0o600)
	sid, tok = start()
	if got := setRoot(sid, tok, wtFile); got != http.StatusNoContent {
		t.Fatalf("a file under a persisted REAL worktree cwd: want 204, got %d", got)
	}
}

func TestPreviewRootAndServe(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	appDir := filepath.Join(root, "examples", "foo")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	indexFile := filepath.Join(appDir, "index.html")
	os.WriteFile(indexFile, []byte("<html>hi</html>"), 0o644)
	os.WriteFile(filepath.Join(appDir, "style.css"), []byte("body{color:red}"), 0o644)

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token, PreviewToken string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if out.PreviewToken == "" {
		t.Fatal("start response did not include a previewToken")
	}

	// Set the preview root via the real session token.
	body, _ := json.Marshal(map[string]string{"path": indexFile})
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/preview-root", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r1, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r1.Body.Close()
	if r1.StatusCode != http.StatusNoContent {
		t.Fatalf("preview-root: want 204, got %d", r1.StatusCode)
	}

	// GET the reported file via previewToken as a PATH segment (t-8fbc), not a
	// query param: /session/<sid>/preview/<token>/<relpath>.
	r2, err := http.Get(ts.URL + "/session/" + out.Session + "/preview/" + out.PreviewToken + "/index.html")
	if err != nil {
		t.Fatal(err)
	}
	b2, _ := io.ReadAll(r2.Body)
	r2.Body.Close()
	if r2.StatusCode != http.StatusOK || string(b2) != "<html>hi</html>" {
		t.Fatalf("preview index.html: status=%d body=%q", r2.StatusCode, b2)
	}

	// A SIBLING file must also resolve — the whole directory is served, not
	// just the one reported file. With the token in the path, a relative
	// subresource keeps it (the whole point of t-8fbc).
	r3, err := http.Get(ts.URL + "/session/" + out.Session + "/preview/" + out.PreviewToken + "/style.css")
	if err != nil {
		t.Fatal(err)
	}
	b3, _ := io.ReadAll(r3.Body)
	r3.Body.Close()
	if r3.StatusCode != http.StatusOK || string(b3) != "body{color:red}" {
		t.Fatalf("preview style.css: status=%d body=%q", r3.StatusCode, b3)
	}

	// Wrong/missing token is rejected.
	r4, err := http.Get(ts.URL + "/session/" + out.Session + "/preview/wrong/index.html")
	if err != nil {
		t.Fatal(err)
	}
	r4.Body.Close()
	if r4.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong previewToken: want 401, got %d", r4.StatusCode)
	}

	// The previewToken must authorize ONLY the preview route — never /input,
	// /kill, or /resize (the whole point of a separate, narrower token).
	for _, action := range []string{"input", "kill", "resize", "status"} {
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/"+action, strings.NewReader("{}"))
		req.Header.Set("Authorization", "Bearer "+out.PreviewToken)
		rr, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		rr.Body.Close()
		if rr.StatusCode != http.StatusUnauthorized {
			t.Fatalf("previewToken used against /%s: want 401, got %d", action, rr.StatusCode)
		}
	}
}

// t-8fbc: the index.html -> ./ redirect http.FileServer issues must land on a
// URL that still carries the token path segment, or a directory-style preview
// (…/preview/<token>/ serving index.html) breaks. A no-follow client asserts the
// 301 target is the relative "./" (which a browser resolves against the full
// request path, keeping the token prefix), and a follow client confirms the
// end-to-end GET returns the index body.
func TestPreviewIndexRedirectPreservesToken(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	appDir := filepath.Join(root, "examples", "foo")
	if err := os.MkdirAll(appDir, 0o755); err != nil {
		t.Fatal(err)
	}
	indexFile := filepath.Join(appDir, "index.html")
	os.WriteFile(indexFile, []byte("<html>idx</html>"), 0o644)

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token, PreviewToken string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	body, _ := json.Marshal(map[string]string{"path": indexFile})
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/preview-root", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r1, _ := http.DefaultClient.Do(req)
	r1.Body.Close()

	// No-follow client: the /index.html request must 301 to relative "./".
	noFollow := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	rr, err := noFollow.Get(ts.URL + "/session/" + out.Session + "/preview/" + out.PreviewToken + "/index.html")
	if err != nil {
		t.Fatal(err)
	}
	rr.Body.Close()
	if rr.StatusCode != http.StatusMovedPermanently {
		t.Fatalf("index.html: want 301, got %d", rr.StatusCode)
	}
	if loc := rr.Header.Get("Location"); loc != "./" {
		t.Fatalf("redirect Location: want \"./\" (relative, keeps token prefix), got %q", loc)
	}

	// The resolved directory URL (…/preview/<token>/) serves the index.
	rd, err := http.Get(ts.URL + "/session/" + out.Session + "/preview/" + out.PreviewToken + "/")
	if err != nil {
		t.Fatal(err)
	}
	bd, _ := io.ReadAll(rd.Body)
	rd.Body.Close()
	if rd.StatusCode != http.StatusOK || string(bd) != "<html>idx</html>" {
		t.Fatalf("preview dir index: status=%d body=%q", rd.StatusCode, bd)
	}
}

func TestPreviewRootRejectsPathOutsideProjectRoot(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()

	outside := t.TempDir()
	outsideFile := filepath.Join(outside, "secret.txt")
	os.WriteFile(outsideFile, []byte("nope"), 0o644)

	body, _ := json.Marshal(map[string]string{"path": outsideFile})
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/preview-root", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r1, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r1.Body.Close()
	if r1.StatusCode != http.StatusBadRequest {
		t.Fatalf("path outside projectRoot: want 400, got %d", r1.StatusCode)
	}
}

// t-cd06: an omitted cwd must keep spawning in projectRoot, unchanged.
func TestSpawnCwdDefaultsToProjectRoot(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()

	got := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second))
	resolvedRoot, _ := filepath.EvalSymlinks(root)
	if got != resolvedRoot {
		t.Fatalf("cwd = %q, want projectRoot %q", got, resolvedRoot)
	}
}

// t-cd06: a cwd that exact-matches a real `git worktree list` entry is
// accepted and the child actually runs there.
func TestSpawnCwdAcceptsRealWorktree(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: the worktree must physically hold the ticket dir to be startable
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("want 200, got %d: %s", resp.StatusCode, body)
	}
	resp.Body.Close()

	got := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second))
	if got != wt {
		t.Fatalf("cwd = %q, want worktree %q", got, wt)
	}
}

// t-cd06: the daemon must never trust a client-supplied cwd it cannot
// independently verify against `git worktree list` — an arbitrary directory
// must be rejected and no process spawned.
func TestSpawnRejectsCwdNotInWorktreeList(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	gitWorktreeFixture(t, root) // real repo, but the forged path below isn't a listed worktree
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	forged := t.TempDir()
	resp := startSessionCwd(t, ts.URL, "t-ab12", forged, bootTok)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("forged cwd: want 400, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	if _, err := os.Stat(cwdFile); err == nil {
		t.Fatal("a rejected cwd still spawned a process (cwd file exists)")
	}
}

// t-cd06: .tickets resolution must stay anchored to projectRoot regardless of
// which worktree the session's cwd points at.
func TestTicketsDirUnaffectedByWorktreeCwd(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: the worktree must physically hold the ticket dir to be startable
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})

	if got := s.ticketsDir(); filepath.Clean(got) != filepath.Join(root, ".tickets") {
		t.Fatalf("ticketsDir() = %q before any spawn, want %q", got, filepath.Join(root, ".tickets"))
	}
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	if got := s.ticketsDir(); filepath.Clean(got) != filepath.Join(root, ".tickets") {
		t.Fatalf("ticketsDir() = %q after worktree spawn, want unchanged %q", got, filepath.Join(root, ".tickets"))
	}
}

// t-022f: every /session/start call, whatever cwd it used, appends exactly
// one cockpit-sessions.md line via spawn() — the one path a direct POST can't
// route around — and never touches Decisions.md (t-cd06's original target,
// which collided with the board's real Decisions tab).
func TestSpawnLogsSessionStart(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: the worktree must physically hold the ticket dir to be startable
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()

	sessionsPath := filepath.Join(root, ".tickets", "t-ab12", "cockpit-sessions.md")
	got := waitFile(t, sessionsPath, 2*time.Second)
	if !strings.Contains(got, wt) {
		t.Fatalf("cockpit-sessions.md = %q, want it to mention worktree %q", got, wt)
	}
	if n := strings.Count(got, "\n"); n != 1 {
		t.Fatalf("cockpit-sessions.md has %d lines, want exactly 1", n)
	}

	decisionsPath := filepath.Join(root, ".tickets", "t-ab12", "Decisions.md")
	if _, err := os.Stat(decisionsPath); err == nil {
		t.Fatalf("Decisions.md must not be created by session-start logging, but it exists")
	}
}

// t-022f: two starts on the same day, same worktree label, collapse to one
// line instead of piling up identical entries on repeated resumes.
func TestSpawnLogsSessionStartDedupsSameDay(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	sessionsPath := filepath.Join(root, ".tickets", "t-ab12", "cockpit-sessions.md")

	resp1 := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp1.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp1.StatusCode)
	}
	resp1.Body.Close()
	first := waitFile(t, sessionsPath, 2*time.Second)

	killAllSessions(s) // t-c8be: the second start must spawn, not attach to the first
	resp2 := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("want 200 on second start, got %d", resp2.StatusCode)
	}
	resp2.Body.Close()
	time.Sleep(100 * time.Millisecond) // let the (skipped) write settle

	got, err := os.ReadFile(sessionsPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != first {
		t.Fatalf("second same-day, same-label start changed the file: got %q, want unchanged %q", got, first)
	}
	if n := strings.Count(string(got), "\n"); n != 1 {
		t.Fatalf("cockpit-sessions.md has %d lines after two same-day starts, want exactly 1 (deduped)", n)
	}

	// A different label (a worktree) on the same day must still append.
	killAllSessions(s) // t-c8be
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12")
	resp3 := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp3.StatusCode != http.StatusOK {
		t.Fatalf("want 200 on worktree start, got %d", resp3.StatusCode)
	}
	resp3.Body.Close()
	deadline := time.Now().Add(2 * time.Second)
	var got3 string
	for time.Now().Before(deadline) {
		b, _ := os.ReadFile(sessionsPath)
		got3 = string(b)
		if strings.Count(got3, "\n") >= 2 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if !strings.Contains(got3, wt) {
		t.Fatalf("cockpit-sessions.md = %q, want it to also mention worktree %q after a different-label start", got3, wt)
	}
	if n := strings.Count(got3, "\n"); n != 2 {
		t.Fatalf("cockpit-sessions.md has %d lines after a different-label start, want exactly 2", n)
	}
}

// t-022f (reviewer finding): a pre-existing CRLF-terminated last line (e.g.
// hand-edited on Windows) must still dedup correctly, not just an LF one.
func TestSpawnLogsSessionStartDedupsCRLF(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	sessionsPath := filepath.Join(root, ".tickets", "t-ab12", "cockpit-sessions.md")
	today := time.Now().UTC().Format("2006-01-02")
	seeded := "- " + today + ": sprint start used main checkout\r\n"
	if err := os.WriteFile(sessionsPath, []byte(seeded), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200, got %d", resp.StatusCode)
	}
	resp.Body.Close()
	time.Sleep(100 * time.Millisecond)

	got, err := os.ReadFile(sessionsPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != seeded {
		t.Fatalf("a same-day, same-label start after a CRLF-terminated seed changed the file: got %q, want unchanged %q", got, seeded)
	}
}

// t-e5ff, t-6bae: protects the Cockpit's Start/Resume in a worktree (POST /session/start with a worktree cwd), e.g. the land
// worktree tkt land makes for a cloud ticket. A worktree with NO .tickets/ of its own (a gitignored .tickets/) starts: tkt there
// resolves the main checkout's ticket (t-cd06). A worktree with its own .tickets/ that lacks the ticket (an adopted copy) is
// refused (400) and spawns nothing; the main checkout always starts.
func TestStartWorktreeTicketVisibility(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")  // ticket exists in the MAIN checkout only
	wt := gitWorktreeFixture(t, root) // worktree gets no .tickets/ at all
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	// A worktree with its own .tickets/ that does not hold the ticket: refused, nothing spawned.
	seedTicketDir(t, wt, "t-zz99")
	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusBadRequest {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("worktree whose own .tickets/ lacks the ticket: want 400, got %d: %s", resp.StatusCode, body)
	}
	resp.Body.Close()
	if _, err := os.Stat(cwdFile); err == nil {
		t.Fatal("a refused worktree spawn still ran a process (cwd file exists)")
	}

	// Its own .tickets/ holding the ticket (an adopted copy): starts there.
	seedTicketDir(t, wt, "t-ab12")
	resp1 := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp1.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp1.Body)
		t.Fatalf("worktree whose own .tickets/ holds the ticket: want 200, got %d: %s", resp1.StatusCode, body)
	}
	resp1.Body.Close()
	waitFile(t, cwdFile, 2*time.Second)
	killAllSessions(s)
	if err := os.Remove(cwdFile); err != nil {
		t.Fatal(err)
	}

	// The same worktree with no .tickets/ of its own: starts there.
	if err := os.RemoveAll(filepath.Join(wt, ".tickets")); err != nil {
		t.Fatal(err)
	}
	resp2 := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp2.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp2.Body)
		t.Fatalf("worktree with no .tickets/ of its own: want 200, got %d: %s", resp2.StatusCode, body)
	}
	resp2.Body.Close()
	got := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second))
	want, _ := filepath.EvalSymlinks(wt)
	if gotR, _ := filepath.EvalSymlinks(got); gotR != want {
		t.Fatalf("session ran in %q, want the worktree %q", got, want)
	}
}

// t-cd06: the board's worktree selection round-trips through /cockpit's
// ?cwd= prefill into the page's PREFILL_CWD JS variable — the page has no
// token (loopback-origin guard only), so a malformed value must be dropped,
// not embedded verbatim into a JS string literal.
func TestCockpitCwdPrefill(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)

	get := func(qs string) string {
		t.Helper()
		resp, err := http.Get(base + "/cockpit?" + qs)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		return string(body)
	}

	valid := "/tmp/canon-worktrees/feat-x"
	page := get("cwd=" + url.QueryEscape(valid))
	if !strings.Contains(page, `var PREFILL_CWD = "`+valid+`";`) {
		t.Fatalf("valid cwd not embedded verbatim in PREFILL_CWD")
	}

	// t-7590: a Windows drive-letter worktree path (forward slashes, exactly as
	// the board sends it) must pass the prefill allowlist. The missing colon
	// previously rejected every Windows abs path, so handleCockpit dropped the
	// worktree cwd to "" and the daemon spawned in main regardless of the pick.
	// Asserted on the regex directly so it holds on any test host (filepath.IsAbs
	// for a C:/ path is false off-Windows, so the full round-trip can't run here).
	winPath := "C:/Users/agentops/Documents/ToDo-worktrees/test-t-5d6t"
	if !cwdPrefillRe.MatchString(winPath) {
		t.Fatalf("cwdPrefillRe rejects Windows worktree path %q — redirect silently dropped on Windows", winPath)
	}

	// End-to-end through handleCockpit with a colon in an absolute path
	// (Unix-absolute so filepath.IsAbs passes on the test host too).
	colonAbs := "/tmp/canon:worktrees/feat-x"
	if page := get("cwd=" + url.QueryEscape(colonAbs)); !strings.Contains(page, `var PREFILL_CWD = "`+colonAbs+`";`) {
		t.Fatalf("colon-bearing abs cwd not embedded verbatim in PREFILL_CWD")
	}

	// A relative path, and a value carrying a quote (JS-injection attempt),
	// must both be dropped to an empty prefill rather than embedded.
	for _, bad := range []string{"relative/path", `/tmp/x";alert(1);//`} {
		page = get("cwd=" + url.QueryEscape(bad))
		if strings.Contains(page, bad) {
			t.Fatalf("malformed cwd %q was embedded verbatim: page contains it", bad)
		}
		if !strings.Contains(page, `var PREFILL_CWD = "";`) {
			t.Fatalf("malformed cwd %q: want empty PREFILL_CWD fallback", bad)
		}
	}
}

// t-cd06: resuming an in_progress ticket must reuse the worktree its first
// start resolved, persisted to .cockpit-cwd (mirrors .cockpit-session-id) —
// never whatever (or nothing) the client sent on the resume request. This
// closes the gap the ticket's own resolved design didn't cover: without it, a
// live claude conversation could be reattached in a different directory than
// it started in.
func TestSpawnResumeReusesPersistedCwd(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "open")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: the worktree must physically hold the ticket dir to be startable
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("first start: %d", resp.StatusCode)
	}
	resp.Body.Close()
	got := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second))
	if got != wt {
		t.Fatalf("first start cwd = %q, want worktree %q", got, wt)
	}

	killAllSessions(s) // t-c8be: a resume happens after the first session ended, not beside it
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	if err := os.Truncate(cwdFile, 0); err != nil {
		t.Fatal(err)
	}
	// Resume request sends no cwd at all — the persisted one must still win.
	resp2 := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("resume: %d", resp2.StatusCode)
	}
	resp2.Body.Close()
	got2 := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second))
	if got2 != wt {
		t.Fatalf("resume cwd = %q, want persisted worktree %q", got2, wt)
	}
}

// t-8be9: a ticket tkt land started (in_progress) whose .cockpit-cwd is gone: the next start in the worktree the board picked saves it, so the
// resume after that, and `sprint complete` run there, keep the same folder.
func TestSpawnRebindsInProgressTicketWithNoSavedCwd(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "in_progress")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	saved := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")
	if _, err := os.Stat(saved); err == nil {
		t.Fatalf("premise: %s must not exist before the start", saved)
	}
	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	resp.Body.Close()
	if got := strings.TrimSpace(waitFile(t, cwdFile, 2*time.Second)); got != wt {
		t.Fatalf("started in %q, want the picked worktree %q", got, wt)
	}
	b, err := os.ReadFile(saved)
	if err != nil || strings.TrimSpace(string(b)) != wt {
		t.Fatalf("saved cwd = %q (%v), want %q", b, err, wt)
	}
}

// t-7590: /session/start must echo the cwd the daemon actually resolved and
// spawned in — for a worktree request and for the main checkout — so the board
// can display the real "Working in:" folder and flag a wrong-tree mismatch,
// instead of trusting the optimistic pre-Start selection.
func TestStartEchoesResolvedCwd(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "open")
	seedTicketDir(t, root, "t-ab12") // present in main checkout
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12") // t-e5ff: physically present in the worktree
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	decodeCwd := func(resp *http.Response) string {
		t.Helper()
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("start: %d", resp.StatusCode)
		}
		var out struct{ Session, Token, PreviewToken, Cwd string }
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			t.Fatalf("decode start response: %v", err)
		}
		return out.Cwd
	}

	// A worktree request echoes the worktree path.
	if got := decodeCwd(startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)); got != wt {
		t.Fatalf("worktree start echoed cwd = %q, want %q", got, wt)
	}

	killAllSessions(s) // t-c8be: end the worktree session, or this start would attach to it
	// An empty request resolves to the main checkout — echoed as the daemon's
	// projectRoot (resolveSpawnCwd returns it verbatim for the "" request; that
	// is the directory the child actually spawns in).
	if got := decodeCwd(startSession(t, ts.URL, "t-ab12", bootTok)); got != root {
		t.Fatalf("main-checkout start echoed cwd = %q, want %q", got, root)
	}
}

// t-eed3: /session/start also echoes `requested` = the RESOLVED form of the
// client-requested cwd, so the board can compare it against `cwd` (actual)
// like-for-like and suppress a symlink-only false "wrong-tree" warning. When the
// daemon honors the request, requested == cwd (both resolved) — which is exactly
// what makes the board's actual-vs-requested compare match on a symlinked path.
func TestStartEchoesRequestedResolvedCwd(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	writeTicketStatus(t, root, "t-ab12", "open")
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, wt, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	decode := func(resp *http.Response) (string, string) {
		t.Helper()
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("start: %d", resp.StatusCode)
		}
		var out struct{ Cwd, Requested string }
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			t.Fatalf("decode start response: %v", err)
		}
		return out.Cwd, out.Requested
	}

	// Worktree request: requested is the EvalSymlinks-resolved worktree path, and
	// it equals the actual spawn cwd — so a symlinked cwd can't diverge the two.
	wantResolved, err := filepath.EvalSymlinks(wt)
	if err != nil {
		t.Fatalf("EvalSymlinks(%q): %v", wt, err)
	}
	cwd, req := decode(startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok))
	if req != wantResolved {
		t.Fatalf("worktree start echoed requested = %q, want resolved %q", req, wantResolved)
	}
	if req != cwd {
		t.Fatalf("requested %q != actual cwd %q — a symlink false positive would slip through", req, cwd)
	}

	killAllSessions(s) // t-c8be: end the worktree session, or this start would attach to it
	// Empty request: requested is the main checkout (projectRoot), matching cwd.
	cwd2, req2 := decode(startSession(t, ts.URL, "t-ab12", bootTok))
	if req2 != root {
		t.Fatalf("main-checkout start echoed requested = %q, want %q", req2, root)
	}
	if req2 != cwd2 {
		t.Fatalf("main requested %q != actual cwd %q", req2, cwd2)
	}
}

// t-cd06/t-022f: a cockpit-sessions.md write failure must never block a spawn
// that already succeeded — logging is best-effort.
func TestSpawnSucceedsWhenSessionLogUnwritable(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	// Read-only ticket dir: OpenFile(O_CREATE) for cockpit-sessions.md fails,
	// but the spawn itself must still succeed.
	if err := os.Chmod(filepath.Join(root, ".tickets", "t-ab12"), 0o555); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(filepath.Join(root, ".tickets", "t-ab12"), 0o755) })
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("want 200 even with unwritable cockpit-sessions.md, got %d", resp.StatusCode)
	}
	resp.Body.Close()
}

// t-35b3: the spawn command must resolve against PATH to an absolute path
// before it reaches the PTY (go-pty's Windows lookExtensions otherwise resolves
// a bare name relative to Cmd.Dir, so a PATH-installed claude is never found).
func TestResolveSpawnBin(t *testing.T) {
	// A real, PATH-resolvable binary → absolute path. `go` ran this test, so it
	// is on PATH; fall back to the current test executable's own name otherwise.
	bare := "go"
	if _, err := exec.LookPath(bare); err != nil {
		bare = filepath.Base(os.Args[0])
	}
	got := resolveSpawnBin(bare)
	if !filepath.IsAbs(got) {
		t.Fatalf("resolveSpawnBin(%q) = %q, want an absolute PATH-resolved path", bare, got)
	}

	// A genuinely missing command → returned unchanged, so the caller's error
	// still names the command meaningfully.
	missing := "canon-definitely-not-a-real-binary-xyzzy"
	if got := resolveSpawnBin(missing); got != missing {
		t.Fatalf("resolveSpawnBin(%q) = %q, want the raw value back on a LookPath miss", missing, got)
	}
}

// t-902f: the Windows kill path must terminate the process TREE (children
// included), not just the top process. This asserts the argv killProcess passes
// to taskkill on Windows — testable on any host since the helper is build-tag-free.
func TestTaskkillTreeArgs(t *testing.T) {
	got := taskkillTreeArgs(12345)
	want := []string{"/PID", "12345", "/T", "/F"}
	if len(got) != len(want) {
		t.Fatalf("taskkillTreeArgs len = %d %v, want %d %v", len(got), got, len(want), want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("taskkillTreeArgs[%d] = %q, want %q (full: %v)", i, got[i], want[i], got)
		}
	}
	// /T (tree) is the load-bearing flag — its absence is exactly the orphan bug.
	hasT := false
	for _, a := range got {
		if a == "/T" {
			hasT = true
		}
	}
	if !hasT {
		t.Fatalf("taskkillTreeArgs missing /T (tree kill): %v", got)
	}
}

// t-0d67: the client-supplied agent choice must be validated against the fixed
// {claude, pi} allowlist ("" → claude), never resolving an arbitrary program.
func TestAgentKindAllowlist(t *testing.T) {
	cases := []struct {
		in   string
		want string
		ok   bool
	}{
		{"", "claude", true},
		{"claude", "claude", true},
		{"pi", "pi", true},
		{"copilot", "copilot", true},
		{"term", "term", true}, // t-57ab
		{"Term", "", false},
		{"bogus", "", false},
		{"Claude", "", false},  // case-sensitive
		{"pi ", "", false},     // no trimming — exact match only
		{"Copilot", "", false}, // case-sensitive
	}
	for _, c := range cases {
		got, ok := agentKind(c.in)
		if got != c.want || ok != c.ok {
			t.Fatalf("agentKind(%q) = (%q,%v), want (%q,%v)", c.in, got, ok, c.want, c.ok)
		}
	}
}

// t-0d67: claude argv stays byte-identical to pre-t-0d67; pi uses documented
// flags only (positional prompt fresh, -c on resume).
func TestAgentSpawnArgs(t *testing.T) {
	eq := func(name string, got, want []string) {
		t.Helper()
		if len(got) != len(want) {
			t.Fatalf("%s: got %v, want %v", name, got, want)
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("%s[%d]: got %q, want %q (full %v)", name, i, got[i], want[i], got)
			}
		}
	}
	eq("claude fresh",
		agentSpawnArgs("claude", "t-ab12", false, false, false, "SID", "sonnet", "/tmp/s.json", ""),
		[]string{"--model", "sonnet", "--settings", "/tmp/s.json", "--session-id", "SID", "sprint start t-ab12"})
	eq("claude fresh minimal",
		agentSpawnArgs("claude", "t-ab12", false, false, false, "SID", "", "", ""),
		[]string{"--session-id", "SID", "sprint start t-ab12"})
	eq("claude resume",
		agentSpawnArgs("claude", "t-ab12", true, false, false, "SID", "", "", ""),
		[]string{"--resume", "SID"})
	eq("pi fresh",
		agentSpawnArgs("pi", "t-ab12", false, false, false, "", "", "", ""),
		[]string{"sprint start t-ab12"})
	eq("pi resume",
		agentSpawnArgs("pi", "t-ab12", true, false, false, "", "", "", ""),
		[]string{"-c"})
	eq("copilot fresh",
		agentSpawnArgs("copilot", "t-ab12", false, false, false, "SID", "gpt-5.4", "", ""),
		[]string{"--model", "gpt-5.4", "--session-id", "SID", "--interactive", "sprint start t-ab12"})
	// t-d8b0: Copilot's --model takes its own ids, never Claude Code aliases.
	eq("copilot haiku maps to Copilot's id",
		agentSpawnArgs("copilot", "t-ab12", false, false, false, "SID", "haiku", "", ""),
		[]string{"--model", "claude-haiku-5.5", "--session-id", "SID", "--interactive", "sprint start t-ab12"})
	eq("copilot sonnet maps to Copilot's id",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "sonnet", "", ""),
		[]string{"--model", "claude-sonnet-5.5", "--resume=SID"})
	eq("copilot alias match is case-insensitive",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "HAIKU", "", ""),
		[]string{"--model", "claude-haiku-5.5", "--resume=SID"})
	eq("copilot opus has no verified id: no --model",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "opus", "", ""),
		[]string{"--resume=SID"})
	eq("copilot fable has no verified id: no --model",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "Fable", "", ""),
		[]string{"--resume=SID"})
	eq("copilot full id passes through",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "claude-sonnet-5", "", ""),
		[]string{"--model", "claude-sonnet-5", "--resume=SID"})
	eq("claude keeps the alias",
		agentSpawnArgs("claude", "t-ab12", true, false, false, "SID", "haiku", "", ""),
		[]string{"--model", "haiku", "--resume", "SID"})
	eq("copilot fresh minimal",
		agentSpawnArgs("copilot", "t-ab12", false, false, false, "SID", "", "", ""),
		[]string{"--session-id", "SID", "--interactive", "sprint start t-ab12"})
	eq("copilot resume",
		agentSpawnArgs("copilot", "t-ab12", true, false, false, "SID", "", "", ""),
		[]string{"--resume=SID"})
	eq("claude continue an in_progress ticket",
		agentSpawnArgs("claude", "t-ab12", false, true, false, "SID", "", "", ""),
		[]string{"--session-id", "SID", "sprint continue t-ab12"})
	eq("copilot continue an in_progress ticket",
		agentSpawnArgs("copilot", "t-ab12", false, true, false, "SID", "", "", ""),
		[]string{"--session-id", "SID", "--interactive", "sprint continue t-ab12"})
	// t-9c10: --remote-control <name> is claude's alone, after --settings and before --session-id/--resume
	eq("claude remote control fresh",
		agentSpawnArgs("claude", "t-ab12", false, false, false, "SID", "sonnet", "/tmp/s.json", "t-ab12"),
		[]string{"--model", "sonnet", "--settings", "/tmp/s.json", "--remote-control", "t-ab12", "--session-id", "SID", "sprint start t-ab12"})
	eq("claude remote control resume",
		agentSpawnArgs("claude", "t-ab12", true, false, false, "SID", "", "", "t-ab12"),
		[]string{"--remote-control", "t-ab12", "--resume", "SID"})
	eq("claude remote control scratch fresh",
		agentSpawnArgs("claude", "s-ab12", false, false, false, "SID", "", "", "s-ab12"),
		[]string{"--remote-control", "s-ab12", "--session-id", "SID"})
	eq("pi ignores a remote control name",
		agentSpawnArgs("pi", "t-ab12", false, false, false, "", "", "", "t-ab12"),
		[]string{"sprint start t-ab12"})
	eq("copilot ignores a remote control name",
		agentSpawnArgs("copilot", "t-ab12", false, false, false, "SID", "", "", "t-ab12"),
		[]string{"--session-id", "SID", "--interactive", "sprint start t-ab12"})
	eq("a live resume ignores continuing",
		agentSpawnArgs("claude", "t-ab12", true, true, false, "SID", "", "", ""),
		[]string{"--resume", "SID"})
}

func readAgentFile(t *testing.T, root, ticket string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(root, ".tickets", ticket, ".cockpit-agent"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func startSessionAgent(t *testing.T, base, ticket, agent, token string) int {
	t.Helper()
	m := map[string]string{"ticket": ticket}
	if agent != "" {
		m["agent"] = agent
	}
	body, _ := json.Marshal(m)
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp.StatusCode
}

// t-0d67: /session/start validates the agent (400 on bogus) and persists the
// last-used kind to .cockpit-agent on success; pi spawns via COCKPIT_PI_BIN.
// copilot (t-66b2) spawns via COCKPIT_COPILOT_BIN, same shape as pi.
func TestHandleStartAgent(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	seedTicketDir(t, root, "t-ab13")
	seedTicketDir(t, root, "t-ab14")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	if code := startSessionAgent(t, ts.URL, "t-ab12", "bogus", bootTok); code != http.StatusBadRequest {
		t.Fatalf("bogus agent: want 400, got %d", code)
	}
	if code := startSessionAgent(t, ts.URL, "t-ab12", "claude", bootTok); code != http.StatusOK {
		t.Fatalf("claude: want 200, got %d", code)
	}
	if got := readAgentFile(t, root, "t-ab12"); got != "claude" {
		t.Fatalf(".cockpit-agent = %q, want claude", got)
	}

	// pi resolves to the stub via COCKPIT_PI_BIN, so it spawns without real pi.
	t.Setenv("COCKPIT_PI_BIN", bin)
	if code := startSessionAgent(t, ts.URL, "t-ab13", "pi", bootTok); code != http.StatusOK {
		t.Fatalf("pi: want 200, got %d", code)
	}
	if got := readAgentFile(t, root, "t-ab13"); got != "pi" {
		t.Fatalf(".cockpit-agent = %q, want pi", got)
	}

	// copilot resolves to the stub via COCKPIT_COPILOT_BIN, so it spawns without real copilot.
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	if code := startSessionAgent(t, ts.URL, "t-ab14", "copilot", bootTok); code != http.StatusOK {
		t.Fatalf("copilot: want 200, got %d", code)
	}
	if got := readAgentFile(t, root, "t-ab14"); got != "copilot" {
		t.Fatalf(".cockpit-agent = %q, want copilot", got)
	}
}

// ── t-74d6: version exec-mtime + gated /shutdown ────────────────────────────

func liveSessionCount(s *server) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	n := 0
	for _, se := range s.sessions {
		se.mu.Lock()
		if !se.exited {
			n++
		}
		se.mu.Unlock()
	}
	return n
}

func waitLiveSessions(t *testing.T, s *server, want int) {
	t.Helper()
	for i := 0; i < 100; i++ {
		if liveSessionCount(s) == want {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %d live sessions (have %d)", want, liveSessionCount(s))
}

// TestVersionReportsDaemonKey: /version is JSON carrying the version string AND
// the daemon source key stamped into the binary (t-bdb0: the board's stale
// signal, read by /api/cockpit), and needs no token.
func TestVersionReportsDaemonKey(t *testing.T) {
	old := daemonKey
	daemonKey = "0123456789abcdef0123456789abcdef01234567"
	defer func() { daemonKey = old }()

	_, base := newTestServer(t, "/bin/true")
	resp, err := http.Get(base + "/version") // no Authorization header on purpose
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("/version status = %d, want 200", resp.StatusCode)
	}
	var v struct {
		Version   string `json:"version"`
		DaemonKey string `json:"daemon_key"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil {
		t.Fatalf("decode /version JSON: %v", err)
	}
	if v.DaemonKey != daemonKey {
		t.Fatalf("daemon_key = %q, want %q", v.DaemonKey, daemonKey)
	}
	if v.Version == "" {
		t.Fatal("version field empty")
	}
}

// TestVersionReportsUptime: /version carries uptime_secs (seconds since daemon
// boot), token-free, so the Cockpit Admin panel can show daemon uptime (t-5dc2).
func TestVersionReportsUptime(t *testing.T) {
	oldStart := startTime
	startTime = time.Now().Add(-90 * time.Second) // pretend the daemon booted 90s ago
	defer func() { startTime = oldStart }()

	_, base := newTestServer(t, "/bin/true")
	resp, err := http.Get(base + "/version")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var v struct {
		UptimeSecs int64 `json:"uptime_secs"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil {
		t.Fatalf("decode /version JSON: %v", err)
	}
	if v.UptimeSecs < 89 {
		t.Fatalf("uptime_secs = %d, want >= 89 (booted ~90s ago)", v.UptimeSecs)
	}
}

// TestShutdownRequiresToken: /shutdown is boot-token gated.
func TestShutdownRequiresToken(t *testing.T) {
	_, base := newTestServer(t, "/bin/true")
	req, _ := http.NewRequest(http.MethodPost, base+"/shutdown", nil) // no token
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated /shutdown = %d, want 401", resp.StatusCode)
	}
}

// TestShutdownRefusesWhenBusy: a live session ⇒ 409, session preserved, no exit.
func TestShutdownRefusesWhenBusy(t *testing.T) {
	oldExit := shutdownExit
	called := make(chan struct{}, 1)
	shutdownExit = func() { called <- struct{}{} }
	defer func() { shutdownExit = oldExit }()

	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	startSession(t, base, "t-ab12", bootTok).Body.Close()
	waitLiveSessions(t, s, 1)

	req, _ := http.NewRequest(http.MethodPost, base+"/shutdown", nil)
	req.Header.Set("Authorization", "Bearer "+bootTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusConflict {
		t.Fatalf("busy /shutdown = %d, want 409", resp.StatusCode)
	}
	if n := liveSessionCount(s); n != 1 {
		t.Fatalf("live sessions after refused shutdown = %d, want 1 (session must be preserved)", n)
	}
	select {
	case <-called:
		t.Fatal("shutdownExit was called on a refused (409) shutdown")
	case <-time.After(300 * time.Millisecond):
	}
}

// TestShutdownIdleExits: no live session ⇒ 200 + the exit path fires.
func TestShutdownIdleExits(t *testing.T) {
	oldExit := shutdownExit
	called := make(chan struct{}, 1)
	shutdownExit = func() { called <- struct{}{} }
	defer func() { shutdownExit = oldExit }()

	_, base := newTestServer(t, "/bin/true")
	req, _ := http.NewRequest(http.MethodPost, base+"/shutdown", nil)
	req.Header.Set("Authorization", "Bearer "+bootTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("idle /shutdown = %d, want 200", resp.StatusCode)
	}
	var v struct {
		OK bool `json:"ok"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil || !v.OK {
		t.Fatalf("idle /shutdown body ok=false or bad JSON (err=%v)", err)
	}
	select {
	case <-called:
	case <-time.After(2 * time.Second):
		t.Fatal("shutdownExit not called after an idle shutdown")
	}
}

// TestShutdownForceEndsSessions: ?force=1 ends live sessions then exits.
func TestShutdownForceEndsSessions(t *testing.T) {
	oldExit := shutdownExit
	called := make(chan struct{}, 1)
	shutdownExit = func() { called <- struct{}{} }
	defer func() { shutdownExit = oldExit }()

	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	startSession(t, base, "t-ab12", bootTok).Body.Close()
	waitLiveSessions(t, s, 1)

	req, _ := http.NewRequest(http.MethodPost, base+"/shutdown?force=1", nil)
	req.Header.Set("Authorization", "Bearer "+bootTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("force /shutdown = %d, want 200", resp.StatusCode)
	}
	if n := liveSessionCount(s); n != 0 {
		t.Fatalf("live sessions after force shutdown = %d, want 0", n)
	}
	select {
	case <-called:
	case <-time.After(2 * time.Second):
		t.Fatal("shutdownExit not called after a force shutdown")
	}
}

// t-2lv7: Claude Code's TUI positions rows with a bare "\r" + cursor-move escapes
// and NO "\n", and lays out gaps with column jumps rather than spaces. Splitting
// on "\n" alone left the whole buffer as one line so COCKPIT_STATE_SAVED was never
// isolated, stalling Save & End until the fallback timeout. These are the real
// framings captured from a live claude session.
func TestContainsMarkerLineClaudeFraming(t *testing.T) {
	m := cockpitSaveMarker
	cases := []struct {
		name string
		buf  string
		want bool
	}{
		{"claude cursor-jump, CR only, no LF",
			"\x1b[2C\x1b[2B" + m + "\r\x1b[2B\x1b[38;2;153;153;153m\u273bBaked for 8s", true},
		{"claude leading space + column jump + erase, CR only",
			"\x1b[2B \x1b[3G" + m + "\x1b[K\r\x1b[2B\u273bBaked", true},
		{"plain newline-terminated (pi/simple shells)",
			"some output\n" + m + "\nmore", true},
		{"echoed save-prompt substring must not match",
			"\x1b[2B  print the exact line " + m + " on its own, and stop.\r", false},
		{"absent",
			"\x1b[2Bnothing here\rstill nothing\r", false},
		// t-6291: Copilot bullets its one-line reply; this 60s-stalled Save & End on the VM.
		{"copilot bullet prefix",
			"\x1b[1m\u25cf\x1b[0m " + m + "\r\n", true},
		{"copilot bullet, CR-only framing",
			"\x1b[2B\u25cf " + m + "\x1b[K\r\x1b[2Bready", true},
		{"claude record glyph prefix",
			"\u23fa " + m + "\n", true},
		{"markdown code span",
			"`" + m + "`\n", true},
		{"markdown bold",
			"**" + m + "**\n", true},
		{"bulleted prose mentioning the marker must not match",
			"\u25cf I will print " + m + " next\n", false},
		{"marker followed by more text must not match",
			"\u25cf " + m + " done\n", false},
		{"bulleted echoed save prompt must not match",
			"\u25cf print the exact line " + m + " on its own, and stop.\n", false},
		// t-6291: Windows ConPTY moves the cursor between rows instead of \r/\n.
		{"conpty cursor-position rows",
			"\x1b[4;1Hthinking\x1b[K\x1b[5;1H\x1b[34m\u25cf\x1b[0m " + m + "\x1b[K\x1b[6;1H\x1b[?25h> ", true},
		{"conpty row with the marker mid-sentence must not match",
			"\x1b[5;1HI will print " + m + " next\x1b[K\x1b[6;1H", false},
		{"osc hyperlink around the marker",
			"\x1b]8;;https://x\x07" + m + "\x1b]8;;\x07\r\n", true},
	}
	for _, c := range cases {
		if got := markerOnScreen(nil, []byte(c.buf), m, 0, 0); got != c.want {
			t.Errorf("%s: markerOnScreen = %v, want %v", c.name, got, c.want)
		}
	}
}

// initGitRepo makes dir a minimal git working tree (t-391a tests). Shared by the
// cross-project / project-derivation / sessions tests so the init sequence isn't
// duplicated.
func initGitRepo(t *testing.T, dir string) {
	t.Helper()
	for _, args := range [][]string{
		{"init", "-q"},
		{"config", "user.email", "t@example.com"},
		{"config", "user.name", "test"},
		{"commit", "--allow-empty", "-q", "-m", "init"},
	} {
		c := exec.Command("git", args...)
		c.Dir = dir
		if out, err := c.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
}

// t-391a: one daemon serves tickets from ANY project. A daemon launched rooted
// at project X must start a ticket that exists only in project Y when the client
// cwd points at Y — the pre-fix "ticket not found in project" bug (the daemon
// checked the ticket under its launch projectRoot, not the cwd's project).
func TestStartCrossProjectViaCwd(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	rootX := t.TempDir()
	initGitRepo(t, rootX)
	seedTicketDir(t, rootX, "t-aaaa")
	writeTicketStatus(t, rootX, "t-aaaa", "open")
	rootY := t.TempDir()
	initGitRepo(t, rootY)
	seedTicketDir(t, rootY, "t-bbbb")
	writeTicketStatus(t, rootY, "t-bbbb", "open")

	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: rootX, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	// Ticket in Y, cwd=Y: must succeed though the daemon's launch root is X.
	resp := startSessionCwd(t, ts.URL, "t-bbbb", rootY, bootTok)
	if resp.StatusCode != http.StatusOK {
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		t.Fatalf("cross-project start = %d, want 200 (%s)", resp.StatusCode, b)
	}
	resp.Body.Close()

	// A ticket in NEITHER project (cwd=Y) is still rejected.
	resp2 := startSessionCwd(t, ts.URL, "t-cccc", rootY, bootTok)
	if resp2.StatusCode != http.StatusBadRequest {
		t.Fatalf("unknown-ticket start = %d, want 400", resp2.StatusCode)
	}
	resp2.Body.Close()
}

// t-391a: resolveProjectForCwd re-validates the client cwd (never trust the
// client string) — absolute + exists + a real git working tree.
func TestResolveProjectForCwd(t *testing.T) {
	root := t.TempDir()
	initGitRepo(t, root)
	s := newServer(config{projectRoot: root, stateDir: t.TempDir()})

	if got, ok := s.resolveProjectForCwd(""); !ok || got != root {
		t.Fatalf("empty cwd = (%q,%v), want (%q,true verbatim)", got, ok, root)
	}
	if _, ok := s.resolveProjectForCwd("relative/path"); ok {
		t.Fatal("relative cwd accepted, want rejected")
	}
	if _, ok := s.resolveProjectForCwd(filepath.Join(root, "does-not-exist")); ok {
		t.Fatal("nonexistent cwd accepted, want rejected")
	}
	if _, ok := s.resolveProjectForCwd(t.TempDir()); ok {
		t.Fatal("unregistered non-git cwd accepted, want rejected") // t-5a4b: only a REGISTERED root is trusted
	}
	got, ok := s.resolveProjectForCwd(root)
	wantResolved, _ := filepath.EvalSymlinks(root)
	if !ok || !common.SamePath(got, wantResolved) {
		t.Fatalf("git cwd = (%q,%v), want (%q,true)", got, ok, wantResolved)
	}
}

// t-391a: GET /sessions is unauthenticated-but-guarded (loopback + Origin-checked,
// like /version so the token-free board can read it), lists active sessions with
// the documented shape, and never leaks a token.
func TestSessionsEndpoint(t *testing.T) {
	cfgDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", cfgDir) // t-d00c: the meter reads transcripts here, never the real ~/.claude
	// t-b1c8: the stub agent records the argv the daemon gave it, so the test learns claude's conversation id the way claude does
	argsFile := filepath.Join(t.TempDir(), "args.txt")
	bin := filepath.Join(t.TempDir(), "stub-agent.sh")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\" >> \""+argsFile+"\"; done\nprintf 'READY\\n'\ncat\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-aaaa")
	writeTicketStatus(t, root, "t-aaaa", "open")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	get := func(origin string) (*http.Response, []byte) {
		t.Helper()
		req, _ := http.NewRequest("GET", ts.URL+"/sessions", nil)
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		b, _ := io.ReadAll(r.Body)
		r.Body.Close()
		return r, b
	}

	// Token-free loopback read works (the board holds no token) → 200, empty.
	if r, b := get(""); r.StatusCode != http.StatusOK {
		t.Fatalf("/sessions (no session) = %d, want 200 (%s)", r.StatusCode, b)
	}
	// A cross-origin browser read is still blocked by guard().
	if r, _ := get("http://evil.example"); r.StatusCode != http.StatusForbidden {
		t.Fatalf("/sessions cross-origin = %d, want 403", r.StatusCode)
	}

	startSessionCwd(t, ts.URL, "t-aaaa", root, bootTok).Body.Close()

	r2, body := get("")
	if r2.StatusCode != http.StatusOK {
		t.Fatalf("/sessions = %d (%s)", r2.StatusCode, body)
	}
	var sessions []map[string]any
	if err := json.Unmarshal(body, &sessions); err != nil {
		t.Fatalf("decode /sessions: %v (%s)", err, body)
	}
	if len(sessions) != 1 {
		t.Fatalf("want 1 session, got %d (%s)", len(sessions), body)
	}
	if sessions[0]["ticket"] != "t-aaaa" {
		t.Fatalf("ticket = %v, want t-aaaa", sessions[0]["ticket"])
	}
	for _, k := range []string{"project_root", "cwd", "agent", "status", "started"} {
		if _, present := sessions[0][k]; !present {
			t.Fatalf("/sessions row missing key %q: %s", k, body)
		}
	}
	if strings.Contains(string(body), "token") {
		t.Fatalf("/sessions leaked a token field: %s", body)
	}

	// t-d00c, t-b1c8: a claude row carries the meter of the transcript named by the conversation id the daemon passed to claude
	// (--session-id), under the exact keys the board reads (the board spec mocks /sessions); never the daemon's own session id.
	if sessions[0]["agent"] != "claude" {
		t.Fatalf("agent = %v, want claude", sessions[0]["agent"])
	}
	if _, present := sessions[0]["meter"]; present {
		t.Fatalf("a row with no transcript yet has a meter: %s", body)
	}
	argAfter := func(flag string) string { // the stub writes its argv once it runs: wait for it
		t.Helper()
		var b []byte
		for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
			b, _ = os.ReadFile(argsFile)
			lines := strings.Split(strings.TrimSpace(string(b)), "\n")
			for i := len(lines) - 2; i >= 0; i-- {
				if lines[i] == flag {
					return lines[i+1]
				}
			}
		}
		t.Fatalf("the agent was not given %s: %q", flag, b)
		return ""
	}
	conv := argAfter("--session-id")
	sid, _ := sessions[0]["session"].(string)
	if conv == sid {
		t.Fatalf("the conversation id equals the daemon session id (%s), so this test could not tell them apart", sid)
	}
	tdir := filepath.Join(cfgDir, "projects", "-p")
	if err := os.MkdirAll(tdir, 0o755); err != nil {
		t.Fatal(err)
	}
	line := func(calls int, read int) string {
		var b strings.Builder
		for i := 0; i < calls; i++ {
			fmt.Fprintf(&b, `{"type":"assistant","message":{"id":"msg_%d","content":[{"type":"tool_use","id":"toolu_%d"}],"usage":{"input_tokens":50,"cache_read_input_tokens":%d}}}`+"\n", i, i, read)
		}
		return b.String()
	}
	// a decoy under the daemon id (the old lookup) with other numbers: it must never be read
	if err := os.WriteFile(filepath.Join(tdir, sid+".jsonl"), []byte(line(5, 0)), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(tdir, conv+".jsonl"), []byte(line(1, 50)), 0o644); err != nil {
		t.Fatal(err)
	}
	meterOf := func() map[string]any {
		t.Helper()
		_, b := get("")
		var rows []map[string]any
		if err := json.Unmarshal(b, &rows); err != nil || len(rows) != 1 {
			t.Fatalf("/sessions: %v (%s)", err, b)
		}
		m, _ := rows[0]["meter"].(map[string]any)
		return m
	}
	want := map[string]float64{"cache_pct": 50, "llm_calls": 1, "tool_calls": 1, "sub_agents": 0}
	for k, v := range want {
		if got := meterOf()[k]; got != v {
			t.Fatalf("/sessions meter[%q] = %v, want %v (the transcript named by --session-id %s)", k, got, v, conv)
		}
	}
	// a resumed session (the ticket in progress, its conversation on disk) is given --resume <the same id> and reads the same transcript
	killAllSessions(s)
	writeTicketStatus(t, root, "t-aaaa", "in_progress")
	startSessionCwd(t, ts.URL, "t-aaaa", root, bootTok).Body.Close()
	if got := argAfter("--resume"); got != conv {
		t.Fatalf("resumed with %q, want the first conversation %s", got, conv)
	}
	for k, v := range want {
		if got := meterOf()[k]; got != v {
			t.Fatalf("resumed: /sessions meter[%q] = %v, want %v", k, got, v)
		}
	}
}

// t-44d9: daemon.json carries the daemon's own pid so the board can force-restart it.
func TestStateFileIncludesPid(t *testing.T) {
	dir := t.TempDir()
	if err := writeStateFile(dir, "127.0.0.1:1234"); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(filepath.Join(dir, "daemon.json"))
	var st map[string]string
	if err := json.Unmarshal(raw, &st); err != nil {
		t.Fatalf("decode daemon.json: %v", err)
	}
	if st["pid"] != fmt.Sprint(os.Getpid()) {
		t.Fatalf("daemon.json pid = %q, want %d", st["pid"], os.Getpid())
	}
	if st["addr"] != "127.0.0.1:1234" {
		t.Fatalf("daemon.json addr wrong: %v", st)
	}
	// t-d5a8: the boot token never sits in a file the daemon's own agents can read.
	if _, ok := st["token"]; ok {
		t.Fatalf("daemon.json carries a token: %v", st)
	}
}

// t-44d9: the SIGTERM/SIGINT graceful teardown kills every session (reaping its
// child) and clears daemon.json — so a board force-restart never orphans an agent.
func TestShutdownAllSessionsReapsAndClears(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-ab12")
	stateDir := t.TempDir()
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: stateDir})
	t.Cleanup(func() { killAllSessions(s) })
	if err := writeStateFile(stateDir, "127.0.0.1:1"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.spawn("t-ab12", root, root, "claude"); err != nil {
		t.Fatalf("spawn: %v", err)
	}
	if len(s.sessions) == 0 {
		t.Fatal("expected a live session before teardown")
	}
	s.shutdownAllSessions()
	if len(s.sessions) != 0 {
		t.Fatalf("sessions not reaped: %d remain", len(s.sessions))
	}
	if _, err := os.Stat(filepath.Join(stateDir, "daemon.json")); !os.IsNotExist(err) {
		t.Fatalf("daemon.json not removed after shutdownAllSessions")
	}
}

// ── t-ffb9: Admin-panel debug toggle ────────────────────────────────────────

// TestAdminDebugTogglesFlagAndVersionReflectsIt: POST /admin/debug flips the
// package-level flag, GET /version reports it back, and neither call needs a
// token (unlike /session/* or /shutdown) — the deliberate design decision
// that the board never holds the daemon's token (t-ddc8).
func TestAdminDebugTogglesFlagAndVersionReflectsIt(t *testing.T) {
	defer debugEnabled.Store(false) // don't leak state into other tests in this package
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)

	getVersion := func() map[string]any {
		resp, err := http.Get(ts.URL + "/version")
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var out map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return out
	}
	if v := getVersion(); v["debug_enabled"] != false {
		t.Fatalf("expected debug_enabled=false by default, got %v", v["debug_enabled"])
	}

	toggle := func(enabled bool) {
		body, _ := json.Marshal(map[string]bool{"enabled": enabled})
		// No Authorization header — this endpoint is deliberately token-free.
		resp, err := http.Post(ts.URL+"/admin/debug", "application/json", bytes.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("POST /admin/debug: want 200, got %d", resp.StatusCode)
		}
	}
	toggle(true)
	if v := getVersion(); v["debug_enabled"] != true {
		t.Fatalf("expected debug_enabled=true after toggle on, got %v", v["debug_enabled"])
	}
	toggle(false)
	if v := getVersion(); v["debug_enabled"] != false {
		t.Fatalf("expected debug_enabled=false after toggle off, got %v", v["debug_enabled"])
	}
}

// t-4c09. Protects the Admin page's Verbose session logging switch: a real change leaves one setting.changed line (name verbose-logging,
// old and new as on/off, no actor (the endpoint is token-free: it cannot tell a person from a script), no project); setting it to what it already is leaves none; no terminal text is ever in it.
func TestAdminDebugToggleLeavesAuditLine(t *testing.T) {
	defer debugEnabled.Store(false)
	debugEnabled.Store(false)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	toggle := func(enabled bool) {
		body, _ := json.Marshal(map[string]bool{"enabled": enabled})
		resp, err := http.Post(ts.URL+"/admin/debug", "application/json", bytes.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
	}
	lines := func() []map[string]any {
		files, _ := filepath.Glob(filepath.Join(home, "events", "*.jsonl"))
		var out []map[string]any
		for _, f := range files {
			b, _ := os.ReadFile(f)
			for _, l := range strings.Split(strings.TrimSpace(string(b)), "\n") {
				var m map[string]any
				if l != "" && json.Unmarshal([]byte(l), &m) == nil && m["kind"] == "setting.changed" {
					out = append(out, m)
				}
			}
		}
		return out
	}
	toggle(false) // already off: no change, no line
	if n := len(lines()); n != 0 {
		t.Fatalf("setting the switch to its current value logged %d line(s)", n)
	}
	toggle(true)
	got := lines()
	if len(got) != 1 {
		t.Fatalf("turning it on logged %d line(s), want 1", len(got))
	}
	d, _ := got[0]["data"].(map[string]any)
	if got[0]["source"] != "daemon" || got[0]["actor"] != nil || got[0]["project"] != "" || d["name"] != "verbose-logging" || d["old"] != "off" || d["new"] != "on" || len(d) != 3 {
		t.Fatalf("the line: %v", got[0])
	}
	toggle(true) // on again: nothing new
	toggle(false)
	got = lines()
	if len(got) != 2 {
		t.Fatalf("after on, on, off: %d line(s), want 2", len(got))
	}
	if d, _ := got[1]["data"].(map[string]any); d["old"] != "on" || d["new"] != "off" {
		t.Fatalf("the turn-off line: %v", got[1])
	}
}

// TestDebugLoggingOffByDefaultWritesNoFile: with the flag at its default
// (off), a full spawn+kill cycle must never create .cockpit-debug.log.
func TestDebugLoggingOffByDefaultWritesNoFile(t *testing.T) {
	debugEnabled.Store(false)
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	t.Cleanup(func() { killAllSessions(s) })

	se, err := s.spawn("t-ab12", root, root, "claude")
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}
	endSession(s, se)

	logPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-debug.log")
	if _, err := os.Stat(logPath); !os.IsNotExist(err) {
		t.Fatalf(".cockpit-debug.log was created with debug logging off (err=%v)", err)
	}
}

// TestDebugLoggingWritesLifecycleEventsWhenEnabled: with the flag on, spawn
// and kill each append a lifecycle-event line — and the log contains no raw
// PTY buffer content, only the metadata markers debugf actually writes
// (t-ffb9's Grill decision: lifecycle events only, never raw content).
func TestDebugLoggingWritesLifecycleEventsWhenEnabled(t *testing.T) {
	debugEnabled.Store(true)
	defer debugEnabled.Store(false)
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	t.Cleanup(func() { killAllSessions(s) })

	se, err := s.spawn("t-ab12", root, root, "claude")
	if err != nil {
		t.Fatalf("spawn: %v", err)
	}
	endSession(s, se)

	logPath := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-debug.log")
	got, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatalf(".cockpit-debug.log was not created with debug logging on: %v", err)
	}
	content := string(got)
	if !strings.Contains(content, "spawn agent=claude ticket=t-ab12") {
		t.Fatalf("missing spawn lifecycle line: %q", content)
	}
	if !strings.Contains(content, "kill invoked") {
		t.Fatalf("missing kill lifecycle line: %q", content)
	}
	// t-bcb8: waitExit logs last; let it finish before t.TempDir's cleanup removes the ticket dir under it.
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		if b, _ := os.ReadFile(logPath); strings.Contains(string(b), "wait returned") {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the session never logged its wait line after the kill")
		}
	}
}

// TestAppendDebugLogLineTruncatesToTail: the pure size-capping logic keeps
// only the tail once the cap is exceeded, without needing to actually write
// debugLogMaxBytes (512KB) of real lifecycle events through a spawned session.
func TestAppendDebugLogLineTruncatesToTail(t *testing.T) {
	existing := []byte("0123456789") // 10 bytes
	line := []byte("ABCDE")          // + 5 bytes = 15 combined
	got := appendDebugLogLine(existing, line, 8)
	want := "789ABCDE" // the last 8 bytes of "0123456789ABCDE"
	if string(got) != want {
		t.Fatalf("expected tail %q, got %q", want, got)
	}
	// Well under the cap: no truncation at all.
	small := appendDebugLogLine([]byte("ab"), []byte("cd"), 100)
	if string(small) != "abcd" {
		t.Fatalf("expected no truncation under the cap, got %q", small)
	}
}

// t-6a45: an in_progress ticket's persisted .cockpit-cwd lives in agent-writable .tickets/, so spawn must
// re-validate it (project root / live `git worktree list`) rather than trust it after a stat.
// t-9d04: on a case-insensitive volume (macOS APFS, Windows) a differently-cased spelling of the worktree or the root is the same folder
// (common.SamePath is file identity), and resolveSpawnCwd returns the folder's own spelling, never the client's: .cockpit-cwd and the board's
// worktree holds (keyed by common.ResolvedKey) then see one spelling, so a worktree in use stays held. Prod path: every session start.
func TestResolveSpawnCwdReturnsTheFoldersOwnSpelling(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	realRoot, _ := filepath.EvalSymlinks(root)
	realWt, _ := filepath.EvalSymlinks(wt)
	upper := strings.ToUpper // the whole path: a temp folder's own name is digits
	if _, err := os.Stat(upper(realWt)); err != nil || upper(realWt) == realWt {
		t.Skip("this volume is case-sensitive: a differently-cased spelling is another folder")
	}
	for _, c := range []struct{ in, want string }{{upper(realWt), realWt}, {upper(realRoot), realRoot}, {realWt, realWt}} {
		got, ok := s.resolveSpawnCwd(c.in, root)
		if !ok || got != c.want {
			t.Errorf("resolveSpawnCwd(%q) = %q, %v; want %q, true", c.in, got, ok, c.want)
		}
	}
}

// t-154c (Windows VM 2026-11-19: tkt wrote the land worktree's lock as /c/Users/...; the daemon refused it, started the session in the
// main checkout and overwrote the lock). Every incoming session path goes through fromMSYS; a stand-in mapper (this system is not
// Windows) proves the readers use it: a lock and a start request in the Git Bash form reach the worktree and the lock is left alone.
func TestSpawnCwdReadsGitBashLockThroughFromMSYS(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, root, "t-ab12")
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	realWt, _ := filepath.EvalSymlinks(wt)
	orig := fromMSYS
	t.Cleanup(func() { fromMSYS = orig })
	fromMSYS = func(p string) string { // "/c/wt" stands for the worktree, as Git Bash's /c/Users/... stands for C:/Users/...
		if p == "/c/wt" {
			return wt
		}
		return p
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	cwdFile := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")
	if err := os.WriteFile(cwdFile, []byte("/c/wt\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	got, ok := s.resolveSpawnCwdForTicket("t-ab12", "", root)
	gotReal, _ := filepath.EvalSymlinks(got)
	if !ok || gotReal != realWt {
		t.Fatalf("a /c/ lock: spawn cwd %q (ok %v), want the worktree %q", gotReal, ok, realWt)
	}
	if after, _ := os.ReadFile(cwdFile); strings.TrimSpace(string(after)) != "/c/wt" {
		t.Fatalf("the lock was rewritten to %q; it must be left alone", after)
	}
	// boundWorktreeIn answers only for a worktree holding the ticket's own folder (its status lives there)
	if err := os.MkdirAll(filepath.Join(wt, ".tickets", "t-ab12"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(wt, ".tickets", "t-ab12", "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if b := s.boundWorktreeIn(root, "t-ab12"); b == "" {
		t.Fatalf("boundWorktreeIn did not read the /c/ lock")
	}
	if got, ok := s.resolveSpawnCwd("/c/wt", root); !ok || got == "" {
		t.Fatalf("a start request with cwd=/c/wt was refused")
	}
	if _, ok := s.resolveProjectForCwd("/c/wt"); !ok {
		t.Fatalf("resolveProjectForCwd refused cwd=/c/wt")
	}
}

func TestResolveSpawnCwdForTicketRevalidatesPersisted(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, root, "t-ab12")
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", "ticket.md"),
		[]byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	cwdFile := filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	realRoot, _ := filepath.EvalSymlinks(root)
	realWt, _ := filepath.EvalSymlinks(wt)

	other := t.TempDir() // exists, but is not the project or one of its worktrees
	linkToOther := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(other, linkToOther); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	removed := filepath.Join(t.TempDir(), "gone")

	cases := []struct {
		name, persisted, want string
	}{
		{"live worktree resumes", wt, realWt},
		{"tampered existing dir rejected", other, realRoot},
		{"tampered filesystem root rejected", string(filepath.Separator), realRoot},
		{"symlink to non-worktree rejected", linkToOther, realRoot},
		{"relative path rejected", "some/where", realRoot},
		{"removed worktree falls through", removed, realRoot},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			os.WriteFile(cwdFile, []byte(c.persisted+"\n"), 0o600)
			got, ok := s.resolveSpawnCwdForTicket("t-ab12", "", root)
			if !ok {
				t.Fatalf("want ok, got !ok")
			}
			gotReal, _ := filepath.EvalSymlinks(got)
			if gotReal != c.want {
				t.Fatalf("persisted %q: want %q, got %q", c.persisted, c.want, gotReal)
			}
			// A value that still exists on disk is left alone (a transient git failure must not
			// unbind a worktree); a vanished one is re-persisted from the request.
			after, _ := os.ReadFile(cwdFile)
			wantFile := c.persisted
			if c.name == "removed worktree falls through" || c.name == "relative path rejected" {
				wantFile = c.want
			}
			afterReal, _ := filepath.EvalSymlinks(strings.TrimSpace(string(after)))
			if afterReal == "" {
				afterReal = strings.TrimSpace(string(after)) // e.g. a relative or vanished value, left verbatim
			}
			wantReal, _ := filepath.EvalSymlinks(wantFile)
			if wantReal == "" {
				wantReal = wantFile
			}
			if afterReal != wantReal {
				t.Fatalf("persisted file: want %q, got %q", wantReal, afterReal)
			}
		})
	}
}

// ── t-b999: natural exit when the PTY read never fails (Windows ConPTY) ─────

// fakeConPty behaves like go-pty's Windows conPty: Read returns whatever output
// is queued, then blocks until Close (ConPTY's output pipe stays open after the
// child exits until ClosePseudoConsole). Close counts calls.
type fakeConPty struct {
	pty.Pty
	mu     sync.Mutex
	queued []byte
	closed chan struct{}
	closes int
}

func newFakeConPty(tail string) *fakeConPty {
	return &fakeConPty{queued: []byte(tail), closed: make(chan struct{})}
}

func (f *fakeConPty) Read(b []byte) (int, error) {
	f.mu.Lock()
	if len(f.queued) > 0 {
		n := copy(b, f.queued)
		f.queued = f.queued[n:]
		f.mu.Unlock()
		return n, nil
	}
	f.mu.Unlock()
	<-f.closed
	return 0, io.EOF
}

func (f *fakeConPty) Close() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.closes++
	if f.closes == 1 {
		close(f.closed)
	}
	return nil
}

func (f *fakeConPty) closeCount() int { f.mu.Lock(); defer f.mu.Unlock(); return f.closes }

func fakeExitSession(p pty.Pty) *session {
	return &session{
		sid: "sid-b999", ticket: "t-ab12", pty: p, max: 1 << 16, status: "running",
		subs: map[chan frame]struct{}{}, done: make(chan struct{}), lastActivity: time.Now(),
	}
}

func TestNaturalExitEndsSessionWhenPtyReadStaysOpen(t *testing.T) {
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir(), sessionReapTTL: time.Hour})
	fake := newFakeConPty("Resume this session with: claude --resume abc\r\n")
	se := fakeExitSession(fake)
	s.sessions[se.sid] = se
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)

	go se.readLoop()
	go se.waitExit(func() error { return nil }, 100*time.Millisecond) // the agent has exited

	select {
	case <-se.done:
	case <-time.After(2 * time.Second):
		t.Fatal("session never ended: readLoop still blocked on the open pty read")
	}
	se.mu.Lock()
	exited, buf := se.exited, string(se.buf)
	se.mu.Unlock()
	if !exited {
		t.Fatal("se.exited false after the agent exited")
	}
	if !strings.Contains(buf, "Resume this session with") {
		t.Fatalf("output written before exit was lost; buffer = %q", buf)
	}
	resp, err := http.Get(ts.URL + "/sessions")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var list []struct{ Session string }
	json.NewDecoder(resp.Body).Decode(&list)
	for _, e := range list {
		if e.Session == se.sid {
			t.Fatalf("/sessions still lists the exited session: %+v", list)
		}
	}
}

func TestWaitExitKeepsUnixDrainAndClosesOnce(t *testing.T) {
	// Unix shape: readLoop finishes on its own (done closes) — waitExit must not
	// cut it short, and a kill racing the natural exit must not close twice.
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir(), sessionReapTTL: time.Hour})
	fake := newFakeConPty("")
	se := fakeExitSession(fake)
	s.sessions[se.sid] = se
	exited := make(chan struct{})
	go se.readLoop()
	go func() { se.waitExit(func() error { <-exited; return nil }, 50*time.Millisecond) }()
	var wg sync.WaitGroup
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); s.killSession(se) }()
	}
	close(exited)
	wg.Wait()
	select {
	case <-se.done:
	case <-time.After(2 * time.Second):
		t.Fatal("session never ended")
	}
	time.Sleep(150 * time.Millisecond) // past waitExit's grace
	if n := fake.closeCount(); n != 1 {
		t.Fatalf("pty closed %d times, want exactly 1 (ConPTY must not be closed twice)", n)
	}
}

// t-6291: the fallback log shows how the marker was framed without recording what
// the agent wrote — letters/digits masked, escapes and symbols kept.
func TestMarkerFramingMasksContent(t *testing.T) {
	buf := []byte("secret token abc123\x1b[5;1H\x1b[34m\u25cf\x1b[0m " + cockpitSaveMarker + " next\x1b[K")
	got := markerFraming(buf, cockpitSaveMarker)
	for _, leak := range []string{"secret", "token", "abc123", "next"} {
		if strings.Contains(got, leak) {
			t.Errorf("framing leaked %q: %s", leak, got)
		}
	}
	for _, keep := range []string{cockpitSaveMarker, "ESC[5;1H", "ESC[34m", "\u25cf", "ESC[K"} {
		if !strings.Contains(got, keep) {
			t.Errorf("framing lost %q: %s", keep, got)
		}
	}
	if markerFraming([]byte("no marker here"), cockpitSaveMarker) != "absent" {
		t.Error("framing without a marker should be \"absent\"")
	}
}

// t-6291: ConPTY sends only the cells that changed since its last frame, so the
// marker can arrive in pieces around cursor jumps — the live VM case, where the
// reply overwrote the spinner row and the stream never held the marker whole.
// These run on the rendered screen, with the pre-prompt output untracked.
func TestMarkerOnScreen(t *testing.T) {
	m := cockpitSaveMarker
	cases := []struct {
		name, pre, post string
		cols, rows      int
		want            bool
	}{
		{"conpty skips unchanged cells of the old row",
			"\x1b[5;1H\u25c9 COCKPIT_STATE_CHECK", "\x1b[5;1H\u25cf\x1b[5;17HSAVED\x1b[6;1H> ", 80, 24, true},
		{"marker split by a colour change and a column jump",
			"", "\x1b[3;1H\u25cf COCKPIT\x1b[34m_STATE\x1b[0m\x1b[3;16H_SAVED", 80, 24, true},
		{"an old marker row the prompt's output never changes must not count",
			"\x1b[2;1H\u25cf " + m + "\r\n", "\x1b[2;1H\u25cf " + m + "\x1b[4;1Hthinking", 80, 24, false},
		{"an old marker row scrolled up by new output must not count",
			"\x1b[3;1H\u25cf " + m, "\x1b[3;1H\n\nnew line\n", 80, 3, false},
		{"marker on a row reached by scrolling at the bottom",
			"\x1b[3;1Hold", "\r\n\u25cf " + m, 80, 3, true},
		{"marker drawn via insert-line inside a scroll region",
			"\x1b[1;1Htop\x1b[2;1Hmid", "\x1b[1;3r\x1b[2;1H\x1b[L\u25cf " + m + "\x1b[r", 80, 3, true},
		{"erased-character tail leaves only the marker",
			"\x1b[4;1H\u25cf " + m + "EXTRA", "\x1b[4;22H\x1b[5X", 80, 24, true},
		{"echoed prompt wraps the marker mid-sentence",
			"", "\x1b[1;1Hthen print the exact line " + m + " on its own, and stop.", 40, 24, false},
		{"autowrap spills text onto the marker's row",
			"", "\x1b[1;1H" + strings.Repeat("x", 30) + "\u25cf " + m, 30, 24, true},
		{"wide characters keep columns aligned for a partial redraw",
			"\x1b[1;1H\u6f22COCKPIT_STATE_CHECK", "\x1b[1;1H\u25cf \x1b[1;17HSAVED", 80, 24, true},
		{"copilot scrollbar in the last column",
			"\x1b[38;1H\x1b[154G\u2503", "\x1b[38;1H  \u25cf " + m + "\x1b[131X\x1b[37m\x1b[131C\u2503", 154, 46, true},
		{"marker inside copilot's thinking block must not count",
			"", "\x1b[5;1H  \u2502 " + m + "\x1b[154G\u2503", 154, 46, false},
		{"echoed prompt row with the scrollbar must not count",
			"", "\x1b[6;1H    xxxx xxxx " + m + " on its own, and\x1b[154G\u2503", 154, 46, false},
		{"REP repeats the last character",
			"", "\x1b[1;1H\u25cf COCKPIT_STATE_SAVED \x1b[3b\r\n", 80, 24, true},
	}
	for _, c := range cases {
		if got := markerOnScreen([]byte(c.pre), []byte(c.post), m, c.cols, c.rows); got != c.want {
			t.Errorf("%s: markerOnScreen = %v, want %v (changed rows %q)", c.name, got, c.want, changedRows([]byte(c.pre), []byte(c.post), c.cols, c.rows))
		}
	}
}

// t-6291: the agent controls every byte the screen model replays, so hostile
// counts must stay bounded — one escape must not allocate or loop without limit.
func TestMarkerOnScreenBoundsHostileCounts(t *testing.T) {
	hostile := strings.Repeat("\x1b[999999999;1Htext on the row\x1b[999999999;2H\x1b[999999999@\x1b[999999999b"+
		"\x1b[999999999S\x1b[999999999L\x1b[999999999;999999999H\x1b[999999999C", 200)
	for _, size := range [][2]int{{0, 0}, {154, 46}, {999999999, 999999999}} {
		start := time.Now()
		if markerOnScreen(nil, []byte(hostile+"\r\n\u25cf "+cockpitSaveMarker), cockpitSaveMarker, size[0], size[1]) != true {
			t.Errorf("size %v: marker after hostile counts should still match", size)
		}
		if d := time.Since(start); d > 3*time.Second {
			t.Errorf("size %v: replay took %s, want bounded", size, d)
		}
	}
}

// fakeAgentPrinting prints printfFmt (a printf format: octal escapes allowed) when
// it receives the save prompt — for exercising how Save & End reads real TUI
// framings end to end (t-6291).
func fakeAgentPrinting(t *testing.T, printfFmt string) (bin string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-agent-prints.sh")
	script := "#!/bin/sh\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r line; do\n" +
		"  case \"$line\" in\n" +
		"    *'save your current state'*) printf '" + printfFmt + "' ;;\n" +
		"  esac\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// saveAndEndWith runs a real Save & End against a fake agent and returns whether
// the session ended before `within`, plus the session's verbose debug log.
func saveAndEndWith(t *testing.T, bin string, fallback, within time.Duration) (ended bool, log string) {
	t.Helper()
	debugEnabled.Store(true)
	t.Cleanup(func() { debugEnabled.Store(false) })
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{
		token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(),
		saveFallback: fallback, saveQuiesce: time.Hour, // only the marker (or the fallback) can end it
	})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	deadline := time.Now().Add(within)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		_, stillThere := s.sessions[out.Session]
		s.mu.Unlock()
		if !stillThere {
			ended = true
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	time.Sleep(100 * time.Millisecond) // let the final debug line land
	raw, _ := os.ReadFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-debug.log"))
	return ended, string(raw)
}

// t-6291: the VM case — Copilot on Windows ConPTY: a bulleted marker drawn with
// cursor-position row moves and no \r/\n. Must end via the marker, long before
// the 30s fallback, and say so in the verbose log.
func TestSaveAndEndMatchesConPTYFramedCopilotMarker(t *testing.T) {
	bin := fakeAgentPrinting(t, `\033[4;1Hthinking\033[K\033[5;1H\033[34m\342\227\217\033[0m `+cockpitSaveMarker+`\033[K\033[6;1H\033[?25h> `)
	ended, log := saveAndEndWith(t, bin, 30*time.Second, 8*time.Second)
	if !ended {
		t.Fatalf("session did not end via the marker before the deadline; log:\n%s", log)
	}
	if !strings.Contains(log, "save-end ended by=marker") {
		t.Errorf("verbose log should record ended by=marker; got:\n%s", log)
	}
}

// t-6291: the second VM case — the reply is drawn over the spinner row and ConPTY
// sends only the changed cells, so the marker never occurs whole in the stream.
func TestSaveAndEndMatchesConPTYPartialRedraw(t *testing.T) {
	bin := fakeAgentPrinting(t, `\033[5;1H\342\227\211 COCKPIT_STATE_CHECK\033[5;1H\342\227\217\033[5;17HSAVED\033[6;1H> `)
	ended, log := saveAndEndWith(t, bin, 30*time.Second, 8*time.Second)
	if !ended {
		t.Fatalf("session did not end via the marker before the deadline; log:\n%s", log)
	}
	if !strings.Contains(log, "save-end ended by=marker") {
		t.Errorf("verbose log should record ended by=marker; got:\n%s", log)
	}
}

// t-6291: when the marker only appears mid-sentence, Save & End falls back — and
// the verbose log says the marker WAS present plus how it was framed, with the
// agent's words masked (t-ffb9: never raw PTY content).
func TestSaveAndEndFallbackLogsMaskedFraming(t *testing.T) {
	bin := fakeAgentPrinting(t, `secret token abc \342\227\217 I will print `+cockpitSaveMarker+` next\n`)
	ended, log := saveAndEndWith(t, bin, 400*time.Millisecond, 5*time.Second)
	if !ended {
		t.Fatalf("session should have been fallback-killed; log:\n%s", log)
	}
	for _, want := range []string{"save-end prompt sent agent=", "save-end ended by=fallback", "marker_substring=true", cockpitSaveMarker, "screen=\"", "\u25cf x xxxx xxxxx " + cockpitSaveMarker + " xxxx"} {
		if !strings.Contains(log, want) {
			t.Errorf("verbose log missing %q; got:\n%s", want, log)
		}
	}
	// t-75cb: the spawn/start/wait lines carry paths, argv and random ids BY DESIGN (a uuid can
	// contain "abc"; the fake script's own name contains "print"). The canaries guard the lines that
	// could carry agent text, so check everything except those metadata lines.
	var checked []string
	for _, l := range strings.Split(log, "\n") {
		if strings.Contains(l, " spawn agent=") || strings.Contains(l, " start spawned ") || strings.Contains(l, " start attached ") || strings.Contains(l, " wait returned ") {
			continue
		}
		checked = append(checked, l)
	}
	scanned := strings.Join(checked, "\n")
	for _, leak := range []string{"secret", "token", "abc", "print", "next"} {
		if strings.Contains(scanned, leak) {
			t.Errorf("verbose log leaked agent text %q:\n%s", leak, log)
		}
	}
}

// ── t-f91a: Save & End must never type into a pending copilot menu ─────────────
//
// The fixtures under testdata/ are REAL Copilot CLI 1.0.88 output captured in a
// 120x40 PTY (2026-09-26), never answered: the tool-call approval menu ("Do you want
// to allow this?"), the folder-trust prompt, and the composer after a tool call ran.

func readMenuFixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestCopilotMenuPendingOnRealCaptures(t *testing.T) {
	approval := readMenuFixture(t, "copilot-approval-menu.bin")
	trust := readMenuFixture(t, "copilot-trust-menu.bin")
	composer := readMenuFixture(t, "copilot-composer-after-tool.bin")
	for _, tc := range []struct {
		name string
		buf  []byte
		want bool
	}{
		{"tool-call approval menu", approval, true},
		{"folder-trust prompt", trust, true},
		{"composer after a tool call ran", composer, false},
		{"empty buffer", nil, false},
		// The menu was answered: copilot erases its rows and redraws the composer.
		{"approval menu answered and screen redrawn", append(append([]byte(nil), approval...), []byte("\x1b[2J\x1b[H> ready")...), false},
		// Menu-like words the AGENT printed are not a live menu once real UI has scrolled them away.
		{"menu footer text far above the live UI", append([]byte("enter to select · esc to cancel\r\n"), []byte(strings.Repeat("line of output\r\n", 60))...), false},
		{"not-logged-in screen", []byte("You must be logged in. Please use /login to sign in to use Copilot.\r\n"), false},
		// An agent discussing this feature quotes the footer. On the REAL composer screen, right above the
		// live prompt (inside the bottom-rows window), that must not read as a pending menu.
		{"footer quoted by the agent above a live composer", append(append([]byte(nil), composer...), []byte("\r\nthe menu footer reads: ↑/↓ to navigate · enter to select · esc to cancel\r\n")...), false},
		{"footer quoted mid-scrollback of the real composer session", append([]byte("agent: the footer says enter to select · esc to cancel\r\n"), composer...), false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := copilotMenuPending(tc.buf, 120, 40); got != tc.want {
				t.Fatalf("copilotMenuPending = %v, want %v", got, tc.want)
			}
		})
	}
	// A narrow terminal wraps the footer across rows; punctuation-stripped matching still sees it.
	if !copilotMenuPending([]byte("Do you want to allow this?\r\n1. Yes\r\n3. No (Esc)\r\n↑/↓ to navigate · enter to\r\nselect · esc to cancel\r\n"), 30, 12) {
		t.Fatal("a footer wrapped across rows on a narrow terminal must still match")
	}
	// The real menu is drawn inside a bordered box: a wrapped footer carries "│" edges on each row.
	if !copilotMenuPending([]byte("│ Do you want to allow this?   │\r\n│ 1. Yes                       │\r\n│ 3. No (Esc)                  │\r\n│ ↑/↓ to navigate · enter to   │\r\n│ select · esc to cancel       │\r\n╰──────────────────────────────╯\r\n"), 32, 12) {
		t.Fatal("a footer wrapped inside a bordered box must still match (fail-open otherwise)")
	}
}

// t-9874: Claude Code's folder-trust screen comes before it loads the daemon's --settings, so the needs-you hook
// never reports it; the screen is the only signal. Prod path: GET /sessions (the Cockpit, canon wait), the idle
// reaper and Save & End all read menuPendingLocked.
func TestClaudeTrustPendingOnRealCapture(t *testing.T) {
	trust := readMenuFixture(t, "claude-trust-menu.bin")
	for _, tc := range []struct {
		name string
		buf  []byte
		want bool
	}{
		{"folder-trust screen", trust, true},
		{"empty buffer", nil, false},
		{"answered: screen cleared and the composer drawn", append(append([]byte(nil), trust...), []byte("\x1b[2J\x1b[H> ")...), false},
		// Each phrase is required: any two of the three (an agent quoting the screen) are not the screen.
		{"no 'Esc to cancel'", []byte("Yes, I trust this folder\r\nEnter to confirm\r\n> "), false},
		{"no 'Enter to confirm'", []byte("Yes, I trust this folder\r\nEsc to cancel\r\n> "), false},
		{"no 'Yes, I trust this folder'", []byte("No, exit\r\nEnter to confirm · Esc to cancel\r\n> "), false},
		{"trust words far above the live UI", append(append([]byte(nil), trust...), []byte(strings.Repeat("line of output\r\n", 60))...), false},
		{"copilot's trust menu is not claude's", readMenuFixture(t, "copilot-trust-menu.bin"), false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := claudeTrustPending(tc.buf, 120, 40); got != tc.want {
				t.Fatalf("claudeTrustPending = %v, want %v", got, tc.want)
			}
		})
	}
	if !claudeTrustPending([]byte("❯ No, exit\r\n  Yes, I trust this\r\nfolder\r\nEnter to confirm ·\r\nEsc to cancel\r\n"), 20, 12) {
		t.Fatal("the phrases wrapped across rows on a narrow terminal must still match")
	}
}

// t-9874 end to end through a real PTY: a claude session showing the trust screen reads needs-you, the idle
// reaper refuses it, and Save & End answers 409 and types nothing (an Enter would trust the folder for the
// person). The same screen under the pi agent is not a menu: only claude runs the check.
func TestClaudeTrustScreenIsNeedsYouNotIdle(t *testing.T) {
	bin, recv := fakeAgentOnMenu(t, "claude-trust-menu.bin")
	s, ts, sid, tok := startMenuSessionAs(t, bin, config{
		saveFallback: 30 * time.Second, saveQuiesce: time.Hour,
	}, "claude")
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	se.mu.Lock()
	// a minute later: past the working window, where the old code said "idle"
	state, _, _, _ := sessionStateLocked(se, time.Now().Add(time.Minute))
	blocked := reapBlockedLocked(se)
	se.mu.Unlock()
	if state != "needs-you" {
		t.Fatalf("state = %q, want needs-you", state)
	}
	if blocked != reapBlockedMenu {
		t.Fatalf("reapBlockedLocked = %q, want %q", blocked, reapBlockedMenu)
	}
	status, body := postSaveAndEnd(t, ts.URL, sid, tok)
	if status != http.StatusConflict || !strings.Contains(body, "waiting for your answer") {
		t.Fatalf("save-and-end = %d (%s), want 409 with the menu refusal", status, body)
	}
	if b := waitBytes(recv, 600*time.Millisecond); len(b) > 0 {
		t.Fatalf("PTY received %d bytes (%q): Save & End typed into the trust screen", len(b), b)
	}
	se.mu.Lock()
	se.agent = "pi"
	piMenu := se.menuPendingLocked()
	se.mu.Unlock()
	if piMenu {
		t.Fatal("a pi session must not run the claude trust check")
	}
}

// fakeAgentOnMenu prints a captured menu at spawn, then records every byte it
// receives on stdin into recvFile — so "Save & End wrote nothing" is a file-size check.
func fakeAgentOnMenu(t *testing.T, fixture string) (bin, recvFile string) {
	t.Helper()
	dir := t.TempDir()
	bin = filepath.Join(dir, "fake-copilot.sh")
	recvFile = filepath.Join(dir, "received.bin")
	abs, err := filepath.Abs(filepath.Join("testdata", fixture))
	if err != nil {
		t.Fatal(err)
	}
	script := "#!/bin/sh\n" +
		"cat '" + abs + "'\n" +
		"exec cat > '" + recvFile + "'\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

func postSaveAndEnd(t *testing.T, base, sid, tok string) (int, string) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+sid+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Body.Close()
	b, _ := io.ReadAll(r.Body)
	return r.StatusCode, string(b)
}

// waitBytes polls recv until the fake agent has received something, or d passes (t-67a6: a
// fixed sleep then a read). A negative check gets twice saveAndEnd's 300ms text-then-Enter gap.
func waitBytes(recv string, d time.Duration) []byte {
	deadline := time.Now().Add(d)
	for {
		b, _ := os.ReadFile(recv)
		if len(b) > 0 || !time.Now().Before(deadline) {
			return b
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func startMenuSession(t *testing.T, bin string, cfg config) (*server, *httptest.Server, string, string) {
	t.Helper()
	return startMenuSessionAs(t, bin, cfg, "copilot")
}

// startMenuSessionAs is startMenuSession for a given agent kind (t-9874: claude's folder-trust screen).
func startMenuSessionAs(t *testing.T, bin string, cfg config, agent string) (*server, *httptest.Server, string, string) {
	t.Helper()
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	cfg.token, cfg.sprintBin, cfg.projectRoot, cfg.stateDir = bootTok, bin, root, t.TempDir()
	s := newServer(cfg)
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	// stopVerbose (not bare killAllSessions): with verbose logging on, a session's async exit lines
	// otherwise re-create .cockpit-debug.log mid t.TempDir removal ("directory not empty").
	t.Cleanup(func() { stopVerbose(s, root) })
	resp := startSessionWithAgent(t, ts.URL, "t-ab12", agent, bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	// Let the fake agent's menu reach the session buffer.
	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	// Wait for the WHOLE fixture: a size check alone (>500) passed while the menu's footer,
	// the last thing drawn, was still in flight, so a check racing it saw no menu and Save & End
	// ran its full 30s fallback (an intermittent failure under load). t-67a6: the PTY only adds
	// bytes (\n -> \r\n), so the buffer holding at least the fixture's length means all of it
	// landed; the old >500 floor also never held for the 309-byte command menu (a 5s wait).
	want := menuFixtureLen(t, bin)
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		se.mu.Lock()
		n := len(se.buf)
		se.mu.Unlock()
		if n >= want {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	return s, ts, out.Session, out.Token
}

// menuFixtureLen is the byte size of the fixture a fakeAgentOnMenu script replays.
func menuFixtureLen(t *testing.T, bin string) int {
	t.Helper()
	script, err := os.ReadFile(bin)
	if err != nil {
		t.Fatal(err)
	}
	m := regexp.MustCompile(`(?m)^cat '([^']+)'$`).FindSubmatch(script)
	if m == nil {
		t.Fatalf("no fixture in %s", bin)
	}
	fi, err := os.Stat(string(m[1]))
	if err != nil {
		t.Fatal(err)
	}
	return int(fi.Size())
}

// The safety property: with a real approval menu on screen, Save & End answers 409 and
// the PTY receives ZERO bytes — no prompt, no Enter, no Esc — so it cannot approve, reject
// or trust anything. A composer screen still gets the prompt (202).
func TestSaveAndEndNeverTypesIntoCopilotMenu(t *testing.T) {
	for _, tc := range []struct {
		fixture    string
		wantStatus int
		wantBytes  bool
	}{
		{"copilot-approval-menu.bin", http.StatusConflict, false},
		{"copilot-trust-menu.bin", http.StatusConflict, false},
		{"copilot-composer-after-tool.bin", http.StatusAccepted, true},
	} {
		t.Run(tc.fixture, func(t *testing.T) {
			bin, recv := fakeAgentOnMenu(t, tc.fixture)
			s, ts, sid, tok := startMenuSession(t, bin, config{
				saveFallback: 30 * time.Second, saveQuiesce: time.Hour,
			})
			status, body := postSaveAndEnd(t, ts.URL, sid, tok)
			if status != tc.wantStatus {
				t.Fatalf("save-and-end status = %d (%s), want %d", status, body, tc.wantStatus)
			}
			b := waitBytes(recv, 600*time.Millisecond) // long enough for the prompt (300ms gap + Enter) to land if it were sent
			if got := len(b) > 0; got != tc.wantBytes {
				t.Fatalf("PTY received %d bytes (%q), wantBytes=%v", len(b), b, tc.wantBytes)
			}
			s.mu.Lock()
			se := s.sessions[sid]
			s.mu.Unlock()
			se.mu.Lock()
			reaping := se.reaping
			se.mu.Unlock()
			if tc.wantStatus == http.StatusConflict {
				if !strings.Contains(body, "waiting for your answer") {
					t.Errorf("409 body = %q, want the answer-the-prompt message", body)
				}
				if reaping {
					t.Error("a refused Save & End must not leave se.reaping set (it would block the next attempt and the reaper)")
				}
			}
		})
	}
}

// claude/pi sessions are never inspected: the same menu bytes on a claude session must not refuse.
func TestSaveAndEndMenuCheckIsCopilotOnly(t *testing.T) {
	menu := readMenuFixture(t, "copilot-approval-menu.bin")
	for _, agent := range []string{"claude", "pi", ""} {
		se := &session{agent: agent, buf: menu, cols: 120, rows: 40}
		if se.copilotHasPendingMenu() {
			t.Errorf("agent %q: menu check fired for a non-copilot session", agent)
		}
	}
	se := &session{agent: "copilot", buf: menu, cols: 120, rows: 40}
	if !se.copilotHasPendingMenu() {
		t.Error("copilot session on the real approval menu must be pending")
	}
}

// saveAndEnd's own guard (the callers check too): a menu that appears after a caller's
// check must still never receive the prompt, and the reaping flag is released.
func TestSaveAndEndGuardRefusesMenuDirectly(t *testing.T) {
	// t-7c4f: the command-approval menu ("… (Esc to stop)") must be refused the same way.
	for _, fixture := range []string{"copilot-approval-menu.bin", "copilot-command-menu.bin"} {
		t.Run(fixture, func(t *testing.T) { saveAndEndRefusesMenu(t, fixture) })
	}
}

func saveAndEndRefusesMenu(t *testing.T, fixture string) {
	bin, recv := fakeAgentOnMenu(t, fixture)
	s, _, sid, _ := startMenuSession(t, bin, config{
		saveFallback: 30 * time.Second, saveQuiesce: time.Hour,
	})
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	se.mu.Lock()
	se.reaping = true // as the caller sets it before launching saveAndEnd
	se.mu.Unlock()
	s.saveAndEnd(se)
	if b := waitBytes(recv, 600*time.Millisecond); len(b) != 0 {
		t.Fatalf("saveAndEnd wrote %d bytes into a pending menu: %q", len(b), b)
	}
	se.mu.Lock()
	reaping := se.reaping
	se.mu.Unlock()
	if reaping {
		t.Error("saveAndEnd must release se.reaping when it aborts on a menu")
	}
}

// t-f91a: the 409 → 'save-refused' → board contract spans two files that share no code
// (the daemon-served page and the board's scripts). If either side renames the message
// type, a refused Save & End silently becomes an "ended" teardown (or a dead click), so
// pin the string on both sides and the daemon page's 409 branch.
func TestSaveRefusedContractAcrossPages(t *testing.T) {
	page, err := os.ReadFile(filepath.Join("web", "cockpit.html"))
	if err != nil {
		t.Fatal(err)
	}
	// The board's code is app.html plus its static/board-*.js scripts (t-c58e).
	app := filepath.Join("..", "..", "..", "sprint-check-app")
	files, err := filepath.Glob(filepath.Join(app, "static", "board-*.js"))
	if err != nil || len(files) == 0 {
		t.Fatalf("no board scripts under %s (err %v)", filepath.Join(app, "static"), err)
	}
	var board []byte
	for _, f := range append([]string{filepath.Join(app, "app.html")}, files...) {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		board = append(board, b...)
	}
	if !regexp.MustCompile(`r\.status === 409[\s\S]{0,200}type: "save-refused"`).Match(page) {
		t.Error("web/cockpit.html must relay a 409 from save-and-end as a 'save-refused' message (not 'ended')")
	}
	if !strings.Contains(string(board), "d.type === 'save-refused'") || !strings.Contains(string(board), "_onSaveRefused") {
		t.Error("the board's scripts must handle the 'save-refused' message from the daemon page")
	}
}

// ── t-75cb: verbose lifecycle logging coverage ─────────────────────────────────
//
// Each event writes one metadata line to .tickets/<id>/.cockpit-debug.log when debugEnabled is
// on and nothing when it is off; no line ever holds PTY/agent output text (t-ffb9). The fake
// agents print a unique sentinel so "no PTY text" is a substring check on the whole log.

const verboseSentinel = "ZZ-PTY-SENTINEL-9f3a71"

func verboseDebug(t *testing.T, on bool) {
	t.Helper()
	debugEnabled.Store(on)
	t.Cleanup(func() { debugEnabled.Store(false) })
}

// fakeAgentScript writes an executable sh script that prints the sentinel, then runs tail.
func fakeAgentScript(t *testing.T, tail string) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "fake-agent.sh")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nprintf '"+verboseSentinel+"\\n'\n"+tail+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin
}

func readVerboseLog(root, ticket string) string {
	b, _ := os.ReadFile(filepath.Join(root, ".tickets", ticket, ".cockpit-debug.log"))
	return string(b)
}

func waitVerboseLog(t *testing.T, root, ticket, want string) string {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if l := readVerboseLog(root, ticket); strings.Contains(l, want) {
			return l
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("debug log never contained %q; log:\n%s", want, readVerboseLog(root, ticket))
	return ""
}

// stopVerbose kills every session and waits for the async exit lines (readLoop's `exit` and
// waitExit's `wait returned`) to land BEFORE t.TempDir is removed: a debugf firing after the
// kill re-creates .cockpit-debug.log mid-RemoveAll ("directory not empty").
func stopVerbose(s *server, root string) {
	s.mu.Lock()
	var all []*session
	for _, se := range s.sessions {
		all = append(all, se)
	}
	s.mu.Unlock()
	killAllSessions(s)
	deadline := time.Now().Add(3 * time.Second)
	for _, se := range all {
		select {
		case <-se.done:
		case <-time.After(time.Until(deadline)):
		}
	}
	if debugEnabled.Load() {
		for time.Now().Before(deadline) {
			l := readVerboseLog(root, "t-ab12")
			if strings.Count(l, "spawn agent=") <= strings.Count(l, "wait returned") {
				break
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	time.Sleep(50 * time.Millisecond) // the last debugf may still be inside its write
}

func verboseServer(t *testing.T, bin string, cfg config) (*server, *httptest.Server, string) {
	t.Helper()
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	cfg.token, cfg.sprintBin, cfg.projectRoot, cfg.stateDir = bootTok, bin, root, t.TempDir()
	if cfg.saveFallback == 0 {
		cfg.saveFallback = 30 * time.Second
	}
	s := newServer(cfg)
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { stopVerbose(s, root) })
	return s, ts, root
}

func TestVerboseLogSpawnAndAttach(t *testing.T) {
	verboseDebug(t, true)
	bin := fakeAgentScript(t, "exec cat")
	s, ts, root := verboseServer(t, bin, config{})
	r1 := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session string }
	json.NewDecoder(r1.Body).Decode(&out)
	r1.Body.Close()
	log := waitVerboseLog(t, root, "t-ab12", "spawn agent=")
	// The resolved binary and every argv element, so a wrong flag is visible at once.
	for _, want := range []string{"bin=" + strconv.Quote(bin), "--session-id", "sprint start t-ab12"} {
		if !strings.Contains(log, want) {
			t.Errorf("spawn line missing %q; log:\n%s", want, log)
		}
	}
	if !strings.Contains(waitVerboseLog(t, root, "t-ab12", "start spawned new session"), "cwd_differs=false") {
		t.Errorf("a plain start must log cwd_differs=false; log:\n%s", readVerboseLog(root, "t-ab12"))
	}
	// A second start for the live ticket ATTACHES; it must say so and must not spawn again.
	r2 := startSession(t, ts.URL, "t-ab12", bootTok)
	r2.Body.Close()
	log = waitVerboseLog(t, root, "t-ab12", "start attached to live session sid="+out.Session)
	if n := strings.Count(log, "spawn agent="); n != 1 {
		t.Errorf("attach spawned again: %d spawn lines", n)
	}
	// The agent really did print the sentinel into the session — and none of it reached the log.
	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		se.mu.Lock()
		got := strings.Contains(string(se.buf), verboseSentinel)
		se.mu.Unlock()
		if got {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if strings.Contains(readVerboseLog(root, "t-ab12"), verboseSentinel) {
		t.Fatal("PTY text leaked into the debug log")
	}
}

func TestVerboseLogExitCodes(t *testing.T) {
	verboseDebug(t, true)
	for _, tc := range []struct {
		name, tail, want string
		kill             bool
	}{
		{"exit 3", "exit 3", "exit_code=3", false},
		{"clean exit", "exit 0", "exit_code=0", false},
		{"killed", "exec cat", "exit_code=-1", true}, // signal death: -1, never confused with a clean 0
	} {
		t.Run(tc.name, func(t *testing.T) {
			bin := fakeAgentScript(t, tc.tail)
			s, ts, root := verboseServer(t, bin, config{})
			resp := startSession(t, ts.URL, "t-ab12", bootTok)
			var out struct{ Session string }
			json.NewDecoder(resp.Body).Decode(&out)
			resp.Body.Close()
			if tc.kill {
				s.mu.Lock()
				se := s.sessions[out.Session]
				s.mu.Unlock()
				waitVerboseLog(t, root, "t-ab12", "spawn agent=")
				endSession(s, se)
			}
			log := waitVerboseLog(t, root, "t-ab12", "wait returned")
			if !strings.Contains(log, tc.want) {
				t.Errorf("want %q in the wait line; log:\n%s", tc.want, log)
			}
			if strings.Contains(log, verboseSentinel) {
				t.Fatal("PTY text leaked into the debug log")
			}
		})
	}
}

// A persisted .cockpit-cwd lock overrides the requested cwd: the start line must flag it.
func TestVerboseLogCwdOverride(t *testing.T) {
	verboseDebug(t, true)
	bin := fakeAgentScript(t, "exec cat")
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root)
	seedTicketDir(t, root, "t-ab12")
	seedTicketDir(t, wt, "t-ab12")
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd"), []byte(wt+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), saveFallback: 30 * time.Second})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { stopVerbose(s, root) })
	resp := startSessionCwd(t, ts.URL, "t-ab12", "", bootTok) // the picker asks for the main checkout
	resp.Body.Close()
	log := waitVerboseLog(t, root, "t-ab12", "start spawned new session")
	if !strings.Contains(log, "cwd_differs=true") {
		t.Errorf("a lock overriding the requested cwd must log cwd_differs=true; log:\n%s", log)
	}
}

func TestVerboseLogPreviewRootReasons(t *testing.T) {
	verboseDebug(t, true)
	bin := fakeAgentScript(t, "exec cat")
	s, ts, root := verboseServer(t, bin, config{})
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	_ = s
	inRoot := filepath.Join(root, "site", "index.html")
	os.MkdirAll(filepath.Dir(inRoot), 0o755)
	os.WriteFile(inRoot, []byte("x"), 0o644)
	outside := filepath.Join(t.TempDir(), "index.html")
	os.WriteFile(outside, []byte("x"), 0o644)
	for _, tc := range []struct {
		path, want string
		code       int
	}{
		{inRoot, "preview-root accepted", http.StatusNoContent},
		{outside, "reason=outside allowed roots", http.StatusBadRequest},
		{"site/index.html", "reason=not absolute", http.StatusBadRequest},
		{filepath.Join(root, "missing-dir", "index.html"), "reason=directory unresolvable", http.StatusBadRequest},
	} {
		body, _ := json.Marshal(map[string]string{"path": tc.path})
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/preview-root", bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+out.Token)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		if r.StatusCode != tc.code {
			t.Errorf("path %q: status %d, want %d (logging must not change the response)", tc.path, r.StatusCode, tc.code)
		}
		waitVerboseLog(t, root, "t-ab12", tc.want)
	}
}

// With verbose logging off none of the new sites may write anything — not even create the file.
func TestVerboseLogOffWritesNothing(t *testing.T) {
	verboseDebug(t, false)
	bin := fakeAgentScript(t, "exec cat")
	s, ts, root := verboseServer(t, bin, config{})
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	startSession(t, ts.URL, "t-ab12", bootTok).Body.Close() // attach
	body, _ := json.Marshal(map[string]string{"path": filepath.Join(root, "x", "index.html")})
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+out.Session+"/preview-root", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+out.Token)
	if r, err := http.DefaultClient.Do(req); err == nil {
		r.Body.Close()
	}
	time.Sleep(200 * time.Millisecond)
	postSaveAndEnd(t, ts.URL, out.Session, out.Token)
	time.Sleep(800 * time.Millisecond)
	killAllSessions(s)
	time.Sleep(300 * time.Millisecond)
	if _, err := os.Stat(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-debug.log")); err == nil {
		t.Fatalf("debug logging is off but a log file exists:\n%s", readVerboseLog(root, "t-ab12"))
	}
}

// t-75cb: concurrent debugf calls (a fast exit fires spawn/wait/exit from three goroutines) must
// not lose lines to the read-modify-write append.
func TestDebugfConcurrentAppendsKeepEveryLine(t *testing.T) {
	verboseDebug(t, true)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	se := &session{ticket: "t-ab12", ticketsDir: filepath.Join(root, ".tickets")}
	const n = 60
	var wg sync.WaitGroup
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func(i int) { defer wg.Done(); se.debugf("concurrent line %d", i) }(i)
	}
	wg.Wait()
	log := readVerboseLog(root, "t-ab12")
	if got := strings.Count(log, "concurrent line "); got != n {
		t.Fatalf("%d of %d concurrent debug lines survived", got, n)
	}
}

// t-824e: the daemon alone decides a session's displayed state.
func TestSessionStateDerivation(t *testing.T) {
	now := time.Now()
	claudeTrust := readMenuFixture(t, "claude-trust-menu.bin")
	menu := []byte("Do you want to allow this?\r\n1. Yes\r\n3. No (Esc)\r\n↑/↓ to navigate · enter to\r\nselect · esc to cancel\r\n")
	cases := []struct {
		name                string
		se                  *session
		state, signal       string
		stateSecs, idleSecs int64
	}{
		{"hook question", &session{agent: "claude", status: "needs-you", statusSince: now.Add(-42 * time.Second), lastActivity: now.Add(-40 * time.Second)}, "needs-you", "hook", 42, 40},
		{"finished at the prompt", &session{agent: "claude", status: "awaiting-input", statusSince: now.Add(-70 * time.Second), lastActivity: now.Add(-90 * time.Second)}, "done", "hook", 70, 90},
		{"output 5s ago", &session{agent: "claude", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-5 * time.Second)}, "working", "hook", 5, 5},
		{"quiet 20s", &session{agent: "claude", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-20 * time.Second)}, "idle", "hook", 20, 20},
		{"copilot menu pending (first sighting)", &session{agent: "copilot", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-30 * time.Second), buf: menu, cols: 30, rows: 12}, "needs-you", "copilot-menu", 0, 30},
		{"claude folder-trust screen (t-9874)", &session{agent: "claude", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-30 * time.Second), buf: claudeTrust, cols: 120, rows: 40}, "needs-you", "hook", 0, 30},
		{"copilot working", &session{agent: "copilot", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-2 * time.Second)}, "working", "copilot-menu", 2, 2},
		{"pi quiet", &session{agent: "pi", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now.Add(-3 * time.Minute)}, "idle", "activity", 180, 180},
	}
	for _, c := range cases {
		state, stateSecs, idleSecs, signal := sessionStateLocked(c.se, now)
		if state != c.state || signal != c.signal || stateSecs != c.stateSecs || idleSecs != c.idleSecs {
			t.Errorf("%s: got (%s, %d, %d, %s), want (%s, %d, %d, %s)", c.name, state, stateSecs, idleSecs, signal, c.state, c.stateSecs, c.idleSecs, c.signal)
		}
	}
}

// t-824e: /sessions carries the derived state fields and still no token.
func TestSessionsEndpointStateFields(t *testing.T) {
	bin := fakeAgentThatIgnores(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	s.mu.Lock()
	s.sessions[out.Session].setStatus("needs-you")
	s.mu.Unlock()
	r, err := http.Get(ts.URL + "/sessions")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := io.ReadAll(r.Body)
	r.Body.Close()
	var rows []map[string]any
	if err := json.Unmarshal(raw, &rows); err != nil || len(rows) != 1 {
		t.Fatalf("rows: %v %s", err, raw)
	}
	row := rows[0]
	if row["state"] != "needs-you" || row["signal"] != "hook" {
		t.Errorf("row = %v", row)
	}
	for _, k := range []string{"state_secs", "idle_secs"} {
		if _, ok := row[k].(float64); !ok {
			t.Errorf("%s missing or not a number: %v", k, row)
		}
	}
	if strings.Contains(string(raw), out.Token) || strings.Contains(string(raw), bootTok) {
		t.Errorf("a token leaked into /sessions: %s", raw)
	}
	v, _ := http.Get(ts.URL + "/version")
	var ver map[string]any
	json.NewDecoder(v.Body).Decode(&ver)
	v.Body.Close()
	if _, ok := ver["idle_timeout_secs"]; ok {
		t.Errorf("/version still reports an idle timeout (t-deff): %v", ver)
	}
	if _, ok := ver["idle_timeout_main_secs"]; ok {
		t.Errorf("/version still reports an idle timeout (t-deff): %v", ver)
	}
}

// t-824e: the hook's "awaiting-input" post is accepted over HTTP, shows as done in /sessions, and
// the human's next keystroke resets it to running (same as needs-you).
func TestAwaitingInputStatusOverHTTP(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	s.mu.Lock()
	statusTok := s.sessions[out.Session].statusToken
	s.mu.Unlock()
	post := func(action, tok, body string) int {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/"+action, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}
	row := func() map[string]any {
		r, err := http.Get(base + "/sessions")
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		var rows []map[string]any
		if err := json.NewDecoder(r.Body).Decode(&rows); err != nil || len(rows) != 1 {
			t.Fatalf("rows: %v %v", err, rows)
		}
		return rows[0]
	}
	if got := post("status", statusTok, "awaiting-input"); got != http.StatusNoContent {
		t.Fatalf("awaiting-input: want 204, got %d", got)
	}
	if r := row(); r["status"] != "awaiting-input" || r["state"] != "done" {
		t.Fatalf("after awaiting-input: %v", r)
	}
	if got := post("input", out.Token, "next prompt\r"); got != http.StatusNoContent {
		t.Fatalf("input: want 204, got %d", got)
	}
	if r := row(); r["status"] != "running" || r["state"] != "working" {
		t.Fatalf("input must reset awaiting-input to running: %v", r)
	}
}

// t-7c4f: automatic terminal replies are not the human answering.
func TestIsTerminalReport(t *testing.T) {
	for _, tc := range []struct {
		in   string
		want bool
	}{
		{"\x1b[I", true}, {"\x1b[O", true}, {"\x1b[I\x1b[O", true},
		{"\x1b[24;80R", true}, {"\x1b[0n", true}, {"\x1b[?1;2c", true}, {"\x1b[>0;276;0c", true},
		{"\x1b[?2004;1$y", true}, {"\x1b[?0u", true}, {"\x1b[?997;1n", true},
		{"\x1b]11;rgb:1b1b/2323/3030\x07", true}, {"\x1b]10;rgb:e6e6/ebeb/f2f2\x1b\\", true},
		{"\x1bP>|xterm.js(5.5.0)\x1b\\", true},
		{"", false}, {"y", false}, {"\r", false}, {"1", false}, {"\x1b", false}, // Esc alone is a real key
		{"\x1b[A", false}, {"\x1b[B", false}, // arrow keys answer menus
		{"\x1b[<0;10;5M", false},                                    // mouse
		{"hello world", false}, {"\x1b[200~pasted\x1b[201~", false}, // typing, bracketed paste
		{"\x1b[I1", false}, {"1\x1b[O", false}, // a key alongside a report
	} {
		if got := isTerminalReport([]byte(tc.in)); got != tc.want {
			t.Errorf("isTerminalReport(%q) = %v, want %v", tc.in, got, tc.want)
		}
	}
}

// t-7c4f: opening a waiting session sends a focus-in report; needs-you must survive it
// (and the idle timer must not reset), while a real keystroke still answers.
func TestFocusReportKeepsNeedsYou(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	post := func(action, tok, body string) {
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/"+action, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		if r.StatusCode != http.StatusNoContent {
			t.Fatalf("%s %q: status %d", action, body, r.StatusCode)
		}
	}
	post("status", se.statusToken, "needs-you")
	// humanInputAt is bumped only by input (lastActivity also moves on the agent's own
	// output, which the fake agent's echo produces), so it shows what the input path did.
	se.mu.Lock()
	before := se.humanInputAt
	se.mu.Unlock()
	post("input", out.Token, "\x1b[I")
	post("input", out.Token, "\x1b[24;80R")
	se.mu.Lock()
	status, human := se.status, se.humanInputAt
	se.mu.Unlock()
	if status != "needs-you" || !human.Equal(before) {
		t.Fatalf("after focus/CPR reports: status %q, humanInputAt moved %v", status, human.Sub(before))
	}
	// The report still reached the agent: the fake agent's terminal echoes it back.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		se.mu.Lock()
		got := strings.Contains(string(se.buf), "[24;80R")
		se.mu.Unlock()
		if got {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	se.mu.Lock()
	echoed := strings.Contains(string(se.buf), "[24;80R")
	se.mu.Unlock()
	if !echoed {
		t.Fatal("the report never reached the PTY")
	}
	post("input", out.Token, "1")
	se.mu.Lock()
	status = se.status
	se.mu.Unlock()
	if status != "running" {
		t.Fatalf("a real keystroke must answer: status %q", status)
	}
}

// t-7c4f: Copilot's command-approval menu ends "… (Esc to stop)", not "No (Esc)".
func TestCopilotCommandMenuDetected(t *testing.T) {
	cmd := []byte("Start sprint ticket t-uep0\r\n  sprint start t-uep0\r\nDo you want to run this command?\r\n❯ 1. Yes\r\n  2. Yes, and don't ask again for `sprint` in this repo (~/Downloads/ToDo)\r\n" +
		"  3. No, and tell Copilot what to do differently (Esc to stop)\r\n↑/↓ to navigate · enter to select · esc to cancel\r\n")
	if !copilotMenuPending(cmd, 120, 40) {
		t.Fatal("command-approval menu not detected")
	}
	if copilotMenuPending([]byte("the footer reads: ↑/↓ to navigate · enter to select · esc to cancel\r\n"), 120, 40) {
		t.Fatal("a quoted footer alone must not count")
	}
	if copilotMenuPending([]byte("press Esc to stop the run\r\n↑/↓ to navigate · enter to select\r\n"), 120, 40) {
		t.Fatal("\"esc to stop\" without the full footer must not count")
	}
	// Its age counts from the first sighting, not from Copilot's redraws.
	now := time.Now()
	se := &session{agent: "copilot", status: "running", statusSince: now.Add(-time.Hour), lastActivity: now, buf: cmd, cols: 120, rows: 40}
	sessionStateLocked(se, now)
	se.lastActivity = now.Add(45 * time.Second) // a redraw just now
	state, secs, _, _ := sessionStateLocked(se, now.Add(45*time.Second))
	if state != "needs-you" || secs != 45 {
		t.Fatalf("menu age: state %q secs %d, want needs-you 45", state, secs)
	}
	se.buf = append(se.buf, []byte("\x1b[2J\x1b[H> ready")...) // answered: menu erased
	state, _, _, _ = sessionStateLocked(se, now.Add(50*time.Second))
	if state == "needs-you" || !se.menuSince.IsZero() {
		t.Fatalf("after the menu closed: state %q menuSince %v", state, se.menuSince)
	}
}

// t-47f1: a scratch session starts with no ticket, no sprint prompt, and keeps its state
// out of the project's .tickets/.
func TestScratchSessionStart(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "s-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || out.Session == "" {
		t.Fatalf("scratch start: status %d", resp.StatusCode)
	}
	argv := string(waitFile(t, argvFile, 3*time.Second))
	if strings.Contains(argv, "sprint start") || !strings.Contains(argv, "ARG:--session-id") || !strings.Contains(argv, "ARG:--settings") {
		t.Fatalf("scratch argv must carry --session-id and the hook settings but no sprint prompt:\n%s", argv)
	}
	dir := s.sessionStateDir(s.cfg.projectRoot, "s-ab12")
	if !strings.HasPrefix(dir, filepath.Join(s.cfg.stateDir, "scratch")+string(filepath.Separator)) {
		t.Fatalf("scratch state dir %q is not under the daemon state dir", dir)
	}
	for _, f := range []string{".cockpit-session-id", ".cockpit-agent", "cockpit-sessions.md"} {
		if _, err := os.Stat(filepath.Join(dir, f)); err != nil {
			t.Errorf("scratch state file %s missing: %v", f, err)
		}
	}
	if _, err := os.Stat(filepath.Join(s.cfg.projectRoot, ".tickets", "s-ab12")); !os.IsNotExist(err) {
		t.Fatalf("a scratch session must not write into the project's .tickets/ (stat err %v)", err)
	}
	// The same id attaches to the live session.
	again := startSession(t, base, "s-ab12", bootTok)
	var out2 struct{ Session string }
	json.NewDecoder(again.Body).Decode(&out2)
	again.Body.Close()
	if out2.Session != out.Session {
		t.Fatalf("same scratch id must attach: got %q want %q", out2.Session, out.Session)
	}
	// t-e162 / t-5a4b: a second scratch normally needs a worktree, but a folder without git can't
	// have one, so the sessions share the folder instead of failing.
	second := startSession(t, base, "s-cd34", bootTok)
	second.Body.Close()
	if second.StatusCode != http.StatusOK {
		t.Fatalf("second scratch without git: status %d, want 200 (shared folder)", second.StatusCode)
	}
	// A ticket session in the same project is unaffected by the scratch rule.
	tk := startSession(t, base, "t-ab12", bootTok)
	tk.Body.Close()
	if tk.StatusCode != http.StatusOK {
		t.Fatalf("ticket start next to a scratch: status %d", tk.StatusCode)
	}
	// Save & End is refused for scratch.
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+out.Session+"/save-and-end", nil)
	req.Header.Set("Authorization", "Bearer "+out.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	if r.StatusCode != http.StatusConflict {
		t.Fatalf("save-and-end on scratch: status %d, want 409", r.StatusCode)
	}
}

// t-47f1: ids reach file paths and argv — only ^[ts]-[a-z0-9]{4}$ gets through.
func TestScratchHostileIDsRejected(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	for _, id := range []string{"s-../x", "s-AAAA", "s-12345", "s-ab1", "x-abcd", "s-ab12\n", "s-ab/2", "../s-ab12"} {
		resp := startSession(t, base, id, bootTok)
		resp.Body.Close()
		if resp.StatusCode != http.StatusBadRequest {
			t.Errorf("id %q: status %d, want 400", id, resp.StatusCode)
		}
	}
	if entries, _ := os.ReadDir(filepath.Join(s.cfg.stateDir, "scratch")); len(entries) != 0 {
		t.Fatalf("a rejected id created scratch state: %v", entries)
	}
}

// t-47f1: scratch sessions run in the main checkout only until t-e162.
func TestScratchRefusesWorktreeCwd(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	wt := gitWorktreeFixture(t, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSessionCwd(t, ts.URL, "s-ab12", wt, bootTok)
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest || !strings.Contains(string(b), "the daemon picks a scratch session's directory") {
		t.Fatalf("scratch in a worktree: status %d body %q", resp.StatusCode, b)
	}
	if entries, _ := os.ReadDir(filepath.Join(s.cfg.stateDir, "scratch")); len(entries) != 0 {
		t.Fatalf("a refused scratch start left state behind: %v", entries)
	}
}

// t-47f1: Reap now ends a scratch session with no save prompt. t-86fe: one with
// uncommitted changes is ended too, its changes kept and noted in HANDOFF.md.
func TestReapNowScratch(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name  string
		dirty bool
	}{{"clean checkout ends", false}, {"uncommitted changes: ends, keeps and notes them", true}} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			recv := filepath.Join(dir, "received.bin")
			bin := filepath.Join(dir, "fake-agent.sh")
			if err := os.WriteFile(bin, []byte("#!/bin/sh\nprintf 'READY\\n'\ncat > \""+recv+"\"\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			root := t.TempDir()
			initGitRepo(t, root)
			if tc.dirty {
				os.WriteFile(filepath.Join(root, "notes.txt"), []byte("work in progress\n"), 0o644)
			}
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455", saveFallback: 30 * time.Second})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			resp := startSession(t, ts.URL, "s-ab12", bootTok)
			var out struct{ Session string }
			json.NewDecoder(resp.Body).Decode(&out)
			resp.Body.Close()
			s.mu.Lock()
			se := s.sessions[out.Session]
			s.mu.Unlock()
			makeIdle(t, s, out.Session)
			if code, body := endSessionReq(t, ts.URL, bootTok, endBody(s, out.Session, "reap")); code != http.StatusAccepted {
				t.Fatalf("reap: want 202, got %d %s", code, body)
			}
			deadline := time.Now().Add(3 * time.Second)
			for time.Now().Before(deadline) && !se.isExited() {
				time.Sleep(100 * time.Millisecond)
			}
			time.Sleep(300 * time.Millisecond)
			if !se.isExited() {
				t.Fatalf("dirty=%v: Reap now must end the scratch session", tc.dirty)
			}
			if tc.dirty {
				if b, _ := os.ReadFile(filepath.Join(root, "notes.txt")); string(b) != "work in progress\n" {
					t.Fatal("Reap now must keep the changes")
				}
				if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "s-ab12: 1 file changed in the main checkout — left by Save & End") {
					t.Fatalf("end not noted:\n%s", b)
				}
			}
			if b, _ := os.ReadFile(recv); len(b) != 0 {
				t.Fatalf("Reap now typed into a scratch session: %q", b)
			}
		})
	}
}

// t-e162: later scratch sessions get their own scratch/<n> worktree; it is removed on
// exit only when nothing was done in it.
func TestScratchWorktrees(t *testing.T) {
	t.Parallel()
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	initGitRepo(t, root)
	os.WriteFile(filepath.Join(root, ".gitignore"), []byte(".tickets/\n"), 0o644)
	gitIn := func(dir string, args ...string) string {
		t.Helper()
		out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	gitIn(root, "add", ".gitignore")
	gitIn(root, "commit", "-q", "-m", "ignore tickets")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	t.Cleanup(func() { exec.Command("git", "-C", root, "worktree", "prune").Run() })
	type started struct{ Session, Token, Cwd string }
	start := func(id string) started {
		t.Helper()
		resp := startSessionCwd(t, ts.URL, id, root, bootTok)
		var out started
		json.NewDecoder(resp.Body).Decode(&out)
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("start %s: status %d", id, resp.StatusCode)
		}
		return out
	}
	kill := func(st started) {
		t.Helper()
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+st.Session+"/kill", nil)
		req.Header.Set("Authorization", "Bearer "+st.Token)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		s.mu.Lock()
		se := s.sessions[st.Session]
		s.mu.Unlock()
		deadline := time.Now().Add(5 * time.Second)
		for se != nil && !se.isExited() && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
		}
		time.Sleep(300 * time.Millisecond) // cleanup runs right after exit
	}
	resolvedRoot, _ := filepath.EvalSymlinks(root)
	wtDir := func(n int) string {
		return filepath.Join(filepath.Dir(resolvedRoot), filepath.Base(resolvedRoot)+"-worktrees", fmt.Sprintf("scratch-%d", n))
	}
	branchExists := func(b string) bool {
		return exec.Command("git", "-C", root, "rev-parse", "--verify", "--quiet", "refs/heads/"+b).Run() == nil
	}
	t.Cleanup(func() {
		os.RemoveAll(filepath.Join(filepath.Dir(resolvedRoot), filepath.Base(resolvedRoot)+"-worktrees"))
	})

	first := start("s-aa01")
	if !common.SamePath(first.Cwd, resolvedRoot) && !common.SamePath(first.Cwd, root) {
		t.Fatalf("first scratch should run in the main checkout, got %q", first.Cwd)
	}
	second := start("s-bb02")
	if second.Cwd != wtDir(1) || !branchExists("scratch/1") {
		t.Fatalf("second scratch cwd %q, want %q on scratch/1", second.Cwd, wtDir(1))
	}
	gitIn(root, "branch", "scratch/2") // taken → next free is 3
	third := start("s-cc03")
	if third.Cwd != wtDir(3) || !branchExists("scratch/3") {
		t.Fatalf("third scratch cwd %q, want %q", third.Cwd, wtDir(3))
	}
	// Clean → removed with its branch.
	kill(second)
	if _, err := os.Stat(wtDir(1)); !os.IsNotExist(err) || branchExists("scratch/1") {
		t.Fatalf("an unused scratch worktree must be removed (stat err %v, branch exists %v)", err, branchExists("scratch/1"))
	}
	// Uncommitted change → kept.
	os.WriteFile(filepath.Join(wtDir(3), "notes.txt"), []byte("wip\n"), 0o644)
	kill(third)
	if _, err := os.Stat(filepath.Join(wtDir(3), "notes.txt")); err != nil || !branchExists("scratch/3") {
		t.Fatalf("a scratch worktree with uncommitted changes must be kept (stat err %v)", err)
	}
	// A commit beyond its start → kept (the freed scratch/1 is reused).
	fourth := start("s-dd04")
	if fourth.Cwd != wtDir(1) {
		t.Fatalf("fourth scratch cwd %q, want the freed %q", fourth.Cwd, wtDir(1))
	}
	os.WriteFile(filepath.Join(wtDir(1), "done.txt"), []byte("done\n"), 0o644)
	gitIn(wtDir(1), "add", "done.txt")
	gitIn(wtDir(1), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "work")
	kill(fourth)
	if _, err := os.Stat(wtDir(1)); err != nil || !branchExists("scratch/1") {
		t.Fatalf("a scratch worktree with commits must be kept (stat err %v)", err)
	}
}

// t-e162: the daemon's own dirty check keeps a worktree with uncommitted work (git's
// `worktree remove` refusing it too is a second layer, not the one relied on).
func TestScratchWorktreeRemoveKeepsDirty(t *testing.T) {
	root := t.TempDir()
	initGitRepo(t, root)
	wt, err := createScratchWorktree(root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		exec.Command("git", "-C", root, "worktree", "remove", "--force", wt.Path).Run()
		os.RemoveAll(filepath.Dir(wt.Path))
	})
	os.WriteFile(filepath.Join(wt.Path, "wip.txt"), []byte("wip\n"), 0o644)
	var logged []string
	wt.remove(root, func(f string, a ...any) { logged = append(logged, fmt.Sprintf(f, a...)) })
	if len(logged) != 1 || !strings.Contains(logged[0], "kept: uncommitted changes") {
		t.Fatalf("want the dirty check to keep it, got log %q", logged)
	}
	if _, err := os.Stat(filepath.Join(wt.Path, "wip.txt")); err != nil {
		t.Fatalf("work removed: %v", err)
	}
}

// ── t-f553: scratch title, promote, adopt ────────────────────────────────────

type scratchStarted struct{ Session, Token, Cwd string }

func startScratchSession(t *testing.T, base, id, cwd string) scratchStarted {
	t.Helper()
	resp := startSessionCwd(t, base, id, cwd, bootTok)
	var out scratchStarted
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start %s: status %d", id, resp.StatusCode)
	}
	return out
}

func postSession(t *testing.T, base string, st scratchStarted, action, body string) (int, string) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+st.Session+"/"+action, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+st.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(r.Body)
	r.Body.Close()
	return r.StatusCode, string(b)
}

func writeOpenTicket(t *testing.T, root, id string) {
	t.Helper()
	dir := filepath.Join(root, ".tickets", id)
	os.MkdirAll(dir, 0o755)
	os.WriteFile(filepath.Join(dir, "ticket.md"), []byte("---\nid: "+id+"\nstatus: open\n---\n# Promoted\n"), 0o644)
}

func TestScratchTitle(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, _ := newTestServerWithAddr(t, bin)
	st := startScratchSession(t, base, "s-ab12", "")
	long := strings.Repeat("x", 120)
	if code, _ := postSession(t, base, st, "title", `{"title":"  Why\r\n does\u0007 it fail `+long+`"}`); code != http.StatusNoContent {
		t.Fatalf("title: %d", code)
	}
	r, _ := http.Get(base + "/sessions")
	var rows []map[string]any
	json.NewDecoder(r.Body).Decode(&rows)
	r.Body.Close()
	title, _ := rows[0]["title"].(string)
	if strings.ContainsAny(title, "\r\n\u0007") || len([]rune(title)) > 80 || !strings.HasPrefix(title, "Why does it fail") {
		t.Fatalf("title not sanitized: %q", title)
	}
	tk := startScratchSession(t, base, "t-ab12", "")
	if code, _ := postSession(t, base, tk, "title", `{"title":"x"}`); code != http.StatusConflict {
		t.Fatalf("title on a ticket session: %d, want 409", code)
	}
}

func TestScratchPromote(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	recv := filepath.Join(dir, "received.bin")
	bin := filepath.Join(dir, "fake-agent.sh")
	os.WriteFile(bin, []byte("#!/bin/sh\nprintf 'READY\\n'\ncat > \""+recv+"\"\n"), 0o755)
	_, base, s := newTestServerWithAddr(t, bin)
	st := startScratchSession(t, base, "s-ab12", "")
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	// Waiting on the human → refused, nothing typed.
	se.setStatus("needs-you")
	if code, _ := postSession(t, base, st, "promote", `{}`); code != http.StatusConflict {
		t.Fatalf("promote while needs-you: %d, want 409", code)
	}
	se.setStatus("running")
	se.mu.Lock()
	savedBuf := se.buf
	se.agent = "copilot"
	se.buf, se.cols, se.rows = []byte("Do you want to allow this?\r\n1. Yes\r\n3. No (Esc)\r\n↑/↓ to navigate · enter to\r\nselect · esc to cancel\r\n"), 30, 12
	se.mu.Unlock()
	if code, _ := postSession(t, base, st, "promote", `{}`); code != http.StatusConflict {
		t.Fatalf("promote on a Copilot menu: %d, want 409", code)
	}
	se.mu.Lock()
	se.agent, se.buf = "claude", savedBuf
	se.mu.Unlock()
	time.Sleep(300 * time.Millisecond)
	if b, _ := os.ReadFile(recv); len(b) != 0 {
		t.Fatalf("a refused promote typed into the agent: %q", b)
	}
	postSession(t, base, st, "title", `{"title":"Skill Eval on Windows"}`)
	if code, _ := postSession(t, base, st, "promote", `{"then_end":true}`); code != http.StatusNoContent {
		t.Fatalf("promote: %d", code)
	}
	var got string
	for i := 0; i < 30 && !strings.Contains(got, "\n"); i++ {
		time.Sleep(100 * time.Millisecond)
		b, _ := os.ReadFile(recv)
		got = string(b)
	}
	for _, want := range []string{"tkt create", `"Skill Eval on Windows"`, "## Problem", "## Open questions", "CANON_TICKET:", "don't continue working"} {
		if !strings.Contains(got, want) {
			t.Errorf("promote prompt missing %q:\n%q", want, got)
		}
	}
	tk := startScratchSession(t, base, "t-ab12", "")
	if code, _ := postSession(t, base, tk, "promote", `{}`); code != http.StatusConflict {
		t.Fatalf("promote on a ticket session: %d, want 409", code)
	}
}

func TestScratchAdopt(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	root := s.cfg.projectRoot
	st := startScratchSession(t, base, "s-ab12", "")
	scratchID, _ := os.ReadFile(filepath.Join(s.sessionStateDir(root, "s-ab12"), ".cockpit-session-id"))
	// Untrusted id from the agent's output: malformed or missing → refused, nothing written.
	for _, body := range []string{`{"ticket":"../x"}`, `{"ticket":"t-ZZZZ"}`, `{"ticket":"t-zz99"}`} {
		if code, _ := postSession(t, base, st, "adopt", body); code != http.StatusBadRequest {
			t.Fatalf("adopt %s: %d, want 400", body, code)
		}
	}
	if _, err := os.Stat(filepath.Join(root, ".tickets", "t-zz99")); !os.IsNotExist(err) {
		t.Fatal("a refused adopt created a ticket folder")
	}
	// A ticket that isn't new — already started, or already holding a session — is refused untouched.
	writeOpenTicket(t, root, "t-ip01")
	os.WriteFile(filepath.Join(root, ".tickets", "t-ip01", "ticket.md"), []byte("---\nid: t-ip01\nstatus: in_progress\n---\n"), 0o644)
	writeOpenTicket(t, root, "t-ss01")
	os.WriteFile(filepath.Join(root, ".tickets", "t-ss01", ".cockpit-session-id"), []byte("keep-me\n"), 0o600)
	for _, id := range []string{"t-ip01", "t-ss01"} {
		if code, _ := postSession(t, base, st, "adopt", `{"ticket":"`+id+`"}`); code != http.StatusConflict {
			t.Fatalf("adopt %s: %d, want 409", id, code)
		}
		if _, err := os.Stat(filepath.Join(root, ".tickets", id, ".cockpit-adopted")); !os.IsNotExist(err) {
			t.Fatalf("a refused adopt marked %s adopted", id)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(root, ".tickets", "t-ss01", ".cockpit-session-id")); string(b) != "keep-me\n" {
		t.Fatalf("a refused adopt overwrote the session id: %q", b)
	}
	writeOpenTicket(t, root, "t-cd34")
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	if code, body := postSession(t, base, st, "adopt", `{"ticket":"t-cd34"}`); code != http.StatusOK || !strings.Contains(body, `"ticket":"t-cd34"`) {
		t.Fatalf("adopt: %d %s", code, body)
	}
	td := filepath.Join(root, ".tickets", "t-cd34")
	id, _ := os.ReadFile(filepath.Join(td, ".cockpit-session-id"))
	if strings.TrimSpace(string(id)) == "" || string(id) != string(scratchID) {
		t.Fatalf("conversation id not handed over: %q vs %q", id, scratchID)
	}
	for _, f := range []string{".cockpit-agent", ".cockpit-cwd", ".cockpit-adopted"} {
		if _, err := os.Stat(filepath.Join(td, f)); err != nil {
			t.Errorf("%s missing after adopt: %v", f, err)
		}
	}
	deadline := time.Now().Add(3 * time.Second)
	for !se.isExited() && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if !se.isExited() {
		t.Fatal("the scratch session must end after adopt")
	}
	waitSnapshotGone(t, s, "s-ab12") // t-d9e6: handed to the ticket — not offered after a restart
	// Starting the adopted (still open) ticket resumes that conversation as its sprint.
	claudeDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", claudeDir)
	os.MkdirAll(filepath.Join(claudeDir, "projects", "p"), 0o755)
	os.WriteFile(filepath.Join(claudeDir, "projects", "p", strings.TrimSpace(string(scratchID))+".jsonl"), []byte("{}\n"), 0o644)
	os.Remove(argvFile)
	startScratchSession(t, base, "t-cd34", "")
	argv := waitFile(t, argvFile, 3*time.Second)
	if !strings.Contains(argv, "ARG:--resume\nARG:"+strings.TrimSpace(string(scratchID))+"\n") || !strings.Contains(argv, "ARG:sprint start t-cd34") {
		t.Fatalf("adopted ticket must resume the scratch conversation with sprint start:\n%s", argv)
	}
}

// ── t-5eb5: a scratch agent's own sprint start ────────────────────────────────

// writeStarted appends a sprint.started line to the events log under home, as tools/sprint writes it (session optional).
func writeStarted(t *testing.T, home, project, ticket, session string, at time.Time) {
	t.Helper()
	data := map[string]string{"ticket": ticket}
	if session != "" {
		data["session"] = session
	}
	b, err := events.Line("sprint.started", "sprint", project, data, at.UTC())
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	f, err := os.OpenFile(filepath.Join(dir, at.UTC().Format("2006-01-02")+".jsonl"), os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	f.Write(append(b, '\n'))
	f.Close()
}

func getSession(t *testing.T, base string, st scratchStarted, action string) (int, string) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, base+"/session/"+st.Session+"/"+action, nil)
	req.Header.Set("Authorization", "Bearer "+st.Token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(b)
}

func setActive(se *session, at time.Time) {
	se.mu.Lock()
	se.lastActivity, se.status = at, "running"
	se.mu.Unlock()
}

// The adopt guard for a ticket the scratch agent started itself: every input it must refuse, the offer route, the handover,
// and the resume (no sprint start / continue typed into the running sprint).
func TestScratchAdoptStarted(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, argvFile, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	root := s.cfg.projectRoot
	st := startScratchSession(t, base, "s-ab12", "")
	scratchID, _ := os.ReadFile(filepath.Join(s.sessionStateDir(root, "s-ab12"), ".cockpit-session-id"))
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	se.mu.Lock()
	proj, began := se.projectRoot, se.started
	se.mu.Unlock()
	waitFirstOutput(t, se)                    // a late READY resets the clock (t-bcb8)
	setActive(se, time.Now().Add(-time.Hour)) // idle: its turn is over
	now := time.Now()

	// Nothing started yet: no offer.
	if code, body := getSession(t, base, st, "started-ticket"); code != http.StatusOK || !strings.Contains(body, `"ticket":""`) {
		t.Fatalf("started-ticket before any sprint: %d %s", code, body)
	}
	cases := []struct{ id, why string }{
		{"t-a001", "another session's event"},
		{"t-a002", "another project's event"},
		{"t-a003", "an event older than the session"},
		{"t-a004", "no event"},
		{"t-a005", "a saved claude conversation"},
		{"t-a006", "a saved copilot conversation"},
		{"t-a007", "a live session on the ticket"},
		{"t-a009", "a closed ticket"},
	}
	for _, c := range cases {
		status := "in_progress"
		if c.id == "t-a009" {
			status = "closed"
		}
		writeTicketStatus(t, root, c.id, status)
		dir := filepath.Join(root, ".tickets", c.id)
		switch c.id {
		case "t-a001":
			writeStarted(t, home, proj, c.id, "other-session", now)
		case "t-a002":
			writeStarted(t, home, filepath.Join(t.TempDir(), "elsewhere"), c.id, st.Session, now)
		case "t-a003":
			writeStarted(t, home, proj, c.id, st.Session, began.Add(-time.Minute))
		case "t-a004":
		default:
			writeStarted(t, home, proj, c.id, st.Session, now)
		}
		if c.id == "t-a005" {
			os.WriteFile(filepath.Join(dir, ".cockpit-session-id"), []byte("keep-me\n"), 0o600)
		}
		if c.id == "t-a006" {
			os.WriteFile(filepath.Join(dir, ".cockpit-copilot-session-id"), []byte("keep-me\n"), 0o600)
		}
	}
	live := &session{sid: "live-a007", ticket: "t-a007", projectRoot: root}
	s.mu.Lock()
	s.sessions[live.sid] = live
	s.mu.Unlock()
	for _, c := range cases {
		if code, body := postSession(t, base, st, "adopt", `{"ticket":"`+c.id+`"}`); code != http.StatusConflict {
			t.Errorf("adopt with %s (%s): %d %s, want 409", c.why, c.id, code, body)
		}
		if _, err := os.Stat(filepath.Join(root, ".tickets", c.id, ".cockpit-adopted")); !os.IsNotExist(err) {
			t.Errorf("a refused adopt (%s) marked %s adopted", c.why, c.id)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(root, ".tickets", "t-a005", ".cockpit-session-id")); string(b) != "keep-me\n" {
		t.Fatalf("a refused adopt overwrote the session id: %q", b)
	}
	if code, body := getSession(t, base, st, "started-ticket"); code != http.StatusOK || !strings.Contains(body, `"ticket":""`) {
		t.Fatalf("started-ticket offered a ticket adopt refuses: %d %s", code, body)
	}
	s.mu.Lock()
	delete(s.sessions, live.sid)
	s.mu.Unlock()
	if code, body := getSession(t, base, st, "started-ticket"); !strings.Contains(body, `"ticket":"t-a007"`) {
		t.Fatalf("with the live session gone, t-a007 is offered: %d %s", code, body)
	}

	// The ticket this session started: offered (newest first), refused mid-turn, adopted once the turn ends.
	writeTicketStatus(t, root, "t-a008", "in_progress")
	writeStarted(t, home, proj, "t-a008", st.Session, time.Now())
	if code, body := getSession(t, base, st, "started-ticket"); code != http.StatusOK || !strings.Contains(body, `"ticket":"t-a008"`) {
		t.Fatalf("started-ticket: %d %s, want t-a008", code, body)
	}
	setActive(se, time.Now())
	if code, body := postSession(t, base, st, "adopt", `{"ticket":"t-a008"}`); code != http.StatusConflict || !strings.Contains(body, "still working") {
		t.Fatalf("adopt mid-turn: %d %s, want 409 still working", code, body)
	}
	if code, _ := getSession(t, base, st, "adopt"); code != http.StatusMethodNotAllowed {
		t.Fatalf("GET adopt: %d, want 405", code)
	}
	waitFirstOutput(t, se) // a late READY resets the clock (t-bcb8)
	setActive(se, time.Now().Add(-time.Hour))
	if code, body := postSession(t, base, st, "adopt", `{"ticket":"t-a008"}`); code != http.StatusOK || !strings.Contains(body, `"ticket":"t-a008"`) {
		t.Fatalf("adopt: %d %s", code, body)
	}
	td := filepath.Join(root, ".tickets", "t-a008")
	if id, _ := os.ReadFile(filepath.Join(td, ".cockpit-session-id")); strings.TrimSpace(string(id)) == "" || string(id) != string(scratchID) {
		t.Fatalf("conversation id not handed over: %q vs %q", id, scratchID)
	}
	deadline := time.Now().Add(3 * time.Second)
	for !se.isExited() && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if !se.isExited() {
		t.Fatal("the scratch session must end after adopt")
	}
	// Starting the adopted in_progress ticket resumes the conversation and types nothing into the running sprint.
	claudeDir := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", claudeDir)
	os.MkdirAll(filepath.Join(claudeDir, "projects", "p"), 0o755)
	os.WriteFile(filepath.Join(claudeDir, "projects", "p", strings.TrimSpace(string(scratchID))+".jsonl"), []byte("{}\n"), 0o644)
	os.Remove(argvFile)
	startScratchSession(t, base, "t-a008", "")
	argv := waitFile(t, argvFile, 3*time.Second)
	if !strings.Contains(argv, "ARG:--resume\nARG:"+strings.TrimSpace(string(scratchID))+"\n") || strings.Contains(argv, "ARG:sprint ") {
		t.Fatalf("adopted in_progress ticket must resume with no sprint prompt:\n%s", argv)
	}

	// A scratch session whose agent ended on its own offers nothing: there is no conversation left to continue.
	st3 := startScratchSession(t, base, "s-ef56", "")
	s.mu.Lock()
	se3 := s.sessions[st3.Session]
	s.mu.Unlock()
	writeTicketStatus(t, root, "t-a010", "in_progress")
	writeStarted(t, home, proj, "t-a010", st3.Session, time.Now())
	if _, body := getSession(t, base, st3, "started-ticket"); !strings.Contains(body, `"ticket":"t-a010"`) {
		t.Fatalf("live s-ef56 is offered t-a010: %s", body)
	}
	se3.mu.Lock()
	se3.exited = true
	se3.mu.Unlock()
	if code, body := getSession(t, base, st3, "started-ticket"); code == http.StatusOK && strings.Contains(body, "t-a010") {
		t.Fatalf("an exited scratch session still offers its ticket: %d %s", code, body)
	}

	// Only a scratch agent session has the route.
	tk := startScratchSession(t, base, "t-ab12", "")
	if code, _ := getSession(t, base, tk, "started-ticket"); code != http.StatusConflict {
		t.Fatalf("started-ticket on a ticket session: %d, want 409", code)
	}
	st2 := startScratchSession(t, base, "s-cd34", "")
	s.mu.Lock()
	se2 := s.sessions[st2.Session]
	s.mu.Unlock()
	se2.mu.Lock()
	se2.agent = "term"
	se2.mu.Unlock()
	if code, _ := getSession(t, base, st2, "started-ticket"); code != http.StatusConflict {
		t.Fatalf("started-ticket on a terminal: %d, want 409", code)
	}
}

// In a scratch worktree, adopting the ticket its agent started copies the ticket folder into the worktree.
func TestScratchAdoptStartedWorktree(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	initGitRepo(t, root)
	os.WriteFile(filepath.Join(root, ".gitignore"), []byte(".tickets/\n"), 0o644)
	for _, args := range [][]string{{"add", ".gitignore"}, {"commit", "-q", "-m", "ignore"}} {
		exec.Command("git", append([]string{"-C", root}, args...)...).Run()
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resolved, _ := filepath.EvalSymlinks(root)
	t.Cleanup(func() {
		exec.Command("git", "-C", root, "worktree", "prune").Run()
		os.RemoveAll(filepath.Join(filepath.Dir(resolved), filepath.Base(resolved)+"-worktrees"))
	})
	startScratchSession(t, ts.URL, "s-aa01", root)
	wt := startScratchSession(t, ts.URL, "s-bb02", root)
	if !strings.Contains(wt.Cwd, "-worktrees") {
		t.Fatalf("expected a worktree, got %q", wt.Cwd)
	}
	s.mu.Lock()
	se := s.sessions[wt.Session]
	s.mu.Unlock()
	waitFirstOutput(t, se) // a late READY resets the clock (t-bcb8)
	setActive(se, time.Now().Add(-time.Hour))
	writeTicketStatus(t, root, "t-cd34", "in_progress")
	writeStarted(t, home, wt.Cwd, "t-cd34", wt.Session, time.Now()) // sprint start ran in the worktree
	pasted := savePastedImage(t, s, "s-bb02")                       // t-448b: C9, the images must reach the worktree's copy of the ticket too
	if code, body := postSession(t, ts.URL, wt, "adopt", `{"ticket":"t-cd34"}`); code != http.StatusOK {
		t.Fatalf("adopt: %d %s", code, body)
	}
	if _, err := os.Stat(filepath.Join(wt.Cwd, ".tickets", "t-cd34", "visuals", filepath.Base(pasted))); err != nil {
		t.Fatalf("pasted image missing from the worktree's ticket: %v", err)
	}
	if _, err := os.Stat(filepath.Dir(pasted)); !os.IsNotExist(err) {
		t.Fatalf("scratch image folder survived the adopt: %v", err)
	}
	if b, err := os.ReadFile(filepath.Join(wt.Cwd, ".tickets", "t-cd34", "ticket.md")); err != nil || !strings.Contains(string(b), "in_progress") {
		t.Fatalf("the ticket must be copied into the worktree: %v %q", err, b)
	}
}

func TestScratchAdoptKeepsWorktree(t *testing.T) {
	t.Parallel()
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	initGitRepo(t, root)
	os.WriteFile(filepath.Join(root, ".gitignore"), []byte(".tickets/\n"), 0o644)
	for _, args := range [][]string{{"add", ".gitignore"}, {"commit", "-q", "-m", "ignore"}} {
		exec.Command("git", append([]string{"-C", root}, args...)...).Run()
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resolved, _ := filepath.EvalSymlinks(root)
	t.Cleanup(func() {
		exec.Command("git", "-C", root, "worktree", "prune").Run()
		os.RemoveAll(filepath.Join(filepath.Dir(resolved), filepath.Base(resolved)+"-worktrees"))
	})
	startScratchSession(t, ts.URL, "s-aa01", root)
	wtSess := startScratchSession(t, ts.URL, "s-bb02", root)
	if !strings.Contains(wtSess.Cwd, "-worktrees") {
		t.Fatalf("expected a worktree, got %q", wtSess.Cwd)
	}
	writeOpenTicket(t, root, "t-cd34")
	if code, body := postSession(t, ts.URL, wtSess, "adopt", `{"ticket":"t-cd34"}`); code != http.StatusOK {
		t.Fatalf("adopt: %d %s", code, body)
	}
	time.Sleep(800 * time.Millisecond) // the scratch session ends; cleanup runs
	if _, err := os.Stat(filepath.Join(wtSess.Cwd, ".tickets", "t-cd34", "ticket.md")); err != nil {
		t.Fatalf("the ticket must be copied into the worktree: %v", err)
	}
	if exec.Command("git", "-C", root, "rev-parse", "--verify", "--quiet", "refs/heads/scratch/1").Run() != nil {
		t.Fatal("an adopted scratch worktree's branch must be kept")
	}
	cwd, _ := os.ReadFile(filepath.Join(root, ".tickets", "t-cd34", ".cockpit-cwd"))
	if strings.TrimSpace(string(cwd)) != wtSess.Cwd {
		t.Fatalf(".cockpit-cwd = %q, want the worktree %q", cwd, wtSess.Cwd)
	}
	// Starting the adopted (still open) ticket runs it in that worktree, not the main checkout.
	if st := startScratchSession(t, ts.URL, "t-cd34", ""); st.Cwd != wtSess.Cwd {
		t.Fatalf("adopted ticket started in %q, want the scratch worktree %q", st.Cwd, wtSess.Cwd)
	}
}

// ── t-86fe: scratch end guard ─────────────────────────────────────────────────

// endGuardProject is a git project with a committed a.txt and build/ ignored.
func endGuardProject(t *testing.T) (string, string, *server) {
	t.Helper()
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	initGitRepo(t, root)
	os.WriteFile(filepath.Join(root, ".gitignore"), []byte(".tickets/\nbuild/\nHANDOFF.md\n"), 0o644)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("original\n"), 0o644)
	for _, args := range [][]string{{"add", ".gitignore", "a.txt"}, {"commit", "-q", "-m", "base"}} {
		if out, err := exec.Command("git", append([]string{"-C", root}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:8455"})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resolved, _ := filepath.EvalSymlinks(root)
	t.Cleanup(func() {
		exec.Command("git", "-C", root, "worktree", "prune").Run()
		os.RemoveAll(filepath.Join(filepath.Dir(resolved), filepath.Base(resolved)+"-worktrees"))
	})
	return root, ts.URL, s
}

func getChanges(t *testing.T, base string, st scratchStarted) (int, map[string]any) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, base+"/session/"+st.Session+"/changes", nil)
	req.Header.Set("Authorization", "Bearer "+st.Token)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Body.Close()
	var out map[string]any
	json.NewDecoder(r.Body).Decode(&out)
	return r.StatusCode, out
}

func gitRun(t *testing.T, dir string, args ...string) {
	t.Helper()
	if out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput(); err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
}

func sessionGone(s *server, sid string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sessions[sid] == nil
}

func TestScratchEndGuardDiscard(t *testing.T) {
	root, base, s := endGuardProject(t)
	st := startScratchSession(t, base, "s-aa01", root)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	os.WriteFile(filepath.Join(root, "b.txt"), []byte("staged new\n"), 0o644)
	gitRun(t, root, "add", "b.txt")
	os.WriteFile(filepath.Join(root, "c.txt"), []byte("untracked\n"), 0o644)
	os.MkdirAll(filepath.Join(root, "build"), 0o755)
	os.WriteFile(filepath.Join(root, "build", "out.log"), []byte("ignored\n"), 0o644)
	code, ch := getChanges(t, base, st)
	if code != http.StatusOK || ch["total"] != float64(3) || ch["can_discard"] != true || ch["commits"] != float64(0) {
		t.Fatalf("changes: %d %v", code, ch)
	}
	if b, _ := json.Marshal(ch["files"]); strings.Contains(string(b), "build/") {
		t.Fatalf("an ignored file was listed: %s", b)
	}
	if code, body := postSession(t, base, st, "end-scratch", `{"discard":true}`); code != http.StatusOK {
		t.Fatalf("end-scratch: %d %s", code, body)
	}
	if !sessionGone(s, st.Session) {
		t.Fatal("the session must end")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "original\n" {
		t.Fatalf("tracked edit not restored: %q", b)
	}
	for _, f := range []string{"b.txt", "c.txt"} {
		if _, err := os.Stat(filepath.Join(root, f)); !os.IsNotExist(err) {
			t.Fatalf("%s must be removed", f)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "build", "out.log")); err != nil {
		t.Fatal("an ignored file must be kept")
	}
	if _, err := os.Stat(filepath.Join(root, "HANDOFF.md")); !os.IsNotExist(err) {
		t.Fatal("nothing was left, so nothing is noted")
	}
}

func TestScratchEndGuardKeepNotes(t *testing.T) {
	root, base, _ := endGuardProject(t)
	prior := "# Handoff\n\n<!-- canon:handoff:BEGIN -->\n## Current Focus\n\nX\n<!-- canon:handoff:END -->\n\nMy own notes.\n"
	os.WriteFile(filepath.Join(root, "HANDOFF.md"), []byte(prior), 0o644)
	st := startScratchSession(t, base, "s-bb02", root)
	postSession(t, base, st, "title", `{"title":"Why x fails"}`)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	if code, body := postSession(t, base, st, "end-scratch", `{"discard":false}`); code != http.StatusOK {
		t.Fatalf("end-scratch: %d %s", code, body)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "edited\n" {
		t.Fatal("Keep must leave the file as it was")
	}
	st2 := startScratchSession(t, base, "s-cc03", root)
	if code, body := postSession(t, base, st2, "end-scratch", `{}`); code != http.StatusOK {
		t.Fatalf("end-scratch 2: %d %s", code, body)
	}
	b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md"))
	doc := string(b)
	if !strings.HasPrefix(doc, prior) {
		t.Fatalf("existing HANDOFF.md content changed:\n%s", doc)
	}
	rest := doc[len(prior):]
	if strings.Count(doc, "## Scratch") != 1 || !strings.HasPrefix(rest, "\n## Scratch\n\n- ") {
		t.Fatalf("## Scratch section not appended once after the managed block:\n%s", doc)
	}
	first, second := strings.Index(rest, "s-cc03:"), strings.Index(rest, `s-bb02 "Why x fails": 1 file changed in the main checkout — kept on End`)
	if first < 0 || second < 0 || first > second {
		t.Fatalf("notes missing or not newest first:\n%s", rest)
	}
}

func TestScratchEndGuardDirtyStartRefusesDiscard(t *testing.T) {
	root, base, s := endGuardProject(t)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("the user's own edit\n"), 0o644)
	st := startScratchSession(t, base, "s-dd04", root)
	if code, ch := getChanges(t, base, st); code != http.StatusOK || ch["can_discard"] != false || ch["total"] != float64(1) {
		t.Fatalf("changes: %d %v", code, ch)
	}
	if code, _ := postSession(t, base, st, "end-scratch", `{"discard":true}`); code != http.StatusConflict {
		t.Fatalf("discard after a dirty start: %d, want 409", code)
	}
	if sessionGone(s, st.Session) {
		t.Fatal("a refused discard must not end the session")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "the user's own edit\n" {
		t.Fatal("a refused discard touched the user's file")
	}
}

func TestScratchEndGuardTicketRefused(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var st scratchStarted
	json.NewDecoder(resp.Body).Decode(&st)
	resp.Body.Close()
	if code, _ := getChanges(t, base, st); code != http.StatusConflict {
		t.Fatalf("changes on a ticket: %d, want 409", code)
	}
	for _, body := range []string{`{}`, `{"discard":true}`} {
		if code, _ := postSession(t, base, st, "end-scratch", body); code != http.StatusConflict {
			t.Fatalf("end-scratch %s on a ticket: %d, want 409", body, code)
		}
	}
	if sessionGone(s, st.Session) {
		t.Fatal("a refused end-scratch must not end a ticket session")
	}
}

func TestScratchEndGuardWorktree(t *testing.T) {
	root, base, _ := endGuardProject(t)
	startScratchSession(t, base, "s-aa01", root)
	wt := startScratchSession(t, base, "s-bb02", root)
	if !strings.Contains(wt.Cwd, "-worktrees") {
		t.Fatalf("expected a worktree, got %q", wt.Cwd)
	}
	os.WriteFile(filepath.Join(wt.Cwd, "new.txt"), []byte("x\n"), 0o644)
	if code, body := postSession(t, base, wt, "end-scratch", `{"discard":true}`); code != http.StatusOK {
		t.Fatalf("end-scratch: %d %s", code, body)
	}
	if _, err := os.Stat(wt.Cwd); !os.IsNotExist(err) {
		t.Fatal("a worktree left clean by Discard must be removed")
	}
	// A worktree with a commit is kept and noted, with its branch.
	wt2 := startScratchSession(t, base, "s-cc03", root)
	os.WriteFile(filepath.Join(wt2.Cwd, "c.txt"), []byte("x\n"), 0o644)
	gitRun(t, wt2.Cwd, "add", "c.txt")
	gitRun(t, wt2.Cwd, "commit", "-q", "-m", "work")
	if code, body := postSession(t, base, wt2, "end-scratch", `{"discard":true}`); code != http.StatusOK {
		t.Fatalf("end-scratch 2: %d %s", code, body)
	}
	if _, err := os.Stat(wt2.Cwd); err != nil {
		t.Fatal("a worktree with commits must be kept")
	}
	b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md"))
	if !strings.Contains(string(b), "s-cc03: 1 commit in worktree "+filepath.Base(wt2.Cwd)+" (branch scratch/") || !strings.Contains(string(b), "left after Discard") {
		t.Fatalf("worktree commit not noted:\n%s", b)
	}
}

func TestScratchEndGuardDiscardErrorKeeps(t *testing.T) {
	root, base, _ := endGuardProject(t)
	st := startScratchSession(t, base, "s-ee05", root)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	os.WriteFile(filepath.Join(root, ".git", "index.lock"), nil, 0o644) // git restore can't take the index
	t.Cleanup(func() { os.Remove(filepath.Join(root, ".git", "index.lock")) })
	code, body := postSession(t, base, st, "end-scratch", `{"discard":true}`)
	if code != http.StatusOK || !strings.Contains(body, `"error":"git restore`) {
		t.Fatalf("end-scratch: %d %s", code, body)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "edited\n" {
		t.Fatal("a failed discard must keep the file")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "s-ee05: 1 file changed in the main checkout — Discard failed (git restore") {
		t.Fatalf("failed discard not noted:\n%s", b)
	}
}

func TestEndScratchNotesDirty(t *testing.T) {
	root, base, s := endGuardProject(t)
	st := startScratchSession(t, base, "s-ff06", root)
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	os.WriteFile(filepath.Join(root, "u.txt"), []byte("new\n"), 0o644)
	s.endScratch(se, "left by the idle auto-end")
	if !sessionGone(s, st.Session) {
		t.Fatal("the reaper must end a dirty scratch session now")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "edited\n" {
		t.Fatal("the reaper must never discard")
	}
	if _, err := os.Stat(filepath.Join(root, "u.txt")); err != nil {
		t.Fatal("the reaper must never delete untracked files")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "s-ff06: 2 files changed in the main checkout — left by the idle auto-end") {
		t.Fatalf("end not noted:\n%s", b)
	}
	// A git failure keeps the session.
	st2 := startScratchSession(t, base, "s-gg07", root)
	s.mu.Lock()
	se2 := s.sessions[st2.Session]
	s.mu.Unlock()
	se2.mu.Lock()
	se2.cwd = filepath.Join(root, "missing")
	se2.reaping = true
	se2.mu.Unlock()
	s.endScratch(se2, "left by the idle auto-end")
	if sessionGone(s, st2.Session) {
		t.Fatal("a git error must keep the session")
	}
}

// t-86fe: the note never writes through a link in HANDOFF.md's place.
func TestScratchNoteRefusesSymlink(t *testing.T) {
	root, other := t.TempDir(), t.TempDir()
	target := filepath.Join(other, "victim.txt")
	os.WriteFile(target, []byte("keep\n"), 0o644)
	if err := os.Symlink(target, filepath.Join(root, "HANDOFF.md")); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	if err := noteScratchLeftover(root, "- note"); err == nil {
		t.Fatal("a symlinked HANDOFF.md must be refused")
	}
	if b, _ := os.ReadFile(target); string(b) != "keep\n" {
		t.Fatalf("the link target was written: %q", b)
	}
}

// t-86fe: Discard waits until the killed agent is really gone; one that won't die means
// nothing is discarded (files kept and noted).
func TestScratchEndGuardDiscardWaitsForAgent(t *testing.T) {
	root, base, s := endGuardProject(t)
	// An agent that survives its terminal closing (ignores SIGHUP), so only the kill ends it.
	bin := filepath.Join(t.TempDir(), "stubborn-agent.sh")
	os.WriteFile(bin, []byte("#!/bin/sh\ntrap '' HUP\nwhile :; do sleep 0.05; done\n"), 0o755)
	s.cfg.sprintBin = bin
	st := startScratchSession(t, base, "s-hh08", root)
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	// t-67a6: the shipped daemon keeps its real-time defaults; tests shorten them only through cfg.
	if s.cfg.resumeGrace != 6*time.Second || s.cfg.exitDrain != 2*time.Second || s.cfg.scratchReapWait != 5*time.Second {
		t.Fatalf("default timers changed: resumeGrace=%v exitDrain=%v scratchReapWait=%v, want 6s 2s 5s", s.cfg.resumeGrace, s.cfg.exitDrain, s.cfg.scratchReapWait)
	}
	realKill := killProc
	killProc, s.cfg.scratchReapWait = func(*pty.Cmd) {}, 300*time.Millisecond
	t.Cleanup(func() { killProc = realKill; killProcess(se.cmd) })
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	code, body := postSession(t, base, st, "end-scratch", `{"discard":true}`)
	if code != http.StatusOK || !strings.Contains(body, "did not stop") {
		t.Fatalf("end-scratch: %d %s", code, body)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "edited\n" {
		t.Fatal("nothing may be discarded while the agent is still running")
	}
	if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "Discard skipped (the agent did not stop in time), kept") {
		t.Fatalf("skipped discard not noted:\n%s", b)
	}
}

// t-86fe: the changes list stops at 50 entries while the total stays exact.
func TestScratchChangesCap(t *testing.T) {
	root, base, _ := endGuardProject(t)
	st := startScratchSession(t, base, "s-ii09", root)
	for i := 0; i < 53; i++ {
		os.WriteFile(filepath.Join(root, fmt.Sprintf("new-%02d.txt", i)), []byte("x\n"), 0o644)
	}
	code, ch := getChanges(t, base, st)
	files, _ := ch["files"].([]any)
	if code != http.StatusOK || ch["total"] != float64(53) || len(files) != 50 {
		t.Fatalf("changes: %d total=%v files=%d, want total 53 and 50 listed", code, ch["total"], len(files))
	}
}

// ── t-d9e6: interrupted sessions ──────────────────────────────────────────────

func snapIDs(t *testing.T, p string) []string {
	t.Helper()
	var ids []string
	for _, e := range readSnap(p) {
		ids = append(ids, e.ID)
	}
	sort.Strings(ids)
	return ids
}

func TestSessionSnapshotNormalEndsRemove(t *testing.T) {
	root, base, s := endGuardProject(t)
	snap := s.snapshotPath()
	a := startScratchSession(t, base, "s-sn01", root)
	b := startScratchSession(t, base, "s-sn02", root)
	if got := snapIDs(t, snap); strings.Join(got, ",") != "s-sn01,s-sn02" {
		t.Fatalf("snapshot after two starts = %v", got)
	}
	if fi, err := os.Stat(snap); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf("snapshot mode: %v %v", fi, err)
	}
	if b, _ := os.ReadFile(snap); strings.Contains(string(b), a.Token) || strings.Contains(string(b), bootTok) {
		t.Fatal("the snapshot must never hold a token")
	}
	postSession(t, base, a, "kill", "")
	if got := snapIDs(t, snap); strings.Join(got, ",") != "s-sn02" {
		t.Fatalf("a killed session must leave the snapshot: %v", got)
	}
	postSession(t, base, b, "end-scratch", `{}`)
	if _, err := os.Stat(snap); !os.IsNotExist(err) {
		t.Fatal("an ended session must leave the snapshot (file removed when empty)")
	}
}

func TestSessionSnapshotShutdownKeeps(t *testing.T) {
	root, base, s := endGuardProject(t)
	startScratchSession(t, base, "s-sn03", root)
	startScratchSession(t, base, "s-sn04", root)
	s.shutdownAllSessions()
	if got := snapIDs(t, s.snapshotPath()); strings.Join(got, ",") != "s-sn03,s-sn04" {
		t.Fatalf("a daemon shutdown must keep its sessions for resume: %v", got)
	}
	if err := rotateInterrupted(s.cfg.stateDir, time.Now()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(s.snapshotPath()); !os.IsNotExist(err) {
		t.Fatal("start must clear the live snapshot")
	}
	intr := filepath.Join(s.cfg.stateDir, "interrupted.json")
	if got := snapIDs(t, intr); strings.Join(got, ",") != "s-sn03,s-sn04" {
		t.Fatalf("interrupted after rotation = %v", got)
	}
	if fi, _ := os.Stat(intr); fi == nil || fi.Mode().Perm() != 0o600 {
		t.Fatal("interrupted.json must be 0600")
	}
}

func TestRotateInterruptedMergesAndExpires(t *testing.T) {
	dir := t.TempDir()
	now := time.Now()
	writeSnap(filepath.Join(dir, "interrupted.json"), []snapEntry{
		{Sid: "a", ID: "t-aa01", Started: now.Add(-2 * time.Hour)},
		{Sid: "b", ID: "t-old1", Started: now.Add(-8 * 24 * time.Hour)},
	})
	writeSnap(filepath.Join(dir, "sessions.json"), []snapEntry{
		{Sid: "c", ID: "t-aa01", Started: now.Add(-1 * time.Hour), Cwd: "/newer"},
		{Sid: "d", ID: "t-bb02", Started: now.Add(-3 * time.Hour)},
	})
	if err := rotateInterrupted(dir, now); err != nil {
		t.Fatal(err)
	}
	es := readSnap(filepath.Join(dir, "interrupted.json"))
	got := map[string]string{}
	for _, e := range es {
		got[e.ID] = e.Sid
	}
	if len(es) != 2 || got["t-aa01"] != "c" || got["t-bb02"] != "d" {
		t.Fatalf("want newest t-aa01 (c) and t-bb02, no expired t-old1; got %+v", es)
	}
}

func TestSessionSnapshotAgentExitRemoves(t *testing.T) {
	t.Parallel()
	root, base, s := endGuardProject(t)
	bin := filepath.Join(t.TempDir(), "quick-agent.sh")
	os.WriteFile(bin, []byte("#!/bin/sh\nsleep 0.3\nexit 0\n"), 0o755)
	s.cfg.sprintBin = bin
	startScratchSession(t, base, "s-sn05", root)
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if _, err := os.Stat(s.snapshotPath()); os.IsNotExist(err) {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("an agent that exits on its own leaves nothing to resume: %v", snapIDs(t, s.snapshotPath()))
}

// t-d9e6: a forced /shutdown (the stale-daemon replace) keeps its sessions for resume too.
func TestShutdownForceKeepsSnapshot(t *testing.T) {
	// t-bcb8: wait for the stub before restoring. The handler starts it only after the reply is flushed, so a test that
	// returned on the reply put the real os.Exit back first and the handler then called it (panic: os.Exit during test).
	oldExit := shutdownExit
	called := make(chan struct{}, 1)
	shutdownExit = func() { called <- struct{}{} }
	defer func() { shutdownExit = oldExit }()
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	startSession(t, base, "t-ab12", bootTok).Body.Close()
	waitLiveSessions(t, s, 1)
	req, _ := http.NewRequest(http.MethodPost, base+"/shutdown?force=1", nil)
	req.Header.Set("Authorization", "Bearer "+bootTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("forced /shutdown = %d", resp.StatusCode)
	}
	if got := snapIDs(t, s.snapshotPath()); strings.Join(got, ",") != "t-ab12" {
		t.Fatalf("a forced shutdown must keep its session for resume: %v", got)
	}
	select {
	case <-called:
	case <-time.After(2 * time.Second):
		t.Fatal("shutdownExit not called after a forced shutdown")
	}
}

// waitSnapshotGone fails unless id leaves the live-session snapshot shortly after its
// session ends (killSession drops the session, then the snapshot entry).
func waitSnapshotGone(t *testing.T, s *server, id string) {
	t.Helper()
	for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if !slices.Contains(snapIDs(t, s.snapshotPath()), id) {
			return
		}
	}
	t.Fatalf("%s is still in the session snapshot after ending on purpose: %v", id, snapIDs(t, s.snapshotPath()))
}

// writeRegistry writes a board-style projects.json (t-5a4b) listing the given paths.
func writeRegistry(t *testing.T, file string, paths ...string) {
	t.Helper()
	type entry struct {
		ID   string `json:"id"`
		Path string `json:"path"`
		Name string `json:"name"`
	}
	var es []entry
	for i, p := range paths {
		es = append(es, entry{ID: fmt.Sprintf("id%d", i), Path: p, Name: filepath.Base(p)})
	}
	b, _ := json.Marshal(es)
	if err := os.WriteFile(file, b, 0o600); err != nil {
		t.Fatal(err)
	}
}

// t-5a4b: a non-git folder is trusted ONLY when it is exactly a registered project root. Every other
// shape — the hostile ones especially — must fail closed, and the registry is re-read on each call.
func TestNonGitTrustRule(t *testing.T) {
	base := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	root := filepath.Join(base, "pm-project")
	other := filepath.Join(base, "other")
	for _, d := range []string{filepath.Join(root, "docs"), other} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	realRoot, _ := filepath.EvalSymlinks(root)
	s := newServer(config{projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg})
	want := func(name, cwd string, ok bool) {
		t.Helper()
		got, gotOK := s.resolveProjectForCwd(cwd)
		if gotOK != ok || (ok && !common.SamePath(got, realRoot)) {
			t.Fatalf("%s: resolveProjectForCwd(%q) = (%q,%v), want ok=%v", name, cwd, got, gotOK, ok)
		}
	}

	// Nothing registered (no registry file at all) -> refused.
	want("no registry", root, false)
	writeRegistry(t, reg, root)
	want("registered root", root, true)
	want("root via a dot-dot detour", filepath.Join(root, "docs", ".."), true)
	want("registered SUBFOLDER", filepath.Join(root, "docs"), false)
	want("unregistered sibling", other, false)
	want("escape via dot-dot", filepath.Join(root, "..", "other"), false)
	want("relative path", "pm-project", false)
	want("empty-ish relative", ".", false)

	// A symlink leading OUT of the registered root is not the root.
	if err := os.Symlink(other, filepath.Join(root, "escape")); err == nil {
		want("symlink out of the root", filepath.Join(root, "escape"), false)
	}
	// A symlink leading INTO the root resolves to the registered root itself — that IS the project.
	link := filepath.Join(base, "alias")
	if err := os.Symlink(root, link); err == nil {
		want("symlink to the root", link, true)
	}

	// Registry hygiene: relative / missing / non-string paths are skipped, garbage trusts nothing.
	writeRegistry(t, reg, "relative/dir", filepath.Join(base, "missing"), other)
	want("root not in registry", root, false)
	os.WriteFile(reg, []byte("not json"), 0o600)
	want("garbage registry", root, false)
	os.WriteFile(reg, []byte(`[{"path":123},{"path":null},{}]`), 0o600)
	want("wrong-typed entries", root, false)
	os.WriteFile(reg, []byte(strings.Repeat(" ", (1<<20)+1)), 0o600)
	want("oversized registry", root, false)
	os.Remove(reg)
	if err := os.Mkdir(reg, 0o755); err == nil {
		want("registry is a directory", root, false)
	}
	os.Remove(reg)

	// Deregistered mid-flight: registered, accepted; entry removed, refused on the very next call.
	writeRegistry(t, reg, root)
	want("registered again", root, true)
	writeRegistry(t, reg, other)
	want("deregistered", root, false)
}

// t-5a4b end to end through /session/start: a registered non-git root with the ticket starts; the same
// folder unregistered, or a registered one without the ticket, is refused.
func TestStartNonGitRegisteredRoot(t *testing.T) {
	bin, _ := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	writeTicketStatus(t, root, "t-ab12", "open")
	reg := filepath.Join(t.TempDir(), "projects.json")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	status := func(ticket, cwd string) int {
		resp := startSessionCwd(t, ts.URL, ticket, cwd, bootTok)
		defer resp.Body.Close()
		return resp.StatusCode
	}
	if got := status("t-ab12", root); got != http.StatusBadRequest {
		t.Fatalf("unregistered non-git start = %d, want 400", got)
	}
	writeRegistry(t, reg, root)
	if got := status("t-zz99", root); got != http.StatusBadRequest {
		t.Fatalf("registered root but no such ticket = %d, want 400", got)
	}
	if got := status("t-ab12", root); got != http.StatusOK {
		t.Fatalf("registered non-git start = %d, want 200", got)
	}
	killAllSessions(s)
	writeRegistry(t, reg) // deregistered
	if got := status("t-ab12", root); got != http.StatusBadRequest {
		t.Fatalf("deregistered start = %d, want 400", got)
	}
}

// ── t-5a4b: change tracking wired into sessions in a folder without git ──────────────────────

// writingAgent is a stub agent: it writes a file into its working directory, then either exits
// (exitAfter) or stays alive like a live session.
func writingAgent(t *testing.T, exitAfter bool) string {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "agent.sh")
	tail := "exec cat\n"
	if exitAfter {
		tail = "exit 0\n"
	}
	// The agent makes BOTH changes itself, so a natural exit records them deterministically.
	script := "#!/bin/sh\nprintf 'the agent wrote this\\n' > \"$PWD/agent-out.md\"\nprintf 'a line the agent added\\n' >> \"$PWD/notes.md\"\n" + tail
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin
}

func startSessionFull(t *testing.T, base, ticket, cwd, agent string) (sid, tok string, status int) {
	t.Helper()
	body, _ := json.Marshal(map[string]string{"ticket": ticket, "cwd": cwd, "agent": agent})
	req, _ := http.NewRequest(http.MethodPost, base+"/session/start", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+bootTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct{ Session, Token string }
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return out.Session, out.Token, resp.StatusCode
}

func waitForFile(t *testing.T, p string) []byte {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if b, err := os.ReadFile(p); err == nil && len(b) > 0 {
			return b
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("%s never appeared", p)
	return nil
}

func killSessionHTTP(t *testing.T, base, sid, tok string) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+sid+"/kill", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
}

func TestNonGitSessionTracksChangesForEveryAgentKind(t *testing.T) {
	for _, kind := range []string{"claude", "copilot", "pi"} {
		for _, exit := range []bool{false, true} {
			name := kind + "/kill"
			if exit {
				name = kind + "/natural-exit"
			}
			t.Run(name, func(t *testing.T) {
				bin := writingAgent(t, exit)
				t.Setenv("COCKPIT_COPILOT_BIN", bin)
				t.Setenv("COCKPIT_PI_BIN", bin)
				t.Setenv("COPILOT_HOME", t.TempDir())
				root := t.TempDir()
				seedTicketDir(t, root, "t-ab12")
				writeF(t, root, "notes.md", "v1\n")
				writeF(t, root, ".env", "KEY=secret-value\n")
				reg := filepath.Join(t.TempDir(), "projects.json")
				writeRegistry(t, reg, root)
				home := t.TempDir()
				s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: home, exitDrain: 100 * time.Millisecond})
				ts := httptest.NewServer(s.handler())
				t.Cleanup(ts.Close)
				t.Cleanup(func() { killAllSessions(s) })
				realRoot, _ := filepath.EvalSymlinks(root) // the daemon keys the store by the resolved root
				store := s.changesStoreDir(realRoot, "t-ab12")

				sid, tok, status := startSessionFull(t, ts.URL, "t-ab12", root, kind)
				if status != http.StatusOK {
					t.Fatalf("start (%s) = %d, want 200", kind, status)
				}
				if _, err := os.Stat(filepath.Join(store, "baseline.json")); err != nil {
					t.Fatalf("no baseline after Start: %v", err)
				}
				waitForFile(t, filepath.Join(root, "agent-out.md"))
				if !exit {
					killSessionHTTP(t, ts.URL, sid, tok)
				}
				var res changesResult
				if err := json.Unmarshal(waitForFile(t, filepath.Join(store, "changes.json")), &res); err != nil {
					t.Fatal(err)
				}
				got := byPath(&res)
				if got["agent-out.md"].Status != "added" || got["notes.md"].Status != "modified" {
					t.Fatalf("changes = %+v, want agent-out.md added and notes.md modified", res.Files)
				}
				if _, touched := got[".env"]; touched {
					t.Fatal(".env did not change but is listed")
				}
				// The close gates have no git: they read the same list from the ticket folder.
				var inTicket changesResult
				if err := json.Unmarshal(waitForFile(t, filepath.Join(root, ".tickets", "t-ab12", "changes.json")), &inTicket); err != nil {
					t.Fatal(err)
				}
				if g := byPath(&inTicket); g["agent-out.md"].Status != "added" || g["notes.md"].Status != "modified" {
					t.Fatalf(".tickets/t-ab12/changes.json = %+v, want the same changes", inTicket.Files)
				}
				// The same answer over HTTP, for the board.
				resp, err := http.Get(ts.URL + "/changes?id=t-ab12&root=" + root)
				if err != nil {
					t.Fatal(err)
				}
				defer resp.Body.Close()
				var live changesResult
				json.NewDecoder(resp.Body).Decode(&live)
				if resp.StatusCode != http.StatusOK || !live.Tracked || byPath(&live)["agent-out.md"].Status != "added" {
					t.Fatalf("GET /changes = %d %+v", resp.StatusCode, live)
				}
			})
		}
	}
}

// The changes endpoint applies the same trust rule as /session/start, and a git project isn't tracked.
func TestChangesEndpointRefusesUntrustedRoots(t *testing.T) {
	root := t.TempDir()
	other := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	get := func(q string) int {
		resp, err := http.Get(ts.URL + "/changes?" + q)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	for name, q := range map[string]string{
		"unregistered folder": "id=t-ab12&root=" + other,
		"subfolder":           "id=t-ab12&root=" + filepath.Join(root, "sub"),
		"no root":             "id=t-ab12",
		"relative root":       "id=t-ab12&root=pm-project",
		"bad id":              "id=../../etc&root=" + root,
		"no id":               "root=" + root,
	} {
		if got := get(q); got != http.StatusBadRequest {
			t.Errorf("%s: GET /changes = %d, want 400", name, got)
		}
	}
	if got := get("id=t-ab12&root=" + root); got != http.StatusOK {
		t.Errorf("registered root: GET /changes = %d, want 200", got)
	}
	gitRoot := t.TempDir()
	initGitRepo(t, gitRoot)
	resp, _ := http.Get(ts.URL + "/changes?id=t-ab12&root=" + gitRoot)
	var body struct{ Git bool }
	json.NewDecoder(resp.Body).Decode(&body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !body.Git {
		t.Errorf("git project: GET /changes = %d git=%v, want 200 git=true (not tracked by snapshot)", resp.StatusCode, body.Git)
	}
}

// A problem with the change store must never stop an agent from starting.
func TestNonGitStartFailsOpenWhenTheStoreIsUnusable(t *testing.T) {
	bin := writingAgent(t, false)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	blocker := filepath.Join(t.TempDir(), "not-a-dir")
	os.WriteFile(blocker, []byte("x"), 0o644) // changesHome lives "under" a regular file: MkdirAll fails
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: filepath.Join(blocker, "sub")})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	if _, _, status := startSessionFull(t, ts.URL, "t-ab12", root, "claude"); status != http.StatusOK {
		t.Fatalf("start with an unusable store = %d, want 200 (fail open)", status)
	}
}

// t-5a4b: a second (third...) scratch session in a folder without git shares the folder instead of
// failing to make a worktree, and /sessions says the sessions are sharing.
func TestNonGitConcurrentScratchSessionsShareTheFolder(t *testing.T) {
	bin := writingAgent(t, false)
	root := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	for _, id := range []string{"s-aaaa", "s-bbbb", "s-cccc"} {
		if _, _, status := startSessionFull(t, ts.URL, id, root, "claude"); status != http.StatusOK {
			t.Fatalf("scratch %s in a folder without git = %d, want 200 (shared folder, no worktree)", id, status)
		}
	}
	realRoot, _ := filepath.EvalSymlinks(root)
	rows := listSessions(t, ts.URL)
	if len(rows) != 3 {
		t.Fatalf("rows = %+v, want 3", rows)
	}
	resp, _ := http.Get(ts.URL + "/sessions")
	var full []struct {
		Cwd    string `json:"cwd"`
		Shared bool   `json:"shared"`
	}
	json.NewDecoder(resp.Body).Decode(&full)
	resp.Body.Close()
	for _, r := range full {
		if !common.SamePath(r.Cwd, realRoot) || !r.Shared {
			t.Fatalf("row %+v: want every session in %s flagged shared", r, realRoot)
		}
	}
}

// A lone session is not "shared", and a git project's sessions never are (worktrees keep them apart).
func TestSharedFlagOnlyForSessionsSharingAFolderWithoutGit(t *testing.T) {
	bin := writingAgent(t, false)
	root := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	startSessionFull(t, ts.URL, "s-aaaa", root, "claude")
	resp, _ := http.Get(ts.URL + "/sessions")
	var one []struct{ Shared bool }
	json.NewDecoder(resp.Body).Decode(&one)
	resp.Body.Close()
	if len(one) != 1 || one[0].Shared {
		t.Fatalf("a lone session = %+v, want shared=false", one)
	}
}

// Reap now judges a folder without git by the snapshot: it ends the session, and what the
// agent changed is noted (not thrown away).
func TestReapNowScratchWithoutGit(t *testing.T) {
	t.Parallel()
	bin := writingAgent(t, false)
	root := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir(), saveFallback: 30 * time.Second})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	sid, _, status := startSessionFull(t, ts.URL, "s-ab12", root, "claude")
	if status != http.StatusOK {
		t.Fatalf("start = %d", status)
	}
	waitForFile(t, filepath.Join(root, "agent-out.md"))
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	se.mu.Lock()
	se.lastActivity = time.Now().Add(-time.Minute) // this agent writes a file but prints nothing, so no makeIdle wait
	se.mu.Unlock()
	if code, body := endSessionReq(t, ts.URL, bootTok, endBody(s, sid, "reap")); code != http.StatusAccepted {
		t.Fatalf("reap: want 202, got %d %s", code, body)
	}
	deadline := time.Now().Add(4 * time.Second)
	for time.Now().Before(deadline) && !se.isExited() {
		time.Sleep(100 * time.Millisecond)
	}
	time.Sleep(300 * time.Millisecond)
	if !se.isExited() {
		t.Fatal("Reap now must end the scratch session in a folder without git (judged by the snapshot, not git status)")
	}
	if b, err := os.ReadFile(filepath.Join(root, "agent-out.md")); err != nil || string(b) == "" {
		t.Fatalf("Reap now must keep what the agent wrote: %v", err)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "s-ab12") {
		t.Fatalf("Reap now end with changes not noted:\n%s", b)
	}
}

func postJSON(t *testing.T, url, tok string, body any) (int, map[string]any) {
	t.Helper()
	b, _ := json.Marshal(body)
	req, _ := http.NewRequest(http.MethodPost, url, bytes.NewReader(b))
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out map[string]any
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return resp.StatusCode, out
}

func nonGitRestoreServer(t *testing.T) (*server, *httptest.Server, string) {
	t.Helper()
	root := t.TempDir()
	reg := filepath.Join(t.TempDir(), "projects.json")
	writeRegistry(t, reg, root)
	s := newServer(config{token: bootTok, sprintBin: writingAgent(t, false), projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	return s, ts, root
}

// End dialog "Restore original": the scratch session ends and the folder goes back to how it was.
func TestEndScratchRestoreOriginalWithoutGit(t *testing.T) {
	_, ts, root := nonGitRestoreServer(t)
	if err := os.WriteFile(filepath.Join(root, "notes.md"), []byte("first\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	sid, tok, status := startSessionFull(t, ts.URL, "s-ab12", root, "claude")
	if status != http.StatusOK {
		t.Fatalf("start = %d", status)
	}
	waitForFile(t, filepath.Join(root, "agent-out.md"))
	code, out := postJSON(t, ts.URL+"/session/"+sid+"/end-scratch", tok, map[string]bool{"restore": true})
	if code != http.StatusOK || out["restored"] != float64(1) {
		t.Fatalf("end-scratch restore = %d %v, want 200 with restored=1 (notes.md)", code, out)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "notes.md")); string(b) != "first\n" {
		t.Fatalf("notes.md = %q, want the original", b)
	}
	if _, err := os.Stat(filepath.Join(root, "agent-out.md")); err != nil {
		t.Fatalf("a file the agent added must stay (restore never deletes): %v", err)
	}
	// A folder without git has no "checkout": the note speaks of the folder (live on a Windows VM: it said "main checkout").
	if b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); !strings.Contains(string(b), "s-ab12: 1 file changed in your folder — left after Restore original") || strings.Contains(string(b), "checkout") {
		t.Fatalf("HANDOFF.md note = %q, want it to say \"in your folder\" and never \"checkout\"", b)
	}
}

func TestEndScratchRestoreRefusedInAGitProject(t *testing.T) {
	root := t.TempDir()
	initGitRepo(t, root)
	s := newServer(config{token: bootTok, sprintBin: writingAgent(t, false), projectRoot: root, stateDir: t.TempDir(), changesHome: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	sid, tok, status := startSessionFull(t, ts.URL, "s-ab12", root, "claude")
	if status != http.StatusOK {
		t.Fatalf("start = %d", status)
	}
	if code, _ := postJSON(t, ts.URL+"/session/"+sid+"/end-scratch", tok, map[string]bool{"restore": true}); code != http.StatusConflict {
		t.Fatalf("restore in a git project = %d, want 409", code)
	}
}

func TestChangesRestoreEndpoint(t *testing.T) {
	_, ts, root := nonGitRestoreServer(t)
	if err := os.WriteFile(filepath.Join(root, "notes.md"), []byte("first\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	sid, tok, _ := startSessionFull(t, ts.URL, "s-ab12", root, "claude")
	waitForFile(t, filepath.Join(root, "agent-out.md"))
	if code, _ := postJSON(t, ts.URL+"/changes/restore", bootTok, map[string]string{"root": root, "id": "s-ab12"}); code != http.StatusConflict {
		t.Fatalf("restore while an agent works = %d, want 409", code)
	}
	if b, _ := os.ReadFile(filepath.Join(root, "notes.md")); string(b) == "first\n" {
		t.Fatal("a refused restore must not touch files")
	}
	killSessionHTTP(t, ts.URL, sid, tok)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if code, out := postJSON(t, ts.URL+"/changes/restore", bootTok, map[string]string{"root": root, "id": "s-ab12"}); code == http.StatusOK {
			if out["restored"] != float64(1) || out["remaining"] != float64(1) {
				t.Fatalf("restore = %v, want restored 1 and 1 remaining (the added file)", out)
			}
			if b, _ := os.ReadFile(filepath.Join(root, "notes.md")); string(b) != "first\n" {
				t.Fatalf("notes.md = %q", b)
			}
			// Roots that are not registered folders are refused, and a request without a token too.
			if code, _ := postJSON(t, ts.URL+"/changes/restore", bootTok, map[string]string{"root": t.TempDir(), "id": "s-ab12"}); code != http.StatusBadRequest {
				t.Fatalf("unregistered root = %d, want 400", code)
			}
			if code, _ := postJSON(t, ts.URL+"/changes/restore", "wrong", map[string]string{"root": root, "id": "s-ab12"}); code == http.StatusOK {
				t.Fatal("restore without the daemon token must be refused")
			}
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("restore never succeeded after the session ended")
}

// t-5a4b: a folder without git is trusted only through its OWN real .tickets/<id> — a link, or a
// parent folder's .tickets, does not count.
func TestStartNonGitRefusesLinkedOrInheritedTicketDirs(t *testing.T) {
	bin := writingAgent(t, false)
	for name, setup := range map[string]func(root string){
		"symlinked ticket dir": func(root string) {
			elsewhere := t.TempDir()
			os.MkdirAll(filepath.Join(root, ".tickets"), 0o755)
			os.Symlink(elsewhere, filepath.Join(root, ".tickets", "t-ab12"))
		},
		"symlinked .tickets dir": func(root string) {
			elsewhere := t.TempDir()
			os.MkdirAll(filepath.Join(elsewhere, "t-ab12"), 0o755)
			os.Symlink(elsewhere, filepath.Join(root, ".tickets"))
		},
		"ticket only in a parent folder": func(root string) {
			os.MkdirAll(filepath.Join(filepath.Dir(root), ".tickets", "t-ab12"), 0o755)
		},
		"no .tickets at all": func(root string) {},
	} {
		t.Run(name, func(t *testing.T) {
			parent := t.TempDir()
			root := filepath.Join(parent, "proj")
			os.MkdirAll(root, 0o755)
			setup(root)
			reg := filepath.Join(t.TempDir(), "projects.json")
			writeRegistry(t, reg, root)
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: t.TempDir(), stateDir: t.TempDir(), registryFile: reg, changesHome: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			if _, _, status := startSessionFull(t, ts.URL, "t-ab12", root, "claude"); status != http.StatusBadRequest {
				t.Fatalf("start = %d, want 400", status)
			}
		})
	}
}

// A git failure inside a real repository is not "no git": it must not turn the folder into a shared,
// snapshot-tracked one.
func TestNoGitIsFalseInsideARepoEvenWhenGitFails(t *testing.T) {
	root := t.TempDir()
	os.Mkdir(filepath.Join(root, ".git"), 0o755) // present but unusable: git errors on it
	s := newServer(config{projectRoot: root, stateDir: t.TempDir()})
	if _, err := s.listWorktreesIn(root); err == nil {
		t.Skip("git accepted the empty .git directory")
	}
	if s.noGit(root) || s.noGit(filepath.Join(root, "sub")) {
		t.Fatal("a folder with a .git must not read as non-git when git errors")
	}
	if !s.noGit(t.TempDir()) {
		t.Fatal("a folder with no .git anywhere above it must read as non-git")
	}
}

// t-f1b6: a ticket whose sprint runs in a worktree keeps `open` in main's copy (the sprint writes the worktree's copy,
// and the board never writes main's for a bound ticket). The daemon must read the status where the sprint runs, or a
// worktree sprint is never resumed and never sent `sprint continue`.
func boundTicketFixture(t *testing.T, mainStatus, wtStatus string) (root, wt string) {
	t.Helper()
	root = t.TempDir()
	wt = gitWorktreeFixture(t, root)
	writeTicketStatus(t, root, "t-ab12", mainStatus)
	writeTicketStatus(t, wt, "t-ab12", wtStatus)
	writeLockFile(t, root, "t-ab12", wt)
	return root, wt
}

func writeLockFile(t *testing.T, root, ticket, cwd string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(root, ".tickets", ticket, ".cockpit-cwd"), []byte(cwd+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestTicketStatusFollowsTheBoundWorktree(t *testing.T) {
	root, _ := boundTicketFixture(t, "open", "in_progress")
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	if got := s.ticketStatusIn(root, "t-ab12"); got != "in_progress" {
		t.Fatalf("a worktree-bound ticket must report the worktree's status: got %q, want in_progress", got)
	}
	// No lock: main's own copy, as before.
	if err := os.Remove(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")); err != nil {
		t.Fatal(err)
	}
	if got := s.ticketStatusIn(root, "t-ab12"); got != "open" {
		t.Fatalf("an unlocked ticket must report main's status: got %q, want open", got)
	}
}

// The lock lives in agent-writable .tickets/, so a lock that does not name a registered worktree, or that leads through a
// link, must never make the daemon read a file outside a worktree.
func TestTicketStatusIgnoresALockThatIsNotARegisteredWorktree(t *testing.T) {
	outside := func(t *testing.T) string { // an in_progress ticket.md in a folder git does not know
		d := filepath.Join(t.TempDir(), "decoy")
		writeTicketStatus(t, d, "t-ab12", "in_progress")
		return d
	}
	cases := []struct {
		name string
		lock func(t *testing.T, root, wt string) string
	}{
		{"unregistered folder", func(t *testing.T, root, wt string) string { return outside(t) }},
		{"the main checkout", func(t *testing.T, root, wt string) string { return root }},
		{"a relative path", func(t *testing.T, root, wt string) string { return "../" + filepath.Base(wt) }},
		{"a relative symlink that resolves to the worktree", func(t *testing.T, root, wt string) string {
			// EvalSymlinks turns this into the absolute worktree path, so only the IsAbs check refuses it.
			d := t.TempDir()
			if err := os.Symlink(wt, filepath.Join(d, "lnk")); err != nil {
				t.Skipf("symlinks unavailable: %v", err)
			}
			old, _ := os.Getwd()
			if err := os.Chdir(d); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.Chdir(old) })
			return "lnk"
		}},
		{"a folder that is gone", func(t *testing.T, root, wt string) string { return filepath.Join(t.TempDir(), "nope") }},
		{"junk after the path", func(t *testing.T, root, wt string) string { return wt + "/../other" }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			root, wt := boundTicketFixture(t, "open", "in_progress")
			writeLockFile(t, root, "t-ab12", c.lock(t, root, wt))
			s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
			if got := s.ticketStatusIn(root, "t-ab12"); got != "open" {
				t.Fatalf("a lock naming %s must be ignored (main says open), got %q", c.name, got)
			}
		})
	}
}

func TestTicketStatusIgnoresALinkInsideTheWorktree(t *testing.T) {
	for _, link := range []string{"ticket.md", "ticket dir", ".tickets"} {
		t.Run(link, func(t *testing.T) {
			root, wt := boundTicketFixture(t, "open", "open")
			victim := filepath.Join(t.TempDir(), "victim")
			writeTicketStatus(t, victim, "t-ab12", "in_progress")
			var err error
			switch link {
			case "ticket.md":
				p := filepath.Join(wt, ".tickets", "t-ab12", "ticket.md")
				os.Remove(p)
				err = os.Symlink(filepath.Join(victim, ".tickets", "t-ab12", "ticket.md"), p)
			case "ticket dir":
				p := filepath.Join(wt, ".tickets", "t-ab12")
				os.RemoveAll(p)
				err = os.Symlink(filepath.Join(victim, ".tickets", "t-ab12"), p)
			case ".tickets":
				p := filepath.Join(wt, ".tickets")
				os.RemoveAll(p)
				err = os.Symlink(filepath.Join(victim, ".tickets"), p)
			}
			if err != nil {
				t.Skipf("symlinks unavailable: %v", err)
			}
			s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
			if got := s.ticketStatusIn(root, "t-ab12"); got != "open" {
				t.Fatalf("a linked %s in the worktree must not be read through: got %q, want main's open", link, got)
			}
		})
	}
}

// The spawn decisions follow: no conversation to resume -> `sprint continue`; a conversation on disk -> --resume.
func TestSpawnOfAWorktreeBoundTicketContinuesOrResumes(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root, wt := boundTicketFixture(t, "open", "in_progress")
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	var first struct{ Session, Token string }
	if err := json.NewDecoder(resp.Body).Decode(&first); err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	argv := waitFile(t, argvFile, 3*time.Second)
	sid := assertFreshSpawnArgv(t, argv, "sprint continue t-ab12") // in_progress in the worktree, no conversation: continue

	killReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/session/"+first.Session+"/kill", nil)
	killReq.Header.Set("Authorization", "Bearer "+first.Token)
	if kr, err := http.DefaultClient.Do(killReq); err != nil {
		t.Fatal(err)
	} else {
		kr.Body.Close()
	}
	// Now the conversation exists on disk: the next start resumes it, whatever main's copy says.
	writeClaudeConversation(t, os.Getenv("CLAUDE_CONFIG_DIR"), sid)
	if err := os.Truncate(argvFile, 0); err != nil {
		t.Fatal(err)
	}
	resp2 := startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp2.StatusCode != http.StatusOK {
		t.Fatalf("second start: %d", resp2.StatusCode)
	}
	resp2.Body.Close()
	argv2 := waitFile(t, argvFile, 3*time.Second)
	if want := "ARGC:2\nARG:--resume\nARG:" + sid + "\n"; argv2 != want {
		t.Fatalf("a worktree-bound in_progress ticket with a conversation must resume: argv = %q, want %q", argv2, want)
	}
}

// t-f1b6, criterion 3 for the other agents: copilot continues, pi resumes with -c, both for a worktree-bound ticket.
func TestSpawnOfAWorktreeBoundTicketForCopilotAndPi(t *testing.T) {
	for _, agent := range []string{"copilot", "pi"} {
		t.Run(agent, func(t *testing.T) {
			bin, argvFile, _ := fakeSprint(t)
			root, _ := boundTicketFixture(t, "open", "in_progress")
			t.Setenv("COPILOT_HOME", t.TempDir())
			t.Setenv("COCKPIT_COPILOT_BIN", bin)
			t.Setenv("COCKPIT_PI_BIN", bin)
			s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			if _, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", agent, bootTok); status != http.StatusOK {
				t.Fatalf("start: %d", status)
			}
			argv := waitFile(t, argvFile, 3*time.Second)
			switch agent {
			case "copilot":
				if !strings.Contains(argv, "ARG:--interactive\nARG:sprint continue t-ab12\n") {
					t.Fatalf("copilot on a worktree-bound in_progress ticket must continue: argv %q", argv)
				}
			case "pi":
				if argv != "ARGC:1\nARG:-c\n" {
					t.Fatalf("pi on a worktree-bound in_progress ticket must resume with -c: argv %q", argv)
				}
			}
		})
	}
}

// t-f1b6, criterion 4: a start that sends no cwd lands in the worktree the lock names, although main's copy says open.
func TestStartWithoutACwdHonoursTheWorktreeLockOfABoundTicket(t *testing.T) {
	bin, cwdFile := fakeSprintCwd(t)
	root, wt := boundTicketFixture(t, "open", "in_progress")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok) // sends no cwd at all
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("start: %d", resp.StatusCode)
	}
	resp.Body.Close()
	if got := strings.TrimSpace(waitFile(t, cwdFile, 3*time.Second)); got != wt {
		t.Fatalf("a start with no cwd must run in the locked worktree %q, got %q", wt, got)
	}
}

// t-f1b6: copilot on a worktree-bound in_progress ticket whose session exists on disk resumes it (--resume=<sid>),
// whatever main's copy says; the evaluator found nothing pinned this, so a copilot resolver reading main's `open`
// would mint a new session on every start and never resume.
func TestCopilotResumesAWorktreeBoundTicketWithASession(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	root, _ := boundTicketFixture(t, "open", "in_progress")
	home := t.TempDir()
	t.Setenv("COPILOT_HOME", home)
	t.Setenv("COCKPIT_COPILOT_BIN", bin)
	sid := "11111111-2222-4333-8444-555555555555"
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-copilot-session-id"), []byte(sid+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	writeCopilotSessionState(t, home, sid)
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir(), resumeGrace: 50 * time.Millisecond}) // the grace window isn't under test
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	if _, _, status := startSessionWithAgentBody(t, ts.URL, "t-ab12", "copilot", bootTok); status != http.StatusOK {
		t.Fatalf("start: %d", status)
	}
	argv := waitFile(t, argvFile, 3*time.Second)
	if !strings.Contains(argv, "ARG:--resume="+sid+"\n") {
		t.Fatalf("copilot on a worktree-bound in_progress ticket with a session on disk must resume it: argv %q", argv)
	}
}

// t-0859: release builds no longer stamp VERSION, so the daemon reads the install's own. It must find it from both
// install layouts, and must never read a VERSION outside a canon root or one with bad content.
func TestInstallVersion(t *testing.T) {
	root := t.TempDir()
	mk := func(rel, body string) {
		t.Helper()
		p := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	mk("canon/tools/skills.sh", "")
	mk("canon/tools/canon-go-bin/canon-go", "")
	mk("canon/VERSION", "0.9.9\n")
	if got := installVersion(filepath.Join(root, "canon", "tools", "canon-go-bin")); got != "0.9.9" {
		t.Errorf("macOS/Linux layout (<root>/tools/canon-go-bin/<bin>): got %q, want 0.9.9", got)
	}
	if got := installVersion(filepath.Join(root, "canon", "tools")); got != "0.9.9" {
		t.Errorf("Windows layout (<root>/tools/<bin>.exe): got %q, want 0.9.9", got)
	}
	// A decoy: a VERSION in a folder that is not a canon root (no tools/skills.sh), as in a home folder.
	mk("home/VERSION", "7.7.7\n")
	mk("home/tools/canon-go-bin/canon-go", "")
	if got := installVersion(filepath.Join(root, "home", "tools", "canon-go-bin")); got != "" {
		t.Errorf("a VERSION outside a canon root must be ignored: got %q", got)
	}
	// A canon root whose VERSION is malformed, and one with no VERSION at all.
	mk("bad/tools/skills.sh", "")
	mk("bad/VERSION", "0.9.9-dirty; rm -rf /\n")
	if got := installVersion(filepath.Join(root, "bad", "tools")); got != "" {
		t.Errorf("a malformed VERSION must be ignored: got %q", got)
	}
	mk("none/tools/skills.sh", "")
	if got := installVersion(filepath.Join(root, "none", "tools")); got != "" {
		t.Errorf("no VERSION file: got %q, want empty", got)
	}
}

// t-0859: a daemon reads its install's VERSION once, at startup. After `canon update` rewrites VERSION, a daemon still
// running must keep reporting the version it started with (only a restart picks up the new one).
func TestStartupVersionIsReadOnce(t *testing.T) {
	root := t.TempDir()
	for rel, body := range map[string]string{"tools/skills.sh": "", "VERSION": "1.2.3\n"} {
		p := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	get := startupVersion(filepath.Join(root, "tools"))
	if got := get(); got != "1.2.3" {
		t.Fatalf("first read: got %q, want 1.2.3", got)
	}
	if err := os.WriteFile(filepath.Join(root, "VERSION"), []byte("2.0.0\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := get(); got != "1.2.3" {
		t.Errorf("after VERSION changed on disk: got %q, want the startup value 1.2.3", got)
	}
	// An unknown binary folder must not fall back to the working directory, even one that is a canon root.
	t.Chdir(root)
	if got := startupVersion("")(); got != version {
		t.Errorf("unknown binary folder: got %q, want the stamped fallback %q", got, version)
	}
}

// t-3c9a: Reap now / Kill from the Cockpit shell, through POST /end-session (boot token only).

func endSessionReq(t *testing.T, base, auth string, body map[string]string) (int, string) {
	t.Helper()
	b, _ := json.Marshal(body)
	req, _ := http.NewRequest(http.MethodPost, base+"/end-session", strings.NewReader(string(b)))
	req.Header.Set("Content-Type", "application/json")
	if auth != "" {
		req.Header.Set("Authorization", "Bearer "+auth)
	}
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	out, _ := io.ReadAll(r.Body)
	r.Body.Close()
	return r.StatusCode, string(out)
}

// endBody names a session the way the shell does: what /sessions reported for it.
func endBody(s *server, sid, mode string) map[string]string {
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	se.mu.Lock()
	defer se.mu.Unlock()
	return map[string]string{"session": sid, "ticket": se.ticket, "project_root": se.projectRoot, "mode": mode}
}

// makeIdle backdates a session's last activity past the 15 s working window, as if it sat at its prompt. t-bcb8: only once
// the agent's first output has arrived: output resets the clock, so under load a late READY landed after the backdate
// and Reap now answered 409 "it is working".
// waitFirstOutput waits for a session's first output (the fake agent's READY), so a backdated clock is not reset by it afterwards.
func waitFirstOutput(t *testing.T, se *session) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		se.mu.Lock()
		started := len(se.buf) > 0
		se.mu.Unlock()
		if started {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("session %s printed nothing to wait for before going idle", se.sid)
		}
	}
}

func makeIdle(t *testing.T, s *server, sid string) {
	t.Helper()
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	waitFirstOutput(t, se)
	se.mu.Lock()
	se.lastActivity = time.Now().Add(-time.Minute)
	se.mu.Unlock()
}

func startTicket(t *testing.T, base string) (sid, tok string) {
	t.Helper()
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	if out.Session == "" {
		t.Fatal("no session started")
	}
	return out.Session, out.Token
}

// newEndServer is newTestServer that also returns the server; the reaper's own clock is set far out so only
// /end-session ends anything.
func newEndServer(t *testing.T, bin string, saveFallback time.Duration) (*server, string) {
	t.Helper()
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), saveFallback: saveFallback})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	return s, ts.URL
}

func TestEndSessionNeedsTheBootToken(t *testing.T) {
	s, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	sid, tok := startTicket(t, base)
	for _, auth := range []string{"", tok, "wrong"} {
		if code, _ := endSessionReq(t, base, auth, endBody(s, sid, "kill")); code != http.StatusUnauthorized {
			t.Fatalf("auth %q: want 401, got %d", auth, code)
		}
	}
	if sessionGone(s, sid) {
		t.Fatal("a refused request ended the session")
	}
	if code, body := endSessionReq(t, base, bootTok, endBody(s, sid, "kill")); code != http.StatusOK || !strings.Contains(body, `"mode":"kill"`) {
		t.Fatalf("boot token: want 200 kill, got %d %s", code, body)
	}
	if !sessionGone(s, sid) {
		t.Fatal("Kill did not end the session")
	}
}

func TestEndSessionRefusesWithoutEndingAnything(t *testing.T) {
	s, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	sid, _ := startTicket(t, base)
	b := func(mode string, edit func(map[string]string)) map[string]string {
		m := endBody(s, sid, mode)
		if edit != nil {
			edit(m)
		}
		return m
	}
	cases := []struct {
		name string
		body map[string]string
		want int
	}{
		{"unknown session", b("kill", func(m map[string]string) { m["session"] = "0000000000000000" }), http.StatusNotFound},
		{"another ticket", b("kill", func(m map[string]string) { m["ticket"] = "t-zz99" }), http.StatusConflict},
		{"another project", b("kill", func(m map[string]string) { m["project_root"] = "/elsewhere" }), http.StatusConflict},
		{"bad mode", b("discard", nil), http.StatusBadRequest},
		{"reap while working", b("reap", nil), http.StatusConflict}, // just started: output within 15 s
	}
	for _, c := range cases {
		if code, body := endSessionReq(t, base, bootTok, c.body); code != c.want {
			t.Errorf("%s: want %d, got %d %s", c.name, c.want, code, body)
		}
	}
	makeIdle(t, s, sid)
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	se.setStatus("needs-you")
	makeIdle(t, s, sid)
	if code, body := endSessionReq(t, base, bootTok, endBody(s, sid, "reap")); code != http.StatusConflict || !strings.Contains(body, "waiting on you") {
		t.Errorf("reap on needs-you: want 409 waiting on you, got %d %s", code, body)
	}
	se.setStatus("running")
	se.mu.Lock()
	se.exited = true
	se.mu.Unlock()
	if code, _ := endSessionReq(t, base, bootTok, endBody(s, sid, "kill")); code != http.StatusGone {
		t.Errorf("exited: want 410, got %d", code)
	}
	se.mu.Lock()
	se.exited, se.reaping = false, false
	se.mu.Unlock()
	if sessionGone(s, sid) {
		t.Fatal("a refused request ended the session")
	}
}

// Reap now must refuse a Copilot menu, as saveAndEnd's own guard does (never type into it).
func TestReapNowRefusesACopilotMenu(t *testing.T) {
	bin, recv := fakeAgentOnMenu(t, "copilot-approval-menu.bin")
	s, ts, sid, _ := startMenuSession(t, bin, config{saveFallback: time.Hour})
	makeIdle(t, s, sid)
	if code, body := endSessionReq(t, ts.URL, bootTok, endBody(s, sid, "reap")); code != http.StatusConflict || !strings.Contains(body, reapBlockedMenu) {
		t.Fatalf("want 409 %q, got %d %s", reapBlockedMenu, code, body)
	}
	time.Sleep(300 * time.Millisecond)
	if b, _ := os.ReadFile(recv); len(b) != 0 {
		t.Fatalf("Reap now wrote into a pending menu: %q", b)
	}
}

// Reap now on a ticket session saves first: with an agent that never saves it waits (the save fallback), and with
// one that saves it ends after the marker — it is not a Kill.
func TestReapNowSavesThenEnds(t *testing.T) {
	t.Parallel()
	s, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	sid, _ := startTicket(t, base)
	makeIdle(t, s, sid)
	if code, body := endSessionReq(t, base, bootTok, endBody(s, sid, "reap")); code != http.StatusAccepted {
		t.Fatalf("want 202, got %d %s", code, body)
	}
	time.Sleep(400 * time.Millisecond)
	if sessionGone(s, sid) {
		t.Fatal("Reap now ended a session that never saved before its fallback — it must wait for the save")
	}
	if code, _ := endSessionReq(t, base, bootTok, endBody(s, sid, "reap")); code != http.StatusConflict {
		t.Errorf("a second Reap now while saving: want 409, got %d", code)
	}

	s2, base2 := newEndServer(t, fakeAgentThatSaves(t), 30*time.Second)
	sid2, _ := startTicket(t, base2)
	makeIdle(t, s2, sid2)
	if code, body := endSessionReq(t, base2, bootTok, endBody(s2, sid2, "reap")); code != http.StatusAccepted {
		t.Fatalf("want 202, got %d %s", code, body)
	}
	deadline := time.Now().Add(5 * time.Second)
	for !sessionGone(s2, sid2) {
		if time.Now().After(deadline) {
			t.Fatal("Reap now did not end a session whose agent saved")
		}
		time.Sleep(20 * time.Millisecond)
	}
	waitSnapshotGone(t, s2, "t-ab12")
	// killSession registers its change recording before it removes the snapshot entry; taking the lock that removal
	// held orders that registration before the teardown's Wait (seen only through the file, the race detector can't tell).
	snapMu.Lock()
	//lint:ignore SA2001 a barrier: taking the lock orders killSession's registration before the teardown's Wait
	snapMu.Unlock()
}

func TestKillEndsATicketSessionWithoutSaving(t *testing.T) {
	s, base := newEndServer(t, fakeAgentThatSaves(t), 30*time.Second)
	sid, _ := startTicket(t, base) // working, not idle: Kill doesn't care
	if code, body := endSessionReq(t, base, bootTok, endBody(s, sid, "kill")); code != http.StatusOK || strings.Contains(body, "note_error") {
		t.Fatalf("want 200, got %d %s", code, body)
	}
	if !sessionGone(s, sid) {
		t.Fatal("Kill must end the session at once")
	}
}

func TestReapNowAndKillNoteScratchLeftovers(t *testing.T) {
	root, base, s := endGuardProject(t)
	st := startScratchSession(t, base, "s-aa01", root)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	makeIdle(t, s, st.Session)
	if code, body := endSessionReq(t, base, bootTok, endBody(s, st.Session, "reap")); code != http.StatusAccepted {
		t.Fatalf("reap scratch: want 202, got %d %s", code, body)
	}
	deadline := time.Now().Add(5 * time.Second)
	for !sessionGone(s, st.Session) {
		if time.Now().After(deadline) {
			t.Fatal("Reap now did not end the scratch session")
		}
		time.Sleep(20 * time.Millisecond)
	}
	waitSnapshotGone(t, s, "s-aa01")
	snapMu.Lock()
	//lint:ignore SA2001 a barrier: taking the lock orders killSession's registration before the teardown's Wait
	snapMu.Unlock()
	hand := func() string { b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md")); return string(b) }
	if !strings.Contains(hand(), "s-aa01: 1 file changed in the main checkout — left by Save & End") {
		t.Fatalf("Reap now not noted:\n%s", hand())
	}

	st2 := startScratchSession(t, base, "s-bb02", root)
	if code, body := endSessionReq(t, base, bootTok, endBody(s, st2.Session, "kill")); code != http.StatusOK || strings.Contains(body, "note_error") {
		t.Fatalf("kill scratch: want 200 with no note error, got %d %s", code, body)
	}
	if !sessionGone(s, st2.Session) {
		t.Fatal("Kill did not end the scratch session")
	}
	if !strings.Contains(hand(), "s-bb02: 1 file changed in the main checkout — left by Kill") {
		t.Fatalf("Kill not noted:\n%s", hand())
	}
	if b, _ := os.ReadFile(filepath.Join(root, "a.txt")); string(b) != "edited\n" {
		t.Fatal("Kill must never discard")
	}
}

// A note that can't be written must not stop a Kill: the user asked for the session to end. The reply says so.
func TestKillEndsEvenWhenTheNoteFails(t *testing.T) {
	root, base, s := endGuardProject(t)
	other := t.TempDir()
	if err := os.Symlink(filepath.Join(other, "victim.txt"), filepath.Join(root, "HANDOFF.md")); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	st := startScratchSession(t, base, "s-cc03", root)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	code, body := endSessionReq(t, base, bootTok, endBody(s, st.Session, "kill"))
	if code != http.StatusOK || !strings.Contains(body, "note_error") {
		t.Fatalf("want 200 with note_error, got %d %s", code, body)
	}
	if !sessionGone(s, st.Session) {
		t.Fatal("a failed note must not keep a killed session")
	}
	if _, err := os.Stat(filepath.Join(other, "victim.txt")); err == nil {
		t.Fatal("the note wrote through a link")
	}
}

func TestRelayPageIsGuardedUncachedAndCarriesTheToken(t *testing.T) {
	_, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	r, err := http.Get(base + "/relay")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(r.Body)
	r.Body.Close()
	if r.StatusCode != http.StatusOK || r.Header.Get("Cache-Control") != "no-store" {
		t.Fatalf("want 200 no-store, got %d %q", r.StatusCode, r.Header.Get("Cache-Control"))
	}
	if !strings.Contains(string(b), `"`+bootTok+`"`) || strings.Contains(string(b), "__COCKPIT_TOKEN__") {
		t.Fatal("the relay page must carry the boot token, filled in")
	}
	req, _ := http.NewRequest(http.MethodGet, base+"/relay", nil)
	req.Header.Set("Origin", "http://evil.example")
	r2, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r2.Body.Close()
	if r2.StatusCode != http.StatusForbidden {
		t.Fatalf("a foreign Origin: want 403, got %d", r2.StatusCode)
	}
}

// t-3c9a break-it: one end, one note. Concurrent Kills, or a Kill while Reap now is already
// ending a scratch session, must not write the HANDOFF note again.
func TestKillNotesAScratchSessionOnce(t *testing.T) {
	t.Parallel()
	root, base, s := endGuardProject(t)
	count := func(id string) int {
		b, _ := os.ReadFile(filepath.Join(root, "HANDOFF.md"))
		return strings.Count(string(b), id+": ")
	}
	st := startScratchSession(t, base, "s-dd04", root)
	os.WriteFile(filepath.Join(root, "a.txt"), []byte("edited\n"), 0o644)
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() { defer wg.Done(); endSessionReq(t, base, bootTok, endBody(s, st.Session, "kill")) }()
	}
	wg.Wait()
	if n := count("s-dd04"); n != 1 {
		t.Errorf("8 concurrent Kills wrote %d notes, want 1", n)
	}

	st2 := startScratchSession(t, base, "s-ee05", root)
	makeIdle(t, s, st2.Session)
	body := endBody(s, st2.Session, "kill")
	if code, _ := endSessionReq(t, base, bootTok, endBody(s, st2.Session, "reap")); code != http.StatusAccepted {
		t.Fatalf("reap: want 202, got %d", code)
	}
	endSessionReq(t, base, bootTok, body)
	deadline := time.Now().Add(5 * time.Second)
	for !sessionGone(s, st2.Session) && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	waitSnapshotGone(t, s, "s-ee05")
	snapMu.Lock()
	//lint:ignore SA2001 a barrier: taking the lock orders killSession's registration before the teardown's Wait
	snapMu.Unlock()
	// The reap's own goroutine may still be writing its note after the Kill ended the session: wait for one, then
	// make sure no second one follows.
	for deadline := time.Now().Add(3 * time.Second); count("s-ee05") == 0 && time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
	}
	time.Sleep(300 * time.Millisecond)
	if n := count("s-ee05"); n != 1 {
		t.Errorf("Reap now then Kill wrote %d notes, want 1", n)
	}
}

// Evaluator (t-3c9a): pin the guards no other test covered.
func TestEndSessionIsHostOriginGuardedAndPostOnly(t *testing.T) {
	s, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	sid, _ := startTicket(t, base)
	b, _ := json.Marshal(endBody(s, sid, "kill"))
	do := func(method string, set func(*http.Request)) int {
		req, _ := http.NewRequest(method, base+"/end-session", strings.NewReader(string(b)))
		req.Header.Set("Authorization", "Bearer "+bootTok)
		set(req)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}
	if c := do(http.MethodPost, func(r *http.Request) { r.Header.Set("Origin", "http://evil.example") }); c != http.StatusForbidden {
		t.Errorf("a foreign Origin with the boot token: want 403, got %d", c)
	}
	if c := do(http.MethodPost, func(r *http.Request) { r.Host = "evil.example" }); c != http.StatusForbidden {
		t.Errorf("a foreign Host with the boot token: want 403, got %d", c)
	}
	if c := do(http.MethodGet, func(*http.Request) {}); c != http.StatusMethodNotAllowed {
		t.Errorf("GET with the boot token: want 405, got %d", c)
	}
	if sessionGone(s, sid) {
		t.Fatal("a refused request ended the session")
	}
}

// The /relay page lets project_root be up to 4096 characters; the daemon must read the whole body, not refuse it as
// malformed (break-it fix 6).
func TestEndSessionReadsAFullLengthProjectRoot(t *testing.T) {
	s, base := newEndServer(t, fakeAgentThatIgnores(t), time.Hour)
	sid, _ := startTicket(t, base)
	body := endBody(s, sid, "kill")
	body["project_root"] = "/" + strings.Repeat("x", 4095)
	if code, text := endSessionReq(t, base, bootTok, body); code != http.StatusConflict {
		t.Fatalf("a 4096-character project_root: want 409 (read, then not this session's), got %d %s", code, text)
	}
}

// A failed note gives its claim back, so a later end (the reaper retrying, or a Kill) still writes it.
func TestAFailedScratchNoteLeavesTheClaimForALaterEnd(t *testing.T) {
	root, base, s := endGuardProject(t)
	st := startScratchSession(t, base, "s-ff06", root)
	s.mu.Lock()
	se := s.sessions[st.Session]
	s.mu.Unlock()
	hand := filepath.Join(root, "HANDOFF.md")
	if err := os.Symlink(filepath.Join(t.TempDir(), "elsewhere.md"), hand); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	if err := s.noteScratchOnce(se, nil, 1, 0, "left by Kill"); err == nil {
		t.Fatal("the note should fail through a link")
	}
	os.Remove(hand)
	if err := s.noteScratchOnce(se, nil, 1, 0, "left by Kill"); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(hand); !strings.Contains(string(b), "s-ff06: ") {
		t.Fatalf("after a failed note, a later end wrote nothing:\n%s", b)
	}
}

// t-b0e8: protects the session spawn (main.go c.Env): a core started by the desktop app has no TERM or COLORTERM, and every
// session kind must still get the pane's (xterm-256color, truecolor); a non-empty value core has is kept, each name alone.
func TestSessionEnvTerminalDefaults(t *testing.T) {
	cases := []struct {
		name, term, colorterm string
		environ               []string
	}{
		{"unset", "xterm-256color", "truecolor", []string{"PATH=/bin", "HOME=/h"}},
		{"empty", "xterm-256color", "truecolor", []string{"PATH=/bin", "TERM=", "COLORTERM="}},
		{"both set", "xterm-ghostty", "24bit", []string{"TERM=xterm-ghostty", "PATH=/bin", "COLORTERM=24bit"}},
		{"TERM alone", "screen", "truecolor", []string{"TERM=screen", "PATH=/bin"}},
	}
	for _, c := range cases {
		for _, kind := range []string{"claude", "copilot", "pi", "term"} {
			env := sessionEnv(kind, "t-ab12", "sid1", c.environ, nil)
			for name, want := range map[string]string{"TERM": c.term, "COLORTERM": c.colorterm} {
				var got []string
				for _, kv := range env {
					if strings.HasPrefix(kv, name+"=") {
						got = append(got, kv)
					}
				}
				if len(got) != 1 || got[0] != name+"="+want {
					t.Errorf("%s/%s: %s entries %q, want exactly [%s=%s]", c.name, kind, name, got, name, want)
				}
			}
		}
	}
}

// t-57ab: a term session runs the restricted prompt, not an agent. Its argv is fixed, its environment has none of the
// daemon's COCKPIT_* settings (the su shell inherits it), and /session/start refuses it for a ticket.
func TestTermSessionShape(t *testing.T) {
	got := termEnv([]string{"PATH=/bin", "COCKPIT_TOKEN=secret", "HOME=/h", "COCKPIT_TICKET=t-ab12", "NOT_COCKPIT_X=1"})
	if want := "PATH=/bin HOME=/h NOT_COCKPIT_X=1"; strings.Join(got, " ") != want {
		t.Errorf("termEnv = %q, want %q", strings.Join(got, " "), want)
	}
	if a := strings.Join(termArgs("sid1", "s-ab12", "/p"), " "); a != "daemon term --session sid1 --ticket s-ab12 --project /p" {
		t.Errorf("termArgs = %q", a)
	}
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	if code := startSessionAgent(t, ts.URL, "t-ab12", "term", "wrong"); code != http.StatusUnauthorized {
		t.Fatalf("term without the boot token: want 401, got %d", code)
	}
}

// t-57ab: the /cockpit page turns into the restricted terminal only for mode=term on a scratch id.
func TestCockpitPageMode(t *testing.T) {
	ts, base := newTestServer(t, "true")
	_ = ts
	get := func(q string) string {
		resp, err := http.Get(base + "/cockpit?" + q)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b)
	}
	for q, want := range map[string]string{
		"ticket=s-ab12&mode=term":    `var MODE = "term";`,
		"ticket=s-ab12":              `var MODE = "";`,
		"ticket=t-ab12&mode=term":    `var MODE = "";`, // a ticket page is never the terminal
		"ticket=s-ab12&mode=other":   `var MODE = "";`,
		"ticket=s-ab12&mode=term%22": `var MODE = "";`,
	} {
		page := get(q)
		if !strings.Contains(page, want) {
			t.Errorf("%s: want %s in the page", q, want)
		}
		if strings.Contains(page, "__COCKPIT_MODE__") {
			t.Errorf("%s: the mode placeholder was not replaced", q)
		}
	}
}

// t-57ab: a term start for a ticket is refused and starts nothing.
func TestTermForTicketStartsNothing(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	if code := startSessionAgent(t, ts.URL, "t-ab12", "term", bootTok); code != http.StatusBadRequest {
		t.Fatalf("want 400, got %d", code)
	}
	s.mu.Lock()
	n := len(s.sessions)
	s.mu.Unlock()
	if n != 0 {
		t.Errorf("a refused term start left %d session(s) running", n)
	}
}

// t-57ab: a term session runs the daemon's own binary with the fixed argv and an environment without COCKPIT_*.
func TestSpawnTermRunsOwnBinaryWithoutDaemonSecrets(t *testing.T) {
	dir := t.TempDir()
	out := filepath.Join(dir, "seen.txt")
	fake := filepath.Join(dir, "fake-term")
	if err := os.WriteFile(fake, []byte("#!/bin/sh\n{ echo \"args:$*\"; env; } > \"$TERM_TEST_OUT\"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	old := termProgram
	termProgram = func() (string, error) { return fake, nil }
	t.Cleanup(func() { termProgram = old })
	t.Setenv("TERM_TEST_OUT", out)
	t.Setenv("COCKPIT_TOKEN", "boot-secret")
	t.Setenv("COCKPIT_FOO", "x")
	root := t.TempDir()
	s := newServer(config{token: bootTok, sprintBin: "true", projectRoot: root, stateDir: t.TempDir()})
	t.Cleanup(func() { killAllSessions(s) })
	se, err := s.spawn("s-ab12", root, root, "term")
	if err != nil {
		t.Fatal(err)
	}
	var seen string
	for i := 0; i < 300 && seen == ""; i++ {
		if b, err := os.ReadFile(out); err == nil && strings.Contains(string(b), "PATH=") {
			seen = string(b)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if seen == "" {
		t.Fatal("the stand-in terminal never ran")
	}
	if want := "args:daemon term --session " + se.sid + " --ticket s-ab12 --project " + root; !strings.Contains(seen, want) {
		t.Errorf("argv: want %q in\n%s", want, seen)
	}
	if strings.Contains(seen, "COCKPIT_") || strings.Contains(seen, "boot-secret") {
		t.Errorf("the term child inherited daemon settings:\n%s", seen)
	}
	if se.agent != "term" {
		t.Errorf("session agent = %q", se.agent)
	}
	// A binary that cannot be found fails the spawn and registers nothing.
	termProgram = func() (string, error) { return "", os.ErrNotExist }
	s.mu.Lock()
	before := len(s.sessions)
	s.mu.Unlock()
	if _, err := s.spawn("s-ab13", root, root, "term"); err == nil {
		t.Error("spawn should fail when the daemon's own binary cannot be found")
	}
	s.mu.Lock()
	after := len(s.sessions)
	s.mu.Unlock()
	if after != before {
		t.Errorf("a failed term spawn registered a session")
	}
}

// t-57ab: `canon-go daemon term ...` runs the restricted prompt, it does not start a daemon.
func TestRunDispatchesTerm(t *testing.T) {
	done := make(chan int, 1)
	go func() { done <- Run("v", "c", "", []string{"term", "--no-such-flag"}) }()
	select {
	case code := <-done:
		if code != 2 {
			t.Errorf("a bad term flag should return 2, got %d", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Run did not dispatch term: it is serving instead")
	}
}

// t-57ab: only a term session loses COCKPIT_*; an agent keeps the daemon's environment (COCKPIT_TICKET and the rest).
func TestSpawnKeepsDaemonEnvForAgents(t *testing.T) {
	dir := t.TempDir()
	out := filepath.Join(dir, "env.txt")
	fake := filepath.Join(dir, "fake-agent")
	if err := os.WriteFile(fake, []byte("#!/bin/sh\nenv > \"$TERM_TEST_OUT\"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TERM_TEST_OUT", out)
	t.Setenv("COCKPIT_TOKEN", "boot-secret")
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: fake, projectRoot: root, stateDir: t.TempDir()})
	t.Cleanup(func() { killAllSessions(s) })
	if _, err := s.spawn("t-ab12", root, root, "claude"); err != nil {
		t.Fatal(err)
	}
	var seen string
	for i := 0; i < 300 && seen == ""; i++ {
		if b, err := os.ReadFile(out); err == nil && strings.Contains(string(b), "PATH=") {
			seen = string(b)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !strings.Contains(seen, "COCKPIT_TICKET=t-ab12") || !strings.Contains(seen, "COCKPIT_TOKEN=boot-secret") {
		t.Errorf("an agent session should keep the daemon's COCKPIT_* environment:\n%s", seen)
	}
}

// t-57ab: the board reads a term session's state from activity, like pi; claude reads its hook, copilot its menu.
func TestSessionSignalByAgent(t *testing.T) {
	now := time.Now()
	for agent, want := range map[string]string{"term": "activity", "pi": "activity", "claude": "hook", "copilot": "copilot-menu"} {
		se := &session{agent: agent, lastActivity: now, statusSince: now, status: "running"}
		if _, _, _, sig := sessionStateLocked(se, now); sig != want {
			t.Errorf("agent %s: signal %q, want %q", agent, sig, want)
		}
	}
}

// t-57ab: a normal run with -version prints the version and is not taken for the term subcommand.
func TestRunVersionIsNotTerm(t *testing.T) {
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stdout
	os.Stdout = w
	code := Run("v9.9.9", "c0ffee", "", []string{"-version"})
	w.Close()
	os.Stdout = old
	b, _ := io.ReadAll(r)
	// The version text depends on the install the test runs from; the commit stamp is the one part Run passes through.
	if code != 0 || !strings.Contains(string(b), "c0ffee") || strings.Contains(string(b), "Welcome to") {
		t.Errorf("code=%d output=%q", code, string(b))
	}
}

// t-57ab: a terminal session cannot be promoted: promote types an agent prompt into the pty, where a live su shell would
// run it as commands. (The session has no pty: reaching the write would panic, so a 409 also proves nothing was typed.)
func TestPromoteRefusedForTerminal(t *testing.T) {
	s := newServer(config{token: bootTok, sprintBin: "true", projectRoot: t.TempDir(), stateDir: t.TempDir()})
	se := &session{agent: "term", ticket: "s-ab12", status: "running"}
	rec := httptest.NewRecorder()
	s.handlePromote(rec, httptest.NewRequest(http.MethodPost, "/promote", strings.NewReader("{}")), se)
	if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "no agent to promote") {
		t.Errorf("promote on a terminal: code=%d body=%q", rec.Code, rec.Body.String())
	}
}

// Protects the daemon's per-project ticket folder (t-5738): a stray .tickets in the home folder is not the project's, so a folder under
// home resolves to itself, as tickets_dir (shell) and findProjectRoot (board) do.
func TestTicketsDirInSkipsAStrayHomeTickets(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	for _, d := range []string{".tickets", "Documents/app", "repo/.git"} {
		if err := os.MkdirAll(filepath.Join(home, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	s := &server{}
	for root, want := range map[string]string{
		filepath.Join(home, "Documents", "app"): filepath.Join(home, "Documents", "app", ".tickets"),
		filepath.Join(home, "repo"):             filepath.Join(home, "repo", ".tickets"),
		home:                                    filepath.Join(home, ".tickets"),
	} {
		if got := s.ticketsDirIn(root); got != want {
			t.Errorf("ticketsDirIn(%q) = %q, want %q", root, got, want)
		}
	}
}

// t-dec4: the daemon's per-project walk also stops at home, so a .tickets above home is never a folder under home's project.
func TestTicketsDirInStopsAtHome(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, ".tickets"), filepath.Join(home, "sub")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	s := &server{}
	if got, want := s.ticketsDirIn(filepath.Join(home, "sub")), filepath.Join(home, "sub", ".tickets"); got != want {
		t.Errorf("under home: got %q, want %q", got, want)
	}
	if got, want := s.ticketsDirIn(home), filepath.Join(home, ".tickets"); got != want {
		t.Errorf("home itself: got %q, want %q", got, want)
	}
}

// t-dec4: the daemon's walk agrees: started in home it is home's own project even with a .tickets above, and a dotfiles .git in home does
// not take over a folder under home.
func TestTicketsDirInHomeIsTheProjectAndNothingAboveIt(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, "sub"), filepath.Join(home, ".git")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	s := &server{}
	if got, want := s.ticketsDirIn(home), filepath.Join(home, ".tickets"); got != want {
		t.Errorf("started in home: got %q, want %q", got, want)
	}
	if got, want := s.ticketsDirIn(filepath.Join(home, "sub")), filepath.Join(home, "sub", ".tickets"); got != want {
		t.Errorf("under a home that is a dotfiles repository: got %q, want %q", got, want)
	}
}

// t-dec4: the same for the daemon: a bare home with a .tickets above it is its own project.
func TestTicketsDirInBareHomeWithTicketsAbove(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, "sub")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	s := &server{}
	if got, want := s.ticketsDirIn(home), filepath.Join(home, ".tickets"); got != want {
		t.Errorf("started in a bare home: got %q, want %q", got, want)
	}
	if got, want := s.ticketsDirIn(filepath.Join(home, "sub")), filepath.Join(home, "sub", ".tickets"); got != want {
		t.Errorf("under a bare home: got %q, want %q", got, want)
	}
}

// t-7456: /sessions lists sessions in the order they were opened (start time, then id), the same on every call. The map the daemon
// keeps them in iterates in a different order each time, which made the sidebar's Agents list move.
func TestSessionsListIsInOpenedOrder(t *testing.T) {
	root := t.TempDir()
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	base := time.Date(2026, 10, 27, 9, 0, 0, 0, time.UTC)
	for i := 0; i < 8; i++ {
		sid := fmt.Sprintf("sid-%02d", i)
		started := base.Add(-time.Duration(i/2) * time.Minute) // later ids start EARLIER, so the start time and the id disagree; two sessions share each time: the id breaks the tie
		s.sessions[sid] = &session{sid: sid, projectRoot: root, cwd: root, agent: "claude", status: "running", started: started,
			subs: map[chan frame]struct{}{}, lastActivity: time.Now(), statusSince: time.Now()}
	}
	want := []string{"sid-06", "sid-07", "sid-04", "sid-05", "sid-02", "sid-03", "sid-00", "sid-01"}
	order := func() []string {
		rec := httptest.NewRecorder()
		s.handleSessions(rec, httptest.NewRequest("GET", "/sessions", nil))
		var rows []struct {
			Session string `json:"session"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
			t.Fatalf("decode /sessions: %v (%s)", err, rec.Body.String())
		}
		got := make([]string, len(rows))
		for i, r := range rows {
			got[i] = r.Session
		}
		return got
	}
	for call := 0; call < 50; call++ {
		if got := order(); strings.Join(got, ",") != strings.Join(want, ",") {
			t.Fatalf("call %d: /sessions order = %v, want %v (the opened order)", call, got, want)
		}
	}
}

// t-e115, prod path: the environment each Cockpit session starts with. A claude session gets prompt suggestions off,
// replacing an inherited CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true; pi and copilot keep theirs; the Terminal gets termEnv.
func TestSessionEnvPromptSuggestions(t *testing.T) {
	environ := []string{"PATH=/bin", "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true"}
	count := func(env []string, kv string) int {
		n := 0
		for _, e := range env {
			if e == kv {
				n++
			}
		}
		return n
	}
	for _, kind := range []string{"claude", ""} {
		env := sessionEnv(kind, "t-ab12", "sid1", environ, nil)
		if count(env, "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false") != 1 || count(env, "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true") != 0 {
			t.Errorf("kind %q: want only CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false, got %v", kind, env)
		}
		if count(env, "COCKPIT_TICKET=t-ab12") != 1 || count(env, "PATH=/bin") != 1 {
			t.Errorf("kind %q: lost COCKPIT_TICKET or the inherited env: %v", kind, env)
		}
		if count(env, "COCKPIT_SESSION=sid1") != 1 { // t-25f1: work-beat writes it into ACTIVE.beat; clearOwnBeat matches it
			t.Errorf("kind %q: want COCKPIT_SESSION=sid1: %v", kind, env)
		}
		if count(env, "COCKPIT_AGENT=claude") != 1 { // t-3425: sprint approve names the claude Build model from it
			t.Errorf("kind %q: want COCKPIT_AGENT=claude: %v", kind, env)
		}
	}
	for _, kind := range []string{"pi", "copilot"} {
		env := sessionEnv(kind, "t-ab12", "sid1", environ, nil)
		if count(env, "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true") != 1 || count(env, "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false") != 0 {
			t.Errorf("kind %q must keep the inherited value untouched: %v", kind, env)
		}
		if count(env, "COCKPIT_TICKET=t-ab12") != 1 {
			t.Errorf("kind %q lost COCKPIT_TICKET: %v", kind, env)
		}
		if count(env, "COCKPIT_SESSION=sid1") != 1 {
			t.Errorf("kind %q: want COCKPIT_SESSION=sid1: %v", kind, env)
		}
		if count(env, "COCKPIT_AGENT="+kind) != 1 {
			t.Errorf("kind %q: want COCKPIT_AGENT=%s: %v", kind, kind, env)
		}
	}
	if env := sessionEnv("term", "t-ab12", "sid1", environ, nil); count(env, "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false") != 0 {
		t.Errorf("the Terminal is not a claude session: %v", env)
	}
}

// t-c21a, prod path: GET /sessions. The meter keeps a running count per claude conversation; /sessions drops the count of a
// session it no longer lists, so a long-lived daemon does not hold every ended session's dedupe map.
func TestSessionsDropsAnEndedSessionsMeter(t *testing.T) {
	cfg := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", cfg)
	os.MkdirAll(filepath.Join(cfg, "projects", "-p"), 0o755)
	for _, c := range []string{"conv-a", "conv-b"} {
		os.WriteFile(filepath.Join(cfg, "projects", "-p", c+".jsonl"), []byte(`{"type":"assistant","message":{"id":"msg_`+c+`","content":[]}}`+"\n"), 0o644)
	}
	root := t.TempDir()
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	for i, c := range []string{"conv-a", "conv-b"} {
		sid := fmt.Sprintf("sid-%d", i)
		s.sessions[sid] = &session{sid: sid, convID: c, projectRoot: root, cwd: root, agent: "claude", status: "running", started: time.Now(),
			subs: map[chan frame]struct{}{}, lastActivity: time.Now(), statusSince: time.Now()}
	}
	cached := func() map[string]bool {
		meterMu.Lock()
		defer meterMu.Unlock()
		out := map[string]bool{}
		for k := range meterCache {
			out[k] = true
		}
		return out
	}
	s.handleSessions(httptest.NewRecorder(), httptest.NewRequest("GET", "/sessions", nil))
	if c := cached(); !c["conv-a"] || !c["conv-b"] {
		t.Fatalf("both live sessions should have a meter count: %v", c)
	}
	delete(s.sessions, "sid-1")
	s.handleSessions(httptest.NewRecorder(), httptest.NewRequest("GET", "/sessions", nil))
	if c := cached(); !c["conv-a"] || c["conv-b"] {
		t.Fatalf("after conv-b's session ended: %v, want only conv-a", c)
	}
}

// t-74d8, prod path: POST /session/start. A ticket session that runs in one of the project's worktrees gets canon's gate
// agents (and skill links) there before the agent starts, so its close runs on canon-evaluator, not a fallback; a session
// in the main checkout leaves the main checkout alone.
func TestStartWorktreeLinksGateAgents(t *testing.T) {
	canon := t.TempDir()
	for _, d := range []string{"skills/sprint", "agents"} {
		if err := os.MkdirAll(filepath.Join(canon, d), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	os.WriteFile(filepath.Join(canon, "skills", "sprint", "SKILL.md"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(canon, "agents", "canon-evaluator.md"), []byte("<!-- canon:agent -->"), 0o644)
	saved := canonRoot
	canonRoot = func() string { return canon }
	t.Cleanup(func() { canonRoot = saved })

	bin, cwdFile := fakeSprintCwd(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	wt := gitWorktreeFixture(t, root)
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })

	resp := startSessionCwd(t, ts.URL, "t-ab12", root, bootTok)
	resp.Body.Close()
	waitFile(t, cwdFile, 2*time.Second)
	if _, err := os.Lstat(filepath.Join(root, ".claude", "agents")); err == nil {
		t.Fatal("a session in the main checkout must not link anything there")
	}
	killAllSessions(s)
	// A scratch session gets its own worktree when the main checkout is busy (t-e162). A scratch has no gates, so it gets no
	// links: the second of two live scratch sessions (fakeSprint stays alive) must run in a worktree that has none.
	lbin, _, _ := fakeSprint(t)
	s2 := newServer(config{token: bootTok, sprintBin: lbin, projectRoot: root, stateDir: t.TempDir()})
	ts2 := httptest.NewServer(s2.handler())
	t.Cleanup(ts2.Close)
	t.Cleanup(func() { killAllSessions(s2) })
	t.Cleanup(func() { exec.Command("git", "-C", root, "worktree", "prune").Run() })
	startScratchSession(t, ts2.URL, "s-ab12", "")
	sc := startScratchSession(t, ts2.URL, "s-ab13", "")
	if sc.Cwd == "" || common.SamePath(sc.Cwd, root) {
		t.Fatalf("the second scratch session should run in its own worktree, got cwd %q", sc.Cwd)
	}
	if _, err := os.Lstat(filepath.Join(sc.Cwd, ".claude", "agents")); err == nil {
		t.Fatal("a scratch session's worktree must not be linked")
	}
	killAllSessions(s2)
	os.Remove(cwdFile)

	resp = startSessionCwd(t, ts.URL, "t-ab12", wt, bootTok)
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("worktree start: want 200, got %d: %s", resp.StatusCode, body)
	}
	resp.Body.Close()
	waitFile(t, cwdFile, 2*time.Second)
	got, err := filepath.EvalSymlinks(filepath.Join(wt, ".claude", "agents", "canon-evaluator.md"))
	want, _ := filepath.EvalSymlinks(filepath.Join(canon, "agents", "canon-evaluator.md"))
	if err != nil || got != want {
		t.Fatalf("the worktree's .claude/agents must reach canon's agents before the agent starts, got %q (err %v)", got, err)
	}
}

// t-74d8: the daemon finds canon's skills and agents from where its own binary sits.
func TestCanonRootFrom(t *testing.T) {
	for in, want := range map[string]string{
		filepath.Join("/c", "tools", "canon-go-bin"): filepath.Join("/c"), // macOS, Linux
		filepath.Join("/c", "tools"):                 filepath.Join("/c"), // Windows: the exe sits in tools/
		"":                                           "",
	} {
		if got := canonRootFrom(in); got != want {
			t.Errorf("canonRootFrom(%q) = %q, want %q", in, got, want)
		}
	}
}

// t-3425: with no per-ticket line the session starts on Admin's pick for its stage and agent (the registry's one owner, read from
// $CANON_HOME/cockpit/model-tiers.json): Claude Code gets the entry's alias, and an approved plan switches the pick to Build.
// Protects every Cockpit Start/Resume.
func TestSpawnUsesAdminStageModel(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	reg := `{"defaults":{"plan":{"claude":"claude-opus-5-5"},"build":{"claude":"claude-sonnet-5-5"},"evaluator":{"claude":"claude-sonnet-5-5"}},
	 "models":{"anthropic":[{"id":"claude-opus-5-5","alias":"opus"},{"id":"claude-sonnet-5-5"}]}}`
	if err := os.MkdirAll(filepath.Join(home, "cockpit"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "cockpit", "model-tiers.json"), []byte(reg), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, extra string
		want        []string
	}{
		{"before approval: the Plan pick, as its alias", "", []string{"--model", "opus"}},
		{"after approval: the Build pick (no alias: the id)", "\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z", []string{"--model", "claude-sonnet-5-5"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			bin, argvFile, _ := fakeSprint(t)
			root := t.TempDir()
			dir := filepath.Join(root, ".tickets", "t-ab12")
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			plan := "# Plan\n\n## Sign-off\nTier: normal | Gate model: haiku\n" + tc.extra + "\n\n## Approach\n1. do it\n"
			if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
				t.Fatal(err)
			}
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			resp := startSession(t, ts.URL, "t-ab12", bootTok)
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("start: %d", resp.StatusCode)
			}
			resp.Body.Close()
			assertFreshSpawnArgv(t, waitFile(t, argvFile, 3*time.Second), "sprint start t-ab12", tc.want...)
		})
	}
}

// t-3425 (user, 2026-11-14: switch at approval): a session that started on the Plan model types `/model <build>` once, then a line that
// continues the build, when it reaches the prompt and its plan carries sprint approve's record; it types nothing while the agent works,
// before approval, or a second time. Protects every live Cockpit session at plan approval (the fake agent echoes what is typed).
func TestSwitchToBuildAtApproval(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	planFile := filepath.Join(dir, "plan.md")
	plan := "# Plan\n\n## Sign-off\nTier: normal | Plan model: haiku | Build model: sonnet\n\n- [ ] Plan approved\n\n## Approach\n1. do it\n"
	if err := os.WriteFile(planFile, []byte(plan), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
	var se *session
	s.mu.Lock()
	for _, x := range s.sessions {
		se = x
	}
	s.mu.Unlock()
	if se == nil || se.stage != "plan" || se.model != "haiku" {
		t.Fatalf("session = %+v, want stage plan on haiku", se)
	}
	typed := func() string { se.mu.Lock(); defer se.mu.Unlock(); return string(se.buf) }
	// not approved yet: nothing typed at the prompt
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if strings.Contains(typed(), "/model") {
		t.Fatalf("typed /model before approval: %q", typed())
	}
	approved := strings.Replace(plan, "- [ ] Plan approved\n", "- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n", 1)
	if err := os.WriteFile(planFile, []byte(approved), 0o644); err != nil {
		t.Fatal(err)
	}
	// approved but the agent is still working: nothing typed
	se.setStatus("running")
	s.switchStage(se)
	if strings.Contains(typed(), "/model") {
		t.Fatalf("typed /model while the agent worked: %q", typed())
	}
	// at the prompt but a menu is on screen (Claude Code's folder-trust menu): nothing typed
	se.mu.Lock()
	saved := se.buf
	se.buf = append(append([]byte(nil), saved...), []byte("\r\n❯ Yes, I trust this folder\r\nEnter to confirm · Esc to cancel\r\n")...)
	se.mu.Unlock()
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if strings.Contains(typed(), "/model") || se.stage != "plan" {
		t.Fatalf("typed /model with a menu open (stage %q): %q", se.stage, typed())
	}
	se.mu.Lock()
	se.buf = saved
	se.mu.Unlock()
	// at the prompt: one /model and one continue line
	se.setStatus("running")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) && !strings.Contains(typed(), "continue the build") {
		time.Sleep(50 * time.Millisecond)
	}
	out := typed()
	// each typed line shows twice: the terminal echoes it and the fake agent (cat) prints it back
	if strings.Count(out, "/model sonnet") != 2 || !strings.Contains(out, "Plan approved: continue the build (t-ab12) on sonnet.") {
		t.Fatalf("typed = %q, want one /model sonnet and the continue line", out)
	}
	if strings.Index(out, "/model sonnet") > strings.Index(out, "continue the build") {
		t.Errorf("the continue line came before /model: %q", out)
	}
	if se.stage != "build" || se.model != "sonnet" {
		t.Errorf("session after the switch = stage %q model %q", se.stage, se.model)
	}
	// never twice
	se.setStatus("running")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	time.Sleep(500 * time.Millisecond)
	if n, c := strings.Count(typed(), "/model sonnet"), strings.Count(typed(), "continue the build"); n != 2 || c != 2 { // once typed = echo + cat
		t.Errorf("/model shows %d times and the continue line %d, want 2 each (typed once)", n, c)
	}
	b, _ := os.ReadFile(filepath.Join(os.Getenv("CANON_HOME"), "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	if !strings.Contains(string(b), `"kind":"implement.started"`) || !strings.Contains(string(b), `"model":"sonnet"`) || !strings.Contains(string(b), `"source":"ticket Build model"`) {
		t.Errorf("no implement.started event with the model and source: %s", b)
	}
}

// restQuietWait shortens the switch's at-rest timings for a test.
func restQuietWait(t *testing.T, quiet, wait time.Duration) {
	oq, ow := restQuiet, restWait
	restQuiet, restWait = quiet, wait
	t.Cleanup(func() { restQuiet, restWait = oq, ow })
}

// buildSwitchSession starts a fake-agent session for t-ab12 with the given Sign-off line and an approved plan, and returns it.
func buildSwitchSession(t *testing.T, tierLine string) (*server, *session, string) {
	t.Helper()
	s, se, dir, _ := buildSwitchSessionAs(t, tierLine, "")
	return s, se, dir
}

// buildSwitchSessionAs is buildSwitchSession for an agent kind ("" = Claude Code; "copilot" runs the fake agent as copilot).
func buildSwitchSessionAs(t *testing.T, tierLine, agent string) (s *server, se *session, dir, base string) {
	t.Helper()
	bin, argvFile, _ := fakeSprint(t)
	return buildSwitchSessionBin(t, tierLine, agent, bin, argvFile)
}

// buildSwitchSessionBin is buildSwitchSessionAs on a given fake agent (t-9831: echo-off fakes that take only some lines).
func buildSwitchSessionBin(t *testing.T, tierLine, agent, bin, argvFile string) (s *server, se *session, dir, base string) {
	t.Helper()
	if agent == "copilot" {
		t.Setenv("COCKPIT_COPILOT_BIN", bin)
		t.Setenv("COPILOT_HOME", t.TempDir())
	}
	root := t.TempDir()
	dir = filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	plan := "# Plan\n\n## Sign-off\n" + tierLine + "\n\n- [ ] Plan approved\n\n## Approach\n1. do it\n"
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
		t.Fatal(err)
	}
	s = newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSessionWithAgent(t, ts.URL, "t-ab12", agent, bootTok)
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
	s.mu.Lock()
	for _, x := range s.sessions {
		se = x
	}
	s.mu.Unlock()
	approved := strings.Replace(plan, "- [ ] Plan approved\n", "- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n", 1)
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(approved), 0o644); err != nil {
		t.Fatal(err)
	}
	return s, se, dir, ts.URL
}

// fakeTakeAgent (t-9831) is a fake agent with the terminal's echo off, so a line it does not take writes nothing (fakeSprint's `cat`
// on a cooked-mode PTY echoes every keystroke and would confirm any line). Each line it reads goes to recvFile; body is the shell
// that decides, per non-empty line $l, whether to answer (print it) or not.
func fakeTakeAgent(t *testing.T, body string) (bin, argvFile, recvFile string) {
	t.Helper()
	dir := t.TempDir()
	argvFile, recvFile = filepath.Join(dir, "argv.txt"), filepath.Join(dir, "recv.txt")
	bin = filepath.Join(dir, "fake-agent.sh")
	script := "#!/bin/sh\n" +
		"printf 'ARGC:%s\\n' \"$#\" > \"" + argvFile + ".tmp\" && mv \"" + argvFile + ".tmp\" \"" + argvFile + "\"\n" +
		"stty -echo\n" +
		"printf 'READY\\n'\n" +
		"n=0\n" +
		"while IFS= read -r l; do\n" +
		"  l=$(printf '%s' \"$l\" | tr -d '\\r')\n" +
		"  printf '%s\\n' \"$l\" >> \"" + recvFile + "\"\n" +
		"  [ -z \"$l\" ] && continue\n" +
		"  n=$((n+1))\n" +
		body + "\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return
}

// onModel puts a session on a model the way a hand-typed /model does, so a switch whose Plan and Build models differ types only the continue line.
func onModel(se *session, m string) {
	se.mu.Lock()
	se.model = m
	se.mu.Unlock()
}

func countLines(t *testing.T, file, want string) int {
	t.Helper()
	b, _ := os.ReadFile(file)
	n := 0
	for _, l := range strings.Split(strings.TrimSuffix(string(b), "\n"), "\n") {
		if len(b) > 0 && l == want {
			n++
		}
	}
	return n
}

func implementStartedCount(home string) int {
	b, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	return strings.Count(string(b), `"kind":"implement.started"`)
}

func confirmWaitFor(t *testing.T, d time.Duration) {
	o := confirmWait
	confirmWait = d
	t.Cleanup(func() { confirmWait = o })
}

// t-9831 (VM 2026-11-19: the continue line never reached Claude Code on Windows, yet implement.started was recorded and the card said
// Implementing): the switch records the build only once the session took the line. Protects the Cockpit daemon's Build switch at
// approval (handleStatus for Claude Code, copilotturn.go for Copilot).
func TestSwitchToBuildRetriesADroppedLine(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 700*time.Millisecond)
	// drops the first line it reads, answers every later one
	bin, argv, recv := fakeTakeAgent(t, `  [ "$n" = 1 ] && continue
  printf 'took: %s\n' "$l"`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	onModel(se, "sonnet")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	line := "Plan approved: continue the build (t-ab12) on sonnet."
	if got := countLines(t, recv, line); got != 2 {
		t.Fatalf("continue line reached the agent %d times, want 2 (dropped, then retyped): %q", got, readOr(recv))
	}
	if got := countLines(t, recv, ""); got != 1 {
		t.Fatalf("lone Enters = %d, want 1 before the retype: %q", got, readOr(recv))
	}
	se.mu.Lock()
	stage, st := se.stage, se.status
	se.mu.Unlock()
	if stage != "build" || st == "needs-you" || implementStartedCount(home) != 1 {
		t.Fatalf("stage %q status %q implement.started %d: want build, not needs-you, 1", stage, st, implementStartedCount(home))
	}
}

func TestSwitchToBuildGivesUpWhenNeverTaken(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 500*time.Millisecond)
	bin, argv, recv := fakeTakeAgent(t, `  :`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	onModel(se, "sonnet")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if got := countLines(t, recv, "Plan approved: continue the build (t-ab12) on sonnet."); got != 2 {
		t.Fatalf("continue line typed %d times, want at most 2 (here exactly 2): %q", got, readOr(recv))
	}
	se.mu.Lock()
	stage, st := se.stage, se.status
	se.mu.Unlock()
	if stage != "build" || st != "needs-you" || implementStartedCount(home) != 0 {
		t.Fatalf("stage %q status %q implement.started %d: want build, needs-you, 0", stage, st, implementStartedCount(home))
	}
	// a later turn end types nothing more
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if got := countLines(t, recv, "Plan approved: continue the build (t-ab12) on sonnet."); got != 2 {
		t.Fatalf("a later turn end typed the line again: %d", got)
	}
}

func TestSwitchToBuildIgnoredModelLine(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 500*time.Millisecond)
	bin, argv, recv := fakeTakeAgent(t, `  case "$l" in /model*) continue ;; esac
  printf 'took: %s\n' "$l"`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if got := countLines(t, recv, "/model sonnet"); got != 2 {
		t.Fatalf("/model typed %d times, want 2: %q", got, readOr(recv))
	}
	if strings.Contains(readOr(recv), "continue the build") {
		t.Fatalf("typed the continue line after an ignored /model: %q", readOr(recv))
	}
	se.mu.Lock()
	stage, st, model := se.stage, se.status, se.model
	se.mu.Unlock()
	if stage != "build" || st != "needs-you" || model != "haiku" || implementStartedCount(home) != 0 {
		t.Fatalf("stage %q status %q model %q implement.started %d: want build, needs-you, haiku, 0", stage, st, model, implementStartedCount(home))
	}
}

func TestSwitchToBuildSlowButTaken(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 2*time.Second)
	bin, argv, recv := fakeTakeAgent(t, `  sleep 0.6
  printf 'took: %s\n' "$l"`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	onModel(se, "sonnet")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if got := countLines(t, recv, "Plan approved: continue the build (t-ab12) on sonnet."); got != 1 || countLines(t, recv, "") != 0 {
		t.Fatalf("a slow but taken line was retried: %q", readOr(recv))
	}
	if implementStartedCount(home) != 1 {
		t.Fatalf("implement.started %d, want 1", implementStartedCount(home))
	}
}

func readOr(f string) string { b, _ := os.ReadFile(f); return string(b) }

// buildSwitchEvents is the build.switch events recorded today under home that END a switch, as "line outcome key=value..." strings
// (t-d2ab); t-15e9: the pending record that precedes them is left out (buildSwitchEventsAll has it), so each caller below still proves
// that a switch ends in exactly one outcome.
func buildSwitchEvents(home string) []string {
	var out []string
	for _, e := range buildSwitchEventsAll(home) {
		if !strings.HasPrefix(e, "switch pending") {
			out = append(out, e)
		}
	}
	return out
}

// buildSwitchEventsAll is every build.switch event, pending included, oldest first.
func buildSwitchEventsAll(home string) []string {
	b, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	var out []string
	for _, l := range strings.Split(string(b), "\n") {
		var e struct {
			Kind string
			Data map[string]string
		}
		if json.Unmarshal([]byte(l), &e) != nil || e.Kind != "build.switch" {
			continue
		}
		s := e.Data["line"] + " " + e.Data["outcome"]
		keys := []string{"reason", "attempts"}
		if e.Data["outcome"] == "pending" {
			keys = []string{"stage", "model"}
		}
		for _, k := range keys {
			if v, ok := e.Data[k]; ok {
				s += " " + k + "=" + v
			}
		}
		if _, ok := e.Data["quiet_ms"]; ok {
			s += " quiet_ms"
		}
		out = append(out, s)
	}
	return out
}

// t-d2ab (VM 2026-11-19, 0.69.2: the continue line never reached Claude Code yet implement.started was recorded, and nothing said why):
// every end of the switch is one build.switch event. Protects the Cockpit daemon's Build switch at approval.
func TestSwitchToBuildRecordsEachOutcome(t *testing.T) {
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 400*time.Millisecond)
	cases := []struct{ name, tier, body, want string }{
		{"started", "Tier: normal | Plan model: haiku | Build model: sonnet", `  printf 'took: %s\n' "$l"`, "continue started"},
		{"not taken", "Tier: normal | Plan model: haiku | Build model: sonnet", `  :`, "continue not_taken attempts=3"},
		{"model not taken", "Tier: normal | Plan model: haiku | Build model: sonnet", `  :`, "model not_taken attempts=3"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("CANON_HOME", home)
			bin, argv, _ := fakeTakeAgent(t, c.body)
			s, se, _, _ := buildSwitchSessionBin(t, c.tier, "", bin, argv)
			if c.name != "model not taken" {
				onModel(se, "sonnet") // the session already runs the Build model: only the continue line is typed
			}
			se.setStatus("awaiting-input")
			s.switchStage(se)
			if got := buildSwitchEvents(home); len(got) != 1 || got[0] != c.want {
				t.Fatalf("build.switch events %q, want [%q]", got, c.want)
			}
		})
	}
	// not at rest before /model: the reason and quiet_ms, and today's silent retry (stage plan, no needs-you)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, argv, _ := fakeTakeAgent(t, `  :`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	se.setStatus("running")
	s.switchStage(se)
	se.mu.Lock()
	stage, st := se.stage, se.status
	se.mu.Unlock()
	if got := buildSwitchEvents(home); len(got) != 1 || got[0] != "model not_at_rest reason=status:running quiet_ms" || stage != "plan" || st == "needs-you" {
		t.Fatalf("events %q stage %q status %q: want one not_at_rest status:running, stage plan, not needs-you", got, stage, st)
	}
}

// t-d2ab (evaluator: write_error had no test): a PTY write error is a write_error event; after /model went through it also ends in
// needs-you on the Build model; on the /model line itself the switch returns as today (stage plan, retried next turn end).
func TestSwitchToBuildWriteError(t *testing.T) {
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 500*time.Millisecond)
	orig := switchWrite
	t.Cleanup(func() { switchWrite = orig })
	for _, c := range []struct{ name, failOn, want, stage, status, model string }{
		{"continue line after /model", "Plan approved", "continue write_error", "build", "needs-you", "sonnet"},
		{"the /model line", "/model", "model write_error", "plan", "awaiting-input", "haiku"},
	} {
		t.Run(c.name, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("CANON_HOME", home)
			switchWrite = func(se *session, s string) error {
				if strings.HasPrefix(s, c.failOn) {
					return fmt.Errorf("pty closed")
				}
				return orig(se, s)
			}
			bin, argv, _ := fakeTakeAgent(t, `  printf 'took: %s\n' "$l"`)
			s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
			se.setStatus("awaiting-input")
			s.switchStage(se)
			se.mu.Lock()
			stage, st, model := se.stage, se.status, se.model
			se.mu.Unlock()
			got := buildSwitchEvents(home)
			if len(got) != 1 || got[0] != c.want || stage != c.stage || st != c.status || model != c.model || implementStartedCount(home) != 0 {
				t.Fatalf("events %q stage %q status %q model %q: want [%q], %s, %s, %s, no implement.started", got, stage, st, model, c.want, c.stage, c.status, c.model)
			}
		})
	}
}

// t-d2ab: once /model went through, the session never going quiet again ends in needs-you on the Build model, not a silent return.
func TestSwitchToBuildNotAtRestAfterModelGivesUp(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 300*time.Millisecond, 1500*time.Millisecond)
	confirmWaitFor(t, 500*time.Millisecond)
	// answers /model, then keeps writing (a session that never goes quiet)
	bin, argv, _ := fakeTakeAgent(t, `  printf 'took: %s\n' "$l"
  case "$l" in /model*) ( while :; do printf '.'; sleep 0.1; done ) & ;; esac`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	se.setStatus("awaiting-input")
	s.switchStage(se)
	se.mu.Lock()
	stage, st, model := se.stage, se.status, se.model
	se.mu.Unlock()
	got := buildSwitchEvents(home)
	if len(got) != 1 || got[0] != "continue not_at_rest reason=not_quiet quiet_ms" || stage != "build" || st != "needs-you" || model != "sonnet" || implementStartedCount(home) != 0 {
		t.Fatalf("events %q stage %q status %q model %q implement.started %d: want continue not_at_rest not_quiet, build, needs-you, sonnet, 0", got, stage, st, model, implementStartedCount(home))
	}
}

// t-d2ab: with the UserPromptSubmit hook, output after the Enter is not enough (Windows' ConPTY redraws after a line Claude Code never
// submitted); the hook's prompt ping or the person's input is. The ping never changes the session's status.
func TestSwitchToBuildPromptHookIsTheTakenSignal(t *testing.T) {
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 400*time.Millisecond)
	line := "Plan approved: continue the build (t-ab12) on sonnet."
	run := func(t *testing.T, signal func(se *session)) (*session, string, []string) {
		home := t.TempDir()
		t.Setenv("CANON_HOME", home)
		bin, argv, recv := fakeTakeAgent(t, `  printf 'took: %s\n' "$l"`) // output for every line: the old rule would call it taken
		s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
		onModel(se, "sonnet")
		se.mu.Lock()
		se.promptHook = true
		se.mu.Unlock()
		se.setStatus("awaiting-input")
		if signal != nil {
			go func() {
				for i := 0; i < 200; i++ {
					if countLines(t, recv, line) > 0 {
						signal(se)
						return
					}
					time.Sleep(10 * time.Millisecond)
				}
			}()
		}
		s.switchStage(se)
		return se, home, buildSwitchEvents(home)
	}
	t.Run("output without a ping is not taken", func(t *testing.T) {
		se, home, got := run(t, nil)
		se.mu.Lock()
		st := se.status
		se.mu.Unlock()
		if len(got) != 1 || got[0] != "continue not_taken attempts=3" || st != "needs-you" || implementStartedCount(home) != 0 {
			t.Fatalf("events %q status %q: want not_taken, needs-you", got, st)
		}
	})
	t.Run("a prompt ping after the Enter is taken", func(t *testing.T) {
		_, home, got := run(t, func(se *session) { se.mu.Lock(); se.promptAt = time.Now(); se.mu.Unlock() })
		if len(got) != 1 || got[0] != "continue started" || implementStartedCount(home) != 1 {
			t.Fatalf("events %q: want continue started", got)
		}
	})
	t.Run("the person's input after the Enter is taken", func(t *testing.T) {
		_, _, got := run(t, func(se *session) { se.mu.Lock(); se.humanInputAt = time.Now(); se.mu.Unlock() })
		if len(got) != 1 || got[0] != "continue started" {
			t.Fatalf("events %q: want continue started", got)
		}
	})
	t.Run("the prompt ping never changes the status", func(t *testing.T) {
		t.Setenv("CANON_HOME", t.TempDir())
		pbin, pargv, _ := fakeTakeAgent(t, `  :`)
		_, se, _, base := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", pbin, pargv)
		onModel(se, "sonnet")
		se.setStatus("awaiting-input")
		req, _ := http.NewRequest(http.MethodPost, base+"/session/"+se.sid+"/prompt", strings.NewReader(`{"prompt":"continue"}`))
		req.Header.Set("Authorization", "Bearer "+se.statusToken)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		se.mu.Lock()
		st, at := se.status, se.promptAt
		se.mu.Unlock()
		if r.StatusCode != http.StatusNoContent || st != "awaiting-input" || at.IsZero() {
			t.Fatalf("prompt ping: code %d status %q promptAt %v: want 204, awaiting-input, set", r.StatusCode, st, at)
		}
	})
}

// t-9831 (decision 2026-11-19): the person typing after the Enter counts as taken: they are acting, so the switch types no more.
func TestSwitchToBuildHumanInputCountsAsTaken(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 1500*time.Millisecond)
	bin, argv, recv := fakeTakeAgent(t, `  :`)
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	onModel(se, "sonnet")
	se.setStatus("awaiting-input")
	go func() {
		for i := 0; i < 100; i++ { // once the line has been typed, the person types (handleInput sets lastActivity)
			if countLines(t, recv, "Plan approved: continue the build (t-ab12) on sonnet.") > 0 {
				se.mu.Lock()
				se.lastActivity = time.Now()
				se.mu.Unlock()
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
	}()
	s.switchStage(se)
	if got := countLines(t, recv, "Plan approved: continue the build (t-ab12) on sonnet."); got != 1 || countLines(t, recv, "") != 0 {
		t.Fatalf("typed again after the person's input: %q", readOr(recv))
	}
	se.mu.Lock()
	st := se.status
	se.mu.Unlock()
	if st == "needs-you" || implementStartedCount(home) != 1 {
		t.Fatalf("status %q implement.started %d: want not needs-you, 1", st, implementStartedCount(home))
	}
}

// t-9831 (reviewer Consider): a raw-mode agent draws each keystroke itself, as Claude Code does, but never takes the line: its echo of
// the text comes before the Enter and must not confirm it. Fails if the switch's mark moves before the text is typed.
func TestSwitchToBuildEchoAloneDoesNotConfirm(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	confirmWaitFor(t, 500*time.Millisecond)
	dir := t.TempDir()
	argv, recv, bin := filepath.Join(dir, "argv.txt"), filepath.Join(dir, "recv.txt"), filepath.Join(dir, "echo-agent.sh")
	script := "#!/bin/bash\n" +
		"printf 'ARGC:%s\\n' \"$#\" > \"" + argv + ".tmp\" && mv \"" + argv + ".tmp\" \"" + argv + "\"\n" +
		"stty -echo -icanon -icrnl min 1\n" +
		"printf 'READY\\n'\n" +
		"while IFS= read -r -s -n1 -d '' c; do\n" +
		"  if [ \"$c\" = $'\\r' ] || [ \"$c\" = $'\\n' ]; then printf 'ENTER\\n' >> \"" + recv + "\"; continue; fi\n" +
		"  printf '%s' \"$c\"\n" +
		"done\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
	onModel(se, "sonnet")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	se.mu.Lock()
	out, st := string(se.buf), se.status
	se.mu.Unlock()
	if !strings.Contains(out, "continue the build") {
		t.Fatalf("the fake did not draw the typed text: %q", out)
	}
	if got := countLines(t, recv, "ENTER"); got != 3 || st != "needs-you" || implementStartedCount(home) != 0 {
		t.Fatalf("Enters %d status %q implement.started %d: want 3 (two typings, one lone), needs-you, 0", got, st, implementStartedCount(home))
	}
}

// t-3425 (reviewer Consider): awaiting-input can stay set while the agent still writes (it is set by hooks, cleared only by input), so
// the switch types only once the session has been quiet; with output still flowing it types nothing and tries again later.
func TestSwitchToBuildWaitsForQuiet(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 300*time.Millisecond, 800*time.Millisecond)
	s, se, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet")
	se.setStatus("awaiting-input")
	stop := make(chan struct{})
	go func() {
		for {
			select {
			case <-stop:
				return
			case <-time.After(50 * time.Millisecond):
				se.mu.Lock()
				se.lastActivity = time.Now()
				se.mu.Unlock()
			}
		}
	}()
	s.switchStage(se)
	close(stop)
	se.mu.Lock()
	out, stage := string(se.buf), se.stage
	se.mu.Unlock()
	if strings.Contains(out, "/model") || stage != "plan" {
		t.Fatalf("typed into a working session (stage %q): %q", stage, out)
	}
}

// t-3425 (plan item 6): a Start or Resume on an approved plan launches on the Build model and records implement.started with its source.
func TestSpawnOnBuildRecordsImplementStarted(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	plan := "# Plan\n\n## Sign-off\nTier: normal | Build model: sonnet\n\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n\n## Approach\n1. do it\n"
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
	b, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	if !strings.Contains(string(b), `"kind":"implement.started"`) || !strings.Contains(string(b), `"source":"ticket Build model"`) {
		t.Errorf("no implement.started at a Start on Build: %s", b)
	}
	// a Start before approval (on the Plan model) records none
	killAllSessions(s)
	if err := os.Remove(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte("# Plan\n\n## Sign-off\nTier: normal | Plan model: haiku\n\n- [ ] Plan approved\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	os.Remove(argvFile)
	resp = startSession(t, ts.URL, "t-ab12", bootTok)
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
	if b, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl")); strings.Contains(string(b), `"kind":"implement.started"`) {
		t.Errorf("implement.started at a Start on the Plan model: %s", b)
	}
}

// t-3425: the prod trigger — Claude Code's hook posts awaiting-input to /session/<id>/status when the turn ends, and that starts the
// switch. Protects the Build switch end to end through handleStatus.
func TestSwitchToBuildFromHookStatus(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	_, se, _, base := buildSwitchSessionAs(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "")
	req, _ := http.NewRequest(http.MethodPost, base+"/session/"+se.sid+"/status", strings.NewReader("awaiting-input"))
	req.Header.Set("Authorization", "Bearer "+se.statusToken)
	r, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		se.mu.Lock()
		out := string(se.buf)
		se.mu.Unlock()
		if strings.Contains(out, "continue the build") {
			if !strings.Contains(out, "/model sonnet") {
				t.Fatalf("continued without /model: %q", out)
			}
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("the hook's awaiting-input did not start the switch")
}

// t-3425, t-c723: under Copilot CLI the switch starts from Copilot's own events.jsonl (no hook) and types Copilot's own id (an alias
// is mapped, t-d8b0), then the continue line, even though Copilot logs a user.message and a model_change for the typed /model in
// between. Protects a copilot session at approval.
func TestSwitchToBuildCopilotTypesCopilotID(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	copilotPollFast(t)
	restQuietWait(t, 200*time.Millisecond, 3*time.Second)
	_, se, _, _ := buildSwitchSessionAs(t, "Tier: normal | Plan model: sonnet | Build model: haiku", "copilot")
	if se.copilotLog == "" || !strings.HasPrefix(se.copilotLog, os.Getenv("COPILOT_HOME")) {
		t.Fatalf("copilot session log %q is not under COPILOT_HOME", se.copilotLog)
	}
	appendLog(t, se.copilotLog, nl(evUser, evStart, evMsgTools, evEnd, evStart, evMsgNone, evEnd)...)
	waitStatus(t, se, "awaiting-input", 3*time.Second)
	se.mu.Lock()
	state, _, _, _ := sessionStateLocked(se, time.Now())
	se.mu.Unlock()
	if state != "done" {
		t.Fatalf("board state %q at the end of a copilot turn, want done", state)
	}
	deadline := time.Now().Add(5 * time.Second)
	logged := false
	for time.Now().Before(deadline) {
		se.mu.Lock()
		out, stage := string(se.buf), se.stage
		se.mu.Unlock()
		if strings.Contains(out, "/model claude-haiku-5.5") && !logged {
			appendLog(t, se.copilotLog, nl(`{"type":"user.message","data":{"content":"/model claude-haiku-5.5"}}`, evModel)...)
			logged = true
		}
		if stage == "build" {
			if strings.Count(out, "/model ") != 2 || strings.Contains(out, "/model haiku") || !strings.Contains(out, "Plan approved: continue the build (t-ab12) on claude-haiku-5.5.") {
				t.Fatalf("copilot switch typed %q, want /model claude-haiku-5.5 once (the PTY echoes each typed line: 2), then the continue line", out)
			}
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("the copilot turn end never completed the Build switch")
}

// t-3425: no Build model anywhere (sprint approve printed nothing): nothing is typed and the session keeps its model; a pi session
// (no /model) is never switched, even with a Build model line; and a session not at the prompt is never typed into, even when the
// model is already Build's. Protects live sessions at approval.
func TestSwitchToBuildTypesNothing(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	check := func(name string, se *session, wantStage string) {
		t.Helper()
		se.mu.Lock()
		out, stage := string(se.buf), se.stage
		se.mu.Unlock()
		if strings.Contains(out, "/model") || strings.Contains(out, "continue the build") || stage != wantStage {
			t.Errorf("%s: stage %q (want %q), typed %q", name, stage, wantStage, out)
		}
	}
	s, se, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku")
	se.setStatus("awaiting-input")
	s.switchStage(se)
	check("no Build model", se, "build")

	s, se, _ = buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet")
	se.mu.Lock()
	se.agent = "pi"
	se.mu.Unlock()
	se.setStatus("awaiting-input")
	s.switchStage(se)
	check("pi", se, "plan")

	s, se, _ = buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet")
	onModel(se, "sonnet")
	se.setStatus("running")
	s.switchStage(se)
	check("agent working", se, "plan")

	s, se, _ = buildSwitchSession(t, "Tier: normal | Plan model: sonnet | Build model: sonnet")
	se.setStatus("running")
	s.switchStage(se)
	check("same model (no stop), agent working", se, "plan")
}

// writeSignoffPlan writes a ticket's plan.md with this Sign-off line, approved (sprint approve's record) or not.
func writeSignoffPlan(t *testing.T, root, ticket, tierLine string, approved bool) string {
	t.Helper()
	box := "- [ ] Plan approved\n"
	if approved {
		box = "- [x] Plan approved\nApproved: sha256:abc 2026-11-16T00:00:00Z\n"
	}
	p := filepath.Join(root, ".tickets", ticket, "plan.md")
	if err := os.WriteFile(p, []byte("# Plan\n\n## Sign-off\n"+tierLine+"\n\n"+box+"\n## Approach\n1. do it\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

// settledBuf returns the session's output once it has not grown for quiet, or after wait.
func settledBuf(se *session, quiet, wait time.Duration) string {
	read := func() string { se.mu.Lock(); defer se.mu.Unlock(); return string(se.buf) }
	last, since, deadline := read(), time.Now(), time.Now().Add(wait)
	for time.Since(since) < quiet && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
		if now := read(); now != last {
			last, since = now, time.Now()
		}
	}
	return last
}

// t-874a: a ticket bound to a worktree that tracks its own .tickets/ has its plan approved THERE (sprint approve pins the worktree's
// copy); main's copy stays unapproved. The Build switch and the session's model must read the worktree's plan.md, for Claude and
// Copilot. Protects every Cockpit worktree session's Build switch (DECISIONS t-3425) and the model a resumed worktree session starts on.
func TestSwitchToBuildReadsTheBoundWorktreesPlan(t *testing.T) {
	for _, agent := range []string{"claude", "copilot"} {
		t.Run(agent, func(t *testing.T) {
			t.Setenv("CANON_HOME", t.TempDir())
			restQuietWait(t, 200*time.Millisecond, 2*time.Second)
			bin, argvFile, _ := fakeSprint(t)
			if agent == "copilot" {
				t.Setenv("COCKPIT_COPILOT_BIN", bin)
				t.Setenv("COPILOT_HOME", t.TempDir())
			}
			root, wt := boundTicketFixture(t, "open", "in_progress")
			writeSignoffPlan(t, root, "t-ab12", "Tier: normal | Plan model: opus | Build model: opus", false)
			writeSignoffPlan(t, wt, "t-ab12", "Tier: normal | Plan model: haiku | Build model: sonnet", false)
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
			ts := httptest.NewServer(s.handler())
			t.Cleanup(ts.Close)
			t.Cleanup(func() { killAllSessions(s) })
			resp := startSessionWithAgent(t, ts.URL, "t-ab12", agent, bootTok)
			resp.Body.Close()
			waitFile(t, argvFile, 3*time.Second)
			var se *session
			s.mu.Lock()
			for _, x := range s.sessions {
				se = x
			}
			s.mu.Unlock()
			want := func(m string) string {
				if agent == "copilot" {
					return common.CopilotModelID(m)
				}
				return m
			}
			if se == nil || se.stage != "plan" || se.model != "haiku" { // the pick as written; copilot's id is mapped when typed
				t.Fatalf("before approval: stage %q on %q, want stage plan on the worktree's Plan model haiku", se.stage, se.model)
			}
			writeSignoffPlan(t, wt, "t-ab12", "Tier: normal | Plan model: haiku | Build model: sonnet", true)
			se.setStatus("awaiting-input")
			s.switchStage(se)
			out := settledBuf(se, 300*time.Millisecond, 5*time.Second) // t-bdba: the fake agent's echo can arrive after the switch returns
			se.mu.Lock()
			stage := se.stage
			se.mu.Unlock()
			if stage != "build" || !strings.Contains(out, "/model "+want("sonnet")) || !strings.Contains(out, "Plan approved: continue the build (t-ab12) on "+want("sonnet")+".") {
				t.Fatalf("stage %q, typed %q: want /model %s and the continue line from the worktree's approved plan", stage, out, want("sonnet"))
			}
			se.setStatus("awaiting-input")
			s.switchStage(se) // a second turn end: nothing more is typed
			again := settledBuf(se, 300*time.Millisecond, 5*time.Second)
			if strings.Count(again, "/model ") != strings.Count(out, "/model ") || strings.Count(again, "Plan approved: continue") != strings.Count(out, "Plan approved: continue") {
				t.Fatalf("a second turn end typed more: %q", again)
			}
			// a session started after the approval starts on the worktree's Build model
			if m, st, _ := s.sessionModel(root, "t-ab12", tierAgent(agent)); st != "build" || m != "sonnet" {
				t.Fatalf("sessionModel after approval: %q on %q, want build on sonnet", st, m)
			}
			killAllSessions(s)
			if err := os.Remove(argvFile); err != nil {
				t.Fatal(err)
			}
			resp = startSessionWithAgent(t, ts.URL, "t-ab12", agent, bootTok)
			resp.Body.Close()
			waitFile(t, argvFile, 3*time.Second)
			argv, _ := os.ReadFile(argvFile)
			var se2 *session
			s.mu.Lock()
			for _, x := range s.sessions {
				se2 = x
			}
			s.mu.Unlock()
			if se2 == nil || se2.stage != "build" || !strings.Contains(string(argv), want("sonnet")) {
				t.Fatalf("a start after approval: stage %v, argv %q; want build and --model %s", se2 != nil && se2.stage == "build", argv, want("sonnet"))
			}
		})
	}
}

// t-874a: the session reads main's plan.md whenever the worktree's copy cannot be trusted or is not there, and that fall-back still
// switches when main's is the approved one (a gitignored .tickets/ has no worktree copy at all).
func TestPlanReadersFallBackToMain(t *testing.T) {
	cases := []struct {
		name  string
		setup func(t *testing.T, root, wt string)
		want  bool // planApprovedIn
	}{
		{"the worktree's plan.md is a link to an approved file", func(t *testing.T, root, wt string) {
			writeSignoffPlan(t, root, "t-ab12", "Tier: normal", false)
			elsewhere := filepath.Join(t.TempDir(), "plan.md")
			p := writeSignoffPlan(t, wt, "t-ab12", "Tier: normal", true)
			if err := os.Rename(p, elsewhere); err != nil {
				t.Fatal(err)
			}
			if err := os.Symlink(elsewhere, p); err != nil {
				t.Skipf("no symlinks here: %v", err)
			}
		}, false},
		{"no lock", func(t *testing.T, root, wt string) {
			writeSignoffPlan(t, root, "t-ab12", "Tier: normal", false)
			writeSignoffPlan(t, wt, "t-ab12", "Tier: normal", true)
			if err := os.Remove(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd")); err != nil {
				t.Fatal(err)
			}
		}, false},
		{"no ticket folder in the worktree (gitignored .tickets), main approved", func(t *testing.T, root, wt string) {
			writeSignoffPlan(t, root, "t-ab12", "Tier: normal", true)
			if err := os.RemoveAll(filepath.Join(wt, ".tickets", "t-ab12")); err != nil {
				t.Fatal(err)
			}
		}, true},
		{"the worktree's ticket folder has no plan.md, main approved", func(t *testing.T, root, wt string) {
			writeSignoffPlan(t, root, "t-ab12", "Tier: normal", true)
		}, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Setenv("CANON_HOME", t.TempDir())
			root, wt := boundTicketFixture(t, "open", "in_progress")
			c.setup(t, root, wt)
			s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
			if got := s.planApprovedIn(root, "t-ab12"); got != c.want {
				t.Fatalf("planApprovedIn = %v, want %v", got, c.want)
			}
			if _, st, _ := s.sessionModel(root, "t-ab12", "claude"); (st == "build") != c.want {
				t.Fatalf("sessionModel stage %q, want build=%v", st, c.want)
			}
		})
	}
}

// t-874a (sweep): a bound worktree whose ticket.md has no status line reports main's status, not "".
func TestTicketStatusFallsBackWhenTheWorktreeCopyHasNone(t *testing.T) {
	root, wt := boundTicketFixture(t, "in_progress", "open")
	if err := os.WriteFile(filepath.Join(wt, ".tickets", "t-ab12", "ticket.md"), []byte("---\nid: t-ab12\n---\n# test\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	if got := s.ticketStatusIn(root, "t-ab12"); got != "in_progress" {
		t.Fatalf("got %q, want main's in_progress", got)
	}
}

// t-45b1: the /sessions row carries the session's own model and stage, so the Cockpit pane header can show which model runs and
// whether the Build switch happened. Prod path: the board's pane header (board-cockpit.js postPaneInfo) for every Cockpit session.
func TestSessionsRowCarriesModelAndStage(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, _, base := buildSwitchSessionAs(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "")
	row := func() map[string]any {
		t.Helper()
		r, err := http.Get(base + "/sessions")
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		var rows []map[string]any
		if err := json.NewDecoder(r.Body).Decode(&rows); err != nil || len(rows) != 1 {
			t.Fatalf("sessions: %v %v", rows, err)
		}
		return rows[0]
	}
	if got := row(); got["model"] != "haiku" || got["stage"] != "plan" {
		t.Fatalf("before the switch: model %v stage %v, want haiku plan", got["model"], got["stage"])
	}
	se.setStatus("awaiting-input")
	s.switchStage(se)
	if got := row(); got["model"] != "sonnet" || got["stage"] != "build" {
		t.Fatalf("after the switch: model %v stage %v, want sonnet build", got["model"], got["stage"])
	}
}

// t-45b1 (evaluator): a pi session has no model or stage of its own, so its /sessions row carries neither key and the pane header shows
// the counts only. Prod path: the board's pane header for a pi session.
func TestSessionsRowPiHasNoModelOrStage(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	bin, _, _ := fakeSprint(t)
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab13")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	t.Setenv("COCKPIT_PI_BIN", bin)
	if code := startSessionAgent(t, ts.URL, "t-ab13", "pi", bootTok); code != http.StatusOK {
		t.Fatalf("pi: want 200, got %d", code)
	}
	r, err := http.Get(ts.URL + "/sessions")
	if err != nil {
		t.Fatal(err)
	}
	defer r.Body.Close()
	var rows []map[string]any
	if err := json.NewDecoder(r.Body).Decode(&rows); err != nil || len(rows) != 1 {
		t.Fatalf("sessions: %v %v", rows, err)
	}
	if rows[0]["agent"] != "pi" {
		t.Fatalf("agent %v, want pi", rows[0]["agent"])
	}
	for _, k := range []string{"model", "stage"} {
		if v, ok := rows[0][k]; ok {
			t.Fatalf("a pi row carries %s=%v; it has none of its own", k, v)
		}
	}
}

// t-25f1: protects every Cockpit end path's card label. clearOwnBeat removes .tickets/ACTIVE.beat only when it names this
// session's ticket and id; another session's, an outside agent's (no session=) or another ticket's beat stays.
func TestClearOwnBeat(t *testing.T) {
	cases := []struct {
		name, beat string
		gone       bool
	}{
		{"own", "ticket=t-ab12\nts=1\nhost=h\npid=\nsession=sid1\n", true},
		{"own, CRLF", "ticket=t-ab12\r\nsession=sid1\r\n", true},
		{"another session", "ticket=t-ab12\nsession=sid2\n", false},
		{"no session line (an agent outside the Cockpit)", "ticket=t-ab12\nts=1\n", false},
		{"another ticket", "ticket=t-cd34\nsession=sid1\n", false},
		{"empty session", "ticket=t-ab12\nsession=\n", false},
	}
	for _, c := range cases {
		dir := t.TempDir()
		p := filepath.Join(dir, "ACTIVE.beat")
		if err := os.WriteFile(p, []byte(c.beat), 0o644); err != nil {
			t.Fatal(err)
		}
		clearOwnBeat(&session{sid: "sid1", ticket: "t-ab12", ticketsDir: dir})
		_, err := os.Stat(p)
		if gone := os.IsNotExist(err); gone != c.gone {
			t.Errorf("%s: removed=%v, want %v", c.name, gone, c.gone)
		}
	}
	clearOwnBeat(&session{sid: "sid1", ticket: "t-ab12", ticketsDir: filepath.Join(t.TempDir(), "missing")}) // no file: no panic
	// a session with no id never matches a beat whose session= is empty (an empty id is no proof of ownership)
	dir := t.TempDir()
	p := filepath.Join(dir, "ACTIVE.beat")
	if err := os.WriteFile(p, []byte("ticket=t-ab12\nsession=\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	clearOwnBeat(&session{sid: "", ticket: "t-ab12", ticketsDir: dir})
	if _, err := os.Stat(p); err != nil {
		t.Errorf("a session with no id removed a beat: %v", err)
	}
}

// t-25f1: killSession (End, Save & End, the reaper, Reap/Kill) clears the beat in the session's own tickets dir, never the
// daemon's default project's.
func TestKillSessionClearsOwnBeat(t *testing.T) {
	root := t.TempDir()
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir(), sessionReapTTL: time.Hour})
	se := fakeExitSession(newFakeConPty(""))
	se.ticketsDir = filepath.Join(t.TempDir(), "other-project", ".tickets")
	beat := "ticket=t-ab12\nsession=" + se.sid + "\n"
	for _, d := range []string{se.ticketsDir, filepath.Join(root, ".tickets")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(d, "ACTIVE.beat"), []byte(beat), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	s.sessions[se.sid] = se
	endSession(s, se)
	if _, err := os.Stat(filepath.Join(se.ticketsDir, "ACTIVE.beat")); !os.IsNotExist(err) {
		t.Errorf("killSession left the session's own beat: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, ".tickets", "ACTIVE.beat")); err != nil {
		t.Errorf("killSession touched the daemon's default tickets dir: %v", err)
	}
}

// t-25f1: an agent that exits on its own never reaches killSession; onNaturalExit clears its beat. The fake agent writes the
// beat from the COCKPIT_TICKET / COCKPIT_SESSION the daemon gave it, as tools/work-beat does.
func TestNaturalExitClearsOwnBeat(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "fake-beat.sh")
	script := "#!/bin/sh\nprintf 'ticket=%s\\nsession=%s\\n' \"$COCKPIT_TICKET\" \"$COCKPIT_SESSION\" > .tickets/ACTIVE.beat\ncp .tickets/ACTIVE.beat .tickets/beat.seen\nprintf 'READY\\n'\nsleep 0.3\nexit 0\n"
	if err := os.WriteFile(bin, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), sessionReapTTL: time.Hour})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	waitForSessionExited(t, ts.URL, out.Session, out.Token, 5*time.Second)
	seen, err := os.ReadFile(filepath.Join(root, ".tickets", "beat.seen"))
	if err != nil || !strings.Contains(string(seen), "ticket=t-ab12\nsession="+out.Session+"\n") {
		t.Fatalf("the agent did not write a beat naming its session %s (COCKPIT_SESSION): %q %v", out.Session, seen, err)
	}
	beat := filepath.Join(root, ".tickets", "ACTIVE.beat")
	deadline := time.Now().Add(3 * time.Second)
	for {
		if _, err := os.Stat(beat); os.IsNotExist(err) {
			return
		}
		if time.Now().After(deadline) {
			b, _ := os.ReadFile(beat)
			t.Fatalf("the beat the agent wrote is still there after it exited: %q", b)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// t-5eb5: the scratch tab's page asks started-ticket only for a live scratch agent session (never a Terminal) and posts
// ticket-promoted once per session, so the board's Continue as offer appears once and "Not now" stays dismissed.
func TestCockpitPageStartedPoll(t *testing.T) {
	b, err := webFS.ReadFile("web/cockpit.html")
	if err != nil {
		t.Fatal(err)
	}
	page := string(b)
	i := strings.Index(page, "async function checkStarted(){")
	if i < 0 {
		t.Fatal("checkStarted missing")
	}
	fn := page[i:]
	fn = fn[:strings.Index(fn, "\n  }\n")]
	for _, want := range []string{
		`if(!session || !SCRATCH || MODE === "term" || startedOffered === session) return;`,
		`fetch("/session/"+sid+"/started-ticket", { headers: authHeaders(sessTok) })`,
		`if(session !== sid || startedOffered === sid || !/^t-[a-z0-9]{4}$/.test(t)) return;`,
		`startedOffered = sid;`,
		`type: "ticket-promoted", ticket: t`,
	} {
		if !strings.Contains(fn, want) {
			t.Errorf("checkStarted lacks %q", want)
		}
	}
	if strings.Count(fn, "toParent(") != 1 || !strings.Contains(page, "setInterval(checkStarted, 5000);") {
		t.Error("checkStarted must post once and run every 5 s")
	}
}

// t-4bbd: the desktop's Scratch request reaches a scratch agent only through the user's click on Send to agent: any
// loopback page may frame the cockpit and post to it, so the offer-prompt handler may show the text, never send it.
func TestCockpitPageOfferPrompt(t *testing.T) {
	b, err := webFS.ReadFile("web/cockpit.html")
	if err != nil {
		t.Fatal(err)
	}
	page := string(b)
	i := strings.Index(page, `} else if(d.type === "offer-prompt"){`)
	if i < 0 {
		t.Fatal("offer-prompt handler missing")
	}
	h := page[i+1:]
	h = h[:strings.Index(h, "} else if(")]
	if !strings.Contains(h, `if(!SCRATCH || MODE === "term" || typeof d.text !== "string") return;`) {
		t.Error("offer-prompt must be ignored outside a scratch agent page")
	}
	if !strings.Contains(h, `.textContent = offer;`) || strings.Contains(h, "innerHTML") {
		t.Error("the offered text must be set with textContent")
	}
	for _, bad := range []string{"sendPrompt(", "sendInput(", "typeWhenReady(", "fetch(", "/input", ".click("} {
		if strings.Contains(h, bad) {
			t.Errorf("offer-prompt handler must not send to the agent itself (found %q)", bad)
		}
	}
	j := strings.Index(page, `document.getElementById("offerSend").addEventListener("click", function(){`)
	if j < 0 {
		t.Fatal("Send to agent click handler missing")
	}
	c := page[j:]
	c = c[:strings.Index(c, "});")]
	if !strings.Contains(c, "if(!offerText || !offerSid || offerSid !== session) return;") || !strings.Contains(c, "sendPrompt(offerText);") {
		t.Error("Send to agent must send via sendPrompt only for the live, started session")
	}
	if strings.Count(page, "sendPrompt(offerText)") != 1 {
		t.Error("the offered text must be sent from the click handler only")
	}
	// ▶ Run agent takes the request with it: armed only by start() (a click or Enter in this page), with the text on screen then,
	// and sent only if the bar still shows that same text, so a request posted after the click never goes without Send.
	st := strings.Index(page, "async function start(){")
	if st < 0 {
		t.Fatal("start() missing")
	}
	body := page[st:]
	body = body[:strings.Index(body[1:], "\n  function ")+1]
	arm := `autoOffer = SCRATCH && MODE !== "term" && offerText ? offerText : null;`
	if !strings.Contains(body, arm) {
		t.Error("Run agent must arm the on-screen request inside start()")
	}
	if strings.Count(page, "autoOffer = ") != strings.Count(page, "autoOffer = null")+1 || strings.Count(page, arm) != 1 {
		t.Error("autoOffer may be set to a text only in start(); everywhere else it is cleared")
	}
	if !strings.Contains(page, "if(offerText === want){ sendPrompt(want); offerHide(); }") {
		t.Error("the armed request must be sent only if the bar still shows the text it was armed with")
	}

	// The sanitiser's character class, run here: every control character but newline goes, the rest stays.
	k := strings.Index(page, "function cleanOffer(s){")
	if k < 0 {
		t.Fatal("cleanOffer missing")
	}
	fn := page[k:]
	fn = fn[:strings.Index(fn, "\n  }\n")]
	m := regexp.MustCompile(`s\.replace\(/(\[[^\]]+\])/g, ""\)`).FindStringSubmatch(fn)
	if m == nil {
		t.Fatal("cleanOffer's control-character class not found")
	}
	re := regexp.MustCompile(m[1])
	in := "fix\x1b[201~ it\r\x00\x07\t\x7f\u009b\u0085 now\n\nthen ✓"
	if got := re.ReplaceAllString(in, ""); got != "fix[201~ it now\n\nthen ✓" {
		t.Errorf("control characters not stripped: %q", got)
	}
	for _, want := range []string{`.join(" ")`, "s.slice(0, 4000)"} {
		if !strings.Contains(fn, want) {
			t.Errorf("cleanOffer lacks %q", want)
		}
	}
}

// t-f477: the page reads the ticket's own project (?cwd=): its last agent (a Copilot run in another project showed Claude Code),
// and a closed or cancelled ticket is read-only; the daemon refuses a new session for it.
func TestCockpitPageClosedReadOnly(t *testing.T) {
	bin, argvFile, _ := fakeSprint(t)
	_, base := newTestServer(t, bin)
	other := t.TempDir()
	initGitRepo(t, other)
	for id, status := range map[string]string{"t-c001": "closed", "t-c002": "cancelled", "t-c003": "open"} {
		writeTicketStatus(t, other, id, status)
		os.WriteFile(filepath.Join(other, ".tickets", id, ".cockpit-agent"), []byte("copilot\n"), 0o644)
	}
	get := func(ticket string) string {
		resp, err := http.Get(base + "/cockpit?ticket=" + ticket + "&embed=1&cwd=" + url.QueryEscape(other))
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return string(b)
	}
	for _, id := range []string{"t-c001", "t-c002"} {
		page := get(id)
		for _, want := range []string{`var READONLY = "1" === "1";`, `var AGENT = "copilot" || "claude";`} {
			if !strings.Contains(page, want) {
				t.Errorf("%s: want %s", id, want)
			}
		}
	}
	open := get("t-c003")
	for _, want := range []string{`var READONLY = "" === "1";`, `var AGENT = "copilot" || "claude";`, `Last used: Copilot CLI`} {
		if !strings.Contains(open, want) {
			t.Errorf("open ticket: want %s", want)
		}
	}
	if strings.Contains(open, "__COCKPIT_READONLY__") {
		t.Error("the read-only placeholder was not replaced")
	}
	// The daemon refuses a new session for a closed or cancelled ticket; an open one starts.
	for _, id := range []string{"t-c001", "t-c002"} {
		resp := startSessionCwd(t, base, id, other, bootTok)
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != http.StatusConflict || !strings.Contains(string(b), "is closed") {
			t.Errorf("start %s: %d %s, want 409 is closed", id, resp.StatusCode, b)
		}
	}
	if _, err := os.Stat(argvFile); err == nil {
		t.Fatal("a refused start spawned an agent")
	}
	if resp := startSessionCwd(t, base, "t-c003", other, bootTok); resp.StatusCode != http.StatusOK {
		t.Fatalf("start of an open ticket: %d", resp.StatusCode)
	}
}

// t-f477: one applyReadOnly runs at load and after every path that re-enables Start or the picker; start() itself refuses
// unless it reattaches to a session still running the closed ticket.
func TestCockpitPageReadOnlyGuards(t *testing.T) {
	b, err := webFS.ReadFile("web/cockpit.html")
	if err != nil {
		t.Fatal(err)
	}
	page := string(b)
	body := func(sig string) string {
		i := strings.Index(page, sig)
		if i < 0 {
			t.Fatalf("%s missing", sig)
		}
		f := page[i:]
		return f[:strings.Index(f, "\n  }\n")]
	}
	if !strings.Contains(body("async function start(){"), `if(READONLY && !(liveAttach && !session)) return;`) {
		t.Error("start() must refuse on a read-only page unless it reattaches")
	}
	for _, sig := range []string{"async function checkLive(){", "function unlockStart(){"} {
		if !strings.Contains(body(sig), "applyReadOnly();") {
			t.Errorf("%s must re-apply read-only", sig)
		}
	}
	if !strings.Contains(body("async function kill(){"), "unlockStart();") {
		t.Error("kill must end in unlockStart (which re-applies read-only)")
	}
	if !strings.Contains(page, `liveAttach = false; applyReadOnly();`) || !strings.Contains(page, `applyReadOnly(); checkLive(); }`) {
		t.Error("the exit frame and the page load must apply read-only")
	}
	ro := body("function applyReadOnly(){")
	for _, want := range []string{"sel.disabled = true;", "btn.disabled = !attach;", "h.textContent = RO_HINT;"} {
		if !strings.Contains(ro, want) {
			t.Errorf("applyReadOnly lacks %q", want)
		}
	}
	if !strings.Contains(page, `var RO_HINT = "Closed: read-only. Reopen the ticket to work on it.";`) {
		t.Error("read-only hint text changed")
	}
}

// t-deff: no idle timer ends a session. A ticket, a scratch and a Terminal session, each idle for two hours by
// its own clock, are all still live, and /sessions carries no idle limit for any page to count down.
func TestIdleSessionIsNeverEnded(t *testing.T) {
	bin := fakeAgentThatIgnores(t)
	term := filepath.Join(t.TempDir(), "fake-term.sh")
	if err := os.WriteFile(term, []byte("#!/bin/sh\nprintf 'READY\\n'\nexec cat\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	old := termProgram
	termProgram = func() (string, error) { return term, nil }
	t.Cleanup(func() { termProgram = old })
	root := t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	var all []*session
	for _, c := range []struct{ ticket, kind string }{{"t-ab12", "claude"}, {"s-ab13", "claude"}, {"s-ab14", "term"}} {
		se, err := s.spawn(c.ticket, root, root, c.kind)
		if err != nil {
			t.Fatalf("%s %s: %v", c.ticket, c.kind, err)
		}
		all = append(all, se)
	}
	for _, se := range all {
		waitFirstOutput(t, se)
		se.mu.Lock()
		se.lastActivity = time.Now().Add(-2 * time.Hour)
		se.mu.Unlock()
	}
	time.Sleep(500 * time.Millisecond)
	for _, se := range all {
		if se.isExited() || sessionGone(s, se.sid) {
			t.Errorf("%s (%s) idle for 2h was ended; only the user ends a session", se.ticket, se.agent)
		}
	}
	r, err := http.Get(ts.URL + "/sessions")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := io.ReadAll(r.Body)
	r.Body.Close()
	var rows []map[string]any
	if err := json.Unmarshal(raw, &rows); err != nil || len(rows) != 3 {
		t.Fatalf("want 3 rows: %v %s", err, raw)
	}
	for _, row := range rows {
		if _, ok := row["idle_limit_secs"]; ok {
			t.Errorf("idle_limit_secs is gone with the idle timer: %v", row)
		}
		if row["state"] != "idle" {
			t.Errorf("a quiet session still reads idle: %v", row)
		}
	}
}

// ── t-448b: images pasted into the desktop composer ──────────────────────────

var daemonTestPNG = []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\xf8\xff\xff?\x00\x05\xfe\x02\xfe\xa7\x9aq\xe5\x00\x00\x00\x00IEND\xaeB`\x82")

// savePastedImage puts one image in id's scratch-visuals folder under s's state dir, as the board's upload route does.
func savePastedImage(t *testing.T, s *server, id string) string {
	t.Helper()
	if err := os.Chmod(s.cfg.stateDir, 0o700); err != nil {
		t.Fatal(err)
	}
	p, err := common.SaveScratchVisual(s.cfg.stateDir, id, daemonTestPNG, 1<<20)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func sessionOf(t *testing.T, s *server, st scratchStarted) *session {
	t.Helper()
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.sessions[st.Session]
}

// Protects every explicit end (End, Save & End, Kill, idle reap, adopt all funnel through killSession): the session's pasted
// images go, another draft's stay (C5); a daemon shutdown keeps them for the sessions it offers for resume (t-d9e6).
func TestScratchVisualFolderEndsWithTheSession(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	a := startScratchSession(t, base, "s-ab12", "")
	b := startScratchSession(t, base, "s-cd34", "")
	pa := savePastedImage(t, s, "s-ab12")
	pb := savePastedImage(t, s, "s-cd34")
	if code, _ := postSession(t, base, a, "kill", `{}`); code != http.StatusNoContent && code != http.StatusOK {
		t.Fatalf("kill: %d", code)
	}
	if _, err := os.Stat(filepath.Dir(pa)); !os.IsNotExist(err) {
		t.Errorf("a killed session's images survived: %v", err)
	}
	if _, err := os.Stat(pb); err != nil {
		t.Errorf("another session's image went with it: %v", err)
	}
	s.shuttingDown.Store(true)
	s.killSession(sessionOf(t, s, b))
	if _, err := os.Stat(pb); err != nil {
		t.Errorf("a daemon shutdown removed images of a session offered for resume: %v", err)
	}
}

// Protects Continue as ticket on the main checkout: the images land in the ticket's visuals/ and its text links follow (C9).
func TestScratchVisualAdoptMovesImages(t *testing.T) {
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	root := s.cfg.projectRoot
	st := startScratchSession(t, base, "s-ab12", "")
	p := savePastedImage(t, s, "s-ab12")
	writeOpenTicket(t, root, "t-cd34")
	tk := filepath.Join(root, ".tickets", "t-cd34", "ticket.md")
	body, _ := os.ReadFile(tk)
	os.WriteFile(tk, append(body, []byte("![image 1]("+p+")\n")...), 0o644)
	if code, out := postSession(t, base, st, "adopt", `{"ticket":"t-cd34"}`); code != http.StatusOK {
		t.Fatalf("adopt: %d %s", code, out)
	}
	if b, err := os.ReadFile(filepath.Join(root, ".tickets", "t-cd34", "visuals", "image-1.png")); err != nil || !bytes.Equal(b, daemonTestPNG) {
		t.Errorf("image not in the ticket: %v", err)
	}
	if b, _ := os.ReadFile(tk); !strings.Contains(string(b), "![image 1](visuals/image-1.png)") || strings.Contains(string(b), s.cfg.stateDir) {
		t.Errorf("ticket.md links not rewritten: %s", b)
	}
	if _, err := os.Stat(filepath.Dir(p)); !os.IsNotExist(err) {
		t.Errorf("the scratch folder survived the adopt: %v", err)
	}
}

// Protects daemon start (C7): an old folder no session can resume is swept, a young one and any named in sessions.json or
// interrupted.json (the resumable sessions) stay.
func TestScratchVisualSweepAtDaemonStart(t *testing.T) {
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir()})
	age := func(id string, by time.Duration) string {
		p := filepath.Dir(savePastedImage(t, s, id))
		old := time.Now().Add(-by)
		os.Chtimes(p, old, old)
		return p
	}
	oldDraft := age("s-ab12", 48*time.Hour)
	oldInterrupted := age("s-cd34", 48*time.Hour)
	oldLive := age("s-ef56", 48*time.Hour)
	young := age("s-gh78", time.Hour)
	if err := writeSnap(filepath.Join(s.cfg.stateDir, "interrupted.json"), []snapEntry{{ID: "s-cd34", Started: time.Now()}}); err != nil {
		t.Fatal(err)
	}
	if err := writeSnap(s.snapshotPath(), []snapEntry{{ID: "s-ef56", Started: time.Now()}}); err != nil {
		t.Fatal(err)
	}
	s.sweepScratchVisuals(scratchVisualsMaxAge)
	if _, err := os.Stat(oldDraft); !os.IsNotExist(err) {
		t.Errorf("an old orphan folder was kept: %v", err)
	}
	for name, p := range map[string]string{"interrupted": oldInterrupted, "live": oldLive, "young": young} {
		if _, err := os.Stat(p); err != nil {
			t.Errorf("the %s folder was swept: %v", name, err)
		}
	}
}
