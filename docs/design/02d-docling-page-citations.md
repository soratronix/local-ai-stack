# Module 2d — Page numbers in citations (Docling) — ISSUE, deferred

Status: open issue, owner decision 2026-12-13 ("go with B … treated later"). Build after Module 3.

## Problem
Citation links in Open WebUI open the whole document, with no page or paragraph number.

## Cause (verified in Open WebUI 0.13.5 source)
- The citation link gets `#page=N` only when a chunk's metadata has `page`
  (frontend chunk `xn_Ygmoa.js`: `…/files/<id>/content#page=${page+1}`).
- The Tika loader returns one `Document` per file with no `page` (retrieval/loaders/main.py:236-244).
- The built-in PDF loader and the Docling loader (main.py:~315-332, splits on page breaks and sets
  `page`) do record pages. No engine records paragraph numbers.
- Workaround today: clicking the citation chip shows the exact passage used.

## Proposed fix (option B)
Run Docling locally (loopback only, like Tika) and switch Admin → Documents → engine to Docling:
page-anchored citation links for PDFs, better table extraction. To decide in Stage 1:
- pptx/xlsx quality vs Tika (slide/sheet numbers?), install size and models, offline operation (no model
  downloads at runtime), memory/CPU, start time;
- `stack` changes: a managed `docling` service like `tika`, `check_env` + `db_offbox` for
  `rag.docling_server_url` (loopback) and the engine allowlist (`tika` → `tika|docling`);
- re-index: existing files keep Tika chunks until re-uploaded or re-processed.
