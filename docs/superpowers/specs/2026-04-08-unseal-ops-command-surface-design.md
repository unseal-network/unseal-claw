# Unseal Ops Command Surface Design

## Goal

Redesign `unseal ops` into a stable headless product surface that is readable
by humans, consumable by AI, and no longer requires callers to construct raw
Matrix JSON payloads for common operations.

## Scope

This design covers:
- `unseal ops` command discovery and grouped help
- normalized text and JSON outputs for all user-facing ops commands
- decrypted-first room history and read models
- semantic room send commands based on `message`, `mention`, and `reply_to`
- `ops chat --user ...` with automatic DM discovery and DM creation

This design does not cover:
- changing `unseal` business protocol semantics
- building an interactive shell or TUI
- removing raw Matrix debug commands entirely

## Command Surface

The new user-facing command surface is:

- `unseal ops`
- `unseal ops rooms`
- `unseal ops members <room-id>`
- `unseal ops history <room-id> [limit]`
- `unseal ops send --room <room-id> --message <text> [--mention <user-id>]... [--reply-to <event-id>] [--json]`
- `unseal ops chat --user <user-id> --message <text> [--mention <user-id>]... [--reply-to <event-id>] [--json]`
- `unseal ops runtime-status [--json]`
- `unseal ops send-room-raw ...`
- `unseal ops send-to-device-raw ...`

`unseal ops` with no subcommand prints grouped help and examples instead of
failing.

## Output Contract

Every user-facing command supports:
- default human-readable text output
- `--json` structured output

The implementation uses normalized DTOs first and renderers second. Text mode
and JSON mode do not each invent their own data shape.

Read commands return decrypted-first normalized data:
- `rooms` returns room summaries
- `members` returns member summaries
- `history` returns normalized event views
- `runtime-status` returns a single summary object for readiness / freshness /
  degraded state

Write commands return explicit send result objects:
- resolved target room or DM
- message routing kind
- event id and transaction id where applicable
- encryption state

## History Model

`history` no longer dumps raw Matrix payloads by default.

Instead it returns normalized events with fields such as:
- timestamp
- sender
- event type
- decrypted body/message
- msgtype
- reply target
- mention list
- encrypted/undecrypted flags

If an event cannot be decrypted, the default text output shows that clearly
without printing ciphertext as the primary content. Raw encrypted fields remain
available in JSON/debug output.

## Send Model

High-level room send commands accept semantic fields and let runtime helpers
build Matrix event content internally.

For room messaging, the caller provides:
- `room_id`
- `message`
- repeated `mention`
- optional `reply_to`

Runtime helpers construct:
- `m.room.message`
- plain text body
- formatted body when mentions are present
- relation metadata for replies
- encrypted room send when the room requires encryption

## Chat Model

`ops chat --user ...` sends to a target user without requiring a room id.

Resolution strategy:
1. search for an existing suitable DM room
2. reuse it when found
3. otherwise create a DM room and invite the target user
4. send the message through the resolved room

The send result surfaces the resolved room id and whether the DM was reused or
created during the command.

## Validation

This redesign requires both unit coverage and real command-path validation.

Regression coverage should include:
- `zig build run -- ops`
- `zig build run -- ops rooms`
- `zig build run -- ops history <room-id> 1`
- `zig build run -- ops runtime-status`
- `zig build run -- ops send ...`
- `zig build run -- ops chat ...`

The key guardrail is that CLI acceptance must run the real executable entry
path, not only helper-level tests.

