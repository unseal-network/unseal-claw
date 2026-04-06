# Unseal Execution Logic Contract Design

**Last updated:** 2026-04-06
**Audience:** maintainers designing the `unseal` execution contract over `nullclaw`
**Status:** revised design draft for logic-shared, code-separate evolution

> This design is additive to
> [refactor-unseal-product-layout](/Users/Ruihan/go/src/nullclaw/openspec/changes/refactor-unseal-product-layout/proposal.md),
> not a replacement for it.

---

## 1. Goal

Define a stable execution logic contract that allows:

- `unseal` to evolve independently without blocking upstream sync
- `nullclaw` and `unseal` to share execution semantics without requiring a
  shared runtime implementation
- local-device memory, skills, and tools to remain under device control
- cloud-managed agent configuration to drive local execution behavior

The key shift is:

- **shared logic**
- **separate code**

The contract is the source of truth. Runtime code may diverge structurally as
long as it preserves the same semantics.

---

## 2. Design Position

The preferred long-term shape is:

```text
unseal transport / cloud config
    -> RuntimeSpec + ExecutionRequest
    -> unseal runtime
    -> local execution result
```

`nullclaw` remains a reference execution model and upstream logic source, but
`unseal` is allowed to maintain its own runtime implementation under
`src/unseal/runtime/`.

The shared asset is not the code path. The shared asset is the contract:

- runtime identity rules
- session semantics
- memory semantics
- skill semantics
- tool invocation semantics
- compatibility fixtures and golden cases

This avoids forcing `unseal` work into shared upstream files just to preserve a
single runtime implementation.

---

## 3. First-Phase Scope

### Included

- `RuntimeSpec`
- `ExecutionRequest`
- `ExecutionPlanner`
- a standalone `unseal` executor/runtime path
- local-first memory with cloud reference and selective cloud sync
- dynamic skill discovery through a skill tool
- gateway-callable execution interfaces
- a compatibility matrix / golden cases that define expected logic

### Not Included In Phase 1

- upstream shared-core refactor
- shared embedded runtime extraction
- Matrix transport integration refactor
- worker platform / runtime registry / actor model
- direct remote execution implementation
- remote capability-call implementation
- direct tool execution implementation
- edits to existing `src/unseal/*.zig` execution files

---

## 4. Shared Logic Contract

The long-lived shared asset is a logic contract, not a shared runtime object
graph.

The contract should define:

1. runtime identity
2. session model
3. memory model
4. skill model
5. tool invocation model
6. sync and freshness semantics

This contract should be documented and later backed by compatibility fixtures.

---

## 5. RuntimeSpec

`RuntimeSpec` is the immutable behavior-defining input.

It should contain only fields that define the execution baseline, such as:

- `agent_id`
- `agent_version`
- `config_hash`
- provider selection
- model selection
- provider connection parameters
- `soul` / system prompt
- capability-surface references that materially affect runtime behavior

It must not contain:

- room/thread identifiers
- message content
- raw transport payloads
- derived session keys
- derived memory bindings

### 5.1 Runtime Identity Rule

Runtime identity is derived from `RuntimeSpec`.

These should trigger a runtime identity change:

- provider selection
- model selection
- provider connection parameters
- provider API mode
- `soul` / system prompt
- other explicit behavior-baseline runtime fields

These should not:

- room id
- thread id
- task id
- message content
- conversation metadata
- memory contents
- dynamic skill usage

This is a contract rule. Both runtimes should agree on it even if implemented
with different internal objects.

---

## 6. ExecutionRequest

`ExecutionRequest` is the canonical per-call execution input.

It should contain:

- `RuntimeSpec`
- conversation binding facts
- execution mode
- request payload

The execution-layer conversation data should use a distinct name such as
`ConversationBinding` to avoid confusion with prompt-facing metadata structs.

### 6.1 ConversationBinding

It should contain canonical facts only:

- channel identity
- room id
- optional thread id
- sender identity
- agent identity

It should not contain:

- pre-derived `session_key`
- pre-derived memory binding ids
- prompt-only metadata structures

Derived routing belongs in planner logic.

### 6.2 Phase 1 Modes

Phase 1 should define:

- `conversational_turn`
- `delegated_agent_task`

Reserved for later:

- `direct_remote_execution`
- `remote_capability_call`
- `tool_call`

---

## 7. ExecutionPlanner

`ExecutionPlanner` is the pure or near-pure derivation layer that turns
canonical input into runtime decisions.

Responsibilities:

- derive runtime identity from `RuntimeSpec`
- derive session key from conversation facts
- derive memory scope bindings
- decide reload / no-reload
- decide cloud-memory freshness action

This is the main test seam for keeping logic aligned across implementations.

### 7.1 Session Contract

Per-agent room continuity remains:

- room:
  - `matrix:room:<room_id>:agent:<agent_id>`
- thread:
  - `matrix:room:<room_id>:thread:<thread_id>:agent:<agent_id>`
- delegated task:
  - `agent-task:<task_id>:agent:<agent_id>`

This is a behavioral contract, not a storage implementation detail for callers
to provide directly.

### 7.2 Memory Scope Contract

Planner outputs should include at least:

- current room session scope
- per-agent working-memory scope
- cloud reference freshness action

---

## 8. Memory Contract

Memory remains local-first and layered.

### 8.1 Layers

1. **Cloud Reference Memory**
   - downloaded from cloud
   - used as reference input
   - not treated as ultimate truth

2. **Local Agent Working Memory**
   - primary working memory
   - shared across the same agent where policy allows
   - local device is authoritative

3. **Room Session History**
   - raw room/thread history
   - used for dialogue continuity and source recall

### 8.2 Local-First Rule

When local and cloud memory disagree:

- local working memory is authoritative for execution
- cloud memory remains reference input until locally incorporated
- room session history is not implicitly replaced by cloud state

### 8.3 Working Memory Content

Agent working memory stores abstracted or important memory, not all raw room
history.

Examples:

- preferences
- stable facts
- task state
- important decisions
- summarized reusable context

### 8.4 Cloud Sync Rule

Local memory may sync selected content back to cloud, but only through explicit
policy classes such as:

- `local_only`
- `cloud_summary_only`
- `cloud_structured_state`
- `cloud_full`

Phase 1 emphasis:

- `cloud_structured_state` for task state/progress
- `cloud_summary_only` for low-sensitivity summaries

Raw room content remains local by default.

Phase 1 should therefore support explicit selective-sync outcomes such as:

- `local_only` entries remain local
- structured workflow state may sync as structured state
- summaries may sync without exposing full raw content

### 8.5 Freshness Rule

Cloud memory should carry a version/revision marker.

Freshness must be checked:

- on new task arrival
- on session resume

Freshness does not trigger runtime reload.

Implementations may differ structurally, but should agree on:

- stale vs fresh
- hydrated vs not hydrated
- incorporated vs pending incorporation

---

## 9. Skill Contract

The skill model is dynamic and tool-driven.

### 9.1 Sources

Two sources exist:

1. cloud skills
2. local skills

### 9.2 Loading Rule

Skills must not trigger runtime reload.

Skills should not be fully injected into the initial runtime prompt by default.

Instead:

- a visible skill catalog is exposed
- the agent uses a skill discovery tool to inspect available skills
- the agent lists files for a selected skill
- the agent chooses which files to read

This aligns with public Claude Code patterns where skill descriptions stay
available and full skill content is loaded when needed, not blindly preloaded in
the main conversation context ([Claude Code skills docs](https://code.claude.com/docs/en/skills)).

### 9.3 Skill Tool Responsibility

The skill tool should:

- list visible skills
- list files inside a selected skill

It should not be responsible for dumping all skill content at once.

---

## 10. Tool Invocation Contract

Phase 1 keeps direct tool invocation deferred, but the contract should still be
defined.

There are two distinct directions:

1. **Agent-mediated local execution**
   - the local agent plans and may choose tools

2. **Direct remote tool invocation**
   - a remote agent identifies a tool directly
   - the local device executes it directly
   - the result is structured, not an assistant reply

Direct tool execution should later require:

- tool name lookup
- structured arg decoding
- allowlist / visibility checks
- sandbox / policy enforcement
- cancellation semantics
- structured result shaping

This should be implemented behind an explicit router, not hidden in bridge glue.

---

## 11. Standalone Unseal Runtime

Phase 1 allows `unseal` to maintain a standalone runtime/executor path under
`src/unseal/runtime/`.

This runtime may reuse shared leaf abstractions or factories where convenient,
but it is not required to share the same top-level runtime assembly path as
upstream `nullclaw`.

The maintenance rule is:

- logic should stay aligned
- code may stay separate

This is the key trade-off that minimizes merge conflicts with upstream.

### 11.1 Upstream Sync Policy

When upstream changes:

- sync logic intentionally
- do not mirror structure mechanically
- adopt upstream fixes where they affect contract semantics
- preserve local product-specific implementation where structure differs but
  behavior remains aligned

---

## 12. Compatibility Matrix

To keep logic aligned while code diverges, the project should define a
compatibility matrix or golden fixture suite.

At minimum it should cover:

- runtime identity changes
- session derivation
- reload / no-reload decisions
- memory freshness decisions
- skill visibility and loading semantics
- sync policy decisions
- gateway-first phase-1 calling assumptions
- additive phase-1 assumptions such as existing execution files remaining
  untouched

This is the long-term mechanism that replaces shared implementation as the
source of truth.

---

## 13. Product Notes

The product should distinguish at least:

- Agent Profile
- Space (room/thread)
- Device-local vault of memory, skills, tools, and policy

This keeps room history, device-private state, and cloud-managed agent identity
from collapsing into one ambiguous object.

Delegated tasks should eventually present as jobs or activity records, not just
as disguised chat turns.

Remote capability exposure should later carry explicit policy and audit
semantics.

These product concerns do not require full Phase 1 implementation, but the
logic contract should leave room for them.
