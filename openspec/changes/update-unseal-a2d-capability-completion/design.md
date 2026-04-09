## Context

`unseal` now has the main ingredients of an A2D-compatible device runtime:

- lease provisioning through `context.request` / `context.assign`
- direct tool execution through `tool.execute`
- capability discovery through `capability.list` / `capability.describe`
- cloud and local skill visibility
- task execution through the local runtime

The remaining problem is not transport viability. The remaining problem is
discovery-to-execution continuity.

The current code can tell the cloud that some capabilities exist, but it still
cannot describe routing completely enough for the cloud to invoke every
supported capability correctly.

## Goals

- Make A2D capability discovery sufficient for cloud-side routing
- Preserve the semantic distinction between tools and skills
- Allow callable skills to be invoked through `tool.execute`
- Bring task replies onto the same v1 envelope model already used by
  `tool.*`, `capability.*`, and `error`
- Close the declared-but-unhandled A2D control/lifecycle paths

## Non-Goals

- No new `skill.execute` message family
- No requirement that every skill be callable
- No Matrix transport/session redesign
- No protocol-visible exposure of local subagents

## Decisions

### Decision: Capability Routing Is Explicit

Capability descriptors must include:

- `invoke_via`
- `invoke_name`

This avoids guessing from display names or from `kind` alone.

Routing semantics become:

- `kind = "tool"`, `direct_callable = true`, `invoke_via = "tool.execute"`
  - direct tool invocation
- `kind = "skill"`, `direct_callable = true`, `invoke_via = "tool.execute"`
  - direct-callable skill invocation
- `kind = "skill"`, `requires_agent = true`, `invoke_via = "task.execute"`
  - discovery-only skill that must be used through the local agent runtime

### Decision: Callable Skills Keep `kind = "skill"`

Callable skills must not be flattened into tools.

The cloud should still see:

- `kind = "skill"`

But the capability descriptor should also say that the invocation route is
`tool.execute`.

This preserves protocol clarity without expanding the protocol family.

### Decision: Callable Skill Names Are Stable And Collision-Safe

When a skill is callable through `tool.execute`, its executable identifier must
be stable and namespaced. The recommended form is:

- `skill:<skill-id>`

This avoids collisions with ordinary tools such as `shell` or `delegate`.

If callable metadata does not provide an explicit invocation name, the runtime
must synthesize this default form rather than leaving the callable route
undefined.

### Decision: Callable Skill Metadata Is Normalized From Source-Specific Inputs

Cloud and local skill catalogs do not expose identical raw metadata today, so
the runtime must normalize them into one routing model before discovery or
execution.

The normalized callable-skill view must answer:

- whether the skill is direct-callable
- whether the skill still requires the local agent runtime
- which stable `invoke_name` should be used

Metadata sources are:

- local skills: `SKILL.toml`, `skill.json`, or `SKILL.md` frontmatter
- cloud skills: structured metadata attached to the skill record payload

If direct-callable metadata is absent, the safe default remains
discovery-only routing through `task.execute`.

### Decision: Callable Skill Execution Is A Runtime-Mediated Boundary

Skills are not native `Tool` vtable implementations today. They are higher
level instruction surfaces.

Therefore callable skill execution should be implemented in runtime business
logic rather than by pretending a skill is a first-class low-level tool.

The execution path is:

1. resolve callable skill metadata from `invoke_name`
2. load the skill metadata or source required for execution
3. synthesize a constrained local runtime turn for that skill
4. emit `tool.accepted` and terminal `tool.result`

### Decision: Task Replies Must Use The V1 Envelope

The reply model is inconsistent if:

- `tool.*`, `capability.*`, and `error` use v1 metadata
- but `task.progress` and `task.result` remain legacy flat payloads

This change moves task replies onto the same v1 envelope model.

Task replies must also preserve the logical cloud `agent_id` from the inbound
request and generate a unique reply envelope `id` for each emitted
`task.progress` or `task.result` event. Correlation belongs in `reply_to` and
`causation_id`, not in reused reply ids.

### Decision: Device Capabilities Use An Explicit Inventory

`include_device_caps` must not be an inert flag.

The runtime should expose a bounded, explicit device-capability inventory
rather than reflecting arbitrary internal state.

## Risks / Trade-offs

- Callable skill execution introduces a second dispatch path beneath
  `tool.execute`, so the runtime must keep direct tool lookup and callable
  skill lookup clearly separated
- Cloud/local skill metadata may not yet encode callable routing consistently,
  so normalization must default to discovery-only unless callable metadata is
  explicit
- Task cancellation may initially require a deterministic rejection or a best-
  effort path before full runtime cancellation support exists
- Reply correlation bugs become more visible once task replies move onto v1
  metadata, so tests must assert both logical `agent_id` preservation and
  unique per-event reply ids

## Migration Plan

1. Standardize callable skill routing in the shared A2D protocol
2. Normalize cloud and local callable-skill metadata into one routing model
3. Add capability routing metadata to `nullclaw`
4. Upgrade task replies to v1 envelopes with logical `agent_id` preservation
   and unique per-event ids
5. Add callable skill runtime-mediated execution behind `tool.execute`
6. Implement explicit device capability inventory
7. Implement or deterministically reject the remaining declared lifecycle
   surfaces

## Open Questions

- Which concrete device-local capabilities should be included in the first
  explicit `include_device_caps` inventory
- Whether callable skill metadata should be exposed uniformly in the enhanced
  `unseal_skill_discovery` payload or remain a capability-only contract
