# Module 1 — Core (Open WebUI + LM Studio + splash + `stack`) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Open http://127.0.0.1:8060, pick an LM Studio model or splash, and chat — managed by one `stack` script, no Docker.

**Architecture:** Open WebUI runs natively from a uv venv, launched in the background by a bash script `stack` that loads secrets/settings from `.env`, starts LM Studio's headless server, pins the embedding model, and reports health. LM Studio (port 1234) and the two splash servers (Flash-Next on 8050, Bonsai on 8051) are existing OpenAI-compatible servers; the stack connects to them and never changes their settings.

**Tech Stack:** bash 3.2 (macOS `/bin/bash`), uv 0.10.9, Python 3.12.13, open-webui 0.13.5, LM Studio `lms` CLI, curl, lsof, openssl.

**Spec:** `~/local-ai-stack/docs/design/01-core.md` (index: `~/local-ai-stack/docs/design/00-index.md`)

## Global Constraints

- Everything lives under `STACK_HOME` = `~/local-ai-stack` (the script's own directory; overridable by the `STACK_HOME` env var for tests).
- Script must run under macOS `/bin/bash` 3.2.57: no associative arrays, no `${var,,}`, no `mapfile`. Shebang `#!/bin/bash`, `set -euo pipefail`, then `umask 077` (Open WebUI inherits it, so uploaded documents, logs and pid files are owner-only). Regexes: keep the pattern in a variable and leave it **unquoted** after `=~` (a quoted pattern is matched literally in bash 3.2). Never expand a possibly-empty array as `"${arr[@]}"` under `set -u` (bash 3.2 aborts with "unbound variable") — guard with `${arr[@]+"${arr[@]}"}`; this applies to the test runner too.
- Every listener the stack starts binds `127.0.0.1` only. Open WebUI: `--host 127.0.0.1 --port 8060`.
- Ports (from the owner's ports registry, row `local-ai-stack`): Open WebUI **8060**; external, not managed: LM Studio **1234**, splash Flash-Next **8050** (model `local/Qwen3.8-Flash-Next`), splash Bonsai **8051** (model `local/Ternary-Bonsai-2.5-27B`). 3000 and 8000 are used by other projects — never use them here.
- Open WebUI: Python 3.12 venv at `$STACK_HOME/openwebui/.venv`, `open-webui==0.13.5`, `DATA_DIR=$STACK_HOME/openwebui/data` (absolute path in `.env`).
- `.env` mode `600`, never committed; secrets via `openssl rand -hex 32`.
- Out of scope (Codex review, deliberately not built): policing settings the owner later changes in Open WebUI's Admin Panel (the owner's own deliberate choice, noted in README); process start-time tracking for PIDs (binary-path match is enough on a single-user Mac); `printf %q` escaping of `STACK_HOME` (fixed path `~/local-ai-stack`, no special characters).
- The stack never changes LM Studio's global settings and never stops LM Studio's server or splash. (Nuance: `lms server start --port 1234 --bind 127.0.0.1` may be remembered by LM Studio as its last-used port/bind; harmless, since those equal the owner's settings.)
- No real sensitive files are used in any test.
- Git: implementers do **not** commit; all git operations (init, `.gitignore`, commits) happen in pipeline Stage 6.
  `.gitignore` must contain exactly: `.env`, `.env.*`, `openwebui/.venv/`, `openwebui/data/`, `logs/`, `run/`
  (`openwebui/data/` holds the owner's uploaded sensitive files — it must never be committed).
- `stack` calls `lms`, `pgrep`, `curl`, `lsof` by **bare name only** (so test fakes on `PATH` replace them),
  and appends `PATH="$PATH:/usr/sbin:$HOME/.lmstudio/bin"` for real runs (fakes still come first; `/usr/sbin` holds `lsof`). Right after that, `command -v lsof >/dev/null || { echo "lsof not found"; exit 1; }` — the loopback checks wrap `lsof` in `|| true`, so a missing `lsof` would otherwise pass them silently.
- `set -euo pipefail` pitfalls to avoid: never pipe `lms ps` into `grep -q` (SIGPIPE 141 → false
  "not loaded"); capture with `$(...)` and match with `case`. Commands that legitimately exit non-zero
  (`lsof` with no listener, `pgrep` with no match, `curl` to a down port, `ps -p` on a just-exited PID) are wrapped with `|| true` or
  used directly in `if`. Every `curl` uses `-q -sf -m 2 --noproxy '*'` (`-q` first, so a `~/.curlrc` can't change the probes; the fake ignores it). Positional args read as `${1:-}` / `${2:-}`.
- **Live PID rule** (used by `start`, `stop`, `status`): a pid file counts as live only if its content
  is all digits, `kill -0 "$pid"` succeeds, **and** `cmd=$(ps -p "$pid" -o command= 2>/dev/null || true)` contains `"$OPENWEBUI_BIN" serve`
  (this stack's own binary path — another project's Open WebUI never matches). `kill` calls are written
  `kill "$pid" 2>/dev/null || true` so a process that exits between check and kill can't abort `stop` under `set -e`.
  Prevents killing an unrelated process that reused the PID after a reboot.

### `.env` contents (exact keys and values, from the spec)

```bash
# open-webui==0.13.5 (Python 3.12.13) — installed <date filled in at Task 3 install>
WEBUI_SECRET_KEY=<64 hex>
DATA_DIR="__STACK_HOME__/openwebui/data"
OPENAI_API_BASE_URLS="http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1;http://127.0.0.1:8051/v1"
OPENAI_API_BASE_URL="http://127.0.0.1:1234/v1"
OPENAI_API_KEYS="lm-studio;splash;splash"
ENABLE_OLLAMA_API=False
OFFLINE_MODE=True
DO_NOT_TRACK=True
CORS_ALLOW_ORIGIN="http://127.0.0.1:8060;http://localhost:8060"
ENABLE_COMMUNITY_SHARING=False
ENABLE_MEMORIES=False
ENABLE_CODE_INTERPRETER=False
WEBUI_URL="http://127.0.0.1:8060"
RAG_EMBEDDING_ENGINE=openai
RAG_OPENAI_API_BASE_URL="http://127.0.0.1:1234/v1"
RAG_OPENAI_API_KEY=lm-studio
RAG_EMBEDDING_MODEL=text-embedding-nomic-embed-text-v1.5
RAG_EMBEDDING_CONTENT_PREFIX="search_document: "
RAG_EMBEDDING_QUERY_PREFIX="search_query: "
```
`OPENAI_API_BASE_URL` (singular) is the fallback open-webui uses for any OpenAI-engine feature without its own URL (RAG, and image / speech features if the owner later switches them to an OpenAI engine); its built-in default is `https://api.openai.com/v1`, so it is pinned to LM Studio here.
Values containing `;` or spaces **must** be double-quoted — `.env` is sourced by bash, and an unquoted `;` would split the line into two commands.

## Review Focus

1. **`.env` with `;` / spaces** — `OPENAI_API_BASE_URLS` and the `search_document: ` prefix must reach Open WebUI byte-for-byte (trailing space included). Pinned by `test_start_exports_env_intact` (Task 2).
2. **Second `./stack start` while running** — must not launch a second Open WebUI or load a second embedding copy. Pinned by `test_start_is_idempotent` (Task 2; the `lms` fake is stateful, so the second run sees the model loaded).
3. **Stale PID file** (Open WebUI crashed or Mac rebooted) — `status` says down and `start` starts it again instead of trusting the file. Pinned by `test_stale_pid_is_ignored` (Task 2).
4. **LM Studio slow to open its port** — `start` waits up to `STACK_WAIT_SECS` (default 60) for 1234, then fails with a clear message rather than hanging or launching Open WebUI against a dead server. Pinned by `test_start_fails_when_lmstudio_never_answers` (Task 2).
5. **`init` run twice** — must never overwrite an existing `.env` (would rotate `WEBUI_SECRET_KEY` and log everyone out). Pinned by `test_init_keeps_existing_env` (Task 1).
6. **PID reused by an unrelated process** after a reboot — `stop` must not kill it, `status` must say down. Pinned by `test_foreign_pid_is_not_killed` (Task 2).
7. **Hand-edited `.env` with a missing/blank URL, CRLF line endings, or a lost secret** — in open-webui 0.13.5 a missing `RAG_OPENAI_API_BASE_URL` / `OPENAI_API_BASE_URL` falls back to `https://api.openai.com/v1` (document chunks would leave the laptop); `True\r` reads as false (OFFLINE_MODE/DO_NOT_TRACK silently off); a missing `WEBUI_SECRET_KEY` makes `serve` invent `./.webui_secret_key`. `start` must refuse all three. Pinned by `test_start_rejects_*` (Task 2).
8. **Port 8060 held by another program** — the owner would see and upload into that other app at 127.0.0.1:8060. `start` must refuse with `port 8060 in use by <command>`. Pinned by `test_start_refuses_busy_port` (Task 2).

---

### Task 1: `stack init` — create `.env` from template

**Files:**
- Create: `stack` (executable; this task adds only `init` and the shared preamble)
- Create: `env.example` (the `.env` block above with `WEBUI_SECRET_KEY=__SECRET__`)
- Test: `tests/test_stack.sh`

**Interfaces:**
- Produces: `stack init` → creates `$STACK_HOME/.env` from `$STACK_HOME/env.example`, replacing `__SECRET__` with `openssl rand -hex 32` and `__STACK_HOME__` with the absolute `STACK_HOME`; `chmod 600`. If `.env` exists, prints `.env exists, leaving it alone` and exits 0.
- Produces: `tests/test_stack.sh` harness — each test is a bash function `test_*`, runs in a fresh `mktemp -d` `STACK_HOME` (copy of `stack` + `env.example`), with `PATH="$FAKES:/usr/bin:/bin:/usr/sbin"` (the real `~/.lmstudio/bin/lms` is never reachable from a test) and `OPENWEBUI_BIN="$FAKES/open-webui"`; runner prints `PASS name` / `FAIL name: reason`, exits non-zero on any failure. Every assertion fails the test by itself — `[[ … ]] || fail "reason"`, where `fail` prints the reason and exits the test's subshell — because bash turns `set -e` off inside `if test_x` / `if ( test_x )`, so an assertion relying on `set -e` would be ignored and only a test's last command would count. Helper `wait_for_file <file> [secs=5]` polls for a file to appear. Run: `bash tests/test_stack.sh` (optionally a test name to run one).
- Harness details: tests invoke `"$STACK_HOME/stack"` from a **different** directory (`cd /` first), so relative-path bugs show up; `HOME` is set to the test's temp dir (so `$HOME/.lmstudio/bin` never resolves to the real `lms`); default `FAKE_UP_PORTS=""` (LM Studio comes up when the `lms server start` fake runs). Fakes write to fixed paths under `$HOME` (they must survive `env -i`, which drops `FAKE_*` vars): `$HOME/fake.log`, `$HOME/fake_openwebui.env`, `$HOME/fake_lms.env`, state dir `$HOME/state/`. Any test that rewrites `.env` keeps it mode 600 (otherwise the mode check fires first and the test fails for the wrong reason).
- Preamble contract for later tasks: `STACK_HOME="${STACK_HOME:-$(CDPATH= cd "$(dirname "$0")" && pwd)}"` followed immediately by `CDPATH= cd "$STACK_HOME"` (`CDPATH=` so an exported `CDPATH` can't make `cd` print a path into `STACK_HOME`) (all later paths — `logs/`, `run/`, `.env` — are relative to it), `usage()` lists `init|start|stop|status|logs <svc>`; no argument or unknown command → usage, exit 2.

- [ ] **Step 1: Write failing tests**
  - `test_init_creates_env`: after `stack init`, `.env` exists; `stat -f %Lp .env` == `600`; `WEBUI_SECRET_KEY` matches `^[0-9a-f]{64}$`; `DATA_DIR` equals `"$STACK_HOME/openwebui/data"` (absolute, no `__STACK_HOME__` left); every key from the `.env` block above is present.
  - `test_init_keeps_existing_env`: write `.env` containing `WEBUI_SECRET_KEY=keepme`; run `init`; content unchanged; output contains `.env exists`.
  - `test_unknown_command`: `stack bogus` exits 2 and prints usage; `stack` with no argument also exits 2 with usage (no "unbound variable").
- [ ] **Step 2: Run** `bash tests/test_stack.sh` — expected: all three FAIL (no `stack` yet).
- [ ] **Step 3: Implement** `env.example` and `stack` preamble + `init` (generate the key on its own line, `secret=$(openssl rand -hex 32)`, so `set -e` catches a failure; `trap 'rm -f "${tmp:-}"' EXIT` right after creating the temp file, so a failed run never leaves a secret-bearing `.env.XXXXXX` behind; substitute with bash parameter expansion, not `sed` (the secret would show in `ps` as a `sed` argument): `c=$(cat env.example); c=${c//__SECRET__/$secret}; c=${c//__STACK_HOME__/$STACK_HOME}; printf '%s\n' "$c" >"$tmp"`; write to `tmp=$(mktemp "$STACK_HOME/.env.XXXXXX")` — mode 600 from creation, so the secret is never world-readable — then `chmod 600 "$tmp"` and `mv "$tmp" .env`; a failed run never leaves a half `.env`).
- [ ] **Step 4: Run** `bash tests/test_stack.sh` — expected: 3 PASS.

### Task 2: `stack start | stop | status | logs` for Open WebUI + LM Studio

**Files:**
- Modify: `stack`
- Test: `tests/test_stack.sh` (add tests + fakes in `tests/fakes/`: `lms`, `pgrep`, `curl`, `lsof`, `open-webui`)

**Interfaces:**
- Consumes: Task 1 preamble, `.env`.
- Produces (later modules add services by following the same pattern):
  - Paths: logs `$STACK_HOME/logs/<svc>.log`, PIDs `$STACK_HOME/run/<svc>.pid`.
  - `OPENWEBUI_BIN` env override, default `$STACK_HOME/openwebui/.venv/bin/open-webui`.
  - `STACK_WAIT_SECS` env override, default `60`.
  - `start`:
    1. if `pgrep -x Bionic` succeeds → print `quit Bionic first`, exit 1, start nothing;
    2. `.env` missing → print `run ./stack init first`, exit 1;
    3. `mkdir -p logs run`. **Validate `.env`** (refuse with exit 1 and a one-line reason, before touching LM Studio):
       - `stat -f %Lp .env` is not `600` → `.env must be mode 600 (chmod 600 .env)`;
       - file contains a `\r` → `.env has Windows line endings (CRLF)`;
       - read values with helper `env_get <KEY>` = `env -i /bin/bash -c 'set -a; . ./.env; eval "printf %s \"\${$1:-}\""' _ "<KEY>"` — a clean shell, so a value exported by the caller's shell can't hide a missing line — and check (reject a list value that is empty, starts/ends with `;` or contains `;;` **before** splitting, since `IFS=';' read` drops a trailing empty entry): `WEBUI_SECRET_KEY` matches `^[0-9a-f]{64}$` → else `WEBUI_SECRET_KEY missing or malformed`; every `;`-separated entry of `OPENAI_API_BASE_URLS`, plus `OPENAI_API_BASE_URL` and `RAG_OPENAI_API_BASE_URL`, matches `^http://127\.0\.0\.1:[0-9]+(/|$)` (exact host — rejects `http://127.0.0.1:1234@remote.example/v1`, empty entries, https/remote hosts) → else `<VAR> must point at http://127.0.0.1 (got '<value>')`; `OFFLINE_MODE` equals `True` and `CORS_ALLOW_ORIGIN` equals `http://127.0.0.1:8060;http://localhost:8060` → else `<VAR> must be '<expected>' (got '<value>')` (a deleted line means OFFLINE_MODE off / CORS `*`). The secret **never enters `stack`'s own variables** (an inherited exported name of any case would carry an assigned value on to `lms`): the `WEBUI_SECRET_KEY` check runs entirely inside the clean shell — `env -i /bin/bash -c 'set -a; . ./.env; re="^[0-9a-f]{64}\$"; [[ ${WEBUI_SECRET_KEY:-} =~ $re ]]'` (exit status only, nothing printed). Only the non-secret keys go through `env_get`.
       `.env` is **not** loaded into `stack`'s own environment (so LM Studio, started next, never inherits the secrets); it is loaded only inside the clean `env -i` shell that launches Open WebUI (step 7).
    4. LM Studio server: if `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:1234/v1/models` already answers, skip; else `lms server start --port 1234 --bind 127.0.0.1` and poll the same URL until `$SECONDS` passes `STACK_WAIT_SECS` → on timeout print `LM Studio server did not answer on 1234`, exit 1. Then run the `status` loopback check for port 1234 (shared function `listen_addrs <port>`); any non-loopback address → print `LM Studio listens beyond this laptop (<addr>) — set it to localhost in LM Studio`, exit 1. (splash is not managed: `status` only warns for it.)
    5. `ps_out=$(lms ps) || { echo "lms ps failed"; exit 1; }` (if inside a function: `local ps_out` on its own line first — `local x=$(cmd) || …` never fails, `||` sees `local`'s status); if it does not contain `text-embedding-nomic-embed-text-v1.5` (match with `case`) → `lms load text-embedding-nomic-embed-text-v1.5 -y` (no `--ttl`);
    6. if `run/openwebui.pid` is live (Live PID rule) → print `openwebui already running`, exit 0. Else if `lsof -nP -iTCP:8060 -sTCP:LISTEN` shows a listener → print `port 8060 in use by <COMMAND> (PID <PID>) — an untracked Open WebUI? stop it with: kill <PID>`, exit 1;
    7. launch in a **clean environment** — nothing from the caller's shell reaches Open WebUI (no `DATABASE_URL`, `S3_*`, `OTEL_*`, proxy vars, …):
       `env -i HOME="$HOME" PATH=/usr/bin:/bin TMPDIR="${TMPDIR:-/tmp}" ANONYMIZED_TELEMETRY=False NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost nohup /bin/bash -c 'set -a; . ./.env; set +a; exec "$0" serve --host 127.0.0.1 --port 8060' "$OPENWEBUI_BIN" >>logs/openwebui.log 2>&1 &`, write `$!` to the pid file (`nohup` and `bash -c` both `exec`, so `$!` is Open WebUI's PID);
    8. wait ~2 s; if the PID is no longer live (Live PID rule) → print `openwebui exited at start:` plus `tail -n 20 logs/openwebui.log`, remove the pid file, exit 1. Else print `openwebui starting — first start can take a few minutes; check ./stack status`.
  - `stop`: for each `run/*.pid` (guard `[ -e "$f" ] || continue`; `run/` may not exist): if live → `kill`, wait up to 10 s polling `kill -0 "$pid"` (not the Live PID rule, which a not-yet-reaped exiting process can fail early), then `kill -9`; remove the pid file whether live or dead. Never calls `lms server stop` / `lms unload`.
  - `status`: one line per service, format `%-10s %-8s %s` → name, state, detail `127.0.0.1:<port>` (`splash` and `bonsai` add ` (not managed by stack)`):
    - `openwebui`: `up` iff pid is live (Live PID rule) **and** `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:8060/health`; `starting` iff pid is live but health doesn't answer yet; else `down`;
    - `lmstudio` up iff `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:1234/v1/models`;
    - `splash` (Flash-Next) up iff `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:8050/v1/models`;
    - `bonsai` (splash Bonsai) up iff `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:8051/v1/models`;
    - `embedding` (checked only when `lmstudio` is up, so `status` never wakes LM Studio; else `unknown`): `loaded` iff `lms ps` output (`|| true`) contains `text-embedding-nomic-embed-text-v1.5`, else `missing` (detail: `run ./stack start to load it`);
    - for ports 8060 (openwebui), 1234 (lmstudio), 8050 (splash), 8051 (bonsai): `out=$(lsof -nP -iTCP:<port> -sTCP:LISTEN 2>/dev/null || true)`; skip lsof's header line (first line, starts with `COMMAND`); in each remaining line take the address from the NAME column (the field before `(LISTEN)`); if any address is not `127.0.0.1:<port>` / `[::1]:<port>` → print `WARNING: <svc> listens beyond this laptop (<addr>)`.
    - if `pgrep -x Bionic` succeeds → print `WARNING: Bionic is running — it fights LM Studio for the engine; quit it`.
  - `logs <svc>`: known services in this module: `openwebui` only → `tail -n 100 logs/openwebui.log`; missing or unknown svc → usage, exit 2.

- [ ] **Step 1: Write failing tests**. Fakes in `tests/fakes/`, all controlled by env vars:
  - every fake appends `<name> <args>` to `$HOME/fake.log` as one complete line (tests below say `FAKE_LOG` for this file);
  - `open-webui`: writes its full environment to `$HOME/fake_openwebui.env.tmp` then `mv` to `$HOME/fake_openwebui.env` (= `FAKE_ENV` below; atomic — a test never reads a half-written dump), then `trap 'kill $! 2>/dev/null; exit 0' TERM; sleep 300 & wait` (keeps the `open-webui serve` command line visible to `ps` and leaves no orphaned `sleep`);
  - `pgrep`: `FAKE_BIONIC=1` → exit 0 (Bionic running); unset/0 → exit 1;
  - `curl`: succeeds (prints `{}`) only if the URL's port is in space-separated `$FAKE_UP_PORTS` **or** a file `$HOME/state/up.<port>` exists, else exit 7. Before that check, for port 1234 only: if `$HOME/state/ready_after` exists, decrement the number in it (`n=$((n - 1))`, never `((--n))`, which returns 1 at zero under `set -e`) and, when it reaches 0, remove it and create `$HOME/state/up.1234` (a slow LM Studio — counter-based, no background sleep that could hold a test's `$(...)` pipe open);
  - `lms` (starts with `mkdir -p "$HOME/state"`): `ps` prints `$FAKE_LMS_PS`, plus `text-embedding-nomic-embed-text-v1.5` if `$HOME/state/emb` exists; `load` touches `$HOME/state/emb`; `server start` creates `$HOME/state/up.1234` (the server "comes up") unless `FAKE_LMS_NEVER_READY=1`, or, when `FAKE_LMS_READY_AFTER=N` is set, writes `N` to `$HOME/state/ready_after` instead (fakes read it from `$HOME`, so it survives `env -i`: the `lms` fake runs from `stack`'s own environment, which keeps `FAKE_*`); every call **appends** its env plus a `---` line to `$HOME/fake_lms.env` (= `FAKE_LMS_ENV`, so a leak in any call is kept, not overwritten by the next); all subcommands exit 0;
  - `lsof`: prints `$FAKE_LSOF` only when its `-iTCP:<port>` argument equals `$FAKE_LSOF_PORT`, else prints nothing and exits 1. `FAKE_LSOF` values always include lsof's real header line `COMMAND     PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME`. Exact data lines used below (name them in the tests verbatim):
    - `LMS_WILD` = `LM\x20Stu 4242 user 23u IPv4 0x1 0t0 TCP *:1234 (LISTEN)`
    - `LMS_V4`   = `LM\x20Stu 4242 user 23u IPv4 0x1 0t0 TCP 127.0.0.1:1234 (LISTEN)`
    - `LMS_V6`   = `LM\x20Stu 4242 user 24u IPv6 0x2 0t0 TCP [::1]:1234 (LISTEN)`
    - `NODE_8060`= `node 501 user 23u IPv4 0x1 0t0 TCP 127.0.0.1:8060 (LISTEN)`
    - `BONSAI_WILD` = `splash 777 user 5u IPv4 0x3 0t0 TCP *:8051 (LISTEN)`
  - Any background process a test starts itself (e.g. `sleep 30`) is started with `>/dev/null 2>&1` and killed at the end of the test.
  "No open-webui launched" means both: no `run/openwebui.pid` **and** no line matching `^open-webui ` in `FAKE_LOG`. A line "`curl` lines for `:1234`" means lines matching `^curl .*:1234` (the `lsof` fake also logs `-iTCP:1234`). The secret-leak check in `test_start_exports_env_intact` reads `.env`'s secret into a test variable that is **not** exported and not named `secret`.
  Status assertions match the padded format with a regex, e.g. `grep -E '^lmstudio +up'` — never change the `%-10s %-8s` format to suit a test.
  Tests (use `wait_for_file` before reading `FAKE_ENV` / the fake's `FAKE_LOG` line):
  - `test_start_refuses_with_bionic`: `FAKE_BIONIC=1` → exit 1, output has `quit Bionic first`, no `run/openwebui.pid`, `FAKE_LOG` has no `lms` call.
  - `test_start_requires_env`: no `.env` → exit 1, `run ./stack init first`.
  - `test_start_exports_env_intact` (test shell also exports `DATABASE_URL=postgres://x` and `HTTPS_PROXY=http://proxy.example:3128`): after start, `FAKE_ENV` has `OPENAI_API_BASE_URLS=http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1;http://127.0.0.1:8051/v1`, `OPENAI_API_KEYS=lm-studio;splash;splash`, `CORS_ALLOW_ORIGIN=http://127.0.0.1:8060;http://localhost:8060`, `WEBUI_URL=http://127.0.0.1:8060`, `RAG_EMBEDDING_CONTENT_PREFIX=search_document: ` (trailing space), `WEBUI_SECRET_KEY` = value in `.env`, `ANONYMIZED_TELEMETRY=False`, `NO_PROXY=127.0.0.1,localhost`, and **no** `DATABASE_URL` / `HTTPS_PROXY`; open-webui args are `serve --host 127.0.0.1 --port 8060`; `FAKE_LOG` contains `lms server start --port 1234 --bind 127.0.0.1`; `FAKE_LMS_ENV` (all calls) does not contain the 64-hex secret value from `.env` (the name itself may appear: the test exports a sentinel under it) — the test shell also exports `secret=sentinel` and `WEBUI_SECRET_KEY=sentinel2` beforehand, so holding the secret in any inherited-exported variable (lowercase or not) fails the value check.
  - `test_start_embedding_load`: `FAKE_LMS_PS` empty → `FAKE_LOG` contains `lms load text-embedding-nomic-embed-text-v1.5 -y` and no `--ttl`; in a fresh test home with `FAKE_LMS_PS` listing the model → no `lms load` in `FAKE_LOG`.
  - `test_start_is_idempotent`: start twice → the PID in `run/openwebui.pid` is the same after both runs, exactly one line matching `^open-webui serve ` and exactly one matching `^lms load ` in `FAKE_LOG` (a bare `serve` grep also hits `lms server start`) (after `wait_for_file`), second run prints `openwebui already running`.
  - `test_start_skips_lms_server_when_up`: `FAKE_UP_PORTS="1234"` before start → `FAKE_LOG` has no `lms server start`.
  - `test_start_rejects_crlf`: `.env` rewritten with CRLF line endings → exit 1, `CRLF`, no `lms` call, no open-webui launched.
  - `test_start_rejects_bad_secret`: `WEBUI_SECRET_KEY` line removed → exit 1, `WEBUI_SECRET_KEY missing or malformed`; same for a 63-hex-char key and for a 64-char uppercase-hex key (pins the regex, not just presence).
  - `test_start_rejects_offbox_url`: `RAG_OPENAI_API_BASE_URL` line removed (while the test's own shell exports `RAG_OPENAI_API_BASE_URL=http://127.0.0.1:1234/v1` — must still be rejected) → exit 1 naming `RAG_OPENAI_API_BASE_URL`; separately `OPENAI_API_BASE_URLS="http://127.0.0.1:1234/v1;"` (trailing empty entry) → exit 1 naming `OPENAI_API_BASE_URLS`; separately `OPENAI_API_BASE_URLS="http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1;https://api.openai.com/v1"` (bad URL in the **last** slot, so a first-entry-only check fails the test) → exit 1 naming `OPENAI_API_BASE_URLS`; separately the same list with `http://127.0.0.1:1234@remote.example/v1` in slot 3 → exit 1 naming `OPENAI_API_BASE_URLS`; separately `OPENAI_API_BASE_URL` line removed → exit 1 naming `OPENAI_API_BASE_URL ` (trailing space, so it can't match `OPENAI_API_BASE_URLS`).
  - `test_start_rejects_bad_mode`: `chmod 644 .env` → exit 1, `mode 600`.
  - `test_start_refuses_wildcard_lmstudio`: `FAKE_LSOF_PORT=1234`, `FAKE_LSOF` = header + `LMS_WILD` → exit 1, `LM Studio listens beyond this laptop`, no open-webui launched; same result for header + `LMS_V4` + `LMS_WILD` (wildcard second) and header + `LMS_WILD` + `LMS_V4` (wildcard first) — so a check that reads only the first or only the last data line fails; and again with `FAKE_UP_PORTS="1234"` (LM Studio already up, `lms server start` skipped) + header + `LMS_WILD` → still exit 1 (the loopback check runs on both paths).
  - `test_start_refuses_busy_port`: `FAKE_LSOF_PORT=8060`, `FAKE_LSOF` = header + `NODE_8060` → exit 1, output contains `port 8060 in use by node` and `kill 501`, no open-webui launched.
  - `test_start_reports_early_exit`: `OPENWEBUI_BIN` = a fake that prints `boom` and exits 1 → `start` exits 1, output contains `openwebui exited at start` and `boom`, no pid file left.
  - `test_status_up_when_running`: `FAKE_UP_PORTS="1234 8060 8050 8051"`, start → `status` shows `openwebui up`, `lmstudio up`, `splash up` and `bonsai up` each with `(not managed by stack)`, `embedding loaded`; then `FAKE_UP_PORTS="1234 8060 8050"` → `splash up` and `bonsai down` (each splash server is probed on its own port).
  - `test_status_starting`: `FAKE_UP_PORTS="1234"`, start → `status` shows `openwebui starting`.
  - `test_status_warns_bionic`: `FAKE_BIONIC=1` → `status` output contains `WARNING: Bionic is running`.
  - `test_garbage_pid_file`: `run/openwebui.pid` empty, then containing `abc` → `status` shows `down`, `stop` exits 0 and removes it.
  - `test_without_stack_home_env`: copy only `stack` + `env.example` into a temp dir `$t`, unset `STACK_HOME`, set `HOME="$t"`, run `"$t/stack" init` from `/` → `$t/.env` exists and nothing was created in `/`; then `"$t/stack" start` (fakes) from `/` → `$t/run/openwebui.pid` and `$t/logs/openwebui.log` exist; end with `"$t/stack" stop` (the runner's trap only knows `$STACK_HOME`). (The only test proving the script finds its own folder.)
  - `test_stale_pid_is_ignored`: `FAKE_UP_PORTS="1234 8060"` (so "down" can only come from the PID check); write `run/openwebui.pid` with a dead PID (`sleep 0 & p=$!; wait $p`) → `status` shows `openwebui down`; `start` launches a new one.
  - `test_foreign_pid_is_not_killed`: start `sleep 30 &` in the test, write its PID to `run/openwebui.pid`, `FAKE_UP_PORTS="1234 8060"` → `status` shows `openwebui down`; `stop` leaves that `sleep` alive (`kill -0` still succeeds) and removes the pid file.
  - `test_start_fails_when_lmstudio_never_answers`: `FAKE_LMS_NEVER_READY=1`, `STACK_WAIT_SECS=3` (not 2: `$SECONDS` is whole seconds, so a deadline-first loop could time out after one poll) → exit 1 within 5 s, `did not answer on 1234`, no open-webui launched, and `FAKE_LOG` has ≥ 2 `curl` lines for `:1234` after the `lms server start` line (it polled).
  - `test_start_waits_for_slow_lmstudio`: `FAKE_LMS_READY_AFTER=3`, `STACK_WAIT_SECS=10` → `start` exits 0, open-webui is launched, and `FAKE_LOG` has ≥ 3 `curl` lines for `:1234` after the `lms server start` line (a single check without a poll loop fails this).
  - `test_start_rejects_privacy_off`: `OFFLINE_MODE` line removed → exit 1 naming `OFFLINE_MODE`, no `lms` call; separately `CORS_ALLOW_ORIGIN` line removed → exit 1 naming `CORS_ALLOW_ORIGIN`; separately `OFFLINE_MODE=False` → exit 1 naming `OFFLINE_MODE`; separately `CORS_ALLOW_ORIGIN="*"` → exit 1 naming `CORS_ALLOW_ORIGIN` (so a non-empty-only check fails). Every case: no `lms` call, no open-webui launched.
  - `test_stop_kills_and_leaves_lmstudio`: start then stop → PID gone, pid file removed, `FAKE_LOG` has no `lms server stop` / `lms unload`.
  - `test_status_loopback_warning`: `FAKE_LSOF_PORT=1234`, `FAKE_LSOF` = header + `LMS_WILD` → output contains `WARNING: lmstudio listens beyond this laptop` and no warning for `openwebui`, `splash` or `bonsai`; then header + `LMS_V4` + `LMS_WILD` and header + `LMS_WILD` + `LMS_V4` → each contains `WARNING: lmstudio listens beyond this laptop`; then `FAKE_LSOF` = header + `LMS_V4` + `LMS_V6` → no `WARNING` at all; then `FAKE_LSOF_PORT=8051`, `FAKE_LSOF` = header + `BONSAI_WILD` → output contains `WARNING: bonsai listens beyond this laptop`.
  - `test_status_survives_no_listeners`: `FAKE_UP_PORTS=""`, no `FAKE_LSOF` → `status` exits 0 and prints `openwebui`, `lmstudio`, `splash`, `bonsai` as `down` and `embedding unknown`.
  - `test_logs_unknown_service`: `stack logs nope` and `stack logs` (no arg) both exit 2.
  - `test_stop_with_no_run_dir`: fresh `STACK_HOME` with no `run/` → `stop` exits 0.
  - Each test kills any fake `open-webui` it started (trap in the runner).
- [ ] **Step 2: Run** `bash tests/test_stack.sh` — expected: the new tests FAIL, Task 1 tests still PASS. One expected early pass: `test_logs_unknown_service` (on Task 1 code `logs` is already an unknown command → exit 2); don't force it red.
- [ ] **Step 3: Implement** `start`, `stop`, `status`, `logs` in `stack` per the Interfaces block.
- [ ] **Step 4: Run** `bash tests/test_stack.sh` — expected: all PASS.

### Task 3: Install Open WebUI and run the real gate

**Files:**
- Create: `$STACK_HOME/openwebui/.venv` (uv venv), `$STACK_HOME/.env` (via `./stack init`)
- Create: `README.md` (≤ 30 lines: what the stack is, `./stack init|start|stop|status|logs`, "quit Bionic first", start each splash server (Flash-Next 8050, Bonsai 8051 — see splash's own run notes) with `--default-reasoning-effort low`, the first account becomes admin, and: "after the first start, Open WebUI saves most settings in its database — editing `.env` then changes only environment-only values, e.g. `OFFLINE_MODE`, `DATA_DIR`, `WEBUI_SECRET_KEY`, `CORS_ALLOW_ORIGIN`; change the rest in Admin → Settings", and: "if `status` shows openwebui `down` a few seconds after `start`, see `./stack logs openwebui` — late start-up errors land there", and: "adding a non-local connection in Admin → Connections sends chats and documents off this laptop — don't")

**Interfaces:**
- Consumes: Tasks 1–2.

- [ ] **Step 1: Install**
  `cd ~/local-ai-stack && uv venv --python 3.12.13 openwebui/.venv && uv pip install --python openwebui/.venv/bin/python open-webui==0.13.5`
  Verify: `openwebui/.venv/bin/open-webui --help` prints usage including `serve`.
- [ ] **Step 2:** `chmod 700 ~/local-ai-stack` (other accounts on the Mac can't list or read it), then `./stack init` → `.env` created, mode 600; replace the `<date filled in at Task 3 install>` comment in `.env` and `env.example` with today's date.
- [ ] **Step 3: Real gate** (spec "Done when" 1–3, 5, 7 — run and paste output):
  - `./stack start` then `./stack status` → `openwebui up`, `lmstudio up` (first start can take minutes; re-run `status` until up, max 5 min; if not, `./stack logs openwebui`).
  - `lsof -nP -iTCP:8060 -iTCP:1234 -iTCP:8050 -iTCP:8051 -sTCP:LISTEN` → only `127.0.0.1` / `[::1]` addresses.
  - LM Studio's own listeners on any port: `lsof -nP -iTCP -sTCP:LISTEN` and read every row whose process is LM Studio (`LM\x20Stu`) or its helper `node` from `~/.lmstudio/.internal/utils/` (check with `ps -p <PID> -o command=`) → only `127.0.0.1` / `[::1]` (its daemon may open more than 1234).
  - Every socket Open WebUI opens, on any port: `lsof -nP -a -p "$(cat run/openwebui.pid)" -i` → all LISTEN (TCP) and UDP rows bound to `127.0.0.1` / `[::1]` only (outgoing connections to 127.0.0.1:1234 are fine).
  - `curl -s 127.0.0.1:8060/health` → `{"status":true}` (or the version's OK body).
  - `lms ps` → `text-embedding-nomic-embed-text-v1.5` listed, no TTL. If it shows a TTL (left over from an earlier auto-load), unload that copy manually once (`lms unload text-embedding-nomic-embed-text-v1.5`) and re-run `./stack start` — the script itself never unloads.
  - `grep -iE 'huggingface|Traceback' logs/openwebui.log` → a match means "read the log": it is a failure only if it shows a download attempt or a real error (OFFLINE_MODE honoured).
  - `./stack stop` → `./stack status` shows `openwebui down`; `lmstudio up` still.
- [ ] **Step 4: Owner step** (spec gates 4 and 6 — the owner, not the agent, creates the admin account, because its password is theirs):
  - Agent runs `./stack start` again (Step 3 ended stopped) and re-runs `./stack status` until `openwebui up` before handing over.
  - Owner opens http://127.0.0.1:8060, creates the admin account.
  - Model picker lists LM Studio models **and** `local/Qwen3.8-Flash-Next` **and** `local/Ternary-Bonsai-2.5-27B`; one reply from an LM Studio model and one from each splash server (both splash servers **must** be running for this step, each with `--default-reasoning-effort low`; ~52 GB together — a server that is down just leaves its model absent from the picker, so start it before judging the gate).
  - Chat model stays loaded across an upload (spec: "Builder verifies a chat model stays loaded across an upload"): with an LM Studio chat model just used, attach a small non-sensitive test `.txt` in that chat and ask about it → `lms ps` still lists **both** the chat model and the embedding model.
  - Agent then runs `./stack stop && ./stack start`; owner confirms they're still logged in / account exists, and Admin → Settings → Connections shows all three URLs and Admin → Documents shows the embedding engine `openai` / model `text-embedding-nomic-embed-text-v1.5`.
- [ ] **Step 5: Full test suite** `bash tests/test_stack.sh` → all PASS (pre-completion gate).
