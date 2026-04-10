# Change: add-unseal-cloud-skill-materialization

## Why

The current unseal runtime can discover cloud-visible skills as metadata, but
 it does not yet provide a complete path to materialize those skills locally
 and execute them through the existing NullClaw skill runtime.

Cloud skill discovery, file transfer, and local execution need a single,
 explicit contract so the runtime can discover skills without A2D, download
 them through storage authorization, cache them safely, and execute them using
 the same local skill surface as workspace-installed skills.

## What Changes

- Add a cloud skill materialization contract for the unseal runtime.
- Define cloud skill discovery through the cloud API rather than A2D.
- Define file download through storage authorization obtained from STS tokens.
- Define version-keyed local caching for materialized cloud skills.
- Define execution behavior that converts a selected cloud skill into a local
  temporary skill directory before invoking the existing local skill runtime.
- Define failure behavior for catalog fetch, STS fetch, download, validation,
  and cache invalidation.

## Impact

- Affected specs:
  - `unseal-runtime`
- Affected design docs:
  - `docs/superpowers/specs/2026-04-10-unseal-cloud-skill-materialization-design.md`
- Affected code:
  - `src/unseal/runtime/device_host.zig`
  - `src/unseal/runtime/skill_client.zig`
  - `src/unseal/runtime/**`
  - `src/agent/prompt.zig`
  - `src/skills.zig`
