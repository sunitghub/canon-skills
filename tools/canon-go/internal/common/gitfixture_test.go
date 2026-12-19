package common

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// TestMain pins the fixture git config (t-a875) before any test: the other tests here commit in fixture repos.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "canon-gitcfg-")
	if err != nil {
		panic(err)
	}
	if err := PinFixtureGit(dir); err != nil {
		panic(err)
	}
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

func TestFixtureGitPinned(t *testing.T) {
	if err := FixtureGitPinned(); err != nil {
		t.Fatal(err)
	}
}

// Protects the full-suite stamp and the pre-commit hook's covering suites on a signing host (Claude cloud): the hostile env is built
// here, so the guard fails on any host when the pin breaks, not only on a signing one.
func TestPinFixtureGit(t *testing.T) {
	home := t.TempDir()
	os.WriteFile(filepath.Join(home, ".gitconfig"), []byte("[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = /usr/bin/false\n"), 0o600)
	t.Setenv("HOME", home)
	t.Setenv("GIT_CONFIG_COUNT", "2")
	t.Setenv("GIT_CONFIG_KEY_0", "commit.gpgsign")
	t.Setenv("GIT_CONFIG_VALUE_0", "true")
	t.Setenv("GIT_CONFIG_KEY_1", "gpg.program")
	t.Setenv("GIT_CONFIG_VALUE_1", "/usr/bin/false")
	t.Setenv("GIT_CONFIG_PARAMETERS", "'tag.gpgsign=true'")
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(home, ".gitconfig"))
	t.Setenv("GIT_CONFIG_NOSYSTEM", "0")
	// the control: the hostile env really does fail a commit, so a pass below is the pin's doing
	repo := t.TempDir()
	run := func(args ...string) (string, error) {
		out, err := exec.Command("git", append([]string{"-C", repo}, args...)...).CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}
	if out, err := exec.Command("git", "init", "-q", repo).CombinedOutput(); err != nil {
		t.Skipf("git unavailable: %v %s", err, out)
	}
	if _, err := run("commit", "-q", "--allow-empty", "-m", "control"); err == nil {
		t.Fatal("the hostile env did not stop a signed commit: the test proves nothing")
	}
	if err := PinFixtureGit(t.TempDir()); err != nil {
		t.Fatal(err)
	}
	if out, err := run("commit", "-q", "--allow-empty", "-m", "one"); err != nil {
		t.Fatalf("commit after the pin: %v %s", err, out)
	}
	if out, err := run("tag", "-a", "v1", "-m", "v1"); err != nil {
		t.Fatalf("tag after the pin: %v %s", err, out)
	}
	if out, _ := run("config", "--get", "commit.gpgsign"); out != "false" {
		t.Errorf("commit.gpgsign = %q, want false", out)
	}
	if out, _ := run("config", "--get", "user.email"); out != "canon-test@example.invalid" {
		t.Errorf("user.email = %q", out)
	}
	for _, k := range []string{"GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_1", "GIT_CONFIG_PARAMETERS"} {
		if v, ok := os.LookupEnv(k); ok {
			t.Errorf("%s survived: %q", k, v)
		}
	}
	if os.Getenv("GIT_CONFIG_NOSYSTEM") != "1" {
		t.Error("GIT_CONFIG_NOSYSTEM is not 1")
	}
}
