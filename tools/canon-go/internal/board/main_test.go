package board

import (
	"bytes"
	"canon/internal/machine"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"io/fs"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

func setupTestProject(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	projectRoot = root
	ticketsDir = filepath.Join(root, ".tickets")
	handoffFile = filepath.Join(root, "HANDOFF.md")
	appHTML = filepath.Join(root, "tools", "sprint-check-app", "app.html")
	if err := os.MkdirAll(ticketsDir, 0755); err != nil {
		t.Fatal(err)
	}
	return root
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}
}

func runCmd(t *testing.T, dir string, args ...string) {
	t.Helper()
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Dir = dir
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v failed: %v\n%s", args, err, out)
	}
}

func TestTicketComputedFieldsAndArchivedFilter(t *testing.T) {
	setupTestProject(t)
	writeFile(t, filepath.Join(ticketsDir, "t-ready", "ticket.md"), `---
id: t-ready
status: open
type: task
priority: 2
created: 2026-06-08T00:00:00Z
---
# Ready plan
`)
	writeFile(t, filepath.Join(ticketsDir, "t-ready", "acceptance.md"), `# Acceptance

## Criteria
- [x] Has criteria

## Test Plan
- [x] Has tests
`)
	writeFile(t, filepath.Join(ticketsDir, "t-ready", "plan.md"), `# Plan

## Sign-off
- [x] Plan approved

## Approach
Use the smallest board-side check.
`)
	writeFile(t, filepath.Join(ticketsDir, "t-archived", "ticket.md"), `---
id: t-archived
status: archived
type: task
priority: 2
created: 2026-01-01T00:00:00Z
---
# Old closed work
`)

	tickets := loadTickets("")
	if len(tickets) != 2 {
		t.Fatalf("expected 2 tickets, got %d", len(tickets))
	}
	ready := tickets[0]
	if ready["id"] != "t-ready" && tickets[1]["id"] == "t-ready" {
		ready = tickets[1]
	}
	if ready["layout"] != "folder" {
		t.Fatalf("layout = %v, want folder", ready["layout"])
	}
	if ready["acceptance_has_items"] != true {
		t.Fatalf("acceptance_has_items = %v, want true", ready["acceptance_has_items"])
	}
	if ready["acceptance_unchecked"] != false {
		t.Fatalf("acceptance_unchecked = %v, want false", ready["acceptance_unchecked"])
	}
	if ready["plan_has_approach"] != true {
		t.Fatalf("plan_has_approach = %v, want true", ready["plan_has_approach"])
	}
	if ready["plan_approved"] != true {
		t.Fatalf("plan_approved = %v, want true", ready["plan_approved"])
	}
	if !queryHasAll("page=1&all=1") {
		t.Fatal("queryHasAll should accept all=1 among other query params")
	}

	req := httptest.NewRequest("GET", "http://127.0.0.1/api/tickets?page=1", nil)
	rec := httptest.NewRecorder()
	handle(rec, req)
	if rec.Code != 200 {
		t.Fatalf("default /api/tickets status = %d", rec.Code)
	}
	var defaultTickets []ticket
	if err := json.Unmarshal(rec.Body.Bytes(), &defaultTickets); err != nil {
		t.Fatal(err)
	}
	for _, ticket := range defaultTickets {
		if ticket["id"] == "t-archived" {
			t.Fatal("default /api/tickets included archived ticket")
		}
	}

	req = httptest.NewRequest("GET", "http://127.0.0.1/api/tickets?page=1&all=1", nil)
	rec = httptest.NewRecorder()
	handle(rec, req)
	if rec.Code != 200 {
		t.Fatalf("/api/tickets?all=1 status = %d", rec.Code)
	}
	var allTickets []ticket
	if err := json.Unmarshal(rec.Body.Bytes(), &allTickets); err != nil {
		t.Fatal(err)
	}
	foundArchived := false
	for _, ticket := range allTickets {
		if ticket["id"] == "t-archived" {
			foundArchived = true
		}
	}
	if !foundArchived {
		t.Fatal("/api/tickets?all=1 did not include archived ticket")
	}
}

func TestLegacyDocFallback(t *testing.T) {
	setupTestProject(t)
	writeFile(t, filepath.Join(ticketsDir, "t-abcd", "ticket.md"), `---
id: t-abcd
status: open
type: task
priority: 2
created: 2026-06-27
---
# Legacy docs
`)
	writeFile(t, filepath.Join(ticketsDir, "t-abcd", "acceptance.md"), "legacy mapped acceptance\n")

	content, _, ok := readDocWithEtag("t-abcd-acceptance.md", "")
	if !ok || content != "legacy mapped acceptance\n" {
		t.Fatalf("readDocWithEtag legacy fallback = (%q, %v)", content, ok)
	}
	if !writeDoc("t-abcd-plan.md", "legacy mapped plan", "") {
		t.Fatal("writeDoc returned false")
	}
	raw, err := os.ReadFile(filepath.Join(ticketsDir, "t-abcd-plan.md"))
	if err != nil {
		t.Fatal(err)
	}
	if string(raw) != "legacy mapped plan\n" {
		t.Fatalf("flat legacy write content = %q", raw)
	}
}

func TestLoadWhyKeywordFallbackAndDecision(t *testing.T) {
	root := setupTestProject(t)
	runCmd(t, root, "git", "init")
	runCmd(t, root, "git", "config", "user.email", "test@example.com")
	runCmd(t, root, "git", "config", "user.name", "Test User")
	writeFile(t, filepath.Join(ticketsDir, "t-why1", "ticket.md"), `---
id: t-why1
status: closed
type: task
priority: 2
created: 2026-06-27
---
# Improve invoice renderer
`)
	writeFile(t, filepath.Join(ticketsDir, "t-why1", "plan.md"), `# Plan

## Decisions
### Keep renderer local
- The board should show this excerpt.
`)
	writeFile(t, filepath.Join(root, "src", "invoice.js"), "console.log('invoice')\n")
	runCmd(t, root, "git", "add", ".")
	runCmd(t, root, "git", "commit", "-m", "refact invoice renderer paths")

	result := loadWhy("src/invoice.js", "")
	results := result["results"].([]map[string]any)
	if len(results) != 1 {
		t.Fatalf("results length = %d, want 1: %#v", len(results), result)
	}
	if results[0]["id"] != "t-why1" {
		t.Fatalf("id = %v, want t-why1", results[0]["id"])
	}
	if results[0]["decision"] != "Keep renderer local" {
		t.Fatalf("decision = %v, want Keep renderer local", results[0]["decision"])
	}
}

// Prod path: GET /api/tickets feeds the board's NOW lane (t-0447): `tags` picks the lane; `closed` (tkt's close marker) is
// served for a closed ticket only, as /api/v1 serves it too.
func TestTicketsServeClosedAndTags(t *testing.T) {
	setupTestProject(t)
	writeFile(t, filepath.Join(ticketsDir, "t-done", "ticket.md"), "---\nid: t-done\nstatus: closed\ntags: now,board\nclosed: 2026-10-20T08:30:00Z\n---\n# Done one\n")
	writeFile(t, filepath.Join(ticketsDir, "t-open", "ticket.md"), "---\nid: t-open\nstatus: open\ntags: now\n---\n# Open one\n")
	byID := map[string]ticket{}
	for _, tk := range loadTickets("") {
		byID[fmt.Sprint(tk["id"])] = tk
	}
	if got := byID["t-done"]["closed"]; got != "2026-10-20T08:30:00Z" {
		t.Fatalf("closed = %v, want the frontmatter time", got)
	}
	if got := byID["t-done"]["tags"]; got != "now,board" {
		t.Fatalf("tags = %v, want now,board", got)
	}
	if _, has := byID["t-open"]["closed"]; has {
		t.Fatalf("an open ticket carries closed = %v", byID["t-open"]["closed"])
	}
}

func TestCreateTicketDefaultsAndIDShape(t *testing.T) {
	setupTestProject(t)
	created := createTicket("", "", "", 2, "", false, "full", false, "", nil, "")
	id := created["id"].(string)
	if !regexp.MustCompile(`^t-[a-z0-9]{4}$`).MatchString(id) {
		t.Fatalf("id = %q, want t-[a-z0-9]{4}", id)
	}
	if created["title"] != "Untitled" {
		t.Fatalf("title = %v, want Untitled", created["title"])
	}
	if created["type"] != "task" {
		t.Fatalf("type = %v, want task", created["type"])
	}
	if created["status"] != "open" {
		t.Fatalf("status = %v, want open", created["status"])
	}
	if created["priority"] != 2 {
		t.Fatalf("priority = %v, want 2", created["priority"])
	}
}

func TestCreateTicketGate(t *testing.T) {
	setupTestProject(t)
	// eval mode writes the gate line and surfaces it in the ticket JSON
	ev := createTicket("eval gate", "task", "open", 2, "", true, "eval", false, "", nil, "")
	if ev["gate"] != "eval" {
		t.Fatalf("gate JSON = %v, want eval", ev["gate"])
	}
	raw, _ := os.ReadFile(filepath.Join(ticketsDir, ev["id"].(string), "ticket.md"))
	if !strings.Contains(string(raw), "gate: eval") {
		t.Fatalf("ticket.md missing 'gate: eval':\n%s", raw)
	}
	// full mode (default) writes no gate line
	full := createTicket("full gate", "task", "open", 2, "", true, "full", false, "", nil, "")
	raw2, _ := os.ReadFile(filepath.Join(ticketsDir, full["id"].(string), "ticket.md"))
	if strings.Contains(string(raw2), "gate:") {
		t.Fatalf("full-mode ticket.md should have no gate line:\n%s", raw2)
	}
}

// t-e53c: eval_override is human-only (hand-edit), so a created ticket is always seeded false, like `tkt create`.
func TestCreateTicketSeedsEvalOverrideFalse(t *testing.T) {
	setupTestProject(t)
	c := createTicket("override", "task", "open", 2, "", false, "full", false, "", nil, "")
	raw, _ := os.ReadFile(filepath.Join(ticketsDir, c["id"].(string), "ticket.md"))
	if !strings.Contains(string(raw), "\neval_override: false\n") || strings.Contains(string(raw), "eval_override: true") {
		t.Fatalf("ticket.md must carry exactly eval_override: false:\n%s", raw)
	}
}

// t-354b: createTicket writes an allowlisted, order-preserving, deduped skills line.
func TestCreateTicketSkills(t *testing.T) {
	setupTestProject(t)
	c := createTicket("maint", "chore", "open", 2, "", false, "full", false, "context-check,dead-code-cleanup,bogus,context-check", nil, "")
	raw, _ := os.ReadFile(filepath.Join(ticketsDir, c["id"].(string), "ticket.md"))
	if !strings.Contains(string(raw), "skills: context-check,dead-code-cleanup") {
		t.Fatalf("ticket.md missing expected skills line:\n%s", raw)
	}
	if strings.Contains(string(raw), "bogus") {
		t.Fatalf("non-allowlisted skill leaked into frontmatter:\n%s", raw)
	}
	man := createTicket("user tested", "task", "open", 2, "", false, "full", true, "", nil, "") // t-51c6
	rawm, _ := os.ReadFile(filepath.Join(ticketsDir, man["id"].(string), "ticket.md"))
	if !strings.Contains(string(rawm), "\nmanual: true\n") || strings.Contains(string(rawm), "ci:") {
		t.Fatalf("a manual ticket should carry manual: true and no ci line:\n%s", rawm)
	}
	none := createTicket("plain", "task", "open", 2, "", false, "full", false, "", nil, "")
	raw2, _ := os.ReadFile(filepath.Join(ticketsDir, none["id"].(string), "ticket.md"))
	if strings.Contains(string(raw2), "skills:") {
		t.Fatalf("no-skills ticket should have no skills line:\n%s", raw2)
	}
}

// t-fe82: POST /api/tickets ignores a worktree_preference in the payload (an old client or script may still send one).
func TestPostTicketIgnoresWorktreePreference(t *testing.T) {
	setupTestProject(t)
	body := `{"title":"legacy client","type":"task","status":"open","priority":2,"body":"","worktree_preference":"sprint/legacy"}`
	req := httptest.NewRequest("POST", "http://127.0.0.1/api/tickets", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	handle(rec, req)
	if rec.Code != 200 {
		t.Fatalf("POST /api/tickets status = %d: %s", rec.Code, rec.Body.String())
	}
	var created ticket
	if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil || created["id"] == nil {
		t.Fatalf("no ticket in reply: %v %s", err, rec.Body.String())
	}
	raw, err := os.ReadFile(filepath.Join(ticketsDir, created["id"].(string), "ticket.md"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "worktree_preference") {
		t.Fatalf("ticket.md must not carry the retired field:\n%s", raw)
	}
}

// t-fe82: ticketFM feeds /api/worktrees holds; a missing file or a file with no frontmatter is "not a ticket",
// and a legacy worktree_preference line is just another ignored key.
func TestTicketFMStatusOnly(t *testing.T) {
	dir := t.TempDir()
	write := func(id, body string) string {
		if err := os.MkdirAll(filepath.Join(dir, id), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, id, "ticket.md"), []byte(body), 0644); err != nil {
			t.Fatal(err)
		}
		return id
	}
	if st, ok := ticketFM(dir, "t-absent"); ok || st != "" {
		t.Fatalf("missing file: got (%q, %v), want (\"\", false)", st, ok)
	}
	if st, ok := ticketFM(dir, write("t-plain", "# no frontmatter\n")); ok || st != "" {
		t.Fatalf("no frontmatter: got (%q, %v), want (\"\", false)", st, ok)
	}
	legacy := write("t-legacy", "---\nid: t-x\nstatus: open\nworktree_preference: sprint/x\n---\n# x\n")
	if st, ok := ticketFM(dir, legacy); !ok || st != "open" {
		t.Fatalf("legacy line: got (%q, %v), want (\"open\", true)", st, ok)
	}
}

func TestWriteStatusUpdatesActive(t *testing.T) {
	setupTestProject(t)
	created := createTicket("Active test", "task", "open", 2, "", false, "full", false, "", nil, "")
	id := created["id"].(string)

	if !writeStatus(id, "in_progress", "") {
		t.Fatal("writeStatus(in_progress) returned false")
	}
	activePath := filepath.Join(ticketsDir, "ACTIVE")
	raw, err := os.ReadFile(activePath)
	if err != nil {
		t.Fatalf("ACTIVE not written: %v", err)
	}
	if got := strings.TrimSpace(string(raw)); got != id {
		t.Fatalf("ACTIVE = %q, want %q", got, id)
	}

	if !writeStatus(id, "open", "") {
		t.Fatal("writeStatus(open) returned false")
	}
	if _, err := os.Stat(activePath); !os.IsNotExist(err) {
		t.Fatalf("expected ACTIVE to be cleared after status -> open, err = %v", err)
	}
}

func TestResolveAppHTMLFallsBackToProjectRoot(t *testing.T) {
	root := t.TempDir()
	toolsDir := filepath.Join(t.TempDir(), "go-build-cache")
	appPath := filepath.Join(root, "tools", "sprint-check-app", "app.html")
	writeFile(t, appPath, "<!doctype html>\n")

	got := resolveAppHTML(toolsDir, root)
	if got != appPath {
		t.Fatalf("resolveAppHTML = %q, want %q", got, appPath)
	}
}

func TestResolveAppHTMLPrefersExecutableToolsDir(t *testing.T) {
	root := t.TempDir()
	toolsDir := filepath.Join(t.TempDir(), "tools")
	exeApp := filepath.Join(toolsDir, "sprint-check-app", "app.html")
	rootApp := filepath.Join(root, "tools", "sprint-check-app", "app.html")
	writeFile(t, exeApp, "exe app\n")
	writeFile(t, rootApp, "root app\n")

	got := resolveAppHTML(toolsDir, root)
	if got != exeApp {
		t.Fatalf("resolveAppHTML = %q, want %q", got, exeApp)
	}
}

func TestResolveAppHTMLFallsBackToSourceWorkingDir(t *testing.T) {
	projectRoot := t.TempDir()
	sourceRoot := t.TempDir()
	toolsDir := filepath.Join(t.TempDir(), "go-build-cache")
	appPath := filepath.Join(sourceRoot, "tools", "sprint-check-app", "app.html")
	writeFile(t, appPath, "<!doctype html>\n")

	got := resolveAppHTML(toolsDir, projectRoot, sourceRoot)
	if got != appPath {
		t.Fatalf("resolveAppHTML = %q, want %q", got, appPath)
	}
}

// t-2800: safeTicketDocIn is the lexical check; a link that leaves the tickets folder is refused by the os.Root the
// rootLoc opens at the read or write. These are the old containedAfterSymlinks cases, graded at the I/O.
func ticketDocRead(docFile string, exts ...string) ([]byte, bool) {
	loc, ok := safeTicketDocIn(docFile, "", exts...)
	if !ok {
		return nil, false
	}
	b, err := loc.read()
	return b, err == nil
}

func ticketDocWrite(docFile string, data string) bool {
	loc, ok := safeTicketDocIn(docFile, "")
	return ok && loc.write([]byte(data)) == nil
}

func TestSafeTicketDocRejectsSymlinkEscape(t *testing.T) {
	setupTestProject(t)
	outsideDir := t.TempDir()
	outsideFile := filepath.Join(outsideDir, "secret.png")
	writeFile(t, outsideFile, "secret")

	ticketDir := filepath.Join(ticketsDir, "t-symv", "visuals")
	if err := os.MkdirAll(ticketDir, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outsideFile, filepath.Join(ticketDir, "evil.png")); err != nil {
		t.Fatal(err)
	}

	if _, ok := ticketDocRead("t-symv/visuals/evil.png", ".png"); ok {
		t.Fatal("a ticket doc read followed a symlink escaping ticketsDir")
	}
}

func TestSafeTicketDocAcceptsLegitimateNestedPath(t *testing.T) {
	setupTestProject(t)
	realFile := filepath.Join(ticketsDir, "t-legt", "visuals", "real.png")
	writeFile(t, realFile, "\x89PNG\r\n\x1a\n")

	if b, ok := ticketDocRead("t-legt/visuals/real.png", ".png"); !ok || string(b) != "\x89PNG\r\n\x1a\n" {
		t.Fatalf("a legitimate nested real file was not read (ok=%v %q)", ok, b)
	}
}

// t-f89a: the /api/ticket-feature route reuses safeTicketDoc with the .feature
// extension — same trust boundary as visuals, just a different ext.
func TestSafeTicketDocFeatureExtScoping(t *testing.T) {
	setupTestProject(t)
	realFile := filepath.Join(ticketsDir, "t-feat", "features", "spec.feature")
	writeFile(t, realFile, "Scenario: x\n  Given a\n")
	if b, ok := ticketDocRead("t-feat/features/spec.feature", ".feature"); !ok || string(b) != "Scenario: x\n  Given a\n" {
		t.Fatalf("a legitimate nested .feature was not read (ok=%v %q)", ok, b)
	}

	tm := filepath.Join(ticketsDir, "t-feat", "ticket.md")
	writeFile(t, tm, "---\nid: t-feat\n---\n")
	if _, ok := safeTicketDocIn("t-feat/ticket.md", "", ".feature"); ok {
		t.Fatal("safeTicketDoc accepted a non-.feature path under the .feature extension")
	}

	outside := filepath.Join(t.TempDir(), "outside.feature")
	writeFile(t, outside, "Scenario: leak\n")
	if err := os.Symlink(outside, filepath.Join(ticketsDir, "t-feat", "features", "evil.feature")); err != nil {
		t.Fatal(err)
	}
	if _, ok := ticketDocRead("t-feat/features/evil.feature", ".feature"); ok {
		t.Fatal("a .feature read followed a symlink escaping ticketsDir")
	}
}

func TestSafeTicketDocAllowsFreshWriteWithNonexistentLeaf(t *testing.T) {
	setupTestProject(t)
	if err := os.MkdirAll(filepath.Join(ticketsDir, "t-newf"), 0755); err != nil {
		t.Fatal(err)
	}

	if !ticketDocWrite("t-newf/plan.md", "fresh") {
		t.Fatal("a fresh write to a not-yet-created file was refused")
	}
	if b, err := os.ReadFile(filepath.Join(ticketsDir, "t-newf", "plan.md")); err != nil || string(b) != "fresh" {
		t.Fatalf("fresh write landed wrong: %q %v", b, err)
	}
}

// A single-level "check only the immediate parent" fix would miss this: the
// leaf AND its immediate parent both don't exist yet, but an EXISTING
// symlinked directory two levels up already escapes ticketsDir.
func TestSafeTicketDocRejectsSymlinkEscapeTwoLevelsUpWithNonexistentLeaf(t *testing.T) {
	setupTestProject(t)
	outsideDir := t.TempDir()

	if err := os.Symlink(outsideDir, filepath.Join(ticketsDir, "evil-symlink-dir")); err != nil {
		t.Fatal(err)
	}

	if ticketDocWrite("evil-symlink-dir/newticket/newfile.md", "x") {
		t.Fatal("a write went through an existing symlinked ancestor two levels up, with a nonexistent leaf and parent")
	}
	if entries, _ := os.ReadDir(outsideDir); len(entries) != 0 {
		t.Fatalf("the refused write created %d entries outside ticketsDir", len(entries))
	}
}

// A dangling symlink (the symlink itself exists, but its target does not):
// a write through it would create the target outside ticketsDir.
func TestSafeTicketDocRejectsDanglingSymlinkAtLeaf(t *testing.T) {
	setupTestProject(t)
	outsideDir := t.TempDir()

	if err := os.MkdirAll(filepath.Join(ticketsDir, "t-dang"), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(outsideDir, "not-created-yet.md"), filepath.Join(ticketsDir, "t-dang", "evil.md")); err != nil {
		t.Fatal(err)
	}

	if ticketDocWrite("t-dang/evil.md", "x") {
		t.Fatal("a write went through a dangling symlink whose target lies outside ticketsDir")
	}
	if _, err := os.Lstat(filepath.Join(outsideDir, "not-created-yet.md")); err == nil {
		t.Fatal("the refused write created the dangling link's outside target")
	}
}

func TestSafeTicketDocAllowsFreshWriteThroughRealExistingParent(t *testing.T) {
	setupTestProject(t)
	if err := os.MkdirAll(filepath.Join(ticketsDir, "t-deep", "sub"), 0755); err != nil {
		t.Fatal(err)
	}

	if !ticketDocWrite("t-deep/sub/brandnew.md", "deep") {
		t.Fatal("a fresh write through a real, existing, non-symlinked parent chain was refused")
	}
	if b, err := os.ReadFile(filepath.Join(ticketsDir, "t-deep", "sub", "brandnew.md")); err != nil || string(b) != "deep" {
		t.Fatalf("fresh write landed wrong: %q %v", b, err)
	}
}

// t-2800: os.Root refuses an absolute link even when its target is inside the tickets folder (the old guard allowed
// it); a relative in-root link is still followed.
func TestTicketDocAbsoluteInRootLinkRefusedRelativeServed(t *testing.T) {
	setupTestProject(t)
	writeFile(t, filepath.Join(ticketsDir, "t-lnk", "plan.md"), "plan")
	if err := os.Symlink(filepath.Join(ticketsDir, "t-lnk", "plan.md"), filepath.Join(ticketsDir, "t-lnk", "abs.md")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("plan.md", filepath.Join(ticketsDir, "t-lnk", "rel.md")); err != nil {
		t.Fatal(err)
	}
	if _, ok := ticketDocRead("t-lnk/abs.md"); ok {
		t.Fatal("an absolute in-root link was read (os.Root refuses it)")
	}
	if b, ok := ticketDocRead("t-lnk/rel.md"); !ok || string(b) != "plan" {
		t.Fatalf("a relative in-root link was not read (ok=%v %q)", ok, b)
	}
}

// t-2800: the swap test. afterPathCheck runs after the path check and before the I/O; it swaps the ticket folder for a
// link to an outside folder. Every route must refuse, leave the outside canary as it was and create nothing outside.
// Falsifier: the I/O back on os.* with the joined path (rootLoc.do opening nothing) makes these writes land outside.
// swapTicketFolderAfterCheck swaps folder for a link out just before the route's at-th rootLoc call (1-based).
func swapTicketFolderAfterCheck(t *testing.T, folder string, at int) string {
	t.Helper()
	outside := t.TempDir()
	writeFile(t, filepath.Join(outside, "plan.md"), "canary")
	writeFile(t, filepath.Join(outside, "visuals", "a.png"), "canary")
	writeFile(t, filepath.Join(outside, "ticket.md"), swapTicketCanary)
	t.Cleanup(func() { afterPathCheck = nil })
	calls, parked := 0, t.TempDir()
	afterPathCheck = func() {
		calls++
		if calls != at {
			return
		}
		// parked outside the root: a copy left under .tickets would be found by findTicketPath's scan, legitimately
		if err := os.Rename(folder, filepath.Join(parked, "moved")); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(outside, folder); err != nil {
			t.Fatal(err)
		}
	}
	return outside
}

func assertOutsideUntouched(t *testing.T, outside string) {
	t.Helper()
	if b, _ := os.ReadFile(filepath.Join(outside, "plan.md")); string(b) != "canary" {
		t.Fatalf("the outside canary changed: %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(outside, "ticket.md")); string(b) != swapTicketCanary {
		t.Fatalf("the outside ticket.md changed: %q", b)
	}
	var n int
	filepath.WalkDir(outside, func(p string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			n++
		}
		return nil
	})
	if n != 3 {
		t.Fatalf("files outside the root: %d, want the 3 canaries", n)
	}
}

func TestTicketDocSwapAfterCheckRefused(t *testing.T) {
	for _, tc := range []struct {
		name  string
		calls int         // rootLoc calls the route makes: pinned, so an I/O moved back to os.* (no seam) fails here too
		run   func() bool // true when the I/O succeeded
	}{
		{"doc write", 1, func() bool { return writeDoc("t-swap/plan.md", "pwned", "") }},
		{"doc read", 3, func() bool { c, _, ok := readDocWithEtag("t-swap/plan.md", ""); return ok && c == "canary" }},
		{"visual write", 2, func() bool {
			r := writeVisual("t-swap", "a.png", base64.StdEncoding.EncodeToString([]byte("pwned")), "")
			return r["ok"] == true
		}},
		// break-it (t-2800 close): the main copy's tags and ci/manual writes read ticket.md after findTicketPath's check
		{"tags write", 3, func() bool { return writeTags("t-swap", []string{"pwned"}, "") }},
		{"ci write", 3, func() bool { return writeBoolField("t-swap", "ci", true, "") }},
		{"ticket replace", 3, func() bool { return replaceTicket("t-swap", "", func(s string) string { return s + "pwned\n" }) }},
	} {
		// Swap before each rootLoc call the route makes in turn, so the last read or write is graded, not only the
		// first check (reviewer, t-2800 close). The call count comes from an unswapped run and must match tc.calls.
		setup := func(t *testing.T) {
			setupTestProject(t)
			writeFile(t, filepath.Join(ticketsDir, "t-swap", "plan.md"), "mine")
			writeFile(t, filepath.Join(ticketsDir, "t-swap", "ticket.md"), "---\nid: t-swap\nstatus: open\n---\n# mine\n")
		}
		var calls int
		t.Run(tc.name+"/count", func(t *testing.T) {
			setup(t)
			t.Cleanup(func() { afterPathCheck = nil })
			afterPathCheck = func() { calls++ }
			tc.run()
		})
		if calls != tc.calls {
			t.Fatalf("%s made %d rootLoc calls, want %d", tc.name, calls, tc.calls)
		}
		for at := 1; at <= calls; at++ {
			t.Run(fmt.Sprintf("%s/swap-at-%d", tc.name, at), func(t *testing.T) {
				setup(t)
				outside := swapTicketFolderAfterCheck(t, filepath.Join(ticketsDir, "t-swap"), at)
				if tc.run() {
					t.Fatalf("%s went through a ticket folder swapped for a link out", tc.name)
				}
				assertOutsideUntouched(t, outside)
			})
		}
	}
}

const swapTicketCanary = "---\nid: t-swap\nstatus: open\n---\n# canary\n"

// t-bdb0: the install's tools folder from the binary's path, the one rule main (toolsDir), integrity (integrityRoot) and the
// CLI helpers (cliCanonRoot) share. Protects the board finding app.html and the manifest in both install layouts.
func TestInstallToolsDir(t *testing.T) {
	for exe, want := range map[string]string{
		filepath.FromSlash("/c/tools/canon-go-bin/canon-go"): filepath.FromSlash("/c/tools"), // macOS/Linux
		filepath.FromSlash("/c/tools/canon-go-win.exe"):      filepath.FromSlash("/c/tools"), // Windows
		filepath.FromSlash("/w/bin/canon-go"):                filepath.FromSlash("/w/bin"),   // a test build elsewhere
		filepath.FromSlash("/c/tools/sprint-check-bin/x"):    filepath.FromSlash("/c/tools/sprint-check-bin"),
	} {
		if got := installToolsDir(exe); got != want {
			t.Errorf("installToolsDir(%s) = %s, want %s", exe, got, want)
		}
	}
}

// t-99fa: /api/version returns {version, daemon}; version reflects the build
// var (stamped via -ldflags), daemon is "" when no daemon binary is resolved.
func TestVersionEndpoint(t *testing.T) {
	setupTestProject(t)
	oldVer, oldBin := version, cockpitDaemonBin
	version = "testver123"
	cockpitDaemonBin = "" // daemonVersion() → "" without a resolvable daemon bin
	defer func() { version = oldVer; cockpitDaemonBin = oldBin }()

	req := httptest.NewRequest("GET", "http://127.0.0.1/api/version", nil)
	rec := httptest.NewRecorder()
	handle(rec, req)
	if rec.Code != 200 {
		t.Fatalf("/api/version status = %d", rec.Code)
	}
	var v map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatal(err)
	}
	// t-c542: this machine's facts and their one-line form (Admin's This Machine row)
	if m, _ := v["machine"].(map[string]any); m == nil || m["host"] != machine.Host() || m["cpus"] != machine.Get().CPUs || v["machine_line"] != machine.Get().Line() {
		t.Fatalf("machine = %v, machine_line = %v", v["machine"], v["machine_line"])
	}
	if v["version"] != "testver123" {
		t.Fatalf("version = %q, want testver123", v["version"])
	}
	if _, ok := v["daemon"]; !ok {
		t.Fatal("/api/version missing daemon key")
	}
	if v["daemon"] != "" {
		t.Fatalf("daemon = %q, want empty when no daemon bin", v["daemon"])
	}
}

// t-99fa: daemonVersion returns "" (not a crash) when the daemon binary path is
// empty or unresolvable.
func TestDaemonVersionEmpty(t *testing.T) {
	old := cockpitDaemonBin
	defer func() { cockpitDaemonBin = old }()
	cockpitDaemonBin = ""
	if got := daemonVersion(); got != "" {
		t.Fatalf("daemonVersion() = %q, want empty", got)
	}
	cockpitDaemonBin = filepath.Join(t.TempDir(), "does-not-exist")
	if got := daemonVersion(); got != "" {
		t.Fatalf("daemonVersion() with missing bin = %q, want empty", got)
	}
}

// t-9e55: committed canon mirror detection + replacement in a worktree.
func gitInitRepo(t *testing.T, dir string) {
	t.Helper()
	for _, args := range [][]string{
		{"-C", dir, "init", "-q"},
		{"-C", dir, "config", "user.email", "t@t"},
		{"-C", dir, "config", "user.name", "t"},
	} {
		if err := exec.Command("git", args...).Run(); err != nil {
			t.Skipf("git unavailable: %v", err)
		}
	}
}

func gitCommitAll(t *testing.T, dir, msg string) {
	t.Helper()
	if err := exec.Command("git", "-C", dir, "add", "-A").Run(); err != nil {
		t.Skipf("git unavailable: %v", err)
	}
	if err := exec.Command("git", "-C", dir, "commit", "-qm", msg).Run(); err != nil {
		t.Fatalf("git commit: %v", err)
	}
}

func TestLinkSkillsIntoWorktreeReplacesCommittedMirror(t *testing.T) {
	// Point toolsDir at a fake canon so target = <fake>/skills resolves.
	fake := t.TempDir()
	writeFile(t, filepath.Join(fake, "skills/sprint/SKILL.md"), "CURRENT-CANON")
	saved := toolsDir
	toolsDir = filepath.Join(fake, "tools")
	defer func() { toolsDir = saved }()

	wt := t.TempDir()
	gitInitRepo(t, wt)
	writeFile(t, filepath.Join(wt, ".agents/skills/sprint/SKILL.md"), "---\nname: sprint\ncategory: dev\n---\nSTALE") // committed mirror → replace
	writeFile(t, filepath.Join(wt, ".claude/skills/myproj/x.md"), "LOCAL") // committed, the project's own → preserve
	gitCommitAll(t, wt, "mixed")

	linkSkillsIntoWorktree(wt)

	// .agents/skills replaced with a symlink resolving to current (fake) canon
	agents := filepath.Join(wt, ".agents/skills")
	if fi, err := os.Lstat(agents); err != nil || fi.Mode()&os.ModeSymlink == 0 {
		t.Fatalf(".agents/skills should be a symlink after replace (err=%v)", err)
	}
	b, err := os.ReadFile(filepath.Join(agents, "sprint", "SKILL.md"))
	if err != nil || strings.TrimSpace(string(b)) != "CURRENT-CANON" {
		t.Fatalf(".agents/skills should resolve to current canon, got %q (err=%v)", string(b), err)
	}
	if out, _ := gitInDirOutput(wt, "ls-files", "--", ".agents/skills"); strings.TrimSpace(out) != "" {
		t.Fatalf("replaced mirror should be untracked, ls-files: %q", out)
	}

	// .claude/skills (no marker) preserved as a real dir with its content
	claude := filepath.Join(wt, ".claude/skills")
	if fi, err := os.Lstat(claude); err != nil || fi.Mode()&os.ModeSymlink != 0 {
		t.Fatalf(".claude/skills (project-local, no marker) should be preserved as a real dir (err=%v)", err)
	}
	if b2, _ := os.ReadFile(filepath.Join(claude, "myproj", "x.md")); strings.TrimSpace(string(b2)) != "LOCAL" {
		t.Fatalf(".claude/skills project-local content lost, got %q", string(b2))
	}
}

// ── Canon Cockpit registry (t-9917) ───────────────────────────────────────

func TestRegistryIDStable(t *testing.T) {
	a := registryID("/Users/x/proj")
	b := registryID("/Users/x/proj")
	if a != b {
		t.Fatalf("id not stable: %s != %s", a, b)
	}
	if len(a) != 12 {
		t.Fatalf("id length = %d, want 12", len(a))
	}
	if registryID("/Users/x/proj") == registryID("/Users/x/other") {
		t.Fatal("different paths produced the same id")
	}
	if !regexp.MustCompile(`^[0-9a-f]{12}$`).MatchString(a) {
		t.Fatalf("id not 12 lowercase hex: %s", a)
	}
}

func TestRegistryAddListRemove(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))

	// a valid git dir
	proj := t.TempDir()
	if err := os.MkdirAll(filepath.Join(proj, ".git"), 0755); err != nil {
		t.Fatal(err)
	}

	if got := registryLoad(); len(got) != 0 {
		t.Fatalf("expected empty registry, got %d", len(got))
	}

	res := registryAdd(proj, "a demo project")
	if ok, _ := res["ok"].(bool); !ok {
		t.Fatalf("add failed: %v", res)
	}
	entries := registryLoad()
	if len(entries) != 1 {
		t.Fatalf("expected 1 entry, got %d", len(entries))
	}
	// filepath.EvalSymlinks resolves the temp dir; name is its basename.
	if entries[0].Description != "a demo project" {
		t.Fatalf("description mismatch: %q", entries[0].Description)
	}

	// re-add same path → duplicate error, still 1 entry
	if res := registryAdd(proj, "again"); res["ok"].(bool) {
		t.Fatal("re-add should fail as duplicate")
	}
	if len(registryLoad()) != 1 {
		t.Fatal("duplicate add changed the registry")
	}

	// t-07c8: non-git dir now registers with a non-blocking warning (git relaxed)
	nongit := t.TempDir()
	ngres := registryAdd(nongit, "x")
	if !ngres["ok"].(bool) {
		t.Fatalf("non-git dir should now register (ok:true), got %v", ngres)
	}
	if w, _ := ngres["warning"].(string); !strings.Contains(strings.ToLower(w), "git") {
		t.Fatalf("non-git dir should register with a git warning, got %v", ngres)
	}
	registryRemove(ngres["project"].(registryProject).ID) // keep the rest of the test single-entry
	// missing path → error
	if res := registryAdd(filepath.Join(home, "nope"), "x"); res["ok"].(bool) {
		t.Fatal("missing path should be rejected")
	}
	// empty path → error
	if res := registryAdd("", "x"); res["ok"].(bool) {
		t.Fatal("empty path should be rejected")
	}

	// remove by id
	id := entries[0].ID
	if res := registryRemove(id); !res["removed"].(bool) {
		t.Fatal("remove should report removed=true")
	}
	if len(registryLoad()) != 0 {
		t.Fatal("registry not empty after remove")
	}
	// remove unknown → no-op success
	if res := registryRemove("deadbeef0000"); res["removed"].(bool) {
		t.Fatal("removing unknown id should report removed=false")
	}
}

// TestRegistryJSONShapeMatchesPython pins the on-disk JSON to the layout
// earlier installs (the Python board) wrote, which tools/canon and the daemon read.
func TestRegistryJSONShapeMatchesPython(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))
	proj := t.TempDir()
	os.MkdirAll(filepath.Join(proj, ".git"), 0755)
	registryAdd(proj, "desc")
	raw, err := os.ReadFile(registryFile())
	if err != nil {
		t.Fatal(err)
	}
	s := string(raw)
	// 2-space indent, field order id,path,name,description,added, trailing \n
	if !strings.HasSuffix(s, "\n") {
		t.Fatal("registry file must end with a newline (parity with Python)")
	}
	idIdx := strings.Index(s, `"id"`)
	pathIdx := strings.Index(s, `"path"`)
	nameIdx := strings.Index(s, `"name"`)
	descIdx := strings.Index(s, `"description"`)
	addedIdx := strings.Index(s, `"added"`)
	if !(idIdx < pathIdx && pathIdx < nameIdx && nameIdx < descIdx && descIdx < addedIdx) {
		t.Fatalf("field order must be id,path,name,description,added — got:\n%s", s)
	}
	if !strings.Contains(s, "\n    \"id\"") { // array→object nesting = 4-space indent on fields
		t.Fatalf("expected 2-space incremental indent (4-space field indent in an array), got:\n%s", s)
	}
}

// TestEffectiveRootAndProjectStats (t-a55a): ?project resolves a registered
// id to its path, unknown → ok=false (→400), absent → projectRoot; projectStats
// reports the per-project ticket count + a non-empty relative "updated".
func TestEffectiveRootAndProjectStats(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))
	gitRun := func(dir string, args ...string) {
		c := exec.Command("git", args...)
		c.Dir = dir
		_ = c.Run()
	}
	mk := func(desc string, tickets int) string {
		p := t.TempDir()
		gitRun(p, "init")
		gitRun(p, "config", "user.email", "t@t")
		gitRun(p, "config", "user.name", "t")
		os.WriteFile(filepath.Join(p, "f"), []byte("x"), 0644)
		gitRun(p, "add", "-A")
		gitRun(p, "commit", "-m", "init")
		for i := 0; i < tickets; i++ {
			d := filepath.Join(p, ".tickets", "t-"+strings.Repeat("a", 3)+strconvItoa(i))
			os.MkdirAll(d, 0755)
			os.WriteFile(filepath.Join(d, "ticket.md"), []byte("# t"), 0644)
		}
		registryAdd(p, desc)
		return p
	}
	pA := mk("projA", 3)
	_ = mk("projB", 1)

	var idA string
	for _, e := range registryLoad() {
		if filepath.Base(e.Path) == filepath.Base(pA) {
			idA = e.ID
		}
	}
	if idA == "" {
		t.Fatal("could not find registered projA id")
	}

	if got, ok := effectiveRoot(httptest.NewRequest("GET", "/api/tickets?project="+idA, nil)); !ok || filepath.Base(got) != filepath.Base(pA) {
		t.Fatalf("effectiveRoot(idA) = %q,%v; want projA", got, ok)
	}
	if _, ok := effectiveRoot(httptest.NewRequest("GET", "/api/tickets?project=deadbeef0000", nil)); ok {
		t.Fatal("effectiveRoot(unknown) should be ok=false → 400")
	}
	projectRoot = home
	if got, ok := effectiveRoot(httptest.NewRequest("GET", "/api/tickets", nil)); !ok || got != home {
		t.Fatalf("effectiveRoot(absent) = %q,%v; want projectRoot", got, ok)
	}

	stats := projectStats(pA)
	if stats["ticket_count"].(int) != 3 {
		t.Fatalf("projectStats.ticket_count = %v; want 3", stats["ticket_count"])
	}
	if u, _ := stats["updated"].(string); u == "" {
		t.Fatal("projectStats.updated should be non-empty for a repo with a commit")
	}
}

func strconvItoa(i int) string { return strconv.Itoa(i) }

// TestRegistryDoesNotHTMLEscape pins that & < > are written literally (not
// \u0026 etc.) so the on-disk JSON stays byte-identical to Python's
// json.dumps(ensure_ascii=False) (t-9917 review finding: Go's default
// MarshalIndent HTML-escapes and would diverge).
func TestRegistryDoesNotHTMLEscape(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))
	proj := t.TempDir()
	os.MkdirAll(filepath.Join(proj, ".git"), 0755)
	registryAdd(proj, "a & b < c > d")
	raw, _ := os.ReadFile(registryFile())
	s := string(raw)
	if !strings.Contains(s, "a & b < c > d") {
		t.Fatalf("description must be stored with literal & < >, got:\n%s", s)
	}
	for _, bad := range []string{`\u0026`, `\u003c`, `\u003e`} {
		if strings.Contains(s, bad) {
			t.Fatalf("registry JSON must NOT HTML-escape (found %s) — breaks Python parity:\n%s", bad, s)
		}
	}
}

// TestScopedWritesTargetProject (t-8485): create/status/doc with a registered
// ?project root land in THAT project's .tickets, not the process default.
func TestScopedWritesTargetProject(t *testing.T) {
	setupTestProject(t) // sets ticketsDir = default project
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))
	B := t.TempDir()
	os.MkdirAll(filepath.Join(B, ".git"), 0755)
	os.MkdirAll(filepath.Join(B, ".tickets"), 0755)
	broot, _ := filepath.EvalSymlinks(B)

	tk := createTicket("Scoped", "task", "open", 2, "body", false, "full", false, "", nil, broot)
	id := fmt.Sprint(tk["id"])
	if _, err := os.Stat(filepath.Join(broot, ".tickets", id, "ticket.md")); err != nil {
		t.Fatalf("scoped create did not land in project B: %v", err)
	}
	if _, err := os.Stat(filepath.Join(ticketsDir, id)); err == nil {
		t.Fatal("scoped create leaked into the default project")
	}
	if !writeStatus(id, "in_progress", broot) {
		t.Fatal("scoped writeStatus returned false")
	}
	active, _ := os.ReadFile(filepath.Join(broot, ".tickets", "ACTIVE"))
	if strings.TrimSpace(string(active)) != id {
		t.Fatalf("scoped status did not write project B's ACTIVE (got %q)", strings.TrimSpace(string(active)))
	}
	if !writeDoc(id+"/plan.md", "# Plan\nx", broot) {
		t.Fatal("scoped writeDoc returned false")
	}
	if _, err := os.Stat(filepath.Join(broot, ".tickets", id, "plan.md")); err != nil {
		t.Fatalf("scoped writeDoc did not land in project B: %v", err)
	}
	if _, ok := effectiveRoot(httptest.NewRequest("GET", "/api/tickets?project=deadbeef0000", nil)); ok {
		t.Fatal("unknown project id should be ok=false (→400)")
	}
}

// TestRegisteredSkills (t-7485): parse the AGENTS.md AI-SKILLS table; byte-parity
// with server.py registered_skills (names in table order; [] when absent).
func TestRegisteredSkills(t *testing.T) {
	dir := t.TempDir()
	// no AGENTS.md → empty (non-nil) slice
	if got := registeredSkills(dir); len(got) != 0 {
		t.Fatalf("no AGENTS.md should yield no skills, got %v", got)
	}
	agents := "# X\n<!-- AI-SKILLS:BEGIN -->\n## Active canon skills\n\n" +
		"| Skill | Category | Source |\n|-------|----------|--------|\n" +
		"| sprint | dev | /x/skills/sprint/SKILL.md |\n" +
		"| context-check | dev | /x/skills/context-check/SKILL.md |\n" +
		"<!-- AI-SKILLS:END -->\n"
	if err := os.WriteFile(filepath.Join(dir, "AGENTS.md"), []byte(agents), 0644); err != nil {
		t.Fatal(err)
	}
	got := registeredSkills(dir)
	if len(got) != 2 || got[0] != "sprint" || got[1] != "context-check" {
		t.Fatalf("want [sprint context-check] in table order, got %v", got)
	}
	// registerSkill accepts only the fixed allowlist {sprint, efficiency} (t-96c3)
	if res := registerSkill(dir, "wrapup"); res["ok"] != false {
		t.Fatalf("skill outside the allowlist must be rejected, got %v", res)
	}
	if res := registerSkill(dir, "../evil"); res["ok"] != false {
		t.Fatalf("path-shaped skill must be rejected, got %v", res)
	}
}

// TestBrowseDirs (t-1b88): dirs-only listing (files excluded), home default,
// clean error on a file/nonexistent path — parity with server.py browse_dirs.
func TestBrowseDirs(t *testing.T) {
	d := t.TempDir()
	os.Mkdir(filepath.Join(d, "sub1"), 0755)
	os.Mkdir(filepath.Join(d, "sub2"), 0755)
	os.WriteFile(filepath.Join(d, "afile.txt"), []byte("x"), 0644)
	r := browseDirs(d, false)
	if r["error"] != nil {
		t.Fatalf("unexpected error: %v", r)
	}
	ents := r["entries"].([]map[string]any)
	names := []string{}
	for _, e := range ents {
		names = append(names, e["name"].(string))
	}
	if len(names) != 2 || names[0] != "sub1" || names[1] != "sub2" {
		t.Fatalf("want [sub1 sub2] dirs-only, got %v", names)
	}
	for _, n := range names {
		if n == "afile.txt" {
			t.Fatal("browseDirs must not list files")
		}
	}
	if r["parent"] == nil {
		t.Fatal("parent should be set for a non-root dir")
	}
	// home default
	if browseDirs("", false)["error"] != nil {
		t.Fatal("empty path should default to home, not error")
	}
	// a file path and a nonexistent path → clean error
	if browseDirs(filepath.Join(d, "afile.txt"), false)["error"] == nil {
		t.Fatal("a file path should return an error")
	}
	if browseDirs("/no/such/dir/xyz123", false)["error"] == nil {
		t.Fatal("a nonexistent path should return an error")
	}
}

// TestBrowseDirsHidden (t-340d): dotfolders hidden by default, shown with showHidden.
func TestBrowseDirsHidden(t *testing.T) {
	d := t.TempDir()
	os.Mkdir(filepath.Join(d, "visible"), 0755)
	os.Mkdir(filepath.Join(d, ".hiddendir"), 0755)
	names := func(res map[string]any) []string {
		out := []string{}
		for _, e := range res["entries"].([]map[string]any) {
			out = append(out, e["name"].(string))
		}
		return out
	}
	def := names(browseDirs(d, false))
	if len(def) != 1 || def[0] != "visible" {
		t.Fatalf("default should hide dotfolders, got %v", def)
	}
	all := names(browseDirs(d, true))
	if len(all) != 2 {
		t.Fatalf("showHidden should include .hiddendir, got %v", all)
	}
}

// TestRunModelIDCases (t-be1f): a board-started run's model must be a plain model id.
// The good/bad cases live in tests/fixtures/model-id-cases.json.
func TestRunModelIDCases(t *testing.T) {
	raw, err := os.ReadFile("../../../../tests/fixtures/model-id-cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases struct {
		Good []string `json:"good"`
		Bad  []string `json:"bad"`
	}
	if err := json.Unmarshal(raw, &cases); err != nil {
		t.Fatal(err)
	}
	for _, m := range cases.Bad {
		if runModelRe.MatchString(m) {
			t.Errorf("runModelRe accepted %q", m)
		}
	}
	for _, m := range cases.Good {
		if !runModelRe.MatchString(m) {
			t.Errorf("runModelRe refused %q", m)
		}
	}
	// The Skill Eval run route applies it: a bad model is refused before anything else; a good or empty one
	// passes this check (no skill_dir, so the run then stops at the folder check and nothing starts).
	root := t.TempDir()
	isModelRefusal := func(r map[string]any) bool { return strings.Contains(fmt.Sprint(r["error"]), "plain model id") }
	for _, m := range cases.Bad {
		if r := startSkillEvalRun(root, map[string]any{"confirm_cost": true, "model": m}); m != "" && !isModelRefusal(r) {
			t.Errorf("startSkillEvalRun(model %q) = %v, want a model refusal", m, r)
		}
	}
	for _, m := range append(cases.Good, "") {
		if r := startSkillEvalRun(root, map[string]any{"confirm_cost": true, "model": m}); r["ok"] != false || isModelRefusal(r) {
			t.Errorf("startSkillEvalRun(model %q) = %v, want the folder check, not a model refusal", m, r)
		}
	}
}

// t-0e8b: Upkeep is removed — no board route starts a headless agent, so its three paths answer 404.
func TestUpkeepRoutesGone(t *testing.T) {
	setupTestProject(t)
	for _, c := range []struct{ method, path, body string }{
		{"POST", "/api/upkeep/run", `{"skill":"context-check"}`},
		{"GET", "/api/upkeep/status?skill=context-check", ""},
		{"GET", "/api/upkeep/report?skill=context-check", ""},
	} {
		req := httptest.NewRequest(c.method, "http://127.0.0.1"+c.path, strings.NewReader(c.body))
		if c.method == "POST" {
			req.Header.Set("Content-Type", "application/json")
		}
		rec := httptest.NewRecorder()
		handle(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Errorf("%s %s = %d, want 404", c.method, c.path, rec.Code)
		}
	}
}

// t-b9a7: concurrent run completions must not lose or corrupt each other's state entries.
func TestSkillEvalStateSaveIsSerialized(t *testing.T) {
	root := t.TempDir()
	var wg sync.WaitGroup
	for i := 0; i < 64; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			skillEvalStateSave(root, fmt.Sprintf("/skills/s%d", i), map[string]any{"status": "done", "pad": strings.Repeat("x", 4000)})
		}(i)
	}
	wg.Wait()
	b, err := os.ReadFile(skillEvalStatePath(root))
	if err != nil {
		t.Fatal(err)
	}
	var state map[string]any
	if err := json.Unmarshal(b, &state); err != nil {
		t.Fatalf("state file corrupted: %v", err)
	}
	if len(state) != 64 {
		t.Fatalf("state has %d entries, want 64 (lost updates)", len(state))
	}
}

// t-b9a7: canon's own skills are refused even when the selected project contains canon, and an
// unverifiable canon root refuses everything (fail closed) instead of disabling that check.
func TestValidateSkillDirRefusesCanon(t *testing.T) {
	canon := canonRoot(t)
	saved := appHTML
	defer func() { appHTML = saved }()
	appHTML = filepath.Join(canon, "tools", "sprint-check-app", "app.html")
	if _, msg := validateSkillDir(filepath.Dir(canon), filepath.Join(canon, "skills", "capture")); msg != "canon's own skills are checked internally, not here" {
		t.Fatalf("canon skill: got %q", msg)
	}
	outside := t.TempDir()
	skill := filepath.Join(outside, "proj", "good")
	if err := os.MkdirAll(skill, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, msg := validateSkillDir(filepath.Join(outside, "proj"), skill); msg != "" {
		t.Fatalf("ordinary skill refused: %q", msg)
	}
	appHTML = filepath.Join(outside, "nowhere", "sprint-check-app", "app.html")
	if _, msg := validateSkillDir(filepath.Join(outside, "proj"), skill); msg != "canon's own skills are checked internally, not here" {
		t.Fatalf("unknown canon root must fail closed, got %q", msg)
	}
}

// t-b9a7: a junction (ModeIrregular, possibly with ModeDir) or a symlink is never a plain entry.
func TestPlainModeRefusesJunctionsAndLinks(t *testing.T) {
	cases := map[fs.FileMode]bool{
		0: true, fs.ModeDir: true, 0o644: true, fs.ModeDir | 0o755: true,
		fs.ModeSymlink: false, fs.ModeIrregular: false, fs.ModeDir | fs.ModeIrregular: false,
		fs.ModeDir | fs.ModeSymlink: false, fs.ModeNamedPipe: false, fs.ModeSocket: false, fs.ModeDevice: false,
	}
	for m, want := range cases {
		if got := plainMode(m); got != want {
			t.Errorf("plainMode(%v) = %v, want %v", m, got, want)
		}
	}
}

// t-d538: synced-folder detection is warn-only, but it must see Windows paths too.
func TestSyncedServiceDetectsSyncedFolders(t *testing.T) {
	cases := map[string]any{
		`/Users/a/Library/Mobile Documents/com~apple~CloudDocs/plans`: "iCloud Drive",
		`/Users/a/Library/CloudStorage/GoogleDrive-a@b.c/My Drive/x`:  "cloud storage",
		`C:\Users\a\Dropbox (Personal)\plans`:                         "Dropbox",
		`C:\Users\a\OneDrive - Acme\Designs`:                          "OneDrive",
		`G:\My Drive\roadmap`:                                         "Google Drive",
		`/Users/a/Google Drive/roadmap`:                               "Google Drive",
		`/Users/a/Developer/canon`:                                    nil,
		`C:\Users\a\projects\app`:                                     nil,
	}
	for path, want := range cases {
		if got := syncedService(path); got != want {
			t.Errorf("syncedService(%q) = %v, want %v", path, got, want)
		}
	}
}

// t-b9a7: any non-plain component between the project root and the skill refuses it (a symlink here
// stands in for a Windows junction, which EvalSymlinks no longer resolves since Go 1.23).
func TestPlainDirsBetweenRefusesLinkedComponent(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "real", "skill"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(root, "real"), filepath.Join(root, "link")); err != nil {
		t.Fatal(err)
	}
	if !plainDirsBetween(root, filepath.Join(root, "real", "skill")) {
		t.Fatal("plain path refused")
	}
	if plainDirsBetween(root, filepath.Join(root, "link", "skill")) {
		t.Fatal("a linked intermediate component was accepted")
	}
}

// t-e555: a run is done iff claude exits 0 or 1 and wrote its result file (server.py's rule);
// any other exit, a missing result, or the timeout is an error. Exit 1 ("some cases did not
// pass") was misread as a failure because the context was checked after cancel().
func TestRunSkillEvalExitCodes(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the stub claude is a bash script")
	}
	canon := canonRoot(t)
	savedHTML, savedTimeout := appHTML, skillEvalRunTimeout
	defer func() { appHTML, skillEvalRunTimeout = savedHTML, savedTimeout }()
	appHTML = filepath.Join(canon, "tools", "sprint-check-app", "app.html")

	tmp := t.TempDir()
	root := filepath.Join(tmp, "proj")
	skill := filepath.Join(root, "skills", "good")
	if err := os.MkdirAll(filepath.Dir(skill), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := exec.Command("cp", "-R", filepath.Join(canon, "tests", "fixtures", "skill-check", "good"), skill).Run(); err != nil {
		t.Fatal(err)
	}
	skill, _ = filepath.EvalSymlinks(skill)
	t.Cleanup(func() { os.RemoveAll(filepath.Join(canon, ".canon-cache", "skill-eval", skillEvalTag(root, skill))) })

	stub := filepath.Join(tmp, "claude-stub")
	script := "#!/usr/bin/env bash\nout=\"\"; while [ $# -gt 0 ]; do [ \"$1\" = --json ] && out=\"$2\"; shift; done\n" +
		"sleep \"${STUB_SLEEP:-0}\"\n" +
		"[ -z \"${STUB_LINGER:-}\" ] || (sleep 5) &\n" +
		"[ -n \"${STUB_NO_RESULT:-}\" ] || echo '{\"aggregates\":{\"casesTotal\":2,\"casesPassed\":1}}' > \"$out\"\n" +
		"exit \"${STUB_EXIT:-0}\"\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SKILL_EVAL_CLAUDE_BIN", stub)

	cases := []struct {
		name, exit, sleep, noResult, linger, want string
		timeout                                   time.Duration
	}{
		{"exit 0 with result", "0", "0", "", "", "done", time.Minute},
		{"exit 1 with result", "1", "0", "", "", "done", time.Minute},
		{"exit 2 with result", "2", "0", "", "", "error", time.Minute},
		{"exit 1 without result", "1", "0", "1", "", "error", time.Minute},
		{"past the timeout", "0", "5", "", "", "error", 300 * time.Millisecond},
		// a child still holds the output pipe after claude exits 0: Wait returns ErrWaitDelay (a
		// non-zero exit would win as ExitError instead) and the run keeps claude's own exit code
		{"exit 0 with a lingering child", "0", "0", "", "1", "done", time.Minute},
	}
	for _, c := range cases {
		t.Setenv("STUB_EXIT", c.exit)
		t.Setenv("STUB_SLEEP", c.sleep)
		t.Setenv("STUB_NO_RESULT", c.noResult)
		t.Setenv("STUB_LINGER", c.linger)
		skillEvalRunTimeout = c.timeout
		start := time.Now()
		runSkillEval(root, skill, "claude-haiku-4-5-20251001", 3.0)
		skillEvalMu.Lock()
		st := skillEvalRuns[skillEvalKey(root, skill)]
		skillEvalMu.Unlock()
		if st["status"] != c.want {
			t.Errorf("%s: status %v, want %s (output %q)", c.name, st["status"], c.want, st["output"])
		}
		if c.want == "done" {
			if sum, _ := st["summary"].(map[string]any); sum["casesPassed"] != float64(1) {
				t.Errorf("%s: summary %v, want casesPassed 1", c.name, st["summary"])
			}
		}
		if (c.name == "past the timeout" || c.linger != "") && time.Since(start) > 4*time.Second {
			t.Errorf("%s: the run was not killed at the timeout (took %v)", c.name, time.Since(start))
		}
	}
}

// t-deff: there is no idle timer, so running_build carries no timeout, even from a daemon predating the
// removal that still reports one (Admin has nothing to show for it).
func TestCockpitRunningBuildHasNoReaperTimeouts(t *testing.T) {
	for _, body := range []string{
		`{"version":"v","daemon_key":"k","uptime_secs":2,"debug_enabled":true,"idle_timeout_secs":300,"idle_timeout_main_secs":1800}`,
		`{"version":"v","daemon_key":"k","uptime_secs":2,"debug_enabled":false}`,
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, body) }))
		got := cockpitRunningBuild(strings.TrimPrefix(srv.URL, "http://"))
		srv.Close()
		raw, _ := json.Marshal(got)
		var m map[string]any
		json.Unmarshal(raw, &m)
		_, idle := m["idle_timeout_secs"]
		_, idleMain := m["idle_timeout_main_secs"]
		if idle || idleMain || m["version"] != "v" {
			t.Errorf("running_build for %s = %v", body, m)
		}
	}
}

// t-4487: running_build carries the daemon's build stamp (`commit`) so Help > Versions can show `0.3.0 (0e2fd866)`;
// "" for a daemon that sends none, a non-string, null, odd text or an oversized value. Mirrors tests/canon.sh for server.py.
func TestCockpitRunningBuildPassesCommit(t *testing.T) {
	long := strings.Repeat("é", 100)
	longAlnum := strings.Repeat("a", 100)
	for _, c := range []struct{ body, want string }{
		{`{"version":"0.3.0","commit":"0e2fd866"}`, "0e2fd866"},
		{`{"version":"0.3.0"}`, ""},
		{`{"version":"0.3.0","commit":null}`, ""},
		{`{"version":"0.3.0","commit":12345}`, ""},
		{`{"version":"0.3.0","commit":["a"]}`, ""},
		{`{"version":"0.3.0","commit":{"x":1}}`, ""},
		{`{"version":"0.3.0","commit":"` + long + `"}`, ""},
		{`{"version":"0.3.0","commit":"` + longAlnum + `"}`, ""},
		{`{"version":"0.3.0","commit":"` + strings.Repeat("a", 64) + `"}`, strings.Repeat("a", 64)},
		{`{"version":"0.3.0","commit":"\ud800ab"}`, ""},
		{`{"version":"0.3.0","commit":"a b"}`, ""},
		{`{"version":"0.3.0","commit":"<b>x</b>"}`, ""},
		{`{"version":"dev","commit":"dev"}`, "dev"},
	} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, c.body) }))
		got := cockpitRunningBuild(strings.TrimPrefix(srv.URL, "http://"))
		srv.Close()
		if got == nil || got["commit"] != c.want || (got["version"] != "0.3.0" && got["version"] != "dev") {
			t.Errorf("running_build for %.60s = %v, want commit %.20q", c.body, got, c.want)
		}
	}
}

// t-5df2: Admin > Model Tiers edits go to the Cockpit data dir; the tracked seed is read-only.
func TestModelTiersSavesToDataDirNotSeed(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(dir, "home"))
	seed := filepath.Join(dir, "model-tiers.json")
	seedBody := `{"defaults":{"evaluator":{"claude":"seed-model"}},"models":{"anthropic":[{"id":"seed-model"}]}}`
	if err := os.WriteFile(seed, []byte(seedBody), 0o644); err != nil {
		t.Fatal(err)
	}
	old := modelTiersPath
	modelTiersPath = seed
	defer func() { modelTiersPath = old }()
	defaultOf := func() any {
		return loadModelTiers()["defaults"].(map[string]any)["evaluator"].(map[string]any)["claude"]
	}

	if got := defaultOf(); got != "seed-model" {
		t.Fatalf("with no data-dir copy want the seed, got %v", got)
	}
	edited := map[string]any{
		"defaults": map[string]any{"evaluator": map[string]any{"claude": "edited-model"}},
		"models":   map[string]any{"anthropic": []any{map[string]any{"id": "edited-model"}}},
	}
	if res := saveModelTiers(edited); res["ok"] != true {
		t.Fatalf("valid save refused: %v", res)
	}
	if got := defaultOf(); got != "edited-model" {
		t.Fatalf("want the data-dir copy, got %v", got)
	}
	if b, _ := os.ReadFile(seed); string(b) != seedBody {
		t.Fatalf("seed was modified: %s", b)
	}
	userFile := modelTiersUserFile()
	before, _ := os.ReadFile(userFile)
	for _, bad := range []map[string]any{
		{"models": "x", "defaults": map[string]any{}},
		{"reset": "yes"},
		{"reset": false},
		{"reset": true, "x": 1},
		{"models": map[string]any{"anthropic": []any{map[string]any{"id": "../x"}}}, "defaults": map[string]any{}},
	} {
		if res := saveModelTiers(bad); res["ok"] == true {
			t.Fatalf("payload %v should be refused", bad)
		}
		if after, _ := os.ReadFile(userFile); string(after) != string(before) {
			t.Fatalf("refused payload %v changed the data-dir copy", bad)
		}
	}
	for i := 0; i < 2; i++ { // second reset: nothing to remove, still ok
		if res := saveModelTiers(map[string]any{"reset": true}); res["ok"] != true {
			t.Fatalf("reset %d failed: %v", i, res)
		}
	}
	if _, err := os.Stat(userFile); !os.IsNotExist(err) {
		t.Fatalf("reset left the data-dir copy (err %v)", err)
	}
	if got := defaultOf(); got != "seed-model" {
		t.Fatalf("after reset want the seed, got %v", got)
	}
}

// t-9b2d: GET /static/<name> serves only a flat css/js name whose real file is static/<name>.
func TestServeStatic(t *testing.T) {
	root := setupTestProject(t)
	app := filepath.Join(root, "tools", "sprint-check-app")
	writeFile(t, filepath.Join(app, "app.html"), "<html>secret-app</html>")
	writeFile(t, filepath.Join(app, "static", "board-a.css"), "body{color:red}")
	writeFile(t, filepath.Join(app, "static", "editor.js"), "export const x = 1;")
	writeFile(t, filepath.Join(app, "static", "page.html"), "secret-html")
	writeFile(t, filepath.Join(app, "static", "sub", "x.css"), "secret-sub")
	writeFile(t, filepath.Join(app, "static", "notes.txt"), "secret-txt")
	if err := os.Symlink(filepath.Join(app, "app.html"), filepath.Join(app, "static", "out.css")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(app, "static", "notes.txt"), filepath.Join(app, "static", "in.css")); err != nil {
		t.Fatal(err)
	}
	get := func(target, host string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("GET", "http://127.0.0.1"+target, nil)
		if host != "" {
			req.Host = host
		}
		rec := httptest.NewRecorder()
		handle(rec, req)
		return rec
	}
	for _, c := range []struct{ target, ctype, body string }{
		{"/static/board-a.css", "text/css; charset=utf-8", "body{color:red}"},
		{"/static/editor.js", "text/javascript; charset=utf-8", "export const x = 1;"},
	} {
		rec := get(c.target, "")
		if rec.Code != 200 || rec.Header().Get("Content-Type") != c.ctype || rec.Body.String() != c.body {
			t.Fatalf("%s: code=%d type=%q body=%q", c.target, rec.Code, rec.Header().Get("Content-Type"), rec.Body.String())
		}
		if rec.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("%s: Cache-Control = %q, want no-store", c.target, rec.Header().Get("Cache-Control"))
		}
	}
	for _, target := range []string{
		"/static/../app.html", "/static/%2e%2e/app.html", "/static/..%2fapp.html", "/static/%2e%2e%2fserver.py",
		"/static/sub/x.css", "/static/BOARD-A.CSS", "/static/board-a.CSS", "/static/page.html", "/static/.css",
		"/static/board-a.css%00", "/static/..%5capp.html", "/static/out.css", "/static/in.css", "/static/notes.txt",
		"/static/missing.css", "/static/",
	} {
		rec := get(target, "")
		if rec.Code == 200 || strings.Contains(rec.Body.String(), "secret") {
			t.Fatalf("%s: code=%d body=%q, want a refusal", target, rec.Code, rec.Body.String())
		}
	}
	if rec := get("/static/board-a.css", "evil.example"); rec.Code != http.StatusForbidden {
		t.Fatalf("bad Host: code=%d, want 403", rec.Code)
	}
}

// t-718b: a new merge job must not keep the previous job's command handle: a stop sent before the new process
// registers would otherwise signal the finished one and be lost. startMergeRun clears it before the job starts.
func TestStartMergeRunDropsPreviousCmd(t *testing.T) {
	dir := t.TempDir()
	stub := filepath.Join(dir, "tkt")
	if err := os.WriteFile(stub, []byte("#!/bin/sh\nsleep 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TKT_BIN", stub)
	key := mergeKey{dir, "t-ab12"}
	old := &exec.Cmd{}
	mergeRunsMu.Lock()
	mergeCmds[key] = old
	mergeRuns[key] = map[string]any{"status": "done", "output": "", "exit_code": 0}
	mergeRunsMu.Unlock()
	startMergeRun(dir, "t-ab12", nil)
	mergeRunsMu.Lock()
	got := mergeCmds[key]
	mergeRunsMu.Unlock()
	if got == old {
		t.Fatalf("startMergeRun kept the previous job's command handle")
	}
	stopMergeRun(dir, "t-ab12")
}

// t-1699: a regex compiled inside a function runs on every request or ticket line; only section()'s per-heading cache may compile.
func TestNoRegexCompileInFuncs(t *testing.T) {
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, "main.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	for _, d := range f.Decls {
		fn, ok := d.(*ast.FuncDecl)
		if !ok || fn.Body == nil || fn.Name.Name == "headingLineRe" {
			continue
		}
		ast.Inspect(fn.Body, func(n ast.Node) bool {
			call, ok := n.(*ast.CallExpr)
			if !ok {
				return true
			}
			sel, ok := call.Fun.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			if pkg, ok := sel.X.(*ast.Ident); ok && pkg.Name == "regexp" && strings.Contains(sel.Sel.Name, "Compile") {
				t.Errorf("%s: regexp.%s inside func %s: hoist it to a package-level var", fset.Position(call.Pos()), sel.Sel.Name, fn.Name.Name)
			}
			return true
		})
	}
}

// t-1699: the pre-cache section(), kept to prove the cached one returns the same text.
func oldSection(text, heading string) string {
	var out []string
	active := false
	for _, line := range strings.Split(text, "\n") {
		if regexp.MustCompile(`^##\s+` + regexp.QuoteMeta(heading) + `\s*$`).MatchString(line) {
			active = true
			continue
		}
		if active && strings.HasPrefix(line, "## ") {
			break
		}
		if active {
			out = append(out, line)
		}
	}
	return strings.Join(out, "\n")
}

func TestSectionMatchesOld(t *testing.T) {
	texts := []string{
		"# T\n## Criteria\n- [x] a\n## Test Plan\n- [ ] b\n",
		"## Criteria  \n- [ ] trailing spaces\n##\tTest Plan\t\n- [x] tab\n",
		"## Criteria\r\n- [ ] crlf\r\n## Sign-off\r\n- [x] ok\r\n",
		"##Criteria\n- no space after ##\n## Criteria extra\n- longer heading\n",
		"## a.b*c (x)\nmeta\n## Approach\n\n<!-- c -->\nbody\n",
		"", "## Wrapup Gates\n| g | ran |\n### sub\nstill in\n## Next\n",
		"text ## Criteria\n- [ ] mid-line heading is not a heading\n## Criteria\n- [x] real\n",
	}
	headings := []string{"Criteria", "Test Plan", "Sign-off", "Approach", "Wrapup Gates", "a.b*c (x)", "Criteria extra", "Missing"}
	for _, txt := range texts {
		for _, h := range headings {
			for i := 0; i < 2; i++ { // second pass reads the cached regex
				if got, want := section(txt, h), oldSection(txt, h); got != want {
					t.Errorf("section(%q, %q) = %q, want %q", txt, h, got, want)
				}
			}
		}
	}
}

// t-1699: go test -bench BenchmarkParseTicket -benchmem -run '^$' ./internal/board   # in tools/canon-go
func BenchmarkParseTicket(b *testing.B) {
	dir := b.TempDir()
	td := filepath.Join(dir, "t-abcd")
	if err := os.MkdirAll(td, 0o755); err != nil {
		b.Fatal(err)
	}
	for name, body := range map[string]string{
		"ticket.md":     "---\nid: t-abcd\nstatus: in_progress\ntype: task\npriority: 1\n---\n# A ticket\n\nBody.\n",
		"acceptance.md": "# Acceptance\n\n## Criteria\n" + strings.Repeat("- [x] C criterion text\n", 8) + "\n## Test Plan\n" + strings.Repeat("- [ ] T step\n", 8) + "\n## QA\n- [ ] Tested locally\n\n## Wrapup Gates\n| g | ran | (model: sonnet) |\n",
		"plan.md":       "# Plan\n\n## Sign-off\n- [x] Plan approved\n\n## Approach\n" + strings.Repeat("Step line.\n", 20) + "\n## Files\n- a.go\n",
	} {
		if err := os.WriteFile(filepath.Join(td, name), []byte(body), 0o644); err != nil {
			b.Fatal(err)
		}
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := parseTicket(filepath.Join(td, "ticket.md")); err != nil {
			b.Fatal(err)
		}
	}
}

// t-1699: the parsed-ticket cache must never show a stale card after any input of parseTicket changes.
func cacheTicket(t *testing.T, root, id string) ticket {
	t.Helper()
	for _, tk := range loadTickets(root) {
		if tk["id"] == id {
			return tk
		}
	}
	return nil
}

func bumpMtime(t *testing.T, path string, by time.Duration) {
	t.Helper()
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(path, st.ModTime().Add(by), st.ModTime().Add(by)); err != nil {
		t.Fatal(err)
	}
}

// t-be64: an Emacs lock symlink (`.#plan.md`) and autosave (`#plan.md#`) beside the docs are not doc tabs.
func TestTicketFolderIgnoresEditorTempFiles(t *testing.T) {
	root := setupTestProject(t)
	dir := filepath.Join(ticketsDir, "t-e1a0")
	writeFile(t, filepath.Join(dir, "ticket.md"), "---\nid: t-e1a0\nstatus: open\ntype: task\n---\n# Title\n")
	writeFile(t, filepath.Join(dir, "plan.md"), "## Approach\nx\n")
	writeFile(t, filepath.Join(dir, "#plan.md#"), "autosave\n")
	if err := os.Symlink("user@host.1953:1793055567", filepath.Join(dir, ".#plan.md")); err != nil {
		t.Fatal(err)
	}
	tk := cacheTicket(t, root, "t-e1a0")
	docs, _ := tk["docs"].([]docInfo)
	if len(docs) != 1 || docs[0].File != "t-e1a0/plan.md" {
		t.Fatalf("docs = %v, want only plan.md", docs)
	}
}

func TestTicketCacheSeesEdits(t *testing.T) {
	root := setupTestProject(t)
	dir := filepath.Join(ticketsDir, "t-c1a1")
	tm := filepath.Join(dir, "ticket.md")
	writeFile(t, tm, "---\nid: t-c1a1\nstatus: open\ntype: task\n---\n# Title one\n")
	writeFile(t, filepath.Join(dir, "acceptance.md"), "## Criteria\n- [ ] a\n## Test Plan\n- [ ] b\n")
	writeFile(t, filepath.Join(dir, "plan.md"), "## Sign-off\n- [ ] Plan approved\n## Approach\nx\n")
	if tk := cacheTicket(t, root, "t-c1a1"); tk["status"] != "open" || tk["plan_approved"] != false || tk["acceptance_unchecked"] != true {
		t.Fatalf("initial load: %v", tk)
	}
	// t-be64: the card's "N to check" counts the unchecked boxes of acceptance.md and plan.md (2 + 1)
	if tk := cacheTicket(t, root, "t-c1a1"); tk["unchecked_count"] != 3 {
		t.Fatalf("unchecked_count = %v, want 3", tk["unchecked_count"])
	}
	writeFile(t, tm, "---\nid: t-c1a1\nstatus: in_progress\ntype: task\n---\n# Title one\n")
	if tk := cacheTicket(t, root, "t-c1a1"); tk["status"] != "in_progress" {
		t.Fatalf("ticket.md edit not seen: %v", tk["status"])
	}
	writeFile(t, filepath.Join(dir, "acceptance.md"), "## Criteria\n- [x] a\n## Test Plan\n- [x] b\n")
	bumpMtime(t, filepath.Join(dir, "acceptance.md"), 2*time.Second) // same size: do not rely on two writes landing on different clock ticks
	if tk := cacheTicket(t, root, "t-c1a1"); tk["acceptance_unchecked"] != false || tk["acceptance_has_items"] != true {
		t.Fatalf("acceptance.md edit not seen: %v %v", tk["acceptance_unchecked"], tk["acceptance_has_items"])
	}
	writeFile(t, filepath.Join(dir, "plan.md"), "## Sign-off\n- [x] Plan approved\n## Approach\nx\n")
	bumpMtime(t, filepath.Join(dir, "plan.md"), 2*time.Second)
	if tk := cacheTicket(t, root, "t-c1a1"); tk["plan_approved"] != true {
		t.Fatalf("plan.md edit not seen: %v", tk["plan_approved"])
	}
	writeFile(t, filepath.Join(dir, "notes.md"), "n\n")
	if tk := cacheTicket(t, root, "t-c1a1"); !strings.Contains(fmt.Sprint(tk["docs"]), "notes.md") {
		t.Fatalf("added doc not listed: %v", tk["docs"])
	}
	if err := os.Remove(filepath.Join(dir, "plan.md")); err != nil {
		t.Fatal(err)
	}
	if tk := cacheTicket(t, root, "t-c1a1"); tk["plan_approved"] != nil {
		t.Fatalf("removed plan.md still read: %v", tk["plan_approved"])
	}
	// same size, new content: the mtime alone must invalidate
	writeFile(t, tm, "---\nid: t-c1a1\nstatus: in_progress\ntype: task\n---\n# Title two\n")
	bumpMtime(t, tm, 2*time.Second)
	if tk := cacheTicket(t, root, "t-c1a1"); tk["title"] != "Title two" {
		t.Fatalf("same-size edit not seen: %v", tk["title"])
	}
	if err := os.RemoveAll(dir); err != nil {
		t.Fatal(err)
	}
	if tk := cacheTicket(t, root, "t-c1a1"); tk != nil {
		t.Fatalf("deleted ticket still listed: %v", tk)
	}
	if _, hit := ticketCache.Load(tm); hit {
		t.Fatal("deleted ticket's cache entry was not evicted")
	}
	// every deleted ticket is evicted, not only the first one the scan meets
	var gone []string
	for _, id := range []string{"t-c1b1", "t-c1b2", "t-c1b3"} {
		p := filepath.Join(ticketsDir, id, "ticket.md")
		writeFile(t, p, "---\nid: "+id+"\nstatus: open\n---\n# E\n")
		gone = append(gone, p)
	}
	cacheTicket(t, root, "t-c1b1")
	for _, p := range gone {
		if err := os.RemoveAll(filepath.Dir(p)); err != nil {
			t.Fatal(err)
		}
	}
	cacheTicket(t, root, "t-c1b1")
	for _, p := range gone {
		if _, hit := ticketCache.Load(p); hit {
			t.Fatalf("deleted ticket %s was not evicted", p)
		}
	}
}

// A ticket that stats but cannot be read is skipped, never listed as an empty ticket, and is read again once readable.
func TestTicketCacheUnreadableTicket(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("needs a mode-0000 file to be unreadable: not on Windows, not as root")
	}
	root := setupTestProject(t)
	tm := filepath.Join(ticketsDir, "t-c3c3", "ticket.md")
	writeFile(t, tm, "---\nid: t-c3c3\nstatus: open\n---\n# Readable\n")
	if tk := cacheTicket(t, root, "t-c3c3"); tk == nil {
		t.Fatal("ticket not listed while readable")
	}
	writeFile(t, tm, "---\nid: t-c3c3\nstatus: open\n---\n# Locked out\n")
	if err := os.Chmod(tm, 0); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(tm, 0o644)
	for _, tk := range loadTickets(root) {
		if tk == nil || tk["id"] == "t-c3c3" {
			t.Fatalf("an unreadable ticket was listed: %v", tk)
		}
	}
	if err := os.Chmod(tm, 0o644); err != nil {
		t.Fatal(err)
	}
	if tk := cacheTicket(t, root, "t-c3c3"); tk == nil || tk["title"] != "Locked out" {
		t.Fatalf("ticket not read again once readable: %v", tk)
	}
}

// The cache is used at all (a pure re-parse would pass TestTicketCacheSeesEdits too), and a caller's edits never reach it.
func TestTicketCacheReusesAndCopies(t *testing.T) {
	root := setupTestProject(t)
	tm := filepath.Join(ticketsDir, "t-c2b2", "ticket.md")
	writeFile(t, tm, "---\nid: t-c2b2\nstatus: open\n---\n# Kept\n")
	first := cacheTicket(t, root, "t-c2b2") // a miss: parsed and stored
	first["status"], first["injected"] = "hacked", true
	hit := cacheTicket(t, root, "t-c2b2") // a hit
	if hit["status"] != "open" || hit["injected"] != nil {
		t.Fatalf("a caller's edit of a fresh parse reached the cache: %v", hit)
	}
	hit["status"] = "hacked-again"
	if tk := cacheTicket(t, root, "t-c2b2"); tk["status"] != "open" {
		t.Fatalf("a caller's edit of a cache hit reached the cache: %v", tk["status"])
	}
	// a size change alone (mtime restored) must invalidate
	st0, _ := os.Stat(tm)
	writeFile(t, tm, "---\nid: t-c2b2\nstatus: open\n---\n# Kept longer\n")
	if err := os.Chtimes(tm, st0.ModTime(), st0.ModTime()); err != nil {
		t.Fatal(err)
	}
	if tk := cacheTicket(t, root, "t-c2b2"); tk["title"] != "Kept longer" {
		t.Fatalf("size-only change not seen: %v", tk["title"])
	}
	writeFile(t, tm, "---\nid: t-c2b2\nstatus: open\n---\n# Kept\n")
	st, _ := os.Stat(tm)
	writeFile(t, tm, "---\nid: t-c2b2\nstatus: open\n---\n# Kxpt\n") // same size
	if err := os.Chtimes(tm, st.ModTime(), st.ModTime()); err != nil {
		t.Fatal(err)
	}
	bumpMtime(t, filepath.Dir(tm), 3*time.Second) // ticket.md's mtime and size are restored; only the folder moved
	if tk := cacheTicket(t, root, "t-c2b2"); tk["title"] != "Kxpt" {
		t.Fatalf("folder mtime change did not invalidate: %v", tk["title"])
	}
	// now nothing moves: a content change hidden behind identical mtime+size is served from the cache (documented limit)
	st, _ = os.Stat(tm)
	dst, _ := os.Stat(filepath.Dir(tm))
	writeFile(t, tm, "---\nid: t-c2b2\nstatus: open\n---\n# Kzzt\n")
	_ = os.Chtimes(tm, st.ModTime(), st.ModTime())
	_ = os.Chtimes(filepath.Dir(tm), dst.ModTime(), dst.ModTime())
	if tk := cacheTicket(t, root, "t-c2b2"); tk["title"] != "Kxpt" {
		t.Fatalf("unchanged stat key re-parsed (no cache in use?): %v", tk["title"])
	}
}

func TestTicketCacheConcurrentLoads(t *testing.T) {
	root := setupTestProject(t)
	for i := 0; i < 20; i++ {
		writeFile(t, filepath.Join(ticketsDir, fmt.Sprintf("t-r%03d", i), "ticket.md"), fmt.Sprintf("---\nid: t-r%03d\nstatus: open\n---\n# R\n", i))
	}
	var wg sync.WaitGroup
	for g := 0; g < 8; g++ {
		wg.Add(1)
		go func(g int) {
			defer wg.Done()
			for i := 0; i < 30; i++ {
				if g == 0 {
					writeFile(t, filepath.Join(ticketsDir, fmt.Sprintf("t-r%03d", i%20), "ticket.md"), fmt.Sprintf("---\nid: t-r%03d\nstatus: in_progress\n---\n# R%d\n", i%20, i))
				}
				for _, tk := range loadTickets(root) {
					tk["type_outcome"] = g // callers write keys; must not race with other loads
				}
			}
		}(g)
	}
	wg.Wait()
	if n := len(loadTickets(root)); n != 20 {
		t.Fatalf("want 20 tickets, got %d", n)
	}
}

// t-1699: go test -bench BenchmarkLoadTickets -benchmem -run '^$' ./internal/board   # in tools/canon-go
func BenchmarkLoadTickets(b *testing.B) {
	root := b.TempDir()
	projectRoot, ticketsDir = root, filepath.Join(root, ".tickets")
	for i := 0; i < 200; i++ {
		d := filepath.Join(ticketsDir, fmt.Sprintf("t-%04x", i))
		_ = os.MkdirAll(d, 0o755)
		_ = os.WriteFile(filepath.Join(d, "ticket.md"), []byte(fmt.Sprintf("---\nid: t-%04x\nstatus: closed\ntype: task\n---\n# T\n\nBody.\n", i)), 0o644)
		_ = os.WriteFile(filepath.Join(d, "acceptance.md"), []byte("## Criteria\n"+strings.Repeat("- [x] c\n", 8)+"## Test Plan\n- [x] t\n## Wrapup Gates\n| g | (model: sonnet) |\n"), 0o644)
		_ = os.WriteFile(filepath.Join(d, "plan.md"), []byte("## Sign-off\n- [x] ok\n## Approach\n"+strings.Repeat("Step.\n", 20)), 0o644)
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if n := len(loadTickets(root)); n != 200 {
			b.Fatal(n)
		}
	}
}

// t-15d8 (ported from board-branch-divergence.sh's server.py case): the divergence scan reads a worktree ticket
// only through plain folders; a linked ticket folder, ticket.md or .tickets is refused.
func TestScanTicketSafeRefusesLinks(t *testing.T) {
	base := t.TempDir()
	elsewhere := filepath.Join(base, "elsewhere")
	if err := os.MkdirAll(filepath.Join(elsewhere, "t-zzzz"), 0o755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(elsewhere, "t-zzzz", "ticket.md"), []byte("status: open\n"), 0o644)
	mk := func(wt string) string {
		p := filepath.Join(base, wt)
		os.MkdirAll(filepath.Join(p, ".tickets"), 0o755)
		return p
	}
	plain := mk("plain")
	os.MkdirAll(filepath.Join(plain, ".tickets", "t-aaaa"), 0o755)
	os.WriteFile(filepath.Join(plain, ".tickets", "t-aaaa", "ticket.md"), []byte("status: open\n"), 0o644)
	if !scanTicketSafe(plain, "t-aaaa") {
		t.Fatal("a plain worktree ticket must be readable")
	}
	dirLink := mk("dirlink")
	if err := os.Symlink(filepath.Join(elsewhere, "t-zzzz"), filepath.Join(dirLink, ".tickets", "t-aaaa")); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	fileLink := mk("filelink")
	os.MkdirAll(filepath.Join(fileLink, ".tickets", "t-aaaa"), 0o755)
	os.Symlink(filepath.Join(elsewhere, "t-zzzz", "ticket.md"), filepath.Join(fileLink, ".tickets", "t-aaaa", "ticket.md"))
	treeLink := filepath.Join(base, "treelink")
	os.MkdirAll(treeLink, 0o755)
	os.Symlink(filepath.Join(plain, ".tickets"), filepath.Join(treeLink, ".tickets"))
	for wt, what := range map[string]string{dirLink: "ticket folder", fileLink: "ticket.md", treeLink: ".tickets"} {
		if scanTicketSafe(wt, "t-aaaa") {
			t.Errorf("a linked %s must be refused", what)
		}
	}
}

// t-bdb0: the daemon is this binary itself (`canon-go daemon`); COCKPIT_DAEMON_BIN still wins (tests point it at a stub or at
// no file). Protects ensureCockpit's launch path.
func TestResolveCockpitDaemonIsSelfUnlessOverridden(t *testing.T) {
	t.Setenv("COCKPIT_DAEMON_BIN", "")
	self, _ := os.Executable()
	if got := resolveCockpitDaemon(); got != self {
		t.Fatalf("no override: got %s, want this binary %s", got, self)
	}
	t.Setenv("COCKPIT_DAEMON_BIN", "/tmp/stub-daemon")
	if got := resolveCockpitDaemon(); got != "/tmp/stub-daemon" {
		t.Fatalf("override must win, got %s", got)
	}
}

// t-03bd: the daemon the board spawns learns the board's own port, so it sends a session's token only to a page from this board.
// Protects ensureCockpit's launch path.
func TestCockpitDaemonEnvCarriesTheBoardPort(t *testing.T) {
	oldRoot, oldSprint, oldPort := projectRoot, cockpitSprintBin, boardPort
	t.Cleanup(func() { projectRoot, cockpitSprintBin, boardPort = oldRoot, oldSprint, oldPort })
	projectRoot, cockpitSprintBin, boardPort = "/p", "/bin/sprint", 8899
	env := cockpitDaemonEnv([]string{"A=1"}, "/state")
	for _, want := range []string{"A=1", "COCKPIT_STATE_DIR=/state", "COCKPIT_PROJECT_ROOT=/p", "COCKPIT_SPRINT_BIN=/bin/sprint", "COCKPIT_BOARD_PORT=8899"} {
		found := false
		for _, e := range env {
			found = found || e == want
		}
		if !found {
			t.Errorf("env lacks %s: %v", want, env)
		}
	}
	boardPort = 0
	for _, e := range cockpitDaemonEnv(nil, "/state") {
		if strings.HasPrefix(e, "COCKPIT_BOARD_PORT=") {
			t.Errorf("no board port known, yet env has %s", e)
		}
	}
}

// t-bdb0: the stale banner compares the running daemon's source key with the daemonKey compiled into this board, never the
// binary's mtime (board and daemon are one file now, so every board release moves it). A board-only release keeps the
// daemon key: not stale. A daemon-source change, or a daemon predating the key, is stale. An unstamped dev board flags nothing
// that answers. Protects /api/cockpit's stale flag (the Cockpit's "out of date" banner and its Restart).
func TestCockpitBuildStatusByDaemonKey(t *testing.T) {
	const k1, k2 = "1111111111111111111111111111111111111111", "2222222222222222222222222222222222222222"
	old := daemonKey
	t.Cleanup(func() { daemonKey = old })
	for _, c := range []struct {
		own, body string
		stale     bool
	}{
		{k1, `{"version":"v","daemon_key":"` + k1 + `"}`, false},       // same daemon sources (a board-only release)
		{k1, `{"version":"v","daemon_key":"` + k2 + `"}`, true},        // the daemon's sources changed
		{k1, `{"version":"v","exe_mtime":1700000000}`, true},           // a daemon from before the key
		{k1, `{"version":"v","daemon_key":"<b>` + k1 + `</b>"}`, true}, // odd text is no key
		{"", `{"version":"v","daemon_key":"` + k2 + `"}`, false},       // unstamped dev board
		{"", `{"version":"v"}`, false},
	} {
		daemonKey = c.own
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, c.body) }))
		got := cockpitBuildStatus(strings.TrimPrefix(srv.URL, "http://"))
		srv.Close()
		if got["stale"] != c.stale {
			t.Errorf("own key %q, daemon %s: stale = %v, want %v", c.own, c.body, got["stale"], c.stale)
		}
		if lb, _ := got["latest_build"].(map[string]any); lb["daemon_key"] != c.own {
			t.Errorf("latest_build = %v, want daemon_key %q", got["latest_build"], c.own)
		}
	}
	// No JSON /version at all: stale whatever the board's key.
	daemonKey = ""
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "ok") }))
	defer srv.Close()
	if got := cockpitBuildStatus(strings.TrimPrefix(srv.URL, "http://")); got["stale"] != true {
		t.Errorf("a daemon with no JSON /version: stale = %v, want true", got["stale"])
	}
}

// t-15d8 (ported from tests/sprint-check-skill-eval.sh's Python case): the Skill Eval busy guard is keyed by the
// resolved project root, so a symlinked spelling of the same project cannot start a second run.
func TestSkillEvalKeyResolvesSymlinkedRoot(t *testing.T) {
	proj := filepath.Join(t.TempDir(), "proj")
	os.MkdirAll(proj, 0o755)
	link := filepath.Join(t.TempDir(), "projlink")
	if err := os.Symlink(proj, link); err != nil {
		t.Skip("symlinks unavailable:", err)
	}
	if a, b := skillEvalKey(proj, "/s/good"), skillEvalKey(link, "/s/good"); a != b {
		t.Fatalf("a symlinked project root gave another busy key: %q vs %q", a, b)
	}
}

// t-15d8 (ported from tests/registry.sh, which drove the Python board's registry): a project's name is its folder's
// basename, and deregistering is registry-only, never touching the project folder.
func TestRegistryNameIsBasenameAndRemoveKeepsDir(t *testing.T) {
	t.Setenv("CANON_HOME", filepath.Join(t.TempDir(), ".canon"))
	proj := filepath.Join(t.TempDir(), "myproj")
	os.MkdirAll(filepath.Join(proj, ".git"), 0o755)
	res := registryAdd(proj, "my project")
	p, ok := res["project"].(registryProject)
	if !ok || p.Name != "myproj" {
		t.Fatalf("name should be the folder's basename, got %v", res)
	}
	if r := registryRemove(p.ID); r["removed"] != true {
		t.Fatalf("remove: %v", r)
	}
	if fi, err := os.Stat(filepath.Join(proj, ".git")); err != nil || !fi.IsDir() {
		t.Fatal("deregister must not touch the project folder")
	}
}

// canonRoot is the repo root above this package (tools/canon-go/internal/board, t-8020); it fails the test when the
// folder there is not canon, so a wrong depth cannot pass by accident.
func canonRoot(t *testing.T) string {
	t.Helper()
	wd, _ := os.Getwd()
	root := filepath.Join(wd, "..", "..", "..", "..")
	if _, err := os.Stat(filepath.Join(root, "tools", "skills.sh")); err != nil {
		t.Fatalf("%s is not the canon root: %v", root, err)
	}
	return filepath.Clean(root)
}

// Protects the board's project finder on a Windows first run (t-5738): a stray .tickets in the home folder must not become the project of
// every folder under home; a real .tickets or .git still wins, and home itself falls through to itself (the folder guard refuses it).
func TestFindProjectRootSkipsAStrayHomeTickets(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	mk := func(p string) string {
		d := filepath.Join(home, p)
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
		return d
	}
	mk(".tickets")
	docs := mk("Documents")
	proj := mk("Documents/app/.tickets")
	repo := mk("repo/.git")
	if got := findProjectRoot(docs); got != docs {
		t.Errorf("a folder under a stray home .tickets: got %q, want itself %q", got, docs)
	}
	if got := findProjectRoot(filepath.Dir(proj)); got != filepath.Dir(proj) {
		t.Errorf("a folder with its own .tickets: got %q", got)
	}
	if got := findProjectRoot(filepath.Join(home, "repo")); got != filepath.Dir(repo) {
		t.Errorf("a repository under home: got %q", got)
	}
	if got := findProjectRoot(home); got != home {
		t.Errorf("home itself: got %q, want %q", got, home)
	}
}

// Protects the board's first line on start (t-dec4): a Windows user saw "Canon Cockpit dev" because release builds leave the build
// variable at "dev"; the line must name the installed VERSION.
func TestStartupBannerNamesTheInstalledVersion(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "VERSION"), []byte("9.8.7\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	oldTools, oldVersion, oldCommit, oldProject := toolsDir, version, commit, projectRoot
	defer func() { toolsDir, version, commit, projectRoot = oldTools, oldVersion, oldCommit, oldProject }()
	toolsDir, version, commit, projectRoot = filepath.Join(root, "tools"), "dev", "dev", filepath.Join(root, "proj")
	want := "Canon Cockpit 9.8.7  listening on 127.0.0.1:8899  (project: proj)"
	if got := startupBanner("127.0.0.1:8899"); got != want {
		t.Errorf("banner = %q, want %q", got, want)
	}
	commit = "2ea377f7ed96"
	if got := startupBanner("127.0.0.1:8899"); !strings.Contains(got, "9.8.7 (2ea377f7ed96)") {
		t.Errorf("a stamped commit is not shown: %q", got)
	}
}

// t-dec4: a folder under home is its own project, so the walk stops at home: a .tickets in the folder ABOVE home (C:\Users, /Users) never
// becomes its project, and home itself, started in, is a project with its own .tickets.
func TestFindProjectRootStopsAtHome(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, ".tickets"), filepath.Join(home, "sub")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	if got := findProjectRoot(filepath.Join(home, "sub")); got != filepath.Join(home, "sub") {
		t.Errorf("a folder under home with a .tickets above home: got %q", got)
	}
	if got := findProjectRoot(home); got != home {
		t.Errorf("home itself: got %q", got)
	}
}

// t-dec4: started IN home with no .tickets of its own, a .tickets above home must not be adopted (home is the project); and a dotfiles
// repository (.git) in home must not take over the folders under home either.
func TestFindProjectRootHomeIsTheProjectAndNothingAboveIt(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, "sub"), filepath.Join(home, ".git")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	if got := findProjectRoot(home); got != home {
		t.Errorf("started in home: got %q, want home %q", got, home)
	}
	if got := findProjectRoot(filepath.Join(home, "sub")); got != filepath.Join(home, "sub") {
		t.Errorf("a folder under a home that is a dotfiles repository: got %q", got)
	}
}

// t-dec4: started IN a home that has neither a .git nor a .tickets, with a .tickets above it: home is the project, nothing above is adopted.
// (The sibling tests give home a .git or a .tickets, which would mask a regression here.)
func TestFindProjectRootBareHomeWithTicketsAbove(t *testing.T) {
	parent := t.TempDir()
	home := filepath.Join(parent, "home")
	for _, d := range []string{filepath.Join(parent, ".tickets"), filepath.Join(home, "sub")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	if got := findProjectRoot(home); got != home {
		t.Errorf("started in a bare home: got %q, want %q", got, home)
	}
	if got := findProjectRoot(filepath.Join(home, "sub")); got != filepath.Join(home, "sub") {
		t.Errorf("under a bare home: got %q", got)
	}
}

// Protects the board's GitHub write routes (t-bb1b): every action in apiGitHubPostRe has its own branch in the handler. An action added to the
// regexp without one used to fall through to starting a MERGE RUN (the PR's tests run here, then it merges); now it is a 404, and this test fails
// first. Read from the source, so the list cannot drift from the regexp.
func TestGitHubPostActionsAreAllHandled(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	text := string(src)
	m := regexp.MustCompile(`apiGitHubPostRe\s*=\s*regexp\.MustCompile\(` + "`" + `[^` + "`" + `]*github/\(([^)]*)\)\$` + "`").FindStringSubmatch(text)
	if m == nil {
		t.Fatal("could not read the action list of apiGitHubPostRe from main.go")
	}
	actions := strings.Split(m[1], "|")
	if len(actions) == 0 || actions[0] == "" {
		t.Fatalf("read no actions: %q", m[1])
	}
	// Only the POST handler's own body counts (the GET routes have their own `case "status":` etc.), and a comment never does.
	start := strings.Index(text, "apiGitHubPostRe.FindStringSubmatch(path)")
	if start < 0 {
		t.Fatal("could not find the POST handler in main.go")
	}
	end := strings.Index(text[start:], "apiHeadlessRunRe.FindStringSubmatch(path)")
	if end < 0 {
		t.Fatal("could not find the end of the POST handler in main.go")
	}
	body := regexp.MustCompile(`(?m)//.*$`).ReplaceAllString(text[start:start+end], "")
	for _, a := range actions {
		if !strings.Contains(body, `case "`+a+`":`) && !strings.Contains(body, `m[2] == "`+a+`"`) {
			t.Errorf("the action %q is in apiGitHubPostRe but the POST handler has no branch for it (it would not be handled)", a)
		}
	}
}

// t-c8f6, prod path: /api/worktrees (listWorktrees) marks a worktree `merged` only when it trails main with nothing of its
// own and a clean folder — the Start panel's "merged · reset or remove" note. At main's HEAD (new or just reset), ahead of
// main, or dirty: not marked.
func TestAnnotateWorktreeMerged(t *testing.T) {
	root := t.TempDir()
	gitInitRepo(t, root)
	if err := os.WriteFile(filepath.Join(root, "a.txt"), []byte("a\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitCommitAll(t, root, "base")
	parent := t.TempDir()
	add := func(name string) string {
		p := filepath.Join(parent, name)
		if out, err := exec.Command("git", "-C", root, "worktree", "add", "-q", "-b", name, p).CombinedOutput(); err != nil {
			t.Fatalf("worktree add %s: %v %s", name, err, out)
		}
		return p
	}
	behind, dirty, ahead := add("behind"), add("dirty"), add("ahead")
	if err := os.WriteFile(filepath.Join(ahead, "b.txt"), []byte("b\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitCommitAll(t, ahead, "work main lacks")
	if err := os.WriteFile(filepath.Join(root, "a.txt"), []byte("a2\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitCommitAll(t, root, "main moves on") // behind, dirty and ahead's base now trail main
	if err := os.WriteFile(filepath.Join(dirty, "scratch.txt"), []byte("x\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	atHead := add("athead") // created after main moved: exactly at HEAD
	want := map[string]bool{behind: true, dirty: false, ahead: false, atHead: false}
	got := map[string]bool{}
	for _, e := range listWorktrees("", root) {
		if isMain, _ := e["is_main"].(bool); isMain {
			if _, has := e["merged"]; has {
				t.Errorf("the main checkout must never be marked merged")
			}
			continue
		}
		p, _ := filepath.EvalSymlinks(fmt.Sprint(e["path"]))
		m, _ := e["merged"].(bool)
		for w := range want {
			if rw, _ := filepath.EvalSymlinks(w); rw == p {
				got[w] = m
			}
		}
	}
	for w, m := range want {
		if got[w] != m {
			t.Errorf("%s: merged = %v, want %v", filepath.Base(w), got[w], m)
		}
	}
}

// t-c21a, prod path: GET /api/git, polled every 8 s. One `git status --porcelain=v2 --branch` gives what five calls gave; the reply
// must be the same as before for every repository shape: a branch, a detached HEAD, no commit yet, and no git at all.
func TestLoadGitShapes(t *testing.T) {
	git := func(dir string, args ...string) string {
		t.Helper()
		out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).Output()
		if err != nil {
			t.Fatalf("git %v: %v", args, err)
		}
		return strings.TrimSpace(string(out))
	}
	check := func(name string, got map[string]any, want map[string]any) {
		t.Helper()
		for k, v := range want {
			if fmt.Sprint(got[k]) != fmt.Sprint(v) {
				t.Errorf("%s: %s = %v, want %v (reply %v)", name, k, got[k], v, got)
			}
		}
	}
	repo := t.TempDir()
	gitInitRepo(t, repo)
	unborn := loadGit(repo)
	check("no commit yet", unborn, map[string]any{"branch": "HEAD", "is_git": true, "modified": 0, "total_commits": nil, "project": filepath.Base(repo), "root": repo})
	if l, _ := unborn["log"].([]map[string]string); len(l) != 0 {
		t.Errorf("no commit yet: log = %v, want empty", unborn["log"])
	}
	writeFile(t, filepath.Join(repo, "a.txt"), "a")
	gitCommitAll(t, repo, "first")
	writeFile(t, filepath.Join(repo, "a.txt"), "b")
	gitCommitAll(t, repo, "chore: auto-handoff skipped in the log")
	writeFile(t, filepath.Join(repo, "a.txt"), "c")
	gitCommitAll(t, repo, "third")
	writeFile(t, filepath.Join(repo, "new.txt"), "untracked")
	onBranch := loadGit(repo)
	check("on a branch", onBranch, map[string]any{"branch": git(repo, "symbolic-ref", "--short", "HEAD"), "is_git": true, "modified": 1, "total_commits": 3})
	if l, _ := onBranch["log"].([]map[string]string); len(l) != 2 || l[0]["message"] != "third" || l[1]["message"] != "first" || l[0]["hash"] == "" {
		t.Errorf("on a branch: log = %v, want third then first (the auto-handoff commit skipped)", onBranch["log"])
	}
	git(repo, "checkout", "-q", "--detach", "HEAD~1")
	check("detached", loadGit(repo), map[string]any{"branch": "HEAD", "is_git": true, "total_commits": 2})
	plain := t.TempDir()
	check("no git", loadGit(plain), map[string]any{"branch": "", "is_git": false, "modified": 0, "total_commits": nil})
}

// t-c21a, prod path: GET /api/tickets, polled every 8 s. annotateLiveDocs lists worktrees (two git calls) only when this says a
// ticket may be bound to one; it must say yes for both of liveWorktreeFull's ways in, and no for everything else.
func TestAnyLiveCandidate(t *testing.T) {
	root := t.TempDir()
	gitInitRepo(t, root)
	writeFile(t, filepath.Join(root, "a.txt"), "a")
	gitCommitAll(t, root, "init")
	wt := filepath.Join(t.TempDir(), "wt")
	if out, err := exec.Command("git", "-C", root, "worktree", "add", "-q", "-b", "sprint/x", wt).CombinedOutput(); err != nil {
		t.Fatalf("worktree add: %v %s", err, out)
	}
	other := t.TempDir() // a folder that is not a worktree of this repository
	gitInitRepo(t, other)
	bind := func(id, cwd string) {
		writeFile(t, filepath.Join(root, ".tickets", id, ".cockpit-cwd"), cwd+"\n")
	}
	tk := func(id, status string) ticket { return ticket{"id": id, "layout": "folder", "status": status} }
	bind("t-0001", wt)
	bind("t-0002", root)
	bind("t-0003", other)
	bind("t-0004", "")
	cases := []struct {
		name string
		t    ticket
		want bool
	}{
		{"open, bound to a linked worktree", tk("t-0001", "open"), true},
		{"in progress, bound to a linked worktree", tk("t-0001", "in_progress"), true},
		{"closed", tk("t-0001", "closed"), false},
		{"cancelled", tk("t-0001", "cancelled"), false},
		{"archived", tk("t-0001", "archived"), false},
		{"not a folder ticket", ticket{"id": "t-0001", "layout": "flat", "status": "open"}, false},
		{"no id", ticket{"layout": "folder", "status": "open"}, false},
		{"bound to the main checkout", tk("t-0002", "open"), false},
		{"bound to another repository", tk("t-0003", "open"), false},
		{"an empty lock", tk("t-0004", "open"), false},
		{"not bound", tk("t-0005", "open"), false},
		{"in progress on a worktree branch", ticket{"id": "t-0005", "layout": "folder", "status": "open",
			"branch_divergence": map[string]any{"where": "worktree", "status": "in_progress"}}, true},
		{"diverged on a plain branch", ticket{"id": "t-0005", "layout": "folder", "status": "open",
			"branch_divergence": map[string]any{"where": "branch", "status": "in_progress"}}, false},
		{"closed on a worktree", ticket{"id": "t-0005", "layout": "folder", "status": "open",
			"branch_divergence": map[string]any{"where": "worktree", "status": "closed"}}, false},
	}
	for _, c := range cases {
		if got := anyLiveCandidate([]ticket{c.t}, root); got != c.want {
			t.Errorf("%s: anyLiveCandidate = %v, want %v", c.name, got, c.want)
		}
	}
	if anyLiveCandidate([]ticket{tk("t-0005", "open"), tk("t-0001", "open")}, root) != true {
		t.Error("a bound ticket after an unbound one must still count")
	}
	// A main checkout whose .git is a file (its worktrees' .git files point elsewhere) keeps the git listing.
	if !anyLiveCandidate(nil, wt) {
		t.Error("a root whose .git is a file must answer yes")
	}
}

// t-c21a, prod path: the reply of the three polled routes. A matching If-None-Match gets an empty 304; anything else the full
// reply with its ETag.
func TestSendJSONCond(t *testing.T) {
	data := map[string]any{"a": 1}
	get := func(inm string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("GET", "/api/git", nil)
		if inm != "" {
			r.Header.Set("If-None-Match", inm)
		}
		w := httptest.NewRecorder()
		sendJSONCond(w, r, data)
		return w
	}
	full := get("")
	etag := full.Header().Get("ETag")
	if full.Code != 200 || full.Body.String() != `{"a":1}` || !regexp.MustCompile(`^"[0-9a-f]{24}"$`).MatchString(etag) ||
		full.Header().Get("Cache-Control") != "no-cache" || full.Header().Get("Content-Type") != "application/json" ||
		full.Header().Get("Content-Length") != "7" {
		t.Fatalf("full reply: %d %q headers %v", full.Code, full.Body.String(), full.Header())
	}
	same := get(etag)
	if same.Code != http.StatusNotModified || same.Body.Len() != 0 || same.Header().Get("ETag") != etag || same.Header().Get("Content-Type") != "" {
		t.Fatalf("matching If-None-Match: %d %q headers %v", same.Code, same.Body.String(), same.Header())
	}
	if other := get(`"000000000000000000000000"`); other.Code != 200 || other.Body.String() != `{"a":1}` {
		t.Fatalf("another ETag: %d %q", other.Code, other.Body.String())
	}
}

// gitInDirOutput runs a git command in dir and returns its stdout (the test side of what common.LinkWorktree checks).
func gitInDirOutput(dir string, args ...string) (string, error) {
	cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
	var out bytes.Buffer
	cmd.Stdout = &out
	err := cmd.Run()
	return out.String(), err
}

// t-761b: the Agents list's Cloud group. A project with a ticket per stage, a merged one, a local one and one whose status fails:
// the rows, their states and ages, the scope (only runs: github, no merged:), and the cost (one tkt per ticket the first time, none
// within the 30 s cache, none when nothing is out on GitHub). Protects GET /api/remote-agents, which the Cockpit's Agents list polls.
// pinCloudNow fixes the clock the Cloud rows' stall reads for one test (t-1148).
func pinCloudNow(t *testing.T, at time.Time) {
	t.Helper()
	old := cloudNow
	cloudNow = func() time.Time { return at }
	t.Cleanup(func() { cloudNow = old })
}

// Protects the Agents sidebar's Cloud group (t-1148): a ticket closed here with only a branch or a send reads closed-here (the t-3b90
// shape), a sent or working row silent for more than 7 days reads stalled, a closed ticket with an open PR and a row waiting on the
// user (results ready, imported) never do.
func TestRemoteAgentsClosedHereAndStalled(t *testing.T) {
	now := time.Date(2026, 11, 6, 12, 0, 0, 0, time.UTC)
	pinCloudNow(t, now)
	root := t.TempDir()
	ago := func(d time.Duration) string { return now.Add(-d).Format(time.RFC3339) }
	day := 24 * time.Hour
	type row struct{ id, status, stage, started, want string }
	rows := []row{
		{"t-cc01", "closed", "branch", ago(time.Hour), "closed-here"},
		{"t-cc02", "closed", "sent", ago(time.Hour), "closed-here"},
		{"t-cc03", "closed", "pr-open", "", "working"},
		{"t-cc04", "open", "branch", ago(7*day - time.Minute), "working"},
		{"t-cc05", "open", "branch", ago(7*day + time.Minute), "stalled"},
		{"t-cc06", "open", "sent", ago(8 * day), "stalled"},
		{"t-cc07", "open", "results-ready", ago(30 * day), "results-ready"},
		{"t-cc08", "closed", "results-in", ago(30 * day), "imported"},
		{"t-cc09", "closed", "branch", ago(19 * day), "closed-here"}, // t-3b90: 19 days, closed here, a branch and no PR
		{"t-cc0a", "open", "branch", ago(time.Hour), "working"},
		{"t-cc0b", "open", "pr-open", "", "working"},
		{"t-cc0c", "open", "pr-open", ago(30 * day), "working"}, // a PR waiting on review is not a dead session, however old
		// t-b99b: results were imported (land) but the ticket did not close: nothing runs, so no ring; close_here (nothing came back) and a PR with no import keep theirs
		{"t-cc0d", "open", "pr-open", ago(2 * time.Hour), "unfinished"},
		{"t-cc0e", "open", "pr-open", ago(2 * time.Hour), "quiet"}, // t-cd57: close_here (nothing came back) and no push or launch for 2 h: may have stopped
		// t-cd57: the same within the hour of the last push (pr_pushed newer than started) stays working; with no pr_pushed, started alone decides
		{"t-cc16", "open", "pr-open", ago(3 * time.Hour), "working"},
		{"t-cc17", "open", "pr-open", ago(50 * time.Minute), "working"},
		{"t-cc18", "open", "pr-open", ago(30 * time.Minute), "working"}, // a re-send after an old push: the newer of the two decides
		{"t-cc0f", "open", "pr-open", ago(2 * time.Hour), "working"},
		{"t-cc10", "open", "branch", ago(2 * time.Hour), "working"},
		// t-a7e0: a launch with no push yet is starting for an hour; a plain send, an old launch or a re-send after it is sent; a push is working
		{"t-cc11", "open", "sent", ago(10 * time.Minute), "starting"},
		{"t-cc12", "open", "sent", ago(61 * time.Minute), "sent"},
		{"t-cc13", "open", "sent", ago(5 * time.Minute), "sent"},
		{"t-cc14", "open", "sent", ago(10 * time.Minute), "sent"},
		{"t-cc15", "open", "branch", ago(10 * time.Minute), "working"},
	}
	// extra fields of `tkt github-status --json` per row
	extra := map[string]string{"t-cc0d": `,"land":true,"close_here":false`, "t-cc0e": `,"land":true,"close_here":true`, "t-cc16": `,"land":true,"close_here":true,"pr_pushed":"` + ago(20*time.Minute) + `"`, "t-cc17": `,"land":true,"close_here":true`, "t-cc18": `,"land":true,"close_here":true,"pr_pushed":"` + ago(5*time.Hour) + `"`, "t-cc0f": `,"land":false`, "t-cc10": `,"land":true`,
		"t-cc11": `,"launched":"` + ago(10*time.Minute) + `"`, "t-cc12": `,"launched":"` + ago(61*time.Minute) + `"`,
		"t-cc13": `,"launched":"` + ago(20*time.Minute) + `"`, "t-cc15": `,"launched":"` + ago(10*time.Minute) + `"`}
	script := "#!/bin/sh\ncase \"$2\" in\n"
	for _, r := range rows {
		dir := filepath.Join(root, ".tickets", r.id)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		created := ago(time.Hour)
		if r.started != "" {
			created = r.started // since is the newest of created and started: the ticket is as old as its last activity
		}
		fm := "---\nid: " + r.id + "\nstatus: " + r.status + "\ntype: task\ncreated: " + created + "\nruns: github\ngithub: acme/app#1\n---\n# Title\n"
		if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte(fm), 0o644); err != nil {
			t.Fatal(err)
		}
		js := `{"stage":"` + r.stage + `"`
		if r.started != "" {
			js += `,"started":"` + r.started + `"`
		}
		script += r.id + ") echo '" + js + extra[r.id] + "}';;\n"
	}
	script += "esac\n"
	stub := filepath.Join(t.TempDir(), "tkt")
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TKT_BIN", stub)
	mergeRunsMu.Lock()
	statusCache = map[mergeKey]statusHit{}
	statusInflight = map[mergeKey]bool{}
	mergeRunsMu.Unlock()
	var got []map[string]any
	for i := 0; i < 100; i++ {
		got = remoteAgents(root)
		pending := false
		for _, r := range got {
			pending = pending || r["pending"] == true
		}
		if !pending {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	state := map[string]any{}
	for _, r := range got {
		state[r["id"].(string)] = r["state"]
	}
	for _, r := range rows {
		if state[r.id] != r.want {
			t.Errorf("%s (%s, stage %s) state = %v, want %s", r.id, r.status, r.stage, state[r.id], r.want)
		}
	}
	// t-cd57: the row's age is its newest activity, the PR's last push included (t-cc16: launched 3 h ago, pushed 20 min ago)
	for _, r := range got {
		if r["id"] == "t-cc16" && r["since"] != ago(20*time.Minute) {
			t.Errorf("t-cc16 since = %v, want the last push %s", r["since"], ago(20*time.Minute))
		}
	}
	// t-a7e0: every checked row says when GitHub was last read for it (the Cloud row's "checked … ago"); a failed read is no check
	mergeRunsMu.Lock()
	statusCache[mergeKey{root, "t-cc01"}] = statusHit{at: now, res: map[string]any{"ok": false, "output": "HTTP 502"}}
	mergeRunsMu.Unlock()
	for _, r := range remoteAgents(root) {
		if r["id"] == "t-cc01" && r["checked"] != nil {
			t.Errorf("a failed read carries checked %v", r["checked"])
		}
	}
	for _, r := range got {
		if c, _ := r["checked"].(string); c == "" {
			t.Errorf("%s has no checked time", r["id"])
		} else if _, err := time.Parse(time.RFC3339, c); err != nil {
			t.Errorf("%s checked %q is not RFC 3339", r["id"], c)
		}
	}
}

func TestRemoteAgents(t *testing.T) {
	root := t.TempDir()
	pinCloudNow(t, time.Date(2026, 11, 6, 12, 0, 0, 0, time.UTC)) // the fixtures' dates are fixed: the 7-day stall must not age them (t-1148)
	mk := func(id, extra string) {
		dir := filepath.Join(root, ".tickets", id)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		fm := "---\nid: " + id + "\nstatus: in_progress\ntype: task\ncreated: 2026-11-05T10:00:00Z\n" + extra + "---\n# Title of " + id + "\n"
		if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte(fm), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	gh := "runs: github\ngithub: acme/app#"
	mk("t-ab01", gh+"11\n") // sent
	mk("t-ab02", gh+"12\n") // branch -> working
	mk("t-ab03", gh+"13\n") // pr-open -> working
	mk("t-ab04", gh+"14\n") // results-ready
	mk("t-ab05", gh+"15\n") // results-in -> imported
	mk("t-ab06", gh+"16\n") // merged stage: the row leaves
	mk("t-ab07", gh+"17\n") // status fails: unknown
	// its created: is a date only (20 tickets here have one): no usable time, so no since
	tp7 := filepath.Join(root, ".tickets", "t-ab07", "ticket.md")
	if b, err := os.ReadFile(tp7); err != nil || os.WriteFile(tp7, []byte(strings.Replace(string(b), "created: 2026-11-05T10:00:00Z", "created: 2026-11-05", 1)), 0o644) != nil {
		t.Fatal("could not change the fixture's created", err)
	}
	mk("t-ab08", gh+"18\nmerged: 2026-11-05T11:00:00Z\n") // merged: recorded: absent
	mk("t-ab0b", gh+"20\n")                               // archived: hidden from the board, so absent here
	tp := filepath.Join(root, ".tickets", "t-ab0b", "ticket.md")
	if b, err := os.ReadFile(tp); err != nil || os.WriteFile(tp, []byte(strings.Replace(string(b), "status: in_progress", "status: archived", 1)), 0o644) != nil {
		t.Fatal("could not archive the fixture", err)
	}
	mk("t-ab0c", gh+"21\n") // cancelled: nobody is waiting on it, so absent here
	setStatus := func(id, to string) {
		p := filepath.Join(root, ".tickets", id, "ticket.md")
		if b, err := os.ReadFile(p); err != nil || os.WriteFile(p, []byte(strings.Replace(string(b), "status: in_progress", "status: "+to, 1)), 0o644) != nil {
			t.Fatal("could not set the fixture's status", err)
		}
	}
	setStatus("t-ab0c", "cancelled")
	mk("t-ab0d", gh+"22\n") // closed but not merged: the PR is still out, so it stays listed
	setStatus("t-ab0d", "closed")
	mk("t-ab09", "")                                   // a local ticket: absent
	mk("t-ab0a", "runs: local\ngithub: acme/app#19\n") // an issue link only (sync-issues): absent
	dir := t.TempDir()
	calls := filepath.Join(dir, "calls.log")
	stub := filepath.Join(dir, "tkt")
	script := "#!/bin/sh\necho \"$*\" >> " + calls + "\ncase \"$2\" in\n" +
		"t-ab01) echo '{\"stage\":\"sent\",\"started\":\"2026-11-05T12:00:00Z\"}';;\n" +
		"t-ab02) echo '{\"stage\":\"branch\",\"started\":\"2026-11-05T12:00:00Z\",\"issue_updated\":\"2026-11-05T12:30:00Z\"}';;\n" +
		"t-ab03) echo '{\"stage\":\"pr-open\"}';;\n" +
		"t-ab04) echo '{\"stage\":\"results-ready\"}';;\n" +
		"t-ab05) echo '{\"stage\":\"results-in\"}';;\n" +
		"t-ab0d) echo '{\"stage\":\"pr-open\"}';;\n" +
		"t-ab06) echo '{\"stage\":\"merged\"}';;\n" +
		"*) echo 'gh: not signed in' >&2; exit 1;;\nesac\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TKT_BIN", stub)
	mergeRunsMu.Lock()
	statusCache = map[mergeKey]statusHit{}
	statusInflight = map[mergeKey]bool{}
	mergeRunsMu.Unlock()
	// A cold poll answers at once: every ticket out on GitHub is a pending `unknown` row while the statuses load in the background.
	cold := remoteAgents(root)
	for _, r := range cold {
		if r["state"] != "unknown" || r["pending"] != true {
			t.Fatalf("a cold poll must not wait for GitHub: %v", r)
		}
	}
	if len(cold) != 8 {
		t.Fatalf("a cold poll listed %d rows, want the 8 tickets out on GitHub", len(cold))
	}
	var rows []map[string]any
	for i := 0; i < 100; i++ { // the background refresh fills the cache
		rows = remoteAgents(root)
		pending := false
		for _, r := range rows {
			pending = pending || r["pending"] == true
		}
		if !pending {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	got := map[string]map[string]any{}
	var ids []string
	for _, r := range rows {
		id := r["id"].(string)
		got[id] = r
		ids = append(ids, id)
	}
	if strings.Join(ids, ",") != "t-ab01,t-ab02,t-ab03,t-ab04,t-ab05,t-ab07,t-ab0d" {
		t.Fatalf("rows = %v, want the five stages, the failing one and the closed one, ordered by id (no merged, cancelled, archived, local or link-only ticket)", ids)
	}
	want := map[string]string{"t-ab01": "sent", "t-ab02": "working", "t-ab03": "working", "t-ab04": "results-ready", "t-ab05": "imported", "t-ab07": "unknown", "t-ab0d": "working"}
	for id, state := range want {
		if got[id]["state"] != state {
			t.Errorf("%s state = %v, want %s", id, got[id]["state"], state)
		}
	}
	if got["t-ab01"]["title"] != "Title of t-ab01" || got["t-ab01"]["issue"] != "11" {
		t.Errorf("title/issue = %v / %v", got["t-ab01"]["title"], got["t-ab01"]["issue"])
	}
	// since: the newer of started and issue_updated; a ticket with neither falls back to created; stable between polls (an ETag needs that)
	for id, want := range map[string]string{"t-ab01": "2026-11-05T12:00:00Z", "t-ab02": "2026-11-05T12:30:00Z", "t-ab03": "2026-11-05T10:00:00Z"} {
		if got[id]["since"] != want {
			t.Errorf("%s since = %v, want %s", id, got[id]["since"], want)
		}
	}
	if got["t-ab07"]["since"] != "" {
		t.Errorf("t-ab07 since = %v, want none: a date-only created is not a time", got["t-ab07"]["since"])
	}
	if _, has := got["t-ab01"]["age_s"]; has {
		t.Errorf("a row carries age_s, which changes every second and defeats the ETag")
	}
	b1, _ := json.Marshal(remoteAgents(root))
	time.Sleep(1100 * time.Millisecond)
	b2, _ := json.Marshal(remoteAgents(root))
	if string(b1) != string(b2) {
		t.Errorf("two polls a second apart differ: an unchanged poll must be byte-identical\n%s\n%s", b1, b2)
	}
	raw, _ := os.ReadFile(calls)
	if n := strings.Count(string(raw), "github-status"); n != 8 {
		t.Fatalf("first poll ran %d tkt github-status, want one per ticket out on GitHub (8)", n)
	}
	remoteAgents(root)
	raw, _ = os.ReadFile(calls)
	if n := strings.Count(string(raw), "github-status"); n != 8 {
		t.Fatalf("a second poll inside the cache ran tkt again (%d calls in all)", n)
	}
	// an entry older than the 30 s is still served at once (the stale answer) and refreshed once in the background; a ticket waiting on
	// the user (results ready, imported) keeps its answer for 5 minutes, so the 2 that wait are not asked again after a minute
	mergeRunsMu.Lock()
	for k, h := range statusCache {
		h.at = time.Now().Add(-time.Minute)
		statusCache[k] = h
	}
	mergeRunsMu.Unlock()
	stale := remoteAgents(root)
	if len(stale) != 7 || stale[0]["pending"] == true {
		t.Fatalf("a stale entry must be served as it is, not as pending: %v", stale)
	}
	count := func() int { b, _ := os.ReadFile(calls); return strings.Count(string(b), "github-status") }
	waitFor := func(n int) bool {
		for i := 0; i < 100; i++ {
			if count() >= n {
				return true
			}
			time.Sleep(50 * time.Millisecond)
		}
		return false
	}
	// 6 of the 8 are stale (the merged one, the failing one, the closed one and the three working or sent); the 2 waiting on the user keep their answer
	if !waitFor(14) {
		t.Fatalf("a stale poll never refreshed the statuses in the background (%d calls, want 14)", count())
	}
	time.Sleep(300 * time.Millisecond)
	if n := count(); n != 14 {
		t.Fatalf("a ticket waiting on the user was asked again inside 5 minutes (%d calls, want 14)", n)
	}
	// past 5 minutes the waiting ones are refreshed too
	mergeRunsMu.Lock()
	for k, h := range statusCache {
		h.at = time.Now().Add(-6 * time.Minute)
		statusCache[k] = h
	}
	mergeRunsMu.Unlock()
	remoteAgents(root)
	if !waitFor(22) {
		t.Fatalf("an entry past 5 minutes was not refreshed (%d calls, want 22)", count())
	}
	// nothing out on GitHub: no process at all
	empty := t.TempDir()
	if err := os.MkdirAll(filepath.Join(empty, ".tickets", "t-cd01"), 0o755); err != nil {
		t.Fatal(err)
	}
	os.WriteFile(filepath.Join(empty, ".tickets", "t-cd01", "ticket.md"), []byte("---\nid: t-cd01\nstatus: open\ntype: task\n---\n# local\n"), 0o644)
	os.Remove(calls)
	if rows := remoteAgents(empty); len(rows) != 0 {
		t.Fatalf("a project with nothing out on GitHub got rows: %v", rows)
	}
	if _, err := os.Stat(calls); err == nil {
		t.Fatal("a project with nothing out on GitHub started a process")
	}
}

// t-51c6: Manual and (t-f38f) CI share one write path: writeBoolField sets and clears each field alone, is idempotent, and a longer
// field name that starts the same (manual_x:, ci_x:) is never touched. Protects the modal switches' POST /api/ticket/<id>/{manual,ci}.
func TestManualWritesLikeCI(t *testing.T) {
	setupTestProject(t)
	tk := createTicket("toggle", "task", "open", 2, "", false, "full", false, "", nil, "")
	id := tk["id"].(string)
	path := filepath.Join(ticketsDir, id, "ticket.md")
	read := func() string { raw, _ := os.ReadFile(path); return string(raw) }
	first := writeBoolField(id, "manual", true, "")
	second := writeBoolField(id, "manual", true, "")
	if !first || !second || strings.Count(read(), "\nmanual: true\n") != 1 {
		t.Fatalf("manual ON must write one line and be idempotent:\n%s", read())
	}
	if !writeBoolField(id, "ci", true, "") || !writeBoolField(id, "manual", false, "") || strings.Contains(read(), "manual:") || !strings.Contains(read(), "\nci: true\n") {
		t.Fatalf("manual OFF must remove only the manual line:\n%s", read())
	}
	raw := read()
	os.WriteFile(path, []byte(strings.Replace(raw, "\nci: true\n", "\nci: true\nmanual_x: keep\nci_x: keep\n", 1)), 0644)
	writeBoolField(id, "manual", true, "")
	writeBoolField(id, "manual", false, "")
	writeBoolField(id, "ci", false, "")
	if got := read(); !strings.Contains(got, "manual_x: keep") || !strings.Contains(got, "ci_x: keep") || strings.Contains(got, "\nci: true") {
		t.Fatalf("a longer field name must survive a toggle:\n%s", got)
	}
	if writeBoolField("t-zzzz", "manual", true, "") {
		t.Fatalf("an unknown ticket must not report success")
	}
}

// t-2800: the live worktree write (writeLiveDoc's target) after liveTargetFrom's Lstat policy passed: the ticket folder
// swapped for a link out of the worktree is refused by the nested root.
func TestLiveDocSwapAfterCheckRefused(t *testing.T) {
	wt := t.TempDir()
	writeFile(t, filepath.Join(wt, ".tickets", "t-swap", "plan.md"), "mine")
	realWT, err := filepath.EvalSymlinks(wt)
	if err != nil {
		t.Fatal(err)
	}
	target, derr := liveDocTargetFrom("t-swap/plan.md", filepath.Join(realWT, ".tickets", "t-swap"), wt)
	if derr != nil {
		t.Fatalf("a plain worktree ticket folder was refused: %+v", derr)
	}
	outside := swapTicketFolderAfterCheck(t, filepath.Join(wt, ".tickets", "t-swap"), 1)
	if err := target.atomicWrite([]byte("pwned")); err == nil {
		t.Fatal("the live doc write went through a ticket folder swapped for a link out of the worktree")
	}
	assertOutsideUntouched(t, outside)
}

// t-2800: rootLoc.atomicWrite is the live doc, live ticket.md, ACTIVE and tags write. It replaces by rename (a hard
// link to the old file keeps the old bytes), keeps an existing file's mode, makes a new one 0644, leaves no temp file,
// and a missing root or nested root is an error, not a write elsewhere (mutation sweep at the t-2800 close).
func TestRootLocAtomicWriteAndErrors(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "sub", "old.md"), "old")
	if err := os.Chmod(filepath.Join(dir, "sub", "old.md"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(filepath.Join(dir, "sub", "old.md"), filepath.Join(dir, "link.md")); err != nil {
		t.Fatal(err)
	}
	old := rootLoc{dir: dir, sub: "sub", rel: "old.md"}
	if err := old.atomicWrite([]byte("new")); err != nil {
		t.Fatal(err)
	}
	if b, _ := old.read(); string(b) != "new" {
		t.Fatalf("atomicWrite wrote %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "link.md")); string(b) != "old" {
		t.Fatalf("atomicWrite changed the file in place (hard link now %q): it must rename a temp file over it", b)
	}
	if fi, _ := os.Stat(filepath.Join(dir, "sub", "old.md")); fi == nil || fi.Mode().Perm() != 0600 {
		t.Fatalf("an existing file's mode must be kept: %v", fi)
	}
	fresh := rootLoc{dir: dir, sub: "sub", rel: "fresh.md"}
	if err := fresh.atomicWrite([]byte("x")); err != nil {
		t.Fatal(err)
	}
	if fi, _ := fresh.stat(); fi == nil || fi.Mode().Perm() != 0644 {
		t.Fatalf("a new file must be 0644: %v", fi)
	}
	ents, _ := os.ReadDir(filepath.Join(dir, "sub"))
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".board-") || strings.HasSuffix(e.Name(), ".tmp") {
			t.Fatalf("a temp file was left behind: %s", e.Name())
		}
	}
	if len(ents) != 2 {
		t.Fatalf("files in sub/: %d, want old.md and fresh.md", len(ents))
	}
	for name, l := range map[string]rootLoc{
		"missing root":        {dir: filepath.Join(dir, "nope"), rel: "a.md"},
		"missing nested root": {dir: dir, sub: "nope", rel: "a.md"},
	} {
		if err := l.atomicWrite([]byte("x")); err == nil {
			t.Errorf("%s: atomicWrite must fail", name)
		}
		if err := l.write([]byte("x")); err == nil {
			t.Errorf("%s: write must fail", name)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "nope")); !os.IsNotExist(err) {
		t.Fatalf("a failed write created %s", filepath.Join(dir, "nope"))
	}
	// write creates missing parent folders inside the root
	if err := (rootLoc{dir: dir, rel: "a/b/c.md"}).write([]byte("deep")); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "a", "b", "c.md")); string(b) != "deep" {
		t.Fatalf("write into missing folders wrote %q", b)
	}
}

// t-2800: the board routes that read or write a request path under a root do it through rootLoc, never os.* on a
// joined path. Protects the doc, image, feature, visual, ticket, ACTIVE, screenshot, live, cockpit, static and theme
// routes from a later edit that brings back a check-then-use window.
func TestRootIOGuardedFunctionsUseNoOSFileCalls(t *testing.T) {
	guarded := map[string]bool{
		"writeDoc": true, "readDocWithEtag": true, "dedupeVisualName": true, "writeVisual": true, "legacyDocTarget": true,
		"replaceTicket": true, "findTicketPath": true, "updateActive": true, "liveTargetFrom": true, "liveDocEtagOf": true,
		"writeLiveDoc": true, "liveActivePath": true, "liveSetActive": true, "writeLiveTicket": true, "cockpitDocs": true,
		"serveStatic": true, "themeRead": true, "ticketLoc": true, "writeBoolField": true, "writeTags": true,
	}
	// Lstat/Stat stay allowed: liveTargetFrom's plain-folder policy is an Lstat on purpose; it is not the I/O.
	banned := map[string]bool{"ReadFile": true, "WriteFile": true, "Open": true, "OpenFile": true, "MkdirAll": true,
		"Rename": true, "CreateTemp": true, "Remove": true}
	f, err := parser.ParseFile(token.NewFileSet(), "main.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{}
	var bad []string
	inspectOS := func(owner string, n ast.Node) {
		ast.Inspect(n, func(n ast.Node) bool {
			if sel, ok := n.(*ast.SelectorExpr); ok {
				if id, ok := sel.X.(*ast.Ident); ok && id.Name == "os" && banned[sel.Sel.Name] {
					bad = append(bad, owner+": os."+sel.Sel.Name)
				}
			}
			return true
		})
	}
	tags, err := parser.ParseFile(token.NewFileSet(), "tags.go", nil, 0) // writeTags
	if err != nil {
		t.Fatal(err)
	}
	for _, d := range append(f.Decls, tags.Decls...) {
		fd, ok := d.(*ast.FuncDecl)
		if !ok {
			continue
		}
		if guarded[fd.Name.Name] {
			seen[fd.Name.Name] = true
			inspectOS(fd.Name.Name, fd.Body)
		}
	}
	// the image, feature and screenshot routes are inline in the handler: the bodies of their if-blocks
	ast.Inspect(f, func(n ast.Node) bool {
		is, ok := n.(*ast.IfStmt)
		if !ok {
			return true
		}
		hdr := []ast.Node{is.Cond}
		if is.Init != nil {
			hdr = append(hdr, is.Init) // `if m := apiTicketImageRe.FindStringSubmatch(path); m != nil`
		}
		for _, h := range hdr {
			ast.Inspect(h, func(c ast.Node) bool {
				if id, ok := c.(*ast.Ident); ok {
					switch id.Name {
					case "apiTicketImageRe", "apiTicketFeatureRe", "screenshotPathRe":
						seen[id.Name] = true
						inspectOS(id.Name+" route", is.Body)
					}
				}
				return true
			})
		}
		return true
	})
	for name := range guarded {
		if !seen[name] {
			t.Errorf("guarded function %s not found in main.go (renamed? update this list)", name)
		}
	}
	for _, re := range []string{"apiTicketImageRe", "apiTicketFeatureRe", "screenshotPathRe"} {
		if !seen[re] {
			t.Errorf("route %s not found in main.go", re)
		}
	}
	if len(bad) > 0 {
		t.Fatalf("os file calls on a guarded path (use rootLoc): %v", bad)
	}
}

// t-3a9c (user): Spec Review sits right after Plan in a ticket's doc tabs. Protects the ticket modal's tab order (GET /api/tickets docs).
func TestDocOrderSpecReviewAfterPlan(t *testing.T) {
	order := []string{"acceptance", "plan", "spec-review", "research", "review-notes", "eval-report", "summary"}
	for i := 1; i < len(order); i++ {
		if a, b := docRank("t-x/"+order[i-1]+".md"), docRank("t-x/"+order[i]+".md"); a >= b && order[i] != "summary" {
			t.Errorf("%s (rank %d) must come before %s (rank %d)", order[i-1], a, order[i], b)
		}
	}
	if docRank("t-x/summary.md") != len(docOrder) {
		t.Errorf("an unlisted doc must rank after the listed ones")
	}
}

// Protects GET /api/doc (t-26cc), the Cockpit rail's 5 s poll: a ticket main owns is answered from that one ticket, with no
// git call; every other ticket still loads them all to find its worktree.
func TestDocReadLoadsOneTicketWhenMainOwnsIt(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the git shim is a shell script")
	}
	realGit, err := exec.LookPath("git")
	if err != nil {
		t.Skip("git absent")
	}
	root := setupTestProject(t)
	t.Setenv("SPRINT_CHECK_DIVERGENCE_TTL", "0")
	git := func(args ...string) {
		if out, err := exec.Command(realGit, append([]string{"-C", root}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q")
	git("commit", "-q", "--allow-empty", "-m", "init")
	wt := filepath.Join(t.TempDir(), "wt")
	git("worktree", "add", "-q", "-b", "side", wt)

	ids := []string{"t-aaa1", "t-aaa2", "t-aaa3"}
	dir := filepath.Join(ticketsDir, "t-aaa1")
	ticketText := func(id, status string) string { return "---\nid: " + id + "\nstatus: " + status + "\n---\n# T\n" }
	for _, id := range ids {
		writeFile(t, filepath.Join(ticketsDir, id, "ticket.md"), ticketText(id, "open"))
		writeFile(t, filepath.Join(ticketsDir, id, "plan.md"), "main plan\n")
	}
	writeFile(t, filepath.Join(wt, ".tickets", "t-aaa1", "ticket.md"), ticketText("t-aaa1", "in_progress"))
	writeFile(t, filepath.Join(wt, ".tickets", "t-aaa1", "plan.md"), "worktree plan\n")

	shim := t.TempDir()
	calls := filepath.Join(shim, "calls")
	writeFile(t, filepath.Join(shim, "git"), "#!/bin/sh\necho \"$*\" >> '"+calls+"'\nexec '"+realGit+"' \"$@\"\n")
	if err := os.Chmod(filepath.Join(shim, "git"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", shim+string(os.PathListSeparator)+os.Getenv("PATH"))

	read := func(name, id, status, lock string, wantLoaded int, wantGit bool, wantText string) {
		t.Helper()
		writeFile(t, filepath.Join(dir, "ticket.md"), ticketText(id, status))
		bumpMtime(t, filepath.Join(dir, "ticket.md"), time.Duration(len(name))*time.Second)
		os.Remove(filepath.Join(dir, ".cockpit-cwd"))
		if lock != "" {
			writeFile(t, filepath.Join(dir, ".cockpit-cwd"), lock+"\n")
		}
		os.Remove(calls)
		ticketCache.Range(func(k, _ any) bool { ticketCache.Delete(k); return true })
		text, etag, ok := readDocWithEtag("t-aaa1/plan.md", "")
		if !ok || text != wantText || etag != docEtag([]byte(wantText)) {
			t.Fatalf("%s: read = (%q, %q, %v), want %q", name, text, etag, ok, wantText)
		}
		loaded := 0
		ticketCache.Range(func(_, _ any) bool { loaded++; return true })
		if loaded != wantLoaded {
			t.Errorf("%s: %d tickets loaded, want %d", name, loaded, wantLoaded)
		}
		got, _ := os.ReadFile(calls)
		if (len(got) > 0) != wantGit {
			t.Errorf("%s: git calls = %q, want any: %v", name, got, wantGit)
		}
	}
	read("lock names main", "t-aaa1", "open", root, 1, false, "main plan\n")
	for _, st := range []string{"closed", "cancelled", "archived"} {
		read(st, "t-aaa1", st, wt, 1, false, "main plan\n")
	}
	read("no lock", "t-aaa1", "open", "", 3, true, "main plan\n")
	read("lock names a worktree", "t-aaa1", "open", wt, 3, true, "worktree plan\n")
	read("lock names an unregistered folder", "t-aaa1", "open", t.TempDir(), 3, true, "main plan\n")
	read("id differs from the folder", "t-zzz9", "closed", root, 3, true, "main plan\n")

	// A linked ticket folder is not listed by the loader, so the shortcut must not read through it either.
	writeFile(t, filepath.Join(dir, "ticket.md"), ticketText("t-aaa1", "closed")) // main-owned but for the link
	moved := filepath.Join(t.TempDir(), "t-aaa1")
	if err := os.Rename(dir, moved); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(moved, dir); err != nil {
		t.Fatal(err)
	}
	os.Remove(calls)
	ticketCache.Range(func(k, _ any) bool { ticketCache.Delete(k); return true })
	liveForDocFull("t-aaa1/plan.md", "")
	listed := 0
	ticketCache.Range(func(_, _ any) bool { listed++; return true })
	if mainOwnedDoc("t-aaa1/plan.md", root) || listed != 2 {
		t.Errorf("linked folder: shortcut taken or loader listed %d, want 2", listed)
	}
}

// t-f4ea: `canon-go board <port>` takes 1-65535 only; no argument or a non-number keeps the default port.
func TestPortArg(t *testing.T) {
	for _, bad := range []string{"0", "-1", "65536", "70000", "99999999999999999999"} {
		p, err := portArg([]string{bad})
		if err == nil {
			t.Errorf("portArg(%q) = %d, want an error", bad, p)
			continue
		}
		if m := err.Error(); !strings.Contains(m, " "+bad+" ") || !strings.Contains(m, "1-65535") || strings.Contains(m, "\n") {
			t.Errorf("portArg(%q) error = %q, want one line naming the value and 1-65535", bad, m)
		}
	}
	for _, c := range []struct {
		args []string
		want int
	}{{[]string{"1"}, 1}, {[]string{"65535"}, 65535}, {[]string{"abc"}, 8423}, {nil, 8423}} {
		if p, err := portArg(c.args); err != nil || p != c.want {
			t.Errorf("portArg(%q) = %d, %v; want %d", c.args, p, err, c.want)
		}
	}
}

// t-f4ea: the search for a free port ends at 65535. The fake frees any port above it, so a lost bound fails here instead of looping.
func TestPortSearchStopsAtTheLastPort(t *testing.T) {
	for _, c := range []struct {
		name   string
		from   int
		taken  []int
		want   int
		wantOK bool
	}{
		{"free at once", 8423, nil, 8423, true},
		{"first taken", 8423, []int{8423}, 8424, true},
		{"only the last free", 65534, []int{65534}, 65535, true},
		{"last taken", 65535, []int{65535}, 0, false},
		{"all taken", 65533, []int{65533, 65534, 65535}, 0, false},
	} {
		got, ok := firstFreePort(c.from, func(p int) bool {
			if p > 65535 {
				t.Errorf("%s: asked about port %d", c.name, p)
				return false
			}
			for _, x := range c.taken {
				if x == p {
					return true
				}
			}
			return false
		})
		if got != c.want || ok != c.wantOK {
			t.Errorf("%s: firstFreePort(%d) = %d, %v; want %d, %v", c.name, c.from, got, ok, c.want, c.wantOK)
		}
	}
}

// t-f4ea: the exit code and the one stderr line the `canon` launcher sees when the board cannot start on the port.
func TestPortRunRefuses(t *testing.T) {
	// Hold the last port, so "none free" is real. A failed listen means that something else holds it already.
	if ln, err := net.Listen("tcp", "127.0.0.1:65535"); err == nil {
		defer ln.Close()
	}
	oldVersion, oldCommit, oldKey, oldStderr := version, commit, daemonKey, os.Stderr
	t.Cleanup(func() { version, commit, daemonKey, os.Stderr = oldVersion, oldCommit, oldKey, oldStderr })
	for _, c := range []struct {
		arg  string
		code int
		want string
	}{{"70000", 2, "1-65535"}, {"0", 2, "1-65535"}, {"65535", 1, "no free port"}} {
		r, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		os.Stderr = w
		code := Run(oldVersion, oldCommit, oldKey, []string{c.arg})
		os.Stderr = oldStderr
		w.Close()
		out, _ := io.ReadAll(r)
		r.Close()
		if line := string(out); code != c.code || strings.Count(line, "\n") != 1 || !strings.Contains(line, " "+c.arg+" ") || !strings.Contains(line, c.want) {
			t.Errorf("Run(%q) = %d with stderr %q; want %d and one line naming the port and %q", c.arg, code, line, c.code, c.want)
		}
	}
}
