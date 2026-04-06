## Context

Unseal is being developed in a fork that still tracks upstream NullClaw. The repo keeps the full upstream codebase, but only the Unseal product is intended for downstream release. Recent work added MAS login flow, Matrix transport, and SAS device verification, which increased the amount of Unseal-specific code living in shared directories.

The main engineering constraint is upstream sync cost. The preferred shape is not maximum reuse at any cost; it is minimum long-term merge pressure while keeping the product functional.

## Goals

- Move Unseal-owned implementation into `src/unseal/**`
- Preserve current MAS setup and device-verification behavior during the move
- Keep shared NullClaw files as thin as possible
- Support dual entrypoints in the build so Unseal can be released independently

## Non-Goals

- Do not redesign runtime semantics beyond what is necessary to move ownership
- Do not introduce a compatibility layer that keeps both old and new Unseal paths alive
- Do not remove the upstream `nullclaw` source tree from the repository
- Do not change protocol semantics for MAS login or SAS verification in this refactor

## Decisions

### Decision: Use a dedicated `src/unseal/**` product tree

All Unseal-owned files move under a single top-level tree. This is the primary mechanism for reducing merge pressure because future product changes stay isolated from shared NullClaw paths.

### Decision: Keep only thin bridge edits in shared files

Shared files may still need minimal edits in:

- `build.zig`
- `src/root.zig`
- `src/channels/root.zig`
- `src/main.zig` or other retained entry/export shims

These edits must stay declarative: import new modules, register them, or route to a dedicated entrypoint. Shared files must not continue to own Unseal business logic.

### Decision: Build both `nullclaw` and `unseal`

The repository needs two executable targets so Unseal can have its own entrypoint without deleting the upstream one. This keeps local compatibility and upstream sync straightforward while letting downstream packaging publish only the Unseal binary.

### Decision: Delete old Unseal implementation files after migration

The refactor should not leave long-lived wrappers in the previous locations. Wrappers preserve short-term compatibility but keep the merge surface large, which defeats the purpose of this change.

## Target Layout

The intended ownership boundary is:

```text
src/
  unseal/
    main.zig
    entry.zig
    config_bridge.zig
    setup.zig
    verification_ui.zig
    channel.zig
    approval.zig
    provider_queue.zig
    crypto/
      device_verification.zig
      device_verification_debug.zig
      device_verification_messages.zig
      device_verification_session.zig
      device_verification_session_test.zig
    matrix/
      client.zig
      events.zig
      root.zig
      store.zig
    protocol/
      a2d.zig
      d2d.zig
      virtual_room.zig
```

Shared NullClaw code remains in the existing directories. If a moved file still contains shared functionality after review, that shared functionality should be split out explicitly rather than keeping the full Unseal file in a shared path.

## Migration Strategy

### Phase 1: Create new Unseal tree and dual-entry build wiring

- Add `src/unseal/main.zig`, `src/unseal/entry.zig`, and `src/unseal/config_bridge.zig`
- Update `build.zig` to compile both entrypoints
- Add minimal export plumbing in `src/root.zig`

### Phase 2: Move setup and verification presentation

- Move `src/channels/unseal_setup.zig`
- Move `src/channels/unseal_verification.zig`
- Repoint imports and tests

### Phase 3: Move device verification core

- Move `src/crypto/device_verification*.zig`
- Keep tests green during each step

### Phase 4: Move channel, approval, queue, protocol, and Matrix adapters

- Move `src/channels/unseal.zig`
- Move `src/channels/unseal_approval.zig`
- Move `src/channels/unseal_provider_queue.zig`
- Move Unseal-owned protocol and Matrix files

### Phase 5: Delete old paths and shrink shared bridges

- Remove old source files
- Make sure shared imports point only at `src/unseal/**`
- Run full validation

## Risks / Trade-offs

- Large file moves can temporarily increase churn and break imports if done too broadly in one patch
  - Mitigation: execute in phases with tests after each stage
- Some files in `src/matrix/` or `src/protocol/` may turn out to be partially shared
  - Mitigation: split shared helpers deliberately instead of forcing an all-or-nothing move
- Dual entrypoints add small build complexity
  - Mitigation: keep build changes narrow and avoid feature flags

## Validation

- `openspec validate refactor-unseal-product-layout --strict`
- `zig test src/main.zig`
- `zig test src/channels/unseal_setup.zig`
- `zig test src/crypto/device_verification_messages.zig`
- `zig test src/crypto/device_verification_session_test.zig`
- `zig build test --summary all`
