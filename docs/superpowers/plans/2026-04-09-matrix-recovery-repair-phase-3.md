# Matrix Recovery and Repair Phase 3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Phase 3 of NullClaw's Matrix standard client runtime roadmap: make recovery real after local state loss or damaged encryption state, with deterministic operator repair paths for missing room keys, imported/exported secrets, and recovery-mode startup.

**Architecture:** Extend `MatrixStore` with bounded recovery metadata and import/export helpers, wire missing-room-key request and forwarded-key intake through the existing Matrix client/daemon paths, and expose recovery actions through the existing `unseal ops repair` surface without weakening the local-only inspection model established in earlier phases.

**Tech Stack:** Zig 0.15.2, SQLite-backed `MatrixStore`, `MatrixDaemon`, `KeyManager`, `DeviceVerification`, `matrix/client.zig`, `unseal ops` CLI.

---

## File Structure

- Modify: `src/unseal/matrix/store.zig`
  - Persist undecryptable room-event retry metadata
  - Persist recovery-mode and import/export bookkeeping
  - Add bounded import/export helpers for Olm/Megolm and trust state
- Modify: `src/unseal/matrix/daemon.zig`
  - Re-drive undecryptable events when new room keys arrive
  - Update repair/recovery markers from room-key request and forwarded-room-key flows
- Modify: `src/unseal/matrix/client.zig`
  - Add bounded Matrix client helpers for room-key request / key backup restore if needed
- Modify: `src/unseal/crypto/key_manager.zig`
  - Reuse or extend existing room-key handling to support retry after import/request
- Modify: `src/unseal/runtime/read.zig`
  - Add local recovery-status aggregation if needed by operator surfaces
- Modify: `src/unseal/runtime/ops_models.zig`
  - Add normalized repair/recovery result models as needed
- Modify: `src/unseal/runtime/ops_render.zig`
  - Render new repair/recovery results in text and JSON
- Modify: `src/unseal/ops.zig`
  - Extend `repair` command surface for room-key request and import/export/recovery actions
- Modify: `src/unseal/crypto/device_verification.zig`
  - Reuse SSSS / recovery-key plumbing where backup restore needs it

## Task 1: Missing Room-Key Request and Retry Chain

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/crypto/key_manager.zig`
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`

- [ ] **Step 1: Add failing tests for missing-room-key repair flow**

Target coverage:
- undecryptable room event is marked as repairable
- `repair request-room-key` sends a bounded request instead of silent no-op
- `m.forwarded_room_key` or newly available inbound key retriggers local decryption/retry
- repair result is rendered consistently in text and JSON

- [ ] **Step 2: Persist bounded undecryptable retry metadata in `MatrixStore`**

Track enough local state to:
- identify which room events are awaiting missing room keys
- avoid duplicate room-key request spam
- mark retry status when key material arrives

- [ ] **Step 3: Add Matrix-side request and forwarded-key intake hooks**

Implement bounded helpers for:
- sending room-key request messages to relevant devices
- observing forwarded room keys / newly imported inbound Megolm sessions
- triggering local retry of previously undecryptable events

- [ ] **Step 4: Expose `repair request-room-key` through `unseal ops`**

Requirements:
- explicit about network side effects
- explicit when no repairable event exists
- machine-consumable text/JSON result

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
git add src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/matrix/client.zig src/unseal/crypto/key_manager.zig src/unseal/ops.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig
git commit -m "feat: add matrix room-key request repair flow"
```

## Task 2: Key Export and Import Surface

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: adjacent crypto/runtime files only if strictly needed

- [ ] **Step 1: Add failing tests for bounded key export/import round-trip**

Target coverage:
- exported bundle includes required Olm/Megolm/trust payloads
- import restores usable local state without leaking secrets to output
- malformed import is rejected explicitly

- [ ] **Step 2: Add bounded store-backed export/import helpers**

Requirements:
- deterministic internal format for NullClaw runtime recovery
- no requirement for universal cross-client compatibility
- avoid logging or surfacing raw secrets in error output

- [ ] **Step 3: Expose recovery-oriented ops commands**

Implement a bounded surface for:
- `repair export-keys`
- `repair import-keys`

Keep results explicit:
- local-only side effects
- text and JSON support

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
git add src/unseal/matrix/store.zig src/unseal/ops.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig
git commit -m "feat: add matrix key export import surface"
```

## Task 3: Recovery-Mode Startup and Backup Restore

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/crypto/device_verification.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for recovery-mode detection and restore status**

Target coverage:
- missing/empty local store with valid credentials surfaces recovery-needed status
- successful restore clears recovery-needed status
- runtime-status / repair output stays machine-consumable

- [ ] **Step 2: Add bounded recovery-mode bookkeeping**

Requirements:
- detect missing key material / missing local store conditions
- persist a small recovery-needed marker/status
- avoid treating a damaged store as a fresh clean world silently

- [ ] **Step 3: Add backup-restore hook using existing secret-storage plumbing where practical**

Requirements:
- restore enough Megolm/trust state to make recovery credible
- keep the implementation bounded to supported runtime recovery paths
- be explicit when backup restore is unavailable or incomplete

- [ ] **Step 4: Expose recovery status/results through existing operator surfaces**

Prefer extending `runtime-status` and `repair` results rather than adding a broad new command tree.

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
git add src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/matrix/client.zig src/unseal/crypto/device_verification.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add matrix recovery mode and restore status"
```

## Task 4: Final Integration Pass

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: minimal adjacent files as needed

- [ ] **Step 1: Resolve operator-contract inconsistencies surfaced during review**
- [ ] **Step 2: Ensure repair/recovery outputs remain explicit about local vs network side effects**
- [ ] **Step 3: Add final regression coverage for JSON/text repair and recovery contracts**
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
git commit -m "refactor: integrate matrix recovery repair surface"
```
