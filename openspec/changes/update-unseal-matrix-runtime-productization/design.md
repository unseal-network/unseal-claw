## Context

`unseal` already contains substantial Matrix client pieces:

- a long-running sync daemon
- SQLite-backed runtime storage
- Olm and Megolm primitives
- key-manager logic for session persistence and key refresh
- `unseal` A2D and D2D protocol handling on top of Matrix

What is still missing is a single product-level design that explains how these
pieces should evolve into a production-default headless Matrix runtime without
destabilizing upper-layer `unseal` business logic.

The design must reflect the current codebase, not older migration branches.

## Goals

- Define the Matrix runtime as an internal subsystem with clear ownership and
  stable operational boundaries
- Preserve upper-layer `unseal` business behavior while improving Matrix
  runtime correctness underneath it
- Make Matrix runtime state explicitly session-scoped by `homeserver + user_id +
  device_id`
- Separate sync, send, and read execution paths
- Move every issued Matrix session into the formal sync-daemon lifecycle once
  credentials exist, so device verification and later runtime work share the
  same authoritative ingress path
- Provide a versioned roadmap that can be implemented incrementally without
  losing the full capability picture

## Non-Goals

- Do not redesign MAS login flow
- Do not move Matrix crypto into unrelated runtime modules
- Do not couple local read operations to remote Matrix queries
- Do not force upper-layer business handlers to adopt a new protocol shape in
  the same change as low-level runtime hardening

## Decisions

### Decision: Matrix Runtime Is A Distinct Internal Layer

The Matrix runtime is an internal headless client layer that sits beneath the
`unseal` business layer.

The layering is:

```text
upper-layer unseal business logic
    -> Matrix runtime adapters / compatibility seams
    -> Matrix session + sync + crypto + store runtime
    -> Matrix CS API
```

This keeps Matrix correctness separate from `unseal` business rules and allows
runtime hardening without rewriting higher-level behavior.

### Decision: Runtime State Is Profile-Scoped

Each Matrix runtime profile is uniquely scoped by:

- `homeserver`
- `user_id`
- `device_id`

That profile owns:

- sync token
- room cache
- member cache
- room state
- event history
- to-device inbox
- Olm account and sessions
- Megolm sessions
- device key cache

The runtime must not treat these as global device-wide Matrix facts.

### Decision: Sync, Send, And Read Are Separate Planes

The runtime has three distinct execution planes:

1. `sync daemon`
   - long-running background process
   - owns `/sync`, event ingestion, decryption, projection, and sync-token
     advancement
2. `send command`
   - immediate command-style operation
   - directly calls Matrix send APIs
   - does not route through the sync loop
3. `read command`
   - immediate local operation
   - reads only from the local database
   - does not call Matrix query APIs as part of normal read behavior

All three planes share the same session-scoped runtime state, but they do not
reuse each other's control flow.

### Decision: Issued Sessions Enter The Formal Sync Lifecycle

Once MAS setup yields a usable Matrix session, that profile enters the formal
sync-daemon lifecycle.

This means:

- MAS setup may remain an independent login/bootstrap flow
- after credentials exist, the profile's authoritative ingress path is the
  long-running sync daemon
- device verification is handled as work driven by that session's sync daemon,
  not as a separate temporary sync model

This keeps verification, to-device delivery, local projection, and later
runtime behavior aligned on a single session lifecycle.

### Decision: Upper-Layer Unseal Behavior Is A Compatibility Constraint

Matrix runtime work must preserve upper-layer `unseal` business stability by
default.

Allowed changes:

- internal refactors
- stronger storage isolation
- stronger crypto validation and recovery
- better outbound interfaces under compatibility adapters

Disallowed changes unless explicitly staged:

- breaking upper-layer protocol semantics
- changing business-layer event ownership
- forcing unrelated feature migration during runtime hardening

### Decision: Productization Proceeds In Four Versions

#### V1: Session And Storage Kernel

- introduce explicit profile-scoped Matrix runtime state
- isolate store paths and sync-token ownership by profile
- guarantee restart recovery and account switching safety

#### V2: Sync Daemon And Projection Correctness

- make the sync daemon the authoritative source of local Matrix state
- standardize projection of rooms, members, room state, events, and to-device
  inbox records
- harden replay handling, restart resume, and retry behavior
- move post-login verification onto the formal sync-daemon lifecycle

#### V3: Crypto Reliability And Immediate Sends

- harden Olm and Megolm lifecycle correctness
- improve key refresh and pending retry behavior
- add immediate command-style outbound sends:
  - to-device send
  - room and DM message send
- ensure outbound send does not depend on sync-loop control flow

#### V4: Local Read Operations, Richer Messaging, And Production Default

- expose stable local read/query operations backed by persisted runtime state
- add richer messaging semantics that are required for practical headless use
- complete operational hardening for production-default enablement

## Risks / Trade-Offs

- A fully multi-tenant single-database design would reduce file sprawl but
  greatly increases migration and query risk; profile-scoped storage is safer
  for productization
- stronger crypto validation may expose latent runtime assumptions and require
  better error reporting before rollout
- preserving upper-layer compatibility slows cleanup, but it is the correct
  trade-off for product iteration speed

## Migration Plan

1. Write the new Matrix runtime roadmap into OpenSpec and harness docs
2. Build V1 around explicit profile-scoped store ownership
3. Move sync correctness and projection rules behind the profile model
4. Replace temporary post-login verification syncing with the formal
   session-owned sync lifecycle
5. Add crypto and outbound send hardening under compatibility-preserving APIs
6. Add local read operations and production rollout gates

## Open Questions

- Which existing command entry points should own the new immediate send and read
  operations under `src/unseal/entry.zig`
- Whether richer outbound semantics in V4 should include reactions and edit
  support in the first production-default release or remain a post-V4 follow-up
