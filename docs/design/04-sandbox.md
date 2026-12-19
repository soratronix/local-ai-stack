# Module 4 — Sandbox: Open Terminal (Docker)

## Purpose
A sandbox where the model runs Python on the owner's uploaded spreadsheets (real calculations) and
creates docx / pptx / pdf / xlsx files the owner downloads from the chat. It must not be able to
touch anything else on the Mac. This is the only Docker part of the stack.

## Decisions
- **Image**: `ghcr.io/open-webui/open-terminal`, pinned to the digest pulled at build time.
  The default image already includes python-docx, python-pptx, fpdf, openpyxl, Pillow, matplotlib
  (per Open WebUI's "Create Documents and Files" docs).
- **What isolation rests on** (Fable review, from the image's `entrypoint.sh`): the image's user has
  passwordless sudo, so the model is effectively root **inside** the container. Isolation comes from
  Docker's VM boundary, no host mounts, no Docker socket, and the egress firewall — not from the
  in-container user.
- **Run**: a small `terminal/compose.yml` (one service) so `stack` can `docker compose up -d / down`:
  - port `127.0.0.1:8061:8000` (8061 from the port registry; 8100 is taken by Project NOMAD)
  - `OPEN_TERMINAL_API_KEY` from `.env` (openssl rand -hex 32)
  - **Multi-user mode off** (builder's call, overriding the original task): the owner is the only
    user; multi-user provisioning needs extra privileges ("root in there is within reach of any
    account" per Open Terminal's security docs).
  - Unused features off (on by default in `latest`): `OPEN_TERMINAL_ENABLE_BROWSER=false`,
    `OPEN_TERMINAL_ENABLE_DESKTOP=false`, `OPEN_TERMINAL_ENABLE_AGENTS=false`.
  - one named volume for user storage (mount path per the image's docs, `/home/user` expected —
    builder confirms)
  - limits: `mem_limit: 8g`, `cpus: 4`, `pids_limit: 512`
  - capabilities: `cap_drop: [ALL]` + `cap_add: [NET_ADMIN, SETUID, SETGID, SETPCAP, CHOWN,
    DAC_OVERRIDE, AUDIT_WRITE]` — the entrypoint sets up the firewall through `sudo` and `capsh`
    (which then drops NET_ADMIN permanently). **No** `no-new-privileges` (it disables sudo, so the
    entrypoint exits) and **no** `read_only` root (the firewall rewrites `/etc/resolv.conf`).
  - **no** Docker socket mount, **no** bind mounts of host folders — never relaxed.
  - **no internet from the sandbox**: written literally in `compose.yml` as
    `OPEN_TERMINAL_ALLOWED_DOMAINS: ""` — per the entrypoint, unset means full access and `""` means
    block all outbound. It is **not** passed through from `.env`, so it can't silently end up unset.
    The firewall is iptables inside the container, so it applies to every process including Python.
    Not an `internal: true` network — published ports don't work there. Preinstalled libraries are
    enough; no package installs at run time.
- **Docker Desktop** must be running only for this module; `stack start` skips the terminal with a
  warning if Docker isn't running, and the rest of the stack still starts. The owner switches off
  Docker Desktop's usage statistics in its settings.
- **Open WebUI connection**: Admin → Settings → Integrations → Machines → `+`:
  URL `http://127.0.0.1:8061`, auth Bearer, key = `OPEN_TERMINAL_API_KEY`. (Open WebUI runs natively,
  so it reaches the published port on loopback — not `host.docker.internal`.) The same can be set via
  the documented `MACHINE_CONNECTIONS` env var; the Admin UI is used, and the setting is recorded in `.env`.
- **How files reach the sandbox**: a machine connection's **chat uploads** setting decides where a
  chat attachment goes while that machine is selected. `filesystem` (the default for new connections)
  writes the file into the sandbox's working folder with no text extraction and nothing stored in
  Open WebUI; the model gets the path and opens it with Python. Resulting workflow for the owner:
  - **Terminal selected in the chat** → attachments go into the sandbox (Excel calculations, file
    generation, analysis by code).
  - **Terminal not selected** → attachments go through the document engine (Docling) + document search (Module 2), best for
    reading long pdf / pptx.
- `stack` gains a `terminal` entry; health probe `GET 127.0.0.1:8061/health` → `{"status":"ok"}`.

## Done when (test gate)
1. `./stack status` shows terminal up; `docker port` shows 127.0.0.1:8061 only; container log shows
   "Egress firewall active".
2. `curl 127.0.0.1:8061/health` is ok; a request without the key is rejected.
3. In a chat with the terminal selected: attach a sample xlsx, ask for a sum/average → the model runs
   Python in the sandbox and the number matches the sheet.
4. Ask for a 3-slide pptx summary of a sample pdf → a .pptx appears with a download button and opens
   in Keynote/PowerPoint.
5. From inside the sandbox, all of these fail: `curl -m5 https://example.com`,
   `python3 -c "import urllib.request;urllib.request.urlopen('https://example.com')"`,
   `curl -m5 host.docker.internal:1234`, `curl -m5 host.docker.internal:8060`,
   `curl -m5 host.docker.internal:8050`, `curl -m5 host.docker.internal:8051`; and `ls /Users` shows
   nothing from the Mac.
6. After `./stack stop && ./stack start` (Docker running), the Machines connection in Open WebUI
   still works and user files in the sandbox volume are still there.
