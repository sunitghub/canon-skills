package common

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

// t-3425: the model registry's one owner for every reader: the board (its routes, audit, retire/remove, Admin's options) and the
// daemon (which model a Cockpit session starts on). The registry is $CANON_HOME/cockpit/model-tiers.json, else the install's seed
// tools/sprint-check-app/model-tiers.json: {"defaults": {step: {agent: id}}, "models": {provider: [entry...]}, "copilot_models": [...]}.

// ModelIDRe is what a model id or alias may look like: it reaches a command line and a file name (t-7e36).
var ModelIDRe = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)

// ModelValueRe is the guard on a value that becomes an agent's --model argv element (t-3425 moved it here from the daemon): it must START
// with a letter or digit, so `--model --dangerously-skip-permissions` can never be built from a file the configured agent can write.
var ModelValueRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

// t-8f6d + t-2cc8: the registry's defaults are one model id per step and agent: defaults.<step>.<agent>. This table is their one owner
// (validation, the migration, retire/remove, the Refresh flag, the audit names and the Pipeline rows read it; static/cockpit-admin.js
// mirrors it for the cards). A claude pick is an Anthropic model; a copilot pick is an Anthropic or an OpenAI model (Copilot CLI runs both).
var (
	TierSteps     = []string{"plan", "speccheck", "build", "close", "reviewer", "evaluator", "evaluator2", "light"} // the order a sprint runs them (Admin numbers them so)
	TierAgents    = []string{"claude", "copilot"}
	TierStepLabel = map[string]string{"plan": "Plan", "build": "Build", "close": "Close", "speccheck": "Spec check", "reviewer": "Reviewer", "evaluator": "Evaluator", "evaluator2": "Second eval", "light": "Simple / Light work"}
	TierStepRole  = map[string]string{"speccheck": "advisory", "reviewer": "advisory", "evaluator": "binding", "evaluator2": "advisory"} // shown after the label in Admin
	// TierStepChecks: the step whose work this one checks (t-3425): Admin notes a checker picked the same as the maker (never blocks).
	// t-9b13: the spec check grades the plan, so it is compared with Plan.
	TierStepChecks = map[string]string{"speccheck": "plan", "reviewer": "build", "evaluator": "build"}
	// GateAgentStep: the Admin step that picks each gate agent's model (t-9b13), so a page never guesses it from the agent's role
	GateAgentStep = map[string]string{"canon-spec-checker": "speccheck", "canon-reviewer": "reviewer", "canon-evaluator": "evaluator"}
	// TierStepFrom: a step added after a registry was saved starts from this step's picks (t-9b13: the spec check from the Reviewer's)
	// t-3e06: the Close step (the session's model from close.started) from the Reviewer's: a judgment model in every preset, where Build's
	// would put an Economy close on Haiku (the t-c3gi failure)
	TierStepFrom   = map[string]string{"speccheck": "reviewer", "close": "reviewer"}
	TierAgentLabel = map[string]string{"claude": "Claude Code", "copilot": "Copilot CLI"}
	// TierStepAnytime: a step used throughout a sprint, not at one point in it: Admin gives it no number (t-864c, user)
	TierStepAnytime = map[string]bool{"light": true}
	// TierStepOptional: a step whose "no pick" means Off (t-864c: the second evaluator runs only once a model is picked)
	TierStepOptional = map[string]bool{"evaluator2": true}
)

// RegistryAgent is the agent whose picks are registry ids (models.anthropic): registry moves (retire, remove, the Refresh flag) touch
// its picks only. A Copilot CLI pick is Copilot's own id (t-aba6), another id space, even where the two spell a model the same way.
const RegistryAgent = "claude"

// CopilotFormOf is a registry id in Copilot's spelling: the two version numbers joined by a dot and a release date dropped
// (claude-sonnet-5-5 -> claude-sonnet-5.5, claude-haiku-4-5-20251001 -> claude-haiku-4.5); an id with one version number
// (claude-sonnet-5, gpt-6-luna) is the same in both. A pure function of the string (tests/model-registry-parity.sh spells the same rule).
var registryVersionRe = regexp.MustCompile(`^(claude-[a-z]+-[0-9]+)-([0-9]+)(-[0-9]{8})?$`)

func CopilotFormOf(id string) string { return registryVersionRe.ReplaceAllString(id, "$1.$2") }

// AliasOf is an entry's alias, trimmed; a missing or null alias is "".
func AliasOf(m map[string]any) string { a, _ := m["alias"].(string); return strings.TrimSpace(a) }

// RegistryModel finds an entry by id across providers.
func RegistryModel(doc map[string]any, id string) (prov string, entry map[string]any) {
	models, _ := doc["models"].(map[string]any)
	for p, raw := range models {
		list, _ := raw.([]any)
		for _, e := range list {
			if m, ok := e.(map[string]any); ok && fmt.Sprint(m["id"]) == id {
				return p, m
			}
		}
	}
	return "", nil
}

func IsLegacy(m map[string]any) bool { b, _ := m["legacy"].(bool); return b }

// HaikuClass: a Haiku model (its alias is haiku, or its id names haiku). The Evaluator and the Second eval are never one, under any agent
// (user, 2026-11-14).
func HaikuClass(id string, m map[string]any) bool {
	return strings.EqualFold(AliasOf(m), "haiku") || strings.Contains(strings.ToLower(id), "haiku")
}

// t-8cdd: a cache read costs a share of the input price that differs by model (the entry's cache_read_rate).
const DefaultCacheReadRate = 0.1

// CacheReadRate reads an entry's cache_read_rate: ok only for a number above 0 and at most 1.
func CacheReadRate(m map[string]any) (float64, bool) {
	r, ok := m["cache_read_rate"].(float64)
	return r, ok && r > 0 && r <= 1
}

// PriceOnly (t-8cdd): a model shipped for its price. No canon preset, alias suggestion or Refresh replacement moves anything to it,
// until a person adopts it (ReleaseAdopted).
func PriceOnly(m map[string]any) bool { b, _ := m["price_only"].(bool); return b }

// ReleaseAdopted (t-4ab3) takes price_only off each model a person adopted: it has an alias, or is a step's default for the agent whose
// picks are registry ids (a Copilot pick is Copilot's own id). Returns the ids it released, so an open page can drop the flag too.
func ReleaseAdopted(doc map[string]any) []string {
	picked := map[string]bool{}
	defaults, _ := doc["defaults"].(map[string]any)
	for _, raw := range defaults {
		per, _ := raw.(map[string]any)
		if id, _ := per[RegistryAgent].(string); id != "" {
			picked[id] = true
		}
	}
	var released []string
	models, _ := doc["models"].(map[string]any)
	for _, raw := range models {
		list, _ := raw.([]any)
		for _, e := range list {
			m, _ := e.(map[string]any)
			id, _ := m["id"].(string)
			if PriceOnly(m) && (AliasOf(m) != "" || picked[id]) {
				delete(m, "price_only")
				released = append(released, id)
			}
		}
	}
	return released
}

// dropNonNumberRates (t-4ab3): a cache_read_rate that is not a number (a hand edit) is no rate, so the seed's or the default applies
// and the next save is not refused for it. A number out of range stays, for the save to name.
func dropNonNumberRates(doc map[string]any) {
	models, _ := doc["models"].(map[string]any)
	for _, raw := range models {
		list, _ := raw.([]any)
		for _, e := range list {
			m, _ := e.(map[string]any)
			if _, ok := m["cache_read_rate"].(float64); !ok {
				delete(m, "cache_read_rate")
			}
		}
	}
}

// fillFromSeed (t-8cdd) gives a model of the person's copy that the seed also has the seed's prices when both of its own are 0 or
// missing, and the seed's cache_read_rate when it has none. It changes nothing else and adds no model.
func fillFromSeed(doc, seed map[string]any) {
	models, _ := doc["models"].(map[string]any)
	shipped, _ := seed["models"].(map[string]any)
	for prov, raw := range models {
		list, _ := raw.([]any)
		seedList, _ := shipped[prov].([]any)
		byID := map[string]map[string]any{}
		for _, e := range seedList {
			if m, ok := e.(map[string]any); ok {
				byID[fmt.Sprint(m["id"])] = m
			}
		}
		for _, e := range list {
			m, ok := e.(map[string]any)
			if !ok {
				continue
			}
			s := byID[fmt.Sprint(m["id"])]
			if s == nil {
				continue
			}
			in, _ := m["input_price"].(float64)
			out, _ := m["output_price"].(float64)
			if in == 0 && out == 0 && s["input_price"] != nil && s["output_price"] != nil {
				m["input_price"], m["output_price"] = s["input_price"], s["output_price"]
			}
			if _, has := m["cache_read_rate"]; !has && s["cache_read_rate"] != nil {
				m["cache_read_rate"] = s["cache_read_rate"]
			}
		}
	}
}

// MigrateTierDefaults rewrites a registry saved before the reshape (defaults.eval and defaults.light by provider) in memory: the old
// Review & Eval pick becomes the reviewer and the evaluator for both agents, the old light pick the light for both, plan and build come
// from the seed's defaults. Every carried pick must pass today's rules (a model the agent can run, not legacy, never a Haiku evaluator):
// one that does not takes the seed's pick, so a migrated file never fails validation and locks Admin. The OpenAI picks drove nothing
// and are dropped (the models stay in models.openai). A file that already has new-shape steps (an old board saved over a new file) keeps
// them and only loses its old keys. A document in the new shape is left as it is. Returns whether it changed anything; the file on
// disk changes only on the next save.
func MigrateTierDefaults(doc, seed map[string]any) bool {
	d, _ := doc["defaults"].(map[string]any)
	if d == nil {
		return false
	}
	_, hasEval := d["eval"]
	light, _ := d["light"].(map[string]any)
	_, lightOld := light["anthropic"]
	_, lightOldO := light["openai"]
	if !hasEval && !lightOld && !lightOldO {
		return false
	}
	old := func(tier string) string {
		per, _ := d[tier].(map[string]any)
		id, _ := per["anthropic"].(string)
		return id
	}
	sd, _ := seed["defaults"].(map[string]any)
	seedPick := func(step, agent string) string {
		per, _ := sd[step].(map[string]any)
		id, _ := per[agent].(string)
		return id
	}
	out := map[string]any{}
	for _, step := range TierSteps {
		cur, _ := d[step].(map[string]any)
		per := map[string]any{}
		for _, agent := range TierAgents {
			if v, _ := cur[agent].(string); v != "" { // a new-shape pick already there (a mixed file) wins
				per[agent] = v
				continue
			}
			id, src := "", step
			if f := TierStepFrom[step]; f != "" { // a later step starts from the step it was copied from (t-9b13)
				src = f
			}
			switch src {
			case "reviewer", "evaluator":
				id = old("eval")
			case "light":
				id = old("light")
			}
			if agent == "copilot" { // t-aba6: a Copilot pick is Copilot's own id
				id = CopilotFormOf(id)
			}
			if id = FirstUsablePick(doc, step, agent, id, seedPick(step, agent)); id != "" {
				per[agent] = id
			}
		}
		out[step] = per
	}
	doc["defaults"] = out
	return true
}

// TierPickProblem says why one default cannot hold id, or "": a Claude Code pick is an active Anthropic model of the registry; a Copilot
// CLI pick is one of Copilot's own ids (t-aba6), a Claude or GPT model. Which Copilot models an account offers decides what Admin lists
// (tierOptions), never whether a saved pick is valid: a pick from another account, or one Copilot later drops, stays saved and shown.
// The binding evaluator is never a Haiku model under either agent (user, 2026-11-14).
func TierPickProblem(doc map[string]any, step, agent, id string) string {
	if id == "" && TierStepOptional[step] { // Off (t-864c)
		return ""
	}
	// t-864c: the two evaluators never share a model for one agent (the second is a second opinion), whichever of the two is changed
	if other := map[string]string{"evaluator2": "evaluator", "evaluator": "evaluator2"}[step]; other != "" {
		defaults, _ := doc["defaults"].(map[string]any)
		ev, _ := defaults[other].(map[string]any)
		if cur, _ := ev[agent].(string); cur != "" && cur == id {
			return "the same model as the " + TierStepLabel[other] + " default for " + TierAgentLabel[agent] + "; the two evaluators need different models (or set Second eval Off)"
		}
	}
	if agent == "copilot" {
		switch {
		case !ModelIDRe.MatchString(id) || CopilotGroup(id) == "":
			return id + " is not a Claude or GPT model id"
		case (step == "evaluator" || step == "evaluator2") && HaikuClass(id, nil):
			return map[string]string{"evaluator": "the binding evaluator", "evaluator2": "the Second eval"}[step] + " is never a Haiku model"
		}
		return ""
	}
	prov, m := RegistryModel(doc, id)
	switch {
	case m == nil:
		return id + " is not in the registry"
	case IsLegacy(m):
		return id + " is legacy"
	case prov != "anthropic":
		return id + " is an " + map[string]string{"anthropic": "Anthropic", "openai": "OpenAI"}[prov] + " model, which " + TierAgentLabel[agent] + " cannot run"
	case (step == "evaluator" || step == "evaluator2") && HaikuClass(id, m):
		return map[string]string{"evaluator": "the binding evaluator", "evaluator2": "the Second eval"}[step] + " is never a Haiku model"
	}
	return ""
}

// TierDefaultsProblem names the first default a save cannot hold ("the Evaluator default for Claude Code: ..."), or "" when all are
// fine: the refusal a person reads in Admin.
func TierDefaultsProblem(data map[string]any) string {
	defaults, _ := data["defaults"].(map[string]any)
	steps := make([]string, 0, len(defaults))
	for step := range defaults {
		steps = append(steps, step)
	}
	slices.Sort(steps)
	for _, step := range steps {
		if TierStepLabel[step] == "" {
			return "defaults: unknown step " + step + " (steps: " + strings.Join(TierSteps, ", ") + ")"
		}
		per, _ := defaults[step].(map[string]any)
		agents := make([]string, 0, len(per))
		for agent := range per {
			agents = append(agents, agent)
		}
		slices.Sort(agents)
		for _, agent := range agents {
			if TierAgentLabel[agent] == "" {
				return "defaults." + step + ": unknown agent " + agent + " (agents: " + strings.Join(TierAgents, ", ") + ")"
			}
			if why := TierPickProblem(data, step, agent, fmt.Sprint(per[agent])); why != "" {
				return TierSlot(step+"."+agent) + ": " + why
			}
		}
	}
	return ""
}

// MigrateCopilotPicks (t-aba6): a registry saved before Copilot picks were Copilot's own ids may hold registry spellings there. Each is
// respelled once (CopilotFormOf); nothing is dropped, and Copilot's current list plays no part (it decides only what Admin offers), so
// the result is the same on every read. Returns whether it changed anything; the file changes on the next save.
func MigrateCopilotPicks(doc map[string]any) bool {
	d, _ := doc["defaults"].(map[string]any)
	changed := false
	for _, step := range TierSteps {
		per, _ := d[step].(map[string]any)
		cur, _ := per["copilot"].(string)
		if next := CopilotFormOf(cur); per != nil && next != cur {
			per["copilot"] = next
			changed = true
		}
	}
	return changed
}

// FirstUsablePick is the first of ids one default may hold today (TierPickProblem), or "": the one fallback rule both migrations use.
func FirstUsablePick(doc map[string]any, step, agent string, ids ...string) string {
	for _, id := range ids {
		if id != "" && TierPickProblem(doc, step, agent, id) == "" {
			return id
		}
	}
	return ""
}

// TierSlot names one default for a person: "the Evaluator default for Claude Code".
func TierSlot(slot string) string {
	step, agent, _ := strings.Cut(slot, ".")
	return "the " + TierStepLabel[step] + " default for " + TierAgentLabel[agent]
}

// CopilotGroup is a Copilot model's family, the one owner of the rule (user, 2026-11-14: Anthropic and OpenAI models only): "Anthropic"
// for claude-*, "OpenAI" for gpt-*, "" for any other (not a Copilot CLI pick canon offers or keeps). Admin lists models under it.
func CopilotGroup(id string) string {
	switch {
	case strings.HasPrefix(id, "claude-"):
		return "Anthropic"
	case strings.HasPrefix(id, "gpt-"):
		return "OpenAI"
	}
	return ""
}

// ModelTiersUserFile is the person's copy of the registry: $CANON_HOME/cockpit/model-tiers.json (default ~/.canon/cockpit).
func ModelTiersUserFile() string {
	home := os.Getenv("CANON_HOME")
	if home == "" {
		h, _ := os.UserHomeDir()
		home = filepath.Join(h, ".canon")
	}
	return filepath.Join(home, "cockpit", "model-tiers.json")
}

// FillNewSteps (t-9b13) gives a registry saved before a step existed that step's picks, copied from TierStepFrom's step (written so on
// its next save). A step with any pick of its own is left alone. Reports whether it changed doc.
func FillNewSteps(doc map[string]any) bool {
	d, _ := doc["defaults"].(map[string]any)
	if d == nil {
		return false
	}
	changed := false
	for step, from := range TierStepFrom {
		if _, ok := d[step]; ok {
			continue
		}
		src, _ := d[from].(map[string]any)
		per := map[string]any{}
		for _, agent := range TierAgents {
			if v, _ := src[agent].(string); v != "" {
				per[agent] = v
			}
		}
		d[step], changed = per, true
	}
	return changed
}

// LoadModelTiers reads the registry: the person's copy (userFile) when it parses, else the seed (seedFile); a copy saved before a
// key existed gets the seed's (sources, copilot_models), a model with no price or cache rate gets the seed's (fillFromSeed), and an
// old shape is read migrated (written so on its next save). Read-only.
func LoadModelTiers(userFile, seedFile string) map[string]any {
	doc, _ := LoadModelTiersDropped(userFile, seedFile)
	return doc
}

// dropRetiredSources (t-a324) takes every source of kind "api" out of doc and reports how many went: the Models API
// kind is retired, and a file saved while it existed still lists it. Everything else in doc is left as it is.
func dropRetiredSources(doc map[string]any) int {
	list, ok := doc["sources"].([]any)
	if !ok {
		return 0
	}
	kept := make([]any, 0, len(list))
	for _, e := range list {
		if s, isMap := e.(map[string]any); isMap && s["kind"] == "api" {
			continue
		}
		kept = append(kept, e)
	}
	doc["sources"] = kept // still a list, even when empty: the person's file had sources, so the seed's are not put back
	return len(list) - len(kept)
}

// DropRetiredSteps (t-f38f) takes the Lite evaluator's pick (`liteeval`, a step Lite removed) out of doc's defaults and out of every
// my_presets entry's picks, so a file saved while it existed still loads and saves. Reports whether it changed doc.
func DropRetiredSteps(doc map[string]any) bool {
	changed := false
	if d, _ := doc["defaults"].(map[string]any); d != nil {
		if _, ok := d["liteeval"]; ok { // t-f38f
			delete(d, "liteeval") // t-f38f
			changed = true
		}
	}
	list, _ := doc["my_presets"].([]any)
	for _, e := range list {
		p, _ := e.(map[string]any)
		picks, _ := p["picks"].(map[string]any)
		if _, ok := picks["liteeval"]; ok { // t-f38f
			delete(picks, "liteeval") // t-f38f
			changed = true
		}
	}
	return changed
}

// LoadModelTiersDropped is LoadModelTiers plus how many retired Models API sources the read left out (t-a324). The file itself is
// not rewritten here: the next save writes it without them, and until then every read reports the same count.
func LoadModelTiersDropped(userFile, seedFile string) (map[string]any, int) {
	empty := map[string]any{
		"defaults": map[string]any{"plan": map[string]any{}, "build": map[string]any{}, "close": map[string]any{}, "reviewer": map[string]any{}, "evaluator": map[string]any{}, "light": map[string]any{}, "speccheck": map[string]any{}, "evaluator2": map[string]any{}},
		"models":   map[string]any{"anthropic": []any{}, "openai": []any{}},
	}
	var found []map[string]any
	for _, p := range []string{userFile, seedFile} {
		data, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		var parsed map[string]any
		if json.Unmarshal(data, &parsed) == nil && parsed != nil {
			found = append(found, parsed)
		}
	}
	if len(found) == 0 {
		return empty, 0
	}
	// t-d40b: the same for the Refresh sources: a user file saved before they existed gets the seed's list.
	if _, ok := found[0]["sources"]; !ok && len(found) > 1 {
		if u, ok := found[len(found)-1]["sources"]; ok {
			found[0]["sources"] = u
		}
	}
	// t-aba6: the Copilot fallback list too (a user file saved before it existed gets the seed's).
	if _, ok := found[0]["copilot_models"]; !ok && len(found) > 1 {
		if u, ok := found[len(found)-1]["copilot_models"]; ok {
			found[0]["copilot_models"] = u
		}
	}
	dropNonNumberRates(found[0])
	if len(found) > 1 { // t-8cdd: found[0] is the person's copy, the last the seed
		fillFromSeed(found[0], found[len(found)-1])
	}
	// t-8f6d: a user file saved before the per-step, per-agent defaults is read in the new shape (written so on its next save);
	// t-aba6: and its Copilot picks in Copilot's own ids.
	DropRetiredSteps(found[0])
	MigrateTierDefaults(found[0], found[len(found)-1])
	FillNewSteps(found[0])
	MigrateCopilotPicks(found[0])
	ReleaseAdopted(found[0])
	return found[0], dropRetiredSources(found[0])
}

// AdminStageModel (t-3425) is Admin's pick for one step and agent, as the agent's --model takes it: Claude Code gets the registry entry's
// alias when it has one, else the id; Copilot its own id as saved. "" when there is no pick or the value could not be a --model value (ModelValueRe).
// The one rule the daemon's session start and `canon-go stage-model` (sprint approve's line) share.
func AdminStageModel(doc map[string]any, step, agent string) string {
	defaults, _ := doc["defaults"].(map[string]any)
	per, _ := defaults[step].(map[string]any)
	id, _ := per[agent].(string)
	if agent == RegistryAgent {
		if _, m := RegistryModel(doc, id); m != nil && AliasOf(m) != "" {
			id = AliasOf(m)
		}
	}
	if !ModelValueRe.MatchString(id) {
		return ""
	}
	return id
}
