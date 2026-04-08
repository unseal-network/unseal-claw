## MODIFIED Requirements

### Requirement: Immediate Send Commands Bypass The Sync Loop

The system SHALL support immediate outbound Matrix sends without routing those
operations through the sync loop.

#### Scenario: Room message send is immediate

- **GIVEN** the local runtime needs to send a room or DM message
- **WHEN** the send command is executed
- **THEN** the runtime performs the outbound Matrix send directly
- **AND** the send does not wait for or run inside the sync loop

#### Scenario: To-device send is immediate

- **GIVEN** the local runtime needs to send a to-device message
- **WHEN** the send command is executed
- **THEN** the runtime performs the outbound Matrix send directly
- **AND** the send does not route through the sync loop

#### Scenario: Semantic room send fields are expanded by runtime helpers

- **GIVEN** a caller provides high-level room send inputs such as `message`,
  `mention`, and `reply_to`
- **WHEN** the runtime executes the send
- **THEN** the runtime constructs the required Matrix event content internally
- **AND** the caller does not need to provide the final Matrix `content_json`

## ADDED Requirements

### Requirement: History Reads Prefer Decrypted Normalized Events

The system SHALL expose room history through normalized event records that
prefer decrypted content over raw encrypted Matrix payloads.

#### Scenario: Decrypted room messages are returned as parsed content

- **GIVEN** a room event has decrypted content in the local Matrix store
- **WHEN** a history read is requested
- **THEN** the runtime returns a normalized event view derived from the
  decrypted content
- **AND** the default user-facing output does not primarily display the raw
  encrypted payload

#### Scenario: Undecrypted events remain explicit

- **GIVEN** a room event could not be decrypted
- **WHEN** a history read is requested
- **THEN** the runtime marks the event as encrypted or undecrypted
- **AND** raw encrypted fields are only exposed as fallback/debug information

### Requirement: DM Resolution Is Built On Matrix Runtime State

The system SHALL support user-targeted DM resolution for chat-oriented commands.

#### Scenario: Existing DM room is reused

- **GIVEN** the local Matrix store already contains a suitable DM room for the
  local user and a target user
- **WHEN** a chat command targets that user
- **THEN** the runtime resolves the existing DM room
- **AND** sends the message through that room

#### Scenario: Missing DM room is created before first send

- **GIVEN** no suitable DM room exists for the target user
- **WHEN** a chat command targets that user
- **THEN** the runtime creates or initializes a DM room and invites the target
  user as needed
- **AND** the message send uses the resolved room after creation succeeds

