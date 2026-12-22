package daemon

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// t-9cc4: each poll of /sessions records the full model id Claude's MAIN transcript names, under the stage the ticket was in when the message
// was sent (its own events, not the session's lagging stage), once per stage and model. Protects GET /sessions and the card's versions.
func TestSessionsPollRecordsTheSeenModel(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	cfg := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", cfg)
	old := seenModelEvery
	seenModelEvery = 0
	t.Cleanup(func() { seenModelEvery = old })
	s, se, _ := buildSwitchSession(t, "Tier: normal")
	se.mu.Lock()
	conv := se.convID
	se.mu.Unlock()
	if conv == "" {
		t.Fatal("the session has no conversation id")
	}
	dir := filepath.Join(cfg, "projects", "-x")
	sub := filepath.Join(dir, conv, "subagents")
	os.MkdirAll(sub, 0o755)
	n := 0
	say := func(path, model string, at time.Time) {
		t.Helper()
		n++
		f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY|os.O_CREATE, 0o644)
		if err != nil {
			t.Fatal(err)
		}
		f.WriteString(`{"type":"assistant","timestamp":"` + at.UTC().Format("2006-01-02T15:04:05.000Z") + `","message":{"id":"m` + strings.Repeat("x", n) + `","model":"` + model + `","content":[]}}` + "\n")
		f.Close()
	}
	main := filepath.Join(dir, conv+".jsonl")
	poll := func() []string {
		s.handleSessions(httptest.NewRecorder(), httptest.NewRequest("GET", "/sessions", nil))
		var seen []string
		for _, l := range strings.Split(todaysEvents(t), "\n") {
			if !strings.Contains(l, `"line":"seen"`) {
				continue
			}
			pick := func(k string) string {
				_, r, _ := strings.Cut(l, `"`+k+`":"`)
				v, _, _ := strings.Cut(r, `"`)
				return v
			}
			seen = append(seen, pick("stage")+"="+pick("model"))
		}
		return seen
	}
	want := func(step string, w ...string) {
		t.Helper()
		if got := poll(); strings.Join(got, " ") != strings.Join(w, " ") {
			t.Fatalf("%s: recorded %v, want %v", step, got, w)
		}
	}
	say(main, "claude-opus-5-6", se.started.Add(-time.Hour))
	want("a message from before the session")
	say(main, "claude-opus-5-6", time.Now())
	want("before the sprint started")
	time.Sleep(2 * time.Millisecond)
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	want("no message since the start")
	say(filepath.Join(sub, "agent-a.jsonl"), "claude-haiku-5-5", time.Now())
	want("a sub-agent's message")
	say(main, "<synthetic>", time.Now())
	say(main, "opus", time.Now())
	want("no full id")
	say(main, "claude-opus-5-6", time.Now())
	want("plan", "plan=claude-opus-5-6")
	want("a repeat poll", "plan=claude-opus-5-6")
	say(main, "claude-opus-5-6", time.Now())
	want("the same model again", "plan=claude-opus-5-6")
	time.Sleep(2 * time.Millisecond)
	logSprintEvent(t, "plan.approved", se.projectRoot, "t-ab12")
	say(main, "claude-sonnet-5-6", time.Now()) // the session's own stage still says plan: switchStage never ran
	want("after the approval", "plan=claude-opus-5-6", "build=claude-sonnet-5-6")
	time.Sleep(2 * time.Millisecond)
	logSprintEvent(t, "close.started", se.projectRoot, "t-ab12")
	say(main, "claude-opus-5-6", time.Now())
	want("the close", "plan=claude-opus-5-6", "build=claude-sonnet-5-6", "close=claude-opus-5-6")
	time.Sleep(2 * time.Millisecond)
	logSprintEvent(t, "sprint.completed", se.projectRoot, "t-ab12")
	say(main, "claude-fable-5-2", time.Now())
	want("after Done", "plan=claude-opus-5-6", "build=claude-sonnet-5-6", "close=claude-opus-5-6")
}

// t-9cc4: a poll soon after the last look reads no log, and the message it skipped is recorded by a later one. Protects GET /sessions' cost.
func TestSeenModelIsThrottledNotLost(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	s, se, _ := buildSwitchSession(t, "Tier: normal")
	logSprintEvent(t, "sprint.started", se.projectRoot, "t-ab12")
	se.seenCheck = time.Now()
	m := &sessionMeter{mainModel: "claude-opus-5-6", mainAt: time.Now()}
	s.seenModelEvent(se.sid, m)
	if strings.Contains(todaysEvents(t), `"line":"seen"`) {
		t.Fatal("recorded inside the wait")
	}
	se.seenCheck = time.Now().Add(-seenModelEvery)
	s.seenModelEvent(se.sid, m)
	if !strings.Contains(todaysEvents(t), `"line":"seen"`) {
		t.Fatal("the skipped message was lost")
	}
	if time.Since(se.seenCheck) > time.Minute || !se.seenAt.Equal(m.mainAt) {
		t.Fatal("the look was not remembered: the next poll reads the log again")
	}
}

// t-9cc4: the stage is the one the message was sent in, whenever it is first polled, and only this ticket's events in this project count.
// Protects GET /sessions: Plan's model is never logged as Build's.
func TestSeenModelStageIsTheMessagesOwn(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	s, se, _ := buildSwitchSession(t, "Tier: normal")
	step := func(kind, root, ticket string) {
		time.Sleep(2 * time.Millisecond)
		logSprintEvent(t, kind, root, ticket)
		time.Sleep(2 * time.Millisecond)
	}
	step("sprint.started", se.projectRoot, "t-ab12")
	sent := time.Now()
	step("plan.approved", se.projectRoot, "t-zzzz")
	step("close.started", t.TempDir(), "t-ab12")
	if stage, _ := s.ticketStageAt(se.projectRoot, "t-ab12", time.Now()); stage != "plan" {
		t.Fatalf("another ticket's or project's event moved the stage to %q", stage)
	}
	step("plan.approved", se.projectRoot, "t-ab12")
	s.seenModelEvent(se.sid, &sessionMeter{mainModel: "claude-opus-5-6", mainAt: sent})
	got := todaysEvents(t)
	if !strings.Contains(got, `"line":"seen"`) || strings.Contains(got, `"stage":"build"`) || !strings.Contains(got, `"stage":"plan"`) {
		t.Fatalf("a message sent before the approval, polled after it: %s", got)
	}
	if stage, _ := s.ticketStageAt(se.projectRoot, "t-none", time.Now()); stage != "" {
		t.Fatalf("a ticket with no sprint has stage %q", stage)
	}
	n := strings.Count(got, `"line":"seen"`)
	s.seenModelEvent(se.sid, nil)
	s.seenModelEvent(se.sid, &sessionMeter{mainAt: time.Now()})
	s.seenModelEvent("gone", &sessionMeter{mainModel: "claude-opus-5-6", mainAt: time.Now()})
	if m := strings.Count(todaysEvents(t), `"line":"seen"`); m != n {
		t.Fatalf("no meter, no model or no session recorded %d more", m-n)
	}
}
