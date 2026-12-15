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
