# Change: Productize The Unseal Matrix Runtime

## Why

The current `unseal` Matrix path contains enough code to demonstrate an MVP, but
it is not yet a production-default headless Matrix client runtime. The product
needs a clearer long-term plan that is grounded in the current code rather than
in older migration-era proposals.

The main gaps are:

- Matrix session state is not yet explicitly scoped as an independent runtime
  profile per `homeserver + user_id + device_id`
- `/sync`, local reads, and outbound sends are not yet documented and enforced
  as separate operational planes
- after MAS setup obtains a usable Matrix session, the runtime should move into
  a formal long-lived sync-daemon lifecycle instead of treating device
  verification as a standalone temporary sync flow
- the crypto path is substantially implemented but still needs a product-level
  roadmap for isolation, recovery, outbound correctness, and validation
- upper-layer `unseal` business logic must remain stable while the Matrix
  runtime evolves underneath it

This change creates the source-of-truth roadmap for turning the current Matrix
implementation into a production-default runtime that can be iterated over
multiple versions without rediscovering missing capabilities after each cycle.

## What Changes

- Define the Matrix runtime as a dedicated headless client runtime beneath the
  `unseal` business layer
- Establish the runtime operating model:
  - long-running `sync daemon`
  - immediate command-style `send`
  - immediate local-database `read`
- Require session and storage isolation by `homeserver + user_id + device_id`
- Require the issued Matrix session to transition into the formal sync-daemon
  lifecycle as soon as credentials exist, including device-verification work
- Define four productization versions with explicit scope:
  - V1 session and storage kernel
  - V2 sync daemon and projection correctness
  - V3 crypto reliability and immediate send commands
  - V4 local read/query operations, richer messaging semantics, and production
    default enablement
- Preserve upper-layer business stability as a hard design constraint
- Update harness guidance so future work follows the same runtime boundary

## Impact

- Affected specs: `matrix-runtime`, `unseal-runtime`
- Affected docs:
  - `docs/harness/unseal-runtime-boundary.md`
  - `docs/superpowers/plans/2026-04-07-unseal-matrix-runtime-productization.md`
- Affected code families:
  - `src/unseal/matrix/**`
  - `src/unseal/crypto/**`
  - `src/unseal/channel.zig`
  - `src/unseal/setup.zig`
  - future headless Matrix command entry points under `src/unseal/**`

## Non-Goals

- This change does not require a GUI Matrix client
- This change does not require MAS login redesign; login is already handled by
  the existing MAS flow
- This change does not require media, VoIP, or full social-client feature
  parity before the runtime is considered production-ready
- This change does not authorize breaking upper-layer `unseal` business flows
  without an explicit compatibility plan
