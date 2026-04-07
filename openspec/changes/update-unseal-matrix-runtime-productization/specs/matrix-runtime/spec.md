## ADDED Requirements

### Requirement: Matrix Runtime Profiles Are Session-Scoped

The system SHALL scope Matrix runtime state by the tuple
`homeserver + user_id + device_id`.

#### Scenario: Account switch does not reuse another profile's state

- **GIVEN** a device has previously run one Matrix profile
- **WHEN** a different `homeserver + user_id + device_id` profile is started
- **THEN** the new profile uses its own runtime state
- **AND** sync token, cached rooms, cached events, and crypto state do not bleed
  from the previous profile

### Requirement: Sync Daemon Is The Authoritative Ingest Path

The system SHALL use a long-running sync daemon as the authoritative path for
remote Matrix state ingestion.

#### Scenario: Remote Matrix state enters through sync

- **GIVEN** remote room, member, state, timeline, or to-device updates exist
- **WHEN** the local Matrix runtime ingests new Matrix state
- **THEN** the runtime does so through the sync daemon
- **AND** persisted local state is updated from the sync result

### Requirement: Issued Sessions Enter The Formal Sync Lifecycle

The system SHALL move a usable Matrix session into the formal sync-daemon
lifecycle once MAS setup has issued credentials.

#### Scenario: Device verification uses the session-owned sync lifecycle

- **GIVEN** MAS setup has completed and persisted valid Matrix credentials
- **WHEN** device verification or later runtime work needs inbound Matrix events
- **THEN** that work uses the profile's formal sync-daemon lifecycle
- **AND** it does not rely on a separate temporary sync model that diverges from
  normal runtime ingest behavior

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

### Requirement: Immediate Read Commands Use Local Persistent State

The system SHALL support immediate local Matrix reads backed by the persisted
runtime store.

#### Scenario: Context read does not query Matrix directly

- **GIVEN** local room and event history have already been projected by sync
- **WHEN** a read command requests room context
- **THEN** the runtime reads from the local Matrix store
- **AND** it does not perform an ad-hoc remote Matrix query as part of that
  normal read path

### Requirement: Operational Readiness Is Explicitly Derived From Local State

The system SHALL expose a local-only Matrix runtime readiness and diagnostics
surface that is derived from persisted runtime health markers and sync
freshness.

#### Scenario: Readiness decision does not require raw field inference

- **GIVEN** persisted sync success, failure, and freshness markers exist for a
  Matrix profile
- **WHEN** an operator requests readiness diagnostics
- **THEN** the runtime reports an explicit rollout/readiness decision
- **AND** the runtime does not require the operator to infer readiness from raw
  timestamps or failure counters
- **AND** the runtime does not query Matrix remotely as part of that read path

#### Scenario: Stale success is distinct from a failure

- **GIVEN** the last sync succeeded but the success is older than the freshness
  guardrail window and no sync failure is recorded
- **WHEN** readiness diagnostics are requested
- **THEN** the runtime reports `stale`
- **AND** it does not collapse that stale state into a generic failure signal

#### Scenario: Future success timestamps stay blocked

- **GIVEN** the persisted last sync success timestamp is ahead of the local
  clock
- **WHEN** readiness diagnostics are requested
- **THEN** the runtime does not report `ready`
- **AND** it does not mark the rollout gate as passing

### Requirement: Matrix Runtime Readiness Is Reflected In Shared Health

The system SHALL mirror the local Matrix runtime readiness state into the
shared daemon health registry as a named component derived from persisted
runtime state.

#### Scenario: Daemon health exposes matrix runtime status locally

- **GIVEN** the Matrix runtime has persisted sync health markers
- **WHEN** the daemon refreshes shared health state
- **THEN** the registry exposes a profile-scoped `matrix-runtime` component
- **AND** that component is marked healthy only when local readiness is ready
- **AND** degraded, stale, and not-ready local states are surfaced as an error
  component state without remote Matrix queries

#### Scenario: Separate profiles do not overwrite each other

- **GIVEN** two Matrix runtime profiles with different `homeserver + user_id +
  device_id` tuples
- **WHEN** each daemon refreshes shared health state
- **THEN** each profile publishes a distinct registry component
- **AND** one profile's health publication does not overwrite the other's

#### Scenario: Shutdown clears live health state

- **GIVEN** a Matrix runtime profile has published an ok shared health entry
- **WHEN** the daemon stops
- **THEN** the registry transitions that component out of ok/live
- **AND** the stop state is represented without remote Matrix queries

### Requirement: Persisted State Supports Restart Recovery

The system SHALL persist enough Matrix runtime state for correct restart
recovery.

#### Scenario: Restart resumes from persisted runtime state

- **GIVEN** a Matrix runtime profile has previously synced and stored crypto
  state
- **WHEN** the local process restarts
- **THEN** the runtime resumes using persisted sync progress and persisted
  session state
- **AND** it does not behave like a fresh empty profile unless no persisted
  state exists

### Requirement: Crypto Recovery Must Support Out-Of-Order Delivery

The system SHALL recover from out-of-order encrypted delivery without requiring
manual repair for normal cases.

#### Scenario: Room key arrival unlocks pending encrypted payloads

- **GIVEN** an encrypted payload arrives before the required inbound room key
- **WHEN** the room key later arrives for the same session
- **THEN** the runtime imports the session material
- **AND** retries the pending payload through the correct crypto path
