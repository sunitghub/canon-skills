//go:build boardcover

package board

// t-d997: the board spec's map recorder. Only a board built with `-cover -covermode=atomic -tags boardcover` has this
// route (tests/run-board-spec.sh --record-map): after each spec test the recorder POSTs /__spec-cover/flush?test=<n>, and the
// board writes its coverage counters to $GOCOVERDIR/t<n>/, clears them, and clears every cache (specCaches), so a function behind
// a cache is credited to each test that needs it, not only the first. A release build has no route: the path gets what any unknown path gets.

import (
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime/coverage"
	"sync"
)

var specTestRe = regexp.MustCompile(`^(startup|[0-9]{1,6})$`)

func init() { specRoutes = registerSpecFlush }

func registerSpecFlush(mux *http.ServeMux) { mux.HandleFunc("/__spec-cover/flush", specFlush) }

// specCaches clears each package-level cache; TestSpecCoverCacheInventory ties this list to the package's vars.
func specCaches() {
	ticketCache.Range(func(k, _ any) bool { ticketCache.Delete(k); return true })
	finishDone.Range(func(k, _ any) bool { finishDone.Delete(k); return true })
	clear := func(mu *sync.Mutex, f func()) { mu.Lock(); f(); mu.Unlock() }
	clear(&finishMu, func() { finishCache = map[string]*finishAnswer{} })
	clear(&gitHeadMu, func() { gitHeadCache = map[string]gitHeadEntry{} })
	clear(&divergenceCacheMu, func() { divergenceCache = map[string]divergenceCacheEntry{} })
	clear(&mergeRunsMu, func() { statusCache = map[mergeKey]statusHit{} })
	clear(&v1SprintMu, func() { v1SprintCache = map[string][]map[string]any{} })
	clear(&skillsHealthMu, func() { skillsHealthCache = map[string]skillsHealthEntry{} })
	clear(&dayIdxMu, func() { dayIdx = map[string]*dayIndex{} })
	clear(&evidenceLast.Mutex, func() { evidenceLast.key = "" })
}

func specFlush(w http.ResponseWriter, r *http.Request) {
	name := r.URL.Query().Get("test")
	root := os.Getenv("GOCOVERDIR")
	if r.Method != http.MethodPost || !specTestRe.MatchString(name) || root == "" {
		http.NotFound(w, r)
		return
	}
	dir := filepath.Join(root, "t"+name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	for _, step := range []func(string) error{coverage.WriteMetaDir, coverage.WriteCountersDir} {
		if err := step(dir); err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
	}
	if err := coverage.ClearCounters(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	specCaches()
	w.WriteHeader(http.StatusNoContent)
}
