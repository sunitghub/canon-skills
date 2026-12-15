package board

// Protects the project's light check through a Pipeline tab save (t-84b1: the tier sets it, the file's own line is kept, the op is gone)
// and the ticket modal's Full check switch (POST /api/ticket/<id>/full_check, the worktree overlay).

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestPipelineLightLineIsKeptNotSet(t *testing.T) {
	id, root := pipelineEnv(t)
	// t-84b1: the tier sets the light check (Economy on, Balanced off) and the page has no switch for it: the op is gone
	if code, m := post(id, `{"op":"light","on":true}`); code != 400 || !strings.Contains(fmt.Sprint(m["error"]), "op must be toggle, order or reset") {
		t.Fatalf("op light = %d %v, want 400", code, m)
	}
	if got := pipelineFileText(root); got != "<none>" {
		t.Fatalf("a refused op wrote %q", got)
	}
	// a file from before the tiers keeps its light line through a save, and the reader agrees with it
	pipelineWriteFile(t, root, "extends: economy\nlight-check: off\n")
	if code, m := post(id, `{"op":"toggle","id":"mutation-test","on":false}`); code != 200 {
		t.Fatalf("toggle = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: economy\n"+pipelineLightNote+"\nlight-check: off\noff: [mutation-test]\n" {
		t.Fatalf("a save dropped or changed the light line: %q", got)
	}
	if out, err := runPipeline("light", "--project", root); err != nil || strings.TrimSpace(out) != "off" {
		t.Fatalf("pipeline.sh light = %q %v, want off", out, err)
	}
	// no light line: the tier's default
	pipelineWriteFile(t, root, "extends: economy\n")
	if out, _ := runPipeline("light", "--project", root); strings.TrimSpace(out) != "on" {
		t.Fatalf("economy with no light line reads %q, want on", out)
	}
	pipelineWriteFile(t, root, "extends: canon-default\n")
	if out, _ := runPipeline("light", "--project", root); strings.TrimSpace(out) != "off" {
		t.Fatalf("legacy with no light line reads %q, want off", out)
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

// t-323f: GET /api/pipeline's committed: an untracked or modified canon-config/pipeline.yaml makes the close's tree dirty, so the
// Pipeline tab asks for a commit; committed or no git at all, it does not.
func TestPipelineCommitted(t *testing.T) {
	id, root := pipelineEnv(t)
	if _, g := pipelineGetReq(id); g["committed"] != true {
		t.Fatalf("no file: committed = %v, want true", g["committed"])
	}
	post(id, `{"op":"reset"}`) // writes extends: economy
	if _, g := pipelineGetReq(id); insideWorkTree(root) && g["committed"] != false {
		t.Fatalf("untracked file: committed = %v, want false", g["committed"])
	}
	if !insideWorkTree(root) {
		if _, g := pipelineGetReq(id); g["committed"] != true {
			t.Fatalf("no git: committed = %v, want true", g["committed"])
		}
		for _, args := range [][]string{{"init", "-q"}, {"config", "user.email", "t@t"}, {"config", "user.name", "t"}} {
			if _, _, err := gitOutIn(root, 10e9, args...); err != nil {
				t.Fatal(err)
			}
		}
		if _, g := pipelineGetReq(id); g["committed"] != false {
			t.Fatalf("untracked file: committed = %v, want false", g["committed"])
		}
	}
	for _, args := range [][]string{{"add", "canon-config/pipeline.yaml"}, {"commit", "-qm", "pipeline"}} {
		if _, stderr, err := gitOutIn(root, 10e9, args...); err != nil {
			t.Fatalf("git %v: %v %s", args, err, stderr)
		}
	}
	if _, g := pipelineGetReq(id); g["committed"] != true {
		t.Fatalf("committed file: committed = %v, want true", g["committed"])
	}
	post(id, `{"op":"toggle","id":"mutation-test","on":false}`)
	if _, g := pipelineGetReq(id); g["committed"] != false {
		t.Fatalf("modified file: committed = %v, want false", g["committed"])
	}
	if !strings.Contains(pipelineFileText(root), "off:") {
		t.Fatalf("the toggle did not write: %q", pipelineFileText(root))
	}
}
