package daemon

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// t-15e9: Claude Code's typed `/model <m>` saves m as the user's default (`model` in <config dir>/settings.json). The stage switch types it,
// so a Cockpit run would leave every later Claude Code session on the Build model. typeModel snapshots the member before typing and a
// goroutine puts it back once Claude Code has written the typed value. Probed live 2026-12-17: the write lands within seconds, keeps the
// alias as typed, and the live session stays on the typed model after the old value is written back.

// modelDefaultMu is held from the snapshot to the restore (taken BEFORE the at-rest check, so a second session that waited behind the
// restore snapshots after it, never the typed value). restoreWait / restorePoll are vars so a test can shorten them.
var (
	modelDefaultMu sync.Mutex
	restoreWait    = 10 * time.Second
	restorePoll    = 100 * time.Millisecond
)

const settingsMaxBytes = 1 << 20

// modelDefaultErr carries the model.default reason a failed read, parse or write maps to.
type modelDefaultErr struct{ reason string }

func (e modelDefaultErr) Error() string { return e.reason }

// settingsPath is the Claude Code user settings file: $CLAUDE_CONFIG_DIR/settings.json, else ~/.claude/settings.json.
func settingsPath() string {
	dir := os.Getenv("CLAUDE_CONFIG_DIR")
	if dir == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return ""
		}
		dir = filepath.Join(home, ".claude")
	}
	return filepath.Join(dir, "settings.json")
}

// member is one top-level member of the settings object: byte offsets into the file.
type member struct {
	key             string
	start, vs, vend int // start of the key's quote; the value's first and one-past-last byte
}

// topMembers lists the top-level members of b, which must be exactly one JSON object (whitespace around it only).
func topMembers(b []byte) ([]member, error) {
	dec := json.NewDecoder(bytes.NewReader(b))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return nil, modelDefaultErr{"not_json_object"}
	}
	var out []member
	for dec.More() {
		prev := int(dec.InputOffset())
		t, err := dec.Token()
		key, ok := t.(string)
		if err != nil || !ok {
			return nil, modelDefaultErr{"not_json_object"}
		}
		start := prev
		for start < len(b) && strings.IndexByte(" \t\r\n,", b[start]) >= 0 {
			start++
		}
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return nil, modelDefaultErr{"not_json_object"}
		}
		vend := int(dec.InputOffset())
		out = append(out, member{key: key, start: start, vs: vend - len(raw), vend: vend})
	}
	if t, err := dec.Token(); err != nil || t != json.Delim('}') {
		return nil, modelDefaultErr{"not_json_object"}
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, modelDefaultErr{"trailing_data"}
	}
	return out, nil
}

// modelMember finds the `model` member of b: its index in the member list (-1 when absent). A second `model` key is refused.
func modelMember(b []byte) (ms []member, i int, err error) {
	ms, err = topMembers(b)
	if err != nil {
		return nil, -1, err
	}
	i = -1
	for n, m := range ms {
		if m.key == "model" {
			if i >= 0 {
				return nil, -1, modelDefaultErr{"duplicate_key"}
			}
			i = n
		}
	}
	return ms, i, nil
}

// modelString is the member's value when it is a JSON string ("" and false otherwise).
func modelString(b []byte, m member) (string, bool) {
	var s string
	if json.Unmarshal(b[m.vs:m.vend], &s) != nil {
		return "", false
	}
	return s, true
}

// readSettings reads the settings file the way a restore may touch it: a symlink is followed, the target must be a regular file of at most
// settingsMaxBytes. exists is false for a path with nothing there (a dangling symlink is an error, not absence).
func readSettings(path string) (b []byte, target string, mode fs.FileMode, exists bool, err error) {
	if _, e := os.Lstat(path); errors.Is(e, fs.ErrNotExist) {
		return nil, "", 0, false, nil
	} else if e != nil {
		return nil, "", 0, true, modelDefaultErr{"unreadable"}
	}
	target, err = filepath.EvalSymlinks(path)
	if err != nil {
		return nil, "", 0, true, modelDefaultErr{"unreadable"}
	}
	fi, err := os.Stat(target)
	if err != nil {
		return nil, "", 0, true, modelDefaultErr{"unreadable"}
	}
	if !fi.Mode().IsRegular() {
		return nil, "", 0, true, modelDefaultErr{"not_regular"}
	}
	if fi.Size() > settingsMaxBytes {
		return nil, "", 0, true, modelDefaultErr{"too_big"}
	}
	f, err := os.Open(target)
	if err != nil {
		return nil, "", 0, true, modelDefaultErr{"unreadable"}
	}
	defer f.Close()
	b, err = io.ReadAll(io.LimitReader(f, settingsMaxBytes+1))
	if err != nil {
		return nil, "", 0, true, modelDefaultErr{"unreadable"}
	}
	if len(b) > settingsMaxBytes {
		return nil, "", 0, true, modelDefaultErr{"too_big"}
	}
	return b, target, fi.Mode().Perm(), true, nil
}

// writeSettings replaces target with data: a temp file in the same folder (mode kept, chmod after the write: the umask applies to
// creation), then a rename onto the resolved target, so a symlinked settings.json stays a symlink.
func writeSettings(target string, mode fs.FileMode, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(target), ".settings-*.tmp")
	if err != nil {
		return err
	}
	name := tmp.Name()
	_, err = tmp.Write(data)
	if err == nil {
		err = tmp.Chmod(mode)
	}
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(name, target)
	}
	if err != nil {
		os.Remove(name)
	}
	return err
}

// modelDefault is the snapshot taken before the typed /model: whether the member existed and its exact value bytes.
type modelDefault struct {
	path string
	had  bool
	raw  []byte
	val  string
}

// snapshotModelDefault reads the user's default. nil with no reason: there is nothing to put back (no settings file, or the typed model
// is already the default, so Claude Code writes nothing). A non-empty reason: the file cannot be edited safely, the caller records it.
func snapshotModelDefault(path, typed string) (*modelDefault, string) {
	if path == "" {
		return nil, ""
	}
	b, _, _, exists, err := readSettings(path)
	if !exists && err == nil {
		return nil, ""
	}
	if err != nil {
		return nil, err.Error()
	}
	ms, i, err := modelMember(b)
	if err != nil {
		return nil, err.Error()
	}
	snap := &modelDefault{path: path}
	if i >= 0 {
		snap.had, snap.raw = true, append([]byte(nil), b[ms[i].vs:ms[i].vend]...)
		if v, ok := modelString(b, ms[i]); ok {
			snap.val = v
			if v == typed {
				return nil, ""
			}
		}
	}
	return snap, ""
}

// putBack restores the member in b to the snapshot, only when it now holds typed (the value Claude Code writes for the typed line). outcome:
// "restored", "waiting" (not typed yet, with changed telling whether the value moved off the snapshot), or "failed" with reason.
func (snap *modelDefault) putBack(typed string) (outcome, reason string, changed bool) {
	b, target, mode, exists, err := readSettings(snap.path)
	if !exists && err == nil {
		return "failed", "unreadable", false
	}
	if err != nil {
		return "failed", err.Error(), false
	}
	ms, i, err := modelMember(b)
	if err != nil {
		return "failed", err.Error(), false
	}
	if i < 0 {
		return "waiting", "", snap.had
	}
	cur, isStr := modelString(b, ms[i])
	if !isStr || cur != typed {
		return "waiting", "", !snap.had || !bytes.Equal(b[ms[i].vs:ms[i].vend], snap.raw)
	}
	var out []byte
	if snap.had {
		out = append(append(append([]byte(nil), b[:ms[i].vs]...), snap.raw...), b[ms[i].vend:]...)
	} else {
		lo, hi := ms[i].start, ms[i].vend
		switch {
		case i+1 < len(ms):
			hi = ms[i+1].start
		case i > 0:
			lo = ms[i-1].vend
		}
		out = append(append([]byte(nil), b[:lo]...), b[hi:]...)
	}
	if err := writeSettings(target, mode, out); err != nil {
		return "failed", "write_failed", false
	}
	return "restored", "", false
}

// restoreModelDefault runs in its own goroutine (the continue line is not delayed), holding modelDefaultMu from typeModel. It looks for
// Claude Code's write every restorePoll for up to restoreWait (one last look when the session ends), puts the snapshot back once the typed
// value is there, and records one model.default event.
func (s *server) restoreModelDefault(se *session, snap *modelDefault, typed string) {
	defer se.bg.Done()
	defer modelDefaultMu.Unlock()
	deadline := time.Now().Add(restoreWait)
	changed := false
	for last := false; ; {
		outcome, reason, moved := snap.putBack(typed)
		changed = moved
		switch outcome {
		case "restored":
			se.emit("model.default", map[string]string{"outcome": "restored"})
			return
		case "failed":
			se.emit("model.default", map[string]string{"outcome": "restore_failed", "reason": reason})
			return
		}
		if last {
			break
		}
		select {
		case <-se.done:
			last = true
		case <-time.After(restorePoll):
			last = time.Now().After(deadline)
		}
	}
	reason := "not_saved"
	if changed {
		reason = "changed_elsewhere"
	}
	se.emit("model.default", map[string]string{"outcome": "restore_failed", "reason": reason})
}
