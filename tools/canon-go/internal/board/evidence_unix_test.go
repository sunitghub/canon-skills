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
	sha := evRepo(t, root)
	writeFile(t, filepath.Join(ev, "x:y@z.log"), "x\n")
	writeFile(t, filepath.Join(ev, "x:y.log"), "colon\n")
	if w := evFile(t, "t-aaaa", "x:y.log"); w.Code != http.StatusOK || w.Body.String() != "colon\n" {
		t.Errorf("a colon in a name = %d %q", w.Code, w.Body)
	}
	os.Remove(filepath.Join(ev, "x:y@z.log"))
	os.Remove(filepath.Join(ev, "x:y.log"))
	check := func() evAnswer { return evJSON(t, "/api/ticket-evidence?ticket=t-aaaa&check=1") }
	// evidence.sh names both "a?.log": the failed one must not pass for the other
	writeFile(t, filepath.Join(ev, "a?.log"), stampLog(sha, "1"))
	if got := verdictsOf(check()); got != "a?.log=fresh/1" {
		t.Errorf("alone: %q", got)
	}
	writeFile(t, filepath.Join(ev, "a@.log"), stampLog(sha, "0"))
	if got := verdictsOf(check()); got != "" {
		t.Errorf("two logs of one cleaned-up name: %q, want no verdict", got)
	}
	os.Remove(filepath.Join(ev, "a?.log"))
	os.Remove(filepath.Join(ev, "a@.log"))
	if os.Geteuid() != 0 {
		writeFile(t, filepath.Join(ev, "shut.log"), stampLog(sha, "1"))
		os.Chmod(filepath.Join(ev, "shut.log"), 0)
		if a := check(); !a.OK || len(a.Verdicts) != 0 {
			t.Errorf("a log nobody can open = %+v, want no verdict", a)
		}
		os.Remove(filepath.Join(ev, "shut.log"))
		os.Chmod(ev, 0o100)
		a := check()
		os.Chmod(ev, 0o755)
		if a.OK || !strings.Contains(a.Error, "permission denied") {
			t.Errorf("check of a folder it cannot list = %+v", a)
		}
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
	if a := check(); a.OK || !strings.Contains(a.Error, "link") {
		t.Errorf("check of a linked evidence folder = %+v", a)
	}
	if w := evFile(t, "t-aaaa", "secret.png"); w.Code != http.StatusNotFound {
		t.Errorf("through a linked evidence folder = %d", w.Code)
	}
}
