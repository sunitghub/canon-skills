// canon-desktop is the desktop preview (t-2453, epic t-fa63): a Wails window onto the user's installed canon.
// It attaches to a running board or starts one with `canon`, then loads the Cockpit URL directly (no proxy: a
// wails:// origin would trip the board's Origin checks). It binds no services, so the page cannot call native code.
package main

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"log"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"

	"canon-desktop/internal/corelink"

	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
)

// version is stamped by build.sh from canon's VERSION; a plain `go build` says dev. It names this binary's build for the mismatch
// pages: a release reuses the binary when desktop/ did not change, so it can lag the install (t-29e6).
var version = "dev"

// versionLabel is the tray menu's first line: the installed canon version core reports, the number the window's title bar shows.
// "" (core not answering yet, or the read failed) says no number rather than the build stamp.
func versionLabel(installed string) string {
	if installed == "" {
		return "canon desktop"
	}
	return "canon desktop " + installed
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

// reloadOnRestore is on every page of the app's own: WebKit restores a Back target from its cache without asking the app, so a
// restored page asks again and gets the current one (t-c7e2).
const reloadOnRestore = `<script>addEventListener('pageshow',e=>{if(e.persisted)location.reload()})</script>`

// returnPage is what the app origin serves once a load succeeded (t-c7e2): a reload or Back there goes straight to the Cockpit.
func returnPage(url string) string {
	target, _ := json.Marshal(url) // a string always marshals; it escapes < > & for the script
	return `<!doctype html><meta charset="utf-8"><title>canon</title><script>location.replace(` + string(target) + `)</script>`
}

// status is the app's own page (starting, the error, or the way back to the Cockpit), served from the Wails asset origin. The window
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
	_, _ = io.WriteString(w, page+reloadOnRestore)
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
	if err == nil {
		s.page = returnPage(url)
	}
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

// markFailed makes the next Open canon run the start again, as a failed load does: core went down under a window that had loaded.
func (s *status) markFailed() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.loading {
		s.failed = true
	}
}

func (s *status) isLoading() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.loading
}

// wantsRetry says whether Open canon should run the start and check again: the last load failed and none is running.
func (s *status) wantsRetry() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.failed && !s.loading
}

// holder is the app's one window, which Reload window replaces (t-c7e2). A Wails call on a closed window reaches freed memory, so
// every call goes through the lock that replaces it. Never take it on the main thread: the calls under it wait for that thread.
type holder[W comparable] struct {
	mu  sync.Mutex
	cur W
}

// use runs f on the current window.
func (h *holder[W]) use(f func(W)) {
	h.mu.Lock()
	defer h.mu.Unlock()
	f(h.cur)
}

// replace swaps in the window fresh builds from the current one and returns the old one, for the caller to close.
func (h *holder[W]) replace(fresh func(old W) W) (old W) {
	h.mu.Lock()
	defer h.mu.Unlock()
	old = h.cur
	h.cur = fresh(old)
	return old
}

// closing handles w's close: the current window is hidden and the close cancelled (true); a replaced one closes.
func (h *holder[W]) closing(w W, hide func()) (cancel bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if w != h.cur {
		return false
	}
	hide()
	return true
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

// Zoom (user, VM walk): Ctrl/Cmd + = or +, - and 0 zoom the whole web view natively, its boards and their terminals with it, as
// a browser's zoom does. The page once zoomed itself with CSS zoom, and WebKit then sized a board's iframe wrong (a white band to its
// right and below). The keys are caught here, before the page, so the app still binds nothing a page can call. The level lasts
// while the app runs.
const zoomMin, zoomMax, zoomStep = 0.7, 1.6, 0.1

func zoomKeys() map[string]func(application.Window) {
	in, out := func(w application.Window) { zoomBy(w, zoomStep) }, func(w application.Window) { zoomBy(w, -zoomStep) }
	return map[string]func(application.Window){
		"CmdOrCtrl+=": in, "CmdOrCtrl+plus": in, "CmdOrCtrl+Shift+=": in,
		"CmdOrCtrl+-": out,
		"CmdOrCtrl+0": func(w application.Window) { w.SetZoom(1) },
	}
}

// windowsZoomSteps are the Windows names for zoomKeys' = and - (main binds them app-wide there), with each one's step.
func windowsZoomSteps() map[string]float64 {
	return map[string]float64{"Ctrl+OEM_PLUS": zoomStep, "Ctrl+Shift+OEM_PLUS": zoomStep, "Ctrl+ADD": zoomStep, "Ctrl+OEM_MINUS": -zoomStep, "Ctrl+SUBTRACT": -zoomStep}
}

// nextZoom is one step from z, kept within zoomMin..zoomMax and rounded to the step, so repeated steps never drift.
func nextZoom(z, step float64) float64 {
	return math.Round(math.Min(zoomMax, math.Max(zoomMin, z+step))*10) / 10
}

func zoomBy(w application.Window, step float64) { w.SetZoom(nextZoom(w.GetZoom(), step)) }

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
	var open func()                     // set below, before Run; a second launch only arrives once the app runs
	var showVersion func()              // the tray's first line from core's own answer; set with the tray, below
	var watcher *coreWatcher            // set with the tray, below; load ends by telling it what core answered
	var closeItem *application.MenuItem // the tray's Close window: enabled while the window shows
	var stopping atomic.Bool            // the app's own Stop canon is running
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

	var windows holder[*application.WebviewWindow]
	// Closing the window hides it; core, its sessions and the tray keep running, and Open canon shows it again with its sessions
	// attached. The tray's Close window does the same, and the tray has no Quit (t-d280): only Stop canon… ends the app.
	// On macOS the hidden app also leaves the Dock and the menu bar (dock_darwin.go).
	hide := func(w *application.WebviewWindow) { w.Hide(); closeItem.SetEnabled(false); go hideFromDock() }
	newWindow := func() *application.WebviewWindow {
		w := app.Window.NewWithOptions(application.WebviewWindowOptions{
			Title:  "canon",
			Width:  1400,
			Height: 900,
			URL:    "/",
			// Ctrl+scroll zooms on Windows (WebView2's own zoom); the keys are zoomKeys below, the same on every platform.
			ZoomControlEnabled: true,
			KeyBindings:        zoomKeys(),
		})
		w.RegisterHook(events.Common.WindowClosing, func(e *application.WindowEvent) {
			if windows.closing(w, func() { hide(w) }) {
				e.Cancel()
			}
		})
		return w
	}
	windows.cur = newWindow()
	if runtime.GOOS == "windows" {
		// Wails names = and - on Windows oem_plus / oem_minus and the keypad's add / subtract, which its accelerator parser rejects
		// (keys.go namedKeys), so these are bound app-wide by the exact string it builds from the key (processKeyBinding).
		for acc, step := range windowsZoomSteps() {
			app.KeyBinding.Add(acc, func(w application.Window) { zoomBy(w, step) })
		}
	}
	hideWindow := func() { windows.use(hide) }
	showWindow := func() {
		windows.use(func(w *application.WebviewWindow) { showInDock(); w.Show(); w.Focus(); closeItem.SetEnabled(true) })
	}
	setURL := func(url string) { windows.use(func(w *application.WebviewWindow) { w.SetURL(url) }) }
	// freshWindow replaces the window with a new web view on the Starting page, at the old one's place and zoom. The new one
	// exists before the old one closes, so Windows never sees its last window go.
	freshWindow := func() {
		st.show(startingPage)
		old := windows.replace(func(old *application.WebviewWindow) *application.WebviewWindow {
			w := newWindow()
			w.SetBounds(old.Bounds())
			w.SetZoom(old.GetZoom())
			return w
		})
		old.Close()
	}

	load := func() {
		st.mu.Lock()
		if st.loading {
			st.mu.Unlock()
			return
		}
		st.loading = true
		st.mu.Unlock()
		url, _, err := corelink.Ensure(context.Background(), cfg)
		setURL(st.result(url, err, cfg.Launcher))
		if err == nil && showVersion != nil {
			showVersion()
		}
		if watcher != nil {
			watcher.settle()
		}
	}
	open = func() {
		go func() {
			showWindow()
			if showVersion != nil {
				showVersion() // core may have been updated since the last look
			}
			if st.wantsRetry() {
				setURL(st.show(startingPage))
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
	var verItem, stopItem, reloadItem *application.MenuItem
	stopLabel := trayLabel(true)
	for _, k := range trayOrder {
		switch k {
		case trayVersion:
			verItem = menu.Add(versionLabel("")).SetEnabled(false)
		case traySeparator:
			menu.AddSeparator()
		case trayOpen:
			menu.Add("Open canon").OnClick(func(*application.Context) { open() })
		case trayReload:
			reloadItem = menu.Add("Reload window").SetTooltip("Use if the window is blank or stuck. Your sessions keep running.") // macOS shows it; Wails has none on Windows
		case trayClose:
			closeItem = menu.Add("Close window")
			closeItem.OnClick(func(*application.Context) { hideWindow() })
		case trayStop:
			stopItem = menu.Add(stopLabel)
		}
	}
	showVersion = func() { verItem.SetLabel(versionLabel(corelink.InstalledVersion(context.Background(), cfg.Port))) }
	// The labels follow whether core answers (t-d280): Stop canon… while it does, Start canon while it does not.
	watcher = &coreWatcher{
		up:       func() bool { return corelink.Up(cfg.Port) },
		stopping: stopping.Load,
		loading:  st.isLoading,
		setLabels: func(up bool) {
			stopItem.SetLabel(trayLabel(up))
		},
		showDown:    func() { setURL(st.show(notRunningPage)); st.markFailed() },
		showStart:   func() { setURL(st.show(startingPage)) },
		showWindow:  showWindow,
		freshWindow: freshWindow,
		load:        load,
	}
	reloadItem.OnClick(func(*application.Context) { go watcher.reload() })
	stopItem.OnClick(func(*application.Context) {
		if !watcher.isUp() {
			go watcher.start()
			return
		}
		confirmStop(app, cfg, func() {
			stopping.Store(true)
			stopItem.SetLabel("Stopping canon…").SetEnabled(false) // the tray says so too, and a second click cannot start a second stop
			reloadItem.SetEnabled(false)
			go func() { setURL(st.show(stoppingPage)); showWindow() }()
		}, func(err error) {
			stopping.Store(false)
			stopItem.SetLabel(stopLabel).SetEnabled(true)
			reloadItem.SetEnabled(true)
			setURL(st.result("", err, cfg.Launcher)) // the error page; Open canon tries again
		})
	})
	tray.SetMenu(menu)
	tray.SetTooltip("canon")
	if runtime.GOOS != "darwin" { // Windows and Linux: a left click opens the window, a right click the menu; macOS opens the menu on any click
		tray.OnClick(open)
	}
	app.Event.OnApplicationEvent(events.Mac.ApplicationShouldHandleReopen, func(*application.ApplicationEvent) { open() })

	app.Event.OnApplicationEvent(events.Common.ApplicationStarted, func(*application.ApplicationEvent) {
		go func() { load(); watcher.run() }() // the watcher starts once the launch load has ended
	})
	if err := app.Run(); err != nil {
		log.Fatal(err)
	}
}
