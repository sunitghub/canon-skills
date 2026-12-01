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

func errorPage(e *corelink.StartError) string {
	return fmt.Sprintf(`<!doctype html><meta charset="utf-8"><title>canon could not start</title>
<body style="font:15px -apple-system,Segoe UI,sans-serif;margin:2em;color:#222">
<h2>canon could not start</h2><p>%s</p>
<p>Command: <code>%s</code></p>
<p>Last output:</p><pre style="background:#f4f4f4;padding:1em;white-space:pre-wrap">%s</pre>
<p>Fix the problem, then choose <b>Open canon</b> from the menu-bar or tray icon to try again.</p></body>`,
		html.EscapeString(e.Reason), html.EscapeString(e.Command), html.EscapeString(e.Tail))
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

// confirmStop asks before running `canon stop`, which ends every agent session, then quits the app. Cancel is the
// default. A failure keeps the app running and shows the command's output. t-1cb0 will name the running sessions.
func confirmStop(app *application.App, cfg corelink.Config) {
	q := app.Dialog.Question().
		SetTitle("Stop canon?").
		SetMessage("Ends every running agent session and quits the app.")
	q.AddButton("Stop canon").OnClick(func() {
		go func() {
			if _, err := corelink.Stop(context.Background(), cfg); err != nil {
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
		Port:     corelink.Port(os.Getenv),
		Launcher: corelink.Launcher,
		Env:      corelink.LoginEnv(),
		Dir:      home, // a Finder launch runs in /, which canon refuses
		LogPath:  logPath(),
		Wait:     corelink.DefaultWait,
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
		st.mu.Lock()
		st.loading, st.failed = false, err != nil
		st.mu.Unlock()
		var se *corelink.StartError
		switch {
		case err == nil:
			win.SetURL(url)
		case errors.As(err, &se):
			win.SetURL(st.show(errorPage(se)))
		default:
			win.SetURL(st.show(errorPage(&corelink.StartError{Command: cfg.Launcher, Reason: err.Error()})))
		}
	}
	open = func() {
		go func() {
			showInDock()
			win.Show()
			win.Focus()
			st.mu.Lock()
			retry := st.failed && !st.loading
			st.mu.Unlock()
			if retry {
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
	menu.Add("Stop canon…").OnClick(func(*application.Context) { confirmStop(app, cfg) })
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
