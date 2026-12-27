package common

import "strings"

// t-d48e: one owner for "does this stage change the session's model". `sprint approve` and the close's start tell the agent to end
// its turn so the Cockpit can switch the model; when the model would not change, the stop is a wasted turn (about a minute, measured on
// MealSplit t-ft9p). The CLI (`canon-go stage-switch`) and the daemon's switchStage both ask SameAsPrevious, so they cannot disagree:
// the CLI saying "end your turn" while the daemon types nothing would stall the session.

// copilotModelIDs maps the Claude Code aliases a ticket's Sign-off model line can carry onto Copilot's own model ids (t-d8b0): Copilot's
// --model rejects the aliases, and its haiku id differs from the Anthropic API id. Only ids verified in Copilot's model list (t-bdce)
// are mapped; the same pairs back complete.md's Copilot gate-dispatch note. An alias with no verified id maps to "" — no --model, so the
// session starts on Copilot's default instead of failing.
var copilotModelIDs = map[string]string{
	"sonnet": "claude-sonnet-5.5",
	"haiku":  "claude-haiku-5.5",
	"opus":   "",
	"fable":  "",
}

// CopilotModelID returns the --model value for a copilot spawn: the mapped id for a Claude alias (case-insensitive), "" for an alias
// Copilot has no verified id for, and any other value (a full id such as gpt-5.4) unchanged.
func CopilotModelID(model string) string {
	if id, ok := copilotModelIDs[strings.ToLower(model)]; ok {
		return id
	}
	return model
}

// StageModel is the model a stage's session runs on, as --model takes it: the ticket's own Sign-off line for the stage (pick: plan, build
// or close; plan is the text of plan.md), else Admin's pick for the agent (Copilot's through the account's list, ids). "" when none.
// The daemon's sessionModel and `canon-go stage-model` resolve the same way.
func StageModel(doc map[string]any, plan, pick, agent string, ids []string) string {
	if v, _, _ := SignoffModel(plan, pick); v != "" {
		if agent == "copilot" {
			return CopilotModelID(v)
		}
		return v
	}
	if agent == "copilot" {
		id, _ := CopilotStageModel(doc, pick, ids)
		return id
	}
	return AdminStageModel(doc, pick, agent)
}

// previousStage is the stage whose model a session is on when it reaches stage. A ticket launched on the Cheap path (quick) ran its
// plan on the Build model, so the stage before Build is Build itself; the quick mark cleared with the plan unapproved sends the session
// back to Plan from that Build-model launch.
func previousStage(stage string, cheap bool) string {
	switch stage {
	case "build":
		if cheap {
			return "build"
		}
		return "plan"
	case "close":
		return "build"
	case "plan":
		return "build"
	}
	return ""
}

// foldModel makes one model's spellings compare equal: an alias and a registry id of the same entry (sonnet, claude-sonnet-5-5), either case.
func foldModel(doc map[string]any, agent, m string) string {
	m = strings.ToLower(strings.TrimSpace(m))
	if agent != RegistryAgent || m == "" {
		return m
	}
	if _, e := RegistryModel(doc, m); e != nil && AliasOf(e) != "" {
		return strings.ToLower(AliasOf(e))
	}
	return m
}

// SameAsPrevious is true only when both the stage and the stage before it resolve to a model and name one model: the session is on that
// model already, so reaching the stage needs no switch and no stop. Any doubt (an empty pick, an unknown stage) is false, which keeps
// today's behaviour: the agent ends its turn and the daemon switches.
func SameAsPrevious(doc map[string]any, plan, stage, agent string, cheap bool, ids []string) bool {
	prev := previousStage(stage, cheap)
	if prev == "" {
		return false
	}
	cur := StageModel(doc, plan, stage, agent, ids)
	was := StageModel(doc, plan, prev, agent, ids)
	if cur == "" || was == "" {
		return false
	}
	return foldModel(doc, agent, cur) == foldModel(doc, agent, was)
}

// familyOrAlias is a model's family: the word itself for a bare alias (opus), else the family of a claude-<family>-<version> id; "" for any other.
func familyOrAlias(id string) string {
	id = strings.ToLower(id)
	switch id {
	case "opus", "sonnet", "haiku", "fable":
		return id
	}
	return modelFamily(id)
}

// SameModel (t-b098) is whether a session on live runs the model a stage's pick names. A bare alias pick (opus) matches any version of
// its family; two ids match by alias or id, and by family when the registry lacks either. Anything with no known family matches: a
// warning needs to be sure.
func SameModel(doc map[string]any, want, live string) bool {
	w, l := foldModel(doc, RegistryAgent, want), foldModel(doc, RegistryAgent, live)
	wf, lf := familyOrAlias(want), familyOrAlias(live)
	if w == l || wf == "" || lf == "" {
		return true
	}
	if strings.EqualFold(want, wf) {
		return wf == lf
	}
	if _, we := RegistryModel(doc, want); we != nil {
		if _, le := RegistryModel(doc, live); le != nil {
			return false
		}
	}
	return wf == lf
}
