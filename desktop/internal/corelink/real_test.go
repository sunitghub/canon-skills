//go:build !windows

package corelink

// Protects the attach path against real core (t-84b7): canon-go's board, built from this checkout, must pass the app's check.
// Its two env cases pin KeyDir (the app's copy of core's key-folder rule; desktop/ cannot import core) to the board's real one.
// Hermetic: a free port, and HOME, TMPDIR, CANON_HOME and every state folder in t.TempDir(); it stops only the pid it started
// and never touches port 8899 or the user's ~/.canon.

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"testing"
	"time"
)

func buildCanonGo(t *testing.T) string {
	t.Helper()
	src, err := filepath.Abs(filepath.Join("..", "..", "..", "tools", "canon-go"))
	if err != nil {
		t.Fatal(err)
	}
	bin := filepath.Join(t.TempDir(), "canon-go")
	cmd := exec.Command("go", "build", "-o", bin, "./cmd/canon-go")
	cmd.Dir = src
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build canon-go: %v\n%s", err, out)
	}
	return bin
}

func TestRealCorePassesTheCheck(t *testing.T) {
	if testing.Short() {
		t.Skip("builds and starts canon-go")
	}
	bin := buildCanonGo(t)
	cases := map[string]func(tmp string) []string{
		"CANON_HOME":    func(tmp string) []string { return []string{"CANON_HOME=" + filepath.Join(tmp, "canon-home")} },
		"HOME's .canon": func(string) []string { return nil },
	}
	for name, extra := range cases {
		t.Run(name, func(t *testing.T) {
			tmp := t.TempDir()
			home, proj := filepath.Join(tmp, "home"), filepath.Join(tmp, "proj")
			os.MkdirAll(home, 0o700)
			os.MkdirAll(filepath.Join(proj, ".tickets"), 0o755)
			env := append([]string{
				"PATH=" + os.Getenv("PATH"), "HOME=" + home, "TMPDIR=" + tmp, "XDG_RUNTIME_DIR=" + filepath.Join(tmp, "run"),
				"SPRINT_CHECK_ROOT=" + proj, "SPRINT_CHECK_NO_BROWSER=1", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null",
			}, extra(tmp)...)
			port := freePort(t)
			cmd := exec.Command(bin, "board", strconv.Itoa(port))
			cmd.Dir, cmd.Env = proj, env
			cmd.Stdout, cmd.Stderr = os.Stderr, os.Stderr
			if err := cmd.Start(); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
			deadline := time.Now().Add(20 * time.Second)
			for !Up(port) {
				if time.Now().After(deadline) {
					t.Fatalf("the board did not answer on port %d", port)
				}
				time.Sleep(100 * time.Millisecond)
			}
			r := Check(context.Background(), port, env)
			if r.Verdict != OK || r.Hello == nil || r.Hello.Port != port || r.Hello.PID != cmd.Process.Pid {
				t.Fatalf("verdict %v reason %q dir %s hello %+v", r.Verdict, r.Reason, r.KeyDir, r.Hello)
			}
			if name == "HOME's .canon" {
				if want := filepath.Join(home, ".canon", "cockpit"); r.KeyDir != want {
					t.Errorf("key folder %s, want %s", r.KeyDir, want)
				}
			}
			if _, err := os.Stat(filepath.Join(r.KeyDir, "board-key")); err != nil {
				t.Errorf("no key where the app looked: %v", err)
			}
		})
	}
}
