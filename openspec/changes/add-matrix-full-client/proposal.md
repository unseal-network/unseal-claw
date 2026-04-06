# Change: Add Matrix Full Client (Sync Daemon, Crypto, CLI, Tools)

## Why

NullClaw pairs with unseal.network via Matrix to-device messages, but the current implementation is a partial client: it runs a manual sync loop in UnsealChannel with no SQLite persistence, no Megolm room encryption, no OTK replenishment, and no CLI for reading history or sending room messages. Growing agent-to-agent and agent-to-room workflows require a complete Matrix client with persistent state, full E2E crypto, and discoverable CLI commands.

## What Changes

- **ADDED** `src/matrix/store.zig` — SQLite persistence layer for all Matrix state (sync token, rooms, events, Olm/Megolm sessions, device keys)
- **ADDED** `src/matrix/sync.zig` — full sync response parser including rooms, to-device, device_lists, and OTK counts
- **ADDED** `src/matrix/daemon.zig` — unified sync daemon with vtable-based event handler registry; replaces the ad-hoc loop in UnsealChannel
- **ADDED** `src/matrix/api_unseal.zig` — stub for keepsecret.io custom Matrix API endpoints
- **ADDED** `src/crypto/key_manager.zig` — OTK replenishment, Olm/Megolm key lifecycle, A2D virtual room ID generation, pending A2D retry queue
- **ADDED** `src/tools/unseal_send.zig` — three agent tools: `unseal_send_to_device`, `unseal_send_room_message`, `unseal_list_devices`
- **MODIFIED** `src/matrix/client.zig` — extended with room send, messages, members, joined rooms, keys/upload/query/claim, whoami
- **MODIFIED** `src/channels/unseal.zig` — **BREAKING**: sync loop removed; UnsealChannel becomes an EventHandler registered with MatrixDaemon
- **MODIFIED** `src/main.zig` — default path starts MatrixDaemon; new CLI subcommands: `rooms`, `send`, `history`, `members`

## Impact

- Affected specs: `matrix-client` (new), `unseal-channel` (modified)
- Affected code: `src/matrix/`, `src/crypto/`, `src/tools/`, `src/channels/unseal.zig`, `src/main.zig`
- Breaking change: UnsealChannel no longer owns the sync loop. Any code calling `syncOnce` directly must be updated to use `MatrixDaemon`.
- New runtime dependency: `~/.nullclaw/matrix.db` (SQLite file, created automatically on first run)
- Binary size impact: estimated +40–60 KB for store + daemon code; well within 678 KB target
