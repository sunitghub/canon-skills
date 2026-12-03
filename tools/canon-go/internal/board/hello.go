// hello.go — t-84b7: GET /api/v1/hello, the handshake a client (the desktop app first) runs before it trusts the board on a port.
// It says who the board is (version, protocol, daemon key, pid, port) and proves it is this user's canon (t-913b): the client sends a
// random challenge, the board answers HMAC(key, challenge+port) with a per-user key kept in $CANON_HOME/cockpit (0700), and the
// client checks it with its own read of the same key. The key never leaves the file, so another local program cannot replay a reply.
package board

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"

	"canon/internal/common"
	"canon/internal/events"
)

// coreProtocol is the handshake's compatibility number, separate from VERSION and from apiV1Schema: a client blocks only when it
// differs. Raise it when a change breaks what an attached client relies on.
const coreProtocol = 1

const (
	boardKeyName = "board-key"
	boardKeyMax  = 4096 // the file holds 64 hex characters; anything near this is not a key canon wrote
	helloContext = "canon-hello/1\n"
)

var (
	helloChallengeRe = regexp.MustCompile(`^[0-9a-f]{32,128}$`)
	boardKeyRe       = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

// Set once in Run, before the server starts.
var (
	listenPort int
	boardKey   []byte // nil: no usable key, so every proof is ""
)

// boardKeyDir is where the key lives: $CANON_HOME/cockpit (default ~/.canon/cockpit). Under CANON_HOME, not the cockpit state
// folder, so a test run that pins CANON_HOME (scripts/test.sh does) never writes a key into the user's own folder. "" with no home.
func boardKeyDir() string {
	if h := events.Home(); h != "" {
		return filepath.Join(h, "cockpit")
	}
	return ""
}

// loadBoardKey returns the key in dir's board-key, creating it (32 random bytes as hex, 0600, never over an existing file) when it is
// missing. dir must pass SecureStateDir (0700, not a link, this user's). An existing file is used only when it is a regular
// file (not a link), 0600 on unix, at most boardKeyMax bytes and exactly 64 lowercase hex characters (one trailing newline
// allowed).
func loadBoardKey(dir string) ([]byte, error) {
	if dir == "" {
		return nil, errors.New("no canon home folder")
	}
	if err := common.SecureStateDir(dir); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, boardKeyName)
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return nil, fmt.Errorf("board key: %w", err)
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600) // #nosec G304 -- fixed name in the checked key folder
	switch {
	case err == nil:
		_, werr := f.WriteString(hex.EncodeToString(raw) + "\n")
		if cerr := f.Close(); werr == nil {
			werr = cerr
		}
		if werr != nil {
			_ = os.Remove(path)
			return nil, fmt.Errorf("board key %s: %w", path, werr)
		}
		return raw, nil
	case !errors.Is(err, os.ErrExist):
		return nil, fmt.Errorf("board key %s: %w", path, err)
	}
	return readBoardKey(path)
}

func readBoardKey(path string) ([]byte, error) {
	f, fi, err := common.OpenRegular(path)
	if err != nil {
		return nil, fmt.Errorf("board key %s: %w", path, err)
	}
	defer f.Close()
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		return nil, fmt.Errorf("board key %s: mode %o, want 600", path, fi.Mode().Perm())
	}
	if fi.Size() > boardKeyMax {
		return nil, fmt.Errorf("board key %s: %d bytes, over %d", path, fi.Size(), boardKeyMax)
	}
	b, err := io.ReadAll(io.LimitReader(f, boardKeyMax+1))
	if err != nil {
		return nil, fmt.Errorf("board key %s: %w", path, err)
	}
	if len(b) > boardKeyMax {
		return nil, fmt.Errorf("board key %s: over %d bytes", path, boardKeyMax)
	}
	text := strings.TrimSuffix(string(b), "\n")
	if !boardKeyRe.MatchString(text) {
		return nil, fmt.Errorf("board key %s: not 64 lowercase hex characters", path)
	}
	key, _ := hex.DecodeString(text)
	return key, nil
}

// helloProof is the reply's proof for challenge: hex HMAC-SHA256 under key, bound to the port so a reply cannot stand in for
// another board's. "" without a key or a challenge.
func helloProof(key []byte, challenge string, port int) string {
	if key == nil || challenge == "" {
		return ""
	}
	m := hmac.New(sha256.New, key)
	_, _ = io.WriteString(m, helloContext+challenge+"\n"+strconv.Itoa(port))
	return hex.EncodeToString(m.Sum(nil))
}

// v1Hello is GET /api/v1/hello[?challenge=<32-128 lowercase hex>]. A challenge that does not match is a 400: a client asking for a
// proof must not get a reply that looks like one without it.
func v1Hello(w http.ResponseWriter, r *http.Request) {
	challenge := ""
	// URL.Query drops a pair it cannot decode, which would turn a broken challenge into "no challenge": refuse the query instead.
	q, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil {
		v1Error(w, http.StatusBadRequest, "bad query")
		return
	}
	if vals, ok := q["challenge"]; ok {
		if len(vals) != 1 || !helloChallengeRe.MatchString(vals[0]) {
			v1Error(w, http.StatusBadRequest, "challenge: 32 to 128 lowercase hex characters")
			return
		}
		challenge = vals[0]
	}
	v1Send(w, map[string]any{ // v1Send adds "schema"
		"version":    canonVersion(),
		"commit":     commit,
		"protocol":   coreProtocol,
		"daemon_key": daemonKey,
		"pid":        os.Getpid(),
		"port":       listenPort,
		"proof":      helloProof(boardKey, challenge, listenPort),
	})
}
