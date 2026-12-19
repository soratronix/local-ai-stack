# Module 2 — Documents: Tika, built-in vector store, built-in reranker

> Extraction engine superseded by Module 2d: Docling replaces Tika (see `02d-docling-page-citations.md`).

## Purpose
Upload pptx / xlsx / pdf / docx in a chat or into a Knowledge collection and get answers grounded
in the right passages.

## Decisions
- **Owner decision (2026-11-27)**: Qdrant and Infinity are **dropped** (Fable review, over-engineering).
  Open WebUI's built-in vector store and built-in reranker cover a single user with no extra
  services, ports, or network exposure.
- **Tika** (reads the files): `brew install tika` (pulls `openjdk`; Homebrew formula 4.2.0 ships the
  server jar and `tika-rest-server`). Started by `stack` directly (not `brew services`, so `stack`
  controls it): `tika-rest-server --host=127.0.0.1 --port=9998` — builder confirms the flags with
  `--help`; a known Homebrew issue (#169663) said the server failed to start with defaults in an older
  version, so verify on 4.2.0.
  Open WebUI (Admin → Documents, recorded in `.env`): engine `tika`, URL `http://127.0.0.1:9998`, and
  **server version 4** (`TIKA_SERVER_VERSION=4`; Open WebUI defaults to 3 — "Set this to match the
  server you are running, or extraction fails against an otherwise healthy Tika").
- **Vector store**: Open WebUI's default embedded Chroma (`VECTOR_DB` left unset), stored inside
  `DATA_DIR`. No service, no port. Telemetry: export `ANONYMIZED_TELEMETRY=False` (Chroma's own
  telemetry switch) from `stack`; builder confirms Open WebUI doesn't override it.
- **Embeddings**: already configured in Module 1 (LM Studio's `text-embedding-nomic-embed-text-v1.5`,
  with nomic task prefixes). No new embedding model is downloaded.
- **Reranker**: Open WebUI's built-in reranker (`RAG_RERANKING_ENGINE` empty = local CrossEncoder),
  model `BAAI/bge-reranker-v2-m3`, with hybrid search on. Set in Admin → Documents
  (`ENABLE_RAG_HYBRID_SEARCH=True`, `RAG_RERANKING_MODEL=BAAI/bge-reranker-v2-m3`), recorded in `.env`.
  - It is the one new model download (~2 GB, a reranker — not a duplicate of anything in LM Studio).
  - `OFFLINE_MODE=True` blocks the download. One-time step: start Open WebUI once with
    `OFFLINE_MODE=False` (env-only setting, so this is just a restart), let it fetch the model, then
    back to `True`. `HF_HUB_DISABLE_TELEMETRY=1` is exported throughout.
  - Builder verifies it runs on the Apple GPU (MPS) or notes it runs on CPU (fine for this size).
- `stack` gains a `tika` entry with health probe `GET 127.0.0.1:9998/tika`.

## Revisions approved by owner (2026-12-02) — these override the lines above where they differ
Found while checking the design against the installed open-webui 0.13.5:
- **Settings live in Open WebUI's database, not `.env`.** At first start Open WebUI seeds every
  `rag.*` key into `webui.db` (`Config.seed_defaults`, persistence on), and the DB value wins from then
  on. So the owner sets these once in Admin → Documents: engine `tika`, URL `http://127.0.0.1:9998`,
  version `4`, hybrid search on, reranker `BAAI/bge-reranker-v2-m3`. `.env`/`env.example` carry the
  same values (`CONTENT_EXTRACTION_ENGINE=tika`, `TIKA_SERVER_URL`, `TIKA_SERVER_VERSION=4`,
  `ENABLE_RAG_HYBRID_SEARCH=True`, `RAG_RERANKING_MODEL`) so a fresh `DATA_DIR` starts right.
  `ENABLE_PERSISTENT_CONFIG=False` was rejected: it reopens signup and drops UI changes on restart.
- **Privacy check also reads the DB.** `check_env` guards `.env`, but Open WebUI uses the DB copy.
  `start` refuses and `status` warns if any of `openai.api_base_urls`, the RAG embedding URL, or
  `rag.tika_server_url` in `openwebui/data/webui.db` is not `http://127.0.0.1:<port>` (read with
  `sqlite3 -readonly`; a missing DB, e.g. before first start, is not an error). The same check refuses
  an extraction engine other than Tika/built-in, any non-built-in reranking engine, and an embedding
  engine other than `openai` (LM Studio) — those engines send documents or queries elsewhere (Stage 2
  review finding; same intent as the approved change).
- **Reranker download without leaving offline mode.** `check_env` refuses `OFFLINE_MODE` other than
  `True`, so instead of a one-off online start the model is fetched once with the venv's `hf download
  BAAI/bge-reranker-v2-m3` (~2.3 GB) into the default HF cache (`~/.cache/huggingface/hub`, which
  `get_model_path` reads with `local_files_only` when `SENTENCE_TRANSFORMERS_HOME` is unset), before the
  owner selects it in the UI.
- **No remote code.** `RAG_RERANKING_MODEL_TRUST_REMOTE_CODE=False` (env-only setting, default True) in
  `.env`; `check_env` enforces it. The launch also exports `HF_HUB_DISABLE_TELEMETRY=1`.
- **Tika process.** Homebrew 4.2.0's `tika-rest-server` is a jar wrapper (`exec java -jar
  …/libexec/tika-server-standard-4.2.0.jar`), so the live-PID rule for Tika matches the jar name, not
  the wrapper. `stop` checks each PID file against its own service's command line (fixes the Module 1
  carry-over) and the gate confirms nothing listens on 9998 afterwards (Tika may fork a child JVM).
- `status` gains a `tika` row (probe `GET /tika`) and 9998 joins the "listens beyond this laptop"
  checks; `start` refuses if Tika listens beyond the laptop. `logs tika` tails `logs/tika.log`.

## Done when (test gate)
1. `./stack status` shows Tika up; `lsof` shows it on 127.0.0.1:9998 only.
2. `curl -T sample.pptx 127.0.0.1:9998/tika` returns the slide text; same for an xlsx and a pdf.
3. Upload a test pdf in a chat (terminal not selected), ask a question whose answer is on one
   specific page → correct answer with a citation; Open WebUI log shows the reranker ran and no
   reranking error.
4. Same for a pptx and an xlsx.
5. With `OFFLINE_MODE=True` restored, a new upload still works (reranker loads from the local cache,
   no network).
6. After `./stack stop && ./stack start`, the Tika/reranker settings are unchanged and the uploaded
   pdf is still searchable; the chat model loaded before the upload is still loaded (`lms ps`).
7. Test files are owner-free samples created for the test (no real sensitive data used in testing).
