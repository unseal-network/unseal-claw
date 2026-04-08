## ADDED Requirements

### Requirement: Top-Level Chat Command

The system SHALL provide a top-level `unseal chat` command for direct
conversations with a selected cloud agent.

#### Scenario: Default local mode

- **WHEN** the user runs `unseal chat --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL refresh agent configuration through the verified
  A2D path when needed
- **AND** execute the conversation locally using the runtime lease for that
  agent
- **AND** keep the chat transcript only in local temporary process state

#### Scenario: Explicit online mode

- **WHEN** the user runs
  `unseal chat --mode online --agent Cloud Agent --message "hello"`
- **THEN** the command SHALL resolve a Matrix DM room for the target agent
- **AND** send the message through Matrix DM
- **AND** return a structured result that identifies the DM room used
