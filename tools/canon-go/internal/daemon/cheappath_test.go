package daemon

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// cheapSession starts a session for t-ab12 whose ticket.md carries ticketMD and whose plan is unapproved with the given Sign-off line.
// It returns the server, the session, the ticket folder and the fake agent's argv.
func cheapSession(t *testing.T, ticketMD, signoff string) (*server, *session, string, string) {
	t.Helper()
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	plan := "# Plan\n\n## Sign-off\n" + signoff + "\n\n- [ ] Plan approved\n\n## Approach\n1. do it\n"
	for name, body := range map[string]string{"plan.md": plan, "ticket.md": ticketMD} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	startSession(t, ts.URL, "t-ab12", bootTok).Body.Close()
	argv := waitFile(t, argvFile, 3*time.Second)
	var se *session
	s.mu.Lock()
	for _, x := range s.sessions {
		se = x
	}
	s.mu.Unlock()
	if se == nil {
		t.Fatal("no session")
	}
	return s, se, dir, argv
}

func approvePlan(t *testing.T, dir string) {
	t.Helper()
	p := filepath.Join(dir, "plan.md")
	b, _ := os.ReadFile(p)
	approved := strings.Replace(string(b), "- [ ] Plan approved\n", "- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n", 1)
	if err := os.WriteFile(p, []byte(approved), 0o644); err != nil {
		t.Fatal(err)
	}
}

const cheapTicket = "---\nid: t-ab12\nstatus: open\nquick: true\n---\n# T\n"
const cheapTiers = "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus"

// t-17be: a ticket marked `quick: true` (Economy's mark at create, or sprint start --quick) launches on the Build model with the cheap prompt, and no implement.started at launch. Protects the
// Cockpit spawn (handleStart -> spawn) of every ticket Economy's quick mark covers.
func TestCheapLaunchOnBuildModel(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	_, se, _, argv := cheapSession(t, cheapTicket, cheapTiers)
	assertFreshSpawnArgv(t, argv, cheapStartPrompt("t-ab12"), "--model", "sonnet")
	if se.stage != "plan" || se.model != "sonnet" || !se.cheap {
		t.Fatalf("session = stage %q model %q cheap %v, want plan on sonnet, cheap", se.stage, se.model, se.cheap)
	}
	if strings.Contains(todaysEvents(t), `"kind":"implement.started"`) {
		t.Fatalf("implement.started at the cheap launch: %s", todaysEvents(t))
	}
	// t-1d4a: the launch model is the Sprint progress card's only source for Start and Plan until step.cost exists
	if line := eventLine(t, "session.model"); !strings.Contains(line, `"stage":"plan"`) || !strings.Contains(line, `"model":"sonnet"`) || !strings.Contains(line, `"line":"spawn"`) {
		t.Fatalf("session.model at the cheap launch = %q, want stage plan, model sonnet, line spawn", line)
	}
}

// eventLine is the one of today's events of that kind (t-1d4a); more or fewer than one fails the test.
func eventLine(t *testing.T, kind string) string {
	t.Helper()
	var found []string
	for _, l := range strings.Split(todaysEvents(t), "\n") {
		if strings.Contains(l, `"kind":"`+kind+`"`) {
			found = append(found, l)
		}
	}
	if len(found) != 1 {
		t.Fatalf("%d %s events, want 1: %q", len(found), kind, found)
	}
	return found[0]
}

// t-17be (C1/C12): sessionModel answers the Build model while quick: true holds and the plan is unapproved, whatever spawn this is (a resume
// after a core restart included); a cleared mark or an approved plan answers as before; a scratch ticket never.
func TestSessionModelCheapPath(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	s, _, dir, _ := cheapSession(t, cheapTicket, cheapTiers)
	root := s.cfg.projectRoot
	if m, st, src := s.sessionModel(root, "t-ab12", "claude"); m != "sonnet" || st != "plan" || !strings.HasPrefix(src, "cheap path: ") {
		t.Fatalf("quick unapproved = %q %q %q, want sonnet plan cheap path: ...", m, st, src)
	}
	if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte("---\nid: t-ab12\nstatus: open\n---\n# T\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if m, st, src := s.sessionModel(root, "t-ab12", "claude"); m != "haiku" || st != "plan" || strings.HasPrefix(src, "cheap path") {
		t.Fatalf("quick cleared = %q %q %q, want the Plan model", m, st, src)
	}
	if s.cheapLaunch(root, "s-ab12") {
		t.Fatal("a scratch ticket is never cheap")
	}
}

// t-17be (C5): an in_progress cheap ticket (a respawn after a core restart) resumes with `sprint continue` on the Build model and the mark set.
func TestCheapRespawnInProgress(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	_, se, _, argv := cheapSession(t, strings.Replace(cheapTicket, "status: open", "status: in_progress", 1), cheapTiers)
	if !strings.Contains(argv, "ARG:sprint continue t-ab12\n") || strings.Contains(argv, "--quick") || !se.cheap || se.model != "sonnet" {
		t.Fatalf("respawn argv %q, cheap %v model %q: want sprint continue on sonnet with the mark", argv, se.cheap, se.model)
	}
}

// t-17be (C2/C4): a cheap session types nothing at approval (no /model, no continue line), moves to build with one implement.started,
// and the build -> close switch still runs. Protects every cheap-path session at `sprint approve` and at the close.
func TestCheapApprovalTypesNothingThenCloseSwitches(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, dir, _ := cheapSession(t, cheapTicket, cheapTiers)
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	atPrompt(s, se) // unapproved, quick still set: nothing
	if out := typedAfter(se); strings.Contains(out, "/model") || se.stage != "plan" {
		t.Fatalf("typed before approval (stage %q): %q", se.stage, out)
	}
	approvePlan(t, dir)
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") || strings.Contains(out, "continue the build") || se.stage != "build" || se.cheap {
		t.Fatalf("approval typed something or stalled (stage %q cheap %v): %q", se.stage, se.cheap, out)
	}
	if n := strings.Count(todaysEvents(t), `"kind":"implement.started"`); n != 1 {
		t.Fatalf("implement.started x%d, want 1", n)
	}
	if strings.Contains(todaysEvents(t), `"outcome":"pending"`) { // t-15e9: the keep-building approval types nothing, so the card has nothing to show
		t.Fatalf("a no-typing approval recorded a pending switch: %s", todaysEvents(t))
	}
	atPrompt(s, se) // a second turn end: still once
	if n := strings.Count(todaysEvents(t), `"kind":"implement.started"`); n != 1 {
		t.Fatalf("implement.started x%d after a second turn end, want 1", n)
	}
	logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
	atPrompt(s, se)
	if out := waitTyped(se, "continue the close"); !strings.Contains(out, "/model opus") || !strings.Contains(out, "Close model on: continue the close (t-ab12) on opus.") || se.stage != "close" {
		t.Fatalf("no close switch (stage %q): %q", se.stage, out)
	}
}

// t-17be (C3): when sprint start --quick refused and the normal start cleared the mark, the session goes to the Plan model once; a session
// that was never cheap gets no Plan switch. Protects the refusal path of the quick mark (Economy, sprint start --quick).
func TestCheapRefusedSwitchesToPlanOnce(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, dir, _ := cheapSession(t, cheapTicket, cheapTiers)
	if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# T\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	atPrompt(s, se)
	out := waitTyped(se, "continue the start")
	if !strings.Contains(out, "/model haiku") || !strings.Contains(out, "Plan model on: continue the start (t-ab12) on haiku.") || se.stage != "plan" || se.model != "haiku" || se.cheap {
		t.Fatalf("no Plan switch (stage %q model %q cheap %v): %q", se.stage, se.model, se.cheap, out)
	}
	n := strings.Count(out, "Plan model on:")
	atPrompt(s, se)
	if out := typedAfter(se); strings.Count(out, "Plan model on:") != n {
		t.Fatalf("a second Plan switch: %q", out)
	}
	if strings.Contains(todaysEvents(t), `"kind":"implement.started"`) {
		t.Fatal("implement.started at the Plan switch")
	}

	// never cheap: the same plan-stage prompt types nothing
	t.Setenv("CANON_HOME", t.TempDir())
	s2, se2, _, _ := cheapSession(t, "---\nid: t-ab12\nstatus: in_progress\n---\n# T\n", cheapTiers)
	atPrompt(s2, se2)
	if out := typedAfter(se2); strings.Contains(out, "/model") || strings.Contains(out, "Plan model on:") {
		t.Fatalf("a session never cheap got a Plan switch: %q", out)
	}
}

// t-d48e (C9): the refused quick mark with a Plan model equal to the Build model the session launched on is no switch and no stop
// (sprint start prints the keep-going line), so nothing is typed and the stage settles on plan. Protects the Economy refusal path.
func TestCheapRefusedSameModelTypesNothing(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, dir, _ := cheapSession(t, cheapTicket, "Tier: normal | Plan model: haiku | Build model: haiku | Close model: opus")
	if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# T\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") || strings.Contains(out, "Plan model on:") || se.stage != "plan" || se.cheap {
		t.Fatalf("same-model refusal typed or stalled (stage %q cheap %v): %q", se.stage, se.cheap, out)
	}
}
