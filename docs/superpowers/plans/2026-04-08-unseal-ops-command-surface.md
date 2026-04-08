# Unseal Ops Command Surface Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the current Matrix-shaped `unseal ops` interface with a high-level human/AI-friendly command surface with normalized outputs, semantic sends, and user-targeted DM chat.

**Architecture:** Add a small normalized DTO and formatter layer between runtime reads/sends and CLI rendering. Keep sync daemon, store-backed reads, and immediate sends unchanged at the transport level while replacing the user-facing command parser and output contract.

**Tech Stack:** Zig 0.15.2, existing `src/unseal/runtime/read.zig`, `src/unseal/runtime/send.zig`, `src/unseal/ops.zig`, Matrix store/client helpers, OpenSpec.

---

## File Structure

- Modify: `src/unseal/ops.zig`
  - Replace user-facing command parsing and help
  - Wire new read/send/chat commands
- Create: `src/unseal/runtime/ops_models.zig`
  - Normalized DTOs for room summaries, member summaries, history items, runtime status, and send results
- Create: `src/unseal/runtime/ops_render.zig`
  - Text and JSON renderers for normalized DTOs
- Modify: `src/unseal/runtime/read.zig`
  - Build normalized decrypted-first history/runtime models
- Modify: `src/unseal/runtime/send.zig`
  - Add semantic room-send helpers and chat/DM helpers
- Modify: `src/unseal/matrix/client.zig`
  - Add minimal room creation/invite helpers if DM creation needs direct Matrix APIs
- Modify: `src/unseal/matrix/store.zig`
  - Add any store queries needed for DM discovery or richer history normalization
- Modify: `src/unseal/entry.zig`
  - Keep real CLI wiring aligned with new `ops` parser
- Test: existing tests inside `src/unseal/ops.zig`, `src/unseal/runtime/read.zig`, `src/unseal/runtime/send.zig`, and CLI entry coverage in `src/unseal/entry.zig`

## Task 1: Normalize Read Models

**Files:**
- Create: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/read.zig`
- Test: `src/unseal/runtime/read.zig`

- [ ] **Step 1: Write failing tests for normalized history and runtime status**

Add tests in `src/unseal/runtime/read.zig` for:
- decrypted room history returning parsed message body and encrypted flags
- runtime status returning a single summary view

- [ ] **Step 2: Run read-runtime tests to verify failure**

Run: `zig test src/unseal/main.zig -lc --test-filter "Matrix read runtime helpers"`
Expected: FAIL because normalized helpers/types do not exist yet

- [ ] **Step 3: Add normalized DTO definitions**

Create `src/unseal/runtime/ops_models.zig` with DTOs for:
- room summary
- member summary
- history item
- runtime status
- send result

- [ ] **Step 4: Implement normalized read helpers**

Modify `src/unseal/runtime/read.zig` to:
- parse decrypted-first history events
- classify encrypted/undecrypted states
- return consolidated runtime status DTOs

- [ ] **Step 5: Run targeted tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "Matrix read runtime helpers"`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/ops_models.zig src/unseal/runtime/read.zig
git commit -m "feat: add normalized unseal ops read models"
```

## Task 2: Add Shared Text and JSON Rendering

**Files:**
- Create: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`
- Test: `src/unseal/ops.zig`

- [ ] **Step 1: Write failing tests for text and JSON renderers**

Add tests in `src/unseal/ops.zig` for:
- `rooms --json`
- `history --json`
- `runtime-status --json`
- improved text rendering for decrypted history

- [ ] **Step 2: Run ops rendering tests to verify failure**

Run: `zig test src/unseal/main.zig -lc --test-filter "ops "`
Expected: FAIL because `--json` and normalized renderers are not implemented

- [ ] **Step 3: Implement shared renderers**

Create `src/unseal/runtime/ops_render.zig` with text and JSON renderers for the
normalized DTOs.

- [ ] **Step 4: Replace ad-hoc text writers in ops**

Modify `src/unseal/ops.zig` to stop printing raw store payloads directly and use
the shared renderer layer instead.

- [ ] **Step 5: Run ops rendering tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "ops "`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add normalized unseal ops rendering"
```

## Task 3: Replace User-Facing Command Parsing

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/entry.zig`
- Test: `src/unseal/ops.zig`
- Test: `src/unseal/entry.zig`

- [ ] **Step 1: Write failing tests for new command surface**

Add tests for:
- bare `ops` enhanced help
- `runtime-status`
- `send --room ... --message ...`
- `chat --user ... --message ...`

- [ ] **Step 2: Run parser/entry tests to verify failure**

Run: `zig test src/unseal/main.zig -lc --test-filter "parseCli"`
Expected: FAIL because the parser still recognizes the legacy command surface

- [ ] **Step 3: Implement the new parser and help output**

Modify `src/unseal/ops.zig` and `src/unseal/entry.zig` so that:
- `unseal ops` prints enhanced grouped help
- user-facing commands are the new high-level commands
- raw commands are explicitly named raw/debug commands

- [ ] **Step 4: Run parser/entry tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "parseCli"`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/unseal/ops.zig src/unseal/entry.zig
git commit -m "feat: replace unseal ops command surface"
```

## Task 4: Add Semantic Room Send Helpers

**Files:**
- Modify: `src/unseal/runtime/send.zig`
- Modify: `src/unseal/ops.zig`
- Test: `src/unseal/runtime/send.zig`
- Test: `src/unseal/ops.zig`

- [ ] **Step 1: Write failing tests for semantic room sends**

Add tests for:
- room send with message only
- room send with mention
- room send with reply target
- send result DTO contents

- [ ] **Step 2: Run send tests to verify failure**

Run: `zig test src/unseal/main.zig -lc --test-filter "sendRoomEvent"`
Expected: FAIL because semantic send helpers do not exist yet

- [ ] **Step 3: Implement semantic message assembly**

Modify `src/unseal/runtime/send.zig` to assemble `m.room.message` content from:
- `message`
- repeated mentions
- optional `reply_to`

- [ ] **Step 4: Wire high-level send command**

Modify `src/unseal/ops.zig` so `ops send --room ...` calls the semantic send
helpers instead of accepting raw `content_json`.

- [ ] **Step 5: Run send tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "sendRoomEvent"`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/send.zig src/unseal/ops.zig
git commit -m "feat: add semantic unseal room sends"
```

## Task 5: Add DM Resolution and Chat

**Files:**
- Modify: `src/unseal/runtime/send.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/ops.zig`
- Test: `src/unseal/runtime/send.zig`
- Test: `src/unseal/ops.zig`

- [ ] **Step 1: Write failing tests for DM reuse and DM creation**

Add tests for:
- existing DM resolution by target `user_id`
- DM creation when no existing DM is found
- `ops chat --user ... --message ...` returning resolved room information

- [ ] **Step 2: Run chat tests to verify failure**

Run: `zig test src/unseal/main.zig -lc --test-filter "chat"`
Expected: FAIL because DM resolution and chat commands do not exist yet

- [ ] **Step 3: Implement DM discovery helpers**

Modify store/client/runtime helpers to:
- search for candidate DM rooms
- create/invite a DM room when needed
- return deterministic room resolution results

- [ ] **Step 4: Implement `ops chat`**

Modify `src/unseal/ops.zig` and `src/unseal/runtime/send.zig` so chat sends use:
- target `user_id`
- semantic message inputs
- resolved DM room send path

- [ ] **Step 5: Run chat tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "chat"`
Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add src/unseal/runtime/send.zig src/unseal/runtime/read.zig src/unseal/matrix/client.zig src/unseal/matrix/store.zig src/unseal/ops.zig
git commit -m "feat: add unseal ops dm chat"
```

## Task 6: CLI Acceptance and Final Validation

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/entry.zig`
- Test: `src/unseal/ops.zig`
- Test: `src/unseal/entry.zig`
- Doc: `openspec/changes/update-unseal-ops-command-surface/tasks.md`

- [ ] **Step 1: Add real CLI wiring regression tests**

Add tests covering the actual executable command shape:
- `ops`
- `ops rooms`
- `ops history <room-id> 1`
- `ops runtime-status`
- JSON mode wiring through entry/ops

- [ ] **Step 2: Run acceptance-focused tests**

Run: `zig test src/unseal/main.zig -lc --test-filter "ops "`
Expected: PASS

- [ ] **Step 3: Run full validation**

Run: `zig build test --summary all`
Expected: PASS with zero leaks

- [ ] **Step 4: Mark OpenSpec tasks complete**

Update `openspec/changes/update-unseal-ops-command-surface/tasks.md` to check off completed items.

- [ ] **Step 5: Commit**

```bash
git add src/unseal/ops.zig src/unseal/entry.zig openspec/changes/update-unseal-ops-command-surface/tasks.md
git commit -m "test: add unseal ops cli acceptance coverage"
```
