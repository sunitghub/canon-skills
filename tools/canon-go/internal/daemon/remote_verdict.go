package daemon

import "time"

// remoteGrace is how long after the transcript first appears Claude may take to write its bridge_status line (Mac sessions wrote
// it 5-7 s in); a trust prompt delays the transcript, so it delays this clock too.
const remoteGrace = 30 * time.Second

// remoteVerdict (t-94ca) says whether Claude Code accepted --remote-control, from its own transcript. "" = the flag was not passed;
// "requested" = no verdict yet (no transcript, or inside the grace); "accepted" = a bridge_status line stamped at or after the
// session's start (an earlier one is a resumed conversation's old run); "not-accepted" = the transcript has been seen for more than
// the grace with no such line (org policy, plan, version or sign-in).
func remoteVerdict(flagged bool, spawnAt time.Time, m *sessionMeter, firstSeen, now time.Time) string {
	switch {
	case !flagged:
		return ""
	case m == nil:
		return "requested"
	case !m.bridgeAt.IsZero() && !m.bridgeAt.Before(spawnAt):
		return "accepted"
	case now.Sub(firstSeen) > remoteGrace:
		return "not-accepted"
	}
	return "requested"
}
