//go:build boardcover

package board

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// t-d997: the recorder's flush writes this test's counters into $GOCOVERDIR/t<n>/, clears them and the caches; anything else is a 404.
// `go test -tags boardcover -run SpecCover` (scripts/test.sh go_board). A test binary carries no coverage meta-data, so here the
// flush answers 500 and writes nothing; tests/board-spec-record.sh drives a real `go build -cover` board and checks the files.
func TestSpecCoverFlush(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("GOCOVERDIR", dir)
	mux := http.NewServeMux()
	registerSpecFlush(mux)
	gitHeadMu.Lock()
	gitHeadCache["x"] = gitHeadEntry{}
	gitHeadMu.Unlock()
	ticketCache.Store("p", ticketCacheEntry{})
	mergeRunsMu.Lock()
	statusCache[mergeKey{"r", "t"}] = statusHit{}
	mergeRunsMu.Unlock()

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/__spec-cover/flush?test=3", nil))
	if rec.Code != http.StatusInternalServerError || !strings.Contains(rec.Body.String(), "meta-data") {
		t.Fatalf("flush in a test binary: %d %s, want 500 naming the missing meta-data", rec.Code, rec.Body)
	}
	if len(gitHeadCache) != 1 {
		t.Fatal("a failed flush cleared the caches")
	}
	specCaches()
	if len(gitHeadCache) != 0 || len(statusCache) != 0 {
		t.Fatalf("caches not cleared: gitHead %d status %d", len(gitHeadCache), len(statusCache))
	}
	if _, ok := ticketCache.Load("p"); ok {
		t.Fatal("ticketCache not cleared")
	}
	for _, c := range []struct{ method, target string }{
		{http.MethodGet, "/__spec-cover/flush?test=3"},
		{http.MethodPost, "/__spec-cover/flush?test=../x"},
		{http.MethodPost, "/__spec-cover/flush?test="},
		{http.MethodPost, "/__spec-cover/flush?test=1234567"},
	} {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(c.method, c.target, nil))
		if rec.Code != http.StatusNotFound {
			t.Errorf("%s %s: %d, want 404", c.method, c.target, rec.Code)
		}
	}
	t.Setenv("GOCOVERDIR", "")
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/__spec-cover/flush?test=4", nil))
	if rec.Code != http.StatusNotFound {
		t.Errorf("no GOCOVERDIR: %d, want 404", rec.Code)
	}
}
