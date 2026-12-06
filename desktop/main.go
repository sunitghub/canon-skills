// canon-desktop is the desktop preview (t-2453, epic t-fa63): a Wails window onto the user's installed canon.
// It attaches to a running board or starts one with `canon`, then loads the Cockpit URL directly (no proxy: a
// wails:// origin would trip the board's Origin checks). It binds no services, so the page cannot call native code.
package main

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
	"html"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"canon-desktop/internal/corelink"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
)

// version and commit are stamped by build.sh from canon's VERSION and git; a plain `go build` says dev.
var (
	version = "dev"
	commit  = ""
)

// versionLabel is the tray menu's first line, so a glance says which build is running.
func versionLabel() string {
	if commit == "" {
		return "canon desktop " + version
	}
	return "canon desktop " + version + " (" + commit + ")"
}

// Icons rendered from the Cockpit logo (desktop/build/). The tray icon on macOS is a template: black, tinted by the menu bar.
// Elsewhere it is the cannon, thickened and a deeper purple for a light taskbar, at 16-48 px in one .ico: Wails picks the size the tray's DPI needs.
var (
	//go:embed build/appicon.png
	appIcon []byte
	//go:embed build/tray/mac-template.png
	trayTemplate []byte
	//go:embed build/tray/tray.ico
	trayIcon []byte
)

const startingPage = `<!doctype html><meta charset="utf-8"><title>canon</title>
<body style="font:15px -apple-system,Segoe UI,sans-serif;display:grid;place-items:center;height:90vh;color:#555">
<p>Starting canon&hellip;</p></body>`

// stoppingPage is the window's page while `canon stop --force` runs (5-8 s on Windows): the click shows at once that it took
// (user, VM walk: nothing showed what was happening).
const stoppingPage = `<!doctype html><meta charset="utf-8"><title>canon</title>
<body style="font:15px -apple-system,Segoe UI,sans-serif;display:grid;place-items:center;height:90vh;color:#555">
<p>Stopping canon&hellip; ending its sessions, then this app quits.</p></body>`

// errorPage is the window's page when the Cockpit cannot be loaded: canon could not start, or (t-84b7) the board on the port
// is older, newer or not confirmed as this user's canon. It carries no link: the window opens nothing from it.
func errorPage(e *corelink.StartError) string {
	title := e.Title
	if title == "" {
		title = "canon could not start"
	}
	var b strings.Builder
	fmt.Fprintf(&b, `<!doctype html><meta charset="utf-8"><title>%[1]s</title>
<body style="font:15px -apple-system,Segoe UI,sans-serif;margin:2em;color:#222">
<h2>%[1]s</h2><p>%[2]s</p>`, html.EscapeString(title), html.EscapeString(e.Reason))
	if e.Command != "" {
		fmt.Fprintf(&b, "\n<p>Command: <code>%s</code></p>", html.EscapeString(e.Command))
	}
	if e.Tail != "" {
		fmt.Fprintf(&b, "\n<p>Last output:</p><pre style=\"background:#f4f4f4;padding:1em;white-space:pre-wrap\">%s</pre>", html.EscapeString(e.Tail))
	}
	b.WriteString("\n<p>Fix the problem, then choose <b>Open canon</b> from the menu-bar or tray icon to try again.</p></body>")
	return b.String()
}

// status is the app's own page (starting, or the error), served from the Wails asset origin. The window
// navigates between it and the Cockpit with SetURL only: an HTML window option set before Run outranks a
// later URL on both platforms, and SetHTML on Windows rewrites whatever document is loaded.
type status struct {
	mu      sync.Mutex
	page    string
	loading bool
	failed  bool
	gen     int
}

// ServeHTTP is every request to the app's own origin. It refuses Wails' runtime paths: desktop Wails does not
// check the Origin of /wails/runtime, so any page in the window (the Cockpit, or a site it links to) could
// otherwise reach the built-in runtime methods (open a URL, the clipboard, dialogs, quit) although the app binds none of its own.
func (s *status) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if strings.HasPrefix(r.URL.Path, "/wails/") {
		http.NotFound(w, r)
		return
	}
	s.mu.Lock()
	page := s.page
	s.mu.Unlock()
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = io.WriteString(w, page)
}

// show sets the status page and returns a fresh local URL for it, so navigating there always reloads.
func (s *status) show(page string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.page = page
	s.gen++
	return fmt.Sprintf("/?n=%d", s.gen)
}

// result records a finished load and returns where the window goes: the Cockpit URL, or the page for err. Any error,
// a refused check included (t-84b7), marks the load failed, so the next Open canon tries again.
func (s *status) result(url string, err error, launcher string) string {
	s.mu.Lock()
	s.loading, s.failed = false, err != nil
	s.mu.Unlock()
	var se *corelink.StartError
	switch {
	case err == nil:
		return url
	case errors.As(err, &se):
		return s.show(errorPage(se))
	default:
		return s.show(errorPage(&corelink.StartError{Command: launcher, Reason: err.Error()}))
	}
}

// wantsRetry says whether Open canon should run the start and check again: the last load failed and none is running.
func (s *status) wantsRetry() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.failed && !s.loading
}

// confirmStop asks before running `canon stop`, which ends every agent session, then quits the app. Cancel is the
// default. busy runs on the yes, before the stop; a failure calls failed and keeps the app running, showing the command's output.
// t-1cb0 will name the running sessions.
func confirmStop(app *application.App, cfg corelink.Config, busy func(), failed func(error)) {
	q := app.Dialog.Question().
		SetTitle("Stop canon?").
		SetMessage("Ends every running agent session and quits the app.")
	q.AddButton("Stop canon").OnClick(func() {
		busy()
		go func() {
			if _, err := corelink.Stop(context.Background(), cfg); err != nil {
				failed(err)
				msg := err.Error()
				var se *corelink.StartError
				if errors.As(err, &se) && se.Tail != "" {
					msg += "\n\n" + se.Tail
				}
				app.Dialog.Error().SetTitle("canon did not stop").SetMessage(msg).Show()
				return
			}
			app.Quit()
		}()
	})
	q.AddButton("Cancel").SetAsDefault().SetAsCancel()
	q.Show()
}

// logPath is in the OS cache folder, outside the user's canon home: it holds only the last launch's output.
func logPath() string {
	dir, err := os.UserCacheDir()
	if err != nil {
		dir = os.TempDir()
	}
	return filepath.Join(dir, "canon-desktop", "launcher.log")
}

func main() {
	home, _ := os.UserHomeDir()
	cfg := corelink.Config{
		Port:       corelink.Port(os.Getenv),
		Launcher:   corelink.Launcher,
		Env:        corelink.LoginEnv(),
		Dir:        home, // a Finder launch runs in /, which canon refuses
		LogPath:    logPath(),
		Wait:       corelink.DefaultWait,
		AppVersion: version,
	}

	st := &status{page: startingPage}
	var open func() // set below, before Run; a second launch only arrives once the app runs
	app := application.New(application.Options{
		Name:        "canon",
		Description: "canon Cockpit",
		Icon:        appIcon,
		// One app per user: a second launch (another .exe double-click, a second binary) exits and shows this window.
		SingleInstance: &application.SingleInstanceOptions{
			UniqueID:               "dev.getcanon.desktop",
			OnSecondInstanceLaunch: func(application.SecondInstanceData) { open() },
		},
		// The middleware is outermost in Wails' chain, so st answers every request before the runtime handlers.
		Assets: application.AssetOptions{Handler: st, Middleware: func(http.Handler) http.Handler { return st }},
		Mac: application.MacOptions{
			ApplicationShouldTerminateAfterLastWindowClosed: false,
		},
	})

	win := app.Window.NewWithOptions(application.WebviewWindowOptions{
		Title:  "canon",
		Width:  1400,
		Height: 900,
		URL:    "/",
		// Ctrl +/- and Ctrl+0 (and Ctrl+scroll) zoom the page as in a browser, boards and terminals included (user, VM walk).
		// Wails turns WebView2's zoom keys off unless this is set; WKWebView on macOS has no such keys (not handled here).
		ZoomControlEnabled: true,
	})
	// Closing the window hides it; core and its sessions keep running. Quit in the tray menu ends only this app.
	// On macOS the hidden app also leaves the Dock and the menu bar (dock_darwin.go).
	win.RegisterHook(events.Common.WindowClosing, func(e *application.WindowEvent) {
		win.Hide()
		e.Cancel()
		go hideFromDock()
	})

	load := func() {
		st.mu.Lock()
		if st.loading {
			st.mu.Unlock()
			return
		}
		st.loading = true
		st.mu.Unlock()
		url, _, err := corelink.Ensure(context.Background(), cfg)
		win.SetURL(st.result(url, err, cfg.Launcher))
	}
	open = func() {
		go func() {
			showInDock()
			win.Show()
			win.Focus()
			if st.wantsRetry() {
				win.SetURL(st.show(startingPage))
				load()
			}
		}()
	}

	tray := app.SystemTray.New()
	if runtime.GOOS == "darwin" {
		tray.SetTemplateIcon(trayTemplate)
	} else {
		tray.SetIcon(trayIcon)
	}
	menu := app.NewMenu()
	menu.Add(versionLabel()).SetEnabled(false)
	menu.AddSeparator()
	menu.Add("Open canon").OnClick(func(*application.Context) { open() })
	menu.AddSeparator()
	stopItem := menu.Add("Stop canon…")
	stopItem.OnClick(func(*application.Context) {
		confirmStop(app, cfg, func() {
			stopItem.SetLabel("Stopping canon…").SetEnabled(false) // the tray says so too, and a second click cannot start a second stop
			go func() { showInDock(); win.SetURL(st.show(stoppingPage)); win.Show(); win.Focus() }()
		}, func(err error) {
			stopItem.SetLabel("Stop canon…").SetEnabled(true)
			win.SetURL(st.result("", err, cfg.Launcher)) // the error page; Open canon tries again
		})
	})
	// Quit ends only this app: the board and its sessions keep running (Stop canon ends those).
	menu.Add("Quit (canon keeps running)").OnClick(func(*application.Context) { app.Quit() })
	tray.SetMenu(menu)
	tray.SetTooltip("canon")
	if runtime.GOOS != "darwin" { // Windows and Linux: a left click opens the window, a right click the menu; macOS opens the menu on any click
		tray.OnClick(open)
	}
	app.Event.OnApplicationEvent(events.Mac.ApplicationShouldHandleReopen, func(*application.ApplicationEvent) { open() })

	app.Event.OnApplicationEvent(events.Common.ApplicationStarted, func(*application.ApplicationEvent) { go load() })
	if err := app.Run(); err != nil {
		log.Fatal(err)
	}
}
