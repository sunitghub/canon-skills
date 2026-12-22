//go:build !windows

package board

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// t-bdba: links and special files under evidence/ are neither listed nor served, inside or outside the folder, and an unreadable folder says so.
func TestTicketEvidenceLinksAndUnreadable(t *testing.T) {
	root, ev := evProject(t)
	writeFile(t, filepath.Join(root, "out", "secret.png"), "SECRET")
	writeFile(t, filepath.Join(ev, "real", "a.png"), "PNG")
	for name, to := range map[string]string{"out.png": filepath.Join(root, "out", "secret.png"), "in.png": "real/a.png", "outdir": filepath.Join(root, "out"), "indir": "real"} {
		if err := os.Symlink(to, filepath.Join(ev, name)); err != nil {
			t.Fatal(err)
		}
	}
	if err := syscall.Mkfifo(filepath.Join(ev, "pipe.log"), 0o644); err != nil {
		t.Fatal(err)
	}
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.OK || len(a.Files) != 1 || a.Files[0].Path != "real/a.png" {
		t.Fatalf("list = %+v, want the one plain file", a)
	}
	t0 := time.Now()
	for _, p := range []string{"out.png", "in.png", "outdir/secret.png", "indir/a.png", "pipe.log"} {
		if w := evFile(t, "t-aaaa", p); w.Code != http.StatusNotFound || strings.Contains(w.Body.String(), "SECRET") {
			t.Errorf("%s = %d %.40q, want 404", p, w.Code, w.Body)
		}
	}
	if time.Since(t0) > 2*time.Second {
		t.Error("the FIFO blocked a request")
	}
	if os.Geteuid() != 0 {
		os.Chmod(filepath.Join(ev, "real"), 0)
		if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); !a.OK || len(a.Unreadable) != 1 || a.Unreadable[0] != "real" {
			t.Errorf("unreadable subfolder = %+v", a)
		}
		os.Chmod(filepath.Join(ev, "real"), 0o755)
		os.Chmod(ev, 0)
		a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa")
		os.Chmod(ev, 0o755)
		if a.OK || !strings.Contains(a.Error, "permission denied") || strings.Contains(a.Error, root) {
			t.Errorf("unreadable folder = %+v", a)
		}
	}
	// the evidence folder itself a link: refused, and said
	os.Rename(ev, ev+"-real")
	os.Symlink(filepath.Join(root, "out"), ev)
	if a := evJSON(t, "/api/ticket-evidence?ticket=t-aaaa"); a.OK || !strings.Contains(a.Error, "link") {
		t.Errorf("a linked evidence folder = %+v", a)
	}
	if w := evFile(t, "t-aaaa", "secret.png"); w.Code != http.StatusNotFound {
		t.Errorf("through a linked evidence folder = %d", w.Code)
	}
}
