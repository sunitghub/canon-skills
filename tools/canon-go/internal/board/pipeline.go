package board

// t-3a58: Factory > Pipeline. GET /api/pipeline?project=<id> reads a project's resolved sprint pipeline and POST changes it.
//
// tools/pipeline.sh (t-00e0) is the one reader of skills/sprint/pipeline.yaml and a project's canon-config/pipeline.yaml: nothing
// here parses either file. A write never copies client text into the file: it applies an op (toggle, order, reset) to the state
// the resolver returned, renders `extends: canon-default` plus `off:` and `wrapup-order:` from node ids the resolver listed,
// proves the result by resolving it in a scratch project, then renames a temp file into place. The target is always
// <project root>/canon-config/pipeline.yaml; a symlinked or non-regular folder or file is refused, never followed.

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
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
	ID     string         `json:"id"`
	Kind   string         `json:"kind"`
	Order  int            `json:"order"`
	On     bool           `json:"on"`
	All    bool           `json:"all,omitempty"`        // t-1a01: a tier-gated node the project runs on every tier (on: in its file)
	Tier   bool           `json:"tier_gated,omitempty"` // t-1a01: skip_on lists normal: skipped unless the plan's Tier is high-risk
	Locked bool           `json:"locked"`
	Group  string         `json:"group,omitempty"`
	When   string         `json:"when,omitempty"`
	Prompt string         `json:"prompt,omitempty"`
	Reason string         `json:"reason,omitempty"`
	SkipOn string         `json:"skip_on,omitempty"` // t-51c6: the ticket options (lite, manual) that skip this node; display only
	Only   string         `json:"only,omitempty"`    // t-51c6: the node exists for that ticket option alone (manual)
	Model  *pipelineModel `json:"model,omitempty"`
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

// pipelineResolve is `pipeline.sh resolve --full [--project root]`: the nodes in run order (14 columns; this page shows
// the first 11, the walker reads produces, note and with, t-2bfe, t-a4e8). An empty root is canon's default alone.
func pipelineResolve(root string) ([]pipelineNode, error) {
	args := []string{"resolve", "--full"}
	if root != "" {
		args = append(args, "--project", root)
	}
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
		if len(f) != 14 || !pipelineIDRe.MatchString(f[1]) || len(nodes) >= 200 {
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
		nodes = append(nodes, pipelineNode{ID: f[1], Kind: pipelineClean(f[2]), Order: order, On: f[3] == "on" || f[3] == "all", All: f[3] == "all", Locked: f[4] == "locked",
			Group: none(f[5]), When: none(f[6]), Prompt: none(f[7]), Reason: none(f[8]), SkipOn: none(f[9]), Only: none(f[10])})
	}
	// t-1a01: a tier-gated node is one canon's default gates by tier. A project's on: drops `normal` from its skip_on, so for a
	// project the default names the gated nodes; a tier-gated node's switch reads whether the project runs it on every tier.
	gated := map[string]bool{}
	if root == "" {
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

// pipelineOff lists the nodes a project switched off. A tier-gated node is never listed: its default is the tier, not a switch.
func pipelineOff(nodes []pipelineNode) []string {
	off := []string{}
	for _, n := range nodes {
		if !n.On && !n.Tier {
			off = append(off, n.ID)
		}
	}
	return off
}

// pipelineOn lists the tier-gated nodes the project runs on every tier (its on: line).
func pipelineOn(nodes []pipelineNode) []string {
	on := []string{}
	for _, n := range nodes {
		if n.All {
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

// t-2087: a template is a named state of the project file. The board owns the list (the page never builds the file); picking one
// writes `off:` from it with canon's wrapup order. A state matches a template when the resolved off-set and wrapup order equal it.
type pipelineTemplate struct {
	ID    string   `json:"id"`
	Name  string   `json:"name"`
	Blurb string   `json:"blurb"` // t-e7f6 (t-7a51 part 1): one short line on the card
	Why   string   `json:"why"`   // the long reason with its figures, behind the page's "Why these three?"
	off   []string // in pipeline.yaml's node order, as pipelineOff lists them
}

var pipelineTemplates = []pipelineTemplate{
	{ID: "canon-default", Name: "canon's default", off: []string{}, Blurb: "Every check runs on a high-risk sprint. The safest choice.",
		Why: "Every optional gate runs on a high-risk sprint: spec check, the wrapup gates, the reviewer, mutation testing and the evaluator. " +
			"On a normal sprint the spec check and the reviewer are skipped unless the project switches them on (t-1a01)."},
	{ID: "trimmed-close", Name: "Trimmed close", off: []string{"code-simplifier", "skill-eval"},
		Blurb: "Skips two tidy-up checks that rarely change anything.",
		Why: "Switches off code-simplifier and skill-eval; the spec check and the reviewer (on high-risk sprints), the other wrapup gates and the evaluator stay. " +
			"In canon's own tickets the simplifier changed the code in about 1 run in 6, as tidying (dead code, duplication), " +
			"and skill-eval failed none of its 28 reports."},
}

func pipelineTemplateByID(id string) *pipelineTemplate {
	for i := range pipelineTemplates {
		if pipelineTemplates[i].ID == id {
			return &pipelineTemplates[i]
		}
	}
	return nil
}

// pipelineTemplateOf is the template a resolved state equals, "" for any other state (custom).
func pipelineTemplateOf(nodes, def []pipelineNode) string {
	if !pipelineSame(pipelineWrapup(nodes), pipelineWrapup(def)) {
		return ""
	}
	off := pipelineOff(nodes)
	for _, t := range pipelineTemplates {
		if pipelineSame(off, t.off) {
			return t.ID
		}
	}
	return ""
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
	out := map[string]any{"ok": true, "file": "canon-config/pipeline.yaml", "exists": exists, "text": text, "can_reset": exists && problem == ""}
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
	)
	wg.Add(4)
	go func() { defer wg.Done(); nodes, err = pipelineResolve(root) }()
	go func() { defer wg.Done(); def, derr = pipelineDefault() }()
	go func() { defer wg.Done(); dg, gerr = pipelineDigest(root) }()
	go func() { defer wg.Done(); committed = !exists || pipelineCommitted(root) }()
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
	out["templates"] = pipelineTemplates
	out["template"] = pipelineTemplateOf(nodes, def)
	out["light"] = pipelineLightOrOff(pipelineLightOf(text)) // t-6027: the Pipeline tab's checkbox
	out["committed"] = committed                             // t-323f: an uncommitted file makes the close's tree dirty: the tab says so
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

// pipelineLightRe is the project's light check line (t-7a51), kept by every save: the Pipeline tab does not set it (t-6027 will).
var pipelineLightRe = regexp.MustCompile(`(?m)^light-check:[ \t]*(on|off)[ \t]*$`)

// pipelineLightNote is the comment written above the light check line, here and by skills.sh's new-project seed (tools/skills/prompts.sh).
const pipelineLightNote = "# light-check: on = fewer close checks for small changes that are easy to undo (two-way); set it to off to always run every check"

// pipelineLightOf is a file's light check line: "on", "off", or "" when it has none (absent reads as off, tools/pipeline.sh light).
func pipelineLightOf(text string) string {
	if m := pipelineLightRe.FindStringSubmatch(text); m != nil {
		return m[1]
	}
	return ""
}

// pipelineRender is the file for a state: only what differs from canon's default, from ids the resolver listed, and the light
// check line when light is "on" or "off" ("" writes none).
func pipelineRender(off, on, wrapup, defWrapup []string, light string) string {
	var b strings.Builder
	b.WriteString("extends: canon-default\n")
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
	if req.Op != "toggle" && req.Op != "order" && req.Op != "reset" && req.Op != "template" && req.Op != "light" {
		return bad(http.StatusBadRequest, "op must be toggle, order, reset, template or light")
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
	nodes, rerr := pipelineResolve(root)
	if rerr != nil && req.Op != "reset" {
		return bad(http.StatusBadRequest, rerr.Error()) // a file the reader refuses is only repaired by Reset
	}
	var off, on, wrapup []string
	if nodes != nil {
		on = pipelineOn(nodes) // t-1a01: every save keeps the project's on: line, except Reset
	}
	light := pipelineLightOf(text) // t-7a51: every save keeps the project's light check line
	oldLight := light
	switch req.Op {
	case "light": // t-6027: the Pipeline tab's "Fewer checks for small changes that are easy to undo"; off drops the line (absent = off)
		if req.On == nil {
			return bad(http.StatusBadRequest, "light needs on: true or false")
		}
		off, wrapup = pipelineOff(nodes), pipelineWrapup(nodes)
		light = ""
		if *req.On {
			light = "on"
		}
	case "reset":
		off, on, wrapup = []string{}, []string{}, defWrapup
		if !exists {
			return pipelineViewReply(root, false), http.StatusOK // nothing to rewrite, nothing is created
		}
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
		off, on = []string{}, []string{}
		for _, n := range nodes {
			if n.Tier { // t-1a01: a tier-gated node's switch writes on: (every tier); switched off it is the default, not an off: entry
				if (n.ID == req.ID && *req.On) || (n.ID != req.ID && n.All) {
					on = append(on, n.ID)
				}
				continue
			}
			isOff := !n.On
			if n.ID == req.ID {
				isOff = !*req.On
			}
			if isOff {
				off = append(off, n.ID)
			}
		}
		wrapup = pipelineWrapup(nodes)
	case "template":
		if req.ID == "" {
			return bad(http.StatusBadRequest, "template needs an id")
		}
		if !pipelineIDRe.MatchString(req.ID) {
			return bad(http.StatusBadRequest, "bad template id")
		}
		t := pipelineTemplateByID(req.ID)
		if t == nil {
			return bad(http.StatusBadRequest, "unknown template '"+req.ID+"'")
		}
		off, wrapup = append([]string{}, t.off...), defWrapup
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
	content := pipelineRender(off, on, wrapup, defWrapup, light)
	if !exists && len(off) == 0 && len(on) == 0 && pipelineSame(wrapup, defWrapup) && light == "" {
		return pipelineViewReply(root, false), http.StatusOK // a change back to canon's default with no file: no file
	}
	if exists && content == text {
		return pipelineViewReply(root, false), http.StatusOK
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
	if req.Op == "light" {
		emitSetting(r, "pipeline.light", "light="+pipelineLightOrOff(oldLight), "light="+pipelineLightOrOff(light))
	} else {
		emitSetting(r, "pipeline."+req.Op, pipelineSummary(oldOff), pipelineSummary(off))
	}
	return pipelineViewReply(root, created), http.StatusOK
}

func pipelineLightOrOff(l string) string {
	if l == "" {
		return "off"
	}
	return l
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
