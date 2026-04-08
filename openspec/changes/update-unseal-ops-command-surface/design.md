## Context

`unseal ops` already sits on top of the profile-scoped Matrix runtime and uses
local store-backed reads plus immediate send commands. The current surface is
technically functional but still exposes Matrix-native concepts directly:
`content_json`, `messages_json`, raw history payloads, and multiple overlapping
runtime status commands.

The goal of this change is to turn `unseal ops` into a stable headless product
surface for both human operators and AI callers, without widening the scope to
rewrite the `unseal` business runtime itself.

## Goals / Non-Goals

- Goals:
  - make `unseal ops` discoverable and usable without Matrix protocol knowledge
  - produce normalized decrypted-first read outputs
  - provide stable text and JSON output modes for every command
  - replace raw room-send inputs with semantic high-level arguments
  - add user-targeted DM chat flows on top of the existing Matrix runtime
- Non-Goals:
  - redesign `unseal` business logic or channel semantics
  - implement a full interactive shell or REPL
  - remove all raw Matrix debug capabilities
  - add full Matrix room-management UX beyond what chat DM discovery needs

## Decisions

- Decision: Introduce a normalized ops DTO layer.
  - Read commands and send results will first be expressed as typed runtime DTOs
    and then rendered as text or JSON.
  - This prevents text output and JSON output from drifting apart.

- Decision: Make decrypted and parsed message views the default history model.
  - `history` output will prefer decrypted content and parsed message fields.
  - Raw encrypted payloads will only appear as explicit fallback/debug fields.

- Decision: Replace legacy user-facing commands instead of preserving them.
  - The new command surface becomes authoritative.
  - Raw commands remain available but are explicitly named as raw/debug paths.

- Decision: Implement DM-first chat as an ops command.
  - `ops chat --user ...` resolves a DM room using local store state plus
    explicit Matrix room discovery/creation helpers.
  - When no matching DM exists, the runtime creates a DM room and invites the
    target user before sending the first message.

- Decision: Keep send behavior immediate and keep reads store-backed.
  - This change builds on the existing runtime contract:
    sync remains daemon-owned, sends remain immediate, reads remain local.

## Risks / Trade-offs

- Risk: replacing commands without compatibility aliases can surprise existing
  scripts.
  - Mitigation: document the new command surface clearly in help and spec;
    keep explicit raw commands for lower-level callers.

- Risk: DM discovery heuristics can pick the wrong room when multiple small
  rooms exist with overlapping memberships.
  - Mitigation: define deterministic DM matching rules and surface the chosen
    room in send/chat results.

- Risk: history normalization can hide important raw data needed for debugging.
  - Mitigation: keep raw/debug fields available in `--json` and raw commands.

## Migration Plan

1. Add normalized ops DTOs and formatter layer.
2. Switch read commands to normalized output with `--json`.
3. Replace high-level send commands with semantic arguments.
4. Add DM resolution and `ops chat`.
5. Remove legacy help text and legacy command parsing.
6. Add CLI acceptance tests that execute the real command paths.

## Open Questions

- None. This change intentionally scopes DM creation to the minimal requirement:
  find existing DM first, otherwise create/invite and send.

