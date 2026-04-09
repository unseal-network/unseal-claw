# Matrix Interop and Runtime Confidence Phase 2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Phase 2 of NullClaw's Matrix standard client runtime roadmap: make runtime degradation and recovery observable, harden DM routing behavior, and add repeatable confidence scaffolding for restart/reconnect correctness without weakening the local-only operator surface established in Phase 1.

**Architecture:** Extend `MatrixDaemon` and `MatrixStore` with durable runtime-confidence markers, aggregate them through existing runtime read/render layers, and add bounded DM route self-heal behavior in the send path. Keep interop-confidence reads local-only; treat live interop validation as explicit harness/test work rather than ad hoc runtime probing.

**Tech Stack:** Zig 0.15.2, SQLite-backed `MatrixStore`, `MatrixDaemon`, `matrix/client.zig`, `runtime/send.zig`, `runtime/read.zig`, `runtime/ops_models.zig`, `runtime/ops_render.zig`, `unseal ops` CLI.

---

## File Structure

- Modify: `src/unseal/matrix/store.zig`
  - Add persisted runtime-confidence markers and DM route metadata helpers
  - Add summary query helpers for degraded/recovered daemon state
- Modify: `src/unseal/matrix/daemon.zig`
  - Persist reconnect, retry, and continuity markers from sync/runtime paths
  - Record degraded and recovered daemon transitions for local inspection
- Modify: `src/unseal/runtime/ops_models.zig`
  - Extend runtime-status models with interop/runtime-confidence fields
  - Add normalized DM route diagnostics models if needed
- Modify: `src/unseal/runtime/read.zig`
  - Add local-only aggregation for runtime-confidence status and DM route diagnostics
- Modify: `src/unseal/runtime/ops_render.zig`
  - Render the expanded runtime-confidence status in text and JSON
- Modify: `src/unseal/runtime/send.zig`
  - Add bounded DM route self-heal and explicit route decision tracking
- Modify: `src/unseal/matrix/client.zig`
  - Reuse existing DM room creation and validation seams from send-path changes
- Modify: `src/unseal/ops.zig`
  - Keep `runtime-status` and any DM-route output in sync with the expanded local models
- Optional create/modify tests near touched modules
  - Add deterministic regression coverage for restart continuity markers, reconnect recovery, and DM route self-heal behavior

## Task 1: Runtime Confidence Markers and Aggregation

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for daemon confidence markers and runtime-status aggregation**

Target coverage:
- last successful sync timestamp / token marker remains visible across restart
- consecutive sync failure count and last failure timestamp/reason are persisted
- reconnect/recovery marker clears degraded state after a later successful cycle
- expanded `runtime-status` renders confidence markers in both text and JSON

- [ ] **Step 2: Add durable runtime-confidence marker helpers in `MatrixStore`**

Add minimal persisted fields/helpers for:
- last successful sync timestamp and last successful sync token snapshot
- last sync failure timestamp and reason
- consecutive sync failure count
- last reconnect/recovery timestamp
- daemon continuity marker or boot-generation marker suitable for restart-confidence reporting

- [ ] **Step 3: Wire `MatrixDaemon` to record degraded and recovered states**

Record markers from:
- sync failure paths
- reconnect/retry recovery paths
- successful sync completion
- daemon startup / continuity transitions

Keep semantics bounded:
- this is an operator-confidence summary, not a full event ledger

- [ ] **Step 4: Extend runtime-status models, local reads, and renderers**

Expose the confidence summary through existing `runtime-status` rather than a new top-level command.

At minimum include:
- current degraded/healthy confidence summary
- consecutive sync failure count
- last sync failure marker
- last recovery/reconnect marker
- continuity marker suitable for restart diagnostics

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
git add src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add matrix runtime confidence markers"
```

## Task 2: DM Route Self-Heal and Route Diagnostics

**Files:**
- Modify: `src/unseal/runtime/send.zig`
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for stale DM route reuse and self-heal behavior**

Target coverage:
- existing valid DM route is reused
- stale or invalid DM route falls back to create-or-repair flow
- route decision becomes inspectable without remote queries

- [ ] **Step 2: Persist bounded DM route metadata**

Store enough local metadata to explain:
- which room was last chosen as the DM route
- why it was chosen (`existing`, `repaired`, `created`)
- when it was last confirmed locally

- [ ] **Step 3: Harden send/chat DM routing**

Add minimal self-heal behavior:
- detect obviously stale local DM route candidates
- avoid long-term reuse of invalid rooms when a clean replacement is needed
- keep behavior explicit and deterministic

- [ ] **Step 4: Expose local DM route diagnostics**

Add local-only read/render support so operators can explain DM routing decisions without querying the homeserver ad hoc.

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
git add src/unseal/runtime/send.zig src/unseal/matrix/client.zig src/unseal/matrix/store.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: harden matrix dm route selection"
```

## Task 3: Restart Continuity and Confidence Regression Coverage

**Files:**
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/send.zig`
- Modify: adjacent tests around runtime status / sync / send as needed

- [ ] **Step 1: Add deterministic restart-continuity regressions**

Target coverage:
- persisted confidence markers survive reopen/restart
- successful follow-up sync clears degraded confidence state after prior failures
- DM route metadata survives restart without drifting into invalid defaults

- [ ] **Step 2: Add bounded interop-confidence test scaffolding**

Do not add live-network tests in the default suite. Instead, add deterministic harness or fixture support for:
- repeated sync retry/recovery transitions
- send-path route repair decisions
- restart continuity assertions

- [ ] **Step 3: Tighten rendering and status expectations**

Ensure tests cover:
- runtime-status text and JSON confidence output
- DM route diagnostics output if introduced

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
git add src/unseal/matrix/daemon.zig src/unseal/runtime/send.zig
git commit -m "test: cover matrix runtime confidence regressions"
```

## Task 4: Final Integration Pass

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: any minimal adjacent files needed to keep Phase 2 surfaces coherent

- [ ] **Step 1: Resolve command-surface inconsistencies surfaced during review**
- [ ] **Step 2: Ensure runtime-confidence and DM-route outputs stay local-only**
- [ ] **Step 3: Add final regression coverage for JSON/text operator contracts**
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
git add src/unseal/ops.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig
git commit -m "refactor: integrate matrix runtime confidence surface"
```
