// session.go (t-b098): the two rules about the agent's own session, checked when its next sprint command starts, beside the pipeline
// nodes' `produces` rules. stop-ignored refuses a step while a fresh-session ask is unanswered in the turn that was told to stop;
// stage-model warns when Build or Close runs on another model than the stage's pick. Both read the activity log first and open the
// Claude Code transcript only when they need it. A read that cannot tell never refuses and never warns.
package walk

import (
	"fmt"
	"io"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"canon/internal/common"
	"canon/internal/events"
	"canon/internal/transcript"
)

// SessionRule is one row of `sprint rules`.
type SessionRule struct{ ID, When, Does string }

// SessionRules are the session rules, the one owner of their wording.
var SessionRules = []SessionRule{
	{"stop-ignored", "a sprint step command, after canon asked for a fresh session", "refuses the step until the agent ends its turn or a new prompt arrives"},
	{"stage-model", "the first sprint command after Build or Close begins", "warns when the session is not on the stage's model; blocks nothing"},
}

// Session is what the rules read about one Cockpit sprint.
type Session struct {
	Home       string   // canon's home, for the activity log
	Projects   []string // the folders the sprint's events are written from
	Ticket     string
	Transcript string // Claude Code's transcript of this conversation, "" when unreadable
	Plan       string // plan.md's text
	Quick      bool
	Models     map[string]any // the model registry
}

// Refusal is stop-ignored's answer: the step must not run.
type Refusal struct{ Stage string }

// Mismatch is a stage-model finding: Reason is same_turn (nothing new arrived since the stage began) or after_prompt.
type Mismatch struct{ Stage, Want, Live, Reason string }

type sessionLog struct {
	asks     map[string]time.Time // stage -> the unanswered ask of the ticket's newest sprint
	stage    string               // build or close once that stage began, "" otherwise
	since    time.Time            // when it began
	warned   map[string]bool      // stage+"|"+reason already written
	lastFire map[string]time.Time // rule id -> its newest event
}

// readLog folds the ticket's events since its newest sprint.started, oldest first.
func readLog(s Session) sessionLog {
	in := func(p string) bool {
		for _, f := range s.Projects {
			if common.SamePath(p, f) {
				return true
			}
		}
		return false
	}
	var days [][]events.Event
	for _, path := range events.DayFiles(s.Home) {
		var day []events.Event
		started := false
		_ = events.EachIn(path, func(ev events.Event) {
			if ev.Data["ticket"] == s.Ticket && in(ev.Project) {
				day = append(day, ev)
				started = started || ev.Kind == "sprint.started"
			}
		})
		days = append(days, day)
		if started {
			break
		}
	}
	l := sessionLog{asks: map[string]time.Time{}, warned: map[string]bool{}, lastFire: map[string]time.Time{}}
	for i := len(days) - 1; i >= 0; i-- {
		for _, ev := range days[i] {
			l.add(ev)
		}
	}
	return l
}

func (l *sessionLog) add(ev events.Event) {
	switch k := ev.Kind; {
	case k == "sprint.started":
		l.asks, l.stage, l.since, l.warned = map[string]time.Time{}, "", time.Time{}, map[string]bool{}
	case k == "sprint.completed":
		l.asks, l.stage = map[string]time.Time{}, ""
	case k == "session.fresh":
		if ev.Data["outcome"] == "asked" {
			l.asks[ev.Data["stage"]] = ev.TS
		} else {
			delete(l.asks, ev.Data["stage"])
		}
	case events.SprintMoved(k, ev.Data):
		l.asks = map[string]time.Time{}
	case k == "plan.approved" && l.stage == "": // a repeated approval does not start Build again
		l.stage, l.since = "build", ev.TS
	case k == "close.started" && l.stage != "close":
		l.stage, l.since = "close", ev.TS
	case k == "session.stop_ignored":
		l.lastFire["stop-ignored"] = ev.TS
	case k == "session.model_mismatch":
		l.lastFire["stage-model"] = ev.TS
		l.warned[ev.Data["stage"]+"|"+ev.Data["reason"]] = true
	}
}

type turns struct {
	read       bool      // the transcript held at least one main-agent assistant line
	lastPrompt time.Time // the newest typed prompt (a task notice is none)
	lastModel  string
	afterModel string // the first model to answer the first prompt after since
	prompted   bool   // a prompt arrived after since
}

func readTurns(path string, since time.Time) (t turns) {
	if path == "" {
		return t
	}
	var first time.Time
	transcript.EachLine(path, func(line []byte) {
		if u, ok := transcript.ParseUser(line); ok {
			at, err := time.Parse(time.RFC3339, u.TS)
			if !u.Prompt || u.Notice || err != nil {
				return
			}
			if at.After(t.lastPrompt) {
				t.lastPrompt = at
			}
			if !since.IsZero() && at.After(since) && !t.prompted {
				t.prompted, first = true, at
			}
			return
		}
		if ts, ok := transcript.QueuedPrompt(line); ok { // typed mid-turn: it lifts a refusal, but the session has had no turn end to switch at
			if at, err := time.Parse(time.RFC3339, ts); err == nil && at.After(t.lastPrompt) {
				t.lastPrompt = at
			}
			return
		}
		a, ok := transcript.ParseAssistant(line)
		if !ok || transcript.ClaudeID(a.Model) == "" || isSidechain(line) {
			return
		}
		t.read, t.lastModel = true, a.Model
		if at, err := time.Parse(time.RFC3339, a.TS); err == nil && t.prompted && t.afterModel == "" && at.After(first) {
			t.afterModel = a.Model
		}
	})
	return t
}

var sidechainRe = regexp.MustCompile(`"isSidechain":\s*true`)

func isSidechain(line []byte) bool { return sidechainRe.Match(line) }

// openAsk is the stage of an unanswered ask with no typed prompt after it.
func openAsk(l sessionLog, t turns) string {
	for _, stage := range []string{"close", "build"} {
		if at, ok := l.asks[stage]; ok && t.read && !t.lastPrompt.After(at) {
			return stage
		}
	}
	return ""
}

// stageModel is the current stage's mismatch, or why it cannot be judged.
func stageModel(s Session, l sessionLog, t turns) (m Mismatch, why string) {
	want := common.StageModel(s.Models, s.Plan, l.stage, common.RegistryAgent, nil)
	m = Mismatch{Stage: l.stage, Want: want, Reason: "same_turn", Live: t.lastModel}
	if t.prompted {
		m.Reason, m.Live = "after_prompt", t.afterModel
	}
	switch {
	case !t.read:
		return Mismatch{}, "no readable transcript"
	case want == "":
		return Mismatch{}, "model unknown"
	case m.Live == "":
		return Mismatch{}, "no reply since the stage began"
	case common.SameModel(s.Models, want, m.Live):
		return Mismatch{}, ""
	}
	return m, ""
}

// CheckSession runs both rules for one sprint command and records what fired. A refusable command in an ignored ask's turn is refused
// and judged no further; `warn` is stage-model's finding, at most once per stage and reason.
func CheckSession(s Session, command string, refusable bool) (refused *Refusal, warn *Mismatch) {
	l := readLog(s)
	ask := refusable && len(l.asks) > 0
	judge := l.stage != "" && !l.warned[l.stage+"|after_prompt"]
	if !ask && !judge {
		return nil, nil
	}
	t := readTurns(s.Transcript, l.since)
	if ask {
		if stage := openAsk(l, t); stage != "" {
			s.emit("session.stop_ignored", map[string]string{"stage": stage, "command": command})
			return &Refusal{stage}, nil
		}
	}
	if !judge {
		return nil, nil
	}
	m, _ := stageModel(s, l, t)
	if m.Stage == "" || l.warned[m.Stage+"|"+m.Reason] || m.Reason == "same_turn" && s.Quick {
		return nil, nil
	}
	s.emit("session.model_mismatch", map[string]string{"stage": m.Stage, "model": m.Want, "live": m.Live, "reason": m.Reason})
	return nil, &m
}

func (s Session) emit(kind string, data map[string]string) {
	data["ticket"] = s.Ticket
	if len(s.Projects) > 0 {
		_ = events.Emit(s.Home, kind, "sprint", s.Projects[0], data)
	}
}

// RefusalText and WarningText are what the agent reads on stderr.
func RefusalText(r Refusal) string {
	return fmt.Sprintf("[sprint] Refused: end your turn now. canon asked for a fresh session for the %s, and the Cockpit can only clear this one once your turn ends.\n  Run nothing more: record any unwritten deviation in plan.md ## Decisions and stop. A new prompt lifts this refusal.", r.Stage)
}

func WarningText(m Mismatch) string {
	stage := strings.ToUpper(m.Stage[:1]) + m.Stage[1:]
	if m.Reason == "same_turn" {
		return fmt.Sprintf("[sprint] %s model is %s and this session runs %s: end your turn now, so it can switch (or type /model %s).", stage, m.Want, m.Live, m.Want)
	}
	return fmt.Sprintf("[sprint] %s is running on %s, not %s: ask the person to type /model %s.", stage, m.Live, m.Want, m.Want)
}

// ListSession prints the rules, and with a session each one's state and last firing. notHere says why the state cannot be read here.
// It writes nothing.
func ListSession(w io.Writer, s *Session, notHere string) {
	var l sessionLog
	var t turns
	if s != nil {
		l = readLog(*s)
		t = readTurns(s.Transcript, l.since)
		fmt.Fprintf(w, "Session rules for %s:\n", s.Ticket)
	} else {
		fmt.Fprintln(w, "Session rules:")
	}
	for _, r := range SessionRules {
		fmt.Fprintf(w, "  %-13s checked: %s\n  %-13s %s\n", r.ID, r.When, "", r.Does)
		if s == nil {
			continue
		}
		state := "ok"
		switch {
		case notHere != "":
			state = "not checked: " + notHere
		case r.ID == "stop-ignored":
			if openAsk(l, t) != "" {
				state = "firing"
			} else if len(l.asks) > 0 && !t.read {
				state = "not checked: no readable transcript"
			}
		case l.stage != "":
			if m, why := stageModel(*s, l, t); why != "" {
				state = "not checked: " + why
			} else if m.Stage != "" {
				state = "firing"
			}
		}
		last := "never"
		if at, ok := l.lastFire[r.ID]; ok {
			last = at.Local().Format("2006-01-02 15:04")
		}
		fmt.Fprintf(w, "  %-13s state: %s · last fired: %s\n", "", state, last)
	}
	fmt.Fprintln(w, "Node rules:")
	for _, r := range NodeRules {
		fmt.Fprintf(w, "  %-18s step: %s\n  %-18s checked: %s\n  %-18s %s\n", r.ID, strings.Join(r.Nodes, ", "), "", r.When, "", r.Does)
	}
}

var sessionIDRe = regexp.MustCompile(`^[0-9a-zA-Z-]{1,64}$`)

// TranscriptPath is this conversation's transcript under a Claude config folder, "" when there is none. A session id of any other shape
// names no file.
func TranscriptPath(configDir, sessionID string) string {
	if configDir == "" || !sessionIDRe.MatchString(sessionID) {
		return ""
	}
	m, _ := filepath.Glob(filepath.Join(configDir, "projects", "*", sessionID+".jsonl"))
	if len(m) == 0 {
		return ""
	}
	return m[0]
}
