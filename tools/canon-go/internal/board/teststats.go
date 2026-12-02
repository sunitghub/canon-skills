package board

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"canon/internal/common"
	"canon/internal/events"
)

// canon-go test-stats (t-fe6e): how long the test suite takes and how often a suite flakes, per release, from the test.run and test.suite
// events evidence.sh writes for the current project. Read-only and local. A flake is a (tree, label) pair with both a failed and a
// passing result: the same code, two answers. A run with no tree (an in-place run beside unstaged or untracked changes) never pairs.
// Lines the events package cannot read are skipped by its one reader (events.EachIn).

const tsDefaultDays = 30

var tsNow = time.Now // the CLI's clock; a test sets it so a seeded log stays inside the window

type tsSuite struct {
	Label         string  `json:"label"`
	MedianSeconds float64 `json:"median_seconds"`
	Runs          int     `json:"runs"`
}

type tsVersion struct {
	Version       string    `json:"version"`
	FullRuns      int       `json:"full_runs"`
	MedianMinutes *float64  `json:"median_minutes"` // nil when no full run carries its seconds
	Slowest       []tsSuite `json:"slowest"`        // the 10 slowest suites of the full runs, by median seconds
	FlakyPairs    int       `json:"flaky_pairs"`
	PairedPairs   int       `json:"paired_pairs"` // (tree, label) pairs with a tree and 2 or more results
	FlakePct      *float64  `json:"flake_pct"`    // nil (n/a) when no pair has 2 or more results
}

type tsReport struct {
	Days     int         `json:"days"`
	Window   string      `json:"window"`
	Project  string      `json:"project"`
	Versions []tsVersion `json:"versions"`
}

type tsRun struct {
	version, scope, tree string
	seconds              float64
	hasSeconds           bool
}

type tsResult struct {
	runID, label string
	seconds      float64
	failed       bool
}

// tsMedian is the middle value, or the mean of the two middle values of an even count; xs is sorted in place.
func tsMedian(xs []float64) float64 {
	sort.Float64s(xs)
	n := len(xs)
	if n%2 == 1 {
		return xs[n/2]
	}
	return (xs[n/2-1] + xs[n/2]) / 2
}

func testStats(home, project string, days int, now time.Time) tsReport {
	cutoff := now.UTC().Add(-time.Duration(days) * 24 * time.Hour)
	rep := tsReport{Days: days, Window: cutoff.Format("2006-01-02") + " to " + now.UTC().Format("2006-01-02"),
		Project: gcClean(project, 200), Versions: []tsVersion{}}
	runs := map[string]tsRun{}
	var results []tsResult
	last := map[string]time.Time{} // version -> its newest run, so the newest release prints first
	for _, f := range events.DayFiles(home) {
		_ = events.EachIn(f, func(e events.Event) {
			if e.TS.Before(cutoff) || (e.Kind != "test.run" && e.Kind != "test.suite") || !common.SamePath(resolvedOrAbs(e.Project), project) {
				return
			}
			d := e.Data
			if e.Kind == "test.run" {
				r := tsRun{version: gcClean(d["version"], 32), scope: d["scope"], tree: d["tree"]}
				if s, err := strconv.ParseFloat(d["seconds"], 64); err == nil && s >= 0 && s < giMaxMinutes {
					r.seconds, r.hasSeconds = s, true
				}
				runs[d["run_id"]] = r
				if e.TS.After(last[r.version]) {
					last[r.version] = e.TS
				}
				return
			}
			s, err := strconv.ParseFloat(d["seconds"], 64)
			if err != nil || s < 0 || s >= giMaxMinutes {
				s = 0
			}
			results = append(results, tsResult{runID: d["run_id"], label: gcClean(d["label"], 160), seconds: s, failed: d["failed"] == "1"})
		})
	}
	type pair struct{ tree, label string }
	type acc struct {
		minutes []float64
		full    int
		suite   map[string][]float64
		seen    map[pair][2]int // failed, passed counts
	}
	byVer := map[string]*acc{}
	get := func(v string) *acc {
		if byVer[v] == nil {
			byVer[v] = &acc{suite: map[string][]float64{}, seen: map[pair][2]int{}}
		}
		return byVer[v]
	}
	for _, r := range runs {
		a := get(r.version)
		if r.scope == "full" {
			a.full++
			if r.hasSeconds {
				a.minutes = append(a.minutes, r.seconds/60)
			}
		}
	}
	for _, x := range results {
		r, ok := runs[x.runID]
		if !ok {
			continue // a suite whose run line is outside the window or unreadable
		}
		a := get(r.version)
		if r.scope == "full" {
			a.suite[x.label] = append(a.suite[x.label], x.seconds)
		}
		if r.tree == "" {
			continue
		}
		k := pair{r.tree, x.label}
		c := a.seen[k]
		if x.failed {
			c[0]++
		} else {
			c[1]++
		}
		a.seen[k] = c
	}
	for v, a := range byVer {
		tv := tsVersion{Version: v, FullRuns: a.full, Slowest: []tsSuite{}}
		if len(a.minutes) > 0 {
			m := tsMedian(a.minutes)
			tv.MedianMinutes = &m
		}
		for label, xs := range a.suite {
			tv.Slowest = append(tv.Slowest, tsSuite{Label: label, Runs: len(xs), MedianSeconds: tsMedian(xs)})
		}
		sort.Slice(tv.Slowest, func(i, j int) bool {
			if tv.Slowest[i].MedianSeconds != tv.Slowest[j].MedianSeconds {
				return tv.Slowest[i].MedianSeconds > tv.Slowest[j].MedianSeconds
			}
			return tv.Slowest[i].Label < tv.Slowest[j].Label
		})
		if len(tv.Slowest) > 10 {
			tv.Slowest = tv.Slowest[:10]
		}
		for _, c := range a.seen {
			if c[0]+c[1] < 2 {
				continue
			}
			tv.PairedPairs++
			if c[0] > 0 && c[1] > 0 {
				tv.FlakyPairs++
			}
		}
		if tv.PairedPairs > 0 {
			p := 100 * float64(tv.FlakyPairs) / float64(tv.PairedPairs)
			tv.FlakePct = &p
		}
		rep.Versions = append(rep.Versions, tv)
	}
	sort.Slice(rep.Versions, func(i, j int) bool {
		a, b := last[rep.Versions[i].Version], last[rep.Versions[j].Version]
		if !a.Equal(b) {
			return a.After(b)
		}
		return rep.Versions[i].Version < rep.Versions[j].Version
	})
	return rep
}

func tsText(r tsReport, w io.Writer) {
	fmt.Fprintf(w, "test-stats: %s, %s (test.run and test.suite events from evidence.sh)\n", r.Project, r.Window)
	if len(r.Versions) == 0 {
		fmt.Fprintln(w, "  no test runs recorded in this window")
		return
	}
	for _, v := range r.Versions {
		name := v.Version
		if name == "" {
			name = "(no version)"
		}
		med := "n/a"
		if v.MedianMinutes != nil {
			med = fmt.Sprintf("%.1f min", *v.MedianMinutes)
		}
		flake := "n/a"
		if v.FlakePct != nil {
			flake = fmt.Sprintf("%.1f%% (%d of %d suite/tree pairs run twice or more)", *v.FlakePct, v.FlakyPairs, v.PairedPairs)
		}
		fmt.Fprintf(w, "%s: %d full run(s), median %s; flake %s\n", name, v.FullRuns, med, flake)
		if len(v.Slowest) > 0 {
			parts := make([]string, 0, len(v.Slowest))
			for _, s := range v.Slowest {
				parts = append(parts, fmt.Sprintf("%gs %s", s.MedianSeconds, s.Label))
			}
			fmt.Fprintf(w, "  slowest: %s\n", strings.Join(parts, ", "))
		}
	}
}

func testStatsCLI(args []string, stdout, stderr io.Writer) int {
	days, asJSON := tsDefaultDays, false
	usage := "usage: canon-go test-stats [--days N] [--json]"
	for i := 0; i < len(args); i++ {
		switch a := args[i]; {
		case a == "--json":
			asJSON = true
		case a == "--days" && i+1 < len(args):
			n, err := strconv.Atoi(args[i+1])
			if err != nil || n < 1 || n > 3650 {
				fmt.Fprintln(stderr, usage)
				return 2
			}
			days = n
			i++
		default:
			fmt.Fprintln(stderr, usage)
			return 2
		}
	}
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(stderr, "test-stats: cannot read the working directory:", err)
		return 1
	}
	top, _, err := gitOutIn(cwd, 10*time.Second, "rev-parse", "--show-toplevel")
	if err != nil {
		fmt.Fprintln(stderr, "test-stats: not inside a git repository (run it from the project)")
		return 1
	}
	project := resolvedOrAbs(filepath.Clean(strings.TrimSpace(top)))
	home := events.Home()
	if _, err := os.Stat(home); err != nil && !os.IsNotExist(err) {
		fmt.Fprintln(stderr, "test-stats: cannot read the canon home:", err)
		return 1
	}
	rep := testStats(home, project, days, tsNow())
	if asJSON {
		b, err := json.Marshal(rep)
		if err != nil {
			fmt.Fprintln(stderr, "test-stats: cannot write the report:", err)
			return 1
		}
		fmt.Fprintln(stdout, string(b))
		return 0
	}
	tsText(rep, stdout)
	return 0
}
