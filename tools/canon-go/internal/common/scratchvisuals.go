package common

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// t-448b: images pasted into the desktop composer before a scratch session (or its ticket) exists. They live in
// <cockpit state dir>/scratch-visuals/<s-id>/, keyed by the id alone: the board writes before Start and the daemon deletes at
// the end, and only the id is known to both (the session state dir hashes the project root, which the board cannot rebuild).
// This file is the one owner of that folder: where it is, what is written there, and every delete.

// ScratchIDRe is a scratch session id: the only shape a scratch-visuals folder is named by.
var ScratchIDRe = regexp.MustCompile(`^s-[a-z0-9]{4}$`)

const scratchVisualsDirName = "scratch-visuals"

// scratchImageExt maps a sniffed content type to the extension the file is saved under. The client's file name and type are
// never used: the bytes decide.
var scratchImageExt = map[string]string{"image/png": ".png", "image/jpeg": ".jpg", "image/gif": ".gif", "image/webp": ".webp"}

func scratchBase(stateDir string) string { return filepath.Join(stateDir, scratchVisualsDirName) }

// scratchFolder validates id and returns the id's folder. With create it makes the base and the folder 0700; without it a
// missing base or folder is not an error (exists false). A symlinked base or folder is always refused: a delete or write
// through one would leave the base.
func scratchFolder(stateDir, id string, create bool) (dir string, exists bool, err error) {
	if !ScratchIDRe.MatchString(id) {
		return "", false, fmt.Errorf("invalid scratch id")
	}
	if stateDir == "" {
		return "", false, fmt.Errorf("no state folder")
	}
	abs, err := filepath.Abs(stateDir)
	if err != nil {
		return "", false, err
	}
	base := scratchBase(abs)
	dir = filepath.Join(base, id)
	if create {
		if err := os.MkdirAll(base, 0o700); err != nil {
			return "", false, err
		}
		if err := os.Mkdir(dir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
			return "", false, err
		}
	}
	for _, p := range []string{base, dir} {
		fi, lerr := os.Lstat(p)
		if errors.Is(lerr, os.ErrNotExist) {
			return dir, false, nil
		}
		if lerr != nil {
			return "", false, lerr
		}
		if fi.Mode()&os.ModeSymlink != 0 || !fi.IsDir() {
			return "", false, fmt.Errorf("%s is not a plain folder", p)
		}
	}
	return dir, true, nil
}

// SaveScratchVisual writes raw (at most max bytes, a png, jpeg, gif or webp by its own bytes) into id's folder under a name
// this function picks (image-N.<ext>) and returns the absolute path. Nothing is written on a refusal.
func SaveScratchVisual(stateDir, id string, raw []byte, max int) (string, error) {
	if len(raw) == 0 || len(raw) > max {
		return "", fmt.Errorf("image must be 1 byte to %d MB", max>>20)
	}
	ext, ok := scratchImageExt[http.DetectContentType(raw)]
	if !ok {
		return "", fmt.Errorf("not a png, jpeg, gif or webp image")
	}
	if !ScratchIDRe.MatchString(id) {
		return "", fmt.Errorf("invalid scratch id")
	}
	if err := SecureStateDir(stateDir); err != nil {
		return "", err
	}
	dir, _, err := scratchFolder(stateDir, id, true)
	if err != nil {
		return "", err
	}
	for n := 1; n < 1000; n++ {
		p := filepath.Join(dir, fmt.Sprintf("image-%d%s", n, ext))
		f, err := os.OpenFile(p, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			return "", err
		}
		_, werr := f.Write(raw)
		if cerr := f.Close(); werr == nil {
			werr = cerr
		}
		if werr != nil {
			os.Remove(p)
			return "", werr
		}
		return p, nil
	}
	return "", fmt.Errorf("too many images in this draft")
}

// RemoveScratchVisuals deletes id's folder. A bad id, a symlinked base or folder, or a missing folder removes nothing.
func RemoveScratchVisuals(stateDir, id string) error {
	dir, exists, err := scratchFolder(stateDir, id, false)
	if err != nil || !exists {
		return err
	}
	return os.RemoveAll(dir)
}

// MoveScratchVisuals moves id's images into <ticketDir>/visuals/ (a taken name gets a -N suffix), rewrites each old absolute
// path in ticketDir's own *.md files to visuals/<name>, then removes the folder. Nothing is removed unless every image
// moved. A missing folder is a no-op.
func MoveScratchVisuals(stateDir, id, ticketDir string) error {
	dir, exists, err := scratchFolder(stateDir, id, false)
	if err != nil || !exists {
		return err
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	vis := filepath.Join(ticketDir, "visuals")
	// the ticket folder is project content (a repo can carry a symlinked visuals/): write only into plain folders
	if fi, err := os.Lstat(ticketDir); err != nil {
		return err
	} else if fi.Mode()&os.ModeSymlink != 0 || !fi.IsDir() {
		return fmt.Errorf("%s is not a plain folder", ticketDir)
	}
	if fi, err := os.Lstat(vis); err == nil && (fi.Mode()&os.ModeSymlink != 0 || !fi.IsDir()) {
		return fmt.Errorf("%s is not a plain folder", vis)
	}
	renames := map[string]string{} // old absolute path -> visuals/<name>
	for _, e := range ents {
		if !e.Type().IsRegular() {
			continue
		}
		if err := os.MkdirAll(vis, 0o755); err != nil {
			return err
		}
		old := filepath.Join(dir, e.Name())
		name, err := copyUnique(old, vis, e.Name())
		if err != nil {
			return err
		}
		renames[old] = "visuals/" + name
	}
	mds, _ := filepath.Glob(filepath.Join(ticketDir, "*.md"))
	for _, p := range mds {
		fi, err := os.Lstat(p)
		if err != nil || !fi.Mode().IsRegular() {
			continue
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		s := string(b)
		for old, rel := range renames {
			s = strings.ReplaceAll(s, old, rel)
		}
		if s != string(b) {
			if err := os.WriteFile(p, []byte(s), fi.Mode().Perm()); err != nil {
				return err
			}
		}
	}
	return os.RemoveAll(dir)
}

// copyUnique copies src into dstDir under name, or name-2, name-3 ... when taken; it never overwrites. It returns the name used.
func copyUnique(src, dstDir, name string) (string, error) {
	in, err := os.Open(src)
	if err != nil {
		return "", err
	}
	defer in.Close()
	ext := filepath.Ext(name)
	stem := strings.TrimSuffix(name, ext)
	cand := name
	for n := 2; n < 1000; n++ {
		out, err := os.OpenFile(filepath.Join(dstDir, cand), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
		if errors.Is(err, os.ErrExist) {
			cand = fmt.Sprintf("%s-%d%s", stem, n, ext)
			continue
		}
		if err != nil {
			return "", err
		}
		_, cerr := io.Copy(out, in)
		if e := out.Close(); cerr == nil {
			cerr = e
		}
		if cerr != nil {
			os.Remove(filepath.Join(dstDir, cand))
			return "", cerr
		}
		return cand, nil
	}
	return "", fmt.Errorf("too many images named %s", name)
}

// SweepScratchVisuals removes every id folder in the base whose last change is older than olderThan and whose id is not in
// keep (the resumable sessions). Run at daemon start, when no session is live yet: the age floor keeps a draft the person is
// still writing. It returns the ids it removed.
func SweepScratchVisuals(stateDir string, keep map[string]bool, olderThan time.Duration, now time.Time) []string {
	ents, err := os.ReadDir(scratchBase(stateDir))
	if err != nil {
		return nil
	}
	var removed []string
	for _, e := range ents {
		id := e.Name()
		if keep[id] || !ScratchIDRe.MatchString(id) || !e.IsDir() {
			continue
		}
		fi, err := e.Info()
		if err != nil || now.Sub(fi.ModTime()) < olderThan {
			continue
		}
		if RemoveScratchVisuals(stateDir, id) == nil {
			removed = append(removed, id)
		}
	}
	return removed
}
