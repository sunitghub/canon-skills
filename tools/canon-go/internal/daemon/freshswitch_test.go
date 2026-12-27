package daemon

import (
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"canon/internal/events"
)

const newConv = "0a1b2c3d-1111-4222-8333-444455556666"

// freshBed is a live fake Claude Code session on an approved plan. The fake answers /clear with Claude Code's SessionStart ping (clears)
// and the continue line with the prompt ping (takes), as the hooks do.
type freshBed struct {
	s          *server
	se         *session
	home, recv string
	dir        string
	tasks      int // the background shells the next turn end reports
}

func newFreshBed(t *testing.T, tier string, clears, takes bool) *freshBed {
	t.Helper()
	b := &freshBed{home: t.TempDir()}
	t.Setenv("CANON_HOME", b.home)
	t.Setenv("CLAUDE_CONFIG_DIR", t.TempDir())
	restQuietWait(t, 150*time.Millisecond, 1500*time.Millisecond)
	confirmWaitFor(t, 500*time.Millisecond)
	oc := clearWait
	clearWait = 800 * time.Millisecond
	t.Cleanup(func() { clearWait = oc })
	bin, argv, recv := fakeTakeAgent(t, `  printf 'took: %s\n' "$l"`)
	b.recv = recv
	b.s, b.se, b.dir, _ = buildSwitchSessionBin(t, tier, "", bin, argv)
	b.se.mu.Lock()
	b.se.promptHook = true
	b.se.mu.Unlock()
	logSprintEvent(t, "sprint.started", b.se.projectRoot, "t-ab12")
	stop, ended := make(chan struct{}), make(chan struct{})
	t.Cleanup(func() { close(stop); <-ended })
	go func() {
		defer close(ended)
		cleared, taken := 0, 0
		for {
			select {
			case <-stop:
				return
			case <-time.After(10 * time.Millisecond):
			}
			if n := countLines(t, recv, "/clear"); clears && n > cleared {
				cleared = n
				b.ping(newConv, "clear")
			}
			n := 0
			for _, l := range b.lines() {
				if strings.HasPrefix(l, "sprint continue ") || strings.Contains(l, "ontinue the ") {
					n++
				}
			}
			if takes && n > taken {
				taken = n
				b.se.mu.Lock()
				b.se.promptAt = time.Now()
				b.se.mu.Unlock()
			}
		}
	}()
	return b
}

func (b *freshBed) post(token, body string) int {
	req := httptest.NewRequest(http.MethodPost, "/session/"+b.se.sid+"/conversation", strings.NewReader(body))
	req.Host = "127.0.0.1"
	req.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	b.s.handleSession(w, req)
	return w.Code
}

func (b *freshBed) ping(id, source string) int {
	return b.post(b.se.statusToken, fmt.Sprintf(`{"session_id":%q,"source":%q,"hook_event_name":"SessionStart"}`, id, source))
}

func (b *freshBed) lines() (out []string) { // the non-empty lines the agent read, in order
	raw, _ := os.ReadFile(b.recv)
	for _, l := range strings.Split(string(raw), "\n") {
		if l != "" {
			out = append(out, l)
		}
	}
	return out
}

func (b *freshBed) emit(t *testing.T, kind string, kv ...string) {
	t.Helper()
	d := map[string]string{"ticket": "t-ab12"}
	for i := 0; i+1 < len(kv); i += 2 {
		d[kv[i]] = kv[i+1]
	}
	if err := events.Emit(events.Home(), kind, "sprint", b.se.projectRoot, d); err != nil {
		t.Fatal(err)
	}
	time.Sleep(3 * time.Millisecond)
}

func (b *freshBed) ask(t *testing.T, stage string) {
	b.emit(t, "session.fresh", "stage", stage, "outcome", "asked", "tokens", "200000")
}

// turnEnd is Claude Code's Stop hook, as its curl posts it.
func (b *freshBed) turnEnd() {
	list := strings.TrimSuffix(strings.Repeat(`{"type":"shell","status":"running"},`, b.tasks), ",")
	req := httptest.NewRequest(http.MethodPost, "/session/"+b.se.sid+"/turn-end", strings.NewReader(`{"background_tasks":[`+list+`]}`))
	b.s.handleTurnEnd(httptest.NewRecorder(), req, b.se)
}

func (b *freshBed) rest() {
	b.se.setStatus("running")
	b.turnEnd()
	b.idle()
}

// idle is Claude Code's idle notice, with no turn end of its own.
func (b *freshBed) idle() {
	b.se.setStatus("awaiting-input")
	b.s.switchStage(b.se)
}

func (b *freshBed) state() (stage, status, conv string) {
	b.se.mu.Lock()
	defer b.se.mu.Unlock()
	return b.se.stage, b.se.status, b.se.convID
}

// fresh is every answer to an ask, "stage outcome reason".
func (b *freshBed) fresh(t *testing.T) (out []string) {
	t.Helper()
	for _, l := range strings.Split(todaysEvents(t), "\n") {
		var e struct {
			Kind string
			Data map[string]string
		}
		if json.Unmarshal([]byte(l), &e) == nil && e.Kind == "session.fresh" && e.Data["outcome"] != "asked" {
			out = append(out, strings.TrimSpace(e.Data["stage"]+" "+e.Data["outcome"]+" "+e.Data["reason"]))
		}
	}
	return out
}

func (b *freshBed) want(t *testing.T, lines, fresh []string, stage string) {
	t.Helper()
	if got := b.lines(); strings.Join(got, "|") != strings.Join(lines, "|") {
		t.Fatalf("typed %q, want %q", got, lines)
	}
	if got := b.fresh(t); strings.Join(got, "|") != strings.Join(fresh, "|") {
		t.Fatalf("session.fresh = %q, want %q", got, fresh)
	}
	if got, _, _ := b.state(); got != stage {
		t.Fatalf("stage = %q, want %q", got, stage)
	}
}

const oneModel = "Tier: normal | Plan model: sonnet | Build model: sonnet | Close model: sonnet"

// t-1a63 (C4): an asked stage is cleared, put on its model (same or not) and continued from the ticket files, with the events today's
// switch writes; once per ask. Protects the Cockpit daemon's stage switch at approval and at the close.
func TestFreshSwitchClearsWhenAsked(t *testing.T) {
	t.Run("build then close, one model", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.ask(t, "build")
		b.rest()
		one := []string{"/clear", "/model sonnet", "sprint continue t-ab12"}
		b.want(t, one, []string{"build started"}, "build")
		if implementStartedCount(b.home) != 1 {
			t.Fatal("a fresh build did not record implement.started once")
		}
		if _, st, conv := b.state(); st != "running" || conv != newConv {
			t.Fatalf("status %q conversation %q", st, conv)
		}
		b.rest() // answered: nothing more
		b.want(t, one, []string{"build started"}, "build")
		b.emit(t, "close.started")
		b.ask(t, "close")
		b.se.mu.Lock()
		b.se.convID = "older"
		b.se.mu.Unlock()
		b.rest()
		b.want(t, append(one, one...), []string{"build started", "close started"}, "close")
		if !hasEventLine(todaysEvents(t), `"kind":"build.switch"`, `"stage":"close"`, `"line":"continue"`, `"outcome":"started"`) {
			t.Fatal("a fresh close did not record build.switch started")
		}
	})
	t.Run("no model for the stage", func(t *testing.T) {
		b := newFreshBed(t, "Tier: normal", true, true)
		if err := os.MkdirAll(filepath.Join(b.home, "cockpit"), 0o755); err != nil {
			t.Fatal(err)
		}
		reg := `{"defaults": {"plan": {}, "build": {}, "close": {}, "speccheck": {}, "reviewer": {}, "evaluator": {}, "light": {}}, "models": {"anthropic": [], "openai": []}}`
		if err := os.WriteFile(filepath.Join(b.home, "cockpit", "model-tiers.json"), []byte(reg), 0o644); err != nil {
			t.Fatal(err)
		}
		b.se.mu.Lock()
		b.se.model = "haiku"
		b.se.mu.Unlock()
		b.ask(t, "build")
		b.rest()
		b.want(t, []string{"/clear", "sprint continue t-ab12"}, []string{"build started"}, "build")
		b.se.mu.Lock()
		kept := b.se.model
		b.se.mu.Unlock()
		if kept != "haiku" || !hasEventLine(todaysEvents(t), `"kind":"implement.started"`, `"model":"haiku"`) {
			t.Fatalf("the session still runs haiku, recorded %q", kept)
		}
		b.emit(t, "close.started") // the same with a shell running: only the owed line, which names no model
		b.tasks = 1
		b.ask(t, "close")
		b.rest()
		b.want(t, []string{"/clear", "sprint continue t-ab12", "Continue the close (t-ab12)."}, []string{"build started", "close skipped background"}, "close")
	})
	t.Run("never without an ask of this sprint and stage", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.ask(t, "build")
		b.emit(t, "sprint.started") // the ask is an earlier sprint's
		b.ask(t, "close")           // another stage's
		if err := events.Emit(events.Home(), "session.fresh", "sprint", t.TempDir(), map[string]string{"ticket": "t-ab12", "stage": "build", "outcome": "asked"}); err != nil {
			t.Fatal(err) // another project's, the same ticket id
		}
		b.rest()
		b.want(t, nil, nil, "build")
	})
	t.Run("never for an ask already answered", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.ask(t, "build")
		b.emit(t, "session.fresh", "stage", "build", "outcome", "started")
		b.rest()
		b.want(t, nil, []string{"build started"}, "build")
	})
	t.Run("not at rest: the ask waits for the next rest", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.ask(t, "build")
		b.se.setStatus("running")
		b.s.switchStage(b.se)
		b.want(t, nil, nil, "plan")
		b.rest()
		b.want(t, []string{"/clear", "/model sonnet", "sprint continue t-ab12"}, []string{"build started"}, "build")
	})
}

// t-1a63 (C4, evaluator): a ticket reopened and started again in the same session asks at a stage the session already reached: sprint told
// the agent to stop, so the ask is answered all the same. Protects the daemon's stage switch.
func TestFreshSwitchAnswersARestartedSprint(t *testing.T) {
	closed := func(t *testing.T) *freshBed {
		b := newFreshBed(t, oneModel, true, true)
		b.emit(t, "close.started")
		b.rest()
		b.want(t, nil, nil, "close") // the first close, one model: nothing typed
		b.emit(t, "sprint.started")
		return b
	}
	all := []string{"/clear", "/model sonnet", "sprint continue t-ab12"}
	t.Run("its close", func(t *testing.T) {
		b := closed(t)
		b.rest()
		b.want(t, nil, nil, "close") // no ask, nothing to answer
		b.emit(t, "close.started")
		b.ask(t, "close")
		b.rest()
		b.want(t, all, []string{"close started"}, "close")
		b.rest()
		b.want(t, all, []string{"close started"}, "close")
	})
	t.Run("its build", func(t *testing.T) {
		b := closed(t)
		b.ask(t, "build")
		b.rest()
		b.want(t, all, []string{"build started"}, "build")
	})
	t.Run("its build, from a session at build", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.rest()
		b.want(t, nil, nil, "build")
		b.emit(t, "sprint.started")
		b.ask(t, "build")
		b.rest()
		b.want(t, all, []string{"build started"}, "build")
	})
	t.Run("a prompt came since: nothing is owed", func(t *testing.T) {
		b := closed(t)
		b.emit(t, "close.started")
		b.ask(t, "close")
		b.se.mu.Lock()
		b.se.promptAt = time.Now()
		b.se.mu.Unlock()
		b.rest()
		b.want(t, nil, []string{"close skipped prompt"}, "close")
	})
	old := func(b *freshBed) { // the session was resumed after the ask
		b.se.mu.Lock()
		b.se.started = time.Now()
		b.se.mu.Unlock()
	}
	t.Run("an ask from before this session, at close", func(t *testing.T) {
		b := closed(t)
		b.emit(t, "close.started")
		b.ask(t, "close")
		old(b)
		b.rest()
		b.want(t, nil, nil, "close")
	})
	t.Run("an ask from before this session, for the build after a close", func(t *testing.T) {
		b := closed(t)
		b.ask(t, "build")
		old(b)
		b.rest()
		b.want(t, nil, nil, "close")
	})
	t.Run("an ask from before this session, at build", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.rest()
		b.ask(t, "build")
		old(b)
		b.rest()
		b.want(t, nil, nil, "build")
	})
	t.Run("a prompt came since, and the stage has another model: still nothing", func(t *testing.T) {
		b := newFreshBed(t, "Tier: normal | Plan model: haiku | Build model: sonnet", true, true)
		b.rest()
		first := []string{"/model sonnet", "Plan approved: continue the build (t-ab12) on sonnet."}
		b.want(t, first, nil, "build")
		b.emit(t, "sprint.started")
		b.ask(t, "build")
		b.se.mu.Lock()
		b.se.promptAt = time.Now()
		b.se.mu.Unlock()
		b.rest()
		b.want(t, first, []string{"build skipped prompt"}, "build")
	})
}

// t-1a63 (C5): an ask the session has moved past clears nothing and is recorded skipped. Protects live work from a late /clear.
func TestFreshSwitchSkips(t *testing.T) {
	for _, c := range []struct {
		name, reason string
		after        func(t *testing.T, b *freshBed)
	}{
		{"a prompt came", "prompt", func(t *testing.T, b *freshBed) { b.se.mu.Lock(); b.se.promptAt = time.Now(); b.se.mu.Unlock() }},
		{"a wrapup gate ran", "moved_on", func(t *testing.T, b *freshBed) { b.emit(t, "wrapup.gate_started", "gate", "doc-audit") }},
		{"a gate ran", "moved_on", func(t *testing.T, b *freshBed) { b.emit(t, "gate.started", "role", "reviewer") }},
		{"the close was asked", "moved_on", func(t *testing.T, b *freshBed) { b.emit(t, "close.asked") }},
	} {
		t.Run(c.name, func(t *testing.T) {
			b := newFreshBed(t, oneModel, true, true)
			b.ask(t, "build")
			c.after(t, b)
			b.rest()
			b.want(t, nil, []string{"build skipped " + c.reason}, "build") // today's same-model switch: nothing typed
		})
	}
	background := func(t *testing.T, tier string, want []string) {
		b := newFreshBed(t, tier, true, true)
		b.tasks = 1
		b.ask(t, "build")
		b.rest()
		b.want(t, want, []string{"build skipped background"}, "build")
	}
	t.Run("a background shell runs, one model: only the line owed", func(t *testing.T) {
		background(t, oneModel, []string{"Plan approved: continue the build (t-ab12) on sonnet."})
	})
	t.Run("a background shell runs, another model", func(t *testing.T) {
		background(t, "Tier: normal | Plan model: haiku | Build model: sonnet", []string{"/model sonnet", "Plan approved: continue the build (t-ab12) on sonnet."})
	})
	owed := []string{"Plan approved: continue the build (t-ab12) on sonnet."}
	t.Run("a key pressed after the turn ended does not hide a running shell", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.tasks = 1
		b.ask(t, "build")
		b.se.setStatus("running")
		b.turnEnd()
		b.se.mu.Lock()
		b.se.clearTurnEndLocked() // what POST /input does
		b.se.mu.Unlock()
		b.idle()
		b.want(t, owed, []string{"build skipped background"}, "build")
	})
	t.Run("no turn end since the ask: whether a shell runs is not known", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.turnEnd() // an earlier turn's
		time.Sleep(3 * time.Millisecond)
		b.ask(t, "build")
		b.se.setStatus("running")
		b.idle()
		b.want(t, owed, []string{"build skipped no_turn_end"}, "build")
	})
	t.Run("no hook to confirm the clear with", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		b.se.mu.Lock()
		b.se.promptHook = false
		b.se.mu.Unlock()
		b.ask(t, "build")
		b.rest()
		b.want(t, owed, []string{"build skipped no_hook"}, "build")
	})
}

// t-1a63 (C6): a /clear or a later line that is not taken stops there and asks for the person. Protects a session the daemon lost track of.
func TestFreshSwitchNotTaken(t *testing.T) {
	t.Run("no ping", func(t *testing.T) {
		b := newFreshBed(t, oneModel, false, true)
		b.ask(t, "build")
		_, _, before := b.state()
		b.rest()
		b.want(t, []string{"/clear"}, []string{"build not_taken clear"}, "build")
		if _, st, conv := b.state(); st != "needs-you" || conv != before {
			t.Fatalf("status %q conversation %q, want needs-you on %q", st, conv, before)
		}
		if !hasEventLine(todaysEvents(t), `"kind":"build.switch"`, `"line":"clear"`, `"outcome":"not_taken"`) {
			t.Fatal("no build.switch line=clear: the card would not say why it stalled")
		}
		b.rest()
		b.want(t, []string{"/clear"}, []string{"build not_taken clear"}, "build")
	})
	t.Run("the session is busy again after the clear", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, true)
		real := switchWrite
		t.Cleanup(func() { switchWrite = real })
		switchWrite = func(se *session, s string) error {
			if s == "/model sonnet" {
				time.AfterFunc(700*time.Millisecond, func() { se.setStatus("running") })
			}
			return real(se, s)
		}
		b.ask(t, "build")
		b.rest()
		b.want(t, []string{"/clear", "/model sonnet"}, []string{"build not_taken continue"}, "build")
		if _, st, _ := b.state(); st != "needs-you" {
			t.Fatalf("status %q, want needs-you", st)
		}
	})
	t.Run("the continue line is dropped", func(t *testing.T) {
		b := newFreshBed(t, oneModel, true, false)
		b.ask(t, "build")
		b.rest()
		b.want(t, []string{"/clear", "/model sonnet", "sprint continue t-ab12", "sprint continue t-ab12"}, []string{"build not_taken continue"}, "build")
		if _, st, conv := b.state(); st != "needs-you" || conv != newConv {
			t.Fatalf("status %q conversation %q, want needs-you on the new conversation", st, conv)
		}
	})
}

// t-1a63 (C6): a line that cannot be written, after a /clear or when a continue line is owed, asks for the person: the agent was told to
// stop, so a silent return would leave it stopped for good. Protects the daemon's stage switch.
func TestFreshSwitchWriteFails(t *testing.T) {
	for _, c := range []struct {
		name, tier, fail string
		tasks            int
		typed, fresh     []string
	}{
		{"/clear itself", oneModel, "/clear", 0, nil, []string{"build not_taken clear"}},
		{"/model after the clear", oneModel, "/model", 0, []string{"/clear"}, []string{"build not_taken model"}},
		{"the continue line after the clear", oneModel, "sprint continue", 0, []string{"/clear", "/model sonnet"}, []string{"build not_taken continue"}},
		{"an owed continue line, nothing typed before it", oneModel, "Plan approved", 1, nil, []string{"build skipped background"}},
		{"/model before an owed continue line", "Tier: normal | Plan model: haiku | Build model: sonnet", "/model", 1, nil, []string{"build skipped background"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			b := newFreshBed(t, c.tier, true, true)
			b.tasks = c.tasks
			real := switchWrite
			t.Cleanup(func() { switchWrite = real })
			switchWrite = func(se *session, s string) error {
				if strings.HasPrefix(s, c.fail) {
					return os.ErrClosed
				}
				return real(se, s)
			}
			b.ask(t, "build")
			b.rest()
			b.want(t, c.typed, c.fresh, "build")
			if _, st, _ := b.state(); st != "needs-you" {
				t.Fatalf("status %q, want needs-you", st)
			}
		})
	}
}

// t-1a63 (C7): the session follows a /clear to its new conversation, and nothing else moves it: the agent can reach the hook's token.
// Protects POST /session/<id>/conversation, and through it --resume and the meter.
func TestConversationFollowsAClear(t *testing.T) {
	b := newFreshBed(t, oneModel, false, false)
	idFile := filepath.Join(b.dir, ".cockpit-session-id")
	stored := func() string { return strings.TrimSpace(readFileT(t, idFile)) }
	_, _, first := b.state()
	if stored() != first {
		t.Fatalf("stored %q, session %q", stored(), first)
	}
	other := "99999999-1111-4222-8333-444455556666" // another ticket's conversation
	proj := filepath.Join(os.Getenv("CLAUDE_CONFIG_DIR"), "projects", "-other")
	if err := os.MkdirAll(proj, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(proj, other+".jsonl"), []byte("{}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	tok := b.se.statusToken
	bad := []string{"", "null", "[]", "3", `"clear"`, "{}", `{"source":"clear"}`, `{"source":"clear","session_id":null}`, `{"source":"clear","session_id":7}`,
		`{"source":"clear","session_id":["` + newConv + `"]}`, `{"source":["clear"],"session_id":"` + newConv + `"}`, `{"source":"startup","session_id":"` + newConv + `"}`,
		`{"source":"clear","session_id":"` + strings.ToUpper(newConv) + `"}`, `{"source":"clear","session_id":"` + newConv + `\r\n"}`, `{"source":"clear","session_id":"../` + newConv + `"}`,
		`{"source":"clear","session_id":"*"}`, `{"source":"clear","session_id":"../../x"}`, "\x00\xff\xfe", `{"source":"clear","session_id":"` + newConv + `"`,
		`{"source":"clear","session_id":"` + newConv + `","x":"` + strings.Repeat("a", 70<<10) + `"}`, strings.Repeat("[", 60<<10),
		`{"source":"clear","session_id":"` + other + `"}`, `{"source":"clear","session_id":"` + first + `"}`}
	r := rand.New(rand.NewSource(1))
	for i := 0; i < 300; i++ {
		raw := make([]byte, r.Intn(200))
		r.Read(raw)
		bad = append(bad, string(raw))
	}
	for _, body := range bad {
		if c := b.post(tok, body); c < 400 || c >= 500 {
			t.Fatalf("%.80q answered %d", body, c)
		}
	}
	if c := b.post("wrong", `{"source":"clear","session_id":"`+newConv+`"}`); c != http.StatusUnauthorized {
		t.Fatalf("a wrong token answered %d", c)
	}
	if _, _, conv := b.state(); conv != first || stored() != first {
		t.Fatalf("a refused ping moved the session: %q, stored %q", conv, stored())
	}
	b.turnEnd()
	if c := b.ping(newConv, "clear"); c != http.StatusNoContent { // a /clear typed by hand
		t.Fatalf("a real ping answered %d", c)
	}
	b.se.mu.Lock()
	ended := b.se.turnEndedAt
	b.se.mu.Unlock()
	if !ended.IsZero() {
		t.Fatal("the old conversation's turn end still makes the cleared session done")
	}
	if _, _, conv := b.state(); conv != newConv || stored() != newConv {
		t.Fatalf("after the clear: %q, stored %q", conv, stored())
	}
	// once the new conversation has a transcript, a resume passes its id
	if err := os.WriteFile(filepath.Join(b.dir, "ticket.md"), []byte("---\nid: t-ab12\nstatus: in_progress\n---\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(proj, newConv+".jsonl"), []byte("{}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if id, resuming := b.s.resolveClaudeSessionIDIn(b.se.projectRoot, "t-ab12"); id != newConv || !resuming {
		t.Fatalf("resume = %q, %v; want the new conversation", id, resuming)
	}
}

// t-1a63: Claude Code writes its Remote Control line once, in the first conversation, so an accepted session stays accepted after a /clear.
// Protects GET /sessions' remote state, which shows a notice on not-accepted.
func TestConversationKeepsRemoteControlAccepted(t *testing.T) {
	b := newFreshBed(t, oneModel, false, false)
	_, _, first := b.state()
	b.se.mu.Lock()
	b.se.remoteOn = true
	b.se.mu.Unlock()
	proj := filepath.Join(os.Getenv("CLAUDE_CONFIG_DIR"), "projects", "-p")
	if err := os.MkdirAll(proj, 0o755); err != nil {
		t.Fatal(err)
	}
	line := `{"type":"system","subtype":"bridge_status","timestamp":"` + time.Now().Add(time.Second).UTC().Format(time.RFC3339) + `"}` + "\n"
	if err := os.WriteFile(filepath.Join(proj, first+".jsonl"), []byte(line), 0o600); err != nil {
		t.Fatal(err)
	}
	b.ping(newConv, "clear")
	req := httptest.NewRequest(http.MethodGet, "/sessions", nil)
	req.Host = "127.0.0.1"
	req.Header.Set("Authorization", "Bearer "+bootTok)
	w := httptest.NewRecorder()
	b.s.handler().ServeHTTP(w, req)
	if !strings.Contains(w.Body.String(), `"remote":"accepted"`) {
		t.Fatalf("GET /sessions = %d %s", w.Code, w.Body.String())
	}
}

// t-1a63 (C10): what a new session is told it may start fresh. Protects the daemon's spawn: sprint stops the agent only on these.
func TestSpawnFreshSettings(t *testing.T) {
	t.Setenv(freshEnv, "close,build") // the daemon's own environment never leaks through
	t.Setenv(freshMinEnv, "1")
	const none = "|"
	for _, c := range []struct{ name, agent, local, want, stderr string }{
		{"no settings file", "claude", "", "close|150000", ""},
		{"both on", "claude", `{"claude":{"fresh_build":true}}`, "close,build|150000", ""},
		{"only build, 350k", "claude", `{"claude":{"fresh_close":false,"fresh_build":true,"fresh_min_tokens":350000}}`, "build|350000", ""},
		{"both off, a limit set", "claude", `{"claude":{"fresh_close":false,"fresh_min_tokens":250000}}`, none, ""},
		{"a limit not offered", "claude", `{"claude":{"fresh_min_tokens":1}}`, "close|150000", ""},
		{"unreadable", "claude", `{"claude":`, none, "fresh sessions off, settings unreadable"},
		{"copilot", "copilot", "", none, ""},
		{"pi", "pi", "", none, ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Setenv("CANON_HOME", t.TempDir())
			t.Setenv("COPILOT_HOME", t.TempDir())
			out := filepath.Join(t.TempDir(), "env")
			bin := filepath.Join(t.TempDir(), "agent.sh")
			if err := os.WriteFile(bin, []byte("#!/bin/sh\nprintf '%s|%s' \"$COCKPIT_FRESH\" \"$COCKPIT_FRESH_MIN\" > '"+out+".tmp' && mv '"+out+".tmp' '"+out+"'\nexec cat\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			t.Setenv("COCKPIT_COPILOT_BIN", bin)
			t.Setenv("COCKPIT_PI_BIN", bin)
			root := t.TempDir()
			if err := os.MkdirAll(filepath.Join(root, ".tickets", "t-ab12"), 0o755); err != nil {
				t.Fatal(err)
			}
			if c.local != "" {
				writeProjectSetting(t, root, "settings.local.json", c.local)
			}
			errFile, err := os.Create(filepath.Join(t.TempDir(), "stderr"))
			if err != nil {
				t.Fatal(err)
			}
			saved := os.Stderr
			os.Stderr = errFile
			s := newServer(config{token: bootTok, sprintBin: bin, projectRoot: root, stateDir: t.TempDir(), addr: "127.0.0.1:1"})
			se, serr := s.spawn("t-ab12", root, root, c.agent)
			os.Stderr = saved
			errFile.Close()
			if serr != nil {
				t.Fatal(serr)
			}
			got := waitFile(t, out, 5*time.Second)
			endSession(s, se)
			if got != c.want {
				t.Fatalf("COCKPIT_FRESH|COCKPIT_FRESH_MIN = %q, want %q", got, c.want)
			}
			said := readFileT(t, errFile.Name())
			if n := strings.Count(said, "fresh sessions off"); (c.stderr == "") != (n == 0) || n > 1 || !strings.Contains(said, c.stderr) {
				t.Fatalf("stderr = %q", said)
			}
		})
	}
	for _, kv := range sessionEnv("term", "s-ab12", "sid1", os.Environ(), nil) {
		if strings.HasPrefix(kv, "COCKPIT_FRESH") {
			t.Fatalf("a Terminal session got %s", kv)
		}
	}
}

// t-1a63: Claude Code is told to report a /clear with the status-only token. Protects writeHookSettings, the ping's only source.
func TestFreshHookReportsAClear(t *testing.T) {
	s := newServer(config{addr: "127.0.0.1:9", stateDir: t.TempDir()})
	dir, err := s.writeHookSettings("sid123", "status-tok")
	if err != nil {
		t.Fatal(err)
	}
	var got struct {
		Hooks map[string][]struct {
			Matcher string
			Hooks   []struct{ Type, Command string }
		}
	}
	raw := readFileT(t, filepath.Join(dir, "settings.json"))
	if err := json.Unmarshal([]byte(raw), &got); err != nil {
		t.Fatal(err)
	}
	h := got.Hooks["SessionStart"]
	if len(h) != 1 || h[0].Matcher != "clear" || len(h[0].Hooks) != 1 || h[0].Hooks[0].Type != "command" || !strings.HasPrefix(h[0].Hooks[0].Command, "curl -K ") || !strings.Contains(h[0].Hooks[0].Command, "conversation.conf") || strings.Contains(raw, "status-tok") {
		t.Fatalf("SessionStart = %+v", h)
	}
	conf := readFileT(t, filepath.Join(dir, "conversation.conf"))
	for _, want := range []string{"/session/sid123/conversation", "Bearer status-tok", `data-binary = "@-"`} {
		if !strings.Contains(conf, want) {
			t.Errorf("conversation.conf lacks %q: %s", want, conf)
		}
	}
}

// t-b098 (C4): a refused step writes its own event, which is no answer to the ask and no sign the sprint moved on: the clear still goes
// ahead at the next rest. Protects the Cockpit daemon's clear at a stage change.
func TestFreshSwitchSurvivesSessionRuleEvents(t *testing.T) {
	b := newFreshBed(t, oneModel, true, true)
	b.ask(t, "build")
	b.emit(t, "session.stop_ignored", "stage", "build", "command", "wrapup-start")
	b.emit(t, "session.model_mismatch", "stage", "build", "model", "sonnet", "live", "claude-opus-5-6", "reason", "same_turn")
	if at, moved := b.s.freshAskIn(b.se.projectRoot, b.se.ticket, "build"); at.IsZero() || moved {
		t.Fatalf("the ask was dropped or moved past: %v %v", at, moved)
	}
	b.rest()
	b.want(t, []string{"/clear", "/model sonnet", "sprint continue t-ab12"}, []string{"build started"}, "build")
}

// t-b098: `sprint confirm-close` on a light-check project writes skipped wrapup rows; they cancel no clear.
func TestFreshSwitchIgnoresSkippedRows(t *testing.T) {
	b := newFreshBed(t, oneModel, true, true)
	b.ask(t, "build")
	b.emit(t, "wrapup.gate_finished", "gate", "doc-audit", "result", "skipped")
	b.emit(t, "gate.cost", "role", "reviewer")
	b.rest()
	b.want(t, []string{"/clear", "/model sonnet", "sprint continue t-ab12"}, []string{"build started"}, "build")
}

// t-b098: the UserPromptSubmit hook fires for a background task's notice too. The notice cancels no clear; a typed prompt and an input
// that cannot be read still do. Protects the Cockpit's clear at a stage change (POST /session/<sid>/prompt).
func TestPromptPingIgnoresTaskNotice(t *testing.T) {
	post := func(b *freshBed, token, body string) int {
		req := httptest.NewRequest(http.MethodPost, "/session/"+b.se.sid+"/prompt", strings.NewReader(body))
		req.Host = "127.0.0.1"
		req.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		b.s.handleSession(w, req)
		return w.Code
	}
	cleared := []string{"/clear", "/model sonnet", "sprint continue t-ab12"}
	for _, c := range []struct {
		name, body string
		typed      []string
		fresh      string
	}{
		{"a task notice", `{"hook_event_name":"UserPromptSubmit","prompt":"<task-notification>\n<task-id>x</task-id>"}`, cleared, "build started"},
		{"a typed prompt", `{"prompt":"say <task-notification>"}`, nil, "build skipped prompt"},
		{"an empty body", "", nil, "build skipped prompt"},
		{"a cut body", `{"prompt":`, nil, "build skipped prompt"},
	} {
		t.Run(c.name, func(t *testing.T) {
			b := newFreshBed(t, oneModel, true, true)
			b.ask(t, "build")
			if got := post(b, b.se.statusToken, c.body); got != http.StatusNoContent {
				t.Fatal(got)
			}
			b.rest()
			b.want(t, c.typed, []string{c.fresh}, "build")
		})
	}
	b := newFreshBed(t, oneModel, true, true)
	b.se.mu.Lock()
	b.se.turnEndedAt = time.Now()
	b.se.mu.Unlock()
	post(b, b.se.statusToken, `{"prompt":"<task-notification>\n<task-id>x</task-id>"}`)
	b.se.mu.Lock()
	ended := !b.se.turnEndedAt.IsZero()
	b.se.mu.Unlock()
	if ended {
		t.Fatal("a task notice started a turn and the turn-end state stayed")
	}
	if got := post(b, b.se.token, `{"prompt":"go"}`); got != http.StatusUnauthorized {
		t.Fatalf("the session token was accepted: %d", got)
	}
}
