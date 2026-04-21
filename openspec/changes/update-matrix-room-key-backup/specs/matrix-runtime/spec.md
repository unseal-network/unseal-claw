## ADDED Requirements

### Requirement: Matrix Server-Side Room-Key Backup
The system SHALL support standard Matrix server-side room-key backup using `m.megolm_backup.v1.curve25519-aes-sha2`.

#### Scenario: Upload generated room keys
- **WHEN** NullClaw sends an encrypted room event using a Megolm outbound session and trusted backup metadata is available
- **THEN** it uploads an encrypted backup record for that room/session to the current Matrix room-key backup version
- **AND** the uploaded payload does not contain the plaintext session key.

#### Scenario: Restore backed-up room keys
- **WHEN** an operator provides valid backup private-key material from existing encrypted local recovery storage or direct recovery-key input
- **THEN** NullClaw downloads backed-up room keys, decrypts session data locally, stores inbound Megolm sessions, and retries pending undecryptable room events
- **AND** backup private key and recovery material that are persisted locally remain local-only and are protected at rest through existing encrypted local recovery storage.
- **AND** operator-provided recovery-key or private-key input for that repair invocation is transient, memory-only, never persisted, uploaded, logged, or included in output.

#### Scenario: Refuse untrusted backup upload
- **WHEN** the homeserver exposes a backup version whose auth data cannot be trusted
- **THEN** NullClaw does not upload room keys to that backup and reports the backup state as untrusted.

#### Scenario: Create a new backup
- **WHEN** no usable room-key backup exists and the operator explicitly requests backup creation
- **THEN** NullClaw creates a new Matrix backup version, records the private backup key in protected local-only recovery storage, and can upload subsequent room keys to that version
- **AND** the persisted private backup key remains local-only, is protected at rest through existing encrypted local recovery storage, and is never uploaded or logged.
