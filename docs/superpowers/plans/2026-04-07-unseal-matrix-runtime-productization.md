# Unseal Matrix Runtime Productization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the current `unseal` Matrix implementation into a production-default headless Matrix runtime without destabilizing upper-layer business logic.

**Architecture:** The Matrix runtime is treated as an internal subsystem with three execution planes: a long-running `sync daemon`, immediate `send` commands, and immediate local-store `read` commands. Runtime state is isolated by `homeserver + user_id + device_id`, while upper-layer `unseal` logic continues to consume compatibility-preserving runtime surfaces. Once MAS setup issues credentials, the profile enters the formal sync-daemon lifecycle and device verification runs on that same session-owned ingress path.

**Tech Stack:** Zig 0.15.2, Matrix CS API v3, SQLite, libolm, OpenSpec, existing `src/unseal/matrix/**` and `src/unseal/crypto/**`

---

## File Structure

- `openspec/changes/update-unseal-matrix-runtime-productization/proposal.md`
  Product change summary and scope.
- `openspec/changes/update-unseal-matrix-runtime-productization/design.md`
  Runtime architecture, boundaries, and four-version roadmap.
- `openspec/changes/update-unseal-matrix-runtime-productization/tasks.md`
  Versioned todo list and acceptance checklist.
- `openspec/changes/update-unseal-matrix-runtime-productization/specs/matrix-runtime/spec.md`
  Normative Matrix runtime requirements.
- `openspec/changes/update-unseal-matrix-runtime-productization/specs/unseal-runtime/spec.md`
  Normative upper-layer compatibility requirements.
- `docs/harness/unseal-runtime-boundary.md`
  Long-lived maintenance harness for runtime boundaries.

### Task 1: Publish The New OpenSpec Change

**Files:**
- Create: `openspec/changes/update-unseal-matrix-runtime-productization/proposal.md`
- Create: `openspec/changes/update-unseal-matrix-runtime-productization/design.md`
- Create: `openspec/changes/update-unseal-matrix-runtime-productization/tasks.md`
- Create: `openspec/changes/update-unseal-matrix-runtime-productization/specs/matrix-runtime/spec.md`
- Create: `openspec/changes/update-unseal-matrix-runtime-productization/specs/unseal-runtime/spec.md`

- [ ] **Step 1: Verify no current change already owns this scope**

Run:
```bash
openspec list
```

Expected:
```text
Changes:
  ...
  update-unseal-matrix-runtime-productization
```

- [ ] **Step 2: Validate the new change**

Run:
```bash
openspec validate update-unseal-matrix-runtime-productization --strict
```

Expected:
```text
Change 'update-unseal-matrix-runtime-productization' is valid
```

- [ ] **Step 3: Review the roadmap sections**

Check that the change contains:
- V1 session and storage kernel
- V2 sync daemon and projection correctness
- V3 crypto reliability and immediate send commands
- V4 local read operations, richer messaging, and production-default enablement

### Task 2: Synchronize Harness Boundaries

**Files:**
- Modify: `docs/harness/unseal-runtime-boundary.md`

- [ ] **Step 1: Add Matrix runtime ownership to the harness scope**

Confirm the harness explicitly applies to:
- `src/unseal/matrix/**`
- `src/unseal/crypto/**`
- `src/unseal/channel.zig`
- Matrix gateway handoff into runtime execution

- [ ] **Step 2: Publish the sync/send/read plane split**

Ensure the harness states:
- `sync daemon` is long-running and authoritative for ingest
- `send` is immediate and bypasses the sync loop
- `read` is immediate and reads only from the local database

- [ ] **Step 3: Publish profile-scoped storage ownership**

Ensure the harness states that runtime state is scoped by:
- `homeserver`
- `user_id`
- `device_id`

- [ ] **Step 4: Publish the post-login lifecycle rule**

Ensure the harness states:
- MAS setup may bootstrap the profile
- once credentials exist, the profile enters the formal sync-daemon lifecycle
- device verification consumes that same session-owned ingress path

### Task 3: Prepare V1 Delivery

**Files:**
- Future modify: `src/unseal/setup.zig`
- Future modify: `src/unseal/matrix/store.zig`
- Future modify: `src/unseal/matrix/daemon.zig`
- Future modify: `src/unseal/crypto/key_manager.zig`

- [ ] **Step 1: Define the runtime profile key**

Record that every Matrix runtime profile is keyed by:
```text
homeserver + user_id + device_id
```

- [ ] **Step 2: Enumerate state that must be isolated per profile**

Checklist:
- sync token
- room cache
- room members
- room state
- room events
- to-device events
- Olm account
- Olm sessions
- Megolm sessions
- device keys

- [ ] **Step 3: Define V1 acceptance**

V1 is complete only when:
- switching accounts does not reuse another profile's state
- restart resumes from persisted sync token
- restart resumes from persisted crypto state
- upper-layer business code does not need redesign to benefit

### Task 4: Prepare V2 Delivery

**Files:**
- Future modify: `src/unseal/matrix/daemon.zig`
- Future modify: `src/unseal/setup.zig`
- Future modify: `src/unseal/matrix/store.zig`

- [ ] **Step 1: Define the sync daemon contract**

The sync daemon must own:
- `/sync`
- remote event ingestion
- decryption entry for synced events
- local projection
- sync-token advancement

- [ ] **Step 2: Define projection categories**

Projection must cover:
- joined rooms
- room members
- room state
- room events
- to-device inbox
- device list changes
- OTK counts

- [ ] **Step 3: Define the post-login lifecycle transition**

After credentials are issued:
- the profile starts the formal sync-daemon lifecycle
- device verification subscribes to that lifecycle
- verification no longer spawns a temporary divergent sync model

- [ ] **Step 4: Define V2 acceptance**

V2 is complete only when:
- replayed sync batches do not corrupt local state
- reconnect/resume advances correctly
- local reads see a consistent projected database view
- post-login verification and later runtime behavior share the same sync lifecycle
