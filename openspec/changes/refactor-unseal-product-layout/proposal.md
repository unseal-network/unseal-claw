# Change: Refactor Unseal Product Layout

## Why

The current Unseal-specific code is scattered across shared NullClaw directories such as `src/main.zig`, `src/channels/`, `src/crypto/`, and `src/matrix/`. That layout raises upstream merge cost because Unseal product work keeps modifying files that upstream also changes frequently.

The project now needs a cleaner ownership boundary: keep NullClaw source intact for upstream sync, but move Unseal product code into a dedicated `src/unseal/` tree and expose it through a dedicated build target.

## What Changes

- Add a dedicated `src/unseal/` product tree and move Unseal-owned entry, setup, verification, protocol, and Matrix adapter code into it.
- Keep shared NullClaw modules in place and limit shared-file edits to thin bridge points such as module exports, channel registration, and build wiring.
- Add dual executable wiring in `build.zig` so the repository can build both `nullclaw` and `unseal`, while Unseal remains the primary product for downstream release.
- Remove old Unseal implementation files from shared locations after the new tree is wired and tested; do not keep long-lived compatibility wrappers.

## Impact

- Affected specs: `unseal-product-layout`
- Affected code: `build.zig`, `src/root.zig`, `src/channels/root.zig`, `src/main.zig`, `src/channels/unseal*.zig`, `src/crypto/device_verification*.zig`, `src/matrix/*.zig`, `src/protocol/*.zig`
