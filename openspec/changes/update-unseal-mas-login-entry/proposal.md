# Change: Update Unseal MAS Login Entry

## Why

The current Unseal MAS first-login flow begins by printing a URL immediately, which works but feels like raw logging instead of a guided setup experience. Users now want a stronger step-by-step terminal flow that starts with a choice between `Device Code` and `Link URL`, while preserving the existing MAS device authorization protocol and reserving a future device-verification stage.

## What Changes

- Add a dedicated Step 1 sign-in mode selection screen to the Unseal MAS login flow.
- Replace the current direct URL print with a mode-specific Step 2 sign-in screen that also enters the waiting state.
- Add an explicit Step 3 login-complete screen and a reserved Step 4 device-verification placeholder.
- Keep token polling, `whoami`, credential persistence, and cross-signing behavior unchanged.

## Impact

- Affected specs: `unseal-setup`
- Affected code: `src/channels/unseal_setup.zig`, `docs/unseal/mas-setup.md`
