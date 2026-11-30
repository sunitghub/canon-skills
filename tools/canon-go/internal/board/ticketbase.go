// ticketbase.go — t-7a51: the commit a ticket's sprint started from, for the door (sprint door, sprint confirm-close, sprint complete).
// The base is the `base` of the oldest sprint.started for the ticket after its newest sprint.completed (all of them when it never
// closed), so a second `sprint start` never moves it past the ticket's own commits. Read-only.

package board

import (
	"flag"
	"fmt"
	"io"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"canon/internal/events"
)

var shaRe = regexp.MustCompile(`^[0-9a-f]{40}$`)

// ticketBase is the ticket's base in the events under home for the project root (or a worktree of it); "" when none is recorded.
func ticketBase(home, root, id string) string {
	live := map[string]bool{}
	for _, e := range registeredWorktrees(root) {
		live[resolvedOrAbs(fmt.Sprint(e["path"]))] = true
	}
	type ev struct {
		e   events.Event
		seq int
	}
	var all []ev
	read := map[string]bool{}
	seq := 0
	for _, p := range events.DayFiles(home) {
		day := strings.TrimSuffix(filepath.Base(p), ".gz")
		if read[day] {
			continue
		}
		read[day] = true
		events.EachIn(p, func(e events.Event) {
			seq++
			if (e.Kind == "sprint.started" || e.Kind == "sprint.completed") && e.Data["ticket"] == id && belongsTo(e.Project, root, live) {
				all = append(all, ev{e, seq})
			}
		})
	}
	sort.SliceStable(all, func(i, j int) bool { return all[i].e.TS.Before(all[j].e.TS) })
	base := ""
	for _, x := range all {
		switch x.e.Kind {
		case "sprint.completed":
			base = ""
		case "sprint.started":
			if b := x.e.Data["base"]; base == "" && shaRe.MatchString(b) {
				base = b
			}
		}
	}
	return base
}

func ticketBaseCLI(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("ticket-base", flag.ContinueOnError)
	fs.SetOutput(stderr)
	project := fs.String("project", "", "")
	usage := "usage: canon-go ticket-base --project <root> <ticket id>"
	if err := fs.Parse(args); err != nil || fs.NArg() != 1 || *project == "" || !ticketIDRe.MatchString(fs.Arg(0)) {
		fmt.Fprintln(stderr, usage)
		return 2
	}
	if b := ticketBase(events.Home(), resolvedOrAbs(*project), fs.Arg(0)); b != "" {
		fmt.Fprintln(stdout, b)
	}
	return 0
}
