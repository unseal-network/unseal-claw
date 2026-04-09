# Matrix Protocol Completion Phase 4 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Phase 4 of NullClaw's Matrix standard client runtime roadmap: close the remaining protocol gaps that still weaken the runtime’s credibility as a Matrix standard client, while keeping the scope bounded to headless correctness rather than full social-client parity.

**Architecture:** Extend the existing `matrix/sync.zig` parse and `MatrixStore` projection layers to retain additional Matrix truth (`rooms.invite`, `rooms.leave`, account data, receipts), then expose that truth through the existing local read/render/operator surfaces. Keep the work projection-first: new protocol payloads should become durable local truth before any CLI/operator exposure is added.

**Tech Stack:** Zig 0.15.2, SQLite-backed `MatrixStore`, `matrix/sync.zig`, `MatrixDaemon`, `runtime/read.zig`, `runtime/ops_models.zig`, `runtime/ops_render.zig`, `unseal ops` CLI.

---

## File Structure

- Modify: `src/unseal/matrix/sync.zig`
  - Parse and normalize `rooms.invite`, `rooms.leave`, top-level `account_data`, room `account_data`, and `ephemeral` receipts
- Modify: `src/unseal/matrix/store.zig`
  - Persist invite/leave room projections
  - Persist bounded account-data and receipt projections
  - Add local query helpers for new protocol truth
- Modify: `src/unseal/matrix/daemon.zig`
  - Wire the new sync projections into the daemon/store path
- Modify: `src/unseal/runtime/read.zig`
  - Expose local-only reads for new room/account/receipt state
- Modify: `src/unseal/runtime/ops_models.zig`
  - Add normalized models for invite/leave/account-data/receipt surfaces
- Modify: `src/unseal/runtime/ops_render.zig`
  - Render the new local protocol truth in text and JSON
- Modify: `src/unseal/runtime/ops_surface.zig`
  - Keep local read-only command surface aligned with new projections
- Modify: `src/unseal/ops.zig`
  - Route and render any new local inspection commands

## Task 1: Invite/Leave Room Projection

**Files:**
- Modify: `src/unseal/matrix/sync.zig`
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/runtime/ops_surface.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for invite/leave room projection**

Target coverage:
- `rooms.invite` is persisted and locally inspectable
- `rooms.leave` is persisted and locally inspectable
- room lists/status output distinguishes joined/invited/left
- repeated sync/replay remains idempotent

- [ ] **Step 2: Add store projections and local query helpers**

Persist enough local truth to:
- track room lifecycle state (`join`, `invite`, `leave`)
- retain minimal invite/leave state needed for headless explanation
- query rooms by lifecycle state without ad hoc remote calls

- [ ] **Step 3: Extend sync/daemon paths**

Parse and project:
- `rooms.invite`
- `rooms.leave`

Keep the patch bounded:
- no broad room-lifecycle command surface yet
- focus on durable truth and local visibility

- [ ] **Step 4: Expose invite/leave room truth through existing local surfaces**

At minimum:
- room listings/status include lifecycle state
- local room inspection surfaces can explain invited/left rooms

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/sync.zig src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/runtime/ops_surface.zig src/unseal/ops.zig
git commit -m "feat: add matrix invite leave room projection"
```

## Task 2: Account Data Projection

**Files:**
- Modify: `src/unseal/matrix/sync.zig`
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/runtime/ops_surface.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for top-level and room account-data projection**

Target coverage:
- top-level account data is persisted locally
- room account data is persisted locally
- repeated sync remains idempotent
- local inspection surfaces can explain key account-data rows

- [ ] **Step 2: Add bounded account-data persistence**

Persist enough to:
- retain event type + room scoping + content
- explain headless-visible account/room metadata

- [ ] **Step 3: Extend sync/daemon paths**

Parse and project:
- top-level `account_data`
- room `account_data`

- [ ] **Step 4: Expose local account-data inspection**

Keep reads local-only and bounded to operator use.

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/sync.zig src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/runtime/ops_surface.zig src/unseal/ops.zig
git commit -m "feat: add matrix account data projection"
```

## Task 3: Receipt Projection and Minimal Relation Clarity

**Files:**
- Modify: `src/unseal/matrix/sync.zig`
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for `m.receipt` projection**

Target coverage:
- ephemeral receipts are persisted locally
- repeated sync/replay is idempotent
- local history/status surfaces can explain receipt truth

- [ ] **Step 2: Add bounded receipt persistence and reads**

Persist enough to:
- know which event/message has the latest receipt state
- expose minimal headless receipt visibility

- [ ] **Step 3: Add minimal relation-aware clarity where needed**

Only if cheap/local:
- improve local rendering/explanation of reply/edit/redaction relations
- do not build full social-client presentation

- [ ] **Step 4: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/sync.zig src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add matrix receipt projection"
```

## Task 4: Final Integration Pass

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/runtime/ops_surface.zig`
- Minimal adjacent files as needed

- [ ] **Step 1: Resolve operator-contract inconsistencies surfaced during Phase 4 review**
- [ ] **Step 2: Ensure new room/account/receipt reads remain local-only and machine-consumable**
- [ ] **Step 3: Add final regression coverage for JSON/text protocol-completion contracts**
- [ ] **Step 4: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/ops.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig src/unseal/runtime/ops_surface.zig
git commit -m "refactor: integrate matrix protocol completion surface"
```
