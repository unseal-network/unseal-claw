## ADDED Requirements

### Requirement: Unseal Repair Surfaces Matrix Room-Key Backup Operations
The system SHALL expose Matrix room-key backup repair commands through the user-facing `unseal ops repair` command surface.

#### Scenario: Repair status reports backup state
- **WHEN** an operator requests room-key backup status through `unseal ops repair`
- **THEN** the command reports whether a backup version exists, whether it is trusted, and whether uploads or restores are currently available

#### Scenario: Repair restore uses local recovery material
- **WHEN** an operator requests room-key backup restore through `unseal ops repair`
- **THEN** the command uses local-only backup recovery material from existing encrypted recovery storage or direct recovery-key input
- **AND** it does not require the operator to upload the recovery material to Matrix

#### Scenario: Repair create initializes backup state
- **WHEN** an operator requests room-key backup creation through `unseal ops repair`
- **THEN** the command creates a new server-side backup version and records the private backup key in protected local-only recovery storage

#### Scenario: Repair upload targets trusted backups only
- **WHEN** an operator requests room-key backup upload through `unseal ops repair`
- **THEN** the command uploads encrypted room-key backup payloads only to a trusted or locally-created backup version
- **AND** it refuses to upload plaintext room keys

#### Scenario: Repair output supports text and JSON
- **WHEN** an operator requests room-key backup status, restore, create, or upload output with text formatting
- **THEN** the command renders human-readable text with explicit backup state, counts, operation results, and non-secret identifiers only
- **AND** it never includes backup private keys, recovery material, plaintext room keys, or plaintext session keys
- **WHEN** the same command is requested with JSON output
- **THEN** it renders machine-readable JSON with the same backup state, counts, operation result fields, and non-secret identifiers only
- **AND** it never includes backup private keys, recovery material, plaintext room keys, or plaintext session keys

#### Scenario: Repair commands have explicit network and local side effects
- **WHEN** an operator runs room-key backup status or upload through `unseal ops repair`
- **THEN** the command performs Matrix network requests only for the backup operation itself
- **AND** it does not write backup private keys or recovery material to logs or remote services
- **WHEN** an operator runs room-key backup restore or create through `unseal ops repair`
- **THEN** the command writes protected backup recovery material only to local encrypted recovery storage
- **AND** it does not upload the recovery material to Matrix
