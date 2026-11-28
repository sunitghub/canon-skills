# Code stats: lines of code per language per project.
# Usage: Scripts/code-stats.sh [--all] [--md] [--root DIR]...
#   --all       include generated code (EF Migrations, *.Designer.cs, *.d.ts) in totals
#   --md        markdown output
#   --root DIR  repo-relative dir to scan; repeatable (default: Code Scripts)
# Languages (edit the table in rows() to add more): C#, TypeScript, CSS, Shell, SQL, Go.
# Counts git-tracked files only; skips wwwroot/coverage/node_modules/dist output.
# "Code" = non-blank lines that are not comment-only (// # -- or block comments).
# Project = first dir under Code/ (e.g. Certificates.UI); otherwise first dir (e.g. Scripts).
set -euo pipefail

INCLUDE_GEN=0; MD=0; ROOTS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) INCLUDE_GEN=1 ;;
    --md)  MD=1 ;;
    --root) [ $# -ge 2 ] || { echo "--root needs a dir" >&2; exit 1; }; ROOTS="$ROOTS $2"; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done
[ -n "$ROOTS" ] || ROOTS="Code Scripts"

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

# Emit "project|lang|kind|code|files" rows. One awk process for all files
# (forking per file is very slow under Git Bash). POSIX awk only: works with
# macOS awk, gawk and mawk.
rows() {
  # shellcheck disable=SC2086
  git -c core.quotepath=false ls-files -- $ROOTS |
  awk '
    BEGIN {
      # ext -> language; language -> line-comment regex and block-comment flag
      ext["cs"]="C#"; ext["ts"]="TypeScript"; ext["tsx"]="TypeScript"; ext["css"]="CSS"
      ext["sh"]="Shell"; ext["sql"]="SQL"; ext["go"]="Go"
      lc["C#"]="//"; lc["TypeScript"]="//"; lc["Go"]="//"; lc["Shell"]="#"; lc["SQL"]="--"; lc["CSS"]=""
      bc["C#"]=1; bc["TypeScript"]=1; bc["Go"]=1; bc["SQL"]=1; bc["CSS"]=1; bc["Shell"]=0
    }
    { f=$0; sub(/\r$/, "", f)
      if (f ~ /\/(wwwroot|coverage|node_modules|dist)\//) next
      e=f; if (e !~ /\.[A-Za-z0-9]+$/) next; sub(/.*\./, "", e)
      if (!(e in ext)) next
      lang=ext[e]
      proj=f; sub(/^Code\//, "", proj)
      if (proj !~ /\//) proj="(root)"; else sub(/\/.*/, "", proj)
      if (f ~ /\/Migrations\// || f ~ /\.Designer\.cs$/ || f ~ /\.g\.cs$/ || f ~ /\.d\.ts$/ || f ~ /\.min\./) kind="generated"
      else if (proj ~ /Tests$/ || proj ~ /TestApp$/ || f ~ /_test\.go$/) kind="tests"
      else kind="source"
      pre=lc[lang]; blk=bc[lang]
      c=0; inb=0
      while ((getline line < f) > 0) {
        sub(/\r$/, "", line)
        if (inb) { if (index(line, "*/")) { inb=0; sub(/.*\*\//, "", line) } else continue }
        if (line ~ /^[ \t]*$/) continue
        t=line; sub(/^[ \t]+/, "", t)
        if (pre != "" && substr(t, 1, length(pre)) == pre) continue
        if (blk && substr(t, 1, 2) == "/*") { if (!index(substr(t, 3), "*/")) inb=1; continue }
        c++
      }
      close(f)
      print proj "|" lang "|" kind "|" c "|1" }'
}

DATA="$(rows | LC_ALL=C sort -t"|" -k1,1 -k2,2)"

report() {
  echo "$DATA" | awk -F'|' -v gen="$INCLUDE_GEN" -v md="$MD" '
    { if ($3=="generated" && !gen) { gcode[$2]+=$4; gfiles[$2]+=$5; next }
      key=$1 SUBSEP $2; code[key]+=$4; files[key]+=$5; kind[key]=$3
      if (!($1 in projs)) { projs[$1]=1; P[++n]=$1 } tot[$2]+=$4; totf[$2]+=$5; langs[$2]=1
      if ($3=="tests") tt[$2]+=$4; else ts[$2]+=$4
      if (!seen[$1 SUBSEP $2]++) nsub[$2]++ }
    END {
      nl=6; L[1]="C#"; L[2]="TypeScript"; L[3]="CSS"; L[4]="Shell"; L[5]="SQL"; L[6]="Go"
      if (md) { print "| Project | Kind | Lang | Files | Code lines |"; print "|---|---|---|---:|---:|" }
      else printf "%-34s %-7s %-11s %6s %10s\n", "Project", "Kind", "Lang", "Files", "Code lines"
      for (i=1;i<=n;i++) for (li=1;li<=nl;li++) { l=L[li]; k=P[i] SUBSEP l; if (k in code) {
        if (md) printf "| %s | %s | %s | %d | %d |\n", P[i], kind[k], l, files[k], code[k]
        else printf "%-34s %-7s %-11s %6d %10d\n", P[i], kind[k], l, files[k], code[k] } }
      print ""
      for (li=1;li<=nl;li++) { l=L[li]; if (!(l in langs)) continue
        s = sprintf("%-10s %7d lines  %5d files  %3d projects", l, tot[l], totf[l], nsub[l])
        print (md ? "- **" s "**" : s) }
      all=0; for (l in langs) all+=tot[l]; s = sprintf("%-10s %7d lines", "TOTAL", all); print (md ? "- **" s "**" : s)
      if (!gen) for (l in gcode) print "(excluded generated " l ": " gcode[l] " lines in " gfiles[l] " files; use --all to include)"
    }'
}

echo "Code stats for $REPO  [${ROOTS# }]  ($(date +%F))"
echo
report
