// Package settings reads and writes a small, closed set of settings kept in two JSON files (t-dba0): a SHARED file the user (or a
// repo) hand-edits and commits, and a LOCAL file that is personal and the only one this package ever writes. Precedence is
// default < shared < local. A key outside the schema is never read; the shared file is untrusted input (a cloned repo supplies it),
// so only keys the schema marks Shareable may come from it. The package takes the file paths and the schema as arguments: a
// project uses `.canon/`, an install-wide file (t-3137) gives its own paths and keys.
package settings

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

const (
	// MaxFileBytes and MaxDepth bound what a settings file may be: a hostile one cannot exhaust memory. Over either is "malformed".
	MaxFileBytes = 64 << 10
	MaxDepth     = 8

	SourceDefault = "default"
	SourceShared  = "shared"
	SourceLocal   = "local"
)

// Key is one setting: how a value is checked and normalised, whether a shared (repo-controlled) file may set it, and its default.
type Key struct {
	Validate  func(v any) (any, error)
	Shareable bool
	Default   any
}

// Schema maps a dotted key ("terminal.paging") to its definition. It is closed: a key not in it does not exist.
type Schema map[string]Key

// Set is one settings set. Shared and Local are file paths; "" means that file does not exist for this set.
type Set struct {
	Schema        Schema
	Shared, Local string
}

// Value is a setting's effective value and where it came from.
type Value struct {
	V      any
	Source string
}

// Result is the merged settings plus anything ignored on the way (an invalid value, a key the shared file may not set).
type Result struct {
	Values   map[string]Value
	Warnings []string
}

// FileError says a file cannot be used: it is malformed, too large, too deep, or a symlink. The name is the last two path
// elements (".canon/settings.local.json"), never an absolute path.
type FileError struct {
	File   string
	Reason string
}

func (e *FileError) Error() string { return fmt.Sprintf("%s: %s", e.File, e.Reason) }

func shortName(p string) string {
	return filepath.ToSlash(filepath.Join(filepath.Base(filepath.Dir(p)), filepath.Base(p)))
}

// readDoc loads one file as a JSON object. A missing file is an empty object; a symlink, an oversized or too deeply nested file,
// invalid JSON, or JSON that is not an object is a *FileError (the file is never rewritten by a caller that got one).
func readDoc(path string) (map[string]any, error) {
	if path == "" {
		return map[string]any{}, nil
	}
	fi, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]any{}, nil
	}
	if err != nil {
		return nil, &FileError{shortName(path), "cannot be read"}
	}
	if fi.Mode()&os.ModeSymlink != 0 {
		return nil, &FileError{shortName(path), "is a symlink; settings files must be plain files"}
	}
	if !fi.Mode().IsRegular() {
		return nil, &FileError{shortName(path), "is not a regular file"}
	}
	if fi.Size() > MaxFileBytes {
		return nil, &FileError{shortName(path), fmt.Sprintf("is larger than %d KB", MaxFileBytes>>10)}
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, &FileError{shortName(path), "cannot be read"}
	}
	if len(bytes.TrimSpace(b)) == 0 {
		return map[string]any{}, nil
	}
	var v any
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.UseNumber() // numbers keep their digits when a key this package does not own is written back
	if err := dec.Decode(&v); err != nil {
		return nil, &FileError{shortName(path), "is not valid JSON"}
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) { // nothing but whitespace may follow the one value
		return nil, &FileError{shortName(path), "is not valid JSON"}
	}
	m, ok := v.(map[string]any)
	if !ok {
		return nil, &FileError{shortName(path), "is not a JSON object"}
	}
	if depth(m) > MaxDepth {
		return nil, &FileError{shortName(path), fmt.Sprintf("is nested deeper than %d levels", MaxDepth)}
	}
	return m, nil
}

func depth(v any) int {
	var kids []any
	switch x := v.(type) {
	case map[string]any:
		for _, c := range x {
			kids = append(kids, c)
		}
	case []any:
		kids = x
	default:
		return 0
	}
	d := 0
	for _, c := range kids {
		if n := depth(c); n > d {
			d = n
		}
	}
	return d + 1
}

// lookup finds a dotted key in a nested document.
func lookup(doc map[string]any, key string) (any, bool) {
	var cur any = doc
	for _, part := range strings.Split(key, ".") {
		m, ok := cur.(map[string]any)
		if !ok {
			return nil, false
		}
		if cur, ok = m[part]; !ok {
			return nil, false
		}
	}
	return cur, true
}

// assign sets a dotted key in a nested document, creating objects on the way and keeping every other key as it was.
func assign(doc map[string]any, key string, v any) error {
	parts := strings.Split(key, ".")
	cur := doc
	for _, part := range parts[:len(parts)-1] {
		next, ok := cur[part].(map[string]any)
		if !ok {
			if _, exists := cur[part]; exists {
				return fmt.Errorf("%s: %q is not an object in this file", key, part)
			}
			next = map[string]any{}
			cur[part] = next
		}
		cur = next
	}
	cur[parts[len(parts)-1]] = v
	return nil
}

func (s Set) keys() []string {
	ks := make([]string, 0, len(s.Schema))
	for k := range s.Schema {
		ks = append(ks, k)
	}
	sort.Strings(ks)
	return ks
}

// Load merges defaults, the shared file and the local file. A malformed or unreadable file is an error naming it. A value that
// fails its key's check, or a key the shared file may not set, is ignored and reported in Warnings.
func (s Set) Load() (Result, error) {
	shared, err := readDoc(s.Shared)
	if err != nil {
		return Result{}, err
	}
	local, err := readDoc(s.Local)
	if err != nil {
		return Result{}, err
	}
	res := Result{Values: map[string]Value{}}
	for _, k := range s.keys() {
		def := s.Schema[k]
		res.Values[k] = Value{def.Default, SourceDefault}
		for _, f := range []struct {
			doc    map[string]any
			path   string
			source string
		}{{shared, s.Shared, SourceShared}, {local, s.Local, SourceLocal}} {
			raw, ok := lookup(f.doc, k)
			if !ok {
				continue
			}
			if f.source == SourceShared && !def.Shareable {
				res.Warnings = append(res.Warnings, fmt.Sprintf("%s: %s may not be set in a shared file; ignored (set it in the local file)", shortName(f.path), k))
				continue
			}
			if n, isNum := raw.(json.Number); isNum { // validators see a float64, as they do for a request body
				if f, ferr := n.Float64(); ferr == nil {
					raw = f
				}
			}
			v, err := def.Validate(raw)
			if err != nil {
				res.Warnings = append(res.Warnings, fmt.Sprintf("%s: %s: %v; ignored", shortName(f.path), k, err))
				continue
			}
			res.Values[k] = Value{v, f.source}
		}
	}
	return res, nil
}

// SetLocal validates value for key, changes that one key in the LOCAL file (every other key kept) and returns the merged settings.
// It refuses an unknown key, a bad value, a missing local path, and a local file that is malformed or a symlink (left untouched).
// The write is a temp file in the same folder (mode 0600) renamed over the target: a reader never sees half a file, and a symlink
// target is replaced, never followed.
func (s Set) SetLocal(key string, value any) (Result, error) {
	def, ok := s.Schema[key]
	if !ok {
		return Result{}, fmt.Errorf("unknown setting %q", key)
	}
	if s.Local == "" {
		return Result{}, errors.New("no local settings file for this set")
	}
	v, err := def.Validate(value)
	if err != nil {
		return Result{}, fmt.Errorf("%s: %v", key, err)
	}
	doc, err := readDoc(s.Local)
	if err != nil {
		return Result{}, err
	}
	if err := assign(doc, key, v); err != nil {
		return Result{}, err
	}
	dir := filepath.Dir(s.Local)
	if fi, err := os.Lstat(dir); err == nil && fi.Mode()&os.ModeSymlink != 0 {
		return Result{}, &FileError{filepath.Base(dir), "is a symlink; settings must live in a plain folder"}
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false) // < and & stay as they were written
	enc.SetIndent("", "  ")
	if err := enc.Encode(doc); err != nil {
		return Result{}, err
	}
	body := bytes.TrimRight(buf.Bytes(), "\n")
	if len(body)+1 > MaxFileBytes { // never write a file this package would then refuse to read
		return Result{}, fmt.Errorf("%s would be larger than %d KB with this change; trim it by hand first", shortName(s.Local), MaxFileBytes>>10)
	}
	if err := os.Mkdir(dir, 0o755); err != nil && !errors.Is(err, os.ErrExist) { // one level only: a missing project folder is not recreated
		return Result{}, fmt.Errorf("cannot create %s: is the project folder still there?", filepath.Base(dir))
	}
	tmp, err := os.CreateTemp(dir, ".settings-*.tmp")
	if err != nil {
		return Result{}, fmt.Errorf("cannot write %s", shortName(s.Local))
	}
	tmpName := tmp.Name()
	_, werr := tmp.Write(append(body, '\n'))
	if serr := tmp.Sync(); werr == nil {
		werr = serr
	}
	if cerr := tmp.Close(); werr == nil {
		werr = cerr
	}
	if werr == nil {
		werr = os.Rename(tmpName, s.Local)
	}
	if werr != nil {
		os.Remove(tmpName)
		return Result{}, fmt.Errorf("cannot write %s", shortName(s.Local))
	}
	return s.Load()
}

// IgnoreInGit adds rel (a path relative to root) to the repository's own info/exclude once, so a personal file stays out of
// `git status` without any tracked file changing. No git, or a root that is not in a repository, is nil; a symlinked exclude is refused.
func IgnoreInGit(root, rel string) error {
	out, err := exec.Command("git", "-C", root, "rev-parse", "--git-path", "info/exclude").Output()
	if err != nil {
		return nil
	}
	p := strings.TrimSpace(string(out))
	if p == "" {
		return nil
	}
	// a project below the repository's top (a monorepo folder) is excluded by its path from the top, which is what exclude patterns mean
	pre, err := exec.Command("git", "-C", root, "rev-parse", "--show-prefix").Output()
	if err != nil {
		return nil
	}
	rel = filepath.ToSlash(strings.TrimSpace(string(pre))) + filepath.ToSlash(rel)
	if !filepath.IsAbs(p) {
		p = filepath.Join(root, p)
	}
	if fi, err := os.Lstat(p); err == nil {
		if fi.Mode()&os.ModeSymlink != 0 {
			return &FileError{shortName(p), "is a symlink; not edited"}
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil
	}
	line := filepath.ToSlash(rel)
	b, _ := os.ReadFile(p)
	for _, l := range strings.Split(string(b), "\n") {
		if strings.TrimSpace(l) == line {
			return nil
		}
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return nil
	}
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o644)
	if err != nil {
		return nil
	}
	defer f.Close()
	prefix := ""
	if len(b) > 0 && !bytes.HasSuffix(b, []byte("\n")) {
		prefix = "\n"
	}
	_, err = f.WriteString(prefix + line + "\n")
	return err
}

// Paging is terminal.paging: "auto" (the screen's height), "off" (never pause), or a whole number of lines from MinPaging to MaxPaging.
const (
	MinPaging = 5
	MaxPaging = 500
)

func validatePaging(v any) (any, error) {
	bad := fmt.Errorf("must be \"auto\", \"off\" or a whole number of lines from %d to %d", MinPaging, MaxPaging)
	switch x := v.(type) {
	case string:
		if x == "auto" || x == "off" {
			return x, nil
		}
	case float64:
		if x == math.Trunc(x) && x >= MinPaging && x <= MaxPaging {
			return int(x), nil
		}
	case int:
		if x >= MinPaging && x <= MaxPaging {
			return x, nil
		}
	case json.Number:
		if n, err := x.Int64(); err == nil && n >= MinPaging && n <= MaxPaging {
			return int(n), nil
		}
	}
	return nil, bad
}

// RemoteControlKey is claude.remote_control (t-9c10): Cockpit claude sessions in the project start with Remote Control on. It exposes
// a session to the person's Claude account, so it is never Shareable: a cloned repo's settings.json cannot turn it on.
const RemoteControlKey = "claude.remote_control"

// t-1a63: a Cockpit claude session that holds at least FreshMinKey tokens when its close (FreshCloseKey) or its build (FreshBuildKey)
// begins is cleared and continues from the ticket files.
const (
	FreshCloseKey = "claude.fresh_close"
	FreshBuildKey = "claude.fresh_build"
	FreshMinKey   = "claude.fresh_min_tokens"
)

func validateFreshMin(v any) (any, error) {
	n := 0.0
	switch x := v.(type) {
	case float64:
		n = x
	case int:
		n = float64(x)
	case json.Number:
		n, _ = x.Float64()
	}
	switch n {
	case 150000, 250000, 350000, 600000:
		return int(n), nil
	}
	return nil, errors.New("must be 150000, 250000, 350000 or 600000")
}

// Fresh is the project's fresh-session choice: the stages allowed ("close", "close,build", "build", or "" when both are off) and the
// token limit. A settings file that cannot be used allows none, with the error.
func Fresh(root string) (stages string, min int, err error) {
	res, err := ProjectSet(root).Load()
	if err != nil {
		return "", 0, err
	}
	var on []string
	for _, k := range []struct{ key, stage string }{{FreshCloseKey, "close"}, {FreshBuildKey, "build"}} {
		if b, _ := res.Values[k.key].V.(bool); b {
			on = append(on, k.stage)
		}
	}
	min, _ = res.Values[FreshMinKey].V.(int)
	return strings.Join(on, ","), min, nil
}

// ProjectSet is the settings of one project: `.canon/settings.json` (shared) and `.canon/settings.local.json` (local).
func ProjectSet(root string) Set {
	return Set{
		Schema: Schema{
			"terminal.paging": {Validate: validatePaging, Shareable: true, Default: "auto"},
			RemoteControlKey:  {Validate: validateBool, Shareable: false, Default: false},
			FreshCloseKey:     {Validate: validateBool, Shareable: false, Default: true},
			FreshBuildKey:     {Validate: validateBool, Shareable: false, Default: false},
			FreshMinKey:       {Validate: validateFreshMin, Shareable: false, Default: 150000},
		},
		Shared: filepath.Join(root, ".canon", "settings.json"),
		Local:  filepath.Join(root, ".canon", "settings.local.json"),
	}
}

// Remote Control states (t-9c10): what the daemon does for a claude session in a project, and the value of session.remote_control's state.
const (
	RemoteOn             = "on"
	RemoteOff            = "off"
	RemoteRefusedTracked = "refused-tracked" // git tracks the local file: a clone could have turned the switch on
	RemoteRefusedUnknown = "refused-unknown" // cannot be verified: .canon is a symlink, or git is here but would not say (untrusted folder, any other failure)
)

// RemoteControl is the project's claude.remote_control decision. "on" only when the LOCAL file says true and git POSITIVELY says it
// does not track that file (a repo could commit it, which would turn the switch on for whoever clones it); tracked is
// "refused-tracked", and any git answer other than a clean yes or no is "refused-unknown": the switch fails closed. A folder that is
// not a git repository, or a machine without git (a project for people without git, t-5a4b), has nothing to track: honored. A
// missing, malformed or unreadable settings file is "off" with the error.
func RemoteControl(root string) (string, error) {
	res, err := ProjectSet(root).Load()
	if err != nil {
		return RemoteOff, err
	}
	v := res.Values[RemoteControlKey]
	if on, _ := v.V.(bool); !on || v.Source != SourceLocal {
		return RemoteOff, nil
	}
	// a repo can commit .canon as a symlink to a tracked folder: git then calls the path below it "not tracked", so look first
	if fi, err := os.Lstat(filepath.Join(root, ".canon")); err != nil || fi.Mode()&os.ModeSymlink != 0 {
		return RemoteRefusedUnknown, nil
	}
	if _, err := exec.LookPath("git"); err != nil {
		return RemoteOn, nil
	}
	git := func(args ...string) (code int, out, msg string) {
		c := exec.Command("git", append([]string{"-C", root}, args...)...)
		// GIT_*_PATHSPECS would change what ":(icase)" means (LITERAL makes it a plain name that matches nothing: "untracked")
		c.Env = []string{"LC_ALL=C"}
		for _, kv := range os.Environ() {
			if name, _, _ := strings.Cut(strings.ToUpper(kv), "="); !strings.HasSuffix(name, "_PATHSPECS") || !strings.HasPrefix(name, "GIT_") { // Windows env names are case-insensitive
				c.Env = append(c.Env, kv)
			}
		}
		var stdout, stderr bytes.Buffer
		c.Stdout, c.Stderr = &stdout, &stderr
		err := c.Run()
		var ee *exec.ExitError
		switch {
		case err == nil:
			return 0, stdout.String(), ""
		case errors.As(err, &ee):
			return ee.ExitCode(), "", stderr.String()
		}
		return -1, "", err.Error()
	}
	switch code, _, msg := git("rev-parse", "--is-inside-work-tree"); {
	case code == 0:
	case strings.Contains(msg, "not a git repository"):
		return RemoteOn, nil
	default:
		return RemoteRefusedUnknown, nil
	}
	// icase: on a case-insensitive disk (macOS, Windows) a repo can track .Canon/Settings.Local.json, the same file as ours, which an
	// exact pathspec would call untracked. No --error-unmatch: a clean answer is empty (untracked) or a path (tracked).
	code, out, _ := git("ls-files", "-z", "--", ":(icase)"+LocalRel)
	switch {
	case code != 0:
		return RemoteRefusedUnknown, nil
	case out != "":
		return RemoteRefusedTracked, nil
	}
	return RemoteOn, nil
}

// LocalRel is the local file's path relative to the project root (what IgnoreInGit takes).
const LocalRel = ".canon/settings.local.json"

// RetentionKey is log.retention_days: how many days the activity log keeps (t-3137). Only these three are offered.
const (
	RetentionKey     = "log.retention_days"
	RetentionDefault = 30
	CompressKey      = "log.compress" // gzip sealed day files older than 7 days; on by default
)

func validateBool(v any) (any, error) {
	if b, ok := v.(bool); ok {
		return b, nil
	}
	return nil, fmt.Errorf("must be true or false")
}

func validateRetention(v any) (any, error) {
	bad := fmt.Errorf("must be 30, 90 or 365 days")
	var n float64
	switch x := v.(type) {
	case float64:
		n = x
	case int:
		n = float64(x)
	case json.Number:
		f, err := x.Float64()
		if err != nil {
			return nil, bad
		}
		n = f
	default:
		return nil, bad
	}
	if n == 30 || n == 90 || n == 365 {
		return int(n), nil
	}
	return nil, bad
}

// InstallSet is the install-wide settings: $CANON_HOME/settings.json, one file, never shared through a repository.
func InstallSet(home string) Set {
	return Set{
		Schema: Schema{
			RetentionKey: {Validate: validateRetention, Shareable: false, Default: RetentionDefault},
			CompressKey:  {Validate: validateBool, Shareable: false, Default: true},
			GitHubKey:    {Validate: validateRoots, Shareable: false, Default: []string{}},
		},
		Local: filepath.Join(home, "settings.json"),
	}
}

// RetentionDays is the effective log.retention_days of the install at home. A missing, malformed, unreadable or
// symlinked file, or a bad value, means the default: a broken settings file never decides to keep nothing or delete more.
func RetentionDays(home string) int {
	if home == "" {
		return RetentionDefault
	}
	res, err := InstallSet(home).Load()
	if err != nil {
		return RetentionDefault
	}
	if n, ok := res.Values[RetentionKey].V.(int); ok {
		return n
	}
	return RetentionDefault
}

// CompressOn is the effective log.compress of the install at home: on unless a valid file says false.
func CompressOn(home string) bool {
	if home == "" {
		return true
	}
	res, err := InstallSet(home).Load()
	if err != nil {
		return true
	}
	if b, ok := res.Values[CompressKey].V.(bool); ok {
		return b
	}
	return true
}

// GitHubKey is github.restricted_projects (t-393e): the project roots whose Cockpit claude sessions get no ambient GitHub
// access, only that project's own token. Install-wide and never Shareable, so a cloned repo cannot add or remove itself.
const GitHubKey = "github.restricted_projects"

// MaxRoots bounds github.restricted_projects; a longer list is refused, not truncated.
const MaxRoots = 64

func validateRoots(v any) (any, error) {
	bad := fmt.Errorf("must be a list of at most %d absolute, clean folder paths", MaxRoots)
	list, ok := v.([]any)
	if !ok || len(list) > MaxRoots {
		return nil, bad
	}
	out := make([]string, 0, len(list))
	for _, e := range list {
		p, ok := e.(string)
		if !ok || p == "" || len(p) > 4096 || !filepath.IsAbs(p) || filepath.Clean(p) != p || strings.ContainsFunc(p, func(r rune) bool { return r < 0x20 || r == 0x7f }) {
			return nil, bad
		}
		out = append(out, p)
	}
	return out, nil
}

// RestrictedRoots is the install's github.restricted_projects. A malformed or unreadable file, or a value that fails its check,
// is an error, never an empty list: the caller restricts on an error (t-393e fails closed).
func RestrictedRoots(home string) ([]string, error) {
	if home == "" {
		return nil, errors.New("no canon folder (CANON_HOME and the home folder are unknown)")
	}
	set := InstallSet(home)
	res, err := set.Load()
	if err != nil {
		return nil, err
	}
	// Load skips a key whose parent is not an object, so {"github":"x"} or a flat "github.restricted_projects" would read as an
	// empty list: a hand edit that meant to opt in must not fail open (t-393e break-it).
	doc, err := readDoc(set.Local)
	if err != nil {
		return nil, err
	}
	if _, flat := doc[GitHubKey]; flat {
		return nil, fmt.Errorf("%s: write %s as {\"github\": {\"restricted_projects\": [...]}}", shortName(set.Local), GitHubKey)
	}
	if g, ok := doc["github"]; ok {
		if _, isObj := g.(map[string]any); !isObj {
			return nil, fmt.Errorf("%s: github is not an object", shortName(set.Local))
		}
	}
	for _, w := range res.Warnings {
		if strings.Contains(w, GitHubKey) {
			return nil, errors.New(w)
		}
	}
	roots, _ := res.Values[GitHubKey].V.([]string)
	return roots, nil
}

// SameFolder reports whether a and b are the same existing folder, by file identity (never by spelling: /var and /private/var
// match, /x/ab and /x/a do not). A path that cannot be stat'ed matches nothing.
func SameFolder(a, b string) bool {
	fa, err := os.Stat(a)
	if err != nil || !fa.IsDir() {
		return false
	}
	fb, err := os.Stat(b)
	if err != nil || !fb.IsDir() {
		return false
	}
	return os.SameFile(fa, fb)
}

// GitHubRestricted reports whether the project at root is in github.restricted_projects. On an error it returns true with the
// error: a settings file canon cannot read never leaves a session unrestricted.
func GitHubRestricted(home, root string) (bool, error) {
	roots, err := RestrictedRoots(home)
	if err != nil {
		return true, err
	}
	for _, r := range roots {
		if SameFolder(r, root) {
			return true, nil
		}
	}
	return false, nil
}

// KeychainService is the Keychain item's service name; the account is the project root.
const KeychainService = "canon-github"

const (
	GitHubTokenOK     = "token"
	GitHubNoToken     = "no-token"
	GitHubError       = "error"
	GitHubUnsupported = "unsupported"
)

// GitHubGOOS, KeychainTimeout and SecurityBin are vars so tests can reach the non-darwin branch, a hung read and a stub
// security on the Mac. SecurityBin is an absolute path: a folder on PATH cannot stand in for it.
var (
	GitHubGOOS      = runtime.GOOS
	KeychainTimeout = 5 * time.Second
	SecurityBin     = "/usr/bin/security"
)

// GitHubToken reads the token of the project at root for its restricted Cockpit sessions (t-393e), from Keychain item
// service KeychainService, account root. Exit 44 is security's "item not found"; every other failure is an error with a
// reason, never "no token". A token with a control byte or a space is refused: the helper echoes it into git's protocol.
func GitHubToken(root string) (token, state, reason string) {
	if GitHubGOOS != "darwin" {
		return "", GitHubUnsupported, "the token lookup is macOS Keychain only for now"
	}
	ctx, cancel := context.WithTimeout(context.Background(), KeychainTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, SecurityBin, "find-generic-password", "-s", KeychainService, "-a", root, "-w")
	cmd.WaitDelay = time.Second // a child that keeps the pipe open cannot hold the spawn past the timeout
	out, err := cmd.Output()
	if ctx.Err() != nil {
		return "", GitHubError, "the Keychain read timed out"
	}
	var ee *exec.ExitError
	switch {
	case errors.As(err, &ee) && ee.ExitCode() == 44:
		return "", GitHubNoToken, "no token stored for this project"
	case err != nil:
		return "", GitHubError, "the Keychain read failed: " + ClipReason(err.Error())
	}
	tok := strings.TrimRight(string(out), "\r\n")
	if tok == "" {
		return "", GitHubNoToken, "no token stored for this project"
	}
	if len(tok) > 255 || strings.ContainsFunc(tok, func(r rune) bool { return r <= 0x20 || r == 0x7f }) {
		return "", GitHubError, "the stored token has unexpected characters"
	}
	return tok, GitHubTokenOK, ""
}

// ClipReason is s with control bytes blanked and cut to 120 bytes: an error shown in a terminal line or an event.
func ClipReason(s string) string {
	s = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f {
			return ' '
		}
		return r
	}, s)
	if len(s) > 120 {
		s = s[:120]
	}
	return s
}
