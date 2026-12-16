package common

import (
	"regexp"
	"strings"
)

// t-d48e: the Sign-off model fields' one reader for the daemon and `canon-go stage-switch`, moved out of the daemon unchanged.

// This ports tools/gate-model.sh's signoff_model_parse/signoff_model_resolve to Go —
// the same job that script does for headless CI: turn a plan.md's `Gate model:`
// into a `--model` argv for `claude`. It is deliberately aligned to that awk
// program rather than to the board's own display-only reader
// (parseGateModel in tools/sprint-check-app/static/board-docs.js), which diverges more widely than label case: it
// also requires a literal `|` before the label, matches only an unindented
// capital-T `Tier:` and applies no charset guard
// — so the board's chip can display a value the daemon never passes. Two ports of one
// rule across runtimes that share no code is the cross-runtime exception in
// standards/efficiency.md; tests/gate-model-parity.sh pins both to one fixture
// set, so changing one without the other fails the suite.
var (
	// [ \t\r], not \s: awk is line-based so its [[:space:]] can never span lines,
	// but Go matches the whole document at once, where \s would let ^##\s+ run
	// across a newline. \r is kept so a CRLF plan.md parses the same either side.
	signoffHeadingRe = regexp.MustCompile(`(?m)^##[ \t]+Sign-off[ \t\r]*$`)
	nextHeadingRe    = regexp.MustCompile(`(?m)^##[ \t]`)
	tierLineRe       = regexp.MustCompile(`(?m)^[ \t]*[Tt]ier[ \t]*:.*$`)
	// t-3425: one label rule for every Sign-off model field (gate, plan, build; t-3e06: close); the first letter may be either case.
	signoffModelLabelRe = map[string]*regexp.Regexp{
		"gate":  regexp.MustCompile(`[Gg]ate[ \t]+model[ \t]*:[ \t]*`),
		"plan":  regexp.MustCompile(`[Pp]lan[ \t]+model[ \t]*:[ \t]*`),
		"build": regexp.MustCompile(`[Bb]uild[ \t]+model[ \t]*:[ \t]*`),
		"close": regexp.MustCompile(`[Cc]lose[ \t]+model[ \t]*:[ \t]*`), // t-3e06
	}
	// The argv guard is common.ModelValueRe (t-3425: one owner with common.AdminStageModel; mirrors signoff_model_resolve's charset guard):
	// plan.md is writable by the very agent the value configures, so a leading `-` must never make `--model <value>` a second option.
)

// parseSignoffModel returns the raw lowercased value of one Sign-off model field (gate, plan, build; t-3425) from the Sign-off section's
// Tier line, or "" — signoff_model_parse's contract.
func ParseSignoffModel(content, label string) string {
	h := signoffHeadingRe.FindStringIndex(content)
	if h == nil {
		return ""
	}
	section := content[h[1]:]
	if n := nextHeadingRe.FindStringIndex(section); n != nil {
		section = section[:n[0]]
	}
	line := tierLineRe.FindString(section)
	if line == "" {
		return ""
	}
	m := signoffModelLabelRe[label].FindStringIndex(line)
	if m == nil {
		return ""
	}
	v := line[m[1]:]
	// Stop at the next `|` — the value is one field of a pipe-delimited line —
	// then strip all whitespace, as the awk does.
	if i := strings.Index(v, "|"); i >= 0 {
		v = v[:i]
	}
	// ASCII-only, matching awk's C-locale [[:space:]] and tolower: strings.Fields
	// and strings.ToLower are Unicode-aware, so a NBSP inside the value would be
	// stripped here but rejected by the bash port — the two must not disagree.
	return strings.Map(func(r rune) rune {
		switch {
		case r == ' ' || r == '\t' || r == '\r' || r == '\n' || r == '\v' || r == '\f':
			return -1
		case r >= 'A' && r <= 'Z':
			return r + ('a' - 'A')
		}
		return r
	}, v)
}

// SignoffModel resolves one Sign-off model field of a plan.md's text — signoff_model_resolve's contract: "" when no override applies
// (absent, `session`, `default`, an `openai:<id>` pick, which is for the gates only). A present-but-invalid value is "" too, with
// bad naming it and hint saying what a valid one looks like, so a caller can warn rather than abort.
func SignoffModel(content, label string) (v, bad, hint string) {
	v = ParseSignoffModel(content, label)
	// Absent, `session`, and `default` all mean "no override" — `default` is the
	// board dropdown's own label, so a hand-written one would otherwise be
	// forwarded as an invalid model id.
	if v == "" || v == "session" || v == "default" {
		return "", "", ""
	}
	// t-ef27: `openai:<id>` picks an OpenAI model for the close gates under Copilot
	// CLI. The session itself runs on the harness default, so it is no --model here;
	// mirrors gate_model_resolve.
	if id := strings.TrimPrefix(v, "openai:"); id != v {
		if !ModelValueRe.MatchString(id) {
			return "", v, "openai:<id> — the id must start with a letter or digit; letters, digits, '.', '_', '-' only"
		}
		return "", "", ""
	}
	if !ModelValueRe.MatchString(v) {
		return "", v, "alias or model id — letters, digits, '.', '_', '-' only"
	}
	return v, "", ""
}
