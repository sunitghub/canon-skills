package board

// Protects Factory > Pipeline's light check box (t-6027: POST /api/pipeline op light, GET /api/pipeline's light) and the ticket
// modal's Full check switch (POST /api/ticket/<id>/full_check, the worktree overlay).

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestPipelineLightOp(t *testing.T) {
	id, root := pipelineEnv(t)
	if _, g := pipelineGetReq(id); g["light"] != "off" {
		t.Fatalf("no file: light = %v, want off", g["light"])
	}
	// off with no file writes nothing
	if code, m := post(id, `{"op":"light","on":false}`); code != 200 || m["created"] != false || pipelineFileText(root) != "<none>" {
		t.Fatalf("off with no file = %d %v, file %q", code, m, pipelineFileText(root))
	}
	// on with no file creates it (the no-file short-circuit counts the light line)
	code, m := post(id, `{"op":"light","on":true}`)
	if code != 200 || m["created"] != true || m["light"] != "on" {
		t.Fatalf("on = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: canon-default\n"+pipelineLightNote+"\nlight-check: on\n" {
		t.Fatalf("file = %q", got)
	}
	if out, err := runPipeline("light", "--project", root); err != nil || strings.TrimSpace(out) != "on" {
		t.Fatalf("pipeline.sh light disagrees with the view: %q %v", out, err)
	}
	// other lines are kept; off drops only the light line
	post(id, `{"op":"toggle","id":"mutation-test","on":false}`)
	if code, _ := post(id, `{"op":"light","on":false}`); code != 200 {
		t.Fatalf("off = %d", code)
	}
	if got := pipelineFileText(root); got != "extends: canon-default\noff: [mutation-test]\n" {
		t.Fatalf("off kept the line or dropped another: %q", got)
	}
	if _, g := pipelineGetReq(id); g["light"] != "off" {
		t.Fatalf("view after off = %v", g["light"])
	}
	if out, _ := runPipeline("light", "--project", root); strings.TrimSpace(out) != "off" {
		t.Fatalf("pipeline.sh light after off = %q", out)
	}
	// an explicit off line reads off in both
	os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte("extends: canon-default\nlight-check: off\n"), 0o644)
	if _, g := pipelineGetReq(id); g["light"] != "off" {
		t.Fatalf("explicit off = %v", g["light"])
	}
	if code, _ := post(id, `{"op":"light"}`); code != 400 {
		t.Fatalf("light without on = %d, want 400", code)
	}
}

func TestFullCheckWritesLikeManual(t *testing.T) {
	setupTestProject(t)
	tk := createTicket("full", "task", "open", 2, "", false, "full", false, false, "", nil, "")
	id := tk["id"].(string)
	path := filepath.Join(ticketsDir, id, "ticket.md")
	read := func() string { raw, _ := os.ReadFile(path); return string(raw) }
	if !writeBoolField(id, "full_check", true, "") || strings.Count(read(), "\nfull_check: true\n") != 1 {
		t.Fatalf("full_check ON:\n%s", read())
	}
	if !writeBoolField(id, "full_check", false, "") || strings.Contains(read(), "full_check:") {
		t.Fatalf("full_check OFF:\n%s", read())
	}
	if !apiTicketFullRe.MatchString("/api/ticket/" + id + "/full_check") {
		t.Fatal("the full_check route does not match its literal path")
	}
	if !slices.Contains(ticketOverlayFields, "full_check") || !slices.Contains(ticketOverlayFields, "light") {
		t.Fatalf("a bound worktree ticket's full_check/light must come from the worktree: %v", ticketOverlayFields)
	}
}
