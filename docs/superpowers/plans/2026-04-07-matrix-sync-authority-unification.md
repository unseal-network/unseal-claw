# Matrix Sync Authority Unification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `/sync` the only Matrix ingress path so important EDU/to-device traffic is ingested into a persistent inbox and dispatched to subscribers, while ephemeral EDU can be dropped after immediate handling and PDU/room data remains durably persisted as room state and history.

**Architecture:** Extend the existing `MatrixDaemon` and `MatrixStore` into a single sync authority. The daemon continues to own `/sync`, decryption, replay suppression, and persistence; important to-device EDU is stored in an inbox journal and delivered through daemon-managed subscriptions with replay-on-subscribe semantics, while ephemeral status-like EDU can be handled and discarded without persistence. SAS verification becomes one more subscriber on top of that foundation instead of running its own `/sync` polling loop.

**Tech Stack:** Zig 0.15.2, Matrix CS API v3, SQLite, libolm, existing `src/unseal/matrix/*` and `src/unseal/crypto/*`

---

## Task 1: Define Persistent EDU Inbox Semantics in `MatrixStore`

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Test: `src/unseal/matrix/store.zig`

- [ ] Add a stored EDU row type for inbox reads with owned fields:
  - `journal_id`
  - `event_type`
  - `inner_type`
  - `sender`
  - `content_json`
  - `decrypted_json`
  - `sync_batch`
  - `sync_batch_index`
  - `received_at`
  - `transaction_id`

- [ ] Define the inbox admission rule in code and tests:
  - important/reliable EDU enters the inbox
  - ephemeral/status-only EDU does not
  - the rule is centralized in daemon/store plumbing rather than re-decided by each caller

- [ ] Extend the `to_device_events` schema and migration path so EDU inbox rows can carry `transaction_id` and remain replay-safe across restarts.

- [ ] Add store APIs for the inbox:
  - insert inbox rows with `transaction_id`
  - list inbox rows after a journal cursor with optional filters
  - keep replay-safe uniqueness on `(sync_batch, sync_batch_index)`

- [ ] Preserve the current room persistence contract:
  - `room_state` remains authoritative current state
  - `room_events` remains user-visible PDU history
  - no EDU-only logic leaks into room tables

- [ ] Add tests that prove:
  - inbox rows round-trip with `transaction_id`
  - replayed `/sync` batches do not duplicate inbox rows
  - filtered inbox reads can isolate `m.key.verification.*` by `transaction_id`
  - non-important EDU is not persisted into the inbox

## Task 2: Add Daemon-Managed EDU Subscription and Replay

**Files:**
- Modify: `src/unseal/matrix/daemon.zig`
- Test: `src/unseal/matrix/daemon.zig`

- [ ] Introduce a daemon subscription abstraction for to-device EDU consumers:
  - filter by outer `event_type`
  - filter by `inner_type`
  - filter by `sender`
  - filter by `transaction_id`
  - track last-consumed journal position per subscription

- [ ] Make the daemon the only component that:
  - reads `/sync`
  - decrypts to-device payloads
  - writes EDU rows into the inbox journal
  - delivers matching rows to subscribers

- [ ] Centralize EDU classification in the daemon:
  - SAS verification events, reliable A2D/D2D payloads, and other replay-sensitive to-device events are inbox-backed
  - ephemeral transient status events can be processed and dropped

- [ ] Add replay-on-subscribe behavior:
  - when a subscriber registers, daemon drains matching inbox rows after the supplied cursor before switching to live delivery
  - if no cursor is supplied, daemon starts from the beginning of the durable inbox

- [ ] Preserve current A2D/D2D dispatching by re-expressing it as daemon subscribers or equivalent daemon-managed delivery, rather than bypassing the inbox.

- [ ] Add tests that prove:
  - a subscriber receives matching EDU from live `/sync`
  - a late subscriber receives already-journaled inbox rows
  - non-matching EDU stays in the inbox and is not spuriously delivered
  - replayed batches do not redeliver duplicated inbox rows
  - non-important EDU never appears in replay because it was intentionally discarded

## Task 3: Move SAS Verification onto the Unified EDU Subscription Path

**Files:**
- Modify: `src/unseal/crypto/device_verification.zig`
- Modify: `src/unseal/crypto/device_verification_debug.zig` if needed for subscription-based traces
- Test: `src/unseal/crypto/device_verification.zig`
- Test: `src/unseal/matrix/daemon.zig`

- [ ] Remove SAS-owned `/sync` polling helpers:
  - `pollSyncForToDevice`
  - `pollSyncForEitherEvent`
  - `waitForMacEvent`
  - any wrapper that still depends on direct `/sync` polling

- [ ] Replace SAS event waiting with daemon-backed EDU subscription reads filtered by:
  - `m.key.verification.*`
  - `transaction_id`
  - target sender/device when needed

- [ ] Keep the current SAS state machine and message validation intact:
  - request/ready/start/accept/key/mac/done/cancel
  - canonical `start` handling
  - commitment verification
  - MAC verification

- [ ] Ensure cancellation, same-batch `mac + done`, and out-of-order verification events still behave correctly when events arrive through the inbox.

- [ ] Add tests that prove:
  - SAS waiters consume daemon/inbox events instead of transport `/sync`
  - a verification event already in the inbox before waiter registration is still observed
  - cancellation interrupts the waiter without timeout polling

## Task 4: Wire Setup and Runtime Paths to the Unified Sync Authority

**Files:**
- Modify: `src/unseal/setup.zig`
- Modify: `src/unseal/entry.zig`
- Modify: `src/unseal/channel.zig` if A2D/D2D wiring still bypasses the daemon inbox path
- Modify: `src/providers/runtime_bundle.zig` if runtime composition needs the daemon/store surface
- Test: `src/unseal/setup.zig`
- Test: `src/unseal/entry.zig`

- [ ] Ensure setup/login/device-verification code uses the same Matrix foundation as the rest of the client:
  - `MatrixClient`
  - `MatrixStore`
  - `KeyManager`
  - `MatrixDaemon`

- [ ] Make SAS verification consume the daemon-managed subscription source instead of a raw HTTP transport loop.

- [ ] Keep `--unseal-verify-debug` functioning with the new wiring.

- [ ] Do not reintroduce ad-hoc verification-owned sync loops in setup, entry, or channel code.

- [ ] Add tests or integration coverage that prove:
  - existing login/setup path can construct the unified Matrix foundation
  - verification path depends on daemon-backed EDU delivery

## Task 5: Validate the Single Sync Authority End-to-End

**Files:**
- Modify: `openspec/changes/add-matrix-full-client/tasks.md`
- Modify: `docs/superpowers/plans/2026-04-06-headless-matrix-client-completion.md` if acceptance notes need updating

- [ ] Mark the sync-authority-related OpenSpec tasks complete only after evidence exists for:
  - `/sync` as the only Matrix ingress path
  - EDU inbox + subscriber replay semantics
  - SAS verification consuming the same sync foundation

- [ ] Run targeted verification:
  - `zig test src/unseal/matrix/store.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3`
  - `zig test src/unseal/matrix/daemon.zig -lc -I /usr/local/Cellar/sqlite/3.51.3/include -L /usr/local/Cellar/sqlite/3.51.3/lib -lsqlite3 -I vendor/libolm -L vendor/libolm -lolm`
  - `zig test src/unseal/crypto/device_verification.zig -lc -I vendor/libolm -L vendor/libolm -lolm`

- [ ] Run project-level verification after targeted tests are green:
  - `zig build test --summary all`
  - `zig build -Doptimize=ReleaseSmall`
  - `openspec validate add-matrix-full-client --strict`

- [ ] Record any remaining gaps explicitly; if SAS or any Matrix business path still reads `/sync` directly, the change is not complete.
