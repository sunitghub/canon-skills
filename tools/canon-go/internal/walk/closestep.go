package walk

// `canon-go close-step` (t-ca5c) is the decision half of `sprint close`: the resolved pipeline on stdin, the ticket folder
// for the Wrapup Gates rows and the pipeline's `produces`, and the facts tools/close-lib.sh read, give the one thing to do
// next. It writes nothing. Every fact is required and closed to its values: a fact tools/close-lib.sh could not read is an
// error here, never a default that skips a check.

import (
	"fmt"
	"io"
	"slices"
	"strconv"
	"strings"

	"canon/internal/artifact"
)

// The facts, each with the values it may take; "" means a count or a list, parsed below.
var factValues = map[string]string{
	"answer":    "yes no",                         // the person's newest answer to the close question
	"open":      "none reviewer evaluator",        // a gate was dispatched and is not yet recorded
	"returned":  "0 1",                            // that gate's report holds a verdict, newer than its snapshot
	"dirty":     "0 1",                            // uncommitted tracked files
	"baseline":  "0 1",                            // a git base to diff against; without one the pre-gate check cannot run
	"verdict":   "none pass fail partial not-run", // the recorded evaluator report
	"graded":    "current moved",                  // HEAD against that report's graded-head, late docs excepted
	"fails":     "",                               // ticket.md eval_fail_count
	"answered":  "0 1",                            // the person answered after two fails
	"override":  "0 1",                            // eval_override: true
	"md-only":   "0 1",                            // every changed file is *.md
	"user-docs": "0 1",                            // a user-facing doc changed
	"code":      "0 1",                            // a shell, JS, Python or Go logic file changed
	"skill-run": "0 1",                            // skill-eval-scope.sh prints a run line
	"sweep":     "0 1",                            // mutant-sweep can run here (python3)
	"removed":   "",                               // nodes the project's pipeline removed, comma-joined, or none
	"second":    "0 1",                            // a second evaluator is due and not recorded
	"testcmd":   "0 1",                            // canon knows the full-suite command
	"tick":      "0 1",                            // an unticked box has a passing row
	"summary":   "missing present",
	"learned":   "0 1",
	"why":       "0 1", // summary.md still holds the line for the why
	"boxes":     "0 1", // acceptance.md still holds an unticked box
}

type facts map[string]string

func (f facts) on(k string) bool { return f[k] == "1" }

// parseFacts reads `--fact k=v` pairs: each known fact exactly once.
func parseFacts(pairs []string) (facts, int, error) {
	f := facts{}
	for _, p := range pairs {
		k, v, ok := strings.Cut(p, "=")
		allowed, known := factValues[k]
		if !ok || !known {
			return nil, 0, fmt.Errorf("unknown fact %q", p)
		}
		if _, dup := f[k]; dup {
			return nil, 0, fmt.Errorf("fact %s given twice", k)
		}
		if allowed != "" && !slices.Contains(strings.Fields(allowed), v) {
			return nil, 0, fmt.Errorf("fact %s: %q is not one of: %s", k, v, allowed)
		}
		f[k] = v
	}
	for k := range factValues {
		if _, ok := f[k]; !ok {
			return nil, 0, fmt.Errorf("fact %s is missing", k)
		}
	}
	fails, err := strconv.Atoi(f["fails"])
	if err != nil || fails < 0 {
		return nil, 0, fmt.Errorf("fact fails: %q is not a count", f["fails"])
	}
	if f["removed"] != "none" {
		for _, id := range strings.Split(f["removed"], ",") {
			if !idRe.MatchString(id) {
				return nil, 0, fmt.Errorf("fact removed: %q is not a node id", id)
			}
		}
	}
	return f, fails, nil
}

const reviewerID = "reviewer"

// Step is the one next action: `run <step> [<role>]`, `skip <node> <why>` or `stop <what> [<list>]`.
func Step(dir string, nodes []Node, ev []string, pairs []string) (string, error) {
	f, fails, err := parseFacts(pairs)
	if err != nil {
		return "", err
	}
	c, err := chain(dir, nodes, "", ev)
	if err != nil {
		return "", err
	}
	node := map[string]int{}
	for i, n := range c {
		node[n.ID] = i
	}
	has := func(id string) (bool, error) {
		return artifact.Holds(dir, "acceptance.wrapup-row", artifact.In{Node: id})
	}
	holds := func(id string) bool { i, ok := node[id]; return ok && c[i].holds }
	pregate := slices.Contains(ev, "pre-gate") || !f.on("baseline")

	switch {
	case f["answer"] != "yes":
		return "stop close-question", nil
	case f["open"] != "none" && f.on("returned"):
		return "run gate-done " + f["open"], nil
	case f["open"] != "none":
		return "stop waiting " + f["open"], nil
	case f.on("dirty"):
		return "stop commit", nil
	}

	// a node the project removed still needs its row, which the close reads
	if f["removed"] != "none" {
		for _, id := range strings.Split(f["removed"], ",") {
			ok, err := has(id)
			if err != nil {
				return "", err
			}
			if !ok {
				return "skip " + id + " removed", nil
			}
		}
	}

	// the checks: ON nodes whose output is a Wrapup Gates row, without one
	var due []string
	ri, reviewerOn := node[reviewerID]
	reviewed := holds(reviewerID)
	for i, n := range c {
		if n.Produces != "acceptance.wrapup-row" || n.holds {
			continue
		}
		var why string
		switch {
		case n.ID == "code-simplifier" && f.on("md-only"):
			why = "md-only"
		case n.ID == "doc-audit" && !f.on("user-docs"):
			why = "no-user-docs"
		case n.ID == "skill-eval" && !f.on("skill-run"):
			why = "no-skill"
		case n.ID == "mutation-test" && !f.on("code"):
			why = "no-logic"
		case n.ID == "mutation-test" && !f.on("sweep"):
			why = "no-python3"
		}
		if why != "" {
			return "skip " + n.ID + " " + why, nil
		}
		// security-review and the sweep see the reviewer's fixes, so they are due only after it
		if !reviewerOn || reviewed || i < ri || n.With == reviewerID {
			due = append(due, n.ID)
		}
	}
	if len(due) > 0 {
		if !pregate {
			return "run pre-gate", nil
		}
		return "stop checks " + strings.Join(due, ","), nil
	}
	if reviewerOn && !reviewed {
		if !pregate {
			return "run pre-gate", nil
		}
		return "stop gate " + reviewerID, nil
	}

	verdict := f["verdict"]
	need := verdict == "none" || (!f.on("override") && (verdict != "pass" || f["graded"] != "current"))
	if need {
		switch {
		case verdict != "none" && verdict != "pass" && f["graded"] == "current":
			return "stop findings", nil
		case fails >= 3:
			return "stop budget", nil
		case fails == 2 && !f.on("answered"):
			return "stop answer", nil
		case !pregate:
			return "run pre-gate", nil
		}
		if _, ok := node["fast-evidence"]; ok && !holds("fast-evidence") {
			return "run fast-evidence", nil
		}
		return "stop gate evaluator", nil
	}
	if f.on("second") {
		return "stop second-eval", nil
	}
	if _, ok := node["test-stamp"]; ok && !slices.Contains(ev, "test-sh") {
		if !f.on("testcmd") {
			return "stop testcmd", nil
		}
		return "run test-stamp", nil
	}
	switch {
	case f.on("tick"):
		return "run tick", nil
	case f["summary"] == "missing":
		return "run summary", nil
	case !f.on("learned"):
		return "run learn", nil
	case f.on("why") || f.on("boxes"):
		return "stop summary", nil
	}
	return "run complete", nil
}

// RunStep is `canon-go close-step <ticket dir> [--evidence <name,…>] --fact <k=v>…`, the pipeline on stdin. Exit 0: the
// step is on stdout; 2: unreadable input or usage.
func RunStep(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	usage := func() int {
		fmt.Fprintln(stderr, "usage: canon-go close-step <ticket dir> [--evidence <name,...>] --fact <key=value>...   (pipeline.sh resolve --full on stdin)")
		return 2
	}
	if len(args) == 0 || strings.HasPrefix(args[0], "-") || len(args)%2 != 1 {
		return usage()
	}
	var ev, pairs []string
	for i := 1; i < len(args); i += 2 {
		switch flag, v := args[i], args[i+1]; {
		case flag == "--fact":
			pairs = append(pairs, v)
		case flag == "--evidence" && ev == nil && len(v) <= maxLine && evRe.MatchString(v):
			ev = strings.Split(v, ",")
		default:
			return usage()
		}
	}
	fail := func(err error) int {
		fmt.Fprintln(stderr, "close-step:", err)
		return 2
	}
	nodes, err := Parse(stdin)
	if err != nil {
		return fail(err)
	}
	out, err := Step(args[0], nodes, ev, pairs)
	if err != nil {
		return fail(err)
	}
	fmt.Fprintln(stdout, out)
	return 0
}
