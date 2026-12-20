# Local private AI stack

Open WebUI (http://127.0.0.1:8060) in front of LM Studio (1234) and two Splash servers, all on this laptop. Everything binds 127.0.0.1. Nothing leaves the machine, except web-search terms and the result pages fetched for them, and the sites the model opens in the stack's Chrome (live browser); both only in a chat where you switch them on.

    ./stack init       create .env (once; never overwritten)
    ./stack start      start LM Studio's server, load the embedding model, start Docling (127.0.0.1:8070), SearXNG (127.0.0.1:8888), a Chrome window with its own profile (DevTools 127.0.0.1:8063), the Playwright MCP browser server (127.0.0.1:8062) and Open WebUI
    ./stack stop       stop Open WebUI, Docling, SearXNG, Chrome, the browser server and the watcher (LM Studio and Splash are left alone)
    ./stack status     show what is up, plus any non-loopback listener
    ./stack purge      remove files from deleted chats now; `start` does it automatically; refuses while Open WebUI runs
    ./stack logs openwebui|docling|searxng|chrome|browser|watcher|purge

- Quit Bionic first; it fights LM Studio for the engine. `start` refuses while it runs.
- Start each Splash server yourself (Qwen4-35B-A3B on 8050 — or Flash-Next there instead, one at a time — and Bonsai on 8051; see splash's own run notes) with `--default-reasoning-effort low` and `--max-cache-disk 0` (no prompt cache on disk; never add `--persistent-cache`). A server that is down just leaves its model out of the picker.
- The first account created in the browser becomes the admin.
- After the first start, Open WebUI saves most settings in its database. Editing `.env` then changes only environment-only values, e.g. `OFFLINE_MODE`, `DATA_DIR`, `WEBUI_SECRET_KEY`, `CORS_ALLOW_ORIGIN`; change the rest in Admin -> Settings.
- If `status` shows openwebui `down` a few seconds after `start`, see `./stack logs openwebui` (likewise `./stack logs searxng` for searxng). Late start-up errors land there.
- `start` refuses, and `status` warns, if Open WebUI's saved settings send data off this laptop: an OpenAI-compatible chat connection, the embedding URL or (with Docling selected) the Docling URL (with Tika, the Tika URL) pointing elsewhere; a document-reading engine other than Docling or built-in (a saved Tika engine only warns: Tika no longer runs, see Documents); any reranking engine other than built-in; an embedding engine other than LM Studio. Web search is checked too: the engine must be SearXNG on 127.0.0.1 only, the page loader the built-in one, and no model, and no global model default, may have Web Search on by default; no account, and no global interface default, may have Web Search set to "Always"; fetching local addresses must stay off. Tool servers are checked too: loopback addresses only, no cookie forwarding, no pasted OpenAPI spec (use a spec URL), no duplicated JSON keys in the saved settings it reads, the browser server (port 8062) limited to the 20 safe tools, and no tool server switched on by default (per model, per account or globally); `TOOL_SERVER_CONNECTIONS` must not be set in `.env`. Other Admin settings (Ollama connections, image generation, audio, "tether" device tools, machine connections) are not checked; keep them off. Scheduled chats (automations) run with a model's default tools, which is covered only because default tool servers are refused. `start` and `purge` both refuse an existing `.env` without `SEARXNG_SECRET` or `DOCLING_API_KEY` and print the command that adds it.
- `start` also runs a watcher: every 60 s, if LM Studio is open but its server or the embedding model is gone (e.g. after an update), it puts them back. It doesn't open LM Studio when it's closed (it checks first) and never changes its settings.
- `openwebui/data/` holds your uploaded documents. Never commit it.
- Deleting a chat in Open WebUI keeps its files; the next `./stack start` (or `./stack purge`) removes files nothing uses any more — upload, extracted text and search index — and compacts the databases. Files in kept chats, Knowledge, channels, notes, folders or models are never touched. A file attached to a message you never sent is removed too. If one file can't be removed, `start` warns each time until it is fixed (see `./stack logs purge`). Deleting a single message keeps its files until the whole chat is deleted. After upgrading Open WebUI, cleanup pauses (start warns) until it is re-checked for the new version.

## Documents

Docling (127.0.0.1:8070, offline, Apple Vision OCR for Arabic and English) reads uploaded documents and gives every chunk its PDF page, pptx slide or xlsx sheet number, so citations point to it. It replaced Tika. `start` refuses without it, without `DOCLING_API_KEY` in `.env`, and without the Open WebUI patch below.

- Run the commands below from the repo folder (`cd ~/local-ai-stack` first).
- Install once (pinned: docling-serve 1.43.0, ocrmac 1.0.1, everything else per `docling/constraints.txt`):

      uv venv docling/.venv --python 3.12
      uv pip install --python docling/.venv/bin/python -c docling/constraints.txt docling-serve==1.43.0 ocrmac==1.0.1
      docling/.venv/bin/docling-tools models download -o docling/models layout tableformer

- Patch Open WebUI 0.13.5 once, so each page becomes its own chunk with a `page` number (dry run first; `-N` refuses to reverse a patch already applied; `start` checks the marker in both files):

      ( cd openwebui/.venv/lib/python3.12/site-packages && patch -N -F0 --dry-run -p1 < ../../../../docling-pages.patch && patch -N -F0 -p1 < ../../../../docling-pages.patch )

  After an Open WebUI upgrade, follow Upgrading Open WebUI below (`start` refuses until it is done).
- In Admin -> Documents: content extraction engine Docling, URL `http://127.0.0.1:8070`, API key copied with `grep '^DOCLING_API_KEY=' .env | cut -d= -f2 | pbcopy`, params `{"ocr_engine": "ocrmac", "ocr_lang": ["ar-SA", "en-US"]}` (Arabic first; OCR is used only for scanned pages — in digital PDFs, lines mixing Arabic and English can come out in the wrong order, a known Docling bug), hybrid search on, reranking model `BAAI/bge-reranker-v2-m3`, Full Text Threshold (Characters) `0`, Top K `40`, Top K Reranker `40`.
- In Admin -> Settings -> Models -> Qwen4 -> Features, switch on **Preload files**, so every question searches the attached files and citations get page numbers (Open WebUI keeps these in its database, so `.env` alone does not change them).
- Download the reranker first (~2.3 GB), because Open WebUI runs offline: `openwebui/.venv/bin/hf download BAAI/bge-reranker-v2-m3`.
- Keep `RAG_RERANKING_MODEL_TRUST_REMOTE_CODE=False` in `.env`, so no code from the model is run.
- Existing documents keep their old (Tika) text and no page numbers. Re-index Knowledge with Admin -> Documents -> reindex (Open WebUI 0.13.5 `POST /api/v1/knowledge/reindex`), only after `./stack status` shows docling up; otherwise it silently keeps the stored Tika text. Files uploaded to a chat only: upload them again.
- Files uploaded before 2026-12-19 keep pageless pieces where a paragraph crosses a page break; upload them again (or reindex Knowledge, see above) to get the pages.
- Speaker notes are indexed (not those of hidden slides: Docling marks the whole hidden slide invisible); reviewer comments are not.
- Old formats `.doc`, `.xls`, `.ppt` are not supported: re-save them as `.docx`, `.xlsx`, `.pptx`.
- `./stack start` waits up to 90 s for Docling (it loads in about 40 s); if it says still starting, uploads work once `./stack status` shows docling up.
- If the saved engine is still Tika, `start` and `status` print a warning (Tika no longer runs); switch it in Admin -> Documents.
- Known limits: the spreadsheet preview always opens the first sheet (the citation and the answer still name the right one); every answer lists all attached files under Sources; hidden sheets are never indexed, so the model cannot see which sheet was hidden and may guess wrong.

## Web search

SearXNG (127.0.0.1:8888) is Open WebUI's search backend. It asks only DuckDuckGo and Brave; Open WebUI then fetches the result pages. `start` refuses without it.

- Run the install and secret commands below from the repo folder (`cd ~/local-ai-stack` first).
- Install once:

      git clone https://github.com/searxng/searxng searxng/src
      git -C searxng/src checkout 24d2ed53d4df3d2693700beae5c2db3a610e67e3
      git -C searxng/src apply ../safari-impersonate.patch
      uv venv --python 3.12 --seed searxng/.venv
      searxng/.venv/bin/pip install -U pip setuptools wheel pyyaml msgspec typing-extensions pybind11
      (cd searxng/src && ../.venv/bin/pip install --use-pep517 --no-build-isolation -e .)

- The patch sets SearXNG's `DEFAULT_IMPERSONATE` to `safari17_0`: curl_cffi's current-Chrome connection style stalls on every connection on this Mac, the Safari 17 style works (tested 2026-12-14).
- An `.env` made before web search existed needs the secret added: `printf '\nSEARXNG_SECRET=%s\n' "$(openssl rand -hex 32)" >> .env`
- In Admin -> Settings -> Web Search: on, engine `searxng`, query URL `http://127.0.0.1:8888/search?q=<query>`, confirmation on with the pop-up text "Search terms leave this laptop. Any sensitive files in this chat? If yes, cancel and research in a new chat."
- Keep Default Features -> Web Search unticked on every model, and Settings -> Interface -> Web Search on Default. `start` refuses otherwise.
- If `start` refuses because a model has Web Search on by default but its Web Search capability is off: switch the capability on, untick Default Features -> Web Search, then switch it off again.
- Never use web search in a chat with sensitive files: the search terms leave this laptop.
- `logs/searxng.log` can hold search URLs from engine errors. It stays on this laptop; delete it if you want.
- After upgrading Open WebUI, re-check the web-search settings keys (`./stack status` only knows the 0.13.5 names).
- SearXNG is pinned to that commit (also noted above `SEARXNG_SECRET` in `env.example`). To update: undo the patch (`git -C searxng/src apply -R ../safari-impersonate.patch`), check out a newer commit, re-apply the patch; if it no longer applies, set `DEFAULT_IMPERSONATE` in `searx/network/client.py` to `"safari17_0"` by hand and regenerate the patch (`git -C searxng/src diff > searxng/safari-impersonate.patch`), re-run the live startup-network check, then bump the pin here and in `env.example`'s comment.

## Live browser

`start` keeps a visible Google Chrome open (its own profile in `browser/profile`, DevTools on 127.0.0.1:8063) and runs Playwright MCP 0.0.87 (127.0.0.1:8062), which drives that window for Open WebUI chats. `start` refuses without Node, Chrome and the install below.

- Install once, from the repo folder: `cd ~/local-ai-stack && npm install --prefix browser` (uses the pinned `browser/package.json`; commit the generated `browser/package-lock.json`).
- `start` opens a Chrome window with its own profile, separate from your everyday Chrome. Log in there only to sites the model may use as you. Click "I'm human" checks yourself.
- In Admin -> Settings -> Integrations -> External Tool Servers -> Add Connection (not Admin -> Settings -> Connections, which is for models): add a connection of type MCP (the type switch at the top; OpenAPI won't work), URL `http://127.0.0.1:8062/mcp`, auth none (MCP connections have no cookie option; for OpenAPI servers leave cookie forwarding off), and a function filter list of exactly these 20 tools:

      browser_click, browser_close, browser_console_messages, browser_drag, browser_emulate_media, browser_fill_form, browser_find, browser_handle_dialog, browser_hover, browser_navigate, browser_navigate_back, browser_network_requests, browser_press_key, browser_resize, browser_select_option, browser_snapshot, browser_tabs, browser_take_screenshot, browser_type, browser_wait_for

- Reload the Open WebUI page after adding it, or the tool won't show in chats. Then switch the browser on per chat, in + / Integrations. Don't use it in chats with sensitive files. Don't set the browser as a default tool for any model; `start` refuses that.
- The tool list is not a hard boundary: `browser_navigate` accepts `javascript:` URLs, and pages may register their own tools (WebMCP) whose names can pass the list.
- `browser/out` keeps screenshots and snapshots of visited (possibly logged-in) pages. Delete its contents when you are done; purge doesn't.
- If Chrome relaunches itself (an update) or you quit it with Cmd+Q, run `./stack stop` (kill the stray Chrome if `start` shows the 8063 kill hint) and `./stack start` to get the window back.

## Upgrading Open WebUI

`start` refuses (and `status` warns) while the installed Open WebUI is not the version in `OW_VERSION` (`stack`), because the patch, `purge.py` and the settings checks are written for that version.

1. `./stack stop`.
2. Upgrade Open WebUI in `openwebui/.venv`.
3. Check the Docling page patch still fits exactly: `( cd openwebui/.venv/lib/python3.12/site-packages && patch -N -F0 --dry-run -p1 < ../../../../docling-pages.patch )`. If it fails, re-make `openwebui/docling-pages.patch` against the new code; otherwise apply it (the command in Documents).
4. Re-check `purge.py`'s keep-rule and the web-search keys in `db_offbox` (`stack`) against the new version.
5. Set `OW_VERSION` in `stack` and `OPENWEBUI_VERSION` in `purge.py` to the new version together, and run `bash tests/test_stack.sh` and `openwebui/.venv/bin/python -I tests/test_purge.py`.
