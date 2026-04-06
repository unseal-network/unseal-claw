## Context

This change defines how NullClaw should be completed as a headless Matrix client. The design intentionally avoids treating the current code layout as authoritative because Matrix and unseal logic are being migrated into a new structure. The relevant source of truth is product behavior.

The expected runtime model is:

- a long-running Matrix client process drives all state through `/sync`
- encryption state is durable and survives restarts
- to-device and room E2EE behave like a standard Matrix client once device verification has already been completed
- unseal-specific agent workflows are layered on top of the Matrix client rather than replacing it

## Goals

- Complete the product as a headless Matrix client
- Reach standard-client-level correctness for Matrix E2EE after device verification is complete
- Support both receive and send paths for:
  - to-device messaging
  - encrypted room messaging
- Define capability-based completion criteria that survive ongoing code migration

## Non-Goals

- SAS / emoji verification flows
- GUI or consumer-facing chat UI
- Broad Matrix feature parity outside the core headless-client baseline
- Architecture guidance tied to temporary file paths

## Assumptions

- User devices have already completed verification
- Existing Matrix logic may be reused during migration
- A capability marked "partially available" is not considered complete until it satisfies the acceptance criteria in this document

## Capability Domains

### 1. Sync Runtime

**Goal**

Provide a long-running `/sync` runtime that acts as the single source of truth for Matrix state updates, event ingestion, and incremental progress.

**Current Status**

`Partially available, pending closure`

- The product already contains sync-oriented runtime logic and state parsing
- Ongoing migration means the final runtime boundary is not yet the stable acceptance target
- Completion depends on proving standard-client behavior rather than preserving legacy loop ownership

**Acceptance Criteria**

- The client continuously performs incremental `/sync` requests using persisted progress
- `next_batch` handling is restart-safe and does not cause silent event loss
- Joined-room updates, to-device updates, device list changes, and one-time-key counts are all consumed through the sync loop
- Temporary failures, timeouts, and reconnects recover without corrupting client state
- The sync runtime is the authoritative trigger for device updates, key replenishment, room event persistence, and event dispatch

### 2. Device and Session Lifecycle

**Goal**

Maintain device state, device keys, one-time keys, and Olm session lifecycle with standard Matrix client correctness.

**Current Status**

`Partially available, pending closure`

- Device and crypto lifecycle logic exists in prior work
- The remaining gap is ensuring the full automatic lifecycle is closed under the final runtime path

**Acceptance Criteria**

- Device list changes trigger refresh of relevant device keys
- Missing sessions cause one-time-key claim and outbound Olm session establishment without manual intervention
- Session state survives restart and remains usable after recovery
- Device additions, device key changes, and stale-session conditions converge back to a healthy send/receive state
- The client does not rely on ad-hoc fanout or manual resets to recover encrypted communication

### 3. To-Device Secure Messaging

**Goal**

Support reliable receive and send behavior for Matrix to-device secure messaging, including unseal A2D and D2D traffic.

**Current Status**

`Partially available, pending closure`

- The product already supports core A2D and D2D concepts
- Remaining work is in correctness, targeting, retries, and standard-client lifecycle alignment

**Acceptance Criteria**

- Encrypted to-device messages are decrypted through Olm using current device/session state
- `m.room_key` delivery updates local Megolm state and unblocks previously pending encrypted payloads
- Pending encrypted to-device messages are retried when the missing key arrives
- The client can proactively send to-device messages to a selected Matrix user and device set
- The final product does not depend on broadcast-to-self semantics as the primary configuration-request path

### 4. Encrypted Room Messaging

**Goal**

Receive and send encrypted room messages as a standard Matrix client would in rooms using `m.megolm.v1.aes-sha2`.

**Current Status**

`Partially available, pending closure`

- Room decryption and room-encryption concepts already exist in prior work
- Automatic outbound room encryption must still be treated as incomplete until it behaves as a standard client path

**Acceptance Criteria**

- The client detects room encryption state through Matrix room state
- Encrypted room timeline events are decrypted when inbound session material is available
- Outbound room messaging automatically establishes or reuses Megolm state
- Required room-key distribution occurs before or alongside encrypted room sending as needed
- Standard Matrix clients can decrypt messages sent by this client in encrypted rooms

### 5. Matrix Runtime Storage

**Goal**

Persist the minimum complete Matrix runtime state required for correct restart recovery and headless operation.

**Current Status**

`Partially available, pending standardization`

- Persistent storage already exists conceptually and in prior implementation work
- The remaining requirement is to standardize what is authoritative, what is redundant, and what must survive restart

**Acceptance Criteria**

- The client persists enough state to resume `/sync` incrementally after restart
- The client persists device keys and session material required for continued encrypted communication
- The client persists room, member, and event state required for headless inspection and operational commands
- Event storage explicitly distinguishes between:
  - runtime-authoritative state
  - user-visible history
  - redundant derived data
- Duplicate or replayed events do not cause uncontrolled storage growth or inconsistent state

### 6. Headless Client Operations

**Goal**

Expose the minimum operational surface required for a no-UI Matrix client to be usable and debuggable.

**Current Status**

`Partially available, pending productization`

- Core client operations exist conceptually
- Final completion requires these operations to be reliable product capabilities rather than incidental development helpers

**Acceptance Criteria**

- An operator can inspect joined rooms
- An operator can inspect room members
- An operator can inspect recent room history
- An operator can send room messages
- An operator can send to-device messages
- These operations work against the same persisted Matrix runtime state used by the long-running client

### 7. Unseal Integration on Top of Matrix

**Goal**

Keep unseal as an application layer built on the Matrix client rather than as a substitute for Matrix runtime behavior.

**Current Status**

`Partially available, pending alignment`

- unseal workflows already use Matrix transport concepts
- The remaining work is to ensure product logic uses the completed Matrix client foundation instead of bypassing it

**Acceptance Criteria**

- Agent discovery comes from the agents API rather than Matrix heuristics
- A selected agent's Matrix `user_id` is used as the target for configuration-request messaging
- When a cloud agent initiates contact, the local client can request configuration from that specific agent
- When the local client searches for a cloud agent, it can request configuration from the selected agent
- unseal runtime behavior depends on the Matrix client for sync, storage, encryption, and delivery correctness

## Cross-Cutting Acceptance Standard

The change is complete only when the product can reasonably be described as:

"A headless Matrix client with standard-client-level encrypted messaging correctness, persistent runtime state, and unseal-specific workflows layered on top."

That statement requires all of the following to be true at once:

- `/sync` is authoritative
- device and session lifecycle are automatic
- to-device encrypted messaging is reliable
- encrypted room messaging is reliable
- restart recovery is reliable
- operational headless commands work from persisted state
- unseal workflows target the correct Matrix identities
