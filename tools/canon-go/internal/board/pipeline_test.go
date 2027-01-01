package board

// t-3a58: Factory > Pipeline, the board's GET and POST /api/pipeline. Prod path: the Cockpit's Factory page reads and writes a
// project's canon-config/pipeline.yaml through these routes, with the real tools/pipeline.sh as the one reader.

import (
	"canon/internal/common"
	"canon/internal/walk"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

const pipelineOrigin = "http://127.0.0.1:8423"

// tierStub is the head of a stubbed reader: the board's `tier --project <root> --nodes` run (t-84b1) answers Balanced with no node rows.
const tierStub = "if [ \"$1\" = tier ]; then printf 'tier\\tbalanced\\n'; exit 0; fi\n"

// pipelineEnv pins CANON_HOME and the reader (the repo's real tools/pipeline.sh) and registers one project; it returns its id and root.
func pipelineEnv(t *testing.T) (id, root string) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("tools/pipeline.sh runs through Git Bash on Windows (pipeline.cmd); this suite stubs nothing there")
	}
	if _, err := exec.LookPath("bash"); err != nil {
		t.Skip("bash is not installed")
	}
	sh, err := filepath.Abs("../../../pipeline.sh")
	if err != nil || !exists(sh) {
		t.Fatalf("tools/pipeline.sh not found at %s", sh)
	}
	home := t.TempDir()
	t.Setenv("CANON_HOME", filepath.Join(home, ".canon"))
	t.Setenv("PIPELINE_BIN", sh)
	seed, err := filepath.Abs("../../../sprint-check-app/model-tiers.json") // t-84b1: tier names and the person's Model tier come from the seed
	if err != nil || !exists(seed) {
		t.Fatalf("model-tiers.json not found at %s", seed)
	}
	oldSeed := modelTiersPath
	modelTiersPath = seed
	t.Cleanup(func() { modelTiersPath = oldSeed })
	root, err = filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(registryDir(), 0o755); err != nil {
		t.Fatal(err)
	}
	pinModelTier(t, "balanced") // t-90c6: most cases here were written for a project on Balanced; a case about the Model tier pins its own
	id = "abc123def456"
	reg, _ := json.Marshal([]registryProject{{ID: id, Path: root, Name: "p"}})
	if err := os.WriteFile(registryFile(), reg, 0o644); err != nil {
		t.Fatal(err)
	}
	return id, root
}

// pinModelTier writes the person's registry (CANON_HOME) with a canon preset's own picks, so pipelineUserTier answers that tier; "custom"
// is the shipped picks with one step changed (matches no preset: economy). It asserts the answer, so a preset table change fails here.
func pinModelTier(t *testing.T, tier string) {
	t.Helper()
	doc := loadModelTiers()
	delete(doc, "checks_tier") // t-525d: no stored checks tier, so the answer is the matched preset (the file's picks)
	agents := []map[string]string{{"id": "claude", "label": common.TierAgentLabel["claude"]}}
	defaults, _ := doc["defaults"].(map[string]any)
	want := tier
	if tier == "custom" {
		want = "economy"
		per, _ := defaults["build"].(map[string]any)
		per["claude"] = "claude-haiku-5-5"
	} else {
		for _, p := range presetsView(doc, agents) {
			if p["id"] != tier {
				continue
			}
			picks, _ := p["picks"].(map[string]map[string]string)
			for step, byAgent := range picks {
				per, _ := defaults[step].(map[string]any)
				for ag, id := range byAgent {
					per[ag] = id
				}
			}
		}
	}
	out, _ := json.Marshal(doc)
	if err := os.MkdirAll(filepath.Dir(modelTiersUserFile()), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(modelTiersUserFile(), out, 0o644); err != nil {
		t.Fatal(err)
	}
	if got := pipelineUserTier(); got != want {
		t.Fatalf("pinModelTier(%s): pipelineUserTier = %s, want %s", tier, got, want)
	}
}

func pipelineGetReq(project string) (int, map[string]any) {
	req := httptest.NewRequest(http.MethodGet, "/api/pipeline?project="+project, nil)
	req.Header.Set("Origin", pipelineOrigin)
	w := httptest.NewRecorder()
	handleGet(w, req)
	var m map[string]any
	json.Unmarshal(w.Body.Bytes(), &m)
	return w.Code, m
}

func pipelinePostReq(project, origin, ctype, body string, hdr ...string) (int, map[string]any) {
	req := httptest.NewRequest(http.MethodPost, "/api/pipeline?project="+project, strings.NewReader(body))
	if ctype != "" {
		req.Header.Set("Content-Type", ctype)
	}
	if origin != "" {
		req.Header.Set("Origin", origin)
	}
	for i := 0; i+1 < len(hdr); i += 2 {
		req.Header.Set(hdr[i], hdr[i+1])
	}
	w := httptest.NewRecorder()
	handlePost(w, req)
	var m map[string]any
	json.Unmarshal(w.Body.Bytes(), &m)
	return w.Code, m
}

func post(project, body string) (int, map[string]any) {
	return pipelinePostReq(project, pipelineOrigin, "application/json", body)
}

func pipelineFileText(root string) string {
	b, err := os.ReadFile(filepath.Join(root, "canon-config", "pipeline.yaml"))
	if err != nil {
		return "<none>"
	}
	return string(b)
}

// treeDigest hashes every file and folder name under root, so "nothing was written" is one comparison.
func treeDigest(t *testing.T, root string) string {
	t.Helper()
	h := sha256.New()
	filepath.Walk(root, func(p string, info os.FileInfo, err error) error {
		if err != nil {
			return nil
		}
		rel, _ := filepath.Rel(root, p)
		fmt.Fprintf(h, "%s|%v|%d\n", rel, info.Mode(), info.Size())
		if info.Mode().IsRegular() {
			b, _ := os.ReadFile(p)
			h.Write(b)
		}
		return nil
	})
	return fmt.Sprintf("%x", h.Sum(nil))
}

func nodeIDs(m map[string]any) []string {
	var out []string
	l, _ := m["nodes"].([]any)
	for _, n := range l {
		out = append(out, n.(map[string]any)["id"].(string))
	}
	return out
}

func TestPipelineGetDefaultCreatesNothing(t *testing.T) {
	id, root := pipelineEnv(t)
	before := treeDigest(t, root)
	code, m := pipelineGetReq(id)
	if code != 200 || m["ok"] != true || m["exists"] != false || m["changed"] != false {
		t.Fatalf("GET with no file = %d %v", code, m)
	}
	ids := strings.Join(nodeIDs(m), " ")
	want := "start plan spec-check approve-plan build your-test code-simplifier code-reviewer doc-audit skill-eval break-it reviewer security-review mutation-test fast-evidence eval test-stamp close"
	if ids != want {
		t.Fatalf("nodes = %q, want %q", ids, want)
	}
	if treeDigest(t, root) != before {
		t.Fatal("a GET wrote into the project")
	}
}

// t-836a (C9): Factory > Pipeline's Rules section reads this field: every rule `sprint rules` lists, session rules with no node.
func TestPipelineGetListsEveryRule(t *testing.T) {
	id, _ := pipelineEnv(t)
	_, m := pipelineGetReq(id)
	rules, _ := m["rules"].([]any)
	if len(rules) != len(walk.SessionRules)+len(walk.NodeRules) {
		t.Fatalf("rules = %d rows, want %d", len(rules), len(walk.SessionRules)+len(walk.NodeRules))
	}
	first, _ := rules[0].(map[string]any)
	if n, ok := first["nodes"].([]any); !ok || len(n) != 0 || first["id"] != walk.SessionRules[0].ID {
		t.Fatalf("first rule = %v, want the first session rule with an empty node list", first)
	}
	for _, r := range rules {
		row := r.(map[string]any)
		if row["id"] == "" || row["when"] == "" || row["does"] == "" {
			t.Fatalf("a rule row with an empty field: %v", row)
		}
	}
}

func TestPipelineToggleFirstWriteThenNot(t *testing.T) {
	id, root := pipelineEnv(t)
	code, m := post(id, `{"op":"toggle","id":"mutation-test","on":false}`)
	if code != 200 || m["ok"] != true || m["created"] != true {
		t.Fatalf("first toggle = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\noff: [mutation-test]\n" {
		t.Fatalf("file = %q", got)
	}
	code, m = post(id, `{"op":"toggle","id":"break-it","on":false}`)
	if code != 200 || m["created"] != false {
		t.Fatalf("second toggle = %d %v (the OK dialog must open only for the creating change)", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\noff: [break-it, mutation-test]\n" {
		t.Fatalf("file = %q", got)
	}
	if out, err := runPipeline("check", "--project", root); err != nil || !strings.Contains(out, "ok") {
		t.Fatalf("the reader refuses what the tab wrote: %q %v", out, err)
	}
	// switching both back on leaves the file as canon's default (it exists, so it is rewritten, not deleted)
	post(id, `{"op":"toggle","id":"break-it","on":true}`)
	post(id, `{"op":"toggle","id":"mutation-test","on":true}`)
	if got := pipelineFileText(root); got != "extends: balanced\n" {
		t.Fatalf("file after both are back on = %q", got)
	}
	_, g := pipelineGetReq(id)
	if g["changed"] != false || g["exists"] != true || g["can_reset"] != true {
		t.Fatalf("view = %v", g)
	}
}

func TestPipelineToggleToSameStateWithNoFileCreatesNone(t *testing.T) {
	id, root := pipelineEnv(t)
	before := treeDigest(t, root)
	if code, m := post(id, `{"op":"toggle","id":"mutation-test","on":true}`); code != 200 || m["created"] != false {
		t.Fatalf("a no-op toggle = %d %v", code, m)
	}
	if treeDigest(t, root) != before {
		t.Fatal("a toggle that changes nothing created a file")
	}
}

func TestPipelineOrder(t *testing.T) {
	id, root := pipelineEnv(t)
	code, m := post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`)
	if code != 200 || m["created"] != true {
		t.Fatalf("order = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n" {
		t.Fatalf("file = %q", got)
	}
	_, g := pipelineGetReq(id)
	if g["changed"] != true || !strings.HasPrefix(strings.Join(nodeIDs(g), " "), "start plan spec-check approve-plan build your-test doc-audit code-reviewer code-simplifier") {
		t.Fatalf("view after order = %v", g)
	}
	// putting the default order back: the file is rewritten without the wrapup-order line
	post(id, `{"op":"order","wrapup":["code-simplifier","code-reviewer","doc-audit"]}`)
	if got := pipelineFileText(root); got != "extends: balanced\n" {
		t.Fatalf("file after the default order = %q", got)
	}
}

func TestPipelineReset(t *testing.T) {
	id, root := pipelineEnv(t)
	// t-90c6: a project with no file already runs the person's Model tier, so Reset has nothing to write
	if code, m := post(id, `{"op":"reset"}`); code != 200 || m["created"] != false || m["tier"] != "balanced" || m["follows"] != true {
		t.Fatalf("reset with no file = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "<none>" {
		t.Fatalf("file after the first Reset = %q", got)
	}
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`)
	if code, m := post(id, `{"op":"reset"}`); code != 200 || m["changed"] != false {
		t.Fatalf("reset = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\n" {
		t.Fatalf("file after Reset = %q", got)
	}
}

func TestPipelineRefusalsLeaveTheTreeAlone(t *testing.T) {
	id, root := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"break-it","on":false}`)
	before := treeDigest(t, root)
	big := `{"op":"reset","id":"` + strings.Repeat("a", 17000) + `"}`
	cases := []struct {
		name, body, want string
		code             int
	}{
		{"locked node", `{"op":"toggle","id":"eval","on":false}`, "node 'eval' is locked", 400},
		{"locked security-review", `{"op":"toggle","id":"security-review","on":false}`, "node 'security-review' is locked", 400},
		{"unknown node", `{"op":"toggle","id":"repo-check","on":false}`, "unknown node 'repo-check'", 400},
		{"path in id", `{"op":"toggle","id":"../x","on":false}`, "bad node id", 400},
		{"command in id", `{"op":"toggle","id":"$(touch PWNED)","on":false}`, "bad node id", 400},
		{"escape in id", "{\"op\":\"toggle\",\"id\":\"\\u001b[31mx\",\"on\":false}", "bad node id", 400},
		{"empty id", `{"op":"toggle","id":"","on":false}`, "bad node id", 400},
		{"no on", `{"op":"toggle","id":"skill-eval"}`, "toggle needs on", 400},
		{"on is a string", `{"op":"toggle","id":"skill-eval","on":"false"}`, "bad request body", 400},
		{"fake op", `{"op":"delete"}`, "op must be", 400},
		{"empty op", `{}`, "op must be", 400},
		{"null body", `null`, "bad request body", 400},
		{"array body", `[]`, "bad request body", 400},
		{"number body", `5`, "bad request body", 400},
		{"unknown field", `{"op":"reset","path":"/etc"}`, "bad request body", 400},
		{"trailing data", `{"op":"reset"}{"op":"reset"}`, "bad request body", 400},
		{"empty body", ``, "bad request body", 400},
		{"wrapup too short", `{"op":"order","wrapup":["doc-audit"]}`, "wrapup must list exactly: code-simplifier, code-reviewer, doc-audit", 400},
		{"wrapup outside the group", `{"op":"order","wrapup":["doc-audit","code-reviewer","reviewer"]}`, "wrapup must list exactly", 400},
		{"wrapup duplicate", `{"op":"order","wrapup":["doc-audit","doc-audit","code-reviewer"]}`, "wrapup must list exactly", 400},
		{"body over 16 KB", big, "over 16 KB", 413},
	}
	for _, c := range cases {
		code, m := post(id, c.body)
		msg, _ := m["error"].(string)
		if code != c.code || !strings.Contains(msg, c.want) {
			t.Errorf("%s: %d %q, want %d containing %q", c.name, code, msg, c.code, c.want)
		}
		if strings.ContainsAny(msg, "\x1b$(") && c.name != "unknown node" {
			t.Errorf("%s: the refusal echoes client text: %q", c.name, msg)
		}
		if treeDigest(t, root) != before {
			t.Errorf("%s: the project changed", c.name)
		}
	}
	// who may ask
	for _, c := range []struct {
		name, origin, ctype string
		hdr                 []string
		project             string
		code                int
	}{
		{"no Origin", "", "application/json", nil, id, 403},
		{"foreign Origin", "http://evil.example", "application/json", nil, id, 403},
		{"cross-site fetch", pipelineOrigin, "application/json", []string{"Sec-Fetch-Site", "cross-site"}, id, 403},
		{"not JSON", pipelineOrigin, "text/plain", nil, id, 415},
		{"no content type", pipelineOrigin, "", nil, id, 415},
		{"unknown project", pipelineOrigin, "application/json", nil, "ffffffffffff", 400},
	} {
		code, _ := pipelinePostReq(c.project, c.origin, c.ctype, `{"op":"reset"}`, c.hdr...)
		if code != c.code {
			t.Errorf("%s: %d, want %d", c.name, code, c.code)
		}
		if treeDigest(t, root) != before {
			t.Errorf("%s: the project changed", c.name)
		}
	}
	// a GET is cross-site refused too (it runs a tool)
	req := httptest.NewRequest(http.MethodGet, "/api/pipeline?project="+id, nil)
	req.Header.Set("Origin", "http://evil.example")
	w := httptest.NewRecorder()
	handleGet(w, req)
	if w.Code != 403 {
		t.Errorf("GET with a foreign Origin = %d, want 403", w.Code)
	}
}

func TestPipelineSymlinksAreNeverFollowed(t *testing.T) {
	id, root := pipelineEnv(t)
	outside := t.TempDir()
	// canon-config is a symlink to a folder elsewhere
	if err := os.Symlink(outside, filepath.Join(root, "canon-config")); err != nil {
		t.Skip("symlinks are not available: " + err.Error())
	}
	before := treeDigest(t, outside)
	for _, body := range []string{`{"op":"toggle","id":"skill-eval","on":false}`, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`, `{"op":"reset"}`} {
		if code, m := post(id, body); code != 409 {
			t.Errorf("%s through a symlinked canon-config = %d %v, want 409", body, code, m)
		}
	}
	if treeDigest(t, outside) != before {
		t.Fatal("a write went through the symlinked folder")
	}
	if _, g := pipelineGetReq(id); g["ok"] != false || !strings.Contains(fmt.Sprint(g["error"]), "not a plain folder") {
		t.Fatalf("GET with a symlinked folder = %v", g)
	}
	os.Remove(filepath.Join(root, "canon-config"))
	// pipeline.yaml is a symlink to a file elsewhere
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	victim := filepath.Join(outside, "victim.txt")
	os.WriteFile(victim, []byte("keep me\n"), 0o644)
	if err := os.Symlink(victim, filepath.Join(root, "canon-config", "pipeline.yaml")); err != nil {
		t.Skip("symlinks are not available")
	}
	for _, body := range []string{`{"op":"toggle","id":"skill-eval","on":false}`, `{"op":"reset"}`} {
		if code, _ := post(id, body); code != 409 {
			t.Errorf("%s through a symlinked file = %d, want 409", body, code)
		}
	}
	if b, _ := os.ReadFile(victim); string(b) != "keep me\n" {
		t.Fatalf("the symlink target was rewritten: %q", b)
	}
	// pipeline.yaml is a folder
	os.Remove(filepath.Join(root, "canon-config", "pipeline.yaml"))
	os.Mkdir(filepath.Join(root, "canon-config", "pipeline.yaml"), 0o755)
	if code, _ := post(id, `{"op":"reset"}`); code != 409 {
		t.Errorf("Reset on a folder named pipeline.yaml = %d, want 409", code)
	}
}

func TestPipelineMalformedFileIsOnlyRepairedByReset(t *testing.T) {
	id, root := pipelineEnv(t)
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	bad := "extends: canon-default\nthis is not a pipeline\n"
	os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte(bad), 0o644)
	_, g := pipelineGetReq(id)
	if g["ok"] != false || !strings.Contains(fmt.Sprint(g["error"]), "unsupported line") || g["can_reset"] != true || g["nodes"] != nil {
		t.Fatalf("GET with a malformed file = %v", g)
	}
	if code, m := post(id, `{"op":"toggle","id":"skill-eval","on":false}`); code != 400 || !strings.Contains(fmt.Sprint(m["error"]), "unsupported line") {
		t.Fatalf("toggle on a malformed file = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != bad {
		t.Fatalf("a refused toggle changed the file: %q", got)
	}
	if code, m := post(id, `{"op":"reset"}`); code != 200 || m["ok"] != true {
		t.Fatalf("Reset on a malformed file = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\n" { // t-84b1: Reset writes the person's Model tier
		t.Fatalf("file after Reset = %q", got)
	}
}

func TestPipelineAFailedProofLeavesTheFileAndNoTempFile(t *testing.T) {
	id, root := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"break-it","on":false}`)
	want := pipelineFileText(root)
	real := os.Getenv("PIPELINE_BIN")
	stub := filepath.Join(t.TempDir(), "pipeline-stub.sh")
	// refuses the scratch project the proof resolves, passes everything else to the real reader
	os.WriteFile(stub, []byte("#!/usr/bin/env bash\ncase \"$*\" in *canon-pipeline-*) echo 'pipeline: forced refusal' >&2; exit 2;; esac\nexec '"+real+"' \"$@\"\n"), 0o755)
	t.Setenv("PIPELINE_BIN", stub)
	code, m := post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	if code != 500 || !strings.Contains(fmt.Sprint(m["error"]), "nothing written") || !strings.Contains(fmt.Sprint(m["error"]), "forced refusal") {
		t.Fatalf("a refused proof = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != want {
		t.Fatalf("the file changed after a failed proof: %q", got)
	}
	entries, _ := os.ReadDir(filepath.Join(root, "canon-config"))
	if len(entries) != 1 {
		t.Fatalf("a temp file was left behind: %v", entries)
	}
}

func TestPipelineRunsTheResolvedTool(t *testing.T) {
	id, _ := pipelineEnv(t)
	stub := filepath.Join(t.TempDir(), "stub.sh")
	os.WriteFile(stub, []byte("#!/usr/bin/env bash\n"+tierStub+"printf '10\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tAlways\\t-\\t-\\t-\\t-\\t-\\t-\\n20\\tx-gate\\tgate\\toff\\topen\\twrapup\\tw\\tp.md\\t-\\tlite\\t-\\t-\\t-\\t-\\t-\\n'\n"), 0o755)
	t.Setenv("PIPELINE_BIN", stub)
	_, g := pipelineGetReq(id)
	if strings.Join(nodeIDs(g), " ") != "start x-gate" {
		t.Fatalf("the board did not run the resolved tool: %v", g)
	}
	n := g["nodes"].([]any)[1].(map[string]any)
	if n["skip_on"] != "lite" || n["only"] != nil { // t-51c6: the skip metadata reaches the page
		t.Fatalf("skip_on/only = %v", n)
	}
	if n["on"] != false || n["group"] != "wrapup" || n["when"] != "w" || n["prompt"] != "p.md" {
		t.Fatalf("node fields = %v", n)
	}
	// a tool that prints something this page cannot read is an error, never a half list
	os.WriteFile(stub, []byte("#!/usr/bin/env bash\n"+tierStub+"echo 'one field'\n"), 0o755)
	if _, g := pipelineGetReq(id); g["ok"] != false || g["nodes"] != nil {
		t.Fatalf("an unreadable line = %v", g)
	}
	// a hostile id on a line is refused, not passed to the page
	os.WriteFile(stub, []byte("#!/usr/bin/env bash\n"+tierStub+"printf '10\\tbad id\\tstep\\ton\\topen\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\n'\n"), 0o755)
	if _, g := pipelineGetReq(id); g["ok"] != false {
		t.Fatalf("a hostile id was accepted: %v", g)
	}
}

func TestPipelineWindowsWrapperMatchesTkt(t *testing.T) {
	tkt, err1 := os.ReadFile("../../../tkt.cmd")
	pipe, err2 := os.ReadFile("../../../pipeline.cmd")
	if err1 != nil || err2 != nil {
		t.Fatalf("tools/tkt.cmd or tools/pipeline.cmd is missing: %v %v", err1, err2)
	}
	want := strings.Replace(string(tkt), `set "SCRIPT=%~dp0tkt"`, `set "SCRIPT=%~dp0pipeline.sh"`, 1)
	if string(pipe) != want {
		t.Fatalf("tools/pipeline.cmd differs from tools/tkt.cmd by more than the script name")
	}
}

func TestPipelineRouteDefaultsToNotFound(t *testing.T) {
	id, _ := pipelineEnv(t)
	for _, path := range []string{"/api/pipeline/other", "/api/pipelines", "/api/pipeline/"} {
		req := httptest.NewRequest(http.MethodGet, path+"?project="+id, nil)
		req.Header.Set("Origin", pipelineOrigin)
		w := httptest.NewRecorder()
		handleGet(w, req)
		if path == "/api/pipeline/" { // the trailing slash is trimmed like every route's
			if w.Code != 200 {
				t.Errorf("GET %s = %d, want 200", path, w.Code)
			}
			continue
		}
		if w.Code != http.StatusNotFound {
			t.Errorf("GET %s = %d, want 404", path, w.Code)
		}
	}
}

func TestPipelineWriteLogsOneSettingChanged(t *testing.T) {
	id, _ := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	home := os.Getenv("CANON_HOME")
	files, _ := filepath.Glob(filepath.Join(home, "events", "*.jsonl"))
	var all string
	for _, f := range files {
		b, _ := os.ReadFile(f)
		all += string(b)
	}
	if !strings.Contains(all, `"kind":"setting.changed"`) || !strings.Contains(all, `"name":"pipeline.toggle"`) || !strings.Contains(all, `"new":"off=skill-eval"`) {
		t.Fatalf("no setting.changed line for the toggle in %q", all)
	}
	if strings.Count(all, `"name":"pipeline.toggle"`) != 1 {
		t.Fatalf("expected one line, got: %q", all)
	}
}

// break-it (t-3a58): a request's keys are exact and unique, and nothing may trail the object.
func TestPipelineRequestKeysAreStrict(t *testing.T) {
	id, root := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"break-it","on":false}`)
	before := treeDigest(t, root)
	for name, body := range map[string]string{
		"upper-case keys": `{"OP":"toggle","ID":"doc-audit","On":false}`,
		"mixed-case key":  `{"op":"toggle","Id":"doc-audit","on":false}`,
		"duplicate op":    `{"op":"toggle","op":"reset"}`,
		"duplicate id":    `{"op":"toggle","id":"doc-audit","id":"skill-eval","on":false}`,
		"template ID":     `{"op":"template","ID":"trimmed-close"}`,
		"trailing brace":  `{"op":"reset"}}`,
		"trailing text":   `{"op":"reset"} x`,
		"trailing array":  `{"op":"reset"}[]`,
		"null body":       `null`,
	} {
		code, m := post(id, body)
		if code != 400 || !strings.Contains(fmt.Sprint(m["error"]), "bad request body") {
			t.Errorf("%s: %d %v, want 400 bad request body", name, code, m)
		}
		if treeDigest(t, root) != before {
			t.Errorf("%s: the project changed", name)
		}
	}
	// whitespace around a good body is fine
	if code, _ := post(id, " \n{\"op\":\"reset\"}\r\n "); code != 200 {
		t.Errorf("a well-formed body with surrounding whitespace = %d, want 200", code)
	}
}

// break-it (t-3a58): a file over 64 KB is refused by the reader, and Reset still repairs it (it is a regular file the page may rewrite).
func TestPipelineOversizeFileIsRepairedByReset(t *testing.T) {
	id, root := pipelineEnv(t)
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	big := "extends: canon-default\n" + strings.Repeat("# padding padding padding padding padding\n", 3000)
	os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte(big), 0o644)
	_, g := pipelineGetReq(id)
	if g["ok"] != false || g["can_reset"] != true || !strings.Contains(fmt.Sprint(g["error"]), "over 65536 bytes") {
		t.Fatalf("GET with an oversize file = %v", g)
	}
	if code, _ := post(id, `{"op":"toggle","id":"skill-eval","on":false}`); code != 400 {
		t.Fatalf("toggle on an oversize file = %d, want 400", code)
	}
	if got := pipelineFileText(root); got != big {
		t.Fatal("a refused toggle changed the oversize file")
	}
	if code, m := post(id, `{"op":"reset"}`); code != 200 || m["ok"] != true {
		t.Fatalf("Reset on an oversize file = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\n" {
		t.Fatalf("file after Reset = %q", got)
	}
}

// break-it (t-3a58): a registered path that is empty or relative is not a project root: nothing is written relative to the board's cwd.
func TestPipelineRefusesARegisteredPathThatIsNotAbsolute(t *testing.T) {
	_, _ = pipelineEnv(t)
	cwd := t.TempDir()
	t.Chdir(cwd)
	os.MkdirAll(filepath.Join(cwd, "rel", "canon-config"), 0o755) // a write relative to the cwd would succeed, so only the refusal keeps the tree still
	reg, _ := json.Marshal([]registryProject{{ID: "emptyempty01", Path: "", Name: "n"}, {ID: "relativerel02", Path: "rel", Name: "n"}})
	os.WriteFile(registryFile(), reg, 0o644)
	before := treeDigest(t, cwd)
	for _, p := range []string{"emptyempty01", "relativerel02"} {
		if code, _ := post(p, `{"op":"toggle","id":"skill-eval","on":false}`); code != 400 {
			t.Errorf("POST for registered path of %s = %d, want 400", p, code)
		}
		req := httptest.NewRequest(http.MethodGet, "/api/pipeline?project="+p, nil)
		req.Header.Set("Origin", pipelineOrigin)
		w := httptest.NewRecorder()
		handleGet(w, req)
		if w.Code != 400 {
			t.Errorf("GET for registered path of %s = %d, want 400", p, w.Code)
		}
	}
	if treeDigest(t, cwd) != before {
		t.Fatal("a request wrote relative to the board's working directory")
	}
}

// ── mutation sweep survivors (t-3a58): the response's every field, the helpers, the boundaries and the messages ──

func TestPipelineReplyCarriesEveryField(t *testing.T) {
	id, root := pipelineEnv(t)
	tiers := filepath.Join(t.TempDir(), "model-tiers.json")
	os.WriteFile(tiers, []byte(`{"defaults":{"eval":{"anthropic":"claude-sonnet-5"}},"copilot_models":[{"id":"claude-sonnet-5","name":"Claude Sonnet 5"}],"models":{"anthropic":[{"id":"other","name":"Other"},{"id":"claude-sonnet-5","name":"Claude Sonnet 5"}]}}`), 0o644)
	old := modelTiersPath
	modelTiersPath = tiers
	defer func() { modelTiersPath = old }()
	os.Remove(modelTiersUserFile()) // t-90c6: the pinned registry would win over this old-shape seed
	_, g := pipelineGetReq(id)
	nodes := g["nodes"].([]any)
	by := map[string]map[string]any{}
	for _, n := range nodes {
		m := n.(map[string]any)
		by[m["id"].(string)] = m
	}
	sk := by["skill-eval"]
	if sk["kind"] != "gate" || sk["order"] != float64(60) || sk["on"] != true || sk["locked"] != false || sk["when"] != "a skill or gate agent changed (tools/skill-eval-scope.sh)" || sk["prompt"] != "skills/skill-eval/SKILL.md" {
		t.Fatalf("skill-eval = %v", sk)
	}
	if _, has := sk["group"]; has {
		t.Errorf("a node outside the group carries a group: %v", sk)
	}
	if _, has := sk["reason"]; has {
		t.Errorf("an open node carries a reason (the placeholder dash leaked): %v", sk)
	}
	if mt := fmt.Sprint(by["mutation-test"]["when"]); !strings.Contains(mt, "needs python3") {
		t.Errorf("mutation-test says nothing about python3: %q", mt)
	}
	st := by["start"]
	if st["locked"] != true || st["reason"] != "Always runs: every sprint starts with a ticket and a plan." {
		t.Fatalf("start = %v", st)
	}
	if _, has := st["when"]; has {
		t.Errorf("a node with no condition carries a when: %v", st)
	}
	if by["doc-audit"]["group"] != "wrapup" {
		t.Errorf("doc-audit group = %v", by["doc-audit"]["group"])
	}
	// the Admin default model is shown on reviewer and eval only, with its registry name and source; t-8f6d: each row names its own
	// step's default and lists every agent's pick (this registry is in the old shape, so it is read migrated: both agents get the old pick)
	// t-9b13: spec-check names the Spec check default (an old-shape file reads it from the old Review & Eval pick, as the reviewer)
	for nid, src := range map[string]string{"spec-check": "Admin > Model tiers > Spec check default", "reviewer": "Admin > Model tiers > Reviewer default", "eval": "Admin > Model tiers > Evaluator default"} {
		m, _ := by[nid]["model"].(map[string]any)
		if m == nil || m["id"] != "claude-sonnet-5" || m["name"] != "Claude Sonnet 5" || m["source"] != src {
			t.Errorf("%s model = %v", nid, by[nid]["model"])
			continue
		}
		ag, _ := m["agents"].([]any)
		if len(ag) != 2 || ag[0].(map[string]any)["agent"] != "Claude Code" || ag[1].(map[string]any)["agent"] != "Copilot CLI" || ag[1].(map[string]any)["name"] != "Claude Sonnet 5" {
			t.Errorf("%s agents = %v", nid, m["agents"])
		}
	}
	for _, nid := range []string{"break-it", "start", "code-reviewer", "security-review", "mutation-test"} {
		if _, has := by[nid]["model"]; has {
			t.Errorf("%s shows a model", nid)
		}
	}
	// no Admin default: no model at all
	os.WriteFile(tiers, []byte(`{"defaults":{"reviewer":{},"evaluator":{}},"models":{"anthropic":[]}}`), 0o644)
	_, g = pipelineGetReq(id)
	for _, n := range g["nodes"].([]any) {
		if _, has := n.(map[string]any)["model"]; has {
			t.Fatalf("a model without an Admin default: %v", n)
		}
	}
	// a default whose id is not in the registry shows the id as its name
	os.WriteFile(tiers, []byte(`{"defaults":{"reviewer":{"claude":"claude-x"}},"models":{"anthropic":[]}}`), 0o644)
	_, g = pipelineGetReq(id)
	for _, n := range g["nodes"].([]any) {
		m := n.(map[string]any)
		if m["id"] == "reviewer" && m["model"].(map[string]any)["name"] != "claude-x" {
			t.Fatalf("model name fallback = %v", m["model"])
		}
	}
	if g["file"] != "canon-config/pipeline.yaml" || g["exists"] != false || g["can_reset"] != false || g["text"] != "" {
		t.Fatalf("view fields = %v", g)
	}
	// a file in place: text (CR removed), can_reset, exists
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte("extends: canon-default\r\noff: [skill-eval]\r\n"), 0o644)
	_, g = pipelineGetReq(id)
	if g["exists"] != true || g["can_reset"] != true || g["text"] != "extends: canon-default\noff: [skill-eval]\n" || g["changed"] != true {
		t.Fatalf("view with a CRLF file = %v", g)
	}
	// a folder with no file: not a file, not a problem
	os.Remove(filepath.Join(root, "canon-config", "pipeline.yaml"))
	_, g = pipelineGetReq(id)
	if g["ok"] != true || g["exists"] != false || g["can_reset"] != false {
		t.Fatalf("view with an empty canon-config = %v", g)
	}
}

func TestPipelineViewFlagsAProblemFileAsExistingOrNot(t *testing.T) {
	id, root := pipelineEnv(t)
	outside := t.TempDir()
	os.Symlink(outside, filepath.Join(root, "canon-config"))
	if _, g := pipelineGetReq(id); g["exists"] != false || g["can_reset"] != false || g["ok"] != false {
		t.Fatalf("symlinked folder view = %v", g)
	}
	os.Remove(filepath.Join(root, "canon-config"))
	os.Mkdir(filepath.Join(root, "canon-config"), 0o755)
	os.Mkdir(filepath.Join(root, "canon-config", "pipeline.yaml"), 0o755)
	if _, g := pipelineGetReq(id); g["exists"] != false || g["can_reset"] != false || g["ok"] != false || !strings.Contains(fmt.Sprint(g["error"]), "not a plain file") {
		t.Fatalf("folder-as-file view = %v", g)
	}
}

func TestPipelineFileSizeBoundary(t *testing.T) {
	id, root := pipelineEnv(t)
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	file := filepath.Join(root, "canon-config", "pipeline.yaml")
	head := "extends: canon-default\n"
	pad := func(n int) string { // short comment lines (the reader refuses a line over 400 characters), n bytes in all
		b := head
		for len(b) < n {
			b += "#" + strings.Repeat("x", 60) + "\n"
		}
		return b[:n-1] + "\n"
	}
	os.WriteFile(file, []byte(pad(pipelineFileMax)), 0o644) // exactly 64 KB: read and accepted
	if _, g := pipelineGetReq(id); g["ok"] != true || len(fmt.Sprint(g["text"])) != pipelineFileMax {
		t.Fatalf("a 64 KB file = ok %v, text %d bytes", g["ok"], len(fmt.Sprint(g["text"])))
	}
	os.WriteFile(file, []byte(pad(pipelineFileMax+1)), 0o644) // one byte over: the reader refuses it by name, text is not read
	if _, g := pipelineGetReq(id); g["ok"] != false || g["text"] != "" || !strings.Contains(fmt.Sprint(g["error"]), "over 65536 bytes") {
		t.Fatalf("a 64 KB + 1 file = %v", g)
	}
}

func TestPipelineMessagesAndFlagsOfRefusals(t *testing.T) {
	id, root := pipelineEnv(t)
	for _, body := range []string{`{"op":"toggle","id":"eval","on":false}`, `{"op":"delete"}`, `bad`} {
		if code, m := post(id, body); code != 400 || m["ok"] != false {
			t.Errorf("%s: %d ok=%v, want a 400 with ok:false", body, code, m["ok"])
		}
	}
	for _, c := range []struct{ origin, want string }{{"", "forbidden"}, {"http://evil.example", "forbidden"}} {
		req := httptest.NewRequest(http.MethodPost, "/api/pipeline?project="+id, strings.NewReader(`{"op":"reset"}`))
		req.Header.Set("Content-Type", "application/json")
		if c.origin != "" {
			req.Header.Set("Origin", c.origin)
		}
		w := httptest.NewRecorder()
		handlePost(w, req)
		if w.Code != 403 || !strings.Contains(w.Body.String(), c.want) {
			t.Errorf("origin %q = %d %q", c.origin, w.Code, w.Body.String())
		}
	}
	if code, m := pipelinePostReq(id, pipelineOrigin, "text/plain", `{"op":"reset"}`); code != 415 || !strings.Contains(fmt.Sprint(m["error"]), "expected application/json") || m["ok"] != false {
		t.Errorf("wrong content type = %d %v", code, m)
	}
	req := httptest.NewRequest(http.MethodPost, "/api/pipeline?project=ffffffffffff", strings.NewReader(`{"op":"reset"}`))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Origin", pipelineOrigin)
	w := httptest.NewRecorder()
	handlePost(w, req)
	if w.Code != 400 || !strings.Contains(w.Body.String(), "unknown project") {
		t.Errorf("unknown project = %d %q", w.Code, w.Body.String())
	}
	// the permutation refusal names the group in order
	post(id, `{"op":"toggle","id":"break-it","on":false}`)
	if code, m := post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","reviewer"]}`); code != 400 || fmt.Sprint(m["error"]) != "wrapup must list exactly: code-simplifier, code-reviewer, doc-audit" {
		t.Errorf("permutation refusal = %d %v", code, m)
	}
	_ = root
}

func TestPipelineOrderKeepsTheOffList(t *testing.T) {
	id, root := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	post(id, `{"op":"toggle","id":"mutation-test","on":false}`)
	if code, _ := post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`); code != 200 {
		t.Fatal("order refused")
	}
	if got := pipelineFileText(root); got != "extends: balanced\noff: [skill-eval, mutation-test]\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n" {
		t.Fatalf("an order change dropped or reordered the off list: %q", got)
	}
	// a toggle keeps the wrapup order
	post(id, `{"op":"toggle","id":"mutation-test","on":true}`)
	if got := pipelineFileText(root); got != "extends: balanced\noff: [skill-eval]\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n" {
		t.Fatalf("a toggle dropped the wrapup order: %q", got)
	}
}

func TestPipelineNoOpOnAnExistingFileWritesNothing(t *testing.T) {
	id, root := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	before := treeDigest(t, root)
	code, m := post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	if code != 200 || m["created"] != false || m["ok"] != true {
		t.Fatalf("a repeated toggle = %d %v", code, m)
	}
	if treeDigest(t, root) != before {
		t.Fatal("a repeated toggle rewrote the file or left a temp file")
	}
}

func TestPipelineEventRecordsOldAndNew(t *testing.T) {
	id, _ := pipelineEnv(t)
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	post(id, `{"op":"toggle","id":"mutation-test","on":false}`)
	post(id, `{"op":"reset"}`)
	var all string
	files, _ := filepath.Glob(filepath.Join(os.Getenv("CANON_HOME"), "events", "*.jsonl"))
	for _, f := range files {
		b, _ := os.ReadFile(f)
		all += string(b)
	}
	for _, want := range []string{`"old":"off=-"`, `"new":"off=skill-eval"`, `"old":"off=skill-eval"`, `"new":"off=skill-eval,mutation-test"`, `"name":"pipeline.reset"`, `"new":"off=-"`} {
		if !strings.Contains(all, want) {
			t.Errorf("the activity log lacks %s in %q", want, all)
		}
	}
	// the summary stays within the event field's 64 characters
	if got := pipelineSummary([]string{"code-simplifier", "code-reviewer", "doc-audit", "skill-eval", "break-it", "reviewer", "mutation-test"}); len(got) != 60 || !strings.HasPrefix(got, "off=code-simplifier,code-reviewer,doc-audit,skill-eval,break") {
		t.Errorf("summary = %q (%d)", got, len(got))
	}
	if pipelineSummary(nil) != "off=-" || pipelineSummary([]string{"a"}) != "off=a" {
		t.Error("summary of none or one")
	}
}

func TestPipelineHelpers(t *testing.T) {
	for in, want := range map[string]string{"plain": "plain", "a\x1bb": "a?b", "é": "?", "tab\t": "tab?", "~ !": "~ !", "\x7f": "?"} {
		if got := pipelineClean(in); got != want {
			t.Errorf("pipelineClean(%q) = %q, want %q", in, got, want)
		}
	}
	if got := pipelineClean(strings.Repeat("a", 400)); len(got) != 400 {
		t.Errorf("400 characters came back as %d", len(got))
	}
	if got := pipelineClean(strings.Repeat("a", 401)); len(got) != 400 {
		t.Errorf("401 characters came back as %d", len(got))
	}
	if !pipelineSame([]string{"a", "b"}, []string{"a", "b"}) || pipelineSame([]string{"a"}, []string{"a", "b"}) || pipelineSame([]string{"a", "b"}, []string{"a", "c"}) || pipelineSame([]string{"b"}, nil) || !pipelineSame(nil, []string{}) {
		t.Error("pipelineSame")
	}
	good := []string{`{}`, `{"op":"reset"}`, ` {"op":"toggle","id":"x","on":true}`, `{"op":"order","wrapup":["a","b"]}`, "{\"op\":\"reset\"}\n"}
	bad := []string{``, `{`, `{"op"`, `{"op":}`, `{"op":"reset"`, `{1:2}`, `{"op":"reset","x":1}`, `{"op":"reset","op":"reset"}`, `{"OP":"reset"}`, `[]`, `null`, `5`, `"x"`, `{"op":"reset"}}`, `{"op":"reset"}{}`, `{"op":"reset"} 1`, `{"op":"reset",}`, `{"op":"reset" "id":"x"}`}
	for _, b := range good {
		if !pipelineKeysExact([]byte(b)) {
			t.Errorf("pipelineKeysExact(%q) = false", b)
		}
	}
	for _, b := range bad {
		if pipelineKeysExact([]byte(b)) {
			t.Errorf("pipelineKeysExact(%q) = true", b)
		}
	}
}

// the reader's output is read line by line: CRLF is trimmed, the placeholder dash is no value, a short or hostile line is an error with its message
func TestPipelineReaderOutputIsParsedStrictly(t *testing.T) {
	id, _ := pipelineEnv(t)
	stub := filepath.Join(t.TempDir(), "stub.sh")
	run := func(script string) map[string]any {
		os.WriteFile(stub, []byte("#!/usr/bin/env bash\n"+tierStub+script), 0o755)
		t.Setenv("PIPELINE_BIN", stub)
		_, g := pipelineGetReq(id)
		return g
	}
	g := run("printf '10\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tr\\t-\\t-\\t-\\t-\\t-\\t-\\r\\n20\\tx\\tgate\\toff\\topen\\twrapup\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\r\\n'\n")
	nodes, _ := g["nodes"].([]any)
	if len(nodes) != 2 {
		t.Fatalf("CRLF lines = %v", g)
	}
	n0 := nodes[0].(map[string]any)
	if n0["reason"] != "r" || n0["locked"] != true {
		t.Errorf("a CRLF line kept its carriage return: %v", n0)
	}
	for _, k := range []string{"when", "prompt"} {
		if _, has := n0[k]; has {
			t.Errorf("the placeholder dash leaked into %s: %v", k, n0)
		}
	}
	if g := run("echo one\n"); g["ok"] != false || g["error"] != "pipeline: the reader printed a line this page cannot read" {
		t.Errorf("short line = %v", g)
	}
	if g := run("printf '10\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tr\\textra\\n'\n"); g["ok"] != false || g["error"] != "pipeline: the reader printed a line this page cannot read" {
		t.Errorf("ten fields = %v", g)
	}
	if g := run("printf 'ten\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tr\\n'\n"); g["ok"] != false || g["error"] != "pipeline: the reader printed a line this page cannot read" {
		t.Errorf("a non-numeric order = %v", g)
	}
	if g := run("printf ''\n"); g["ok"] != false || g["error"] != "pipeline: the reader printed no nodes" {
		t.Errorf("no output = %v", g)
	}
	// 200 lines are fine, 201 are refused
	many := func(n int) string {
		return "for i in $(seq 1 " + fmt.Sprint(n) + "); do printf '%s\\tn%s\\tstep\\ton\\topen\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\n' \"$i\" \"x$i\"; done\n"
	}
	if g := run(many(200)); g["ok"] != true {
		t.Errorf("200 lines = %v", g)
	}
	if g := run(many(201)); g["ok"] != false {
		t.Errorf("201 lines were accepted")
	}
	// a reader that fails with no message still says so; with a message, its first line is shown
	if g := run("exit 3\n"); g["ok"] != false || !strings.HasPrefix(fmt.Sprint(g["error"]), "pipeline: the reader failed: ") {
		t.Errorf("a silent failure = %v", g)
	}
	if g := run("echo 'pipeline: first line' >&2; echo second >&2; exit 2\n"); g["error"] != "pipeline: first line" {
		t.Errorf("a refusal = %v", g)
	}
	// the default failing: no list can be judged against it, and a change is not made
	if g := run("case \"$*\" in *--project*) printf '10\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tr\\t-\\t-\\t-\\t-\\t-\\t-\\n';; *) echo 'pipeline: default is missing' >&2; exit 2;; esac\n"); g["ok"] != false || g["error"] != "pipeline: default is missing" {
		t.Errorf("a failing default = %v", g)
	}
	code, m := post(id, `{"op":"toggle","id":"start","on":false}`)
	if code != 500 || m["error"] != "pipeline: default is missing" {
		t.Errorf("a change with a failing default = %d %v", code, m)
	}
}

func TestPipelineLeavesNoScratchFolderOrTempFile(t *testing.T) {
	id, root := pipelineEnv(t)
	scratch := t.TempDir()
	t.Setenv("TMPDIR", scratch)
	post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	post(id, `{"op":"toggle","id":"skill-eval","on":true}`)
	if left, _ := filepath.Glob(filepath.Join(scratch, "canon-pipeline-*")); len(left) != 0 {
		t.Errorf("the scratch project was left behind: %v", left)
	}
	entries, _ := os.ReadDir(filepath.Join(root, "canon-config"))
	if len(entries) != 1 {
		t.Errorf("canon-config holds %v", entries)
	}
}

func TestPipelineWriteIntoAReadOnlyFolderIsRefusedCleanly(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root writes anywhere")
	}
	id, root := pipelineEnv(t)
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte("extends: canon-default\n"), 0o644)
	os.Chmod(filepath.Join(root, "canon-config"), 0o555)
	defer os.Chmod(filepath.Join(root, "canon-config"), 0o755)
	code, m := post(id, `{"op":"toggle","id":"skill-eval","on":false}`)
	if code != 409 || !strings.Contains(fmt.Sprint(m["error"]), "could not be written") {
		t.Fatalf("a read-only folder = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: canon-default\n" {
		t.Fatalf("the file changed: %q", got)
	}
	// a project whose root cannot hold canon-config at all: the folder is not made
	os.Chmod(filepath.Join(root, "canon-config"), 0o755)
	os.RemoveAll(filepath.Join(root, "canon-config"))
	os.Chmod(root, 0o555)
	defer os.Chmod(root, 0o755)
	if code, m := post(id, `{"op":"toggle","id":"skill-eval","on":false}`); code != 409 || !strings.Contains(fmt.Sprint(m["error"]), "could not be created") {
		t.Fatalf("a root that cannot hold canon-config = %d %v", code, m)
	}
}

func pipelineWriteFile(t *testing.T, root, text string) {
	t.Helper()
	os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
	if err := os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestPipelineDigestIsRunPipeline(t *testing.T) {
	id, root := pipelineEnv(t)
	for _, file := range []string{"", "extends: canon-default\noff: [code-simplifier, skill-eval]\n"} {
		if file != "" {
			os.MkdirAll(filepath.Join(root, "canon-config"), 0o755)
			os.WriteFile(filepath.Join(root, "canon-config", "pipeline.yaml"), []byte(file), 0o644)
		}
		cmd := exec.Command("bash", "-c", `printf '%s\n' "$("$0" resolve --project "$1")" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12`,
			os.Getenv("PIPELINE_BIN"), root)
		cmd.Env = append(os.Environ(), "CANON_USER_TIER=balanced") // what sprint exports (t-90c6): the pinned Model tier
		out, err := cmd.Output()
		if err != nil {
			t.Fatal(err)
		}
		code, m := pipelineGetReq(id)
		if want := strings.TrimSpace(string(out)); code != 200 || m["digest"] != want || len(want) != 12 {
			t.Errorf("file %q: digest %v, bash %q (%d)", file, m["digest"], want, code)
		}
	}
	if _, m := pipelineGetReq(id); m["tier"] != "balanced" || m["tier_name"] != "Balanced" { // t-84b1: a legacy canon-default file is the Balanced tier
		t.Errorf("a canon-default file reads tier %v (%v), want balanced", m["tier"], m["tier_name"])
	}
}

// pipelineSlowStub writes a reader under <dir>/tools that logs its args to <dir>/calls, sleeps, and prints two nodes; it resets the
// default memo so each test starts cold.
func pipelineSlowStub(t *testing.T, sleep string) (dir, stub, calls string) {
	t.Helper()
	dir = t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, "tools"), 0o755); err != nil {
		t.Fatal(err)
	}
	stub, calls = filepath.Join(dir, "tools", "stub.sh"), filepath.Join(dir, "calls")
	body := "#!/usr/bin/env bash\necho \"$*\" >> '" + calls + "'\nsleep " + sleep + "\n" + tierStub +
		"printf '10\\tstart\\tstep\\ton\\tlocked\\t-\\t-\\t-\\tAlways\\t-\\t-\\t-\\t-\\t-\\t-\\n20\\tx-gate\\tgate\\ton\\topen\\twrapup\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\t-\\n'\n"
	if err := os.WriteFile(stub, []byte(body), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PIPELINE_BIN", stub)
	pipelineDefMemo.Lock()
	pipelineDefMemo.key, pipelineDefMemo.nodes = "", nil
	pipelineDefMemo.Unlock()
	return dir, stub, calls
}

// Protects GET /api/pipeline (Factory > Pipeline's project switch, t-2e36): the reader runs overlap, so a view costs one run of
// wall time, not three. A 0.4 s reader takes at least 1.2 s in series.
func TestPipelineViewRunsReadersConcurrently(t *testing.T) {
	id, _ := pipelineEnv(t)
	_, _, calls := pipelineSlowStub(t, "0.4")
	start := time.Now()
	code, g := pipelineGetReq(id)
	took := time.Since(start)
	if code != 200 || g["ok"] != true || strings.Join(nodeIDs(g), " ") != "start x-gate" || g["digest"] == nil {
		t.Fatalf("view = %d %v", code, g)
	}
	if b, _ := os.ReadFile(calls); strings.Count(string(b), "\n") != 5 {
		t.Fatalf("the reader ran %q, want 5 runs", b)
	}
	if took >= time.Second {
		t.Fatalf("one GET took %s with a 0.4 s reader: the runs did not overlap", took)
	}
}

// Protects GET /api/pipeline (t-2e36): canon's default is resolved once and kept until the reader, the pipeline.sh beside it or
// skills/sprint/pipeline.yaml changes, each alone.
func TestPipelineDefaultResolveIsCached(t *testing.T) {
	id, _ := pipelineEnv(t)
	dir, stub, calls := pipelineSlowStub(t, "0")
	sib, def := filepath.Join(dir, "tools", "pipeline.sh"), filepath.Join(dir, "skills", "sprint", "pipeline.yaml")
	os.WriteFile(sib, []byte("# sibling\n"), 0o755)
	os.MkdirAll(filepath.Dir(def), 0o755)
	os.WriteFile(def, []byte("nodes: a\n"), 0o644)
	defaults := func() int {
		b, _ := os.ReadFile(calls)
		n := 0
		for _, l := range strings.Split(string(b), "\n") {
			if l == "resolve --full" {
				n++
			}
		}
		return n
	}
	get := func(want int, why string) {
		t.Helper()
		if _, g := pipelineGetReq(id); g["ok"] != true {
			t.Fatalf("%s: view = %v", why, g)
		}
		if got := defaults(); got != want {
			t.Fatalf("%s: canon's default resolved %d times, want %d", why, got, want)
		}
	}
	get(1, "first GET")
	get(1, "second GET, nothing changed")
	appendTo := func(f string) {
		b, _ := os.ReadFile(f)
		os.WriteFile(f, append(b, []byte("# changed\n")...), 0o755)
	}
	appendTo(stub)
	get(2, "the reader changed")
	appendTo(sib)
	get(3, "the sibling pipeline.sh changed")
	appendTo(def)
	get(4, "skills/sprint/pipeline.yaml changed")
	get(4, "nothing changed again")
}

// t-1a01: a tier-gated node's switch writes on: when it is on and no off: entry when it is off; a saved Lean-close file's
// reviewer entry is the default now, so the first save drops it; the on: line survives a later save.
func TestPipelineTierGatedSwitch(t *testing.T) {
	id, root := pipelineEnv(t)
	if code, m := post(id, `{"op":"toggle","id":"reviewer","on":true}`); code != 200 {
		t.Fatalf("switch reviewer on = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\non: [reviewer]\n" {
		t.Fatalf("on: file = %q", got)
	}
	if code, _ := post(id, `{"op":"toggle","id":"reviewer","on":false}`); code != 200 {
		t.Fatalf("switch reviewer off = %d", code)
	}
	if got := pipelineFileText(root); got != "extends: balanced\n" {
		t.Fatalf("switched off must write no off: entry, got %q", got)
	}
	pipelineWriteFile(t, root, "extends: canon-default\noff: [reviewer]\n")
	if code, _ := post(id, `{"op":"toggle","id":"spec-check","on":true}`); code != 200 {
		t.Fatalf("switch spec-check on over a Lean file = %d", code)
	}
	if got := pipelineFileText(root); got != "extends: balanced\non: [spec-check]\n" {
		t.Fatalf("a saved off: reviewer is the default now and drops: %q", got)
	}
	if code, _ := post(id, `{"op":"toggle","id":"mutation-test","on":false}`); code != 200 {
		t.Fatalf("a later save = %d", code)
	}
	if got := pipelineFileText(root); !strings.Contains(got, "on: [spec-check]\n") {
		t.Fatalf("a later save dropped on: %q", got)
	}
}

// t-84b1: the project's tier in `extends:` decides who fixes each node. Protects GET/POST /api/pipeline, which Factory > Pipeline renders
// (locked, set by the tier, or a switch) and the tier chip reads, over the real tools/pipeline.sh.
func TestPipelineTierDecidesTheSwitches(t *testing.T) {
	id, root := pipelineEnv(t)
	node := func(g map[string]any, nid string) map[string]any {
		for _, n := range g["nodes"].([]any) {
			if m := n.(map[string]any); m["id"] == nid {
				return m
			}
		}
		t.Fatalf("no node %s in %v", nid, g)
		return nil
	}
	// max: every optional node is the tier's, so a toggle is refused with the file untouched
	pinModelTier(t, "max") // t-90c6: a file of extends: alone runs the person's Model tier
	pipelineWriteFile(t, root, "extends: max\n")
	_, g := pipelineGetReq(id)
	if g["tier"] != "max" || g["tier_name"] != "Max quality" || node(g, "mutation-test")["by"] != "tier" || node(g, "start")["by"] != "locked" || node(g, "spec-check")["on"] != true {
		t.Fatalf("max view = %v", g)
	}
	before := treeDigest(t, root)
	if code, m := post(id, `{"op":"toggle","id":"mutation-test","on":false}`); code != 400 || !strings.Contains(fmt.Sprint(m["error"]), "set by the Max quality tier") {
		t.Fatalf("toggle under max = %d %v, want 400", code, m)
	}
	if treeDigest(t, root) != before {
		t.Fatal("a refused toggle changed the tree")
	}
	// checker-not-builder: the spec check and the reviewer are the tier's; the rest is the user's
	pinModelTier(t, "checker-not-builder")
	pipelineWriteFile(t, root, "extends: checker-not-builder\n")
	_, g = pipelineGetReq(id)
	if node(g, "reviewer")["by"] != "tier" || node(g, "mutation-test")["by"] != "open" {
		t.Fatalf("checker-not-builder view = %v", g)
	}
	if code, _ := post(id, `{"op":"toggle","id":"reviewer","on":false}`); code != 400 {
		t.Fatalf("toggle reviewer under checker-not-builder = %d, want 400", code)
	}
	if code, _ := post(id, `{"op":"toggle","id":"mutation-test","on":false}`); code != 200 {
		t.Fatalf("toggle mutation-test = %d", code)
	}
	if got := pipelineFileText(root); got != "extends: checker-not-builder\noff: [mutation-test]\n" { // the tier's own nodes are never written
		t.Fatalf("file = %q", got)
	}
	// economy: code-simplifier is off by the tier and switched back on by on:, which is the whole of the user's switch
	pinModelTier(t, "economy")
	pipelineWriteFile(t, root, "extends: economy\n")
	_, g = pipelineGetReq(id)
	if cs := node(g, "code-simplifier"); cs["on"] != false || cs["tier_off"] != true || cs["by"] != "open" || g["tier"] != "economy" || g["follows"] != true {
		t.Fatalf("economy view: code-simplifier %v, tier %v follows %v", cs, g["tier"], g["follows"])
	}
	if code, _ := post(id, `{"op":"toggle","id":"code-simplifier","on":true}`); code != 200 {
		t.Fatalf("switch code-simplifier on = %d", code)
	}
	if got := pipelineFileText(root); got != "extends: economy\non: [code-simplifier]\n" {
		t.Fatalf("file = %q", got)
	}
	if code, _ := post(id, `{"op":"toggle","id":"skill-eval","on":false}`); code != 200 || pipelineFileText(root) != "extends: economy\non: [code-simplifier]\noff: [skill-eval]\n" {
		t.Fatalf("a later save dropped the on: line: %q", pipelineFileText(root))
	}
	post(id, `{"op":"toggle","id":"code-simplifier","on":false}`)
	if got := pipelineFileText(root); got != "extends: economy\noff: [skill-eval]\n" { // off again is the tier's default: no entry
		t.Fatalf("file = %q", got)
	}
	// an economy file with no switch of the user's is unchanged, and reordering keeps the user's switches and writes nothing of the tier's
	pinModelTier(t, "economy")
	pipelineWriteFile(t, root, "extends: economy\n")
	if _, g = pipelineGetReq(id); g["changed"] != false {
		t.Fatalf("a plain economy file reads changed: %v", g["changed"])
	}
	if code, _ := post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`); code != 200 || pipelineFileText(root) != "extends: economy\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n" {
		t.Fatalf("order under economy wrote %q", pipelineFileText(root))
	}
	pipelineWriteFile(t, root, "extends: economy\non: [code-simplifier]\n")
	if _, g = pipelineGetReq(id); g["changed"] != true {
		t.Fatalf("an economy file with a switch reads changed: %v", g["changed"])
	}
	if code, _ := post(id, `{"op":"order","wrapup":["doc-audit","code-reviewer","code-simplifier"]}`); code != 200 || pipelineFileText(root) != "extends: economy\non: [code-simplifier]\nwrapup-order: [doc-audit, code-reviewer, code-simplifier]\n" {
		t.Fatalf("order dropped the user's on: line: %q", pipelineFileText(root))
	}
	// the evaluator is locked on every tier
	if code, m := post(id, `{"op":"toggle","id":"eval","on":false}`); code != 400 || !strings.Contains(fmt.Sprint(m["error"]), "is locked") {
		t.Fatalf("toggle eval = %d %v", code, m)
	}
}

// t-84b1: Reset to default writes `extends: <the person's Model tier>` and nothing else; Custom or no registry is economy. The view says
// whether the project follows that tier. Protects Factory > Pipeline's Reset button and its "Follows your Model tier" header.
func TestPipelineResetFollowsTheModelTier(t *testing.T) {
	id, root := pipelineEnv(t)
	pinModelTier(t, "economy")
	pipelineWriteFile(t, root, "extends: balanced\noff: [mutation-test]\n")
	if _, g := pipelineGetReq(id); g["tier"] != "balanced" || g["user_tier"] != "economy" || g["follows"] != false {
		t.Fatalf("a Balanced project under the seed's Economy: %v %v %v", g["tier"], g["user_tier"], g["follows"])
	}
	// the person's registry: the seed with every Claude pick on Opus is Max quality
	raw, err := os.ReadFile(modelTiersPath)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	json.Unmarshal(raw, &doc)
	defaults := doc["defaults"].(map[string]any)
	for _, step := range []string{"plan", "speccheck", "build", "close", "reviewer", "evaluator"} {
		defaults[step].(map[string]any)["claude"] = "claude-opus-5-5"
	}
	os.MkdirAll(filepath.Join(os.Getenv("CANON_HOME"), "cockpit"), 0o755)
	b, _ := json.Marshal(doc)
	os.WriteFile(filepath.Join(os.Getenv("CANON_HOME"), "cockpit", "model-tiers.json"), b, 0o644)
	if code, m := post(id, `{"op":"reset"}`); code != 200 || m["tier"] != "max" || m["follows"] != true || m["changed"] != false {
		t.Fatalf("reset under Max = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: max\n" {
		t.Fatalf("file after Reset = %q", got)
	}
	// a Custom set of picks is not a tier: Economy
	defaults["build"].(map[string]any)["claude"] = "claude-haiku-5-5"
	b, _ = json.Marshal(doc)
	os.WriteFile(filepath.Join(os.Getenv("CANON_HOME"), "cockpit", "model-tiers.json"), b, 0o644)
	post(id, `{"op":"reset"}`)
	if got := pipelineFileText(root); got != "extends: economy\n" {
		t.Fatalf("file after Reset under Custom picks = %q", got)
	}
}

// t-90c6: `canon-go user-tier` is the one answer pipelineUserTier gives the page, the reader and `sprint`: the canon preset Admin's picks
// match, else economy. Protects tools/pipeline.sh's (and sprint's) tier for a project with no switch of its own.
func TestUserTierCLIAnswersTheMatchedPreset(t *testing.T) {
	pipelineEnv(t)
	for _, tier := range []string{"economy", "balanced", "max", "checker-not-builder", "custom"} {
		pinModelTier(t, tier)
		want := tier
		if tier == "custom" {
			want = "economy"
		}
		var out, errb strings.Builder
		if rc := pipelineUserTierCLI([]string{modelTiersPath}, &out, &errb); rc != 0 || strings.TrimSpace(out.String()) != want {
			t.Fatalf("user-tier under %s = %d %q %q, want %s", tier, rc, out.String(), errb.String(), want)
		}
	}
	var out, errb strings.Builder
	if rc := pipelineUserTierCLI(nil, &out, &errb); rc != 2 {
		t.Fatalf("user-tier with no seed = %d, want 2", rc)
	}
}

// t-90c6: the first switch on a project with no file writes `extends: <the Model tier>` plus that switch (a switch that returns to the
// tier's own checks writes no file); an untouched project follows the Model tier, a project with a switch keeps its own tier.
// Protects POST/GET /api/pipeline, which Factory > Pipeline's switches and header read.
func TestPipelineUntouchedFollowsTheModelTier(t *testing.T) {
	id, root := pipelineEnv(t)
	pinModelTier(t, "economy")
	_, g := pipelineGetReq(id)
	if g["tier"] != "economy" || g["follows"] != true || g["untouched"] != true || g["light"] != "on" {
		t.Fatalf("no file under economy = tier %v follows %v untouched %v light %v", g["tier"], g["follows"], g["untouched"], g["light"])
	}
	before := treeDigest(t, root)
	if code, m := post(id, `{"op":"toggle","id":"code-simplifier","on":false}`); code != 200 || m["created"] != false || treeDigest(t, root) != before {
		t.Fatalf("a switch to the tier's own state wrote: %d %v", code, m)
	}
	if code, m := post(id, `{"op":"toggle","id":"code-simplifier","on":true}`); code != 200 || m["created"] != true {
		t.Fatalf("toggle code-simplifier on = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: economy\non: [code-simplifier]\n" {
		t.Fatalf("economy + code-simplifier on wrote %q", got)
	}
	_, g = pipelineGetReq(id)
	if g["untouched"] != false || g["tier"] != "economy" {
		t.Fatalf("a project with a switch: untouched %v tier %v", g["untouched"], g["tier"])
	}
	// the person moves to Balanced: a project with a switch keeps Economy and says so; the one-click use-tier moves it
	pinModelTier(t, "balanced")
	_, g = pipelineGetReq(id)
	if g["tier"] != "economy" || g["follows"] != false || g["user_tier"] != "balanced" {
		t.Fatalf("a switched economy project under Balanced = %v %v %v", g["tier"], g["follows"], g["user_tier"])
	}
	code, m := post(id, `{"op":"use-tier"}`)
	if code != 200 || m["tier"] != "balanced" || m["follows"] != true {
		t.Fatalf("use-tier = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\n" { // code-simplifier is on under Balanced already: the switch is redundant, left out silently
		t.Fatalf("use-tier left %q", got)
	}
	if _, has := m["dropped"]; has {
		t.Fatalf("a redundant switch was named as dropped: %v", m["dropped"])
	}
	// Balanced: the first switch off writes extends: balanced + off:
	os.Remove(filepath.Join(root, "canon-config", "pipeline.yaml"))
	if code, m := post(id, `{"op":"toggle","id":"code-simplifier","on":false}`); code != 200 || m["created"] != true {
		t.Fatalf("toggle code-simplifier off under balanced = %d %v", code, m)
	}
	if got := pipelineFileText(root); got != "extends: balanced\noff: [code-simplifier]\n" {
		t.Fatalf("balanced + code-simplifier off wrote %q", got)
	}
}

// t-114e: the follow line's wording keys on untouched, so the view must tell "no switch of its own" from "own switches that name the Model
// tier" (Certificates: extends: economy + light-check + off: [skill-eval] under Economy). Protects GET /api/pipeline, which Factory >
// Pipeline's follow line and Use button read.
func TestPipelineViewFollowStates(t *testing.T) {
	id, root := pipelineEnv(t)
	pinModelTier(t, "economy")
	file := filepath.Join(root, "canon-config", "pipeline.yaml")
	for _, c := range []struct {
		name, text, tier   string
		untouched, follows bool
	}{
		{"no file", "", "economy", true, true},
		{"extends alone", "extends: balanced\n", "economy", true, true},
		{"own switches, same tier", "extends: economy\nlight-check: on\noff: [skill-eval]\n", "economy", false, true},
		{"own switches, other tier", "extends: balanced\noff: [doc-audit]\n", "balanced", false, false},
	} {
		os.Remove(file)
		if c.text != "" {
			os.MkdirAll(filepath.Dir(file), 0o755)
			if err := os.WriteFile(file, []byte(c.text), 0o644); err != nil {
				t.Fatal(err)
			}
		}
		_, g := pipelineGetReq(id)
		if g["untouched"] != c.untouched || g["tier"] != c.tier || g["follows"] != c.follows {
			t.Errorf("%s: untouched %v tier %v follows %v, want %v %v %v", c.name, g["untouched"], g["tier"], g["follows"], c.untouched, c.tier, c.follows)
		}
	}
}

// t-90c6: use-tier keeps the switches the new tier allows, leaves out those it already has, names those it fixes, and writes nothing when the
// tiers agree or no file exists. Protects the "Use <tier> for this project" button.
func TestPipelineUseTierKeepsWhatTheTierAllows(t *testing.T) {
	id, root := pipelineEnv(t)
	pinModelTier(t, "economy")
	before := treeDigest(t, root)
	if code, m := post(id, `{"op":"use-tier"}`); code != 200 || m["created"] != false || treeDigest(t, root) != before {
		t.Fatalf("use-tier with no file = %d %v", code, m)
	}
	pipelineWriteFile(t, root, "extends: balanced\noff: [code-simplifier, mutation-test]\nwrapup-order: [doc-audit, code-simplifier, code-reviewer]\n")
	code, m := post(id, `{"op":"use-tier"}`)
	if code != 200 {
		t.Fatalf("use-tier = %d %v", code, m)
	}
	// code-simplifier is off under Economy already (left out); mutation-test and the order stay; nothing is fixed by the tier: no dropped
	if got := pipelineFileText(root); got != "extends: economy\noff: [mutation-test]\nwrapup-order: [doc-audit, code-simplifier, code-reviewer]\n" {
		t.Fatalf("use-tier wrote %q", got)
	}
	if _, has := m["dropped"]; has {
		t.Fatalf("dropped = %v", m["dropped"])
	}
	before = treeDigest(t, root)
	if code, m := post(id, `{"op":"use-tier"}`); code != 200 || treeDigest(t, root) != before {
		t.Fatalf("use-tier on a project already on the tier = %d %v", code, m)
	}
	// Max fixes every optional node: each off: is named, light-check goes, the order stays
	pinModelTier(t, "max")
	pipelineWriteFile(t, root, "extends: balanced\nlight-check: on\noff: [mutation-test, skill-eval]\n")
	code, m = post(id, `{"op":"use-tier"}`)
	if got := pipelineFileText(root); code != 200 || got != "extends: max\n" {
		t.Fatalf("use-tier to max = %d %q %v", code, got, m)
	}
	if d := fmt.Sprint(m["dropped"]); d != "[skill-eval mutation-test light-check]" {
		t.Fatalf("dropped = %s", d)
	}
}

// t-90c6: use-tier carries a project's switches to the new tier's table, one filter. Protects the button's result.
func TestPipelineKeepSwitchesFilter(t *testing.T) {
	nodes := []pipelineNode{
		{ID: "mutation-test", On: false},                  // switched off by the project
		{ID: "code-simplifier", On: false, TierOff: true}, // off by the tier: not a switch
		{ID: "reviewer", Tier: true, All: true, On: true}, // switched on for every tier
		{ID: "skill-eval", On: false, By: "tier"},         // fixed by the old tier: not the project's
		{ID: "break-it", On: false},                       // switched off, but the new tier runs it
		{ID: "doc-audit", On: true},                       // untouched
	}
	by := map[string]string{"mutation-test": "open", "reviewer": "open", "break-it": "tier", "code-simplifier": "open"}
	off := map[string]bool{"code-simplifier": true}
	gotOff, gotOn, dropped := pipelineKeepSwitches(nodes, by, off)
	if fmt.Sprint(gotOff) != "[mutation-test]" || fmt.Sprint(gotOn) != "[reviewer]" || fmt.Sprint(dropped) != "[break-it]" {
		t.Fatalf("off %v on %v dropped %v", gotOff, gotOn, dropped)
	}
}

// t-1d4a: GET /api/pipeline/tier?as=<tier> serves, for each tier, the same per-node state as Factory > Pipeline for a project with no file of
// its own on that tier (on, tier_gated, locked, by, tier_off, about): the Admin check list shows what the Pipeline page would. A cross-site or
// foreign-origin request, an unknown tier and a missing tier are refused. Protects the route Admin > Model tiers reads and the reader it shares.
func TestPipelineTierRouteMatchesAnUntouchedProject(t *testing.T) {
	id, _ := pipelineEnv(t)
	keys := []string{"id", "on", "tier_gated", "locked", "by", "tier_off", "about", "when", "skip_on"}
	view := func(m map[string]any) []string {
		var out []string
		nodes, _ := m["nodes"].([]any)
		for _, n := range nodes {
			node := n.(map[string]any)
			var f []string
			for _, k := range keys {
				f = append(f, k+"="+fmt.Sprint(node[k]))
			}
			out = append(out, strings.Join(f, " "))
		}
		return out
	}
	get := func(path string, hdr ...string) (int, map[string]any) {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Origin", pipelineOrigin)
		for i := 0; i+1 < len(hdr); i += 2 {
			req.Header.Set(hdr[i], hdr[i+1])
		}
		w := httptest.NewRecorder()
		handleGet(w, req)
		var m map[string]any
		json.Unmarshal(w.Body.Bytes(), &m)
		return w.Code, m
	}
	for _, tier := range []string{"balanced", "economy", "max", "checker-not-builder"} {
		pinModelTier(t, tier)
		code, want := pipelineGetReq(id)
		if code != 200 || want["ok"] != true || want["tier"] != tier || want["untouched"] != true {
			t.Fatalf("%s: GET /api/pipeline = %d %v, want an untouched project on the tier", tier, code, want)
		}
		code, got := get("/api/pipeline/tier?as=" + tier)
		if code != 200 || got["ok"] != true || got["tier"] != tier {
			t.Fatalf("%s: GET /api/pipeline/tier = %d %v", tier, code, got)
		}
		g, w := view(got), view(want)
		if len(g) < 16 || len(w) != len(g) { // 18 today: resolve --full also lists the spec check and Your test
			t.Fatalf("%s: %d nodes from the tier route, %d from the page, want 16 or more and equal", tier, len(g), len(w))
		}
		for i := range g {
			if g[i] != w[i] {
				t.Errorf("%s: the tier route differs from the Pipeline page:\ntier: %s\npage: %s", tier, g[i], w[i])
			}
		}
		if got["tier_name"] == "" || got["tier_name"] == nil {
			t.Errorf("%s: no tier_name in %v", tier, got)
		}
	}
	// the tiers differ where the reader says they do, so a route that ignored `as` would fail above
	_, eco := get("/api/pipeline/tier?as=economy")
	_, max := get("/api/pipeline/tier?as=max")
	if strings.Join(view(eco), "\n") == strings.Join(view(max), "\n") {
		t.Error("economy and max served the same nodes")
	}
	for _, c := range []struct {
		name, path string
		hdr        []string
		want       int
	}{
		{"cross-site", "/api/pipeline/tier?as=economy", []string{"Sec-Fetch-Site", "cross-site"}, http.StatusForbidden},
		{"foreign origin", "/api/pipeline/tier?as=economy", []string{"Origin", "https://evil.example"}, http.StatusForbidden},
		{"unknown tier", "/api/pipeline/tier?as=nope", nil, http.StatusBadRequest},
		{"no tier", "/api/pipeline/tier", nil, http.StatusBadRequest},
		{"an option, not a tier", "/api/pipeline/tier?as=--full", nil, http.StatusBadRequest},
	} {
		if code, _ := get(c.path, c.hdr...); code != c.want {
			t.Errorf("%s: GET %s = %d, want %d", c.name, c.path, code, c.want)
		}
	}
}
