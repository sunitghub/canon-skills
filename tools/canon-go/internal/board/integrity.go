package board

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"

	"canon/internal/events"

	"canon/internal/common"
)

// Admin > Integrity (t-2af0). Slice 1: do the gate files, the gate prompts and the programs' manifest in this install still have the
// content hash of the release they came from? The hashes are a file published beside the release (integrity-X.Y.Z.json, written by
// scripts/integrity-list.sh), trusted only when its sha256 equals the line for the tag in getcanon.dev's integrity.txt (a file of its own:
// releases.txt keeps its three fields). A verified copy and its pin are saved under CANON_HOME/integrity/ so a check works offline.
// Hash comparison only: a match proves a file is unchanged since the release, not that the release was safe.

const (
	integrityPinURL    = "https://getcanon.dev/integrity.txt"
	integrityAssetBase = "https://github.com/sunitghub/canon-skills/releases/download"
	integrityPinMax    = 1 << 20
	integrityListMax   = 4 << 20
	integrityMaxFiles  = 5000
	// the programs' manifest (tools/cockpit-daemon.sha256): the binaries are themselves checked against it by fetch-daemon at every start
	integrityManifest = "tools/cockpit-daemon.sha256"
)

var (
	integrityVerRe  = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)
	integrityPathRe = regexp.MustCompile(`^[A-Za-z0-9._/@+-]+$`)
	integrityPinRe  = regexp.MustCompile(`^v[0-9]+\.[0-9]+\.[0-9]+ [0-9a-f]{64}$`)
	integrityHexRe  = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// The five things a check can say. Only "verified" counts files; it blocks when a gate file differs. "git-error" (t-591b) blocks too:
// a git install whose git cannot answer cannot show it is at the release, and the caller must not be able to choose that answer.
// No state but "verified" is ever shown green.
const (
	integrityVerified       = "verified"
	integrityNotFromRelease = "not-from-release"
	integrityNotChecked     = "not-checked"
	integrityListPending    = "list-pending"
	integrityGitError       = "git-error"
)

type integrityFile struct {
	Path    string `json:"path"`
	Group   string `json:"group"` // agents | prompts | tools | programs | scripts
	Gate    bool   `json:"gate"`
	Status  string `json:"status"`            // match | changed | missing
	Restore string `json:"restore,omitempty"` // the command that puts it back, for a changed or missing file
}

// integrityAgent is what the page shows about one gate agent: read from the agent file in the install (its own front matter), so it
// describes what is on disk, next to the file's match/changed status.
type integrityAgent struct {
	Name     string `json:"name"`
	File     string `json:"file"`
	GradedBy string `json:"graded_by,omitempty"` // the protocol file the agent follows
	Role     string `json:"role,omitempty"`      // advisory | binding
	Step     string `json:"step,omitempty"`      // t-9b13: the Admin > Model tiers step that picks its model (common.GateAgentStep)
	StepName string `json:"step_label,omitempty"`
	Model    string `json:"model,omitempty"`
	Effort   string `json:"effort,omitempty"`
	Tools    string `json:"tools,omitempty"`
	Writes   string `json:"writes,omitempty"`
	ReadOnly bool   `json:"read_only"`
	Prompt   string `json:"prompt,omitempty"`
}

type integrityResult struct {
	State    string           `json:"state"`
	Tag      string           `json:"tag,omitempty"`
	Reason   string           `json:"reason,omitempty"`
	Source   string           `json:"source,omitempty"` // online | cached
	Files    []integrityFile  `json:"files"`
	Agents   []integrityAgent `json:"agents,omitempty"`
	Match    int              `json:"match"`
	Total    int              `json:"total"`
	Blocking bool             `json:"blocking"` // a gate file or gate prompt differs in a verified install
	// t-16f5: a script or launcher (group scripts) differs (flagged red, never blocking); ScriptsListed is false for a release list written before exec_files.
	Flagged       bool `json:"flagged"`
	ScriptsListed bool `json:"scripts_listed"`
}

type integrityDeps struct {
	root      string // the install: the folder holding VERSION and tools/
	home      string // events.Home(): the saved list lives in <home>/integrity
	pinURL    string
	assetBase string
	online    bool // false: use the saved list when there is one, and go online only when there is none
	get       func(url string, max int64) ([]byte, error)
	atTag     func(root, tag string) (isGit, at bool, err error)
}

type integrityList struct {
	Tag         string            `json:"tag"`
	Commit      string            `json:"commit"`
	GateFiles   []string          `json:"gate_files"`
	GatePrompts []string          `json:"gate_prompts"`
	ExecFiles   []string          `json:"exec_files"`
	Files       map[string]string `json:"files"`
}

func defaultIntegrityDeps(root string, online bool) integrityDeps {
	return integrityDeps{root: root, home: events.Home(), pinURL: integrityPinURL,
		assetBase: integrityAssetBase, online: online, get: httpsGet, atTag: gitAtTag}
}

// httpsGet reads one https URL (a redirect must stay on https) up to max bytes; anything longer is an error, never a cut copy.
func httpsGet(url string, max int64) ([]byte, error) { return httpsGetWith(&http.Client{}, url, max) }

// httpsGetWith is httpsGet through a given client (a test's TLS server needs its own); the redirect rule is always ours.
func httpsGetWith(client *http.Client, url string, max int64) ([]byte, error) {
	if !strings.HasPrefix(url, "https://") {
		return nil, fmt.Errorf("not an https address")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	c := *client
	c.CheckRedirect = func(r *http.Request, via []*http.Request) error {
		if r.URL.Scheme != "https" || len(via) > 5 {
			return errors.New("redirect refused")
		}
		return nil
	}
	resp, err := c.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, max+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > max {
		return nil, fmt.Errorf("larger than %d bytes", max)
	}
	return b, nil
}

// cleanGitEnv is the process environment with every GIT_* variable removed and the system git config off (t-591b): GIT_DIR,
// GIT_COMMON_DIR, GIT_OBJECT_DIRECTORY and the like would let the caller choose which repository answers for the install.
func cleanGitEnv() []string {
	env := []string{}
	for _, kv := range os.Environ() {
		if !strings.HasPrefix(strings.ToUpper(kv), "GIT_") {
			env = append(env, kv)
		}
	}
	return append(env, "GIT_CONFIG_NOSYSTEM=1")
}

// gitAtTag: in a git install, is HEAD exactly the release tag's commit? A zip install has no .git and counts as a release install.
// git runs with cleanGitEnv. Any git failure is an error (a git-error state that blocks), except the tag simply not being in this clone.
func gitAtTag(root, tag string) (bool, bool, error) {
	if _, err := os.Lstat(filepath.Join(root, ".git")); err != nil {
		return false, true, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// quiet is true when git exited 1 and printed nothing: rev-parse -q --verify's "no such ref", the one failure that is an answer
	run := func(args ...string) (out string, quiet bool, err error) {
		cmd := exec.CommandContext(ctx, "git", append([]string{"-C", root}, args...)...)
		// the ceiling stops git at the install: a .git it cannot read is an error, never a parent repository answering for it
		cmd.Env = append(cleanGitEnv(), "GIT_CEILING_DIRECTORIES="+filepath.Dir(root))
		b, err := cmd.Output()
		if err != nil {
			var ee *exec.ExitError
			if errors.As(err, &ee) {
				if msg := strings.TrimSpace(string(ee.Stderr)); msg != "" {
					return "", false, fmt.Errorf("%w: %s", err, msg)
				}
				return "", ee.ExitCode() == 1, err
			}
			return "", false, err
		}
		return strings.TrimSpace(string(b)), false, nil
	}
	head, _, err := run("rev-parse", "-q", "--verify", "HEAD^{commit}")
	if err != nil {
		return true, false, err
	}
	tagCommit, quiet, err := run("rev-parse", "-q", "--verify", "refs/tags/"+tag+"^{commit}")
	if quiet {
		return true, false, nil // the tag is not in this clone: not at it
	}
	if err != nil {
		return true, false, err
	}
	return true, head == tagCommit, nil
}

func sha256Hex(b []byte) string { s := sha256.Sum256(b); return hex.EncodeToString(s[:]) }

func hashFile(path string) (string, string) { // hash, status ("" when readable)
	fi, err := os.Lstat(path)
	if err != nil {
		return "", "missing"
	}
	if !fi.Mode().IsRegular() { // a link or a folder where a file belongs is a change
		return "", "changed"
	}
	f, err := os.Open(path)
	if err != nil {
		return "", "missing"
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", "changed"
	}
	return hex.EncodeToString(h.Sum(nil)), ""
}

// pinFor reads integrity.txt: the one distinct, well-formed line for the tag (found=false when there is none).
func pinFor(body []byte, tag string) (pin string, found bool, err error) {
	if bytes.IndexByte(body, 0) >= 0 {
		return "", false, errors.New("integrity.txt contains a NUL byte")
	}
	seen := map[string]bool{}
	for _, line := range strings.Split(string(body), "\n") {
		line = strings.TrimRight(line, "\r")
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		f := strings.Fields(line)
		if len(f) == 0 || f[0] != tag {
			continue
		}
		if !integrityPinRe.MatchString(line) {
			return "", false, fmt.Errorf("a malformed line for %s in integrity.txt", tag)
		}
		seen[f[1]] = true
		pin = f[1]
	}
	switch len(seen) {
	case 0:
		return "", false, nil
	case 1:
		return pin, true, nil
	}
	return "", false, fmt.Errorf("integrity.txt lists %s twice with different hashes", tag)
}

func (d integrityDeps) cachePaths(tag string) (list, pin string) {
	dir := filepath.Join(d.home, "integrity")
	return filepath.Join(dir, tag+".json"), filepath.Join(dir, tag+".pin")
}

func (d integrityDeps) readCache(tag string) ([]byte, bool) {
	lp, pp := d.cachePaths(tag)
	b, err1 := os.ReadFile(lp)
	p, err2 := os.ReadFile(pp)
	if err1 != nil || err2 != nil || int64(len(b)) > integrityListMax {
		return nil, false
	}
	pin := strings.TrimSpace(string(p))
	if !integrityHexRe.MatchString(pin) || sha256Hex(b) != pin { // the saved list no longer equals the pin it was saved under
		return nil, false
	}
	return b, true
}

func (d integrityDeps) writeCache(tag string, list []byte, pin string) {
	lp, pp := d.cachePaths(tag)
	if os.MkdirAll(filepath.Dir(lp), 0o700) != nil {
		return
	}
	put := func(path string, data []byte) {
		tmp := path + ".tmp"
		if os.WriteFile(tmp, data, 0o600) == nil && os.Rename(tmp, path) != nil {
			_ = os.Remove(tmp)
		}
	}
	put(lp, list)
	put(pp, []byte(pin+"\n"))
}

// loadList returns a verified list for the tag: the saved copy when it is still equal to its pin (unless the caller asked to go
// online), else fetched and checked against integrity.txt. state is "" on success.
func (d integrityDeps) loadList(tag, ver string) (list []byte, source, state, reason string) {
	if !d.online {
		if b, ok := d.readCache(tag); ok {
			return b, "cached", "", ""
		}
	}
	body, err := d.get(d.pinURL, integrityPinMax)
	if err != nil {
		if b, ok := d.readCache(tag); ok {
			return b, "cached", "", ""
		}
		return nil, "", integrityNotChecked, "cannot read " + d.pinURL + " (" + err.Error() + ") and no list is saved on this machine"
	}
	pin, found, err := pinFor(body, tag)
	if err != nil {
		return nil, "", integrityNotChecked, err.Error()
	}
	if !found {
		if b, ok := d.readCache(tag); ok {
			return b, "cached", "", ""
		}
		return nil, "", integrityListPending, tag + " has no line in integrity.txt yet"
	}
	list, err = d.get(d.assetBase+"/"+tag+"/integrity-"+ver+".json", integrityListMax)
	if err != nil {
		if b, ok := d.readCache(tag); ok {
			return b, "cached", "", ""
		}
		return nil, "", integrityNotChecked, "cannot read the list for " + tag + " (" + err.Error() + ")"
	}
	if sha256Hex(list) != pin {
		return nil, "", integrityNotChecked, "the list for " + tag + " does not match its published hash; it was not used"
	}
	d.writeCache(tag, list, pin)
	return list, "online", "", ""
}

func validRel(p string) bool {
	return integrityPathRe.MatchString(p) && !strings.HasPrefix(p, "/") && !strings.Contains(p, "..") && !strings.Contains(p, "//")
}

func integrityGroup(p string, prompt bool) string {
	switch {
	case p == integrityManifest:
		return "programs"
	case strings.HasPrefix(p, "agents/"):
		return "agents"
	case prompt:
		return "prompts"
	}
	return "tools"
}

// checkIntegrity decides the install's state and, for a verified one, compares the slice-1 files with the list.
func checkIntegrity(d integrityDeps) integrityResult {
	res := checkIntegrityCore(d)
	if res.State != integrityVerified {
		res.Files, res.Agents = unverifiedPreview(d.root)
	}
	return res
}

// The slice-1 paths, used only to LIST files when no verified list exists (a main install, an offline run): every row says
// "unchecked", none is ever shown as matching. The paths a check compares always come from the verified list, never from here.
// tests read scripts/integrity-list.sh and fail when these drift from its GATE_FILES and GATE_PROMPTS.
var (
	previewGateFiles   = []string{"tools/sprint", "tools/gate-snapshot.sh", "tools/subagent-log.sh", "tools/evidence.sh", "tools/sprint-headless", "tools/sprint-headless-eval", "tools/gate-model.sh", "tools/callers.sh", "tools/close-lib.sh", "tools/sprint.cmd", "tools/sprint-headless.cmd", "tools/sprint-headless-eval.cmd"}
	previewGatePrompts = []string{"agents/canon-reviewer.md", "agents/canon-evaluator.md", "agents/canon-spec-checker.md", "skills/sprint/reference/review.md", "skills/sprint/reference/eval.md", "skills/sprint/reference/spec-check.md", "skills/sprint/reference/shared-gate-protocol.md", "skills/sprint/reference/visual-verify.md"}
)

func unverifiedPreview(root string) ([]integrityFile, []integrityAgent) {
	files := []integrityFile{}
	if r, err := filepath.EvalSymlinks(root); err == nil {
		root = r
	} else {
		return files, nil
	}
	var agents []integrityAgent
	add := func(p string, prompt bool) {
		files = append(files, integrityFile{Path: p, Group: integrityGroup(p, prompt), Gate: true, Status: "unchecked"})
		if strings.HasPrefix(p, "agents/") {
			agents = append(agents, readAgent(root, p))
		}
	}
	for _, p := range previewGateFiles {
		add(p, false)
	}
	for _, p := range previewGatePrompts {
		add(p, true)
	}
	files = append(files, integrityFile{Path: integrityManifest, Group: "programs", Status: "unchecked"})
	return files, agents
}

func checkIntegrityCore(d integrityDeps) integrityResult {
	res := integrityResult{Files: []integrityFile{}}
	root, err := filepath.EvalSymlinks(d.root)
	if err != nil {
		res.State, res.Reason = integrityNotFromRelease, "cannot read the install folder"
		return res
	}
	d.root = root
	vb, _ := os.ReadFile(filepath.Join(root, "VERSION"))
	ver := strings.TrimSpace(string(vb))
	if !integrityVerRe.MatchString(ver) {
		res.State, res.Reason = integrityNotFromRelease, "this folder has no release version"
		return res
	}
	tag := "v" + ver
	res.Tag = tag
	if tb, _ := os.ReadFile(filepath.Join(trackDir(root), ".canon-track")); strings.TrimSpace(string(tb)) == "main" {
		res.State, res.Reason = integrityNotFromRelease, "this install follows main: there is no released copy to compare with"
		return res
	}
	isGit, at, err := d.atTag(root, tag)
	if err != nil { // t-591b: git failed in a git install, so nothing shows it is at the tag: block, never "not from a release"
		res.State, res.Blocking = integrityGitError, true
		res.Reason = "git cannot read this install (" + err.Error() + "); fix git for this folder (for \"dubious ownership\": git config --global --add safe.directory " + shellQuote(root) + "), then check again"
		return res
	}
	if isGit && !at {
		res.State, res.Reason = integrityNotFromRelease, "this checkout is not exactly at "+tag
		return res
	}
	raw, source, state, reason := d.loadList(tag, ver)
	if state != "" {
		res.State, res.Reason = state, reason
		return res
	}
	var l integrityList
	if err := json.Unmarshal(raw, &l); err != nil || l.Tag != tag || len(l.Files) == 0 || len(l.Files) > integrityMaxFiles {
		res.State, res.Reason = integrityNotChecked, "the list for "+tag+" is not one canon can read"
		return res
	}
	gate, prompt := map[string]bool{}, map[string]bool{}
	var paths []string
	for _, p := range l.GateFiles {
		gate[p] = true
		paths = append(paths, p)
	}
	for _, p := range l.GatePrompts {
		gate[p], prompt[p] = true, true
		paths = append(paths, p)
	}
	paths = append(paths, integrityManifest)
	seen := map[string]bool{}
	for _, p := range paths {
		seen[p] = true
	}
	for _, p := range l.ExecFiles { // t-16f5: every file the release says an install can run, after the gate files so a gate file keeps its group
		if !seen[p] {
			seen[p] = true
			paths = append(paths, p)
		}
	}
	res.ScriptsListed = len(l.ExecFiles) > 0
	res.State, res.Source = integrityVerified, source
	_, gitErr := os.Lstat(filepath.Join(root, ".git")) // nil: a git checkout
	for _, p := range paths {
		want, ok := l.Files[p]
		if !validRel(p) || !ok || !integrityHexRe.MatchString(want) {
			res.State, res.Reason = integrityNotChecked, "the list for "+tag+" names a file canon cannot check: "+p
			res.Files, res.Match, res.Total, res.Blocking = []integrityFile{}, 0, 0, false
			return res
		}
		f := integrityFile{Path: p, Group: integrityGroup(p, prompt[p]), Gate: gate[p]}
		if !gate[p] && p != integrityManifest && !strings.HasPrefix(p, "agents/") {
			f.Group = "scripts"
		}
		got, st := hashFile(filepath.Join(root, filepath.FromSlash(p)))
		switch {
		case st != "":
			f.Status = st
		case got == want:
			f.Status = "match"
		default:
			f.Status = "changed"
		}
		if f.Status == "match" {
			res.Match++
		} else {
			if f.Group == "scripts" {
				res.Flagged = true
			}
			f.Restore = restoreCommand(root, p, gitErr == nil, trackDir(root) != root, runtime.GOOS)
			if f.Gate {
				res.Blocking = true
			}
		}
		res.Files = append(res.Files, f)
	}
	res.Total = len(res.Files)
	for _, f := range res.Files {
		if f.Group == "agents" {
			res.Agents = append(res.Agents, readAgent(root, f.Path))
		}
	}
	return res
}

// readAgent reads an agent file's front matter and prompt for display (64 KB at most; a file that cannot be read gives a bare card).
func readAgent(root, rel string) integrityAgent {
	a := integrityAgent{File: rel, Name: strings.TrimSuffix(filepath.Base(rel), ".md")}
	if st := common.GateAgentStep[a.Name]; st != "" { // t-9b13: by file name, so even a bare card says which Admin step picks its model
		a.Step, a.StepName = st, common.TierStepLabel[st]
	}
	fh, err := os.Open(filepath.Join(root, filepath.FromSlash(rel)))
	if err != nil {
		return a
	}
	defer fh.Close()
	b, _ := io.ReadAll(io.LimitReader(fh, 64<<10))
	lines := strings.Split(strings.ReplaceAll(string(b), "\r\n", "\n"), "\n")
	if len(lines) == 0 || lines[0] != "---" {
		return a
	}
	end := 1
	for ; end < len(lines) && lines[end] != "---"; end++ {
		k, v, ok := strings.Cut(lines[end], ": ")
		if !ok {
			continue
		}
		switch k {
		case "name":
			a.Name = v
		case "model":
			a.Model = v
		case "effort":
			a.Effort = v
		case "tools":
			a.Tools = v
		case "writes":
			a.Writes = v
		case "graded-by":
			a.GradedBy = v
		case "description":
			switch d := strings.ToLower(v); {
			case strings.Contains(d, "binding"):
				a.Role = "binding"
			case strings.Contains(d, "advisory"):
				a.Role = "advisory"
			}
		}
	}
	a.ReadOnly = a.Tools != "" && !strings.Contains(a.Tools, "Edit") && !strings.Contains(a.Tools, "Write")
	var body []string
	for _, l := range lines[min(end+1, len(lines)):] {
		if !strings.HasPrefix(l, "<!-- canon:agent") {
			body = append(body, l)
		}
	}
	a.Prompt = strings.TrimSpace(strings.Join(body, "\n"))
	return a
}

// trackDir is the folder that holds the install's .canon-track marker (t-cb66): in the versioned layout (root is <home>/packages/<name>
// and <home>/current is a link, the rule install_home in tools/canon uses) that is the home; a flat or developer clone holds its own.
// Never CANON_HOME: the marker belongs to the install that runs, not to whichever home the caller names.
func trackDir(root string) string {
	if pk := filepath.Dir(root); filepath.Base(pk) == "packages" {
		home := filepath.Dir(pk)
		if fi, err := os.Lstat(filepath.Join(home, "current")); err == nil && fi.Mode()&os.ModeSymlink != 0 {
			return home
		}
	}
	return root
}

// installShLine is what `canon update` prints for a flat install on a system with no installer to re-run (tools/canon update_without_git).
const installShLine = "curl -fsSL https://raw.githubusercontent.com/sunitghub/canon-skills/main/install.sh | bash"

// restoreCommand is the command that puts a changed or missing file back, by what the install is (t-a582): a git checkout restores from
// git; a versioned release package is repaired by `canon update --reinstall`, which refuses everything else; a flat zip install is
// updated by re-running its installer, which is what a plain `canon update` does on Windows (the user ran it on the VM and the edited
// file came back). Pure, so every layout and OS is tested on any machine.
func restoreCommand(root, path string, hasGit, versioned bool, goos string) string {
	switch {
	case hasGit:
		return "git -C " + shellQuote(root) + " checkout -- " + path
	case versioned:
		return "canon update --reinstall"
	case goos == "windows":
		return "canon update"
	}
	return installShLine
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// integrityRoot is the install this binary belongs to: SPRINT_CHECK_ROOT is a project, not the install, so it is the executable's own
// tools folder's parent (the same rule main uses for toolsDir).
func integrityRoot() string {
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	return filepath.Dir(installToolsDir(exe))
}

func parseIntegrityArgs(args []string) (asJSON, gate, online, ok bool) {
	for _, a := range args {
		switch a {
		case "--json":
			asJSON = true
		case "--gate":
			gate = true
		case "--online":
			online = true
		default:
			return false, false, false, false
		}
	}
	return asJSON, gate, online, true
}

// integrityCLI is `sprint-check integrity [--json] [--gate] [--online]`: --gate exits 3 when the state is verified and a gate file or
// prompt differs, or the state is git-error (t-591b); every other outcome exits 0 (a missing list, an offline run or a main install never
// blocks a close).
func integrityCLI(args []string, stdout, stderr io.Writer) int {
	asJSON, gate, online, ok := parseIntegrityArgs(args)
	if !ok {
		fmt.Fprintln(stderr, "usage: sprint-check integrity [--json] [--gate] [--online]")
		return 2
	}
	return integrityRun(asJSON, gate, defaultIntegrityDeps(integrityRoot(), online), stdout)
}

func integrityRun(asJSON, gate bool, d integrityDeps, stdout io.Writer) int {
	res := checkIntegrity(d)
	if asJSON {
		b, _ := json.Marshal(res)
		fmt.Fprintln(stdout, string(b))
	} else {
		fmt.Fprintln(stdout, integritySummary(res))
	}
	if gate && res.Blocking {
		for _, f := range res.Files {
			if res.State == integrityVerified && f.Gate && f.Status != "match" { // a git-error's rows are the unchecked preview: its summary says why
				fmt.Fprintf(stdout, "  %s: %s. Put it back: %s\n", f.Path, f.Status, f.Restore)
			}
		}
		return 3
	}
	return 0
}

func integritySummary(r integrityResult) string {
	switch r.State {
	case integrityVerified:
		if r.Blocking {
			return fmt.Sprintf("integrity: a gate file or gate prompt differs from release %s (%d of %d files match)", r.Tag, r.Match, r.Total)
		}
		if r.Flagged {
			return fmt.Sprintf("integrity: %d of %d files match release %s; %s differs", r.Match, r.Total, r.Tag, firstDiffering(r))
		}
		return fmt.Sprintf("integrity: %d of %d files match release %s", r.Match, r.Total, r.Tag)
	default:
		return fmt.Sprintf("integrity: %s (%s)", r.State, r.Reason)
	}
}

func firstDiffering(r integrityResult) string {
	for _, f := range r.Files {
		if f.Status != "match" {
			return f.Path
		}
	}
	return "a file"
}
