package board

import (
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// t-f38f: the ticket modal's CI switch writes `ci: true` on and removes the line off, a foreign Origin is refused before anything is
// written, and the removed Lite, Full check and Cheap path routes (t-f38f) change nothing. Protects the board's POST /api/ticket/<id>/ci and the
// worktree overlay a bound ticket's options come from.
func TestCIRouteWritesAndRemovedRoutesDoNothing(t *testing.T) {
	root := setupTestProject(t)
	writeFile(t, filepath.Join(root, "canon-config", "pipeline.yaml"), "extends: balanced\noff: [mutation-test]\n") // t-90c6: a project with no file runs the Model tier (economy here, which marks quick): this one is Balanced
	tk := createTicket("ci switch", "task", "open", 2, "", false, "full", false, "", nil, "")
	id := tk["id"].(string)
	path := filepath.Join(ticketsDir, id, "ticket.md")
	read := func() string { raw, _ := os.ReadFile(path); return string(raw) }
	route := "/api/ticket/" + id + "/ci"

	if w := postAgentRoute(route, "http://127.0.0.1:8423", `{"ci":true}`); w.Code != http.StatusOK || strings.Count(read(), "\nci: true\n") != 1 {
		t.Fatalf("ci ON = %d:\n%s", w.Code, read())
	}
	if w := postAgentRoute(route, "http://127.0.0.1:8423", `{"ci":false}`); w.Code != http.StatusOK || strings.Contains(read(), "ci:") {
		t.Fatalf("ci OFF = %d:\n%s", w.Code, read())
	}
	before := read()
	if w := postAgentRoute(route, "http://evil.example", `{"ci":true}`); w.Code != http.StatusForbidden || read() != before {
		t.Fatalf("foreign Origin = %d, ticket changed:\n%s", w.Code, read())
	}
	for _, kind := range []string{"demo", "full_check", "quick"} { // t-f38f
		postAgentRoute("/api/ticket/"+id+"/"+kind, "http://127.0.0.1:8423", `{"`+kind+`":true,"demo":true,"full_check":true,"quick":true}`) // t-f38f
		if read() != before {
			t.Fatalf("the removed /%s route wrote to the ticket:\n%s", kind, read())
		}
	}
	for _, f := range []string{"manual", "ci", "light", "quick"} {
		if !slices.Contains(ticketOverlayFields, f) {
			t.Errorf("a bound worktree ticket's %s must come from the worktree: %v", f, ticketOverlayFields)
		}
	}
	for _, f := range []string{"demo", "full_check"} { // t-f38f
		if slices.Contains(ticketOverlayFields, f) {
			t.Errorf("%s is gone but still an overlay field", f)
		}
	}
	// a create payload's quick/demo/full_check asks for nothing: a Balanced project marks no ticket quick // t-f38f
	if w := postAgentRoute("/api/tickets", "http://127.0.0.1:8423", `{"title":"New plain","type":"task","quick":true,"demo":true,"full_check":true}`); w.Code != http.StatusOK { // t-f38f
		t.Fatalf("create = %d: %s", w.Code, w.Body.String())
	}
	entries, _ := os.ReadDir(ticketsDir)
	for _, e := range entries {
		raw, _ := os.ReadFile(filepath.Join(ticketsDir, e.Name(), "ticket.md"))
		if strings.Contains(string(raw), "New plain") && (strings.Contains(string(raw), "\nquick:") || strings.Contains(string(raw), "\ndemo:") || strings.Contains(string(raw), "\nfull_check:")) { // t-f38f
			t.Fatalf("a create payload wrote a removed option:\n%s", raw)
		}
	}
}

// t-84b1: a ticket the board creates in an Economy project is marked quick, exactly when `sprint start --quick` would take it (the light
// check on, the spec check not on every sprint); any other tier, a refused file and a project with no file make no mark. Protects POST
// /api/tickets, which the daemon reads (cheapLaunch) to start the session on the Build model.
func TestCheapPathMarkFollowsTheProjectTier(t *testing.T) {
	id, root := pipelineEnv(t)
	pinModelTier(t, "economy") // t-90c6: no file, or a file of extends: alone, runs the person's Model tier
	for _, c := range []struct {
		name, file string
		want       bool
	}{
		{"no file follows the Model tier", "", true},
		{"canon-default alone follows it", "extends: canon-default\n", true},
		{"balanced with a switch of the user's", "extends: balanced\noff: [mutation-test]\n", false},
		{"economy", "extends: economy\n", true},
		{"economy with a switch of the user's", "extends: economy\noff: [mutation-test]\n", true},
		{"economy with the light check off", "extends: economy\nlight-check: off\n", false},
		{"economy with the spec check on every sprint", "extends: economy\non: [spec-check]\n", false},
		{"max", "extends: max\nwrapup-order: [doc-audit, code-simplifier, code-reviewer]\n", false},
		{"checker-not-builder", "extends: checker-not-builder\noff: [mutation-test]\n", false},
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
	pipelineWriteFile(t, root, "extends: balanced\noff: [mutation-test]\n")
	if tk := made("Balanced ticket"); strings.Contains(tk, "quick:") {
		t.Errorf("a Balanced project's ticket was marked quick:\n%s", tk)
	}
}
