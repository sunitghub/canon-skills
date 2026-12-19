package common

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

var fixtureGitPinned bool

// PinFixtureGit is for TestMain only (t-a875, the Go port of tests/helpers.sh's t-0304 pin): no host git setting reaches a
// fixture commit or tag. A host that signs (commit.gpgsign=true with a signer, in its global config or through
// GIT_CONFIG_COUNT/KEY/VALUE, which outranks a repo's own config) fails every fixture `git commit` with 128. Process-wide, because
// the code under test runs git too. Always overrides, never keeps the caller's value: the caller is the host.
func PinFixtureGit(dir string) error {
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		if k == "GIT_CONFIG_PARAMETERS" || k == "GIT_CONFIG_COUNT" || strings.HasPrefix(k, "GIT_CONFIG_KEY_") || strings.HasPrefix(k, "GIT_CONFIG_VALUE_") {
			os.Unsetenv(k)
		}
	}
	cfg := filepath.Join(dir, "gitconfig")
	body := "[user]\n\tname = canon-test\n\temail = canon-test@example.invalid\n[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n"
	if err := os.WriteFile(cfg, []byte(body), 0o600); err != nil {
		return err
	}
	os.Setenv("GIT_CONFIG_GLOBAL", cfg)
	os.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	fixtureGitPinned = true
	return nil
}

// FixtureGitPinned is each package's one-line test: a TestMain that dropped its PinFixtureGit call fails it in a normal run, on
// a host that does not sign, where nothing else would notice.
func FixtureGitPinned() error {
	if !fixtureGitPinned {
		return errors.New("TestMain did not call common.PinFixtureGit")
	}
	cfg := os.Getenv("GIT_CONFIG_GLOBAL")
	if cfg == "" || os.Getenv("GIT_CONFIG_NOSYSTEM") != "1" || os.Getenv("GIT_CONFIG_COUNT") != "" || os.Getenv("GIT_CONFIG_PARAMETERS") != "" {
		return errors.New("the fixture git pin was undone: GIT_CONFIG_GLOBAL/NOSYSTEM/COUNT/PARAMETERS changed")
	}
	if _, err := os.Stat(cfg); err != nil {
		return err
	}
	return nil
}
