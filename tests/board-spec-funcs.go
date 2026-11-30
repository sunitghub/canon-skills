//go:build ignore

// board-spec-funcs (t-d997): print every top-level Go function's line range, for the board spec map recorder.
//
//	go run tests/board-spec-funcs.go <module dir>
//
// One line per function: <path relative to the module dir> TAB <name> TAB <first line> TAB <last line>, from the `func` keyword
// to the closing brace. `go tool covdata func` names each function by a line inside this range; the recorder joins the two.
// Test files are skipped (the board never runs them). stdlib only: `go run` builds it outside any module.
package main

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: go run tests/board-spec-funcs.go <module dir>")
		os.Exit(2)
	}
	root := os.Args[1]
	fset := token.NewFileSet()
	err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !strings.HasSuffix(p, ".go") || strings.HasSuffix(p, "_test.go") {
			return nil
		}
		f, err := parser.ParseFile(fset, p, nil, parser.SkipObjectResolution)
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(root, p)
		for _, decl := range f.Decls {
			fd, ok := decl.(*ast.FuncDecl)
			if !ok || fd.Body == nil {
				continue
			}
			fmt.Printf("%s\t%s\t%d\t%d\n", filepath.ToSlash(rel), fd.Name.Name, fset.Position(fd.Pos()).Line, fset.Position(fd.End()).Line)
		}
		return nil
	})
	if err != nil {
		fmt.Fprintln(os.Stderr, "board-spec-funcs:", err)
		os.Exit(1)
	}
}
