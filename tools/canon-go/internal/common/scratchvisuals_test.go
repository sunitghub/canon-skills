package common

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// pngBytes is a real 1x1 png: SaveScratchVisual sniffs the bytes, not a name.
var pngBytes = []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\xf8\xff\xff?\x00\x05\xfe\x02\xfe\xa7\x9aq\xe5\x00\x00\x00\x00IEND\xaeB`\x82")

const testMax = 8 << 20

// secureTemp is a 0700 state folder, as SecureStateDir demands.
func secureTemp(t *testing.T) string {
	t.Helper()
	d := t.TempDir()
	if err := os.Chmod(d, 0o700); err != nil {
		t.Fatal(err)
	}
	return d
}

// Protects the delete guard every scratch-visuals delete goes through (killSession, discard route, daemon-start sweep): C8.
func TestScratchVisualRemoveRefusesWhatIsNotItsFolder(t *testing.T) {
	state := secureTemp(t)
	outside := t.TempDir()
	canary := filepath.Join(outside, "canary.txt")
	os.WriteFile(canary, []byte("keep"), 0o600)

	// a good id removes its own folder
	p, err := SaveScratchVisual(state, "s-ab12", pngBytes, testMax)
	if err != nil {
		t.Fatal(err)
	}
	if err := RemoveScratchVisuals(state, "s-ab12"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Dir(p)); !os.IsNotExist(err) {
		t.Fatalf("folder survived a valid remove: %v", err)
	}

	// invalid ids touch nothing
	os.MkdirAll(filepath.Join(state, "scratch-visuals", "s-ab12"), 0o700)
	for _, id := range []string{"", "t-ab12", "s-AB12", "s-ab1", "s-ab123", "s-../x", "../s-ab12", "s-ab12/", "s-ab 1", "s-ab1\u00a0", "s-ab1\n"} {
		RemoveScratchVisuals(state, id)
	}
	if _, err := os.Stat(filepath.Join(state, "scratch-visuals", "s-ab12")); err != nil {
		t.Fatalf("an invalid id removed a real folder: %v", err)
	}

	// a symlinked id folder: the target and the canary stay
	base := filepath.Join(state, "scratch-visuals")
	if err := os.Symlink(outside, filepath.Join(base, "s-cd34")); err != nil {
		t.Skip("no symlinks:", err)
	}
	if err := RemoveScratchVisuals(state, "s-cd34"); err == nil {
		t.Fatal("a symlinked id folder was accepted")
	}
	if _, err := os.Stat(canary); err != nil {
		t.Fatalf("canary gone through a symlinked id folder: %v", err)
	}

	// a symlinked base
	state2 := secureTemp(t)
	os.Symlink(outside, filepath.Join(state2, "scratch-visuals"))
	os.MkdirAll(filepath.Join(outside, "s-ef56"), 0o700)
	if err := RemoveScratchVisuals(state2, "s-ef56"); err == nil {
		t.Fatal("a symlinked base was accepted")
	}
	if _, err := os.Stat(filepath.Join(outside, "s-ef56")); err != nil {
		t.Fatalf("a folder behind a symlinked base was removed: %v", err)
	}
	if _, err := SaveScratchVisual(state2, "s-ef56", pngBytes, testMax); err == nil {
		t.Fatal("a save went through a symlinked base")
	}
	if ents, _ := os.ReadDir(filepath.Join(outside, "s-ef56")); len(ents) != 0 {
		t.Fatal("a save wrote behind a symlinked base")
	}
}

// Protects the board's upload route (C4): what may be written, and under what name.
func TestScratchVisualSaveRefusals(t *testing.T) {
	state := secureTemp(t)
	big := append(append([]byte{}, pngBytes...), make([]byte, 1024)...)
	cases := []struct {
		name string
		id   string
		raw  []byte
		max  int
	}{
		{"empty", "s-ab12", nil, testMax},
		{"over the cap", "s-ab12", big, len(big) - 1},
		{"text", "s-ab12", []byte("<script>alert(1)</script>"), testMax},
		{"svg", "s-ab12", []byte("<svg xmlns=\"http://www.w3.org/2000/svg\"/>"), testMax},
		{"binary junk", "s-ab12", []byte{0, 1, 2, 3, 0xff, 0xfe}, testMax},
		{"ticket id", "t-ab12", pngBytes, testMax},
		{"traversal id", "s-../x", pngBytes, testMax},
		{"upper id", "s-AB12", pngBytes, testMax},
	}
	for _, c := range cases {
		if p, err := SaveScratchVisual(state, c.id, c.raw, c.max); err == nil {
			t.Errorf("%s: saved %s", c.name, p)
		}
	}
	if _, err := os.Stat(filepath.Join(state, "scratch-visuals")); err == nil {
		t.Error("a refusal left the base behind")
	}
	p1, err := SaveScratchVisual(state, "s-ab12", pngBytes, testMax)
	if err != nil {
		t.Fatal(err)
	}
	p2, _ := SaveScratchVisual(state, "s-ab12", pngBytes, testMax)
	if filepath.Base(p1) != "image-1.png" || filepath.Base(p2) != "image-2.png" {
		t.Errorf("names %s %s", p1, p2)
	}
	if !filepath.IsAbs(p1) {
		t.Errorf("path not absolute: %s", p1)
	}
	if got, _ := os.ReadFile(p1); !bytes.Equal(got, pngBytes) {
		t.Error("saved bytes differ")
	}
}

// Protects Continue as ticket (adopt) and Ticket-mode Create: images land in the ticket's visuals/ and the text links follow (C9, C10).
func TestScratchVisualMoveRewritesLinks(t *testing.T) {
	state := secureTemp(t)
	tk := filepath.Join(t.TempDir(), "t-ab12")
	os.MkdirAll(filepath.Join(tk, "visuals"), 0o755)
	os.WriteFile(filepath.Join(tk, "visuals", "image-1.png"), []byte("taken"), 0o644)
	p, _ := SaveScratchVisual(state, "s-ab12", pngBytes, testMax)
	os.WriteFile(filepath.Join(tk, "ticket.md"), []byte("see ![image 1]("+p+")\n"), 0o644)
	os.WriteFile(filepath.Join(tk, "plan.md"), []byte("also "+p+" and "+p), 0o644)
	os.WriteFile(filepath.Join(tk, "notes.txt"), []byte(p), 0o644)

	if err := MoveScratchVisuals(state, "s-ab12", tk); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(tk, "visuals", "image-1.png")); string(b) != "taken" {
		t.Error("an existing visual was overwritten")
	}
	if b, _ := os.ReadFile(filepath.Join(tk, "visuals", "image-1-2.png")); !bytes.Equal(b, pngBytes) {
		t.Error("the moved image is missing or differs")
	}
	if b, _ := os.ReadFile(filepath.Join(tk, "ticket.md")); string(b) != "see ![image 1](visuals/image-1-2.png)\n" {
		t.Errorf("ticket.md: %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(tk, "plan.md")); strings.Contains(string(b), state) {
		t.Errorf("plan.md still names the old path: %q", b)
	}
	if b, _ := os.ReadFile(filepath.Join(tk, "notes.txt")); string(b) != p {
		t.Error("a non-.md file was rewritten")
	}
	if _, err := os.Stat(filepath.Join(state, "scratch-visuals", "s-ab12")); !os.IsNotExist(err) {
		t.Error("the scratch folder survived the move")
	}
	if err := MoveScratchVisuals(state, "s-ab12", tk); err != nil {
		t.Errorf("moving a missing folder: %v", err)
	}
}

// Protects daemon start (C7): an old folder no session can resume goes; a young one, a resumable one and anything not shaped like an id stay.
func TestScratchVisualSweep(t *testing.T) {
	state := secureTemp(t)
	base := filepath.Join(state, "scratch-visuals")
	now := time.Now()
	mk := func(name string, age time.Duration) {
		d := filepath.Join(base, name)
		os.MkdirAll(d, 0o700)
		old := now.Add(-age)
		os.Chtimes(d, old, old)
	}
	mk("s-old1", 48*time.Hour)
	mk("s-keep", 48*time.Hour)
	mk("s-new1", time.Hour)
	mk("notanid", 48*time.Hour)
	removed := SweepScratchVisuals(state, map[string]bool{"s-keep": true}, 24*time.Hour, now)
	if len(removed) != 1 || removed[0] != "s-old1" {
		t.Fatalf("removed %v", removed)
	}
	for _, keep := range []string{"s-keep", "s-new1", "notanid"} {
		if _, err := os.Stat(filepath.Join(base, keep)); err != nil {
			t.Errorf("%s was removed: %v", keep, err)
		}
	}
}

// Protects Continue as ticket and Ticket-mode Create against a ticket folder that carries a symlinked visuals/ or is itself a
// link: nothing is written through it and the pasted images stay where they are (security review of t-448b).
func TestScratchVisualMoveRefusesLinkedTicketFolders(t *testing.T) {
	state := secureTemp(t)
	outside := t.TempDir()
	p, _ := SaveScratchVisual(state, "s-ab12", pngBytes, testMax)

	tk := filepath.Join(t.TempDir(), "t-ab12")
	os.MkdirAll(tk, 0o755)
	if err := os.Symlink(outside, filepath.Join(tk, "visuals")); err != nil {
		t.Skip("no symlinks:", err)
	}
	if err := MoveScratchVisuals(state, "s-ab12", tk); err == nil {
		t.Fatal("a symlinked visuals/ was accepted")
	}
	link := filepath.Join(t.TempDir(), "t-cd34")
	os.Symlink(outside, link)
	if err := MoveScratchVisuals(state, "s-ab12", link); err == nil {
		t.Fatal("a symlinked ticket folder was accepted")
	}
	if ents, _ := os.ReadDir(outside); len(ents) != 0 {
		t.Fatalf("an image was written through a link: %v", ents)
	}
	if _, err := os.Stat(p); err != nil {
		t.Fatalf("the pasted image was lost on a refusal: %v", err)
	}
}

// Protects the scratch id gate every route and the daemon share: an unanchored id would let `x/../s-abcd` build a path outside
// the scratch folder; and each accepted image type keeps its own extension (mutation sweep of t-448b).
func TestScratchVisualIDGateAndTypes(t *testing.T) {
	for _, bad := range []string{"x/../s-ab12", "xs-ab12", "s-ab12x", "s-ab12\n", "s-ab1", "S-ab12"} {
		if ScratchIDRe.MatchString(bad) {
			t.Errorf("id %q accepted", bad)
		}
	}
	state := secureTemp(t)
	for ext, raw := range map[string][]byte{
		".jpg":  []byte("\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"),
		".gif":  []byte("GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;"),
		".webp": []byte("RIFF\x1a\x00\x00\x00WEBPVP8L\x0d\x00\x00\x00/\x00\x00\x00\x10\x07\x10\x11\x11\x88\x88\xfe\x07\x00"),
	} {
		p, err := SaveScratchVisual(state, "s-ab12", raw, testMax)
		if err != nil || filepath.Ext(p) != ext {
			t.Errorf("%s image saved as %q, err %v", ext, p, err)
		}
	}
	// the 999th image fits, the 1000th does not
	full := secureTemp(t)
	dir := filepath.Join(full, "scratch-visuals", "s-cd34")
	os.MkdirAll(dir, 0o700)
	for n := 1; n <= 999; n++ {
		os.WriteFile(filepath.Join(dir, fmt.Sprintf("image-%d.png", n)), nil, 0o600)
	}
	if _, err := SaveScratchVisual(full, "s-cd34", pngBytes, testMax); err == nil {
		t.Fatal("a 1000th image was written")
	}
}

// Protects the move against a ticket folder or visuals/ that is a plain file (as well as a link), and the sweep's skip rules:
// a kept id, a name that is no id, a file, and a folder younger than the age floor stay; one exactly at the floor goes.
func TestScratchVisualMoveAndSweepEdges(t *testing.T) {
	state := secureTemp(t)
	if _, err := SaveScratchVisual(state, "s-ab12", pngBytes, testMax); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "t-ab12")
	os.WriteFile(file, []byte("x"), 0o644)
	if err := MoveScratchVisuals(state, "s-ab12", file); err == nil {
		t.Error("a ticket folder that is a file was accepted")
	}
	tk := filepath.Join(t.TempDir(), "t-cd34")
	os.MkdirAll(tk, 0o755)
	os.WriteFile(filepath.Join(tk, "visuals"), []byte("x"), 0o644)
	if err := MoveScratchVisuals(state, "s-ab12", tk); err == nil {
		t.Error("a visuals/ that is a file was accepted")
	}

	sw := secureTemp(t)
	base := filepath.Join(sw, "scratch-visuals")
	now := time.Now()
	old := now.Add(-24 * time.Hour)
	mk := func(name string) {
		d := filepath.Join(base, name)
		os.MkdirAll(d, 0o700)
		os.Chtimes(d, old, old)
	}
	mk("s-edge")
	os.WriteFile(filepath.Join(base, "s-file"), []byte("x"), 0o600)
	os.Chtimes(filepath.Join(base, "s-file"), old, old)
	removed := SweepScratchVisuals(sw, nil, 24*time.Hour, now)
	if len(removed) != 1 || removed[0] != "s-edge" {
		t.Fatalf("removed %v, want only s-edge", removed)
	}
	if _, err := os.Stat(filepath.Join(base, "s-file")); err != nil {
		t.Errorf("a plain file named like an id was removed: %v", err)
	}
}
