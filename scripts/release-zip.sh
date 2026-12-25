#!/usr/bin/env bash
# release-zip.sh — build a release's zip and print its manifest line (t-34f1).
#   scripts/release-zip.sh <vX.Y.Z> <output-folder>
# Writes <output-folder>/canon-X.Y.Z.zip from the tag's COMMITTED tree (top folder canon-X.Y.Z/; working-tree changes never enter it),
# and prints one line, `<tag> <zip sha256> <tag commit sha>`, which is what getcanon.dev/releases.txt carries. The zip is a release asset
# because GitHub's own archive zips are not byte-stable. `git archive` output is normally reproducible, but the hash that counts is the uploaded file's: a rebuild with a different git may differ, so publish the line the rebuild prints.
# scripts/release.sh calls this and attaches the zip; docs/releasing.md has the whole pipeline.
set -euo pipefail

REPO_ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
die() { echo "release-zip: $*" >&2; exit 1; }

tag="${1-}"; out="${2-}"
re='^v[0-9]+\.[0-9]+\.[0-9]+$'
[[ "$tag" =~ $re ]] || die "tag must look like v0.3.0 (got '$tag')"
[ -n "$out" ] && [ -d "$out" ] || die "output folder '$out' does not exist"
version="${tag#v}"

commit="$(git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null)" || die "tag $tag does not exist here"

if command -v sha256sum >/dev/null 2>&1; then sha() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
else die "no sha256sum or shasum on this machine"; fi

# What an end user's zip leaves out (t-3954): nothing in the install reads these. Git installs (a clone) keep everything. One list, here.
# A new top-level folder ships unless it is named here; docs/releasing.md says why each of these is safe, and tests/release-zip-slim.sh
# fails if a file the install reads falls under this list.
#   tests/                    canon's own tests (the many tests/ mentions in tools/ are about the USER's project)
#   meta/                     README screenshots and GIFs, EXCEPT the images the board's product tour shows (keep_shots below)
#   tools/canon-go/{cmd,internal}   the Go source: a zip install picks its prebuilt binary from the release manifest, never the source;
#                                   go.mod and go.sum stay (tools/cloud-env.sh reads the pinned toolchain from go.mod)
#   tools/vendored.tsv, tools/sprint-check-app/CLAUDE.md   read only by canon's own CI (check-vendored) and its developers (t-7299)
#   scripts/changelog-release.sh, changelog.d   the maintainer's release-commit step and its pending entries (t-5ed4); no install reads them
#   tools/canon-go/.gosec-excludes   canon's own CI lint (t-9a2b); tools/go-checks.sh ships (pre-gate runs it)
#   desktop/                  the desktop app's source (t-2453), its own Go module, built by its developers; no install reads it
#   bench/                    canon's own cost benchmarks (t-e85f), run by its developers from a clone; no install reads them
#   (t-8ce6: each checked for readers; every one below reads the PROJECT's copy or canon's git checkout, never the install)
#   LEARNINGS.md, LEARNINGS-archive.md   canon's own lessons; the Logbook, tkt, sprint and evidence.sh read the project's root
#   CHANGELOG.md              canon's release notes (285 KB, t-0fd8): pre-gate-check diffs the sprint's own git checkout and dead-code-scan only
#                             skips the name; the docs point at the GitHub release notes, which carry the same entries
#   PRs, samples              the canon-skills PR log (pr-review, run in canon's repo) and copy-me samples canon never runs
#   .github                   canon's own CI workflows (the board's CI-gate button copies its own template, never a .github file)
#   .npmignore, .git-blame-ignore-revs   repo dotfiles (promotedreport.go reads the project's .git-blame-ignore-revs)
#   docs/canon-subagents.md, docs/strict-agent-route.md   contributor research no tool, skill or doc links
#   docs/releasing.md         the maintainer's release steps (t-d816), like the scripts it describes; promotedreport.go reads the project's copy
#   scripts/{release,release-daemon,release-zip,integrity-list,check-binaries-released,check-release-live,check-vendored}.sh   the
#       maintainer's release steps (tkt push-main runs the checkout's copy); scripts/{test,test-hermetic,render-slides,workshop-install}.sh
#       canon's own runners (sprint and covering-suites run the PROJECT's scripts/test.sh); scripts/build-zip.sh only a .git clone's
#       post-commit hook runs; scripts/code-stats.sh a report run by hand, named by no tool, skill or doc (t-a88d). scripts/install-hooks.sh, gen-cmd-wrapper.sh and pre-commit-hook-template.sh ship: the install runs or names them.
# SLIM_EXCLUDE stays ONE line: scripts/integrity-list.sh reads it with a one-line pattern.
SLIM_EXCLUDE=(tests bench desktop tools/canon-go/cmd tools/canon-go/internal tools/canon-go/.gosec-excludes .github tools/vendored.tsv tools/sprint-check-app/CLAUDE.md docs/research-path-and-rule-standards.md scripts/changelog-release.sh changelog.d CHANGELOG.md LEARNINGS.md LEARNINGS-archive.md PRs samples .npmignore .git-blame-ignore-revs docs/canon-subagents.md docs/strict-agent-route.md docs/releasing.md scripts/release.sh scripts/release-daemon.sh scripts/release-zip.sh scripts/integrity-list.sh scripts/check-binaries-released.sh scripts/check-release-live.sh scripts/check-vendored.sh scripts/test.sh scripts/test-hermetic.sh scripts/render-slides.sh scripts/workshop-install.sh scripts/build-zip.sh scripts/code-stats.sh)
tag_ref="refs/tags/$tag"
keep_shots=""   # the screenshots the board's page names, read from the same tag so the list cannot drift from app.html
if git -C "$REPO_ROOT" cat-file -e "$tag_ref:tools/sprint-check-app/app.html" 2>/dev/null; then
  keep_shots="$(git -C "$REPO_ROOT" show "$tag_ref:tools/sprint-check-app/app.html" | grep -o 'src="/meta/screenshots/[A-Za-z0-9_.-]*"' | sed 's#.*/##; s#"$##' | sort -u || true)"
fi
exclude=()
for p in "${SLIM_EXCLUDE[@]}"; do exclude+=(":(exclude)$p"); done
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in *[!A-Za-z0-9._/@+-]*) die "a path under meta/ has a character the slim list cannot name: $f" ;; esac
  base="${f##*/}"
  if [ "${f%/*}" = "meta/screenshots" ]; then case $'\n'"$keep_shots"$'\n' in *$'\n'"$base"$'\n'*) continue ;; esac; fi
  exclude+=(":(exclude)$f")
done < <(git -C "$REPO_ROOT" ls-tree -r --name-only "$tag_ref" -- meta 2>/dev/null)
# t-11b2: canon's own skill-eval records (each close appends to them) are grading history, never read by an install; evals.json stays
while IFS= read -r f; do
  case "$f" in skills/*/evals/history.jsonl|skills/*/skill-eval-result.md) exclude+=(":(exclude)$f") ;; esac
done < <(git -C "$REPO_ROOT" ls-tree -r --name-only "$tag_ref" -- skills 2>/dev/null)

zip="$out/canon-$version.zip"
git -C "$REPO_ROOT" archive --format=zip --prefix="canon-$version/" -o "$zip" "$tag_ref" -- . "${exclude[@]}" || { rm -f "$zip"; die "git archive failed for $tag"; }
printf '%s %s %s\n' "$tag" "$(sha "$zip")" "$commit"
