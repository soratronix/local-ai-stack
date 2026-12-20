#!/bin/bash
# Test harness for ./stack. Run: /bin/bash tests/test_stack.sh [test_name]
# Each test_* function runs in a subshell with its own temp STACK_HOME and HOME.
set -u
REPO=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
PATCH_MARKER='# local-ai-stack: docling-pages'

# fail <reason>: print the reason and leave the test's subshell.
fail() { echo "$1"; exit 1; }

# wait_for_file <file> [secs=5]: poll until the file exists. Calls fail (exits), so never use inside $(...).
wait_for_file() {
  local f=$1 n=$(( ${2:-5} * 10 ))
  while [ "$n" -gt 0 ]; do
    [ -e "$f" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  fail "timed out waiting for $f"
}

# setup: fresh temp dir; STACK_HOME = copy of stack + env.example; fakes first on PATH.
setup() {
  T=$(mktemp -d)
  # runs in the per-test subshell: kill this test's fake open-webui, then remove the temp dir
  trap 'pkill -f "$T/fakes/open-webui serve" 2>/dev/null; pkill -f "$T/fakes/docling-serve" 2>/dev/null; pkill -f "$T/fakes/searxng-python" 2>/dev/null; pkill -f "$T/fakes/chrome" 2>/dev/null; pkill -f "$T/fakes/node" 2>/dev/null; pkill -f "$T/stack_home/stack _watch" 2>/dev/null; rm -rf "$T"' EXIT
  export HOME="$T/home" FAKES="$T/fakes" STACK_HOME="$T/stack_home"
  mkdir -p "$HOME" "$FAKES" "$STACK_HOME" "$STACK_HOME/searxng" "$STACK_HOME/browser/node_modules/@playwright/mcp" || fail "setup: mkdir failed"
  cp "$REPO/stack" "$REPO/env.example" "$REPO/purge.py" "$REPO/unused-files.sql" "$STACK_HOME/" || fail "setup: cp stack failed"
  cp "$REPO/searxng/settings.yml" "$STACK_HOME/searxng/" || fail "setup: cp settings.yml failed"
  # hard links avoid macOS scanning fresh copies on first exec; tests must never write into $FAKES in place (that would change the repo files)
  ln "$REPO"/tests/fakes/* "$FAKES/" || fail "setup: link fakes failed"
  FAKE_LOG="$HOME/fake.log" FAKE_ENV="$HOME/fake_openwebui.env" FAKE_LMS_ENV="$HOME/fake_lms.env" FAKE_DOCLING_ENV="$HOME/fake_docling.env"
  export PATH="$FAKES:/usr/bin:/bin:/usr/sbin"
  export OPENWEBUI_BIN="$FAKES/open-webui"
  export DOCLING_BIN="$FAKES/docling-serve"
  mkdir -p "$STACK_HOME/docling/models"
  export OW_LOADER="$T/ow_loader_main.py" OW_RETRIEVAL="$T/ow_retrieval.py"
  printf 'x = 1\n%s\ndef docling_pages(j):\n    pass\n' "$PATCH_MARKER" >"$OW_LOADER"
  printf 'x = 1\n%s\ndef can_merge_chunks(a, b):\n    pass\n' "$PATCH_MARKER" >"$OW_RETRIEVAL"
  export OW_SITE="$T/site"; mkdir -p "$OW_SITE/open_webui-0.13.5.dist-info"
  export SEARXNG_PY="$FAKES/searxng-python"
  : >"$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js"
  export CHROME_BIN="$FAKES/chrome" NODE_BIN="$FAKES/node"
  export FAKE_UP_PORTS=""
  export STACK_WATCH_SECS=3600 STACK_DOCLING_WAIT_SECS=0
}

# kill_wait <pidfile>: kill the pid in the file and wait (up to 5s) for it to exit.
kill_wait() { local p n=50; p=$(cat "$1"); kill "$p"; while kill -0 "$p" 2>/dev/null && [ "$n" -gt 0 ]; do sleep 0.1; n=$((n - 1)); done; }

# run_stack <args...>: run the copied script from a different cwd; sets $out and $rc.
run_stack() {
  out=$(cd / && "$STACK_HOME/stack" "$@" 2>&1)
  rc=$?
}

test_init_creates_env() {
  run_stack init
  [ "$rc" -eq 0 ] || fail "init exited $rc: $out"
  [ -f "$STACK_HOME/.env" ] || fail ".env not created"
  [ "$(stat -f %Lp "$STACK_HOME/.env")" = 600 ] || fail ".env mode is not 600"
  local secret
  secret=$(sed -n 's/^WEBUI_SECRET_KEY=//p' "$STACK_HOME/.env")
  [[ $secret =~ ^[0-9a-f]{64}$ ]] || fail "bad WEBUI_SECRET_KEY: $secret"
  grep -qxF "DATA_DIR=\"$STACK_HOME/openwebui/data\"" "$STACK_HOME/.env" || fail "DATA_DIR not absolute STACK_HOME path"
  ! grep -q '__STACK_HOME__\|__SECRET__' "$STACK_HOME/.env" || fail "placeholder left in .env"
  local s2
  s2=$(sed -n 's/^SEARXNG_SECRET=//p' "$STACK_HOME/.env")
  [[ $s2 =~ ^[0-9a-f]{64}$ ]] || fail "bad SEARXNG_SECRET"
  [ "$s2" != "$secret" ] || fail "SEARXNG_SECRET reuses WEBUI_SECRET_KEY"
  ! grep -q '__SEARXNG_SECRET__' "$STACK_HOME/.env" || fail "searxng placeholder left"
  local k
  for k in WEBUI_SECRET_KEY DATA_DIR OPENAI_API_BASE_URLS OPENAI_API_BASE_URL OPENAI_API_KEYS \
    ENABLE_OLLAMA_API OFFLINE_MODE DO_NOT_TRACK CORS_ALLOW_ORIGIN ENABLE_COMMUNITY_SHARING \
    ENABLE_MEMORIES ENABLE_CODE_INTERPRETER WEBUI_URL RAG_EMBEDDING_ENGINE RAG_OPENAI_API_BASE_URL \
    RAG_OPENAI_API_KEY RAG_EMBEDDING_MODEL RAG_EMBEDDING_CONTENT_PREFIX RAG_EMBEDDING_QUERY_PREFIX \
    CONTENT_EXTRACTION_ENGINE DOCLING_SERVER_URL DOCLING_PARAMS DOCLING_API_KEY ENABLE_RAG_HYBRID_SEARCH \
    RAG_RERANKING_MODEL RAG_RERANKING_MODEL_TRUST_REMOTE_CODE SEARXNG_SECRET ENABLE_WEB_SEARCH \
    WEB_SEARCH_ENGINE SEARXNG_QUERY_URL ENABLE_WEB_SEARCH_CONFIRMATION WEB_SEARCH_CONFIRMATION_CONTENT; do
    grep -q "^$k=" "$STACK_HOME/.env" || fail "missing key $k"
  done
  grep -qxF 'CONTENT_EXTRACTION_ENGINE=docling' "$STACK_HOME/.env" || fail "engine not docling"
  ! grep -q '^TIKA_' "$STACK_HOME/.env" || fail "Tika lines left in .env"
  local s3
  s3=$(sed -n 's/^DOCLING_API_KEY=//p' "$STACK_HOME/.env")
  [[ $s3 =~ ^[0-9a-f]{64}$ ]] || fail "bad DOCLING_API_KEY"
  [ "$s3" != "$secret" ] && [ "$s3" != "$s2" ] || fail "DOCLING_API_KEY reuses another secret"
  ! grep -q '__DOCLING_API_KEY__' "$STACK_HOME/.env" || fail "docling placeholder left"
  ls -A "$STACK_HOME" | grep -q '^\.env\.' && fail "temp file left behind"
  return 0
}

test_init_keeps_existing_env() {
  echo 'WEBUI_SECRET_KEY=keepme' >"$STACK_HOME/.env"
  run_stack init
  [ "$rc" -eq 0 ] || fail "init exited $rc"
  [ "$(cat "$STACK_HOME/.env")" = 'WEBUI_SECRET_KEY=keepme' ] || fail ".env was modified"
  [[ $out == *".env exists"* ]] || fail "no '.env exists' message: $out"
}

test_unknown_command() {
  run_stack bogus
  [ "$rc" -eq 2 ] || fail "bogus exited $rc, want 2"
  [[ $out == *init*start*stop*status*logs* ]] || fail "no usage for bogus: $out"
  run_stack
  [ "$rc" -eq 2 ] || fail "no-arg exited $rc, want 2: $out"
  [[ $out == *init*start*stop*status*logs* ]] || fail "no usage for no-arg: $out"
  [[ $out != *unbound* ]] || fail "unbound variable: $out"
}

# --- Task 2: start / stop / status / logs ---
NL=$'\n'
HEADER='COMMAND     PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME'
LMS_WILD='LM\x20Stu 4242 user 23u IPv4 0x1 0t0 TCP *:1234 (LISTEN)'
LMS_V4='LM\x20Stu 4242 user 23u IPv4 0x1 0t0 TCP 127.0.0.1:1234 (LISTEN)'
LMS_V6='LM\x20Stu 4242 user 24u IPv6 0x2 0t0 TCP [::1]:1234 (LISTEN)'
NODE_8060='node 501 user 23u IPv4 0x1 0t0 TCP 127.0.0.1:8060 (LISTEN)'
BONSAI_WILD='splash 777 user 5u IPv4 0x3 0t0 TCP *:8051 (LISTEN)'
PY_8070='python3 612 user 166u IPv4 0x5 0t0 TCP 127.0.0.1:8070 (LISTEN)'
DOCLING_WILD='python3 612 user 166u IPv4 0x5 0t0 TCP *:8070 (LISTEN)'
SEARXNG_WILD='python3 4242 user 5u IPv4 0x6 0t0 TCP *:8888 (LISTEN)'
JUPYTER_8888='python3 4242 user 5u IPv4 0x6 0t0 TCP 127.0.0.1:8888 (LISTEN)'
JUPYTER_8062='python3 4242 user 5u IPv4 0x7 0t0 TCP 127.0.0.1:8062 (LISTEN)'
JUPYTER_8063='python3 4242 user 5u IPv4 0x8 0t0 TCP 127.0.0.1:8063 (LISTEN)'
BROWSER_WILD='node 4242 user 5u IPv4 0x7 0t0 TCP *:8062 (LISTEN)'
CHROME_WILD='Google 4242 user 5u IPv4 0x8 0t0 TCP *:8063 (LISTEN)'

logged() { grep -q -e "$1" "$FAKE_LOG" 2>/dev/null; }
count_log() { local n; n=$(grep -c "$1" "$FAKE_LOG" 2>/dev/null || true); echo "${n:-0}"; }
curls_after_start() { sed -n '/^lms server start/,$p' "$FAKE_LOG" | grep -c '^curl .*:1234'; }
out_has() { [[ $out == *"$1"* ]]; }
out_re() { grep -Eq "$1" <<<"$out"; }
no_launch() {
  [ ! -e "$STACK_HOME/run/openwebui.pid" ] || fail "pid file exists"
  ! logged '^open-webui ' || fail "open-webui was launched"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "docling pid file exists"
  ! logged '^docling-serve ' || fail "docling was launched"
  [ ! -e "$STACK_HOME/run/searxng.pid" ] || fail "searxng pid file exists"
  ! logged '^searxng-python ' || fail "searxng was launched"
  [ ! -e "$STACK_HOME/run/chrome.pid" ] || fail "chrome pid file exists"
  [ ! -e "$STACK_HOME/run/browser.pid" ] || fail "browser pid file exists"
  ! logged '^chrome ' || fail "chrome was launched"
  ! logged '^node ' || fail "node was launched"
  [ ! -e "$STACK_HOME/run/watcher.pid" ] || fail "watcher pid file exists"
  ! logged '^python ' || fail "purge ran"
}
# wait_count PATTERN N [secs=8]: poll count_log until it reaches N. Calls fail (exits), so never use inside $(...).
wait_count() {
  local n=$(( ${3:-8} * 10 ))
  while [ "$n" -gt 0 ]; do
    [ "$(count_log "$1")" -ge "$2" ] && return 0
    sleep 0.1; n=$((n - 1))
  done
  fail "timed out: $1 < $2"
}
# wait_grep PATTERN FILE [secs=8]: poll until grep -E matches. Calls fail (exits), so never use inside $(...).
wait_grep() {
  local n=$(( ${3:-8} * 10 ))
  while [ "$n" -gt 0 ]; do
    grep -Eq -e "$1" "$2" 2>/dev/null && return 0
    sleep 0.1; n=$((n - 1))
  done
  fail "timed out: no '$1' in $2"
}
# log_only PATTERN...: fail unless every watcher.log line is "<timestamp> <one of the patterns>".
log_only() {
  local pat bad r
  pat=$(IFS='|'; echo "$*")
  bad=$(grep -vxE "[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} ($pat)" "$STACK_HOME/logs/watcher.log"); r=$?
  [ "$r" -ne 0 ] || fail "unexpected watcher log line: ${bad%%$NL*}"
  [ "$r" -eq 1 ] || fail "grep failed ($r) reading watcher.log"
}
init_env() { run_stack init; [ "$rc" -eq 0 ] || fail "init exited $rc: $out"; }
reinit() { rm -f "$STACK_HOME/.env"; init_env; }
start_ok() { run_stack start; [ "$rc" -eq 0 ] || fail "start exited $rc: $out"; }
# env_drop KEY / env_put KEY RAWVALUE: edit .env in place (keeps mode 600)
env_drop() { local f="$STACK_HOME/.env"; grep -v "^$1=" "$f" >"$f.new"; cat "$f.new" >"$f"; rm -f "$f.new"; }
env_put() { env_drop "$1"; printf '%s=%s\n' "$1" "$2" >>"$STACK_HOME/.env"; }
# expect_rejected <substr>: start exits 1 naming substr, calls no lms, launches nothing
expect_rejected() {
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc, want 1: $out"
  out_has "$1" || fail "no '$1' in: $out"
  ! logged '^lms ' || fail "lms was called"
  no_launch
}

# DB fixtures: a post-stop Open WebUI DB (WAL mode, no -wal/-shm; Apple's sqlite3 leaves a 0-byte -wal, so delete it).
mkdb() {
  local db="$STACK_HOME/openwebui/data/webui.db"
  mkdir -p "$STACK_HOME/openwebui/data"
  /usr/bin/sqlite3 "$db" "pragma journal_mode=wal; create table config(key text primary key, value json not null, updated_at bigint); create table model(id text primary key, meta json); create table user(id text primary key, settings json);" >/dev/null
  rm -f "$db-wal" "$db-shm"
}
dbset() {
  local db="$STACK_HOME/openwebui/data/webui.db"
  /usr/bin/sqlite3 "$db" "insert or replace into config(key, value) values ('$1', '$2')"
  rm -f "$db-wal" "$db-shm"
}
dbmodel() {
  local db="$STACK_HOME/openwebui/data/webui.db"
  /usr/bin/sqlite3 "$db" "insert or replace into model(id, meta) values ('$1', '$2')"
  rm -f "$db-wal" "$db-shm"
}
dbuser() {
  local db="$STACK_HOME/openwebui/data/webui.db"
  /usr/bin/sqlite3 "$db" "insert or replace into user(id, settings) values ('$1', '$2')"
  rm -f "$db-wal" "$db-shm"
}
good_db() {
  mkdb
  dbset openai.api_base_urls '["http://127.0.0.1:1234/v1","http://127.0.0.1:8050/v1"]'
  dbset rag.openai.api_base_url '"http://127.0.0.1:1234/v1"'
  dbset rag.content_extraction_engine '""'
  dbset rag.tika_server_url '"http://tika:9998"'
  dbset rag.docling_server_url '"http://docling:5001"'
  dbset rag.reranking_engine '""'
  dbset rag.embedding_engine '"openai"'
}

test_start_refuses_with_bionic() {
  init_env
  export FAKE_BIONIC=1
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'quit Bionic first' || fail "no bionic message: $out"
  no_launch
  ! logged '^lms ' || fail "lms was called"
}

test_start_requires_env() {
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'run ./stack init first' || fail "no init hint: $out"
}

test_start_exports_env_intact() {
  init_env
  export DATABASE_URL=postgres://x HTTPS_PROXY=http://proxy.example:3128 secret=sentinel WEBUI_SECRET_KEY=sentinel2
  start_ok
  wait_for_file "$FAKE_ENV"
  local sk want
  sk=$(sed -n 's/^WEBUI_SECRET_KEY=//p' "$STACK_HOME/.env")
  for want in \
    'OPENAI_API_BASE_URLS=http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1;http://127.0.0.1:8051/v1' \
    'OPENAI_API_KEYS=lm-studio;splash;splash' \
    'CORS_ALLOW_ORIGIN=http://127.0.0.1:8060;http://localhost:8060' \
    'WEBUI_URL=http://127.0.0.1:8060' \
    'RAG_EMBEDDING_CONTENT_PREFIX=search_document: ' \
    "WEBUI_SECRET_KEY=$sk" \
    'ANONYMIZED_TELEMETRY=False' \
    'HF_HUB_DISABLE_TELEMETRY=1' \
    'NO_PROXY=127.0.0.1,localhost'; do
    grep -qxF -- "$want" "$FAKE_ENV" || fail "open-webui env lacks: '$want'"
  done
  ! grep -q '^DATABASE_URL=' "$FAKE_ENV" || fail "DATABASE_URL leaked into open-webui"
  ! grep -q '^HTTPS_PROXY=' "$FAKE_ENV" || fail "HTTPS_PROXY leaked into open-webui"
  grep -qxF 'open-webui serve --host 127.0.0.1 --port 8060' "$FAKE_LOG" || fail "wrong open-webui args"
  grep -qxF 'lms server start --port 1234 --bind 127.0.0.1' "$FAKE_LOG" || fail "wrong lms server start"
  [ -e "$FAKE_LMS_ENV" ] || fail "lms fake never ran"
  ! grep -qF "$sk" "$FAKE_LMS_ENV" || fail "secret leaked into lms environment"
}

test_start_embedding_load() {
  init_env
  start_ok
  grep -qxF 'lms load text-embedding-nomic-embed-text-v1.5 -y' "$FAKE_LOG" || fail "no embedding load"
  ! logged '--ttl' || fail "--ttl used"
  run_stack stop
  rm -rf "$HOME/state" "$FAKE_LOG"
  export FAKE_LMS_PS='text-embedding-nomic-embed-text-v1.5  loaded'
  start_ok
  ! logged '^lms load ' || fail "loaded again although already loaded"
}

test_start_is_idempotent() {
  init_env
  start_ok
  wait_for_file "$FAKE_ENV"
  local pid1 pid2 tpid1 tpid2
  pid1=$(cat "$STACK_HOME/run/openwebui.pid")
  tpid1=$(cat "$STACK_HOME/run/docling.pid")
  start_ok
  out_has 'openwebui already running' || fail "no 'already running': $out"
  out_has 'docling already running' || fail "no docling 'already running': $out"
  out_has 'searxng already running' || fail "no searxng 'already running': $out"
  out_has 'chrome already running' || fail "no chrome 'already running': $out"
  out_has 'browser already running' || fail "no browser 'already running': $out"
  pid2=$(cat "$STACK_HOME/run/openwebui.pid")
  tpid2=$(cat "$STACK_HOME/run/docling.pid")
  [ "$pid1" = "$pid2" ] || fail "pid changed $pid1 -> $pid2"
  [ "$tpid1" = "$tpid2" ] || fail "docling pid changed $tpid1 -> $tpid2"
  [ "$(count_log '^open-webui serve ')" -eq 1 ] || fail "open-webui launched more than once"
  [ "$(count_log '^docling-serve ')" -eq 1 ] || fail "docling launched more than once"
  [ "$(count_log '^searxng-python ')" -eq 1 ] || fail "searxng launched more than once"
  [ "$(count_log '^chrome ')" -eq 1 ] || fail "chrome launched more than once"
  [ "$(count_log '^node ')" -eq 1 ] || fail "browser launched more than once"
  [ "$(count_log '^lms load ')" -eq 1 ] || fail "embedding loaded more than once"
  # only Open WebUI died: start relaunches just that one
  kill_wait "$STACK_HOME/run/openwebui.pid"
  start_ok
  [ "$(count_log '^open-webui serve ')" -eq 2 ] || fail "open-webui not relaunched"
  [ "$(count_log '^docling-serve ')" -eq 1 ] || fail "docling relaunched needlessly"
  # reverse: only Docling died
  kill_wait "$STACK_HOME/run/docling.pid"
  start_ok
  [ "$(count_log '^docling-serve ')" -eq 2 ] || fail "docling not relaunched"
  [ "$(count_log '^open-webui serve ')" -eq 2 ] || fail "open-webui relaunched needlessly"
}

test_start_launches_docling() {
  init_env
  export HTTPS_PROXY=http://proxy.example:3128
  start_ok
  wait_for_file "$FAKE_DOCLING_ENV"
  grep -qxF 'docling-serve run --host 127.0.0.1 --port 8070' "$FAKE_LOG" || fail "wrong docling args"
  [ -e "$STACK_HOME/run/docling.pid" ] || fail "no docling pid file"
  [ -e "$STACK_HOME/logs/docling.log" ] || fail "no docling log"
  [ "$(cat "$HOME/fake_docling.cwd")" = "$(cd "$STACK_HOME/docling" && pwd -P)" ] || fail "docling cwd is $(cat "$HOME/fake_docling.cwd")"
  local kv
  local dkey
  dkey=$(sed -n 's/^DOCLING_API_KEY=//p' "$STACK_HOME/.env")
  [[ $dkey =~ ^[0-9a-f]{64}$ ]] || fail "init made no docling key"
  for kv in "DOCLING_SERVE_API_KEY=$dkey" \
    "DOCLING_SERVE_ARTIFACTS_PATH=$STACK_HOME/docling/models" \
    "DOCLING_SERVE_SCRATCH_PATH=$STACK_HOME/docling/scratch" \
    "TMPDIR=$STACK_HOME/docling/scratch/tmp" \
    HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 DOCLING_SERVE_ENABLE_UI=false \
    DOCLING_SERVE_ENABLE_REMOTE_SERVICES=false DOCLING_SERVE_ENABLE_CALLBACKS=false \
    DOCLING_SERVE_LOG_LEVEL=WARNING 'DOCLING_SERVE_CORS_ORIGINS=["http://127.0.0.1:8060"]' \
    HF_HUB_DISABLE_TELEMETRY=1; do
    grep -qxF -- "$kv" "$FAKE_DOCLING_ENV" || fail "docling env lacks $kv"
  done
  local k
  for k in WEBUI_SECRET_KEY SEARXNG_SECRET DOCLING_API_KEY HTTPS_PROXY; do
    ! grep -q "^$k=" "$FAKE_DOCLING_ENV" || fail "$k leaked into docling"
  done
}

test_start_requires_docling() {
  init_env
  export DOCLING_BIN="$T/nope"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'Docling not installed — see README (Documents)' || fail "no docling hint: $out"
  ! logged '^lms ' || fail "lms was called"
  no_launch
  export DOCLING_BIN="$FAKES/docling-serve"
  rmdir "$STACK_HOME/docling/models"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start (no models) exited $rc: $out"
  out_has 'Docling not installed — see README (Documents)' || fail "no docling hint (no models): $out"
  ! logged '^lms ' || fail "lms was called (no models)"
  no_launch
}

test_start_refuses_missing_patch() {
  init_env
  local f
  for f in "$OW_LOADER" "$OW_RETRIEVAL"; do
    cp "$f" "$f.keep"
    printf 'x = 1\ndef docling_pages(j):\n    pass\n' >"$f"
    run_stack start
    [ "$rc" -eq 1 ] || fail "start exited $rc for $f: $out"
    out_has "Open WebUI's Docling page patch is missing — see README (Documents)" || fail "no patch hint for $f: $out"
    ! logged '^lms ' || fail "lms was called for $f"
    no_launch
    mv "$f.keep" "$f"
  done
}

test_start_refuses_other_openwebui_version() {
  init_env
  local f
  mv "$OW_SITE/open_webui-0.13.5.dist-info" "$OW_SITE/open_webui-0.14.0.dist-info"
  expect_rejected 'Open WebUI is 0.14.0, but the stack and its Docling page patch are made for 0.13.5 — see README (Upgrading Open WebUI)'
  # an upgrade also removes the patch markers: the version message must win
  for f in "$OW_LOADER" "$OW_RETRIEVAL"; do printf 'x = 1\n' >"$f"; done
  expect_rejected 'Open WebUI is 0.14.0, but'
  ! out_has 'patch is missing' || fail "patch hint shown before the version message: $out"
  rmdir "$OW_SITE/open_webui-0.14.0.dist-info"
  expect_rejected 'Open WebUI is none,'
  mkdir "$OW_SITE/open_webui-0.13.5.dist-info" "$OW_SITE/open_webui-0.14.0.dist-info"
  expect_rejected 'Open WebUI is several,'
}

test_status_warns_other_openwebui_version() {
  init_env
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  ! out_has 'Open WebUI is' || fail "unexpected version line: $out"
  mv "$OW_SITE/open_webui-0.13.5.dist-info" "$OW_SITE/open_webui-0.14.0.dist-info"
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: Open WebUI is 0.14.0,' || fail "no version warning: $out"
}

test_version_pin_matches_purge() {
  local a b
  a=$(sed -n 's/^OW_VERSION=//p' "$REPO/stack")
  b=$(sed -n "s/^OPENWEBUI_VERSION = '\(.*\)'\$/\1/p" "$REPO/purge.py")
  [ -n "$a" ] || fail "no OW_VERSION in stack"
  [ "$a" = "$b" ] || fail "OW_VERSION '$a' differs from purge.py OPENWEBUI_VERSION '$b'"
}

test_start_refuses_busy_docling_port() {
  init_env
  export FAKE_LSOF_PORT=8070 FAKE_LSOF="$HEADER$NL$PY_8070"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8070 in use by python3' || fail "no busy-port message: $out"
  out_has 'kill 612' || fail "no kill hint: $out"
  no_launch
}

test_start_refuses_wildcard_docling() {
  init_env
  export FAKE_LSOF_PORT=8070 FAKE_LSOF="$HEADER$NL$DOCLING_WILD"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8070 listens beyond this laptop' || fail "no wildcard message: $out"
  no_launch
}

test_start_reports_docling_early_exit() {
  init_env
  printf '#!/bin/bash\necho boom\nexit 1\n' >"$T/boom"
  chmod +x "$T/boom"
  export DOCLING_BIN="$T/boom"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'docling exited at start' || fail "no early-exit message: $out"
  out_has boom || fail "log tail missing: $out"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "pid file left behind"
}

test_start_wipes_scratch() {
  init_env
  mkdir -p "$STACK_HOME/docling/scratch"
  echo old >"$STACK_HOME/docling/scratch/x"
  start_ok
  [ ! -e "$STACK_HOME/docling/scratch/x" ] || fail "old scratch file kept"
  [ -d "$STACK_HOME/docling/scratch/tmp" ] || fail "no scratch/tmp"
  [ "$(stat -f %Lp "$STACK_HOME/docling/scratch")" = 700 ] || fail "scratch mode not 700"
  [ "$(stat -f %Lp "$STACK_HOME/docling/scratch/tmp")" = 700 ] || fail "scratch/tmp mode not 700"
}

test_start_keeps_scratch_when_docling_running() {
  init_env
  start_ok
  echo live >"$STACK_HOME/docling/scratch/x"
  start_ok
  out_has 'docling already running' || fail "no docling 'already running': $out"
  [ -e "$STACK_HOME/docling/scratch/x" ] || fail "scratch wiped under a running docling"
}

test_stop_wipes_scratch() {
  init_env
  start_ok
  [ -d "$STACK_HOME/docling/scratch" ] || fail "no scratch after start"
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  [ ! -e "$STACK_HOME/docling/scratch" ] || fail "scratch left after stop"
}

test_start_launches_searxng() {
  init_env; export HTTPS_PROXY=http://proxy.example:3128
  start_ok
  wait_for_file "$HOME/fake_searxng.env"
  logged '^searxng-python -P -m searx.webapp$' || fail "not launched as -P -m searx.webapp"
  grep -qx 'SEARXNG_BIND_ADDRESS=127.0.0.1' "$HOME/fake_searxng.env" || fail bind
  grep -qx 'SEARXNG_PORT=8888' "$HOME/fake_searxng.env" || fail port
  grep -qx 'FLASK_SKIP_DOTENV=1' "$HOME/fake_searxng.env" || fail dotenv
  grep -qx "SEARXNG_SETTINGS_PATH=$STACK_HOME/searxng/settings.yml" "$HOME/fake_searxng.env" || fail settings
  [ -n "$(sed -n 's/^SEARXNG_SECRET=//p' "$HOME/fake_searxng.env")" ] || fail "empty secret"
  [ "$(sed -n 's/^SEARXNG_SECRET=//p' "$HOME/fake_searxng.env")" = "$(sed -n 's/^SEARXNG_SECRET=//p' "$STACK_HOME/.env")" ] || fail secret
  ! grep -q '^WEBUI_SECRET_KEY=\|^HTTPS_PROXY=' "$HOME/fake_searxng.env" || fail "leaked env"
  [ -s "$STACK_HOME/run/searxng.pid" ] || fail "no pid file"
}

test_start_requires_searxng() {
  init_env
  export SEARXNG_PY="$T/missing"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'SearXNG not installed' || fail "no searxng hint: $out"
  ! logged '^lms ' || fail "lms was called"
  no_launch
  export SEARXNG_PY="$FAKES/searxng-python"
  rm -f "$STACK_HOME/searxng/settings.yml"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start (no settings) exited $rc: $out"
  out_has 'SearXNG not installed' || fail "no searxng hint (no settings): $out"
  ! logged '^lms ' || fail "lms was called (no settings)"
  no_launch
}

test_start_refuses_busy_searxng_port() {
  init_env
  export FAKE_LSOF_PORT=8888 FAKE_LSOF="$HEADER$NL$JUPYTER_8888"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8888 in use by python3' || fail "no busy-port message: $out"
  out_has 'kill 4242' || fail "no kill hint: $out"
  no_launch
}

test_start_refuses_wildcard_searxng() {
  init_env
  export FAKE_LSOF_PORT=8888 FAKE_LSOF="$HEADER$NL$SEARXNG_WILD"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8888 listens beyond this laptop' || fail "no wildcard message: $out"
  no_launch
}

test_start_reports_searxng_early_exit() {
  init_env
  printf '#!/bin/bash\necho boom\nexit 1\n' >"$T/boom"
  chmod +x "$T/boom"
  export SEARXNG_PY="$T/boom"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'searxng exited at start' || fail "no early-exit message: $out"
  out_has boom || fail "log tail missing: $out"
  [ ! -e "$STACK_HOME/run/searxng.pid" ] || fail "pid file left behind"
}

test_stop_kills_searxng() {
  init_env
  start_ok
  local p
  p=$(cat "$STACK_HOME/run/searxng.pid")
  [ -n "$p" ] || fail "no searxng pid"
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  ! kill -0 "$p" 2>/dev/null || fail "searxng still alive"
  [ ! -e "$STACK_HOME/run/searxng.pid" ] || fail "pid file left"
}

test_start_launches_browser() {
  init_env; export HTTPS_PROXY=http://proxy.example:3128 WEBUI_SECRET_KEY=leak SEARXNG_SECRET=leak
  start_ok
  wait_for_file "$HOME/fake_chrome.env"
  wait_for_file "$HOME/fake_node.env"
  wait_for_file "$HOME/fake_node.cwd"
  logged "^chrome --user-data-dir=$STACK_HOME/browser/profile --remote-debugging-address=127.0.0.1 --remote-debugging-port=8063 --no-first-run --no-default-browser-check about:blank\$" || fail "chrome launch line"
  logged "^node $STACK_HOME/browser/node_modules/@playwright/mcp/cli.js --host 127.0.0.1 --port 8062 --cdp-endpoint http://127.0.0.1:8063 --output-dir $STACK_HOME/browser/out --image-responses omit\$" || fail "node launch line"
  [ "$(cd "$(cat "$HOME/fake_node.cwd")" && pwd -P)" = "$(cd "$STACK_HOME/browser/out" && pwd -P)" ] || fail "node cwd is not browser/out"
  [ "$(stat -f %Lp "$STACK_HOME/browser/profile")" = 700 ] || fail "profile mode"
  [ "$(stat -f %Lp "$STACK_HOME/browser/out")" = 700 ] || fail "out mode"
  ! grep -q '^WEBUI_SECRET_KEY=\|^SEARXNG_SECRET=\|^HTTPS_PROXY=' "$HOME/fake_chrome.env" || fail "leaked env to chrome"
  ! grep -q '^WEBUI_SECRET_KEY=\|^SEARXNG_SECRET=\|^HTTPS_PROXY=' "$HOME/fake_node.env" || fail "leaked env to node"
  [ -s "$STACK_HOME/run/chrome.pid" ] || fail "no chrome pid file"
  [ -s "$STACK_HOME/run/browser.pid" ] || fail "no browser pid file"
}

test_start_requires_browser() {
  init_env
  export NODE_BIN="$T/missing"
  expect_rejected 'browser not installed'
  export NODE_BIN="$FAKES/node"
  rm -f "$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js"
  expect_rejected 'browser not installed'
  : >"$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js"
  export CHROME_BIN="$T/missing"
  expect_rejected 'browser not installed'
}

test_start_refuses_busy_browser_ports() {
  init_env
  export FAKE_LSOF_PORT=8062 FAKE_LSOF="$HEADER$NL$JUPYTER_8062"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8062 in use by python3' || fail "no busy-port message (8062): $out"
  out_has 'kill 4242' || fail "no kill hint (8062): $out"
  no_launch
  export FAKE_LSOF_PORT=8063 FAKE_LSOF="$HEADER$NL$JUPYTER_8063"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8063 in use by python3' || fail "no busy-port message (8063): $out"
  out_has 'kill 4242' || fail "no kill hint (8063): $out"
  no_launch
}

test_start_refuses_wildcard_browser_ports() {
  init_env
  export FAKE_LSOF_PORT=8062 FAKE_LSOF="$HEADER$NL$BROWSER_WILD"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8062 listens beyond this laptop' || fail "no wildcard message (8062): $out"
  no_launch
  export FAKE_LSOF_PORT=8063 FAKE_LSOF="$HEADER$NL$CHROME_WILD"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8063 listens beyond this laptop' || fail "no wildcard message (8063): $out"
  no_launch
}

test_start_reports_browser_early_exit() {
  init_env
  printf '#!/bin/bash\necho boom\nexit 1\n' >"$T/boom"
  chmod +x "$T/boom"
  export NODE_BIN="$T/boom"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'browser exited at start' || fail "no early-exit message: $out"
  out_has boom || fail "log tail missing: $out"
  [ ! -e "$STACK_HOME/run/browser.pid" ] || fail "pid file left behind"
}

test_stop_kills_chrome_and_browser() {
  init_env
  start_ok
  local c b
  c=$(cat "$STACK_HOME/run/chrome.pid"); b=$(cat "$STACK_HOME/run/browser.pid")
  [ -n "$c" ] && [ -n "$b" ] || fail "missing pids"
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  ! kill -0 "$c" 2>/dev/null || fail "chrome still alive"
  ! kill -0 "$b" 2>/dev/null || fail "browser still alive"
  [ ! -e "$STACK_HOME/run/chrome.pid" ] || fail "chrome pid file left"
  [ ! -e "$STACK_HOME/run/browser.pid" ] || fail "browser pid file left"
}

# relaunch_chrome <profile-dir>: start a fake chrome with reordered args (like a Chrome self-relaunch); sets $np once its command line shows.
relaunch_chrome() {
  local n=50
  "$CHROME_BIN" --no-first-run --restart --user-data-dir="$1" --restart >/dev/null 2>&1 &
  np=$!
  while ! ps -p "$np" -o command= 2>/dev/null | grep -q -- '--restart --user-data-dir' && [ "$n" -gt 0 ]; do sleep 0.1; n=$((n - 1)); done
  [ "$n" -gt 0 ] || fail "relaunched chrome never showed its command line"
}

test_chrome_relaunch_is_readopted() {
  init_env
  export FAKE_UP_PORTS="8063"
  start_ok
  kill_wait "$STACK_HOME/run/chrome.pid"
  local np
  relaunch_chrome "$STACK_HOME/browser/profile"
  run_stack status
  out_re '^chrome +up ' || fail "relaunched chrome not up: $out"
  [ "$(cat "$STACK_HOME/run/chrome.pid")" = "$np" ] || fail "chrome.pid not updated to $np"
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  ! kill -0 "$np" 2>/dev/null || fail "relaunched chrome still alive after stop"
}

test_chrome_relaunch_blocks_second_start() {
  init_env
  start_ok
  kill_wait "$STACK_HOME/run/chrome.pid"
  local np
  relaunch_chrome "$STACK_HOME/browser/profile"
  run_stack start
  out_has 'chrome already running' || fail "relaunched chrome not seen by start: $out"
  [ "$(count_log '^chrome ')" -eq 2 ] || fail "start launched a third chrome (initial + relaunch = 2)"
}

test_chrome_wrapper_prefix_is_live() {
  # right after spawn the command is briefly "<wrapper> $CHROME_BIN ..."; pid_live must still accept it
  export FAKE_UP_PORTS="8063"
  mkdir -p "$STACK_HOME/run"
  ( exec -a "/bin/bash $CHROME_BIN --no-first-run --user-data-dir=$STACK_HOME/browser/profile" sleep 300 ) >/dev/null 2>&1 &
  local p=$! n=50
  while ! ps -p "$p" -o command= 2>/dev/null | grep -q '^/bin/bash ' && [ "$n" -gt 0 ]; do sleep 0.1; n=$((n - 1)); done
  echo "$p" >"$STACK_HOME/run/chrome.pid"
  run_stack status
  kill "$p" 2>/dev/null || true
  out_re '^chrome +up ' || fail "wrapper-prefixed chrome not live: $out"
}

test_chrome_other_profile_not_adopted() {
  init_env
  start_ok
  kill_wait "$STACK_HOME/run/chrome.pid"
  local np alive=0
  relaunch_chrome "$STACK_HOME/browser/profile2"
  run_stack status
  out_re '^chrome +down' || fail "other-profile chrome adopted: $out"
  run_stack stop
  kill -0 "$np" 2>/dev/null && alive=1
  kill "$np" 2>/dev/null || true
  [ "$alive" -eq 1 ] || fail "stop killed a chrome with another profile"
}

test_stop_kills_docling() {
  init_env
  start_ok
  local p
  p=$(cat "$STACK_HOME/run/docling.pid")
  [ -n "$p" ] || fail "no docling pid"
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  ! kill -0 "$p" 2>/dev/null || fail "docling still alive"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "pid file left"
}

test_stop_respects_service_of_pid_file() {
  init_env
  start_ok
  local ow
  ow=$(cat "$STACK_HOME/run/openwebui.pid")
  kill "$(cat "$STACK_HOME/run/docling.pid")"
  rm "$STACK_HOME/run/openwebui.pid"
  echo "$ow" >"$STACK_HOME/run/docling.pid"
  run_stack stop
  local alive=0
  kill -0 "$ow" 2>/dev/null && alive=1
  kill "$ow" 2>/dev/null
  [ "$alive" -eq 1 ] || fail "stop killed an Open WebUI listed in docling.pid"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "pid file left"
}

test_start_skips_lms_server_when_up() {
  init_env
  export FAKE_UP_PORTS="1234"
  start_ok
  ! logged '^lms server start' || fail "lms server start although 1234 was up"
}

test_start_rejects_crlf() {
  init_env
  sed $'s/$/\r/' "$STACK_HOME/.env" >"$STACK_HOME/.env.crlf"
  cat "$STACK_HOME/.env.crlf" >"$STACK_HOME/.env"
  rm -f "$STACK_HOME/.env.crlf"
  expect_rejected CRLF
}

test_start_rejects_bad_secret() {
  init_env
  env_drop WEBUI_SECRET_KEY
  expect_rejected 'WEBUI_SECRET_KEY missing or malformed'
  reinit
  env_put WEBUI_SECRET_KEY "$(printf 'a%.0s' $(seq 1 63))"
  expect_rejected 'WEBUI_SECRET_KEY missing or malformed'
  reinit
  env_put WEBUI_SECRET_KEY "$(printf 'A%.0s' $(seq 1 64))"
  expect_rejected 'WEBUI_SECRET_KEY missing or malformed'
}

test_start_rejects_offbox_url() {
  local good='http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1'
  init_env
  export RAG_OPENAI_API_BASE_URL=http://127.0.0.1:1234/v1
  env_drop RAG_OPENAI_API_BASE_URL
  expect_rejected RAG_OPENAI_API_BASE_URL
  reinit
  env_put OPENAI_API_BASE_URLS '"http://127.0.0.1:1234/v1;"'
  expect_rejected OPENAI_API_BASE_URLS
  reinit
  env_put OPENAI_API_BASE_URLS "\"$good;https://api.openai.com/v1\""
  expect_rejected OPENAI_API_BASE_URLS
  reinit
  env_put OPENAI_API_BASE_URLS "\"$good"$'\n'";https://api.openai.com/v1\""
  expect_rejected OPENAI_API_BASE_URLS
  reinit
  env_put RAG_OPENAI_API_BASE_URL "\"http://127.0.0.1:1234/v1"$'\n'"https://api.openai.com/v1\""
  expect_rejected RAG_OPENAI_API_BASE_URL
  reinit
  env_put OPENAI_API_BASE_URLS "\"$good;http://127.0.0.1:1234@remote.example/v1\""
  expect_rejected OPENAI_API_BASE_URLS
  reinit
  env_drop OPENAI_API_BASE_URL
  expect_rejected 'OPENAI_API_BASE_URL '
  reinit
  env_put CONTENT_EXTRACTION_ENGINE tika
  env_put TIKA_SERVER_URL '"http://tika:9998"'
  expect_rejected TIKA_SERVER_URL
  reinit
  env_put TIKA_SERVER_URL '"http://tika:9998"'
  start_ok
  run_stack stop
  rm -rf "$HOME/state" "$FAKE_LOG"
  reinit
  env_put DOCLING_SERVER_URL '"http://docling:5001"'
  expect_rejected 'DOCLING_SERVER_URL must point at http://127.0.0.1'
  reinit
  env_put DOCLING_SERVER_URL '"http://docling:5001"'
  env_put CONTENT_EXTRACTION_ENGINE '""'
  start_ok
}

test_db_missing_is_fine() {
  init_env
  start_ok
  run_stack status
  ! out_has 'WARNING: Open WebUI setting' || fail "warning with no DB: $out"
}

test_start_refuses_offbox_db() {
  init_env
  good_db
  start_ok
  run_stack stop
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset openai.api_base_urls '["http://127.0.0.1:1234/v1","https://api.openai.com/v1"]'
  expect_rejected 'Open WebUI setting openai.api_base_urls points off this laptop'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.openai.api_base_url '"http://192.168.1.5:1234/v1"'
  expect_rejected 'rag.openai.api_base_url'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"tika"'
  expect_rejected 'rag.tika_server_url'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.openai.api_base_url '""'
  expect_rejected 'rag.openai.api_base_url'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"mistral_ocr"'
  expect_rejected 'Open WebUI setting rag.content_extraction_engine'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.reranking_engine '"external"'
  expect_rejected 'rag.reranking_engine'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.embedding_engine '"ollama"'
  expect_rejected 'rag.embedding_engine'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"tika"'
  dbset rag.tika_server_url '"http://127.0.0.1:9998"'
  start_ok
  run_stack stop
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"docling"'
  expect_rejected 'Open WebUI setting rag.docling_server_url points off this laptop'
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"docling"'
  dbset rag.docling_server_url '"http://127.0.0.1:8070"'
  start_ok
}

test_tika_engine_warns_not_refuses() {
  local w='WARNING: documents engine is still Tika, which no longer runs — switch to Docling in Admin → Documents (README: Documents)'
  init_env
  good_db
  dbset rag.content_extraction_engine '"tika"'
  dbset rag.tika_server_url '"http://127.0.0.1:9998"'
  start_ok
  out_has "$w" || fail "no tika warning at start: $out"
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has "$w" || fail "no tika warning in status: $out"
  run_stack stop
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"docling"'
  dbset rag.docling_server_url '"http://127.0.0.1:8070"'
  run_stack status
  ! out_has 'documents engine is still Tika' || fail "warning with docling engine: $out"
  rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db
  dbset rag.content_extraction_engine '"tika"'
  dbset rag.tika_server_url '"http://tika:9998"'
  expect_rejected 'rag.tika_server_url'
}

test_start_refuses_unreadable_db() {
  init_env
  mkdir -p "$STACK_HOME/openwebui/data"
  printf 'not a database' >"$STACK_HOME/openwebui/data/webui.db"
  expect_rejected 'cannot read Open WebUI settings'
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: cannot read Open WebUI settings' || fail "no unreadable warning: $out"
}

test_status_warns_offbox_db() {
  init_env
  good_db
  dbset openai.api_base_urls '["https://api.openai.com/v1"]'
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: Open WebUI setting openai.api_base_urls points off this laptop' || fail "no db warning: $out"
}

SAFE='browser_click,browser_close,browser_console_messages,browser_drag,browser_emulate_media,browser_fill_form,browser_find,browser_handle_dialog,browser_hover,browser_navigate,browser_navigate_back,browser_network_requests,browser_press_key,browser_resize,browser_select_option,browser_snapshot,browser_tabs,browser_take_screenshot,browser_type,browser_wait_for'
good_tools() { dbset tool_server.connections "[{\"url\":\"http://127.0.0.1:8062/mcp\",\"type\":\"mcp\",\"forward_cookies\":false,\"config\":{\"function_name_filter_list\":\"$SAFE\"},\"info\":{\"id\":\"browser\"}}]"; }

test_start_refuses_toolserver_db() {
  init_env
  reset_db; dbset tool_server.connections '[{"url":"https://tools.example.com/mcp","type":"mcp"}]'
    expect_rejected 'tool server https://tools.example.com/mcp points off this laptop'
  reset_db; dbset tool_server.connections '[{"url":"","type":"openapi"}]';  expect_rejected 'points off this laptop'
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","forward_cookies":true}]'
    expect_rejected 'forwards your Open WebUI cookies'
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","type":"mcp"}]'
    expect_rejected 'must allow only the 20 safe tools'                        # no filter list
  reset_db; dbset tool_server.connections "[{\"url\":\"http://127.0.0.1:8062/mcp\",\"config\":{\"function_name_filter_list\":\"$SAFE,browser_evaluate\"}}]"
    expect_rejected 'must allow only the 20 safe tools'                        # risky name added
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":"!browser_run_code_unsafe"}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # block-list form
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":["browser_click","evaluate"]}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # JSON-list form, suffix trick
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062","type":"mcp"}]'
    expect_rejected 'must allow only the 20 safe tools'                        # no path (R1)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:08062/mcp","type":"mcp"}]'
    expect_rejected 'must allow only the 20 safe tools'                        # leading-zero port (R1)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":"browser_click,browser_type\n,browser_evaluate"}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # newline split (R2)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:1/\nhttps://evil.example/","type":"mcp"}]'
    expect_rejected 'points off this laptop'                                   # newline in URL (R2)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":" , "}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # blanks only (R3)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":"browser_click,,browser_type"}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # blank entry (R3)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":"browser_click\u0000,browser_evaluate"}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # NUL byte (R6)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:1/\u0000https://evil.example/","type":"mcp"}]'
    expect_rejected 'points off this laptop'                                   # NUL in URL (R6)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":[]}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # empty JSON list (R7)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":[null]}}]'
    expect_rejected 'must allow only the 20 safe tools'                        # [null] (R7)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","path":"https://evil.example/openapi.json","type":"openapi"}]'
    expect_rejected 'tool server https://evil.example/openapi.json points off this laptop'   # path (R4)
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","forward_cookies":"false"}]'
    expect_rejected 'forwards your Open WebUI cookies'                         # Python truthiness: non-empty string
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","forward_cookies":2}]'
    expect_rejected 'forwards your Open WebUI cookies'
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","path":"http://127.0.0.1:8062/mcp","type":"mcp"}]'
    expect_rejected 'must allow only the 20 safe tools'                        # browser reached through path
  reset_db; dbset tool_server.connections '[{"url":"","type":"openapi"}]'
    expect_rejected 'tool server (empty) points off this laptop'
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","type":"openapi","spec_type":"json","spec":"{}"}]'
    expect_rejected 'tool server http://127.0.0.1:9000 uses a pasted OpenAPI spec'   # spec paths can carry @evil.example
  reset_db; dbset tool_server.connections '[{"url":"https://evil.example/mcp","type":"mcp","x":NaN}]'
    expect_rejected 'points off this laptop'                                   # NaN: json_valid() says no, Python's json.loads says yes
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:8062/mcp","config":{"function_name_filter_list":"browser_click"},"config":{"function_name_filter_list":"browser_evaluate"}}]'
    expect_rejected 'Open WebUI setting tool_server.connections has a duplicated JSON key'   # SQLite reads the first copy, Python the last
  reset_db; dbset tool_server.connections '[{"url":"http://127.0.0.1:9000","url":"https://evil.example/mcp"}]'
    expect_rejected 'has a duplicated JSON key'
  reset_db; dbset models.default_metadata '{"a":1,"a":2}'
    expect_rejected 'Open WebUI setting models.default_metadata has a duplicated JSON key'
  reset_db; dbset ui.default_interface_settings '{"tools":[],"tools":["server:x"]}'
    expect_rejected 'Open WebUI setting ui.default_interface_settings has a duplicated JSON key'
  reset_db; dbmodel 'My Model' '{"toolIds":[],"toolIds":["server:mcp:browser"]}'
    expect_rejected 'model My Model has a duplicated JSON key'
  reset_db; dbuser u1 '{"ui":{"tools":[],"tools":["server:x"]}}'
    expect_rejected 'an account has a duplicated JSON key'
  reset_db; good_tools; dbmodel 'My Model' '{"toolIds":["server:mcp:browser"]}'
    expect_rejected 'model My Model has a tool server on by default'
  reset_db; good_tools; dbset models.default_metadata '{"toolIds":["server:mcp:browser"]}'
    expect_rejected "Open WebUI's default model settings turn a tool server on by default"
  reset_db; good_tools; dbuser u1 '{"ui":{"tools":["server:mcp:browser"]}}'
    expect_rejected 'an account turns a tool server on by default'
  reset_db; good_tools; dbset ui.default_interface_settings '{"tools":["server:mcp:browser"]}'
    expect_rejected "Open WebUI's default interface settings turn a tool server on by default"
  # pass: good entry (string form), a model with a non-server tool id
  reset_db; good_tools; dbmodel m1 '{"toolIds":["my_local_function"]}'; start_ok
  ! out_has 'tool server' || fail "false alarm: $out"
}

# one start_ok per case: the DB passes, with no "tool server" complaint and no "cannot read" error
toolserver_passes() {
  run_stack stop; reset_db; dbset tool_server.connections "$1"; start_ok
  ! out_has 'tool server' || fail "false alarm for $1: $out"
  ! out_has 'cannot read' || fail "cannot read for $1: $out"
}

test_start_accepts_toolserver_db() {
  init_env
  reset_db
  local arr
  arr=$(printf '"%s",' ${SAFE//,/ }); arr="[${arr%,}]"
  toolserver_passes '[]'
  toolserver_passes '[{"url":"http://127.0.0.1:9000","type":"openapi","spec_type":"url","path":"openapi.json"}]'
  toolserver_passes '[{"url":"http://127.0.0.1:9000/mcp","type":"mcp","forward_cookies":false}]'   # not the browser: no filter list needed
  toolserver_passes '[{"url":"http://127.0.0.1:9000","forward_cookies":0}]'
  toolserver_passes 'null'
  toolserver_passes '[1]'
  toolserver_passes '["x"]'
  toolserver_passes '["http://a",{"url":"http://127.0.0.1:9000"}]'
  toolserver_passes "[{\"url\":\"http://127.0.0.1:8062/mcp\",\"config\":{\"function_name_filter_list\":$arr}}]"
  toolserver_passes '[{"url":"http://127.0.0.1:9000","path":"openapi.json","type":"openapi"}]'
  toolserver_passes "[{\"url\":\"http://127.0.0.1:08062/x\",\"config\":{\"function_name_filter_list\":\" $(printf %s "$SAFE" | sed 's/,/ , /g') \"}}]"
  # other empty/odd shapes of the checked settings
  run_stack stop; reset_db; dbset tool_server.connections '""'; dbset models.default_metadata '[]'; dbset ui.default_interface_settings 'null'
  dbmodel m2 'null'; dbmodel m3 '{"toolIds":[1]}'; dbmodel m4 'not json'; dbuser u2 '{"ui":{"tools":[]}}'; dbuser u3 'bad'
  start_ok; ! out_has 'tool server' || fail "false alarm: $out"
}

test_status_warns_toolserver_db() {
  init_env
  good_db
  dbset tool_server.connections '[{"url":"https://x.example/mcp"}]'
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: tool server https://x.example/mcp points off this laptop' || fail "no tool server warning: $out"
}

test_start_rejects_toolserver_env() {
  init_env; env_put TOOL_SERVER_CONNECTIONS "'[]'"; expect_rejected TOOL_SERVER_CONNECTIONS
  reinit; start_ok
}

test_status_warns_empty_data_dir() {
  init_env; env_drop DATA_DIR; run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: cannot read Open WebUI settings' || fail "no warning: $out"
}

test_db_wal_after_clean_stop() {
  init_env
  good_db
  [ "$(xxd -s 18 -l 2 -p "$STACK_HOME/openwebui/data/webui.db")" = 0202 ] || fail "fixture DB is not in WAL mode"
  [ ! -e "$STACK_HOME/openwebui/data/webui.db-wal" ] && [ ! -e "$STACK_HOME/openwebui/data/webui.db-shm" ] || fail "-wal/-shm present"
  start_ok
  run_stack status
  ! out_has 'cannot read' || fail "WAL fallback failed: $out"
}

test_db_nonempty_wal_no_fallback() {
  init_env
  good_db
  local db="$STACK_HOME/openwebui/data/webui.db"
  # a non-empty but unreadable -wal (mode 000): plain open still fails, immutable ignores the WAL and would read stale settings
  printf x >"$db-wal"; chmod 000 "$db-wal"
  ! /usr/bin/sqlite3 -readonly "$db" 'select 1 from config' >/dev/null 2>&1 || fail "fixture: plain open should still fail"
  /usr/bin/sqlite3 -readonly "file:$db?immutable=1" 'select 1 from config' >/dev/null 2>&1 || fail "fixture: immutable open should work"
  expect_rejected 'cannot read Open WebUI settings'
}

test_start_rejects_bad_searxng_secret() {
  init_env; env_drop SEARXNG_SECRET
  expect_rejected 'SEARXNG_SECRET missing or malformed'
  out_has "openssl rand -hex 32" || fail "no fix command: $out"
  out_has "$STACK_HOME/.env" || fail "fix command lacks the absolute .env path: $out"
  reinit; env_put SEARXNG_SECRET "$(printf 'b%.0s' $(seq 1 63))"; expect_rejected 'SEARXNG_SECRET missing or malformed'
  reinit; env_put SEARXNG_SECRET "$(printf 'C%.0s' $(seq 1 64))"; expect_rejected 'SEARXNG_SECRET missing or malformed'
  ! out_has CCCCCCCC || fail "secret printed"
}

test_start_rejects_offbox_websearch_env() {
  init_env; env_put WEB_SEARCH_ENGINE google;            expect_rejected WEB_SEARCH_ENGINE
  reinit;   env_put WEB_LOADER_ENGINE firecrawl;         expect_rejected WEB_LOADER_ENGINE
  reinit;   env_put SEARXNG_QUERY_URL '"https://searx.example/search?q=<query>"'; expect_rejected SEARXNG_QUERY_URL
  reinit;   env_put ENABLE_LOCAL_WEB_FETCH true;         expect_rejected ENABLE_LOCAL_WEB_FETCH
  reinit;   env_put ENABLE_RAG_LOCAL_WEB_FETCH TRUE;     expect_rejected ENABLE_RAG_LOCAL_WEB_FETCH
  reinit;   env_put DEFAULT_MODEL_METADATA "'{}'";       expect_rejected DEFAULT_MODEL_METADATA
  reinit;   env_put DEFAULT_INTERFACE_SETTINGS "'{}'";   expect_rejected DEFAULT_INTERFACE_SETTINGS
  reinit;   env_put WEB_LOADER_ENGINE safe_web;          start_ok   # env.example defaults also pass (init_env + start_ok)
}

test_searxng_secret_stays_out_of_openwebui() {   # Open WebUI and purge source .env with set -a
  init_env
  grep -q '^SEARXNG_SECRET=' "$STACK_HOME/.env" || fail "no secret to test"
  start_ok
  wait_for_file "$FAKE_ENV"; wait_for_file "$HOME/fake_python.env"
  ! grep -q '^SEARXNG_SECRET=' "$FAKE_ENV" || fail "secret reached open-webui"
  ! grep -q '^SEARXNG_SECRET=' "$HOME/fake_python.env" || fail "secret reached purge"
}

# reset_db: drop the DB and fake state so the next reject case starts clean.
reset_db() { rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db; }

test_start_refuses_websearch_db() {   # one case per block, DB rebuilt with good_db between; every reject runs before any start_ok
  init_env
  good_db
  dbset web.search.engine '"google"'
  expect_rejected 'Open WebUI setting web.search.engine points off this laptop'
  reset_db; dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '"https://searx.example/search?q=<query>"'
  expect_rejected 'web.search.searxng_query_url'
  reset_db; dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '""'
  expect_rejected 'web.search.searxng_query_url'
  reset_db; dbset web.loader.engine '"firecrawl"'
  expect_rejected 'web.loader.engine'
  reset_db; dbmodel 'My Model' '{"defaultFeatureIds":["web_search"]}'
  expect_rejected 'model My Model has Web Search on by default'
  reset_db; dbuser u1 '{"ui":{"webSearch":"always"}}'
  expect_rejected 'an account has Web Search set to Always'
  reset_db; dbset models.default_metadata '{"defaultFeatureIds":["web_search"]}'
  expect_rejected "Open WebUI's default model settings have Web Search on by default"
  reset_db; dbset ui.default_interface_settings '{"webSearch":"always"}'
  expect_rejected "Open WebUI's default interface settings set Web Search to Always"
  # pass cases, all in one DB, then start_ok:
  reset_db
  dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '"http://127.0.0.1:8888/search?q=<query>"'
  dbset web.loader.engine '"safe_web"'
  dbmodel m1 '{"capabilities":{"web_search":true}}'; dbmodel m2 'not json'
  dbuser u2 '{"ui":{"webSearch":"default"}}'; dbuser u3 'not json'
  dbset models.default_metadata '{"defaultFeatureIds":["image_generation"],"capabilities":{"vision":true}}'
  dbset ui.default_interface_settings '{"webSearch":"default","theme":"dark"}'
  start_ok
  ! out_has 'points off this laptop' || fail "global defaults leaked into the URL check: $out"
  # engine "" with a remote query URL: URL ignored unless engine is searxng
  run_stack stop; reset_db
  dbset web.search.engine '""'; dbset web.search.searxng_query_url '"https://x.example"'
  start_ok
  # Open WebUI's legacy null seeds pass
  run_stack stop; reset_db
  dbset web.search.engine 'null'; dbset web.loader.engine 'null'; dbset models.default_metadata 'null'
  start_ok
}

test_status_warns_websearch_db() {
  init_env; good_db
  dbset web.loader.engine '"tavily"'; dbmodel m1 '{"defaultFeatureIds":["web_search"]}'
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: Open WebUI setting web.loader.engine points off this laptop' || fail "$out"
  out_has 'WARNING: model m1 has Web Search on by default' || fail "$out"
  dbset ui.default_interface_settings '{"webSearch":"always"}'; run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has "WARNING: Open WebUI's default interface settings set Web Search to Always" || fail "$out"
}

test_start_rejects_remote_code() {
  init_env
  env_drop RAG_RERANKING_MODEL_TRUST_REMOTE_CODE
  expect_rejected RAG_RERANKING_MODEL_TRUST_REMOTE_CODE
  reinit
  env_put RAG_RERANKING_MODEL_TRUST_REMOTE_CODE True
  expect_rejected RAG_RERANKING_MODEL_TRUST_REMOTE_CODE
}

test_start_rejects_offbox_engines_env() {
  init_env
  env_put CONTENT_EXTRACTION_ENGINE mistral_ocr
  expect_rejected "CONTENT_EXTRACTION_ENGINE must be 'docling' or empty (got 'mistral_ocr')"
  reinit
  env_put RAG_EMBEDDING_ENGINE ollama
  expect_rejected RAG_EMBEDDING_ENGINE
  reinit
  env_put RAG_RERANKING_ENGINE external
  expect_rejected RAG_RERANKING_ENGINE
  reinit
  env_put CONTENT_EXTRACTION_ENGINE '""'
  start_ok
  run_stack stop
  rm -rf "$HOME/state" "$FAKE_LOG"
  reinit
  start_ok
  run_stack stop
  rm -rf "$HOME/state" "$FAKE_LOG"
  reinit
  env_put CONTENT_EXTRACTION_ENGINE tika
  env_put TIKA_SERVER_URL '"http://127.0.0.1:9998"'
  start_ok
}

test_start_requires_docling_key() {
  init_env; env_drop DOCLING_API_KEY
  expect_rejected 'DOCLING_API_KEY missing or malformed'
  out_has "printf '\\nDOCLING_API_KEY=%s\\n' \"\$(openssl rand -hex 32)\" >> \"$STACK_HOME/.env\"" || fail "no fix command: $out"
  reinit; env_put DOCLING_API_KEY abc; expect_rejected 'DOCLING_API_KEY missing or malformed'
  ! out_has abc || fail "key printed"
  reinit; env_put DOCLING_API_KEY "$(printf 'b%.0s' $(seq 1 63))"; expect_rejected 'DOCLING_API_KEY missing or malformed'
  ! out_has bbbbbbbb || fail "key printed"
  reinit; env_put DOCLING_API_KEY "$(printf 'C%.0s' $(seq 1 64))"; expect_rejected 'DOCLING_API_KEY missing or malformed'
  ! out_has CCCCCCCC || fail "key printed"
}

test_start_rejects_bad_mode() {
  init_env
  chmod 644 "$STACK_HOME/.env"
  expect_rejected 'mode 600'
}

test_start_rejects_privacy_off() {
  init_env
  env_drop OFFLINE_MODE
  expect_rejected OFFLINE_MODE
  reinit
  env_drop CORS_ALLOW_ORIGIN
  expect_rejected CORS_ALLOW_ORIGIN
  reinit
  env_put OFFLINE_MODE False
  expect_rejected OFFLINE_MODE
  reinit
  env_put CORS_ALLOW_ORIGIN '"*"'
  expect_rejected CORS_ALLOW_ORIGIN
  reinit
  env_drop DATA_DIR
  expect_rejected DATA_DIR
  reinit; env_put DATABASE_URL '"postgres://x"'; expect_rejected DATABASE_URL
  reinit; env_put DATABASE_TYPE postgresql; expect_rejected DATABASE_TYPE
}

test_start_refuses_wildcard_lmstudio() {
  init_env
  export FAKE_LSOF_PORT=1234
  local data up
  for up in "" "1234"; do
    for data in "$LMS_WILD" "$LMS_V4$NL$LMS_WILD" "$LMS_WILD$NL$LMS_V4"; do
      rm -rf "$HOME/state" "$FAKE_LOG"
      export FAKE_UP_PORTS="$up" FAKE_LSOF="$HEADER$NL$data"
      run_stack start
      [ "$rc" -eq 1 ] || fail "start exited $rc (up='$up' data='$data'): $out"
      out_has 'LM Studio listens beyond this laptop' || fail "no wildcard message: $out"
      no_launch
    done
  done
}

test_start_refuses_busy_port() {
  init_env
  export FAKE_LSOF_PORT=8060 FAKE_LSOF="$HEADER$NL$NODE_8060"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'port 8060 in use by node' || fail "no busy-port message: $out"
  out_has 'kill 501' || fail "no kill hint: $out"
  no_launch
}

test_start_reports_early_exit() {
  init_env
  printf '#!/bin/bash\necho boom\nexit 1\n' >"$T/boom"
  chmod +x "$T/boom"
  export OPENWEBUI_BIN="$T/boom"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'openwebui exited at start' || fail "no early-exit message: $out"
  out_has boom || fail "log tail missing: $out"
  [ ! -e "$STACK_HOME/run/openwebui.pid" ] || fail "pid file left behind"
}

test_status_up_when_running() {
  init_env
  export FAKE_UP_PORTS="1234 8060 8050 8051 8070 8888 8062 8063"
  start_ok
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc"
  out_re '^openwebui +up +127\.0\.0\.1:8060$' || fail "openwebui not up: $out"
  out_re '^docling +up +127\.0\.0\.1:8070$' || fail "docling not up: $out"
  logged '^curl .*127.0.0.1:8070/health' || fail "docling health not probed"
  out_re '^searxng +up +127\.0\.0\.1:8888$' || fail "searxng not up: $out"
  logged '^curl .*127.0.0.1:8888/healthz' || fail "searxng health not probed"
  out_re '^chrome +up +127\.0\.0\.1:8063 \(browser window\)$' || fail "chrome not up: $out"
  logged '^curl .*127.0.0.1:8063/json/version' || fail "chrome not probed"
  out_re '^browser +up +127\.0\.0\.1:8062$' || fail "browser not up: $out"
  logged '^curl .*127.0.0.1:8062/mcp' || fail "browser not probed"
  out_re '^watcher +up' || fail "watcher not up: $out"
  out_re '^lmstudio +up +127\.0\.0\.1:1234$' || fail "lmstudio not up: $out"
  out_re '^splash +up +127\.0\.0\.1:8050 \(not managed by stack\)$' || fail "splash not up: $out"
  out_re '^bonsai +up +127\.0\.0\.1:8051 \(not managed by stack\)$' || fail "bonsai not up: $out"
  out_re '^embedding +loaded' || fail "embedding not loaded: $out"
  export FAKE_UP_PORTS="1234 8060 8050"
  run_stack status
  out_re '^splash +up' || fail "splash not up (2nd): $out"
  out_re '^bonsai +down' || fail "bonsai not down: $out"
}

test_status_starting() {
  init_env
  export FAKE_UP_PORTS="1234"
  start_ok
  run_stack status
  out_re '^openwebui +starting' || fail "not starting: $out"
  out_re '^docling +starting' || fail "docling not starting: $out"
  out_re '^searxng +starting' || fail "searxng not starting: $out"
  out_re '^chrome +starting' || fail "chrome not starting: $out"
  out_re '^browser +starting' || fail "browser not starting: $out"
}

test_status_warns_bionic() {
  export FAKE_BIONIC=1
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc"
  out_has 'WARNING: Bionic is running' || fail "no bionic warning: $out"
}

test_garbage_pid_file() {
  mkdir -p "$STACK_HOME/run"
  local content svc
  for content in "" abc; do
    for svc in openwebui docling searxng chrome browser watcher; do
      printf '%s' "$content" >"$STACK_HOME/run/$svc.pid"
      run_stack status
      out_re "^$svc +down" || fail "garbage $svc pid '$content' not down: $out"
      run_stack stop
      [ "$rc" -eq 0 ] || fail "stop exited $rc for '$content': $out"
      [ ! -e "$STACK_HOME/run/$svc.pid" ] || fail "$svc pid file left for '$content'"
    done
  done
}

test_without_stack_home_env() {
  local t
  t=$(mktemp -d) || fail "mktemp failed"
  trap 'pkill -f "$t/fakes/open-webui serve" 2>/dev/null; pkill -f "$T/fakes/open-webui serve" 2>/dev/null; pkill -f "$t/fakes/docling-serve" 2>/dev/null; pkill -f "$T/fakes/docling-serve" 2>/dev/null; pkill -f "$t/fakes/searxng-python" 2>/dev/null; pkill -f "$T/fakes/searxng-python" 2>/dev/null; pkill -f "$t/fakes/chrome" 2>/dev/null; pkill -f "$T/fakes/chrome" 2>/dev/null; pkill -f "$t/fakes/node" 2>/dev/null; pkill -f "$T/fakes/node" 2>/dev/null; pkill -f "$t/stack _watch" 2>/dev/null; rm -rf "$t" "$T"' EXIT
  cp "$REPO/stack" "$REPO/env.example" "$REPO/purge.py" "$REPO/unused-files.sql" "$t/" || fail "cp failed"
  mkdir -p "$t/searxng" && cp "$REPO/searxng/settings.yml" "$t/searxng/" || fail "cp settings.yml failed"
  mkdir -p "$t/browser/node_modules/@playwright/mcp" && : >"$t/browser/node_modules/@playwright/mcp/cli.js" || fail "cli.js failed"
  mkdir -p "$t/docling/models" || fail "docling/models failed"
  export OW_LOADER="$t/ow_loader_main.py" OW_RETRIEVAL="$t/ow_retrieval.py"
  printf '%s\ndef docling_pages(j):\n    pass\n' "$PATCH_MARKER" >"$OW_LOADER"
  printf '%s\ndef can_merge_chunks(a, b):\n    pass\n' "$PATCH_MARKER" >"$OW_RETRIEVAL"
  unset STACK_HOME
  export HOME="$t"
  (cd / && "$t/stack" init) >/dev/null 2>&1 || fail "init failed"
  [ -f "$t/.env" ] || fail ".env not in script dir"
  [ ! -e /.env ] && [ ! -e /logs ] && [ ! -e /run ] || fail "something was created in /"
  (cd / && "$t/stack" start) >/dev/null 2>&1 || fail "start failed"
  [ -e "$t/run/openwebui.pid" ] || fail "no pid file in script dir"
  [ -e "$t/logs/openwebui.log" ] || fail "no log in script dir"
  (cd / && "$t/stack" stop) >/dev/null 2>&1 || fail "stop failed"
}

test_stale_pid_is_ignored() {
  init_env
  export FAKE_UP_PORTS="1234 8060"
  mkdir -p "$STACK_HOME/run"
  local p
  sleep 0 & p=$!; wait $p
  echo "$p" >"$STACK_HOME/run/openwebui.pid"
  run_stack status
  out_re '^openwebui +down' || fail "stale pid not down: $out"
  start_ok
  wait_for_file "$FAKE_ENV"
  [ "$(cat "$STACK_HOME/run/openwebui.pid")" != "$p" ] || fail "pid file not replaced"
  logged '^open-webui serve ' || fail "open-webui not launched"
}

test_foreign_pid_is_not_killed() {
  export FAKE_UP_PORTS="1234 8060"
  mkdir -p "$STACK_HOME/run"
  sleep 30 >/dev/null 2>&1 &
  local p=$! alive=0
  echo "$p" >"$STACK_HOME/run/openwebui.pid"
  echo "$p" >"$STACK_HOME/run/docling.pid"
  echo "$p" >"$STACK_HOME/run/searxng.pid"
  echo "$p" >"$STACK_HOME/run/chrome.pid"
  echo "$p" >"$STACK_HOME/run/browser.pid"
  echo "$p" >"$STACK_HOME/run/watcher.pid"
  run_stack status
  local status_out=$out
  run_stack stop
  kill -0 "$p" 2>/dev/null && alive=1
  { kill "$p"; wait "$p"; } 2>/dev/null
  grep -Eq '^openwebui +down' <<<"$status_out" || fail "foreign pid not down: $status_out"
  grep -Eq '^docling +down' <<<"$status_out" || fail "foreign docling pid not down: $status_out"
  grep -Eq '^searxng +down' <<<"$status_out" || fail "foreign searxng pid not down: $status_out"
  grep -Eq '^chrome +down' <<<"$status_out" || fail "foreign chrome pid not down: $status_out"
  grep -Eq '^browser +down' <<<"$status_out" || fail "foreign browser pid not down: $status_out"
  grep -Eq '^watcher +down' <<<"$status_out" || fail "foreign watcher pid not down: $status_out"
  [ "$rc" -eq 0 ] || fail "stop exited $rc"
  [ "$alive" -eq 1 ] || fail "stop killed the foreign process"
  [ ! -e "$STACK_HOME/run/openwebui.pid" ] || fail "pid file left behind"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "docling pid file left behind"
  [ ! -e "$STACK_HOME/run/searxng.pid" ] || fail "searxng pid file left behind"
  [ ! -e "$STACK_HOME/run/chrome.pid" ] || fail "chrome pid file left behind"
  [ ! -e "$STACK_HOME/run/browser.pid" ] || fail "browser pid file left behind"
  [ ! -e "$STACK_HOME/run/watcher.pid" ] || fail "watcher pid file left behind"
}

test_start_fails_when_lmstudio_never_answers() {
  init_env
  export FAKE_LMS_NEVER_READY=1 STACK_WAIT_SECS=3
  local s=$SECONDS
  run_stack start
  [ $((SECONDS - s)) -le 5 ] || fail "took $((SECONDS - s))s"
  [ "$rc" -eq 1 ] || fail "start exited $rc: $out"
  out_has 'did not answer on 1234' || fail "no timeout message: $out"
  no_launch
  [ "$(curls_after_start)" -ge 2 ] || fail "did not poll after lms server start"
}

test_start_waits_for_slow_lmstudio() {
  init_env
  export FAKE_LMS_READY_AFTER=3 STACK_WAIT_SECS=10
  start_ok
  wait_for_file "$FAKE_ENV"
  logged '^open-webui serve ' || fail "open-webui not launched"
  [ "$(curls_after_start)" -ge 3 ] || fail "did not poll for LM Studio"
}

test_stop_kills_and_leaves_lmstudio() {
  init_env
  start_ok
  local p
  p=$(cat "$STACK_HOME/run/openwebui.pid")
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
  ! kill -0 "$p" 2>/dev/null || fail "open-webui still alive"
  [ ! -e "$STACK_HOME/run/openwebui.pid" ] || fail "pid file left"
  ! logged '^lms server stop' || fail "lms server stop called"
  ! logged '^lms unload' || fail "lms unload called"
}

test_status_loopback_warning() {
  export FAKE_LSOF_PORT=1234 FAKE_LSOF="$HEADER$NL$LMS_WILD"
  run_stack status
  out_has 'WARNING: lmstudio listens beyond this laptop' || fail "no lmstudio warning: $out"
  [[ $out != *'WARNING: openwebui'* && $out != *'WARNING: docling'* && $out != *'WARNING: searxng'* && $out != *'WARNING: splash'* && $out != *'WARNING: bonsai'* ]] || fail "extra warning: $out"
  export FAKE_LSOF="$HEADER$NL$LMS_V4$NL$LMS_WILD"
  run_stack status
  out_has 'WARNING: lmstudio listens beyond this laptop' || fail "no warning (wild second): $out"
  export FAKE_LSOF="$HEADER$NL$LMS_WILD$NL$LMS_V4"
  run_stack status
  out_has 'WARNING: lmstudio listens beyond this laptop' || fail "no warning (wild first): $out"
  export FAKE_LSOF="$HEADER$NL$LMS_V4$NL$LMS_V6"
  run_stack status
  [[ $out != *WARNING* ]] || fail "warning for loopback-only listeners: $out"
  export FAKE_LSOF_PORT=8051 FAKE_LSOF="$HEADER$NL$BONSAI_WILD"
  run_stack status
  out_has 'WARNING: bonsai listens beyond this laptop' || fail "no bonsai warning: $out"
  export FAKE_LSOF_PORT=8070 FAKE_LSOF="$HEADER$NL$DOCLING_WILD"
  run_stack status
  out_has 'WARNING: docling listens beyond this laptop' || fail "no docling warning: $out"
  export FAKE_LSOF_PORT=8888 FAKE_LSOF="$HEADER$NL$SEARXNG_WILD"
  run_stack status
  out_has 'WARNING: searxng listens beyond this laptop' || fail "no searxng warning: $out"
  [[ $out != *'WARNING: openwebui'* && $out != *'WARNING: docling'* && $out != *'WARNING: lmstudio'* && $out != *'WARNING: splash'* && $out != *'WARNING: bonsai'* ]] || fail "extra warning: $out"
  export FAKE_LSOF_PORT=8062 FAKE_LSOF="$HEADER$NL$BROWSER_WILD"
  run_stack status
  out_has 'WARNING: browser listens beyond this laptop' || fail "no browser warning: $out"
  [[ $out != *'WARNING: openwebui'* && $out != *'WARNING: docling'* && $out != *'WARNING: searxng'* && $out != *'WARNING: lmstudio'* && $out != *'WARNING: chrome'* ]] || fail "extra warning (browser): $out"
  export FAKE_LSOF_PORT=8063 FAKE_LSOF="$HEADER$NL$CHROME_WILD"
  run_stack status
  out_has 'WARNING: chrome listens beyond this laptop' || fail "no chrome warning: $out"
  [[ $out != *'WARNING: openwebui'* && $out != *'WARNING: docling'* && $out != *'WARNING: searxng'* && $out != *'WARNING: lmstudio'* && $out != *'WARNING: browser'* ]] || fail "extra warning (chrome): $out"
}

test_status_survives_no_listeners() {
  export FAKE_UP_PORTS=""
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  local s
  for s in openwebui docling searxng chrome browser watcher lmstudio splash bonsai; do
    out_re "^$s +down" || fail "$s not down: $out"
  done
  out_re '^embedding +unknown' || fail "embedding not unknown: $out"
}

test_logs_docling() {
  mkdir -p "$STACK_HOME/logs"
  printf 'docling-line\n' >"$STACK_HOME/logs/docling.log"
  run_stack logs docling
  [ "$rc" -eq 0 ] || fail "logs docling exited $rc: $out"
  out_has docling-line || fail "no docling log line: $out"
}

test_logs_searxng() {
  mkdir -p "$STACK_HOME/logs"
  printf 'searxng-line\n' >"$STACK_HOME/logs/searxng.log"
  run_stack logs searxng
  [ "$rc" -eq 0 ] || fail "logs searxng exited $rc: $out"
  out_has searxng-line || fail "no searxng log line: $out"
}

test_logs_browser() {
  mkdir -p "$STACK_HOME/logs"
  local s
  for s in chrome browser; do
    printf '%s-line\n' "$s" >"$STACK_HOME/logs/$s.log"
    run_stack logs "$s"
    [ "$rc" -eq 0 ] || fail "logs $s exited $rc: $out"
    out_has "$s-line" || fail "no $s log line: $out"
  done
}

test_logs_watcher() {
  mkdir -p "$STACK_HOME/logs"
  printf 'watcher-line\n' >"$STACK_HOME/logs/watcher.log"
  run_stack logs watcher
  [ "$rc" -eq 0 ] || fail "logs watcher exited $rc: $out"
  out_has watcher-line || fail "no watcher log line: $out"
}

test_logs_unknown_service() {
  run_stack logs nope
  [ "$rc" -eq 2 ] || fail "logs nope exited $rc"
  run_stack logs
  [ "$rc" -eq 2 ] || fail "logs (no arg) exited $rc"
}

test_stop_with_no_run_dir() {
  run_stack stop
  [ "$rc" -eq 0 ] || fail "stop exited $rc: $out"
}

# --- Module 2c: watcher ---
test_start_launches_watcher() {
  init_env
  start_ok
  [ -e "$STACK_HOME/run/watcher.pid" ] || fail "no watcher pid file"
  ps -p "$(cat "$STACK_HOME/run/watcher.pid")" -o command= | grep -q 'stack _watch' || fail "watcher pid is not a stack _watch"
  run_stack status
  out_re '^watcher +up' || fail "watcher not up: $out"
  start_ok
  out_has 'watcher already running' || fail "no 'watcher already running': $out"
}

test_watcher_reloads_embedding() {
  init_env
  export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1
  start_ok
  rm -f "$HOME/state/emb"
  wait_count '^lms load ' 2
  wait_grep '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} embedding model loaded$' "$STACK_HOME/logs/watcher.log"
  log_only 'embedding model loaded'
  run_stack stop
}

test_watcher_restarts_server() {
  init_env
  export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 STACK_WAIT_SECS=3 FAKE_LMS_READY_AFTER=2
  start_ok
  sleep 4
  rm -f "$HOME/state/up.1234" "$HOME/state/emb"
  wait_count '^lms server start' 2
  wait_count '^lms load ' 2
  wait_grep 'LM Studio server started' "$STACK_HOME/logs/watcher.log"
  ! grep -q 'did not answer' "$STACK_HOME/logs/watcher.log" || fail "watcher timed out on script-start SECONDS"
  log_only 'LM Studio server started' 'embedding model loaded'
  run_stack stop
}

test_watcher_idle_when_app_closed() {
  init_env
  export STACK_WATCH_SECS=1
  start_ok
  rm -f "$HOME/state/emb" "$HOME/state/up.1234"
  local n
  n=$(count_log '^pgrep -x LM Studio')
  wait_count '^pgrep -x LM Studio' $((n + 2))
  [ "$(count_log '^lms load ')" -eq 1 ] || fail "watcher loaded the model with the app closed"
  [ "$(count_log '^lms server start')" -eq 1 ] || fail "watcher started the server with the app closed"
  [ ! -s "$STACK_HOME/logs/watcher.log" ] || fail "idle tick wrote to the log"
  run_stack stop
}

test_watcher_idle_with_bionic() {
  init_env
  mkdir -p "$STACK_HOME/logs"
  FAKE_BIONIC=1 FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 "$STACK_HOME/stack" _watch >>"$STACK_HOME/logs/watcher.log" 2>&1 &
  local p=$!
  wait_count '^pgrep -x Bionic' 2
  kill -0 "$p" || fail "watcher died"
  kill "$p"; wait "$p" 2>/dev/null
  ! logged '^lms ' || fail "lms was called with Bionic running"
  [ ! -s "$STACK_HOME/logs/watcher.log" ] || fail "watcher wrote to the log with Bionic running"
}

test_watcher_refuses_wildcard() {
  init_env
  export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 FAKE_UP_PORTS=1234 FAKE_LSOF_PORT=1234 FAKE_LSOF="$HEADER$NL$LMS_WILD"
  mkdir -p "$STACK_HOME/logs"
  "$STACK_HOME/stack" _watch >>"$STACK_HOME/logs/watcher.log" 2>&1 &
  local p=$!
  wait_grep 'listens beyond this laptop' "$STACK_HOME/logs/watcher.log"
  kill -0 "$p" || fail "watcher died"
  kill "$p"; wait "$p" 2>/dev/null
  ! logged '^lms load ' || fail "watcher loaded the model behind a wildcard listener"
  log_only 'LM Studio listens beyond this laptop .*'
}

test_stop_kills_watcher() {
  init_env
  start_ok
  local p sp n=20
  p=$(cat "$STACK_HOME/run/watcher.pid")
  sp=
  while [ -z "$sp" ] && [ "$n" -gt 0 ]; do sp=$(/usr/bin/pgrep -P "$p" sleep | head -n 1); [ -n "$sp" ] || sleep 0.1; n=$((n - 1)); done
  [ -n "$sp" ] || fail "no sleep child"
  run_stack stop
  ! kill -0 "$p" 2>/dev/null || fail "watcher still alive"
  [ ! -e "$STACK_HOME/run/watcher.pid" ] || fail "watcher pid file left"
  ! /usr/bin/pgrep -f "$STACK_HOME/stack _watch" >/dev/null || fail "a stack _watch process is left"
  n=20
  while kill -0 "$sp" 2>/dev/null && [ "$n" -gt 0 ]; do sleep 0.1; n=$((n - 1)); done
  ! kill -0 "$sp" 2>/dev/null || fail "sleep child still alive"
}

# --- Module 2b: file cleanup (purge) ---
purge_calls() { count_log '^python -I purge.py$'; }

test_start_runs_purge_before_openwebui() {
  init_env
  mkdir -p "$HOME/state"
  echo 'purge: removed 2 files (1.5 MB), 2 search indexes' >"$HOME/state/purge_out"
  export DATABASE_URL=postgres://x HTTPS_PROXY=http://proxy.example:3128 secret=sentinel
  start_ok
  out_has 'purge: removed 2 files' || fail "no purge summary: $out"
  local a b
  a=$(grep -n '^python -I purge.py$' "$FAKE_LOG" | head -n 1 | cut -d: -f1)
  b=$(grep -n '^open-webui serve ' "$FAKE_LOG" | head -n 1 | cut -d: -f1)
  [ -n "$a" ] && [ -n "$b" ] || fail "purge or open-webui call missing from fake.log"
  [ "$a" -lt "$b" ] || fail "purge ran after open-webui was launched"
  wait_for_file "$HOME/fake_python.env"
  grep -qxF 'FROM_INIT_PY=true' "$HOME/fake_python.env" || fail "FROM_INIT_PY missing in purge env"
  grep -qx 'WEBUI_SECRET_KEY=.*' "$HOME/fake_python.env" || fail ".env not sourced for purge"
  ! grep -q '^DATABASE_URL=' "$HOME/fake_python.env" || fail "DATABASE_URL leaked into purge"
  ! grep -q '^HTTPS_PROXY=' "$HOME/fake_python.env" || fail "HTTPS_PROXY leaked into purge"
  ! grep -q '^secret=' "$HOME/fake_python.env" || fail "caller variable leaked into purge"
}

test_start_skips_purge_when_openwebui_running() {
  init_env
  start_ok
  start_ok
  [ "$(purge_calls)" -eq 1 ] || fail "purge ran $(purge_calls) times, want 1"
}

test_start_continues_when_purge_fails() {
  init_env
  mkdir -p "$HOME/state"
  echo 1 >"$HOME/state/purge_rc"
  start_ok
  out_has 'WARNING: file cleanup failed, see logs/purge.log' || fail "no purge warning: $out"
  [ -e "$STACK_HOME/run/openwebui.pid" ] || fail "open-webui not started after purge failure"
}

test_start_shows_summary_of_partial_purge() {
  init_env
  mkdir -p "$HOME/state"
  echo 'purge: removed 1 files (0.1 MB), 0 search indexes' >"$HOME/state/purge_out"
  echo 1 >"$HOME/state/purge_rc"
  start_ok
  out_has 'purge: removed 1 files' || fail "partial summary hidden: $out"
  out_has 'WARNING: file cleanup failed' || fail "no warning: $out"
}

test_purge_refuses_while_running() {
  init_env
  start_ok
  run_stack purge
  [ "$rc" -eq 1 ] || fail "purge exited $rc, want 1: $out"
  out_has 'Open WebUI is running — stop it first: ./stack stop' || fail "no refusal: $out"
  [ "$(purge_calls)" -eq 1 ] || fail "purge was called again while running"
}

test_purge_refuses_foreign_listener() {
  init_env
  export FAKE_LSOF_PORT=8060 FAKE_LSOF="$HEADER$NL$NODE_8060"
  run_stack purge
  [ "$rc" -eq 1 ] || fail "purge exited $rc, want 1: $out"
  out_has 'Open WebUI is running — stop it first: ./stack stop' || fail "no refusal: $out"
  ! logged '^python ' || fail "purge ran behind a foreign listener"
}

test_purge_requires_env() {
  run_stack purge
  [ "$rc" -eq 1 ] || fail "purge exited $rc, want 1: $out"
  out_has 'run ./stack init first' || fail "no init hint: $out"
}

test_purge_checks_env() {
  init_env
  echo 'DATABASE_URL=postgres://x' >>"$STACK_HOME/.env"
  run_stack purge
  [ "$rc" -eq 1 ] || fail "purge exited $rc, want 1: $out"
  out_has 'DATABASE_URL must not be set' || fail "check_env skipped: $out"
  ! logged '^python ' || fail "purge ran with a bad .env"
}

test_purge_runs_and_prints() {
  init_env
  mkdir -p "$HOME/state"
  echo 'purge: removed 1 files (0.1 MB), 1 search indexes' >"$HOME/state/purge_out"
  run_stack purge
  [ "$rc" -eq 0 ] || fail "purge exited $rc: $out"
  out_has 'purge: removed 1 files' || fail "no summary: $out"
  echo 1 >"$HOME/state/purge_rc"
  run_stack purge
  [ "$rc" -eq 1 ] || fail "failing purge exited $rc, want 1: $out"
  out_has 'file cleanup failed, see logs/purge.log' || fail "no failure message: $out"
}

test_purge_silent_when_nothing() {
  init_env
  run_stack purge
  [ "$rc" -eq 0 ] || fail "purge exited $rc: $out"
  [ -z "$out" ] || fail "output not empty: $out"
}

# unused_schema: the tables/columns unused-files.sql reads, added to the DB made by good_db/mkdb.
unused_schema() {
  /usr/bin/sqlite3 "$STACK_HOME/openwebui/data/webui.db" "
    create table file(id text, meta text);
    create table chat(id text, chat text, meta text);
    create table chat_file(chat_id text, file_id text);
    create table knowledge(id text, data text, meta text);
    create table knowledge_file(knowledge_id text, file_id text);
    create table channel(id text);
    create table channel_file(channel_id text, file_id text);
    create table chat_message(content text, output text, files text, sources text, embeds text, meta text, data text);
    create table note(data text, meta text);
    create table folder(items text, meta text, data text);
    create table message(content text, data text, meta text);
    alter table model add column params text;
    alter table user add column profile_image_url text;
    alter table user add column profile_banner_image_url text;
    alter table user add column info text;
    create table prompt(content text, data text, meta text);
    create table skill(content text, data text, meta text);
    create table memory(content text, meta text);
    create table shared_chat(chat text);
    create table model_history(snapshot text);
    create table prompt_history(snapshot text);
    create table skill_history(snapshot text);
    create table tool_history(snapshot text);
    create table function_history(snapshot text);
    create table tool(content text, specs text, meta text, valves text);
    create table function(content text, meta text, valves text);
    insert into chat(id, chat, meta) values ('c1', '{}', '{}');
    insert into file(id, meta) values ('11111111-1111-1111-1111-111111111111', '{\"size\": 1572864}');
    insert into chat_file(chat_id, file_id) values ('gone', '11111111-1111-1111-1111-111111111111');
    insert into file(id, meta) values ('22222222-2222-2222-2222-222222222222', '{\"size\": 100}');
    insert into chat_file(chat_id, file_id) values ('c1', '22222222-2222-2222-2222-222222222222');
  " >/dev/null || fail "unused_schema: sqlite3 failed"
  rm -f "$STACK_HOME/openwebui/data/webui.db-wal" "$STACK_HOME/openwebui/data/webui.db-shm"
}

test_status_notes_unused_files() {
  init_env
  good_db
  unused_schema
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'note: 1 unused files (1.5 MB) will be removed at the next ./stack start' || fail "no unused-files note: $out"
}

test_status_no_note_without_tables() {
  init_env
  good_db
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  ! out_has 'note:' || fail "unexpected note: $out"
  # good_db leaves the engine empty, so the engine line is the only warning
  [ "$(grep -c '^WARNING' <<<"$out")" -eq 1 ] || fail "want exactly one warning: $out"
  out_has 'WARNING: documents engine is not Docling' || fail "unexpected warning: $out"
}

test_status_no_note_without_db() {
  init_env
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  ! out_has 'note:' || fail "unexpected note: $out"
}

test_status_no_note_when_all_used() {
  init_env
  good_db
  unused_schema
  /usr/bin/sqlite3 "$STACK_HOME/openwebui/data/webui.db" "update chat_file set chat_id = 'c1' where chat_id = 'gone';" || fail "update failed"
  rm -f "$STACK_HOME/openwebui/data/webui.db-wal" "$STACK_HOME/openwebui/data/webui.db-shm"
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  ! out_has 'note:' || fail "unexpected note: $out"
}

test_logs_purge() {
  mkdir -p "$STACK_HOME/logs"
  printf 'purge-line\n' >"$STACK_HOME/logs/purge.log"
  run_stack logs purge
  [ "$rc" -eq 0 ] || fail "logs purge exited $rc: $out"
  out_has purge-line || fail "no purge log line: $out"
}

# --- Module 2d.1: Docling params and engine warnings ---
GOOD_PARAMS='{"ocr_engine":"ocrmac","ocr_lang":["ar-SA","en-US"]}'
# dparams_db [PARAMS]: fresh DB with engine docling (loopback URL, so start is not refused) and optional saved params.
dparams_db() {
  reset_db
  dbset rag.content_extraction_engine '"docling"'
  dbset rag.docling_server_url '"http://127.0.0.1:8070"'
  [ -z "${1:-}" ] || dbset rag.docling_params "$1"
  return 0
}
status_ok() { run_stack status; [ "$rc" -eq 0 ] || fail "status exited $rc: $out"; }
# expect_params_warn PARAMS PROBLEM: status warns with exactly this problem
expect_params_warn() {
  dparams_db "$1"; status_ok
  out_has "WARNING: Docling params: $2 — use {\"ocr_engine\": \"ocrmac\", \"ocr_lang\": [\"ar-SA\", \"en-US\"]} in Admin → Documents (README: Documents)" || fail "no '$2' warning for $1: $out"
}

test_docling_params_good_no_warning() {
  init_env
  dparams_db "$GOOD_PARAMS"; status_ok
  ! out_has 'Docling params' || fail "warning for good params: $out"
  dparams_db '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA","en-US"],"force_ocr":false}'; status_ok
  ! out_has 'Docling params' || fail "warning with force_ocr false: $out"
  dparams_db '"{\"ocr_engine\":\"ocrmac\",\"ocr_lang\":[\"ar-SA\",\"en-US\"]}"'; status_ok
  ! out_has 'Docling params' || fail "warning for string-wrapped params: $out"
  start_ok
  ! out_has 'Docling params' || fail "start warned for good params: $out"
}

test_docling_params_bad_warns() {
  init_env
  expect_params_warn '{"ocr_engine":"easyocr","ocr_lang":["ar-SA"]}' 'ocr_engine must be "ocrmac"'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA"],"ocr_preset":"easyocr"}' 'ocr_preset is not allowed'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["en-US","ar-SA"]}' 'ocr_lang must start with "ar-SA"'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":"ar-SA,en-US"}' 'ocr_lang must start with "ar-SA"'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA"],"force_ocr":true}' 'force_ocr must be false'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA"],"force_ocr":"true"}' 'force_ocr must be false'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA"],"to_formats":["md"]}' 'to_formats is not allowed'
  expect_params_warn '{}' 'ocr_engine must be "ocrmac"'
  expect_params_warn '{"ocr_engine":"ocrmac"}' 'ocr_lang must start with "ar-SA"'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":[]}' 'ocr_lang must start with "ar-SA"'
  expect_params_warn '{"ocr_engine":"ocrmac","ocr_lang":["ar-SA"],"ocr_engine":"easyocr"}' 'duplicated key ocr_engine'
}

test_docling_params_malformed_warns() {
  init_env
  dparams_db 'not json'
  status_ok
  out_has 'WARNING: Docling params: not a JSON object' || fail "no malformed warning: $out"
  start_ok
  out_has 'WARNING: Docling params: not a JSON object' || fail "no malformed warning at start: $out"
  logged '^open-webui ' || fail "open-webui was not launched"
}

test_docling_params_env_fallback() {
  init_env
  rm -rf "$STACK_HOME/openwebui/data"
  env_put DOCLING_PARAMS "'{\"ocr_engine\":\"ocrmac\",\"ocr_lang\":[\"en-US\"]}'"
  status_ok
  out_has 'WARNING: Docling params: ocr_lang must start with "ar-SA"' || fail "no .env fallback warning: $out"
  # a single quote inside the JSON must not break the SQL
  local sq="'"
  env_put DOCLING_PARAMS "${sq}{\"ocr_engine\":\"o${sq}\"${sq}\"${sq}cr\"}${sq}"
  grep -q "o'\"'\"'cr" "$STACK_HOME/.env" || fail "test .env line has no single quote"
  status_ok
  out_has 'WARNING: Docling params: ' || fail "no warning for a quoted value: $out"
  ! out_has 'rror' || fail "sqlite error shown: $out"
  start_ok
  out_has 'WARNING: Docling params: ' || fail "no warning at start for a quoted value: $out"
  ! out_has 'rror' || fail "sqlite error shown at start: $out"
  reinit
  status_ok
  ! out_has 'Docling params' || fail "env.example's own value warned: $out"
}

test_docling_params_at_start() {
  init_env
  dparams_db '{"ocr_engine":"easyocr","ocr_lang":["ar-SA"]}'
  start_ok
  out_has 'WARNING: Docling params: ocr_engine must be "ocrmac"' || fail "no warning at start: $out"
}

test_documents_engine_not_docling_warns() {
  init_env
  reset_db; status_ok
  out_has 'WARNING: documents engine is not Docling — citations have no page numbers (README: Documents)' || fail "no engine warning: $out"
  dbset rag.content_extraction_engine '"tika"'; status_ok
  ! out_has 'documents engine is not Docling' || fail "engine warning for Tika: $out"
  out_has 'documents engine is still Tika' || fail "no Tika warning: $out"
  dparams_db "$GOOD_PARAMS"; status_ok
  ! out_has 'documents engine is not Docling' || fail "engine warning for Docling: $out"
  ! out_has 'Docling params' || fail "params warning for good params: $out"
}

# --- Module 2d.1: start waits for Docling ---
test_start_waits_for_docling() {
  init_env
  mkdir -p "$HOME/state"; echo 3 >"$HOME/state/ready_after.8070"
  STACK_DOCLING_WAIT_SECS=20 run_stack start
  [ "$rc" -eq 0 ] || fail "start exited $rc: $out"
  out_has 'waiting for docling (about 40 s)' || fail "no wait line: $out"
  out_has 'docling ready' || fail "no ready line: $out"
  logged '^curl .*127.0.0.1:8070/health' || fail "docling health never polled"
}

test_start_docling_still_starting() {
  init_env
  STACK_DOCLING_WAIT_SECS=2 run_stack start
  [ "$rc" -eq 0 ] || fail "start exited $rc: $out"
  out_has 'docling still starting — check ./stack status' || fail "no still-starting line: $out"
  ! out_has 'docling ready' || fail "docling reported ready: $out"
}

test_start_docling_dies_while_waiting() {
  init_env
  export DOCLING_BIN="$FAKES/docling-serve-dies"
  STACK_DOCLING_WAIT_SECS=20 run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc, want 1: $out"
  out_has 'waiting for docling' || fail "died before the wait began: $out"
  out_has 'docling exited at start' || fail "no exit message: $out"
  [ ! -e "$STACK_HOME/run/docling.pid" ] || fail "docling pid file left"
}

test_start_no_wait_when_docling_running() {
  init_env
  start_ok
  STACK_DOCLING_WAIT_SECS=20 run_stack start
  [ "$rc" -eq 0 ] || fail "second start exited $rc: $out"
  out_has 'docling already running' || fail "no already-running line: $out"
  ! out_has 'waiting for docling' || fail "waited for a running docling: $out"
}

test_lock_refuses_second_run() {
  init_env
  mkdir -p "$STACK_HOME/run"
  /usr/bin/lockf -k -s -t 10 "$STACK_HOME/run/stack.lock" sleep 30 &
  lp=$!
  # holder cleanup first, so a failed assertion can't leak lockf/sleep
  trap 'pkill -P "$lp" 2>/dev/null; kill "$lp" 2>/dev/null; pkill -f "$T/fakes/open-webui serve" 2>/dev/null; pkill -f "$T/fakes/docling-serve" 2>/dev/null; pkill -f "$T/fakes/searxng-python" 2>/dev/null; pkill -f "$T/fakes/chrome" 2>/dev/null; pkill -f "$T/fakes/node" 2>/dev/null; pkill -f "$T/stack_home/stack _watch" 2>/dev/null; rm -rf "$T"' EXIT
  local n=50 held=
  while [ "$n" -gt 0 ]; do
    /usr/bin/lockf -k -s -t 0 "$STACK_HOME/run/stack.lock" true && rc=0 || rc=$?
    if [ "$rc" -eq 75 ]; then held=1; break; fi
    sleep 0.1; n=$((n - 1))
  done
  [ -n "$held" ] || fail "lock holder never took the lock"
  run_stack purge
  [ "$rc" -eq 1 ] || fail "purge exited $rc, want 1: $out"
  out_has 'another ./stack start or purge is running' || fail "no lock message for purge: $out"
  run_stack start
  [ "$rc" -eq 1 ] || fail "start exited $rc, want 1: $out"
  out_has 'another ./stack start or purge is running' || fail "no lock message for start: $out"
  ! logged '^python ' || fail "purge ran under a held lock"
  ! logged '^open-webui ' || fail "open-webui launched under a held lock"
  pkill -P "$lp"; kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null
  run_stack purge
  [ "$rc" -eq 0 ] || fail "purge exited $rc after the lock was released: $out"
}

# --- runner ---
if [ -n "${1:-}" ]; then tests=("$1"); else tests=($(compgen -A function | grep '^test_' | sort)); fi
failed=0
for t in ${tests[@]+"${tests[@]}"}; do
  tmp_out=$(mktemp)
  ( setup; "$t" ) >"$tmp_out" 2>&1
  code=$?
  if [ "$code" -eq 0 ]; then echo "PASS $t"; else echo "FAIL $t: $(cat "$tmp_out")"; failed=1; fi
  rm -f "$tmp_out"
done
exit "$failed"
