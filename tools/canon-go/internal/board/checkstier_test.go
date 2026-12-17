package board

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// editUserTiers rewrites the person's registry (CANON_HOME) through fn, the way a hand edit or the Admin page's save does.
func editUserTiers(t *testing.T, fn func(doc map[string]any)) {
	t.Helper()
	doc := loadModelTiers()
	fn(doc)
	b, _ := json.Marshal(doc)
	if err := os.WriteFile(modelTiersUserFile(), b, 0o644); err != nil {
		t.Fatal(err)
	}
}

func userTierCLI(t *testing.T) string {
	t.Helper()
	var out, errb strings.Builder
	if rc := pipelineUserTierCLI([]string{modelTiersPath}, &out, &errb); rc != 0 {
		t.Fatalf("user-tier = %d %q", rc, errb.String())
	}
	return strings.TrimSpace(out.String())
}

// t-525d: the stored checks_tier, not the picks, is the person's checks tier. Protects `canon-go user-tier`, which every sprint close, the
// board's Pipeline page and tools/pipeline.sh ask.
func TestStoredChecksTierWinsOverThePicks(t *testing.T) {
	pipelineEnv(t)
	// Balanced applied, then one step changed: still balanced (picks match no preset, the stored tier stays)
	pinModelTier(t, "balanced")
	editUserTiers(t, func(d map[string]any) {
		d["checks_tier"] = "balanced"
		d["defaults"].(map[string]any)["build"].(map[string]any)["claude"] = "claude-haiku-5-5"
	})
	if got := userTierCLI(t); got != "balanced" {
		t.Fatalf("balanced then Build changed = %s, want balanced", got)
	}
	// Economy applied, then every step Opus (Max's picks, light Haiku): checks stay economy, no flip to max
	pinModelTier(t, "max")
	editUserTiers(t, func(d map[string]any) { d["checks_tier"] = "economy" })
	if got := userTierCLI(t); got != "economy" {
		t.Fatalf("economy checks on Max's picks = %s, want economy", got)
	}
	// an edited Checks value wins on its own
	editUserTiers(t, func(d map[string]any) { d["checks_tier"] = "checker-not-builder" })
	if got := userTierCLI(t); got != "checker-not-builder" {
		t.Fatalf("edited Checks = %s", got)
	}
}

// t-525d: a file saved before checks_tier existed runs what it ran (the preset its picks match, else the seed default); a stored value that
// is no canon preset is never passed on. Protects the upgrade (no silent gate change) and `CANON_USER_TIER`'s source.
func TestChecksTierFallbackAndHostileValue(t *testing.T) {
	pipelineEnv(t)
	pinModelTier(t, "max") // no checks_tier: the matched preset
	if got := userTierCLI(t); got != "max" {
		t.Fatalf("no checks_tier on Max's picks = %s, want max", got)
	}
	pinModelTier(t, "custom") // matches nothing: the seed's default preset
	if got := userTierCLI(t); got != defaultPresetID() || got != "economy" {
		t.Fatalf("no checks_tier on custom picks = %s, want the seed default economy", got)
	}
	for _, bad := range []any{"../x", "nope", "", 7, nil, []any{"max"}} {
		editUserTiers(t, func(d map[string]any) { d["checks_tier"] = bad })
		if got := userTierCLI(t); got != "economy" {
			t.Fatalf("checks_tier %#v on custom picks = %s, want economy", bad, got)
		}
	}
}

// t-525d: the save refuses a checks_tier that is no canon preset id (top level and inside a person's preset), a preset named Custom or
// a canon name, and stores a valid one through the real route. Protects POST /api/admin/model-tiers.
func TestSaveValidatesChecksTierAndReservedNames(t *testing.T) {
	pipelineEnv(t)
	pinModelTier(t, "economy")
	save := func(fn func(d map[string]any)) map[string]any {
		d := loadModelTiers()
		fn(d)
		return saveModelTiers(d)
	}
	for _, bad := range []any{"../x", "nope", 7, "", []any{}} {
		res := save(func(d map[string]any) { d["checks_tier"] = bad })
		if res["ok"] == true || !strings.Contains(res["error"].(string), "checks_tier") {
			t.Fatalf("checks_tier %#v saved: %v", bad, res)
		}
	}
	if res := save(func(d map[string]any) {
		d["my_presets"] = []any{map[string]any{"id": "mine", "name": "Mine", "checks_tier": "../x", "picks": map[string]any{}}}
	}); res["ok"] == true || !strings.Contains(res["error"].(string), "checks_tier") {
		t.Fatalf("a preset with a bad checks_tier saved: %v", res)
	}
	for _, name := range []string{"Custom", " custom ", "Economy", "MAX QUALITY", "Checker ≠ builder"} {
		res := save(func(d map[string]any) {
			d["my_presets"] = []any{map[string]any{"id": "mine", "name": name, "picks": map[string]any{}}}
		})
		if res["ok"] == true || !strings.Contains(res["error"].(string), "reserved") {
			t.Fatalf("a preset named %q saved: %v", name, res)
		}
	}
	res := save(func(d map[string]any) {
		d["checks_tier"] = "balanced"
		d["my_presets"] = []any{map[string]any{"id": "mine", "name": "Economy + Opus", "checks_tier": "economy", "picks": map[string]any{}}}
	})
	if res["ok"] != true {
		t.Fatalf("a valid checks_tier did not save: %v", res)
	}
	if got := userTierCLI(t); got != "balanced" {
		t.Fatalf("after the real save, user-tier = %s, want balanced", got)
	}
	// the options route serves the effective value, the default preset and each preset's checks (a person's own keeps what it saved)
	view := tierOptionsView()
	if view["checks_tier"] != "balanced" || view["default_preset"] != "economy" {
		t.Fatalf("options route: checks_tier %v default_preset %v", view["checks_tier"], view["default_preset"])
	}
	for _, p := range view["presets"].([]map[string]any) {
		want := map[string]string{"mine": "economy", "max": "max"}[p["id"].(string)]
		if want != "" && p["checks_tier"] != want {
			t.Fatalf("preset %v serves checks_tier %v, want %s", p["id"], p["checks_tier"], want)
		}
	}
}
