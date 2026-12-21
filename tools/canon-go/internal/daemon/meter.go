package daemon

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"canon/internal/transcript"
)

// sessionMeter is the ambient per-session figures (t-d00c): derived read-only from the claude
// transcripts token-spend already reads, held in memory only (no new file or setting).
// CachePct is cache_read / (input + cache_creation + cache_read), the same split token-spend prints.
type sessionMeter struct {
	CachePct  int `json:"cache_pct"`
	LLMCalls  int `json:"llm_calls"`
	ToolCalls int `json:"tool_calls"`
	SubAgents int `json:"sub_agents"`
	// t-94ca: never sent. The stamp of the newest bridge_status line (Claude accepted Remote Control); its URL is never kept.
	bridgeAt time.Time
	// t-9cc4: never sent. The newest message of the MAIN transcript (no sub-agent) that names a full Claude id, and when it was sent.
	mainModel string
	mainAt    time.Time
}

// meterEntry is one session's running count (t-c21a): /sessions is polled every 5 s while the transcript grows, so each file
// is read on from the end of its last complete line instead of from the start. seen, fresh and cread carry the dedupe and the
// token sums across reads, so the counts equal a full scan of the same files.
type meterEntry struct {
	sig          string
	m            sessionMeter
	files        map[string]meterFile
	seen         map[string]bool
	fresh, cread int64
	firstSeen    time.Time // t-94ca: when this daemon first found the transcript; survives a recount of the same one
}

type meterFile struct {
	fi  os.FileInfo
	off int64 // bytes counted: through the last newline read
}

var (
	meterMu        sync.Mutex
	meterCache     = map[string]*meterEntry{}
	meterReadBytes atomic.Int64 // transcript bytes read, for the tests and the polling budget
)

func claudeConfigDir() string {
	if dir := os.Getenv("CLAUDE_CONFIG_DIR"); dir != "" {
		return dir
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, ".claude")
}

// meterFor returns the meter for a claude session id, or nil when its transcript is missing.
// /sessions is polled: an unchanged set of files (size and mtime) is served from the cache; a grown file is read only past its
// last counted line; a file that shrank, was replaced or went away, or a new one, starts the count again from the start.
func meterFor(sid string) *sessionMeter {
	dir := claudeConfigDir()
	if sid == "" || dir == "" {
		return nil
	}
	mains, err := filepath.Glob(filepath.Join(dir, "projects", "*", sid+".jsonl"))
	if err != nil || len(mains) == 0 {
		return nil
	}
	subs, _ := filepath.Glob(filepath.Join(filepath.Dir(mains[0]), sid, "subagents", "agent-*.jsonl"))
	files := append([]string{mains[0]}, subs...)
	sig := ""
	stats := map[string]os.FileInfo{}
	for _, f := range files {
		if st, err := os.Stat(f); err == nil {
			stats[f] = st
			sig += f + "|" + st.ModTime().String() + "|" + strconv.FormatInt(st.Size(), 10) + ";"
		}
	}
	meterMu.Lock()
	defer meterMu.Unlock() // one reader per daemon: two polls never read the same bytes twice
	e := meterCache[sid]
	if e != nil && e.sig == sig {
		m := e.m
		return &m
	}
	if e == nil || !meterContinues(e, stats) {
		first := time.Now()
		if e != nil {
			first = e.firstSeen // a recount of the same transcript is not a new sighting
		}
		e = &meterEntry{files: map[string]meterFile{}, seen: map[string]bool{}}
		e.firstSeen = first
	}
	e.m.SubAgents = len(subs)
	// Sub-agent files first so a message id in both counts once, as token-spend does.
	for i := len(files) - 1; i >= 0; i-- {
		st, ok := stats[files[i]]
		if !ok {
			continue
		}
		f := e.files[files[i]]
		e.files[files[i]] = meterFile{st, meterScan(files[i], f.off, e, i == 0)}
	}
	if e.fresh+e.cread > 0 { // the sums only grow within one count, and a new count starts at 0
		e.m.CachePct = int(e.cread * 100 / (e.fresh + e.cread))
	}
	e.sig = sig
	meterCache[sid] = e
	m := e.m
	return &m
}

// meterFirstSeen is when the transcript of claude session sid was first found (zero when it has not been).
func meterFirstSeen(sid string) time.Time {
	meterMu.Lock()
	defer meterMu.Unlock()
	if e := meterCache[sid]; e != nil {
		return e.firstSeen
	}
	return time.Time{}
}

// meterContinues reports whether every counted file is still the same file, no shorter than what was counted.
func meterContinues(e *meterEntry, stats map[string]os.FileInfo) bool {
	for path, f := range e.files {
		st, ok := stats[path]
		if !ok || !os.SameFile(f.fi, st) || st.Size() < f.off {
			return false
		}
	}
	return true
}

// meterPrune drops the counts of sessions /sessions no longer lists (live: their conversation ids).
func meterPrune(live map[string]bool) {
	meterMu.Lock()
	defer meterMu.Unlock()
	for sid := range meterCache {
		if !live[sid] {
			delete(meterCache, sid)
		}
	}
}

// meterScan counts the complete lines of path after off and returns the offset after the last newline it read; a last line
// still being written is left for the next read.
func meterScan(path string, off int64, e *meterEntry, main bool) int64 {
	f, err := os.Open(path)
	if err != nil {
		return off
	}
	defer f.Close()
	if _, err := f.Seek(off, io.SeekStart); err != nil {
		return off
	}
	rd := bufio.NewReaderSize(f, 1<<20)
	for {
		raw, err := rd.ReadBytes('\n')
		if err != nil { // EOF before a newline: not a whole line yet
			meterReadBytes.Add(int64(len(raw)))
			return off
		}
		meterReadBytes.Add(int64(len(raw)))
		off += int64(len(raw))
		meterLine(raw, e, main)
	}
}

var bridgeStatusMark = []byte(`"subtype":"bridge_status"`)

func meterLine(raw []byte, e *meterEntry, main bool) {
	if bytes.Contains(raw, bridgeStatusMark) { // t-94ca: only the stamp is read; the line carries the session URL and ids
		var l struct {
			Type, Subtype, Timestamp string
		}
		if json.Unmarshal(raw, &l) == nil && l.Type == "system" && l.Subtype == "bridge_status" {
			if t, err := time.Parse(time.RFC3339, l.Timestamp); err == nil && t.After(e.m.bridgeAt) {
				e.m.bridgeAt = t
			}
		}
		return
	}
	a, ok := transcript.ParseAssistant(raw)
	if !ok || a.ID == "" { // synthetic turns have no msg_ id
		return
	}
	if main && transcript.ClaudeID(a.Model) != "" {
		if t, err := time.Parse(time.RFC3339, a.TS); err == nil && !t.Before(e.m.mainAt) {
			e.m.mainModel, e.m.mainAt = a.Model, t
		}
	}
	// Claude Code writes each content block of one API message as its own line, all with the message's id and usage: the call
	// and its tokens count once per message id, each tool_use once per block id (the t-d00c review: by message id, 74% were lost).
	if !e.seen["m:"+a.ID] {
		e.seen["m:"+a.ID] = true
		e.m.LLMCalls++
		e.fresh += a.In + a.CacheWrite
		e.cread += a.CacheRead
	}
	for _, id := range a.ToolUses {
		if id == "" || !e.seen["t:"+id] {
			e.seen["t:"+id] = true
			e.m.ToolCalls++
		}
	}
}
