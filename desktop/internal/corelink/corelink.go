// Package corelink finds the user's running canon board, or starts it with the installed `canon` launcher,
// and returns the Cockpit URL the desktop window loads (t-2453). It never imports canon's core packages:
// the app talks to core only over HTTP and the launcher command.
package corelink

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	DefaultPort = 8899
	DefaultWait = 30 * time.Second
	tailLines   = 20
)

// Port is CANON_COCKPIT_PORT when it holds a valid port number, else 8899.
func Port(getenv func(string) string) int {
	if p, err := strconv.Atoi(strings.TrimSpace(getenv("CANON_COCKPIT_PORT"))); err == nil && p > 0 && p < 65536 {
		return p
	}
	return DefaultPort
}

// Config says how to reach or start core. Env is the environment the launcher runs with (the login-shell
// environment on macOS and Linux); its PATH is where Launcher is looked up.
type Config struct {
	Port     int
	Launcher string // command name, e.g. "canon" or "canon.cmd"
	Env      []string
	Dir      string // working folder for the launcher; canon refuses a drive root or system folder
	LogPath  string // the launcher's output goes here, never to a pipe the app would close on Quit
	Wait     time.Duration
	// AppVersion is this app's version, named on the mismatch pages (t-84b7).
	AppVersion string
}

// StartError is what the error page shows: its title ("" means "canon could not start"), the reason, the command that was run
// or should be, and the end of the launcher's output.
type StartError struct {
	Title   string
	Command string
	Reason  string
	Tail    string
}

// checkError turns a check that did not pass into the page the window shows instead of the Cockpit (t-84b7).
func checkError(r Result, cfg Config) *StartError {
	core := r.CoreVersion
	if core == "" {
		core = "unknown"
	}
	switch r.Verdict {
	case CoreOlder:
		return &StartError{Title: "canon is older than this app", Command: "canon update",
			Reason: fmt.Sprintf("The running canon (version %s) is too old for this app (version %s): it does not speak protocol %d, which the app needs to confirm it. Run canon update, then choose Stop canon… from the menu-bar or tray icon and open canon again. Running sessions keep running until you stop canon.", core, cfg.AppVersion, WantProtocol)}
	case AppOlder:
		return &StartError{Title: "This app is older than canon",
			Reason: fmt.Sprintf("The running canon (version %s) is newer than this app (version %s). Update the app, then open it again.", core, cfg.AppVersion)}
	default:
		return &StartError{Title: fmt.Sprintf("canon could not be confirmed on port %d", cfg.Port),
			Reason: fmt.Sprintf("A program answered on port %d but could not prove it is your canon (%s; key looked for in %s). The app did not open it. Stop that program, or set CANON_COCKPIT_PORT to canon's port.", cfg.Port, r.Reason, r.KeyDir)}
	}
}

// attach checks the board on cfg.Port and returns the Cockpit URL only when it is this user's canon on the same protocol.
func attach(ctx context.Context, cfg Config) (string, error) {
	if r := Check(ctx, cfg.Port, cfg.Env); r.Verdict != OK {
		return "", checkError(r, cfg)
	}
	return WindowURL(cfg.Port, cfg.AppVersion), nil
}

func (e *StartError) Error() string { return e.Reason + " (" + e.Command + ")" }

// WindowURL is the page the window loads: core's desktop page (t-ac13; the browser keeps /cockpit), told the app's version for
// Settings › Core process, which only the app knows.
func WindowURL(port int, appVersion string) string {
	return fmt.Sprintf("http://127.0.0.1:%d/desktop?app=%s", port, url.QueryEscape(appVersion))
}

var client = &http.Client{Timeout: time.Second}

// Up reports whether the board answers GET /api/version with 200 on port.
func Up(port int) bool {
	resp, err := client.Get(fmt.Sprintf("http://127.0.0.1:%d/api/version", port))
	if err != nil {
		return false
	}
	_ = resp.Body.Close()
	return resp.StatusCode == http.StatusOK
}

// Ensure attaches to a board already answering on cfg.Port, or runs the launcher with CANON_NO_BROWSER=1 and
// waits up to cfg.Wait for it to answer. Either way the board must pass Check first (t-84b7). It returns the Cockpit URL,
// or a *StartError for the error page.
// started is true when Ensure ran the launcher.
func Ensure(ctx context.Context, cfg Config) (url string, started bool, err error) {
	if Up(cfg.Port) {
		url, err := attach(ctx, cfg)
		return url, false, err
	}
	path, lerr := lookPath(cfg.Launcher, envValue(cfg.Env, "PATH"))
	if lerr != nil {
		return "", false, &StartError{Command: cfg.Launcher, Reason: "canon was not found on your PATH; install canon, then open this app again"}
	}
	command := path + " " + strconv.Itoa(cfg.Port)
	logf, ferr := openLog(cfg.LogPath)
	if ferr != nil {
		return "", false, &StartError{Command: command, Reason: "cannot write the launcher log: " + ferr.Error()}
	}
	defer logf.Close()

	wait := cfg.Wait
	if wait <= 0 {
		wait = DefaultWait
	}
	// canon gives up on its board after CANON_BOARD_WAIT_SECS (default 10), so it gets the same window as the app.
	secs := int((wait + time.Second - 1) / time.Second)
	env := withoutKey(withoutKey(cfg.Env, "CANON_NO_BROWSER"), "CANON_BOARD_WAIT_SECS")
	cmd := exec.Command(path, strconv.Itoa(cfg.Port)) // #nosec G204 -- the installed canon found on the user's PATH, the port as the only arg, no shell
	cmd.Env = append(env, "CANON_NO_BROWSER=1", "CANON_BOARD_WAIT_SECS="+strconv.Itoa(secs))
	cmd.Dir = cfg.Dir
	cmd.Stdout, cmd.Stderr = logf, logf
	cmd.SysProcAttr = detached()
	if err := cmd.Start(); err != nil {
		return "", true, &StartError{Command: command, Reason: "canon could not start: " + err.Error()}
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	// stop ends the launcher this call started (its own trap stops its board), so a retry never stacks a second one.
	stop := func() {
		terminate(cmd.Process)
		select {
		case <-exited:
		case <-time.After(3 * time.Second):
		}
	}

	deadline := time.NewTimer(wait)
	defer deadline.Stop()
	tick := time.NewTicker(200 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case werr := <-exited:
			if Up(cfg.Port) { // canon's single-instance path exits 0 once another start already serves the port
				url, err := attach(ctx, cfg)
				return url, true, err
			}
			reason := "canon exited before the Cockpit answered"
			if werr != nil {
				reason += ": " + werr.Error()
			}
			return "", true, &StartError{Command: command, Reason: reason, Tail: Tail(cfg.LogPath)}
		case <-deadline.C:
			stop()
			return "", true, &StartError{Command: command, Reason: fmt.Sprintf("the Cockpit did not answer on port %d within %s", cfg.Port, wait), Tail: Tail(cfg.LogPath)}
		case <-ctx.Done():
			stop()
			return "", true, &StartError{Command: command, Reason: ctx.Err().Error(), Tail: Tail(cfg.LogPath)}
		case <-tick.C:
			if Up(cfg.Port) {
				url, err := attach(ctx, cfg)
				return url, true, err
			}
		}
	}
}

// Stop runs the installed launcher's `canon stop` for cfg.Port and waits for it: the board, the daemon and every
// session end. It returns the launcher's output, or a *StartError naming the command and the output tail.
func Stop(ctx context.Context, cfg Config) (string, error) {
	path, lerr := lookPath(cfg.Launcher, envValue(cfg.Env, "PATH"))
	if lerr != nil {
		return "", &StartError{Command: cfg.Launcher + " stop", Reason: "canon was not found on your PATH"}
	}
	command := path + " stop --force"
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	// --force: the app asked first ("Ends every running agent session"), so a yes is that consent; plain `canon stop` refuses
	// while sessions run and the app could only say to run --force by hand (t-4bbd, VM walk)
	cmd := exec.CommandContext(ctx, path, "stop", "--force") // #nosec G204 -- the installed canon found on the user's PATH, fixed args, no shell
	cmd.Env = append(withoutKey(cfg.Env, "CANON_COCKPIT_PORT"), "CANON_COCKPIT_PORT="+strconv.Itoa(cfg.Port))
	cmd.Dir = cfg.Dir
	cmd.SysProcAttr = detached()
	out, err := cmd.CombinedOutput()
	text := strings.TrimSpace(string(out))
	if err != nil {
		return text, &StartError{Command: command, Reason: "canon stop failed: " + err.Error(), Tail: tailOf(text)}
	}
	return text, nil
}

func openLog(path string) (*os.File, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	return os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600) // #nosec G304 -- the app's own log path in the OS cache folder
}

// Tail is the last lines of the launcher log, or a note saying why it could not be read.
func Tail(path string) string {
	b, err := os.ReadFile(path) // #nosec G304 -- the app's own log path in the OS cache folder
	if err != nil {
		return "(no launcher output: " + err.Error() + ")"
	}
	return tailOf(string(b))
}

// tailOf is the last tailLines lines of text.
func tailOf(text string) string {
	lines := strings.Split(strings.TrimRight(text, "\n"), "\n")
	if len(lines) > tailLines {
		lines = lines[len(lines)-tailLines:]
	}
	return strings.Join(lines, "\n")
}

// lookPath finds name in the directories of pathList (the launcher's own PATH, not this process's: a Dock
// launch has no terminal PATH).
func lookPath(name, pathList string) (string, error) {
	if strings.ContainsRune(name, os.PathSeparator) {
		if isExecutable(name) {
			return name, nil
		}
		return "", errors.New("not executable")
	}
	for _, dir := range filepath.SplitList(pathList) {
		if dir == "" {
			continue
		}
		if p := filepath.Join(dir, name); isExecutable(p) {
			return p, nil
		}
	}
	return "", exec.ErrNotFound
}

func isExecutable(p string) bool {
	fi, err := os.Stat(p)
	return err == nil && !fi.IsDir() && executableMode(fi)
}

func envValue(env []string, key string) string {
	for i := len(env) - 1; i >= 0; i-- {
		if k, v, ok := strings.Cut(env[i], "="); ok && strings.EqualFold(k, key) {
			return v
		}
	}
	return ""
}

func withoutKey(env []string, key string) []string {
	out := make([]string, 0, len(env))
	for _, kv := range env {
		if k, _, _ := strings.Cut(kv, "="); !strings.EqualFold(k, key) {
			out = append(out, kv)
		}
	}
	return out
}
