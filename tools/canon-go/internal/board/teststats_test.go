package board

import (
	"bytes"
	"fmt"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Protects `canon-go test-stats` (t-fe6e), the per-release suite baseline the Dec 8 cost slide and t-0517/t-1941 read: full runs and their
// median minutes (an even count takes the mean of the middle two), the 10 slowest suites of the full runs, and flake % over (tree, label)
// pairs run twice or more, every number equal to a hand count of the seeded log.

func TestTestStats(t *testing.T) {
	home := t.TempDir()
	proj, other := "/p/one", "/p/two"
	run := func(ts, project, id, ver, scope, tree, secs string) string {
		return giEv(ts, "mac", project, "test.run", "evidence", map[string]string{"run_id": id, "trigger": "pre-commit", "version": ver,
			"scope": scope, "tree": tree, "seconds": secs, "suites": "0", "failed": "0", "exit": "0"})
	}
	suite := func(ts, project, id, label, secs, failed string) string {
		return giEv(ts, "mac", project, "test.suite", "evidence", map[string]string{"run_id": id, "label": label, "seconds": secs, "failed": failed})
	}
	at := func(m int) string { return fmt.Sprintf("2026-11-20T10:%02d:00.000Z", m) }
	var a []string
	// v0.1.0: four timed full runs (10, 15, 5, 8 min: even count, median 9), one full run with no seconds, one --only run
	a = append(a, run(at(1), proj, "r1", "0.1.0", "full", "T1", "600"),
		suite(at(1), proj, "r1", "s1", "100", "0"), suite(at(1), proj, "r1", "s2", "200", "1"), suite(at(1), proj, "r1", "s3", "50", "0"))
	a = append(a, run(at(2), proj, "r2", "0.1.0", "full", "T1", "900"),
		suite(at(2), proj, "r2", "s1", "120", "0"), suite(at(2), proj, "r2", "s2", "210", "0"), suite(at(2), proj, "r2", "s3", "60", "0"))
	a = append(a, run(at(3), proj, "r3", "0.1.0", "full", "T2", "300"),
		suite(at(3), proj, "r3", "s1", "80", "0"), suite(at(3), proj, "r3", "s4", "10", "1"))
	a = append(a, run(at(4), proj, "r4", "0.1.0", "full", "T2", "480"),
		suite(at(4), proj, "r4", "s1", "90", "0"), suite(at(4), proj, "r4", "s4", "12", "1")) // s4 fails twice on T2: not a flake
	a = append(a, run(at(5), proj, "r5", "0.1.0", "only", "T1", "30"), suite(at(5), proj, "r5", "s2", "30", "0")) // pairs; no full figures
	a = append(a, run(at(6), proj, "r6", "0.1.0", "full", "", ""), suite(at(6), proj, "r6", "s1", "999", "1"))    // no tree: never pairs
	a = append(a, run(at(6), proj, "r6b", "0.1.0", "only", "", "5"), suite(at(6), proj, "r6b", "s1", "5", "0"))   // with r6, ("", s1) has a fail and a pass: still never a pair
	// decoys: another project, another kind, a suite whose run is unknown, an unreadable line, and an event older than the window
	a = append(a, run(at(7), other, "x1", "0.1.0", "full", "T1", "60"), suite(at(7), other, "x1", "s2", "1", "1"),
		giEv(at(8), "mac", proj, "evidence.stamped", "evidence", map[string]string{"ticket": "t-aaaa", "name": "test-sh", "exit": "1", "seconds": "9"}),
		suite(at(9), proj, "nope", "s2", "5", "1"), "not json at all\n",
		run("2026-09-01T10:00:00.000Z", proj, "old", "0.1.0", "full", "T1", "60"))
	// v0.2.0, newer: one full run of 11 suites (seconds 1..11), so the top 10 drops the 1 s suite; no pair has 2 results: flake n/a
	b := []string{run("2026-11-21T10:00:00.000Z", proj, "r7", "0.2.0", "full", "T3", "120")}
	for i := 1; i <= 11; i++ {
		b = append(b, suite("2026-11-21T10:00:00.000Z", proj, "r7", fmt.Sprintf("q%02d", i), fmt.Sprint(i), "0"))
	}
	gcWrite(t, filepath.Join(home, "events", "2026-11-20.jsonl"), strings.Join(a[:len(a)-1], ""))
	gcWrite(t, filepath.Join(home, "events", "2026-09-01.jsonl"), a[len(a)-1])
	gcWrite(t, filepath.Join(home, "events", "2026-11-21.jsonl"), strings.Join(b, ""))

	rep := testStats(home, proj, 30, time.Date(2026, 11, 22, 0, 0, 0, 0, time.UTC))
	if len(rep.Versions) != 2 || rep.Versions[0].Version != "0.2.0" || rep.Versions[1].Version != "0.1.0" {
		t.Fatalf("versions, newest first: %+v", rep.Versions)
	}
	v1 := rep.Versions[1]
	if v1.FullRuns != 5 || v1.MedianMinutes == nil || *v1.MedianMinutes != 9 {
		t.Errorf("0.1.0 full runs %d (want 5: r1-r4, r6), median %v (want 9: 5, 8, 10, 15 min)", v1.FullRuns, v1.MedianMinutes)
	}
	got := fmt.Sprint(v1.Slowest)
	if want := "[{s2 205 2} {s1 100 5} {s3 55 2} {s4 11 2}]"; got != want {
		t.Errorf("0.1.0 slowest %s, want %s (full runs only; r5's 30 s s2 is an --only run)", got, want)
	}
	// pairs with a tree and 2+ results: s1@T1, s2@T1 (fail, pass, pass: flaky), s3@T1, s1@T2, s4@T2 (fail, fail: not flaky)
	if v1.PairedPairs != 5 || v1.FlakyPairs != 1 || v1.FlakePct == nil || *v1.FlakePct != 20 {
		pct := "n/a"
		if v1.FlakePct != nil {
			pct = fmt.Sprintf("%g%%", *v1.FlakePct)
		}
		t.Errorf("0.1.0 flake: %d of %d, %s (want 1 of 5, 20%%)", v1.FlakyPairs, v1.PairedPairs, pct)
	}
	v2 := rep.Versions[0]
	if v2.FullRuns != 1 || *v2.MedianMinutes != 2 || v2.FlakePct != nil || v2.PairedPairs != 0 {
		t.Errorf("0.2.0: %+v (want 1 full run, 2 min, flake n/a)", v2)
	}
	if len(v2.Slowest) != 10 || v2.Slowest[0].Label != "q11" || v2.Slowest[9].Label != "q02" {
		t.Errorf("0.2.0 slowest: %v (want the 10 slowest, q11 .. q02)", v2.Slowest)
	}

	var out bytes.Buffer
	tsText(rep, &out)
	for _, want := range []string{"0.2.0: 1 full run(s), median 2.0 min; flake n/a", "0.1.0: 5 full run(s), median 9.0 min; flake 20.0% (1 of 5 suite/tree pairs run twice or more)",
		"  slowest: 205s s2, 100s s1, 55s s3, 11s s4"} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("text report lacks %q:\n%s", want, out.String())
		}
	}
	if empty := testStats(t.TempDir(), proj, 30, time.Now()); len(empty.Versions) != 0 {
		t.Errorf("an empty log: %+v", empty.Versions)
	}
}
