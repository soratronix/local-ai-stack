# Module 3 — Web search (SearXNG) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./stack` runs SearXNG on 127.0.0.1:8888 for Open WebUI's per-chat web search, and its privacy check refuses web-search settings that send data to outside services or switch search on by default.

**Architecture:** SearXNG is a native `stack`-managed service like Tika (git clone + its own venv, `spawn`, pid file, status row, log). The existing `check_env` (.env) and `db_offbox` (webui.db) privacy checks gain the web-search keys, a per-model default check and a per-account "Always" check.

**Tech Stack:** bash 3.2 (`stack`, `tests/test_stack.sh` with fakes), macOS `/usr/bin/sqlite3` (JSON1 verified), SearXNG (git master, Python 3.12, `python -P -m searx.webapp` — `-P` keeps STACK_HOME off `sys.path`), Open WebUI 0.13.5.

**Spec:** `docs/design/03-websearch.md` — the "Revisions approved by owner (2026-12-13)" section overrides the lines above it.

## Global Constraints

- Everything listens on 127.0.0.1 only; SearXNG on port **8888**.
- Never read, print or log `.env` secrets; secrets are checked only inside an `env -i /bin/bash -c` clean shell (pattern at `stack:91`).
- Services start under `CLEAN_ENV` via `spawn` (`stack:74-83`); nothing from the caller's shell (e.g. proxy vars) reaches them.
- Allowed values: `web.search.engine` / `WEB_SEARCH_ENGINE` ∈ {empty, `searxng`}; `web.loader.engine` / `WEB_LOADER_ENGINE` ∈ {empty, `safe_web`}; SearXNG query URL must match `URL_RE` (`stack:14`); `ENABLE_LOCAL_WEB_FETCH` and `ENABLE_RAG_LOCAL_WEB_FETCH` must not be `true` (any case).
- Pop-up text (verbatim): `Search terms leave this laptop. Any sensitive files in this chat? If yes, cancel and research in a new chat.`
- Only Sonnet writes code. No git commits by implementers — Stage 6 commits on branch `module3-websearch` (from `module2b-file-cleanup`, commit `1711d2e`).
- Tests: `/bin/bash tests/test_stack.sh [test_name]` (harness runs `set -u` only: every assertion needs `|| fail`). Full suite also `openwebui/.venv/bin/python -m unittest tests.test_purge` (must stay 25/25 OK; nothing here touches it).
- Never run `./stack` against the real install except in the Task 3 gate.

## Review Focus

1. Owner's existing `.env` has no `SEARXNG_SECRET` → `start` refuses with a copy-paste command that adds one, and never prints any secret. (Task 1: `test_start_rejects_bad_searxng_secret`)
2. A model id with a space, or a model row whose `meta` is not valid JSON → correct message / no "cannot read settings" failure. (Task 1: `test_start_refuses_websearch_db`)
3. Port 8888 is Jupyter's default — a foreign listener there → refuse with a kill hint, launch nothing. (Task 2: `test_start_refuses_busy_searxng_port`)
4. Proxy variables or `WEBUI_SECRET_KEY` must not reach SearXNG's environment. (Task 2: `test_start_launches_searxng`)
5. SearXNG dies at launch (bad install/settings) → `start` reports it with the log tail and removes its pid file. (Task 2: `test_start_reports_searxng_early_exit`)

---

### Task 1: Privacy checks for web search (`check_env`, `db_offbox`, `init`)

**Files:**
- Modify: `stack` — `cmd_init` (19-31), `check_env` (86-118), `db_offbox` (141-162), its two callers in `cmd_start` (211-215) and `cmd_status` (300-308)
- Modify: `env.example`, `README.md` (line 17 bullet)
- Test: `tests/test_stack.sh` — fixtures `mkdb` (154-158), `unused_schema` (965-993), new tests

**Interfaces:**
- Produces: `db_offbox` new output contract — each output line is a complete, user-readable problem sentence (no `WARNING:` prefix); return codes unchanged (1 = DB unreadable, 0 otherwise; missing DB = 0 with no output). Callers: `cmd_start` does `die "${bad%%$'\n'*}"`; `cmd_status` prints `WARNING: $line` per line.
- Produces: `.env` key `SEARXNG_SECRET` (64 lowercase hex), consumed by Task 2's launch.
- Sentences (exact):
  - config rows: `Open WebUI setting <key> points off this laptop (<raw value>) — fix it in Admin settings` (existing tests match the prefix `Open WebUI setting <key> points off this laptop`).
  - model rows: `model <id> has Web Search on by default — untick it in Admin → Models → <id> → Default Features (if it isn't listed, start that model's server first)`
  - account row: `an account has Web Search set to Always — set it back to Default in Settings → Interface`
  - global model default (`models.default_metadata`): `Open WebUI's default model settings have Web Search on by default — untick it in Admin → Settings → Models`
  - global interface default (`ui.default_interface_settings`): `Open WebUI's default interface settings set Web Search to Always — set it to Default`
  - secret: `SEARXNG_SECRET missing or malformed — add one with: printf '\nSEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" >> "<STACK_HOME>/.env"` (leading `\n`: safe if `.env` lacks a final newline) — `<STACK_HOME>` is the expanded absolute path (stack may be run from any directory); `$(...)` is printed literally, not expanded. Test: `out_has "$STACK_HOME/.env"`.

- [ ] **Step 1: Update fixtures, then write the failing tests**

Fixtures:
- `mkdb` also creates `model(id text primary key, meta json)` and `user(id text primary key, settings json)`.
- `unused_schema` must no longer `create table model` / `create table user` (they now exist); instead `alter table model add column params text;` and `alter table user add column profile_image_url text; … profile_banner_image_url text; … info text;`. `test_status_notes_unused_files` must still pass.
- New helpers: `dbmodel ID META` (insert or replace into model) and `dbuser ID SETTINGS`; both `rm -f` the -wal/-shm like `dbset`.

Tests (each `init_env` first; use `expect_rejected`, `reinit`, `env_put`, `env_drop`, `good_db`, `start_ok` as existing tests do; reset the DB between cases like `test_start_refuses_offbox_db` does):

```bash
# extend test_init_creates_env
s2=$(sed -n 's/^SEARXNG_SECRET=//p' "$STACK_HOME/.env")
[[ $s2 =~ ^[0-9a-f]{64}$ ]] || fail "bad SEARXNG_SECRET"
[ "$s2" != "$secret" ] || fail "SEARXNG_SECRET reuses WEBUI_SECRET_KEY"
! grep -q '__SEARXNG_SECRET__' "$STACK_HOME/.env" || fail "searxng placeholder left"
# and add to the key loop: SEARXNG_SECRET ENABLE_WEB_SEARCH WEB_SEARCH_ENGINE SEARXNG_QUERY_URL ENABLE_WEB_SEARCH_CONFIRMATION WEB_SEARCH_CONFIRMATION_CONTENT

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

test_start_refuses_websearch_db() {   # one case per block, DB rebuilt with good_db between
  dbset web.search.engine '"google"'                                   → expect_rejected 'Open WebUI setting web.search.engine points off this laptop'
  dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '"https://searx.example/search?q=<query>"' → expect_rejected 'web.search.searxng_query_url'
  dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '""'   → expect_rejected 'web.search.searxng_query_url'
  dbset web.loader.engine '"firecrawl"'                                → expect_rejected 'web.loader.engine'
  dbmodel 'My Model' '{"defaultFeatureIds":["web_search"]}'            → expect_rejected 'model My Model has Web Search on by default'
  dbuser u1 '{"ui":{"webSearch":"always"}}'                            → expect_rejected 'an account has Web Search set to Always'
  dbset models.default_metadata '{"defaultFeatureIds":["web_search"]}' → expect_rejected "Open WebUI's default model settings have Web Search on by default"
  dbset ui.default_interface_settings '{"webSearch":"always"}'        → expect_rejected "Open WebUI's default interface settings set Web Search to Always"
  # pass cases, all in one DB, then start_ok:
  dbset web.search.engine '"searxng"'; dbset web.search.searxng_query_url '"http://127.0.0.1:8888/search?q=<query>"'
  dbset web.loader.engine '"safe_web"'
  dbmodel m1 '{"capabilities":{"web_search":true}}'; dbmodel m2 'not json'
  dbuser u2 '{"ui":{"webSearch":"default"}}'; dbuser u3 'not json'
  dbset models.default_metadata '{"defaultFeatureIds":["image_generation"],"capabilities":{"vision":true}}'
  dbset ui.default_interface_settings '{"webSearch":"default","theme":"dark"}'
  start_ok
  ! out_has 'points off this laptop' || fail "global defaults leaked into the URL check: $out"
  # and: engine '""' with searxng_query_url '"https://x.example"' → start_ok (URL ignored unless engine is searxng)
  # and: Open WebUI's legacy null seeds pass — web.search.engine 'null', web.loader.engine 'null', models.default_metadata 'null' → start_ok
  # (accepted: engine searxng + query URL null also passes — no tokens, nothing can leak; "" stays refused like rag.openai.api_base_url)
}

test_status_warns_websearch_db() {
  init_env; good_db
  dbset web.loader.engine '"tavily"'; dbmodel m1 '{"defaultFeatureIds":["web_search"]}'
  run_stack status
  [ "$rc" -eq 0 ] || fail "status exited $rc: $out"
  out_has 'WARNING: Open WebUI setting web.loader.engine points off this laptop' || fail "$out"
  out_has 'WARNING: model m1 has Web Search on by default' || fail "$out"
  dbset ui.default_interface_settings '{"webSearch":"always"}'; run_stack status
  out_has "WARNING: Open WebUI's default interface settings set Web Search to Always" || fail "$out"
}
```
(The `→` lines are shorthand for one reset-set-assert block each; write them as real bash.)

- [ ] **Step 2: Run them to see them fail**

Run: `/bin/bash tests/test_stack.sh test_init_creates_env; for t in test_start_rejects_bad_searxng_secret test_start_rejects_offbox_websearch_env test_searxng_secret_stays_out_of_openwebui test_start_refuses_websearch_db test_status_warns_websearch_db; do /bin/bash tests/test_stack.sh $t; done`
Expected: all FAIL (no SEARXNG_SECRET in .env; checks absent).

- [ ] **Step 3: Implement**

- `env.example`: append (values quoted — `<` would otherwise be a shell redirect when `.env` is sourced):
  ```
  SEARXNG_SECRET=__SEARXNG_SECRET__
  ENABLE_WEB_SEARCH=True
  WEB_SEARCH_ENGINE=searxng
  SEARXNG_QUERY_URL="http://127.0.0.1:8888/search?q=<query>"
  ENABLE_WEB_SEARCH_CONFIRMATION=True
  WEB_SEARCH_CONFIRMATION_CONTENT="Search terms leave this laptop. Any sensitive files in this chat? If yes, cancel and research in a new chat."
  ```
- `cmd_init`: a second `openssl rand -hex 32` replaces `__SEARXNG_SECRET__` (it does not contain `__SECRET__`, so order doesn't matter).
- Open WebUI launch (`stack:231`) and `purge_run` (`stack:138`): add `unset SEARXNG_SECRET;` right after `set +a;` so the SearXNG secret reaches neither.
- `check_env`: a second clean-shell regex check for `SEARXNG_SECRET` with the exact sentence above (`die` it; the secret never enters the script). Then via `env_get`: `WEB_SEARCH_ENGINE` ∈ {"", searxng}; `WEB_LOADER_ENGINE` ∈ {"", safe_web}; `SEARXNG_QUERY_URL` empty or `URL_RE`; for `ENABLE_LOCAL_WEB_FETCH ENABLE_RAG_LOCAL_WEB_FETCH`: refuse if lowercased value (`tr '[:upper:]' '[:lower:]'`, bash 3.2) is `true`; `DEFAULT_MODEL_METADATA` and `DEFAULT_INTERFACE_SETTINGS` must be empty (they seed `models.default_metadata` / `ui.default_interface_settings` on a fresh `DATA_DIR`, `config.py:1714,1731`), message e.g. `DEFAULT_MODEL_METADATA must not be set in .env (set defaults in Admin)`. Messages name the key and the value, e.g. `WEB_SEARCH_ENGINE must be 'searxng' or empty (got 'google')`.
- `db_offbox` SQL adds to the config `where`:
  ```sql
  or (key = 'web.search.engine' and value not in ('""', '"searxng"'))
  or (key = 'web.search.searxng_query_url'
      and (select value from config where key = 'web.search.engine') = '"searxng"')
  or (key = 'web.loader.engine' and value not in ('""', '"safe_web"'))
  ```
  and two `union all` parts:
  ```sql
  union all select 'model', id from model
    where exists (select 1 from json_each(case when json_valid(meta) then meta else '{}' end, '$.defaultFeatureIds')
                  where value = 'web_search')
  union all select 'user', 1
    where exists (select 1 from user
                  where json_extract(case when json_valid(settings) then settings else '{}' end, '$.ui.webSearch') = 'always')
  ```
  and two more for the global defaults (Stage 2 R1; `utils/models.py:367-384`, `routers/users.py:60-72,489-495`) —
  **not** in the config `where`, or the URL-token loop would print every JSON string:
  ```sql
  union all select 'model_default', 1 from config c where c.key = 'models.default_metadata'
    and exists (select 1 from json_each(case when json_valid(c.value) then c.value else '{}' end, '$.defaultFeatureIds') j where j.value = 'web_search')
  union all select 'user_default', 1 from config where key = 'ui.default_interface_settings'
    and json_extract(case when json_valid(value) then value else '{}' end, '$.webSearch') = 'always'
  ```
  (Verified on macOS `/usr/bin/sqlite3` 3.51.0: prints `model My Model`, `user 1`, `model_default 1`, `user_default 1`; non-JSON `meta`/`settings`
  rows are skipped, not errors — `json_valid` in a plain `AND` is not guaranteed to short-circuit, hence the `case`.)
  In the row loop, `model <id>`, `user 1`, `model_default 1` and `user_default 1` rows print their sentence (id = everything after the first space) and skip the URL token check; config rows keep today's token check and print the config sentence. Replace the `ponytail:` comment at 142 with one naming what is checked.
- Callers: `cmd_start` → `die "${bad%%$'\n'*}"`; `cmd_status` → `echo "WARNING: $line"`.
- `README.md` line 17: replace "Other Admin settings (Ollama connections, tool servers, web search, image generation, audio) are not checked; keep them off." with the web-search checks (engine SearXNG on 127.0.0.1 only, built-in page loader only, no model, and no global model default, with Web Search on by default; no account, and no global interface default, with Web Search "Always"; local-address fetching off) and "Other Admin settings (Ollama connections, tool servers, image generation, audio) are not checked; keep them off." Also note that `start` and `purge` both refuse an existing `.env` without `SEARXNG_SECRET` and print the command that adds it. README line 3 "nothing leaves the machine" becomes: "Nothing leaves the machine, except web-search terms and the result pages fetched for them, and only from a chat where you switch web search on."

- [ ] **Step 4: Run the new tests, then the whole suite**

Run: the Step 2 command, then `/bin/bash tests/test_stack.sh 2>&1 | grep -v '^PASS'`
Expected: new tests PASS; the full-suite filter prints nothing (all PASS, including `test_status_notes_unused_files`, `test_start_refuses_offbox_db`, `test_status_warns_offbox_db`).

---

### Task 2: SearXNG service in `stack`

**Files:**
- Create: `searxng/settings.yml`, `tests/fakes/searxng-python` (executable)
- Modify: `stack` — new `SEARXNG_PY` after line 10, `pid_live` (46-50), `cmd_start`, `cmd_status`, `cmd_logs` (330)
- Modify: `.gitignore` (add `searxng/src/`, `searxng/.venv/`, `tests/__pycache__/`), `README.md` (command list lines 5-10, new "Web search" bullets)
- Test: `tests/test_stack.sh` — `setup` (21-36), `no_launch` (104-111), new tests

**Interfaces:**
- Consumes: `.env` `SEARXNG_SECRET` (Task 1; `init_env` provides it in tests).
- Produces: `SEARXNG_PY="${SEARXNG_PY:-$STACK_HOME/searxng/.venv/bin/python}"`; service name `searxng`; files `run/searxng.pid`, `logs/searxng.log`.

- [ ] **Step 1: Fake, harness, failing tests**

`tests/fakes/searxng-python`:
```bash
#!/bin/bash
echo "searxng-python $*" >>"$HOME/fake.log"
env >"$HOME/fake_searxng.env.tmp"; mv "$HOME/fake_searxng.env.tmp" "$HOME/fake_searxng.env"
exec -a "$0 $*" sleep 300
```
Create `searxng/settings.yml` now (content in Step 3; it is a data file, needed by the harness before any stack change).
Harness: `setup` exports `SEARXNG_PY="$FAKES/searxng-python"`, runs `mkdir -p "$STACK_HOME/searxng"` and copies `searxng/settings.yml` there (`|| fail`); its trap also `pkill -f "$T/fakes/searxng-python"` — and so do the replacement traps in `test_without_stack_home_env` and `test_lock_refuses_second_run`. `test_without_stack_home_env` builds its own dir (`tests/test_stack.sh:620`): it must also `mkdir -p "$t/searxng"` and copy `"$REPO/searxng/settings.yml"` there, or its `start` dies "SearXNG not installed" (Stage 2 R4). `no_launch` also asserts no `run/searxng.pid` and `! logged '^searxng-python '`. Add `SEARXNG_WILD='python3 4242 user 5u IPv4 0x6 0t0 TCP *:8888 (LISTEN)'` and `JUPYTER_8888='python3 4242 user 5u IPv4 0x6 0t0 TCP 127.0.0.1:8888 (LISTEN)'` next to the other lsof lines.

Tests:
```bash
test_start_launches_searxng() {
  init_env; export HTTPS_PROXY=http://proxy.example:3128
  start_ok
  wait_for_file "$HOME/fake_searxng.env"
  logged '^searxng-python -P -m searx.webapp$' || fail "not launched as -P -m searx.webapp"
  grep -qx 'SEARXNG_BIND_ADDRESS=127.0.0.1' "$HOME/fake_searxng.env" || fail bind
  grep -qx 'SEARXNG_PORT=8888' "$HOME/fake_searxng.env" || fail port
  grep -qx 'FLASK_SKIP_DOTENV=1' "$HOME/fake_searxng.env" || fail dotenv
  grep -qx "SEARXNG_SETTINGS_PATH=$STACK_HOME/searxng/settings.yml" "$HOME/fake_searxng.env" || fail settings
  [ "$(sed -n 's/^SEARXNG_SECRET=//p' "$HOME/fake_searxng.env")" = "$(sed -n 's/^SEARXNG_SECRET=//p' "$STACK_HOME/.env")" ] || fail secret
  ! grep -q '^WEBUI_SECRET_KEY=\|^HTTPS_PROXY=' "$HOME/fake_searxng.env" || fail "leaked env"
  [ -s "$STACK_HOME/run/searxng.pid" ] || fail "no pid file"
}
test_start_requires_searxng()          # SEARXNG_PY="$T/missing" → expect_rejected 'SearXNG not installed'; then the fake SEARXNG_PY but settings.yml removed → same
test_start_refuses_busy_searxng_port() # mirror test_start_refuses_busy_tika_port: FAKE_LSOF_PORT=8888, $JUPYTER_8888 → 'port 8888 in use by python3', 'kill 4242', no_launch
test_start_refuses_wildcard_searxng()  # mirror test_start_refuses_wildcard_tika: $SEARXNG_WILD → 'port 8888 listens beyond this laptop', no_launch
test_start_reports_searxng_early_exit()# mirror test_start_reports_tika_early_exit with SEARXNG_PY="$T/boom" → 'searxng exited at start', 'boom', no run/searxng.pid
test_stop_kills_searxng()              # mirror test_stop_kills_tika
test_logs_searxng()                    # mirror test_logs_tika with logs/searxng.log
```
Extend: `test_start_is_idempotent` (second start prints `searxng already running`, `count_log '^searxng-python '` stays 1); `test_status_up_when_running` (8888 in `FAKE_UP_PORTS` → `out_re '^searxng +up +127\.0\.0\.1:8888$'`, and `logged '^curl .*127.0.0.1:8888/healthz'`); `test_status_loopback_warning` (8888 wildcard → `WARNING: searxng listens beyond this laptop`, and its "no extra warning" line covers searxng); add a searxng case to `test_status_survives_no_listeners`, `test_garbage_pid_file`, `test_foreign_pid_is_not_killed` and `test_status_starting` (searxng row `starting` when the pid is live but `/healthz` is down). Read each mirrored test first and keep its assertion style.

- [ ] **Step 2: Run them to see them fail**

Run: `for t in test_start_launches_searxng test_start_requires_searxng test_start_refuses_busy_searxng_port test_start_refuses_wildcard_searxng test_start_reports_searxng_early_exit test_stop_kills_searxng test_logs_searxng test_start_is_idempotent test_status_up_when_running test_status_loopback_warning test_status_survives_no_listeners test_garbage_pid_file test_foreign_pid_is_not_killed test_status_starting; do /bin/bash tests/test_stack.sh $t; done`
Expected: FAIL (no searxng service).

- [ ] **Step 3: Implement**

- `pid_live`: `searxng) case $cmd in *"$SEARXNG_PY -P -m searx.webapp"*) return 0 ;; esac ;;`
- `cmd_start`, mirroring Tika's lines in the same order: the install check below; `listen_addrs 8888` → `die "port 8888 listens beyond this laptop ($bad) — stop that program first"`; `pid_live run/searxng.pid searxng` → `echo "searxng already running"`; `need_free_port 8888` in the port block; spawn right after Tika's:
  ```bash
  spawn searxng /bin/bash -c '. ./.env; export SEARXNG_SECRET SEARXNG_SETTINGS_PATH="$1" SEARXNG_BIND_ADDRESS=127.0.0.1 SEARXNG_PORT=8888 FLASK_SKIP_DOTENV=1; exec "$0" -P -m searx.webapp' "$SEARXNG_PY" "$STACK_HOME/searxng/settings.yml"
  ```
  (`FLASK_SKIP_DOTENV=1`: Flask's `app.run()` would otherwise load `./.env` — all of STACK_HOME's secrets — if python-dotenv were ever installed.)
  (`.env` sourced **without** `set -a`, so only `SEARXNG_SECRET` is exported; add `searxng` to `$spawned` so the existing liveness loop covers it.
  The path is passed as `$1`, not built from `$PWD`: under `env -i` the child's `$PWD` is the resolved `/private/var/...` path (Stage 2 R2).
  Deliberate deviation from the spec's "read with `env_get`": sourcing `.env` inside the child keeps the secret out of the script entirely.)
- Install check also requires the settings file: `[ -x "$SEARXNG_PY" ] && [ -r searxng/settings.yml ] || die "SearXNG not installed — see README (Web search)"` (without it SearXNG falls back to HTML-only defaults and Open WebUI's JSON queries fail). The harness `setup` copies `searxng/settings.yml` into `$STACK_HOME/searxng/`.
- `cmd_status`: a `searxng` row after `tika` — `starting` when `pid_live`, `up` when `curl … http://127.0.0.1:8888/healthz` answers, else `down`; address `127.0.0.1:8888`. Add `searxng:8888` to the loopback loop at line 295.
- `cmd_logs`: accept `searxng`.
- `searxng/settings.yml` (created in Step 1) contents:
  ```yaml
  # SearXNG settings for local-ai-stack. Secret, bind address and port come from ./stack (env).
  use_default_settings:
    engines:
      keep_only:          # owner decision 2026-12-14 (second O1-A): only these receive search terms
        - duckduckgo
        - brave
  engines:                # merges with keep_only (searx/settings_loader.py): brave ships disabled: true
    - name: brave
      disabled: false
  general:
    debug: false
  server:
    limiter: false
    public_instance: false
    image_proxy: false
  plugins: {}             # Stage 3 r2: replaces the default plugin list wholesale; tracker_url_remover's init()
                          # downloads ClearURLs rules at startup even when inactive. Open WebUI's JSON queries need no plugins.
  search:
    formats:
      - html
      - json
  ```
- `README.md`: `start`/`stop` lines mention SearXNG (127.0.0.1:8888); `logs` line gains `searxng`; a "Web search" block: install steps (Task 3 Step 1, as commands), the `SEARXNG_SECRET` command for an existing `.env`, Admin → Web Search settings (engine searxng, the query URL, confirmation on with the pop-up text), "keep Default Features → Web Search unticked on every model and Settings → Interface → Web Search on Default", the usage rule "no web search in chats with sensitive files", that `logs/searxng.log` can hold search URLs from engine errors (local; delete it if needed), a line "if `start` refuses because a model has Web Search on by default but its Web Search capability is off, switch the capability on, untick Default Features → Web Search, then switch it off again", and extend the line-16 bullet ("If `status` shows openwebui `down`…") to searxng (`./stack logs searxng`).

- [ ] **Step 4: Run the new tests, then everything**

Run: the Step 2 loop, then `/bin/bash tests/test_stack.sh 2>&1 | grep -v '^PASS'` and `openwebui/.venv/bin/python -m unittest tests.test_purge 2>&1 | tail -1`
Expected: all PASS (empty filter output), `OK`.

---

### Task 3: Install SearXNG and live gate (orchestrator + owner, after Stage 5)

No product code. Runs only after Tasks 1–2 pass Stage 5 and the pre-completion test gate.

- [ ] **Step 1: Install** (orchestrator, network: GitHub + PyPI). The import check below runs SearXNG's engine `init()`: **defer it to Step 3's capture window, or skip it** (the `./stack start` in Step 3 proves the import anyway).
  ```bash
  git clone https://github.com/searxng/searxng searxng/src
  git -C searxng/src rev-parse HEAD            # pin → handoff.md + a comment line in env.example
  uv venv --python 3.12 --seed searxng/.venv
  searxng/.venv/bin/pip install -U pip setuptools wheel pyyaml msgspec typing-extensions pybind11
  (cd searxng/src && ../.venv/bin/pip install --use-pep517 --no-build-isolation -e .)
  ```
  Expected (only inside the Step 3 capture window, since it runs engine `init()`): `searxng/.venv/bin/python -c 'import searx.webapp'` with `SEARXNG_SETTINGS_PATH=$PWD/searxng/settings.yml SEARXNG_SECRET=x` exits 0.
- [ ] **Step 2: Owner adds the secret** (owner runs it; Claude never sees it): `! printf '\nSEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" >> .env`
- [ ] **Step 3: Start and check the process** — `./stack stop && ./stack start`; `ps -p $(cat run/searxng.pid) -o command=` must contain `searxng/.venv/bin/python -P -m searx.webapp` (else fix `pid_live`'s pattern and its fake together); `./stack status` shows `searxng up 127.0.0.1:8888` and no WARNING; `lsof -nP -iTCP:8888 -sTCP:LISTEN` shows 127.0.0.1 only; startup-network check (Codex 2026-12-14: an `lsof` snapshot misses finished connections and DNS, so observe continuously, with a positive control):
  1. Static: read `init`/`setup` in `searxng/src/searx/engines/{duckduckgo,brave}.py` and confirm `settings.yml` lists no plugins (`plugins: {}`; check `searx/settings_loader.py` really replaces the default plugin mapping); record any network call made outside `request()`/`response()` (expect none).
  2. Capture (owner runs, needs sudo; started **before** `./stack start`, kept running through readiness plus 60 s idle and then one search): `sudo tcpdump -l -n -i pktap,all -k NP '(udp port 53) or (tcp and not dst net 127.0.0.0/8 and not dst host ::1)' > ~/sx-net.txt` (all TCP, IPv4 and IPv6 — `tcp[tcpflags]` matches IPv4 only on this libpcap, Stage 2 R6; Apple tcpdump: `-k NP` adds process name/pid; DNS shows as mDNSResponder — read its query names). Do the Task 3 import check only inside this window too, or not at all (it runs engine `init()`).
  3. Pass = between start and the first search: no TCP line tagged with SearXNG's pid, and no DNS query for any engine host (duckduckgo, brave, startpage, wikipedia, radio-browser, clearurls, jsdelivr, …); **positive control** = the first search shows at least one TCP line tagged with SearXNG's pid (DNS lines alone don't count — mDNSResponder caches). If the positive control shows nothing, the capture is broken: the gate is incomplete, not passed. Delete `~/sx-net.txt` afterwards.
  Then `curl -s '127.0.0.1:8888/search?q=test&format=json'` shows JSON with `"results"`, and every result's `engines` is within {duckduckgo, brave} (check with `python3 -c` on the JSON; an engine that errors or ships `disabled: true` in SearXNG's defaults is acceptable if at least one answers — record which; a missing engine is not a failure).
- [ ] **Step 4: Owner settings + gate** (owner, browser): Admin → Web Search: on, engine `searxng`, URL `http://127.0.0.1:8888/search?q=<query>`, confirmation on with the pop-up text; every model Default Features → Web Search unticked. Then spec gate 3: new chat has web search off; switching it on shows the pop-up; a current-events question answers with web citations; a chat with it off makes no SearXNG search. Signal must be request-level (Codex 2026-12-14: Open WebUI sends the query before it rejects empty results, `routers/retrieval.py:2697,2716`, so "no web sources in the chat" proves nothing): SearXNG's per-engine query counts on `http://127.0.0.1:8888/stats` (application-level, not hidden by DNS caching or connection reuse; the access log is silent with `debug: false`). Positive control first: one toggle-ON search on the same model must raise the counts; then the toggle-OFF chat must leave them unchanged. If the positive control does not raise them, the gate is **incomplete** (find another request-level signal), never passed on chat appearance. Also try a new chat inside a folder (Open WebUI skips the pop-up there, `Chat.svelte:549,4893-4903` — the toggle still has to be switched on by hand). Also: toggle ON, type but don't send, New Chat → the toggle may come back on (Open WebUI restores the unsent draft from sessionStorage) — expected; note it for the owner. Gate 4: `./stack stop && ./stack start` → settings still there, `status` clean.
- [ ] **Step 5: Stage 6/7** — Stage 6 commits on `module3-websearch`; Stage 7 updates `handoff.md` (pin, gate result) and `docs/design/00-index.md` row 3.

---

## Stage 2 round 1 (Opus, 2026-12-13) — REJECT; all required and minor items applied above on 2026-12-14 (owner O1-A)
## Stage 3 round 3 (fresh Opus, 2026-12-14) — PASS; minors applied: FLASK_SKIP_DOTENV=1 (+ test), test line ref 620, port-8888 wildcard wording, invalid user settings case, folder-chat pop-up gate note, capability README note.
## Codex round 2 (2026-12-14) — no must-fix items. Stage 2 round 6 — APPROVE.
## Stage 3 round 2 (fresh Opus, 2026-12-14) — FAIL: default plugin tracker_url_remover downloads ClearURLs rules at startup → `plugins: {}` — applied; minors M2-M8 applied (draft restore note, leading \n in fix command, out_has .env path, spec log line, README late-crash + log note). M1 (only DuckDuckGo effectively answers) → owner chose DuckDuckGo + Brave (Brave switched on).
## Stage 2 round 5 (2026-12-14) — APPROVE (two wording fixes applied: tcpdump command copyable; import check deferred to the capture window).
## Stage 2 round 4 (2026-12-14) — REJECT R6: capture filter missed IPv6 TCP → all-TCP filter, positive control must be a TCP line from SearXNG's pid — applied.
## Codex (2026-12-14, after Stage 3 FAIL) — 2 must-fix, both gate measurements: startup check needs a continuous capture incl. DNS with a positive control; toggle-OFF needs a request-level signal (/stats counts) with no chat-appearance fallback — both applied in Task 3.
## Stage 3 (fresh Opus, 2026-12-14) — FAIL: (1) SearXNG engine init() makes startup network calls (radio browser DNS) → engine list in settings.yml [owner chose O1-A, then 2026-12-14 second O1-A: keep_only duckduckgo + brave, brave enabled], README:3 + spec fixed, idle check in Task 3; (2) global-default pass case used `{}` (no tokens) → value with strings. Minors applied: null seeds, absolute .env path in fix command, purge note, spec env_get line, model message hint, `-P`.
## Stage 2 round 2 (2026-12-14) — REJECT R4 (`test_without_stack_home_env` needs settings.yml), R5 (step order: settings.yml in Task 2 Step 1; secret-leak test asserts the secret exists first) — both applied
Required (apply in Stage 1, then re-run Stage 2):
- **R1 — two global defaults missed (spec O2-A items 4–5).** `config['models.default_metadata']` is copied into
  every model without its own `defaultFeatureIds` (`utils/models.py:367-384`); `config['ui.default_interface_settings']`
  fills each user's `ui` (`routers/users.py:60-72,489-495`). Add two `union all` parts to `db_offbox` (NOT to the
  config `where`, or the URL-token loop prints every JSON string) with their own sentences; SQL verified on 3.51.0:
  ```sql
  union all select 'model_default', 1 from config c where c.key = 'models.default_metadata'
    and exists (select 1 from json_each(case when json_valid(c.value) then c.value else '{}' end, '$.defaultFeatureIds') j where j.value = 'web_search')
  union all select 'user_default', 1 from config where key = 'ui.default_interface_settings'
    and json_extract(case when json_valid(value) then value else '{}' end, '$.webSearch') = 'always'
  ```
  Cases in `test_start_refuses_websearch_db` + `test_status_warns_websearch_db`. `check_env`: refuse non-empty
  `DEFAULT_MODEL_METADATA` / `DEFAULT_INTERFACE_SETTINGS` (`config.py:1714,1731` seed them on a fresh DATA_DIR) + test.
- **R2 — `$PWD` resolves to `/private/var/...` under `env -i`**, so `test_start_launches_searxng`'s settings-path
  assertion fails. Pass the path as an argument:
  `spawn searxng /bin/bash -c '. ./.env; export SEARXNG_SECRET SEARXNG_SETTINGS_PATH="$1" SEARXNG_BIND_ADDRESS=127.0.0.1 SEARXNG_PORT=8888; exec "$0" -P -m searx.webapp' "$SEARXNG_PY" "$STACK_HOME/searxng/settings.yml"`
- **R3 — gate 3's log count may always be 0** (`general.debug: false` likely logs at WARNING, so no access lines).
  Task 3 Step 4: positive control first (toggle-ON search must add a line); if silent, use `/stats` engine counts
  before/after or "no web sources in the chat"; update the spec's gate text.
Minor (take them): pkill searxng fake in the traps of `test_without_stack_home_env` / `test_lock_refuses_second_run`;
`unset SEARXNG_SECRET` after sourcing in the Open WebUI launch and `purge_run`; add searxng to
`test_status_survives_no_listeners`, `test_garbage_pid_file`, `test_foreign_pid_is_not_killed`, `test_status_starting`
and the no-extra-warning line of `test_status_loopback_warning`; drop "replace before `__SECRET__`" (unneeded);
note in the plan that sourcing `.env` in the child (instead of spec's `env_get`) is deliberate — the secret never
enters the script; `start` checks `[ -r searxng/settings.yml ]` with the install check.
Checked OK by Stage 2 (no need to redo): caller list, Task 1-alone and Task 2 test gates (apart from R2), SQL,
all Open WebUI 0.13.5 and SearXNG facts.
