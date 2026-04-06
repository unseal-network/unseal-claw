## ADDED Requirements

### Requirement: Sync Runtime
The product SHALL operate as a headless Matrix client whose authoritative runtime state is driven by incremental `/sync`.

#### Scenario: Incremental sync resume after restart
- **WHEN** the client restarts after previously completing one or more sync cycles
- **THEN** it resumes from persisted sync progress instead of restarting from an implicit full sync

#### Scenario: Sync handles core Matrix runtime inputs
- **WHEN** a sync response includes joined-room updates, to-device updates, device-list changes, and one-time-key counts
- **THEN** all of those inputs are consumed through the sync runtime and made available to downstream Matrix client behavior

#### Scenario: Sync retry preserves correctness
- **WHEN** a sync request times out or a short-lived network failure occurs
- **THEN** the client retries without silently dropping already acknowledged state or replaying state in a way that corrupts local truth

### Requirement: Device and Session Lifecycle
The product SHALL maintain device state, device keys, one-time keys, and Olm session lifecycle with standard Matrix client correctness after device verification has already been completed.

#### Scenario: Device list change triggers refresh
- **WHEN** the sync runtime receives `device_lists.changed` for one or more users
- **THEN** the client refreshes its relevant device-key state for those users

#### Scenario: Missing session triggers outbound session establishment
- **WHEN** the client must send encrypted data to a device with no usable outbound Olm session
- **THEN** it claims one-time keys, establishes an outbound session, persists the resulting state, and continues the send flow without manual intervention

#### Scenario: Restart preserves usable session state
- **WHEN** the client restarts after previously establishing device sessions
- **THEN** it restores sufficient state to continue encrypted communication without rebuilding all sessions from scratch

### Requirement: To-Device Secure Messaging
The product SHALL support reliable receive and send behavior for encrypted to-device messaging, including Matrix key-delivery traffic and unseal A2D/D2D traffic.

#### Scenario: Inbound encrypted to-device payload decrypts
- **WHEN** a to-device `m.room.encrypted` event arrives for a device that has valid inbound Olm session state
- **THEN** the client decrypts the payload and processes the inner event according to its type

#### Scenario: Room key arrival unblocks pending encrypted payload
- **WHEN** an encrypted payload arrives before the Megolm key needed to decrypt it
- **THEN** the payload is retained and retried after the corresponding `m.room_key` is received and imported

#### Scenario: Proactive to-device send targets selected Matrix identity
- **WHEN** the client proactively sends a to-device message to a selected Matrix user and device target
- **THEN** the message is encrypted and delivered using the client’s standard to-device send path rather than an ad-hoc or self-broadcast shortcut

### Requirement: Encrypted Room Messaging
The product SHALL behave as a standard Matrix client in encrypted rooms using `m.megolm.v1.aes-sha2`.

#### Scenario: Encrypted room is recognized from room state
- **WHEN** the client observes room state declaring `m.room.encryption` with algorithm `m.megolm.v1.aes-sha2`
- **THEN** the room is treated as encrypted for subsequent receive and send behavior

#### Scenario: Inbound encrypted room event decrypts when session exists
- **WHEN** an encrypted room timeline event arrives and the corresponding inbound Megolm session material is available
- **THEN** the client decrypts the event and preserves both the encrypted event and its decrypted form for runtime use

#### Scenario: Outbound encrypted room send establishes required room-key state
- **WHEN** the client sends a message into an encrypted room without a reusable outbound Megolm session
- **THEN** it creates the necessary outbound session state, distributes required room-key material, and sends the encrypted room event

#### Scenario: Standard client can decrypt outbound room message
- **WHEN** this client sends an encrypted room message to an encrypted room with standard Matrix clients as recipients
- **THEN** those clients can decrypt the message without requiring non-standard compatibility behavior

### Requirement: Matrix Runtime Storage
The product SHALL persist the minimum Matrix runtime state required for correct restart recovery, encrypted-message continuity, and headless inspection.

#### Scenario: Sync progress survives restart
- **WHEN** the client restarts after processing sync responses
- **THEN** persisted sync progress is available for incremental resume

#### Scenario: Device and session state survive restart
- **WHEN** the client restarts after establishing device and room encryption state
- **THEN** persisted device keys, Olm sessions, and Megolm sessions are available for subsequent encrypted communication

#### Scenario: Room history remains inspectable
- **WHEN** the client has processed room timeline events
- **THEN** persisted room, member, and event state is sufficient for headless inspection of recent Matrix activity

#### Scenario: Redundant events do not corrupt local truth
- **WHEN** the client observes replayed, duplicate, or otherwise redundant event data
- **THEN** local runtime truth and stored history remain internally consistent

### Requirement: Headless Client Operations
The product SHALL expose the minimum operational surface required to use it as a no-UI Matrix client.

#### Scenario: Operator inspects joined rooms
- **WHEN** an operator requests current joined-room state
- **THEN** the client exposes room identity and basic room metadata from persisted Matrix state

#### Scenario: Operator inspects room members
- **WHEN** an operator requests member state for a room
- **THEN** the client exposes persisted membership state for that room

#### Scenario: Operator inspects recent room history
- **WHEN** an operator requests recent room history
- **THEN** the client exposes recent events from persisted Matrix state, including a clear distinction between decrypted and not-yet-decrypted encrypted events

#### Scenario: Operator sends a room message
- **WHEN** an operator requests a room-message send
- **THEN** the client sends the message using the correct plaintext or encrypted room path for that room

#### Scenario: Operator sends a to-device message
- **WHEN** an operator requests a to-device send
- **THEN** the client sends the message using the same to-device correctness rules as the runtime path
