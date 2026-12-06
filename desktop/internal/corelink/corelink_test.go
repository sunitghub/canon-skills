//go:build !windows

// Unix only: the fake launchers and the fake login shell are shell scripts.

package corelink

// These tests protect the desktop app's start-up (t-2453), the path every launch takes: attach to a running board,
// or start the installed canon and wait for it. They start no real canon and touch neither port 8899 nor ~/.canon:
// stub servers on free ports, fake launcher scripts, a temp CANON_HOME.

import (
	"context"
	"encoding/hex"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

func freePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// serveVersion is a current canon board on port until the test ends: GET /api/version with 200, and GET /api/v1/hello
// proven with testKey (which testConfig writes to the config's $CANON_HOME/cockpit).
func serveVersion(t *testing.T, port int) {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Error(err) // also called from a helper goroutine, where Fatal is not allowed
		return
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/version", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte(`{}`)) })
	mux.HandleFunc("/api/v1/hello", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(helloBody(WantProtocol, "0.92.0", specProof(testKey, r.URL.Query().Get("challenge"), port))))
	})
	srv := &http.Server{Handler: mux}
	go func() { _ = srv.Serve(l) }()
	t.Cleanup(func() { _ = srv.Close() })
}

// fakeLauncher writes an executable `canon` into a temp bin dir and returns the dir.
func fakeLauncher(t *testing.T, body string) string {
	t.Helper()
	bin := t.TempDir()
	if err := os.WriteFile(filepath.Join(bin, "canon"), []byte("#!/bin/sh\n"+body), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin
}

func testConfig(t *testing.T, port int, bin string, wait time.Duration) Config {
	t.Helper()
	tmp := t.TempDir()
	keyDir := filepath.Join(tmp, "canon-home", "cockpit")
	if err := os.MkdirAll(keyDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(keyDir, "board-key"), []byte(hex.EncodeToString(testKey)+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return Config{
		Port:       port,
		Launcher:   "canon",
		AppVersion: "0.92.0",
		Env:        []string{"PATH=" + bin + ":/usr/bin:/bin", "CANON_HOME=" + filepath.Join(tmp, "canon-home"), "MARK=" + tmp},
		Dir:        tmp,
		LogPath:    filepath.Join(tmp, "launcher.log"),
		Wait:       wait,
	}
}

func TestPortFromEnv(t *testing.T) {
	for in, want := range map[string]int{"": 8899, "9100": 9100, "abc": 8899, "0": 8899, "70000": 8899, " 9101 ": 9101} {
		if got := Port(func(string) string { return in }); got != want {
			t.Errorf("CANON_COCKPIT_PORT=%q: got %d, want %d", in, got, want)
		}
	}
}

func TestEnsureAttachesWithoutRunningLauncher(t *testing.T) {
	port := freePort(t)
	serveVersion(t, port)
	bin := fakeLauncher(t, `touch "$MARK/ran"`+"\n")
	cfg := testConfig(t, port, bin, 2*time.Second)

	url, started, err := Ensure(context.Background(), cfg)
	if err != nil || started {
		t.Fatalf("attach: got started=%v err=%v", started, err)
	}
	if url != "http://127.0.0.1:"+strconv.Itoa(port)+"/desktop?app=0.92.0" { // t-ac13: the desktop page, told the app's version
		t.Fatalf("attach: url %q", url)
	}
	if _, err := os.Stat(filepath.Join(cfg.Dir, "ran")); err == nil {
		t.Fatal("attach: the launcher ran although the board answered")
	}
}

func TestEnsureStartsLauncherWithNoBrowser(t *testing.T) {
	port := freePort(t)
	// The fake launcher records its env and args, then stays up as canon does; the test plays the board once it ran.
	bin := fakeLauncher(t, `echo $$ > "$MARK/pid"; env > "$MARK/env"; echo "$@" > "$MARK/args"; pwd > "$MARK/pwd"; trap 'exit 0' TERM; sleep 30 & wait`+"\n")
	cfg := testConfig(t, port, bin, 10*time.Second)
	t.Cleanup(func() { // the launcher stays up as canon does; end it by its recorded pid
		if b, err := os.ReadFile(filepath.Join(cfg.Dir, "pid")); err == nil {
			if pid, err := strconv.Atoi(strings.TrimSpace(string(b))); err == nil {
				_ = syscall.Kill(pid, syscall.SIGTERM)
			}
		}
	})
	go func() {
		for i := 0; i < 100; i++ {
			if _, err := os.Stat(filepath.Join(cfg.Dir, "env")); err == nil {
				serveVersion(t, port)
				return
			}
			time.Sleep(50 * time.Millisecond)
		}
	}()

	url, started, err := Ensure(context.Background(), cfg)
	if err != nil || !started || !strings.HasSuffix(url, "/desktop?app=0.92.0") {
		t.Fatalf("start: url=%q started=%v err=%v", url, started, err)
	}
	env, _ := os.ReadFile(filepath.Join(cfg.Dir, "env"))
	for _, want := range []string{"CANON_NO_BROWSER=1", "CANON_BOARD_WAIT_SECS=10", "CANON_HOME=" + filepath.Join(cfg.Dir, "canon-home")} {
		if !strings.Contains(string(env), want+"\n") {
			t.Errorf("start: launcher env lacks %s:\n%s", want, env)
		}
	}
	if args, _ := os.ReadFile(filepath.Join(cfg.Dir, "args")); strings.TrimSpace(string(args)) != strconv.Itoa(port) {
		t.Errorf("start: launcher args %q, want the port", args)
	}
	if pwd, _ := os.ReadFile(filepath.Join(cfg.Dir, "pwd")); !samePath(strings.TrimSpace(string(pwd)), cfg.Dir) {
		t.Errorf("start: launcher ran in %q, want %q", pwd, cfg.Dir)
	}
}

func TestEnsureMissingLauncher(t *testing.T) {
	cfg := testConfig(t, freePort(t), t.TempDir(), time.Second)
	_, _, err := Ensure(context.Background(), cfg)
	var se *StartError
	if !errors.As(err, &se) || se.Command != "canon" || !strings.Contains(se.Reason, "not found") {
		t.Fatalf("missing launcher: got %#v", err)
	}
}

func TestEnsureLauncherExitsEarly(t *testing.T) {
	bin := fakeLauncher(t, "echo 'canon: the board exited before it was ready'\nexit 1\n")
	cfg := testConfig(t, freePort(t), bin, 5*time.Second)
	_, _, err := Ensure(context.Background(), cfg)
	var se *StartError
	if !errors.As(err, &se) || !strings.Contains(se.Reason, "exited") || !strings.Contains(se.Tail, "exited before it was ready") {
		t.Fatalf("early exit: got %#v", err)
	}
	if !strings.Contains(se.Command, filepath.Join(bin, "canon")) {
		t.Errorf("early exit: command %q does not name the launcher", se.Command)
	}
}

// canon's single-instance path exits 0 when another start already serves the port: the app must still check that board,
// not load whatever answers (t-84b7).
func TestEnsureChecksTheBoardWhenTheLauncherExitsBecauseOneServes(t *testing.T) {
	port := freePort(t)
	l, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Fatal(err)
	}
	var probes atomic.Int32
	mux := http.NewServeMux()
	mux.HandleFunc("/api/version", func(w http.ResponseWriter, _ *http.Request) {
		if probes.Add(1) == 1 { // Ensure's first look finds no board, so it runs the launcher
			w.WriteHeader(http.StatusServiceUnavailable)
		}
	})
	mux.HandleFunc("/api/v1/hello", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(helloBody(WantProtocol, "0.92.0", "00")))
	})
	srv := &http.Server{Handler: mux}
	go func() { _ = srv.Serve(l) }()
	t.Cleanup(func() { _ = srv.Close() })

	cfg := testConfig(t, port, fakeLauncher(t, "exit 0\n"), 5*time.Second)
	url, started, err := Ensure(context.Background(), cfg)
	var se *StartError
	if url != "" || !started || !errors.As(err, &se) || !strings.Contains(se.Title, "could not be confirmed") {
		t.Fatalf("launcher exited, unproven board: url %q started %v err %#v", url, started, err)
	}
}

func TestEnsureTimeoutNamesCommandAndStopsLauncher(t *testing.T) {
	bin := fakeLauncher(t, `echo $$ > "$MARK/pid"; echo 'starting the board'; trap 'exit 0' TERM; sleep 30 & wait`+"\n")
	cfg := testConfig(t, freePort(t), bin, time.Second)
	_, _, err := Ensure(context.Background(), cfg)
	var se *StartError
	if !errors.As(err, &se) || !strings.Contains(se.Reason, "did not answer") || !strings.Contains(se.Tail, "starting the board") {
		t.Fatalf("timeout: got %#v", err)
	}
	if !strings.Contains(se.Command, filepath.Join(bin, "canon")+" "+strconv.Itoa(cfg.Port)) {
		t.Errorf("timeout: command %q does not name the launcher and port", se.Command)
	}
	b, _ := os.ReadFile(filepath.Join(cfg.Dir, "pid"))
	pid, perr := strconv.Atoi(strings.TrimSpace(string(b)))
	if perr != nil {
		t.Fatalf("timeout: launcher pid %q", b)
	}
	if syscall.Kill(pid, 0) == nil {
		_ = syscall.Kill(pid, syscall.SIGKILL) // the recorded pid only
		t.Fatalf("timeout: launcher %d still running after Ensure gave up", pid)
	}
}

// Protects the tray's Stop canon item: it runs `canon stop --force` (the app's own question is the consent) for the app's own
// port and reports a failure with its output.
func TestStopRunsCanonStopForThePort(t *testing.T) {
	bin := fakeLauncher(t, `echo "$@" > "$MARK/args"; echo "$CANON_COCKPIT_PORT" > "$MARK/port"; echo 'Stopped the Cockpit.'`+"\n")
	cfg := testConfig(t, 9123, bin, time.Second)
	cfg.Env = append(cfg.Env, "CANON_COCKPIT_PORT=8899") // the login env's port must not win over the app's
	out, err := Stop(context.Background(), cfg)
	if err != nil || out != "Stopped the Cockpit." {
		t.Fatalf("stop: out=%q err=%v", out, err)
	}
	if b, _ := os.ReadFile(filepath.Join(cfg.Dir, "args")); strings.TrimSpace(string(b)) != "stop --force" {
		t.Errorf("stop: launcher args %q, want stop --force", b)
	}
	if b, _ := os.ReadFile(filepath.Join(cfg.Dir, "port")); strings.TrimSpace(string(b)) != "9123" {
		t.Errorf("stop: CANON_COCKPIT_PORT %q, want the app's port 9123", b)
	}
}

func TestStopReportsFailure(t *testing.T) {
	bin := fakeLauncher(t, "echo 'The board on port 9124 does not support canon stop' >&2\nexit 1\n")
	_, err := Stop(context.Background(), testConfig(t, 9124, bin, time.Second))
	var se *StartError
	if !errors.As(err, &se) || !strings.Contains(se.Command, "canon stop") || !strings.Contains(se.Tail, "does not support canon stop") {
		t.Fatalf("stop failure: got %#v", err)
	}
	if _, err := Stop(context.Background(), testConfig(t, 9124, t.TempDir(), time.Second)); !errors.As(err, &se) || !strings.Contains(se.Reason, "not found") {
		t.Fatalf("stop, no launcher: got %#v", err)
	}
}

func TestLoginEnvReadsInteractiveLoginShell(t *testing.T) {
	dir := t.TempDir()
	shell := filepath.Join(dir, "fakesh")
	// An interactive login shell: rc-file noise before and after the env listing must not leak into the env.
	script := "#!/bin/sh\n[ \"$1 $2 $3\" = '-l -i -c' ] || exit 7\necho 'NOISE=from-rc'\n" +
		"PATH=/login/bin:/usr/bin CANON_FAKE=1 /bin/sh -c \"$4\"\necho 'TRAILER=from-rc'\n"
	if err := os.WriteFile(shell, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SHELL", shell)
	env := LoginEnv()
	if got := envValue(env, "PATH"); got != "/login/bin:/usr/bin" {
		t.Fatalf("login env PATH = %q", got)
	}
	if envValue(env, "CANON_FAKE") != "1" {
		t.Fatalf("login env lacks the shell's variables: %v", env)
	}
	if envValue(env, "NOISE") != "" || envValue(env, "TRAILER") != "" {
		t.Fatalf("rc-file output leaked into the env: %v", env)
	}
}

func samePath(a, b string) bool {
	ra, _ := filepath.EvalSymlinks(a)
	rb, _ := filepath.EvalSymlinks(b)
	return ra == rb
}

// t-ac13: the window opens core's desktop page and passes the app's version, escaped, because only the app knows it.
func TestWindowURLIsTheDesktopPageWithTheAppVersion(t *testing.T) {
	if got, want := WindowURL(8899, "0.91.41-3a2b1c4-dirty"), "http://127.0.0.1:8899/desktop?app=0.91.41-3a2b1c4-dirty"; got != want {
		t.Errorf("WindowURL = %q, want %q", got, want)
	}
	if got := WindowURL(8899, "a&b=c d"); got != "http://127.0.0.1:8899/desktop?app=a%26b%3Dc+d" {
		t.Errorf("WindowURL did not escape the version: %q", got)
	}
}
