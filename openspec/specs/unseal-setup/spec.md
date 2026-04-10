# unseal-setup Specification

## Purpose
TBD - created by archiving change update-unseal-mas-login-entry. Update Purpose after archive.
## Requirements
### Requirement: Guided MAS Login Mode Selection
The Unseal MAS first-login flow SHALL prompt the user to choose a sign-in mode before printing login instructions or entering the polling state.

#### Scenario: User chooses device code mode
- **WHEN** the CLI receives a valid `Device Code` selection
- **THEN** it enters a dedicated step that prints the verification page and short code before waiting for authentication

#### Scenario: User chooses link url mode
- **WHEN** the CLI receives a valid `Link URL` selection
- **THEN** it enters a dedicated step that prints a complete sign-in link when available before waiting for authentication

### Requirement: Stable MAS Login Step Sequence
The Unseal MAS first-login flow SHALL present the login process as a fixed four-step terminal sequence.

#### Scenario: Successful login reserves the next verification step
- **WHEN** the user completes MAS login successfully
- **THEN** the CLI prints an explicit login-complete step and then a reserved device-verification UI placeholder without implying setup stops there

#### Scenario: Link URL mode falls back gracefully
- **WHEN** the login mode is `Link URL` and MAS does not provide `verification_uri_complete`
- **THEN** the CLI falls back to `verification_uri`, shows the `user_code`, and tells the user that manual code entry may still be required

