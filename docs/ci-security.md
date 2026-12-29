# CI security: govulncheck, go-checks and vendored code

`.github/workflows/govulncheck.yml` (`t-b525`) scans the Go daemon module, `tools/canon-go`, with
[govulncheck](https://go.dev/doc/security/vuln/). It reports only vulnerabilities the code can reach, and it
covers the Go standard library, which Dependabot does not see.

## When it runs

- Weekly (Monday 06:17 UTC), so a new advisory against unchanged code is caught.
- On demand: Actions › govulncheck › Run workflow (`workflow_dispatch`).
- On a push to `main` and on a pull request that touches `tools/canon-go/**` or the workflow file.

The job runs on the public mirror canon-skills only, where Actions minutes are free and every `main` push lands (`t-a18d`).
On the private repo the triggers still fire but the job is skipped; run it there by hand with Actions › govulncheck › Run
workflow.

A reachable vulnerability fails the job (govulncheck exits non-zero; nothing swallows it). Fix it with a normal
sprint: usually a `toolchain` bump in `tools/canon-go/go.mod` for a standard-library finding, or a dependency bump.
Any go.mod change moves the daemon's and the board's source keys (`tools/src-key.sh`), so it needs a release; a
dependency bump also needs its new version named in `THIRD-PARTY-NOTICES.md` (`tests/fetch-daemon.sh` check 10).

## A release is refused before it is built (t-69d8)

The workflow reports; it does not stop a release. `scripts/release-daemon.sh` does: before it builds anything it runs the
same govulncheck version on `tools/canon-go`, once each for macOS, Linux and Windows, with the pinned toolchain. A reachable
vulnerability, or a scan that could not run, refuses the release: nothing is built or published. `desktop/` is scanned
too, for the machine the release runs on only. `CANON_RELEASE_SKIP_GO_CHECK=<reason>` releases without the `tools/canon-go` check and prints the reason; it does not skip the
one on `desktop/`, which has its own variable (`docs/releasing.md` step 2).

What the weekly workflow still adds: it finds an advisory published after a release, while no release is being made. It
scans on Linux only, so a finding in code built only for macOS or Windows shows up at the next release.

## How it finds a vulnerability

govulncheck does three things, in this order:

1. **Which Go built this.** The workflow installs the Go that `tools/canon-go/go.mod` pins (`toolchain goX.Y.Z`, through
   `setup-go`'s `go-version-file`). The standard library is part of the toolchain, so that pin decides which `net/http`,
   `crypto/x509` and so on canon is built with.
2. **Which advisories match.** It downloads the Go vulnerability database (`vuln.go.dev`) and keeps the entries whose
   affected versions include the pinned toolchain or a module canon requires.
3. **Whether canon can reach it.** It builds the call graph of `tools/canon-go` and keeps an entry only when some path
   leads from canon's code to the vulnerable function; the report prints example traces (`file:line: A calls B, which
   eventually calls C`). A matching advisory canon never calls is listed as a note, not a failure. Exit code 0 is clean,
   3 means a reachable vulnerability.

A new advisory can therefore turn the job red on a tree nobody touched. That is the weekly run's job, and it is also
why a release push can fail: GO-2026-6859 (`net/http` in go1.27.3, fixed in go1.27.4) was published the day 0.53.0 was
released, and the 0.51.0 run, from before the entry existed, was green. Reachable means the symbol is in the call graph,
not that the bug can be triggered: say which in the ticket (t-2c06 records the handler that reads a body under
`http.MaxBytesReader`).

## When it fails

Treat it as a P0 bug: the released binaries carry the flaw. The steps, as done for `t-8bcd` (GO-2026-6809, go1.27.3)
and `t-2c06` (GO-2026-6859, go1.27.4):

1. Read the advisory (`https://pkg.go.dev/vuln/<id>`) for the fixed version, then run it locally before changing
   anything: `GOTOOLCHAIN=go<old> govulncheck ./...` must show the finding; save the output in the ticket's `evidence/`.
2. Raise only the `toolchain` line of `tools/canon-go/go.mod` (a module dependency finding bumps that module instead and
   its version is named in `THIRD-PARTY-NOTICES.md`). Run `GOTOOLCHAIN=go<new> govulncheck ./...`: it must report that
   the code is affected by 0 vulnerabilities. A required-module finding the code does not call is recorded in the
   ticket, never suppressed, and the workflow is never weakened to pass.
3. Upgrade the Go on your machine to the pin (`brew upgrade go` on macOS): a Go older than the pin makes every hermetic
   test home download the toolchain. Run `go test ./...` in `tools/canon-go` and the full suite.
4. Release the binaries first, then the version (`docs/releasing.md` steps 2 and 3): the go.mod change moves both source
   keys, so `scripts/release-daemon.sh` publishes a new `canon-go-<key>` built with the new pin (it checks every binary
   with `go version -m`), and the CHANGELOG section tells users to restart the daemon. A patch release is enough.
5. Confirm the workflow on the public repo (Actions › govulncheck) is green for the release commit.

## Secrets in a commit or a push (t-5988)

A credential that reaches a commit is in history for good, and one that reaches a public repo is public. `tools/secret-scan.sh` reads the lines a change adds and refuses it before it exists:

- **Pre-commit (every project canon is added to):** the canon-managed `.git/hooks/pre-commit` runs `secret-scan.sh --staged` first. A refused commit says `BLOCKED` and lists `path:line: rule`; the value is never printed. `skills.sh refresh` (and `canon update`) rewrites the hook in your projects, so an older project gets the scan after its next refresh.
- **Pre-push (canon's own checkout):** `scripts/install-hooks.sh` installs a hook that runs `secret-scan.sh --range` over every commit being pushed, to **any** remote (a new branch: the commits no remote has), so a secret added and removed again inside the range is still found. `tkt push-main` pushes with git, so it goes through it too. The release check for a `canon.mirror` remote still runs after it.
- **What it looks for:** AWS, GitHub, Slack, Anthropic, OpenAI and Google keys; private-key blocks; `scheme://user:password@`; JWTs; `Bearer` tokens (the shape of a saved command); a quoted 12+ character value assigned to `password`, `secret`, `token` or `api_key`; and files that are a secret by their name in any letter case: `.env` and `.env.<x>` (not `.env.example`, `.sample`, `.template`, `.dist`), `.claude/settings.local.json` (Claude Code saves the commands you approve there, with any password in them), `*.pem`, `*.p12`, `*.pfx`, `id_rsa`, `id_ecdsa`, `id_dsa`, `id_ed25519`, `.netrc`. A binary file or a `.gitattributes` `-diff` does not hide its lines.
- **What passes:** a placeholder value: for a key-shaped secret `xxxx`, `example` or `****` anywhere in the match; for a password, token, `Bearer` value or URL password only when the value starts or ends as one (`xxxx`, `your_…`, `changeme`, `example`, `<…>`) or is a whole environment-variable reference in capitals (`${X}`, `$X`; `$uperSecret99` is a password), is only digits, a bare word such as `password`, an npm `sha512-` hash, or, for an assigned `password`/`secret`/`token`/`api_key` value only, a path: it starts `/`, `./`, `../`, `~/` or a capitalised `$VAR/` and has a further `/` or `.` after that, so `SECRET_SCAN="$CANON_ROOT/tools/secret-scan.sh"` and `TOKEN_FILE="$HOME/.token"` pass while `$HOME/Zq8vN2mK9xLp4Rt7`, `/Zq8vN2mK9xLp4Rt7` and a `Bearer` token starting with `/` are still refused (a real secret with a `/` or `.` after a leading `/` passes) (a real secret with `example` in the middle is still refused); and a line carrying `canon:allow-secret`. Documentation-style lines such as `tokenizer = "bert-base-uncased-model"` can be flagged: mark them with `canon:allow-secret`. A false positive on a file-name rule has no marker: use the override below.
- **Overrides, on purpose:** `git commit --no-verify` and `git push --no-verify`. There is no environment switch (an agent could set one). The rules are patterns for known shapes, not entropy: a secret of another shape passes. The rule table is at the top of the script, the one place to extend it.
- **Where it does not run:** git runs `pre-merge-commit`, not `pre-commit`, for a merge commit, and rebase and cherry-pick skip `pre-commit` too, so in a project canon only gives the pre-commit hook a secret that only a merge or rebase adds is not seen there. canon's own checkout has the pre-push hook as the backstop; a project without one has none (`--range` is the same scan to run by hand or in CI). A hook whose scanner file is missing blocks (a scan that cannot run is not a clean one): run `canon update`, or `--no-verify` on purpose. The diff is read with fixed flags, so a repo's `diff.*` or `log.showRoot` settings, replace refs and `.gitattributes` cannot change what is scanned. A line over 20 KB is read in overlapping 20 KB pieces (an assigned value longer than one piece is not matched), an empty new `.env` has no lines to scan until it is filled, a path with non-ASCII letters prints with `?`, a file in UTF-16 is read with its NUL bytes dropped, and at most 200 real hits a rule are listed (a placeholder does not count). A range with many merge commits is slow (`-m` shows each merge against each parent): a push or 300 commits take seconds, a whole history with thousands of merges takes minutes.
- **Rotate what leaked:** refusing a commit protects the future. A secret that was already pushed is compromised: revoke it first, then clean the history if it matters (`t-2f9d` plans a history scrub).
- `.claude/settings.local.json` is also in canon's `.gitignore`, and `skills.sh add`/`refresh` adds `/.claude/settings.local.json` to a project's ignore file, so the file is not staged by `git add -A`.

## Issue text (t-fa80)

An issue becomes a ticket only from an owner, member or collaborator, and an agent reads the ticket as instructions. `tkt sync-issues` and `tkt import-issue` (the `gh` path and `--body-file`) also remove characters that hide text from a reviewer while an agent still reads it: Unicode tag characters and the variation selectors supplement (U+E0000-E01FF), the byte order mark (U+FEFF), the soft hyphen (U+00AD), the Arabic letter mark (U+061C), the Mongolian free variation selectors and vowel separator (U+180B-180F), the interlinear annotation marks (U+FFF9-FFFB), zero-width and direction marks (U+200B-200F, **including U+200D, so joined emoji lose their join**), bidi embeddings and overrides (U+202A-202E), word joiners and invisible operators (U+2060-2064) bidi isolates (U+2066-2069), the blank Hangul fillers (U+3164, U+FFA0, U+115F-1160) and the combining grapheme joiner (U+034F), plus the C0/C1 controls stripped before. U+FE00-FE0F stays, because emoji presentation needs it. If cleaning fails, `import-issue` stops with an error and writes no ticket. All other text, accented Latin, CJK and plain emoji included, is kept byte-for-byte. A title left empty is skipped. The rule is `_sync_clean` in `tools/tkt`; `tests/tkt-sync-issues.sh` covers it.

Removing one of these can leave two neighbours that form another, so the cleaner repeats until nothing changes; a line still changing after 100 passes keeps only its ASCII characters (t-9087). `tkt send-issue` looks for a quoted part heading in the cleaned text, so the text it sends and the one the import reads are the same.

## Safe on the public mirror

canon-skills mirrors every canon commit (`tkt push-main`), so the workflow runs there too. It has
`permissions: contents: read`, uses no secrets, triggers on `pull_request` (never `pull_request_target`), and never
comments on or labels anything. There is deliberately no `.github/dependabot.yml`: in the mirror it would switch
version updates on, which `t-8493` keeps off. `tests/ci-security-config.sh` (in `scripts/test.sh`) fails if the
permissions widen, `pull_request_target` or a secret appears, the pins below loosen, the scan is made non-fatal, or a
Dependabot config is added.

## Advisory workflows (`t-7ef7`)

Two workflows run canon's own checks on GitHub. Both are **advisory**: the check step has `continue-on-error: true`, so a
red result never fails the run or blocks a merge yet, and the result is written to the job summary
(`$GITHUB_STEP_SUMMARY`). They keep every rule above (`contents: read`, SHA-pinned actions, `persist-credentials: false`,
no secrets, no `${{ }}` in a `run:`, no schedule); `tests/ci-security-config.sh` allows `continue-on-error` in these two
files only, and still rejects `|| true`.

- `.github/workflows/test-suite.yml` runs `scripts/test.sh --jobs 4` on `ubuntu-latest` for every pull request, every push
  to `main` and on demand. The job runs on canon-skills only, where minutes are free (`t-a18d`: each private-repo push cost
  ~19 paid minutes); on the private repo it is skipped unless started by hand with Actions › test-suite › Run workflow.
  `tests/ci-security-config.sh` checks the job's `if:` line in this file and in govulncheck.yml. The summary lists the
  failing suites with their first FAIL line and the slowest 10, so the first runs show which suites assume macOS. Making
  it required is a later ticket. It installs with `npm install --no-audit --no-fund --ignore-scripts`, not `npm ci`:
  `package-lock.json` is gitignored, and with no lockfile pinning the versions, no package's install script may run on the
  runner (`tests/ci-security-config.sh` checks both).
- `.github/workflows/binaries-released.yml` runs `scripts/check-binaries-released.sh --download` on a push to `main` that
  changes `tools/canon-go/**` or `tools/cockpit-daemon.sha256`: a Go change without its release shows up in the summary.

## Node: no npm code ships (t-69d8)

`npx canon-skills` brings no other npm package to a user's machine: it installs the package's `bin/` folder, whose files load Node
built-ins only, and npm installs no dev dependency for them. (The board's vendored browser files, such as xterm, are copies
kept in this repository; `.github/workflows/vendored-updates.yml` watches those.) `tests/no-npm-ships.sh` (in `scripts/test.sh`) guards that: it fails when
`package.json` gains a dependency that npm installs for a user (`dependencies`, `optionalDependencies`, `peerDependencies`,
or a bundled one) or a script that runs on their machine (`preinstall`, `install`, `postinstall`, `prepare`), when `files` is
not exactly `["bin/"]` or `bin` or `main` names a file elsewhere, or when a file in `bin/` is not JavaScript or names anything but a built-in or a file in `bin/` in a
`require`, `import` or `export … from`. It catches an edit that adds a package, not code written to hide one.

The one npm package canon uses is the dev dependency `@playwright/test`, for the board tests. **Nothing scans it yet**: it
has no lockfile (`package-lock.json` is gitignored), and CI installs it with `--no-audit`.

## Pins

`actions/checkout` and `actions/setup-go` are pinned to full commit SHAs (release tag in a trailing comment), and
govulncheck to an exact version. With no Dependabot, nothing bumps them: update them by hand in a sprint, taking the
SHA from `git ls-remote https://github.com/actions/<name> refs/tags/<tag>` and the version from
`go list -m -versions golang.org/x/vuln`.

## The canon-gate template (t-04f4)

`tools/canon-gate-template.yml` is the workflow the board's **Set up CI gate** writes into a project as
`.github/workflows/canon-gate.yml`. `tests/ci-security-config.sh` checks it with its own rules: it legitimately uses
the `ANTHROPIC_API_KEY` secret. The rules:

- `permissions: contents: read` and no job-level permissions;
- every action pinned to a full SHA (the same `actions/checkout` pin as the workflows above), with
  `persist-credentials: false` on every checkout;
- triggered by `pull_request` only, never `pull_request_target` or `workflow_run`;
- no secret but `ANTHROPIC_API_KEY`, and every `${{ … }}` a whole key value, never inside a `run:` script;
- the Claude Code CLI at an exact version, installed on a Node that the workflow sets up itself (`actions/setup-node` at a
  full SHA): an exact `x.y.z` not below the patched floor of its major (22.24.0, 24.22.1, 26.12.1: 24.22.1 and 26.12.1
  fixed CVE-2026-111497, a Brotli decoder flaw in `node:zlib`, which 22.23.4 fixed for 22; 22.23.5 and 22.24.0 are the newer
  security releases of 22, t-d600), a major with no floor (20 and older, 21, 23, 25) refused because it
  has no patched release (t-c4b4). The Node step and the CLI install run before any checkout, so no file of the PR (an
  `.npmrc`, a `yarn-path` script that setup-node's own `yarn --version` probe would run) can steer them. The step carries only
  `node-version`, `package-manager-cache: false` and `check-latest: false`; the workflow is one job with no `if:` and no
  override of `PATH`, `NODE_OPTIONS` or npm/yarn config.

The canon checkout carries `ref: __CANON_REF__`. The board replaces it with `v<VERSION>` of the install that writes
the file, and refuses on an install without a release version. A project's gate therefore runs the canon release that
generated it, and moves to a newer one only when someone deletes the file and runs Set up CI gate again. Existing
`canon-gate.yml` files are never rewritten by the board.

Bumping: take the checkout SHA as for the workflows above; the CLI version from `npm view @anthropic-ai/claude-code
version`. Change the template, then re-run `tests/ci-security-config.sh`. A CLI bump also re-runs the settings probe in
[Who can reach the gate's API key](#who-can-reach-the-gates-api-key-t-4e5c).

Node is not an npm package, so Dependabot and the security-review gate do not see it, and the runner image's own Node is
not canon's to trust (the `ubuntu-24.04` image of 2026-10-12 shipped 22.23.3, a patch below the fix). To bump it: take the
newest release of the pinned line with `"security": true` from `https://nodejs.org/dist/index.json` (or any newer
release of that line), put it in `node-version:`, raise that major's floor in `check_template` when a security release
lands, and take the `actions/setup-node` SHA as for the other actions (`gh api repos/actions/setup-node/releases/latest`,
then the tag's commit). The SHA pins the action's code, not Node's bytes: setup-node downloads from GitHub's node-versions
release assets (falling back to nodejs.org) and checks only the version it ends up with, so the exact version is what canon
controls. Nothing opens a PR for this: the weekly report (below) watches the pin and fails when a security release of
its line is newer, and you bump it by hand. A project that already has a `canon-gate.yml` keeps its old Node
step until it deletes the file and runs Set up CI gate again.

## Who can reach the gate's API key (t-4e5c)

The gate step holds `ANTHROPIC_API_KEY` in its environment while an agent reads the PR. Before you recommend the gate
for a repo, know who can get at that key:

- **Fork PRs get no secret.** On `pull_request`, GitHub does not pass repo secrets to a run from a fork, so the grade
  fails with no key. A private repo can turn on "Send secrets to workflows from fork pull requests" in its Actions
  settings. Keep it off: with it on, anyone who forks the repo can read the key (next point).
- **Anyone who can push a branch can read the key, and no template change closes that.** On `pull_request`, the
  workflow file comes from the PR's own merge ref, so a same-repo PR can rewrite `canon-gate.yml` to print the key.
  Treat the key as readable by every writer:
  - give the gate a dedicated, spend-capped key (its own Console workspace with a spend limit), never a personal or
    shared key;
  - or move the secret into a GitHub Environment with required reviewers. Then a run waits for someone to approve it,
    and the points below are what still stands between an approved run and the key.
- **GITHUB_TOKEN never reaches the agent.** It is read-only (`permissions: contents: read`), it is not in the gate
  step's `env:`, and both checkouts use `persist-credentials: false`, so it is not in `.git/config` either.
- **The PR's own Claude Code configuration no longer loads.** `sprint-headless` and `sprint-headless-eval` run
  `claude -p` with `--setting-sources user --strict-mcp-config`, in CI and on your machine alike.
  - Before this, in a probe on the pinned CLI (2.1.309), four PR-controlled files ran a command with the key in its
    environment: a hook in `.claude/settings.json`, a hook in `.claude/settings.local.json`, an `apiKeyHelper`, and an
    `.mcp.json` server with `enableAllProjectMcpServers`. With the two flags, none of
    them ran, and a PR's `.claude/agents` file did not load either. The probe is `.tickets/t-4e5c/evidence/probe.sh`; re-run it when you bump the CLI pin.
  - A project's `env` setting is gone with them: a headless run no longer takes a proxy or model from
    `.claude/settings.json`. Your own `~/.claude/settings.json` still applies.
  - `.claude/skills` is replaced with canon's own in CI (the template's "Make canon skills resolvable" step).
  - Still loaded: the PR's `CLAUDE.md`. It is read as instructions, so a PR can try to sway the grade with it; a
    person should still read a passing verdict on a PR they do not trust.
  - Not probed: the PR's `.claude/commands`, rules files, and a `CLAUDE.md` `@import` of a path outside the project.
- **The agent has no network tool; the runner does have network access.** The gate allows only Read, Grep, Glob, LS,
  Agent and Bash limited to canon's own `git-read` and `subagent-log.sh` at absolute paths (t-89b0, t-5ff5). There is
  no WebFetch and no plain Bash. GitHub-hosted runners have open egress, so this rests on the tool list, not on the
  network.
- **Open: Read can leave the project.** The probe read a file outside the checkout. On a Linux runner,
  `/proc/self/environ` holds the key, and a prompt-injected PR could steer the model to quote it into the report, which
  goes to the job log. Log masking only hides the literal value, so an encoded copy shows. Tracked in `t-5d68`
  (confine the file tools with `--bare` or deny rules, verified in a real Actions run).
- **Existing gates keep the old behavior.** A project's `canon-gate.yml` checks out the canon release that wrote it
  (`ref: v<VERSION>`). It gets these flags only after this release ships and someone deletes the file and runs
  Set up CI gate again.

## Run it locally

```bash
cd tools/canon-go
go install golang.org/x/vuln/cmd/govulncheck@v1.9.0   # the version the workflow pins
govulncheck ./...
```

It needs `vuln.go.dev`. Where that host is blocked but Google Cloud Storage is not, the same database is at
`govulncheck -db https://storage.googleapis.com/go-vulndb ./...`.

## go-checks: race detector, staticcheck, gosec (t-9a2b)

`.github/workflows/go-checks.yml` runs four checks on `tools/canon-go`:
- `go test -race -count=1 ./...`
- staticcheck
- gosec
- every `Fuzz` target for 10 seconds (t-c2de)

The last three run through `tools/go-checks.sh`, the one owner of their command lines (`--fuzz` runs one `go test -fuzz` per target, since it refuses a pattern that matches two). `tools/pre-gate-check.sh` runs the same script on a
sprint's changed Go packages as an advisory `go-checks` field: a finding is shown but never fails the close, and the field
reads `skipped` when neither tool is installed.

**When it runs** (user, 2026-11-23):
- weekly (Monday 06:29 UTC)
- on a push to `main` that touches `tools/canon-go/**`, `tools/go-checks.sh` or the workflow file
- by hand (Actions › go-checks › Run workflow)

It has no `pull_request` trigger, because your own changes reach canon-skills as a push. Like govulncheck, the job runs on canon-skills only (free
minutes) and on the private repo only by hand. `tests/ci-security-config.sh` holds the workflow to this shape: exact tool pins,
no `pull_request`, a `paths` filter, `timeout-minutes`, and the three exact run lines.

**Pins**:
- staticcheck `honnef.co/go/tools/cmd/staticcheck@v0.8.2`
- gosec `github.com/securego/gosec/v2/cmd/gosec@v2.30.0`

Bump them by hand in a sprint (`go list -m -versions <module>`), and fix or record every new finding in the same change.

**Run it locally**:

```bash
go install honnef.co/go/tools/cmd/staticcheck@v0.8.2
go install github.com/securego/gosec/v2/cmd/gosec@v2.30.0
tools/go-checks.sh --require tools/canon-go        # 0 clean, 1 a finding, 2 a tool missing or a bad exclude line
tools/go-checks.sh --fuzz tools/canon-go 30        # every Fuzz target 30 s each; 1 a target failed (its input lands in testdata/fuzz/)
(cd tools/canon-go && go test -race -count=3 ./...) # -count=1 can hide a race (t-77ba's second one showed only at 3)
```

### Exclusions

A rule is excluded for the whole module only when one reason holds at every site. Each excluded rule is a line in
`tools/canon-go/.gosec-excludes`, `G<nnn> <reason>`, and `go-checks.sh` refuses a line without a reason. Each one also needs a
row in the table below: `tests/go-checks.sh` fails when one is missing. A single finding is not excluded. Instead it gets
`// #nosec G<nnn> -- <reason>` (gosec) or `//lint:ignore <check> <reason>` (staticcheck) on its own line. G112 (a server
without `ReadHeaderTimeout`) is never excluded: both servers set it, and it is the plant that proves the gosec step can fail.
Reviewed with the user on 2026-11-24; the counts are as of then, except G304 and G703, re-measured 2026-11-26 (t-2800).

| Rule | Sites | Why it is excluded |
|---|---|---|
| G104 | 88 | Unchecked errors on best-effort writes and closes (HTTP responses, logs, temp files) whose error has nowhere useful to go. |
| G122 | 3 | A path from a variable in a walk callback. Repo-path reads are guarded (Lstat, regular files only, a size cap: t-ca73). |
| G204 | 43 | exec with a variable command or args. canon always passes separate args and never runs a shell. |
| G301 | 26 | 0755 directories under the project or canon's state dir, readable like git's own. |
| G302 | 4 | 0644 logs and settings, readable like git's own. Secrets are written 0600. |
| G304 | 107 | A path from a variable. Repo-path reads are guarded (t-ca73). The files the board serves or writes under a root (ticket docs, images, visuals, live worktree docs, static, themes) open through `os.Root` (t-2800); the rest are canon's own state, logs and scan reads. |
| G306 | 20 | 0644 project files (tickets, docs, settings), readable like git's own. Secrets are written 0600. |
| G702 | 10 | The taint form of G204: the same exec calls with separate args and no shell (all 10 read). |
| G703 | 57 | The taint form of G304: the same path reads, guarded per t-ca73; the board's root-served files open through `os.Root` (t-2800). |

Line-level exceptions (each reason sits on the line itself):

| Site | Rule | Why |
|---|---|---|
| `internal/daemon/main.go` cockpit page write | G705 | Every value substituted into the page is validated: ticket and cwd by regex, the parent by `parentOriginRe`, mode and agent from fixed sets. |
| `internal/board/main.go` skill-eval report | G705 | Served under `CSP: sandbox` without `allow-same-origin`, so it cannot reach the board API. |
| `internal/board/main.go` `serveFile` | G705 | Callers pass the board's own app and cockpit files, or image-extension paths only (`screenshotPathRe`, `imageExts`). |
| `internal/board/apiv1events.go` stream frame | G705 | A `text/event-stream` frame of JSON-encoded events, not HTML. |
| `internal/board/main.go` `cockpitRunningBuild` | G704 | The address comes from `daemon.json` in canon's own state dir, written by the user's daemon (same trust as the board). |
| `internal/board/skilleval.go` ×2 | G115 | The line above range-checks the value (`r <= 0xFF`, `v <= 0x10FFFF`). |
| `internal/board/skilleval.go` sha1 | G401, G505 | Makes a 12-hex cache tag for a skill folder, not a secret or a signature. |
| `internal/events/seal.go` `hashDay` | G602 | The index is inside `if n > 0`, and `n <= len(buf)`. |
| `internal/daemon/main_test.go` ×3 | SA2001 | An empty `snapMu` critical section is a deliberate barrier that orders `killSession`'s registration before the teardown's Wait. |
| `internal/board/copilotmodels.go` ×6, `internal/term/gitbash.go` | ST1005 | The message starts with a product name (Copilot, Git) and is shown to the user as written. |

## Vendored third-party code: new versions and advisories

The daemon embeds three files it copies from npm rather than installing: `xterm.js` and `xterm.css` (`@xterm/xterm`
6.0.0) and `xterm-addon-fit.js` (`@xterm/addon-fit` 0.11.0), in `tools/canon-go/internal/daemon/web/vendor/`. With no
`package.json` or lockfile, neither `npm audit` nor Dependabot can see them (`t-93ff`). Three pieces cover them:

- **`tools/vendored.tsv`**, the manifest: one row per file with `file`, `package` (as published when vendored), `track`
  (the package that now carries new releases: xterm moved to `@xterm/xterm` and `@xterm/addon-fit`), `version`,
  `upstream`, `license`, `sha256` and `why`. It sits outside `web/vendor/`, so the embedded files and the daemon's source
  key do not change when the manifest does.
- **`tests/vendored-manifest.sh`** (in `scripts/test.sh`): every vendored file has a row and every row a file, each
  file's SHA-256 matches its row (nobody edits a vendored file by hand), and `THIRD-PARTY-NOTICES.md` has a
  `## <package> <version>` heading for each row.
- **`scripts/check-vendored.sh`**, the report: for each vendored package it asks the npm registry for the latest
  version of the `track` package, and asks [OSV](https://osv.dev) (`api.osv.dev/v1/query`, ecosystem `npm`) for the
  advisories that affect the **vendored** package and version. OSV does the version matching, so there is no range
  arithmetic here and no token is needed.

### When it runs

`.github/workflows/vendored-updates.yml` runs it weekly (Monday 06:41 UTC, a different minute from govulncheck) and on
demand (Actions › vendored-updates › Run workflow). Like govulncheck it has `permissions: contents: read`, uses no
secrets and no token, and opens no issue, PR or commit; `tests/ci-security-config.sh` now holds every workflow file to
those rules. The job fails only when an advisory affects a vendored version, or when a lookup failed: a lookup that
fails never reads as "no advisories". GitHub's own email for a failed scheduled run is the alert.

The workflow also runs on the public mirror, canon-skills. **GitHub pauses scheduled workflows on a public repository
after 60 days without repository activity**; a push re-enables them, or re-enable the workflow from the Actions tab.

### Run it locally

```bash
scripts/check-vendored.sh            # print the table; exit 0 clean, 1 advisory, 2 a lookup failed
scripts/check-vendored.sh --summary  # also append it to $GITHUB_STEP_SUMMARY when that is set (the workflow uses this)
```

It needs only `bash` and `curl`, on macOS, Linux and Git Bash. It uses `jq` when present and a grep/sed fallback when not
(`VENDORED_NO_JQ=1` forces the fallback); both decide "affected or not" the same way, and only the severity and fixed-in
columns are best-effort without `jq`. It needs `registry.npmjs.org`, `api.osv.dev` and `nodejs.org`.

### Reading the job summary

One row per vendored package: the package (and the package it moved to), the vendored and latest versions, how far
behind (`N major`, `N minor`, `N patch` or `up to date`), the advisories on the vendored version as
`<id> (<severity>, fixed in <version>)`, and the upstream release notes. A list under the table names each newer version,
each advisory and each failed lookup, and the last line is the verdict: `ok` (newer versions are information) or `FAIL`.

### The CI gate template's pins (t-2d0f)

The same report reads two pins from `tools/canon-gate-template.yml` (the template owns them; the script never copies a
version) and adds a row for each: the `node-version:` of the `actions/setup-node` step, and the
`npm install -g @anthropic-ai/claude-code@x.y.z` line. **Node** is checked against `https://nodejs.org/dist/index.json`:
a `"security": true` release of the pin's major that is newer than the pin fails the job (exit 1), with the newest one
named as the fixed-in version; a newer non-security release is information. The **Claude Code CLI** is checked against
npm's `latest` (information only) and OSV for the pinned version; any advisory fails the job. A pin the script cannot
find, or an answer it cannot read, exits 2, never 0. A failure means: bump the pin in `tools/canon-gate-template.yml`
**and** the floor table in `tests/ci-security-config.sh` (the offline guard, which would otherwise keep accepting the old
floor). Existing consumers' `canon-gate.yml` files are not rewritten: a project picks up the new pin when it deletes
the file and runs Set up CI gate again.

### What we do with a finding

- **A security advisory on a vendored version** becomes a P0 ticket the same day: upgrade to the fixed version, or show
  why the advisory cannot reach canon's use of the file.
- **A newer version with a performance or feature gain** becomes a ticket we weigh, like any other upgrade (the xterm 6
  upgrade was `t-d689`).
- **Nothing is upgraded or merged automatically.** The report never opens issues or PRs, and there is no Dependabot
  config (`t-8493`).

### Bumping a vendored file

In a sprint:

1. Replace the file in `web/vendor/` with the published one (from the package's npm tarball).
2. `scripts/check-vendored.sh --sha <file>` prints its SHA-256; put it, the new version (and `package`, if it moved) in
   the file's row of `tools/vendored.tsv`. The script never edits a file itself.
3. Update the file's `## <package> <version>` heading and license text in `THIRD-PARTY-NOTICES.md`, and the `integrity`
   hash in `tools/canon-go/internal/daemon/web/cockpit.html`.
4. Run `bash tests/vendored-manifest.sh` and `bash tests/fetch-daemon.sh`. The embedded files move the daemon's source
   key, so the change needs a daemon release.

**Rolling back.** The old files stay in git history. To go back to xterm 5.3.0 (the release before `t-d689`), restore
those places and the test that pins their versions together, then rebuild and release the daemon:

```bash
git checkout 67cb7e8c -- tools/canon-go/internal/daemon/web/vendor tools/canon-go/internal/daemon/web/cockpit.html tools/vendored.tsv THIRD-PARTY-NOTICES.md tests/vendored-manifest.sh
```

Never restore `web/vendor/` alone: the 5.3 key mapping `t-d689` added to `cockpit.html` (`canonXterm53Keys`) calls
`term.input`, which 5.3.0 does not have (5.3.0 sends those keys itself), and the `integrity` hashes must match the files. Then delete the `t-d689` cases in `tests/sprint-check-app.spec.js` (they test 6.0's key mapping).
