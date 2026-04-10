# unseal-runtime Specification

## Purpose
TBD - created by archiving change add-unseal-chat-command. Update Purpose after archive.
## Requirements
### Requirement: Top-Level Chat Command

The system SHALL provide a top-level `unseal chat` command for direct
conversations with a selected cloud agent.

The command SHALL default to `local` mode.

`--message` SHALL invoke a single-turn interaction that sends one user message,
waits for one assistant response, and then exits.

Without `--message`, the command SHALL enter an interactive REPL that accepts
multiple turns until the user exits in local mode.

#### Scenario: Default local mode

- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL refresh agent configuration through the verified
  A2D path when needed
- **AND** execute the conversation locally using the runtime lease for that
  agent
- **AND** keep the chat transcript only in local temporary process state
- **AND** surface the assistant response to the caller on success

#### Scenario: Interactive local REPL

- **WHEN** the user runs `unseal chat --agent Cloud Agent`
- **THEN** the command SHALL enter an interactive REPL
- **AND** keep the transcript only in local temporary process state while the
  process remains running
- **AND** surface the assistant response to the caller on each successful turn

#### Scenario: Explicit online mode

- **WHEN** the user runs
  `unseal chat --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL resolve a Matrix DM room for the target agent
- **AND** send the message through Matrix DM
- **AND** surface the assistant response to the caller on success
- **AND** return structured result metadata that identifies the DM room used

### Requirement: Chat Output Contract

The system SHALL define distinct text and `--json` output contracts for
successful single-turn `unseal chat` invocations.

#### Scenario: Default text output returns assistant response only

- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL print only the assistant response on standard
  output
- **AND** it SHALL NOT include room metadata in the default text output

#### Scenario: Json output includes assistant output and room metadata

- **WHEN** the user runs
  `unseal chat --json --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL return a structured result object
- **AND** that object SHALL include `assistant_output`
- **AND** it SHALL include the DM room metadata used for the online request

### Requirement: Local Repl Only

The system SHALL support REPL behavior for `unseal chat` only in local mode,
and `--mode online` SHALL remain single-turn only in this version.

#### Scenario: Local mode can enter repl

- **WHEN** the user runs `unseal chat --agent Cloud Agent --repl`
- **THEN** the command SHALL enter a local REPL session
- **AND** it SHALL keep transcript state only in local temporary process state

#### Scenario: Online mode without message is unsupported

- **WHEN** the user runs `unseal chat --mode online --agent Cloud Agent`
- **THEN** the command SHALL return an unsupported-operation error
- **AND** it SHALL NOT start a REPL session

### Requirement: Cloud Skill Discovery Uses The Cloud API

The system SHALL discover cloud-visible skills for an agent through the cloud
 API control plane instead of A2D capability discovery.

#### Scenario: Runtime refreshes visible cloud skills for an agent

- **WHEN** the runtime needs the visible cloud skill catalog for an agent
- **THEN** it SHALL fetch that catalog from the cloud API
- **AND** it SHALL NOT depend on A2D capability messages for cloud skill
  discovery

#### Scenario: Catalog fetch failure does not block runtime startup

- **WHEN** the cloud skill catalog request fails
- **THEN** the runtime SHALL continue without exposing refreshed cloud skill
  entries for that cycle
- **AND** it SHALL report a clear failure signal for diagnostics

### Requirement: Cloud Skill Materialization Uses STS-Authorized Object Storage

The system SHALL materialize cloud skill files through object storage access
 authorized by cloud-issued STS credentials.

#### Scenario: Cache miss triggers STS-backed materialization

- **WHEN** the runtime selects a cloud skill whose versioned cache entry is
  missing
- **THEN** it SHALL request storage authorization through an STS token
- **AND** it SHALL download the referenced skill files from object storage
- **AND** it SHALL validate those files before publishing them to the local
  cache

#### Scenario: Materialization failure leaves cache consistent

- **WHEN** STS acquisition, download, or validation fails during
  materialization
- **THEN** the runtime SHALL fail that materialization attempt explicitly
- **AND** it SHALL NOT publish a partial skill into the local cache
- **AND** it SHALL preserve the last valid cached version if one exists

### Requirement: Cloud Skills Execute Through The Local Skill Runtime

The system SHALL execute selected cloud skills by materializing them into a
 standard local skill directory and then invoking the existing local skill
 runtime.

#### Scenario: Materialized cloud skill is loaded as a local skill

- **WHEN** a cloud skill has been materialized successfully
- **THEN** the runtime SHALL expose it through the same local skill loading
  path used for workspace-installed skills
- **AND** execution SHALL reuse the existing local skill runtime contract

#### Scenario: Cloud skill execution preserves origin metadata for diagnostics

- **WHEN** a materialized cloud skill is executed
- **THEN** the runtime MAY retain origin metadata for diagnostics
- **AND** the execution path SHALL NOT require a separate cloud-only skill
  executor

### Requirement: Cloud Skill Cache Is Version-Keyed

The system SHALL cache materialized cloud skills using a version key derived
 from cloud-provided version metadata.

#### Scenario: Matching version reuses local cache

- **WHEN** the runtime requests a cloud skill whose cached version key matches
  the current cloud metadata
- **THEN** it SHALL reuse the existing local cache entry
- **AND** it SHALL NOT re-download the skill files for that request

#### Scenario: Version change invalidates old cache entry for new execution

- **WHEN** the cloud metadata changes the materialization version key
- **THEN** the runtime SHALL materialize a new cache entry for that version
- **AND** it SHALL use the new cache entry for subsequent execution

### Requirement: Skill Cache And Working Memory Remain Separate

The system SHALL keep cloud skill cache state separate from agent and room
 working memory.

#### Scenario: Working memory is not used as cloud skill storage

- **WHEN** the runtime downloads or refreshes a cloud skill
- **THEN** it SHALL store only skill assets and cache metadata in the cloud
  skill cache
- **AND** it SHALL NOT treat working memory as the persistence layer for skill
  files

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

