# Matrix Standard Client Runtime Roadmap Design

Date: 2026-04-08
Status: proposed
Scope: `src/unseal/matrix/**`, `src/unseal/runtime/**`, `src/unseal/crypto/**`, `src/unseal/ops.zig`

## 1. Context

`unseal/matrix` has crossed the line from a narrow transport shim into a real headless Matrix runtime:

- long-running `/sync` daemon with persisted sync token and health state
- SQLite-backed room state, event history, device keys, Olm, and Megolm state
- direct send paths for room messages, direct messages, and to-device traffic
- SAS verification and recovery-key-driven cross-signing support
- local-only operator reads for rooms, members, history, and runtime status

The remaining gap is no longer basic protocol viability. The gap is productization as NullClaw's Matrix standard client runtime. The system must satisfy the project's Matrix standard-client expectations while remaining operable, debuggable, repairable, and provably interoperable with standard Matrix clients without requiring direct SQLite inspection or ad hoc recovery steps.

## 2. Target Outcome

The target is not a GUI client and not a full Element replacement.

The target is NullClaw's Matrix standard client runtime: a strong production-grade headless Matrix E2EE client that:

- can stay online for long periods with reliable `/sync`
- can participate in encrypted rooms and encrypted direct messaging with standard clients
- can be verified and trusted as a real account device
- exposes enough local operator surface to diagnose and repair common E2EE failures
- can recover from local state loss or damaged session state without re-bootstrap as a brand-new device

This roadmap treats the existing `matrix-client` spec as the normative capability baseline. In practical terms, the finished runtime must satisfy these six requirement groups:

- Sync Runtime
- Device and Session Lifecycle
- To-Device Secure Messaging
- Encrypted Room Messaging
- Matrix Runtime Storage
- Headless Client Operations

## 3. Non-Goals

- GUI or dashboard work
- VoIP, calls, media stack, or social-client parity
- universal compatibility with every Matrix client or homeserver implementation
- full Element-grade UX semantics for edits, reactions, spaces, and account personalization

The roadmap may sequence standard-client requirements over multiple phases, but it must not weaken or redefine the standard-client bar itself.

## 4. Approach Options Considered

### Option A: Operator and runtime confidence first

Start by making the runtime observable and repairable, then prove interoperability and long-running stability, then add recovery and remaining protocol coverage.

Pros:

- fastest path to a trustworthy headless device
- matches current project priority: headless ops and real-world stability
- builds operator leverage before deeper protocol expansion

Cons:

- some CLI surfaces will temporarily expose gaps in underlying protocol coverage

### Option B: Protocol coverage first

Start by expanding `/sync` and storage projections across invite, leave, account data, and ephemeral surfaces before operator tooling and recovery work.

Pros:

- cleaner state model earlier

Cons:

- does not solve current operational pain
- delays the point where the runtime becomes practically supportable

### Option C: Runtime v2 rewrite

Pause incremental work and redesign the runtime around a larger end-state model.

Pros:

- potentially cleaner architecture

Cons:

- highest risk and longest delay
- unnecessary given the current code already has viable daemon, crypto, and store seams

## 5. Chosen Approach

Choose Option A.

The roadmap should optimize for practical trustworthiness while still converging to the full Matrix standard-client baseline:

1. make the runtime operable
2. prove interoperability and long-running correctness
3. make recovery real
4. close remaining protocol gaps that still weaken device credibility

## 6. Roadmap Structure

The roadmap is organized into four medium-granularity phases. Each phase must leave the system in a usable state and produce a visible increase in operational confidence. The phases are an ordering strategy, not a reduction of scope: by the end of Phase 4 the runtime is expected to meet NullClaw's Matrix standard-client definition.

### Phase 1: Operator Surface

Goal:

- make the runtime inspectable, diagnosable, and repairable through headless interfaces

Primary deliverables:

- `unseal ops devices`
- `unseal ops verification-status`
- `unseal ops to-device`
- `unseal ops room-state`
- `unseal ops repair-*` commands
- expanded `unseal ops runtime-status`

Required capabilities:

- list known account devices with trust and key metadata
- show current-device verification and cross-signing status
- inspect persisted verification and room-key-related to-device events
- inspect persisted canonical room state
- expose bounded repair actions for key refresh, retry, room-key request, session reset, and outbound rotation
- surface undecryptable and pending-repair summaries in runtime status

Operator rules:

- read commands are local-only and must not perform ad hoc Matrix queries
- repair commands must clearly indicate when they perform network side effects
- all new output must support both text and JSON forms

Acceptance criteria:

- common E2EE failures can be diagnosed without opening SQLite manually
- operators can determine whether the device is trusted, why a message is undecryptable, what to-device key material is pending, and which repair action should be used next
- the headless operations surface materially advances the `Headless Client Operations` requirement group rather than acting as an internal-only debug shell

Out of scope:

- full protocol completion
- backup restore
- media or social-client features

### Phase 2: Interop and Runtime Confidence

Goal:

- prove that the runtime behaves reliably with standard Matrix clients and under long-running daemon conditions

Primary deliverables:

- repeatable Element and Synapse interoperability baseline
- restart continuity validation
- reconnect and token-refresh correctness
- long-running daemon confidence checks
- direct-message route self-heal behavior

Required capabilities:

- stable SAS verification against standard clients
- stable encrypted room send and receive against standard clients
- stable DM creation and reuse against standard clients
- restart without losing usable Olm or Megolm continuity
- short-lived network and auth disruptions recover without corrupting local truth
- DM routing avoids long-term drift or stale-room reuse

Acceptance criteria:

- Element and Synapse interop scenarios are repeatable rather than one-off
- repeated `/sync` retries and daemon restarts preserve message continuity and state integrity
- runtime status and shared health reflect degraded and recovered states accurately
- the runtime demonstrates credible progress across `Sync Runtime`, `Device and Session Lifecycle`, `To-Device Secure Messaging`, and `Encrypted Room Messaging`

Out of scope:

- full disaster recovery
- broad protocol expansion outside scenarios needed for confidence

### Phase 3: Recovery and Repair

Goal:

- make the client recoverable after local state loss or damaged encryption state

Primary deliverables:

- Megolm backup restore
- key export and import
- explicit lost-store recovery flow
- room-key request and forwarded-room-key repair path
- session repair workflow tied to operator commands

Required capabilities:

- recover message decryption ability after local DB loss when account credentials still exist
- restore or re-import critical Olm, Megolm, and trust material
- request missing room keys and retry stored undecryptable events once keys arrive
- repair broken or stale Olm and Megolm session state without destructive re-bootstrap

Acceptance criteria:

- local-store loss no longer implies starting over as a fresh device
- operators can export, import, restore, and retry with a deterministic workflow
- recovered keys can be observed to unlock previously undecryptable history
- the runtime storage and recovery story now satisfies the hard parts of `Matrix Runtime Storage` rather than only online continuity

Out of scope:

- universal backup compatibility with every client ecosystem

### Phase 4: Protocol Completion

Goal:

- close the remaining protocol gaps that still weaken the credibility of the client as a Matrix standard runtime

Primary deliverables:

- `rooms.invite` projection
- `rooms.leave` projection
- top-level `account_data` projection
- room `account_data` projection
- `ephemeral` projection with at least `m.receipt`
- minimal relation-aware support for thread, edit, and redaction semantics where needed for headless clarity

Required capabilities:

- local state must represent joined, invited, and left room states
- local store must retain enough account and room metadata to explain device-visible state
- local history and room-state reads must remain internally coherent under replay and repeated sync

Acceptance criteria:

- the persisted Matrix truth no longer has obvious structural blind spots for a headless client
- room-state and history outputs become materially closer to what a standard client would understand about the room
- remaining gaps to the `matrix-client` spec are reduced to explicit non-goals rather than missing core protocol behavior

Out of scope:

- media pipeline
- spaces parity
- broad social-client feature completeness

## 7. Cross-Phase Dependencies

- Phase 1 must land before most of Phase 2, because interoperability debugging depends on better operator visibility.
- Phase 2 should establish the live and repeatable interop harness that Phase 3 recovery work can reuse.
- Phase 3 should precede the final Phase 4 closeout, because recovery maturity is more important than protocol breadth for the target product.
- Phase 4 may begin partially in parallel where storage model changes are isolated, but it should not delay Phases 1 through 3.

## 8. Architecture Guidance

The roadmap should preserve the current layering:

- `matrix/client.zig` remains the Client-Server API surface
- `matrix/sync.zig` remains the owned sync parse layer
- `matrix/daemon.zig` remains the authoritative ingestion and dispatch loop
- `matrix/store.zig` remains the persistence boundary
- `crypto/key_manager.zig` remains the primary E2EE session and key lifecycle coordinator
- `runtime/read.zig`, `runtime/ops_models.zig`, `runtime/ops_render.zig`, and `ops.zig` remain the headless operator surface

Avoid cross-cutting rewrites that collapse these seams. New capability should preferentially land by expanding existing boundaries rather than inventing a second control plane.

## 9. Risks and Mitigations

Risk: operator commands become thin wrappers over hidden DB assumptions.
Mitigation:

- define explicit read models for every new CLI surface
- keep local-only inspection separate from network repair operations

Risk: interoperability work introduces client-specific hacks.
Mitigation:

- validate against Matrix-standard behavior first
- reject compatibility shims that only work for one client and weaken protocol correctness

Risk: recovery work adds dangerous or opaque destructive commands.
Mitigation:

- classify repair commands by side-effect level
- require explicit command names for destructive actions
- provide observable post-repair status rather than silent mutation

Risk: protocol completion expands scope without improving product value.
Mitigation:

- Phase 4 is limited to gaps that materially affect a headless device's local truth or operational trustworthiness

## 10. Definition of Success

This roadmap succeeds when `unseal/matrix` can reasonably be described as:

- NullClaw's Matrix standard client runtime
- a strong production-grade headless Matrix E2EE client
- operable without direct database inspection
- resilient across restarts, transient failures, and common E2EE breakages
- interoperable with standard Matrix clients in repeated real-world scenarios
- aligned with the project's `matrix-client` capability groups for sync, device/session lifecycle, to-device messaging, encrypted room messaging, runtime storage, and headless operations

It does not need to become a general-purpose Matrix desktop client.
