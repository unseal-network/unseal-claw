## Context

The current unseal runtime already has the beginnings of a cloud skill control
 plane:

- `SkillClient` can list cloud-visible skills for an agent.
- `SkillClient` can fetch skill detail records.
- `SkillClient` can request storage STS tokens.

What is missing is the execution bridge from cloud metadata to local runtime
 behavior. The runtime needs a single, deterministic way to discover visible
 cloud skills, download only the files it needs, cache them locally, and then
 execute them through the existing local skill system.

The design must preserve these boundaries:

- A2D remains a task and context transport, not a skill catalog transport.
- Cloud skill metadata discovery remains on the HTTP control plane.
- Skill file transfer remains on the object-storage data plane.
- Execution remains local and reuses the existing NullClaw skill loader and
  prompt composition model.

## Goals

- Discover cloud-visible skills without using A2D capability enumeration.
- Download cloud skill files only on demand.
- Reuse the existing local skill runtime instead of building a second skill
  executor.
- Cache materialized cloud skills by version so repeated use is cheap and
  deterministic.
- Support explicit refresh and automatic invalidation when cloud versions
  change.
- Keep failure handling explicit and non-destructive.

## Non-Goals

- Replace local workspace skills with cloud-only skills.
- Keep cloud skills continuously synchronized in the background.
- Store chat transcripts or working memory inside skill cache state.
- Make cloud skill files executable directly from object storage without local
  materialization.
- Expand A2D to serve as a cloud skill discovery protocol.

## Decisions

- Decision: cloud skill discovery uses the cloud API.
  - The runtime fetches cloud-visible skill catalog entries from the cloud
    control plane for a specific agent.
  - Discovery does not depend on A2D capability messages.

- Decision: cloud skill file download uses storage authorization from STS.
  - The runtime requests a read-scoped STS token for the target agent.
  - The runtime uses that storage authorization to fetch the referenced skill
    files from object storage.
  - This keeps business metadata and file transfer concerns separate.

- Decision: execution reuses the local skill runtime.
  - A selected cloud skill is materialized into a standard local temporary
    skill directory.
  - Once materialized, the runtime treats it as an ordinary local skill for
    loading, prompting, and execution.

- Decision: caching is version-keyed and mixed-mode.
  - The runtime caches by `skill_id + manifest_version +
    files_manifest_version`.
  - Matching versions reuse the existing local cache.
  - Version changes trigger a new materialization instead of in-place mutation.
  - The system may also provide manual refresh to bypass the cache.

- Decision: materialization is atomic.
  - Downloads go to a temporary directory first.
  - The runtime validates required files before promoting that directory into
    the durable cache path.
  - Failed downloads must not leave partial cached skills behind.

- Decision: memory remains separate from skill cache.
  - Agent working memory and room working memory remain runtime state.
  - Skill cache contains only materialized skill assets and metadata needed to
    reuse them safely.

## Components

### CloudSkillCatalog

Responsible for:

- fetching visible cloud skills for an agent from the cloud API
- normalizing cloud metadata into a planner-friendly in-memory shape
- exposing lightweight descriptors to the runtime and planner without
  downloading files

Required fields:

- `skill_id`
- `original_skill_id`
- `name`
- `description`
- `visibility`
- `manifest_version`
- `files_manifest_version`
- `updated_at`
- `s3_keys`

### CloudSkillMaterializer

Responsible for:

- resolving a chosen cloud skill reference into a concrete local cache path
- checking the local version-keyed cache
- requesting STS credentials when a cache miss or forced refresh occurs
- downloading all required skill files from object storage
- validating the result and promoting it to the local cache

The main entrypoint is:

- `ensureCloudSkillMaterialized(agent_id, skill_id, refresh_policy)`

### CachedSkillResolver

Responsible for:

- exposing materialized cloud skills through the same shape used by local
  skills
- merging cached cloud skills into the runtime-visible skill set for the
  current execution only
- keeping cloud origin metadata available for diagnostics without changing the
  execution contract

## Data Flow

1. The runtime fetches cloud skill catalog entries for the active agent.
2. The planner sees those skills as visible cloud references, not downloaded
   content.
3. When a turn needs a cloud skill, the runtime calls
   `ensureCloudSkillMaterialized`.
4. The materializer checks the local cache using the version key.
5. On a cache miss, the runtime requests an STS token scoped for read access.
6. The runtime downloads the skill files referenced by the cloud record.
7. The runtime validates the downloaded structure.
8. The runtime promotes the validated directory into the versioned cache.
9. The execution layer loads that directory through the same local skill path
   used for workspace skills.

## Local Cache Layout

Recommended cache root:

- `~/.nullclaw/cache/cloud-skills/`

Recommended layout:

- `<cache-root>/<skill-id>/<version-hash>/SKILL.md`
- `<cache-root>/<skill-id>/<version-hash>/skill.json`
- `<cache-root>/<skill-id>/<version-hash>/...other files...`

The version hash is derived from:

- `skill_id`
- `manifest_version`
- `files_manifest_version`

If the cloud record does not provide `skill.json`, the materializer creates a
 minimal generated manifest that records:

- skill name
- description
- version metadata
- `origin = "cloud"`
- `cloud_skill_id`

## Error Handling

- Catalog fetch failure:
  - Do not block the runtime.
  - Do not expose stale cloud skill entries as fresh state.
  - Log a clear warning and continue without cloud skill discovery for that
    refresh cycle.

- STS token fetch failure:
  - Fail the materialization request explicitly.
  - Do not silently degrade to A2D or other transport paths.

- Download failure:
  - Delete the temporary directory.
  - Leave the last valid cache version untouched.

- Validation failure:
  - Reject the materialized skill.
  - Do not publish it into the visible local skill set.

- Cache version mismatch:
  - Materialize a new cache directory.
  - Old versions may be cleaned later, but cleanup must not block execution.

## Risks / Trade-offs

- Risk: object storage integration adds implementation complexity.
  - Mitigation: keep discovery, transfer, and execution in separate modules and
    reuse the existing local skill loader.

- Risk: stale cache could hide cloud updates.
  - Mitigation: version-keyed directories plus explicit refresh support.

- Risk: cloud skill format drift could create partial local state.
  - Mitigation: atomic download-to-temp followed by validation before publish.

- Risk: planner confusion between local and cloud skills.
  - Mitigation: keep origin metadata visible in discovery while normalizing the
    execution contract after materialization.

## Validation Strategy

- Validate the OpenSpec change with strict validation.
- Keep the specification focused on observable runtime behavior and lifecycle
  boundaries.
- Follow-on implementation must include deterministic tests for:
  - catalog discovery
  - cache hit and cache miss
  - STS acquisition
  - failed download cleanup
  - version invalidation
  - local execution of a materialized cloud skill
