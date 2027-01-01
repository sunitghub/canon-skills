package board

// t-3a58: Factory > Pipeline. GET /api/pipeline?project=<id> reads a project's resolved sprint pipeline and POST changes it.
//
// tools/pipeline.sh (t-00e0) is the one reader of skills/sprint/pipeline.yaml and a project's canon-config/pipeline.yaml: nothing
// here parses either file (t-84b1: the tier table lives in it too; the board asks it `tier --nodes`). A write never copies client text into the file: it applies an op (toggle, order, reset) to the state
// the resolver returned, renders `extends: <tier>` (t-84b1) plus `on:`, `off:` and `wrapup-order:` from node ids the resolver listed,
// proves the result by resolving it in a scratch project, then renames a temp file into place. The target is always
// <project root>/canon-config/pipeline.yaml; a symlinked or non-regular folder or file is refused, never followed.

import (
	"bytes"
	"canon/internal/walk"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"canon/internal/common"
)

const (
	pipelineBodyMax = 16 << 10 // a request body: one op and at most three ids
	pipelineFileMax = 64 << 10 // the same bound tools/pipeline.sh holds a project file to
	pipelineWait    = 20 * time.Second
)

var (
	pipelineIDRe = regexp.MustCompile(`^[a-z][a-z0-9-]{0,39}$`)
	pipelineMu   sync.Mutex // one write at a time: two tabs cannot interleave their temp file and rename
)

type pipelineModel struct {
	ID     string               `json:"id"`
	Name   string               `json:"name"`
	Source string               `json:"source"`
	Agents []pipelineAgentModel `json:"agents,omitempty"` // t-8f6d: the pick for each agent, Claude Code first
}

type pipelineAgentModel struct {
	Agent string `json:"agent"` // a label: Claude Code, Copilot CLI
	ID    string `json:"id"`
	Name  string `json:"name"`
}

type pipelineNode struct {
	ID      string         `json:"id"`
	Kind    string         `json:"kind"`
	Order   int            `json:"order"`
	On      bool           `json:"on"`
	All     bool           `json:"all,omitempty"`        // t-1a01: a tier-gated node the project runs on every tier (on: in its file)
	Tier    bool           `json:"tier_gated,omitempty"` // t-1a01: skip_on lists normal: skipped unless the plan's Tier is high-risk
	Locked  bool           `json:"locked"`
	Group   string         `json:"group,omitempty"`
	When    string         `json:"when,omitempty"`
	Prompt  string         `json:"prompt,omitempty"`
	Reason  string         `json:"reason,omitempty"`
	SkipOn  string         `json:"skip_on,omitempty"`  // t-51c6: the ticket options (lite, manual) that skip this node; display only
	By      string         `json:"by,omitempty"`       // t-84b1: who fixes the node: locked (the node), tier (the project's tier) or open (a switch); empty for canon's default alone
	TierOff bool           `json:"tier_off,omitempty"` // t-84b1: the tier's default for this node is off (economy: code-simplifier); on: switches it back on
	Only    string         `json:"only,omitempty"`     // t-51c6: the node exists for that ticket option alone (manual)
	About   string         `json:"about,omitempty"`    // t-1d4a: what the check does, one line (pipeline.yaml's about:)
	Model   *pipelineModel `json:"model,omitempty"`
	onRaw   string         // t-fdab: the reader's own on/all/off, which walk.Active reads (On is a tier-gated node's All after pipelineGate)
}

// pipelineTool is the reader: PIPELINE_BIN (a test's stub) else tools/pipeline.sh, tools/pipeline.cmd on Windows (it starts Git Bash).
func pipelineTool() string {
	if b := os.Getenv("PIPELINE_BIN"); b != "" {
		return b
	}
	if runtime.GOOS == "windows" {
		if c := filepath.Join(toolsDir, "pipeline.cmd"); exists(c) {
			return c
		}
	}
	return filepath.Join(toolsDir, "pipeline.sh")
}

// runPipeline runs the reader and returns stdout, or the reader's first stderr line as the error (it refuses with one line).
func runPipeline(args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), pipelineWait)
	defer cancel()
	cmd := exec.CommandContext(ctx, pipelineTool(), args...)
	cmd.Env = append(os.Environ(), "CANON_USER_TIER="+pipelineUserTier()) // t-90c6: a project with no switch of its own runs the person's Model tier; the reader starts no program for it
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Run(); err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return "", errors.New("pipeline: the reader did not finish within 20 s")
		}
		msg := strings.TrimSpace(strings.SplitN(errb.String(), "\n", 2)[0])
		if msg == "" {
			msg = "pipeline: the reader failed: " + err.Error()
		}
		return "", errors.New(pipelineClean(msg))
	}
	return out.String(), nil
}

// pipelineClean keeps printable ASCII only: a message is shown in the page and may name a hostile file's text.
func pipelineClean(s string) string {
	var b strings.Builder
	for _, r := range s {
		if r >= ' ' && r <= '~' {
			b.WriteRune(r)
		} else {
			b.WriteByte('?')
		}
	}
	if b.Len() > 400 {
		return b.String()[:400]
	}
	return b.String()
}

// pipelineResolve is `pipeline.sh resolve --full [--project root]`: the nodes in run order (15 columns; this page shows
// the first 11, the walker reads produces, note and with, t-2bfe, t-a4e8). An empty root is canon's default alone.
func pipelineResolve(root string) ([]pipelineNode, error) {
	nodes, _, err := pipelineResolveTier(root)
	return nodes, err
}

// pipelineTierRows is `pipeline.sh tier --project root --nodes`: the project's tier id and, per node, who fixes it (t-84b1).
func pipelineTierRows(root string) (tier string, by map[string]string, off map[string]bool, err error) {
	out, err := runPipeline("tier", "--project", root, "--nodes")
	if err != nil {
		return "", nil, nil, err
	}
	by, off = map[string]string{}, map[string]bool{}
	for _, line := range strings.Split(strings.TrimRight(out, "\r\n"), "\n") {
		f := strings.Split(strings.TrimSuffix(line, "\r"), "\t")
		switch {
		case len(f) == 2 && f[0] == "tier" && pipelineIDRe.MatchString(f[1]):
			tier = f[1]
		case len(f) == 3 && pipelineIDRe.MatchString(f[0]) && (f[1] == "locked" || f[1] == "tier" || f[1] == "open") && (f[2] == "on" || f[2] == "off"):
			by[f[0]], off[f[0]] = f[1], f[2] == "off"
		default:
			return "", nil, nil, errors.New("pipeline: the reader printed a tier line this page cannot read")
		}
	}
	if tier == "" {
		return "", nil, nil, errors.New("pipeline: the reader named no tier")
	}
	return tier, by, off, nil
}

// pipelineResolveTier is pipelineResolve plus the project's tier id ("balanced" for canon's default alone): the resolve and the tier
// rows run at once, and each node carries who fixes it (By) and whether the tier's default for it is off (TierOff).
func pipelineResolveTier(root string) ([]pipelineNode, string, error) {
	if root == "" {
		nodes, err := pipelineResolveFull("")
		return nodes, "balanced", err
	}
	var (
		wg        sync.WaitGroup
		nodes     []pipelineNode
		tier      string
		by        map[string]string
		off       map[string]bool
		err, terr error
	)
	wg.Add(2)
	go func() { defer wg.Done(); nodes, err = pipelineResolveFull(root) }()
	go func() { defer wg.Done(); tier, by, off, terr = pipelineTierRows(root) }()
	wg.Wait()
	if err != nil {
		return nil, "", err
	}
	if terr != nil {
		return nil, "", terr
	}
	for i := range nodes {
		nodes[i].By, nodes[i].TierOff = by[nodes[i].ID], off[nodes[i].ID]
	}
	return nodes, tier, nil
}

func pipelineResolveFull(root string) ([]pipelineNode, error) {
	args := []string{"resolve", "--full"}
	if root != "" {
		args = append(args, "--project", root)
	}
	nodes, err := pipelineReadFull(args)
	if err != nil {
		return nil, err
	}
	return pipelineGate(nodes, root != "")
}

// pipelineReadFull runs the reader with args (`resolve --full ...`) and parses its 15-column lines, in run order.
func pipelineReadFull(args []string) ([]pipelineNode, error) {
	out, err := runPipeline(args...)
	if err != nil {
		return nil, err
	}
	if strings.TrimSpace(out) == "" {
		return nil, errors.New("pipeline: the reader printed no nodes")
	}
	var nodes []pipelineNode
	for _, line := range strings.Split(strings.TrimRight(out, "\r\n"), "\n") {
		line = strings.TrimSuffix(line, "\r")
		f := strings.Split(line, "\t")
		if len(f) != 15 || !pipelineIDRe.MatchString(f[1]) || len(nodes) >= 200 {
			return nil, errors.New("pipeline: the reader printed a line this page cannot read")
		}
		order, convErr := strconv.Atoi(f[0])
		if convErr != nil {
			return nil, errors.New("pipeline: the reader printed a line this page cannot read")
		}
		none := func(s string) string {
			if s == "-" {
				return ""
			}
			return pipelineClean(s)
		}
		nodes = append(nodes, pipelineNode{ID: f[1], Kind: pipelineClean(f[2]), Order: order, On: f[3] == "on" || f[3] == "all", All: f[3] == "all", onRaw: f[3], Locked: f[4] == "locked",
			Group: none(f[5]), When: none(f[6]), Prompt: none(f[7]), Reason: none(f[8]), SkipOn: none(f[9]), Only: none(f[10]), About: none(f[14])})
	}
	return nodes, nil
}

// pipelineGate marks each tier-gated node (t-1a01) of nodes; fromDefault: the nodes are a project's or a tier's, so canon's default names the gated ones.
func pipelineGate(nodes []pipelineNode, fromDefault bool) ([]pipelineNode, error) {
	// t-1a01: a tier-gated node is one canon's default gates by tier. A project's on: drops `normal` from its skip_on, so for a
	// project the default names the gated nodes; a tier-gated node's switch reads whether the project runs it on every tier.
	gated := map[string]bool{}
	if !fromDefault {
		for _, n := range nodes {
			gated[n.ID] = strings.Contains(","+n.SkipOn+",", ",normal,")
		}
	} else {
		def, derr := pipelineDefault()
		if derr != nil {
			return nil, derr
		}
		for _, n := range def {
			gated[n.ID] = strings.Contains(","+n.SkipOn+",", ",normal,")
		}
	}
	for i := range nodes {
		if nodes[i].Tier = gated[nodes[i].ID]; nodes[i].Tier {
			nodes[i].On = nodes[i].All
		}
	}
	return nodes, nil
}

// pipelineOff lists the nodes a project switched off. A tier-gated node and a node the tier turns off are never listed: their default
// is the tier, not a switch; a node the tier fixes (By "tier") is never a switch either.
func pipelineOff(nodes []pipelineNode) []string {
	off := []string{}
	for _, n := range nodes {
		if !n.On && !n.Tier && !n.TierOff && n.By != "tier" {
			off = append(off, n.ID)
		}
	}
	return off
}

// pipelineOn lists what the project switched on (its on: line): a tier-gated node it runs on every tier, and a node the tier turned
// off that it runs again. A node the tier fixes (By "tier") is never listed: the reader refuses an on: line for it under Max.
func pipelineOn(nodes []pipelineNode) []string {
	on := []string{}
	for _, n := range nodes {
		if (n.All || (n.TierOff && n.On)) && n.By != "tier" {
			on = append(on, n.ID)
		}
	}
	return on
}

func pipelineWrapup(nodes []pipelineNode) []string {
	w := []string{}
	for _, n := range nodes {
		if n.Group == "wrapup" {
			w = append(w, n.ID)
		}
	}
	return w
}

func pipelineSame(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// pipelineFileState looks at <root>/canon-config/pipeline.yaml without following a link. exists is true for a plain file;
// problem is set when the folder or the file is a symlink or not a regular file (nothing is read or written then).
func pipelineFileState(root string) (exists bool, text string, problem string) {
	dir := filepath.Join(root, "canon-config")
	di, err := os.Lstat(dir)
	if errors.Is(err, os.ErrNotExist) {
		return false, "", ""
	}
	if err != nil || di.Mode()&os.ModeSymlink != 0 || !di.IsDir() {
		return false, "", "canon-config is not a plain folder (a symlink or a file), so it is left alone"
	}
	file := filepath.Join(dir, "pipeline.yaml")
	fi, err := os.Lstat(file)
	if errors.Is(err, os.ErrNotExist) {
		return false, "", ""
	}
	if err != nil || !fi.Mode().IsRegular() {
		return false, "", "canon-config/pipeline.yaml is not a plain file (a symlink or a folder), so it is left alone"
	}
	if fi.Size() > pipelineFileMax {
		return true, "", "" // not read here: the reader refuses it by name, and Reset rewrites it
	}
	data, err := os.ReadFile(file)
	if err != nil {
		return true, "", "canon-config/pipeline.yaml cannot be read"
	}
	return true, strings.ReplaceAll(string(data), "\r", ""), ""
}

// pipelineModelFor is the display-only model of an agent row: the Admin Spec check, Reviewer or Evaluator default for each agent (Admin stays the one
// owner, t-8f6d). ID and Name are the Claude Code pick; Agents lists every agent's.
func pipelineModelFor(id string) *pipelineModel {
	step := map[string]string{"spec-check": "speccheck", "reviewer": "reviewer", "eval": "evaluator"}[id] // t-9b13: the spec check
	if step == "" {
		return nil
	}
	doc := loadModelTiers()
	defaults, _ := doc["defaults"].(map[string]any)
	per, _ := defaults[step].(map[string]any)
	copilotNames := map[string]string{}
	list, _ := savedCopilotModels(doc)
	for _, cm := range list.Models {
		copilotNames[cm.ID] = cm.Name
	}
	name := func(want, agent string) string {
		if agent != common.RegistryAgent { // t-aba6: a Copilot CLI pick is Copilot's own id, named from its list
			if n := copilotNames[want]; n != "" {
				return pipelineClean(n)
			}
			return want
		}
		if _, em := common.RegistryModel(doc, want); em != nil {
			if n, _ := em["name"].(string); n != "" {
				return pipelineClean(n)
			}
		}
		return want
	}
	m := &pipelineModel{Source: "Admin > Model tiers > " + common.TierStepLabel[step] + " default"}
	for _, agent := range common.TierAgents {
		want, _ := per[agent].(string)
		if want == "" {
			continue
		}
		m.Agents = append(m.Agents, pipelineAgentModel{Agent: common.TierAgentLabel[agent], ID: want, Name: name(want, agent)})
		if agent == common.RegistryAgent {
			m.ID, m.Name = want, name(want, agent)
		}
	}
	if len(m.Agents) == 0 {
		return nil
	}
	return m
}

// pipelineView is the reply of GET and of a successful POST. Its reader runs and the git check run at once (t-2e36): on Windows each
// reader run starts Git Bash, and three in series made a project switch take seconds.
func pipelineView(root string) map[string]any {
	exists, text, problem := pipelineFileState(root)
	out := map[string]any{"ok": true, "file": "canon-config/pipeline.yaml", "exists": exists, "text": text, "can_reset": exists && problem == "", "rules": walk.AllRules()}
	if problem != "" {
		out["ok"], out["error"] = false, problem
		return out
	}
	var (
		wg              sync.WaitGroup
		nodes, def      []pipelineNode
		err, derr, gerr error
		dg              string
		committed       bool
		light           string
	)
	var tier string
	wg.Add(4)
	go func() { defer wg.Done(); nodes, tier, err = pipelineResolveTier(root) }()
	go func() { defer wg.Done(); def, derr = pipelineDefault() }()
	go func() { defer wg.Done(); dg, gerr = pipelineDigest(root) }()
	go func() {
		defer wg.Done()
		committed = !exists || pipelineCommitted(root)
		if l, lerr := runPipeline("light", "--project", root); lerr == nil {
			light = strings.TrimSpace(l)
		}
	}()
	wg.Wait()
	if err != nil {
		out["ok"], out["error"] = false, err.Error()
		return out
	}
	if derr != nil {
		out["ok"], out["error"] = false, derr.Error()
		return out
	}
	for i := range nodes {
		nodes[i].Model = pipelineModelFor(nodes[i].ID)
	}
	out["nodes"] = nodes
	out["changed"] = len(pipelineOff(nodes)) > 0 || len(pipelineOn(nodes)) > 0 || !pipelineSame(pipelineWrapup(nodes), pipelineWrapup(def))
	// t-84b1: the project's tier (its file names it) beside the person's Model tier; follows says the two agree
	utier := pipelineUserTier()
	out["tier"], out["tier_name"] = tier, pipelineTierName(tier)
	out["user_tier"], out["user_tier_name"], out["follows"] = utier, pipelineTierName(utier), tier == utier
	out["untouched"] = pipelineUntouched(text) // t-90c6: no switch of its own: the project runs the Model tier
	out["light"] = light                       // t-84b1: the tier's light check (the page no longer sets it; t-f38f: the preview strip has no cheap-path button)
	out["committed"] = committed               // t-323f: an uncommitted file makes the close's tree dirty: the tab says so
	if gerr == nil {
		out["digest"] = dg // t-e7f6: names a ticket's run_pipeline on the rail's card; left out when the reader fails (never a guess)
	}
	return out
}

// canon's default resolve depends only on the reader and skills/sprint/pipeline.yaml, so the board keeps the last one (t-2e36), keyed
// by those files' bytes: an update that changes any of them is a new key. A failed resolve is never kept.
var pipelineDefMemo struct {
	sync.Mutex
	key   string
	nodes []pipelineNode
}

// pipelineDefaultKey hashes the reader, the pipeline.sh beside it (pipeline.cmd only starts it) and the default file it reads
// (pipeline.sh: $SCRIPT_DIR/../skills/sprint/pipeline.yaml): one sha256 per file, so bytes moving between files still change the key.
// A missing file hashes as empty.
func pipelineDefaultKey() string {
	tool := pipelineTool()
	dir := filepath.Dir(tool)
	var key strings.Builder
	for _, f := range []string{tool, filepath.Join(dir, "pipeline.sh"), filepath.Join(dir, "..", "skills", "sprint", "pipeline.yaml")} {
		b, _ := os.ReadFile(f) // #nosec G304 -- canon's own reader and default file, from toolsDir or PIPELINE_BIN
		sum := sha256.Sum256(b)
		key.WriteString(hex.EncodeToString(sum[:]))
	}
	return key.String()
}

// pipelineDefault is pipelineResolve("") through the memo; it returns a copy, so a caller can change its nodes.
func pipelineDefault() ([]pipelineNode, error) {
	key := pipelineDefaultKey()
	pipelineDefMemo.Lock()
	defer pipelineDefMemo.Unlock()
	if pipelineDefMemo.key != key || pipelineDefMemo.nodes == nil {
		nodes, err := pipelineResolve("")
		if err != nil {
			return nil, err
		}
		pipelineDefMemo.key, pipelineDefMemo.nodes = key, nodes
	}
	return append([]pipelineNode(nil), pipelineDefMemo.nodes...), nil
}

// pipelineDigest is the digest `sprint start` records as a ticket's run_pipeline for a project with a file (tools/sprint's
// _pipeline_state): the first 12 hex of the sha256 of `pipeline.sh resolve --project <root>`'s output, as bash's printf '%s\n' "$(…)"
// hashes it (trailing newlines trimmed, one added).
func pipelineDigest(root string) (string, error) {
	plain, err := runPipeline("resolve", "--project", root)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256([]byte(strings.TrimRight(plain, "\n") + "\n"))
	return hex.EncodeToString(sum[:])[:12], nil
}

// pipelineRoot is the project root for ?project=: a registered path that is empty or relative is not a root (a join onto it would
// land in the board's working directory), so it is refused like an unknown project.
func pipelineRoot(r *http.Request) (string, bool) {
	root, ok := effectiveRoot(r)
	if !ok || root == "" || !filepath.IsAbs(root) {
		return "", false
	}
	return root, true
}

func pipelineCrossSite(r *http.Request) bool {
	return r.Header.Get("Sec-Fetch-Site") == "cross-site"
}

func handlePipelineGet(w http.ResponseWriter, r *http.Request) {
	// the route runs a tool, so a page on another site must not fire it blind (t-d271)
	if !originOK(r.Header.Get("Origin")) || pipelineCrossSite(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	root, ok := pipelineRoot(r)
	if !ok {
		http.Error(w, "unknown project", http.StatusBadRequest)
		return
	}
	sendJSON(w, pipelineView(root))
}

type pipelineRequest struct {
	Op     string   `json:"op"`
	ID     string   `json:"id"`
	On     *bool    `json:"on"`
	Wrapup []string `json:"wrapup"`
}

func pipelineFail(w http.ResponseWriter, status int, msg string) {
	sendJSONStatus(w, map[string]any{"ok": false, "error": pipelineClean(msg)}, status)
}

func handlePipelinePost(w http.ResponseWriter, r *http.Request) {
	// a write into the user's repo: a missing Origin is refused too, like the routes that start an agent (agentOriginOK)
	if !agentOriginOK(r) || pipelineCrossSite(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if strings.ToLower(strings.TrimSpace(strings.SplitN(r.Header.Get("Content-Type"), ";", 2)[0])) != "application/json" {
		pipelineFail(w, http.StatusUnsupportedMediaType, "expected application/json")
		return
	}
	root, ok := pipelineRoot(r)
	if !ok {
		http.Error(w, "unknown project", http.StatusBadRequest)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, pipelineBodyMax))
	if err != nil {
		pipelineFail(w, http.StatusRequestEntityTooLarge, "request body over 16 KB")
		return
	}
	var req pipelineRequest
	dec := json.NewDecoder(bytes.NewReader(body))
	dec.DisallowUnknownFields()
	if !pipelineKeysExact(body) || dec.Decode(&req) != nil {
		pipelineFail(w, http.StatusBadRequest, "bad request body")
		return
	}
	pipelineMu.Lock()
	defer pipelineMu.Unlock()
	res, status := pipelineApply(r, root, req)
	sendJSONStatus(w, res, status)
}

// pipelineKeysExact is true for one JSON object whose keys are exactly op, id, on or wrapup, each once, with nothing after it.
// encoding/json alone matches key names case-insensitively, keeps the last of a repeated key and ignores a stray closing brace.
func pipelineKeysExact(body []byte) bool {
	dec := json.NewDecoder(bytes.NewReader(body))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return false
	}
	seen := map[string]bool{}
	for dec.More() {
		kt, err := dec.Token()
		k, isKey := kt.(string)
		if err != nil || !isKey || (k != "op" && k != "id" && k != "on" && k != "wrapup") || seen[k] {
			return false
		}
		seen[k] = true
		var skip json.RawMessage
		if dec.Decode(&skip) != nil {
			return false
		}
	}
	if t, err := dec.Token(); err != nil || t != json.Delim('}') {
		return false
	}
	_, err := dec.Token()
	return err == io.EOF
}

// pipelineLightRe is the project's light check line (t-7a51), kept by every save: the tier sets the default (economy: on) and the page has no switch for it.
var pipelineLightRe = regexp.MustCompile(`(?m)^light-check:[ \t]*(on|off)[ \t]*$`)

// pipelineLightNote is the comment written above the light check line when a file keeps one (a file from before the tiers).
const pipelineLightNote = "# light-check: on = fewer close checks for small changes that are easy to undo (two-way); set it to off to always run every check"

// pipelineLightOf is a file's light check line: "on", "off", or "" when it has none (the tier's default then, tools/pipeline.sh light).
func pipelineLightOf(text string) string {
	if m := pipelineLightRe.FindStringSubmatch(text); m != nil {
		return m[1]
	}
	return ""
}

// pipelineUntouched is true for no file or a file of `extends:` alone: the reader (tools/pipeline.sh) gives such a project the person's
// Model tier (t-90c6), so a line other than a blank, a comment or `extends:` is what makes the file the project's own.
func pipelineUntouched(text string) bool {
	for _, l := range strings.Split(text, "\n") {
		if t := strings.TrimSpace(l); t != "" && !strings.HasPrefix(t, "#") && !strings.HasPrefix(l, "extends:") {
			return false
		}
	}
	return true
}

// pipelineUserTierCLI is `canon-go user-tier <seed>`: the person's Model tier as a pipeline tier, one line (t-90c6; tools/pipeline.sh asks it).
func pipelineUserTierCLI(args []string, stdout, stderr io.Writer) int {
	if len(args) != 1 {
		fmt.Fprintln(stderr, "usage: canon-go user-tier <seed model-tiers.json>")
		return 2
	}
	modelTiersPath = args[0]
	fmt.Fprintln(stdout, pipelineUserTier())
	return 0
}

// pipelineTierIDs are the tiers a project's `extends:` names: the seed's canon presets (tools/pipeline.sh holds what each fixes).
func pipelineTierIDs() []string { return canonPresetIDs() }

func pipelineIsTier(id string) bool {
	for _, t := range pipelineTierIDs() {
		if t == id {
			return true
		}
	}
	return false
}

// pipelineTierName is a tier's name from the seed's presets ("Max quality"); the id when the seed lacks it.
func pipelineTierName(id string) string {
	list, _ := common.LoadModelTiers("", modelTiersPath)["presets"].([]any)
	for _, r := range list {
		if p, _ := r.(map[string]any); p != nil && p["id"] == id {
			if n, _ := p["name"].(string); n != "" {
				return n
			}
		}
	}
	return id
}

// pipelineUserTier is the checks tier of the person's Model tier (t-525d): the stored `checks_tier` of Admin's file when it names a canon
// preset, never inferred from the picks; a file saved before it existed has none, so the canon preset the picks match (what it ran until
// then, no gate changes on upgrade), else the seed's default preset. A stored value that is no canon preset is ignored, never passed on.
func pipelineUserTier() string {
	if t, _ := loadModelTiers()["checks_tier"].(string); pipelineIsTier(t) {
		return t
	}
	for _, l := range modelSummary("claude") {
		if f := strings.Split(l, "\t"); len(f) == 3 && f[0] == "preset" && pipelineIsTier(f[1]) {
			return f[1]
		}
	}
	return defaultPresetID()
}

// pipelineRender is the file for a state: its tier, then only what differs from the tier, from ids the resolver listed, and the light
// check line when light is "on" or "off" ("" writes none).
func pipelineRender(tier string, off, on, wrapup, defWrapup []string, light string) string {
	var b strings.Builder
	b.WriteString("extends: " + tier + "\n")
	if light != "" {
		b.WriteString(pipelineLightNote + "\nlight-check: " + light + "\n")
	}
	if len(on) > 0 {
		b.WriteString("on: [" + strings.Join(on, ", ") + "]\n")
	}
	if len(off) > 0 {
		b.WriteString("off: [" + strings.Join(off, ", ") + "]\n")
	}
	if !pipelineSame(wrapup, defWrapup) {
		b.WriteString("wrapup-order: [" + strings.Join(wrapup, ", ") + "]\n")
	}
	return b.String()
}

func pipelineApply(r *http.Request, root string, req pipelineRequest) (map[string]any, int) {
	bad := func(status int, msg string) (map[string]any, int) {
		return map[string]any{"ok": false, "error": pipelineClean(msg)}, status
	}
	if req.Op != "toggle" && req.Op != "order" && req.Op != "reset" && req.Op != "use-tier" {
		return bad(http.StatusBadRequest, "op must be toggle, order, reset or use-tier")
	}
	exists, text, problem := pipelineFileState(root)
	if problem != "" {
		return bad(http.StatusConflict, problem)
	}
	def, err := pipelineDefault()
	if err != nil {
		return bad(http.StatusInternalServerError, err.Error())
	}
	defWrapup := pipelineWrapup(def)
	nodes, tier, rerr := pipelineResolveTier(root)
	if rerr != nil && req.Op != "reset" {
		return bad(http.StatusBadRequest, rerr.Error()) // a file the reader refuses is only repaired by Reset
	}
	var off, on, wrapup, dropped []string
	if nodes != nil {
		on = pipelineOn(nodes) // t-1a01: every save keeps the project's on: line, except Reset
	}
	light := pipelineLightOf(text) // t-7a51: every save keeps the project's light check line
	switch req.Op {
	case "reset": // t-84b1: back to the person's Model tier alone, with none of the project's switches
		tier = pipelineUserTier()
		off, on, wrapup, light = []string{}, []string{}, defWrapup, ""
		if !exists {
			return pipelineViewReply(root, false), http.StatusOK // no file already follows the Model tier: nothing to write
		}
	case "use-tier": // t-90c6: the file's tier becomes the person's Model tier; each switch the new tier still allows stays, the others are named
		utier := pipelineUserTier()
		if !exists || tier == utier || nodes == nil {
			return pipelineViewReply(root, false), http.StatusOK
		}
		by, offDef, terr := pipelineTierTable(utier)
		if terr != nil {
			return bad(http.StatusInternalServerError, terr.Error())
		}
		off, on, dropped = pipelineKeepSwitches(nodes, by, offDef)
		wrapup = pipelineWrapup(nodes)
		if utier == "max" && light != "" {
			dropped, light = append(dropped, "light-check"), ""
		}
		tier = utier
	case "toggle":
		if !pipelineIDRe.MatchString(req.ID) {
			return bad(http.StatusBadRequest, "bad node id")
		}
		if req.On == nil {
			return bad(http.StatusBadRequest, "toggle needs on: true or false")
		}
		var target *pipelineNode
		for i := range nodes {
			if nodes[i].ID == req.ID {
				target = &nodes[i]
			}
		}
		if target == nil {
			return bad(http.StatusBadRequest, "unknown node '"+req.ID+"'")
		}
		if target.Locked {
			return bad(http.StatusBadRequest, "node '"+req.ID+"' is locked: "+target.Reason)
		}
		if target.By == "tier" {
			return bad(http.StatusBadRequest, "node '"+req.ID+"' is set by the "+pipelineTierName(tier)+" tier and cannot be switched")
		}
		off, on = []string{}, []string{}
		for _, n := range nodes {
			if n.By == "tier" { // the tier fixes it: nothing of it is written
				continue
			}
			want := n.On
			if n.ID == req.ID {
				want = *req.On
			}
			if n.Tier || n.TierOff { // t-1a01: a tier-gated node, or one the tier turned off, is switched on by on:; off is its default, not an off: entry
				if want {
					on = append(on, n.ID)
				}
			} else if !want {
				off = append(off, n.ID)
			}
		}
		wrapup = pipelineWrapup(nodes)
	case "order":
		cur := pipelineWrapup(nodes)
		if len(req.Wrapup) != len(cur) {
			return bad(http.StatusBadRequest, "wrapup must list exactly: "+strings.Join(cur, ", "))
		}
		seen := map[string]bool{}
		for _, id := range cur {
			seen[id] = true
		}
		for _, id := range req.Wrapup {
			if !seen[id] {
				return bad(http.StatusBadRequest, "wrapup must list exactly: "+strings.Join(cur, ", "))
			}
			delete(seen, id)
		}
		off, wrapup = pipelineOff(nodes), req.Wrapup
	}
	content := pipelineRender(tier, off, on, wrapup, defWrapup, light)
	if exists && content == text {
		return pipelineViewReply(root, false), http.StatusOK
	}
	if !exists && len(off) == 0 && len(on) == 0 && pipelineSame(wrapup, defWrapup) && light == "" {
		return pipelineViewReply(root, false), http.StatusOK // a change back to the Model tier's own checks with no file: no file
	}
	if msg := pipelineProve(content); msg != "" {
		return bad(http.StatusInternalServerError, "the generated file was refused, nothing written: "+msg)
	}
	created, werr := pipelineWrite(root, content)
	if werr != nil {
		return bad(http.StatusConflict, werr.Error())
	}
	oldOff := []string{}
	if nodes != nil {
		oldOff = pipelineOff(nodes)
	}
	emitSetting(r, "pipeline."+req.Op, pipelineSummary(oldOff), pipelineSummary(off))
	v := pipelineViewReply(root, created)
	if len(dropped) > 0 {
		v["dropped"] = dropped
	}
	return v, http.StatusOK
}

// pipelineTierTable is `pipeline.sh tier --as <tier> --nodes`: who fixes each node under that tier and whether the tier's default for it is off.
func pipelineTierTable(tier string) (by map[string]string, off map[string]bool, err error) {
	out, err := runPipeline("tier", "--as", tier, "--nodes")
	if err != nil {
		return nil, nil, err
	}
	by, off = map[string]string{}, map[string]bool{}
	for _, line := range strings.Split(strings.TrimRight(out, "\r\n"), "\n") {
		f := strings.Split(strings.TrimSuffix(line, "\r"), "\t")
		if len(f) == 3 && pipelineIDRe.MatchString(f[0]) && (f[1] == "locked" || f[1] == "tier" || f[1] == "open") && (f[2] == "on" || f[2] == "off") {
			by[f[0]], off[f[0]] = f[1], f[2] == "off"
		}
	}
	if len(by) == 0 {
		return nil, nil, errors.New("pipeline: the reader printed no tier table")
	}
	return by, off, nil
}

// pipelineKeepSwitches carries a project's switches (nodes resolved under its old tier) to a new tier's table: an off: the new tier already
// has, or an on: it already runs, is left out; one the new tier fixes (an off: of a node it runs, any off: under Max) is named in dropped.
func pipelineKeepSwitches(nodes []pipelineNode, by map[string]string, offDef map[string]bool) (off, on, dropped []string) {
	off, on, dropped = []string{}, []string{}, []string{}
	for _, n := range nodes {
		if !n.On && !n.Tier && !n.TierOff && n.By != "tier" { // the project switched it off
			switch {
			case by[n.ID] == "tier" || by[n.ID] == "locked":
				dropped = append(dropped, n.ID)
			case !offDef[n.ID]:
				off = append(off, n.ID)
			}
		}
		if (n.All || (n.TierOff && n.On)) && n.By != "tier" && by[n.ID] == "open" { // the project switched it on
			if n.All || offDef[n.ID] {
				on = append(on, n.ID)
			}
		}
	}
	return off, on, dropped
}

func pipelineSummary(off []string) string {
	s := "off=-"
	if len(off) > 0 {
		s = "off=" + strings.Join(off, ",")
	}
	if len(s) > 60 {
		s = s[:60]
	}
	return s
}

func pipelineViewReply(root string, created bool) map[string]any {
	v := pipelineView(root)
	v["created"] = created
	return v
}

// pipelineProve resolves the generated file in a scratch project; an empty string means the reader accepts it.
func pipelineProve(content string) string {
	tmp, err := os.MkdirTemp("", "canon-pipeline-")
	if err != nil {
		return "no scratch folder"
	}
	defer os.RemoveAll(tmp)
	if os.Mkdir(filepath.Join(tmp, "canon-config"), 0o755) != nil ||
		os.WriteFile(filepath.Join(tmp, "canon-config", "pipeline.yaml"), []byte(content), 0o644) != nil {
		return "no scratch file"
	}
	if _, err := runPipeline("resolve", "--project", tmp); err != nil {
		return err.Error()
	}
	return ""
}

// pipelineWrite puts content at <root>/canon-config/pipeline.yaml through a temp file in the same folder and a rename. The folder is
// created on the first write (created reports it). The target is re-checked right before the rename: a link or a non-regular file
// is refused.
func pipelineWrite(root, content string) (created bool, err error) {
	dir := filepath.Join(root, "canon-config")
	file := filepath.Join(dir, "pipeline.yaml")
	exists, _, problem := pipelineFileState(root)
	if problem != "" {
		return false, errors.New(problem)
	}
	if _, serr := os.Lstat(dir); errors.Is(serr, os.ErrNotExist) {
		if err := os.Mkdir(dir, 0o755); err != nil {
			return false, errors.New("canon-config could not be created: " + pipelineClean(err.Error()))
		}
	}
	created = !exists
	tmp, err := os.CreateTemp(dir, ".pipeline-*.tmp")
	if err != nil {
		return false, errors.New("canon-config/pipeline.yaml could not be written: " + pipelineClean(err.Error()))
	}
	name := tmp.Name()
	defer os.Remove(name) // a failed run leaves no temp file; after a rename the name is gone and this is a no-op
	if _, err := tmp.WriteString(content); err != nil {
		tmp.Close()
		return false, errors.New("canon-config/pipeline.yaml could not be written")
	}
	if err := tmp.Chmod(0o644); err != nil && runtime.GOOS != "windows" {
		tmp.Close()
		return false, errors.New("canon-config/pipeline.yaml could not be written")
	}
	if err := tmp.Close(); err != nil {
		return false, errors.New("canon-config/pipeline.yaml could not be written")
	}
	if _, _, p := pipelineFileState(root); p != "" {
		return false, errors.New(p)
	}
	if err := os.Rename(name, file); err != nil {
		return false, errors.New("canon-config/pipeline.yaml could not be replaced: " + pipelineClean(err.Error()))
	}
	return created, nil
}

// pipelineCommitted: the project file matches the last commit (no git: nothing to commit, true). A status that cannot be read is
// false: the tab then asks for a commit that may not be needed, never hides one that is (t-323f).
func pipelineCommitted(root string) bool {
	if !insideWorkTree(root) {
		return true
	}
	out, _, err := gitOutIn(root, 10*time.Second, "status", "--porcelain", "--untracked-files=all", "--", "canon-config/pipeline.yaml")
	return err == nil && strings.TrimSpace(out) == ""
}

// cheapPathByTier (t-84b1): a ticket made in an Economy project is marked quick (the cheap path) when `sprint start --quick` would take it:
// the light check is on and the spec check does not run on every sprint (tools/sprint _quick_eligible). A reader that fails is no mark.
func cheapPathByTier(root string) bool {
	if root == "" {
		return false
	}
	tier, _, _, err := pipelineTierRows(root)
	if err != nil || tier != "economy" {
		return false
	}
	light, err := runPipeline("light", "--project", root)
	if err != nil || strings.TrimSpace(light) != "on" {
		return false
	}
	nodes, err := pipelineResolveFull(root)
	if err != nil {
		return false
	}
	for _, n := range nodes {
		if n.ID == "spec-check" && n.All {
			return false
		}
	}
	return true
}

// pipelineResolveAs (t-1d4a) is a tier's nodes as an untouched project gets them (`resolve --full --as`, `tier --as --nodes`): the Admin check
// list's rows. The reader is the one owner of what a tier fixes; the list never recombines it. A tier-gated node (canon's default skips it on
// a normal sprint) is on only when the tier runs it on every sprint (All).
func pipelineResolveAs(tier string) ([]pipelineNode, error) {
	var (
		wg        sync.WaitGroup
		nodes     []pipelineNode
		by        map[string]string
		off       map[string]bool
		err, terr error
	)
	wg.Add(2)
	go func() { defer wg.Done(); nodes, err = pipelineReadFull([]string{"resolve", "--full", "--as", tier}) }()
	go func() { defer wg.Done(); by, off, terr = pipelineTierTable(tier) }()
	wg.Wait()
	if err != nil {
		return nil, err
	}
	if terr != nil {
		return nil, terr
	}
	for i := range nodes {
		nodes[i].By, nodes[i].TierOff = by[nodes[i].ID], off[nodes[i].ID]
	}
	return pipelineGate(nodes, true) // gated as Factory > Pipeline gates a project, so the two views agree on every tier
}

// handlePipelineTierGet is GET /api/pipeline/tier?as=<tier> (t-1d4a): what that tier runs, for Admin > Model tiers' check list. It runs the
// reader, so it has handlePipelineGet's cross-site refusal; the tier must be one of the seed's presets.
func handlePipelineTierGet(w http.ResponseWriter, r *http.Request) {
	if !originOK(r.Header.Get("Origin")) || pipelineCrossSite(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	tier := r.URL.Query().Get("as")
	if !pipelineIsTier(tier) {
		http.Error(w, "unknown tier", http.StatusBadRequest)
		return
	}
	nodes, err := pipelineResolveAs(tier)
	if err != nil {
		sendJSON(w, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	sendJSON(w, map[string]any{"ok": true, "tier": tier, "tier_name": pipelineTierName(tier), "nodes": nodes})
}
