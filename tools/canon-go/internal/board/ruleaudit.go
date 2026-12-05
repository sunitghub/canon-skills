package board

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode/utf8"

	"canon/internal/common"
	"canon/internal/events"
	"canon/internal/transcript"
)

// t-8bf0: `canon-go rule-audit`: did the model keep canon's in-session rules? Read from Claude Code's own transcripts after the run, since
// a model that skips a rule also skips logging the miss. One rule so far, bulk-read: a Read with neither offset nor limit of a file at or
// over the threshold (skills/bulk-read/SKILL.md, the one owner), not edited later in the ticket's sprint window. A haiku subagent run is
// excused: bulk-read's own dispatch reads the file whole. A read of Claude Code's own spill file (an oversized tool output it saved under
// <config>/projects/.../tool-results/) is counted apart, not as a deviation: its fix is a narrower command. --record (sprint complete's call) writes one rule.deviation event per miss and
// prints `rule-audit: <N> <tokens>`; nothing of the transcript is kept.
// t-8b11: a second source, bulk-read-bash: a Bash call whose first simple command is a file reader (cat, head, tail, sed, awk, nl, less,
// more) of exactly one file, and whose tool_result content (what entered context; a persisted output's preview only) has threshold+ lines.
// Same window, edit and haiku excuses; a spill file is never a Bash read.

const raUsage = "Usage: canon-go rule-audit --project <root> [--worktree <path>]... (--ticket <id> | --last N) [--record] [--skill <file>]"

var raThresholdRe = regexp.MustCompile(`\*\*Under (\d+) lines \(default threshold`)

// raThreshold reads bulk-read's threshold from its SKILL.md.
func raThreshold(path string) (int, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return 0, err
	}
	m := raThresholdRe.FindSubmatch(b)
	if m == nil {
		return 0, errors.New(path + " has no `**Under N lines (default threshold` line")
	}
	n, err := strconv.Atoi(string(m[1]))
	if err != nil || n < 1 {
		return 0, errors.New(path + ": the threshold is not a positive number")
	}
	return n, nil
}

type raWin struct {
	ticket, project, start, end string
	seen                        bool // a tool call of the project's transcripts fell in it
	reads, bigReads, bigWhole   int
	bigWholeTk, spillTk         int64
	bashBig                     int
	bashBigTk                   int64
	spill                       int
	devs                        []*raRead
}

type raRead struct {
	id, file, ts, cwd string
	bash              bool // a Bash read (bulk-read-bash), not a Read
	whole, light      bool
	got               bool // its result was read
	lines             int
	tokens            int64
}

type raEdit struct{ file, ts, cwd string }

func ruleAuditCLI(args []string, stdout, stderr io.Writer) int {
	var root, only, skill string
	var paths []string
	last, rec := 0, false
	fail := func(m string) int { fmt.Fprintln(stderr, "rule-audit: "+m+"\n"+raUsage); return 1 }
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch a {
		case "--project", "--worktree", "--ticket", "--last", "--skill":
			if i+1 >= len(args) {
				return fail(a + " requires a value")
			}
			i++
			v := args[i]
			switch a {
			case "--project":
				root = fromMSYS(v)
			case "--worktree":
				paths = append(paths, fromMSYS(v))
			case "--ticket":
				only = v
			case "--skill":
				skill = v
			default:
				n, err := strconv.Atoi(v)
				if err != nil || n < 1 || strconv.Itoa(n) != v {
					return fail("--last must be a positive whole number")
				}
				last = n
			}
		case "--record":
			rec = true
		case "-h", "--help":
			fmt.Fprintln(stdout, raUsage)
			return 0
		default:
			return fail("unknown argument: " + a)
		}
	}
	if root == "" {
		return fail("--project <root> is required")
	}
	if only != "" && !tsTicketRe.MatchString(only) {
		return fail("bad ticket id: " + only)
	}
	if only != "" && last > 0 {
		return fail("--ticket and --last do not go together")
	}
	if rec && only == "" {
		return fail("--record needs --ticket <id>")
	}
	if only == "" && last == 0 {
		last = 10
	}
	if skill == "" {
		cr := cliCanonRoot()
		if cr == "" {
			fmt.Fprintln(stderr, "rule-audit: no canon install found for skills/bulk-read/SKILL.md; pass --skill <file>")
			return 1
		}
		skill = filepath.Join(cr, "skills", "bulk-read", "SKILL.md")
	}
	thr, err := raThreshold(skill)
	if err != nil {
		fmt.Fprintln(stderr, "rule-audit: cannot read the bulk-read threshold: "+err.Error())
		return 1
	}
	paths = append([]string{root}, withoutPath(paths, root)...)
	wins, recorded := raWindows(paths)
	var sel []*raWin
	if only != "" {
		for i := len(wins) - 1; i >= 0; i-- { // a reopened ticket: its latest close
			if wins[i].ticket == only {
				sel = []*raWin{wins[i]}
				break
			}
		}
	} else if len(wins) > last {
		sel = wins[len(wins)-last:]
	} else {
		sel = wins
	}
	if len(sel) > 0 {
		from := sel[0].start
		for _, w := range sel {
			if w.start < from {
				from = w.start
			}
		}
		raScan(paths, wins, thr, from)
	}
	if rec {
		n, tk := 0, int64(0)
		home, actor := events.Home(), os.Getenv("CANON_EVENT_ACTOR")
		for _, w := range sel {
			for _, d := range w.devs {
				n++
				tk += d.tokens
				if recorded[d.id] {
					continue
				}
				rule := "bulk-read"
				if d.bash {
					rule = "bulk-read-bash"
				}
				events.EmitActor(home, "rule.deviation", "sprint", actor, root, map[string]string{
					"ticket": w.ticket, "rule": rule, "file": d.file, "lines": strconv.Itoa(d.lines), "tool_use": d.id})
			}
		}
		fmt.Fprintf(stdout, "rule-audit: %d %d\n", n, tk)
		return 0
	}
	raPrint(stdout, sel, thr, skill, only)
	return 0
}

// raWindows: each closed sprint of the project, sprint.started -> sprint.completed (the first start of an open window, as token-spend
// builds them), in close order; and the tool_use ids already recorded as rule.deviation, so a re-run close writes none twice.
func raWindows(paths []string) ([]*raWin, map[string]bool) {
	ok := map[string]bool{}
	for _, p := range paths {
		ok[common.PathKey(p)] = true
	}
	var wins []*raWin
	open := map[string]*raWin{}
	recorded := map[string]bool{}
	tsReadEvents(tsEventFiles(filepath.Join(events.Home(), "events")), func(line string) {
		started := strings.Contains(line, `"kind":"sprint.started"`)
		done := strings.Contains(line, `"kind":"sprint.completed"`)
		if strings.Contains(line, `"kind":"rule.deviation"`) {
			recorded[rawField(line, "tool_use")] = true
			return
		}
		if !started && !done {
			return
		}
		pr := common.PathKey(rawField(line, "project"))
		if !ok[pr] {
			return
		}
		t, ts := rawField(line, "ticket"), rawField(line, "ts")
		if len(ts) > 19 {
			ts = ts[:19]
		}
		key := t + "\x1c" + pr
		if started {
			if open[key] == nil {
				open[key] = &raWin{ticket: t, project: pr, start: ts}
			}
		} else if w := open[key]; w != nil {
			w.end = ts
			wins = append(wins, w)
			delete(open, key)
		}
	})
	return wins, recorded
}

// raLine is the part of a transcript line the audit reads.
type raLine struct {
	Type    string `json:"type"`
	TS      string `json:"timestamp"`
	CWD     string `json:"cwd"`
	Message struct {
		Content json.RawMessage `json:"content"`
	} `json:"message"`
	ToolUseResult json.RawMessage `json:"toolUseResult"`
}

type raBlock struct {
	Type      string                     `json:"type"`
	ID        string                     `json:"id"`
	Name      string                     `json:"name"`
	Input     map[string]json.RawMessage `json:"input"`
	ToolUseID string                     `json:"tool_use_id"`
	Content   json.RawMessage            `json:"content"`
}

// raText is a tool_result's content as the model saw it: a string, or an array of text blocks.
func raText(c json.RawMessage) string {
	var s string
	if json.Unmarshal(c, &s) == nil {
		return s
	}
	var parts []struct {
		Type, Text string
	}
	json.Unmarshal(c, &parts)
	var b strings.Builder
	for _, p := range parts {
		if p.Type == "text" {
			b.WriteString(p.Text)
		}
	}
	return b.String()
}

// raLines counts lines as wc -l would of the text plus a final newline: a final newline adds none.
func raLines(s string) int {
	n := strings.Count(s, "\n")
	if s != "" && !strings.HasSuffix(s, "\n") {
		n++
	}
	return n
}

// raBashFile is the one file a Bash command's first simple command reads, or "" when it is not a classified read: a reader name, quotes
// respected, options skipped (head/tail's -n/-c take a value; sed/awk's first non-option word is the script unless -e/-f gave it), no
// word with $, *, ?, a backtick, < or >, and exactly one operand left. A relative operand is joined to cwd.
func raBashFile(cmd, cwd string) string {
	var words []string
	var w strings.Builder
	in, q := false, byte(0) // in a word; the open quote
	end := func() {
		if in {
			words = append(words, w.String())
		}
		w.Reset()
		in = false
	}
	for i := 0; i < len(cmd); i++ {
		c := cmd[i]
		if q != 0 {
			if c == q {
				q = 0
			} else if c == '\\' && q == '"' && i+1 < len(cmd) {
				i++
				w.WriteByte(cmd[i])
			} else {
				w.WriteByte(c)
			}
			continue
		}
		switch c {
		case '\'', '"':
			q, in = c, true
		case '\\':
			in = true
			if i+1 < len(cmd) {
				i++
				w.WriteByte(cmd[i])
			}
		case ' ', '\t':
			end()
		case '|', ';', '&', '\n': // the first simple command ends at |, ||, ;, &&
			i = len(cmd)
		default:
			in = true
			w.WriteByte(c)
		}
	}
	if q != 0 {
		return ""
	}
	end()
	if len(words) == 0 {
		return ""
	}
	name := words[0]
	switch name {
	case "cat", "head", "tail", "sed", "awk", "nl", "less", "more":
	default:
		return ""
	}
	script := name != "sed" && name != "awk" // a script still to come
	var ops []string
	for i := 1; i < len(words); i++ {
		a := words[i]
		if strings.ContainsAny(a, "$*?`<>") {
			return ""
		}
		if strings.HasPrefix(a, "-") {
			switch {
			case (name == "head" || name == "tail") && (a == "-n" || a == "-c"),
				(name == "sed" || name == "awk") && (a == "-e" || a == "-f"):
				if name == "sed" || name == "awk" {
					script = true
				}
				i++
				if i < len(words) && strings.ContainsAny(words[i], "$*?`<>") {
					return ""
				}
			}
			continue
		}
		if !script {
			script = true
			continue
		}
		ops = append(ops, a)
	}
	if len(ops) != 1 {
		return ""
	}
	f := ops[0]
	if !filepath.IsAbs(f) {
		f = filepath.Join(cwd, f)
	}
	return filepath.Clean(f)
}

type raResult struct {
	File *struct {
		Content    string `json:"content"`
		NumLines   int    `json:"numLines"`
		TotalLines int    `json:"totalLines"`
	} `json:"file"`
}

// raScan reads the project's transcripts written to since from (UTC, as the events' ts) and fills the windows' counts and deviations.
func raScan(paths []string, wins []*raWin, thr int, from string) {
	var pk []string
	for _, p := range paths {
		pk = append(pk, common.PathKey(p))
	}
	winpath := func(c string) string {
		best := ""
		for _, k := range pk {
			if (c == k || strings.HasPrefix(c, k+"/")) && len(k) > len(best) {
				best = k
			}
		}
		return best
	}
	// winOf: the one window the call falls in; nil for none or two (overlap, as token-spend drops it)
	winOf := func(cwd, ts string) *raWin {
		pr := winpath(common.PathKey(cwd))
		if len(ts) > 19 {
			ts = ts[:19]
		}
		var hit *raWin
		for _, w := range wins {
			if w.project == pr && w.start <= ts && ts < w.end {
				if hit != nil {
					return nil
				}
				hit = w
			}
		}
		return hit
	}
	cfg := claudeHome()
	spillDir := filepath.Join(cfg, "projects") + string(filepath.Separator)
	mains, subs := tsTranscripts(cfg, paths)
	var reads []*raRead
	byID := map[string]*raRead{}
	var edits []raEdit
	seen := map[string]bool{} // tool_use ids: a resumed session copies earlier lines
	for i, f := range append(mains, subs...) {
		if st, err := os.Stat(f); err == nil && st.ModTime().UTC().Format("2006-01-02T15:04:05") < from {
			continue // last written before the earliest window: none of its calls can be in one
		}
		light := false
		if i >= len(mains) {
			if b, err := os.ReadFile(strings.TrimSuffix(f, ".jsonl") + ".meta.json"); err == nil {
				light = strings.Contains(strings.ToLower(metaField(string(b), "model")), "haiku") // haiku, or an id: claude-haiku-5-5
			}
		}
		transcript.EachLine(f, func(line []byte) {
			isA := bytes.Contains(line, []byte(`"tool_use"`))
			isR := bytes.Contains(line, []byte(`"toolUseResult"`))
			if !isA && !isR {
				return
			}
			var l raLine
			if json.Unmarshal(line, &l) != nil {
				return
			}
			var blocks []raBlock
			if json.Unmarshal(l.Message.Content, &blocks) != nil { // a prompt's content is a string
				return
			}
			switch l.Type {
			case "assistant":
				for _, b := range blocks {
					if b.Type != "tool_use" || b.ID == "" || seen[b.ID] {
						continue
					}
					seen[b.ID] = true
					if w := winOf(l.CWD, l.TS); w != nil {
						w.seen = true
					}
					switch b.Name {
					case "Read":
						r := &raRead{id: b.ID, file: raPath(b.Input, "file_path"), ts: l.TS, cwd: l.CWD, light: light}
						_, off := b.Input["offset"]
						_, lim := b.Input["limit"]
						r.whole = !off && !lim
						reads = append(reads, r)
						byID[r.id] = r
					case "Bash":
						var c string
						json.Unmarshal(b.Input["command"], &c)
						if fp := raBashFile(c, l.CWD); fp != "" {
							r := &raRead{id: b.ID, file: fp, ts: l.TS, cwd: l.CWD, light: light, bash: true}
							reads = append(reads, r)
							byID[r.id] = r
						}
					case "Edit", "Write", "MultiEdit":
						edits = append(edits, raEdit{raPath(b.Input, "file_path"), l.TS, l.CWD})
					case "NotebookEdit":
						edits = append(edits, raEdit{raPath(b.Input, "notebook_path"), l.TS, l.CWD})
					}
				}
			case "user":
				for _, b := range blocks {
					r := byID[b.ToolUseID]
					if b.Type != "tool_result" || r == nil || r.got {
						continue
					}
					if r.bash { // what entered context: a persisted output's preview, not its whole stdout
						c := raText(b.Content)
						r.got, r.lines, r.tokens = true, raLines(c), int64(utf8.RuneCountInString(c)/4)
						continue
					}
					var res raResult
					if len(l.ToolUseResult) == 0 || json.Unmarshal(l.ToolUseResult, &res) != nil || res.File == nil {
						continue
					}
					r.got = true
					r.lines = res.File.TotalLines
					// totalLines counts the empty line after a trailing newline; wc -l (the skill's step 1) does not
					if res.File.NumLines == res.File.TotalLines && strings.HasSuffix(res.File.Content, "\n") {
						r.lines--
					}
					r.tokens = int64(utf8.RuneCountInString(res.File.Content) / 4)
					break
				}
			}
		})
	}
	// excused: a haiku run, no file, or the file edited later in the same window
	excused := func(r *raRead, w *raWin) bool {
		if r.light || r.file == "" {
			return true
		}
		for _, e := range edits {
			if e.file == r.file && e.ts > r.ts && winOf(e.cwd, e.ts) == w {
				return true
			}
		}
		return false
	}
	for _, r := range reads {
		w := winOf(r.cwd, r.ts)
		if w == nil {
			continue
		}
		spill := strings.HasPrefix(r.file, spillDir) && strings.Contains(filepath.ToSlash(r.file), "/tool-results/")
		if r.bash {
			if spill || !r.got || r.lines < thr {
				continue
			}
			w.bashBig++
			w.bashBigTk += r.tokens
			if !excused(r, w) {
				w.devs = append(w.devs, r)
			}
			continue
		}
		w.reads++
		if !r.got || r.lines < thr {
			continue
		}
		w.bigReads++
		if !r.whole {
			continue
		}
		w.bigWhole++
		w.bigWholeTk += r.tokens
		if spill {
			w.spill++
			w.spillTk += r.tokens
			continue
		}
		if !excused(r, w) {
			w.devs = append(w.devs, r)
		}
	}
	for _, w := range wins {
		sort.SliceStable(w.devs, func(i, j int) bool { return w.devs[i].ts < w.devs[j].ts })
	}
}

func raPath(in map[string]json.RawMessage, key string) string {
	var s string
	if json.Unmarshal(in[key], &s) != nil || s == "" {
		return ""
	}
	return filepath.Clean(s)
}

func raPrint(out io.Writer, sel []*raWin, thr int, skill, only string) {
	if len(sel) == 0 {
		if only != "" {
			fmt.Fprintf(out, "rule-audit: no closed sprint of %s in this project's events.\n", only)
		} else {
			fmt.Fprintln(out, "rule-audit: no closed sprints in this project's events.")
		}
		return
	}
	fmt.Fprintf(out, "Rule audit: bulk-read (whole-file Read, or a Bash cat/head/tail/sed/awk/nl/less/more of one file, of %d+ lines, never edited in the sprint; threshold from %s)\n", thr, skill)
	fmt.Fprintf(out, "Tokens are estimates (result characters / 4). spill: whole reads of Claude Code's saved oversized tool outputs (not deviations). bash big: Bash reads with %d+ output lines.\n\n", thr)
	fmt.Fprintf(out, "%-10s %6s %10s %10s %9s %7s %9s %8s %9s %10s %9s\n", "ticket", "reads", "big reads", "big whole", "~tokens", "spill", "~tokens", "bash big", "~tokens", "deviations", "~tokens")
	var all []string
	for _, w := range sel {
		if !w.seen {
			fmt.Fprintf(out, "%-10s %s\n", tsClean(w.ticket), "no transcript (another machine, the cloud, or another harness)")
			continue
		}
		var dtk int64
		for _, d := range w.devs {
			dtk += d.tokens
			rule := "read"
			if d.bash {
				rule = "bash"
			}
			all = append(all, fmt.Sprintf("  %s  %s  %s  %d lines  ~%s tokens", tsClean(w.ticket), rule, tsClean(d.file), d.lines, tsH(d.tokens)))
		}
		fmt.Fprintf(out, "%-10s %6d %10d %10d %9s %7d %9s %8d %9s %10d %9s\n", tsClean(w.ticket), w.reads, w.bigReads, w.bigWhole, tsH(w.bigWholeTk), w.spill, tsH(w.spillTk), w.bashBig, tsH(w.bashBigTk), len(w.devs), tsH(dtk))
	}
	if len(all) > 0 {
		fmt.Fprintln(out, "\nDeviations:")
		for _, l := range all {
			fmt.Fprintln(out, l)
		}
	}
}
