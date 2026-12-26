package board

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// These tests protect Admin > Integrity and the `sprint complete` gate behind it (t-2af0): which state an install is in, that only a list
// whose hash equals the published pin is ever used, that a changed gate file is found and a hostile list is not followed out of the
// install, and that nothing but a verified release install can block.

var gateFiles = []string{"tools/sprint", "tools/gate-snapshot.sh", "tools/subagent-log.sh", "tools/evidence.sh", "tools/sprint-headless", "tools/sprint-headless-eval", "tools/gate-model.sh", "tools/callers.sh", "tools/close-lib.sh", "tools/sprint.cmd", "tools/sprint-headless.cmd", "tools/sprint-headless-eval.cmd"}

// integAll is how many files a clean fixture install lists: every gate file and prompt, plus the daemon manifest (t-9b13: derived, so a new
// gate file needs no count edited here).
func integAll() int { return len(gateFiles) + len(gatePrompts) + 1 }

var gatePrompts = []string{"agents/canon-reviewer.md", "agents/canon-evaluator.md", "agents/canon-spec-checker.md", "skills/sprint/reference/review.md", "skills/sprint/reference/eval.md", "skills/sprint/reference/spec-check.md", "skills/sprint/reference/shared-gate-protocol.md", "skills/sprint/reference/visual-verify.md"}

type integFx struct {
	t     *testing.T
	root  string
	home  string
	list  []byte
	pin   string
	pinTx string
	deps  integrityDeps
	calls int
	fail  map[string]error // url suffix -> error
	body  map[string][]byte
}

func newIntegFx(t *testing.T) *integFx {
	t.Helper()
	root, home := t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "VERSION"), []byte("1.2.3\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	files := map[string]string{integrityManifest: "manifest\n"}
	for _, p := range append(append([]string{}, gateFiles...), gatePrompts...) {
		files[p] = "content of " + p + "\n"
	}
	list := integrityList{Tag: "v1.2.3", Commit: strings.Repeat("a", 40), GateFiles: gateFiles, GatePrompts: gatePrompts, Files: map[string]string{}}
	for _, p := range gatePrompts[:2] {
		files[p] = "---\nname: " + strings.TrimSuffix(filepath.Base(p), ".md") + "\ndescription: canon's " + map[bool]string{true: "binding", false: "advisory"}[strings.Contains(p, "evaluator")] +
			" gate.\nmodel: claude-sonnet-5\neffort: high\ntools: Read, Grep, Bash\nwrites: report.md\ngraded-by: skills/sprint/reference/review.md\n---\n<!-- canon:agent (managed) -->\nYou are a gate.\nSecond line.\n"
	}
	for p, c := range files {
		full := filepath.Join(root, filepath.FromSlash(p))
		_ = os.MkdirAll(filepath.Dir(full), 0o755)
		if err := os.WriteFile(full, []byte(c), 0o644); err != nil {
			t.Fatal(err)
		}
		list.Files[p] = sha256Hex([]byte(c))
	}
	list.Files["README.md"] = sha256Hex([]byte("anything"))
	raw, _ := json.Marshal(list)
	f := &integFx{t: t, root: root, home: home, list: raw, pin: sha256Hex(raw), fail: map[string]error{}, body: map[string][]byte{}}
	f.pinTx = "# integrity\nv1.2.3 " + f.pin + "\n"
	f.deps = integrityDeps{root: root, home: home, pinURL: "https://pin.test/integrity.txt", assetBase: "https://assets.test", online: true,
		atTag: func(string, string) (bool, bool, error) { return false, true, nil }}
	f.deps.get = func(url string, max int64) ([]byte, error) {
		f.calls++
		if b, ok := f.body[url]; ok && int64(len(b)) > max {
			return nil, fmt.Errorf("larger than %d bytes", max)
		}
		for suffix, err := range f.fail {
			if strings.HasSuffix(url, suffix) {
				return nil, err
			}
		}
		if b, ok := f.body[url]; ok {
			return b, nil
		}
		switch url {
		case "https://pin.test/integrity.txt":
			return []byte(f.pinTx), nil
		case "https://assets.test/v1.2.3/integrity-1.2.3.json":
			return f.list, nil
		}
		return nil, errors.New("HTTP 404")
	}
	return f
}

func (f *integFx) edit(p, content string) {
	f.t.Helper()
	if err := os.WriteFile(filepath.Join(f.root, filepath.FromSlash(p)), []byte(content), 0o644); err != nil {
		f.t.Fatal(err)
	}
}

func (f *integFx) status(r integrityResult, p string) string {
	for _, x := range r.Files {
		if x.Path == p {
			return x.Status
		}
	}
	return "absent"
}

func TestIntegrityVerifiedMatchesEverything(t *testing.T) {
	f := newIntegFx(t)
	r := checkIntegrity(f.deps)
	if r.State != integrityVerified || r.Source != "online" || r.Blocking || r.Match != integAll() || r.Total != integAll() {
		t.Fatalf("a clean release install: %+v", r)
	}
	for _, g := range gateFiles {
		if f.status(r, g) != "match" {
			t.Errorf("%s: %s", g, f.status(r, g))
		}
	}
	// the list and its pin are saved, readable by the owner only
	lp, pp := f.deps.cachePaths("v1.2.3")
	for _, p := range []string{lp, pp} {
		fi, err := os.Stat(p)
		if err != nil || fi.Mode().Perm() != 0o600 {
			t.Errorf("saved %s: %v %v", p, fi, err)
		}
	}
}

func TestIntegrityOneByteInAGateFileBlocks(t *testing.T) {
	for _, gate := range append(append([]string{}, gateFiles...), gatePrompts...) {
		f := newIntegFx(t)
		f.edit(gate, "content of "+gate+"!\n") // one byte more
		r := checkIntegrity(f.deps)
		if r.State != integrityVerified || !r.Blocking || f.status(r, gate) != "changed" || r.Match != integAll()-1 {
			t.Errorf("%s: %+v", gate, r)
		}
		for _, x := range r.Files {
			if x.Path != gate && x.Status != "match" {
				t.Errorf("%s: only %s should differ, %s is %s", gate, gate, x.Path, x.Status)
			}
		}
	}
}

func TestIntegrityMissingAndLinkedGateFile(t *testing.T) {
	f := newIntegFx(t)
	_ = os.Remove(filepath.Join(f.root, "tools/gate-model.sh"))
	_ = os.Remove(filepath.Join(f.root, "tools/evidence.sh"))
	if err := os.Symlink(filepath.Join(f.root, "tools/sprint"), filepath.Join(f.root, "tools/evidence.sh")); err != nil {
		t.Skip("no symlinks here:", err)
	}
	r := checkIntegrity(f.deps)
	if !r.Blocking || f.status(r, "tools/gate-model.sh") != "missing" || f.status(r, "tools/evidence.sh") != "changed" {
		t.Errorf("missing and linked gate files: %+v", r)
	}
}

func TestIntegrityManifestChangeShowsButDoesNotBlock(t *testing.T) {
	f := newIntegFx(t)
	f.edit(integrityManifest, "other\n")
	r := checkIntegrity(f.deps)
	if r.State != integrityVerified || r.Blocking || r.Flagged || f.status(r, integrityManifest) != "changed" { // the manifest is not a script: not the scripts flag
		t.Errorf("a changed programs manifest is shown, never blocking: %+v", r)
	}
}

// t-a582: the "Put it back" command follows what the install is. A flat zip install (the Windows installer's, no .git and no packages/) used to
// get `canon update --reinstall`, which repairs only the versioned layout and refused it on the user's VM. Prod path: Admin > Integrity.
func TestIntegrityRestoreCommand(t *testing.T) {
	const sh = "curl -fsSL https://raw.githubusercontent.com/sunitghub/canon-skills/main/install.sh | bash"
	for _, c := range []struct {
		name              string
		hasGit, versioned bool
		goos, want        string
	}{
		{"git checkout", true, false, "linux", "git -C '/r' checkout -- tools/sprint"},
		{"git checkout on windows", true, false, "windows", "git -C '/r' checkout -- tools/sprint"},
		{"versioned package", false, true, "darwin", "canon update --reinstall"},
		{"versioned package on windows", false, true, "windows", "canon update --reinstall"},
		{"flat zip install on windows", false, false, "windows", "canon update"},
		{"flat install elsewhere", false, false, "linux", sh},
		{"flat install on a mac", false, false, "darwin", sh},
	} {
		if got := restoreCommand("/r", "tools/sprint", c.hasGit, c.versioned, c.goos); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
	// the real layouts, through checkIntegrity: the first fixture is a flat install (a plain folder), the second the versioned layout, the third a git checkout
	f := newIntegFx(t)
	f.edit("tools/sprint", "x")
	flat := "canon update"
	if runtime.GOOS != "windows" {
		flat = sh
	}
	if got := checkIntegrity(f.deps).Files[0].Restore; got != flat {
		t.Errorf("a flat install is put back with %q on %s, got %q", flat, runtime.GOOS, got)
	}
	f = newIntegFx(t)
	f.edit("tools/sprint", "x")
	f.intoLayout("v1.2.3")
	if got := checkIntegrity(f.deps).Files[0].Restore; got != "canon update --reinstall" {
		t.Errorf("a versioned release package is put back with canon update --reinstall, got %q", got)
	}
	f = newIntegFx(t)
	f.edit("tools/sprint", "x")
	if err := os.Mkdir(filepath.Join(f.root, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	f.deps.atTag = func(string, string) (bool, bool, error) { return true, true, nil }
	want := "git -C '" + realPath(t, f.root) + "' checkout -- tools/sprint"
	if got := checkIntegrity(f.deps).Files[0].Restore; got != want {
		t.Errorf("a git install is put back with git checkout, got %q want %q", got, want)
	}
}

func realPath(t *testing.T, p string) string {
	t.Helper()
	r, err := filepath.EvalSymlinks(p)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestIntegrityListMustEqualItsPin(t *testing.T) {
	f := newIntegFx(t)
	f.pinTx = "v1.2.3 " + strings.Repeat("0", 64) + "\n" // the published hash is another file's
	r := checkIntegrity(f.deps)
	if r.State != integrityNotChecked || anyChecked(r) || !strings.Contains(r.Reason, "does not match its published hash") {
		t.Errorf("a list that does not equal its pin must not be used: %+v", r)
	}
	if _, err := os.Stat(filepath.Join(f.home, "integrity")); err == nil {
		t.Error("a refused list was saved")
	}
}

func TestIntegrityPinFileShapes(t *testing.T) {
	// every bad shape carries the REAL pin of the list, so only the shape guards in pinFor can refuse it; with a wrong hash the
	// list-versus-pin comparison would refuse it anyway and the guard would go untested
	probe := newIntegFx(t)
	p := probe.pin
	other := strings.Repeat("c", 64)
	for name, c := range map[string]struct {
		body  string
		state string
	}{
		"no line for the tag":  {"v9.9.9 " + p + "\n", integrityListPending},
		"empty file":           {"", integrityListPending},
		"only comments":        {"# v1.2.3 " + p + "\n", integrityListPending},
		"fourth field":         {"v1.2.3 " + p + " " + p + "\n", integrityNotChecked},
		"three fields":         {"v1.2.3 " + p + " " + strings.Repeat("b", 40) + "\n", integrityNotChecked},
		"short hash":           {"v1.2.3 " + p[:63] + "\n", integrityNotChecked},
		"upper-case hash":      {"v1.2.3 " + strings.ToUpper(p) + "\n", integrityNotChecked},
		"two different hashes": {"v1.2.3 " + p + "\nv1.2.3 " + other + "\n", integrityNotChecked},
		"the other line first": {"v1.2.3 " + other + "\nv1.2.3 " + p + "\n", integrityNotChecked},
		"NUL byte":             {"v1.2.3 " + p + "\x00\n", integrityNotChecked},
		"NUL in a comment":     {"# a\x00b\nv1.2.3 " + p + "\n", integrityNotChecked},
	} {
		f := newIntegFx(t)
		f.pinTx = c.body
		if r := checkIntegrity(f.deps); r.State != c.state || r.Match != 0 {
			t.Errorf("%s: %+v", name, r)
		}
	}
	// a comment line, a blank line and a line for another tag around the real one are fine, and so is the same line twice
	f := newIntegFx(t)
	f.pinTx = "# header\n\nv1.2.2 " + other + "\nv1.2.3 " + f.pin + "\r\nv1.2.3 " + f.pin + "\r\n"
	if r := checkIntegrity(f.deps); r.State != integrityVerified {
		t.Errorf("a clean file with comments, another tag and a repeated line: %+v", r)
	}
}

func TestPinForDirect(t *testing.T) {
	h := strings.Repeat("a", 64)
	if pin, ok, err := pinFor([]byte("v1.0.0 "+h+"\n"), "v1.0.0"); pin != h || !ok || err != nil {
		t.Errorf("one good line: %q %v %v", pin, ok, err)
	}
	for name, body := range map[string]string{"NUL": "v1.0.0 " + h + "\x00", "fourth field": "v1.0.0 " + h + " x", "conflict": "v1.0.0 " + h + "\nv1.0.0 " + strings.Repeat("b", 64)} {
		if _, ok, err := pinFor([]byte(body), "v1.0.0"); ok || err == nil {
			t.Errorf("%s must be an error, got ok=%v err=%v", name, ok, err)
		}
	}
}

func TestIntegrityOfflineUsesTheSavedListOnlyWhileItEqualsItsPin(t *testing.T) {
	f := newIntegFx(t)
	if r := checkIntegrity(f.deps); r.State != integrityVerified {
		t.Fatalf("first check: %+v", r)
	}
	f.fail["integrity.txt"] = errors.New("no network")
	r := checkIntegrity(f.deps)
	if r.State != integrityVerified || r.Source != "cached" {
		t.Errorf("offline with a saved list: %+v", r)
	}
	// the saved list is edited (to match an edited file): it no longer equals its pin and is not used
	lp, _ := f.deps.cachePaths("v1.2.3")
	f.edit("tools/sprint", "edited to run something else\n")
	var l integrityList
	_ = json.Unmarshal(f.list, &l)
	l.Files["tools/sprint"] = sha256Hex([]byte("edited to run something else\n")) // the list is edited to agree with the file
	raw, _ := json.Marshal(l)
	if err := os.WriteFile(lp, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	r = checkIntegrity(f.deps)
	if r.State != integrityNotChecked {
		t.Errorf("a tampered saved list must not be used: %+v", r)
	}
	// no saved list and no network
	if err := os.RemoveAll(filepath.Join(f.home, "integrity")); err != nil {
		t.Fatal(err)
	}
	r = checkIntegrity(f.deps)
	if r.State != integrityNotChecked || !strings.Contains(r.Reason, "no list is saved") {
		t.Errorf("offline with nothing saved: %+v", r)
	}
}

func TestIntegrityCacheFirstSkipsTheNetwork(t *testing.T) {
	f := newIntegFx(t)
	checkIntegrity(f.deps)
	f.calls = 0
	f.deps.online = false
	r := checkIntegrity(f.deps)
	if r.State != integrityVerified || r.Source != "cached" || f.calls != 0 {
		t.Errorf("a saved list answers without the network: %+v calls=%d", r, f.calls)
	}
	f.deps.online = true
	checkIntegrity(f.deps)
	if f.calls == 0 {
		t.Error("an online check must go to the network")
	}
}

func TestIntegrityStatesThatNeverCountOrBlock(t *testing.T) {
	cases := map[string]func(f *integFx){
		"follows main":         func(f *integFx) { _ = os.WriteFile(filepath.Join(f.root, ".canon-track"), []byte("main\n"), 0o644) },
		"no VERSION":           func(f *integFx) { _ = os.Remove(filepath.Join(f.root, "VERSION")) },
		"VERSION is not a tag": func(f *integFx) { f.edit("VERSION", "1.2.3-rc1\n") },
		"HEAD is not the tag":  func(f *integFx) { f.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil } },
	}
	for name, setup := range cases {
		f := newIntegFx(t)
		f.edit("tools/sprint", "edited on purpose")
		setup(f)
		r := checkIntegrity(f.deps)
		if r.State != integrityNotFromRelease || r.Blocking || r.Match != 0 || anyChecked(r) {
			t.Errorf("%s: %+v", name, r)
		}
		if f.calls != 0 {
			t.Errorf("%s: the network was used for an install that has no release", name)
		}
	}
}

// t-591b: git that cannot answer in a git install blocks (it used to read as not-from-release and pass): the gate prints the reason,
// not the unchecked preview rows, and exits 3.
func TestIntegrityGitErrorBlocks(t *testing.T) {
	f := newIntegFx(t)
	f.edit("tools/sprint", "edited on purpose")
	f.deps.atTag = func(string, string) (bool, bool, error) {
		return true, false, errors.New("exit status 128: fatal: detected dubious ownership")
	}
	r := checkIntegrity(f.deps)
	r.Blocking = !r.Blocking // anyChecked counts Blocking; the files must still all read unchecked
	if r.State != integrityGitError || r.Blocking || r.Match != 0 || anyChecked(r) || f.calls != 0 {
		t.Fatalf("git cannot answer: %+v calls=%d", r, f.calls)
	}
	if !strings.Contains(r.Reason, "dubious ownership") || !strings.Contains(r.Reason, "safe.directory") {
		t.Errorf("the reason names git's error and the fix: %q", r.Reason)
	}
	var out bytes.Buffer
	if code := integrityRun(false, true, f.deps, &out); code != 3 {
		t.Errorf("--gate exits 3 on git-error, got %d: %s", code, out.String())
	}
	if s := out.String(); !strings.HasPrefix(s, "integrity: git-error (git cannot read this install") || strings.Contains(s, "Put it back") {
		t.Errorf("the gate prints the reason, not preview rows: %q", s)
	}
}

func TestCleanGitEnv(t *testing.T) {
	vars := []string{"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_CEILING_DIRECTORIES", "GIT_CONFIG_GLOBAL",
		"GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CONFIG_NOSYSTEM"}
	for _, v := range vars {
		t.Setenv(v, "/nonexistent")
	}
	t.Setenv("CANON_UNRELATED_VAR", "kept")
	if runtime.GOOS != "windows" {
		t.Setenv("git_dir", "/nonexistent") // Windows names are case-insensitive, so the match is too
	}
	env := cleanGitEnv()
	have := map[string]bool{}
	for _, kv := range env {
		have[kv] = true
		if k, _, _ := strings.Cut(kv, "="); strings.HasPrefix(strings.ToUpper(k), "GIT_") && kv != "GIT_CONFIG_NOSYSTEM=1" {
			t.Errorf("%s survived", kv)
		}
	}
	if !have["CANON_UNRELATED_VAR=kept"] || !have["GIT_CONFIG_NOSYSTEM=1"] {
		t.Errorf("an unrelated variable is kept and the system config is off: %v", env)
	}
}

// scratchGitRepo is a repository with one commit tagged v1.2.3 (built before any caller GIT_* is set: the helper's git inherits it).
func scratchGitRepo(t *testing.T) string {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	dir := t.TempDir()
	for _, args := range [][]string{{"init", "-q"}, {"commit", "-q", "--allow-empty", "-m", "one"}, {"tag", "v1.2.3"}} {
		c := exec.Command("git", append([]string{"-C", dir, "-c", "user.email=t@t", "-c", "user.name=t"}, args...)...)
		if out, err := c.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	return dir
}

// t-591b: the caller's GIT_* cannot choose which repository answers for the install (revert-proof: without cmd.Env, GIT_DIR=/nonexistent
// makes rev-parse fail and the install read as not at the tag).
func TestGitAtTagIgnoresTheCallersGitEnv(t *testing.T) {
	for _, v := range []string{"GIT_DIR", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"} {
		t.Run(v, func(t *testing.T) {
			dir := scratchGitRepo(t)
			t.Setenv(v, "/nonexistent")
			if isGit, at, err := gitAtTag(dir, "v1.2.3"); !isGit || !at || err != nil {
				t.Errorf("%s=/nonexistent: %v %v %v", v, isGit, at, err)
			}
		})
	}
}

// t-591b: git that fails in a folder with .git is an error carrying git's own message, not "not at the tag".
func TestGitAtTagErrorInAGitFolder(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, ".git"), []byte("gitdir: /nonexistent-canon-gitdir\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	isGit, _, err := gitAtTag(dir, "v1.2.3")
	// git's wording differs by version ("not a git repository: <path>", Apple git's "(null)", "gitfile does not point to a valid
	// repository"): assert only "fatal:", the prefix every git error carries, which shows git's own text reached the error
	if !isGit || err == nil || !strings.Contains(err.Error(), "fatal:") {
		t.Errorf("a broken .git is a git error with git's text: %v %v", isGit, err)
	}
}

// t-591b (reviewer, break-it): git failures that are not "no such tag" are errors, not "not at the tag": missing git, a tag ref that
// git cannot resolve to a commit (it says why), and a .git it cannot read inside a parent repository (the parent must not answer).
func TestGitAtTagFailuresAreErrors(t *testing.T) {
	gitIn := func(dir string, args ...string) {
		t.Helper()
		c := exec.Command("git", append([]string{"-C", dir, "-c", "user.email=t@t", "-c", "user.name=t"}, args...)...)
		if out, err := c.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	t.Run("tag is a tree", func(t *testing.T) {
		dir := scratchGitRepo(t)
		gitIn(dir, "update-ref", "refs/tags/v1.2.3", "HEAD^{tree}")
		if isGit, _, err := gitAtTag(dir, "v1.2.3"); !isGit || err == nil {
			t.Errorf("a tag git cannot read as a commit is an error: %v %v", isGit, err)
		}
	})
	t.Run("broken .git inside a parent repo", func(t *testing.T) {
		parent := scratchGitRepo(t)
		inst := filepath.Join(parent, "inst")
		if err := os.MkdirAll(filepath.Join(inst, ".git"), 0o755); err != nil {
			t.Fatal(err)
		}
		if isGit, _, err := gitAtTag(inst, "v1.2.3"); !isGit || err == nil {
			t.Errorf("an empty .git is an error, not the parent's answer: %v %v", isGit, err)
		}
	})
	t.Run("no git on PATH", func(t *testing.T) {
		dir := scratchGitRepo(t)
		t.Setenv("PATH", t.TempDir())
		if isGit, _, err := gitAtTag(dir, "v1.2.3"); !isGit || err == nil {
			t.Errorf("missing git in a git install is an error: %v %v", isGit, err)
		}
	})
}

// t-591b: a dead HTTPS proxy makes an online check offline; with a saved list for the tag an edited gate file still blocks, with none the
// result is the documented not-checked. The real httpsGetWith through a client whose proxy is a closed port (Go reads HTTPS_PROXY once per
// process, so the variable itself is covered in tests/sprint-integrity.sh, where the board is a fresh process).
func TestIntegrityDeadProxyFallsBackToTheSavedList(t *testing.T) {
	deadProxy := func() func(string, int64) ([]byte, error) {
		pu, _ := url.Parse("http://127.0.0.1:1")
		c := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(pu)}}
		return func(u string, max int64) ([]byte, error) { return httpsGetWith(c, u, max) }
	}
	f := newIntegFx(t)
	checkIntegrity(f.deps) // saves the list, as a first online check does
	f.edit("tools/sprint", "edited on purpose")
	f.deps.get, f.deps.online = deadProxy(), true
	if r := checkIntegrity(f.deps); r.State != integrityVerified || r.Source != "cached" || !r.Blocking {
		t.Errorf("a dead proxy with a saved list: %+v", r)
	}
	f2 := newIntegFx(t)
	f2.edit("tools/sprint", "edited on purpose")
	f2.deps.get = deadProxy()
	if r := checkIntegrity(f2.deps); r.State != integrityNotChecked || r.Blocking {
		t.Errorf("a dead proxy and no saved list: %+v", r)
	}
}

// intoLayout moves the fixture install to <home>/packages/<name> with <home>/current linking to it, as the versioned layout has it.
func (f *integFx) intoLayout(name string) string {
	f.t.Helper()
	home := f.t.TempDir()
	pkg := filepath.Join(home, "packages", name)
	if err := os.MkdirAll(filepath.Dir(pkg), 0o755); err != nil {
		f.t.Fatal(err)
	}
	if err := os.Rename(f.root, pkg); err != nil {
		f.t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join("packages", name), filepath.Join(home, "current")); err != nil {
		f.t.Fatal(err)
	}
	f.root, f.deps.root = pkg, filepath.Join(home, "current")
	return home
}

// t-cb66: in the versioned layout the .canon-track marker lives in the home, not in the package (prod path: the sprint-close integrity gate
// and Admin > Integrity run from <home>/packages/<name>).
func TestIntegrityLayoutReadsTheTrackMarkerFromTheHome(t *testing.T) {
	// packages/main with `main` in <home>/.canon-track: the main-track reason, not "not exactly at", and no network
	f := newIntegFx(t)
	home := f.intoLayout("main")
	_ = os.WriteFile(filepath.Join(home, ".canon-track"), []byte("main\n"), 0o644)
	f.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil } // a main clone is not at the release tag
	r := checkIntegrity(f.deps)
	if r.State != integrityNotFromRelease || !strings.Contains(r.Reason, "follows main") || r.Blocking || f.calls != 0 {
		t.Errorf("packages/main with the home marker: %+v (calls %d)", r, f.calls)
	}
	// a release package with no marker verifies, and a marker left inside the package (or in the cache home) is not the install's
	f = newIntegFx(t)
	f.intoLayout("v1.2.3")
	_ = os.WriteFile(filepath.Join(f.root, ".canon-track"), []byte("main\n"), 0o644)
	_ = os.WriteFile(filepath.Join(f.home, ".canon-track"), []byte("main\n"), 0o644)
	if r := checkIntegrity(f.deps); r.State != integrityVerified || r.Match != r.Total || r.Total == 0 {
		t.Errorf("a release package without a home marker: %+v", r)
	}
	// a flat clone that merely sits in a folder named packages (no current link) reads its own root
	f = newIntegFx(t)
	parent := filepath.Join(t.TempDir(), "packages")
	_ = os.MkdirAll(parent, 0o755)
	if err := os.Rename(f.root, filepath.Join(parent, "canon")); err != nil {
		t.Fatal(err)
	}
	f.root = filepath.Join(parent, "canon")
	f.deps.root = f.root
	_ = os.WriteFile(filepath.Join(f.root, ".canon-track"), []byte("main\n"), 0o644)
	if r := checkIntegrity(f.deps); r.State != integrityNotFromRelease || !strings.Contains(r.Reason, "follows main") {
		t.Errorf("a clone under packages/ without a current link must read its own marker: %+v", r)
	}
}

func TestIntegrityHostileListIsNotFollowed(t *testing.T) {
	for _, bad := range []string{"../secret", "/etc/passwd", "tools/../../secret", "tools//sprint", "tools/sp rint", "tools\\sprint"} {
		f := newIntegFx(t)
		secret := filepath.Join(filepath.Dir(f.root), "secret")
		_ = os.WriteFile(secret, []byte("s"), 0o644)
		var l integrityList
		_ = json.Unmarshal(f.list, &l)
		l.GateFiles = append(l.GateFiles, bad)
		l.Files[bad] = sha256Hex([]byte("s"))
		raw, _ := json.Marshal(l)
		f.list, f.pinTx = raw, "v1.2.3 "+sha256Hex(raw)+"\n" // the pin matches: the list is genuine but hostile
		r := checkIntegrity(f.deps)
		if r.State != integrityNotChecked || r.Match != 0 || anyChecked(r) || !strings.Contains(r.Reason, bad) {
			t.Errorf("%q: %+v", bad, r)
		}
	}
}

func TestIntegrityListShapes(t *testing.T) {
	for name, mut := range map[string]func(l *integrityList){
		"another tag":     func(l *integrityList) { l.Tag = "v9.9.9" },
		"no files":        func(l *integrityList) { l.Files = map[string]string{} },
		"gate not listed": func(l *integrityList) { delete(l.Files, "tools/sprint") },
		"hash not hex":    func(l *integrityList) { l.Files["tools/sprint"] = "zz" },
	} {
		f := newIntegFx(t)
		var l integrityList
		_ = json.Unmarshal(f.list, &l)
		mut(&l)
		raw, _ := json.Marshal(l)
		f.list, f.pinTx = raw, "v1.2.3 "+sha256Hex(raw)+"\n"
		if r := checkIntegrity(f.deps); r.State != integrityNotChecked || r.Blocking {
			t.Errorf("%s: %+v", name, r)
		}
	}
	f := newIntegFx(t)
	f.list = []byte("not json")
	f.pinTx = "v1.2.3 " + sha256Hex(f.list) + "\n"
	if r := checkIntegrity(f.deps); r.State != integrityNotChecked {
		t.Errorf("a list that is not JSON: %+v", r)
	}
}

func TestIntegrityAssetFetchFailureFallsBackOnlyToAGoodSavedList(t *testing.T) {
	f := newIntegFx(t)
	f.fail["integrity-1.2.3.json"] = errors.New("HTTP 502")
	if r := checkIntegrity(f.deps); r.State != integrityNotChecked || !strings.Contains(r.Reason, "cannot read the list") {
		t.Errorf("no saved list: %+v", r)
	}
	delete(f.fail, "integrity-1.2.3.json")
	checkIntegrity(f.deps) // saves it
	f.fail["integrity-1.2.3.json"] = errors.New("HTTP 502")
	if r := checkIntegrity(f.deps); r.State != integrityVerified || r.Source != "cached" {
		t.Errorf("a saved list covers a failed download: %+v", r)
	}
}

func TestIntegrityRunExitCodesAndOutput(t *testing.T) {
	f := newIntegFx(t)
	var out bytes.Buffer
	if code := integrityRun(false, true, f.deps, &out); code != 0 || !strings.Contains(out.String(), fmt.Sprintf("%d of %d files match release v1.2.3", integAll(), integAll())) || strings.Count(out.String(), "\n") != 1 {
		t.Errorf("a clean verified gate check prints one line and exits 0: %d %q", code, out.String())
	}
	out.Reset()
	if code := integrityRun(false, false, f.deps, &out); code != 0 || !strings.Contains(out.String(), fmt.Sprintf("%d of %d files match release v1.2.3", integAll(), integAll())) {
		t.Errorf("without --gate the summary prints: %d %q", code, out.String())
	}
	out.Reset()
	if code := integrityRun(true, false, f.deps, &out); code != 0 || !strings.Contains(out.String(), `"state":"verified"`) {
		t.Errorf("--json: %d %q", code, out.String())
	}
	f.edit("tools/gate-model.sh", "x")
	f.edit(integrityManifest, "x")
	out.Reset()
	if code := integrityRun(false, true, f.deps, &out); code != 3 || !strings.Contains(out.String(), fmt.Sprintf("differs from release v1.2.3 (%d of %d", integAll()-2, integAll())) ||
		!strings.Contains(out.String(), "tools/gate-model.sh: changed. Put it back: ") || strings.Contains(out.String(), integrityManifest) ||
		strings.Contains(out.String(), "tools/sprint:") { // t-591b: a matching gate file is not listed

		t.Errorf("a changed gate file exits 3 and names only the gate file: %d %q", code, out.String())
	}
	out.Reset()
	if code := integrityRun(false, false, f.deps, &out); code != 0 {
		t.Errorf("without --gate a difference never exits 3: %d", code)
	}
	g := newIntegFx(t)
	g.edit("tools/sprint", "x")
	g.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil }
	out.Reset()
	if code := integrityRun(false, true, g.deps, &out); code != 0 || !strings.Contains(out.String(), "not-from-release") {
		t.Errorf("a state that is not verified prints its reason and never blocks: %d %q", code, out.String())
	}
}

func TestIntegrityCLIUnknownFlag(t *testing.T) {
	var out, errb bytes.Buffer
	if code := integrityCLI([]string{"--nope"}, &out, &errb); code != 2 || !strings.Contains(errb.String(), "usage") {
		t.Errorf("an unknown flag: %d %q", code, errb.String())
	}
}

func TestShellQuote(t *testing.T) {
	if got := shellQuote("/a b/it's"); got != `'/a b/it'\''s'` {
		t.Errorf("got %s", got)
	}
}

func TestIntegrityRootIsTheToolsFolderParent(t *testing.T) {
	exe, _ := os.Executable()
	if got, want := integrityRoot(), filepath.Dir(filepath.Dir(exe)); got != want {
		t.Errorf("integrityRoot = %q, want the parent of the folder holding the executable, %q", got, want)
	}
}

func TestGitAtTag(t *testing.T) {
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	dir := t.TempDir()
	git := func(args ...string) {
		t.Helper()
		c := exec.Command("git", append([]string{"-C", dir, "-c", "user.email=t@t", "-c", "user.name=t"}, args...)...)
		if out, err := c.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	if isGit, at, err := gitAtTag(dir, "v1.2.3"); isGit || !at || err != nil {
		t.Errorf("a folder with no .git is a zip install, counted as at the release: %v %v %v", isGit, at, err)
	}
	git("init", "-q")
	git("commit", "-q", "--allow-empty", "-m", "one")
	if isGit, at, err := gitAtTag(dir, "v1.2.3"); !isGit || at || err != nil {
		t.Errorf("a clone without the tag is not at it: %v %v %v", isGit, at, err)
	}
	git("tag", "v1.2.3")
	if isGit, at, err := gitAtTag(dir, "v1.2.3"); !isGit || !at || err != nil {
		t.Errorf("HEAD at the tag: %v %v %v", isGit, at, err)
	}
	git("commit", "-q", "--allow-empty", "-m", "two")
	if isGit, at, err := gitAtTag(dir, "v1.2.3"); !isGit || at || err != nil {
		t.Errorf("HEAD past the tag is not at it: %v %v %v", isGit, at, err)
	}
}

func TestHttpsGetAgainstATLSServer(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("/ok", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("0123456789")) })
	mux.HandleFunc("/exact", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(bytes.Repeat([]byte("a"), 10)) })
	mux.HandleFunc("/big", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(bytes.Repeat([]byte("a"), 11)) })
	mux.HandleFunc("/missing", func(w http.ResponseWriter, r *http.Request) { http.NotFound(w, r) })
	mux.HandleFunc("/to-http", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://127.0.0.1:1/x", http.StatusFound)
	})
	mux.HandleFunc("/loop", func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/loop", http.StatusFound) })
	mux.HandleFunc("/hop", func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, "/ok", http.StatusFound) })
	srv := httptest.NewTLSServer(mux)
	defer srv.Close()
	get := func(p string) ([]byte, error) { return httpsGetWith(srv.Client(), srv.URL+p, 10) }
	if b, err := get("/ok"); err != nil || string(b) != "0123456789" {
		t.Errorf("a plain 200: %q %v", b, err)
	}
	if b, err := get("/exact"); err != nil || len(b) != 10 {
		t.Errorf("a body exactly at the cap is allowed: %d %v", len(b), err)
	}
	if b, err := get("/big"); err == nil || b != nil || !strings.Contains(err.Error(), "larger than 10 bytes") {
		t.Errorf("a body over the cap is an error, never a cut copy: %q %v", b, err)
	}
	if _, err := get("/missing"); err == nil || !strings.Contains(err.Error(), "HTTP 404") {
		t.Errorf("a 404: %v", err)
	}
	if _, err := get("/to-http"); err == nil || !strings.Contains(err.Error(), "redirect refused") {
		t.Errorf("a redirect to http: %v", err)
	}
	if _, err := get("/loop"); err == nil || !strings.Contains(err.Error(), "redirect refused") {
		t.Errorf("a redirect loop stops after five hops: %v", err)
	}
	if b, err := get("/hop"); err != nil || string(b) != "0123456789" {
		t.Errorf("one https redirect is followed: %q %v", b, err)
	}
	if _, err := httpsGetWith(srv.Client(), "http://127.0.0.1:1/x", 10); err == nil || err.Error() != "not an https address" {
		t.Errorf("a plain http address is refused before any request: %v", err)
	}
}

func TestIntegrityDirectoryWhereAFileBelongsIsChanged(t *testing.T) {
	f := newIntegFx(t)
	p := filepath.Join(f.root, "tools/gate-model.sh")
	_ = os.Remove(p)
	if err := os.Mkdir(p, 0o755); err != nil {
		t.Fatal(err)
	}
	if r := checkIntegrity(f.deps); f.status(r, "tools/gate-model.sh") != "changed" || !r.Blocking {
		t.Errorf("a folder in place of a gate file: %+v", r)
	}
}

func TestIntegrityGroupsAndJSONKeys(t *testing.T) {
	f := newIntegFx(t)
	f.edit("tools/sprint", "x")
	r := checkIntegrity(f.deps)
	want := map[string]string{"tools/sprint": "tools", "agents/canon-reviewer.md": "agents", "skills/sprint/reference/eval.md": "prompts", integrityManifest: "programs"}
	for _, x := range r.Files {
		if g, ok := want[x.Path]; ok && x.Group != g {
			t.Errorf("%s is in group %q, want %q", x.Path, x.Group, g)
		}
		if x.Gate != (x.Path != integrityManifest) {
			t.Errorf("%s gate=%v", x.Path, x.Gate)
		}
	}
	b, _ := json.Marshal(r) // the page reads these names
	for _, k := range []string{`"state":"verified"`, `"tag":"v1.2.3"`, `"source":"online"`, fmt.Sprintf(`"match":%d`, integAll()-1), fmt.Sprintf(`"total":%d`, integAll()), `"blocking":true`, `"files":[`, `"path":"tools/sprint"`, `"group":"tools"`, `"gate":true`, `"status":"changed"`, `"restore":"`} {
		if !strings.Contains(string(b), k) {
			t.Errorf("the JSON lacks %s: %s", k, b)
		}
	}
}

func TestIntegrityReasonsSayWhy(t *testing.T) {
	f := newIntegFx(t)
	f.fail["integrity.txt"] = errors.New("no network")
	if r := checkIntegrity(f.deps); !strings.Contains(r.Reason, "cannot read https://pin.test/integrity.txt (no network)") {
		t.Errorf("offline: %q", r.Reason)
	}
	g := newIntegFx(t)
	g.pinTx = "v9.9.9 " + strings.Repeat("a", 64) + "\n"
	if r := checkIntegrity(g.deps); r.Reason != "v1.2.3 has no line in integrity.txt yet" {
		t.Errorf("pending: %q", r.Reason)
	}
	h := newIntegFx(t)
	h.deps.root = filepath.Join(h.root, "gone")
	if r := checkIntegrity(h.deps); r.State != integrityNotFromRelease || r.Reason != "cannot read the install folder" {
		t.Errorf("no folder: %+v", r)
	}
	k := newIntegFx(t)
	k.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil }
	if r := checkIntegrity(k.deps); r.Reason != "this checkout is not exactly at v1.2.3" {
		t.Errorf("off the tag: %q", r.Reason)
	}
}

func TestIntegrityOversizedSavedListIsNotUsed(t *testing.T) {
	f := newIntegFx(t)
	checkIntegrity(f.deps)
	lp, pp := f.deps.cachePaths("v1.2.3")
	big := bytes.Repeat([]byte(" "), integrityListMax+1)
	_ = os.WriteFile(lp, big, 0o600)
	_ = os.WriteFile(pp, []byte(sha256Hex(big)+"\n"), 0o600)
	f.deps.online = false
	f.fail["integrity.txt"] = errors.New("offline")
	if r := checkIntegrity(f.deps); r.State != integrityNotChecked {
		t.Errorf("an oversized saved list: %+v", r)
	}
}

func TestIntegrityAgentCards(t *testing.T) {
	f := newIntegFx(t)
	r := checkIntegrity(f.deps)
	if len(r.Agents) != 3 {
		t.Fatalf("agents: %+v", r.Agents)
	}
	// t-9b13: each card names the Admin step that picks its model (common.GateAgentStep), not one guessed from the role
	for i, want := range [][2]string{{"reviewer", "Reviewer"}, {"evaluator", "Evaluator"}, {"speccheck", "Spec check"}} {
		if a := r.Agents[i]; a.Step != want[0] || a.StepName != want[1] {
			t.Errorf("agent %s step = %q %q, want %v", a.Name, a.Step, a.StepName, want)
		}
	}
	// the page reads these JSON keys (static/cockpit-admin.js: a.step, a.step_label)
	if b, _ := json.Marshal(r.Agents[2]); !strings.Contains(string(b), `"step":"speccheck","step_label":"Spec check"`) {
		t.Errorf("agent JSON = %s", b)
	}
	rev, ev := r.Agents[0], r.Agents[1]
	if rev.Name != "canon-reviewer" || rev.Role != "advisory" || ev.Role != "binding" || rev.Model != "claude-sonnet-5" || rev.Effort != "high" ||
		rev.Tools != "Read, Grep, Bash" || rev.Writes != "report.md" || !rev.ReadOnly || rev.GradedBy != "skills/sprint/reference/review.md" ||
		rev.File != "agents/canon-reviewer.md" || rev.Prompt != "You are a gate.\nSecond line." {
		t.Errorf("reviewer card: %+v", rev)
	}
	f.edit("agents/canon-reviewer.md", "---\ntools: Read, Write\n---\nx")
	if a := checkIntegrity(f.deps).Agents[0]; a.ReadOnly || a.Prompt != "x" {
		t.Errorf("a tool list with Write is not read-only: %+v", a)
	}
	f.edit("agents/canon-reviewer.md", "no front matter")
	if a := checkIntegrity(f.deps).Agents[0]; a.Name != "canon-reviewer" || a.Model != "" || a.Prompt != "" {
		t.Errorf("a file without front matter gives a bare card: %+v", a)
	}
	g := newIntegFx(t)
	g.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil }
	if r := checkIntegrity(g.deps); len(r.Agents) != 3 || r.Agents[0].Model != "claude-sonnet-5" {
		t.Errorf("a state that is not verified still lists the cards: %+v", r.Agents)
	}
}

func TestParseIntegrityArgs(t *testing.T) {
	for args, want := range map[string][4]bool{"": {false, false, false, true}, "--json": {true, false, false, true}, "--gate": {false, true, false, true},
		"--online": {false, false, true, true}, "--gate --online": {false, true, true, true}, "--bogus": {false, false, false, false}} {
		j, g, o, ok := parseIntegrityArgs(strings.Fields(args))
		if got := [4]bool{j, g, o, ok}; got != want {
			t.Errorf("%q: %v want %v", args, got, want)
		}
	}
}

func TestIntegrityEditOnlyOrWriteOnlyToolsAreNotReadOnly(t *testing.T) {
	for _, tools := range []string{"Read, Edit", "Read, Write", "Edit", "Write"} {
		f := newIntegFx(t)
		f.edit("agents/canon-reviewer.md", "---\ntools: "+tools+"\n---\nx")
		if a := checkIntegrity(f.deps).Agents[0]; a.ReadOnly {
			t.Errorf("tools %q must not read as read-only", tools)
		}
	}
}

// anyChecked: does the result claim anything about a file's content? A state that is not verified may list files, as "unchecked".
func anyChecked(r integrityResult) bool {
	for _, x := range r.Files {
		if x.Status != "unchecked" || x.Restore != "" {
			return true
		}
	}
	return r.Match != 0 || r.Total != 0 || r.Blocking
}

func TestIntegrityPreviewListsFilesWithoutClaimingAnything(t *testing.T) {
	f := newIntegFx(t)
	f.deps.atTag = func(string, string) (bool, bool, error) { return true, false, nil }
	f.edit("tools/sprint", "edited")
	r := checkIntegrity(f.deps)
	if r.State != integrityNotFromRelease || len(r.Files) != integAll() || anyChecked(r) || len(r.Agents) != 3 {
		t.Fatalf("preview: %+v", r)
	}
	groups := map[string]int{}
	for _, x := range r.Files {
		groups[x.Group]++
	}
	if groups["agents"] != 3 || groups["prompts"] != 5 || groups["tools"] != 12 || groups["programs"] != 1 {
		t.Errorf("groups: %v", groups)
	}
	h := newIntegFx(t)
	h.deps.root = filepath.Join(h.root, "gone")
	if r := checkIntegrity(h.deps); len(r.Files) != 0 || len(r.Agents) != 0 {
		t.Errorf("an unreadable install folder lists nothing: %+v", r)
	}
}

// The preview lists must equal the ones the release list is built from: scripts/integrity-list.sh owns them.
func TestPreviewListsMatchTheReleaseScript(t *testing.T) {
	b, err := os.ReadFile(filepath.Join("..", "..", "..", "..", "scripts", "integrity-list.sh"))
	if err != nil {
		t.Skip("scripts/integrity-list.sh is not beside this checkout:", err)
	}
	arr := func(name string) []string {
		for _, l := range strings.Split(string(b), "\n") {
			if strings.HasPrefix(l, name+"=(") {
				return strings.Fields(strings.TrimSuffix(strings.TrimPrefix(l, name+"=("), ")"))
			}
		}
		t.Fatalf("%s not found in integrity-list.sh", name)
		return nil
	}
	if got, want := strings.Join(previewGateFiles, " "), strings.Join(arr("GATE_FILES"), " "); got != want {
		t.Errorf("gate files drifted:\n%s\n%s", got, want)
	}
	if got, want := strings.Join(previewGatePrompts, " "), strings.Join(arr("GATE_PROMPTS"), " "); got != want {
		t.Errorf("gate prompts drifted:\n%s\n%s", got, want)
	}
}

func TestIntegrityOversizedPinFileIsNotUsed(t *testing.T) {
	f := newIntegFx(t)
	f.body["https://pin.test/integrity.txt"] = append([]byte("v1.2.3 "+f.pin+"\n# "), bytes.Repeat([]byte("x"), integrityPinMax)...)
	if r := checkIntegrity(f.deps); r.State != integrityNotChecked || !strings.Contains(r.Reason, "larger than") {
		t.Errorf("an integrity.txt over the cap: %+v", r)
	}
}

// withExec adds executable files to the install and to the signed list (exec_files, t-16f5), then re-pins the list.
func (f *integFx) withExec(paths ...string) {
	f.t.Helper()
	var l integrityList
	if err := json.Unmarshal(f.list, &l); err != nil {
		f.t.Fatal(err)
	}
	for _, p := range paths {
		f.edit2(p, "echo "+p+"\n")
		l.Files[p] = sha256Hex([]byte("echo " + p + "\n"))
		l.ExecFiles = append(l.ExecFiles, p)
	}
	f.list, _ = json.Marshal(l)
	f.pin = sha256Hex(f.list)
	f.pinTx = "# integrity\nv1.2.3 " + f.pin + "\n"
}

func (f *integFx) edit2(p, content string) {
	f.t.Helper()
	full := filepath.Join(f.root, filepath.FromSlash(p))
	_ = os.MkdirAll(filepath.Dir(full), 0o755)
	f.edit(p, content)
}

// Protects GET /api/integrity and `sprint-check integrity`: an edited launcher that is not a gate file used to read "Matches" (t-16f5).
func TestIntegrityEditedLauncherIsFlaggedNotBlocking(t *testing.T) {
	f := newIntegFx(t)
	f.withExec("tools/tkt.cmd", "tools/skills/lib.sh", "tools/sprint") // tools/sprint is a gate file too: it keeps its group
	r := checkIntegrity(f.deps)
	if r.State != integrityVerified || r.Flagged || r.Blocking || !r.ScriptsListed || r.Total != integAll()+2 || r.Match != integAll()+2 {
		t.Fatalf("a clean install counts the scripts once each: %+v", r)
	}
	f.edit("tools/tkt.cmd", "@echo Updated\n")
	os.Remove(filepath.Join(f.root, "tools/skills/lib.sh"))
	r = checkIntegrity(f.deps)
	if f.status(r, "tools/tkt.cmd") != "changed" || f.status(r, "tools/skills/lib.sh") != "missing" || !r.Flagged || r.Blocking || r.Match != integAll() {
		t.Fatalf("an edited and a deleted script are flagged, neither blocks: %+v", r)
	}
	for _, x := range r.Files {
		if (x.Path == "tools/tkt.cmd" || x.Path == "tools/skills/lib.sh") && (x.Group != "scripts" || x.Gate || x.Restore == "") {
			t.Errorf("%s: %+v", x.Path, x)
		}
		if x.Path == "tools/sprint" && (x.Group != "tools" || !x.Gate) {
			t.Errorf("a gate file that is also an executable keeps its group: %+v", x)
		}
	}
	if s := integritySummary(r); !strings.Contains(s, "tools/tkt.cmd differs") {
		t.Errorf("the summary names the first differing file: %q", s)
	}
	f.edit("tools/sprint", "x") // a gate file still blocks
	if r = checkIntegrity(f.deps); !r.Blocking {
		t.Errorf("a changed gate file still blocks: %+v", r)
	}
}

func TestIntegrityListWithoutScriptsAndHostileScriptPath(t *testing.T) {
	f := newIntegFx(t)
	if r := checkIntegrity(f.deps); r.ScriptsListed {
		t.Errorf("a list written before exec_files says so: %+v", r)
	}
	f = newIntegFx(t)
	f.withExec("../outside.sh")
	if r := checkIntegrity(f.deps); r.State != integrityNotChecked || !strings.Contains(r.Reason, "../outside.sh") {
		t.Errorf("an unsafe script path is not-checked, named: %+v", r)
	}
}

// The key names are a contract with scripts/integrity-list.sh (which writes exec_files) and the page (which reads flagged and scripts_listed):
// a test that builds the list by marshaling the same struct cannot see a renamed key, so these use the literal text.
func TestIntegrityExecKeysAreTheScriptsAndThePages(t *testing.T) {
	var l integrityList
	if err := json.Unmarshal([]byte(`{"tag":"v1.2.3","exec_files":["tools/a.sh","tools/b.cmd"]}`), &l); err != nil || len(l.ExecFiles) != 2 {
		t.Fatalf("the release list's key is exec_files: %+v %v", l, err)
	}
	b, _ := json.Marshal(integrityResult{Files: []integrityFile{}, Flagged: true, ScriptsListed: true})
	for _, k := range []string{`"flagged":true`, `"scripts_listed":true`} {
		if !strings.Contains(string(b), k) {
			t.Errorf("the page reads %s: %s", k, b)
		}
	}
}

func TestIntegrityScriptListedTwiceCountsOnce(t *testing.T) {
	f := newIntegFx(t)
	f.withExec("tools/sprint.cmd", "tools/sprint.cmd", "tools/sprint") // a repeat of a gate launcher, and a gate file
	if r := checkIntegrity(f.deps); r.Total != integAll() || r.Match != integAll() {
		t.Fatalf("the gate paths + the manifest, each once (a repeated launcher and a gate file add nothing): %+v", r)
	}
}

// t-ee92: on Windows the close runs through a .cmd launcher that starts the gate file's program, so a changed or deleted launcher blocks
// like its twin (an edited sprint.cmd could run a different script while tools/sprint still matched). tkt.cmd, which starts no gate file, does not.
func TestIntegrityGateLaunchersBlock(t *testing.T) {
	f := newIntegFx(t)
	f.withExec("tools/tkt.cmd")
	for _, p := range []string{"tools/sprint.cmd", "tools/sprint-headless.cmd", "tools/sprint-headless-eval.cmd"} {
		f.edit(p, "@echo different\n")
		r := checkIntegrity(f.deps)
		var x integrityFile
		for _, y := range r.Files {
			if y.Path == p {
				x = y
			}
		}
		if !r.Blocking || !x.Gate || x.Group != "tools" || x.Status != "changed" {
			t.Errorf("an edited %s blocks as a gate file: %+v", p, x)
		}
		os.Remove(filepath.Join(f.root, filepath.FromSlash(p)))
		if r = checkIntegrity(f.deps); !r.Blocking || f.status(r, p) != "missing" {
			t.Errorf("a deleted %s blocks: %+v", p, r.Blocking)
		}
		f.edit(p, "content of "+p+"\n") // back to what the list holds
	}
	f.edit("tools/tkt.cmd", "@echo different\n")
	if r := checkIntegrity(f.deps); r.Blocking || !r.Flagged || f.status(r, "tools/tkt.cmd") != "changed" {
		t.Errorf("a launcher of no gate file is flagged and never blocks: %+v", r)
	}
}
