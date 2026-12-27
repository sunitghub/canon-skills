package main

// Protects the app's own origin (t-2453): the status page is served, and Wails' runtime endpoint is unreachable,
// so a page in the window cannot call the built-in native runtime methods.

import (
	"maps"
	"net/http"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"
	"time"

	"canon-desktop/internal/corelink"
)

// corelinkErr carries markup in its output tail, which the error page must escape.
var corelinkErr = corelink.StartError{Command: "canon 8899", Reason: "the Cockpit did not answer", Tail: "<b>boom</b>"}

func TestStatusRefusesWailsRuntime(t *testing.T) {
	st := &status{page: startingPage}
	for _, p := range []string{"/wails/runtime", "/wails/runtime.js", "/wails/transport.js", "/wails/stream/x"} {
		rec := httptest.NewRecorder()
		st.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "http://wails.localhost"+p, strings.NewReader(`{"object":0,"method":0}`)))
		if rec.Code != http.StatusNotFound {
			t.Errorf("%s: status %d, want 404", p, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	st.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "http://wails.localhost"+st.show(errorPage(&corelinkErr)), nil))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "canon could not start") || !strings.Contains(rec.Body.String(), "&lt;b&gt;") {
		t.Fatalf("status page: %d %q", rec.Code, rec.Body.String())
	}
}

// Protects the window's pages for a board the check refused (t-84b7): each shows its title as the heading, its facts and
// command, carries no link (the window opens nothing from it), and leaves the load failed so Open canon checks again.
func TestCheckPagesAndRetry(t *testing.T) {
	pages := []struct {
		err  corelink.StartError
		want []string
	}{
		{corelink.StartError{Title: "canon is older than this app", Command: "canon update", Reason: "The running canon (version 0.91.15) is older than this app (version 0.92.0)."},
			[]string{"<title>canon is older than this app</title>", "<h2>canon is older than this app</h2>", "0.91.15", "0.92.0", "<code>canon update</code>"}},
		{corelink.StartError{Title: "This app is older than canon", Reason: "The running canon (version 0.99.0) is newer than this app (version 0.92.0). Update the app."},
			[]string{"<h2>This app is older than canon</h2>", "0.99.0", "Update the app"}},
		{corelink.StartError{Title: "canon could not be confirmed on port 8899", Reason: "wrong proof; key looked for in /s/canon-cockpit. Visit http://127.0.0.1:8899/cockpit"},
			[]string{"<h2>canon could not be confirmed on port 8899</h2>", "/s/canon-cockpit", "wrong proof"}},
	}
	for _, p := range pages {
		st := &status{loading: true}
		target := st.result("http://127.0.0.1:8899/cockpit", &p.err, "canon")
		if strings.Contains(target, "127.0.0.1") {
			t.Errorf("%s: the window would load %s", p.err.Title, target)
		}
		page := st.page
		for _, s := range p.want {
			if !strings.Contains(page, s) {
				t.Errorf("%s: page lacks %q", p.err.Title, s)
			}
		}
		if strings.Contains(strings.ToLower(page), "href") || strings.Contains(page, "Last output") {
			t.Errorf("%s: page has a link or an empty output block: %s", p.err.Title, page)
		}
		if !st.wantsRetry() {
			t.Errorf("%s: Open canon would not check again", p.err.Title)
		}
	}
	st := &status{loading: true}
	if got := st.result("http://127.0.0.1:8899/cockpit", nil, "canon"); got != "http://127.0.0.1:8899/cockpit" || st.wantsRetry() {
		t.Errorf("a passed check: %q retry %v", got, st.wantsRetry())
	}
	if st := (&status{failed: true, loading: true}); st.wantsRetry() {
		t.Error("Open canon would start a second check while one is running")
	}
}

// Ctrl/Cmd + and - step the native zoom (zoomKeys): 0.1 a press, rounded so steps never drift, held within 0.7..1.6.
func TestNextZoomStepsAndClamps(t *testing.T) {
	for _, c := range []struct{ z, step, want float64 }{
		{1, zoomStep, 1.1}, {1, -zoomStep, 0.9}, {0.9, zoomStep, 1}, {1.6, zoomStep, 1.6}, {0.7, -zoomStep, 0.7}, {1.2000000001, zoomStep, 1.3},
	} {
		if got := nextZoom(c.z, c.step); got != c.want {
			t.Errorf("nextZoom(%v, %v) = %v, want %v", c.z, c.step, got, c.want)
		}
	}
	var keys []string
	for k := range zoomKeys() {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	if got := strings.Join(keys, " "); got != "CmdOrCtrl+- CmdOrCtrl+0 CmdOrCtrl+= CmdOrCtrl+Shift+= CmdOrCtrl+plus" {
		t.Errorf("zoomKeys binds %q, want = plus Shift+= - 0", got)
	}
	// Windows: the same keys by the names Wails builds there (OEM_PLUS, keypad ADD...), in, in, in, out, out (VM check owed)
	want := map[string]float64{"Ctrl+OEM_PLUS": zoomStep, "Ctrl+Shift+OEM_PLUS": zoomStep, "Ctrl+ADD": zoomStep, "Ctrl+OEM_MINUS": -zoomStep, "Ctrl+SUBTRACT": -zoomStep}
	if got := windowsZoomSteps(); !maps.Equal(got, want) {
		t.Errorf("windowsZoomSteps = %v, want %v", got, want)
	}
}

// get is what the app origin answers for path.
func get(st *status, path string) (int, string) {
	rec := httptest.NewRecorder()
	st.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "http://wails.localhost"+path, nil))
	return rec.Code, rec.Body.String()
}

// Protects the window after a good load (t-c7e2): a reload or Back to the app origin goes to the Cockpit, not "Starting canon…";
// with core down it says so; and Wails' runtime stays unreachable.
func TestAppOriginAfterGoodLoad(t *testing.T) {
	for _, u := range []string{"http://127.0.0.1:8899/desktop?app=0.91.150", "http://127.0.0.1:9001/desktop?app=dev"} {
		st := &status{page: startingPage, loading: true}
		st.result(u, nil, "canon")
		for _, p := range []string{"/", "/?n=2"} {
			_, body := get(st, p)
			if !strings.Contains(body, `<script>location.replace("`+u+`")</script>`) || strings.Contains(body, "Starting canon") {
				t.Errorf("%s after %s: %q", p, u, body)
			}
		}
		if code, _ := get(st, "/wails/runtime"); code != http.StatusNotFound {
			t.Errorf("/wails/runtime after a good load: %d", code)
		}
		st.show(notRunningPage)
		if _, body := get(st, "/?n=2"); !strings.Contains(body, "canon is not running") || strings.Contains(body, "location.replace") {
			t.Errorf("core down: %q", body)
		}
		st.result(u, nil, "canon")
		if _, body := get(st, "/"); !strings.Contains(body, `location.replace("`+u+`")`) {
			t.Errorf("core back: %q", body)
		}
	}
}

// Protects Back (t-c7e2): every page of the app's own reloads itself when WebKit restores it from cache.
func TestEveryAppPageReloadsWhenRestored(t *testing.T) {
	const line = `<script>addEventListener('pageshow',e=>{if(e.persisted)location.reload()})</script>`
	for name, page := range map[string]string{"starting": startingPage, "stopping": stoppingPage, "not running": notRunningPage,
		"error": errorPage(&corelinkErr), "return": returnPage("http://127.0.0.1:8899/desktop")} {
		if _, body := get(&status{page: page}, "/"); strings.Count(body, line) != 1 {
			t.Errorf("%s page: %q", name, body)
		}
	}
}

// Protects Reload window's window swap (t-c7e2): the current window's close hides it, a replaced one's goes through, and no call
// is still on the old window when the swap returns.
func TestWindowHolder(t *testing.T) {
	h := &holder[int]{cur: 1}
	hidden := 0
	if !h.closing(1, func() { hidden++ }) || hidden != 1 {
		t.Errorf("current window's close: hidden %d", hidden)
	}
	inUse, release, replaced := make(chan struct{}), make(chan struct{}), make(chan int)
	go h.use(func(int) { close(inUse); <-release })
	<-inUse
	go func() { replaced <- h.replace(func(old int) int { return old + 1 }) }()
	select {
	case <-replaced:
		t.Fatal("replaced the window while a call was on it")
	case <-time.After(100 * time.Millisecond):
	}
	close(release)
	if old := <-replaced; old != 1 {
		t.Errorf("replace returned %d, want 1", old)
	}
	h.use(func(w int) {
		if w != 2 {
			t.Errorf("a later call reached window %d", w)
		}
	})
	if h.closing(1, func() { hidden++ }) || hidden != 1 {
		t.Errorf("the replaced window's close was cancelled or hid it (hidden %d)", hidden)
	}
}

// Protects the tray menu's first line: the installed canon version, and no number at all (never the build stamp) before core answers (t-29e6).
func TestVersionLabel(t *testing.T) {
	if got := versionLabel("0.91.85"); got != "canon desktop 0.91.85" {
		t.Errorf("installed: %q", got)
	}
	if got := versionLabel(""); got != "canon desktop" || strings.Contains(got, version) {
		t.Errorf("unknown: %q", got)
	}
}
