package corelink

// These tests protect the attach decision every app launch takes (t-84b7): which board the window may load, and which page it
// shows instead. Stub boards on httptest ports and temp key folders: no real canon, no port 8899, no user ~/.canon.

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

var testKey = []byte("0123456789abcdef0123456789abcdef")

// specProof is the proof computed from the spec here, independently of proof().
func specProof(key []byte, challenge string, port int) string {
	m := hmac.New(sha256.New, key)
	io.WriteString(m, "canon-hello/1\n"+challenge+"\n"+strconv.Itoa(port))
	return hex.EncodeToString(m.Sum(nil))
}

func helloBody(protocol int, version, proof string) string {
	return fmt.Sprintf(`{"schema":1,"version":%q,"commit":"abc","protocol":%d,"daemon_key":"k","pid":42,"port":1,"proof":%q}`, version, protocol, proof)
}

// stateWithKey is a key folder ($CANON_HOME/cockpit) holding key, and the launcher env that points at it.
func stateWithKey(t *testing.T, key []byte) (string, []string) {
	t.Helper()
	home := t.TempDir()
	dir := filepath.Join(home, "cockpit")
	os.MkdirAll(dir, 0o700)
	if key != nil {
		if err := os.WriteFile(filepath.Join(dir, "board-key"), []byte(hex.EncodeToString(key)+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return dir, []string{"CANON_HOME=" + home}
}

// stubBoard serves hello with reply(challenge, port) and /api/version with version; it returns the port.
func stubBoard(t *testing.T, reply func(challenge string, port int) (int, string)) int {
	t.Helper()
	var port int
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v1/hello", func(w http.ResponseWriter, r *http.Request) {
		code, body := reply(r.URL.Query().Get("challenge"), port)
		w.WriteHeader(code)
		io.WriteString(w, body)
	})
	mux.HandleFunc("/api/version", func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, `{"version":"0.91.15"}`) })
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	port = srv.Listener.Addr().(*net.TCPAddr).Port
	return port
}

func proven(protocol int, version string) func(string, int) (int, string) {
	return func(c string, port int) (int, string) {
		return 200, helloBody(protocol, version, specProof(testKey, c, port))
	}
}

func TestCheckVerdicts(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	otherKey := []byte("ffffffffffffffffffffffffffffffff")
	cases := []struct {
		name   string
		reply  func(string, int) (int, string)
		want   Verdict
		reason string
	}{
		{"same protocol", proven(WantProtocol, "0.92.0"), OK, ""},
		{"same protocol, other version", proven(WantProtocol, "0.80.0"), OK, ""},
		{"lower protocol", proven(WantProtocol-1, "0.92.0"), CoreOlder, ""},
		{"higher protocol", proven(WantProtocol+1, "0.99.0"), AppOlder, ""},
		{"no hello route", func(string, int) (int, string) { return 404, `{"error":"no such route"}` }, CoreOlder, ""},
		{"wrong proof", func(c string, port int) (int, string) {
			return 200, helloBody(WantProtocol, "0.92.0", specProof(otherKey, c, port))
		}, Unverified, "wrong proof"},
		{"proof for another port", func(c string, port int) (int, string) {
			return 200, helloBody(WantProtocol, "0.92.0", specProof(testKey, c, port+1))
		}, Unverified, "wrong proof"},
		{"empty proof", func(string, int) (int, string) { return 200, helloBody(WantProtocol, "0.92.0", "") }, Unverified, "wrong proof"},
		{"echoed key", func(string, int) (int, string) {
			return 200, helloBody(WantProtocol, "0.92.0", hex.EncodeToString(testKey))
		}, Unverified, "wrong proof"},
		{"higher protocol, wrong proof", func(c string, port int) (int, string) {
			return 200, helloBody(WantProtocol+1, "0.99.0", specProof(otherKey, c, port))
		}, Unverified, "wrong proof"},
		{"server error", func(string, int) (int, string) { return 500, "" }, Unverified, "bad reply"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := Check(context.Background(), stubBoard(t, c.reply), env)
			if r.Verdict != c.want || !strings.Contains(r.Reason, c.reason) {
				t.Errorf("verdict %v reason %q, want %v %q", r.Verdict, r.Reason, c.want, c.reason)
			}
		})
	}
}

func TestCheckOlderCoreNamesItsVersion(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	r := Check(context.Background(), stubBoard(t, func(string, int) (int, string) { return 404, "" }), env)
	if r.Verdict != CoreOlder || r.CoreVersion != "0.91.15" {
		t.Errorf("got %v %q", r.Verdict, r.CoreVersion)
	}
}

func TestCheckRefusesWithoutAUsableKey(t *testing.T) {
	port := stubBoard(t, proven(WantProtocol, "0.92.0"))
	dir, env := stateWithKey(t, nil)
	if r := Check(context.Background(), port, env); r.Verdict != Unverified || !strings.Contains(r.Reason, "no key file") || r.KeyDir != dir {
		t.Errorf("missing key: %v %q %q", r.Verdict, r.Reason, r.KeyDir)
	}
	for name, body := range map[string]string{
		"uppercase": strings.Repeat("AB", 32), "short": hex.EncodeToString(testKey)[:60], "non-hex": strings.Repeat("zz", 32),
		"over cap": hex.EncodeToString(testKey) + strings.Repeat("\n", 5000), "crlf": hex.EncodeToString(testKey) + "\r\n",	} {
		dir, env := stateWithKey(t, nil)
		os.WriteFile(filepath.Join(dir, "board-key"), []byte(body), 0o600)
		if r := Check(context.Background(), port, env); r.Verdict != Unverified {
			t.Errorf("%s key: %v", name, r.Verdict)
		}
	}
	dir, env = stateWithKey(t, nil)
	os.Mkdir(filepath.Join(dir, "board-key"), 0o700)
	if r := Check(context.Background(), port, env); r.Verdict != Unverified {
		t.Errorf("directory key: %v", r.Verdict)
	}
	target := filepath.Join(t.TempDir(), "k")
	os.WriteFile(target, []byte(hex.EncodeToString(testKey)), 0o600)
	dir, env = stateWithKey(t, nil)
	if os.Symlink(target, filepath.Join(dir, "board-key")) == nil {
		if r := Check(context.Background(), port, env); r.Verdict != Unverified {
			t.Errorf("symlinked key: %v", r.Verdict)
		}
	}
}

func TestCheckNothingListening(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	l, _ := net.Listen("tcp", "127.0.0.1:0")
	port := l.Addr().(*net.TCPAddr).Port
	l.Close()
	if r := Check(context.Background(), port, env); r.Verdict != Unverified || !strings.Contains(r.Reason, "no reply") {
		t.Errorf("got %v %q", r.Verdict, r.Reason)
	}
}

// badReplies are hello bodies the app must refuse: wrong types, missing keys, not JSON, trailing data, huge.
func badReplies() map[string]string {
	ok := helloBody(WantProtocol, "0.92.0", "PROOF")
	return map[string]string{
		"null": "null", "list": `[1,2]`, "string": `"x"`, "empty": "", "not json": "<html>", "binary": "\x00\xff\xfe",
		"crlf only": "\r\n", "trailing": ok + "{}", "protocol string": strings.Replace(ok, `"protocol":1`, `"protocol":"1"`, 1),
		"protocol float": strings.Replace(ok, `"protocol":1`, `"protocol":1.5`, 1), "protocol null": strings.Replace(ok, `"protocol":1`, `"protocol":null`, 1),
		"protocol huge": strings.Replace(ok, `"protocol":1`, `"protocol":1e400`, 1),
		"no proof":      strings.Replace(ok, `,"proof":"PROOF"`, ``, 1), "proof number": strings.Replace(ok, `"proof":"PROOF"`, `"proof":7`, 1),
		"pid object": strings.Replace(ok, `"pid":42`, `"pid":{}`, 1), "nested": strings.Repeat("[", 100000) + strings.Repeat("]", 100000),
		"over 64 KiB": `{"schema":1,"pad":"` + strings.Repeat("a", 70000) + `"}`,
	}
}

func TestCheckRefusesBadReplies(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	for name, body := range badReplies() {
		t.Run(name, func(t *testing.T) {
			port := stubBoard(t, func(c string, port int) (int, string) {
				return 200, strings.Replace(body, "PROOF", specProof(testKey, c, port), 1)
			})
			if r := Check(context.Background(), port, env); r.Verdict != Unverified || !strings.Contains(r.Reason, "bad reply") {
				t.Errorf("verdict %v reason %q", r.Verdict, r.Reason)
			}
		})
	}
}

// FuzzDecodeHello: any body decodes to an error or a Hello, never a panic; a Hello always has its eight keys.
func FuzzDecodeHello(f *testing.F) {
	for _, b := range badReplies() {
		f.Add(b)
	}
	f.Add(helloBody(1, "0.92.0", "ab"))
	f.Fuzz(func(t *testing.T, s string) {
		h, err := decodeHello([]byte(s))
		if err == nil && h == nil {
			t.Fatal("no error and no hello")
		}
	})
}

// Ensure never returns the Cockpit URL for a board that answers /api/version but fails the check: it returns the page instead.
func TestEnsureShowsAPageInsteadOfAttaching(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	cases := []struct {
		name  string
		reply func(string, int) (int, string)
		title string
		in    []string
	}{
		{"older core", func(string, int) (int, string) { return 404, "" }, "canon is older than this app", []string{"0.91.15", "0.92.0", "canon update"}},
		{"older app", proven(WantProtocol+1, "0.99.0"), "This app is older than canon", []string{"0.99.0", "0.92.0", "Update the app"}},
		{"squatter", func(string, int) (int, string) {
			return 200, helloBody(WantProtocol, "0.92.0", strings.Repeat("0", 64))
		},
			"canon could not be confirmed on port", []string{"wrong proof", "cockpit"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			port := stubBoard(t, c.reply)
			url, started, err := Ensure(context.Background(), Config{Port: port, Launcher: "canon", Env: env, AppVersion: "0.92.0"})
			se, ok := err.(*StartError)
			if url != "" || started || !ok || !strings.HasPrefix(se.Title, c.title) {
				t.Fatalf("url %q started %v err %v", url, started, err)
			}
			for _, s := range c.in {
				if !strings.Contains(se.Reason+" "+se.Command, s) {
					t.Errorf("page lacks %q: %s / %s", s, se.Reason, se.Command)
				}
			}
		})
	}
	port := stubBoard(t, proven(WantProtocol, "0.80.0"))
	if url, _, err := Ensure(context.Background(), Config{Port: port, Launcher: "canon", Env: env, AppVersion: "0.92.0"}); err != nil || url != WindowURL(port, "0.92.0") {
		t.Errorf("a proven board on the same protocol: %q %v", url, err)
	}
}

func TestKeyDirFollowsTheLauncherEnv(t *testing.T) {
	cases := []struct {
		goos string
		env  []string
		want string
	}{
		{"darwin", []string{"CANON_HOME=/c", "HOME=/h"}, "/c/cockpit"},
		{"linux", []string{"HOME=/h"}, "/h/.canon/cockpit"},
		{"darwin", []string{"HOME=/h", "COCKPIT_STATE_DIR=/s", "XDG_RUNTIME_DIR=/r"}, "/h/.canon/cockpit"},
		{"windows", []string{"USERPROFILE=/u", "HOME=/h"}, "/u/.canon/cockpit"},
		{"windows", []string{"CANON_HOME=/c", "USERPROFILE=/u"}, "/c/cockpit"},
		{"linux", nil, ""},
		{"windows", []string{"HOME=/h"}, ""},
	}
	for _, c := range cases {
		if got := filepath.ToSlash(KeyDir(c.env, c.goos)); got != c.want {
			t.Errorf("%s %v: %s, want %s", c.goos, c.env, got, c.want)
		}
	}
	// The launcher env decides, not this process's: a HOME or CANON_HOME set here must not leak in.
	t.Setenv("HOME", "/process-home")
	t.Setenv("CANON_HOME", "/process-canon")
	if got := filepath.ToSlash(KeyDir([]string{"HOME=/launcher-home"}, "darwin")); got != "/launcher-home/.canon/cockpit" {
		t.Errorf("process env leaked in: %s", got)
	}
}

// A launcher env with no home, or a relative CANON_HOME, must not make the app read a board-key from its own working folder
// (break-it, t-84b7): a key planted there would let any program on the port pass.
func TestCheckRefusesAKeyFolderThatIsNotAbsolute(t *testing.T) {
	port := stubBoard(t, proven(WantProtocol, "0.92.0"))
	wd := t.TempDir()
	os.MkdirAll(filepath.Join(wd, "rel", "cockpit"), 0o700)
	for _, p := range []string{filepath.Join(wd, "board-key"), filepath.Join(wd, "rel", "cockpit", "board-key")} {
		os.WriteFile(p, []byte(hex.EncodeToString(testKey)+"\n"), 0o600)
	}
	t.Chdir(wd)
	for name, env := range map[string][]string{"no home": {"PATH=/usr/bin"}, "relative CANON_HOME": {"CANON_HOME=rel"}} {
		if r := Check(context.Background(), port, env); r.Verdict != Unverified || !strings.Contains(r.Reason, "no key file") {
			t.Errorf("%s: %v %q", name, r.Verdict, r.Reason)
		}
	}
}

// The handshake never follows a redirect: a program on the port cannot send the app's requests to another host.
func TestCheckDoesNotFollowRedirects(t *testing.T) {
	_, env := stateWithKey(t, testKey)
	hit := false
	other := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { hit = true }))
	t.Cleanup(other.Close)
	redirect := httptest.NewServer(http.RedirectHandler(other.URL+"/api/v1/hello", http.StatusFound))
	t.Cleanup(redirect.Close)
	port := redirect.Listener.Addr().(*net.TCPAddr).Port
	if r := Check(context.Background(), port, env); r.Verdict != Unverified || !strings.Contains(r.Reason, "status 302") || hit {
		t.Errorf("got %v %q, followed=%v", r.Verdict, r.Reason, hit)
	}
}

// Protects the tray line (desktop/main.go showVersion): the installed canon version is core's own /api/version answer, and any read
// that cannot say gives "" so the tray never falls back to a number it did not read (t-29e6).
func TestInstalledVersion(t *testing.T) {
	serve := func(code int, body string) int {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != "/api/version" {
				http.NotFound(w, r)
				return
			}
			w.WriteHeader(code)
			io.WriteString(w, body)
		}))
		t.Cleanup(srv.Close)
		port, _ := strconv.Atoi(srv.URL[strings.LastIndex(srv.URL, ":")+1:])
		return port
	}
	for _, c := range []struct {
		name string
		port int
		want string
	}{
		{"answer", serve(200, `{"version":"0.91.85","commit":"abc"}`), "0.91.85"},
		{"server error", serve(500, `{"version":"0.91.85"}`), ""},
		{"not json", serve(200, `nope`), ""},
		{"no version", serve(200, `{}`), ""},
		{"nothing listening", 1, ""},
	} {
		if got := InstalledVersion(context.Background(), c.port); got != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got, c.want)
		}
	}
}
