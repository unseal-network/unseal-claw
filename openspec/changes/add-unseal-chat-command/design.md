## Context

`unseal ops chat` already exists as a Matrix-oriented control command. It is
useful for operator workflows, but it does not express the product contract for
talking to a selected cloud agent as a top-level `chat` experience.

The new command must also respect the existing unseal boundary:

- local conversations should execute through the verified A2D / runtime-lease
  path
- online conversations should reuse the existing Matrix DM send/read boundary
- the change must not introduce a second sync model or a new transcript
  persistence layer

## Goals

- Provide a top-level `unseal chat` command that is product-facing.
- Default to local execution.
- Make `online` an explicit transport choice rather than the default.
- Keep local transcript state temporary and process-local only.
- Surface the resolved DM room in online results.
- Make the CLI output contract explicit for both text and `--json` modes.
- Keep REPL support limited to local mode; online mode stays single-turn only.

## Non-Goals

- Redesign `unseal ops` into the product-facing chat command.
- Add long-term transcript persistence for local chat.
- Introduce a new sync loop or duplicate the Matrix sync daemon contract.
- Change the existing A2D or Matrix protocol contracts.

## Decisions

- Decision: `unseal chat` is a new top-level command, not an `ops` extension.
  - `ops` remains the operational Matrix surface.
  - `chat` becomes the user-facing conversation surface.

- Decision: local mode is the default.
  - The default path should favor direct local runtime execution.
  - If the agent lease is missing or stale, the command refreshes it through
    verified A2D before executing.

- Decision: online mode uses Matrix DM explicitly.
  - The command resolves a DM room, sends the message, and returns the
    assistant response together with the room identity.
  - This keeps Matrix transport visible and intentional when users ask for it.

- Decision: single-turn output is mode-specific but format-stable.
  - In default text mode, successful single-turn invocations print only the
    assistant response.
  - In `--json`, successful single-turn invocations return a structured result
    object with `assistant_output`; online mode also includes DM room metadata.

- Decision: REPL support is local-only.
  - The command may offer a REPL for local conversations.
  - `--mode online` is single-turn only for this version, so omitting
    `--message` with `--mode online` is unsupported.

- Decision: local transcript state stays in process memory.
  - The command may keep enough transient state for a session, but it does not
    define durable transcript storage.
  - That keeps local mode aligned with the runtime-lease model and avoids
    broadening persistence scope.

- Decision: `--message` is a single-turn command path.
  - It sends one user message, waits for one assistant response, prints that
    response, and exits.
  - Without `--message`, the command stays in an interactive REPL until the
    user exits in local mode.

- Decision: successful turns always surface assistant-visible output.
  - Both local and online modes print the assistant response for each
    successful turn.
  - Online mode adds structured room metadata to the same success result so
    callers can identify the Matrix DM context that was used.

## Risks / Trade-offs

- Risk: users may expect `chat` and `ops chat` to behave identically.
  - Mitigation: document the mode split clearly in help text and spec wording.

- Risk: local mode could be mistaken for offline-only behavior.
  - Mitigation: make the lease refresh path explicit in the contract so users
    know local mode can still refresh agent configuration through A2D.

- Risk: output shape ambiguity could leak implementation details into callers.
  - Mitigation: define text and `--json` outputs separately and keep the text
    contract to assistant output only for successful single-turn invocations.

## Validation Strategy

- Validate the requirement delta with OpenSpec strict validation.
- Keep the spec focused on observable command behavior rather than internal
  implementation details.
