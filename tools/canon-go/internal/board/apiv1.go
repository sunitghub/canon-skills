// apiv1.go — t-0b89 slice 1: the read-only /api/v1 surface (sessions, ticket metadata, a sprint snapshot) and `canon api schema`.
// Reads are token-free on loopback like the board's other reads: the Host check in handle() runs first, GET is the only method that
// does anything, and no response carries a CORS header, so a web page cannot read it. What it serves is chosen from allowlists (a
// ticket's metadata fields, an event line that passed the events schema), never filtered from something richer: ticket bodies are
// not served (they wait for t-e2c4's token). Every id is matched before a path or a lookup is built from it.
package board

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"canon/internal/common"
	"canon/internal/events"
)

const apiV1Schema = 1

// v1FieldMax caps a served ticket string: a title is a line of text, and a hostile file must not make a 20 MB reply.
const v1FieldMax = 200

var v1TicketIDRe = regexp.MustCompile(`^t-[a-z0-9]{4}$`)

// v1Ticket is a ticket's served fields, in this order; the one list the handler, the schema and the tests share.
var v1Ticket = []string{"id", "title", "status", "type", "priority", "created", "closed", "tags", "agent", "working", "plan_tier", "spec_check"} // t-ac13: + tags, agent (the desktop sidebar); t-e7b9: + working; t-fdab: + plan_tier, spec_check

// v1TicketSource names the ticket key a served field is read from when the two differ (t-ac13: agent is the front matter's run_agent).
var v1TicketSource = map[string]string{"agent": "run_agent"}

// v1TicketShape builds a served field that is not a plain string from its own typed parts: a value is rebuilt, never passed through, so
// nothing richer than the allowlist can reach a reply. ok false serves nothing for that field.
var v1TicketShape = map[string]func(any) (any, bool){"working": v1Working}

// v1Working serves annotateWorking's label as {at, here} only (t-e7b9): the host name and the agent's pid stay on this machine.
func v1Working(v any) (any, bool) {
	w, _ := v.(map[string]any) // not a map: nil, whose lookups fail the checks below
	at, okAt := w["at"].(int64)
	here, okHere := w["here"].(bool)
	if !okAt || !okHere {
		return nil, false
	}
	return map[string]any{"at": at, "here": here}, true
}

// v1EventKeys are an event line's served keys (the stream's envelope, t-15b5; the machine's host name is not served).
var v1EventKeys = []string{"schema", "id", "ts", "kind", "source", "project", "actor", "data"}

// v1PipelineNode is a pipeline node's served keys (t-5ef8): the run order and what a ticket option skips, enough to draw a ticket's Sprint
// progress card. The prompt, reason and model a node also has stay on the board's own /api/pipeline.
var v1PipelineNode = []string{"id", "kind", "order", "on", "skip_on", "only", "group", "tier_gated"}

// v1SprintKinds are the lifecycle kinds the sprint snapshot keeps the latest of. Folding them into steps is t-5ef8's.
var v1SprintKinds = []string{"sprint.started", "plan.approved", "build.switch", "close.started", "gate.started", "gate.finished", "gate.rejected", "manual_qa.recorded", "wrapup.gate_started", "wrapup.gate_finished", "close.confirmed", "close.asked", "close.declined", "sprint.completed", "implement.started", "step.cost", "session.model", "evidence.started", "evidence.stamped", "evidence.refused", "complete.started", "complete.refused", "session.fresh", "session.stop_ignored", "session.model_mismatch"} // t-1a63: + session.fresh; t-9cc4: + evidence.*, complete.*; t-985c: + build.switch, close.started, manual_qa.recorded; t-bcc1: + wrapup.*; t-1d4a: + the three kinds the card names a row's model from; t-fdab: + close.asked, close.declined

// v1SprintKey (t-bcc1): the snapshot keeps the latest event per kind and per gate role (gate.*) or wrapup gate (wrapup.*), so a later
// reviewer event no longer hides the evaluator's and each wrapup row keeps its own result.
func v1SprintKey(ev events.Event) string {
	if strings.HasPrefix(ev.Kind, "gate.") {
		return ev.Kind + "|" + fmt.Sprint(ev.Data["role"])
	}
	if strings.HasPrefix(ev.Kind, "wrapup.") {
		return ev.Kind + "|" + fmt.Sprint(ev.Data["gate"])
	}
	if ev.Kind == "step.cost" { // t-1d4a: one per main-session step
		return ev.Kind + "|" + fmt.Sprint(ev.Data["step"])
	}
	if ev.Kind == "session.fresh" { // t-1a63: per stage, so the close's never hides the build's
		return ev.Kind + "|" + fmt.Sprint(ev.Data["stage"])
	}
	if ev.Kind == "session.model" { // t-1d4a: the newest per stage, so Plan's survives Build's
		if ev.Data["line"] == "seen" { // t-9cc4: the full id read from the transcript: a later alias record never hides it
			return ev.Kind + "|" + fmt.Sprint(ev.Data["stage"]) + "|seen"
		}
		return ev.Kind + "|" + fmt.Sprint(ev.Data["stage"])
	}
	if strings.HasPrefix(ev.Kind, "evidence.") { // t-9cc4: per stamp name, so one stamp's start never hides another's end
		return ev.Kind + "|" + fmt.Sprint(ev.Data["name"])
	}
	return ev.Kind
}

// v1Responses are each route's top-level keys: the published response schema.
var v1Responses = map[string][]string{
	"/api/v1/sessions":            {"schema", "sessions"},
	"/api/v1/sessions/{id}":       {"schema", "session"},
	"/api/v1/sessions/{id}/state": {"schema", "id", "state"},
	"/api/v1/tickets":             {"schema", "tickets"},
	"/api/v1/tickets/{id}":        {"schema", "ticket"},
	"/api/v1/sprint/{ticket}":     {"schema", "ticket", "events"},
	"/api/v1/events":              {"schema", "events", "cursor", "run_start", "log_from"},
	"/api/v1/pipeline":            {"schema", "nodes"},
	"/api/v1/hello":               {"schema", "version", "commit", "protocol", "daemon_key", "pid", "port", "proof"}, // t-84b7
	"/api/v1/week":                {"schema", "days", "closed", "evaluated", "first_pass", "project"},                // t-ac13
}

// v1DaemonHeader says whether the daemon answered: a down daemon gives an empty list, which is not "no sessions".
func v1DaemonHeader(w http.ResponseWriter, up bool) {
	w.Header().Set("X-Cockpit-Daemon", map[bool]string{true: "up", false: "down"}[up])
}

func v1Error(w http.ResponseWriter, code int, msg string) {
	body, _ := json.Marshal(map[string]any{"schema": apiV1Schema, "error": msg})
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	w.Write(body)
}

func v1Send(w http.ResponseWriter, v map[string]any) {
	v["schema"] = apiV1Schema
	sendJSON(w, v)
}

// handleAPIv1 serves /api/v1/*. handle() has already passed the Host check and refused a foreign Origin or a cross-site request
// (t-dfa1). OPTIONS answers 204 with Allow and nothing else: no Access-Control-Allow-* header on any response, errors included.
func handleAPIv1(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Allow", "GET, OPTIONS")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "no-store")
	switch r.Method {
	case http.MethodOptions:
		w.WriteHeader(http.StatusNoContent)
		return
	case http.MethodGet:
	default:
		v1Error(w, http.StatusMethodNotAllowed, "read only: GET")
		return
	}
	// r.URL.Query() drops a part it cannot read, which would answer as if it was not given: refuse the query instead.
	if _, err := url.ParseQuery(r.URL.RawQuery); err != nil {
		v1Error(w, http.StatusBadRequest, "bad query")
		return
	}
	seg := strings.Split(strings.Trim(strings.TrimPrefix(strings.TrimRight(r.URL.Path, "/"), "/api/v1"), "/"), "/")
	switch {
	case len(seg) == 1 && seg[0] == "sessions":
		sessions, up := cockpitSessionsAnswer()
		v1DaemonHeader(w, up)
		v1Send(w, map[string]any{"sessions": cockpitSessionsIn(sessions, r.URL.Query().Get("root"))})
	case len(seg) >= 2 && len(seg) <= 3 && seg[0] == "sessions" && (len(seg) == 2 || seg[2] == "state"):
		if !common.SessionIDRe.MatchString(seg[1]) {
			v1Error(w, http.StatusBadRequest, "bad session id")
			return
		}
		sessions, up := cockpitSessionsAnswer()
		v1DaemonHeader(w, up)
		sessions = cockpitSessionsFor(sessions, seg[1], r.URL.Query().Get("root"))
		if len(seg) == 3 {
			state := "exited"
			if len(sessions) > 0 {
				if state, _ = sessions[0]["state"].(string); state == "" {
					state = "running"
				}
			}
			v1Send(w, map[string]any{"id": seg[1], "state": state})
			return
		}
		if len(sessions) == 0 {
			v1Error(w, http.StatusNotFound, "no such session")
			return
		}
		v1Send(w, map[string]any{"session": sessions[0]})
	case len(seg) == 1 && seg[0] == "tickets", len(seg) == 2 && seg[0] == "tickets":
		root, ok := effectiveRoot(r)
		if !ok {
			v1Error(w, http.StatusBadRequest, "unknown project")
			return
		}
		if len(seg) == 2 && !v1TicketIDRe.MatchString(seg[1]) {
			v1Error(w, http.StatusBadRequest, "bad ticket id")
			return
		}
		list := []map[string]any{}
		for _, t := range loadTickets(root) {
			if !v1TicketIDRe.MatchString(fmt.Sprint(t["id"])) { // the id is front-matter text: only a real ticket id is served
				continue
			}
			if len(seg) == 2 && fmt.Sprint(t["id"]) != seg[1] {
				continue
			}
			if len(seg) == 1 && fmt.Sprint(t["status"]) == "archived" {
				continue
			}
			list = append(list, v1TicketOf(t))
		}
		if len(seg) == 1 {
			v1Send(w, map[string]any{"tickets": list})
		} else if len(list) == 0 {
			v1Error(w, http.StatusNotFound, "no such ticket")
		} else {
			v1Send(w, map[string]any{"ticket": list[0]})
		}
	case len(seg) == 1 && seg[0] == "events":
		v1EventsSnapshot(w, r)
	case len(seg) == 2 && seg[0] == "events" && seg[1] == "stream":
		v1EventsStream(w, r)
	case len(seg) == 2 && seg[0] == "sprint":
		root, ok := v1ScopeRoot(w, r)
		if !ok {
			return
		}
		if !v1TicketIDRe.MatchString(seg[1]) {
			v1Error(w, http.StatusBadRequest, "bad ticket id")
			return
		}
		evs, ok, err := v1Sprint(events.Home(), root, seg[1])
		if err != nil {
			v1Error(w, http.StatusInternalServerError, "cannot read the event log")
			return
		}
		if !ok {
			w.Header().Set("Retry-After", "1")
			v1Error(w, http.StatusServiceUnavailable, "busy: try again")
			return
		}
		v1Send(w, map[string]any{"ticket": seg[1], "events": evs})
	case len(seg) == 1 && seg[0] == "pipeline":
		root, ok := pipelineRoot(r)
		if !ok {
			v1Error(w, http.StatusBadRequest, "unknown project")
			return
		}
		nodes, err := pipelineResolve(root)
		if err != nil {
			v1Error(w, http.StatusInternalServerError, "cannot read the pipeline")
			return
		}
		v1Send(w, map[string]any{"nodes": v1PipelineOf(nodes)})
	case len(seg) == 1 && seg[0] == "hello": // t-84b7
		v1Hello(w, r)
	case len(seg) == 1 && seg[0] == "week": // t-ac13: the desktop status bar's "This week" line
		if !v1ScanGate.acquire() {
			w.Header().Set("Retry-After", "1")
			v1Error(w, http.StatusServiceUnavailable, "busy: try again")
			return
		}
		defer v1ScanGate.release()
		var inScope func(string) bool
		// pid is echoed: the footer names a project only when core counted that one (a core older than ?project= counts all)
		pid := ""
		if r.URL.Query().Has("project") { // the desktop's footer names the project on screen (user, VM walk); without it, every project
			root, ok := v1ScopeRoot(w, r)
			if !ok {
				return
			}
			inScope, pid = v1Scope(v1Resolve(root)), r.URL.Query().Get("project")
		}
		week, err := weekSummary(events.Home(), weekDays, time.Now(), inScope)
		if err != nil {
			v1Error(w, http.StatusInternalServerError, "cannot read the event log")
			return
		}
		week["project"] = pid
		v1Send(w, week)
	default:
		v1Error(w, http.StatusNotFound, "no such route")
	}
}

// v1TicketOf copies only the served fields. A ticket map also holds its body and doc text; none of it can reach a response from here.
func v1TicketOf(t ticket) map[string]any {
	out := map[string]any{}
	for _, k := range v1Ticket {
		src := k
		if s, ok := v1TicketSource[k]; ok {
			src = s
		}
		if v, ok := t[src]; ok {
			if shape, has := v1TicketShape[k]; has {
				if v, ok = shape(v); !ok {
					continue
				}
			} else if str, isStr := v.(string); isStr && utf8.RuneCountInString(str) > v1FieldMax {
				v = string([]rune(str)[:v1FieldMax])
			}
			out[k] = v
		}
	}
	return out
}

// v1Slots bounds how many of one kind of work run at once (t-8d45): a route that needs no token must not let a client start unbounded scans or
// streams. acquire says whether a slot was free; every acquire is paired with a release.
type v1Slots chan struct{}

func (s v1Slots) acquire() bool {
	select {
	case s <- struct{}{}:
		return true
	default:
		return false
	}
}

func (s v1Slots) release() { <-s }

// v1ScanGate bounds the day-file scans running at once, the sprint snapshot's and the events snapshot's: a scan reads up to the retained days.
var v1ScanGate = make(v1Slots, 2)

var (
	v1SprintMu    sync.Mutex
	v1SprintCache = map[string][]map[string]any{} // root|ticket|day-file signature -> the answer; a changed file is a new key
)

// v1Signature names the day files as they are now (name, size, mtime), so an unchanged log is not scanned twice.
func v1Signature(files []string) string {
	var b strings.Builder
	for _, f := range files {
		if fi, err := os.Stat(f); err == nil {
			fmt.Fprintf(&b, "%s:%d:%d;", filepath.Base(f), fi.Size(), fi.ModTime().UnixNano())
		}
	}
	return b.String()
}

// v1Sprint is the latest valid event of each lifecycle kind (per gate role and wrapup gate, t-bcc1) for one ticket of one project, in log order, back to the day of its newest sprint.started. Lines that fail the events
// schema are skipped by the reader; the values are text from the log, served as data. ok is false when two scans are already running; err is a log folder that cannot be listed.
func v1Sprint(home, root, ticketID string) (out []map[string]any, ok bool, err error) {
	root = v1Resolve(root) // events carry the resolved path (emitEvent)
	files, err := events.Days(home)
	if err != nil {
		return nil, false, err
	}
	key := root + "|" + ticketID + "|" + v1Signature(files)
	v1SprintMu.Lock()
	cached, hit := v1SprintCache[key]
	v1SprintMu.Unlock()
	if hit {
		return cached, true, nil
	}
	if !v1ScanGate.acquire() {
		return nil, false, nil
	}
	defer v1ScanGate.release()
	out = v1SprintScan(files, root, ticketID)
	v1SprintMu.Lock()
	if len(v1SprintCache) >= 128 {
		v1SprintCache = map[string][]map[string]any{}
	}
	v1SprintCache[key] = out
	v1SprintMu.Unlock()
	return out, true, nil
}

// v1RootRe is a root the read API accepts (t-9f86): absolute, either `/…` or a drive form `X:/…` / `X:\…`, on every OS (a Windows
// client sends C:/Users/…; a test or a Git Bash client may send /c/…); eventKey compares the forms.
var v1RootRe = regexp.MustCompile(`^(/|[A-Za-z]:[/\\])`)

// v1ScopeRoot is the project an events or sprint route answers for (t-9f86): `?root=<absolute folder>` when given (so `canon events`
// run in any project shows that project, not the folder the board started in), else effectiveRoot (`?project=<registry id>` or the
// board's own root). An empty, relative or control-character root, or root together with project, is 400 `bad root`; an unknown
// project id stays 400 `unknown project`. It writes the error itself and returns false.
func v1ScopeRoot(w http.ResponseWriter, r *http.Request) (string, bool) {
	q := r.URL.Query()
	if q.Has("root") {
		raw := q.Get("root")
		bad := q.Get("project") != "" || !v1RootRe.MatchString(raw)
		for _, c := range raw {
			if c < 0x20 || c == 0x7f {
				bad = true
			}
		}
		if bad {
			v1Error(w, http.StatusBadRequest, "bad root")
			return "", false
		}
		return raw, true
	}
	root, ok := effectiveRoot(r)
	if !ok {
		v1Error(w, http.StatusBadRequest, "unknown project")
	}
	return root, ok
}

// v1Resolve resolves symlinks in a root (events carry the resolved path) only when the root is absolute on THIS host: a drive form on
// Unix, or a Git Bash /c/… form on Windows, would be read as relative (C:\c\… there); eventKey matches those forms as given.
func v1Resolve(p string) string {
	if !filepath.IsAbs(p) {
		return p
	}
	return resolvedOrAbs(p)
}

// v1Scope says whether an event's project is the root or one of its live worktrees: the one filter every events route applies, so no route can
// serve another project's events.
func v1Scope(root string) func(project string) bool {
	live := map[string]bool{}
	for _, e := range registeredWorktrees(root) {
		live[resolvedOrAbs(fmt.Sprint(e["path"]))] = true
	}
	return func(project string) bool { return belongsTo(project, root, live) }
}

// v1EventOf is an event as every events route serves it: the envelope keys of v1EventKeys and nothing else (the machine's host name is not served).
func v1EventOf(ev events.Event) map[string]any {
	m := map[string]any{"schema": events.Schema, "id": ev.ID, "ts": ev.TS.Format("2006-01-02T15:04:05.000Z"), "kind": ev.Kind, "source": ev.Source, "project": ev.Project, "data": ev.Data}
	if ev.Actor != "" {
		m["actor"] = ev.Actor
	}
	return m
}

func v1SprintScan(files []string, root, ticketID string) []map[string]any {
	inScope := v1Scope(root)
	want := map[string]bool{}
	for _, k := range v1SprintKinds {
		want[k] = true
	}
	var days []string // newest first
	byDay := map[string][]string{}
	for _, path := range files {
		day := strings.TrimSuffix(filepath.Base(path), ".gz")
		if _, seen := byDay[day]; !seen {
			days = append(days, day)
		}
		byDay[day] = append(byDay[day], path) // a day with a .gz twin lists the .gz first
	}
	latest := map[string]events.Event{}
	order := map[string]string{} // key -> "<day>/<line no>": log order across days
	for _, day := range days {   // a key found in a later day needs no older one
		var inDay map[string]events.Event
		var pos map[string]string
		for _, path := range byDay[day] { // the twin holds the same lines; when the .gz cannot be read to its end, the plain file is the day
			inDay, pos = map[string]events.Event{}, map[string]string{}
			n := 0
			err := events.EachIn(path, func(ev events.Event) {
				n++
				if want[ev.Kind] && ev.Data["ticket"] == ticketID && inScope(ev.Project) {
					k := v1SprintKey(ev)
					inDay[k] = ev
					pos[k] = fmt.Sprintf("%s/%09d", day, n)
				}
			})
			if err == nil {
				break
			}
		}
		for k, ev := range inDay {
			if _, have := latest[k]; !have {
				latest[k], order[k] = ev, pos[k]
			}
		}
		// t-bcc1: the day holding the ticket's newest sprint.started is the sprint's first: an older day belongs to an earlier sprint
		if _, started := inDay["sprint.started"]; started {
			break
		}
	}
	kinds := make([]string, 0, len(latest))
	for k := range latest {
		kinds = append(kinds, k)
	}
	sort.Slice(kinds, func(i, j int) bool { return order[kinds[i]] < order[kinds[j]] })
	out := []map[string]any{}
	for _, k := range kinds {
		out = append(out, v1EventOf(latest[k]))
	}
	return out
}

// v1PipelineOf serves each node's v1PipelineNode keys and nothing else; an absent group, skip_on or only is "".
func v1PipelineOf(nodes []pipelineNode) []map[string]any {
	out := make([]map[string]any, 0, len(nodes))
	for _, n := range nodes {
		out = append(out, map[string]any{"id": n.ID, "kind": n.Kind, "order": n.Order, "on": n.On, "skip_on": n.SkipOn, "only": n.Only, "group": n.Group, "tier_gated": n.Tier})
	}
	return out
}

// apiSchema is `canon api schema`: every event kind with its fields (from the events kinds table), the served ticket and event keys,
// and each route's response keys, from the same variables the handlers use.
func apiSchema() map[string]any {
	kinds := map[string]any{}
	for _, k := range events.Kinds() {
		kinds[k] = events.Fields(k)
	}
	return map[string]any{"schema": apiV1Schema, "events": map[string]any{"schema": events.Schema, "envelope": v1EventKeys, "kinds": kinds},
		"ticket": v1Ticket, "pipeline_node": v1PipelineNode, "responses": v1Responses, "streams": v1Streams}
}

func apiCLI(args []string, stdout, stderr io.Writer) int {
	if len(args) < 1 || args[0] != "schema" || (len(args) == 2 && args[1] != "--json") || len(args) > 2 {
		fmt.Fprintln(stderr, "usage: canon-go api schema [--json]")
		return 2
	}
	b, _ := json.MarshalIndent(apiSchema(), "", "  ")
	fmt.Fprintln(stdout, string(b))
	return 0
}
