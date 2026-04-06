## 1. Sync Runtime

**Goal**
- Complete the long-running `/sync` runtime so it becomes the authoritative source of Matrix state progression

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- The client resumes from persisted sync progress
- The client processes joined-room updates, to-device updates, device list changes, and OTK counts through `/sync`
- Restart, timeout, and reconnect cases preserve correctness

- [ ] 1.1 Verify the final runtime path is driven by `/sync` rather than by ad-hoc channel-owned polling
- [ ] 1.2 Verify persisted sync progress is used for incremental resume after restart
- [ ] 1.3 Verify sync token persistence timing cannot silently drop events
- [ ] 1.4 Verify joined-room, to-device, device-list, and OTK inputs all flow through the same sync authority
- [ ] 1.5 Add or update validation coverage for reconnect and retry behavior

## 2. Device and Session Lifecycle

**Goal**
- Complete automatic device-state, key, and session lifecycle management with standard Matrix client behavior

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Device changes trigger refresh
- Missing sessions trigger key claim and session establishment
- Session state survives restart
- Device churn converges automatically back to a healthy encrypted state

- [ ] 2.1 Verify device-list changes trigger downstream device-key refresh behavior
- [ ] 2.2 Verify device-key refresh updates the authoritative local device view
- [ ] 2.3 Verify missing-session send paths claim OTKs and establish outbound Olm sessions
- [ ] 2.4 Verify recovered sessions remain usable after restart
- [ ] 2.5 Add or update validation coverage for device-addition, key-change, and stale-session recovery

## 3. To-Device Secure Messaging

**Goal**
- Complete reliable to-device receive and send behavior for encrypted Matrix payloads and unseal traffic

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Encrypted to-device messages decrypt correctly
- `m.room_key` unblocks pending encrypted payloads
- The client can proactively target the correct Matrix identities
- Retries and ordering issues do not require manual repair

- [ ] 3.1 Verify inbound encrypted to-device payloads are decrypted through the standard device/session path
- [ ] 3.2 Verify `m.room_key` handling imports inbound session material and drains pending payloads
- [ ] 3.3 Verify out-of-order encrypted payloads are retried after key arrival
- [ ] 3.4 Verify proactive to-device send works for selected user and device targets
- [ ] 3.5 Verify unseal A2D and D2D traffic use the completed to-device foundation

## 4. Encrypted Room Messaging

**Goal**
- Complete standard-client-style encrypted room receive and send behavior

**Current Status**
- `Partially available, pending closure`

**Acceptance Standard**
- Encrypted rooms are detected from room state
- Encrypted room history decrypts when session material exists
- Outbound encrypted room sending automatically manages Megolm lifecycle
- Standard clients can decrypt what this client sends

- [ ] 4.1 Verify room encryption state is tracked authoritatively from Matrix room state
- [ ] 4.2 Verify inbound encrypted room timeline events decrypt correctly when inbound session material exists
- [ ] 4.3 Verify outbound room sends automatically establish or reuse outbound Megolm state
- [ ] 4.4 Verify required room-key distribution occurs for encrypted room send paths
- [ ] 4.5 Add or update interoperability validation against standard Matrix client expectations

## 5. Matrix Runtime Storage

**Goal**
- Standardize persistent Matrix runtime storage for correctness, restart recovery, and operational inspection

**Current Status**
- `Partially available, pending standardization`

**Acceptance Standard**
- Runtime state is sufficient for restart recovery
- Event storage semantics are explicit
- Redundant and replayed events do not corrupt state or cause uncontrolled duplication

- [ ] 5.1 Define the minimum persisted Matrix runtime state required for correctness
- [ ] 5.2 Verify sync progress, device keys, and session material survive restart
- [ ] 5.3 Verify room, member, and event persistence support headless inspection operations
- [ ] 5.4 Verify event storage distinguishes runtime state, user-visible history, and derived redundant data
- [ ] 5.5 Review prior room-event redundancy behavior and confirm whether it matches the intended Matrix storage standard

## 6. Headless Client Operations

**Goal**
- Complete the minimum operational feature set required for a usable no-UI Matrix client

**Current Status**
- `Partially available, pending productization`

**Acceptance Standard**
- Operators can inspect rooms, members, and recent history
- Operators can send room and to-device messages
- Operations use the same persisted runtime truth as the long-running client

- [ ] 6.1 Verify joined-room inspection is available as a supported headless operation
- [ ] 6.2 Verify room-member inspection is available as a supported headless operation
- [ ] 6.3 Verify recent-history inspection works from persisted Matrix state
- [ ] 6.4 Verify room-message send is a supported headless operation
- [ ] 6.5 Verify to-device send is a supported headless operation

## 7. Unseal Integration on Top of Matrix

**Goal**
- Re-align unseal workflows so they consume the Matrix client foundation instead of bypassing it

**Current Status**
- `Partially available, pending alignment`

**Acceptance Standard**
- Agent discovery comes from the agents API
- Configuration requests target the correct Matrix identities
- unseal runtime behavior relies on Matrix correctness rather than ad-hoc transport behavior

- [ ] 7.1 Verify agent discovery comes from the agents API rather than Matrix-side heuristics
- [ ] 7.2 Verify selected agents are targeted by Matrix `user_id` for configuration-request messaging
- [ ] 7.3 Verify cloud-agent-initiated contact can trigger a targeted configuration request back to that agent
- [ ] 7.4 Verify locally initiated agent search can trigger a targeted configuration request to the selected agent
- [ ] 7.5 Verify unseal business logic runs on top of the completed Matrix client foundation

## 8. Validation and Sign-Off

**Goal**
- Prove the product behaves as a headless Matrix client with standard-client-level encrypted messaging correctness

**Current Status**
- `Not complete until all prior domains are accepted`

**Acceptance Standard**
- The product can be described as a headless Matrix client, not just a Matrix-enabled runtime

- [ ] 8.1 Validate the OpenSpec change with `openspec validate add-matrix-full-client --strict`
- [ ] 8.2 Validate that each capability domain has evidence for its acceptance standard
- [ ] 8.3 Record any remaining known gaps explicitly before calling the change complete
