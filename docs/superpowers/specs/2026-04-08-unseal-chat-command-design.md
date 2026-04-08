# Unseal Chat Command Design

## Goal

Add a top-level `unseal chat` command that is product-facing rather than
Matrix-operations-facing. The command should default to a local runtime
conversation path and expose an explicit online Matrix DM path when requested.

## Scope

This design covers:
- top-level `unseal chat` routing
- default local mode
- explicit `--mode online`
- explicit text vs `--json` output contracts for successful single-turn
  invocations
- local-only REPL behavior
- verified A2D refresh of agent configuration when the local lease is missing
  or stale
- temporary in-process transcript state for local conversations
- Matrix DM resolution and structured results for online conversations
- one-turn `--message` execution and the interactive no-`--message` REPL path

This design does not cover:
- changing the `unseal ops` command surface
- adding durable transcript persistence for local chat
- introducing a new sync model or a second Matrix lifecycle

## Command Contract

Implement the command so the observable behavior matches the OpenSpec change:

- `unseal chat --agent <agent> --message <text>`
- `unseal chat --mode online --agent <agent> --message <text>`
- `unseal chat --agent <agent> --repl`

Default mode:
- `local`

Local mode behavior:
- resolve the selected cloud agent
- refresh agent configuration through verified A2D when needed
- execute the conversation against the local runtime lease
- keep transcript state only in temporary process memory

Online mode behavior:
- resolve a Matrix DM room for the target agent
- send the message through Matrix DM
- return a structured result that includes the room identity used
- remain single-turn only in this version

Output contract:
- default text output for successful single-turn invocations contains only the
  assistant response
- `--json` returns a structured object for successful single-turn invocations
- the structured object includes `assistant_output`
- online `--json` also includes the resolved DM room metadata

## Boundary Rules

The local path must stay aligned with the existing runtime-lease model:
- no durable transcript store is introduced here
- no second sync daemon or alternate sync loop is introduced
- the command may keep ephemeral session state, but that state ends with the
  process

The online path must reuse the current Matrix DM send/read boundary:
- it is an explicit transport choice
- it does not redefine the sync contract
- the room identity is part of the result so callers can see what was used

## Validation

The spec should validate with OpenSpec strict validation and remain focused on
observable behavior:
- local mode refreshes through verified A2D when needed
- local mode uses runtime lease execution
- local mode transcript state is temporary only
- online mode resolves a Matrix DM room and returns the room used
