# Module 2b — Automatic file cleanup

## Intent
When the owner deletes a chat, Open WebUI 0.13.5 deletes the chat but keeps its attached files: the
upload in `openwebui/data/uploads/`, the `file` row (which holds the extracted text) and the file's
search index (`file-<id>` in `openwebui/data/vector_db/`). For sensitive pptx/xlsx/pdf work that means
deleted work is still on disk, and the folder grows forever. Going to Settings → Data Controls → Manage
Files by hand is easy to forget. Goal: leftovers disappear with no manual step.

## Goals / non-goals / anti-goals
- Goal: every `./stack start` removes files that nothing references any more, then compacts the
  databases so deleted text doesn't linger in free pages. Plus `./stack purge` to do it on demand.
- Non-goal (owner's call 2026-12-02, "files only"): deleting old chats. Chats the owner keeps are never
  touched. Can be added later (e.g. "chats older than N days").
- Anti-goals — a failure even if it "works": deleting a file something still uses (a chat, Knowledge
  collection, channel, note, folder or model); blocking the owner from using the app because cleanup
  failed; writing filenames (which can themselves be sensitive) into any log or terminal output;
  touching the DB or the search index while Open WebUI is running.

## Approaches considered (owner picked A)
- **A. On `./stack start`, before Open WebUI launches** — `start` always runs after a reboot, update or
  LM Studio restart, so nobody has to remember; Open WebUI is down, so deleting and compacting is safe.
  Costs a few seconds per start. **Picked.**
- B. On `./stack stop` — skipped when the Mac just shuts down.
- C. Daily timer through Open WebUI's API while it runs — needs an admin API key in `.env` (second
  secret) and can't compact while the app runs.

## Decided
- **When:** in `cmd_start`, only when Open WebUI is about to be spawned (not already running), after the
  existing checks and the port checks, before `spawn openwebui`. `./stack purge` does the same on
  demand and refuses while Open WebUI runs ("stop it first: ./stack stop").
- **What counts as unused (keep-rule, conservative):** a file is kept if it is linked in `chat_file`,
  `knowledge_file` or `channel_file` **and that link's parent row (chat / knowledge / channel) still
  exists**, **or** its id string appears anywhere in the JSON/text of `chat` (the chat body), `note`,
  `folder`, `message` or `model` rows. Everything else is unused. When unsure, keep. The rule lives in
  one place (one SQL file) used by both the purge and `status`.
  *Why the parent check (builder-check finding, verified read-only):* the link tables declare
  `ON DELETE CASCADE`, but Open WebUI never turns on `PRAGMA foreign_keys` (`internal/db.py`) and
  `delete_chat_by_id` never deletes `chat_file` rows — so a deleted chat leaves its link rows behind, and
  a literal "linked" rule would keep every file forever.
- **Dangling link rows** (`chat_file` / `knowledge_file` / `channel_file` rows whose parent is gone) are
  deleted in the same run — they hold only ids, but leaving them would make the keep-rule depend on the
  parent check forever.
- **How it deletes:** a small Python script run with the venv's Python and the same clean environment
  as Open WebUI (`env -i`, `.env` loaded inside), calling Open WebUI's own code — the same three steps
  its file-delete endpoint does for a file with no Knowledge links: `Files.delete_file_by_id`,
  `Storage.delete_file(file.path)`, vector-DB `delete_collection(f'file-{id}')` (Open WebUI's own `delete(collection_name=…)` deletes nothing — see Stage 0 section).
- **Self-healing sweeps** (a crash mid-delete must not leave orphans forever): also remove upload files
  on disk whose id has no `file` row, and `file-<id>` search collections whose id has no `file` row.
- **Vector files on disk count too** (embeddings can partly reveal their text): each Chroma collection
  has a segment directory `vector_db/<segment-uuid>/` beside `chroma.sqlite3` (verified: 2 collections,
  2 directories). After deleting collections, remove any `vector_db/<uuid>/` directory that no row in
  Chroma's `segments` table references; a test asserts no leftover directory after a purge. Only
  directories named like a UUID are ever removed.
- **Compact:** after deleting, `VACUUM` then checkpoint (`wal_checkpoint(TRUNCATE)`) `webui.db` and the vector store's
  `chroma.sqlite3`, so deleted text is gone from free pages. On every run (owner decision 2026-12-13, "compact every start":
  text of chats deleted without files must not linger either; ~2 s per start at current DB sizes).
- **Output:** one line, e.g. `purge: removed 3 files (12.4 MB)`; ids only in `logs/purge.log`, never
  filenames. Nothing printed when there was nothing to do.
- **Failure:** a cleanup error never blocks `start` — print `WARNING: file cleanup failed, see
  logs/purge.log` and continue launching. `./stack purge` exits non-zero on error.
- **`status`:** reads the same SQL read-only and, if unused files exist while Open WebUI runs, prints
  `note: N unused files (X MB) will be removed at the next ./stack start` (wording updated 2026-12-13: also counts never-sent uploads).
- Same privacy rules as the rest of `stack`: loopback only, nothing leaves the laptop, `.env` never
  printed, tests use made-up data only.

## Left to the builder
- Exact SQL for the keep-rule (verify every referencing column against the real 0.13.5 schema and
  source, read-only; the list above is the minimum).
- How the script imports Open WebUI without starting the server (import cost, migrations on import).
- How tests exercise the Python purge (a temp `DATA_DIR` seeded by Open WebUI's own models is the
  preferred route; fakes only where unavoidable).

## Stage 0 findings and planning decisions (2026-12-13, verified read-only against 0.13.5)
- **Chat history now lives in `chat_message`** (one row per message, `files`/`sources`/`content`/`output`/
  `meta`/`data` JSON). `delete_chat_by_id` (models/chats.py:2931-2947) deletes a chat's `chat_message`
  rows but **not** its `chat_file` rows; `PRAGMA foreign_keys` is never enabled — parent check stays.
- **Open WebUI's own file delete leaves the search index behind:** routers/files.py:1087 calls
  `VECTOR_DB_CLIENT.delete(collection_name=f'file-{id}')` with no ids/filter, which deletes nothing
  (retrieval/vector/dbs/chroma.py:188-205). The purge uses `VECTOR_DB_CLIENT.delete_collection(...)`
  (chroma.py:72), and the sweep also removes `file-<id>` collections left by files the owner deleted in
  the UI.
- **Keep-rule text scan** (any of these columns contains the id string): `chat.chat, chat.meta`;
  `chat_message.content, output, files, sources, embeds, meta, data`; `note.data, meta`;
  `folder.items, meta, data`; `message.content, data, meta`; `model.params, meta`;
  `knowledge.data, meta`; `user.profile_image_url, profile_banner_image_url, info, settings`;
  `config.value`; `prompt.content, data, meta`; `skill.content, data, meta`; `memory.content, meta`;
  `shared_chat.chat`; `model_history.snapshot`, `prompt_history.snapshot`, `skill_history.snapshot`,
  `tool_history.snapshot`, `function_history.snapshot` (a history entry can be restored as the live item);
  live `tool.content, specs, meta, valves` and `function.content, meta, valves`.
  **Not scanned: `feedback`** (snapshots of rated chats) — scanning it would keep files of deleted chats
  forever, against this module's goal (owner decision 2026-12-13, O1-A).
  Link checks run first so text scans only run for files no live link keeps.
- **Order per file:** search index → upload → `file` row last, so a crash leaves the row and the next run
  retries (the sweeps catch anything else).
- **Running Open WebUI's code outside the server** needs `FROM_INIT_PY=true` (as `open-webui serve`
  sets; with `DATA_DIR` set it moves nothing) and the `.env`; importing `open_webui.config` runs the same
  DB migrations the server runs at start (measured: ~2.4 s, temp data dir).
- **No filenames anywhere:** the script sends all library output to /dev/null and writes its own log
  lines (ids, uuid prefixes, step + exception class only).
- **Output:** `purge: removed N files (X.X MB), M search indexes`, printed only when N + M > 0.
- **`status` note** printed whenever N > 0 (Open WebUI up or not); an unreadable or partial DB prints
  nothing for this line (the settings check already warns).
- **Callers touched (exhaustive grep, Stage 0):** `db_offbox` (stack:120, called at stack:195 in
  `cmd_start`, stack:282 in `cmd_status`) — its read loop moves into a shared `db_ro`, behaviour
  unchanged, covered by the existing `test_db_*` tests; `spawn` (stack:74, callers tika and openwebui
  launches) — its clean-env prefix becomes shared with the purge, covered by the env-dump tests;
  `cmd_start` (stack:189), `cmd_status` (stack:250), `cmd_logs`, `usage`, dispatch — extended.
  `tests/test_stack.sh:81,84` match the usage text against `*init*start*stop*status*logs*` — the new
  string still matches. `tests/` has no other caller.
- **Compaction order:** `VACUUM` first, then `PRAGMA wal_checkpoint(TRUNCATE)` — in WAL mode the other
  order leaves the old pages (deleted text) in the main file (Stage 2 R2, measured).
- **Chroma's `delete_collection`** removes the collection's rows (embeddings, queue, fts) but not its
  `vector_db/<segment-uuid>/` directory — the directory sweep is required (Stage 2, measured).
- **Stage 3 additions (2026-12-13):**
  - *Vector-dir sweep guard:* never remove a dir whose name is in `segments.id` or `collections.id`; run
    the sweep only if at least one VECTOR segment id matches an existing dir (proves the layout). Chroma
    1.5.9 silently rebuilds a deleted index dir from an almost-empty queue, so a wrong sweep would lose
    search without any error — tests assert every live VECTOR segment dir survives.
  - *One run at a time:* `start` and `purge` take `run/stack.lock` (mechanism superseded by the Codex
    addition below: macOS `lockf` kernel lock) before the running checks, released on exit. Otherwise a second
    `start` could purge while the first launches Open WebUI.
  - *Compaction* runs on every run (owner's "compact every start" decision), so a failed or interrupted
    compaction is retried at the next start; no marker file. A per-file error logs `ERROR`, continues with
    the next file, still compacts, and the run exits 1.
  - *Backends:* `purge.py` aborts (exit 1, nothing deleted) unless `VECTOR_DB` is `chroma` and
    `STORAGE_PROVIDER` is `local` — the sweeps assume both.
- **Codex additions (2026-12-13):** lock via macOS `lockf` (kernel lock, freed on exit — no stale
  files); release Open WebUI's engines and the Chroma client before `VACUUM`; the vector-dir layout proof
  is taken before any delete; an upload shared by a kept row is never deleted; a non-regular upload is a
  per-file error; `CHROMA_HTTP_HOST` must be empty (checked before import). This module **supersedes**
  Module 2's "the stack never writes `webui.db`" — only `purge.py`, only while Open WebUI is stopped.
- **Stage 3 round 2 additions (2026-12-13):** Chroma's full-text index keeps deleted chunks in
  `embedding_fulltext_search_data` until an FTS `'optimize'` — run before `VACUUM` (measured: 832 KB → 128 B);
  compaction connections use `temp_store=MEMORY`; `purge.py` refuses unless the installed Open WebUI is
  exactly 0.13.5 (keep-rule verified only for it; re-verify on upgrade); pending Knowledge uploads
  (`meta.data.knowledge_id` of a live knowledge) are kept; the vector dir is `CHROMA_DATA_PATH`.
- **Stage 3 round 3 (2026-12-13):** `purge.py` logs `started` first and arms `signal.alarm(120)` with no
  handler — a locked `chroma.sqlite3` makes Chroma wait forever in native code (Ctrl-C ignored, measured);
  being killed is crash-safe and `start` then warns and continues. A sweep whose comparison set can't be
  read is skipped, never run against an empty set.
