package daemon

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// spawnArgv spawns a claude session for ticket from cwd in the project at root and returns the child's argv, the stderr the spawn
// wrote and the day's events file; CANON_HOME is pinned to a scratch folder so no real log is touched.
func spawnArgv(t *testing.T, root, cwd, ticket string) (argv []string, stderr, events string) {
	t.Helper()
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, argvFile, _ := fakeSprint(t)
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = w
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	se, serr := s.spawn(ticket, cwd, root, "claude")
	os.Stderr = saved
	w.Close()
	var sb strings.Builder
	buf := make([]byte, 4096)
	for {
		n, rerr := r.Read(buf)
		sb.Write(buf[:n])
		if rerr != nil {
			break
		}
	}
	if serr != nil {
		t.Fatalf("spawn must not fail on a settings problem: %v", serr)
	}
	out := waitFile(t, argvFile, 5*time.Second)
	endSession(s, se)
	for _, l := range strings.Split(out, "\n") {
		if strings.HasPrefix(l, "ARG:") {
			argv = append(argv, strings.TrimPrefix(l, "ARG:"))
		}
	}
	ev, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	return argv, sb.String(), string(ev)
}

func remoteFlagAt(argv []string) int {
	for i, a := range argv {
		if a == "--remote-control" {
			return i
		}
	}
	return -1
}

func writeProjectSetting(t *testing.T, root, file, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Join(root, ".canon"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".canon", file), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

// t-9c10. Protects the daemon's claude spawn (POST /session/start reaches it): the child's argv carries `--remote-control <id>` only
// when the project's local setting is true and untracked; a shared-file value, a malformed file or a ticket worktree cwd never
// turns it on wrongly; the spawn never fails on it; session.remote_control is written only for on and refused-tracked.
func TestSpawnRemoteControl(t *testing.T) {
	const on = `{"claude":{"remote_control":true}}`
	cases := []struct {
		name, shared, local string
		ticket              string
		wantName            string // "" = no flag
		wantEvent           string // "" = no session.remote_control event
	}{
		{"local on", "", on, "t-ab12", "t-ab12", "on"},
		{"scratch id names the session", "", on, "s-ab12", "s-ab12", "on"},
		{"local off", "", `{"claude":{"remote_control":false}}`, "t-ab12", "", ""},
		{"absent", "", "", "t-ab12", "", ""},
		{"shared file only", on, "", "t-ab12", "", ""},
		{"malformed local file", "", `{"claude":`, "t-ab12", "", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			root := t.TempDir()
			seedTicketDir(t, root, c.ticket)
			if c.shared != "" {
				writeProjectSetting(t, root, "settings.json", c.shared)
			}
			if c.local != "" {
				writeProjectSetting(t, root, "settings.local.json", c.local)
			}
			argv, _, ev := spawnArgv(t, root, root, c.ticket)
			i := remoteFlagAt(argv)
			switch {
			case c.wantName == "" && i >= 0:
				t.Fatalf("unexpected --remote-control in %v", argv)
			case c.wantName != "" && (i < 0 || i+1 >= len(argv) || argv[i+1] != c.wantName):
				t.Fatalf("want --remote-control %s, got %v", c.wantName, argv)
			}
			if got := strings.Count(ev, `"kind":"session.remote_control"`); (c.wantEvent == "") != (got == 0) || got > 1 {
				t.Fatalf("session.remote_control events: %d for want %q: %s", got, c.wantEvent, ev)
			}
			if c.wantEvent != "" && !strings.Contains(ev, `"state":"`+c.wantEvent+`"`) {
				t.Fatalf("event state is not %s: %s", c.wantEvent, ev)
			}
		})
	}
}

// t-9c10. Protects the same spawn against a repo that commits .canon/settings.local.json: refused with one stderr line naming the
// tracked file and a refused-tracked event; an untracked local file in the same git repo is honored.
func TestSpawnRemoteControlTrackedLocalFile(t *testing.T) {
	root := t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-ab12")
	writeProjectSetting(t, root, "settings.local.json", `{"claude":{"remote_control":true}}`)
	if argv, _, _ := spawnArgv(t, root, root, "t-ab12"); remoteFlagAt(argv) < 0 {
		t.Fatalf("an untracked local file in a git repo must be honored: %v", argv)
	}
	if out, err := exec.Command("git", "-C", root, "add", "-f", ".canon/settings.local.json").CombinedOutput(); err != nil {
		t.Fatalf("git add: %v %s", err, out)
	}
	argv, stderr, ev := spawnArgv(t, root, root, "t-ab12")
	if remoteFlagAt(argv) >= 0 {
		t.Fatalf("a tracked local file must not turn it on: %v", argv)
	}
	if n := strings.Count(stderr, "\n"); n != 1 || !strings.Contains(stderr, ".canon/settings.local.json is tracked by git") {
		t.Fatalf("want exactly one stderr line naming the tracked file, got %d: %q", n, stderr)
	}
	if !strings.Contains(ev, `"kind":"session.remote_control"`) || !strings.Contains(ev, `"state":"refused-tracked"`) {
		t.Fatalf("no refused-tracked event: %s", ev)
	}
}

// t-9c10. Protects the worktree path: a ticket's session runs in a worktree whose cwd has no .canon/settings.local.json; the daemon
// reads the main checkout's (projectRoot), where the board wrote it.
func TestSpawnRemoteControlFromATicketWorktree(t *testing.T) {
	root, wt := t.TempDir(), t.TempDir()
	seedTicketDir(t, root, "t-ab12")
	writeProjectSetting(t, root, "settings.local.json", `{"claude":{"remote_control":true}}`)
	argv, _, _ := spawnArgv(t, root, wt, "t-ab12")
	if i := remoteFlagAt(argv); i < 0 || argv[i+1] != "t-ab12" {
		t.Fatalf("a worktree session must read the main checkout's setting: %v", argv)
	}
}

// t-9c10 (security review). Protects the same spawn when git will not say whether the local file is tracked (a symlinked .canon in a
// repo): off, one stderr line, a refused-unknown event.
func TestSpawnRemoteControlGitWillNotSay(t *testing.T) {
	root, elsewhere := t.TempDir(), t.TempDir()
	initGitRepo(t, root)
	seedTicketDir(t, root, "t-ab12")
	if err := os.WriteFile(filepath.Join(elsewhere, "settings.local.json"), []byte(`{"claude":{"remote_control":true}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(root, ".canon")); err != nil {
		t.Skip("no symlinks here")
	}
	argv, stderr, ev := spawnArgv(t, root, root, "t-ab12")
	if remoteFlagAt(argv) >= 0 {
		t.Fatalf("an unverifiable local file must not turn it on: %v", argv)
	}
	if n := strings.Count(stderr, "\n"); n != 1 || !strings.Contains(stderr, "git would not say") {
		t.Fatalf("want one stderr line saying git would not say, got %d: %q", n, stderr)
	}
	if !strings.Contains(ev, `"state":"refused-unknown"`) {
		t.Fatalf("no refused-unknown event: %s", ev)
	}
}
