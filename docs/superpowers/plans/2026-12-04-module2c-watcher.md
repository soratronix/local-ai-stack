# Module 2c — LM Studio watcher Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `./stack start` also runs a background watcher that, every 60 s, puts back LM Studio's server and the embedding model if an LM Studio restart dropped them.

**Architecture:** `start`'s LM Studio block moves into one function `lms_ensure`, used by both `start` and a hidden `stack _watch` loop. The loop is a third managed service (`run/watcher.pid`, `logs/watcher.log`, stopped by `stop`, a `status` row). It acts only while the LM Studio app runs and Bionic doesn't.

**Tech Stack:** bash 3.2 (macOS `/bin/bash`), LM Studio `lms` CLI, the existing fakes.

**Spec:** `docs/design/02c-lmstudio-watcher.md` (incl. "Settled during planning"). Index: `docs/design/00-index.md`. Conventions: Global Constraints of `docs/superpowers/plans/2026-11-27-module1-core.md` and `docs/superpowers/plans/2026-12-02-module2-documents.md` (bash 3.2, `set -e` pitfalls, bare-name `lms`/`pgrep`/`curl`/`lsof`, test paths under `$STACK_HOME`).

## Global Constraints

- `WATCH_SECS="${STACK_WATCH_SECS:-60}"` global next to `STACK_WAIT_SECS`.
- Watcher command line: `"$STACK_HOME/stack" _watch` (hidden: not in `usage`, which stays `usage: ./stack init|start|stop|status|logs <svc>`). Live-PID match for name `watcher`: command contains `"$STACK_HOME/stack _watch"`.
- The watcher is **not** launched through `spawn` (which empties the environment, losing `PATH` to `lms` and the test fakes): `nohup "$STACK_HOME/stack" _watch >>logs/watcher.log 2>&1 &`, `$!` → `run/watcher.pid`. It never sources `.env`.
- App detection: `pgrep -x "LM Studio"` (the real main process is named exactly `LM Studio`, verified). Skip a tick when it fails, or when `pgrep -x Bionic` succeeds.
- Log line format (watcher writes it itself to `logs/watcher.log`): `YYYY-MM-DD HH:MM:SS <message>` via `date "+%F %T"`, one line per stack message (`LM Studio server started`, `embedding model loaded`, or a `die` message); raw `lms` output never reaches the log; nothing is written on a tick with nothing to do.
- Never: change LM Studio settings, stop LM Studio, launch LM Studio when the app isn't running.
- **Every test assertion must end in `|| fail "<reason>"`** (the harness runs with `set -u` only, no `set -e`; a bare `! grep …`, `[ … ]` or `! logged …` followed by another command — e.g. `run_stack stop` — silently loses its failure; Codex reproduced this). The plan's test steps list assertions in short form; the implementer writes each with `|| fail`, as the existing tests do.
- No git (owner). Tests use temp dirs only; never `./stack` against the real install except in Task 2.

## Review Focus

1. **Watcher outlives a test or `./stack stop`** → stray `sleep`/watcher processes. Expect: `stop` kills it and no `sleep` child is left (`test_stop_kills_watcher`).
2. **A long-running watcher hits the `$SECONDS` timeout immediately** (it counts from script start). Expect: the wait in `lms_ensure` is measured from its own call (`test_watcher_restarts_server`, which runs the loop well past `STACK_WAIT_SECS`).
3. **Owner quit LM Studio on purpose** → the watcher must not relaunch it (`test_watcher_idle_when_app_closed`).
4. **LM Studio set to listen beyond the laptop** while the watcher runs → no load, a log line (`test_watcher_refuses_wildcard`).
5. **Other tests polluted by a background watcher** calling the `lms`/`curl` fakes (Stage 0: `count_log '^lms load '`, `curls_after_start`). Expect: `setup` exports `STACK_WATCH_SECS=3600`, so watchers in other tests never tick.

---

### Task 1: `lms_ensure` + the watcher service

**Files:**
- Modify: `stack` (globals; new `lms_ensure`, `cmd_watch`; `pid_live`; `cmd_start`; `cmd_stop` unchanged logic; `cmd_status`; `cmd_logs`; dispatch)
- Modify: `tests/fakes/pgrep`, `tests/fakes/lms`, `tests/test_stack.sh`
- Modify: `README.md` (one bullet, the `logs` line and the `stop` line)

**Interfaces:**
- Produces:
  - `lms_ensure` — exactly `start`'s current LM Studio block (`stack:160-170`: server start + wait, loopback check on 1234, `lms ps`, `lms load "$EMB" -y`), with these changes:
    - the wait uses `local t0=$SECONDS` and `[ $((SECONDS - t0)) -lt "$STACK_WAIT_SECS" ]` (not script-start `$SECONDS`);
    - `lms server start --port 1234 --bind 127.0.0.1 >/dev/null || die "lms server start failed"` and `lms load "$EMB" -y >/dev/null || die "lms load failed"` — explicit `|| die` because errexit is OFF inside the watcher's `$( ( … ) ) || true` (verified on bash 3.2), and stdout to /dev/null so only the stack's own messages remain (spec: one line per action);
    - after the server answers it prints `LM Studio server started`; after a successful load it prints `embedding model loaded`.
    `die` prints to stdout, so in the watcher's subshell it ends only that tick and its message is logged.
  - `cmd_watch` (dispatched as `_watch`) — at entry `mkdir -p logs` (init never creates it; a failed append would kill the loop under `set -e`) and `local sp=`; `trap 'kill "${sp:-}" 2>/dev/null || true; exit 0' TERM`; loop forever: `sleep "$WATCH_SECS" & sp=$!; wait "$sp"; sp=`; skip the tick unless `pgrep -x "LM Studio" >/dev/null && ! pgrep -x Bionic >/dev/null` (real `pgrep` prints PIDs; the watcher's stdout is the log, so both must be silenced); `out=$( (lms_ensure) 2>/dev/null ) || true` (stdout only: the stack's messages and `die` messages); if `out` non-empty, append each line as `"$(date '+%F %T') <line>"` **explicitly to `logs/watcher.log`** (not via stdout, so a directly-run loop also logs). Add `# ponytail: a stop mid-tick can leave that tick's subshell running until its lms calls return (at most STACK_WAIT_SECS + one model load); harmless. If the app quits between the pgrep gate and an lms call, lms could reopen it — accepted, the window is seconds.`
  - `pid_live FILE watcher` — new arm: `watcher) case $cmd in *"$STACK_HOME/stack _watch"*) return 0 ;; esac ;;`.
  - `cmd_start`: replace the block with `lms_ensure`; add `need_watch` like `need_tika` (`pid_live run/watcher.pid watcher` → `echo "watcher already running"`), launch per Global Constraints after the other spawns, include `watcher` in `spawned` so the existing early-exit loop checks it.
  - `cmd_status`: row after `tika`: `printf '%-10s %-8s %s\n' watcher "$w" "re-loads the embedding model if LM Studio drops it (every ${WATCH_SECS}s)"`, `w` = `up` if `pid_live run/watcher.pid watcher` else `down`.
  - `cmd_logs`: `openwebui|tika|watcher)`.

- [ ] **Step 1: Fake + test setup**
  - `tests/fakes/pgrep`: keep the log line; decide on the last argument: `Bionic` → succeed iff `FAKE_BIONIC=1`; `LM Studio` → succeed iff `FAKE_LMSTUDIO_APP=1`; anything else → exit 1. On success print a fake PID (`echo 4242`), like the real one.
  - `tests/fakes/lms`: `load` and `server start` also print `fake-lms-noise` on stdout and `fake-lms-err` on stderr, like the chatty real CLI (verified inert for the 48 existing tests by Stage 3).
  - Helper `log_only PATTERN...` — fails the test itself: runs `grep -vxE "[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} (PATTERN1|PATTERN2…)" "$STACK_HOME/logs/watcher.log"`; exit 0 (an unexpected line exists) → `fail "unexpected watcher log line: <line>"`; exit ≥2 (grep error, e.g. no log) → `fail`; only exit 1 passes.
  - `setup()`: `export STACK_WATCH_SECS=3600`; extend the EXIT trap with `pkill -f "$T/stack_home/stack _watch" 2>/dev/null;`. Same in `test_without_stack_home_env`'s own trap for `$t/stack _watch`.
  - `no_launch`: also `[ ! -e "$STACK_HOME/run/watcher.pid" ]`.
  - Helper `wait_count PATTERN N [secs=8]`: poll `count_log PATTERN` until ≥ N, else `fail "timed out: PATTERN < N"`.
  - Helper `wait_grep PATTERN FILE [secs=8]`: poll `grep -Eq PATTERN FILE` until it matches, else `fail`. (The fake logs the `lms` call before the watcher appends its line — never grep the log once right after `wait_count`.)
  - **Tests must call `/usr/bin/pgrep` / `/usr/bin/pkill` by absolute path** — the fake `pgrep` is first on `PATH` and answers only for Bionic / LM Studio.
  - Every test that starts a watcher with `STACK_WATCH_SECS=1` ends with `run_stack stop` (the EXIT trap's `pkill` doesn't wait, so a mid-tick watcher could recreate files in `$T` while `rm -rf` runs).

- [ ] **Step 2: Write the failing tests** (all paths `"$STACK_HOME/…"`):
  - `test_start_launches_watcher`: `init_env; start_ok` → `run/watcher.pid` exists; `ps -p "$(cat …/run/watcher.pid)" -o command=` contains `stack _watch`; `run_stack status` → `out_re '^watcher +up'`; second `start_ok` → `out_has 'watcher already running'`.
  - `test_watcher_reloads_embedding`: `init_env; export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1; start_ok; rm -f "$HOME/state/emb"; wait_count '^lms load ' 2; wait_grep '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} embedding model loaded$' "$STACK_HOME/logs/watcher.log"`; then `log_only 'embedding model loaded'` (catches raw lms output or a pgrep PID); `run_stack stop`.
  - `test_watcher_restarts_server`: `init_env; export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 STACK_WAIT_SECS=3 FAKE_LMS_READY_AFTER=2` (exported **before** start, so the watcher inherits it: after each `lms server start` the server answers only on the 2nd poll, forcing one pass through the wait-loop body); `start_ok; sleep 4` (the watcher is now older than `STACK_WAIT_SECS`); `rm -f "$HOME/state/up.1234" "$HOME/state/emb"; wait_count '^lms server start' 2; wait_count '^lms load ' 2; wait_grep 'LM Studio server started' "$STACK_HOME/logs/watcher.log"`; `! grep -q 'did not answer' "$STACK_HOME/logs/watcher.log"` (script-start `$SECONDS` would log that); `log_only 'LM Studio server started' 'embedding model loaded'`; `run_stack stop`.
  - `test_watcher_idle_when_app_closed`: `init_env; export STACK_WATCH_SECS=1; start_ok; rm -f "$HOME/state/emb" "$HOME/state/up.1234"; n=$(count_log '^pgrep -x LM Studio'); wait_count '^pgrep -x LM Studio' $((n + 2))` (baseline after the removal, then two more ticks — so the first tick's `lms` calls, if any, are logged before the check; the count is already ~2 when the files are removed because `start` sleeps 2 s); and it did nothing: `count_log '^lms load '` is 1 and `count_log '^lms server start'` is 1; `[ ! -s "$STACK_HOME/logs/watcher.log" ]` (nothing written on an idle tick); `run_stack stop`.
  - `test_watcher_idle_with_bionic`: `init_env`; run the loop directly (start would refuse with Bionic): `mkdir -p "$STACK_HOME/logs"; FAKE_BIONIC=1 FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 "$STACK_HOME/stack" _watch >>"$STACK_HOME/logs/watcher.log" 2>&1 & p=$!;` (stdout/stderr to the log exactly as `nohup` does in real use, so a leaked Bionic PID would land there); wait_count '^pgrep -x Bionic' 2; kill -0 "$p" || fail "watcher died"; kill "$p"; wait "$p" 2>/dev/null` → `! logged '^lms '` and `[ ! -s "$STACK_HOME/logs/watcher.log" ]`.
  - `test_watcher_refuses_wildcard`: `init_env; export FAKE_LMSTUDIO_APP=1 STACK_WATCH_SECS=1 FAKE_UP_PORTS=1234 FAKE_LSOF_PORT=1234 FAKE_LSOF="$HEADER$NL$LMS_WILD"`; run the loop directly in the background as above, **with the same `>>"$STACK_HOME/logs/watcher.log" 2>&1` redirect**; `wait_grep 'listens beyond this laptop' "$STACK_HOME/logs/watcher.log"`; `kill -0 "$p" || fail "watcher died"`; kill it → `! logged '^lms load '`; `log_only 'LM Studio listens beyond this laptop .*'`.
  - `test_stop_kills_watcher`: `init_env; start_ok; p=$(cat "$STACK_HOME/run/watcher.pid"); ` then poll up to 2 s for `sp=$(/usr/bin/pgrep -P "$p" sleep)` to be non-empty (else `fail "no sleep child"`); `run_stack stop` → `! kill -0 "$p"`; no `run/watcher.pid`; `! /usr/bin/pgrep -f "$STACK_HOME/stack _watch"`; poll up to 2 s until `! kill -0 "$sp"` (a killed sleep can linger briefly as a zombie).
  - Extend: `test_status_survives_no_listeners` (`watcher` in the down loop), `test_status_up_when_running` (`out_re '^watcher +up'`), `test_foreign_pid_is_not_killed` (same `sleep 30` PID also in `run/watcher.pid`; status `^watcher +down`; still alive after stop), `test_logs_tika` sibling `test_logs_watcher`. Also `test_garbage_pid_file`: add `watcher` to its service loop.

- [ ] **Step 3: Run and watch them fail**
  Run: `/bin/bash tests/test_stack.sh` — the 44 untouched existing tests PASS (Step 1's setup/fake/`no_launch` changes are inert on the old code); the 4 extended tests (`status_survives_no_listeners`, `status_up_when_running`, `foreign_pid_is_not_killed`, `garbage_pid_file`) and every new test FAIL.

- [ ] **Step 4: Implement** per the Interfaces block. README: `./stack logs openwebui|tika|watcher`; the `stop` line says it stops Open WebUI, Tika and the watcher; one bullet: "`start` also runs a watcher: every 60 s, if LM Studio is open but its server or the embedding model is gone (e.g. after an update), it puts them back. It doesn't open LM Studio when it's closed (it checks first) and never changes its settings."

- [ ] **Step 5: Full suite**
  Run: `/bin/bash tests/test_stack.sh` → every test PASS, exit 0, `/usr/bin/pgrep -fl '/tmp\.[^/]*/((stack_home/)?stack _watch|fakes/)'` empty afterwards (scoped to test temp dirs — the owner's real watcher may be running).

---

### Task 2: Live gate (orchestrator; no product code)

- [ ] `./stack stop && ./stack start` → `status` shows `watcher up`, no WARNING; between ticks `ps` shows exactly one `stack _watch` (a tick forks subshells with the same command line), and it is the PID in `run/watcher.pid`.
- [ ] `lms unload text-embedding-nomic-embed-text-v1.5` (owner-approved by this design; the stack itself never unloads) → within ~70 s `lms ps` lists it again and `logs/watcher.log` has one timestamped `embedding model loaded` line.
- [ ] `./stack stop` → no `stack _watch` process, LM Studio untouched (`lms ps` still lists the model); `./stack start` again.
