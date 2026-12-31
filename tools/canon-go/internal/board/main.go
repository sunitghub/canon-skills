package board

import (
	"bytes"
	"canon/internal/common"
	"canon/internal/events"
	"canon/internal/machine"
	"canon/internal/settings"
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"math"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"
)

var (
	frontmatterRe    = regexp.MustCompile(`(?s)^---\s*\n(.*?)\n---\s*\n`)
	fieldRe          = regexp.MustCompile(`(?m)^(\w+):\s*(.+)$`)
	headingRe        = regexp.MustCompile(`(?m)^#{1,6}\s+(.+)$`)
	modelMentionRe   = regexp.MustCompile(`(?i)\(model:\s*([^)]+)\)`)
	baseRefRe        = regexp.MustCompile(`^[A-Za-z0-9._/-]+$`) // also used for worktree branch names — same git-ref-name charset
	imageExts        = []string{".png", ".gif", ".jpg", ".jpeg", ".webp"}
	safeVisualName   = regexp.MustCompile(`^[A-Za-z0-9_.-]+$`)
	modelIDRe        = common.ModelIDRe // t-7e36; t-3425: one owner with the daemon (internal/common)
	projectRoot      string
	ticketsDir       string
	handoffFile      string
	appHTML          string
	cockpitHTML      string
	modelTiersPath   string
	sprintHeadless   string
	canonGateTmpl    string
	cockpitDaemonBin string
	cockpitSprintBin string
	boardPort        int    // t-03bd: the port this board serves on; the daemon it spawns sends session tokens only to a page from it
	toolsDir         string // t-f99b: canon tools dir (for the skills link target: <toolsDir>/../skills)
	headlessRuns     = map[string]map[string]any{}
	headlessRunsMu   sync.Mutex
	shellStartTime   = time.Now() // t-ade9: this server process's own start, for Cockpit Uptime
)

type docInfo struct {
	Name string `json:"name"`
	File string `json:"file"`
}

type ticket map[string]any

// version is the build id, stamped via -ldflags "-X main.version=<sha>" by
// scripts/build-zip.sh (short SHA of the last commit touching
// the board's sources, tools/src-key.sh). A plain `go build` leaves it "dev". t-99fa.
// t-5c20: `main.version` now carries the semantic version (repo-root VERSION);
// the SHA moved to `main.commit`. canonVersion() prefers the runtime VERSION
// file (present in a canon install) and falls back to the stamped value.
var version = "dev"

// commit is the build provenance short SHA, stamped via -X main.commit (t-5c20).
var commit = "dev"

// daemonKey is the daemon source key compiled into this binary (cmd/canon-go's -X main.daemonKey, t-bdb0): the daemon this
// board would start is itself, so a running daemon reporting another key is stale. "" in an unstamped `go build`.
var daemonKey string

// canonVersion returns the semantic version: the repo-root VERSION file
// (resolved relative to the canon tools dir, present in a real install), else
// the stamped `version`, else "dev".
func canonVersion() string {
	if toolsDir != "" {
		if b, err := os.ReadFile(filepath.Join(toolsDir, "..", "VERSION")); err == nil {
			if v := strings.TrimSpace(string(b)); v != "" {
				return v
			}
		}
	}
	return version
}

// startupBanner is the first line the board prints. It names the installed version (canonVersion reads the install's VERSION), never the
// unset build variable that a release build leaves at "dev" (t-dec4).
func startupBanner(addr string) string {
	return fmt.Sprintf("Canon Cockpit %s  listening on %s  (project: %s)", versionString(), addr, filepath.Base(projectRoot))
}

// versionString renders "<semver> (<sha>)" when a real commit is stamped.
func versionString() string { return common.VersionString(canonVersion(), commit) }

// daemonVersion returns the daemon's build id via `daemon --version`,
// or "" if the binary isn't resolved or can't report one. Best-effort — a
// stale daemon binary is otherwise invisible in the board UI (t-99fa).
func daemonVersion() string {
	if cockpitDaemonBin == "" {
		return ""
	}
	out, err := exec.Command(cockpitDaemonBin, "daemon", "--version").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

// specRoutes is set only in a `-tags boardcover` build (specflush.go, t-d997): the spec map recorder's flush route.
var specRoutes func(*http.ServeMux)

// Run is the board's entry point (`canon-go board`, or canon-go with no mode word, t-bdb0): args are the command-line
// arguments after the mode word; the result is the exit code. buildVersion, buildCommit and buildDaemonKey are the -X
// stamps cmd/canon-go carries.
func Run(buildVersion, buildCommit, buildDaemonKey string, args []string) int {
	version, commit, daemonKey = buildVersion, buildCommit, buildDaemonKey
	if len(args) > 0 {
		switch args[0] {
		case "help", "--help", "-h":
			usage()
			return 0
		case "version", "--version", "-v":
			fmt.Println(versionString())
			return 0
		}
	}
	if code, ok := runHelper(args, os.Stdin, os.Stdout, os.Stderr); ok {
		return code
	}

	wanted, err := portArg(args)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 2
	}
	port, ok := firstFreePort(wanted, portInUse)
	if !ok {
		fmt.Fprintf(os.Stderr, "canon-go: no free port from %d to %d\n", wanted, maxPort)
		return 1
	}
	boardPort = port

	cwd := common.Getwd()
	// t-b2ff: a system folder, a drive root or the home folder is not a project: say so and start nothing.
	home, _ := os.UserHomeDir()
	folder := common.EnvOr("SPRINT_CHECK_ROOT", cwd)
	if why := common.NotAProject(folder); why != "" {
		abs, _ := filepath.Abs(folder)
		for _, line := range common.NotAProjectMessage("canon", abs, why, home, runtime.GOOS) {
			fmt.Fprintln(os.Stderr, line)
		}
		return 1
	}
	projectRoot = findProjectRoot(common.EnvOr("SPRINT_CHECK_ROOT", cwd))
	exe, _ := os.Executable()
	toolsDir = installToolsDir(exe)
	appHTML = resolveAppHTML(toolsDir, projectRoot, cwd)
	cockpitHTML = filepath.Join(filepath.Dir(appHTML), "cockpit.html")
	modelTiersPath = filepath.Join(filepath.Dir(appHTML), "model-tiers.json")
	sprintHeadless = resolveSprintHeadless(toolsDir, projectRoot, cwd)
	canonGateTmpl = resolveCanonGateTemplate(toolsDir, projectRoot, cwd)
	cockpitDaemonBin = resolveCockpitDaemon()
	// Passes through an explicit COCKPIT_SPRINT_BIN override (e.g. a test
	// stub); otherwise empty, so the daemon's own default ("claude", t-842b)
	// applies — never the bash sprint CLI, which doesn't understand claude's
	// --settings flag (t-7bdd).
	cockpitSprintBin = os.Getenv("COCKPIT_SPRINT_BIN")
	ticketsDir = filepath.Join(projectRoot, ".tickets")
	handoffFile = filepath.Join(projectRoot, "HANDOFF.md")

	// t-84b7: the handshake's port and per-user key, fixed before the first request. No key: proofs are "" and the app refuses.
	listenPort = port
	if k, err := loadBoardKey(boardKeyDir()); err != nil {
		fmt.Fprintf(os.Stderr, "canon: no board key, so the desktop app cannot confirm this board: %v\n", err)
	} else {
		boardKey = k
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", handle)
	if specRoutes != nil {
		specRoutes(mux)
	}

	addr := fmt.Sprintf("127.0.0.1:%d", port)
	// t-68ae: refuse connections another OS user opened (Linux), on every route.
	server := &http.Server{Addr: addr, Handler: common.RequireSamePeer(mux), ConnContext: common.PeerConnContext, ReadHeaderTimeout: 10 * time.Second} // t-9a2b: gosec G112
	if w := common.PeerCheckWarning(); w != "" {
		fmt.Fprintln(os.Stderr, w)
	}
	url := fmt.Sprintf("http://127.0.0.1:%d", port)
	// t-6693: banner uses addr (no scheme — see server.py's mirror comment) and
	// is labeled "Canon Cockpit" not "sprint-check" — post-t-4700 every
	// supported launcher funnels into the one shared instance; there's no
	// standalone board mode left. url is still used below for the browser-open.
	fmt.Fprintln(os.Stderr, startupBanner(addr))
	go noteMachineSeen(events.Home()) // t-c542: observer-only, never delays the start
	fmt.Fprintf(os.Stderr, "tickets: %s\n", ticketsDir)

	if os.Getenv("SPRINT_CHECK_NO_BROWSER") != "1" {
		go func() {
			time.Sleep(400 * time.Millisecond)
			openBrowser(url)
		}()
	}

	// t-ada9: a merge job leads its own session, so a Ctrl-C to this terminal no longer reaches it: end the jobs here.
	sigc := make(chan os.Signal, 1)
	signal.Notify(sigc, os.Interrupt, syscall.SIGTERM)
	go exitOnSignal(sigc, os.Exit)

	if err := server.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func usage() {
	fmt.Println(`canon-go — canon's board server and Cockpit daemon (one program; the first word picks the mode)

Usage:
  canon-go [board]          Open the dashboard for the current project
  canon-go [board] <port>   Open the dashboard on a specific port
  canon-go daemon [-addr <loopback host:port>]   Run the Cockpit daemon (the board starts it)
  canon-go [board|daemon] --version              Print the build
  canon-go --help           Show this help

Helpers (used by canon's shell tools; see helpers.go):
  headless-json, headless-usage, json-strings <file>, skill-check <skill-dir>,
  settings <status|add|remove> <settings.json> <allow|deny|additionalDirectories> <rule>...
  event <kind> --project <dir> --source <name> [--actor user|agent|system] key=value...
  log verify | seal        the activity log's day seals (canon log)
  github on | off | status [<dir>]   restricted GitHub access for the project's Cockpit claude sessions (canon github)
  transcript-report <agent-transcript.jsonl> <first-line-prefix>
  transcript-usage <agent-transcript.jsonl>   a gate's tokens, tool uses and duration_ms, tab-separated (t-2f0b)
  transcript-model <agent-transcript.jsonl>   the full Claude model id a gate ran on (t-9cc4)
  copilot-report [--second] [--record] [--from N] [--to N] <copilot-home> <agent> <ticket> <protocol-file> <first-line-prefix>
  token-spend --project <root> [--worktree <path>]... [--last N] [--ticket <id> [--record]]   per-phase and per-gate token cost (t-0829)
  rule-audit --project <root> [--worktree <path>]... (--ticket <id> | --last N) [--record] [--skill <file>]   in-session rule misses (t-8bf0)
  integrity [--json] [--gate] [--online]
  gate-clusters [--days N] [--json]
  gate-insights [--days N] [--json]
  test-stats [--days N] [--json]
  gate-corpus [--json]
  gate-findings --report <file> --role reviewer|evaluator --table <file> --root <dir> [--callers <tsv>] [--seen <tsv>]
  finding-classes [--last N] [--json] [--start] [--table <file>]   finding classes that repeat across tickets (t-70f2)
  stage-model <step> <agent> <seed>   Admin's pick for one step and agent, as --model takes it (t-3425)
  session-rules check|list --seed <file> ...   the session rules before a sprint command (exit 3 refuses), and sprint rules (t-b098)
  stage-switch <stage> <agent> <seed> <plan.md>   same when the stage runs the previous stage's model, else switch (t-d48e)
  model-summary <agent> <seed>   the preset and the models the agent's run uses (t-2a21)
  user-tier <seed>         the Model tier as a pipeline tier (t-90c6)
  promoted-report [--json] [--since YYYY-MM-DD]   promoted lines, recurrence and the size table
  api schema [--json]      the /api/v1 and event schemas (t-0b89)
  sessions-table           a /api/v1/sessions body on stdin as canon's table (t-5b80)
  caps [--json] [--table <file>] <name|path> [path] | caps --list   a capped file's use (tools/caps.tsv)
  validate <ticket dir | artifact file>   the artifact schema's findings (t-c2de)
  door                     one-way or two-way from a git diff -U0 on stdin (t-7932)
  ticket-base --project <root> <id>   the commit the ticket's sprint started from (t-7a51)
  walk <ticket dir> [--at <node>] [--evidence <name,...>]   the next pipeline node, from pipeline.sh resolve --full on stdin (t-2bfe; --evidence: the ok logs, t-a4e8)
  close-step <ticket dir> ...              the next thing sprint close does (t-ca5c; pipeline on stdin, facts as --fact)
  machine [--json]         this machine's OS, chip, cores and RAM (no hostname)
  recent --project <root> [--n N] [--handoff <file>] | recent --strip   a project's recent stage events

The dashboard reads .tickets/, HANDOFF.md, and git history from the current
project. It starts a local Go HTTP server and opens the board in your default
browser.`)
}

func handle(w http.ResponseWriter, r *http.Request) {
	if !hostOK(r.Host) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	// t-9a49: no other site may frame the board (clickjacking its buttons). The CSP is added, never set, so the
	// preview's own sandbox CSP (also added) and this one are both enforced.
	w.Header().Set("X-Frame-Options", "SAMEORIGIN")
	w.Header().Add("Content-Security-Policy", "frame-ancestors 'self'")
	// t-dfa1: a page on another site cannot read a reply (no CORS), but a blind no-cors GET still runs the route's git and
	// tickets build in a loop. Refuse it before any work, for every /api route and method, in one place.
	if strings.HasPrefix(r.URL.Path, "/api/") && apiCrossSite(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if r.URL.Path == "/api/v1" || strings.HasPrefix(r.URL.Path, "/api/v1/") { // t-0b89: read only, whatever the method
		handleAPIv1(w, r)
		return
	}
	if r.Method == http.MethodGet {
		handleGet(w, r)
		return
	}
	if r.Method == http.MethodPost {
		handlePost(w, r)
		return
	}
	if r.Method == http.MethodDelete {
		handleDelete(w, r)
		return
	}
	if r.Method == http.MethodOptions {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
}

func handleDelete(w http.ResponseWriter, r *http.Request) {
	if !originOK(r.Header.Get("Origin")) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if m := apiProjectRe.FindStringSubmatch(r.URL.Path); m != nil {
		sendJSON(w, registryRemove(m[1]))
		return
	}
	http.NotFound(w, r)
}

func handleGet(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimRight(r.URL.Path, "/")
	if name, ok := strings.CutPrefix(path, "/static/"); ok {
		serveStatic(w, r, name)
		return
	}
	if strings.HasPrefix(path, loggingPrefix) && handleLoggingGet(w, r, path) { // t-1bd5
		return
	}
	switch path {
	case "", "/":
		// t-5716: a top-level visit lands on the Cockpit; its tab iframes, ?standalone=1 and
		// header-less clients (curl, tools) still get the board.
		q := r.URL.Query()
		if _, standalone := q["standalone"]; r.Header.Get("Sec-Fetch-Dest") == "document" && !standalone {
			loc := "/cockpit"
			if pid := q.Get("project"); pid != "" {
				loc += "#open=" + strings.ReplaceAll(url.QueryEscape(pid), "+", "%20")
			}
			http.Redirect(w, r, loc, http.StatusFound)
			return
		}
		serveFile(w, appHTML, "text/html; charset=utf-8")
	case "/cockpit", "/desktop": // t-ac13: /desktop is the same shell, laid out as the desktop app's window by desktop-shell.js
		if exists(cockpitHTML) {
			serveFile(w, cockpitHTML, "text/html; charset=utf-8")
		} else {
			serveFile(w, appHTML, "text/html; charset=utf-8")
		}
	case "/api/projects":
		sendJSON(w, projectsView())
	case "/api/admin/model-tiers":
		doc, retired := common.LoadModelTiersDropped(modelTiersUserFile(), modelTiersPath)
		delete(doc, "presets") // t-f5fa: canon's presets are read from the seed, never sent to be saved back into the person's file
		if retired > 0 {       // t-a324: this read left out Models API sources; Admin says so until a save writes the file without them
			doc[retiredSourcesKey] = retired
		}
		sendJSON(w, doc)
	case "/api/admin/copilot-models": // t-aba6: Copilot CLI's models (the last read, else the seed's fallback list)
		sendJSON(w, copilotModelsView())
	case "/api/admin/model-tiers/options": // t-aba6: each step picker's options per agent, from the validation rule (one owner)
		sendJSON(w, tierOptionsView())
	case "/api/settings": // t-dba0: the project's merged settings with the source of each
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendSettings(w, root)
	case "/api/themes":
		sendJSON(w, listThemes())
	case "/api/integrity": // t-2af0: read-only; ?refresh=1 re-checks the list against getcanon.dev
		sendJSON(w, checkIntegrity(defaultIntegrityDeps(filepath.Dir(toolsDir), r.URL.Query().Get("refresh") == "1")))
	case "/api/remote-agents": // t-761b: the Agents list's Cloud group; read-only, answers an empty 304 when nothing changed
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSONCond(w, r, map[string]any{"rows": remoteAgents(root)})
	case "/api/tickets":
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		tickets := loadTickets(root)
		// Annotate BEFORE dropping archived: the cached scan is keyed by ids, so an
		// ?all=1 request inside the TTL must not miss archived tickets.
		annotateBranchDivergence(tickets, root)
		annotateLiveDocs(tickets, root)
		annotateWorktreeMerge(tickets, root)  // t-2906
		annotateWorktreeFinish(tickets, root) // t-607a
		if !queryHasAll(r.URL.RawQuery) {
			filtered := make([]ticket, 0, len(tickets))
			for _, t := range tickets {
				if fmt.Sprint(t["status"]) != "archived" {
					filtered = append(filtered, t)
				}
			}
			tickets = filtered
		}
		sendJSONCond(w, r, tickets)
	case "/api/handoff":
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSONCond(w, r, loadHandoff(root))
	case "/api/logbook": // t-c6bb: HANDOFF.md and LEARNINGS.md text for the Logbook (logbook.go)
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, loadLogbook(root, r.URL.Query().Get("files")))
	case "/api/tags": // t-37e8: the starter tags and the project's own (tags.go)
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, tagsAnswer(root))
	case "/api/track-changes":
		root, errMsg, ok := trackChangesRoot(r)
		if !ok {
			if errMsg == "" {
				http.Error(w, "unknown project", http.StatusBadRequest)
			} else {
				sendJSONStatus(w, map[string]any{"ok": false, "error": errMsg}, http.StatusBadRequest)
			}
			return
		}
		sendJSON(w, trackChangesState(root))
	case "/api/first-snapshot":
		root, errMsg, ok := trackChangesRoot(r)
		if !ok {
			if errMsg == "" {
				http.Error(w, "unknown project", http.StatusBadRequest)
			} else {
				sendJSONStatus(w, map[string]any{"ok": false, "error": errMsg}, http.StatusBadRequest)
			}
			return
		}
		sendJSON(w, firstSnapshotPreview(root))
	case "/api/git":
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSONCond(w, r, loadGit(root))
	case "/api/why":
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, loadWhy(r.URL.Query().Get("file"), root))
	case "/api/project-stats":
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, projectStats(root))
	case "/api/browse-dirs":
		// t-1b88/t-340d: read-only dir listing for the Add-Project Browse picker.
		h := strings.ToLower(r.URL.Query().Get("hidden"))
		sendJSON(w, browseDirs(r.URL.Query().Get("path"), h == "1" || h == "true"))
	case "/api/cockpit":
		sendJSON(w, cockpitDiscover())
	case "/api/cockpit-changes": // t-5a4b
		id := r.URL.Query().Get("id")
		if !common.SessionIDRe.MatchString(id) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, cockpitChanges(root, id))
	case "/api/cockpit-status":
		st := cockpitStatus()
		if r.URL.Query().Get("format") == "text" {
			sendText(w, cockpitStatusText(st))
		} else {
			sendJSON(w, st)
		}
	case "/api/cockpit-interrupted":
		sendJSON(w, cockpitInterrupted())
	case "/api/skills-health": // t-6541: the Projects card's skill problems (skills.sh status --json)
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, skillsHealth(root))
	case "/api/version":
		sendJSON(w, map[string]any{"version": canonVersion(), "commit": commit, "daemon": daemonVersion(), "machine": machine.Get(), "machine_line": machine.Get().Line()})
	case "/api/ticket-machines":
		id := r.URL.Query().Get("ticket")
		if !machinesTicketRe.MatchString(id) {
			http.Error(w, "bad ticket id", http.StatusBadRequest)
			return
		}
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		root = resolvedOrAbs(root)
		sendJSON(w, map[string]any{"machines": ticketMachines(events.Home(), root, filepath.Join(ticketsDirForRoot(root), id, "evidence"), id)})
	case "/api/ticket-evidence", "/api/ticket-evidence-file": // t-bdba: read only; handle() has refused another site's page
		id := r.URL.Query().Get("ticket")
		if !machinesTicketRe.MatchString(id) {
			http.Error(w, "bad ticket id", http.StatusBadRequest)
			return
		}
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		root = resolvedOrAbs(root)
		switch {
		case path == "/api/ticket-evidence-file":
			serveEvidenceFile(w, root, id, r.URL.Query().Get("path"))
		case r.URL.Query().Get("check") == "1":
			sendJSON(w, evidenceCheck(root, id))
		default:
			sendJSON(w, evidenceAnswer(root, id))
		}
	case "/api/worktrees":
		wtTicket := r.URL.Query().Get("ticket")
		if !ticketCommitIDRe.MatchString(wtTicket) {
			wtTicket = ""
		}
		root, ok := effectiveRoot(r)
		if !ok {
			http.Error(w, "unknown project", http.StatusBadRequest)
			return
		}
		sendJSON(w, listWorktrees(wtTicket, root))
	default:
		if strings.HasPrefix(path, "/api/ticket-commit/") {
			tid := strings.TrimPrefix(path, "/api/ticket-commit/")
			if !ticketCommitIDRe.MatchString(tid) {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			root, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			sendJSON(w, ticketCommitPlan(tid, root))
			return
		}
		if screenshotPathRe.MatchString(path) {
			body, err := (rootLoc{dir: projectRoot, rel: strings.TrimPrefix(path, "/")}).read()
			if err != nil {
				http.Error(w, "not found", http.StatusNotFound)
				return
			}
			serveBytes(w, body, mime.TypeByExtension(filepath.Ext(path)))
			return
		}
		if m := apiCommitRe.FindStringSubmatch(path); m != nil {
			root, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			sendJSON(w, loadCommit(m[1], root))
			return
		}
		if m := apiDocRe.FindStringSubmatch(path); m != nil {
			root, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			doc := unescape(m[1])
			if hasDotDotSegment(doc) {
				http.Error(w, "bad doc path", http.StatusBadRequest)
				return
			}
			content, etag, dok := readDocWithEtag(doc, root)
			if !dok {
				http.NotFound(w, r)
				return
			}
			sendJSON(w, map[string]string{"content": content, "etag": etag})
			return
		}
		if m := apiTicketImageRe.FindStringSubmatch(path); m != nil {
			root, rok := effectiveRoot(r)
			if !rok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			ticketID, relpath := m[1], unescape(m[2])
			p, ok := safeTicketDocIn(ticketID+"/"+relpath, root, imageExts...)
			if !ok {
				http.NotFound(w, r)
				return
			}
			body, err := p.read()
			if err != nil {
				http.NotFound(w, r)
				return
			}
			serveBytes(w, body, mime.TypeByExtension(filepath.Ext(p.rel)))
			return
		}
		if m := apiTicketFeatureRe.FindStringSubmatch(path); m != nil {
			root, rok := effectiveRoot(r)
			if !rok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			ticketID, relpath := m[1], unescape(m[2])
			p, ok := safeTicketDocIn(ticketID+"/"+relpath, root, ".feature")
			if !ok {
				http.NotFound(w, r)
				return
			}
			data, err := p.read()
			if err != nil {
				http.NotFound(w, r)
				return
			}
			sendJSON(w, map[string]string{"content": string(data)})
			return
		}
		if path == "/api/pipeline" { // t-3a58: runs tools/pipeline.sh, so it has the cross-site refusal too
			handlePipelineGet(w, r)
			return
		}
		if path == "/api/pipeline/tier" { // t-1d4a: the same reader, for a tier with no project
			handlePipelineTierGet(w, r)
			return
		}
		if m := apiGitHubGetRe.FindStringSubmatch(path); m != nil || path == "/api/github/doctor" || path == "/api/github/intake" {
			// t-d271: these run git and gh, so a page on another site must not fire them blind.
			if !originOK(r.Header.Get("Origin")) || r.Header.Get("Sec-Fetch-Site") == "cross-site" {
				http.Error(w, "forbidden", http.StatusForbidden)
				return
			}
			groot, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			if path == "/api/github/doctor" {
				sendJSON(w, githubDoctor(groot))
				return
			}
			if path == "/api/github/intake" {
				sendJSON(w, githubIntake(groot))
				return
			}
			switch m[2] {
			case "send-preview", "send-body": // t-74e5: send-body is the same dry run without its network and push checks, so the issue paints first
				args := []string{"send-issue", m[1], "--dry-run"}
				if m[2] == "send-body" {
					args = append(args, "--body-only")
				}
				if r.URL.Query().Get("manual_after_merge") == "1" { // t-e790: a Manual ticket the person tests after the merge
					args = append(args, "--manual-after-merge")
				}
				if r.URL.Query().Get("plan_draft") == "1" { // t-9285: the plan goes unapproved; the cloud session checks it and asks
					args = append(args, "--plan-draft")
				}
				hint := ghVisibility.hint(groot)
				if hint != "" {
					args = append(args, "--visibility-hint", hint)
				}
				t0 := time.Now()
				res := runTktMax(groot, args, previewMax)
				if m[2] == "send-preview" {
					ghVisibility.learn(groot, fmt.Sprint(res["output"]))
				}
				part := "checks"
				if m[2] == "send-body" {
					part = "body"
				}
				emitEvent("github.previewed", groot, map[string]string{"ticket": m[1], "part": part,
					"ms": strconv.FormatInt(time.Since(t0).Milliseconds(), 10), "ok": strconv.FormatBool(res["ok"] == true), "hint": strconv.FormatBool(hint != "")})
				sendJSON(w, res)
			case "commit-push-preview": // t-32f9: the files and branch the Send panel's Commit and push offers
				sendJSON(w, runTktMax(groot, []string{"commit-push", m[1], "--dry-run"}, previewMax))
			case "merge":
				sendJSON(w, getMergeRunState(groot, m[1]))
			case "status":
				sendJSON(w, githubStatus(groot, m[1]))
			case "finish-check": // t-607a: the commits a push sends and what a reset does, as tkt finish --check prints them
				sendJSON(w, runTkt(groot, []string{"finish", m[1], "--check", "--fetch"}))
			default:
				pr, ok := prArg(r.URL.Query().Get("pr"))
				if !ok {
					http.Error(w, "bad request", http.StatusBadRequest)
					return
				}
				sendJSON(w, runTkt(groot, append([]string{"merge", m[1], "--check"}, pr...))) // t-2906: tkt merge picks the PR or the worktree branch
			}
			return
		}
		if m := apiHeadlessRunRe.FindStringSubmatch(path); m != nil {
			sendJSON(w, getHeadlessRunState(m[1]))
			return
		}
		// t-b9a7: Skill Eval (skilleval.go).
		if path == "/api/skill-eval/status" || path == "/api/skill-eval/report" || path == "/api/skill-eval/report.html" {
			root, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			raw := r.URL.Query().Get("skill_dir")
			switch path {
			case "/api/skill-eval/status":
				sendJSON(w, getSkillEvalState(root, raw))
			case "/api/skill-eval/report":
				sendJSON(w, getSkillEvalReport(root, raw))
			default:
				body := skillEvalReportBody(root, raw)
				if body == nil {
					http.NotFound(w, r)
					return
				}
				w.Header().Set("Content-Type", "text/html; charset=utf-8")
				// The report is generated from a user-picked skill's content: render it in an
				// opaque origin (sandbox without allow-same-origin) so it cannot reach this API.
				w.Header().Add("Content-Security-Policy", "sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:")
				w.Header().Set("X-Content-Type-Options", "nosniff")
				w.Header().Set("Content-Length", strconv.Itoa(len(body)))
				w.Write(body) // #nosec G705 -- the report is served under CSP sandbox without allow-same-origin (above), so it cannot reach this API
			}
			return
		}
		if m := apiWorktreeLockRe.FindStringSubmatch(path); m != nil {
			root, ok := effectiveRoot(r)
			if !ok {
				http.Error(w, "unknown project", http.StatusBadRequest)
				return
			}
			sendJSON(w, worktreeLockStatus(m[1], root))
			return
		}
		if m := apiCockpitDocsRe.FindStringSubmatch(path); m != nil {
			cwd := r.URL.Query().Get("cwd")
			if cwd == "" {
				http.Error(w, "cwd required", http.StatusBadRequest)
				return
			}
			docs, ok := cockpitDocs(m[1], cwd)
			if !ok {
				http.Error(w, "cwd not a registered worktree", http.StatusBadRequest)
				return
			}
			sendJSON(w, docs)
			return
		}
		http.NotFound(w, r)
	}
}

func handlePost(w http.ResponseWriter, r *http.Request) {
	if !originOK(r.Header.Get("Origin")) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if r.URL.Path == "/api/pipeline" { // t-3a58: Factory > Pipeline; reads its own body (size cap, strict fields) and is Origin-required
		handlePipelinePost(w, r)
		return
	}
	// t-f889: Open themes folder reads no body, before the shared parse (mirrors server.py: the two parsers disagree
	// on null, NaN and UTF-16 bodies). A JSON content type is still required (a cross-site page needs a preflight).
	if path := r.URL.Path; path == "/api/themes/open" {
		if strings.ToLower(strings.TrimSpace(strings.SplitN(r.Header.Get("Content-Type"), ";", 2)[0])) != "application/json" {
			sendJSONStatus(w, map[string]any{"ok": false, "error": "expected application/json"}, http.StatusUnsupportedMediaType)
			return
		}
		res := openThemesFolder()
		status := http.StatusOK
		if ok, _ := res["ok"].(bool); !ok {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	var payload map[string]any
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, postBodyMax)) // t-5fd2: stop reading at the cap, not after it
	var tooBig *http.MaxBytesError
	if errors.As(err, &tooBig) {
		sendJSONStatus(w, map[string]any{"ok": false, "error": "request body too large"}, http.StatusRequestEntityTooLarge)
		return
	}
	if err != nil || json.Unmarshal(body, &payload) != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	path := r.URL.Path
	// t-d538: git init targets an explicitly named folder — never the default by omission.
	// Handled before the shared ?project resolution so `default` (a standalone board naming
	// its own folder) isn't rejected as an unknown id. Mirrors server.py's do_POST order.
	if path == "/api/first-snapshot" { // t-a854: saves the folder's files after Turn on; same folder resolution as track-changes
		root, errMsg, ok := trackChangesRoot(r)
		if !ok {
			if errMsg == "" {
				http.Error(w, "unknown project", http.StatusBadRequest)
			} else {
				sendJSONStatus(w, map[string]any{"ok": false, "error": errMsg}, http.StatusBadRequest)
			}
			return
		}
		var ignore []string
		if list, isList := payload["ignore"].([]any); isList {
			for _, v := range list {
				if str, isStr := v.(string); isStr {
					ignore = append(ignore, str)
				}
			}
		}
		res := firstSnapshot(root, payload["confirm"], ignore)
		status := http.StatusOK
		if res["ok"] != true {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	if path == "/api/track-changes" {
		root, errMsg, ok := trackChangesRoot(r)
		if !ok {
			if errMsg == "" {
				http.Error(w, "unknown project", http.StatusBadRequest)
			} else {
				sendJSONStatus(w, map[string]any{"ok": false, "error": errMsg}, http.StatusBadRequest)
			}
			return
		}
		res := trackChanges(root, payload["confirm"])
		status := http.StatusOK
		if res["ok"] != true {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	// t-8485: project-scoped writes — resolve ?project once (400 on unknown id;
	// absent → process default). Resolved before any route (mirrors server.py's
	// do_POST ordering) so an unknown ?project 400s identically on both backends.
	// Passed to the editable-tab write fns below; /api/projects ignores it.
	eroot, erootOK := effectiveRoot(r)
	if !erootOK {
		http.Error(w, "unknown project", http.StatusBadRequest)
		return
	}
	if path == "/api/projects" {
		res := registryAdd(stringValue(payload, "path", ""), stringValue(payload, "description", ""))
		status := http.StatusOK
		if ok, _ := res["ok"].(bool); !ok {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	if path == "/api/settings" { // t-dba0: one key of the project's LOCAL settings file; the route cannot name a file or a key outside the schema
		if !agentOriginOK(r) {
			http.Error(w, "settings writes need a loopback Origin", http.StatusForbidden)
			return
		}
		writeSetting(w, r, eroot, payload)
		return
	}
	if handleLoggingPost(w, r, path, payload) { // t-1bd5: Admin > Logging
		return
	}
	if path == "/api/admin/model-tiers" {
		action := "save"
		if reset, _ := payload["reset"].(bool); reset && len(payload) == 1 {
			action = "reset"
		}
		res := auditTiers(r, action, func() map[string]any { return saveModelTiers(payload) })
		status := http.StatusOK
		if ok, _ := res["ok"].(bool); !ok {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	// t-d40b: retire (the alias and defaults move to the replacement, the old entry goes legacy) and Remove with a move.
	// t-d40b: Refresh fetches the saved sources and answers with a proposal (nothing is written); Apply writes the chosen part of it.
	// The request never carries a URL: sources come from the saved registry.
	// t-aba6: Read Copilot's models (a click): runs `copilot --acp` with fixed arguments and saves the list; the request carries nothing.
	if path == "/api/admin/copilot-models/read" {
		if !agentOriginOK(r) { // it starts a program: a loopback Origin is required, as for every route that does (t-d42a)
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		list, _ := savedCopilotModels(loadModelTiers())
		res := readAndSaveCopilotModels(r.Context())
		status := http.StatusOK
		switch ok, _ := res["ok"].(bool); {
		case res["busy"] == true:
			status = http.StatusConflict
		case !ok:
			status = http.StatusBadGateway
		default:
			ms, _ := res["models"].([]copilotModel)
			emitSetting(r, "copilot-models.read", fmt.Sprint(len(list.Models)), fmt.Sprint(len(ms)))
		}
		sendJSONStatus(w, res, status)
		return
	}
	if path == "/api/admin/model-tiers/refresh" {
		only := -1
		if f, ok := payload["index"].(float64); ok {
			only = int(f)
		}
		doc := loadModelTiers()
		res, st := refreshSources(doc, only, fetchOpts{})
		res["ok"], res["sources"] = true, st
		fresh := recordOnFresh(anySlice(doc["sources"]), st, time.Now())
		// t-4ab3: with neither file readable `fresh` is empty, and saving it would hide the seed once it is repaired
		if _, userErr := readRegistry(modelTiersUserFile()); userErr == nil || res["seed_error"] == nil {
			if saved := saveModelTiers(fresh); saved["ok"] == true {
				res["data"] = fresh // the registry now carries the check times
			}
		}
		sendJSON(w, res)
		return
	}
	if path == "/api/admin/model-tiers/apply" {
		adds, addErr := payloadObjects(payload, "add")
		retires, retireErr := payloadObjects(payload, "retire")
		prices, priceErr := payloadObjects(payload, "price")
		if err := cmp.Or(addErr, retireErr, priceErr); err != nil {
			sendJSONStatus(w, map[string]any{"ok": false, "error": err.Error()}, http.StatusBadRequest)
			return
		}
		var pairs [][2]string
		for _, m := range retires {
			pairs = append(pairs, [2]string{fmt.Sprint(m["old"]), fmt.Sprint(m["new"])})
		}
		seed, _ := seedModelTiers() // unreadable: the request's own values stand (Refresh reports it)
		var changed []priceChange
		res := auditTiers(r, "apply", func() map[string]any {
			return registryMove(func(doc map[string]any) (err error) {
				if changed, err = applyPrices(doc, prices); err != nil {
					return err
				}
				return applyProposal(doc, seed, adds, pairs)
			})
		})
		status := http.StatusOK
		if ok, _ := res["ok"].(bool); !ok {
			status = http.StatusBadRequest
		} else {
			for _, c := range changed { // t-8cdd: one event per applied price
				emitSetting(r, "model.price."+c.id, c.old, c.new)
			}
		}
		sendJSONStatus(w, res, status)
		return
	}
	if path == "/api/admin/model-tiers/retire" || path == "/api/admin/model-tiers/remove" {
		var res map[string]any
		if path == "/api/admin/model-tiers/retire" {
			res = auditTiers(r, "retire", func() map[string]any {
				return registryMove(func(doc map[string]any) error {
					return retireModel(doc, fmt.Sprint(payload["old"]), fmt.Sprint(payload["new"]))
				})
			})
		} else {
			moveTo, _ := payload["move_to"].(string)
			res = auditTiers(r, "remove", func() map[string]any {
				return registryMove(func(doc map[string]any) error {
					return removeModel(doc, fmt.Sprint(payload["id"]), moveTo)
				})
			})
		}
		status := http.StatusOK
		if ok, _ := res["ok"].(bool); !ok {
			status = http.StatusBadRequest
		}
		sendJSONStatus(w, res, status)
		return
	}
	if path == "/api/skills-refresh" { // t-6541: the Projects card's Refresh
		sendJSON(w, skillsRefresh(eroot))
		return
	}
	// t-7485: register the fixed `sprint` skill into the tab's project. eroot is
	// the registry-resolved root (unknown id already 400'd above); the skill name
	// t-7485/t-96c3: register a canon skill into the tab's project. eroot is the
	// registry-resolved root (unknown id already 400'd above); the skill comes
	// from the client but registerSkill validates it against a fixed allowlist.
	if path == "/api/register-skill" {
		skill := r.URL.Query().Get("skill")
		if skill == "" {
			skill = stringValue(payload, "skill", "sprint")
		}
		sendJSON(w, registerSkill(eroot, skill))
		return
	}
	if m := apiTicketStatusRe.FindStringSubmatch(path); m != nil {
		if handled, st, res := writeLiveTicket(m[1], "status", payload, eroot); handled { // t-8be2: a bound ticket's fields live in its worktree
			sendJSONStatus(w, res, st)
			return
		}
		status, ferr := statusField(payload)
		if ferr != nil {
			sendFieldErr(w, ferr)
			return
		}
		sendJSON(w, map[string]bool{"ok": writeStatus(m[1], status, eroot)})
		return
	}
	if m := apiTicketBodyRe.FindStringSubmatch(path); m != nil {
		if handled, st, res := writeLiveTicket(m[1], "body", payload, eroot); handled {
			sendJSONStatus(w, res, st)
			return
		}
		body, ferr := docField(payload, "body")
		if ferr != nil {
			sendFieldErr(w, ferr)
			return
		}
		sendJSON(w, map[string]bool{"ok": writeBody(m[1], body, eroot)})
		return
	}
	if m := apiTicketVisualRe.FindStringSubmatch(path); m != nil {
		sendJSON(w, writeVisual(m[1], stringValue(payload, "filename", ""), stringValue(payload, "data", ""), eroot))
		return
	}
	if m := apiScratchVisualRe.FindStringSubmatch(path); m != nil { // t-448b: images pasted into the desktop composer
		scratchVisualPost(w, m[1], m[2], payload, eroot)
		return
	}
	if path == "/api/tags" { // t-37e8: add one tag to the project's list
		tag, _ := payload["tag"].(string)
		if err := addProjectTag(eroot, tag); err != nil {
			sendTagError(w, err)
			return
		}
		sendJSON(w, tagsAnswer(eroot))
		return
	}
	if m := apiTicketTagsRe.FindStringSubmatch(path); m != nil { // t-37e8: replace a ticket's tags
		csv, ok := tagsPayload(payload["tags"])
		if !ok {
			sendTagError(w, fmt.Errorf("tags must be a list of text"))
			return
		}
		tags, err := normalizeTags(csv)
		if err != nil {
			sendTagError(w, err)
			return
		}
		if handled, st, res := writeLiveTicket(m[1], "tags", map[string]any{"tags": tags}, eroot); handled {
			sendJSONStatus(w, res, st)
			return
		}
		if !writeTags(m[1], tags, eroot) {
			sendJSONStatus(w, map[string]any{"ok": false, "error": "that ticket was not found"}, http.StatusNotFound)
			return
		}
		sendJSON(w, map[string]any{"ok": true, "tags": tags})
		return
	}
	if m := apiTicketManualRe.FindStringSubmatch(path); m != nil { // t-51c6: Manual; t-f38f: CI below it is the same write path
		if handled, st, res := writeLiveTicket(m[1], "manual", payload, eroot); handled {
			sendJSONStatus(w, res, st)
			return
		}
		sendJSON(w, map[string]bool{"ok": writeBoolField(m[1], "manual", boolValue(payload["manual"]), eroot)})
		return
	}
	if m := apiTicketCIRe.FindStringSubmatch(path); m != nil { // t-f38f: the ticket modal's CI switch: `ci: true` on, no line off (as board create; tkt ci on also commits the docs); the same write path
		if handled, st, res := writeLiveTicket(m[1], "ci", payload, eroot); handled {
			sendJSONStatus(w, res, st)
			return
		}
		sendJSON(w, map[string]bool{"ok": writeBoolField(m[1], "ci", boolValue(payload["ci"]), eroot)})
		return
	}
	if m := apiDocRe.FindStringSubmatch(path); m != nil {
		doc := unescape(m[1])
		if hasDotDotSegment(doc) {
			sendJSONStatus(w, map[string]any{"ok": false, "error": "bad doc path"}, http.StatusBadRequest)
			return
		}
		if handled, st, res := writeLiveDoc(doc, payload, eroot); handled { // t-26f9: a bound ticket's docs are written in its worktree, guarded by base_hash
			sendJSONStatus(w, res, st)
			return
		}
		content, ferr := docField(payload, "content")
		if ferr != nil {
			sendFieldErr(w, ferr)
			return
		}
		sendJSON(w, map[string]bool{"ok": writeDoc(doc, content, eroot)})
		return
	}
	if path == "/api/github/sync" {
		args := []string{"sync-issues"}
		// t-b045: the only key this route reads is "issues". Any other key (a wrong-case "Issues", say) is a bad request, never
		// a silent "no list" that would create every waiting issue.
		for k := range payload {
			if k != "issues" {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
		}
		// The dialog's ticked rows. A list that is not 1-200 positive integers is a bad request; nothing is built from it
		// but digits, and tkt still refuses a number that is not waiting.
		if v, present := payload["issues"]; present {
			nums, ok := issueNumbers(v)
			if !ok {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			args = append(args, "--only", nums)
		}
		sendJSON(w, runTkt(eroot, args))
		return
	}
	if path == "/api/github/push-main" { // t-24b1: the merged dialog's push to the canon.mirror remotes, after its confirm
		sendJSON(w, runTkt(eroot, []string{"push-main"}))
		return
	}
	if m := apiGitHubPostRe.FindStringSubmatch(path); m != nil {
		id := m[1]
		// t-718b: a write changes the stage, so the next status call must not serve the cached one: dropped before
		// (a stale hit) and after (a status read during the write cached the old stage).
		dropStatus := func() {
			mergeRunsMu.Lock()
			delete(statusCache, mergeKey{eroot, id})
			mergeRunsMu.Unlock()
		}
		dropStatus()
		defer dropStatus()
		switch m[2] {
		case "merge-stop":
			sendJSON(w, stopMergeRun(eroot, id))
			return
		case "send":
			ghVisibility.clear(eroot) // t-74e5: whatever the outcome, the next preview asks GitHub again
			args := []string{"send-issue", id}
			if b, _ := payload["public"].(bool); b {
				args = append(args, "--public")
			}
			if b, _ := payload["manual_after_merge"].(bool); b { // t-e790: only a real true, as public
				args = append(args, "--manual-after-merge")
			}
			if b, _ := payload["plan_draft"].(bool); b { // t-9285
				args = append(args, "--plan-draft")
			}
			sendJSON(w, runTkt(eroot, args))
			return
		case "test-close": // t-788f: the card's Test & close form: record the person's test, then close when every step passed
			args, ok := testCloseArgs(id, payload)
			if !ok {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			// only the card's shape (reviewer, t-788f): never a POST that starts the full close of an active sprint
			if !testCloseTicketOK(eroot, id) {
				http.Error(w, "this ticket is not a merged Manual cloud ticket waiting for its test", http.StatusConflict)
				return
			}
			qa := runSprint(eroot, args)
			out := map[string]any{"ok": false, "qa": qa}
			if qa["ok"] == true && !testCloseHasFail(payload) {
				c := runSprint(eroot, []string{"complete", id})
				out["close"], out["ok"] = c, c["ok"]
			}
			sendJSON(w, out)
			return
		case "open-pr":
			sendJSON(w, runTkt(eroot, []string{"open-pr", id}))
			return
		case "commit-push": // t-32f9: after the Send panel's confirm; tkt re-checks every path against its own list
			args, ok := commitPushArgs(id, payload)
			if !ok {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			sendJSON(w, runTkt(eroot, args))
			return
		case "land":
			pr, ok := prArg(payload["pr"])
			if !ok {
				http.Error(w, "bad request", http.StatusBadRequest)
				return
			}
			args := append([]string{"land", id}, pr...)
			// t-6623: finish and fix are booleans; anything else is a bad request, never a flag built from a payload.
			for _, flag := range []string{"finish", "fix"} {
				v, present := payload[flag]
				if !present {
					continue
				}
				on, isBool := v.(bool)
				if !isBool {
					http.Error(w, "bad request", http.StatusBadRequest)
					return
				}
				if on {
					args = append(args, "--"+flag)
				}
			}
			sendJSON(w, runTkt(eroot, args))
			return
		case "take-back":
			args := []string{"take-back", id}
			if b, _ := payload["close_issue"].(bool); b {
				args = append(args, "--close-issue")
			}
			sendJSON(w, runTkt(eroot, args))
			return
		}
		pr, ok := prArg(payload["pr"])
		if !ok {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		if m[2] == "import" {
			sendJSON(w, runTkt(eroot, append([]string{"import-results", id}, pr...)))
			return
		}
		if m[2] == "ready" { // t-a463: Mark ready on the "Not merged" dialog; tkt pr-ready re-checks every fact
			sendJSON(w, runTkt(eroot, append([]string{"pr-ready", id}, pr...)))
			return
		}
		if m[2] == "merge" {
			sendJSON(w, startMergeRun(eroot, id, pr))
			return
		}
		// t-607a: the Finish step. Each is one tkt finish call; the push and the reset carry --yes because the dialog's own confirm
		// came first, and tkt refuses a reset before the push.
		switch m[2] {
		case "finish-push":
			res := runTkt(eroot, []string{"finish", id, "--push", "--yes"})
			dropFinish(eroot, id) // t-4481: the next poll asks tkt again
			sendJSON(w, res)
			return
		case "finish-reset":
			res := runTkt(eroot, []string{"finish", id, "--reset", "--yes"})
			dropFinish(eroot, id)
			sendJSON(w, res)
			return
		case "finish-dismiss":
			sendJSON(w, runTkt(eroot, []string{"finish", id, "--dismiss"}))
			return
		}
		// t-bb1b: an action in apiGitHubPostRe with no branch above must NOT fall through to a merge run (which runs the PR's tests here and
		// merges); TestGitHubPostActionsAreAllHandled fails when one is added without its branch
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	if m := apiHeadlessRunRe.FindStringSubmatch(path); m != nil {
		// t-d42a: starts an unattended `claude -p`: the Origin header must be present, and the caller must confirm.
		if !agentOriginOK(r) {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		if payload["confirm"] != true {
			sendJSONStatus(w, map[string]any{"ok": false, "error": "confirm required: this run starts an unattended agent"}, http.StatusBadRequest)
			return
		}
		baseRef := fmt.Sprint(payload["base_ref"])
		if !baseRefRe.MatchString(baseRef) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		sendJSON(w, startHeadlessRun(m[1], baseRef))
		return
	}
	if path == "/api/skill-eval/check" {
		raw := ""
		if v, ok := payload["skill_dir"]; ok {
			raw = pyStr(v)
		}
		sendJSON(w, skillEvalCheck(eroot, raw))
		return
	}
	if path == "/api/skill-eval/run" {
		if !agentOriginOK(r) { // t-d42a: starts `claude plugin eval`
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		sendJSON(w, startSkillEvalRun(eroot, payload))
		return
	}
	if path == "/api/ci-workflow" {
		sendJSON(w, writeCIWorkflow())
		return
	}
	if path == "/api/cockpit" {
		sendJSON(w, ensureCockpit())
		return
	}
	if path == "/api/cockpit-restart" {
		sendJSON(w, cockpitRestart(boolValue(payload["force"])))
		return
	}
	if path == "/api/cockpit-debug" {
		sendJSON(w, cockpitSetDebug(boolValue(payload["enabled"])))
		return
	}
	if path == "/api/cockpit-interrupted-dismiss" {
		id, _ := payload["id"].(string)
		result := cockpitInterruptedDismiss(id)
		if result["ok"] != true {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusBadRequest)
			json.NewEncoder(w).Encode(result)
			return
		}
		sendJSON(w, result)
		return
	}
	if path == "/api/cockpit-stop" {
		sendJSON(w, cockpitStop(boolValue(payload["force"])))
		return
	}
	if path == "/api/worktrees" {
		branch := stringValue(payload, "branch", "")
		if !validBranchName(branch) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		sendJSON(w, createWorktree(branch, eroot))
		return
	}
	if strings.HasPrefix(path, "/api/ticket-commit/") {
		tid := strings.TrimPrefix(path, "/api/ticket-commit/")
		if !ticketCommitIDRe.MatchString(tid) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		result, status := ticketCommit(tid, payload["paths"], eroot)
		sendJSONStatus(w, result, status)
		return
	}
	if m := apiWorktreeUnlockRe.FindStringSubmatch(path); m != nil {
		if !ticketCommitIDRe.MatchString(m[1]) {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		sendJSON(w, worktreeUnlock(m[1], eroot))
		return
	}
	if path == "/api/tickets" {
		typ := stringValue(payload, "type", "task")
		body := stringValue(payload, "body", "")
		if v, ok := payload["body"]; !ok || v == nil { // absent or null: the skeleton (t-b0c9); an empty body stays empty
			body = ticketSkeleton(typ)
		}
		csv, tagsOK := tagsPayload(payload["tags"])
		newTags, tagsErr := normalizeTags(csv)
		if !tagsOK {
			tagsErr = fmt.Errorf("tags must be a list of text")
		}
		if tagsErr != nil { // t-37e8: refuse before anything is written
			sendTagError(w, tagsErr)
			return
		}
		created := createTicket(
			stringValue(payload, "title", "Untitled"),
			typ,
			stringValue(payload, "status", "open"),
			intValue(payload["priority"], 2),
			body,
			boolValue(payload["ci"]),
			stringValue(payload, "gate", "full"),
			boolValue(payload["manual"]),
			stringValue(payload, "skills", ""),
			newTags,
			eroot,
		)
		if id, _ := created["id"].(string); id != "" && cheapPathByTier(eroot) { // t-84b1: every ticket made in an Economy project is marked (t-f38f: no switch writes it any more)
			if writeBoolField(id, "quick", true, eroot) {
				created["quick"] = "true"
			}
		}
		sendJSON(w, created)
		return
	}
	http.NotFound(w, r)
}

// ticketFileMax caps what the loader reads from one ticket file (t-ca73).
const ticketFileMax = 4 << 20

// readTicketFile reads one file of a ticket folder (t-ca73): a regular, non-link file of at most ticketFileMax bytes, opened without
// blocking. .tickets/ can come from a cloned repo, and a symlink there reads a file outside the project while a FIFO blocks the read
// (and the request) forever. A file that fails any check is an error, which the callers treat as absent.
func readTicketFile(path string) ([]byte, error) {
	f, fi, err := common.OpenRegular(path) // t-adcb: non-blocking, and the opened file must still be regular
	if err != nil {
		return nil, fmt.Errorf("%s: %w", filepath.Base(path), err)
	}
	defer f.Close()
	if fi.Size() > ticketFileMax {
		return nil, fmt.Errorf("%s is larger than 4 MB", filepath.Base(path))
	}
	raw, err := io.ReadAll(io.LimitReader(f, ticketFileMax+1))
	if err == nil && len(raw) > ticketFileMax {
		return nil, fmt.Errorf("%s is larger than 4 MB", filepath.Base(path))
	}
	return raw, err
}

// readTicketDoc reads tdir/rel (a ticket folder's ticket.md or .cockpit-cwd) through an os.Root on tdir (t-f172): a ticket
// folder linked out of .tickets, or an id that climbs with "..", cannot leave it; a FIFO never blocks; 4 MB cap.
func readTicketDoc(tdir, rel string) ([]byte, error) {
	return rootLoc{dir: tdir, rel: filepath.ToSlash(rel)}.readMax(ticketFileMax)
}

func parseTicket(path string) (ticket, error) {
	raw, err := readTicketFile(path)
	if err != nil {
		return nil, err
	}
	text := string(raw)
	t := ticket{}
	body := text
	if m := frontmatterRe.FindStringSubmatchIndex(text); m != nil {
		fm := text[m[2]:m[3]]
		for _, match := range fieldRe.FindAllStringSubmatch(fm, -1) {
			if match[1] == "priority" {
				if v, err := strconv.Atoi(strings.TrimSpace(match[2])); err == nil {
					t[match[1]] = v
					continue
				}
			}
			t[match[1]] = unquoteYAMLScalar(strings.TrimSpace(match[2]))
		}
		body = strings.TrimSpace(text[m[1]:])
	}
	title := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	if m := headingRe.FindStringSubmatch(body); m != nil {
		title = strings.TrimSpace(m[1])
	}
	if _, ok := t["title"]; !ok {
		t["title"] = title
	}
	t["body"] = body

	docs := []docInfo{}
	if filepath.Base(path) == "ticket.md" && filepath.Dir(path) != ticketsDir {
		id := fmt.Sprint(t["id"])
		if id == "" || id == "<nil>" {
			id = filepath.Base(filepath.Dir(path))
		}
		t["id"] = id
		setDefault(t, "status", "open")
		t["layout"] = "folder"
		files, _ := filepath.Glob(filepath.Join(filepath.Dir(path), "*.md"))
		sort.Strings(files)
		sort.SliceStable(files, func(i, j int) bool { return docRank(files[i]) < docRank(files[j]) })
		for _, f := range files {
			// an editor's lock or autosave file (Emacs `.#plan.md`, `#plan.md#`) is not a doc
			if base := filepath.Base(f); base == "ticket.md" || strings.HasPrefix(base, ".") || strings.HasPrefix(base, "#") {
				continue
			}
			docs = append(docs, docInfo{Name: docName(f), File: filepath.ToSlash(filepath.Join(filepath.Base(filepath.Dir(path)), filepath.Base(f)))})
		}
		t["acceptance_has_items"] = nil
		t["acceptance_unchecked"] = nil
		t["unchecked_count"] = nil
		t["models_used"] = []string{}
		if acc, err := readTicketFile(filepath.Join(filepath.Dir(path), "acceptance.md")); err == nil {
			accText := string(acc)
			t["acceptance_has_items"] = checkboxItemRe.MatchString(section(accText, "Criteria")) && checkboxItemRe.MatchString(section(accText, "Test Plan"))
			t["acceptance_unchecked"] = uncheckedItemRe.MatchString(accText)
			t["unchecked_count"] = len(uncheckedItemRe.FindAllStringIndex(accText, -1))
			t["models_used"] = modelsUsed(section(accText, "Wrapup Gates"))
		}
		t["plan_has_approach"] = nil
		t["plan_approved"] = nil
		if plan, err := readTicketFile(filepath.Join(filepath.Dir(path), "plan.md")); err == nil {
			planText := string(plan)
			if n, ok := t["unchecked_count"].(int); ok {
				t["unchecked_count"] = n + len(uncheckedItemRe.FindAllStringIndex(planText, -1))
			}
			t["plan_has_approach"] = usefulText(section(planText, "Approach"))
			t["plan_approved"] = sectionHasCheckedItem(planText, "Sign-off")
		}
	} else {
		stem := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
		setDefault(t, "id", stem)
		setDefault(t, "status", "open")
		t["layout"] = "flat"
		files, _ := filepath.Glob(filepath.Join(filepath.Dir(path), stem+"-*.md"))
		sort.Strings(files)
		for _, f := range files {
			name := strings.TrimPrefix(strings.TrimSuffix(filepath.Base(f), ".md"), stem+"-")
			docs = append(docs, docInfo{Name: titleCase(strings.ReplaceAll(name, "-", " ")), File: filepath.Base(f)})
		}
	}
	t["docs"] = docs
	return t, nil
}

// t-1699: /api/tickets (and every /api/doc then, through liveForDocFull) re-read and re-parsed every ticket on each
// poll, so board CPU grew with the number of tickets (1124 tickets: ~77 % mean under a spec run). A parse is reused
// while the mtime and size of everything parseTicket reads are unchanged: ticket.md, acceptance.md, plan.md, and the
// folder, whose mtime moves when a doc is added, removed or renamed (the docs list). A write that keeps both mtime
// and size is missed until the next change.
type ticketCacheEntry struct {
	key string
	t   ticket
}

var ticketCache sync.Map // ticket.md path -> ticketCacheEntry

func ticketCacheKey(path string) (string, bool) {
	dir := filepath.Dir(path)
	var b strings.Builder
	for i, f := range []string{path, dir, filepath.Join(dir, "acceptance.md"), filepath.Join(dir, "plan.md")} {
		st, err := os.Stat(f)
		if err != nil {
			if i < 2 || !errors.Is(err, os.ErrNotExist) {
				return "", false // the ticket or its folder is unreadable, or a doc errs: parse fresh, cache nothing
			}
			b.WriteString("-|")
			continue
		}
		fmt.Fprintf(&b, "%d:%d|", st.ModTime().UnixNano(), st.Size())
	}
	return b.String(), true
}

// cloneTicket copies the top-level map: callers (loadTickets, the overlays) only set keys, never edit nested values.
func cloneTicket(t ticket) ticket {
	c := make(ticket, len(t)+4)
	for k, v := range t {
		c[k] = v
	}
	return c
}

func parseTicketCached(path string) (ticket, error) {
	key, ok := ticketCacheKey(path)
	if ok {
		if e, hit := ticketCache.Load(path); hit && e.(ticketCacheEntry).key == key {
			return cloneTicket(e.(ticketCacheEntry).t), nil
		}
	}
	t, err := parseTicket(path)
	if err != nil || !ok {
		ticketCache.Delete(path)
		return t, err
	}
	ticketCache.Store(path, ticketCacheEntry{key: key, t: cloneTicket(t)})
	return t, nil
}

// evictTicketCache drops entries under td whose ticket is no longer listed (deleted or moved).
func evictTicketCache(td string, listed []string) {
	keep := make(map[string]bool, len(listed))
	for _, p := range listed {
		keep[p] = true
	}
	prefix := td + string(os.PathSeparator)
	ticketCache.Range(func(k, _ any) bool {
		if p := k.(string); strings.HasPrefix(p, prefix) && !keep[p] {
			ticketCache.Delete(p)
		}
		return true
	})
}

func ticketPaths(root string) []string {
	td := ticketsDirForRoot(root)
	if st, err := os.Stat(td); err != nil || !st.IsDir() {
		return nil
	}
	var paths []string
	seen := map[string]bool{}
	filepath.WalkDir(td, func(path string, d os.DirEntry, err error) error {
		if err != nil || path == td {
			return nil
		}
		rel, _ := filepath.Rel(td, path)
		if d.IsDir() {
			if strings.Count(rel, string(os.PathSeparator)) >= 1 {
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Base(path) == "ticket.md" && strings.Count(rel, string(os.PathSeparator)) == 1 {
			paths = append(paths, path)
			seen[filepath.Base(filepath.Dir(path))] = true
		}
		return nil
	})
	files, _ := filepath.Glob(filepath.Join(td, "*.md"))
	for _, f := range files {
		stem := strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))
		if seen[stem] || docSuffixRe.MatchString(stem) {
			continue
		}
		paths = append(paths, f)
	}
	sort.Strings(paths)
	return paths
}

func evalFailCount(t ticket) int {
	switch v := t["eval_fail_count"].(type) {
	case int:
		return v
	case string:
		if n, err := strconv.Atoi(strings.TrimSpace(v)); err == nil {
			return n
		}
	}
	return 0
}

// typeOutcomeStats: per-type {closed, clean} counts over closed tickets. clean = eval_fail_count 0/missing.
func typeOutcomeStats(tickets []ticket) map[string]map[string]int {
	stats := map[string]map[string]int{}
	for _, t := range tickets {
		if t["status"] != "closed" {
			continue
		}
		ttype, _ := t["type"].(string)
		if ttype == "" {
			continue
		}
		entry, ok := stats[ttype]
		if !ok {
			entry = map[string]int{"closed": 0, "clean": 0}
			stats[ttype] = entry
		}
		entry["closed"]++
		if evalFailCount(t) == 0 {
			entry["clean"]++
		}
	}
	return stats
}

func loadTickets(root string) []ticket {
	// Must stay a non-nil slice — Go's encoding/json marshals a nil slice as
	// `null`, not `[]`, unlike server.py's load_tickets (always `tickets = []`);
	// the frontend's renderHeader crashes on `null.filter(...)` when zero
	// tickets exist, which aborts the whole board render (t-626d).
	tickets := []ticket{}
	paths := ticketPaths(root)
	for _, p := range paths {
		if t, err := parseTicketCached(p); err == nil {
			tickets = append(tickets, t)
		}
	}
	evictTicketCache(ticketsDirForRoot(root), paths)
	outcomeStats := typeOutcomeStats(tickets)
	for _, t := range tickets {
		status, _ := t["status"].(string)
		if status != "open" && status != "in_progress" {
			continue
		}
		ttype, _ := t["type"].(string)
		if entry, ok := outcomeStats[ttype]; ok && entry["closed"] >= 2 {
			t["type_outcome"] = entry
		}
	}
	host, _ := os.Hostname()
	annotateWorking(ticketsDirForRoot(root), tickets, time.Now(), host, pidAlive)
	annotatePlan(root, tickets) // t-fdab
	headlessRunsMu.Lock()
	running := map[string]bool{}
	for id, state := range headlessRuns {
		if state["status"] == "running" {
			running[id] = true
		}
	}
	headlessRunsMu.Unlock()
	if len(running) > 0 {
		for _, t := range tickets {
			if id, ok := t["id"].(string); ok && running[id] {
				t["headless_running"] = true
			}
		}
	}
	return tickets
}

func loadHandoff(root string) map[string]any {
	loc := rootLoc{dir: filepath.Dir(handoffFile), rel: filepath.Base(handoffFile)}
	if root != "" {
		loc = rootLoc{dir: root, rel: "HANDOFF.md"} // t-f172: a link out of the project is refused, a FIFO does not block
	}
	raw, err := loc.readMax(ticketFileMax)
	if err != nil {
		return map[string]any{"focus": nil, "raw": ""}
	}
	text := string(raw)
	focus := currentFocusOf(text)
	var focusAny any
	if focus != "" {
		focusAny = focus
	}
	return map[string]any{"focus": focusAny, "raw": text}
}

// loadGit answers the board's 8 s /api/git poll with one git process (t-c21a): `status --porcelain=v2 --branch` gives the
// branch, the HEAD oid and the modified entries; the log and the commit count depend only on HEAD, so they are read once per
// oid. status itself is not cached: an unstaged edit changes nothing git exposes more cheaply.
func loadGit(root string) map[string]any {
	cmd := exec.Command("git", "status", "--porcelain=v2", "--branch")
	cmd.Dir = rootOr(root)
	var out bytes.Buffer
	cmd.Stdout = &out
	isGit := cmd.Run() == nil
	modified, branch, oid := 0, "", ""
	for _, line := range strings.Split(out.String(), "\n") {
		switch {
		case strings.HasPrefix(line, "# branch.head "):
			branch = strings.TrimPrefix(line, "# branch.head ")
		case strings.HasPrefix(line, "# branch.oid "):
			oid = strings.TrimPrefix(line, "# branch.oid ")
		case strings.HasPrefix(line, "#"), strings.TrimSpace(line) == "":
		default:
			modified++
		}
	}
	if branch == "(detached)" {
		branch = "HEAD" // what rev-parse --abbrev-ref HEAD printed
	}
	switch {
	case !isGit:
		oid, branch = "", ""
	case oid == "(initial)":
		oid, branch = "", "HEAD" // no commit yet: what rev-parse --abbrev-ref HEAD printed
	case branch == "":
		branch = "main"
	}
	log, totalCommits := gitHeadInfo(root, oid)
	cwd := rootOr(root)
	// t-d218: parity with server.py — a repo with no commits yet has no total_commits but IS git (isGit above).
	return map[string]any{"branch": branch, "project": filepath.Base(cwd), "root": cwd, "modified": modified, "log": log, "total_commits": totalCommits, "is_git": isGit}
}

type gitHeadEntry struct {
	oid   string
	log   []map[string]string
	total any
}

var (
	gitHeadMu    sync.Mutex
	gitHeadCache = map[string]gitHeadEntry{} // root -> the last HEAD's log and count
)

// gitHeadInfo is the last 8 commits (handoff auto-commits skipped) and the commit count at oid; "" (no commit) has neither.
func gitHeadInfo(root, oid string) ([]map[string]string, any) {
	log := []map[string]string{}
	if oid == "" {
		return log, nil
	}
	key := rootOr(root)
	gitHeadMu.Lock()
	e, ok := gitHeadCache[key]
	gitHeadMu.Unlock()
	if ok && e.oid == oid {
		return e.log, e.total
	}
	for _, line := range strings.Split(runGitIn(root, "log", "--oneline", "-40", oid), "\n") {
		parts := strings.SplitN(line, " ", 2)
		if len(parts) == 2 && !strings.HasPrefix(parts[1], "chore: auto-update handoff") && !strings.HasPrefix(parts[1], "chore: auto-handoff") {
			log = append(log, map[string]string{"hash": parts[0], "message": parts[1]})
			if len(log) == 8 {
				break
			}
		}
	}
	var total any
	if n, err := strconv.Atoi(strings.TrimSpace(runGitIn(root, "rev-list", "--count", oid))); err == nil {
		total = n
	}
	gitHeadMu.Lock()
	gitHeadCache[key] = gitHeadEntry{oid, log, total}
	gitHeadMu.Unlock()
	return log, total
}

func loadCommit(hash string, root string) map[string]any {
	msg := runGitIn(root, "log", "-1", "--format=%B", hash)
	lines := strings.Split(msg, "\n")
	subject := ""
	if len(lines) > 0 {
		subject = lines[0]
	}
	body := ""
	if len(lines) > 2 {
		body = strings.TrimSpace(strings.Join(lines[2:], "\n"))
	}
	files := nonEmpty(strings.Split(runGitIn(root, "diff-tree", "--no-commit-id", "-r", "--name-only", hash), "\n"))
	related := map[string]bool{}
	for _, m := range ticketRefGroupRe.FindAllStringSubmatch(msg, -1) {
		related[m[1]] = true
	}
	for _, f := range files {
		parts := strings.Split(filepath.ToSlash(f), "/")
		if len(parts) >= 2 && parts[0] == ".tickets" {
			related[strings.TrimSuffix(filepath.Base(f), ".md")] = true
		}
	}
	return map[string]any{"hash": hash, "subject": subject, "body": body, "author": runGitIn(root, "log", "-1", "--format=%an", hash), "date": firstN(runGitIn(root, "log", "-1", "--format=%ci", hash), 10), "files": files, "related_ticket_ids": sortedKeys(related)}
}

func basenameCandidates(basename string, root string) []string {
	out := runGitIn(root, "log", "--all", "--name-only", "--format=")
	seen := map[string]bool{}
	for _, line := range nonEmpty(strings.Split(out, "\n")) {
		if filepath.Base(line) == basename {
			seen[line] = true
		}
	}
	return sortedKeys(seen)
}

func loadWhy(file string, root string) map[string]any {
	target := strings.TrimSpace(file)
	if target == "" {
		return map[string]any{"file": "", "results": []any{}, "message": "Enter a file path."}
	}
	if filepath.IsAbs(target) || strings.Contains(filepath.ToSlash(target), "../") {
		return map[string]any{"file": target, "results": []any{}, "message": "Use a project-relative file path."}
	}
	queryTarget := target
	subjects := runGitIn(root, "log", "--follow", "--format=%s", "--", queryTarget)
	var resolvedPath string
	var alternatives []string
	if subjects == "" {
		basename := filepath.Base(target)
		candidates := []string{}
		if basename != "" && basename != "." {
			candidates = basenameCandidates(basename, root)
		}
		if len(candidates) == 1 {
			queryTarget = candidates[0]
			resolvedPath = queryTarget
			subjects = runGitIn(root, "log", "--follow", "--format=%s", "--", queryTarget)
		} else if len(candidates) > 1 {
			type ranked struct {
				count int
				path  string
			}
			var items []ranked
			for _, c := range candidates {
				out := runGitIn(root, "log", "--oneline", "--", c)
				n := 0
				if out != "" {
					n = len(strings.Split(strings.TrimSpace(out), "\n"))
				}
				items = append(items, ranked{n, c})
			}
			sort.Slice(items, func(i, j int) bool { return items[i].count > items[j].count })
			queryTarget = items[0].path
			resolvedPath = queryTarget
			for i, item := range items[1:] {
				if i >= 5 {
					break
				}
				alternatives = append(alternatives, item.path)
			}
			subjects = runGitIn(root, "log", "--follow", "--format=%s", "--", queryTarget)
		}
	}
	if subjects == "" {
		return map[string]any{"file": target, "results": []any{}, "message": "No git history found for " + target + "."}
	}
	known := map[string]bool{}
	byID := map[string]ticket{}
	byPath := map[string]string{}
	for _, p := range ticketPaths(root) {
		if t, err := parseTicket(p); err == nil {
			id := fmt.Sprint(t["id"])
			known[id] = true
			byID[id] = t
			byPath[id] = p
		}
	}
	ids := []string{}
	seen := map[string]bool{}
	for _, m := range ticketRefRe.FindAllString(subjects, -1) {
		if known[m] && !seen[m] {
			ids = append(ids, m)
			seen[m] = true
		}
	}
	if len(ids) == 0 {
		stop := map[string]bool{
			"update": true, "change": true, "changed": true, "refact": true,
			"clean": true, "minor": true, "patch": true, "revert": true,
			"merge": true, "commit": true, "sprint": true, "feature": true,
			"implement": true, "style": true, "docs": true, "chore": true,
			"ticket": true, "tickets": true,
		}
		words := keywordSet(subjects, stop)
		type score struct {
			value float64
			id    string
		}
		var scored []score
		if len(words) > 0 {
			for id, t := range byID {
				titleWords := keywordSet(fmt.Sprint(t["title"]), stop)
				hits := 0
				for word := range words {
					if titleWords[word] {
						hits++
					}
				}
				if hits > 0 {
					denom := len(titleWords)
					if denom == 0 {
						denom = 1
					}
					scored = append(scored, score{value: float64(hits) / float64(denom), id: id})
				}
			}
		}
		sort.Slice(scored, func(i, j int) bool {
			if scored[i].value == scored[j].value {
				return scored[i].id > scored[j].id
			}
			return scored[i].value > scored[j].value
		})
		for i, item := range scored {
			if i == 5 {
				break
			}
			ids = append(ids, item.id)
		}
	}
	capped, more := capWithMore(ids, 10)
	results := []map[string]any{}
	for _, id := range capped {
		t := byID[id]
		results = append(results, map[string]any{"id": id, "status": t["status"], "title": t["title"], "decision": planDecision(root, byPath[id])})
	}
	msg := ""
	if len(results) == 0 {
		msg = "No tickets found for " + target + "."
	}
	_, statErr := os.Stat(filepath.Join(projectRoot, queryTarget))
	result := map[string]any{"file": target, "results": results, "more": more, "file_exists": statErr == nil, "message": msg}
	if resolvedPath != "" {
		result["resolved_path"] = resolvedPath
	}
	if len(alternatives) > 0 {
		result["alternatives"] = alternatives
	}
	return result
}

// capWithMore truncates items to maxN, assuming items is already in the
// desired display order (e.g. most-recent-first) — this only truncates,
// never re-sorts. Returns (capped_items, more_count).
func capWithMore(items []string, maxN int) ([]string, int) {
	if len(items) <= maxN {
		return items, 0
	}
	return items[:maxN], len(items) - maxN
}

func writeStatus(id, status string, root string) bool {
	from := ""
	ok := replaceTicket(id, root, func(text string) string {
		if m := statusFieldRe.FindStringSubmatch(text); m != nil {
			from = m[2]
		}
		return statusFieldRe.ReplaceAllString(text, "${1}"+status)
	})
	if ok {
		updateActive(canonicalTicketID(id, root), status, root)
		emitStatusChanged(canonicalTicketID(id, root), from, status, root)
	}
	return ok
}

// emitSetting records an Admin setting write (t-4c09, kind setting.changed) after it succeeded. The actor is `user` only when the request
// carries a loopback Origin (a click on the page); the setting is install-wide, so there is no project. Observer-only.
func emitSetting(r *http.Request, name, old, new string) {
	actor := "" // a request without a loopback Origin could be a script or an agent's shell: the log does not claim a person (t-4c09 review)
	if r != nil && agentOriginOK(r) {
		actor = "user"
	}
	events.EmitActor(events.Home(), "setting.changed", "board", actor, "", map[string]string{"name": name, "old": old, "new": new})
}

// evalDefault is the binding evaluator's default under Claude Code (defaults.evaluator.claude, t-8f6d): what a retire, remove, apply
// or card-only save records as old and new (never a source URL or any other registry text).
func evalDefault(doc map[string]any) string {
	d, _ := doc["defaults"].(map[string]any)
	e, _ := d["evaluator"].(map[string]any)
	s, _ := e["claude"].(string)
	return s
}

// tierDefaults flattens the registry's defaults to "<step>.<agent>" -> model id, the values a Model tiers save can change.
func tierDefaults(doc map[string]any) map[string]string {
	out := map[string]string{}
	d, _ := doc["defaults"].(map[string]any)
	for tier, v := range d {
		if p, ok := v.(map[string]any); ok {
			for prov, m := range p {
				if id, ok := m.(string); ok {
					out[tier+"."+prov] = id
				}
			}
		}
	}
	return out
}

// auditTiers runs one Model tiers write and, when it succeeded, records what it changed (t-71c8): one setting.changed line per changed
// default, named model-tiers.<action>.<step>.<agent> (t-8f6d), one line model-tiers.<action> with the evaluator default (Claude Code)
// as old and new when only other registry text changed (a model card, a price), and none when a save or reset changed nothing. Retire,
// remove and apply always write one line. `before` is read through loadModelTiers, so a file in the old shape is compared migrated:
// the first save after an update logs only what the person changed.
func auditTiers(r *http.Request, action string, run func() map[string]any) map[string]any {
	before := loadModelTiers()
	delete(before, "presets") // t-f5fa: canon's presets (seed-only) are never part of a save, so never a change in the audit
	beforeRaw, _ := json.Marshal(before)
	res := run()
	ok, _ := res["ok"].(bool)
	if !ok {
		return res
	}
	after := loadModelTiers()
	afterRaw, _ := json.Marshal(after)
	oldEval, newEval := evalDefault(before), evalDefault(after)
	if action != "save" && action != "reset" {
		emitSetting(r, "model-tiers."+action, oldEval, newEval)
		return res
	}
	od, nd := tierDefaults(before), tierDefaults(after)
	keys := map[string]bool{}
	for k := range od {
		keys[k] = true
	}
	for k := range nd {
		keys[k] = true
	}
	names := make([]string, 0, len(keys))
	for k := range keys {
		names = append(names, k)
	}
	sort.Strings(names)
	wrote := false
	for _, k := range names {
		if od[k] == nd[k] {
			continue
		}
		emitSetting(r, "model-tiers."+action+"."+k, od[k], nd[k])
		wrote = true
	}
	if !wrote && string(beforeRaw) != string(afterRaw) {
		emitSetting(r, "model-tiers."+action, oldEval, newEval)
	}
	return res
}

// ghVisibility (t-74e5): origin's visibility as the last Send preview read it, per project, in board memory only. It saves the
// next preview its `gh repo view` call; only a dry run honours it (tkt refuses the hint on a real send), a stale PRIVATE can at
// worst hide the preview's public-repository box, and every send clears it.
var ghVisibility = &visCache{m: map[string]string{}}

type visCache struct {
	mu sync.Mutex
	m  map[string]string // project root -> "owner/repo=PUBLIC|PRIVATE"
}

var visLineRe = regexp.MustCompile(`(?m)^repo: ([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+) \((PUBLIC|PRIVATE)\)$`)

func (c *visCache) key(root string) string { return resolvedOrAbs(root) }
func (c *visCache) hint(root string) string {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.m[c.key(root)]
}
func (c *visCache) learn(root, out string) {
	if i := strings.Index("\n"+out, "\n--- body ---"); i >= 0 {
		out = ("\n" + out)[:i] // the header only: a ticket line that looks like `repo: x (PRIVATE)` is body text
	}
	m := visLineRe.FindStringSubmatch(out)
	c.mu.Lock()
	defer c.mu.Unlock()
	if m != nil {
		c.m[c.key(root)] = m[1] + "=" + m[2]
	}
}
func (c *visCache) clear(root string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.m, c.key(root))
}

// emitEvent records one event (t-f182) after the write it describes succeeded. Observer-only: the result is ignored.
func emitEvent(kind, root string, data map[string]string) {
	abs, err := filepath.Abs(root) // a relative root ("." in tests) would resolve to itself
	if err != nil {
		abs = root
	}
	events.Emit(events.Home(), kind, "board", resolvedOrAbs(abs), data)
}

// emitStatusChanged records a status move, and ticket.closed as well when it moves to closed.
func emitStatusChanged(id, from, to, root string) {
	emitEvent("ticket.status_changed", root, map[string]string{"ticket": id, "from": from, "to": to})
	if to == "closed" {
		emitEvent("ticket.closed", root, map[string]string{"ticket": id})
	}
}

// setBoolFrontmatter returns the frontmatter lines with the boolean `field` set: ON ensures a `field: true` line (appended as the last
// field), OFF removes any such line (absent = false, matching `tkt manual` and `tkt ci off`).
func setBoolFrontmatter(lines []string, field string, want bool) []string {
	var kept []string
	for _, ln := range lines {
		if !strings.HasPrefix(ln, field+":") {
			kept = append(kept, ln)
		}
	}
	if want {
		kept = append(kept, field+": true")
	}
	return kept
}

// writeBoolField toggles a boolean frontmatter field (`manual` since t-51c6, `ci` since t-f38f) on an existing ticket. Returns true if the ticket
// exists (idempotent). t-64a0: the byte layout is pinned by tests/sprint-check-api.sh.
func writeBoolField(id, field string, want bool, root string) bool {
	loc, ok := ticketLoc(id, root)
	if !ok {
		return false
	}
	raw, err := loc.read()
	if err != nil {
		return false
	}
	text := string(raw)
	m := frontmatterRe.FindStringSubmatchIndex(text)
	if m == nil {
		return false
	}
	kept := setBoolFrontmatter(strings.Split(text[m[2]:m[3]], "\n"), field, want)
	updated := "---\n" + strings.Join(kept, "\n") + "\n---\n" + text[m[1]:]
	if updated != text {
		if err := loc.write([]byte(updated)); err != nil {
			return false
		}
	}
	return true
}

func canonicalTicketID(id string, root string) string {
	if p := findTicketPath(id, root); p != "" {
		if t, err := parseTicket(p); err == nil {
			if canonical, ok := t["id"]; ok {
				return fmt.Sprint(canonical)
			}
		}
	}
	return id
}

// updateActive mirrors tkt's set_active/clear_active_if: in_progress claims
// ACTIVE, any other status clears it if this ticket currently holds it.
func updateActive(canonicalID, status string, root string) {
	active := rootLoc{dir: ticketsDirForRoot(root), rel: "ACTIVE"}
	if status == "in_progress" {
		active.write([]byte(canonicalID + "\n"))
		return
	}
	if raw, err := active.read(); err == nil {
		if strings.TrimSpace(string(raw)) == canonicalID {
			active.remove()
		}
	}
}

func writeBody(id, body string, root string) bool {
	return replaceTicket(id, root, func(text string) string {
		if m := frontmatterRe.FindStringIndex(text); m != nil {
			return text[:m[1]] + strings.TrimSpace(body) + "\n"
		}
		return strings.TrimSpace(body) + "\n"
	})
}

func writeDoc(docFile, content string, root string) bool {
	p, ok := safeTicketDoc2(docFile, root)
	if !ok {
		var legacyOK bool
		p, legacyOK = legacyDocTarget(docFile, root)
		if !legacyOK {
			return false
		}
	}
	return p.write([]byte(strings.TrimSpace(content)+"\n")) == nil
}

// t-626d: behaviour pinned by tests/sprint-check-api.sh.
const maxVisualBytes = 8 * 1024 * 1024

// postBodyMax caps every body the shared POST parser reads: the largest legitimate one is a visual of maxVisualBytes
// sent as base64 JSON (t-5fd2).
var postBodyMax = int64(base64.StdEncoding.EncodedLen(maxVisualBytes) + 64<<10)

// dedupeVisualName returns a collision-free filename under .tickets/<id>/visuals/,
// auto-suffixing before the extension (never overwrites). "" if filename is unsafe.
func dedupeVisualName(ticketID, filename string, root string) string {
	ext := strings.ToLower(filepath.Ext(filename))
	stem := strings.TrimSuffix(filename, filepath.Ext(filename))
	extOK := false
	for _, e := range imageExts {
		if ext == e {
			extOK = true
			break
		}
	}
	if !safeVisualName.MatchString(filename) || !extOK {
		return ""
	}
	candidate := filename
	for n := 2; ; n++ {
		target, ok := safeTicketDocIn(ticketID+"/visuals/"+candidate, root, imageExts...)
		if !ok {
			return ""
		}
		if !target.exists() {
			return candidate
		}
		candidate = fmt.Sprintf("%s-%d%s", stem, n, ext)
	}
}

// writeVisual decodes a base64-encoded image and writes it to
// .tickets/<id>/visuals/, auto-suffixing on filename collision.
func writeVisual(ticketID, filename, dataB64 string, root string) map[string]any {
	raw, err := base64.StdEncoding.DecodeString(dataB64)
	if err != nil || len(raw) == 0 || len(raw) > maxVisualBytes {
		return map[string]any{"ok": false}
	}
	name := dedupeVisualName(ticketID, filename, root)
	if name == "" {
		return map[string]any{"ok": false}
	}
	target, ok := safeTicketDocIn(ticketID+"/visuals/"+name, root, imageExts...)
	if !ok {
		return map[string]any{"ok": false}
	}
	if target.write(raw) != nil {
		return map[string]any{"ok": false}
	}
	return map[string]any{"ok": true, "filename": name}
}

// t-448b: the desktop composer's pasted images, for a scratch session or a ticket draft, before either exists. One folder per
// draft id under the cockpit state dir (common/scratchvisuals.go owns it): the board saves, the daemon deletes when the session ends.
// visual saves one image and answers its absolute path; visuals/discard removes the folder; visuals/move moves it into a ticket
// the draft just created. The client's file name and type are never read: the bytes pick the type, the server picks the name.
func scratchVisualPost(w http.ResponseWriter, id, action string, payload map[string]any, root string) {
	refuse := func(msg string) {
		sendJSONStatus(w, map[string]any{"ok": false, "error": msg}, http.StatusBadRequest)
	}
	if !common.ScratchIDRe.MatchString(id) {
		refuse("invalid scratch id")
		return
	}
	state := cockpitStateDir()
	switch action {
	case "visual":
		data, _ := payload["data"].(string)
		raw, err := base64.StdEncoding.DecodeString(data)
		if err != nil || len(raw) == 0 {
			refuse("the image data is not valid")
			return
		}
		p, err := common.SaveScratchVisual(state, id, raw, maxVisualBytes)
		if err != nil {
			refuse(err.Error())
			return
		}
		sendJSON(w, map[string]any{"ok": true, "path": p})
	case "visuals/discard":
		if err := common.RemoveScratchVisuals(state, id); err != nil {
			refuse(err.Error())
			return
		}
		sendJSON(w, map[string]any{"ok": true})
	case "visuals/move":
		ticket, _ := payload["ticket"].(string)
		if !ticketCommitIDRe.MatchString(ticket) {
			refuse("invalid ticket id")
			return
		}
		dir := filepath.Join(ticketsDirForRoot(root), ticket)
		if fi, err := os.Lstat(filepath.Join(dir, "ticket.md")); err != nil || !fi.Mode().IsRegular() {
			refuse("ticket not found in project")
			return
		}
		if err := common.MoveScratchVisuals(state, id, dir); err != nil {
			refuse(err.Error())
			return
		}
		sendJSON(w, map[string]any{"ok": true})
	default:
		http.Error(w, "not found", http.StatusNotFound)
	}
}

// t-b0c9: the intent skeleton a ticket starts with when a create request carries no body. Same text as tools/tkt
// ticket_skeleton and the board's TYPE_TEMPLATES; tests/ticket-skeleton.sh keeps the three identical.
const skeletonRest = "## Outcome\n<!-- What is true when this is done? -->\n\n" +
	"## Constraints\n<!-- Limits the solution must respect. -->\n\n" +
	"## Open questions\n<!-- Anything to decide before planning. The plan answers or carries forward each one. -->\n"

func ticketSkeleton(typ string) string {
	if typ == "bug" {
		return "## Problem\n<!-- What is broken, and for whom? -->\n\n## Expected\n<!-- What should happen. -->\n\n" +
			"## Actual\n<!-- What happens instead, and the steps to see it. -->\n\n" + skeletonRest
	}
	return "## Problem\n<!-- What is wrong or missing, and for whom? -->\n\n" + skeletonRest
}

func createTicket(title, typ, status string, priority int, body string, ci bool, gate string, manual bool, skills string, tags []string, root string) ticket {
	td := ticketsDirForRoot(root)
	os.MkdirAll(td, 0755)
	existing := map[string]bool{}
	for _, p := range ticketPaths(root) {
		stem := strings.TrimSuffix(filepath.Base(p), filepath.Ext(p))
		existing[stem] = true
		if filepath.Base(p) == "ticket.md" {
			existing[filepath.Base(filepath.Dir(p))] = true
		}
	}
	if entries, err := os.ReadDir(td); err == nil {
		for _, entry := range entries {
			if entry.IsDir() {
				existing[entry.Name()] = true
			}
		}
	}
	id := "t-" + randomID(4)
	for {
		if !existing[id] {
			break
		}
		id = "t-" + randomID(4)
	}
	title = strings.TrimSpace(strings.ReplaceAll(title, "\n", " "))
	if title == "" || title == "<nil>" {
		title = "Untitled"
	}
	if typ == "" || typ == "<nil>" {
		typ = "task"
	}
	if status == "" || status == "<nil>" {
		status = "open"
	}
	dir := filepath.Join(td, id)
	os.MkdirAll(dir, 0755)
	ciLine := ""
	if ci {
		ciLine = "ci: true\n"
	}
	gateLine := ""
	if strings.ToLower(gate) == "eval" {
		gateLine = "gate: eval\n"
	}
	manualLine := ""
	if manual {
		manualLine = "manual: true\n"
	}
	// t-354b: maintenance skills (chore multi-select) — csv, allowlisted to the
	// three repo-hygiene skills (parity with server.py create_ticket). Order-
	// preserving dedupe; absent line = none (same present/absent convention).
	skillsLine := ""
	{
		allowed := map[string]bool{"context-check": true, "context-doctor": true, "dead-code-cleanup": true}
		seen := map[string]bool{}
		var picked []string
		for _, s := range strings.Split(skills, ",") {
			s = strings.TrimSpace(s)
			if allowed[s] && !seen[s] {
				seen[s] = true
				picked = append(picked, s)
			}
		}
		if len(picked) > 0 {
			skillsLine = "skills: " + strings.Join(picked, ",") + "\n"
		}
	}
	tagsLine := ""
	if l := tagsFrontmatterLine(tags); l != "" { // t-37e8: already validated by the caller (normalizeTags)
		tagsLine = l + "\n"
	}
	evalLine := "eval_override: false"
	text := fmt.Sprintf("---\nid: %s\ntitle: %s\nstatus: %s\ntype: %s\npriority: %d\ncreated: %s\n%s%s%s%s%s%s\n---\n\n%s\n", id, strings.ReplaceAll(title, "\n", " "), status, typ, priority, time.Now().UTC().Format("2006-01-02T15:04:05Z"), ciLine, gateLine, manualLine, skillsLine, tagsLine, evalLine, strings.TrimSpace(body))
	path := filepath.Join(dir, "ticket.md")
	if os.WriteFile(path, []byte(text), 0644) == nil {
		emitEvent("ticket.created", root, map[string]string{"ticket": id, "title": title, "type": typ, "priority": strconv.Itoa(priority)})
	}
	t, _ := parseTicket(path)
	return t
}

// canonRefPlaceholder in canon-gate-template.yml becomes v<VERSION> when the board writes the workflow (t-04f4).
const canonRefPlaceholder = "__CANON_REF__"

// releaseVersionRe is a release VERSION: exactly x.y.z, the form canon-skills tags as v<x.y.z>.
var releaseVersionRe = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+$`)

// writeCIWorkflow copies the shipped canon-gate workflow template to the
// project's .github/workflows/canon-gate.yml. Fixed target path (no traversal);
// refuses rather than clobbering an existing workflow. Mirror of server.py's
// write_ci_workflow.
func writeCIWorkflow() map[string]any {
	rel := ".github/workflows/canon-gate.yml"
	dest := filepath.Join(projectRoot, ".github", "workflows", "canon-gate.yml")
	if _, err := os.Stat(dest); err == nil {
		return map[string]any{"ok": false, "reason": "exists", "path": rel}
	}
	data, err := os.ReadFile(canonGateTmpl)
	if err != nil {
		return map[string]any{"ok": false, "reason": err.Error(), "path": rel}
	}
	// t-04f4: the workflow checks canon out at the release tag of this install, never a moving branch.
	ver := canonVersion()
	if !releaseVersionRe.MatchString(ver) {
		return map[string]any{"ok": false, "reason": "this canon has no release version (" + ver + "), so the workflow cannot pin canon; run Set up CI gate from a released install", "path": rel}
	}
	if n := strings.Count(string(data), canonRefPlaceholder); n != 1 {
		return map[string]any{"ok": false, "reason": fmt.Sprintf("the canon-gate template has %d %s placeholders, want 1", n, canonRefPlaceholder), "path": rel}
	}
	data = []byte(strings.Replace(string(data), canonRefPlaceholder, "v"+ver, 1))
	if err := os.MkdirAll(filepath.Dir(dest), 0755); err != nil {
		return map[string]any{"ok": false, "reason": err.Error(), "path": rel}
	}
	if err := os.WriteFile(dest, data, 0644); err != nil {
		return map[string]any{"ok": false, "reason": err.Error(), "path": rel}
	}
	return map[string]any{"ok": true, "path": rel}
}

// ticketLoc is findTicketPath as a rootLoc: the main copy's ticket.md, read and written through the tickets folder's
// os.Root, not the path findTicketPath checked (t-2800).
func ticketLoc(id string, root string) (rootLoc, bool) {
	path := findTicketPath(id, root)
	if path == "" {
		return rootLoc{}, false
	}
	td := ticketsDirForRoot(root)
	rel, err := filepath.Rel(td, path)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) || filepath.IsAbs(rel) {
		return rootLoc{}, false
	}
	return rootLoc{dir: td, rel: rel}, true
}

func replaceTicket(id string, root string, fn func(string) string) bool {
	loc, ok := ticketLoc(id, root)
	if !ok {
		return false
	}
	raw, err := loc.read()
	if err != nil {
		return false
	}
	next := fn(string(raw))
	if next == string(raw) {
		return false
	}
	return loc.write([]byte(next)) == nil
}

func findTicketPath(id string, root string) string {
	td := ticketsDirForRoot(root)
	for _, rel := range []string{filepath.Join(id, "ticket.md"), id + ".md"} {
		if (rootLoc{dir: td, rel: rel}).exists() {
			return filepath.Join(td, rel)
		}
	}
	for _, p := range ticketPaths(root) {
		if t, err := parseTicket(p); err == nil && fmt.Sprint(t["id"]) == id {
			return p
		}
	}
	return ""
}

// readDocWithEtag also returns the etag a write must echo back as base_hash. For a bound ticket it describes the
// WORKTREE file (sha256 of its bytes, or "absent"), even when the text shown falls back to main's copy, so saving
// an edit of a doc the worktree does not have yet works; "" means the doc is not writable from the board.
func readDocWithEtag(docFile string, root string) (string, string, bool) {
	var dir, wtPath string
	var live bool
	if !mainOwnedDoc(docFile, root) {
		dir, _, wtPath, live = liveForDocFull(docFile, root)
	}
	if live && !liveSafe(strings.SplitN(filepath.ToSlash(docFile), "/", 2)[0], dir, wtPath) {
		live = false // t-8be2: never read through a linked ticket folder; a write to it is refused on its own
	}
	etag := ""
	if live {
		if target, derr := liveDocTargetFrom(docFile, dir, wtPath); derr == nil {
			if e, err := liveDocEtagOf(target); err == nil {
				etag = e
			}
		}
	}
	// t-e78b: a worktree-bound ticket's docs come from that worktree's copy.
	if live {
		// t-2800: through the ticket folder as a nested root of the worktree, so a link out of it is refused at the read
		parts := strings.SplitN(filepath.ToSlash(filepath.Clean(filepath.FromSlash(docFile))), "/", 2)
		if len(parts) == 2 && parts[0] != ".." && !strings.HasPrefix(parts[1], "../") && !filepath.IsAbs(parts[1]) && strings.ToLower(filepath.Ext(parts[1])) == ".md" {
			if raw, err := (rootLoc{dir: wtPath, sub: ".tickets/" + parts[0], rel: parts[1]}).read(); err == nil {
				return string(raw), etag, true
			}
		}
	}
	p, ok := safeTicketDoc2(docFile, root)
	if !ok || !p.exists() {
		if legacy, legacyOK := legacyDocTarget(docFile, root); legacyOK {
			p = legacy
		} else {
			return "", "", false
		}
	}
	raw, err := p.read()
	if !live {
		etag = docEtag(raw)
	}
	return string(raw), etag, err == nil
}

// hasDotDotSegment: a decoded doc path with a ".." segment (t-8020). Go's router used to answer such a path with a 301 to the
// cleaned one before a handler saw it, but only under the pre-1.22 router a build without a go.mod gets; a module build
// (every release) passes `t-x/..%2Fplan.md` through, so the doc routes refuse it themselves.
func hasDotDotSegment(doc string) bool {
	for _, seg := range strings.Split(strings.ReplaceAll(doc, "\\", "/"), "/") {
		if seg == ".." {
			return true
		}
	}
	return false
}

// Behaviour pinned by tests/sprint-check-api.sh: re-run it after a change.
func safeTicketDoc2(docFile string, root string) (rootLoc, bool) {
	return safeTicketDocIn(docFile, root)
}

// safeTicketDocIn is the lexical check only (relative, no "..", an allowed extension); a link that leaves the tickets
// folder is refused by the os.Root the returned rootLoc opens at the moment of the read or write (t-2800).
func safeTicketDocIn(docFile string, root string, exts ...string) (rootLoc, bool) {
	td := ticketsDirForRoot(root)
	if len(exts) == 0 {
		exts = []string{".md"}
	}
	clean := filepath.Clean(filepath.FromSlash(docFile))
	ext := strings.ToLower(filepath.Ext(clean))
	extOK := false
	for _, e := range exts {
		if ext == e {
			extOK = true
			break
		}
	}
	if filepath.IsAbs(clean) || clean == ".." || strings.HasPrefix(clean, ".."+string(os.PathSeparator)) || !extOK {
		return rootLoc{}, false
	}
	return rootLoc{dir: td, rel: clean}, true
}

func legacyDocTarget(docFile string, root string) (rootLoc, bool) {
	td := ticketsDirForRoot(root)
	safe := filepath.Base(filepath.FromSlash(docFile))
	if filepath.Ext(safe) != ".md" || safe == ".." {
		return rootLoc{}, false
	}
	if m := ticketDocNameRe.FindStringSubmatch(safe); m != nil {
		if (rootLoc{dir: td, rel: filepath.Join(m[1], "ticket.md")}).exists() {
			return rootLoc{dir: td, rel: filepath.Join(m[1], m[2]+".md")}, true
		}
	}
	return rootLoc{dir: td, rel: safe}, true
}

// t-1699: compiled once at start-up, not on every request or ticket line.
var (
	apiProjectRe        = regexp.MustCompile(`^/api/projects/([0-9a-f]{12})$`)
	screenshotPathRe    = regexp.MustCompile(`^/meta/screenshots/[A-Za-z0-9_-]+\.(png|gif|jpg|jpeg|webp)$`)
	apiCommitRe         = regexp.MustCompile(`^/api/commit/([0-9a-f]{4,40})$`)
	apiDocRe            = regexp.MustCompile(`^/api/doc/(.+)$`)
	apiTicketImageRe    = regexp.MustCompile(`^/api/ticket-image/(t-[a-z0-9]{4})/(.+)$`)
	apiTicketFeatureRe  = regexp.MustCompile(`^/api/ticket-feature/(t-[a-z0-9]{4})/(.+)$`)
	apiGitHubGetRe      = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/github/(send-preview|send-body|commit-push-preview|merge-check|merge|status|finish-check)$`)
	apiHeadlessRunRe    = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/headless-run$`)
	apiWorktreeLockRe   = regexp.MustCompile(`^/api/worktree-lock/(t-[a-z0-9]{4})$`)
	apiCockpitDocsRe    = regexp.MustCompile(`^/api/cockpit-docs/(t-[a-z0-9]{4})$`)
	apiTicketStatusRe   = regexp.MustCompile(`^/api/ticket/([^/]+)/status$`)
	apiTicketBodyRe     = regexp.MustCompile(`^/api/ticket/([^/]+)/body$`)
	apiTicketVisualRe   = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/visual$`)
	apiScratchVisualRe  = regexp.MustCompile(`^/api/scratch/([^/]+)/(visual|visuals/discard|visuals/move)$`) // t-448b: the id is checked in the handler, so a bad one answers a refusal
	apiTicketManualRe   = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/manual$`)
	apiTicketCIRe       = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/ci$`) // t-f38f
	apiTicketTagsRe     = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/tags$`)
	apiGitHubPostRe     = regexp.MustCompile(`^/api/ticket/(t-[a-z0-9]{4})/github/(send|import|merge|merge-stop|take-back|open-pr|land|ready|commit-push|finish-push|finish-reset|finish-dismiss|test-close)$`)
	apiWorktreeUnlockRe = regexp.MustCompile(`^/api/worktree-unlock/([^/]+)$`)
	checkboxItemRe      = regexp.MustCompile(`(?m)^\s*[-*]\s+\[[ xX]\]\s+\S`)
	uncheckedItemRe     = regexp.MustCompile(`(?m)^\s*[-*]\s+\[ \]\s+\S`)
	docSuffixRe         = regexp.MustCompile(`^.+-(blueprint|acceptance|plan|decisions|qa|notes)$`)
	ticketRefGroupRe    = regexp.MustCompile(`\b([A-Za-z]+-[a-z0-9]{3,})\b`)
	ticketRefRe         = regexp.MustCompile(`\b[A-Za-z]+-[a-z0-9]{3,}\b`)
	statusFieldRe       = regexp.MustCompile(`(?m)^(status:\s*)(\S+)$`)
	ticketDocNameRe     = regexp.MustCompile(`^([A-Za-z]+-[A-Za-z0-9]+)-(.+)\.md$`)
	htmlCommentRe       = regexp.MustCompile(`(?s)<!--.*?-->`)
	checkedItemRe       = regexp.MustCompile(`(?m)^\s*[-*]\s+\[[xX]\]\s+\S`)
	decisionsSectionRe  = regexp.MustCompile(`(?ms)^##\s+Decisions\s*$([\s\S]*)`)
	wordRe              = regexp.MustCompile(`[a-z]{4,}`)
	pathSepRe           = regexp.MustCompile(`[\\/]+`)
)

// headingLineRes caches section()'s `^##\s+<heading>\s*$` per heading: callers pass a handful of constant headings.
var headingLineRes sync.Map

func headingLineRe(heading string) *regexp.Regexp {
	if re, ok := headingLineRes.Load(heading); ok {
		return re.(*regexp.Regexp)
	}
	re, _ := headingLineRes.LoadOrStore(heading, regexp.MustCompile(`^##\s+`+regexp.QuoteMeta(heading)+`\s*$`))
	return re.(*regexp.Regexp)
}

func section(text, heading string) string {
	lines := strings.Split(text, "\n")
	active := false
	var out []string
	headingRe := headingLineRe(heading)
	for _, line := range lines {
		if headingRe.MatchString(line) {
			active = true
			continue
		}
		if active && strings.HasPrefix(line, "## ") {
			break
		}
		if active {
			out = append(out, line)
		}
	}
	return strings.Join(out, "\n")
}

func usefulText(text string) bool {
	text = htmlCommentRe.ReplaceAllString(text, "")
	for _, line := range strings.Split(text, "\n") {
		if strings.TrimSpace(line) != "" {
			return true
		}
	}
	return false
}

func sectionHasCheckedItem(text, heading string) bool {
	return checkedItemRe.MatchString(section(text, heading))
}

func modelsUsed(acceptanceText string) []string {
	seen := []string{}
	seenSet := map[string]bool{}
	for _, m := range modelMentionRe.FindAllStringSubmatch(acceptanceText, -1) {
		name := strings.ToLower(strings.TrimSpace(m[1]))
		if name != "" && !seenSet[name] {
			seenSet[name] = true
			seen = append(seen, name)
		}
	}
	return seen
}

func unquoteYAMLScalar(value string) string {
	if len(value) >= 2 && value[0] == value[len(value)-1] && (value[0] == '"' || value[0] == '\'') {
		return value[1 : len(value)-1]
	}
	return value
}

func planDecision(root, ticketPath string) string {
	if ticketPath == "" {
		return ""
	}
	planPath := ""
	if filepath.Base(ticketPath) == "ticket.md" {
		planPath = filepath.Join(filepath.Dir(ticketPath), "plan.md")
	} else {
		stem := strings.TrimSuffix(filepath.Base(ticketPath), filepath.Ext(ticketPath))
		planPath = filepath.Join(filepath.Dir(ticketPath), stem+"-plan.md")
	}
	// t-fe8d: through the tickets folder's os.Root, so a plan.md linked outside it is never read
	td := ticketsDirForRoot(root)
	rel, err := filepath.Rel(td, planPath)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) || filepath.IsAbs(rel) {
		return ""
	}
	raw, err := (rootLoc{dir: td, rel: rel}).read()
	if err != nil {
		return ""
	}
	m := decisionsSectionRe.FindStringSubmatch(string(raw))
	if m == nil {
		return ""
	}
	for _, line := range strings.Split(m[1], "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "### ") {
			return strings.TrimSpace(strings.TrimPrefix(line, "### "))
		}
	}
	return ""
}

func keywordSet(text string, stop map[string]bool) map[string]bool {
	words := map[string]bool{}
	for _, word := range wordRe.FindAllString(strings.ToLower(text), -1) {
		if !stop[word] {
			words[word] = true
		}
	}
	return words
}

func findProjectRoot(start string) string {
	dir, _ := filepath.Abs(start)
	home, _ := os.UserHomeDir()
	for {
		// t-dec4: a folder under home is its own project, so a walk that started BELOW home stops at home: neither home's .tickets nor its
		// .git (a dotfiles repository) nor anything above home can be its project. Started IN home, home is a project like any other.
		if common.IsHome(dir, home) {
			return start
		}
		// t-5738: a .tickets in a drive root or a system folder is not a project's; skip it, as tickets_dir does
		if exists(filepath.Join(dir, ".git")) || (exists(filepath.Join(dir, ".tickets")) && common.NotAProject(dir) == "") {
			return dir
		}
		next := filepath.Dir(dir)
		if next == dir {
			return start
		}
		dir = next
	}
}

func openBrowser(u string) {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "windows":
		cmd = exec.Command("rundll32", "url.dll,FileProtocolHandler", u)
	case "darwin":
		cmd = exec.Command("open", u)
	default:
		cmd = exec.Command("xdg-open", u)
	}
	_ = cmd.Start()
}

// t-cd06: the worktree list/create API, pinned by tests/sprint-check-worktrees.sh and tests/sprint-check-api.sh.

func validBranchName(name string) bool {
	return name != "" && baseRefRe.MatchString(name) && !strings.HasPrefix(name, "-") && !strings.Contains(name, "..")
}

// ── Branch/worktree status divergence (t-6328) — mirrors server.py ─────────
var (
	grepStatusRe = regexp.MustCompile(`^\.tickets/([^/]+)/ticket\.md:status:\s*(.+?)\s*$`)
	fmStatusRe   = regexp.MustCompile(`(?m)^status:\s*(.+?)\s*$`)
)

// The board shows the served checkout's copy of each ticket.md; where `.tickets/`
// is tracked, a live worktree or unmerged branch can hold a different status.
// Read-only, bounded (branch cap) and TTL-cached: /api/tickets is the hottest route.
const (
	divergenceBranchCap   = 8
	divergenceWorktreeCap = 8
)

type divergenceCand struct {
	branch, status, where string
	merged, dirty         bool
}

type divergenceCacheEntry struct {
	expires time.Time
	scan    map[string][]divergenceCand
}

var (
	divergenceCache   = map[string]divergenceCacheEntry{}
	divergenceCacheMu sync.Mutex
)

func divergenceTTL() time.Duration {
	if v := os.Getenv("SPRINT_CHECK_DIVERGENCE_TTL"); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			if f < 0 {
				f = 0
			}
			return time.Duration(f * float64(time.Second))
		}
	}
	return 10 * time.Second
}

// gitCtx runs git with a 5s bound (server.py's run() uses the same timeout).
func gitCtx(root string, args ...string) (string, bool) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", args...)
	cmd.Dir = rootOr(root)
	var out bytes.Buffer
	cmd.Stdout = &out
	err := cmd.Run()
	return strings.TrimSpace(out.String()), err == nil
}

func frontmatterStatus(text string) string {
	m := frontmatterRe.FindStringSubmatch(text)
	if m == nil {
		return ""
	}
	sm := fmStatusRe.FindStringSubmatch(m[1])
	if sm == nil {
		return ""
	}
	return unquoteYAMLScalar(sm[1])
}

var changedTicketRe = regexp.MustCompile(`^\.tickets/([^/]+)/ticket\.md$`)

// changedTicketIDs returns the ticket ids named by `git diff --name-only` lines.
func changedTicketIDs(diffOut string, ids map[string]bool) map[string]bool {
	out := map[string]bool{}
	for _, line := range strings.Split(diffOut, "\n") {
		if m := changedTicketRe.FindStringSubmatch(strings.TrimSpace(line)); m != nil && ids[m[1]] {
			out[m[1]] = true
		}
	}
	return out
}

// scanTicketSafe: the scan may read <worktree>/.tickets/<id>/ticket.md only when it is a plain file in plain folders
// (the t-8be2 liveSafe check); a resolve error counts as not safe. t-9c87.
func scanTicketSafe(wt, id string) bool {
	real, err := filepath.EvalSymlinks(wt)
	if err != nil {
		return false
	}
	return liveSafe(id, filepath.Join(real, ".tickets", id), wt) // liveTargetFrom's Lstat sees a junction (ModeIrregular)
}

// scanOtherCheckouts returns statuses for every live non-main worktree and every
// unmerged local branch (no worktree) that itself CHANGED a ticket since its fork
// point from HEAD — an older branch also holds stale copies of tickets that have
// since advanced on main, which is not a divergence worth flagging.
func scanOtherCheckouts(root string, ids map[string]bool) map[string][]divergenceCand {
	out := map[string][]divergenceCand{}
	if inside, _ := gitCtx(root, "rev-parse", "--is-inside-work-tree"); inside == "" {
		return out
	}
	if ignored, _ := gitCtx(root, "check-ignore", ".tickets"); ignored != "" {
		return out // untracked tickets: no other checkout can carry a different copy
	}
	seenBranches := map[string]bool{}
	scannedWorktrees := 0
	for _, e := range listWorktreesBase("", root) {
		if isMain, _ := e["is_main"].(bool); isMain {
			continue
		}
		if scannedWorktrees >= divergenceWorktreeCap {
			break
		}
		scannedWorktrees++
		head, _ := e["head"].(string)
		branch, _ := e["branch"].(string)
		seenBranches[branch] = true
		if branch == "" {
			branch = "(detached)"
			if len(head) >= 7 {
				branch = head[:7]
			}
		}
		tdir := filepath.Join(fmt.Sprint(e["path"]), ".tickets")
		if head == "" {
			continue
		}
		base, _ := gitCtx(root, "merge-base", "HEAD", head)
		if base == "" {
			continue
		}
		// base vs the WORKING TREE, so an uncommitted status edit counts too.
		diffOut, _ := gitCtx(fmt.Sprint(e["path"]), "diff", "--name-only", base, "--", ".tickets/*/ticket.md")
		_, merged := gitCtx(root, "merge-base", "--is-ancestor", head, "HEAD")
		// t-2241: uncommitted (non-runtime) work means "not merged" in any honest sense.
		dirty := worktreeDirty(fmt.Sprint(e["path"]))
		names := []string{}
		for id := range changedTicketIDs(diffOut, ids) {
			names = append(names, id)
		}
		sort.Strings(names)
		for _, id := range names {
			if !scanTicketSafe(fmt.Sprint(e["path"]), id) {
				continue // t-9c87: never read a status through a link or junction an agent made in the worktree
			}
			raw, err := readTicketFile(filepath.Join(tdir, id, "ticket.md"))
			if err != nil {
				continue
			}
			if st := frontmatterStatus(string(raw)); st != "" {
				out[id] = append(out[id], divergenceCand{branch, st, "worktree", merged, dirty})
			}
		}
	}
	refs, _ := gitCtx(root, "for-each-ref", "--no-merged=HEAD", "--format=%(refname:short)", "refs/heads")
	scanned := 0
	for _, b := range strings.Split(refs, "\n") {
		if b == "" || strings.HasPrefix(b, "-") || seenBranches[b] {
			continue
		}
		if scanned >= divergenceBranchCap {
			break
		}
		scanned++
		base, _ := gitCtx(root, "merge-base", "HEAD", b)
		if base == "" {
			continue
		}
		diffOut, _ := gitCtx(root, "diff", "--name-only", base, b, "--", ".tickets/*/ticket.md")
		changed := changedTicketIDs(diffOut, ids)
		if len(changed) == 0 {
			continue
		}
		first := map[string]string{}
		grepOut, _ := gitCtx(root, "grep", "-I", "-e", "^status:", b, "--", ".tickets/*/ticket.md")
		for _, line := range strings.Split(grepOut, "\n") {
			if !strings.HasPrefix(line, b+":") {
				continue
			}
			m := grepStatusRe.FindStringSubmatch(line[len(b)+1:])
			if m == nil || !changed[m[1]] {
				continue
			}
			if _, dup := first[m[1]]; !dup {
				first[m[1]] = unquoteYAMLScalar(m[2])
			}
		}
		for tid, st := range first {
			out[tid] = append(out[tid], divergenceCand{b, st, "branch", false, false})
		}
	}
	return out
}

// annotateBranchDivergence adds `branch_divergence` to tickets whose status
// differs on another worktree/unmerged branch. A git failure means no field.
func annotateBranchDivergence(tickets []ticket, root string) {
	main := map[string]string{}
	ids := map[string]bool{}
	for _, t := range tickets {
		if t["layout"] != "folder" {
			continue
		}
		if id, ok := t["id"].(string); ok && id != "" {
			main[id] = fmt.Sprint(t["status"])
			ids[id] = true
		}
	}
	if len(ids) == 0 {
		return
	}
	ttl := divergenceTTL()
	key := rootOr(root)
	var scan map[string][]divergenceCand
	if ttl > 0 {
		divergenceCacheMu.Lock()
		if hit, ok := divergenceCache[key]; ok && time.Now().Before(hit.expires) {
			scan = hit.scan
		}
		divergenceCacheMu.Unlock()
	}
	if scan == nil {
		scan = scanOtherCheckouts(root, ids)
		if ttl > 0 {
			divergenceCacheMu.Lock()
			divergenceCache[key] = divergenceCacheEntry{time.Now().Add(ttl), scan}
			divergenceCacheMu.Unlock()
		}
	}
	// Prefer a live worktree over a branch, then a terminal status, then branch name —
	// a stable order, so every call picks the same entry.
	better := func(a, b divergenceCand) bool {
		if (a.where == "worktree") != (b.where == "worktree") {
			return a.where == "worktree"
		}
		aTerm, bTerm := a.status == "closed" || a.status == "cancelled", b.status == "closed" || b.status == "cancelled"
		if aTerm != bTerm {
			return aTerm
		}
		return a.branch < b.branch
	}
	for _, t := range tickets {
		id, _ := t["id"].(string)
		var best *divergenceCand
		for i := range scan[id] {
			c := scan[id][i]
			if c.status != main[id] && (best == nil || better(c, *best)) {
				best = &c
			}
		}
		if best != nil {
			t["branch_divergence"] = map[string]any{
				"branch": best.branch, "status": best.status, "where": best.where, "merged": best.merged, "dirty": best.dirty,
			}
		}
	}
}

// t-1780: root scopes this to the requesting tab's own project (empty ->
// rootOr falls back to the shell's own boot-time projectRoot). Without it,
// every caller saw the shell's launch project regardless of which registered
// project's tab actually asked.
// listWorktrees is listWorktreesBase plus the t-2241 hold annotation (what the
// pickers need). Callers that only need the worktree set use the base.
func listWorktrees(ticketID, root string) []map[string]any {
	entries := listWorktreesBase(ticketID, root)
	annotateWorktreeHolds(entries, ticketID, rootOr(root))
	annotateWorktreeMerged(entries, rootOr(root))
	return entries
}

// annotateWorktreeMerged (t-c8f6) marks a non-main worktree `merged` when its work has landed and it now only trails:
// its head is a strict ancestor of the main checkout's HEAD and its folder is clean. A worktree at exactly HEAD (just
// created, or just reset by tkt worktree-reset) is ready for use, not stale, so it is not marked. The Start panel shows
// "merged · reset or remove" on the row; the row stays pickable.
func annotateWorktreeMerged(entries []map[string]any, root string) {
	mainHead, ok := gitCtx(root, "rev-parse", "HEAD")
	if !ok || mainHead == "" {
		return
	}
	for _, e := range entries {
		if isMain, _ := e["is_main"].(bool); isMain {
			continue
		}
		head, _ := e["head"].(string)
		if head == "" || head == mainHead {
			continue
		}
		if _, anc := gitCtx(root, "merge-base", "--is-ancestor", head, mainHead); anc && !worktreeDirty(fmt.Sprint(e["path"])) {
			e["merged"] = true
		}
	}
}

func listWorktreesBase(ticketID, root string) []map[string]any {
	raw := runGitIn(root, "worktree", "list", "--porcelain")
	var entries []map[string]any
	var cur map[string]any
	flush := func() {
		if cur != nil {
			entries = append(entries, cur)
		}
	}
	for _, line := range strings.Split(raw, "\n") {
		switch {
		case strings.HasPrefix(line, "worktree "):
			flush()
			cur = map[string]any{"path": strings.TrimPrefix(line, "worktree ")}
		case strings.HasPrefix(line, "branch ") && cur != nil:
			ref := strings.TrimPrefix(line, "branch ")
			cur["branch"] = strings.TrimPrefix(ref, "refs/heads/")
		case strings.HasPrefix(line, "HEAD ") && cur != nil:
			cur["head"] = strings.TrimPrefix(line, "HEAD ")
		case line == "detached" && cur != nil:
			cur["detached"] = true
		}
	}
	flush()
	mainRoot := rootOr(root)
	for _, e := range entries {
		_, err := os.Stat(fmt.Sprint(e["path"]))
		e["is_main"] = err == nil && common.SamePath(fmt.Sprint(e["path"]), mainRoot) // t-9d04: one folder in any spelling
	}
	// t-e5ff: parity with server.py — a git worktree materializes only tracked
	// files, so when `.tickets/` is gitignored a non-main worktree can't see any
	// ticket dir. `git check-ignore .tickets` prints the path when ignored, empty
	// otherwise (runGitIn ignores exit status); a non-git dir yields empty ->
	// treated as visible so the common single-checkout case is never blocked.
	ticketsIgnored := runGitIn(root, "check-ignore", ".tickets") != ""
	for _, e := range entries {
		isMain, _ := e["is_main"].(bool)
		// t-6bae: a worktree with no .tickets/ of its own uses the main checkout's (t-cd06), so ignoring it hides nothing there.
		_, ownErr := os.Lstat(filepath.Join(fmt.Sprint(e["path"]), ".tickets"))
		e["tickets_visible"] = isMain || !ticketsIgnored || os.IsNotExist(ownErr)
	}
	// t-2a1c: parity with server.py — ticket-scoped physical presence mirroring
	// the daemon's handleStart guard (stat <cwd>/.tickets/<id>, must be a dir),
	// so the board gates Start on the EFFECTIVE run cwd, not just check-ignore.
	// Only computed when a ticket id is given; the main checkout is exempt (it
	// physically holds .tickets/ even when gitignored). Field absent otherwise.
	if ticketID != "" {
		for _, e := range entries {
			if isMain, _ := e["is_main"].(bool); isMain {
				e["ticket_present"] = true
				continue
			}
			e["ticket_present"] = common.TicketVisibleIn(fmt.Sprint(e["path"]), ticketID) // t-6bae: the daemon's start rule
		}
	}
	if entries == nil {
		entries = []map[string]any{}
	}
	return entries
}

// ── Live docs of a worktree-bound ticket (t-e78b) ─────────────────────────
// Mirrors server.py's annotate_live_docs / _live_worktree / _live_for_doc
// (parity-tested by tests/sprint-check-live-docs.sh). The .cockpit-cwd lock is
// agent-writable, so a bound path must be a registered non-main worktree and
// every read stays inside <worktree>/.tickets/<id>/.
var docOverlayFields = []string{"docs", "acceptance_has_items", "acceptance_unchecked",
	"models_used", "plan_has_approach", "plan_approved", "unchecked_count"}

// t-8be2: the worktree copy also owns the ticket's own fields (title is the body's first heading).
var ticketOverlayFields = []string{"status", "title", "body", "manual", "ci", "light", "quick", "tags"} // t-7a51: light; t-17be: quick; t-f38f: ci

func registeredWorktrees(root string) []map[string]any {
	out := []map[string]any{}
	for _, e := range listWorktreesBase("", root) {
		if isMain, _ := e["is_main"].(bool); isMain {
			continue
		}
		if fi, err := os.Stat(fmt.Sprint(e["path"])); err == nil && fi.IsDir() {
			out = append(out, e)
		}
	}
	sort.Slice(out, func(i, j int) bool { return fmt.Sprint(out[i]["path"]) < fmt.Sprint(out[j]["path"]) })
	return out
}

// mainOwnsTicket answers, from the ticket and its lock alone (no git, no other ticket), that no worktree can own it; cwd is
// the lock's folder, "" for none. A rule here binds the card, the doc reads and the doc writes alike.
func mainOwnsTicket(t ticket, root string) (cwd string, owns bool) {
	switch t["status"] {
	case "closed", "cancelled", "archived":
		// t-1aa7: main's terminal status is the record; a worktree copy is stale (branch_divergence still shows it).
		return "", true
	}
	if raw, err := readTicketDoc(ticketsDirForRoot(root), fmt.Sprint(t["id"])+"/.cockpit-cwd"); err == nil {
		cwd = strings.TrimSpace(string(raw))
	}
	return cwd, cwd != "" && common.SamePath(cwd, root) // t-1aa7: bound to the main checkout: no divergence guess
}

// mainOwnedDoc (t-26cc) is liveForDocFull's "not live" for the common case, reading one ticket: the rail polls docs every 5 s.
// false means "not known from one ticket", never "live". Reads only: a write always takes liveForDocFull.
func mainOwnedDoc(docFile, root string) bool {
	root = rootOr(root)
	id, _, _ := strings.Cut(filepath.ToSlash(filepath.Clean(filepath.FromSlash(docFile))), "/")
	dir := filepath.Join(ticketsDirForRoot(root), id)
	if fi, err := os.Lstat(dir); err != nil || !fi.IsDir() { // the loader does not list a linked folder
		return false
	}
	t, err := parseTicketCached(filepath.Join(dir, "ticket.md"))
	if err != nil || t["id"] != id {
		return false
	}
	_, owns := mainOwnsTicket(t, root)
	return owns
}

// boundWorktree is the registered worktree a ticket works in (its .cockpit-cwd, else its branch in progress there), whether or not that worktree
// has a copy of the ticket; nil for none.
func boundWorktree(t ticket, root string, wts []map[string]any) map[string]any {
	tid, _ := t["id"].(string)
	if t["layout"] != "folder" || tid == "" || tid == "." || tid == ".." || strings.ContainsAny(tid, "/\\") {
		return nil
	}
	cwd, mainOwns := mainOwnsTicket(t, root)
	if mainOwns {
		return nil
	}
	var cand map[string]any
	if cwd != "" {
		for _, e := range wts {
			if common.SamePath(fmt.Sprint(e["path"]), cwd) {
				cand = e
				break
			}
		}
	}
	if cand == nil {
		if d, ok := t["branch_divergence"].(map[string]any); ok && d["where"] == "worktree" && d["status"] == "in_progress" {
			for _, e := range wts {
				if e["branch"] == d["branch"] {
					cand = e
					break
				}
			}
		}
	}
	return cand
}

// liveWorktreeFull returns (<wt>/.tickets/<id> resolved, branch, the bound worktree's own path, true) for a bound ticket (t-26f9: the write path re-checks the
// unresolved .tickets and ticket folders under it).
func liveWorktreeFull(t ticket, root string, wts []map[string]any) (string, string, string, bool) {
	cand := boundWorktree(t, root, wts)
	if cand == nil {
		return "", "", "", false
	}
	tid := fmt.Sprint(t["id"])
	base, err := filepath.EvalSymlinks(filepath.Join(fmt.Sprint(cand["path"]), ".tickets"))
	if err != nil {
		return "", "", "", false
	}
	dir, err := filepath.EvalSymlinks(filepath.Join(base, tid))
	if err != nil {
		return "", "", "", false
	}
	if rel, err := filepath.Rel(base, dir); err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(os.PathSeparator)) {
		return "", "", "", false
	}
	if fi, err := os.Stat(filepath.Join(dir, "ticket.md")); err != nil || fi.IsDir() {
		return "", "", "", false
	}
	branch, _ := cand["branch"].(string)
	return dir, branch, fmt.Sprint(cand["path"]), true
}

// ── Writing a worktree-bound ticket's docs from the board (t-26f9) ─────────
// Replaces t-e78b's read-only rule: the worktree copy owns a bound ticket's docs, and the board may edit them.
// Every write is guarded by the etag the client read (sha256 of the file's exact bytes, or "absent"), so the board
// and the agent can never silently overwrite each other; the target is re-validated here, at the point of use,
// because the .cockpit-cwd lock that binds the ticket is agent-writable.
const (
	docEtagAbsent   = "absent"
	liveDocMaxBytes = 1 << 20
)

var liveDocNames = map[string]bool{"acceptance.md": true, "plan.md": true, "research.md": true}
var liveDocMu sync.Mutex

func docEtag(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

type liveDocErr struct {
	status int
	code   string
	msg    string
}

// t-5fd2: the one check of a board doc, description or status write, bound to a worktree or not. A missing or
// non-string value is refused, never written as fmt.Sprint's "<nil>"/"map[...]"; a status outside the five is refused,
// so a newline in it can never add a frontmatter line. Doc content is measured as sent, a description after TrimSpace.
func docField(payload map[string]any, key string) (string, *liveDocErr) {
	what, noun := "content", "doc"
	if key == "body" {
		what, noun = "body", "description"
	}
	v, isStr := payload[key].(string)
	if !isStr {
		return "", &liveDocErr{http.StatusBadRequest, "bad_content", what + " must be text"}
	}
	if key == "body" {
		v = strings.TrimSpace(v) // what is written is what is measured
	}
	if len(v) > liveDocMaxBytes {
		return "", &liveDocErr{http.StatusBadRequest, "too_large", "that " + noun + " is too large to save from the board"}
	}
	return v, nil
}

func statusField(payload map[string]any) (string, *liveDocErr) {
	s, isStr := payload["status"].(string)
	if !isStr || !liveTicketStatuses[s] {
		return "", &liveDocErr{http.StatusBadRequest, "bad_status", "that is not a ticket status"}
	}
	return s, nil
}

func sendFieldErr(w http.ResponseWriter, e *liveDocErr) {
	sendJSONStatus(w, map[string]any{"ok": false, "code": e.code, "error": e.msg}, e.status)
}

// liveDocTargetFrom returns the file a board write to docFile would replace in the bound worktree, or why not.
// dir is liveWorktreeFull's resolved <worktree>/.tickets/<id>; wtPath is the worktree itself.
func liveDocTargetFrom(docFile, dir, wtPath string) (rootLoc, *liveDocErr) {
	return liveTargetFrom(docFile, dir, wtPath, liveDocNames)
}

// liveTargetFrom is liveDocTargetFrom for an arbitrary exact-name allowlist (t-8be2: a bound ticket's own ticket.md).
// The Lstat checks are the policy (a plain folder, no link at all); the returned rootLoc, rooted at the worktree with the
// ticket folder as a nested root, is what makes a swap after them harmless (t-2800).
func liveTargetFrom(docFile, dir, wtPath string, names map[string]bool) (rootLoc, *liveDocErr) {
	bad := &liveDocErr{http.StatusBadRequest, "bad_doc", "that doc can't be written from the board"}
	parts := strings.Split(docFile, "/")
	// The raw name, compared exactly: NTFS ignores a trailing dot or space and treats `:` as a stream, so a
	// normalised comparison would let `plan.md.`, `plan.md::$DATA` or `TICKET~1.MD` through.
	if strings.ContainsAny(docFile, "\\:\x00") || len(parts) != 2 || parts[0] == "" || parts[0] == "." || parts[0] == ".." {
		return rootLoc{}, bad
	}
	name := strings.ToLower(parts[1])
	if !names[name] {
		return rootLoc{}, bad
	}
	trust := &liveDocErr{http.StatusForbidden, "unsafe_path", "that ticket folder is not a plain folder inside its worktree"}
	realWT, err := filepath.EvalSymlinks(wtPath)
	if err != nil {
		return rootLoc{}, trust
	}
	ticketsDir := filepath.Join(wtPath, ".tickets")
	tDir := filepath.Join(ticketsDir, parts[0])
	for _, q := range []string{ticketsDir, tDir} {
		fi, err := os.Lstat(q)
		if err != nil || !fi.IsDir() || fi.Mode()&(os.ModeSymlink|os.ModeIrregular) != 0 {
			return rootLoc{}, trust // a symlink or a junction (reparse point), however Lstat reports it
		}
	}
	// Belt and braces: the resolved folder must be exactly where the worktree says it is.
	if !common.SamePath(dir, filepath.Join(realWT, ".tickets", parts[0])) {
		return rootLoc{}, trust
	}
	target := rootLoc{dir: wtPath, sub: ".tickets/" + parts[0], rel: name}
	if fi, err := target.lstat(); err == nil && !fi.Mode().IsRegular() {
		return rootLoc{}, trust
	}
	return target, nil
}

// liveDocEtagOf is "absent" ONLY when the file does not exist: any other read error (permissions, a Windows sharing
// violation) must not read as absent, or a write with base_hash "absent" would bypass the guard.
func liveDocEtagOf(target rootLoc) (string, error) {
	raw, err := target.read()
	if errors.Is(err, os.ErrNotExist) {
		return docEtagAbsent, nil
	}
	if err != nil {
		return "", err
	}
	return docEtag(raw), nil
}

// writeLiveDoc handles POST /api/doc/<doc> for a worktree-bound ticket. handled is false for an unbound one.
func writeLiveDoc(docFile string, payload map[string]any, root string) (handled bool, status int, res map[string]any) {
	dir, _, wtPath, live := liveForDocFull(docFile, root)
	if !live {
		return false, 0, nil
	}
	fail := func(st int, code, msg string) (bool, int, map[string]any) {
		return true, st, map[string]any{"ok": false, "code": code, "error": msg}
	}
	target, derr := liveDocTargetFrom(docFile, dir, wtPath)
	if derr != nil {
		return fail(derr.status, derr.code, derr.msg)
	}
	content, ferr := docField(payload, "content")
	if ferr != nil {
		return fail(ferr.status, ferr.code, ferr.msg)
	}
	base, _ := payload["base_hash"].(string)
	liveDocMu.Lock()
	defer liveDocMu.Unlock()
	cur, rerr := liveDocEtagOf(target)
	if rerr != nil {
		return fail(http.StatusInternalServerError, "read_failed", "couldn't read "+target.base()+" to check it hasn't changed — is another program holding it open? Try again")
	}
	if base == "" || base != cur {
		return fail(http.StatusConflict, "stale", target.base()+" changed since you read it — reload it and try again")
	}
	data := []byte(strings.TrimSpace(content) + "\n")
	if err := target.atomicWrite(data); err != nil {
		return fail(http.StatusInternalServerError, "write_failed", "couldn't save "+target.base()+" — is another program holding it open? Try again")
	}
	return true, http.StatusOK, map[string]any{"ok": true, "etag": docEtag(data)}
}

// ── Writing a worktree-bound ticket's own fields from the board (t-8be2) ───
// Tested by tests/sprint-check-live-ticket.sh. The worktree copy owns a
// bound ticket's status, Description and options too. status and the options are single-field edits of the bytes on disk at that
// moment; a body save is guarded by base_hash like a doc. ACTIVE follows tkt's per-checkout file.
var liveTicketNames = map[string]bool{"ticket.md": true}
var liveTicketStatuses = map[string]bool{"open": true, "in_progress": true, "closed": true, "cancelled": true, "archived": true}
var liveStatusLineRe = regexp.MustCompile(`^(status:[ \t]*)(\S+)([ \t\r]*)$`)

// liveSafe: a bound ticket's folder is plain (no link or junction at .tickets, the ticket folder or ticket.md). Reads
// (the overlay, a doc's text) require it, because the board must not show a file outside the worktree through a link
// an agent made; a write re-checks on its own and answers 403.
func liveSafe(id, dir, wtPath string) bool {
	_, derr := liveTargetFrom(id+"/ticket.md", dir, wtPath, liveTicketNames)
	return derr == nil
}

// liveClosedMarker is tkt's close marker (t-dec8): `closed: <UTC time>` while closed, none otherwise. The
// pre-commit hook blocks a staged ticket.md that says `status: closed` without it.
func liveClosedMarker(lines []string, status string) []string {
	out := make([]string, 0, len(lines)+1)
	for _, ln := range lines {
		if !strings.HasPrefix(ln, "closed:") {
			out = append(out, ln)
		}
	}
	if status == "closed" {
		out = append(out, "closed: "+time.Now().UTC().Format("2006-01-02T15:04:05Z"))
	}
	return out
}

// liveBodyOf is the Description as /api/tickets shows it: everything after the frontmatter, trimmed.
func liveBodyOf(text string) string {
	if m := frontmatterRe.FindStringIndex(text); m != nil {
		text = text[m[1]:]
	}
	return strings.ToValidUTF8(strings.TrimSpace(text), "\uFFFD")
}

// liveActivePath is <worktree>/.tickets/ACTIVE when it is safe to write or remove (absent or a plain file).
func liveActivePath(wtPath string) (rootLoc, bool) {
	p := rootLoc{dir: wtPath, sub: ".tickets", rel: "ACTIVE"}
	if fi, err := p.lstat(); err == nil && !fi.Mode().IsRegular() {
		return rootLoc{}, false
	}
	return p, true
}

// liveSetActive is tkt's set_active / clear_active_if on the worktree's own file.
func liveSetActive(active rootLoc, id, status string) error {
	if status == "in_progress" {
		return active.atomicWrite([]byte(id + "\n"))
	}
	raw, err := active.read()
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if strings.TrimSpace(string(raw)) == id {
		return active.remove()
	}
	return nil
}

// writeLiveTicket handles POST /api/ticket/<id>/{status,manual,ci,body} for a worktree-bound ticket. handled is false
// for an unbound one (the caller then writes main's copy as before).
func writeLiveTicket(id, kind string, payload map[string]any, root string) (handled bool, status int, res map[string]any) {
	dir, _, wtPath, live := liveForDocFull(id+"/ticket.md", root)
	if !live {
		return false, 0, nil
	}
	fail := func(st int, code, msg string) (bool, int, map[string]any) {
		return true, st, map[string]any{"ok": false, "code": code, "error": msg}
	}
	target, derr := liveTargetFrom(id+"/ticket.md", dir, wtPath, liveTicketNames)
	if derr != nil {
		return fail(derr.status, derr.code, derr.msg)
	}
	var newStatus, oldStatus, newBody string
	var active rootLoc
	switch kind {
	case "status":
		var ferr *liveDocErr
		if newStatus, ferr = statusField(payload); ferr != nil {
			return fail(ferr.status, ferr.code, ferr.msg)
		}
		var ok bool
		if active, ok = liveActivePath(wtPath); !ok {
			return fail(http.StatusForbidden, "unsafe_path", "that worktree's ACTIVE file is not a plain file")
		}
	case "body":
		var ferr *liveDocErr
		if newBody, ferr = docField(payload, "body"); ferr != nil {
			return fail(ferr.status, ferr.code, ferr.msg)
		}
	}
	liveDocMu.Lock()
	defer liveDocMu.Unlock()
	raw, rerr := target.read()
	if errors.Is(rerr, os.ErrNotExist) {
		return fail(http.StatusNotFound, "not_found", "that ticket has no ticket.md in its worktree")
	}
	if rerr != nil {
		return fail(http.StatusInternalServerError, "read_failed", "couldn't read ticket.md — is another program holding it open? Try again")
	}
	text := string(raw)
	m := frontmatterRe.FindStringSubmatchIndex(text)
	if m == nil {
		return fail(http.StatusConflict, "bad_ticket", "that ticket.md has no frontmatter")
	}
	var updated string
	switch kind {
	case "body":
		base, _ := payload["base_hash"].(string)
		if base == "" || base != docEtag(raw) {
			return fail(http.StatusConflict, "stale", "ticket.md changed since you read it — reload it and try again")
		}
		updated = text[:m[1]] + newBody + "\n"
	case "status":
		lines := strings.Split(text[m[2]:m[3]], "\n")
		found := false
		for i, ln := range lines {
			if sm := liveStatusLineRe.FindStringSubmatch(ln); sm != nil {
				oldStatus = sm[2]
				lines[i] = sm[1] + newStatus + sm[3]
				found = true
				break
			}
		}
		if !found {
			return fail(http.StatusConflict, "bad_ticket", "that ticket.md has no status line")
		}
		updated = text[:m[2]] + strings.Join(liveClosedMarker(lines, newStatus), "\n") + text[m[3]:]
	case "tags": // t-37e8: the route validated payload["tags"] ([]string); check again, this writes a file
		tags, ok := payload["tags"].([]string)
		if !ok {
			return fail(http.StatusBadRequest, "bad_tags", "tags must be a list of text")
		}
		if _, err := normalizeTags(strings.Join(tags, ",")); err != nil {
			return fail(http.StatusBadRequest, "bad_tags", err.Error())
		}
		updated = text[:m[2]] + strings.Join(setTagsLine(strings.Split(text[m[2]:m[3]], "\n"), tags), "\n") + text[m[3]:]
	default: // "manual" (t-51c6) or "ci" (t-f38f): the same boolean line, named by kind
		updated = text[:m[2]] + strings.Join(setBoolFrontmatter(strings.Split(text[m[2]:m[3]], "\n"), kind, boolValue(payload[kind])), "\n") + text[m[3]:]
	}
	data := []byte(updated)
	if updated == text {
		data = raw
	}
	var werr error
	if updated != text {
		werr = target.atomicWrite(data)
	}
	if werr == nil && kind == "status" {
		werr = liveSetActive(active, id, newStatus)
	}
	if werr != nil {
		return fail(http.StatusInternalServerError, "write_failed", "couldn't save ticket.md — is another program holding it open? Try again")
	}
	if kind == "status" && updated != text {
		emitStatusChanged(id, oldStatus, newStatus, root)
	}
	out := map[string]any{"ok": true, "etag": docEtag(data)}
	// t-cb0a: Done/Discard on a worktree's own copy (gitignored .tickets/) must reach main, as tkt close does: the same
	// copy_ticket_back, through tkt. Still under liveDocMu, so no board write lands mid-copy. Never fails the write.
	if kind == "status" && updated != text && (newStatus == "closed" || newStatus == "cancelled") {
		cb := runTkt(wtPath, []string{"copy-back", id})
		if msg, _ := cb["output"].(string); cb["ok"] != true || strings.Contains(msg, "warning:") {
			out["warning"] = "status saved, but main's copy was not updated: " + strings.TrimSpace(msg)
		}
	}
	if kind != "body" {
		// The page keeps its text and its etag as a pair: hand back the Description this etag describes, so a later
		// edit never starts from older text under a newer etag.
		out["body"] = liveBodyOf(updated)
	}
	return true, http.StatusOK, out
}

func annotateLiveDocs(tickets []ticket, root string) {
	root = rootOr(root)
	if !anyLiveCandidate(tickets, root) {
		return // t-c21a: /api/tickets is polled; no bound ticket, no git call
	}
	wts := registeredWorktrees(root)
	if len(wts) == 0 {
		return
	}
	for _, t := range tickets {
		dir, branch, wtPath, ok := liveWorktreeFull(t, root, wts)
		if !ok || !liveSafe(fmt.Sprint(t["id"]), dir, wtPath) {
			continue
		}
		// Read the bytes BEFORE parsing: an etag older than the text shown can only make a save stale, never let
		// it overwrite a newer write.
		raw, rerr := readTicketFile(filepath.Join(dir, "ticket.md"))
		if rerr != nil {
			continue
		}
		w, err := parseTicket(filepath.Join(dir, "ticket.md"))
		if err != nil {
			continue
		}
		for _, k := range docOverlayFields {
			t[k] = w[k]
		}
		for _, k := range ticketOverlayFields {
			t[k] = w[k]
		}
		t["ticket_etag"] = docEtag(raw)
		t["docs_from"] = map[string]any{"branch": branch}
	}
}

// anyLiveCandidate (t-c21a) is liveWorktreeFull's two ways to a worktree, read without git: an open or in-progress folder
// ticket bound by .cockpit-cwd to a linked worktree of this repository (its .git file, as t-2906's linkedWorktreeOf), or one
// whose divergence scan found it in progress on a worktree branch. A main checkout whose .git is not a folder keeps the git
// listing: its worktrees' .git files point elsewhere.
func anyLiveCandidate(tickets []ticket, root string) bool {
	gitDir := filepath.Join(root, ".git")
	if fi, err := os.Stat(gitDir); err != nil || !fi.IsDir() {
		return true
	}
	wtDir, tdir := filepath.Join(gitDir, "worktrees"), ticketsDirForRoot(root)
	for _, t := range tickets {
		id, _ := t["id"].(string)
		if t["layout"] != "folder" || id == "" {
			continue
		}
		switch t["status"] {
		case "closed", "cancelled", "archived":
			continue
		}
		if d, ok := t["branch_divergence"].(map[string]any); ok && d["where"] == "worktree" && d["status"] == "in_progress" {
			return true
		}
		if raw, err := readTicketDoc(tdir, id+"/.cockpit-cwd"); err == nil {
			if cwd := strings.TrimSpace(string(raw)); cwd != "" && linkedWorktreeOf(cwd, wtDir) {
				return true
			}
		}
	}
	return false
}

// liveForDocFull computes a doc's ticket binding exactly like /api/tickets (full
// load + divergence, so the TTL-cached scan is never seeded with a partial set).
// Doc writes always come here; a doc read skips it when mainOwnedDoc answers.
func liveForDocFull(docFile, root string) (string, string, string, bool) {
	root = rootOr(root)
	parts := strings.Split(filepath.ToSlash(filepath.Clean(filepath.FromSlash(docFile))), "/")
	if len(parts) == 0 || parts[0] == "" {
		return "", "", "", false
	}
	tickets := loadTickets(root)
	annotateBranchDivergence(tickets, root)
	for _, t := range tickets {
		if t["id"] == parts[0] {
			wts := registeredWorktrees(root)
			if len(wts) == 0 {
				return "", "", "", false
			}
			return liveWorktreeFull(t, root, wts)
		}
	}
	return "", "", "", false
}

// ── Worktree holds (t-2241) ───────────────────────────────────────────────
// Tested by tests/sprint-check-worktree-holds.sh: which non-main worktrees another ticket
// still needs — bound via .cockpit-cwd and not done ("in progress"), dirty ignoring runtime noise
// ("uncommitted changes"), or unmerged ("branch not merged"). The requesting
// ticket's own worktree is marked own and never held.

func isWorktreeNoise(path string) bool {
	return isCanonRuntimePath(path) || path[strings.LastIndex(path, "/")+1:] == "cockpit-sessions.md"
}

// isCanonSkillsLink: t-07a8 — canon links its skills into every worktree it
// creates, so a project that does not gitignore them sees UNTRACKED
// .agents/skills and .claude/skills (a Windows junction lists its contents
// under --untracked-files=all). That is canon's own, not user work. Only an
// untracked entry at exactly those paths; a tracked or modified file there, or
// a sibling like .claude/notes.md, still counts. Known trade-off: the prefix
// match also hides a user's NEW untracked file inside a tracked, project-local
// skills directory; the junction case needs the prefix, and the hold only
// guards against offering a worktree that carries work, which reuse does not
// destroy. Parity with server.py's
// _is_canon_skills_link.
func isCanonSkillsLink(status, path string) bool {
	if status != "??" {
		return false
	}
	for _, d := range []string{".agents/skills", ".claude/skills"} {
		if path == d || strings.HasPrefix(path, d+"/") {
			return true
		}
	}
	return false
}

func worktreeDirty(path string) bool {
	out, _, err := gitOutIn(path, 10*time.Second, "status", "--porcelain=v1", "-z", "--untracked-files=all")
	if err != nil {
		return false
	}
	tokens := strings.Split(out, "\x00")
	for i := 0; i < len(tokens); i++ {
		entry := tokens[i]
		if len(entry) < 4 {
			continue
		}
		if strings.ContainsAny(entry[:2], "RC") {
			i++
		}
		if !isWorktreeNoise(entry[3:]) && !isCanonSkillsLink(entry[:2], entry[3:]) && !(entry[3:] == "HANDOFF.md" && handoffBlockOnly(path, entry[:2])) {
			return true
		}
	}
	return false
}

// ticketFM returns the status from a ticket.md's frontmatter;
// ok is false when the file is missing or has no frontmatter.
func ticketFM(tdir, id string) (string, bool) {
	raw, err := readTicketDoc(tdir, id+"/ticket.md")
	if err != nil {
		return "", false
	}
	if frontmatterRe.FindStringSubmatch(string(raw)) == nil {
		return "", false
	}
	return frontmatterStatus(string(raw)), true
}

func annotateWorktreeHolds(entries []map[string]any, ticketID, root string) {
	hasOther := false
	for _, e := range entries {
		if isMain, _ := e["is_main"].(bool); !isMain {
			hasOther = true
		}
	}
	if !hasOther {
		return
	}
	tdir := ticketsDirForRoot(root)
	bound := map[string][]string{}
	mainStatus := map[string]string{}
	dirs, _ := os.ReadDir(tdir)
	names := []string{}
	for _, d := range dirs {
		if d.IsDir() {
			names = append(names, d.Name())
		}
	}
	sort.Strings(names)
	for _, id := range names {
		st, ok := ticketFM(tdir, id)
		if !ok {
			continue
		}
		mainStatus[id] = st
		if raw, err := readTicketDoc(tdir, id+"/.cockpit-cwd"); err == nil {
			if cwd := strings.TrimSpace(string(raw)); cwd != "" {
				k := common.ResolvedKey(cwd)
				bound[k] = append(bound[k], id)
			}
		}
	}
	for _, e := range entries {
		if isMain, _ := e["is_main"].(bool); isMain {
			continue
		}
		path := fmt.Sprint(e["path"])
		branch, _ := e["branch"].(string)
		// A deleted worktree folder still appears in `git worktree list` (marked
		// prunable) until `git worktree prune`; with no folder it reads as clean and
		// merged, i.e. falsely free. Nobody can use it.
		if fi, err := os.Stat(path); err != nil || !fi.IsDir() {
			e["held_by"] = map[string]any{"ticket": "", "reason": "folder missing"}
			continue
		}
		binders := bound[common.ResolvedKey(path)]
		statusOf := func(id string) string {
			if st, ok := ticketFM(filepath.Join(path, ".tickets"), id); ok && st != "" {
				return st
			}
			return mainStatus[id]
		}
		active := []string{}
		for _, id := range binders {
			if st := statusOf(id); st != "closed" && st != "cancelled" {
				active = append(active, id)
			}
		}
		named := ""
		// t-8be9: tkt land's worktree is on land/<id>; it is that ticket's by name even when its .cockpit-cwd binding is gone
		for _, prefix := range []string{"sprint/", "land/"} {
			if id := strings.TrimPrefix(branch, prefix); id != branch {
				if _, ok := mainStatus[id]; ok {
					named = id
				}
			}
		}
		if ticketID != "" {
			own := named == ticketID
			for _, list := range [][]string{active, binders} {
				for _, id := range list {
					own = own || id == ticketID
				}
			}
			// Another ticket actively running here always wins over a mere binding.
			for _, id := range active {
				own = own && id == ticketID
			}
			if own {
				e["own"] = true
				continue
			}
			kept := []string{}
			for _, id := range active {
				if id != ticketID {
					kept = append(kept, id)
				}
			}
			active = kept
		}
		reason, holder := "", ""
		switch {
		case len(active) > 0:
			reason, holder = "in progress", active[0]
		default:
			owner := named
			if len(binders) > 0 {
				owner = binders[0]
			}
			head, _ := e["head"].(string)
			if worktreeDirty(path) {
				reason, holder = "uncommitted changes", owner
			} else if head != "" {
				if _, merged := gitCtx(root, "merge-base", "--is-ancestor", head, "HEAD"); !merged {
					reason, holder = "branch not merged", owner
				}
			}
		}
		if reason != "" {
			e["held_by"] = map[string]any{"ticket": holder, "reason": reason}
		}
	}
}

// cockpitDocs (t-1357) reads a cockpit ticket's plan.md / acceptance.md /
// HANDOFF.md from the WORKTREE the session runs in, not the board's main
// checkout. A worktree sprint writes those on its own branch, so the main
// .tickets/<id>/ shows only the committed ticket.md; the cockpit rail should
// reflect the tree the agent is actually editing. Returns ok=false (caller ->
// 400) when cwd is not a real registered worktree — the board never reads an
// arbitrary client-supplied directory (same trust model as the daemon's
// resolveSpawnCwd). Read-only; each doc path is contained under <cwd>/.tickets.
// Behaviour pinned by tests/sprint-check-api.sh.
func cockpitDocs(ticketID, cwd string) (map[string]any, bool) {
	cwdReal, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return nil, false
	}
	// t-1780: run from cwdReal itself, not the global projectRoot — `git
	// worktree list` reports every sibling of whichever repo it's run inside,
	// so this is correct for any project without a separate ?project= lookup.
	isWorktree := false
	for _, e := range listWorktreesBase("", cwdReal) {
		if common.SamePath(fmt.Sprint(e["path"]), cwdReal) { // t-9d04
			isWorktree = true
			break
		}
	}
	if !isWorktree {
		return nil, false
	}
	// t-2800: the worktree is the root, so a .tickets or ticket folder linked out of it is refused at the read
	read := func(rel string) any {
		clean := filepath.Clean(filepath.FromSlash(rel))
		if filepath.IsAbs(clean) || clean == ".." || strings.HasPrefix(clean, ".."+string(os.PathSeparator)) {
			return nil
		}
		b, err := (rootLoc{dir: cwdReal, sub: ".tickets", rel: clean}).read()
		if err != nil {
			return nil
		}
		return string(b)
	}
	// t-e371: + the gates' reports, which the Sprint progress card reads for a verdict no event recorded
	out := map[string]any{}
	folder := false
	if fi, err := (rootLoc{dir: cwdReal, sub: ".tickets", rel: ticketID}).stat(); err == nil && fi.IsDir() {
		folder = true
	}
	for _, slug := range []string{"plan", "acceptance", "spec-review", "review-notes", "eval-report"} {
		if folder {
			out[slug] = read(ticketID + "/" + slug + ".md")
		} else {
			out[slug] = read(ticketID + "-" + slug + ".md")
		}
	}
	var handoff any
	if b, err := (rootLoc{dir: cwdReal, rel: "HANDOFF.md"}).read(); err == nil {
		handoff = string(b)
	}
	out["handoff"] = handoff
	return out, true
}

// isCanonRuntimePath reports whether a git-porcelain path (repo-root-relative,
// forward-slashed) is one of canon's own per-machine runtime files under
// .tickets/ that churn every session (t-2f53): .tickets/ACTIVE and any
// .tickets/**/.cockpit-* (.cockpit-cwd/.cockpit-agent/.cockpit-session-id).
// These must not count as user "uncommitted changes" in the carry-over warning.
// Parity with server.py's _is_canon_runtime_path.
func isCanonRuntimePath(path string) bool {
	p := strings.ReplaceAll(strings.Trim(strings.TrimSpace(path), "\""), "\\", "/")
	if p == ".tickets/ACTIVE" {
		return true
	}
	if strings.HasPrefix(p, ".tickets/") {
		base := p[strings.LastIndex(p, "/")+1:]
		if strings.HasPrefix(base, ".cockpit-") {
			return true
		}
	}
	return false
}

// mainDirtyIgnoringRuntime computes main_dirty for the worktree carry-over
// warning, ignoring canon-owned runtime files (t-2f53). --untracked-files=all
// so a fresh/untracked runtime file lists individually (default porcelain
// collapses a fully-untracked dir to "?? dir/", hiding it); a deleted tracked
// runtime file lists individually regardless. A porcelain line is "XY <path>"
// (2 status chars + space), so the path starts at index 3. Parity with
// server.py's _main_dirty_ignoring_runtime. t-1780: root scopes this to the
// requesting tab's own project.
func mainDirtyIgnoringRuntime(root string) bool {
	status := runGitIn(root, "status", "--porcelain", "--untracked-files=all")
	for _, line := range strings.Split(status, "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		path := line
		if len(line) > 3 {
			path = line[3:]
		}
		if !isCanonRuntimePath(path) {
			return true
		}
	}
	return false
}

// (t-cd06 amendment) — the daemon owns writing that file and already ignores
// a locked ticket's requested cwd; this just lets the board warn before the
// choice is made for an in_progress ticket's first resume, since a worktree
// checkout only carries committed history.
// t-1780: root scopes this to the requesting tab's own project.
func worktreeLockStatus(ticketID, root string) map[string]any {
	var cwd any
	if b, err := readTicketDoc(ticketsDirForRoot(root), ticketID+"/.cockpit-cwd"); err == nil {
		if trimmed := strings.TrimSpace(string(b)); trimmed != "" {
			cwd = trimmed
		}
	}
	dirty := mainDirtyIgnoringRuntime(root)
	return map[string]any{"locked": cwd != nil, "cwd": cwd, "main_dirty": dirty}
}

// worktreeUnlock clears a ticket's worktree lock — both .cockpit-cwd and
// .cockpit-session-id (t-fe3c; t-9203) — parity with server.py's worktree_unlock. The daemon reuses that persisted cwd for every
// start of an in_progress ticket and ignores the client's request, so deleting
// it is the only way to redirect a ticket to a different worktree (or the main
// checkout) — e.g. one locked to a worktree that can't see .tickets/ (t-e5ff).
// Advisory + reversible; a running session is unaffected. Idempotent. A real
// delete failure (permissions, read-only fs) is reported as ok:false rather
// than silently claimed as success (review finding, t-fe3c) — matches
// server.py, where unlink()'s exception isn't swallowed either.
// t-1780: root scopes this to the requesting tab's own project — a stale
// global ticketsDir meant unlocking a non-primary project's ticket looked in
// the wrong project's .tickets/ and silently no-op'd.
func worktreeUnlock(ticketID, root string) map[string]any {
	// t-9203: clear BOTH .cockpit-cwd AND .cockpit-session-id. Clearing the cwd
	// alone lets the next start re-resolve the directory, but the persisted
	// session id would still make claude --resume (or pi continue) the prior
	// conversation *in the new directory* — the cross-dir reattach the daemon's
	// invariant forbids. Dropping the session id too means the next Start is a
	// genuinely fresh session in the worktree the user picks next.
	// Gate each on "regular file" (not just stat success) — matches Python's
	// is_file() (false for a directory), so a directory at either path yields
	// unlocked:false without an os.Remove attempt (parity, t-fe3c).
	td := ticketsDirForRoot(root)
	paths := []string{
		filepath.Join(td, ticketID, ".cockpit-cwd"),
		filepath.Join(td, ticketID, ".cockpit-session-id"),
	}
	unlocked := false
	for _, p := range paths {
		info, err := os.Stat(p)
		if err != nil || info.IsDir() {
			continue
		}
		if err := os.Remove(p); err != nil {
			return map[string]any{"ok": false, "error": err.Error()}
		}
		unlocked = true
	}
	return map[string]any{"ok": true, "unlocked": unlocked}
}

// createWorktree assumes branch already passed validBranchName (checked by
// the caller, which 400s on malformed input before this runs — mirrors
// server.py's create_worktree/_valid_branch_name split). t-1780: root scopes
// this to the requesting tab's own project.
func createWorktree(branch, root string) map[string]any {
	root = rootOr(root)
	siblingRoot := filepath.Join(filepath.Dir(root), filepath.Base(root)+"-worktrees")
	path := filepath.Join(siblingRoot, strings.ReplaceAll(branch, "/", "-"))
	if exists(path) {
		return map[string]any{"ok": false, "error": "path already exists"}
	}
	if err := os.MkdirAll(siblingRoot, 0o755); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	run := func(args ...string) error {
		cmd := exec.Command("git", args...)
		cmd.Dir = root
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("%s", strings.TrimSpace(stderr.String()))
		}
		return nil
	}
	if err := run("worktree", "add", path, "-b", branch); err != nil {
		if err2 := run("worktree", "add", path, branch); err2 != nil {
			msg := err2.Error()
			if len(msg) > 500 {
				msg = msg[:500]
			}
			return map[string]any{"ok": false, "error": msg}
		}
	}
	copied := copyWorktreeIncludeFiles(path, root)
	linkSkillsIntoWorktree(path)
	return map[string]any{"ok": true, "path": path, "branch": branch, "worktreeinclude_copied": copied}
}

// ── Commit a ticket before branching (t-d254) ────────────────────────────
// Tested by tests/sprint-check-ticket-commit.sh: GET
// classifies the ticket's uncommitted files, POST commits a chosen subset
// path-scoped (`--only`), re-deriving eligibility itself rather than trusting
// the client's list.
var ticketCommitIDRe = regexp.MustCompile(`^t-[a-z0-9]{4}$`)

const otherDirtyCap = 20

// gitOutIn is runGitIn without the trim (porcelain lines start with a space)
// and with the exit status, which runGitIn discards. GIT_TERMINAL_PROMPT=0: the
// board has no terminal, so a credential prompt must fail, not hang.
func gitOutIn(root string, timeout time.Duration, args ...string) (string, string, error) {
	return gitOutEnv(root, timeout, nil, args...)
}

func gitOutEnv(root string, timeout time.Duration, env []string, args ...string) (string, string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", args...)
	cmd.Dir = root
	cmd.Env = append(append(os.Environ(), "GIT_TERMINAL_PROMPT=0"), env...)
	var out, errb bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errb
	err := cmd.Run()
	if ctx.Err() == context.DeadlineExceeded {
		err = ctx.Err()
	}
	return out.String(), errb.String(), err
}

func ticketCommitBlocked(root string) string {
	if runGitIn(root, "rev-parse", "--is-inside-work-tree") != "true" {
		return "not a git repository"
	}
	if runGitIn(root, "check-ignore", ".tickets") != "" {
		return ".tickets/ is gitignored"
	}
	if runGitIn(root, "rev-parse", "-q", "--verify", "HEAD") == "" {
		return "the repository has no commits yet"
	}
	if _, _, err := gitOutIn(root, 10*time.Second, "symbolic-ref", "-q", "HEAD"); err != nil {
		return "HEAD is detached"
	}
	for _, marker := range []string{"MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"} {
		p := runGitIn(root, "rev-parse", "--git-path", marker)
		if p == "" {
			continue
		}
		if !filepath.IsAbs(p) {
			p = filepath.Join(root, p)
		}
		if exists(p) {
			return "a merge, rebase or cherry-pick is in progress"
		}
	}
	return ""
}

// inHead: is path in the last commit. whitespaceOnlyChange (t-b59d): path (already in HEAD) differs from HEAD
// in whitespace only (trailing spaces, the amount of space between words, CR/LF endings). The diff OUTPUT
// decides (`-b --numstat` prints nothing for such a change), not an exit status. A failed git call counts as
// a real change, so nothing is hidden by accident. Parity with server.py's _whitespace_only_change.
func inHead(path, root string) bool {
	_, _, err := gitOutIn(root, 10*time.Second, "cat-file", "-e", "HEAD:"+path)
	return err == nil
}

func whitespaceOnlyChange(path, root string) bool {
	out, _, err := gitOutIn(root, 10*time.Second, "diff", "-b", "--numstat", "HEAD", "--", path)
	return err == nil && strings.TrimSpace(out) == ""
}

func ticketCommitPlan(ticketID, root string) map[string]any {
	root = rootOr(root)
	required, recommended, optional, other := []string{}, []string{}, []string{}, []string{}
	plan := map[string]any{"required": required, "recommended": recommended, "optional": optional,
		"other_dirty": other, "other_dirty_count": 0, "message": "", "blocked": ticketCommitBlocked(root),
		"ticket_in_head": false}
	if b := plan["blocked"]; b == "not a git repository" || b == ".tickets/ is gitignored" {
		return plan
	}
	out, _, err := gitOutIn(root, 10*time.Second, "status", "--porcelain=v1", "-z", "--untracked-files=all")
	if err != nil {
		plan["blocked"] = "git status failed"
		return plan
	}
	prefix := ".tickets/" + ticketID + "/"
	untrackedRequired := false
	tokens := strings.Split(out, "\x00")
	for i := 0; i < len(tokens); i++ {
		entry := tokens[i]
		if len(entry) < 4 {
			continue
		}
		xy, path := entry[:2], entry[3:]
		if strings.ContainsAny(xy, "RC") {
			i++ // -z puts a rename/copy's source path in the next token
		}
		switch {
		case strings.HasPrefix(path, prefix):
			name := path[strings.LastIndex(path, "/")+1:]
			if name == "cockpit-sessions.md" || strings.HasPrefix(name, ".cockpit-") {
				optional = append(optional, path)
			} else if xy != "??" && inHead(path, root) && whitespaceOnlyChange(path, root) {
				continue // t-b59d: a committed file with a whitespace-only edit needs no commit
			} else {
				required = append(required, path)
				untrackedRequired = untrackedRequired || xy == "??"
			}
		case path == ".tickets/.gitignore":
			recommended = append(recommended, path)
		default:
			other = append(other, path)
		}
	}
	sort.Strings(required)
	sort.Strings(recommended)
	sort.Strings(optional)
	sort.Strings(other)
	plan["ticket_in_head"] = inHead(prefix+"ticket.md", root) // t-b59d: a new worktree has the last committed version
	plan["required"], plan["recommended"], plan["optional"] = required, recommended, optional
	plan["other_dirty_count"] = len(other)
	if len(other) > otherDirtyCap {
		other = other[:otherDirtyCap]
	}
	plan["other_dirty"] = other
	if len(required) > 0 {
		verb := "update"
		if untrackedRequired {
			verb = "add"
		}
		plan["message"] = "chore: " + verb + " ticket " + ticketID
	}
	return plan
}

// ticketCommit returns (json, http status), like server.py's ticket_commit.
func ticketCommit(ticketID string, raw any, root string) (map[string]any, int) {
	root = rootOr(root)
	fail := func(msg string, status int) (map[string]any, int) {
		return map[string]any{"ok": false, "error": msg}, status
	}
	list, ok := raw.([]any)
	if !ok || len(list) == 0 {
		return fail("paths must be a non-empty list", http.StatusBadRequest)
	}
	seen := map[string]bool{}
	for _, v := range list {
		s, ok := v.(string)
		if !ok {
			return fail("paths must be a non-empty list", http.StatusBadRequest)
		}
		seen[s] = true
	}
	chosen := make([]string, 0, len(seen))
	for s := range seen {
		chosen = append(chosen, s)
	}
	sort.Strings(chosen)
	plan := ticketCommitPlan(ticketID, root)
	if b, _ := plan["blocked"].(string); b != "" {
		return fail(b, http.StatusConflict)
	}
	required := plan["required"].([]string)
	if len(required) == 0 {
		return fail("the ticket has no uncommitted files", http.StatusConflict)
	}
	eligible := map[string]bool{}
	for _, k := range []string{"required", "recommended", "optional"} {
		for _, p := range plan[k].([]string) {
			eligible[p] = true
		}
	}
	var bad, missing []string
	for _, p := range chosen {
		if !eligible[p] {
			bad = append(bad, p)
		}
	}
	if len(bad) > 0 {
		if len(bad) > 5 {
			bad = bad[:5]
		}
		return fail("not eligible for this commit: "+strings.Join(bad, ", "), http.StatusBadRequest)
	}
	for _, p := range required {
		if !seen[p] {
			missing = append(missing, p)
		}
	}
	if len(missing) > 0 {
		if len(missing) > 5 {
			missing = missing[:5]
		}
		return fail("required files missing: "+strings.Join(missing, ", "), http.StatusBadRequest)
	}
	if _, _, err := gitOutIn(root, 10*time.Second, append([]string{"add", "-A", "--"}, chosen...)...); err != nil {
		return fail("git add failed", http.StatusInternalServerError)
	}
	message := plan["message"].(string)
	stdout, stderr, err := gitOutIn(root, 120*time.Second, append([]string{"commit", "--only", "-m", message, "--"}, chosen...)...)
	if err == context.DeadlineExceeded {
		return fail("git commit timed out (a commit hook may be slow)", http.StatusInternalServerError)
	}
	if err != nil {
		msg := strings.TrimSpace(stderr + stdout)
		if len(msg) > 800 {
			msg = msg[len(msg)-800:]
		}
		if msg == "" {
			msg = "git commit failed"
		}
		return fail(msg, http.StatusInternalServerError)
	}
	return map[string]any{"ok": true, "commit": runGitIn(root, "rev-parse", "--short", "HEAD"),
		"committed": chosen, "message": message}, http.StatusOK
}

// linkSkillsIntoWorktree links a freshly-created worktree to CURRENT canon: the skill mirrors (t-f99b, t-9e55) and, since
// t-74d8, the gate agents. The rule is common.LinkWorktree, shared with the daemon's session start and kept equal to
// skills.sh link-worktree by tests/worktree-links-parity.sh. Done in Go, not by shelling out, because the board may run
// without bash on PATH on Windows. Best-effort; non-fatal.
func linkSkillsIntoWorktree(path string) {
	common.LinkWorktree(filepath.Dir(toolsDir), path)
}

func worktreeIncludePatterns(root string) []string {
	data, err := (rootLoc{dir: root, rel: ".worktreeinclude"}).readMax(ticketFileMax) // t-f172
	if err != nil {
		return nil
	}
	var patterns []string
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		if line != "" && !strings.HasPrefix(line, "#") {
			patterns = append(patterns, line)
		}
	}
	return patterns
}

// copyWorktreeIncludeFiles mirrors server.py's _copy_worktreeinclude_files —
// see its docstring for the full rationale (Claude Code's / Codex's own
// .worktreeinclude convention: copy a gitignored file into a fresh worktree
// only when it's both pattern-matched and actually gitignored).
func copyWorktreeIncludeFiles(dest, root string) []string {
	patterns := worktreeIncludePatterns(root)
	if len(patterns) == 0 {
		return nil
	}
	// -z: an unquoted name per entry (without it git C-quotes a non-ASCII name and the copy misses it, t-fe8d); not
	// runGitIn, whose TrimSpace would cut a leading space off the first name
	cmd := exec.Command("git", "ls-files", "-z", "--others", "--ignored", "--exclude-standard")
	cmd.Dir = rootOr(root)
	ignored, _ := cmd.Output()
	var copied []string
	for _, relpath := range strings.Split(string(ignored), "\x00") {
		if relpath == "" {
			continue
		}
		matched := false
		base := filepath.Base(relpath)
		for _, pat := range patterns {
			if ok, _ := filepath.Match(pat, relpath); ok {
				matched = true
				break
			}
			if ok, _ := filepath.Match(pat, base); ok {
				matched = true
				break
			}
		}
		if !matched {
			continue
		}
		// t-fe8d: read and write through each tree's os.Root, so a link leaving the project or the new checkout is
		// never followed; best-effort — a copy failure never blocks worktree creation
		src := rootLoc{dir: root, rel: relpath}
		data, err := src.read()
		if err != nil {
			continue
		}
		mode := os.FileMode(0o644)
		if info, err := src.stat(); err == nil {
			mode = info.Mode().Perm()
		}
		if (rootLoc{dir: dest, rel: relpath}).writeMode(data, mode) == nil {
			copied = append(copied, relpath)
		}
	}
	return copied
}

const (
	defaultPort = 8423
	maxPort     = 65535
)

// portArg reads the board's port argument. No argument, or one that is not a whole number, is the default port; a whole number
// outside 1-65535 is an error, never a port to listen on (t-f4ea).
func portArg(args []string) (int, error) {
	if len(args) == 0 {
		return defaultPort, nil
	}
	p, err := strconv.Atoi(args[0])
	if errors.Is(err, strconv.ErrRange) || (err == nil && (p < 1 || p > maxPort)) {
		return 0, fmt.Errorf("canon-go: port %s is out of range: use 1-%d", args[0], maxPort)
	}
	if err != nil {
		return defaultPort, nil
	}
	return p, nil
}

// firstFreePort is the first port from `from` up that inUse does not claim; false when all of them to maxPort are taken.
func firstFreePort(from int, inUse func(int) bool) (int, bool) {
	for port := from; port <= maxPort; port++ {
		if !inUse(port) {
			return port, true
		}
	}
	return 0, false
}

func portInUse(port int) bool {
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return true
	}
	ln.Close()
	return false
}

// originOK is the CSRF guard for every write (POST/DELETE, t-957a): the Origin
// must be EXACTLY a loopback origin, optionally with a port — the old prefix test
// let http://127.0.0.1.attacker.example through. Mirrors server.py's _origin_ok
// and cockpit-daemon's originIsLoopback (minus [::1], which hostOK rejects too).
// No Origin → allowed (curl, the CLI, tests). RE2's $ is end-of-text only.
var originOKRe = regexp.MustCompile(`^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?$`)

func originOK(origin string) bool {
	return origin == "" || originOKRe.MatchString(origin)
}

// apiCrossSite is true for a request a page on another site sent: a foreign Origin, or the browser's own cross-site mark.
// No header at all (curl, the CLI) is not cross-site.
func apiCrossSite(r *http.Request) bool {
	return !originOK(r.Header.Get("Origin")) || r.Header.Get("Sec-Fetch-Site") == "cross-site"
}

// agentOriginOK is originOK without the empty pass (t-d42a): a route that starts an agent process needs a loopback
// Origin header, which a browser always sends on a POST and a stray local client (curl) does not.
func agentOriginOK(r *http.Request) bool {
	o := r.Header.Get("Origin")
	return o != "" && originOKRe.MatchString(o)
}

func hostOK(host string) bool {
	h := host
	if strings.Contains(h, ":") {
		h, _, _ = net.SplitHostPort(host)
	}
	return h == "127.0.0.1" || h == "localhost"
}

func resolveAppHTML(toolsDir, root string, extraRoots ...string) string {
	candidates := []string{
		filepath.Join(toolsDir, "sprint-check-app", "app.html"),
		filepath.Join(root, "tools", "sprint-check-app", "app.html"),
	}
	for _, extraRoot := range extraRoots {
		candidates = append(candidates, filepath.Join(extraRoot, "tools", "sprint-check-app", "app.html"))
	}
	for _, candidate := range candidates {
		if exists(candidate) {
			return candidate
		}
	}
	return candidates[0]
}

// resolveSprintHeadless finds the sprint-headless binary. SPRINT_HEADLESS_BIN
// overrides (used by tests to point at a stub, t-1781 — replaces a prior
// pattern of overwriting the real on-disk script in place); default is the
// real script under toolsDir/root.
func resolveSprintHeadless(toolsDir, root string, extraRoots ...string) string {
	if b := os.Getenv("SPRINT_HEADLESS_BIN"); b != "" {
		return b
	}
	candidates := []string{
		filepath.Join(toolsDir, "sprint-headless"),
		filepath.Join(root, "tools", "sprint-headless"),
	}
	for _, extraRoot := range extraRoots {
		candidates = append(candidates, filepath.Join(extraRoot, "tools", "sprint-headless"))
	}
	for _, candidate := range candidates {
		if exists(candidate) {
			return candidate
		}
	}
	return candidates[0]
}

// resolveCanonGateTemplate finds canon-gate-template.yml. Deliberately
// independent of SPRINT_HEADLESS_BIN (t-1781) — that override only redirects
// which binary gets *executed*, it must not also redirect where this sibling
// static asset is read from (a stub path outside tools/ has no such file
// next to it).
func resolveCanonGateTemplate(toolsDir, root string, extraRoots ...string) string {
	candidates := []string{
		filepath.Join(toolsDir, "canon-gate-template.yml"),
		filepath.Join(root, "tools", "canon-gate-template.yml"),
	}
	for _, extraRoot := range extraRoots {
		candidates = append(candidates, filepath.Join(extraRoot, "tools", "canon-gate-template.yml"))
	}
	for _, candidate := range candidates {
		if exists(candidate) {
			return candidate
		}
	}
	return candidates[0]
}

// ── Cockpit daemon integration (t-ddc8) ─────────────────────────────────────
// The board never owns a PTY (t-1262 lesson): it discovers/launches the shipped
// Cockpit daemon (which owns the PTY) and the frontend iframes its /cockpit
// page. The board reads only the daemon's addr from the 0600 daemon.json; the
// token stays daemon-side. The spawn argv is fixed — no board/user input is
// interpolated. Behaviour pinned by tests/sprint-check-api.sh.

// resolveCockpitDaemon finds the daemon program: this binary itself, started as `canon-go daemon` (t-bdb0: one program).
// COCKPIT_DAEMON_BIN overrides (tests point it at a stub or at no file).
func resolveCockpitDaemon() string {
	if b := os.Getenv("COCKPIT_DAEMON_BIN"); b != "" {
		return b
	}
	exe, _ := os.Executable()
	return exe
}

// installToolsDir is the tools folder of the install that holds the binary exe: it sits in tools/ (Windows,
// canon-go-win.exe) or tools/canon-go-bin/ (macOS/Linux). The one owner of that rule (t-bdb0): main, integrity and the
// CLI helpers all ask here.
func installToolsDir(exe string) string {
	dir := filepath.Dir(exe)
	if filepath.Base(dir) == "canon-go-bin" {
		dir = filepath.Dir(dir)
	}
	return dir
}

// cockpitStateDir is where the board expects the daemon to publish daemon.json.
// COCKPIT_STATE_DIR overrides (tests); the default is the daemon's per-user folder (t-68ae).
func cockpitStateDir() string {
	if d := os.Getenv("COCKPIT_STATE_DIR"); d != "" {
		return d
	}
	return common.DefaultCockpitStateDir()
}

// cockpitStateFile is name inside the state folder, or "" when the folder fails common.SecureStateDir: the board
// never reads an address, pid or session list from a folder another account could have written (t-68ae).
func cockpitStateFile(name string) string {
	dir := cockpitStateDir()
	if common.SecureStateDir(dir) != nil {
		return ""
	}
	return filepath.Join(dir, name)
}

func cockpitHealthy(addr string) bool {
	if addr == "" {
		return false
	}
	client := &http.Client{Timeout: 400 * time.Millisecond}
	resp, err := client.Get("http://" + addr + "/healthz")
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode == http.StatusOK
}

// discoverCockpitAddr reads the daemon addr from daemon.json (only the addr —
// never the token) and reports whether that daemon answers /healthz.
func discoverCockpitAddr() (string, bool) {
	raw, err := os.ReadFile(cockpitStateFile("daemon.json"))
	if err != nil {
		return "", false
	}
	var st struct {
		Addr string `json:"addr"`
	}
	if json.Unmarshal(raw, &st) != nil {
		return "", false
	}
	return st.Addr, cockpitHealthy(st.Addr)
}

func cockpitDiscover() map[string]any {
	addr, ok := discoverCockpitAddr()
	var addrAny any
	if addr != "" {
		addrAny = addr
	}
	out := map[string]any{"running": ok, "addr": addrAny,
		"shell_uptime_secs": int64(time.Since(shellStartTime).Seconds())}
	if ok {
		for k, v := range cockpitBuildStatus(addr) {
			out[k] = v
		}
	}
	return out
}

// cockpitSessions proxies the daemon's unauthenticated /sessions (t-391a) — the
// active cockpit sessions across EVERY project the one daemon serves (nebula's
// model). Addr-only discovery, no token (mirrors cockpitDiscover). Returns a
// non-nil empty slice when no healthy daemon or on any error, so the board (and
// the parity check) always sees a JSON array.
func cockpitSessions() []map[string]any {
	rows, _ := cockpitSessionsAnswer()
	return rows
}

// cockpitSessionsAnswer is cockpitSessions plus whether the daemon really answered (t-27bc): an empty list means "no sessions" only when it
// did; a daemon that is down, slow (600 ms) or errored gives the same empty list, and a page that reads it as "this session is gone" would drop
// the tab of a session that is still running. The route sends it as the X-Cockpit-Daemon header.
func cockpitSessionsAnswer() ([]map[string]any, bool) {
	empty := []map[string]any{}
	addr, ok := discoverCockpitAddr()
	if !ok || addr == "" {
		return empty, false
	}
	client := &http.Client{Timeout: 600 * time.Millisecond}
	resp, err := client.Get("http://" + addr + "/sessions")
	if err != nil {
		return empty, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return empty, false
	}
	var sessions []map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&sessions); err != nil || sessions == nil {
		return empty, false
	}
	return sessions, true
}

// cockpitChanges proxies the daemon's read-only GET /changes (t-5a4b): what changed in a project without
// git since a session's baseline. The daemon applies the /session/start trust rule to root. Mirror of
// server.py cockpit_changes: {"tracked": false, ...} when no healthy daemon or on any error.
func cockpitChanges(root, id string) map[string]any {
	empty := map[string]any{"tracked": false, "files": []any{}, "note": "Changes are not available right now."}
	addr, ok := discoverCockpitAddr()
	if !ok || addr == "" {
		return empty
	}
	client := &http.Client{Timeout: 6 * time.Second}
	resp, err := client.Get("http://" + addr + "/changes?" + url.Values{"id": {id}, "root": {root}}.Encode())
	if err != nil {
		return empty
	}
	defer resp.Body.Close()
	var out map[string]any
	if resp.StatusCode != http.StatusOK || json.NewDecoder(resp.Body).Decode(&out) != nil || out == nil {
		return empty
	}
	return out
}

// ── t-03a8: `canon status` / `canon sessions` — mirrors server.py's cockpit_status /
// cockpit_status_text / cockpit_sessions_text byte for byte, so the CLI stays curl-only.

var stateOrder = []string{"needs-you", "working", "done", "idle", "running"}

func fmtSecs(v any) string {
	f, ok := v.(float64)
	if i, isInt := v.(int64); isInt {
		f, ok = float64(i), true
	}
	if !ok || f < 0 || f > 1e12 { // 1e12 s is 31,000 years: not a duration, and int64(f) is undefined past 9.2e18
		return "-"
	}
	n := int64(f)
	switch {
	case n >= 86400:
		return fmt.Sprintf("%dd %dh", n/86400, n%86400/3600)
	case n >= 3600:
		return fmt.Sprintf("%dh %dm", n/3600, n%3600/60)
	case n >= 60:
		return fmt.Sprintf("%dm", n/60)
	}
	return fmt.Sprintf("%ds", n)
}

// termSafe is text for a terminal: control characters (escape sequences) become '?';
// width > 0 keeps that many characters.
func termSafe(v any, width int) string {
	s := ""
	if v != nil {
		s = fmt.Sprint(v)
	}
	out := make([]rune, 0, len(s))
	for _, c := range s {
		if c < 32 || (c >= 127 && c < 160) || (c >= 0x2028 && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069) { // C0, DEL, C1, line/paragraph and bidi controls
			c = '?'
		}
		out = append(out, c)
	}
	if width > 0 && len(out) > width {
		out = out[:width]
	}
	return string(out)
}

func cockpitStatus() map[string]any {
	d := cockpitDiscover()
	sessions := cockpitSessions()
	byState := map[string]int{}
	for _, x := range sessions {
		st, _ := x["state"].(string)
		if st == "" {
			st = "running"
		}
		byState[st]++
	}
	running, _ := d["running"].(bool)
	stale, _ := d["stale"].(bool)
	return map[string]any{
		"board":    map[string]any{"version": canonVersion(), "uptime_secs": d["shell_uptime_secs"]},
		"daemon":   map[string]any{"running": running, "addr": d["addr"], "stale": stale},
		"sessions": map[string]any{"total": len(sessions), "by_state": byState},
	}
}

func cockpitStatusText(st map[string]any) string {
	b, dm, ss := st["board"].(map[string]any), st["daemon"].(map[string]any), st["sessions"].(map[string]any)
	lines := []string{fmt.Sprintf("board:    running (version %s, up %s)", termSafe(b["version"], 0), fmtSecs(b["uptime_secs"]))}
	if dm["running"] == true {
		note := ""
		if dm["stale"] == true {
			note = " (stale build: restart it with `canon restart`)"
		}
		lines = append(lines, fmt.Sprintf("daemon:   running at %s%s", termSafe(dm["addr"], 0), note))
	} else {
		lines = append(lines, "daemon:   not running")
	}
	byState := ss["by_state"].(map[string]int)
	var order, rest []string
	for _, k := range stateOrder {
		if _, ok := byState[k]; ok {
			order = append(order, k)
		}
	}
	for k := range byState {
		if !slices.Contains(stateOrder, k) {
			rest = append(rest, k)
		}
	}
	sort.Strings(rest)
	var parts []string
	for _, k := range append(order, rest...) {
		parts = append(parts, fmt.Sprintf("%d %s", byState[k], termSafe(k, 0)))
	}
	line := fmt.Sprintf("sessions: %d", ss["total"])
	if len(parts) > 0 {
		line += " (" + strings.Join(parts, ", ") + ")"
	}
	return strings.Join(append(lines, line), "\n") + "\n"
}

func rootKey(p string) string {
	return strings.ToLower(strings.TrimRight(strings.ReplaceAll(p, "\\", "/"), "/"))
}

// cockpitSessionsIn keeps the rows of one project (root, compared as rootKey; "" keeps all) for /api/v1/sessions (t-5b80).
func cockpitSessionsIn(sessions []map[string]any, root string) []map[string]any {
	if root == "" {
		return sessions
	}
	out := []map[string]any{}
	for _, x := range sessions {
		if pr, _ := x["project_root"].(string); rootKey(pr) == rootKey(root) {
			out = append(out, x)
		}
	}
	return out
}

// cockpitSessionsFor is the live rows for one ticket/scratch id, optionally in one project (t-180d).
func cockpitSessionsFor(sessions []map[string]any, sid, root string) []map[string]any {
	out := []map[string]any{}
	for _, x := range cockpitSessionsIn(sessions, root) {
		if t, _ := x["ticket"].(string); t == sid {
			out = append(out, x)
		}
	}
	return out
}

func cockpitSessionsText(sessions []map[string]any) string {
	if len(sessions) == 0 {
		return "No sessions running.\n"
	}
	rows := [][7]string{{"ID", "STATE", "FOR", "AGENT", "PROJECT", "SIGNAL", "TITLE"}}
	for _, x := range sessions {
		root := strings.TrimRight(strings.ReplaceAll(termSafe(x["project_root"], 0), "\\", "/"), "/")
		state := x["state"]
		if s, _ := state.(string); s == "" {
			state = "running"
		}
		rows = append(rows, [7]string{termSafe(x["ticket"], 8), termSafe(state, 10), fmtSecs(x["state_secs"]),
			termSafe(x["agent"], 8), termSafe(root[strings.LastIndex(root, "/")+1:], 20), termSafe(x["signal"], 12), termSafe(x["title"], 50)})
	}
	var widths [6]int
	for _, r := range rows {
		for i := 0; i < 6; i++ {
			if n := utf8.RuneCountInString(r[i]); n > widths[i] {
				widths[i] = n
			}
		}
	}
	var sb strings.Builder
	for _, r := range rows {
		line := ""
		for i := 0; i < 6; i++ {
			line += r[i] + strings.Repeat(" ", widths[i]-utf8.RuneCountInString(r[i])) + "  "
		}
		line += r[6]
		sb.WriteString(strings.TrimSuffix(line, "  ") + "\n")
	}
	return sb.String()
}

// ── t-d9e6: sessions running when the daemon stopped ──────────────────────────
// Mirrors server.py's cockpit_interrupted*: the daemon moves its leftover live-session
// snapshot into interrupted.json at start and never touches it again; the board owns it
// from there (list + dismiss), with no daemon token.

var interruptedMu sync.Mutex

func interruptedPath() string { return cockpitStateFile("interrupted.json") }

func readInterrupted() []map[string]any {
	var es []map[string]any
	if b, err := os.ReadFile(interruptedPath()); err == nil {
		_ = json.Unmarshal(b, &es)
	}
	return es
}

// interruptedReason says why an entry can't be resumed ("" when it can) — the checks Start makes.
func interruptedReason(id, root, cwd, agent string) string {
	if strings.HasPrefix(id, "s-") && agent == "term" {
		return "terminal — it ended when the daemon stopped; open a new one with the Terminal button"
	}
	if strings.HasPrefix(id, "s-") {
		return "scratch session — its conversation can't be resumed; its changes stay in " + cwd
	}
	b, err := readTicketDoc(filepath.Join(root, ".tickets"), id+"/ticket.md")
	if err != nil {
		return "ticket no longer exists in " + root
	}
	if frontmatterStatus(string(b)) == "closed" {
		return "ticket is closed"
	}
	if fi, err := os.Stat(cwd); cwd == "" || err != nil || !fi.IsDir() {
		return "working directory " + cwd + " no longer exists"
	}
	return ""
}

func cockpitInterrupted() []map[string]any {
	live := map[string]bool{}
	for _, s := range cockpitSessions() {
		live[fmt.Sprint(s["ticket"])+"\x00"+fmt.Sprint(s["project_root"])] = true
	}
	out := []map[string]any{}
	for _, raw := range readInterrupted() {
		e := map[string]any{}
		str := map[string]string{}
		for _, k := range []string{"id", "project_root", "cwd", "agent", "started"} {
			v, _ := raw[k].(string)
			str[k] = v
			e[k] = v
		}
		if !common.SessionIDRe.MatchString(str["id"]) || str["project_root"] == "" || live[str["id"]+"\x00"+str["project_root"]] {
			continue
		}
		reason := interruptedReason(str["id"], str["project_root"], str["cwd"], str["agent"])
		e["resumable"] = reason == ""
		e["reason"] = reason
		out = append(out, e)
	}
	return out
}

func cockpitInterruptedDismiss(id string) map[string]any {
	if !common.SessionIDRe.MatchString(id) {
		return map[string]any{"ok": false, "error": "invalid session id"}
	}
	interruptedMu.Lock()
	defer interruptedMu.Unlock()
	es := readInterrupted()
	kept := []map[string]any{}
	for _, e := range es {
		if v, _ := e["id"].(string); v != id {
			kept = append(kept, e)
		}
	}
	p := interruptedPath()
	if len(kept) == 0 {
		if err := os.Remove(p); err != nil && !os.IsNotExist(err) {
			return map[string]any{"ok": false, "error": err.Error()}
		}
	} else if len(kept) != len(es) {
		b, _ := json.MarshalIndent(kept, "", "  ")
		tmp := p + ".tmp"
		if err := os.WriteFile(tmp, b, 0o600); err != nil {
			return map[string]any{"ok": false, "error": err.Error()}
		}
		if err := os.Rename(tmp, p); err != nil {
			return map[string]any{"ok": false, "error": err.Error()}
		}
	}
	return map[string]any{"ok": true}
}

// readDaemonPID reads the daemon's own pid from daemon.json (t-44d9) so the board
// can force-restart it via OS process control — never the boot token (t-ddc8).
func readDaemonPID() int {
	raw, err := os.ReadFile(cockpitStateFile("daemon.json"))
	if err != nil {
		return 0
	}
	var st struct {
		Pid string `json:"pid"`
	}
	if json.Unmarshal(raw, &st) != nil {
		return 0
	}
	n, _ := strconv.Atoi(st.Pid)
	return n
}

// killDaemonPID is the cross-platform pid-kill shared by cockpitRestart/
// cockpitStop (t-44d9/t-a30c): unix SIGTERM (the daemon's graceful handler
// reaps agent children); Windows `taskkill /T` (tree-kill reaps children
// directly). Waits for it to exit (its handler clears daemon.json / stops
// answering). OS process control only, never the boot token (t-ddc8 preserved).
func killDaemonPID(pid int) {
	if runtime.GOOS == "windows" {
		_ = exec.Command("taskkill", "/PID", strconv.Itoa(pid), "/T", "/F").Run()
	} else {
		_ = exec.Command("kill", "-TERM", strconv.Itoa(pid)).Run()
	}
	for i := 0; i < 50; i++ {
		if _, ok := discoverCockpitAddr(); !ok {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
}

// cockpitRestart force-restarts the cockpit daemon (t-44d9): warn (busy) when
// sessions are live unless force, then killDaemonPID and relaunch via
// ensureCockpit.
func cockpitRestart(force bool) map[string]any {
	if n := len(cockpitSessions()); n > 0 && !force {
		return map[string]any{"ok": false, "busy": true, "sessions": n}
	}
	if pid := readDaemonPID(); pid > 0 {
		killDaemonPID(pid)
	}
	out := ensureCockpit()
	// Honest signal: only "restarted" if a fresh daemon actually launched — if the
	// kill didn't take and ensureCockpit reused the live one, say so (reviewer t-44d9).
	out["restarted"] = boolValue(out["launched"])
	return out
}

// cockpitStop stops the cockpit daemon WITHOUT relaunching it (t-a30c) — saves
// a manual Ctrl-C in the terminal it was started from. Same busy-confirm gate
// and pid-kill as cockpitRestart, minus the ensureCockpit() relaunch. The
// daemon still comes back on demand next time a cockpit tab is opened
// (ensureCockpit), so this is not a permanent kill switch. Never touches the
// daemon's token-gated /shutdown — OS process control only (t-ddc8).
func cockpitStop(force bool) map[string]any {
	if n := len(cockpitSessions()); n > 0 && !force {
		return map[string]any{"ok": false, "busy": true, "sessions": n}
	}
	pid := readDaemonPID()
	if pid <= 0 {
		return map[string]any{"ok": true, "stopped": false, "running": false}
	}
	killDaemonPID(pid)
	_, running := discoverCockpitAddr()
	return map[string]any{"ok": true, "stopped": !running, "running": running}
}

// cockpitRunningBuild fetches the RUNNING daemon's unauthenticated /version JSON
// ({version, commit, daemon_key, ...}). nil if unreachable or not JSON (a daemon predating
// this build). The board never reads the daemon token; /version needs none.
var buildStampRe = regexp.MustCompile(`^[A-Za-z0-9._-]{1,64}$`)

func cockpitRunningBuild(addr string) map[string]any {
	if addr == "" {
		return nil
	}
	client := &http.Client{Timeout: 400 * time.Millisecond}
	resp, err := client.Get("http://" + addr + "/version") // #nosec G704 -- addr is from daemon.json in canon's own state dir, written by the user's daemon (same trust as the board)
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	var v struct {
		Version      string `json:"version"`
		Commit       any    `json:"commit"`
		DaemonKey    any    `json:"daemon_key"`
		UptimeSecs   int64  `json:"uptime_secs"`
		DebugEnabled bool   `json:"debug_enabled"`
	}
	if json.NewDecoder(resp.Body).Decode(&v) != nil {
		return nil
	}
	// t-4487: the build stamp `canon-go daemon --version` prints: a plain stamp (hex, or "dev") or "" for an older daemon, a non-string, odd text
	// or an oversized value (parity with server.py)
	commit, _ := v.Commit.(string)
	if !buildStampRe.MatchString(commit) {
		commit = ""
	}
	key, _ := v.DaemonKey.(string) // t-bdb0: "" for a daemon predating the key (it is then stale), or odd text
	if !buildStampRe.MatchString(key) {
		key = ""
	}
	return map[string]any{"version": v.Version, "commit": commit, "daemon_key": key, "uptime_secs": v.UptimeSecs, "debug_enabled": v.DebugEnabled}
}

// cockpitSetDebug forwards the Admin panel's debug-logging toggle to the
// daemon's POST /admin/debug (t-ffb9). Token-free, mirroring
// cockpitRunningBuild above — the board never holds the daemon's token
// (t-ddc8); the daemon's own loopback-only bind is what gates this endpoint,
// not per-request auth. Parity with server.py's cockpit_set_debug.
func cockpitSetDebug(enabled bool) map[string]any {
	addr, ok := discoverCockpitAddr()
	if !ok {
		return map[string]any{"ok": false, "error": "daemon unavailable"}
	}
	body, _ := json.Marshal(map[string]bool{"enabled": enabled})
	client := &http.Client{Timeout: 600 * time.Millisecond}
	resp, err := client.Post("http://"+addr+"/admin/debug", "application/json", bytes.NewReader(body))
	if err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	defer resp.Body.Close()
	var out struct {
		Enabled bool `json:"enabled"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return map[string]any{"ok": true, "enabled": out.Enabled}
}

// cockpitBuildStatus reports {stale, running_build, latest_build} for a healthy
// daemon (t-74d6). t-bdb0: stale when the running daemon's source key differs
// from the daemonKey compiled into this board (the daemon it would start), when
// it reports none (it predates the key), or when it exposes no JSON /version.
// A board-only release keeps the daemon's key, so it never flags the daemon.
// An unstamped dev build knows no key of its own and flags nothing that answers.
func cockpitBuildStatus(addr string) map[string]any {
	latest := map[string]any{"daemon_key": daemonKey}
	running := cockpitRunningBuild(addr)
	if running == nil {
		return map[string]any{"stale": true, "running_build": nil, "latest_build": latest}
	}
	stale := daemonKeyStale(daemonKey, running["daemon_key"].(string))
	return map[string]any{"stale": stale, "running_build": running, "latest_build": latest}
}

// daemonKeyStale: a daemon whose key is not this board's own is stale; an unstamped board ("") cannot tell, so says no.
func daemonKeyStale(own, running string) bool { return own != "" && running != own }

// cockpitDaemonEnv is the environment a spawned daemon gets: state and project via env, never argv, and this board's port so the
// daemon sends a session's token only to a page from it (t-03bd).
func cockpitDaemonEnv(base []string, stateDir string) []string {
	env := append(base,
		"COCKPIT_STATE_DIR="+stateDir,
		"COCKPIT_PROJECT_ROOT="+projectRoot,
	)
	if cockpitSprintBin != "" {
		env = append(env, "COCKPIT_SPRINT_BIN="+cockpitSprintBin)
	}
	if boardPort > 0 {
		env = append(env, "COCKPIT_BOARD_PORT="+strconv.Itoa(boardPort))
	}
	return env
}

// ensureCockpit returns a running daemon's addr, launching one on demand if
// none is healthy. The spawn argv is fixed (["daemon","-addr","127.0.0.1:0"]); the
// project root + sprint bin are passed via env, never argv.
func ensureCockpit() map[string]any {
	if addr, ok := discoverCockpitAddr(); ok {
		out := map[string]any{"running": true, "addr": addr, "launched": false}
		for k, v := range cockpitBuildStatus(addr) {
			out[k] = v
		}
		return out
	}
	if !exists(cockpitDaemonBin) {
		return map[string]any{"running": false, "addr": nil, "error": "cockpit daemon binary not found; run `canon update` to fetch it"}
	}
	stateDir := cockpitStateDir()
	if err := common.SecureStateDir(stateDir); err != nil {
		return map[string]any{"running": false, "addr": nil, "error": err.Error()}
	}
	os.Remove(filepath.Join(stateDir, "daemon.json")) // clear any stale addr
	cmd := exec.Command(cockpitDaemonBin, "daemon", "-addr", "127.0.0.1:0")
	cmd.Env = cockpitDaemonEnv(os.Environ(), stateDir)
	detachDaemon(cmd)
	if err := cmd.Start(); err != nil {
		return map[string]any{"running": false, "addr": nil, "error": err.Error()}
	}
	// Detach: don't Wait — the daemon must outlive the board (agent survives the
	// browser tab, nebula's model). Reap the child in the background so a fast
	// exit (e.g. bind failure) doesn't leave a zombie.
	go func() { _ = cmd.Wait() }()
	for i := 0; i < 50; i++ {
		if addr, ok := discoverCockpitAddr(); ok {
			out := map[string]any{"running": true, "addr": addr, "launched": true}
			for k, v := range cockpitBuildStatus(addr) {
				out[k] = v
			}
			return out
		}
		time.Sleep(100 * time.Millisecond)
	}
	return map[string]any{"running": false, "addr": nil, "error": "daemon did not become ready"}
}

// ── Headless grading runs (t-200b) ──────────────────────────────────────────

// ticketGate reads a ticket's headless gate mode ("eval" or "full") from
// frontmatter. Absent = "full" (the default 3-gate pipeline), mirroring ci.
func ticketGate(ticketID string) string {
	raw, err := readTicketDoc(ticketsDir, ticketID+"/ticket.md")
	if err != nil {
		return "full"
	}
	if m := frontmatterRe.FindStringSubmatchIndex(string(raw)); m != nil {
		fm := string(raw)[m[2]:m[3]]
		for _, match := range fieldRe.FindAllStringSubmatch(fm, -1) {
			if match[1] == "gate" {
				if unquoteYAMLScalar(strings.TrimSpace(match[2])) == "eval" {
					return "eval"
				}
				return "full"
			}
		}
	}
	return "full"
}

func runHeadless(ticketID, baseRef string) {
	// Pick the eval-only tool when the ticket's gate is "eval", else the full pipeline.
	// SPRINT_HEADLESS_EVAL_BIN overrides (t-1781), mirroring SPRINT_HEADLESS_BIN above.
	tool := sprintHeadless
	if ticketGate(ticketID) == "eval" {
		if b := os.Getenv("SPRINT_HEADLESS_EVAL_BIN"); b != "" {
			tool = b
		} else {
			tool = filepath.Join(filepath.Dir(sprintHeadless), "sprint-headless-eval")
		}
	}
	output, err := exec.Command(tool, ticketID, "--base-ref", baseRef).CombinedOutput()
	exitCode := 0
	if err != nil {
		if exitErr, ok := err.(*exec.ExitError); ok {
			exitCode = exitErr.ExitCode()
		} else {
			output = []byte(fmt.Sprintf("Error: could not start %s: %v", filepath.Base(tool), err))
			exitCode = 1
		}
	}
	headlessRunsMu.Lock()
	defer headlessRunsMu.Unlock()
	headlessRuns[ticketID]["status"] = "done"
	headlessRuns[ticketID]["output"] = string(output)
	headlessRuns[ticketID]["exit_code"] = exitCode
}

func startHeadlessRun(ticketID, baseRef string) map[string]any {
	headlessRunsMu.Lock()
	if existing, ok := headlessRuns[ticketID]; ok && existing["status"] == "running" {
		headlessRunsMu.Unlock()
		return getHeadlessRunState(ticketID)
	}
	headlessRuns[ticketID] = map[string]any{"status": "running", "output": "", "exit_code": nil, "started_at": time.Now()}
	headlessRunsMu.Unlock()
	go runHeadless(ticketID, baseRef)
	return getHeadlessRunState(ticketID)
}

func getHeadlessRunState(ticketID string) map[string]any {
	headlessRunsMu.Lock()
	defer headlessRunsMu.Unlock()
	state, ok := headlessRuns[ticketID]
	if !ok {
		return map[string]any{"status": "idle"}
	}
	result := map[string]any{"status": state["status"], "output": state["output"], "exit_code": state["exit_code"]}
	if state["status"] == "running" {
		result["elapsed"] = time.Since(state["started_at"].(time.Time)).Seconds()
	}
	return result
}

// ── GitHub workflow (t-d271): each route runs one tkt command from the project root ─────────
// Parity with server.py's run_tkt / start_merge_run / get_merge_run_state. The board adds no logic: tkt owns every
// check. TKT_BIN overrides the path (tests); on Windows tkt.cmd runs the bash script through Git for Windows.

const tktTail = 16384

// intakeMax: the most `tkt sync-issues --dry-run --json` output the board will read whole (about 10,000 issues).
const intakeMax = 4 << 20

// previewMax: the most of a Send or Commit and push preview the board reads whole: its tokens and the repo line come first (t-9285).
const previewMax = 1 << 20

var prRe = regexp.MustCompile(`^[0-9]{1,9}$`)

func resolveTkt() string {
	if b := os.Getenv("TKT_BIN"); b != "" {
		return b
	}
	dir := filepath.Dir(sprintHeadless)
	if runtime.GOOS == "windows" {
		if c := filepath.Join(dir, "tkt.cmd"); exists(c) {
			return c
		}
	}
	return filepath.Join(dir, "tkt")
}

// resolveSprint is canon's sprint CLI beside tkt (t-788f); SPRINT_BIN overrides it, as TKT_BIN does tkt's.
func resolveSprint() string {
	if b := os.Getenv("SPRINT_BIN"); b != "" {
		return b
	}
	dir := filepath.Dir(resolveTkt())
	if runtime.GOOS == "windows" {
		if c := filepath.Join(dir, "sprint.cmd"); exists(c) {
			return c
		}
	}
	return filepath.Join(dir, "sprint")
}

// testCloseArgs builds `sprint manual-qa <id> --by <who> --step "<what>|<pass|fail>"...` from the Test & close form (t-788f), or false
// for anything else: exactly the keys by and steps; by 1-80 characters; 1-10 steps, each exactly {what, result}, what 1-200 characters,
// result pass or fail. No control character anywhere and no | in a step (manual-qa's separator). Each value is one argv entry: no shell.
func testCloseArgs(id string, payload map[string]any) ([]string, bool) {
	if len(payload) != 2 {
		return nil, false
	}
	by, ok := payload["by"].(string)
	if !ok || !plainText(by, 80) {
		return nil, false
	}
	steps, ok := payload["steps"].([]any)
	if !ok || len(steps) == 0 || len(steps) > 10 {
		return nil, false
	}
	args := []string{"manual-qa", id, "--by", by}
	for _, v := range steps {
		st, ok := v.(map[string]any)
		if !ok || len(st) != 2 {
			return nil, false
		}
		what, ok1 := st["what"].(string)
		res, ok2 := st["result"].(string)
		if !ok1 || !ok2 || !plainText(what, 200) || strings.Contains(what, "|") || (res != "pass" && res != "fail") {
			return nil, false
		}
		args = append(args, "--step", what+"|"+res)
	}
	return args, true
}

// testCloseTicketOK: the ticket is the one Test & close is for (board-github.js ghTestClose): runs github, merged, Manual, its cloud
// copy closed, open here. sprint complete checks the rest (the merged code, the verdict, the test record) and refuses on its own.
func testCloseTicketOK(root, id string) bool {
	p := findTicketPath(id, root)
	if p == "" {
		return false
	}
	t, err := parseTicket(p)
	if err != nil {
		return false
	}
	f := func(k string) string { return strings.TrimSpace(fmt.Sprint(t[k])) }
	return f("runs") == "github" && t["merged"] != nil && f("merged") != "" && f("manual") == "true" && f("cloud_status") == "closed" && f("status") == "open"
}

// testCloseHasFail: the form recorded a failing step, so the ticket stays open (manual-qa records it; complete is not run).
func testCloseHasFail(payload map[string]any) bool {
	steps, _ := payload["steps"].([]any)
	for _, v := range steps {
		if st, ok := v.(map[string]any); ok && st["result"] == "fail" {
			return true
		}
	}
	return false
}

// plainText: 1 to max characters after trimming, none of them a control character.
func plainText(s string, max int) bool {
	t := strings.TrimSpace(s)
	if t == "" || utf8.RuneCountInString(s) > max {
		return false
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return false
		}
	}
	return true
}

func tailString(s string) string {
	if len(s) > tktTail {
		return s[len(s)-tktTail:]
	}
	return s
}

func runTkt(root string, args []string) map[string]any { return runTktMax(root, args, 0) }

// runSprint runs canon's sprint CLI in root (t-788f: the card's Test & close), the way runTkt runs tkt.
func runSprint(root string, args []string) map[string]any {
	return runToolMax(root, resolveSprint(), "sprint", args, 0)
}

// runTktMax: maxBytes 0 keeps only the last tktTail bytes (a log for a person). A document someone parses must not be cut:
// with maxBytes > 0 a successful run's whole output is returned, or ok:false saying it is too large, never a tail of it.
func runTktMax(root string, args []string, maxBytes int) map[string]any {
	return runToolMax(root, resolveTkt(), "tkt", args, maxBytes)
}

func runToolMax(root, bin, name string, args []string, maxBytes int) map[string]any {
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Dir = root
	out, err := cmd.CombinedOutput()
	code := 0
	if ctx.Err() == context.DeadlineExceeded {
		out, code = []byte(fmt.Sprintf("%s %s did not finish within 300 s", name, args[0])), 124
	} else if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			code = ee.ExitCode()
		} else {
			out, code = []byte(fmt.Sprintf("could not run %s: %v", name, err)), 1
		}
	}
	if maxBytes > 0 && code == 0 {
		if len(out) > maxBytes {
			return map[string]any{"ok": false, "exit_code": 1, "output": fmt.Sprintf("tkt's answer is too large to show (%d bytes; the limit is %d)", len(out), maxBytes)}
		}
		return map[string]any{"ok": true, "exit_code": 0, "output": string(out)}
	}
	return map[string]any{"ok": code == 0, "exit_code": code, "output": tailString(string(out))}
}

// issueNumbers: "5,7" from a JSON array of 1 to 200 whole numbers between 1 and 999999999; false for anything else.
func issueNumbers(v any) (string, bool) {
	list, ok := v.([]any)
	if !ok || len(list) == 0 || len(list) > 200 {
		return "", false
	}
	parts := make([]string, 0, len(list))
	for _, e := range list {
		f, ok := e.(float64)
		if !ok || f != math.Trunc(f) || f < 1 || f > 999999999 {
			return "", false
		}
		parts = append(parts, strconv.Itoa(int(f)))
	}
	return strings.Join(parts, ","), true
}

// commitPushArgs builds `tkt commit-push <id> [--file P]... [--message M] [--expect-origin SHA]` from a browser payload (t-32f9). A path is never
// empty, absolute, an option (leading -), above the checkout (a .. segment) or carrying NUL or a line break; at most 500 of
// them. tkt then accepts only paths its own --dry-run lists. false means a bad request: nothing runs.
func commitPushArgs(id string, payload map[string]any) ([]string, bool) {
	args := []string{"commit-push", id}
	if v, present := payload["files"]; present {
		list, isList := v.([]any)
		if !isList || len(list) > 500 {
			return nil, false
		}
		for _, item := range list {
			p, isStr := item.(string)
			if !isStr || p == "" || len(p) > 4096 || strings.HasPrefix(p, "-") || strings.HasPrefix(p, "/") || strings.HasPrefix(p, `\`) ||
				(len(p) > 1 && p[1] == ':') || strings.ContainsAny(p, "\x00\n\r") {
				return nil, false
			}
			for _, seg := range strings.FieldsFunc(p, func(r rune) bool { return r == '/' || r == '\\' }) {
				if seg == ".." {
					return nil, false
				}
			}
			args = append(args, "--file", p)
		}
	}
	if v, present := payload["message"]; present {
		msg, isStr := v.(string)
		if !isStr || strings.ContainsAny(msg, "\x00") {
			return nil, false
		}
		args = append(args, "--message", msg)
	}
	// t-420c: origin's tip as the preview showed it; tkt refuses when origin moved since (what the confirm covered)
	if v, present := payload["origin"]; present {
		sha, isStr := v.(string)
		if !isStr || !commitIDRe.MatchString(sha) {
			return nil, false
		}
		args = append(args, "--expect-origin", sha)
	}
	return args, true
}

var commitIDRe = regexp.MustCompile(`^[0-9a-f]{40}$`)

// prArg: nil slice + true for no PR, ["--pr", n] for digits, false for anything else (the caller answers 400).
func prArg(v any) ([]string, bool) {
	if v == nil {
		return []string{}, true
	}
	if _, isBool := v.(bool); isBool {
		return nil, false
	}
	s := fmt.Sprint(v)
	if f, ok := v.(float64); ok {
		if f != float64(int64(f)) {
			return nil, false
		}
		s = strconv.FormatInt(int64(f), 10)
	}
	if s == "" {
		return []string{}, true
	}
	if !prRe.MatchString(s) {
		return nil, false
	}
	return []string{"--pr", s}, true
}

type mergeKey struct{ root, id string }

var (
	mergeRuns   = map[mergeKey]map[string]any{}
	mergeCmds   = map[mergeKey]*exec.Cmd{}
	mergeRunsMu sync.Mutex
)

// mergeLimit: a hung job is stopped, so it cannot block every later start. CANON_MERGE_LIMIT_SECONDS is for tests.
func mergeLimit() time.Duration {
	if n, err := strconv.Atoi(os.Getenv("CANON_MERGE_LIMIT_SECONDS")); err == nil && n > 0 {
		return time.Duration(n) * time.Second
	}
	return time.Hour
}

// stopMergeRun: TERM to tkt, which merge-pr traps while the tests run to stop their whole group and not merge (a TERM
// during the final gh pr merge may come too late). On Windows tkt.cmd starts bash, so the whole tree is ended with
// taskkill /T /F. A stop sent before the process is registered is kept and applied then. Parity: server.py.
func stopMergeRun(root, id string) map[string]any {
	key := mergeKey{root, id}
	mergeRunsMu.Lock()
	cmd := mergeCmds[key]
	if st, ok := mergeRuns[key]; ok && cmd == nil && st["status"] == "running" {
		st["stop"] = true
	}
	mergeRunsMu.Unlock()
	if cmd != nil && cmd.Process != nil {
		signalMerge(cmd)
	}
	return getMergeRunState(root, id)
}

func signalMerge(cmd *exec.Cmd) {
	if runtime.GOOS == "windows" {
		exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid)).Run()
		return
	}
	cmd.Process.Signal(syscall.SIGTERM)
}

// stopMergeJobs ends every running merge job the way Stop does and waits for them (merge-pr's trap ends the tests, then
// KILLs after 2 s), so the board can exit without leaving a test run behind.
func stopMergeJobs(wait time.Duration) {
	mergeRunsMu.Lock()
	var keys []mergeKey
	for k, c := range mergeCmds {
		if c != nil && c.Process != nil && mergeRuns[k]["status"] == "running" {
			keys = append(keys, k)
		}
	}
	mergeRunsMu.Unlock()
	for _, k := range keys {
		stopMergeRun(k.root, k.id)
	}
	for deadline := time.Now().Add(wait); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		mergeRunsMu.Lock()
		running := false
		for _, k := range keys {
			if mergeRuns[k]["status"] == "running" {
				running = true
			}
		}
		mergeRunsMu.Unlock()
		if !running {
			return
		}
	}
}

// exitOnSignal waits for one signal, ends the merge jobs, then exits like a signalled process (130).
func exitOnSignal(sigc <-chan os.Signal, exit func(int)) {
	<-sigc
	stopMergeJobs(4 * time.Second)
	exit(130)
}

// runMerge reads merge-pr's output line by line while it runs, so the board can show its progress lines.
func runMerge(key mergeKey, args []string) {
	code := 1
	cmd := exec.Command(resolveTkt(), args...)
	cmd.Dir = key.root
	cmd.Env = append(os.Environ(), "CANON_PROGRESS_SECONDS=5")
	// t-ada9: its own session, so no controlling terminal: a suite that opens /dev/tty from a background group (git, ssh,
	// sudo) fails at once instead of stopping the whole run on the terminal the board was started from.
	detachDaemon(cmd)
	pipe, err := cmd.StdoutPipe()
	if err == nil {
		cmd.Stderr = cmd.Stdout
		err = cmd.Start()
	}
	if err != nil {
		mergeRunsMu.Lock()
		mergeRuns[key]["output"] = fmt.Sprintf("could not run tkt: %v\n", err)
		mergeRuns[key]["status"], mergeRuns[key]["exit_code"] = "done", 1
		mergeRunsMu.Unlock()
		return
	}
	mergeRunsMu.Lock()
	mergeCmds[key] = cmd
	stopNow := mergeRuns[key]["stop"] == true
	mergeRunsMu.Unlock()
	if stopNow {
		signalMerge(cmd)
	}
	timer := time.AfterFunc(mergeLimit(), func() { stopMergeRun(key.root, key.id) })
	// Fixed-size chunks, not lines: one huge line (a \r-redrawn progress bar) can neither stall the reader (a Scanner
	// stops at its token limit and leaves the pipe full) nor grow memory; only the tail is kept.
	buf := make([]byte, 4096)
	for {
		n, rerr := pipe.Read(buf)
		if n > 0 {
			mergeRunsMu.Lock()
			mergeRuns[key]["output"] = tailString(mergeRuns[key]["output"].(string) + string(buf[:n]))
			mergeRunsMu.Unlock()
		}
		if rerr != nil {
			break
		}
	}
	timer.Stop()
	if werr := cmd.Wait(); werr == nil {
		code = 0
	} else if ee, ok := werr.(*exec.ExitError); ok {
		code = ee.ExitCode()
	}
	mergeRunsMu.Lock()
	mergeRuns[key]["status"], mergeRuns[key]["exit_code"] = "done", code
	mergeRunsMu.Unlock()
}

func startMergeRun(root, id string, pr []string) map[string]any {
	key := mergeKey{root, id}
	mergeRunsMu.Lock()
	if st, ok := mergeRuns[key]; ok && st["status"] == "running" {
		mergeRunsMu.Unlock()
		return getMergeRunState(root, id)
	}
	mergeRuns[key] = map[string]any{"status": "running", "output": "", "exit_code": nil, "started_at": time.Now()}
	delete(mergeCmds, key) // t-718b: a stop before the new process registers must not reach the previous, finished one
	mergeRunsMu.Unlock()
	go runMerge(key, append([]string{"merge", id, "--yes"}, pr...)) // t-2906: merge-pr for a GitHub ticket, the worktree branch otherwise
	return getMergeRunState(root, id)
}

// githubStatus is what the board polls per card out on GitHub: cached per (root, ticket) for 30 s, so any number of
// open tabs costs one gh call per ticket per 30 s. Parity with server.py's github_status.
type statusHit struct {
	at  time.Time
	res map[string]any
}

var statusCache = map[mergeKey]statusHit{}

const statusTTL = 30 * time.Second

func githubStatus(root, id string) map[string]any {
	key := mergeKey{root, id}
	mergeRunsMu.Lock()
	if h, ok := statusCache[key]; ok && time.Since(h.at) < statusTTL {
		mergeRunsMu.Unlock()
		return h.res
	}
	mergeRunsMu.Unlock()
	res := runTkt(root, []string{"github-status", id, "--json"})
	if res["ok"] == true {
		var st map[string]any
		if json.Unmarshal([]byte(res["output"].(string)), &st) == nil {
			res["status"] = st
		} else {
			res = map[string]any{"ok": false, "exit_code": res["exit_code"], "output": res["output"]}
		}
	}
	mergeRunsMu.Lock()
	statusCache[key] = statusHit{time.Now(), res}
	mergeRunsMu.Unlock()
	return res
}

var statusInflight = map[mergeKey]bool{}

const waitingTTL = 5 * time.Minute

func softTTL(res map[string]any) time.Duration {
	if st, ok := res["status"].(map[string]any); ok && res["ok"] == true {
		if stage, _ := st["stage"].(string); stage == "results-ready" || stage == "results-in" {
			return waitingTTL
		}
	}
	return statusTTL
}

// githubStatusSoft is githubStatus for a poll that must not wait on GitHub: it answers at once from the cache, however old, and
// starts one background refresh per ticket when the entry is missing or stale. ok is false until the first answer lands. A ticket
// waiting on the user (results ready, imported) changes only when the user acts, so its entry is stale after 5 minutes, not 30 s:
// a refresh is a `git fetch` and several `gh` calls, and the rate limit is shared with the board's cards.
func githubStatusSoft(root, id string) (map[string]any, time.Time, bool) {
	key := mergeKey{root, id}
	mergeRunsMu.Lock()
	h, have := statusCache[key]
	if (!have || time.Since(h.at) >= softTTL(h.res)) && !statusInflight[key] {
		statusInflight[key] = true
		go func() {
			githubStatus(root, id)
			mergeRunsMu.Lock()
			delete(statusInflight, key)
			mergeRunsMu.Unlock()
		}()
	}
	mergeRunsMu.Unlock()
	return h.res, h.at, have // t-a7e0: at is when GitHub was last read for this ticket (the Cloud row's "checked")
}

var issueNumRe = regexp.MustCompile(`#([0-9]+)$`) // the issue number of a github: line (owner/repo#N)

// cloudNow is the clock the Cloud rows' 7-day stall reads; a test pins it (a fixture's fixed dates would otherwise age into stalled).
var cloudNow = time.Now

const cloudStalledAfter = 7 * 24 * time.Hour

// cloudStartingWindow (t-a7e0): a launched session counts as starting this long without a push (board-github.js CLOUD_WORKING_MS).
const cloudStartingWindow = time.Hour

// remoteAgents (t-761b) is the Agents list's Cloud group: a row per ticket out on GitHub (runs: github, a github: line, no
// merged:), from the send until Check & merge lands it. The state is the card's own github-status stage, served by githubStatus
// (cached 30 s per ticket), read without waiting (githubStatusSoft): a poll costs no process when nothing is out on GitHub, and
// otherwise answers at once, with at most one background tkt per ticket per 30 s. A ticket not yet checked is `unknown` and
// `pending`; tkt github-status asks GitHub and takes seconds, which a poll must never wait for. t-1148: a ticket closed here whose
// stage is only branch or sent reads `closed-here`, and a ticket waiting on GitHub (stage sent or branch) with no activity for 7 days reads `stalled`; an open PR waiting on review never does.
func remoteAgents(root string) []map[string]any {
	field := func(t ticket, k string) string {
		if v, ok := t[k].(string); ok {
			return strings.TrimSpace(v)
		}
		return ""
	}
	type cand struct {
		id, title, created, gh string
		closed                 bool
	}
	var cands []cand
	for _, t := range loadTickets(root) {
		id := field(t, "id")
		st := field(t, "status")
		if id == "" || field(t, "runs") != "github" || field(t, "github") == "" || field(t, "merged") != "" || st == "archived" || st == "cancelled" {
			continue
		}
		cands = append(cands, cand{id, field(t, "title"), field(t, "created"), field(t, "github"), st == "closed"})
	}
	sort.Slice(cands, func(i, j int) bool { return cands[i].id < cands[j].id })
	rows := []map[string]any{}
	for _, c := range cands {
		state, newest, stage := "unknown", c.created, ""
		res, checkedAt, have := githubStatusSoft(root, c.id)
		if have && res["ok"] == true {
			if st, ok := res["status"].(map[string]any); ok {
				stage, _ = st["stage"].(string)
				switch stage {
				case "merged":
					continue // landed: the row leaves
				case "sent":
					state = "sent"
					// t-a7e0: a session was launched (tkt send-issue --launch), the launch is the trail's newest event and it has not pushed yet:
					// starting, for an hour (the card's CLOUD_WORKING_MS); a plain send, a re-send after it or an old launch stay sent.
					launched, _ := st["launched"].(string)
					started, _ := st["started"].(string)
					if at, err := time.Parse(time.RFC3339, launched); err == nil && launched == started && cloudNow().Sub(at) < cloudStartingWindow {
						state = "starting"
					}
				case "branch", "pr-open":
					state = "working"
					// t-cd57: an open PR with nothing back (close_here) and nothing pushed or launched within the hour (the card's CLOUD_WORKING_MS): the
					// session may have stopped. The card turns to Close here at the same moment; the row reads the dim "quiet" instead of a spinner that
					// never ends. A PR that is only waiting (no close_here) and a branch keep their rules (t-1148: working until the 7-day stall).
					closeHere, _ := st["close_here"].(bool)
					last := time.Time{}
					for _, k := range []string{"started", "pr_pushed"} {
						if v, _ := st[k].(string); v != "" {
							if at, err := time.Parse(time.RFC3339, v); err == nil && at.After(last) {
								last = at
							}
						}
					}
					if stage == "pr-open" && closeHere && !last.IsZero() && cloudNow().Sub(last) >= cloudStartingWindow {
						state = "quiet"
					}
					// t-b99b: results were imported (land: a local eval-report.md, the ticket still open, the PR open) and the cloud sprint did not finish: nothing runs,
					// a person has the ticket. close_here is the other pr-open shape (nothing came back), which keeps its state.
					if land, _ := st["land"].(bool); stage == "pr-open" && land {
						if closeHere, _ := st["close_here"].(bool); !closeHere {
							state = "unfinished"
						}
					}
				case "results-ready":
					state = "results-ready"
				case "results-in":
					state = "imported"
				}
				for _, k := range []string{"started", "issue_updated", "pr_pushed"} { // t-cd57: the row's age is the last push too
					if v, _ := st[k].(string); v > newest { // RFC 3339 UTC strings order as times
						newest = v
					}
				}
			}
		}
		// t-1148: a ticket closed here with only a branch (or a send) on GitHub has nothing running there; the row says so instead of "working".
		if c.closed && (stage == "branch" || stage == "sent") {
			state = "closed-here"
		}
		since := "" // the newest activity as the server read it: stable between polls, so an unchanged poll is an empty 304 (the shell turns it into an age)
		if _, err := time.Parse(time.RFC3339, newest); err == nil {
			since = newest
		}
		// t-1148: a send or a branch with no activity for 7 days is not "working": the session is gone or never started. An open PR (pr-open) is waiting on a person, not a session.
		if at, err := time.Parse(time.RFC3339, since); (stage == "sent" || stage == "branch") && state != "closed-here" && err == nil && cloudNow().Sub(at) > cloudStalledAfter {
			state = "stalled"
		}
		issue := ""
		if m := issueNumRe.FindStringSubmatch(c.gh); m != nil {
			issue = m[1]
		}
		row := map[string]any{"id": c.id, "title": c.title, "state": state, "issue": issue, "since": since, "pending": !have}
		if have && res["ok"] == true && !checkedAt.IsZero() { // a failed read is not a check (the row says "could not be checked")
			row["checked"] = checkedAt.UTC().Format(time.RFC3339) // t-a7e0: the last real GitHub read, for the row's "checked … ago"
		}
		rows = append(rows, row)
	}
	return rows
}

// githubDoctor: t-90a3's readiness checks for Factory › GitHub (t-9641), parsed into "doctor".
func githubDoctor(root string) map[string]any {
	res := runTkt(root, []string{"github-doctor", "--json"})
	if res["ok"] == true {
		var d map[string]any
		if json.Unmarshal([]byte(res["output"].(string)), &d) == nil {
			res["doctor"] = d
		} else {
			res = map[string]any{"ok": false, "exit_code": res["exit_code"], "output": res["output"]}
		}
	}
	return res
}

var digitsRe = regexp.MustCompile(`^[0-9]{1,8}$`)

// githubIntake: Factory › GitHub's Intake box (t-9641). "intake" is `tkt sync-issues --dry-run --json` (the issues
// labelled canon that no ticket links to yet); "last_synced" is the newest github.synced event for this project, or nil.
// Event lines are untrusted: a count that is not digits is not shown.
func githubIntake(root string) map[string]any {
	res := runTktMax(root, []string{"sync-issues", "--dry-run", "--json"}, intakeMax)
	if res["ok"] == true {
		var d map[string]any
		if json.Unmarshal([]byte(res["output"].(string)), &d) != nil {
			return map[string]any{"ok": false, "exit_code": res["exit_code"], "output": res["output"]}
		}
		res = map[string]any{"ok": true, "exit_code": 0, "intake": d}
	}
	addIntakeLog(res, root)
	return res
}

// addIntakeLog adds what the activity log knows to the Intake answer: "last_synced" (the newest github.synced for the project, or nil) and
// "keep_days", how far back the log reaches (t-1bd5), so the page can say "none in the last N days" instead of "never".
func addIntakeLog(res map[string]any, root string) {
	res["last_synced"] = nil
	res["keep_days"] = settings.RetentionDays(events.Home())
	if ev, ok := events.Latest(events.Home(), "github.synced", resolvedOrAbs(root), func(e events.Event) bool { return digitsRe.MatchString(e.Data["count"]) }); ok {
		res["last_synced"] = map[string]any{"ts": ev.TS.Format("2006-01-02T15:04:05.000Z"), "count": ev.Data["count"]}
	}
}

func getMergeRunState(root, id string) map[string]any {
	mergeRunsMu.Lock()
	defer mergeRunsMu.Unlock()
	st, ok := mergeRuns[mergeKey{root, id}]
	if !ok {
		return map[string]any{"status": "idle"}
	}
	res := map[string]any{"status": st["status"], "output": st["output"], "exit_code": st["exit_code"]}
	if st["status"] == "running" {
		res["elapsed"] = time.Since(st["started_at"].(time.Time)).Seconds()
	}
	return res
}

var staticNameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*\.(css|js)$`)

// serveStatic serves the board's own CSS and JS modules (t-9b2d) from the static/ folder beside
// app.html. A flat name only (no '/', '..' or '%'; Go has already decoded the path), and the real
// file must be static/<name> itself, so a link planted there cannot lead out. no-store like the
// HTML: a sheet cached from before `canon update` would mix old and new.
func serveStatic(w http.ResponseWriter, r *http.Request, name string) {
	m := staticNameRe.FindStringSubmatch(name)
	if m == nil {
		http.NotFound(w, r)
		return
	}
	dir, err := filepath.EvalSymlinks(filepath.Join(filepath.Dir(appHTML), "static"))
	if err != nil {
		http.NotFound(w, r)
		return
	}
	// t-2800: a plain file in static/ (no link at all), read through the folder's os.Root
	loc := rootLoc{dir: dir, rel: name}
	if fi, err := loc.lstat(); err != nil || !fi.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	body, err := loc.read()
	if err != nil {
		http.NotFound(w, r)
		return
	}
	ctype := "text/css; charset=utf-8"
	if m[1] == "js" {
		ctype = "text/javascript; charset=utf-8"
	}
	w.Header().Set("Cache-Control", "no-store")
	serveBytes(w, body, ctype)
}

func serveFile(w http.ResponseWriter, path, contentType string) {
	body, err := os.ReadFile(path)
	if err != nil {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	serveBytes(w, body, contentType)
}

// serveBytes is serveFile for bytes a caller read through an os.Root (t-2800).
func serveBytes(w http.ResponseWriter, body []byte, contentType string) {
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	if strings.HasPrefix(contentType, "text/html") {
		w.Header().Set("Cache-Control", "no-store") // t-07c8: always serve fresh (local dev tool)
	}
	w.Write(body) // #nosec G705 -- callers pass the board's own app/cockpit files or image-extension paths only (screenshotPathRe, imageExts)
}

func sendText(w http.ResponseWriter, text string) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Content-Length", strconv.Itoa(len(text)))
	w.Write([]byte(text))
}

func sendJSON(w http.ResponseWriter, data any) {
	body, _ := json.Marshal(data)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.Write(body)
}

// sendJSONCond (t-c21a) is sendJSON for a polled route: the ETag is a hash of the exact reply, so any change to the reply
// changes it, and a poll that already holds this reply gets an empty 304 instead of the body.
func sendJSONCond(w http.ResponseWriter, r *http.Request, data any) {
	body, _ := json.Marshal(data)
	sum := sha256.Sum256(body)
	etag := `"` + hex.EncodeToString(sum[:12]) + `"`
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", "no-cache")
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.Write(body)
}

func sendJSONStatus(w http.ResponseWriter, data any, status int) {
	body, _ := json.Marshal(data)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	w.Write(body)
}

// ── Canon Cockpit project registry (t-9917) ───────────────────────────────
// The project registry: ~/.canon/cockpit/projects.json,
// a JSON array of {id,path,name,description,added}. id = first 12 hex of
// sha256(resolved abs path). Field order pinned via the struct tags below to
// keep the layout earlier installs wrote (tools/canon and the daemon read it). Paths +
// descriptions only, no secrets (DECISIONS t-06cc: no encryption).

type registryProject struct {
	ID          string `json:"id"`
	Path        string `json:"path"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Added       string `json:"added"`
}

// projectView is what GET /api/projects answers: a registry entry plus whether its folder still exists (t-3ba0). It is computed on
// every read and never saved, so a folder that comes back is normal on the next load.
type projectView struct {
	registryProject
	Missing bool `json:"missing,omitempty"`
}

func projectsView() []projectView {
	entries := registryLoad()
	out := make([]projectView, 0, len(entries))
	for _, e := range entries {
		_, err := os.Stat(e.Path)
		out = append(out, projectView{registryProject: e, Missing: os.IsNotExist(err)})
	}
	return out
}

func registryDir() string {
	home := os.Getenv("CANON_HOME")
	if home == "" {
		h, _ := os.UserHomeDir()
		home = filepath.Join(h, ".canon")
	}
	return filepath.Join(home, "cockpit")
}

func registryFile() string { return filepath.Join(registryDir(), "projects.json") }

func registryID(absPath string) string {
	sum := sha256.Sum256([]byte(absPath))
	return hex.EncodeToString(sum[:])[:12]
}

func registryLoad() []registryProject {
	data, err := os.ReadFile(registryFile())
	if err != nil {
		return []registryProject{}
	}
	var entries []registryProject
	if json.Unmarshal(data, &entries) != nil {
		return []registryProject{}
	}
	return entries
}

func registrySave(entries []registryProject) error {
	d := registryDir()
	if err := os.MkdirAll(d, 0o700); err != nil {
		return err
	}
	// The layout earlier installs wrote: 2-space indent, non-ASCII kept, trailing newline.
	// json.MarshalIndent HTML-escapes & < > (→ \u0026 …); Python does not, so a
	// path/description containing those chars would diverge (t-9917 review finding).
	// json.Encoder with SetEscapeHTML(false) + SetIndent produces the literal chars.
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(entries); err != nil { // Encode already appends a trailing "\n"
		return err
	}
	body := buf.Bytes()
	if err := os.WriteFile(registryFile(), body, 0o600); err != nil {
		return err
	}
	return nil
}

// t-7e36: Admin > Model Tiers registry. Board-wide (not per-project, not
// daemon-owned), mirrors server.py's load_model_tiers/save_model_tiers. A
// model id is validated here because it later becomes a
// ~/.codex/agents/<id>.toml filename in the follow-up ticket (t-ef27).
func loadModelTiers() map[string]any {
	return common.LoadModelTiers(modelTiersUserFile(), modelTiersPath)
}

// ── User themes (t-f889) — mirrors server.py's list_themes/open_themes_folder ──
// $CANON_HOME/themes/*.json: files anyone can drop there, so untrusted. Every rule and reason string matches
// static/theme-data.js; tests/theme-files-parity.sh holds both to theme.schema.json (never read at runtime).
var (
	themeKeys   = []string{"bg", "surface", "border", "text", "body", "muted", "accent", "ok", "warn", "bad", "info", "term"}
	themeFileRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,29}\.json$`)
	themeNameRe = regexp.MustCompile(`^[A-Za-z0-9 ._()+-]{1,40}$`)
	themeHexRe  = regexp.MustCompile(`^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$`)
)

const (
	themeMaxBytes = 16384
	themeMaxFiles = 50
	themeMaxDepth = 8
)

type userTheme struct {
	ID     string            `json:"id"`
	File   string            `json:"file"`
	Name   string            `json:"name"`
	Mode   string            `json:"mode"`
	Colors map[string]string `json:"colors"`
}

type rejectedTheme struct {
	File   string `json:"file"`
	Reason string `json:"reason"`
}

type themeList struct {
	Dir      string          `json:"dir"`
	Themes   []userTheme     `json:"themes"`
	Rejected []rejectedTheme `json:"rejected"`
	Error    string          `json:"error,omitempty"`
	Exists   bool            `json:"exists"` // t-6541: the folder is there (the popover offers Show, not Create)
}

func themesDir() string {
	home := os.Getenv("CANON_HOME")
	if home == "" {
		h, _ := os.UserHomeDir()
		home = filepath.Join(h, ".canon")
	}
	return filepath.Join(home, "themes")
}

// themeCheck: a parsed theme file -> the theme, or a reason.
func themeCheck(data any) (userTheme, string) {
	obj, ok := data.(map[string]any)
	_, hasName := obj["name"]
	_, hasMode := obj["mode"]
	_, hasColors := obj["colors"]
	if !ok || len(obj) != 3 || !hasName || !hasMode || !hasColors {
		return userTheme{}, "must be an object with exactly name, mode and colors"
	}
	name, ok := obj["name"].(string)
	if !ok || !themeNameRe.MatchString(name) {
		return userTheme{}, "name must be 1-40 letters, digits, spaces or . _ ( ) + -"
	}
	mode, ok := obj["mode"].(string)
	if !ok || (mode != "light" && mode != "dark") {
		return userTheme{}, "mode must be light or dark"
	}
	colors, ok := obj["colors"].(map[string]any)
	if !ok || len(colors) != len(themeKeys) {
		return userTheme{}, "colors must have exactly the 12 keys"
	}
	for _, k := range themeKeys {
		if _, has := colors[k]; !has {
			return userTheme{}, "colors must have exactly the 12 keys"
		}
	}
	out := map[string]string{}
	for _, k := range themeKeys {
		v, ok := colors[k].(string)
		if !ok || !themeHexRe.MatchString(v) {
			return userTheme{}, "colors." + k + " must be #rgb or #rrggbb"
		}
		out[k] = v
	}
	return userTheme{Name: name, Mode: mode, Colors: out}, ""
}

// themeRead: one directory entry -> the theme, or a reason. Checks run in server.py's order.
func themeRead(dir, name string) (userTheme, string) {
	loc := rootLoc{dir: dir, rel: name} // t-2800: read through the themes folder's os.Root
	st, err := loc.lstat()
	if err != nil {
		return userTheme{}, "cannot be read"
	}
	if st.Mode()&os.ModeSymlink != 0 {
		return userTheme{}, "symbolic links are not read"
	}
	if !st.Mode().IsRegular() {
		return userTheme{}, "not a regular file"
	}
	f, err := loc.openNonblock()
	if err != nil {
		return userTheme{}, "cannot be read"
	}
	defer f.Close()
	// the file must still be the one Lstat saw and still regular (swapped for a link or a FIFO in between: refused, t-adcb)
	if fst, err := f.Stat(); err != nil || !common.SameRegular(st, fst) {
		return userTheme{}, "not a regular file"
	}
	raw, err := io.ReadAll(io.LimitReader(f, themeMaxBytes+1))
	if err != nil {
		return userTheme{}, "cannot be read"
	}
	if len(raw) > themeMaxBytes {
		return userTheme{}, "larger than 16 KiB"
	}
	if bytes.HasPrefix(raw, []byte{0xef, 0xbb, 0xbf}) {
		return userTheme{}, "starts with a byte order mark"
	}
	if !utf8.Valid(raw) {
		return userTheme{}, "not valid UTF-8"
	}
	if themeTooDeep(raw) {
		return userTheme{}, "nested too deeply"
	}
	// UseNumber: 1e999 is valid JSON (server.py reads it as inf), not a decode error
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var data any
	if err := dec.Decode(&data); err != nil {
		return userTheme{}, "not valid JSON"
	}
	if _, err := dec.Token(); err != io.EOF {
		return userTheme{}, "not valid JSON"
	}
	return themeCheck(data)
}

// themeTooDeep: brackets outside strings deeper than themeMaxDepth
// (its parser hits RecursionError where Go's does not, so both refuse deep nesting first).
func themeTooDeep(raw []byte) bool {
	depth, inStr, esc := 0, false, false
	for _, ch := range raw {
		switch {
		case inStr && esc:
			esc = false
		case inStr && ch == '\\':
			esc = true
		case inStr && ch == '"':
			inStr = false
		case inStr:
		case ch == '"':
			inStr = true
		case ch == '[' || ch == '{':
			depth++
			if depth > themeMaxDepth {
				return true
			}
		case ch == ']' || ch == '}':
			depth--
		}
	}
	return false
}

func listThemes() themeList {
	d := themesDir()
	out := themeList{Dir: d, Themes: []userTheme{}, Rejected: []rejectedTheme{}}
	entries, err := os.ReadDir(d)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			out.Error = "the themes folder cannot be read"
			out.Exists = true
		}
		return out
	}
	out.Exists = true
	var files []string
	for _, e := range entries {
		n := e.Name()
		if utf8.ValidString(n) && strings.HasSuffix(n, ".json") {
			files = append(files, n)
		}
	}
	sort.Strings(files)
	for i, n := range files {
		if i >= themeMaxFiles {
			out.Rejected = append(out.Rejected, rejectedTheme{n, "too many theme files (at most 50)"})
			continue
		}
		if !themeFileRe.MatchString(n) {
			out.Rejected = append(out.Rejected, rejectedTheme{n, "file name must be lowercase letters, digits and dashes (at most 30)"})
			continue
		}
		t, reason := themeRead(d, n)
		if reason != "" {
			out.Rejected = append(out.Rejected, rejectedTheme{n, reason})
			continue
		}
		t.ID, t.File = "user-"+strings.TrimSuffix(n, ".json"), n
		out.Themes = append(out.Themes, t)
	}
	return out
}

// themeOpener: CANON_OPEN_BIN replaces the launcher (tests); without it, SPRINT_CHECK_NO_BROWSER=1 launches nothing
// (t-269d).
func themeOpener() string {
	if o := os.Getenv("CANON_OPEN_BIN"); o != "" {
		return o
	}
	if os.Getenv("SPRINT_CHECK_NO_BROWSER") == "1" {
		return ""
	}
	switch runtime.GOOS {
	case "windows":
		return "explorer"
	case "darwin":
		return "open"
	}
	return "xdg-open"
}

// openThemesFolder creates the themes folder if absent (seeding example.json and README.md only then) and opens it.
// The path is fixed: nothing from the request reaches it or the launcher.
func openThemesFolder() map[string]any {
	d := themesDir()
	created := false
	// absent: create it (another request may win the race: then it simply exists). Any other error (a file in the
	// way, a link loop, no permission) means it is not a usable folder.
	st, err := os.Stat(d)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return map[string]any{"ok": false, "error": "the themes path is not a folder"}
	}
	if err != nil {
		if os.MkdirAll(filepath.Dir(d), 0o755) != nil {
			return map[string]any{"ok": false, "error": "could not create the themes folder"}
		}
		if err := os.Mkdir(d, 0o755); err == nil {
			created = true
		} else if !errors.Is(err, os.ErrExist) {
			return map[string]any{"ok": false, "error": "could not create the themes folder"}
		}
		if st, err = os.Stat(d); err != nil {
			return map[string]any{"ok": false, "error": "the themes path is not a folder"}
		}
	}
	if !st.IsDir() {
		return map[string]any{"ok": false, "error": "the themes path is not a folder"}
	}
	if created {
		seed := filepath.Join(filepath.Dir(appHTML), "theme-seed")
		for _, name := range []string{"example.json", "README.md"} {
			data, err := os.ReadFile(filepath.Join(seed, name))
			if err != nil {
				continue
			}
			// never overwrite
			if f, err := os.OpenFile(filepath.Join(d, name), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644); err == nil {
				f.Write(data)
				f.Close()
			}
		}
	}
	launched := false
	if opener := themeOpener(); opener != "" {
		cmd := exec.Command(opener, d)
		if err := cmd.Start(); err != nil {
			return map[string]any{"ok": false, "error": "could not open the themes folder"}
		}
		go cmd.Wait()
		launched = true
	}
	return map[string]any{"ok": true, "dir": d, "created": created, "launched": launched}
}

// t-5df2: edits live in the Cockpit data dir (gitignored); modelTiersPath is the
// tracked, read-only seed. Writing it dirtied the clone and blocked `canon update`.
func modelTiersUserFile() string { return common.ModelTiersUserFile() }

func modelTiersValid(data map[string]any) bool {
	models, ok := data["models"].(map[string]any)
	if !ok {
		return false
	}
	defaults, ok := data["defaults"].(map[string]any)
	if !ok {
		return false
	}
	for _, entriesRaw := range models {
		entries, ok := entriesRaw.([]any)
		if !ok {
			return false
		}
		for _, mRaw := range entries {
			m, ok := mRaw.(map[string]any)
			if !ok || !modelIDRe.MatchString(fmt.Sprint(m["id"])) {
				return false
			}
			if alias, hasAlias := m["alias"]; hasAlias && alias != nil { // t-d40b: a null alias means none; any other non-text value is refused
				text, isText := alias.(string)
				if !isText || (text != "" && !modelIDRe.MatchString(text)) {
					return false
				}
			}
		}
	}
	for step, perProviderRaw := range defaults {
		perProvider, ok := perProviderRaw.(map[string]any)
		if !ok {
			return false
		}
		for _, modelID := range perProvider {
			if fmt.Sprint(modelID) == "" && common.TierStepOptional[step] { // t-864c: Off (no pick) on an optional step
				continue
			}
			if !modelIDRe.MatchString(fmt.Sprint(modelID)) {
				return false
			}
		}
	}
	return modelTiersConsistent(data)
}

// retiredSourcesKey is the field GET /api/admin/model-tiers adds when its read dropped retired sources (t-a324); a save strips it.
const retiredSourcesKey = "retired_api_sources"

// cacheRateProblem (t-8cdd) names the first model whose cache_read_rate a save cannot hold, or "". No rate (or null) is fine.
func cacheRateProblem(data map[string]any) string {
	models, _ := data["models"].(map[string]any)
	for _, list := range models {
		for _, e := range anySlice(list) {
			m, _ := e.(map[string]any)
			if m["cache_read_rate"] == nil {
				continue
			}
			if _, ok := common.CacheReadRate(m); !ok {
				return fmt.Sprintf("%v: the cache read rate must be above 0 and at most 1", m["id"])
			}
		}
	}
	return ""
}

func saveModelTiers(data map[string]any) map[string]any {
	if reset, ok := data["reset"].(bool); ok && reset && len(data) == 1 {
		if err := os.Remove(modelTiersUserFile()); err != nil && !os.IsNotExist(err) {
			return map[string]any{"ok": false, "error": err.Error()}
		}
		return map[string]any{"ok": true}
	}
	delete(data, "presets")         // t-f5fa: canon's presets live in the seed only
	delete(data, retiredSourcesKey) // t-a324: the read's count, never part of the file
	common.DropRetiredSteps(data)   // t-f38f: a page loaded before the Lite evaluator went still posts its pick
	if hasRetiredSource(data) {
		return map[string]any{"ok": false, "error": retiredSourceKind}
	}
	if why := common.ChecksTierProblem(data, canonPresetIDs()); why != "" { // t-525d: the stored checks tier steers which close gates run
		return map[string]any{"ok": false, "error": "invalid model-tiers payload: " + why}
	}
	if why := common.MyPresetsProblem(data, canonPresetIDs(), canonPresetNames()...); why != "" {
		return map[string]any{"ok": false, "error": "invalid model-tiers payload: " + why}
	}
	if why := cacheRateProblem(data); why != "" { // t-8cdd
		return map[string]any{"ok": false, "error": "invalid model-tiers payload: " + why}
	}
	if !modelTiersValid(data) {
		if why := common.TierDefaultsProblem(data); why != "" { // t-8f6d: name the default a person must change
			return map[string]any{"ok": false, "error": "invalid model-tiers payload: " + why}
		}
		return map[string]any{"ok": false, "error": "invalid model-tiers payload (bad id or shape)"}
	}
	released := common.ReleaseAdopted(data) // t-4ab3
	body, err := json.MarshalIndent(data, "", "  ")
	if err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	if err := os.MkdirAll(registryDir(), 0o755); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	if err := os.WriteFile(modelTiersUserFile(), append(body, '\n'), 0o644); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}
	}
	res := map[string]any{"ok": true}
	if len(released) > 0 {
		res["released"] = released // the page's own copy still has the flag
	}
	return res
}

func registryAdd(path, description string) map[string]any {
	raw := strings.TrimSpace(path)
	if raw == "" {
		return map[string]any{"ok": false, "error": "Path is required."}
	}
	if strings.HasPrefix(raw, "~") {
		if h, err := os.UserHomeDir(); err == nil {
			raw = filepath.Join(h, strings.TrimPrefix(raw, "~"))
		}
	}
	abs, err := filepath.Abs(raw)
	if err != nil {
		return map[string]any{"ok": false, "error": "Path does not exist."}
	}
	resolved, err := filepath.EvalSymlinks(abs)
	if err != nil {
		return map[string]any{"ok": false, "error": "Path does not exist."}
	}
	info, err := os.Stat(resolved)
	if err != nil {
		return map[string]any{"ok": false, "error": "Path does not exist."}
	}
	if !info.IsDir() {
		return map[string]any{"ok": false, "error": "Path is not a directory."}
	}
	warning := ""
	if !exists(filepath.Join(resolved, ".git")) {
		// t-07c8: git relaxed to a non-blocking warning — register anyway.
		warning = "Path is not a git repository!"
	}
	id := registryID(resolved)
	entries := registryLoad()
	for _, e := range entries {
		if e.ID == id {
			return map[string]any{"ok": false, "error": "Project already registered."}
		}
	}
	p := registryProject{
		ID:          id,
		Path:        resolved,
		Name:        filepath.Base(resolved),
		Description: strings.TrimSpace(description),
		Added:       time.Now().Format("2006-01-02"),
	}
	entries = append(entries, p)
	if err := registrySave(entries); err != nil {
		return map[string]any{"ok": false, "error": "Could not write registry."}
	}
	res := map[string]any{"ok": true, "project": p}
	if warning != "" {
		res["warning"] = warning
	}
	return res
}

func registryRemove(id string) map[string]any {
	entries := registryLoad()
	kept := make([]registryProject, 0, len(entries))
	for _, e := range entries {
		if e.ID != id {
			kept = append(kept, e)
		}
	}
	removed := len(kept) != len(entries)
	if removed {
		registrySave(kept)
	}
	return map[string]any{"ok": true, "removed": removed}
}

// ── Per-request project scoping (t-a55a, Phase 2a) ─────────────────────────
// Mirror of server.py's effective_root/project_stats. Read endpoints accept
// ?project=<registry-id>; effectiveRoot resolves it to that registered
// project's path (trust boundary: registered id only, never a raw path).
// Returns (root, ok) — ok=false means an unknown id → caller sends 400. An
// absent param yields (projectRoot, true) — today's behavior unchanged.

func effectiveRoot(r *http.Request) (string, bool) {
	pid := strings.TrimSpace(r.URL.Query().Get("project"))
	if pid == "" {
		return projectRoot, true
	}
	for _, e := range registryLoad() {
		if e.ID == pid {
			return e.Path, true
		}
	}
	return "", false
}

func ticketsDirForRoot(root string) string {
	if root == "" {
		return ticketsDir
	}
	return filepath.Join(root, ".tickets")
}

func rootOr(root string) string {
	if root == "" {
		return projectRoot
	}
	return root
}

func runGitIn(root string, args ...string) string {
	cmd := exec.Command("git", args...)
	cmd.Dir = rootOr(root)
	var out bytes.Buffer
	cmd.Stdout = &out
	_ = cmd.Run()
	return strings.TrimSpace(out.String())
}

// t-1b88: read-only directory browser backing the Add-Project "Browse" picker —
// byte-parity with server.py's browse_dirs. Lists ONLY subdirectory names/paths
// (never files, never file contents). Empty path → home; '~' expanded.
func browseDirs(path string, showHidden bool) map[string]any {
	base := strings.TrimSpace(path)
	if base == "" {
		if h, err := os.UserHomeDir(); err == nil {
			base = h
		} else {
			base = string(filepath.Separator)
		}
	} else if base == "~" || strings.HasPrefix(base, "~"+string(filepath.Separator)) {
		if h, err := os.UserHomeDir(); err == nil {
			base = h + base[1:]
		}
	}
	abs, err := filepath.Abs(base)
	if err != nil {
		return map[string]any{"error": "invalid path"}
	}
	if resolved, err := filepath.EvalSymlinks(abs); err == nil {
		abs = resolved
	}
	fi, err := os.Stat(abs)
	if err != nil || !fi.IsDir() {
		return map[string]any{"error": "not a directory"}
	}
	ents, err := os.ReadDir(abs)
	if err != nil {
		return map[string]any{"error": "cannot read directory"}
	}
	entries := []map[string]any{}
	for _, e := range ents {
		if !showHidden && strings.HasPrefix(e.Name(), ".") {
			continue // t-340d: hide dotfolders by default
		}
		isDir := e.IsDir()
		if !isDir && e.Type()&os.ModeSymlink != 0 { // follow a symlink to a dir
			if st, err := os.Stat(filepath.Join(abs, e.Name())); err == nil && st.IsDir() {
				isDir = true
			}
		}
		if isDir {
			entries = append(entries, map[string]any{"name": e.Name(), "path": filepath.Join(abs, e.Name())})
		}
	}
	sort.Slice(entries, func(i, j int) bool {
		return strings.ToLower(entries[i]["name"].(string)) < strings.ToLower(entries[j]["name"].(string))
	})
	var parent any
	if p := filepath.Dir(abs); p != abs {
		parent = p
	}
	return map[string]any{"path": abs, "parent": parent, "entries": entries}
}

func projectStats(root string) map[string]any {
	updated := ""
	if iso := runGitIn(root, "log", "-1", "--format=%cI"); iso != "" {
		if when, err := time.Parse(time.RFC3339, strings.TrimSpace(iso)); err == nil {
			secs := int(time.Since(when).Seconds())
			switch {
			case secs < 60:
				updated = "just now"
			case secs < 3600:
				updated = fmt.Sprintf("%dm ago", secs/60)
			case secs < 86400:
				updated = fmt.Sprintf("%dh ago", secs/3600)
			default:
				updated = fmt.Sprintf("%dd ago", secs/86400)
			}
		}
	}
	ticketCount := 0
	if matches, err := filepath.Glob(filepath.Join(ticketsDirForRoot(root), "*", "ticket.md")); err == nil {
		ticketCount = len(matches)
	}
	return map[string]any{"updated": updated, "ticket_count": ticketCount, "skills": registeredSkills(root)}
}

// t-7485: parse the project's AGENTS.md "Active canon skills" (AI-SKILLS) table —
// byte-parity with server.py's registered_skills. Pure read, no subprocess.
// Returns a non-nil empty slice when absent so JSON marshals to [] (not null),
// matching Python's []. Names in AGENTS.md table order.
var aiSkillsBlockRe = regexp.MustCompile(`(?s)<!--\s*AI-SKILLS:BEGIN\s*-->(.*?)<!--\s*AI-SKILLS:END\s*-->`)

func registeredSkills(root string) []string {
	names := []string{}
	raw, err := (rootLoc{dir: root, rel: "AGENTS.md"}).readMax(ticketFileMax) // t-f172: an in-root link (AGENTS.md -> CLAUDE.md) still reads
	if err != nil {
		return names
	}
	m := aiSkillsBlockRe.FindSubmatch(raw)
	if m == nil {
		return names
	}
	for _, line := range strings.Split(string(m[1]), "\n") {
		if !strings.HasPrefix(line, "| ") { // skips the |---| separator and non-rows
			continue
		}
		cells := strings.Split(line, "|") // ["", " name ", " category ", " source ", ""]
		if len(cells) < 2 {
			continue
		}
		name := strings.TrimSpace(cells[1])
		if name == "" || strings.EqualFold(name, "skill") { // skip header
			continue
		}
		names = append(names, name)
	}
	return names
}

func skillsShPath() string {
	return common.EnvOr("SKILLS_SH_BIN", filepath.Join(toolsDir, "skills.sh"))
}

// registerSkill registers the fixed literal `sprint` skill into `root` via a
// non-interactive, timeout-bounded `bash skills.sh add sprint <root>` (argv list,
// no shell string). Byte-parity with server.py's register_skill. Only 'sprint' is
// accepted — the trust boundary is a constant skill name + a registry-resolved
// root, never a client path. Degrades to {ok:false,unsupported:true,cmd} where
// bash/skills.sh is unavailable.
func registerSkill(root, skill string) map[string]any {
	if skill != "sprint" && skill != "efficiency" { // fixed allowlist (t-96c3); never an arbitrary client value
		return map[string]any{"ok": false, "error": "only sprint / efficiency can be registered from the Cockpit"}
	}
	hint := fmt.Sprintf("%s add %s %s", skillsShPath(), skill, root)
	// t-b47a: Stdin=nil alone does not make skills.sh's setup prompts non-interactive (they read /dev/tty directly), so
	// SKILLS_SH_ASSUME_YES applies each project-scoped prompt's recommended default. t-6541: run through runSkillsSh, the one runner.
	out, unsupported, err := runSkillsSh(root, 60*time.Second, []string{"SKILLS_SH_ASSUME_YES=1"}, "add", skill, root)
	if unsupported {
		return map[string]any{"ok": false, "unsupported": true, "cmd": hint}
	}
	if err != nil {
		// Parity with server.py: a completed-but-nonzero run → {error}.
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			msg = "skills.sh failed"
		}
		if len(msg) > 400 {
			msg = msg[:400]
		}
		return map[string]any{"ok": false, "error": msg, "cmd": hint}
	}
	return map[string]any{"ok": true, "skills": registeredSkills(root)}
}

// t-d538: opt-in "Track changes" — mirror of server.py track_changes (byte-parity on the
// .gitignore and the JSON shapes). The daemon only trusts git work trees, so a non-git
// project can't run agents until it tracks changes.
const trackChangesGitignore = "# Added by canon when this folder started tracking changes.\n" +
	".DS_Store\nThumbs.db\ndesktop.ini\n" +
	"node_modules/\n.venv/\n__pycache__/\ndist/\nbuild/\n" +
	"*.mp4\n*.mov\n*.zip\n" +
	firstSnapshotIgnoreEntries // t-a854: the credential shapes a first snapshot must not save

const trackChangesMessage = "chore: start tracking changes with canon"

// Path-segment prefix → service name. Warn-only: a miss just skips the warning.
var syncedMarkers = [][2]string{{"mobile documents", "iCloud Drive"}, {"cloudstorage", "cloud storage"},
	{"dropbox", "Dropbox"}, {"onedrive", "OneDrive"}, {"google drive", "Google Drive"}, {"my drive", "Google Drive"}}

func syncedService(path string) any {
	for _, seg := range pathSepRe.Split(strings.ToLower(path), -1) {
		for _, m := range syncedMarkers {
			if strings.HasPrefix(seg, m[0]) {
				return m[1]
			}
		}
	}
	return nil
}

func insideWorkTree(root string) bool {
	out, _, _ := gitOutIn(root, 10*time.Second, "rev-parse", "--is-inside-work-tree")
	return strings.TrimSpace(out) == "true"
}

// trackChangesRoot: ?project=<id> → that registered folder; ?project=default → this board's own
// root. Absent/empty → "project is required"; unknown id → ok=false with an empty message (400).
func trackChangesRoot(r *http.Request) (string, string, bool) {
	pid := strings.TrimSpace(r.URL.Query().Get("project"))
	if pid == "" {
		return "", "project is required", false
	}
	if pid == "default" {
		return projectRoot, "", true
	}
	root, ok := effectiveRoot(r)
	return root, "", ok
}

func trackChangesState(root string) map[string]any {
	_, gitErr := exec.LookPath("git")
	return map[string]any{"ok": true, "tracking": insideWorkTree(root), "synced": syncedService(root), "git_available": gitErr == nil}
}

// trackChanges refuses on any existing .git (a broken repo must never be reinitialized and
// then deleted by the rollback) and inside a parent repo; on failure it removes only what
// this call created.
func trackChanges(root string, confirm any) map[string]any {
	fail := func(msg string) map[string]any { return map[string]any{"ok": false, "error": msg} }
	if confirm != true {
		return fail("Track changes needs confirm: true.")
	}
	if _, err := exec.LookPath("git"); err != nil {
		return fail("Version history needs Git, which isn't installed on this computer. You can keep working without it.")
	}
	gitDir, ignore := filepath.Join(root, ".git"), filepath.Join(root, ".gitignore")
	if _, err := os.Lstat(gitDir); err == nil {
		return fail("This folder already has a .git. Fix or remove it yourself; canon will not touch it.")
	}
	if insideWorkTree(root) {
		return fail("This folder is already inside a git repository.")
	}
	// t-d8af: the user's own bytes, kept only for a regular file canon can read, so a failed start can put them back after
	// EnsureCanonIgnored (and, t-a88d, skills.sh git-setup for .gitattributes) appended canon's lines (a link or an unreadable file is
	// never written, by them or by the rollback).
	keep := func(p string) (had, regular, readable bool, raw []byte) {
		fi, err := os.Lstat(p)
		if err != nil || !fi.Mode().IsRegular() { // never read a FIFO or a link: a read could block Turn on git
			return err == nil, false, false, nil
		}
		raw, err = os.ReadFile(p)
		return true, true, err == nil, raw
	}
	hadIgnore, _, canRestore, origIgnore := keep(ignore)
	attrs := filepath.Join(root, ".gitattributes")
	hadAttrs, attrsRegular, canRestoreAttrs, origAttrs := keep(attrs)
	created, wroteIgnore, appendedIgnore, ranSetup := false, false, false, false
	var gitEnv []string
	git := func(args ...string) (string, error) {
		out, errOut, err := gitOutEnv(root, 20*time.Second, gitEnv, args...)
		if err != nil {
			msg := strings.TrimSpace(errOut)
			if msg == "" {
				msg = strings.TrimSpace(out)
			}
			if msg == "" {
				msg = "git " + args[0] + " failed"
			}
			if len(msg) > 300 {
				msg = msg[:300]
			}
			return "", errors.New(msg)
		}
		return strings.TrimSpace(out), nil
	}
	rollback := func(err error) map[string]any {
		if created {
			_ = os.RemoveAll(gitDir)
		}
		if wroteIgnore {
			_ = os.Remove(ignore)
		} else if appendedIgnore && canRestore {
			_ = common.WriteFileNoFollow(ignore, origIgnore)
		}
		if ranSetup {
			if _, regular, _, now := keep(attrs); regular && !hadAttrs {
				_ = os.Remove(attrs)
			} else if regular && canRestoreAttrs && !bytes.Equal(now, origAttrs) {
				_ = common.WriteFileNoFollow(attrs, origAttrs)
			}
		}
		msg := "Could not start tracking changes: " + err.Error()
		if len(msg) > 400 {
			msg = msg[:400]
		}
		return fail(msg)
	}
	created = true // .git was absent a moment ago, so anything there from now on is ours
	if _, err := git("init", "-q"); err != nil {
		return rollback(err)
	}
	// t-a88d: git reads .gitattributes on every add and commit, and waits forever on a FIFO there: point it at the empty tree instead.
	// An older git ignores the variable (2.43 honours it): then the 20 s limit ends the wait and Turn on git fails.
	if hadAttrs && !attrsRegular {
		if tree, err := git("hash-object", "-t", "tree", "--stdin"); err == nil {
			gitEnv = []string{"GIT_ATTR_SOURCE=" + tree}
		}
	}
	if !hadIgnore {
		if err := os.WriteFile(ignore, []byte(trackChangesGitignore), 0o644); err != nil {
			return rollback(err)
		}
		wroteIgnore = true
	}
	// t-d8af: a folder that got canon's skills before git keeps canon's mirror out of its history from the first commit on.
	if did := common.EnsureCanonIgnored(filepath.Dir(toolsDir), root); len(did) > 0 && hadIgnore {
		appendedIgnore = true
	}
	// t-a88d: registration skipped canon's pre-commit hook and .gitattributes while the folder had no git; put them in before the first
	// commit. A failure here never fails Turn on git: hookState below reads what is on disk and says so.
	registered := needsCanonHook(root)
	if registered {
		ranSetup = true
		_, _, _ = runSkillsSh(root, 60*time.Second, []string{"SKILLS_SH_NO_TTY=1"}, "git-setup", root)
	}
	if _, err := git("add", "--", ".gitignore"); err != nil {
		return rollback(err)
	}
	if ranSetup {
		_, regular, readable, now := keep(attrs)
		changed := regular && readable && (!hadAttrs || canRestoreAttrs && !bytes.Equal(now, origAttrs))
		if _, err := git("check-ignore", "-q", "--", ".gitattributes"); changed && err != nil { // one the user ignores stays out
			if _, err := git("add", "--", ".gitattributes"); err != nil {
				return rollback(err)
			}
		}
	}
	var identity []string
	if _, _, err := gitOutIn(root, 10*time.Second, "config", "user.name"); err != nil {
		identity = append(identity, "-c", "user.name=canon")
	}
	if _, _, err := gitOutIn(root, 10*time.Second, "config", "user.email"); err != nil {
		identity = append(identity, "-c", "user.email=canon@localhost")
	}
	if _, err := git(append(append(identity, "commit", "-q", "-m", trackChangesMessage), skipCanonHook(root)...)...); err != nil {
		return rollback(err)
	}
	sha, err := git("rev-parse", "--short", "HEAD")
	if err != nil {
		return rollback(err)
	}
	res := map[string]any{"ok": true, "commit": sha, "hook": "not_registered"}
	if registered {
		state, note := hookState(root)
		res["hook"] = state
		if note != "" {
			res["hook_note"] = note
		}
	}
	return res
}

func exists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

func setDefault(t ticket, key string, value any) {
	if _, ok := t[key]; !ok || fmt.Sprint(t[key]) == "<nil>" {
		t[key] = value
	}
}

// t-1f22: the two gate reports are named for who writes them; t-1dec: github.md is the GitHub trail, not "Github".
var docNameOverrides = map[string]string{"eval-report": "Eval Agent", "review-notes": "Review Agent", "github": "GitHub"}

// t-1f22: the working docs first, then the two gate reports one after another (review, then eval), then the rest by name.
// t-3a9c (user): the spec check's report reviews the plan before approval, so it sits right after Plan.
var docOrder = []string{"acceptance", "plan", "spec-review", "research", "review-notes", "eval-report"}

func docRank(path string) int {
	stem := strings.TrimSuffix(filepath.Base(path), ".md")
	for i, s := range docOrder {
		if s == stem {
			return i
		}
	}
	return len(docOrder)
}

func docName(path string) string {
	stem := strings.TrimSuffix(filepath.Base(path), ".md")
	if name, ok := docNameOverrides[stem]; ok {
		return name
	}
	return titleCase(strings.ReplaceAll(stem, "-", " "))
}

func titleCase(s string) string {
	parts := strings.Fields(s)
	for i, p := range parts {
		parts[i] = strings.ToUpper(p[:1]) + p[1:]
	}
	return strings.Join(parts, " ")
}

func intValue(v any, fallback int) int {
	switch x := v.(type) {
	case float64:
		return int(x)
	case int:
		return x
	case string:
		if n, err := strconv.Atoi(x); err == nil {
			return n
		}
	}
	return fallback
}

func boolValue(v any) bool {
	switch x := v.(type) {
	case bool:
		return x
	case float64:
		return x != 0
	case string:
		return x == "true" || x == "1"
	}
	return false
}

func stringValue(payload map[string]any, key, fallback string) string {
	v, ok := payload[key]
	if !ok || v == nil {
		return fallback
	}
	s := fmt.Sprint(v)
	if s == "" || s == "<nil>" {
		return fallback
	}
	return s
}

func queryHasAll(rawQuery string) bool {
	return strings.Contains(rawQuery, "all=1")
}

func randomID(n int) string {
	const chars = "abcdefghijklmnopqrstuvwxyz0123456789"
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		fallback := fmt.Sprintf("%x", time.Now().UnixNano())
		if len(fallback) >= n {
			return fallback[:n]
		}
		return fallback
	}
	for i := range b {
		b[i] = chars[int(b[i])%len(chars)]
	}
	return string(b)
}

func unescape(s string) string {
	v, err := url.PathUnescape(s)
	if err != nil {
		return html.UnescapeString(s)
	}
	return v
}

func nonEmpty(items []string) []string {
	out := []string{}
	for _, item := range items {
		if strings.TrimSpace(item) != "" {
			out = append(out, item)
		}
	}
	return out
}

func sortedKeys(m map[string]bool) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

func firstN(s string, n int) string {
	if len(s) < n {
		return s
	}
	return s[:n]
}

// settingsJSON is the answer of GET and POST /api/settings: every key with its effective value and where it came from.
func settingsJSON(res settings.Result) map[string]any {
	values := map[string]any{}
	for k, v := range res.Values {
		values[k] = map[string]any{"value": v.V, "source": v.Source}
	}
	warnings := res.Warnings
	if warnings == nil {
		warnings = []string{} // a list, never null, for every client
	}
	return map[string]any{"ok": true, "values": values, "warnings": warnings}
}

// settingsFailure answers a settings error: a file that cannot be used is a 422 naming it, anything else (an unknown key, a bad
// value) a 400. Nothing was written in either case.
func settingsFailure(w http.ResponseWriter, err error) {
	status := http.StatusBadRequest
	var fe *settings.FileError
	if errors.As(err, &fe) {
		status = http.StatusUnprocessableEntity
	}
	sendJSONStatus(w, map[string]any{"ok": false, "error": err.Error()}, status)
}

func sendSettings(w http.ResponseWriter, root string) {
	res, err := settings.ProjectSet(root).Load()
	if err != nil {
		settingsFailure(w, err)
		return
	}
	sendJSON(w, settingsJSON(res))
}

// writeSetting changes one key in the project's local settings file, keeps the file out of `git status`, records one setting.changed
// event (the key and the values, never file text) and answers the merged settings.
func writeSetting(w http.ResponseWriter, r *http.Request, root string, payload map[string]any) {
	key, _ := payload["key"].(string)
	set := settings.ProjectSet(root)
	before, err := set.Load()
	if err != nil {
		settingsFailure(w, err)
		return
	}
	res, err := set.SetLocal(key, payload["value"])
	if err != nil {
		settingsFailure(w, err)
		return
	}
	if err := settings.IgnoreInGit(root, settings.LocalRel); err != nil { // the saved setting stays; the person is told the file may show in git status
		res.Warnings = append(res.Warnings, "could not keep .canon/settings.local.json out of git status: "+err.Error())
	}
	emitProjectSetting(r, root, key, fmt.Sprint(before.Values[key].V), fmt.Sprint(res.Values[key].V))
	sendJSON(w, settingsJSON(res))
}

// emitProjectSetting is emitSetting for a setting that belongs to a project (t-dba0): same actor rule (a loopback Origin), the project
// root in the event.
func emitProjectSetting(r *http.Request, root, name, old, new string) {
	actor := ""
	if r != nil && agentOriginOK(r) {
		actor = "user"
	}
	abs, err := filepath.Abs(root)
	if err != nil {
		abs = root
	}
	events.EmitActor(events.Home(), "setting.changed", "board", actor, resolvedOrAbs(abs), map[string]string{"name": name, "old": old, "new": new})
}

// currentFocusOf is the first three non-blank, non-comment lines of HANDOFF.md's `## Current Focus` section, joined and cut to 80
// characters; "" when the section is missing or empty (t-eecb: an empty section must never read as the next heading).
func currentFocusOf(text string) string {
	in, lines := false, []string{}
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(raw)
		// a level-2 heading is "##" then white space (the Logbook's sectionContent and the close notice read it the same way);
		// "###" and deeper are the section's own content
		if strings.HasPrefix(line, "##") && (len(line) == 2 || line[2] == ' ' || line[2] == '\t') {
			if in {
				break
			}
			in = strings.TrimSpace(line[2:]) == "Current Focus"
			continue
		}
		if in && line != "" && !strings.HasPrefix(line, "<!--") {
			lines = append(lines, line)
			if len(lines) == 3 {
				break
			}
		}
	}
	focus := strings.Join(lines, " ")
	if len(focus) > 80 {
		focus = focus[:80]
	}
	return focus
}
