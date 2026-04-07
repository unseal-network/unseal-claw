# Unseal Runtime Boundary

Long-lived maintenance constraints for `unseal` work that depends on the
shared `nullclaw` execution kernel. This document is a harness/knowledge-base
reference for coding agents and maintainers. It is not a feature spec.

Use this document when changing:

- `src/unseal/**`
- `src/channels/unseal*.zig`
- shared runtime seams touched by `unseal`

---

## 1. Ownership Model

The repository has two overlapping but distinct concerns:

- `nullclaw` owns the reusable execution kernel
- `unseal` owns product-specific control-plane, transport, and cloud adaptation

The default question for any new code is:

> Is this generic execution behavior, or is it only needed for `unseal`?

If it is generic execution behavior, it belongs in shared runtime code.
If it is `unseal`-specific behavior, it belongs in `src/unseal/` or
`src/channels/unseal*.zig`.

### 1.1 Shared Kernel Ownership

The shared kernel owns:

- provider creation and model execution
- memory backends and retrieval machinery
- tool registration and generic tool execution
- generic session management
- generic runtime composition
- generic observability and security policy enforcement

### 1.2 Unseal Ownership

`unseal` owns:

- Matrix and device-facing transport handling
- cloud agent configuration retrieval and normalization
- device verification and login/bootstrap flow
- conversion from transport/cloud payloads into execution requests
- product-specific orchestration above the shared runtime

---

## 2. Rebase-Sensitive Files

These files are high-churn shared code and should trend back toward upstream
`nullclaw` shape over time:

- `src/main.zig`
- `src/daemon.zig`
- `src/channel_loop.zig`
- `src/channel_manager.zig`
- `src/config.zig`
- `src/config_types.zig`
- `src/session.zig`

Rules:

- Avoid long-lived `unseal` ownership here.
- Keep diffs narrow, generic, and temporary where possible.
- If `unseal` needs these files changed, treat the change as bridge code that
  should later be extracted into a dedicated seam.

---

## 3. Preferred Unseal-Owned Areas

Long-lived `unseal` divergence should be concentrated in:

- `src/unseal/**`
- especially new runtime capability under `src/unseal/runtime/**`
- `src/channels/unseal*.zig`
- `src/protocol/**`
- `src/matrix/**` when the code is truly unseal-specific
- `docs/unseal/**`
- `docs/harness/unseal-runtime-boundary.md`

Preferred working rule:

- put new `unseal` runtime-adjacent logic under `src/unseal/runtime/` first
- only touch shared files when a generic seam does not exist yet

---

## 4. Approved Seams

The acceptable long-term seam is:

```text
unseal transport / cloud mapping
    -> normalized execution request
    -> standalone unseal runtime
    -> local execution result
```

The seam should stay narrow and explicit.

### 4.1 RuntimeSpec

`RuntimeSpec` should contain only behavior-defining runtime fields, such as:

- provider selection
- model selection
- provider connection parameters
- system prompt / soul
- tool or MCP visibility references that materially change capability surface

`RuntimeSpec` must be:

- immutable
- hashable/cacheable
- byte-exact for behavior fields except where the contract explicitly defines
  canonicalization

Current phase-1 rule:

- `base_url` is canonicalized and must be HTTPS
- `provider`, `model`, `api_key`, and `soul` remain byte-exact
- agent isolation is enforced through `ExecutionRequest` and planner-derived
  session / memory keys, not by folding `agent_id` into runtime identity
- free of transport payloads and per-message content

### 4.2 ExecutionRequest

`ExecutionRequest` should carry canonical execution facts only, such as:

- `agent_id`
- room/thread identifiers
- sender identity
- execution mode
- task/message payload

It should not carry pre-derived runtime-internal keys.

### 4.3 ExecutionPlanner

Derivations belong in a planner layer, not in transport input:

- session key derivation
- memory scope derivation
- runtime reuse vs reload decision
- memory freshness action decision

These functions should be pure where practical and unit-testable in isolation.

### 4.4 Standalone Runtime

`unseal` may maintain a standalone runtime implementation under
`src/unseal/runtime/`.

That runtime may reuse shared leaf abstractions or helper factories, but it does
not need to share the same top-level runtime assembly path as upstream
`nullclaw`.

The goal is:

- shared logic
- separate code

### 4.5 Compatibility Matrix

When code is separate, behavior must be pinned by compatibility fixtures or
golden cases.

At minimum these should cover:

- runtime identity changes
- session derivation
- reload / no-reload behavior
- memory freshness decisions
- skill visibility and loading semantics
- sync policy semantics

### 4.6 ToolRouter

Direct tool invocation must eventually cross an explicit router that handles:

- tool lookup
- argument decoding
- allowlist / visibility checks
- reply shaping
- cancellation / interruption integration
- policy and memory-scope setup

Do not hide direct tool execution in ad hoc bridge glue.

### 4.7 MemoryReconciler

Cloud-memory freshness, hydration, and incorporation logic should live behind a
small reconciliation seam with explicit dependencies, not be smeared across
session code.

---

## 5. Forbidden Patterns

### 5.1 No New Ambient Unseal Overrides In Shared Runtime State

Do not add new long-lived `unseal_*` mutable override fields to shared runtime
managers such as `SessionManager`.

Reason:

- ambient mutable overrides are hard to test
- they are unsafe for concurrent multi-agent configurations
- they keep `unseal` churn inside rebase-sensitive files

### 5.2 No Accidental Shared-Core Entanglement

Do not modify shared runtime files merely to preserve structural similarity with
upstream.

If `unseal` needs product-specific runtime behavior, prefer implementing it
under `src/unseal/runtime/` and preserving alignment through contract tests rather than
forcing the behavior into shared upstream files.

### 5.3 No Transport Payloads Crossing Into Runtime Internals

Do not pass raw Matrix events, login state, approval objects, or protocol
envelopes into generic runtime code.

Normalize transport input first.

### 5.4 No Derived Session Or Memory Keys In External Request Protocols

External callers should pass canonical conversation facts, not trusted
pre-derived `session_key` or memory binding fields.

Derived keys must be computed inside the execution layer.

### 5.5 No Ad Hoc Direct Tool Path

Do not introduce a direct tool execution path that bypasses shared policy,
memory scoping, and interrupt wiring without going through an explicit shared
router abstraction.

### 5.6 No Product Policy Leakage Into Prompt Types

Do not reuse generic prompt-facing types for product routing state if the names
or responsibilities diverge.

Example:

- prompt metadata about sender/channel is not the same thing as
  `unseal` conversation routing and memory binding state

---

## 6. Phase 1 Shape

For the current integration phase, prefer the smallest viable shape:

- one normalized request boundary
- one standalone `unseal` runtime under `src/unseal/runtime/`
- one callable execution surface for conversation turns
- delegated tasks only if they still reuse the same executor/runtime path

Defer until proven necessary:

- runtime registry
- worker dispatcher
- multi-runtime pooling
- direct tool invocation implementation
- transport-specific channel rewiring

The burden of proof is on any new layer added before a concrete caller exists.

---

## 7. Review Checklist

Before merging `unseal` runtime-related changes, check:

1. Did this change touch a rebase-sensitive shared file?
2. If yes, is the change genuinely generic, or is it bridge code that should be
   extracted later?
3. Did this change introduce new ambient mutable `unseal` runtime state?
4. Did this change unnecessarily pull `unseal` runtime behavior back into
   shared upstream files?
5. Did this change pass derived session/memory keys across the boundary instead
   of canonical facts?
6. Did this change widen remote capability or local device exposure without
   explicit policy and audit discussion?
7. Did this change introduce a new product concept that belongs in spec docs
   rather than harness docs?
8. Did this change modify existing `src/unseal/*.zig` files when the same work
   could live as a new file under `src/unseal/runtime/`?
9. If this change touched lease freshness, did it avoid treating local
   `assigned_at_ms` as authoritative cloud freshness metadata?

If any answer is uncomfortable, stop and narrow the seam.

---

## 8. Relationship To Specs

Use specs for:

- execution semantics
- runtime behavior
- session and memory model
- feature phases and acceptance scope

Use this harness for:

- ownership boundaries
- rebase policy
- allowed seams
- forbidden implementation patterns
- review heuristics for maintainers and coding agents
