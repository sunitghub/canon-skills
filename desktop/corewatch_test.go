package main

// Protects the canon-desktop tray menu and window following core (t-d280): the tray's Stop and Quit lines for each state, what a
// tick does for each change, the not-running page, and the Start canon click. Expected values are written by hand.

import (
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
)

func TestTrayLabel(t *testing.T) {
	for up, want := range map[bool]string{true: "Stop canon…", false: "Start canon"} {
		if got := trayLabel(up); got != want {
			t.Errorf("up=%v: got %q, want %q", up, got, want)
		}
	}
}

func TestCoreChangeOf(t *testing.T) {
	for _, c := range []struct {
		was, up, stopping bool
		want              coreChange
	}{
		{true, true, false, changeNone},
		{false, false, false, changeNone},
		{true, false, false, changeDown},
		{false, true, false, changeUp},
		{true, false, true, changeNone}, // the app's own stop: core going down is expected
		{false, true, true, changeNone},
	} {
		if got := coreChangeOf(c.was, c.up, c.stopping); got != c.want {
			t.Errorf("was=%v up=%v stopping=%v: got %d, want %d", c.was, c.up, c.stopping, got, c.want)
		}
	}
}

// fakes records the watcher's actions, in order, and answers its questions from fields the test sets.
type fakes struct {
	up, stopping, loading bool
	calls                 []string
	st                    *status
}

func (f *fakes) watcher() *coreWatcher {
	f.st = &status{}
	return &coreWatcher{
		up:          func() bool { return f.up },
		stopping:    func() bool { return f.stopping },
		loading:     func() bool { return f.loading },
		setLabels:   func(up bool) { f.calls = append(f.calls, "labels:"+trayLabel(up)) },
		showDown:    func() { f.calls = append(f.calls, "down-page"); f.st.markFailed() },
		showStart:   func() { f.calls = append(f.calls, "starting-page") },
		showWindow:  func() { f.calls = append(f.calls, "show-window") },
		freshWindow: func() { f.calls = append(f.calls, "fresh-window") },
		load:        func() { f.calls = append(f.calls, "load") },
	}
}

func (f *fakes) got() string { return strings.Join(f.calls, ",") }

func TestCoreWatcher(t *testing.T) {
	// up, then core stops: the not-running page, the load marked failed (Open canon starts core), Start canon in the tray
	f := &fakes{up: true}
	w := f.watcher()
	w.settle()
	f.calls = nil
	f.up = false
	w.tick()
	if f.got() != "down-page,labels:Start canon" || !f.st.wantsRetry() {
		t.Errorf("went down: calls %q, wantsRetry %v", f.got(), f.st.wantsRetry())
	}
	w.tick() // still down: nothing more
	if f.got() != "down-page,labels:Start canon" {
		t.Errorf("still down repeated an action: %q", f.got())
	}
	// core answers again: the window goes back through load, never shown or focused; the tray turns back
	f.calls = nil
	f.up = true
	w.tick()
	if f.got() != "load,labels:Stop canon…" {
		t.Errorf("came up: %q", f.got())
	}
	// the app's own stop: the tick leaves the tray and the window alone
	f.calls = nil
	f.stopping, f.up = true, false
	w.tick()
	if f.got() != "" {
		t.Errorf("during the app's own stop: %q", f.got())
	}
	// a load owns the window: no tick acts
	f.stopping, f.loading = false, true
	w.tick()
	if f.got() != "" {
		t.Errorf("during a load: %q", f.got())
	}
}

// A load that ends with core down (it could not start) shows Start canon at once, and the first tick after it does nothing more.
func TestCoreWatcherSettle(t *testing.T) {
	f := &fakes{up: false}
	w := f.watcher()
	w.settle()
	w.tick()
	if f.got() != "labels:Start canon" || w.isUp() {
		t.Errorf("launch with core down: %q isUp=%v", f.got(), w.isUp())
	}
}

func TestStartCanon(t *testing.T) {
	f := &fakes{up: false}
	w := f.watcher()
	w.start()
	if f.got() != "show-window,starting-page,load" {
		t.Errorf("Start canon: %q", f.got())
	}
}

// Protects the tray's Reload window (t-c7e2): a new window, shown, then the launch load, and nothing while the app stops canon.
func TestReloadCanon(t *testing.T) {
	f := &fakes{up: true}
	w := f.watcher()
	w.reload()
	if f.got() != "fresh-window,show-window,load" {
		t.Errorf("Reload window: %q", f.got())
	}
	f.calls, f.stopping = nil, true
	w.reload()
	if f.got() != "" {
		t.Errorf("during Stop canon: %q", f.got())
	}
}

func TestNotRunningPage(t *testing.T) {
	st := &status{page: startingPage}
	rec := httptest.NewRecorder()
	st.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "http://wails.localhost"+st.show(notRunningPage), nil))
	body := rec.Body.String()
	if !strings.Contains(body, "canon is not running") || !strings.Contains(body, "Start canon") {
		t.Errorf("page: %q", body)
	}
	if strings.Count(body, reloadOnRestore) != 1 || regexp.MustCompile(`(?i)<(a|button|form|script|iframe)[\s>]`).MatchString(strings.Replace(body, reloadOnRestore, "", 1)) {
		t.Errorf("the page carries a link, button, form or script: %q", body)
	}
	rt := httptest.NewRecorder()
	st.ServeHTTP(rt, httptest.NewRequest(http.MethodPost, "http://wails.localhost/wails/runtime", nil))
	if rt.Code != http.StatusNotFound {
		t.Errorf("/wails/runtime: %d, want 404", rt.Code)
	}
}

// The tray's order: Close window follows Open canon (t-d280), Reload window has its own section (t-c7e2), and the core item is last: there is no Quit.
func TestTrayOrder(t *testing.T) {
	want := "version,-,open,close,-,reload,-,stop"
	if got := strings.Join(trayOrder, ","); got != want {
		t.Errorf("tray order %q, want %q", got, want)
	}
}
