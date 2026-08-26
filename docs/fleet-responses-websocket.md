# Fleet Responses WebSocket maintenance

This runbook maintains the canonical fork branch `fleet/responses-websocket` and stages it across the fleet. It is deliberately separate from any live Hermes checkout.

## Repository and remote contract

Use a clean maintenance clone or worktree, never DJR's or M5's running checkout.

```text
origin  https://github.com/NousResearch/hermes-agent.git  # authoritative upstream
fork    git@github.com:duoglas/hermes-agent.git           # maintained fork
branch  fleet/responses-websocket                         # canonical WS branch
```

Verify before doing anything:

```bash
git remote -v
git status --short --branch
git worktree list --porcelain
scripts/fleet-ws-upgrade-check.sh --repo . --status
```

The check script's status mode is read-only. It does not fetch, switch branches, edit configuration, restart Hermes, or deploy.

## Preserve dirty trees

A dirty live checkout is evidence to preserve, not a problem to clean up.

1. Record its path, branch, HEAD, tracked modifications, and untracked files:
   ```bash
   git -C /path/to/live rev-parse HEAD
   git -C /path/to/live status --short --branch
   git -C /path/to/live worktree list --porcelain
   ```
2. Do **not** stash, reset, clean, pull, rebase, or switch the live checkout.
3. Perform maintenance in a separate clone or worktree rooted outside the live path.
4. Re-run the same HEAD/status commands after maintenance and compare them byte-for-byte.

## Rebase the canonical branch

First prove rebase feasibility without touching the maintenance checkout:

```bash
scripts/fleet-ws-upgrade-check.sh --repo /path/to/maintenance-clone --dry-run
```

`--dry-run` creates a temporary no-hardlink clone, fetches `origin/main` only inside that clone, rebases a temporary copy of `fleet/responses-websocket`, runs `git diff --check`, and deletes the temporary clone on exit.

When the dry-run passes, update the real maintenance branch explicitly:

```bash
git fetch origin main
git switch fleet/responses-websocket
git status --short --branch                  # must be clean
git branch "backup/fleet-responses-ws-$(date +%Y%m%d-%H%M%S)"
git rebase origin/main
```

Conflict rules:

- Preserve current upstream behavior; apply only the WS behavior required by focused tests.
- Keep the consumer ChatGPT Codex wire guard that removes `prompt_cache_retention` at the final wire boundary, including nested `extra_body` values.
- Preserve the SDK transform bypass while keeping the retention guard ahead of it.
- Never add SSE fallback after `response.create` may have been sent. Only a proven pre-send failure in `responses_transport: auto` may fall back.
- Resolve production conflicts with a focused failing test first, then the minimal fix, then rerun the focused suite.

Do not push until every gate below passes and a human has reviewed the rewritten commit range.

## Required gates

From the maintenance checkout:

```bash
uv run pytest -q \
  tests/agent/test_codex_responses_ws_transport.py \
  tests/hermes_cli/test_user_providers_model_switch.py \
  tests/run_agent/test_run_agent_codex_responses.py \
  tests/cron/test_scheduler.py \
  tests/gateway/test_api_server.py \
  tests/hermes_cli/test_tui_resume_flow.py \
  tests/scripts/test_fleet_ws_upgrade_check.py
uv run ruff check \
  agent/codex_responses_ws_transport.py \
  agent/codex_runtime.py \
  agent/error_classifier.py \
  hermes_cli/runtime_provider.py \
  tests/agent/test_codex_responses_ws_transport.py \
  tests/run_agent/test_run_agent_codex_responses.py \
  tests/scripts/test_fleet_ws_upgrade_check.py
uv run python -m compileall -q \
  agent/codex_responses_ws_transport.py \
  agent/codex_runtime.py \
  agent/error_classifier.py \
  hermes_cli/runtime_provider.py
git diff --check origin/main...HEAD
git log --oneline --reverse origin/main..HEAD
git diff --stat origin/main...HEAD
```

The branch/manual GitHub Actions workflow `.github/workflows/fleet-responses-websocket.yml` repeats the focused tests and static gates after the branch is pushed, or when manually dispatched.

## Staged deployment: DJR, then M5

A branch update is not deployment authorization. Use separate, explicit approval for each node.

### Stage 1: DJR canary

1. Capture DJR's live HEAD/status and current service/process identity.
2. Prepare a **new clean release checkout** at the approved canonical SHA. Do not reuse or edit the running checkout.
3. Copy only approved configuration references; do not copy Git state, caches, or unreviewed dirty files.
4. Run the focused gates in the release checkout.
5. Restart only DJR's explicitly named Hermes service/process under a separate deployment approval.
6. Run the real WS acceptance below and observe at least one normal operating window.
7. If any acceptance item fails, roll DJR back before touching M5.

### Stage 2: M5

Proceed only after DJR is healthy and the exact DJR SHA is recorded.

1. Capture M5's live HEAD/status and service/process identity.
2. Prepare a new clean release checkout at the **same accepted SHA** used on DJR.
3. Run focused gates, perform the separately approved restart, and repeat real WS acceptance.
4. Preserve the prior M5 release checkout until acceptance is complete.

## Real WebSocket acceptance

Use a named custom provider configured with `api_mode`/`transport: codex_responses` and an explicit `responses_transport: websocket` (or `auto` when testing the safe pre-send fallback). Do not use the official consumer Codex backend to validate the generic custom-provider WS path.

Acceptance requires all of the following:

1. A real TLS WebSocket handshake reaches the configured `responses_ws_url` (or derived `/responses` WS endpoint).
2. The server receives exactly one `response.create` for the turn.
3. Text/reasoning deltas stream incrementally and a terminal `response.completed` is consumed successfully.
4. A tool-calling turn completes end to end, with the tool side effect observed exactly once.
5. A `response.cancelled` terminal event exits cleanly rather than hanging.
6. Interrupt/cancel closes the active socket and leaves no stale single-writer state.
7. Consumer Codex requests still omit top-level and nested `prompt_cache_retention`; supported non-consumer endpoints retain it.
8. Logs contain none of:
   - `failed after request start (no automatic replay)`
   - unexpected `rejected by server`
   - duplicate request/tool execution
   - silent SSE fallback while `responses_transport: websocket`

For `auto`, separately force a connection failure before `response.create` and confirm one sticky SSE fallback for that runtime. Then force a failure after `response.create` and confirm Hermes raises without replaying through SSE.

Record node, SHA, provider/model, UTC timestamp, request ID, transport observed, tool used, and result. Never record API keys or authorization headers.

## Rollback

Rollback is a release-pointer/service action, not a history rewrite in a live checkout.

1. Stop rollout; do not advance from DJR to M5.
2. Point the node's release symlink or service definition back to the previously recorded clean release checkout/SHA.
3. Restart only the explicitly approved Hermes service/process.
4. Confirm the old SHA, provider connectivity, one ordinary SSE turn, and one tool turn.
5. Preserve failed-release logs and the rejected SHA for diagnosis.

If the canonical branch itself must be restored, use the recorded backup ref in the maintenance clone and update the fork only after review. Never `reset --hard`, `clean`, or rebase a live checkout.
