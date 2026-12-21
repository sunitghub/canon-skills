package daemon

import (
	"time"

	"canon/internal/common"
	"canon/internal/events"
)

// stageOfKind maps the ticket's own stage events to the stage that begins there (sprint.completed: no stage).
var stageOfKind = map[string]string{"sprint.started": "plan", "plan.approved": "build", "close.started": "close", "sprint.completed": ""}

// ticketStageAt (t-9cc4) is the stage the ticket was in at a moment, and when that stage began, from its own events in the activity log:
// the session's stage lags them (a stage that types no switch moves it only at the next rest). "" before a sprint starts or after it
// completes. Day files are read newest first; the first that holds such an event at or before the moment decides.
func (s *server) ticketStageAt(root, ticket string, at time.Time) (stage string, since time.Time) {
	folders := s.sprintFolders(root, ticket)
	for _, path := range events.DayFiles(events.Home()) {
		found := false
		_ = events.EachIn(path, func(ev events.Event) {
			st, ok := stageOfKind[ev.Kind]
			if !ok || ev.Data["ticket"] != ticket || ev.TS.After(at) || !inFolders(folders, ev.Project) {
				return
			}
			stage, since, found = st, ev.TS, true
		})
		if found {
			return stage, since
		}
	}
	return "", time.Time{}
}

func inFolders(folders []string, project string) bool {
	for _, f := range folders {
		if common.SamePath(project, f) {
			return true
		}
	}
	return false
}

// seenModelEvery bounds how often one session's activity log read runs: /sessions is polled every 5 s while a transcript grows.
var seenModelEvery = 15 * time.Second

// seenModelEvent (t-9cc4) records the full model id Claude's main transcript names, under the stage the ticket was in when the message was
// sent: session.model line=seen, once per stage run and model. The Sprint progress card names Start, Plan, Build and the last row from it.
func (s *server) seenModelEvent(sid string, m *sessionMeter) {
	if m == nil || m.mainModel == "" {
		return
	}
	s.mu.Lock()
	se := s.sessions[sid]
	s.mu.Unlock()
	if se == nil || se.ticket == "" {
		return
	}
	now := time.Now()
	se.mu.Lock()
	skip := m.mainAt.Before(se.started) || m.mainAt.Equal(se.seenAt) || now.Sub(se.seenCheck) < seenModelEvery
	if !skip {
		se.seenCheck, se.seenAt = now, m.mainAt
	}
	se.mu.Unlock()
	if skip {
		return
	}
	stage, since := s.ticketStageAt(se.projectRoot, se.ticket, m.mainAt)
	if stage == "" {
		return
	}
	key := since.String() + "|" + stage + "|" + m.mainModel
	se.mu.Lock()
	said := se.seenSaid[key]
	if !said {
		if se.seenSaid == nil {
			se.seenSaid = map[string]bool{}
		}
		se.seenSaid[key] = true
	}
	se.mu.Unlock()
	if !said {
		se.emit("session.model", map[string]string{"stage": stage, "model": m.mainModel, "line": "seen"})
	}
}
