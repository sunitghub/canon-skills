package daemon

import (
	"encoding/json"
	"io"
	"io/fs"
	"math/rand"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// t-bdba. Prod path: /sessions `state`, `state_secs`, `bg_tasks`, `bg_shells`, read by the sidebar, the Agents list, Admin and the board cards.
// The rule: from the moment a turn ends until the next prompt or human input the state is done, counted from that end.
func TestTurnEndState(t *testing.T) {
	at := func(clock string) time.Time {
		v, err := time.Parse("2006-01-02 15:04:05", "2026-12-22 "+clock)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	claudeTrust := readMenuFixture(t, "claude-trust-menu.bin")
	menu := []byte("Do you want to allow this?\r\n1. Yes\r\n3. No (Esc)\r\n↑/↓ to navigate · enter to\r\nselect · esc to cancel\r\n")
	for _, c := range []struct {
		name  string
		se    *session
		now   string
		state string
		secs  int64
	}{
		{"5 s after the end, with fresh output (was: working)", &session{agent: "claude", status: "running", turnEndedAt: at("10:00:00"), lastActivity: at("10:00:01")}, "10:00:05", "done", 5},
		{"idle_prompt a minute later does not restart the count", &session{agent: "claude", status: "awaiting-input", statusSince: at("10:01:00"), turnEndedAt: at("10:00:00"), lastActivity: at("10:00:01")}, "10:01:30", "done", 90},
		{"a turn that began by itself after idle_prompt (was: done)", &session{agent: "claude", status: "awaiting-input", statusSince: at("10:01:00"), awaitingAt: at("10:01:00"), promptAt: at("10:02:00"), lastActivity: at("10:02:02")}, "10:02:03", "working", 1},
		{"the same, quiet", &session{agent: "claude", status: "awaiting-input", statusSince: at("10:01:00"), awaitingAt: at("10:01:00"), promptAt: at("10:02:00"), lastActivity: at("10:02:02")}, "10:02:32", "idle", 30},
		{"that turn interrupted (no Stop), then idle_prompt again", &session{agent: "claude", status: "awaiting-input", statusSince: at("10:01:00"), awaitingAt: at("10:04:00"), promptAt: at("10:02:00"), lastActivity: at("10:03:00")}, "10:04:10", "done", 10},
		{"a question from before the end is over", &session{agent: "claude", status: "needs-you", statusSince: at("09:59:00"), turnEndedAt: at("10:00:00"), lastActivity: at("10:00:00")}, "10:00:09", "done", 9},
		{"a question from before the end, a background agent running: it may be the agent's", &session{agent: "claude", status: "needs-you", statusSince: at("09:59:00"), turnEndedAt: at("10:00:00"), bgTasks: 2, bgShells: 1, lastActivity: at("10:00:00")}, "10:00:09", "needs-you", 69},
		{"the same with shells only", &session{agent: "claude", status: "needs-you", statusSince: at("09:59:00"), turnEndedAt: at("10:00:00"), bgTasks: 1, bgShells: 1, lastActivity: at("10:00:00")}, "10:00:09", "done", 9},
		{"a question asked after the end", &session{agent: "claude", status: "needs-you", statusSince: at("10:00:30"), turnEndedAt: at("10:00:00"), lastActivity: at("10:00:00")}, "10:00:40", "needs-you", 10},
		{"a menu on screen wins over the end", &session{agent: "claude", status: "running", turnEndedAt: at("10:00:00"), lastActivity: at("10:00:00"), buf: claudeTrust, cols: 120, rows: 40}, "10:00:40", "needs-you", 0},
		{"copilot, turn end read from its log", &session{agent: "copilot", status: "awaiting-input", statusSince: at("10:00:00"), lastActivity: at("10:00:01"), cols: 30, rows: 12}, "10:00:05", "done", 5},
		{"copilot's menu", &session{agent: "copilot", status: "running", lastActivity: at("10:00:01"), buf: menu, cols: 30, rows: 12}, "10:00:05", "needs-you", 0},
		{"pi has no hook", &session{agent: "pi", status: "running", lastActivity: at("10:00:01")}, "10:00:05", "working", 4},
		{"terminal has no hook", &session{agent: "term", status: "running", lastActivity: at("10:00:01")}, "10:00:21", "idle", 20},
		{"claude ended with Esc: no Stop", &session{agent: "claude", status: "running", lastActivity: at("10:00:01")}, "10:00:21", "idle", 20},
	} {
		if state, secs, _, _ := sessionStateLocked(c.se, at(c.now)); state != c.state || secs != c.secs {
			t.Errorf("%s: %s %d, want %s %d", c.name, state, secs, c.state, c.secs)
		}
	}
}

// setStatus records what the rule above reads: a repeated awaiting-input after a prompt, and a repeated question after a turn end.
func TestSetStatusRecordsRepeats(t *testing.T) {
	se := &session{agent: "claude", status: "running", subs: map[chan frame]struct{}{}}
	se.setStatus("awaiting-input")
	first := se.awaitingAt
	time.Sleep(2 * time.Millisecond)
	se.setStatus("awaiting-input")
	if first.IsZero() || !se.awaitingAt.Equal(first) {
		t.Fatalf("a repeat with no prompt between moved the time: %v -> %v", first, se.awaitingAt)
	}
	se.promptAt = time.Now()
	if st, _, _, _ := sessionStateLocked(se, time.Now()); st == "done" {
		t.Fatal("done after a newer prompt")
	}
	time.Sleep(2 * time.Millisecond)
	se.setStatus("awaiting-input")
	if st, _, _, _ := sessionStateLocked(se, time.Now()); st != "done" {
		t.Fatalf("idle_prompt after the prompt: %s, want done", st)
	}
	asked := time.Now().Add(-time.Minute)
	for name, se := range map[string]*session{"no turn end": {status: "needs-you", statusSince: asked}, "asked after the turn end": {status: "needs-you", statusSince: asked, turnEndedAt: asked.Add(-time.Second)}} {
		if se.setStatus("needs-you"); !se.statusSince.Equal(asked) {
			t.Errorf("%s: a repeat of the same question restarted its age", name)
		}
	}
	q := &session{agent: "claude", status: "needs-you", statusSince: time.Now().Add(-time.Minute), turnEndedAt: time.Now().Add(-time.Second), subs: map[chan frame]struct{}{}}
	if reapBlockedLocked(q) == "" { // it would type into the prompt, and Enter could approve it
		t.Fatal("Save & End took a session whose question may still be on screen")
	}
	q.setStatus("needs-you")
	if st, _, _, _ := sessionStateLocked(q, time.Now()); st != "needs-you" {
		t.Fatalf("a new question after the turn end: %s, want needs-you", st)
	}
}

// Another Stop hook can refuse the stop: the turn goes on with no prompt ping. Output that keeps coming is a turn; the repaints of a session at rest
// (one burst right after the end, then single chunks, as measured) are not.
func TestOutputAfterTurnEnd(t *testing.T) {
	end := time.Date(2026, 12, 22, 10, 0, 0, 0, time.UTC)
	at := func(ms int) time.Time { return end.Add(time.Duration(ms) * time.Millisecond) }
	run := func(times ...int) *session {
		se := &session{agent: "claude", status: "running", lastActivity: at(-100), outputRun: at(-60000), turnEndedAt: end, bgTasks: 1, bgShells: 1}
		for _, ms := range times {
			se.outputLocked(at(ms))
		}
		return se
	}
	every := func(from, to, step int) (l []int) {
		for ; from <= to; from += step {
			l = append(l, from)
		}
		return l
	}
	rest := run(10, 20, 30, 6500, 14500)
	if st, secs, _, _ := sessionStateLocked(rest, at(15000)); st != "done" || secs != 15 || rest.bgShells != 1 {
		t.Errorf("repaints at rest: %s %d shells=%d, want done 15 1", st, secs, rest.bgShells)
	}
	if st, _, _, _ := sessionStateLocked(run(every(0, 2800, 200)...), at(2900)); st != "done" {
		t.Errorf("2.8 s of output: %s, want done", st)
	}
	if st, _, _, _ := sessionStateLocked(run(every(1000, 60000, 2000)...), at(60500)); st != "done" {
		t.Errorf("a repaint every 2 s: %s, want done", st)
	}
	agent := &session{agent: "claude", status: "running", lastActivity: at(-100), turnEndedAt: end, bgTasks: 2, bgShells: 1}
	for _, ms := range every(0, 20000, 200) {
		agent.outputLocked(at(ms))
	}
	if st, _, _, _ := sessionStateLocked(agent, at(20000)); st != "done" || agent.bgTasks != 2 {
		t.Errorf("a background agent's animated row: %s tasks=%d, want done 2", st, agent.bgTasks)
	}
	on := run(every(1700, 5000, 200)...)
	if st, _, _, _ := sessionStateLocked(on, at(5000)); st != "working" || on.bgTasks != 0 {
		t.Errorf("a turn that went on: %s, want working", st)
	}
}

func TestTurnEndOverHTTP(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	bin, _, _ := fakeSprint(t)
	_, base, s := newTestServerWithAddr(t, bin)
	resp := startSession(t, base, "t-ab12", bootTok)
	var out struct{ Session, Token string }
	json.NewDecoder(resp.Body).Decode(&out)
	resp.Body.Close()
	s.mu.Lock()
	se := s.sessions[out.Session]
	s.mu.Unlock()
	do := func(method, action, tok, body string) int {
		req, _ := http.NewRequest(method, base+"/session/"+out.Session+"/"+action, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		r, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		r.Body.Close()
		return r.StatusCode
	}
	sessions := func() (map[string]any, string) {
		r, err := http.Get(base + "/sessions")
		if err != nil {
			t.Fatal(err)
		}
		defer r.Body.Close()
		raw, _ := io.ReadAll(r.Body)
		var rows []map[string]any
		if json.Unmarshal(raw, &rows) != nil || len(rows) != 1 {
			t.Fatalf("rows: %s", raw)
		}
		return rows[0], string(raw)
	}
	end := func(body string) map[string]any {
		t.Helper()
		if got := do("POST", "turn-end", se.statusToken, body); got != http.StatusNoContent {
			t.Fatalf("turn-end %.60q = %d, want 204", body, got)
		}
		r, _ := sessions()
		return r
	}
	for _, tok := range []string{"", "x", out.Token, bootTok} {
		if got := do("POST", "turn-end", tok, "{}"); got != http.StatusUnauthorized {
			t.Fatalf("token %q = %d, want 401", tok, got)
		}
	}
	if got := do("GET", "turn-end", se.statusToken, ""); got != http.StatusMethodNotAllowed {
		t.Fatalf("GET = %d, want 405", got)
	}
	if r, _ := sessions(); r["state"] == "done" {
		t.Fatalf("a refused post ended the turn: %v", r)
	}

	const mark = "MARKER-5d1c"
	real := `{"hook_event_name":"Stop","last_assistant_message":"` + mark + strings.Repeat("y", 100000) + `","background_tasks":[` +
		`{"id":"a","type":"shell","status":"running","description":"` + mark + `","command":"` + mark + `"},{"id":"b","type":"shell","status":"running"},` +
		`{"id":"c","type":"subagent","status":"running"},{"id":"d","type":"shell","status":"completed"}],"session_crons":[]}`
	r := end(real)
	if r["state"] != "done" || r["status"] != "running" || r["bg_tasks"] != 3.0 || r["bg_shells"] != 2.0 {
		t.Fatalf("three running, two shells: %v", r)
	}
	se.mu.Lock()
	stage := se.stage
	se.mu.Unlock()
	if stage != "plan" {
		t.Fatalf("a turn end moved the model stage to %q", stage)
	}
	// Save & End takes it: a running shell is not a working agent
	se.mu.Lock()
	why := reapBlockedLocked(se)
	st, _, _, _ := sessionStateLocked(se, time.Now())
	se.mu.Unlock()
	if why != "" || st != "done" {
		t.Fatalf("Save & End would refuse: %q %s", why, st)
	}
	if _, raw := sessions(); strings.Contains(raw, mark) {
		t.Fatal("task or message text is served by /sessions")
	}
	for _, dir := range []string{home, s.cfg.stateDir, s.cfg.projectRoot} {
		filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
			if err == nil && d.Type().IsRegular() {
				if b, _ := os.ReadFile(p); strings.Contains(string(b), mark) {
					t.Errorf("task or message text was stored in %s", p)
				}
			}
			return nil
		})
	}

	// cleared by the prompt ping, and by the human's input
	if got := do("POST", "prompt", se.statusToken, `{"prompt":"go on"}`); got != http.StatusNoContent {
		t.Fatal(got)
	}
	if r, _ := sessions(); r["state"] == "done" || r["bg_tasks"] != nil || r["bg_shells"] != nil {
		t.Fatalf("after the prompt ping: %v", r)
	}
	end(real)
	if got := do("POST", "input", out.Token, "x"); got != http.StatusNoContent {
		t.Fatal(got)
	}
	if r, _ := sessions(); r["state"] != "working" || r["bg_tasks"] != nil {
		t.Fatalf("after human input: %v", r)
	}

	// no list that can be read: done, with nothing claimed
	for _, body := range []string{"", "x", "null", "[]", "{}", `{"background_tasks":null}`, `{"background_tasks":3}`, `{"background_tasks":{"a":1}}`, `{"background_tasks":["shell"]}`,
		`{"background_tasks":[{"type":"shell","status":1}]}`, `{"background_tasks":[]}`, real[:len(real)-20], "\x00\xff", strings.Repeat("[", 20000),
		`{"last_assistant_message":"` + strings.Repeat("z", maxTurnEnd) + `","background_tasks":[{"type":"shell","status":"running"}]}`} {
		if r := end(body); r["state"] != "done" || r["bg_tasks"] != nil || r["bg_shells"] != nil {
			t.Errorf("body %.50q: %v, want done and no counts", body, r)
		}
	}
	rng := rand.New(rand.NewSource(20261222))
	bits := []string{"{", "}", "[", "]", `"background_tasks"`, ":", ",", `"type"`, `"shell"`, `"status"`, `"running"`, "null", "1e999", "\x00", "é", " "}
	for range 300 {
		var b strings.Builder
		for range rng.Intn(14) {
			b.WriteString(bits[rng.Intn(len(bits))])
		}
		if r := end(b.String()); r["state"] != "done" {
			t.Fatalf("body %q: %v", b.String(), r)
		}
	}
}

// The settings file a Claude session gets holds the Stop hook, its token only in the 0600 curl file.
func TestStopHookSettings(t *testing.T) {
	s := newServer(config{token: bootTok, addr: "127.0.0.1:8455", projectRoot: t.TempDir(), stateDir: t.TempDir()})
	dir, err := s.writeHookSettings("sid123", "sess-token-abc")
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(filepath.Join(dir, "settings.json"))
	var parsed struct {
		Hooks map[string][]struct {
			Hooks []struct{ Type, Command string }
		}
	}
	if json.Unmarshal(raw, &parsed) != nil || len(parsed.Hooks["Stop"]) != 1 || len(parsed.Hooks["Stop"][0].Hooks) != 1 ||
		!strings.Contains(parsed.Hooks["Stop"][0].Hooks[0].Command, "turn-end.conf") || !strings.HasSuffix(parsed.Hooks["Stop"][0].Hooks[0].Command, "|| true") {
		t.Fatalf("Stop hook: %s", raw)
	}
	if h := parsed.Hooks["Stop"][0].Hooks[0]; h.Type != "command" || h.Command != "curl -K "+shellQuote(filepath.Join(dir, "turn-end.conf"))+" >/dev/null 2>&1 || true" {
		t.Errorf("Stop hook = %+v", h)
	}
	if strings.Contains(string(raw), "sess-token-abc") {
		t.Fatal("the token is in settings.json")
	}
	p := filepath.Join(dir, "turn-end.conf")
	c, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`/session/sid123/turn-end"`, "Bearer sess-token-abc", `data-binary = "@-"`, "max-time = 3", `noproxy = "*"`} {
		if !strings.Contains(string(c), want) {
			t.Errorf("turn-end.conf lacks %s: %s", want, c)
		}
	}
}
