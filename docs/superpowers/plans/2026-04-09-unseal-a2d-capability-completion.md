# Unseal A2D Capability Completion Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Complete the missing A2D capability surfaces in `nullclaw` so tools and callable skills can both be discovered and invoked correctly, while bringing task replies, routing metadata, and control messages into line with the current A2D protocol.

**Architecture:** Keep the existing Matrix transport/session path unchanged and finish the protocol/business layer in `src/unseal/runtime/**`. Normalize cloud/local callable-skill metadata into one routing model, extend capability descriptors with explicit routing metadata, add a runtime-mediated callable-skill execution path behind `tool.execute`, and upgrade task replies plus remaining control surfaces to the v1 envelope model.

**Tech Stack:** Zig 0.15.2, Matrix to-device APIs, libolm-backed Olm/Megolm, existing nullclaw runtime/tool system, local and cloud skill catalogs.

---

## Hard Gate

This plan is governed by a non-negotiable unified acceptance gate:

- no item deletion
- no downgrade
- no “follow-up later” reclassification
- no unilateral scope reduction

Any unchecked item in the unified acceptance matrix is treated as a major incident.

## Status

- [ ] Task 1: Fix protocol-blocking reply wire shapes (implementation complete, commit pending)
- [ ] Task 2: Complete capability descriptor routing and version metadata (implementation complete, commit pending)
- [ ] Task 3: Preserve reply correlation and add idempotency conflict handling
- [ ] Task 4: Complete `task.execute` request shape support
- [ ] Task 5: Add callable skill metadata for cloud and local skills
- [ ] Task 6: Implement callable skill execution through `tool.execute`
- [ ] Task 7: Implement explicit device capability discovery
- [ ] Task 8: Implement remaining A2D control and lifecycle gaps
- [ ] Task 9: Implement the full `skill.*` responder surface
- [ ] Task 10: Enforce `skill.*` path and permission boundaries
- [ ] Task 11: Verify discovery -> invocation end-to-end and update protocol references

## Unified Acceptance Matrix

- [ ] `context.request -> context.assign` end-to-end passes
- [ ] `capability.list` end-to-end passes
- [ ] `capability.describe` end-to-end passes
- [ ] `tool.execute -> tool.accepted -> tool.progress -> tool.output -> tool.result` end-to-end passes
- [ ] `task.execute -> task.accepted -> task.progress -> task.result` end-to-end passes
- [ ] `task.cancel` end-to-end passes
- [ ] `tool.cancel` end-to-end passes
- [ ] duplicate same payload replay passes
- [ ] duplicate conflicting payload returns `error.idempotency_conflict`
- [ ] `skill.catalog` end-to-end passes
- [ ] `skill.entries` end-to-end passes
- [ ] `skill.entry.stat` end-to-end passes
- [ ] `skill.entry.read` end-to-end passes
- [ ] direct-callable skill discover/describe/execute/result end-to-end passes
- [ ] all normal-path control messages use encrypted transport
- [ ] every A2D message emitted by `nullclaw` is parseable by `unseal-agents`
- [ ] every A2D message emitted by `unseal-agents` is parseable and handleable by `nullclaw`

## File Map

**Modify**
- `src/unseal/runtime/a2d_protocol.zig`
  - Add `invoke_via` / `invoke_name` capability fields, v1 task reply serialization, and any missing parsers for control messages.
- `src/unseal/runtime/reply_bridge.zig`
  - Emit upgraded task reply envelopes and new tool/control reply variants.
- `src/unseal/runtime/device_host.zig`
  - Return routable capability descriptors, resolve callable skills, implement missing control handlers, and dispatch callable skills through runtime business logic.
- `src/unseal/runtime/a2d_entry.zig`
  - Accept any new routed task/tool request forms needed by callable-skill execution.
- `src/unseal/runtime/executor.zig`
  - Add a bounded skill-execution entrypoint if the host needs runtime help to execute callable skills.
- `src/unseal/runtime/tool_executor.zig`
  - Keep direct tool execution focused on true tools; add any helper needed for non-tool fallback boundaries.
- `src/unseal/runtime/skill_client.zig`
  - Parse callable-skill metadata from cloud skill records.
- `src/skills.zig`
  - Expose minimal local skill invocation metadata needed for callable-skill discovery from `SKILL.toml`, `skill.json`, or `SKILL.md` frontmatter.
- `src/tools/unseal_a2d_reply.zig`
  - Emit v1 task reply envelopes once task replies are upgraded.
- `src/tools/unseal_skill_discovery.zig`
  - Optionally enrich discovery payload with callable metadata once capability routing is formalized.

**Create**
- `src/unseal/runtime/device_capabilities.zig`
  - Explicit inventory for `include_device_caps` so device capability discovery is not a no-op.
- `src/unseal/runtime/skill_capability.zig`
  - Shared helpers for converting cloud/local skill metadata into A2D capability descriptors and invocation records.

**Tests**
- `src/unseal/runtime/a2d_protocol.zig`
- `src/unseal/runtime/reply_bridge.zig`
- `src/unseal/runtime/device_host.zig`
- `src/unseal/runtime/skill_client.zig`
- `src/tools/unseal_a2d_reply.zig`
- `src/tools/unseal_skill_discovery.zig`

## Task 1: Upgrade `task.progress` and `task.result` to the v1 envelope

**Files:**
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/runtime/reply_bridge.zig`
- Modify: `src/tools/unseal_a2d_reply.zig`
- Test: `src/unseal/runtime/a2d_protocol.zig`
- Test: `src/unseal/runtime/reply_bridge.zig`
- Test: `src/tools/unseal_a2d_reply.zig`

- [x] Add failing tests proving `task.progress` and `task.result` currently do not include:
  - `v`
  - `id`
  - `agent_id`
  - `reply_to`
  - `causation_id`
- [x] Add failing tests proving task replies currently:
  - can substitute the Matrix sender user for the logical cloud `agent_id`
  - can reuse a deterministic reply `id` across repeated `task.progress` updates
- [x] Replace the legacy `TaskResultContent` / `TaskProgressContent` serializers with v1-envelope serializers aligned to the same `MessageMetaView` model already used by `tool.*` and `capability.*`.
- [x] Update `ReplyBridge.sendTaskProgress(...)` and `ReplyBridge.sendTaskResult(...)` to use the new content types.
- [x] Update `unseal_a2d_reply` so the local runtime can still emit task replies with enough metadata for the cloud to correlate them.
- [x] Ensure task replies preserve the logical inbound `agent_id` and generate a unique reply envelope `id` for each emitted event while keeping correlation in `reply_to` / `causation_id`.
- [x] Run focused tests:
  - `zig test src/unseal/runtime/a2d_protocol.zig`
  - `zig build test --summary all -Dtest-filter='tool.execute unseal_a2d_reply can emit task.progress before returning tool.result'`
  - `zig build test --summary all -Dtest-filter='unseal_a2d_reply inherits default metadata'`
- [ ] Commit:

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/reply_bridge.zig src/tools/unseal_a2d_reply.zig
git commit -m "feat(unseal): upgrade a2d task replies to v1 envelopes"
```

## Task 2: Extend capability descriptors with routing metadata

**Files:**
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/a2d_protocol.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [x] Add failing tests for capability serialization/deserialization that require:
  - `invoke_via`
  - `invoke_name`
  on direct-callable capabilities.
- [x] Extend `CapabilityDescriptor` in `a2d_protocol.zig` with:
  - `invoke_via: ?[]const u8`
  - `invoke_name: ?[]const u8`
- [x] Update capability serializers so tool descriptors emit:
  - `invoke_via = "tool.execute"`
  - `invoke_name = "<tool-name>"`
- [x] Update business-layer capability creation so skills can emit either:
  - discovery-only routing (`task.execute`)
  - direct-callable routing (`tool.execute`)
- [x] Run focused tests:
  - `zig test src/unseal/runtime/a2d_protocol.zig`
  - `zig build test --summary all -Dtest-filter='DeviceRuntimeHost replies to capability'`
- [ ] Commit:

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/device_host.zig
git commit -m "feat(unseal): add a2d capability routing metadata"
```

## Task 3: Add callable skill metadata for cloud and local skills

**Files:**
- Create: `src/unseal/runtime/skill_capability.zig`
- Modify: `src/unseal/runtime/skill_client.zig`
- Modify: `src/skills.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/skill_client.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] Define a minimal callable-skill metadata model that can answer:
  - is this skill callable through A2D
  - what is its stable `invoke_name`
  - should it route via `tool.execute` or `task.execute`
- [ ] Parse cloud-skill invocation metadata from `SkillRecord.metadata_json`.
- [ ] Expose matching local-skill invocation metadata from `SKILL.toml`, `skill.json`, or `SKILL.md` frontmatter without requiring full skill body loading.
- [ ] Default direct-callable skills without an explicit invocation name to `skill:<skill-id>`.
- [ ] Centralize the conversion from skill metadata to capability descriptors in `skill_capability.zig`.
- [ ] Ensure the default remains safe:
  - skills are discovery-only unless metadata explicitly marks them callable
- [ ] Run focused tests:
  - `zig test src/unseal/runtime/skill_client.zig`
  - `zig test src/unseal/runtime/device_host.zig --test-filter skill`
- [ ] Commit:

```bash
git add src/unseal/runtime/skill_capability.zig src/unseal/runtime/skill_client.zig src/skills.zig src/unseal/runtime/device_host.zig
git commit -m "feat(unseal): model callable skill capabilities for a2d"
```

## Task 3.1: Preserve inbound causation on emitted replies

**Files:**
- Modify: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [x] Add regression tests proving reply builders preserve inbound `causation_id`.
- [x] Update reply/error meta builders to reuse request `causation_id` when present.
- [x] Run focused tests:
  - `zig build test --summary all -Dtest-filter="causation id"`

## Task 4: Implement callable skill execution through `tool.execute`

**Files:**
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/executor.zig`
- Modify: `src/unseal/runtime/a2d_entry.zig`
- Modify: `src/unseal/runtime/tool_executor.zig`
- Test: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/executor.zig`

- [ ] Add failing tests for this route:
  - `capability.list` returns a callable skill with `invoke_name = "skill:<id>"`
  - `tool.execute` with that `tool_name` returns `tool.accepted`
  - the callable skill produces a terminal `tool.result`
- [ ] Keep direct tools unchanged: `tool_executor` should still own true tool dispatch.
- [ ] Add a business-layer fallback path in `DeviceRuntimeHost.executeTool(...)`:
  1. try real tool dispatch
  2. if no tool matches, resolve a callable skill by `invoke_name`
  3. run the skill through a runtime-mediated execution path
  4. emit `tool.result`
- [ ] Keep callable skills semantically distinct:
  - discovery remains `kind = skill`
  - execution still uses `tool.execute`
- [ ] Run focused tests:
  - `zig test src/unseal/runtime/device_host.zig --test-filter tool.execute`
  - `zig test src/unseal/runtime/executor.zig`
- [ ] Commit:

```bash
git add src/unseal/runtime/device_host.zig src/unseal/runtime/executor.zig src/unseal/runtime/a2d_entry.zig src/unseal/runtime/tool_executor.zig
git commit -m "feat(unseal): execute callable skills through a2d tool calls"
```

## Task 5: Implement explicit device capability discovery

**Files:**
- Create: `src/unseal/runtime/device_capabilities.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Test: `src/unseal/runtime/device_host.zig`

- [ ] Define a bounded device-capability inventory in `device_capabilities.zig`.
- [ ] Make `capability.list(include_device_caps=true)` append those descriptors.
- [ ] Make `capability.describe` resolve those descriptors by stable name.
- [ ] Keep device capabilities explicit; do not infer them from arbitrary tools or runtime internals.
- [ ] Run focused tests:
  - `zig test src/unseal/runtime/device_host.zig --test-filter capability`
- [ ] Commit:

```bash
git add src/unseal/runtime/device_capabilities.zig src/unseal/runtime/device_host.zig src/unseal/runtime/a2d_protocol.zig
git commit -m "feat(unseal): expose explicit a2d device capabilities"
```

## Task 6: Implement remaining A2D control and lifecycle gaps

**Files:**
- Modify: `src/unseal/runtime/a2d_protocol.zig`
- Modify: `src/unseal/runtime/device_host.zig`
- Modify: `src/unseal/runtime/reply_bridge.zig`
- Test: `src/unseal/runtime/device_host.zig`
- Test: `src/unseal/runtime/reply_bridge.zig`

- [x] Implement `task.cancel` handling as an explicit protocol path, even if the first version reports deterministic unsupported/not-cancellable results for runtimes that cannot cancel yet.
- [ ] Implement `tool.progress` and `tool.output` emission surfaces for long-running local capabilities that choose to use them.
- [x] Implement `tool.cancel` handling or an explicit protocol-level rejection path so it is not silently ignored.
- [x] Ensure every newly parsed control message is either:
  - handled
  - replied to with a protocol error
  - or rejected deterministically
- [x] Run focused tests:
  - `zig build test --summary all -Dtest-filter='context.request emits explicit error reply'`
  - `zig build test --summary all -Dtest-filter='task.progress emits explicit error reply'`
  - `zig build test --summary all -Dtest-filter='eventHandler context.request emits explicit protocol error instead of silent ignore'`
  - `zig build test --summary all -Dtest-filter='eventHandler unknown msgtype emits explicit protocol error instead of silent ignore'`
- [ ] Commit:

```bash
git add src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/device_host.zig src/unseal/runtime/reply_bridge.zig
git commit -m "feat(unseal): complete remaining a2d control surfaces"
```

## Task 7: Verify discovery -> invocation end-to-end and update protocol references

**Files:**
- Modify: `docs/superpowers/specs/2026-04-09-unseal-a2d-capability-completion-design.md`
- Modify: `/Users/Ruihan/go/src/unseal-agents/docs/a2d-protocol-spec.md`
- Test: `src/unseal/runtime/device_host.zig`
- Test: `src/tools/unseal_skill_discovery.zig`

- [ ] Add end-to-end tests covering:
  - direct tool discovery -> `tool.execute`
  - callable skill discovery -> `tool.execute`
  - discovery-only skill discovery -> `task.execute` routing expectation
- [ ] Add protocol-facing assertions that callable skill discovery emits:
  - `kind = "skill"`
  - `invoke_via = "tool.execute"`
  - `invoke_name = "skill:<skill-id>"` when no explicit name is provided
- [ ] Re-run the focused A2D/runtime suite plus repo build:
  - `zig build`
  - `zig test src/unseal/runtime/device_host.zig`
  - `zig test src/unseal/runtime/a2d_protocol.zig`
  - `zig test src/unseal/runtime/reply_bridge.zig`
  - `zig test src/tools/unseal_skill_discovery.zig`
- [ ] Update the local design doc and shared A2D protocol doc if the implementation refines any field semantics.
- [ ] Commit:

```bash
git add docs/superpowers/specs/2026-04-09-unseal-a2d-capability-completion-design.md /Users/Ruihan/go/src/unseal-agents/docs/a2d-protocol-spec.md src/unseal/runtime/device_host.zig src/unseal/runtime/a2d_protocol.zig src/unseal/runtime/reply_bridge.zig src/tools/unseal_skill_discovery.zig
git commit -m "docs(unseal): finalize a2d capability completion semantics"
```
