package board

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"math/rand"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// a real 1x1 png: the route sniffs bytes, so a made-up header would be refused
var scratchPNG = []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\xf8\xff\xff?\x00\x05\xfe\x02\xfe\xa7\x9aq\xe5\x00\x00\x00\x00IEND\xaeB`\x82")

func scratchState(t *testing.T) string {
	t.Helper()
	d := t.TempDir()
	if err := os.Chmod(d, 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("COCKPIT_STATE_DIR", d)
	return d
}

func b64(b []byte) string { return base64.StdEncoding.EncodeToString(b) }

func scratchBody(t *testing.T, v map[string]any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// Protects POST /api/scratch/<id>/visual, the desktop composer's paste upload: it saves only an image, under a name it picks (C4).
func TestScratchVisualUploadRoute(t *testing.T) {
	setupTestProject(t)
	state := scratchState(t)

	refused := func(name, target, body string) {
		t.Helper()
		c, o := tagsPost(t, target, body)
		if c == http.StatusNotFound && strings.Contains(target, "%2f") { // an escaped slash leaves the id unmatched: no route, nothing written
			c, o = http.StatusBadRequest, map[string]any{"ok": false, "error": "no route"}
		}
		if c != http.StatusBadRequest || o["ok"] != false || o["error"] == "" {
			t.Errorf("%s: %d %v, want 400 with an error", name, c, o)
		}
		if _, err := os.Stat(filepath.Join(state, "scratch-visuals")); err == nil {
			t.Errorf("%s: a refusal left scratch-visuals behind", name)
		}
	}
	good := scratchBody(t, map[string]any{"data": b64(scratchPNG)})
	for _, id := range []string{"t-ab12", "s-AB12", "s-ab1", "s-ab123", "s-..", "%2e%2e", "s-a%2fb"} {
		refused("id "+id, "/api/scratch/"+id+"/visual", good)
	}
	refused("empty", "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"data": ""}))
	refused("not base64", "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"data": "!!!not base64"}))
	refused("text", "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"data": b64([]byte("<script>alert(1)</script>"))}))
	refused("svg", "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"data": b64([]byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`))}))
	refused("list", "/api/scratch/s-ab12/visual", `{"data":["a"]}`)
	refused("number", "/api/scratch/s-ab12/visual", `{"data":12}`)
	refused("null", "/api/scratch/s-ab12/visual", `{"data":null}`)
	refused("missing", "/api/scratch/s-ab12/visual", `{}`)
	over := append(append([]byte{}, scratchPNG...), bytes.Repeat([]byte{0}, maxVisualBytes)...)
	refused("over maxVisualBytes", "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"data": b64(over)}))

	// a name or type from the client changes nothing: the server names the file and the bytes pick the extension
	c, o := tagsPost(t, "/api/scratch/s-ab12/visual", scratchBody(t, map[string]any{"filename": "../../evil.sh", "type": "text/html", "data": b64(scratchPNG)}))
	p, _ := o["path"].(string)
	if c != http.StatusOK || o["ok"] != true || p != filepath.Join(state, "scratch-visuals", "s-ab12", "image-1.png") {
		t.Fatalf("good upload = %d %v", c, o)
	}
	if b, err := os.ReadFile(p); err != nil || !bytes.Equal(b, scratchPNG) {
		t.Errorf("saved file: %v", err)
	}
	_, o = tagsPost(t, "/api/scratch/s-ab12/visual", good)
	if q, _ := o["path"].(string); filepath.Base(q) != "image-2.png" {
		t.Errorf("second image named %v", o)
	}
}

// Protects the draft-ended routes: Discard removes only its own folder, Move needs a real ticket in this project (C4, C6, C10).
func TestScratchVisualDiscardAndMoveRoutes(t *testing.T) {
	root := setupTestProject(t)
	state := scratchState(t)
	save := func(id string) string {
		_, o := tagsPost(t, "/api/scratch/"+id+"/visual", scratchBody(t, map[string]any{"data": b64(scratchPNG)}))
		p, _ := o["path"].(string)
		if p == "" {
			t.Fatalf("save %s: %v", id, o)
		}
		return p
	}
	p := save("s-ab12")
	other := save("s-cd34")

	for _, id := range []string{"t-ab12", "s-AB12", "s-..", "s-ab1"} {
		if c, o := tagsPost(t, "/api/scratch/"+id+"/visuals/discard", `{}`); c != http.StatusBadRequest || o["ok"] != false {
			t.Errorf("discard %s = %d %v", id, c, o)
		}
	}
	if _, err := os.Stat(p); err != nil {
		t.Fatalf("a refused discard removed the image: %v", err)
	}
	if c, o := tagsPost(t, "/api/scratch/s-ab12/visuals/discard", `{}`); c != http.StatusOK || o["ok"] != true {
		t.Fatalf("discard = %d %v", c, o)
	}
	if _, err := os.Stat(filepath.Dir(p)); !os.IsNotExist(err) {
		t.Error("discard left the folder")
	}
	if _, err := os.Stat(other); err != nil {
		t.Errorf("discard removed another draft's image: %v", err)
	}

	// move
	_, tk := tagsPost(t, "/api/tickets", `{"title":"moves images"}`)
	id, _ := tk["id"].(string)
	tdir := filepath.Join(root, ".tickets", id)
	body, _ := os.ReadFile(filepath.Join(tdir, "ticket.md"))
	os.WriteFile(filepath.Join(tdir, "ticket.md"), append(body, []byte("\n![image 1]("+other+")\n")...), 0o644)

	for _, bad := range []string{`{}`, `{"ticket":null}`, `{"ticket":12}`, `{"ticket":["t-ab12"]}`, `{"ticket":"../t-ab12"}`, `{"ticket":"t-ab12/.."}`,
		`{"ticket":"t-zzzz"}`, `{"ticket":"s-ab12"}`, `{"ticket":"t-AB12"}`, `{"ticket":"` + id + `\n"}`, `{"ticket":"` + id + `\u00a0"}`} {
		if c, o := tagsPost(t, "/api/scratch/s-cd34/visuals/move", bad); c != http.StatusBadRequest || o["ok"] != false {
			t.Errorf("move %s = %d %v", bad, c, o)
		}
	}
	if _, err := os.Stat(other); err != nil {
		t.Fatalf("a refused move touched the image: %v", err)
	}
	if c, o := tagsPost(t, "/api/scratch/s-cd34/visuals/move", `{"ticket":"`+id+`"}`); c != http.StatusOK || o["ok"] != true {
		t.Fatalf("move = %d %v", c, o)
	}
	if b, err := os.ReadFile(filepath.Join(tdir, "visuals", "image-1.png")); err != nil || !bytes.Equal(b, scratchPNG) {
		t.Errorf("image not in the ticket: %v", err)
	}
	if b, _ := os.ReadFile(filepath.Join(tdir, "ticket.md")); !strings.Contains(string(b), "![image 1](visuals/image-1.png)") || strings.Contains(string(b), state) {
		t.Errorf("ticket.md links: %s", b)
	}
	if _, err := os.Stat(filepath.Dir(other)); !os.IsNotExist(err) {
		t.Error("move left the folder")
	}
}

// The malformed-input loop the plan runs before the gates: the three routes meet wrong types, empty, huge, CRLF/binary, `..`,
// NBSP and U+2028, and every answer is a structured refusal with nothing written (t-57df class: input-handling-not-fuzzed).
func TestScratchVisualRoutesSurviveMalformedInput(t *testing.T) {
	setupTestProject(t)
	state := scratchState(t)
	rng := rand.New(rand.NewSource(448))
	atoms := []string{"", " ", "s-ab12", "t-ab12", "..", "../", "\r\n", "\u00a0", "\u2028", "\x00", "%2e", "/", "\\", "=", "AAAA", "iVBORw0KGgo=", "null", "NaN", "s-", "t-"}
	val := func() any {
		switch rng.Intn(8) {
		case 0:
			return nil
		case 1:
			return rng.Intn(1000)
		case 2:
			return []any{atoms[rng.Intn(len(atoms))]}
		case 3:
			return map[string]any{"a": atoms[rng.Intn(len(atoms))]}
		case 4:
			return rng.Intn(2) == 0
		case 5:
			return strings.Repeat("A", rng.Intn(70000))
		default:
			var sb strings.Builder
			for i := rng.Intn(6); i >= 0; i-- {
				sb.WriteString(atoms[rng.Intn(len(atoms))])
			}
			return sb.String()
		}
	}
	ids := append([]string{"s-ab12", "t-ab12", "s-..", "s-ab 1", "s-ab1\n", "s-ab\u00a01", "s-%2e%2e"}, atoms...)
	for i := 0; i < 400; i++ {
		id := ids[rng.Intn(len(ids))]
		action := []string{"visual", "visuals/discard", "visuals/move"}[rng.Intn(3)]
		body := scratchBody(t, map[string]any{"data": val(), "ticket": val(), "filename": val()})
		req := "/api/scratch/" + url.PathEscape(id) + "/" + action
		c, o := tagsPost(t, req, body)
		if c == http.StatusOK && !(action == "visuals/discard" && id == "s-ab12") {
			t.Fatalf("%s body %.80q answered 200 %v", req, body, o)
		}
		if c != http.StatusOK && c != http.StatusBadRequest && c != http.StatusNotFound {
			t.Fatalf("%s body %.80q answered %d", req, body, c)
		}
	}
	if ents, _ := os.ReadDir(state); len(ents) != 0 {
		t.Errorf("the loop left files in the state folder: %v", ents)
	}
}
