package board

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math/rand"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

// Protects GET /api/v1/events and /api/v1/events/stream (t-8d45, slice 2 of t-0b89): the newest events of a project, a stream that resumes from the
// last id it was given with no duplicate and no gap, a cursor that is client input and never reaches a path unchecked, and the caps on a route
// that needs no token.

type evFix struct {
	t    *testing.T
	home string
	proj string
	srv  *httptest.Server
}

// newEvFix points CANON_HOME at a fresh log, lowers the stream's timings and serves the board's real handler on a loopback port.
func newEvFix(t *testing.T) *evFix {
	t.Helper()
	root := setupTestProject(t)
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	poll, keep, life, write := v1StreamPoll, v1StreamKeepAlive, v1StreamLifetime, v1StreamWrite
	v1StreamPoll = 15 * time.Millisecond
	t.Cleanup(func() { v1StreamPoll, v1StreamKeepAlive, v1StreamLifetime, v1StreamWrite = poll, keep, life, write })
	srv := httptest.NewServer(http.HandlerFunc(handle))
	t.Cleanup(srv.Close)
	return &evFix{t: t, home: home, proj: resolvedOrAbs(root), srv: srv}
}

// line is a valid event line for project p, id n.
func (f *evFix) line(n int, p string) string {
	return fmt.Sprintf(`{"schema":1,"id":"%016x","ts":"2026-11-10T09:00:00.000Z","kind":"ticket.closed","source":"tkt","project":"%s","data":{"ticket":"t-aaaa"}}`+"\n", n, p)
}

func (f *evFix) append(day string, body string) {
	f.t.Helper()
	path := filepath.Join(f.home, "events", day+".jsonl")
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		f.t.Fatal(err)
	}
	w, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY|os.O_CREATE, 0o600)
	if err != nil {
		f.t.Fatal(err)
	}
	w.WriteString(body)
	w.Close()
}

func (f *evFix) get(target string, hdr map[string]string) *http.Response {
	f.t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	f.t.Cleanup(cancel)
	req, _ := http.NewRequestWithContext(ctx, "GET", f.srv.URL+target, nil)
	req.Host = "127.0.0.1:8423"
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		f.t.Fatal(err)
	}
	f.t.Cleanup(func() { resp.Body.Close() })
	return resp
}

// frame is one server-sent event as it arrived.
type frame struct{ id, data string }

// sseReader is the one goroutine reading a stream's body, so every read of it sees every frame once (two readers on one body would split them).
type sseReader struct{ ch chan frame }

func newSSE(resp *http.Response) *sseReader {
	r := &sseReader{ch: make(chan frame, 64)}
	go func() {
		sc := bufio.NewScanner(resp.Body)
		var cur frame
		for sc.Scan() {
			switch l := sc.Text(); {
			case strings.HasPrefix(l, "id: "):
				cur.id = strings.TrimPrefix(l, "id: ")
			case strings.HasPrefix(l, "data: "):
				cur.data = strings.TrimPrefix(l, "data: ")
			case l == "" && cur.data != "":
				r.ch <- cur
				cur = frame{}
			}
		}
		close(r.ch)
	}()
	return r
}

// next reads n data frames, or fails after two seconds.
func (r *sseReader) next(t *testing.T, n int) []frame {
	t.Helper()
	var out []frame
	for len(out) < n {
		select {
		case fr, ok := <-r.ch:
			if !ok {
				t.Fatalf("the stream ended after %d of %d frames", len(out), n)
			}
			out = append(out, fr)
		case <-time.After(2 * time.Second):
			t.Fatalf("timed out after %d of %d frames", len(out), n)
		}
	}
	return out
}

func frameIDs(fs []frame) string {
	var out []string
	for _, f := range fs {
		i := strings.Index(f.data, `"id":"`)
		out = append(out, strings.TrimLeft(f.data[i+6:i+22], "0"))
	}
	return strings.Join(out, ",")
}

func waitFor(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for i := 0; i < 200; i++ {
		if ok() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", what)
}

// Prod path: GET /api/v1/events (t-8d45): the newest limit events of the project oldest first, only the envelope keys, nothing of another project,
// the cursor at the end of the log, and a bad limit refused before any scan. Hand count: events 1..5 are the project's (day one has 1,2,3 and a
// bad line, day two has 4 and another project's 9, then 5), so limit 2 is 4,5.
func TestAPIv1EventsSnapshot(t *testing.T) {
	f := newEvFix(t)
	if b := v1Body(t, v1Get(t, "GET", "/api/v1/events", "")); len(b["events"].([]any)) != 0 || b["cursor"] != "" {
		t.Fatalf("no log yet: %v", b)
	}
	f.append("2026-11-09", f.line(1, f.proj)+f.line(2, f.proj)+"not json\n"+f.line(3, f.proj))
	f.append("2026-11-10", f.line(4, f.proj)+f.line(9, "/elsewhere")+f.line(5, f.proj)+`{"schema":1,"id":"00000000000000f2","ts":"2026-11-10T09:00:00.000Z","kind":"ticket.closed","source":"tkt","project":"`+f.proj+`","data":{"ticket":"t-aaaa","evil":"<script>"}}`+"\n")
	w := v1Get(t, "GET", "/api/v1/events", "")
	b := v1Body(t, w)
	got := b["events"].([]any)
	if w.Code != 200 || len(got) != 5 || got[0].(map[string]any)["id"] != "0000000000000001" || got[4].(map[string]any)["id"] != "0000000000000005" {
		t.Fatalf("default limit: %d %s", w.Code, w.Body)
	}
	if strings.Contains(w.Body.String(), "elsewhere") || strings.Contains(w.Body.String(), "script") || strings.Contains(w.Body.String(), `"host"`) {
		t.Errorf("served another project's event, a line that fails the schema or the host: %s", w.Body)
	}
	for _, e := range got {
		for k := range e.(map[string]any) {
			if !containsString(v1EventKeys, k) {
				t.Errorf("key %q is not in the published envelope", k)
			}
		}
	}
	two := v1Body(t, v1Get(t, "GET", "/api/v1/events?limit=2", ""))
	if ids := two["events"].([]any); len(ids) != 2 || ids[0].(map[string]any)["id"] != "0000000000000004" || ids[1].(map[string]any)["id"] != "0000000000000005" {
		t.Errorf("limit 2: %v", two["events"])
	}
	day, err := os.Stat(filepath.Join(f.home, "events", "2026-11-10.jsonl")) // every line is complete, so the end of the log is the file's size
	if err != nil {
		t.Fatal(err)
	}
	if want := fmt.Sprintf("2026-11-10:%d", day.Size()); two["cursor"] != want {
		t.Errorf("the cursor is the end of the newest day: %v, want %s", two["cursor"], want)
	}
	if one := v1Body(t, v1Get(t, "GET", "/api/v1/events?limit=1", ""))["events"].([]any); len(one) != 1 || one[0].(map[string]any)["id"] != "0000000000000005" {
		t.Errorf("limit 1 is the newest event: %v", one)
	}
	if len(v1Body(t, v1Get(t, "GET", "/api/v1/events?limit=500", ""))["events"].([]any)) != 5 {
		t.Error("limit 500 is allowed")
	}
	for _, ok := range []string{"5", "05", "00005", "0500", "000000500"} { // the value is what counts, not the digits typed
		if w := v1Get(t, "GET", "/api/v1/events?limit="+ok, ""); w.Code != 200 {
			t.Errorf("limit=%q: %d %s", ok, w.Code, w.Body)
		}
	}
	for _, bad := range []string{"0", "501", "abc", "-1", "+5", "1e2", "5%20", "99999", "1.5", "%00", "0501", "000000000500", "9999999999"} {
		if w := v1Get(t, "GET", "/api/v1/events?limit="+bad, ""); w.Code != 400 || v1Body(t, w)["error"] != "bad limit" {
			t.Errorf("limit=%q: %d %s", bad, w.Code, w.Body)
		}
	}
	if w := v1Get(t, "GET", "/api/v1/events?project=nope", ""); w.Code != 400 {
		t.Errorf("unknown project: %d", w.Code)
	}
	for k := range v1Body(t, v1Get(t, "GET", "/api/v1/events", "")) {
		if !containsString(v1Responses["/api/v1/events"], k) {
			t.Errorf("response key %q is not in the published schema", k)
		}
	}
}

func containsString(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

// Prod path: a client subscribes, disconnects and resumes (t-8d45 criterion): every missed event once, in order, across a day change, past a bad line
// and another project's event, then live ones. Hand count: 3 live, then (4, 5) on day one, a bad line, 9 (other project), 6 on a new day, so the
// resume gets 4,5,6; then 8 arrives live. No stream may repeat an id.
func TestAPIv1EventsStreamResumesWithoutDuplicatesOrGaps(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-09", f.line(1, f.proj)+f.line(2, f.proj))
	snap := v1Body(t, v1Get(t, "GET", "/api/v1/events", ""))
	first := f.get("/api/v1/events/stream?cursor="+snap["cursor"].(string), nil)
	if first.StatusCode != 200 || first.Header.Get("Content-Type") != "text/event-stream" || first.Header.Get("Cache-Control") != "no-store" || first.Header.Get("X-Accel-Buffering") != "no" || first.Header.Get("Access-Control-Allow-Origin") != "" {
		t.Fatalf("stream headers: %d %v", first.StatusCode, first.Header)
	}
	f.append("2026-11-09", f.line(3, f.proj))
	firstR := newSSE(first)
	got := firstR.next(t, 1)
	if frameIDs(got) != "3" || !strings.HasPrefix(got[0].id, "2026-11-09:") {
		t.Fatalf("live event: %v", got)
	}
	last := got[0].id
	first.Body.Close() // the client drops
	waitFor(t, "the stream's slot to free", func() bool { return len(v1StreamSlots) == 0 })
	f.append("2026-11-09", f.line(4, f.proj)+f.line(5, f.proj)+"not json\n"+f.line(9, "/elsewhere"))
	f.append("2026-11-10", f.line(6, f.proj))
	second := f.get("/api/v1/events/stream", map[string]string{"Last-Event-ID": last})
	secondR := newSSE(second)
	missed := secondR.next(t, 3)
	if frameIDs(missed) != "4,5,6" || !strings.HasPrefix(missed[2].id, "2026-11-10:") {
		t.Fatalf("missed events: %v", missed)
	}
	f.append("2026-11-10", f.line(8, f.proj))
	if live := secondR.next(t, 1); frameIDs(live) != "8" {
		t.Fatalf("after the missed ones: %v", live)
	}
	// a third resume from the id of event 5 gets 6 and 8 and nothing before
	third := f.get("/api/v1/events/stream?cursor="+missed[1].id, nil)
	if again := newSSE(third).next(t, 2); frameIDs(again) != "6,8" {
		t.Errorf("resume from 5: %v", again)
	}
}

// Prod path: a stream with no cursor starts at the end of the log (t-8d45): what is already there is the snapshot's, not the stream's.
func TestAPIv1EventsStreamWithNoCursorStartsAtTheEnd(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj)+f.line(2, f.proj))
	resp := f.get("/api/v1/events/stream", nil)
	f.append("2026-11-10", f.line(3, f.proj))
	if got := newSSE(resp).next(t, 1); frameIDs(got) != "3" {
		t.Errorf("first frame: %v", got)
	}
}

// Prod path: a subscriber that connects before the log exists (t-8d45) gets the first event once a day file appears.
func TestAPIv1EventsStreamBeforeAnyLogExists(t *testing.T) {
	f := newEvFix(t)
	resp := f.get("/api/v1/events/stream", nil)
	f.append("2026-11-10", f.line(1, f.proj))
	if got := newSSE(resp).next(t, 1); frameIDs(got) != "1" {
		t.Errorf("first frame: %v", got)
	}
}

// Prod path: the cursor is client input (t-8d45): each of these is a 400 with a JSON error that does not echo it, whether it came in the header or the
// query, and a cursor into a day that is only gzipped or past the file's end is refused too.
func TestAPIv1EventsStreamRefusesHostileCursors(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	size := len(f.line(1, f.proj))
	writeGzDay(t, filepath.Join(f.home, "events", "2026-11-01.jsonl.gz"), f.line(7, f.proj))
	for _, c := range []string{"../../x:0", "..%2F..%2Fx:0", "2026-11-10:-1", "2026-11-10:abc", "2026-13-45:0", "2026-11-09:0", "2026-11-01:0", "2025-01-01:0",
		fmt.Sprintf("2026-11-10:%d", size+1), "2026-11-10:99999999999999999999", "2026-11-10", "x", "2026-11-10:0:0", "%00"} {
		for how, resp := range map[string]*http.Response{"query": f.get("/api/v1/events/stream?cursor="+c, nil), "header": f.get("/api/v1/events/stream", map[string]string{"Last-Event-ID": strings.ReplaceAll(c, "%2F", "/")})} {
			body, _ := io.ReadAll(resp.Body)
			if how == "header" && strings.Contains(c, "%") {
				continue // a percent escape is meaningful only in a URL
			}
			if resp.StatusCode != 400 || !strings.Contains(string(body), `"error":"bad cursor`) || strings.Contains(string(body), "x:0") {
				t.Errorf("%s cursor %q: %d %s", how, c, resp.StatusCode, body)
			}
		}
	}
	if ok := f.get("/api/v1/events/stream?cursor=2026-11-10:"+fmt.Sprint(size), nil); ok.StatusCode != 200 {
		t.Errorf("a cursor at the end of the file is valid: %d", ok.StatusCode)
	}
}

// Prod path: at most v1StreamMax streams at once (t-8d45): the next one is a 503 with Retry-After, a refused cursor does not need a slot, and a closed
// stream frees its own.
func TestAPIv1EventsStreamCapAndSlotRelease(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	var held []*http.Response
	for i := 0; i < v1StreamMax; i++ {
		resp := f.get("/api/v1/events/stream", nil)
		if resp.StatusCode != 200 {
			t.Fatalf("stream %d: %d", i, resp.StatusCode)
		}
		held = append(held, resp)
	}
	full := f.get("/api/v1/events/stream", nil)
	body, _ := io.ReadAll(full.Body)
	if full.StatusCode != 503 || full.Header.Get("Retry-After") == "" || !strings.Contains(string(body), "too many streams") {
		t.Fatalf("the fifth stream: %d %v %s", full.StatusCode, full.Header, body)
	}
	if bad := f.get("/api/v1/events/stream?cursor=../../x:0", nil); bad.StatusCode != 400 {
		t.Errorf("a refused cursor is a 400 even when every slot is taken: %d", bad.StatusCode)
	}
	held[0].Body.Close()
	waitFor(t, "a slot to free", func() bool { return len(v1StreamSlots) == v1StreamMax-1 })
	if again := f.get("/api/v1/events/stream", nil); again.StatusCode != 200 {
		t.Errorf("after a stream closed: %d", again.StatusCode)
	}
	for _, h := range held[1:] {
		h.Body.Close()
	}
	waitFor(t, "every slot to free (no stream outlives its client)", func() bool { return len(v1StreamSlots) <= 1 })
}

// Prod path: a stream ends by itself after its lifetime and says it is alive while idle (t-8d45).
func TestAPIv1EventsStreamKeepAliveAndLifetime(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	v1StreamKeepAlive, v1StreamLifetime = 40*time.Millisecond, 400*time.Millisecond
	resp := f.get("/api/v1/events/stream", nil)
	done := make(chan string)
	go func() { b, _ := io.ReadAll(resp.Body); done <- string(b) }()
	select {
	case body := <-done:
		if n := strings.Count(body, ": keep-alive\n\n"); !strings.Contains(body, "retry: 3000") || n < 5 || n > 12 || strings.Contains(body, "data:") {
			t.Errorf("an idle stream: %d keep-alives (a 400 ms life at 40 ms: about 8) in %q", n, body)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("the stream did not end after its lifetime")
	}
	waitFor(t, "the slot to free", func() bool { return len(v1StreamSlots) == 0 })
}

// Prod path: the events routes follow slice 1's published schema (t-8d45): `canon-go api schema` lists the snapshot's keys and the stream's frame.
func TestAPIv1SchemaListsTheEventsRoutes(t *testing.T) {
	s := apiSchema()
	if r := s["responses"].(map[string][]string)["/api/v1/events"]; len(r) != 5 {
		t.Errorf("responses: %v", r)
	}
	st := s["streams"].(map[string]map[string]any)["/api/v1/events/stream"]
	if st["content_type"] != "text/event-stream" || st["max_streams"] != v1StreamMax || st["lifetime_s"] != 900 {
		t.Errorf("stream schema: %v", st)
	}
	for _, k := range []string{"frame", "resume", "keep_alive"} {
		if text, _ := st[k].(string); len(text) < 20 {
			t.Errorf("the schema's %s text is %q", k, text)
		}
	}
	if !strings.Contains(fmt.Sprint(st["keep_alive"]), fmt.Sprint(int(v1StreamKeepAlive/time.Second))) {
		t.Errorf("the keep-alive text must carry the variable's value: %v", st["keep_alive"])
	}
}

func writeGzDay(t *testing.T, path, body string) {
	t.Helper()
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	z := gzip.NewWriter(f)
	z.Write([]byte(body))
	z.Close()
	f.Close()
}

// Prod path: the stream route is as read only as the rest of /api/v1 (t-8d45): every method but GET is refused, OPTIONS answers 204 with Allow, a
// foreign Host is a 403, and no response carries a CORS header. A GET with a good Host is the one request that streams, so it is not made here.
func TestAPIv1EventsStreamIsReadOnlyHostCheckedAndNoCORS(t *testing.T) {
	newEvFix(t)
	for _, method := range []string{"OPTIONS", "POST", "PUT", "DELETE", "PATCH"} {
		w := v1Get(t, method, "/api/v1/events/stream", "")
		for k := range w.Header() {
			if strings.HasPrefix(strings.ToLower(k), "access-control-") {
				t.Errorf("%s sent %s", method, k)
			}
		}
		want := 405
		if method == "OPTIONS" {
			want = 204
		}
		if w.Code != want || w.Header().Get("Allow") != "GET, OPTIONS" {
			t.Errorf("%s: %d Allow=%q, want %d", method, w.Code, w.Header().Get("Allow"), want)
		}
	}
	if w := v1Get(t, "GET", "/api/v1/events/stream", "evil.example"); w.Code != 403 {
		t.Errorf("a foreign Host: %d, want 403", w.Code)
	}
}

// Prod path: a stream that starts when the newest day is only archived (break-it, t-8d45) stays open and delivers the first event of the file that
// appears; the snapshot's cursor for such a log is one the stream accepts.
func TestAPIv1EventsStreamWhenTheNewestDayIsArchived(t *testing.T) {
	f := newEvFix(t)
	os.MkdirAll(filepath.Join(f.home, "events"), 0o700)
	writeGzDay(t, filepath.Join(f.home, "events", "2026-11-01.jsonl.gz"), f.line(1, f.proj))
	snap := v1Body(t, v1Get(t, "GET", "/api/v1/events", ""))
	if snap["cursor"] != "2026-11-02:0" {
		t.Fatalf("snapshot cursor: %v", snap["cursor"])
	}
	bare := newSSE(f.get("/api/v1/events/stream", nil))
	withCursor := newSSE(f.get("/api/v1/events/stream?cursor="+snap["cursor"].(string), nil))
	f.append("2026-11-04", f.line(2, f.proj))
	if got := bare.next(t, 1); frameIDs(got) != "2" {
		t.Errorf("no cursor: %v", got)
	}
	if got := withCursor.next(t, 1); frameIDs(got) != "2" {
		t.Errorf("snapshot cursor: %v", got)
	}
}

// openingFrame reads a stream's first frame (up to the blank line), as raw lines.
func openingFrame(t *testing.T, resp *http.Response) []string {
	t.Helper()
	sc := bufio.NewScanner(resp.Body)
	var out []string
	for sc.Scan() {
		if sc.Text() == "" {
			return out
		}
		out = append(out, sc.Text())
	}
	t.Fatalf("no opening frame: %v", out)
	return nil
}

// Prod path: a stream names its starting place in the first frame (reviewer, t-8d45): a client that drops before its first event reconnects from that
// id and loses nothing appended meanwhile. The id is the snapshot's cursor, or the one the client sent; with no log yet there is none to send.
func TestAPIv1EventsStreamOpeningFrameCarriesTheStartCursor(t *testing.T) {
	f := newEvFix(t)
	if got := openingFrame(t, f.get("/api/v1/events/stream", nil)); strings.Join(got, "|") != "retry: 3000" {
		t.Errorf("no log yet: %v", got)
	}
	f.append("2026-11-10", f.line(1, f.proj)+f.line(2, f.proj))
	snap := v1Body(t, v1Get(t, "GET", "/api/v1/events", ""))["cursor"].(string)
	if got := openingFrame(t, f.get("/api/v1/events/stream", nil)); strings.Join(got, "|") != "retry: 3000|id: "+snap {
		t.Errorf("no cursor: %v, want the snapshot's %s", got, snap)
	}
	given := "2026-11-10:" + fmt.Sprint(len(f.line(1, f.proj)))
	if got := openingFrame(t, f.get("/api/v1/events/stream?cursor="+given, nil)); strings.Join(got, "|") != "retry: 3000|id: "+given {
		t.Errorf("with a cursor: %v, want %s", got, given)
	}
}

// oneJSON decodes a body that must be exactly one JSON document: a handler that writes a second response after the first leaves trailing data.
func oneJSON(t *testing.T, body []byte) map[string]any {
	t.Helper()
	dec := json.NewDecoder(bytes.NewReader(body))
	var m map[string]any
	if err := dec.Decode(&m); err != nil || dec.More() {
		t.Fatalf("not exactly one JSON document: %q", body)
	}
	return m
}

// Prod path: every refusal of the events routes is one JSON error with its fixed text (t-8d45, mutation sweep): an unknown project, a bad limit, a
// bad cursor, a full scan gate and a full stream table. A handler that went on after refusing would leave a second document in the body.
func TestAPIv1EventsRefusalsAreOneJSONError(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	check := func(what string, code int, retry, msg string, resp *http.Response, rec *httptest.ResponseRecorder) {
		t.Helper()
		var body []byte
		if rec != nil {
			resp = rec.Result()
		}
		body, _ = io.ReadAll(resp.Body)
		m := oneJSON(t, body)
		if resp.StatusCode != code || m["error"] != msg || resp.Header.Get("Retry-After") != retry {
			t.Errorf("%s: %d Retry-After=%q %v", what, resp.StatusCode, resp.Header.Get("Retry-After"), m)
		}
	}
	check("snapshot, unknown project", 400, "", "unknown project", nil, v1Get(t, "GET", "/api/v1/events?project=nope", ""))
	check("stream, unknown project", 400, "", "unknown project", f.get("/api/v1/events/stream?project=nope", nil), nil)
	check("bad limit", 400, "", "bad limit", nil, v1Get(t, "GET", "/api/v1/events?limit=0", ""))
	if resp := f.get("/api/v1/events/stream?cursor=2026-11-10:999999", nil); resp.StatusCode != 400 {
		t.Errorf("bad cursor: %d", resp.StatusCode)
	} else {
		body, _ := io.ReadAll(resp.Body)
		if m := oneJSON(t, body); !strings.HasPrefix(fmt.Sprint(m["error"]), "bad cursor") {
			t.Errorf("bad cursor: %v", m)
		}
	}
	for i := 0; i < cap(v1ScanGate); i++ {
		v1ScanGate <- struct{}{}
	}
	check("snapshot while scans are busy", 503, "1", "busy: try again", nil, v1Get(t, "GET", "/api/v1/events", ""))
	for i := 0; i < cap(v1ScanGate); i++ {
		<-v1ScanGate
	}
	for i := 0; i < v1StreamMax; i++ {
		v1StreamSlots <- struct{}{}
	}
	check("stream while the table is full", 503, "5", "too many streams: try again", f.get("/api/v1/events/stream", nil), nil)
	for i := 0; i < v1StreamMax; i++ {
		<-v1StreamSlots
	}
}

// Prod path: only the two routes exist (t-8d45): a longer or different path under /events, or the stream's name under another prefix, is a 404 and
// never a stream.
func TestAPIv1EventsRoutesAreExact(t *testing.T) {
	newEvFix(t)
	for _, target := range []string{"/api/v1/events/stream/extra", "/api/v1/events/other", "/api/v1/foo/stream", "/api/v1/events/stream/x/y", "/api/v1/stream"} {
		if w := v1Get(t, "GET", target, ""); w.Code != 404 {
			t.Errorf("%s: %d, want 404", target, w.Code)
		}
	}
}

// Prod path: a day file replaced by a shorter one under a running stream ends the stream (t-8d45): the client resumes or takes a snapshot, and no
// slot is held for bytes that will never come.
func TestAPIv1EventsStreamEndsWhenItsFileShrinks(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj)+f.line(2, f.proj))
	end := fmt.Sprintf("2026-11-10:%d", len(f.line(1, f.proj))*2)
	resp := f.get("/api/v1/events/stream?cursor="+end, nil)
	newSSE(resp) // read the opening frame in the background
	os.WriteFile(filepath.Join(f.home, "events", "2026-11-10.jsonl"), []byte(f.line(9, f.proj)), 0o600)
	waitFor(t, "the stream to end after its file shrank", func() bool { return len(v1StreamSlots) == 0 })
}

// Prod path: a client that stops reading is cut after the write deadline and its slot freed (t-8d45): four of them must not hold the table. The
// stream runs over a net.Pipe, which has no buffer, so the first frame the client does not read blocks and the deadline alone ends the stream
// (t-1775): over loopback TCP the kernel took in a backlog whose size and pace were the OS's, 0.55 s on the Mac and past waitFor's 2 s on the
// Linux runner from v0.85.1, and a 1 KB send buffer still let it drip in for 0.17 to 2.2 s.
func TestAPIv1EventsStreamCutsAStalledClient(t *testing.T) {
	f := newEvFix(t)
	v1StreamWrite = 100 * time.Millisecond
	f.append("2026-11-10", strings.Repeat(f.line(1, f.proj), 10))
	ln := &pipeListener{conns: make(chan net.Conn), done: make(chan struct{})}
	srv := &httptest.Server{Listener: ln, Config: &http.Server{Handler: http.HandlerFunc(handle)}} // no loopback socket of its own to leak
	srv.Start()
	t.Cleanup(srv.Close)
	client, server := net.Pipe()
	defer client.Close()
	ln.conns <- server
	fmt.Fprint(client, "GET /api/v1/events/stream?cursor=2026-11-10:0 HTTP/1.1\r\nHost: 127.0.0.1:8423\r\n\r\n")
	waitFor(t, "the stream to take its slot", func() bool { return len(v1StreamSlots) == 1 })
	waitFor(t, "the stalled client to be cut", func() bool { return len(v1StreamSlots) == 0 })
}

// pipeListener hands the server the ends of net.Pipe connections the test makes.
type pipeListener struct {
	conns chan net.Conn
	done  chan struct{}
	once  sync.Once
}

func (l *pipeListener) Accept() (net.Conn, error) {
	select {
	case c := <-l.conns:
		return c, nil
	case <-l.done:
		return nil, net.ErrClosed
	}
}

func (l *pipeListener) Close() error   { l.once.Do(func() { close(l.done) }); return nil }
func (l *pipeListener) Addr() net.Addr { return &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 8423} }

// Prod path: an idle stream says it is alive only when it has been silent (t-8d45): events flowing every 30 ms keep a 150 ms keep-alive from ever
// being written between them.
func TestAPIv1EventsKeepAliveWaitsForSilence(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	v1StreamKeepAlive, v1StreamLifetime = 150*time.Millisecond, 700*time.Millisecond
	resp := f.get("/api/v1/events/stream", nil)
	done := make(chan string)
	go func() { b, _ := io.ReadAll(resp.Body); done <- string(b) }()
	for i := 2; i < 14; i++ {
		time.Sleep(30 * time.Millisecond)
		f.append("2026-11-10", f.line(i, f.proj))
	}
	body := <-done
	if first, last := strings.Index(body, ": keep-alive"), strings.LastIndex(body, "data:"); first >= 0 && first < last {
		t.Errorf("a keep-alive was written while events were flowing: %q", body)
	}
	if strings.Count(body, "data:") != 12 {
		t.Errorf("events: %d of 12", strings.Count(body, "data:"))
	}
}

// Prod path: a backlog is read without sleeping between pages (t-8d45): 250 events at 100 a page arrive at once even with a poll of a second.
func TestAPIv1EventsStreamCatchesUpWithoutWaitingAPoll(t *testing.T) {
	f := newEvFix(t)
	v1StreamPoll = time.Second
	var b strings.Builder
	for i := 1; i <= 250; i++ {
		b.WriteString(f.line(i, f.proj))
	}
	f.append("2026-11-10", b.String())
	start := time.Now()
	got := newSSE(f.get("/api/v1/events/stream?cursor=2026-11-10:0", nil)).next(t, 250)
	if len(got) != 250 || time.Since(start) > 700*time.Millisecond {
		t.Errorf("%d frames in %v", len(got), time.Since(start))
	}
}

// Prod path: the lifetime ends a stream that is working through a backlog of events that are not its project's (t-8d45): nothing is written, so no
// failed write would end it. 100 000 such events, one per page, and a lifetime of 100 ms: it must end long before the backlog is read.
func TestAPIv1EventsLifetimeEndsAStreamReadingAnOutOfScopeBacklog(t *testing.T) {
	f := newEvFix(t)
	v1StreamBatch = 1
	t.Cleanup(func() { v1StreamBatch = 100 })
	var b strings.Builder
	line := f.line(1, "/elsewhere")
	for i := 0; i < 100000; i++ {
		b.WriteString(line)
	}
	f.append("2026-11-10", b.String())
	v1StreamLifetime = 100 * time.Millisecond
	start := time.Now()
	resp := f.get("/api/v1/events/stream?cursor=2026-11-10:0", nil)
	io.ReadAll(resp.Body)
	if took := time.Since(start); took > 1500*time.Millisecond {
		t.Errorf("the stream outlived its 100 ms lifetime by reading the backlog: %v", took)
	}
}

// Prod path: GET /api/v1/events?ticket= (t-eeb1), the Sprint progress card's events: only that ticket's run, without test.*, however many
// later events the project has; another project's start neither shows nor ends the search; a bad id is refused before any day is opened.
func TestAPIv1EventsTicketServesTheRun(t *testing.T) {
	f := newEvFix(t)
	ev := func(n int, kind, proj, ticket, extra string) string {
		return fmt.Sprintf(`{"schema":1,"id":"%016x","ts":"2026-11-10T09:00:00.000Z","kind":"%s","source":"sprint","project":"%s","data":{"ticket":"%s"%s}}`+"\n", n, kind, proj, ticket, extra)
	}
	get := func(query string) (int, map[string]any) {
		w := v1Get(t, "GET", "/api/v1/events"+query, "")
		return w.Code, v1Body(t, w)
	}
	idsOf := func(b map[string]any) string {
		var out []string
		for _, e := range b["events"].([]any) {
			out = append(out, strings.TrimLeft(e.(map[string]any)["id"].(string), "0"))
		}
		return strings.Join(out, ",")
	}
	if c, b := get("?ticket=t-aaaa"); c != 200 || b["run_start"] != "none" || b["log_from"] != "" || idsOf(b) != "" {
		t.Fatalf("no log: %d %v", c, b)
	}
	role := `,"role":"evaluator"`
	f.append("2026-11-08", ev(1, "sprint.started", f.proj, "t-aaaa", "")) // an earlier sprint run, on an earlier day
	f.append("2026-11-09", ev(2, "gate.started", f.proj, "t-aaaa", role)) // the first run's gate: before the newest start
	f.append("2026-11-09", ev(3, "sprint.started", f.proj, "t-aaaa", "")+ev(4, "gate.started", f.proj, "t-aaaa", role))
	later := ev(5, "test.run", f.proj, "t-aaaa", "") + ev(6, "sprint.started", "/elsewhere", "t-aaaa", "") + ev(7, "gate.started", f.proj, "t-bbbb", role)
	for i := range 600 { // more than the limit, all another ticket's
		later += ev(1000+i, "ticket.closed", f.proj, "t-cccc", "")
	}
	f.append("2026-11-10", later+ev(8, "gate.started", f.proj, "t-aaaa", role))

	c, b := get("?ticket=t-aaaa&limit=500")
	if c != 200 || idsOf(b) != "3,4,8" || b["run_start"] != "served" || b["log_from"] != "2026-11-08" {
		t.Fatalf("the run: %d %s %v %v", c, idsOf(b), b["run_start"], b["log_from"])
	}
	_, plain := get("?limit=500")
	if b["cursor"] != plain["cursor"] || plain["cursor"] == "" || plain["run_start"] != "" || plain["log_from"] != "2026-11-08" {
		t.Errorf("cursor %v vs %v, run_start %q, log_from %v", b["cursor"], plain["cursor"], plain["run_start"], plain["log_from"])
	}
	if _, one := get("?ticket=t-aaaa&limit=1"); idsOf(one) != "8" || one["run_start"] != "cut" {
		t.Errorf("limit 1: %s %v", idsOf(one), one["run_start"])
	}
	if c, none := get("?ticket=t-zzzz"); c != 200 || idsOf(none) != "" || none["run_start"] != "none" {
		t.Errorf("unknown id: %d %v", c, none)
	}

	if err := os.WriteFile(filepath.Join(f.home, "events", "2026-11-07.jsonl.gz"), []byte("not gzip"), 0o600); err != nil {
		t.Fatal(err)
	}
	if c, b := get("?ticket=t-zzzz"); c != 200 || b["run_start"] != "unreadable" || b["log_from"] != "2026-11-07" {
		t.Errorf("unreadable older day: %d %v", c, b)
	}
	if err := os.WriteFile(filepath.Join(f.home, "events", "2026-11-11.jsonl.gz"), []byte("not gzip"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{"?ticket=t-aaaa", ""} {
		if c, _ := get(q); c != 500 {
			t.Errorf("unreadable newest day, %q: %d", q, c)
		}
	}
	// the newest day cannot be read, so a 400 here proves the id is refused before any day is opened
	for _, bad := range []string{"", "t-", "T-AAAA", "t-aaaaa", "t-aaa", "..%2F..%2Fx", "%00", "t-aaaa%0A", "t-%C2%A0aa", strings.Repeat("a", 5000)} {
		w := v1Get(t, "GET", "/api/v1/events?ticket="+bad, "")
		if w.Code != 400 || v1Body(t, w)["error"] != "bad ticket id" {
			t.Errorf("ticket=%.20q: %d %.80s", bad, w.Code, w.Body)
		}
	}
	// break-it, t-b259: a query Go cannot parse is refused, however a ticket name in it is spelled and also when it names none
	for _, q := range []string{"?ticket=%zz", "?ticket=t-aaaa;x", "?%74icket=%zz", "?%74icket=t-aaaa;", "?limit=1&tick%65t=t-aaaa;x", "?a;ticket=t-aaaa", "?x=%zz"} {
		if w := v1Get(t, "GET", "/api/v1/events"+q, ""); w.Code != 400 || v1Body(t, w)["error"] != "bad query" {
			t.Errorf("%s: %d %.80s", q, w.Code, w.Body)
		}
	}
	rng := rand.New(rand.NewSource(1))
	for range 300 {
		raw := make([]byte, rng.Intn(12))
		rng.Read(raw)
		id := string(raw)
		if rng.Intn(2) == 0 {
			id = "t-" + id
		}
		if v1TicketIDRe.MatchString(id) {
			continue
		}
		if w := v1Get(t, "GET", "/api/v1/events?ticket="+url.QueryEscape(id), ""); w.Code != 400 {
			t.Errorf("ticket=%q: %d", id, w.Code)
		}
	}
}

// Prod path: every /api/v1 route (t-b259): a query url.ParseQuery rejects is 400 `bad query`, never answered as if the dropped part was not
// given. A query that parses keeps its own refusal.
func TestAPIv1RefusesAQueryItCannotParse(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	routes := []string{"sessions", "sessions/x", "sessions/x/state", "tickets", "tickets/t-aaaa", "events", "events/stream", "sprint/t-aaaa", "pipeline", "hello", "week", "nope"}
	for _, route := range routes {
		for _, q := range []string{"root=%zz", "project=a;b", "x=%zz", "ro%6ft=%zz"} {
			target := "/api/v1/" + route + "?" + q
			if w := v1Get(t, "GET", target, ""); w.Code != 400 || v1Body(t, w)["error"] != "bad query" {
				t.Errorf("%s: %d %.80s", target, w.Code, w.Body)
			}
			if w := v1Get(t, "POST", target, ""); w.Code != 405 {
				t.Errorf("POST %s: %d", target, w.Code)
			}
			if w := v1Get(t, "OPTIONS", target, ""); w.Code != 204 {
				t.Errorf("OPTIONS %s: %d", target, w.Code)
			}
		}
	}
	for q, msg := range map[string]string{"ticket=T-AAAA": "bad ticket id", "limit=0": "bad limit", "root=rel": "bad root"} {
		if w := v1Get(t, "GET", "/api/v1/events?"+q, ""); w.Code != 400 || v1Body(t, w)["error"] != msg {
			t.Errorf("%s: %d %.80s", q, w.Code, w.Body)
		}
	}
	rng := rand.New(rand.NewSource(2))
	alphabet := []byte("abr=t&;%z0F+ /?#\x00\xff")
	for range 300 {
		raw := make([]byte, rng.Intn(14))
		for i := range raw {
			raw[i] = alphabet[rng.Intn(len(alphabet))]
		}
		req := httptest.NewRequest("GET", "/api/v1/events", nil)
		req.Host = "127.0.0.1:8423"
		req.URL.RawQuery = string(raw)
		w := httptest.NewRecorder()
		handle(w, req)
		_, parseErr := url.ParseQuery(string(raw))
		badQuery := w.Code == 400 && v1Body(t, w)["error"] == "bad query"
		if badQuery != (parseErr != nil) || w.Code >= 500 {
			t.Errorf("%q: %d %.80s (parse error %v)", raw, w.Code, w.Body, parseErr)
		}
	}
}

// Prod path: a day the reader refuses (a corrupt .gz takes the same error path as an over-cap one, t-b259) on the routes: /events is 500
// when its scan reaches it, a ticket's run behind it says `unreadable`, and a stream does not pass it.
func TestAPIv1EventsRoutesAndADayTheReaderRefuses(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	gz := func(day string) {
		if err := os.WriteFile(filepath.Join(f.home, "events", day+".jsonl.gz"), []byte("not gzip"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	gz("2026-11-09")
	if w := v1Get(t, "GET", "/api/v1/events", ""); w.Code != 500 || v1Body(t, w)["error"] != "cannot read the event log" {
		t.Errorf("older day: %d %s", w.Code, w.Body)
	}
	if w := v1Get(t, "GET", "/api/v1/events?ticket=t-zzzz", ""); w.Code != 200 || v1Body(t, w)["run_start"] != "unreadable" {
		t.Errorf("run behind it: %d %s", w.Code, w.Body)
	}
	gz("2026-11-11")
	if resp := f.get("/api/v1/events/stream", nil); resp.StatusCode != 500 {
		t.Errorf("stream, newest day: %d", resp.StatusCode)
	}
	resp := f.get("/api/v1/events/stream?cursor=2026-11-10:0", nil)
	body, err := io.ReadAll(resp.Body)
	if resp.StatusCode != 200 || err != nil || strings.Contains(string(body), "data:") {
		t.Errorf("stream reaching it: %d %v %s", resp.StatusCode, err, body)
	}
}

// Prod path: the events, sprint and week routes over a log folder that cannot be listed (t-b259): the Sprint progress card and the status
// bar get a 500, never an empty log. No folder is still an empty log.
func TestAPIv1AnUnlistableLogFolderIsAFiveHundred(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("a file in place of a folder reads as missing on Windows")
	}
	f := newEvFix(t)
	routes := []string{"/api/v1/events", "/api/v1/events?ticket=t-aaaa", "/api/v1/events/stream", "/api/v1/events/stream?cursor=2026-11-10:0", "/api/v1/sprint/t-aaaa", "/api/v1/week"}
	check := func(what string) {
		t.Helper()
		for _, route := range routes {
			resp := f.get(route, nil)
			if resp.StatusCode != 500 { // not read: a stream that wrongly opened would not end
				t.Errorf("%s, %s: %d", what, route, resp.StatusCode)
				continue
			}
			body, _ := io.ReadAll(resp.Body)
			if oneJSON(t, body)["error"] != "cannot read the event log" || strings.Contains(string(body), f.home) {
				t.Errorf("%s, %s: %d %s", what, route, resp.StatusCode, body)
			}
		}
	}
	if w := v1Get(t, "GET", "/api/v1/events", ""); w.Code != 200 || v1Body(t, w)["log_from"] != "" || len(v1Body(t, w)["events"].([]any)) != 0 {
		t.Errorf("no folder: %d %s", w.Code, w.Body)
	}
	for _, route := range []string{"/api/v1/sprint/t-aaaa", "/api/v1/week"} {
		if w := v1Get(t, "GET", route, ""); w.Code != 200 {
			t.Errorf("no folder, %s: %d %s", route, w.Code, w.Body)
		}
	}
	dir := filepath.Join(f.home, "events")
	if err := os.WriteFile(dir, []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	check("a file")
	if os.Geteuid() == 0 {
		return // root lists anything
	}
	if err := os.Remove(dir); err != nil {
		t.Fatal(err)
	}
	f.append("2026-11-10", f.line(1, f.proj))
	if err := os.Chmod(dir, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(dir, 0o700) })
	check("mode 000")
}

// Prod path: GET /api/v1/events for a client that has left (t-b259): the scan ends with no event list and its slot is free.
func TestAPIv1EventsScanOfAGoneClientReleasesItsSlot(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, target := range []string{"/api/v1/events", "/api/v1/events?ticket=t-aaaa"} {
		req := httptest.NewRequest("GET", target, nil).WithContext(ctx)
		req.Host = "127.0.0.1:8423"
		w := httptest.NewRecorder()
		handle(w, req)
		if _, listed := v1Body(t, w)["events"]; listed || len(v1ScanGate) != 0 {
			t.Errorf("%s: %d %s, %d slots held", target, w.Code, w.Body, len(v1ScanGate))
		}
	}
}

// Prod path: GET /api/v1/events and the cursor a subscriber takes from it (t-b259): a file named for no calendar date is no day of the reply,
// so the cursor is one the stream accepts.
func TestAPIv1EventsAJunkDayNameIsNoDay(t *testing.T) {
	f := newEvFix(t)
	f.append("2026-11-10", f.line(1, f.proj))
	for _, d := range []string{"9999-99-99", "2026-02-30", "2026-13-45", "0000-00-00"} {
		f.append(d, f.line(7, f.proj))
		if err := os.WriteFile(filepath.Join(f.home, "events", d+".jsonl.gz"), []byte("junk"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	w := v1Get(t, "GET", "/api/v1/events", "")
	b := v1Body(t, w)
	cursor, _ := b["cursor"].(string)
	if w.Code != 200 || b["log_from"] != "2026-11-10" || !strings.HasPrefix(cursor, "2026-11-10:") || len(b["events"].([]any)) != 1 {
		t.Fatalf("snapshot: %d %s", w.Code, w.Body)
	}
	if resp := f.get("/api/v1/events/stream?cursor="+cursor, nil); resp.StatusCode != 200 {
		t.Errorf("the reply's cursor is refused: %d", resp.StatusCode)
	}
}
