//go:build boardcover

package board

import (
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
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
	finishDone.Store("f", true)
	divergenceCache["d"] = divergenceCacheEntry{}
	v1SprintCache["v"] = nil
	skillsHealthCache["s"] = skillsHealthEntry{}
	dayIdx["i"] = &dayIndex{}
	if specRoutes == nil {
		t.Fatal("a boardcover build does not register the flush route (init)")
	}

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/__spec-cover/flush?test=3", nil))
	if rec.Code != http.StatusInternalServerError || !strings.Contains(rec.Body.String(), "meta-data") {
		t.Fatalf("flush in a test binary: %d %s, want 500 naming the missing meta-data", rec.Code, rec.Body)
	}
	if len(gitHeadCache) != 1 {
		t.Fatal("a failed flush cleared the caches")
	}
	specCaches()
	if n := len(gitHeadCache) + len(statusCache) + len(divergenceCache) + len(v1SprintCache) + len(skillsHealthCache) + len(dayIdx); n != 0 {
		t.Fatalf("caches not cleared: gitHead %d status %d divergence %d v1Sprint %d skillsHealth %d dayIdx %d", len(gitHeadCache),
			len(statusCache), len(divergenceCache), len(v1SprintCache), len(skillsHealthCache), len(dayIdx))
	}
	for name, m := range map[string]*sync.Map{"ticketCache": &ticketCache, "finishDone": &finishDone} {
		m.Range(func(k, _ any) bool { t.Errorf("%s not cleared: %v", name, k); return true })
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
	if ents, _ := os.ReadDir(dir); len(ents) != 1 || ents[0].Name() != "t3" {
		t.Errorf("a refused flush wrote under GOCOVERDIR: %v", ents)
	}
	t.Setenv("GOCOVERDIR", "")
	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/__spec-cover/flush?test=4", nil))
	if rec.Code != http.StatusNotFound {
		t.Errorf("no GOCOVERDIR: %d, want 404", rec.Code)
	}
}
