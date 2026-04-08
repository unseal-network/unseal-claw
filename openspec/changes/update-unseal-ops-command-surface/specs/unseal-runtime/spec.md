## ADDED Requirements

### Requirement: Unseal Ops Surface Is Productized For Humans And Machines

The system SHALL provide a stable `unseal ops` command surface that is usable by
humans directly and by AI or scripts programmatically.

#### Scenario: Bare ops invocation prints enhanced help

- **GIVEN** the user runs `unseal ops` without a subcommand
- **WHEN** the command surface renders usage information
- **THEN** it prints grouped enhanced help instead of failing with
  `MissingCommand`

#### Scenario: Every user-facing ops command supports structured output

- **GIVEN** a user-facing `unseal ops` command returns data
- **WHEN** the caller passes `--json`
- **THEN** the command returns a structured JSON representation of the result
- **AND** the same command still supports a human-readable default output mode

### Requirement: User-Facing Ops Commands Hide Raw Matrix Payload Assembly

The system SHALL expose high-level user-facing send commands that do not require
manual Matrix JSON payload construction.

#### Scenario: Room send accepts semantic inputs

- **GIVEN** a caller wants to send a room message
- **WHEN** they provide semantic inputs such as `room_id`, `message`,
  `mention`, and `reply_to`
- **THEN** the CLI accepts those semantic fields directly
- **AND** it does not require the caller to provide raw Matrix `content_json`

#### Scenario: Raw payload commands are explicit escape hatches

- **GIVEN** a caller needs a low-level Matrix debug or protocol path
- **WHEN** they use a raw command
- **THEN** the raw command remains available as an explicit advanced/debug
  surface
- **AND** raw payload entry is not the primary user-facing send workflow

### Requirement: Ops Chat Targets Agents By User Identity

The system SHALL support user-targeted chat commands through `unseal ops`.

#### Scenario: Chat command sends without explicit room id

- **GIVEN** a caller knows the target agent `user_id`
- **WHEN** they run the chat command with a message
- **THEN** the system resolves a DM room for that user
- **AND** it sends the message without requiring the caller to know the room id

### Requirement: Ops Runtime Status Is Consolidated

The system SHALL provide a primary runtime status command for operator-facing
status checks.

#### Scenario: Consolidated runtime status summarizes sync readiness

- **GIVEN** the local Matrix runtime has persisted sync and health state
- **WHEN** a caller requests runtime status
- **THEN** the CLI returns a single primary status view covering sync progress,
  readiness, freshness, and degraded conditions

