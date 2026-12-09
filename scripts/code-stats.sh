# Code stats: lines of code per language per project.
# Usage: scripts/code-stats.sh [--all] [--md] [--root DIR]...
#   --all       include generated code (EF Migrations, *.Designer.cs, *.d.ts, *.min.*) in totals
#   --md        markdown output
#   --root DIR  repo-relative dir to scan; repeatable (default: the whole repo)
# Languages (add a row to LANGS below): C#, TypeScript, JavaScript, Python, Go, CSS, Shell, Batch, SQL.
# Counts git-tracked files only; skips wwwroot/coverage/node_modules/dist output.
# "Code" = non-blank lines that are not comment-only (// # -- or block comments).
# Python docstrings count as code.
# Project = first dir under Code/ (e.g. Certificates.UI); otherwise first dir (e.g. scripts).
# Kind = tests for a test project or dir (tests/, __tests__/) or a test file name
# (_test.go, _test.py, test_*.py, *.test.*, *.spec.*).
set -euo pipefail

# One language per ";" entry: name, extensions (comma-separated), line-comment
# prefixes (comma-separated, matched ignoring case, "-" for none; a word such as
# rem must end there), 1 if it has /* */ block comments. Report order follows it.
LANGS='C# cs // 1; TypeScript ts,tsx // 1; JavaScript js,mjs,cjs,jsx // 1; Python py # 0; Go go // 1; CSS css - 1; Shell sh # 0; Batch cmd,bat ::,rem,@rem 0; SQL sql -- 1'

INCLUDE_GEN=0; MD=0; ROOTS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) INCLUDE_GEN=1 ;;
    --md)  MD=1 ;;
    --root) [ $# -ge 2 ] || { echo "--root needs a dir" >&2; exit 1; }; ROOTS="$ROOTS $2"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done
[ -n "$ROOTS" ] || ROOTS="."

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

# Emit "project|lang|kind|code|files" rows. One awk process for all files
# (forking per file is very slow under Git Bash). POSIX awk only: works with
# macOS awk, gawk and mawk.
rows() {
  # shellcheck disable=SC2086
  git -c core.quotepath=false ls-files -- $ROOTS |
  awk -v langdef="$LANGS" '
    BEGIN {
      # ext -> language; language -> line-comment prefix and block-comment flag
      n=split(langdef, A, ";")
      for (i=1;i<=n;i++) { split(A[i], F, " "); m=split(F[2], E, ",")
        for (j=1;j<=m;j++) ext[E[j]]=F[1]
        lc[F[1]]=(F[3]=="-" ? "" : F[3]); bc[F[1]]=F[4]+0 }
    }
    { f=$0; sub(/\r$/, "", f)
      if (f ~ /(^|\/)(wwwroot|coverage|node_modules|dist)\//) next
      e=f; if (e !~ /\.[A-Za-z0-9]+$/) next; sub(/.*\./, "", e)
      if (!(e in ext)) next
      lang=ext[e]
      proj=f; sub(/^Code\//, "", proj)
      if (proj !~ /\//) proj="(root)"; else sub(/\/.*/, "", proj)
      if (f ~ /\/Migrations\// || f ~ /\.Designer\.cs$/ || f ~ /\.g\.cs$/ || f ~ /\.d\.ts$/ || f ~ /\.min\./) kind="generated"
      else if (proj ~ /Tests$/ || proj ~ /TestApp$/ || f ~ /(^|\/)(tests?|__tests__)\// || f ~ /_test\.(go|py)$/ || f ~ /(^|\/)test_[^\/]*\.py$/ || f ~ /\.(test|spec)\.[a-z]+$/) kind="tests"
      else kind="source"
      pre=lc[lang]; blk=bc[lang]
      c=0; inb=0
      while ((getline line < f) > 0) {
        sub(/\r$/, "", line)
        if (inb) { if (index(line, "*/")) { inb=0; sub(/.*\*\//, "", line) } else continue }
        if (line ~ /^[ \t]*$/) continue
        t=line; sub(/^[ \t]+/, "", t)
        np=split(pre, PR, ","); skip=0; low=tolower(t)
        for (pi=1;pi<=np;pi++) { pl=length(PR[pi])
          if (substr(low, 1, pl) == PR[pi] && !(PR[pi] ~ /[a-z]$/ && substr(low, pl+1, 1) ~ /[a-z0-9_]/)) { skip=1; break } }
        if (skip) continue
        if (blk && substr(t, 1, 2) == "/*") { if (!index(substr(t, 3), "*/")) inb=1; continue }
        c++
      }
      close(f)
      print proj "|" lang "|" kind "|" c "|1" }'
}

DATA="$(rows | LC_ALL=C sort -t"|" -k1,1 -k2,2)"

report() {
  echo "$DATA" | awk -F'|' -v gen="$INCLUDE_GEN" -v md="$MD" -v langdef="$LANGS" '
    { if ($3=="generated" && !gen) { gcode[$2]+=$4; gfiles[$2]+=$5; next }
      key=$1 SUBSEP $3 SUBSEP $2; code[key]+=$4; files[key]+=$5
      if (!($1 in projs)) { projs[$1]=1; P[++n]=$1 } tot[$2]+=$4; totf[$2]+=$5; langs[$2]=1
      kc[$3]+=$4; kf[$3]+=$5
      if (!seen[$1 SUBSEP $2]++) nsub[$2]++ }
    END {
      nl=split(langdef, A, ";"); for (i=1;i<=nl;i++) { split(A[i], F, " "); L[i]=F[1] }
      K[1]="source"; K[2]="tests"; K[3]="generated"
      if (md) { print "| Project | Kind | Lang | Files | Code lines |"; print "|---|---|---|---:|---:|" }
      else printf "%-34s %-9s %-11s %6s %10s\n", "Project", "Kind", "Lang", "Files", "Code lines"
      for (i=1;i<=n;i++) for (ki=1;ki<=3;ki++) for (li=1;li<=nl;li++) { l=L[li]; k=P[i] SUBSEP K[ki] SUBSEP l; if (k in code) {
        if (md) printf "| %s | %s | %s | %d | %d |\n", P[i], K[ki], l, files[k], code[k]
        else printf "%-34s %-9s %-11s %6d %10d\n", P[i], K[ki], l, files[k], code[k] } }
      print ""; print (md ? "**Sub-totals by language**" : "Sub-totals by language"); if (md) print ""
      for (li=1;li<=nl;li++) { l=L[li]; if (!(l in langs)) continue
        s = sprintf("%-10s %7d lines  %5d files  %3d projects", l, tot[l], totf[l], nsub[l])
        print (md ? "- " s : "  " s); all+=tot[l]; allf+=totf[l] }
      print ""; print (md ? "**Sub-totals by kind**" : "Sub-totals by kind"); if (md) print ""
      for (ki=1;ki<=3;ki++) { if (!(K[ki] in kc)) continue
        s = sprintf("%-10s %7d lines  %5d files", K[ki], kc[K[ki]], kf[K[ki]])
        print (md ? "- " s : "  " s) }
      print ""; s = sprintf("%-10s %7d lines  %5d files  %3d projects", "TOTAL", all, allf, n)
      print (md ? "**" s "**" : s)
      if (!gen) for (l in gcode) print "(excluded generated " l ": " gcode[l] " lines in " gfiles[l] " files; use --all to include)"
    }'
}

LABEL="${ROOTS# }"; [ "$LABEL" != "." ] || LABEL="whole repo"
echo "Code stats for $REPO  [$LABEL]  ($(date +%F))"
echo
report
