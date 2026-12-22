package board

// The ticket viewer's read-only Evidence entry (t-bdba): what .tickets/<id>/evidence/ holds, whether each stamped log is still current, and the
// files themselves. Everything in the folder is untrusted (an agent, a cloud session or a pull request wrote it): no link is followed, nothing
// outside the folder is read, and only images and logs are served. Whether a log is current is tools/evidence.sh's rule alone (check --tsv).

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"canon/internal/common"
)

const (
	evidenceMaxFiles = 2000
	evidenceMaxDepth = 6
	evidenceLogTail  = 256 << 10
	evidenceMaxImage = 32 << 20
)

// evidenceCheckTimeout is a var so a test can shorten it.
var evidenceCheckTimeout = 60 * time.Second

var (
	evidenceTypes = map[string]string{".png": "image/png", ".gif": "image/gif", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".log": "text/plain; charset=utf-8"}
	// for display only: the two lines evidence.sh stamp writes itself. It alone says what they are worth (check).
	evidenceStampRe = regexp.MustCompile(`^HEAD [0-9a-f]{7,40} ([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)\r?$`)
	evidenceExitRe  = regexp.MustCompile(`^exit (0|[1-9][0-9]{0,2})\r?$`)
	errNoEvidence   = errors.New("no evidence folder")
	errEvidenceLink = errors.New("the evidence folder is a link or not a folder")
)

type evidenceFile struct {
	Path    string `json:"path"` // slash-separated, under evidence/
	Kind    string `json:"kind"` // log | image | other
	At      string `json:"at"`   // the file's time, UTC
	Stamped string `json:"stamped,omitempty"`
	Exit    string `json:"exit,omitempty"`
}

type evidenceVerdict struct {
	Name string `json:"name"`
	Kind string `json:"kind"` // fresh | covered | stale | unstamped
	Exit string `json:"exit"`
}

// evidencePlace is where a ticket's evidence lives and which checkout its logs are judged against. Bound to a worktree, that is the worktree's
// commit; the logs are the worktree's own when it has a copy of the ticket, else the project's (.tickets gitignored, as in canon).
func evidencePlace(root, id string) (tickets, checkout string) {
	tickets, checkout = ticketsDirForRoot(root), root
	wts := registeredWorktrees(root)
	if len(wts) == 0 {
		return tickets, checkout
	}
	all := loadTickets(root)
	annotateBranchDivergence(all, root)
	for _, t := range all {
		if t["id"] != id {
			continue
		}
		if wt := boundWorktree(t, root, wts); wt != nil {
			checkout = fmt.Sprint(wt["path"])
		}
		if dir, _, wt, ok := liveWorktreeFull(t, root, wts); ok && liveSafe(id, dir, wt) {
			tickets = filepath.Dir(dir)
		}
		break
	}
	return tickets, checkout
}

var evidenceLast struct {
	sync.Mutex
	key, tickets string
	at           time.Time
}

// evidenceTickets is evidencePlace's folder, reusing the last answer for some seconds: the list resolves it, and each of the view's images asks for
// the same ticket right after (finding the binding loads every ticket of the project).
func evidenceTickets(root, id string, reuse bool) string {
	key := root + "\x00" + id
	evidenceLast.Lock()
	defer evidenceLast.Unlock()
	if !reuse || evidenceLast.key != key || time.Since(evidenceLast.at) > 10*time.Second {
		evidenceLast.tickets, _ = evidencePlace(root, id)
		evidenceLast.key, evidenceLast.at = key, time.Now()
	}
	return evidenceLast.tickets
}

// plainDir is true for a real folder: not a symlink, nor a Windows junction (ModeIrregular).
func plainDir(fi os.FileInfo) bool {
	return fi.IsDir() && fi.Mode()&(os.ModeSymlink|os.ModeIrregular) == 0
}

// openEvidence opens evidence/ as a root of its own. errNoEvidence when there is none.
func openEvidence(tickets, id string) (*os.Root, error) {
	r, err := os.OpenRoot(tickets)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil, errNoEvidence
		}
		return nil, err
	}
	defer r.Close()
	for _, p := range []string{id, filepath.Join(id, "evidence")} {
		fi, err := r.Lstat(p)
		if errors.Is(err, fs.ErrNotExist) {
			return nil, errNoEvidence
		}
		if err != nil {
			return nil, err
		}
		if !plainDir(fi) {
			return nil, errEvidenceLink
		}
	}
	return r.OpenRoot(filepath.Join(id, "evidence"))
}

// evidenceList is every plain file under evidence/, sorted by path. A subfolder that cannot be read is named in unreadable; past the caps
// more is true. Links and special files are left out: they are never served.
func evidenceList(r *os.Root) (files []evidenceFile, unreadable []string, more bool, err error) {
	files = []evidenceFile{}
	seen := 0
	var walk func(dir string, depth int) error
	walk = func(dir string, depth int) error {
		d, err := r.Open(filepath.FromSlash(dir))
		if err != nil {
			return err
		}
		ents, err := d.ReadDir(-1)
		d.Close()
		if err != nil {
			return err
		}
		sort.Slice(ents, func(i, j int) bool { return ents[i].Name() < ents[j].Name() })
		for _, e := range ents {
			p := path.Join(dir, e.Name())
			if seen++; seen > evidenceMaxFiles { // folders and links count too
				more = true
				return nil
			}
			fi, err := r.Lstat(filepath.FromSlash(p))
			if err != nil {
				continue // removed meanwhile
			}
			switch {
			case plainDir(fi):
				if depth >= evidenceMaxDepth {
					more = true
				} else if walk(p, depth+1) != nil {
					unreadable = append(unreadable, p)
				}
			case fi.Mode().IsRegular():
				files = append(files, evidenceFileOf(r, p, fi))
			}
		}
		return nil
	}
	err = walk(".", 1)
	return files, unreadable, more, err
}

func evidenceFileOf(r *os.Root, p string, fi os.FileInfo) evidenceFile {
	f := evidenceFile{Path: p, Kind: "other", At: fi.ModTime().UTC().Format(time.RFC3339)}
	switch t := evidenceTypes[strings.ToLower(path.Ext(p))]; {
	case strings.HasPrefix(t, "image/"):
		f.Kind = "image"
	case t != "":
		f.Kind = "log"
		h, err := openPlain(r, p)
		if err != nil {
			break
		}
		defer h.Close()
		head := make([]byte, 128)
		n, _ := io.ReadFull(h, head)
		if m := evidenceStampRe.FindStringSubmatch(strings.SplitN(string(head[:n]), "\n", 2)[0]); m != nil {
			f.Stamped = m[1]
			tail := make([]byte, 64)
			n, _ := h.ReadAt(tail, max(0, fi.Size()-int64(len(tail))))
			if m := evidenceExitRe.FindStringSubmatch(lastLines(string(tail[:n]), 1)); m != nil {
				f.Exit = m[1]
			}
		}
	}
	return f
}

// openPlain opens a regular file under r through no link at any step: what was checked is what is open (SameFile), and a FIFO swapped in
// cannot block (the nonblock flag).
func openPlain(r *os.Root, p string) (*os.File, error) {
	if p == "." || strings.Contains(p, "\x00") || runtime.GOOS == "windows" && strings.ContainsAny(p, "\\:") || !filepath.IsLocal(filepath.FromSlash(p)) || path.Clean(p) != p {
		return nil, fs.ErrNotExist
	}
	parts := strings.Split(p, "/")
	var last os.FileInfo
	for i := range parts {
		fi, err := r.Lstat(filepath.FromSlash(path.Join(parts[:i+1]...)))
		if err != nil {
			return nil, err
		}
		if i < len(parts)-1 && !plainDir(fi) || i == len(parts)-1 && !fi.Mode().IsRegular() {
			return nil, errNotRegular
		}
		last = fi
	}
	f, err := r.OpenFile(filepath.FromSlash(p), os.O_RDONLY|common.NonblockFlag, 0)
	if err != nil {
		return nil, err
	}
	if fi, err := f.Stat(); err != nil || !os.SameFile(fi, last) {
		f.Close()
		return nil, errNotRegular
	}
	return f, nil
}

// evidenceAnswer is GET /api/ticket-evidence: {"ok":true,"files":[...],"unreadable":[...],"more":bool}, or {"ok":false,"error"} when
// the folder is there and cannot be read: never an empty list.
func evidenceAnswer(root, id string) map[string]any {
	r, err := openEvidence(evidenceTickets(root, id, false), id)
	if errors.Is(err, errNoEvidence) {
		return map[string]any{"ok": true, "files": []evidenceFile{}, "more": false}
	}
	if err == nil {
		defer r.Close()
		files, unreadable, more, lerr := evidenceList(r)
		if lerr == nil {
			return map[string]any{"ok": true, "files": files, "unreadable": unreadable, "more": more}
		}
		err = lerr
	}
	return map[string]any{"ok": false, "error": "could not read the evidence folder: " + evidenceWhy(err)}
}

// evidenceWhy is the error without the path os puts in it.
func evidenceWhy(err error) string {
	var pe *fs.PathError
	if errors.As(err, &pe) {
		return pe.Err.Error()
	}
	return err.Error()
}

type evidenceRun struct {
	done chan struct{}
	res  map[string]any
}

var (
	evidenceRunsMu sync.Mutex
	evidenceRuns   = map[string]*evidenceRun{}
)

// evidenceCheck is GET /api/ticket-evidence?check=1: {"ok":true,"verdicts":[...]}, or {"ok":false,"error"} when the check could not run. A
// second ask while one runs waits for its answer: the check runs git several times per log.
func evidenceCheck(root, id string) map[string]any {
	key := root + "\x00" + id
	evidenceRunsMu.Lock()
	run := evidenceRuns[key]
	if run != nil {
		evidenceRunsMu.Unlock()
		<-run.done
		return run.res
	}
	run = &evidenceRun{done: make(chan struct{}), res: map[string]any{"ok": false, "error": "the check stopped"}}
	evidenceRuns[key] = run
	evidenceRunsMu.Unlock()
	defer func() {
		evidenceRunsMu.Lock()
		delete(evidenceRuns, key)
		evidenceRunsMu.Unlock()
		close(run.done)
	}()
	run.res = runEvidenceCheck(root, id)
	return run.res
}

func runEvidenceCheck(root, id string) map[string]any {
	fail := func(why string) map[string]any { return map[string]any{"ok": false, "error": why} }
	bash, err := exec.LookPath("bash")
	if err != nil {
		return fail("bash is not available")
	}
	script := common.EnvOr("EVIDENCE_SH_BIN", filepath.Join(toolsDir, "evidence.sh"))
	if !exists(script) {
		return fail("tools/evidence.sh is missing from this canon install")
	}
	tickets, checkout := evidencePlace(root, id)
	r, err := openEvidence(tickets, id)
	if errors.Is(err, errNoEvidence) {
		return map[string]any{"ok": true, "verdicts": []evidenceVerdict{}}
	}
	if err != nil {
		return fail("could not read the evidence folder: " + evidenceWhy(err))
	}
	defer r.Close()
	if d, err := r.Open("."); err != nil { // evidence.sh would find no log in it
		return fail("could not read the evidence folder: " + evidenceWhy(err))
	} else {
		d.Close()
	}
	ctx, cancel := context.WithTimeout(context.Background(), evidenceCheckTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, bash, script, "check", id, "--tsv") // #nosec G204 -- fixed arguments, the id matched machinesTicketRe
	cmd.Dir = checkout
	cmd.WaitDelay = 2 * time.Second // a git child may hold the pipe open past the kill
	cmd.Env = append(os.Environ(), "CANON_TICKETS_DIR="+tickets, "GIT_OPTIONAL_LOCKS=0")
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	err = cmd.Run()
	if ctx.Err() != nil {
		return fail(fmt.Sprintf("the check took longer than %s", evidenceCheckTimeout))
	}
	if err != nil {
		return fail("evidence.sh check failed: " + strings.TrimSpace(lastLines(errOut.String(), 1)))
	}
	verdicts, names := []evidenceVerdict{}, map[string]int{}
	for _, l := range strings.Split(out.String(), "\n") {
		if l == "" {
			continue
		}
		f := strings.Split(strings.TrimSuffix(l, "\r"), "\t")
		if len(f) != 3 {
			return fail("evidence.sh check gave an answer the board can't read")
		}
		names[f[2]]++
		verdicts = append(verdicts, evidenceVerdict{Name: f[2], Kind: f[0], Exit: f[1]})
	}
	// evidence.sh cleans up odd names, so two logs can answer to one: neither gets a verdict. Nor does a log nobody can open.
	verdicts = slices.DeleteFunc(verdicts, func(v evidenceVerdict) bool {
		h, err := openPlain(r, v.Name)
		if err == nil {
			h.Close()
		}
		return err != nil || names[v.Name] > 1
	})
	return map[string]any{"ok": true, "verdicts": verdicts}
}

// serveEvidenceFile is GET /api/ticket-evidence-file: one image, or the end of one log as plain text. Anything else is 404.
func serveEvidenceFile(w http.ResponseWriter, root, id, p string) {
	notFound := func() { http.Error(w, "404 page not found", http.StatusNotFound) }
	w.Header().Set("X-Content-Type-Options", "nosniff")
	typ := evidenceTypes[strings.ToLower(path.Ext(p))]
	if typ == "" {
		notFound()
		return
	}
	r, err := openEvidence(evidenceTickets(root, id, true), id)
	if err != nil {
		notFound()
		return
	}
	defer r.Close()
	f, err := openPlain(r, p)
	if err != nil {
		notFound()
		return
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		notFound()
		return
	}
	limit, from, note := int64(evidenceMaxImage), int64(0), ""
	if strings.HasPrefix(typ, "text/") {
		if limit = evidenceLogTail; fi.Size() > limit {
			from = fi.Size() - limit
			note = fmt.Sprintf("[the first %d bytes are not shown]\n", from)
		}
	} else if fi.Size() > limit {
		notFound()
		return
	}
	body, err := io.ReadAll(io.NewSectionReader(f, from, limit))
	if err != nil {
		http.Error(w, "could not read the file", http.StatusInternalServerError)
		return
	}
	serveBytes(w, append([]byte(note), body...), typ)
}
