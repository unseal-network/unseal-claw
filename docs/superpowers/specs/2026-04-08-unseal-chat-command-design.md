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

- `local` remains the default mode.
- `--message` means one turn and exit after the assistant response is surfaced.
- No `--message` means interactive REPL mode.
- Local turns refresh via verified A2D when needed, then execute through the
  runtime lease with only temporary in-process transcript state.
- Online turns use Matrix DM, surface assistant output, and include the DM room
  in the success metadata.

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
