# Change: Add Matrix Server-Side Room-Key Backup

## Why
NullClaw can send encrypted Matrix room events, but standard Web clients cannot reliably decrypt messages from NullClaw unless the generated Megolm room keys are available through Matrix server-side key backup. Full Matrix-client behavior also requires restoring historical room keys from backup after local state loss.

## What Changes
- Add Matrix `m.megolm_backup.v1.curve25519-aes-sha2` server-side key backup discovery, trust, upload, download, and restore.
- Upload NullClaw-generated outbound Megolm sessions to trusted key backup after encrypted sends.
- Restore backed-up room keys into local inbound Megolm storage and retry pending undecryptable room events.
- Add operator repair commands for backup status, upload, restore, and backup creation.

## Impact
- Affected specs: matrix-runtime, unseal-runtime
- Affected code: `src/unseal/matrix/client.zig`, `src/unseal/crypto/room_key_backup.zig`, `src/unseal/crypto/key_manager.zig`, `src/unseal/crypto/device_verification.zig`, `src/unseal/matrix/store.zig`, `src/unseal/matrix/daemon.zig`, `src/unseal/ops.zig`, runtime ops models/renderers.
- Security: Never upload plaintext room keys. Backup private key and recovery material that are persisted locally remain local-only and are protected at rest through existing encrypted local recovery storage. Operator-provided recovery-key or private-key input for a single repair invocation is transient, memory-only, never persisted, uploaded, logged, or included in output. Only upload encrypted backup payloads to a trusted or locally-created backup version.
