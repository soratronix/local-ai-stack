# Module 2 — Documents (Tika + built-in vector store + reranker) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./stack start` also runs Apache Tika on 127.0.0.1:9998, and the privacy checks also cover Open WebUI's database for every Module 1–2 path documents and chats travel (chat connections, embedding URL + engine, Tika URL + extraction engine, reranking engine), so pptx/xlsx/pdf uploads are read by Tika and answered with reranked passages — all on this laptop.

**Architecture:** `stack` (bash) gains a second managed service, `tika`, launched like Open WebUI (clean `env -i`, nohup, `run/tika.pid`, `logs/tika.log`). The live-PID rule becomes per-service (each PID file is matched against its own service's command line). A new read-only check of `openwebui/data/webui.db` refuses `start` / warns in `status` when a model, embedding or Tika URL there points off the laptop, or a non-local extraction / reranking / embedding engine is selected. Document settings themselves are set once by the owner in Admin → Documents (DB is authoritative); `.env` carries the same values for a fresh `DATA_DIR`.

**Tech Stack:** bash 3.2 (macOS `/bin/bash`), Homebrew `tika` 4.2.0 (`/opt/homebrew/opt/tika/bin/tika-rest-server`, openjdk 27), `/usr/bin/sqlite3` 3.51 (macOS system copy), open-webui 0.13.5, curl, lsof.

**Spec:** `docs/design/02-documents.md` — including its "Revisions approved by owner (2026-12-02)" section, which overrides the lines above it. Index: `docs/design/00-index.md`. Module 1 plan (conventions this plan keeps): `docs/superpowers/plans/2026-11-27-module1-core.md`.

## Global Constraints

- Everything from the Module 1 plan's Global Constraints still holds (bash 3.2 rules, `set -euo pipefail` pitfalls, bare-name `lms`/`pgrep`/`curl`/`lsof`, curl flags `-q -sf -m 2 --noproxy '*'`, `kill … 2>/dev/null || true`, no real sensitive files in tests). Read that section before starting.
- Tika: `TIKA_BIN="${TIKA_BIN:-/opt/homebrew/opt/tika/bin/tika-rest-server}"` (env override is for tests only, same pattern as `OPENWEBUI_BIN`). Launched as `"$TIKA_BIN" --host 127.0.0.1 --port 9998`. Port **9998**. Health probe `GET http://127.0.0.1:9998/tika`.
- Verified facts about the real Tika (2026-12-02 trial run, do not re-derive): the wrapper `exec`s `…/openjdk.jdk/Contents/Home/bin/java -jar /opt/homebrew/Cellar/tika/4.2.0/libexec/tika-server-standard-4.2.0.jar --host 127.0.0.1 --port 9998`, so the PID written by `$!` is the java process. It forks 4 child JVMs listening on random `127.0.0.1` ports; `kill -TERM` on the parent ends all children and frees 9998. Ready ~3 s after launch. Works under `env -i HOME PATH=/usr/bin:/bin TMPDIR`.
- `/usr/bin/sqlite3` is called by **absolute path** (an anaconda `sqlite3` is earlier on the owner's PATH), always with `-readonly`. The stack never writes `webui.db`. **WAL fallback (Stage 3 finding, reproduced):** Open WebUI keeps `webui.db` in WAL mode (`env.py:320`, `internal/db.py:427-428`); after a clean stop the `-wal`/`-shm` files are deleted and `sqlite3 -readonly webui.db` then fails with `unable to open database file (14)`. So: try `-readonly "$db"` first; only if that fails **and** `[ ! -s "$db-wal" ]` (no WAL content to miss), retry once with `-readonly "file:$db?immutable=1"`; if that fails too, it's a read failure. Never use `immutable=1` first (it ignores a live WAL, i.e. recent Admin changes).
- Open WebUI DB facts (verified in 0.13.5): table `config(key TEXT PRIMARY KEY, value JSON, updated_at)`; values are JSON text. Keys checked: `openai.api_base_urls` (JSON list of strings), `rag.openai.api_base_url` (JSON string), `rag.tika_server_url` (JSON string, only when `rag.content_extraction_engine` = `"tika"` — before the owner switches the engine it holds the unused default `"http://tika:9998"`, which must not block `start`); plus the engine allowlist `rag.content_extraction_engine` ∈ {`""`, `"tika"`}, `rag.reranking_engine` = `""`, `rag.embedding_engine` = `"openai"` (exact SQL in Task 2).
- Loopback URL regex is the existing one in `check_env`: `^http://127\.0\.0\.1:[0-9]+(/[^[:space:]]*)?$`. Move it to one global `URL_RE` and reuse it; don't write a second copy.
- New `.env` / `env.example` lines (exact, appended after `RAG_EMBEDDING_QUERY_PREFIX`):
  ```
  CONTENT_EXTRACTION_ENGINE=tika
  TIKA_SERVER_URL="http://127.0.0.1:9998"
  TIKA_SERVER_VERSION=4
  ENABLE_RAG_HYBRID_SEARCH=True
  RAG_RERANKING_MODEL=BAAI/bge-reranker-v2-m3
  RAG_RERANKING_MODEL_TRUST_REMOTE_CODE=False
  ```
- Open WebUI's launch environment adds `HF_HUB_DISABLE_TELEMETRY=1` next to the existing `ANONYMIZED_TELEMETRY=False`.
- `usage` text stays `usage: ./stack init|start|stop|status|logs <svc>`.
- Git: implementers do **not** commit (owner: "No need for git"). Ignore the skill template's commit steps.
- Out of scope: managing `brew services` Tika (owner runs nothing via brew services; a stray one is caught by the busy-port check); killing orphaned Tika children after a `kill -9` fallback (TERM path verified clean; noted with a `ponytail:` comment); checking web-search / other DB URL keys (Module 3 adds its own).

## Review Focus

1. **A foreign or wrong-service process in a PID file** — `stop` must kill only a process whose command line matches *that file's* service; an Open WebUI PID written into `run/tika.pid` is left alive. → `test_stop_respects_service_of_pid_file` (Task 1).
2. **Open WebUI database not there yet / unreadable** — first-ever start has no `webui.db`; that's fine. A DB that exists but can't be read must not silently pass: `start` refuses with `cannot read Open WebUI settings`. → `test_db_missing_is_fine`, `test_start_refuses_unreadable_db` (Task 2).
3. **Default Tika URL before the owner switches the engine** — `rag.tika_server_url = "http://tika:9998"` with engine `""` must not block `start`. → case in `test_start_refuses_offbox_db` (Task 2).
4. **Tika already running from an earlier `start`, Open WebUI not** (or the reverse) — a second `start` launches only the missing one and doesn't duplicate the other. → `test_start_is_idempotent` extension (Task 1).
5. **Tika missing (brew uninstalled / not yet installed)** — `start` refuses before touching LM Studio, with the install hint. → `test_start_requires_tika` (Task 1).

---

### Task 1: Tika as a managed service + per-service live-PID rule

**Files:**
- Modify: `stack` (globals; `pid_live`; `cmd_start`; `cmd_stop`; `cmd_status`; `cmd_logs`)
- Create: `tests/fakes/tika-rest-server`
- Modify: `tests/test_stack.sh`

**Interfaces:**
- Produces:
  - `TIKA_BIN` global (see Global Constraints).
  - `pid_live FILE NAME` — Module 1's rule (digits, `kill -0`, `ps -p PID -o command=`), with the command-line match chosen by NAME inline (no pattern-printing helper; keep `$OPENWEBUI_BIN` quoted as today):
    ```bash
    case $2 in
      openwebui) case $cmd in *"$OPENWEBUI_BIN serve"*) return 0 ;; esac ;;
      tika) case $cmd in *tika-server-standard-*.jar" --host 127.0.0.1 --port 9998"*) return 0 ;; esac ;;
    esac
    return 1
    ```
    Any other NAME is never live. All four existing call sites (`stack:103`, `:113`, `:126`, `:139`) pass the name; the 1-arg form is gone.
  - `need_free_port PORT` — if anything LISTENs on 127.0.0.1/any on PORT (first `lsof -nP -iTCP:PORT -sTCP:LISTEN` row), `die "port PORT in use by CMD (PID P) — stop it with: kill P"`. Keep the existing 8060 line's shape including its `|| true` (`lsof` exits 1 on a free port; without it `set -e`+`pipefail` aborts silently). Replaces the inline 8060 busy check (existing test `test_start_refuses_busy_port` still checks `port 8060 in use by node` and `kill 501`).
  - `spawn NAME CMD...` — the clean launch: `env -i HOME="$HOME" PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" ANONYMIZED_TELEMETRY=False HF_HUB_DISABLE_TELEMETRY=1 NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost nohup CMD... >>logs/NAME.log 2>&1 &`, then writes `$!` to `run/NAME.pid`. Open WebUI's existing `/bin/bash -c 'set -a; . ./.env; set +a; exec "$0" serve --host 127.0.0.1 --port 8060' "$OPENWEBUI_BIN"` becomes its CMD unchanged; Tika's CMD is `"$TIKA_BIN" --host 127.0.0.1 --port 9998` (Tika does **not** source `.env`).

- [ ] **Step 1: Write the fake Tika** `tests/fakes/tika-rest-server` (executable):
  ```bash
  #!/bin/bash
  echo "tika-rest-server $*" >>"$HOME/fake.log"
  env >"$HOME/fake_tika.env.tmp"; mv "$HOME/fake_tika.env.tmp" "$HOME/fake_tika.env"
  # look like the real java process to ps (see Global Constraints)
  exec -a "java -jar $(dirname "$0")/tika-server-standard-0.0.0.jar $*" sleep 300
  ```
  In `setup()`: `export TIKA_BIN="$FAKES/tika-rest-server"`, `FAKE_TIKA_ENV="$HOME/fake_tika.env"`, and extend the EXIT trap with `pkill -f "$T/fakes/tika-server-standard" 2>/dev/null;`. Same addition in `test_without_stack_home_env`'s own trap.

- [ ] **Step 2: Write the failing tests** in `tests/test_stack.sh` (new tests + edits to existing ones):
  - `test_start_launches_tika`: `init_env; start_ok; wait_for_file "$FAKE_TIKA_ENV"`; `grep -qxF 'tika-rest-server --host 127.0.0.1 --port 9998' "$FAKE_LOG"`; `[ -e "$STACK_HOME/run/tika.pid" ]`; `[ -e "$STACK_HOME/logs/tika.log" ]`; `grep -qxF 'HF_HUB_DISABLE_TELEMETRY=1' "$FAKE_TIKA_ENV"`; `! grep -q '^WEBUI_SECRET_KEY=' "$FAKE_TIKA_ENV"` (Tika never sees `.env`); with `export HTTPS_PROXY=http://proxy.example:3128` before start → `! grep -q '^HTTPS_PROXY=' "$FAKE_TIKA_ENV"`.
  - `test_start_exports_env_intact`: add `'HF_HUB_DISABLE_TELEMETRY=1'` to the `want` list (Open WebUI side).
  **Path rule for every test below:** test bodies run with cwd = the real repo root (the runner never `cd`s), so every pid/log path is written `"$STACK_HOME/run/…"` / `"$STACK_HOME/logs/…"` — never a bare `run/…`, which would touch the owner's live install.
  - `no_launch` (existing helper) is extended so "launches nothing" covers both services: also `[ ! -e "$STACK_HOME/run/tika.pid" ]` and `! logged '^tika-rest-server '`.
  - `test_start_requires_tika`: `init_env; export TIKA_BIN="$T/nope"; run_stack start` → `rc` 1, `out_has 'Tika not installed — brew install tika'`, `! logged '^lms '`, `no_launch`.
  - `test_start_is_idempotent`: also capture `"$STACK_HOME/run/tika.pid"` before/after (unchanged), `out_has 'tika already running'`, and `[ "$(count_log '^tika-rest-server ')" -eq 1 ]`. Then: kill the Open WebUI fake only (`kill "$(cat "$STACK_HOME/run/openwebui.pid")"`, poll until `! kill -0`), `start_ok` → `count_log '^open-webui serve '` is 2, `count_log '^tika-rest-server '` still 1. Then the reverse: kill the Tika fake only the same way, `start_ok` → `count_log '^tika-rest-server '` is 2, `count_log '^open-webui serve '` still 2.
  - `test_start_refuses_busy_tika_port`: `init_env; export FAKE_LSOF_PORT=9998 FAKE_LSOF="$HEADER$NL$JAVA_9998"` with `JAVA_9998='java 612 user 166u IPv6 0x5 0t0 TCP 127.0.0.1:9998 (LISTEN)'` (add next to the other fixtures) → `rc` 1, `out_has 'port 9998 in use by java'`, `out_has 'kill 612'`, `no_launch` (Open WebUI not started either — both ports are checked before anything spawns).
  - `test_start_refuses_busy_port` (existing, 8060 busy): its `no_launch` now also proves Tika was not spawned.
  - `test_start_refuses_wildcard_tika`: `init_env; FAKE_LSOF_PORT=9998`, `FAKE_LSOF="$HEADER$NL$TIKA_WILD"` with `TIKA_WILD='java 612 user 166u IPv6 0x5 0t0 TCP *:9998 (LISTEN)'` → `rc` 1, `out_has 'Tika listens beyond this laptop'`, `no_launch`.
  - `test_start_reports_tika_early_exit`: boom script as in `test_start_reports_early_exit` but `export TIKA_BIN="$T/boom"` → `rc` 1, `out_has 'tika exited at start'`, `out_has boom`, `[ ! -e "$STACK_HOME/run/tika.pid" ]`.
  - `test_stop_kills_tika`: `init_env; start_ok; p=$(cat "$STACK_HOME/run/tika.pid"); run_stack stop` → `rc` 0, `! kill -0 "$p"`, `[ ! -e "$STACK_HOME/run/tika.pid" ]`.
  - `test_stop_respects_service_of_pid_file`: `init_env; start_ok`; `ow=$(cat "$STACK_HOME/run/openwebui.pid")`; `kill "$(cat "$STACK_HOME/run/tika.pid")"`; `rm "$STACK_HOME/run/openwebui.pid"`; `echo "$ow" >"$STACK_HOME/run/tika.pid"`; `run_stack stop` → `kill -0 "$ow"` still succeeds (alive), `"$STACK_HOME/run/tika.pid"` removed. Clean up with `kill "$ow"`.
  - `test_foreign_pid_is_not_killed`: also write the same `sleep 30` PID into `"$STACK_HOME/run/tika.pid"`; status shows `^tika +down`; process still alive after stop; both pid files removed.
  - `test_garbage_pid_file`: loop over both `openwebui.pid` and `tika.pid`; for tika `out_re '^tika +down'`.
  - `test_status_up_when_running`: `FAKE_UP_PORTS="1234 8060 8050 8051 9998"` → `out_re '^tika +up +127\.0\.0\.1:9998$'`.
  - `test_status_starting`: after `start_ok` with `FAKE_UP_PORTS="1234"` → also `out_re '^tika +starting'`.
  - `test_status_survives_no_listeners`: add `tika` to the `down` loop.
  - `test_status_loopback_warning`: the "no extra warning" line also excludes `WARNING: tika`; add `FAKE_LSOF_PORT=9998 FAKE_LSOF="$HEADER$NL$TIKA_WILD"` → `out_has 'WARNING: tika listens beyond this laptop'`.
  - `test_logs_tika`: `mkdir -p "$STACK_HOME/logs"; printf 'tika-line\n' >"$STACK_HOME/logs/tika.log"; run_stack logs tika` → `rc` 0, `out_has tika-line`.

- [ ] **Step 3: Run and watch them fail**

  Run: `/bin/bash tests/test_stack.sh` (single test: `/bin/bash tests/test_stack.sh test_start_launches_tika`)
  Expected: the new/edited tests FAIL (no tika launch, no `tika` row, `logs tika` exits 2); the untouched Module 1 tests still PASS.

- [ ] **Step 4: Implement in `stack`**
  - Globals: add `TIKA_BIN`. Change `pid_live` to `pid_live FILE NAME`, add `need_free_port`, `spawn`.
  - `cmd_start` order: Bionic → `.env` exists → `mkdir -p logs run` → `check_env` → `[ -x "$TIKA_BIN" ] || die "Tika not installed — brew install tika"` → LM Studio up / loopback 1234 / embedding (unchanged) → `bad=$(listen_addrs 9998); bad=${bad%%$'\n'*}; [ -z "$bad" ] || die "Tika listens beyond this laptop ($bad) — stop that Tika first"` → decide what to launch: `pid_live run/tika.pid tika` → `echo "tika already running"` else Tika is needed; `pid_live run/openwebui.pid openwebui` → `echo "openwebui already running"` else Open WebUI is needed → **check every needed port before spawning anything**: `need_free_port 9998` if Tika needed, `need_free_port 8060` if Open WebUI needed → spawn the needed ones (Tika first: `spawn tika "$TIKA_BIN" --host 127.0.0.1 --port 9998`; then `spawn openwebui /bin/bash -c '…' "$OPENWEBUI_BIN"`). If anything was spawned: `sleep 2` once, then for each spawned name in spawn order: if not `pid_live run/NAME.pid NAME` → `echo "NAME exited at start:"; tail -n 20 logs/NAME.log; rm -f run/NAME.pid; exit 1` (whichever service did start is left running — a Tika when Open WebUI dies, an Open WebUI when Tika dies; the next `start` reports it as already running and relaunches only the dead one). Keep the final `openwebui starting — first start can take a few minutes; check ./stack status` message when Open WebUI was spawned.
  - `cmd_stop`: service name = pid file basename without `.pid`; kill only if `pid_live "$f" "$name"`; rest unchanged. Add `# ponytail: TERM ends Tika's forked children (verified); after a kill -9 fallback they could orphan — pkill -P if that is ever seen.`
  - `cmd_status`: after the `openwebui` row print `tika` with the same up/starting/down logic (`pid_live run/tika.pid tika`, then `curl … http://127.0.0.1:9998/tika`), address `127.0.0.1:9998`. Add `tika:9998` to the loopback-warning loop. Don't reuse `$ow` for the new row.
  - `cmd_logs`: `openwebui|tika) tail -n 100 "logs/$1.log" ;;`.

- [ ] **Step 5: Run the full suite**

  Run: `/bin/bash tests/test_stack.sh`
  Expected: every test PASS (31 Module 1 tests, some extended, plus the new ones), exit 0.

---

### Task 2: Privacy checks cover Open WebUI's database, reranker remote code, and the new `.env` keys

**Files:**
- Modify: `stack` (`URL_RE` global; `check_env`; new `db_offbox`; `cmd_start`; `cmd_status`)
- Modify: `env.example`
- Modify: `tests/test_stack.sh`

**Interfaces:**
- Consumes: Task 1's `cmd_start` order and `cmd_status` (insert points named below).
- Produces:
  - `URL_RE` global = the existing loopback regex (moved out of `check_env`).
  - `db_offbox` — prints one line `KEY VALUE` for each checked Open WebUI DB setting that could send data off the laptop; prints nothing if all are fine **or** if `"$(env_get DATA_DIR)/webui.db"` doesn't exist; returns 1 (printing nothing on stdout) if `/usr/bin/sqlite3` fails — callers print the message. Write it as `rows=$(/usr/bin/sqlite3 … 2>/dev/null) || return 1` (bash 3.2 doesn't apply errexit inside `$(...)`) and end the function with an explicit `return 0`. Query (exact):
    ```sql
    select key, value from config
     where key in ('openai.api_base_urls', 'rag.openai.api_base_url')
        or (key = 'rag.tika_server_url'
            and (select value from config where key = 'rag.content_extraction_engine') = '"tika"')
        or (key = 'rag.content_extraction_engine' and value not in ('""', '"tika"'))
        or (key = 'rag.reranking_engine' and value <> '""')
        or (key = 'rag.embedding_engine' and value <> '"openai"');
    ```
    The last three lines are the engine allowlist (Stage 2 finding: `mistral_ocr`, `document_intelligence`, `docling`, `external`, … extraction engines, an `external` reranker, or a non-`openai` embedding engine send documents or queries elsewhere — `retrieval/loaders/main.py:576-724`, `retrieval/utils.py:1265`, `main.py:737-755`). Such a row's value is an engine name, never a URL, so the one uniform rule below flags it.
    Run as `/usr/bin/sqlite3 -readonly -separator ' ' -cmd '.timeout 2000' "$db" "$sql"`, with the WAL fallback from Global Constraints (second attempt on `"file:$db?immutable=1"` only when the first failed and `[ ! -s "$db-wal" ]`). For each row, every JSON string in VALUE (`grep -o '"[^"]*"'`, quotes stripped) must match `URL_RE`; a row with any non-matching string (including `""`) is printed. A row with no strings (e.g. `[]`) passes. A 0-byte DB or one without a `config` table (first-ever start in progress) makes sqlite fail → "cannot read" — accepted.

- [ ] **Step 1: Write the failing tests**
  - Helper in the test file: `mkdb` — `mkdir -p "$STACK_HOME/openwebui/data"; /usr/bin/sqlite3 "$STACK_HOME/openwebui/data/webui.db" "pragma journal_mode=wal; create table config(key text primary key, value json not null, updated_at bigint);"`, and `dbset KEY JSONVALUE` — `insert or replace into config(key, value) values ('KEY', 'JSONVALUE')` (values contain no `'`). Both helpers end with `rm -f "$db-wal" "$db-shm"`, so every test DB is in the real post-stop state (WAL mode, no `-wal`/`-shm`; Apple's sqlite3 leaves a 0-byte `-wal`, hence the explicit delete). This makes every `good_db; start_ok` exercise the WAL fallback.
  - `good_db` helper: `mkdb`; `dbset openai.api_base_urls '["http://127.0.0.1:1234/v1","http://127.0.0.1:8050/v1"]'`; `dbset rag.openai.api_base_url '"http://127.0.0.1:1234/v1"'`; `dbset rag.content_extraction_engine '""'`; `dbset rag.tika_server_url '"http://tika:9998"'`; `dbset rag.reranking_engine '""'`; `dbset rag.embedding_engine '"openai"'`.
  - `test_db_missing_is_fine`: `init_env; start_ok` (no DB at all) and `run_stack status` has no `WARNING: Open WebUI setting`.
  - `test_start_refuses_offbox_db`: `init_env; good_db; start_ok` (default Tika URL with engine `""` is fine); `run_stack stop`. Then each case starts with `rm -rf "$STACK_HOME/openwebui/data" "$HOME/state" "$FAKE_LOG"; good_db` (the log reset is required — `expect_rejected`/`no_launch` assert on `$FAKE_LOG`, which the happy-path `start_ok` filled) and then:
    - `dbset openai.api_base_urls '["http://127.0.0.1:1234/v1","https://api.openai.com/v1"]'` → `expect_rejected 'Open WebUI setting openai.api_base_urls points off this laptop'`
    - `dbset rag.openai.api_base_url '"http://192.168.1.5:1234/v1"'` → `expect_rejected 'rag.openai.api_base_url'`
    - `dbset rag.content_extraction_engine '"tika"'` (URL still `http://tika:9998`) → `expect_rejected 'rag.tika_server_url'`
    - `dbset rag.openai.api_base_url '""'` → `expect_rejected 'rag.openai.api_base_url'`
    - `dbset rag.content_extraction_engine '"mistral_ocr"'` → `expect_rejected 'Open WebUI setting rag.content_extraction_engine'`
    - `dbset rag.reranking_engine '"external"'` → `expect_rejected 'rag.reranking_engine'`
    - `dbset rag.embedding_engine '"ollama"'` → `expect_rejected 'rag.embedding_engine'`
    - engine `"tika"` + `dbset rag.tika_server_url '"http://127.0.0.1:9998"'` → `start_ok`.
  - `test_start_refuses_unreadable_db`: `init_env; mkdir -p "$STACK_HOME/openwebui/data"; printf 'not a database' >"$STACK_HOME/openwebui/data/webui.db"; expect_rejected 'cannot read Open WebUI settings'`; then `run_stack status` → `rc` 0 and `out_has 'WARNING: cannot read Open WebUI settings'`.
  - `test_status_warns_offbox_db`: `init_env; good_db; dbset openai.api_base_urls '["https://api.openai.com/v1"]'; run_stack status` → `rc` 0, `out_has 'WARNING: Open WebUI setting openai.api_base_urls points off this laptop'`.
  - `test_db_wal_after_clean_stop`: `init_env; good_db`; fixture sanity without reopening the DB: `[ "$(xxd -s 18 -l 2 -p "$STACK_HOME/openwebui/data/webui.db")" = 0202 ]` (WAL header bytes), then `[ ! -e "$STACK_HOME/openwebui/data/webui.db-wal" ] && [ ! -e "$STACK_HOME/openwebui/data/webui.db-shm" ]` immediately before `start_ok`; `run_stack status` → no `cannot read` in `$out`.
  - `test_start_rejects_remote_code`: `init_env; env_drop RAG_RERANKING_MODEL_TRUST_REMOTE_CODE; expect_rejected RAG_RERANKING_MODEL_TRUST_REMOTE_CODE`; `reinit; env_put RAG_RERANKING_MODEL_TRUST_REMOTE_CODE True; expect_rejected RAG_RERANKING_MODEL_TRUST_REMOTE_CODE`.
  - `test_start_rejects_offbox_engines_env` (a fresh `DATA_DIR` is seeded from `.env` with no DB check, so `.env` gets the same allowlist): `init_env; env_put CONTENT_EXTRACTION_ENGINE mistral_ocr; expect_rejected CONTENT_EXTRACTION_ENGINE`; `reinit; env_put RAG_EMBEDDING_ENGINE ollama; expect_rejected RAG_EMBEDDING_ENGINE`; `reinit; env_put RAG_RERANKING_ENGINE external; expect_rejected RAG_RERANKING_ENGINE`; `reinit; env_put CONTENT_EXTRACTION_ENGINE '""'; start_ok` (empty = built-in is allowed).
  - `test_start_rejects_offbox_url`: add `reinit; env_put TIKA_SERVER_URL '"http://tika:9998"'; expect_rejected TIKA_SERVER_URL`.
  - `test_init_creates_env`: add the six new keys to the key loop; and `grep -qxF 'TIKA_SERVER_VERSION=4' "$STACK_HOME/.env"`.

- [ ] **Step 2: Run and watch them fail**

  Run: `/bin/bash tests/test_stack.sh`
  Expected: the new/edited Task 2 tests FAIL — except `test_db_missing_is_fine`, a regression guard that already passes; all Task 1 and Module 1 tests PASS.

- [ ] **Step 3: Implement**
  - `env.example`: append the six lines from Global Constraints after `RAG_EMBEDDING_QUERY_PREFIX`.
  - `check_env`: `URL_RE` global; add `TIKA_SERVER_URL` to the `for v in OPENAI_API_BASE_URL RAG_OPENAI_API_BASE_URL` loop; add `val=$(env_get RAG_RERANKING_MODEL_TRUST_REMOTE_CODE); [ "$val" = False ] || die "RAG_RERANKING_MODEL_TRUST_REMOTE_CODE must be 'False' (got '$val')"`; and the engine allowlist: `CONTENT_EXTRACTION_ENGINE` ∈ {empty, `tika`} → else `die "CONTENT_EXTRACTION_ENGINE must be 'tika' or empty (got '$val')"`; `RAG_EMBEDDING_ENGINE` = `openai` → else `die "RAG_EMBEDDING_ENGINE must be 'openai' (got '$val')"`; `RAG_RERANKING_ENGINE` empty/absent → else `die "RAG_RERANKING_ENGINE must be empty (got '$val')"`.
  - `db_offbox` as specified in Interfaces.
  - `cmd_start`: right after `check_env`: `bad=$(db_offbox) || die "cannot read Open WebUI settings"`; if `bad` is non-empty, take its first line, split `key=${line%% *} val=${line#* }`, and `die "Open WebUI setting $key points off this laptop ($val) — fix it in Admin settings"`.
  - `cmd_status`: when `.env` exists, after the loopback warnings: `if bad=$(db_offbox); then` each line → `WARNING: Open WebUI setting KEY points off this laptop (VALUE)`; `else echo "WARNING: cannot read Open WebUI settings"; fi` (a bare `bad=$(db_offbox)` would abort status under `set -e`). Status still exits 0.

- [ ] **Step 4: Run the full suite**

  Run: `/bin/bash tests/test_stack.sh`
  Expected: every test PASS, exit 0.

---

### Task 3: Owner `.env`, README, and the real gate (orchestrator + owner; no product code)

**Files:**
- Modify: `README.md`; the owner's `.env` (append-only; never print it)

- [ ] **Step 1: README** (Sonnet): commands block shows `./stack logs openwebui|tika`; `start` line says it also starts Tika; `stop` says "stop Open WebUI and Tika"; replace the "Adding a non-local connection … Don't." line with: `start` refuses and `status` warns if a chat connection, the embedding URL or the Tika URL in Open WebUI's settings points off this laptop, or if a document-reading, reranking or embedding engine other than Tika / built-in / LM Studio is chosen. Other Admin settings (e.g. web search, image generation, audio) are not checked — keep them off. Add: Tika needs `brew install tika`; after first install set Admin → Documents once (engine Tika, `http://127.0.0.1:9998`, version 4, hybrid search on, reranker `BAAI/bge-reranker-v2-m3`); the reranker is pre-downloaded with `openwebui/.venv/bin/hf download BAAI/bge-reranker-v2-m3` because Open WebUI runs offline.

- [ ] **Step 2: Owner `.env`** (orchestrator): first `[ "$(tail -c1 .env | od -An -c | tr -d ' ')" = '\n' ]` (else append a newline); then for each of the six keys, `grep -q "^KEY=" .env || printf '%s\n' 'KEY=VALUE' >>.env` — no `cat`/`grep` output of `.env` content; confirm mode still 600.

- [ ] **Step 3: Real gate — automated part** (orchestrator): reranker fully cached — the `hf download BAAI/bge-reranker-v2-m3` run exited 0 **and** `ls ~/.cache/huggingface/hub/models--BAAI--bge-reranker-v2-m3/snapshots/*/model.safetensors` exists (a directory alone can be a partial download); `./stack stop && ./stack start`; after ~5 s `./stack status` shows `tika up`, no WARNING; `lsof -nP -iTCP:9998 -sTCP:LISTEN` shows only `127.0.0.1:9998`; make owner-free samples in the scratchpad (python-pptx / openpyxl from the venv, `cupsfilter` text→pdf) each with a unique marker string, and `curl -T` each to `127.0.0.1:9998/tika` → marker present (spec gate 2); `./stack stop` → nothing listens on 9998 and no `pipes-server` java left (`pgrep -f tika-server-standard`, `pgrep -f pipes-server` empty); `./stack start` again.

- [ ] **Step 4: Real gate — owner part** (spec gates 3–6): owner sets Admin → Documents as in Step 1; uploads the sample pdf, pptx, xlsx in a chat (terminal not selected) and asks a question answered on one specific page/slide/sheet → correct answer with a citation. Orchestrator then checks `logs/openwebui.log`: `Reranking model set` / no `CrossEncoder` error (loaded), `Starting hybrid search` present (`retrieval/utils.py:836`) and `No valid scores found, check your reranking function` absent (`:1900`) — i.e. the reranker actually ran — and no Hugging Face network error; and `lms ps` still lists chat + embedding model; then `./stack stop && ./stack start` → settings unchanged (read-only DB query of `rag.content_extraction_engine`, `rag.tika_server_url`, `rag.tika_server_version`, `rag.reranking_model`, `rag.enable_hybrid_search`), uploaded pdf still answers. Also record in `handoff.md`: the reranker's device (not logged by Open WebUI; determine it with `openwebui/.venv/bin/python -I -c 'import torch;print(torch.backends.mps.is_available() and torch.backends.mps.is_built())'` — True = MPS, same logic as `env.py:61-66`; spec line 31), and that Open WebUI's Chroma client hard-sets `anonymized_telemetry: False` (`retrieval/vector/dbs/chroma.py:40`; answers spec line 21).
