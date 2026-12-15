package board

import (
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// t-17be: the Cheap path option writes `quick: true` like full_check (route, create payload, modal overlay) and a foreign Origin is refused
// before anything is written. Protects the board's POST /api/ticket/<id>/quick and POST /api/tickets (New task's Cheap path), which the
// daemon reads to launch the session on the Build model.
func TestQuickRouteWritesAndRefusesForeignOrigin(t *testing.T) {
	setupTestProject(t)
	tk := createTicket("cheap", "task", "open", 2, "", false, "full", false, false, "", nil, "")
	id := tk["id"].(string)
	path := filepath.Join(ticketsDir, id, "ticket.md")
	read := func() string { raw, _ := os.ReadFile(path); return string(raw) }
	route := "/api/ticket/" + id + "/quick"

	if w := postAgentRoute(route, "http://127.0.0.1:8423", `{"quick":true}`); w.Code != http.StatusOK || strings.Count(read(), "\nquick: true\n") != 1 {
		t.Fatalf("quick ON = %d:\n%s", w.Code, read())
	}
	if w := postAgentRoute(route, "http://127.0.0.1:8423", `{"quick":false}`); w.Code != http.StatusOK || strings.Contains(read(), "quick:") {
		t.Fatalf("quick OFF = %d:\n%s", w.Code, read())
	}
	before := read()
	if w := postAgentRoute(route, "http://evil.example", `{"quick":true}`); w.Code != http.StatusForbidden || read() != before {
		t.Fatalf("foreign Origin = %d, ticket changed:\n%s", w.Code, read())
	}
	if !slices.Contains(ticketOverlayFields, "quick") {
		t.Fatalf("a bound worktree ticket's quick must come from the worktree: %v", ticketOverlayFields)
	}

	if w := postAgentRoute("/api/tickets", "http://127.0.0.1:8423", `{"title":"New cheap","type":"task","quick":true}`); w.Code != http.StatusOK {
		t.Fatalf("create with quick = %d: %s", w.Code, w.Body.String())
	}
	found := false
	entries, _ := os.ReadDir(ticketsDir)
	for _, e := range entries {
		raw, _ := os.ReadFile(filepath.Join(ticketsDir, e.Name(), "ticket.md"))
		if strings.Contains(string(raw), "New cheap") && strings.Contains(string(raw), "\nquick: true\n") {
			found = true
		}
	}
	if !found {
		t.Fatal("POST /api/tickets with quick: true wrote no quick: true line")
	}
}

// t-84b1: a ticket the board creates in an Economy project is marked quick, exactly when `sprint start --quick` would take it (the light
// check on, the spec check not on every sprint); any other tier, a refused file and a project with no file make no mark. Protects POST
// /api/tickets, which the daemon reads (cheapLaunch) to start the session on the Build model.
func TestCheapPathMarkFollowsTheProjectTier(t *testing.T) {
	id, root := pipelineEnv(t)
	for _, c := range []struct {
		name, file string
		want       bool
	}{
		{"no file is the legacy Balanced tier", "", false},
		{"canon-default", "extends: canon-default\n", false},
		{"balanced", "extends: balanced\n", false},
		{"economy", "extends: economy\n", true},
		{"economy with a switch of the user's", "extends: economy\noff: [mutation-test]\n", true},
		{"economy with the light check off", "extends: economy\nlight-check: off\n", false},
		{"economy with the spec check on every sprint", "extends: economy\non: [spec-check]\n", false},
		{"max", "extends: max\n", false},
		{"checker-not-builder", "extends: checker-not-builder\n", false},
		{"a file the reader refuses", "extends: economy\nthis is not a pipeline\n", false},
	} {
		os.RemoveAll(filepath.Join(root, "canon-config"))
		if c.file != "" {
			pipelineWriteFile(t, root, c.file)
		}
		if got := cheapPathByTier(root); got != c.want {
			t.Errorf("%s: cheapPathByTier = %v, want %v", c.name, got, c.want)
		}
	}
	// through the route: the new ticket.md carries the mark (Economy) or not (Balanced)
	made := func(title string) string {
		w := postAgentRoute("/api/tickets?project="+id, "http://127.0.0.1:8423", `{"title":"`+title+`","type":"task"}`)
		if w.Code != http.StatusOK {
			t.Fatalf("create %s = %d: %s", title, w.Code, w.Body.String())
		}
		entries, _ := os.ReadDir(filepath.Join(root, ".tickets"))
		for _, e := range entries {
			raw, _ := os.ReadFile(filepath.Join(root, ".tickets", e.Name(), "ticket.md"))
			if strings.Contains(string(raw), title) {
				return string(raw)
			}
		}
		t.Fatalf("no ticket.md holds %q", title)
		return ""
	}
	pipelineWriteFile(t, root, "extends: economy\n")
	if tk := made("Economy ticket"); strings.Count(tk, "\nquick: true\n") != 1 {
		t.Errorf("an Economy project's ticket has no quick mark:\n%s", tk)
	}
	pipelineWriteFile(t, root, "extends: balanced\n")
	if tk := made("Balanced ticket"); strings.Contains(tk, "quick:") {
		t.Errorf("a Balanced project's ticket was marked quick:\n%s", tk)
	}
}
