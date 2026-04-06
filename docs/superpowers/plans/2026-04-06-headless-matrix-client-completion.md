# Headless Matrix Client Completion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete the product as a headless Matrix client with standard-client-level `/sync` and E2EE correctness after device verification is already complete.

**Architecture:** Treat Matrix as the runtime foundation and unseal as an application layer above it. Organize work by capability domains rather than current source layout so the plan stays valid while code is migrated into the new architecture.

**Tech Stack:** Zig 0.15.2, Matrix CS API v3, MAS OAuth2, libolm, SQLite, OpenSpec

---

## Capability Domains

### Domain 1: Sync Runtime

**Target**
- A long-running incremental `/sync` runtime is the single source of truth for Matrix state progression.

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Resumes from persisted sync progress
- Consumes joined-room updates, to-device updates, device-list changes, and OTK counts
- Preserves correctness across timeout, reconnect, and restart

- [ ] Confirm the final runtime path is `/sync`-driven rather than channel-owned polling
- [ ] Confirm sync progress survives restart and is reused for incremental resume
- [ ] Confirm sync-token commit timing cannot silently drop acknowledged events
- [ ] Confirm reconnect behavior preserves local truth

### Domain 2: Device and Session Lifecycle

**Target**
- Device state, key refresh, OTK claim, and Olm session lifecycle behave like a standard Matrix client.

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Device changes trigger refresh
- Missing sessions trigger OTK claim and session establishment
- Session state survives restart

- [ ] Confirm `device_lists.changed` drives device-key refresh behavior
- [ ] Confirm device-key refresh updates the authoritative local device view
- [ ] Confirm missing-session send paths establish usable outbound sessions
- [ ] Confirm recovered sessions remain usable after restart

### Domain 3: To-Device Secure Messaging

**Target**
- Encrypted to-device receive and send paths are reliable for Matrix traffic and unseal A2D/D2D traffic.

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Encrypted inbound to-device payloads decrypt correctly
- `m.room_key` unblocks pending payloads
- Proactive to-device sends target the correct Matrix identity

- [ ] Confirm inbound Olm decryption path is authoritative
- [ ] Confirm `m.room_key` import drains pending encrypted payloads
- [ ] Confirm out-of-order delivery is retried after key arrival
- [ ] Confirm proactive to-device send works for selected user and device targets

### Domain 4: Encrypted Room Messaging

**Target**
- Encrypted room receive and send behavior matches standard Matrix client expectations.

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Encrypted rooms are detected from room state
- Inbound encrypted room events decrypt when session material exists
- Outbound encrypted room sends automatically manage Megolm lifecycle

- [ ] Confirm room encryption state is tracked from room state
- [ ] Confirm inbound encrypted room events decrypt correctly when inbound session material exists
- [ ] Confirm outbound room sends create or reuse outbound Megolm state automatically
- [ ] Confirm required room-key distribution happens for encrypted room send paths

### Domain 5: Matrix Runtime Storage

**Target**
- Persist the minimum Matrix runtime truth required for restart recovery, encrypted continuity, and headless inspection.

**Current Status**
- `Partially available, pending standardization`

**Acceptance Standard**
- Sync progress, device keys, and session material survive restart
- Room/member/event persistence supports headless inspection
- Redundant events do not corrupt local truth

- [ ] Define the minimum persisted Matrix runtime truth
- [ ] Confirm restart recovery uses persisted sync, device, and session state
- [ ] Confirm room/member/event persistence supports operational inspection
- [ ] Review prior redundant room-event handling and confirm it matches intended storage semantics

### Domain 6: Headless Client Operations

**Target**
- The product is operable as a no-UI Matrix client for inspection and message send workflows.

**Current Status**
- `Partially available, pending productization`

**Acceptance Standard**
- Operators can inspect rooms, members, and recent history
- Operators can send room and to-device messages

- [ ] Confirm joined-room inspection is available
- [ ] Confirm room-member inspection is available
- [ ] Confirm recent-history inspection is available from persisted state
- [ ] Confirm room-message send is available
- [ ] Confirm to-device send is available

### Domain 7: Unseal Integration on Top of Matrix

**Target**
- Unseal agent workflows consume the Matrix client foundation instead of bypassing it.

**Current Status**
- `Partially available, pending alignment`

**Acceptance Standard**
- Agent discovery comes from the agents API
- Configuration requests target the correct Matrix `user_id`
- Cloud-agent-initiated and locally initiated configuration flows both work

- [ ] Confirm agent discovery comes from the agents API
- [ ] Confirm selected agents are targeted by Matrix `user_id`
- [ ] Confirm cloud-agent-initiated contact can trigger targeted configuration request
- [ ] Confirm local agent search can trigger targeted configuration request

## Final Completion Gate

The work is complete only when the product can be described as:

"A headless Matrix client with standard-client-level encrypted messaging correctness, persistent runtime state, and unseal-specific workflows layered on top."

- [ ] Validate the OpenSpec change: `openspec validate add-matrix-full-client --strict`
- [ ] Validate each domain against its acceptance standard
- [ ] Record any remaining gaps explicitly before calling completion
