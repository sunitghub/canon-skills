// finish.go — t-607a: the board's view of the Finish step after a worktree ticket's Check & merge (tkt finish, t-e1a2).
package board

import (
	"strings"
	"sync"
	"time"
)

// finishDone remembers a ticket whose push and reset are both done, so the tickets poll stops running tkt for it. It is only an
// optimisation: a fresh process asks once more and gets the same answer.
var finishDone sync.Map

// finishAnswer is one `tkt finish <id> --check` answer (ok false: tkt failed, so no card).
type finishAnswer struct {
	ok, push, reset bool
	at              time.Time
	refreshing      bool
}

// t-4481: the check takes seconds per ticket (3.5 s on canon's tree), and the board polls /api/tickets every 8 s, so running it on
// every poll kept a request always open (the board spec's networkidle never came) and the poll at 10.8 s. Each answer is kept for
// finishTTL; past it the old answer is served while one background check replaces it. finish-push/finish-reset drop it (dropFinish).
var (
	finishTTL   = 60 * time.Second
	finishMu    sync.Mutex
	finishCache = map[string]*finishAnswer{} // root|id|merged -> the last answer
)

// finishSlots bounds the checks a poll runs at once for tickets with no answer yet.
const finishSlots = 4

func checkFinish(root, id string) finishAnswer {
	res := runTkt(root, []string{"finish", id, "--check"})
	ok, _ := res["ok"].(bool)
	if !ok {
		return finishAnswer{at: time.Now()}
	}
	out, _ := res["output"].(string)
	push, reset := parseFinishCheck(out)
	return finishAnswer{ok: true, push: push, reset: reset, at: time.Now()}
}

// refreshFinish replaces the stale answer old in the background. A failed check keeps old for another window; when old was dropped
// meanwhile (finish-push/reset), even for a newer answer, this one is from before the change and is not put back.
func refreshFinish(root, id, key string, old *finishAnswer) {
	a := checkFinish(root, id)
	finishMu.Lock()
	defer finishMu.Unlock()
	cur := finishCache[key]
	if cur != old {
		return
	}
	if !a.ok {
		cur.at, cur.refreshing = a.at, false
		return
	}
	finishCache[key] = &a
}

// dropFinish forgets every cached answer for one ticket of one project, after its push or reset.
func dropFinish(root, id string) {
	prefix := root + "|" + id + "|"
	finishMu.Lock()
	defer finishMu.Unlock()
	for k := range finishCache {
		if strings.HasPrefix(k, prefix) {
			delete(finishCache, k)
		}
	}
}

// annotateWorktreeFinish marks a ticket that tkt merge merged (merged, merged_into and merged_branch set), that was not sent to
// GitHub and whose Finish step was not dismissed: finish {into, branch, push_done, reset_done}. The two answers are tkt's, read from
// `tkt finish <id> --check` (one owner of the git logic) through finishCache; a card with both done gets nothing. Only such tickets
// start a process, and only when they have no answer yet (all at once, up to finishSlots) or a stale one (in the background).
func annotateWorktreeFinish(tickets []ticket, root string) {
	type item struct {
		t                     ticket
		id, key, into, branch string
	}
	var known, missing []item
	for _, t := range tickets {
		id, _ := t["id"].(string)
		merged, _ := t["merged"].(string)
		into, _ := t["merged_into"].(string)
		branch, _ := t["merged_branch"].(string)
		if id == "" || merged == "" || into == "" || branch == "" {
			continue
		}
		if d, _ := t["finish_dismissed"].(string); d != "" {
			continue
		}
		if r, _ := t["runs"].(string); r == "github" {
			continue
		}
		key := root + "|" + id + "|" + merged
		if _, done := finishDone.Load(key); done {
			continue
		}
		it := item{t, id, key, into, branch}
		finishMu.Lock()
		a := finishCache[key]
		if a != nil && !a.refreshing && time.Since(a.at) >= finishTTL {
			a.refreshing = true
			go refreshFinish(root, id, key, a)
		}
		finishMu.Unlock()
		if a == nil {
			missing = append(missing, it)
		} else {
			known = append(known, it)
		}
	}
	if len(missing) > 0 {
		var wg sync.WaitGroup
		slots := make(chan struct{}, finishSlots)
		for _, it := range missing {
			wg.Add(1)
			go func(it item) {
				defer wg.Done()
				slots <- struct{}{}
				a := checkFinish(root, it.id)
				<-slots
				finishMu.Lock()
				finishCache[it.key] = &a
				finishMu.Unlock()
			}(it)
		}
		wg.Wait()
		known = append(known, missing...)
	}
	for _, it := range known {
		finishMu.Lock()
		var a finishAnswer
		if p := finishCache[it.key]; p != nil {
			a = *p
		}
		finishMu.Unlock()
		if !a.ok {
			continue
		}
		if a.push && a.reset {
			finishDone.Store(it.key, true)
			continue
		}
		it.t["finish"] = map[string]any{"into": it.into, "branch": it.branch, "push_done": a.push, "reset_done": a.reset}
	}
}

// parseFinishCheck reads tkt finish --check's two lines: "finish: push: ..." is done when origin already has the branch,
// "finish: reset: ..." when the worktree needs nothing (at origin's tip, moved on to new work, or gone).
func parseFinishCheck(out string) (push, reset bool) {
	for _, line := range strings.Split(out, "\n") {
		switch {
		case strings.HasPrefix(line, "finish: push: "):
			push = strings.Contains(line, "already on origin")
		case strings.HasPrefix(line, "finish: reset: "):
			reset = strings.Contains(line, "nothing to reset")
		}
	}
	return
}
