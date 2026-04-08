# Change: add-unseal-chat-command

## Why

`unseal ops chat` is an operations surface built around Matrix transport and
headless control workflows. It is not the right place for the product-facing
conversation command users expect when they want to talk to a cloud agent
directly.

`unseal` needs a top-level `chat` command with two explicit modes:

- `local`, which defaults to a verified-A2D-backed local runtime conversation
  and keeps transcript state temporary and process-local
- `online`, which uses Matrix DM as the transport, persists the conversation
  in the DM room, and returns the assistant response together with structured
  room metadata

## What Changes

- Add a top-level `unseal chat` command.
- Default `unseal chat` to local mode.
- Use verified A2D to refresh agent configuration when the local lease is
  missing or stale, then execute locally through the runtime lease.
- Keep local chat transcript state only in temporary in-process memory.
- Make `--message` a single-turn invocation that exits after one assistant
  response.
- Make the no-`--message` path an interactive REPL that continues across turns
  until the user exits in local mode.
- Add explicit `--mode online` behavior that resolves a Matrix DM room, sends
  through Matrix DM, and returns assistant output plus structured room
  metadata.
- Define the CLI output contract so successful single-turn text output returns
  only the assistant response, while `--json` returns a structured result with
  `assistant_output` and online DM room metadata.
- Make REPL support explicit for local mode only; `--mode online` remains
  single-turn only in this version.
- Keep `unseal ops chat` as an operations-oriented Matrix surface rather than
  extending it into the product-facing chat command.

## Impact

- Affected specs:
  - `unseal-runtime`
- Affected design docs:
  - `docs/superpowers/specs/2026-04-08-unseal-chat-command-design.md`
- Affected code:
  - `src/unseal/entry.zig`
  - `src/unseal/chat.zig`
  - `src/unseal/runtime/**`
  - `src/unseal/ops.zig` only for command-surface separation if needed
