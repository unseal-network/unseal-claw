## ADDED Requirements

### Requirement: Top-Level Chat Command

The system SHALL provide a top-level `unseal chat` command for direct
conversations with a selected cloud agent.

The command SHALL default to `local` mode.

`--message` SHALL invoke a single-turn interaction that sends one user message,
waits for one assistant response, and then exits.

Without `--message`, the command SHALL enter an interactive REPL that accepts
multiple turns until the user exits in local mode.

#### Scenario: Default local mode

- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL refresh agent configuration through the verified
  A2D path when needed
- **AND** execute the conversation locally using the runtime lease for that
  agent
- **AND** keep the chat transcript only in local temporary process state
- **AND** surface the assistant response to the caller on success

#### Scenario: Interactive local REPL

- **WHEN** the user runs `unseal chat --agent Cloud Agent`
- **THEN** the command SHALL enter an interactive REPL
- **AND** keep the transcript only in local temporary process state while the
  process remains running
- **AND** surface the assistant response to the caller on each successful turn

#### Scenario: Explicit online mode

- **WHEN** the user runs
  `unseal chat --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL resolve a Matrix DM room for the target agent
- **AND** send the message through Matrix DM
- **AND** surface the assistant response to the caller on success
- **AND** return structured result metadata that identifies the DM room used

### Requirement: Chat Output Contract

The system SHALL define distinct text and `--json` output contracts for
successful single-turn `unseal chat` invocations.

#### Scenario: Default text output returns assistant response only

- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL print only the assistant response on standard
  output
- **AND** it SHALL NOT include room metadata in the default text output

#### Scenario: Json output includes assistant output and room metadata

- **WHEN** the user runs
  `unseal chat --json --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL return a structured result object
- **AND** that object SHALL include `assistant_output`
- **AND** it SHALL include the DM room metadata used for the online request

### Requirement: Local Repl Only

The system SHALL support REPL behavior for `unseal chat` only in local mode,
and `--mode online` SHALL remain single-turn only in this version.

#### Scenario: Local mode can enter repl

- **WHEN** the user runs `unseal chat --agent Cloud Agent --repl`
- **THEN** the command SHALL enter a local REPL session
- **AND** it SHALL keep transcript state only in local temporary process state

#### Scenario: Online mode without message is unsupported

- **WHEN** the user runs `unseal chat --mode online --agent Cloud Agent`
- **THEN** the command SHALL return an unsupported-operation error
- **AND** it SHALL NOT start a REPL session
