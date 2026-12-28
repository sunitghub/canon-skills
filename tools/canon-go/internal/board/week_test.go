package board

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Protects the desktop app's window (t-ac13): /desktop is the Cockpit shell through the same handle path as /cockpit (Host check,
// frame headers), and GET /api/v1/week, the status bar's "This week" line, counts the activity log as the criterion says.

func TestDesktopServesTheCockpitShellLikeCockpit(t *testing.T) {
	setupTestProject(t)
	shell := filepath.Join(t.TempDir(), "cockpit.html")
	if err := os.WriteFile(shell, []byte("<!DOCTYPE html><title>SHELLMARKER</title>"), 0o644); err != nil {
		t.Fatal(err)
	}
	saved := cockpitHTML
	cockpitHTML = shell
	t.Cleanup(func() { cockpitHTML = saved })
	desk, cock := v1Get(t, "GET", "/desktop?app=0.1.4", ""), v1Get(t, "GET", "/cockpit", "")
	if desk.Code != 200 || !strings.Contains(desk.Body.String(), "SHELLMARKER") || desk.Body.String() != cock.Body.String() {
		t.Fatalf("/desktop = %d %q, want the Cockpit shell as /cockpit serves it (%d)", desk.Code, desk.Body.String(), cock.Code)
	}
	for _, h := range []string{"X-Frame-Options", "Content-Security-Policy", "Content-Type"} {
		if desk.Header().Get(h) != cock.Header().Get(h) {
			t.Errorf("/desktop %s = %q, /cockpit has %q", h, desk.Header().Get(h), cock.Header().Get(h))
		}
	}
	if bad, ref := v1Get(t, "GET", "/desktop", "evil.example:8423"), v1Get(t, "GET", "/cockpit", "evil.example:8423"); bad.Code == 200 || bad.Code != ref.Code {
		t.Errorf("/desktop with a foreign Host = %d, /cockpit = %d: both must refuse it", bad.Code, ref.Code)
	}
}

func TestAPIv1WeekCountsClosedAndFirstTryVerdicts(t *testing.T) {
	home := t.TempDir()
	now := time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)
	day := func(d time.Time) string { return d.Format("2006-01-02") }
	ts := func(d time.Time) string { return d.Format("2006-01-02T15:04:05.000Z") }
	gate := func(at time.Time, project, ticket, role, verdict string) string {
		return giEv(ts(at), "mac", project, "gate.finished", "subagent-log", map[string]string{"role": role, "ticket": ticket, "verdict": verdict})
	}
	done := func(at time.Time, project, ticket string) string {
		return giEv(ts(at), "mac", project, "sprint.completed", "sprint", map[string]string{"ticket": ticket})
	}
	d2, d1, old := now.Add(-48*time.Hour), now.Add(-24*time.Hour), now.Add(-8*24*time.Hour)
	gcWrite(t, filepath.Join(home, "events", day(old)+".jsonl"),
		gate(old, "/p/one", "t-old1", "evaluator", "pass")+done(old, "/p/one", "t-old1")) // 8 days ago: outside the week
	gcWrite(t, filepath.Join(home, "events", day(d2)+".jsonl"),
		gate(d2, "/p/one", "t-aaaa", "evaluator", "pass")+ // pass, then fail: its first verdict passed
			gate(d2, "/p/one", "t-bbbb", "evaluator", "fail")+ // fail, then pass: not first try
			gate(d2, "/p/one", "t-gggg", "evaluator", "fail")+ // a second fail-then-pass, so counting the last verdict instead would read 3
			gate(d2, "/p/one", "t-cccc", "evaluator", "unknown")+ // no verdict: not evaluated
			gate(d2, "/p/one", "t-dddd", "reviewer", "YES")+ // a reviewer verdict is not the evaluator's
			done(d2, "/p/one", "t-aaaa"))
	gcWrite(t, filepath.Join(home, "events", day(d1)+".jsonl"),
		gate(d1, "/p/one", "t-aaaa", "evaluator", "fail")+
			gate(d1, "/p/one", "t-bbbb", "evaluator", "pass")+
			gate(d1, "/p/one", "t-gggg", "evaluator", "pass")+
			done(d1, "/p/one", "t-aaaa")+ // completed twice: closed once
			done(d1, "/p/one", "t-bbbb")+
			gate(d1, "/p/two", "t-aaaa", "evaluator", "pass")+ // another project, the same id: its own ticket
			done(d1, "/p/two", "t-aaaa"))
	// A day file older than the window is not opened (the route reads the week, not the whole retention): its in-window line,
	// which only a read would count, stays out.
	gcWrite(t, filepath.Join(home, "events", day(now.Add(-10*24*time.Hour))+".jsonl"), done(d1, "/p/one", "t-skip"))
	one, _ := weekSummary(home, weekDays, now, v1Scope("/p/one")) // one project: /p/two's t-aaaa is not counted
	if one["closed"] != 2 || one["evaluated"] != 3 || one["first_pass"] != 1 {
		t.Errorf("week for /p/one = %v, want closed 2, evaluated 3, first_pass 1", one)
	}
	got, _ := weekSummary(home, weekDays, now, nil)
	want := map[string]any{"days": 7, "closed": 3, "evaluated": 4, "first_pass": 2}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("week[%q] = %v, want %v (all: %v)", k, got[k], v, got)
		}
	}
	t.Setenv("CANON_HOME", t.TempDir()) // an empty log: zeros, the schema keys present
	w := v1Body(t, v1Get(t, "GET", "/api/v1/week", ""))
	for _, k := range v1Responses["/api/v1/week"] {
		if _, ok := w[k]; !ok {
			t.Errorf("/api/v1/week has no %q: %v", k, w)
		}
	}
	if w["closed"] != float64(0) || w["evaluated"] != float64(0) {
		t.Errorf("empty log: %v", w)
	}
}

func TestAPIv1TicketsServeTagsAndAgent(t *testing.T) {
	root := setupTestProject(t)
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: open\ntags: now,desktop\nrun_agent: copilot\n---\n# Title A\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-bbbb", "ticket.md"), "---\nid: t-bbbb\nstatus: open\n---\n# Title B\n")
	a := v1Body(t, v1Get(t, "GET", "/api/v1/tickets/t-aaaa", ""))["ticket"].(map[string]any)
	if a["tags"] != "now,desktop" || a["agent"] != "copilot" {
		t.Errorf("t-aaaa tags/agent = %v / %v, want now,desktop / copilot", a["tags"], a["agent"])
	}
	if _, leaked := a["run_agent"]; leaked {
		t.Errorf("run_agent is served under its own name: %v", a)
	}
	b := v1Body(t, v1Get(t, "GET", "/api/v1/tickets/t-bbbb", ""))["ticket"].(map[string]any)
	if _, ok := b["agent"]; ok {
		t.Errorf("a ticket with no run_agent serves agent: %v", b)
	}
}

// The route behind the desktop footer: ?project=<id> counts that project (its root and its worktree folder, so a sprint closed in a
// worktree counts), no project counts every one, and an unknown id is 400, as every events route answers.
func TestAPIv1WeekProjectScope(t *testing.T) {
	f := newEvFix(t)
	now := time.Now().UTC()
	done := func(project, ticket string) string {
		return giEv(now.Add(-time.Hour).Format("2006-01-02T15:04:05.000Z"), "mac", project, "sprint.completed", "sprint", map[string]string{"ticket": ticket})
	}
	f.append(now.Format("2006-01-02"), done(f.proj, "t-aaaa")+done(f.proj+"-worktrees/sprint-t-cccc", "t-cccc")+done("/elsewhere/app", "t-bbbb"))
	// outside the window on either side, so neither counts: 9 days old (in a file the window opens), and an hour ahead of now
	at := func(ts time.Time, ticket string) string {
		return giEv(ts.Format("2006-01-02T15:04:05.000Z"), "mac", f.proj, "sprint.completed", "sprint", map[string]string{"ticket": ticket})
	}
	f.append(now.Format("2006-01-02"), at(now.Add(-9*24*time.Hour), "t-old1"))
	f.append(now.Format("2006-01-02"), at(now.Add(time.Hour), "t-fut1"))
	if b := v1Body(t, v1Get(t, "GET", "/api/v1/week", "")); b["closed"] != float64(3) {
		t.Errorf("every project: %v, want closed 3", b)
	}
	if b := v1Body(t, v1Get(t, "GET", "/api/v1/week?project=", "")); b["closed"] != float64(2) || b["project"] != "" {
		t.Errorf("the board's project: %v, want closed 2 (its root and its worktree, not /elsewhere/app)", b)
	}
	if w := v1Get(t, "GET", "/api/v1/week?project=nope", ""); w.Code != 400 || strings.Contains(w.Body.String(), "closed") {
		t.Errorf("unknown project: status %d body %s, want 400 and no summary", w.Code, w.Body.String())
	}
}
