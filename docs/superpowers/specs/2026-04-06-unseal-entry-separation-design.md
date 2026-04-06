# Unseal Entry Separation Design

**Last updated:** 2026-04-06
**Audience:** maintainers splitting `unseal` product logic from shared `nullclaw` runtime code
**Status:** draft design note

> Long-lived ownership, rebase, and forbidden-pattern guidance now lives in
> [docs/harness/unseal-runtime-boundary.md](/Users/Ruihan/go/src/nullclaw/docs/harness/unseal-runtime-boundary.md).
> Treat this document as historical design context plus migration intent, not as
> the primary day-to-day maintenance guide.

---

## 1. Goal

Separate `unseal` product-specific entry logic from shared `nullclaw` runtime logic so:

- `nullclaw` remains the reusable execution kernel
- `unseal` can evolve independently with less merge pressure
- upstream syncs do not repeatedly conflict in shared bootstrap and runtime entry files

This document is about **code ownership and file boundaries**, not final protocol design.

---

## 2. Current Problem

Today, `unseal` behavior is spread across files that also define shared runtime startup and execution behavior, including:

- [src/main.zig](/Users/Ruihan/go/src/nullclaw/src/main.zig)
- [src/daemon.zig](/Users/Ruihan/go/src/nullclaw/src/daemon.zig)
- [src/channel_loop.zig](/Users/Ruihan/go/src/nullclaw/src/channel_loop.zig)
- [src/session.zig](/Users/Ruihan/go/src/nullclaw/src/session.zig)

This creates three problems:

1. `unseal` entry behavior is coupled to generic runtime startup.
2. upstream runtime changes and `unseal` product changes land in the same files.
3. future worker/runtime orchestration risks deepening the coupling if added directly to shared core paths.

The result is avoidable conflict and unclear ownership.

---

## 3. Separation Principle

The separation rule should be:

- `nullclaw` owns execution.
- `unseal` owns cloud/bootstrap/transport adaptation.

In practice:

- `nullclaw` continues to own:
  - agent loop
  - session manager
  - provider execution
  - tools
  - memory
  - generic runtime composition
- `unseal` owns:
  - login and token refresh
  - device verification
  - Matrix transport
  - cloud-managed agent configuration retrieval
  - conversion from cloud context to local execution context
  - worker dispatch above the runtime kernel

The long-term architecture should treat `unseal` as an outer product layer, not as a second runtime implementation.

---

## 4. Target Code Boundary

The preferred boundary is:

```text
unseal entry / transport / cloud config
    -> resolved execution context
    -> nullclaw embedded runtime
    -> session manager
    -> agent loop
```

This means the runtime core should consume a stable execution-oriented context and should not care whether it came from:

- local config
- cloud config
- future device-to-device execution

The code boundary should therefore be built around an adapter seam, not around `unseal` conditionals in shared runtime files.

---

## 5. File Ownership Model

### 5.1 Shared Runtime Files

These files should remain generic and should stop accumulating `unseal`-specific control-plane logic:

- [src/agent/root.zig](/Users/Ruihan/go/src/nullclaw/src/agent/root.zig)
- [src/session.zig](/Users/Ruihan/go/src/nullclaw/src/session.zig)
- [src/tools/root.zig](/Users/Ruihan/go/src/nullclaw/src/tools/root.zig)
- [src/memory/root.zig](/Users/Ruihan/go/src/nullclaw/src/memory/root.zig)
- [src/providers/root.zig](/Users/Ruihan/go/src/nullclaw/src/providers/root.zig)

Expected rule:

- only generic runtime behavior belongs here
- no Matrix protocol knowledge
- no cloud-config interpretation
- no `unseal`-only worker semantics

### 5.2 Unseal Integration Files

These files are valid places for active `unseal` behavior:

- [src/channels/unseal.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal.zig)
- [src/channels/unseal_setup.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_setup.zig)
- [src/channels/unseal_approval.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_approval.zig)
- [src/channels/unseal_provider_queue.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_provider_queue.zig)
- [src/channels/unseal_verification.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_verification.zig)
- [src/protocol/*](/Users/Ruihan/go/src/nullclaw/src/protocol)
- [src/matrix/*](/Users/Ruihan/go/src/nullclaw/src/matrix)

Expected rule:

- transport concerns live here
- cloud/device protocol concerns live here
- execution requests should be normalized here before crossing into runtime code

### 5.3 New Unseal Runtime Adapter Layer

To reduce churn in shared core files, introduce a dedicated `unseal` adapter layer under a new directory rather than extending generic runtime files.

Recommended new area:

- `src/unseal/`

Recommended responsibilities:

- execution-context types
- embedded runtime wrapper
- runtime registry
- worker dispatcher
- task envelope types
- cloud-context mapping helpers

This layer should depend on the generic runtime kernel, but the kernel should not depend on it.

---

## 6. Preferred New Module Layout

Recommended new files:

- `src/unseal/root.zig`
  - re-exports unseal-specific runtime adapter modules
- `src/unseal/execution_context.zig`
  - defines resolved execution context types
- `src/unseal/task_envelope.zig`
  - defines the normalized worker task shape
- `src/unseal/runtime_adapter.zig`
  - creates an embedded `nullclaw` runtime from resolved context
- `src/unseal/runtime_registry.zig`
  - manages multiple runtime instances inside one host process
- `src/unseal/worker_dispatcher.zig`
  - routes incoming tasks to workers and runtime instances
- `src/unseal/entry.zig`
  - product-specific startup flow for `unseal`

This keeps new product logic out of:

- [src/main.zig](/Users/Ruihan/go/src/nullclaw/src/main.zig)
- [src/daemon.zig](/Users/Ruihan/go/src/nullclaw/src/daemon.zig)
- [src/channel_loop.zig](/Users/Ruihan/go/src/nullclaw/src/channel_loop.zig)

except for temporary bridge code during migration.

---

## 7. Entry Separation Strategy

### 7.1 Current State

The current `unseal` binary path is implemented in [src/main.zig](/Users/Ruihan/go/src/nullclaw/src/main.zig), and that creates unnecessary coupling with shared startup behavior.

### 7.2 Preferred Future State

Move toward separate compiled entrypoints:

- generic `nullclaw` host entry
- dedicated `unseal` entry

The dedicated `unseal` entry should:

1. perform authentication and verification
2. establish Matrix/control-plane connectivity
3. receive cloud-managed agent configuration
4. convert cloud configuration into a resolved execution context
5. dispatch execution to the embedded runtime adapter

### 7.3 Transitional Rule

Until the dedicated entrypoint lands:

- keep `src/main.zig` changes narrow
- move new `unseal` behavior into dedicated modules
- keep shared startup code stable

Do not use `src/main.zig` as the long-term home of worker/runtime orchestration.

---

## 8. Runtime Adapter Contract

The new unseal-facing runtime seam should be an adapter over the existing runtime kernel, not a rewrite.

The adapter should:

- build a runtime instance from resolved context
- create provider, memory, tools, and session manager using existing runtime code
- expose explicit execution entrypoints for different execution surfaces

Suggested execution surfaces:

1. room dialogue
   - human or room-thread conversation
   - backed by session manager and agent loop

2. delegated agent task
   - another agent asks the local device to execute a task
   - still backed by session manager and agent loop

3. direct remote execution
   - structured execution without re-planning through a fresh agent turn
   - not forced through the natural-language conversation path

4. remote capability call
   - structured capability invocation
   - separate from normal room conversation

This preserves a single runtime kernel while allowing product-specific surfaces above it.

---

## 9. Short-Term Low-Conflict Migration Plan

### Phase 1: Define the new seam

Add only new modules:

- `src/unseal/execution_context.zig`
- `src/unseal/runtime_adapter.zig`
- `src/unseal/task_envelope.zig`

No core-runtime refactor yet.

### Phase 2: Introduce worker dispatch outside shared core

Add:

- `src/unseal/runtime_registry.zig`
- `src/unseal/worker_dispatcher.zig`

Route `unseal` tasks through these modules without changing `Agent.turn()` or `SessionManager` semantics.

### Phase 3: Move entry-specific behavior out of shared startup

Extract `unseal` startup/bootstrap flow from [src/main.zig](/Users/Ruihan/go/src/nullclaw/src/main.zig) into:

- `src/unseal/entry.zig`

Keep a narrow compatibility shim in the old entry path only if still needed.

### Phase 4: Reduce bridge code in shared files

After the new entry and adapter path are stable:

- remove temporary bridge logic from shared startup paths
- restore shared files to generic runtime ownership

---

## 10. Rules For Future Changes

When adding new `unseal` work:

- prefer new files under `src/unseal/` or existing `src/channels/unseal*.zig`
- do not add Matrix protocol handling to generic runtime modules
- do not add cloud-config parsing logic to `Agent`, `SessionManager`, or generic provider code
- do not add long-lived `unseal` worker semantics to [src/channel_loop.zig](/Users/Ruihan/go/src/nullclaw/src/channel_loop.zig) unless it is clearly temporary bridge code

When changing shared runtime files:

- require a generic justification
- ensure the change helps both `nullclaw` and `unseal`, not just one product path

---

## 11. Rebase And Conflict-Control Baseline

Code separation only reduces conflicts if the project explicitly defines which
files should converge back toward upstream `nullclaw` shape and which files are
allowed to keep diverging for `unseal`.

### 11.1 Restore Target

The restore target should be:

- shared runtime entry and orchestration files return as close as practical to
  upstream `nullclaw` ownership and structure
- `unseal`-specific behavior moves into dedicated `unseal` integration files and
  new `src/unseal/` modules

This does **not** mean blindly reverting all local changes. It means defining a
maintenance rule:

- if a behavior is runtime-generic, keep it in shared files
- if a behavior exists only to support `unseal`, move it out of shared files

### 11.2 Files That Should Trend Back Toward Upstream

These files should be treated as **rebase-sensitive** and should converge back
toward upstream shape over time:

- [src/main.zig](/Users/Ruihan/go/src/nullclaw/src/main.zig)
- [src/daemon.zig](/Users/Ruihan/go/src/nullclaw/src/daemon.zig)
- [src/channel_loop.zig](/Users/Ruihan/go/src/nullclaw/src/channel_loop.zig)
- [src/channel_manager.zig](/Users/Ruihan/go/src/nullclaw/src/channel_manager.zig)
- [src/config.zig](/Users/Ruihan/go/src/nullclaw/src/config.zig)
- [src/config_types.zig](/Users/Ruihan/go/src/nullclaw/src/config_types.zig)
- [src/session.zig](/Users/Ruihan/go/src/nullclaw/src/session.zig)

Rule:

- avoid long-lived `unseal` ownership here
- keep diffs narrow and temporary
- if a new `unseal` feature touches these files, treat it as bridge code that
  should later migrate into dedicated modules

### 11.3 Files That May Remain Unseal-Owned

These areas can keep diverging with much lower rebase risk:

- [src/channels/unseal.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal.zig)
- [src/channels/unseal_setup.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_setup.zig)
- [src/channels/unseal_approval.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_approval.zig)
- [src/channels/unseal_provider_queue.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_provider_queue.zig)
- [src/channels/unseal_verification.zig](/Users/Ruihan/go/src/nullclaw/src/channels/unseal_verification.zig)
- [src/protocol/*](/Users/Ruihan/go/src/nullclaw/src/protocol)
- [src/matrix/*](/Users/Ruihan/go/src/nullclaw/src/matrix)
- new `src/unseal/*`
- `docs/unseal/*`
- `docs/superpowers/specs/*` for unseal design specs

Rule:

- `unseal` product evolution should be concentrated here
- these files are the preferred place for long-lived divergence from upstream

### 11.4 Rebase Policy

To make future `pull` and rebase work predictable, maintainers should adopt an
explicit policy:

1. treat the current upstream `nullclaw` versions of the shared files above as
   the structural baseline to converge toward
2. move `unseal`-only behavior out before adding more features in those files
3. avoid stacking new `unseal` changes on top of already-diverged shared entry
   files unless absolutely necessary
4. when a shared-file diff is unavoidable, document:
   - why the change cannot live in `src/unseal/`
   - whether it is intended to be temporary bridge code
   - what later extraction should remove it

### 11.5 Practical Working Rule

Before implementing a new `unseal` feature, ask:

- if upstream changes this file tomorrow, will we want to keep our local shape?

If the answer is "no", the change does not belong in a shared entry/runtime
file.

If the answer is "yes, because this is truly generic runtime behavior", then the
change can remain in shared code.

This rule is the real mechanism that reduces merge conflicts. The separation is
not just about creating a new directory; it is about enforcing a restore target
for shared ownership.

---

## 12. Expected Benefits

If this split is followed, the project gains:

- lower merge-conflict frequency with upstream runtime work
- clearer ownership boundaries
- easier introduction of worker-dispatched runtime instances
- better support for future device-network execution surfaces
- preservation of `nullclaw` as the reusable execution kernel

---

## 13. Working Recommendation

The recommended path is:

1. keep `nullclaw` as the runtime kernel
2. introduce a dedicated `src/unseal/` adapter layer
3. move `unseal` entry/bootstrap behavior toward a dedicated entrypoint
4. avoid broad edits to shared startup/runtime files during active parallel work

This is the lowest-conflict path that still supports future `unseal` worker and multi-runtime work.
