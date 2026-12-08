package board

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// t-607a: protects the card's Finish step (GET /api/tickets' finish): shown for a ticket tkt merge merged while its push or its
// reset is still to do, read from `tkt finish <id> --check`; never once both are done, dismissed, sent to GitHub or not merged by tkt.
func TestAnnotateWorktreeFinish(t *testing.T) {
	dir := t.TempDir()
	stub := filepath.Join(dir, "tkt")
	// The stub prints what the case file says and records that it ran.
	script := "#!/bin/sh\necho ran >> \"" + dir + "/ran\"\ncat \"" + dir + "/answer\"\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TKT_BIN", stub)
	resetFinishCache(t)
	answer := func(s string) {
		t.Helper()
		finishMu.Lock() // t-4481: answers are cached for finishTTL; each case asks tkt afresh (finishDone stays: its own case below)
		finishCache = map[string]*finishAnswer{}
		finishMu.Unlock()
		if err := os.WriteFile(filepath.Join(dir, "answer"), []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	const (
		pushTodo  = "finish: push: git push origin main sends 2 commit(s) (as last fetched):\n  abc1234 x\n"
		pushDone  = "finish: push: main is already on origin\n"
		resetTodo = "finish: reset: /w is still on feat/x; tkt worktree-reset there starts the next ticket\n"
		resetDone = "finish: reset: /w is at origin's main or has moved on to new work; nothing to reset\n"
	)
	mark := func(root string, fields ticket) map[string]any {
		t.Helper()
		tk := ticket{"id": "t-aaaa", "status": "closed", "merged": "abc1234", "merged_into": "main", "merged_branch": "feat/x"}
		for k, v := range fields {
			if v == nil {
				delete(tk, k)
			} else {
				tk[k] = v
			}
		}
		annotateWorktreeFinish([]ticket{tk}, root)
		f, _ := tk["finish"].(map[string]any)
		return f
	}
	root := filepath.Join(dir, "p1")
	os.MkdirAll(root, 0o755)
	os.MkdirAll(filepath.Join(dir, "p2"), 0o755)
	answer(pushTodo + resetTodo)
	if f := mark(root, nil); f == nil || f["into"] != "main" || f["branch"] != "feat/x" || f["push_done"] != false || f["reset_done"] != false {
		t.Fatalf("nothing done: finish = %v", f)
	}
	answer(pushDone + resetTodo)
	if f := mark(root, nil); f == nil || f["push_done"] != true || f["reset_done"] != false {
		t.Fatalf("push done, reset to do: finish = %v", f)
	}
	for name, f := range map[string]ticket{
		"dismissed":      {"finish_dismissed": "2026-11-05T00:00:00Z"},
		"sent to GitHub": {"runs": "github"},
		"not merged":     {"merged": nil},
		"no merged_into": {"merged_into": nil},
		"no branch":      {"merged_branch": nil},
	} {
		os.Remove(filepath.Join(dir, "ran"))
		if m := mark(root, f); m != nil {
			t.Fatalf("%s ticket got finish %v", name, m)
		}
		if _, err := os.Stat(filepath.Join(dir, "ran")); err == nil {
			t.Fatalf("%s ticket started a tkt process", name)
		}
	}
	// Both done: no card, and the next poll asks no one.
	answer(pushDone + resetDone)
	if m := mark(root, nil); m != nil {
		t.Fatalf("push and reset done: finish = %v", m)
	}
	os.Remove(filepath.Join(dir, "ran"))
	answer(pushTodo + resetTodo)
	if m := mark(root, nil); m != nil {
		t.Fatalf("a finished ticket came back: %v", m)
	}
	if _, err := os.Stat(filepath.Join(dir, "ran")); err == nil {
		t.Fatal("a finished ticket started a tkt process again")
	}
	// A failing tkt shows no card rather than a wrong one.
	os.WriteFile(stub, []byte("#!/bin/sh\necho boom\nexit 1\n"), 0o755)
	if m := mark(filepath.Join(dir, "p2"), nil); m != nil {
		t.Fatalf("a failing tkt finish --check gave finish %v", m)
	}
}

// resetFinishCache empties the Finish caches, so a case's tkt answer is read afresh.
func resetFinishCache(t *testing.T) {
	t.Helper()
	finishMu.Lock()
	finishCache = map[string]*finishAnswer{}
	finishMu.Unlock()
	finishDone.Range(func(k, _ any) bool { finishDone.Delete(k); return true })
}

// finishStub installs a tkt stub that sleeps `sleep`, appends one line to <dir>/ran per call and prints <dir>/answer (exit 1 when
// <dir>/fail exists). It returns the dir, a setter for the answer and a counter of the calls so far.
func finishStub(t *testing.T, sleep string) (string, func(string), func() int) {
	t.Helper()
	resetFinishCache(t)
	t.Cleanup(func() { resetFinishCache(t) })
	dir := t.TempDir()
	stub := filepath.Join(dir, "tkt")
	// It reads its answer first and sleeps after, like a slow real check: a call in flight holds the answer from when it started.
	script := "#!/bin/sh\nout=$(cat \"" + dir + "/answer\" 2>/dev/null)\necho s >> \"" + dir + "/started\"\necho \"$*\" >> \"" + dir + "/argv\"\nsleep " + sleep + "\necho ran >> \"" + dir + "/ran\"\n[ -f \"" + dir + "/fail\" ] && { echo boom; exit 1; }\nprintf '%s\\n' \"$out\"\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("TKT_BIN", stub)
	answer := func(s string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, "answer"), []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	ran := func() int { b, _ := os.ReadFile(filepath.Join(dir, "ran")); return strings.Count(string(b), "ran\n") }
	return dir, answer, ran
}

const (
	finishPushTodo  = "finish: push: git push origin main sends 1 commit(s) (as last fetched):\n  abc1234 x\n"
	finishPushDone  = "finish: push: main is already on origin\n"
	finishResetTodo = "finish: reset: /w is still on feat/x; tkt worktree-reset there starts the next ticket\n"
)

func startedCount(dir string) int {
	b, _ := os.ReadFile(filepath.Join(dir, "started"))
	return strings.Count(string(b), "s\n")
}

func finishTicket(id string) ticket {
	return ticket{"id": id, "status": "closed", "merged": "abc1234", "merged_into": "main", "merged_branch": "feat/x"}
}

// annotateOne runs the tickets poll's Finish annotation for one ticket and returns its finish field and how long it took.
func annotateOne(root, id string) (map[string]any, time.Duration) {
	tk := finishTicket(id)
	start := time.Now()
	annotateWorktreeFinish([]ticket{tk}, root)
	f, _ := tk["finish"].(map[string]any)
	return f, time.Since(start)
}

// waitFinish polls cond for up to 5 s.
func waitFinish(t *testing.T, what string, cond func() bool) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
		if cond() {
			return
		}
	}
	t.Fatalf("timed out waiting for %s", what)
}

// ageFinish makes every cached answer older than finishTTL.
func ageFinish() {
	finishMu.Lock()
	defer finishMu.Unlock()
	for _, a := range finishCache {
		a.at = time.Now().Add(-finishTTL - time.Second)
	}
}

func finishIdle() bool {
	finishMu.Lock()
	defer finishMu.Unlock()
	for _, a := range finishCache {
		if a.refreshing {
			return false
		}
	}
	return true
}

// t-4481: protects GET /api/tickets' latency: within finishTTL the poll starts no tkt for a ticket it already asked about,
// so a slow `tkt finish --check` (3.5 s on canon's tree) no longer holds every 8 s poll open.
func TestFinishCachedWithinWindow(t *testing.T) {
	root := t.TempDir()
	dir, answer, ran := finishStub(t, "1")
	answer(finishPushTodo + finishResetTodo)
	if f, _ := annotateOne(root, "t-aaaa"); f == nil || f["push_done"] != false {
		t.Fatalf("first poll: finish = %v", f)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "argv")); string(b) != "finish t-aaaa --check\n" {
		t.Fatalf("tkt ran with %q; want \"finish t-aaaa --check\"", b)
	}
	f, took := annotateOne(root, "t-aaaa")
	if f == nil || f["push_done"] != false || f["reset_done"] != false {
		t.Fatalf("second poll: finish = %v", f)
	}
	if took >= 100*time.Millisecond {
		t.Fatalf("second poll took %v; want under 100 ms (no tkt)", took)
	}
	if n := ran(); n != 1 {
		t.Fatalf("tkt ran %d times in the window; want 1", n)
	}
}

// t-4481: protects the Finish card's freshness past the window without a slow poll: the stale answer is returned at once and one
// background check replaces it.
func TestFinishStaleServedThenRefreshed(t *testing.T) {
	root := t.TempDir()
	dir, answer, ran := finishStub(t, "1")
	answer(finishPushTodo + finishResetTodo)
	annotateOne(root, "t-aaaa")
	ageFinish()
	answer(finishPushDone + finishResetTodo)
	for i := 0; i < 3; i++ { // three polls while the refresh runs: each served the old answer at once, one refresh in all
		f, took := annotateOne(root, "t-aaaa")
		if f == nil || f["push_done"] != false {
			t.Fatalf("stale poll %d: finish = %v; want the previous answer", i, f)
		}
		if took >= 100*time.Millisecond {
			t.Fatalf("stale poll %d took %v; want under 100 ms", i, took)
		}
	}
	time.Sleep(300 * time.Millisecond) // a second refresh, if the polls above started one, has begun by now
	if n := startedCount(dir); n != 2 {
		t.Fatalf("tkt started %d times after 3 stale polls; want 2 (the first check and one refresh)", n)
	}
	waitFinish(t, "the background refresh", func() bool { return ran() == 2 && finishIdle() })
	if f, _ := annotateOne(root, "t-aaaa"); f == nil || f["push_done"] != true {
		t.Fatalf("after the refresh: finish = %v; want push_done true", f)
	}
	if n := ran(); n != 2 {
		t.Fatalf("tkt ran %d times; want 2 (one first check, exactly one background refresh)", n)
	}
}

// t-4481: protects the poll from a failing tkt: no card (as before), the previous answer kept on a failed refresh, and no
// re-run within the window either way.
func TestFinishFailedCheckCached(t *testing.T) {
	root := t.TempDir()
	dir, answer, ran := finishStub(t, "0")
	os.WriteFile(filepath.Join(dir, "fail"), nil, 0o644)
	for i := 0; i < 2; i++ {
		if f, _ := annotateOne(root, "t-aaaa"); f != nil {
			t.Fatalf("failing tkt, poll %d: finish = %v; want none", i, f)
		}
	}
	if n := ran(); n != 1 {
		t.Fatalf("failing tkt ran %d times in the window; want 1", n)
	}
	// A ticket with an answer keeps it when its refresh fails.
	os.Remove(filepath.Join(dir, "fail"))
	answer(finishPushTodo + finishResetTodo)
	if f, _ := annotateOne(root, "t-bbbb"); f == nil {
		t.Fatal("good answer: no finish")
	}
	os.WriteFile(filepath.Join(dir, "fail"), nil, 0o644)
	finishMu.Lock()
	finishCache[root+"|t-bbbb|abc1234"].at = time.Now().Add(-finishTTL - time.Second)
	finishMu.Unlock()
	annotateOne(root, "t-bbbb")
	waitFinish(t, "the failed refresh", func() bool { return ran() == 3 && finishIdle() })
	for i := 0; i < 2; i++ {
		if f, _ := annotateOne(root, "t-bbbb"); f == nil || f["push_done"] != false {
			t.Fatalf("after a failed refresh, poll %d: finish = %v; want the previous answer", i, f)
		}
	}
	if n := ran(); n != 3 {
		t.Fatalf("tkt ran %d times; want 3 (no re-run within the window after the failed refresh)", n)
	}
}

// t-4481: protects the first poll after a board start: tickets with no answer are checked at once, not one after another.
func TestFinishFirstChecksConcurrent(t *testing.T) {
	root := t.TempDir()
	_, answer, ran := finishStub(t, "1")
	answer(finishPushTodo + finishResetTodo)
	tks := []ticket{finishTicket("t-aaa1"), finishTicket("t-aaa2"), finishTicket("t-aaa3")}
	start := time.Now()
	annotateWorktreeFinish(tks, root)
	if took := time.Since(start); took >= 2*time.Second {
		t.Fatalf("3 first checks of 1 s took %v; want under 2 s", took)
	}
	for _, tk := range tks {
		if tk["finish"] == nil {
			t.Fatalf("%v got no finish", tk["id"])
		}
	}
	if n := ran(); n != 3 {
		t.Fatalf("tkt ran %d times; want 3", n)
	}
}

// t-4481: protects the Finish dialog's result: after POST .../github/finish-push or finish-reset the card's next poll asks tkt
// again instead of showing the cached step as still to do.
func TestFinishPushResetDropCache(t *testing.T) {
	setupTestProject(t)
	root, ok := effectiveRoot(httptest.NewRequest("GET", "http://127.0.0.1/api/tickets", nil))
	if !ok {
		t.Fatal("no effective root")
	}
	for _, action := range []string{"finish-push", "finish-reset"} {
		dir, answer, ran := finishStub(t, "0")
		answer(finishPushTodo + finishResetTodo)
		annotateOne(root, "t-ab12")
		annotateOne(root, "t-cd34")
		req := httptest.NewRequest("POST", "http://127.0.0.1/api/ticket/t-ab12/github/"+action, strings.NewReader("{}"))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		handle(rec, req)
		var out map[string]any
		_ = json.Unmarshal(rec.Body.Bytes(), &out)
		if rec.Code != 200 || out["ok"] != true {
			t.Fatalf("%s: %d %v", action, rec.Code, out)
		}
		afterRoute := ran()
		if b, _ := os.ReadFile(filepath.Join(dir, "argv")); !strings.HasSuffix(string(b), "finish t-ab12 --"+strings.TrimPrefix(action, "finish-")+" --yes\n") {
			t.Fatalf("%s: tkt ran with %q; want finish t-ab12 --%s --yes last", action, b, strings.TrimPrefix(action, "finish-"))
		}
		answer(finishPushDone + finishResetTodo)
		if f, _ := annotateOne(root, "t-ab12"); f == nil || f["push_done"] != true {
			t.Fatalf("%s: next poll finish = %v; want tkt asked again (push_done true)", action, f)
		}
		if ran() != afterRoute+1 {
			t.Fatalf("%s: the poll after the route ran tkt %d times; want 1", action, ran()-afterRoute)
		}
		if f, _ := annotateOne(root, "t-cd34"); f == nil || f["push_done"] != false {
			t.Fatalf("%s: another ticket lost its cached answer: %v", action, f)
		}
	}
}

// t-4481: protects the Finish dialog's result from a refresh already in flight: a background check that started before finish-push
// or finish-reset must not put its pre-change answer back once the next poll has asked tkt again.
func TestFinishRefreshInFlightDoesNotRestoreDropped(t *testing.T) {
	root := t.TempDir()
	dir, answer, ran := finishStub(t, "1")
	started := func() int { b, _ := os.ReadFile(filepath.Join(dir, "started")); return strings.Count(string(b), "s\n") }
	answer(finishPushTodo + finishResetTodo)
	annotateOne(root, "t-aaaa")
	ageFinish()
	annotateOne(root, "t-aaaa") // starts the 1 s background refresh
	waitFinish(t, "the refresh to read its answer", func() bool { return started() == 2 })
	dropFinish(root, "t-aaaa") // finish-push ran meanwhile
	// the next poll asked tkt again and stored a newer answer while the old refresh was still running
	finishMu.Lock()
	finishCache[root+"|t-aaaa|abc1234"] = &finishAnswer{ok: true, push: true, at: time.Now()}
	finishMu.Unlock()
	waitFinish(t, "the old refresh to end", func() bool { return ran() == 2 })
	time.Sleep(100 * time.Millisecond) // its write-back, if it would make one
	if f, _ := annotateOne(root, "t-aaaa"); f == nil || f["push_done"] != true {
		t.Fatalf("after the old refresh ended: finish = %v; want the newer push_done true kept", f)
	}
	if n := ran(); n != 2 {
		t.Fatalf("tkt ran %d times; want 2 (the poll after the old refresh used the newer answer)", n)
	}
}

// t-4481: protects the first poll with more merged tickets than finishSlots: every one gets its answer (a slot never released would
// hold the poll, and the board page with it, forever).
func TestFinishManyFirstChecksAllAnswered(t *testing.T) {
	root := t.TempDir()
	_, answer, ran := finishStub(t, "0")
	answer(finishPushTodo + finishResetTodo)
	var tks []ticket
	for _, id := range []string{"t-bbb1", "t-bbb2", "t-bbb3", "t-bbb4", "t-bbb5", "t-bbb6"} {
		tks = append(tks, finishTicket(id))
	}
	done := make(chan struct{})
	go func() { annotateWorktreeFinish(tks, root); close(done) }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("6 first checks did not finish in 5 s: a check slot was not released")
	}
	for _, tk := range tks {
		if tk["finish"] == nil {
			t.Fatalf("%v got no finish", tk["id"])
		}
	}
	if n := ran(); n != 6 {
		t.Fatalf("tkt ran %d times; want 6", n)
	}
}
