package board

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"net/url"
	"os"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"canon/internal/common"
)

// t-d40b: what Refresh does with the pages it fetched. A source is a docs page (HTML with model ids and prices); t-a324 retired the
// Models API kind, so Refresh reads no key and sends none. The result is a PROPOSAL: models the
// registry does not have, each with an optional "replaces X" (same line, higher version), a flag when a price is unconfirmed, and the
// models already current. Nothing is written until the user applies it (applyProposal). t-8cdd: it also proposes price changes for
// models the registry has, and offers the seed's price_only models it lacks.

// found is one model a source mentions.
type found struct {
	Provider  string  `json:"provider"`
	ID        string  `json:"id"`
	Name      string  `json:"name"`
	In        float64 `json:"input_price"`
	Out       float64 `json:"output_price"`
	PriceKnow bool    `json:"price_known"`
	From      bool    `json:"price_from"` // the page says "from $x": a floor, not the price
	disputed  bool    // t-8cdd: two pages of the run gave different prices, so none is taken
}

var (
	claudeIDRe = regexp.MustCompile(`claude-[a-z]+(?:-[0-9]+){1,3}(?:-[0-9]{8})?`)
	gptIDRe    = regexp.MustCompile(`gpt-[0-9]+(?:\.[0-9]+)?-[a-z]+(?:-[a-z]+)?`)
	priceRe    = regexp.MustCompile(`(?i)(from\s+)?\$\s?([0-9]+(?:\.[0-9]+)?)`)
	tagRe      = regexp.MustCompile(`(?s)<script.*?</script>|<style.*?</style>|<[^>]+>`)
)

// parseDocsPage reads model ids out of an HTML or text page and, when two dollar amounts follow an id within 300 characters, takes them
// as the input and output price per million tokens (a "from" in front flags the price as a floor).
func parseDocsPage(provider, page string) []found {
	text := tagRe.ReplaceAllString(page, " ")
	text = strings.NewReplacer("&nbsp;", " ", "&#36;", "$").Replace(text)
	re := claudeIDRe
	if provider == "openai" {
		re = gptIDRe
	}
	seen := map[string]bool{}
	var out []found
	for _, loc := range re.FindAllStringIndex(text, -1) {
		id := text[loc[0]:loc[1]]
		if seen[id] {
			continue
		}
		seen[id] = true
		f := found{Provider: provider, ID: id, Name: displayName(id)}
		ms := priceRe.FindAllStringSubmatch(text[loc[1]:min(loc[1]+300, len(text))], 2)
		if len(ms) == 2 {
			f.In, _ = strconv.ParseFloat(ms[0][2], 64)
			f.Out, _ = strconv.ParseFloat(ms[1][2], 64)
			f.PriceKnow, f.From = true, strings.TrimSpace(ms[0][1]) != ""
		}
		out = append(out, f)
	}
	return out
}

// displayName turns claude-haiku-5-6 into "Claude Haiku 5.6" and gpt-6.1-sol into "GPT-6.1 Sol".
func displayName(id string) string {
	id = regexp.MustCompile(`-[0-9]{8}$`).ReplaceAllString(id, "")
	parts := strings.Split(id, "-")
	var words, nums []string
	for _, p := range parts {
		if _, err := strconv.Atoi(strings.ReplaceAll(p, ".", "")); err == nil {
			nums = append(nums, p)
		} else if p != "gpt" {
			words = append(words, strings.ToUpper(p[:1])+p[1:])
		}
	}
	ver := strings.Join(nums, ".")
	if strings.HasPrefix(id, "gpt-") {
		return "GPT-" + ver + " " + strings.Join(words, " ")
	}
	return strings.Join(words, " ") + " " + ver
}

// lineAndVersion splits a registry id into its model line and its version: claude-sonnet-5-5 -> ("sonnet", [5 5]); gpt-6.1-sol ->
// ("sol", [6 1]). A date suffix is dropped. ok is false for an id of neither shape.
func lineAndVersion(id string) (line string, ver []int, ok bool) {
	id = regexp.MustCompile(`-[0-9]{8}$`).ReplaceAllString(id, "")
	if m := regexp.MustCompile(`^claude-([a-z]+)((?:-[0-9]+)+)$`).FindStringSubmatch(id); m != nil {
		for _, n := range strings.Split(strings.TrimPrefix(m[2], "-"), "-") {
			v, _ := strconv.Atoi(n)
			ver = append(ver, v)
		}
		return m[1], ver, true
	}
	if m := regexp.MustCompile(`^gpt-([0-9]+(?:\.[0-9]+)?)-([a-z]+(?:-[a-z]+)?)$`).FindStringSubmatch(id); m != nil {
		for _, n := range strings.Split(m[1], ".") {
			v, _ := strconv.Atoi(n)
			ver = append(ver, v)
		}
		return m[2], ver, true
	}
	return "", nil, false
}

func versionLess(a, b []int) bool {
	for i := 0; i < len(a) || i < len(b); i++ {
		x, y := 0, 0
		if i < len(a) {
			x = a[i]
		}
		if i < len(b) {
			y = b[i]
		}
		if x != y {
			return x < y
		}
	}
	return false
}

// proposalEntry is one model Refresh offers to add, with the model it would replace (empty when none matches).
type proposalEntry struct {
	found
	Replaces    string `json:"replaces,omitempty"`      // id of the active model of the same line and a lower version
	ReplacesAll string `json:"replaces_name,omitempty"` // its display name
	Gate        bool   `json:"changes_gate_model,omitempty"`
	// t-8cdd: a shipped offer: the seed's price_only model with its cache-read rate
	PriceOnly bool    `json:"price_only,omitempty"`
	CacheRate float64 `json:"cache_read_rate,omitempty"`
}

// priceEntry (t-8cdd) is a price change offered for a model the registry has.
type priceEntry struct {
	Provider string  `json:"provider"`
	ID       string  `json:"id"`
	Name     string  `json:"name"`
	OldIn    float64 `json:"old_input_price"`
	OldOut   float64 `json:"old_output_price"`
	In       float64 `json:"input_price"`
	Out      float64 `json:"output_price"`
	From     bool    `json:"price_from"`
}

// retireEntry is an active model that a newer active model of its line (already in the registry) supersedes.
type retireEntry struct {
	Old     string `json:"old"`
	OldName string `json:"old_name"`
	New     string `json:"new"`
	NewName string `json:"new_name"`
	Gate    bool   `json:"changes_gate_model,omitempty"`
}

type proposal struct {
	Add     []proposalEntry `json:"add"`
	Retire  []retireEntry   `json:"retire"`
	Current []string        `json:"current"` // "Claude Opus 5.5": no newer model of its line
	Price   []priceEntry    `json:"price"`
}

// buildProposal compares what the sources found with the registry. A model is offered when no registry entry (active or legacy) has its id.
// Same line, higher version replaces the highest lower active one, counting the other adds (t-f094); a line neither has is never mapped. The registry's own
// active entries where a newer active one of the same line exists are offered for retirement, so a registry that already holds both
// Sonnet 5 and Sonnet 5.5 can be tidied without a fetch.
func buildProposal(doc map[string]any, finds []found, seed map[string]any) proposal {
	models, _ := doc["models"].(map[string]any)
	type reg struct {
		id, name string
		ver      []int
		line     string
		legacy   bool
		prov     string
		held     bool // t-8cdd: price_only, so it never replaces and is never replaced
		in, out  float64
	}
	var all []reg
	have := map[string]bool{}
	for prov, raw := range models {
		list, _ := raw.([]any)
		for _, e := range list {
			m, _ := e.(map[string]any)
			id := fmt.Sprint(m["id"])
			line, ver, _ := lineAndVersion(id)
			have[id] = true
			in, _ := m["input_price"].(float64)
			out, _ := m["output_price"].(float64)
			all = append(all, reg{id, fmt.Sprint(m["name"]), ver, line, common.IsLegacy(m), prov, common.PriceOnly(m), in, out})
		}
	}
	best := func(pool []reg, prov, line string, below []int) *reg { // the highest active entry of the line, strictly below `below` when given
		var b *reg
		for i := range pool {
			r := &pool[i]
			if r.prov != prov || r.legacy || r.held || r.line != line || (below != nil && !versionLess(r.ver, below)) {
				continue
			}
			if b == nil || versionLess(b.ver, r.ver) {
				b = r
			}
		}
		return b
	}
	gateDefault := func(id string) bool { // t-8f6d: a reviewer or evaluator default of any agent: the close gates' models
		defaults, _ := doc["defaults"].(map[string]any)
		for _, step := range []string{"reviewer", "evaluator"} {
			per, _ := defaults[step].(map[string]any)
			for _, agent := range []string{common.RegistryAgent} { // t-aba6: a Copilot pick is Copilot's id, not a registry entry Refresh retires
				if per != nil && fmt.Sprint(per[agent]) == id {
					return true
				}
			}
		}
		return false
	}
	p := proposal{Add: []proposalEntry{}, Retire: []retireEntry{}, Current: []string{}, Price: []priceEntry{}}
	// t-8cdd: the shipped offers first: a page that lists the same id adds no row of its own
	offered := map[string]bool{}
	shipped, _ := seed["models"].(map[string]any)
	for prov, raw := range shipped {
		for _, e := range anySlice(raw) {
			m, _ := e.(map[string]any)
			id, _ := m["id"].(string)
			if id == "" || have[id] || !common.PriceOnly(m) || common.IsLegacy(m) {
				continue
			}
			in, _ := m["input_price"].(float64)
			out, _ := m["output_price"].(float64)
			rate, _ := common.CacheReadRate(m)
			offered[id] = true
			p.Add = append(p.Add, proposalEntry{found: found{Provider: prov, ID: id, Name: fmt.Sprint(m["name"]), In: in, Out: out, PriceKnow: in > 0 && out > 0}, PriceOnly: true, CacheRate: rate})
		}
	}
	for _, f := range finds { // t-8cdd: price changes, by the ticket's table
		for _, r := range all {
			if r.id != f.ID || r.prov != f.Provider || !f.PriceKnow || f.In <= 0 || f.Out <= 0 {
				continue
			}
			set := r.in > 0 || r.out > 0
			if (f.From && set) || (r.in == f.In && r.out == f.Out) {
				continue
			}
			p.Price = append(p.Price, priceEntry{r.prov, r.id, r.name, r.in, r.out, f.In, f.Out, f.From})
		}
	}
	sort.Slice(p.Price, func(i, j int) bool { return p.Price[i].ID < p.Price[j].ID })
	// t-f094: an add replaces the highest lower model of its line among the registry and the other adds, so X.1 and X.2 found together
	// chain X -> X.1 -> X.2 instead of both replacing X
	withAdds := append([]reg{}, all...)
	for _, f := range finds {
		if line, ver, ok := lineAndVersion(f.ID); ok && !have[f.ID] && !offered[f.ID] {
			withAdds = append(withAdds, reg{id: f.ID, name: f.Name, ver: ver, line: line, prov: f.Provider})
		}
	}
	for _, f := range finds {
		if have[f.ID] || offered[f.ID] {
			continue
		}
		e := proposalEntry{found: f}
		if line, ver, ok := lineAndVersion(f.ID); ok {
			if old := best(withAdds, f.Provider, line, ver); old != nil {
				e.Replaces, e.ReplacesAll, e.Gate = old.id, old.name, gateDefault(old.id)
			}
		}
		p.Add = append(p.Add, e)
	}
	sort.Slice(p.Add, func(i, j int) bool { return p.Add[i].ID < p.Add[j].ID })
	for _, r := range all {
		if r.legacy || r.held || r.line == "" {
			continue
		}
		newest := best(all, r.prov, r.line, nil) // never nil: r itself is an active entry of this line
		if versionLess(r.ver, newest.ver) {
			p.Retire = append(p.Retire, retireEntry{r.id, r.name, newest.id, newest.name, gateDefault(r.id)})
		} else if !versionLess(r.ver, best(withAdds, r.prov, r.line, nil).ver) { // t-f094: a newer add of its line replaces it instead
			p.Current = append(p.Current, r.name)
		}
	}
	sort.Slice(p.Retire, func(i, j int) bool { return p.Retire[i].Old < p.Retire[j].Old })
	sort.Strings(p.Current)
	return p
}

// addFieldTypes (t-4ab3) refuses an add whose price, rate or flag is present with another type, null included: each would read as 0 or unset.
func addFieldTypes(id string, a map[string]any) error {
	for _, k := range []string{"input_price", "output_price", "cache_read_rate"} {
		if v, has := a[k]; has {
			if _, ok := v.(float64); !ok {
				return fmt.Errorf("%s: %s must be a number", id, k)
			}
		}
	}
	if v, has := a["price_only"]; has {
		if _, ok := v.(bool); !ok {
			return fmt.Errorf("%s: price_only must be true or false", id)
		}
	}
	return nil
}

// shippedPriceOnly is the seed's price_only entry with this id, or nil.
func shippedPriceOnly(seed map[string]any, provider, id string) map[string]any {
	if p, m := common.RegistryModel(seed, id); m != nil && p == provider && common.PriceOnly(m) {
		return m
	}
	return nil
}

// payloadObjects (t-4ab3) reads one list of an Apply request. Absent or null is none; anything else that is not a list of objects is
// refused, so a malformed change is never dropped behind an "ok".
func payloadObjects(payload map[string]any, field string) ([]map[string]any, error) {
	if payload[field] == nil {
		return nil, nil
	}
	list, ok := payload[field].([]any)
	if !ok {
		return nil, fmt.Errorf("%s must be a list", field)
	}
	var out []map[string]any
	for _, e := range list {
		m, ok := e.(map[string]any)
		if !ok {
			return nil, fmt.Errorf("%s: every item must be an object", field)
		}
		out = append(out, m)
	}
	return out, nil
}

// applyProposal adds the chosen models first (so a model exists before anything moves to it), then retires each old one in favour of its
// replacement. seed fills a shipped model's flag and rate. adds are checked like any registry entry; a retire pair goes through retireModel,
// the one place aliases and defaults move.
// t-f094: the pairs are one batch: a pair whose target another pair retires (X -> X.1, X.1 -> X.2) goes straight to the end of the chain
// (X -> X.2), in any order. A cycle or one old with two targets is refused; the caller saves nothing on an error (registryMove).
func applyProposal(doc, seed map[string]any, adds []map[string]any, retire [][2]string) error {
	models, _ := doc["models"].(map[string]any)
	for _, a := range adds {
		id := fmt.Sprint(a["id"])
		prov := fmt.Sprint(a["provider"])
		if err := addFieldTypes(id, a); err != nil {
			return err
		}
		if !modelIDRe.MatchString(id) || (prov != "anthropic" && prov != "openai") {
			return fmt.Errorf("%q is not a model id of a known provider", id)
		}
		if p, m := common.RegistryModel(doc, id); m != nil {
			return fmt.Errorf("%s is already in the registry (%s)", id, p)
		}
		in, _ := a["input_price"].(float64)
		out, _ := a["output_price"].(float64)
		if in < 0 || out < 0 {
			return fmt.Errorf("a price cannot be negative")
		}
		entry := map[string]any{"id": id, "name": fmt.Sprint(a["name"]), "desc": "", "reasoning": []any{}, "input_price": in, "output_price": out}
		if prov == "anthropic" {
			entry["alias"] = ""
		}
		shipped := shippedPriceOnly(seed, prov, id) // t-4ab3: a page loaded before price_only existed sends neither the flag nor the rate
		if held, sent := a["price_only"].(bool); held || (!sent && shipped != nil) {
			entry["price_only"] = true
		}
		if rate, ok := common.CacheReadRate(shipped); ok {
			entry["cache_read_rate"] = rate
		}
		if _, has := a["cache_read_rate"]; has {
			rate, ok := common.CacheReadRate(a)
			if !ok {
				return fmt.Errorf("%s: the cache read rate must be above 0 and at most 1", id)
			}
			entry["cache_read_rate"] = rate
		}
		list, _ := models[prov].([]any)
		models[prov] = append(list, entry)
	}
	next := map[string]string{}
	var olds []string
	for _, r := range retire {
		if cur, dup := next[r[0]]; dup {
			if cur != r[1] {
				return fmt.Errorf("%s cannot be retired onto both %s and %s", r[0], cur, r[1])
			}
			continue
		}
		next[r[0]] = r[1]
		olds = append(olds, r[0])
	}
	for _, old := range olds {
		to, seen := next[old], map[string]bool{old: true}
		for {
			if seen[to] {
				return fmt.Errorf("the retire steps for %s go round in a circle", old)
			}
			after, chained := next[to]
			if !chained {
				break
			}
			seen[to], to = true, after
		}
		if err := retireModel(doc, old, to); err != nil {
			return err
		}
	}
	return nil
}

// priceChange is one applied price change, for the audit event.
type priceChange struct{ id, old, new string }

// applyPrices (t-8cdd) sets the ticked models' prices. An unknown id, or a price that is not a number above 0, refuses the whole
// batch (the caller saves nothing), so a missing price never overwrites a set one.
func applyPrices(doc map[string]any, prices []map[string]any) ([]priceChange, error) {
	var done []priceChange
	for _, p := range prices {
		id := fmt.Sprint(p["id"])
		_, m := common.RegistryModel(doc, id)
		if m == nil {
			return nil, fmt.Errorf("%q is not in the registry", id)
		}
		in, okIn := p["input_price"].(float64)
		out, okOut := p["output_price"].(float64)
		if !okIn || !okOut || !(in > 0) || !(out > 0) || math.IsInf(in, 0) || math.IsInf(out, 0) {
			return nil, fmt.Errorf("%s: both prices must be numbers above 0", id)
		}
		oldIn, _ := m["input_price"].(float64)
		oldOut, _ := m["output_price"].(float64)
		m["input_price"], m["output_price"] = in, out
		done = append(done, priceChange{id, fmt.Sprintf("%g/%g", oldIn, oldOut), fmt.Sprintf("%g/%g", in, out)})
	}
	return done, nil
}

// mergeFinds keeps one find per id. The same model from two pages: the copy that has a price wins whichever came first; two
// copies alike on that point keep the first. t-8cdd: two priced copies that differ leave the model with no price.
func mergeFinds(finds []found) []found {
	byID := map[string]found{}
	for _, f := range finds {
		cur, ok := byID[f.ID]
		switch {
		case !ok || (!cur.PriceKnow && f.PriceKnow && !cur.disputed):
			byID[f.ID] = f
		case cur.PriceKnow && f.PriceKnow && (cur.In != f.In || cur.Out != f.Out):
			cur.In, cur.Out, cur.PriceKnow, cur.From, cur.disputed = 0, 0, false, false, true
			byID[f.ID] = cur
		case cur.PriceKnow && f.PriceKnow && f.From:
			cur.From = true
			byID[f.ID] = cur
		}
	}
	merged := make([]found, 0, len(byID))
	for _, f := range byID {
		merged = append(merged, f)
	}
	return merged
}

// sourceStatus is what Refresh reports per saved source.
type sourceStatus struct {
	Index  int    `json:"index"`
	Status string `json:"status"` // "checked just now", "no models found", "no prices found" or a one-line refusal
	OK     bool   `json:"ok"`
	Found  int    `json:"found"`
}

// refreshSources fetches the saved sources (all, or one by index; -1 = all) and builds the proposal. Sources come from the registry, never
// from the request, so a request cannot aim the fetcher.
func refreshSources(doc map[string]any, only int, fetchO fetchOpts) (map[string]any, []sourceStatus) {
	srcs, _ := doc["sources"].([]any)
	var finds []found
	var st []sourceStatus
	for i, raw := range srcs {
		if only >= 0 && i != only {
			continue
		}
		s, _ := raw.(map[string]any)
		prov, u := fmt.Sprint(s["provider"]), fmt.Sprint(s["url"])
		if s["kind"] != "docs" { // t-a324: the read drops a retired source; one that reaches here another way is still never fetched
			st = append(st, sourceStatus{i, "refused: " + retiredSourceKind, false, 0})
			continue
		}
		body, err := guardedGet(context.Background(), u, fetchO)
		if err != nil {
			st = append(st, sourceStatus{i, "refused: " + err.Error(), false, 0})
			continue
		}
		got := parseDocsPage(prov, string(body))
		lookupModelPages(prov, u, got, fetchO)
		finds = append(finds, got...)
		status := "checked just now"
		switch {
		case len(got) == 0:
			status = statusNoModels
		case !slices.ContainsFunc(got, func(f found) bool { return f.PriceKnow }):
			status = statusNoPrices
		}
		st = append(st, sourceStatus{i, status, true, len(got)})
	}
	merged := mergeFinds(finds)
	seed, err := seedModelTiers()
	res := map[string]any{"proposal": buildProposal(doc, merged, seed)}
	if err != nil {
		res["seed_error"] = "Canon's shipped model list could not be read, so a model it ships may be missing here or offered as an ordinary one: " + err.Error()
	}
	return res, st
}

// The statuses of a source that was read and gave nothing to use; cockpit-admin.js shows any "no ..." status as it is.
const (
	statusNoModels = "no models found"
	statusNoPrices = "no prices found"
)

// maxModelPages is how many per-model pages one source's refresh may open.
const maxModelPages = 8

// lookupModelPages (t-8cdd): Anthropic's models overview lists ids without prices; each model has its own page beside it
// (/models/opus-5-6/overview) with them. Only that id's price is taken; a page that fails leaves the id unpriced.
func lookupModelPages(provider, source string, got []found, fetchO fetchOpts) {
	u, err := url.Parse(source)
	if provider != "anthropic" || err != nil || !strings.HasSuffix(u.Path, "/models/overview") {
		return
	}
	base, tried := strings.TrimSuffix(u.Path, "overview"), 0
	for i := range got {
		if got[i].PriceKnow || tried == maxModelPages {
			continue
		}
		tried++
		u.Path, u.RawPath, u.RawQuery, u.Fragment = base+strings.TrimPrefix(got[i].ID, "claude-")+"/overview", "", "", ""
		body, err := guardedGet(context.Background(), u.String(), fetchO)
		if err != nil {
			continue
		}
		for _, f := range parseDocsPage(provider, string(body)) {
			if f.ID == got[i].ID && f.PriceKnow {
				got[i] = f
				break
			}
		}
	}
}

// seedModelTiers is the shipped registry file, read for the models Refresh may offer from it and Apply may add.
func seedModelTiers() (map[string]any, error) { return readRegistry(modelTiersPath) }

// readRegistry reads one registry file; a file without a models object is an error too.
func readRegistry(path string) (map[string]any, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var doc map[string]any
	if err := json.Unmarshal(b, &doc); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	if _, ok := doc["models"].(map[string]any); !ok {
		return nil, fmt.Errorf("%s: no models", path)
	}
	return doc, nil
}

// recordChecks writes when each source that Refresh visited was checked and how it went into the saved source itself (checked_at, last_ok,
// last_status), so the Sources panel can still say "checked 3 h ago" after a reload. This is bookkeeping about the check, not a registry change:
// models, aliases and defaults are untouched.
func sourceURL(raw any) string { m, _ := raw.(map[string]any); return fmt.Sprint(m["url"]) }

// recordOnFresh: the fetches took seconds, so the check times go on the registry as it is now, not on the copy loaded before them, which
// would write back an edit made meanwhile. Only a source that is still the one that was fetched (same address at the same place) is recorded.
func recordOnFresh(fetched []any, st []sourceStatus, now time.Time) map[string]any {
	fresh := loadModelTiers()
	cur, kept := anySlice(fresh["sources"]), []sourceStatus{}
	for _, s := range st {
		if s.Index < len(fetched) && s.Index < len(cur) && sourceURL(fetched[s.Index]) == sourceURL(cur[s.Index]) {
			kept = append(kept, s)
		}
	}
	recordChecks(fresh, kept, now)
	return fresh
}

func recordChecks(doc map[string]any, st []sourceStatus, now time.Time) {
	srcs, _ := doc["sources"].([]any)
	for _, s := range st {
		if s.Index < 0 || s.Index >= len(srcs) {
			continue
		}
		m, _ := srcs[s.Index].(map[string]any)
		m["checked_at"], m["last_ok"], m["last_status"] = now.UTC().Format(time.RFC3339), s.OK, s.Status
	}
}
