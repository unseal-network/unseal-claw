# Unseal Standalone Runtime Phase 1 Plan

> **For agentic workers:** use this plan only after the revised design in
> [2026-04-06-unseal-execution-context-design.md](/Users/Ruihan/go/src/nullclaw/docs/superpowers/specs/2026-04-06-unseal-execution-context-design.md)
> is accepted. Also read
> [docs/harness/unseal-runtime-boundary.md](/Users/Ruihan/go/src/nullclaw/docs/harness/unseal-runtime-boundary.md)
> before editing runtime-adjacent code.

**Goal:** deliver a standalone `unseal` runtime/executor that preserves shared
logic semantics while avoiding upstream merge pressure on shared runtime files.

**Architecture:** `unseal` normalizes cloud and transport input into
`RuntimeSpec + ExecutionRequest`, derives decisions via `ExecutionPlanner`, and
executes through a standalone runtime under `src/unseal/runtime/`. Shared code
alignment is maintained through contract docs and compatibility tests rather
than shared runtime assembly.

**Tech Stack:** Zig 0.15.2, existing NullClaw provider/memory/tool ecosystem
where useful, `src/unseal/**` standalone execution path, compatibility tests

**Relationship To Existing Work:** This plan is additive to
`refactor-unseal-product-layout`. It adds runtime capability inside the
`src/unseal/**` tree; it does not replace the layout refactor.

---

## Scope Guardrails

- Do not refactor shared upstream runtime assembly in Phase 1.
- Do not modify `ChannelRuntime.init()` as part of this phase.
- Do not implement a worker platform in Phase 1.
- Do not add runtime pooling or a runtime registry in Phase 1.
- Do not refactor Matrix transport or channel ingestion in Phase 1.
- Do not implement direct tool execution until the standalone runtime is stable.
- Do not modify existing `src/unseal/*.zig` execution files in Phase 1.
- Keep shared-file edits at or near zero unless a truly generic blocker appears.

---

## File Structure

**Files to Create:**

- `src/unseal/runtime/root.zig`
- `src/unseal/runtime/runtime_spec.zig`
- `src/unseal/runtime/execution_request.zig`
- `src/unseal/runtime/execution_planner.zig`
- `src/unseal/runtime/runtime.zig`
- `src/unseal/runtime/executor.zig`
- `src/unseal/runtime/compat_cases.zig` or equivalent compatibility-fixture module

**Files to Modify:**

- none in the current additive phase unless export wiring becomes necessary
- `src/root.zig` only if a shared export is genuinely helpful
- `docs/superpowers/specs/2026-04-06-unseal-execution-context-design.md`
- `docs/harness/unseal-runtime-boundary.md` only if code proves a harness rule
  stale

**Files Explicitly Deferred:**

- `src/channel_loop.zig`
- `src/session.zig`
- `src/unseal/runtime_registry.zig`
- `src/unseal/worker_dispatcher.zig`
- any Matrix transport wiring file
- any direct tool router

**Validation Commands:**

- `openspec validate add-unseal-standalone-runtime --strict`
- `zig test src/unseal/runtime/root.zig`
- `zig build test --summary all`
- `zig build -Doptimize=ReleaseSmall`

Use `zig test src/unseal/runtime/root.zig` for iterative work because Phase 1
does not wire the new runtime into existing build targets. Keep repo-wide build
and test commands as sanity checks to prove additive safety.

Add focused unit tests for contract behavior before broad integration work.

---

## Phase 1 Deliverable

Phase 1 is complete only when all of the following are true:

- `src/unseal/runtime/**` exists and compiles as a standalone Zig module
- the new code can run contract tests without importing old `src/unseal/*.zig`
  execution files
- `RuntimeSpec`, `ExecutionRequest`, and `ExecutionPlanner` are stable enough
  to drive compatibility fixtures
- a reusable `Runtime` instance can execute at least one conversation-turn path
  for a single runtime identity
- a thin `Executor` can drive that path from normalized inputs
- direct tool execution, worker/registry, and Matrix/channel rewiring remain
  explicitly deferred

---

## Runtime File Responsibilities

### `src/unseal/runtime/root.zig`

This is the only module-level import surface for Phase 1.

It should:

- export `RuntimeSpec`
- export `ExecutionRequest`
- export `ExecutionPlanner`
- export `Runtime`
- export `Executor`
- export compatibility fixtures

It should not:

- parse Matrix payloads
- expose old `src/unseal/*.zig` entrypoints
- hide transport or gateway coupling

### `src/unseal/runtime/runtime_spec.zig`

Owns behavior-defining runtime inputs only.

It should define:

- provider/model/runtime behavior fields
- soul/system-prompt fields
- capability-visibility references that change runtime behavior
- helper validation for malformed runtime specs
- hash/equality helpers for runtime identity derivation

It should not define:

- room ids
- thread ids
- message content
- derived session keys

### `src/unseal/runtime/execution_request.zig`

Owns canonical request facts only.

It should define:

- `agent_id`
- room/thread identifiers
- sender identity
- execution mode
- normalized payload
- request-level metadata needed for planning

It should not define:

- `session_key`
- working-memory scope id
- runtime hash
- trusted pre-derived routing information

### `src/unseal/runtime/execution_planner.zig`

Owns derived decisions.

It should expose pure or near-pure functions for:

- runtime identity derivation from `RuntimeSpec`
- session key derivation from canonical room/thread facts
- working-memory scope derivation
- runtime reload vs reuse decision
- cloud-memory freshness decision
- cloud-sync eligibility decision
- visible skill-catalog derivation without making skill changes a reload trigger

This file should remain the main source of truth for compatibility fixtures.

### `src/unseal/runtime/runtime.zig`

Owns the stateful runtime instance for a single `RuntimeSpec`.

In Phase 1, it should:

- represent one runtime identity at a time
- retain per-runtime session history for repeated calls in tests/adapters
- own only the minimum state needed for local execution
- stay transport-neutral

It should not:

- own a global runtime pool
- parse gateway or Matrix input
- introduce cross-runtime scheduling

### `src/unseal/runtime/executor.zig`

Owns the thin request execution surface.

In Phase 1, it should:

- validate normalized inputs
- call planner functions
- dispatch a supported mode into a supplied or locally owned `Runtime`
- expose `executeConversationTurn(...)`
- optionally expose `executeDelegatedTask(...)` only if it cleanly reuses the
  same path

It should not:

- embed a hidden runtime registry
- parse transport payloads
- add direct tool execution

### `src/unseal/runtime/compat_cases.zig`

Owns implementation-agnostic golden behavior.

It should define cases for:

- runtime identity
- session derivation
- reload vs no-reload
- memory freshness
- sync policy
- skill visibility and no-reload-on-skill-change
- room-history vs working-memory separation
- additive-phase assumptions

---

## Implementation Slices

Work should proceed in order. Do not start a later slice until the earlier
slice is passing its own acceptance checks.

### Slice A: Contract Types Only

Files:

- `src/unseal/runtime/root.zig`
- `src/unseal/runtime/runtime_spec.zig`
- `src/unseal/runtime/execution_request.zig`

Outcome:

- normalized inputs compile
- no runtime behavior yet
- no old-code dependency

Acceptance:

- `zig test src/unseal/runtime/root.zig` passes with basic type/validation tests
- `openspec validate add-unseal-standalone-runtime --strict` passes

### Slice B: Planner And Compatibility Truth

Files:

- `src/unseal/runtime/execution_planner.zig`
- `src/unseal/runtime/compat_cases.zig`

Outcome:

- all identity/session/memory/skill decisions are explicit and testable

Acceptance:

- planner tests pass in isolation
- compatibility cases cover every OpenSpec requirement that does not need a
  live runtime instance

### Slice C: Single-Runtime Stateful Shell

Files:

- `src/unseal/runtime/runtime.zig`

Outcome:

- one `Runtime` instance can serve repeated turns for one `RuntimeSpec`
- session continuity exists inside that runtime instance

Acceptance:

- repeated turns in the same room keep continuity
- a second runtime instance with different identity stays isolated
- no global runtime registry exists

### Slice D: Thin Executor Surface

Files:

- `src/unseal/runtime/executor.zig`

Outcome:

- normalized callers can invoke `executeConversationTurn(...)`
- delegated-task support is either cleanly added or explicitly deferred

Acceptance:

- executor tests prove transport-neutral calling
- gateway-style test helper can call executor without Matrix parsing
- unsupported future surfaces return explicit `error.NotSupported` or remain
  unimplemented

### Slice E: Additive Safety Validation

Files:

- docs only if needed

Outcome:

- the runtime is still isolated from old code
- repo-wide sanity still passes

Acceptance:

- `zig test src/unseal/runtime/root.zig`
- `zig build test --summary all`
- `zig build -Doptimize=ReleaseSmall`
- `openspec validate add-unseal-standalone-runtime --strict`

---

## Task 1: Define Shared Logic Contract Inputs

**Files:**

- Create: `src/unseal/runtime/runtime_spec.zig`
- Create: `src/unseal/runtime/execution_request.zig`
- Create: `src/unseal/runtime/execution_planner.zig`

- [ ] **Step 1: Define `RuntimeSpec`**

Model only behavior-defining runtime fields:

- provider/model
- connection parameters
- `soul` / system prompt
- capability-surface references that materially change runtime behavior

Expected:

- no room/thread/message content
- no derived routing fields
- clear hash/equality semantics for runtime identity tests
- validation rejects malformed specs early

- [ ] **Step 2: Define `ExecutionRequest`**

Model canonical execution facts:

- `agent_id`
- room/thread identifiers
- sender identity
- execution mode
- payload

Expected:

- no `session_key`
- no memory binding ids
- no prompt-type reuse
- request validation is local and side-effect free

- [ ] **Step 3: Define `ExecutionPlanner`**

Add pure or near-pure functions for:

- runtime identity hashing
- session key derivation
- memory scope derivation
- reload / no-reload decision
- memory freshness action decision
- sync-policy eligibility
- skill visibility derivation that does not alter runtime identity

Expected:

- planner functions remain usable without constructing a runtime instance
- planner owns all derived keys that external callers are not allowed to pass

- [ ] **Step 4: Write table-driven tests first**

Add focused unit tests covering:

- room vs thread vs delegated-task session derivation
- runtime identity changes on provider/model/soul changes
- no reload on message or room change
- memory freshness decision matrix
- skill visibility and no-reload-on-skill-change behavior
- cloud sync policy decisions for local-only vs structured-state entries
- agent-scoped working-memory scope derivation
- additive rule that caller input cannot bypass planner-derived session keys

- [ ] **Step 5: Validate**

Run:

```bash
zig test src/unseal/runtime/root.zig
zig build test --summary all
```

Expected:

- planner logic is testable in isolation
- repo-wide safety remains unchanged

---

## Task 2: Build Standalone Unseal Runtime

**Files:**

- Create: `src/unseal/runtime/runtime.zig`

- [ ] **Step 1: Define the standalone runtime boundary**

The runtime should own only what `unseal` needs to execute locally:

- provider binding
- memory binding
- skill visibility state
- executor-facing session handling

It may reuse shared leaf abstractions or factories, but should not require
modifying upstream runtime assembly.

Expected:

- one runtime instance corresponds to one `RuntimeSpec`
- the runtime can be reused across repeated turns in tests/adapters
- runtime lifetime is explicit; no global cache is introduced here

- [ ] **Step 2: Keep the runtime separate from transport**

Do not parse Matrix events or gateway payloads here. The runtime should consume
normalized types only.

Expected:

- transport-neutral API surface
- no Matrix-specific types cross the runtime boundary

- [ ] **Step 3: Add focused tests for runtime identity isolation**

Test at least:

- distinct runtime identities remain isolated
- provider/system-prompt choices do not leak between runtimes
- repeated turns on the same runtime retain room continuity
- room history remains distinct from working-memory facts

- [ ] **Step 4: Validate**

Run:

```bash
zig test src/unseal/runtime/root.zig
zig build test --summary all
```

Expected:

- PASS with no dependency on shared runtime mutation
- no existing `src/unseal/*.zig` file changes are needed to run tests

---

## Task 3: Add Thin Unseal Executor

**Files:**

- Create: `src/unseal/runtime/executor.zig`

- [ ] **Step 1: Build the executor over the standalone runtime**

The executor should:

- accept `RuntimeSpec` and `ExecutionRequest`
- call `ExecutionPlanner`
- resolve or build the required standalone runtime
- route supported modes through the standalone runtime

Expected:

- no transport parsing
- no hidden worker system
- no hidden runtime registry beyond whatever explicit runtime ownership tests
  require

- [ ] **Step 2: Implement `executeConversationTurn(...)`**

Back this entrypoint with the standalone runtime’s conversation path.

Expected:

- explicit input validation
- explicit unsupported-mode handling
- deterministic return shape suitable for gateway-first callers

- [ ] **Step 3: Implement `executeDelegatedTask(...)` only if it cleanly fits the same path**

If delegated tasks can still reuse the same executor/runtime path cleanly, add
them now. Otherwise defer instead of forcing an awkward abstraction.

Decision gate:

- if delegated-task support needs a second execution model, stop and defer it
- do not distort the conversation path to make delegated tasks fit

- [ ] **Step 4: Keep the interface gateway-callable**

The executor is transport-neutral and callable from gateway first.

- [ ] **Step 5: Add focused integration tests**

Test at least:

- one room dialogue turn through the executor
- two turns in the same room against the same runtime instance
- no contamination between distinct runtime identities
- delegated task behavior if implemented in this phase
- explicit unsupported behavior for deferred surfaces

- [ ] **Step 6: Validate**

Run:

```bash
zig test src/unseal/runtime/root.zig
zig build test --summary all
```

Expected:

- PASS
- one stable local execution surface exists without touching old execution code

---

## Task 4: Add Compatibility Fixtures

**Files:**

- Create: `src/unseal/runtime/compat_cases.zig` or equivalent fixture module
- Modify: docs if fixture coverage reveals ambiguity

- [ ] **Step 1: Encode contract-level golden cases**

Add compatibility cases for:

- runtime identity changes
- session derivation
- reload / no-reload behavior
- memory freshness behavior
- skill loading semantics
- sync policy semantics
- room-history-vs-working-memory separation
- additive phase-1 assumptions such as existing execution files remaining
  untouched and gateway-first calling

Also include:

- local skill visibility remains policy-gated
- skill catalog updates do not force runtime reload
- planner remains owner of derived session and memory keys

- [ ] **Step 2: Make the fixtures implementation-agnostic**

The fixtures should describe expected behavior, not internal implementation
shape.

Expected:

- fixtures can be reused even if runtime internals change later
- fixture naming tracks contract language from OpenSpec

- [ ] **Step 3: Validate**

Run:

```bash
zig test src/unseal/runtime/root.zig
zig build test --summary all
```

Expected: PASS, with contract behavior frozen in tests.

---

## Task 5: Defer Future Surfaces Explicitly

**Files:**

- Modify: `docs/superpowers/specs/2026-04-06-unseal-execution-context-design.md`
- Modify: this plan file if implementation reveals new constraints

- [ ] **Step 1: Do not implement direct tool execution yet**

Document it as deferred until the standalone runtime is stable and a clear
router abstraction exists.

- [ ] **Step 2: Do not add runtime registry / worker dispatcher yet**

Only revisit if standalone execution proves insufficient for actual load or
coordination needs.

- [ ] **Step 3: Do not wire Matrix/channel ingestion yet**

Gateway or another explicit adapter should be the first caller.

- [ ] **Step 4: Final validation**

Run:

```bash
openspec validate add-unseal-standalone-runtime --strict
zig test src/unseal/runtime/root.zig
zig build test --summary all
zig build -Doptimize=ReleaseSmall
```

Expected: PASS, with a stable standalone `unseal` execution surface and a clear
contract-first path for later evolution.
