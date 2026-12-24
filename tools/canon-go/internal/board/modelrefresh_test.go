package board

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"canon/internal/common"
)

// Protects Admin > Model Tiers > Refresh (t-d40b): what a docs page yields, how it becomes a proposal against the registry,
// and that Apply adds before it retires.

const docsPage = `<html><style>.x{}</style><table>
<tr><td>Claude Haiku 5.6</td><td><code>claude-haiku-5-6</code></td><td>From $0.10 / input MTok</td><td>$0.50 / output MTok</td></tr>
<tr><td>Claude Sonnet 5.5</td><td>claude-sonnet-5-5</td><td>$2 input</td><td>$10 output</td></tr>
<tr><td>old</td><td>claude-haiku-4-5-20251001</td><td>$1</td><td>$5</td></tr>
<tr><td>alias</td><td>claude-haiku-latest</td></tr></table></html>`

func TestParseDocsPage(t *testing.T) {
	got := map[string]found{}
	for _, f := range parseDocsPage("anthropic", docsPage) {
		got[f.ID] = f
	}
	h := got["claude-haiku-5-6"]
	if h.Name != "Claude Haiku 5.6" || !h.PriceKnow || !h.From || h.In != 0.10 || h.Out != 0.50 {
		t.Errorf("haiku 5.6: %+v", h)
	}
	s := got["claude-sonnet-5-5"]
	if s.In != 2 || s.Out != 10 || s.From || !s.PriceKnow {
		t.Errorf("sonnet 5.5: %+v", s)
	}
	if _, ok := got["claude-haiku-latest"]; ok {
		t.Error("a -latest alias is not a model id")
	}
	if _, ok := got["claude-haiku-4-5-20251001"]; !ok {
		t.Error("a dated id should be read")
	}
	oa := parseDocsPage("openai", `<p>gpt-6.2-sol $2 and $10</p><p>gpt-6-luna $0.1 $0.5</p>`)
	if len(oa) != 2 || oa[0].ID != "gpt-6.2-sol" || oa[0].Name != "GPT-6.2 Sol" || oa[1].In != 0.1 {
		t.Errorf("openai page: %+v", oa)
	}
}

func TestLineAndVersion(t *testing.T) {
	for id, want := range map[string]string{
		"claude-sonnet-5-5": "sonnet 5.5", "claude-haiku-4-5-20251001": "haiku 4.5", "claude-opus-5": "opus 5",
		"gpt-6.1-sol": "sol 6.1", "gpt-6-luna": "luna 6", "gpt-6-sol": "sol 6",
	} {
		line, ver, ok := lineAndVersion(id)
		var parts []string
		for _, v := range ver {
			parts = append(parts, fmt.Sprint(v))
		}
		if !ok || line+" "+strings.Join(parts, ".") != want {
			t.Errorf("%s -> %s %v %v", id, line, ver, ok)
		}
	}
	if _, _, ok := lineAndVersion("claude-fable"); ok {
		t.Error("an id without a version has no line")
	}
}

// the registry used below: Sonnet 5 holds the eval default and `sonnet`; Sonnet 5.5 is present too; Haiku 4.5 holds `haiku`; OpenAI has Sol 6 and Luna.
func proposalDoc() map[string]any {
	var doc map[string]any
	_ = json.Unmarshal([]byte(`{
	 "copilot_models": [{"id": "gpt-6-luna"}, {"id": "claude-sonnet-5"}],
	 "defaults": {"reviewer": {"claude": "claude-sonnet-5", "copilot": "gpt-6-luna"}, "evaluator": {"claude": "claude-sonnet-5", "copilot": "claude-sonnet-5"}, "light": {"claude": "claude-haiku-4-5-20251001", "copilot": "gpt-6-luna"}},
	 "models": {
	  "anthropic": [
	   {"id": "claude-opus-5-5", "name": "Claude Opus 5.5", "alias": "opus"},
	   {"id": "claude-sonnet-5", "name": "Claude Sonnet 5", "alias": "sonnet"}, {"id": "claude-sonnet-5-5", "name": "Claude Sonnet 5.5"},
	   {"id": "claude-haiku-4-5-20251001", "name": "Claude Haiku 4.5", "alias": "haiku"}],
	  "openai": [{"id": "gpt-6-sol", "name": "GPT-6 Sol"}, {"id": "gpt-6-luna", "name": "GPT-6 Luna"}]}}`), &doc)
	return doc
}

func TestBuildProposal(t *testing.T) {
	finds := []found{
		{Provider: "anthropic", ID: "claude-haiku-5-6", Name: "Claude Haiku 5.6", In: 0.1, Out: 0.5, PriceKnow: true, From: true},
		{Provider: "anthropic", ID: "claude-sonnet-5-5", Name: "Claude Sonnet 5.5"}, // already in the registry
		{Provider: "anthropic", ID: "claude-fable-5-1", Name: "Claude Fable 5.1"},   // a line the registry does not have: never mapped
		{Provider: "anthropic", ID: "claude-sonnet-4-5", Name: "Claude Sonnet 4.5"}, // lower than every active Sonnet: replaces nothing
		{Provider: "openai", ID: "gpt-6.1-sol", Name: "GPT-6.1 Sol"},                // same family, higher version
		{Provider: "openai", ID: "gpt-6.1-nova", Name: "GPT-6.1 Nova"},              // a new family: not mapped to Sol or Luna
	}
	p := buildProposal(proposalDoc(), finds, nil)
	by := map[string]proposalEntry{}
	for _, e := range p.Add {
		by[e.ID] = e
	}
	if len(p.Add) != 5 || by["claude-sonnet-5-5"].ID != "" {
		t.Errorf("only models the registry lacks are offered: %v", p.Add)
	}
	if h := by["claude-haiku-5-6"]; h.Replaces != "claude-haiku-4-5-20251001" || h.Gate || !h.From || !h.PriceKnow {
		t.Errorf("haiku 5.6 should replace Haiku 4.5 with a flagged price: %+v", h)
	}
	if by["claude-fable-5-1"].Replaces != "" || by["claude-sonnet-4-5"].Replaces != "" || by["gpt-6.1-nova"].Replaces != "" {
		t.Errorf("no match is never mapped: %+v", p.Add)
	}
	if s := by["gpt-6.1-sol"]; s.Replaces != "gpt-6-sol" {
		t.Errorf("sol 6.1 should replace sol 6: %+v", s)
	}
	// the registry already holds Sonnet 5 and 5.5: offered for retirement, and it changes the gate model
	if len(p.Retire) != 1 || p.Retire[0].Old != "claude-sonnet-5" || p.Retire[0].New != "claude-sonnet-5-5" || !p.Retire[0].Gate {
		t.Errorf("retire: %+v", p.Retire)
	}
	// t-f094: Haiku 4.5 and GPT-6 Sol are replaced by adds in this proposal, so they are not current
	if strings.Join(p.Current, ",") != "Claude Opus 5.5,Claude Sonnet 5.5,GPT-6 Luna" {
		t.Errorf("current: %v", p.Current)
	}
	// a replacement that would change the gate model is flagged on its add row too
	doc := proposalDoc()
	e := buildProposal(doc, []found{{Provider: "anthropic", ID: "claude-sonnet-5-6", Name: "Claude Sonnet 5.6"}}, nil).Add[0]
	if e.Replaces != "claude-sonnet-5-5" || e.Gate {
		t.Errorf("5.6 replaces the highest lower active one, 5.5, which is not the default: %+v", e)
	}
}

func TestApplyProposalAddsBeforeItRetires(t *testing.T) {
	doc := proposalDoc()
	add := map[string]any{"id": "claude-sonnet-5-6", "provider": "anthropic", "name": "Claude Sonnet 5.6", "input_price": 2.0, "output_price": 10.0}
	// retiring Sonnet 5 in favour of a model added in the same apply works only because the add comes first
	if err := applyProposal(doc, nil, []map[string]any{add}, [][2]string{{"claude-sonnet-5", "claude-sonnet-5-6"}}); err != nil {
		t.Fatal(err)
	}
	if entry(t, doc, "claude-sonnet-5-6")["alias"] != "sonnet" || defaultOf(doc, "evaluator", "claude") != "claude-sonnet-5-6" || entry(t, doc, "claude-sonnet-5")["legacy"] != true {
		t.Errorf("alias, default and legacy flag: %v", doc)
	}
	if !modelTiersValid(doc) {
		t.Error("the applied registry must be valid")
	}
	for name, bad := range map[string][]map[string]any{
		"an id already in the registry": {{"id": "claude-opus-5-5", "provider": "anthropic", "name": "x"}},
		"an id with a path":             {{"id": "../x", "provider": "anthropic", "name": "x"}},
		"an unknown provider":           {{"id": "m-1", "provider": "acme", "name": "x"}},
		"a negative price":              {{"id": "m-2", "provider": "openai", "name": "x", "input_price": -1.0}},
	} {
		if err := applyProposal(proposalDoc(), nil, bad, nil); err == nil {
			t.Errorf("%s should be refused", name)
		}
	}
	if err := applyProposal(proposalDoc(), nil, nil, [][2]string{{"claude-sonnet-5", "nope"}}); err == nil {
		t.Error("a retire onto a model that does not exist should be refused")
	}
}

// t-f094: one Apply that retires X onto X.1 and X.1 onto X.2 ends every alias and default on X.2 (defaults are shown on the Claude line: an
// OpenAI entry holds none for the registry agent), whatever order the pairs come in;
// with the X.2 add and its pair left out, X goes to X.1. Expected values are worked out by hand in the ticket's plan.md.
func TestApplyProposalResolvesAChainedRetire(t *testing.T) {
	sol := func() map[string]any {
		doc := proposalDoc()
		m := doc["models"].(map[string]any)
		m["openai"] = append(m["openai"].([]any), map[string]any{"id": "gpt-6.1-sol", "name": "GPT-6.1 Sol"})
		return doc
	}
	add62 := map[string]any{"id": "gpt-6.2-sol", "provider": "openai", "name": "GPT-6.2 Sol", "input_price": 1.0, "output_price": 2.0}
	for name, pairs := range map[string][][2]string{
		"ui order": {{"gpt-6.1-sol", "gpt-6.2-sol"}, {"gpt-6-sol", "gpt-6.1-sol"}},
		"reverse":  {{"gpt-6-sol", "gpt-6.1-sol"}, {"gpt-6.1-sol", "gpt-6.2-sol"}},
	} {
		doc := sol()
		if err := applyProposal(doc, nil, []map[string]any{add62}, pairs); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if entry(t, doc, "gpt-6-sol")["legacy"] != true || entry(t, doc, "gpt-6.1-sol")["legacy"] != true || entry(t, doc, "gpt-6.2-sol")["legacy"] != nil {
			t.Errorf("%s: 6 and 6.1 legacy, 6.2 active: %v", name, doc["models"])
		}
		if !modelTiersValid(doc) {
			t.Errorf("%s: the applied registry must be valid", name)
		}
	}
	haiku := func() map[string]any {
		doc := proposalDoc()
		m := doc["models"].(map[string]any)
		m["anthropic"] = append(m["anthropic"].([]any), map[string]any{"id": "claude-haiku-5-5", "name": "Claude Haiku 5.5", "alias": ""})
		return doc
	}
	add56 := map[string]any{"id": "claude-haiku-5-6", "provider": "anthropic", "name": "Claude Haiku 5.6", "input_price": 0.1, "output_price": 0.5}
	doc := haiku()
	if err := applyProposal(doc, nil, []map[string]any{add56}, [][2]string{{"claude-haiku-5-5", "claude-haiku-5-6"}, {"claude-haiku-4-5-20251001", "claude-haiku-5-5"}}); err != nil {
		t.Fatal(err)
	}
	if entry(t, doc, "claude-haiku-5-6")["alias"] != "haiku" || defaultOf(doc, "light", "claude") != "claude-haiku-5-6" || !modelTiersValid(doc) {
		t.Errorf("haiku alias and the light default end on 5.6: %v %v", doc["models"], doc["defaults"])
	}
	doc = haiku() // the 5.6 add and its replace unticked: the retire row's own target holds
	if err := applyProposal(doc, nil, nil, [][2]string{{"claude-haiku-4-5-20251001", "claude-haiku-5-5"}}); err != nil {
		t.Fatal(err)
	}
	if entry(t, doc, "claude-haiku-5-5")["alias"] != "haiku" || entry(t, doc, "claude-haiku-5-5")["legacy"] != nil || defaultOf(doc, "light", "claude") != "claude-haiku-5-5" {
		t.Errorf("without the add, 4.5 moves to 5.5, which stays active: %v", doc["models"])
	}
	doc = haiku() // the same pair twice is one step
	if err := applyProposal(doc, nil, nil, [][2]string{{"claude-haiku-4-5-20251001", "claude-haiku-5-5"}, {"claude-haiku-4-5-20251001", "claude-haiku-5-5"}}); err != nil {
		t.Errorf("an identical pair sent twice should collapse: %v", err)
	}
	for name, pairs := range map[string][][2]string{
		"a cycle":                           {{"claude-haiku-4-5-20251001", "claude-haiku-5-5"}, {"claude-haiku-5-5", "claude-haiku-4-5-20251001"}},
		"one old with two targets":          {{"claude-haiku-4-5-20251001", "claude-haiku-5-5"}, {"claude-haiku-4-5-20251001", "claude-opus-5-5"}},
		"a pair retargeted to itself":       {{"claude-haiku-4-5-20251001", "claude-haiku-4-5-20251001"}},
		"a cycle the first pair leads into": {{"claude-opus-5-5", "claude-haiku-4-5-20251001"}, {"claude-haiku-4-5-20251001", "claude-haiku-5-5"}, {"claude-haiku-5-5", "claude-haiku-4-5-20251001"}},
	} {
		if err := applyProposal(haiku(), nil, nil, pairs); err == nil {
			t.Errorf("%s should be refused", name)
		}
	}
}

// t-f094: with registry {X} and finds X.1 and X.2, each add replaces the highest lower model of its line among the registry and the other adds.
func TestBuildProposalChainsAddsOfOneLine(t *testing.T) {
	p := buildProposal(proposalDoc(), []found{{Provider: "openai", ID: "gpt-6.2-sol", Name: "GPT-6.2 Sol"}, {Provider: "openai", ID: "gpt-6.1-sol", Name: "GPT-6.1 Sol"}}, nil)
	by := map[string]string{}
	for _, e := range p.Add {
		by[e.ID] = e.Replaces
	}
	if by["gpt-6.1-sol"] != "gpt-6-sol" || by["gpt-6.2-sol"] != "gpt-6.1-sol" {
		t.Errorf("6.1 replaces 6, 6.2 replaces 6.1: %v", by)
	}
	for _, c := range p.Current {
		if c == "GPT-6 Sol" {
			t.Errorf("a model an add replaces is not current: %v", p.Current)
		}
	}
	doc := proposalDoc()
	adds := []map[string]any{{"id": "gpt-6.1-sol", "provider": "openai", "name": "a"}, {"id": "gpt-6.2-sol", "provider": "openai", "name": "b"}}
	if err := applyProposal(doc, nil, adds, [][2]string{{"gpt-6-sol", "gpt-6.1-sol"}, {"gpt-6.1-sol", "gpt-6.2-sol"}}); err != nil || entry(t, doc, "gpt-6.1-sol")["legacy"] != true || entry(t, doc, "gpt-6.2-sol")["legacy"] != nil {
		t.Errorf("everything ticked ends on 6.2: %v %v", err, doc["models"])
	}
	// a find the registry already holds as legacy is not an add, so it never makes the active one stop being current
	doc = proposalDoc()
	m := doc["models"].(map[string]any)
	m["openai"] = append(m["openai"].([]any), map[string]any{"id": "gpt-6.1-sol", "name": "GPT-6.1 Sol", "legacy": true})
	p = buildProposal(doc, []found{{Provider: "openai", ID: "gpt-6.1-sol", Name: "GPT-6.1 Sol"}}, nil)
	if len(p.Add) != 0 || !slices.Contains(p.Current, "GPT-6 Sol") {
		t.Errorf("a legacy find adds nothing and GPT-6 Sol stays current: %v %v", p.Add, p.Current)
	}
}

// A saved source is an https address of a docs page of a known provider; the Models API kind is retired (t-a324).
func TestModelSourcesValidation(t *testing.T) {
	ok := func(src string) bool {
		var doc map[string]any
		_ = json.Unmarshal([]byte(`{"defaults":{},"models":{"anthropic":[],"openai":[]},"sources":[`+src+`]}`), &doc)
		return modelTiersValid(doc)
	}
	if !ok(`{"url":"https://example.com/models","kind":"docs","provider":"openai"}`) {
		t.Error("a docs source was refused")
	}
	for _, bad := range []string{
		`{"url":"http://example.com/","kind":"docs","provider":"openai"}`,
		`{"url":"https://127.0.0.1/","kind":"docs","provider":"openai"}`,
		`{"url":"https://example.com/","kind":"scrape","provider":"openai"}`,
		`{"url":"https://example.com/","kind":"docs","provider":"acme"}`,
		`{"url":"https://api.anthropic.com/v1/models","kind":"api","provider":"anthropic"}`,
	} {
		if ok(bad) {
			t.Errorf("should be refused: %s", bad)
		}
	}
}

// t-a324. Protects Admin's Refresh (POST /api/admin/model-tiers/refresh): with both provider keys in the environment it sends no key
// header on any request, and a source of the retired kind is never fetched, even when it reaches refreshSources without the read's drop.
func TestRefreshSendsNoKeyAndNeverFetchesARetiredSource(t *testing.T) {
	const key = "sk-test-secret-1234567890"
	t.Setenv("ANTHROPIC_API_KEY", key)
	t.Setenv("OPENAI_API_KEY", key)
	var hosts, keyed []string
	o := stub(t, func(w http.ResponseWriter, r *http.Request) {
		hosts = append(hosts, r.Host)
		if r.Header.Get("x-api-key") != "" || r.Header.Get("Authorization") != "" {
			keyed = append(keyed, r.Host)
		}
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprint(w, docsPage)
	})
	doc := proposalDoc()
	doc["sources"] = []any{
		map[string]any{"url": "https://ok.test/models", "kind": "docs", "provider": "anthropic"},
		map[string]any{"url": "https://api.anthropic.com/v1/models", "kind": "api", "provider": "anthropic"},
		map[string]any{"url": "https://api.openai.com/v1/models", "kind": "api", "provider": "openai"},
		map[string]any{"url": "https://evil.test/models", "kind": "docs", "provider": "openai"}, // resolves private: refused
	}
	res, st := refreshSources(doc, -1, o)
	if len(keyed) != 0 || !slices.Equal(hosts, []string{"ok.test"}) {
		t.Errorf("requests went to %v, with a key to %v; want one keyless request to ok.test", hosts, keyed)
	}
	if len(st) != 4 || !st[0].OK || st[0].Status != "checked just now" || st[1].OK || st[2].OK || st[3].OK ||
		st[1].Status != "refused: "+retiredSourceKind || !strings.HasPrefix(st[3].Status, "refused: ") {
		t.Errorf("statuses: %+v", st)
	}
	if body, _ := json.Marshal(map[string]any{"proposal": res["proposal"], "sources": st}); strings.Contains(string(body), key) {
		t.Errorf("the key appears in the response: %s", body)
	}
	if p := res["proposal"].(proposal); len(p.Add) != 1 || p.Add[0].ID != "claude-haiku-5-6" || p.Add[0].Replaces != "claude-haiku-4-5-20251001" {
		t.Errorf("proposal: %+v", p)
	}
	if _, only := refreshSources(doc, 3, o); len(only) != 1 || only[0].Index != 3 { // one source by index
		t.Errorf("a single refresh: %+v", only)
	}
}

// legacyTiersFile writes a user model-tiers file as one saved before the Models API kind was retired: a docs source, then the two
// api sources, with the seed beside it. It returns the user file's path.
func legacyTiersFile(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("CANON_HOME", dir)
	old := modelTiersPath
	modelTiersPath = filepath.Join(dir, "seed.json")
	t.Cleanup(func() { modelTiersPath = old })
	seed := regDoc()
	seed["sources"] = []any{map[string]any{"url": "https://seed.example/models", "kind": "docs", "provider": "anthropic"}}
	raw, _ := json.Marshal(seed)
	if err := os.WriteFile(modelTiersPath, raw, 0o644); err != nil {
		t.Fatal(err)
	}
	user := regDoc()
	user["my_presets"] = []any{}
	user["sources"] = []any{
		map[string]any{"url": "https://example.com/models", "kind": "docs", "provider": "openai", "checked_at": "2026-12-01T10:00:00Z", "last_ok": true, "last_status": "checked just now"},
		map[string]any{"url": "https://api.anthropic.com/v1/models", "kind": "api", "provider": "anthropic"},
		map[string]any{"url": "https://api.openai.com/v1/models", "kind": "api", "provider": "openai"},
	}
	ub, _ := json.Marshal(user)
	if err := os.MkdirAll(filepath.Dir(modelTiersUserFile()), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(modelTiersUserFile(), ub, 0o644); err != nil {
		t.Fatal(err)
	}
	return modelTiersUserFile()
}

// t-a324. Protects the saved model-tiers file and GET /api/admin/model-tiers: a file that still lists Models API sources reads back
// with its docs source only and everything else as saved; the GET says how many it left out until a save writes the file without
// them, and never after.
func TestLegacyAPISourcesAreDroppedOnReadAndGoneAfterASave(t *testing.T) {
	file := legacyTiersFile(t)
	get := func() map[string]any {
		w := httptest.NewRecorder()
		handleGet(w, httptest.NewRequest("GET", "/api/admin/model-tiers", nil))
		var m map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &m)
		return m
	}
	page := get()
	srcs := anySlice(page["sources"])
	if len(srcs) != 1 || sourceURL(srcs[0]) != "https://example.com/models" || srcs[0].(map[string]any)["checked_at"] != "2026-12-01T10:00:00Z" {
		t.Fatalf("sources read back: %v", page["sources"])
	}
	if page[retiredSourcesKey] != 2.0 {
		t.Fatalf("the read should report 2 retired sources, got %v", page[retiredSourcesKey])
	}
	if _, kept := page["my_presets"]; !kept || defaultOf(page, "plan", "claude") != "claude-opus-5-5" {
		t.Errorf("the rest of the file changed: %v", page)
	}
	if raw, _ := os.ReadFile(file); !strings.Contains(string(raw), `"api"`) {
		t.Error("a read must not rewrite the file")
	}
	if page2 := get(); page2[retiredSourcesKey] != 2.0 {
		t.Errorf("until a save, every read reports it: %v", page2[retiredSourcesKey])
	}
	if res := saveModelTiers(page); res["ok"] != true { // Admin posts back what it read, count and all
		t.Fatalf("save: %v", res)
	}
	raw, _ := os.ReadFile(file)
	if strings.Contains(string(raw), `"api"`) || strings.Contains(string(raw), retiredSourcesKey) || !strings.Contains(string(raw), "https://example.com/models") {
		t.Errorf("the saved file: %s", raw)
	}
	if after := get(); len(anySlice(after["sources"])) != 1 || after[retiredSourcesKey] != nil {
		t.Errorf("after a save: sources %v, count %v", after["sources"], after[retiredSourcesKey])
	}
}

// t-a324. Protects the same file when every source it lists is retired: the list reads back empty (the seed's sources are not put
// back in place of ones the person had), and a file without retired sources reports nothing.
func TestLegacyFileWithOnlyAPISourcesReadsBackEmpty(t *testing.T) {
	file := legacyTiersFile(t)
	var user map[string]any
	raw, _ := os.ReadFile(file)
	_ = json.Unmarshal(raw, &user)
	user["sources"] = anySlice(user["sources"])[1:]
	raw, _ = json.Marshal(user)
	_ = os.WriteFile(file, raw, 0o644)
	doc, dropped := common.LoadModelTiersDropped(file, modelTiersPath)
	if list, isList := doc["sources"].([]any); !isList || len(list) != 0 || dropped != 2 {
		t.Errorf("sources %v, dropped %d", doc["sources"], dropped)
	}
	if _, dropped := common.LoadModelTiersDropped("", modelTiersPath); dropped != 0 {
		t.Errorf("the seed has no retired source, got %d", dropped)
	}
}

// t-a324. Protects POST /api/admin/model-tiers (Admin's add-source and every save): a source of the retired kind is refused with a
// message that says what to use, a docs source is saved.
func TestSaveRouteRefusesTheRetiredSourceKind(t *testing.T) {
	legacyTiersFile(t)
	post := func(doc map[string]any) (int, string) {
		body, _ := json.Marshal(doc)
		req := httptest.NewRequest(http.MethodPost, "/api/admin/model-tiers", strings.NewReader(string(body)))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Origin", "http://127.0.0.1:8423")
		w := httptest.NewRecorder()
		handlePost(w, req)
		var res map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &res)
		return w.Code, fmt.Sprint(res["error"])
	}
	doc := loadModelTiers()
	doc["sources"] = append(anySlice(doc["sources"]), map[string]any{"url": "https://api.anthropic.com/v1/models", "kind": "api", "provider": "anthropic"})
	if code, msg := post(doc); code != http.StatusBadRequest || msg != "kind api is retired: use a docs source" {
		t.Errorf("an api source: %d %q", code, msg)
	}
	doc["sources"] = []any{map[string]any{"url": "https://example.com/other", "kind": "docs", "provider": "anthropic"}}
	if code, msg := post(doc); code != http.StatusOK {
		t.Errorf("a docs source: %d %q", code, msg)
	}
	if got := anySlice(loadModelTiers()["sources"]); len(got) != 1 || sourceURL(got[0]) != "https://example.com/other" {
		t.Errorf("saved sources: %v", got)
	}
}
