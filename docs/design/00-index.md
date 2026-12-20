# Local Private AI Stack — Design Index

Date: 2026-11-27 · Status: design, awaiting owner approval

## Why
The owner analyses **sensitive** PowerPoint, Excel and PDF files with local models and needs them
never to leave the laptop. Today that happens in Bionic / LM Studio. This stack puts one private
web front end (Open WebUI) over the models the owner already has (LM Studio + splash), adds document
reading, document search, web search, and a sandbox that can calculate on spreadsheets and
generate Word/PowerPoint/PDF files. It is meant to replace Bionic for this work.

## Goals
- Chat with every LM Studio model **and** both splash servers (Flash-Next, Bonsai) from one UI.
- Upload pptx / xlsx / pdf / docx, ask questions, get answers grounded in the files.
- Real calculations on Excel data and generation of docx / pptx / pdf files, in a sandbox.
- Web search when the owner explicitly turns it on for a chat.
- Start / stop / check everything without Docker, except the sandbox.

## Non-goals
- Cleaning up the duplicate models between Ollama and LM Studio (separate job later).
- Changing pi's setup — pi keeps using Ollama.
- Access from other devices on the network, multi-machine, cloud models.
- Auto-start at login (add later only if the owner asks).

## Anti-goals (failure even if it "works")
- Any document content, chat, or embedding leaving the laptop (web-search queries the owner
  enables are the one accepted exception, and only per chat).
- Any service listening on a non-loopback address.
- A second copy of a chat or embedding model already in LM Studio.
- The model being able to read or change files outside the sandbox's own folder.

## Data at rest
Uploaded files and their indexes stay in `~/local-ai-stack/openwebui/data` and the sandbox's Docker
volume until the owner deletes them in the UI. Time Machine backs up to a
local drive, treated like the owner's other local files; `~/local-ai-stack` is outside
the OneDrive folder, so nothing is synced to the cloud. No purge command for now (add if asked).
Note: LM Studio's own server config (`~/.lmstudio/.internal/http-server-config.json`) has
`"logSensitiveData": true`, so prompts are also written to LM Studio's local logs. Local only; the
owner can switch it off in LM Studio. The stack doesn't change it. Docker Desktop's usage statistics
should be switched off in its settings (owner action, Module 4).

## Hard constraints (found on this machine, 2026-11-27)
- macOS 26.7.1, Apple M5 Max, 128 GB unified memory, **no NVIDIA** — Docker cannot use the GPU, so
  nothing model-related runs in Docker.
- Docker Desktop installed but not running; Java not installed; Homebrew, uv, Python 3.12 available.
- Ports: the owner's ports registry is the source of truth
  (3000/8000/8001/5173/8080 are used by other projects). splash moved to 8050 (Flash-Next) and 8051
  (Bonsai) on 2026-11-27. This stack's rows: `local-ai-stack` (8060, 8061, 8062, 8063, 8070, 8888; 9998 freed 2026-12-19) and
  `local-ai-stack (tests)` (8064-8069, reserved for tests that need a real port).
- Bionic and LM Studio fight over the same local engine when both run — the owner quits Bionic
  while using this stack.
- Open WebUI supports Python 3.11/3.12 only (not 3.13).

## Approaches considered
| | Approach | Trade-off | Verdict |
|---|---|---|---|
| A | Everything native, incl. Open Terminal | No Docker at all, but the model can run commands against the owner's real files | Rejected: breaks the privacy anti-goal |
| **B** | **Everything native except Open Terminal in Docker** | One container; everything else is plain Mac programs | **Chosen by owner** |
| C | Support services in Docker (closest to the 2GuysTek blog) | Easiest install; Docker Desktop must always run | Rejected: owner wants to manage without Docker |

Dropped from the original task: **Qdrant** and **Infinity** (owner decision after Fable review —
Open WebUI's built-in vector store and reranker replace them), **Ollama** (would duplicate models; Open WebUI uses LM Studio + splash
instead) and **pulling `mxbai-embed-large`** (LM Studio's existing `nomic-embed-text-v1.5` is used).

## Layout
Everything lives in `~/local-ai-stack/`:
```
~/local-ai-stack/
  .env                 secrets + settings (chmod 600)
  stack                one script: start | stop | status | logs <svc>
  logs/                one log file per service
  docs/design/         these files
  openwebui/  searxng/  terminal/   per-service venv / data
```

## Ports (all bound to 127.0.0.1)
| Service | Port | Runs as |
|---|---|---|
| Open WebUI | 8060 | native (uv venv, Python 3.12) |
| LM Studio server | 1234 | existing, started headless with `lms server start` |
| splash (Qwen4 default) | 8050 | existing, owner starts it |
| splash Bonsai | 8051 | existing, owner starts it |
| Docling (docling-serve) | 8070 | native (`docling/.venv`), replaced Tika (9998) 2026-12-19 |
| SearXNG | 8888 | native (venv) |
| Open Terminal | 8061 → container 8000 | Docker (module 4, planned) |
| Browser tool (Playwright MCP) | 8062 | native (node, `browser/`) |
| Stack Chrome (remote debugging) | 8063 | Google Chrome, own profile `browser/profile` |
| Tests (reserved) | 8064-8069 | only while a test runs |

## Modules (build in this order, one at a time — plan, build, verify, then the next)
| # | Module | File | Status |
|---|---|---|---|
| 1 | Core: Open WebUI + LM Studio + splash + `stack` script | [01-core.md](01-core.md) | designed |
| 2 | Documents: Tika, built-in vector store + reranker | [02-documents.md](02-documents.md) | built 2026-12-02 (48 tests); owner gate passed 2026-12-13 |
| 2b | Automatic file cleanup (deleted-chat files) | [02b-file-cleanup.md](02b-file-cleanup.md) | built 2026-12-13 (72 + 25 tests, live-gated) |
| 2c | LM Studio watcher (re-load embedding model) | [02c-lmstudio-watcher.md](02c-lmstudio-watcher.md) | built 2026-12-13 (56 tests, live-gated) |
| 2d | Page numbers in citations (Docling) | [02d-docling-page-citations.md](02d-docling-page-citations.md) | built + live-gated 2026-12-19 (105 + 27 + 25 tests), commit `bd3878a` |
| 2d.1 | Docling hardening (OCR params warning, Open WebUI version pin, exact patching, start waits) | [02d1-docling-hardening.md](02d1-docling-hardening.md) | built + live-gated 2026-12-20 (118 + 27 + 25 tests) |
| 3 | Web search: SearXNG | [03-websearch.md](03-websearch.md) | built + live-gated 2026-12-14 (84 + 25 tests) |
| 3b | Live browser: Playwright MCP + real Chrome | [03b-live-browser.md](03b-live-browser.md) | built + live-gated 2026-12-16 (99 tests), commit `62d0d81` |
| 4 | Sandbox: Open Terminal (Docker) | [04-sandbox.md](04-sandbox.md) | designed |

Each module's "Done when" is its test gate; a module is not finished until its checks pass.
