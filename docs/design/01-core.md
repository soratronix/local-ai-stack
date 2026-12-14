# Module 1 — Core: Open WebUI, model connections, `stack` script

## Purpose
The core path end to end: open http://127.0.0.1:8060, pick an LM Studio model or splash, chat.
Every later module plugs into this.

## Decisions
- **Install**: a uv virtualenv at `~/local-ai-stack/openwebui/.venv` on Python 3.12, `open-webui`
  installed into it (pinned to the version installed, recorded in the `.env` comment).
  Run: `open-webui serve --host 127.0.0.1 --port 8060`. `DATA_DIR=~/local-ai-stack/openwebui/data`.
- **Model connections** (OpenAI-compatible, three entries, semicolon lists in the same order — LM Studio, splash Flash-Next on 8050, splash Bonsai on 8051; see splash's own run notes):
  - `OPENAI_API_BASE_URLS=http://127.0.0.1:1234/v1;http://127.0.0.1:8050/v1;http://127.0.0.1:8051/v1`
  - `OPENAI_API_KEYS=lm-studio;splash;splash`
  - `OPENAI_API_BASE_URL=http://127.0.0.1:1234/v1` — the single-URL fallback open-webui uses for any
    OpenAI-engine feature without its own URL; its default is `https://api.openai.com/v1`, so it is
    pinned to the laptop (Stage 3 review).
  - `ENABLE_OLLAMA_API=False`
- **Reasoning effort for splash**: splash defaults to `xhigh`, which stalls clients. The owner starts
  splash with `--default-reasoning-effort low` (already known from earlier setup); the stack does not
  manage splash.
- **Privacy settings** (in `.env` before first start; Fable review 2026-11-27):
  - `OFFLINE_MODE=True` — blocks Hugging Face downloads inside Open WebUI and forces the version
    check off. Fine because embeddings come from LM Studio.
  - `DO_NOT_TRACK=True`
  - `CORS_ALLOW_ORIGIN="http://127.0.0.1:8060;http://localhost:8060"` (default `*` would let any web
    page call the API; both spellings of this laptop are allowed so typing `localhost` works)
  - `stack start` refuses a `.env` with CRLF line endings, a missing/malformed `WEBUI_SECRET_KEY`, or
    any model/embedding URL not starting with `http://127.0.0.1:`, `OFFLINE_MODE` not `True`, or
    `CORS_ALLOW_ORIGIN` not exactly the two 8060 origins — open-webui 0.13.5 falls back to
    `https://api.openai.com/v1` when the embedding URL is missing, which would send document chunks
    off the laptop (Stage 3 review, 2026-11-27).
  - `ENABLE_COMMUNITY_SHARING=False` (default shows a "Share to Open WebUI Community" button)
  - `ENABLE_MEMORIES=False` (memories from a sensitive chat could surface in a web-search chat and
    end up in search terms, defeating the "separate chat" rule)
  - `ENABLE_CODE_INTERPRETER=False` (legacy in-browser Python; Open Terminal replaces it)
  - `WEBUI_URL=http://127.0.0.1:8060`
  - Sign-up: first account becomes admin; `ENABLE_SIGNUP=False` after that is left to the owner.
- **Embedding prefixes** (nomic requires task prefixes; changing them later means re-indexing, so they
  go in before the first start): `RAG_EMBEDDING_CONTENT_PREFIX="search_document: "`,
  `RAG_EMBEDDING_QUERY_PREFIX="search_query: "`.
- **Secrets** in `~/local-ai-stack/.env` (chmod 600), generated with `openssl rand -hex 32`:
  `WEBUI_SECRET_KEY` (later modules add `SEARXNG_SECRET`, `OPEN_TERMINAL_API_KEY`).
  `open-webui serve` reads `WEBUI_SECRET_KEY` before loading `.env`, so the `stack` script must
  **export** the `.env` values into the environment before launching it.
- **Embeddings are set here, not in Module 2**: with `OFFLINE_MODE=True` the default embedding
  (SentenceTransformers all-MiniLM) can't download, so the first start must already point at LM
  Studio: `RAG_EMBEDDING_ENGINE=openai`, `RAG_OPENAI_API_BASE_URL=http://127.0.0.1:1234/v1`,
  `RAG_OPENAI_API_KEY=lm-studio`, `RAG_EMBEDDING_MODEL=text-embedding-nomic-embed-text-v1.5`.
- **Settings rule (one rule for all modules)**: persistent config stays **on**
  (`ENABLE_PERSISTENT_CONFIG` untouched). Most Open WebUI env vars are saved to its database on the
  first start, then the Admin Panel wins. Therefore:
  - Module 1's values above go in `.env` before the very first start.
  - Values Open WebUI only reads from the environment (`OFFLINE_MODE`,
    `DATA_DIR`, `WEBUI_SECRET_KEY`) live in `.env` and take effect on restart.
  - Everything later modules add (Tika, reranker, web search, terminal connection) is applied in the
    **Admin Panel** (Documents / Web Search / Integrations) and is also written into `.env` as a
    commented record, so a rebuild can reproduce it.
  - Every module's test gate includes "settings survive `./stack stop && ./stack start`".
- **LM Studio model swapping** (verified 2026-11-27: `unloadPreviousJITModelOnLoad: true` in
  `~/.lmstudio/settings.json`): an auto-loaded embedding model would push the auto-loaded chat model
  out of memory on every upload. `stack start` therefore loads the embedding model explicitly
  (`lms load text-embedding-nomic-embed-text-v1.5`, no TTL) so it stays resident (84 MB) and chat
  models swap only among themselves. Builder verifies a chat model stays loaded across an upload.
- **`stack` script** (bash, one file): `start`, `stop`, `status`, `logs <svc>`.
  - Each native service runs in the background with `nohup`, output to `logs/<svc>.log`, PID in
    `run/<svc>.pid`. `stop` kills by PID. No launchd, no supervisor.
  - `start` also runs `lms server start --bind 127.0.0.1` (headless LM Studio server, port 1234) and
    waits until 1234 answers before probing (the LM Studio service can run with the port closed).
    It refuses to start if Bionic is running (prints "quit Bionic first").
  - It loads the embedding model only if `lms ps` doesn't already list it (a repeat `start` must not
    load a second copy).
  - `status` prints one line per service: up/down, port, and a health probe. It also checks that
    LM Studio (1234) and splash (8050 Flash-Next, 8051 Bonsai — each its own status line) listen on
    127.0.0.1 only and warns if not (LM Studio verified loopback-only on 2026-11-27; splash's default
    `--host` is 127.0.0.1, verified via `splash serve --help`). The stack never changes LM Studio's global settings.
  - `stop` stops only what `stack` started; LM Studio's server and splash are left running.
  - Module 1 ships `stack` with Open WebUI + LM Studio only; each later module adds its service.

## Done when (test gate)
1. `./stack start` then `./stack status` shows Open WebUI and LM Studio up.
2. `lsof -nP -iTCP:8060 -sTCP:LISTEN` shows `127.0.0.1:8060` only (not `*:8060`).
3. `curl -s 127.0.0.1:8060/health` returns OK.
4. In the UI: model list shows the LM Studio models **and** `local/Qwen3.8-Flash-Next` and
   `local/Ternary-Bonsai-2.5-27B`; one chat reply from each source.
5. `./stack stop` stops Open WebUI; `status` shows down.
6. `./stack start` again: admin account, all three connections and embedding settings are still there.
7. `lms ps` shows the embedding model loaded without a TTL after `./stack start`.
