## 1. Protocol-Blocking Wire Shape Fixes

- [x] 1.1 Upgrade `task.result` from legacy `{ message, error }` payloads to strict
      v1 envelope + `{ output_text, structured_output, error_code, error_message }`
- [x] 1.2 Upgrade `task.progress` from legacy `{ status, progress.percent }`
      payloads to strict v1 envelope + `{ state, percent, message }`
- [x] 1.3 Make `task.accepted` emit required `state = "accepted"`
- [x] 1.4 Make `tool.accepted` emit required `state = "accepted"`
- [x] 1.5 Make `capability.describe.result` return the descriptor directly in
      `content`, not `content.capability`
- [x] 1.6 Add strict wire-shape regression coverage for all five replies

## 2. Capability Routing Metadata

- [x] 2.1 Extend A2D capability descriptors with `invoke_via` and `invoke_name`
- [x] 2.2 Extend skill descriptors with `skill_id`, `manifest_version`, and
      `files_manifest_version` when available
- [x] 2.3 Update capability list/describe serialization to emit routing data
- [x] 2.4 Make direct tools emit stable `invoke_name = <tool-name>`
- [x] 2.5 Add validation coverage for routable tool and skill descriptors

## 3. Reply Correlation And Idempotency

- [x] 3.1 Preserve inbound `causation_id` on emitted replies instead of rewriting
      it to request id
- [x] 3.2 Preserve the logical inbound `agent_id` across emitted `task.*` replies
- [x] 3.3 Generate unique reply envelope ids for repeated `task.progress` events
      while keeping `reply_to` stable
- [ ] 3.4 Add payload conflict detection for duplicate request ids
- [ ] 3.5 Emit `error.idempotency_conflict` when the same request id is replayed
      with different payload
- [ ] 3.6 Add validation coverage for correlation and conflict handling

## 4. Task Request Shape Completion

- [ ] 4.1 Extend `task.execute` parsing to support protocol `delegation`
- [ ] 4.2 Extend `task.execute` parsing to support protocol `room_context`
- [ ] 4.3 Keep `d2d_payload` compatibility as a legacy shim instead of the
      canonical request surface
- [ ] 4.4 Add validation coverage for normalized `task.execute` request shapes

## 5. Callable Skill Discovery

- [ ] 5.1 Define a minimal callable-skill metadata model for cloud and local
      skills
- [ ] 5.2 Parse callable metadata from cloud skill records
- [ ] 5.3 Expose callable metadata for local skills from `SKILL.toml`,
      `skill.json`, or `SKILL.md` frontmatter
- [ ] 5.4 Default direct-callable skills without an explicit invocation name to
      `skill:<skill-id>`
- [ ] 5.5 Convert callable and discovery-only skills into correct capability
      descriptors
- [ ] 5.6 Add validation coverage for callable-skill discovery

## 6. Callable Skill Execution

- [ ] 6.1 Add runtime business logic to resolve callable skills by
      `invoke_name`
- [ ] 6.2 Route `tool.execute` through direct tool lookup first and callable
      skill lookup second
- [ ] 6.3 Emit `tool.accepted` and terminal `tool.result` for callable skill
      execution
- [ ] 6.4 Add validation coverage for discovery -> `tool.execute` -> result
      flow on callable skills

## 7. Device Capability Inventory

- [ ] 7.1 Define an explicit device-capability inventory
- [ ] 7.2 Make `include_device_caps = true` return that inventory
- [ ] 7.3 Make `capability.describe` resolve device capabilities by stable name
- [ ] 7.4 Add validation coverage for device capability discovery

## 8. Remaining Control And Lifecycle Gaps

- [x] 8.1 Implement or deterministically reject `task.cancel`
- [ ] 8.2 Implement `tool.progress` for long-running direct capability paths
- [ ] 8.3 Implement `tool.output` for optional streamed tool output
- [x] 8.4 Implement or deterministically reject `tool.cancel`
- [x] 8.5 Add validation coverage so declared A2D surfaces are not silently
      ignored

## 9. Full Skill Resource Responder

- [ ] 9.1 Implement `skill.catalog`
- [ ] 9.2 Implement `skill.entries`
- [ ] 9.3 Implement `skill.entry.stat`
- [ ] 9.4 Implement `skill.entry.read`
- [ ] 9.5 Keep `capability.*` and `skill.*` metadata coherent across:
      - `invoke_via`
      - `invoke_name`
      - `manifest_version`
      - `files_manifest_version`
- [ ] 9.6 Add validation coverage for resource enumeration and file reads

## 10. Path And Permission Boundaries

- [ ] 10.1 Reject `..` path traversal in all `skill.*` entry requests
- [ ] 10.2 Reject absolute paths in all `skill.*` entry requests
- [ ] 10.3 Reject reads outside the selected skill root
- [ ] 10.4 Reject entry paths outside declared allowed roots
- [ ] 10.5 Return explicit protocol errors for every boundary violation
- [ ] 10.6 Add validation coverage for all boundary rejections

## 11. Validation And Documentation

- [ ] 11.1 Reconcile local design/plan docs with the OpenSpec change
- [ ] 11.2 Run `openspec validate update-unseal-a2d-capability-completion --strict`
- [ ] 11.3 Reconcile the shared A2D protocol narrative with callable-skill
      discovery and invocation routing
- [ ] 11.4 Record any deferred follow-up surfaces explicitly instead of leaving
      them implicit
- [ ] 11.5 Run dual-end A2D e2e covering:
      - task.execute -> accepted/result
      - tool.execute -> tool.result
      - skill.catalog
      - skill.entries
      - skill.entry.stat
      - skill.entry.read
      - replay without duplicate side effects
      - explicit failures for invalid paths

## 12. Unified Acceptance Gate

- [ ] 12.1 `context.request -> context.assign` end-to-end passes
- [ ] 12.2 `capability.list` end-to-end passes
- [ ] 12.3 `capability.describe` end-to-end passes
- [ ] 12.4 `tool.execute -> tool.accepted -> tool.progress -> tool.output -> tool.result` end-to-end passes
- [ ] 12.5 `task.execute -> task.accepted -> task.progress -> task.result` end-to-end passes
- [ ] 12.6 `task.cancel` end-to-end passes
- [ ] 12.7 `tool.cancel` end-to-end passes
- [ ] 12.8 duplicate same payload replay passes
- [ ] 12.9 duplicate conflicting payload returns `error.idempotency_conflict`
- [ ] 12.10 `skill.catalog` end-to-end passes
- [ ] 12.11 `skill.entries` end-to-end passes
- [ ] 12.12 `skill.entry.stat` end-to-end passes
- [ ] 12.13 `skill.entry.read` end-to-end passes
- [ ] 12.14 direct-callable skill discover/describe/execute/result end-to-end passes
- [ ] 12.15 all normal-path control messages use encrypted transport
- [ ] 12.16 every A2D message emitted by `nullclaw` is parseable by `unseal-agents`
- [ ] 12.17 every A2D message emitted by `unseal-agents` is parseable and handleable by `nullclaw`

## 13. Incident Definition

- [ ] 13.1 Any unchecked item in Section 12 is treated as a major incident
- [ ] 13.2 Failure of the unified acceptance gate is treated as a major incident
- [ ] 13.3 Scope may not be reduced: no item deletion, no downgrade, no “follow-up later”, no unilateral narrowing
