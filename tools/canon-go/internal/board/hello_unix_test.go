//go:build !windows

package board

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Protects the board key read at board start (t-84b7): a FIFO planted as board-key is refused without hanging the start.
func TestBoardKeyRefusesAFIFOWithoutHanging(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "state")
	os.MkdirAll(dir, 0o700)
	mkfifo(t, filepath.Join(dir, boardKeyName))
	done := make(chan error, 1)
	go func() { _, err := loadBoardKey(dir); done <- err }()
	select {
	case err := <-done:
		if err == nil {
			t.Error("accepted a FIFO as the key")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("loadBoardKey hung on a FIFO")
	}
}
