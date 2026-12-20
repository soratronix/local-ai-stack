# Handoff — Local Private AI Stack

Last updated: 2026-12-20 (Module 2d.1 built + live-gated, committed `49d8892` on `main`; public copy has 1-3b + 2d).

## What this is
A private, local-only AI workspace for analysing **sensitive** pptx / xlsx / pdf files: Open WebUI
(native, no Docker) in front of LM Studio + splash, with document reading (Docling), web search
(SearXNG, off by default per chat), and a sandbox (Open Terminal, the only Docker part) for Excel
calculations and docx/pptx/pdf generation. Meant to replace Bionic for this work.

## Where things are
- Design (approved by owner): `docs/design/00-index.md` (index) → `01-core.md`, `02-documents.md`,
  `03-websearch.md`, `04-sandbox.md`
- Plan for Module 1 (core): `docs/superpowers/plans/2026-11-27-module1-core.md`
- Module 1 built: `stack` (init/start/stop/status/logs), `env.example`, `README.md`,
  `tests/test_stack.sh` + `tests/fakes/` (31 tests, all pass: `/bin/bash tests/test_stack.sh`, ~60 s).
- Installed: `openwebui/.venv` (open-webui 0.13.5, Python 3.12.13); `.env` (600), folder 700.
- Git repo on `main` (no remote). `.gitignore` keeps `.env`, `openwebui/.venv|data`, `logs/`, `run/` out.

## Owner decisions so far
- Approach B: everything native except Open Terminal in Docker.
- Dropped from the original 2GuysTek task: Ollama, `mxbai-embed-large`, Qdrant, Infinity
  (built-in Chroma + built-in reranker instead). Embeddings reuse LM Studio's `nomic-embed`.
- Web search: kept, off by default; usage rule "no web search in chats with sensitive files"; full
  result pages fetched.
- Loopback only, sandbox has no internet, single-user sandbox, Open WebUI telemetry/updates off.

## Pipeline status (owner's dev pipeline, Module 1)
- Stages 1–7 done. Plan reviews: Stage 2/3 + Codex (several rounds after the port change), Stage 3 PASS.
- Stage 4: 3 Sonnet tasks, TDD, each task-reviewed clean. Stage 5: ponytail-review (3 trims) + Opus
  correctness pass — found a real hole (multi-line `OPENAI_API_BASE_URLS` in `.env` let an
  `https://api.openai.com` entry past the check); fixed + tests, re-reviewed. Gate: 31/31 PASS.
- Stage 6: commit `124ce8a`. This handoff update is not committed yet.
- Real gate passed: loopback-only listeners, `/health` OK, embedding loaded without TTL, no HF/Traceback.

## Module 1 owner step — superseded
Account, chats and splash were done by the owner. The remaining Module 1 checks (upload keeps chat +
embedding loaded; settings survive `stop && start`) are folded into the Module 2 owner gate below.

## Changes after the build (2026-11-29)
- splash: `--max-cache-disk 0` instead of `--persistent-cache` in both RUN.md commands (no prompt
  cache on disk, for all splash use); README says so; old 1.1 GB cache deleted.
- LM Studio: File Logging Mode set to OFF by owner; old server logs (prompts + document chunks) deleted.
  Recommended: also turn on "Redact Content" (in-app Developer log still shows content).
- LM Studio restarts (e.g. auto-updates) unload the pinned embedding model → re-run `./stack start`
  (`status` shows `embedding missing`). Owner hasn't chosen yet among: README note / auto-update off /
  LM Studio JIT setting / auto re-pin job.

## Module 2 — Documents (2026-12-02)
- Design `docs/design/02-documents.md` (incl. approved revisions), plan
  `docs/superpowers/plans/2026-12-02-module2-documents.md`. Reviews: Stage 2 ×3, Stage 3 ×2 (caught the
  WAL bug), Codex plan review, per-task reviews, ponytail-review, Opus final review (+1 fix wave).
- Installed: `brew install tika` (4.2.0 + openjdk 27); reranker `BAAI/bge-reranker-v2-m3` (2.27 GB) in
  `~/.cache/huggingface/hub` via the venv's `hf download`.
- `stack`: Tika managed on 127.0.0.1:9998 (`spawn`, `run/tika.pid`, `logs/tika.log`, `logs tika`);
  per-service live-PID rule (fixes the Module 1 carry-over); both ports checked before any spawn.
- Privacy: `db_offbox` reads `openwebui/data/webui.db` read-only (WAL fallback to `immutable=1` only when
  no WAL content) — `start` refuses / `status` warns on off-laptop chat (OpenAI-compatible), embedding or
  Tika URLs and on non-local extraction / reranking / embedding engines. `check_env` adds: TIKA_SERVER_URL
  loopback, `RAG_RERANKING_MODEL_TRUST_REMOTE_CODE=False`, engine allowlist, DATA_DIR required,
  DATABASE_URL/DATABASE_TYPE refused. Not checked (README says keep off): Ollama, tool servers, web
  search, image gen, audio.
- Owner `.env`: the six new keys appended (mode 600 kept).
- Tests: 48/48 (`/bin/bash tests/test_stack.sh`).
- Live gate done: `status` all up/no WARNING; Tika on 127.0.0.1:9998 only; pptx/xlsx/pdf markers
  extracted via `/tika` and `/tika/json/md`; `stop` frees 9998 and leaves no child JVMs.
- Facts: reranker device = MPS (torch probe; Open WebUI doesn't log it). Chroma telemetry is hard-set off
  (`retrieval/vector/dbs/chroma.py:40`). Owner-free synthetic samples (pptx slide 2, xlsx sheet "Notes", pdf page 2 hold the markers).

## Module 2 owner gate — passed 2026-12-13
- Documents settings saved (Tika, `http://127.0.0.1:9998`, v4, hybrid on, `BAAI/bge-reranker-v2-m3`);
  survive `./stack stop && ./stack start` (checked read-only in `webui.db`); `status` no WARNING.
- Flash-Next answered all 3 sample questions right with citations (18 degrees, pier 12, drawer C).
- Reranker proven with a synthetic long text (62 248 chars, owner-free; marker: lighthouse
  generator, every 9 days, 40 litres): log shows "Starting hybrid search", no "No valid scores found", no HF
  errors; answer right; source scores 0.918 then 0.0 (cross-encoder pattern). Files under
  `rag.full_context_char_threshold` (50 000 chars) skip retrieval and go to the model whole.
- LM Studio Redact Content on (`logSensitiveData: false`), owner 2026-12-13.
- For 2b planning: Open WebUI 0.13.5 also has a `chat_message` table with a `files` JSON column — the
  keep-rule must count it (design lists `message`, not `chat_message`).

## Module 2c — LM Studio watcher (built 2026-12-13)
- `stack`: `lms_ensure` (start's LM Studio block, wait measured per call, `|| die` on lms calls, prints
  "LM Studio server started" / "embedding model loaded"); hidden `./stack _watch` loop (every
  `STACK_WATCH_SECS`=60 s; acts only if `pgrep -x "LM Studio"` and not Bionic; logs timestamped lines to
  `logs/watcher.log`, nothing on idle ticks); third managed service (`run/watcher.pid`, `status` row,
  `logs watcher`, stopped by `stop`). README updated.
- Tests 56/56 (8 new). Reviews: Opus task review approved (6 Minor parked, see
  `.superpowers/sdd/2026-12-04-module2c-watcher/progress.md`); ponytail pass. No git (owner).
- Live gate: `lms unload` of the embedding model → back after 47 s with one log line; `stop` leaves no
  watcher and doesn't touch LM Studio.
- Known minors: a non-numeric `STACK_WATCH_SECS` makes the loop spin (test-only override); a lasting
  failure (e.g. LM Studio on 0.0.0.0) logs one line per minute.

## Module 2b — Automatic file cleanup (built 2026-12-13)
- New: `purge.py` (Open WebUI's own Files/Storage/Chroma calls, run with the venv Python in the clean env),
  `unused-files.sql` (the keep-rule: live chat/knowledge/channel links, pending Knowledge uploads, or the id
  in any of 47 text columns across 20 tables; `feedback` deliberately not scanned — owner), `tests/test_purge.py`
  (25 tests, real 0.13.5 schema + Chroma in temp dirs), `tests/fakes/python`.
- `stack`: `start` runs the purge before launching Open WebUI (never blocks: WARNING + continue);
  `./stack purge` (refuses while Open WebUI or anything else is on 8060); `status` note
  `note: N unused files (X MB) will be removed at the next ./stack start`; `logs purge`; `start`/`purge`
  under a macOS `lockf` kernel lock; shared `CLEAN_ENV`, `db_ro`. 72 stack tests.
- Guarantees: filenames never logged (ids only); deleted text gone from disk (Chroma FTS `optimize` +
  VACUUM then checkpoint, `temp_store=MEMORY`, compaction on every start — owner); refuses unless
  Open WebUI is exactly 0.13.5, Chroma embedded, local storage, `DATABASE_URL` = our webui.db; 120 s alarm.
- Reviews: Stage 2 ×7, Stage 3 ×4 (3 fails fixed), Codex ×3, Opus task reviews ×2 (1 fix round each),
  ponytail "lean already". Ledger: `.superpowers/sdd/2026-12-13-module2b-file-cleanup/progress.md`.
- Live gate 2026-12-13 (owner-approved): removed 6 unused files (7.3 MB) + 6 indexes + 2 dangling links +
  6 vector dirs in ~1 s; 0 filename hits in purge.log; DBs 11.2→8.0 MB and 75→48 MB; kept chat still
  answers (owner); second start silent.
- **Owner: delete the backup when happy:** `rm -rf ~/local-ai-stack-backup-2026-12-13` (130 MB, full copy
  of `openwebui/data`, Time Machine/Spotlight excluded).
- **After upgrading Open WebUI:** cleanup pauses (start warns) until the keep-rule is re-verified for the
  new schema and `OPENWEBUI_VERSION` in `purge.py` is bumped.
- Deferred minors: see the ledger (missing-venv message, SQL-wrap coupling, fail-safe test gaps).

## Module 2d — Docling replaces Tika, page numbers in citations — built + live-gated 2026-12-19, commit `bd3878a`
- Design `docs/design/02d-docling-page-citations.md` (spike results, OCR tests, decisions O8–O29); plan + all review
  rounds `docs/superpowers/plans/2026-12-16-module2d-docling.md` (Tasks 0–5).
- `./stack` runs docling-serve 1.43.0 (`docling/.venv`, pins `docling/constraints.txt`, models `docling/models`) on
  127.0.0.1:8070: API key `DOCLING_API_KEY` in `.env`, cwd `docling/` (never reads the repo `.env`), offline, callbacks
  off, `docling/scratch` wiped on start/stop. Tika is gone (port 9998 freed); `start`/`status` warn if the DB still says Tika.
- Open WebUI patch `openwebui/docling-pages.patch` (re-apply after any Open WebUI upgrade, README → Documents; `start`
  refuses without it): `docling_pages()` takes pages from Docling's JSON (fixes Docling's slide/sheet page-break shift),
  speaker notes on their slide, hidden sheets/slides skipped, `Sheet: <name>` prefix, paragraphs that cross a page
  break split by `charspan` (Task 5); `can_merge_chunks` never merges across pages.
- Owner settings (UI; DB overrides `.env`): Documents → engine Docling, URL, key, params
  `{"ocr_engine":"ocrmac","ocr_lang":["ar-SA","en-US"]}` (Apple Vision OCR, Arabic first; no force_ocr — O22-B),
  Full Text Threshold 0, Top K 40, Top K Reranker 40 (O26-A); Models → Qwen4 → Features → **Preload files** on.
  Without the threshold 0 and Preload files, Open WebUI 0.13.5 drops the page from every citation.
- Live gate (owner, 2026-12-17/19): PDF and pptx citations open the right page/slide (incl. Arabic); xlsx citations
  name the right sheet but the preview always opens sheet 1 (viewer limit, accepted O27-A); hidden sheet contents
  never reach the model; plain-text long PDF: lighthouse needle cited on page 11 (right). Docling made 0 off-machine
  connections (lsof watch, ~12 h total); scratch empty; no file names in `logs/docling.log`; nothing in caches.
- Known limits: mixed Arabic/English lines in digital PDFs can come out reordered ("Nokia" → "aikoN"; Docling bug,
  repro posted on docling#3462, O23-A); a paragraph hyphenated across a page break stays without a page; Docling's
  slide page-break bug is docling-core#705 (fix PR #708 pending; our patch does not depend on it).
- Tests: 105 stack, 27 page (`docling/.venv/bin/python -I tests/test_docling_pages.py`, recorded fixtures from
  `tests/fixtures/docling/make_fixtures.py`), 25 purge.
- Next (then): 2d.1, done 2026-12-20 (see Module 2d.1); then Module 4 (sandbox).
  Owner may `brew uninstall tika`. Republish the public copy only on the owner's word.

## Module 2d.1 — Docling hardening — built + live-gated 2026-12-20, commit `49d8892`
- Design `docs/design/02d1-docling-hardening.md` (Fable-reviewed, owner O34-A); plan + review rounds
  `docs/superpowers/plans/2026-12-19-module2d1-docling-hardening.md`.
- `start`/`status` warn (never refuse) unless the Docling params (DB `rag.docling_params`, else `.env`) are exactly
  `{"ocr_engine":"ocrmac","ocr_lang":["ar-SA", ...]}` (+ optional `force_ocr` false): allowlist, strict JSON,
  NULL-safe, duplicate keys caught (`docling_params_sql`); also warn when the documents engine is empty (no pages).
- `start` refuses unless site-packages holds exactly `open_webui-0.13.5.dist-info` (`OW_VERSION`, must equal
  `purge.py`'s pin — a test checks); runs before the patch-marker check. README "Upgrading Open WebUI"; patch with `-F0`.
- `start` waits for Docling `/health` (`STACK_DOCLING_WAIT_SECS`, default 90): "docling ready" or "still starting".
- Live gate (owner): restart printed "waiting for docling…" → "docling ready", no warnings, status all up.
- Tests: 118 stack (~5.5 min), 27 page, 25 purge. Ideas parked: warn when Docling is selected with an empty URL
  (O35, open); 2d.2 Arabic/English word order (O24-A, decide later).

## Module 3 — Web search: SearXNG (built + live-gated 2026-12-14)
- `stack` runs SearXNG on 127.0.0.1:8888 (`searxng/.venv/bin/python -P -m searx.webapp`, settings `searxng/settings.yml`):
  engines DuckDuckGo + Brave only (Brave switched on), `plugins: {}` (the default tracker_url_remover downloads
  rules at startup), limiter/image proxy/public instance off. Secret `SEARXNG_SECRET` in `.env`, sourced only by
  the SearXNG child (unset for Open WebUI and purge); `FLASK_SKIP_DOTENV=1`.
- Privacy checks: `check_env` (engine/loader/query URL/local-fetch/global-default env keys, SearXNG secret) and
  `db_offbox` (web.search.engine, searxng URL, web.loader.engine, per-model and global `defaultFeatureIds`,
  per-account and global `webSearch: always`). `start` refuses, `status` warns. Reminder pop-up on.
- Pinned SearXNG commit `24d2ed5` (2026-12-12) + local patch `searxng/safari-impersonate.patch`
  (`DEFAULT_IMPERSONATE = "safari17_0"`): curl_cffi 0.17.0's current-Chrome style stalls on this Mac (2 networks).
- Tests: 84 stack + 25 purge, all pass. Reviews: Stage 2 ×6, Stage 3 ×3 (2 FAIL → fixed), Codex ×2, task reviews,
  ponytail + Opus correctness (0 Critical/Important).
- Live gate: startup quiet (0 SearXNG packets for 59 s, positive-controlled); toggle-OFF chat → 0 SearXNG packets;
  toggle-ON chat → search + cited answer; settings survive stop/start; real DB passes all checks.
- Known: DuckDuckGo times out (Brave answers); raising its timeout is an option. Open WebUI 0.13.5 hides the
  Web Search switch under the message box's + / Integrations menu. After an Open WebUI upgrade re-check the
  web-search keys. Updating SearXNG: see README (revert patch, checkout, re-apply, re-run startup check, bump pin).
- Plan + review history: `docs/superpowers/plans/2026-12-13-module3-websearch.md`; spec `docs/design/03-websearch.md`.
- Next: Module 3b (done 2026-12-16), then 2d, then Module 4.

## Module 3b — Live browser (Playwright MCP + real Chrome) — built + live-gated 2026-12-16, commit `62d0d81`
- Purpose (owner): read pages behind bot checks through a real browser, as the LM Studio Browser MCP plugin did.
- Design `docs/design/03b-live-browser.md`; plan + review history `docs/superpowers/plans/2026-12-14-module3b-live-browser.md`.
- `./stack` runs a visible Chrome (own profile `browser/profile`, DevTools 127.0.0.1:8063) and Playwright MCP
  0.0.87 (`browser/`, 127.0.0.1:8062, `--cdp-endpoint`). `start` refuses tool-server settings that widen it:
  allow-list of exactly 20 tools, no cookie forwarding, loopback URL, not a model/user default tool.
- Live gate (owner, 2026-12-16): browser off = no connections; browser on = Cloudflare test page passed
  ("You bypassed the Cloudflare challenge"); every 8062 connection 127.0.0.1↔127.0.0.1; restart kept settings.
- Found in the gate and fixed: Chrome relaunches itself after an auto-update (new pid, reordered args) — `stack`
  now re-adopts the single Chrome on its profile (`chrome_adopt`); tests hard-link fakes (macOS scans each fresh
  copy on first run, 0.3–0.6 s, which made the 2 s start check flaky). 99 tests pass.
- Owner setup traps (now in README): add the tool under Admin → Settings → **Integrations → External Tool Servers**
  (not model Connections), Type **MCP** (OpenAPI fails), then reload the page. The connection shows in chats as its name.
- Owner's ports registry (private spreadsheet): row
  `local-ai-stack` has 8062/8063; new row `local-ai-stack (tests)` reserves 8064–8069; AI-Fast row says Qwen4 on 8050.
- Public repo `soratronix/local-ai-stack` (2026-12-14 copy, Modules 1–3): owner asked 2026-12-16 to republish with 3b.
- Next (then): 2d, done 2026-12-19 (see Module 2d).

## Carry into Module 3 / known minors (not blocking)
- Module 3 must extend `db_offbox` with the web-search keys (SearXNG URL loopback, engine allowlist).
- Minor: if one service dies at `start`, the other is left running (by design; next start relaunches
  only the dead one). chmod-000 WAL test fixture wouldn't discriminate as root (suite never runs as root).
- Declined on purpose: refusing `start` when splash listens on a wildcard (spec: warn only); a curl
  busy-probe of 8060 (conflicts with tests).
- Minors: `$SECONDS` counts from script start; a failing `lms server start` prints no stack message;
  `logs openwebui` before any log exists shows tail's error; a symlinked `stack` puts `.env` next to
  the link; dangling-symlink `.env`; `stat -f` is BSD-only (fine on macOS).

## Ports (resolved 2026-11-27)
- splash: Qwen4 **8050** (`local/Qwen4-35B-A3B`; Flash-Next `local/Qwen3.8-Flash-Next` can run there instead),
  Bonsai **8051** (`local/Ternary-Bonsai-2.5-27B`)
  — both wired in as separate connections (`OPENAI_API_BASE_URLS` has 3 entries) and status lines.
- Open WebUI **8060**, Open Terminal **8061** (8100 is NOMAD's), browser MCP 8062, stack Chrome 8063, SearXNG 8888, Tika 9998, tests 8064–8069 — row
  `local-ai-stack` added to the owner's ports registry.
- Plan, 00-index, 01-core and 04-sandbox updated; pre-edit copy of docs in the session scratchpad.

## splash model swap (2026-12-13, owner)
- splash upgraded 1.7.3 → 1.8.1 (1.7.6+ needed for Qwen4). Default on 8050 is now **Qwen4-35B-A3B**
  (LM Studio's `lmstudio-community/Qwen4-35B-A3B-MLX-4bit` + draft `AI-Fast/Qwen4-35B-A3B-DFlash2`,
  ~22 GB, 1M context); Flash-Next stays runnable on 8050 instead. Commands in `AI-Fast/RUN.md`; pi has both.
- No stack code change: Open WebUI reads model IDs from `/v1/models`; `status` checks the port only.
- Bench (low, 3 runs, medians, both on 1.8.1): Qwen4 code 366 / explain 206 / refactor 232 tok/s, vs Flash
  193 / 118 / 151 (+54–90%; the gain is the model, not the upgrade). Table in RUN.md.
- Bonsai re-tested on 1.8.1: starts with the RUN.md command, speed unchanged.
- Qwen4 answer check (Tika text of the synthetic samples sent straight to 8050, low effort): 5/5 right — 18 degrees,
  pier 12 Tuesdays, drawer C, "not in the document" for a missing fact, and the lighthouse needle in the
  whole 62K-char file (16K tokens).
- UI check (Chrome, owner logged in): `local/Qwen4-35B-A3B` in the picker (LM Studio's `qwen/qwen4-35b-a3b`
  is listed too); sample.pptx + ferry question → "pier 12, every Tuesday", cited `sample.pptx`, 1 source,
  via Open WebUI's file tools. Test chat "Blue Heron Ferry Inquiry" left in Open WebUI.
- Design docs/plans still say Flash-Next (historical).
- Open WebUI: `local/Qwen4-35B-A3B` has Advanced Param Reasoning Effort = `high` (owner, 2026-12-13); pi and
  other clients still get splash's `low` default.
- Known: LM Studio's `qwen/qwen4-35b-a3b` fails to load ("qwen4_moe not supported") because LM Studio's
  selected MLX runtime is 1.14.0; 1.16.0 (installed, not selected) supports it. Owner kept it as is and uses
  `local/Qwen4-35B-A3B` (splash). Fix if ever needed: `lms runtime select mlx-llm-mac-arm64-apple-metal-nax-advsimd@1.16.0`.

## Modules 2b / 2c (2026-12-05)
- 2c LM Studio watcher: design `docs/design/02c-lmstudio-watcher.md`, plan
  `docs/superpowers/plans/2026-12-04-module2c-watcher.md` — Stage 2 APPROVE (5 rounds), Stage 3 PASS
  (after 2 fails), Codex review done. Ready to build (Stage 4) once the owner's Module 2 browser check is done.
- 2b file cleanup: design `docs/design/02b-file-cleanup.md` approved; plan after 2c is built.
- Owner: LM Studio "Redact Content" to be switched on in the app (Developer → log menu).
