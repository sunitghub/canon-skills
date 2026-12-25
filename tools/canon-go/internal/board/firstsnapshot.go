package board

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"time"

	"canon/internal/common"
)

// t-a854: the first snapshot of a project that just turned on version history. trackChanges commits only a
// .gitignore; this saves the user's files too, after the user saw what they are, and only when
// tools/secret-scan.sh --staged (t-5988) finds nothing. Every failure leaves nothing committed and the index reset.

const firstSnapshotMessage = "chore: first snapshot of this folder"
const firstSnapshotLarge = 5 << 20
const firstSnapshotMaxFiles = 200000

// firstSnapshotIgnoreEntries are the credential shapes the default .gitignore keeps out of a snapshot.
const firstSnapshotIgnoreEntries = ".env\n.env.*\n*.pem\nid_rsa\nid_ed25519\n.claude/settings.local.json\n"

// `path:line: rule` for a content hit, `path: rule` for a path rule (.netrc, a key file): the line is optional.
var secretFindingRe = regexp.MustCompile(`^(?:[0-9a-f]{7,40}:)?(.*?)(?::([0-9]+))?: (\S+)$`)

type snapshotFinding struct {
	Path string `json:"path"`
	Line string `json:"line"`
	Rule string `json:"rule"`
}

// canonStartOnly: the folder is a work tree whose only commit is the one trackChanges made, so there is something to save.
func canonStartOnly(root string) (bool, string) {
	if !insideWorkTree(root) {
		return false, "This folder does not keep a version history yet."
	}
	// The folder itself must be the repository's top: inside a parent's repo, `git add -A` would stage the parent's other files too.
	if top, _, err := gitOutIn(root, 10*time.Second, "rev-parse", "--show-toplevel"); err != nil || !common.SamePath(resolvedOrAbs(strings.TrimSpace(top)), resolvedOrAbs(root)) {
		return false, "A first snapshot is only offered for a folder that is itself the repository."
	}
	n, _, err := gitOutIn(root, 10*time.Second, "rev-list", "--count", "HEAD")
	if err != nil || strings.TrimSpace(n) != "1" {
		return false, "A first snapshot is only offered right after version history is turned on."
	}
	subj, _, err := gitOutIn(root, 10*time.Second, "log", "-1", "--format=%s")
	if err != nil || strings.TrimSpace(subj) != trackChangesMessage {
		return false, "A first snapshot is only offered right after version history is turned on."
	}
	return true, ""
}

// untrackedFiles: the files a snapshot would save (not ignored), as git names them.
func untrackedFiles(root string) ([]string, error) {
	out, errOut, err := gitOutIn(root, 60*time.Second, "ls-files", "--others", "--exclude-standard", "-z")
	if err != nil {
		return nil, errors.New(strings.TrimSpace(errOut))
	}
	var files []string
	for _, f := range strings.Split(out, "\x00") {
		if f != "" {
			files = append(files, f)
		}
	}
	return files, nil
}

// keepMirrorOut (t-d8af) writes canon's ignore lines when the folder holds canon's skill mirror (a project that got the skills
// before git was turned on has none), then checks git ignores each mirror path that exists; it returns why not, or "".
func keepMirrorOut(root string) string {
	common.EnsureCanonIgnored(filepath.Dir(toolsDir), root)
	for _, rel := range []string{".claude/skills", ".agents/skills"} {
		if _, err := os.Lstat(filepath.Join(root, filepath.FromSlash(rel))); err != nil {
			continue
		}
		if _, _, err := gitOutIn(root, 10*time.Second, "check-ignore", "-q", "--", rel); err != nil {
			return "canon's skill folder " + rel + " is not ignored by this folder's .gitignore (canon could not add /" + rel +
				" to it), so a snapshot would save it. Add the line /" + rel + " to .gitignore, then open the snapshot again."
		}
	}
	return ""
}

// firstSnapshotPreview stages nothing: it counts what a snapshot would save.
func firstSnapshotPreview(root string) map[string]any {
	if ok, msg := canonStartOnly(root); !ok {
		return map[string]any{"ok": true, "can_snapshot": false, "reason": msg}
	}
	if msg := keepMirrorOut(root); msg != "" {
		return map[string]any{"ok": true, "can_snapshot": false, "reason": msg}
	}
	files, err := untrackedFiles(root)
	if err != nil {
		return map[string]any{"ok": false, "error": "Could not list the files: " + err.Error()}
	}
	truncated := len(files) > firstSnapshotMaxFiles
	if truncated {
		files = files[:firstSnapshotMaxFiles]
	}
	var total int64
	folders := map[string]int{}
	type big struct {
		Path  string `json:"path"`
		Bytes int64  `json:"bytes"`
	}
	var large []big
	for _, f := range files {
		top := "."
		if i := strings.IndexByte(f, '/'); i >= 0 {
			top = f[:i]
		}
		folders[top]++
		if fi, err := os.Lstat(filepath.Join(root, filepath.FromSlash(f))); err == nil {
			total += fi.Size()
			if fi.Size() >= firstSnapshotLarge {
				large = append(large, big{f, fi.Size()})
			}
		}
	}
	type folder struct {
		Name  string `json:"name"`
		Files int    `json:"files"`
	}
	var fl []folder
	for n, c := range folders {
		fl = append(fl, folder{n, c})
	}
	sort.Slice(fl, func(i, j int) bool {
		if fl[i].Files != fl[j].Files {
			return fl[i].Files > fl[j].Files
		}
		return fl[i].Name < fl[j].Name
	})
	if len(fl) > 8 {
		fl = fl[:8]
	}
	sort.Slice(large, func(i, j int) bool { return large[i].Bytes > large[j].Bytes })
	if len(large) > 5 {
		large = large[:5]
	}
	return map[string]any{"ok": true, "can_snapshot": true, "files": len(files), "bytes": total, "folders": fl, "large": large, "truncated": truncated}
}

// gitignoreLine: one file as a root-anchored .gitignore line; the characters a pattern reads specially are escaped.
func gitignoreLine(p string) string {
	var b strings.Builder
	b.WriteByte('/')
	for _, r := range p {
		if strings.ContainsRune(`\*?[]`, r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	s := b.String()
	trimmed := strings.TrimRight(s, " ")
	s = trimmed + strings.Repeat(`\ `, len(s)-len(trimmed)) // a trailing space is part of the name only when escaped
	return s
}

// runIn runs a program in root with a timeout; stdout, stderr, the exit code (-1 when it could not run).
func runIn(root string, timeout time.Duration, name string, args ...string) (string, string, int) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir = root
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0")
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	err := cmd.Run()
	if err == nil {
		return out.String(), errb.String(), 0
	}
	var ee *exec.ExitError
	if errors.As(err, &ee) && ctx.Err() == nil {
		return out.String(), errb.String(), ee.ExitCode()
	}
	return out.String(), errb.String(), -1
}

// firstSnapshot saves the folder's files as one commit. ignore lists files (from the preview) to keep out first.
func firstSnapshot(root string, confirm any, ignore []string) map[string]any {
	fail := func(msg string) map[string]any { return map[string]any{"ok": false, "error": msg} }
	if confirm != true {
		return fail("A first snapshot needs confirm: true.")
	}
	if _, err := exec.LookPath("git"); err != nil {
		return fail("Version history needs Git, which isn't installed on this computer.")
	}
	if ok, msg := canonStartOnly(root); !ok {
		return fail(msg)
	}
	// Fail closed before anything is staged: no scanner, no snapshot.
	croot := canonRootDir()
	script := filepath.Join(croot, "tools", "secret-scan.sh")
	if croot == "" || !exists(script) {
		return fail("The secret scan is not available, so nothing was saved.")
	}
	if msg := keepMirrorOut(root); msg != "" { // before orig is read, so a failed save's restore keeps canon's lines
		return fail(msg)
	}
	ignorePath := filepath.Join(root, ".gitignore")
	orig, readErr := os.ReadFile(ignorePath)
	hadIgnore := readErr == nil
	wrote := false // only a .gitignore this call changed is put back; one it never touched stays as it is
	restore := func() {
		if !wrote {
			return
		}
		if hadIgnore {
			_ = os.WriteFile(ignorePath, orig, 0o644)
		} else {
			_ = os.Remove(ignorePath)
		}
	}
	reset := func() { _, _, _ = runIn(root, 30*time.Second, "git", "reset", "-q") }
	if len(ignore) > 0 {
		// A .gitignore that is a symlink (or anything but a regular file) would send the appended lines to wherever it points.
		if fi, err := os.Lstat(ignorePath); err == nil && !fi.Mode().IsRegular() {
			return fail("This folder's .gitignore is not a regular file, so canon will not change it.")
		}
		files, err := untrackedFiles(root)
		if err != nil {
			return fail("Could not list the files: " + err.Error())
		}
		have := map[string]bool{}
		for _, f := range files {
			have[f] = true
		}
		var lines strings.Builder
		for _, p := range ignore {
			if !have[p] || strings.ContainsAny(p, "\r\n") {
				return fail("That file is not part of the snapshot: " + truncStr(p, 120))
			}
			lines.WriteString(gitignoreLine(p) + "\n")
		}
		body := string(orig)
		if body != "" && !strings.HasSuffix(body, "\n") {
			body += "\n"
		}
		wrote = true
		if err := os.WriteFile(ignorePath, []byte(body+lines.String()), 0o644); err != nil {
			restore()
			return fail("Could not update .gitignore: " + err.Error())
		}
	}
	failed := func(msg string) map[string]any { reset(); restore(); return fail(msg) }
	if _, errOut, code := runIn(root, 180*time.Second, "git", "add", "-A", "--", "."); code != 0 {
		return failed("Could not stage the files: " + truncStr(strings.TrimSpace(errOut), 300))
	}
	bash := scanBash()
	if bash == "" {
		return failed("The secret scan needs bash (Git for Windows on Windows), so nothing was saved.")
	}
	_, scanErr, code := runIn(root, 180*time.Second, bash, script, "--staged")
	switch code {
	case 0:
	case 1:
		var found []snapshotFinding
		for _, l := range strings.Split(scanErr, "\n") {
			if m := secretFindingRe.FindStringSubmatch(strings.TrimRight(l, "\r")); m != nil && !strings.HasPrefix(l, "secret-scan:") {
				found = append(found, snapshotFinding{m[1], m[2], m[3]})
			}
		}
		reset()
		restore() // nothing was saved, so .gitignore goes back too; the user's Ignore retry sends every path again
		return map[string]any{"ok": false, "blocked": true, "findings": found,
			"error": "The secret scan found something in these files. Nothing was saved."}
	default:
		return failed("The secret scan could not run, so nothing was saved.")
	}
	if _, _, c := runIn(root, 30*time.Second, "git", "diff", "--cached", "--quiet"); c == 0 {
		return failed("There is nothing to save yet.")
	}
	var identity []string
	if _, _, err := gitOutIn(root, 10*time.Second, "config", "user.name"); err != nil {
		identity = append(identity, "-c", "user.name=canon")
	}
	if _, _, err := gitOutIn(root, 10*time.Second, "config", "user.email"); err != nil {
		identity = append(identity, "-c", "user.email=canon@localhost")
	}
	if _, errOut, c := runIn(root, 120*time.Second, "git", append(append(identity, "commit", "-q", "-m", firstSnapshotMessage), skipCanonHook(root)...)...); c != 0 {
		return failed("Could not save the snapshot: " + truncStr(strings.TrimSpace(errOut), 300))
	}
	sha, _, _ := gitOutIn(root, 10*time.Second, "rev-parse", "--short", "HEAD")
	return map[string]any{"ok": true, "commit": strings.TrimSpace(sha)}
}

// canonHookMarker is the line tools/hooks-lib.sh (_init_git_precommit) writes into canon's pre-commit hook.
const canonHookMarker = "# canon-managed-pre-commit-hook"

// activeHook is the file git runs as the hook name in root (core.hooksPath counts), or "" when git cannot say.
func activeHook(root, name string) string {
	out, _, err := gitOutIn(root, 10*time.Second, "rev-parse", "--git-path", "hooks/"+name)
	p := strings.TrimRight(out, "\r\n")
	if err != nil || p == "" {
		return ""
	}
	if !filepath.IsAbs(p) {
		p = filepath.Join(root, p)
	}
	return filepath.Clean(p)
}

// isCanonHook: p is a hook canon wrote and git will run it (git ignores one without the executable bit; Windows has no such bit).
func isCanonHook(p string) bool {
	fi, err := os.Stat(p)
	return err == nil && (runtime.GOOS == "windows" || fi.Mode()&0o111 != 0) && hasCanonMarker(p)
}

func hasCanonMarker(p string) bool {
	fi, err := os.Stat(p)
	if err != nil || !fi.Mode().IsRegular() {
		return false
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return false
	}
	for _, l := range strings.Split(string(raw), "\n") {
		if strings.TrimSuffix(l, "\r") == canonHookMarker {
			return true
		}
	}
	return false
}

// skipCanonHook is the --no-verify for canon's own two commits in a new history (Turn on git, the first snapshot), t-a88d: canon's hook
// also runs the project's tests, and the snapshot has just scanned the same files. The flag skips every pre-commit and commit-msg
// hook, so it is given only when canon's is the only one: any hook of the user's still runs, and can still refuse the commit.
func skipCanonHook(root string) []string {
	if !isCanonHook(activeHook(root, "pre-commit")) {
		return nil
	}
	for _, name := range []string{"pre-commit.local", "commit-msg"} {
		p := activeHook(root, name)
		if _, err := os.Lstat(p); p == "" || !os.IsNotExist(err) {
			return nil
		}
	}
	// git 2.54+ also runs hooks set in its config (hook.<name>.event). Exit 1 is git's "none set"; anything else, a failed lookup too, skips nothing.
	if _, _, code := runIn(root, 10*time.Second, "git", "config", "--get-regexp", `^hook\..*\.event$`, "^(pre-commit|commit-msg)$"); code != 1 {
		return nil
	}
	return []string{"--no-verify"}
}

// needsCanonHook: the project has a skill whose registration installs canon's pre-commit hook (tools/skills/cmd-git-setup.sh).
func needsCanonHook(root string) bool {
	for _, s := range registeredSkills(root) {
		if s == "sprint" || s == "sprint-check" || s == "ticket" {
			return true
		}
	}
	return false
}

// hookState reads from disk what later commits in a registered project get: canon's hook, the user's own, or none, and for the last
// two a note for the person.
func hookState(root string) (state, note string) {
	const without = "so commits in this folder do not get canon's secret scan or sprint checks."
	p := activeHook(root, "pre-commit")
	if isCanonHook(p) {
		return "installed", ""
	}
	if fi, err := os.Stat(p); err == nil && !fi.IsDir() && !hasCanonMarker(p) {
		return "own_hook", "This folder already uses its own pre-commit hook, " + p + ". Canon left it as it is, " + without
	}
	if hp, _, err := gitOutIn(root, 10*time.Second, "config", "--get", "core.hooksPath"); err == nil {
		return "failed", "Git looks for hooks in " + strings.TrimSpace(hp) + " (its core.hooksPath setting), which has no pre-commit hook git can run, " + without +
			" To get them, remove that setting or add canon's hook to that folder."
	}
	return "failed", "Canon's pre-commit hook could not be installed, " + without + " To install it, run this in a terminal (Git Bash on Windows): " +
		shellArg(skillsShPath()) + " refresh " + shellArg(root)
}

var shellPlainRe = regexp.MustCompile(`^[A-Za-z0-9_@%+=:,./-]+$`)

// shellArg quotes s for a shell only when it needs it.
func shellArg(s string) string {
	if shellPlainRe.MatchString(s) {
		return s
	}
	return shellQuote(s)
}

// scanBash: the bash that runs the scanner, as skillshealth.go finds it. On Windows System32\bash.exe is WSL's, which would read the
// folder through another file system and path spelling: it does not count, and the snapshot fails closed.
func scanBash() string {
	b, err := exec.LookPath("bash")
	if err != nil || (runtime.GOOS == "windows" && strings.Contains(strings.ToLower(filepath.ToSlash(b)), "/windows/system32/")) {
		return ""
	}
	return b
}

func truncStr(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}
