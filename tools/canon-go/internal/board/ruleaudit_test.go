package board

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// t-8bf0: `canon-go rule-audit`. Prod paths: `sprint complete`'s `rule-audit --ticket <id> --record` (the rule.deviation events and the
// `rule-audit: <N> <tokens>` line the close's advice line reads) and `canon-go rule-audit` (the table). The close's shell side is
// tests/sprint-door.sh.

const raSkill300 = "2. **Under 300 lines (default threshold, adjustable):** just `Read` it directly.\n"

// raUse is an assistant line with one tool_use; input is its JSON object.
func raUse(ts, id, name, input string) string {
	return fmt.Sprintf(`{"type":"assistant","message":{"model":"m","id":"msg_%s","role":"assistant","content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]},"timestamp":"2026-10-01T%s.000Z","cwd":"CWD"}`,
		id, id, name, input, ts)
}

// raRes is a Read's result line for a whole file of n lines ending in a newline (content "x\n" per line: n/2 tokens); Claude Code's
// totalLines counts the empty line after the last newline.
func raRes(ts, id string, n int) string {
	c, _ := json.Marshal(strings.Repeat("x\n", n))
	return fmt.Sprintf(`{"type":"user","message":{"role":"user","content":[{"tool_use_id":"%s","type":"tool_result","content":"..."}]},"toolUseResult":{"type":"text","file":{"filePath":"f","content":%s,"numLines":%d,"startLine":1,"totalLines":%d}},"timestamp":"2026-10-01T%s.000Z","cwd":"CWD"}`,
		id, c, n+1, n+1, ts)
}

// read is a Read tool_use and its result of an n-line file; extra is more input (`,"offset":10`).
func raReadPair(ts, id, file string, n int, extra string) []string {
	return []string{raUse(ts, id, "Read", `{"file_path":"`+file+`"`+extra+`}`), raRes(ts, id, n)}
}

func (f *tsFix) skill(body string) string {
	p := filepath.Join(filepath.Dir(f.root), "SKILL.md")
	f.write(p, body)
	return p
}

func (f *tsFix) audit(args ...string) (string, string, int) {
	f.t.Helper()
	var out, errb bytes.Buffer
	rc := ruleAuditCLI(append([]string{"--project", f.root}, args...), &out, &errb)
	return out.String(), errb.String(), rc
}

// deviations: the rule.deviation events written, as field maps.
func (f *tsFix) deviations() []map[string]string {
	f.t.Helper()
	var got []map[string]string
	b, _ := os.ReadFile(filepath.Join(f.home, "events", "2026-10-05.jsonl"))
	for _, l := range strings.Split(string(b), "\n") {
		if rawField(l, "kind") != "rule.deviation" {
			continue
		}
		var e struct{ Data map[string]string }
		if err := json.Unmarshal([]byte(l), &e); err != nil {
			f.t.Fatal(err)
		}
		got = append(got, e.Data)
	}
	return got
}

// The fixture sprint t-aaaa, 10:00 to 11:00: four deviations (a.go 400 lines, f.go exactly 300, j.go edited only before its read, the
// sonnet subagent's h.go), and none
// for b.go (299 lines), c.go (offset), n.go (limit), o.go and q.ipynb (a later MultiEdit, NotebookEdit), d.go (edited later in main), e.go (a subagent edits it later), g.go (before the sprint), i.go
// and l.go (haiku runs, by alias or full id: bulk-read's own dispatch); the spill file (Claude Code's saved tool output, 400 lines) is counted apart.
func raFixture(t *testing.T) (*tsFix, string) {
	f := newTSFix(t)
	f.events("t-aaaa", "10:00:00", "", "11:00:00")
	f.events("t-zzzz", "11:30:00", "", "11:45:00") // a later sprint: its Edit of a.go does not excuse t-aaaa's read
	var m []string
	m = append(m, raReadPair("09:00:00", "toolu_g", "/p/g.go", 400, "")...)
	m = append(m, raUse("10:00:30", "toolu_je", "Edit", `{"file_path":"/p/j.go","old_string":"x","new_string":"y"}`))
	m = append(m, raReadPair("10:01:00", "toolu_a", "/p/a.go", 400, "")...)
	m = append(m, raReadPair("10:02:00", "toolu_b", "/p/b.go", 299, "")...)
	m = append(m, raReadPair("10:03:00", "toolu_c", "/p/c.go", 400, `,"offset":10`)...)
	m = append(m, raReadPair("10:04:00", "toolu_d", "/p/d.go", 300, "")...)
	m = append(m, raReadPair("10:05:00", "toolu_e", "/p/e.go", 300, "")...)
	m = append(m, raReadPair("10:06:00", "toolu_f", "/p/f.go", 300, "")...)
	m = append(m, raReadPair("10:06:45", "toolu_k", filepath.Join(claudeDir(f.root, f.cfg), "s1", "tool-results", "b1.txt"), 400, "")...)
	m = append(m, raReadPair("10:06:30", "toolu_j", "/p/j.go", 300, "")...)
	m = append(m, raUse("10:07:00", "toolu_de", "Edit", `{"file_path":"/p/d.go","old_string":"x","new_string":"y"}`))
	m = append(m, raReadPair("10:06:40", "toolu_n", "/p/n.go", 400, `,"limit":50`)...)
	m = append(m, raReadPair("10:06:50", "toolu_o", "/p/o.go", 300, "")...)
	m = append(m, raReadPair("10:06:55", "toolu_q", "/p/q.ipynb", 300, "")...)
	m = append(m, raUse("10:07:10", "toolu_oe", "MultiEdit", `{"file_path":"/p/o.go","edits":[]}`))
	m = append(m, raUse("10:07:20", "toolu_qe", "NotebookEdit", `{"notebook_path":"/p/q.ipynb","new_source":"y"}`))
	m = append(m, raReadPair("11:10:00", "toolu_m", "/p/m.go", 400, "")...) // after the sprint's end, in no window
	m = append(m, raUse("11:40:00", "toolu_ae", "Edit", `{"file_path":"/p/a.go","old_string":"x","new_string":"y"}`))
	f.main("s1", m...)
	f.main("s2", raReadPair("10:01:00", "toolu_a", "/p/a.go", 400, "")...) // a resumed session's copy of the same call: counted once
	sub := append(raReadPair("10:08:00", "toolu_h", "/p/h.go", 300, ""),
		raUse("10:09:00", "toolu_ee", "Write", `{"file_path":"/p/e.go","content":"y"}`))
	f.sub("a1", "general-purpose", "explore", sub...)
	f.write(filepath.Join(claudeDir(f.root, f.cfg), "s1", "subagents", "agent-a1.meta.json"), `{"agentType":"general-purpose","model":"sonnet"}`)
	f.sub("a2", "", "", raReadPair("10:10:00", "toolu_i", "/p/i.go", 300, "")...)
	f.write(filepath.Join(claudeDir(f.root, f.cfg), "s1", "subagents", "agent-a2.meta.json"), `{"agentType":"general-purpose","model":"haiku"}`)
	f.sub("a3", "", "", raReadPair("10:10:30", "toolu_l", "/p/l.go", 300, "")...) // the model's full id: still the Light tier
	f.write(filepath.Join(claudeDir(f.root, f.cfg), "s1", "subagents", "agent-a3.meta.json"), `{"agentType":"Explore","model":"claude-haiku-5-5"}`)
	return f, f.skill(raSkill300)
}

// Protects `sprint complete`'s rule.deviation record: which reads are misses, and the five fields each event carries.
func TestRuleAuditRecordsDeviations(t *testing.T) {
	f, skill := raFixture(t)
	out, errs, rc := f.audit("--ticket", "t-aaaa", "--record", "--skill", skill)
	if rc != 0 || out != "rule-audit: 4 650\n" { // a.go 200 + f.go, j.go, h.go 150 tokens each
		t.Fatalf("rc %d out %q err %q", rc, out, errs)
	}
	got := f.deviations()
	if len(got) != 4 {
		t.Fatalf("events: %v", got)
	}
	files := ""
	for _, d := range got {
		if len(d) != 5 || d["ticket"] != "t-aaaa" || d["rule"] != "bulk-read" || !strings.HasPrefix(d["tool_use"], "toolu_") {
			t.Errorf("event fields: %v", d)
		}
		files += d["file"] + ":" + d["lines"] + " "
	}
	if files != "/p/a.go:400 /p/f.go:300 /p/j.go:300 /p/h.go:300 " {
		t.Errorf("deviations %q", files)
	}
	// a re-run close writes none twice
	if out, _, _ := f.audit("--ticket", "t-aaaa", "--record", "--skill", skill); out != "rule-audit: 4 650\n" || len(f.deviations()) != 4 {
		t.Errorf("second record: %q, %d events", out, len(f.deviations()))
	}
}

// Protects `canon-go rule-audit`'s table: Read calls, reads of big files, big whole reads and their tokens, deviations and theirs;
// --last 1 shows only the later of two closed sprints.
func TestRuleAuditTableAndLast(t *testing.T) {
	f, skill := raFixture(t)
	out, _, rc := f.audit("--ticket", "t-aaaa", "--skill", skill)
	// reads in the window: a..f, j, k, n, o, q, h, i, l = 14; at or over 300 lines: all but b = 13; whole: a d e f j k o q h i l = 11,
	// 200*2+150*9 = 1750 tokens; spill: k, 200
	row := fmt.Sprintf("%-10s %6d %10d %10d %9s %7d %9s %8d %9s %10d %9s", "t-aaaa", 14, 13, 11, tsH(1750), 1, "200", 0, "0", 4, "650")
	if rc != 0 || !strings.Contains(out, row) || !strings.Contains(out, "t-aaaa  read  /p/a.go  400 lines  ~200 tokens") {
		t.Fatalf("table:\n%s\nwant row %q", out, row)
	}
	f.events("t-bbbb", "12:00:00", "", "13:00:00")
	out, _, _ = f.audit("--last", "1", "--skill", skill)
	if strings.Contains(out, "t-aaaa") || !strings.Contains(out, "t-bbbb     no transcript") {
		t.Errorf("--last 1:\n%s", out)
	}
	if out, _, _ = f.audit("--last", "3", "--skill", skill); !strings.Contains(out, row) || !strings.Contains(out, "t-bbbb") {
		t.Errorf("--last 3:\n%s", out)
	}
}

// Protects the one-owner rule: the threshold is bulk-read's SKILL.md's own number.
func TestRuleAuditThresholdFromSkill(t *testing.T) {
	real := filepath.Join("..", "..", "..", "..", "skills", "bulk-read", "SKILL.md")
	b, err := os.ReadFile(real)
	if err != nil {
		t.Fatal(err)
	}
	want := 0
	for _, l := range strings.Split(string(b), "\n") {
		if i := strings.Index(l, "**Under "); i >= 0 && strings.Contains(l, "(default threshold") {
			fmt.Sscanf(l[i:], "**Under %d lines", &want)
		}
	}
	if n, err := raThreshold(real); err != nil || n != want || want == 0 {
		t.Fatalf("real SKILL.md: %d %v, its line says %d", n, err, want)
	}
	f, _ := raFixture(t)
	s500 := f.skill(strings.Replace(raSkill300, "300", "500", 1))
	if out, _, _ := f.audit("--ticket", "t-aaaa", "--record", "--skill", s500); out != "rule-audit: 0 0\n" {
		t.Errorf("threshold 500: %q", out)
	}
	bad := f.skill("2. **Under some lines:** read it.\n")
	if out, errs, rc := f.audit("--ticket", "t-aaaa", "--record", "--skill", bad); rc != 1 || out != "" || !strings.Contains(errs, "no `**Under N lines (default threshold` line") {
		t.Errorf("no threshold line: rc %d out %q err %q", rc, out, errs)
	}
	if len(f.deviations()) != 0 {
		t.Errorf("events written: %v", f.deviations())
	}
}

// Protects the close's fail-open: no transcript records nothing and says 0 0; a missing SKILL.md exits 1 and records nothing.
func TestRuleAuditFailsOpen(t *testing.T) {
	f := newTSFix(t)
	f.events("t-aaaa", "10:00:00", "", "11:00:00")
	skill := f.skill(raSkill300)
	if out, _, rc := f.audit("--ticket", "t-aaaa", "--record", "--skill", skill); rc != 0 || out != "rule-audit: 0 0\n" {
		t.Errorf("no transcript: rc %d %q", rc, out)
	}
	if out, _, rc := f.audit("--ticket", "t-aaaa", "--record", "--skill", skill+".gone"); rc != 1 || out != "" {
		t.Errorf("missing SKILL.md: rc %d %q", rc, out)
	}
	if len(f.deviations()) != 0 {
		t.Errorf("events written: %v", f.deviations())
	}
}

// Protects `canon api schema`: the kind is listed with its five fields.
func TestRuleAuditKindInSchema(t *testing.T) {
	var out, errb bytes.Buffer
	if rc := apiCLI([]string{"schema", "--json"}, &out, &errb); rc != 0 {
		t.Fatal(errb.String())
	}
	var s struct {
		Events struct {
			Kinds map[string][]struct{ Name string } `json:"kinds"`
		} `json:"events"`
	}
	json.Unmarshal(out.Bytes(), &s)
	var names []string
	for _, fi := range s.Events.Kinds["rule.deviation"] {
		names = append(names, fi.Name)
	}
	if strings.Join(names, " ") != "ticket rule file lines tool_use" {
		t.Errorf("rule.deviation fields: %v", names)
	}
}

// raBash is a Bash tool_use of cmd and its result whose tool_result content is out (stdout carries the same text).
func raBash(ts, id, cmd, out string) []string {
	in, _ := json.Marshal(map[string]string{"command": cmd, "description": "d"})
	c, _ := json.Marshal(out)
	return []string{raUse(ts, id, "Bash", string(in)),
		fmt.Sprintf(`{"type":"user","message":{"role":"user","content":[{"tool_use_id":"%s","type":"tool_result","content":%s,"is_error":false}]},"toolUseResult":{"stdout":%s,"stderr":"","interrupted":false,"isImage":false},"timestamp":"2026-10-01T%s.000Z","cwd":"CWD"}`,
			id, c, c, ts)}
}

// t-8b11: the fixture sprint t-bbbb, 10:00 to 11:00. Bash deviations: x.go (400 lines), e3.go (exactly 300, no final newline: 149
// tokens), hd.go (`head -n 400`, array content), notes.md (under Claude's projects dir, not tool-results/), sd.go (`sed -n '1,400p' f | head`); and r.go, a Read deviation. Bash big but excused:
// ed.go (Edited later), hk.go (a haiku run), rel.go (relative, Edited by its absolute path). None for: 299 lines, a persisted output
// whose preview is short (stdout 400), a failed Read, `cat $F`, `cat *.go`, grep, two operands, a spill file, a reader after &&.
func raBashFixture(t *testing.T) (*tsFix, string) {
	f := newTSFix(t)
	f.events("t-bbbb", "10:00:00", "", "11:00:00")
	n := func(k int) string { return strings.Repeat("x\n", k) }
	spill := filepath.Join(claudeDir(f.root, f.cfg), "s1", "tool-results", "b1.txt")
	var m []string
	m = append(m, raBash("10:01:00", "toolu_b1", "cat /p/x.go", n(400))...)
	m = append(m, raBash("10:02:00", "toolu_b2", "cat /p/e3.go", n(299)+"x")...)
	m = append(m, raBash("10:03:00", "toolu_b3", "cat /p/u.go", n(299))...)
	pv := raBash("10:04:00", "toolu_b4", "cat /p/big.log", "<persisted-output>\nOutput too large (20KB). Full output saved to: /x/tool-results/b4.txt\n\nPreview (first 2KB):\nx\nx\n</persisted-output>")
	stdout, _ := json.Marshal(n(400))
	pv[1] = strings.Replace(pv[1], `"toolUseResult":{"stdout":"\u003cpersisted`, `"toolUseResult":{"stdout":`+string(stdout)+`,"x":"\u003cpersisted`, 1)
	if !strings.Contains(pv[1], `"stdout":"x\nx\n`) {
		t.Fatal("the persisted fixture's stdout was not replaced")
	}
	m = append(m, pv...)
	m = append(m, raBash("10:05:00", "toolu_b5", "cat $F", n(400))...)
	m = append(m, raBash("10:06:00", "toolu_b6", "cat *.go", n(400))...)
	hd := raBash("10:07:00", "toolu_b7", "head -n 400 /p/hd.go", n(400))
	c, _ := json.Marshal(n(400))
	hd[1] = strings.Replace(hd[1], `"content":`+string(c)+`,"is_error"`, `"content":[{"type":"text","text":`+string(c)+`}],"is_error"`, 1)
	m = append(m, hd...)
	m = append(m, raBash("10:08:00", "toolu_b8", "cat /p/ed.go", n(400))...)
	m = append(m, raUse("10:08:30", "toolu_b8e", "Edit", `{"file_path":"/p/ed.go","old_string":"x","new_string":"y"}`))
	m = append(m, raBash("10:09:00", "toolu_b9", "grep -n foo /p/gr.go", n(400))...)
	m = append(m, raBash("10:10:00", "toolu_b10", "cat /p/a /p/b", n(400))...)
	m = append(m, raBash("10:11:00", "toolu_b11", "cat "+spill, n(400))...)
	notes := filepath.Join(claudeDir(f.root, f.cfg), "s1", "notes.md") // under the projects dir, not a spill
	m = append(m, raBash("10:11:30", "toolu_b11n", "cat "+notes, n(400))...)
	m = append(m, raBash("10:12:00", "toolu_b12", "cat rel.go", n(400))...)
	m = append(m, raUse("10:12:30", "toolu_b12e", "Write", `{"file_path":"`+filepath.Join(f.root, "rel.go")+`","content":"y"}`))
	m = append(m, raBash("10:13:00", "toolu_b13", "sed -n '1,400p' /p/sd.go | head", n(400))...)
	m = append(m, raBash("10:14:00", "toolu_b14", "cd /p && cat /p/and.go", n(400))...)
	m = append(m, raReadPair("10:15:00", "toolu_r", "/p/r.go", 400, "")...)
	m = append(m, raUse("10:16:00", "toolu_rx", "Read", `{"file_path":"/p/gone.go"}`), // a failed Read: its result has no file
		`{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_rx","type":"tool_result","content":"File does not exist.","is_error":true}]},"toolUseResult":"Error: File does not exist.","timestamp":"2026-10-01T10:16:00.000Z","cwd":"CWD"}`)
	f.main("s1", m...)
	f.sub("a2", "", "", raBash("10:20:00", "toolu_hk", "cat /p/hk.go", n(400))...)
	f.write(filepath.Join(claudeDir(f.root, f.cfg), "s1", "subagents", "agent-a2.meta.json"), `{"agentType":"general-purpose","model":"haiku"}`)
	return f, f.skill(raSkill300)
}

// Protects `sprint complete`'s record for bulk-read-bash: which Bash reads are misses, the five fields, once per tool_use, and the
// printed N and tokens counting both rules.
func TestRuleAuditBashRecords(t *testing.T) {
	f, skill := raBashFixture(t)
	out, errs, rc := f.audit("--ticket", "t-bbbb", "--record", "--skill", skill)
	if rc != 0 || out != "rule-audit: 6 1149\n" { // x, hd, notes, sd, r 200 each + e3 149
		t.Fatalf("rc %d out %q err %q", rc, out, errs)
	}
	got := f.deviations()
	files := ""
	for _, d := range got {
		if len(d) != 5 || d["ticket"] != "t-bbbb" || !strings.HasPrefix(d["tool_use"], "toolu_") {
			t.Errorf("event fields: %v", d)
		}
		files += d["rule"] + " " + d["file"] + ":" + d["lines"] + " "
	}
	notes := filepath.Join(claudeDir(f.root, f.cfg), "s1", "notes.md")
	want := "bulk-read-bash /p/x.go:400 bulk-read-bash /p/e3.go:300 bulk-read-bash /p/hd.go:400 bulk-read-bash " + notes + ":400 bulk-read-bash /p/sd.go:400 bulk-read /p/r.go:400 "
	if files != want {
		t.Errorf("deviations\n got %q\nwant %q", files, want)
	}
	if out, _, _ := f.audit("--ticket", "t-bbbb", "--record", "--skill", skill); out != "rule-audit: 6 1149\n" || len(f.deviations()) != 6 {
		t.Errorf("second record: %q, %d events", out, len(f.deviations()))
	}
}

// Protects `canon-go rule-audit`'s table: the bash big column and its tokens (before the edit and haiku excuses), deviations of both
// rules, each listed with its rule.
func TestRuleAuditBashTable(t *testing.T) {
	f, skill := raBashFixture(t)
	out, _, rc := f.audit("--ticket", "t-bbbb", "--skill", skill)
	// bash big: x e3 hd ed notes rel sd hk = 8, 7*200+149 = 1549 tokens
	row := fmt.Sprintf("%-10s %6d %10d %10d %9s %7d %9s %8d %9s %10d %9s", "t-bbbb", 2, 1, 1, "200", 0, "0", 8, tsH(1549), 6, tsH(1149))
	head := fmt.Sprintf("%-10s %6s %10s %10s %9s %7s %9s %8s %9s %10s %9s", "ticket", "reads", "big reads", "big whole", "~tokens", "spill", "~tokens", "bash big", "~tokens", "deviations", "~tokens")
	if !strings.Contains(out, "Rule audit: bulk-read (whole-file Read, or a Bash cat/head/tail/sed/awk/nl/less/more of one file, of 300+ lines") ||
		!strings.Contains(out, "bash big: Bash reads with 300+ output lines.") || !strings.Contains(out, head) {
		t.Errorf("header:\n%s", out)
	}
	if rc != 0 || !strings.Contains(out, row) || !strings.Contains(out, "t-bbbb  bash  /p/x.go  400 lines  ~200 tokens") ||
		!strings.Contains(out, "t-bbbb  read  /p/r.go  400 lines  ~200 tokens") {
		t.Fatalf("table:\n%s\nwant row %q", out, row)
	}
}

// Protects the Bash read classifier's quoting and option rules beyond the fixture's cases.
func TestRuleAuditBashFile(t *testing.T) {
	for cmd, want := range map[string]string{
		`sed -e 's/a/b/' /p/s.go`: "/p/s.go",
		`awk '{print}' /p/w.go`:   "/p/w.go",
		`cat -n "/p/a b.go"`:      "/p/a b.go",
		`tail -c 9 /p/t.go`:       "/p/t.go",
		`cat /p/x.go; ls`:         "/p/x.go",
		`cat /p/x.go || true`:     "/p/x.go",
		`cat /p/x.go && ls`:       "/p/x.go",
		`wc -l /p/x.go`:           "",
		` cat /p/x.go`:            "/p/x.go",
		``:                        "",
		`nl /p/x.go`:              "/p/x.go",
		`less /p/x.go`:            "/p/x.go",
		`more /p/x.go`:            "/p/x.go",
		`head -q /p/x.go`:         "/p/x.go",
		`sed -e 1d -e 2d /p/s.go`: "/p/s.go",
		`sed -f a -f b /p/s.go`:   "/p/s.go",
		`awk -f a -f b /p/w.go`:   "/p/w.go",
		`awk -e a -e b /p/w.go`:   "/p/w.go",
		`cat a\b.go`:              "",
		`cat "a\b.go"`:            "",
		`cat -e /p/x.go`:          "/p/x.go",
		`cat '' /p/x.go`:          "",
		`cat /p/x.go 2>/dev/null`: "",
		`sed -n '1,$p' /p/s.go`:   "",
		`sed -n '1,40p'`:          "",
		`/bin/cat /p/x.go`:        "",
		`cat 'unclosed /p/x.go`:   "",
	} {
		if got := raBashFile(cmd, "/cwd"); got != want {
			t.Errorf("%s: %q, want %q", cmd, got, want)
		}
	}
}
