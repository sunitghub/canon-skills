//go:build !boardcover

package board

import (
	"go/ast"
	"go/parser"
	"go/token"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// t-d997: a release build (no boardcover tag) has no flush route: specRoutes stays nil and the path gets what any unknown path gets.
func TestNoSpecCover(t *testing.T) {
	if specRoutes != nil {
		t.Fatal("specRoutes is set in a build without the boardcover tag")
	}
	for _, m := range []string{http.MethodPost, http.MethodGet} {
		rec, other := httptest.NewRecorder(), httptest.NewRecorder()
		handle(rec, httptest.NewRequest(m, "http://127.0.0.1/__spec-cover/flush?test=1", nil))
		handle(other, httptest.NewRequest(m, "http://127.0.0.1/__no-such-route?test=1", nil))
		if rec.Code != other.Code || rec.Code == http.StatusNoContent {
			t.Fatalf("%s /__spec-cover/flush: %d, want what any unknown path gets (%d)", m, rec.Code, other.Code)
		}
	}
}

// specNotCaches names each package-level map, sync.Map or sync.Once var the recorder's flush leaves alone, and why. Every other one
// must be cleared in specflush.go's specCaches, or a function behind it is credited only to the first spec test that warms it.
var specNotCaches = map[string]string{
	// read-only tables, never written after init
	"v1Responses": "table", "v1Streams": "table", "capUnits": "table", "fcStepText": "table", "gcFailOutcomes": "table",
	"logbookFiles": "table", "liveDocNames": "table", "liveTicketNames": "table", "liveTicketStatuses": "table",
	"docNameOverrides": "table", "knownAliases": "table", "recentKinds": "table", "skillBools": "table",
	"skillEfforts": "table", "tsMainKey": "table", "v1TicketSource": "table", "v1TicketShape": "table",
	// state of running jobs, not a cache: clearing it would orphan a job a later test polls
	"headlessRuns": "job state", "mergeRuns": "job state", "mergeCmds": "job state", "statusInflight": "job state", "skillEvalRuns": "job state",
	// regexp memos read inside a function that runs on every call; the miss path calls only the regexp package
	"headingLineRes": "regexp memo", "tsMetaRe": "regexp memo",
	"evidenceTypes": "constant table", "evidenceRuns": "checks in flight, removed when each ends",
}

func TestSpecCoverCacheInventory(t *testing.T) {
	src, err := os.ReadFile("specflush.go")
	if err != nil {
		t.Fatal(err)
	}
	body := string(src)
	files, _ := filepath.Glob("*.go")
	fset := token.NewFileSet()
	seen := map[string]bool{}
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") || f == "specflush.go" {
			continue
		}
		af, err := parser.ParseFile(fset, f, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		for _, d := range af.Decls {
			g, ok := d.(*ast.GenDecl)
			if !ok || g.Tok != token.VAR {
				continue
			}
			for _, s := range g.Specs {
				vs := s.(*ast.ValueSpec)
				if !specCacheLike(vs) {
					continue
				}
				for _, n := range vs.Names {
					seen[n.Name] = true
					if _, ok := specNotCaches[n.Name]; ok {
						continue
					}
					if !regexp.MustCompile(`\b` + n.Name + `\b`).MatchString(body) {
						t.Errorf("%s: package-level %s is neither cleared in specflush.go's specCaches nor named in specNotCaches with a reason", f, n.Name)
					}
				}
			}
		}
	}
	for n := range specNotCaches {
		if !seen[n] {
			t.Errorf("specNotCaches names %s, which is no package-level map/sync var any more", n)
		}
	}
}

// specCacheLike: a var declared or initialised as a map, a sync.Map or a sync.Once.
func specCacheLike(vs *ast.ValueSpec) bool {
	isSync := func(e ast.Expr) bool {
		se, ok := e.(*ast.SelectorExpr)
		return ok && (se.Sel.Name == "Map" || se.Sel.Name == "Once") && fmtIdent(se.X) == "sync"
	}
	if vs.Type != nil {
		if _, ok := vs.Type.(*ast.MapType); ok || isSync(vs.Type) {
			return true
		}
	}
	for _, v := range vs.Values {
		if cl, ok := v.(*ast.CompositeLit); ok {
			if _, ok := cl.Type.(*ast.MapType); ok {
				return true
			}
		}
	}
	return false
}

func fmtIdent(e ast.Expr) string {
	if id, ok := e.(*ast.Ident); ok {
		return id.Name
	}
	return ""
}
