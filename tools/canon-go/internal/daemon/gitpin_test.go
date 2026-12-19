package daemon

import (
	"testing"

	"canon/internal/common"
)

// Protects the full-suite stamp on a signing host: a TestMain that dropped its PinFixtureGit call fails here on any host.
func TestFixtureGitPinned(t *testing.T) {
	if err := common.FixtureGitPinned(); err != nil {
		t.Fatal(err)
	}
}
