// Package events is canon's event stream, schema v1 (t-f182): one JSON line per event in a dated file,
// $CANON_HOME/events/YYYY-MM-DD.jsonl (UTC). It is the only writer: the board calls Emit directly, and the shell tools
// (tkt, sprint) reach it through `sprint-check event`, because bash's `printf >>` tears lines longer than about 1 KB
// when several writers append at once (.tickets/t-f182/evidence/spike). Each event is one open, one O_APPEND write
// and one close, so no descriptor is ever held across midnight.
//
// Observer-only: emitting never fails the change it describes, and only the first event of a UTC day takes longer (it also
// seals, gzips and prunes the log: seal.go). Callers emit after their own write
// succeeded and ignore the result; a failure is noted in events/emit-errors.log, best effort.
//
// v1 is additive-only from here on: t-0b89 (read API), t-4c09 (audit) and t-4381 read these fields.
package events

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"canon/internal/machine"
	"canon/internal/settings"
)

// Schema is the version every event carries.
const Schema = 1

type field struct {
	name string
	max  int // runes; a longer value is cut, never copied whole
}

// kinds is the v1 schema: each kind's data fields and their limits. Nothing outside this table is ever written.
var kinds = map[string][]field{
	"ticket.created":        {{"ticket", 64}, {"title", 200}, {"type", 16}, {"priority", 4}},
	"ticket.status_changed": {{"ticket", 64}, {"from", 32}, {"to", 32}},
	"ticket.closed":         {{"ticket", 64}},
	"sprint.started":        {{"ticket", 64}, {"gate_agents", 8}, {"run_preset", 40}, {"run_agent", 8}, {"run_pipeline", 16}, {"base", 40}, {"session", 64}}, // t-5eb5: session = the Cockpit scratch session it ran in. t-7a51: base = HEAD at the start (the door's base). t-ff14: gate_agents ok | missing; absent when it could not tell. t-2a21: the run's preset id (custom), agent and pipeline (canon-default or 12 hex)
	"sprint.completed":      {{"ticket", 64}, {"door", 12}, {"door_why", 200}, {"pipeline_added", 200}, {"head", 40}},                                        // t-7932: one-way | two-way from the diff, and its first reason
	// t-7e26: one per closed ticket, written by sprint complete from Claude Code's transcripts: token counts by phase, model ids, no transcript text
	// t-0829: plan_/build_/close_ x calls|input|cache_read|cache_write|output|peak are the main session's own numbers per phase (peak = the
	// largest single call's input + cache_read + cache_write); a phase with no calls has no fields. gate.cost: one per subagent run, keyed by agent_id.
	"sprint.cost": {{"ticket", 64}, {"planning", 12}, {"implementation", 12}, {"gates", 12}, {"cache_read", 12}, {"turns", 6}, {"gate_runs", 4}, {"models", 120},
		{"builder", 80}, {"same_model", 24}, // t-b6ad: builder = the model with the most implementation tokens; same_model = the gates (reviewer, evaluator) logged on it
		{"plan_calls", 8}, {"plan_input", 12}, {"plan_cache_read", 12}, {"plan_cache_write", 12}, {"plan_output", 12}, {"plan_peak", 12},
		{"build_calls", 8}, {"build_input", 12}, {"build_cache_read", 12}, {"build_cache_write", 12}, {"build_output", 12}, {"build_peak", 12},
		{"close_calls", 8}, {"close_input", 12}, {"close_cache_read", 12}, {"close_cache_write", 12}, {"close_output", 12}, {"close_peak", 12}},
	"gate.cost": {{"ticket", 64}, {"agent_id", 64}, {"role", 16}, {"agent_type", 32}, {"model", 80},
		{"calls", 8}, {"input", 12}, {"cache_read", 12}, {"cache_write", 12}, {"output", 12}, {"peak", 12},
		{"floor", 12}, {"growth", 12}, {"tool_calls", 8}, {"tools", 200}, {"minutes", 8}, {"cost_usd", 12}, {"unpriced", 120}, {"denied_tools", 200},
		{"start", 12}, {"effort", 120}, {"thinking", 12}},
	// t-0abe: one per main-session step with calls (plan, build, wrapup, security-review, close), written by sprint complete. floor = the
	// context of the first call of the step's session file; growth = peak - floor; tools = Name:count pairs, most used first; models =
	// model:calls; cost_usd from the Admin model registry's prices (absent, with unpriced naming the models, when a model has none);
	// denied_tools = permissions.deny's tool names (none when there are none, unknown when a settings file cannot be read). t-7b20 (gate.cost too):
	// start = the context of the row's own first call; effort = effort:calls pairs; thinking = the thinking part of output (absent when any call
	// with tokens has no count). A field a source cannot supply is absent.
	"step.cost": {{"ticket", 64}, {"step", 16}, {"calls", 8}, {"input", 12}, {"cache_read", 12}, {"cache_write", 12}, {"output", 12}, {"peak", 12},
		{"floor", 12}, {"growth", 12}, {"tool_calls", 8}, {"tools", 200}, {"user_turns", 6}, {"models", 120}, {"minutes", 8}, {"cost_usd", 12},
		{"unpriced", 120}, {"denied_tools", 200}, {"start", 12}, {"effort", 120}, {"thinking", 12}},
	// t-ec73: one per run of the callers list (tools/callers.sh). when = plan | first-commit | by-hand | pre-gate | reviewer | evaluator |
	// evaluator2; result = listed | none | incomplete | failed. Counts and fixed words only, never a name or a path.
	"callers.listed": {{"ticket", 64}, {"when", 16}, {"names", 8}, {"places", 8}, {"tests", 8}, {"ms", 8}, {"result", 12}},
	// t-7f89: one per class-tagged finding of a reviewer or evaluator report (sprint gate-done). listed = line | file | common | no: did the
	// saved callers list have that place; seen (t-ec73) = the same for the list the builder saw; absent when it could not tell. Never the finding's text.
	"gate.finding": {{"ticket", 64}, {"role", 16}, {"class", 40}, {"file", 300}, {"line", 8}, {"listed", 8}, {"seen", 8}, {"head", 40}},
	// t-8854: close gates and Cockpit sessions
	"gate.started":     {{"ticket", 64}, {"role", 16}, {"attempt", 4}, {"docs", 12}, {"model", 80}},                                                                                                 // t-e7f6: model = the dispatch model gate-snapshot resolved (absent for a ticket rule)
	"gate.finished":    {{"ticket", 64}, {"role", 16}, {"verdict", 16}, {"model", 80}, {"tokens", 12}, {"usage", 12}, {"minutes", 8}, {"tier", 16}, {"agent", 32}, {"act_on", 4}, {"model_id", 80}}, // t-9cc4: model_id = the full id the gate's own transcript names; t-ff14: agent = the transcript's agentType; t-9113: act_on = the reviewer's Act On items; t-9f75: usage = transcript | typed, with tokens
	"gate.rejected":    {{"ticket", 64}, {"role", 16}, {"reason", 32}, {"check", 32}, {"log_kind", 16}},                                                                                             // t-0517: check = the red or stale log (no .log) behind reason check_red; t-ca5c: also with stale_evidence, where log_kind = stale | unstamped | failed
	"evidence.started": {{"ticket", 64}, {"name", 32}, {"heavy", 8}},                                                                                                                                // t-9cc4: a stamp's command started; heavy = suite | board
	"evidence.refused": {{"ticket", 64}, {"name", 32}, {"heavy", 8}},                                                                                                                                // t-9cc4: its end when no stamp was written (refused after the run, or interrupted)
	"evidence.stamped": {{"ticket", 64}, {"name", 32}, {"exit", 4}, {"seconds", 8}, {"reused", 1}, {"heavy", 8}},                                                                                    // t-9113: one per stamp, so reruns can be counted; t-e398: reused=1 copied the pre-commit run
	// t-fe6e: one test.run per scripts/test.sh run that evidence.sh wraps (the pre-commit hook, a stamp), from the log's own suite-times block;
	// trigger = pre-commit | pre-commit-in-place | stamp | manual, scope = full | only, tree = the clean tree it ran (empty when the working tree
	// was not clean), seconds = the log's own total, failed = the count of failed suites. One test.suite per suite line: failed is 0 or 1.
	"test.run":          {{"run_id", 16}, {"trigger", 24}, {"name", 32}, {"ticket", 64}, {"tree", 64}, {"version", 32}, {"scope", 8}, {"suites", 6}, {"failed", 6}, {"exit", 4}, {"seconds", 8}},
	"test.suite":        {{"run_id", 16}, {"label", 160}, {"seconds", 8}, {"failed", 1}},
	"rule.deviation":    {{"ticket", 64}, {"rule", 24}, {"file", 300}, {"lines", 8}, {"tool_use", 64}}, // t-8bf0: one per bulk-read miss sprint complete finds in the transcripts
	"session.needs_you": {{"session", 64}, {"ticket", 64}, {"agent", 16}},
	"session.exited": {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"reason", 16},
		{"models", 120}, {"peak_context_pct", 4}, {"tokens_new", 12}, {"turns", 6}},
	"session.saved": {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"by", 16}},
	// t-393e: a restricted-GitHub session started; state is token | no-token | error | unsupported, never the token itself
	"session.github": {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"state", 16}},
	// t-9c10: a claude session started with Remote Control on (state on), or the daemon refused its settings.local.json (refused-tracked: git tracks it; refused-unknown: git or a symlinked .canon would not let it be verified); t-94ca: accepted | not-accepted, once per session, from Claude's own transcript (never its URL or ids)
	"session.remote_control": {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"state", 16}},
	// t-1d4a: the model a Cockpit session runs a stage on: line spawn (the launch model; stage plan|build|close) or same (the stage kept the previous
	// stage's model, so no implement.started was written). The Sprint progress card names Start, Plan and Build from it while no step.cost exists; it never moves a row.
	// t-9cc4: line seen = the full id Claude's main transcript names for a message of that stage.
	"session.model": {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"stage", 8}, {"model", 80}, {"line", 8}},
	// t-4c09: audit kinds. Ids, numbers and names of non-secret settings only: a sealed day cannot be edited, and a
	// reader treats the log as untrusted input. No PR or issue title, no imported result text, no token or URL.
	"plan.approved": {{"ticket", 64}, {"tier", 16}},
	// t-985c: the close began (the first sprint pre-gate-check of a sprint), and the person's manual QA was recorded (result pass|fail|waived;
	// by: the name the record carries, t-a238, the same one manual-qa.md holds; local log only)
	"close.started":           {{"ticket", 64}},
	"complete.started":        {{"ticket", 64}}, // t-9cc4: sprint complete passed its confirmation check; it ends at sprint.completed, gate.rejected or
	"complete.refused":        {{"ticket", 64}}, // this one (a refusal or an interrupt that wrote no gate.rejected)
	"manual_qa.recorded":      {{"ticket", 64}, {"result", 8}, {"by", 80}},
	"close.confirmed":         {{"ticket", 64}, {"tier", 16}, {"check", 8}}, // t-7a51: check = light | full (absent when the light check is off)
	"close.asked":             {{"ticket", 64}},                             // t-fdab: sprint ask-close, the close question was put to the person (the card's Confirm close row)
	"close.declined":          {{"ticket", 64}},                             // t-fdab: sprint ask-close --no, the person said no; it ends the ask
	"github.sent":             {{"ticket", 64}, {"issue", 12}},
	"github.previewed":        {{"ticket", 64}, {"part", 8}, {"ms", 8}, {"ok", 5}, {"hint", 5}}, // t-74e5: one per Send-panel preview run (part body|checks; hint = a cached visibility was passed); no repo name, URL or output
	"github.results_imported": {{"ticket", 64}, {"pr", 12}},
	"github.merged":           {{"ticket", 64}, {"pr", 12}, {"sha", 40}},
	"branch.merged":           {{"ticket", 64}, {"branch", 100}, {"sha", 40}}, // t-2906: tkt merge, a worktree branch merged into the main checkout's branch
	"github.synced":           {{"count", 8}},
	"setting.changed":         {{"name", 48}, {"old", 64}, {"new", 64}},
	"integrity.restored":      {{"item", 64}, {"count", 8}},
	"context.threshold":       {{"session", 64}, {"ticket", 64}, {"agent", 16}, {"pct", 4}},
	"log.pruned":              {{"from", 10}, {"to", 10}, {"files", 6}, {"last_seal", 64}},
	"log.deleted":             {{"from", 10}, {"to", 10}, {"files", 6}}, // t-1bd5: the user deleted the log from Admin > Logging
	// t-5ef8: the sprint progress card. "Build" has no kind: it is the time after plan.approved and before the first
	// wrapup.gate_started. gate names are the Wrapup Gates table rows (code-simplifier, doc-audit, ...).
	"plan.written": {{"ticket", 64}, {"tier", 16}},
	// t-3425: the session moved to the Build model (the Cockpit's switch at approval); tier is the stage ("build")
	// t-864c: sprint eval-compare: the binding and second evaluators' grades compared; model = the second report's Model line
	"eval.compared":     {{"ticket", 64}, {"model", 80}, {"disagreements", 6}},
	"implement.started": {{"ticket", 64}, {"session", 32}, {"agent", 32}, {"model", 80}, {"tier", 16}, {"source", 48}},
	// t-d2ab: every end of the Build switch (t-3e06: and the Close switch, stage close; line spawn: a session started on Close). line model|continue|spawn; outcome started|not_taken|not_at_rest|write_error; reason and
	// quiet_ms only with not_at_rest (status:<s>, menu, exited, reaping, not_quiet); attempts only with not_taken.
	// t-15e9: line switch with outcome pending (a stopping switch is about to type; model names it) or skipped (reason sprint_completed: nothing typed).
	"build.switch": {{"ticket", 64}, {"session", 32}, {"agent", 32}, {"line", 16}, {"outcome", 16}, {"reason", 32}, {"attempts", 2}, {"quiet_ms", 8}, {"stage", 8}, {"model", 80}}, // t-3e06: stage build|close; model on a started close
	// t-1a63: a stage (build|close) begun in a fresh Claude Code session. outcome asked (the CLI told the agent to stop; tokens = what the
	// session held), then the daemon's started, skipped (reason prompt, moved_on, background, no_turn_end or no_hook) or not_taken (reason clear, model or continue).
	"session.fresh": {{"ticket", 64}, {"session", 32}, {"agent", 32}, {"stage", 8}, {"outcome", 16}, {"reason", 32}, {"tokens", 12}},
	// t-b098: the session rules (walk/session.go). stop_ignored: a step refused after a fresh-session ask; model_mismatch: model is the stage's
	// pick, live what the session ran, reason same_turn | after_prompt.
	"session.stop_ignored":   {{"ticket", 64}, {"stage", 8}, {"command", 24}},
	"session.model_mismatch": {{"ticket", 64}, {"stage", 8}, {"model", 80}, {"live", 80}, {"reason", 16}},
	// t-15e9: the Cockpit put back the user's Claude Code default model after its stage `/model` saved it. outcome restored|restore_failed; reason only with
	// restore_failed: unreadable, not_regular, too_big, not_json_object, trailing_data, duplicate_key, not_saved, changed_elsewhere, write_failed.
	"model.default":        {{"ticket", 64}, {"session", 32}, {"agent", 32}, {"outcome", 16}, {"reason", 32}},
	"wrapup.gate_started":  {{"ticket", 64}, {"gate", 32}},
	"wrapup.gate_finished": {{"ticket", 64}, {"gate", 32}, {"result", 16}},
	// t-57ab: the board's restricted terminal. "ticket" is the scratch id; no typed text, word or path is ever logged.
	"terminal.su_prompted": {{"session", 64}, {"ticket", 64}},
	"terminal.su_granted":  {{"session", 64}, {"ticket", 64}, {"minutes", 4}},
	"terminal.su_denied":   {{"session", 64}, {"ticket", 64}, {"reason", 16}},
	"terminal.su_expired":  {{"session", 64}, {"ticket", 64}, {"how", 16}},
	// t-0aa7: a tkt command that changes things, run in the Terminal without su. "sub" is the subcommand name only.
	"terminal.tkt": {{"session", 64}, {"ticket", 64}, {"sub", 32}},
	// t-c990: a capped file (tools/caps.tsv) near or over its cap. "cap" is the row name, never the path; stage is plan, send or close.
	"budget.warned":   {{"ticket", 64}, {"cap", 48}, {"used", 12}, {"limit", 12}, {"unit", 8}, {"stage", 8}},
	"budget.exceeded": {{"ticket", 64}, {"cap", 48}, {"used", 12}, {"limit", 12}, {"unit", 8}, {"stage", 8}},
	// t-c542: this machine's facts (internal/machine), written by the board at start when they differ from the newest for this host.
	"machine.seen": {{"host", hostMax}, {"os", 16}, {"os_name", 64}, {"os_version", 32}, {"kernel", 64}, {"arch", 48}, {"cpus", 6}, {"ram_gb", 8}},
}

// hostMax caps the envelope host (t-c542): DNS allows 253 characters.
const hostMax = 253

// Sources are the programs that write events.
var sources = map[string]bool{"tkt": true, "sprint": true, "board": true, "gate-snapshot": true, "subagent-log": true, "daemon": true, "evidence": true}

const projectMax = 1024

// Kinds lists the v1 kinds, sorted (docs and tests).
func Kinds() []string {
	out := make([]string, 0, len(kinds))
	for k := range kinds {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

// FieldInfo is one data field of a kind and the longest value Emit writes for it.
type FieldInfo struct {
	Name string `json:"name"`
	Max  int    `json:"max"`
}

// Fields is a kind's data fields from the kinds table, the one source `canon api schema` prints (t-0b89); nil for an unknown kind.
func Fields(kind string) []FieldInfo {
	var out []FieldInfo
	for _, f := range kinds[kind] {
		out = append(out, FieldInfo{f.name, f.max})
	}
	return out
}

// Home is canon's per-user folder: $CANON_HOME, else ~/.canon.
func Home() string {
	if h := os.Getenv("CANON_HOME"); h != "" {
		return h
	}
	if h, err := os.UserHomeDir(); err == nil {
		return filepath.Join(h, ".canon")
	}
	return ""
}

// now is the event clock: CANON_EVENTS_CLOCK (RFC 3339, tests only) or the real time.
func now() time.Time {
	if c := os.Getenv("CANON_EVENTS_CLOCK"); c != "" {
		if t, err := time.Parse(time.RFC3339Nano, c); err == nil {
			return t.UTC()
		}
	}
	return time.Now().UTC()
}

// actors is who caused an event (t-15b5): a person at the board or CLI, an agent in a session, or canon itself (a timer, a
// retention job). It is optional: absent from every line written before it existed and from an emitter that does not know it.
var actors = map[string]bool{"user": true, "agent": true, "system": true}

type line struct {
	Schema  int               `json:"schema"`
	ID      string            `json:"id"`
	TS      string            `json:"ts"`
	Kind    string            `json:"kind"`
	Source  string            `json:"source"`
	Actor   string            `json:"actor,omitempty"`
	Host    string            `json:"host,omitempty"` // t-c542: the machine that wrote the line (raw hostname)
	Project string            `json:"project"`
	Data    map[string]string `json:"data"`
}

// Line builds one event line (no newline), refusing an unknown kind, source or field. Values are cut to their limit.
func Line(kind, source, project string, data map[string]string, at time.Time) ([]byte, error) {
	return LineActor(kind, source, "", project, data, at)
}

// LineActor is Line with the optional actor (t-15b5): "" leaves it out, anything but user, agent or system is refused.
func LineActor(kind, source, actor, project string, data map[string]string, at time.Time) ([]byte, error) {
	if actor != "" && !actors[actor] {
		return nil, fmt.Errorf("unknown event actor %q", actor)
	}
	fields, ok := kinds[kind]
	if !ok {
		return nil, fmt.Errorf("unknown event kind %q", kind)
	}
	if !sources[source] {
		return nil, fmt.Errorf("unknown event source %q", source)
	}
	allowed := map[string]int{}
	for _, f := range fields {
		allowed[f.name] = f.max
	}
	out := map[string]string{}
	for k, v := range data {
		max, ok := allowed[k]
		if !ok {
			return nil, fmt.Errorf("event %s has no field %q", kind, k)
		}
		out[k] = cut(v, max)
	}
	var id [8]byte
	if _, err := rand.Read(id[:]); err != nil {
		return nil, err
	}
	b, err := json.Marshal(line{Schema, hex.EncodeToString(id[:]), at.Format("2006-01-02T15:04:05.000Z"), kind, source, actor, cut(machine.Host(), hostMax), cut(project, projectMax), out})
	if err != nil {
		return nil, err
	}
	return b, nil
}

// Fit is data as Emit would store it for kind: every known field cut to its limit (t-c542: machine.seen compares against
// this, so a fact longer than its field does not look changed on every start). Unknown fields are dropped.
func Fit(kind string, data map[string]string) map[string]string {
	out := map[string]string{}
	for _, f := range kinds[kind] {
		if v, ok := data[f.name]; ok {
			out[f.name] = cut(v, f.max)
		}
	}
	return out
}

// cut keeps at most max runes of valid UTF-8 (invalid bytes become U+FFFD, as json.Marshal would make them).
func cut(s string, max int) string {
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "�")
	}
	if utf8.RuneCountInString(s) <= max {
		return s
	}
	r := []rune(s)
	return string(r[:max])
}

// SprintMoved is whether an event shows the sprint past a fresh-session ask (t-b098): a gate, a wrapup row or the close question.
// A skipped or removed wrapup row is no work (confirm-close writes the light check's in one go), and gate.cost only records what a gate
// already spent (`token-spend --record` can write it late), so neither moves anything. The daemon's clear and the ignored-stop refusal
// both read this.
func SprintMoved(kind string, data map[string]string) bool {
	if kind == "gate.cost" {
		return false
	}
	if kind == "wrapup.gate_finished" && (data["result"] == "skipped" || data["result"] == "removed") {
		return false
	}
	return kind == "close.asked" || strings.HasPrefix(kind, "wrapup.") || strings.HasPrefix(kind, "gate.")
}

// Emit appends one event to home/events/<UTC day>.jsonl. The caller ignores the error (observer-only); Emit itself
// notes it in emit-errors.log.
func Emit(home, kind, source, project string, data map[string]string) error {
	return EmitActor(home, kind, source, "", project, data)
}

// EmitActor is Emit with the optional actor (t-15b5).
func EmitActor(home, kind, source, actor, project string, data map[string]string) error {
	err := emit(home, kind, source, actor, project, data)
	if err != nil {
		NoteFailure(home, err)
	}
	return err
}

func emit(home, kind, source, actor, project string, data map[string]string) error {
	if home == "" {
		return errors.New("no CANON_HOME and no home folder")
	}
	at := now()
	b, err := LineActor(kind, source, actor, project, data, at)
	if err != nil {
		return err
	}
	dir := filepath.Join(home, "events")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	path := filepath.Join(dir, at.Format("2006-01-02")+".jsonl")
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_APPEND, 0)
	newDay := false
	if errors.Is(err, os.ErrNotExist) {
		f, err = os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE|os.O_EXCL, 0o600)
		newDay = err == nil
		if errors.Is(err, os.ErrExist) { // another writer made today's file first
			f, err = os.OpenFile(path, os.O_WRONLY|os.O_APPEND, 0)
		}
	}
	if err != nil {
		return err
	}
	_, werr := f.Write(append(b, '\n')) // one write: whole under concurrent appends
	cerr := f.Close()
	if newDay { // t-3137: seal closed days, gzip old ones, remove those past the retention setting
		if merr := Maintain(home, at, source); merr != nil && !errors.Is(merr, ErrBusy) {
			NoteFailure(home, merr)
		}
	}
	if werr != nil {
		return werr
	}
	return cerr
}

const errorsLogMax = 1 << 20

// NoteFailure appends one line to events/emit-errors.log, best effort; it stops growing at 1 MB.
func NoteFailure(home string, err error) {
	if home == "" {
		return
	}
	path := filepath.Join(home, "events", "emit-errors.log")
	if st, serr := os.Stat(path); serr == nil && st.Size() > errorsLogMax {
		return
	}
	f, ferr := os.OpenFile(path, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
	if ferr != nil {
		return
	}
	fmt.Fprintf(f, "%s %s\n", time.Now().UTC().Format(time.RFC3339), strings.ReplaceAll(err.Error(), "\n", " "))
	f.Close()
}

// Event is one line read back from the stream.
type Event struct {
	ID      string
	TS      time.Time
	Kind    string
	Source  string
	Project string
	Data    map[string]string
	Actor   string // t-15b5: "" when the line has none (every line written before it, or an emitter that does not know it)
	Host    string // t-c542: "" on a line written before it
}

// lineMax caps a line Latest will parse: a writer cuts every value, so a longer line was not written by Emit.
const lineMax = 64 << 10

// Latest is the newest event of kind for project (t-9641: Factory's "Last synced"), searching day files newest first
// within the retention setting (log.retention_days, 30 by default), or false. A day older than 7 days may be gzipped; it is read
// the same. Anyone who can append to the folder can write a line, so each one is checked against
// the v1 schema and skipped when it fails; only regular files named like a day file are read (no symlinks).
// valid, when not nil, is one more per-kind check on a line that passed the schema (t-f053): a line it rejects is skipped like
// any other invalid line, so it cannot hide an older valid one. A minimal reader until t-0b89's read API.
func Latest(home, kind, project string, valid func(Event) bool) (Event, bool) {
	for _, path := range DayFiles(home) {
		if ev, ok := latestIn(path, kind, project, valid); ok {
			return ev, true
		}
	}
	return Event{}, false
}

// Days lists the day files a reader may read, newest first, within the retention setting: regular files named for a calendar
// day only (no symlinks). A day with both a plain file and a .gz twin (a crashed gzip) lists the .gz first, which holds the
// same lines. A missing folder or no home is nil with no error; a folder that cannot be listed is an error.
func Days(home string) ([]string, error) {
	if home == "" {
		return nil, nil
	}
	dir := filepath.Join(home, "events")
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var days []string
	for _, e := range entries {
		if _, ok := calendarDay(e.Name()); ok && e.Type().IsRegular() {
			days = append(days, e.Name())
		}
	}
	sort.Slice(days, func(i, j int) bool { return days[i] > days[j] })
	if keep := settings.RetentionDays(home) + 1; len(days) > keep {
		days = days[:keep]
	}
	for i, name := range days {
		days[i] = filepath.Join(dir, name)
	}
	return days, nil
}

// DayFiles is Days for a reader to which a folder it cannot list is an empty log.
func DayFiles(home string) []string {
	days, _ := Days(home)
	return days
}

// EachIn calls fn for every valid v1 line of one day file, in append order (t-c542: the ticket's Machines node). Lines that
// fail the schema, or are longer than any Emit writes, are skipped as Latest skips them.
// t-f172: a .gz day over dayMaxBytes uncompressed is cut at the cap by openDay's reader; EachIn reports it (as hashDay and copyDay
// do) instead of a silent short read. The count is raw bytes, so lines cut mid-way or failing the schema count too.
func EachIn(path string, fn func(Event)) error {
	f, err := openDay(path)
	if err != nil {
		return err
	}
	defer f.Close()
	_, pos, err := scanReader(f, 0, func(ev Event, _ int64, _ bool) bool { fn(ev); return true })
	if err == nil && pos > dayMaxBytes {
		err = errTooBig
	}
	return err
}

// scanDay is the one line reader of a day file (t-8d45): it reads from byte offset from of the uncompressed stream and calls fn for every
// valid line with the offset just after it and whether the line ended in a newline (a writer may be mid-append: a caller that must not
// skip it ignores an unterminated line). fn returning false stops the scan. It returns the offset after the last newline-terminated line
// it read, which also moves past lines that failed the schema or were too long. A .gz day read past dayMaxBytes, and a done ctx, are errors.
func scanDay(ctx context.Context, path string, from int64, fn func(ev Event, end int64, terminated bool) bool) (end int64, err error) {
	f, err := openDayAt(path, from)
	if err != nil {
		return from, err
	}
	defer f.Close()
	end, pos, err := scanReader(ctxReader{ctx, f}, from, fn)
	if err == nil && pos > dayMaxBytes { // openDay's reader stops one byte past the cap: a cut day is an error, not its end
		err = errTooBig
	}
	return end, err
}

// ctxReader ends a read once ctx is done, so a scan stops inside a day, at most one buffered read later.
type ctxReader struct {
	ctx context.Context
	r   io.Reader
}

func (c ctxReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.r.Read(p)
}

// scanReader is scanDay's loop over an open day stream positioned at from; pos is the raw byte offset it stopped at.
func scanReader(f io.Reader, from int64, fn func(ev Event, end int64, terminated bool) bool) (end, pos int64, err error) {
	r := bufio.NewReaderSize(f, 4096)
	var buf []byte
	long := false
	pos = from
	end = from
	for {
		chunk, err := r.ReadSlice('\n')
		pos += int64(len(chunk))
		if !long && len(buf)+len(chunk) <= lineMax {
			buf = append(buf, chunk...)
		} else {
			long, buf = true, buf[:0]
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		terminated := len(chunk) > 0 && chunk[len(chunk)-1] == '\n'
		if terminated {
			end = pos
		}
		if !long {
			if ev, good := parseAny(buf); good && !fn(ev, pos, terminated) {
				return end, pos, nil
			}
		}
		buf, long = buf[:0], false
		if err == io.EOF {
			return end, pos, nil
		}
		if err != nil {
			return end, pos, err
		}
	}
}

// latestIn is the last valid matching line of one day file (append order). An over-long line is skipped whole.
func latestIn(path, kind, project string, valid func(Event) bool) (Event, bool) {
	var found Event
	ok := false
	EachIn(path, func(ev Event) { // t-6278: an over-cap .gz day is read up to the bound; EachIn's too-large error is ignored here
		if ev.Kind == kind && ev.Project == project && (valid == nil || valid(ev)) {
			found, ok = ev, true
		}
	})
	return found, ok
}

// parseAny checks one line against the v1 schema: known kind and source, only that kind's fields within their limits,
// a parseable ts, and a host no longer than any writer cuts.
func parseAny(b []byte) (Event, bool) {
	var l struct {
		Schema  json.RawMessage   `json:"schema"`
		ID      string            `json:"id"`
		TS      string            `json:"ts"`
		Kind    string            `json:"kind"`
		Source  string            `json:"source"`
		Actor   string            `json:"actor"`
		Host    string            `json:"host"`
		Project string            `json:"project"`
		Data    map[string]string `json:"data"`
	}
	if json.Unmarshal(b, &l) != nil || (l.Actor != "" && !actors[l.Actor]) || string(l.Schema) != "1" || !sources[l.Source] || utf8.RuneCountInString(l.Host) > hostMax {
		return Event{}, false
	}
	fields, known := kinds[l.Kind]
	if !known || len(l.ID) != 16 {
		return Event{}, false
	}
	for k, v := range l.Data {
		allowed := false
		for _, f := range fields {
			if f.name == k && utf8.RuneCountInString(v) <= f.max {
				allowed = true
			}
		}
		if !allowed {
			return Event{}, false
		}
	}
	ts, err := time.Parse(time.RFC3339Nano, l.TS)
	if err != nil {
		return Event{}, false
	}
	return Event{l.ID, ts.UTC(), l.Kind, l.Source, l.Project, l.Data, l.Actor, l.Host}, true
}
