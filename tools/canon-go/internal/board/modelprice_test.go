package board

import (
	"encoding/json"
	"fmt"
	"math/rand"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"canon/internal/common"
)

// t-8cdd. Protects sprint token-spend --record's cost_usd: cache reads are priced at the model's cache_read_rate, filled from the
// seed for a saved copy that has none, else 0.1. Values are worked out by hand in the ticket's acceptance C1.
func TestTokenSpendCostUSDCacheRate(t *testing.T) {
	f := newTSFix(t)
	old := modelTiersPath
	modelTiersPath = filepath.Join(f.home, "seed.json")
	defer func() { modelTiersPath = old }()
	f.write(modelTiersPath, `{"models":{"anthropic":[{"id":"claude-sonnet-5-6","input_price":2,"output_price":10,"cache_read_rate":0.05},{"id":"claude-opus-5-6","input_price":4,"output_price":20,"cache_read_rate":0.05}]}}`)
	f.write(filepath.Join(f.home, "cockpit", "model-tiers.json"), `{"models":{"anthropic":[{"id":"claude-sonnet-5-6","input_price":2,"output_price":10},{"id":"claude-opus-5-6","input_price":4,"output_price":20},{"id":"claude-fable-5-2","input_price":8,"output_price":40,"cache_read_rate":0.025},{"id":"claude-bad","input_price":2,"output_price":10,"cache_read_rate":7}]}}`)
	f.events("t-aaaa", "10:00:00", "11:00:00", "12:00:00")
	f.ev("t-aaaa", "10:30:00", "plan.approved")
	f.ev("t-aaaa", "10:50:00", "close.started")
	f.plan("t-aaaa", "10:30:00")
	usage := func(ts, id, model string, in, cw, cr, out int) string {
		return fmt.Sprintf(`{"type":"assistant","message":{"model":"%s","id":"%s","content":[],"usage":{"input_tokens":%d,"cache_creation_input_tokens":%d,"cache_read_input_tokens":%d,"output_tokens":%d}},"timestamp":"2026-10-01T%s.000Z","cwd":"CWD"}`, model, id, in, cw, cr, out, ts)
	}
	f.main("s1",
		usage("10:10:00", "msg_1", "claude-sonnet-5-6", 0, 0, 1000000, 0),              // plan: $0.10
		usage("10:40:00", "msg_2", "claude-fable-5-2", 0, 0, 1000000, 0),               // build: $0.20
		usage("10:55:00", "msg_3", "claude-bad", 0, 0, 1000000, 0),                     // wrapup: a bad rate reads 0.1: $0.20
		usage("11:30:00", "msg_4", "claude-opus-5-6", 100000, 100000, 1000000, 100000), // close: 0.4 + 0.5 + 0.2 + 2.0 = $3.10
	)
	f.run("--ticket", "t-aaaa", "--record")
	st := f.steps()
	want(t, st["plan"], "cost_usd=0.1000")
	want(t, st["build"], "cost_usd=0.2000")
	want(t, st["wrapup"], "cost_usd=0.2000")
	want(t, st["close"], "cost_usd=3.1000")
}

func priceDoc() map[string]any {
	var doc map[string]any
	_ = json.Unmarshal([]byte(`{"models":{"anthropic":[
	 {"id":"claude-opus-5-5","name":"Claude Opus 5.5","alias":"opus","input_price":4,"output_price":20},
	 {"id":"claude-haiku-5-5","name":"Claude Haiku 5.5","alias":"haiku","input_price":0,"output_price":0},
	 {"id":"claude-sonnet-5-5","name":"Claude Sonnet 5.5","alias":"sonnet","input_price":2,"output_price":10}],"openai":[]},"defaults":{}}`), &doc)
	return doc
}

// t-8cdd. Protects POST /api/admin/model-tiers/refresh: the offer table for a model the registry already has (acceptance C6).
func TestProposalPriceTable(t *testing.T) {
	for name, c := range map[string]struct {
		f    found
		want bool
	}{
		"a different price":            {found{ID: "claude-opus-5-5", In: 5, Out: 25, PriceKnow: true}, true},
		"the same price":               {found{ID: "claude-opus-5-5", In: 4, Out: 20, PriceKnow: true}, false},
		"from over a set price":        {found{ID: "claude-opus-5-5", In: 5, Out: 25, PriceKnow: true, From: true}, false},
		"no price":                     {found{ID: "claude-opus-5-5"}, false},
		"a price of 0":                 {found{ID: "claude-opus-5-5", In: 0, Out: 25, PriceKnow: true}, false},
		"firm over 0/0":                {found{ID: "claude-haiku-5-5", In: 1, Out: 5, PriceKnow: true}, true},
		"from over 0/0":                {found{ID: "claude-haiku-5-5", In: 1, Out: 5, PriceKnow: true, From: true}, true},
		"a model not in the registry":  {found{ID: "claude-opus-9", In: 1, Out: 5, PriceKnow: true}, false},
		"the other provider's same id": {found{ID: "claude-opus-5-5", Provider: "openai", In: 1, Out: 5, PriceKnow: true}, false},
	} {
		if c.f.Provider == "" {
			c.f.Provider = "anthropic"
		}
		got := buildProposal(priceDoc(), []found{c.f}, nil).Price
		if (len(got) == 1) != c.want {
			t.Errorf("%s: %+v", name, got)
		}
		if c.want && len(got) == 1 && (got[0].In != c.f.In || got[0].From != c.f.From || got[0].ID != c.f.ID) {
			t.Errorf("%s: %+v", name, got[0])
		}
	}
	// one side of a price is enough to differ, and enough to count as set
	for name, c := range map[string]struct {
		in, out float64 // the registry's price
		f       found
		want    bool
	}{
		"only the input differs":         {4, 20, found{In: 5, Out: 20, PriceKnow: true}, true},
		"only the output differs":        {4, 20, found{In: 4, Out: 25, PriceKnow: true}, true},
		"from over an input-only price":  {4, 0, found{In: 5, Out: 25, PriceKnow: true, From: true}, false},
		"from over an output-only price": {0, 20, found{In: 5, Out: 25, PriceKnow: true, From: true}, false},
		"a page output of 0":             {4, 20, found{In: 5, Out: 0, PriceKnow: true}, false},
		"a price not marked known":       {4, 20, found{In: 5, Out: 25}, false},
	} {
		doc := priceDoc()
		entry(t, doc, "claude-opus-5-5")["input_price"], entry(t, doc, "claude-opus-5-5")["output_price"] = c.in, c.out
		c.f.Provider, c.f.ID = "anthropic", "claude-opus-5-5"
		if got := buildProposal(doc, []found{c.f}, nil).Price; (len(got) == 1) != c.want {
			t.Errorf("%s: %+v", name, got)
		}
	}
	// merging copies of one id: a difference on either side disputes it for good; a "from" on either copy sticks
	p5 := found{ID: "x", In: 5, Out: 25, PriceKnow: true}
	p6, bare, from := p5, found{ID: "x"}, p5
	p6.In, from.From = 6, true
	if m := mergeFinds([]found{p5, p6, bare, p5})[0]; m.PriceKnow || m.From || m.In != 0 || m.Out != 0 {
		t.Errorf("an input-only difference is a dispute that lasts: %+v", m)
	}
	for _, set := range [][]found{{p5, from}, {from, p5}} {
		if m := mergeFinds(set)[0]; !m.PriceKnow || !m.From || m.In != 5 {
			t.Errorf("a from on either copy sticks: %+v", m)
		}
	}
	for _, set := range [][]found{{p5, bare}, {bare, p5}, {p5, p5}} {
		if m := mergeFinds(set)[0]; !m.PriceKnow || m.From || m.In != 5 || m.Out != 25 {
			t.Errorf("%+v: %+v", set, m)
		}
	}
	// two pages that disagree offer nothing, in either order and even when a third agrees with one of them
	a := found{Provider: "anthropic", ID: "claude-opus-5-5", In: 5, Out: 25, PriceKnow: true}
	b := a
	b.Out = 30
	for _, set := range [][]found{{a, b}, {b, a}, {a, b, a}} {
		if got := buildProposal(priceDoc(), mergeFinds(set), nil).Price; len(got) != 0 {
			t.Errorf("disagreeing pages: %+v", got)
		}
	}
	fromToo := a
	fromToo.From = true
	if got := buildProposal(priceDoc(), mergeFinds([]found{a, fromToo}), nil).Price; len(got) != 0 {
		t.Errorf("a from on one of two copies still counts: %+v", got)
	}
}

// t-8cdd. Protects Refresh's shipped offers: a price_only seed model the registry lacks is the only row for its id, replaces nothing
// and takes the seed's price; other seed models are not offered; a price_only entry neither retires nor is retired or replaced.
func TestProposalSeedOffersAndPriceOnly(t *testing.T) {
	var seed map[string]any
	_ = json.Unmarshal([]byte(`{"models":{"anthropic":[
	 {"id":"claude-sonnet-5-6","name":"Claude Sonnet 5.6","price_only":true,"input_price":2,"output_price":10,"cache_read_rate":0.05},
	 {"id":"claude-sonnet-4","name":"Claude Sonnet 4","input_price":3,"output_price":15}]}}`), &seed)
	p := buildProposal(priceDoc(), []found{{Provider: "anthropic", ID: "claude-sonnet-5-6", Name: "page", In: 9, Out: 9, PriceKnow: true}}, seed)
	if len(p.Add) != 1 || !p.Add[0].PriceOnly || p.Add[0].Replaces != "" || p.Add[0].In != 2 || p.Add[0].CacheRate != 0.05 || len(p.Retire) != 0 {
		t.Fatalf("shipped offer: %+v", p)
	}
	if o := p.Add[0]; !o.PriceKnow || o.Out != 10 || o.Name != "Claude Sonnet 5.6" || o.Provider != "anthropic" {
		t.Errorf("the offer carries the seed's name and prices: %+v", o)
	}
	held := priceDoc()
	list := held["models"].(map[string]any)["anthropic"].([]any)
	held["models"].(map[string]any)["anthropic"] = append(list, map[string]any{"id": "claude-sonnet-5-6", "name": "s", "price_only": true})
	p = buildProposal(held, []found{{Provider: "anthropic", ID: "claude-sonnet-5-7", Name: "S7"}}, seed)
	if len(p.Retire) != 0 || len(p.Add) != 1 || p.Add[0].Replaces != "claude-sonnet-5-5" {
		t.Errorf("a price_only entry is left alone: %+v", p)
	}
	// a newer active model of the line never retires a held one
	newer := priceDoc()
	newer["models"].(map[string]any)["anthropic"] = []any{
		map[string]any{"id": "claude-sonnet-5-6", "name": "s6", "price_only": true},
		map[string]any{"id": "claude-sonnet-5-7", "name": "s7"}}
	if p = buildProposal(newer, nil, nil); len(p.Retire) != 0 {
		t.Errorf("a price_only entry is never retired: %+v", p.Retire)
	}
	// a page listing the shipped id and a newer one: the newer never replaces the shipped offer
	p = buildProposal(priceDoc(), []found{{Provider: "anthropic", ID: "claude-sonnet-5-6", Name: "S6"}, {Provider: "anthropic", ID: "claude-sonnet-5-7", Name: "S7"}}, seed)
	for _, a := range p.Add {
		if a.ID == "claude-sonnet-5-7" && a.Replaces != "claude-sonnet-5-5" {
			t.Errorf("a shipped offer is never replaced: %+v", a)
		}
	}
	// the wire keys the page reads to leave a shipped offer unticked and send it back as price_only
	b, _ := json.Marshal(p.Add)
	if !strings.Contains(string(b), `"price_only":true`) || !strings.Contains(string(b), `"cache_read_rate":0.05`) {
		t.Errorf("shipped offer keys: %s", b)
	}
}

// t-8cdd. Protects POST /api/admin/model-tiers/refresh: the per-model page lookup for Anthropic's overview, and the statuses.
func TestRefreshModelPageLookupAndStatuses(t *testing.T) {
	var paths []string
	o := stub(t, func(w http.ResponseWriter, r *http.Request) {
		paths = append(paths, r.URL.Path)
		w.Header().Set("Content-Type", "text/html")
		switch r.URL.Path {
		case "/docs/models/overview":
			fmt.Fprint(w, `<p>claude-opus-5-5</p>`+strings.Repeat(" x", 200)+`<p>claude-fable-9</p>`)
		case "/docs/models/opus-5-5/overview":
			fmt.Fprint(w, `<p>claude-opus-9-9 $1 $1</p>`+strings.Repeat(" x", 200)+`<p>claude-opus-5-5 $5 $25</p>`)
		case "/empty":
			fmt.Fprint(w, `<p>nothing here</p>`)
		case "/priced/models/overview":
			fmt.Fprint(w, `<p>claude-opus-5-5 $5 $25</p>`)
		case "/bare":
			fmt.Fprint(w, `<p>claude-opus-5-5</p>`)
		case "/many/models/overview":
			for i := range 20 {
				fmt.Fprintf(w, `<p>claude-m-%d</p>`, i)
			}
		default:
			http.NotFound(w, r)
		}
	})
	doc := priceDoc()
	src := func(u string) any { return map[string]any{"url": u, "kind": "docs", "provider": "anthropic"} }
	doc["sources"] = []any{src("https://ok.test/docs/models/overview"), src("https://ok.test/empty"), src("https://ok.test/bare")}
	res, st := refreshSources(doc, -1, o)
	if st[0].Status != "checked just now" || st[1].Status != "no models found" || st[2].Status != "no prices found" || !st[1].OK {
		t.Errorf("statuses: %+v", st)
	}
	p := res["proposal"].(proposal)
	if len(p.Price) != 1 || p.Price[0].ID != "claude-opus-5-5" || p.Price[0].In != 5 || p.Price[0].Out != 25 {
		t.Errorf("only that id's price is taken from its page: %+v", p.Price)
	}
	if len(p.Add) != 1 || p.Add[0].ID != "claude-fable-9" || p.Add[0].PriceKnow {
		t.Errorf("a failed lookup leaves the id unpriced: %+v", p.Add)
	}
	paths = nil
	doc["sources"] = []any{src("https://ok.test/priced/models/overview")}
	refreshSources(doc, -1, o)
	if len(paths) != 1 {
		t.Errorf("an id that already has a price is not looked up: %v", paths)
	}
	paths = nil
	doc["sources"] = []any{src("https://ok.test/bare")}
	refreshSources(doc, -1, o)
	if len(paths) != 1 {
		t.Errorf("only a models overview has model pages: %v", paths)
	}
	paths = nil
	doc["sources"] = []any{src("https://ok.test/many/models/overview")}
	refreshSources(doc, -1, o)
	if len(paths) != 1+maxModelPages {
		t.Errorf("%d requests, want the source and %d model pages", len(paths), maxModelPages)
	}
}

// t-8cdd. Protects POST /api/admin/model-tiers/apply: only the ticked prices change, a bad one refuses the whole batch and leaves
// the file as it was, and each change is logged.
func TestApplyPrices(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("CANON_HOME", dir)
	old := modelTiersPath
	modelTiersPath = filepath.Join(dir, "seed.json")
	defer func() { modelTiersPath = old }()
	doc := regDoc()
	if res := saveModelTiers(doc); res["ok"] != true {
		t.Fatal(res)
	}
	entry(t, doc, "claude-opus-5-5")["input_price"], entry(t, doc, "claude-opus-5-5")["output_price"] = 4.0, 5.0
	if res := saveModelTiers(doc); res["ok"] != true {
		t.Fatal(res)
	}
	before, _ := os.ReadFile(modelTiersUserFile())
	post := func(body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		handlePost(w, httptest.NewRequest(http.MethodPost, "/api/admin/model-tiers/apply", strings.NewReader(body)))
		return w
	}
	for _, bad := range []string{`{"id":"nope","input_price":1,"output_price":2}`, `{"id":"claude-sonnet-5","input_price":0,"output_price":2}`,
		`{"id":"claude-sonnet-5","input_price":-1,"output_price":2}`, `{"id":"claude-sonnet-5","input_price":"1","output_price":2}`, `{"id":"claude-sonnet-5","output_price":2}`} {
		w := post(`{"price":[{"id":"claude-opus-5-5","input_price":6,"output_price":7},` + bad + `]}`)
		if now, _ := os.ReadFile(modelTiersUserFile()); w.Code != http.StatusBadRequest || string(now) != string(before) {
			t.Errorf("%s: %d %s", bad, w.Code, w.Body)
		}
	}
	if w := post(`{"price":[{"id":"claude-opus-5-5","input_price":6,"output_price":7}]}`); w.Code != http.StatusOK {
		t.Fatal(w.Body)
	}
	after := loadModelTiers()
	if entry(t, after, "claude-opus-5-5")["input_price"] != 6.0 || entry(t, after, "claude-sonnet-5")["input_price"] != nil {
		t.Errorf("only the ticked price changes: %v", after["models"])
	}
	logs, _ := filepath.Glob(filepath.Join(dir, "events", "*.jsonl"))
	var all []byte
	for _, f := range logs {
		b, _ := os.ReadFile(f)
		all = append(all, b...)
	}
	if !strings.Contains(string(all), `"model.price.claude-opus-5-5"`) || !strings.Contains(string(all), `"old":"4/5"`) || !strings.Contains(string(all), `"new":"6/7"`) {
		t.Errorf("no price event: %s", all)
	}
	// an add carries price_only and its rate, and moves nothing; a bad rate is refused
	if w := post(`{"add":[{"id":"claude-sonnet-5-6","provider":"anthropic","name":"S","input_price":2,"output_price":10,"price_only":true,"cache_read_rate":0.05}]}`); w.Code != http.StatusOK {
		t.Fatal(w.Body)
	}
	if m := entry(t, loadModelTiers(), "claude-sonnet-5-6"); m["price_only"] != true || m["cache_read_rate"] != 0.05 || m["alias"] != "" {
		t.Errorf("shipped add: %v", m)
	}
	if w := post(`{"add":[{"id":"claude-x-1","provider":"anthropic","name":"X","cache_read_rate":2}]}`); w.Code != http.StatusBadRequest {
		t.Errorf("a bad rate on an add: %d", w.Code)
	}
}

// t-8cdd. Protects Admin Save and Edit: a rate that is not in (0, 1] is refused and names the model; the shipped seed and a copy
// saved before the rate existed both save.
func TestSaveCacheRate(t *testing.T) {
	t.Setenv("CANON_HOME", t.TempDir())
	for _, bad := range []any{0.0, -1.0, 1.01, "x", []any{}} {
		doc := regDoc()
		entry(t, doc, "claude-opus-5-5")["cache_read_rate"] = bad
		if res := saveModelTiers(doc); res["ok"] != false || !strings.Contains(fmt.Sprint(res["error"]), "claude-opus-5-5") {
			t.Errorf("%v: %v", bad, res)
		}
	}
	for name, doc := range map[string]map[string]any{"old copy": regDoc(), "seed": nil} {
		if doc == nil {
			b, _ := os.ReadFile("../../../sprint-check-app/model-tiers.json")
			if err := json.Unmarshal(b, &doc); err != nil {
				t.Fatal(err)
			}
		}
		if res := saveModelTiers(doc); res["ok"] != true {
			t.Errorf("%s: %v", name, res)
		}
	}
}

// t-8cdd. Protects the same two routes from input canon does not control: random and broken pages and payload values end in a result
// or a refusal, never a panic or a saved bad price.
func TestPriceInputsMalformed(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	served := ""
	o := stub(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprint(w, served)
	})
	rows := 0
	bits := []string{"claude-opus-5-5 $5 $25 ", "claude-haiku-5-5 ", "$0 ", "$7 ", "<", ">", "<script>", "$", "from ", "1.2", "999999999999999999999999999999999999999999", "claude-", "opus-5", "-5", " ", "\r\n", "\u00a0", "\u2028", "\x00", "&#36;", "gpt-6-", "sol"}
	for range 500 {
		var b strings.Builder
		for range r.Intn(60) {
			b.WriteString(bits[r.Intn(len(bits))])
		}
		for _, prov := range []string{"anthropic", "openai"} {
			got := parseDocsPage(prov, b.String())
			doc := priceDoc()
			p := buildProposal(doc, mergeFinds(got), nil)
			lookupModelPages(prov, b.String(), got, o) // a broken source address
			for _, e := range p.Price {
				rows++
				if !(e.In > 0 && e.Out > 0) {
					t.Fatalf("%q offered %+v", b.String(), e)
				}
			}
		}
	}
	if rows == 0 {
		t.Fatal("no price row was ever offered, so the assertion above checked nothing")
	}
	for range 300 { // broken per-model pages, served to the lookup
		var b strings.Builder
		b.WriteString("claude-opus-5 ")
		for range r.Intn(60) {
			b.WriteString(bits[r.Intn(len(bits))])
		}
		served = "claude-opus-9 $1 $2 " + strings.Repeat(" x", 200) + b.String()
		got := []found{{Provider: "anthropic", ID: "claude-opus-5"}}
		lookupModelPages("anthropic", "https://ok.test/models/overview", got, o)
		if got[0].ID != "claude-opus-5" || (got[0].PriceKnow && got[0].In == 1 && got[0].Out == 2) {
			t.Fatalf("%q changed the id: %+v", served, got[0])
		}
	}
	for _, v := range []any{nil, "1", true, []any{}, map[string]any{}, -1.0, 0.0} {
		for _, p := range []map[string]any{{"id": v, "input_price": 1.0, "output_price": 1.0}, {"id": "claude-opus-5-5", "input_price": v, "output_price": 1.0}, {"id": "claude-opus-5-5", "input_price": 1.0, "output_price": v}} {
			if _, err := applyPrices(priceDoc(), []map[string]any{p}); err == nil {
				t.Errorf("%v should be refused", p)
			}
		}
	}
}

// tiersBoard is a board home with its own saved registry (nil = none) and seed ("" = no seed file).
func tiersBoard(t *testing.T, saved map[string]any, seed string) (post func(route, body string) (int, map[string]any), file func() string) {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("CANON_HOME", dir)
	old := modelTiersPath
	modelTiersPath = filepath.Join(dir, "seed.json")
	t.Cleanup(func() { modelTiersPath = old })
	if seed != "" {
		if err := os.WriteFile(modelTiersPath, []byte(seed), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if saved != nil {
		if res := saveModelTiers(saved); res["ok"] != true {
			t.Fatal(res)
		}
	}
	post = func(route, body string) (int, map[string]any) {
		w := httptest.NewRecorder()
		handlePost(w, httptest.NewRequest(http.MethodPost, "/api/admin/model-tiers"+route, strings.NewReader(body)))
		var res map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &res)
		return w.Code, res
	}
	file = func() string { b, _ := os.ReadFile(modelTiersUserFile()); return string(b) }
	return post, file
}

const shippedSonnet56 = `{"models":{"anthropic":[{"id":"claude-sonnet-5-6","name":"Claude Sonnet 5.6","price_only":true,"input_price":2,"output_price":10,"cache_read_rate":0.05}]}}`

// t-4ab3. Protects POST /api/admin/model-tiers: a save that adopts a price_only model writes it without the flag and names it, so the page
// can drop the flag from its own copy; the model then takes part in Refresh like any other.
func TestSaveAdoptedModel(t *testing.T) {
	_, file := tiersBoard(t, nil, "")
	held := map[string]any{"id": "claude-sonnet-5-6", "name": "Claude Sonnet 5.6", "price_only": true}
	doc := regDoc()
	models := doc["models"].(map[string]any)
	models["anthropic"] = append(models["anthropic"].([]any), held)
	if res := saveModelTiers(doc); res["ok"] != true || res["released"] != nil || !strings.Contains(file(), `"price_only": true`) {
		t.Fatalf("not adopted: %v", res)
	}
	doc["defaults"].(map[string]any)["build"].(map[string]any)["claude"] = "claude-sonnet-5-6"
	res := saveModelTiers(doc)
	if res["ok"] != true || fmt.Sprint(res["released"]) != "[claude-sonnet-5-6]" || strings.Contains(file(), "price_only") {
		t.Fatalf("adopted: %v\n%s", res, file())
	}
	p := buildProposal(loadModelTiers(), []found{{Provider: "anthropic", ID: "claude-sonnet-5-7", Name: "S7"}}, nil)
	if len(p.Add) != 1 || p.Add[0].Replaces != "claude-sonnet-5-6" {
		t.Errorf("a later model replaces the adopted one: %+v", p.Add)
	}
	retired := map[string]string{}
	for _, r := range p.Retire {
		retired[r.Old] = r.New
	}
	if retired["claude-sonnet-5-5"] != "claude-sonnet-5-6" {
		t.Errorf("the older one is offered for retirement onto it: %+v", p.Retire)
	}
}

// t-4ab3. Protects Admin Save after a hand edit: a text cache rate in the saved copy no longer makes every save fail.
func TestSaveCacheRateAfterHandEdit(t *testing.T) {
	_, file := tiersBoard(t, regDoc(), "")
	edited := strings.Replace(file(), `"id": "claude-opus-5-5"`, `"cache_read_rate": "0.05", "id": "claude-opus-5-5"`, 1)
	if edited == file() || os.WriteFile(modelTiersUserFile(), []byte(edited), 0o644) != nil {
		t.Fatal("the hand edit did not land")
	}
	if res := saveModelTiers(loadModelTiers()); res["ok"] != true {
		t.Error(res)
	}
}

// t-4ab3. Protects POST /api/admin/model-tiers/apply from a page loaded before price_only existed: the board takes the flag and the rate
// from the seed, keeps what the request does send, needs no seed, and an add adopted by the same request is a normal model.
func TestApplyShippedFromTheSeed(t *testing.T) {
	const add = `{"id":"claude-sonnet-5-6","provider":"anthropic","name":"S","input_price":2,"output_price":10`
	for name, c := range map[string]struct {
		seed, body string
		held       bool
		rate       any
	}{
		"old page":             {shippedSonnet56, `{"add":[` + add + `}]}`, true, 0.05},
		"sent values stay":     {shippedSonnet56, `{"add":[` + add + `,"price_only":false,"cache_read_rate":0.2}]}`, false, 0.2},
		"no seed":              {"", `{"add":[` + add + `,"price_only":true}]}`, true, nil},
		"not held in the seed": {strings.Replace(shippedSonnet56, `"price_only":true,`, "", 1), `{"add":[` + add + `}]}`, false, nil},
		"another provider's":   {strings.Replace(shippedSonnet56, "anthropic", "openai", 1), `{"add":[` + add + `}]}`, false, nil},
		"adopted by retire":    {shippedSonnet56, `{"add":[` + add + `}],"retire":[{"old":"claude-sonnet-5","new":"claude-sonnet-5-6"}]}`, false, 0.05},
	} {
		t.Run(name, func(t *testing.T) {
			post, file := tiersBoard(t, regDoc(), c.seed)
			if code, res := post("/apply", c.body); code != http.StatusOK {
				t.Fatal(res)
			}
			var saved map[string]any
			_ = json.Unmarshal([]byte(file()), &saved) // the file itself: a read would fill the rate
			if m := entry(t, saved, "claude-sonnet-5-6"); common.PriceOnly(m) != c.held || m["cache_read_rate"] != c.rate {
				t.Errorf("%v", m)
			}
		})
	}
}

// t-4ab3. Protects the same route from a malformed request: refused with the field named and the file untouched, beside a valid add too.
func TestApplyMalformedLists(t *testing.T) {
	post, file := tiersBoard(t, regDoc(), shippedSonnet56)
	before := file()
	const good = `{"id":"claude-x-1","provider":"anthropic","name":"X"}`
	refuse := func(field, body string) {
		t.Helper()
		code, res := post("/apply", body)
		if code != http.StatusBadRequest || res["ok"] != false || !strings.Contains(fmt.Sprint(res["error"]), field) || file() != before {
			t.Errorf("%s: %d %v", body, code, res)
		}
	}
	for _, bad := range []string{`{}`, `"x"`, `1`, `true`, `[1]`, `[null]`, `["x"]`, `[[]]`} {
		refuse("add", `{"add":`+bad+`,"price":[{"id":"claude-opus-5-5","input_price":6,"output_price":7}]}`)
		refuse("retire", `{"add":[`+good+`],"retire":`+bad+`}`)
		refuse("price", `{"add":[`+good+`],"price":`+bad+`}`)
	}
	for _, field := range []string{"input_price", "output_price", "cache_read_rate", "price_only"} {
		for _, bad := range []string{`null`, `"1"`, `[]`, `{}`} {
			refuse(field, `{"add":[`+good+`,{"id":"claude-x-2","provider":"anthropic","name":"Y","`+field+`":`+bad+`}]}`)
			refuse(field, `{"add":[{"id":"claude-opus-5-5","provider":"anthropic","name":"in the registry","`+field+`":`+bad+`}]}`)
		}
	}
	r := rand.New(rand.NewSource(2))
	vals := []string{`null`, `true`, `"1"`, `-1`, `0`, `0.5`, `1e400`, `[]`, `{}`, `"\u2028"`, `"claude-opus-5-5"`, `[[[[]]]]`}
	pick := func() string { return vals[r.Intn(len(vals))] }
	saved := 0
	for i := range 400 {
		body := fmt.Sprintf(`{"add":[{"id":"claude-f-%d","provider":"anthropic","name":%s,"input_price":%s,"output_price":%s,"cache_read_rate":%s,"price_only":%s}],"retire":%s,"price":%s}`,
			i, pick(), pick(), pick(), pick(), pick(), pick(), pick())
		if i%2 == 0 { // well-typed numbers, so some requests get through
			body = fmt.Sprintf(`{"add":[{"id":"claude-f-%d","provider":"anthropic","name":"F","input_price":%s,"output_price":1,"price_only":%s}]}`, i, pick(), pick())
		}
		code, res := post("/apply", body)
		if code != http.StatusOK && code != http.StatusBadRequest {
			t.Fatalf("%s: %d %v", body, code, res)
		}
		if code != http.StatusOK {
			continue
		}
		saved++
		var sent struct{ Add []map[string]any }
		var doc map[string]any
		if json.Unmarshal([]byte(body), &sent) != nil || json.Unmarshal([]byte(file()), &doc) != nil {
			t.Fatalf("accepted a body that does not parse: %s", body)
		}
		m := entry(t, doc, fmt.Sprintf("claude-f-%d", i))
		for _, k := range []string{"input_price", "output_price", "cache_read_rate"} { // what was accepted is a number, saved as sent
			v, has := sent.Add[0][k]
			if n, ok := v.(float64); has && (!ok || n < 0 || m[k] != n) {
				t.Fatalf("%s saved %v", body, m)
			}
		}
		if v, has := sent.Add[0]["price_only"]; has && v != common.PriceOnly(m) {
			t.Fatalf("%s saved %v", body, m)
		}
	}
	if saved == 0 {
		t.Fatal("no request was accepted, so the saved values were never checked")
	}
	if code, res := post("/apply", `{"add":null,"retire":null}`); code != http.StatusOK {
		t.Errorf("null lists mean none: %v", res)
	}
}

// t-4ab3. Protects POST /api/admin/model-tiers/refresh when the shipped list is broken: it says so and still answers, and it never saves the
// empty registry that would hide the seed once repaired.
func TestRefreshBrokenSeed(t *testing.T) {
	saved := func() map[string]any { d := regDoc(); d["sources"] = []any{}; return d } // no source, so no request leaves the test
	for name, c := range map[string][2]string{"missing": {"", "no such file"}, "not JSON": {"{", "unexpected end"}, "no models": {`{"defaults":{}}`, "no models"}, "null": {"null", "no models"}} {
		seed, why := c[0], c[1]
		t.Run(name, func(t *testing.T) {
			post, file := tiersBoard(t, saved(), seed)
			code, res := post("/refresh", `{}`)
			if msg, _ := res["seed_error"].(string); code != http.StatusOK || res["ok"] != true || !strings.Contains(msg, "shipped model list") || !strings.Contains(msg, why) || res["proposal"] == nil || res["data"] == nil {
				t.Errorf("with a saved copy: %d %v", code, res)
			}
			if err := os.Remove(modelTiersUserFile()); err != nil {
				t.Fatal(err)
			}
			if _, res = post("/refresh", `{}`); res["ok"] != true || res["seed_error"] == nil || file() != "" {
				t.Errorf("with no saved copy: %v, file %q", res, file())
			}
		})
	}
	seed, _ := json.Marshal(saved())
	fresh, freshFile := tiersBoard(t, nil, string(seed))
	if _, res := fresh("/refresh", `{}`); res["data"] == nil || freshFile() == "" {
		t.Errorf("a good seed and no saved copy: the check times are saved: %v", res)
	}
	post, _ := tiersBoard(t, saved(), shippedSonnet56)
	if _, res := post("/refresh", `{}`); res["ok"] != true || res["data"] == nil {
		t.Error(res)
	} else if _, has := res["seed_error"]; has {
		t.Errorf("a good seed: %v", res["seed_error"])
	}
}
