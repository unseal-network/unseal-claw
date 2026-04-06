## 1. Planning

- [ ] 1.1 Confirm the exact set of Unseal-owned files that will move into `src/unseal/**`
- [ ] 1.2 Add the OpenSpec proposal, design, tasks, and spec delta for the refactor
- [ ] 1.3 Run `openspec validate refactor-unseal-product-layout --strict`

## 2. Entry and Build Separation

- [ ] 2.1 Add `src/unseal/main.zig`, `src/unseal/entry.zig`, and `src/unseal/config_bridge.zig`
- [ ] 2.2 Move Unseal entry orchestration out of `src/main.zig`
- [ ] 2.3 Update `build.zig` to build both `nullclaw` and `unseal`
- [ ] 2.4 Keep shared edits limited to thin wiring and exports
- [ ] 2.5 Add or update focused tests for CLI parsing and entry routing

## 3. Setup and Verification UI Migration

- [ ] 3.1 Move MAS setup flow code from `src/channels/unseal_setup.zig` into `src/unseal/setup.zig`
- [ ] 3.2 Move verification UI helpers from `src/channels/unseal_verification.zig` into `src/unseal/verification_ui.zig`
- [ ] 3.3 Repoint imports and preserve `--unseal-verify-debug`
- [ ] 3.4 Update focused setup/verification tests

## 4. Device Verification Core Migration

- [ ] 4.1 Move `src/crypto/device_verification.zig` into `src/unseal/crypto/device_verification.zig`
- [ ] 4.2 Move debug, message, and session helpers into `src/unseal/crypto/`
- [ ] 4.3 Move the session regression tests into `src/unseal/crypto/`
- [ ] 4.4 Repoint imports without changing SAS behavior
- [ ] 4.5 Run focused verification tests

## 5. Channel, Matrix, and Protocol Migration

- [ ] 5.1 Move `src/channels/unseal.zig`, `src/channels/unseal_approval.zig`, and `src/channels/unseal_provider_queue.zig` into `src/unseal/`
- [ ] 5.2 Move Unseal-owned Matrix files into `src/unseal/matrix/`
- [ ] 5.3 Move Unseal-owned protocol files into `src/unseal/protocol/`
- [ ] 5.4 Update channel registration and root exports to point at the new tree
- [ ] 5.5 Delete superseded old-path files

## 6. Validation

- [ ] 6.1 Run focused tests for moved files
- [ ] 6.2 Run `zig build test --summary all`
- [ ] 6.3 Run `zig build -Doptimize=ReleaseSmall`
- [ ] 6.4 Update related docs to match the new source layout
