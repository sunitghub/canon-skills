#!/usr/bin/env bash
# sprint-pipeline-tier (t-90c6) — a project with no switch of its own runs the person's Model tier, and `sprint` asks the board for that tier
# once per command, not once per pipeline read:
#   - `sprint approve` on an untouched project pins the pipeline of the tier the board named (economy: code-simplifier off), the same digest
#     `tools/pipeline.sh resolve` gives under that tier, with exactly one `user-tier` call;
#   - `sprint pre-gate-check`, `sprint complete`, `sprint continue` and `sprint next` each ask at most once; a CANON_USER_TIER already in the
#     environment (a caller that asked) asks none; an older board without `user-tier` is economy with no call.
# Protects `sprint approve`'s pin and `sprint complete`'s pipeline gate, which read the pipeline many times per command (t-90c6, tools/sprint
# _export_user_tier), and the one program start each command may add on Windows.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
use_fresh_board "$(mktemp -d)"
REAL="$SPRINT_CHECK_BIN"
DIRS=()
cleanup() { local d; for d in ${DIRS[@]+"${DIRS[@]}"}; do rm -rf "$d"; done; }
trap cleanup EXIT
unset CANON_USER_TIER

WORK="$(mktemp -d)"; DIRS+=("$WORK"); CALLS="$WORK/calls"
# the board that answers user-tier (and logs each ask) and hands every other word to the real build
cat > "$WORK/board" <<STUB
#!/usr/bin/env bash
if [[ "\${1:-}" == user-tier ]]; then echo ask >> "$CALLS"; echo "\${STUB_TIER:-economy}"; exit 0; fi
exec "$REAL" "\$@"
STUB
chmod +x "$WORK/board"
# an older board: no user-tier in --help, and it would serve on an unknown word, so it only answers --help
cat > "$WORK/old-board" <<STUB
#!/usr/bin/env bash
if [[ "\${1:-}" == --help ]]; then "$REAL" --help | grep -v 'user-tier'; exit 0; fi
exec "$REAL" "\$@"
STUB
chmod +x "$WORK/old-board"
asks() { if [[ -f "$CALLS" ]]; then wc -l < "$CALLS" | tr -d ' '; else echo 0; fi; }
reset() { rm -f "$CALLS"; }

d="$(make_project)"; DIRS+=("$d"); cd "$d"
out="$("$SPRINT" start "tier asked once")"
ID="$(printf '%s\n' "$out" | awk '/Sprint started:/ { print $3 }')"
printf '# Plan\n## Sign-off\nTier: normal | Risk: low\n- [ ] Plan approved\n## Approach\ntest\n' > ".tickets/$ID/plan.md"
spec_verdict ".tickets/$ID"
pin_of() { sed -n 's/^Pipeline: sha256:\(.*\)$/\1/p' ".tickets/$ID/plan.md"; }
digest_of() { printf '%s\n' "$(CANON_USER_TIER="$1" "$ROOT/tools/pipeline.sh" resolve --project "$d")" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12; }

# approve: one ask, and the pin is the economy pipeline (code-simplifier off), not Balanced's
reset; SPRINT_CHECK_BIN="$WORK/board" STUB_TIER=economy "$SPRINT" approve "$ID" >/dev/null
assert_eq 1 "$(asks)"
assert_eq "$(digest_of economy)" "$(pin_of | cut -c1-12)"
assert_contains "$(pin_of)" "off=code-simplifier "
[[ "$(digest_of economy)" != "$(digest_of balanced)" ]] || fail "sprint-pipeline-tier: the economy and balanced pipelines hash alike, so the pin proves nothing"
# the board names Balanced: the pin follows it
reset; SPRINT_CHECK_BIN="$WORK/board" STUB_TIER=balanced "$SPRINT" approve "$ID" >/dev/null
assert_eq 1 "$(asks)"
assert_eq "$(digest_of balanced)" "$(pin_of | cut -c1-12)"
assert_contains "$(pin_of)" "off=- "
# every other command that reads the pipeline asks at most once
for c in "pre-gate-check" "complete" "continue $ID" "next $ID"; do
  reset; SPRINT_CHECK_BIN="$WORK/board" "$SPRINT" $c >/dev/null 2>&1 || true
  [[ "$(asks)" -le 1 ]] || fail "sprint-pipeline-tier: sprint $c asked the board for the tier $(asks) times"
done
# a caller that already asked (CANON_USER_TIER set) costs no ask; the pin follows its value
reset; CANON_USER_TIER=economy SPRINT_CHECK_BIN="$WORK/board" STUB_TIER=balanced "$SPRINT" approve "$ID" >/dev/null
assert_eq 0 "$(asks)"
assert_eq "$(digest_of economy)" "$(pin_of | cut -c1-12)"
# an older board has no user-tier: economy, no ask
reset; SPRINT_CHECK_BIN="$WORK/old-board" "$SPRINT" approve "$ID" >/dev/null
assert_eq 0 "$(asks)"
assert_eq "$(digest_of economy)" "$(pin_of | cut -c1-12)"
# t-525d: after approval every pipeline read of that ticket runs the tier it was approved on, whatever the person's tier is now. `sprint next` hands
# the resolved pipeline to the board's walk on stdin: a stub logs it, so code-simplifier's on/off column shows which tier resolved it.
cat > "$WORK/walk-board" <<STUB
#!/usr/bin/env bash
if [[ "\${1:-}" == walk ]]; then cat > "$WORK/walk-in"; echo ok; exit 0; fi
exec "$REAL" "\$@"
STUB
chmod +x "$WORK/walk-board"
simplifier() { awk -F'\t' '$2 == "code-simplifier" { print $4 }' "$WORK/walk-in"; }
CANON_USER_TIER=balanced "$SPRINT" approve "$ID" >/dev/null
assert_contains "$(pin_of)" " tier=balanced"
rm -f "$WORK/walk-in"; CANON_USER_TIER=economy SPRINT_CHECK_BIN="$WORK/walk-board" "$SPRINT" next "$ID" >/dev/null
assert_eq "on" "$(simplifier)"                                    # the pin says balanced; the person's economy does not move it
sed -i.bak 's/ tier=[a-z0-9-]*$//' ".tickets/$ID/plan.md"; rm -f ".tickets/$ID/plan.md.bak"   # an older pin has no tier: the person's tier applies, as before
rm -f "$WORK/walk-in"; CANON_USER_TIER=economy SPRINT_CHECK_BIN="$WORK/walk-board" "$SPRINT" next "$ID" >/dev/null
assert_eq "off" "$(simplifier)"
echo "sprint-pipeline-tier: ok"
