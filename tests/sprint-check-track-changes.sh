#!/usr/bin/env bash
# sprint-check-track-changes (t-d538) — GET/POST /api/track-changes in the Go board
# (t-15d8: the only board): a registered non-git folder gets `git init` + a .gitignore-only first
# commit; every refusal (existing .git dir or file, no/unknown project, missing confirm, already
# git, nested repo, git missing) leaves the folder untouched; a failed commit rolls back only what
# the call created; an existing .gitignore is never overwritten; synced folders are flagged.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/helpers.sh"

if ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1 || ! command -v git >/dev/null 2>&1; then
  echo "sprint-check-track-changes: python3/curl/git absent — skipped"
  exit 0
fi

GO_BIN=""
BOARD_TMP="$(mktemp -d)"
PIDS=()
DIRS=()
cleanup() {
  local p leaked=""
  for p in "${PIDS[@]:-}"; do [[ -n "$p" ]] && kill "$p" 2>/dev/null || true; done
  [[ -f "$BOARD_TMP/hung.pid" ]] && kill "$(cat "$BOARD_TMP/hung.pid")" 2>/dev/null || true   # C6's stub child, orphaned on purpose
  for d in "${DIRS[@]:-}"; do [[ -n "$d" ]] && rm -rf "$d"; done
  rm -rf "$BOARD_TMP"
  # t-8765: a server that survives its own test's kill is a leak — say so and fail.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    leaked=""
    for p in "${PIDS[@]:-}"; do [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && leaked="$leaked $p"; done
    [[ -z "$leaked" ]] && break
    sleep 0.2
  done
  if [[ -n "$leaked" ]]; then
    echo "FAIL: sprint-check-track-changes left servers running (PIDs):$leaked" >&2
    exit 1
  fi
  return 0
}
trap cleanup EXIT

GO_BIN="$(build_board "$BOARD_TMP")"

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }

# new_dir → sets NEW_DIR. Not via $(...): DIRS must be updated in this shell (t-8765).
new_dir() {
  [[ "$BASH_SUBSHELL" == 0 ]] || { echo "FAIL: ${FUNCNAME[0]} called in a subshell — its state would be lost (t-8765)" >&2; kill -TERM "$$"; exit 1; }
  NEW_DIR="$(mktemp -d)"
  NEW_DIR="$(cd "$NEW_DIR" && pwd -P)"
  DIRS+=("$NEW_DIR")
}

# start_server <go> <default-root> <home> [path-override] → sets SERVER_PORT. Not via $(...) (t-8765).
# git reads its global config ONLY from $home/.gitconfig (t-c8be): the rollback case plants a hook there, and a
# caller's own GIT_CONFIG_GLOBAL / ~/.gitconfig must neither hide it nor leak in.
start_server() {
  local kind="$1" dflt="$2" home="$3" path_env="${4:-$PATH}" port
  [[ "$BASH_SUBSHELL" == 0 ]] || { echo "FAIL: ${FUNCNAME[0]} called in a subshell — its state would be lost (t-8765)" >&2; kill -TERM "$$"; exit 1; }
  port="$(free_port)"
  PATH="$path_env" HOME="$home" CANON_HOME="$home/.canon" SPRINT_CHECK_NO_BROWSER=1 SPRINT_CHECK_ROOT="$dflt" \
    GIT_CONFIG_GLOBAL="$home/.gitconfig" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$home/.config" \
    COCKPIT_STATE_DIR="$home/ck" COCKPIT_DAEMON_BIN=/usr/bin/false TMPDIR="$BOARD_TMP" SKILLS_SH_BIN="${5:-$ROOT/tools/skills.sh}" \
    "$GO_BIN" "$port" >/dev/null 2>&1 &
  PIDS+=("$!")
  disown "$!" 2>/dev/null || true
  for _ in $(seq 1 50); do
    curl -s -o /dev/null "http://127.0.0.1:$port/api/git" && break
    sleep 0.1
  done
  SERVER_PORT="$port"
}

jget() { python3 -c "import json,sys; v=json.loads(sys.argv[1]).get(sys.argv[2]); print(v if isinstance(v,str) else json.dumps(v))" "$1" "$2"; }
jkeys() { python3 -c "import json,sys; print(','.join(sorted(json.loads(sys.argv[1]))))" "$1"; }

# req <GET|POST> <port> <query> [body] → "<http-code> <body>"
req() {
  local out code
  out="$(mktemp)"
  if [[ "$1" == GET ]]; then
    code="$(curl -s -o "$out" -w '%{http_code}' "http://127.0.0.1:$2/api/track-changes$3")"
  else
    code="$(curl -s -o "$out" -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
      -H "Origin: http://127.0.0.1:$2" --data-binary "$4" "http://127.0.0.1:$2/api/track-changes$3")"
  fi
  printf '%s %s' "$code" "$(cat "$out")"
  rm -f "$out"
}

# register <port> <dir> → sets PROJ_ID
register() {
  local r
  r="$(curl -s -X POST -H 'Content-Type: application/json' -H "Origin: http://127.0.0.1:$1" \
    --data-binary "{\"path\":\"$2\"}" "http://127.0.0.1:$1/api/projects")"
  PROJ_ID="$(python3 -c "import json,sys; print(json.loads(sys.argv[1])['project']['id'])" "$r")" || fail "register $2: $r"
}

# snapshot <dir> → a listing (names, types, sizes, content hashes) that changes if anything is written
snapshot() {
  python3 -c '
import hashlib,os,sys
for dp,dns,fns in sorted(os.walk(sys.argv[1])):
    dns.sort()
    print("d", os.path.relpath(dp, sys.argv[1]))
    for f in sorted(fns):
        p=os.path.join(dp,f)
        print("f", os.path.relpath(p, sys.argv[1]), hashlib.sha256(open(p,"rb").read()).hexdigest() if os.path.isfile(p) else "special")
' "$1"
}

# The default .gitignore, written out here as the expected bytes (t-15d8); main.go's
# trackChangesGitignore must say the same. $(...) drops the final newline, as it does for the file read below.
EXPECTED_IGNORE="$(printf '%s\n' '# Added by canon when this folder started tracking changes.' .DS_Store Thumbs.db desktop.ini \
  node_modules/ .venv/ __pycache__/ dist/ build/ '*.mp4' '*.mov' '*.zip' .env '.env.*' '*.pem' id_rsa id_ed25519 .claude/settings.local.json)"

check_backend() {
  local kind="$1" home dflt port proj r code body snap
  new_dir; home="$NEW_DIR"
  new_dir; dflt="$NEW_DIR"; echo "default root" > "$dflt/readme.txt"
  start_server "$kind" "$dflt" "$home"; port="$SERVER_PORT"

  # ── happy path: one commit, only .gitignore; user files untouched and untracked ──
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"
  register "$port" "$proj"
  r="$(req GET "$port" "?project=$PROJ_ID")"
  assert_eq "200" "${r%% *}"; assert_eq "false" "$(jget "${r#* }" tracking)"; assert_eq "null" "$(jget "${r#* }" synced)"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "200" "${r%% *}"; assert_eq "true" "$(jget "${r#* }" ok)"
  HAPPY_KEYS_POST="$(jkeys "${r#* }")"
  [[ "$(git -C "$proj" rev-parse --is-inside-work-tree)" == true ]] || fail "$kind: not a work tree after track-changes"
  assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"
  assert_eq ".gitignore" "$(git -C "$proj" show --name-only --format= HEAD)"
  assert_eq "?? notes.md" "$(git -C "$proj" status --porcelain)"
  [[ "$(cat "$proj/.gitignore")" == "$EXPECTED_IGNORE" ]] || fail "$kind: default .gitignore content differs"
  cp "$proj/.gitignore" "$home/written.gitignore"
  r="$(req GET "$port" "?project=$PROJ_ID")"; assert_eq "true" "$(jget "${r#* }" tracking)"
  HAPPY_KEYS_GET="$(jkeys "${r#* }")"
  # double POST: the second is refused and changes nothing
  snap="$(snapshot "$proj")"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  REFUSE_KEYS="$(jkeys "${r#* }")"

  # ── an existing .gitignore is committed as-is, never overwritten ──
  new_dir; proj="$NEW_DIR"; printf 'custom\r\nkeep-me\n' > "$proj/.gitignore"; cp "$proj/.gitignore" "$home/orig"
  register "$port" "$proj"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "200" "${r%% *}"
  cmp -s "$proj/.gitignore" "$home/orig" || fail "$kind: existing .gitignore was modified"

  # ── refusals leave the folder byte-for-byte unchanged ──
  new_dir; proj="$NEW_DIR"; mkdir "$proj/.git"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "already has a .git"; assert_eq "$snap" "$(snapshot "$proj")"

  new_dir; proj="$NEW_DIR"; printf 'gitdir: /nowhere\n' > "$proj/.git"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "already has a .git"; assert_eq "$snap" "$(snapshot "$proj")"

  # no project → refused, and the (non-git) default root gains no .git
  r="$(req POST "$port" "" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; [[ ! -e "$dflt/.git" ]] || fail "$kind: default root was initialized without ?project"
  r="$(req GET "$port" "")"; assert_eq "400" "${r%% *}"
  r="$(req POST "$port" "?project=" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; [[ ! -e "$dflt/.git" ]] || fail "$kind: default root was initialized with an empty ?project"
  # ?project=default names the board's own root explicitly (a standalone board, no Cockpit tab id)
  r="$(req GET "$port" "?project=default")"; assert_eq "200" "${r%% *}"; assert_eq "false" "$(jget "${r#* }" tracking)"
  r="$(req POST "$port" "?project=default" '{"confirm":true}')"
  assert_eq "200" "${r%% *}"; [[ -d "$dflt/.git" ]] || fail "$kind: ?project=default did not initialize the board's own root"
  assert_eq ".gitignore" "$(git -C "$dflt" show --name-only --format= HEAD)"

  # unknown id
  r="$(req POST "$port" "?project=0123456789ab" '{"confirm":true}')"; assert_eq "400" "${r%% *}"

  # confirm must be exactly true
  new_dir; proj="$NEW_DIR"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  local c
  for c in '{}' '{"confirm":false}' '{"confirm":"true"}' '{"confirm":1}' '{"confirm":null}' '{"confirm":[true]}'; do
    r="$(req POST "$port" "?project=$PROJ_ID" "$c")"
    assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  done

  # nested inside a parent repo → refused
  new_dir; git -C "$NEW_DIR" init -q; mkdir "$NEW_DIR/child"; proj="$NEW_DIR/child"
  register "$port" "$proj"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "already inside a git repository"; [[ ! -e "$proj/.git" ]] || fail "$kind: nested .git created"

  # ── a failing commit rolls back only what this call created ──
  mkdir -p "$home/hooks"; printf '#!/bin/sh\nexit 1\n' > "$home/hooks/pre-commit"; chmod +x "$home/hooks/pre-commit"
  printf '[core]\n\thooksPath = %s\n' "$home/hooks" > "$home/.gitconfig"
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "Could not start tracking changes"
  assert_eq "$snap" "$(snapshot "$proj")"
  new_dir; proj="$NEW_DIR"; printf 'mine\n' > "$proj/.gitignore"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  rm -f "$home/.gitconfig"

  # ── synced folders are flagged ──
  new_dir; mkdir -p "$NEW_DIR/Dropbox (Personal)/plans"; proj="$NEW_DIR/Dropbox (Personal)/plans"
  register "$port" "$proj"
  r="$(req GET "$port" "?project=$PROJ_ID")"; assert_eq "Dropbox" "$(jget "${r#* }" synced)"

  # ── malformed input: structured refusal, never a write, server stays up ──
  new_dir; proj="$NEW_DIR"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  local i body
  for i in $(seq 1 150); do
    body="$(python3 -c '
import json,random,sys
random.seed(int(sys.argv[1]))
vals=[None,False,0,1,-1,1.5,"true","yes","",[],[True],{},{"a":1},"x"*5000]
kind=random.randrange(5)
if kind==0: print(json.dumps({"confirm":random.choice(vals)}))
elif kind==1: print(json.dumps(random.choice(vals)))
elif kind==2: print("NaN" if random.random()<.5 else "{\"confirm\": NaN}")
elif kind==3: print("{\"confirm\":" + "["*200 + "]"*200 + "}")
else: print("not json \r\n \x01")
' "$i")"
    r="$(req POST "$port" "?project=$PROJ_ID" "$body")"
    [[ "${r%% *}" == 400 ]] || fail "$kind: malformed body #$i got HTTP ${r%% *}: $body"
    assert_eq "$snap" "$(snapshot "$proj")"
  done
  r="$(req POST "$port" "?project=..%2F..%2Fetc" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  # body fields never pick the folder: only the registry-resolved ?project is initialized
  new_dir; local decoy="$NEW_DIR"; new_dir; proj="$NEW_DIR"; register "$port" "$proj"
  r="$(req POST "$port" "?project=$PROJ_ID" "{\"confirm\":true,\"path\":\"$decoy\",\"project\":\"../../x\",\"root\":\"$decoy\"}")"
  assert_eq "200" "${r%% *}"; [[ -d "$proj/.git" ]] || fail "$kind: registered folder not initialized"
  [[ ! -e "$decoy/.git" ]] || fail "$kind: a body field chose the folder"
  curl -s -o /dev/null "http://127.0.0.1:$port/api/git" || fail "$kind: server died during the fuzz"
  printf 'sprint-check-track-changes[%s]: ok\n' "$kind"
  eval "${kind}_KEYS=\"$HAPPY_KEYS_GET|$HAPPY_KEYS_POST|$REFUSE_KEYS\""
  eval "${kind}_IGNORE=\"$home/written.gitignore\""
}

# git missing: the POST refuses before touching anything
check_no_git() {
  local kind="$1" home dflt proj r snap
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"
  start_server "$kind" "$dflt" "$home" "/var/empty"
  new_dir; proj="$NEW_DIR"; register "$SERVER_PORT" "$proj"; snap="$(snapshot "$proj")"
  r="$(req POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "Version history needs Git, which isn't installed"; assert_eq "$snap" "$(snapshot "$proj")"
}

# t-a854: GET/POST /api/first-snapshot — the preview stages nothing; a clean folder is saved as one commit; a finding saves nothing,
# resets the index and names path:line:rule (never the value); `ignore` takes only previewed files; every refusal changes nothing.
fsreq() { # fsreq <GET|POST> <port> <query> [body] → "<code> <body>"
  local out code; out="$(mktemp)"
  if [[ "$1" == GET ]]; then code="$(curl -s -o "$out" -w '%{http_code}' "http://127.0.0.1:$2/api/first-snapshot$3")"
  else code="$(curl -s -o "$out" -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H "Origin: http://127.0.0.1:$2" --data-binary "$4" "http://127.0.0.1:$2/api/first-snapshot$3")"; fi
  printf '%s %s' "$code" "$(cat "$out")"; rm -f "$out"
}
check_first_snapshot() {
  local kind="$1" home dflt port proj r snap secret
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"
  start_server "$kind" "$dflt" "$home"; port="$SERVER_PORT"
  # not tracking yet: refused, nothing written
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  r="$(fsreq GET "$port" "?project=$PROJ_ID")"; assert_eq "false" "$(jget "${r#* }" can_snapshot)"
  req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null
  mkdir -p "$proj/src" "$proj/my docs"; echo code > "$proj/src/a.txt"; echo more > "$proj/my docs/b c.txt"
  head -c 6000000 /dev/zero > "$proj/big.bin"
  secret="AKIA""IOSFODNN7ABCDEFG"   # split so this file is not itself a finding
  printf 'aws=%s\n' "$secret" > "$proj/creds.txt"; printf 'TOKEN=%s\n' "$secret" > "$proj/.env"
  # preview: counts, folders, a large file; stages nothing, and the ignored .env is not counted
  r="$(fsreq GET "$port" "?project=$PROJ_ID")"; assert_eq "200" "${r%% *}"
  assert_eq "true" "$(jget "${r#* }" can_snapshot)"; assert_eq "5" "$(jget "${r#* }" files)"
  assert_contains "${r#* }" '"path":"big.bin"'; assert_contains "${r#* }" '"name":"my docs"'
  assert_eq "" "$(git -C "$proj" diff --cached --name-only)"
  # a POST without confirm, an unknown project and a traversal all change nothing
  snap="$(snapshot "$proj")"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{}')"; assert_eq "400" "${r%% *}"
  r="$(fsreq POST "$port" "?project=nope" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  assert_eq "$snap" "$(snapshot "$proj")"
  printf 'machine x\n' > "$proj/.netrc"   # a path rule: the scanner names it without a line number
  # a finding: nothing committed, index reset, path:line:rule named, the value never in the answer
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_eq "true" "$(jget "${r#* }" blocked)"
  assert_contains "${r#* }" '"path":"creds.txt"'; assert_contains "${r#* }" '"line":"1"'; assert_contains "${r#* }" '"rule":"aws-access-key"'
  assert_contains "${r#* }" '"path":".netrc"'; assert_contains "${r#* }" '"line":""'   # a path finding still reaches the user, so Ignore can offer it
  [[ "${r#* }" != *"$secret"* ]] || fail "$kind: the answer carries the secret value"
  assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"; assert_eq "" "$(git -C "$proj" diff --cached --name-only)"
  # ignore only takes previewed files: a made-up path, a traversal and a newline are refused and .gitignore is unchanged
  snap="$(snapshot "$proj")"
  for bad in '"nope.txt"' '"../x"' '"a\nb"'; do
    r="$(fsreq POST "$port" "?project=$PROJ_ID" "{\"confirm\":true,\"ignore\":[$bad]}")"; assert_eq "400" "${r%% *}"
  done
  assert_eq "$snap" "$(snapshot "$proj")"
  # a file whose name a pattern reads specially or holds a newline: `[` is escaped so only that file goes; the newline name is refused
  echo x > "$proj/a[1].txt"; echo y > "$proj/a1.txt"
  if printf z > "$proj/we"$'\n'"ird" 2>/dev/null; then
    snap="$(cat "$proj/.gitignore")"
    r="$(fsreq POST "$port" "?project=$PROJ_ID" "{\"confirm\":true,\"ignore\":[\"we\\nird\"]}")"; assert_eq "400" "${r%% *}"
    assert_eq "$snap" "$(cat "$proj/.gitignore")"; assert_contains "${r#* }" "not part of the snapshot"   # refused as a name, not blocked by the scan
    rm -f "$proj/we"$'\n'"ird"
  fi
  # a .gitignore that is a symlink is never written through
  new_dir; local linkdir="$NEW_DIR"; echo keep > "$linkdir/target"; cp "$proj/.gitignore" "$linkdir/gi.orig"
  rm "$proj/.gitignore"; ln -s "$linkdir/target" "$proj/.gitignore"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true,"ignore":["creds.txt"]}')"; assert_eq "400" "${r%% *}"
  assert_eq "keep" "$(cat "$linkdir/target")"
  rm "$proj/.gitignore"; cp "$linkdir/gi.orig" "$proj/.gitignore"
  # a blocked retry leaves .gitignore as it was: ignoring only creds.txt still trips on .netrc
  snap="$(cat "$proj/.gitignore")"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true,"ignore":["creds.txt"]}')"; assert_eq "400" "${r%% *}"; assert_eq "true" "$(jget "${r#* }" blocked)"
  assert_eq "$snap" "$(cat "$proj/.gitignore")"; assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"
  # a .gitignore this call could not read is never deleted
  chmod 000 "$proj/.gitignore"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  chmod 644 "$proj/.gitignore"; assert_eq "$snap" "$(cat "$proj/.gitignore")"; git -C "$proj" reset -q
  # ignore the finding, retry: one commit with the neutral message, creds.txt left out, the others in
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true,"ignore":["creds.txt",".netrc","a[1].txt"]}')"
  assert_eq "200" "${r%% *}"; assert_eq "true" "$(jget "${r#* }" ok)"
  tracked="$(git -C "$proj" ls-files)"   # read once: a `grep -q` on a pipe would SIGPIPE its writer under pipefail
  grep -qx "a1.txt" <<<"$tracked" || fail "$kind: a1.txt was not saved (an unescaped [1] pattern matched it)"
  ! grep -qx "a\[1\].txt" <<<"$tracked" || fail "$kind: a[1].txt was saved"
  assert_eq "2" "$(git -C "$proj" rev-list --count HEAD)"
  assert_eq "chore: first snapshot of this folder" "$(git -C "$proj" log -1 --format=%s)"
  grep -qx "my docs/b c.txt" <<<"$tracked" || fail "$kind: a file with a space was not saved"
  grep -qx "src/a.txt" <<<"$tracked" || fail "$kind: src/a.txt was not saved"
  ! grep -qx "creds.txt" <<<"$tracked" || fail "$kind: the flagged file was saved"
  ! grep -qx ".env" <<<"$tracked" || fail "$kind: .env was saved"
  grep -qx "/creds.txt" "$proj/.gitignore" || fail "$kind: the ignored file is not in .gitignore"
  # a second snapshot is refused (a history beyond canon's start commit)
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  assert_eq "2" "$(git -C "$proj" rev-list --count HEAD)"
  printf 'sprint-check-first-snapshot[%s]: ok\n' "$kind"
}

# t-a854: no bash on the PATH means no secret scan, and then nothing is saved: the index is clean, no commit, .gitignore as it was (even after an ignore)
check_snapshot_no_scanner() {
  local kind="$1" home dflt proj r snap bin
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"; new_dir; bin="$NEW_DIR"; ln -s "$(command -v git)" "$bin/git"
  start_server "$kind" "$dflt" "$home" "$bin"
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$SERVER_PORT" "$proj"
  req POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null
  snap="$(cat "$proj/.gitignore")"
  r="$(fsreq POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true,"ignore":["notes.md"]}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "needs bash"
  assert_eq "$snap" "$(cat "$proj/.gitignore")"; assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"; assert_eq "" "$(git -C "$proj" diff --cached --name-only)"
  # t-d8af: a failed save keeps canon's mirror lines (written before its restore point) and the user's bytes
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$SERVER_PORT" "$proj"
  req POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null; snap="$(cat "$proj/.gitignore")"
  mkdir -p "$proj/.agents/skills/sprint"; echo s > "$proj/.agents/skills/sprint/SKILL.md"
  r="$(fsreq POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true,"ignore":["notes.md"]}')"; assert_eq "400" "${r%% *}"
  [[ "$(cat "$proj/.gitignore")" == "$snap"$'\n'* ]] || fail "$kind: a failed snapshot lost the user's .gitignore bytes"
  grep -qxF /.agents/skills "$proj/.gitignore" || fail "$kind: a failed snapshot stripped canon's mirror line"
}

# t-a854: a folder inside a parent's repository is never snapshotted (git add -A would stage the parent's other files), and a scanner that
# exits 2 (a git failure inside it) saves nothing, like a missing one
check_snapshot_edges() {
  local kind="$1" home dflt parent sub r bin proj
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"; start_server "$kind" "$dflt" "$home"
  new_dir; parent="$NEW_DIR"; mkdir "$parent/sub"; echo mine > "$parent/sub/f.txt"; echo other > "$parent/other.txt"
  git -C "$parent" init -q; git -C "$parent" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "chore: start tracking changes with canon"
  git -C "$parent" add other.txt   # the parent's own staged work
  register "$SERVER_PORT" "$parent/sub"; sub="$PROJ_ID"
  r="$(fsreq GET "$SERVER_PORT" "?project=$sub")"; assert_eq "false" "$(jget "${r#* }" can_snapshot)"
  r="$(fsreq POST "$SERVER_PORT" "?project=$sub" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  assert_eq "other.txt" "$(git -C "$parent" diff --cached --name-only)"; assert_eq "1" "$(git -C "$parent" rev-list --count HEAD)"
  new_dir; home="$NEW_DIR"; new_dir; bin="$NEW_DIR"; ln -s "$(command -v git)" "$bin/git"; printf '#!/bin/sh\nexit 2\n' > "$bin/bash"; chmod +x "$bin/bash"
  start_server "$kind" "$dflt" "$home" "$bin"
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$SERVER_PORT" "$proj"
  req POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null
  r="$(fsreq POST "$SERVER_PORT" "?project=$PROJ_ID" '{"confirm":true}')"
  assert_eq "400" "${r%% *}"; assert_contains "${r#* }" "could not run"
  assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"; assert_eq "" "$(git -C "$proj" diff --cached --name-only)"
}

# t-d8af: canon's skill mirror (.claude/skills, .agents/skills: a link as skills.sh makes it, and a real folder as git sees a Windows
# junction) never reaches a first commit or snapshot when the skills came before git; canon's ignore lines start on their own line;
# a symlinked or unreadable .gitignore is never written; a failed start or snapshot keeps the user's bytes.
check_mirror() {
  local kind="$1" home dflt port proj r mir out tracked
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"; start_server "$kind" "$dflt" "$home"; port="$SERVER_PORT"
  new_dir; mir="$NEW_DIR"; mkdir -p "$mir/skills/sprint" "$mir/agents"; echo s > "$mir/skills/sprint/SKILL.md"; echo a > "$mir/agents/canon-reviewer.md"
  plant_mirror() { mkdir -p "$1/.claude" "$1/.agents/skills/sprint"; ln -s "$mir/skills" "$1/.claude/skills"; ln -s "$mir/agents" "$1/.claude/agents"; cp "$mir/skills/sprint/SKILL.md" "$1/.agents/skills/sprint/"; }
  ignored() { git -C "$1" check-ignore -q -- "$2"; }
  # 1. Turn on git with the mirror already there and the user's own .gitignore (no final newline): canon's lines are whole lines after the user's bytes
  new_dir; proj="$NEW_DIR"; printf 'mine' > "$proj/.gitignore"; plant_mirror "$proj"; register "$port" "$proj"
  r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "200" "${r%% *}"
  [[ "$(head -2 "$proj/.gitignore")" == $'mine\n/.claude/skills' ]] || fail "$kind: canon's first line is not on its own line: $(od -c "$proj/.gitignore")"
  for l in /.agents/skills /.claude/agents /.claude/subagent-runs.jsonl '/.tickets/*/gate-snapshot.txt*' /.claude/settings.local.json; do
    grep -qxF -- "$l" "$proj/.gitignore" || fail "$kind: Turn on git did not write $l"
  done
  for rel in .claude/skills .agents/skills .claude/agents; do ignored "$proj" "$rel" || fail "$kind: $rel not ignored after Turn on git"; done
  assert_eq ".gitignore" "$(git -C "$proj" show --name-only --format= HEAD)"
  # 2. git turned on before the mirror existed (every project started before t-d8af): the preview adds canon's lines and lists no mirror; the save commits none
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$port" "$proj"
  req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null; plant_mirror "$proj"
  r="$(fsreq GET "$port" "?project=$PROJ_ID")"; assert_eq "true" "$(jget "${r#* }" can_snapshot)"
  [[ "${r#* }" != *'"name":".claude"'* && "${r#* }" != *'"name":".agents"'* ]] || fail "$kind: the preview lists canon's mirror: ${r#* }"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "200" "${r%% *}"
  tracked="$(git -C "$proj" ls-files)"
  ! grep -qE '^\.(claude|agents)/' <<<"$tracked" || fail "$kind: the snapshot committed canon's mirror: $tracked"
  grep -qx notes.md <<<"$tracked" || fail "$kind: notes.md was not saved"
  # 2b. a later `!` rule un-ignores the mirror: the preview says why and the save commits nothing
  new_dir; proj="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$port" "$proj"
  req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null; plant_mirror "$proj"
  printf '/.claude/skills\n!/.claude/skills\n' >> "$proj/.gitignore"
  r="$(fsreq GET "$port" "?project=$PROJ_ID")"; assert_eq "false" "$(jget "${r#* }" can_snapshot)"; assert_eq "true" "$(jget "${r#* }" ok)"
  assert_contains "$(jget "${r#* }" reason)" "is not ignored"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"; assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"
  # Git Bash: `ln -s` copies by default and NTFS ignores `chmod 200`, so the link and unreadable cases run only where they mean something
  local can_link=1; ln -s /nonexistent "$home/probe" 2>/dev/null && [[ -L "$home/probe" ]] || can_link=0; rm -f "$home/probe"
  # 2c. a symlinked .gitignore: never written through, the preview refuses, the save commits nothing
  if (( can_link )); then
  new_dir; proj="$NEW_DIR"; new_dir; out="$NEW_DIR"; echo notes > "$proj/notes.md"; register "$port" "$proj"
  req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null; plant_mirror "$proj"
  cp "$proj/.gitignore" "$out/target"; cp "$out/target" "$out/orig"; rm "$proj/.gitignore"; ln -s "$out/target" "$proj/.gitignore"
  r="$(fsreq GET "$port" "?project=$PROJ_ID")"; assert_eq "false" "$(jget "${r#* }" can_snapshot)"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  cmp -s "$out/target" "$out/orig" || fail "$kind: the snapshot wrote through a symlinked .gitignore"; assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"
  fi
  # 3. a symlinked .gitignore under Turn on git (a passing and a failing commit): the target is byte-identical
  mkdir -p "$home/hooks"; printf '#!/bin/sh\nexit 1\n' > "$home/hooks/pre-commit"; chmod +x "$home/hooks/pre-commit"
  if (( can_link )); then
  new_dir; proj="$NEW_DIR"; new_dir; out="$NEW_DIR"; printf 'theirs\n' > "$out/target"; ln -s "$out/target" "$proj/.gitignore"; plant_mirror "$proj"
  register "$port" "$proj"; req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null
  assert_eq "theirs" "$(cat "$out/target")"
  printf '[core]\n\thooksPath = %s\n' "$home/hooks" > "$home/.gitconfig"
  new_dir; proj="$NEW_DIR"; new_dir; out="$NEW_DIR"; printf 'theirs\n' > "$out/target"; ln -s "$out/target" "$proj/.gitignore"; plant_mirror "$proj"
  register "$port" "$proj"; r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  assert_eq "theirs" "$(cat "$out/target")"
  rm -f "$home/.gitconfig"
  fi
  printf '[core]\n\thooksPath = %s\n' "$home/hooks" > "$home/.gitconfig"
  # 4. a failing Turn on git puts the user's .gitignore back byte for byte after canon appended its lines
  new_dir; proj="$NEW_DIR"; printf 'mine\r\nkeep' > "$proj/.gitignore"; cp "$proj/.gitignore" "$home/orig4"; plant_mirror "$proj"
  register "$port" "$proj"; r="$(req POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"
  cmp -s "$proj/.gitignore" "$home/orig4" || fail "$kind: a failed Turn on git left canon's lines in the user's .gitignore"
  [[ ! -e "$proj/.git" ]] || fail "$kind: a failed Turn on git left .git"
  rm -f "$home/.gitconfig"
  # 4b. a FIFO .gitignore never blocks Turn on git forever (canon reads only a regular file; reviewer t-d8af): `git add` itself waits on it
  # until the board's 20 s git timeout, so the request answers within 60 s
  if command -v mkfifo >/dev/null 2>&1; then
    new_dir; proj="$NEW_DIR"; mkfifo "$proj/.gitignore"; plant_mirror "$proj"; register "$port" "$proj"
    code="$(curl -s -m 60 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -H "Origin: http://127.0.0.1:$port" \
      --data-binary '{"confirm":true}' "http://127.0.0.1:$port/api/track-changes?project=$PROJ_ID")" || true
    [[ "$code" != 000 ]] || fail "$kind: Turn on git hung on a FIFO .gitignore"
    [[ -p "$proj/.gitignore" ]] || fail "$kind: the FIFO .gitignore was replaced"
  fi
  # 5. an unreadable .gitignore is never written by Turn on git or the snapshot
  if [[ "$(id -u)" != 0 && "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* ]]; then
    new_dir; proj="$NEW_DIR"; printf 'mine\n' > "$proj/.gitignore"; plant_mirror "$proj"; register "$port" "$proj"; chmod 200 "$proj/.gitignore"
    req POST "$port" "?project=$PROJ_ID" '{"confirm":true}' >/dev/null; chmod 644 "$proj/.gitignore"
    assert_eq "mine" "$(cat "$proj/.gitignore")"
  fi
  printf 'sprint-check-mirror[%s]: ok\n' "$kind"
}

# ── t-a88d: Turn on git installs canon's pre-commit hook in a registered project (criteria C1-C12 of that ticket) ──
HOOK_MARK='# canon-managed-pre-commit-hook'
# reg_base: one folder registered for sprint by the real skills.sh before it has git; reg_project copies it → sets NEW_DIR.
reg_base() {
  new_dir; REG_BASE="$NEW_DIR"; new_dir
  HOME="$NEW_DIR" SKILLS_SH_NO_TTY=1 SKILLS_SH_ASSUME_YES=1 bash "$ROOT/tools/skills.sh" add sprint "$REG_BASE" >/dev/null 2>&1 || fail "skills.sh add sprint failed"
  [[ -f "$REG_BASE/AGENTS.md" && ! -e "$REG_BASE/.git" ]] || fail "the registered fixture is not a folder without git"
}
reg_project() { new_dir; cp -a "$REG_BASE/." "$NEW_DIR/"; }
hook_file() { mkdir -p "$(dirname "$1")"; printf '#!/bin/sh\n%s\n' "$2" > "$1"; chmod +x "$1"; }   # hook_file <path> <body>
turn_on() { req POST "$1" "?project=$PROJ_ID" '{"confirm":true}'; }
first_files() { git -C "$1" show --name-only --format= HEAD | sort | tr '\n' ' '; }

check_hook() {
  local kind="$1" home dflt port proj other snap r cfg out rc n secret started
  new_dir; home="$NEW_DIR"; cfg="$home/.gitconfig"; new_dir; dflt="$NEW_DIR"; start_server "$kind" "$dflt" "$home"; port="$SERVER_PORT"
  secret="AKIA""IOSFODNN7ABCDEFG"

  # C1, C3 and the blast radius: canon's hook is active and executable, both setup files are in the first commit, a second project is untouched
  reg_project; other="$NEW_DIR"; register "$port" "$other"; snap="$(snapshot "$other")"
  reg_project; proj="$NEW_DIR"; register "$port" "$proj"
  r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"; assert_eq "installed" "$(jget "${r#* }" hook)"
  HOOK_KEYS="$(jkeys "${r#* }")"
  grep -qxF -- "$HOOK_MARK" "$proj/.git/hooks/pre-commit" || fail "$kind: the active hook is not canon's"
  [[ -x "$proj/.git/hooks/pre-commit" ]] || fail "$kind: canon's hook is not executable"
  assert_eq ".gitattributes .gitignore " "$(first_files "$proj")"
  assert_contains "$(git -C "$proj" show HEAD:.gitattributes)" "# canon:gitattributes:BEGIN"
  out="$(git -C "$proj" status --porcelain)"
  [[ "$out" != *".gitattributes"* && "$out" != *".gitignore"* ]] || fail "$kind: a setup file is left as a change: $out"
  [[ "$r" != *hook_note* && "$r" != *renormalize* ]] || fail "$kind: a clean start carries a note: $r"
  assert_eq "$snap" "$(snapshot "$other")"

  # C2: a later plain commit of a fake secret is refused by that hook, for that reason
  printf 'aws=%s\n' "$secret" > "$proj/creds.txt"; git -C "$proj" add creds.txt; n="$(git -C "$proj" rev-list --count HEAD)"
  rc=0; out="$(cd "$proj" && HOME="$home" GIT_CONFIG_GLOBAL="$cfg" git -c user.name=t -c user.email=t@t commit -m x 2>&1)" || rc=$?
  [[ "$rc" != 0 ]] || fail "$kind: a commit with a fake secret went through"
  assert_contains "$out" "the staged change adds what looks like a secret"
  assert_eq "$n" "$(git -C "$proj" rev-list --count HEAD)"

  # C9: the first snapshot still names the finding and saves nothing
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "400" "${r%% *}"; assert_contains "${r#* }" '"rule":"aws-access-key"'
  assert_eq "$n" "$(git -C "$proj" rev-list --count HEAD)"

  # C1: git's template folder may hold no hooks folder at all
  mkdir -p "$home/empty"; printf '[init]\n\ttemplateDir = %s\n' "$home/empty" > "$cfg"
  reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "installed" "$(jget "${r#* }" hook)"
  rm -f "$cfg"

  # a row for ticket alone gets the hook, and no .gitattributes (sprint's file); a .gitattributes the user ignores is not forced into the commit
  new_dir; proj="$NEW_DIR"; sed 's/^| sprint |/| ticket |/' "$REG_BASE/AGENTS.md" > "$proj/AGENTS.md"; register "$port" "$proj"
  r="$(turn_on "$port")"; assert_eq "installed" "$(jget "${r#* }" hook)"; [[ ! -e "$proj/.gitattributes" ]] || fail "$kind: a ticket-only project got .gitattributes"
  reg_project; proj="$NEW_DIR"; echo .gitattributes > "$proj/.gitignore"; register "$port" "$proj"
  r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"; assert_eq ".gitignore " "$(first_files "$proj")"

  # a .gitattributes canon had nothing to add to stays the user's own uncommitted file
  reg_project; proj="$NEW_DIR"; echo '*.sh text' > "$proj/.gitattributes"; register "$port" "$proj"
  r="$(turn_on "$port")"; assert_eq "installed" "$(jget "${r#* }" hook)"; assert_eq ".gitignore " "$(first_files "$proj")"; assert_eq '*.sh text' "$(cat "$proj/.gitattributes")"

  # C4: not registered: no hook, no .gitattributes, also when git's template folder supplies a hook
  new_dir; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"
  assert_eq "not_registered" "$(jget "${r#* }" hook)"; [[ ! -e "$proj/.git/hooks/pre-commit" && ! -e "$proj/.gitattributes" ]] || fail "$kind: an unregistered project was set up"
  new_dir; proj="$NEW_DIR"; sed 's/^| sprint |/| efficiency |/' "$REG_BASE/AGENTS.md" > "$proj/AGENTS.md"; register "$port" "$proj"   # a skill that brings no hook
  r="$(turn_on "$port")"; assert_eq "not_registered" "$(jget "${r#* }" hook)"; [[ ! -e "$proj/.git/hooks/pre-commit" ]] || fail "$kind: an efficiency-only project got the hook"
  hook_file "$home/tmpl/hooks/pre-commit" 'exit 0'; printf '[init]\n\ttemplateDir = %s\n' "$home/tmpl" > "$cfg"
  new_dir; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"
  assert_eq "not_registered" "$(jget "${r#* }" hook)"; cmp -s "$home/tmpl/hooks/pre-commit" "$proj/.git/hooks/pre-commit" || fail "$kind: the template's hook changed"

  # C5: a hook of the user's own, from the template folder and from a global core.hooksPath, stays byte for byte and is named
  reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"
  assert_eq "own_hook" "$(jget "${r#* }" hook)"; assert_contains "$(jget "${r#* }" hook_note)" "$proj/.git/hooks/pre-commit"
  cmp -s "$home/tmpl/hooks/pre-commit" "$proj/.git/hooks/pre-commit" || fail "$kind: the user's template hook changed"
  # one that only mentions canon's marker is still the user's
  hook_file "$home/tmpl/hooks/pre-commit" "# not \"$HOOK_MARK\": mine"; reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"
  assert_eq "own_hook" "$(jget "${r#* }" hook)"; cmp -s "$home/tmpl/hooks/pre-commit" "$proj/.git/hooks/pre-commit" || fail "$kind: a hook that mentions the marker was overwritten"
  # links in the template folder (a dangling pre-commit, a linked hooks folder): nothing is written through them
  if ln -s "$home/no-hook" "$home/tmpl/l" 2>/dev/null && [[ -L "$home/tmpl/l" ]]; then
    rm "$home/tmpl/l" "$home/tmpl/hooks/pre-commit"; ln -s "$home/no-hook" "$home/tmpl/hooks/pre-commit"
    reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "failed" "$(jget "${r#* }" hook)"
    [[ ! -e "$home/no-hook" ]] || fail "$kind: canon's hook was written through a dangling link"
    rm -r "$home/tmpl/hooks"; mkdir "$home/shared"; ln -s "$home/shared" "$home/tmpl/hooks"
    reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "failed" "$(jget "${r#* }" hook)"
    assert_eq "" "$(ls "$home/shared")"
  fi
  printf '[core]\n\thooksPath = %s\n' "$home/global" > "$cfg"; hook_file "$home/global/pre-commit" 'exit 0'; cp "$home/global/pre-commit" "$home/global.orig"
  reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"
  assert_eq "own_hook" "$(jget "${r#* }" hook)"; assert_contains "$(jget "${r#* }" hook_note)" "$home/global/pre-commit"
  cmp -s "$home/global.orig" "$home/global/pre-commit" || fail "$kind: the user's global hook changed"

  # C6b: core.hooksPath names a folder with no pre-commit: canon's hook would never run, and refresh would not help
  rm "$home/global/pre-commit"; reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"
  assert_eq "failed" "$(jget "${r#* }" hook)"; assert_contains "$(jget "${r#* }" hook_note)" "$home/global"
  [[ "$(jget "${r#* }" hook_note)" != *"skills.sh refresh"* ]] || fail "$kind: the hooksPath note offers skills.sh refresh"
  # canon's own hook there, but without the executable bit: git ignores it, so the answer is not "installed" (Windows has no such bit)
  if [[ "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* ]]; then
    hook_file "$home/global/pre-commit" "$HOOK_MARK"; chmod 644 "$home/global/pre-commit"
    reg_project; proj="$NEW_DIR"; register "$port" "$proj"; r="$(turn_on "$port")"; assert_eq "failed" "$(jget "${r#* }" hook)"; rm "$home/global/pre-commit"
  fi
  rm -f "$cfg"

  # C8: canon's own two commits do not start the project's tests
  reg_project; proj="$NEW_DIR"; hook_file "$proj/scripts/test.sh" "touch '$home/tests-ran'; exit 1"; register "$port" "$proj"
  r="$(turn_on "$port")"; assert_eq "200" "${r%% *}"
  r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; assert_eq "200" "${r%% *}"
  assert_eq "2" "$(git -C "$proj" rev-list --count HEAD)"; [[ ! -e "$home/tests-ran" ]] || fail "$kind: canon's own commit ran the project's tests"

  # C10: a failing pre-commit of the user's, pre-commit.local or commit-msg still stops both commits (each reaches a new repo by git's template folder)
  for n in pre-commit pre-commit.local commit-msg; do
    rm -rf "$home/tmpl"; hook_file "$home/tmpl/hooks/$n" 'exit 1'; printf '[init]\n\ttemplateDir = %s\n' "$home/tmpl" > "$cfg"
    reg_project; proj="$NEW_DIR"; register "$port" "$proj"; snap="$(snapshot "$proj")"
    r="$(turn_on "$port")"; [[ "${r%% *}" == 400 ]] || fail "$kind: Turn on git skipped the user's $n: $r"
    assert_eq "$snap" "$(snapshot "$proj")"; rm -f "$cfg"
    r="$(turn_on "$port")"; assert_eq "installed" "$(jget "${r#* }" hook)"; hook_file "$proj/.git/hooks/$n" 'exit 1'
    r="$(fsreq POST "$port" "?project=$PROJ_ID" '{"confirm":true}')"; [[ "${r%% *}" == 400 ]] || fail "$kind: the first snapshot skipped the user's $n: $r"
    assert_eq "1" "$(git -C "$proj" rev-list --count HEAD)"
  done
  # and a hook the user set in git's config (git 2.54+): canon's hook is not skipped then, so its test run stops the commit here on any git
  reg_project; proj="$NEW_DIR"; hook_file "$proj/scripts/test.sh" 'exit 1'; register "$port" "$proj"
  printf '[hook "mine"]\n\tevent = pre-commit\n\tcommand = true\n' > "$cfg"
  r="$(turn_on "$port")"; [[ "${r%% *}" == 400 ]] || fail "$kind: Turn on git would skip a hook set in git's config: $r"

  # C11: a failure after the setup step puts both files back, absent or byte for byte
  hook_file "$home/global/pre-commit" 'exit 1'; printf '[core]\n\thooksPath = %s\n' "$home/global" > "$cfg"
  reg_project; proj="$NEW_DIR"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(turn_on "$port")"; assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  reg_project; proj="$NEW_DIR"; printf 'mine\r\nkeep' > "$proj/.gitignore"; printf '*.png binary\r\n*.txt text' > "$proj/.gitattributes"; register "$port" "$proj"; snap="$(snapshot "$proj")"
  r="$(turn_on "$port")"; assert_eq "400" "${r%% *}"; assert_eq "$snap" "$(snapshot "$proj")"
  rm -f "$cfg"

  # C12: a .gitattributes that is not a regular file canon can read is never written, staged or waited on; the hook still goes in
  for n in symlink dangling fifo folder unreadable; do
    reg_project; proj="$NEW_DIR"; register "$port" "$proj"
    case "$n" in
      symlink) echo theirs > "$home/ga"; ln -s "$home/ga" "$proj/.gitattributes" ;;
      dangling) ln -s "$home/no-such" "$proj/.gitattributes" ;;
      fifo) command -v mkfifo >/dev/null 2>&1 || continue; mkfifo "$proj/.gitattributes" ;;
      folder) mkdir "$proj/.gitattributes"; echo x > "$proj/.gitattributes/f" ;;
      unreadable) [[ "$(id -u)" != 0 && "$(uname -s)" != MINGW* && "$(uname -s)" != MSYS* ]] || { echo "sprint-check-hook: unreadable .gitattributes not exercised here (root or Windows)"; continue; }
        echo theirs > "$proj/.gitattributes"; chmod 200 "$proj/.gitattributes" ;;
    esac
    started=$SECONDS; r="$(turn_on "$port")"; [[ "${r%% *}" == 200 ]] || fail "$kind: .gitattributes as $n: $r"
    (( SECONDS - started < 15 )) || fail "$kind: Turn on git waited on a .gitattributes that is a $n"
    assert_eq "installed" "$(jget "${r#* }" hook)"; assert_eq ".gitignore " "$(first_files "$proj")"
    case "$n" in
      symlink) assert_eq theirs "$(cat "$home/ga")"; [[ -L "$proj/.gitattributes" ]] || fail "$kind: the link was replaced" ;;
      dangling) [[ ! -e "$home/no-such" ]] || fail "$kind: canon wrote through a dangling link" ;;
      fifo) [[ -p "$proj/.gitattributes" ]] || fail "$kind: the FIFO was replaced" ;;
      folder) assert_eq "f" "$(ls "$proj/.gitattributes")" ;;
      unreadable) chmod 644 "$proj/.gitattributes"; assert_eq theirs "$(cat "$proj/.gitattributes")" ;;
    esac
  done
  printf 'sprint-check-hook[%s]: ok\n' "$kind"
}

# C6: a setup that cannot run never fails Turn on git; the answer says so and names the command. The hung child (it keeps the output open past
# the script's 60 s limit) runs beside the other checks: hung_start first, hung_finish last.
hook_failed() { # hook_failed <label> <answer> <project as the note spells it>
  assert_eq "200" "${2%% *}"; [[ "$(jget "${2#* }" hook)" == failed ]] || fail "C6 $1: $2"
  assert_contains "$(jget "${2#* }" hook_note)" "skills.sh refresh $3"
}
check_hook_failures() {
  local kind="$1" home dflt bin r
  new_dir; home="$NEW_DIR"; new_dir; dflt="$NEW_DIR"
  start_server "$kind" "$dflt" "$home" "$PATH" "$home/missing/skills.sh"; reg_project; register "$SERVER_PORT" "$NEW_DIR"
  hook_failed "skills.sh missing" "$(turn_on "$SERVER_PORT")" "$NEW_DIR"
  mkdir "$home/one"; hook_file "$home/one/skills.sh" "printf '%s|%s|%s\\n' \"\$*\" \"\${SKILLS_SH_NO_TTY:-}\" \"\${SKILLS_SH_ASSUME_YES:-}\" > '$home/one/call'; exit 1"
  local no_tty="${SKILLS_SH_NO_TTY-}"; unset SKILLS_SH_NO_TTY   # scripts/test.sh exports it; the board must set it itself
  start_server "$kind" "$dflt" "$home" "$PATH" "$home/one/skills.sh"; [[ -z "$no_tty" ]] || export SKILLS_SH_NO_TTY="$no_tty"
  reg_project; register "$SERVER_PORT" "$NEW_DIR"
  hook_failed "exit 1" "$(turn_on "$SERVER_PORT")" "$NEW_DIR"
  assert_eq "git-setup $NEW_DIR|1|" "$(cat "$home/one/call")"   # never a question in the board's launch terminal, and never a yes for the person
  new_dir; bin="$NEW_DIR"; ln -s "$(command -v git)" "$bin/git"
  start_server "$kind" "$dflt" "$home" "$bin"; new_dir; mkdir "$NEW_DIR/a b"; cp -a "$REG_BASE/." "$NEW_DIR/a b/"; register "$SERVER_PORT" "$NEW_DIR/a b"
  hook_failed "bash missing" "$(turn_on "$SERVER_PORT")" "'$NEW_DIR/a b'"   # a path with a space is quoted, so the command can be pasted
  # the lookup for hooks set in git's config fails: canon's commit skips nothing (its hook runs the project's tests, which stop it here)
  new_dir; bin="$NEW_DIR"; hook_file "$bin/git" "case \" \$* \" in *' --get-regexp '*) exit 128 ;; esac; exec '$(command -v git)' \"\$@\""
  start_server "$kind" "$dflt" "$home" "$bin:$PATH"; reg_project; hook_file "$NEW_DIR/scripts/test.sh" 'exit 1'; register "$SERVER_PORT" "$NEW_DIR"
  r="$(turn_on "$SERVER_PORT")"; [[ "${r%% *}" == 400 ]] || fail "$kind: a failed hook lookup still skipped the hooks: $r"
}
hung_start() {
  local home; new_dir; home="$NEW_DIR"; new_dir
  hook_file "$home/skills.sh" "sleep 300 & echo \$! > '$BOARD_TMP/hung.pid'; wait"
  start_server "$1" "$NEW_DIR" "$home" "$PATH" "$home/skills.sh"; reg_project; HUNG_PROJ="$NEW_DIR"; register "$SERVER_PORT" "$HUNG_PROJ"
  curl -s -m 120 -o "$BOARD_TMP/hung.out" -w '%{http_code} %{time_total}' -X POST -H 'Content-Type: application/json' -H "Origin: http://127.0.0.1:$SERVER_PORT" \
    --data-binary '{"confirm":true}' "http://127.0.0.1:$SERVER_PORT/api/track-changes?project=$PROJ_ID" > "$BOARD_TMP/hung.code" &
  HUNG_CURL=$!
}
hung_finish() {
  wait "$HUNG_CURL" || fail "C6 hung child: no answer before curl gave up"
  local code t; read -r code t < "$BOARD_TMP/hung.code" || true   # curl ends its line without a newline
  hook_failed "hung child" "$code $(cat "$BOARD_TMP/hung.out")" "$HUNG_PROJ"
  (( ${t%.*} >= 55 && ${t%.*} < 90 )) || fail "C6 hung child: answered after $t s"
}

reg_base
hung_start go
check_backend go
check_first_snapshot go
check_snapshot_no_scanner go
check_snapshot_edges go
check_mirror go
check_no_git go
check_hook go
check_hook_failures go
hung_finish
# the JSON key sets of GET, a successful POST and a refusal (compared py == go before t-15d8; now explicit)
# shellcheck disable=SC2154  # go_KEYS is assigned by check_backend through eval
assert_eq "git_available,ok,synced,tracking|commit,hook,ok|error,ok" "$go_KEYS"
assert_eq "commit,hook,ok" "$HOOK_KEYS"
echo "sprint-check-track-changes: ok"
