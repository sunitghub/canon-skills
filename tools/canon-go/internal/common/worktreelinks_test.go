package common

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// t-74d8, prod path: the board's worktree route (POST /api/worktrees) and the daemon's session start both link a worktree
// with LinkWorktree. One case per rule of skills.sh's link_worktree / upsert_gate_agents / _ensure_mirror_gitignored.
func fakeCanon(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	must(t, os.MkdirAll(filepath.Join(root, "skills", "sprint"), 0o755))
	must(t, os.WriteFile(filepath.Join(root, "skills", "sprint", "SKILL.md"), []byte("CURRENT"), 0o644))
	must(t, os.MkdirAll(filepath.Join(root, "agents"), 0o755))
	for _, n := range []string{"canon-reviewer.md", "canon-evaluator.md"} {
		must(t, os.WriteFile(filepath.Join(root, "agents", n), []byte("<!-- canon:agent -->\n"+n+"\n"), 0o644))
	}
	return root
}

func gitRepo(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	for _, a := range [][]string{{"init", "-q"}, {"config", "user.email", "t@t"}, {"config", "user.name", "t"}} {
		if err := exec.Command("git", append([]string{"-C", dir}, a...)...).Run(); err != nil {
			t.Skipf("git unavailable: %v", err)
		}
	}
	return dir
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func linkTarget(t *testing.T, p string) string {
	t.Helper()
	if !isDirLink(p) {
		t.Fatalf("%s is not a link", p)
	}
	r, _ := filepath.EvalSymlinks(p)
	return r
}

func real(p string) string { r, _ := filepath.EvalSymlinks(p); return r }

func TestLinkWorktreeFresh(t *testing.T) {
	canon, wt := fakeCanon(t), gitRepo(t)
	did := LinkWorktree(canon, wt)
	for rel, want := range map[string]string{".claude/skills": "skills", ".agents/skills": "skills", ".claude/agents": "agents"} {
		if got := linkTarget(t, filepath.Join(wt, rel)); got != real(filepath.Join(canon, want)) {
			t.Errorf("%s -> %s, want canon's %s", rel, got, want)
		}
	}
	gi, _ := os.ReadFile(filepath.Join(wt, ".gitignore"))
	want := "/.claude/agents\n/.claude/skills\n/.agents/skills\n/.claude/subagent-runs.jsonl\n/.tickets/*/gate-snapshot.txt*\n/.claude/settings.local.json\n"
	if string(gi) != want {
		t.Errorf(".gitignore = %q, want %q (skills.sh's order)", gi, want)
	}
	if len(did) == 0 {
		t.Error("a fresh worktree must report what was linked")
	}
	if again := LinkWorktree(canon, wt); len(again) != 0 {
		t.Errorf("a second run must change nothing, did %v", again)
	}
	gi2, _ := os.ReadFile(filepath.Join(wt, ".gitignore"))
	if string(gi2) != want {
		t.Errorf("a second run changed .gitignore: %q", gi2)
	}
}

func TestLinkWorktreeAgentsRules(t *testing.T) {
	canon := fakeCanon(t)
	// a link to a folder that is gone, or to another canon's agents: re-pointed
	for name, prep := range map[string]func(link string){
		"dangling": func(link string) { must(t, os.Symlink(filepath.Join(t.TempDir(), "gone"), link)) },
		"old canon": func(link string) {
			old := filepath.Join(t.TempDir(), "agents")
			must(t, os.MkdirAll(old, 0o755))
			must(t, os.WriteFile(filepath.Join(old, "canon-reviewer.md"), []byte("<!-- canon:agent -->"), 0o644))
			must(t, os.Symlink(old, link))
		},
	} {
		wt := gitRepo(t)
		must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
		link := filepath.Join(wt, ".claude", "agents")
		prep(link)
		LinkWorktree(canon, wt)
		if got := linkTarget(t, link); got != real(filepath.Join(canon, "agents")) {
			t.Errorf("%s: agents -> %s, want re-pointed to canon's", name, got)
		}
	}
	// a link to the user's own (non-canon) agents folder: left as is
	wt := gitRepo(t)
	mine := filepath.Join(t.TempDir(), "my-agents")
	must(t, os.MkdirAll(mine, 0o755))
	must(t, os.WriteFile(filepath.Join(mine, "helper.md"), []byte("mine"), 0o644))
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	must(t, os.Symlink(mine, filepath.Join(wt, ".claude", "agents")))
	LinkWorktree(canon, wt)
	if got := linkTarget(t, filepath.Join(wt, ".claude", "agents")); got != real(mine) {
		t.Errorf("a link to the user's own agents folder must stay, got %s", got)
	}
	// a real folder the project owns: canon's files copied in only where absent or canon-managed; the user's own kept
	wt = gitRepo(t)
	dir := filepath.Join(wt, ".claude", "agents")
	must(t, os.MkdirAll(dir, 0o755))
	must(t, os.WriteFile(filepath.Join(dir, "canon-reviewer.md"), []byte("my own reviewer"), 0o644))
	must(t, os.WriteFile(filepath.Join(dir, "canon-evaluator.md"), []byte("<!-- canon:agent -->\nold"), 0o644))
	LinkWorktree(canon, wt)
	if b, _ := os.ReadFile(filepath.Join(dir, "canon-reviewer.md")); string(b) != "my own reviewer" {
		t.Errorf("a canon-named file the user wrote must be kept, got %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "canon-evaluator.md")); !strings.Contains(string(b), "canon-evaluator.md") {
		t.Errorf("a canon-managed file must be refreshed from canon, got %q", b)
	}
	if isDirLink(dir) {
		t.Error("a folder the project owns must not be replaced by a link")
	}
	// a file where the folder would be: left as is
	wt = gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	must(t, os.WriteFile(filepath.Join(wt, ".claude", "agents"), []byte("x"), 0o644))
	LinkWorktree(canon, wt)
	if b, _ := os.ReadFile(filepath.Join(wt, ".claude", "agents")); string(b) != "x" {
		t.Error("a file named .claude/agents must be left as is")
	}
}

func TestLinkWorktreeSkillsAndGitignore(t *testing.T) {
	canon := fakeCanon(t)
	// t-9e55: a committed canon mirror is replaced and untracked; a project-local skills folder is kept
	wt := gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".agents", "skills", "sprint"), 0o755))
	must(t, os.WriteFile(filepath.Join(wt, ".agents", "skills", "sprint", "SKILL.md"), []byte(oldCopy("sprint")), 0o644))
	must(t, os.MkdirAll(filepath.Join(wt, ".claude", "skills", "mine"), 0o755))
	must(t, os.WriteFile(filepath.Join(wt, ".claude", "skills", "mine", "x.md"), []byte("LOCAL"), 0o644))
	must(t, os.WriteFile(filepath.Join(wt, ".gitignore"), []byte("node_modules\n/.claude/skills/"), 0o644))
	must(t, exec.Command("git", "-C", wt, "add", "-A").Run())
	must(t, exec.Command("git", "-C", wt, "commit", "-qm", "c").Run())
	LinkWorktree(canon, wt)
	if b, _ := os.ReadFile(filepath.Join(wt, ".agents", "skills", "sprint", "SKILL.md")); string(b) != "CURRENT" {
		t.Errorf("the committed mirror must now resolve to current canon, got %q", b)
	}
	if out, _ := exec.Command("git", "-C", wt, "ls-files", "--", ".agents/skills").Output(); strings.TrimSpace(string(out)) != "" {
		t.Errorf("the replaced mirror must be untracked: %q", out)
	}
	if isDirLink(filepath.Join(wt, ".claude", "skills")) {
		t.Error("a project-local .claude/skills (no canon marker) must be kept")
	}
	gi, _ := os.ReadFile(filepath.Join(wt, ".gitignore"))
	if strings.Contains(string(gi), "/.claude/skills/\n") || strings.Count(string(gi), "/.claude/skills\n") != 1 || !strings.HasPrefix(string(gi), "node_modules\n") {
		t.Errorf("the directory-only line must become the bare one, once, keeping the rest: %q", gi)
	}
	// a stale skills link is re-pointed
	wt = gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	old := t.TempDir()
	put(t, filepath.Join(old, "sprint", "SKILL.md"), oldCopy("sprint"))
	must(t, os.Symlink(old, filepath.Join(wt, ".claude", "skills")))
	LinkWorktree(canon, wt)
	if got := linkTarget(t, filepath.Join(wt, ".claude", "skills")); got != real(filepath.Join(canon, "skills")) {
		t.Errorf("a stale skills link must be re-pointed, got %s", got)
	}
	// outside git: links, no .gitignore
	plain := t.TempDir()
	LinkWorktree(canon, plain)
	if !isDirLink(filepath.Join(plain, ".claude", "agents")) || exists(filepath.Join(plain, ".gitignore")) {
		t.Error("a folder without git gets the links and no .gitignore")
	}
}

// t-74d8 (user's choice): in a linked worktree the ignore lines go to git's untracked info/exclude, so linking leaves no
// .gitignore change on the sprint's branch (one blocked `tkt land --finish`); git still ignores the links.
func TestLinkWorktreeLinkedWorktreeUsesExclude(t *testing.T) {
	canon, main := fakeCanon(t), gitRepo(t)
	must(t, os.WriteFile(filepath.Join(main, ".gitignore"), []byte("node_modules\n"), 0o644))
	must(t, exec.Command("git", "-C", main, "add", "-A").Run())
	must(t, exec.Command("git", "-C", main, "commit", "-qm", "c").Run())
	wt := filepath.Join(t.TempDir(), "wt")
	if out, err := exec.Command("git", "-C", main, "worktree", "add", "-q", "-b", "w", wt).CombinedOutput(); err != nil {
		t.Fatalf("worktree add: %v %s", err, out)
	}
	LinkWorktree(canon, wt)
	if gi, _ := os.ReadFile(filepath.Join(wt, ".gitignore")); string(gi) != "node_modules\n" {
		t.Errorf("a linked worktree's tracked .gitignore must stay as committed, got %q", gi)
	}
	if st, _ := exec.Command("git", "-C", wt, "status", "--porcelain").Output(); strings.TrimSpace(string(st)) != "" {
		t.Errorf("linking must leave the worktree clean (links ignored, no tracked change), status: %q", st)
	}
	ex, _ := exec.Command("git", "-C", wt, "rev-parse", "--git-path", "info/exclude").Output()
	p := strings.TrimSpace(string(ex))
	if !filepath.IsAbs(p) {
		p = filepath.Join(wt, p)
	}
	if b, _ := os.ReadFile(p); !strings.Contains(string(b), "/.claude/agents\n") || !strings.Contains(string(b), "/.claude/skills\n") {
		t.Errorf("info/exclude must carry the link lines, got %q", b)
	}
}

// t-74d8 (mutation sweep): the edges the first tests left open.
func TestLinkWorktreeEdges(t *testing.T) {
	canon := fakeCanon(t)
	// a TRACKED project skills folder with no canon marker is the project's: kept (only a tracked canon mirror is replaced)
	wt := gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude", "skills", "mine"), 0o755))
	must(t, os.WriteFile(filepath.Join(wt, ".claude", "skills", "mine", "x.md"), []byte("LOCAL"), 0o644))
	must(t, exec.Command("git", "-C", wt, "add", "-A").Run())
	must(t, exec.Command("git", "-C", wt, "commit", "-qm", "c").Run())
	LinkWorktree(canon, wt)
	if isDirLink(filepath.Join(wt, ".claude", "skills")) {
		t.Error("a tracked project skills folder without canon's marker must be kept")
	}
	// a canon without agents/ links no agents
	noAgents := t.TempDir()
	must(t, os.MkdirAll(filepath.Join(noAgents, "skills"), 0o755))
	wt = gitRepo(t)
	LinkWorktree(noAgents, wt)
	if exists(filepath.Join(wt, ".claude", "agents")) {
		t.Error("with no agents/ in canon, no .claude/agents may be made")
	}
	// a re-pointed agents link is ignored too (the line is added on that path, not only on a fresh link)
	wt = gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	must(t, os.Symlink(filepath.Join(t.TempDir(), "gone"), filepath.Join(wt, ".claude", "agents")))
	LinkWorktree(canon, wt)
	if !hasLine(filepath.Join(wt, ".gitignore"), "/.claude/agents") {
		t.Error("a re-pointed .claude/agents must be ignored")
	}
	// the user's own canon-reviewer.md (no canon:agent marker) makes their linked folder theirs: not re-pointed
	wt = gitRepo(t)
	mine := filepath.Join(t.TempDir(), "my-agents")
	must(t, os.MkdirAll(mine, 0o755))
	must(t, os.WriteFile(filepath.Join(mine, "canon-reviewer.md"), []byte("my own"), 0o644))
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	must(t, os.Symlink(mine, filepath.Join(wt, ".claude", "agents")))
	LinkWorktree(canon, wt)
	if got := linkTarget(t, filepath.Join(wt, ".claude", "agents")); got != real(mine) {
		t.Errorf("a folder whose canon-reviewer.md lacks the canon:agent marker is the user's: must stay, got %s", got)
	}
	// a project folder missing canon's files gets them copied in
	wt = gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude", "agents"), 0o755))
	LinkWorktree(canon, wt)
	if b, _ := os.ReadFile(filepath.Join(wt, ".claude", "agents", "canon-evaluator.md")); !strings.Contains(string(b), "canon:agent") {
		t.Error("an absent canon-evaluator.md must be copied into a project-owned agents folder")
	}
	// Windows line endings: lines are recognized, nothing is added twice; a last line without a newline gets one first
	wt = gitRepo(t)
	must(t, os.WriteFile(filepath.Join(wt, ".gitignore"), []byte("/.claude/agents\r\n/.claude/skills/\r\n/.claude/skills\r\nnode_modules"), 0o644))
	LinkWorktree(canon, wt)
	LinkWorktree(canon, wt)
	gi, _ := os.ReadFile(filepath.Join(wt, ".gitignore"))
	if c := strings.Count(string(gi), "/.claude/agents"); c != 1 {
		t.Errorf("a CRLF line must be recognized: /.claude/agents appears %d times in %q", c, gi)
	}
	if strings.Contains(string(gi), "/.claude/skills/") || strings.Count(string(gi), "/.claude/skills\r\n")+strings.Count(string(gi), "/.claude/skills\n") != 1 {
		t.Errorf("the directory-only line must go when the bare one exists, leaving one: %q", gi)
	}
	if !strings.Contains(string(gi), "node_modules\n/.agents/skills\n") {
		t.Errorf("a last line without a newline must get one before canon's lines: %q", gi)
	}
}

// t-74d8 (reviewer): a --separate-git-dir checkout (like a submodule) has a .git FILE but is a main checkout: its ignore
// lines go to the committed .gitignore, not git's exclude, so a teammate's clone gets them.
func TestLinkWorktreeSeparateGitDirIsMainCheckout(t *testing.T) {
	canon := fakeCanon(t)
	dir := filepath.Join(t.TempDir(), "proj")
	gd := filepath.Join(t.TempDir(), "proj.git")
	if out, err := exec.Command("git", "init", "-q", "--separate-git-dir", gd, dir).CombinedOutput(); err != nil {
		t.Skipf("git init --separate-git-dir: %v %s", err, out)
	}
	if fi, err := os.Lstat(filepath.Join(dir, ".git")); err != nil || fi.IsDir() {
		t.Fatal("the fixture must have a .git file")
	}
	if isLinkedWorktree(dir) {
		t.Fatal("a --separate-git-dir checkout is not a linked worktree")
	}
	LinkWorktree(canon, dir)
	if !hasLine(filepath.Join(dir, ".gitignore"), "/.claude/agents") {
		t.Error("a main checkout with a .git file must get its ignore lines in .gitignore")
	}
}

// t-f5e4, prod path: the daemon's session start in a worktree, the board's create-worktree route and (through the bash twin)
// `tkt land` link a worktree whose content a branch or cloud PR controls. A symlink planted there must never make canon write,
// create or delete anything outside the worktree.
func listing(t *testing.T, dir string) string {
	t.Helper()
	var b strings.Builder
	must(t, filepath.Walk(dir, func(p string, fi os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(dir, p)
		b.WriteString(rel + "|" + fi.Mode().String() + "|")
		if fi.Mode().IsRegular() {
			c, _ := os.ReadFile(p)
			b.Write(c)
		}
		b.WriteString("\n")
		return nil
	}))
	return b.String()
}

func plant(t *testing.T, target, link string) {
	t.Helper()
	must(t, os.MkdirAll(filepath.Dir(link), 0o755))
	if err := os.Symlink(target, link); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
}

func TestLinkWorktreeNeverWritesThroughPlantedLinks(t *testing.T) {
	canon := fakeCanon(t)
	t.Run("agent file symlinked to an outside file that holds the canon marker", func(t *testing.T) {
		wt, out := gitRepo(t), t.TempDir()
		victim := filepath.Join(out, "zshrc")
		must(t, os.WriteFile(victim, []byte("<!-- canon:agent -->\nmine\n"), 0o644))
		must(t, os.MkdirAll(filepath.Join(wt, ".claude", "agents"), 0o755))
		plant(t, victim, filepath.Join(wt, ".claude", "agents", "canon-evaluator.md"))
		did := LinkWorktree(canon, wt)
		if b, _ := os.ReadFile(victim); string(b) != "<!-- canon:agent -->\nmine\n" {
			t.Errorf("the outside file was written through the link: %q", b)
		}
		if !strings.Contains(strings.Join(did, "\n"), "not a regular file: left as is") {
			t.Errorf("the refusal must be reported, got %q", did)
		}
	})
	t.Run("agent file symlinked to a path that does not exist", func(t *testing.T) {
		wt, out := gitRepo(t), t.TempDir()
		victim := filepath.Join(out, "new-file")
		must(t, os.MkdirAll(filepath.Join(wt, ".claude", "agents"), 0o755))
		plant(t, victim, filepath.Join(wt, ".claude", "agents", "canon-evaluator.md"))
		LinkWorktree(canon, wt)
		if exists(victim) {
			t.Error("a dangling link made canon create a file outside the worktree")
		}
	})
	for _, dir := range []string{".claude", ".agents"} {
		t.Run(dir+" symlinked to an outside folder", func(t *testing.T) {
			wt, out := gitRepo(t), t.TempDir()
			must(t, os.WriteFile(filepath.Join(out, "keep"), []byte("x"), 0o644))
			plant(t, out, filepath.Join(wt, dir))
			before := listing(t, out)
			did := LinkWorktree(canon, wt)
			if after := listing(t, out); after != before {
				t.Errorf("the outside folder changed:\nbefore %q\nafter  %q", before, after)
			}
			if !strings.Contains(strings.Join(did, "\n"), "under a link: left as is") {
				t.Errorf("the refusal must be reported, got %q", did)
			}
		})
	}
	t.Run(".gitignore symlinked to an outside file in a main checkout", func(t *testing.T) {
		wt, out := gitRepo(t), t.TempDir()
		victim := filepath.Join(out, "shared-ignore")
		must(t, os.WriteFile(victim, []byte("node_modules\n"), 0o644))
		plant(t, victim, filepath.Join(wt, ".gitignore"))
		did := LinkWorktree(canon, wt)
		if b, _ := os.ReadFile(victim); string(b) != "node_modules\n" {
			t.Errorf("the outside .gitignore was appended to: %q", b)
		}
		if !strings.Contains(strings.Join(did, "\n"), "is not a regular file: left as is") {
			t.Errorf("the refusal must be reported, got %q", did)
		}
	})
}

// t-f5e4, prod path: every file canon writes into a worktree (the agent copies, the ignore file) goes through writeFileNoFollow.
// notRegular refuses a link first, so this is the layer under it: a link swapped in between the check and the open must still not
// be followed. Windows has no O_NOFOLLOW (noFollow is 0 there).
func TestWriteFileNoFollowRefusesALink(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no O_NOFOLLOW on Windows")
	}
	dir, out := t.TempDir(), t.TempDir()
	live := filepath.Join(out, "live")
	must(t, os.WriteFile(live, []byte("keep"), 0o644))
	plant(t, live, filepath.Join(dir, "to-live"))
	plant(t, filepath.Join(out, "gone"), filepath.Join(dir, "to-gone"))
	for _, l := range []string{"to-live", "to-gone"} {
		if writeFileNoFollow(filepath.Join(dir, l), []byte("canon")) == nil {
			t.Errorf("%s: a write through a link must fail", l)
		}
	}
	if b, _ := os.ReadFile(live); string(b) != "keep" {
		t.Errorf("the linked file was written: %q", b)
	}
	if exists(filepath.Join(out, "gone")) {
		t.Error("a dangling link made the write create its target")
	}
	plain := filepath.Join(dir, "plain")
	must(t, writeFileNoFollow(plain, []byte("canon")))
	if b, _ := os.ReadFile(plain); string(b) != "canon" {
		t.Errorf("a plain file must be written: %q", b)
	}
}

// t-d8af, prod path: the board's Turn on git (POST /api/track-changes) and its first snapshot (GET/POST /api/first-snapshot)
// call EnsureCanonIgnored, so a project that got canon's skills before git never saves the mirror.
func TestEnsureCanonIgnored(t *testing.T) {
	canon := fakeCanon(t)
	check := func(dir, rel string) bool {
		return exec.Command("git", "-C", dir, "check-ignore", "-q", "--", rel).Run() == nil
	}

	// a .gitignore ending in NUL bytes, no newline (the user's Windows file): every canon line is a whole line that git reads
	wt := gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(wt, ".claude"), 0o755))
	must(t, os.MkdirAll(filepath.Join(wt, ".agents"), 0o755))
	createDirLink(filepath.Join(canon, "skills"), filepath.Join(wt, ".claude", "skills"))
	createDirLink(filepath.Join(canon, "skills"), filepath.Join(wt, ".agents", "skills"))
	createDirLink(filepath.Join(canon, "agents"), filepath.Join(wt, ".claude", "agents"))
	must(t, os.WriteFile(filepath.Join(wt, ".gitignore"), []byte("x\x00\x00"), 0o644))
	EnsureCanonIgnored(canon, wt)
	b, _ := os.ReadFile(filepath.Join(wt, ".gitignore"))
	if !strings.HasPrefix(string(b), "x\x00\x00\n/.claude/skills\n") {
		t.Errorf("canon's first line must start on its own line after the user's bytes, got %q", b)
	}
	for _, rel := range []string{".claude/skills", ".agents/skills", ".claude/agents"} {
		if !check(wt, rel) {
			t.Errorf("%s is not ignored after EnsureCanonIgnored: %q", rel, b)
		}
	}
	for _, l := range []string{"/.claude/subagent-runs.jsonl", "/.tickets/*/gate-snapshot.txt*", "/.claude/settings.local.json"} {
		if !hasLine(filepath.Join(wt, ".gitignore"), l) {
			t.Errorf("missing %s", l)
		}
	}

	// a mirror and no .gitignore yet: one is created with canon's lines
	fresh := gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(fresh, ".agents", "skills"), 0o755))
	EnsureCanonIgnored(canon, fresh)
	if !hasLine(filepath.Join(fresh, ".gitignore"), "/.agents/skills") || !check(fresh, ".agents/skills") {
		t.Error("a mirror with no .gitignore must get one holding canon's lines")
	}

	// no mirror: nothing written
	plain := gitRepo(t)
	must(t, os.WriteFile(filepath.Join(plain, ".gitignore"), []byte("mine\n"), 0o644))
	if did := EnsureCanonIgnored(canon, plain); did != nil {
		t.Errorf("no mirror must write nothing, did %v", did)
	}
	if b, _ := os.ReadFile(filepath.Join(plain, ".gitignore")); string(b) != "mine\n" {
		t.Errorf("no mirror changed .gitignore to %q", b)
	}

	// not a git work tree: nothing written
	bare := t.TempDir()
	must(t, os.MkdirAll(filepath.Join(bare, ".claude", "skills"), 0o755))
	EnsureCanonIgnored(canon, bare)
	if _, err := os.Lstat(filepath.Join(bare, ".gitignore")); err == nil {
		t.Error("a folder without git must get no .gitignore")
	}

	// a symlinked .gitignore: the target is never written
	sym := gitRepo(t)
	must(t, os.MkdirAll(filepath.Join(sym, ".claude", "skills"), 0o755))
	outside := filepath.Join(t.TempDir(), "outside")
	must(t, os.WriteFile(outside, []byte("theirs\n"), 0o644))
	if err := os.Symlink(outside, filepath.Join(sym, ".gitignore")); err != nil {
		t.Skipf("symlink: %v", err)
	}
	EnsureCanonIgnored(canon, sym)
	if b, _ := os.ReadFile(outside); string(b) != "theirs\n" {
		t.Errorf("wrote through a symlinked .gitignore: %q", b)
	}

	// an unreadable .gitignore is never written (a failed read would look empty and the write would drop the user's lines)
	if runtime.GOOS != "windows" && os.Geteuid() != 0 {
		ur := gitRepo(t)
		must(t, os.MkdirAll(filepath.Join(ur, ".claude", "skills"), 0o755))
		p := filepath.Join(ur, ".gitignore")
		must(t, os.WriteFile(p, []byte("mine\n"), 0o200)) // writable, not readable
		EnsureCanonIgnored(canon, ur)
		must(t, os.Chmod(p, 0o644))
		if b, _ := os.ReadFile(p); string(b) != "mine\n" {
			t.Errorf("an unreadable .gitignore was written: %q", b)
		}
	}
}

// ── t-d816, prod paths: the board's worktree route, the daemon's session start and (EnsureCanonIgnored) Turn on git and the first
// snapshot, on a machine without bash. A project's own committed skills stay tracked and on disk; only canon's copies go. ──
func oldCopy(name string) string {
	return "---\nname: " + name + "\ndescription: old text\ncategory: dev\n---\nSTALE\n"
}

func put(t *testing.T, p, text string) {
	t.Helper()
	must(t, os.MkdirAll(filepath.Dir(p), 0o755))
	must(t, os.WriteFile(p, []byte(text), 0o644))
}

func gitOut(t *testing.T, dir string, args ...string) string {
	t.Helper()
	out, err := exec.Command("git", append([]string{"--literal-pathspecs", "-C", dir}, args...)...).CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v %s", args, err, out)
	}
	return string(out)
}

// skillsCase: a canon with sprint, capture and wrapup, and a linked worktree of a project whose .claude/skills is what prep wrote and committed.
func skillsCase(t *testing.T, prep func(skills string)) (canon, wt string) {
	t.Helper()
	canon = fakeCanon(t)
	for _, n := range []string{"capture", "wrapup"} {
		put(t, filepath.Join(canon, "skills", n, "SKILL.md"), "CURRENT "+n)
	}
	put(t, filepath.Join(canon, "skills", "sprint", "reference", "complete.md"), "CURRENT")
	main := gitRepo(t)
	put(t, filepath.Join(main, "f.txt"), "x")
	prep(filepath.Join(main, ".claude", "skills"))
	gitOut(t, main, "add", "-f", "-A")
	gitOut(t, main, "commit", "-qm", "c")
	wt = filepath.Join(t.TempDir(), "wt")
	gitOut(t, main, "worktree", "add", "-q", "-b", "w", wt)
	return canon, wt
}

func trackedSkills(t *testing.T, wt string) string {
	return gitOut(t, wt, "ls-files", "--", ".claude/skills")
}

func TestLinkWorktreeKeepsProjectSkills(t *testing.T) {
	const s = ".claude/skills/"
	outside := t.TempDir()
	mine := func(skills string) {
		put(t, filepath.Join(skills, "mine", "SKILL.md"), "---\nname: mine\n---\nMINE\n")
	}
	for _, c := range []struct {
		name    string
		prep    func(skills string)           // committed in the main checkout
		after   func(skills string)           // then, in the worktree, before linking
		tracked string                        // what git tracks in the folder afterwards
		status  string                        // git status afterwards
		links   map[string]string             // entry ("" is the folder) -> canon skill it links to ("" is skills/)
		says    []string                      // each must be in the report
		check   func(t *testing.T, sk string) // more, on the worktree's folder
	}{
		{name: "own skill", prep: mine, tracked: s + "mine/SKILL.md\n"},
		{name: "own skill beside a linked sprint", prep: func(k string) {
			mine(k)
			plant(t, "CANON/skills/sprint/SKILL.md", filepath.Join(k, "sprint", "SKILL.md"))
		}, tracked: s + "mine/SKILL.md\n" + s + "sprint/SKILL.md\n"},
		{name: "mirror", prep: func(k string) {
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(k, "capture", "SKILL.md"), oldCopy("capture"))
		}, status: "D  " + s + "capture/SKILL.md\nD  " + s + "sprint/SKILL.md\n", links: map[string]string{"": ""},
			says: []string{"untracked previously-committed mirror: " + s + "sprint", "untracked previously-committed mirror: " + s + "capture"}},
		{name: "CRLF mirror", prep: func(k string) {
			put(t, filepath.Join(k, "sprint", "SKILL.md"), strings.ReplaceAll(oldCopy("sprint"), "\n", "\r\n"))
		}, status: "D  " + s + "sprint/SKILL.md\n", links: map[string]string{"": ""}},
		{name: "mixed", prep: func(k string) {
			mine(k)
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(k, "capture", "sub", "x"), "old")
			put(t, filepath.Join(k, "capture", "SKILL.md"), oldCopy("capture"))
		}, tracked: s + "mine/SKILL.md\n", status: "D  " + s + "capture/SKILL.md\nD  " + s + "capture/sub/x\nD  " + s + "sprint/SKILL.md\n",
			links: map[string]string{"sprint": "sprint", "capture": "capture"}},
		{name: "ignored file in a copy", prep: func(k string) {
			put(t, filepath.Join(k, "..", "..", ".gitignore"), "*.log\n")
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(k, "capture", "SKILL.md"), oldCopy("capture"))
		}, after: func(k string) { put(t, filepath.Join(k, "sprint", "run.log"), "keep") },
			tracked: s + "sprint/SKILL.md\n", status: "D  " + s + "capture/SKILL.md\n", links: map[string]string{"capture": "capture"},
			says: []string{s + "sprint holds files that git does not track: left as is"},
			check: func(t *testing.T, k string) {
				if b, _ := os.ReadFile(filepath.Join(k, "sprint", "run.log")); string(b) != "keep" {
					t.Error("a file git does not track was deleted")
				}
			}},
		{name: "uncommitted edit in a copy", prep: func(k string) { put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint")) },
			after:   func(k string) { put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint")+"my edit") },
			tracked: s + "sprint/SKILL.md\n", status: " M " + s + "sprint/SKILL.md\n", says: []string{"could not untrack " + s + "sprint: left as is"}},
		{name: "canon names that are not copies", prep: func(k string) {
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(k, "capture", "SKILL.md"), "---\nname: capture\n---\n") // no category: line
			put(t, filepath.Join(k, "wrapup", "SKILL.md"), oldCopy("mine"))              // another name: line
			put(t, filepath.Join(k, "retired", "SKILL.md"), oldCopy("retired"))
		}, tracked: s + "capture/SKILL.md\n" + s + "retired/SKILL.md\n" + s + "wrapup/SKILL.md\n", status: "D  " + s + "sprint/SKILL.md\n", links: map[string]string{"sprint": "sprint"},
			says: []string{s + "capture has the name", s + "wrapup has the name", s + "retired: canon has no skill of that name now: left as is"}},
		{name: "no sprint beside it", prep: func(k string) { put(t, filepath.Join(k, "capture", "SKILL.md"), oldCopy("capture")) },
			tracked: s + "capture/SKILL.md\n", says: []string{s + "capture has the name"}},
		{name: "links that lead outside", prep: func(k string) { // both targets would pass as canon's copies: only the link checks keep them
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(outside, "wrapup", "SKILL.md"), oldCopy("wrapup"))
			put(t, filepath.Join(outside, "one.md"), oldCopy("capture"))
			plant(t, filepath.Join(outside, "wrapup"), filepath.Join(k, "wrapup"))
			plant(t, filepath.Join(outside, "one.md"), filepath.Join(k, "capture", "SKILL.md"))
		}, tracked: s + "capture/SKILL.md\n" + s + "wrapup\n", status: "D  " + s + "sprint/SKILL.md\n", links: map[string]string{"sprint": "sprint"},
			says: []string{s + "wrapup has the name", s + "capture has the name"},
			check: func(t *testing.T, k string) {
				if readDirLink(filepath.Join(k, "wrapup")) != filepath.Join(outside, "wrapup") || readDirLink(filepath.Join(k, "capture", "SKILL.md")) != filepath.Join(outside, "one.md") {
					t.Error("a link that leads outside was changed")
				}
				if b, _ := os.ReadFile(filepath.Join(outside, "wrapup", "SKILL.md")); string(b) != oldCopy("wrapup") {
					t.Error("something outside changed")
				}
			}},
		{name: "odd names", prep: func(k string) {
			put(t, filepath.Join(k, "sprint", "SKILL.md"), oldCopy("sprint"))
			put(t, filepath.Join(k, "*", "SKILL.md"), "mine")
			put(t, filepath.Join(k, "-r", "SKILL.md"), "mine")
			put(t, filepath.Join(k, "two words", "SKILL.md"), "mine")
			put(t, filepath.Join(k, "capture\nsprint", "SKILL.md"), "mine")
		}, tracked: s + "*/SKILL.md\n" + s + "-r/SKILL.md\n\"" + s + "capture\\nsprint/SKILL.md\"\n" + s + "two words/SKILL.md\n", status: "D  " + s + "sprint/SKILL.md\n", links: map[string]string{"sprint": "sprint"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			if runtime.GOOS == "windows" && c.name == "odd names" {
				t.Skip("no such file names on Windows")
			}
			canon, wt := skillsCase(t, c.prep)
			skills := filepath.Join(wt, ".claude", "skills")
			if l := filepath.Join(skills, "sprint", "SKILL.md"); readDirLink(l) == "CANON/skills/sprint/SKILL.md" { // the link names this run's canon
				must(t, os.Remove(l))
				plant(t, filepath.Join(canon, "skills", "sprint", "SKILL.md"), l)
				gitOut(t, wt, "commit", "-qam", "this canon")
			}
			if c.after != nil {
				c.after(skills)
			}
			did := strings.Join(LinkWorktree(canon, wt), "\n")
			if got := trackedSkills(t, wt); got != c.tracked {
				t.Errorf("tracked = %q, want %q", got, c.tracked)
			}
			if got := gitOut(t, wt, "status", "--porcelain"); got != c.status {
				t.Errorf("status = %q, want %q", got, c.status)
			}
			for e, want := range c.links {
				if got := linkTarget(t, filepath.Join(skills, e)); got != real(filepath.Join(canon, "skills", want)) {
					t.Errorf("%q links to %s, want canon's %q", e, got, want)
				}
			}
			if strings.Contains(c.name, "linked sprint") && strings.Contains(did, "left as is") {
				t.Errorf("a canon link needs no left as is line:\n%s", did)
			}
			for _, w := range c.says {
				if strings.Count(did, w) != 1 {
					t.Errorf("%q must be reported once, got:\n%s", w, did)
				}
			}
			if _, whole := c.links[""]; !whole {
				if b, err := os.ReadFile(filepath.Join(skills, "sprint", "reference", "complete.md")); strings.Contains(c.name, "linked sprint") && (err != nil || string(b) != "CURRENT") {
					t.Error("sprint/reference/complete.md does not resolve")
				}
				if isDirLink(skills) {
					t.Error("a folder that holds more than canon's copies must stay a folder")
				}
			}
			if c.check != nil {
				c.check(t, skills)
			}
		})
	}
}

// A skills folder that is itself a link: the project's own stays, canon's is handled as before.
func TestLinkWorktreeProjectFolderLink(t *testing.T) {
	out := t.TempDir()
	put(t, filepath.Join(out, "skills", "x", "f"), "keep")
	old := t.TempDir()
	put(t, filepath.Join(old, "skills", "sprint", "SKILL.md"), oldCopy("sprint"))
	for name, c := range map[string]struct {
		target string
		keep   bool
	}{
		"inside the project":           {"../shared", true},
		"inside the project, dangling": {"../none/skills", true},
		"outside, not canon":           {filepath.Join(out, "skills"), true},
		"outside, gone":                {filepath.Join(out, "gone"), false},
		"an older canon":               {filepath.Join(old, "skills"), false},
	} {
		t.Run(name, func(t *testing.T) {
			canon, wt := skillsCase(t, func(k string) {
				put(t, filepath.Join(k, "..", "..", "shared", "mine", "SKILL.md"), "mine")
				plant(t, c.target, k)
			})
			before := listing(t, out)
			did := strings.Join(LinkWorktree(canon, wt), "\n")
			link := filepath.Join(wt, ".claude", "skills")
			if c.keep {
				if got := readDirLink(link); got != c.target || gitOut(t, wt, "status", "--porcelain") != "" || !strings.Contains(did, ".claude/skills is the project's own link") {
					t.Errorf("the project's link must stay tracked and be named: -> %s, %q", got, did)
				}
			} else if linkTarget(t, link) != real(filepath.Join(canon, "skills")) || trackedSkills(t, wt) != "" {
				t.Errorf("must be re-pointed to canon and untracked: %s", did)
			}
			if after := listing(t, out); after != before {
				t.Errorf("the outside folder changed: %q", after)
			}
		})
	}
}

// Turn on git and the first snapshot in a main checkout: canon's staged copies leave the index, the project's skills and every file stay.
func TestEnsureCanonIgnoredKeepsProjectSkills(t *testing.T) {
	canon, wt := fakeCanon(t), gitRepo(t)
	put(t, filepath.Join(wt, ".claude", "skills", "sprint", "SKILL.md"), oldCopy("sprint"))
	put(t, filepath.Join(wt, ".claude", "skills", "mine", "SKILL.md"), "mine")
	gitOut(t, wt, "add", "-A")
	EnsureCanonIgnored(canon, wt)
	if got := trackedSkills(t, wt); got != ".claude/skills/mine/SKILL.md\n" {
		t.Errorf("tracked = %q, want the project's skill alone", got)
	}
	if !isRegular(filepath.Join(wt, ".claude", "skills", "sprint", "SKILL.md")) {
		t.Error("untracking must delete nothing")
	}
}

func TestSkillFront(t *testing.T) {
	for text, want := range map[string]struct {
		name         string
		category, ok bool
	}{
		"---\nname: a\ncategory: x\n---\n":          {"a", true, true},
		"---\r\nname: \ta \r\ncategory:\r\n---":     {"a", true, true},
		"---\nname: a\n---\ncategory: x\n":          {"a", false, true},
		"---\nname: a\nname: b\ncategory: x\n---\n": {"a", true, true},
		"---\nname: a\u00a0\ncategory: x\n---\n":    {"a\u00a0", true, true}, // only ASCII blanks are trimmed, as in bash
		"---\nname: a\ncategory: x\n":               {"", false, false},      // never closed
		"\n---\nname: a\ncategory: x\n---\n":        {"", false, false},
		"":                                          {"", false, false},
	} {
		if n, c, ok := skillFront([]byte(text)); n != want.name || c != want.category || ok != want.ok {
			t.Errorf("skillFront(%q) = %q, %v, %v; want %+v", text, n, c, ok, want)
		}
	}
}
