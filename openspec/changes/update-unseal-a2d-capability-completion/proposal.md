# Change: Complete Unseal A2D Capability Routing And Execution

## Why

`unseal` already has a working A2D runtime path, but its capability surface is
still incomplete relative to the current cross-project A2D protocol.

The biggest remaining gaps are:

- capability discovery does not yet expose explicit routing metadata
- skills are discoverable but cannot yet be invoked through `tool.execute`
- `task.progress` and `task.result` still use legacy flat replies instead of
  the v1 A2D envelope
- several declared A2D control and lifecycle messages are parsed but not
  handled
- `include_device_caps` is accepted but does not yet return a real device
  capability inventory

Without closing these gaps, cloud agents cannot reliably discover what a device
can do and then route execution correctly between direct tools, callable
skills, and task-based agent execution.

## What Changes

- Extend A2D capability descriptors with explicit routing metadata:
  - `invoke_via`
  - `invoke_name`
- Allow skills to remain semantically `kind = "skill"` while still being
  remotely callable through `tool.execute` when the runtime exposes a stable
  callable skill boundary
- Upgrade `task.progress` and `task.result` to the v1 A2D envelope
- Implement explicit device capability discovery for
  `include_device_caps = true`
- Finish the missing A2D control/lifecycle surfaces so declared protocol
  messages are handled or rejected deterministically instead of being silently
  ignored

## Impact

- Affected specs: `unseal-runtime`
- Affected code:
  - `src/unseal/runtime/**`
  - `src/tools/**`
  - `src/skills.zig`
- Related docs:
  - `docs/superpowers/specs/2026-04-09-unseal-a2d-capability-completion-design.md`
  - `docs/superpowers/plans/2026-04-09-unseal-a2d-capability-completion.md`
  - `/Users/Ruihan/go/src/unseal-agents/docs/a2d-protocol-spec.md`

## Non-Goals

- This change does not introduce a new `skill.execute` protocol family
- This change does not require every discovered skill to become callable
- This change does not redesign Matrix transport, Olm, or Megolm session logic
- This change does not expose local chain-of-thought or verbose task
  transcripts to the cloud
