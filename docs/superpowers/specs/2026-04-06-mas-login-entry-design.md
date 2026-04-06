# MAS Login Entry Design

Date: 2026-04-06
Scope: Unseal MAS first-login terminal entry flow in `src/channels/unseal_setup.zig`
Status: Drafted for review before implementation

## Context

The current Unseal MAS login flow starts by printing the authorization URL immediately, then polling for completion:

- If `verification_uri_complete` exists, the CLI prints a single clickable URL
- Otherwise it prints `verification_uri` and `user_code`
- The CLI then prints `Waiting for authentication...`

This works functionally, but the entry experience is weak:

- There is no explicit mode selection
- The flow reads like raw logging rather than a guided setup step
- The user asked for a Codex-style initialization rhythm with stronger step separation
- The implementation must remain pure terminal text, without adding a TUI library

The user also requested a future device-verification step after login success. That step is not being implemented now, but the flow must reserve a stable place for it.

## Goals

- Add a dedicated first step where the user chooses a MAS sign-in mode
- Support two user-facing modes:
  - `Device Code`: open a page and manually enter a short code
  - `Link URL`: open a complete sign-in link directly
- Make the terminal flow feel like a step-by-step wizard rather than raw status output
- Keep implementation local to `src/channels/unseal_setup.zig`
- Reserve a future `Device Verification` step after login success

## Non-Goals

- No new TUI framework or dependency
- No protocol change to MAS device authorization
- No change to token polling, `whoami`, credential persistence, or cross-signing behavior
- No implementation of the future device-verification logic in this change
- No redesign of the broader `nullclaw onboard` wizard

## Recommended Approach

Use a compact three-screen login wizard followed by a reserved fourth step:

1. `Step 1: Choose Sign-In Mode`
2. `Step 2: Sign In + Waiting`
3. `Step 3: Login Complete`
4. `Step 4: Device Verification` placeholder

This keeps the flow close to the existing implementation while giving it a stronger guided rhythm.

## Interaction Design

### Step 1: Choose Sign-In Mode

The CLI shows one focused screen for mode selection. It explains the two modes and prompts for `1` or `2`.

Proposed structure:

```text
Unseal Login
Step 1 of 4: Choose Sign-In Mode

[1] Device Code
    Open the auth page and enter a short code

[2] Link URL
    Open a complete sign-in link directly

Select a mode [1-2]:
```

Behavior:

- `1` selects `Device Code`
- `2` selects `Link URL`
- Invalid input re-prompts with a short error

### Step 2: Sign In + Waiting

This screen combines the action instructions and the waiting state. It avoids a redundant extra screen while preserving step separation.

If the user selected `Device Code`:

```text
Unseal Login
Step 2 of 4: Sign In With Device Code

Open:
https://auth.example.com/activate

Enter code:
WDJB-MJHT

Waiting for authentication...
Complete sign-in in your browser to continue.
```

If the user selected `Link URL`:

```text
Unseal Login
Step 2 of 4: Sign In With Link URL

Open:
https://auth.example.com/activate?code=WDJB-MJHT

Waiting for authentication...
Complete sign-in in your browser to continue.
```

Behavior:

- The screen is rendered once before polling begins
- Polling remains unchanged
- The main difference is user-visible copy and layout

### Step 3: Login Complete

After token exchange and `whoami` succeed, the CLI shows an explicit success screen before moving to the reserved next step.

Proposed structure:

```text
Unseal Login
Step 3 of 4: Login Complete

Authentication succeeded.
Next: device verification.
```

### Step 4: Device Verification Placeholder

This step is deliberately reserved for a future update. The current implementation will show a placeholder screen and stop there.

Proposed structure:

```text
Unseal Login
Step 4 of 4: Device Verification

This step is reserved for a future update.
Setup currently stops after login completes.
```

This preserves step numbering and keeps the future insertion point stable.

## Fallback and Edge Cases

### `verification_uri_complete` availability

`Link URL` depends on `verification_uri_complete` when MAS provides it. If it is missing:

- The user may still choose `Link URL`
- The CLI falls back to showing `verification_uri`
- The CLI also shows `user_code` so the user can complete manual entry if needed
- The CLI adds a short note that manual code entry may still be required on the website

This keeps the UI stable and avoids hiding the mode unexpectedly.

### Invalid mode input

If the user enters anything other than `1` or `2`, the CLI prints a short validation message and prompts again.

### Authentication timeout

If polling reaches expiry, the flow ends with a clear user-facing timeout message instead of only returning a low-level error.

### Token or `whoami` failure

The code continues to return explicit errors. The user-facing copy should become clearer:

- token failure: authentication failed
- `whoami` failure: login succeeded but session finalization failed

This remains a presentation-layer improvement, not a protocol redesign.

## Code Structure

The change should stay local to `src/channels/unseal_setup.zig`.

Recommended additions:

- A small `LoginMode` enum:
  - `device_code`
  - `link_url`
- One small helper to prompt for login mode
- A few lightweight terminal rendering helpers for:
  - step title
  - info block (`Open`, `Enter code`)
  - waiting state
  - success / placeholder result screens
- One explicit placeholder function for the reserved verification step, for example:
  - `showDeviceVerificationStep`
  - or `runDeviceVerificationPlaceholder`

The OAuth request sequence, polling loop, `whoami`, and credential save path should remain structurally unchanged.

## Testing Plan

Every code change must carry tests. The implementation should add or update tests covering:

1. Login mode selection parsing
2. Step 2 rendering for `Device Code`
3. Step 2 rendering for `Link URL`
4. Fallback behavior when `verification_uri_complete` is absent
5. Presence of the Step 4 device-verification placeholder

Regression comment guidance:

- Tests covering the future placeholder should mention that Step 4 is intentionally reserved so future device verification can replace the placeholder without reshaping the login flow

## Risks

- Over-abstracting the terminal copy would be unnecessary. Helpers should stay small and local.
- If rendering and polling are tangled too tightly, refactoring could accidentally change behavior. The implementation should preserve existing network and token logic as-is.
- If `Link URL` is hidden when `verification_uri_complete` is absent, the UI would become inconsistent. Fallback behavior should be explicit instead.

## Implementation Boundary

This design changes only the Unseal MAS login entry experience. It does not broaden into the general onboarding flow.

The expected implementation footprint is:

- Primary: `src/channels/unseal_setup.zig`
- Secondary: unit tests in the same file
- Optional: a short documentation update if the user-visible flow changes enough to merit it

## Approval Gate

Do not implement until this design is reviewed and approved.
