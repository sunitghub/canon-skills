package walk

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"canon/internal/common"
	"canon/internal/events"
)

// t-b098: the session rules `canon-go session-rules check` runs before a sprint command in a Claude Code Cockpit session. Protects
// every sprint step command (stop-ignored) and the model a Build or Close runs on (stage-model).
type ruleBed struct {
	s Session
}

func newRuleBed(t *testing.T) *ruleBed {
	dir := t.TempDir()
	t.Setenv("CANON_HOME", dir)
	proj := t.TempDir()
	seed := filepath.Join("..", "..", "..", "sprint-check-app", "model-tiers.json")
	return &ruleBed{Session{Home: dir, Projects: []string{proj}, Ticket: "t-ab12", Plan: "## Sign-off\nTier: normal | Build model: sonnet | Close model: sonnet\n",
		Transcript: filepath.Join(dir, "t.jsonl"), Models: common.LoadModelTiers(filepath.Join(dir, "none.json"), seed)}}
}

func (b *ruleBed) emit(t *testing.T, kind string, kv ...string) {
	t.Helper()
	d := map[string]string{"ticket": "t-ab12"}
	for i := 0; i+1 < len(kv); i += 2 {
		d[kv[i]] = kv[i+1]
	}
	if err := events.Emit(b.s.Home, kind, "sprint", b.s.Projects[0], d); err != nil {
		t.Fatal(err)
	}
	time.Sleep(2 * time.Millisecond)
}

const past, future, later = "2000-01-01T00:00:00.000Z", "2099-01-01T00:00:00.000Z", "2099-01-01T00:00:01.000Z"

func userLine(ts, text string) string {
	return `{"type":"user","timestamp":"` + ts + `","message":{"content":"` + text + `"}}`
}

func modelLine(ts, model string, side bool) string {
	s := "false"
	if side {
		s = "true"
	}
	return `{"type":"assistant","timestamp":"` + ts + `","isSidechain":` + s + `,"message":{"id":"m","model":"` + model + `","content":[]}}`
}

func (b *ruleBed) transcript(t *testing.T, lines ...string) {
	t.Helper()
	if err := os.WriteFile(b.s.Transcript, []byte(strings.Join(lines, "\n")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

// queued is Claude Code's record of something that arrived while the agent worked (copied from a real transcript, ids cut).
func queued(mode, origin string) string {
	return `{"isSidechain":false,"type":"attachment","timestamp":"` + future + `","attachment":{"type":"queued_command","prompt":"Yes push","commandMode":"` + mode + `","origin":{"kind":"` + origin + `"}}}`
}

func TestStopIgnored(t *testing.T) {
	turn := []string{userLine(past, "go"), modelLine(past, "claude-sonnet-5-5", false)}
	for _, c := range []struct {
		name    string
		lines   []string
		after   func(b *ruleBed, t *testing.T)
		refused bool
	}{
		{"an ignored ask", turn, nil, true},
		{"a tool result and a task notice are no prompt", append(turn, `{"type":"user","timestamp":"`+future+`","message":{"content":[{"type":"tool_result"}]}}`,
			userLine(future, "<task-notification> x"), `{"type":"user","timestamp":"`+future+`","origin":{"kind":"task-notification"},"message":{"content":"y"}}`), nil, true},
		{"a typed prompt", append(turn, userLine(future, "go on")), nil, false},
		{"a message typed mid-turn", append(turn, queued("prompt", "human")), nil, false},
		{"a compaction summary", append(turn, `{"type":"user","timestamp":"`+future+`","isCompactSummary":true,"message":{"content":"This session is being continued"}}`), nil, true},
		{"a task notice queued mid-turn", append(turn, queued("task-notification", "task-notification")), nil, true},
		{"another agent's queued message", append(turn, queued("prompt", "peer")), nil, true},
		{"a task notice that starts a turn", append(turn, `{"type":"user","timestamp":"`+future+`","origin":{"kind":"task-notification","producer":"session-task"},"promptSource":"system","message":{"content":"<task-notification>\n<task-id>x</task-id>"}}`), nil, true},
		{"no assistant line", []string{userLine(past, "go")}, nil, false},
		{"an outcome", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "session.fresh", "stage", "build", "outcome", "started") }, false},
		{"a gate ran", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "gate.started", "role", "reviewer") }, false},
		{"a row skipped by the light check", turn, func(b *ruleBed, t *testing.T) {
			b.emit(t, "wrapup.gate_finished", "gate", "doc-audit", "result", "skipped")
		}, true},
		{"a node the pipeline removed", turn, func(b *ruleBed, t *testing.T) {
			b.emit(t, "wrapup.gate_finished", "gate", "doc-audit", "result", "removed")
		}, true},
		{"a gate's cost recorded late", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "gate.cost", "role", "reviewer") }, true},
		{"a wrapup row that ran", turn, func(b *ruleBed, t *testing.T) {
			b.emit(t, "wrapup.gate_finished", "gate", "doc-audit", "result", "ran")
		}, false},
		{"a wrapup gate ran", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "wrapup.gate_started", "gate", "doc-audit") }, false},
		{"the close was asked", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "close.asked") }, false},
		{"a newer sprint", turn, func(b *ruleBed, t *testing.T) { b.emit(t, "sprint.started") }, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			b := newRuleBed(t)
			b.transcript(t, c.lines...)
			b.emit(t, "sprint.started")
			b.emit(t, "session.fresh", "stage", "build", "outcome", "asked")
			if c.after != nil {
				c.after(b, t)
			}
			if r, _ := CheckSession(b.s, "wrapup-start", true); (r != nil) != c.refused {
				t.Fatalf("refused = %v, want %v", r != nil, c.refused)
			}
			if r, _ := CheckSession(b.s, "status", false); r != nil {
				t.Fatal("a command that is not refusable was refused")
			}
		})
	}
}

func TestStageModel(t *testing.T) {
	before := []string{userLine(past, "go"), modelLine(past, "claude-opus-5-5", false)}
	after := func(model string, side bool) []string {
		return append(before, userLine(future, "continue"), modelLine(later, model, side))
	}
	for _, c := range []struct {
		name   string
		lines  []string
		reason string // "" = no warning
	}{
		{"same turn on another model", before, "same_turn"},
		{"another model answers the prompt", after("claude-opus-5-5", false), "after_prompt"},
		{"the alias's id", after("claude-sonnet-5-5", false), ""},
		{"a newer version of the family", after("claude-sonnet-5-6", false), ""},
		{"a sidechain answers the prompt first", append(before, userLine(future, "continue"), modelLine(later, "claude-opus-5-5", true), modelLine(later, "claude-sonnet-5-5", false)), ""},
		{"a sidechain is last in the same turn", []string{userLine(past, "go"), modelLine(past, "claude-sonnet-5-5", false), modelLine(past, "claude-opus-5-5", true)}, ""},
		{"a sidechain differs", append(after("claude-sonnet-5-5", false), modelLine(later, "claude-opus-5-5", true)), ""},
		{"no reply after the prompt", append(before, userLine(future, "continue")), ""},
		{"an unknown family", after("gpt-6-sol", false), ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			b := newRuleBed(t)
			b.transcript(t, c.lines...)
			b.emit(t, "sprint.started")
			b.emit(t, "plan.approved")
			_, m := CheckSession(b.s, "status", false)
			got := ""
			if m != nil {
				got = m.Reason
			}
			if got != c.reason {
				t.Fatalf("reason %q, want %q", got, c.reason)
			}
			if _, again := CheckSession(b.s, "status", false); again != nil {
				t.Fatalf("warned twice: %+v", again)
			}
		})
	}
	t.Run("a quick ticket has no same-turn warning", func(t *testing.T) {
		b := newRuleBed(t)
		b.s.Quick = true
		b.transcript(t, before...)
		b.emit(t, "plan.approved")
		if _, m := CheckSession(b.s, "status", false); m != nil {
			t.Fatalf("warned: %+v", m)
		}
		b.transcript(t, after("claude-opus-5-5", false)...)
		if _, m := CheckSession(b.s, "status", false); m == nil || m.Reason != "after_prompt" {
			t.Fatalf("no after-prompt warning: %+v", m)
		}
	})
}

// Another ticket's ask, or the same ticket id's in another project, is not this session's.
func TestStopIgnoredReadsOwnEventsOnly(t *testing.T) {
	for name, other := range map[string]struct{ ticket, project string }{"another ticket": {ticket: "t-zz99"}, "another project": {project: "other"}} {
		t.Run(name, func(t *testing.T) {
			b := newRuleBed(t)
			b.transcript(t, userLine(past, "go"), modelLine(past, "claude-sonnet-5-5", false))
			b.emit(t, "sprint.started")
			ticket, project := b.s.Ticket, b.s.Projects[0]
			if other.ticket != "" {
				ticket = other.ticket
			}
			if other.project != "" {
				project = t.TempDir()
			}
			if err := events.Emit(b.s.Home, "session.fresh", "sprint", project, map[string]string{"ticket": ticket, "stage": "build", "outcome": "asked"}); err != nil {
				t.Fatal(err)
			}
			if r, _ := CheckSession(b.s, "wrapup-start", true); r != nil {
				t.Fatalf("refused on %s's ask", name)
			}
		})
	}
}

// close.started is the second boundary: the Close model is judged then.
func TestStageModelAtClose(t *testing.T) {
	b := newRuleBed(t)
	b.s.Plan = "## Sign-off\nTier: normal | Build model: sonnet | Close model: opus\n"
	b.transcript(t, userLine(past, "go"), modelLine(past, "claude-sonnet-5-5", false))
	b.emit(t, "sprint.started")
	b.emit(t, "plan.approved")
	b.emit(t, "close.started")
	if _, m := CheckSession(b.s, "status", false); m == nil || m.Stage != "close" || m.Want != "opus" {
		t.Fatalf("no Close warning: %+v", m)
	}
}

// A transcript path is built only from a plain session id.
func TestTranscriptPath(t *testing.T) {
	cfg := t.TempDir()
	os.MkdirAll(filepath.Join(cfg, "projects", "-p"), 0o700)
	os.WriteFile(filepath.Join(cfg, "projects", "-p", "abc.jsonl"), nil, 0o600)
	if TranscriptPath(cfg, "abc") == "" {
		t.Fatal("not found")
	}
	for _, sid := range []string{"", "*", "../-p/abc", "a/b", "nope"} {
		if got := TranscriptPath(cfg, sid); got != "" {
			t.Errorf("%q found %s", sid, got)
		}
	}
}

// t-b098 C9: what `sprint rules` says of each rule. Protects `sprint rules [<ticket-id>]`.
func TestListSession(t *testing.T) {
	list := func(s *Session, notHere string) string {
		var w strings.Builder
		ListSession(&w, s, notHere)
		return w.String()
	}
	bare := list(nil, "")
	for _, r := range SessionRules {
		if !strings.Contains(bare, r.ID) || !strings.Contains(bare, "checked: "+r.When) || !strings.Contains(bare, r.Does) {
			t.Fatalf("rule %s is not listed in full:\n%s", r.ID, bare)
		}
	}
	if !strings.HasPrefix(bare, "Session rules:\n") || strings.Contains(bare, "state:") {
		t.Fatalf("a list with no ticket: %s", bare)
	}
	turn := []string{userLine(past, "go"), modelLine(past, "claude-sonnet-5-5", false)}
	states := func(b *ruleBed, notHere string) []string {
		var got []string
		for _, l := range strings.Split(list(&b.s, notHere), "\n") {
			if i := strings.Index(l, "state: "); i >= 0 {
				got = append(got, l[i+len("state: "):])
			}
		}
		return got
	}
	want := func(t *testing.T, b *ruleBed, notHere, ignored, model string) {
		t.Helper()
		got := states(b, notHere)
		if len(got) != 2 || got[0] != ignored || got[1] != model {
			t.Fatalf("states %q, want %q and %q", got, ignored, model)
		}
	}
	b := newRuleBed(t)
	b.transcript(t, turn...)
	b.emit(t, "sprint.started")
	want(t, b, "", "ok · last fired: never", "ok · last fired: never")
	if !strings.HasPrefix(list(&b.s, ""), "Session rules for t-ab12:\n") {
		t.Fatal("no ticket in the heading")
	}
	want(t, b, "not Claude Code", "not checked: not Claude Code · last fired: never", "not checked: not Claude Code · last fired: never")
	b.emit(t, "plan.approved")
	b.emit(t, "session.fresh", "stage", "build", "outcome", "asked")
	want(t, b, "", "firing · last fired: never", "ok · last fired: never")
	b.transcript(t, userLine(past, "go"), modelLine(past, "claude-opus-5-5", false))
	want(t, b, "", "firing · last fired: never", "firing · last fired: never")
	b.transcript(t, userLine(past, "go"))
	want(t, b, "", "not checked: no readable transcript · last fired: never", "not checked: no readable transcript · last fired: never")
	b.transcript(t, append(turn, userLine(future, "go on"))...)
	want(t, b, "", "ok · last fired: never", "not checked: no reply since the stage began · last fired: never")
	b.s.Plan = ""
	b.s.Models = map[string]any{}
	b.transcript(t, turn...)
	want(t, b, "", "firing · last fired: never", "not checked: model unknown · last fired: never")
	b.emit(t, "session.stop_ignored", "stage", "build", "command", "close")
	b.emit(t, "session.model_mismatch", "stage", "build", "model", "sonnet", "live", "x", "reason", "after_prompt")
	for _, l := range states(b, "") {
		if !strings.Contains(l, "last fired: "+time.Now().Format("2006-01-02 ")) {
			t.Fatalf("no firing time: %q", l)
		}
	}
}
