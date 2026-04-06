## 1. Implementation

- [x] 1.1 Add `LoginMode` parsing and dedicated terminal rendering helpers in `src/channels/unseal_setup.zig`
- [x] 1.2 Update `runDeviceAuth` to prompt for login mode and render the new Step 2 sign-in screen
- [x] 1.3 Add explicit Step 3 login-complete and Step 4 device-verification placeholder output
- [x] 1.4 Add regression tests covering both modes, fallback behavior, and the reserved placeholder step
- [ ] 1.5 Update `docs/unseal/mas-setup.md`
- [x] 1.6 Run `openspec validate update-unseal-mas-login-entry --strict`
- [ ] 1.7 Run `zig build test --summary all`
