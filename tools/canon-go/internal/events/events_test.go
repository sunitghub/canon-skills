package events

import (
	"bufio"
	"canon/internal/machine"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"canon/internal/settings"
)

// Protects every emitter (tkt, sprint, the board): the v1 line shape and its limits.
func TestLineShapeAndLimits(t *testing.T) {
	at := time.Date(2026, 10, 20, 7, 8, 9, 123e6, time.UTC)
	b, err := Line("ticket.created", "tkt", "/p", map[string]string{"ticket": "t-abcd", "title": strings.Repeat("é", 300), "type": "task", "priority": "1"}, at)
	if err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(b, &got); err != nil {
		t.Fatal(err)
	}
	if len(got) != 8 || got["host"] != machine.Host() || got["schema"] != float64(1) || got["kind"] != "ticket.created" || got["source"] != "tkt" || got["project"] != "/p" || got["ts"] != "2026-10-20T07:08:09.123Z" {
		t.Fatalf("shape: %v", got)
	}
	if id, _ := got["id"].(string); len(id) != 16 {
		t.Errorf("id %q", id)
	}
	if title := got["data"].(map[string]any)["title"].(string); len([]rune(title)) != 200 {
		t.Errorf("title not cut to 200 runes: %d", len([]rune(title)))
	}
	// t-b6ad: sprint.cost's builder is cut to 80 characters and same_model to 24.
	cb, err := Line("sprint.cost", "sprint", "/p", map[string]string{"ticket": "t-abcd", "builder": strings.Repeat("m", 120), "same_model": strings.Repeat("e", 60)}, at)
	if err != nil {
		t.Fatal(err)
	}
	var cg map[string]any
	if err := json.Unmarshal(cb, &cg); err != nil {
		t.Fatal(err)
	}
	cd := cg["data"].(map[string]any)
	if len(cd["builder"].(string)) != 80 || len(cd["same_model"].(string)) != 24 {
		t.Errorf("sprint.cost builder / same_model not cut to 80 / 24: %v", cd)
	}
	for name, c := range map[string]struct {
		kind, source string
		data         map[string]string
	}{
		"unknown kind":   {"ticket.deleted", "tkt", nil},
		"unknown source": {"ticket.closed", "cron", map[string]string{"ticket": "t-a"}},
		"unknown field":  {"ticket.closed", "tkt", map[string]string{"ticket": "t-a", "body": "x"}},
	} {
		if _, err := Line(c.kind, c.source, "/p", c.data, at); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	// a 60 KB value never lands whole
	b, _ = Line("ticket.created", "board", "/p", map[string]string{"ticket": "t-a", "title": strings.Repeat("x", 60000)}, at)
	if len(b) > 2048 {
		t.Errorf("60 KB title gave a %d-byte line", len(b))
	}
}

func readAll(t *testing.T, dir string) []map[string]any {
	t.Helper()
	files, _ := filepath.Glob(filepath.Join(dir, "*.jsonl"))
	var out []map[string]any
	for _, f := range files { // name order = day order
		if filepath.Base(f) == sealsName {
			continue
		}
		fh, err := os.Open(f)
		if err != nil {
			t.Fatal(err)
		}
		sc := bufio.NewScanner(fh)
		sc.Buffer(make([]byte, 64*1024), 1<<20)
		for sc.Scan() {
			var m map[string]any
			if err := json.Unmarshal(sc.Bytes(), &m); err != nil {
				t.Fatalf("%s: torn line %q", f, sc.Text())
			}
			out = append(out, m)
		}
		fh.Close()
	}
	return out
}

// Protects the dated files: events land in their UTC day, a reader in name-then-line order sees each once, and the
// first write of a day deletes files past retention (only day-shaped names).
func TestDayFilesAndRetention(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	// 2026-09-20 is exactly 30 days before 10-20 (the default retention): kept; look-alike names are never touched, however old they look
	for _, keep := range []string{"2026-09-20.jsonl", "2026-09-21.jsonl", "notes.txt", "emit-errors.log", "x2001-01-01.jsonl", "2001-01-01.jsonl.bak", "2001-13-45.jsonl"} {
		os.WriteFile(filepath.Join(dir, keep), []byte(""), 0o600)
	}
	os.WriteFile(filepath.Join(dir, "2026-09-19.jsonl"), []byte(""), 0o600) // 31 days: deleted
	for _, ts := range []string{"2026-10-19T23:59:59.900Z", "2026-10-20T00:00:00.100Z", "2026-10-20T00:00:01Z"} {
		t.Setenv("CANON_EVENTS_CLOCK", ts)
		if err := Emit(home, "ticket.closed", "tkt", "/p", map[string]string{"ticket": "t-" + ts[17:19]}); err != nil {
			t.Fatal(err)
		}
	}
	for name, want := range map[string]bool{"2026-09-19.jsonl": false, "2026-09-20.jsonl": true, "2026-09-21.jsonl": true, "notes.txt": true,
		"x2001-01-01.jsonl": true, "2001-01-01.jsonl.bak": true, "2001-13-45.jsonl": true, "2026-10-19.jsonl": true, "2026-10-20.jsonl": true} {
		_, err := os.Stat(filepath.Join(dir, name))
		if _, gzErr := os.Stat(filepath.Join(dir, name+".gz")); gzErr == nil { // a sealed day older than 7 days is gzipped
			err = nil
		}
		if (err == nil) != want {
			t.Errorf("%s present=%v, want %v", name, err == nil, want)
		}
	}
	var all []map[string]any
	for _, m := range readAll(t, dir) {
		if m["kind"] == "ticket.closed" { // the maintenance also wrote its log.pruned event for the removed day
			all = append(all, m)
		}
	}
	if len(all) != 3 || all[0]["ts"] != "2026-10-19T23:59:59.900Z" || all[2]["ts"] != "2026-10-20T00:00:01.000Z" {
		t.Errorf("events across midnight: %v", all)
	}
}

// Protects concurrent writers: whole lines, none lost.
func TestConcurrentEmit(t *testing.T) {
	home := t.TempDir()
	var wg sync.WaitGroup
	for w := 0; w < 16; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 200; i++ {
				Emit(home, "ticket.created", "board", strings.Repeat("/p", 400), map[string]string{"ticket": "t-x", "title": strings.Repeat("t", 200)})
			}
		}()
	}
	wg.Wait()
	if n := len(readAll(t, filepath.Join(home, "events"))); n != 3200 {
		t.Errorf("%d events, want 3200", n)
	}
}

// Protects observer-only: an unwritable folder fails quietly (an error to ignore), creates nothing, panics nothing.
func TestEmitFailsQuietly(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root writes anywhere")
	}
	home := t.TempDir()
	os.Chmod(home, 0o500)
	defer os.Chmod(home, 0o700)
	if err := Emit(home, "ticket.closed", "tkt", "/p", map[string]string{"ticket": "t-a"}); err == nil {
		t.Error("an unwritable home reported success")
	}
	if err := Emit("", "ticket.closed", "tkt", "/p", nil); err == nil {
		t.Error("no home reported success")
	}
}

// Protects where events go when CANON_HOME is unset, and that every documented kind is in the table (docs/plugins.md).
func TestHomeAndKinds(t *testing.T) {
	t.Setenv("CANON_HOME", "")
	t.Setenv("HOME", "/somewhere")
	if got := Home(); got != filepath.Join("/somewhere", ".canon") {
		t.Errorf("Home() = %q", got)
	}
	t.Setenv("CANON_HOME", "/pinned")
	if got := Home(); got != "/pinned" {
		t.Errorf("Home() with CANON_HOME = %q", got)
	}
	want := "branch.merged budget.exceeded budget.warned build.switch callers.listed close.asked close.confirmed close.declined close.started complete.refused complete.started context.threshold eval.compared evidence.refused evidence.stamped evidence.started gate.cost gate.finding gate.finished gate.rejected gate.started github.merged github.previewed github.results_imported github.sent github.synced implement.started integrity.restored log.deleted log.pruned machine.seen manual_qa.recorded model.default plan.approved plan.written rule.deviation session.exited session.fresh session.github session.model session.model_mismatch session.needs_you session.remote_control session.saved session.stop_ignored setting.changed sprint.completed sprint.cost sprint.started step.cost terminal.su_denied terminal.su_expired terminal.su_granted terminal.su_prompted terminal.tkt test.run test.suite ticket.closed ticket.created ticket.status_changed wrapup.gate_finished wrapup.gate_started"
	if got := strings.Join(Kinds(), " "); got != want {
		t.Errorf("kinds %q, want %q", got, want)
	}
}

// Protects emit-errors.log from growing without bound when events keep failing.
func TestErrorsLogCap(t *testing.T) {
	home := t.TempDir()
	os.MkdirAll(filepath.Join(home, "events"), 0o700)
	log := filepath.Join(home, "events", "emit-errors.log")
	Emit(home, "ticket.nope", "tkt", "/p", nil)
	if b, _ := os.ReadFile(log); !strings.Contains(string(b), `unknown event kind "ticket.nope"`) {
		t.Fatalf("failure not noted: %q", b)
	}
	os.WriteFile(log, make([]byte, errorsLogMax+1), 0o600)
	Emit(home, "ticket.nope", "tkt", "/p", nil)
	if st, _ := os.Stat(log); st.Size() != errorsLogMax+1 {
		t.Errorf("a full log grew to %d", st.Size())
	}
}

// Protects the v1 contract in docs/plugins.md: each kind takes exactly its documented fields, and every documented
// source is accepted (t-8854's kinds; a dropped or renamed field would break t-0b89/t-4c09 readers).
func TestKindFieldsAndSources(t *testing.T) {
	at := time.Date(2026, 10, 20, 0, 0, 0, 0, time.UTC)
	for kind, fields := range map[string][]string{
		"ticket.created":        {"ticket", "title", "type", "priority"},
		"ticket.status_changed": {"ticket", "from", "to"},
		"ticket.closed":         {"ticket"},
		"sprint.started":        {"ticket", "gate_agents", "run_preset", "run_agent", "run_pipeline", "base"}, // t-7a51 base
		"sprint.completed":      {"ticket", "door", "door_why", "pipeline_added", "head"},                     // t-7932, t-9588
		"gate.started":          {"ticket", "role", "attempt", "docs", "model"},                               // t-e7f6
		"gate.finished":         {"ticket", "role", "verdict", "model", "tokens", "usage", "minutes", "tier", "agent", "act_on", "model_id"},
		"evidence.started":      {"ticket", "name", "heavy"}, // t-9cc4
		"evidence.refused":      {"ticket", "name", "heavy"},
		"complete.started":      {"ticket"},
		"complete.refused":      {"ticket"},
		"evidence.stamped":      {"ticket", "name", "exit", "seconds", "heavy"},                                                             // t-9113
		"test.run":              {"run_id", "trigger", "name", "ticket", "tree", "version", "scope", "suites", "failed", "exit", "seconds"}, // t-fe6e
		"test.suite":            {"run_id", "label", "seconds", "failed"},                                                                   // t-fe6e
		"rule.deviation":        {"ticket", "rule", "file", "lines", "tool_use"},                                                            // t-8bf0
		"sprint.cost": {"ticket", "planning", "implementation", "gates", "cache_read", "turns", "gate_runs", "models", "builder", "same_model", // t-7e26, t-b6ad
			"plan_calls", "plan_input", "plan_cache_read", "plan_cache_write", "plan_output", "plan_peak", // t-0829: the main session per phase
			"build_calls", "build_input", "build_cache_read", "build_cache_write", "build_output", "build_peak",
			"close_calls", "close_input", "close_cache_read", "close_cache_write", "close_output", "close_peak"},
		"gate.cost": {"ticket", "agent_id", "role", "agent_type", "model", "calls", "input", "cache_read", "cache_write", "output", "peak", // t-0829
			"floor", "growth", "tool_calls", "tools", "minutes", "cost_usd", "unpriced", "denied_tools", "start", "effort", "thinking"}, // t-0abe, t-7b20
		"step.cost": {"ticket", "step", "calls", "input", "cache_read", "cache_write", "output", "peak", "floor", "growth", "tool_calls", "tools", // t-0abe
			"user_turns", "models", "minutes", "cost_usd", "unpriced", "denied_tools", "start", "effort", "thinking"},
		"gate.finding":           {"ticket", "role", "class", "file", "line", "listed", "seen", "head"},
		"callers.listed":         {"ticket", "when", "names", "places", "tests", "ms", "result"}, // t-ec73
		"gate.rejected":          {"ticket", "role", "reason", "check"},
		"budget.warned":          {"ticket", "cap", "used", "limit", "unit", "stage"}, // t-c990
		"budget.exceeded":        {"ticket", "cap", "used", "limit", "unit", "stage"},
		"session.needs_you":      {"session", "ticket", "agent"},
		"session.exited":         {"session", "ticket", "agent", "reason", "models", "peak_context_pct", "tokens_new", "turns"},
		"session.saved":          {"session", "ticket", "agent", "by"},
		"session.github":         {"session", "ticket", "agent", "state"},
		"session.remote_control": {"session", "ticket", "agent", "state"},
		"session.stop_ignored":   {"ticket", "stage", "command"},
		"session.model_mismatch": {"ticket", "stage", "model", "live", "reason"},
		"session.model":          {"session", "ticket", "agent", "stage", "model", "line"}, // t-1d4a
		// t-4c09 audit kinds
		"plan.approved":           {"ticket", "tier"},
		"close.confirmed":         {"ticket", "tier", "check"}, // t-7a51
		"close.asked":             {"ticket"},                  // t-fdab
		"close.declined":          {"ticket"},                  // t-fdab
		"github.sent":             {"ticket", "issue"},
		"github.previewed":        {"ticket", "part", "ms", "ok", "hint"}, // t-74e5
		"github.results_imported": {"ticket", "pr"},
		"github.merged":           {"ticket", "pr", "sha"},
		"branch.merged":           {"ticket", "branch", "sha"},
		"github.synced":           {"count"},
		"setting.changed":         {"name", "old", "new"},
		"implement.started":       {"ticket", "session", "agent", "model", "tier", "source"},
		"build.switch":            {"ticket", "session", "agent", "line", "outcome", "reason", "attempts", "quiet_ms"},
		"close.started":           {"ticket"},
		"manual_qa.recorded":      {"ticket", "result", "by"},
		"eval.compared":           {"ticket", "model", "disagreements"},
		"integrity.restored":      {"item", "count"},
		"context.threshold":       {"session", "ticket", "agent", "pct"},
		"log.pruned":              {"from", "to", "files", "last_seal"},
		// t-57ab restricted terminal
		"terminal.su_prompted": {"session", "ticket"},
		"terminal.su_granted":  {"session", "ticket", "minutes"},
		"terminal.su_denied":   {"session", "ticket", "reason"},
		"terminal.su_expired":  {"session", "ticket", "how"},
		"terminal.tkt":         {"session", "ticket", "sub"},
		// t-5ef8 sprint progress card
		"plan.written":         {"ticket", "tier"},
		"wrapup.gate_started":  {"ticket", "gate"},
		"wrapup.gate_finished": {"ticket", "gate", "result"},
	} {
		data := map[string]string{}
		for _, f := range fields {
			data[f] = "x"
		}
		if _, err := Line(kind, "tkt", "/p", data, at); err != nil {
			t.Errorf("%s with its documented fields: %v", kind, err)
		}
		if _, err := Line(kind, "tkt", "/p", map[string]string{"extra": "x"}, at); err == nil {
			t.Errorf("%s accepted an undocumented field", kind)
		}
	}
	for _, src := range []string{"tkt", "sprint", "board", "gate-snapshot", "subagent-log", "daemon", "evidence"} {
		if _, err := Line("ticket.closed", src, "/p", nil, at); err != nil {
			t.Errorf("source %s refused: %v", src, err)
		}
	}
}

// Protects the door sprint complete records (t-7932): sprint.completed keeps door and door_why, and door_why is cut to 200 runes.
func TestSprintCompletedDoor(t *testing.T) {
	at := time.Date(2026, 11, 30, 0, 0, 0, 0, time.UTC)
	b, err := Line("sprint.completed", "sprint", "/p", map[string]string{"ticket": "t-abcd", "door": "one-way", "door_why": strings.Repeat("w", 300)}, at)
	if err != nil {
		t.Fatal(err)
	}
	var got struct{ Data map[string]string }
	if err := json.Unmarshal(b, &got); err != nil {
		t.Fatal(err)
	}
	if got.Data["door"] != "one-way" || len([]rune(got.Data["door_why"])) != 200 {
		t.Errorf("door fields: %v", got.Data)
	}
}

// Protects Factory > GitHub's "Last synced" (GET /api/github/intake, t-9641): Latest picks the newest valid matching line
// across day files and skips everything a writer other than Emit could leave there.
func TestLatestPicksNewestValidLine(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	ok := func(id, ts, project, count string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"github.synced","source":"tkt","project":"` + project + `","data":{"count":"` + count + `"}}`
	}
	write := func(name string, lines ...string) {
		os.WriteFile(filepath.Join(dir, name), []byte(strings.Join(lines, "\n")+"\n"), 0o600)
	}
	write("2026-10-18.jsonl", ok("aaaaaaaaaaaaaaaa", "2026-10-18T09:00:00.000Z", "/p", "1"))
	write("2026-10-19.jsonl",
		ok("bbbbbbbbbbbbbbbb", "2026-10-19T09:00:00.000Z", "/p", "2"),
		ok("cccccccccccccccc", "2026-10-19T10:00:00.000Z", "/other", "9"), // another project
		`{"schema":1,"id":"dddddddddddddddd","ts":"2026-10-19T11:00:00.000Z","kind":"github.sent","source":"tkt","project":"/p","data":{"ticket":"t-a","issue":"1"}}`,
		`{"schema":2,"id":"eeeeeeeeeeeeeeee","ts":"2026-10-19T12:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"7"}}`,
		`{"schema":1,"id":"ffffffffffffffff","ts":"2026-10-19T12:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"7","title":"<script>"}}`,
		`{"schema":1,"id":"gggggggggggggggg","ts":"not a time","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"7"}}`,
		`{"schema":1,"id":"hhhhhhhhhhhhhhhh","ts":"2026-10-19T12:00:00.000Z","kind":"github.synced","source":"cron","project":"/p","data":{"count":"7"}}`,
		`{"schema":1,"id":"iiiiiiiiiiiiiiii","ts":"2026-10-19T12:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":7}}`,
		`not json at all`,
		`{"schema":1,"id":"jjjjjjjjjjjjjjjj","ts":"2026-10-19T12:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"`+strings.Repeat("9", 70000)+`"}}`,
		// valid in every field, but padded past the 64 KiB line cap with a key json.Unmarshal ignores: still skipped (t-9641)
		`{"schema":1,"id":"kkkkkkkkkkkkkkk1","ts":"2026-10-19T13:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"4"},"pad":"`+strings.Repeat("x", 70000)+`"}`,
	)
	// Newer, but not readable as a day file: a symlink and a name that is not a day.
	os.WriteFile(filepath.Join(home, "elsewhere.jsonl"), []byte(ok("kkkkkkkkkkkkkkkk", "2026-10-20T09:00:00.000Z", "/p", "5")+"\n"), 0o600)
	os.Symlink(filepath.Join(home, "elsewhere.jsonl"), filepath.Join(dir, "2026-10-20.jsonl"))
	write("2026-10-21.jsonl.gz", ok("llllllllllllllll", "2026-10-21T09:00:00.000Z", "/p", "6"))
	write("latest.jsonl", ok("mmmmmmmmmmmmmmmm", "2026-10-22T09:00:00.000Z", "/p", "8"))

	ev, found := Latest(home, "github.synced", "/p", nil)
	if !found || ev.ID != "bbbbbbbbbbbbbbbb" || ev.Data["count"] != "2" || !ev.TS.Equal(time.Date(2026, 10, 19, 9, 0, 0, 0, time.UTC)) {
		t.Fatalf("Latest = %+v, %v; want the 10-19 09:00 line", ev, found)
	}
	// t-9641 eval: the last valid line of a day wins (append order), and lines with a short id or a field over its limit are skipped.
	write("2026-10-17.jsonl",
		ok("cccccccccccccccc", "2026-10-17T08:00:00.000Z", "/q", "1"),
		ok("dddddddddddddddd", "2026-10-17T09:00:00.000Z", "/q", "2"),
		ok("short", "2026-10-17T10:00:00.000Z", "/q", "3"),
		ok("eeeeeeeeeeeeeeee", "2026-10-17T11:00:00.000Z", "/q", "123456789"))
	if ev, found := Latest(home, "github.synced", "/q", nil); !found || ev.ID != "dddddddddddddddd" {
		t.Fatalf("Latest(/q) = %+v, %v; want the last valid line, dddd…", ev, found)
	}
	if _, found := Latest(home, "github.synced", "/nowhere", nil); found {
		t.Error("found an event for a project with none")
	}
	if _, found := Latest(filepath.Join(home, "missing"), "github.synced", "/p", nil); found {
		t.Error("found an event in a missing home")
	}
}

// Protects the intake route's read cost: only the newest 30+1 day files are read, so an event older than that is not found.
func TestLatestReadsOnlyRetainedDays(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	day := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	for i := 0; i < settings.RetentionDefault+2; i++ {
		d := day.AddDate(0, 0, i).Format("2006-01-02")
		line := ""
		if i == 0 { // only the oldest file holds a match, and it is past the cap
			line = `{"schema":1,"id":"aaaaaaaaaaaaaaaa","ts":"` + d + `T09:00:00.000Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"1"}}`
		}
		os.WriteFile(filepath.Join(dir, d+".jsonl"), []byte(line+"\n"), 0o600)
	}
	if ev, found := Latest(home, "github.synced", "/p", nil); found {
		t.Fatalf("read a day file past the retention cap: %+v", ev)
	}
}

// Protects the same route against a day file full of junk: no panic, no match, for a few hundred malformed lines.
func TestLatestSurvivesMalformedLines(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	shapes := []string{`null`, `[]`, `{}`, `{"schema":"1"}`, `{"schema":1,"data":[]}`, `{"schema":1,"data":{"count":null}}`,
		`{"schema":1,"data":{"count":{"x":1}}}`, `{"schema":NaN}`, "\x00\x01\xff\xfe", "{\"schema\":1\r\n", strings.Repeat("[", 5000),
		`{"schema":1,"id":"aaaaaaaaaaaaaaaa","ts":"2026-10-19T12:00:00Z","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"1"},"data":"x"}`}
	var b strings.Builder
	for i := 0; i < 400; i++ {
		b.WriteString(shapes[i%len(shapes)])
		if i%7 == 0 {
			b.WriteString(strings.Repeat("x", i*300))
		}
		b.WriteString("\n")
	}
	os.WriteFile(filepath.Join(dir, "2026-10-19.jsonl"), []byte(b.String()), 0o600)
	if ev, found := Latest(home, "github.synced", "/p", nil); found {
		t.Fatalf("a malformed line matched: %+v", ev)
	}
}

// Protects the intake route's "Last synced": a newer line the value check rejects (a non-numeric count) is skipped like any
// invalid line and must not hide an older valid one, in the same file and across day files (t-f053).
func TestLatestSkipsLinesTheValueCheckRejects(t *testing.T) {
	home := t.TempDir()
	dir := filepath.Join(home, "events")
	os.MkdirAll(dir, 0o700)
	line := func(id, ts, count string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"github.synced","source":"tkt","project":"/p","data":{"count":"` + count + `"}}`
	}
	digits := func(e Event) bool { return e.Data["count"] != "" && strings.Trim(e.Data["count"], "0123456789") == "" }
	os.WriteFile(filepath.Join(dir, "2026-10-18.jsonl"), []byte(line("aaaaaaaaaaaaaaaa", "2026-10-18T09:00:00.000Z", "3")+"\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "2026-10-19.jsonl"), []byte(line("bbbbbbbbbbbbbbbb", "2026-10-19T09:00:00.000Z", "2")+"\n"+line("cccccccccccccccc", "2026-10-19T10:00:00.000Z", "abc")+"\n"), 0o600)
	os.WriteFile(filepath.Join(dir, "2026-10-20.jsonl"), []byte(line("dddddddddddddddd", "2026-10-20T09:00:00.000Z", "x")+"\n"), 0o600)
	if ev, found := Latest(home, "github.synced", "/p", digits); !found || ev.ID != "bbbbbbbbbbbbbbbb" {
		t.Fatalf("Latest with a value check = %+v, %v; want the older valid line bbbb…", ev, found)
	}
	if ev, found := Latest(home, "github.synced", "/p", nil); !found || ev.ID != "dddddddddddddddd" {
		t.Fatalf("Latest without one = %+v, %v; want the newest line dddd…", ev, found)
	}
	if _, found := Latest(home, "github.synced", "/p", func(Event) bool { return false }); found {
		t.Error("found a line although the value check rejects every one")
	}
}

// t-15b5. Protects the event stream every reader (t-0b89, t-1bd5, plugins) depends on: the envelope gains one OPTIONAL field, `actor`
// (user, agent or system); a line without it, which is every line written before it existed, still reads; an unknown value is refused
// at write and skipped at read; and `kind` and `source` are not renamed (schema v1's promise).
func TestActorIsOptionalAndValidated(t *testing.T) {
	at := time.Date(2026, 10, 27, 9, 0, 0, 0, time.UTC)
	data := map[string]string{"count": "3"}

	plain, err := Line("github.synced", "tkt", "/p", data, at)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if json.Unmarshal(plain, &m) != nil {
		t.Fatalf("not JSON: %s", plain)
	}
	if _, has := m["actor"]; has {
		t.Fatalf("a line with no actor must not carry the key: %s", plain)
	}
	for _, k := range []string{"schema", "id", "ts", "kind", "source", "project", "data"} {
		if _, ok := m[k]; !ok {
			t.Fatalf("v1 field %q is gone from %s", k, plain)
		}
	}

	for _, a := range []string{"user", "agent", "system"} {
		b, err := LineActor("github.synced", "tkt", a, "/p", data, at)
		if err != nil {
			t.Fatalf("actor %q refused: %v", a, err)
		}
		ev, ok := parseAny(b)
		if !ok || ev.Actor != a || ev.Kind != "github.synced" || ev.Source != "tkt" {
			t.Fatalf("actor %q did not round-trip: %+v ok=%v (%s)", a, ev, ok, b)
		}
	}
	if ev, ok := parseAny(plain); !ok || ev.Actor != "" {
		t.Fatalf("an old-format line must read with no actor: %+v ok=%v", ev, ok)
	}

	for _, bad := range []string{"root", "User", "robot", " user"} {
		if _, err := LineActor("github.synced", "tkt", bad, "/p", data, at); err == nil {
			t.Fatalf("actor %q was accepted", bad)
		}
	}
	forged := `{"schema":1,"id":"aaaaaaaaaaaaaaaa","ts":"2026-10-27T09:00:00.000Z","kind":"github.synced","source":"tkt","actor":"root","project":"/p","data":{"count":"3"}}`
	if _, ok := parseAny([]byte(forged)); ok {
		t.Fatal("a line with an unknown actor was read")
	}

	home := t.TempDir()
	if err := EmitActor(home, "github.synced", "tkt", "agent", "/p", data); err != nil {
		t.Fatal(err)
	}
	if ev, ok := Latest(home, "github.synced", "/p", nil); !ok || ev.Actor != "agent" {
		t.Fatalf("Latest after EmitActor: %+v ok=%v", ev, ok)
	}
	home2 := t.TempDir()
	if err := Emit(home2, "github.synced", "tkt", "/p", data); err != nil {
		t.Fatal(err)
	}
	if ev, ok := Latest(home2, "github.synced", "/p", nil); !ok || ev.Actor != "" {
		t.Fatalf("Latest after Emit (no actor): %+v ok=%v", ev, ok)
	}
}

// t-15b5. Protects the published contract: every field of the envelope the writer emits has a row in docs/plugins.md's envelope table
// (and `actor` is marked optional there), so the doc cannot drift from the struct a plugin author reads it against.
func TestEnvelopeDocNamesEveryField(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("..", "..", "..", "..", "docs", "plugins.md"))
	if err != nil {
		t.Fatal(err)
	}
	doc := string(raw)
	b, err := LineActor("github.synced", "tkt", "agent", "/p", map[string]string{"count": "1"}, time.Date(2026, 10, 27, 9, 0, 0, 0, time.UTC))
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	if json.Unmarshal(b, &m) != nil {
		t.Fatalf("not JSON: %s", b)
	}
	for k := range m {
		if !strings.Contains(doc, "| `"+k+"` |") {
			t.Errorf("docs/plugins.md has no envelope row for the field %q the writer emits", k)
		}
	}
	if !strings.Contains(doc, "| `actor` | optional:") {
		t.Error("docs/plugins.md does not mark actor optional")
	}
}

// t-4c09. Protects the audit log's privacy: events carry project and ticket names, so a new events folder is 0700 and a new day file 0600
// (the Windows ACL equivalent is not tested here).
func TestEventsFolderAndFilePermissions(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("mode bits do not apply on Windows")
	}
	home := t.TempDir()
	if err := Emit(home, "github.synced", "tkt", "/p", map[string]string{"count": "1"}); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(filepath.Join(home, "events"))
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o700 {
		t.Errorf("events folder mode = %o, want 700", st.Mode().Perm())
	}
	files, _ := filepath.Glob(filepath.Join(home, "events", "*.jsonl"))
	if len(files) != 1 {
		t.Fatalf("day files = %v", files)
	}
	if fi, _ := os.Stat(files[0]); fi.Mode().Perm() != 0o600 {
		t.Errorf("day file mode = %o, want 600", fi.Mode().Perm())
	}
}

// t-c542: every line carries the writing machine's host from the one Emit, so tkt, sprint, gate and session events all
// name their machine; a line from before it still reads, and an over-long host is not a v1 line. EachIn yields every
// valid line of a day in order (the ticket's Machines node), skipping what Latest skips.
func TestHostEnvelopeAndEachIn(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	if err := Emit(home, "ticket.closed", "tkt", "/p", map[string]string{"ticket": "t-aaaa"}); err != nil {
		t.Fatal(err)
	}
	if err := Emit(home, "gate.finished", "subagent-log", "/p", map[string]string{"ticket": "t-aaaa", "role": "evaluator"}); err != nil {
		t.Fatal(err)
	}
	days := DayFiles(home)
	if len(days) != 1 {
		t.Fatalf("DayFiles = %v, want one", days)
	}
	f, err := os.OpenFile(days[0], os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	old := `{"schema":1,"id":"bbbbbbbbbbbbbbbb","ts":"2026-10-27T09:00:00.000Z","kind":"ticket.closed","source":"tkt","project":"/p","data":{"ticket":"t-old0"}}`
	long := `{"schema":1,"id":"cccccccccccccccc","ts":"2026-10-27T09:00:00.000Z","kind":"ticket.closed","source":"tkt","host":"` + strings.Repeat("h", hostMax+1) + `","project":"/p","data":{"ticket":"t-long"}}`
	edge := `{"schema":1,"id":"dddddddddddddddd","ts":"2026-10-27T09:00:00.000Z","kind":"ticket.closed","source":"tkt","host":"` + strings.Repeat("h", hostMax) + `","project":"/p","data":{"ticket":"t-edge"}}`
	fmt.Fprintf(f, "%s\nnot json\n%s\n%s\n", old, long, edge)
	f.Close()
	var got []Event
	if err := EachIn(days[0], func(ev Event) { got = append(got, ev) }); err != nil {
		t.Fatal(err)
	}
	if len(got) != 4 || got[3].Data["ticket"] != "t-edge" {
		t.Fatalf("EachIn read %d lines, want 4 (two written, one old, one host of exactly hostMax; the junk and the over-long host skipped): %+v", len(got), got)
	}
	if got[0].Host != machine.Host() || got[1].Host != machine.Host() || got[1].Kind != "gate.finished" {
		t.Fatalf("written lines carry host %q/%q, want %q", got[0].Host, got[1].Host, machine.Host())
	}
	if got[2].Host != "" || got[2].Data["ticket"] != "t-old0" {
		t.Fatalf("a line without host should read with Host empty: %+v", got[2])
	}
	if ev, ok := Latest(home, "ticket.closed", "/p", nil); !ok || ev.Data["ticket"] != "t-edge" {
		t.Fatalf("Latest through DayFiles/EachIn = %+v %v", ev, ok)
	}
}
