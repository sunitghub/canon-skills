// helpers.go — the board binary's helper subcommands (t-b62a). They replace the inline python3 the shell
// tools ran (and the Windows-only sprint-headless-json-win.exe and settings-merge.ps1), so no shipped path
// needs Python: the board binary is fetched on every OS already.
//
//	sprint-check headless-json                     claude -p's JSON on stdin -> one TSV line (tools/sprint-headless*)
//	sprint-check headless-usage                    claude -p's JSON on stdin -> tokens, duration_ms, cost (tools/gate-cases.sh replay)
//	sprint-check json-strings <file>               a JSON array of strings -> one per line (--allowed-tools-file)
//	sprint-check settings <status|add|remove> <settings.json> <allow|deny|additionalDirectories> <rule>...
//	                                               permissions rules in .claude/settings.json (tools/skills/prompts.sh)
//	sprint-check skill-check <skill-dir>           the Skill Eval checks as JSON (was tools/skill-check)
//	sprint-check event <kind> --project <dir> --source <name> key=value...   (sources: internal/events)
//	                                               one event line (t-f182); always exits 0, prints nothing
//	sprint-check stage-model <step> <agent> <seed>   Admin's pick for one step and agent, as --model takes it (t-3425); prints nothing for none
//	sprint-check stage-switch <stage> <agent> <seed> <plan.md>   `same` when the stage runs the model of the stage before it (no switch, no stop), else `switch` (t-d48e)
//	sprint-check user-tier <seed>   the person's Model tier as a pipeline tier (t-90c6)
//	sprint-check model-summary <agent> <seed>   the preset and the models the agent's run uses (t-2a21); prints nothing when no registry reads
//	sprint-check gate-findings --report <file> --role <role> --table <file> --root <dir> [--callers <tsv>] [--seen <tsv>]   (t-7f89, t-ec73)
//	sprint-check finding-classes [--last N] [--json] [--start] [--table <file>]   finding classes that repeat across tickets (t-70f2)
//	sprint-check integrity [--json] [--gate] [--online]   do the gate files still match their release (t-2af0); --gate exits 3 only when verified and a gate file differs
//	sprint-check gate-clusters [--days N] [--json]   repeated gate failures grouped by cause (t-b874); prints only
//	sprint-check transcript-report <transcript> <prefix>   a gate's report from its subagent transcript (t-ff14)
//	sprint-check token-spend --project <root> [--worktree <path>]... [--last N] [--ticket <id> [--record]]   per-phase and per-gate token cost (t-0829)
//	sprint-check rule-audit --project <root> [--worktree <path>]... (--ticket <id> | --last N) [--record] [--skill <file>]   bulk-read misses (t-8bf0)
//	sprint-check transcript-usage <transcript>   a gate's tokens, tool uses and duration_ms (tab-separated) from its subagent transcript (t-2f0b)
//	sprint-check transcript-model <transcript>   the full Claude model id a gate ran on
//	sprint-check copilot-report [--second] [--record] [--from N] [--to N] <copilot-home> <agent> <ticket> <protocol> <prefix>   the same from Copilot's session record (t-4084)
//	sprint-check recent --project <root> [--n N] [--handoff <file>] | recent --strip   a project's recent stage events (t-2db7)
//	sprint-check machine [--json]                  this machine's OS, chip, cores and RAM in one line, no hostname (t-c542; evidence.sh)
//	sprint-check caps [--json] [--table <file>] <name|path> [path] | caps --list   a capped file's use against tools/caps.tsv (t-19bb)
//	sprint-check ticket-base --project <root> <id>  the commit the ticket's sprint started from (t-7a51); nothing when none
//	sprint-check door                              one-way or two-way from a `git diff -U0` on stdin (t-7932); exit 0
//	sprint-check validate <ticket dir | artifact file>   the artifact schema's findings, file:line: rule (t-c2de); exit 0 ok, 1 findings, 2 unreadable
//	sprint-check walk <ticket dir> [--at <node>] [--evidence <name,...>]   the next pipeline node and the missed ones (t-2bfe, t-a4e8); exit 0, 1 a miss before --at's node, 2 unreadable
package board

import (
	"bufio"
	"bytes"
	"canon/internal/artifact"
	"canon/internal/common"
	"canon/internal/door"
	"canon/internal/events"
	"canon/internal/transcript"
	"canon/internal/walk"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// runHelper runs a helper subcommand; handled is false when args[0] names none (the board starts instead).
func runHelper(args []string, stdin io.Reader, stdout, stderr io.Writer) (code int, handled bool) {
	if len(args) == 0 {
		return 0, false
	}
	switch args[0] {
	case "headless-json":
		data, err := io.ReadAll(stdin)
		if err != nil {
			fmt.Fprintln(stderr, "sprint-check headless-json: cannot read stdin:", err)
			return 1, true
		}
		fmt.Fprintln(stdout, formatHeadlessResult(data))
		return 0, true
	case "headless-usage":
		data, err := io.ReadAll(stdin)
		if err != nil {
			fmt.Fprintln(stderr, "sprint-check headless-usage: cannot read stdin:", err)
			return 1, true
		}
		fmt.Fprintln(stdout, formatHeadlessUsage(data))
		return 0, true
	case "json-strings":
		if len(args) != 2 {
			fmt.Fprintln(stderr, "usage: sprint-check json-strings <file>")
			return 2, true
		}
		return jsonStrings(args[1], stdout, stderr), true
	case "settings":
		if len(args) < 4 {
			fmt.Fprintln(stderr, "usage: sprint-check settings <status|add|remove> <settings.json> <allow|deny|additionalDirectories> <rule>...")
			return 2, true
		}
		word, err := editSettings(args[1], args[2], args[3], args[4:])
		if err != nil {
			fmt.Fprintln(stderr, "sprint-check settings:", err)
			if word == "" {
				return 1, true
			}
		}
		fmt.Fprintln(stdout, word)
		return 0, true
	case "integrity": // t-2af0: `sprint complete` asks it whether a gate file differs from the release
		return integrityCLI(args[1:], stdout, stderr), true
	case "gate-clusters": // t-b874: repeated gate failures by cause; read-only
		return gateClustersCLI(args[1:], stdout, stderr), true
	case "gate-insights": // t-9113: first-pass rate, retries, cost and reruns from the activity log; read-only
		return gateInsightsCLI(args[1:], stdout, stderr), true
	case "test-stats": // t-fe6e: full-suite minutes, slowest suites and flake % per release from test.run/test.suite events; read-only
		return testStatsCLI(args[1:], stdout, stderr), true
	case "gate-corpus": // t-a05d: what the closed tickets' gate reports say, counted from their fixed shapes; read-only
		return gateCorpusCLI(args[1:], stdout, stderr), true
	case "api": // t-0b89: `api schema [--json]` prints the /api/v1 and event schemas; read-only
		return apiCLI(args[1:], stdout, stderr), true
	case "sessions-table": // t-5b80: `canon sessions` prints a /api/v1/sessions body (stdin) as its table
		return sessionsTableCLI(stdin, stdout, stderr), true
	case "gate-findings": // t-7f89: one line per class-tagged finding of a gate report, for gate-done's gate.finding events
		return gateFindingsCLI(args[1:], stdout, stderr), true
	case "finding-classes": // t-70f2: how often each finding class repeats across tickets, with the escalation ladder; read-only
		return findingClassesCLI(args[1:], stdout, stderr), true
	case "session-rules": // t-b098: the session rules tools/sprint runs before a command, and `sprint rules`
		return sessionRulesCLI(args[1:], stdout, stderr), true
	case "stage-model": // t-3425: Admin's pick for one step and agent, as --model takes it; sprint approve names the Build model with it
		if len(args) != 4 {
			fmt.Fprintln(stderr, "usage: canon-go stage-model <step> <agent> <seed model-tiers.json>")
			return 2, true
		}
		doc := common.LoadModelTiers(common.ModelTiersUserFile(), args[3])
		m := common.AdminStageModel(doc, args[1], args[2])
		if args[2] == "copilot" { // t-ae76: the account's list (when read) decides; the note says what was substituted
			var note string
			if m, note = common.CopilotStageModel(doc, args[1], common.CopilotAccountIDs()); note != "" {
				fmt.Fprintln(stderr, note)
			}
		}
		if m != "" {
			fmt.Fprintln(stdout, m)
		}
		return 0, true
	case "stage-switch": // t-d48e: whether reaching a stage changes the session's model; sprint approve and the close's start print their stop line only for `switch`
		if len(args) != 5 {
			fmt.Fprintln(stderr, "usage: canon-go stage-switch <plan|build|close> <agent> <seed model-tiers.json> <plan.md>")
			return 2, true
		}
		doc := common.LoadModelTiers(common.ModelTiersUserFile(), args[3])
		plan, _ := os.ReadFile(args[4]) // an unreadable plan.md reads as no ticket line: Admin's picks decide
		same := false
		switch args[1] {
		case "plan", "build", "close":
			same = common.SameAsPrevious(doc, string(plan), args[1], args[2], false, common.CopilotAccountIDs())
		}
		if same {
			fmt.Fprintln(stdout, "same")
		} else {
			fmt.Fprintln(stdout, "switch")
		}
		return 0, true
	case "model-summary": // t-2a21: the preset and models of a run, for sprint start's Models line and the ticket's run_preset
		return modelSummaryCLI(args[1:], stdout, stderr), true
	case "user-tier": // t-90c6: the person's Model tier as a pipeline tier, for tools/pipeline.sh
		return pipelineUserTierCLI(args[1:], stdout, stderr), true
	case "promoted-report": // t-1219: promoted lines and the later tickets that name their class; read-only
		return promotedReportCLI(args[1:], stdout, stderr), true
	case "skill-check":
		return skillCheckCLI(args[1:], stdout, stderr), true
	case "link-worktree": // t-74d8: the Go side of the worktree-link rule, for tests/worktree-links-parity.sh
		if len(args) != 3 {
			fmt.Fprintln(stderr, "usage: canon-go link-worktree <canon-root> <dir>")
			return 2, true
		}
		for _, line := range common.LinkWorktree(args[1], args[2]) {
			fmt.Fprintln(stdout, "  "+line)
		}
		return 0, true
	case "caps": // t-19bb: the cap meter; read-only
		return capsCLI(args[1:], stdout, stderr), true
	case "ticket-base": // t-7a51: the commit a ticket's sprint started from (the door's base); read-only
		return ticketBaseCLI(args[1:], stdout, stderr), true
	case "door": // t-7932: one-way or two-way from a `git diff -U0` on stdin; read-only, always exit 0 (doubt is one-way)
		door.Write(stdout, door.Classify(stdin))
		return 0, true
	case "validate": // t-c2de: the artifact schema's findings for a ticket folder or one artifact; read-only
		return validateCLI(args[1:], stdout, stderr), true
	case "walk": // t-2bfe: the next pipeline node for a ticket and the earlier ones passed over (pipeline.sh resolve --full on stdin); read-only
		return walk.Run(args[1:], stdin, stdout, stderr), true
	case "close-step": // t-ca5c: the next thing `sprint close` does, from the pipeline and the facts it read; read-only
		return walk.RunStep(args[1:], stdin, stdout, stderr), true
	case "machine":
		return machineCLI(args[1:], stdout, stderr), true
	case "recent":
		return recentCLI(args[1:], stdin, stdout, stderr), true
	case "event":
		emitEventCLI(args[1:])
		return 0, true // observer-only: an event never changes the caller's outcome
	case "log":
		return logCLI(args[1:], stdout, stderr), true
	case "github": // t-393e: restricted GitHub access for a project's Cockpit claude sessions
		return githubCLI(args[1:], stdout, stderr), true
	case "transcript-report":
		if len(args) != 3 {
			fmt.Fprintln(stderr, "usage: sprint-check transcript-report <agent-transcript.jsonl> <first-line-prefix>")
			return 2, true
		}
		return transcriptReport(args[1], args[2], stdout, stderr), true
	case "transcript-usage":
		if len(args) != 2 {
			fmt.Fprintln(stderr, "usage: sprint-check transcript-usage <agent-transcript.jsonl>")
			return 2, true
		}
		tok, uses, ms, err := transcript.SubagentUsage(args[1])
		if err != nil {
			fmt.Fprintln(stderr, "transcript-usage:", err)
			return 1, true
		}
		fmt.Fprintf(stdout, "%d\t%d\t%d\n", tok, uses, ms)
		return 0, true
	case "transcript-model": // t-9cc4: the full model id a gate ran on, from its own transcript
		if len(args) != 2 {
			fmt.Fprintln(stderr, "usage: sprint-check transcript-model <agent-transcript.jsonl>")
			return 2, true
		}
		m := transcript.LastModel(args[1])
		if m == "" {
			fmt.Fprintln(stderr, "transcript-model: no assistant line names a claude- model")
			return 1, true
		}
		fmt.Fprintln(stdout, m)
		return 0, true
	case "copilot-report":
		return copilotReportCLI(args[1:], stdout, stderr), true
	case "rule-audit": // t-8bf0: bulk-read misses from the transcripts; --record writes rule.deviation
		return ruleAuditCLI(args[1:], stdout, stderr), true
	case "token-spend": // t-0829: where a closed sprint's tokens went; --record writes sprint.cost and gate.cost
		return tokenSpendCLI(args[1:], stdout, stderr), true
	}
	return 0, false
}

// formatHeadlessResult turns `claude -p --output-format json` into "<is_error>\t<session_id>\t<result>" for
// the shell: is_error as Python's str(bool) ("True"/"False"; absent or null reads True, so the caller's
// != "False" check fails closed), session_id "unknown" when absent, the result's newlines as \x02 so one
// line carries it through `cut` (the caller restores them with tr). Bad JSON prints "PARSE_ERROR\t\t".
func formatHeadlessResult(data []byte) string {
	var r struct {
		IsError   *bool   `json:"is_error"`
		SessionID *string `json:"session_id"`
		Result    *string `json:"result"`
	}
	if err := json.Unmarshal(data, &r); err != nil {
		return "PARSE_ERROR\t\t"
	}
	isError := "True"
	if r.IsError != nil && !*r.IsError {
		isError = "False"
	}
	sessionID := "unknown"
	if r.SessionID != nil {
		sessionID = *r.SessionID
	}
	result := ""
	if r.Result != nil {
		result = strings.ReplaceAll(*r.Result, "\n", "\x02")
	}
	return isError + "\t" + sessionID + "\t" + result
}

// formatHeadlessUsage turns `claude -p --output-format json` into "<tokens>\t<duration_ms>\t<cost_usd>" for
// tools/gate-cases.sh replay (t-b809). Tokens add up every model in modelUsage (input, output, cache read and cache
// write): the top-level usage block counts only the session's last turn. Bad JSON, or no modelUsage, prints
// "PARSE_ERROR\t\t", so a missing number never reads as a cheap run.
func formatHeadlessUsage(data []byte) string {
	var r struct {
		DurationMS *int64   `json:"duration_ms"`
		CostUSD    *float64 `json:"total_cost_usd"`
		ModelUsage map[string]struct {
			In          int64 `json:"inputTokens"`
			Out         int64 `json:"outputTokens"`
			CacheRead   int64 `json:"cacheReadInputTokens"`
			CacheCreate int64 `json:"cacheCreationInputTokens"`
		} `json:"modelUsage"`
	}
	if err := json.Unmarshal(data, &r); err != nil || len(r.ModelUsage) == 0 || r.DurationMS == nil || r.CostUSD == nil {
		return "PARSE_ERROR\t\t"
	}
	var tokens int64
	for _, u := range r.ModelUsage {
		tokens += u.In + u.Out + u.CacheRead + u.CacheCreate
	}
	return fmt.Sprintf("%d\t%d\t%.4f", tokens, *r.DurationMS, *r.CostUSD)
}

// jsonStrings prints each string of a JSON array file on its own line; exit 2 with the reason otherwise.
func jsonStrings(path string, stdout, stderr io.Writer) int {
	b, err := os.ReadFile(path)
	if err != nil {
		fmt.Fprintf(stderr, "Error: cannot read --allowed-tools-file: %v\n", err)
		return 2
	}
	var v any
	if err := json.Unmarshal(b, &v); err != nil {
		fmt.Fprintf(stderr, "Error: invalid JSON in --allowed-tools-file: %v\n", err)
		return 2
	}
	list, ok := v.([]any)
	var out []string
	for _, x := range list {
		s, isStr := x.(string)
		if !isStr {
			ok = false
			break
		}
		out = append(out, s)
	}
	if !ok {
		fmt.Fprintln(stderr, "Error: --allowed-tools-file must be a JSON array of strings.")
		return 2
	}
	for _, s := range out {
		if strings.Contains(s, "\n") {
			fmt.Fprintln(stderr, "Error: tool entries must not contain newlines.")
			return 2
		}
	}
	for _, s := range out {
		fmt.Fprintln(stdout, s)
	}
	return 0
}

// orderedObject is a JSON object that keeps its key order and each value's own text, so a settings edit
// changes only the list it means to (t-f01d: never disturb a user's other keys).
type orderedObject struct {
	keys []string
	vals map[string]json.RawMessage
}

func parseOrderedObject(raw []byte) (*orderedObject, bool) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return nil, false
	}
	o := &orderedObject{vals: map[string]json.RawMessage{}}
	for dec.More() {
		t, err := dec.Token()
		k, isKey := t.(string)
		if err != nil || !isKey {
			return nil, false
		}
		var v json.RawMessage
		if err := dec.Decode(&v); err != nil {
			return nil, false
		}
		if _, dup := o.vals[k]; !dup { // a repeated key keeps its first place and its last value, as Python's json does
			o.keys = append(o.keys, k)
		}
		o.vals[k] = v
	}
	if t, err := dec.Token(); err != nil || t != json.Delim('}') {
		return nil, false
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, false
	}
	return o, true
}

func (o *orderedObject) set(k string, v json.RawMessage) {
	if _, ok := o.vals[k]; !ok {
		o.keys = append(o.keys, k)
	}
	o.vals[k] = v
}

func (o *orderedObject) del(k string) {
	if _, ok := o.vals[k]; !ok {
		return
	}
	delete(o.vals, k)
	for i, key := range o.keys {
		if key == k {
			o.keys = append(o.keys[:i], o.keys[i+1:]...)
			break
		}
	}
}

func (o *orderedObject) marshal() json.RawMessage {
	var b bytes.Buffer
	b.WriteByte('{')
	for i, k := range o.keys {
		if i > 0 {
			b.WriteByte(',')
		}
		kb, _ := marshalNoEscape(k)
		b.Write(kb)
		b.WriteByte(':')
		b.Write(o.vals[k])
	}
	b.WriteByte('}')
	return b.Bytes()
}

func marshalNoEscape(v any) ([]byte, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimRight(b.Bytes(), "\n"), nil
}

var errSettingsInvalid = errors.New("not a JSON object with an object `permissions` and a list there (left as is)")

// editSettings reads or edits permissions.<key> in a Claude Code settings file and returns the one word
// tools/skills/prompts.sh reads: present | absent (status), ok (add, remove) or invalid. An invalid or
// symlinked file is never written; a write is a temp file renamed over the original, keeping its mode.
func editSettings(mode, path, key string, rules []string) (string, error) {
	if mode != "status" && mode != "add" && mode != "remove" {
		return "", fmt.Errorf("mode must be status, add or remove, not %q", mode)
	}
	if key != "allow" && key != "deny" && key != "additionalDirectories" { // t-5d4e: canon's skills folder as a working directory
		return "", fmt.Errorf("list must be allow, deny or additionalDirectories, not %q", key)
	}
	none := map[string]string{"status": "absent", "add": "", "remove": "ok"}[mode]
	perm := os.FileMode(0o644)
	root := &orderedObject{vals: map[string]json.RawMessage{}}
	st, err := os.Lstat(path)
	switch {
	case err == nil && st.Mode()&os.ModeSymlink != 0:
		return "invalid", fmt.Errorf("%s is a symbolic link: edit the file it points to by hand", path)
	case err == nil && !st.Mode().IsRegular():
		return "invalid", fmt.Errorf("%s is not a regular file", path)
	case err == nil:
		perm = st.Mode().Perm()
		raw, rerr := os.ReadFile(path)
		if rerr != nil {
			return "", rerr
		}
		raw = bytes.TrimPrefix(raw, []byte("\xef\xbb\xbf")) // Windows PowerShell 5.1 writes a BOM; the JSON is still good
		o, ok := parseOrderedObject(raw)
		if !ok {
			return "invalid", errSettingsInvalid
		}
		root = o
	case errors.Is(err, os.ErrNotExist):
		if none != "" {
			return none, nil
		}
	default:
		return "", err
	}

	perms := &orderedObject{vals: map[string]json.RawMessage{}}
	if raw, ok := root.vals["permissions"]; ok {
		o, ok := parseOrderedObject(raw)
		if !ok {
			return "invalid", errSettingsInvalid
		}
		perms = o
	} else if none != "" {
		return none, nil
	}
	var list []json.RawMessage
	if raw, ok := perms.vals[key]; ok {
		if err := json.Unmarshal(raw, &list); err != nil || bytes.HasPrefix(bytes.TrimSpace(raw), []byte("null")) {
			return "invalid", errSettingsInvalid
		}
	}
	has := func(rule string) bool {
		for _, item := range list {
			var s string
			if json.Unmarshal(item, &s) == nil && s == rule {
				return true
			}
		}
		return false
	}

	switch mode {
	case "status":
		for _, r := range rules {
			if !has(r) {
				return "absent", nil
			}
		}
		return "present", nil
	case "add":
		for _, r := range rules {
			if !has(r) {
				b, _ := marshalNoEscape(r)
				list = append(list, b)
			}
		}
	case "remove":
		kept := list[:0:0]
		for _, item := range list {
			var s string
			if json.Unmarshal(item, &s) == nil && contains(rules, s) {
				continue
			}
			kept = append(kept, item)
		}
		list = kept
	}

	if mode == "remove" && len(list) == 0 {
		perms.del(key)
		if len(perms.keys) == 0 {
			root.del("permissions")
		} else {
			root.set("permissions", perms.marshal())
		}
	} else {
		perms.set(key, rawList(list))
		root.set("permissions", perms.marshal())
	}
	var out bytes.Buffer
	if err := json.Indent(&out, root.marshal(), "", "  "); err != nil {
		return "", err
	}
	out.WriteByte('\n')
	if err := writeFileAtomic(path, out.Bytes(), perm); err != nil {
		return "", err
	}
	return "ok", nil
}

// rawList joins items into a JSON array as written: json.Marshal would rewrite & < > inside them as \u0026….
func rawList(items []json.RawMessage) json.RawMessage {
	var b bytes.Buffer
	b.WriteByte('[')
	for i, item := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		b.Write(item)
	}
	b.WriteByte(']')
	return b.Bytes()
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

// writeFileAtomic writes data beside path and renames it over path, so a crash never leaves half a file.
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), "."+filepath.Base(path)+".*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	_, werr := tmp.Write(data)
	cerr := tmp.Close()
	if werr == nil {
		werr = cerr
	}
	if werr == nil {
		werr = os.Chmod(name, perm)
	}
	if werr == nil {
		werr = os.Rename(name, path)
	}
	if werr != nil {
		os.Remove(name)
	}
	return werr
}

// skillCheckCLI is the command-line Skill Eval check (it was the Python tools/skill-check): the same checks
// the board's /api/skill-eval/check runs, printed as {"skill", "checks"}. Exit 0 = no fail, 1 = a fail,
// 2 = bad usage, not a folder, or a folder inside canon (canon's own skills are checked internally).
func skillCheckCLI(args []string, stdout, stderr io.Writer) int {
	if len(args) != 1 || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprintln(stderr, "skill-check — free, deterministic checks on a skill folder (no model calls).\n\nUsage: sprint-check skill-check <skill-dir>")
		return 2
	}
	p, err := filepath.Abs(args[0])
	if err == nil {
		p, err = filepath.EvalSymlinks(p)
	}
	if st, serr := os.Stat(p); err != nil || serr != nil || !st.IsDir() {
		fmt.Fprintf(stderr, "skill-check: %s is not a directory\n", args[0])
		return 2
	}
	canon := cliCanonRoot()
	if canon == "" || common.SamePath(p, canon) || strictlyInside(p, canon) {
		fmt.Fprintln(stderr, "skill-check: refusing a path inside the canon repo — its skills are checked internally")
		return 2
	}
	checks := append(skillStage1(p), skillStage2(p)...)
	enc := json.NewEncoder(stdout)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	enc.Encode(struct {
		Skill  string          `json:"skill"`
		Checks []skillCheckRow `json:"checks"`
	}{filepath.Base(p), checks})
	for _, c := range checks {
		if c.Status == "fail" {
			return 1
		}
	}
	return 0
}

// cliCanonRoot finds canon's root without a running board: beside the binary (tools/canon-go-bin/ or
// tools/), else the project the current directory is in. "" (refuse) when neither is canon.
func cliCanonRoot() string {
	var candidates []string
	if exe, err := os.Executable(); err == nil {
		candidates = append(candidates, filepath.Dir(installToolsDir(exe)))
	}
	if wd, err := os.Getwd(); err == nil {
		candidates = append(candidates, findProjectRoot(wd))
	}
	for _, c := range candidates {
		if isCanonRoot(c) {
			return resolvedOrAbs(c)
		}
	}
	return ""
}

// isCanonRoot: canon's own checkout or install, marked by tools/src-key.sh (t-8020's release-key owner).
func isCanonRoot(dir string) bool { return isRegularFile(filepath.Join(dir, "tools", "src-key.sh")) }

// emitEventCLI is the shell tools' event writer: `event <kind> --project <dir> --source <name> [--actor user|agent|system]
// key=value...` (t-7c89: --actor, for a record canon itself makes). A bad argument is noted in events/emit-errors.log like any other failure; nothing is printed.
func emitEventCLI(args []string) {
	home := events.Home()
	if len(args) == 0 {
		events.Emit(home, "", "", "", nil) // notes the missing kind
		return
	}
	kind, project, source, actor := args[0], "", "", ""
	data := map[string]string{}
	for i := 1; i < len(args); i++ {
		switch a := args[i]; {
		case (a == "--project" || a == "--source" || a == "--actor") && i+1 < len(args):
			switch a {
			case "--project":
				project = args[i+1]
			case "--source":
				source = args[i+1]
			default:
				actor = args[i+1]
			}
			i++
		case strings.Contains(a, "="):
			k, v, _ := strings.Cut(a, "=")
			data[k] = v
		default:
			data[a] = "" // an argument that is not key=value is an unknown field: refused by the schema
		}
	}
	events.EmitActor(home, kind, source, actor, project, data)
}

// transcriptReport prints a gate's report from the harness's own transcript of the subagent (t-ff14), so a read-only
// fallback gate's report reaches its file without the main session retyping it (`sprint relay-report`). The report is the
// agent's last SubagentHandback message, else its last assistant text, from the first line that starts with prefix
// (`evaluator-run-id:` or `# Review Notes`) to the end. Exit 1, printing nothing, when no such text exists.
func transcriptReport(path, prefix string, stdout, stderr io.Writer) int {
	f, err := os.Open(path)
	if err != nil {
		fmt.Fprintln(stderr, "sprint-check transcript-report:", err)
		return 1
	}
	defer f.Close()
	var handback, text string
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 1<<20), 64<<20) // a transcript line holds whole tool results
	for sc.Scan() {
		var line struct {
			Type    string `json:"type"`
			Message struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &line) != nil || line.Type != "assistant" {
			continue
		}
		var parts []struct {
			Type  string `json:"type"`
			Text  string `json:"text"`
			Name  string `json:"name"`
			Input struct {
				Message string `json:"message"`
			} `json:"input"`
		}
		if json.Unmarshal(line.Message.Content, &parts) != nil {
			continue
		}
		for _, p := range parts {
			switch {
			case p.Type == "tool_use" && p.Name == "SubagentHandback" && p.Input.Message != "":
				handback = p.Input.Message
			case p.Type == "text" && p.Text != "":
				text = p.Text
			}
		}
	}
	if err := sc.Err(); err != nil {
		fmt.Fprintln(stderr, "sprint-check transcript-report:", err)
		return 1
	}
	for _, msg := range []string{handback, text} {
		if i := reportStart(msg, prefix); i >= 0 {
			fmt.Fprint(stdout, strings.TrimRight(msg[i:], "\n")+"\n")
			return 0
		}
	}
	return 1
}

// reportStart is the offset of the first line of msg that starts with prefix, or -1.
func reportStart(msg, prefix string) int {
	for i := 0; i < len(msg); {
		if strings.HasPrefix(msg[i:], prefix) {
			return i
		}
		j := strings.IndexByte(msg[i:], '\n')
		if j < 0 {
			return -1
		}
		i += j + 1
	}
	return -1
}

// sessionsTableCLI reads a /api/v1/sessions body from stdin and prints cockpitSessionsText: the one table formatter, so `canon`
// needs no JSON parsing in bash. Exit 1 and nothing on stdout when the input is not that body.
func sessionsTableCLI(stdin io.Reader, stdout, stderr io.Writer) int {
	var body struct {
		Sessions []map[string]any `json:"sessions"`
	}
	if err := json.NewDecoder(io.LimitReader(stdin, 8<<20)).Decode(&body); err != nil || body.Sessions == nil {
		fmt.Fprintln(stderr, "canon-go sessions-table: stdin is not a /api/v1/sessions body")
		return 1
	}
	for _, row := range body.Sessions {
		if row == nil { // a null row is not a session
			fmt.Fprintln(stderr, "canon-go sessions-table: stdin is not a /api/v1/sessions body")
			return 1
		}
	}
	fmt.Fprint(stdout, cockpitSessionsText(body.Sessions))
	return 0
}

// validateCLI prints one line per artifact finding and exits 1, `artifacts: ok (<n> files)` and 0, or the read error and 2 (t-c2de).
func validateCLI(args []string, stdout, stderr io.Writer) int {
	if len(args) != 1 || strings.HasPrefix(args[0], "-") {
		fmt.Fprintln(stderr, "usage: canon-go validate <ticket dir | artifact file>")
		return 2
	}
	fs, n, err := artifact.Validate(args[0])
	if err != nil {
		fmt.Fprintln(stderr, "validate:", err)
		return 2
	}
	for _, f := range fs {
		fmt.Fprintln(stdout, f)
	}
	if len(fs) > 0 {
		return 1
	}
	fmt.Fprintf(stdout, "artifacts: ok (%d files)\n", n)
	return 0
}
