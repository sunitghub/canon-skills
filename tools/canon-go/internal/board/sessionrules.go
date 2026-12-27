package board

import (
	"canon/internal/common"
	"canon/internal/events"
	"canon/internal/walk"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var sessionQuickRe = regexp.MustCompile(`(?m)^quick:[ \t]*true[ \t\r]*$`)

// sessionRulesCLI (t-b098) serves tools/sprint: `check` runs the session rules before a command (exit 3 refuses it), `list` prints
// them for `sprint rules`. The environment names the Cockpit session, its agent and Claude Code's transcript.
func sessionRulesCLI(args []string, stdout, stderr io.Writer) int {
	const usage = "usage: canon-go session-rules check|list --seed <model-tiers.json> [--ticket <id> --dir <ticket dir> --project <root>]... [--command <name> --refusable]"
	if len(args) == 0 || args[0] != "check" && args[0] != "list" {
		fmt.Fprintln(stderr, usage)
		return 2
	}
	opt, refusable := map[string]string{}, false
	var projects []string
	for i := 1; i < len(args); i++ {
		switch {
		case args[i] == "--refusable":
			refusable = true
		case i+1 >= len(args) || !strings.HasPrefix(args[i], "--"):
			fmt.Fprintln(stderr, usage)
			return 2
		case args[i] == "--project":
			i++
			projects = append(projects, args[i])
		default:
			opt[args[i]] = args[i+1]
			i++
		}
	}
	ticket, dir := opt["--ticket"], opt["--dir"]
	if ticket == "" && args[0] == "list" {
		walk.ListSession(stdout, nil, "")
		return 0
	}
	if ticket == "" || dir == "" || len(projects) == 0 {
		fmt.Fprintln(stderr, usage)
		return 2
	}
	plan, err := readTicketFile(filepath.Join(dir, "plan.md"))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		fmt.Fprintln(stderr, "session-rules:", err)
		return 2
	}
	md, _ := readTicketFile(filepath.Join(dir, "ticket.md")) // unreadable: not marked quick
	cfg := os.Getenv("CLAUDE_CONFIG_DIR")
	if cfg == "" {
		if home, herr := os.UserHomeDir(); herr == nil {
			cfg = filepath.Join(home, ".claude")
		}
	}
	s := walk.Session{Home: events.Home(), Projects: projects, Ticket: ticket, Plan: string(plan), Quick: sessionQuickRe.Match(md),
		Transcript: walk.TranscriptPath(cfg, os.Getenv("CLAUDE_CODE_SESSION_ID")),
		Models:     common.LoadModelTiers(common.ModelTiersUserFile(), opt["--seed"])}
	if args[0] == "list" {
		notHere := ""
		switch {
		case os.Getenv("COCKPIT_TICKET") != ticket:
			notHere = "not this ticket's Cockpit session"
		case os.Getenv("COCKPIT_AGENT") != common.RegistryAgent && os.Getenv("COCKPIT_AGENT") != "claude":
			notHere = "not Claude Code"
		}
		walk.ListSession(stdout, &s, notHere)
		return 0
	}
	refused, warn := walk.CheckSession(s, opt["--command"], refusable)
	if refused != nil {
		fmt.Fprintln(stderr, walk.RefusalText(*refused))
		return 3
	}
	if warn != nil {
		fmt.Fprintln(stderr, walk.WarningText(*warn))
	}
	return 0
}
