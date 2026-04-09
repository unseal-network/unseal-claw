# Unseal A2D Capability Completion Design

Date: 2026-04-09
Status: proposed
Scope: `src/unseal/runtime/**`, `src/tools/**`, `src/skills.zig`

## 1. Context

`nullclaw` already implements the core A2D runtime path:

- `context.request` / `context.assign`
- `task.execute`
- `tool.execute`
- `capability.list` / `capability.describe`
- `context.invalidate`

The current gap is not basic protocol viability. The gap is protocol completeness and discovery-to-execution continuity.

The current code can:

- discover tools
- discover cloud and local skills
- call direct tools

But it cannot yet fully satisfy the updated A2D protocol and execution-routing model because:

- `task.progress` and `task.result` still use legacy flat payloads instead of the v1 envelope
- task replies do not yet preserve the logical cloud `agent_id` consistently or
  guarantee unique per-event reply ids
- `task.cancel`, `tool.progress`, `tool.output`, and `tool.cancel` are declared in the protocol parser but not implemented in business logic
- `include_device_caps` is parsed but ignored
- skills are discoverable but not callable through `tool.execute`

The cross-project A2D protocol now defines a routing model where capabilities may declare:

- `direct_callable`
- `requires_agent`
- `invoke_via`
- `invoke_name`

That model allows skills to remain semantically distinct from tools while still being callable through `tool.execute` when a runtime exposes a stable callable skill boundary.

## 2. Goals

- Make `nullclaw` advertise A2D capabilities using the latest routing semantics.
- Allow callable skills to be discovered and invoked through `tool.execute`.
- Preserve the distinction between tools and skills in discovery results.
- Upgrade task replies to the v1 envelope so A2D replies are consistent.
- Close the highest-value protocol gaps without inventing a second execution model.

## 3. Non-Goals

- Introducing a new `skill.execute` message family
- Making every skill callable by default
- Exposing local chain-of-thought or verbose task transcripts to the cloud
- Reworking the Matrix transport/session layer for this change

## 4. Design Decisions

### Decision 1: Keep tools and skills semantically distinct

Capability discovery must continue to report:

- `kind = "tool"` for direct tools
- `kind = "skill"` for skills

Callable skills must not be disguised as tools. Instead, discovery results must declare the routing path explicitly.

### Decision 2: Add explicit routing fields to capability descriptors

Capability descriptors need two additional fields:

- `invoke_via`
  - `tool.execute` or `task.execute`
- `invoke_name`
  - required when `invoke_via = "tool.execute"`

This lets cloud agents route capability invocation without guessing from display names alone.

### Decision 3: Callable skills use `tool.execute`

When a skill is declared callable, the cloud invokes it through:

- `tool.execute`

with:

- `tool_name = invoke_name`

The device runtime resolves that callable skill and returns:

- `tool.accepted`
- `tool.result`

This keeps the protocol surface small and consistent with the updated A2D spec.

### Decision 4: Callable skill names are namespaced

Callable skill invocation must use a collision-safe name such as:

- `skill:<skill-id>`

This avoids collisions with ordinary tools such as `shell` or `delegate`.

If explicit metadata omits the invocation name, the runtime should synthesize
this default route rather than leaving callable discovery incomplete.

### Decision 5: Callable skill metadata must normalize cloud and local sources

The runtime cannot assume cloud and local skills arrive with identical raw
metadata.

It needs a small normalized callable-skill view that answers:

- is the skill direct-callable
- what `invoke_name` should the cloud use
- whether the skill still requires the local agent runtime

Metadata sources should be:

- local skills: `SKILL.toml`, `skill.json`, or `SKILL.md` frontmatter
- cloud skills: structured metadata on the skill record payload

If callable metadata is missing, the safe default remains discovery-only
routing through `task.execute`.

### Decision 6: Callable skill execution is a runtime-mediated boundary

In `nullclaw`, a skill is not a native tool implementation. It is a higher-level instruction surface.

Therefore callable skill execution should not try to pretend a skill is a plain `Tool` vtable.

Instead, skill execution should be handled by runtime business logic that:

1. resolves a callable skill capability
2. loads the skill source or metadata needed for execution
3. synthesizes a constrained local runtime turn for that skill
4. returns the final result as `tool.result`

This preserves the tool protocol while keeping the actual execution model aligned with how skills work in `nullclaw`.

### Decision 7: Task replies must move to the v1 envelope

`tool.*`, `capability.*`, and `error` already use v1 envelope metadata. `task.progress` and `task.result` must be upgraded to match.

Without this, the protocol surface remains internally inconsistent and cloud implementations must special-case task replies.

Task replies must also preserve the logical cloud `agent_id` from the inbound
request and produce a unique reply envelope `id` per emitted event. Correlation
belongs in `reply_to` and `causation_id`, not in reused reply ids.

### Decision 8: Device capabilities require an explicit inventory

`include_device_caps` should not remain a no-op. But device capabilities must come from a small explicit registry rather than ad hoc reflection over unrelated runtime internals.

The first implementation can expose a bounded set of device-local capabilities with stable names and descriptions.

## 5. Proposed Work Breakdown

The work should be implemented in this order:

1. Normalize callable-skill metadata for cloud and local sources
2. Extend capability descriptors with routing fields
3. Upgrade task replies to v1 envelope metadata, logical `agent_id`
   preservation, and unique per-event ids
4. Implement `tool.execute` callable skill dispatch
5. Implement `include_device_caps`
6. Add remaining control/lifecycle surfaces:
   - `task.cancel`
   - `tool.progress`
   - `tool.output`
   - `tool.cancel`

## 6. Risks

### Risk: Local skill metadata does not currently expose callable A2D routing

Mitigation:

- add a minimal skill invocation metadata surface for local skills
- keep the first format narrow and explicit

### Risk: Callable skill execution could accidentally bypass runtime policy

Mitigation:

- route skill execution through runtime business logic rather than pretending it is a native low-level tool
- keep lease checks, runtime identity, and reply emission in the existing runtime host path

### Risk: Capability discovery and invocation names drift

Mitigation:

- treat `invoke_name` as the canonical execution key
- test round-trip discovery -> invocation for both tools and callable skills

## 7. Acceptance Criteria

- `capability.list.result` and `capability.describe.result` include enough routing information for cloud agents to choose between `tool.execute` and `task.execute`
- callable skills appear as `kind = "skill"` and can be invoked through `tool.execute`
- `tool.execute` supports both direct tools and callable skills
- `task.progress` and `task.result` emit v1 envelope replies
- `include_device_caps = true` returns a non-empty, explicit device capability set when such capabilities are configured
- the unsupported protocol surfaces are explicitly implemented or explicitly rejected rather than silently ignored
