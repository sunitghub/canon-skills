package board

// Protects the door's base (t-7a51: sprint door, sprint confirm-close and sprint complete ask `canon-go ticket-base`): the oldest
// sprint.started base after the ticket's newest sprint.completed, so a second start never moves it; other tickets and projects never count.

import (
	"strings"
	"testing"

	"canon/internal/events"
)

func TestTicketBase(t *testing.T) {
	root := resolvedOrAbs(t.TempDir())
	home := t.TempDir()
	a, b, c := strings.Repeat("a", 40), strings.Repeat("b", 40), strings.Repeat("c", 40)
	emit := func(kind, project string, d map[string]string) {
		if err := events.Emit(home, kind, "sprint", project, d); err != nil {
			t.Fatal(err)
		}
	}
	if got := ticketBase(home, root, "t-aaaa"); got != "" {
		t.Fatalf("no start: %q, want nothing", got)
	}
	emit("sprint.started", "/elsewhere", map[string]string{"ticket": "t-aaaa", "base": c})   // another project's start, first
	emit("sprint.started", root, map[string]string{"ticket": "t-aaaa", "base": "not-a-sha"}) // never a base
	emit("sprint.started", root, map[string]string{"ticket": "t-aaaa", "base": a})
	emit("sprint.started", root, map[string]string{"ticket": "t-aaaa", "base": b}) // a second start never moves the base
	emit("sprint.started", root, map[string]string{"ticket": "t-bbbb", "base": c}) // another ticket
	emit("sprint.started", "/elsewhere", map[string]string{"ticket": "t-aaaa", "base": c})
	if got := ticketBase(home, root, "t-aaaa"); got != a {
		t.Fatalf("base = %q, want the oldest start's %q", got, a)
	}
	emit("sprint.completed", root, map[string]string{"ticket": "t-aaaa"})
	if got := ticketBase(home, root, "t-aaaa"); got != "" {
		t.Fatalf("after a close with no new start: %q, want nothing", got)
	}
	emit("sprint.started", root, map[string]string{"ticket": "t-aaaa"}) // an older install's start: no base
	emit("sprint.started", root, map[string]string{"ticket": "t-aaaa", "base": c})
	if got := ticketBase(home, root, "t-aaaa"); got != c {
		t.Fatalf("a reopened ticket: %q, want the first base after its close %q", got, c)
	}
}

// Protects the project's light check through a Pipeline tab save (t-7a51): every op rewrites the file and keeps the line.
func TestPipelineRenderKeepsLightCheck(t *testing.T) {
	def := []string{"code-simplifier", "code-reviewer"}
	got := pipelineRender("balanced", []string{"doc-audit"}, nil, def, def, pipelineLightOf("extends: canon-default\n# note\nlight-check: on\n"))
	if !strings.HasPrefix(got, "extends: balanced\n") || !strings.Contains(got, pipelineLightNote+"\nlight-check: on\n") || !strings.Contains(got, "off: [doc-audit]\n") {
		t.Errorf("a save dropped or changed the light check:\n%s", got)
	}
	if got := pipelineRender("balanced", nil, nil, def, def, pipelineLightOf("extends: canon-default\nlight-check: off\n")); !strings.Contains(got, "light-check: off\n") {
		t.Errorf("off is kept too:\n%s", got)
	}
	if got := pipelineRender("balanced", nil, nil, def, def, pipelineLightOf("extends: canon-default\n")); strings.Contains(got, "light-check") {
		t.Errorf("no line in the file, none written:\n%s", got)
	}
}
