package board

import (
	"time"

	"canon/internal/events"
)

// weekDays is the desktop status bar's window (t-ac13): "This week".
const weekDays = 7

// weekSummary counts, over the activity log of every project in the last `days` days: closed = distinct tickets with a
// sprint.completed; evaluated = tickets with an evaluator verdict; first_pass = those whose first verdict was pass. The verdict
// rule is gateInsights's (pass, fail, partial or not-run count; the first one decides), keyed by project and ticket. inScope, when
// not nil, keeps one project's events (v1Scope: its root, its worktrees); nil counts every project.
func weekSummary(home string, days int, now time.Time, inScope func(project string) bool) (map[string]any, error) {
	cutoff := now.UTC().Add(-time.Duration(days) * 24 * time.Hour)
	closed := map[[2]string]bool{}
	first := map[[2]string]string{}
	files, err := events.Days(home)
	if err != nil {
		return nil, err
	}
	// Open only the window's days, not the whole retention; a day early, as a file's day and its events' UTC stamps can differ.
	oldest := cutoff.Add(-24 * time.Hour).Format("2006-01-02")
	for i := len(files) - 1; i >= 0; i-- { // oldest day first, so a ticket's first verdict is the first one read
		if dayOf(files[i]) < oldest {
			continue
		}
		_ = events.EachIn(files[i], func(e events.Event) {
			if e.TS.Before(cutoff) || e.TS.After(now.UTC().Add(time.Minute)) || (inScope != nil && !inScope(e.Project)) {
				return
			}
			k := [2]string{gcClean(e.Project, 120), gcClean(e.Data["ticket"], 64)}
			if k[1] == "" {
				return
			}
			switch e.Kind {
			case "sprint.completed":
				closed[k] = true
			case "gate.finished":
				if e.Data["role"] != "evaluator" {
					return
				}
				switch v := e.Data["verdict"]; v {
				case "pass", "fail", "partial", "not-run":
					if _, seen := first[k]; !seen {
						first[k] = v
					}
				}
			}
		})
	}
	pass := 0
	for _, v := range first {
		if v == "pass" {
			pass++
		}
	}
	return map[string]any{"days": days, "closed": len(closed), "evaluated": len(first), "first_pass": pass}, nil
}
