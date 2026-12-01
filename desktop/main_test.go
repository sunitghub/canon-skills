package main

// Protects the app's own origin (t-2453): the status page is served, and Wails' runtime endpoint is unreachable,
// so a page in the window cannot call the built-in native runtime methods.

import (
	"net/http"
	"net/http/httptest"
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
