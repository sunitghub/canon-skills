package board

import (
	"fmt"
	"io"
	"os/exec"
	"regexp"
	"strings"
)

// canon-go gate-findings (t-7f89): one record per class-tagged finding of one gate report, for `sprint gate-done` to write as a
// gate.finding event. It reads findings with finding-classes' own parser. The report is untrusted: only a table slug (else `unknown`), a
// path git tracks, digits and a fixed word are printed, never the finding's text.

// the saved callers list has a row per file for each too-common name, so a large change passes the report limit
const gfMaxList = 8 << 20

var gfRefRe = regexp.MustCompile(`([A-Za-z0-9_.@+/-]+):([0-9]{1,8})`)

// gfListed says whether the saved callers list (name, kind, path, line; line 0 = a too-common name) had the finding's place: line, file,
// common or no; "" when the list is missing or incomplete, or the finding names no file.
func gfListed(tsv []string, file, line string) string {
	if file == "" || tsv == nil || (len(tsv) > 0 && strings.HasPrefix(tsv[0], "# incomplete")) {
		return ""
	}
	res := "no"
	for _, row := range tsv {
		f := strings.Split(row, "\t")
		if len(f) != 4 || f[2] != file {
			continue
		}
		switch {
		case f[3] == line:
			return "line"
		case f[3] != "0":
			res = "file"
		case res == "no":
			res = "common"
		}
	}
	return res
}

func gateFindingsCLI(args []string, stdout, stderr io.Writer) int {
	const usage = "usage: canon-go gate-findings --report <file> --role reviewer|evaluator --table <file> --root <dir> [--callers <tsv>] [--seen <tsv>]"
	opt := map[string]string{}
	for i := 0; i < len(args); i += 2 {
		if i+1 >= len(args) || !strings.HasPrefix(args[i], "--") {
			fmt.Fprintln(stderr, usage)
			return 2
		}
		opt[args[i][2:]] = args[i+1]
	}
	if opt["report"] == "" || opt["table"] == "" || opt["root"] == "" || (opt["role"] != "reviewer" && opt["role"] != "evaluator") {
		fmt.Fprintln(stderr, usage)
		return 2
	}
	slugs, err := fcLoadTable(opt["table"])
	if err != nil {
		fmt.Fprintln(stderr, "gate-findings:", err)
		return 1
	}
	report, why := gcoRead(opt["report"])
	if why != "" || report == nil {
		fmt.Fprintln(stderr, "gate-findings: the report cannot be read", why)
		return 1
	}
	out, err := exec.Command("git", "-C", opt["root"], "ls-files", "-z").Output()
	if err != nil {
		fmt.Fprintln(stderr, "gate-findings: git ls-files:", err)
		return 1
	}
	tracked := map[string]bool{}
	for _, p := range strings.Split(string(out), "\x00") {
		tracked[p] = true
	}
	list := func(name, field string) []string {
		if opt[name] == "" {
			return nil
		}
		ls, why := gcoReadMax(opt[name], gfMaxList)
		if why != "" {
			fmt.Fprintf(stderr, "gate-findings: the %s list was not read, so %s is left out: %s\n", name, field, why)
		}
		return ls
	}
	tsv, seen := list("callers", "listed"), list("seen", "seen")
	for _, body := range fcFindingLines(report, opt["role"] == "reviewer") {
		tag := fcTagRe.FindStringSubmatch(body)
		if tag == nil {
			continue
		}
		slug, file, line := tag[1], "", ""
		if !slugs[slug] {
			slug = "unknown"
		}
		for _, m := range gfRefRe.FindAllStringSubmatch(body, -1) {
			if tracked[m[1]] {
				file, line = m[1], m[2]
				break
			}
		}
		fmt.Fprintf(stdout, "%s\x1f%s\x1f%s\x1f%s", slug, file, line, gfListed(tsv, file, line))
		if opt["seen"] != "" { // t-ec73: a fifth field only when asked, so a caller without it reads four
			fmt.Fprintf(stdout, "\x1f%s", gfListed(seen, file, line))
		}
		fmt.Fprintln(stdout)
	}
	return 0
}
