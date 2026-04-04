# Future CI Rules

Rules designed for mechanical enforcement but **not yet implemented**.
When CI is added to this project, these rules become mandatory lint/test gates.
Each rule references the golden principle or architecture constraint it enforces.

Status: Design only. Implement when CI pipeline exists.

---

## Rule 1: File Size Limit

**Trigger:** Any `.zig` source file under `src/channels/unseal*.zig` or
  `src/protocol/` exceeds 600 lines.
**Action:** CI FAIL with message: "File {path} is {n} lines. Split by responsibility.
  See docs/harness/architecture-constraints.md § File Size Guideline."
**Implementation hint:** `find src/channels src/protocol -name "*.zig" | xargs wc -l | awk '$1 > 600 {print}'`
**Enforces:** architecture-constraints.md § File Size Guideline

---

## Rule 2: Module Dependency Direction

**Trigger:** `src/protocol/*.zig` contains `@import("../channels/` or any
  `channels/unseal_approval.zig` / `channels/unseal_provider_queue.zig` imports
  `channels/unseal.zig`.
**Action:** CI FAIL with message: "Forbidden import detected. See
  docs/harness/architecture-constraints.md § Module Dependency Direction."
**Implementation hint:**
  `rg '@import.*channels/unseal\.zig' src/channels/unseal_approval.zig src/channels/unseal_provider_queue.zig`
  `rg '@import.*channels/' src/protocol/`
**Enforces:** architecture-constraints.md § Module Dependency Direction

---

## Rule 3: Privacy Invariant Static Check

**Trigger:** Any new call site in `src/channels/unseal.zig` calls
  `mc.sendToDevice` with a recipient that is not the result of `getPersonalDevices`
  or equivalent personal-device filter.
**Action:** CI FAIL with message: "Possible privacy invariant violation: result
  may be sent to cloud agent device. See docs/harness/golden-principles.md § 1."
**Implementation hint:** Structural test that scans for `sendToDevice` calls not
  preceded by a `getPersonalDevices` filter within the same function body.
**Enforces:** golden-principles.md § 1 Privacy Invariant

---

## Rule 4: Test Coverage for Public Functions

**Trigger:** A `.zig` file is modified that adds a `pub fn` without a corresponding
  `test` block anywhere in the project that calls it by name.
**Action:** CI WARN (not FAIL in v1, FAIL in v2) with message: "New public function
  {name} in {file} has no test. See docs/harness/golden-principles.md § 5."
**Implementation hint:** Custom Zig test coverage script or zig-coverage tool.
**Enforces:** golden-principles.md § 5 TDD Mandatory

---

## Rule 5: Security Invariant — Approval Gate

**Trigger:** Any code path in `src/channels/unseal.zig` dispatches a task to
  `dispatch_fn` without first calling `ApprovalTable.needsApproval()` when
  `approval_mode` is `first_task`.
**Action:** CI FAIL — this is a security regression.
**Implementation hint:** Structural integration test that sends a `task.execute`
  with `approval_mode: first_task` and asserts that execution does NOT proceed
  without a `io.unseal.d2d` authorized response event.
**Enforces:** architecture-constraints.md § Security Invariants

---

## Rule 6: Zig ArrayList API

**Trigger:** Any `.zig` file contains `.init(allocator)` on an ArrayList, or calls
  `.deinit()` / `.append()` without passing an allocator.
**Action:** CI FAIL with message: "ArrayList API violation. See
  openspec/project.md § Code Style and docs/harness/golden-principles.md § 6."
**Implementation hint:** `rg 'ArrayList.*\.init\(' src/` and
  `rg '\.deinit\(\)' src/` (no allocator argument = violation).
  Also flag `var list = std\.ArrayList` not followed by `: .empty`.
**Enforces:** golden-principles.md § 6 Zig ArrayList API
