package corelink

// The handshake (t-84b7): before the window loads the Cockpit, the app asks the board on its port who it is (GET /api/v1/hello)
// and checks the answer. The board proves it is this user's canon (t-913b) with an HMAC of the app's random challenge and the
// port, under a key it keeps in $CANON_HOME/cockpit; the app reads the same key file and compares. Then the protocol
// numbers decide whether the two can work together. Anything else is refused with a page; the app never stops core.

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// WantProtocol is the core protocol this app speaks (core's coreProtocol, tools/canon-go/internal/board/hello.go).
const WantProtocol = 1

const (
	helloMax     = 64 << 10 // a hello reply is a few hundred bytes
	boardKeyName = "board-key"
	boardKeyMax  = 4096
	helloContext = "canon-hello/1\n"
)

var (
	boardKeyRe = regexp.MustCompile(`^[0-9a-f]{64}$`)
	errTooBig  = fmt.Errorf("reply over %d bytes", helloMax)
)

// Verdict is what the app does with the board on its port.
type Verdict int

const (
	Unverified Verdict = iota // not shown to be this user's canon: refuse
	OK                        // this user's canon, same protocol: load the Cockpit
	CoreOlder                 // no hello route, or a lower protocol: canon needs updating
	AppOlder                  // a higher protocol: the app needs updating
)

// Hello is core's reply: every key required, with these types.
type Hello struct {
	Schema    int    `json:"schema"`
	Version   string `json:"version"`
	Commit    string `json:"commit"`
	Protocol  int    `json:"protocol"`
	DaemonKey string `json:"daemon_key"`
	PID       int    `json:"pid"`
	Port      int    `json:"port"`
	Proof     string `json:"proof"`
}

// Result is a check's outcome. Reason says why a board was not confirmed; KeyDir is where the key was looked for.
type Result struct {
	Verdict     Verdict
	Hello       *Hello
	CoreVersion string // the running core's version, from hello or (an older core) /api/version; "" when unknown
	KeyDir      string
	Reason      string
}

// helloClient never follows a redirect: a program on the port must not send the app's requests elsewhere.
var helloClient = &http.Client{Timeout: 2 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

// Check asks the board on port who it is and decides. env is the launcher environment: the board started from it, so the
// key folder is found from it, never from this process's own environment.
func Check(ctx context.Context, port int, env []string) Result {
	res := Result{KeyDir: KeyDir(env, runtime.GOOS)}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		res.Reason = "no random challenge: " + err.Error()
		return res
	}
	challenge := hex.EncodeToString(raw)
	base := fmt.Sprintf("http://127.0.0.1:%d", port)
	code, body, err := get(ctx, base+"/api/v1/hello?challenge="+challenge)
	if errors.Is(err, errTooBig) {
		res.Reason = "bad reply: " + err.Error()
		return res
	}
	if err != nil {
		res.Reason = "no reply: " + err.Error()
		return res
	}
	if code == http.StatusNotFound { // a core from before the handshake: say which, from the route every core has
		res.Verdict = CoreOlder
		res.CoreVersion = olderVersion(ctx, base)
		return res
	}
	if code != http.StatusOK {
		res.Reason = fmt.Sprintf("bad reply: status %d", code)
		return res
	}
	h, err := decodeHello(body)
	if err != nil {
		res.Reason = "bad reply: " + err.Error()
		return res
	}
	key, err := readKey(res.KeyDir)
	if err != nil {
		res.Reason = "no key file: " + err.Error()
		return res
	}
	if h.Proof == "" || !hmac.Equal([]byte(h.Proof), []byte(proof(key, challenge, port))) {
		res.Reason = "wrong proof"
		return res
	}
	res.Hello, res.CoreVersion = h, h.Version
	switch {
	case h.Protocol < WantProtocol:
		res.Verdict = CoreOlder
	case h.Protocol > WantProtocol:
		res.Verdict = AppOlder
	default:
		res.Verdict = OK
	}
	return res
}

func get(ctx context.Context, url string) (int, []byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return 0, nil, err
	}
	resp, err := helloClient.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, helloMax+1))
	if err != nil {
		return 0, nil, err
	}
	if len(b) > helloMax {
		return 0, nil, errTooBig
	}
	return resp.StatusCode, b, nil
}

// decodeHello takes exactly one JSON object with all eight keys and nothing after it.
func decodeHello(b []byte) (*Hello, error) {
	var keys map[string]json.RawMessage
	if err := json.Unmarshal(b, &keys); err != nil {
		return nil, err
	}
	for _, k := range []string{"schema", "version", "commit", "protocol", "daemon_key", "pid", "port", "proof"} {
		if v, ok := keys[k]; !ok || string(v) == "null" {
			return nil, fmt.Errorf("missing %s", k)
		}
	}
	var h Hello
	if err := json.Unmarshal(b, &h); err != nil {
		return nil, err
	}
	return &h, nil
}

// olderVersion is an older core's version from /api/version, or "" when it cannot be read.
func olderVersion(ctx context.Context, base string) string {
	code, body, err := get(ctx, base+"/api/version")
	if err != nil || code != http.StatusOK {
		return ""
	}
	var v struct {
		Version string `json:"version"`
	}
	if json.Unmarshal(body, &v) != nil || len(v.Version) > 64 {
		return ""
	}
	return v.Version
}

func proof(key []byte, challenge string, port int) string {
	m := hmac.New(sha256.New, key)
	_, _ = io.WriteString(m, helloContext+challenge+"\n"+strconv.Itoa(port))
	return hex.EncodeToString(m.Sum(nil))
}

// readKey reads dir's board-key: a regular file (not a link), at most boardKeyMax bytes, 64 lowercase hex characters. dir must
// be absolute: "" (no home) or a relative CANON_HOME would read from the app's own working folder.
func readKey(dir string) ([]byte, error) {
	if !filepath.IsAbs(dir) {
		return nil, fmt.Errorf("no absolute canon home in the launcher environment (key folder %q)", dir)
	}
	path := filepath.Join(dir, boardKeyName)
	fi, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !fi.Mode().IsRegular() {
		return nil, errors.New(path + " is not a regular file")
	}
	if fi.Size() > boardKeyMax {
		return nil, errors.New(path + " is too large")
	}
	b, err := os.ReadFile(path) // #nosec G304 -- core's key file in its per-user key folder
	if err != nil {
		return nil, err
	}
	text := strings.TrimSuffix(string(b), "\n")
	if !boardKeyRe.MatchString(text) {
		return nil, errors.New(path + " is not a key")
	}
	return hex.DecodeString(text)
}

// KeyDir is the folder holding core's board-key as tools/canon-go's boardKeyDir finds it: $CANON_HOME/cockpit, else the home
// folder's .canon/cockpit (os.UserHomeDir: USERPROFILE on Windows, HOME elsewhere), read from env for goos. A copy, since desktop/
// cannot import core: the real-core test pins it to the board's own. "" when env names no home.
func KeyDir(env []string, goos string) string {
	if h := envValue(env, "CANON_HOME"); h != "" {
		return filepath.Join(h, "cockpit")
	}
	home := envValue(env, "HOME")
	if goos == "windows" {
		home = envValue(env, "USERPROFILE")
	}
	if home == "" {
		return ""
	}
	return filepath.Join(home, ".canon", "cockpit")
}

// InstalledVersion is the canon version core reports on port (the install's VERSION, what the window's title bar shows), or ""
// when core does not answer or says nothing usable. The tray line and Settings name it, never this app's own build stamp (t-29e6).
func InstalledVersion(ctx context.Context, port int) string {
	return olderVersion(ctx, fmt.Sprintf("http://127.0.0.1:%d", port))
}
