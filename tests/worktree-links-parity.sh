#!/usr/bin/env bash
# worktree-links-parity (t-74d8) — the links a worktree needs to canon are made in two languages: Go (the Cockpit's
# worktree route and the daemon's session start, common.LinkWorktree, reached here through `canon-go link-worktree`) and
# bash (`skills.sh link-worktree`, which `tkt land` runs). The board and daemon must work without bash on Windows, so both
# stay; this test is what keeps them one rule. Each case runs the same starting state through both and requires the same
# links (.claude/skills, .agents/skills, .claude/agents) with the same targets, the same ignore file content (git's
# info/exclude in a linked worktree, .gitignore in a main checkout), a clean `git status` in a worktree, and the same
# files in a project-owned agents folder. t-12f8 fixed only the bash side and the Go side drifted: this fails on that.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

if ! command -v git >/dev/null 2>&1; then
  echo "worktree-links-parity: git absent — skipped"
  exit 0
fi

W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" CANON_HOME="$W/home/.canon" TMPDIR="$W/tmp"
mkdir -p "$HOME" "$TMPDIR"
GO_BIN="$(build_board "$W/bin")"

repo() {   # repo <dir>: a project with one commit and a .gitignore of its own
  mkdir -p "$1"; git -C "$1" init -q; git -C "$1" config user.email t@t; git -C "$1" config user.name t
  printf 'node_modules\n' > "$1/.gitignore"; echo x > "$1/f.txt"; git -C "$1" add -A; git -C "$1" commit -qm init
}
target() { [[ -L "$1" || -d "$1" ]] && (cd "$1" 2>/dev/null && pwd -P) || echo "-"; }
linked() { [[ "$(git -C "$1" rev-parse --path-format=absolute --git-dir)" != "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)" ]]; }
ignore_file() { local p; p="$(git -C "$1" rev-parse --git-path info/exclude)"; if linked "$1"; then case "$p" in /*) ;; *) p="$1/$p" ;; esac; echo "$p"; else echo "$1/.gitignore"; fi; }
state() {   # state <dir>: what a worktree link leaves behind, as text to compare
  local d="$1" rel
  for rel in .claude/skills .agents/skills .claude/agents; do printf '%s -> %s\n' "$rel" "$(target "$d/$rel")"; done
  printf -- '--- ignore\n'; cat "$(ignore_file "$d")" 2>/dev/null || true
  printf -- '--- .gitignore\n'; cat "$d/.gitignore" 2>/dev/null || true
  if [[ -d "$d/.claude/agents" && ! -L "$d/.claude/agents" ]]; then
    printf -- '--- agents folder\n'; (cd "$d/.claude/agents" && for f in *; do printf '%s %s\n' "$f" "$([[ -f "$f" ]] && shasum -a 256 < "$f" | cut -c1-12 || echo -)"; done)
  fi
  printf -- '--- index\n'; git -C "$d" ls-files -s -- .claude/skills .agents/skills
  printf -- '--- skill files\n'; skill_files "$d"
  linked "$d" && { printf -- '--- status\n'; git -C "$d" status --porcelain; }
  return 0
}
skill_files() {   # skill_files <dir>: every file (with its checksum) and link (with its target) in the two folders, never through a link
  (cd "$1" && for r in .claude/skills .agents/skills; do [[ -e "$r" || -L "$r" ]] || continue
    find "$r" \( -type f -o -type l \) -exec sh -c 'for f; do if [ -L "$f" ]; then printf "%s -> %s\n" "$f" "$(readlink "$f")"; else printf "%s %s\n" "$f" "$(cksum < "$f")"; fi; done' sh {} +; done) | LC_ALL=C sort
}
both() {   # both <name> <prep>: run prep on two fresh copies, link one with Go and one with bash, compare
  local name="$1" prep="$2" go bash
  for side in go bash; do
    repo "$W/$name-$side/main"
    "$prep" "$W/$name-$side"
  done
  SPRINT_CHECK_NO_BROWSER=1 "$GO_BIN" link-worktree "$ROOT" "$W/$name-go/dir" > "$W/$name-go.out"
  bash "$ROOT/tools/skills.sh" link-worktree "$W/$name-bash/dir" > "$W/$name-bash.out"
  go="$(state "$W/$name-go/dir" | sed "s#$W/$name-go#X#g")"
  bash="$(state "$W/$name-bash/dir" | sed "s#$W/$name-bash#X#g")"
  [[ "$go" == "$bash" ]] || fail "worktree-links-parity: $name: Go and skills.sh differ
--- Go
$go
--- skills.sh
$bash"
  [[ "$go" == *".claude/agents -> $(cd "$ROOT/agents" && pwd -P)"* || "$name" == own-agents || "$name" == planted-* ]] || fail "worktree-links-parity: $name: no .claude/agents link to canon's agents:
$go"
}

copy() {   # copy <folder> <name> [crlf]: an old committed copy of one of canon's skills: canon's frontmatter, not today's text
  mkdir -p "$1/$2/reference"
  printf -- '---\nname: %s\ndescription: old text\ncategory: dev\n---\nSTALE\n' "$2" > "$1/$2/SKILL.md"; echo stale > "$1/$2/reference/old.md"
  if [[ "${3:-}" == crlf ]]; then sed 's/$/\r/' "$1/$2/SKILL.md" > "$1/crlf.tmp"; mv "$1/crlf.tmp" "$1/$2/SKILL.md"; fi
}
own() {    # own <folder> <name>: a project's own skill
  mkdir -p "$1/$2"; printf -- '---\nname: %s\ndescription: mine\n---\nMINE\n' "$2" > "$1/$2/SKILL.md"; echo data > "$1/$2/data.txt"
}

fresh_worktree() { git -C "$1/main" worktree add -q -b w "$1/dir"; }
main_checkout() { ln -s main "$1/dir"; }
own_agents() {   # a worktree whose project owns its agents folder: canon adds only what is missing, keeps the user's file
  git -C "$1/main" worktree add -q -b w "$1/dir"
  mkdir -p "$1/dir/.claude/agents"; printf 'my own reviewer\n' > "$1/dir/.claude/agents/canon-reviewer.md"
}
stale_links() {  # a worktree whose links point at an old canon folder
  git -C "$1/main" worktree add -q -b w "$1/dir"
  mkdir -p "$1/old/agents" "$1/dir/.claude"; copy "$1/old" sprint; printf '<!-- canon:agent -->\n' > "$1/old/agents/canon-reviewer.md"
  ln -s "$1/old/agents" "$1/dir/.claude/agents"; ln -s "$1/old" "$1/dir/.claude/skills"
}

separate_gitdir() {   # a main checkout whose .git is a FILE (like a submodule): .gitignore, not git's exclude
  rm -rf "$1/main"; git init -q --separate-git-dir "$1/main.git" "$1/dir"
  git -C "$1/dir" config user.email t@t; git -C "$1/dir" config user.name t
  printf 'node_modules\n' > "$1/dir/.gitignore"; git -C "$1/dir" add -A; git -C "$1/dir" commit -qm init
}

both fresh-worktree fresh_worktree
both separate-gitdir separate_gitdir
grep -qx '/.claude/agents' "$W/separate-gitdir-go/dir/.gitignore" || fail "worktree-links-parity: a --separate-git-dir main checkout must get its ignore lines in .gitignore, not git's exclude"
both main-checkout main_checkout
both own-agents own_agents
both stale-links stale_links

# t-f5e4, prod path: `tkt land` (skills.sh link-worktree on a cloud PR's content) and the daemon's session start (Go) link a
# worktree whose content a branch controls. A symlink planted there must leave every outside file and folder untouched, in both
# languages. The victim is checked on each side: a green "Go and skills.sh agree" alone would pass if both wrote through it.
planted_agent_file() {   # an agent file symlinked to an outside file that holds the canon marker
  git -C "$1/main" worktree add -q -b w "$1/dir"; mkdir -p "$1/out" "$1/dir/.claude/agents"
  printf '<!-- canon:agent -->\nmine\n' > "$1/out/victim"; ln -s "$1/out/victim" "$1/dir/.claude/agents/canon-evaluator.md"
}
planted_dangling() {     # the same, to a path that does not exist
  git -C "$1/main" worktree add -q -b w "$1/dir"; mkdir -p "$1/out" "$1/dir/.claude/agents"
  ln -s "$1/out/new-file" "$1/dir/.claude/agents/canon-evaluator.md"
}
planted_claude_dir() {   # .claude is a link to an outside folder
  git -C "$1/main" worktree add -q -b w "$1/dir"; mkdir -p "$1/out"; echo keep > "$1/out/keep"; ln -s "$1/out" "$1/dir/.claude"
}
planted_agents_dir() {   # .agents is a link to an outside folder
  git -C "$1/main" worktree add -q -b w "$1/dir"; mkdir -p "$1/out"; echo keep > "$1/out/keep"; ln -s "$1/out" "$1/dir/.agents"
}
planted_gitignore() {    # a main checkout whose .gitignore is a link to an outside file
  mkdir -p "$1/out"; printf 'node_modules\n' > "$1/out/victim"; rm "$1/main/.gitignore"; ln -s "$1/out/victim" "$1/main/.gitignore"; ln -s main "$1/dir"
}
outside_untouched() {    # outside_untouched <case> <expected `ls -A out`> [<victim content>]: on both sides
  local name="$1" want="$2" content="${3-}" side
  for side in go bash; do
    [[ "$(ls -A "$W/$name-$side/out" | tr '\n' ' ')" == "$want" ]] || fail "worktree-links-parity: $name ($side): the outside folder changed: $(ls -A "$W/$name-$side/out" | tr '\n' ' ')"
    [[ -z "$content" ]] || [[ "$(cat "$W/$name-$side/out/victim")" == "$content" ]] || fail "worktree-links-parity: $name ($side): the outside file was written through the link"
  done
}
both planted-agent-file planted_agent_file
outside_untouched planted-agent-file "victim " "$(printf '<!-- canon:agent -->\nmine')"
both planted-dangling planted_dangling
outside_untouched planted-dangling ""
both planted-claude-dir planted_claude_dir
outside_untouched planted-claude-dir "keep "
both planted-agents-dir planted_agents_dir
outside_untouched planted-agents-dir "keep "
both planted-gitignore planted_gitignore
outside_untouched planted-gitignore "victim " "node_modules"

# ── t-d816: a project's own committed skills. Prod paths: the Cockpit's worktree route and the daemon's session start (Go), `tkt land`
# and the cloud setup (bash). Each case checks both sides on their own as well: two sides that lose the same file still agree. ──
commit_wt() { git -C "$1/main" add -f -A; git -C "$1/main" commit -qm skills; git -C "$1/main" worktree add -q -b w "$1/dir"; }
each() { local s; for s in go bash; do "$1" "$W/$2-$s" "$W/$2-$s.out" "$2 ($s)" "${@:3}"; done; }
no() { fail "worktree-links-parity: $*"; }
count_is() { [[ "$(grep -cF -- "$2" "$1" || true)" == "$3" ]] || no "$4: '$2' is not printed $3 time(s): $(cat "$1")"; }
# kept <case> <path>...: main's committed files under each path are tracked the same, unstaged and byte-identical in the worktree
kept_() {
  local d="$1" what="$3" p; shift 3
  for p in "$@"; do
    [[ -n "$(git -C "$d/main" ls-files -s -- "$p")" ]] || no "$what: fixture: $p is not committed"
    [[ "$(git -C "$d/dir" ls-files -s -- "$p")" == "$(git -C "$d/main" ls-files -s -- "$p")" ]] || no "$what: the index of $p changed"
    [[ -z "$(git -C "$d/dir" status --porcelain -- "$p")" ]] || no "$what: $p is changed: $(git -C "$d/dir" status --porcelain -- "$p")"
    diff -r "$d/main/$p" "$d/dir/$p" >/dev/null || no "$what: the files of $p changed"
  done
}
kept() { each kept_ "$@"; }
# next_commit <case> [<path>...]: a commit of an unrelated file lists that file and the given paths, nothing else
next_commit_() {
  local d="$1" what="$3" want; shift 3
  echo more >> "$d/dir/f.txt"; git -C "$d/dir" add f.txt; git -C "$d/dir" commit -qm next
  want="$(printf '%s\n' f.txt "$@" | LC_ALL=C sort)"
  [[ "$(git -C "$d/dir" show --name-only --format= HEAD | LC_ALL=C sort)" == "$want" ]] || no "$what: the next commit lists: $(git -C "$d/dir" show --name-status --format= HEAD)"
}
next_commit() { each next_commit_ "$@"; }
said_() { count_is "$2" "$4" "$5" "$3"; }
said() { each said_ "$@"; }
line_() { [[ "$(grep -F -- "$4" "$2")" == *"$5"* ]] || no "$3: no line with '$4' and '$5': $(cat "$2")"; }
line() { each line_ "$@"; }
canon_link_() { [[ "$(readlink "$1/dir/$4")" == "$ROOT/skills${5:+/$5}" ]] || no "$3: $4 is not the link to canon's skills${5:+/$5}"; }
canon_link() { each canon_link_ "$@"; }
both_dirs() { local f; for f in .claude/skills .agents/skills; do "$1" "$2/main/$f" "${@:3}"; done; }

own_skills() { both_dirs own "$1" mine; commit_wt "$1"; }                                        # C2, C3
both own-skills own_skills
kept own-skills .claude/skills/mine .agents/skills/mine
next_commit own-skills
merged_() { git -C "$1/main" merge -q w; [[ "$(git -C "$1/main" ls-tree -r HEAD -- .claude .agents)" == "$(git -C "$1/main" ls-tree -r ORIG_HEAD -- .claude .agents)" && -f "$1/main/.claude/skills/mine/data.txt" && -f "$1/main/.agents/skills/mine/data.txt" ]] || no "$3: the merge removed the project's skills from the main folder"; }
each merged_ own-skills

linked_sprint() {                                                                                # C4: the blissful-app shape
  local f; both_dirs own "$1" mine
  for f in .claude/skills .agents/skills; do mkdir -p "$1/main/$f/sprint"; ln -s "$ROOT/skills/sprint/SKILL.md" "$1/main/$f/sprint/SKILL.md"; done
  commit_wt "$1"
}
both linked-sprint linked_sprint
kept linked-sprint .claude/skills/mine .agents/skills/mine .claude/skills/sprint/SKILL.md .agents/skills/sprint/SKILL.md
said linked-sprint "left as is" 0
resolves_() { [[ -f "$1/dir/.claude/skills/sprint/reference/complete.md" && -f "$1/dir/.agents/skills/sprint/reference/complete.md" ]] || no "$3: sprint/reference/complete.md does not resolve"; }
each resolves_ linked-sprint
next_commit linked-sprint
each merged_ linked-sprint

mirror() { both_dirs copy "$1" sprint; both_dirs copy "$1" capture; commit_wt "$1"; }             # C5, C7
mirror_crlf() { both_dirs copy "$1" sprint crlf; both_dirs copy "$1" capture crlf; commit_wt "$1"; }
for c in mirror mirror_crlf; do
  both "$c" "$c"
  canon_link "$c" .claude/skills; canon_link "$c" .agents/skills
  untracked_() { [[ -z "$(git -C "$1/dir" ls-files -- .claude/skills .agents/skills)" ]] || no "$3: the mirror is still tracked"; }
  each untracked_ "$c"
  for f in .claude .agents; do for n in sprint capture; do said "$c" "$f/skills/$n" 1; line "$c" "$f/skills/$n" untracked; done; done
done

mirror_extra() {   # C5b: an ignored file in one copy, an untracked one in another
  both_dirs copy "$1" sprint; both_dirs copy "$1" capture; both_dirs copy "$1" wrapup; printf '*.log\n' >> "$1/main/.gitignore"; commit_wt "$1"
  echo keep > "$1/dir/.claude/skills/capture/run.log"; echo keep > "$1/dir/.agents/skills/sprint/notes.md"
}
both mirror-extra mirror_extra
extra_() { [[ "$(cat "$1/dir/.claude/skills/capture/run.log")" == keep && "$(cat "$1/dir/.agents/skills/sprint/notes.md")" == keep && -f "$1/dir/.claude/skills/capture/SKILL.md" && -f "$1/dir/.agents/skills/sprint/SKILL.md" ]] || no "$3: a copy with a file git does not track was changed"
  [[ -n "$(git -C "$1/dir" ls-files -- .claude/skills/capture)" && -n "$(git -C "$1/dir" ls-files -- .agents/skills/sprint)" ]] || no "$3: a kept copy was untracked"; }
each extra_ mirror-extra
line mirror-extra .claude/skills/capture "left as is"; line mirror-extra .agents/skills/sprint "left as is"
canon_link mirror-extra .claude/skills/wrapup wrapup; canon_link mirror-extra .claude/skills/sprint sprint

mirror_edited() { both_dirs copy "$1" sprint; both_dirs copy "$1" capture; commit_wt "$1"; echo mine >> "$1/dir/.claude/skills/capture/reference/old.md"; }
both mirror-edited mirror_edited   # an uncommitted edit is in no commit: git refuses the removal, and canon says so
edited_() { grep -qx mine "$1/dir/.claude/skills/capture/reference/old.md" || no "$3: an uncommitted edit was deleted"; }
each edited_ mirror-edited
line mirror-edited .claude/skills/capture "could not untrack"

mixed() { both_dirs copy "$1" sprint; both_dirs copy "$1" capture; both_dirs own "$1" mine; commit_wt "$1"; }   # C6
both mixed mixed
kept mixed .claude/skills/mine .agents/skills/mine
for f in .claude/skills .agents/skills; do for n in sprint capture; do canon_link mixed "$f/$n" "$n"; said mixed "$f/$n" 1; line mixed "$f/$n" untracked; done; done
reversible_() {   # git restore brings back every file that was tracked, on a copy so the case goes on
  cp -R "$1" "$1.undo"; git -C "$1.undo/main" worktree repair "$1.undo/dir" >/dev/null 2>&1
  git -C "$1.undo/dir" restore --staged --worktree .claude/skills .agents/skills
  diff -r "$1/main/.claude/skills" "$1.undo/dir/.claude/skills" && diff -r "$1/main/.agents/skills" "$1.undo/dir/.agents/skills" || no "$3: git restore does not bring the tracked files back"
}
each reversible_ mixed
again_() { local b; b="$(state "$1/dir")"; if [[ "$3" == *go* ]]; then SPRINT_CHECK_NO_BROWSER=1 "$GO_BIN" link-worktree "$ROOT" "$1/dir" >/dev/null; else bash "$ROOT/tools/skills.sh" link-worktree "$1/dir" >/dev/null; fi; [[ "$(state "$1/dir")" == "$b" ]] || no "$3: a second run changed something"; }
each again_ mixed
next_commit mixed .claude/skills/{capture,sprint}/{SKILL.md,reference/old.md} .agents/skills/{capture,sprint}/{SKILL.md,reference/old.md}

locked() { mixed "$1"; : > "$(git -C "$1/dir" rev-parse --path-format=absolute --git-dir)/index.lock"; }        # C7: git rm fails
both locked locked
locked_ok_() { rm "$(git -C "$1/dir" rev-parse --path-format=absolute --git-dir)/index.lock"; count_is "$2" "untracked" 0 "$3"; }
each locked_ok_ locked
kept locked .claude/skills .agents/skills
line locked .claude/skills/sprint "could not untrack"; line locked .agents/skills/capture "could not untrack"

same_name() {      # C8: a project's own skill with a canon name, and a skill canon has since retired
  both_dirs copy "$1" sprint; both_dirs own "$1" capture; both_dirs copy "$1" retired-skill
  local f; for f in .claude/skills .agents/skills; do copy "$1/main/$f" tmp; sed 's/^name: tmp/name: mine/' "$1/main/$f/tmp/SKILL.md" > "$1/main/$f/tmp/x"; mkdir "$1/main/$f/wrapup"; mv "$1/main/$f/tmp/x" "$1/main/$f/wrapup/SKILL.md"; rm -r "$1/main/$f/tmp"; done   # a category: line, another name:
  commit_wt "$1"
}
both same-name same_name
kept same-name .claude/skills/wrapup .agents/skills/wrapup .claude/skills/capture .agents/skills/capture .claude/skills/retired-skill .agents/skills/retired-skill
for f in .claude .agents; do line same-name "$f/skills/capture" "left as is"; line same-name "$f/skills/wrapup" "left as is"; line same-name "$f/skills/retired-skill" "left as is"; canon_link same-name "$f/skills/sprint" sprint; done
no_sprint() { both_dirs copy "$1" capture; commit_wt "$1"; }   # a copy with no canon sprint beside it is not shown to be canon's
both no-sprint no_sprint
kept no-sprint .claude/skills/capture .agents/skills/capture; line no-sprint .claude/skills/capture "left as is"

odd_names() {      # C9
  local n; both_dirs copy "$1" sprint; both_dirs own "$1" mine
  for n in 'two words' '*' '-r' $'new\nline' $'capture\nsprint' ':(top)x' 'spr*'; do both_dirs own "$1" "$n"; done; commit_wt "$1"
}
both odd-names odd_names
odd_() { local b a; b="$(git -C "$1/main" ls-files -s -- .claude/skills .agents/skills | grep -v 'skills/sprint/')"; a="$(git -C "$1/dir" ls-files -s -- .claude/skills .agents/skills)"
  [[ "$a" == "$b" && "$(wc -l <<<"$a")" -eq 32 ]] || no "$3: an odd name changed another entry's index: $a"
  rm -rf "$1/m" "$1/d"; cp -R "$1/main/.claude/skills" "$1/m"; cp -R "$1/dir/.claude/skills" "$1/d"; rm -rf "$1/m/sprint" "$1/d/sprint"; diff -r "$1/m" "$1/d" || no "$3: an odd name changed another entry's files"; }
each odd_ odd-names

outside_links() {  # C10: a folder, an entry and a SKILL.md that lead outside the project and canon
  mkdir -p "$1/out/skills/x" "$1/out/entry"; copy "$1/out" entry-src; copy "$1/out" wrapup; copy "$1/out" capture; echo keep > "$1/out/skills/x/f"; cp "$1/out/wrapup/SKILL.md" "$1/out/entry/SKILL.md"; cp "$1/out/capture/SKILL.md" "$1/out/one.md"   # valid copies but for being links: only the link checks keep them
  mkdir -p "$1/main/.claude/skills/capture" "$1/main/.agents"; copy "$1/main/.claude/skills" sprint
  ln -s ../../../out/entry "$1/main/.claude/skills/wrapup"; ln -s ../../../../out/one.md "$1/main/.claude/skills/capture/SKILL.md"; ln -s ../../out/skills "$1/main/.agents/skills"
  (cd "$1/out" && find . | sort; cat "$1/out/one.md" "$1/out/entry/SKILL.md" "$1/out/skills/x/f") > "$1/before"; commit_wt "$1"
}
both outside-links outside_links
out_() { [[ "$(cd "$1/out" && find . | sort; cat "$1/out/one.md" "$1/out/entry/SKILL.md" "$1/out/skills/x/f")" == "$(cat "$1/before")" ]] || no "$3: something outside changed"
  [[ -z "$(git -C "$1/dir" status --porcelain -- .claude/skills/wrapup .claude/skills/capture .agents/skills)" ]] || no "$3: a link that leads outside was changed"; }
each out_ outside-links
line outside-links .claude/skills/wrapup "left as is"; line outside-links .claude/skills/capture "left as is"; line outside-links .agents/skills "left as is"

folder_link() { own "$1/main/.claude/skills" mine; mkdir -p "$1/main/.agents"; ln -s ../.claude/skills "$1/main/.agents/skills"; commit_wt "$1"; }   # C10b
both folder-link folder_link
flink_() { [[ "$(readlink "$1/dir/.agents/skills")" == ../.claude/skills ]] || no "$3: the project's folder link was re-pointed"; [[ -z "$(git -C "$1/dir" status --porcelain)" ]] || no "$3: $(git -C "$1/dir" status --porcelain)"; }
each flink_ folder-link; line folder-link .agents/skills "left as is"; next_commit folder-link
folder_link_dangling() { mkdir -p "$1/main/.claude" "$1/main/.agents"; ln -s ../shared/none "$1/main/.agents/skills"; ln -s ../../gone/skills "$1/main/.claude/skills"; commit_wt "$1"; }
both folder-link-dangling folder_link_dangling   # inside the project: the project's; outside and gone: re-pointed as before
dang_() { [[ "$(readlink "$1/dir/.agents/skills")" == ../shared/none ]] || no "$3: a dangling link inside the project was re-pointed"; }
each dang_ folder-link-dangling; canon_link folder-link-dangling .claude/skills

restored() {       # the ticket's own workaround half done: git restore --staged brought the index back, the folder is still the link to canon
  mixed "$1"; own "$1/main/.claude/skills" wrapup; git -C "$1/main" add -f -A; git -C "$1/main" commit -qm more; git -C "$1/dir" merge -q main 2>/dev/null || git -C "$1/dir" merge -q "$(git -C "$1/main" rev-parse HEAD)"
  rm -rf "$1/dir/.claude/skills"; ln -s "$ROOT/skills" "$1/dir/.claude/skills"
}
both restored restored
rest_() { local p; for p in mine wrapup; do [[ "$(git -C "$1/dir" ls-files -s -- ".claude/skills/$p")" == "$(git -C "$1/main" ls-files -s -- ".claude/skills/$p")" ]] || no "$3: the project's $p was untracked behind the link"; done
  [[ -z "$(git -C "$1/dir" ls-files -- .claude/skills/sprint .claude/skills/capture)" ]] || no "$3: canon's copies behind the link are still tracked"; }
each rest_ restored

nested_repo() {    # break-it: a repository inside a copy; git lists its files as tracked and never mentions the .git
  both_dirs copy "$1" sprint; both_dirs copy "$1" capture; commit_wt "$1"; git -C "$1/dir/.claude/skills/capture" init -q
}
both nested-repo nested_repo
nested_() { [[ "$(git -C "$1/dir/.claude/skills/capture" rev-parse --git-dir)" == .git ]] || no "$3: a nested repository was damaged"; }
each nested_ nested-repo; line nested-repo .claude/skills/capture "left as is"

hidden_edit() {    # an edit git was told not to look at: status, git rm and ls-files --others all miss it
  both_dirs copy "$1" sprint; both_dirs copy "$1" capture; commit_wt "$1"
  git -C "$1/dir" update-index --assume-unchanged .claude/skills/capture/SKILL.md; echo mine >> "$1/dir/.claude/skills/capture/SKILL.md"
  git -C "$1/dir" update-index --skip-worktree .agents/skills/capture/SKILL.md; echo mine >> "$1/dir/.agents/skills/capture/SKILL.md"
}
both hidden-edit hidden_edit
hidden_() { local f; for f in .claude .agents; do grep -qx mine "$1/dir/$f/skills/capture/SKILL.md" || no "$3: a hidden edit in $f was deleted"; done; }
each hidden_ hidden-edit; line hidden-edit .claude/skills/capture "left as is"

slash() { git -C "$1/main" worktree add -q -b w "$1/dir"; mkdir -p "$1/dir/.claude"; ln -s "$ROOT/skills/" "$1/dir/.claude/skills"; }
both slash slash

replaced_link() {  # the project's own folder link is committed, but canon's link took its place on disk
  own "$1/main/.claude/skills" mine; mkdir -p "$1/main/.agents"; ln -s ../.claude/skills "$1/main/.agents/skills"; commit_wt "$1"
  rm "$1/dir/.agents/skills"; ln -s "$ROOT/skills" "$1/dir/.agents/skills"
}
both replaced-link replaced_link
rl_() { [[ -n "$(git -C "$1/dir" ls-files -- .agents/skills)" ]] || no "$3: the project's committed link was untracked"; }
each rl_ replaced-link; line replaced-link .agents/skills "left as is"

inner_install() {  # a canon install kept inside the project: its link is canon's, not the project's own
  copy "$1/main/vendor/skills" sprint; mkdir -p "$1/main/vendor/tools" "$1/main/.claude"; echo x > "$1/main/vendor/tools/skills.sh"; ln -s ../vendor/skills "$1/main/.claude/skills"; commit_wt "$1"
}
both inner-install inner_install; canon_link inner-install .claude/skills

# the versioned layout (<home>/current): a link to the place skills had before it is re-pointed, whatever is left there
V="$W/ver"; mkdir -p "$V/packages/v1" "$V/skills/leftover"; ln -s packages/v1 "$V/current"
git -C "$ROOT" ls-files -z -- tools skills agents standards VERSION ':(exclude)tools/canon-go' ':(exclude)tools/sprint-check-app' | (cd "$ROOT" && xargs -0 tar cf -) | tar xf - -C "$V/packages/v1"
for s in go bash; do repo "$W/ver-$s/main"; fresh_worktree "$W/ver-$s"; mkdir -p "$W/ver-$s/dir/.claude"; ln -s "$V/skills" "$W/ver-$s/dir/.claude/skills"; done
SPRINT_CHECK_NO_BROWSER=1 "$GO_BIN" link-worktree "$V/current" "$W/ver-go/dir" >/dev/null; bash "$V/current/tools/skills.sh" link-worktree "$W/ver-bash/dir" >/dev/null
repointed() { local t; t="$(readlink "$1")"; [[ "$t" == */current/skills && "$t" -ef "$V/current/skills" ]]; }  # either spelling of the home
for s in go bash; do repointed "$W/ver-$s/dir/.claude/skills" || no "older install ($s): the link stays at $(readlink "$W/ver-$s/dir/.claude/skills")"; done

# the same, with the home spelled through a symlink in the link and resolved for the linkers (what an unresolved macOS /var gives)
ln -s "$V" "$W/valias"; VP="$(cd -P "$V" && pwd -P)"
for s in go bash; do repo "$W/alias-$s/main"; fresh_worktree "$W/alias-$s"; mkdir -p "$W/alias-$s/dir/.claude"; ln -s "$W/valias/skills" "$W/alias-$s/dir/.claude/skills"; done
SPRINT_CHECK_NO_BROWSER=1 "$GO_BIN" link-worktree "$VP/current" "$W/alias-go/dir" >/dev/null; bash "$VP/current/tools/skills.sh" link-worktree "$W/alias-bash/dir" >/dev/null
for s in go bash; do repointed "$W/alias-$s/dir/.claude/skills" || no "older install through a symlink ($s): the link stays at $(readlink "$W/alias-$s/dir/.claude/skills")"; done

# the daemon passes Go its package's resolved path: a new link and a good one both name current, as bash's do
for s in go bash; do for c in new kept; do repo "$W/pkg-$s-$c/main"; fresh_worktree "$W/pkg-$s-$c"; done; mkdir -p "$W/pkg-$s-kept/dir/.claude"; ln -s "$V/current/skills" "$W/pkg-$s-kept/dir/.claude/skills"; done
for c in new kept; do SPRINT_CHECK_NO_BROWSER=1 "$GO_BIN" link-worktree "$VP/packages/v1" "$W/pkg-go-$c/dir" >/dev/null; bash "$VP/packages/v1/tools/skills.sh" link-worktree "$W/pkg-bash-$c/dir" >/dev/null
  for s in go bash; do repointed "$W/pkg-$s-$c/dir/.claude/skills" || no "package path, $c link ($s): the link is $(readlink "$W/pkg-$s-$c/dir/.claude/skills")"; done; done

two_worktrees() { mixed "$1"; git -C "$1/main" worktree add -q -b other "$1/other"; { git -C "$1/other" ls-files -s; skill_files "$1/other"; } > "$1/other.before"; }
both two-worktrees two_worktrees
other_() { [[ "$(git -C "$1/other" ls-files -s; skill_files "$1/other")" == "$(cat "$1/other.before")" ]] || no "$3: linking one worktree changed another"; }
each other_ two-worktrees

echo "worktree-links-parity: ok (Go and skills.sh link-worktree agree: fresh worktree, main checkout, a --separate-git-dir checkout, a project-owned agents folder, stale links; planted links leave the outside untouched; a project's own skills stay tracked and on disk, canon's copies become links)"
