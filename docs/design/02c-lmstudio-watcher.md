# Module 2c — LM Studio watcher (re-load the embedding model automatically)

## Intent
An LM Studio restart (e.g. an auto-update) unloads every model, including the pinned embedding model
`text-embedding-nomic-embed-text-v1.5`. Until someone re-runs `./stack start`, document upload and
search in Open WebUI fail. Owner decision (2026-12-04): a small background job re-loads it automatically.

## Approved design (owner, 2026-12-04)
- `./stack start` also starts a **watcher**, managed like Tika: `run/watcher.pid`, `logs/watcher.log`,
  stopped by `./stack stop`, shown in `status` (`watcher up|down`).
- Every 60 s it repeats `start`'s LM Studio step and nothing else:
  - LM Studio server down but the app running → `lms server start --port 1234 --bind 127.0.0.1`.
  - Embedding model not loaded → `lms load text-embedding-nomic-embed-text-v1.5 -y` (no TTL), same as `start`.
  - LM Studio app not running → do nothing, check again next minute.
- Each action is one timestamped line in `logs/watcher.log`; never prompt or document text.
- Same rules as `start`: refuse to act if LM Studio listens beyond 127.0.0.1 (log it, don't load);
  never change LM Studio's global settings; never stop LM Studio.

## Approaches considered
- **Watcher managed by `stack` (picked):** stops with `./stack stop`, no files outside the project; after a
  reboot nothing runs until `./stack start`, which already re-loads the model.
- macOS LaunchAgent: keeps running after `./stack stop`, installs a plist in `~/Library/LaunchAgents`. Rejected.

## Settled during planning (2026-12-04, orchestrator's calls)
- "LM Studio app running" = `pgrep -x "LM Studio"` succeeds (verified: the app's main process is named
  exactly `LM Studio`). The watcher acts only then, so it never relaunches an app the owner quit
  (`lms server start` could otherwise start LM Studio). `lms status` can't tell app-down from server-down.
- The loop sleeps first, then checks; interval `STACK_WATCH_SECS` (default 60). Tests that don't test the
  watcher set it high so it never fires; the test teardown kills it (the fakes log every `lms`/`curl` call,
  and Stage 0 found tests that count them).

## Left to the builder
- Whether the watcher is a `stack` subcommand run in a loop (e.g. an internal `./stack watch`) or a
  separate script — prefer reusing `stack`'s own LM Studio functions so the logic exists once.
- How "LM Studio app running" is detected (e.g. `lms` reachability vs process check) — verify against
  the installed `lms` CLI.
- Tests with the existing `lms`/`curl` fakes; the 60 s interval overridable for tests.
