## 1. Capability Routing Metadata

- [ ] 1.1 Extend A2D capability descriptors with `invoke_via` and `invoke_name`
- [ ] 1.2 Update capability list/describe serialization to emit routing data
- [ ] 1.3 Make direct tools emit stable `invoke_name = <tool-name>`
- [ ] 1.4 Add validation coverage for routable tool and skill descriptors

## 2. V1 Task Reply Completion

- [ ] 2.1 Upgrade `task.progress` to the v1 A2D envelope
- [ ] 2.2 Upgrade `task.result` to the v1 A2D envelope
- [ ] 2.3 Update local A2D reply tooling to emit the upgraded task replies
- [ ] 2.4 Preserve the logical inbound `agent_id` across emitted `task.*` replies
- [ ] 2.5 Generate unique reply envelope ids for repeated `task.progress` events
- [ ] 2.6 Add validation coverage for v1 task reply serialization and correlation

## 3. Callable Skill Discovery

- [ ] 3.1 Define a minimal callable-skill metadata model for cloud and local
      skills
- [ ] 3.2 Parse callable metadata from cloud skill records
- [ ] 3.3 Expose callable metadata for local skills from `SKILL.toml`,
      `skill.json`, or `SKILL.md` frontmatter
- [ ] 3.4 Default direct-callable skills without an explicit invocation name
      to `skill:<skill-id>`
- [ ] 3.5 Convert callable and discovery-only skills into correct capability
      descriptors
- [ ] 3.6 Add validation coverage for callable-skill discovery

## 4. Callable Skill Execution

- [ ] 4.1 Add runtime business logic to resolve callable skills by
      `invoke_name`
- [ ] 4.2 Route `tool.execute` through direct tool lookup first and callable
      skill lookup second
- [ ] 4.3 Emit `tool.accepted` and terminal `tool.result` for callable skill
      execution
- [ ] 4.4 Add validation coverage for discovery -> `tool.execute` -> result
      flow on callable skills

## 5. Device Capability Inventory

- [ ] 5.1 Define an explicit device capability inventory
- [ ] 5.2 Make `include_device_caps = true` return that inventory
- [ ] 5.3 Make `capability.describe` resolve device capabilities by stable name
- [ ] 5.4 Add validation coverage for device capability discovery

## 6. Remaining Control And Lifecycle Gaps

- [ ] 6.1 Implement or deterministically reject `task.cancel`
- [ ] 6.2 Implement `tool.progress` for long-running direct capability paths
- [ ] 6.3 Implement `tool.output` for optional streamed tool output
- [ ] 6.4 Implement or deterministically reject `tool.cancel`
- [ ] 6.5 Add validation coverage so declared A2D surfaces are not silently
      ignored

## 7. Validation And Documentation

- [ ] 7.1 Reconcile local design/plan docs with the OpenSpec change
- [ ] 7.2 Run `openspec validate update-unseal-a2d-capability-completion --strict`
- [ ] 7.3 Reconcile the shared A2D protocol narrative with callable-skill
      discovery and invocation routing
- [ ] 7.4 Record any deferred follow-up surfaces explicitly instead of leaving
      them implicit
