## 1. Planning And Contract

- [x] 1.1 Confirm this change is additive to `refactor-unseal-product-layout`, not a replacement for it
- [x] 1.2 Confirm the phase-1 additive rule: no edits to existing `src/unseal/*.zig`
- [x] 1.3 Confirm the contract objects: `RuntimeSpec`, `ExecutionRequest`, `ExecutionPlanner`
- [x] 1.4 Confirm the first execution surface is `executeConversationTurn(...)`
- [x] 1.5 Run `openspec validate add-unseal-standalone-runtime --strict`
- [x] 1.6 Confirm phase-1 validation strategy: iterative `zig test src/unseal/runtime/root.zig`, then repo-wide sanity commands
- [x] 1.7 Confirm phase-1 does not introduce a hidden runtime registry, worker platform, or Matrix/channel rewiring

## 2. Standalone Runtime Types

- [x] 2.1 Add `src/unseal/runtime/root.zig`
- [x] 2.2 Add `src/unseal/runtime/runtime_spec.zig`
- [x] 2.3 Add `src/unseal/runtime/execution_request.zig`
- [x] 2.4 Add `src/unseal/runtime/execution_planner.zig`
- [x] 2.5 Define `RuntimeSpec` with behavior-defining fields only and explicit hash/equality helpers
- [x] 2.6 Define `ExecutionRequest` with canonical request facts only and side-effect-free validation
- [x] 2.7 Implement planner functions for runtime identity, session derivation, working-memory scope, reload/no-reload, memory freshness, sync-policy eligibility, and skill visibility
- [x] 2.8 Add focused planner tests for runtime identity, session derivation, and memory freshness rules
- [x] 2.9 Add planner tests for skill visibility and no-reload-on-skill-change behavior
- [x] 2.10 Add planner tests for cloud sync policy decisions on local-only vs structured-state entries
- [x] 2.11 Add planner tests proving callers cannot bypass planner-owned derived keys

## 3. Standalone Runtime Core

- [x] 3.1 Add `src/unseal/runtime/runtime.zig`
- [x] 3.2 Add `src/unseal/runtime/executor.zig`
- [x] 3.3 Implement a single-runtime stateful shell keyed to one `RuntimeSpec`
- [x] 3.4 Keep runtime lifetime explicit and avoid introducing a global runtime registry
- [x] 3.5 Implement the conversation-turn execution path
- [x] 3.6 Add runtime-isolation tests covering repeated turns, room continuity, and cross-runtime isolation
- [x] 3.7 Add executor integration tests covering one room turn, two turns on the same runtime, and distinct-runtime isolation
- [x] 3.8 Add a gateway-first execution adapter or test helper that proves the executor can be called without Matrix/channel parsing
- [x] 3.9 Implement delegated-task execution only if it cleanly reuses the same runtime path; otherwise encode explicit deferral

## 4. Compatibility Fixtures

- [x] 4.1 Add `src/unseal/runtime/compat_cases.zig`
- [x] 4.2 Encode golden cases for runtime identity changes
- [x] 4.3 Encode golden cases for session derivation
- [x] 4.4 Encode golden cases for memory freshness and sync-policy decisions
- [x] 4.5 Encode golden cases for skill discovery semantics
- [x] 4.6 Encode golden cases for room-history-vs-working-memory separation
- [x] 4.7 Encode golden cases for additive phase-1 boundary assumptions (old files untouched, gateway-first caller)
- [x] 4.8 Keep fixtures implementation-agnostic so they survive later runtime-internal refactors
- [x] 4.9 Ensure fixture names and expectations mirror the OpenSpec requirement language

## 5. Validation

- [x] 5.1 Run `zig test src/unseal/runtime/root.zig`
- [x] 5.2 Run `zig build test --summary all`
- [x] 5.3 Run `zig build -Doptimize=ReleaseSmall`
- [x] 5.4 Update docs if implementation changes any contract wording
- [x] 5.5 Re-run `openspec validate add-unseal-standalone-runtime --strict`
