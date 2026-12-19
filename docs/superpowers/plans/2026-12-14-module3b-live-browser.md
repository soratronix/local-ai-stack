# Module 3b — Live browser (Playwright MCP + real Chrome) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./stack` runs a visible Google Chrome (own profile, DevTools on 127.0.0.1:8063) and Playwright MCP (127.0.0.1:8062) attached to it, and its privacy check covers Open WebUI's tool-server settings so the browser tool is loopback-only, limited to 20 safe tools and never on by default.

**Architecture:** Two new `stack`-managed services in the Tika/SearXNG pattern (`spawn`, pid file, `pid_live`, status row, loopback checks, logs). `check_env` and `db_offbox` gain tool-server rules. Open WebUI is configured by the owner in Admin (recorded in README).

**Tech Stack:** bash 3.2 (`stack`, `tests/test_stack.sh` + fakes), macOS `/usr/bin/sqlite3` (JSON1), Node (Homebrew) + `@playwright/mcp@0.0.87`, Google Chrome 158, Open WebUI 0.13.5.

**Spec:** `docs/design/03b-live-browser.md` (approved 2026-12-14).

**Review history:** Stage 2 r1 (2026-12-14) REJECT — R1 URL forms of port 8062, R2 newline split, R3 blank filter entries, R4 connection `path`, R5 `test_without_stack_home_env`; all applied, plus minors (no race-prone order check, object guard, access_grants note, README unchecked list, Task 3 SIGHUP + link-routing checks).

## Global Constraints

- Ports: Playwright MCP **8062**, Chrome DevTools **8063**; both bind 127.0.0.1 only.
- Pinned `@playwright/mcp@0.0.87`; never `@latest`; no stealth/anti-detection add-ons; never the everyday Chrome profile.
- Chrome profile `browser/profile/`, Playwright output `browser/out/` — both git-ignored and created mode 700; Playwright MCP runs with cwd `browser/out`.
- The 20 safe tools (exact names): `browser_click browser_close browser_console_messages browser_drag browser_emulate_media browser_fill_form browser_find browser_handle_dialog browser_hover browser_navigate browser_navigate_back browser_network_requests browser_press_key browser_resize browser_select_option browser_snapshot browser_tabs browser_take_screenshot browser_type browser_wait_for`. Excluded: `browser_run_code_unsafe browser_evaluate browser_file_upload browser_drop browser_network_request`.
- Never read `.env` secrets; services start under `CLEAN_ENV` via `spawn`; bash 3.2 with `set -euo pipefail` (tests: `set -u`, every assertion `|| fail`).
- No git commits by implementers (Stage 6 commits). Never run `./stack` against the real install except in Task 3.
- Tests: `/bin/bash tests/test_stack.sh [name]`; `openwebui/.venv/bin/python -m unittest tests.test_purge` stays OK.

## Review Focus

1. Owner's real DB after Admin setup: `tool_server.connections` holds the browser entry with `config.function_name_filter_list` as a comma string **or** a JSON list → both parsed; an empty list or any name outside the 20 → refuse. (Task 1: `test_start_refuses_toolserver_db`)
2. A model or the global default with `toolIds` containing `server:mcp:…` → refuse naming the model. (Task 1)
3. The owner's everyday Chrome is already running → the stack's Chrome still starts as a separate instance (different `--user-data-dir`), and `stop` kills only the stack's Chrome. (Task 2: `test_stop_kills_chrome` uses a foreign-pid guard like `test_foreign_pid_is_not_killed`; live check in Task 3)
4. Chrome left running from a crash holds the profile lock → `start` must not spawn a second one on the same profile: `pid_live` sees it as running; if the pid file is gone but 8063 listens, `need_free_port 8063` refuses with a kill hint. (Task 2)
5. Node or Chrome missing → `start` refuses with an install hint, launching nothing. (Task 2: `test_start_requires_browser`)

---

### Task 1: Tool-server privacy checks (`check_env`, `db_offbox`)

**Files:**
- Modify: `stack` — `check_env` (90-138), `db_offbox` (161-203; comment lines above it), README bullet line 17
- Test: `tests/test_stack.sh` (fixtures near 166-195, new tests)

**Interfaces:**
- Produces: new `db_offbox` row types (sentences, printed like the existing ones; `start` dies on the first, `status` prints `WARNING: …`):
  - `tool server <url> points off this laptop — fix it in Admin → Settings → External Tools` (any `tool_server.connections[].url` not matching `URL_RE`, incl. empty)
  - `tool server <url> forwards your Open WebUI cookies — switch it off in Admin → Settings → External Tools` (`forward_cookies` true)
  - `tool server <path> points off this laptop — fix it in Admin → Settings → External Tools` (a connection `path` containing `://` that fails `URL_RE`; Open WebUI uses such a path as the full URL, `utils/tools.py:2114-2120`; empty/relative paths pass)
  - `the browser tool server (8062) must allow only the 20 safe tools — set its function filter list as in README (Live browser)` (**every** connection whose URL passes `URL_RE` and whose port is 8062 numerically — `$((10#$port)) -eq 8062`, so `http://127.0.0.1:8062`, `…:8062/mcp`, `…:08062/anything` all count, since Playwright MCP serves MCP on any path but `/sse`: filter list missing/empty, any entry blank after trimming (Open WebUI drops blanks, and an allow-list left empty allows everything, `utils/misc.py:85-122`), or any trimmed entry not exactly one of the 20 names)
  - `model <id> has a tool server on by default — remove it in Admin → Models → <id> → Tools` (`model.meta.toolIds` has an entry `like 'server:%'`)
  - `Open WebUI's default model settings turn a tool server on by default — remove it in Admin → Settings → Models` (`models.default_metadata` `toolIds` like `server:%`)
  - `an account turns a tool server on by default — clear it in Settings` (`user.settings` `$.ui.tools` like `server:%`) and `Open WebUI's default interface settings turn a tool server on by default — clear it in Admin` (`ui.default_interface_settings` `$.tools` like `server:%`) — the chat page falls back to `$settings.tools` (`Chat.svelte` ~1490; Stage 3 minor 2)
- `check_env`: `TOOL_SERVER_CONNECTIONS must not be set in .env (add tool servers in Admin)` when non-empty (it seeds `tool_server.connections` on a fresh DATA_DIR, `config.py:364-370`).

- [ ] **Step 1: Failing tests** (fixtures already have `config`, `model`, `user`; use `dbset tool_server.connections '<json>'`, `dbmodel`; reset between reject cases with `reset_db`, all rejects before any `start_ok`)

```bash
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
  reset_db; good_tools; dbmodel 'My Model' '{"toolIds":["server:mcp:browser"]}'
    expect_rejected 'model My Model has a tool server on by default'
  reset_db; good_tools; dbset models.default_metadata '{"toolIds":["server:mcp:browser"]}'
    expect_rejected "Open WebUI's default model settings turn a tool server on by default"
  reset_db; good_tools; dbuser u1 '{"ui":{"tools":["server:mcp:browser"]}}'
    expect_rejected 'an account turns a tool server on by default'
  reset_db; good_tools; dbset ui.default_interface_settings '{"tools":["server:mcp:browser"]}'
    expect_rejected "Open WebUI's default interface settings turn a tool server on by default"
  # pass: good entry (string form), same entry with the list as a JSON array, a model with a non-server tool id, null/[] seeds
  reset_db; good_tools; dbmodel m1 '{"toolIds":["my_local_function"]}'; start_ok
  ! out_has 'tool server' || fail "false alarm: $out"
  # + separately: tool_server.connections '[]', 'null', '[1]' → start_ok; JSON-array form of the 20 names → start_ok;
  #   an openapi connection with url http://127.0.0.1:9000 and path "openapi.json" → start_ok;
  #   tool_server.connections '["x"]' and '["http://a",{"url":"http://127.0.0.1:9000"}]' → no "cannot read" error
}

test_status_warns_toolserver_db()   # init_env; good_db; dbset tool_server.connections '[{"url":"https://x.example/mcp"}]'; run_stack status → rc 0, 'WARNING: tool server https://x.example/mcp points off this laptop'

test_start_rejects_toolserver_env() # init_env; env_put TOOL_SERVER_CONNECTIONS "'[]'" → expect_rejected TOOL_SERVER_CONNECTIONS; reinit → start_ok
```
(Write the `#` pass notes as real cases.)

- [ ] **Step 2: Run them, see them fail** — `for t in test_start_refuses_toolserver_db test_status_warns_toolserver_db test_start_rejects_toolserver_env; do /bin/bash tests/test_stack.sh $t; done` → FAIL.

- [ ] **Step 3: Implement**
- `check_env`: add `TOOL_SERVER_CONNECTIONS` to the existing must-be-empty loop with the `DEFAULT_*` keys (own message as above).
- `db_offbox`: new `union all` arms (not in the config `where` — the URL-token loop would misread JSON). One row per
  connection field, keyed by the connection's array index `j.key`, every printed value wrapped in `json_quote(x)`
  (Stage 2 R2/R6: `json_extract` returns raw text, so an embedded newline would split the row and an embedded NUL
  would truncate it in the sqlite3 shell — both let a risky entry slip past; `json_quote` prints them escaped as
  `\n` / `\u0000` on one line). `J` below = `json_each(case when json_valid(c.value) and json_type(c.value) =
  'array' then c.value else '[]' end) j` with `c.key = 'tool_server.connections'` and `j.type = 'object'` (the
  json_each column — `json_type(j.value)` errors on string elements):
  ```sql
  union all select 'tool_url', j.key || ' ' || json_quote(coalesce(json_extract(j.value, '$.url'), '')) from config c, J
  union all select 'tool_path', j.key || ' ' || json_quote(json_extract(j.value, '$.path')) from config c, J
    where json_extract(j.value, '$.path') like '%://%'
  union all select 'tool_cookies', j.key || ' ' || json_quote(coalesce(json_extract(j.value, '$.url'), '')) from config c, J
    where json_extract(j.value, '$.forward_cookies') = 1
  union all select 'tool_filter', j.key || ' ' || json_quote(case json_type(j.value, '$.config.function_name_filter_list')
      when 'array' then coalesce((select group_concat(f.value, ',') from json_each(j.value, '$.config.function_name_filter_list') f), '')
      else coalesce(json_extract(j.value, '$.config.function_name_filter_list'), '') end) from config c, J
  union all select 'model_tools', id from model
    where exists (select 1 from json_each(case when json_valid(meta) then meta else '{}' end, '$.toolIds') where value like 'server:%')
  union all select 'model_tools_default', 1 from config c where c.key = 'models.default_metadata'
    and exists (select 1 from json_each(case when json_valid(c.value) then c.value else '{}' end, '$.toolIds') t where t.value like 'server:%')
  union all select 'user_tools', 1 where exists (select 1 from user u, json_each(case when json_valid(u.settings) then u.settings else '{}' end, '$.ui.tools') t where t.value like 'server:%')
  union all select 'user_tools_default', 1 from config c where c.key = 'ui.default_interface_settings'
    and exists (select 1 from json_each(case when json_valid(c.value) then c.value else '{}' end, '$.tools') t where t.value like 'server:%')
  ```
  (R7: the `coalesce` around `group_concat` keeps `[]` / `[null]` from turning the whole row NULL and losing its
  index; Open WebUI treats an empty list as "no filter" = all 25 tools, so it must reach the refuse rule.)
  In bash, strip the outer `"…"` of each value **only when present** (`json_quote` leaves JSON objects/arrays/numbers
  unquoted — those still fail `URL_RE` or the exact-name match); then **refuse any `tool_url`, `tool_path`, or browser-connection (8062) filter value that still contains a backslash** (not other servers' filters — Stage 3 minor 5) —
  i.e. any JSON escape (`\n`, `\u0000`, `\"`…). `URL_RE` alone would accept a literal backslash, and the real value
  behind it holds a control character. A filter entry with an escape also fails the exact-name match.
  Row loop: **collect all tool rows first, then decide** (don't rely on union row order): `tool_url <i> <url>` →
  sentence unless `<url>` matches `URL_RE`; when it matches, read the port and mark connection `<i>` as the
  browser if `$((10#$port)) -eq 8062`; `tool_path <i> <path>` → sentence unless it matches `URL_RE`;
  `tool_cookies` → sentence; for every browser-marked `<i>`, its `tool_filter` value is split on `,`, each entry
  trimmed; refuse if the value is empty, any entry is blank, or any entry is not exactly one of the 20 names (hold
  them in one `BROWSER_TOOLS` variable at the top of `stack`); `model_tools` / `model_tools_default` → sentences.
  Verify every arm on `/usr/bin/sqlite3` with `""`, `null`, `[]`, `{}`, `[1]`, `[null]`, invalid JSON (no error, no
  false hit). Update the `ponytail:` comment listing what is checked; note there that `access_grants` (who may use a
  tool server) is not checked — empty means admin-only and the owner is the only account.
- README line 17: tool servers are now checked (loopback only, no cookie forwarding, browser allow-list, none on by default); remaining unchecked: Ollama, image generation, audio, Open WebUI "tether" device tools, `machines.connections`,
  and automations (`utils/automations.py:191` runs scheduled chats with a model's `toolIds` — covered only because
  default tool ids are refused).

- [ ] **Step 4: Green** — the Step 2 loop PASS, then full suite prints nothing but PASS; purge OK.

---

### Task 2: `chrome` and `browser` services in `stack`

**Files:**
- Create: `browser/package.json` (`{"private": true, "dependencies": {"@playwright/mcp": "0.0.87"}}`), `tests/fakes/chrome`, `tests/fakes/node` (executable)
- Modify: `stack` (vars after line 11, `pid_live` 49-54, `cmd_start`, `cmd_stop` if needed, `cmd_status`, loopback loop 347, `cmd_logs` 382), `.gitignore` (`browser/node_modules/`, `browser/profile/`, `browser/out/`), README (command list 5-10, new "Live browser" section)
- Test: `tests/test_stack.sh` (setup 21-37 + trap, `no_launch` 114-123, traps at 809 and 1254, new + extended tests)

**Interfaces:**
- `CHROME_BIN="${CHROME_BIN:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"`, `NODE_BIN="${NODE_BIN:-/opt/homebrew/bin/node}"`, `PW_CLI="$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js"`.
- Services `chrome` (pid `run/chrome.pid`, log `logs/chrome.log`) and `browser` (`run/browser.pid`, `logs/browser.log`).
- Launch lines (exact):
  ```bash
  mkdir -p browser/profile browser/out; chmod 700 browser/profile browser/out
  spawn chrome "$CHROME_BIN" --user-data-dir="$STACK_HOME/browser/profile" --remote-debugging-address=127.0.0.1 --remote-debugging-port=8063 --no-first-run --no-default-browser-check about:blank
  spawn browser /bin/bash -c 'cd "$1" && shift && exec "$0" "$@"' "$NODE_BIN" "$STACK_HOME/browser/out" "$PW_CLI" --host 127.0.0.1 --port 8062 --cdp-endpoint http://127.0.0.1:8063 --output-dir "$STACK_HOME/browser/out" --image-responses omit
  ```
- `pid_live`: `chrome) *"$CHROME_BIN --user-data-dir=$STACK_HOME/browser/profile"*`; `browser) *"$NODE_BIN $PW_CLI --host 127.0.0.1 --port 8062"*`.
- Order in `cmd_start`: install check (`[ -x "$NODE_BIN" ] && [ -r "$PW_CLI" ] && [ -x "$CHROME_BIN" ] || die "browser not installed — see README (Live browser)"`) next to the SearXNG one; `listen_addrs 8062` / `8063` wildcard refusals (`port 8062 listens beyond this laptop (…) — stop that program first`, same for 8063); `pid_live` checks (`chrome already running`, `browser already running`); `need_free_port 8063` / `8062` in the pre-spawn block, each only when that service needs launching (like the existing ones); spawn chrome, then browser, both added to `$spawned`. Chrome must be spawned before browser; the browser connects lazily (first tool call), so no wait is needed.
- `cmd_status` rows after searxng: `chrome` (`starting` if pid live, `up` if `curl -q -sf -m 2 --noproxy '*' http://127.0.0.1:8063/json/version`), address `127.0.0.1:8063 (browser window)`; `browser` (`up` if `curl -q -s -o /dev/null -m 2 --noproxy '*' http://127.0.0.1:8062/mcp` exits 0 — any HTTP answer), address `127.0.0.1:8062`. Loopback loop gains `chrome:8063 browser:8062`. `cmd_logs` accepts `chrome|browser`.
- `cmd_stop`: unchanged loop (TERM, wait, KILL). Chrome's helper processes exit with the main process; Task 3 verifies live — if any survive, add a `pkill -f -- "--user-data-dir=$STACK_HOME/browser/profile"` after the chrome kill (only then, with a test).

- [ ] **Step 1: Fakes, harness, failing tests**
  - `tests/fakes/chrome`: logs `chrome $*` to `$HOME/fake.log`, dumps env to `$HOME/fake_chrome.env`, `exec -a "$0 $*" sleep 300`.
  - `tests/fakes/node`: logs `node $*` and its cwd (`pwd >"$HOME/fake_node.cwd"`), dumps env to `$HOME/fake_node.env`, `exec -a "$0 $*" sleep 300`.
  - `setup`: export `CHROME_BIN="$FAKES/chrome" NODE_BIN="$FAKES/node"`; create `$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js` (empty file); traps (setup, `test_without_stack_home_env`, `test_lock_refuses_second_run`) also `pkill -f "$T/fakes/chrome"` and `pkill -f "$T/fakes/node"`. `test_without_stack_home_env` (tests/test_stack.sh:806-822) runs from its own `$t`: it must also `mkdir -p "$t/browser/node_modules/@playwright/mcp"` and touch `cli.js` there, or its `start` dies "browser not installed" (Stage 2 R5). `no_launch` also asserts no `run/chrome.pid`, `run/browser.pid`, `! logged '^chrome '`, `! logged '^node '`. Add `CHROME_WILD` / `JUPYTER_8062`-style lsof lines for 8062 and 8063.
  - New tests (mirror the searxng ones, same style):
    - `test_start_launches_browser`: start_ok; chrome launched with exactly `--user-data-dir=$STACK_HOME/browser/profile --remote-debugging-address=127.0.0.1 --remote-debugging-port=8063 --no-first-run --no-default-browser-check about:blank`; node launched with `$STACK_HOME/browser/node_modules/@playwright/mcp/cli.js --host 127.0.0.1 --port 8062 --cdp-endpoint http://127.0.0.1:8063 --output-dir $STACK_HOME/browser/out --image-responses omit`; `fake_node.cwd` = `$STACK_HOME/browser/out` (compare with `cd … && pwd -P` on both sides); `browser/profile` and `browser/out` mode 700; neither fake env has `WEBUI_SECRET_KEY`, `SEARXNG_SECRET` or `HTTPS_PROXY` (export one before start). Use `wait_for_file` before reading `fake_node.cwd`, `fake_node.env`, `fake_chrome.env`. (No launch-order assertion: both are backgrounded and their log writes race.)
    - `test_start_requires_browser`: three cases — `NODE_BIN` missing, `cli.js` removed, `CHROME_BIN` missing → each `expect_rejected 'browser not installed'`.
    - `test_start_refuses_busy_browser_ports`: 8062 and 8063 busy (two cases) → `port 806x in use by`, kill hint, `no_launch`.
    - `test_start_refuses_wildcard_browser_ports`: `port 8062 listens beyond this laptop`, same for 8063.
    - `test_start_reports_browser_early_exit`: `NODE_BIN` = a script that exits 1 → `browser exited at start`, no `run/browser.pid`.
    - `test_stop_kills_chrome_and_browser`: mirror `test_stop_kills_searxng`.
    - `test_logs_browser`: mirror `test_logs_searxng` for `chrome` and `browser`.
  - Extend like searxng was: `test_start_is_idempotent` (`chrome already running`, `browser already running`, one launch each), `test_status_up_when_running` (8062/8063 in `FAKE_UP_PORTS` → `^chrome +up`, `^browser +up`; curl logged for `8063/json/version` and `8062/mcp`), `test_status_starting`, `test_garbage_pid_file`, `test_foreign_pid_is_not_killed`, `test_status_survives_no_listeners`, `test_status_loopback_warning` (8062 and 8063 wildcard cases + "no other service warns").
- [ ] **Step 2: Red** — run the new and extended tests → FAIL (no services).
- [ ] **Step 3: Implement** the Interfaces above; `.gitignore`; README: command list mentions Chrome + browser (`logs chrome|browser`), and a "Live browser" section: install (`cd ~/local-ai-stack && npm install --prefix browser` — uses the pinned `browser/package.json`; commit the generated `browser/package-lock.json`), what `start` opens (a Chrome window with its own profile; log in there only to sites the model may use as you; click "I'm human" checks yourself), Admin → Settings → External Tools (type MCP, URL `http://127.0.0.1:8062/mcp`, auth none, cookie forwarding off, function filter list = the 20 names as one comma-separated line, printed in full), per-chat switch in + / Integrations, "no browser in chats with sensitive files", and "don't set the browser as a default tool for any model". Also note (Stage 3 minors): the allow-list is not a hard
  boundary — `browser_navigate` accepts `javascript:` URLs, and pages may register their own tools (WebMCP) whose
  names can pass the list; `browser/out` keeps screenshots/snapshots of visited (possibly logged-in) pages — delete
  its contents when done (purge doesn't); if Chrome relaunches itself (update) or you quit it with Cmd+Q, run
  `./stack stop` (kill the stray Chrome if `start` shows the 8063 kill hint) and `./stack start` to get the window back.
- [ ] **Step 4: Green** — new + extended tests PASS; full suite prints nothing but PASS; purge OK.

---

### Task 3: Install + live gate (orchestrator + owner, after Stage 5)

- [ ] **Step 1: Install** — `cd ~/local-ai-stack && npm install --prefix browser` (pinned 0.0.87; network: npm registry); confirm `browser/node_modules/@playwright/mcp/package.json` version 0.0.87; keep `browser/package-lock.json`; update the owner's ports registry row (8062 Playwright MCP, 8063 Chrome DevTools) — owner does it or approves the edit.
- [ ] **Step 2: Start** — `./stack stop && ./stack start` (the owner's everyday Chrome may be running): a second Chrome window appears; `ps -p $(cat run/chrome.pid) -o command=` and `ps -p $(cat run/browser.pid) -o command=` match `pid_live`; `./stack status` shows chrome and browser up with no WARNING; `lsof -nP -iTCP:8062 -sTCP:LISTEN` and `:8063` show 127.0.0.1 only. Then `./stack stop`: no process with `--user-data-dir=…/browser/profile` remains (`pgrep -f`), the everyday Chrome is still running; `./stack start` again works (no profile lock).
- Also: close the Terminal window that ran `start` → `./stack status` (new window) still shows chrome up (Chrome
  replaces nohup's SIGHUP handling; if it dies, record it and detach the launch in a new session, e.g. via
  `/usr/bin/python3 -c 'import os,sys; os.setsid(); os.execv(sys.argv[1], sys.argv[1:])'`, with a test); click a link in another app (e.g. Mail/Notes) → note whether it opens in the
  everyday Chrome or the stack's (if the stack's, the model could see it via `browser_tabs` — record it and tell the owner).
- [ ] **Step 3: Owner settings** — Admin → Settings → External Tools as README; `./stack status` still clean (proves the allow-list format the UI saves passes the check; if the UI saves a form the check rejects, fix the parser, not the owner's setting). Check Admin → Models: no model has the browser as a default tool.
- [ ] **Step 4: Chat gate** — (a) chat with the browser tool **off**: ask for a page's content → the Chrome window shows no activity and a poll of `lsof -nP -iTCP:8062 -sTCP:ESTABLISHED` every 0.2 s during the reply shows no connection (`logs/browser.log` proves nothing: Playwright MCP logs no calls without `DEBUG`); run the same poll in (b) as the positive control — Open WebUI holds the MCP connection for the whole reply; (b) chat with it **on**: "open https://www.scrapingcourse.com/cloudflare-challenge and tell me what it says" → the visible window loads it and the answer quotes the page; (c) next message in the same chat: "now tell me the page title of the tab you have open" → answered from the same tab (tabs persist); (d) the model's tool list for that chat has none of the 5 excluded tools (ask it to list its browser tools, or check the tool server's tool list in Admin).
- [ ] **Step 5: Restart** — `./stack stop && ./stack start` → settings intact, `status` clean; a login made in the stack's Chrome (owner's choice of site) is still there.
- [ ] **Step 6: Stage 6/7** — commit; update `handoff.md`, `docs/design/00-index.md` row 3b; republish the public copy only on the owner's word (fresh scrubbed copy, re-check for personal details).

---

## Stage 2 round 2 (Opus, 2026-12-14) — REJECT; R6, R7 and the minor applied 2026-12-14 (owner: resume), plus: refuse any value still containing a backslash after unquoting
## Stage 2 round 3 (2026-12-14) — APPROVE (minor applied: strip quotes only when present)
## Stage 3 (fresh Opus, 2026-12-14) — PASS; 8 minors applied (lsof gate signal, $settings.tools arms, backslash rule scope, README notes on javascript:/WebMCP/browser/out/relaunch, SIGHUP fallback)
Round-1 fixes confirmed correct; the revised SQL parses and runs on /usr/bin/sqlite3 3.51.0.
- **R6 — NUL byte bypass:** filter `"browser_click\u0000,browser_evaluate"` (and URLs alike) — the sqlite3 shell
  stops printing at NUL, so the row shows only `browser_click`, while Open WebUI splits on `,` and allows
  `browser_evaluate`. Fix: print every value as `json_quote(x)` (escapes NUL as `\u0000`, newline as `\n`) instead
  of `<clean>`; in bash strip the outer quotes — anything still escaped fails `URL_RE` / the exact-name match.
  Add a `\u0000` reject test.
- **R7 — empty JSON-list filter loses its index:** `[]` / `[null]` → `group_concat` NULL → whole row NULL
  (`tool_filter ` with no index); Open WebUI treats `[]` as no filter (all 25 tools). Fix:
  `coalesce(<group_concat subquery>, '')`; add `[]` and `[null]` reject cases.
- Minor: use the json_each column `j.type = 'object'` instead of `json_type(j.value) = 'object'` (the latter errors
  on string elements like `["x"]`).
- Answers: two connections on 8062 are each checked (safe); userinfo URLs fail `URL_RE` (safe); IPv6 `[::1]` is
  refused by `URL_RE` (keep — README says use 127.0.0.1); `10#` port parsing fine.
**Resume:** apply R6, R7 + minor (Stage 1), Stage 2 round 3, then Stage 3 (fresh Opus), then Stage 4.
