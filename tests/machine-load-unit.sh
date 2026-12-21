#!/usr/bin/env bash
# machine-load-unit (t-5989) — tests/machine-load.sh's machine_load: the line it records, the WARNING on a busy machine (load over the
# CPU count, or another test run going), that a process above or below the caller, or one that only names a script, is not "another run",
# and that it never fails the caller. pgrep, ps and nproc are stubs on PATH, except in the live case; the load average comes from a fixture file.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"
t="${TMPDIR:-/tmp}"; WORK="$(mktemp -d "${t%/}/machine-load-unit.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
printf '#!/bin/sh\necho 4\n' > "$WORK/bin/nproc"
# pgrep -f PATTERN: applies the pattern to a table of "PID command line"
cat > "$WORK/bin/pgrep" <<EOF
#!/bin/sh
[ "\$1" = -f ] || exit 2
while read -r pid cmd; do if printf '%s\n' "\$cmd" | grep -E -- "\$2" >/dev/null; then echo "\$pid"; fi; done < "$WORK/pgrep.out"
EOF
printf '#!/bin/sh\n# ps -o ppid= -p PID: look PID up in the parent map\nawk -v p="$4" '"'"'$1 == p {print $2}'"'"' "%s/ppid.map"\n' "$WORK" > "$WORK/bin/ps"
printf '#!/bin/sh\ncase "$2" in vm.loadavg) echo "{ 7.25 2.00 1.00 }" ;; hw.ncpu) echo 6 ;; esac\n' > "$WORK/bin/sysctl"   # the macOS path
chmod +x "$WORK/bin/"*
export ML_LOADAVG_FILE="$WORK/loadavg"
run() {   # run <load> <"pid command line"...>: machine_load as the runner calls it (own pid 100); a bare pid runs the board spec; sets out and rc
  echo "$1 1.0 1.0 1/100 999" > "$WORK/loadavg"; shift
  : > "$WORK/pgrep.out"
  local a; for a in "$@"; do case "$a" in *' '*) ;; *) a="$a bash tests/run-board-spec.sh" ;; esac; printf '%s\n' "$a" >> "$WORK/pgrep.out"; done
  set +e
  out="$(PATH="$WORK/bin:$PATH" bash -c 'source "$1/tests/machine-load.sh"; machine_load start "$2" 100' _ "$ROOT" "$WORK/record.txt" 2>&1)"; rc=$?
  set -e
}
printf '100 90\n90 1\n200 100\n300 200\n4242 1\n1 0\n' > "$WORK/ppid.map"   # 90 is the runner's parent, 200 its child, 300 its grandchild; 4242 is someone else's run

run 1.0
assert_eq 0 "$rc"; assert_eq "machine-load: start: load 1.0 on 4 CPUs; other test runs: none" "$out"
assert_eq "$out" "$(cat "$WORK/record.txt")"
run 1.0 200 300
assert_eq "machine-load: start: load 1.0 on 4 CPUs; other test runs: none" "$out"   # its own descendants are not another run
run 1.0 "90 bash scripts/test.sh"
assert_eq "machine-load: start: load 1.0 on 4 CPUs; other test runs: none" "$out"   # t-77b4: nor is an ancestor, even one that executes a script
run 9.5
assert_eq 0 "$rc"; assert_contains "$out" "load 9.5 on 4 CPUs"; assert_contains "$out" "machine-load: WARNING: the machine is busy (load 9.5/4)"
run 4.0
[[ "$out" != *WARNING* ]] || fail "machine-load: a load equal to the CPU count is not busy: $out"
run 1.0 200 4242
assert_eq 0 "$rc"; assert_contains "$out" "other test runs: 4242"; assert_contains "$out" "WARNING: the machine is busy (other runs: 4242; load 1.0/4)"
assert_eq 6 "$(grep -c '^machine-load: start:' "$WORK/record.txt")"   # every call appends its line to the record
assert_eq 2 "$(grep -c '^machine-load: WARNING:' "$WORK/record.txt")"   # and the warnings with it
# t-77b4: only a process that executes a script is a run; one whose arguments name it is not
while IFS= read -r cmd; do
  run 1.0 "4242 $cmd"; assert_contains "$out" "other test runs: 4242"
done <<'EOF'
bash tests/run-board-spec.sh --runs 1
/bin/bash /x/canon/scripts/test.sh
/x/canon/tests/run-board-spec.sh
zsh scripts/test.sh
bash -x scripts/test.sh
bash --norc scripts/test.sh
bash -eu -o pipefail tests/run-board-spec.sh
bash -euo pipefail scripts/test.sh
sh scripts/test.sh
EOF
while IFS= read -r cmd; do
  run 1.0 "4242 $cmd"; assert_eq "machine-load: start: load 1.0 on 4 CPUs; other test runs: none" "$out"
done <<'EOF'
bash -c tests/run-board-spec.sh 2>&1 | tail
/bin/zsh -c cd /x && tests/run-board-spec.sh | tail
/bin/zsh -lc tests/run-board-spec.sh
bash --norc -c tests/run-board-spec.sh
vim tests/run-board-spec.sh
bash tools/evidence.sh stamp t-1 x -- tests/run-board-spec.sh
bash mytests/run-board-spec.sh
EOF

# t-77b4, live (real pgrep and ps): a wrapper whose forked subshell carries the script's name, and a second run from the same wrapper.
# Asserts only on the PIDs started here: other real runs may be on this machine.
mkdir -p "$WORK/live/tests" "$WORK/live/other/tests"
printf '#!/usr/bin/env bash\nsource "$ML_LIB"\necho "others=$(_ml_others "$$") "\n' > "$WORK/live/tests/run-board-spec.sh"
printf '#!/usr/bin/env bash\necho $$ > second.pid\nfor _ in $(seq 300); do [ -e stop ] && exit 0; sleep 0.1; done\n' > "$WORK/live/other/tests/run-board-spec.sh"
chmod +x "$WORK/live/tests/run-board-spec.sh" "$WORK/live/other/tests/run-board-spec.sh"
live="$(cd "$WORK/live" && ML_LIB="$ROOT/tests/machine-load.sh" bash -c 'other/tests/run-board-spec.sh & for _ in $(seq 100); do [ -s second.pid ] && break; sleep 0.1; done
  tests/run-board-spec.sh | { echo "fork=$(exec sh -c "echo \$PPID")"; cat; }; touch stop; wait')"
fork="$(printf '%s\n' "$live" | sed -n 's/^fork=//p')"; others="$(printf '%s\n' "$live" | sed -n 's/^others=//p')"; second="$(cat "$WORK/live/second.pid")"
[[ -n "$fork" && -n "$second" ]] || fail "machine-load live case: a process did not start: $live"
assert_contains " $others" " $second "
[[ " $others" != *" $fork "* ]] || fail "machine-load: the wrapper's forked subshell ($fork) counts as another run:$others"

# macOS: no load file, no working nproc: the load comes from sysctl vm.loadavg and the CPU count from hw.ncpu
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/nproc"; printf '\n' > "$WORK/pgrep.out"   # an nproc that fails, as when it is missing
set +e
out="$(ML_LOADAVG_FILE="$WORK/none" PATH="$WORK/bin:/usr/bin:/bin" bash -c 'source "$1/tests/machine-load.sh"; machine_load start /dev/null 100' _ "$ROOT" 2>&1)"
set -e
assert_contains "$out" "machine-load: start: load 7.25 on 6 CPUs; other test runs: none"; assert_contains "$out" "WARNING: the machine is busy (load 7.25/6)"

# neither nproc nor sysctl answers: the CPU count falls back to 1, never an empty number
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/sysctl"; echo "0.5 1 1 1/1 1" > "$WORK/loadavg"
out="$(ML_LOADAVG_FILE="$WORK/loadavg" PATH="$WORK/bin:/usr/bin:/bin" bash -c 'source "$1/tests/machine-load.sh"; machine_load start /dev/null 100' _ "$ROOT" 2>&1)"
assert_eq "machine-load: start: load 0.5 on 1 CPUs; other test runs: none" "$out"

# t-8627: machine_wait_quiet: a run does not start on a busy machine. sleep is a stub that counts, and can calm the load after N waits.
printf '#!/bin/sh\necho 4\n' > "$WORK/bin/nproc"; : > "$WORK/pgrep.out"
printf '#!/bin/sh\nn=$(cat "%s/slept" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "%s/slept"\n[ "$n" -ge "$(cat "%s/calm-after")" ] && echo "1.0 1 1 1/1 1" > "%s/loadavg"\nexit 0\n' "$WORK" "$WORK" "$WORK" "$WORK" > "$WORK/bin/sleep"
chmod +x "$WORK/bin/sleep"
wait_quiet() {   # wait_quiet <load> <calm-after sleeps> <max secs>: sets out and rc
  echo "$1 1 1 1/1 1" > "$WORK/loadavg"; echo "$2" > "$WORK/calm-after"; rm -f "$WORK/slept" "$WORK/wait.txt"
  set +e
  out="$(ML_WAIT_POLL=15 ML_WAIT_MAX="$3" PATH="$WORK/bin:$PATH" bash -c 'source "$1/tests/machine-load.sh"; machine_wait_quiet "$2" 100' _ "$ROOT" "$WORK/wait.txt" 2>&1)"; rc=$?
  set -e
}
wait_quiet 1.0 99 60
assert_eq 0 "$rc"; assert_eq "" "$out"; [[ ! -e "$WORK/slept" ]] || fail "machine_wait_quiet slept on a calm machine"
wait_quiet 9.0 2 60   # busy, calm after two waits: waits, then starts
assert_eq 0 "$rc"; assert_eq 2 "$(cat "$WORK/slept")"
assert_contains "$out" "busy (load 9.0/4): waiting up to 60s"; assert_contains "$out" "quiet after 30s"
assert_eq "$out" "$(cat "$WORK/wait.txt")"   # what it says is also recorded
wait_quiet 9.0 99 45   # busy throughout: gives up after the maximum and says so
assert_eq 1 "$rc"; assert_eq 3 "$(cat "$WORK/slept")"; assert_contains "$out" "still busy after 45s (load 9.0/4); not starting"
echo "PASS: machine-load-unit"
