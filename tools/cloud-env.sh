#!/usr/bin/env bash
# cloud-env.sh — t-9955: the one owner of the Claude cloud environment recipe (allowed domains and setup script), as the
# environment dialog takes them. Every project gets the base; a Go project (and canon itself) adds the Go part with --go.
# `tkt cloud-env` and `tkt github-doctor`'s `cloud` field print from here; docs/setup.md shows the --go recipe and
# tests/cloud-env.sh keeps the two in step. No network call.
#   cloud-env.sh domains [--go]   one domain per line
#   cloud-env.sh script [--go]    the setup script
set -euo pipefail

usage() { echo "Usage: cloud-env.sh domains|script [--go]" >&2; exit 1; }
[[ $# -ge 1 && $# -le 2 ]] || usage
what="$1"; go=false
if [[ $# -eq 2 ]]; then [[ "$2" == --go ]] || usage; go=true; fi

# getcanon.dev is required: install.sh installs the latest verified release, read from its releases.txt manifest (t-34f1).
base_domains() {
  printf '%s\n' getcanon.dev github.com raw.githubusercontent.com objects.githubusercontent.com
}
go_domains() {
  printf '%s\n' go.dev dl.google.com proxy.golang.org sum.golang.org
}

script_head() {
  cat <<'SH'
#!/bin/bash
set -e
curl -fsSL https://getcanon.dev/install.sh | bash
SH
}
script_go() {
  cat <<'SH'

# Go: the toolchain canon pins, read from the installed release, so builds and tests match your machine.
GOV="$(sed -n 's/^toolchain go//p' "$HOME/.canon/tools/canon-go/go.mod" 2>/dev/null)" || GOV=""   # a missing file must not stop the session
case "$(uname -m)" in x86_64) GOARCH=amd64 ;; aarch64|arm64) GOARCH=arm64 ;; *) GOARCH="" ;; esac
if [ -n "$GOV" ] && [ -n "$GOARCH" ] && curl -fsSL -o /tmp/go.tgz "https://go.dev/dl/go${GOV}.linux-${GOARCH}.tar.gz"; then
  rm -rf /usr/local/go && tar -C /usr/local -xzf /tmp/go.tgz && rm -f /tmp/go.tgz
  ln -sf /usr/local/go/bin/go /usr/local/bin/go
  ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt
else
  echo "setup: could not install Go ${GOV:-?}; keeping the image's $(go version 2>/dev/null)" >&2
fi
SH
}
script_tail() {
  cat <<'SH'

# pre-gate-check runs shellcheck on changed .sh files; a failed install only warns (that step is then skipped).
if ! command -v shellcheck >/dev/null 2>&1; then
  { apt-get update -qq && apt-get install -y -qq shellcheck; } >/dev/null 2>&1 \
    || echo "setup: shellcheck not installed (apt-get failed); pre-gate-check will skip its shellcheck step" >&2
fi

for t in canon sprint tkt sprint-check skills.sh evidence.sh gate-snapshot.sh subagent-log.sh mutant-sweep; do
  printf '#!/bin/bash\nexec "$HOME/.canon/tools/%s" "$@"\n' "$t" > "/usr/local/bin/$t"
  chmod +x "/usr/local/bin/$t"
done
mkdir -p "$HOME/.claude/agents"
for a in canon-reviewer canon-evaluator canon-spec-checker; do
  for d in "$HOME/.canon/current/agents" "$HOME/.canon/agents"; do
    if [ -f "$d/$a.md" ] && cp "$d/$a.md" "$HOME/.claude/agents/"; then continue 2; fi
  done
  echo "setup: $a.md not copied (looked in \$HOME/.canon/current/agents and \$HOME/.canon/agents); the close will run on fallback agents" >&2
done
git config --global user.name >/dev/null || git config --global user.name "canon cloud session"
git config --global user.email >/dev/null || git config --global user.email "noreply@getcanon.dev"

# The close compares against origin/<default branch> (sprint base-ref): fetch it, whole history when the clone is shallow.
for r in . */; do
  [ -d "$r/.git" ] || continue
  b="$(git -C "$r" remote show origin 2>/dev/null | sed -n 's/^  HEAD branch: //p')"
  case "$b" in ""|"(unknown)") b=main ;; esac
  un=""; [ "$(git -C "$r" rev-parse --is-shallow-repository 2>/dev/null)" = true ] && un=--unshallow
  if git -C "$r" fetch -q $un origin "+refs/heads/$b:refs/remotes/origin/$b" >/dev/null 2>&1; then
    git -C "$r" remote set-head origin "$b" >/dev/null 2>&1 || true
  else
    echo "setup: could not fetch origin/$b in $r; sprint base-ref may not resolve there" >&2
  fi
  # canon's sprint skills are a gitignored local link in a project, so a cloud checkout has none: without .claude/skills/sprint/reference/eval.md
  # the evaluator reports the gate unbound (t-783c). link-worktree links them to the installed canon and gitignores the links; a failure only warns.
  bash "$HOME/.canon/tools/skills.sh" link-worktree "$r" >/dev/null 2>&1 \
    || echo "setup: could not link canon's skills into $r; the close's evaluator may report the gate unbound there" >&2
done
SH
}

case "$what" in
  domains) base_domains; if $go; then go_domains; fi ;;
  script)  script_head; if $go; then script_go; fi; script_tail ;;
  *)       usage ;;
esac
