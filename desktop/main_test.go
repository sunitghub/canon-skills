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

// Protects the tray menu's first line: the installed canon version, and no number at all (never the build stamp) before core answers (t-29e6).
func TestVersionLabel(t *testing.T) {
	if got := versionLabel("0.91.85"); got != "canon desktop 0.91.85" {
		t.Errorf("installed: %q", got)
	}
	if got := versionLabel(""); got != "canon desktop" || strings.Contains(got, version) {
		t.Errorf("unknown: %q", got)
	}
}
