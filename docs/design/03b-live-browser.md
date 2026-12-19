# Module 3b — Live browser: Playwright MCP + real Google Chrome

Status: design, 2026-12-14 (owner decisions in this session; builder check done, O1-B chosen after a test).

## Purpose (owner, 2026-12-14)
Simple fetchers (`curl`, SearXNG's page loader) are stopped by sites' bot checks; a real browser window gets
through. The owner used LM Studio's Browser MCP plugin for this. Module 3b gives Open WebUI the same ability:
the model can open sites, click, type and read pages in a **real Google Chrome window**, only in chats where the
owner switches it on.

## Owner decisions (2026-12-14)
- **Approach A:** Playwright MCP (Microsoft, npm `@playwright/mcp`) driving the installed Google Chrome, visible
  window, managed by `./stack`. Rejected: Browser MCP + bridge (extension, manual connect, second moving part);
  headless browser (blocked like `curl`).
- **Profile O1-A:** a **separate Chrome profile** kept in the stack folder. The owner may log in once, in that
  window, to sites the model should reach as them; only those sites are reachable. The everyday Chrome profile
  is not used (it would need Playwright's extension + per-connection approval and expose every login).
- **No stealth add-ons:** the browser stays an honest real Chrome; when a site still shows an "I'm human" check,
  the owner clicks it in the visible window.
- **Pinned version**, **per-chat on/off**, loopback only.

## Spike result (2026-12-14, scratchpad, removed)
`@playwright/mcp@0.0.87` with `--host 127.0.0.1 --port 8931 --browser chrome --user-data-dir <dir>
--output-dir <dir>` on Chrome 158: listened on 127.0.0.1 only, MCP streamable HTTP at `/mcp`, 25 tools, opened
a visible Chrome window, no extension or approval needed. A Cloudflare-checked test page returned 403 to `curl`
and "You bypassed the Cloudflare challenge" in the browser. LM Studio's Browser MCP plugin was unaffected.

## Window decision (owner O1-B, 2026-12-14) — tested
Tested both: (A) Playwright launching Chrome itself opens it on the first tool call and **closes it when each
MCP session ends** — Open WebUI opens one session per reply (`utils/middleware.py:2736-2860`), so tabs/pages are
lost between messages; (B) a Chrome started by `./stack` with a DevTools port, which Playwright MCP attaches to with
`--cdp-endpoint`: the window and tabs **persist across sessions**, the owner can log in or click checks any time,
and the Cloudflare test page passed. Owner chose **B**.

## Design
- **Install:** `npm install --prefix ~/local-ai-stack/browser @playwright/mcp@0.0.87` (pinned; `browser/package.json`
  + `package-lock.json` tracked, `browser/node_modules/` git-ignored). Uses the installed Google Chrome (no
  Playwright browser download). Node from Homebrew (`/opt/homebrew/bin/node`, v26 tested); `NODE_BIN` and
  `CHROME_BIN` overridable like `TIKA_BIN` (tests fake them; `CLEAN_ENV`'s PATH has no node).
- **Two `stack` services:**
  - `chrome`: `CHROME_BIN --user-data-dir=browser/profile --remote-debugging-address=127.0.0.1
    --remote-debugging-port=8063 --no-first-run --no-default-browser-check about:blank` — a visible window that
    stays open; `status` probes `http://127.0.0.1:8063/json/version`; `stop` must leave no Chrome holding the
    profile (child processes included) so the next start doesn't hit the profile lock.
  - `browser`: `NODE_BIN browser/node_modules/@playwright/mcp/cli.js --host 127.0.0.1 --port 8062
    --cdp-endpoint http://127.0.0.1:8063 --output-dir browser/out --image-responses omit`, started with
    **cwd `browser/out`** (Playwright MCP's file access is limited to its cwd, so it never sees `.env` or
    `openwebui/data`); `status` probes `/mcp` with `curl` (any HTTP answer = up).
  - Both: `pid_live` matches their command lines; `start` requires the install (`node`, the package, Chrome) and
    refuses busy/wildcard 8062/8063; both ports join the loopback-listener checks; `logs chrome|browser`.
  - Ports 8062/8063: free in the owner's ports registry and `lsof`; the registry row gets updated.
  - `browser/profile/` (cookies, logins) and `browser/out/` (page snapshots) git-ignored, mode 700.
- **Open WebUI connection** (Admin → Settings → External Tools, set by the owner, recorded in README): type MCP,
  URL `http://127.0.0.1:8062/mcp`, auth none, `forward_cookies` off, and an **enumerated allow-list** in
  `config.function_name_filter_list` (`utils/tools.py:282-292`; `is_string_allowed` matches by `endswith`,
  `utils/misc.py:79-122`) of the **20 safe tools** — every 0.0.87 tool except `browser_run_code_unsafe` (arbitrary
  JavaScript in the server process, "RCE-equivalent"), `browser_evaluate` (script in the page),
  `browser_file_upload` and `browser_drop` (send local files to a site), `browser_network_request` (returns
  headers incl. cookies). An allow-list fails closed: a tool added by a future version is not offered.
- **Privacy check (`db_offbox`)** extends to `tool_server.connections` (a JSON list in `config`): every connection
  URL must be `http://127.0.0.1:<port>/…`; `forward_cookies` must be false; the connection to port 8062 must have an
  allow-list whose every entry is one of the 20 safe names (and not empty). **No tool server may be on by default:**
  no `model.meta.toolIds` and no `models.default_metadata.toolIds` entry like `server:mcp:%` / `server:%`
  (`routers/models.py:930`, `utils/models.py:369-382`). Access stays admin-only (empty `access_grants`).
- **Per chat:** the owner turns the browser tool on in the chat's tools menu (+ / Integrations), like web search.
  Same usage rule: **no browser in chats with sensitive files**.
- **Test model:** the model that worked with web search on 2026-12-14 (native tool calls); screenshots are not
  sent to the model (`--image-responses omit`).

## What leaves the laptop
Everything a normal browser sends: the sites the model chooses, the URLs (which can contain chat text), anything
the model types into a site, and the cookies of sites the owner logged into in that profile. This is a bigger
opening than search; the protection is per-chat activation, the usage rule, the tool allow-list and the separate
profile. Locally, Chrome's DevTools port (127.0.0.1:8063) gives any program running as the owner full
control of that browser and its logged-in sites — the same trust level as the owner's account itself.
The model can also open local addresses in that browser (Open WebUI 8060, LM Studio 1234, DevTools 8063);
`file://` is blocked by default. Playwright's origin lists are "not a security boundary", so none is relied on.
The 20-tool allow-list narrows what the model is offered but is not a hard boundary: `browser_navigate` accepts
`javascript:` URLs, and pages can register their own tools (WebMCP). No route to local files was found (Stage 3).

## Anti-goals
No stealth or anti-detection add-ons; no use of the everyday Chrome profile; no change to Open WebUI code;
nothing listens beyond 127.0.0.1; no `@latest`.

## Left to the builder
Exact SQL/JSON handling for `tool_server.connections` and default `toolIds`; how `stop` makes sure Chrome's
children are gone; how long the model waits on a page while the owner clicks a check; README wording.

## Done when (test gate)
1. `tests/test_stack.sh` and `tests/test_purge.py` pass, with tests for every new check.
2. `./stack status` shows chrome (8063) and browser (8062) up on 127.0.0.1 only; nothing new listens elsewhere.
3. Open WebUI: tool server added with the allow-list; a chat with the browser tool off never calls it (server log /
   capture shows nothing); a chat with it on opens a bot-checked page in the visible window and answers from it;
   the five excluded tools are not offered to the model; tabs survive between two messages of the same chat.
4. Settings survive `./stack stop && ./stack start`; the profile keeps a login across restarts.
