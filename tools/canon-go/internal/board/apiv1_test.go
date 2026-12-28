package board

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"canon/internal/events"
)

// Protects GET /api/v1/* (t-0b89 slice 1), the public read surface, and `canon-go api schema`: a ticket is served by an allowlist
// (its body never leaves the file), every id is checked before use, no method but GET does anything, no response carries a CORS
// header, a log line that fails the events schema is never served, and the schema printed is the one the handlers and the events
// table use.

func v1Get(t *testing.T, method, target, host string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, target, nil)
	req.Host = "127.0.0.1:8423"
	if host != "" {
		req.Host = host
	}
	w := httptest.NewRecorder()
	handle(w, req)
	return w
}

func v1Body(t *testing.T, w *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &m); err != nil {
		t.Fatalf("not JSON (%d): %q", w.Code, w.Body.String())
	}
	return m
}

func TestAPIv1TicketsServeOnlyTheAllowlist(t *testing.T) {
	root := setupTestProject(t)
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: open\ntype: bug\npriority: 1\ncreated: 2026-11-01T00:00:00Z\nsecret_field: LEAKFIELD\n---\n# Title A\n\nBODYMARKER the description\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "plan.md"), "# Plan\nPLANMARKER\n")
	for _, target := range []string{"/api/v1/tickets", "/api/v1/tickets/t-aaaa"} {
		w := v1Get(t, "GET", target, "")
		if w.Code != 200 {
			t.Fatalf("%s: %d %s", target, w.Code, w.Body)
		}
		for _, bad := range []string{"BODYMARKER", "PLANMARKER", "LEAKFIELD", "body", "docs"} {
			if strings.Contains(w.Body.String(), bad) {
				t.Errorf("%s served %q: %s", target, bad, w.Body)
			}
		}
		if !strings.Contains(w.Body.String(), `"title":"Title A"`) {
			t.Errorf("%s: no title: %s", target, w.Body)
		}
	}
	one := v1Body(t, v1Get(t, "GET", "/api/v1/tickets/t-aaaa", ""))["ticket"].(map[string]any)
	allowed := map[string]bool{}
	for _, k := range v1Ticket {
		allowed[k] = true
	}
	for k := range one {
		if !allowed[k] {
			t.Errorf("ticket key %q is not on the allowlist", k)
		}
	}
	if w := v1Get(t, "GET", "/api/v1/tickets/t-zzzz", ""); w.Code != 404 {
		t.Errorf("unknown ticket: %d", w.Code)
	}
}

// TestAPIv1TicketsServeWorking protects GET /api/v1/tickets' `working` (t-e7b9), which turns the desktop sidebar's Paused into a working
// mark for a ticket an agent outside canon holds: exactly {at, here} on the list and the one-ticket route, never the beat's host or pid,
// nothing on a ticket no fresh beat names, and the schema lists it.
func TestAPIv1TicketsServeWorking(t *testing.T) {
	root := setupTestProject(t)
	ts := time.Now().Add(-time.Minute).Unix()
	writeFile(t, filepath.Join(root, ".tickets", "t-wk01", "ticket.md"), "---\nid: t-wk01\nstatus: in_progress\ntype: task\npriority: 1\ncreated: 2026-11-01T00:00:00Z\n---\n# Worked\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-ps02", "ticket.md"), "---\nid: t-ps02\nstatus: in_progress\ntype: task\npriority: 1\ncreated: 2026-11-01T00:00:00Z\n---\n# Paused\n")
	writeFile(t, filepath.Join(root, ".tickets", "ACTIVE"), "t-wk01\n")
	// another host: the quiet window applies and the pid is not checked, so the test needs no live process
	writeFile(t, filepath.Join(root, ".tickets", "ACTIVE.beat"), fmt.Sprintf("ticket=t-wk01\nts=%d\nhost=HOSTMARKER\npid=4242\n", ts))
	byID := map[string]map[string]any{}
	for _, raw := range v1Body(t, v1Get(t, "GET", "/api/v1/tickets", ""))["tickets"].([]any) {
		m := raw.(map[string]any)
		byID[m["id"].(string)] = m
	}
	one := v1Body(t, v1Get(t, "GET", "/api/v1/tickets/t-wk01", ""))["ticket"].(map[string]any)
	for route, tk := range map[string]map[string]any{"list": byID["t-wk01"], "one": one} {
		w, ok := tk["working"].(map[string]any)
		if !ok {
			t.Fatalf("%s: no working object: %v", route, tk)
		}
		if len(w) != 2 || w["at"] != float64(ts) || w["here"] != false {
			t.Errorf("%s: working = %v, want exactly {at: %d, here: false}", route, w, ts)
		}
	}
	if _, has := byID["t-ps02"]["working"]; has {
		t.Errorf("a ticket no beat names served working: %v", byID["t-ps02"])
	}
	// the pid is a number a timestamp can contain, so the exact two keys above pin it; the host is a marker no other field holds
	if body := v1Get(t, "GET", "/api/v1/tickets", "").Body.String(); strings.Contains(body, "HOSTMARKER") {
		t.Errorf("the beat's host was served: %s", body)
	}
	listed := false
	for _, k := range apiSchema()["ticket"].([]string) {
		listed = listed || k == "working"
	}
	if !listed {
		t.Errorf("canon api schema's ticket list does not name working")
	}
}

// TestV1WorkingServesOnlyWellFormed protects the same route's guard: a `working` that is not {at int64, here bool} (a future annotator's
// mistake) is left out of the reply, never served half-built or raw.
func TestV1WorkingServesOnlyWellFormed(t *testing.T) {
	for name, w := range map[string]any{
		"not a map": "busy", "no at": map[string]any{"here": true}, "no here": map[string]any{"at": int64(5)},
		"at not int64": map[string]any{"at": "5", "here": true}, "here not bool": map[string]any{"at": int64(5), "here": "yes"},
	} {
		if _, has := v1TicketOf(ticket{"id": "t-aa01", "working": w})["working"]; has {
			t.Errorf("%s: served working for %v", name, w)
		}
	}
	got := v1TicketOf(ticket{"id": "t-aa01", "working": map[string]any{"at": int64(5), "here": true, "host": "h", "pid": 7}})["working"]
	if m, _ := got.(map[string]any); len(m) != 2 || m["at"] != int64(5) || m["here"] != true {
		t.Errorf("well-formed working = %v, want {at: 5, here: true}", got)
	}
}

func TestAPIv1RefusesBadInputBeforeUse(t *testing.T) {
	setupTestProject(t)
	for _, target := range []string{"/api/v1/tickets/..%2Fx", "/api/v1/tickets/t-AAAA", "/api/v1/tickets/t-aaaaa", "/api/v1/sessions/x-1", "/api/v1/sessions/..", "/api/v1/sprint/../x", "/api/v1/sprint/t-aa%00a", "/api/v1/tickets?project=ffffffffffff", "/api/v1/sprint/t-aaaa?project=nope"} {
		if w := v1Get(t, "GET", target, ""); w.Code != 400 && w.Code != 404 {
			t.Errorf("%s: %d, want 400 or 404", target, w.Code)
		}
	}
	for _, target := range []string{"/api/v1/tickets/t-AAAA", "/api/v1/sessions/x-1", "/api/v1/tickets?project=ffffffffffff"} {
		if w := v1Get(t, "GET", target, ""); w.Code != 400 {
			t.Errorf("%s: %d, want 400", target, w.Code)
		}
	}
}

func TestAPIv1ReadOnlyHostAndNoCORS(t *testing.T) {
	setupTestProject(t)
	routes := []string{"/api/v1/sessions", "/api/v1/sessions/t-aaaa", "/api/v1/sessions/t-aaaa/state", "/api/v1/tickets", "/api/v1/tickets/t-aaaa", "/api/v1/sprint/t-aaaa", "/api/v1/events", "/api/v1/pipeline", "/api/v1/nope", "/api/v1/tickets/bad"}
	for _, route := range routes {
		for _, method := range []string{"GET", "OPTIONS", "POST", "PUT", "DELETE"} {
			w := v1Get(t, method, route, "")
			for k := range w.Header() {
				if strings.HasPrefix(strings.ToLower(k), "access-control-") {
					t.Errorf("%s %s sent %s", method, route, k)
				}
			}
			if method == "POST" || method == "PUT" || method == "DELETE" {
				if w.Code != 405 {
					t.Errorf("%s %s: %d, want 405", method, route, w.Code)
				}
			}
			if method == "OPTIONS" && w.Code != 204 {
				t.Errorf("OPTIONS %s: %d, want 204", route, w.Code)
			}
		}
		if w := v1Get(t, "GET", route, "evil.example"); w.Code != 403 {
			t.Errorf("GET %s with Host evil.example: %d, want 403", route, w.Code)
		}
	}
}

func TestAPIv1SprintLatestPerKindSkipsBadLines(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ev := func(id, ts, kind, ticket, extra string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"` + kind + `","source":"sprint","project":"` + proj + `","data":{"ticket":"` + ticket + `"` + extra + `}}` + "\n"
	}
	other := `{"schema":1,"id":"00000000000000f1","ts":"2026-11-02T10:00:00.000Z","kind":"plan.approved","source":"sprint","project":"/elsewhere","data":{"ticket":"t-aaaa"}}` + "\n"
	writeFile(t, filepath.Join(home, "events", "2026-11-01.jsonl"), ev("0000000000000001", "2026-11-01T10:00:00.000Z", "plan.approved", "t-aaaa", `,"tier":"normal"`)+ev("0000000000000002", "2026-11-01T11:00:00.000Z", "gate.finished", "t-aaaa", `,"role":"reviewer","verdict":"fail"`)+ev("0000000000000003", "2026-11-01T11:30:00.000Z", "gate.finished", "t-bbbb", `,"role":"reviewer","verdict":"pass"`))
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("0000000000000004", "2026-11-02T10:00:00.000Z", "gate.finished", "t-aaaa", `,"role":"reviewer","verdict":"pass"`)+"not json\n"+`{"schema":1,"id":"00000000000000f2","ts":"2026-11-02T11:00:00.000Z","kind":"gate.rejected","source":"sprint","project":"`+proj+`","data":{"ticket":"t-aaaa","evil":"<script>"}}`+"\n"+other)
	w := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	if w.Code != 200 {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	b := v1Body(t, w)
	got := b["events"].([]any)
	if len(got) != 2 {
		t.Fatalf("want plan.approved + the later gate.finished, got %s", w.Body)
	}
	first, second := got[0].(map[string]any), got[1].(map[string]any)
	if first["kind"] != "plan.approved" || second["kind"] != "gate.finished" || second["id"] != "0000000000000004" {
		t.Errorf("wrong events: %s", w.Body)
	}
	if strings.Contains(w.Body.String(), "script") || strings.Contains(w.Body.String(), "elsewhere") || strings.Contains(w.Body.String(), `"host"`) {
		t.Errorf("served a line that fails the schema, another project's line or the host: %s", w.Body)
	}
	for k := range second {
		ok := false
		for _, want := range v1EventKeys {
			ok = ok || k == want
		}
		if !ok {
			t.Errorf("event key %q is not in the published envelope", k)
		}
	}
}

func TestAPIv1SchemaCommandListsEveryKindAndRoute(t *testing.T) {
	var out, errb bytes.Buffer
	if rc := apiCLI([]string{"schema", "--json"}, &out, &errb); rc != 0 {
		t.Fatalf("rc %d %s", rc, errb.String())
	}
	var s struct {
		Events struct {
			Kinds map[string][]events.FieldInfo `json:"kinds"`
		} `json:"events"`
		Responses map[string][]string `json:"responses"`
	}
	if err := json.Unmarshal(out.Bytes(), &s); err != nil {
		t.Fatal(err)
	}
	for _, k := range events.Kinds() {
		if len(s.Events.Kinds[k]) != len(events.Fields(k)) {
			t.Errorf("kind %s: schema has %d fields, table %d", k, len(s.Events.Kinds[k]), len(events.Fields(k)))
		}
	}
	if len(s.Events.Kinds) != len(events.Kinds()) || len(s.Responses) != len(v1Responses) {
		t.Errorf("schema kinds %d/%d routes %d/%d", len(s.Events.Kinds), len(events.Kinds()), len(s.Responses), len(v1Responses))
	}
	if rc := apiCLI([]string{"bogus"}, &out, &errb); rc != 2 {
		t.Errorf("bad usage rc %d", rc)
	}
}

func TestAPIv1ResponseKeysMatchPublishedSchema(t *testing.T) {
	root := setupTestProject(t)
	t.Setenv("CANON_HOME", t.TempDir())
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: open\n---\n# A\n")
	for route, target := range map[string]string{"/api/v1/tickets": "/api/v1/tickets", "/api/v1/tickets/{id}": "/api/v1/tickets/t-aaaa", "/api/v1/sprint/{ticket}": "/api/v1/sprint/t-aaaa", "/api/v1/sessions": "/api/v1/sessions", "/api/v1/sessions/{id}/state": "/api/v1/sessions/t-aaaa/state", "/api/v1/week": "/api/v1/week?project="} {
		w := v1Get(t, "GET", target, "")
		if w.Code != http.StatusOK {
			t.Fatalf("%s: %d", target, w.Code)
		}
		got := v1Body(t, w)
		if len(got) != len(v1Responses[route]) {
			t.Errorf("%s keys %v, schema %v", target, got, v1Responses[route])
		}
		for _, k := range v1Responses[route] {
			if _, ok := got[k]; !ok {
				t.Errorf("%s: schema key %q missing from the response", target, k)
			}
		}
	}
}

func v1Daemon(t *testing.T, addr string) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "ck") // the board reads a daemon.json only from a private (0700) folder
	os.Mkdir(dir, 0o700)
	os.WriteFile(filepath.Join(dir, "daemon.json"), []byte(`{"addr":"`+addr+`","pid":"1"}`), 0o600)
	t.Setenv("COCKPIT_STATE_DIR", dir)
}

func TestAPIv1SessionsWrapTheDaemonsAnswer(t *testing.T) {
	setupTestProject(t)
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) })
	mux.HandleFunc("/sessions", func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`[{"session":"s1","ticket":"t-aaaa","state":"needs-you","bg_tasks":2,"bg_shells":1},{"session":"s2","ticket":"t-bbbb","state":""}]`))
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	v1Daemon(t, strings.TrimPrefix(srv.URL, "http://"))

	w := v1Get(t, "GET", "/api/v1/sessions", "")
	if w.Header().Get("X-Cockpit-Daemon") != "up" || w.Header().Get("Content-Type") != "application/json" {
		t.Errorf("headers %v", w.Header())
	}
	if b := v1Body(t, w); b["schema"] != float64(1) || len(b["sessions"].([]any)) != 2 {
		t.Errorf("list: %s", w.Body)
	} else if s := b["sessions"].([]any)[0].(map[string]any); s["bg_tasks"] != 2.0 || s["bg_shells"] != 1.0 { // t-bdba: the sidebar reads them
		t.Errorf("the daemon's background counts are dropped: %s", w.Body)
	}
	one := v1Get(t, "GET", "/api/v1/sessions/t-aaaa", "")
	if s := v1Body(t, one)["session"].(map[string]any); s["session"] != "s1" || one.Header().Get("X-Cockpit-Daemon") != "up" {
		t.Errorf("one: %s", one.Body)
	}
	for id, want := range map[string]string{"t-aaaa": "needs-you", "t-bbbb": "running", "t-cccc": "exited"} {
		st := v1Get(t, "GET", "/api/v1/sessions/"+id+"/state", "")
		if b := v1Body(t, st); b["state"] != want || b["id"] != id || st.Header().Get("X-Cockpit-Daemon") != "up" {
			t.Errorf("state of %s: %s, want %s", id, st.Body, want)
		}
	}
	nf := v1Get(t, "GET", "/api/v1/sessions/t-cccc", "")
	if nf.Code != 404 || v1Body(t, nf)["error"] != "no such session" {
		t.Errorf("unknown session: %d %s", nf.Code, nf.Body)
	}

	v1Daemon(t, "127.0.0.1:1") // no daemon: an empty list that says so, never a null
	w = v1Get(t, "GET", "/api/v1/sessions", "")
	if w.Header().Get("X-Cockpit-Daemon") != "down" || !strings.Contains(w.Body.String(), `"sessions":[]`) {
		t.Errorf("daemon down: %v %s", w.Header(), w.Body)
	}
	if h := v1Get(t, "GET", "/api/v1/sessions/t-aaaa/state", "").Header().Get("X-Cockpit-Daemon"); h != "down" {
		t.Errorf("state with the daemon down: %q", h)
	}
}

// Protects `canon wait --project` and any v1 client that asks for one project: ?root= narrows the list, one session and its state
// (t-5b80), compared the way the old private route did (case, trailing slash, backslashes); no root keeps every row.
func TestAPIv1SessionsTakeARootFilter(t *testing.T) {
	setupTestProject(t)
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) })
	mux.HandleFunc("/sessions", func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`[{"session":"s1","ticket":"t-aaaa","state":"working","project_root":"/Work/A"},{"session":"s2","ticket":"t-aaaa","state":"needs-you","project_root":"/work/b"}]`))
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	v1Daemon(t, strings.TrimPrefix(srv.URL, "http://"))

	n := func(target string) int { return len(v1Body(t, v1Get(t, "GET", target, ""))["sessions"].([]any)) }
	if n("/api/v1/sessions") != 2 || n("/api/v1/sessions?root=") != 2 {
		t.Error("no root must keep every row")
	}
	if n("/api/v1/sessions?root=/work/a/") != 1 || n("/api/v1/sessions?root=/WORK/B") != 1 || n("/api/v1/sessions?root=/work/c") != 0 {
		t.Error("root must keep one project's rows, however it is spelled")
	}
	st := func(root string) string {
		return v1Body(t, v1Get(t, "GET", "/api/v1/sessions/t-aaaa/state?root="+root, ""))["state"].(string)
	}
	if st("/work/a") != "working" || st("/work/b") != "needs-you" || st("/work/c") != "exited" {
		t.Error("the state route must follow root")
	}
	if one := v1Body(t, v1Get(t, "GET", "/api/v1/sessions/t-aaaa?root=/work/b", ""))["session"].(map[string]any); one["session"] != "s2" {
		t.Errorf("the session route must follow root: %v", one)
	}
	if nf := v1Get(t, "GET", "/api/v1/sessions/t-aaaa?root=/work/c", ""); nf.Code != 404 {
		t.Errorf("a session in no such project: %d", nf.Code)
	}
}

// Protects `canon sessions`: the one table formatter, fed a v1 body on stdin; anything else is exit 1 with nothing on stdout.
func TestSessionsTableCLIPrintsTheTableOfAV1Body(t *testing.T) {
	var out, errb bytes.Buffer
	body := `{"schema":1,"sessions":[{"ticket":"t-wt01","state":"working","state_secs":65,"agent":"claude","project_root":"/work/a","title":"a \"quoted\" title"}]}`
	if rc := sessionsTableCLI(strings.NewReader(body), &out, &errb); rc != 0 || !strings.Contains(out.String(), "t-wt01  working  ") || !strings.Contains(out.String(), `a "quoted" title`) {
		t.Errorf("rc=%d out=%q err=%q", rc, out.String(), errb.String())
	}
	out.Reset()
	if rc := sessionsTableCLI(strings.NewReader(`{"schema":1,"sessions":[]}`), &out, &errb); rc != 0 || out.String() != "No sessions running.\n" {
		t.Errorf("empty: rc=%d out=%q", rc, out.String())
	}
	for _, bad := range []string{``, `not json`, `[]`, `{"schema":1}`, `{"schema":1,"sessions":null}`, `{"schema":1,"error":"x"}`, `{"schema":1,"sessions":[null]}`} {
		out.Reset()
		errb.Reset()
		if rc := sessionsTableCLI(strings.NewReader(bad), &out, &errb); rc != 1 || out.Len() != 0 || !strings.Contains(errb.String(), "canon-go sessions-table: stdin is not a /api/v1/sessions body") {
			t.Errorf("%q: rc=%d out=%q err=%q, want 1, nothing on stdout and the reason on stderr", bad, rc, out.String(), errb.String())
		}
	}
	// the helper word reaches it: `canon-go sessions-table` is what `canon sessions` runs
	out.Reset()
	if rc, handled := runHelper([]string{"sessions-table"}, strings.NewReader(`{"schema":1,"sessions":[]}`), &out, &errb); !handled || rc != 0 || out.String() != "No sessions running.\n" {
		t.Errorf("runHelper sessions-table: handled=%v rc=%d out=%q", handled, rc, out.String())
	}
}

func TestAPIv1ErrorsAreOneJSONDocumentWithTheirReason(t *testing.T) {
	setupTestProject(t)
	cases := []struct {
		method, target string
		code           int
		msg            string
	}{
		{"GET", "/api/v1/sessions/x-1", 400, "bad session id"},
		{"GET", "/api/v1/sessions/x-1/state", 400, "bad session id"},
		{"GET", "/api/v1/tickets/T-AAAA", 400, "bad ticket id"},
		{"GET", "/api/v1/sprint/T-AAAA", 400, "bad ticket id"},
		{"GET", "/api/v1/tickets?project=ffffffffffff", 400, "unknown project"},
		{"GET", "/api/v1/sprint/t-aaaa?project=ffffffffffff", 400, "unknown project"},
		{"GET", "/api/v1/tickets/t-zzzz", 404, "no such ticket"},
		{"GET", "/api/v1/nope", 404, "no such route"},
		{"GET", "/api/v1", 404, "no such route"},
		{"GET", "/api/v1/sessions/t-aaaa/other", 404, "no such route"},
		{"GET", "/api/v1/sessions/t-aaaa/state/extra", 404, "no such route"},
		{"GET", "/api/v1/tickets/t-aaaa/extra", 404, "no such route"},
		{"GET", "/api/v1/sprint", 404, "no such route"},
		{"POST", "/api/v1/tickets", 405, "read only: GET"},
	}
	for _, c := range cases {
		w := v1Get(t, c.method, c.target, "")
		dec := json.NewDecoder(bytes.NewReader(w.Body.Bytes()))
		var m map[string]any
		if err := dec.Decode(&m); err != nil || dec.More() {
			t.Errorf("%s %s: not exactly one JSON document: %q", c.method, c.target, w.Body)
			continue
		}
		if w.Code != c.code || m["error"] != c.msg || m["schema"] != float64(1) || w.Header().Get("Content-Type") != "application/json" || w.Header().Get("Allow") != "GET, OPTIONS" {
			t.Errorf("%s %s: %d %q (%v) allow=%q, want %d %q", c.method, c.target, w.Code, m["error"], w.Header().Get("Content-Type"), w.Header().Get("Allow"), c.code, c.msg)
		}
	}
	if w := v1Get(t, "GET", "/api/v1/sessions/t-aaaa/", ""); w.Code == 400 { // a trailing slash is the same route
		t.Errorf("trailing slash refused: %s", w.Body)
	}
	for _, p := range []string{"/api/v10", "/api/v1x/tickets", "/api/v"} { // only /api/v1 and /api/v1/... belong to the API
		if w := v1Get(t, "GET", p, ""); strings.Contains(w.Header().Get("Allow"), "OPTIONS") {
			t.Errorf("%s was routed to the API", p)
		}
	}
	if w := v1Get(t, "GET", "/api/version", ""); strings.Contains(w.Header().Get("Allow"), "OPTIONS") {
		t.Errorf("/api/version was routed to the API")
	}
}

func TestAPIv1TicketFieldsAndListRules(t *testing.T) {
	root := setupTestProject(t)
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: closed\ntype: bug\npriority: 2\ncreated: 2026-11-01T00:00:00Z\nclosed: 2026-11-02T00:00:00Z\n---\n# Title A\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-bbbb", "ticket.md"), "---\nid: t-bbbb\nstatus: archived\n---\n# Title B\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-cccc", "ticket.md"), "---\nid: t-cccc\nstatus: open\n---\n# Title C\n")
	one := v1Body(t, v1Get(t, "GET", "/api/v1/tickets/t-aaaa", ""))["ticket"].(map[string]any)
	want := map[string]any{"id": "t-aaaa", "title": "Title A", "status": "closed", "type": "bug", "priority": float64(2), "created": "2026-11-01T00:00:00Z", "closed": "2026-11-02T00:00:00Z"}
	if len(one) != len(want) {
		t.Errorf("ticket %v, want exactly %v", one, want)
	}
	for k, v := range want {
		if one[k] != v {
			t.Errorf("ticket[%q] = %v, want %v", k, one[k], v)
		}
	}
	if w := v1Get(t, "GET", "/api/v1/tickets/t-bbbb", ""); w.Code != 200 { // archived is hidden from the list, not from a lookup by id
		t.Errorf("archived by id: %d", w.Code)
	}
	list := v1Body(t, v1Get(t, "GET", "/api/v1/tickets", ""))["tickets"].([]any)
	if len(list) != 2 {
		t.Errorf("list should hold t-aaaa and t-cccc, not the archived t-bbbb: %v", list)
	}
	if w := v1Get(t, "GET", "/api/v1/tickets/t-cccc", ""); strings.Contains(w.Body.String(), "t-aaaa") {
		t.Errorf("one ticket returned another: %s", w.Body)
	}
}

func TestAPIv1SprintEnvelopeActorOrderAndDays(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	line := func(id, ts, kind, extra string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"` + kind + `","source":"sprint",` + extra + `"project":"` + proj + `","data":{"ticket":"t-aaaa"}}` + "\n"
	}
	// day 1 holds every lifecycle kind and the unrelated ticket.created; day 2 holds a newer gate.started
	writeFile(t, filepath.Join(home, "events", "2026-11-01.jsonl"),
		line("0000000000000001", "2026-11-01T01:00:00.000Z", "sprint.started", "")+line("0000000000000002", "2026-11-01T02:00:00.000Z", "plan.approved", `"actor":"user",`)+
			line("0000000000000003", "2026-11-01T03:00:00.000Z", "gate.started", "")+line("0000000000000004", "2026-11-01T04:00:00.000Z", "gate.finished", "")+
			line("0000000000000005", "2026-11-01T05:00:00.000Z", "gate.rejected", "")+line("0000000000000006", "2026-11-01T06:00:00.000Z", "close.confirmed", "")+
			line("0000000000000007", "2026-11-01T07:00:00.000Z", "sprint.completed", "")+line("0000000000000008", "2026-11-01T08:00:00.000Z", "ticket.created", "")+
			// t-985c (evaluator: unpinned): the card's three newer kinds are kept too
			line("000000000000000a", "2026-11-01T08:10:00.000Z", "build.switch", "")+line("000000000000000b", "2026-11-01T08:20:00.000Z", "close.started", "")+
			line("000000000000000c", "2026-11-01T08:30:00.000Z", "manual_qa.recorded", ""))
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), line("0000000000000009", "2026-11-02T09:00:00.000Z", "gate.started", ""))
	b := v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))
	evs := b["events"].([]any)
	var kinds, ids []string
	for _, e := range evs {
		m := e.(map[string]any)
		kinds, ids = append(kinds, m["kind"].(string)), append(ids, m["id"].(string))
	}
	if got := strings.Join(kinds, " "); got != "sprint.started plan.approved gate.finished gate.rejected close.confirmed sprint.completed build.switch close.started manual_qa.recorded gate.started" {
		t.Errorf("kinds in log order: %s", got)
	}
	if ids[len(ids)-1] != "0000000000000009" {
		t.Errorf("the newer gate.started should win: %v", ids)
	}
	plan := evs[1].(map[string]any)
	if plan["actor"] != "user" || plan["ts"] != "2026-11-01T02:00:00.000Z" || plan["source"] != "sprint" || plan["project"] != proj || plan["schema"] != float64(1) {
		t.Errorf("envelope: %v", plan)
	}
	if _, has := evs[0].(map[string]any)["actor"]; has {
		t.Errorf("a line with no actor must not get one: %v", evs[0])
	}
	if b["ticket"] != "t-aaaa" {
		t.Errorf("ticket echo: %v", b["ticket"])
	}
	empty := v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-zzzz", ""))
	if len(empty["events"].([]any)) != 0 || !strings.Contains(v1Get(t, "GET", "/api/v1/sprint/t-zzzz", "").Body.String(), `"events":[]`) {
		t.Errorf("a ticket with no events is an empty list, never null: %v", empty)
	}
}

func TestAPIv1SchemaCommandOutputAndUsage(t *testing.T) {
	var out, errb bytes.Buffer
	if rc := apiCLI([]string{"schema"}, &out, &errb); rc != 0 || !strings.HasPrefix(out.String(), "{\n  \"") {
		t.Fatalf("schema without --json: rc %d %q", rc, out.String())
	}
	var s map[string]any
	if err := json.Unmarshal(out.Bytes(), &s); err != nil {
		t.Fatal(err)
	}
	ev := s["events"].(map[string]any)
	if s["schema"] != float64(1) || ev["schema"] != float64(events.Schema) || len(ev["envelope"].([]any)) != len(v1EventKeys) || len(s["ticket"].([]any)) != len(v1Ticket) {
		t.Errorf("schema document: %v", s)
	}
	for _, args := range [][]string{nil, {}, {"bogus"}, {"schema", "--yaml"}, {"schema", "--json", "x"}, {"--json"}} {
		out.Reset()
		errb.Reset()
		if rc := apiCLI(args, &out, &errb); rc != 2 || errb.String() != "usage: canon-go api schema [--json]\n" || out.Len() != 0 {
			t.Errorf("%v: rc %d stderr %q stdout %q", args, rc, errb.String(), out.String())
		}
	}
	out.Reset()
	if rc, handled := runHelper([]string{"api", "schema", "--json"}, nil, &out, &errb); !handled || rc != 0 || !strings.Contains(out.String(), `"responses"`) {
		t.Errorf("runHelper api: handled=%v rc=%d", handled, rc)
	}
}

func TestAPIv1TicketIDPatternIsAnchored(t *testing.T) {
	for id, ok := range map[string]bool{"t-aaaa": true, "t-a1b2": true, "xt-aaaa": false, "t-aaaax": false, "t-aaa": false, "t-AAAA": false, "": false, "t-aaaa\n": false} {
		if v1TicketIDRe.MatchString(id) != ok {
			t.Errorf("%q: want %v", id, ok)
		}
	}
}

func TestAPIv1SprintReadsAGzippedDayOnceAndSchemaNamesItsFields(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	line := func(id string) string {
		return `{"schema":1,"id":"` + id + `","ts":"2026-11-03T01:00:00.000Z","kind":"plan.approved","source":"sprint","project":"` + proj + `","data":{"ticket":"t-aaaa"}}` + "\n"
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-03.jsonl"), line("00000000000000aa")+strings.Replace(line("00000000000000ab"), "plan.approved", "close.confirmed", 1)) // the plain file a crashed gzip left behind: the .gz is the day, so this extra line is not read
	f, err := os.Create(filepath.Join(home, "events", "2026-11-03.jsonl.gz"))
	if err != nil {
		t.Fatal(err)
	}
	zw := gzip.NewWriter(f)
	zw.Write([]byte(line("00000000000000bb")))
	zw.Close()
	f.Close()
	evs := v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any)
	if len(evs) != 1 || evs[0].(map[string]any)["id"] != "00000000000000bb" {
		t.Errorf("a day with a .gz twin is read once, from the .gz: %v", evs)
	}
	var out, errb bytes.Buffer
	apiCLI([]string{"schema", "--json"}, &out, &errb)
	var s struct {
		Events struct {
			Kinds map[string][]map[string]any `json:"kinds"`
		} `json:"events"`
	}
	json.Unmarshal(out.Bytes(), &s)
	f0 := s.Events.Kinds["plan.approved"][0]
	if f0["name"] != "ticket" || f0["max"] != float64(64) {
		t.Errorf("a kind's fields are {name, max}: %v", s.Events.Kinds["plan.approved"])
	}
}

// Break-it findings (t-0b89): each test below fails without its fix.

func TestAPIv1SprintFallsBackToThePlainDayWhenTheGzTwinIsBroken(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ln := `{"schema":1,"id":"00000000000000cc","ts":"2026-11-04T01:00:00.000Z","kind":"plan.approved","source":"sprint","project":"` + proj + `","data":{"ticket":"t-aaaa"}}` + "\n"
	writeFile(t, filepath.Join(home, "events", "2026-11-04.jsonl"), ln)
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	zw.Write([]byte(ln))
	zw.Close()
	for name, body := range map[string][]byte{"empty": nil, "truncated": buf.Bytes()[:buf.Len()-12]} {
		writeFile(t, filepath.Join(home, "events", "2026-11-04.jsonl.gz"), string(body))
		v1SprintCache = map[string][]map[string]any{}
		evs := v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any)
		if len(evs) != 1 || evs[0].(map[string]any)["id"] != "00000000000000cc" {
			t.Errorf("%s .gz twin hid the plain day: %v", name, evs)
		}
	}
}

func TestAPIv1SprintScansAreBoundedAndCachedByFileState(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	day := filepath.Join(home, "events", "2026-11-05.jsonl")
	line := func(id string) string {
		return `{"schema":1,"id":"` + id + `","ts":"2026-11-05T01:00:00.000Z","kind":"plan.approved","source":"sprint","project":"` + proj + `","data":{"ticket":"t-aaaa"}}` + "\n"
	}
	writeFile(t, day, line("00000000000000d1"))
	v1SprintCache = map[string][]map[string]any{}
	first := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	writeFile(t, day, line("00000000000000d1")+line("00000000000000d2")) // a changed file is a new key, not a stale hit
	second := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	if !strings.Contains(first.Body.String(), "d1") || !strings.Contains(second.Body.String(), "d2") {
		t.Errorf("cache served a stale answer: %s / %s", first.Body, second.Body)
	}
	if len(v1SprintCache) != 2 {
		t.Errorf("want one cache entry per file state, got %d", len(v1SprintCache))
	}
	if again := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""); again.Body.String() != second.Body.String() {
		t.Errorf("an unchanged log gave a different answer")
	}
	v1SprintCache = map[string][]map[string]any{}
	for i := 0; i < cap(v1ScanGate); i++ {
		v1ScanGate <- struct{}{}
	}
	busy := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	for i := 0; i < cap(v1ScanGate); i++ {
		<-v1ScanGate
	}
	if busy.Code != 503 || busy.Header().Get("Retry-After") != "1" || v1Body(t, busy)["error"] != "busy: try again" {
		t.Errorf("a third scan should be refused: %d %s", busy.Code, busy.Body)
	}
	if ok := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""); ok.Code != 200 {
		t.Errorf("the gate was not released: %d", ok.Code)
	}
}

func TestAPIv1TicketsCapLongTextSkipSpoofedIdsAndSetSafeHeaders(t *testing.T) {
	root := setupTestProject(t)
	writeFile(t, filepath.Join(root, ".tickets", "t-aaaa", "ticket.md"), "---\nid: t-aaaa\nstatus: open\n---\n# "+strings.Repeat("x", 5000)+"\n")
	writeFile(t, filepath.Join(root, ".tickets", "t-bbbb", "ticket.md"), "---\nid: ../../etc/passwd\nstatus: open\n---\n# Spoof\n")
	w := v1Get(t, "GET", "/api/v1/tickets", "")
	list := v1Body(t, w)["tickets"].([]any)
	if len(list) != 1 || len([]rune(list[0].(map[string]any)["title"].(string))) != v1FieldMax {
		t.Errorf("want one ticket with a %d-rune title: %s", v1FieldMax, strings.ReplaceAll(w.Body.String(), strings.Repeat("x", 300), "x…"))
	}
	if strings.Contains(w.Body.String(), "passwd") {
		t.Errorf("an id that is not a ticket id was served")
	}
	if w.Header().Get("X-Content-Type-Options") != "nosniff" || w.Header().Get("Cache-Control") != "no-store" {
		t.Errorf("headers: %v", w.Header())
	}
}

func TestAPIv1RemainingGuards(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	// OPTIONS answers 204 with no body; a trailing slash is the same route
	if w := v1Get(t, "OPTIONS", "/api/v1/tickets", ""); w.Code != 204 || w.Body.Len() != 0 {
		t.Errorf("OPTIONS: %d %q", w.Code, w.Body)
	}
	if w := v1Get(t, "GET", "/api/v1/tickets/", ""); w.Code != 200 || !strings.Contains(w.Body.String(), `"tickets"`) {
		t.Errorf("trailing slash: %d %s", w.Code, w.Body)
	}
	// every published route's keys, the one-session route included, come from a real response
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(200) })
	mux.HandleFunc("/sessions", func(w http.ResponseWriter, _ *http.Request) {
		w.Write([]byte(`[{"session":"s1","ticket":"t-aaaa","state":"working"}]`))
	})
	srv := httptest.NewServer(mux)
	defer srv.Close()
	v1Daemon(t, strings.TrimPrefix(srv.URL, "http://"))
	got := v1Body(t, v1Get(t, "GET", "/api/v1/sessions/t-aaaa", ""))
	if len(got) != len(v1Responses["/api/v1/sessions/{id}"]) {
		t.Errorf("one-session keys %v vs schema %v", got, v1Responses["/api/v1/sessions/{id}"])
	}
	for _, k := range v1Responses["/api/v1/sessions/{id}"] {
		if _, ok := got[k]; !ok {
			t.Errorf("schema key %q missing", k)
		}
	}
	// an event with an actor uses only published envelope keys, and the published list names actor
	writeFile(t, filepath.Join(home, "events", "2026-11-06.jsonl"), `{"schema":1,"id":"00000000000000e1","ts":"2026-11-06T01:00:00.000Z","kind":"plan.approved","source":"sprint","actor":"user","project":"`+proj+`","data":{"ticket":"t-aaaa"}}`+"\n"+
		`{"schema":1,"id":"00000000000000e2","ts":"2026-11-06T02:00:00.000Z","kind":"plan.approved","source":"sprint","project":"`+proj+`-worktrees/wt1","data":{"ticket":"t-bbbb"}}`+"\n")
	ev := v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any)[0].(map[string]any)
	pub := map[string]bool{}
	for _, k := range v1EventKeys {
		pub[k] = true
	}
	for k := range ev {
		if !pub[k] {
			t.Errorf("served key %q is not published", k)
		}
	}
	if !pub["actor"] {
		t.Errorf("the published envelope omits actor")
	}
	// a sprint run in a worktree folder of the project (<root>-worktrees/...) belongs to the project
	if w := v1Get(t, "GET", "/api/v1/sprint/t-bbbb", ""); !strings.Contains(w.Body.String(), "00000000000000e2") {
		t.Errorf("a worktree's event is missing: %s", w.Body)
	}
	// the answer cache is bounded
	for i := 0; i < 140; i++ {
		v1Get(t, "GET", fmt.Sprintf("/api/v1/sprint/t-%04x", 0x1000+i), "")
	}
	if len(v1SprintCache) > 128 {
		t.Errorf("cache grew to %d", len(v1SprintCache))
	}
}

func TestAPIv1SprintIncludesALiveWorktreesEvents(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	git := func(dir string, args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"}, args...)...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git(root, "init", "-q")
	writeFile(t, filepath.Join(root, "f.txt"), "x")
	git(root, "add", "f.txt")
	git(root, "commit", "-q", "-m", "x")
	wt := filepath.Join(t.TempDir(), "elsewhere") // not under <root>-worktrees: only the live worktree list can match it
	git(root, "worktree", "add", "-q", wt)
	writeFile(t, filepath.Join(home, "events", "2026-11-07.jsonl"), `{"schema":1,"id":"00000000000000f9","ts":"2026-11-07T01:00:00.000Z","kind":"plan.approved","source":"sprint","project":"`+resolvedOrAbs(wt)+`","data":{"ticket":"t-aaaa"}}`+"\n")
	if w := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""); !strings.Contains(w.Body.String(), "00000000000000f9") {
		t.Errorf("a live worktree's event is missing: %s", w.Body)
	}
}

// Protects `canon sessions` and `canon status` output: board data never reaches the terminal as a control (C0, DEL, C1, line/paragraph or
// bidi override), and a state_secs that is not a duration prints "-" instead of an overflowed number (t-5b80, break-it).
func TestTermSafeAndFmtSecsHoldOnHostileValues(t *testing.T) {
	for _, in := range []string{"a\x1b[31m", "a\u009bb", "a\u0085b", "a\u202eb", "a\u2066b", "a\u2028b", "a\x7fb"} {
		out := termSafe(in, 0)
		for _, r := range out {
			if r < 32 || (r >= 127 && r < 160) || (r >= 0x2028 && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) {
				t.Errorf("termSafe(%q) kept a control: %q", in, out)
			}
		}
	}
	if got := termSafe("caf\u00e9 \u65e5\u672c", 0); got != "caf\u00e9 \u65e5\u672c" {
		t.Errorf("termSafe must keep ordinary text: %q", got)
	}
	for r, want := range map[rune]bool{0x1f: true, ' ': false, 0x7e: false, 0x7f: true, 0x9f: true, 0xa0: false, 0x2027: false, 0x2028: true, 0x2029: true, 0x202e: true, 0x202f: false, 0x2065: false, 0x2066: true, 0x2069: true, 0x206a: false} {
		if got := termSafe(string(r), 0) == "?"; got != want {
			t.Errorf("termSafe(U+%04X) replaced = %v, want %v", r, got, want)
		}
	}
	if fmtSecs(0.0) != "0s" || fmtSecs(1e12) == "-" || fmtSecs(1e12+1e6) != "-" {
		t.Errorf("fmtSecs bounds: 0 -> %q, 1e12 -> %q, past it -> %q", fmtSecs(0.0), fmtSecs(1e12), fmtSecs(1e12+1e6))
	}
	for _, v := range []any{9.3e18, 1e300, float64(2e12), -1.0, "x", nil} {
		if got := fmtSecs(v); got != "-" {
			t.Errorf("fmtSecs(%v) = %q, want -", v, got)
		}
	}
	if fmtSecs(65.0) != "1m 5s" && !strings.HasPrefix(fmtSecs(65.0), "1m") {
		t.Errorf("fmtSecs(65) = %q", fmtSecs(65.0))
	}
}

// t-5ef8: GET /api/v1/pipeline is the public read of a project's resolved pipeline, the rows of a ticket's Sprint progress card. Each node
// carries exactly v1PipelineNode's keys with the values the board's own /api/pipeline reads (one reader, no second parse); an unknown
// project is a 400 and a cross-site request a 403 before the reader runs.
func TestAPIv1PipelineServesTheReadersNodes(t *testing.T) {
	id, _ := pipelineEnv(t)
	w := v1Get(t, "GET", "/api/v1/pipeline?project="+id, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET: %d %s", w.Code, w.Body.String())
	}
	got, _ := v1Body(t, w)["nodes"].([]any)
	code, full := pipelineGetReq(id)
	want, _ := full["nodes"].([]any)
	if code != 200 || len(want) == 0 || len(got) != len(want) {
		t.Fatalf("v1 %d nodes, /api/pipeline %d (%d)", len(got), len(want), code)
	}
	for i, g := range got {
		gn, wn := g.(map[string]any), want[i].(map[string]any)
		if len(gn) != len(v1PipelineNode) {
			t.Errorf("node %d keys %v, want %v", i, gn, v1PipelineNode)
		}
		for _, k := range v1PipelineNode {
			wv, ok := wn[k]
			if !ok {
				wv = "" // /api/pipeline omits an empty group, skip_on or only
				if k == "tier_gated" {
					wv = false // and a false tier_gated
				}
			}
			if fmt.Sprint(gn[k]) != fmt.Sprint(wv) {
				t.Errorf("node %d %s: %v, /api/pipeline %v", i, k, gn[k], wv)
			}
		}
	}
	// the published schema: the route's top-level keys and the node keys, from the variables the handler uses
	keys := v1Body(t, w)
	if len(keys) != len(v1Responses["/api/v1/pipeline"]) {
		t.Errorf("response keys %v, schema %v", keys, v1Responses["/api/v1/pipeline"])
	}
	for _, k := range v1Responses["/api/v1/pipeline"] {
		if _, ok := keys[k]; !ok {
			t.Errorf("schema key %q missing from the response", k)
		}
	}
	if fmt.Sprint(apiSchema()["pipeline_node"]) != fmt.Sprint([]string{"id", "kind", "order", "on", "skip_on", "only", "group", "tier_gated"}) {
		t.Errorf("schema pipeline_node %v", apiSchema()["pipeline_node"])
	}
	bad := v1Get(t, "GET", "/api/v1/pipeline?project=ffffffffffff", "")
	if bad.Code != 400 || v1Body(t, bad)["error"] != "unknown project" || strings.Contains(bad.Body.String(), "nodes") {
		t.Errorf("unknown project: %d %s", bad.Code, bad.Body.String())
	}
	if w := v1Get(t, "GET", "/api/v1/pipelinex", ""); w.Code != 404 { // only the exact name reaches the reader
		t.Errorf("/api/v1/pipelinex: %d", w.Code)
	}
	if w := v1Get(t, "GET", "/api/v1/nope", ""); w.Code != 404 {
		t.Errorf("/api/v1/nope: %d", w.Code)
	}
	// a reader that fails is a 500 naming the pipeline, never an empty node list
	stub := filepath.Join(t.TempDir(), "pipeline.sh")
	writeFile(t, stub, "#!/bin/sh\necho 'pipeline: broken' >&2\nexit 1\n")
	os.Chmod(stub, 0o755)
	t.Setenv("PIPELINE_BIN", stub)
	fail := v1Get(t, "GET", "/api/v1/pipeline?project="+id, "")
	if fail.Code != 500 || v1Body(t, fail)["error"] != "cannot read the pipeline" || strings.Contains(fail.Body.String(), "nodes") {
		t.Errorf("failing reader: %d %s", fail.Code, fail.Body.String())
	}
	req := httptest.NewRequest("GET", "/api/v1/pipeline?project="+id, nil)
	req.Host = "127.0.0.1:8423"
	req.Header.Set("Sec-Fetch-Site", "cross-site")
	cw := httptest.NewRecorder()
	handle(cw, req)
	if cw.Code != 403 {
		t.Errorf("cross-site: %d", cw.Code)
	}
}

// t-bcc1: the snapshot keeps one event per kind AND per gate role / wrapup gate (a later reviewer gate.finished once hid the evaluator's,
// so the card lost the Evaluator's pass), serves the wrapup kinds, and reads no day older than the ticket's newest sprint.started.
// Protects GET /api/v1/sprint/<id> (the rail's Sprint progress card).
func TestAPIv1SprintKeepsOnePerRoleAndGateBackToTheSprintStart(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ev := func(id, ts, kind, extra string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"` + kind + `","source":"sprint","project":"` + proj + `","data":{"ticket":"t-aaaa"` + extra + `}}` + "\n"
	}
	// an earlier sprint of the same ticket, two days back: never served
	writeFile(t, filepath.Join(home, "events", "2026-11-01.jsonl"), ev("00000000000000a1", "2026-11-01T09:00:00.000Z", "wrapup.gate_finished", `,"gate":"doc-audit","result":"ran"`))
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("00000000000000b1", "2026-11-02T09:00:00.000Z", "sprint.started", "")+
		ev("00000000000000b2", "2026-11-02T10:00:00.000Z", "gate.finished", `,"role":"evaluator","verdict":"pass"`)+
		ev("00000000000000b3", "2026-11-02T10:30:00.000Z", "wrapup.gate_finished", `,"gate":"code-simplifier","result":"ran"`)+
		ev("00000000000000b4", "2026-11-02T10:31:00.000Z", "wrapup.gate_started", `,"gate":"doc-audit"`))
	writeFile(t, filepath.Join(home, "events", "2026-11-03.jsonl"), ev("00000000000000c1", "2026-11-03T09:00:00.000Z", "gate.finished", `,"role":"reviewer","verdict":"YES"`)+
		ev("00000000000000c2", "2026-11-03T09:10:00.000Z", "wrapup.gate_finished", `,"gate":"break-it","result":"skipped"`)+
		ev("00000000000000c3", "2026-11-03T09:20:00.000Z", "gate.finished", `,"role":"reviewer","verdict":"YES"`))
	v1SprintCache = map[string][]map[string]any{}
	w := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	ids := []string{}
	for _, e := range v1Body(t, w)["events"].([]any) {
		ids = append(ids, e.(map[string]any)["id"].(string))
	}
	if got := strings.Join(ids, " "); got != "00000000000000b1 00000000000000b2 00000000000000b3 00000000000000b4 00000000000000c2 00000000000000c3" {
		t.Errorf("want sprint.started, the evaluator's pass, both wrapup rows and the latest reviewer, in log order; got %s", got)
	}
}

// t-1d4a: the sprint snapshot keeps the kinds the card names a row's model from, one per step.cost step and per session.model stage, so a
// closed ticket's card still has them once 500 newer events pushed them out of the events window. Protects GET /api/v1/sprint/<id>.
func TestAPIv1SprintKeepsTheModelKindsPerStepAndStage(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ev := func(id, ts, kind, extra string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"` + kind + `","source":"daemon","project":"` + proj + `","data":{"ticket":"t-aaaa"` + extra + `}}` + "\n"
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("00000000000000d1", "2026-11-02T09:00:00.000Z", "sprint.started", "")+
		ev("00000000000000d2", "2026-11-02T09:01:00.000Z", "session.model", `,"stage":"plan","model":"opus","line":"spawn"`)+
		ev("00000000000000d3", "2026-11-02T09:30:00.000Z", "session.model", `,"stage":"build","model":"opus","line":"same"`)+
		ev("00000000000000d4", "2026-11-02T09:40:00.000Z", "implement.started", `,"model":"sonnet","tier":"build"`)+
		ev("00000000000000d5", "2026-11-02T10:00:00.000Z", "step.cost", `,"step":"plan","models":"claude-opus-5-5:2"`)+
		ev("00000000000000d6", "2026-11-02T10:00:00.000Z", "step.cost", `,"step":"build","models":"claude-sonnet-5-5:19"`))
	v1SprintCache = map[string][]map[string]any{}
	w := v1Get(t, "GET", "/api/v1/sprint/t-aaaa", "")
	ids := []string{}
	for _, e := range v1Body(t, w)["events"].([]any) {
		ids = append(ids, e.(map[string]any)["id"].(string))
	}
	if got := strings.Join(ids, " "); got != "00000000000000d1 00000000000000d2 00000000000000d3 00000000000000d4 00000000000000d5 00000000000000d6" {
		t.Errorf("want sprint.started, both stages' session.model, implement.started and both steps' step.cost, in log order; got %s", got)
	}
}

// t-9cc4: the snapshot keeps what says a step is running: each stamp name's start and end (another stamp never hides them), the close's own
// start and refusal, and a stage's transcript model beside a later alias record. Protects GET /api/v1/sprint/<id> for the card's running row.
func TestAPIv1SprintKeepsRunningStepsAndSeenModels(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	n := 0
	ev := func(kind, extra string) string {
		n++
		return fmt.Sprintf(`{"schema":1,"id":"%016d","ts":"2026-11-02T09:%02d:00.000Z","kind":"%s","source":"sprint","project":"%s","data":{"ticket":"t-aaaa"%s}}`+"\n", n, n, kind, proj, extra)
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("sprint.started", "")+
		ev("session.model", `,"stage":"build","model":"claude-opus-5-6","line":"seen"`)+
		ev("session.model", `,"stage":"build","model":"opus","line":"same"`)+
		ev("evidence.started", `,"name":"pre-gate"`)+ // 4: replaced by 6
		ev("evidence.started", `,"name":"full","heavy":"board"`)+
		ev("evidence.started", `,"name":"pre-gate"`)+
		ev("evidence.stamped", `,"name":"pre-gate","exit":"0"`)+
		ev("evidence.refused", `,"name":"full","heavy":"board"`)+
		ev("complete.started", "")+ev("complete.refused", ""))
	v1SprintCache = map[string][]map[string]any{}
	ids := []string{}
	for _, e := range v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any) {
		ids = append(ids, strings.TrimLeft(e.(map[string]any)["id"].(string), "0"))
	}
	if got := strings.Join(ids, " "); got != "1 2 3 5 6 7 8 9 10" {
		t.Errorf("snapshot kept %s", got)
	}
}

// t-1a63: the sprint snapshot keeps each stage's newest session.fresh, so the close's never hides the build's row. Protects GET
// /api/v1/sprint/<id> for the card.
func TestAPIv1SprintKeepsFreshPerStage(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	n := 0
	ev := func(kind, extra string) string {
		n++
		return fmt.Sprintf(`{"schema":1,"id":"%016d","ts":"2026-11-02T09:%02d:00.000Z","kind":"%s","source":"sprint","project":"%s","data":{"ticket":"t-aaaa"%s}}`+"\n", n, n, kind, proj, extra)
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("sprint.started", "")+
		ev("session.fresh", `,"stage":"build","outcome":"asked"`)+ev("session.fresh", `,"stage":"build","outcome":"started"`)+
		ev("session.fresh", `,"stage":"close","outcome":"asked"`)+ev("session.fresh", `,"stage":"close","outcome":"not_taken","reason":"clear"`))
	v1SprintCache = map[string][]map[string]any{}
	ids := []string{}
	for _, e := range v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any) {
		ids = append(ids, strings.TrimLeft(e.(map[string]any)["id"].(string), "0"))
	}
	if got := strings.Join(ids, " "); got != "1 3 5" {
		t.Errorf("snapshot kept %s, want 1 3 5", got)
	}
}

// t-b098: the sprint snapshot serves the two session rules' events, so the card can say they fired. Protects GET /api/v1/sprint/<id>.
func TestAPIv1SprintServesTheSessionRules(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ev := func(n int, kind, extra string) string {
		return fmt.Sprintf(`{"schema":1,"id":"%016d","ts":"2026-11-02T09:%02d:00.000Z","kind":"%s","source":"sprint","project":"%s","data":{"ticket":"t-aaaa"%s}}`+"\n", n, n, kind, proj, extra)
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev(1, "sprint.started", "")+
		ev(2, "session.stop_ignored", `,"stage":"build","command":"wrapup-start"`)+
		ev(3, "session.model_mismatch", `,"stage":"build","model":"sonnet","live":"claude-opus-5-6","reason":"after_prompt"`))
	v1SprintCache = map[string][]map[string]any{}
	kinds := []string{}
	for _, e := range v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any) {
		kinds = append(kinds, e.(map[string]any)["kind"].(string))
	}
	if got := strings.Join(kinds, " "); got != "sprint.started session.stop_ignored session.model_mismatch" {
		t.Errorf("snapshot kept %s", got)
	}
}

// t-fdab: the sprint snapshot keeps the close question (close.asked) and the person's no (close.declined), the Confirm close row's
// inputs, beside close.confirmed. Protects GET /api/v1/sprint/<id> for the card and the desktop sidebar.
func TestAPIv1SprintKeepsTheCloseAskAndDecline(t *testing.T) {
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	proj := resolvedOrAbs(root)
	ev := func(id, ts, kind string) string {
		return `{"schema":1,"id":"` + id + `","ts":"` + ts + `","kind":"` + kind + `","source":"sprint","project":"` + proj + `","data":{"ticket":"t-aaaa"}}` + "\n"
	}
	writeFile(t, filepath.Join(home, "events", "2026-11-02.jsonl"), ev("00000000000000e1", "2026-11-02T09:00:00.000Z", "sprint.started")+
		ev("00000000000000e2", "2026-11-02T10:00:00.000Z", "close.asked")+
		ev("00000000000000e3", "2026-11-02T10:01:00.000Z", "close.declined"))
	v1SprintCache = map[string][]map[string]any{}
	kinds := []string{}
	for _, e := range v1Body(t, v1Get(t, "GET", "/api/v1/sprint/t-aaaa", ""))["events"].([]any) {
		kinds = append(kinds, e.(map[string]any)["kind"].(string))
	}
	if got := strings.Join(kinds, " "); got != "sprint.started close.asked close.declined" {
		t.Errorf("want sprint.started, close.asked, close.declined; got %s", got)
	}
}
