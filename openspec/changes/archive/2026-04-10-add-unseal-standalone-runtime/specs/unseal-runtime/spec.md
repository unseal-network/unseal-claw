## ADDED Requirements

### Requirement: Standalone Unseal Runtime Path

The system SHALL provide a new standalone `unseal` runtime capability under
`src/unseal/runtime/**` that can be developed additively without requiring
phase-1 edits to existing `src/unseal/*.zig` files.

#### Scenario: Additive phase-1 development

- **WHEN** phase 1 of the new runtime is implemented
- **THEN** the new runtime code lives under `src/unseal/runtime/**`
- **AND** the existing `src/unseal/*.zig` execution files remain unchanged
- **AND** shared upstream runtime files are not required to change for the new
  runtime capability to exist

### Requirement: Runtime Identity From Behavior-Defining Fields

The standalone runtime SHALL derive runtime identity from behavior-defining
fields only.

#### Scenario: Message content does not trigger runtime identity change

- **GIVEN** two execution requests with the same provider, model, connection
  parameters, and system prompt
- **AND** different room ids or message content
- **WHEN** runtime identity is derived
- **THEN** both requests produce the same runtime identity

#### Scenario: Provider or soul change triggers runtime identity change

- **GIVEN** two execution requests that differ in provider selection, model, or
  system prompt
- **WHEN** runtime identity is derived
- **THEN** the resulting runtime identities are different

### Requirement: Session Derivation From Canonical Conversation Facts

The standalone runtime SHALL derive conversation session keys from canonical
conversation facts rather than trusting pre-derived session identifiers from the
caller.

#### Scenario: Room conversation key

- **GIVEN** a room conversation with `room_id` and `agent_id`
- **WHEN** the execution planner derives the session key
- **THEN** the session key is `matrix:room:<room_id>:agent:<agent_id>`

#### Scenario: Thread conversation key

- **GIVEN** a threaded conversation with `room_id`, `thread_id`, and `agent_id`
- **WHEN** the execution planner derives the session key
- **THEN** the session key is `matrix:room:<room_id>:thread:<thread_id>:agent:<agent_id>`

### Requirement: Local-First Memory Semantics

The standalone runtime SHALL treat local working memory as authoritative for
execution while treating cloud memory as a reference layer with explicit
freshness handling.

#### Scenario: Cloud reference is newer than local hydration

- **GIVEN** cloud memory revision is newer than the locally hydrated reference
- **WHEN** freshness is evaluated on a new request or session resume
- **THEN** the runtime marks cloud reference state as newer
- **AND** local working memory remains authoritative until local incorporation
  occurs

#### Scenario: Raw room history remains local by default

- **GIVEN** sensitive room content exists only in local session history
- **WHEN** cloud sync policy is evaluated
- **THEN** raw room content is not assumed cloud-safe by default

### Requirement: Selective Cloud Sync Policy

The standalone runtime SHALL support explicit sync-policy classes for local
memory rather than assuming all local memory is cloud-safe.

#### Scenario: Structured task state is eligible for cloud sync

- **GIVEN** a local memory entry represents task status or durable workflow
  state
- **AND** the entry is marked for structured-state sync
- **WHEN** cloud sync policy is evaluated
- **THEN** the entry is eligible for cloud synchronization as structured state

#### Scenario: Local-only memory stays local

- **GIVEN** a local memory entry is marked `local_only`
- **WHEN** cloud sync policy is evaluated
- **THEN** the entry is not selected for cloud synchronization

### Requirement: Dynamic Skill Discovery

The standalone runtime SHALL support dynamic skill discovery without making
skill loading a runtime-reload trigger.

#### Scenario: Skill listing without full preload

- **GIVEN** cloud-visible or local-visible skills are available
- **WHEN** the runtime exposes the skill discovery surface
- **THEN** the agent can list skills and inspect skill files
- **AND** full skill content is loaded only when the agent explicitly reads the
  relevant files

#### Scenario: Skill visibility includes both cloud and local sources

- **GIVEN** cloud-provided skills and locally installed skills are both
  available
- **WHEN** the runtime computes the visible skill catalog
- **THEN** both sources may contribute visible skills
- **AND** local skill visibility remains subject to local policy

#### Scenario: Skill change does not force runtime identity change

- **GIVEN** the visible skill catalog changes without any provider, model, or
  system-prompt change
- **WHEN** runtime identity is derived
- **THEN** the runtime identity does not change solely because of that skill
  catalog change

### Requirement: Gateway-Callable Conversation Execution

The standalone runtime SHALL expose a transport-neutral conversation execution
entrypoint for normalized requests.

#### Scenario: Execute conversation turn

- **GIVEN** a normalized runtime spec and execution request for a
  conversational turn
- **WHEN** the standalone runtime executor is called
- **THEN** the runtime executes the turn through its local execution path
- **AND** returns a local execution result without requiring Matrix event
  parsing inside the executor

#### Scenario: Gateway-first integration

- **GIVEN** phase 1 has not yet rewired Matrix or channel transport
- **WHEN** the standalone runtime is exercised
- **THEN** gateway or an equivalent explicit adapter can call the executor
- **AND** no Matrix event parsing is required inside the runtime entrypoint

### Requirement: Session History And Working Memory Separation

The standalone runtime SHALL treat room history and agent working memory as
different layers with different responsibilities.

#### Scenario: Conversation continuity uses room history

- **GIVEN** a room conversation continues across multiple turns
- **WHEN** the runtime loads conversation context
- **THEN** room or thread session history is used for dialogue continuity

#### Scenario: Reusable facts belong to working memory

- **GIVEN** a stable fact or important summary has been promoted into working
  memory
- **WHEN** a later request is planned
- **THEN** the runtime may use working memory as reusable context without
  requiring replay of all raw room history

### Requirement: Compatibility Fixtures For Logic Alignment

The standalone runtime SHALL provide compatibility fixtures or golden cases that
pin its execution logic semantics independently of implementation structure.

#### Scenario: Contract behavior stays explicit

- **GIVEN** the standalone runtime and upstream logic evolve independently
- **WHEN** compatibility cases are run
- **THEN** runtime identity, session derivation, memory freshness, and skill
  semantics remain explicitly testable against the documented contract
