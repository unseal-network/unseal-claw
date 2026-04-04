# Architecture Constraints

Quick-reference invariants for the nullclaw system. Every constraint listed here
is elaborated with rationale in the relevant source files. When in doubt, read the
source first.

---

## Threading Model (single channel loop thread)

nullclaw uses a single `channel_loop.zig` goroutine-style loop rather than the
N+2 thread model of unseal-unit. All channel state is owned by this loop.

| Owner | Owns | Must NOT |
|-------|------|----------|
| `channel_loop` (main thread) | `UnsealChannel`, `ApprovalTable`, `ProviderConfigQueue`, `OlmAccount`, `SessionCache` | Access these from any other thread without holding the channel's mutex |
| `UnsealChannel` | Credentials, MatrixClient, Olm state | Expose `approval_table` or `provider_queue` fields directly to callers — use named methods |

Cross-thread data: `ProviderConfigQueue` and `ApprovalTable` are mutex-protected
for safe access from the main loop and any callers. All other channel state is
single-threaded.

---

## Module Dependency Direction

Allowed import graph — arrows mean "may import":

```
config_types.zig
    ↑
protocol/a2d.zig        protocol/d2d.zig        protocol/virtual_room.zig
    ↑                       ↑
    └───────── channels/unseal.zig ─────────────┘
                    ↑           ↑
          channels/unseal_approval.zig
          channels/unseal_provider_queue.zig
          channels/unseal_setup.zig
                    ↑
             channels/root.zig  (Channel VTable definition)
                    ↑
             channel_loop.zig
                    ↑
               main.zig  (composition root)
```

**Forbidden imports:**
- `protocol/*.zig` MUST NOT import any `channels/*.zig`
- `channels/unseal_approval.zig` MUST NOT import `channels/unseal.zig`
- `channels/unseal_provider_queue.zig` MUST NOT import `channels/unseal.zig`
- `main.zig` may import everything (it is the composition root)

---

## Security Invariants

1. **Cross-signing mandatory at startup** — unit refuses to start if cross-signing is
   not complete. (MSC4153, required April 2026). See `docs/unseal/mas-setup.md`.

2. **Approval required for shell/fs_write** — tasks that invoke destructive tools
   MUST pass through `ApprovalTable.needsApproval()` before execution. The
   `first_task` approval mode enforces this for the first task per sender.
   Non-negotiable.

3. **Olm session rotation** — rotate after 100 messages OR 1 hour (whichever first).
   Implemented in `src/crypto/sessions.zig`. Do not change rotation thresholds.

4. **Config version monotonicity** — apply config only when
   `incoming_version > stored_version`. See golden-principles.md § 4.

---

## File Size Guideline

Single `.zig` source files should stay under 600 lines. When a file exceeds this, it
is a signal that it has more than one responsibility and should be split.

Current status for unseal-related files:

| File | Lines | Status |
|------|-------|--------|
| `src/channels/unseal_setup.zig` | 806 | Over threshold — split candidate |
| `src/channels/unseal.zig` | 709 | Over threshold — split candidate |
| `src/protocol/a2d.zig` | 441 | OK |
| `src/channels/unseal_approval.zig` | 353 | OK |
| `src/protocol/d2d.zig` | 262 | OK |
| `src/channels/unseal_provider_queue.zig` | 244 | OK |
| `src/protocol/virtual_room.zig` | 74 | OK |

Note: `main.zig` (4240 lines) and `channel_loop.zig` (2882 lines) are composition
roots with legitimate size; they are exempt from this guideline.

---

## Key Design Patterns

- **Channel VTable** (`channels/root.zig:Channel.VTable`) — polymorphic channel
  interface. `send(ptr, target, message, media)` is the primary outbound path.
  Inject a stub vtable in tests; real transport in production.
- **TransportFn** (in `channels/unseal.zig`) — `*const fn(allocator, req) anyerror!HttpResponse`
  injected into `MatrixClient`. Use `realHttpTransport` in production, a mock in tests.
- **ProviderConfigQueue** — bounded, mutex-protected queue for dynamic LLM credentials
  pushed via `context.assign`. Supports expiry sweeping.
- **ApprovalTable** — mutex-protected per-sender approval state machine. Only
  `UnsealChannel` drives its state transitions.
