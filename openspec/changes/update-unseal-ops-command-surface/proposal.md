# Change: Redesign Unseal Ops Command Surface

## Why

`unseal ops` currently exposes Matrix-shaped commands and raw payloads rather
than a stable product surface. Read commands print low-level store fields,
history output is difficult for humans and AI to interpret, and send commands
require callers to hand-author Matrix JSON bodies.

This makes the CLI hard to discover, hard to automate safely, and unsuitable as
the primary headless control surface for operator workflows or agent-to-agent
messaging.

## What Changes

- Replace the current `unseal ops` user-facing command set with a new high-level
  command surface.
- Make `unseal ops` with no subcommand print enhanced grouped help instead of
  failing with `MissingCommand`.
- Add stable dual-mode output for all `ops` commands:
  - human-readable text by default
  - structured JSON via `--json`
- Redesign history and read outputs around normalized, decrypted-first event
  models rather than raw Matrix payloads.
- Replace high-level room send commands with semantic fields such as
  `room_id`, `message`, `mention`, and `reply_to`.
- Add `unseal ops chat --user <user-id> --message ...` with automatic DM
  discovery and DM creation when no suitable DM exists.
- Keep raw Matrix escape hatches only as explicit advanced/debug commands.

## Impact

- Affected specs:
  - `matrix-runtime`
  - `unseal-runtime`
- Affected code:
  - `src/unseal/ops.zig`
  - `src/unseal/runtime/read.zig`
  - `src/unseal/runtime/send.zig`
  - `src/unseal/matrix/client.zig`
  - `src/unseal/matrix/store.zig`
  - `src/unseal/setup.zig`
  - `src/unseal/entry.zig`
  - new helper modules for normalized DTOs / formatting / DM resolution

