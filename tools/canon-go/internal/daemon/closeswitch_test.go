package daemon

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"canon/internal/events"
)

// t-3e06 helpers: the activity log lines pre-gate-check.sh and sprint start write, for one ticket and project.
func logSprintEvent(t *testing.T, kind, project, ticket string) {
	t.Helper()
	if err := events.Emit(events.Home(), kind, "sprint", project, map[string]string{"ticket": ticket}); err != nil {
		t.Fatal(err)
	}
	time.Sleep(2 * time.Millisecond) // one line after another, in order
}

func todaysEvents(t *testing.T) string {
	t.Helper()
	b, _ := os.ReadFile(filepath.Join(os.Getenv("CANON_HOME"), "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	return string(b)
}

func waitTyped(se *session, want string) string { return waitTypedFor(se, want, 3*time.Second) }

// typedAfter is what the session shows after a short wait, for a line that must NOT be typed.
func typedAfter(se *session) string { return waitTypedFor(se, "\x00never", 600*time.Millisecond) }

func waitTypedFor(se *session, want string, d time.Duration) string {
	deadline := time.Now().Add(d)
	for time.Now().Before(deadline) {
		se.mu.Lock()
		out := string(se.buf)
		se.mu.Unlock()
		if strings.Contains(out, want) {
			return out
		}
		time.Sleep(50 * time.Millisecond)
	}
	se.mu.Lock()
	defer se.mu.Unlock()
	return string(se.buf)
}

func atPrompt(s *server, se *session) {
	se.setStatus("running")
	se.setStatus("awaiting-input")
	s.switchStage(se)
}

// t-3e06 (user, 2026-11-22: the t-c3gi close ran on the Build model): once the close began (pre-gate-check's close.started after the
// ticket's newest sprint.started), a session on the Build model types `/model <close>` once and a line that continues the close at its
// next turn end, records build.switch stage=close with the model, and never implement.started; before close.started it types nothing.
// Protects every live Cockpit session at the close (the fake agent echoes what is typed).
func TestSwitchToCloseAtCloseStarted(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, _ := buildSwitchSession(t, "Tier: normal | Build model: sonnet | Close model: opus")
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	atPrompt(s, se) // approved: plan -> build
	if out := waitTyped(se, "continue the build"); !strings.Contains(out, "continue the build") || se.stage != "build" {
		t.Fatalf("no build switch first (stage %q): %q", se.stage, out)
	}
	implements := strings.Count(todaysEvents(t), `"kind":"implement.started"`)
	// build, no close.started yet: nothing typed
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model opus") || se.stage != "build" {
		t.Fatalf("typed the Close model before close.started (stage %q): %q", se.stage, out)
	}
	logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
	// the close began but the agent still works: nothing typed
	se.setStatus("running")
	s.switchStage(se)
	if out := typedAfter(se); strings.Contains(out, "/model opus") {
		t.Fatalf("typed /model while the agent worked: %q", out)
	}
	atPrompt(s, se)
	out := waitTyped(se, "continue the close")
	if strings.Count(out, "/model opus") != 2 || !strings.Contains(out, "Close model on: continue the close (t-ab12) on opus.") { // echo + cat
		t.Fatalf("typed = %q, want one /model opus and the close's continue line", out)
	}
	if strings.Index(out, "/model opus") > strings.Index(out, "continue the close") {
		t.Errorf("the continue line came before /model: %q", out)
	}
	if se.stage != "close" || se.model != "opus" {
		t.Errorf("session after the close switch = stage %q model %q", se.stage, se.model)
	}
	// never twice
	atPrompt(s, se)
	if n := strings.Count(typedAfter(se), "/model opus"); n != 2 {
		t.Errorf("/model opus shows %d times, want 2 (typed once)", n)
	}
	ev := todaysEvents(t)
	if !hasEventLine(ev, `"kind":"build.switch"`, `"stage":"close"`, `"model":"opus"`, `"outcome":"started"`, `"line":"continue"`) {
		t.Errorf("no build.switch stage=close outcome=started model=opus: %s", ev)
	}
	if n := strings.Count(ev, `"kind":"implement.started"`); n != implements {
		t.Errorf("the close switch recorded implement.started (%d, was %d)", n, implements)
	}
}

// t-3e06: each case where the close switch must type nothing at a turn end on the Build model. Protects a live session from a /model
// it was never told about (the CLI prints the end-your-turn line only when it records the first close.started).
func TestCloseSwitchTypesNothing(t *testing.T) {
	cases := []struct {
		name, tier string
		events     []string // in order; "" = none
	}{
		{"no close.started", "Tier: normal | Build model: sonnet | Close model: opus", []string{"sprint.started"}},
		{"a close.started from an earlier sprint", "Tier: normal | Build model: sonnet | Close model: opus", []string{"sprint.started", "close.started", "sprint.started"}},
		{"another ticket's close.started", "Tier: normal | Build model: sonnet | Close model: opus", []string{"sprint.started", "other"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("CANON_HOME", t.TempDir())
			restQuietWait(t, 200*time.Millisecond, 2*time.Second)
			s, se, _ := buildSwitchSession(t, tc.tier)
			for _, k := range tc.events {
				if k == "other" {
					logSprintEvent(t, "close.started", se.projectRoot, "t-cd34")
					continue
				}
				logSprintEvent(t, k, se.projectRoot, "t-ab12")
			}
			atPrompt(s, se) // plan -> build
			waitTyped(se, "continue the build")
			atPrompt(s, se)
			if out := typedAfter(se); strings.Contains(out, "/model opus") || strings.Contains(out, "continue the close") || se.stage != "build" {
				t.Fatalf("typed for the close (stage %q): %q", se.stage, out)
			}
		})
	}
	// no Close pick anywhere (the ticket names none, Admin's close is empty): nothing typed, the stage still moves to close
	t.Run("no Close pick", func(t *testing.T) {
		home := t.TempDir()
		t.Setenv("CANON_HOME", home)
		restQuietWait(t, 200*time.Millisecond, 2*time.Second)
		if err := os.MkdirAll(filepath.Join(home, "cockpit"), 0o755); err != nil {
			t.Fatal(err)
		}
		reg := `{"defaults": {"plan": {}, "build": {}, "close": {}, "speccheck": {}, "reviewer": {}, "evaluator": {}, "light": {}}, "models": {"anthropic": [], "openai": []}}`
		if err := os.WriteFile(filepath.Join(home, "cockpit", "model-tiers.json"), []byte(reg), 0o644); err != nil {
			t.Fatal(err)
		}
		s, se, _ := buildSwitchSession(t, "Tier: normal | Build model: sonnet")
		logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
		atPrompt(s, se)
		waitTyped(se, "continue the build")
		logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
		atPrompt(s, se)
		if out := typedAfter(se); strings.Contains(out, "continue the close") || strings.Count(out, "/model") != 2 {
			t.Fatalf("typed for a close with no model: %q", out)
		}
		if se.stage != "close" {
			t.Errorf("stage = %q, want close (nothing to type, the stage still moves)", se.stage)
		}
	})
}

// t-d48e (replaces t-3e06's criterion 3b, which typed the continue line for a same-model close): a Close pick equal to the Build model is no
// switch and no stop (pre-gate-check prints the keep-going line, canon-go stage-switch says `same`), so the daemon types nothing, records
// nothing, and the stage still moves. Protects a close session from a stray continue line the agent was never told to wait for.
func TestCloseSwitchSameModelTypesNothing(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, _ := buildSwitchSession(t, "Tier: normal | Build model: sonnet | Close model: sonnet")
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	atPrompt(s, se)
	waitTyped(se, "continue the build")
	before := strings.Count(todaysEvents(t), `"kind":"build.switch"`)
	logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
	atPrompt(s, se)
	out := typedAfter(se)
	if strings.Contains(out, "continue the close") || strings.Count(out, "/model sonnet") != 2 { // 2 = the build switch's one /model, echoed twice
		t.Fatalf("typed for a same-model close: %q", out)
	}
	if se.stage != "close" {
		t.Errorf("stage = %q, want close", se.stage)
	}
	if n := strings.Count(todaysEvents(t), `"kind":"build.switch"`); n != before {
		t.Errorf("a same-model close recorded build.switch (%d, was %d)", n, before)
	}
}

// t-d48e (C6/C7): at approval a Build model equal to the Plan model types nothing and records no implement.started (the card starts Build at
// plan.approved); a session whose model was moved by hand still gets the one /model, never a continue line; a different Build model
// switches as before (TestSwitchToBuildAtApproval). Protects the Economy approval from its wasted stop.
func TestBuildSwitchSameModelTypesNothing(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	tier := "Tier: normal | Plan model: sonnet | Build model: sonnet | Close model: opus"
	s, se, _ := buildSwitchSession(t, tier)
	if se.stage != "plan" || se.model != "sonnet" {
		t.Fatalf("session = stage %q on %q, want plan on sonnet", se.stage, se.model)
	}
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") || strings.Contains(out, "continue the build") {
		t.Fatalf("typed for a same-model approval: %q", out)
	}
	if se.stage != "build" || se.model != "sonnet" {
		t.Errorf("session after the approval = stage %q model %q, want build on sonnet", se.stage, se.model)
	}
	if strings.Contains(todaysEvents(t), `"kind":"implement.started"`) {
		t.Error("a no-stop approval recorded implement.started")
	}
	// t-1d4a: the kept model is the card's only record of Build's (line same), written once, and never a build.switch (which would start Build)
	same := 0
	for _, l := range strings.Split(todaysEvents(t), "\n") {
		if strings.Contains(l, `"kind":"session.model"`) && strings.Contains(l, `"stage":"build"`) {
			same++
			if !strings.Contains(l, `"line":"same"`) || !strings.Contains(l, `"model":"sonnet"`) {
				t.Errorf("Build's session.model = %q, want line same on sonnet", l)
			}
		}
	}
	if same != 1 {
		t.Errorf("%d session.model stage=build events after a no-stop approval, want 1", same)
	}
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") {
		t.Fatalf("a second turn end typed: %q", out)
	}
	if n := strings.Count(todaysEvents(t), `"kind":"session.model"`); n != 2 { // the Plan launch and Build's keep
		t.Errorf("%d session.model events after a second turn end, want 2", n)
	}

	// moved by hand to another model: the one /model, no continue line
	t.Setenv("CANON_HOME", t.TempDir())
	s2, se2, _ := buildSwitchSession(t, tier)
	se2.mu.Lock()
	se2.model = "opus"
	se2.mu.Unlock()
	atPrompt(s2, se2)
	out := waitTyped(se2, "/model sonnet")
	if strings.Count(out, "/model sonnet") != 2 || strings.Contains(out, "continue the build") || se2.stage != "build" {
		t.Fatalf("hand-moved session (stage %q): %q, want /model sonnet only", se2.stage, out)
	}
}

// t-3e06 (criterion 4): a session started (Start / Continue) on a ticket whose close began starts on the Close model, stage close, and
// records build.switch stage=close line=spawn (the card's Close row), never implement.started; approved but not closing starts on Build.
// Protects a close resumed in a new session.
func TestSpawnOnCloseStartsOnCloseModel(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	bin, argvFile, _ := fakeSprint(t)
	root := t.TempDir()
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	plan := "# Plan\n\n## Sign-off\nTier: normal | Build model: sonnet | Close model: opus\n\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n\n## Approach\n1. do it\n"
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir()})
	ts := httptest.NewServer(s.handler())
	t.Cleanup(ts.Close)
	t.Cleanup(func() { killAllSessions(s) })
	project := s.cfg.projectRoot
	logSprintEvent(t, "sprint.started", project, "t-ab12")
	if m, stage, _ := s.sessionModel(project, "t-ab12", "claude"); stage != "build" || m != "sonnet" {
		t.Fatalf("approved, not closing: %s on %q, want build on sonnet", stage, m)
	}
	logSprintEvent(t, "close.started", project, "t-ab12")
	resp := startSession(t, ts.URL, "t-ab12", bootTok)
	resp.Body.Close()
	waitFile(t, argvFile, 3*time.Second)
	var se *session
	s.mu.Lock()
	for _, x := range s.sessions {
		se = x
	}
	s.mu.Unlock()
	if se == nil || se.stage != "close" || se.model != "opus" {
		t.Fatalf("session = %+v, want stage close on opus", se)
	}
	ev := todaysEvents(t)
	if !hasEventLine(ev, `"kind":"build.switch"`, `"line":"spawn"`, `"stage":"close"`, `"model":"opus"`, `"outcome":"started"`) {
		t.Errorf("no build.switch stage=close line=spawn model=opus: %s", ev)
	}
	if strings.Contains(ev, `"kind":"implement.started"`) {
		t.Errorf("a spawn on Close recorded implement.started: %s", ev)
	}
}

// t-3e06: a ticket whose sprint runs in a bound worktree writes its close.started with the worktree as the project (pre-gate-check uses
// the ticket folder's grandparent): the main checkout's session counts it. Protects the close switch for worktree sprints.
func TestCloseBeganInBoundWorktree(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	root := t.TempDir()
	if r, err := filepath.EvalSymlinks(root); err == nil {
		root = r
	}
	wt := gitWorktreeFixture(t, root)
	if err := os.MkdirAll(filepath.Join(root, ".tickets", "t-ab12"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".tickets", "t-ab12", ".cockpit-cwd"), []byte(wt+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(wt, ".tickets", "t-ab12"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(wt, ".tickets", "t-ab12", "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n# t\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	if s.boundWorktreeIn(root, "t-ab12") == "" {
		t.Fatal("fixture: the ticket is not bound to the worktree")
	}
	logSprintEvent(t, "sprint.started", root, "t-ab12")
	if s.closeBeganIn(root, "t-ab12") {
		t.Fatal("close began with no close.started")
	}
	logSprintEvent(t, "close.started", filepath.Join(t.TempDir(), "elsewhere"), "t-ab12") // another project's ticket of the same id
	if s.closeBeganIn(root, "t-ab12") {
		t.Fatal("another project's close.started counted")
	}
	logSprintEvent(t, "close.started", wt, "t-ab12")
	if !s.closeBeganIn(root, "t-ab12") {
		t.Fatal("the worktree's close.started did not count")
	}
}

// t-60ca: sprint under Git Bash writes close.started with project C:/Users/..., the daemon's root is C:\Users\...: the same folder, so
// the close counts; a newer sprint.started in either spelling resets it; another folder never counts. The paths do not exist here, so
// common.SamePath compares their keys. Protects the Close-model switch on Windows.
func TestCloseBeganInWindowsPathForm(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	root := `C:\Users\u\Meal-Split`
	s := newServer(config{token: bootTok, projectRoot: t.TempDir(), stateDir: t.TempDir()})
	logSprintEvent(t, "sprint.started", "C:/Users/u/Meal-Split", "t-ab12")
	logSprintEvent(t, "close.started", "C:/Users/u/Other", "t-ab12")
	if s.closeBeganIn(root, "t-ab12") {
		t.Fatal("another folder's close.started counted")
	}
	logSprintEvent(t, "close.started", "C:/Users/u/Meal-Split", "t-ab12")
	if !s.closeBeganIn(root, "t-ab12") {
		t.Fatal(`close.started in C:/Users/u/Meal-Split did not count for root C:\Users\u\Meal-Split`)
	}
	logSprintEvent(t, "implement.started", "C:/Users/u/Meal-Split", "t-ab12") // another kind never decides
	logSprintEvent(t, "sprint.started", "C:/Users/u/Meal-Split", "t-cd34")    // another ticket's sprint never resets
	if !s.closeBeganIn(root, "t-ab12") {
		t.Fatal("another kind's or another ticket's later event reset the close")
	}
	logSprintEvent(t, "sprint.started", "C:/Users/u/Meal-Split", "t-ab12")
	if s.closeBeganIn(root, "t-ab12") {
		t.Fatal("a newer sprint.started in the other spelling did not reset the close")
	}
}

// t-60ca: the stage a spawn or resume takes (sessionModel, main.go's copilot and claude spawn) is close when close.started was logged
// under another spelling of the root (here the unresolved temp dir, a symlink on macOS: /var -> /private/var). Protects a close resumed
// in a new session starting on the Close model.
func TestSessionModelCloseOtherSpelling(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	raw := t.TempDir()
	root, err := filepath.EvalSymlinks(raw)
	if err != nil {
		t.Fatal(err)
	}
	if root == raw {
		t.Skip("the temp dir has no second spelling on this machine")
	}
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	plan := "# Plan\n\n## Sign-off\nTier: normal | Build model: sonnet | Close model: opus\n\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n\n## Approach\n1. do it\n"
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte(plan), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	logSprintEvent(t, "sprint.started", raw, "t-ab12")
	logSprintEvent(t, "close.started", raw, "t-ab12")
	if m, stage, _ := s.sessionModel(root, "t-ab12", "claude"); stage != "close" || m != "opus" {
		t.Fatalf("close.started under %s: %s on %q, want close on opus for root %s", raw, stage, m, root)
	}
}

// hasEventLine: one line of the log holds every part (a field matched anywhere in the day's log proves nothing about one event).
func hasEventLine(log string, parts ...string) bool {
	for _, l := range strings.Split(log, "\n") {
		all := true
		for _, p := range parts {
			all = all && strings.Contains(l, p)
		}
		if all {
			return true
		}
	}
	return false
}

// t-ae76: a Copilot session never starts or switches on a model its account's saved list lacks; the substitute and why go into the
// source implement.started records. Protects the Cockpit's Run sprint and its Build/Close /model switch under Copilot CLI.
func TestSessionModelCopilotAccountList(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	cockpit := filepath.Join(home, "cockpit")
	if err := os.MkdirAll(cockpit, 0o755); err != nil {
		t.Fatal(err)
	}
	tiers := `{"defaults":{"plan":{"claude":"claude-opus-5-5","copilot":"claude-opus-5.5"},"build":{"claude":"claude-sonnet-5-5","copilot":"claude-haiku-5.5"}}}`
	if err := os.WriteFile(filepath.Join(cockpit, "model-tiers.json"), []byte(tiers), 0o600); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	dir := filepath.Join(root, ".tickets", "t-ab12")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte("# Plan\n\n## Sign-off\nTier: normal\n\n- [ ] Plan approved\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	// no list read: the pick as saved
	if m, _, src := s.sessionModel(root, "t-ab12", "copilot"); m != "claude-opus-5.5" || strings.Contains(src, "not on this") {
		t.Fatalf("no list: %q (%s)", m, src)
	}
	if err := os.WriteFile(filepath.Join(cockpit, "copilot-models.json"), []byte(`{"models":[{"id":"claude-sonnet-5.5"},{"id":"claude-haiku-5.5"}]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	m, stage, src := s.sessionModel(root, "t-ab12", "copilot")
	if stage != "plan" || m != "claude-sonnet-5.5" || src != "Admin Plan default: claude-opus-5.5 is not on this Copilot account (Admin > Model tiers), so claude-sonnet-5.5" {
		t.Fatalf("off-list plan pick: %s on %q (%s)", stage, m, src)
	}
	if args := strings.Join(agentSpawnArgs("copilot", "t-ab12", false, false, false, "sid", m, "", ""), " "); !strings.Contains(args, "--model claude-sonnet-5.5") {
		t.Fatalf("spawn args: %s", args)
	}
	if m, _, _ := s.sessionModel(root, "t-ab12", "claude"); m != "claude-opus-5-5" { // Claude Code's pick is never the Copilot account's business
		t.Fatalf("claude plan: %q", m)
	}
	// approved: the Build switch reads the same rule (an on-list pick is unchanged)
	if err := os.WriteFile(filepath.Join(dir, "plan.md"), []byte("# Plan\n\n## Sign-off\nTier: normal\n\n- [x] Plan approved\nApproved: sha256:abc 2026-11-14T00:00:00Z\n\n## Approach\n1. do it\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if m, stage, src := s.sessionModel(root, "t-ab12", "copilot"); stage != "build" || m != "claude-haiku-5.5" || src != "Admin Build default" {
		t.Fatalf("on-list build pick: %s on %q (%s)", stage, m, src)
	}
}

// t-15e9 (P0, the Dec 15 demo): the continue line goes into the PTY raw, and only a person's own input set `running` again, so the sidebar
// read `done` for the whole Build turn. Once the line is taken the session is working, for the Build and the Close switch and for both
// agents. Protects the Cockpit's /api/v1/sessions state.
func TestSwitchSetsRunning(t *testing.T) {
	for _, agent := range []string{"", "copilot"} {
		t.Run("agent "+agent, func(t *testing.T) {
			t.Setenv("CANON_HOME", t.TempDir())
			restQuietWait(t, 200*time.Millisecond, 3*time.Second)
			closeModel := "opus"
			if agent == "copilot" {
				closeModel = "haiku" // Copilot has no verified Opus id (copilotModelIDs): its Opus close types nothing; haiku maps and differs from Build's
			}
			s, se, _, _ := buildSwitchSessionAs(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: "+closeModel, agent)
			state := func() string {
				se.mu.Lock()
				defer se.mu.Unlock()
				st, _, _, _ := sessionStateLocked(se, time.Now())
				return st
			}
			logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
			atPrompt(s, se)
			if se.stage != "build" || state() != "working" {
				t.Fatalf("after the Build switch: stage %q state %q, want build, working", se.stage, state())
			}
			logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
			atPrompt(s, se) // the agent's turn ended: done, until the Close switch's line is taken
			if se.stage != "close" || state() != "working" {
				t.Fatalf("after the Close switch: stage %q state %q, want close, working", se.stage, state())
			}
		})
	}
}

// t-15e9 (VM 2026-12-06): a session that comes to rest after its sprint completed gets nothing typed, at either stage; a NEW sprint on the
// same ticket switches again. Protects the daemon's stage switch from typing a model and a "continue" into a finished session.
func TestSwitchSkipsCompletedSprint(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	restQuietWait(t, 200*time.Millisecond, 2*time.Second)
	s, se, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus")
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
	logSprintEvent(t, "sprint.completed", se.projectRoot, "t-ab12")
	// the whole sprint ran in one turn: the session still on its plan model comes to rest, and the ticket resolves to the close stage
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") || strings.Contains(out, "continue the") {
		t.Fatalf("typed into a session whose sprint completed: %q", out)
	}
	if se.stage != "close" {
		t.Errorf("stage %q, want close (no later turn end may claim it)", se.stage)
	}
	atPrompt(s, se)
	if out := typedAfter(se); strings.Contains(out, "/model") {
		t.Fatalf("a later turn end typed: %q", out)
	}
	got := buildSwitchEventsAll(os.Getenv("CANON_HOME"))
	if len(got) != 1 || got[0] != "switch skipped reason=sprint_completed" {
		t.Fatalf("events %q, want one switch skipped sprint_completed", got)
	}
	// a session on its Build model whose close finished in the same turn: the Close switch must not type either
	t.Setenv("CANON_HOME", t.TempDir())
	s2, se2, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus")
	logSprintEvent(t, "sprint.started", se2.projectRoot, "t-ab12")
	atPrompt(s2, se2) // build
	if se2.stage != "build" {
		t.Fatalf("stage %q, want build", se2.stage)
	}
	logSprintEvent(t, "close.started", se2.projectRoot, "t-ab12")
	logSprintEvent(t, "sprint.completed", se2.projectRoot, "t-ab12")
	atPrompt(s2, se2)
	if out := typedAfter(se2); strings.Contains(out, "/model opus") || strings.Contains(out, "continue the close") {
		t.Fatalf("typed the Close switch into a finished sprint: %q", out)
	}
	// completed with no close.started on record: the ticket still resolves to build, the session's own stage, yet the skip is recorded
	t.Setenv("CANON_HOME", t.TempDir())
	s4, se4, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus")
	logSprintEvent(t, "sprint.started", se4.projectRoot, "t-ab12")
	atPrompt(s4, se4) // build
	logSprintEvent(t, "sprint.completed", se4.projectRoot, "t-ab12")
	atPrompt(s4, se4)
	if got := buildSwitchEventsAll(os.Getenv("CANON_HOME")); se4.stage != "close" || got[len(got)-1] != "switch skipped reason=sprint_completed" {
		t.Fatalf("stage %q events %q, want close and a trailing skipped", se4.stage, got)
	}
	// a new sprint on the ticket (sprint.started after the completion) is not finished: the Close switch works for it
	t.Setenv("CANON_HOME", t.TempDir())
	s3, se3, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus")
	logSprintEvent(t, "sprint.started", se3.projectRoot, "t-ab12")
	logSprintEvent(t, "sprint.completed", se3.projectRoot, "t-ab12")
	logSprintEvent(t, "sprint.started", se3.projectRoot, "t-ab12")
	atPrompt(s3, se3)
	if out := waitTyped(se3, "continue the build"); !strings.Contains(out, "continue the build") || se3.stage != "build" {
		t.Fatalf("a new sprint after a completed one did not switch (stage %q): %q", se3.stage, out)
	}
}

// t-15e9: every switch that stops to type records `pending` first (the card's "Switching to …" line) and then exactly one outcome; the
// no-stop path types nothing and records neither. Protects the build.switch stream the Sprint progress card reads.
func TestSwitchPending(t *testing.T) {
	t.Run("started", func(t *testing.T) {
		home := t.TempDir()
		t.Setenv("CANON_HOME", home)
		restQuietWait(t, 200*time.Millisecond, 2*time.Second)
		s, se, _ := buildSwitchSession(t, "Tier: normal | Plan model: haiku | Build model: sonnet | Close model: opus")
		logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
		atPrompt(s, se)
		logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
		atPrompt(s, se)
		want := []string{"switch pending stage=build model=sonnet", "continue started", "switch pending stage=close model=opus", "continue started"}
		if got := buildSwitchEventsAll(home); strings.Join(got, "|") != strings.Join(want, "|") {
			t.Fatalf("events %q, want %q", got, want)
		}
	})
	t.Run("never taken", func(t *testing.T) {
		home := t.TempDir()
		t.Setenv("CANON_HOME", home)
		restQuietWait(t, 200*time.Millisecond, 2*time.Second)
		confirmWaitFor(t, 400*time.Millisecond)
		bin, argv, _ := fakeTakeAgent(t, `  :`)
		s, se, _, _ := buildSwitchSessionBin(t, "Tier: normal | Plan model: haiku | Build model: sonnet", "", bin, argv)
		onModel(se, "sonnet")
		se.setStatus("awaiting-input")
		s.switchStage(se)
		want := []string{"switch pending stage=build model=sonnet", "continue not_taken attempts=3"}
		if got := buildSwitchEventsAll(home); strings.Join(got, "|") != strings.Join(want, "|") {
			t.Fatalf("events %q, want %q", got, want)
		}
	})
	t.Run("same model: no stop, no pending", func(t *testing.T) {
		home := t.TempDir()
		t.Setenv("CANON_HOME", home)
		restQuietWait(t, 200*time.Millisecond, 2*time.Second)
		s, se, _ := buildSwitchSession(t, "Tier: normal | Plan model: sonnet | Build model: sonnet")
		atPrompt(s, se)
		if got := buildSwitchEventsAll(home); len(got) != 0 {
			t.Fatalf("a no-stop approval recorded %q", got)
		}
	})
}
