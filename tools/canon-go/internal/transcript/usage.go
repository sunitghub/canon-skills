// Package transcript reads token usage out of the harnesses' own session files (Claude Code's transcripts, Copilot's session record):
// one line reader and one line parser, shared by the board's token-spend (t-0829) and the daemon's session meter (t-d00c). It only
// parses lines; what a call belongs to (a phase, a gate, a sprint) is the caller's business. Nothing here keeps transcript text.
package transcript

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"time"
)

// MaxLine bounds one session-file line (a line holds whole tool results). A var: the tests lower it.
var MaxLine = 64 << 20

// NextLine returns the next line without its newline; nil for a line longer than MaxLine (read past and dropped);
// more is false at the end of the file or on a read error. A last line without a newline is returned.
func NextLine(br *bufio.Reader) (line []byte, more bool) {
	var buf []byte
	tooLong := false
	for {
		part, err := br.ReadSlice('\n')
		if !tooLong {
			if len(buf)+len(part) > MaxLine {
				tooLong, buf = true, nil
			} else {
				buf = append(buf, part...)
			}
		}
		if err == bufio.ErrBufferFull {
			continue
		}
		if err != nil && len(part) == 0 && len(buf) == 0 && !tooLong {
			return nil, false
		}
		if tooLong {
			return nil, true
		}
		return bytes.TrimRight(buf, "\r\n"), true
	}
}

// EachLine calls fn with every line of path that fits MaxLine, in order; a file that cannot be opened has none. An over-long line
// is skipped and the file read on past it.
func EachLine(path string, fn func(line []byte)) {
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	br := bufio.NewReaderSize(f, 1<<20)
	for {
		line, more := NextLine(br)
		if !more {
			return
		}
		if line != nil {
			fn(line)
		}
	}
}

// Assistant is the part of one Claude Code transcript line that token accounting needs.
type Assistant struct {
	ID       string // message.id: Claude Code writes each content block of one API message as its own line, all with this id
	Model    string
	TS       string // the line's timestamp, as written
	CWD      string // the line's cwd as written between its quotes (JSON escapes kept), "" when absent
	HasUsage bool
	// the message's usage: In is input_tokens (fresh, not cached)
	In, CacheWrite, CacheRead, Out int64
	CacheWrite5m, CacheWrite1h     int64    // t-0abe: the cache write's TTL split, when the usage has one (0, 0 otherwise)
	ToolUses                       []string // the id of each tool_use block
	ToolNames                      []string // t-0abe: each tool_use block's name, in ToolUses' order
	Effort                         string   // t-7b20: the effort the call ran at, "" when the line names none
	Thinking                       *int64   // t-7b20: the output's thinking tokens; nil when the usage has none (0 is a real value)
}

// Context is the call's whole context: fresh input plus the cache tokens it wrote and read.
func (a Assistant) Context() int64 { return a.In + a.CacheWrite + a.CacheRead }

type assistantLine struct {
	Type      string          `json:"type"`
	Timestamp string          `json:"timestamp"`
	CWD       json.RawMessage `json:"cwd"`
	Effort    json.RawMessage `json:"effort"` // raw: another shape must not drop the whole line (as output_tokens_details below)
	Message   struct {
		ID      string          `json:"id"`
		Model   string          `json:"model"`
		Content json.RawMessage `json:"content"`
		Usage   *struct {
			In     int64 `json:"input_tokens"`
			Create int64 `json:"cache_creation_input_tokens"`
			Read   int64 `json:"cache_read_input_tokens"`
			Out    int64 `json:"output_tokens"`
			Split  struct {
				M5 int64 `json:"ephemeral_5m_input_tokens"`
				H1 int64 `json:"ephemeral_1h_input_tokens"`
			} `json:"cache_creation"`
			Details json.RawMessage `json:"output_tokens_details"`
		} `json:"usage"`
	} `json:"message"`
}

// Count is a token count a session file may carry: nil when the value is absent, not a whole number or negative (t-7b20).
func Count(raw json.RawMessage) *int64 {
	var n *int64
	if json.Unmarshal(raw, &n) != nil || n == nil || *n < 0 {
		return nil
	}
	return n
}

// Text is a string value a session file may carry, "" when the value is absent or not a string (t-7b20).
func Text(raw json.RawMessage) string {
	var s string
	_ = json.Unmarshal(raw, &s)
	return s
}

// ParseAssistant decodes one transcript line; ok is false for a line that is not JSON or not an assistant line (skipped, never fatal).
// A raw control byte inside a string (invalid JSON, but seen in a hostile cwd) is read as '?'.
func ParseAssistant(raw []byte) (Assistant, bool) {
	var l assistantLine
	if err := json.Unmarshal(raw, &l); err != nil {
		var typeErr *json.UnmarshalTypeError
		if errors.As(err, &typeErr) { // a field of another shape: the line is not a usable assistant line
			return Assistant{}, false
		}
		clean := bytes.Map(func(r rune) rune {
			if r < 0x20 {
				return '?'
			}
			return r
		}, raw)
		l = assistantLine{}
		if json.Unmarshal(clean, &l) != nil {
			return Assistant{}, false
		}
	}
	if l.Type != "assistant" {
		return Assistant{}, false
	}
	a := Assistant{ID: l.Message.ID, Model: l.Message.Model, TS: l.Timestamp}
	if c := l.CWD; len(c) >= 2 && c[0] == '"' && c[len(c)-1] == '"' {
		a.CWD = string(c[1 : len(c)-1])
	}
	if u := l.Message.Usage; u != nil {
		a.HasUsage, a.In, a.CacheWrite, a.CacheRead, a.Out = true, u.In, u.Create, u.Read, u.Out
		a.CacheWrite5m, a.CacheWrite1h = u.Split.M5, u.Split.H1
		var d struct {
			Thinking json.RawMessage `json:"thinking_tokens"`
		}
		_ = json.Unmarshal(u.Details, &d) // absent or another shape: no thinking count
		a.Thinking = Count(d.Thinking)
	}
	a.Effort = Text(l.Effort)
	var blocks []struct {
		Type string `json:"type"`
		ID   string `json:"id"`
		Name string `json:"name"`
	}
	_ = json.Unmarshal(l.Message.Content, &blocks) // a string or absent content has no blocks
	for _, b := range blocks {
		if b.Type == "tool_use" {
			a.ToolUses = append(a.ToolUses, b.ID)
			a.ToolNames = append(a.ToolNames, b.Name)
		}
	}
	return a, true
}

// User is the part of one Claude Code user line that token accounting needs (t-0abe): Prompt is true for something the person
// sent (string content, or a text block and no tool_result); a tool result, a meta line, a sidechain line or a compaction
// summary is not a prompt.
type User struct {
	TS, CWD, UUID string // UUID: the line's own id, the same in a resumed session's copy of the line
	Prompt        bool
	Notice        bool // a background task's <task-notification>: Claude Code sends it as a prompt, but nobody typed it (t-b098)
}

// ParseUser decodes one transcript line; ok is false for a line that is not JSON or not a user line.
func ParseUser(raw []byte) (User, bool) {
	var l struct {
		Type      string          `json:"type"`
		Timestamp string          `json:"timestamp"`
		UUID      string          `json:"uuid"`
		CWD       json.RawMessage `json:"cwd"`
		IsMeta    bool            `json:"isMeta"`
		Sidechain bool            `json:"isSidechain"`
		Summary   bool            `json:"isCompactSummary"`
		Origin    struct {
			Kind string `json:"kind"`
		} `json:"origin"`
		Message struct {
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if json.Unmarshal(raw, &l) != nil || l.Type != "user" {
		return User{}, false
	}
	u := User{TS: l.Timestamp, UUID: l.UUID}
	if c := l.CWD; len(c) >= 2 && c[0] == '"' && c[len(c)-1] == '"' {
		u.CWD = string(c[1 : len(c)-1])
	}
	if l.IsMeta || l.Sidechain || l.Summary {
		return u, true
	}
	u.Notice = l.Origin.Kind == "task-notification"
	if c := bytes.TrimSpace(l.Message.Content); len(c) > 0 && c[0] == '"' {
		var text string
		_ = json.Unmarshal(c, &text)
		u.Prompt, u.Notice = true, u.Notice || IsTaskNotice(text)
		return u, true
	}
	var blocks []struct {
		Type string `json:"type"`
	}
	_ = json.Unmarshal(l.Message.Content, &blocks)
	text := false
	for _, b := range blocks {
		if b.Type == "tool_result" {
			return u, true
		}
		text = text || b.Type == "text"
	}
	u.Prompt = text
	return u, true
}

// IsTaskNotice is true for the prompt text Claude Code submits when a background task ends (t-b098).
func IsTaskNotice(prompt string) bool { return strings.HasPrefix(prompt, "<task-notification>") }

// QueuedPrompt is when a person's message typed while the agent worked was sent (t-b098): Claude Code records it as a queued_command
// attachment, never as a user line. A queued task notice or another agent's message is none.
func QueuedPrompt(raw []byte) (ts string, ok bool) {
	if !bytes.Contains(raw, []byte(`"queued_command"`)) {
		return "", false
	}
	var l struct {
		Type       string `json:"type"`
		Timestamp  string `json:"timestamp"`
		Sidechain  bool   `json:"isSidechain"`
		Attachment struct {
			Type   string `json:"type"`
			Mode   string `json:"commandMode"`
			Origin struct {
				Kind string `json:"kind"`
			} `json:"origin"`
		} `json:"attachment"`
	}
	if json.Unmarshal(raw, &l) != nil || l.Type != "attachment" || l.Sidechain {
		return "", false
	}
	a := l.Attachment
	return l.Timestamp, a.Type == "queued_command" && a.Mode == "prompt" && a.Origin.Kind == "human"
}

// SubagentUsage is what a Claude Code usage notice reports for one subagent run, read from the run's own transcript (t-2f0b): the last
// usage-bearing assistant line's context plus output (the notice is the final call's figure, not a sum), the distinct tool_use ids
// excluding the hand-back call, and the time from the first user line (line 1 can be an attachment stamped hours earlier) to the last
// timestamp. An error when no assistant line carries usage: no figure is better than a guessed one.
func SubagentUsage(path string) (tokens int64, toolUses int, durationMS int64, err error) {
	var first, last string
	seen := map[string]bool{}
	found := false
	EachLine(path, func(line []byte) {
		var t struct {
			Type      string `json:"type"`
			Timestamp string `json:"timestamp"`
		}
		if json.Unmarshal(line, &t) != nil {
			return
		}
		if t.Timestamp != "" {
			last = t.Timestamp
		}
		if t.Type == "user" && first == "" {
			first = t.Timestamp
		}
		a, ok := ParseAssistant(line)
		if !ok {
			return
		}
		if a.HasUsage {
			tokens, found = a.Context()+a.Out, true
		}
		for i, id := range a.ToolUses {
			if i < len(a.ToolNames) && a.ToolNames[i] == "SubagentHandback" {
				continue
			}
			seen[id] = true
		}
	})
	if !found {
		return 0, 0, 0, errors.New("no assistant line with usage in " + path)
	}
	toolUses = len(seen)
	if f, e1 := time.Parse(time.RFC3339Nano, first); e1 == nil {
		if l, e2 := time.Parse(time.RFC3339Nano, last); e2 == nil && l.After(f) {
			durationMS = l.Sub(f).Milliseconds()
		}
	}
	return tokens, toolUses, durationMS, nil
}

// ClaudeID is m when it is a full Claude model id (t-9cc4), else "": Claude Code writes `<synthetic>` on lines no model wrote, and an alias
// names no version.
func ClaudeID(m string) string {
	if strings.HasPrefix(m, "claude-") && len(m) > len("claude-") {
		return m
	}
	return ""
}

// LastModel is the full Claude id of the last assistant message in path that names one (t-9cc4), "" when none does.
func LastModel(path string) (model string) {
	EachLine(path, func(line []byte) {
		if a, ok := ParseAssistant(line); ok && ClaudeID(a.Model) != "" {
			model = a.Model
		}
	})
	return model
}
