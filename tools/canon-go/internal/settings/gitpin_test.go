package settings

import (
	"os"
	"testing"

	"canon/internal/common"
)

// TestMain pins the fixture git config (t-a875): no host git setting (a signing host) reaches a fixture commit.
func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "canon-gitcfg-")
	if err != nil {
		panic(err)
	}
	if err := common.PinFixtureGit(dir); err != nil {
		panic(err)
	}
	code := m.Run()
	os.RemoveAll(dir)
	os.Exit(code)
}

// Protects the full-suite stamp on a signing host: a TestMain that dropped its PinFixtureGit call fails here on any host.
func TestFixtureGitPinned(t *testing.T) {
	if err := common.FixtureGitPinned(); err != nil {
		t.Fatal(err)
	}
}
