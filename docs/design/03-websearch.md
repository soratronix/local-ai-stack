# Module 3 — Web search: SearXNG

## Purpose
Let the owner search the web from a chat when they choose to. Search terms leave the laptop (sent to
public search engines through SearXNG) — accepted by the owner, but only per chat.

## Decisions
- **Install**: git clone of `searxng/searxng` into `~/local-ai-stack/searxng/src`, uv venv
  `~/local-ai-stack/searxng/.venv` (Python 3.12), installed per docs.searxng.org
  (`pip install --use-pep517 --no-build-isolation -e .` after its listed build deps).
  Run: `SEARXNG_SETTINGS_PATH=~/local-ai-stack/searxng/settings.yml python -m searx.webapp`.
- **settings.yml** — minimal, not a template copy: `use_default_settings: true`,
  `server.limiter: false` (loopback only, avoids needing valkey), `search.formats: [html, json]`
  (Open WebUI needs JSON). Secret, bind address and port come from the environment exported by
  `stack`: `SEARXNG_SECRET` (from `.env`), `SEARXNG_BIND_ADDRESS=127.0.0.1`, `SEARXNG_PORT=8888`
  (builder confirms these env names in SearXNG's settings docs).
- **Open WebUI** (set in **Admin → Web Search** per the Module 1 rule, recorded in `.env`):
  engine `searxng`, query URL `http://127.0.0.1:8888/search?q=<query>`.
  Enabling web search makes the feature **available**; it stays **off per chat** — the owner
  toggles it on with the chat's web-search button. Condition: in every model's settings,
  **Default Features → Web Search stays unchecked**; otherwise the model's `search_web` / `fetch_url`
  tools are active in every chat. Note `fetch_url` lets the model request any URL, so chat content
  could appear in a URL — the "no web search in sensitive chats" rule is the protection.
- **What leaves the laptop** (owner decision, 2026-11-27):
  - Search terms: the model writes them from the chat. Protection is a **usage rule**, not code —
    the owner does not turn on web search in a chat that contains sensitive files; research happens
    in a separate chat. No custom guard is built.
  - Result pages: **full pages are fetched** (`BYPASS_WEB_SEARCH_WEB_LOADER` stays `False`) for better
    answers; no document content is sent to those sites.
- **Pinning**: record the git commit used in `.env` comment; updating SearXNG is a manual `git pull`.
- `stack` gains a `searxng` entry; health probe `GET /healthz` (or `/` if absent) on 8888.

## Done when (test gate)
1. `./stack status` shows SearXNG up on 127.0.0.1:8888 only.
2. `curl '127.0.0.1:8888/search?q=test&format=json'` returns JSON with results.
3. Every model has Default Features → Web Search unchecked. New chat: web search is off by default; turning it on and asking a current-events question gives
   an answer with web citations; a chat without it turned on makes no SearXNG request (check its log).
4. Settings survive `./stack stop && ./stack start`.

## Revisions approved by owner (2026-12-13) — these override the lines above where they differ
Checked against the installed open-webui 0.13.5 and SearXNG docs (context7, `/searxng/searxng`).

**Facts found**
- Web search settings live in `webui.db` (`config` table, keys `web.search.*`, `web.loader.*`), like
  the Module 2 `rag.*` keys; the DB value wins over `.env`. The owner sets them in Admin → Web Search;
  `env.example` carries the same values (`ENABLE_WEB_SEARCH=True`, `WEB_SEARCH_ENGINE=searxng`,
  `SEARXNG_QUERY_URL=http://127.0.0.1:8888/search?q=<query>`, `ENABLE_WEB_SEARCH_CONFIRMATION=True`,
  `WEB_SEARCH_CONFIRMATION_CONTENT=…`) so a fresh `DATA_DIR` starts right.
- The built-in `search_web` / `fetch_url` tools are added only when web search is on globally, the
  model has the `web_search` capability, **and the chat's web-search toggle is on**
  (`utils/tools.py:875-882`). A model's `meta.defaultFeatureIds` containing `web_search` turns that
  toggle on in every new chat. So "off per chat" holds unless a model has that default.
- `fetch_url`/the loader refuse loopback and private addresses unless `ENABLE_LOCAL_WEB_FETCH`
  (alias `ENABLE_RAG_LOCAL_WEB_FETCH`) is true (default false).
- SearXNG env names confirmed: `SEARXNG_SECRET` (server.secret_key), `SEARXNG_BIND_ADDRESS`,
  `SEARXNG_PORT` (apply when run as `python -m searx.webapp`), `SEARXNG_SETTINGS_PATH`.
  Health endpoint `GET /healthz` returns `OK`.

**Owner decisions (2026-12-13)**
- **O1-A — reminder pop-up on.** `web.search.confirmation.enable` = true with this text (Claude's proposal, owner may edit):
  *"Search terms leave this laptop. Any sensitive files in this chat? If yes, cancel and research in a
  new chat."* Open WebUI shows it when the web-search toggle is switched on in a chat.
- **O2-A — stricter privacy check.** `db_offbox` (so `start` refuses and `status` warns, as for the
  Module 2 keys) also flags:
  1. `web.search.engine` other than empty or `searxng` (other engines are outside services);
  2. `web.search.searxng_query_url` not `http://127.0.0.1:<port>/…` while the engine is `searxng`;
  3. `web.loader.engine` other than empty or `safe_web` (playwright, firecrawl, tavily, exa,
     external, microsoft_web_iq either send URLs to an outside service or need an extra install);
  4. any model whose `meta.defaultFeatureIds` contains `web_search` (row shown as the model id only).
  5. (added in planning, same intent) any account whose `user.settings` has `ui.webSearch` = `always`
     (Settings → Interface → Web Search "Always" turns the toggle on in every chat; 0.13.5 frontend).
  6. (Stage 2, same intent) the global defaults: `models.default_metadata` with `web_search` in
     `defaultFeatureIds`, and `ui.default_interface_settings` with `webSearch` = `always`; `check_env`
     refuses a non-empty `DEFAULT_MODEL_METADATA` / `DEFAULT_INTERFACE_SETTINGS` (they seed those keys).
  `check_env` mirrors 1–3 for the `.env` keys (`WEB_SEARCH_ENGINE`, `SEARXNG_QUERY_URL`,
  `WEB_LOADER_ENGINE`), refuses `ENABLE_LOCAL_WEB_FETCH`/`ENABLE_RAG_LOCAL_WEB_FETCH` = true, and
  checks `SEARXNG_SECRET` the same way as `WEBUI_SECRET_KEY` (64 hex chars).
- README's "web search is not checked; keep it off" line is replaced by what is checked now.

**Approaches considered**
- **Native venv from a git clone (chosen, unchanged from the approved design):** matches Tika and
  Open WebUI (native, `stack`-managed, loopback). SearXNG has no Homebrew formula and no official
  PyPI release, so the clone is the supported source install.
- Docker image: rejected — owner's Approach B keeps Docker for the sandbox only.
- A public SearXNG instance: rejected — sends queries to a third party's server and breaks the
  loopback rule.

**Build details (builder's calls unless marked)**
- Layout: `searxng/settings.yml` (tracked, no secrets); `searxng/src/` (clone) and `searxng/.venv/`
  are git-ignored. Commit pin recorded in `handoff.md` and as a comment in `env.example` (not in `.env`,
  which Claude never reads or edits).
- `settings.yml` minimal: `use_default_settings: {engines: {keep_only: [duckduckgo, brave]}}` plus `engines: [{name: brave, disabled: false}]`, `general.debug: false`,
  `server.limiter: false`, `server.public_instance: false`, `server.image_proxy: false`,
  `search.formats: [html, json]`. No `secret_key`, bind address or port in the file.
- `stack` service `searxng`: launched via `spawn` with `SEARXNG_SETTINGS_PATH`, `SEARXNG_SECRET`
  (the child shell sources `.env` itself and exports only this key — it never enters `stack`'s variables), `SEARXNG_BIND_ADDRESS=127.0.0.1`, `SEARXNG_PORT=8888`;
  command `searxng/.venv/bin/python -m searx.webapp`; `pid_live` matches that command line; `start`
  requires the install and a free 8888 (refuses a wildcard listener like Tika); `status` row probes
  `/healthz`; 8888 joins the loopback-listener checks; `logs searxng`; `stop` covers it via its pid file.
- `SEARXNG_SECRET` for an existing `.env`: the owner runs one printed command that appends a random
  value without displaying it; `init` fills it for a new `.env` like the other `__SECRET__` placeholders.
- SearXNG is started whenever `start` runs (no on/off switch). Stage 3 (2026-12-14) found that some default
  engines make network calls at startup in their `init()` (e.g. `radio browser` DNS lookups), so `settings.yml`
  keeps only DuckDuckGo and Brave, with Brave switched on (owner decisions 2026-12-14: fewer companies
  receive search terms; Startpage is inactive upstream and Wikipedia needs a contact address, so both were dropped) and the gate checks SearXNG is idle on the network until a search;
  search terms then leave only from a chat with web search switched on. Run as `python -P -m searx.webapp`
  (`-P`: STACK_HOME not on `sys.path`).
  `settings.yml` sets `plugins: {}`: the default `tracker_url_remover` plugin downloads ClearURLs rules at
  startup even when inactive (Stage 3, 2026-12-14); Open WebUI's JSON queries need no plugins.
- Builder-check notes (2026-12-13, Claude's calls): model rows get their own warning text
  ("model <id> has Web Search on by default — untick it in the model's settings") and must not break
  the `KEY VALUE` split on ids with spaces; `json_each`/`json_extract` work in macOS `/usr/bin/sqlite3`
  (verified); install is manual README steps, not a `stack` subcommand; gate 3 uses SearXNG's `/stats` counts (the access log is silent with `debug: false`).

**Anti-goals**: no custom guard on search terms (owner decision 2026-11-27); no change to Open WebUI
code; nothing new listens beyond 127.0.0.1.

**Done when (test gate, replaces the list above)**
1. `tests/test_stack.sh` and `tests/test_purge.py` pass, with new tests for every check above.
2. `./stack status` shows SearXNG up on 127.0.0.1:8888 only; `curl '127.0.0.1:8888/search?q=test&format=json'`
   returns JSON results.
3. Every model has Default Features → Web Search unchecked; a new chat has web search off; switching it
   on shows the reminder pop-up; a current-events question then answers with web citations; a chat
   with it off makes no SearXNG request (request-level signal: SearXNG's `/stats` query counts, proven by a
   toggle-ON positive control; no fallback to chat appearance). SearXNG makes no network connection or engine
   DNS lookup between start and the first search (continuous capture, positive-controlled).
4. Settings survive `./stack stop && ./stack start`.
