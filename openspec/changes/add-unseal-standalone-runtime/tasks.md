## 1. Planning And Contract

- [ ] 1.1 Confirm this change is additive to `refactor-unseal-product-layout`, not a replacement for it
- [ ] 1.2 Confirm the phase-1 additive rule: no edits to existing `src/unseal/*.zig`
- [ ] 1.3 Confirm the contract objects: `RuntimeSpec`, `ExecutionRequest`, `ExecutionPlanner`
- [ ] 1.4 Confirm the first execution surface is `executeConversationTurn(...)`
- [ ] 1.5 Run `openspec validate add-unseal-standalone-runtime --strict`
- [ ] 1.6 Confirm phase-1 validation strategy: iterative `zig test src/unseal/runtime/root.zig`, then repo-wide sanity commands
- [ ] 1.7 Confirm phase-1 does not introduce a hidden runtime registry, worker platform, or Matrix/channel rewiring

## 2. Standalone Runtime Types

- [ ] 2.1 Add `src/unseal/runtime/root.zig`
- [ ] 2.2 Add `src/unseal/runtime/runtime_spec.zig`
- [ ] 2.3 Add `src/unseal/runtime/execution_request.zig`
- [ ] 2.4 Add `src/unseal/runtime/execution_planner.zig`
- [ ] 2.5 Define `RuntimeSpec` with behavior-defining fields only and explicit hash/equality helpers
- [ ] 2.6 Define `ExecutionRequest` with canonical request facts only and side-effect-free validation
- [ ] 2.7 Implement planner functions for runtime identity, session derivation, working-memory scope, reload/no-reload, memory freshness, sync-policy eligibility, and skill visibility
- [ ] 2.8 Add focused planner tests for runtime identity, session derivation, and memory freshness rules
- [ ] 2.9 Add planner tests for skill visibility and no-reload-on-skill-change behavior
- [ ] 2.10 Add planner tests for cloud sync policy decisions on local-only vs structured-state entries
- [ ] 2.11 Add planner tests proving callers cannot bypass planner-owned derived keys

## 3. Standalone Runtime Core

- [ ] 3.1 Add `src/unseal/runtime/runtime.zig`
- [ ] 3.2 Add `src/unseal/runtime/executor.zig`
- [ ] 3.3 Implement a single-runtime stateful shell keyed to one `RuntimeSpec`
- [ ] 3.4 Keep runtime lifetime explicit and avoid introducing a global runtime registry
- [ ] 3.5 Implement the conversation-turn execution path
- [ ] 3.6 Add runtime-isolation tests covering repeated turns, room continuity, and cross-runtime isolation
- [ ] 3.7 Add executor integration tests covering one room turn, two turns on the same runtime, and distinct-runtime isolation
- [ ] 3.8 Add a gateway-first execution adapter or test helper that proves the executor can be called without Matrix/channel parsing
- [ ] 3.9 Implement delegated-task execution only if it cleanly reuses the same runtime path; otherwise encode explicit deferral

## 4. Compatibility Fixtures

- [ ] 4.1 Add `src/unseal/runtime/compat_cases.zig`
- [ ] 4.2 Encode golden cases for runtime identity changes
- [ ] 4.3 Encode golden cases for session derivation
- [ ] 4.4 Encode golden cases for memory freshness and sync-policy decisions
- [ ] 4.5 Encode golden cases for skill discovery semantics
- [ ] 4.6 Encode golden cases for room-history-vs-working-memory separation
- [ ] 4.7 Encode golden cases for additive phase-1 boundary assumptions (old files untouched, gateway-first caller)
- [ ] 4.8 Keep fixtures implementation-agnostic so they survive later runtime-internal refactors
- [ ] 4.9 Ensure fixture names and expectations mirror the OpenSpec requirement language

## 5. Validation

- [ ] 5.1 Run `zig test src/unseal/runtime/root.zig`
- [ ] 5.2 Run `zig build test --summary all`
- [ ] 5.3 Run `zig build -Doptimize=ReleaseSmall`
- [ ] 5.4 Update docs if implementation changes any contract wording
- [ ] 5.5 Re-run `openspec validate add-unseal-standalone-runtime --strict`
