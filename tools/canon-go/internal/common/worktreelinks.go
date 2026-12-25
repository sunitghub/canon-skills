// worktreelinks.go — t-74d8: the links a git worktree needs to reach canon, in Go. A worktree has none of its own: the
// skill mirrors and the gate agents are gitignored links, so `git worktree add` leaves them out. The rules are
// tools/skills/project.sh's link_worktree, upsert_gate_agents and _ensure_mirror_gitignored, in the same order, kept
// in step by tests/worktree-links-parity.sh: the board and the daemon run where bash may not be (Windows), so the rule
// lives in both languages. The board calls it when it creates a worktree, the daemon before it starts a session in one.
package common

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

// LinkWorktree links wt's .claude/skills, .agents/skills and .claude/agents to canon's (canonRoot's skills/ and
// agents/) and keeps them gitignored. It is idempotent and never overwrites a folder or file the project owns. It
// returns one line per change, for a log.
func LinkWorktree(canonRoot, wt string) []string {
	var did []string
	canonRoot = currentRoot(canonRoot)
	skills := filepath.Clean(filepath.Join(canonRoot, "skills"))
	if isDir(skills) {
		for _, rel := range []string{".claude/skills", ".agents/skills"} {
			link := filepath.Join(wt, filepath.FromSlash(rel))
			if underLink(wt, link) {
				did = append(did, link+" is under a link: left as is")
				continue
			}
			switch {
			case isDirLink(link):
				did = append(did, untrackCanonCopies(skills, wt, rel)...)
				if projectFolderLink(skills, link, wt) || filepath.Clean(readDirLink(link)) == skills {
					continue
				}
				createDirLink(skills, link)
			case exists(link):
				did = append(did, linkSkillFolder(skills, wt, rel)...)
				continue
			default:
				_ = os.MkdirAll(filepath.Dir(link), 0o755)
				createDirLink(skills, link)
				did = append(did, untrackCanonCopies(skills, wt, rel)...)
			}
			did = append(did, "linked "+link)
		}
	}
	did = append(did, linkGateAgents(canonRoot, wt)...)
	return append(did, ensureMirrorGitignored(wt, "")...) // the folders are already dealt with
}

// currentRoot names a package of the versioned layout (<home>/packages/<x>) <home>/current, as skills.sh does (t-50f7): the
// daemon's own path is the package, and a link to it would not follow the next update.
func currentRoot(root string) string {
	if r, err := filepath.EvalSymlinks(root); err == nil && filepath.Base(filepath.Dir(r)) == "packages" {
		if cur := filepath.Join(filepath.Dir(filepath.Dir(r)), "current"); isDirLink(cur) {
			return cur
		}
	}
	return root
}

// linkGateAgents is upsert_gate_agents: canon's close-gate agents (agents/canon-*.md) where Claude Code loads them.
func linkGateAgents(canonRoot, wt string) []string {
	target := filepath.Clean(filepath.Join(canonRoot, "agents"))
	if !isDir(target) {
		return nil
	}
	link := filepath.Join(wt, ".claude", "agents")
	if underLink(wt, link) {
		return []string{link + " is under a link: left as is"}
	}
	_ = os.MkdirAll(filepath.Join(wt, ".claude"), 0o755)
	switch {
	case isDirLink(link):
		cur := readDirLink(link)
		if SamePath(cur, target) {
			return ensureLine(wt, "/.claude/agents")
		}
		if !isDir(cur) || isCanonAgentsDir(cur) {
			createDirLink(target, link)
			return append([]string{"updated link: " + link}, ensureLine(wt, "/.claude/agents")...)
		}
		return []string{link + " links elsewhere (not canon): left as is"}
	case isDir(link):
		var did []string
		srcs, _ := filepath.Glob(filepath.Join(target, "canon-*.md"))
		for _, src := range srcs {
			dst := filepath.Join(link, filepath.Base(src))
			if notRegular(dst) {
				did = append(did, dst+" is not a regular file: left as is")
				continue
			}
			if b, err := os.ReadFile(dst); err == nil && !bytes.Contains(b, []byte("canon:agent")) {
				did = append(did, dst+" exists and is not canon-managed: left as is")
				continue
			}
			want, err := os.ReadFile(src)
			if err != nil {
				continue
			}
			if have, err := os.ReadFile(dst); err != nil || !bytes.Equal(have, want) {
				if writeFileNoFollow(dst, want) == nil {
					did = append(did, "copied: "+dst)
				}
			}
		}
		return did
	case exists(link) || isDirLink(link):
		return []string{link + " is not a directory: left as is"}
	default:
		createDirLink(target, link)
		return append([]string{"created link: " + link}, ensureLine(wt, "/.claude/agents")...)
	}
}

// isLinkedWorktree: git's own folder differs from the repository's common one only in a linked worktree. A submodule or a
// --separate-git-dir checkout also has a .git FILE, but is a main checkout (the reviewer's t-74d8 finding).
func isLinkedWorktree(dir string) bool {
	out, err := exec.Command("git", "-C", dir, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir").Output()
	if err != nil {
		return false
	}
	f := strings.Split(strings.TrimSpace(string(out)), "\n")
	return len(f) == 2 && !SamePath(strings.TrimSpace(f[0]), strings.TrimSpace(f[1]))
}

// ignoreFile is where wt's ignore lines go (t-74d8, user's choice): in a linked worktree git's own
// info/exclude, which is untracked and shared by the repository's worktrees, so linking never leaves a .gitignore change on
// the sprint's branch (it blocked `tkt land --finish`); in a main checkout the project's .gitignore, as skills.sh add does.
func ignoreFile(wt string) string {
	if isLinkedWorktree(wt) {
		out, err := exec.Command("git", "-C", wt, "rev-parse", "--git-path", "info/exclude").Output()
		if p := strings.TrimSpace(string(out)); err == nil && p != "" {
			if !filepath.IsAbs(p) {
				p = filepath.Join(wt, p)
			}
			_ = os.MkdirAll(filepath.Dir(p), 0o755)
			return p
		}
	}
	return filepath.Join(wt, ".gitignore")
}

// ensureMirrorGitignored is _ensure_mirror_gitignored: the mirror links and the close's run records are never committed. With canonSkills
// (canon's skills/) it also untracks canon's committed copies in the two folders; with "" it only writes the ignore lines.
func ensureMirrorGitignored(wt, canonSkills string) []string {
	if !insideWorkTree(wt) {
		return nil
	}
	var did []string
	gi := ignoreFile(wt)
	if notRegular(gi) {
		return []string{gi + " is not a regular file: left as is"}
	}
	for _, entry := range []string{"/.claude/skills", "/.agents/skills"} {
		if hasLine(gi, entry+"/") { // the directory-only line an earlier canon wrote: replace it, or drop it if the bare line exists
			have := hasLine(gi, entry)
			raw, _ := os.ReadFile(gi)
			var out []string
			for _, l := range strings.SplitAfter(string(raw), "\n") {
				if strings.TrimRight(strings.TrimRight(l, "\n"), "\r") == entry+"/" {
					if !have {
						out = append(out, entry+"\n")
					}
					continue
				}
				out = append(out, l)
			}
			_ = writeFileNoFollow(gi, []byte(strings.Join(out, "")))
			did = append(did, "gitignore: "+entry+" (replaced "+entry+"/)")
		}
		did = append(did, ensureLine(wt, entry)...)
		if canonSkills != "" {
			did = append(did, untrackCanonCopies(canonSkills, wt, strings.TrimPrefix(entry, "/"))...)
		}
	}
	// t-5988: saved approvals (with any password in them) are never committed; the same entry skills.sh's _ensure_mirror_gitignored writes
	for _, entry := range []string{"/.claude/subagent-runs.jsonl", "/.tickets/*/gate-snapshot.txt*", "/.claude/settings.local.json"} {
		did = append(did, ensureLine(wt, entry)...)
	}
	return did
}

// EnsureCanonIgnored writes canon's ignore lines (the skill mirror, the close's run records, and /.claude/agents when that
// is a link) into wt's ignore file when wt is a git work tree that holds canon's mirror. t-d8af: the board's Turn on git and its
// first snapshot call it, so a project that got canon's skills before git never snapshots the mirror; a folder without a
// mirror is left exactly as it is. canonRoot is the install, by which canon's own copies are told from the project's skills (t-d816).
func EnsureCanonIgnored(canonRoot, wt string) []string {
	mirror := false
	for _, rel := range []string{".claude/skills", ".agents/skills"} {
		if _, err := os.Lstat(filepath.Join(wt, filepath.FromSlash(rel))); err == nil {
			mirror = true
		}
	}
	if !mirror {
		return nil
	}
	did := ensureMirrorGitignored(wt, filepath.Join(canonRoot, "skills"))
	if isDirLink(filepath.Join(wt, ".claude", "agents")) {
		did = append(did, ensureLine(wt, "/.claude/agents")...)
	}
	return did
}

// unreadable: the file exists but cannot be read (any error but not-exist). t-d8af: ensureLine, canon's only appender, skips such a
// file, because the failed read would look empty and its write would drop the user's lines.
func unreadable(p string) bool {
	_, err := os.ReadFile(p)
	return err != nil && !os.IsNotExist(err)
}

// ensureLine adds entry to wt's ignore file (ignoreFile) when it is missing, after a newline if the file does not end in one.
func ensureLine(wt, entry string) []string {
	if !insideWorkTree(wt) {
		return nil
	}
	gi := ignoreFile(wt)
	if notRegular(gi) || unreadable(gi) || hasLine(gi, entry) {
		return nil
	}
	raw, _ := os.ReadFile(gi)
	if len(raw) > 0 && raw[len(raw)-1] != '\n' {
		raw = append(raw, '\n')
	}
	if writeFileNoFollow(gi, append(raw, []byte(entry+"\n")...)) != nil {
		return nil
	}
	return []string{"gitignore: " + entry}
}

func hasLine(file, line string) bool {
	raw, err := os.ReadFile(file)
	if err != nil {
		return false
	}
	for _, l := range strings.Split(string(raw), "\n") {
		if strings.TrimSuffix(l, "\r") == line {
			return true
		}
	}
	return false
}

func isCanonAgentsDir(dir string) bool {
	b, err := os.ReadFile(filepath.Join(dir, "canon-reviewer.md"))
	return err == nil && bytes.Contains(b, []byte("canon:agent"))
}

func insideWorkTree(dir string) bool {
	out, err := exec.Command("git", "-C", dir, "rev-parse", "--is-inside-work-tree").Output()
	return err == nil && strings.TrimSpace(string(out)) == "true"
}

func tracked(dir, rel string) bool {
	out, err := skillsGit(dir, "ls-files", "--", rel).Output()
	return err == nil && len(out) > 0
}

// t-d816: which entries of .claude/skills and .agents/skills are canon's. canon untracks, replaces or deletes an entry only when that
// entry is itself shown to be a copy of canon's; everything else is the project's. The rules are tools/skills/project.sh's, function by
// function (_skill_front, _canon_shape, _canon_copy, ...), held equal by tests/worktree-links-parity.sh.

// skillsGit: an entry's name can hold anything (`*`, `:(top)`), so a path is never read as a pattern.
func skillsGit(dir string, args ...string) *exec.Cmd {
	c := exec.Command("git", append([]string{"--literal-pathspecs", "-C", dir}, args...)...)
	c.Env = append(os.Environ(), "LC_ALL=C")
	return c
}

// skillFront reads a SKILL.md's frontmatter, CRLF as LF: its name and whether it has a category: line. ok is false with no closed frontmatter.
func skillFront(b []byte) (name string, category, ok bool) {
	named := false
	for i, l := range strings.Split(strings.ReplaceAll(string(b), "\x00", ""), "\n") {
		l = strings.TrimSuffix(l, "\r")
		switch {
		case i == 0:
			if l != "---" {
				return "", false, false
			}
		case l == "---":
			return name, category, true
		case strings.HasPrefix(l, "name:") && !named:
			named = true
			name = strings.Trim(l[len("name:"):], " \t")
		case strings.HasPrefix(l, "category:"):
			category = true
		}
	}
	return "", false, false
}

// canonHasSkill: exactly a folder of canon's skills/ (a case-insensitive disk would also accept another spelling).
func canonHasSkill(canonSkills, name string) bool {
	ents, _ := os.ReadDir(canonSkills)
	for _, e := range ents {
		if e.Name() == name {
			fi, err := os.Stat(filepath.Join(canonSkills, name, "SKILL.md"))
			return err == nil && fi.Mode().IsRegular()
		}
	}
	return false
}

func isRegular(p string) bool {
	fi, err := os.Lstat(p)
	return err == nil && fi.Mode().IsRegular()
}

// canonShape is the checks on one entry of folder.
func canonShape(canonSkills, folder, name string) bool {
	e := filepath.Join(folder, name)
	md := filepath.Join(e, "SKILL.md")
	if !canonHasSkill(canonSkills, name) || isDirLink(e) || !isDir(e) || !isRegular(md) {
		return false
	}
	b, err := os.ReadFile(md)
	if err != nil {
		return false
	}
	n, category, ok := skillFront(b)
	return ok && n == name && category
}

// isCanonCopy: a committed copy of canon's skill, beside a sprint that is one too.
func isCanonCopy(canonSkills, folder, name string) bool {
	return canonShape(canonSkills, folder, name) && (name == "sprint" || canonShape(canonSkills, folder, "sprint"))
}

// linkPath: where a link points, one hop: its target's folder is resolved, its last part is not. A part that does not exist stays as written.
func linkPath(link string) string {
	t := filepath.ToSlash(readDirLink(link))
	if t == "" {
		return ""
	}
	if !filepath.IsAbs(t) {
		t = filepath.ToSlash(filepath.Dir(link)) + "/" + t
	}
	for len(t) > 1 && strings.HasSuffix(t, "/") {
		t = t[:len(t)-1]
	}
	d, rest := t, ""
	if base := t[strings.LastIndex(t, "/")+1:]; base != "." && base != ".." {
		d, rest = t[:len(t)-len(base)-1], "/"+base
	}
	for !isDir(d + "/") {
		i := strings.LastIndex(d, "/")
		if i < 0 {
			return ""
		}
		d, rest = d[:i], d[i:]+rest
	}
	d, err := filepath.EvalSymlinks(d + "/")
	if err != nil {
		return ""
	}
	return filepath.Clean(strings.TrimSuffix(filepath.ToSlash(d), "/") + rest)
}

func inside(root, p string) bool {
	rel, err := filepath.Rel(root, p)
	return err == nil && rel != "." && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// isCanonLink: a link into canon's skills/, or a real folder whose SKILL.md is one. It always serves today's canon.
func isCanonLink(canonSkills, e string) bool {
	if !isDirLink(e) {
		if e = filepath.Join(e, "SKILL.md"); !isDirLink(e) {
			return false
		}
	}
	root, err := filepath.EvalSymlinks(canonSkills)
	p := linkPath(e)
	return err == nil && p != "" && inside(root, p)
}

// projectFolderLink: a skills folder that is itself a link is the project's when it leads inside the project, or to something that is not
// a canon skills folder. A link to canon's, today's or an older install's, or one that dangles outside, is not.
func projectFolderLink(canonSkills, link, wt string) bool {
	p := linkPath(link)
	root, err := filepath.EvalSymlinks(filepath.Dir(canonSkills))
	if p == "" || err != nil || p == filepath.Join(root, "skills") {
		return false
	}
	// canon_current_path: in the versioned layout (<home>/current), a link into <home> from before it is an older install's
	if raw, cur := filepath.Clean(readDirLink(link)), filepath.Dir(canonSkills); filepath.Base(cur) == "current" {
		home := filepath.Dir(cur)
		raw = underFolder(home, raw)
		if isDir(filepath.Join(home, "packages")) && inside(home, raw) && raw != cur && !inside(cur, raw) {
			return false
		}
	}
	proj, err := filepath.EvalSymlinks(wt)
	if err != nil {
		return false
	}
	if inside(proj, p) {
		install := filepath.Base(p) == "skills" && isRegular(filepath.Join(filepath.Dir(p), "tools", "skills.sh"))
		return !(install && canonShape(canonSkills, p, "sprint")) // a canon install kept inside the project
	}
	_, err = os.Stat(p)
	return err == nil && !canonShape(canonSkills, p, "sprint")
}

// underFolder spells p under dir when one of p's folders is dir itself, reached another way (a symlinked home, macOS /var).
func underFolder(dir, p string) string {
	want, err := os.Stat(dir)
	if err != nil || !filepath.IsAbs(p) {
		return p
	}
	for a := p; filepath.Dir(a) != a; a = filepath.Dir(a) {
		if got, err := os.Stat(a); err == nil && os.SameFile(want, got) {
			return dir + p[len(a):]
		}
	}
	return p
}

// said is one report line about a path whose name a branch may have chosen: no control character reaches the log.
func said(line string) string {
	return strings.Map(func(r rune) rune {
		if r < 0x20 || (r >= 0x7f && r < 0xa0) {
			return '?'
		}
		return r
	}, line)
}

func saidFolderLink(rel string) string {
	return "skills: " + rel + " is the project's own link, not canon's: left as is; canon's skills may be missing there"
}

// keptEntry names an entry that looks like canon's but is not shown to be. Silent for the project's other skills.
func keptEntry(canonSkills, wt, rel, name string) []string {
	folder := filepath.Join(wt, filepath.FromSlash(rel))
	if canonHasSkill(canonSkills, name) {
		if isCanonLink(canonSkills, filepath.Join(folder, name)) {
			return nil
		}
		return []string{said("skills: " + rel + "/" + name + " has the name of a canon skill but is not shown to be canon's copy: left as is")}
	}
	md := filepath.Join(folder, name, "SKILL.md")
	if fi, err := os.Stat(md); err != nil || !fi.Mode().IsRegular() {
		return nil
	}
	b, _ := os.ReadFile(md)
	if _, category, ok := skillFront(b); ok && category && canonShape(canonSkills, folder, "sprint") && tracked(wt, rel+"/"+name) {
		return []string{said("skills: " + rel + "/" + name + ": canon has no skill of that name now: left as is")}
	}
	return nil
}

// untrackPath takes one path out of git and says so, or says that it failed. With remove the files go too: git deletes only what it
// tracks, never through a link, and refuses when a file has changes that are in no commit.
func untrackPath(wt, path string, remove bool) (string, bool) {
	args := []string{"rm", "-r", "--quiet"}
	if !remove {
		args = append(args, "--cached")
	}
	if out, err := skillsGit(wt, append(args, "--", path)...).CombinedOutput(); err != nil {
		first, _, _ := strings.Cut(string(out), "\n")
		return said("gitignore: could not untrack " + path + ": left as is (git: " + first + ")"), false
	}
	return said("gitignore: untracked previously-committed mirror: " + path), true
}

// gitHoldsAll: git tracks every file under path, so deleting it loses nothing. Not so for an untracked or ignored file, a nested
// repository, a file whose edits git was told not to look at, or (Windows) a junction, which a delete would follow.
func gitHoldsAll(wt, path string) bool {
	out, err := skillsGit(wt, "ls-files", "-v", "-s", "--", path).Output()
	if err != nil || len(out) == 0 {
		return false
	}
	for _, l := range strings.Split(strings.TrimSuffix(string(out), "\n"), "\n") {
		if !strings.HasPrefix(l, "H 100") && !strings.HasPrefix(l, "H 120") {
			return false
		}
	}
	if out, err = skillsGit(wt, "ls-files", "--others", "--", path).Output(); err != nil || len(out) > 0 {
		return false
	}
	foreign := false
	_ = filepath.WalkDir(filepath.Join(wt, filepath.FromSlash(path)), func(p string, d os.DirEntry, err error) error {
		if err != nil || d.Name() == ".git" || (d.Type()&os.ModeSymlink == 0 && isDirLink(p)) { // git never lists a .git as untracked
			foreign = true
		}
		return nil
	})
	return !foreign
}

// untrackCanonCopies untracks a committed mirror of canon's skills, entry by entry. It deletes nothing on disk.
func untrackCanonCopies(canonSkills, wt, rel string) (did []string) {
	if !insideWorkTree(wt) {
		return nil
	}
	link := filepath.Join(wt, filepath.FromSlash(rel))
	if isDirLink(link) {
		if projectFolderLink(canonSkills, link, wt) {
			return []string{saidFolderLink(rel)}
		}
		return untrackBehindLink(canonSkills, wt, rel)
	}
	var copies []string
	ents, _ := os.ReadDir(link)
	for _, e := range ents {
		if !isCanonCopy(canonSkills, link, e.Name()) {
			did = append(did, keptEntry(canonSkills, wt, rel, e.Name())...)
		} else if tracked(wt, rel+"/"+e.Name()) {
			copies = append(copies, e.Name())
		}
	}
	for _, n := range copies {
		line, _ := untrackPath(wt, rel+"/"+n, false)
		did = append(did, line)
	}
	return did
}

// untrackBehindLink: the folder is canon's link. Files git still tracks under it (a Windows junction that was committed, or a mirror a
// link replaced) are not what the link shows, so each entry is judged by what git holds.
func untrackBehindLink(canonSkills, wt, rel string) (did []string) {
	out, err := skillsGit(wt, "ls-files", "-s", "-z", "--", rel).Output()
	if err != nil {
		return nil
	}
	var names []string
	seen, copies, links := map[string]bool{}, map[string]bool{}, map[string]bool{}
	for _, rec := range strings.Split(string(out), "\x00") {
		meta, path, ok := strings.Cut(rec, "\t")
		f := strings.Fields(meta)
		if !ok || len(f) != 3 {
			continue
		}
		if path == rel {
			// canon writes absolute links: a relative one is the project's own, whose place canon's link took earlier
			b, err := skillsGit(wt, "cat-file", "blob", f[1]).Output()
			if err != nil {
				return nil
			}
			if t := string(b); !filepath.IsAbs(t) && t != readDirLink(filepath.Join(wt, filepath.FromSlash(rel))) {
				return []string{saidFolderLink(rel)}
			}
			line, _ := untrackPath(wt, rel, false)
			return []string{line}
		}
		name, _, _ := strings.Cut(strings.TrimPrefix(path, rel+"/"), "/")
		if !seen[name] && !canonHasSkill(canonSkills, name) {
			continue
		}
		if !seen[name] {
			seen[name] = true
			names = append(names, name)
		}
		if path != rel+"/"+name+"/SKILL.md" {
			continue
		}
		if f[0] == "120000" {
			links[name] = true
		} else if b, err := skillsGit(wt, "cat-file", "blob", f[1]).Output(); err == nil && strings.HasPrefix(f[0], "100") {
			n, category, ok := skillFront(b)
			copies[name] = ok && n == name && category
		}
	}
	for _, name := range names {
		switch {
		case copies[name] && copies["sprint"]:
			line, _ := untrackPath(wt, rel+"/"+name, false)
			did = append(did, line)
		case !links[name]:
			did = append(did, "skills: "+rel+"/"+name+" is committed with the name of a canon skill but is not shown to be canon's copy: left as is")
		}
	}
	return did
}

// pruneEmpty removes dir and the folders in it when no file is left; os.Remove refuses a folder that holds anything.
func pruneEmpty(dir string) {
	var dirs []string
	_ = filepath.WalkDir(dir, func(p string, d os.DirEntry, err error) error {
		if err == nil && d.IsDir() {
			dirs = append(dirs, p)
		}
		return nil
	})
	for i := len(dirs) - 1; i >= 0; i-- {
		_ = os.Remove(dirs[i])
	}
}

// linkSkillFolder is _link_worktree_folder: a real skills folder in a worktree. `git worktree add` brings back whatever was committed, so
// canon's copies there are stale (t-9e55): each is replaced by a link to canon's skill, or the folder by one link when it holds nothing
// else. The project's entries stay. Everything is decided before anything changes: a copy is known by the sprint copy beside it.
func linkSkillFolder(canonSkills, wt, rel string) (did []string) {
	if !insideWorkTree(wt) {
		return nil
	}
	link := filepath.Join(wt, filepath.FromSlash(rel))
	all, sprint := true, false
	var copies, linked, done []string
	ents, _ := os.ReadDir(link)
	for _, ent := range ents {
		n := ent.Name()
		e := filepath.Join(link, n)
		switch {
		case !isCanonCopy(canonSkills, link, n):
			all = false
			if canonHasSkill(canonSkills, n) && !isDirLink(e) && isCanonLink(canonSkills, e) {
				linked = append(linked, n)
			}
			did = append(did, keptEntry(canonSkills, wt, rel, n)...)
		case !gitHoldsAll(wt, rel+"/"+n):
			all = false
			did = append(did, "skills: "+rel+"/"+n+" holds files that git does not track: left as is")
		case n == "sprint":
			sprint = true
		default:
			copies = append(copies, n)
		}
	}
	if sprint { // last: a run cut short here still finds the proof for the rest
		copies = append(copies, "sprint")
	}
	for _, n := range copies {
		line, ok := untrackPath(wt, rel+"/"+n, true)
		did = append(did, line)
		if ok {
			done = append(done, n)
		} else {
			all = false
		}
	}
	if len(done) > 0 && all {
		pruneEmpty(link)
		if !exists(link) {
			_ = os.MkdirAll(filepath.Dir(link), 0o755)
			createDirLink(canonSkills, link)
			return append(did, "replaced committed mirror: "+link)
		}
	}
	for _, n := range done {
		_ = os.MkdirAll(link, 0o755) // git removes a folder it emptied
		e := filepath.Join(link, n)
		pruneEmpty(e)
		if !exists(e) {
			createDirLink(filepath.Join(canonSkills, n), e)
		}
	}
	for _, n := range linked {
		linkSkillChildren(filepath.Join(link, n), filepath.Join(canonSkills, n))
	}
	return did
}

// linkSkillChildren is _link_skill_children: a per-skill folder with only SKILL.md linked gets the rest of canon's skill (reference/) too.
// Only what is absent is added.
func linkSkillChildren(dst, src string) {
	ents, _ := os.ReadDir(src)
	for _, ent := range ents {
		from, to := filepath.Join(src, ent.Name()), filepath.Join(dst, ent.Name())
		if ent.Name() == "SKILL.md" || exists(to) {
			continue
		}
		if isDir(from) {
			createDirLink(from, to)
		} else if runtime.GOOS != "windows" {
			_ = os.Symlink(from, to)
		} else if b, err := os.ReadFile(from); err == nil { // a file link needs rights a user may not have
			_ = os.WriteFile(to, b, 0o644)
		}
	}
}

// underLink (t-f5e4): a branch or cloud PR controls what is in a worktree, so a link planted at .claude, .agents or deeper must not
// carry a write out of it. True when any folder from wt down to p's parent is a symlink or junction, or is not a folder: canon then
// writes nothing below it. Stricter than resolving the path and checking it is inside wt: a link that points back inside is refused too.
func underLink(wt, p string) bool {
	rel, err := filepath.Rel(wt, filepath.Dir(p))
	if err != nil || strings.HasPrefix(rel, "..") {
		return true
	}
	cur := wt
	if rel == "." {
		return false
	}
	for _, part := range strings.Split(rel, string(filepath.Separator)) {
		cur = filepath.Join(cur, part)
		fi, err := os.Lstat(cur)
		if err != nil {
			return false // not there yet: MkdirAll makes a real folder
		}
		if isDirLink(cur) || !fi.IsDir() {
			return true
		}
	}
	return false
}

// notRegular (t-f5e4): true when p exists and is not a plain file (a symlink, even a dangling one, a junction, a folder).
func notRegular(p string) bool {
	fi, err := os.Lstat(p)
	return err == nil && !fi.Mode().IsRegular()
}

// writeFileNoFollow writes p without following a link at its last component (O_NOFOLLOW where the OS has it, noFollow): the
// check in notRegular and this open cannot be raced into a write through a link swapped in between.
// WriteFileNoFollow is writeFileNoFollow for the board (t-d8af: a rollback never writes through a link).
func WriteFileNoFollow(p string, data []byte) error { return writeFileNoFollow(p, data) }

func writeFileNoFollow(p string, data []byte) error {
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_CREATE|os.O_TRUNC|noFollow, 0o644)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

func exists(p string) bool { _, err := os.Lstat(p); return err == nil }

func isDir(p string) bool { fi, err := os.Stat(p); return err == nil && fi.IsDir() }

// isDirLink: a symlink, or on Windows a junction (Go reports one as irregular, not as a symlink).
func isDirLink(p string) bool {
	fi, err := os.Lstat(p)
	if err != nil {
		return false
	}
	if fi.Mode()&os.ModeSymlink != 0 {
		return true
	}
	if runtime.GOOS == "windows" && fi.Mode()&os.ModeIrregular != 0 {
		_, err := os.Readlink(p)
		return err == nil
	}
	return false
}

func readDirLink(p string) string { t, _ := os.Readlink(p); return t }

// createDirLink points link at target, replacing a link already there: a junction on Windows (no elevated rights; mklink
// needs cmd), a symlink elsewhere.
func createDirLink(target, link string) {
	if isDirLink(link) {
		_ = os.Remove(link)
	}
	if runtime.GOOS == "windows" {
		_ = exec.Command("cmd", "/c", "mklink", "/J", link, target).Run()
		return
	}
	_ = os.Symlink(target, link)
}
