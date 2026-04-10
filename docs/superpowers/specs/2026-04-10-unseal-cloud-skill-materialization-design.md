# Unseal Cloud Skill Materialization Design

## Summary

This design adds an explicit path for the unseal runtime to discover cloud
 skills through the cloud API, download skill files through STS-authorized
 object storage, cache them locally by version, and execute them through the
 existing NullClaw local skill runtime.

The design intentionally avoids using A2D for cloud skill discovery. A2D
 remains the transport for context and task orchestration, while cloud skill
 discovery and transfer move onto a cleaner control-plane and data-plane split.

## Problem

The runtime can already see cloud skill metadata, but it still lacks the
 execution bridge that turns those cloud references into something the local
 agent runtime can actually use.

Without that bridge, cloud skills remain discoverable metadata instead of
 executable capabilities.

## Design

### 1. Discovery uses the cloud API

The runtime fetches visible cloud skills for the active agent directly from the
 cloud API. This catalog is lightweight and contains only the metadata needed
 for planning and cache decisions:

- skill identity
- human-readable name and description
- visibility
- manifest versions
- update timestamp
- storage object keys

This metadata is enough to let the planner decide whether a skill is relevant,
 without forcing an immediate download.

### 2. Download uses STS-authorized object storage

When a turn actually needs a cloud skill, the runtime requests a read-scoped
 STS token for the agent and uses it to fetch the referenced objects from
 storage.

This keeps file transfer out of A2D and avoids mixing transport concerns:

- control plane: catalog and metadata
- data plane: skill file transfer
- execution plane: local runtime

### 3. Materialization produces a local skill directory

Downloaded files are written into a temporary directory first. Once the
 required structure is present and validated, the runtime promotes that
 directory into a versioned local cache path.

After promotion, the skill is treated as a normal local skill. The runtime does
 not need a separate cloud skill executor.

### 4. Cache is version-keyed

The cache key is derived from:

- `skill_id`
- `manifest_version`
- `files_manifest_version`

Matching keys reuse the local cache. Changed versions create a new cache
 directory. This keeps cache behavior deterministic and avoids in-place
 mutation.

### 5. Working memory stays separate

Skill cache and working memory solve different problems and should not be
 merged:

- working memory holds runtime context
- skill cache holds materialized executable assets

This keeps cache invalidation and memory synchronization independent.

## Runtime Components

### CloudSkillCatalog

Fetches visible cloud skills for an agent and normalizes them into runtime
 descriptors.

### CloudSkillMaterializer

Resolves a chosen cloud skill into a local cache directory, including cache
 lookup, STS acquisition, download, validation, and publish.

### CachedSkillResolver

Exposes materialized cloud skills through the same local skill path used by
 workspace skills, while still keeping cloud origin metadata available for
 diagnostics.

## Failure Model

- Catalog failure does not block runtime startup, but cloud skill discovery for
  that cycle is unavailable.
- STS or download failure aborts the materialization attempt.
- Partial downloads never become visible cache entries.
- Old valid cache entries remain usable until a new version is fully
  materialized.

## Why This Shape

This design reuses the strongest parts of the current system instead of
 introducing a second skill runtime:

- the cloud API remains the source of truth for visibility and metadata
- storage remains the source of truth for file bytes
- the local skill runtime remains the source of truth for execution

That gives a clean separation of concerns and keeps the implementation easier
 to test, reason about, and evolve.
