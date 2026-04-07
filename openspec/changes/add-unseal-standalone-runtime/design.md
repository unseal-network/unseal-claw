## Context

`unseal` needs a new runtime capability while the broader product layout and
entry-point refactor are still in motion. The team wants to prepare the runtime
path now without modifying old files or increasing upstream merge pressure.

This design assumes `refactor-unseal-product-layout` remains valid and in
progress. The runtime capability added here is intended to live inside the
resulting `src/unseal/**` layout, not to compete with that refactor.

The chosen strategy is:

- share logic
- separate code

That means the new runtime can live under `src/unseal/runtime/**` and evolve
independently, while logic alignment with `nullclaw` is preserved through
contracts and compatibility fixtures instead of shared runtime assembly.

## Goals

- Add a standalone runtime capability under `src/unseal/runtime/**`
- Keep phase 1 additive and low-risk
- Preserve stable execution semantics for runtime identity, session derivation,
  memory behavior, and skill behavior
- Provide a gateway-callable execution surface for conversation turns
- Make future cutover possible without requiring a redesign of the runtime
  contract

## Non-Goals

- Do not modify existing `src/unseal/*.zig` files in phase 1
- Do not refactor `ChannelRuntime.init()` or shared runtime assembly in phase 1
- Do not rewire Matrix/channel transport in phase 1
- Do not implement direct tool execution in phase 1
- Do not add a worker platform or runtime registry in phase 1

## Decisions

### Decision: Build the new runtime under `src/unseal/runtime/**`

This keeps the new capability in the final product namespace while preserving
parallel development isolation from the existing `src/unseal/*.zig` code.

### Decision: Use `RuntimeSpec + ExecutionRequest + ExecutionPlanner` as the contract

These types separate:

- behavior-defining runtime inputs
- canonical per-request inputs
- derived execution decisions

This makes behavior easier to test and keeps transport payloads out of runtime
internals.

### Decision: Keep room history and working memory separate

The runtime contract distinguishes:

- room or thread session history for dialogue continuity
- agent-level working memory for abstracted, reusable memory
- cloud reference memory for shared or hydrated context

This preserves local privacy while still allowing the agent to build durable
working memory.

### Decision: Make memory local-first with selective cloud sync

The local device is authoritative for execution-time memory.

Cloud memory is:

- a reference layer on download
- a selective sync target on upload

The runtime contract should support sync-policy classes such as:

- `local_only`
- `cloud_summary_only`
- `cloud_structured_state`
- `cloud_full`

Phase 1 should emphasize `cloud_summary_only` and `cloud_structured_state`, not
raw-content sync by default.

### Decision: Keep skill loading dynamic and agent-driven

The runtime should expose a discoverable skill catalog but should not preload
full skill content into the initial conversation context.

Skills may come from:

- cloud-provided skill references
- local device skills

The intended flow is:

1. list visible skills
2. list files for a chosen skill
3. let the agent explicitly read only the files it needs

This keeps skills lightweight, preserves prompt budget, and lets local policy
control local-skill visibility.

### Decision: Keep logic aligned through compatibility fixtures

Because the runtime code path is separate, correctness must be defined by
contract-level cases:

- runtime identity changes
- session derivation
- reload / no-reload decisions
- memory freshness decisions
- skill loading semantics
- sync policy semantics

### Decision: Keep the first executable surface narrow

Phase 1 should implement:

- `executeConversationTurn(...)`

It may add delegated-task execution only if it cleanly fits the same runtime
path without introducing a second execution model.

The first caller should be gateway or an equivalent explicit adapter. Phase 1
should not require Matrix/channel rewiring.

### Decision: Use a single-runtime stateful shell before any pooling

Phase 1 should model one reusable `Runtime` instance per `RuntimeSpec`.

That runtime may preserve:

- room or thread continuity
- runtime-local session state
- local memory bindings required for repeated turns

Phase 1 should not add:

- a worker platform
- a runtime registry
- hidden pooling behind the executor

Runtime lifetime should stay explicit so the first implementation remains easy
to reason about and test.

### Decision: Equal-expiry lease ties remain a protocol limitation in phase 1

Phase 1 receives `context.assign` leases with behavior fields plus
`expires_at`, but no cloud-issued monotonic revision such as `issued_at_ms` or
`lease_version`.

That means equal-expiry but different-content leases are fundamentally
ambiguous:

- they may be a legitimate refresh that rotated config without extending expiry
- they may be a replay of older config that arrived later

The runtime must pick one failure mode. Phase 1 intentionally preserves
legitimate same-expiry refreshes instead of pinning stale runtime config.
`assigned_at_ms` is device-local receipt time and is not a valid substitute for
cloud freshness metadata.

### Decision: Defer direct tool execution

Direct tool execution needs a clearer router abstraction for:

- tool lookup
- argument decoding
- allowlist / visibility checks
- structured result shaping

That should not be forced into phase 1.

### Decision: Validate the new runtime directly before wiring it into the repo build

Because phase 1 is additive and does not modify existing `src/unseal/*.zig`
files, iterative validation should run directly against the new runtime module:

- `zig test src/unseal/runtime/root.zig`

Repo-wide commands remain required as additive safety checks:

- `zig build test --summary all`
- `zig build -Doptimize=ReleaseSmall`

### Decision: Prefer local wrappers around shared leaf abstractions

Phase 1 should reuse shared provider, memory, or tool leaf abstractions only
through narrow local wrapper seams where practical.

This keeps the standalone runtime isolated from upstream API churn while still
allowing selective logic reuse.

### Decision: Keep local skill policy simple in phase 1

Phase 1 should not invent a large local-skill policy subsystem.

Instead, the runtime contract should support a simple local visibility input
such as:

- a local allowlist
- a prefiltered visible-skill set

Richer policy objects can be designed later if product needs demand them.

### Decision: Check cloud-memory freshness on request or resume only

Phase 1 should evaluate cloud-memory freshness when:

- a new normalized execution request arrives
- a reusable runtime resumes a room or thread conversation

Background refresh is deferred.

## Risks / Trade-offs

- Separate runtime code may drift from upstream logic
  - Mitigation: compatibility fixtures and explicit logic contract
- Additive phase may delay eventual cutover
  - Mitigation: keep runtime names and interfaces close to the intended final
    product shape under `src/unseal/runtime/**`
- Reusing shared leaf abstractions may still expose some upstream API churn
  - Mitigation: keep the standalone runtime thin and isolate reuse behind local
    wrapper modules where needed
- Deferring transport integration may leave some edge semantics undiscovered
  until later
  - Mitigation: encode integration-sensitive assumptions as compatibility cases
    instead of relying on transport wiring to reveal them

## Migration Plan

### Phase 1

- Add standalone runtime capability under `src/unseal/runtime/**`
- Add compatibility fixtures
- Keep old code untouched
- Call the new executor from explicit adapters such as gateway only when ready
- Land this work in a way that remains compatible with the ongoing
  `refactor-unseal-product-layout` implementation

### Phase 2

- Evaluate delegated-task support
- Evaluate direct tool execution router
- Evaluate cutover strategy into main `unseal` execution flow
- Evaluate local-agent outbound network tools such as D2D execution and remote
  memory update surfaces

## Phase 1 Decision Gates

- Delegated-task execution remains deferred by default. It should only be added
  in phase 1 if it reuses the same runtime and executor path without requiring
  a second execution model.
- Direct tool execution remains deferred regardless of conversation-path
  progress.
