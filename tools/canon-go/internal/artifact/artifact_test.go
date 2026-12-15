package artifact

// Protects `sprint validate` and pre-gate's `artifacts` field (t-c2de): every rule accepts its well-formed line and
// names its broken one, prose is never checked, and no input panics.

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const hex40 = "c7eb956c55f08f95ea4bfdd5e336007b91e7d75c"
const hex64 = "43d7c9469079310e0bfe31799a0170730f74a7137ad6882ac29f3d4849b2148e"

// Well-formed artifacts in the shapes canon writes today (taken from t-ca0e's own files), with prose a reader skips.
var valid = map[string]string{
	"ticket.md":       "---\nid: t-abcd\nstatus: open\ncreated: 2026-11-24T00:00:00Z\ntype: feature\npriority: 1\neval_override: false\neval_fail_count: 0\ntags: [go, schema]\nrun_preset: economy\n---\n# A title\n\nstatus: a body line is prose\n",
	"acceptance.md":   "# Acceptance\n\nTicket: `t-abcd`\n\n## Criteria\n- [ ] one\n* [x] two\n  - [X] [manual] three\n\n## Test Plan\n- [ ] `go test ./...` (protects x)\n- [x] [manual] a person checks it\n\n## QA\n- [x] Tested locally\n\n## Wrapup Gates\n| Gate | Status | Notes |\n|---|---|---|\n| reviewer | ran | verdict: YES \\| ok (model: sonnet) |\n| mutation-test | skipped | no logic file changed |\n",
	"plan.md":         "# Plan\n\n## Sign-off\n**Tier**: Normal. | Risk: low | Gate model: haiku\n\n- [x] Plan approved — proceed to implementation\nApproved: sha256:" + hex64 + " 2026-11-24T22:40:44Z\nPipeline: sha256:1de8c9fc6b17 off=- wrapup=code-simplifier\n\n## Approach\nTier: a prose line outside Sign-off\nApproved: by the user\n```\n- [ ] Plan approved\n```\n",
	"eval-report.md":  "evaluator-run-id: 1795556751-20092\ngraded-head: " + hex40 + "\nModel: sonnet (Admin Evaluator default, claude)\n\npass: every criterion is proven\n\n```\nfail: a quoted log line\nevaluator-run-id: quoted\n```\n",
	"review-notes.md": "# Review\n\nAct On: none\n\n## Verdict\n\n**YES** — nothing to act on\n",
	"spec-review.md":  "# Spec check: t-abcd\n\nModel: sonnet\n\n## Verdict\nGAPS — two findings\n\n## Findings\n1. Plan — x: y. Fix: z.\n",
}

type refusal struct {
	file, old, new, rule string
	line                 int // 0: the line where `new` starts
}

var refusals = []refusal{
	{"ticket.md", "---\nid", "--\nid", "ticket.frontmatter", 1},
	{"ticket.md", "run_preset: economy\n---\n", "run_preset: economy\n", "ticket.frontmatter", 1},
	{"ticket.md", "status: open\n", "status: open\nstatus: closed\n", "ticket.key-duplicate", 4},
	{"ticket.md", "type: feature", "type:feature", "ticket.field-shape", 0},
	{"ticket.md", "id: t-abcd", "id: t-abce", "ticket.id", 0},
	{"ticket.md", "id: t-abcd", "id: ticket-1", "ticket.id", 0},
	{"ticket.md", "status: open", "status: done", "ticket.status", 0},
	{"ticket.md", "status: open\n", "", "ticket.status", 1},
	{"ticket.md", "type: feature", "type: feat", "ticket.type", 0},
	{"ticket.md", "priority: 1", "priority: p1", "ticket.priority", 0},
	{"ticket.md", "eval_override: false", "eval_override: yes", "ticket.flag", 0},
	{"ticket.md", "eval_fail_count: 0", "eval_fail_count: -1", "ticket.eval-fail-count", 0},
	{"acceptance.md", "## QA\n", "## Q A\n", "acceptance.section", 1},
	{"acceptance.md", "## QA\n", "## Criteria\n", "acceptance.section", 14},
	{"acceptance.md", "- [ ] `go test", "- [ ]`go test", "acceptance.box", 0},
	{"acceptance.md", "- [ ] one", "- [] one", "acceptance.box", 0},
	{"acceptance.md", "* [x] two", "* [y] two", "acceptance.box", 0},
	{"acceptance.md", "- [x] Tested locally", "- [x]", "acceptance.box", 15},
	{"acceptance.md", "| skipped | no logic", "| skip | no logic", "acceptance.wrapup-row", 0},
	{"acceptance.md", "| no logic file changed |", "| — |", "acceptance.wrapup-row", 0},
	{"acceptance.md", "| no logic file changed |", "| - |", "acceptance.wrapup-row", 0},
	{"acceptance.md", "| no logic file changed |", "|  |", "acceptance.wrapup-row", 0},
	{"acceptance.md", "| mutation-test | skipped | no logic file changed |", "| mutation-test | ran |", "acceptance.wrapup-row", 0},
	{"plan.md", "## Sign-off\n", "## Signoff\n", "plan.signoff", 1},
	{"plan.md", "**Tier**: Normal.", "Tier: trivial-adjacent", "plan.tier", 0},
	{"plan.md", "- [x] Plan approved", "tier: bugfix\n- [x] Plan approved", "plan.tier", 0},
	{"plan.md", "- [x] Plan approved", "- [v] Plan approved", "plan.approval-box", 0},
	{"plan.md", "- [x] Plan approved", "- Plan approved", "plan.approval-box", 1},
	{"plan.md", "\n## Approach", "- [ ] Plan approved\n\n## Approach", "plan.approval-box", 0},
	{"plan.md", "2026-11-24T22:40:44Z", "2026-11-24 22:40", "plan.approved-stamp", 7},
	{"plan.md", "Pipeline: sha256:1de8", "Pipeline: 1de8", "plan.pipeline-stamp", 0},
	{"eval-report.md", "1795556751-20092", "1795556751", "eval.run-id", 1},
	{"eval-report.md", "evaluator-run-id: 1795556751-20092\n", "", "eval.run-id", 1},
	{"eval-report.md", "\npass:", "\nevaluator-run-id: 1-2\npass:", "eval.run-id", 0},
	{"eval-report.md", "Model: sonnet (Admin Evaluator default, claude)", "Model:", "eval.model", 0},
	{"eval-report.md", "Model: sonnet", "Modl: sonnet", "eval.model", 1},
	{"eval-report.md", "graded-head: " + hex40 + "\nModel", "graded-head: c7eb956\nModel", "eval.graded-head", 0},
	{"eval-report.md", "Model: sonnet", "graded-head: " + strings.Repeat("a", 40) + "\nModel: sonnet", "eval.graded-head", 0},
	{"eval-report.md", "graded-head: " + hex40 + "\nModel", "Model", "eval.graded-head", 1},
	{"eval-report.md", "pass: every criterion is proven", "pass:", "eval.verdict", 0},
	{"eval-report.md", "pass: every", "PASS: every", "eval.verdict", 1},
	{"eval-report.md", "pass: every criterion is proven\n", "pass: every criterion is proven\nfail: and another\n", "eval.verdict", 6},
	{"review-notes.md", "**YES** — nothing to act on", "Maybe — later", "review.verdict", 0},
	{"review-notes.md", "## Verdict\n", "Verdict: YES\n", "review.verdict", 1},
	{"spec-review.md", "GAPS — two findings", "READY | GAPS — <one sentence>", "spec.verdict", 0},
	{"spec-review.md", "GAPS — two findings", "PASS — fine", "spec.verdict", 0},
	{"spec-review.md", "## Verdict\nGAPS — two findings\n", "## Verdict\n", "spec.verdict", 0},
	{"spec-review.md", "## Verdict\n", "Verdict: READY\n", "spec.verdict", 1},
}

func lineOf(text, needle string) int {
	i := strings.Index(text, needle)
	if i < 0 {
		return -1
	}
	return strings.Count(text[:i], "\n") + 1
}

func TestValidArtifactsHaveNoFindings(t *testing.T) {
	for name, body := range valid {
		if fs := Check(name, []byte(body), "t-abcd"); len(fs) != 0 {
			t.Errorf("%s: want no finding, got %v", name, fs)
		}
	}
}

// t-4025: sprint approve now ends the Pipeline stamp with nodes=<ids>; plan.pipeline-stamp must accept it beside the older form.
func TestPipelineStampAcceptsNodesList(t *testing.T) {
	old := "Pipeline: sha256:1de8c9fc6b17 off=- wrapup=code-simplifier\n"
	if !strings.Contains(valid["plan.md"], old) {
		t.Fatal("fixture lost its Pipeline stamp")
	}
	body := strings.Replace(valid["plan.md"], old, "Pipeline: sha256:1de8c9fc6b17 off=- wrapup=code-simplifier nodes=start,plan,code-simplifier,close\n", 1)
	if fs := Check("plan.md", []byte(body), "t-abcd"); len(fs) != 0 {
		t.Errorf("a Pipeline stamp with nodes=: want no finding, got %v", fs)
	}
}

func TestEachRuleRefusesItsBrokenLine(t *testing.T) {
	covered := map[string]bool{}
	for _, r := range refusals {
		body := valid[r.file]
		if !strings.Contains(body, r.old) {
			t.Fatalf("case %s: fixture %s has no %q", r.rule, r.file, r.old)
		}
		broken := strings.Replace(body, r.old, r.new, 1)
		want := r.line
		if want == 0 {
			want = lineOf(broken, r.new)
			if r.new == "" || strings.HasPrefix(r.new, "\n") {
				want = lineOf(broken, strings.TrimLeft(r.new, "\n"))
			}
		}
		fs := Check(r.file, []byte(broken), "t-abcd")
		ok := false
		for _, f := range fs {
			if f.Rule == r.rule && f.Line == want {
				ok = true
				if f.Allowed == "" || f.Problem == "" {
					t.Errorf("%s: finding without problem or allowed shape: %+v", r.rule, f)
				}
			}
		}
		if !ok {
			t.Errorf("%s (%q -> %q): want a finding on line %d, got %v", r.rule, r.old, r.new, want, fs)
		}
		covered[r.rule] = true
	}
	for _, r := range Rules {
		if !covered[r.ID] {
			t.Errorf("rule %s has no refusal case", r.ID)
		}
	}
}

// The user's picks (2026-11-24): a duplicate key names both lines; a body `status:` is not read; Tier ignores case and `*`.
func TestUserPicks(t *testing.T) {
	dup := strings.Replace(valid["ticket.md"], "status: open\n", "status: open\nstatus: closed\n", 1)
	fs := Check("ticket.md", []byte(dup), "t-abcd")
	if len(fs) != 1 || !strings.Contains(fs[0].Problem, "line 3") || fs[0].Line != 4 {
		t.Errorf("duplicate status: want one finding on line 4 naming line 3, got %v", fs)
	}
	body := strings.Replace(valid["ticket.md"], "status: open\n", "", 1) + "status: open\n"
	if fs := Check("ticket.md", []byte(body), "t-abcd"); len(fs) != 1 || fs[0].Rule != "ticket.status" {
		t.Errorf("a body status line must not count as the field: got %v", fs)
	}
	same := valid["eval-report.md"] + "graded-head: " + hex40 + "\n"
	if fs := Check("eval-report.md", []byte(same), ""); len(fs) != 0 {
		t.Errorf("graded-head repeated with the same value must be accepted (sprint sorts -u): got %v", fs)
	}
	// The strip is what makes a bold line a Tier line at all: a bold one with a bad word, or a second bold one, is refused.
	for _, l := range []string{"**Tier**: trivial-adjacent", "**Tier:** planned", "Tier: normal\n**Tier**: bugfix"} {
		p := strings.Replace(valid["plan.md"], "**Tier**: Normal.", l, 1)
		if fs := Check("plan.md", []byte(p), ""); len(fs) != 1 || fs[0].Rule != "plan.tier" {
			t.Errorf("%q: want one plan.tier finding, got %v", l, fs)
		}
	}
	for _, l := range []string{"Tier: normal", "**tier**: High-Risk | Risk: x", "TIER : bugfix.", "  Tier:trivial"} {
		p := strings.Replace(valid["plan.md"], "**Tier**: Normal.", l, 1)
		if fs := Check("plan.md", []byte(p), ""); len(fs) != 0 {
			t.Errorf("%q: want accepted, got %v", l, fs)
		}
	}
}

func TestProseIsNeverChecked(t *testing.T) {
	long := strings.Repeat("word ", 2000)
	extra := map[string]string{
		"ticket.md":       strings.Replace(valid["ticket.md"], "tags:", "worktree_preference: \"x\"\ngithub: 12\nfuture_key: anything at all\n  - an indented list item\n  - status: a list item, not a key\ntags:", 1) + "\n## Any heading\n" + long + "\n",
		"acceptance.md":   valid["acceptance.md"] + "\n## Notes\n- [y not a box under Notes\n### Criteria\n_italic_ **bold** " + long + "\n",
		"plan.md":         valid["plan.md"] + "\n## Decisions\n- Tier: normal, high-risk or trivial-adjacent are words here\n" + long + "\n",
		"eval-report.md":  valid["eval-report.md"] + "\n## Per criterion\n- pass: a bullet, not a verdict line\n**Model:** in bold is prose\n" + long + "\n",
		"review-notes.md": valid["review-notes.md"] + "\n## Notes\nVerdict: anything\n" + long + "\n",
	}
	for name, body := range extra {
		if fs := Check(name, []byte(body), "t-abcd"); len(fs) != 0 {
			t.Errorf("%s: prose produced findings: %v", name, fs)
		}
	}
}

func TestLineEndingsAndBOM(t *testing.T) {
	for name, body := range valid {
		crlf := "\xef\xbb\xbf" + strings.ReplaceAll(body, "\n", "\r\n")
		if fs := Check(name, []byte(crlf), "t-abcd"); len(fs) != 0 {
			t.Errorf("%s with BOM + CRLF: %v", name, fs)
		}
	}
}

// A Unicode space (NBSP, U+2028) at the end of a strict value is part of the value, never trimmed: the shell readers
// compare the raw text, so `status: open<NBSP>` is not `open` to them (t-c2de eval finding).
func TestUnicodeSpaceInStrictValue(t *testing.T) {
	for _, sp := range []string{" ", " "} {
		for _, c := range []struct{ old, rule string }{{"id: t-abcd", "ticket.id"}, {"status: open", "ticket.status"}, {"priority: 1", "ticket.priority"}} {
			body := strings.Replace(valid["ticket.md"], c.old, c.old+sp, 1)
			if fs := Check("ticket.md", []byte(body), "t-abcd"); len(fs) != 1 || fs[0].Rule != c.rule {
				t.Errorf("%q + %q: want one %s finding, got %v", c.old, sp, c.rule, fs)
			}
		}
	}
}

// Malformed input gives findings, never a panic, and every finding points at a real line.
func TestMalformedInputNeverPanics(t *testing.T) {
	shapes := []string{"", "\x00\x00\x00", "---", "---\n", "---\nid: t-", " ## Criteria \n- [ ] x", "   \n\t\n  ", "---\nstatus: \x00\n---", "## Verdict", "## Sign-off\nTier:", "| a", "|", "evaluator-run-id:", "graded-head:", "---\nstatus: open \n---", " \n## Sign-off "}
	for _, name := range Files {
		for _, s := range shapes {
			n := len(lines([]byte(s)))
			for _, f := range Check(name, []byte(s), "t-abcd") {
				if f.Line < 1 || f.Line > n || f.Allowed == "" {
					t.Errorf("%s %q: bad finding %+v", name, s, f)
				}
			}
		}
	}
}

func TestValidateFolderAndFiles(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if fs, n, err := Validate(dir); err != nil || n != 0 || len(fs) != 0 {
		t.Fatalf("empty folder: want 0 files ok, got %v %d %v", fs, n, err)
	}
	for name, body := range valid {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if fs, n, err := Validate(dir); err != nil || n != len(Files) || len(fs) != 0 {
		t.Fatalf("valid folder: got %v %d %v", fs, n, err)
	}
	bad := filepath.Join(dir, "ticket.md")
	if err := os.WriteFile(bad, []byte(strings.Replace(valid["ticket.md"], "status: open", "status: done", 1)), 0o644); err != nil {
		t.Fatal(err)
	}
	fs, _, err := Validate(dir)
	if err != nil || len(fs) != 1 || fs[0].Path != bad || fs[0].String() != bad+":3: ticket.status: `status` is `done`; allowed: "+ruleByID["ticket.status"].Allowed {
		t.Fatalf("one bad field: got %v %v", fs, err)
	}
	if fs, n, err := Validate(bad); err != nil || n != 1 || len(fs) != 1 {
		t.Fatalf("one file: got %v %d %v", fs, n, err)
	}
	other := filepath.Join(dir, "summary.md")
	if err := os.WriteFile(other, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Validate(other); !errors.Is(err, ErrNotArtifact) {
		t.Fatalf("summary.md: want ErrNotArtifact, got %v", err)
	}
	if _, _, err := Validate(filepath.Join(dir, "nope")); err == nil {
		t.Fatal("a missing path must be an error")
	}
}

// A relative path still names the ticket folder for the id rule (reviewer, t-c2de: `validate .` inside the folder).
func TestValidateRelativePathKeepsFolderName(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "ticket.md"), []byte(valid["ticket.md"]), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Chdir(dir)
	for _, p := range []string{".", "ticket.md"} {
		if fs, _, err := Validate(p); err != nil || len(fs) != 0 {
			t.Fatalf("Validate(%q): got %v %v", p, fs, err)
		}
	}
}

func TestValidateRefusesLinksAndHugeFiles(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(t.TempDir(), "elsewhere.md")
	if err := os.WriteFile(target, []byte(valid["plan.md"]), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(dir, "plan.md")); err != nil {
		t.Skip("no symlinks here:", err)
	}
	if _, _, err := Validate(dir); err == nil || !strings.Contains(err.Error(), "not a regular file") {
		t.Fatalf("symlinked plan.md: want a refusal, got %v", err)
	}
	if err := os.Remove(filepath.Join(dir, "plan.md")); err != nil {
		t.Fatal(err)
	}
	huge := filepath.Join(dir, "eval-report.md")
	if err := os.WriteFile(huge, []byte(strings.Repeat("x", 5<<20)), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Validate(huge); err == nil || !strings.Contains(err.Error(), "cap") {
		t.Fatalf("5 MiB file: want the size refusal, got %v", err)
	}
}

// Every allowed value is accepted and each strict key's value is checked: the enum and flag tables, the anchors on
// each value pattern, and the field-shape spacing (t-c2de mutation sweep: these survived a value or anchor removal).
func TestEveryAllowedValueAndEveryStrictKey(t *testing.T) {
	set := func(old, new string) string { return strings.Replace(valid["ticket.md"], old, new, 1) }
	var ok []string
	for _, v := range []string{"open", "in_progress", "closed", "cancelled", "archived"} {
		ok = append(ok, set("status: open", "status: "+v))
	}
	for _, v := range []string{"bug", "feature", "task", "chore", "epic", "docs"} {
		ok = append(ok, set("type: feature", "type: "+v))
	}
	for _, v := range []string{"0", "1", "2", "3", "4"} {
		ok = append(ok, set("priority: 1", "priority: "+v))
	}
	for _, k := range []string{"manual", "eval_override", "ci", "light"} { // t-7a51: light
		for _, v := range []string{"true", "false"} {
			ok = append(ok, set("eval_override: false", "eval_override: false\n"+k+": "+v))
			if k == "eval_override" {
				ok[len(ok)-1] = set("eval_override: false", k+": "+v)
			}
		}
	}
	// t-f38f: Lite and Full check are gone; a leftover demo or full_check line is a free key, whatever its value (protects closing an old ticket)
	ok = append(ok, set("tags:", "demo: true\ntags:"), set("tags:", "demo: x\nfull_check: x\ntags:")) // t-f38f
	for _, body := range ok {
		if fs := Check("ticket.md", []byte(body), "t-abcd"); len(fs) != 0 {
			t.Errorf("want accepted:\n%s\ngot %v", body, fs)
		}
	}
	bad := map[string]string{
		set("tags:", "manual: x\ntags:"):                   "ticket.flag",
		set("tags:", "ci: x\ntags:"):                       "ticket.flag",
		set("tags:", "light: yes\ntags:"):                  "ticket.flag", // t-7a51
		set("tags:", "light: true\nlight: false\ntags:"):   "ticket.key-duplicate",
		set("priority: 1", "priority: 12"):                 "ticket.priority",
		set("eval_fail_count: 0", "eval_fail_count: 3x"):   "ticket.eval-fail-count",
		set("id: t-abcd", "id: t-abcde"):                   "ticket.id",
		set("id: t-abcd", "id: xt-abcd"):                   "ticket.id",
		set("type: feature", "type:  feature"):             "ticket.field-shape",
		set("type: feature", "type: "):                     "ticket.field-shape",
		set("status: open", "status:done"):                 "ticket.field-shape",
		set("status: open\n", "status: open\nstatus: x\n"): "ticket.key-duplicate",
	}
	for body, rule := range bad {
		if fs := Check("ticket.md", []byte(body), "t-abcd"); len(fs) != 1 || fs[0].Rule != rule {
			t.Errorf("want one %s finding:\n%s\ngot %v", rule, body, fs)
		}
	}
	// A broken frontmatter block is one finding that quotes the first line, not one per missing key.
	for body, problem := range map[string]string{"--\nid: t-abcd\n": "`--`", "---\nid: t-abcd\n": "not closed"} {
		if fs := Check("ticket.md", []byte(body), "t-abcd"); len(fs) != 1 || !strings.Contains(fs[0].Problem, problem) {
			t.Errorf("%q: want one finding naming %s, got %v", body, problem, fs)
		}
	}
	if fs, end := Frontmatter([]string{"x", "a: b", "---"}); fs != nil || end != 0 {
		t.Errorf("Frontmatter without a first `---`: got %v %d", fs, end)
	}
}

// A strict word in the middle of a prose line is not a strict line: each line pattern is anchored at its start, and
// a value pattern at its end (t-c2de mutation sweep).
func TestStrictLinesAreAnchored(t *testing.T) {
	prose := map[string]string{
		"plan.md":         strings.Replace(valid["plan.md"], "\n\n## Approach", "\nNotes on the frontier: none\nNot Approved: yet\nSee Pipeline: later\nWe said - [v] Plan approved\n\n## Approach", 1),
		"acceptance.md":   strings.Replace(valid["acceptance.md"], "- [ ] one", "- [ ] one\ntext - [y] inline", 1) + "see the table | below |\n| a\\|b | ran | escaped pipe |\n| docs | ran | \\| |\n| path | ran | C:\\|\n",
		"eval-report.md":  valid["eval-report.md"] + "see evaluator-run-id: x\na Model: x\nthe graded-head: zz\n  ```\nfail: indented fence\n  ```\n",
		"review-notes.md": strings.Replace(valid["review-notes.md"], "## Verdict", "Prose about ## Verdict here\nmaybe\n\n## Verdict", 1),
	}
	for name, body := range prose {
		if fs := Check(name, []byte(body), "t-abcd"); len(fs) != 0 {
			t.Errorf("%s: prose read as a strict line: %v", name, fs)
		}
	}
	bad := []struct{ file, old, new, rule string }{
		{"plan.md", "2026-11-24T22:40:44Z", "2026-11-24T22:40:44Z junk", "plan.approved-stamp"},
		{"eval-report.md", "1795556751-20092", "1795556751-20092 x", "eval.run-id"},
		{"eval-report.md", "graded-head: " + hex40, "graded-head: " + hex40 + strings.Repeat("a", 25), "eval.graded-head"},
		{"eval-report.md", "graded-head: " + hex40, "graded-head: zz" + hex40, "eval.graded-head"},
		{"eval-report.md", "```\n", "```\n```\npass: after a closed fence\n```\n", "eval.verdict"},
		{"eval-report.md", "Model: sonnet (Admin Evaluator default, claude)", "Model:", "eval.model"},
		{"review-notes.md", "**YES** — nothing to act on\n", "", "review.verdict"},
	}
	for _, b := range bad {
		body := strings.Replace(valid[b.file], b.old, b.new, 1)
		if fs := Check(b.file, []byte(body), "t-abcd"); len(fs) != 1 || fs[0].Rule != b.rule {
			t.Errorf("%s %q: want one %s finding, got %v", b.file, b.new, b.rule, fs)
		}
	}
	if fs := Check("review-notes.md", []byte(strings.Replace(valid["review-notes.md"], "**YES**", "No", 1)), ""); len(fs) != 0 {
		t.Errorf("a NO verdict is accepted: got %v", fs)
	}
}

// The rules table names a known file for each rule, by its id's prefix; a quoted line drops control characters and
// stops at 60 characters; a file at the cap is read (t-c2de mutation sweep).
func TestRulesQuoteAndCap(t *testing.T) {
	prefix := map[string]string{"ticket": "ticket.md", "acceptance": "acceptance.md", "plan": "plan.md", "eval": "eval-report.md", "review": "review-notes.md", "spec": "spec-review.md"}
	for _, r := range Rules {
		if want := prefix[strings.SplitN(r.ID, ".", 2)[0]]; r.File != want {
			t.Errorf("rule %s: File %q, want %q", r.ID, r.File, want)
		}
	}
	if q := quote("a\x1b[31mb" + strings.Repeat("x", 80)); strings.ContainsRune(q, 0x1b) || !strings.HasPrefix(q, "`a?[31mb") || !strings.HasSuffix(q, "…`") || len([]rune(q)) != 63 {
		t.Errorf("quote: got %q", q)
	}
	if q := quote(strings.Repeat("y", 60)); q != "`"+strings.Repeat("y", 60)+"`" {
		t.Errorf("quote of exactly 60: got %q", q)
	}
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	p := filepath.Join(dir, "plan.md")
	if err := os.WriteFile(p, []byte(valid["plan.md"]+strings.Repeat("x", MaxSize-len(valid["plan.md"]))), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := Validate(p); err != nil {
		t.Errorf("a file of exactly MaxSize bytes is read: %v", err)
	}
}

// Holds is what `sprint approve` and `sprint next` ask (t-2bfe): a missing file or a malformed line is false, the pin
// counts only inside `## Sign-off`, a link or an unknown rule is an error and never "holds".
func TestHolds(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want := func(id string, w bool) {
		t.Helper()
		if got, err := Holds(dir, id, In{}); err != nil || got != w {
			t.Fatalf("Holds(%s) = %v, %v; want %v", id, got, err, w)
		}
	}
	want("spec.verdict", false) // no file
	want("plan.approved-stamp", false)
	write("spec-review.md", valid["spec-review.md"])
	want("spec.verdict", true)
	write("spec-review.md", strings.Replace(valid["spec-review.md"], "GAPS — two findings", "READY", 1))
	want("spec.verdict", true)
	write("spec-review.md", strings.Replace(valid["spec-review.md"], "GAPS — two findings", "GAPS: three findings", 1))
	want("spec.verdict", true) // a written verdict with a colon is not "the spec check has not run"
	write("spec-review.md", strings.Replace(valid["spec-review.md"], "GAPS — two findings", "READY | GAPS — <one sentence>", 1))
	want("spec.verdict", false) // the unfilled template
	write("plan.md", valid["plan.md"])
	want("plan.approved-stamp", true)
	unpinned := strings.Replace(valid["plan.md"], "Approved: sha256:"+hex64+" 2026-11-24T22:40:44Z\n", "", 1)
	write("plan.md", unpinned) // a ticked box alone is not approval
	want("plan.approved-stamp", false)
	write("plan.md", unpinned+"Approved: sha256:"+hex64+" 2026-11-24T22:40:44Z\n") // a pin under ## Approach
	want("plan.approved-stamp", false)
	write("plan.md", strings.Replace(valid["plan.md"], "22:40:44Z", "22:40", 1))
	want("plan.approved-stamp", false)
	if _, err := Holds(dir, "review.verdict", In{}); err == nil {
		t.Fatal("a rule no node may produce must be an error")
	}
	if _, err := Holds(dir, "no.such", In{}); err == nil {
		t.Fatal("an unknown rule must be an error")
	}
	if err := os.Remove(filepath.Join(dir, "spec-review.md")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, "plan.md"), filepath.Join(dir, "spec-review.md")); err != nil {
		t.Skip("no symlinks here:", err)
	}
	if ok, err := Holds(dir, "spec.verdict", In{}); err == nil || ok {
		t.Fatalf("a linked spec-review.md: want an error, got %v %v", ok, err)
	}
}

// The close side (t-a4e8): what `sprint gate-prompt reviewer|evaluator` and `sprint next` ask of the close nodes. A node's row is
// read alone (another gate's malformed row is that gate's miss), the reviewer is done by its verdict or a bugfix plan (the tier
// skips it), and the full-suite stamp holds only on the names tools/sprint passes (evidence.sh owns freshness).
func TestHoldsCloseNodes(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "t-abcd")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want := func(id string, in In, w bool) {
		t.Helper()
		if got, err := Holds(dir, id, in); err != nil || got != w {
			t.Fatalf("Holds(%s, %+v) = %v, %v; want %v", id, in, got, err, w)
		}
	}
	row := In{Node: "mutation-test"}
	want("acceptance.wrapup-row", row, false) // no acceptance.md
	write("acceptance.md", valid["acceptance.md"])
	want("acceptance.wrapup-row", row, true)
	want("acceptance.wrapup-row", In{Node: "reviewer"}, true)
	want("acceptance.wrapup-row", In{Node: "doc-audit"}, false) // no row
	write("acceptance.md", valid["acceptance.md"]+"| doc-audit | maybe | x |\n")
	want("acceptance.wrapup-row", row, true) // another gate's bad row is not this one's
	want("acceptance.wrapup-row", In{Node: "doc-audit"}, false)
	write("acceptance.md", strings.Replace(valid["acceptance.md"], "no logic file changed", "-", 1))
	want("acceptance.wrapup-row", row, false) // no reason
	write("acceptance.md", strings.Replace(valid["acceptance.md"], "## Wrapup Gates", "## Other", 1))
	want("acceptance.wrapup-row", row, false) // a row outside the section
	if _, err := Holds(dir, "acceptance.wrapup-row", In{}); err == nil {
		t.Fatal("a row with no node to look up must be an error")
	}

	want("review.done", In{}, false) // no review-notes.md, no plan.md
	write("review-notes.md", valid["review-notes.md"])
	want("review.done", In{}, true)
	write("review-notes.md", strings.Replace(valid["review-notes.md"], "**YES**", "MAYBE", 1))
	want("review.done", In{}, false)
	write("plan.md", valid["plan.md"]) // Tier: Normal
	want("review.done", In{}, false)
	write("plan.md", strings.Replace(valid["plan.md"], "**Tier**: Normal.", "Tier: bugfix", 1))
	want("review.done", In{}, true) // bugfix skips the reviewer
	write("plan.md", strings.Replace(valid["plan.md"], "Tier: a prose line", "Tier: bugfix", 1))
	want("review.done", In{}, false) // a Tier line outside Sign-off is prose
	write("plan.md", strings.Replace(valid["plan.md"], "**Tier**: Normal. | Risk: low | Gate model: haiku\n", "", 1)+"\n## Sign-off\nTier: bugfix\n")
	want("review.done", In{}, false) // only the first Sign-off is the plan's (plan.tier reads it alone; break-it, t-a4e8)
	write("plan.md", "# Plan\n\n## Approach\nTier: bugfix\n")
	want("review.done", In{}, false) // no Sign-off: nothing says the reviewer is skipped
	write("plan.md", strings.Replace(valid["plan.md"], "**Tier**: Normal.", "**Tier**: bugfix", 1))
	want("review.done", In{}, true) // the bold form the Sign-off template writes
	write("plan.md", strings.Replace(valid["plan.md"], "**Tier**: Normal. | Risk: low | Gate model: haiku\n", "Tier: planned\nTier: bugfix\n", 1))
	want("review.done", In{}, false) // a malformed plan.tier is not a bugfix plan
	write("plan.md", strings.Replace(valid["plan.md"], "**Tier**: Normal.", "Tier: bugfix", 1))
	want("plan.approved-stamp", In{}, true)
	write("plan.md", strings.Replace(valid["plan.md"], "Pipeline: sha256", "Approved: by hand\nPipeline: sha256", 1))
	want("plan.approved-stamp", In{}, false) // a malformed stamp beside a good one is refused
	if ok, err := Holds(dir, "acceptance.wrapup-row", In{}); ok || err == nil || !strings.Contains(err.Error(), "no node") {
		t.Errorf("wrapup-row with no node: %v, %v; want false and an error naming it", ok, err)
	}
	if ok, err := Holds(dir, "no.such-rule", In{}); ok || err == nil {
		t.Errorf("unknown rule: %v, %v; want false and an error", ok, err)
	}
	if err := os.Remove(filepath.Join(dir, "plan.md")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, "acceptance.md"), filepath.Join(dir, "plan.md")); err == nil {
		if ok, err := Holds(dir, "review.done", In{}); ok || err == nil {
			t.Errorf("review.done on a linked plan.md: %v, %v; want false and an error", ok, err)
		}
	}

	want("eval.verdict", In{}, false)
	write("eval-report.md", valid["eval-report.md"])
	want("eval.verdict", In{}, true)
	write("eval-report.md", strings.Replace(valid["eval-report.md"], "pass: every criterion is proven\n", "", 1))
	want("eval.verdict", In{}, false)

	if err := os.Remove(filepath.Join(dir, "eval-report.md")); err != nil {
		t.Fatal(err)
	}
	want("evidence.test-sh", In{Evidence: []string{"test-sh"}}, false) // t-749b: no evaluator report yet: only fast evidence
	write("eval-report.md", valid["eval-report.md"])
	want("evidence.test-sh", In{}, false)
	want("evidence.test-sh", In{Evidence: []string{"pre-gate", "mutant-sweep"}}, false)
	want("evidence.test-sh", In{Evidence: []string{"pre-gate", "test-sh"}}, true)
	want("evidence.fast", In{}, false)
	want("evidence.fast", In{Evidence: []string{"pre-gate", "test-sh-only"}}, false)
	want("evidence.fast", In{Evidence: []string{"test-sh-fast"}}, true)
	want("evidence.fast", In{Evidence: []string{"test-sh"}}, true)
	want("evidence.test-sh", In{Evidence: []string{"test-sh-fast"}}, false)
}
