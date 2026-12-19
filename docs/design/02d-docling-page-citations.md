# Module 2d — Page numbers in citations (Docling replaces Tika)

Status: design APPROVED by owner 2026-12-16 (O14-A). O15-B: no AI-model OCR module. O16-A: pptx speaker notes are indexed, on their slide. O17-A: reviewer comments (no page) are not indexed. Owner decisions: O8-A (trial first), O9-A (patch
Open WebUI so slide/sheet numbers are right), O10-A (Docling replaces Tika), O11-A (report the pptx/xlsx
page-break bug to Docling later, owner approves the text), O12-A (legacy .doc/.xls/.ppt not supported; owner
re-saves them as .docx/.xlsx/.pptx; no LibreOffice). O21-A (2026-12-17) `force_ocr` for every PDF, replaced the same day by O22-B: normal text reader, no `force_ocr` (see "Mixed Arabic/English in digital PDFs"). O26-A (2026-12-19, replaces O25-A patch idea): citation pages via Open WebUI settings, no extra patch (see "Citation display path"). O27-A: spreadsheet preview opening sheet 1 accepted. O23-A: reversed-text repro posted on docling#3462; the pptx/xlsx page-break bug is docling-core#705 (fix PR #708 pending). O20-A: Fable review fixes go in a follow-up "2d.1" after the live gate.

## Problem
Citation links in Open WebUI open the whole document, with no page or paragraph number.

## Cause (verified in Open WebUI 0.13.5 source)
- The citation link gets `#page=N` only when a chunk's metadata has `page`
  (frontend chunk `xn_Ygmoa.js`: `…/files/<id>/content#page=${page+1}`).
- The Tika loader returns one `Document` per file with no `page` (retrieval/loaders/main.py:236-244).
- The built-in PDF loader and the Docling loader (main.py:~315-332, splits on page breaks and sets
  `page`) do record pages. No engine records paragraph numbers.
- Workaround today: clicking the citation chip shows the exact passage used.

## Spike 2026-12-16 (throwaway, scratchpad; samples were harmless generated files)
- docling-serve 1.43.0 (docling-slim 2.159.0, docling-core 2.110.0, torch 2.15.0) + ocrmac 1.0.1 in a uv venv
  (Python 3.12): install 6 min, venv 2.3 GB. Models `layout` + `tableformer` via
  `docling-tools models download -o models layout tableformer`: 669 MB, 2 min.
- Run: `docling-serve run --host 127.0.0.1 --port <p>` with `DOCLING_SERVE_ARTIFACTS_PATH`, `HF_HUB_OFFLINE=1`
  (log: "No model weights will be downloaded at runtime"). Default host is 0.0.0.0 — must pass --host.
  First start ~38 s; memory ~1.0 GB idle, ~1.8 GB after conversions; uses the Apple GPU (mps).
- 0 non-loopback connections from the server process during all conversions (lsof poll every 0.3 s).
- Through the same async API Open WebUI uses (`md_page_break_placeholder` = form feed):
  - text PDF 3 pages: 3 chunks, pages 1-3 correct (4.6 s, first run).
  - scanned PDF 2 pages: OCR auto-selected **ocrmac** (Apple Vision, local); text + pages correct (1.0 s).
  - pptx 5 slides / xlsx 3 sheets: JSON has correct page_no per slide/sheet, but the markdown page breaks
    miss the FIRST break (slides 1+2 merged, sheets A+B merged). Open WebUI's loader then labels later
    slides one too low (slide 3 → "page 2"). Visible: the citation shows "page N" when metadata.page is set.
    Not fixed by an obvious one-line change in docling_core `_iterate_items` (tried; no effect).
- Verified live with key/CORS/scratch (port 8064): no key or wrong key → 401 (also for URL sources); another
  web origin's CORS preflight → 400; `ocr_engine=ocrmac` + `ocr_lang=[ar-SA,en-US]` as repeated form fields
  (how Open WebUI's requests call encodes a list) → Arabic read; after the result was fetched, scratch held
  only an empty `tmp/torchinductor_*` folder (no uploaded file). Results otherwise live in memory
  (single-use, removed 300 s after fetch).
- Careful: running Docling without `--artifacts-path` downloads models into ~/.cache/huggingface (spike copies removed).
- Root cause of the pptx/xlsx shift (traced): `_iterate_items` yields the page-break nodes in the right
  place, but in the markdown output each slide's break lands AFTER that slide's text (`S1 S2 <PB> S3 <PB>
  S4 <PB> S5 <PB>`): every break is one slide late. PDFs are not affected.

- OCR languages (owner: English, Arabic, a little Kurdish). Apple Vision on this Mac (macOS 26.7.1) lists
  ar-SA and en-US, no Kurdish. Rendered test page, ocrmac 'accurate': with ['en-US'] Arabic lines are
  dropped entirely; with ['ar-SA','en-US'] English and Arabic are read correctly, Kurdish Sorani comes out in
  Arabic letters (ک→ك, پ→ي, چ→ج, ۆ→و: readable, not exact), Kurmanji (Latin) loses some marks (î→i, ê→e).
  OCR only applies to scans: digital PDFs/pptx/xlsx keep exact Kurdish text
- Side-by-side (owner O13-A), same page: RapidOCR 3.10.1 with PaddleOCR PP-OCRv5 mobile Arabic model
  (onnxruntime + python-bidi): English OK; Arabic line 1 OK but the 2nd Arabic line was LOST ("اي");
  Kurdish Sorani kept more Kurdish letters (ک پ چ ۆ) than Apple Vision; Kurmanji lost marks (ç→c, ê→è);
  8–11 s per page on CPU vs ~1 s for Apple Vision. Decision: Apple Vision (ar-SA, en-US) — Arabic is the
  main language and must not lose lines; Kurdish is rare. Heavier AI-model OCR (Nuqta, PaddleOCR-VL,
  Qwen-VL) stays a possible later module.
- Mixed Arabic/English in digital PDFs (live gate 2026-12-17, docling-serve 1.43.0, generated samples).
  Default text reader (also `dlparse_v2`; `pypdfium2` breaks Arabic): an English line with Arabic inside comes
  out in reversed word order, and Latin words inside an Arabic line are reversed letter by letter ("Nokia" →
  "aikoN"); Arabic table columns are merged (Tika merges them too, but kept the mixed lines right). With
  `force_ocr=true` (Apple Vision reads each page, ~0.5 s/page): mixed lines and table order correct, "Nokia"
  right; costs: Kurdish Sorani in digital PDFs becomes approximate (کۆمپانیا → كومپانيا), a number + unit
  inside an Arabic line can swap ("850 Mbps" → "Mbps 850"), ٬ becomes ",". pptx/xlsx are not affected.
  Second sample: with `force_ocr`, on a page that also has an Arabic paragraph, Apple Vision drops most of an
  English line containing Arabic ("The new office opened in March with فريق المبيعات and 37 staff." →
  "7 th فريق المبيعات r"); same with Vision called directly, with or without automatic language detection.
  Decision O22-B (replaces O21-A): normal text reader — no text is lost, Kurdish and numbers stay exact; mixed
  lines may come out in the wrong order. Bug already upstream: docling#3462 (repro comment posted, O23-A).

## Citation display path (live gate 2026-12-17/19)
The patch stores the right 0-based `page` on every chunk (checked in Chroma), but the owner's first retest showed
no page on any citation. Causes, all in Open WebUI 0.13.5 defaults:
- `rag.full_context_char_threshold` 50000: any file under 50,000 chars reaches the model whole, one pageless block.
- Native tool mode: the model reads files through `query_chat_files`/`view_file`; the citation builder
  (`utils/middleware.py` 521-567) keeps only file id and name, and follow-ups reuse older citations.
Spike (throwaway Open WebUI copy, real Qwen4, generated samples, 24 answers per variant): a middleware patch gave
the right page in 9 of 24; the settings below gave 12/12 (fresh chats) and 9/12 (follow-ups; misses were
near-identical slides ranked 3 before 4), with no patch; Arabic questions right with the right page. Control: with
the threshold left at 50000, 0 of 4 citations had a page; `RAG_SOURCE_METADATA_KEYS` is not needed.
Decision O26-A, owner-set in the UI (DB) and in env.example: Full Text Threshold 0; Top K 40 and Top K Reranker 40
(with 10, a 30-slide "summarise" lost 20 slides in 2 of 4 runs; 40 kept all 30); model Qwen4 → Features →
"Preload files" (capability `file_context`) on, so every question retrieves its own sources.
Known limits (accepted, O27-A): the spreadsheet preview always opens the first sheet (the viewer has no sheet
target; the answer names the sheet); every answer lists all attached files as sources; the model cannot see hidden
sheets and may guess which one was hidden; first-page choice follows the reranker, not a guarantee.

## Cross-page text split (O28-A, 2026-12-19) — approved (O28-A, O29-A), Fable-reviewed
Why: Docling merges text that runs across a page break into one item whose `prov` lists every page. The current
rule sends such an item to the unpaged chunk, so it gets no citation page. In a plain-text PDF (cupsfilter of a
62,121-char text, 16 pages) Docling made 4 items spanning 2-6 pages and 31 of 41 retrieved chunks had no page; the
needle answer cited no page. Normally laid-out PDFs were fine. Measured on live docling-serve 1.43.0: each prov
entry's `charspan` [start, end) indexes the item's `text`; consecutive spans are separated by exactly one space;
first starts at 0, last ends at len(text).
Goal: each page's part of such an item gets that page. Anti-goal: never a guessed or shifted page — when the spans
cannot be trusted the item stays unpaged exactly as today.
Approaches: (A) split by `charspan` (chosen: exact, data Docling already gives); (B) cite the item's first page
(rejected: wrong page for most of a 6-page item, the reason the original rule exists); (C) keep as is (rejected by
owner, O28-A).
Rule (in `docling_pages`, Open WebUI patch): applies only to text items in the body layer whose prov names 2+
distinct pages. Attempted only when the item's `text` is a str (else today's path: no text is skipped). Valid only if: every prov entry has `page_no` an int >= 1 and `charspan` [a, b] of two ints (not
bool); taken in prov order as given (never re-sorted), each a >= the previous b; 0 <= a <= b <= len(text); and every
character outside the spans (before the first, between, after the last) is whitespace. Then each span's text
(stripped; empty dropped) becomes its own piece on its page, in document order (pieces on one page are already
joined by the existing per-page grouping). Otherwise the whole item stays unpaged, as today. All three checks
(bounds, order/no overlap, whitespace-only gaps) are load-bearing. Unchanged: single-page items, items without prov
(unpaged), tables (a table spanning pages stays unpaged), speaker notes, sheet names, `can_merge_chunks`.
Known limit (Fable review): Docling's merge (`readingorder_model.py` `_merge_elements`) computes spans before joining;
for a hyphen at the page break ("x-" kept, or a soft/"-"+lowercase hyphen dropped) the text is joined without the
space, so the spans no longer match and the rule rejects the item: such paragraphs stay unpaged (safe). Fable
replayed `_merge_elements` over 2,224 chains (plain, hyphen, soft hyphen, Arabic, empty parts): 0 wrong pages.
Spans count Python str code points (same unit the patch slices), so Arabic/Kurdish is unaffected.
Tests: synthetic — valid 2-page and 3-page splits; a valid Arabic split; invalid → unpaged for each check (missing
charspan [keep `test_cross_page_piece_gets_no_page`], bool/non-int, page_no < 1, out of bounds [dropped-hyphen
2-page], overlap [3-page dropped-hyphen then normal], non-space gap [3-page kept-hyphen then normal]); a table spanning
pages stays unpaged; DoclingLoader sets `metadata.page` on split parts. Real fixture from `make_fixtures.py`: a text
PDF (macOS `cupsfilter`) of numbered tokens (w0001x ...; Docling only merges across a page break after a lowercase letter, comma or hyphen) whose paragraph crosses TWO page breaks; the generator
records each page's first and last token with an independent extractor (pypdfium2, already in the Docling venv) and
the test asserts each split part holds exactly that page's tokens.

## Intent
The owner analyses sensitive pptx/xlsx/pdf files and needs to check where an answer came from. A citation
must point to the right PDF page, slide or sheet, and nothing may leave the laptop. Success = clicking a
citation of a PDF opens that page; a pptx/xlsx citation shows the right slide/sheet number; scanned pages
are readable.

## Goals / non-goals / anti-goals
- Goals: page numbers for pdf (link `#page=N`), slide numbers for pptx, sheet numbers for xlsx; OCR of
  scanned pages; one document engine (Docling) instead of Tika.
- Non-goals: paragraph numbers; picture descriptions, VLM pipelines, formula/code enrichment; changing
  chunking, embeddings or the reranker.
- Anti-goals (failure even if it "works"): any network connection from Docling (model downloads at runtime,
  remote services, URL fetching); converted text of sensitive files left on disk after use; Docling reachable
  from outside 127.0.0.1; a citation that shows a WRONG page (worse than no page).

## Approaches considered
- A (owner pick): Docling + a small patch to Open WebUI's `DoclingLoader` that takes each page's text and
  number from Docling's JSON (per-item `prov.page_no`) instead of splitting markdown on page breaks.
  Correct for pdf/pptx/xlsx. Cost: a patch file `stack` checks, re-applied after Open WebUI upgrades
  (Open WebUI is pinned at 0.13.5 anyway, see purge.py).
- B: Docling unpatched: PDFs right, slides/sheets cited one too low from the 3rd on (anti-goal). Rejected.
- C: keep Tika: no pages at all. Rejected.
- Tika: owner O10-A — Docling replaces it (Open WebUI uses one engine at a time); port 9998 freed.

## Design
1. Install (README, owner runs once; pins in env.example like SearXNG):
   `uv venv docling/.venv --python 3.12`; `uv pip install docling-serve==1.43.0 ocrmac==1.0.1`;
   `docling/.venv/bin/docling-tools models download -o docling/models layout tableformer`.
   `.gitignore`: `docling/.venv/`, `docling/models/`, `docling/scratch/`.
2. `stack` service `docling` on **127.0.0.1:8070** (free in the ports registry and lsof), replacing `tika`:
   `docling-serve run --host 127.0.0.1 --port 8070`, launched with `spawn` (clean env) plus only:
   `DOCLING_SERVE_ARTIFACTS_PATH=$STACK_HOME/docling/models`, `HF_HUB_OFFLINE=1`, `TRANSFORMERS_OFFLINE=1`,
   `HF_HUB_DISABLE_TELEMETRY=1`, `DOCLING_SERVE_SCRATCH_PATH=$STACK_HOME/docling/scratch` (mode 700),
   `DOCLING_SERVE_ENABLE_UI=false`, `DOCLING_SERVE_ENABLE_REMOTE_SERVICES=false`,
   `DOCLING_SERVE_CORS_ORIGINS=["http://127.0.0.1:8060"]`, `TMPDIR=$STACK_HOME/docling/scratch/tmp`, and
   `DOCLING_SERVE_API_KEY` = the new `.env` secret `DOCLING_API_KEY` (64 hex, made by `init` like
   SEARXNG_SECRET; `check_env` checks its form). Why the key (verified 2026-12-16 in 1.43.0 source + live):
   `DOCLING_SERVE_ALLOWED_SOURCE_TYPES` does NOT gate the convert endpoints, so without a key any local
   program or web page could make Docling fetch a URL; with the key, URL and file requests without it get
   401. Open WebUI sends the key as `X-Api-Key` (owner pastes it in Admin → Documents → API key).
   Also (Stage 2 r1, verified in 1.43.0 source): `DOCLING_SERVE_ENABLE_CALLBACKS=false` (default ON — a
   `callbacks` form field could make Docling POST to any URL) and Docling runs with cwd `docling/` (its
   settings read `.env` from the cwd, which must never be the stack's secrets file).
   status: `/health`, "starting" while it loads (~40 s first start); loopback-listener check; logs; stop.
   start refuses if docling isn't installed (hint → README) or 8070 listens beyond loopback.
3. Scratch cleanup: `docling/scratch/` is emptied on every `start` and `stop` (extends 2b's rule that
   uploaded content doesn't linger). Builder verifies where docling-serve 1.43.0 keeps uploads and results
   (scratch vs system temp) and how long results stay; anything outside scratch must also be cleaned.
4. Open WebUI settings (owner, Admin → Documents; the DB overrides .env): engine **Docling**, URL
   `http://127.0.0.1:8070`, API key = `.env` DOCLING_API_KEY (owner copies it with
   `grep '^DOCLING_API_KEY=' .env | cut -d= -f2 | pbcopy`; never shown by the stack), params `{"ocr_engine": "ocrmac", "ocr_lang": ["ar-SA", "en-US"]}` (O22-B, no `force_ocr`; pins Apple Vision OCR so no
   other OCR model is ever looked for; Arabic first — Vision only reads Arabic script when it leads the list).
   Builder verifies how docling-serve 1.43.0 takes `ocr_lang` as a form field from Open WebUI's params. env.example: `CONTENT_EXTRACTION_ENGINE=docling`,
   `DOCLING_SERVER_URL="http://127.0.0.1:8070"`, `DOCLING_PARAMS='{"ocr_engine":"ocrmac","ocr_lang":["ar-SA","en-US"]}'`; Tika keys removed.
5. Checks (`check_env` + `db_offbox`): engine must be `docling`, empty (built-in loader) or — only for the
   switch-over — `tika`; all others refused. `DOCLING_SERVER_URL` / `rag.docling_server_url` must be loopback
   (URL_RE) when the engine is docling; the existing loopback check of the Tika URL stays while `tika` is
   accepted. A saved `tika` engine is not refused (the DB can only be changed in Admin → Documents, which
   needs Open WebUI running) but `start` and `status` print a WARNING: "documents engine is still Tika, which
   no longer runs — switch to Docling in Admin → Documents". (Builder-check Q1; my call — Tika was already
   allowed and loopback-checked, so nothing widens.)
6. Open WebUI patch `openwebui/docling-pages.patch` (approach A; second hunk from Stage 3: `can_merge_chunks` in
   routers/retrieval.py refuses to merge chunks of different pages, else an Admin chunk-min-size target glues
   page N+1 into page N): in `DoclingLoader.load`, build one
   `Document` per page from `json_content` (body-layer texts and tables, in document order, grouped by
   page (a text piece spanning pages is split by `charspan`, see Cross-page text split; tables spanning pages get no page); tables rendered as simple markdown from their cell grid), `metadata.page = page_no-1`;
   if the JSON has no page provenance, return ONE `Document` with no `page` (never the old markdown split:
   a missing page is better than a wrong one). Reading order: walk the `body` tree (`children` refs), not the
   raw `texts` list. Plain item text (headings/lists without markdown marks) is acceptable for retrieval.
   (Builder-check Q3; my call.) `stack start` refuses to run when the
   installed loader lacks the patch marker (message names the README step); README: apply after install
   or upgrade, like the SearXNG patch.
7. Re-index: files uploaded before 2d keep Tika chunks (no pages) until re-uploaded or re-processed; README
   tells the owner how (builder checks Open WebUI 0.13.5's re-index option).
8. Docs/registry: README, handoff, 00-index, ports sheet (8070 docling; 9998 freed). `brew uninstall tika`
   is optional for the owner.

## Tests (builder/plan)
- stack: docling fake like the tika fake; start/stop/status/logs/loopback/early-exit/idempotent; env passed
  (offline + scratch vars, no secrets); scratch emptied on start/stop; engine/URL checks in env and DB;
  missing patch marker refused; tika tests removed or converted.
- fixtures: the builder installs Docling per the README (install is part of the build, owner O8 accepted the
  size) and records Docling's JSON for freshly generated harmless samples (5-slide pptx, 3-sheet xlsx, 3-page
  text PDF, 2-page scanned PDF); the generator script and the recorded JSON are committed under tests/.
  (Builder-check Q2; my call.)
- patch: a small Python test feeding the patched loader recorded Docling JSON for the 5-slide pptx, the
  3-sheet xlsx and the 3-page PDF from the spike: pages 0..n-1 match slides/sheets/pages.
- live gate: same samples plus one real owner file in Open WebUI; citation page/slide correct; 0 non-loopback
  connections from docling during conversion; repeat the earlier 5-question answer check (handoff, Qwen4 on
  the synthetic samples) on the Docling text — pass bar 5/5, same as Tika. (Builder-check Q5; my call.)
- Known, accepted: `start` doesn't wait for Docling's ~40 s load (uploads fail until `status` shows up);
  legacy .doc/.xls/.ppt are no longer converted (Docling needs LibreOffice for them) — README notes both.

## Left to the builder
Exact docling-serve setting names (source types, result lifetime); table-to-markdown detail; where in
`stack` the patch-marker check sits; test fake details.
