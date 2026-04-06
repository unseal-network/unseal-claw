## ADDED Requirements

### Requirement: Dedicated Unseal Source Tree
The repository SHALL keep Unseal-owned product code under `src/unseal/` rather than scattering it across shared NullClaw directories.

#### Scenario: New Unseal work lands in product-owned paths
- **WHEN** a developer adds or modifies Unseal entry, setup, verification, Matrix, or protocol code
- **THEN** the implementation lives under `src/unseal/**` unless the code is demonstrably shared NullClaw infrastructure

#### Scenario: Shared files stay thin
- **WHEN** a shared file such as `src/root.zig`, `src/channels/root.zig`, or `src/main.zig` references Unseal functionality
- **THEN** it only imports, exports, registers, or routes to `src/unseal/**` code instead of embedding Unseal business logic

### Requirement: Dual Executable Entry Points
The build SHALL support both the upstream `nullclaw` entrypoint and a dedicated `unseal` entrypoint.

#### Scenario: Repository builds both products
- **WHEN** the build is configured for normal development
- **THEN** it can compile a `nullclaw` executable and a separate `unseal` executable from distinct entry modules

#### Scenario: Downstream release can publish Unseal only
- **WHEN** downstream packaging prepares a release for the fork
- **THEN** it can choose the `unseal` binary without removing the upstream `nullclaw` entrypoint from source control

### Requirement: Migration Removes Old Unseal Paths
The refactor SHALL delete superseded Unseal implementation files from their previous shared locations after the new tree is wired.

#### Scenario: Refactor completes without compatibility wrappers
- **WHEN** a moved Unseal module has been re-imported from `src/unseal/**`
- **THEN** the previous implementation file is removed instead of kept as a long-lived forwarding wrapper

#### Scenario: Existing behavior is preserved during relocation
- **WHEN** the move completes
- **THEN** MAS setup and device verification still execute through the new `src/unseal/**` paths without user-visible regression
