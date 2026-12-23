#!/usr/bin/env bash
# t-a844: `sprint skills <args>` and `sprint pipeline <args>` run tools/skills.sh and tools/pipeline.sh with the same arguments,
# output and exit code, inside or outside a project. Prod path: the `sprint` CLI an agent runs in every shell canon supports
# (Git Bash, PowerShell through sprint.cmd, Mac/Linux): a bare `skills` resolves in none but PowerShell (tools/skills is a
# folder). Also pins the always-on Platforms line, which tells every agent which command words to run.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
W="$(cd "$(mktemp -d)" && pwd -P)"
export HOME="$W/home" XDG_CONFIG_HOME="$W/xdg" TMPDIR="$W/tmp"
CANON_HOME="$W/canon-home"; export CANON_HOME
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$TMPDIR" "$CANON_HOME"
SPRINT="$ROOT/tools/sprint"

same() {  # <label> <dir> <tool> <args...>: sprint <name> <args> and tools/<name>.sh <args> give the same stdout, stderr and exit
  local label="$1" dir="$2" name="$3"; shift 3
  local a_out a_err a_rc b_out b_err b_rc
  a_rc=0; (cd "$dir" && "$SPRINT" "$name" "$@") >"$W/a.out" 2>"$W/a.err" || a_rc=$?
  b_rc=0; (cd "$dir" && bash "$ROOT/tools/$name.sh" "$@") >"$W/b.out" 2>"$W/b.err" || b_rc=$?
  a_out="$(cat "$W/a.out")"; b_out="$(cat "$W/b.out")"; a_err="$(cat "$W/a.err")"; b_err="$(cat "$W/b.err")"
  assert_eq "$b_rc" "$a_rc" ; assert_eq "$b_out" "$a_out"; assert_eq "$b_err" "$a_err"
  echo "$label: exit $a_rc"
  LAST_RC="$a_rc"; LAST_OUT="$a_out$a_err"
}

P="$(make_project)"; P="$(cd "$P" && pwd -P)"
NOT="$W/not-a-project"; mkdir -p "$NOT"

same "skills list (project)" "$P" skills list
[[ "$LAST_RC" == 0 ]] || fail "skills list should succeed"
assert_contains "$LAST_OUT" "sprint"
same "skills list (not a project)" "$NOT" skills list
[[ "$LAST_RC" == 0 ]] || fail "sprint skills list must run outside a project, as skills.sh does"
# sprint refuses most commands in a drive root or system folder (require_project_folder, tools/ticket-root.sh:533); skills and
# pipeline are skipped like gate-snapshot/evidence, so `sprint skills list` works wherever skills.sh does
same "skills list (system folder /)" "/" skills list
[[ "$LAST_RC" == 0 ]] || fail "sprint skills list must run in /, as skills.sh does (the project check must skip it)"
# t-3c34: a fold that writes line by line and exits 1 once its reader is gone (uutils on Ubuntu 26.04) ended `skills list` half way, at random
mkdir -p "$W/linefold"; cat > "$W/linefold/fold" <<SH
#!/usr/bin/env bash
trap '' PIPE; n=0
while IFS= read -r l || [[ -n "\$l" ]]; do
  if (( n++ == 1 )); then sleep 0.05; fi
  printf '%s\\n' "\$l" 2>/dev/null || exit 1
done < <("$(type -P fold)" "\$@")
SH
chmod +x "$W/linefold/fold"; want="$(COLUMNS=80 "$SPRINT" skills list)"
rc=0; got="$(COLUMNS=80 PATH="$W/linefold:$PATH" "$SPRINT" skills list 2>&1)" || rc=$?
assert_eq 0 "$rc" "skills list with a fold that fails on a closed pipe"; assert_eq "$want" "$got"
# wrapped at any width, the list says the same words as with no wrapping (line 2 is the ruler, as wide as the terminal)
words() { COLUMNS="$1" "$SPRINT" skills list | sed 2d | tr -s ' \n' '\n\n'; }
for c in 80 300; do [[ "$(words "$c")" == "$(words 5000)" ]] || fail "skills list at $c columns lost or repeated words"; done
same "skills unknown subcommand" "$P" skills no-such-subcommand
[[ "$LAST_RC" != 0 ]] || fail "an unknown skills subcommand must keep skills.sh's non-zero exit"
same "skills unknown subcommand (not a project)" "$NOT" skills no-such-subcommand
[[ "$LAST_RC" != 0 ]] || fail "an unknown skills subcommand outside a project must keep skills.sh's non-zero exit"

same "pipeline resolve" "$P" pipeline resolve --project "$P"
[[ "$LAST_RC" == 0 ]] || fail "pipeline resolve should succeed"
assert_contains "$LAST_OUT" "security-review gate on locked"
same "pipeline unknown subcommand" "$P" pipeline no-such-subcommand
[[ "$LAST_RC" != 0 ]] || fail "an unknown pipeline subcommand must keep pipeline.sh's non-zero exit"

# The always-on Platforms line (one owner: tools/skills/agents.sh PLATFORMS_NOTE): it names `sprint skills`, no bare
# `skills` among the commands, and grows no longer than it was before t-a844 (479 bytes).
PN="$(sed -n 's/^PLATFORMS_NOTE="\(.*\)"$/\1/p' "$ROOT/tools/skills/agents.sh")"
[[ "$PN" == "> Platforms: run canon's commands ("* ]] || fail "PLATFORMS_NOTE not read from agents.sh: $PN"
cmds="${PN#*commands (}"; cmds="${cmds%%)*}"
assert_contains "$cmds" "sprint skills"
[[ ",$(tr -d ' ' <<< "$cmds")," != *",skills,"* ]] || fail "the Platforms line still lists a bare skills: ($cmds)"
(( $(printf '%s' "$PN" | wc -c) <= 479 )) || fail "the Platforms line grew past 479 bytes: $(printf '%s' "$PN" | wc -c)"
grep -qxF "$PN" "$ROOT/AGENTS.md" || fail "canon's AGENTS.md Platforms line differs from PLATFORMS_NOTE"

echo "sprint-passthrough: ok"
