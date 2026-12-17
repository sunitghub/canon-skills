package daemon

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"
)

// t-15e9: the stage switch types `/model <m>`, which Claude Code saves as the user's default. These tests protect the one user file the
// Cockpit daemon rewrites (<CLAUDE_CONFIG_DIR>/settings.json): what it puts back, and every case where it must leave the file alone.

// claudeSaves is what Claude Code does to settings.json for a typed /model (probed live 2026-12-17: the alias as typed, same layout).
func claudeSaves(t *testing.T, path, from, to string) {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(b), from) {
		t.Fatalf("%q not in %q", from, b)
	}
	if err := os.WriteFile(path, []byte(strings.Replace(string(b), from, to, 1)), 0o600); err != nil {
		t.Fatal(err)
	}
}

func readFileT(t *testing.T, p string) string {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Protects the Cockpit daemon's restore of the user's default model: the bytes outside `model` survive, whatever the layout.
func TestModelDefaultFileEdits(t *testing.T) {
	cases := []struct{ name, orig, after, want string }{
		{"present", "{\n  \"env\": {\"A\": 1},\n  \"model\": \"sonnet\",\n  \"z\": [1, 2]\n}\n", "{\n  \"env\": {\"A\": 1},\n  \"model\": \"haiku\",\n  \"z\": [1, 2]\n}\n", ""},
		{"present, CRLF, no trailing newline", "{\r\n  \"model\": \"sonnet\",\r\n  \"a\": 1\r\n}", "{\r\n  \"model\": \"haiku\",\r\n  \"a\": 1\r\n}", ""},
		{"absent, saved last", "{\n  \"a\": 1\n}\n", "{\n  \"a\": 1,\n  \"model\": \"haiku\"\n}\n", ""},
		{"absent, saved first", "{\n  \"a\": 1\n}\n", "{\n  \"model\": \"haiku\",\n  \"a\": 1\n}\n", ""},
		{"absent, saved in the middle", `{"a":1,"b":2}`, `{"a":1,"model":"haiku","b":2}`, ""},
		{"absent, the only member", "{}\n", "{\n  \"model\": \"haiku\"\n}\n", "{\n  \n}\n"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "settings.json")
			if err := os.WriteFile(path, []byte(c.orig), 0o600); err != nil {
				t.Fatal(err)
			}
			snap, why := snapshotModelDefault(path, "haiku")
			if snap == nil || why != "" {
				t.Fatalf("snapshot = %v, %q", snap, why)
			}
			if out, _, changed := snap.putBack("haiku"); out != "waiting" || changed || readFileT(t, path) != c.orig {
				t.Fatalf("before Claude Code saved: %q changed=%v file %q", out, changed, readFileT(t, path))
			}
			if err := os.WriteFile(path, []byte(c.after), 0o600); err != nil {
				t.Fatal(err)
			}
			if out, reason, _ := snap.putBack("haiku"); out != "restored" {
				t.Fatalf("putBack = %q %q", out, reason)
			}
			want := c.want
			if want == "" {
				want = c.orig
			}
			if got := readFileT(t, path); got != want {
				t.Errorf("restored %q, want %q", got, want)
			}
			if fi, _ := os.Stat(path); fi.Mode().Perm() != 0o600 {
				t.Errorf("mode %v, want 0600", fi.Mode().Perm())
			}
		})
	}
}

// A symlinked settings.json stays a symlink to the same target, and the target is what changes.
func TestModelDefaultSymlinkSurvives(t *testing.T) {
	dir := t.TempDir()
	target := filepath.Join(dir, "dotfiles", "claude-settings.json")
	if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
		t.Fatal(err)
	}
	orig := "{\n  \"model\": \"opus\",\n  \"a\": 1\n}\n"
	if err := os.WriteFile(target, []byte(orig), 0o640); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "home", "settings.json")
	if err := os.MkdirAll(filepath.Dir(link), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, link); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	snap, why := snapshotModelDefault(link, "haiku")
	if snap == nil || why != "" {
		t.Fatalf("snapshot = %v, %q", snap, why)
	}
	claudeSaves(t, link, `"opus"`, `"haiku"`)
	if out, reason, _ := snap.putBack("haiku"); out != "restored" {
		t.Fatalf("putBack = %q %q", out, reason)
	}
	if fi, err := os.Lstat(link); err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatalf("settings.json is no longer a symlink: %v %v", fi, err)
	}
	if got, _ := os.Readlink(link); got != target {
		t.Errorf("link now points at %q, want %q", got, target)
	}
	if got := readFileT(t, target); got != orig {
		t.Errorf("target %q, want %q", got, orig)
	}
	if fi, _ := os.Stat(target); fi.Mode().Perm() != 0o640 {
		t.Errorf("target mode %v, want 0640", fi.Mode().Perm())
	}
}

// Break-it: what must never be rewritten. A value the person set meanwhile, a file that is not one JSON object, a file that is too big,
// a folder or a dangling link at the path.
func TestModelDefaultLeavesWhatItDidNotCause(t *testing.T) {
	t.Run("another value is left alone", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "settings.json")
		orig := "{\"model\": \"sonnet\"}\n"
		os.WriteFile(path, []byte(orig), 0o600)
		snap, _ := snapshotModelDefault(path, "haiku")
		claudeSaves(t, path, `"sonnet"`, `"opus"`) // the person's own /model in another session
		if out, _, changed := snap.putBack("haiku"); out != "waiting" || !changed || readFileT(t, path) != "{\"model\": \"opus\"}\n" {
			t.Fatalf("putBack = %q changed=%v file %q", out, changed, readFileT(t, path))
		}
	})
	refusals := []struct{ name, body, reason string }{
		{"not JSON", "{ \"model\": ", "not_json_object"},
		{"an array", "[]", "not_json_object"},
		{"trailing data", "{\"a\": 1} x", "trailing_data"},
		{"a second object", "{\"a\": 1}{}", "trailing_data"},
		{"duplicate model", "{\"model\": \"a\", \"model\": \"b\"}", "duplicate_key"},
		{"over 1 MiB", "{\"a\": \"" + strings.Repeat("x", 2<<20) + "\"}", "too_big"},
	}
	for _, c := range refusals {
		t.Run(c.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "settings.json")
			os.WriteFile(path, []byte(c.body), 0o600)
			if snap, why := snapshotModelDefault(path, "haiku"); snap != nil || why != c.reason {
				t.Fatalf("snapshot = %v, %q, want nil, %q", snap, why, c.reason)
			}
			if readFileT(t, path) != c.body {
				t.Error("the refused file changed")
			}
		})
	}
	t.Run("the file turns invalid before the restore", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "settings.json")
		os.WriteFile(path, []byte("{\"model\": \"sonnet\"}\n"), 0o600)
		snap, _ := snapshotModelDefault(path, "haiku")
		os.WriteFile(path, []byte("{\"model\": \"haiku\"} trailing"), 0o600)
		if out, reason, _ := snap.putBack("haiku"); out != "failed" || reason != "trailing_data" || readFileT(t, path) != "{\"model\": \"haiku\"} trailing" {
			t.Fatalf("putBack = %q %q file %q", out, reason, readFileT(t, path))
		}
	})
	t.Run("a folder at the path", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "settings.json")
		os.Mkdir(path, 0o755)
		if snap, why := snapshotModelDefault(path, "haiku"); snap != nil || why != "not_regular" {
			t.Fatalf("snapshot = %v, %q", snap, why)
		}
	})
	t.Run("a dangling link", func(t *testing.T) {
		dir := t.TempDir()
		path := filepath.Join(dir, "settings.json")
		if err := os.Symlink(filepath.Join(dir, "gone.json"), path); err != nil {
			t.Skip("symlinks unavailable:", err)
		}
		if snap, why := snapshotModelDefault(path, "haiku"); snap != nil || why != "unreadable" {
			t.Fatalf("snapshot = %v, %q", snap, why)
		}
		if _, err := os.Stat(filepath.Join(dir, "gone.json")); err == nil {
			t.Error("the dangling target was created")
		}
	})
	t.Run("no file, or the typed model already the default: nothing to put back", func(t *testing.T) {
		path := filepath.Join(t.TempDir(), "settings.json")
		if snap, why := snapshotModelDefault(path, "haiku"); snap != nil || why != "" {
			t.Fatalf("missing file: %v, %q", snap, why)
		}
		if _, err := os.Stat(path); err == nil {
			t.Error("a missing settings.json was created")
		}
		os.WriteFile(path, []byte("{\"model\": \"haiku\"}\n"), 0o600)
		if snap, why := snapshotModelDefault(path, "haiku"); snap != nil || why != "" {
			t.Fatalf("same value: %v, %q", snap, why)
		}
	})
}

// modelDefaultEvents is the model.default events today as "outcome reason".
func modelDefaultEvents(t *testing.T) []string {
	t.Helper()
	var out []string
	for _, l := range strings.Split(todaysEvents(t), "\n") {
		if !strings.Contains(l, `"kind":"model.default"`) {
			continue
		}
		s := ""
		for _, k := range []string{"outcome", "reason"} {
			if i := strings.Index(l, `"`+k+`":"`); i >= 0 {
				v := l[i+len(k)+4:]
				s += " " + v[:strings.Index(v, `"`)]
			}
		}
		out = append(out, strings.TrimSpace(s))
	}
	return out
}

func pinRestore(t *testing.T, wait time.Duration) string {
	t.Helper()
	cfg := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", cfg)
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 3*time.Second)
	ow, op := restoreWait, restorePoll
	restoreWait, restorePoll = wait, 20*time.Millisecond
	t.Cleanup(func() { restoreWait, restorePoll = ow, op })
	return filepath.Join(cfg, "settings.json")
}

const switchTier = "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus"

// Protects the Build switch end to end: the typed `/model sonnet` is saved by Claude Code (simulated 2.5 s later), the continue line is
// not held up by the restore, and the user's own default comes back with one model.default event.
func TestModelDefaultRestoredByTheSwitch(t *testing.T) {
	path := pinRestore(t, 5*time.Second)
	orig := "{\n  \"model\": \"opus\",\n  \"effortLevel\": \"high\"\n}\n"
	os.WriteFile(path, []byte(orig), 0o600)
	s, se, _ := buildSwitchSession(t, switchTier)
	go func() {
		waitTyped(se, "/model sonnet")
		time.Sleep(2500 * time.Millisecond) // after the continue line (the switch pauses 1 s after /model)
		claudeSaves(t, path, `"opus"`, `"sonnet"`)
	}()
	atPrompt(s, se)
	if se.stage != "build" || !strings.Contains(waitTyped(se, "continue the build"), "continue the build") {
		t.Fatalf("the switch did not finish (stage %q)", se.stage)
	}
	if got := modelDefaultEvents(t); len(got) != 0 {
		t.Fatalf("restore recorded before Claude Code saved: %q", got)
	}
	waitEvent(t, se.sid, "model.default", map[string]string{"outcome": "restored"})
	if got := readFileT(t, path); got != orig {
		t.Errorf("settings.json %q, want %q", got, orig)
	}
}

// The restore reports what it could not do, and never writes then: nothing saved in time, or a value that is not the typed one.
func TestModelDefaultRestoreFailuresAreRecorded(t *testing.T) {
	for _, c := range []struct{ name, writes, want string }{
		{"not saved", "", "restore_failed not_saved"},
		{"changed elsewhere", `"haiku"`, "restore_failed changed_elsewhere"},
	} {
		t.Run(c.name, func(t *testing.T) {
			path := pinRestore(t, 400*time.Millisecond)
			orig := "{\"model\": \"opus\"}\n"
			os.WriteFile(path, []byte(orig), 0o600)
			after := orig
			s, se, _ := buildSwitchSession(t, switchTier)
			if c.writes != "" {
				after = strings.Replace(orig, `"opus"`, c.writes, 1) // the person's own /model, not the typed sonnet
				go func() { waitTyped(se, "/model sonnet"); os.WriteFile(path, []byte(after), 0o600) }()
			}
			atPrompt(s, se)
			waitEvent(t, se.sid, "model.default", map[string]string{"outcome": "restore_failed"})
			if got := modelDefaultEvents(t); len(got) != 1 || got[0] != c.want {
				t.Fatalf("events %q, want [%q]", got, c.want)
			}
			if got := readFileT(t, path); got != after {
				t.Errorf("settings.json %q, want it untouched %q", got, after)
			}
		})
	}
}

// A copilot session's /model never saves a Claude Code default: the file is not read, so no restore is ever attempted or recorded.
func TestModelDefaultNotTouchedForCopilot(t *testing.T) {
	path := pinRestore(t, 300*time.Millisecond)
	orig := "{\"model\": \"opus\"}\n"
	os.WriteFile(path, []byte(orig), 0o600)
	s, se, _, _ := buildSwitchSessionAs(t, switchTier, "copilot")
	atPrompt(s, se)
	waitTyped(se, "continue the build")
	time.Sleep(700 * time.Millisecond) // longer than restoreWait: a restore would have said something by now
	if got := modelDefaultEvents(t); len(got) != 0 || readFileT(t, path) != orig {
		t.Fatalf("copilot switch: model.default events %q, file %q", got, readFileT(t, path))
	}
}

// P-112: a session waits for the lock BEFORE its at-rest check, so one that waited behind another's restore and is no longer at rest
// types nothing (a lock taken after the check would type into a working agent).
func TestModelDefaultLockComesBeforeTheRestCheck(t *testing.T) {
	pinRestore(t, time.Second)
	s, se, _ := buildSwitchSession(t, switchTier)
	modelDefaultMu.Lock() // another session's restore is in flight
	se.setStatus("awaiting-input")
	var wg sync.WaitGroup
	wg.Add(1)
	go func() { defer wg.Done(); s.switchStage(se) }()
	time.Sleep(500 * time.Millisecond) // past restQuiet: it would be at rest now, if it were checked now
	se.setStatus("running")            // the agent starts working while the session waits
	modelDefaultMu.Unlock()
	wg.Wait()
	if out := typedAfter(se); strings.Contains(out, "/model") {
		t.Fatalf("typed into a working session after waiting for the lock: %q", out)
	}
	if got := buildSwitchEvents(os.Getenv("CANON_HOME")); len(got) != 1 || !strings.HasPrefix(got[0], "model not_at_rest reason=status:running") {
		t.Fatalf("events %q, want one model not_at_rest status:running", got)
	}
}

// claudeSetsModel is Claude Code saving a typed /model whatever the file held before.
func claudeSetsModel(t *testing.T, path, typed string) {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, modelValueRe.ReplaceAll(b, []byte(`${1}"`+typed+`"`)), 0o600); err != nil {
		t.Fatal(err)
	}
}

var modelValueRe = regexp.MustCompile(`("model":\s*)"[^"]*"`)

// A settings.json the daemon cannot edit safely never stops the switch: the continue line goes in, the refusal is recorded once, and the
// file is left as it was.
func TestModelDefaultRefusedFileStillSwitches(t *testing.T) {
	path := pinRestore(t, time.Second)
	orig := "{ \"model\": "
	os.WriteFile(path, []byte(orig), 0o600)
	s, se, _ := buildSwitchSession(t, switchTier)
	atPrompt(s, se)
	if out := waitTyped(se, "continue the build"); !strings.Contains(out, "continue the build") || se.stage != "build" {
		t.Fatalf("the switch stopped on an unreadable settings.json (stage %q): %q", se.stage, out)
	}
	waitEvent(t, se.sid, "model.default", map[string]string{"outcome": "restore_failed"})
	if got := modelDefaultEvents(t); len(got) != 1 || got[0] != "restore_failed not_json_object" || readFileT(t, path) != orig {
		t.Fatalf("events %q file %q", got, readFileT(t, path))
	}
}

// The restore goroutine ends with its session (and so frees the lock): killed while it still waits for Claude Code's write, it takes one last
// look, records not_saved and exits well inside restoreWait.
func TestModelDefaultEndsWithTheSession(t *testing.T) {
	path := pinRestore(t, 30*time.Second)
	os.WriteFile(path, []byte("{\"model\": \"opus\"}\n"), 0o600)
	s, se, _ := buildSwitchSession(t, switchTier)
	atPrompt(s, se)
	killAllSessions(s)
	waitEvent(t, se.sid, "model.default", map[string]string{"outcome": "restore_failed", "reason": "not_saved"})
	ended := make(chan struct{})
	go func() { se.bg.Wait(); close(ended) }()
	select {
	case <-ended:
	case <-time.After(3 * time.Second):
		t.Fatal("the restore goroutine outlived its session")
	}
	if !modelDefaultMu.TryLock() {
		t.Fatal("the lock is still held after the session ended")
	}
	modelDefaultMu.Unlock()
}

// Two sessions switching one after the other restore the user's original value: the second snapshots only after the first's restore, even
// though the first's save is already on disk (a snapshot taken between them would hand back the first session's model).
func TestModelDefaultTwoSessionsRestoreTheOriginal(t *testing.T) {
	path := pinRestore(t, 5*time.Second)
	restorePoll = time.Second // the first restore lags its save, so the second session reaches the lock in between
	orig := "{\n  \"model\": \"opus\"\n}\n"
	os.WriteFile(path, []byte(orig), 0o600)
	sA, seA, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet")
	sB, seB, _ := buildSwitchSession(t, "Tier: normal | Plan model: sonnet | Build model: haiku")
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { // Claude Code A saves its typed model, then B's turn ends
		defer wg.Done()
		waitTyped(seA, "/model sonnet")
		time.Sleep(300 * time.Millisecond)
		claudeSetsModel(t, path, "sonnet")
		time.Sleep(50 * time.Millisecond)
		atPrompt(sB, seB)
	}()
	go func() {
		defer wg.Done()
		waitTyped(seB, "/model haiku")
		time.Sleep(300 * time.Millisecond)
		claudeSetsModel(t, path, "haiku")
	}()
	atPrompt(sA, seA)
	wg.Wait()
	waitEvent(t, seA.sid, "model.default", map[string]string{"outcome": "restored"})
	waitEvent(t, seB.sid, "model.default", map[string]string{"outcome": "restored"})
	if got := readFileT(t, path); got != orig {
		t.Errorf("settings.json %q, want the original %q", got, orig)
	}
}

// A session still waiting for quiet never holds the lock: another session's switch is not stalled behind it.
func TestModelDefaultBusySessionDoesNotHoldTheLock(t *testing.T) {
	pinRestore(t, time.Second)
	restQuietWait(t, 500*time.Millisecond, 1500*time.Millisecond)
	s, se, _ := buildSwitchSession(t, switchTier)
	se.setStatus("awaiting-input")
	stop := make(chan struct{})
	t.Cleanup(func() { close(stop) })
	go func() { // output every 50 ms: never quiet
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
	done := make(chan struct{})
	go func() { s.switchStage(se); close(done) }()
	time.Sleep(700 * time.Millisecond)
	if !modelDefaultMu.TryLock() {
		t.Fatal("a session waiting for quiet holds the daemon-wide lock")
	}
	modelDefaultMu.Unlock()
	<-done
	if got := buildSwitchEvents(os.Getenv("CANON_HOME")); len(got) != 1 || !strings.HasPrefix(got[0], "model not_at_rest reason=not_quiet") {
		t.Fatalf("events %q, want one model not_at_rest not_quiet", got)
	}
}

// While another session's restore holds the lock, a switch types nothing (the snapshot it would take now could be that session's saved
// model); the moment the restore ends, it types.
func TestModelDefaultSwitchWaitsForAnotherRestore(t *testing.T) {
	pinRestore(t, time.Second)
	s, se, _ := buildSwitchSession(t, switchTier)
	modelDefaultMu.Lock() // another session's restore is in flight
	se.setStatus("awaiting-input")
	done := make(chan struct{})
	go func() { s.switchStage(se); close(done) }()
	if out := typedAfter(se); strings.Contains(out, "/model") {
		modelDefaultMu.Unlock()
		t.Fatalf("typed /model while another restore held the lock: %q", out)
	}
	modelDefaultMu.Unlock()
	if out := waitTyped(se, "/model sonnet"); !strings.Contains(out, "/model sonnet") {
		t.Fatalf("never typed after the lock was released: %q", out)
	}
	<-done
}
