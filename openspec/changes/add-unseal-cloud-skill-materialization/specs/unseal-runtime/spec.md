## ADDED Requirements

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
