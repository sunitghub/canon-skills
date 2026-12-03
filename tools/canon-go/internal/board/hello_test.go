package board

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// Protects GET /api/v1/hello (t-84b7): the handshake the desktop app runs before it loads the Cockpit, and the per-user key file
// that proves the board is this user's canon (t-913b).

const testChallenge = "00112233445566778899aabbccddeeff"

// withHello sets the handshake globals for one test and puts them back after.
func withHello(t *testing.T, key []byte, port int) {
	t.Helper()
	oldKey, oldPort := boardKey, listenPort
	boardKey, listenPort = key, port
	t.Cleanup(func() { boardKey, listenPort = oldKey, oldPort })
}

// wantProof is the proof computed here from the spec, independently of helloProof.
func wantProof(key []byte, challenge string, port int) string {
	m := hmac.New(sha256.New, key)
	io.WriteString(m, "canon-hello/1\n"+challenge+"\n"+strconv.Itoa(port))
	return hex.EncodeToString(m.Sum(nil))
}

func TestHelloRepliesWithTheEightKeysAndAProof(t *testing.T) {
	key := []byte(strings.Repeat("k", 32))
	withHello(t, key, 8899)
	w := v1Get(t, "GET", "/api/v1/hello?challenge="+testChallenge, "")
	if w.Code != 200 {
		t.Fatalf("status %d: %s", w.Code, w.Body.String())
	}
	m := v1Body(t, w)
	var keys []string
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	want := append([]string(nil), v1Responses["/api/v1/hello"]...)
	sort.Strings(want)
	if fmt.Sprint(keys) != fmt.Sprint(want) || len(want) != 8 {
		t.Fatalf("keys %v, want %v", keys, want)
	}
	if m["protocol"] != float64(coreProtocol) || coreProtocol != 1 || m["schema"] != float64(apiV1Schema) {
		t.Errorf("protocol %v schema %v", m["protocol"], m["schema"])
	}
	if m["pid"] != float64(os.Getpid()) || m["port"] != float64(8899) {
		t.Errorf("pid %v port %v", m["pid"], m["port"])
	}
	if m["proof"] != wantProof(key, testChallenge, 8899) {
		t.Errorf("proof %v, want the HMAC of the challenge and port", m["proof"])
	}
	if strings.Contains(w.Body.String(), hex.EncodeToString(key)) || strings.Contains(w.Body.String(), string(key)) {
		t.Error("the reply carries the key")
	}
}

func TestHelloProofIsBoundToThePort(t *testing.T) {
	key := []byte(strings.Repeat("k", 32))
	withHello(t, key, 8900)
	m := v1Body(t, v1Get(t, "GET", "/api/v1/hello?challenge="+testChallenge, ""))
	if m["proof"] == wantProof(key, testChallenge, 8899) || m["proof"] != wantProof(key, testChallenge, 8900) {
		t.Errorf("proof %v is not bound to the listening port", m["proof"])
	}
}

func TestHelloProofEmptyWithoutChallengeOrKey(t *testing.T) {
	withHello(t, []byte(strings.Repeat("k", 32)), 8899)
	if m := v1Body(t, v1Get(t, "GET", "/api/v1/hello", "")); m["proof"] != "" || m["version"] == nil {
		t.Errorf("no challenge: %v", m)
	}
	withHello(t, nil, 8899)
	if m := v1Body(t, v1Get(t, "GET", "/api/v1/hello?challenge="+testChallenge, "")); m["proof"] != "" {
		t.Errorf("no key: proof %v", m["proof"])
	}
}

func TestHelloRefusesABadChallenge(t *testing.T) {
	withHello(t, []byte(strings.Repeat("k", 32)), 8899)
	for _, q := range []string{
		"challenge=", "challenge=" + testChallenge[:31], "challenge=" + strings.ToUpper(testChallenge),
		"challenge=" + testChallenge + "0", // odd length is fine for the pattern; 33 chars must still be hex: it is, so this is valid
		"challenge=" + strings.Repeat("a", 129), "challenge=" + testChallenge + "%C2%A0", "challenge=" + testChallenge + "%E2%80%A8",
		"challenge=" + testChallenge + "%00", "challenge=" + strings.Repeat("a", 10000),
		"challenge=" + testChallenge + "&challenge=" + testChallenge, "challenge=" + testChallenge[:30] + "zz",
		"challenge=%", "challenge=" + testChallenge + "&x=%zz", // a query URL.Query would half-drop
		"challenge=" + testChallenge + "%0D%0A", "challenge=t-", "challenge=" + testChallenge + ",",
	} {
		w := v1Get(t, "GET", "/api/v1/hello?"+q, "")
		valid := q == "challenge="+testChallenge+"0"
		if valid {
			if w.Code != 200 {
				t.Errorf("%.60s: status %d, want 200", q, w.Code)
			}
			continue
		}
		if w.Code != 400 || strings.Contains(w.Body.String(), `"proof"`) {
			t.Errorf("%.60s: status %d body %.80s, want 400 and no proof", q, w.Code, w.Body.String())
		}
	}
}

func TestHelloGuardsAreThoseOfEveryV1Route(t *testing.T) {
	withHello(t, []byte(strings.Repeat("k", 32)), 8899)
	target := "/api/v1/hello?challenge=" + testChallenge
	if w := v1Get(t, "GET", target, "evil.example:8899"); w.Code != 403 {
		t.Errorf("foreign Host: %d", w.Code)
	}
	for _, m := range []string{"POST", "PUT", "DELETE", "PATCH"} {
		if w := v1Get(t, m, target, ""); w.Code != 405 {
			t.Errorf("%s: %d", m, w.Code)
		}
	}
	req := httptest.NewRequest("GET", target, nil)
	req.Host = "127.0.0.1:8423"
	req.Header.Set("Sec-Fetch-Site", "cross-site")
	w := httptest.NewRecorder()
	handle(w, req)
	if w.Code != 403 {
		t.Errorf("cross-site: %d", w.Code)
	}
	for _, m := range []string{"GET", "OPTIONS", "POST"} {
		for h := range v1Get(t, m, target, "").Header() {
			if strings.HasPrefix(strings.ToLower(h), "access-control-allow") {
				t.Errorf("%s carries %s", m, h)
			}
		}
	}
}

func TestHelloInSchemaAndVersionUnchanged(t *testing.T) {
	resp := apiSchema()["responses"].(map[string][]string)
	if fmt.Sprint(resp["/api/v1/hello"]) != "[schema version commit protocol daemon_key pid port proof]" {
		t.Errorf("schema entry %v", resp["/api/v1/hello"])
	}
	m := v1Body(t, v1Get(t, "GET", "/api/version", ""))
	var keys []string
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	if fmt.Sprint(keys) != "[commit daemon machine machine_line version]" {
		t.Errorf("/api/version keys %v", keys)
	}
}

func TestBoardKeyCreatedOnceAs0600(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "state")
	k1, err := loadBoardKey(dir)
	if err != nil || len(k1) != 32 {
		t.Fatalf("create: %v %d", err, len(k1))
	}
	path := filepath.Join(dir, boardKeyName)
	fi, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Errorf("mode %o", fi.Mode().Perm())
	}
	b, _ := os.ReadFile(path)
	if strings.TrimSuffix(string(b), "\n") != hex.EncodeToString(k1) {
		t.Errorf("file %q is not the key's hex", b)
	}
	k2, err := loadBoardKey(dir)
	if err != nil || !hmac.Equal(k1, k2) {
		t.Errorf("second start made a new key or failed: %v", err)
	}
}

func TestBoardKeyRefusals(t *testing.T) {
	good := strings.Repeat("ab", 32)
	cases := map[string]func(t *testing.T, dir, path string){
		"symlink": func(t *testing.T, dir, path string) {
			target := filepath.Join(t.TempDir(), "k")
			os.WriteFile(target, []byte(good), 0o600)
			if err := os.Symlink(target, path); err != nil {
				t.Skip(err)
			}
		},
		"directory": func(t *testing.T, dir, path string) { os.Mkdir(path, 0o700) },
		"mode 0644": func(t *testing.T, dir, path string) {
			if runtime.GOOS == "windows" {
				t.Skip("no unix modes")
			}
			os.WriteFile(path, []byte(good), 0o644)
			os.Chmod(path, 0o644)
		},
		"over cap": func(t *testing.T, dir, path string) {
			os.WriteFile(path, []byte(good+strings.Repeat("\n", boardKeyMax)), 0o600)
		},
		"uppercase":  func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(strings.ToUpper(good)), 0o600) },
		"short":      func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(good[:62]), 0o600) },
		"two lines":  func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(good+"\n\n"), 0o600) },
		"crlf":       func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(good+"\r\n"), 0o600) },
		"empty":      func(t *testing.T, dir, path string) { os.WriteFile(path, nil, 0o600) },
		"non-hex":    func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(strings.Repeat("zz", 32)), 0o600) },
		"prefixed":   func(t *testing.T, dir, path string) { os.WriteFile(path, []byte("x"+good), 0o600) },
		"nbsp after": func(t *testing.T, dir, path string) { os.WriteFile(path, []byte(good+" "), 0o600) },
	}
	for name, plant := range cases {
		t.Run(name, func(t *testing.T) {
			dir := filepath.Join(t.TempDir(), "state")
			os.MkdirAll(dir, 0o700)
			path := filepath.Join(dir, boardKeyName)
			plant(t, dir, path)
			if k, err := loadBoardKey(dir); err == nil || k != nil {
				t.Errorf("accepted: %x", k)
			}
		})
	}
	t.Run("good with newline", func(t *testing.T) {
		dir := filepath.Join(t.TempDir(), "state")
		os.MkdirAll(dir, 0o700)
		os.WriteFile(filepath.Join(dir, boardKeyName), []byte(good+"\n"), 0o600)
		if k, err := loadBoardKey(dir); err != nil || hex.EncodeToString(k) != good {
			t.Errorf("refused a good key: %v", err)
		}
	})
	t.Run("state folder fails", func(t *testing.T) {
		if runtime.GOOS == "windows" {
			t.Skip("no unix modes")
		}
		dir := filepath.Join(t.TempDir(), "state")
		os.MkdirAll(dir, 0o755) // open to others: SecureStateDir refuses it
		os.Chmod(dir, 0o755)
		if k, err := loadBoardKey(dir); err == nil || k != nil {
			t.Errorf("accepted a key in an open folder")
		}
	})
}

// FuzzHelloChallenge: any query gives 400 or a valid reply, never a panic, and a 200 carries a proof only for a valid challenge.
func FuzzHelloChallenge(f *testing.F) {
	for _, s := range []string{"", testChallenge, strings.ToUpper(testChallenge), "%00", " ", " ", "t-", strings.Repeat("a", 200), "challenge=a&challenge=b"} {
		f.Add(s)
	}
	oldKey, oldPort := boardKey, listenPort
	boardKey, listenPort = []byte(strings.Repeat("k", 32)), 8899
	f.Cleanup(func() { boardKey, listenPort = oldKey, oldPort })
	f.Fuzz(func(t *testing.T, s string) {
		req := httptest.NewRequest("GET", "/api/v1/hello", nil)
		req.URL.RawQuery = "challenge=" + s
		req.Host = "127.0.0.1:8423"
		w := httptest.NewRecorder()
		handle(w, req)
		if w.Code != http.StatusOK && w.Code != http.StatusBadRequest {
			t.Fatalf("status %d for %q", w.Code, s)
		}
		if w.Code == 200 {
			q, err := url.ParseQuery(req.URL.RawQuery)
			vals := q["challenge"]
			if err != nil || len(vals) != 1 || !helloChallengeRe.MatchString(vals[0]) {
				t.Fatalf("200 for an invalid challenge %q", s)
			}
		}
	})
}

// The key lives under CANON_HOME (default ~/.canon), so a run that pins CANON_HOME never writes into the user's own folder.
func TestBoardKeyDirIsUnderCanonHome(t *testing.T) {
	home := t.TempDir()
	t.Setenv("CANON_HOME", home)
	if got := boardKeyDir(); got != filepath.Join(home, "cockpit") {
		t.Errorf("boardKeyDir %s", got)
	}
	if k, err := loadBoardKey(""); err == nil || k != nil {
		t.Error("an empty key folder was accepted")
	}
}
