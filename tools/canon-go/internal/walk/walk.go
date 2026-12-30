// Package walk is the pipeline walker (t-2bfe, slice 1 of t-6a4d): it reads the resolved pipeline (`pipeline.sh resolve
// --full`, the one reader of pipeline.yaml) and a ticket folder, and says which node is next and which earlier node was
// passed over. A node's preconditions are every earlier ON node's `produces` (derived from the order, never stored), and
// a `produces` names an internal/artifact rule. Anything it cannot read is an error, never "holds".
package walk

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"path/filepath"
	"regexp"
	"strings"

	"canon/internal/artifact"
)

// Node is one row of `pipeline.sh resolve --full`: the 11 original columns, then produces, note, with and about ("-" = none; about is the Admin check list's line, t-1d4a: the walk never reads it). With
// names the later node this one is dispatched beside (t-a4e8: skill-eval and break-it go out in the reviewer's batch), so it is
// not one of that node's preconditions; it still is one of every node after.
type Node struct {
	Order, ID, Kind, On, Locked, Group, When, Prompt, Reason, SkipOn, Only, Produces, Note, With, About string
}

const (
	columns  = 15
	maxNodes = 200 // pipeline.sh's own cap
	maxLine  = 4096
)

var (
	orderRe = regexp.MustCompile(`^[0-9]+$`)
	idRe    = regexp.MustCompile(`^[a-z][a-z0-9-]{0,39}$`)
	evRe    = regexp.MustCompile(`^[a-z0-9][a-z0-9._-]*(,[a-z0-9][a-z0-9._-]*)*$`)
)

// Parse reads the resolved pipeline in run order. Empty input, a short or long row, or a value outside its shape is an
// error: a failed resolve must never read as a pipeline with nothing to check.
func Parse(r io.Reader) ([]Node, error) {
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, maxLine), maxLine)
	var out []Node
	n := 0
	for sc.Scan() {
		n++
		if len(out) >= maxNodes {
			return nil, fmt.Errorf("pipeline line %d: more than %d nodes", n, maxNodes)
		}
		f := strings.Split(sc.Text(), "\t")
		if len(f) != columns {
			return nil, fmt.Errorf("pipeline line %d: %d columns, want %d (pipeline.sh resolve --full)", n, len(f), columns)
		}
		nd := Node{f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11], f[12], f[13], f[14]}
		switch {
		case !orderRe.MatchString(nd.Order):
			return nil, fmt.Errorf("pipeline line %d: order %q is not a number", n, nd.Order)
		case !idRe.MatchString(nd.ID):
			return nil, fmt.Errorf("pipeline line %d: bad node id %q", n, nd.ID)
		case nd.On != "on" && nd.On != "off" && nd.On != "all": // all: a tier-gated node a project runs on every tier (t-1a01)
			return nil, fmt.Errorf("pipeline line %d: node %s: on/off/all is %q", n, nd.ID, nd.On)
		case nd.Produces != "-" && !artifact.Produces(nd.Produces):
			return nil, fmt.Errorf("pipeline line %d: node %s produces %q, not a rule a node may produce", n, nd.ID, nd.Produces)
		case nd.With != "-" && !idRe.MatchString(nd.With):
			return nil, fmt.Errorf("pipeline line %d: node %s: with %q is not a node id", n, nd.ID, nd.With)
		}
		out = append(out, nd)
	}
	if err := sc.Err(); err != nil {
		return nil, fmt.Errorf("pipeline line %d: %w", n+1, err)
	}
	if len(out) == 0 {
		return nil, errors.New("no pipeline on stdin (pipeline.sh resolve --full printed nothing)")
	}
	return out, nil
}

// Ticket is what a ticket's options change in the chain: Manual (`manual: true`) and the light check
// (`light: true`, written by sprint confirm-close for a two-way change, t-7a51). Tier is the plan's `Tier:` in ## Sign-off
// ("" when missing or not one of the four): a tier-gated node (skip_on: normal, t-1a01) is skipped on trivial, bugfix and
// normal, and runs on high-risk or when the Tier is unknown.
type Ticket struct {
	Manual, Light bool
	Tier          string
}

var tierLine = regexp.MustCompile(`^\s*tier\s*:\s*(trivial|bugfix|normal|high-risk)(\s|$)`)

// PlanTier reads dir/plan.md's one `Tier:` line in its first ## Sign-off section. A missing plan, no line, or two lines give
// "": the gate runs, never skips, on a guess.
func PlanTier(dir string) string {
	ls, err := artifact.ReadLines(filepath.Join(dir, "plan.md"))
	if err != nil {
		return ""
	}
	in, tier := false, ""
	for _, l := range ls {
		if strings.HasPrefix(l, "## ") {
			if in {
				break
			}
			in = strings.TrimSpace(l) == "## Sign-off"
			continue
		}
		if !in {
			continue
		}
		if m := tierLine.FindStringSubmatch(strings.ToLower(strings.ReplaceAll(l, "*", ""))); m != nil {
			if tier != "" {
				return ""
			}
			tier = m[1]
		}
	}
	return tier
}

// ReadTicket reads dir/ticket.md's options. A missing frontmatter, or a `manual`/`light` line the schema refuses (a
// duplicate, not true or false), is an error: a guess could switch a check off. Other fields are not this walk's business.
func ReadTicket(dir string) (Ticket, error) {
	p := filepath.Join(dir, "ticket.md")
	ls, err := artifact.ReadLines(p)
	if err != nil {
		return Ticket{}, err
	}
	fs, _ := artifact.Frontmatter(ls)
	option := map[int]bool{}
	for _, f := range fs {
		option[f.Line] = f.Key == "manual" || f.Key == "light"
	}
	for _, f := range artifact.Check("ticket.md", []byte(strings.Join(ls, "\n")), "") {
		if f.Rule == "ticket.frontmatter" || (option[f.Line] && (f.Rule == "ticket.key-duplicate" || f.Rule == "ticket.flag")) {
			f.Path = p
			return Ticket{}, errors.New(f.String())
		}
	}
	var t Ticket
	for _, f := range fs {
		v := strings.TrimSpace(f.Raw) == "true"
		switch f.Key {
		case "manual":
			t.Manual = v
		case "light":
			t.Light = v
		}
	}
	return t, nil
}

// Active says whether a node is ON for this ticket: on in the project's pipeline, not skipped by the ticket's options,
// and, for a node with `only:`, the ticket has that option. A value it does not know is an error.
func Active(n Node, t Ticket) (bool, error) {
	why, err := offCause(n, t)
	return err == nil && why == "", err
}

// offCause says why a node is OFF for this ticket, "" when it is ON (t-3476: `sprint gate-prompt` shows it).
func offCause(n Node, t Ticket) (string, error) {
	gated := tierGated(n)
	if n.On == "off" && !(gated && t.Tier == "high-risk") { // the high-risk floor: a tier-gated node stays on for high-risk even when a project turned it off
		return "canon-config/pipeline.yaml has it off", nil
	}
	if n.SkipOn != "-" {
		for _, o := range strings.Split(n.SkipOn, ",") {
			switch o {
			case "manual":
				if t.Manual {
					return "the ticket is manual: true", nil
				}
			case "light":
				if t.Light {
					return "the ticket is light: true", nil
				}
			case "normal":
				if t.Tier == "trivial" || t.Tier == "bugfix" || t.Tier == "normal" {
					return "the plan's Tier is " + t.Tier, nil
				}
			default:
				return "", fmt.Errorf("node %s: skip_on %q", n.ID, n.SkipOn)
			}
		}
	}
	switch n.Only {
	case "-":
		return "", nil
	case "manual":
		if t.Manual {
			return "", nil
		}
		return "it runs only on a manual: true ticket", nil
	}
	return "", fmt.Errorf("node %s: only %q", n.ID, n.Only)
}

// OffError is Before's answer for a node the pipeline has but this ticket does not run (walk's exit 3).
type OffError struct{ ID, Why string }

func (e *OffError) Error() string {
	return fmt.Sprintf("node %s is not ON in this pipeline for this ticket: %s", e.ID, e.Why)
}

// looseTier is wider than tierLine on purpose: a bullet, quote or table cell counts; a `<!--` template line does not.
var looseTier = regexp.MustCompile(`(^|\|)[^a-z<]*tier[^a-z0-9<]*:`)

// tierDoubtful says plan.md may name a Tier PlanTier did not take: it cannot be read, or it has a `Tier:` line beside
// or instead of the one read. Such a plan is never "off" for a node high-risk would run (t-3476).
func tierDoubtful(dir string) bool {
	ls, err := artifact.ReadLines(filepath.Join(dir, "plan.md"))
	if err != nil {
		return !errors.Is(err, fs.ErrNotExist)
	}
	lines := 0
	for _, l := range ls {
		if looseTier.MatchString(strings.ToLower(strings.ReplaceAll(l, "*", ""))) {
			lines++
		}
	}
	if PlanTier(dir) == "" {
		return lines > 0
	}
	return lines > 1
}

// tierGated says the node is skipped by the plan's Tier (skip_on lists normal).
func tierGated(n Node) bool {
	for _, o := range strings.Split(n.SkipOn, ",") {
		if o == "normal" {
			return true
		}
	}
	return false
}

// Result is a walk: the earlier ON nodes whose `produces` fails, the node to do now and, when Next has no `produces` of its own
// (build, your-test, close), the first checked node after it (Then.ID "" when none).
type Result struct {
	Missed     []Node
	Next, Then Node
}

type checked struct {
	Node
	holds bool
}

// chain is the ticket's ON nodes in order, each checked when its id comes before stop ("" checks them all): `--at` never
// reads its own node's output or a later one's, and leaves out a node dispatched with stop (`with:`). ev is the ok evidence.
func chain(dir string, nodes []Node, stop string, ev []string) ([]checked, error) {
	t, err := ReadTicket(dir)
	if err != nil {
		return nil, err
	}
	t.Tier = PlanTier(dir)
	var out []checked
	read := true
	for _, n := range nodes {
		on, err := Active(n, t)
		if err != nil {
			return nil, err
		}
		if !on || (stop != "" && n.With == stop) {
			continue
		}
		if n.ID == stop {
			read = false // this node and every later one are listed, never read
		}
		c := checked{Node: n}
		if n.Produces != "-" && read {
			if c.holds, err = artifact.Holds(dir, n.Produces, artifact.In{Node: n.ID, Evidence: ev}); err != nil {
				return nil, fmt.Errorf("node %s: %w", n.ID, err)
			}
		}
		out = append(out, c)
	}
	return out, nil
}

// Walk finds the last ON node whose `produces` holds: every checked node before it that fails is missed. Next is the node
// right after it when that one has no `produces` (the build after approval: nothing shows it done, so it is named, with Then
// the checked node after it); else the first checked node after it, else the first node after it. Before anything holds
// (last = -1), next is the first checked node: start and plan have no output that tells them done.
func Walk(dir string, nodes []Node, ev []string) (Result, error) {
	c, err := chain(dir, nodes, "", ev)
	if err != nil {
		return Result{}, err
	}
	last := -1
	for i, n := range c {
		if n.holds {
			last = i
		}
	}
	var r Result
	for _, n := range c[:last+1] {
		if n.Produces != "-" && !n.holds {
			r.Missed = append(r.Missed, n.Node)
		}
	}
	if last >= 0 && last+1 < len(c) && c[last+1].Produces == "-" {
		r.Next = c[last+1].Node
		for _, n := range c[last+2:] {
			if n.Produces != "-" {
				r.Then = n.Node
				break
			}
		}
		return r, nil
	}
	for _, n := range c[last+1:] {
		if n.Produces != "-" {
			r.Next = n.Node
			return r, nil
		}
	}
	if last+1 < len(c) {
		r.Next = c[last+1].Node
		return r, nil
	}
	return Result{}, errors.New("no ON node after the last one that holds")
}

// Before returns the ON nodes before id whose `produces` fails, leaving out those dispatched with it: what `sprint approve`
// and `sprint gate-prompt` refuse on. id must be ON: an OFF node is an *OffError, checked before any earlier node is read.
func Before(dir string, nodes []Node, id string, ev []string) ([]Node, error) {
	for _, n := range nodes {
		if n.ID != id {
			continue
		}
		t, err := ReadTicket(dir)
		if err != nil {
			return nil, err
		}
		t.Tier = PlanTier(dir)
		why, err := offCause(n, t)
		if err != nil {
			return nil, err
		}
		if why != "" {
			high := t
			high.Tier = "high-risk"
			if w, err := offCause(n, high); err == nil && w == "" && tierDoubtful(dir) {
				return nil, fmt.Errorf("node %s: plan.md's Tier is unclear", id)
			}
			return nil, &OffError{id, why}
		}
	}
	c, err := chain(dir, nodes, id, ev)
	if err != nil {
		return nil, err
	}
	var missed []Node
	for _, n := range c {
		if n.ID == id {
			return missed, nil
		}
		if n.Produces != "-" && !n.holds {
			missed = append(missed, n.Node)
		}
	}
	return nil, fmt.Errorf("node %s is not ON in this pipeline for this ticket", id)
}

// hint is a node's note (with `<id>` filled in), else its prompt, else "-".
func hint(n Node, id string) string {
	switch {
	case n.Note != "-":
		return strings.ReplaceAll(n.Note, "<id>", id)
	case n.Prompt != "-":
		return n.Prompt
	}
	return "-"
}

// Run is `canon-go walk <ticket dir> [--at <node>] [--evidence <name,…>]`, the pipeline on stdin. --evidence names the logs
// tools/evidence.sh reports ok (without `.log`). Exit 0: printed (or nothing missed before --at's node); 1: --at's node has a
// missed node before it; 2: unreadable input or usage; 3: --at's node is in the pipeline but OFF for this ticket (stderr says why).
func Run(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	var dir, at string
	var ev []string
	ok := len(args)%2 == 1 && !strings.HasPrefix(args[0], "-")
	seen := map[string]bool{}
	for i := 1; ok && i < len(args); i += 2 {
		f, v := args[i], args[i+1]
		switch {
		case seen[f]:
			ok = false
		case f == "--at" && idRe.MatchString(v):
			at = v
		case f == "--evidence" && len(v) <= maxLine && evRe.MatchString(v):
			ev = strings.Split(v, ",")
		default:
			ok = false
		}
		seen[f] = true
	}
	if !ok {
		fmt.Fprintln(stderr, "usage: canon-go walk <ticket dir> [--at <node id>] [--evidence <name,...>]   (pipeline.sh resolve --full on stdin)")
		return 2
	}
	dir = args[0]
	id := dir
	if abs, err := filepath.Abs(dir); err == nil {
		id = filepath.Base(abs)
	}
	fail := func(err error) int {
		fmt.Fprintln(stderr, "walk:", err)
		return 2
	}
	nodes, err := Parse(stdin)
	if err != nil {
		return fail(err)
	}
	if at != "" {
		missed, err := Before(dir, nodes, at, ev)
		var off *OffError
		if errors.As(err, &off) {
			fail(err)
			return 3
		}
		if err != nil {
			return fail(err)
		}
		for _, n := range missed {
			fmt.Fprintf(stdout, "missed: %s — %s\n", n.ID, hint(n, id))
		}
		if len(missed) > 0 {
			return 1
		}
		return 0
	}
	r, err := Walk(dir, nodes, ev)
	if err != nil {
		return fail(err)
	}
	for _, n := range r.Missed {
		fmt.Fprintf(stdout, "missed: %s — %s\n", n.ID, hint(n, id))
	}
	fmt.Fprintf(stdout, "next: %s (%s) — %s\n", r.Next.ID, r.Next.Kind, hint(r.Next, id))
	if r.Then.ID != "" {
		fmt.Fprintf(stdout, "then: %s (%s) — %s\n", r.Then.ID, r.Then.Kind, hint(r.Then, id))
	}
	return 0
}
