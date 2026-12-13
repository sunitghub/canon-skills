package daemon

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const bridgeURL = "https://claude.ai/code/session_SECRETURL"

func bridgeLine(at time.Time) string {
	return `{"type":"system","subtype":"bridge_status","content":"/remote-control is active · ` + bridgeURL + `","url":"` + bridgeURL + `","timestamp":"` +
		at.UTC().Format("2006-01-02T15:04:05.000Z") + `","sessionId":"acct-org-uuid"}` + "\n"
}

// t-94ca. Protects the /sessions row's `remote` field (meter.go + main.go), which the desktop session card and sidebar icon read.
func TestRemoteVerdict(t *testing.T) {
	spawn := time.Date(2026, 12, 13, 10, 0, 0, 0, time.UTC)
	seen := spawn.Add(time.Second)
	cases := []struct {
		name    string
		flagged bool
		m       *sessionMeter
		first   time.Time
		now     time.Time
		want    string
	}{
		{"flag not passed", false, &sessionMeter{}, seen, spawn.Add(time.Hour), ""},
		{"no transcript yet", true, nil, time.Time{}, spawn.Add(time.Hour), "requested"},
		{"accepted", true, &sessionMeter{bridgeAt: spawn.Add(6 * time.Second)}, seen, spawn.Add(time.Hour), "accepted"},
		{"within grace, no line", true, &sessionMeter{}, seen, seen.Add(remoteGrace), "requested"},
		{"past grace, no line", true, &sessionMeter{}, seen, seen.Add(remoteGrace + time.Second), "not-accepted"},
		{"stale line from before the start (resume)", true, &sessionMeter{bridgeAt: spawn.Add(-time.Hour)}, seen, seen.Add(time.Minute), "not-accepted"},
		{"stale line inside grace", true, &sessionMeter{bridgeAt: spawn.Add(-time.Hour)}, seen, seen.Add(time.Second), "requested"},
	}
	for _, c := range cases {
		if got := remoteVerdict(c.flagged, spawn, c.m, c.first, c.now); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

// t-94ca. Protects the event log: session.remote_control gets accepted / not-accepted once per session, never the URL or ids,
// read from the transcript through /sessions.
func TestRemoteVerdictSessionsAndEvent(t *testing.T) {
	cfg := t.TempDir()
	t.Setenv("CLAUDE_CONFIG_DIR", cfg)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	dir := filepath.Join(cfg, "projects", "-x")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	s := newServer(config{token: bootTok, projectRoot: root, stateDir: t.TempDir()})
	now := time.Now()
	add := func(sid, conv string, remote bool, started time.Time) {
		s.sessions[sid] = &session{sid: sid, projectRoot: root, cwd: root, agent: "claude", convID: conv, remoteOn: remote, status: "running",
			started: started, subs: map[chan frame]struct{}{}, lastActivity: time.Now(), statusSince: time.Now()}
	}
	add("acc", "c-acc", true, now.Add(-time.Minute))
	add("ref", "c-ref", true, now.Add(-2*time.Minute))
	add("off", "c-off", false, now.Add(-2*time.Minute))
	add("wait", "c-wait", true, now.Add(-time.Minute))
	user := `{"type":"user","message":{"content":"hi"}}` + "\n"
	os.WriteFile(filepath.Join(dir, "c-acc.jsonl"), []byte(user+bridgeLine(now.Add(-50*time.Second))), 0o644)
	os.WriteFile(filepath.Join(dir, "c-ref.jsonl"), []byte(user+bridgeLine(now.Add(-3*time.Hour))), 0o644) // a resume: the old run's line
	os.WriteFile(filepath.Join(dir, "c-off.jsonl"), []byte(user), 0o644)
	read := func() map[string]string {
		rec := httptest.NewRecorder()
		s.handleSessions(rec, httptest.NewRequest("GET", "/sessions", nil))
		if strings.Contains(rec.Body.String(), bridgeURL) || strings.Contains(rec.Body.String(), "acct-org-uuid") {
			t.Fatalf("/sessions leaks the bridge line: %s", rec.Body.String())
		}
		var rows []struct{ Session, Remote string }
		if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
			t.Fatal(err)
		}
		m := map[string]string{}
		for _, r := range rows {
			m[r.Session] = r.Remote
		}
		return m
	}
	got := read()
	if got["acc"] != "accepted" || got["off"] != "" || got["wait"] != "requested" || got["ref"] != "requested" {
		t.Fatalf("first poll: %v", got)
	}
	// the refused session's transcript was first seen more than the grace ago
	meterMu.Lock()
	meterCache["c-ref"].firstSeen = now.Add(-remoteGrace - time.Second)
	meterMu.Unlock()
	for i := 0; i < 2; i++ {
		got = read()
	}
	if got["acc"] != "accepted" || got["ref"] != "not-accepted" || got["wait"] != "requested" {
		t.Fatalf("later polls: %v", got)
	}
	ev, _ := os.ReadFile(filepath.Join(home, "events", time.Now().UTC().Format("2006-01-02")+".jsonl"))
	for _, c := range []struct{ sid, state string }{{"acc", "accepted"}, {"ref", "not-accepted"}} {
		n := 0
		for _, l := range strings.Split(string(ev), "\n") {
			if strings.Contains(l, `"kind":"session.remote_control"`) && strings.Contains(l, `"session":"`+c.sid+`"`) {
				n++
				if !strings.Contains(l, `"state":"`+c.state+`"`) {
					t.Errorf("%s: wrong state in %s", c.sid, l)
				}
			}
		}
		if n != 1 {
			t.Errorf("%s: %d events, want exactly 1", c.sid, n)
		}
	}
	if strings.Contains(string(ev), bridgeURL) || strings.Contains(string(ev), "acct-org-uuid") {
		t.Fatalf("event log holds the bridge line's URL or ids: %s", ev)
	}
}
