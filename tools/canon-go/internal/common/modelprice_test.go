package common

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

const shippedSeed = "../../../sprint-check-app/model-tiers.json"

func readDoc(t *testing.T, path string) map[string]any {
	t.Helper()
	var doc map[string]any
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &doc)
	}
	if err != nil {
		t.Fatal(err)
	}
	return doc
}

// t-8cdd. Protects every registry read (board, daemon, cost): a saved copy takes the seed's prices only for a model with neither
// price set, and the seed's cache rate only where it has none. Nothing else changes, no model is added, the file is not written.
func TestSeedFill(t *testing.T) {
	dir := t.TempDir()
	user, seed := filepath.Join(dir, "user.json"), filepath.Join(dir, "seed.json")
	os.WriteFile(seed, []byte(`{"models":{"anthropic":[
	 {"id":"zero","input_price":4,"output_price":20,"cache_read_rate":0.05},
	 {"id":"set","input_price":4,"output_price":20,"cache_read_rate":0.05},
	 {"id":"oneside","input_price":4,"output_price":20},
	 {"id":"own","input_price":4,"output_price":20,"cache_read_rate":0.05},
	 {"id":"missing","input_price":2,"output_price":10},
	 {"id":"onlyshipped","input_price":1,"output_price":5}],
	 "openai":[{"id":"other","input_price":9,"output_price":9}]}}`), 0o644)
	saved := `{"models":{"anthropic":[
	 {"id":"zero","input_price":0,"output_price":0},
	 {"id":"set","input_price":7,"output_price":8},
	 {"id":"oneside","input_price":0,"output_price":8},
	 {"id":"own","input_price":1,"output_price":1,"cache_read_rate":0.3},
	 {"id":"missing"},
	 {"id":"other","input_price":0,"output_price":0}]}}`
	os.WriteFile(user, []byte(saved), 0o644)
	doc := LoadModelTiers(user, seed)
	var want []any
	json.Unmarshal([]byte(`[
	 {"id":"zero","input_price":4,"output_price":20,"cache_read_rate":0.05},
	 {"id":"set","input_price":7,"output_price":8,"cache_read_rate":0.05},
	 {"id":"oneside","input_price":0,"output_price":8},
	 {"id":"own","input_price":1,"output_price":1,"cache_read_rate":0.3},
	 {"id":"missing","input_price":2,"output_price":10},
	 {"id":"other","input_price":0,"output_price":0}]`), &want)
	if got := doc["models"].(map[string]any)["anthropic"]; !reflect.DeepEqual(got, any(want)) {
		t.Errorf("filled: %v", got)
	}
	if b, _ := os.ReadFile(user); string(b) != saved {
		t.Error("a read must not write the file")
	}
}

// t-8cdd. Protects what a rate may be: a number above 0 and at most 1.
func TestCacheReadRate(t *testing.T) {
	for _, bad := range []any{nil, 0.0, -0.1, 1.5, "0.05", []any{}, map[string]any{}} {
		if _, ok := CacheReadRate(map[string]any{"cache_read_rate": bad}); ok {
			t.Errorf("%v should not be a rate", bad)
		}
	}
	for _, good := range []float64{0.025, 1} {
		if r, ok := CacheReadRate(map[string]any{"cache_read_rate": good}); !ok || r != good {
			t.Errorf("%v should be a rate", good)
		}
	}
}

// t-8cdd. Protects the release's seed: the three new models and every cache rate, as the pricing page lists them.
func TestShippedSeedPrices(t *testing.T) {
	doc := readDoc(t, shippedSeed)
	for id, w := range map[string][2]float64{"claude-opus-5-6": {4, 20}, "claude-sonnet-5-6": {2, 10}, "claude-fable-5-2": {8, 40}} {
		_, m := RegistryModel(doc, id)
		if m == nil || m["input_price"] != w[0] || m["output_price"] != w[1] || !PriceOnly(m) || AliasOf(m) != "" {
			t.Errorf("%s: %v", id, m)
		}
	}
	rates := map[string]float64{"claude-fable-5-2": 0.025, "claude-fable-5-1": 0.025, "claude-opus-5-6": 0.05, "claude-opus-5-5": 0.05, "claude-sonnet-5-6": 0.05, "claude-sonnet-5-5": 0.05, "gpt-6.1-sol": 0.05}
	for _, list := range doc["models"].(map[string]any) {
		for _, e := range list.([]any) {
			m := e.(map[string]any)
			if r, _ := m["cache_read_rate"].(float64); r != rates[m["id"].(string)] {
				t.Errorf("%s: cache rate %v, want %v", m["id"], r, rates[m["id"].(string)])
			}
		}
	}
}

// t-8cdd. Protects Admin's presets: with the price_only models in the seed, each canon preset resolves to the picks it gave without them.
func TestPriceOnlyModelsNeverChangePresetPicks(t *testing.T) {
	doc, old := readDoc(t, shippedSeed), readDoc(t, shippedSeed)
	var kept []any
	for _, e := range old["models"].(map[string]any)["anthropic"].([]any) {
		if !PriceOnly(e.(map[string]any)) {
			kept = append(kept, e)
		}
	}
	old["models"].(map[string]any)["anthropic"] = kept
	ids := map[string][]string{}
	for _, e := range doc["copilot_models"].([]any) {
		ids["copilot"] = append(ids["copilot"], e.(map[string]any)["id"].(string))
	}
	presets := doc["presets"].([]any)
	if len(presets) != 4 {
		t.Fatalf("%d presets", len(presets))
	}
	for _, p := range presets {
		got, _ := ResolvePreset(doc, p.(map[string]any), TierAgents, ids)
		want, _ := ResolvePreset(old, p.(map[string]any), TierAgents, ids)
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%v: %v, want %v", p.(map[string]any)["id"], got, want)
		}
	}
}

// t-4ab3. Protects every registry read (board, daemon, cost): a price_only model a person adopted (alias or a claude default) is read as a
// normal one, one nobody adopted stays held, a Copilot pick adopts nothing, and the read writes no file.
func TestAdoptedModelsAreReleased(t *testing.T) {
	dir := t.TempDir()
	user := filepath.Join(dir, "user.json")
	saved := `{"defaults":{"build":{"claude":"m-default"},"light":{"copilot":"m-copilot"}},"models":{"anthropic":[
	 {"id":"m-alias","name":"A","alias":"sonnet","price_only":true,"input_price":1},{"id":"m-default","price_only":true},
	 {"id":"m-held","alias":"","price_only":true},{"id":"m-copilot","price_only":true}]}}`
	os.WriteFile(user, []byte(saved), 0o644)
	doc := LoadModelTiers(user, shippedSeed)
	for id, held := range map[string]bool{"m-alias": false, "m-default": false, "m-held": true, "m-copilot": true} {
		_, m := RegistryModel(doc, id)
		if _, has := m["price_only"]; has != held {
			t.Errorf("%s: price_only present %v, want %v", id, has, held)
		}
	}
	if _, m := RegistryModel(doc, "m-alias"); !reflect.DeepEqual(m, map[string]any{"id": "m-alias", "name": "A", "alias": "sonnet", "input_price": 1.0}) {
		t.Errorf("only the flag goes: %v", m)
	}
	var raw map[string]any
	json.Unmarshal([]byte(saved), &raw)
	if ids := ReleaseAdopted(raw); !reflect.DeepEqual(ids, []string{"m-alias", "m-default"}) {
		t.Errorf("the save names what it released: %v", ids)
	}
	if b, _ := os.ReadFile(user); string(b) != saved {
		t.Error("a read must not write the file")
	}
}

// t-4ab3. Protects the same reads from a hand-edited copy: a rate that is not a number takes the seed's, or goes when the seed has none;
// a wrong number stays for the save to name; a price that is not a number behaves as a missing one.
func TestSeedFillHandEdited(t *testing.T) {
	dir := t.TempDir()
	user, seed := filepath.Join(dir, "user.json"), filepath.Join(dir, "seed.json")
	os.WriteFile(seed, []byte(`{"models":{"anthropic":[{"id":"rated","input_price":4,"output_price":20,"cache_read_rate":0.05},{"id":"plain","input_price":4,"output_price":20}]}}`), 0o644)
	read := func(id, fields string) map[string]any {
		os.WriteFile(user, []byte(`{"models":{"anthropic":[{"id":"`+id+`",`+fields+`}]}}`), 0o644)
		_, m := RegistryModel(LoadModelTiers(user, seed), id)
		return m
	}
	for _, bad := range []string{`null`, `"0.05"`, `[]`, `{}`, `true`} {
		if r := read("rated", `"cache_read_rate":`+bad)["cache_read_rate"]; r != 0.05 {
			t.Errorf("%s with a shipped rate: %v", bad, r)
		}
		if r, has := read("plain", `"cache_read_rate":`+bad)["cache_read_rate"]; has {
			t.Errorf("%s with no shipped rate: %v", bad, r)
		}
	}
	if r := read("rated", `"cache_read_rate":2`)["cache_read_rate"]; r != 2.0 {
		t.Errorf("a wrong number is left for the save to refuse: %v", r)
	}
	if m := read("plain", `"input_price":"3","output_price":"9"`); m["input_price"] != 4.0 || m["output_price"] != 20.0 {
		t.Errorf("two text prices: %v", m)
	}
	if m := read("plain", `"input_price":"3","output_price":9`); m["input_price"] != "3" || m["output_price"] != 9.0 {
		t.Errorf("one text price: %v", m)
	}
}
