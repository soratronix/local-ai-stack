# Module 2d.1 — Docling hardening (Fable review fixes)

Status: approved (O34-A), built + live-gated 2026-12-20. Owner decision O20-A (2026-12-17): the Fable design
review's "act now" items become their own follow-up after the 2d live gate; O31-A (2026-12-19): build it next.

## Why
2d works, but three things can silently break it later:
1. Someone (or a future Open WebUI default) changes the Docling OCR params in Admin → Documents. Apple Vision must
   be the engine, Arabic must come first (otherwise Arabic lines vanish), and `force_ocr` must be off (O22-B: it
   drops parts of English lines that contain Arabic). Nothing checks this today.
2. After an Open WebUI upgrade the owner re-applies `openwebui/docling-pages.patch`. `patch` accepts fuzzy matches
   (default fuzz 2), so a patch that "applies" can land in changed code. `stack` does not know the Open WebUI version
   (only `purge.py` pins 0.13.5, and only for cleanup).
3. `./stack start` returns while Docling still loads (~40 s); uploads in that window fail (README warns about it).

## Goals / non-goals
- Goals: catch wrong OCR params at `start`/`status`; make re-patching after an upgrade exact and deliberate; `start`
  reports Docling ready (or says it is still starting).
- Non-goals: an external-engine shim or `sandbox-exec` for Docling (Fable "later" items); waiting for any other
  service; changing the patch itself.
- Anti-goals: `start` blocking for minutes; a check that prints the Docling API key or reads `.env` outside the
  existing clean-shell `env_get`.

## Design (Fable-reviewed 2026-12-19; calls marked "my call" are proposals for the owner to correct)
1. OCR params check — WARN, not refuse (my call, Fable agrees: none of these sends data off the laptop, Docling's
   remote services are off, and a refusal would lock the owner out of Admin where the fix is made; same as the Tika
   warning). New function `docling_params_warn`, used by `start` and `status` next to `tika_warning`. Source: the DB
   key `rag.docling_params` read with `db_ro` (Admin saves a JSON object, `routers/retrieval.py:904`; `get_loader`
   also accepts a JSON-encoded string, `:712-718`, so unwrap `case when json_type(value)='text' then
   json_extract(value,'$') else value end`); only when the DB has no row, the `.env` value `DOCLING_PARAMS` (env_get;
   single quotes doubled; checked with the same SQL fragment through `/usr/bin/sqlite3 :memory:`). It is an
   ALLOWLIST (Fable: docling-serve 1.43.0 deprecates `ocr_engine` and lets `ocr_preset` / `ocr_custom_config`
   choose another engine, `docling/datamodel/service/options.py:373,1199`; and the loader spreads params last,
   `loaders/main.py:356`, so `to_formats`, `do_ocr`, `pdf_backend`, `page_range`, … could silently remove pages):
   warn unless the params are valid JSON objects with `ocr_engine` = "ocrmac", `ocr_lang` an array whose first item
   is "ar-SA", and no other key except `force_ocr` equal to JSON false. One warning line naming the first problem
   (key), pointing to README (Documents). A key given twice also warns (SQLite reads the first value, Python the last). Malformed JSON, `{}` or null also warn (Open WebUI then sends nothing and
   Docling uses `auto`); every query is wrapped in `json_valid` and `|| true` so a bad value can never stop `start`
   under `set -e`. Checked only when the documents engine is docling (DB `rag.content_extraction_engine`, else `.env`
   CONTENT_EXTRACTION_ENGINE). One extra line: when the engine is empty (built-in loader), warn "documents engine is
   not Docling — citations have no page numbers" (Fable optional item, cheap).
2. Open WebUI version pin — REFUSE `start` on a mismatch (my call, Fable agrees: `db_offbox`'s keys, the patch and
   `purge.py`'s keep-rule are all written for 0.13.5). `stack` gets `OW_VERSION=0.13.5`, read against the dist-info
   directory `open_webui-<version>.dist-info` in site-packages (uv install; uv removes the old one on upgrade); zero or
   several matches count as a mismatch (bash 3.2 `set --` glob). The check runs BEFORE the patch-marker check
   (an upgrade also removes the markers, and the owner must land in "Upgrading Open WebUI", not in "re-apply the
   patch"). Message: `Open WebUI is <found>, but the stack and its Docling page patch are made for 0.13.5 — see README
   (Upgrading Open WebUI)`. `status` prints it as a WARNING. A test asserts `OW_VERSION` in `stack` equals
   `OPENWEBUI_VERSION` in `purge.py`. README gets "## Upgrading Open WebUI": stop the stack; upgrade; check the patch
   with `patch -N -F0 --dry-run` (re-make it if it fails); re-check `purge.py`'s keep-rule and the web-search keys in
   `db_offbox`; bump both pins together; re-run the tests.
3. Exact patching: `-F0` in both README patch commands (dry run and apply) and in both `_patch` calls in
   `tests/test_docling_pages.py` (the `-R` and the `-N` one).
4. `start` waits for Docling — "still starting" is not an error (my call, Fable agrees; matches the existing
   openwebui line). After the existing 2-second "exited at start" check, print the openwebui "starting" hint, then,
   only when Docling was spawned in this run, print `waiting for docling (about 40 s)…` and poll
   `http://127.0.0.1:8070/health` (the `status` curl) once a second up to `STACK_DOCLING_WAIT_SECS` (default 90;
   0 = no wait). Up → `docling ready`. Not up in time → `docling still starting — check ./stack status`, exit 0.
   Docling dies during the wait → today's "docling exited at start" error with the log tail. README's "about 40 s"
   note updated.

## Tests (builder/plan)
`tests/test_stack.sh` (fakes): `setup` exports `STACK_DOCLING_WAIT_SECS=0` (existing start tests unchanged; the
status tests that expect `starting` keep working) and creates a fake `open_webui-0.13.5.dist-info` dir (site-packages
path via a new `OW_SITE` override, like `OW_LOADER`). Params: each bad shape once via the DB at `status` (wrong
`ocr_engine`, extra `ocr_preset`, Arabic not first, `ocr_lang` a string, `force_ocr` true, `force_ocr` "true",
`to_formats` present, malformed JSON, JSON-string-wrapped good params → no warning), one `.env` case with no DB row,
one at `start` (warns, still starts), engine empty → "not Docling" warning, good params → no warning. Version: other
version / no dist-info / two dist-infos → start refused before the marker check (no launch) and status WARNING; the
pin-equality test. Wait: up after a few polls (fake `curl` gets a per-port countdown like its `ready_after` for 1234)
→ "docling ready"; never up within `STACK_DOCLING_WAIT_SECS=2` → "still starting" and exit 0; dies during the wait
→ error. `tests/test_docling_pages.py`: `-F0` in both `_patch` calls.

## Left to the builder
Exact message wording (plain English, one line, points to README); where the dist-info glob lives (`OW_SITE`
variable next to `OW_LOADER`).
